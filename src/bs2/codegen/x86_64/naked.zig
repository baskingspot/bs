//! Explicit general-purpose registers in naked assembly. No scratch registers.

const std = @import("std");
const testing = std.testing;

const Naked = @import("ir").Naked;

const x86 = @import("root.zig");

fn low(r: Naked.Reg) u8 {
    return r & 7;
}

fn rex(out: []u8, wide: bool, reg: Naked.Reg, base: Naked.Reg) usize {
    const bits = (@as(u8, @intFromBool(wide)) << 3) | ((reg >> 3) << 2) | (base >> 3);
    if (bits == 0) return 0;
    out[0] = 0x40 | bits;
    return 1;
}

/// The caller reserves the architectural maximum and binds forward jumps later.
pub fn encode(out: *[15]u8, op: Naked.Op) !usize {
    switch (op) {
        .label, .undefined_rip => return 0,
        .jz => return x86.encode(out, .{ .jcc_rel32 = .{ .condition = .eq, .displacement = 0 } }),
        .syscall => return x86.encode(out, .syscall),
        .ret => return x86.encode(out, .ret),
        .ud2 => return x86.encode(out, .ud2),
        .movl => |m| {
            const n = rex(out, false, 0, m.dst);
            out[n] = 0xb8 + low(m.dst);
            std.mem.writeInt(i32, out[n + 1 ..][0..4], m.value, .little);
            return n + 5;
        },
        .popq, .callq => |r| {
            const n = rex(out, false, 0, r);
            if (op == .popq) {
                out[n] = 0x58 + low(r);
                return n + 1;
            }
            out[n] = 0xff;
            out[n + 1] = 0xd0 | low(r);
            return n + 2;
        },
        .movl_reg, .movq, .testq, .xorl => |pair| {
            const n = rex(out, op == .movq or op == .testq, pair.src, pair.dst);
            out[n] = switch (op) {
                .movl_reg, .movq => 0x89,
                .testq => 0x85,
                .xorl => 0x31,
                else => unreachable,
            };
            out[n + 1] = 0xc0 | (low(pair.src) << 3) | low(pair.dst);
            return n + 2;
        },
        .andq, .subq => |m| {
            const n = rex(out, true, 0, m.dst);
            const byte = std.math.cast(i8, m.value);
            out[n] = if (byte != null) 0x83 else 0x81;
            out[n + 1] = (if (op == .andq) @as(u8, 0xe0) else 0xe8) | low(m.dst);
            if (byte) |b| {
                out[n + 2] = @bitCast(b);
                return n + 3;
            }
            std.mem.writeInt(i32, out[n + 2 ..][0..4], m.value, .little);
            return n + 6;
        },
        .lea_rip => |dst| {
            const n = rex(out, true, dst, 0);
            out[n] = 0x8d;
            out[n + 1] = (low(dst) << 3) | 5;
            @memset(out[n + 2 ..][0..4], 0);
            return n + 6;
        },
        .loadq, .storeq => |m| {
            const base = low(m.address.base);
            const d = m.address.displacement;
            var n = rex(out, true, m.reg, m.address.base);
            out[n] = if (op == .loadq) 0x8b else 0x89;
            // RBP/R13 need a displacement even at zero. RSP/R12 need a SIB.
            const mode: u8 = if (d == 0 and base != 5) 0 else if (std.math.cast(i8, d) != null) 0x40 else 0x80;
            out[n + 1] = mode | (low(m.reg) << 3) | base;
            n += 2;
            if (base == 4) {
                out[n] = 0x24;
                n += 1;
            }
            if (mode == 0) return n;
            if (mode == 0x40) {
                out[n] = @bitCast(@as(i8, @intCast(d)));
                return n + 1;
            }
            std.mem.writeInt(i32, out[n..][0..4], d, .little);
            return n + 4;
        },
    }
}

test "Zig Debug encodings at displacement, immediate and register boundaries" {
    const cases = [_]struct { Naked.Op, []const u8 }{
        .{ .{ .loadq = .{ .reg = 12, .address = .{ .base = 13, .displacement = 0 } } }, "\x4d\x8b\x65\x00" },
        .{ .{ .storeq = .{ .reg = 3, .address = .{ .base = 12, .displacement = -129 } } }, "\x49\x89\x9c\x24\x7f\xff\xff\xff" },
        .{ .{ .loadq = .{ .reg = 15, .address = .{ .base = 5, .displacement = 128 } } }, "\x4c\x8b\xbd\x80\x00\x00\x00" },
        .{ .{ .storeq = .{ .reg = 9, .address = .{ .base = 8, .displacement = 0 } } }, "\x4d\x89\x08" },
        .{ .{ .subq = .{ .dst = 10, .value = 128 } }, "\x49\x81\xea\x80\x00\x00\x00" },
        .{ .{ .andq = .{ .dst = 11, .value = -129 } }, "\x49\x81\xe3\x7f\xff\xff\xff" },
        .{ .{ .movl = .{ .dst = 14, .value = -128 } }, "\x41\xbe\x80\xff\xff\xff" },
        .{ .{ .xorl = .{ .src = 10, .dst = 8 } }, "\x45\x31\xd0" },
        .{ .{ .popq = 9 }, "\x41\x59" },
        .{ .{ .callq = 12 }, "\x41\xff\xd4" },
    };
    for (cases) |case| {
        var buf: [15]u8 = undefined;
        const n = try encode(&buf, case[0]);
        try testing.expectEqualSlices(u8, case[1], buf[0..n]);
    }
}
