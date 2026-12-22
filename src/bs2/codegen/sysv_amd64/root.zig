//! System V AMD64 calls. Assign each argument once in source order.
//! The integer and SSE banks spill independently into one stack sequence.

const std = @import("std");
const testing = std.testing;

pub const gp_count = 6;
pub const xmm_count = 8;
pub const fp_base = gp_count * 8;
pub const save_size = fp_base + xmm_count * 16;

pub fn integerSlot(bits: u16) bool {
    return switch (bits) {
        8, 16, 32, 64 => true,
        else => false,
    };
}

/// A single INTEGER eightbyte carries the record in its low bits. Only
/// accept natural integer widths that fill the record without padding.
pub fn integerRecord(size: u32, alignment: u32, offset: u32, bits: u16) bool {
    return integerSlot(bits) and size == bits / 8 and alignment == size and offset == 0;
}

test "only the supported padding-free integer record uses a scalar slot" {
    for ([_]u16{ 8, 16, 32, 64 }) |bits| {
        const size = bits / 8;
        try testing.expect(integerRecord(size, size, 0, bits));
        try testing.expect(!integerRecord(size, size, 0, bits - 1));
    }
    try testing.expect(!integerRecord(3, 3, 0, 24));
    try testing.expect(!integerRecord(16, 16, 0, 128));
    try testing.expect(!integerRecord(4, 4, 0, 24));
    try testing.expect(!integerRecord(8, 4, 0, 32));
    try testing.expect(!integerRecord(4, 1, 0, 32));
    try testing.expect(!integerRecord(4, 4, 1, 32));
}

/// Bank-relative register index, or eight-byte slot above the return address.
pub const Location = union(enum) { gp: u8, xmm: u8, stack: usize };

pub const Arguments = struct {
    gp: u8,
    xmm: u8,
    stack: usize,

    pub const empty: Arguments = .{ .gp = 0, .xmm = 0, .stack = 0 };

    /// First word of va_list: two byte offsets into the same register save area.
    pub fn vaOffsets(a: Arguments) u64 {
        return ((fp_base + @as(u64, a.xmm) * 16) << 32) | @as(u64, a.gp) * 8;
    }

    /// A native vector occupies one SSE register or two aligned stack slots.
    pub fn vector(a: *Arguments) Location {
        if (a.xmm < xmm_count) return a.next(true);
        return a.stack16();
    }

    /// Binary80 always needs this space, regardless of register pressure.
    pub fn stack16(a: *Arguments) Location {
        a.stack = std.mem.alignForward(usize, a.stack, 2);
        defer a.stack += 2;
        return .{ .stack = a.stack };
    }

    /// Natural integer and pointer records need at most eight-byte alignment.
    /// Round their stack extent, never the number of bytes read from the source.
    pub fn memory(a: *Arguments, bytes: u32) Location {
        defer a.stack += (@as(usize, bytes) + 7) / 8;
        return .{ .stack = a.stack };
    }

    /// Both INTEGER eightbytes must fit. Leave a lone GP for the next argument.
    pub fn record(a: *Arguments, bytes: u32) Location {
        if (bytes > 16 or a.gp + 2 > gp_count) return a.memory(bytes);
        defer a.gp += 2;
        return .{ .gp = a.gp };
    }

    pub fn next(a: *Arguments, float: bool) Location {
        if (float and a.xmm < xmm_count) {
            defer a.xmm += 1;
            return .{ .xmm = a.xmm };
        }
        if (!float and a.gp < gp_count) {
            defer a.gp += 1;
            return .{ .gp = a.gp };
        }
        defer a.stack += 1;
        return .{ .stack = a.stack };
    }
};

/// Scalar-only fast path. Vector padding depends on argument order.
pub fn stackSlots(total: u8, floats: u8) u8 {
    return (total - floats -| gp_count) + (floats -| xmm_count);
}

test "mixed argument locations match independent bank ranks and a byte stack" {
    // Count earlier arguments of each class directly, including spilled ones.
    for ([_][]const u8{ "vvvvvvvvvvvvvvvvvvvvv", "gvgvgvgvgvgvgvvv", "ffffvfvfvfgvvgvf", "ggggggggvvvvvvvvvvgvf", "gggggggvvvvvvvvvgvgvv", "tgggggggtfvfvfvfvtftg" }) |classes| {
        var args: Arguments = .empty;
        var bytes: usize = 0;
        for (classes, 0..) |class, i| {
            const integers = std.mem.countScalar(u8, classes[0..i], 'g');
            const rank = i - integers - std.mem.countScalar(u8, classes[0..i], 't');
            const expected: Location = if (class == 'g' and integers < 6)
                .{ .gp = @intCast(integers) }
            else if ((class == 'v' or class == 'f') and rank < 8)
                .{ .xmm = @intCast(rank) }
            else blk: {
                const size: usize = if (class == 'v' or class == 't') 16 else 8;
                while (bytes % size != 0) bytes += 1;
                const offset = bytes;
                bytes += size;
                break :blk .{ .stack = @intCast(offset / 8) };
            };
            try testing.expectEqualDeep(expected, switch (class) {
                't' => args.stack16(),
                'v' => args.vector(),
                else => args.next(class == 'f'),
            });
            try testing.expectEqual(bytes / 8, args.stack);
        }
    }
}

test "MEMORY consumes neither bank and shares stack order with both spills" {
    var args: Arguments = .empty;
    try testing.expectEqual(0, args.memory(17).stack);
    for (0..6) |i| try testing.expectEqual(i, args.next(false).gp);
    try testing.expectEqual(3, args.next(false).stack);
    try testing.expectEqual(4, args.memory(32).stack);
    for (0..8) |i| try testing.expectEqual(i, args.next(true).xmm);
    try testing.expectEqual(8, args.next(true).stack);
    try testing.expectEqual(9, args.memory(2048).stack);
    try testing.expectEqual(266, args.vector().stack);
    try testing.expectEqual(268, args.stack);
}

test "every reachable prefix assigns the next scalar to the first unoccupied slot" {
    // Two prefixes with the same class counts have identical remaining banks.
    // Check both transitions through the cursor's full range.
    for (0..255) |n| {
        for (0..n + 1) |f| {
            const g = n - f;
            var prefix: Arguments = .empty;
            for (0..f) |_| _ = prefix.next(true);
            for (0..g) |_| _ = prefix.next(false);
            const used = @min(f, 8) + @min(g, 6);
            const stack: u8 = @intCast(n - used);
            try testing.expectEqual(stack, prefix.stack);
            try testing.expectEqual(@as(u32, @min(g, 6)) * 8, @as(u32, @truncate(prefix.vaOffsets())));
            try testing.expectEqual(48 + @as(u64, @min(f, 8)) * 16, prefix.vaOffsets() >> 32);
            for ([_]bool{ false, true }) |float| {
                var args = prefix;
                const expected: Location = if (float and f < 8)
                    .{ .xmm = @intCast(f) }
                else if (!float and g < 6)
                    .{ .gp = @intCast(g) }
                else
                    .{ .stack = stack };
                try testing.expectEqualDeep(expected, args.next(float));
                try testing.expectEqual(args.stack, stackSlots(@intCast(n + 1), @intCast(f + @intFromBool(float))));
            }
        }
    }
}
