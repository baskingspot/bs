//! Fixed-width Zig integers. Identity is by value, independent of the target.

const std = @import("std");
const testing = std.testing;
const builtin = @import("builtin");

/// Negative widths denote signed types. Zero denotes only u0.
pub const Int = enum(i17) {
    _,

    pub fn init(sign: std.lang.Signedness, width: u32) error{InvalidWidth}!Int {
        if (width > std.math.maxInt(u16) or (width == 0 and sign == .signed)) return error.InvalidWidth;
        const n: i17 = @intCast(width);
        return @fromBackingInt(if (sign == .signed) -n else n);
    }

    pub fn signedness(t: Int) std.lang.Signedness {
        return if (@backingInt(t) < 0) .signed else .unsigned;
    }

    pub fn bits(t: Int) u16 {
        return @intCast(@abs(@backingInt(t)));
    }

    pub fn fits(t: Int, value: i128) bool {
        if (value < 0 and t.signedness() == .unsigned) return false;
        // Complement negatives to count only the bits below the sign extension.
        const payload: u128 = @intCast(if (value < 0) ~value else value);
        return 128 - @clz(payload) + @intFromBool(t.signedness() == .signed) <= t.bits();
    }

    /// True when every source value is representable without a runtime check.
    pub fn canCoerceTo(src: Int, dst: Int) bool {
        if (src.signedness() == dst.signedness()) return src.bits() <= dst.bits();
        return src.signedness() == .unsigned and src.bits() < dst.bits();
    }

    pub fn abiSize(t: Int, target: *const std.Target) u16 {
        return std.zig.target.intByteSize(target, t.bits());
    }

    pub fn abiAlignment(t: Int, target: *const std.Target) u16 {
        return std.zig.target.intAlignment(target, t.bits());
    }
};

test "canonical widths cover Zig's integer type domain" {
    try testing.expectError(error.InvalidWidth, Int.init(.signed, 0));
    for ([_]std.lang.Signedness{ .unsigned, .signed }) |sign| {
        try testing.expectError(error.InvalidWidth, Int.init(sign, 65536));
        for (0..65536) |n| {
            if (sign == .signed and n == 0) continue;
            const t = try Int.init(sign, @intCast(n));
            try testing.expectEqual(sign, t.signedness());
            try testing.expectEqual(n, t.bits());
        }
    }
}

test "range boundaries and coercions agree with inclusion of Zig integer intervals" {
    const types = .{ u0, u1, i1, u2, i2, u7, i7, u8, i8, u31, i32, u64, i65, u126, i127 };
    inline for (types) |S| {
        const src = try Int.init(@typeInfo(S).int.signedness, @bitSizeOf(S));
        const lo = std.math.minInt(S);
        const hi = std.math.maxInt(S);
        try testing.expect(!src.fits(lo - 1));
        try testing.expect(src.fits(lo));
        try testing.expect(src.fits(hi));
        try testing.expect(!src.fits(hi + 1));
        inline for (types) |D| {
            const dst = try Int.init(@typeInfo(D).int.signedness, @bitSizeOf(D));
            try testing.expectEqual(lo >= std.math.minInt(D) and hi <= std.math.maxInt(D), src.canCoerceTo(dst));
        }
    }
    const wide = try Int.init(.signed, 128);
    try testing.expect(wide.fits(std.math.minInt(i128)));
    try testing.expect(wide.fits(std.math.maxInt(i128)));
}

test "ABI agrees with the compiling Zig target at padding and alignment boundaries" {
    comptime {
        @setEvalBranchQuota(10000);
        const target = &builtin.target;
        for (.{ u0, i1, u8, u9, i16, i17, u24, u32, i33, u64, i65, u128, u129, i257, u65535 }) |T| {
            const t = try Int.init(@typeInfo(T).int.signedness, @bitSizeOf(T));
            try testing.expectEqual(@sizeOf(T), t.abiSize(target));
            try testing.expectEqual(@alignOf(T), t.abiAlignment(target));
        }
    }
}
