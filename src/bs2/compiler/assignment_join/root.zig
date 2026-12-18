//! Plan transfers before publishing any definition. Either arm may be the
//! incoming scope itself, and only incoming locals survive the split.

const std = @import("std");
const testing = std.testing;

const ir = @import("ir");

pub const Plan = struct {
    slots: [ir.max_join_values]usize,
    lhs: [ir.max_join_values]ir.Ref,
    rhs: [ir.max_join_values]ir.Ref,
    len: usize,
};

/// Ordered maps of bindings with optional definitions. A missing binding
/// (e.g. moved to memory) is distinct from a still undefined local.
pub fn plan(incoming: anytype, left: @TypeOf(incoming), right: @TypeOf(incoming)) !Plan {
    var result: Plan = .{ .slots = undefined, .lhs = undefined, .rhs = undefined, .len = 0 };
    for (incoming.keys(), incoming.values(), 0..) |key, current, slot| {
        const a = left.get(key) orelse return error.UnsupportedBody;
        const b = right.get(key) orelse return error.UnsupportedBody;
        if (a.ref == current.ref and b.ref == current.ref) continue;
        // A first store on only one edge leaves the binding undefined.
        if (current.ref == null and (a.ref == null or b.ref == null)) continue;
        const i = result.len;
        if (i == ir.max_join_values) return error.UnsupportedBody;
        result.slots[i] = slot;
        result.lhs[i] = a.ref orelse return error.UnsupportedBody;
        result.rhs[i] = b.ref orelse return error.UnsupportedBody;
        result.len += 1;
    }
    return result;
}

const Scope = std.array_hash_map.Auto(u32, struct { ref: ?ir.Ref });

test "replaying each edge restores the arm's definitely initialized bindings" {
    const gpa = testing.allocator;
    var incoming: Scope = .empty;
    defer incoming.deinit(gpa);
    var left: Scope = .empty;
    defer left.deinit(gpa);
    var right: Scope = .empty;
    defer right.deinit(gpa);
    const keys = [_]u32{ 42, 7, 19 };
    try left.put(gpa, 99, .{ .ref = 99 });
    for (keys) |key| try incoming.put(gpa, key, .{ .ref = null });
    // Three independent sets: initialized before the split, written on
    // the left, written on the right. Only definitions on both exits survive.
    for (0..8) |defined| for (0..8) |yes| for (0..8) |no| {
        for (keys, 0..) |key, i| {
            const bit = @as(usize, 1) << @intCast(i);
            const seed: ?ir.Ref = if (defined & bit != 0) key else null;
            incoming.values()[i].ref = seed;
            try left.put(gpa, key, .{ .ref = if (yes & bit != 0) key + 10 else seed });
            try right.put(gpa, key, .{ .ref = if (no & bit != 0) key + 20 else seed });
        }
        const p = try plan(incoming, left, right);
        const live = defined | (yes & no);
        try testing.expectEqual(@popCount((yes | no) & live), p.len);
        for ([_]Scope{ left, right }, [_][]const ir.Ref{ &p.lhs, &p.rhs }) |arm, refs| {
            var state: [keys.len]?ir.Ref = undefined;
            for (&state, incoming.values()) |*value, initial| value.* = initial.ref;
            for (p.slots[0..p.len], 0..) |slot, i| {
                if (i != 0) try testing.expect(slot > p.slots[i - 1]);
                state[slot] = refs[i];
            }
            for (keys, state, 0..) |key, value, i| {
                const bit = @as(usize, 1) << @intCast(i);
                try testing.expectEqual(if (live & bit != 0) arm.get(key).?.ref else null, value);
            }
        }
    };
}

test "only changed outer bindings consume transfer slots" {
    const gpa = testing.allocator;
    var incoming: Scope = .empty;
    defer incoming.deinit(gpa);
    var arm: Scope = .empty;
    defer arm.deinit(gpa);
    for (0..ir.max_join_values + 1) |i| {
        try incoming.put(gpa, @intCast(i), .{ .ref = 0 });
        try arm.put(gpa, @intCast(i), .{ .ref = 1 });
    }
    try testing.expectError(error.UnsupportedBody, plan(incoming, arm, incoming));
    arm.getPtr(0).?.ref = 0;
    try testing.expectEqual(ir.max_join_values, (try plan(incoming, incoming, arm)).len);
    _ = arm.orderedRemove(0);
    try testing.expectError(error.UnsupportedBody, plan(incoming, arm, incoming));
}
