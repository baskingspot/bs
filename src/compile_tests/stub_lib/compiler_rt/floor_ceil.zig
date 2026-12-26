//! What `@floor` and `@ceil` of `f32` and `f64` call on an x86_64 without
//! SSE4.1.

const builtin = @import("builtin");

const trunc = @import("trunc.zig");

comptime {
    if (builtin.cpu.arch == .x86_64) {
        @export(&floorf, .{ .name = "floorf" });
        @export(&floor, .{ .name = "floor" });
        @export(&ceilf, .{ .name = "ceilf" });
        @export(&ceil, .{ .name = "ceil" });
    }
}

fn floorf(a: f32) callconv(.c) f32 {
    return floorOf(f32, a);
}

fn floor(a: f64) callconv(.c) f64 {
    return floorOf(f64, a);
}

fn ceilf(a: f32) callconv(.c) f32 {
    return -floorOf(f32, -a);
}

fn ceil(a: f64) callconv(.c) f64 {
    return -floorOf(f64, -a);
}

fn floorOf(comptime T: type, a: T) T {
    const t = trunc.of(T, a);
    return if (t > a) t - 1 else t;
}
