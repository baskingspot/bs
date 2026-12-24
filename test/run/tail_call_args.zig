//! exit: 0
//! stderr: "1111222233334444 9 5 10\n5 9 1111222233334444 11\n"
//! targets: aarch64-linux aarch64-macos

// Tail calls whose register arguments, and whose callee, are the caller's
// own stack arguments, which the call's stack arguments replace.
const std = @import("std");

const F = fn (u32, u64, u64, u64, u64, u64, u128, u64, u128, *const anyopaque) u32;

/// `a` and `b` swap places on each call: x6 and x7 against the stack.
fn swap(n: u32, r1: u64, r2: u64, r3: u64, r4: u64, r5: u64, a: u128, mid: u64, b: u128, last: *const anyopaque) u32 {
    if (n == 0) return @call(.always_tail, @as(*const F, @ptrCast(@alignCast(last))), .{ n, r1, r2, r3, r4, r5, b, mid, a, @as(*const anyopaque, @ptrCast(&swap)) });
    return @call(.always_tail, swap, .{ n - 1, r1, r2, r3, r4, r5, b, mid, a, last });
}

fn show(n: u32, r1: u64, _: u64, _: u64, _: u64, _: u64, a: u128, mid: u64, b: u128, last: *const anyopaque) u32 {
    std.debug.print("{x} {x} {x} ", .{ a, mid, b });
    return n + @as(u32, @intCast(r1)) + @intFromBool(last != @as(*const anyopaque, @ptrCast(&swap)));
}

pub fn main() void {
    std.debug.print("{d}\n", .{swap(1, 10, 0, 0, 0, 0, 0x1111222233334444, 9, 5, @ptrCast(&show))});
    std.debug.print("{d}\n", .{swap(2, 11, 0, 0, 0, 0, 0x1111222233334444, 9, 5, @ptrCast(&show))});
}
