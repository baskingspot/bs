//! exit: 0
//! stderr: "292827000000004d4c00000000727170\n292827262500004d4c4b4a0000727170\n29240000000000ddd800000000969100\n2924fb448dd61fddd8fa438cd59691b0\n9bbfe3072b4f7397bbdf03274b6f93b7\n24b76cffb446fc8e44d78c1fd4661caf\nb2fbd668fa8cd5b0f9d466f88ad3aef7\nf9428bd41d66aff8418ad31c65aef740\ndc01a54aee13b75c8025c96e9237db00\n29cabb5c4deedf78710a039c952e27b8\n4992dba46db6ffc891da23ecb5fe4790\n62c2c262e2820262c2c262e2820262c2\nda428b8d1d66af91418a441c65ae4840\n661cd2883ef4aa6016cc8238eea45a10\n7964080\n"
//! targets: aarch64-macos aarch64-linux
//! LLVM's NEON intrinsics, which libraries declare as extern functions
//! where `builtin.zig_backend` is `.stage2_llvm`: each with operands that
//! all differ, beside values that live across it, in an inline function,
//! and through an alias.
const std = @import("std");

const B = @Vector(16, u8);
const H = @Vector(8, u16);
const S = @Vector(4, u32);

extern fn @"llvm.aarch64.neon.tbl1.v16i8"(B, B) callconv(.c) B;
extern fn @"llvm.aarch64.neon.tbl2.v16i8"(B, B, B) callconv(.c) B;
extern fn @"llvm.aarch64.neon.tbl4.v16i8"(B, B, B, B, B) callconv(.c) B;
extern fn @"llvm.aarch64.neon.tbx4.v16i8"(B, B, B, B, B, B) callconv(.c) B;
extern fn @"llvm.aarch64.neon.addp.v16i8"(B, B) callconv(.c) B;
extern fn @"llvm.aarch64.neon.addp.v8i16"(H, H) callconv(.c) H;
extern fn @"llvm.aarch64.neon.umaxp.v16i8"(B, B) callconv(.c) B;
extern fn @"llvm.aarch64.neon.uaddlv.i32.v8i8"(@Vector(8, u8)) callconv(.c) u32;
extern fn @"llvm.aarch64.neon.uaddlv.i32.v16i8"(B) callconv(.c) u32;
extern fn @"llvm.aarch64.neon.vsli.v16i8"(B, B, i32) callconv(.c) B;
extern fn @"llvm.aarch64.neon.vsli.v8i16"(H, H, i32) callconv(.c) H;
extern fn @"llvm.aarch64.neon.vsli.v4i32"(S, S, i32) callconv(.c) S;

inline fn insert(a: B, b: B, comptime n: comptime_int) B {
    const sli = @"llvm.aarch64.neon.vsli.v16i8";
    return sli(a >> @splat(1), b, n);
}

noinline fn all(in: *const [7]B, out: *[14]B) error{Zero}!u32 {
    const a, const b, const c, const d, const e, const f, const near = in.*;
    // Indices below 64, so that `tbx4` keeps some lanes and replaces others.
    const far = near *% @as(B, @splat(5));
    out[0] = @"llvm.aarch64.neon.tbl1.v16i8"(a, near);
    out[1] = @"llvm.aarch64.neon.tbl2.v16i8"(a, b, near);
    out[2] = @"llvm.aarch64.neon.tbl4.v16i8"(a, b, c, d, far);
    out[3] = @"llvm.aarch64.neon.tbx4.v16i8"(e, a, b, c, d, far);
    out[4] = @"llvm.aarch64.neon.addp.v16i8"(a, b);
    out[5] = @bitCast(@"llvm.aarch64.neon.addp.v8i16"(@bitCast(c), @bitCast(d)));
    out[6] = @"llvm.aarch64.neon.umaxp.v16i8"(e, f);
    out[7] = @"llvm.aarch64.neon.vsli.v16i8"(a, f, 0);
    out[8] = insert(b, e, 7);
    out[9] = @bitCast(@"llvm.aarch64.neon.vsli.v8i16"(@bitCast(a), @bitCast(b), 11));
    out[10] = @bitCast(@"llvm.aarch64.neon.vsli.v4i32"(@bitCast(c), @bitCast(d), 31));
    out[11] = @"llvm.aarch64.neon.tbl4.v16i8"(d, c, b, a, @splat(17)) +% (a ^ f);
    // Operands on their way to the registers of others.
    out[12] = @"llvm.aarch64.neon.tbx4.v16i8"(f, e, d, c, b, a);
    out[13] = a +% b +% c +% d +% e +% f;
    const low = @"llvm.aarch64.neon.uaddlv.i32.v8i8"(std.simd.extract(a, 3, 8));
    const sum = low * 10000 + @"llvm.aarch64.neon.uaddlv.i32.v16i8"(@splat(255));
    if (sum == 0) return error.Zero;
    return sum;
}

pub fn main() !void {
    var bytes: [7][16]u8 = undefined;
    for (&bytes, 0..) |*v, i| for (v, 0..) |*x, k| {
        x.* = @truncate((i * 16 + k) * 73 + 41);
    };
    for (&bytes[6], 0..) |*x, k| x.* = @truncate(k * 7 % 45);
    const in: [7]B = @bitCast(bytes);
    var out: [14]B = undefined;
    const sum = try all(&in, &out);
    for (out) |v| std.debug.print("{x}\n", .{@as([16]u8, v)});
    std.debug.print("{d}\n", .{sum});
}
