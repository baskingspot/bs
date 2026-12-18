//! Scalar enums with nonempty declarations and backing integers up to 64 bits.
//! The caller keeps the assigned values in declaration order alongside names.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const Int = @import("types").Int;

pub const Assignment = struct {
    tag: Int,
    inferred: bool,
    next: i128,

    pub fn init(backing: ?Int, count: u32) Assignment {
        return .{
            .tag = backing orelse (Int.init(.unsigned, std.math.log2_int_ceil(u32, count)) catch unreachable),
            .inferred = backing == null,
            .next = 0,
        };
    }

    /// Zig coerces all explicit values before diagnosing any implicit overflow
    /// or collision. Even one past maxInt(u64) can be replaced by a new literal.
    pub fn assign(a: *Assignment, explicit: ?i128) error{OutOfRange}!i128 {
        if (explicit) |n| if (!a.tag.fits(n)) return error.OutOfRange;
        const n = explicit orelse a.next;
        a.next = n + 1;
        return n;
    }

    pub const Problem = union(enum) { overflow: usize, duplicate: usize, no_holes };

    pub fn finish(a: Assignment, scratch: Allocator, values: []const i128, nonexhaustive: bool) !?Problem {
        // AstGen requires a backing type for both explicit tags and `_`.
        if (a.inferred) return null;
        var used: std.AutoHashMapUnmanaged(i128, void) = .empty;
        defer used.deinit(scratch);
        try used.ensureTotalCapacity(scratch, @intCast(values.len));
        for (values, 0..) |n, i| {
            if (!a.tag.fits(n)) return .{ .overflow = i };
            if (used.getOrPutAssumeCapacity(n).found_existing) return .{ .duplicate = i };
        }
        if (nonexhaustive and full(a.tag, values.len)) return .no_holes;
        return null;
    }
};

fn full(tag: Int, count: usize) bool {
    return count == @as(u128, 1) << @intCast(tag.bits());
}

pub const Check = union(enum) {
    accept,
    reject,
    interval: struct { first: i128, last: i128 },
    sparse: []const i128,
};

/// Check a backing integer already coerced to tag. For an unknown operand,
/// sparse borrows the validated values for as long as the caller needs them.
pub fn validity(tag: Int, values: []const i128, nonexhaustive: bool, known: ?Int.Literal) Check {
    if (nonexhaustive or full(tag, values.len)) return .accept;
    if (known) |n| return if (std.mem.findScalar(i128, values, @intCast(n)) != null) .accept else .reject;
    const lo = std.mem.min(i128, values);
    const hi = std.mem.max(i128, values);
    // Distinct values fill their interval iff its length matches their count.
    if (hi - lo + 1 == values.len) return .{ .interval = .{ .first = lo, .last = hi } };
    return .{ .sparse = values };
}

test "inferred tags use the smallest unsigned type and need no scratch" {
    var values: [9]i128 = undefined;
    for ([_]u16{ 0, 1, 2, 2, 3, 3, 3, 3, 4 }, 1..) |bits, count| {
        var a: Assignment = .init(null, @intCast(count));
        try testing.expectEqual(.unsigned, a.tag.signedness());
        try testing.expectEqual(bits, a.tag.bits());
        for (values[0..count], 0..) |*value, i| {
            value.* = try a.assign(null);
            try testing.expectEqual(i, value.*);
        }
        try testing.expectEqual(null, try a.finish(testing.failing_allocator, values[0..count], false));
    }
}

test "one to three fields over small backing types and adjacent outliers" {
    inline for (.{ u1, i1, u2, i2, u3, i3 }) |T| {
        const tag = try Int.init(@typeInfo(T).int.signedness, @bitSizeOf(T));
        const lo = std.math.minInt(T);
        const hi = std.math.maxInt(T);
        var options: [hi - lo + 4]?i128 = undefined;
        options[0] = null;
        for (options[1..], 0..) |*value, i| value.* = lo - 1 + @as(i128, i);
        for (options) |x| {
            const first = x orelse 0;
            try checkFields(tag, lo, hi, &.{x}, &.{first});
            for (options) |y| {
                const second = y orelse first + 1;
                try checkFields(tag, lo, hi, &.{ x, y }, &.{ first, second });
                for (options) |z| {
                    // Distance from the nearest literal, even across two implicit fields.
                    const third = z orelse if (y) |n| n + 1 else first + 2;
                    try checkFields(tag, lo, hi, &.{ x, y, z }, &.{ first, second, third });
                }
            }
        }
    }
}

fn checkFields(tag: Int, lo: i128, hi: i128, fields: []const ?i128, expected: []const i128) !void {
    var a: Assignment = .init(tag, @intCast(fields.len));
    var storage: [3]i128 = undefined;
    const values = storage[0..fields.len];
    for (fields, expected, values) |field, n, *value| {
        if (field != null and (n < lo or n > hi)) return testing.expectError(error.OutOfRange, a.assign(field));
        value.* = try a.assign(field);
        try testing.expectEqual(n, value.*);
    }

    // A truth table over the actual integers doubles as the membership oracle.
    var named: [8]bool = @splat(false);
    var problem: ?Assignment.Problem = null;
    for (expected, 0..) |n, i| {
        if (n > hi) {
            problem = .{ .overflow = i };
            break;
        }
        const slot: usize = @intCast(n - lo);
        if (named[slot]) {
            problem = .{ .duplicate = i };
            break;
        }
        named[slot] = true;
    }
    const domain = named[0..@intCast(hi - lo + 1)];
    var buf: [512]u8 = undefined;
    for ([_]bool{ false, true }) |open| {
        var scratch = std.heap.FixedBufferAllocator.init(&buf);
        if (problem == null and open and std.mem.allEqual(bool, domain, true)) problem = .no_holes;
        try testing.expectEqualDeep(problem, try a.finish(scratch.allocator(), values, open));
        if (problem != null) continue;
        const runtime = validity(tag, values, open, null);
        for (domain, 0..) |present, i| {
            const n = lo + @as(i128, i);
            const folded = validity(tag, values, open, n);
            try testing.expect(if (open or present) folded == .accept else folded == .reject);
            const allowed = switch (runtime) {
                .accept => true,
                .reject => unreachable,
                .interval => |r| n >= r.first and n <= r.last,
                .sparse => |tags| std.mem.findScalar(i128, tags, n) != null,
            };
            try testing.expectEqual(open or present, allowed);
        }
    }
}
