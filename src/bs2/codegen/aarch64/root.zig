//! One A64 instruction per word. The caller writes words little-endian and
//! supplies signed byte displacements from the branch instruction itself.

const std = @import("std");
const testing = std.testing;

pub const save_frame: u32 = 0xa9bf_7bfd; // stp x29, x30, [sp, #-16]!
pub const set_frame: u32 = 0x9100_03fd; // mov x29, sp
pub const restore_frame: u32 = 0xa8c1_7bfd; // ldp x29, x30, [sp], #16
pub const ret: u32 = 0xd65f_03c0; // ret x30

pub const Width = enum(u1) {
    w32,
    x64,

    fn sf(width: Width) u32 {
        return @as(u32, @backingInt(width)) << 31;
    }
};

pub const Reg = enum(u5) {
    x0,
    x1,
    x2,
    x3,
    x4,
    x5,
    x6,
    x7,
    x8,
    x9,
    x10,
    x11,
    x12,
    x13,
    x14,
    x15,
    x16,
    x17,
    x18,
    x19,
    x20,
    x21,
    x22,
    x23,
    x24,
    x25,
    x26,
    x27,
    x28,
    x29,
    x30,
    zr,

    fn bits(reg: Reg) u32 {
        return @backingInt(reg);
    }
};

pub const Move = enum(u2) { movz = 2, movk = 3 };

/// Lane 0 holds bits 0..15. W registers have only lanes 0 and 1.
pub fn movWide(op: Move, width: Width, dst: Reg, imm: u16, lane: u2) !u32 {
    if (width == .w32 and lane >= 2) return error.InvalidLane;
    return width.sf() | 0x1280_0000 | (@as(u32, @backingInt(op)) << 29) |
        (@as(u32, lane) << 21) | (@as(u32, imm) << 5) | dst.bits();
}

pub const Arithmetic = enum(u2) {
    add,
    adds,
    sub,
    subs,

    fn bits(op: Arithmetic) u32 {
        return @as(u32, @backingInt(op)) << 29;
    }
};

/// Register 31 denotes SP for the source and non-flag-setting destination.
/// Reject ZR in those positions. Use SUBS to ZR for CMP.
pub fn addSubImm(op: Arithmetic, width: Width, dst: Reg, lhs: Reg, imm: u12) !u32 {
    if (lhs == .zr or (dst == .zr and (op == .add or op == .sub))) return error.InvalidRegister;
    return width.sf() | op.bits() | 0x1100_0000 | (@as(u32, imm) << 10) | (lhs.bits() << 5) | dst.bits();
}

pub fn addSubReg(op: Arithmetic, width: Width, dst: Reg, lhs: Reg, rhs: Reg) u32 {
    return width.sf() | op.bits() | 0x0b00_0000 | (rhs.bits() << 16) | (lhs.bits() << 5) | dst.bits();
}

pub const Cond = enum(u4) { eq, ne, cs, cc, mi, pl, vs, vc, hi, ls, ge, lt, gt, le };

fn displacement(comptime Signed: type, delta: i64) !u32 {
    if (delta & 3 != 0) return error.UnalignedOffset;
    const words = std.math.cast(Signed, delta >> 2) orelse return error.OffsetOutOfRange;
    return @as(@Int(.unsigned, @bitSizeOf(Signed)), @bitCast(words));
}

pub fn b(delta: i64) !u32 {
    return 0x1400_0000 | try displacement(i26, delta);
}

pub fn bl(delta: i64) !u32 {
    return 0x9400_0000 | try displacement(i26, delta);
}

pub fn bCond(cond: Cond, delta: i64) !u32 {
    return 0x5400_0000 | (try displacement(i19, delta) << 5) | @backingInt(cond);
}

pub fn udf(imm: u16) u32 {
    return imm;
}

pub fn brk(imm: u16) u32 {
    return 0xd420_0000 | (@as(u32, imm) << 5);
}

pub fn svc(imm: u16) u32 {
    return 0xd400_0001 | (@as(u32, imm) << 5);
}

test "little-endian .text from zig cc -target aarch64-freestanding-none" {
    const words = [_]u32{
        save_frame,
        set_frame,
        restore_frame,
        ret,
        try movWide(.movz, .w32, .x3, 0x4321, 0),
        try movWide(.movk, .w32, .x3, 0xabcd, 1),
        try movWide(.movz, .x64, .x17, 0x1234, 1),
        try movWide(.movk, .x64, .x17, 0x2345, 2),
        try movWide(.movk, .x64, .x17, 0xfedc, 3),
        try addSubImm(.add, .w32, .x3, .x7, 255),
        try addSubImm(.adds, .x64, .x11, .x5, 4095),
        try addSubImm(.sub, .x64, .x23, .x4, 257),
        try addSubImm(.subs, .w32, .zr, .x7, 255),
        addSubReg(.add, .x64, .x3, .x7, .x9),
        addSubReg(.adds, .w32, .x13, .x5, .x17),
        addSubReg(.sub, .w32, .x4, .x3, .x2),
        addSubReg(.subs, .x64, .x12, .x10, .x8),
        addSubReg(.subs, .w32, .zr, .x7, .x19),
        try b(12),
        try bl(-20),
        try bCond(.cc, 8),
        try bCond(.cs, -4),
        try bCond(.ls, 12),
        try bCond(.vc, 8),
        try b(-134217728),
        try bl(134217724),
        try bCond(.eq, -1048576),
        try bCond(.ne, 1048572),
        udf(0x1234),
        brk(0x5678),
        svc(0),
    };
    const text = "\xfd\x7b\xbf\xa9\xfd\x03\x00\x91\xfd\x7b\xc1\xa8\xc0\x03\x5f\xd6" ++
        "\x23\x64\x88\x52\xa3\x79\xb5\x72\x91\x46\xa2\xd2\xb1\x68\xc4\xf2" ++
        "\x91\xdb\xff\xf2\xe3\xfc\x03\x11\xab\xfc\x3f\xb1\x97\x04\x04\xd1" ++
        "\xff\xfc\x03\x71\xe3\x00\x09\x8b\xad\x00\x11\x2b\x64\x00\x02\x4b" ++
        "\x4c\x01\x08\xeb\xff\x00\x13\x6b\x03\x00\x00\x14\xfb\xff\xff\x97" ++
        "\x43\x00\x00\x54\xe2\xff\xff\x54\x69\x00\x00\x54\x47\x00\x00\x54" ++
        "\x00\x00\x00\x16\xff\xff\xff\x95\x00\x00\x80\x54\xe1\xff\x7f\x54" ++
        "\x34\x12\x00\x00\x00\xcf\x2a\xd4\x01\x00\x00\xd4";
    var bytes: [words.len * 4]u8 = undefined;
    for (words, 0..) |word, i| std.mem.writeInt(u32, bytes[i * 4 ..][0..4], word, .little);
    try testing.expectEqualSlices(u8, text, &bytes);
}

test "reject unavailable halfwords and ZR operands that would name SP" {
    try testing.expectError(error.InvalidLane, movWide(.movz, .w32, .x0, 1, 2));
    try testing.expectError(error.InvalidLane, movWide(.movk, .w32, .x0, 1, 3));
    try testing.expectError(error.InvalidRegister, addSubImm(.adds, .w32, .x0, .zr, 1));
    try testing.expectError(error.InvalidRegister, addSubImm(.sub, .x64, .zr, .x1, 0));
}

test "branches reject unaligned bytes and the first unreachable word on each side" {
    try testing.expectError(error.UnalignedOffset, b(-2));
    try testing.expectError(error.UnalignedOffset, bl(1));
    try testing.expectError(error.UnalignedOffset, bCond(.hi, 3));
    try testing.expectError(error.OffsetOutOfRange, b(134217728));
    try testing.expectError(error.OffsetOutOfRange, bl(-134217732));
    try testing.expectError(error.OffsetOutOfRange, bCond(.eq, -1048580));
    try testing.expectError(error.OffsetOutOfRange, bCond(.ne, 1048576));
}
