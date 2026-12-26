// std exports its own `_start` unless the root file's is `pub`: the error
// is at the project's export, as upstream, not at std's.
export fn _start() callconv(.naked) noreturn {
    asm volatile ("hlt");
}

pub const panic = @import("std").debug.no_panic;

pub fn main() void {}

// error
// start_not_pub.zig:3:1: error[bad-export]: exported symbol collision: _start
//   | export fn _start() callconv(.naked) noreturn {
//   note std/start.zig:88:58: other symbol here
// 1 error
