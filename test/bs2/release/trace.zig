//! Returns an error through three functions, for `-ferror-tracing`. The
//! first pass handles its error, which must leave no trace.
const std = @import("std");

noinline fn inner(n: u32) error{ Low, Odd }!u32 {
    if (n % 2 == 1) return error.Odd;
    if (n > 6) return error.Low;
    return n;
}

noinline fn middle(n: u32) !u32 {
    return 1 + try inner(n);
}

const through: *const fn (u32) anyerror!u32 = &outer;

fn outer(n: u32) anyerror!u32 {
    return 1 + try middle(n);
}

pub fn main() !void {
    _ = through(3) catch |err| if (err != error.Odd) return err;
    _ = try through(8);
}
