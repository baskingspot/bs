//! The part of C's stdio that test/link_input's C files use, for programs
//! that link no libc.
const std = @import("std");
const linux = std.os.linux;

/// Named only to be flushed.
export var stdout: ?*anyopaque = null;

export fn printf(fmt: [*:0]const u8, ...) callconv(.c) c_int {
    var ap = @cVaStart();
    defer @cVaEnd(&ap);
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    print(&w, std.mem.span(fmt), &ap) catch return -1;
    return @intCast(linux.write(1, buf[0..].ptr, w.end));
}

fn print(w: *std.Io.Writer, fmt: []const u8, ap: *std.lang.VaList) !void {
    var i: usize = 0;
    while (i < fmt.len) : (i += 1) {
        if (fmt[i] != '%') {
            try w.writeByte(fmt[i]);
            continue;
        }
        i += 1;
        const long = fmt[i] == 'l';
        while (fmt[i] == 'l') i += 1;
        switch (fmt[i]) {
            'd' => try w.print("{d}", .{if (long) @cVaArg(ap, c_long) else @cVaArg(ap, c_int)}),
            'u' => try w.print("{d}", .{if (long) @cVaArg(ap, c_ulong) else @cVaArg(ap, c_uint)}),
            'g' => try w.print("{d}", .{@cVaArg(ap, f64)}),
            's' => try w.writeAll(std.mem.span(@cVaArg(ap, [*:0]const u8))),
            else => return error.UnknownFormat,
        }
    }
}

export fn putchar(c: c_int) c_int {
    _ = linux.write(1, &.{@truncate(@as(c_uint, @bitCast(c)))}, 1);
    return c;
}

export fn puts(s: [*:0]const u8) c_int {
    _ = linux.write(1, s, std.mem.len(s));
    return putchar('\n');
}

export fn fflush(_: ?*anyopaque) c_int {
    return 0;
}
