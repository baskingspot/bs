//! exit: 0
//! stderr: "4 5\n"
//! Wiping a by-value parameter on return must leave the caller's copy intact.
const std = @import("std");
const A = [512]u8;

noinline fn make(n: u8) A {
    return @splat(n);
}

noinline fn pack(a: A) A {
    defer std.crypto.secureZero(u8, @constCast(&a));
    var b: A = undefined;
    defer std.crypto.secureZero(u8, &b);
    for (&b, a) |*d, s| d.* = s + 1;
    return b;
}

pub fn main() void {
    const a = make(4);
    const b = pack(a);
    std.debug.print("{d} {d}\n", .{ a[15], b[15] });
}
