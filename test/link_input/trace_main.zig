//! signal: ABRT
//! link: trace.c
//! frames: fail:15:5 main:19:16
//! stderr-contains: "panic: from C\n"
//! stderr-contains: "trace.c:3:12: 0x"
//! stderr-contains: " in c_apply ("
//! A panic in a function that C calls: the trace shows the C frame's line,
//! from the object's DWARF, and unwinds through it by its .eh_frame FDE.
const std = @import("std");

extern fn c_apply(*const fn (c_int) callconv(.c) c_int, c_int) c_int;

fn fail(x: c_int) callconv(.c) c_int {
    if (x == 0) return 0;
    @panic("from C");
}

pub fn main() void {
    _ = c_apply(&fail, 5);
}
