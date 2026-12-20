//! Enum tag assignment is independent of the runtime register width.
//! The caller keeps the assigned values in declaration order alongside names.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const Int = @import("types").Int;
const Literal = Int.Literal;

/// Unlike declarations, @Enum's decoded names haven't passed AstGen's
/// duplicate check. The returned map borrows names in declaration order.
pub fn reify(gpa: Allocator, tag: Int, nonexhaustive: bool, names: []const []const u8, values: []const Literal, duplicate: *usize) !std.array_hash_map.String(Literal) {
    if (names.len != values.len) return error.ArrayLengthMismatch;
    if (names.len == 0 and !nonexhaustive) return error.UnsupportedEnum;
    const assignment: Assignment = .init(tag, @intCast(names.len));
    if (try assignment.finish(gpa, values, nonexhaustive)) |problem| return switch (problem) {
        .overflow => error.OutOfRange,
        .duplicate => |i| {
            duplicate.* = i;
            return error.DuplicateEnumTag;
        },
        .no_holes => error.InvalidEnumTag,
    };
    var fields: std.array_hash_map.String(Literal) = .empty;
    errdefer fields.deinit(gpa);
    try fields.ensureTotalCapacity(gpa, names.len);
    for (names, values) |name, value| {
        const entry = fields.getOrPutAssumeCapacity(name);
        if (entry.found_existing) {
            duplicate.* = fields.count();
            return error.DuplicateName;
        }
        entry.value_ptr.* = value;
    }
    return fields;
}

test "reified fields agree with Zig and reject invalid inputs" {
    const gpa = testing.allocator;
    const tag = try Int.init(.signed, 2);
    const E = @Enum(i2, .nonexhaustive, &.{ "z", "a" }, &.{ -2, 1 });
    var duplicate: usize = undefined;
    var fields = try reify(gpa, tag, true, &.{ "z", "a" }, &.{ -2, 1 }, &duplicate);
    defer fields.deinit(gpa);
    inline for (@typeInfo(E).@"enum".field_names, 0..) |name, index| {
        try testing.expectEqualStrings(name, fields.keys()[index]);
        try testing.expectEqual(@backingInt(@field(E, name)), fields.get(name).?);
    }
    try testing.expectError(error.DuplicateName, reify(gpa, tag, false, &.{ "a", "a" }, &.{ 0, 1 }, &duplicate));
    try testing.expectEqual(1, duplicate);
    try testing.expectError(error.DuplicateEnumTag, reify(gpa, tag, false, &.{ "a", "b", "c" }, &.{ -1, 0, -1 }, &duplicate));
    try testing.expectEqual(2, duplicate);
    try testing.expectError(error.ArrayLengthMismatch, reify(gpa, tag, false, &.{"a"}, &.{}, &duplicate));
    try testing.expectError(error.OutOfRange, reify(gpa, tag, false, &.{"a"}, &.{2}, &duplicate));
    try testing.expectError(error.InvalidEnumTag, reify(gpa, tag, true, &.{ "a", "b", "c", "d" }, &.{ -2, -1, 0, 1 }, &duplicate));
}

pub const Assignment = struct {
    tag: Int,
    inferred: bool,
    next: ?Literal,

    pub fn init(backing: ?Int, count: u32) Assignment {
        return .{
            .tag = backing orelse (Int.init(.unsigned, std.math.log2_int_ceil(u32, @max(count, 1))) catch unreachable),
            .inferred = backing == null,
            .next = 0,
        };
    }

    /// Zig coerces all explicit values before diagnosing any implicit overflow
    /// or collision. Even one past maxInt(u128) can be replaced by a new literal.
    pub fn assign(a: *Assignment, explicit: ?Literal) error{ OutOfRange, UnsupportedEnum }!Literal {
        if (explicit) |n| if (!a.tag.fits(n)) return error.OutOfRange;
        const n = explicit orelse a.next orelse return error.UnsupportedEnum;
        a.next = std.math.add(Literal, n, 1) catch null;
        return n;
    }

    pub const Problem = union(enum) { overflow: usize, duplicate: usize, no_holes };

    pub fn finish(a: Assignment, scratch: Allocator, values: []const Literal, nonexhaustive: bool) !?Problem {
        // AstGen requires a backing type for both explicit tags and `_`.
        if (a.inferred) return null;
        var used: std.AutoHashMapUnmanaged(Literal, void) = .empty;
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
    return tag.bits() < @bitSizeOf(usize) and count == @as(usize, 1) << @intCast(tag.bits());
}

pub const Check = union(enum) {
    accept,
    reject,
    interval: struct { first: i128, last: i128 },
    sparse: []const Literal,
};

/// Check a backing integer already coerced to tag. For an unknown operand,
/// sparse borrows the validated values for as long as the caller needs them.
pub fn validity(tag: Int, values: []const Literal, nonexhaustive: bool, known: ?Literal) Check {
    if (nonexhaustive or full(tag, values.len)) return .accept;
    if (known) |n| return if (std.mem.findScalar(Literal, values, n) != null) .accept else .reject;
    if (tag.bits() > 64) return .{ .sparse = values };
    const lo: i128 = @intCast(std.mem.min(Literal, values));
    const hi: i128 = @intCast(std.mem.max(Literal, values));
    // Distinct values fill their interval iff its length matches their count.
    if (hi - lo + 1 == values.len) return .{ .interval = .{ .first = lo, .last = hi } };
    return .{ .sparse = values };
}

test "wide tag boundaries agree with native integers, including a reset after the maximum" {
    inline for (.{ i33, u33, i65, u65, i95, u95, i127, u127, i128, u128 }) |T| {
        const int = @typeInfo(T).int;
        const tag = try Int.init(int.signedness, int.bits);
        const min = std.math.minInt(T);
        const max = std.math.maxInt(T);
        var a: Assignment = .init(tag, 3);
        try testing.expectError(error.OutOfRange, a.assign(min - 1));
        try testing.expectError(error.OutOfRange, a.assign(max + 1));
        const values = [_]Literal{ try a.assign(max), try a.assign(min), try a.assign(null) };
        try testing.expectEqualSlices(Literal, &.{ max, min, min + 1 }, &values);
        try testing.expectEqual(null, try a.finish(testing.allocator, &values, true));
        const overflow = [_]Literal{ try a.assign(max), try a.assign(null) };
        try testing.expectEqualDeep(@as(?Assignment.Problem, .{ .overflow = 1 }), try a.finish(testing.allocator, &overflow, false));
    }
}

test "inferred tags use the smallest unsigned type and need no scratch" {
    var values: [9]Literal = undefined;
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
        var options: [hi - lo + 4]?Literal = undefined;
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

fn checkFields(tag: Int, lo: i128, hi: i128, fields: []const ?Literal, expected: []const Literal) !void {
    var a: Assignment = .init(tag, @intCast(fields.len));
    var storage: [3]Literal = undefined;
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
                .sparse => |tags| std.mem.findScalar(Literal, tags, n) != null,
            };
            try testing.expectEqual(open or present, allowed);
        }
    }
}
