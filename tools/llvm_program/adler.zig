//! Write the Adler-32 checksum of stdin as a little-endian u32.
const Adler32 = @import("Adler32.zig");

fn transfer(fd: usize, addr: usize, len: usize) usize {
    return asm volatile ("syscall"
        : [r] "={rax}" (-> u64),
        : [nr] "{rax}" (fd),
          [file] "{rdi}" (fd),
          [buf] "{rsi}" (addr),
          [len] "{rdx}" (len),
        : .{ .rcx = true, .r11 = true, .memory = true });
}

export fn adler() usize {
    var buf: [16384]u8 = undefined;
    var state: u32 = 1;
    while (true) {
        const got = transfer(0, @intFromPtr(&buf), buf.len);
        if (got > buf.len) return 1;
        if (got == 0) break;
        state = Adler32.permute(state, buf[0..got]);
    }
    var sent: usize = 0;
    while (sent < 4) {
        const n = transfer(1, @intFromPtr(&state) + sent, 4 - sent);
        if (n == 0) return 3;
        if (n > 4 - sent) return 3;
        sent += n;
    }
    return 0;
}
