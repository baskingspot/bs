//! Zig 0.17 @bitCast uses logical widths, before rounding to storage or ABI sizes.

const std = @import("std");
const testing = std.testing;

/// Adjacent lanes use scalar ABI slots. Each vector starts after any tail padding.
pub const VectorSlots = struct {
    len: u32,
    vector_bytes: u32,
    lane_bytes: u32,

    pub fn offset(slots: VectorSlots, index: usize) u32 {
        return @intCast(index / slots.len * slots.vector_bytes + index % slots.len * slots.lane_bytes);
    }
};

/// Consume logical lanes low bit first. Exhaust each word before taking the next.
pub const Cursor = struct {
    stride: u16,
    lane: usize = 0,
    offset: u16 = 0,

    pub fn take(src: *Cursor, bits: u16) Word {
        return .{ .src = src, .bits = bits };
    }

    pub const Word = struct {
        src: *Cursor,
        bits: u16,
        filled: u16 = 0,

        pub fn next(word: *Word) ?Part {
            if (word.filled == word.bits) return null;
            const src = word.src;
            const n = @min(word.bits - word.filled, src.stride - src.offset);
            const part: Part = .{
                .lane = src.lane,
                .right = src.offset,
                .left = word.filled,
                .bits = n,
                .interior = word.filled + n < word.bits,
            };
            word.filled += n;
            src.offset += n;
            if (src.offset == src.stride) {
                src.lane += 1;
                src.offset = 0;
            }
            return part;
        }
    };

    pub const Part = struct {
        lane: usize,
        right: u16,
        left: u16,
        bits: u16,
        interior: bool,

        // Destination truncation discards final padding. Interior sign bits
        // would overwrite the next lane, even after a partial read.
        pub fn mask(part: Part, carrier_bits: u16) ?u64 {
            if (!part.interior or part.right + part.bits >= carrier_bits) return null;
            return (@as(u64, 1) << @intCast(part.bits)) - 1;
        }
    };
};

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

test "signed carriers regroup like a flat stream of logical bits" {
    var rng = std.Random.DefaultPrng.init(0xca57);
    for (1..65) |in| {
        const carrier: u16 = if (in <= 8) 8 else if (in <= 16) 16 else if (in <= 32) 32 else 64;
        const ones: u64 = std.math.maxInt(u64);
        var lanes: [64]u64 = undefined;
        for (&lanes) |*lane| {
            const signed: u64 = @bitCast(rng.random().int(i64) >> @intCast(64 - in));
            lane.* = signed & (ones >> @intCast(64 - carrier));
        }
        for (1..65) |out| {
            errdefer std.debug.print("source width {d}, destination width {d}\n", .{ in, out });
            // Read in × out bits so every pair ends on a lane boundary.
            var cursor: Cursor = .{ .stride = @intCast(in) };
            for (0..in) |i| {
                var expected: u64 = 0;
                for (0..out) |bit| {
                    const pos = i * out + bit;
                    const one = (lanes[pos / in] >> @intCast(pos % in)) & 1;
                    expected |= one << @intCast(bit);
                }
                var actual: u64 = 0;
                var word = cursor.take(@intCast(out));
                while (word.next()) |p| {
                    var value = lanes[p.lane] >> @intCast(p.right);
                    if (p.mask(carrier)) |mask| value &= mask;
                    actual |= value << @intCast(p.left);
                }
                try testing.expectEqual(expected, actual & (ones >> @intCast(64 - out)));
            }
            try testing.expectEqual(out, cursor.lane);
            try testing.expectEqual(0, cursor.offset);
        }
    }
}

test "vector slots skip tail padding only between vectors" {
    const slots: VectorSlots = .{ .len = 3, .vector_bytes = 8, .lane_bytes = 2 };
    for ([_]u32{ 0, 2, 4, 8, 10, 12, 16 }, 0..) |offset, i| try testing.expectEqual(offset, slots.offset(i));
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
