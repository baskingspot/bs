//! exit: 0
//! stderr: "0 0 0 0 -1 2 0\n"
//! upstream-stderr: "trap\n"
//! `minInt % -1` is 0, as at comptime, though x86_64's `idiv` traps on it
//! because the quotient does not fit. Upstream's code traps.
const std = @import("std");

noinline fn rem(comptime T: type, a: T, b: T) T {
    return @rem(a, b);
}

noinline fn mod(comptime T: type, a: T, b: T) T {
    return @mod(a, b);
}

fn trapped(_: std.posix.SIG) callconv(.c) void {
    std.debug.print("trap\n", .{});
    std.process.exit(0);
}

pub fn main() void {
    std.posix.sigaction(.FPE, &.{ .handler = .{ .handler = trapped }, .mask = std.posix.sigemptyset(), .flags = 0 }, null);
    const min = std.math.minInt(i64);
    std.debug.print("{d} {d} {d} {d} {d} {d} {d}\n", .{ rem(i64, min, -1), mod(i64, min, -1), rem(i32, std.math.minInt(i32), -1), mod(i8, -128, -1), rem(i64, -7, 3), mod(i64, -7, 3), rem(i64, 7, -1) });
}
