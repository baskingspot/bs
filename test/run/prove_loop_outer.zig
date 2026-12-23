//! signal: ABRT
//! stderr: "panic: integer overflow\n"
//! Proving checks (docs/slop/architecture.md, "Proving checks"): `count <=
//! i` at the outer loop's start must hold again at the back edge the inner
//! loop takes with `continue :outer`, which skips `i += 1`. It does not,
//! so `count += 1` keeps its check, which the 256th iteration fails.
const rt = @import("rt.zig");
pub const panic = rt.panic;

pub export fn _start() callconv(.naked) noreturn {
    asm volatile ("call %[main:P]"
        :
        : [main] "X" (&main),
    );
}

var start: u8 = 1;

fn main() callconv(.c) noreturn {
    var count: u8 = 0;
    var i: u8 = 0;
    outer: while (i < 200) {
        count += 1;
        var j: u8 = 0;
        while (j < 3) : (j += 1) {
            if (j == start) continue :outer;
        }
        i += 1;
    }
    rt.exit(count);
}
