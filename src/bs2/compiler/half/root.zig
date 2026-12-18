//! Binary16 conversions for scalar evaluation. Keep the bit carrier across
//! widening: x86-64-v2 Zig preserves even a signaling NaN's payload.

const std = @import("std");
const testing = std.testing;

pub fn widen(comptime F: type, bits: u16) F {
    const U = @Int(.unsigned, @bitSizeOf(F));
    if (bits & 0x7fff > 0x7c00) {
        const sign = @as(U, bits >> 15) << (@bitSizeOf(F) - 1);
        const payload = @as(U, bits & 0x3ff) << (std.math.floatMantissaBits(F) - 10);
        return @bitCast(sign | @as(U, @bitCast(std.math.inf(F))) | payload);
    }
    return @as(f16, @bitCast(bits));
}

pub fn narrow(x: anytype) u16 {
    // Convert directly, including from f128. An intermediate f32 can erase
    // the bit distinguishing an exact midpoint from its neighbor.
    return @bitCast(@as(f16, @floatCast(x)));
}

test "all binary16 encodings widen exactly and narrow back, quieting NaNs" {
    inline for (.{ f32, f64 }) |F| {
        for (0..65536) |i| {
            const bits: u16 = @intCast(i);
            const x = widen(F, bits);
            const nan = bits & 0x7fff > 0x7c00;
            if (nan) try testing.expect(std.math.isNan(x)) else try testing.expectEqual(@as(F, @as(f16, @bitCast(bits))), x);
            try testing.expectEqual(if (nan) bits | 0x200 else bits, narrow(x));
        }
    }
}

test "every positive midpoint rounds to even, including underflow and overflow" {
    for (0..0x7c00) |i| {
        const lo: u16 = @intCast(i);
        const a: f64 = @as(f16, @bitCast(lo));
        const b: f64 = if (lo == 0x7bff) 65536 else @as(f16, @bitCast(lo + 1));
        const mid = (a + b) / 2;
        const bits: u64 = @bitCast(mid);
        try testing.expectEqual(lo, narrow(@as(f64, @bitCast(bits - 1))));
        try testing.expectEqual(lo + (lo & 1), narrow(mid));
        try testing.expectEqual(lo + 1, narrow(@as(f64, @bitCast(bits + 1))));
    }
}
