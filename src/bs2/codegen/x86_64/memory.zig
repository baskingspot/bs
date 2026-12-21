//! Signed byte displacements. RIP is relative to the end of the instruction.

const std = @import("std");
const testing = std.testing;

pub const Instruction = union(enum) {
    lea_rax_rbp: i32,
    lea_reg_rbp: struct { reg: u4, displacement: i32 },
    store_reg_rbp: struct { reg: u4, displacement: i32, wide: bool },
    extend_arg: struct { dst: u4, src: union(enum) { reg: u4, rbp: i32 }, word: bool, signed: bool },
    movzx_eax_byte_rbp: i32,
    movzx_eax_word_rbp: i32,
    store_al_rbp: i32,
    store_ax_rbp: i32,
    lea_rax_rip: i32,
    load_rax_fs_zero,
    lea_rax_rax_disp32: i32,
    movzx_eax_byte_rax: i32,
    movzx_eax_word_rax: i32,
    load_eax_rax: i32,
    load_rax_rax: i32,
    movups_xmm0_rcx: i32,
    movups_rax_xmm0: i32,
    add_rax_m64_rcx: i32,
    store_al_rcx: i32,
    store_ax_rcx: i32,
    store_eax_rcx: i32,
    store_rax_rcx: i32,
};

/// Writes one instruction, leaving a short buffer unchanged. RIP-relative
/// and TLS relocations need the final four bytes even at displacement zero.
pub fn encode(out: []u8, inst: Instruction) error{NoSpace}!usize {
    return switch (inst) {
        .lea_rax_rbp => |d| based(out, "\x48\x8d", 5, d),
        .lea_reg_rbp => |a| frame(out, "\x8d", a.reg, a.displacement, true),
        .store_reg_rbp => |a| frame(out, "\x89", a.reg, a.displacement, a.wide),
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
        .movzx_eax_byte_rbp => |d| based(out, "\x0f\xb6", 5, d),
        .movzx_eax_word_rbp => |d| based(out, "\x0f\xb7", 5, d),
        .store_al_rbp => |d| based(out, "\x88", 5, d),
        .store_ax_rbp => |d| based(out, "\x66\x89", 5, d),
        .lea_rax_rip => |d| put(out, "\x48\x8d\x05" ++ std.mem.toBytes(std.mem.nativeToLittle(i32, d))),
        .load_rax_fs_zero => put(out, "\x64\x48\x8b\x04\x25\x00\x00\x00\x00"),
        .lea_rax_rax_disp32 => |d| put(out, "\x48\x8d\x80" ++ std.mem.toBytes(std.mem.nativeToLittle(i32, d))),
        .movzx_eax_byte_rax => |d| based(out, "\x0f\xb6", 0, d),
        .movzx_eax_word_rax => |d| based(out, "\x0f\xb7", 0, d),
        .load_eax_rax => |d| based(out, "\x8b", 0, d),
        .load_rax_rax => |d| based(out, "\x48\x8b", 0, d),
        .movups_xmm0_rcx => |d| based(out, "\x0f\x10", 1, d),
        .movups_rax_xmm0 => |d| based(out, "\x0f\x11", 0, d),
        .add_rax_m64_rcx => |d| based(out, "\x48\x03", 1, d),
        .store_al_rcx => |d| based(out, "\x88", 1, d),
        .store_ax_rcx => |d| based(out, "\x66\x89", 1, d),
        .store_eax_rcx => |d| based(out, "\x89", 1, d),
        .store_rax_rcx => |d| based(out, "\x48\x89", 1, d),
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

fn based(out: []u8, comptime opcode: []const u8, comptime base: u8, d: i32) !usize {
    // ModR/M with no displacement and base 5 selects RIP instead of RBP.
    if (base != 5 and d == 0) return put(out, opcode ++ [_]u8{base});
    if (std.math.cast(i8, d)) |byte| return put(out, opcode ++ [_]u8{ 0x40 | base, @bitCast(byte) });
    return put(out, opcode ++ [_]u8{0x80 | base} ++ std.mem.toBytes(std.mem.nativeToLittle(i32, d)));
}

fn put(out: []u8, bytes: []const u8) !usize {
    if (out.len < bytes.len) return error.NoSpace;
    @memcpy(out[0..bytes.len], bytes);
    return bytes.len;
}

test "GNU as --64 memory encodings and exact buffer bounds" {
    const cases = [_]struct { Instruction, []const u8 }{
        .{ .{ .lea_rax_rbp = 0 }, "\x48\x8d\x45\x00" },
        .{ .{ .lea_rax_rbp = -128 }, "\x48\x8d\x45\x80" },
        .{ .{ .lea_rax_rbp = -129 }, "\x48\x8d\x85\x7f\xff\xff\xff" },
        .{ .{ .lea_reg_rbp = .{ .reg = 9, .displacement = -129 } }, "\x4c\x8d\x8d\x7f\xff\xff\xff" },
        .{ .{ .store_reg_rbp = .{ .reg = 8, .displacement = -128, .wide = true } }, "\x4c\x89\x45\x80" },
        .{ .{ .store_reg_rbp = .{ .reg = 7, .displacement = -4, .wide = false } }, "\x89\x7d\xfc" },
        .{ .{ .extend_arg = .{ .dst = 7, .src = .{ .reg = 10 }, .word = false, .signed = false } }, "\x41\x0f\xb6\xfa" },
        .{ .{ .extend_arg = .{ .dst = 8, .src = .{ .reg = 6 }, .word = false, .signed = true } }, "\x4c\x0f\xbe\xc6" },
        .{ .{ .extend_arg = .{ .dst = 9, .src = .{ .rbp = -129 }, .word = true, .signed = true } }, "\x4c\x0f\xbf\x8d\x7f\xff\xff\xff" },
        .{ .{ .extend_arg = .{ .dst = 2, .src = .{ .rbp = 16 }, .word = false, .signed = false } }, "\x0f\xb6\x55\x10" },
        .{ .{ .movzx_eax_byte_rbp = -1 }, "\x0f\xb6\x45\xff" },
        .{ .{ .movzx_eax_word_rbp = -2 }, "\x0f\xb7\x45\xfe" },
        .{ .{ .store_al_rbp = -1 }, "\x88\x45\xff" },
        .{ .{ .store_ax_rbp = -2 }, "\x66\x89\x45\xfe" },
        .{ .{ .lea_rax_rip = 0 }, "\x48\x8d\x05\x00\x00\x00\x00" },
        .{ .{ .lea_rax_rip = -7 }, "\x48\x8d\x05\xf9\xff\xff\xff" },
        .{ .{ .lea_rax_rip = 0x12345678 }, "\x48\x8d\x05\x78\x56\x34\x12" },
        .{ .load_rax_fs_zero, "\x64\x48\x8b\x04\x25\x00\x00\x00\x00" },
        .{ .{ .lea_rax_rax_disp32 = 0 }, "\x48\x8d\x80\x00\x00\x00\x00" },
        .{ .{ .lea_rax_rax_disp32 = -2147483648 }, "\x48\x8d\x80\x00\x00\x00\x80" },
        .{ .{ .movzx_eax_byte_rax = 0 }, "\x0f\xb6\x00" },
        .{ .{ .movzx_eax_word_rax = 127 }, "\x0f\xb7\x40\x7f" },
        .{ .{ .load_eax_rax = 128 }, "\x8b\x80\x80\x00\x00\x00" },
        .{ .{ .load_rax_rax = -2147483648 }, "\x48\x8b\x80\x00\x00\x00\x80" },
        .{ .{ .movups_xmm0_rcx = 0 }, "\x0f\x10\x01" },
        .{ .{ .movups_rax_xmm0 = 127 }, "\x0f\x11\x40\x7f" },
        .{ .{ .add_rax_m64_rcx = 16 }, "\x48\x03\x41\x10" },
        .{ .{ .store_al_rcx = 0 }, "\x88\x01" },
        .{ .{ .store_ax_rcx = -128 }, "\x66\x89\x41\x80" },
        .{ .{ .store_eax_rcx = -129 }, "\x89\x81\x7f\xff\xff\xff" },
        .{ .{ .store_rax_rcx = 2147483647 }, "\x48\x89\x81\xff\xff\xff\x7f" },
    };
    for (cases) |case| {
        const inst, const expected = case;
        var buf: [9]u8 = @splat(0xcc);
        const before = buf;
        for (0..expected.len) |size| {
            try testing.expectError(error.NoSpace, encode(buf[0..size], inst));
            try testing.expectEqualSlices(u8, &before, &buf);
        }
        const len = try encode(buf[0..expected.len], inst);
        try testing.expectEqualSlices(u8, expected, buf[0..len]);
    }
}
