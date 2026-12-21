//! Track initialized output words and reloads of private slice descriptors.

const std = @import("std");
const print = std.debug.print;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const ir = @import("ir");

pub const WordOutputs = @import("WordOutputs.zig");

test {
    _ = WordOutputs;
}

// Check the whole lifetime up to the last call: an earlier argument or
// store could have exposed an alias even before the word was written.
fn privateCursor(values: []const ir.Value, args: []const ir.Ref, slot: ir.Ref) bool {
    if (values[slot].kind != .alloc) return false;
    for (values[slot + 1 ..]) |v| switch (v.kind) {
        .constant, .load, .alloc, .comptime_branch => {},
        .store => |store| if (store.value == slot) return false,
        .binary => |op| if (op.lhs == slot or op.rhs == slot) return false,
        .call => |call| {
            if (call.target == slot) return false;
            for (args[call.start..][0..call.len]) |arg| if (arg == slot) return false;
        },
        else => return false,
    };
    return true;
}

// Forward the stored address or length only within the current block.
pub fn cursorWord(values: []const ir.Value, args: []const ir.Ref, blocks: []const ir.Block, slot: ir.Ref, offset: u32) ?ir.Ref {
    const start = if (blocks.len == 0) 0 else blocks[blocks.len - 1].end;
    var private = false;
    var i = values.len;
    while (i > start) {
        i -= 1;
        switch (values[i].kind) {
            .constant, .load, .binary, .comptime_branch => {},
            .call => |call| {
                // Saving the result writes memory without passing the
                // address to the callee. Check every call since the store.
                if (call.abi.extended_result) |result| if (result.ptr == slot) return null;
                if (private) continue;
                if (slot < start or slot >= i or !privateCursor(values[0 .. i + 1], args, slot)) return null;
                private = true;
            },
            .store => |store| {
                if (values[i].width != .qword or store.is_volatile) return null;
                if (store.ptr != slot or store.offset != offset) return null;
                return store.value;
            },
            else => return null,
        }
    }
    return null;
}

test "cursor word agrees with forward tracking of writes and exposure" {
    const Step = enum { read, address, length, narrow, volatile_store, unrelated, hidden, pass, target, publish, alias_call, boundary };
    const steps = std.enums.values(Step);
    var hidden = ir.CallAbi.empty;
    hidden.extended_result = .{ .ptr = 4, .quad = true };
    var other = ir.CallAbi.empty;
    other.extended_result = .{ .ptr = 3, .quad = false };
    var values: [12]ir.Value = undefined;
    values[0] = .{ .width = .qword, .kind = .{ .parameter = 0 } };
    values[1] = .{ .width = .qword, .kind = .{ .constant = 8 } };
    values[2] = .{ .width = .byte, .kind = .{ .constant = 7 } };
    values[3] = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 16 } } };
    values[4] = values[3];
    values[5] = .{ .width = .qword, .kind = .{ .store = .{ .ptr = 4, .offset = 0, .value = 1 } } };

    for (steps) |a| for (steps) |b| for (steps) |c| {
        const history = [3]Step{ a, b, c };
        // The model remembers only the latest direct write. Rewriting a
        // word can restore it, but cannot revoke an escaped address.
        var private = true;
        var address: ?ir.Ref = 1;
        var length: ?ir.Ref = null;
        for (history) |step| {
            switch (step) {
                .read => continue,
                .unrelated => if (private) continue,
                .pass, .target, .publish, .alias_call, .boundary => private = false,
                .address, .length, .narrow, .volatile_store, .hidden => {},
            }
            address = if (step == .address) 0 else null;
            length = if (step == .length) 1 else null;
        }

        var args: [5]ir.Ref = .{ 4, 1, undefined, undefined, undefined };
        var blocks: [3]ir.Block = undefined;
        var count: usize = 0;
        var n: ir.Ref = 6;
        for (history, 2..) |step, arg| {
            if (step == .alias_call) {
                args[arg] = n;
                values[n] = .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = 4, .rhs = 1 } } };
                n += 1;
            }
            values[n] = .{ .width = if (step == .narrow) .byte else .qword, .kind = switch (step) {
                .read => .{ .load = .{ .ptr = 4, .offset = 0 } },
                .address => .{ .store = .{ .ptr = 4, .offset = 0, .value = 0 } },
                .length => .{ .store = .{ .ptr = 4, .offset = 8, .value = 1 } },
                .narrow => .{ .store = .{ .ptr = 4, .offset = 0, .value = 2 } },
                .volatile_store => .{ .store = .{ .ptr = 4, .offset = 8, .value = 1, .is_volatile = true } },
                .unrelated => .{ .call = .{ .start = 1, .len = 1, .abi = &other } },
                .hidden => .{ .call = .{ .start = 1, .len = 1, .abi = &hidden } },
                .pass => .{ .call = .{ .start = 0, .len = 2 } },
                .target => .{ .call = .{ .target = 4, .start = 0, .len = 0 } },
                .publish => .{ .store = .{ .ptr = 3, .offset = 0, .value = 4 } },
                .alias_call => .{ .call = .{ .start = @intCast(arg), .len = 1 } },
                .boundary => blk: {
                    blocks[count] = .{ .end = n, .exit = .{ .jump = .{ .target = @intCast(count + 1), .value = 0 } } };
                    count += 1;
                    break :blk .{ .comptime_branch = 0 };
                },
            } };
            n += 1;
        }
        errdefer print("cursor history: {any}\n", .{history});
        try testing.expectEqual(address, cursorWord(values[0..n], &args, blocks[0..count], 4, 0));
        try testing.expectEqual(length, cursorWord(values[0..n], &args, blocks[0..count], 4, 8));
    };
}

pub const Inputs = std.bit_set.Static(ir.max_arguments);

pub fn bindingIndex(bindings: anytype, ref: ir.Ref) ?u32 {
    for (bindings, 0..) |*b, i| if (b.call_ref == ref) return @intCast(i);
    return null;
}

const Candidates = struct {
    values: []const ir.Value,
    safe: Inputs = .empty,

    // Delay charging one constant offset until its use: storing through
    // the derived address doesn't read or publish the parameter.
    fn offset(s: Candidates, v: ir.Value) ?u8 {
        if (v.kind != .binary) return null;
        const b = v.kind.binary;
        if (b.op != .add or s.values[b.rhs].kind != .constant) return null;
        const lhs = s.values[b.lhs].kind;
        return if (lhs == .parameter) lhs.parameter else null;
    }

    fn use(s: *Candidates, ref: ir.Ref) void {
        const v = s.values[ref];
        if (v.kind == .parameter) s.safe.unset(v.kind.parameter);
        if (s.offset(v)) |slot| s.safe.unset(slot);
    }

    fn scan(f: ir.Function) Inputs {
        var s: Candidates = .{ .values = f.values };
        for (f.values) |v| switch (v.kind) {
            .parameter => |slot| s.safe.set(slot),
            .constant, .alloc, .data, .merge, .loop_param, .overflow, .trace_save => {},
            .poison => |p| {
                s.use(p.dst);
                s.use(p.bytes);
            },
            .call => |c| {
                if (c.abi.extended_result) |result| s.use(result.ptr);
                if (c.target) |target| s.use(target);
                // Only a direct parameter can be checked against a forwarded
                // output in analyze, which requires the exact call binding.
                for (f.arguments[c.start..][0..c.len]) |arg| {
                    if (c.target == null and !c.variadic and f.values[arg].kind == .parameter) continue;
                    s.use(arg);
                }
            },
            .load => |l| s.use(l.ptr),
            .store => |st| s.use(st.value),
            .copy_bytes => |c| {
                s.use(c.src);
                s.use(c.dst);
            },
            .binary => |b| {
                if (s.offset(v) == null) s.use(b.lhs);
                s.use(b.rhs);
            },
            .bounds => |b| s.use(b.index),
            .shift => |b| {
                s.use(b.operand);
                s.use(b.count);
            },
            inline .float_unary, .narrow => |u| s.use(u.operand),
            inline .float_binary, .float_compare => |b| {
                s.use(b.lhs);
                s.use(b.rhs);
            },
            .check_overflow, .trace_push, .trace_restore, .copy, .widen, .widen_signed, .check_exact => |ref| s.use(ref),
            else => return .empty,
        };
        for (f.blocks) |b| switch (b.exit) {
            .trap => {},
            .enter, .repeat => |t| for (f.arguments[t.start..][0..t.len]) |arg| s.use(arg),
            .jump => |j| if (j.len == 1) s.use(j.value) else for (f.arguments[j.value..][0..j.len]) |arg| s.use(arg),
            .ret => |ref| s.use(ref),
            .branch => |br| {
                const yes = f.blocks[br.yes];
                if (yes.exit == .trap and yes.end == b.end) continue;
                s.use(br.lhs);
                s.use(br.rhs);
            },
        };
        return s.safe;
    }
};

pub const Output = struct {
    slot: u8,
    all_returns: bool = false,
    source: union(enum) { store: ir.Width, forward: struct { binding: u32, slot: u8 } },

    pub fn analyze(scratch: Allocator, arena: Allocator, f: ir.Function, bindings: anytype, writable: Inputs, arrays: Inputs, error_void: bool) ![]const Output {
        const safe = Candidates.scan(f);
        // A mutable array may accompany the word only as a destination.
        // Reading or forwarding it could supply an undefined word.
        if (!error_void and arrays.differenceWith(safe).count() != 0) return &.{};
        var candidates = writable.intersectWith(safe);
        // A loop may reload its output in a state reached only after a
        // store. Check that path just as for an expanded call.
        if (candidates.count() == 0 and writable.count() == 1 and arrays.count() == 0) {
            for (f.values) |v| {
                if (v.kind != .load) continue;
                const ptr = v.kind.load.ptr;
                const dest = f.values[ptr].kind;
                if (dest != .parameter or !writable.isSet(dest.parameter)) continue;
                if (!try WordOutputs.definiteStore(scratch, f.values, f.blocks, f.arguments, ptr, v.width)) return &.{};
                return arena.dupe(Output, &.{.{ .slot = dest.parameter, .all_returns = true, .source = .{ .store = v.width } }});
            }
        }
        // A second writable parameter may actually supply the first one's
        // value. Never certify a copy from a potentially undefined input.
        if (!error_void and candidates.count() != writable.count()) return &.{};
        if (candidates.count() == 0) return &.{};
        var all_returns = candidates;
        var sources: [ir.max_arguments]?Output = @splat(null);
        const missing = try scratch.alloc(Inputs, f.blocks.len);
        @memset(missing, .empty);
        missing[0] = candidates;
        const on_success = try scratch.alloc(Inputs, f.blocks.len);
        @memset(on_success, .empty);
        var first: ir.Ref = 0;
        for (f.blocks, 0..) |block, i| {
            var pending = missing[i];
            for (f.values[first..block.end], first..) |v, index| switch (v.kind) {
                .store => |store| {
                    const ptr = f.values[store.ptr].kind;
                    if (ptr != .parameter or store.offset != 0) continue;
                    const slot = ptr.parameter;
                    if (sources[slot]) |old| if (old.source != .store or old.source.store != v.width) candidates.unset(slot);
                    sources[slot] = .{ .slot = slot, .source = .{ .store = v.width } };
                    pending.unset(slot);
                },
                .call => |c| for (f.arguments[c.start..][0..c.len], 0..) |arg, dest| {
                    const ptr = f.values[arg].kind;
                    if (!error_void and ptr == .parameter and arrays.isSet(ptr.parameter)) return &.{};
                    if (ptr != .parameter or !candidates.isSet(ptr.parameter)) continue;
                    const slot = ptr.parameter;
                    const binding = bindingIndex(bindings, @intCast(index));
                    if (sources[slot] != null or binding == null) {
                        candidates.unset(slot);
                        continue;
                    }
                    const b = bindings[binding.?];
                    const split = b.try_split orelse b.catch_split orelse {
                        candidates.unset(slot);
                        continue;
                    };
                    if (split < i or split >= f.blocks.len or f.blocks[split].exit != .branch) {
                        candidates.unset(slot);
                        continue;
                    }
                    sources[slot] = .{ .slot = slot, .source = .{ .forward = .{ .binding = binding.?, .slot = @intCast(dest) } } };
                    // Remapping error codes can put branches between the call
                    // and its status test. Only the zero edge proves a write.
                    on_success[split].set(slot);
                },
                else => {},
            };
            first = block.end;
            switch (block.exit) {
                .ret => |ref| {
                    const status = f.values[ref].kind;
                    all_returns = all_returns.differenceWith(pending);
                    if (!error_void or (!block.returns_error and (status != .constant or status.constant == 0))) candidates = candidates.differenceWith(pending);
                },
                .branch => |b| {
                    missing[b.no].setUnion(pending.differenceWith(on_success[i]));
                    missing[b.yes].setUnion(pending);
                },
                .jump => |j| missing[j.target].setUnion(pending),
                .enter => |e| missing[e.target].setUnion(pending),
                // A back edge can only remove missing bits. The first entry
                // already covers the zero-trip path and every later trip.
                .repeat, .trap => {},
            }
        }
        var outputs: std.ArrayList(Output) = .empty;
        var slots = candidates.iterator(.{});
        while (slots.next()) |slot| if (sources[slot]) |*source| {
            source.all_returns = all_returns.isSet(slot);
            try outputs.append(arena, source.*);
        };
        return outputs.items;
    }
};

const TestBinding = struct { call_ref: ?ir.Ref, try_split: ?ir.Ref = null, catch_split: ?ir.Ref = null };

test "only destinations survive independent uses of two output addresses" {
    const Use = enum { write, read, publish, pass, indirect, variadic, hidden, return_address };
    const uses = std.enums.values(Use);
    var writable: Inputs = .empty;
    writable.set(0);
    writable.set(1);
    for (uses) |a| for (uses) |b| for (0..4) |derived| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        var values: [9]ir.Value = undefined;
        values[2] = .{ .width = .qword, .kind = .{ .constant = 0 } };
        var args: [2]ir.Ref = undefined;
        var abi = [2]ir.CallAbi{ .empty, .empty };
        var ret: ir.Ref = 2;
        var expected: Inputs = .empty;
        for ([_]Use{ a, b }, 0..) |use, i| {
            const slot: u8 = @intCast(i);
            values[i] = .{ .width = .qword, .kind = .{ .parameter = slot } };
            values[3 + i] = .{ .width = .qword, .kind = .{ .binary = .{ .op = .add, .lhs = slot, .rhs = 2 } } };
            const ptr: ir.Ref = if (derived & (@as(usize, 1) << @intCast(i)) != 0) 3 + slot else slot;
            args[i] = ptr;
            abi[i].extended_result = .{ .ptr = ptr, .quad = false };
            values[5 + i] = .{ .width = .qword, .kind = switch (use) {
                .write => .{ .store = .{ .ptr = ptr, .offset = 0, .value = 2 } },
                .read => .{ .load = .{ .ptr = ptr, .offset = 0 } },
                .publish => .{ .store = .{ .ptr = 0, .offset = 0, .value = ptr } },
                .pass, .variadic => .{ .call = .{ .start = slot, .len = 1, .variadic = use == .variadic } },
                .indirect => .{ .call = .{ .start = 0, .len = 0, .target = ptr } },
                .hidden => .{ .call = .{ .start = 0, .len = 0, .abi = &abi[i] } },
                .return_address => blk: {
                    if (ret != 2) break :blk .{ .copy = ptr };
                    ret = ptr;
                    break :blk .{ .constant = 0 };
                },
            } };
            values[7 + i] = .{ .width = .qword, .kind = .{ .store = .{ .ptr = slot, .offset = 0, .value = 2 } } };
            if (use == .write) expected.set(slot);
        }
        const f: ir.Function = .{ .values = &values, .arguments = &args, .blocks = &.{.{ .end = values.len, .exit = .{ .ret = ret } }}, .result = .qword };
        const bindings: []const TestBinding = &.{};
        const outputs = try Output.analyze(arena.allocator(), arena.allocator(), f, bindings, writable, .empty, true);
        errdefer print("uses: {s}, {s}, derived mask {d}\n", .{ @tagName(a), @tagName(b), derived });
        try testing.expectEqual(expected.count(), outputs.len);
        for (outputs) |out| try testing.expect(expected.isSet(out.slot) and out.all_returns and out.source == .store);
    };
}

test "forwarding requires a matching call and a live success split" {
    const values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
    };
    const blocks = [_]ir.Block{
        .{ .end = 3, .exit = .{ .branch = .{ .lhs = 2, .op = .neq, .rhs = 1, .signed = false, .yes = 1, .no = 2 } } },
        .{ .end = 3, .returns_error = true, .exit = .{ .ret = 2 } },
        .{ .end = 3, .exit = .{ .ret = 1 } },
    };
    const f: ir.Function = .{ .values = &values, .arguments = &.{0}, .blocks = &blocks, .result = .qword };
    var writable: Inputs = .empty;
    writable.set(0);
    for ([_]?ir.Ref{ null, 1, 2 }) |ref| for ([_]?ir.Ref{ null, 0, 1, 3 }) |split| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const bindings = [_]TestBinding{.{ .call_ref = ref, .try_split = split }};
        const outputs = try Output.analyze(arena.allocator(), arena.allocator(), f, &bindings, writable, .empty, true);
        try testing.expectEqual(@as(usize, @intFromBool(ref == 2 and split == 0)), outputs.len);
        if (outputs.len != 0) try testing.expect(!outputs[0].all_returns and outputs[0].source == .forward);
    };
}
