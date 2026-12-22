//! Linux single-vector I/O for KiBi's standard streams.
pub const Fd = u32;
pub const Size = u32;
pub const Ciovec = struct { base: [*]const u8, len: Size };
pub const Iovec = struct { base: [*]u8, len: Size };

pub fn fd_close(_: Fd) u16 {
    return 29;
}

pub fn fd_read(fd: Fd, vec: [*]const Iovec, n: Size, count: *Size) u16 {
    if (n != 1) return 28;
    const got = asm volatile ("syscall"
        : [r] "={rax}" (-> u64),
        : [nr] "{rax}" (@as(usize, 0)),
          [file] "{rdi}" (@as(usize, fd)),
          [buf] "{rsi}" (@intFromPtr(vec[0].base)),
          [len] "{rdx}" (@as(usize, vec[0].len)),
        : .{ .rcx = true, .r11 = true, .memory = true });
    if (got > vec[0].len) return 29;
    count.* = @intCast(got);
    return 0;
}

pub fn fd_write(fd: Fd, vec: [*]const Ciovec, n: Size, written: *Size) u16 {
    if (n != 1) return 28;
    const sent = asm volatile ("syscall"
        : [r] "={rax}" (-> u64),
        : [nr] "{rax}" (@as(usize, 1)),
          [file] "{rdi}" (@as(usize, fd)),
          [buf] "{rsi}" (@intFromPtr(vec[0].base)),
          [len] "{rdx}" (@as(usize, vec[0].len)),
        : .{ .rcx = true, .r11 = true, .memory = true });
    if (sent > vec[0].len) return 29;
    written.* = @intCast(sent);
    return 0;
}
