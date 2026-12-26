//! exit: 0
//! A conversion to an enum whose tags are runs of consecutive values with
//! gaps between them panics for each value in a gap and for no tag.
const std = @import("std");
const linux = std.os.linux;

pub const panic = std.debug.FullPanic(struct {
    fn f(_: []const u8, _: ?usize) noreturn {
        linux.exit_group(9);
    }
}.f);

const Ends = enum(i8) { z = 127, y = 126, a = -128, b = -127, mid = 0, m = 50, n = 51, o = 52 };
const Inner = enum(i8) { c = 9, a = 7, b = 8, x = 40, d = -1, e = -2 };

noinline fn panics(comptime E: type, int: i8) bool {
    const pid = linux.fork();
    if (pid == 0) {
        const e: E = @fromBackingInt(int);
        linux.exit_group(@intFromBool(@backingInt(e) != int));
    }
    var status: i32 = undefined;
    _ = linux.waitpid(@intCast(pid), &status, 0);
    return status == 9 << 8;
}

pub fn main() !void {
    for (0..256) |i| {
        const int: i8 = @bitCast(@as(u8, @intCast(i)));
        const ends = switch (int) {
            -128, -127, 0, 50, 51, 52, 126, 127 => true,
            else => false,
        };
        const inner = switch (int) {
            -2, -1, 7, 8, 9, 40 => true,
            else => false,
        };
        if (panics(Ends, int) == ends or panics(Inner, int) == inner) return error.Wrong;
    }
}
