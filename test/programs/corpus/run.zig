//! Runs every program of the files below in one process, so that checking
//! thousands of them costs one compile. A case is `.{ function, result }`; the
//! function takes nothing and returns an integer or a bool.
const std = @import("std");

/// std's own panic handler formats stack traces, which costs more to compile
/// than a thousand cases.
pub const panic = std.debug.no_panic;

const files = .{
    @import("0.zig"),
    @import("1.zig"),
    @import("2.zig"),
    @import("3.zig"),
    @import("4.zig"),
    @import("5.zig"),
    @import("6.zig"),
    @import("7.zig"),
    @import("8.zig"),
    @import("9.zig"),
};

pub fn main() u8 {
    var failed: u32 = 0;
    inline for (files) |file| failed += check(file);
    if (@import("builtin").mode == .debug) failed += check(@import("debug.zig"));
    if (failed == 0) return 0;
    std.debug.print("{d} cases failed\n", .{failed});
    return 1;
}

fn check(comptime file: type) u32 {
    @setEvalBranchQuota(100_000);
    var failed: u32 = 0;
    inline for (@typeInfo(file).@"struct".decl_names) |name| {
        const case = @field(file, name);
        failed += expect(name, widen(case[0]()), case[1]);
    }
    return failed;
}

fn widen(value: anytype) i128 {
    return if (@TypeOf(value) == bool) @intFromBool(value) else value;
}

fn expect(name: []const u8, got: i128, want: i128) u32 {
    if (got == want) return 0;
    std.debug.print("{s} returned {d}, not {d}\n", .{ name, got, want });
    return 1;
}
