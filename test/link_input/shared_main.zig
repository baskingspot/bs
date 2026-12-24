//! exit: 0
//! libc: true
//! link: libshared.so shared_user.c
//! stderr: "42 143 42 63 143 143 1 true\n"
//! Imports from a shared library bs links against (build.zig,
//! `addPrograms`); upstream's link prints the same.
const std = @import("std");
extern fn shared_get() c_int;
extern fn shared_twice(x: c_int) c_int;
extern fn c_shared() c_int;
extern fn c_shared_v1(x: c_int) c_int;
extern fn c_shared_alias() c_int;
extern fn c_shared_same() c_int;
extern fn shared_getter() *const fn () callconv(.c) c_int;
extern var shared_counter: c_int;
pub fn main() void {
    const a = shared_get();
    const b = c_shared();
    std.debug.print("{d} {d} {d} {d} {d} {d} {d} {}\n", .{ a, b, shared_twice(21), c_shared_v1(21), shared_counter, c_shared_alias(), c_shared_same(), shared_getter() == &shared_get });
}
