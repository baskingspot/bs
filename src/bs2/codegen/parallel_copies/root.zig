const std = @import("std");
const testing = std.testing;

const ir = @import("ir");

/// Indices relative to the first loop parameter. Save and restore share one
/// temporary. Copy reads the original edge operand at the given index.
pub const Step = union(enum) { save: u8, copy: u8, restore: u8 };

// One write per destination plus one save per nontrivial cycle.
pub const Buffer = [ir.max_loop_values + ir.max_loop_values / 2]Step;

/// Schedule a validated edge. References outside the parameter range are
/// stable. The returned steps borrow only the caller's buffer until reuse.
pub fn schedule(first: ir.Ref, refs: []const ir.Ref, out: *Buffer) []const Step {
    var readers: [ir.max_loop_values]u8 = @splat(0);
    for (refs) |ref| {
        const src = ref -% first;
        if (src < refs.len) readers[src] += 1;
    }

    // Follow newly freed sources until another copy still needs one.
    const done = std.math.maxInt(u8);
    var len: usize = 0;
    for (0..refs.len) |i| {
        var dst = i;
        while (readers[dst] == 0) {
            readers[dst] = done;
            out[len] = .{ .copy = @intCast(dst) };
            len += 1;
            dst = refs[dst] -% first;
            if (dst >= refs.len) break;
            readers[dst] -= 1;
        }
    }

    // Every remaining destination has exactly one reader, hence a cycle.
    for (refs, 0..) |ref, i| {
        if (readers[i] == done or ref == first + i) continue;
        out[len] = .{ .save = @intCast(i) };
        len += 1;
        var dst = i;
        while (true) {
            readers[dst] = done;
            const src = refs[dst] - first;
            if (src == i) break;
            out[len] = .{ .copy = @intCast(dst) };
            len += 1;
            dst = src;
        }
        out[len] = .{ .restore = @intCast(dst) };
        len += 1;
    }
    return out[0..len];
}

fn check(refs: []const ir.Ref) !void {
    // Distinct tokens expose every stale read. Both external operands and
    // all untouched slots must survive too.
    var slots: [ir.max_loop_values + 2]u8 = undefined;
    for (&slots, 0..) |*slot, i| slot.* = @intCast(i);
    const before = slots;
    var expected = before;
    for (refs, 1..) |ref, dst| expected[dst] = before[ref];

    var buffer: Buffer = undefined;
    var saved: ?u8 = null;
    for (schedule(1, refs, &buffer)) |step| switch (step) {
        .save => |i| {
            try testing.expect(saved == null);
            saved = slots[1 + i];
        },
        .copy => |i| slots[1 + i] = slots[refs[i]],
        .restore => |i| {
            slots[1 + i] = saved orelse return error.MissingSave;
            saved = null;
        },
    };
    try testing.expect(saved == null);
    try testing.expectEqualSlices(u8, &expected, &slots);
}

test "all assignments through five destinations and two external operands match a snapshot" {
    var refs: [5]ir.Ref = undefined;
    for (1..refs.len + 1) |n| {
        const radix: u32 = @intCast(n + 2);
        for (0..std.math.pow(u32, radix, @intCast(n))) |case| {
            var digits: u32 = @intCast(case);
            for (refs[0..n]) |*ref| {
                ref.* = digits % radix;
                digits /= radix;
            }
            try check(refs[0..n]);
        }
    }
}

test "maximum arity fits eight disjoint swaps, one long cycle or full fan-out" {
    var refs: [ir.max_loop_values]ir.Ref = undefined;
    for (&refs, 0..) |*ref, i| ref.* = @intCast(1 + (i ^ 1));
    try check(&refs);
    for (&refs, 0..) |*ref, i| ref.* = @intCast(1 + (i + 1) % refs.len);
    try check(&refs);
    @memset(&refs, 1);
    try check(&refs);
}
