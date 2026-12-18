//! x86_64 packed struct fields occupy consecutive bits, least significant first.
//! Packed union fields overlap at bit zero and must agree on the width.
//! The backing integer constrains the total, never the individual offsets.

const std = @import("std");
const testing = std.testing;

const Int = @import("types").Int;

pub const Layout = struct {
    overlay: bool,
    bits: ?u16 = null,

    pub fn place(l: *Layout, ty: Int) !u16 {
        const offset = if (l.overlay) 0 else l.bits orelse 0;
        if (l.overlay and l.bits != null and l.bits.? != ty.bits()) return error.TypeMismatch;
        l.bits = std.math.add(u16, offset, ty.bits()) catch return error.Overflow;
        return offset;
    }

    pub fn finish(l: Layout, backing: ?Int) !Int {
        if (l.overlay and l.bits == null) return error.EmptyUnion;
        const bits = l.bits orelse 0;
        if (backing) |ty| {
            if (ty.bits() != bits) return error.TypeMismatch;
            return ty;
        }
        return Int.init(.unsigned, bits);
    }
};

pub const Value = struct {
    bits: u16,
    raw: u64,

    pub fn init(bits: u16) Value {
        return .{ .bits = bits, .raw = 0 };
    }

    /// Initialize each selected field once, at the offset returned by Layout.
    pub fn put(v: *Value, offset: u16, ty: Int, n: i128) !void {
        if (v.bits > 64 or offset > v.bits or ty.bits() > v.bits - offset) return error.UnsupportedDeclaration;
        if (!ty.fits(n)) return error.OutOfRange;
        if (ty.bits() == 0) return;
        const mask = (@as(i128, 1) << @intCast(ty.bits())) - 1;
        v.raw |= @as(u64, @intCast(n & mask)) << @intCast(offset);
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
    var layout: Layout = .{ .overlay = false };
    const x = try Int.init(.signed, 3);
    const y = try Int.init(.unsigned, 1);
    const z = try Int.init(.unsigned, 4);
    const a = try layout.place(x);
    const b = try layout.place(y);
    const c = try layout.place(z);
    const backing = try layout.finish(try Int.init(.signed, @bitSizeOf(P)));
    for (0..256) |n| {
        const p: P = @bitCast(@as(u8, @intCast(n)));
        var v: Value = .init(backing.bits());
        try v.put(c, z, p.z);
        try v.put(a, x, p.x);
        try v.put(b, y, @intFromBool(p.y));
        try testing.expectEqual(n, try v.cast(try Int.init(.unsigned, 8)));
        try testing.expectEqual(@as(i8, @bitCast(p)), try v.cast(try Int.init(.signed, 8)));
    }
}

test "full carrier and rejected fields" {
    var v: Value = .init(64);
    const wide = try Int.init(.unsigned, 64);
    try testing.expectError(error.OutOfRange, v.put(0, wide, -1));
    try v.put(0, wide, std.math.maxInt(u64));
    try v.put(64, try Int.init(.unsigned, 0), 0);
    try testing.expectEqual(-1, try v.cast(try Int.init(.signed, 64)));
    try testing.expectError(error.UnsupportedDeclaration, v.put(1, wide, 0));
}

test "union width comes from every variant, including zero-bit variants" {
    var u: Layout = .{ .overlay = true };
    try testing.expectError(error.EmptyUnion, u.finish(null));
    const signed = try Int.init(.signed, 13);
    try testing.expectEqual(0, try u.place(signed));
    try testing.expectEqual(0, try u.place(signed.magnitude()));
    try testing.expectEqual(signed.magnitude(), try u.finish(null));
    try testing.expectEqual(signed, try u.finish(signed));
    const zero = try Int.init(.unsigned, 0);
    try testing.expectError(error.TypeMismatch, u.finish(zero));
    u = .{ .overlay = true };
    try testing.expectEqual(0, try u.place(zero));
    try testing.expectError(error.TypeMismatch, u.place(signed));
}
