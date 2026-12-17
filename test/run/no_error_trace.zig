//! exit: 1
//! flags: -fno-error-tracing -fno-valgrind
//! stdout: "mode debug, error tracing false, valgrind false, safety true\ncatch: no trace\ncfn: no trace\n"
//! stderr: "error: TooBig\n"

// Disabling tracing leaves safety checks on. Neither main nor a
// `callconv(.c)` function calling `.auto` ones sets up a trace.
const std = @import("std");
const builtin = @import("builtin");

fn fail(x: u32) !u32 {
    if (x > 3) return error.TooBig;
    return x;
}
fn twice(x: u32) !u32 {
    return try fail(x) * 2;
}
fn print(comptime fmt: []const u8, args: anytype) void {
    var buf: [128]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch unreachable;
    std.Io.File.stdout().writeStreamingAll(std.Options.debug_io, s) catch {};
}
fn trace() []const u8 {
    return if (@errorReturnTrace()) |_| "trace" else "no trace";
}
fn cfn() callconv(.c) void {
    _ = twice(9) catch 0;
    print("cfn: {s}", .{trace()});
}

pub fn main() !void {
    print("mode {t}, error tracing {}, valgrind {}, safety {}", .{ builtin.mode, builtin.have_error_return_tracing, builtin.valgrind_support, std.debug.runtime_safety });
    _ = twice(9) catch 0;
    print("catch: {s}", .{trace()});
    cfn();
    _ = try twice(10);
}
