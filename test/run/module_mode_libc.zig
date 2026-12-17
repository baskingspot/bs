//! exit: 0
//! libc: true
//! flags: --dep dep -Mroot=test/run/module_mode_libc.zig -fno-error-tracing -Mdep=test/run/module_mode_libc/dep.zig
//! stdout: "root tracing, dep no tracing\n"

// A module whose tracing differs gets a builtin of its own; with
// -lc only the root module's builtin brings bs's start code, or the
// program would export `_start` twice.
const std = @import("std");
const dep = @import("dep");

pub fn main() void {
    _ = std.c.printf("root %s, dep %s\n", if (@import("builtin").have_error_return_tracing) "tracing" else "no tracing", dep.mode().ptr);
}
