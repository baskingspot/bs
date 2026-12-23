//! Recurses until the stack ends, in frames larger than its guard page.
const std = @import("std");

noinline fn deep(n: u32) u32 {
    var buffer: [1 << 20]u8 = undefined;
    std.mem.doNotOptimizeAway(&buffer);
    return deep(n + 1) + buffer[n % buffer.len];
}

pub fn main() void {
    std.debug.print("{d}\n", .{deep(1)});
}
