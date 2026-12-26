//! A zig lib directory in memory whose std is a few lines, for tests that
//! compile small programs many times: the real std takes a Debug bs seconds.

pub const File = struct { path: []const u8, bytes: []const u8 };

pub const files = [_]File{
    .{ .path = "std/std.zig", .bytes = @embedFile("std/std.zig") },
    .{ .path = "std/lang.zig", .bytes = @embedFile("std/lang.zig") },
    .{ .path = "std/lang/assembly.zig", .bytes = @embedFile("std/lang/assembly.zig") },
    .{ .path = "std/debug/no_panic.zig", .bytes = @embedFile("std/debug/no_panic.zig") },
    .{ .path = "compiler_rt.zig", .bytes = @embedFile("compiler_rt.zig") },
    .{ .path = "compiler_rt/floor_ceil.zig", .bytes = @embedFile("compiler_rt/floor_ceil.zig") },
    .{ .path = "compiler_rt/fmod.zig", .bytes = @embedFile("compiler_rt/fmod.zig") },
    .{ .path = "compiler_rt/memcpy.zig", .bytes = @embedFile("compiler_rt/memcpy.zig") },
    .{ .path = "compiler_rt/memmove.zig", .bytes = @embedFile("compiler_rt/memmove.zig") },
    .{ .path = "compiler_rt/ssp.zig", .bytes = @embedFile("compiler_rt/ssp.zig") },
    .{ .path = "compiler_rt/trunc.zig", .bytes = @embedFile("compiler_rt/trunc.zig") },
    .{ .path = "compiler/test_runner.zig", .bytes = @embedFile("compiler/test_runner.zig") },
};

/// The real lib directory, for a link with glibc, whose C it compiles.
pub const real_dir = @embedFile("real_dir");
