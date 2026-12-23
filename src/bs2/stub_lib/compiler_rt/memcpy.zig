//! compiler_rt's `memcpy`, for a program that has its own: this one is the
//! wrong one to call, and copies nothing.
comptime {
    @export(&memcpyFast, .{ .name = "memcpy", .linkage = .weak });
}

fn memcpyFast(dest: ?[*]u8, _: ?[*]const u8, _: usize) callconv(.c) ?[*]u8 {
    return dest;
}
