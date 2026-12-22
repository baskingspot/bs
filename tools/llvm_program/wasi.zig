//! Linux implementation of the single-vector write used by KiBi io.write.
pub const Fd = u32;
pub const Size = u32;
pub const Ciovec = struct { base: [*]const u8, len: Size };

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
