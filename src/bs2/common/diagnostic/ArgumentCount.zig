//! Counts in source, before ABI expansion and excluding an implicit receiver.

const std = @import("std");

const ArgumentCount = @This();

expected: u8,
found: u8,
member: bool,
variadic: bool,

pub fn mismatch(parameters: u8, explicit: u8, member: bool, variadic: bool) ?ArgumentCount {
    const expected = parameters - @as(u8, @intFromBool(member));
    if (explicit == expected or (variadic and explicit > expected)) return null;
    return .{ .expected = expected, .found = explicit, .member = member, .variadic = variadic };
}

test "compare source arity against the full argument list" {
    for (0..9) |n| for (0..9) |m| for ([_]bool{ false, true }) |member| for ([_]bool{ false, true }) |variadic| {
        if (member and n == 0) continue;
        const total = m + @intFromBool(member);
        const wrong = if (variadic) total < n else total != n;
        const result = mismatch(@intCast(n), @intCast(m), member, variadic);
        try std.testing.expectEqual(wrong, result != null);
        if (result) |r| {
            try std.testing.expectEqual(n, r.expected + @intFromBool(member));
            try std.testing.expectEqual(m, r.found);
        }
    };
}
