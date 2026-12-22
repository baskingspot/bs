export fn kernel(a: [*]const u8, b: [*]const u8, n: u16) u64 {
    var i: u16 = 0;
    var sum: u64 = 0;
    while (i < n) : (i += 1) {
        const d: i64 = @as(i32, a[i]) - @as(i32, b[i]);
        sum += @as(u64, @intCast(d * d));
    }
    return sum;
}

export fn match() usize {
    var buf: [4352]u8 = undefined;
    const base = @intFromPtr(&buf);
    while (true) {
        var used: usize = 0;
        while (used < 4352) {
            const got = asm volatile ("syscall"
                : [r] "={rax}" (-> u64),
                : [n] "{rax}" (@as(usize, 0)),
                  [fd] "{rdi}" (@as(usize, 0)),
                  [p] "{rsi}" (base + used),
                  [len] "{rdx}" (4352 - used),
                : .{ .rcx = true, .r11 = true, .memory = true });
            if (got == 0) {
                if (used == 0) return 0;
                return 2;
            }
            if (got > 4352 - used) return 1;
            used += got;
        }
        var best: u64 = 0xffffffffffffffff;
        var offset: usize = 0;
        var i: usize = 0;
        while (i < 3841) : (i += 1) {
            const score = kernel(&buf, @ptrFromInt(base + 256 + i), 256);
            if (score < best) {
                best = score;
                offset = i;
            }
        }
        var answer = offset;
        const sent = asm volatile ("syscall"
            : [r] "={rax}" (-> u64),
            : [n] "{rax}" (@as(usize, 1)),
              [fd] "{rdi}" (@as(usize, 1)),
              [p] "{rsi}" (@intFromPtr(&answer)),
              [len] "{rdx}" (@as(usize, 8)),
            : .{ .rcx = true, .r11 = true, .memory = true });
        if (sent != 8) return 3;
    }
}
