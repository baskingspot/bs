//! signal: ABRT
//! stderr: "panic: source and destination arguments have non-equal lengths\n"
// The destination's length is known at compile time, the source's is not.
const rt = @import("rt.zig");
pub const panic = rt.panic;

pub export fn _start() callconv(.naked) noreturn {
    asm volatile ("call %[main:P]"
        :
        : [main] "X" (&main),
    );
}

fn main() callconv(.c) noreturn {
    var source: []const u8 = "abcd";
    _ = &source;
    var buf: [4]u8 = undefined;
    @memcpy(&buf, source);
    if (buf[3] != 'd') rt.exit(1);
    source.len = 3;
    @memcpy(&buf, source);
    rt.exit(buf[0]);
}
