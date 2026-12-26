//! exit: 0
//! targets: aarch64-linux aarch64-macos
//! Where C functions get arguments and leave results that upstream's
//! `aarch64/abi.zig` has elsewhere, or that Apple has elsewhere than Linux.
//! Each function is called through the type Clang makes of its signature, with
//! a parameter per register or stack slot, and one of that type through the
//! signature: a caller and a callee that agree on another place fail.

const is_macos = @import("builtin").os.tag == .macos;

fn V(n: comptime_int, T: type) type {
    return @Vector(n, T);
}
const Floats = extern struct { a: [2]f32 };
const FloatPair = extern struct { a: f32, b: f32 };
const Pair = extern struct { a: u64, b: u64 };
const I128 = extern struct { a: i128 };

/// A vector of no elements is nowhere, as an argument and as a result.
fn empty(a: u64, x: V(0, u16), b: u64, _: V(0, f32), _: V(0, bool), c: f32) callconv(.c) V(0, u16) {
    check(a == 1 and b == 2 and c == 3);
    return x;
}
fn emptyLowered(a: u64, b: u64, c: f32) callconv(.c) void {
    check(a == 1 and b == 2 and c == 3);
}

fn check(ok: bool) void {
    if (!ok) @panic("an argument or a result is elsewhere");
}

fn as(T: type, f: anytype) *const T {
    var p: *const anyopaque = @ptrCast(f);
    _ = &p;
    return @ptrCast(@alignCast(p));
}

// An array of floats is as many members of a homogeneous aggregate.
fn floats(x: Floats, y: f32) callconv(.c) Floats {
    check(x.a[0] == 1 and x.a[1] == 2 and y == 3);
    return .{ .a = .{ 4, 5 } };
}
fn floatsLowered(a: f32, b: f32, y: f32) callconv(.c) FloatPair {
    check(a == 1 and b == 2 and y == 3);
    return .{ .a = 4, .b = 5 };
}

// Nor does a struct of nothing among them count, but an array of no elements
// makes the aggregate one of integers.
const Padded = extern struct { a: f32, _: extern struct { _: [0]u32 = .{} } = .{}, b: f32 };
const Counted = extern struct { _: [0]f32 = .{}, a: f64 };
fn nothing(x: Padded, y: Counted, z: f32) callconv(.c) Padded {
    check(x.a == 1 and x.b == 2 and y.a == 3 and z == 4);
    return .{ .a = 5, .b = 6 };
}
fn nothingLowered(a: f32, b: f32, y: u64, z: f32) callconv(.c) FloatPair {
    check(a == 1 and b == 2 and y == @as(u64, @bitCast(@as(f64, 3))) and z == 4);
    return .{ .a = 5, .b = 6 };
}

// A vector of up to 4 bytes is a u32.
fn small(a: V(4, u8), b: V(1, f32), c: V(3, u8), d: i64) callconv(.c) void {
    check(a[0] == 1 and a[3] == 4 and b[0] == 5 and c[2] == 6 and d == 7);
}
fn smallLowered(a: u32, b: u32, c: u32, d: i64) callconv(.c) void {
    check(a == 0x04030201 and b == @as(u32, @bitCast(@as(f32, 5))) and c >> 16 & 0xff == 6 and d == 7);
}

// As a result it is a lane or a register per element.
fn bools(N: comptime_int) type {
    return struct {
        fn callee(first: bool) callconv(.c) V(N, bool) {
            var r: V(N, bool) = @splat(false);
            r[0] = first;
            r[N - 1] = true;
            return r;
        }
        const Lane = @Int(.unsigned, @max(8, 64 / N));
        fn lowered(first: bool) callconv(.c) V(N, Lane) {
            var r: V(N, Lane) = @splat(0);
            r[0] = @intFromBool(first);
            r[N - 1] = 1;
            return r;
        }
        fn both() void {
            for ([_]bool{ false, true }) |first| {
                const lanes = as(@TypeOf(lowered), &callee)(first) & @as(V(N, Lane), @splat(1));
                check(@reduce(.And, lanes == lowered(first)));
                check(@reduce(.And, as(@TypeOf(callee), &lowered)(first) == callee(first)));
            }
        }
    };
}
fn bytes(x: u8) callconv(.c) V(4, u8) {
    return .{ x, 2, 3, 4 };
}
fn bytesLowered(x: u8) callconv(.c) V(4, u16) {
    return .{ x, 2, 3, 4 };
}
fn threeBools(x: bool) callconv(.c) V(3, bool) {
    return .{ x, true, false };
}
fn threeBoolsLowered(x: bool) callconv(.c) Pair {
    return .{ .a = @intFromBool(x), .b = 1 };
}

// Linux starts an i128 at an even register.
fn wide(a: i64, b: i128, c: I128) callconv(.c) void {
    check(a == 1 and b == 2 << 64 | 3 and c.a == 4 << 64 | 5);
}
const wideLowered = if (is_macos) struct {
    fn f(a: i64, b: u64, c: u64, d: u64, e: u64) callconv(.c) void {
        check(a == 1 and b == 3 and c == 2 and d == 5 and e == 4);
    }
}.f else struct {
    fn f(a: i64, _: u64, b: u64, c: u64, d: u64, e: u64) callconv(.c) void {
        check(a == 1 and b == 3 and c == 2 and d == 5 and e == 4);
    }
}.f;

// Apple's stack arguments are packed.
const packed_args = struct {
    fn ints(_: i64, _: i64, _: i64, _: i64, _: i64, _: i64, _: i64, _: i64, a: bool, b: u8) callconv(.c) void {
        check(a and b == 2);
    }
    fn intsLowered(_: i64, _: i64, _: i64, _: i64, _: i64, _: i64, _: i64, _: i64, ab: u16) callconv(.c) void {
        check(ab == 0x201);
    }
    fn members(_: f64, _: f64, _: f64, _: f64, _: f64, _: f64, _: f64, _: f64, a: f32, b: Floats) callconv(.c) void {
        check(a == 1 and b.a[0] == 2 and b.a[1] == 3);
    }
    fn membersLowered(_: f64, _: f64, _: f64, _: f64, _: f64, _: f64, _: f64, _: f64, a: f32, b: f32, c: f32) callconv(.c) void {
        check(a == 1 and b == 2 and c == 3);
    }
    // The address of a variadic argument is aligned to 8, not as the argument.
    fn variadic(_: i64, ...) callconv(.c) void {
        var list = @cVaStart();
        defer @cVaEnd(&list);
        check(@cVaArg(&list, i64) == 1);
        check(@cVaArg(&list, *const [8]i32)[7] == 8);
        check(@cVaArg(&list, V(8, i32))[7] == 9);
    }

    fn all() void {
        as(@TypeOf(intsLowered), &ints)(0, 0, 0, 0, 0, 0, 0, 0, 0x201);
        as(@TypeOf(ints), &intsLowered)(0, 0, 0, 0, 0, 0, 0, 0, true, 2);
        as(@TypeOf(membersLowered), &members)(0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 3);
        as(@TypeOf(members), &membersLowered)(0, 0, 0, 0, 0, 0, 0, 0, 1, .{ .a = .{ 2, 3 } });
        const v: V(8, i32) = @splat(8);
        const w: [8]i32 align(32) = @splat(9);
        variadic(0, @as(i64, 1), v, &w);
    }
};

/// The caller's frame has room for every stack argument: a vector of 128
/// bools takes a slot for each, also past the 32nd argument.
fn manyArgs(_: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, a: V(128, bool), b: V(128, bool)) callconv(.c) void {
    check(@as(u128, @bitCast(a)) == 5 << 100 and @as(u128, @bitCast(b)) == 7 << 90);
}
fn callManyArgs(x: u64) void {
    var kept: [64]u64 = @splat(x);
    manyArgs(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, @bitCast(@as(u128, 5 << 100)), @bitCast(@as(u128, 7 << 90)));
    for (&kept) |*k| check(k.* == x);
}

// A preserve_none function may write every callee-saved register, which the
// callers of its caller expect kept.
const preserve_none: @import("std").lang.CallingConvention = .{ .aarch64_preserve_none = .{} };
fn writesAll() callconv(.naked) void {
    asm volatile (
        \\add x0, x20, #1
        \\mov x19, #0
        \\mov x28, #0
        \\fmov d8, #1.0
        \\fmov d9, #1.0
        \\fmov d15, #1.0
        \\ret
    );
}
noinline fn callsPreserveNone(x: u64) u64 {
    return as(fn (u64) callconv(preserve_none) u64, &writesAll)(x);
}
noinline fn keepsAll(a: f64, b: f64, x: u64) void {
    const c = a * 2;
    const y = x * 2;
    for (0..3) |i| check(callsPreserveNone(i) == i + 1);
    check(a == 3 and b == 4 and c == 6 and x == 5 and y == 10);
}

pub fn main() void {
    keepsAll(3, 4, 5);
    callManyArgs(3);
    as(@TypeOf(emptyLowered), &empty)(1, 2, 3);
    _ = as(@TypeOf(empty), &emptyLowered)(1, .{}, 2, .{}, .{}, 3);

    const f = as(@TypeOf(floatsLowered), &floats)(1, 2, 3);
    check(f.a == 4 and f.b == 5);
    const g = as(@TypeOf(floats), &floatsLowered)(.{ .a = .{ 1, 2 } }, 3);
    check(g.a[0] == 4 and g.a[1] == 5);

    const h = as(@TypeOf(nothingLowered), &nothing)(1, 2, @bitCast(@as(f64, 3)), 4);
    check(h.a == 5 and h.b == 6);
    const k = as(@TypeOf(nothing), &nothingLowered)(.{ .a = 1, .b = 2 }, .{ .a = 3 }, 4);
    check(k.a == 5 and k.b == 6);

    as(@TypeOf(smallLowered), &small)(0x04030201, @bitCast(@as(f32, 5)), 6 << 16, 7);
    as(@TypeOf(small), &smallLowered)(.{ 1, 2, 3, 4 }, .{5}, .{ 0, 0, 6 }, 7);

    inline for (.{ 2, 4, 8, 16 }) |n| bools(n).both();
    const lanes = as(@TypeOf(bytesLowered), &bytes)(1) & @as(V(4, u16), @splat(0xff));
    check(@reduce(.And, lanes == V(4, u16){ 1, 2, 3, 4 }));
    check(@reduce(.And, as(@TypeOf(bytes), &bytesLowered)(1) == V(4, u8){ 1, 2, 3, 4 }));
    for ([_]bool{ false, true }) |x| {
        const pair = as(@TypeOf(threeBoolsLowered), &threeBools)(x);
        check(pair.a & 1 == @intFromBool(x) and pair.b & 1 == 1);
        const three = as(@TypeOf(threeBools), &threeBoolsLowered)(x);
        check(three[0] == x and three[1]);
    }

    if (is_macos) as(@TypeOf(wideLowered), &wide)(1, 3, 2, 5, 4) else as(@TypeOf(wideLowered), &wide)(1, 0, 3, 2, 5, 4);
    as(@TypeOf(wide), &wideLowered)(1, 2 << 64 | 3, .{ .a = 4 << 64 | 5 });

    if (is_macos) packed_args.all();
}
