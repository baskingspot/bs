//! A caller may lend one address while a helper saves another. Retain the
//! address transfers, not the IR or the callees that happened to be present
//! when we lowered the body. Resolve the calls again on each revision.

const std = @import("std");

const ir = @import("ir");

const Guard = @import("Guard.zig");
const borrow = @import("root.zig");

const Frame = @This();
const Allocator = std.mem.Allocator;
const Ref = ir.Ref;

pub fn forwardedParameter(f: *const Frame, binding: usize, slot: usize) ?u8 {
    for (f.calls) |call| {
        if ((call.binding orelse continue) != binding) continue;
        if (slot >= call.len) return null;
        const arg = f.args[call.start + slot];
        for (f.steps) |step| if (step.op == .argument and step.dst == arg) return @intCast(step.src);
        return null;
    }
    return null;
}

test {
    _ = Guard;
}

count: u32,
steps: []const Step,
args: []const Ref,
calls: []const Call,
interiors: []const Interior = &.{},
rounding: Rounding = .none,
complete_uses: bool = false,

const Call = struct {
    binding: ?u32,
    shape: ?borrow.Callbacks.Shape,
    receiver_method: bool,
    start: u32,
    len: u8,
    requires: ?Guard,
    known: ?Guard,
    guarded: bool,
    scoped_link: bool,
    stderr: enum { none, clear, scoped, debug },
    expanded_end: Ref,
    allocator: ?borrow.Callbacks.AllocatorMethod,
    allocator_param: ?u8,
};

const Step = struct {
    op: enum { argument, stack, external, move, distance, load, store, copy, call, result },
    refinement: enum { none, numeric_field, checked_byte, in_place, parent, data, allocator_handle, allocator_table, stderr_install, interior, union_word, retag } = .none,
    variant: ?u8 = null,
    field_key: u8 = 0,
    dst: Ref,
    src: Ref,
    offset: Offset = .zero,
    bytes: u32 = 0, // Copy length, right operand of a distance, or index into interiors for a shared-base store.
    // Fit the optional diagnostic in the step's padding. Omit the note
    // rather than truncate a distant line in a generated function.
    line: u16 = no_line,

    const no_line = std.math.maxInt(u16);

    fn storeLine(v: ir.Value) u16 {
        return @intCast(@min(v.line orelse no_line, no_line));
    }
};

// An indexed element moves by whole strides. Keep the residue so that a
// store to the link in any element cannot overwrite a neighboring pointer.
const Offset = enum(u32) {
    zero = 0,
    // A dynamic unsigned index can reach any later byte, but not a
    // descriptor before the buffer. Stride one reserves the low word
    // for this lower bound instead of a residue.
    forward = 0x10000,
    any = 0xffff0000,
    direct,
    deep, // Two or more loads after widening paths of different depths.
    deeper,
    _,

    fn from(n: u64) Offset {
        // Large record offsets still exclude fields before them.
        if (n > std.math.maxInt(i16) and n <= std.math.maxInt(u32)) return atLeast(n);
        const small = std.math.cast(i16, @as(i64, @bitCast(n))) orelse return .any;
        return @fromBackingInt(@intCast(@as(u16, @bitCast(small))));
    }

    fn atLeast(n: u64) Offset {
        return @fromBackingInt(@backingInt(Offset.forward) + @min(n, 65535));
    }

    fn residue(a: Offset) i32 {
        const low: u16 = @truncate(@backingInt(a));
        return if (@backingInt(a) < 0x10000) @as(i16, @bitCast(low)) else low;
    }

    fn stride(a: Offset, b: Offset) u32 {
        const x = @backingInt(a) >> 16;
        const y = @backingInt(b) >> 16;
        if (x == 0) return y;
        if (y == 0 or x == y) return x;
        return std.math.gcd(x, y);
    }

    fn plus(a: Offset, b: Offset) Offset {
        if (a == .any or b == .any) return .any;
        const step = a.stride(b);
        const sum = a.residue() + b.residue();
        if (step == 0) return from(@bitCast(@as(i64, sum)));
        if (a.forwardOnly() or b.forwardOnly()) {
            if (@backingInt(a) >= 0x20000 or @backingInt(b) >= 0x20000 or sum < 0) return .any;
            return atLeast(@intCast(sum));
        }
        if (step <= 8) return .any;
        const bias: u32 = @intCast(@mod(sum, @as(i32, @intCast(step))));
        return @fromBackingInt(@intCast((step << 16) | bias));
    }

    fn forwardOnly(a: Offset) bool {
        return @backingInt(a) >> 16 == 1;
    }

    inline fn fieldBit(a: Offset) u8 {
        const n = @backingInt(a);
        return if (n < 64 and n % 8 == 0) @as(u8, 1) << @intCast(n / 8) else 0xff;
    }

    // An unknown field covers every offset, but not a different load depth.
    inline fn covers(a: Offset, b: Offset) bool {
        return a == b or (a == .any and @backingInt(b) < @backingInt(Offset.any));
    }

    fn overlaps(a: Offset, b: Offset) bool {
        if (a == .any or b == .any) return true;
        const x = a.residue();
        const y = b.residue();
        if (a.forwardOnly()) return @backingInt(b) >= 0x10000 or x < y + 8;
        if (b.forwardOnly()) return @backingInt(a) >= 0x10000 or y < x + 8;
        const delta = @abs(x - y);
        const step = a.stride(b);
        if (step == 0) return delta < 8;
        const remainder = delta % step;
        return remainder < 8 or step - remainder < 8;
    }

    fn increment(values: []const ir.Value, ref: Ref) Offset {
        const k = values[ref].kind;
        if (k == .constant) return from(k.constant);
        if (k == .binary and k.binary.op == .mul) {
            const scale = values[k.binary.rhs].kind;
            if (scale == .constant and scale.constant > 8 and scale.constant < 0xffff) return @fromBackingInt(@intCast(scale.constant << 16));
        }
        return .any;
    }
};

// Check the two operations that implement round-up, including the called
// body on every replay. (x + mask) & ~mask cannot be less than x after a
// checked unsigned addition. No assumption about a helper's name is needed.
const Rounding = union(enum) {
    none,
    down,
    up: u32,

    fn detect(f: ir.Function, calls: []const Call) Rounding {
        if (f.blocks.len != 1 or f.blocks[0].exit != .ret or f.result != .qword or f.values.len < 2) return .none;
        const ret = f.blocks[0].exit.ret;
        const k = f.values[ret].kind;
        if (k != .binary and k != .call) return .none;
        for (f.values[0..2], 0..) |v, i| {
            if (v.kind != .parameter or v.kind.parameter != i or v.width != .qword) return .none;
        }
        if (k == .binary and k.binary.op == .bit_and and k.binary.lhs == 0 and k.binary.bits == 0) {
            const mask = f.values[k.binary.rhs].kind;
            if (mask == .binary and mask.binary.op == .xor and mask.binary.bits == 0 and f.values[mask.binary.rhs].kind == .constant and
                f.values[mask.binary.rhs].kind.constant == std.math.maxInt(u64) and minusOne(f, mask.binary.lhs)) return .down;
        }
        if (k != .call or k.call.target != null or k.call.len != 2 or ret + 1 != f.values.len or calls.len == 0) return .none;
        const args = f.arguments[k.call.start..][0..2];
        const sum = f.values[args[0]].kind;
        if (args[1] != 1 or sum != .binary or sum.binary.op != .add or sum.binary.bits != 0 or sum.binary.lhs != 0 or !minusOne(f, sum.binary.rhs)) return .none;
        return .{ .up = @intCast(calls.len - 1) };
    }

    fn minusOne(f: ir.Function, ref: Ref) bool {
        const k = f.values[ref].kind;
        return k == .binary and k.binary.op == .sub and k.binary.bits == 0 and k.binary.lhs == 1 and
            f.values[k.binary.rhs].kind == .constant and f.values[k.binary.rhs].kind.constant == 1;
    }
};

const Interior = struct {
    delta: Offset,
    rounds: [2]u32 = undefined,
    count: u8 = 0,

    // Track the minimum payload offset through checked size additions and
    // alignment calls. An unknown layout still starts somewhere at or after
    // the base, so it may overlap the header.
    fn analyzeOffset(f: ir.Function, steps: []const Step, index: Ref) Interior {
        const delta: Offset = .increment(f.values, index);
        if (delta != .any) return .{ .delta = delta };
        var info: Interior = .{ .delta = .forward };
        var ref = index;
        for (0..12) |_| {
            const v = f.values[ref];
            if (v.width != .qword) break;
            switch (v.kind) {
                .constant => |n| {
                    if (n <= 65535) info.delta = @fromBackingInt(@intCast(0x10000 + n));
                    break;
                },
                .binary => |b| {
                    if (b.bits != 0) break;
                    if (b.op != .add and !(b.op == .mul and f.values[b.rhs].kind == .constant and f.values[b.rhs].kind.constant == 1)) break;
                    ref = b.lhs;
                },
                .call => |c| {
                    if (c.target != null or c.len != 2 or info.count == info.rounds.len) break;
                    for (steps) |step| {
                        if (step.op != .call or step.dst != ref) continue;
                        info.rounds[info.count] = step.src;
                        info.count += 1;
                        break;
                    } else break;
                    ref = f.arguments[c.start];
                },
                else => break,
            }
        }
        return info;
    }

    fn offset(info: Interior, node: Node, nodes: []const Node) Offset {
        for (info.rounds[0..info.count]) |call| {
            const targets = node.targets[call];
            if (targets.len != 1) return .forward;
            const up = nodes[targets[0]];
            const rounding = (up.body orelse return .forward).rounding;
            if (rounding != .up) return .forward;
            const nested = up.targets[rounding.up];
            if (nested.len != 1 or (nodes[nested[0]].body orelse return .forward).rounding != .down) return .forward;
        }
        return info.delta;
    }
};

// null means unknown. A body with no observable transfers is known empty.
const empty: Frame = .{ .count = 0, .steps = &.{}, .args = &.{}, .calls = &.{} };

pub fn clone(f: Frame, a: Allocator) !*const Frame {
    if (f.steps.len == 0) return &empty;
    const body = try a.create(Frame);
    body.* = .{
        .count = f.count,
        .steps = try a.dupe(Step, f.steps),
        .args = try a.dupe(Ref, f.args),
        .calls = try a.dupe(Call, f.calls),
        .interiors = try a.dupe(Interior, f.interiors),
        .rounding = f.rounding,
        .complete_uses = f.complete_uses,
    };
    return body;
}

// The erased entry must only copy the Io into a local argument and pass
// the last word of the tuple directly to the task. In particular it must
// not save that word anywhere else before calling the task.
pub fn forwardsGroup(f: Frame) bool {
    if (f.calls.len != 1 or f.calls[0].binding == null or f.calls[0].len != 2) return false;
    const args = f.args[f.calls[0].start..][0..2];
    var io = false;
    var group = false;
    var words: [2]?Ref = .{ null, null };
    var copied = [_]bool{ false, false };
    for (f.steps) |step| switch (step.op) {
        .argument => if (step.dst != 0 or step.src != 0) return false,
        .stack => {
            if (step.dst != args[0] or step.bytes != 16) return false;
            io = true;
        },
        .load => {
            if (step.src != 0) return false;
            if (step.offset == Offset.from(16) and step.dst == args[1]) {
                group = true;
            } else if (step.offset == .zero or step.offset == Offset.from(8)) {
                words[@intFromBool(step.offset != .zero)] = step.dst;
            } else return false;
        },
        .store => {
            if (step.dst != args[0] or (step.offset != .zero and step.offset != Offset.from(8))) return false;
            const i = @intFromBool(step.offset != .zero);
            if (step.src != words[i]) return false;
            copied[i] = true;
        },
        .move => {},
        .call => if (!io or !group or !copied[0] or !copied[1]) return false,
        else => return false,
    };
    return io and group;
}

// The pinned Io.async expansion passes its tuple and result separately.
// Group.async and Group.concurrent pass the group instead of a result.
// Retain only binding and value indices. Session checks the actual dispatch
// targets again before substituting the task for the scheduler call.
pub const Future = struct {
    producer: Ref,
    entry: u32,
    slot: Ref,
    stable_end: Ref,
    completions: u32,
    method: Method,
    capture: ?Ref = null,
    select: bool = false,

    pub const select_prefix = ":generic:17:std:Io.zig:Select";

    const Method = enum {
        async,
        concurrent,
        groupAsync,
        groupConcurrent,

        pub fn isGroup(m: Method) bool {
            return m == .groupAsync or m == .groupConcurrent;
        }

        fn offset(m: Method) u32 {
            return switch (m) {
                inline else => |tag| @offsetOf(std.Io.VTable, @tagName(tag)),
            };
        }
    };

    pub const Launch = struct {
        slot: Ref,
        start: usize,
        end: usize,
        method: Method = .async,
        select: bool = false,

        // Select owns its group inline. Only its submission expansions may
        // project the group or copy the receiver into a task context. Await
        // consumes one result, so only cancellation ends the group's loans.
        pub fn proveSelect(scratch: Allocator, f: ir.Function, bindings: anytype, launches: []const Launch, tasks: []Future) !bool {
            const slot = launches[0].slot;
            if (slot == 0 or slot >= f.values.len or f.values[slot].kind != .call) return false;
            const init = f.values[slot].kind.call;
            const name = bindings[borrow.bindingIndex(bindings, slot) orelse return false].decl.symbol;
            if (!std.mem.startsWith(u8, name, select_prefix) or !std.mem.endsWith(u8, name, ":init")) return false;
            const owner = name[0 .. name.len - "init".len];
            const storage = slot - 1;
            if (init.len != 4 or f.arguments[init.start + 3] != storage or f.values[storage].kind != .alloc) return false;
            if (std.mem.countScalar(Ref, f.arguments, storage) != 1 or !privateSlot(f, storage, slot, false, null)) return false;
            var uses: usize = 0;
            var completions: u32 = 0;
            for (f.values[slot + 1 ..], slot + 1..) |v, i| {
                if (v.kind != .call) continue;
                const c = v.kind.call;
                if (c.len == 0 or f.arguments[c.start] != slot) continue;
                const target = bindings[borrow.bindingIndex(bindings, @intCast(i)) orelse return false].decl.symbol;
                if (!std.mem.startsWith(u8, target, owner)) return false;
                const method = target[owner.len..];
                if (isCancel(method)) {
                    completions += 1;
                } else if (!std.mem.eql(u8, method, "await") and !std.mem.eql(u8, method, "awaitMany")) return false;
                uses += 1;
            }
            if (completions == 0 or uses != std.mem.countScalar(Ref, f.arguments, slot)) return false;
            var start: usize = slot + 1;
            for (launches, tasks) |l, *task| {
                if (!l.select or l.slot != slot or l.start < start or l.end > f.values.len or l.start >= l.end) return false;
                if (!privateValues(f.values[start..l.start], slot, false, null)) return false;
                start = l.end;
                const producer: Ref = for (f.values[l.start..l.end], l.start..) |v, i| {
                    if (v.kind == .call) break @intCast(i);
                } else return false;
                const m = borrow.Handles.methodCall(f, producer) orelse return false;
                const call = f.values[producer].kind.call;
                if (m.handle != slot or m.offset != l.method.offset() or call.len != 6) return false;
                const args = f.arguments[call.start..][0..6];
                const group: FieldAddress = .read(f.values, args[1], 0);
                if (group.base != slot or group.offset != @sizeOf(std.Io) or f.values[args[2]].kind != .alloc or f.values[args[5]].kind != .data) return false;
                const block: Ref = for (f.blocks, 0..) |b, i| {
                    if (producer < b.end) break @intCast(i);
                } else return false;
                const scope: Scope = .{ .receiver = slot, .success = block, .after = producer, .kind = .select };
                if (!try scope.released(scratch, f, bindings)) return false;
                task.* = .{ .producer = producer, .entry = f.values[args[5]].kind.data, .slot = slot, .stable_end = slot, .completions = completions, .method = l.method, .select = true };
            }
            for (f.blocks) |b| switch (b.exit) {
                .ret => |r| if (r == slot or r == storage) return false,
                .branch => |br| if (br.lhs == slot or br.rhs == slot) return false,
                .jump => |j| if (j.len == 1 and j.value == slot) return false,
                .repeat => |r| for (tasks) |task| {
                    if (b.end > task.producer and f.blocks[r.target - 1].end <= task.producer) return false;
                },
                else => {},
            };
            return privateValues(f.values[start..], slot, false, null);
        }

        fn isCancel(method: []const u8) bool {
            return std.mem.eql(u8, method, "cancel") or std.mem.eql(u8, method, "cancelDiscard");
        }

        // Check call arguments separately. Only the Io permits field reads:
        // the scheduler must stay the same through completion.
        fn privateSlot(f: ir.Function, ref: Ref, start: usize, allow_load: bool, capture: ?Ref) bool {
            for (f.blocks) |b| if (b.exit == .jump and b.exit.jump.len == 1 and b.exit.jump.value == ref) return false;
            return privateValues(f.values[start..], ref, allow_load, capture);
        }

        fn privateValues(values: []const ir.Value, ref: Ref, allow_load: bool, capture: ?Ref) bool {
            for (values) |v| switch (v.kind) {
                .alloc, .data, .constant, .merge, .loop_param, .trace_save, .return_address, .overflow => {},
                .bounds => |a| if (a.index == ref or a.len == ref) return false,
                .load => |a| if (!allow_load and a.ptr == ref) return false,
                .atomic_load => |ptr| if (ptr == ref) return false,
                .cmpxchg => |a| if (a.ptr == ref or a.expected == ref or a.value == ref) return false,
                .store => |a| if (a.ptr == ref or (a.value == ref and a.ptr != capture)) return false,
                .poison => |a| if (a.dst == ref or a.bytes == ref) return false,
                .binary => |a| if (a.lhs == ref or a.rhs == ref) return false,
                .copy_bytes => |a| if (a.src == ref or a.dst == ref) return false,
                .narrow => |a| if (a.operand == ref) return false,
                .shift => |a| if (a.operand == ref or a.count == ref) return false,
                .trace_restore, .trace_push, .widen, .copy => |a| if (a == ref) return false,
                .call => |c| if (c.target == ref or c.abi.extended_result != null) return false,
                else => return false,
            };
            return true;
        }

        // The only alias permitted here is the last word of a private
        // .{ io, &group } tuple. Session checks the receiving task on replay.
        fn captureTuple(f: ir.Function, slot: Ref, io: Ref) ?Ref {
            for (f.values[slot + 1 ..], slot + 1..) |v, i| {
                if (v.kind != .store or v.kind.store.value != slot) continue;
                const tuple = v.kind.store.ptr;
                if (tuple <= slot or tuple + 5 != i or v.width != .qword or v.kind.store.offset != 16) return null;
                if (f.values[tuple].kind != .alloc or f.values[tuple].kind.alloc.size != 24) return null;
                for (0..2) |word| {
                    const src = tuple + 1 + word * 2;
                    const load = f.values[src];
                    const store = f.values[src + 1];
                    if (load.width != .qword or load.kind != .load or load.kind.load.ptr != io or load.kind.load.offset != word * 8) return null;
                    if (store.width != .qword or store.kind != .store or store.kind.store.ptr != tuple or store.kind.store.offset != word * 8 or store.kind.store.value != src) return null;
                }
                if (std.mem.countScalar(Ref, f.arguments, tuple) != 1 or !privateSlot(f, tuple, i + 1, false, null)) return null;
                for (f.blocks) |b| if (b.exit == .ret and b.exit.ret == tuple) return null;
                return tuple;
            }
            return null;
        }

        // A task borrowing its parent's group may only add tasks through
        // the Io it received. No completion, overwrite or publication.
        pub fn nested(f: ir.Function, bindings: anytype, launches: []const Launch) bool {
            const slot = launches[0].slot;
            if (slot != 1 or f.values[slot].kind != .parameter or f.values[slot].kind.parameter != 1) return false;
            if (f.values[0].kind != .parameter or f.values[0].kind.parameter != 0) return false;
            if (!privateSlot(f, slot, 2, false, null) or !privateSlot(f, 0, 2, true, null) or !byValueUses(f, bindings, 0)) return false;
            if (std.mem.countScalar(Ref, f.arguments, slot) != launches.len) return false;
            for (f.blocks) |b| if (b.exit == .ret and b.exit.ret == slot) return false;
            var end: usize = 0;
            for (launches) |l| {
                if (l.slot != slot or l.start < end or l.end > f.values.len) return false;
                end = l.end;
                for (f.values[l.start..l.end], l.start..) |v, i| {
                    if (v.kind != .call) continue;
                    const m = borrow.Handles.methodCall(f, @intCast(i)) orelse return false;
                    if (m.handle != 0 or v.kind.call.len != 6 or f.arguments[v.kind.call.start + 1] != slot) return false;
                    if (m.offset != l.method.offset()) return false;
                    break;
                } else return false;
            }
            return true;
        }

        // Calls between submission and completion may take the same Io by
        // value. Check the lowered argument slot, not the source arity.
        fn byValueUses(f: ir.Function, bindings: anytype, io: Ref) bool {
            var uses: usize = 0;
            for (f.values, 0..) |v, i| {
                if (v.kind != .call) continue;
                const c = v.kind.call;
                if (c.target != null) continue;
                for (f.arguments[c.start..][0..c.len], 0..) |arg, slot| {
                    if (arg != io) continue;
                    const binding = borrow.bindingIndex(bindings, @intCast(i)) orelse return false;
                    const dep = &bindings[binding].dependency;
                    if (dep.kind != .call or !dep.kind.call.recordValueSlot(slot)) return false;
                    uses += 1;
                }
            }
            return uses == std.mem.countScalar(Ref, f.arguments, io);
        }

        fn successBlock(f: ir.Function, block: Ref, status: Ref) ?Ref {
            const exit = f.blocks[block].exit;
            if (exit != .branch) return null;
            const b = exit.branch;
            const rhs = f.values[b.rhs].kind;
            if (b.op != .neq or b.lhs != status or rhs != .constant or rhs.constant != 0) return null;
            return b.no;
        }

        // An enclosing inferred error set can renumber concurrent's single
        // error before the try. Only accept a nonzero-to-nonzero replacement
        // whose other arm forwards the producer status unchanged.
        fn submissionStatus(f: ir.Function, producer: Ref, block: Ref, check: Ref) ?Ref {
            if (block == check) return producer;
            if (check <= block) return null;
            const exit = f.blocks[block].exit;
            if (exit != .branch or exit.branch.op != .eq or exit.branch.lhs != producer) return null;
            const code = f.values[exit.branch.rhs].kind;
            if (code != .constant or code.constant == 0) return null;
            const yes = f.blocks[exit.branch.yes].exit;
            const no = f.blocks[exit.branch.no].exit;
            if (yes != .jump or no != .jump or yes.jump.target != check or no.jump.target != check or
                yes.jump.len != 1 or no.jump.len != 1 or no.jump.value != producer) return null;
            const replacement = f.values[yes.jump.value].kind;
            if (replacement != .constant or replacement.constant == 0) return null;
            const status = f.blocks[check - 1].end;
            const mapped = f.values[status].kind;
            if (mapped != .merge or mapped.merge.branch != block or mapped.merge.yes != exit.branch.yes or mapped.merge.no != exit.branch.no) return null;
            return status;
        }

        // concurrent returns an error union. Only the zero status edge owns
        // a task. Follow its handle through the catch and var copies, never
        // through shared storage or across another call.
        fn concurrentScope(l: Launch, f: ir.Function, producer: Ref, block: Ref) ?Scope {
            const status: Ref = @intCast(l.end - 1);
            const merge = f.values[status].kind;
            if (merge != .merge) return null;
            const submitted = submissionStatus(f, producer, block, merge.merge.branch) orelse return null;
            if (successBlock(f, merge.merge.branch, submitted) != merge.merge.no) return null;
            const ok = f.blocks[merge.merge.no].exit;
            if (ok != .jump or ok.jump.len != 1 or f.values[ok.jump.value].kind != .constant or f.values[ok.jump.value].kind.constant != 0) return null;
            const success = successBlock(f, ok.jump.target, status) orelse return null;
            const call = f.values[producer].kind.call;
            const size = f.values[f.arguments[call.start + 1]].kind;
            if (size != .constant) return null;
            var slot = l.slot;
            var next = f.blocks[success - 1].end;
            const end = f.blocks[success].end;
            // Alignment, not size, puts the result before the handle. Both
            // must fit in each private slot, including any trailing padding.
            const storage = f.values[slot].kind.alloc;
            if (storage.size < 8 or size.constant > storage.size - 8) return null;
            const leading = storage.alignment > 8;
            const handle = if (leading) size.constant else 0;
            const copy_len: Ref = if (size.constant == 0) 3 else if (leading) 6 else 10;
            while (next < end) {
                if (f.values[next].kind == .trace_restore) {
                    next += 1;
                    continue;
                }
                if (f.values[next].kind != .alloc or next + copy_len > end) break;
                const copy = f.values[next..][0..copy_len];
                if (copy[1].kind != .load or copy[1].kind.load.ptr != slot or copy[1].kind.load.offset != handle or copy[1].width != .qword) break;
                if (copy[0].kind.alloc.size != storage.size) return null;
                if (copy[2].kind != .store or copy[2].kind.store.ptr != next or copy[2].kind.store.value != next + 1 or copy[2].kind.store.offset != handle or copy[2].width != .qword) return null;
                if (size.constant == 0) {
                    slot = next;
                    next += copy_len;
                    continue;
                }
                if (!leading) for ([_]Ref{ next, slot }, 0..) |base, i| {
                    const offset = copy[3 + 2 * i].kind;
                    const ptr = copy[4 + 2 * i].kind;
                    if (offset != .constant or offset.constant != 8 or ptr != .binary or ptr.binary.op != .add or ptr.binary.lhs != base or ptr.binary.rhs != next + 3 + 2 * i) return null;
                };
                const temp = copy_len - 3;
                if (copy[temp].kind != .alloc or copy[temp + 1].kind != .copy_bytes or copy[temp + 2].kind != .copy_bytes) return null;
                const read = copy[temp + 1].kind.copy_bytes;
                const dest = copy[temp + 2].kind.copy_bytes;
                if (read.src != (if (leading) slot else next + 6) or dest.dst != (if (leading) next else next + 4)) return null;
                if (read.dst != next + temp or dest.src != read.dst or read.bytes != size.constant or dest.bytes != size.constant) return null;
                slot = next;
                next += copy_len;
            }
            if (slot == l.slot) return null;
            return .{ .receiver = slot, .success = success, .after = next - 1, .kind = .future };
        }

        // A private Io holds two static addresses or a snapshot of both
        // words of one handle. Neither initializer can alias the new slot.
        fn initializedPair(f: ir.Function, slot: Ref, limit: Ref, comptime kind: enum { io, group }) bool {
            if (slot + 5 > limit) return false;
            const first = f.values[slot + 1].kind;
            for (0..2) |i| {
                const value = slot + 1 + 2 * i;
                const v = f.values[value + 1];
                if (v.kind != .store or v.kind.store.ptr != slot or v.kind.store.offset != 8 * i or v.width != .qword) return false;
                if (v.kind.store.value != value) return false;
                const word = f.values[value].kind;
                switch (kind) {
                    .io => if (first == .load) {
                        if (first.load.ptr >= slot or word != .load or word.load.ptr != first.load.ptr or word.load.offset != 8 * i or
                            word.load.is_volatile or f.values[value].width != .qword) return false;
                    } else if (word != .data) return false,
                    .group => if (word != .constant or word.constant != 0) return false,
                }
            }
            return true;
        }

        pub fn prove(l: Launch, scratch: Allocator, f: ir.Function, bindings: anytype, submissions: usize) !?Future {
            if (l.end > f.values.len or l.slot >= l.end or f.values[l.slot].kind != .alloc) return null;
            // A pre-existing result slot might already have aliases.
            const group = l.method.isGroup();
            if (!group and l.slot + 1 < l.start) return null;
            const producer: Ref = for (f.values[l.start..l.end], l.start..) |v, i| {
                if (v.kind == .call) break @intCast(i);
            } else return null;
            const method = borrow.Handles.methodCall(f, producer) orelse return null;
            if (method.offset != l.method.offset()) return null;
            const local_io = f.values[method.handle].kind != .parameter;
            if (f.values[method.handle].kind == .alloc) {
                if (l.method == .async or !initializedPair(f, method.handle, l.slot, .io)) return null;
                if (!privateSlot(f, method.handle, method.handle + 5, true, null)) return null;
            } else if (local_io) {
                if (method.handle >= l.slot or f.values[method.handle].kind != .call) return null;
                const binding = borrow.bindingIndex(bindings, method.handle) orelse return null;
                if (!std.mem.eql(u8, bindings[binding].decl.symbol, "std:Io/Threaded.zig:io")) return null;
                // The aggregate return aliases its hidden result slot. Only
                // the factory may receive that fresh storage directly.
                const factory = f.values[method.handle].kind.call;
                if (factory.len != 2 or factory.target != null) return null;
                const storage = f.arguments[factory.start + 1];
                if (storage + 1 != method.handle or f.values[storage].kind != .alloc or std.mem.countScalar(Ref, f.arguments, storage) != 1) return null;
                if (!privateSlot(f, storage, method.handle, true, null) or !privateSlot(f, method.handle, method.handle + 1, true, null)) return null;
            }
            if (local_io and !byValueUses(f, bindings, method.handle)) return null;
            const call = f.values[producer].kind.call;
            if (call.len != @as(u8, if (group) 6 else 8)) return null;
            // concurrent has a hidden handle output after the entry point.
            const last = call.start + call.len - 1;
            if (l.method == .concurrent and f.values[f.arguments[last]].kind != .alloc) return null;
            const entry = f.values[f.arguments[if (l.method == .concurrent) last - 1 else last]].kind;
            if (entry != .data) return null;
            const block: Ref = for (f.blocks, 0..) |b, i| {
                if (producer < b.end) {
                    if (l.method != .concurrent and b.end < l.end) return null;
                    break @intCast(i);
                }
            } else return null;

            // A zero-byte tuple has a constant sentinel instead of storage.
            // The group itself still needs completion on every live exit.
            const after = if (group) init: {
                if (f.arguments[call.start + 1] != l.slot) return null;
                const tuple = f.values[f.arguments[call.start + 2]].kind;
                const bytes = f.values[f.arguments[call.start + 3]].kind;
                if (tuple != .alloc and !(tuple == .constant and bytes == .constant and bytes.constant == 0)) return null;
                if (!initializedPair(f, l.slot, producer, .group)) return null;
                break :init l.slot + 5;
            } else l.end;
            var scope: Scope = if (l.method == .concurrent) concurrentScope(l, f, producer, block) orelse return null else .{
                .success = block,
                .after = @intCast(l.end - 1),
                .receiver = l.slot,
                .kind = if (group) .group else .future,
            };
            // A rejected submission starts no task. Start this loan on the
            // zero-status edge only. Earlier loans still traverse both edges,
            // including a failed retry on a loop back edge.
            if (l.method == .groupConcurrent) {
                if (successBlock(f, block, producer)) |success| {
                    scope.success = success;
                    scope.after = null;
                }
            }
            const slot = scope.receiver.?;
            const start = if (l.method == .concurrent) scope.after.? + 1 else after;
            const capture = if (group) captureTuple(f, slot, method.handle) else null;
            if (!privateSlot(f, slot, start, false, capture)) return null;
            var completions: u32 = 0;
            for (f.values[start..], start..) |v, i| if (v.kind == .call) {
                const c = v.kind.call;
                if (c.len == 0 or f.arguments[c.start] != slot) continue;
                if (c.target != null or !completionArity(!group, c.len) or f.arguments[c.start + 1] != method.handle) return null;
                // A returned aggregate adds a fresh destination after the Io.
                // Session checks the resolved signature on every revision.
                if (c.len == 3) {
                    const dst = f.arguments[c.start + 2];
                    if (dst + 1 != i or f.values[dst].kind != .alloc) return null;
                }
                completions += 1;
            };
            if (completions == 0 or std.mem.countScalar(Ref, f.arguments, slot) != completions + submissions) return null;
            for (f.blocks) |b| switch (b.exit) {
                // Repeating a group submission is fine, reinitializing its
                // token before completing the previous tasks is not.
                .repeat => |r| if (group and b.end > producer and f.blocks[r.target - 1].end <= l.slot) return null,
                .ret => |r| if (r == slot) return null,
                .branch => |br| if (br.lhs == slot or br.rhs == slot) return null,
                else => {},
            };
            if (!try scope.released(scratch, f, bindings)) return null;
            // Storage in the group's block cannot be allocated again without
            // reinitializing the group, even if its initializer (e.g. @splat)
            // splits control flow before submission. Exclude the tuple itself.
            const stable_end = for (f.blocks) |b| {
                if (!group) break l.slot;
                if (l.slot < b.end) break @min(b.end, f.arguments[call.start + 2]);
            } else return null;
            return .{
                .producer = producer,
                .entry = entry.data,
                .slot = slot,
                .stable_end = stable_end,
                .completions = completions,
                .method = l.method,
                .capture = capture,
            };
        }
    };
};

fn completionArity(aggregate_allowed: bool, len: u8) bool {
    return len == 2 or (aggregate_allowed and len == 3);
}

// A list stores the node both in the receiver and in neighboring nodes.
// The ordinary, order-independent frame summary cannot kill those stores.
// Compare projections, since each lowered defer computes fresh addresses.
pub const Link = struct {
    list: FieldAddress,
    node: FieldAddress,
    waiter: ?Waiter = null,
    removals: std.ArrayList(u32) = .empty,

    pub const Waiter = struct { needed: u32, condition: u32, mutex: u32, output: ?Ref };

    pub fn read(f: ir.Function, ref: Ref) ?Link {
        const value = f.values[ref].kind;
        if (value != .call or value.call.target != null or value.call.len != 2) return null;
        const args = f.arguments[value.call.start..][0..2];
        const list: FieldAddress = .read(f.values, args[0], 0);
        const node: FieldAddress = .read(f.values, args[1], 0);
        if (f.values[list.base].kind != .parameter or f.values[node.base].kind != .alloc) return null;
        return .{ .list = list, .node = node };
    }

    fn removes(l: *const Link, f: ir.Function, ref: Ref, symbol: []const u8) bool {
        if (!std.mem.eql(u8, symbol, "std:DoublyLinkedList.zig:remove")) return false;
        const other = read(f, ref) orelse return false;
        return std.meta.eql(l.list, other.list) and std.meta.eql(l.node, other.node);
    }

    // Only the completion test immediately guarding the matching removal
    // discharges the other arm. A loop condition alone is not cleanup.
    fn completed(l: *const Link, f: ir.Function, b: ir.Branch, bindings: anytype) bool {
        const offset = (l.waiter orelse return false).needed;
        if (b.op != .gt or b.signed or f.values[b.rhs].kind != .constant or f.values[b.rhs].kind.constant != 0) return false;
        const v = f.values[b.lhs];
        if (v.width != .qword or v.kind != .load or v.kind.load.ptr != l.node.base or v.kind.load.offset != offset) return false;
        const start = f.blocks[b.yes - 1].end;
        for (f.values[start..f.blocks[b.yes].end], start..) |a, i| switch (a.kind) {
            .constant, .binary => {},
            .call => {
                const index = borrow.bindingIndex(bindings, @intCast(i)) orelse return false;
                return l.removes(f, @intCast(i), bindings[index].decl.symbol);
            },
            else => return false,
        };
        return false;
    }

    // Until removal, reject unknown observers, including loads of a link
    // through a possible alias. A waiter may yield under its own mutex.
    fn step(l: *Link, scratch: Allocator, f: ir.Function, ref: Ref, bindings: anytype) !enum { linked, removed, unknown } {
        switch (f.values[ref].kind) {
            .constant, .binary, .merge, .loop_param, .trace_save, .trace_restore, .trace_push => {},
            .load => |load| {
                if (load.ptr != l.node.base and load.ptr != l.list.base) return .unknown;
                const offset = if (load.ptr == l.node.base) l.node.offset else l.list.offset;
                if (load.offset < offset +| 16 and @as(u64, load.offset) + 8 > offset) return .unknown;
            },
            .store => |st| if (st.ptr != (l.waiter orelse return .unknown).output) return .unknown,
            .call => |c| {
                const index = borrow.bindingIndex(bindings, ref) orelse return .unknown;
                const symbol = bindings[index].decl.symbol;
                if (l.removes(f, ref, symbol)) {
                    try l.removals.append(scratch, index);
                    return .removed;
                }
                const w = l.waiter orelse return .unknown;
                if (std.mem.eql(u8, symbol, "std:Io.zig:recancel") or std.mem.eql(u8, symbol, "std:debug.zig:assert")) return .linked;
                if (c.len != 3 or !(std.mem.eql(u8, symbol, "std:Io.zig:Condition:wait") or std.mem.eql(u8, symbol, "std:Io.zig:Condition:waitUncancelable"))) return .unknown;
                const condition = FieldAddress.read(f.values, f.arguments[c.start], 0);
                const mutex = FieldAddress.read(f.values, f.arguments[c.start + 2], 0);
                if (condition.base != l.node.base or condition.offset != w.condition or mutex.base != l.list.base or mutex.offset != w.mutex) return .unknown;
            },
            else => return .unknown,
        }
        return .linked;
    }
};

pub const Scope = struct {
    receiver: ?Ref,
    success: Ref,
    after: ?Ref = null,
    kind: enum { stderr, future, group, select } = .stderr,
    link: ?*Link = null,

    // An inline return runs its defers before carrying a flag through the
    // loop header. The post-loop test cannot take the return arm on normal
    // exhaustion unless some live transfer supplied a nonzero flag.
    fn returnTest(scope: Scope, f: ir.Function, exit: Ref) ?ir.Branch {
        const end = f.blocks[exit].exit;
        if (end != .branch) return null;
        const b = end.branch;
        if (b.op != .neq or f.values[b.rhs].kind != .constant or f.values[b.rhs].kind.constant != 0) return null;
        const flag = f.values[b.lhs].kind;
        if (flag != .loop_param or flag.loop_param.entry < scope.success or flag.loop_param.back + 1 != exit) return null;
        return b;
    }

    // Follow the actual success edge through loops, early returns and lowered
    // defers. An exit reachable without releasing this receiver defeats the loan.
    pub fn released(scope: Scope, scratch: Allocator, f: ir.Function, bindings: anytype) !bool {
        const seen = try scratch.alloc(bool, f.blocks.len);
        @memset(seen, false);
        var work: std.ArrayList(Ref) = .empty;
        try work.append(scratch, scope.success);
        next: while (work.pop()) |i| {
            if (seen[i]) {
                if (scope.kind != .group and scope.after != null and i == scope.success) return false;
                continue;
            }
            seen[i] = true;
            const block = f.blocks[i];
            const start = if (i == scope.success and scope.after != null) scope.after.? + 1 else if (i == 0) 0 else f.blocks[i - 1].end;
            for (f.values[start..block.end], start..) |v, ref| {
                if (scope.link) |l| switch (try l.step(scratch, f, @intCast(ref), bindings)) {
                    .linked => continue,
                    .removed => continue :next,
                    .unknown => return false,
                };
                if (v.kind != .call or v.kind.call.target != null) continue;
                if (scope.kind == .select) {
                    const c = v.kind.call;
                    if (c.len == 0 or f.arguments[c.start] != scope.receiver) continue;
                    const name = bindings[borrow.bindingIndex(bindings, @intCast(ref)) orelse return false].decl.symbol;
                    if (Future.Launch.isCancel(name[(std.mem.findScalarLast(u8, name, ':') orelse return false) + 1 ..])) continue :next;
                    continue;
                }
                if (scope.kind != .stderr) {
                    const c = v.kind.call;
                    if (completionArity(scope.kind == .future, c.len) and f.arguments[c.start] == scope.receiver) continue :next;
                    continue;
                }
                const b = &bindings[borrow.bindingIndex(bindings, @intCast(ref)) orelse return false];
                if (b.stderr_loan != null or std.mem.eql(u8, b.decl.symbol, "std:debug.zig:lockStderr")) return false;
                const c = v.kind.call;
                if (b.dependency.kind != .call) continue;
                if (scope.receiver == null and c.len == 0 and std.mem.eql(u8, b.decl.symbol, "std:debug.zig:unlockStderr")) continue :next;
                if (c.len == 1 and f.arguments[c.start] == scope.receiver and
                    std.mem.eql(u8, b.decl.symbol, "std:Io.zig:unlockStderr")) continue :next;
            }
            switch (block.exit) {
                .ret => return false,
                .trap => {},
                .branch => |b| {
                    if (scope.returnTest(f, i) == null) try work.append(scratch, b.yes);
                    if (scope.link) |l| if (b.lhs >= start and l.completed(f, b, bindings)) continue;
                    try work.append(scratch, b.no);
                },
                .jump => |j| try work.append(scratch, j.target),
                .enter, .repeat => |j| {
                    try work.append(scratch, j.target);
                    // Follow the nonzero arm here, even if we already saw
                    // the header via a zero-valued entry or back edge.
                    const first = f.blocks[j.target - 1].end;
                    const test_edge = scope.returnTest(f, f.values[first].kind.loop_param.back + 1) orelse continue;
                    if (test_edge.lhs < first or test_edge.lhs - first >= j.len) continue;
                    const src = f.arguments[j.start + (test_edge.lhs - first)];
                    if (src == test_edge.lhs or (f.values[src].kind == .constant and f.values[src].kind.constant == 0)) continue;
                    try work.append(scratch, test_edge.yes);
                },
            }
        }
        return true;
    }
};

const FieldAddress = struct {
    base: Ref,
    offset: u64,

    fn read(values: []const ir.Value, ptr: Ref, offset: u32) FieldAddress {
        const kind = values[ptr].kind;
        if (values[ptr].width == .qword and kind == .binary and kind.binary.op == .add and kind.binary.bits == 0) {
            const rhs = values[kind.binary.rhs].kind;
            if (rhs == .constant) return .{ .base = kind.binary.lhs, .offset = rhs.constant +| offset };
        }
        return .{ .base = ptr, .offset = offset };
    }
};

// The graph unions writes across paths. Omit a copied word only when a
// straight-line initializer clears it before the fresh record is observed.
fn overwritten(values: []const ir.Value, start: Ref, i: Ref, end: Ref) bool {
    const st = values[i].kind.store;
    if (st.is_volatile or values[i].width != .qword or values[st.value].kind != .load) return false;
    const field: FieldAddress = .read(values, st.ptr, st.offset);
    if (field.base < start or values[field.base].kind != .alloc) return false;
    if (field.offset +| 8 > values[field.base].kind.alloc.size) return false;
    for (values[field.base + 1 .. @min(end, field.base +| 64)], field.base + 1..) |v, j| switch (v.kind) {
        .constant, .binary => {},
        .load => |load| {
            if (FieldAddress.read(values, load.ptr, load.offset).base >= field.base) return false;
        },
        .store => |other| {
            const dst: FieldAddress = .read(values, other.ptr, other.offset);
            if (dst.base != field.base or other.is_volatile) return false;
            if (j > i and dst.offset == field.offset and v.width == .qword)
                return values[other.value].kind == .constant;
        },
        else => return false,
    };
    return false;
}

const TaggedWord = struct {
    payload: Ref,
    shift: u64,

    fn samePayload(values: []const ir.Value, expected: Ref, replacement: Ref) bool {
        const old = read(values, expected) orelse return false;
        const new = read(values, replacement) orelse return false;
        return old.payload == new.payload and old.shift == new.shift;
    }

    fn read(values: []const ir.Value, ref: Ref) ?TaggedWord {
        var word = values[ref];
        var tag: u64 = 0;
        if (word.kind == .binary) {
            const op = word.kind.binary;
            if (op.op != .bit_or or op.bits != 0 or values[op.rhs].kind != .constant) return null;
            tag = values[op.rhs].kind.constant;
            word = values[op.lhs];
        }
        if (word.width != .qword or word.kind != .shift) return null;
        const shift = word.kind.shift;
        if (shift.op != .left or values[shift.count].kind != .constant) return null;
        const bits = values[shift.count].kind.constant;
        if (bits >= 64 or tag >> @intCast(bits) != 0) return null;
        return .{ .payload = shift.operand, .shift = bits };
    }
};

pub fn analyze(scratch: Allocator, a: Allocator, f: ir.Function, bindings: anytype, indirect: []const borrow.Callbacks.Call) !?*const Frame {
    if (f.naked != null or f.values.len > loan - local) return null;
    var steps: std.ArrayList(Step) = .empty;
    var calls: std.ArrayList(Call) = .empty;
    var args: std.ArrayList(Ref) = .empty;
    var interiors: std.ArrayList(Interior) = .empty;
    var cb: usize = 0;
    const conditions = try Guard.conditions(scratch, f);
    // A branch that always traps cannot leave a dangling address after
    // this frame returns. A repeat (including a break) can resume at the
    // loop header. Revisit back edges until their headers agree.
    const returns = try scratch.alloc(bool, f.blocks.len);
    @memset(returns, false);
    var bi: usize = 0;
    for (0..128) |_| {
        bi = f.blocks.len;
        var changed = false;
        var back = false;
        while (bi != 0) {
            bi -= 1;
            if (returns[bi]) continue;
            returns[bi] = switch (f.blocks[bi].exit) {
                .trap => false,
                .ret => true,
                .branch => |b| returns[b.yes] or returns[b.no],
                inline .jump, .enter => |j| returns[j.target],
                .repeat => |j| blk: {
                    back = true;
                    break :blk returns[j.target];
                },
            };
            changed = changed or returns[bi];
        }
        if (!back or !changed) break;
    } else return null;
    var bound: ?Ref = null;
    var repeat_end: Ref = 0;
    for (f.values, 0..) |v, index| {
        while (index >= f.blocks[bi].end) : (bi += 1) bound = null;
        if (!returns[bi]) {
            if (v.kind == .call and v.kind.call.target != null) cb += 1;
            continue;
        }
        const i: Ref = @intCast(index);
        const next: Step = switch (v.kind) {
            .parameter => |slot| .{ .op = .argument, .dst = i, .src = slot },
            .alloc => |alloc| .{ .op = .stack, .dst = i, .src = i, .bytes = alloc.size },
            .data => .{ .op = .external, .dst = i, .src = 0, .refinement = .data },
            .tls_address, .return_address, .thread_pointer, .error_trace, .syscall => .{ .op = .external, .dst = i, .src = 0 },
            .register_stores => |r| .{ .op = .move, .dst = i, .src = r.ptr },
            .loop_param => |p| {
                // Only loops entered before a copy can revisit it after
                // a later allocation. Keep the outermost such back edge.
                repeat_end = @max(repeat_end, f.blocks[p.back].end);
                continue;
            },
            .constant, .pause, .merge, .trace_push, .trace_restore, .trace_save, .comptime_branch, .comptime_quota, .overflow, .check_overflow, .pair_high, .eq_bytes, .scan_mask, .reduce_mask, .bit_count => continue,
            .load => |r| if (v.width == .qword) .{ .op = .load, .dst = i, .src = r.ptr, .offset = .from(r.offset), .refinement = if (r.union_word) .union_word else if (r.numeric_field) .numeric_field else .none, .variant = r.variant } else continue,
            .atomic_load => |ptr| if (v.width == .qword) .{ .op = .load, .dst = i, .src = ptr } else continue,
            .store => |st| blk: {
                // Failure shares the result slot, but its error name can never
                // be the destination of a store through the success pointer.
                if (st.error_identity) continue;
                if (v.width != .qword and f.values[st.value].kind == .load and st.offset == 0 and f.values[st.ptr].kind == .binary) {
                    const l = f.values[st.value].kind.load;
                    if (l.offset == 0 and f.values[l.ptr].kind == .binary) try steps.append(scratch, .{ .op = .load, .dst = st.value, .src = l.ptr });
                }
                try steps.append(scratch, .{ .op = .move, .dst = i, .src = st.value });
                if (i >= repeat_end and overwritten(f.values, if (bi == 0) 0 else f.blocks[bi - 1].end, i, f.blocks[bi].end)) continue;
                // A header and its trailing payload use the same SSA base.
                // Pair each possible allocation with its own interior, never
                // the stack alternative with the fallback (or vice versa).
                const value = f.values[st.value].kind;
                if (value == .binary and value.binary.pointer_check == .offset and value.binary.op == .add and value.binary.lhs == st.ptr) {
                    try interiors.append(scratch, .analyzeOffset(f, steps.items, value.binary.rhs));
                    break :blk .{
                        .op = .store,
                        .dst = st.ptr,
                        .src = st.ptr,
                        .offset = .from(st.offset),
                        .variant = st.variant,
                        .refinement = .interior,
                        .bytes = @intCast(interiors.items.len - 1),
                    };
                }
                break :blk .{ .op = .store, .dst = st.ptr, .src = st.value, .offset = .from(st.offset), .variant = st.variant, .line = Step.storeLine(v), .refinement = if (st.allocator_handle) .allocator_handle else .none };
            },
            .atomic_store => |st| .{ .op = .store, .dst = st.ptr, .src = st.value },
            inline .cmpxchg, .atomic_rmw => |st, tag| blk: {
                if (v.width != .qword) continue;
                try steps.append(scratch, .{ .op = .load, .dst = i, .src = st.ptr });
                // On success the cell already held the compared payload.
                // Retag its old address, not the argument used to compare it.
                if (tag == .cmpxchg and TaggedWord.samePayload(f.values, st.expected, st.value))
                    break :blk .{ .op = .store, .dst = st.ptr, .src = i, .refinement = .retag };
                break :blk .{ .op = .store, .dst = st.ptr, .src = st.value };
            },
            .and_bytes => |mask| blk: {
                // Either input can survive unchanged when the other is all ones.
                for ([_]ir.ByteVector{ mask.lhs, mask.rhs }) |input| try steps.append(scratch, switch (input.kind) {
                    .address => .{ .op = .copy, .dst = mask.dst, .src = input.ref, .bytes = @backingInt(mask.mask_width) },
                    .splat => .{ .op = .store, .dst = mask.dst, .src = input.ref, .offset = .any },
                });
                break :blk .{ .op = .move, .dst = i, .src = mask.dst };
            },
            .store_widened_bytes => |c| blk: {
                // Eight input bytes spread across both words of the destination.
                try steps.append(scratch, .{ .op = .copy, .dst = c.dst, .src = c.src, .bytes = 8, .offset = .any });
                break :blk .{ .op = .move, .dst = i, .src = c.dst };
            },
            inline .copy_bytes, .comptime_move, .snapshot_bytes => |c, tag| blk: {
                if (tag == .copy_bytes and c.error_identity) continue;
                const len = if (@hasField(@TypeOf(c), "bytes")) c.bytes else @backingInt(c.mask_width);
                if (len != 0) try steps.append(scratch, .{
                    .op = .copy,
                    .dst = c.dst,
                    .src = c.src,
                    .bytes = len,
                    .variant = if (tag == .copy_bytes) c.variant else null,
                    .refinement = if (tag == .copy_bytes and c.union_copy) .union_word else .none,
                    .line = Step.storeLine(v),
                });
                break :blk .{ .op = .move, .dst = i, .src = c.dst };
            },
            .copy, .check_exact, .nonnegative, .widen, .widen_signed => |src| .{ .op = .move, .dst = i, .src = src },
            .float_compare => continue,
            .float_cast => |src| .{ .op = .move, .dst = i, .src = src, .offset = .any },
            .float_binary => |op| blk: {
                try steps.append(scratch, .{ .op = .move, .dst = i, .src = op.rhs, .offset = .any });
                break :blk .{ .op = .move, .dst = i, .src = op.lhs, .offset = .any };
            },
            .mul_add => |operands| {
                for (operands) |src| try steps.append(scratch, .{ .op = .move, .dst = i, .src = src, .offset = .any });
                continue;
            },
            inline .extended_binary, .extended_unary, .extended_mul_add, .extended_cast, .extended_widen, .extended_narrow => |op, tag| {
                // Either result word can carry bits from any input word.
                for (op.args) |src| try steps.append(scratch, .{ .op = .move, .dst = i, .src = src, .offset = .any });
                if (tag != .extended_narrow) try steps.append(scratch, .{ .op = .move, .dst = i + 1, .src = i });
                continue;
            },
            .narrow => |op| .{ .op = .move, .dst = i, .src = op.operand, .offset = .any, .refinement = if (op.checked and op.bits <= 8) .checked_byte else .none },
            inline .narrow_signed, .unary, .shift, .float_from_int, .int_from_float, .float_unary => |op| .{ .op = .move, .dst = i, .src = op.operand, .offset = .any },
            .bounds => |b| blk: {
                bound = i;
                break :blk .{ .op = .move, .dst = i, .src = b.index };
            },
            .poison => |op| .{ .op = .move, .dst = i, .src = op.dst },
            .binary => |op| blk: {
                if (op.pointer_check == .distance) break :blk .{ .op = .distance, .dst = i, .src = op.lhs, .bytes = op.rhs };
                if (op.op != .add and op.op != .sub_wrap and op.op != .sub and op.op != .add_wrap and op.op != .bit_or and op.op != .bit_and and op.op != .xor) continue;
                if (op.pointer_check != .offset and f.values[op.rhs].kind != .constant) try steps.append(scratch, .{ .op = .move, .dst = i, .src = op.rhs, .offset = .any });
                // A slice length subtracts its start from the checked end.
                // As with a checked u8 cast, a whole stack address cannot
                // survive a byte-sized bound, but masked fragments can.
                if (op.op == .sub and f.values[op.rhs].kind == .constant) if (bound) |check| {
                    const b = f.values[check].kind.bounds;
                    const len = f.values[b.len].kind;
                    if (b.index == op.lhs and len == .constant and len.constant <= std.math.maxInt(u8))
                        break :blk .{ .op = .move, .dst = i, .src = op.lhs, .offset = .any, .refinement = .checked_byte };
                };
                // A checked index into a small array cannot touch adjacent
                // fields. Keep every possible offset within insert's budget.
                if (op.pointer_check == .offset and op.op == .add) if (bound) |check| {
                    const b = f.values[check].kind.bounds;
                    const len = f.values[b.len].kind;
                    const scaled = f.values[op.rhs].kind;
                    if (!b.inclusive and len == .constant and len.constant > 0 and len.constant <= 4 and
                        scaled == .binary and scaled.binary.op == .mul and scaled.binary.lhs == b.index)
                    {
                        const size = f.values[scaled.binary.rhs].kind;
                        if (size == .constant and size.constant <= 8) {
                            for (0..len.constant) |k| try steps.append(scratch, .{ .op = .move, .dst = i, .src = op.lhs, .offset = .from(k * size.constant) });
                            continue;
                        }
                    }
                };
                var offset: Offset = switch (op.op) {
                    .add, .add_wrap => .increment(f.values, op.rhs),
                    .sub, .sub_wrap => if (f.values[op.rhs].kind == .constant) .from(0 -% f.values[op.rhs].kind.constant) else .any,
                    else => .any,
                };
                if (op.pointer_check == .offset and op.op == .add) {
                    if (offset == .any) offset = .forward;
                    // A cursor stored back into its own slot can advance
                    // repeatedly. Keep its stride before widening merges
                    // neighboring fields such as slice pointers and lengths.
                    const stride = @backingInt(offset);
                    if (stride > 8 and stride <= std.math.maxInt(i16) and i + 1 < f.blocks[bi].end) {
                        const src = f.values[op.lhs].kind;
                        const dst = f.values[i + 1].kind;
                        if (src == .load and dst == .store and dst.store.value == i and
                            src.load.ptr == dst.store.ptr and src.load.offset == dst.store.offset)
                            offset = @fromBackingInt(stride << 16);
                    }
                }
                break :blk .{ .op = .move, .dst = i, .src = op.lhs, .offset = offset, .variant = op.variant, .field_key = op.field_key, .refinement = if (op.pointer_check == .parent) .parent else .none };
            },
            .call => |c| blk: {
                if (c.variadic or c.abi.extended_result != null) return null;
                const binding = if (c.target == null) borrow.bindingIndex(bindings, i) orelse return null else null;
                const shape = if (binding == null) shape: {
                    if (cb >= indirect.len) return null;
                    defer cb += 1;
                    break :shape indirect[cb].shape;
                } else null;
                const known = for (0..c.len) |slot| {
                    if (Guard.known(f, i, @intCast(slot))) |g| break g;
                } else null;
                var expanded = false;
                const guarded = if (binding) |b| check: {
                    if (!@hasField(@TypeOf(bindings[b]), "dependency")) break :check true;
                    const dep = bindings[b].dependency;
                    expanded = dep.check_expanded != null;
                    break :check dep.check_retention != null or expanded or dep.expanded_borrow != null;
                } else indirect[cb - 1].guarded;
                const method = if (binding == null) indirect[cb - 1].allocator else null;
                const allocator = if (method) |op| borrow.Handles.allocatorMethod(f, i, op) else null;
                const expanded_end = if (expanded) @max(i + 1, repeat_end) else 0;
                const receiver_method = method: {
                    if (binding != null or c.len == 0) break :method false;
                    // A handle can pass its context instead of the record
                    // itself. Both loads must come from the same handle.
                    if (borrow.Handles.methodCall(f, i) != null) break :method true;
                    if (!indirect[cb - 1].record_receiver) break :method false;
                    const target = f.values[c.target.?].kind;
                    if (target != .load) break :method false;
                    const table = f.values[target.load.ptr].kind;
                    break :method table == .load and table.load.ptr == f.arguments[c.start];
                };
                const stderr: @FieldType(Call, "stderr") = check: {
                    const b = binding orelse break :check .none;
                    if (!@hasField(@TypeOf(bindings[b]), "stderr_loan")) break :check .none;
                    if (bindings[b].stderr_loan != null) break :check .scoped;
                    const symbol = bindings[b].decl.symbol;
                    if (std.mem.eql(u8, symbol, "std:Io.zig:LockedStderr:clear")) break :check .clear;
                    if (c.len != 3 or !std.mem.eql(u8, symbol, "std:debug.zig:lockStderr")) break :check .none;
                    const scope: Scope = .{ .receiver = null, .success = @intCast(bi), .after = i };
                    break :check if (try scope.released(scratch, f, bindings)) .debug else .none;
                };
                try calls.append(scratch, .{
                    .binding = binding,
                    .shape = shape,
                    .receiver_method = receiver_method,
                    .start = @intCast(args.items.len),
                    .len = c.len,
                    .known = known,
                    .requires = conditions[i],
                    .guarded = guarded,
                    .scoped_link = if (binding) |b| @hasField(@TypeOf(bindings[b]), "scoped_link") and bindings[b].scoped_link else false,
                    .stderr = stderr,
                    .expanded_end = expanded_end,
                    .allocator = allocator,
                    .allocator_param = if (allocator != null) param: {
                        const dispatch = borrow.Handles.dispatch(f, i) orelse break :param null;
                        break :param dispatch.slot;
                    } else null,
                });
                try args.appendSlice(scratch, f.arguments[c.start..][0..c.len]);
                break :blk .{ .op = .call, .dst = i, .src = @intCast(calls.items.len - 1) };
            },
            .word_math => |m| {
                // Any input limb can affect any output limb. Only the contents
                // flow into dst; the helper returns a numeric status.
                for (m.args[1..]) |src| try steps.append(scratch, .{
                    .op = .copy,
                    .dst = m.args[0],
                    .src = src,
                    .offset = .any,
                    .bytes = @intCast(m.plan.bytes()),
                });
                continue;
            },
            .divmod, .client_request, .cpuid, .xcr0, .binary_dwords => continue,
            // CPUID's other three registers carry hardware data just like EAX.
            .packed_lane => |lane| if (f.values[i - lane].kind == .cpuid) continue else return null,
            else => return null,
        };
        try steps.append(scratch, next);
    }
    if (cb != indirect.len) return null;
    const exits = steps.items.len;
    for (f.blocks) |block| switch (block.exit) {
        .ret => |ref| try steps.append(scratch, .{ .op = .result, .dst = 0, .src = ref }),
        .jump => |j| {
            const first = f.blocks[j.target - 1].end;
            for (0..j.len) |k| try steps.append(scratch, .{
                .op = .move,
                .dst = first + @as(Ref, @intCast(k)),
                .src = if (j.len == 1) j.value else f.arguments[j.value + k],
            });
        },
        .enter, .repeat => |j| {
            const first = f.blocks[j.target - 1].end;
            for (f.arguments[j.start..][0..j.len], 0..) |src, k| try steps.append(scratch, .{ .op = .move, .dst = first + @as(Ref, @intCast(k)), .src = src });
        },
        .branch, .trap => {},
    };
    // Moves follow definition order except at joins and loop headers.
    // Assume every incoming block value and load can carry an address
    // (a byte-copy load can be emitted late, at its store). Never use
    // the width of an integer operation to rule out an address.
    const possible = try scratch.alloc(bool, f.values.len);
    @memset(possible, false);
    for (steps.items[exits..]) |step| if (step.op == .move) {
        possible[step.dst] = true;
    };
    for (steps.items) |step| switch (step.op) {
        .argument, .stack, .external, .load, .call => possible[step.dst] = true,
        .move, .distance, .store, .copy, .result => {},
    };
    var kept: usize = 0;
    var observable = false;
    for (steps.items) |step| {
        switch (step.op) {
            .move, .distance => {
                if (!possible[step.src] and (step.op != .distance or !possible[step.bytes])) continue;
                possible[step.dst] = true;
            },
            .store, .copy, .result => {
                if (!possible[step.src]) continue;
                observable = true;
            },
            .call => observable = true,
            .argument, .stack, .external, .load => {},
        }
        steps.items[kept] = step;
        kept += 1;
    }
    if (!observable) return &empty;
    // Transfer analysis can omit narrow reads and trap-only paths. A dead
    // field proof needs every read and must not revisit a call in a loop.
    const complete = for (f.blocks) |block| switch (block.exit) {
        .ret, .branch => {},
        else => break false,
    } else for (f.values) |v| switch (v.kind) {
        .parameter, .constant, .alloc, .data, .store, .poison, .trace_push, .widen => {},
        .call => |c| if (c.target != null) break false,
        .load => if (v.width != .qword) break false,
        .binary => |b| if (b.op != .add or (b.pointer_check == .offset and f.values[b.rhs].kind != .constant)) break false,
        else => break false,
    } else true;
    const body: Frame = .{
        .count = @intCast(f.values.len),
        .steps = steps.items[0..kept],
        .args = args.items,
        .calls = calls.items,
        .interiors = interiors.items,
        .rounding = .detect(f, calls.items),
        .complete_uses = complete,
    };
    const owned = try body.clone(a);
    return owned;
}

// A summary never mentions a stack object. Input words and their contents
// remain distinct until the caller supplies the actual arguments.
const outside = ir.max_arguments;
const result = outside + 1;
const local = result + 1;
// Only stack addresses can receive the mark. It travels with the copy
// exposed by a checked call, not the original owner or unrelated stores.
const loan: u32 = 1 << 31;

// An allocator context is either one exact field of an input record
// (slot:offset), or a local arena (high bit and allocation index). Only
// the former can identify storage after substitution into another frame.
const Owner = enum(u32) {
    none = 0xffffffff,
    _,

    const stack = 1 << 31;

    fn isLocal(owner: Owner) bool {
        return owner != .none and @backingInt(owner) & stack != 0;
    }

    fn identify(values: []const Address) Owner {
        if (values.len == 0) return .none;
        const p = values[0];
        for (values[1..]) |other| if (!p.eql(other)) return .none;
        if (p.offset != .zero or p.first != .direct) return .none;
        if (p.base >= local and p.arena_context) return @fromBackingInt(stack | p.allocation());
        if (p.base >= outside or @backingInt(p.via) >= 0x10000) return .none;
        return @fromBackingInt((p.base << 16) | @backingInt(p.via));
    }
};
const Address = struct {
    base: Ref,
    // One load uses via alone. Two use first then via, so a counter
    // in a nested record need not borrow every pointer beside it.
    via: Offset = .direct,
    offset: Offset = .zero,
    first: Offset = .direct,
    // A third read promotes the two-load path to .deeper. Keep the
    // ordered prefix separate from the fields a recursive tail can visit.
    second: Offset = .direct,
    third: Offset = .direct,
    links: u8 = 0,
    // A callback receiver may be the argument, its field, or a field of
    // that field. Keep the required room on the corresponding object.
    prefix: u16 = 0,
    child_prefix: u16 = 0,
    grandchild_prefix: u16 = 0,
    // An input can both require a parent and project a different field.
    // Keep the required key through offsets, the projected key only on
    // the field address itself. Zero leaves either identity unknown.
    field_key: u8 = 0,
    projected: u8 = 0,
    data: bool = false,
    numeric_field: bool = false,
    // A snapshot carries its source tag to the paired store. A checked
    // capture of a copied argument defers the tag test to the caller.
    snapshot: ?u8 = null,
    union_input: bool = false,
    capture: ?u8 = null,
    fragment_only: bool = false,
    // A handle word describes one store into a local wrapper. A backing
    // candidate or a load from it can cross calls before we see that store.
    allocator: enum { none, handle, backing, contents } = .none,
    // Offset within a fresh extent, independent of where in a stack
    // buffer the allocator placed it. Raw aliases still use offset.
    relative: Offset = .any,
    owner: Owner = .none,
    arena_context: bool = false,
    // An inline buffer can alias the context only for a custom vtable.
    // Keep that condition on paths rooted at the incoming handle.
    library_table: bool = false,
    inline_context: bool = false,
    // The local shadow supplies the installed buffer. All other fields
    // still refer to the external writer, including stores to the descriptor.
    scoped_writer: bool = false,

    // After the first load, any second load and all deeper loads
    // together denote exactly the descendants of that first pointer.
    inline fn destinationPath(p: *const Address) Offset {
        if (p.first != .direct and (p.via == .any or p.via == .deeper)) return .deep;
        return p.via;
    }

    inline fn eql(p: Address, q: Address) bool {
        return p.sameSource(q) and p.via == q.via and p.offset == q.offset and p.relative == q.relative and p.first == q.first;
    }

    inline fn sameSource(p: *const Address, q: Address) bool {
        return p.links == q.links and p.sameOrigin(&q);
    }

    inline fn sameOrigin(p: *const Address, q: *const Address) bool {
        // Most paths differ in the load prefix. Return directly rather than
        // threading that mismatch through every remaining boolean in Debug.
        if (p.base != q.base or p.second != q.second or p.third != q.third) return false;
        if (p.prefix != q.prefix or p.child_prefix != q.child_prefix or p.grandchild_prefix != q.grandchild_prefix) return false;
        if (p.field_key != q.field_key or p.projected != q.projected or p.data != q.data or p.numeric_field != q.numeric_field) return false;
        if (p.fragment_only != q.fragment_only or p.allocator != q.allocator) return false;
        if (p.snapshot != q.snapshot or p.capture != q.capture or p.union_input != q.union_input) return false;
        if (p.library_table != q.library_table or p.inline_context != q.inline_context) return false;
        return p.owner == q.owner and p.arena_context == q.arena_context and p.scoped_writer == q.scoped_writer;
    }

    // @fieldParentPtr requires storage before the receiver. Defer that
    // requirement through forwarded arguments until the owner is known.
    fn requirePrefix(p: Address, bytes: u16, field_key: u8) ?Address {
        if ((bytes == 0 and field_key == 0) or @backingInt(p.offset) >= 0x10000 or p.via == .deep or p.via == .deeper) return p;
        if (p.base >= local and p.offset.residue() < bytes) return null;
        if (field_key != 0 and p.projected != 0 and p.projected != field_key) return null;
        var value = p;
        if (p.base < outside and p.offset == .zero) {
            if (p.via == .direct and bytes >= p.prefix) value.field_key = field_key;
            const prefix = if (p.via == .direct) &value.prefix else if (p.first == .direct) &value.child_prefix else &value.grandchild_prefix;
            prefix.* = @max(prefix.*, bytes);
        }
        return value;
    }

    // A checked byte cast traps on a whole stack address. A symbolic
    // input may already be masked or truncated in its caller, so defer
    // the test until substitution, before applying any later arithmetic.
    fn transfer(p: Address, off: Offset, checked_byte: bool) ?Address {
        var value = p.shift(off);
        // Both a fixed positive displacement and a checked unsigned
        // pointer index still yield a whole address.
        // Masking and truncation lose that guarantee and use .any.
        if (checked_byte and (@backingInt(p.offset) <= std.math.maxInt(i16) or p.offset.forwardOnly())) {
            if (p.base >= local) return null;
            value.fragment_only = true;
        }
        return value;
    }

    fn shift(p: Address, off: Offset) Address {
        if (off == .zero or (p.base == outside and !p.scoped_writer)) return p;
        var shifted = p;
        shifted.projected = 0;
        shifted.offset = p.offset.plus(off);
        shifted.relative = p.relative.plus(off);
        return shifted;
    }

    fn checked(p: Address, guard: bool) Address {
        var copy = p;
        if (guard and p.base >= local) copy.base |= loan;
        return copy;
    }

    fn allocation(p: Address) Ref {
        return (p.base & ~loan) - local;
    }
};
const Effect = struct {
    to: Address,
    from: Address,
    line: u16 = Step.no_line,
    variant: ?u8 = null,
    requires: ?Guard = null,
    address_store: bool,
    stderr_install: bool = false,
    interior: bool = false,

    const buffer_offset: Offset = .from(@offsetOf(std.Io.File.Writer, "interface") + @offsetOf(std.Io.Writer, "buffer"));
    const writer_offset: Offset = .from(@offsetOf(std.Io.LockedStderr, "file_writer"));

    fn installsLink(e: Effect) bool {
        if (e.from.base != 1 or e.from.via != .direct or e.from.offset != .zero or e.to.base != 0 or e.to.first != .direct) return false;
        const List = std.DoublyLinkedList;
        const first = comptime Offset.from(@offsetOf(List, "first"));
        const last = comptime Offset.from(@offsetOf(List, "last"));
        return switch (e.to.via) {
            .direct => e.to.offset == first or e.to.offset == last,
            first => e.to.offset == Offset.from(@offsetOf(List.Node, "prev")),
            last => e.to.offset == Offset.from(@offsetOf(List.Node, "next")),
            else => false,
        };
    }

    fn installsBuffer(e: Effect) bool {
        return e.from.base == 1 and e.from.first == .direct and e.from.via == .direct and e.from.offset == .zero and
            e.to.base == 0 and e.to.first == .direct and e.to.via == writer_offset and e.to.offset == buffer_offset;
    }

    fn installsDebugBuffer(e: Effect) bool {
        return e.stderr_install and e.to.base == outside and e.from.base == 0 and e.from.via == .direct;
    }

    fn advancesInPlace(e: Effect) bool {
        return !e.address_store and e.to.base == e.from.base and e.to.first == .direct and
            e.to.via == e.from.first and e.to.offset == e.from.via and @backingInt(e.to.offset) < 0x10000 and
            (e.to.via == .direct or @backingInt(e.to.via) < 0x10000);
    }
};

const Set = std.ArrayList(Address);
const Relations = std.ArrayList(Effect);
const Error = Allocator.Error || error{TooComplex};

// One source address can reach many words of the same allocation. Keep
// bits 3..8 of each concrete destination as a bitmap index. The remaining
// bits identify its 512-byte block and byte alignment. Symbolic offsets
// stay singleton writes so their stride and residue survive unchanged.
const Write = struct {
    from: Address,
    block: Offset,
    words: u64,
    header: Offset = .any,
    variant: ?u8 = null,

    fn init(to: Offset, from: Address) Write {
        const raw = @backingInt(to);
        const word: u6 = if (raw < 0x10000) @truncate(raw >> 3) else 0;
        return .{ .from = from, .block = @fromBackingInt(@intCast(raw - @as(u32, word) * 8)), .words = @as(u64, 1) << word };
    }

    // Recover an indexed input read through a field-for-field local copy.
    // Mere byte overlap is insufficient: the stride must include the
    // original word's start, or the caller could miss a pointer fragment.
    fn loaded(w: *const Write, offset: Offset) Address {
        const stride: i32 = @intCast(offset.stride(.zero));
        if (stride <= 1 or offset == .any or w.from.first != .direct or @backingInt(w.from.via) >= 0x10000) return w.from;
        const field = init(w.from.via, w.from);
        if (field.block != w.block or field.words != w.words) return w.from;
        if (@mod(w.from.via.residue(), stride) != offset.residue()) return w.from;
        var value = w.from;
        value.via = offset;
        return value;
    }

    fn overlaps(w: *const Write, offset: Offset) bool {
        if (offset == .any or w.block == .any) return true;
        // With matching alignment a concrete read can hit just one bit.
        const raw = @backingInt(offset);
        const block = @backingInt(w.block);
        if (raw < 0x10000 and block < 0x10000 and raw & 7 == block & 7) {
            const delta = raw -% block;
            return delta < 512 and w.words & (@as(u64, 1) << @intCast(delta / 8)) != 0;
        }
        var bits = w.words;
        while (bits != 0) : (bits &= bits - 1) {
            const delta = @as(u32, @ctz(bits)) * 8;
            if (offset.overlaps(@fromBackingInt(@intCast(block + delta)))) return true;
        }
        return false;
    }
};
const Memory = std.ArrayList(Write);
const max_paths = 256;

fn write(a: Allocator, list: *Memory, offset: Offset, from: Address, variant: ?u8, header: Offset) Error!bool {
    var entry: Write = .init(offset, from);
    entry.variant = variant;
    entry.header = header;
    var siblings: usize = 0;
    const can_widen = (offset == .any or offset.forwardOnly()) and from.base < outside and from.via != .direct;
    for (list.items) |*old| {
        if (old.block != .any and old.block != entry.block) continue;
        if (old.from.base != from.base or old.from.links != from.links) continue;
        const widen = can_widen and old.block == offset and old.from.via != .direct and
            (from.first == .direct) == (old.from.first == .direct);
        if (!widen and (!old.from.via.covers(from.via) or !old.from.first.covers(from.first) or old.from.offset != from.offset)) continue;
        if (old.variant != variant or old.header != header or !old.from.sameOrigin(&from)) continue;
        // Every load in this range sees the same set of possible writes.
        // Keep the destination's lower bound while widening source fields
        // at the same depth of the same input, as in insert.
        if (widen) {
            siblings += 1;
            if ((old.from.via != from.via or old.from.first != from.first) and siblings <= 4) continue;
            const before = old.from;
            if (before.first != from.first) old.from.first = .any;
            if (before.via != from.via) old.from.via = if (from.first == .direct) .any else .deep;
            if (before.offset != from.offset) old.from.offset = .any;
            if (before.relative != from.relative) old.from.relative = .any;
            return !old.from.eql(before);
        }
        if (old.block == .any or old.words & entry.words != 0) {
            if (old.from.relative == .any or old.from.relative == from.relative) return false;
            old.from.relative = .any;
            return true;
        }
        // A new destination word needs its own, possibly narrower, source.
        if (old.from.first != from.first or old.from.via != from.via or old.from.relative != from.relative) continue;
        old.words |= entry.words;
        return true;
    }
    // A local can hold two complete input snapshots. Each symbolic word
    // has a distinct source, so the destination bitmap cannot combine them.
    if (list.items.len >= 2 * max_paths) return error.TooComplex;
    try list.append(a, entry);
    return true;
}

fn insert(a: Allocator, list: *Set, value: Address) Error!bool {
    var item = value;
    var siblings: usize = 0;
    for (list.items) |*old| {
        if (old.via != item.via or old.first != item.first) continue;
        if (!old.sameOrigin(&item)) continue;
        if (old.links != item.links) {
            // Only join recursive tails at the same ordered prefix. Zero
            // means the walk ends there. Append the wider set so callers
            // that have already processed the old paths see each new link.
            if (old.links == 0 or item.links == 0 or old.offset != item.offset or old.relative != item.relative) continue;
            item.links |= old.links;
            if (item.links == old.links) return false;
            continue;
        }
        if ((old.offset == .any or old.offset == item.offset) and (old.relative == .any or old.relative == item.relative)) return false;
        siblings += 1;
        // Advancing a cursor in a loop can change its position within the
        // extent even when its absolute offset is already unknown.
        if (siblings >= 4) {
            item.offset = .any;
            item.relative = .any;
        }
    }
    if (list.items.len >= max_paths) return error.TooComplex;
    try list.append(a, item);
    return true;
}

pub const Loan = union(enum) { descriptor: Ref, storage: Ref, expanded_result: Ref, expanded_slice: Ref, expanded_store: Ref };

pub const Node = struct {
    body: ?*const Frame,
    hidden_result: ?u8 = null,
    unused_inputs: borrow.Inputs = .empty,
    address_loans: borrow.Inputs = .empty,
    // Solve roots and their transitive callees. Other summaries stay unknown.
    root: bool = true,
    allocator_wrapper: ?u8 = null,
    allocator_input: bool = false,
    allocator_factory: enum { none, arena, buffer_first } = .none,
    library: bool,
    loan_roots: []const Loan = &.{},
    group_context: ?struct { tuples: []const Ref, slot: Ref, stable_end: Ref, capture: ?Ref = null } = null,
    // An empty target list denotes an unresolved call, not a no-op.
    targets: []const []const usize,

    pub fn init(body: ?*const Frame, targets: []const []const usize) Node {
        return .{ .body = body, .library = false, .targets = targets };
    }
};

// A helper may leave views of one stack buffer in dead fields of its caller's
// private record. The receiver itself and the installed pointer must not
// reach a second destination, including through a reload in the helper.
pub const Attachment = struct {
    slot: Ref,
    offset: Offset,
    last: Offset,

    const invalid: Attachment = .{ .slot = outside, .offset = .any, .last = .any };

    fn include(previous: ?Attachment, to: Address) Attachment {
        if (to.base >= outside or to.via != .direct or @backingInt(to.offset) > std.math.maxInt(i16)) return invalid;
        var field = previous orelse return .{ .slot = to.base, .offset = to.offset, .last = to.offset };
        if (to.base != field.slot) return invalid;
        if (@backingInt(to.offset) < @backingInt(field.offset)) field.offset = to.offset;
        if (@backingInt(to.offset) > @backingInt(field.last)) field.last = to.offset;
        return field;
    }

    // Include the gaps between views. A dynamic read must miss the entire span.
    fn overlaps(field: Attachment, read: Offset) bool {
        if (field.offset == field.last) return read.overlaps(field.offset);
        if (@backingInt(read) >= 0x10000) return true;
        return read.residue() + 8 > field.offset.residue() and read.residue() < field.last.residue() + 8;
    }

    fn isolated(field: Attachment, summary: Summary) bool {
        if (field.slot == outside or summary.unknown or summary.expanded_copy_end != 0) return false;
        for (summary.effects.items) |e| {
            if (e.from.base != field.slot) continue;
            if (e.from.via == .direct) return false;
            const first = if (e.from.first == .direct) e.from.via else e.from.first;
            if (!field.overlaps(first)) continue;
            // Updating counters inside the attached record is local to it.
            if (field.offset != field.last or e.from.first != field.offset or !e.advancesInPlace()) return false;
        }
        return true;
    }

    // Follow only direct calls and constant field projections. Every
    // alternative use of the address must be accounted for, even on error.
    fn cleanup(field: Attachment, nodes: []const Node, index: usize, slot: usize, budget: *usize) bool {
        if (budget.* == 0) return false;
        budget.* -= 1;
        const node = nodes[index];
        if (node.unused_inputs.isSet(slot)) return true;
        const body = node.body orelse return false;
        if (!body.complete_uses) return false;
        for (body.steps) |step| if (step.op == .argument and step.src == slot) {
            return field.readsDisjoint(nodes, node, step.dst, .zero, budget);
        };
        return false;
    }

    fn readsDisjoint(field: Attachment, nodes: []const Node, node: Node, ref: Ref, offset: Offset, budget: *usize) bool {
        const body = node.body.?;
        for (body.steps) |step| switch (step.op) {
            .argument, .stack, .external => {},
            .load => if (step.src == ref and field.overlaps(offset.plus(step.offset))) return false,
            .move => if (step.src == ref) {
                if (budget.* == 0 or @backingInt(step.offset) > std.math.maxInt(i16)) return false;
                budget.* -= 1;
                if (!field.readsDisjoint(nodes, node, step.dst, offset.plus(step.offset), budget)) return false;
            },
            .call => {
                const call = body.calls[step.src];
                for (body.args[call.start..][0..call.len], 0..) |arg, slot| if (arg == ref) {
                    const targets = node.targets[step.src];
                    if (offset != .zero or targets.len != 1 or !field.cleanup(nodes, targets[0], slot, budget)) return false;
                };
            },
            else => if (step.src == ref) return false,
        };
        return true;
    }

    pub fn contained(field: Attachment, nodes: []const Node, summaries: []const Summary, caller: usize, binding: usize) bool {
        const node = nodes[caller];
        const body = node.body orelse return false;
        if (!body.complete_uses or !summaries[caller].closed()) return false;
        const use = for (body.calls, 0..) |call, i| {
            if ((call.binding orelse continue) == binding) break i;
        } else return false;
        const call = body.calls[use];
        if (field.slot >= call.len) return false;
        const ref = body.args[call.start + field.slot];
        // A record constructor returns its hidden destination. No other
        // argument or result can alias this fresh stack allocation.
        var storage = ref;
        var init_call: ?Ref = null;
        for (body.steps) |step| if (step.op == .call and step.dst == ref) {
            const targets = node.targets[step.src];
            if (targets.len != 1 or !summaries[targets[0]].closed()) return false;
            const slot = nodes[targets[0]].hidden_result orelse return false;
            const init = body.calls[step.src];
            if (slot >= init.len) return false;
            storage = body.args[init.start + slot];
            init_call = step.src;
            var returned = false;
            for (summaries[targets[0]].effects.items) |e| {
                if (e.from.base == slot and e.to.base != result) return false;
                if (e.to.base != result) continue;
                if (e.from.base != slot or e.from.via != .direct or e.from.offset != .zero) return false;
                returned = true;
            }
            if (!returned) return false;
        };
        var fresh = false;
        var budget: usize = 32;
        for (body.steps) |step| switch (step.op) {
            .stack => if (step.dst == storage) {
                fresh = step.bytes >= @backingInt(field.last) + 8;
            },
            .argument, .external => {},
            .call => {
                const c = body.calls[step.src];
                for (body.args[c.start..][0..c.len], 0..) |arg, slot| {
                    if (arg != ref and arg != storage) continue;
                    if (step.src == use and slot == field.slot) continue;
                    const targets = node.targets[step.src];
                    if (targets.len != 1) return false;
                    if (step.src == init_call and slot == nodes[targets[0]].hidden_result.?) continue;
                    if (!field.cleanup(nodes, targets[0], slot, &budget)) return false;
                }
            },
            .load => if ((step.src == ref or step.src == storage) and field.overlaps(step.offset)) return false,
            else => if (step.src == ref or step.src == storage) return false,
        };
        return fresh;
    }
};

pub const Summary = struct {
    effects: Relations,
    unknown: bool,
    escapes: bool,
    loan_escapes: bool,
    guarded_escape: bool,
    guarded_call: ?u32 = null,
    retaining_store: ?struct { binding: u32, line: u32 } = null,
    store_escape: bool,
    first_escaped_alloc: Ref = std.math.maxInt(Ref),
    // Only a single direct destination can be discharged by a scoped owner.
    escape_destination: ?Ref = null,
    // The only escaped allocation, when it contains no further stack links.
    sole_escape: ?Ref = null,
    expanded_copy_end: Ref = 0,
    attachment: ?Attachment = null,
    scoped: bool = false,

    const empty: Summary = .{
        .effects = .empty,
        .unknown = false,
        .escapes = false,
        .loan_escapes = false,
        .guarded_escape = false,
        .store_escape = false,
    };

    pub fn closed(s: Summary) bool {
        return !s.unknown and !s.escapes;
    }

    pub fn privateField(s: Summary) ?Attachment {
        const field = s.attachment orelse return null;
        return if (field.isolated(s)) field else null;
    }

    // A self-store still defeats a strict privacy proof, but does not
    // transfer the loan to another owner. Other escapes set the minimum.
    pub fn containsLoans(s: Summary) bool {
        return !s.unknown and s.first_escaped_alloc == std.math.maxInt(Ref);
    }

    // An integer input can carry a caller's stack address. Unlike a typed
    // borrow, its lifetime isn't propagated through the return value.
    pub fn publishedInputWords(s: Summary) borrow.Inputs {
        var words: borrow.Inputs = .empty;
        for (s.effects.items) |e| {
            if (e.from.base < outside and e.from.via == .direct and !e.from.fragment_only) words.set(e.from.base);
        }
        return words;
    }

    // The entry point may update the value behind an argument but cannot
    // publish the packet or copy an address to a different owner.
    pub fn consumesPacket(s: Summary) bool {
        if (!s.closed()) return false;
        for (s.effects.items) |e| {
            if (e.from.base == outside) continue;
            if (e.from.base != 0 or e.from.first == .direct or !e.advancesInPlace()) return false;
        }
        return true;
    }

    // With only a by-value Allocator input, a table in a fresh extent is
    // private if no pointer leaves the allocations. A return, a publication
    // or a write through an existing remap input defeats that proof.
    fn privateAllocations(s: Summary) bool {
        if (!s.closed()) return false;
        for (s.effects.items) |e| {
            if (e.to.allocator != .backing) return false;
            if (e.from.base != outside and e.from.first == .direct) return false;
        }
        return true;
    }

    // Substitution can resolve fields of a copied argument that the call
    // instruction alone cannot identify as static. Require the call to be
    // present (trap-only paths are omitted). A fallback allocation stored
    // outside the frame has no loan once both ends are independent of any
    // owner. Stack alternatives escape and input alternatives stay symbolic.
    pub fn closesCall(s: Summary, body: ?*const Frame, binding: usize) bool {
        if (!s.closed()) return false;
        for (s.effects.items) |e| {
            if (e.from.base != outside or e.to.base != outside or e.from.owner != .none or e.to.owner != .none) return false;
        }
        for ((body orelse return false).calls) |call| {
            if ((call.binding orelse continue) == binding) return true;
        }
        return false;
    }

    pub fn consumes(s: Summary, expanded: bool) bool {
        return !s.unknown and !s.guarded_escape and !(expanded and s.store_escape) and s.first_escaped_alloc >= s.expanded_copy_end;
    }

    // Updating an input from itself does not publish it to another owner.
    // Sema tracks returned borrows separately, including indirect results.
    pub fn published(s: Summary, hidden_result: ?u8) borrow.Inputs {
        return s.publishedLoans(hidden_result, .empty, .empty);
    }

    pub fn publishedLoans(s: Summary, hidden_result: ?u8, byte_slice_starts: borrow.Inputs, leading_slices: borrow.Inputs) borrow.Inputs {
        if (s.unknown) return .full;
        var inputs: borrow.Inputs = .empty;
        for (s.effects.items) |e| {
            if (e.from.base >= outside or e.to.base == e.from.base or e.to.base == result) continue;
            if (e.from.fragment_only) continue;
            if (hidden_result) |slot| if (e.to.base == slot and e.to.via == .direct) continue;
            // A byte slice lends its address, not its length or the data
            // copied from it. Consecutive slices have distinct start slots.
            // Keep the effects themselves for substitution into callers.
            if (e.from.base != 0 and byte_slice_starts.isSet(e.from.base - 1)) continue;
            if (e.from.via != .direct and byte_slice_starts.isSet(e.from.base)) continue;
            // Parent recovery exposes the owner's own address and the
            // pointer fields it contains. The objects past those pointers
            // have separate owners. Keep their effects for substitution
            // when a caller supplies the actual storage.
            if (e.from.first != .direct) continue;
            // A by-value record copied into an erased tuple loses the typed
            // load of its leading slice's length. Check for overwrites just
            // as for an explicit numeric field load.
            if (e.from.numeric_field or (e.from.via == Offset.from(8) and leading_slices.isSet(e.from.base))) {
                for (s.effects.items) |write_effect| {
                    if (write_effect.to.base != e.from.base or write_effect.from.base != e.from.base) continue;
                    if (write_effect.from.numeric_field or write_effect.from.first != .direct) continue;
                    if (write_effect.to.via == .direct and write_effect.to.offset.overlaps(e.from.via)) break;
                } else continue;
            }
            inputs.set(e.from.base);
        }
        return inputs;
    }
};

const Scan = struct {
    // Index the ordered effects by the fields that never widen. Slots hold
    // index + 1 so zero is empty. At most half are occupied, even at the cap.
    // Each full input copy can contribute max_paths distinct transfers.
    // Combining the ELF loader's callees needs more than five such sets.
    const max_effects = 8 * max_paths;
    const Slot = std.math.IntFittingRange(0, 2 * max_effects - 1);
    effect_slots: [2 * max_effects]u16 = @splat(0),
    applied: [64]Applied = undefined,
    applied_mask: u64 = 0,
    current: Step = undefined,
    scratch: Allocator,
    arena: Allocator,
    values: []Set,
    memory: []Memory,
    allocations: []Allocation,
    summary: *Summary,
    known_slots: borrow.Inputs,
    guarded: bool = false,
    changed: bool = false,
    row: Row = .{},
    progress: bool = false,
    memory_version: usize = 0,
    requires: ?Guard = null,
    inputs: Set = .empty,
    outputs: Set = .empty,
    intermediate: Set = .empty,
    children: Set = .empty,
    contexts: Set = .empty,
    copied: std.ArrayList(struct { offset: Offset, from: Address }) = .empty,

    // One destination crossed with every source of a single effect. For
    // symbolic destinations these stores only expose effects and repeat
    // escape marks. Record what every matched slot already covers.
    const Row = struct {
        any_second: bool = true,
        any_third: bool = true,
        links: u8 = 0xff,

        fn covers(r: Row, prev: Address, to: Address) bool {
            // Preserve every lookup, including the precise field bits in
            // the first max_paths slots and the zero-length tail class.
            if (to.base >= outside or to.via != .deeper or (prev.links == 0) != (to.links == 0)) return false;
            if (prev.second.fieldBit() != to.second.fieldBit() or prev.third.fieldBit() != to.third.fieldBit()) return false;
            if (to.links & ~r.links != 0) return false;
            var key = to;
            key.links = prev.links;
            if (r.any_second) key.second = prev.second;
            if (r.any_third) key.third = prev.third;
            return key.eql(prev);
        }
    };

    const Allocation = struct {
        size: u32 = 0,
        lent: bool = false,
        scoped_buffer: bool = false,
        arena_use: ?ArenaUse = null,
        reach: enum { unseen, escaped, borrowed } = .unseen,
    };

    // The backing can outlive the local arena. Publishing it exposes the
    // handle only if that same arena stored its handle there, in either order.
    const ArenaUse = enum { stored_handle, published_backing };

    fn arenaUse(s: *Scan, arena: Ref, use: ArenaUse) void {
        const previous = s.allocations[arena].arena_use;
        s.allocations[arena].arena_use = use;
        if (previous == null or previous == use) return;
        s.summary.attachment = Attachment.invalid;
        s.summary.first_escaped_alloc = @min(s.summary.first_escaped_alloc, arena);
        s.summary.guarded_escape = true;
    }

    // An escape matters to this loan if the published object and the
    // loan can reach the same stack allocation. Follow both graphs
    // after convergence: a later store can add a link to either object.
    fn loanEscapes(s: *Scan, roots: []const Loan) !bool {
        var work: std.ArrayList(Ref) = .empty;
        for (roots) |entry_point| {
            // The caller tracks the returned slice as a borrow of its inputs.
            // The expansion boundary below checks the callee's own storage.
            if (entry_point == .expanded_slice) continue;
            const root = switch (entry_point) {
                inline else => |ref| ref,
            };
            if (root >= s.values.len or s.values[root].items.len == 0) return true;
            for (s.values[root].items) |p| {
                // A data symbol cannot name this frame. Loading through it
                // still produces an unknown external value, not a symbol.
                if (entry_point == .storage and p.data) continue;
                if (p.base < local) return true;
                const i = p.allocation();
                if (s.allocations[i].reach == .escaped) return true;
                // An inline array lives in the loan itself. A descriptor
                // also needs a traceable backing address.
                if (entry_point == .descriptor) {
                    for (s.memory[i].items) |entry| {
                        if (entry.from.base >= local) break;
                    } else {
                        // Input paths survive substitution into callers. A
                        // store through an alias could make a later load
                        // recover this frame's scratch instead.
                        if (s.memory[i].items.len == 0) return true;
                        for (s.memory[i].items) |entry| if (entry.from.base >= outside) return true;
                        for (s.summary.effects.items) |e| if (e.to.base < outside) return true;
                    }
                }
                s.allocations[i].reach = .borrowed;
            }
        }
        for (s.allocations, 0..) |a, i| {
            if (a.reach != .unseen) try work.append(s.scratch, @intCast(i));
        }
        while (work.pop()) |i| {
            const reach = s.allocations[i].reach;
            for (s.memory[i].items) |entry| {
                if (entry.from.base < local) continue;
                const j = entry.from.allocation();
                const child = &s.allocations[j];
                if (child.reach == reach) continue;
                if (child.reach != .unseen) return true;
                child.reach = reach;
                try work.append(s.scratch, j);
            }
        }
        return false;
    }

    // Methods on the same receiver often repeat the same field transfers.
    // With one actual address and no other argument or result involved,
    // only a change to local memory or loans can change the substitution.
    // Summary flags and exposed effects only grow, so replay adds nothing.
    const Applied = struct { receiver: Address, effect: Effect, guarded: bool, expanded: bool, requires: ?Guard };

    fn repeated(s: *Scan, c: Call, args: []const Ref, e: Effect) bool {
        if (e.to.owner != .none or e.from.owner != .none) return false;
        if (e.from.base != e.to.base or e.from.base >= args.len) return false;
        // Only two indirect paths can produce a large cross product.
        if (e.from.via == .direct or e.to.via == .direct) return false;
        const actual = s.values[args[e.from.base]].items;
        if (actual.len != 1) return false;
        const hash = @backingInt(e.from.via) *% 0x9e3779b1 +% @backingInt(e.to.via) *% 0x85ebca77;
        const index: u6 = @intCast(hash >> 26);
        const bit = @as(u64, 1) << index;
        const key: Applied = .{ .receiver = actual[0], .effect = e, .guarded = c.guarded, .expanded = c.expanded_end != 0, .requires = c.requires };
        if (s.applied_mask & bit != 0 and std.meta.eql(s.applied[index], key)) return true;
        s.applied_mask |= bit;
        s.applied[index] = key;
        return false;
    }

    fn add(s: *Scan, dst: Ref, p: Address) !void {
        if (try insert(s.scratch, &s.values[dst], p.checked(s.guarded))) s.progress = true;
    }

    fn read(s: *Scan, into: *Set, p: Address, numeric_field: bool) !void {
        if (p.base < local) {
            if (p.scoped_writer and p.offset == Effect.buffer_offset) return;
            // A widened destination may already denote every depth from
            // two onwards. Another load stays within those descendants.
            const promote = p.first != .direct and p.via != .deep and p.via != .deeper;
            _ = try insert(s.scratch, into, if (p.base == outside) .{ .base = outside } else .{
                .base = p.base,
                .first = if (p.first == .direct) p.via else p.first,
                .via = if (p.first == .direct) p.offset else if (promote) .deeper else p.via,
                .second = if (promote) p.via else p.second,
                .third = if (promote) p.offset else p.third,
                .links = if (p.via == .deeper) p.links | p.offset.fieldBit() else 0,
                .prefix = p.prefix,
                .field_key = p.field_key,
                .child_prefix = p.child_prefix,
                .grandchild_prefix = p.grandchild_prefix,
                .numeric_field = numeric_field,
                .inline_context = p.inline_context,
                .capture = if (p.via == .direct) p.capture else null,
                .allocator = if (p.first != .direct and (p.allocator == .backing or p.allocator == .contents)) .contents else .none,
            });
            return;
        }
        try s.readLocal(p, .{ .load = into });
    }

    // A matching callback may expect a larger enclosing record. Its
    // trailing fields cannot alias even an indexed store to this receiver.
    // Zero leaves synthetic allocations unbounded.
    fn pastReceiver(s: *const Scan, p: Address) bool {
        if (s.current.op != .call or @backingInt(p.offset) >= 0x10000) return false;
        const size = s.allocations[p.allocation()].size;
        return size != 0 and p.offset.residue() >= size;
    }

    // A load collects values. A local copy also needs their positions,
    // before any destination write can change the source allocation.
    fn readLocal(s: *Scan, p: Address, request: union(enum) { load: *Set, copy: u32 }) !void {
        if (request == .load and s.pastReceiver(p)) return;
        const checked = p.base & loan != 0 or s.allocations[p.allocation()].lent;
        for (s.memory[p.allocation()].items) |*e| {
            if (s.current.variant != null and e.variant != null and s.current.variant != e.variant) continue;
            switch (request) {
                .load => |set| if (e.overlaps(p.offset)) {
                    if (!e.header.overlaps(p.relative)) continue;
                    var value = e.loaded(p.offset).checked(checked);
                    if (s.current.refinement == .union_word) value.snapshot = e.variant;
                    if (value.union_input) {
                        value.capture = s.current.variant;
                        value.union_input = false;
                    }
                    _ = try insert(s.scratch, set, value);
                },
                .copy => |bytes| {
                    var from = e.from.checked(checked);
                    from.union_input = false;
                    var bits = e.words;
                    while (bits != 0) : (bits &= bits - 1) {
                        const field: Offset = @fromBackingInt(@intCast(@backingInt(e.block) + @as(u32, @ctz(bits)) * 8));
                        const off = copyOffset(p.offset, field, bytes) orelse continue;
                        try s.copied.append(s.scratch, .{ .offset = off, .from = from });
                    }
                },
            }
        }
    }

    fn copyOffset(start: Offset, field: Offset, bytes: u32) ?Offset {
        const delta = field.residue() - start.residue();
        if (start.forwardOnly() and @backingInt(field) < 0x10000 and delta < -7) return null;
        if (field.forwardOnly() and @backingInt(start) < 0x10000) {
            if (delta >= bytes) return null;
            return .atLeast(@min(@max(delta, 0), bytes -| 8));
        }
        if (start == .any or field == .any or start.forwardOnly() or field.forwardOnly()) return .forward;
        const stride: i32 = @intCast(start.stride(field));
        // A pointer may start up to seven bytes before the copied span.
        const first = if (stride == 0) delta else @mod(delta + 7, stride) - 7;
        if (first < -7 or first >= bytes) return null;
        if (stride != 0 and first + stride < bytes) {
            if (stride <= 8) return .any;
            const bias: u32 = @intCast(@mod(first, stride));
            return @fromBackingInt(@intCast((@as(u32, @intCast(stride)) << 16) | bias));
        }
        // Memory tracks whole words. Keep a partial word inside the span
        // when possible, without losing any of the bytes that did move.
        return .from(@min(@max(first, 0), bytes -| 8));
    }

    fn copy(s: *Scan, step: Step) !void {
        // A capture's tag constrains the source, never the new array.
        s.current.variant = null;
        for (s.values[step.src].items) |p| {
            if (p.base >= local) {
                s.copied.clearRetainingCapacity();
                s.current.variant = step.variant;
                try s.readLocal(p, .{ .copy = step.bytes });
                s.current.variant = null;
                for (s.values[step.dst].items) |to| for (s.copied.items) |item| {
                    try s.store(to.shift(item.offset).shift(step.offset), item.from.shift(step.offset));
                };
                continue;
            }
            // Symbolic inputs have no writes to enumerate. Bound their
            // paths by the set budget and widen enormous spans instead.
            const words = (step.bytes - 1) / 8 + 1;
            const widen = words > max_paths;
            for (0..if (widen) 1 else words) |i| {
                const off: Offset = if (widen) .forward else .from(@min(i * 8, step.bytes -| 8));
                s.inputs.clearRetainingCapacity();
                try s.read(&s.inputs, p.shift(off), false);
                for (s.values[step.dst].items) |to| for (s.inputs.items) |from| {
                    var value = from.shift(step.offset);
                    value.union_input = step.refinement == .union_word and !widen and to.base >= local and
                        p.via == .direct and p.offset == .zero and p.base < outside;
                    try s.store(to.shift(off).shift(step.offset), value);
                };
            }
        }
    }

    fn readLinks(s: *Scan, into: *Set, p: Address, numeric_field: bool, links: u8) !void {
        if (links == 0xff) return s.read(into, p.shift(.any), numeric_field);
        var bits = links;
        while (bits != 0) : (bits &= bits - 1) try s.read(into, p.shift(.from(@as(u32, @ctz(bits)) * 8)), numeric_field);
    }

    fn descendants(s: *Scan, into: *Set, p: Address, numeric_field: bool, links: u8) !void {
        const first = into.items.len;
        try s.readLinks(into, p, numeric_field, links);
        var i = first;
        while (i < into.items.len) : (i += 1) try s.readLinks(into, into.items[i], numeric_field, links);
    }

    inline fn effectSlot(s: *Scan, e: *const Effect) *u16 {
        // Keep distinct destination fields and first loads separate. Reading
        // the same offset through two pointers doesn't read a third pointer.
        // Use the high bits of the products: field offsets are often aligned.
        const path = e.to.destinationPath();
        const dst = e.to.base ^ @backingInt(if (e.to.via == .direct) e.to.offset else path);
        const src = e.from.base ^ @backingInt(e.from.via);
        // Recursive summaries often share the first load. The later source
        // fields can widen only within the same fieldBit equivalence class.
        const second: u32 = e.from.second.fieldBit();
        const third: u32 = e.from.third.fieldBit();
        const hash = dst *% 0x9e3779b1 +% src *% 0x85ebca77 +% @backingInt(e.from.first) *% 0xc2b2ae3d +%
            second *% 0x27d4eb2f +% third *% 0x165667b1;
        var i: Slot = @intCast(hash >> (32 - @bitSizeOf(Slot)));
        while (s.effect_slots[i] != 0) : (i +%= 1) {
            const old = &s.summary.effects.items[s.effect_slots[i] - 1];
            if (old.to.base != e.to.base or old.from.base != e.from.base) continue;
            if (old.from.via != e.from.via or old.from.first != e.from.first) continue;
            if (old.from.second.fieldBit() != second or old.from.third.fieldBit() != third) continue;
            if (old.to.destinationPath() != path) continue;
            if (e.to.via == .direct and old.to.offset != e.to.offset) continue;
            // Reserve one path budget for distinguishing link fields.
            // Beyond it, widen indirect destinations instead of taking
            // the product of all fields with every source path. Use
            // the entry's index so rebuilding the table agrees on replay.
            if (s.effect_slots[i] <= max_paths and (old.to.first.fieldBit() != e.to.first.fieldBit() or
                old.to.second.fieldBit() != e.to.second.fieldBit() or old.to.third.fieldBit() != e.to.third.fieldBit() or
                old.to.offset.fieldBit() != e.to.offset.fieldBit())) continue;
            if (old.interior == e.interior and old.variant == e.variant and
                old.to.inline_context == e.to.inline_context and old.from.inline_context == e.from.inline_context and
                old.from.capture == e.from.capture and old.to.capture == e.to.capture and
                old.to.allocator == e.to.allocator and old.from.allocator == e.from.allocator and
                (old.to.links == 0) == (e.to.links == 0) and (old.from.links == 0) == (e.from.links == 0) and
                old.to.owner == e.to.owner and old.from.owner == e.from.owner and
                (e.from.owner == .none or old.to.data == e.to.data) and
                old.to.field_key == e.to.field_key and
                (old.to.first == .direct) == (e.to.first == .direct) and
                std.meta.eql(old.requires, e.requires)) break;
        }
        return &s.effect_slots[i];
    }

    inline fn widenOffset(s: *Scan, old: *Offset, value: Offset) void {
        if (old.* == .any or old.* == value) return;
        old.* = .any;
        s.changed = true;
    }

    fn expose(s: *Scan, to: Address, from: Address) !void {
        // Publishing a fallback allocation also exposes its contents.
        if (to.base == outside and from.base == outside and from.allocator != .backing) return;
        // Advancing a descriptor in place creates no second copy. Decide
        // while both fields are known, before a caller widens their offsets.
        const in_place = to.base == from.base and to.via == .direct and from.first == .direct and to.offset == from.via and @backingInt(to.offset) < 0x10000;
        var e: Effect = .{ .to = to, .from = from, .requires = s.requires, .address_store = s.current.refinement != .in_place and !in_place and !from.numeric_field };
        e.stderr_install = s.current.refinement == .stderr_install;
        e.line = s.current.line;
        e.variant = s.current.variant;
        e.interior = s.current.refinement == .interior;
        // Keep the parent key even through indirect destinations. A
        // recursive callback can advance a slice on each call, so bound
        // distant first loads once the destination is already deep.
        if (to.via == .deeper and s.summary.effects.items.len >= max_paths and
            (@backingInt(from.first) < 0x10000 or from.first.forwardOnly()) and from.first.residue() >= 64)
        {
            e.from.first = .atLeast(64);
        }
        // Reuse an existing read of every field at this depth. The
        // destination, guard and remaining constraints still join below.
        const slot = lookup: {
            if (to.via == .direct or !Offset.any.covers(from.via)) break :lookup s.effectSlot(&e);
            e.from.via = .any;
            const any = s.effectSlot(&e);
            if (any.* != 0 or from.via == .any) break :lookup any;
            e.from.via = from.via;
            break :lookup s.effectSlot(&e);
        };
        if (slot.* != 0) {
            const old = &s.summary.effects.items[slot.* - 1];
            s.row.links &= old.to.links;
            if (old.to.second != .any) s.row.any_second = false;
            if (old.to.third != .any) s.row.any_third = false;
            if (old.line != e.line) old.line = Step.no_line;
            s.widenOffset(&old.from.relative, from.relative);
            s.widenOffset(&old.to.relative, to.relative);
            if (old.stderr_install and !e.stderr_install) {
                old.stderr_install = false;
                s.changed = true;
            }
            if (old.from.grandchild_prefix > from.grandchild_prefix or old.to.grandchild_prefix > to.grandchild_prefix) {
                old.from.grandchild_prefix = @min(old.from.grandchild_prefix, from.grandchild_prefix);
                old.to.grandchild_prefix = @min(old.to.grandchild_prefix, to.grandchild_prefix);
                s.changed = true;
            }
            if (old.from.field_key != 0 and old.from.field_key != from.field_key) {
                old.from.field_key = 0;
                s.changed = true;
            }
            if (old.from.projected != 0 and old.from.projected != from.projected) {
                old.from.projected = 0;
                s.changed = true;
            }
            if (old.from.data and !from.data) {
                old.from.data = false;
                s.changed = true;
            }
            if (old.from.child_prefix > from.child_prefix or old.to.child_prefix > to.child_prefix) {
                old.from.child_prefix = @min(old.from.child_prefix, from.child_prefix);
                old.to.child_prefix = @min(old.to.child_prefix, to.child_prefix);
                s.changed = true;
            }
            if (old.from.prefix > from.prefix or old.to.prefix > to.prefix) {
                old.from.prefix = @min(old.from.prefix, from.prefix);
                old.to.prefix = @min(old.to.prefix, to.prefix);
                s.changed = true;
            }
            if (!old.address_store and e.address_store) {
                old.address_store = true;
                s.changed = true;
            }
            if (old.from.fragment_only and !e.from.fragment_only) {
                old.from.fragment_only = false;
                s.changed = true;
            }
            if (old.from.numeric_field and !e.from.numeric_field) {
                old.from.numeric_field = false;
                s.changed = true;
            }
            if (old.to.via != to.via and old.to.via != .deep) {
                old.to.via = .deep;
                s.changed = true;
            }
            if (old.to.links & to.links != to.links or old.from.links & from.links != from.links) {
                old.to.links |= to.links;
                old.from.links |= from.links;
                s.changed = true;
            }
            s.widenOffset(&old.to.second, to.second);
            s.widenOffset(&old.to.third, to.third);
            s.widenOffset(&old.from.second, from.second);
            s.widenOffset(&old.from.third, from.third);
            s.widenOffset(&old.to.first, to.first);
            // Merging writes to later fields cannot overwrite an earlier
            // link. Bound the lower limit to the first eight words.
            const dst = old.to.offset;
            if (dst != to.offset and @backingInt(dst) < 0x20000 and @backingInt(to.offset) < 0x20000 and
                dst.residue() >= 0 and to.offset.residue() >= 0)
            {
                const lower: Offset = .atLeast(@intCast(@min(dst.residue(), to.offset.residue(), 64)));
                if (lower != dst) {
                    old.to.offset = lower;
                    s.changed = true;
                }
            } else s.widenOffset(&old.to.offset, to.offset);
            // A cursor advanced by an unsigned index can also be restored
            // to its original position. Neither write moves it backwards.
            if (old.from.offset != from.offset and
                (old.from.offset.forwardOnly() or old.from.offset == .zero) and
                (from.offset.forwardOnly() or from.offset == .zero))
            {
                if (old.from.offset != .forward) {
                    old.from.offset = .forward;
                    s.changed = true;
                }
            } else s.widenOffset(&old.from.offset, from.offset);
            return;
        }
        if (s.summary.effects.items.len == max_effects) return error.TooComplex;
        try s.summary.effects.append(s.arena, e);
        slot.* = @intCast(s.summary.effects.items.len);
        s.changed = true;
    }

    fn store(s: *Scan, to: Address, source: Address) !void {
        var from = source;
        from.library_table = s.current.refinement == .allocator_table;
        if (from.allocator == .handle) from.allocator = .none;
        if (to.base >= local) {
            if (s.pastReceiver(to)) return;
            if (s.current.refinement == .allocator_handle) from.allocator = .handle;
            const header = if (s.current.refinement == .interior) to.relative else .any;
            if (try write(s.scratch, &s.memory[to.allocation()], to.offset, from.checked(s.guarded), s.current.variant, header)) {
                s.applied_mask = 0;
                s.progress = true;
                s.memory_version += 1;
            }
        } else if (from.base < local) {
            if (from.owner.isLocal() and from.owner != to.owner and (to.data or to.base != outside)) {
                const arena = @backingInt(from.owner) & ~@as(u32, Owner.stack);
                s.arenaUse(arena, .published_backing);
            }
            try s.expose(to, from);
        } else {
            // The arena owns the copy of its own handle. This discharges
            // the call's loan only; the frame still wrote a stack address.
            const self_store = to.base == outside and to.allocator == .backing and to.owner != .none and to.owner == Owner.identify(&.{from});
            if (self_store) {
                s.arenaUse(from.allocation(), .stored_handle);
            } else {
                s.summary.attachment = if (s.current.op == .call and s.guarded and
                    (s.summary.guarded_call orelse s.current.src) == s.current.src)
                    Attachment.include(s.summary.attachment, to)
                else
                    Attachment.invalid;
                if (s.current.op != .store or to.base != outside or to.data or s.current.src != from.allocation() or
                    (s.summary.escape_destination orelse s.current.dst) != s.current.dst)
                {
                    s.summary.escape_destination = std.math.maxInt(Ref);
                } else s.summary.escape_destination = s.current.dst;
                if (s.guarded and s.summary.guarded_call == null) s.summary.guarded_call = s.current.src;
                s.summary.guarded_escape = s.summary.guarded_escape or s.guarded or from.base & loan != 0;
                s.summary.store_escape = s.summary.store_escape or s.current.op != .call;
                s.summary.first_escaped_alloc = @min(s.summary.first_escaped_alloc, from.allocation());
            }
            s.summary.escapes = true;
            s.allocations[from.allocation()].reach = .escaped;
            // Saving a local address is a problem for this frame. It does
            // not write the values inside the object to that same slot.
            try s.expose(to, .{ .base = outside });
        }
    }

    // The allocator can hand out memory reachable through its context,
    // not the wrapped handle's own context or vtable. Filter only the
    // inferred result, after traversal. Explicit callback effects and
    // allocations reachable through either word still participate.
    fn backing(p: Address) ?Address {
        if (p.allocator == .handle) return null;
        if (p.base > outside) return p;
        var value = p;
        value.allocator = .backing;
        return value;
    }

    // Every overlapping store must agree, including on a later iteration.
    fn libraryTable(s: *Scan, p: Address) bool {
        if (p.base < local or p.offset != .zero) return false;
        var found = false;
        for (s.memory[p.allocation()].items) |entry| {
            if (!entry.overlaps(.from(8))) continue;
            if (!entry.from.library_table) return false;
            found = true;
        }
        return found;
    }

    fn resolve(s: *Scan, into: *Set, p: Address, args: []const Ref, choice: ?usize) !void {
        // Reuse the scratch buffer without filling the previous paths with
        // undefined on every substitution. Only appended paths are read.
        into.items.len = 0;
        const owner: Owner = blk: {
            if (p.owner == .none or p.owner.isLocal()) break :blk .none;
            const slot = @backingInt(p.owner) >> 16;
            if (slot >= args.len) return error.TooComplex;
            s.contexts.clearRetainingCapacity();
            const offset: Offset = @fromBackingInt(@backingInt(p.owner) & 0xffff);
            for (s.values[args[slot]].items) |arg| try s.read(&s.contexts, arg.shift(offset), false);
            break :blk Owner.identify(s.contexts.items);
        };
        if (p.base >= outside) {
            var a = p;
            a.owner = owner;
            a.scoped_writer = false;
            try into.append(s.scratch, a);
            return;
        }
        if (p.base >= args.len) return error.TooComplex;
        const all = s.values[args[p.base]].items;
        const actuals = if (choice) |i| all[i..][0..1] else all;
        const forward = p.inline_context and all.len == 1 and actuals[0].base < outside and actuals[0].via == .direct and actuals[0].offset == .zero;
        for (actuals) |arg| {
            const actual = arg.requirePrefix(p.prefix, p.field_key) orelse continue;
            if (p.inline_context and (if (p.first == .direct) p.via else p.first) == .zero and s.libraryTable(actual)) continue;
            if (p.first != .direct) {
                s.intermediate.items.len = 0;
                try s.read(&s.intermediate, actual.shift(p.first), false);
                if (p.via == .deeper) s.children.items.len = 0;
                for (s.intermediate.items) |child| {
                    const receiver = child.requirePrefix(p.child_prefix, 0) orelse continue;
                    switch (p.via) {
                        .deep => try s.descendants(into, receiver, p.numeric_field, 0xff),
                        .deeper => try s.read(&s.children, receiver.shift(p.second), false),
                        else => try s.read(into, receiver.shift(p.via), p.numeric_field),
                    }
                }
                if (p.via == .deeper) for (s.children.items) |child| {
                    var receiver = child.requirePrefix(p.grandchild_prefix, 0) orelse continue;
                    if (p.allocator == .contents) {
                        // The second load may still be the wrapped handle.
                        // In that case its children can supply the buffer,
                        // but only a further load can supply its contents.
                        receiver = backing(receiver) orelse {
                            s.intermediate.items.len = 0;
                            try s.read(&s.intermediate, receiver.shift(.any), false);
                            for (s.intermediate.items) |buffer| try s.descendants(into, buffer, p.numeric_field, 0xff);
                            continue;
                        };
                    }
                    if (p.links == 0) {
                        try s.read(into, receiver.shift(p.third), p.numeric_field);
                    } else {
                        s.intermediate.items.len = 0;
                        try s.read(&s.intermediate, receiver.shift(p.third), false);
                        for (s.intermediate.items) |v| try s.descendants(into, v, p.numeric_field, p.links);
                    }
                };
            } else if (p.via == .direct) {
                try into.append(s.scratch, actual);
            } else {
                s.current.variant = p.capture;
                defer s.current.variant = null;
                try s.read(into, actual.shift(p.via), p.numeric_field);
            }
        }
        // A parent recovery can end the path. Check the final loaded
        // receiver before shifting it, just as for intermediate receivers.
        const prefix = switch (p.via) {
            .direct, .deep, .deeper => 0,
            else => if (p.first == .direct) p.child_prefix else p.grandchild_prefix,
        };
        var kept: usize = 0;
        for (into.items) |actual| {
            const receiver = actual.requirePrefix(prefix, 0) orelse continue;
            const value = if (p.allocator == .backing) backing(receiver) orelse continue else receiver;
            into.items[kept] = value.transfer(p.offset, p.fragment_only) orelse continue;
            if (p.projected != 0) into.items[kept].projected = p.projected;
            if (forward) into.items[kept].inline_context = true;
            if (p.allocator == .backing) into.items[kept].relative = p.relative;
            if (p.owner != .none) into.items[kept].owner = owner;
            kept += 1;
        }
        into.items.len = kept;
    }

    // An unknown call may save any argument, including what it points at,
    // or return it. Apply the same rule across unresolved callback edges.
    fn unknownCall(s: *Scan, dst: Ref, args: []const Ref) !void {
        try s.add(dst, .{ .base = outside });
        s.inputs.clearRetainingCapacity();
        for (args) |arg| for (s.values[arg].items) |p| {
            _ = try insert(s.scratch, &s.inputs, p);
            try s.descendants(&s.inputs, p, false, 0xff);
        };
        for (s.inputs.items) |p| {
            try s.store(.{ .base = outside }, p);
            try s.add(dst, p);
        }
    }

    fn run(s: *Scan, node: Node, nodes: []const Node, summaries: []const Summary) !void {
        const f = node.body.?;
        const Stamp = struct { memory: usize, arguments: usize };
        const seen = try s.scratch.alloc(?Stamp, f.calls.len);
        @memset(seen, null);
        for (s.summary.effects.items, 1..) |*e, index| s.effectSlot(e).* = @intCast(index);
        for (0..128) |_| {
            s.progress = false;
            for (f.steps) |step| {
                s.current = step;
                switch (step.op) {
                    .stack => {
                        s.allocations[step.src].size = step.bytes;
                        try s.add(step.dst, .{ .base = local + step.src });
                    },
                    .external => try s.add(step.dst, .{ .base = outside, .data = step.refinement == .data }),
                    .argument => try s.add(step.dst, .{ .base = step.src }),
                    .distance => {
                        const left = s.values[step.src].items;
                        const right = s.values[step.bytes].items;
                        // Relocating a common base cancels out. Preserve both
                        // sources for unrelated pointers and mixed alternatives.
                        if (left.len != 0 and right.len != 0) same: {
                            const base = left[0].base;
                            if (base == outside) break :same;
                            for ([_][]const Address{ left, right }) |side| {
                                for (side) |p| if (p.base != base or p.via != .direct or p.offset == .any or p.fragment_only) break :same;
                            }
                            continue;
                        }
                        for (left) |p| try s.add(step.dst, p.shift(.any));
                        for (right) |p| try s.add(step.dst, p.shift(.any));
                    },
                    .move => for (0..s.values[step.src].items.len) |idx| {
                        var p = s.values[step.src].items[idx];
                        if (step.refinement == .parent and step.offset != .any) p = p.requirePrefix(@intCast(@abs(step.offset.residue())), step.field_key) orelse continue;
                        var value = p.transfer(step.offset, step.refinement == .checked_byte) orelse continue;
                        if (step.variant) |tag| value.capture = tag;
                        if (p.offset == .zero and step.refinement != .parent and step.field_key != 0 and (p.base != outside or p.scoped_writer)) value.projected = step.field_key;
                        try s.add(step.dst, value);
                    },
                    .load => {
                        s.inputs.clearRetainingCapacity();
                        for (s.values[step.src].items) |p| try s.read(&s.inputs, p.shift(step.offset), step.refinement == .numeric_field);
                        for (s.inputs.items) |p| try s.add(step.dst, p);
                    },
                    .store => for (s.values[step.dst].items) |to| {
                        // A nested submission borrows the same group until
                        // its parent's completion. Keep all other effects.
                        if (node.group_context) |ctx| if (step.dst == ctx.capture and step.src == ctx.slot) continue;
                        const dest = to.shift(step.offset);
                        if (step.refinement == .interior) {
                            try s.store(dest, to.shift(f.interiors[step.bytes].offset(node, nodes)));
                        } else for (s.values[step.src].items) |from| {
                            var value = if (step.refinement == .retag) from.shift(.any) else from;
                            s.current.variant = step.variant orelse value.snapshot;
                            value.snapshot = null;
                            try s.store(dest, value);
                        }
                    },
                    .copy => try s.copy(step),
                    .result => for (s.values[step.src].items) |p| try s.store(.{ .base = result }, p),
                    .call => {
                        const c = f.calls[step.src];
                        s.guarded = c.guarded;
                        defer s.guarded = false;
                        // Without a matching caller fact every arm is possible.
                        // Share its effects rather than multiplying them by tag.
                        if (c.requires) |g| if (s.known_slots.isSet(g.slot)) {
                            s.requires = g;
                        };
                        defer s.requires = null;
                        const args = f.args[c.start..][0..c.len];
                        // Another call can reload a pointer from the same
                        // lent storage without using this call's result.
                        if (c.guarded) for (args) |arg| for (s.values[arg].items) |p| {
                            if (p.base < local or s.allocations[p.allocation()].lent) continue;
                            s.allocations[p.allocation()].lent = true;
                            s.applied_mask = 0;
                            s.progress = true;
                            s.memory_version += 1;
                        };
                        const targets = node.targets[step.src];
                        // Argument sets only append. Sample before substitution so
                        // a call that writes through an alias revisits itself.
                        // Only this frame's own summary can change during run.
                        var count: usize = 0;
                        for (args) |arg| count += s.values[arg].items.len;
                        if (seen[step.src]) |last| {
                            if (last.memory == s.memory_version and last.arguments == count) continue;
                        }
                        for (targets) |target| {
                            if (&summaries[target] == s.summary) break;
                        } else seen[step.src] = .{ .memory = s.memory_version, .arguments = count };
                        if (targets.len == 0) try s.unknownCall(step.dst, args);
                        if (c.allocator) |op| {
                            if (op == .alloc or op == .remap) {
                                // A remap can also reuse the original extent, added below.
                                const owner: Owner = for (targets) |target| {
                                    if (!nodes[target].library) break .none;
                                } else if (targets.len == 0) .none else Owner.identify(s.values[args[0]].items);
                                try s.add(step.dst, .{ .base = outside, .allocator = .backing, .owner = owner });
                                s.inputs.clearRetainingCapacity();
                                for (s.values[args[0]].items) |ctx| try s.descendants(&s.inputs, ctx, false, 0xff);
                                for (s.inputs.items) |p| {
                                    var a = backing(p) orelse continue;
                                    a.owner = owner;
                                    a = a.shift(.any);
                                    if (op == .alloc) a.relative = .zero;
                                    try s.add(step.dst, a);
                                }
                                if (op == .remap) for (s.values[args[1]].items) |p| try s.add(step.dst, p.shift(.any));
                            }
                        }
                        for (targets) |target| {
                            if (c.allocator != null and nodes[target].library) continue;
                            const callee = &summaries[target];
                            if (callee.unknown) {
                                try s.unknownCall(step.dst, args);
                                continue;
                            }
                            const private = args.len == 1 and nodes[target].allocator_input and callee.privateAllocations();
                            const installed = c.stderr == .debug and s.values[args[0]].items.len != 0 and for (callee.effects.items) |entry| {
                                if (entry.installsDebugBuffer() and entry.requires == null) break true;
                            } else false;
                            // Recursive calls can grow this very summary during substitution.
                            for (0..callee.effects.items.len) |index| {
                                const e = callee.effects.items[index];
                                if (c.known) |fact| if (e.requires) |g| {
                                    if (g.slot == fact.slot and g.offset == fact.offset and g.value != fact.value) continue;
                                };
                                // A paired removal revokes the temporary links. Publishing
                                // the local node as outside would make later writes through
                                // the caller's private list escape its frame.
                                if (c.scoped_link and e.installsLink()) continue;
                                if (!private and s.repeated(c, args, e)) continue;
                                // One argument selects one receiver. Resolve both
                                // sides against that same alternative, or a write
                                // back to itself could reach a different object.
                                const paired = e.to.base == e.from.base and e.from.base < args.len;
                                const choices = if (paired) s.values[args[e.from.base]].items.len else 1;
                                for (0..choices) |n| {
                                    const choice = if (paired) n else null;
                                    try s.resolve(&s.inputs, e.from, args, choice);
                                    if (c.allocator_param) |slot| if (e.to.base == result and e.from.base == 0 and e.from.via == .direct) for (s.inputs.items) |*input| {
                                        input.inline_context = input.base == slot and input.first == .direct and input.via == .zero;
                                    };
                                    if (nodes[target].allocator_factory == .arena and e.from.base == 0 and e.from.via == .direct) for (s.inputs.items) |*input| {
                                        input.arena_context = input.base >= local and input.offset == .zero;
                                    };
                                    if (s.inputs.items.len == 0) continue;
                                    // unlockStderr resets this one descriptor. Model it
                                    // as a local writer so a copy of its buffer still
                                    // carries the original allocation through a reload.
                                    const debug_install = c.stderr == .debug and e.installsDebugBuffer();
                                    if (debug_install or (c.stderr == .scoped and e.installsBuffer())) {
                                        const writer: Address = .{ .base = local + step.dst };
                                        const lock = args[if (debug_install) @as(usize, 2) else 0];
                                        for (s.values[lock].items) |ls| try s.store(ls.shift(Effect.writer_offset), writer);
                                        for (s.inputs.items) |from| {
                                            if (from.base >= local) s.allocations[from.allocation()].scoped_buffer = true;
                                            try s.store(writer.shift(Effect.buffer_offset), from);
                                        }
                                        continue;
                                    }
                                    try s.resolve(&s.outputs, e.to, args, choice);
                                    // Only reuse a row that left all effects stable.
                                    // A new slot can change subsequent lookups.
                                    var previous: ?*const Address = null;
                                    for (s.outputs.items) |*dest| {
                                        const to = dest.*;
                                        if (previous) |p| if (s.row.covers(p.*, to)) continue;
                                        const changed = s.changed;
                                        s.changed = false;
                                        s.row = .{};
                                        defer {
                                            previous = if (!s.changed and s.inputs.items.len >= 8) dest else null;
                                            s.changed = s.changed or changed;
                                        }
                                        for (s.inputs.items) |from| {
                                            // Substitution must preserve the shared base even
                                            // when the caller supplies the backing alternatives.
                                            if (e.interior and (to.base >= local) != (from.base >= local)) continue;
                                            // Keep local table writes for later loads. Only the
                                            // fallback alternative has no surviving reader.
                                            if (private and to.base == outside and from.base >= local) continue;
                                            // The shadow and the external writer are two
                                            // views of one receiver. Advancing its buffer
                                            // in place cannot publish it to a second one.
                                            if (from.base >= local and to.base < local and s.allocations[from.allocation()].scoped_buffer and e.advancesInPlace()) continue;
                                            // A temporary loan through external storage loses its
                                            // stack identity on reload. Clearing the original slot
                                            // cannot revoke a copy saved by an expanded helper.
                                            if (c.expanded_end != 0 and e.address_store and e.from.first == .direct and e.from.via != .direct and
                                                e.to.via == .direct and from.base == outside and to.base <= outside)
                                            {
                                                s.summary.expanded_copy_end = @max(s.summary.expanded_copy_end, c.expanded_end);
                                            }
                                            s.current.refinement = if (e.address_store) .none else .in_place;
                                            s.current.variant = e.variant;
                                            defer s.current.variant = null;
                                            defer s.current.refinement = .none;
                                            if (e.interior) s.current.refinement = .interior;
                                            if (c.stderr == .clear and e.installsBuffer()) s.current.refinement = .stderr_install;
                                            if (nodes[target].allocator_wrapper) |slot| {
                                                if (e.to.via == .direct and e.to.base == slot and to.base >= local) s.current.refinement = .allocator_handle;
                                            }
                                            if (nodes[target].allocator_factory != .none and e.to.offset == Offset.from(8) and e.from.base == outside and to.base >= local and to.offset == Offset.from(8))
                                                s.current.refinement = .allocator_table;
                                            if (installed and e.to.base == 2 and e.to.via == .direct and e.to.offset == Effect.writer_offset and from.base == outside and to.base >= local) {
                                                var writer = from;
                                                writer.scoped_writer = true;
                                                try s.store(to, writer);
                                            } else if (to.base == result) try s.add(step.dst, from) else {
                                                const escaped = s.summary.guarded_escape;
                                                try s.store(to, from);
                                                // Keep a witness only for a direct store in this callee.
                                                // Its line is relative to the declaration on replay.
                                                if (!escaped and s.summary.guarded_escape and c.binding != null and e.line != Step.no_line)
                                                    s.summary.retaining_store = .{ .binding = c.binding.?, .line = e.line };
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    },
                }
            }
            if (!s.progress) {
                // A group can span several loop iterations. A copy of a
                // loop-local address could outlive that iteration's slot.
                if (node.group_context) |ctx| {
                    const visited = try s.scratch.alloc(bool, s.memory.len);
                    @memset(visited, false);
                    var work: std.ArrayList(Ref) = .empty;
                    try work.appendSlice(s.scratch, ctx.tuples);
                    while (work.pop()) |i| for (s.memory[i].items) |entry| {
                        if (entry.from.base < local) continue;
                        const child = entry.from.allocation();
                        if (child == ctx.slot or child >= ctx.stable_end) return error.TooComplex;
                        if (visited[child]) continue;
                        visited[child] = true;
                        try work.append(s.scratch, child);
                    };
                }
                // A non-inline expansion ends before its caller does. A stack
                // address in its result escapes even if the caller discards it.
                for (node.loan_roots) |root| switch (root) {
                    .expanded_result, .expanded_slice => |slot| try s.checkExpansion(slot, root == .expanded_slice),
                    // An output pointer can alias a caller slot in this frame.
                    // External stores already count as escapes in store().
                    .expanded_store => |ptr| {
                        if (ptr >= s.values.len or s.values[ptr].items.len == 0) return error.TooComplex;
                        for (s.values[ptr].items) |dest| if (dest.base >= local) {
                            try s.checkExpansion(dest.allocation(), false);
                        };
                    },
                    .descriptor, .storage => {},
                };
                s.summary.sole_escape = null;
                if (node.loan_roots.len != 0 and s.summary.escapes and try s.loanEscapes(node.loan_roots)) {
                    s.summary.loan_escapes = true;
                    s.summary.sole_escape = s.soleEscape();
                }
                // Only a single allocation owned by this frame can expire
                // with the receiver's last use. Never discharge a forwarded loan.
                if (s.summary.attachment) |field| if (field.slot != outside) {
                    if (!s.localAttachment(node, field)) s.summary.attachment = Attachment.invalid;
                };
                return;
            }
        }
        return error.TooComplex;
    }

    fn localAttachment(s: *const Scan, node: Node, field: Attachment) bool {
        const body = node.body.?;
        const storage = s.soleEscape() orelse return false;
        const install = s.summary.guarded_call orelse return false;
        const call = body.calls[install];
        if (call.binding == null or call.len < 2) return false;
        const receiver = s.values[body.args[call.start]].items;
        if (receiver.len != 1 or receiver[0].base != field.slot or receiver[0].via != .direct) return false;
        // Distinguish local scratch use from a setter that only publishes
        // an address. Isolation and caller checks still cover every path.
        if (s.memory[storage].items.len == 0) {
            if (!node.address_loans.isSet(field.slot)) return false;
            var installed = false;
            for (body.steps) |step| {
                if (step.op == .call and step.src == install) installed = true;
                if (!installed or step.op != .load) continue;
                for (s.values[step.src].items) |p| {
                    if (p.base == field.slot and p.via == .direct and p.offset.plus(step.offset) == field.offset) return true;
                }
            }
            return false;
        }
        if (call.len != 2 or field.offset != field.last or body.args[call.start + 1] != storage) return false;
        for (s.memory[storage].items) |entry| {
            if (entry.from.base == field.slot and entry.from.via == .direct) return true;
        }
        return false;
    }

    fn checkExpansion(s: *Scan, slot: Ref, slice: bool) !void {
        if (slot >= s.memory.len) return error.TooComplex;
        for (s.memory[slot].items) |entry| if (entry.from.base >= local) {
            const allocation = entry.from.allocation();
            // The caller retains the slice loan. Only allocations before
            // the fresh result slot belong to the enclosing frame.
            if (slice and allocation < slot) continue;
            if (slice) s.summary.loan_escapes = true;
            s.summary.attachment = Attachment.invalid;
            s.summary.first_escaped_alloc = @min(s.summary.first_escaped_alloc, allocation);
            s.summary.escape_destination = std.math.maxInt(Ref);
            s.summary.escapes = true;
            s.allocations[allocation].reach = .escaped;
        };
    }

    fn soleEscape(s: *const Scan) ?Ref {
        const first = s.summary.first_escaped_alloc;
        if (first >= s.allocations.len or s.allocations[first].reach != .escaped) return null;
        for (s.memory[first].items) |entry| if (entry.from.base >= local) return null;
        for (s.allocations, 0..) |a, i| if (i != first and a.reach == .escaped) return null;
        return first;
    }
};

test "a covered destination leaves every source effect unchanged on replay" {
    const testing = std.testing;
    const prev: Address = .{ .base = 0, .via = .deeper, .first = .zero, .second = .from(64), .third = .from(72), .links = 1 };
    // An extra write can widen every slot or leave one precise. Put that
    // exception first and last so checking just one source cannot pass.
    for ([_]?usize{ null, 0, 7 }) |precise| {
        for ([_]Offset{ .zero, .from(64), .from(80) }) |second| for ([_]u8{ 0, 1, 2, 4 }) |links| {
            var summary: Summary = .empty;
            defer summary.effects.deinit(testing.allocator);
            var scan: Scan = .{
                .arena = testing.allocator,
                .scratch = testing.allocator,
                .values = &.{},
                .memory = &.{},
                .allocations = &.{},
                .summary = &summary,
                .known_slots = .empty,
                .current = .{ .op = .call, .src = 0, .dst = 0 },
            };
            var sources: [8]Address = undefined;
            for (&sources, 0..) |*from, i| {
                from.* = .{ .base = @intCast(i + 1) };
                try scan.store(prev, from.*);
                if (precise == i) continue;
                var wider = prev;
                wider.second = .from(88);
                wider.links = 3;
                try scan.store(wider, from.*);
            }
            scan.changed = false;
            scan.row = .{};
            for (sources) |from| try scan.store(prev, from);
            try testing.expect(!scan.changed);
            var next = prev;
            next.second = second;
            next.links = links;
            const covered = scan.row.covers(prev, next);
            for (sources) |from| try scan.store(next, from);
            try testing.expectEqual(!scan.changed, covered);
        };
    }
}

test "guarded destination rows agree with one callee effect per destination" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const guard: Guard = .{ .slot = 0, .offset = 8, .value = 1 };
    const body: Frame = .{
        .count = 9,
        .args = &.{ 0, 1, 2, 3, 4, 5, 6, 7 },
        .steps = &.{.{ .op = .call, .src = 0, .dst = 8 }},
        .calls = &.{.{
            .binding = 4,
            .shape = null,
            .receiver_method = false,
            .start = 0,
            .len = 8,
            .requires = guard,
            .known = null,
            .guarded = true,
            .scoped_link = false,
            .stderr = .none,
            .expanded_end = 0,
            .allocator = null,
            .allocator_param = null,
        }},
    };
    const node: Node = .init(&body, &.{&.{0}});
    const effect: Effect = .{ .to = .{ .base = 0 }, .from = .{ .base = 1 }, .address_store = true, .variant = 3, .line = 9 };
    var sources: [8]Address = @splat(.{ .base = 1 });
    for (&sources, 0..) |*p, i| p.base += @intCast(i);
    sources[2] = .{ .base = local };
    sources[3] = .{ .base = outside };
    sources[4] = .{ .base = 1, .via = .any };
    sources[5] = .{ .base = 1, .via = .zero };
    var destinations: [7]Address = @splat(.{ .base = 0, .via = .deeper, .first = .zero, .second = .from(64), .third = .from(72), .links = 1 });
    destinations[0].links = 2;
    destinations[1].third = .from(80);
    destinations[1].links = 3;
    destinations[3].third = .from(88);
    destinations[3].links = 2;
    destinations[4].links = 4;
    destinations[5].second = .zero;
    destinations[6].links = 0;

    var summaries: [2]Summary = @splat(.empty);
    var allocations: [2][1]Scan.Allocation = @splat(.{.{}});
    for (&summaries, &allocations, 0..) |*summary, *allocation, i| {
        var values: [9]Set = @splat(.empty);
        try values[1].appendSlice(a, &sources);
        var memory = [_]Memory{.empty};
        var scan: Scan = .{ .arena = a, .scratch = a, .values = &values, .memory = &memory, .allocations = allocation, .summary = summary, .known_slots = .empty };
        scan.known_slots.set(0);
        var callee: Summary = .empty;
        if (i == 0) {
            // Each effect resolves to one row, so none can be skipped.
            for (destinations, 0..) |dest, j| {
                var single = effect;
                single.to.base = if (j == 0) 0 else @intCast(j + 1);
                try values[single.to.base].append(a, dest);
                try callee.effects.append(a, single);
            }
        } else {
            try values[0].appendSlice(a, &destinations);
            try callee.effects.append(a, effect);
        }
        try scan.run(node, &.{node}, &.{callee});
        try testing.expect(scan.changed);
        try testing.expectEqual(9, summary.retaining_store.?.line);
    }
    try testing.expectEqualDeep(summaries[0], summaries[1]);
    try testing.expectEqualDeep(allocations[0], allocations[1]);
}

// Only roots read the second pass. If none reaches a caller whose targets
// changed, their entire callee closure is identical, including recursive
// scan order. Guard slots and task substitutions must already agree.
pub fn canReuse(a: Allocator, nodes: []const Node, erased_callers: []const usize) !bool {
    if (erased_callers.len == 0) return true;
    const needed = try reachable(a, nodes);
    defer a.free(needed);
    for (erased_callers) |i| if (needed[i]) return false;
    return true;
}

fn reachable(a: Allocator, nodes: []const Node) ![]bool {
    const pending = try a.alloc(bool, nodes.len);
    errdefer a.free(pending);
    var work: std.ArrayList(usize) = try .initCapacity(a, nodes.len);
    defer work.deinit(a);
    for (nodes, pending, 0..) |node, *needed, i| {
        needed.* = node.root;
        if (node.root) work.appendAssumeCapacity(i);
    }
    while (work.pop()) |i| for (nodes[i].targets) |targets| for (targets) |target| {
        if (pending[target]) continue;
        pending[target] = true;
        work.appendAssumeCapacity(target);
    };
    return pending;
}

/// A recursive group starts with its direct writes. Revisit callers when a
/// transfer is discovered. Exhausting either bound loses the proof.
pub fn solve(a: Allocator, gpa: Allocator, nodes: []const Node) ![]Summary {
    const summaries = try a.alloc(Summary, nodes.len);
    @memset(summaries, .empty);
    const users = try a.alloc(std.ArrayList(usize), nodes.len);
    @memset(users, .empty);
    const known_slots = try a.alloc(borrow.Inputs, nodes.len);
    @memset(known_slots, .empty);
    const pending = try reachable(a, nodes);
    var work: std.ArrayList(usize) = try .initCapacity(a, nodes.len);
    // Keep even unrequested callers in guard discovery and DFS ordering.
    // Only skip their scans: no needed summary can depend on their effects.
    for (nodes, 0..) |node, i| {
        summaries[i].unknown = !pending[i];
        pending[i] = false;
        const body = node.body orelse {
            summaries[i].unknown = true;
            continue;
        };
        if (body.steps.len == 0) continue;
        for (node.targets, body.calls) |targets, call| for (targets) |target| {
            const callee = nodes[target].body orelse continue;
            if (call.known) |g| known_slots[target].set(g.slot);
            if (callee.steps.len != 0) try users[target].append(a, i);
        };
    }
    var temp = std.heap.ArenaAllocator.init(gpa);
    defer temp.deinit();
    const scratch = temp.allocator();
    var next: std.ArrayList(usize) = try .initCapacity(a, nodes.len);
    // Finish callers first so popping work visits their callees first.
    // Back edges still use the ordinary change queue.
    const cursor = try scratch.alloc(usize, nodes.len);
    @memset(cursor, 0);
    for (nodes, 0..) |node, root| {
        if (pending[root] or node.body == null or node.body.?.steps.len == 0) continue;
        pending[root] = true;
        next.appendAssumeCapacity(root);
        while (next.getLastOrNull()) |i| {
            if (cursor[i] == users[i].items.len) {
                work.appendAssumeCapacity(next.pop().?);
                continue;
            }
            const caller = users[i].items[cursor[i]];
            cursor[i] += 1;
            if (pending[caller]) continue;
            pending[caller] = true;
            next.appendAssumeCapacity(caller);
        }
    }
    // Let small summaries settle before replaying callers that already
    // exceed a full set of paths. Several changes can share one replay.
    var wide: std.ArrayList(usize) = try .initCapacity(a, nodes.len);
    while (work.items.len != 0) {
        const i = work.pop().?;
        defer if (work.items.len == 0) {
            std.mem.swap(std.ArrayList(usize), &work, if (next.items.len != 0) &next else &wide);
        };
        pending[i] = false;
        const summary = &summaries[i];
        if (summary.unknown) continue;
        defer _ = temp.reset(.retain_capacity);
        const n = nodes[i].body.?.count;
        var scan: Scan = .{
            .scratch = scratch,
            .arena = a,
            .values = try scratch.alloc(Set, n),
            .memory = try scratch.alloc(Memory, n),
            .allocations = try scratch.alloc(Scan.Allocation, n),
            .summary = summary,
            .known_slots = known_slots[i],
        };
        @memset(scan.allocations, .{});
        @memset(scan.values, .empty);
        @memset(scan.memory, .empty);
        scan.run(nodes[i], nodes, summaries) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TooComplex => summary.unknown = true,
        };
        if (scan.changed or summary.unknown) for (users[i].items) |caller| {
            if (pending[caller]) continue;
            pending[caller] = true;
            const queue = if (summaries[caller].effects.items.len > max_paths) &wide else &next;
            queue.appendAssumeCapacity(caller);
        };
    }
    return summaries;
}
