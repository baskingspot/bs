//! Zig 0.17.1 Maker's compile steps (`--listen=-`). Keep one request header,
//! no queue and no references into caller storage.

const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const Header = std.zig.Client.Message.Header;
const Server = std.zig.Server;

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

    /// Check framing at transport EOF. Session decides whether shutdown was clean.
    pub fn finish(d: *Decoder) error{ Closed, TruncatedHeader }!void {
        if (d.closed) return error.Closed;
        d.closed = true;
        if (d.used != 0) return error.TruncatedHeader;
    }
};

pub const Result = struct {
    /// Maker's prefixed paths, separated by NULs, without a trailing NUL.
    file_system_inputs: []const u8,
    errors: std.zig.ErrorBundle,
    artifact: ?struct {
        digest: [std.Build.Cache.bin_digest_len]u8,
        cache_hit: bool,
    },

    pub const empty: Result = .{ .file_system_inputs = "", .errors = .empty, .artifact = null };
};

/// Send the returned bytes before reusing the buffer. On WriteFailed discard
/// its contents and retry the same operation with a larger buffer.
pub const Session = struct {
    decoder: Decoder,
    phase: enum { initial, ready, pending },

    pub const empty: Session = .{ .decoder = .empty, .phase = .initial };

    pub fn handshake(s: *Session, config: Server.Message.Config, buf: []u8) ![]const u8 {
        if (s.decoder.closed) return error.Closed;
        if (s.phase != .initial) return error.InvalidOrder;
        var writer = Io.Writer.fixed(buf);
        var server: Server = .{ .in = undefined, .out = &writer };
        try server.serveStringMessage(.zig_version, "0.17.1");
        try server.serveConfig(config);
        s.phase = .ready;
        return writer.buffered();
    }

    /// Maker can pipeline exit behind update. Leave it in input until the
    /// update's terminating error bundle has been produced.
    pub fn next(s: *Session, input: *[]const u8) !?Request {
        if (s.decoder.closed) return error.Closed;
        if (s.phase != .ready) return error.InvalidOrder;
        const request = try s.decoder.next(input) orelse return null;
        if (request == .update) s.phase = .pending;
        return request;
    }

    pub fn respond(s: *Session, result: Result, buf: []u8) ![]const u8 {
        if (s.decoder.closed) return error.Closed;
        if (s.phase != .pending) return error.InvalidOrder;
        const errors = result.errors;
        try checkLengths(result.file_system_inputs.len, errors.extra.len, errors.string_bytes.len);
        var writer = Io.Writer.fixed(buf);
        var server: Server = .{ .in = undefined, .out = &writer };
        if (result.file_system_inputs.len != 0) {
            try server.serveStringMessage(.file_system_inputs, result.file_system_inputs);
        }
        if (errors.errorMessageCount() != 0) {
            try server.serveErrorBundle(.error_bundle, errors);
        } else {
            if (result.artifact) |a| try server.serveEmitDigest(&a.digest, .{ .flags = .{ .cache_hit = a.cache_hit } });
            try server.serveErrorBundle(.error_bundle, .empty);
        }
        s.phase = .ready;
        return writer.buffered();
    }

    /// Only an explicit exit ends the session successfully. Zig reads another
    /// complete header after every reply, even when no bytes are buffered.
    pub fn finish(s: *Session) !void {
        s.decoder.finish() catch |err| switch (err) {
            error.Closed => return error.Closed,
            error.TruncatedHeader => return error.EndOfStream,
        };
        if (s.phase != .ready) return error.InvalidOrder;
        return error.EndOfStream;
    }
};

// Server narrows body lengths to u32. Check before writing even the first frame.
fn checkLengths(inputs: usize, words: usize, strings: usize) error{FrameTooLarge}!void {
    const max = std.math.maxInt(u32);
    if (inputs > max or @sizeOf(Server.Message.ErrorBundle) + 4 * @as(u128, words) + strings > max) return error.FrameTooLarge;
}

const testing = std.testing;
const update = "\x01\x00\x00\x00\x00\x00\x00\x00";
const exit = "\x00\x00\x00\x00\x00\x00\x00\x00";

const object: Server.Message.Config = .{ .flags = .{
    .output_mode = .Obj,
    .link_mode = .static,
    .link_libc = false,
    .link_libcpp = false,
    .link_libunwind = false,
    .pie = false,
} };

test "fragmented watch updates and pipelined exit match Zig's compile frames" {
    // zig 0.17.1 build-obj -O Debug -fno-emit-bin --listen=- (warm cache),
    // replacing the machine-specific input list with two short paths.
    const hello = "\x00\x00\x00\x00\x06\x00\x00\x000.17.1" ++ "\x0d\x00\x00\x00\x01\x00\x00\x00\x02";
    const paths = "\x01a.zig\x00\x02b.zig";
    const digest = "\xe2\xb0\xa7\xfc\x37\x78\x88\xc8\x9f\x59\xea\x19\xca\x3b\xde\x40";
    const done = "\x01\x00\x00\x00\x08\x00\x00\x00" ++ exit;
    const success = "\x06\x00\x00\x00\x0d\x00\x00\x00" ++ paths ++
        "\x02\x00\x00\x00\x11\x00\x00\x00\x01" ++ digest ++ done;
    const result: Result = .{ .file_system_inputs = paths, .errors = .empty, .artifact = .{ .digest = digest.*, .cache_hit = true } };
    var s: Session = .empty;
    var buf: [success.len]u8 = undefined;
    try testing.expectError(error.WriteFailed, s.handshake(object, buf[0 .. hello.len - 1]));
    try testing.expectEqualStrings(hello, try s.handshake(object, buf[0..hello.len]));
    const stream = update ++ update ++ exit;
    var input: []const u8 = stream[0..3];
    try testing.expectEqual(null, try s.next(&input));
    input = stream[3..];
    try testing.expectEqual(Request.update, try s.next(&input));
    try testing.expectError(error.InvalidOrder, s.next(&input));
    try testing.expectEqualStrings(update ++ exit, input);
    for (0..buf.len) |len| try testing.expectError(error.WriteFailed, s.respond(result, buf[0..len]));
    try testing.expectEqualStrings(success, try s.respond(result, &buf));
    try testing.expectEqual(Request.update, try s.next(&input));
    try testing.expectEqualStrings(done, try s.respond(.empty, &buf));
    try testing.expectEqual(Request.exit, try s.next(&input));
    try testing.expectError(error.Closed, s.next(&input));
    try testing.expectError(error.Closed, s.respond(.empty, &buf));
}

test "Maker can read a failed update without a stale digest or a second bundle" {
    var wip = try std.zig.ErrorBundle.Wip.init(testing.allocator);
    defer wip.deinit();
    try wip.addRootErrorMessage(.{ .msg = try wip.addString("bad type") });
    var errors = try wip.toOwnedBundle("");
    defer errors.deinit(testing.allocator);
    var s: Session = .empty;
    var buf: [128]u8 = undefined;
    _ = try s.handshake(object, &buf);
    var input: []const u8 = update ++ update;
    try testing.expectEqual(Request.update, try s.next(&input));
    const bytes = try s.respond(.{
        .file_system_inputs = "",
        .errors = errors,
        .artifact = .{ .digest = @splat(42), .cache_hit = false },
    }, &buf);
    var reader = Io.Reader.fixed(bytes);
    const client: std.zig.Client = .{ .in = &reader, .out = undefined };
    const hdr = try client.receiveMessage();
    try testing.expectEqual(Server.Message.Tag.error_bundle, hdr.tag);
    var decoded = try Server.allocErrorBundle(testing.allocator, try reader.take(hdr.bytes_len));
    defer decoded.deinit(testing.allocator);
    try testing.expectEqualSlices(u32, errors.extra, decoded.extra);
    try testing.expectEqualStrings(errors.string_bytes, decoded.string_bytes);
    try testing.expectEqual(0, reader.bufferedLen());

    // A queued retry still gets its complete reply before the server sees EOF.
    try testing.expectEqual(Request.update, try s.next(&input));
    const recovered = try s.respond(.{
        .file_system_inputs = "\x01a.zig",
        .errors = .empty,
        .artifact = .{ .digest = "0123456789abcdef".*, .cache_hit = false },
    }, &buf);
    try testing.expectEqualStrings("\x06\x00\x00\x00\x06\x00\x00\x00\x01a.zig" ++
        "\x02\x00\x00\x00\x11\x00\x00\x00\x000123456789abcdef" ++
        "\x01\x00\x00\x00\x08\x00\x00\x00" ++ exit, recovered);
    try testing.expectError(error.EndOfStream, s.finish());
}

test "out-of-order calls leave the request intact; EOF is terminal at every cut" {
    for (0..update.len + 1) |cut| {
        var s: Session = .empty;
        var buf: [32]u8 = undefined;
        var input: []const u8 = update[0..cut];
        try testing.expectError(error.InvalidOrder, s.next(&input));
        try testing.expectEqual(cut, input.len);
        _ = try s.handshake(object, &buf);
        try testing.expectError(error.InvalidOrder, s.handshake(object, &buf));
        try testing.expectError(error.InvalidOrder, s.respond(.empty, &buf));
        _ = try s.next(&input);
        // Zig 0.17.1 --listen=- requires an explicit exit, even between headers.
        try testing.expectError(if (cut == update.len) error.InvalidOrder else error.EndOfStream, s.finish());
        try testing.expectError(error.Closed, s.finish());
        try testing.expectError(error.Closed, s.next(&input));
        try testing.expectError(error.Closed, s.respond(.empty, &buf));
    }
}

test "frame bounds count bundle header, words and strings without overflow" {
    const max = std.math.maxInt(u32);
    try checkLengths(max, (max - 8) / 4, 3);
    try testing.expectError(error.FrameTooLarge, checkLengths(max + 1, 0, 0));
    try testing.expectError(error.FrameTooLarge, checkLengths(0, (max - 8) / 4, 4));
    try testing.expectError(error.FrameTooLarge, checkLengths(0, std.math.maxInt(usize), 1));
}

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
