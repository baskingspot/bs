//! exit: 0
//! stderr: "1 9 | 1 1\n"
//! `x` is the memory of the function's result, read there when the
//! function returns it. A call after its last use, whose result the
//! function may return instead, must not write there.
const std = @import("std");

const Big = struct { a: u64, b: [8]u32 };

noinline fn make(p: *const Big) Big {
    return .{ .a = p.b[0], .b = p.b };
}

inline fn filled(v: u32) Big {
    return .{ .a = 1, .b = .{ v, v, v, v, v, v, v, v } };
}

noinline fn either(p: *const Big) Big {
    const x = filled(9);
    const y = make(p);
    if (y.b[1] == 1) return y;
    return x;
}

pub fn main() void {
    const zero: Big = .{ .a = 0, .b = @splat(0) };
    const one: Big = .{ .a = 0, .b = @splat(1) };
    const x = either(&zero);
    const y = either(&one);
    std.debug.print("{d} {d} | {d} {d}\n", .{ x.a, x.b[7], y.a, y.b[7] });
}
