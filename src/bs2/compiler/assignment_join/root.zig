//! Plan transfers before publishing any definition. Either arm may be the
//! incoming scope itself, and only incoming locals survive the split.

const std = @import("std");
const testing = std.testing;

const ir = @import("ir");

/// An edge can carry bits without making them readable. Only the same SSA
/// discriminator can discharge a proof; a later store has a different ref.
pub const Partial = struct {
    value: ir.Ref,
    guard: ?Guard = null,
};

pub const Guard = struct {
    tag: ir.Ref,
    zero: bool,

    pub fn onFalse(g: Guard, branch: ir.Branch, values: []const ir.Value) bool {
        if (branch.op != (if (g.zero) std.math.CompareOperator.neq else .eq)) return false;
        const other = if (branch.lhs == g.tag) branch.rhs else if (branch.rhs == g.tag) branch.lhs else return false;
        return values[other].kind == .constant and values[other].kind.constant == 0;
    }
};

pub const State = union(enum) { defined, missing, conditional: Guard };

/// Prove a zero test sufficient on both incoming edges. A missing value
/// needs a tag that excludes that edge; a nested join needs the same test.
pub fn guardedBy(values: []const ir.Value, tags: [2]ir.Ref, arms: [2]State) ?bool {
    if (arms[0] == .missing and arms[1] == .missing) return null;
    var zero: ?bool = null;
    for (tags, arms) |tag, arm| {
        const required = switch (arm) {
            .defined => continue,
            .missing => if (values[tag].kind == .constant) values[tag].kind.constant != 0 else return null,
            .conditional => |g| if (g.tag == tag) g.zero else return null,
        };
        if (zero != null and zero.? != required) return null;
        zero = required;
    }
    return zero;
}

test "a guard never selects a path without a definition" {
    const values = [_]ir.Value{
        .{ .width = .dword, .kind = .{ .constant = 0 } },
        .{ .width = .dword, .kind = .{ .constant = 7 } },
        .{ .width = .dword, .kind = .{ .parameter = 0 } },
    };
    // Bits identify concrete tag outcomes (zero, nonzero) on which the
    // payload can be missing. Union the two edges independently of lowering.
    const Edge = struct { tag: ir.Ref, state: State, missing: u2 };
    const edges = [_]Edge{
        .{ .tag = 0, .state = .missing, .missing = 1 },
        .{ .tag = 1, .state = .missing, .missing = 2 },
        .{ .tag = 2, .state = .missing, .missing = 3 },
        .{ .tag = 2, .state = .defined, .missing = 0 },
        .{ .tag = 2, .state = .{ .conditional = .{ .tag = 2, .zero = true } }, .missing = 2 },
        .{ .tag = 2, .state = .{ .conditional = .{ .tag = 2, .zero = false } }, .missing = 1 },
        .{ .tag = 2, .state = .{ .conditional = .{ .tag = 3, .zero = false } }, .missing = 3 },
    };
    for (edges) |a| for (edges) |b| {
        const actual = guardedBy(&values, .{ a.tag, b.tag }, .{ a.state, b.state });
        const expected: ?bool = if (a.state == .missing and b.state == .missing) null else switch (a.missing | b.missing) {
            0, 3 => null,
            1 => false,
            2 => true,
        };
        try testing.expectEqual(expected, actual);
    };
}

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
