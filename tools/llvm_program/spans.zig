//! Drive loops over ranges in a file mapped from stdin, plus one range that
//! can wrap and is never read. Writes before a trap stay visible in the file.
fn map() usize {
    return asm volatile ("syscall"
        : [r] "={rax}" (-> u64),
        : [nr] "{rax}" (@as(usize, 9)), // mmap
          [addr] "{rdi}" (@as(usize, 0)),
          [len] "{rsi}" (@as(usize, 8192)),
          [prot] "{rdx}" (@as(usize, 3)), // read and write
          [flags] "{r10}" (@as(usize, 1)), // shared
          [fd] "{r8}" (@as(usize, 0)),
          [offset] "{r9}" (@as(usize, 0)),
        : .{ .rcx = true, .r11 = true, .memory = true });
}

// The address is needed for the value, so it traps before the write.
fn before(d: [*]u8, s: [*]const u8, far: [*]const u8, n: u16) void {
    var i: u16 = 0;
    while (i < n) : (i += 1) d[i] = s[i] +% @as(u8, @truncate(@intFromPtr(&far[i])));
}

fn after(d: [*]u8, s: [*]const u8, far: [*]const u8, e: [*]u8, n: u16) void {
    var i: u16 = 0;
    while (i < n) : (i += 1) {
        d[i] = s[i] +% 1;
        e[i] = @truncate(@intFromPtr(&far[i]));
    }
}

fn fixed(d: [*]u8, s: [*]const u8, far: [*]const u8, e: [*]u8) void {
    for (d[0..256], s[0..256], far[0..256], e[0..256]) |*x, y, *z, *w| {
        x.* = y +% 1;
        w.* = @truncate(@intFromPtr(z));
    }
}

// Pairs, with a branch and the previous index. The odd trips need an address.
fn branchy(d: [*][2]u8, s: [*]const [2]u8, far: [*]const [2]u8, n: usize) void {
    if (n == 0) return;
    const pairs = s[0..n];
    var previous = n - 1;
    for (pairs, 0..) |*x, i| {
        d[i][0] = x[0] +% pairs[previous][1];
        previous = i;
        if (x[1] & 1 != 0) d[i][1] = @truncate(@intFromPtr(&far[i]));
    }
}

export fn spans() usize {
    const file: [*]u8 = @ptrFromInt(map());
    const head: [*]align(1) const u16 = @ptrCast(file);
    const d = file + head[0];
    const s = file + head[1];
    const far: [*]const u8 = @ptrFromInt(~@as(usize, head[2]));
    const e = file + 2048;
    switch (head[4]) {
        0 => before(d, s, far, head[3]),
        1 => after(d, s, far, e, head[3]),
        2 => fixed(d, s, far, e),
        else => branchy(@ptrCast(d), @ptrCast(s), @ptrCast(far), head[3]),
    }
    return 0;
}
