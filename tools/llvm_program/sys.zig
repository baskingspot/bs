//! Linux bindings for the subset of Livia's sys module used by wc.
pub const stdin: usize = 0;

pub fn read(fd: usize, buf: []u8) error{Read}!usize {
    const n = transfer(fd, @intFromPtr(buf.ptr), buf.len);
    if (n > buf.len) return error.Read;
    return n;
}

pub fn print(comptime _: []const u8, args: anytype) void {
    decimal(args[0], ' ');
    decimal(args[1], ' ');
    decimal(args[2], '\n');
}

fn decimal(value: usize, end: u8) void {
    var buf: [21]u8 = undefined;
    buf[20] = end;
    var n = value;
    var i: usize = 20;
    while (true) {
        i -= 1;
        buf[i] = @intCast(n % 10 + '0');
        n /= 10;
        if (n == 0) break;
    }
    while (i < 21) {
        const sent = transfer(1, @intFromPtr(&buf) + i, 21 - i);
        if (sent == 0 or sent > 21 - i) return;
        i += sent;
    }
}

fn transfer(fd: usize, addr: usize, len: usize) usize {
    return asm volatile ("syscall"
        : [r] "={rax}" (-> u64),
        : [nr] "{rax}" (fd),
          [file] "{rdi}" (fd),
          [buf] "{rsi}" (addr),
          [len] "{rdx}" (len),
        : .{ .rcx = true, .r11 = true, .memory = true });
}
