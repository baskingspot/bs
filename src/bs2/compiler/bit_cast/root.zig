//! Zig 0.17 @bitCast uses logical widths, before rounding to storage or ABI sizes.

const std = @import("std");
const testing = std.testing;

pub const Type = union(enum) {
    integer: u16,
    comptime_int,
    boolean,
    void_value,
    float: u16,
    record: ?u16, // Only packed records have a bit width.
    array: struct { len: u32, sentinel: bool, elem_bits: u16 },
    vector: struct { len: u32, lane_bits: u16 },
    pointer_vector,
    pointer,
    optional,
    invalid,

    fn bits(t: Type) ?u64 {
        return switch (t) {
            .integer, .float => |n| n,
            .record => |n| n orelse return null,
            .boolean => 1,
            .void_value => 0,
            .array => |a| (@as(u64, a.len) + @intFromBool(a.sentinel)) * a.elem_bits,
            .vector => |v| @as(u64, v.len) * v.lane_bits,
            .pointer, .optional, .pointer_vector, .comptime_int, .invalid => null,
        };
    }

    fn pointerLike(t: Type) bool {
        return t == .pointer or t == .optional or t == .pointer_vector;
    }
};

pub const Issue = union(enum) {
    destination: ?enum { ptrCast, ptrFromInt },
    source: ?enum { intFromPtr },
    mismatch: struct { dest: u64, src: u64 },
};

/// An unresolved operand leaves validation to the specialized lowering path.
/// It cannot rescue an invalid destination. Only .source blames the operand.
pub fn check(to: Type, operand: ?Type) ?Issue {
    const dest = to.bits() orelse {
        if (to.pointerLike()) if (operand) |from| switch (from) {
            .integer, .comptime_int => return .{ .destination = .ptrFromInt },
            .pointer => return .{ .destination = .ptrCast },
            else => {},
        };
        return .{ .destination = null };
    };
    const from = operand orelse return null;
    const src = from.bits() orelse return .{ .source = if (from.pointerLike() and to == .integer) .intFromPtr else null };
    if (dest != src) return .{ .mismatch = .{ .dest = dest, .src = src } };
    return null;
}

test "logical widths include sentinels and exclude carrier padding" {
    const cases = [_]struct { Type, u64 }{
        .{ .void_value, 0 },
        .{ .boolean, 1 },
        .{ .{ .record = 7 }, 7 },
        .{ .{ .float = 80 }, 80 },
        .{ .{ .array = .{ .len = 3, .sentinel = true, .elem_bits = 7 } }, 28 },
        .{ .{ .array = .{ .len = 3, .sentinel = false, .elem_bits = 7 } }, 21 },
        .{ .{ .array = .{ .len = 0xffffffff, .sentinel = true, .elem_bits = 8 } }, 0x800000000 },
        .{ .{ .vector = .{ .len = 3, .lane_bits = 5 } }, 15 },
    };
    for (cases) |a| for (cases) |b| {
        const expected: ?Issue = if (a[1] == b[1]) null else .{ .mismatch = .{ .dest = a[1], .src = b[1] } };
        try testing.expectEqualDeep(expected, check(a[0], b[0]));
    };
    for (0..130) |n| {
        const width: u16 = @intCast(n);
        try testing.expect(check(.{ .record = width }, .{ .integer = width }) == null);
        try testing.expect(check(.{ .integer = width }, .{ .integer = width + 1 }).? == .mismatch);
    }
}

test "destination wins when both sides are illegal; hints depend on direction and outer type" {
    const int: Type = .{ .integer = 64 };
    for ([_]Type{ .pointer, .optional, .pointer_vector }) |ptr| {
        try testing.expectEqualDeep(Issue{ .destination = .ptrCast }, check(ptr, .pointer).?);
        try testing.expectEqualDeep(Issue{ .destination = .ptrFromInt }, check(ptr, int).?);
        try testing.expectEqualDeep(Issue{ .destination = .ptrFromInt }, check(ptr, .comptime_int).?);
        try testing.expectEqualDeep(Issue{ .source = .intFromPtr }, check(int, ptr).?);
        try testing.expectEqualDeep(Issue{ .source = null }, check(.{ .float = 64 }, ptr).?);
        for ([_]Type{ .optional, .pointer_vector, .invalid, .{ .record = null } }) |other|
            try testing.expectEqualDeep(Issue{ .destination = null }, check(ptr, other).?);
    }
    for ([_]Type{ .invalid, .comptime_int, .{ .record = null } }) |bad| {
        try testing.expectEqualDeep(Issue{ .destination = null }, check(bad, .pointer).?);
        try testing.expectEqualDeep(Issue{ .destination = null }, check(bad, null).?);
        try testing.expectEqualDeep(Issue{ .source = null }, check(int, bad).?);
    }
    try testing.expect(check(int, null) == null);
}
