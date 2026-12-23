//! Runs the tests and prints the ones that fail.

const std = @import("std");
const print = std.debug.print;
const builtin = @import("builtin");

pub fn main() u8 {
    var status: u8 = 0;
    for (builtin.test_functions) |t| t.func() catch |err| {
        print("{s}: {s}\n", .{ t.name, @errorName(err) });
        status = 1;
    };
    return status;
}
