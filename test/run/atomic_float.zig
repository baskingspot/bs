//! exit: 0
//! stderr: "ok\n"
//! upstream-llvm: true
//! `@atomicRmw` arithmetic on floats: the plain operation's result, where
//! max and min keep the number when the other value is NaN, and no update
//! lost between threads. x86_64's baseline has no 16-byte atomics.
const std = @import("std");
const arm = @import("builtin").cpu.arch == .aarch64;

fn same(a: anytype, b: @TypeOf(a)) bool {
    return a == b or (a != a and b != b);
}

noinline fn check(comptime T: type, a: T, b: T) !void {
    inline for (.{ .Add, .Sub, .Max, .Min }, .{ a + b, a - b, @max(a, b), @min(a, b) }) |op, want| {
        var x = a;
        if (!same(@atomicRmw(T, &x, op, b, .seq_cst), a) or !same(x, want)) {
            std.debug.print("{s} {t} {d} {d}: {d}, not {d}\n", .{ @typeName(T), op, a, b, x, want });
            return error.Wrong;
        }
    }
    const nan = std.math.nan(T);
    var x = a;
    _ = @atomicRmw(T, &x, .Max, nan, .monotonic);
    _ = @atomicRmw(T, &x, .Min, nan, .monotonic);
    var y = nan;
    _ = @atomicRmw(T, &y, .Max, a, .monotonic);
    var z = nan;
    _ = @atomicRmw(T, &z, .Min, a, .monotonic);
    if (x != a or y != a or z != a) return error.LostNumber;
}

fn count(comptime T: type, sum: *T) void {
    for (0..1000) |_| _ = @atomicRmw(T, sum, .Add, 1, .monotonic);
}

pub fn main() !void {
    inline for (.{ f16, f32, f64 } ++ if (arm) .{f128} else .{}) |T| {
        const values = [_]T{ 1.5, -3, std.math.inf(T), std.math.floatMin(T), std.math.floatMax(T) };
        for (values) |a| for (values) |b| try check(T, a, b);
        var sum: T = 0;
        const t = try std.Thread.spawn(.{}, count, .{ T, &sum });
        count(T, &sum);
        t.join();
        if (sum != 2000) return error.LostUpdate;
    }
    std.debug.print("ok\n", .{});
}
