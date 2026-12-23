//! Runs the tests and prints the ones that fail.
const builtin = @import("builtin");
const std = @import("std");

pub fn main() u8 {
    var status: u8 = 0;
    for (builtin.test_functions) |t| t.func() catch |err| {
        std.debug.print("{s}: {s}\n", .{ t.name, @errorName(err) });
        status = 1;
    };
    return status;
}
