//! signal: ABRT
//! stderr: "panic: start index 5 is larger than end index 4\n"
// The start is checked before the end.
const rt = @import("rt.zig");
pub const panic = rt.panic;

pub export fn _start() callconv(.naked) noreturn {
    asm volatile ("call %[main:P]"
        :
        : [main] "X" (&main),
    );
}

fn main() callconv(.c) noreturn {
    var s: []const u8 = &.{ 1, 2, 3, 4 };
    var start: usize = 5;
    _ = .{ &s, &start };
    const t = s[start.. :0];
    rt.exit(@intCast(t.len));
}
