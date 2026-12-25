//! compiler_rt's `memmove`, which `@memmove` calls.
comptime {
    @export(&memmoveFast, .{ .name = "memmove", .linkage = .weak });
}

fn memmoveFast(dest: ?[*]u8, src: ?[*]const u8, len: usize) callconv(.c) ?[*]u8 {
    @disableIntrinsics();
    const down = @intFromPtr(dest) < @intFromPtr(src);
    for (0..len) |n| {
        const i = if (down) n else len - 1 - n;
        dest.?[i] = src.?[i];
    }
    return dest;
}
