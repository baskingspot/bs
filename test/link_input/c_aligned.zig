//! exit: 0
//! libc: true
//! link: c_aligned.c
//! The Zig half of c_aligned.c.
const A32 = extern struct { a: c_long align(32), b: [4]c_long };
const A64 = extern struct { a: c_long align(64) };

extern fn c_aligned(A32, c_long) A64;
extern fn c_check() c_long;
extern fn c_last(c_long, c_long, c_long, c_long, c_long, c_long, c_long, c_long, c_long, A32) c_long;

export fn zig_aligned(a: A32, b: c_long) A64 {
    return .{ .a = a.a + a.b[3] + b };
}

/// Calls C with the stack at each multiple of 16.
fn calls(comptime extra: usize) bool {
    var below: [extra]u8 align(16) = undefined;
    @as(*volatile u8, &below[0]).* = 0;
    const a: A32 = .{ .a = 1, .b = .{ 0, 0, 0, 2 } };
    const first = c_aligned(a, 3);
    var second = c_aligned(.{ .a = first.a, .b = @splat(4) }, 5);
    second.a += c_check();
    return first.a == 6 and second.a == 21;
}

pub fn main() u8 {
    inline for (.{ 16, 32, 48, 64 }) |extra| if (!@call(.never_inline, calls, .{extra})) return 1;
    // On the stack, a value passed by its address takes a pointer's slot.
    return if (c_last(1, 1, 1, 1, 1, 1, 1, 1, 1, .{ .a = 1, .b = @splat(2) }) == 12) 0 else 2;
}
