//! The freestanding filter has no filesystem. KiBi handles '-' before open.
const Error = @import("errno.zig").Error;
const Options = struct { read: bool = true, write: bool = false, create: bool = false, truncate: bool = false };
const Stat = struct { kind: enum { file, directory } };

pub fn open(_: []const u8, _: Options) Error!u32 {
    return error.IO;
}

pub fn fstat(_: u32) Error!Stat {
    return error.IO;
}
