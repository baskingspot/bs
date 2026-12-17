//! Zig 0.17.1 Maker's compiler requests (`--listen=-`). Both commands are
//! bodyless. Keep one header, no queue and no references into caller storage.

const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const Header = std.zig.Client.Message.Header;

pub const Request = enum { update, exit };

/// Use a fresh decoder per connection. Exit, EOF and protocol errors are final.
pub const Decoder = struct {
    bytes: [@sizeOf(Header)]u8,
    used: usize,
    closed: bool,

    pub const empty: Decoder = .{ .bytes = undefined, .used = 0, .closed = false };

    /// Advance input by at most one header, leaving any suffix to the caller.
    /// Null means the fragment ran out. A bad header consumes no body bytes.
    pub fn next(d: *Decoder, input: *[]const u8) error{ Closed, UnsupportedCommand, UnexpectedBody }!?Request {
        if (d.closed) return error.Closed;
        const n = @min(input.len, d.bytes.len - d.used);
        @memcpy(d.bytes[d.used..][0..n], input.*[0..n]);
        d.used += n;
        input.* = input.*[n..];
        if (d.used < d.bytes.len) return null;

        d.used = 0;
        var reader = Io.Reader.fixed(&d.bytes);
        const header = reader.takeStruct(Header, .little) catch unreachable;
        errdefer d.closed = true;
        const request: Request = switch (header.tag) {
            .update => .update,
            .exit => .exit,
            else => return error.UnsupportedCommand,
        };
        if (header.bytes_len != 0) return error.UnexpectedBody;
        d.closed = request == .exit;
        return request;
    }

    /// Signal transport EOF. Between requests this is a clean shutdown.
    pub fn finish(d: *Decoder) error{ Closed, TruncatedHeader }!void {
        if (d.closed) return error.Closed;
        d.closed = true;
        if (d.used != 0) return error.TruncatedHeader;
    }
};

const testing = std.testing;
const update = "\x01\x00\x00\x00\x00\x00\x00\x00";
const exit = "\x00\x00\x00\x00\x00\x00\x00\x00";

fn expectClosed(d: *Decoder) !void {
    var input: []const u8 = update;
    try testing.expectError(error.Closed, d.next(&input));
    try testing.expectEqualStrings(update, input);
    try testing.expectError(error.Closed, d.finish());
}

test "every fragmentation of Maker's update and exit, reusing the read buffer" {
    var wire: [16]u8 = undefined;
    var writer = Io.Writer.fixed(&wire);
    const client: std.zig.Client = .{ .in = undefined, .out = &writer };
    try client.serveBodylessMessage(.update);
    try client.serveBodylessMessage(.exit);
    try testing.expectEqualStrings(update ++ exit, writer.buffered());

    // One bit per possible split. Predict events from absolute offsets alone.
    for (0..1 << 15) |cuts| {
        errdefer print("split mask {x}\n", .{cuts});
        var d: Decoder = .empty;
        var buf: [16]u8 = undefined;
        var start: usize = 0;
        for (1..17) |end| {
            if (end != 16 and cuts & (@as(usize, 1) << @intCast(end - 1)) == 0) continue;
            var input: []const u8 = "";
            try testing.expectEqual(null, try d.next(&input));
            @memcpy(buf[0 .. end - start], wire[start..end]);
            input = buf[0 .. end - start];
            if (start < 8 and end >= 8) {
                try testing.expectEqual(Request.update, try d.next(&input));
                try testing.expectEqualStrings(wire[8..end], input);
            }
            if (end == 16) {
                try testing.expectEqual(Request.exit, try d.next(&input));
            } else {
                try testing.expectEqual(null, try d.next(&input));
            }
            try testing.expectEqual(0, input.len);
            @memset(&buf, 0xff);
            start = end;
        }
        try expectClosed(&d);
    }
}

test "watch updates, EOF at every cut, and unread bytes after exit" {
    const stream = update ++ update ++ exit ++ update;
    for (0..stream.len + 1) |cut| {
        errdefer print("cut {d}\n", .{cut});
        var d: Decoder = .empty;
        var input: []const u8 = stream[0..cut];
        for (0..@min(2, cut / 8)) |_| try testing.expectEqual(Request.update, try d.next(&input));
        if (cut >= 24) {
            try testing.expectEqual(Request.exit, try d.next(&input));
            try testing.expectEqualStrings(stream[24..cut], input);
        } else {
            try testing.expectEqual(null, try d.next(&input));
            try testing.expectEqual(0, input.len);
            if (cut % 8 == 0) try d.finish() else try testing.expectError(error.TruncatedHeader, d.finish());
        }
        try expectClosed(&d);
    }
}

test "reject invalid headers before reading a body or dispatching a later update" {
    const Tag = std.zig.Client.Message.Tag;
    const tags = [_]Tag{ .update, .exit, .run, .hot_update, .query_test_metadata, .run_test, .start_fuzzing, .new_fuzz_input, .args, .bsp_build_steps, @fromBackingInt(0xffffffff) };
    for (tags) |tag| {
        const supported = tag == .update or tag == .exit;
        for ([_]u32{ 0, 1, 256, 0x80000000, 0xffffffff }) |len| {
            if (supported and len == 0) continue;
            var buf: [24]u8 = undefined;
            var writer = Io.Writer.fixed(&buf);
            try writer.writeAll(update);
            try writer.writeStruct(Header{ .tag = tag, .bytes_len = len }, .little);
            try writer.writeAll(update);
            for (8..16) |cut| {
                errdefer print("tag {x}, length {d}, cut {d}\n", .{ @backingInt(tag), len, cut });
                var d: Decoder = .empty;
                var input: []const u8 = buf[0..cut];
                try testing.expectEqual(Request.update, try d.next(&input));
                try testing.expectEqual(null, try d.next(&input));
                input = buf[cut..];
                try testing.expectError(if (supported) error.UnexpectedBody else error.UnsupportedCommand, d.next(&input));
                try testing.expectEqualStrings(update, input);
                try expectClosed(&d);
            }
        }
    }
}
