//! Like wc -l: count LF bytes on stdin, even in binary files.
fn transfer(fd: usize, addr: usize, len: usize) usize {
    return asm volatile ("syscall"
        : [r] "={rax}" (-> u64),
        : [nr] "{rax}" (fd),
          [file] "{rdi}" (fd),
          [buf] "{rsi}" (addr),
          [len] "{rdx}" (len),
        : .{ .rcx = true, .r11 = true, .memory = true });
}

fn count(bytes: [*]const u8, len: usize) usize {
    var total: usize = 0;
    var i: usize = 0;
    while (i < len) : (i += 1) {
        if (bytes[i] == '\n') total += 1;
    }
    return total;
}

fn print(total: usize) usize {
    var out: [21]u8 = undefined;
    out[20] = '\n';
    var i: usize = 20;
    var n = total;
    while (true) {
        i -= 1;
        out[i] = @intCast('0' + n % 10);
        n /= 10;
        if (n == 0) break;
    }
    while (i < 21) {
        const sent = transfer(1, @intFromPtr(&out) + i, 21 - i);
        if (sent == 0) return 3;
        if (sent > 21 - i) return 3;
        i += sent;
    }
    return 0;
}

export fn lines() usize {
    var buf: [16384]u8 = undefined;
    var total: usize = 0;
    while (true) {
        const got = transfer(0, @intFromPtr(&buf), buf.len);
        if (got > buf.len) return 1;
        if (got == 0) return print(total);
        total += count(&buf, got);
    }
}
