export fn kernel(a: [*]const u8, b: [*]const u8, n: u16) u64 {
    var i: u16 = 0;
    var sum: u64 = 0;
    while (i < n) : (i += 1) {
        sum += @as(u64, a[i]) * b[i];
    }
    return sum;
}
