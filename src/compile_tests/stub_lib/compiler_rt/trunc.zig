//! What `@trunc` of `f32` and `f64` calls on an x86_64 without SSE4.1.

const builtin = @import("builtin");

comptime {
    if (builtin.cpu.arch == .x86_64) {
        @export(&truncf, .{ .name = "truncf" });
        @export(&trunc, .{ .name = "trunc" });
    }
}

fn truncf(a: f32) callconv(.c) f32 {
    return of(f32, a);
}

fn trunc(a: f64) callconv(.c) f64 {
    return of(f64, a);
}

pub fn of(comptime T: type, a: T) T {
    // Larger ones have no fraction. Nor do infinities and NaN.
    if (!(@abs(a) < 1 << 52)) return a;
    const t: T = @abs(@as(T, @floatFromInt(@as(i64, @intFromFloat(a)))));
    return if (a < 0 or 1 / a < 0) -t else t;
}
