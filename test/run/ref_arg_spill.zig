//! exit: 0
//! stderr: "1308\n"
//! Keep more aggregate addresses live across calls than fit in saved
//! registers. Each spilled pointer must survive preparing the next one.
const std = @import("std");
const A = struct { data: [4]usize };

noinline fn make(n: usize) A {
    return .{ .data = @splat(n) };
}

noinline fn read(a: A, b: A) usize {
    return a.data[1] * 10 + b.data[2];
}

noinline fn many(a: A, b: A, c: A, d: A, e: A, f: A, g: A, h: A) usize {
    var s: usize = 0;
    for (0..3) |_| {
        s += read((&a).*, (&h).*);
        s += read((&b).*, (&h).*);
        s += read((&c).*, (&h).*);
        s += read((&d).*, (&h).*);
        s += read((&e).*, (&h).*);
        s += read((&f).*, (&h).*);
        s += read((&g).*, (&h).*);
        s += read((&h).*, (&h).*);
    }
    return s + a.data[0] + b.data[0] + c.data[0] + d.data[0] + e.data[0] + f.data[0] + g.data[0] + h.data[0];
}

pub fn main() void {
    std.debug.print("{d}\n", .{many(make(1), make(2), make(3), make(4), make(5), make(6), make(7), make(8))});
}
