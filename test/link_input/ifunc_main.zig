//! exit: 0
//! libc: true
//! link: ifunc.c
//! stderr: "42 42 6 15 9 true true\n"
//! Calls ifunc.c's indirect functions from Zig and through C, and checks
//! that their addresses are the same whoever takes them.
const std = @import("std");
extern fn c_triple(x: c_int) c_int;
extern fn c_pick(x: c_int) c_int;
extern fn c_call(x: c_int) c_int;
extern fn c_triple_ptr() *const fn (c_int) callconv(.c) c_int;
extern const c_pick_ptr: *const fn (c_int) callconv(.c) c_int;

pub fn main() void {
    std.debug.print("{d} {d} {d} {d} {d} {} {}\n", .{
        c_triple(14),
        c_pick(40),
        c_call(1),
        c_triple_ptr()(5),
        c_pick_ptr(7),
        c_triple_ptr() == &c_triple,
        c_pick_ptr == &c_pick,
    });
}
