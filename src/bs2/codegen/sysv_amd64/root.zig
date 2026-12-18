//! Scalar System V AMD64 calls. Assign each argument once in source order.
//! The integer and SSE banks spill independently into one stack sequence.

const std = @import("std");
const testing = std.testing;

const gp_count = 6;
const xmm_count = 8;

/// Bank-relative register index, or eight-byte slot above the return address.
pub const Location = union(enum) { gp: u8, xmm: u8, stack: u8 };

pub const Arguments = struct {
    gp: u8,
    xmm: u8,
    stack: u8,

    pub const empty: Arguments = .{ .gp = 0, .xmm = 0, .stack = 0 };

    /// One cursor per signature, with at most 255 scalar arguments.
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

/// Size the outgoing area before emitting any transfers.
pub fn stackSlots(total: u8, floats: u8) u8 {
    return (total - floats -| gp_count) + (floats -| xmm_count);
}

test "every reachable prefix assigns the next scalar to the first unoccupied slot" {
    // Two prefixes with the same class counts have identical remaining banks.
    // Check both transitions from each state through the IR's 16-slot limit.
    for (0..16) |n| {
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
