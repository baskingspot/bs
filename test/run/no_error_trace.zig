//! exit: 1
//! flags: -fno-error-tracing -fno-valgrind
//! stdout: "mode debug\n0\n0\ncatch: no trace\ncfn: no trace\n"
//! stderr: ""

// Disabling tracing leaves the mode. Neither main nor a
// `callconv(.c)` function calling `.auto` ones sets up a trace.
const rt = @import("rt.zig");
const builtin = @import("builtin");

fn fail(x: u32) !u32 {
    if (x > 3) return error.TooBig;
    return x;
}
fn twice(x: u32) !u32 {
    return try fail(x) * 2;
}
fn trace() []const u8 {
    return if (@errorReturnTrace()) |_| "trace\n" else "no trace\n";
}
fn cfn() callconv(.c) void {
    _ = twice(9) catch 0;
    rt.print("cfn: ");
    rt.print(trace());
}

pub fn main() u8 {
    rt.print("mode " ++ @tagName(builtin.mode) ++ "\n");
    for ([_]bool{ builtin.have_error_return_tracing, builtin.valgrind_support }) |on| rt.printInt(@intFromBool(on));
    _ = twice(9) catch 0;
    rt.print("catch: ");
    rt.print(trace());
    cfn();
    return if (twice(10)) |_| 0 else |_| 1;
}
