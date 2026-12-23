//! signal: ABRT
//! stderr: "panic: index out of bounds: index 5, len 4\n"
// The end is the array's length, so its sentinel would be past the array.
const rt = @import("rt.zig");
pub const panic = rt.panic;

pub export fn _start() callconv(.naked) noreturn {
    asm volatile ("call %[main:P]"
        :
        : [main] "X" (&main),
    );
}

fn main() callconv(.c) noreturn {
    var buf: [4]u8 = .{ 1, 2, 3, 4 };
    var start: usize = 1;
    _ = .{ &buf, &start };
    const s = buf[start..4 :0];
    rt.exit(@intCast(s.len));
}
