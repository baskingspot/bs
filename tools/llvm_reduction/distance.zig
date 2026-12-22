// One contiguous row of squared pixel differences.
export fn kernel(a: [*]const u8, b: [*]const u8, n: usize) u64 {
    var i: usize = 0;
    var sum: u64 = 0;
    while (i < n) : (i += 1) {
        const d: i64 = @as(i32, a[i]) - @as(i32, b[i]);
        sum += @as(u64, @intCast(d * d));
    }
    return sum;
}
