//! System V AMD64 calls. Assign each argument once in source order.
//! The integer and SSE banks spill independently into one stack sequence.

const std = @import("std");
const testing = std.testing;

pub const gp_count = 6;
const xmm_count = 8;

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

/// Home the unused GP registers just below RBP, in argument order.
/// The cursor skips saved RBP and RIP on reaching the stack arguments.
pub fn gpOffset(index: u8) i32 {
    const offset = (@as(i32, index) - gp_count) * 8;
    return if (offset < 0) offset else offset + 16;
}

test "GP cursor matches register homes and incoming stack slots" {
    var args: Arguments = .empty;
    for (0..255) |i| {
        const expected = switch (args.next(false)) {
            .gp => |reg| @as(i32, reg) * 8 - 48,
            .stack => |slot| 16 + @as(i32, slot) * 8,
            .xmm => unreachable,
        };
        try testing.expectEqual(expected, gpOffset(@intCast(i)));
    }
}

/// Bank-relative register index, or eight-byte slot above the return address.
pub const Location = union(enum) { gp: u8, xmm: u8, stack: u8 };

pub const Arguments = struct {
    gp: u8,
    xmm: u8,
    stack: u8,

    pub const empty: Arguments = .{ .gp = 0, .xmm = 0, .stack = 0 };

    /// A native vector occupies one SSE register or two aligned stack slots.
    pub fn vector(a: *Arguments) Location {
        if (a.xmm < xmm_count) return a.next(true);
        return a.stack16();
    }

    /// Binary80 always needs this space, regardless of register pressure.
    pub fn stack16(a: *Arguments) Location {
        a.stack = std.mem.alignForward(u8, a.stack, 2);
        defer a.stack += 2;
        return .{ .stack = a.stack };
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
