//! A manifest fixes the compiler, invocation and target. A leaf depends on
//! its file, symbol and declaration. Other results carry a replay transcript.
//! The caller verifies the manifest checksum before passing its bytes here.

const std = @import("std");
const Cache = std.Build.Cache;
const Io = std.Io;
const testing = std.testing;

const Row = @import("atom").Atom.Row;

pub const Index = std.AutoHashMapUnmanaged(Cache.BinDigest, Entry);

pub fn key(file: []const u8, symbol: []const u8, source: []const u8) Cache.BinDigest {
    var hash: Cache.HashHelper = .{};
    hash.addBytes(file);
    hash.addBytes(symbol);
    hash.addBytes(source);
    return hash.peekBin();
}

pub const Entry = struct {
    code: []const u8,
    rows: []const Row,
    undefined_rip: ?usize,
    panic_use: u3,
    transcript: []const u8 = &.{},

    /// Skip a large entry without taking space away from subsequent ones.
    pub fn append(entry: Entry, out: *Io.Writer.Allocating, limit: usize, id: Cache.BinDigest) !void {
        const header = Cache.bin_digest_len + 13 + @as(usize, if (entry.transcript.len == 0) 0 else 4);
        const remaining = limit - out.written().len;
        if (remaining < header or entry.transcript.len > remaining - header) return;
        const space = remaining - header - entry.transcript.len;
        if (entry.code.len > space or entry.rows.len > (space - entry.code.len) / 8) return;
        const w = &out.writer;
        try w.writeAll(&id);
        try w.writeInt(u32, @intCast(entry.code.len), .little);
        try w.writeInt(u32, @intCast(entry.rows.len), .little);
        try w.writeInt(u32, @intCast(entry.undefined_rip orelse entry.code.len), .little);
        try w.writeByte(entry.panic_use | @as(u8, if (entry.transcript.len == 0) 0 else 8));
        if (entry.transcript.len != 0) {
            try w.writeInt(u32, @intCast(entry.transcript.len), .little);
            try w.writeAll(entry.transcript);
        }
        try w.writeAll(entry.code);
        for (entry.rows) |row| {
            try w.writeInt(u32, @intCast(row.offset), .little);
            try w.writeInt(u32, row.line_delta, .little);
        }
    }
};

/// The index and rows live in the attempt arena. Code borrows the manifest
/// until the attempt copies a hit. Discard the whole index on a bad record.
pub fn decode(arena: std.mem.Allocator, bytes: []const u8) !Index {
    var result: Index = .empty;
    var r = Io.Reader.fixed(bytes);
    const header = Cache.bin_digest_len + 13;
    while (r.bufferedLen() != 0) {
        if (r.bufferedLen() < header) return error.InvalidRecord;
        const id = (try r.takeArray(Cache.bin_digest_len)).*;
        const len = try r.takeInt(u32, .little);
        const count = try r.takeInt(u32, .little);
        const end = try r.takeInt(u32, .little);
        const flags = try r.takeByte();
        if (flags > 15) return error.InvalidRecord;
        const transcript = if (flags & 8 != 0) blk: {
            if (r.bufferedLen() < 4) return error.InvalidRecord;
            const n = try r.takeInt(u32, .little);
            if (n == 0 or n > r.bufferedLen()) return error.InvalidRecord;
            break :blk try r.take(n);
        } else &.{};
        if (len == 0 or end > len or len > r.bufferedLen() or count > (r.bufferedLen() - len) / 8) return error.InvalidRecord;
        const code = try r.take(len);
        const rows = try arena.alloc(Row, count);
        var previous: u32 = 0;
        for (rows) |*row| {
            const offset = try r.takeInt(u32, .little);
            if (offset <= previous or offset >= len) return error.InvalidRecord;
            row.* = .{ .offset = offset, .line_delta = try r.takeInt(u32, .little) };
            previous = offset;
        }
        const slot = try result.getOrPut(arena, id);
        if (slot.found_existing) return error.InvalidRecord;
        slot.value_ptr.* = .{ .code = code, .rows = rows, .undefined_rip = if (end == len) null else end, .panic_use = @truncate(flags), .transcript = transcript };
    }
    return result;
}

test "leaf keys distinguish owners and declarations and fit within the manifest budget" {
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const value: Entry = .{ .code = "abcd", .rows = &.{.{ .offset = 3, .line_delta = 9 }}, .undefined_rip = 2, .panic_use = 5 };
    const id = key("a", "bc", "def");
    const size = Cache.bin_digest_len + 25;
    try value.append(&out, size - 1, id);
    try testing.expectEqual(0, out.written().len);
    try value.append(&out, size, id);
    try testing.expectEqual(size, out.written().len);
    try testing.expectEqualSlices(u8, "\x04\x00\x00\x00\x01\x00\x00\x00\x02\x00\x00\x00\x05abcd\x03\x00\x00\x00\x09\x00\x00\x00", out.written()[id.len..]);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const index = try decode(arena.allocator(), out.written());
    try testing.expectEqualDeep(value, index.get(id).?);
    try testing.expect(!index.contains(key("ab", "c", "def")));
    try testing.expect(!index.contains(key("a", "bc", "deg")));
    for (1..size) |n| try testing.expectError(error.InvalidRecord, decode(testing.failing_allocator, out.written()[0..n]));
    try value.append(&out, 2 * size, id);
    try testing.expectError(error.InvalidRecord, decode(arena.allocator(), out.written()));
}

test "a replay record owns its entire budget or yields it to the next declaration" {
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const value: Entry = .{ .code = "abc", .rows = &.{}, .undefined_rip = null, .panic_use = 7, .transcript = "trace" };
    const id = key("one", "two", "three");
    const size = Cache.bin_digest_len + 13 + 4 + 5 + 3;
    try value.append(&out, size - 1, id);
    try testing.expectEqual(0, out.written().len);
    try value.append(&out, size, id);
    try testing.expectEqual(size, out.written().len);
    for (1..size) |n| try testing.expectError(error.InvalidRecord, decode(testing.failing_allocator, out.written()[0..n]));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const index = try decode(arena.allocator(), out.written());
    try testing.expectEqualDeep(value, index.get(id).?);
}
