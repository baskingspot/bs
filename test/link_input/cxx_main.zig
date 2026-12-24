//! Calls a C++ source of a -lc++ executable (build.zig,
//! `addPrograms`); upstream prints the same.
const builtin = @import("builtin");
// Neither std's start code nor its panic handler, most of the compile.
pub const panic = @import("std").debug.no_panic;
extern fn cxx_run() c_int;
extern fn dprintf(fd: c_int, format: [*:0]const u8, ...) c_int;
export fn zig_add(a: c_int, b: c_int) c_int {
    return a + b;
}
pub export fn main() c_int {
    const r = cxx_run();
    _ = dprintf(2, "result %d, link_libcpp %s\n", r, if (builtin.link_libcpp) "true" else "false");
    return 0;
}
