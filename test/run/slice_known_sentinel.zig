//! signal: ABRT
//! stderr: "panic: index out of bounds: index 5, len 4\n"
// Upstream leaves a comptime-known slice's sentinel out of its bound.
const rt = @import("rt.zig");
pub const panic = rt.panic;

pub export fn _start() callconv(.naked) noreturn {
    asm volatile ("call %[main:P]"
        :
        : [main] "X" (&main),
    );
}

fn main() callconv(.c) noreturn {
    const s: [:0]const u8 = "abcd";
    var end: usize = 4;
    _ = &end;
    if (s[0..end].len != 4) rt.exit(1);
    end = 5;
    rt.exit(s[0..end][4]);
}
