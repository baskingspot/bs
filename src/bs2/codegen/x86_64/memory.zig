//! Signed byte displacements. RIP is relative to the end of the instruction.

const std = @import("std");
const testing = std.testing;

pub const Address = struct { base: u4, displacement: i32 };
pub const Source = union(enum) { reg: u4, rbp: i32 };
pub const AccumulatorOp = enum(u8) { add = 0x03, cmp = 0x3b };
pub const ScalarOp = enum(u8) { add = 0x58, sub = 0x5c, mul = 0x59, div = 0x5e, min = 0x5d, max = 0x5f };
pub const Chunk = struct { offset: i32, size: enum(u8) { four = 4, eight = 8, sixteen = 16 } };

pub const Instruction = union(enum) {
    lea_rax_rbp: i32,
    lea_reg_rbp: struct { reg: u4, displacement: i32 },
    store_reg_rbp: struct { reg: u4, displacement: i32, wide: bool },
    extend_arg: struct { dst: u4, src: Source, word: bool, signed: bool },
    alu_rax: struct { op: AccumulatorOp, src: Source },
    lea_rax_rip: i32,
    load_rax_fs_zero,
    lea_rax_rax_disp32: i32,
    movzx_eax_byte: Address,
    movzx_eax_word: Address,
    load_eax: Address,
    load_rax: Address,
    load_scalar_xmm: struct { src: Address, reg: u3, wide: bool },
    scalar_xmm0: struct { op: ScalarOp, src: Address, wide: bool },
    store_scalar_xmm: struct { dst: Address, reg: u3, wide: bool },
    load_xmm0_rcx: Chunk,
    load_xmm1_rax: Chunk,
    store_rax_xmm0: Chunk,
    store_rcx_xmm1: Chunk,
    add_rax_m64_rcx: i32,
    store_al: Address,
    store_ax: Address,
    store_eax: Address,
    store_rax: Address,
};

/// Writes one instruction, leaving a short buffer unchanged. RIP-relative
/// and TLS relocations need the final four bytes even at displacement zero.
pub fn encode(out: []u8, inst: Instruction) error{NoSpace}!usize {
    return switch (inst) {
        .lea_rax_rbp => |d| based(out, "\x48\x8d", 5, d),
        .lea_reg_rbp => |a| frame(out, "\x8d", a.reg, a.displacement, true),
        .store_reg_rbp => |a| frame(out, "\x89", a.reg, a.displacement, a.wide),
        .alu_rax => |a| switch (a.src) {
            .reg => |r| put(out, &.{ 0x48 | @as(u8, r >> 3), @backingInt(a.op), 0xc0 | @as(u8, r & 7) }),
            .rbp => |d| switch (a.op) {
                inline else => |op| based(out, &.{ 0x48, @backingInt(op) }, 5, d),
            },
        },
        .extend_arg => |a| {
            // REX selects low byte registers (SIL, DIL), never AH..BH.
            const op: u8 = (if (a.signed) @as(u8, 0xbe) else 0xb6) + @as(u8, @intFromBool(a.word));
            switch (a.src) {
                .reg => |r| {
                    const rex = prefix(a.dst, a.signed) | (r >> 3);
                    const modrm = 0xc0 | (@as(u8, a.dst & 7) << 3) | (r & 7);
                    return put(out, &.{ rex, 0x0f, op, modrm });
                },
                .rbp => |d| {
                    const n = try frame(out, "\x0f\xb6", a.dst, d, a.signed);
                    out[if (a.signed or a.dst >= 8) @as(usize, 2) else 1] = op;
                    return n;
                },
            }
        },
        .lea_rax_rip => |d| put(out, "\x48\x8d\x05" ++ std.mem.toBytes(std.mem.nativeToLittle(i32, d))),
        .load_rax_fs_zero => put(out, "\x64\x48\x8b\x04\x25\x00\x00\x00\x00"),
        .lea_rax_rax_disp32 => |d| put(out, "\x48\x8d\x80" ++ std.mem.toBytes(std.mem.nativeToLittle(i32, d))),
        .movzx_eax_byte => |a| based(out, "\x0f\xb6", a.base, a.displacement),
        .movzx_eax_word => |a| based(out, "\x0f\xb7", a.base, a.displacement),
        .load_eax => |a| based(out, "\x8b", a.base, a.displacement),
        .load_rax => |a| based(out, "\x48\x8b", a.base, a.displacement),
        .load_scalar_xmm => |a| {
            const n = try based(out, "\xf3\x0f\x10", a.src.base, a.src.displacement);
            if (a.wide) out[0] = 0xf2;
            out[3 + @as(usize, @intFromBool(a.src.base >= 8))] |= @as(u8, a.reg) << 3;
            return n;
        },
        .scalar_xmm0 => |a| {
            const n = try based(out, "\xf3\x0f\x58", a.src.base, a.src.displacement);
            if (a.wide) out[0] = 0xf2;
            out[2 + @as(usize, @intFromBool(a.src.base >= 8))] = @backingInt(a.op);
            return n;
        },
        .store_scalar_xmm => |a| {
            const n = try based(out, "\xf3\x0f\x11", a.dst.base, a.dst.displacement);
            if (a.wide) out[0] = 0xf2;
            out[3 + @as(usize, @intFromBool(a.dst.base >= 8))] |= @as(u8, a.reg) << 3;
            return n;
        },
        inline .load_xmm0_rcx, .load_xmm1_rax, .store_rax_xmm0, .store_rcx_xmm1 => |c, tag| {
            // MOVSS, MOVSD and MOVUPS share the opcode and differ by prefix.
            const op = if (tag == .load_xmm0_rcx or tag == .load_xmm1_rax) "\x0f\x10" else "\x0f\x11";
            const base = if (tag == .load_xmm0_rcx or tag == .store_rcx_xmm1) 1 else 0;
            const n = switch (c.size) {
                .four => try based(out, "\xf3" ++ op, base, c.offset),
                .eight => try based(out, "\xf2" ++ op, base, c.offset),
                .sixteen => try based(out, op, base, c.offset),
            };
            if (tag == .load_xmm1_rax or tag == .store_rcx_xmm1) out[if (c.size == .sixteen) @as(usize, 2) else 3] |= 8;
            return n;
        },
        .add_rax_m64_rcx => |d| based(out, "\x48\x03", 1, d),
        .store_al => |a| based(out, "\x88", a.base, a.displacement),
        .store_ax => |a| based(out, "\x66\x89", a.base, a.displacement),
        .store_eax => |a| based(out, "\x89", a.base, a.displacement),
        .store_rax => |a| based(out, "\x48\x89", a.base, a.displacement),
    };
}

fn prefix(reg: u4, wide: bool) u8 {
    return 0x40 | (@as(u8, @intFromBool(wide)) << 3) | (@as(u8, reg >> 3) << 2);
}

fn frame(out: []u8, comptime opcode: []const u8, reg: u4, d: i32, wide: bool) !usize {
    const rex = prefix(reg, wide);
    const start = @intFromBool(rex != 0x40);
    if (out.len == 0) return error.NoSpace;
    const n = try based(out[start..], opcode, 5, d);
    if (start != 0) out[0] = rex;
    out[opcode.len + @as(usize, start)] |= @as(u8, reg & 7) << 3;
    return n + start;
}

fn based(out: []u8, comptime opcode: []const u8, reg: u4, d: i32) !usize {
    // REX.B follows the operand-size prefix and shares REX.W for qwords.
    const op = if (reg < 8) opcode else switch (opcode[0]) {
        0x66, 0xf3 => opcode[0..1] ++ "\x41" ++ opcode[1..],
        0x48 => "\x49" ++ opcode[1..],
        else => "\x41" ++ opcode,
    };
    const base: u8 = reg & 7;
    // RBP/R13 need a displacement even at zero. RSP/R12 need a SIB.
    const mode: u8 = if (d == 0 and base != 5) 0 else if (std.math.cast(i8, d) != null) 0x40 else 0x80;
    const n = op.len + 1 + @as(usize, @intFromBool(base == 4));
    const len = n + @as(usize, if (mode == 0) 0 else if (mode == 0x40) 1 else 4);
    if (out.len < len) return error.NoSpace;
    @memcpy(out[0..op.len], op);
    out[op.len] = mode | base;
    if (base == 4) out[op.len + 1] = 0x24;
    if (mode == 0x40) out[n] = @bitCast(@as(i8, @intCast(d)));
    if (mode == 0x80) std.mem.writeInt(i32, out[n..][0..4], d, .little);
    return len;
}

fn put(out: []u8, bytes: []const u8) !usize {
    if (out.len < bytes.len) return error.NoSpace;
    @memcpy(out[0..bytes.len], bytes);
    return bytes.len;
}

test "GNU as --64 memory encodings and exact buffer bounds" {
    const cases = [_]struct { Instruction, []const u8 }{
        .{ .{ .load_scalar_xmm = .{ .src = .{ .base = 5, .displacement = -4 }, .reg = 1, .wide = false } }, "\xf3\x0f\x10\x4d\xfc" },
        .{ .{ .load_scalar_xmm = .{ .src = .{ .base = 12, .displacement = 128 }, .reg = 2, .wide = true } }, "\xf2\x41\x0f\x10\x94\x24\x80\x00\x00\x00" },
        .{ .{ .scalar_xmm0 = .{ .op = .mul, .src = .{ .base = 5, .displacement = -4 }, .wide = false } }, "\xf3\x0f\x59\x45\xfc" },
        .{ .{ .scalar_xmm0 = .{ .op = .div, .src = .{ .base = 12, .displacement = 128 }, .wide = true } }, "\xf2\x41\x0f\x5e\x84\x24\x80\x00\x00\x00" },
        .{ .{ .store_scalar_xmm = .{ .dst = .{ .base = 9, .displacement = 0 }, .reg = 1, .wide = false } }, "\xf3\x41\x0f\x11\x09" },
        .{ .{ .store_scalar_xmm = .{ .dst = .{ .base = 12, .displacement = 128 }, .reg = 2, .wide = true } }, "\xf2\x41\x0f\x11\x94\x24\x80\x00\x00\x00" },
        .{ .{ .lea_rax_rbp = 0 }, "\x48\x8d\x45\x00" },
        .{ .{ .lea_rax_rbp = -128 }, "\x48\x8d\x45\x80" },
        .{ .{ .lea_rax_rbp = -129 }, "\x48\x8d\x85\x7f\xff\xff\xff" },
        .{ .{ .lea_reg_rbp = .{ .reg = 9, .displacement = -129 } }, "\x4c\x8d\x8d\x7f\xff\xff\xff" },
        .{ .{ .store_reg_rbp = .{ .reg = 8, .displacement = -128, .wide = true } }, "\x4c\x89\x45\x80" },
        .{ .{ .store_reg_rbp = .{ .reg = 7, .displacement = -4, .wide = false } }, "\x89\x7d\xfc" },
        .{ .{ .alu_rax = .{ .op = .add, .src = .{ .reg = 10 } } }, "\x49\x03\xc2" },
        .{ .{ .alu_rax = .{ .op = .cmp, .src = .{ .rbp = -129 } } }, "\x48\x3b\x85\x7f\xff\xff\xff" },
        .{ .{ .extend_arg = .{ .dst = 7, .src = .{ .reg = 10 }, .word = false, .signed = false } }, "\x41\x0f\xb6\xfa" },
        .{ .{ .extend_arg = .{ .dst = 8, .src = .{ .reg = 6 }, .word = false, .signed = true } }, "\x4c\x0f\xbe\xc6" },
        .{ .{ .extend_arg = .{ .dst = 9, .src = .{ .rbp = -129 }, .word = true, .signed = true } }, "\x4c\x0f\xbf\x8d\x7f\xff\xff\xff" },
        .{ .{ .extend_arg = .{ .dst = 2, .src = .{ .rbp = 16 }, .word = false, .signed = false } }, "\x0f\xb6\x55\x10" },
        .{ .{ .movzx_eax_byte = .{ .base = 5, .displacement = -1 } }, "\x0f\xb6\x45\xff" },
        .{ .{ .movzx_eax_word = .{ .base = 5, .displacement = -2 } }, "\x0f\xb7\x45\xfe" },
        .{ .{ .store_al = .{ .base = 5, .displacement = -1 } }, "\x88\x45\xff" },
        .{ .{ .store_ax = .{ .base = 5, .displacement = -2 } }, "\x66\x89\x45\xfe" },
        .{ .{ .lea_rax_rip = 0 }, "\x48\x8d\x05\x00\x00\x00\x00" },
        .{ .{ .lea_rax_rip = -7 }, "\x48\x8d\x05\xf9\xff\xff\xff" },
        .{ .{ .lea_rax_rip = 0x12345678 }, "\x48\x8d\x05\x78\x56\x34\x12" },
        .{ .load_rax_fs_zero, "\x64\x48\x8b\x04\x25\x00\x00\x00\x00" },
        .{ .{ .lea_rax_rax_disp32 = 0 }, "\x48\x8d\x80\x00\x00\x00\x00" },
        .{ .{ .lea_rax_rax_disp32 = -2147483648 }, "\x48\x8d\x80\x00\x00\x00\x80" },
        .{ .{ .movzx_eax_byte = .{ .base = 9, .displacement = 0 } }, "\x41\x0f\xb6\x01" },
        .{ .{ .movzx_eax_word = .{ .base = 12, .displacement = -128 } }, "\x41\x0f\xb7\x44\x24\x80" },
        .{ .{ .load_eax = .{ .base = 13, .displacement = 0 } }, "\x41\x8b\x45\x00" },
        .{ .{ .store_al = .{ .base = 10, .displacement = 0 } }, "\x41\x88\x02" },
        .{ .{ .store_ax = .{ .base = 11, .displacement = 128 } }, "\x66\x41\x89\x83\x80\x00\x00\x00" },
        .{ .{ .store_eax = .{ .base = 6, .displacement = -1 } }, "\x89\x46\xff" },
        .{ .{ .movzx_eax_word = .{ .base = 0, .displacement = 127 } }, "\x0f\xb7\x40\x7f" },
        .{ .{ .load_eax = .{ .base = 0, .displacement = 128 } }, "\x8b\x80\x80\x00\x00\x00" },
        .{ .{ .load_rax = .{ .base = 12, .displacement = -2147483648 } }, "\x49\x8b\x84\x24\x00\x00\x00\x80" },
        .{ .{ .load_xmm0_rcx = .{ .offset = 0, .size = .sixteen } }, "\x0f\x10\x01" },
        .{ .{ .store_rax_xmm0 = .{ .offset = 127, .size = .sixteen } }, "\x0f\x11\x40\x7f" },
        .{ .{ .load_xmm1_rax = .{ .offset = 16, .size = .eight } }, "\xf2\x0f\x10\x48\x10" },
        .{ .{ .store_rcx_xmm1 = .{ .offset = 8, .size = .four } }, "\xf3\x0f\x11\x49\x08" },
        .{ .{ .add_rax_m64_rcx = 16 }, "\x48\x03\x41\x10" },
        .{ .{ .store_al = .{ .base = 13, .displacement = 0 } }, "\x41\x88\x45\x00" },
        .{ .{ .store_ax = .{ .base = 10, .displacement = -128 } }, "\x66\x41\x89\x42\x80" },
        .{ .{ .store_eax = .{ .base = 1, .displacement = -129 } }, "\x89\x81\x7f\xff\xff\xff" },
        .{ .{ .store_rax = .{ .base = 1, .displacement = 2147483647 } }, "\x48\x89\x81\xff\xff\xff\x7f" },
    };
    for (cases) |case| {
        const inst, const expected = case;
        var buf: [15]u8 = @splat(0xcc);
        const before = buf;
        for (0..expected.len) |size| {
            try testing.expectError(error.NoSpace, encode(buf[0..size], inst));
            try testing.expectEqualSlices(u8, &before, &buf);
        }
        const len = try encode(buf[0..expected.len], inst);
        try testing.expectEqualSlices(u8, expected, buf[0..len]);
    }
}
