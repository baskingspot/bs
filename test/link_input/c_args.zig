//! exit: 42
//! link: c_args.c
//! The Zig half of c_args.c. The result is 42, or which call went wrong.
const A16 = extern struct { a: c_long align(16) };
const A32 = extern struct { a: c_long align(32) };
const A64 = extern struct { a: c_long align(64) };
const Nested = extern union {
    pair: extern struct { a: c_long, b: bool },
    wide: extern union { x: c_longdouble, y: c_short },
};

extern fn c_check() c_int;
extern fn c_fixed(c_long, c_long, c_long, c_long, c_long, c_long, c_long, A32, c_long, A64) c_long;
extern fn c_variadic(c_int, ...) c_long;
extern fn c_split(i128, i128, c_long, i128, A16) c_long;
extern fn c_nested(Nested, c_long) c_long;

export fn zig_fixed(a: c_long, b: c_long, c: c_long, d: c_long, e: c_long, f: c_long, g: c_long, h: A32, i: c_long, j: A64) c_long {
    return a + b + c + d + e + f + 10 * g + 100 * h.a + 1000 * i + 10000 * j.a;
}

export fn zig_variadic(n: c_int, ...) callconv(.c) c_long {
    var list = @cVaStart();
    defer @cVaEnd(&list);
    var sum: c_long = 0;
    for (0..@intCast(n)) |_| {
        sum += @cVaArg(&list, c_long);
        sum += 10 * @cVaArg(&list, A32).a;
        sum += 100 * @cVaArg(&list, A64).a;
    }
    return sum;
}

export fn zig_split(a: i128, b: i128, c: c_long, d: i128, e: A16) c_long {
    return @intCast(a + b + c + 10 * d + 100 * e.a);
}

export fn zig_nested(a: Nested, b: c_long) c_long {
    return a.pair.a + 10 * @as(c_long, @intFromBool(a.pair.b)) + 100 * b;
}

export fn zig_calls_c() c_int {
    const a: A16 = .{ .a = 5 };
    const b: A32 = .{ .a = 2 };
    const c: A64 = .{ .a = 3 };
    if (c_fixed(0, 0, 0, 0, 0, 1, 1, b, 4, c) != 34211) return 4;
    // A vector of no elements takes no place.
    const none: @Vector(0, u8) = .{};
    if (c_variadic(2, none, @as(c_long, 1), b, none, c, @as(c_long, 4), b, c) != 645) return 5;
    if (c_split(1, 0, 1, 3, a) != 532) return 6;
    if (c_nested(.{ .pair = .{ .a = 2, .b = true } }, 4) != 412) return 8;
    return 0;
}

pub fn main() u8 {
    return @intCast(c_check());
}
