//! compiler_rt's `memmove`, for a program that has its own: this one is the
//! wrong one to call, and copies nothing.
comptime {
    @export(&memmoveFast, .{ .name = "memmove", .linkage = .weak });
}

fn memmoveFast(dest: ?[*]u8, _: ?[*]const u8, _: usize) callconv(.c) ?[*]u8 {
    return dest;
}
