//! Zig 0.17.1 non-fuzz test executable protocol. Startup embeds these frames
//! in the image. After greeting, accept any command, including run immediately
//! after a restart. Send started before calling the test, then its result.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

/// Compare a complete little-endian header as one word (tag, body length).
/// Only run_test has a body: a little-endian u32 index.
pub const exit = le(0) ++ le(0);
pub const query_test_metadata = le(4) ++ le(0);
pub const run_test = le(5) ++ le(4);

pub const greeting = le(0) ++ le(6) ++ "0.17.1".*;
pub const started = le(5) ++ le(0);
/// Copy to writable storage, patch the index at byte 8 and the returned
/// flags at byte 12 (status, error logs at bit 3, leaks at bit 33). Fuzz stays zero.
pub const result = le(4) ++ le(12) ++ le(0) ++ le(0) ++ le(0);

fn le(n: u32) [4]u8 {
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, n, .little);
    return bytes;
}

/// The caller owns the complete response. Tests supply only their display
/// names, in the same order as the startup dispatch table.
pub fn metadata(gpa: Allocator, tests: anytype) ![]u8 {
    const limit = std.math.maxInt(u32);
    if (tests.len > (limit - 9) / 8) return error.ImageTooLarge;
    const fixed = 8 + 8 * tests.len;
    var strings: usize = 1; // Offset zero means no expected panic.
    for (tests) |t| {
        if (t.name.len >= limit - fixed - strings) return error.ImageTooLarge;
        strings += t.name.len + 1;
    }

    const body = fixed + strings;
    const frame = try gpa.alloc(u8, 8 + body);
    frame[0..16].* = le(3) ++ le(@intCast(body)) ++ le(@intCast(strings)) ++ le(@intCast(tests.len));
    @memset(frame[16 + 4 * tests.len .. 8 + fixed + 1], 0);
    const table = frame[8 + fixed ..];
    var offset: usize = 1;
    for (tests, 0..) |t, i| {
        std.mem.writeInt(u32, frame[16 + 4 * i ..][0..4], @intCast(offset), .little);
        @memcpy(table[offset..][0..t.name.len], t.name);
        offset += t.name.len;
        table[offset] = 0;
        offset += 1;
    }
    return frame;
}

test "Zig Debug command and response headers" {
    try testing.expectEqualSlices(u8, "\x00\x00\x00\x00\x00\x00\x00\x00", &exit);
    try testing.expectEqualSlices(u8, "\x04\x00\x00\x00\x00\x00\x00\x00", &query_test_metadata);
    try testing.expectEqualSlices(u8, "\x05\x00\x00\x00\x04\x00\x00\x00", &run_test);
    try testing.expectEqualSlices(u8, "\x00\x00\x00\x00\x06\x00\x00\x000.17.1", &greeting);
    try testing.expectEqualSlices(u8, "\x05\x00\x00\x00\x00\x00\x00\x00", &started);
    try testing.expectEqualSlices(u8, "\x04\x00\x00\x00\x0c\x00\x00\x00" ++ @as([12]u8, @splat(0)), &result);
}

test "empty selection still has a null string; offsets count bytes from that null" {
    const Test = struct { name: []const u8 };
    const empty = try metadata(testing.allocator, &[_]Test{});
    defer testing.allocator.free(empty);
    const zeros: [8]u8 = @splat(0);
    try testing.expectEqualSlices(u8, "\x03\x00\x00\x00\x09\x00\x00\x00\x01" ++ zeros, empty);

    const tests = [_]Test{ .{ .name = "é" }, .{ .name = "b" } };
    const frame = try metadata(testing.allocator, &tests);
    defer testing.allocator.free(frame);
    try testing.expectEqualSlices(u8, "\x03\x00\x00\x00\x1e\x00\x00\x00" ++
        "\x06\x00\x00\x00\x02\x00\x00\x00\x01\x00\x00\x00\x04\x00\x00\x00" ++
        zeros ++ "\x00é\x00b\x00", frame);
}
