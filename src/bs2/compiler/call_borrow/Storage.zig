//! Identify the producer of caller-owned results. Each unit retains at
//! most one forwarding edge, resolved again on body edits.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const ir = @import("ir");

const borrow = @import("root.zig");

pub const Source = union(enum) { unknown, managed, constructor: borrow.Inputs, nested: borrow.Inputs, forward: u32 };

// A record wrapper inherits the destination proof only when it forwards
// every input in the same slot. Extra constants before the trailing
// result pointer cannot alias a forwarded input or shift its proof bit.
pub fn record(f: ir.Function, bindings: anytype, output: ir.Ref, handles: borrow.Inputs) Source {
    if (f.blocks.len != 1 or f.blocks[0].exit != .ret or f.blocks[0].exit.ret != output) return .unknown;
    const last = f.values.len - 1;
    if (last > output and f.values[last].kind == .call) {
        const c = f.values[last].kind.call;
        if (c.target != null or c.variadic or c.abi.extended_result != null or c.len <= output) return .unknown;
        const args = f.arguments[c.start..][0..c.len];
        if (args[args.len - 1] != output) return .unknown;
        for (f.values[0 .. output + 1], 0..) |v, i| {
            if (v.kind != .parameter or v.kind.parameter != i or (i != output and args[i] != i)) return .unknown;
        }
        for (f.values[output + 1 .. last]) |v| if (v.kind != .constant and v.kind != .data) return .unknown;
        for (args[output .. args.len - 1]) |arg| if (f.values[arg].kind != .constant) return .unknown;
        return .{ .forward = borrow.bindingIndex(bindings, @intCast(last)) orelse return .unknown };
    }
    return borrow.constructorHandles(f, output, handles);
}

// The empty allocation takes the other arm of the byte-count guard. Its
// aligned end-of-address-space pointer cannot name a nonempty allocation.
fn emptyResult(f: ir.Function, store: ir.Ref, call: ir.Ref) bool {
    const entry = f.blocks[0];
    if (entry.exit != .branch or entry.exit.branch.op != .eq) return false;
    const guard = entry.exit.branch;
    const args = f.arguments[f.values[call].kind.call.start..];
    if (guard.lhs != args[1] or f.values[guard.rhs].kind != .constant or f.values[guard.rhs].kind.constant != 0) return false;
    if (guard.yes != 1 or entry.end > store or f.blocks[1].end <= store or f.blocks[1].exit != .ret) return false;
    const alignment = f.values[args[2]].kind;
    if (alignment != .constant or alignment.constant >= 64) return false;
    const mask = @as(u64, std.math.maxInt(u64)) << @as(u6, @intCast(alignment.constant));
    const v = f.values[f.values[store].kind.store.value].kind;
    return v == .constant and v.constant == mask;
}

// Trace the address word, not the length. Only a private, single-writer
// result slot carries its producer through an intermediate descriptor.
fn writer(f: ir.Function, bindings: anytype, output: ir.Ref, end: usize, depth: usize, allocators: borrow.Inputs, producer: ir.Ref) Source {
    if (depth == 8) return .unknown;
    var result: Source = .unknown;
    var empty: ?ir.Ref = null;
    for (f.values[0..end], 0..) |v, index| switch (v.kind) {
        .call => |c| {
            if (c.abi.extended_result != null or c.variadic or c.target == output) return .unknown;
            const args = f.arguments[c.start..][0..c.len];
            for (args, 0..) |arg, i| {
                if (arg != output) continue;
                if (i + 1 != c.len or result != .unknown or c.target != null or v.width != .byte or index != producer) return .unknown;
                const binding = borrow.bindingIndex(bindings, @intCast(index)) orelse return .unknown;
                result = .{ .forward = binding };
            }
        },
        .store => |st| {
            if (st.value == output or st.is_volatile) return .unknown;
            if (st.ptr != output or st.offset >= 8) continue;
            if (v.width != .qword or st.offset != 0) return .unknown;
            const ptr = borrow.addressBase(f.values, st.value);
            const source = f.values[ptr].kind;
            if (result != .unknown) return .unknown;
            switch (source) {
                .constant => {
                    if (empty != null) return .unknown;
                    empty = @intCast(index);
                    continue;
                },
                .load => |l| {
                    if (l.offset != 0 or l.is_volatile or f.values[l.ptr].kind != .alloc) return .unknown;
                    result = writer(f, bindings, l.ptr, ptr, depth + 1, allocators, producer);
                },
                .call => |c| {
                    if (ptr != producer) return .unknown;
                    const method = borrow.Handles.dispatch(f, ptr) orelse return .unknown;
                    if (!allocators.isSet(method.slot) or method.offset != @offsetOf(Allocator.VTable, "alloc") or c.len != 4) return .unknown;
                    if (empty) |other| if (!emptyResult(f, other, ptr)) return .unknown;
                    empty = null;
                    result = .managed;
                },
                else => return .unknown,
            }
            if (result == .unknown) return .unknown;
        },
        .binary => |b| if (b.lhs == output or b.rhs == output) return .unknown,
        .bounds => |b| if (b.index == output) return .unknown,
        .poison => |p| if (p.dst == output or p.bytes == output) return .unknown,
        .parameter, .constant, .alloc, .load, .return_address, .trace_push => {},
        .merge => if (v.width != .byte) return .unknown,
        else => return .unknown,
    };
    return if (empty == null) result else .unknown;
}

pub fn analyze(f: ir.Function, bindings: anytype, output: ir.Ref, allocators: borrow.Inputs) Source {
    // No other call may see the fresh address before the caller does.
    // A sentinel store may initialize an element but cannot expose it.
    var last: ?ir.Ref = null;
    for (f.values, 0..) |v, i| switch (v.kind) {
        .call => last = @intCast(i),
        .store => |st| {
            if (st.ptr == output or f.values[st.ptr].kind == .alloc) continue;
            if (f.values[st.value].kind != .constant) return .unknown;
        },
        else => {},
    };
    for (f.blocks) |block| switch (block.exit) {
        .ret, .trap, .branch => {},
        .jump => |j| if (j.len != 1 or f.values[j.value].width != .byte) return .unknown,
        .enter, .repeat => return .unknown,
    };
    return writer(f, bindings, output, f.values.len, 0, allocators, last orelse return .unknown);
}

test "a nested field constructor needs its own proof for the forwarded handle" {
    const values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .parameter = 2 } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 8, .alignment = 8 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 5, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 8, .value = 6 } } },
    };
    var args = [_]ir.Ref{ 0, 4 };
    const f: ir.Function = .{ .values = &values, .arguments = &args, .result = .qword, .blocks = &.{.{ .end = values.len, .exit = .{ .ret = 2 } }} };
    const bindings = [_]struct { call_ref: ?ir.Ref }{.{ .call_ref = 5 }};
    var handles: borrow.Inputs = .empty;
    handles.set(0);
    try testing.expectEqual(handles, record(f, &bindings, 2, handles).nested);
    for ([_]ir.Ref{ 0, 1, 2 }) |dst| {
        args[1] = dst;
        try testing.expect(record(f, &bindings, 2, handles) == .unknown);
    }
}

test "an empty result and an allocation must use the same count, alignment and handle" {
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .parameter = 2 } },
        .{ .width = .qword, .kind = .{ .parameter = 3 } },
        .{ .width = .qword, .kind = .{ .constant = 0 } },
        .{ .width = .byte, .kind = .{ .constant = 3 } },
        .{ .width = .byte, .kind = .{ .constant = 0 } },
        .{ .width = .qword, .kind = .{ .constant = 0xfffffffffffffff8 } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 7 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 8 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 9, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 0, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 4, .target = 10 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 12 } } },
    };
    var args = [_]ir.Ref{ 11, 2, 5, 4 };
    const f: ir.Function = .{ .values = &values, .arguments = &args, .result = .byte, .blocks = &.{
        .{ .end = 7, .exit = .{ .branch = .{ .op = .eq, .lhs = 2, .rhs = 4, .signed = false, .yes = 1, .no = 2 } } },
        .{ .end = 9, .exit = .{ .ret = 6 } },
        .{ .end = 14, .exit = .{ .ret = 6 } },
    } };
    var handles: borrow.Inputs = .empty;
    handles.set(0);
    const bindings: []const struct { call_ref: ?ir.Ref } = &.{};
    for ([_]ir.Ref{ 0, 1 }) |table| for ([_]ir.Ref{ 0, 1 }) |context| {
        values[9].kind.load.ptr = table;
        values[11].kind.load.ptr = context;
        for ([_]u32{ 0, 8 }) |offset| for ([_]ir.Ref{ 2, 4 }) |size| for ([_]u64{ 2, 3, 64 }) |alignment| {
            values[10].kind.load.offset = offset;
            args[1] = size;
            values[5].kind.constant = alignment;
            const fresh = table == 0 and context == 0 and offset == 0 and size == 2 and alignment == 3;
            try testing.expectEqual(fresh, analyze(f, bindings, 3, handles) == .managed);
        };
    };
}

test "forwarding a result requires one private slot and a resolved direct producer" {
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 16, .alignment = 8 } } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 2 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 2, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 4 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 1, .offset = 8, .value = 0 } } },
    };
    var args = [_]ir.Ref{ 0, 2 };
    const f: ir.Function = .{ .values = &values, .arguments = &args, .result = .byte, .blocks = &.{.{ .end = 7, .exit = .{ .ret = 3 } }} };
    const bindings = [_]struct { call_ref: ?ir.Ref }{ .{ .call_ref = null }, .{ .call_ref = 3 } };
    try testing.expectEqual(1, analyze(f, &bindings, 1, .empty).forward);
    try testing.expect(analyze(f, bindings[0..1], 1, .empty) == .unknown);
    for ([_]ir.Ref{ 0, 1, 2 }) |arg| for ([_]u32{ 0, 4, 8 }) |offset| {
        args[0] = arg;
        values[6].kind.store.offset = offset;
        try testing.expectEqual(arg == 0 and offset == 8, analyze(f, &bindings, 1, .empty) == .forward);
    };
    args[0] = 0;
    values[6] = .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 1 } } };
    try testing.expect(analyze(f, &bindings, 1, .empty) == .unknown);
}
