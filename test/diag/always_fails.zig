fn assert(ok: bool) void {
    if (!ok) unreachable;
}

noinline fn guard(s: []const u8, i: usize) u8 {
    if (i >= s.len) return s[i];
    return 0;
}

noinline fn under(n: u32) u32 {
    if (n < 4) return n - 4;
    return n - 3;
}

inline fn pick(s: []const u8, n: usize) u8 {
    assert(n < s.len);
    return s[n];
}

noinline fn caller(s: []const u8) u8 {
    if (s.len != 3) return 0;
    return pick(s, 3);
}

noinline fn unrolled(a: *const [4]u8) u32 {
    var sum: u32 = 0;
    inline for (0..5) |i| {
        var k: usize = i;
        _ = &k;
        sum += a[k];
    }
    return sum;
}

// The rest compiles: a check that fails for some input only, one that an
// inlined, generic or unrolled copy cannot reach, and one after a branch
// never taken.
noinline fn some(s: []const u8, i: usize) u8 {
    if (i > 2) return s[i];
    return s[0];
}

inline fn first(s: []const u8) u8 {
    if (s.len == 0) return 0;
    if (s.len < 8) return s[s.len - 1];
    return s[7];
}

noinline fn count(s: []const u8) usize {
    return s.len;
}

inline fn last(s: []const u8) u8 {
    if (count(s) == 0) return 0;
    return s[s.len - 1];
}

noinline fn short(s: *const [2]u8) u8 {
    return first(s) + first(s[0..0]) + last(s[0..0]);
}

fn at(comptime n: usize, a: *const [n]u8, long: bool) u8 {
    var i: usize = 4;
    _ = &i;
    if (long) return a[i];
    return a[0];
}

noinline fn twice(n: u32, a: *const [4]u8) u32 {
    var i: usize = 4;
    _ = &i;
    if (n > 5) return 0;
    if (n > 7) return a[i];
    return n;
}

const U = union(enum) {
    old: u8,
    new: u8,

    fn turn(u: *U) void {
        u.* = .{ .new = 1 };
    }
};

noinline fn copies() u8 {
    var u: U = .{ .old = 7 };
    const saved = u;
    for (0..2) |_| {
        if (u == .new) return u.new + saved.old;
        u.turn();
    }
    return 2;
}

noinline fn past(n: usize) u8 {
    var i: usize = 0;
    while (i != n) : (i += 3) {
        if (i > 8) {
            assert(i > n);
            return 1;
        }
    }
    return 0;
}

pub fn main() u8 {
    const s = "abcd";
    _ = guard(s, 1) + some(s, 2) + caller(s) + short("ab") + at(2, "ab", false) + at(8, "abcdefgh", true);
    _ = under(9) + unrolled(s) + twice(2, s);
    _ = copies() + past(8);
    return 0;
}

// bs-only: checks that fail whenever they run
// error
// always_fails.zig:6:29: error[always-fails]: this index is always out of bounds
//   | if (i >= s.len) return s[i];
//   ref: main always_fails.zig:109:14 (+3 std frames)
// always_fails.zig:11:25: error[always-fails]: this arithmetic always overflows
//   | if (n < 4) return n - 4;
//   ref: main always_fails.zig:110:14 (+3 std frames)
// always_fails.zig:16:11: error[always-fails]: this assertion always fails
//   | assert(n < s.len);
//   call: always_fails.zig:22:16 inline
//   ref: main always_fails.zig:109:42 (+3 std frames)
// always_fails.zig:30:17: error[always-fails]: index 4 is always out of bounds for length 4
//   | sum += a[k];
//   ref: main always_fails.zig:110:28 (+3 std frames)
// 4 errors
