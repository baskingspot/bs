//! exit: 0
//! stderr: "7 13 -13 7 7 | 4 6 | 10 | b j b j | 3 5 | 202 202\n"
//! A value stored to a variable is computed in the variable's register only
//! when nothing reads the register's old value after it: not the operation
//! that stores the variable, whose other operand is widened after the
//! variable is read, nor a value that takes no register and is computed
//! where it is used (an address, a slice's length, a branch's condition).
const std = @import("std");

noinline fn sub(w: u32, x: usize, c: bool) usize {
    var v = x;
    if (c) v = w - v;
    return v;
}

noinline fn add(w: u32, x: usize, c: bool) usize {
    var v = x;
    if (c) v = w + v;
    return v;
}

noinline fn signed(w: i32, x: i64, c: bool) i64 {
    var v = x;
    if (c) v = w - v;
    return v;
}

noinline fn narrow(w: u8, x: u16, c: bool) u16 {
    var v = x;
    if (c) v = w - v;
    return v;
}

noinline fn odd(w: u7, x: u33, c: bool) u33 {
    var v = x;
    if (c) v = w - v;
    return v;
}

const S = struct { a: usize, b: u16 };

noinline fn fields(w: u32, n: u8, x: usize) S {
    var s: S = .{ .a = x, .b = 1 };
    s.a = w - 1 - s.a;
    s.b = n - s.b;
    return s;
}

noinline fn loop(w: u32, n: usize) usize {
    var v: usize = 0;
    for (0..n) |_| v = w - v;
    return v;
}

noinline fn address(p0: [*]const u8, t: [*]const u8, to: *[*]const u8, c: bool) [*]const u8 {
    var p = p0;
    if (c) {
        const next = p + 1;
        const other = t + 3;
        to.* = next;
        p = other;
    }
    return p;
}

noinline fn element(p0: [*]const u8, t: [*]const u8, to: *u8, c: bool) [*]const u8 {
    var p = p0;
    if (c) {
        const next = &p[1];
        const other = t + 3;
        to.* = next.*;
        p = other;
    }
    return p;
}

noinline fn length(s0: []const u8, t: [*]const u8, n: usize, to: *usize, c: bool) []const u8 {
    var s = s0;
    if (c) {
        const len = s.len;
        const other = t[0..n];
        to.* = len;
        s = other;
    }
    return s;
}

noinline fn condition(a: usize, x: usize, c: bool) usize {
    var v = x;
    if (c) {
        const bad = v > 100;
        const other = a ^ 200;
        if (bad) @panic("bad");
        v = other;
    }
    return v;
}

noinline fn negated(a: usize, x: usize, c: bool) usize {
    var v = x;
    if (c) {
        const ok = v < 100;
        const other = a ^ 200;
        if (!ok) @panic("bad");
        v = other;
    }
    return v;
}

pub fn main() void {
    const print = std.debug.print;
    print("{d} {d} {d} {d} {d} | ", .{ sub(10, 3, true), add(10, 3, true), signed(-10, 3, true), narrow(10, 3, true), odd(10, 3, true) });
    const s = fields(10, 7, 5);
    print("{d} {d} | {d} | ", .{ s.a, s.b, loop(10, 3) });
    var next: [*]const u8 = undefined;
    const p = address("abc", "ghijk", &next, true);
    var char: u8 = undefined;
    const q = element("abc", "ghijk", &char, true);
    print("{c} {c} {c} {c} | ", .{ next[0], p[0], char, q[0] });
    var len: usize = 0;
    const t = length("abc", "ghijk", 5, &len, true);
    print("{d} {d} | {d} {d}\n", .{ len, t.len, condition(2, 5, true), negated(2, 5, true) });
}
