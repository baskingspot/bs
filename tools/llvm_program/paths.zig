//! Batch path queries. One result byte per path, in input order.
const glob = @import("glob.zig");

fn transfer(fd: usize, addr: usize, len: usize) usize {
    return asm volatile ("syscall"
        : [r] "={rax}" (-> u64),
        : [nr] "{rax}" (fd),
          [file] "{rdi}" (fd),
          [buf] "{rsi}" (addr),
          [len] "{rdx}" (len),
        : .{ .rcx = true, .r11 = true, .memory = true });
}

fn length(buf: [*]const u8) usize {
    return @as(usize, buf[0]) | (@as(usize, buf[1]) << 8);
}

export fn paths() usize {
    var buf: [32768]u8 = undefined;
    var results: [16384]u8 = undefined;
    while (true) {
        // Read a two-byte frame length followed by that many bytes.
        var used: usize = 0;
        var end: usize = 2;
        while (used < end) {
            const n = transfer(0, @intFromPtr(&buf) + used, end - used);
            if (n > end - used) return 1;
            if (n == 0) {
                if (used == 0) return 0;
                return 2;
            }
            used += n;
            if (used == 2) {
                end = 2 + length(&buf);
                if (end < 4 or end > buf.len) return 2;
            }
        }
        const first = 4 + length(buf[2..].ptr);
        if (first > end) return 2;
        var offset = first;
        var count: usize = 0;
        while (offset < end) {
            if (end - offset < 2) return 2;
            const size = length(buf[offset..].ptr);
            offset += 2;
            if (size > end - offset) return 2;
            results[count] = @intFromBool(glob.match(buf[4..first], buf[offset..][0..size]));
            count += 1;
            offset += size;
        }
        var sent: usize = 0;
        while (sent < count) {
            const n = transfer(1, @intFromPtr(&results) + sent, count - sent);
            if (n == 0 or n > count - sent) return 3;
            sent += n;
        }
    }
}
