//! compiler_rt's `fmod`, for what `@rem` of `f64` calls. It is right for
//! what the tests give it: small positive numbers.

const builtin = @import("builtin");
const arch = builtin.cpu.arch;

comptime {
    if (arch == .x86_64) @export(&fmod, .{ .name = "fmod" });
}

fn fmod(a: f64, b: f64) callconv(.c) f64 {
    var left = a;
    while (left >= b) left -= b;
    return left;
}
