//! One concrete x86_64 instruction at a time. Relative operands are signed
//! byte displacements from the end of the instruction, not target addresses.

const std = @import("std");
const testing = std.testing;

pub const Condition = enum { eq, ne, below, above, below_equal, above_equal };

/// Argument indices 0 through 5 select EDI, ESI, EDX, ECX, R8D and R9D in SysV order.
pub const Instruction = union(enum) {
    push_rbp,
    mov_rbp_rsp,
    sub_rsp: u32,
    add_rsp: u32,
    pop_rbp,
    ret,
    call_rel32: i32,
    jnc_rel8: i8,
    jnz_rel8: i8,
    jbe_rel8: i8,
    jcc_rel32: struct { condition: Condition, displacement: i32 },
    jmp_rel32: i32,
    ud2,
    mov_al: u8,
    mov_ax: u16,
    mov_eax: u32,
    mov_arg: struct { index: u8, value: u32 },
    mov_eax_arg: u8,
    mov_eax_ecx,
    mov_eax_edx,
    store_eax_rbp: i32,
    load_ecx_rbp: i32,
    load_eax_rbp: i32,
    load_arg_rbp: struct { index: u8, displacement: i32 },
    movzx_eax_dil,
    movzx_eax_di,
    movzx_ax_al,
    movzx_eax_al,
    movzx_eax_ax,
    movzx_ecx_cl,
    movzx_ecx_cx,
    add_al: u8,
    add_ax: u16,
    add_eax: u32,
    sub_al: u8,
    sub_ax: u16,
    sub_eax: u32,
    rol_ax_8,
    bswap_eax,
    mov_ecx_eax,
    shr_ecx: u8,
    shl_eax: u8,
    and_ecx: u32,
    and_eax: u32,
    or_eax: u32,
    xor_eax: u32,
    cmp_eax: u32,
    add_al_cl,
    add_ax_cx,
    add_eax_ecx,
    sub_cl_al,
    sub_cx_ax,
    sub_ecx_eax,
    and_eax_ecx,
    or_eax_ecx,
    xor_eax_ecx,
    xor_edx_edx,
    mul_cl,
    mul_cx,
    mul_ecx,
    div_ecx,
    test_ecx_ecx,
    cmp_al_cl,
    cmp_ax_cx,
    cmp_eax_ecx,
};

/// Writes exactly one instruction to the caller's buffer and returns its
/// length. A short buffer stays unchanged. A rel32 occupies the last four bytes.
/// RSP adjustments must fit a signed imm32 because the CPU sign-extends it.
pub fn encode(out: []u8, inst: Instruction) error{ NoSpace, ImmediateOutOfRange }!usize {
    return switch (inst) {
        .push_rbp => put(out, "\x55"),
        .mov_rbp_rsp => put(out, "\x48\x89\xe5"),
        .sub_rsp => |n| signedOperand(out, "\x48\x83\xec", "\x48\x81\xec", n),
        .add_rsp => |n| signedOperand(out, "\x48\x83\xc4", "\x48\x81\xc4", n),
        .pop_rbp => put(out, "\x5d"),
        .ret => put(out, "\xc3"),
        .call_rel32 => |d| immediate(out, "\xe8", d),
        .jnc_rel8 => |d| immediate(out, "\x73", d),
        .jnz_rel8 => |d| immediate(out, "\x75", d),
        .jbe_rel8 => |d| immediate(out, "\x76", d),
        .jcc_rel32 => |j| switch (j.condition) {
            .eq => immediate(out, "\x0f\x84", j.displacement),
            .ne => immediate(out, "\x0f\x85", j.displacement),
            .below => immediate(out, "\x0f\x82", j.displacement),
            .above => immediate(out, "\x0f\x87", j.displacement),
            .below_equal => immediate(out, "\x0f\x86", j.displacement),
            .above_equal => immediate(out, "\x0f\x83", j.displacement),
        },
        .jmp_rel32 => |d| immediate(out, "\xe9", d),
        .ud2 => put(out, "\x0f\x0b"),
        .mov_al => |n| immediate(out, "\xb0", n),
        .mov_ax => |n| immediate(out, "\x66\xb8", n),
        .mov_eax => |n| immediate(out, "\xb8", n),
        .mov_arg => |a| switch (a.index) {
            0 => immediate(out, "\xbf", a.value),
            1 => immediate(out, "\xbe", a.value),
            2 => immediate(out, "\xba", a.value),
            3 => immediate(out, "\xb9", a.value),
            4 => immediate(out, "\x41\xb8", a.value),
            5 => immediate(out, "\x41\xb9", a.value),
            else => unreachable,
        },
        .mov_eax_arg => |i| put(out, switch (i) {
            0 => "\x89\xf8",
            1 => "\x89\xf0",
            2 => "\x89\xd0",
            3 => "\x89\xc8",
            4 => "\x44\x89\xc0",
            5 => "\x44\x89\xc8",
            else => unreachable,
        }),
        .mov_eax_ecx => put(out, "\x89\xc8"),
        .mov_eax_edx => put(out, "\x89\xd0"),
        .store_eax_rbp => |d| signedOperand(out, "\x89\x45", "\x89\x85", d),
        .load_ecx_rbp => |d| signedOperand(out, "\x8b\x4d", "\x8b\x8d", d),
        .load_eax_rbp => |d| signedOperand(out, "\x8b\x45", "\x8b\x85", d),
        .load_arg_rbp => |a| switch (a.index) {
            0 => signedOperand(out, "\x8b\x7d", "\x8b\xbd", a.displacement),
            1 => signedOperand(out, "\x8b\x75", "\x8b\xb5", a.displacement),
            2 => signedOperand(out, "\x8b\x55", "\x8b\x95", a.displacement),
            3 => signedOperand(out, "\x8b\x4d", "\x8b\x8d", a.displacement),
            4 => signedOperand(out, "\x44\x8b\x45", "\x44\x8b\x85", a.displacement),
            5 => signedOperand(out, "\x44\x8b\x4d", "\x44\x8b\x8d", a.displacement),
            else => unreachable,
        },
        .movzx_eax_dil => put(out, "\x40\x0f\xb6\xc7"),
        .movzx_eax_di => put(out, "\x0f\xb7\xc7"),
        .movzx_ax_al => put(out, "\x66\x0f\xb6\xc0"),
        .movzx_eax_al => put(out, "\x0f\xb6\xc0"),
        .movzx_eax_ax => put(out, "\x0f\xb7\xc0"),
        .movzx_ecx_cl => put(out, "\x0f\xb6\xc9"),
        .movzx_ecx_cx => put(out, "\x0f\xb7\xc9"),
        // Accumulator forms always take the full operand width, even for +1.
        .add_al => |n| immediate(out, "\x04", n),
        .add_ax => |n| immediate(out, "\x66\x05", n),
        .add_eax => |n| immediate(out, "\x05", n),
        .sub_al => |n| immediate(out, "\x2c", n),
        .sub_ax => |n| immediate(out, "\x66\x2d", n),
        .sub_eax => |n| immediate(out, "\x2d", n),
        .rol_ax_8 => put(out, "\x66\xc1\xc0\x08"),
        .bswap_eax => put(out, "\x0f\xc8"),
        .mov_ecx_eax => put(out, "\x89\xc1"),
        .shr_ecx => |n| if (n == 1) put(out, "\xd1\xe9") else immediate(out, "\xc1\xe9", n),
        .shl_eax => |n| if (n == 1) put(out, "\xd1\xe0") else immediate(out, "\xc1\xe0", n),
        .and_ecx => |n| immediate(out, "\x81\xe1", n),
        .and_eax => |n| immediate(out, "\x25", n),
        .or_eax => |n| immediate(out, "\x0d", n),
        .xor_eax => |n| immediate(out, "\x35", n),
        .cmp_eax => |n| immediate(out, "\x3d", n),
        .add_al_cl => put(out, "\x00\xc8"),
        .add_ax_cx => put(out, "\x66\x01\xc8"),
        .add_eax_ecx => put(out, "\x01\xc8"),
        .sub_cl_al => put(out, "\x28\xc1"),
        .sub_cx_ax => put(out, "\x66\x29\xc1"),
        .sub_ecx_eax => put(out, "\x29\xc1"),
        .and_eax_ecx => put(out, "\x21\xc8"),
        .or_eax_ecx => put(out, "\x09\xc8"),
        .xor_eax_ecx => put(out, "\x31\xc8"),
        .xor_edx_edx => put(out, "\x31\xd2"),
        .mul_cl => put(out, "\xf6\xe1"),
        .mul_cx => put(out, "\x66\xf7\xe1"),
        .mul_ecx => put(out, "\xf7\xe1"),
        .div_ecx => put(out, "\xf7\xf1"),
        .test_ecx_ecx => put(out, "\x85\xc9"),
        .cmp_al_cl => put(out, "\x38\xc8"),
        .cmp_ax_cx => put(out, "\x66\x39\xc8"),
        .cmp_eax_ecx => put(out, "\x39\xc8"),
    };
}

fn signedOperand(out: []u8, comptime short: []const u8, comptime wide: []const u8, value: anytype) !usize {
    if (std.math.cast(i8, value)) |byte| return immediate(out, short, byte);
    return immediate(out, wide, std.math.cast(i32, value) orelse return error.ImmediateOutOfRange);
}

fn immediate(out: []u8, comptime opcode: []const u8, value: anytype) !usize {
    const bytes = std.mem.toBytes(std.mem.nativeToLittle(@TypeOf(value), value));
    return put(out, opcode ++ bytes);
}

fn put(out: []u8, bytes: []const u8) !usize {
    if (out.len < bytes.len) return error.NoSpace;
    @memcpy(out[0..bytes.len], bytes);
    return bytes.len;
}

test "GNU as --64 encodings and exact buffer bounds" {
    const cases = [_]struct { Instruction, []const u8 }{
        .{ .push_rbp, "\x55" },
        .{ .mov_rbp_rsp, "\x48\x89\xe5" },
        .{ .{ .call_rel32 = 0 }, "\xe8\x00\x00\x00\x00" },
        .{ .{ .add_al = 0xfe }, "\x04\xfe" },
        .{ .{ .jnc_rel8 = 2 }, "\x73\x02" },
        .{ .ud2, "\x0f\x0b" },
        .{ .pop_rbp, "\x5d" },
        .{ .ret, "\xc3" },
        .{ .{ .mov_al = 0xa5 }, "\xb0\xa5" },
        .{ .{ .mov_ax = 0x8123 }, "\x66\xb8\x23\x81" },
        .{ .{ .mov_eax = 0xfedcba98 }, "\xb8\x98\xba\xdc\xfe" },
        .{ .rol_ax_8, "\x66\xc1\xc0\x08" },
        .{ .bswap_eax, "\x0f\xc8" },
        .{ .mov_ecx_eax, "\x89\xc1" },
        .{ .{ .shr_ecx = 1 }, "\xd1\xe9" },
        .{ .{ .shr_ecx = 4 }, "\xc1\xe9\x04" },
        .{ .{ .shl_eax = 1 }, "\xd1\xe0" },
        .{ .{ .shl_eax = 4 }, "\xc1\xe0\x04" },
        .{ .{ .and_ecx = 0x55555555 }, "\x81\xe1\x55\x55\x55\x55" },
        .{ .{ .mov_arg = .{ .index = 0, .value = 0x89abcdef } }, "\xbf\xef\xcd\xab\x89" },
        .{ .{ .mov_arg = .{ .index = 1, .value = 0x89abcdef } }, "\xbe\xef\xcd\xab\x89" },
        .{ .{ .mov_arg = .{ .index = 2, .value = 0x89abcdef } }, "\xba\xef\xcd\xab\x89" },
        .{ .{ .mov_arg = .{ .index = 3, .value = 0x89abcdef } }, "\xb9\xef\xcd\xab\x89" },
        .{ .{ .mov_arg = .{ .index = 4, .value = 0x89abcdef } }, "\x41\xb8\xef\xcd\xab\x89" },
        .{ .{ .mov_arg = .{ .index = 5, .value = 0x89abcdef } }, "\x41\xb9\xef\xcd\xab\x89" },
        .{ .{ .mov_eax_arg = 0 }, "\x89\xf8" },
        .{ .{ .mov_eax_arg = 1 }, "\x89\xf0" },
        .{ .{ .mov_eax_arg = 2 }, "\x89\xd0" },
        .{ .{ .mov_eax_arg = 3 }, "\x89\xc8" },
        .{ .{ .mov_eax_arg = 4 }, "\x44\x89\xc0" },
        .{ .{ .mov_eax_arg = 5 }, "\x44\x89\xc8" },
        .{ .movzx_eax_dil, "\x40\x0f\xb6\xc7" },
        .{ .movzx_eax_di, "\x0f\xb7\xc7" },
        .{ .{ .add_ax = 0x8001 }, "\x66\x05\x01\x80" },
        .{ .{ .add_eax = 0x89abcdef }, "\x05\xef\xcd\xab\x89" },
        .{ .{ .sub_al = 0x81 }, "\x2c\x81" },
        .{ .{ .sub_ax = 0x4321 }, "\x66\x2d\x21\x43" },
        .{ .{ .sub_eax = 0x80000001 }, "\x2d\x01\x00\x00\x80" },
        .{ .{ .and_eax = 0x89abcdef }, "\x25\xef\xcd\xab\x89" },
        .{ .{ .or_eax = 0x12345678 }, "\x0d\x78\x56\x34\x12" },
        .{ .{ .xor_eax = 0x80000001 }, "\x35\x01\x00\x00\x80" },
        .{ .movzx_ax_al, "\x66\x0f\xb6\xc0" },
        .{ .movzx_eax_al, "\x0f\xb6\xc0" },
        .{ .movzx_eax_ax, "\x0f\xb7\xc0" },
        .{ .{ .sub_rsp = 16 }, "\x48\x83\xec\x10" },
        .{ .{ .add_rsp = 16 }, "\x48\x83\xc4\x10" },
        .{ .{ .sub_rsp = 127 }, "\x48\x83\xec\x7f" },
        .{ .{ .sub_rsp = 128 }, "\x48\x81\xec\x80\x00\x00\x00" },
        .{ .{ .add_rsp = 0 }, "\x48\x83\xc4\x00" },
        .{ .{ .add_rsp = 2147483647 }, "\x48\x81\xc4\xff\xff\xff\x7f" },
        .{ .{ .store_eax_rbp = -4 }, "\x89\x45\xfc" },
        .{ .{ .load_ecx_rbp = -4 }, "\x8b\x4d\xfc" },
        .{ .{ .store_eax_rbp = -129 }, "\x89\x85\x7f\xff\xff\xff" },
        .{ .{ .load_ecx_rbp = -2147483648 }, "\x8b\x8d\x00\x00\x00\x80" },
        .{ .{ .load_eax_rbp = -128 }, "\x8b\x45\x80" },
        .{ .{ .load_eax_rbp = 128 }, "\x8b\x85\x80\x00\x00\x00" },
        .{ .{ .load_arg_rbp = .{ .index = 0, .displacement = 0 } }, "\x8b\x7d\x00" },
        .{ .{ .load_arg_rbp = .{ .index = 0, .displacement = 127 } }, "\x8b\x7d\x7f" },
        .{ .{ .load_arg_rbp = .{ .index = 0, .displacement = 2147483647 } }, "\x8b\xbd\xff\xff\xff\x7f" },
        .{ .{ .load_arg_rbp = .{ .index = 1, .displacement = -128 } }, "\x8b\x75\x80" },
        .{ .{ .load_arg_rbp = .{ .index = 2, .displacement = -129 } }, "\x8b\x95\x7f\xff\xff\xff" },
        .{ .{ .load_arg_rbp = .{ .index = 3, .displacement = -128 } }, "\x8b\x4d\x80" },
        .{ .{ .load_arg_rbp = .{ .index = 4, .displacement = -128 } }, "\x44\x8b\x45\x80" },
        .{ .{ .load_arg_rbp = .{ .index = 5, .displacement = -129 } }, "\x44\x8b\x8d\x7f\xff\xff\xff" },
        .{ .add_al_cl, "\x00\xc8" },
        .{ .add_ax_cx, "\x66\x01\xc8" },
        .{ .add_eax_ecx, "\x01\xc8" },
        .{ .sub_cl_al, "\x28\xc1" },
        .{ .sub_cx_ax, "\x66\x29\xc1" },
        .{ .sub_ecx_eax, "\x29\xc1" },
        .{ .and_eax_ecx, "\x21\xc8" },
        .{ .or_eax_ecx, "\x09\xc8" },
        .{ .xor_eax_ecx, "\x31\xc8" },
        .{ .mul_cl, "\xf6\xe1" },
        .{ .mul_cx, "\x66\xf7\xe1" },
        .{ .mul_ecx, "\xf7\xe1" },
        .{ .mov_eax_ecx, "\x89\xc8" },
        .{ .movzx_ecx_cl, "\x0f\xb6\xc9" },
        .{ .movzx_ecx_cx, "\x0f\xb7\xc9" },
        .{ .test_ecx_ecx, "\x85\xc9" },
        .{ .{ .jnz_rel8 = 2 }, "\x75\x02" },
        .{ .xor_edx_edx, "\x31\xd2" },
        .{ .div_ecx, "\xf7\xf1" },
        .{ .mov_eax_edx, "\x89\xd0" },
        .{ .{ .cmp_eax = 0xff }, "\x3d\xff\x00\x00\x00" },
        .{ .{ .cmp_eax = 0xffff }, "\x3d\xff\xff\x00\x00" },
        .{ .{ .cmp_eax = 0x89abcdef }, "\x3d\xef\xcd\xab\x89" },
        .{ .{ .jbe_rel8 = 2 }, "\x76\x02" },
        // Short jumps .-126 / .+129 and call .-2147483643 / .+2147483652 / .-5
        .{ .{ .jbe_rel8 = -128 }, "\x76\x80" },
        .{ .{ .jbe_rel8 = 127 }, "\x76\x7f" },
        .{ .{ .jnz_rel8 = -128 }, "\x75\x80" },
        .{ .{ .jnz_rel8 = 127 }, "\x75\x7f" },
        .{ .{ .jnc_rel8 = -128 }, "\x73\x80" },
        .{ .{ .jnc_rel8 = 127 }, "\x73\x7f" },
        .{ .{ .call_rel32 = -2147483648 }, "\xe8\x00\x00\x00\x80" },
        .{ .{ .call_rel32 = 2147483647 }, "\xe8\xff\xff\xff\x7f" },
        .{ .{ .call_rel32 = -10 }, "\xe8\xf6\xff\xff\xff" },
        .{ .cmp_al_cl, "\x38\xc8" },
        .{ .cmp_ax_cx, "\x66\x39\xc8" },
        .{ .cmp_eax_ecx, "\x39\xc8" },
        // Force {disp32} when GNU as would choose a short jump.
        .{ .{ .jcc_rel32 = .{ .condition = .eq, .displacement = 0 } }, "\x0f\x84\x00\x00\x00\x00" },
        .{ .{ .jcc_rel32 = .{ .condition = .ne, .displacement = 0x12345678 } }, "\x0f\x85\x78\x56\x34\x12" },
        .{ .{ .jcc_rel32 = .{ .condition = .below, .displacement = 128 } }, "\x0f\x82\x80\x00\x00\x00" },
        .{ .{ .jcc_rel32 = .{ .condition = .above, .displacement = -129 } }, "\x0f\x87\x7f\xff\xff\xff" },
        .{ .{ .jcc_rel32 = .{ .condition = .below_equal, .displacement = 2147483647 } }, "\x0f\x86\xff\xff\xff\x7f" },
        .{ .{ .jcc_rel32 = .{ .condition = .above_equal, .displacement = -2147483648 } }, "\x0f\x83\x00\x00\x00\x80" },
        .{ .{ .jmp_rel32 = 0 }, "\xe9\x00\x00\x00\x00" },
        .{ .{ .jmp_rel32 = 0x12345678 }, "\xe9\x78\x56\x34\x12" },
        .{ .{ .jmp_rel32 = -2147483648 }, "\xe9\x00\x00\x00\x80" },
    };
    for (cases) |case| {
        const inst, const expected = case;
        var buf: [7]u8 = @splat(0xcc);
        const before = buf;
        for (0..expected.len) |size| {
            try testing.expectError(error.NoSpace, encode(buf[0..size], inst));
            try testing.expectEqualSlices(u8, &before, &buf);
        }
        const len = try encode(buf[0..expected.len], inst);
        try testing.expectEqualSlices(u8, expected, buf[0..len]);
    }
}

test "RSP adjustments cannot reverse direction through sign extension" {
    var buf: [7]u8 = @splat(0xcc);
    const before = buf;
    try testing.expectError(error.ImmediateOutOfRange, encode(&buf, .{ .sub_rsp = 0x80000000 }));
    try testing.expectError(error.ImmediateOutOfRange, encode(&buf, .{ .add_rsp = 0xffffffff }));
    try testing.expectEqualSlices(u8, &before, &buf);
}
