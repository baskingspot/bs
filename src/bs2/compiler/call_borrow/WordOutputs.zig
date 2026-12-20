//! Index the emitted prefix once, on demand. A word can cross other calls
//! and stores only if its address stayed private from allocation to read.

const std = @import("std");

const ir = @import("ir");

const WordOutputs = @This();

const Slot = struct {
    binding: ?usize = null,
    uses: u2 = 0,
    private: bool = true,
    poisoned: usize = 0,
    first_load: usize = std.math.maxInt(usize),
};

slots: std.AutoHashMapUnmanaged(ir.Ref, Slot) = .empty,
values_seen: usize = 0,
args_seen: usize = 0,
bindings_seen: usize = 0,
// An unknown effect ends all proofs. A direct call or unrelated store
// ends only the short proof that starts at the writer.
barrier: usize = 0,
effect: usize = 0,

// Poison returns its destination. A second level already ends the proof
// because only poisoning a direct allocation is transparent.
fn address(values: []const ir.Value, ref: ir.Ref) ir.Ref {
    return switch (values[ref].kind) {
        .poison => |fill| fill.dst,
        else => ref,
    };
}

fn expose(w: *WordOutputs, values: []const ir.Value, ref: ir.Ref) void {
    if (w.slots.getPtr(address(values, ref))) |slot| slot.private = false;
}

pub fn advance(w: *WordOutputs, arena: std.mem.Allocator, values: []const ir.Value, args: []const ir.Ref, bindings: anytype) !void {
    for (values[w.values_seen..], w.values_seen..) |v, i| switch (v.kind) {
        .constant => {},
        .alloc => |a| if (a.scalar) try w.slots.put(arena, @intCast(i), .{}),
        .poison => |fill| {
            if (values[fill.dst].kind != .alloc) w.barrier = i + 1;
            w.expose(values, fill.bytes);
            if (w.slots.getPtr(fill.dst)) |slot| slot.poisoned = i + 1;
        },
        .load => |load| if (w.slots.getPtr(address(values, load.ptr))) |slot| {
            slot.first_load = @min(slot.first_load, i);
        },
        .store => |store| {
            w.effect = i + 1;
            w.expose(values, store.ptr);
            w.expose(values, store.value);
        },
        .binary => |op| {
            w.expose(values, op.lhs);
            w.expose(values, op.rhs);
        },
        .shift => |op| {
            w.expose(values, op.operand);
            w.expose(values, op.count);
        },
        .copy, .widen, .widen_signed => |ref| w.expose(values, ref),
        .narrow => |op| w.expose(values, op.operand),
        .call => |call| {
            if (call.target != null or call.abi.extended_result != null) w.barrier = i + 1;
            w.effect = i + 1;
        },
        else => w.barrier = i + 1,
    };
    for (args[w.args_seen..]) |arg| if (w.slots.getPtr(address(values, arg))) |slot| {
        slot.uses +|= 1;
    };
    for (bindings[w.bindings_seen..], w.bindings_seen..) |*binding, index| {
        const ref = binding.call_ref orelse continue;
        if (values[ref].kind != .call) continue;
        const call = values[ref].kind.call;
        for (args[call.start..][0..call.len]) |arg| if (w.slots.getPtr(arg)) |slot| {
            slot.binding = index;
        };
    }
    w.values_seen = values.len;
    w.args_seen = args.len;
    w.bindings_seen = bindings.len;
}

pub fn writer(w: *const WordOutputs, ref: ir.Ref, start: ir.Ref, bindings: anytype) ?usize {
    const slot = w.slots.get(ref) orelse return null;
    const index = slot.binding orelse return null;
    const binding = &bindings[index];
    const after = if (binding.try_split != null) start else binding.call_ref.? + 1;
    if (after < w.barrier or after < slot.poisoned) return null;
    if (binding.try_split == null and (after <= start or slot.uses != 1 or slot.first_load < after)) return null;
    if (after < w.effect and (binding.try_split != null or ref < start or ref < w.barrier or !slot.private)) return null;
    return index;
}

pub fn rewind(w: *WordOutputs, len: usize) void {
    if (w.values_seen <= len) return;
    w.slots.clearRetainingCapacity();
    w.* = .{ .slots = w.slots };
}

const TestBinding = struct { call_ref: ?ir.Ref, try_split: ?ir.Ref = null };
const word: ir.Value = .{ .width = .qword, .kind = .{ .alloc = .{ .scalar = true, .size = 8, .alignment = 8 } } };

test "private outputs survive unrelated stores but not address publication or reuse" {
    var w: WordOutputs = .{};
    defer w.slots.deinit(std.testing.allocator);
    const bindings = [_]TestBinding{.{ .call_ref = 4 }};
    const args = [_]ir.Ref{0};
    var values = [_]ir.Value{
        word,
        .{ .width = .qword, .kind = .{ .constant = 8 } },
        .{ .width = .qword, .kind = .{ .poison = .{ .dst = 0, .bytes = 1 } } },
        word,
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 1 } } },
    };
    try w.advance(std.testing.allocator, &values, &args, &bindings);
    try std.testing.expectEqual(0, w.writer(0, 0, &bindings));
    try std.testing.expectEqual(null, w.writer(0, 1, &bindings));
    for ([_]ir.Value{
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 0, .offset = 0, .value = 1 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 3, .offset = 0, .value = 0 } } },
        .{ .width = .qword, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = 1 } } },
        values[2],
    }) |replacement| {
        w.rewind(5);
        values[5] = replacement;
        try w.advance(std.testing.allocator, &values, &args, &bindings);
        try std.testing.expectEqual(null, w.writer(0, 0, &bindings));
    }
}

test "incremental queries retain every independent writer in a long block" {
    var w: WordOutputs = .{};
    defer w.slots.deinit(std.testing.allocator);
    var bindings: [512]TestBinding = undefined;
    var args: [bindings.len]ir.Ref = undefined;
    var values: [2 * bindings.len]ir.Value = undefined;
    for (&bindings, &args, 0..) |*binding, *arg, i| {
        arg.* = @intCast(2 * i);
        values[2 * i] = word;
        values[2 * i + 1] = .{ .width = .qword, .kind = .{ .call = .{ .start = @intCast(i), .len = 1 } } };
        binding.* = .{ .call_ref = arg.* + 1 };
        try w.advance(std.testing.allocator, values[0 .. 2 * i + 2], args[0 .. i + 1], bindings[0 .. i + 1]);
        try std.testing.expectEqual(i, w.writer(arg.*, 0, &bindings));
    }
    for (args, 0..) |arg, i| try std.testing.expectEqual(i, w.writer(arg, 0, &bindings));
}

test "rewriting a call suffix forgets alias uses and early reads" {
    var w: WordOutputs = .{};
    defer w.slots.deinit(std.testing.allocator);
    const bindings = [_]TestBinding{ .{ .call_ref = 5 }, .{ .call_ref = 6 } };
    var args = [_]ir.Ref{ 0, 1 };
    var values = [_]ir.Value{
        word,
        word,
        .{ .width = .qword, .kind = .{ .constant = 8 } },
        .{ .width = .qword, .kind = .{ .poison = .{ .dst = 0, .bytes = 2 } } },
        .{ .width = .qword, .kind = .{ .load = .{ .ptr = 3, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        .{ .width = .qword, .kind = .{ .call = .{ .start = 1, .len = 1 } } },
    };
    try w.advance(std.testing.allocator, &values, &args, &bindings);
    try std.testing.expectEqual(null, w.writer(0, 0, &bindings));
    try std.testing.expectEqual(1, w.writer(1, 0, &bindings));

    w.rewind(4);
    values[4] = values[2];
    // Only the independent destination leaves both calls as unique writers.
    for ([_]ir.Ref{ 3, 0, 1 }) |dest| {
        args[1] = dest;
        try w.advance(std.testing.allocator, &values, &args, &bindings);
        for ([_]ir.Ref{ 0, 1 }) |slot| {
            const expected: ?usize = if (dest == 1) slot else null;
            try std.testing.expectEqual(expected, w.writer(slot, 0, &bindings));
        }
        w.rewind(6);
    }
}
