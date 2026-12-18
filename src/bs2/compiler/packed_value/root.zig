//! x86_64 packed fields occupy consecutive bits, least significant first.
//! The backing integer constrains the total, never the individual offsets.

const std = @import("std");
const testing = std.testing;

const Int = @import("types").Int;

pub const Value = struct {
    bits: u16,
    raw: u64,

    pub const empty: Value = .{ .bits = 0, .raw = 0 };

    pub fn append(v: *Value, ty: Int, n: i128) !void {
        if (ty.bits() > 64 - v.bits) return error.UnsupportedDeclaration;
        if (!ty.fits(n)) return error.OutOfRange;
        if (ty.bits() == 0) return;
        const mask = (@as(i128, 1) << @intCast(ty.bits())) - 1;
        v.raw |= @as(u64, @intCast(n & mask)) << @intCast(v.bits);
        v.bits += ty.bits();
    }

    pub fn checkBacking(v: Value, backing: ?Int) !void {
        if (backing) |ty| if (ty.bits() != v.bits) return error.TypeMismatch;
    }

    pub fn cast(v: Value, to: Int) !i128 {
        if (v.bits != to.bits()) return error.InvalidBitCast;
        if (to.signedness() == .unsigned) return v.raw;
        const sign = @as(u64, 1) << @intCast(v.bits - 1);
        return @as(i128, v.raw ^ sign) - sign;
    }
};

test "all field patterns agree with Zig including signed boundaries" {
    const P = packed struct(i8) { x: i3, y: bool, z: u4 };
    for (0..256) |n| {
        const p: P = @bitCast(@as(u8, @intCast(n)));
        var v: Value = .empty;
        try v.append(try Int.init(.signed, 3), p.x);
        try v.append(try Int.init(.unsigned, 1), @intFromBool(p.y));
        try v.append(try Int.init(.unsigned, 4), p.z);
        try testing.expectEqual(n, try v.cast(try Int.init(.unsigned, 8)));
        try testing.expectEqual(@as(i8, @bitCast(p)), try v.cast(try Int.init(.signed, 8)));
    }
}

test "full carrier and rejected fields" {
    var v: Value = .empty;
    const wide = try Int.init(.unsigned, 64);
    try testing.expectError(error.OutOfRange, v.append(wide, -1));
    try v.append(wide, std.math.maxInt(u64));
    try v.append(try Int.init(.unsigned, 0), 0);
    try testing.expectEqual(-1, try v.cast(try Int.init(.signed, 64)));
    try testing.expectError(error.UnsupportedDeclaration, v.append(wide, 0));
}
