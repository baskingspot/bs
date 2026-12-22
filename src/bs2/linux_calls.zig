//! Linux x86_64 output initialization after a blocking wait or thread join.
//! Check each body separately and connect facts by relocation each revision.

const std = @import("std");

const call_outputs = @import("call_outputs");
const ir = @import("ir");
const Location = @import("source").Location;

pub const Body = union(enum) { unknown, syscall4, wait4: u32, decoder, packet_call: u32 };
pub const Requirement = struct { wait: u32, decoder: u32, site: Location };

// Keep only the bindings needed to recheck the callback on replay.
pub const Joined = struct {
    entry: u32,
    clone: u32,
    join: u32,
    output: Location,

    pub const Spawn = struct {
        slot: ir.Ref,
        status: ir.Ref,

        pub fn output(spawn: Spawn, f: ir.Function, bindings: anytype, read: Read) ?Joined {
            const j = Packet.prove(f, bindings, spawn.slot, spawn.status) orelse return null;
            if (!j.initializes(f, bindings, read)) return null;
            return .{ .entry = j.entry, .clone = j.clone, .join = j.join, .output = read.site };
        }
    };
};

const Packet = struct {
    packet: ir.Ref,
    entry: u32,
    clone: u32,
    join: u32,

    // The sole output address must be the first word of the clone packet.
    // Require straight-line publication and a load in the join's own block.
    fn initializes(j: Packet, f: ir.Function, bindings: anytype, read: Read) bool {
        const clone = bindings[j.clone].call_ref.?;
        const join = bindings[j.join].call_ref.?;
        if (read.slot >= j.packet or read.load <= join or read.load >= f.values.len) return false;
        const value = f.values[read.load];
        if (value.width != .dword or value.kind != .load or value.kind.load.ptr != read.slot or value.kind.load.offset != 0) return false;
        var start: ir.Ref = 0;
        for (f.blocks) |block| {
            if (block.exit == .enter or block.exit == .repeat) return false;
            if (block.end <= clone) start = block.end;
            if (block.end > join) {
                if (block.end <= read.load) return false;
                break;
            }
        }
        if (start >= clone) return false;
        const first = f.values[start];
        if (first.kind != .store or first.width != .qword or first.kind.store.ptr != j.packet or
            first.kind.store.offset != 0 or first.kind.store.value != read.slot) return false;
        for (f.values[start + 1 .. clone]) |v| switch (v.kind) {
            .constant, .data, .binary, .bounds => {},
            .store => |st| if (!afterWord(f, st.ptr, j.packet)) return false,
            .poison => |p| if (!afterWord(f, p.dst, j.packet)) return false,
            else => return false,
        };
        return private(f, read.slot, .{ .packet_store = start }, read.load);
    }

    fn prove(f: ir.Function, bindings: anytype, slot: ir.Ref, status: ir.Ref) ?Packet {
        if (slot >= status or status >= f.values.len) return null;
        var block: usize = 0;
        while (f.blocks[block].end <= status) block += 1;
        const check = f.blocks[block];
        if (check.exit != .branch) return null;
        const b = check.exit.branch;
        if (b.lhs != status or !constant(f, b.rhs, 0)) return null;
        const success = switch (b.op) {
            .eq => b.yes,
            .neq => b.no,
            else => return null,
        };
        for (f.values[status + 1 .. check.end]) |v| if (v.kind != .constant) return null;

        // Track the actual handle through a private by-value receiver copy.
        // Stop at any unaccounted write, call or onward control transfer.
        // Function.validate requires both branch targets to be strictly forward.
        const start = f.blocks[success - 1].end;
        var receiver = slot;
        var initialized = start;
        const join = for (f.values[start..f.blocks[success].end], start..) |v, i| switch (v.kind) {
            .alloc, .constant, .data, .tls_address, .load, .binary, .copy => {},
            .copy_bytes => |copy| {
                if (copy.src != receiver or copy.bytes != @sizeOf(u64)) return null;
                if (copy.dst < start or f.values[copy.dst].kind != .alloc or f.values[copy.dst].kind.alloc.size != copy.bytes) return null;
                receiver = copy.dst;
                initialized = @intCast(i + 1);
            },
            .store => |st| {
                if (st.offset != 0 or v.width != .qword) return null;
                const source = f.values[st.value].kind;
                if (source != .load or source.load.ptr != receiver or source.load.offset != 0 or st.value < initialized) return null;
                // A worker can change its copy. Keep tracking the private
                // receiver, never a handle reloaded from shared storage.
                if (st.ptr < start or f.values[st.ptr].kind != .alloc) return null;
                receiver = st.ptr;
                initialized = @intCast(i + 1);
            },
            .call => {
                const ref: ir.Ref = @intCast(i);
                const args = arguments(f, ref, 1) orelse return null;
                if (args[0] != receiver) return null;
                break call_outputs.bindingIndex(bindings, ref) orelse return null;
            },
            else => return null,
        } else return null;
        for (bindings, 0..) |binding, index| {
            const ref = binding.call_ref orelse continue;
            if (ref <= slot or ref >= status) continue;
            const args = arguments(f, ref, 7) orelse continue;
            const entry = f.values[args[0]].kind;
            if (entry != .data or args[3] <= slot) continue;
            return .{ .packet = args[3], .entry = entry.data, .clone = @intCast(index), .join = join };
        }
        return null;
    }
};

fn afterWord(f: ir.Function, ptr: ir.Ref, packet: ir.Ref) bool {
    var base = ptr;
    var offset: u32 = 0;
    while (base != packet) {
        const k = f.values[base].kind;
        if (k != .binary or k.binary.op != .add) return false;
        const n = f.values[k.binary.rhs].kind;
        if (n != .constant or n.constant > std.math.maxInt(u32) - offset) return false;
        offset += @intCast(n.constant);
        base = k.binary.lhs;
    }
    return offset >= @sizeOf(u64);
}

test "thread join follows the success edge and private handle copy" {
    const alloc: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } };
    const zero: ir.Value = .{ .width = .qword, .kind = .{ .constant = 0 } };
    var values = [_]ir.Value{
        alloc, // spawn result slot
        .{ .width = .qword, .kind = .{ .data = 2 } },
        .{ .width = .qword, .kind = .{ .data = 3 } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 7 } } },
        .{ .width = .qword, .kind = .{ .copy = 3 } },
        zero,
        alloc,
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
        zero, // unrelated work between load and store
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 6, .value = 7, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 7, .len = 1 } } },
    };
    var args = [_]ir.Ref{ 1, 2, 2, 2, 2, 2, 2, 6 };
    var blocks = [_]ir.Block{
        .{ .end = 6, .exit = .{ .branch = .{ .op = .neq, .signed = false, .lhs = 4, .rhs = 5, .yes = 1, .no = 2 } } },
        .{ .end = 6, .exit = .{ .ret = 4 } },
        .{ .end = 11, .exit = .{ .ret = 5 } },
    };
    const f: ir.Function = .{ .values = &values, .arguments = &args, .blocks = &blocks, .result = .qword };
    const bindings = [_]struct { call_ref: ?ir.Ref }{ .{ .call_ref = 10 }, .{ .call_ref = 3 } };
    try f.validate();
    try std.testing.expectEqual(Packet{ .packet = 2, .entry = 2, .clone = 1, .join = 0 }, Packet.prove(f, &bindings, 0, 4).?);
    blocks[0].exit.branch.no = 0;
    try std.testing.expectError(error.InvalidRef, f.validate());
    blocks[0].exit.branch.no = 2;
    blocks[0].exit.branch.op = .eq;
    try std.testing.expect(Packet.prove(f, &bindings, 0, 4) == null);
    blocks[0].exit.branch.op = .neq;
    args[7] = 2;
    try std.testing.expect(Packet.prove(f, &bindings, 0, 4) == null);
    args[7] = 6;
    values[7].kind.load.ptr = 2;
    try std.testing.expect(Packet.prove(f, &bindings, 0, 4) == null);
    values[7].kind.load.ptr = 0;
    values[8] = values[9];
    values[9].kind.store.value = 5;
    try f.validate();
    try std.testing.expect(Packet.prove(f, &bindings, 0, 4) == null);
    values[8] = zero;
    values[9] = .{ .width = .qword, .kind = .{ .copy_bytes = .{ .src = 0, .dst = 6, .bytes = 8 } } };
    try f.validate();
    try std.testing.expect(Packet.prove(f, &bindings, 0, 4) != null);
    values[9].kind.copy_bytes.bytes = 4;
    try std.testing.expect(Packet.prove(f, &bindings, 0, 4) == null);
    values[9].kind.copy_bytes.bytes = 8;
    values[9].kind.copy_bytes.src = 2;
    try std.testing.expect(Packet.prove(f, &bindings, 0, 4) == null);
}

test "thread join needs a private output, matching packet word and later load" {
    const Binding = struct { call_ref: ?ir.Ref };
    var bindings = [_]Binding{ .{ .call_ref = 6 }, .{ .call_ref = 7 } };
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 4, .alignment = 4, .scalar = true } } },
        .{ .width = .qword, .kind = .{ .constant = 4 } },
        .{ .width = .qword, .kind = .{ .poison = .{ .dst = 0, .bytes = 1 } } },
        .{ .width = .qword, .kind = .{ .data = 2 } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 7 } } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 7, .len = 1 } } },
        .{ .width = .dword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
    };
    var blocks = [_]ir.Block{
        .{ .end = 4, .exit = .{ .jump = .{ .target = 1, .len = 0, .value = 0 } } },
        .{ .end = 9, .exit = .{ .ret = 8 } },
    };
    var args = [_]ir.Ref{ 3, 5, 5, 3, 5, 5, 5, 3 };
    const f: ir.Function = .{ .values = &values, .arguments = &args, .blocks = &blocks, .result = .dword };
    try f.validate();
    const proof: Packet = .{ .packet = 3, .entry = 2, .clone = 0, .join = 1 };
    const read: Read = .{ .slot = 0, .load = 8, .site = .{ .line = 1, .column = 1 } };
    try std.testing.expect(proof.initializes(f, &bindings, read));
    args[1] = 0;
    try std.testing.expect(!proof.initializes(f, &bindings, read));
    args[1] = 5;
    values[4].kind.store.offset = 8;
    try std.testing.expect(!proof.initializes(f, &bindings, read));
    values[4].kind.store.offset = 0;
    values[5].kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 1 } };
    try std.testing.expect(!proof.initializes(f, &bindings, read));
    values[5].kind = .{ .constant = 0 };
    std.mem.swap(ir.Value, &values[7], &values[8]);
    blocks[1].exit.ret = 7;
    bindings[1].call_ref = 8;
    try f.validate();
    var early = read;
    early.load = 7;
    try std.testing.expect(!proof.initializes(f, &bindings, early));
}

fn constant(f: ir.Function, ref: ir.Ref, n: u64) bool {
    const k = f.values[ref].kind;
    return k == .constant and k.constant == n;
}

fn arguments(f: ir.Function, ref: ir.Ref, len: usize) ?[]const ir.Ref {
    const k = f.values[ref].kind;
    if (k != .call or k.call.target != null or k.call.len != len or k.call.variadic or k.call.abi.memory.len != 0 or
        k.call.abi.high_result != null or k.call.abi.extended_result != null or !std.meta.eql(k.call.abi.floats, ir.FloatAbi.empty)) return null;
    return f.arguments[k.call.start..][0..len];
}

// Follow the entry wrapper through pointer safety guards. Only a direct
// callback receiving the first packet word can initialize the caller's slot.
pub fn packetCall(f: ir.Function, bindings: anytype) ?u32 {
    if (f.values.len == 0 or f.values[0].width != .qword or f.values[0].kind != .parameter or f.values[0].kind.parameter != 0) return null;
    var block: usize = 0;
    while (true) {
        const start = if (block == 0) 0 else f.blocks[block - 1].end;
        for (f.values[start..f.blocks[block].end], start..) |v, i| switch (v.kind) {
            .parameter, .constant, .binary, .load, .data, .trace_save => {},
            .call => {
                const ref: ir.Ref = @intCast(i);
                if (arguments(f, ref, 0) != null) continue;
                const args = arguments(f, ref, 1) orelse return null;
                const arg = f.values[args[0]];
                if (arg.width != .qword or arg.kind != .load or arg.kind.load.ptr != 0 or arg.kind.load.offset != 0) return null;
                return call_outputs.bindingIndex(bindings, ref);
            },
            else => return null,
        };
        const exit = f.blocks[block].exit;
        if (exit != .branch or f.blocks[exit.branch.yes].exit != .trap) return null;
        block = exit.branch.no;
    }
}

test "thread join follows the callback argument from the packet" {
    const bindings = [_]struct { call_ref: ?ir.Ref }{ .{ .call_ref = 2 }, .{ .call_ref = 3 } };
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 0 } } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
    };
    var args = [_]ir.Ref{1};
    const f: ir.Function = .{ .values = &values, .arguments = &args, .blocks = &.{.{ .end = 4, .exit = .{ .ret = 3 } }}, .result = .byte, .trace = .owner };
    try f.validate();
    try std.testing.expectEqual(1, packetCall(f, &bindings).?);
    values[2] = .{ .width = .qword, .kind = .trace_save };
    try f.validate();
    try std.testing.expectEqual(1, packetCall(f, &bindings).?);
    args[0] = 0;
    try std.testing.expect(packetCall(f, &bindings) == null);
    args[0] = 1;
    values[1].kind.load.offset = 8;
    try std.testing.expect(packetCall(f, &bindings) == null);
}

pub fn classify(f: ir.Function, bindings: anytype) Body {
    if (f.result == .word and rejectsErrors(f)) return .decoder;
    if (f.result != .qword or f.blocks.len != 1 or f.blocks[0].exit != .ret) return .unknown;
    const result = f.blocks[0].exit.ret;
    const v = f.values;
    if (result + 1 != v.len) return .unknown;
    if (v[result].kind == .syscall) {
        const op = v[result].kind.syscall;
        if (op.pair != null or op.len != result or op.len != 5) return .unknown;
        for (f.arguments[op.start..][0..op.len], 0..) |arg, i| {
            if (v[arg].kind != .parameter or v[arg].kind.parameter != i or v[arg].width != .qword) return .unknown;
        }
        return .syscall4;
    }
    // Four parameters, two widenings, the wait4 number and the call leave
    // no room for another operation such as storing the status address.
    if (v.len != 8) return .unknown;
    const args = arguments(f, result, 5) orelse return .unknown;
    if (v[args[0]].width != .qword or !constant(f, args[0], @backingInt(std.os.linux.syscalls.X64.wait4))) return .unknown;
    const binding = call_outputs.bindingIndex(bindings, result) orelse return .unknown;
    for (args[1..], 0..) |arg, i| {
        if (v[arg].width != .qword) return .unknown;
        const narrow = i == 0 or i == 2;
        if (narrow and v[arg].kind != .widen) return .unknown;
        const param = if (narrow) v[arg].kind.widen else arg;
        if (v[param].kind != .parameter or v[param].kind.parameter != i or
            v[param].width != (if (narrow) ir.Width.dword else .qword)) return .unknown;
    }
    return .{ .wait4 = binding };
}

// Follow one path for the entire kernel error range. Ordered comparisons
// against a constant are monotone, so the endpoints must agree. After
// a short-circuit merge we know the exact boolean on that path.
fn rejectsErrors(f: ir.Function) bool {
    const Fact = union(enum) { input, errno, known: u64 };
    var facts: [24]Fact = undefined;
    if (f.values.len > facts.len or f.values.len == 0 or f.blocks.len > 16 or
        f.values[0].kind != .parameter or f.values[0].width != .qword or f.blocks[0].exit != .branch) return false;
    var incoming: ?Fact = null;
    var index: usize = 0;
    while (true) {
        const block = f.blocks[index];
        const start = if (index == 0) 0 else f.blocks[index - 1].end;
        for (f.values[start..block.end], start..) |v, i| facts[i] = switch (v.kind) {
            .parameter => if (i == 0) .input else return false,
            .constant => |n| .{ .known = n },
            .merge => incoming orelse return false,
            .binary => |b| if (b.op == .sub_signed and v.width == .qword and b.bits == 0 and
                constant(f, b.lhs, 0) and b.rhs == 0) .errno else return false,
            .narrow => |n| if (n.bits >= 12 and facts[n.operand] == .errno) .errno else return false,
            else => return false,
        };
        switch (block.exit) {
            .ret => |ref| return facts[ref] == .errno,
            .jump => |j| {
                if (j.len != 1 or j.sign_extend or f.values[j.value].width != f.values[f.blocks[j.target - 1].end].width) return false;
                incoming = facts[j.value];
                index = j.target;
            },
            .branch => |b| {
                const rhs = facts[b.rhs];
                if (rhs != .known) return false;
                const take = switch (facts[b.lhs]) {
                    .input => blk: {
                        if (!b.signed or b.op == .eq or b.op == .neq) return false;
                        const bound: i64 = @bitCast(rhs.known);
                        const low = std.math.compare(@as(i64, -4095), b.op, bound);
                        if (low != std.math.compare(@as(i64, -1), b.op, bound)) return false;
                        break :blk low;
                    },
                    .known => |n| if (!b.signed) std.math.compare(n, b.op, rhs.known) else return false,
                    .errno => return false,
                };
                index = if (take) b.yes else b.no;
            },
            else => return false,
        }
    }
}

// wait4 writes the status on a positive return. With flags zero there is
// no non-error zero return.
pub const Read = struct {
    slot: ir.Ref,
    load: ir.Ref,
    site: Location,

    pub fn prove(r: Read, f: ir.Function, bindings: anytype) ?Requirement {
        if (r.load >= f.values.len or r.slot >= r.load) return null;
        const value = f.values[r.load];
        if (value.kind != .load or value.kind.load.ptr != r.slot or value.kind.load.offset != 0 or value.width != .dword) return null;
        var block: usize = 0;
        while (f.blocks[block].end <= r.load) block += 1;
        while (block != 0) {
            const child = block;
            block = f.parent(child) catch return null;
            const exit = f.blocks[block].exit;
            if (exit != .branch) continue;
            const b = exit.branch;
            if (child != b.yes or b.op != .eq or !constant(f, b.rhs, 0)) continue;
            const decode = arguments(f, b.lhs, 1) orelse continue;
            const wait = decode[0];
            const args = arguments(f, wait, 4) orelse continue;
            // Both calls must execute on this trip through the guard.
            if (block != 0 and wait < f.blocks[block - 1].end) continue;
            if (args[1] != r.slot or !constant(f, args[2], 0) or f.values[wait].width != .qword or
                f.values[b.lhs].width != .word or !private(f, r.slot, .{ .wait = wait }, r.load)) continue;
            return .{
                .wait = call_outputs.bindingIndex(bindings, wait) orelse return null,
                .decoder = call_outputs.bindingIndex(bindings, b.lhs) orelse return null,
                .site = r.site,
            };
        }
        return null;
    }
};

// A private address permits unrelated calls and stores in the success arm.
// Reject even a potential escape on a back edge. The initial poison also
// returns the address, so it must not be used as an alias.
fn private(f: ir.Function, slot: ir.Ref, use: union(enum) { wait: ir.Ref, packet_store: ir.Ref }, load: ir.Ref) bool {
    const alloc = f.values[slot].kind;
    if (alloc != .alloc or alloc.alloc.size != 4 or !alloc.alloc.scalar) return false;
    const poison = slot + 2;
    const publication = switch (use) {
        inline else => |ref| ref,
    };
    if (poison >= publication or f.values[poison].kind != .poison or f.values[poison].kind.poison.dst != slot) return false;
    for ([_]ir.Ref{ slot, poison }) |ptr| {
        for (f.arguments, 0..) |arg, i| if (arg == ptr and (ptr != slot or use != .wait or i != f.values[use.wait].kind.call.start + 1)) return false;
        for (f.blocks) |b| switch (b.exit) {
            .jump => |j| if (j.len == 1 and j.value == ptr) return false,
            .branch => |br| if (br.lhs == ptr or br.rhs == ptr) return false,
            .ret => |ref| if (ref == ptr) return false,
            .enter, .repeat, .trap => {},
        };
        for (f.values[slot + 1 ..], slot + 1..) |v, i| switch (v.kind) {
            .alloc, .constant, .loop_param, .merge => {},
            .trace_save, .data => if (use != .packet_store) return false,
            .bounds => |b| if (use != .packet_store or b.index == ptr or b.len == ptr) return false,
            .load => |l| if (l.ptr == ptr and i != load) return false,
            .poison => |p| if ((i != poison and p.dst == ptr) or p.bytes == ptr) return false,
            .call => |c| if (c.target == ptr or (c.abi.extended_result != null and c.abi.extended_result.?.ptr == ptr)) return false,
            .binary => |b| if (b.lhs == ptr or b.rhs == ptr) return false,
            .shift => |s| if (s.operand == ptr or s.count == ptr) return false,
            .store => |s| if (s.ptr == ptr or (s.value == ptr and (ptr != slot or use != .packet_store or i != use.packet_store))) return false,
            .copy_bytes => |c| if (c.src == ptr or c.dst == ptr) return false,
            .narrow => |n| if (n.operand == ptr) return false,
            .trace_restore, .copy => |ref| if (use != .packet_store or ref == ptr) return false,
            .trace_push, .widen => |ref| if (ref == ptr) return false,
            else => return false,
        };
    }
    return true;
}
