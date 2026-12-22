//! Positions refer to one immutable file revision. The caller keeps spans
//! and indexes paired with that revision across edits.

const std = @import("std");
const print = std.debug.print;
const Allocator = std.mem.Allocator;
const testing = std.testing;

/// A content fingerprint scoped to one compiler binary. With hardware AES,
/// fold large files to a fixed size before updating the ordered cache hash.
/// The fixed key is public: this is not authentication.
pub fn hashContent(hash: *std.Build.Cache.HashHelper, bytes: []const u8) void {
    if (!std.crypto.core.aes.has_hardware_support) return hash.addBytes(bytes);
    var digest: std.Build.Cache.BinDigest = undefined;
    std.crypto.auth.aegis.Aegis128LMac_128.create(&digest, bytes, &@splat(0));
    hash.addBytes(&digest);
}

/// Both slices borrow caller storage. Keep it unchanged while in use.
pub const Source = struct {
    path: []const u8,
    bytes: [:0]const u8,

    /// The result borrows the same bytes. Empty spans at EOF are valid.
    pub fn slice(source: Source, span: Span) ?[]const u8 {
        if (span.start > span.end or span.end > source.bytes.len) return null;
        return source.bytes[span.start..span.end];
    }
};

/// Zero-based byte offsets, end exclusive.
pub const Span = struct { start: u32, end: u32 };

/// One-based line and byte column, including at EOF.
pub const Location = struct { line: u32, column: u32 };

/// Owns only the LF offsets (four bytes each). Queries never read the source.
pub const LineIndex = struct {
    len: u32,
    newlines: []const u32,

    fn checkedLen(len: usize) !u32 {
        // Leave room for EOF on a single line or after all newlines.
        if (len >= std.math.maxInt(u32)) return error.SourceTooLarge;
        return @intCast(len);
    }

    pub fn init(gpa: Allocator, bytes: []const u8) !LineIndex {
        const len = try checkedLen(bytes.len);
        var count: usize = 0;
        for (bytes) |b| count += @intFromBool(b == '\n');
        const newlines = try gpa.alloc(u32, count);
        var n: usize = 0;
        for (bytes, 0..) |b, i| {
            if (b != '\n') continue;
            newlines[n] = @intCast(i);
            n += 1;
        }
        return .{ .len = len, .newlines = newlines };
    }

    pub fn deinit(index: *LineIndex, gpa: Allocator) void {
        gpa.free(index.newlines);
        index.* = undefined;
    }

    fn before(offset: u32, lf: u32) bool {
        return lf < offset;
    }

    /// LF belongs to the preceding line. CR, tabs and UTF-8 bytes each
    /// count as one byte. Only offsets beyond EOF are invalid.
    pub fn location(index: LineIndex, offset: u32) ?Location {
        if (offset > index.len) return null;
        const n = std.sort.partitionPoint(u32, index.newlines, offset, before);
        return .{
            .line = @intCast(n + 1),
            .column = if (n == 0) offset + 1 else offset - index.newlines[n - 1],
        };
    }
};

test "spans borrow exactly the selected bytes, excluding the sentinel" {
    const source: Source = .{ .path = "root.zig", .bytes = "a\x00bc" };
    const part = source.slice(.{ .start = 1, .end = 3 }).?;
    try testing.expect(part.ptr == source.bytes.ptr + 1);
    try testing.expectEqualStrings("\x00b", part);
    try testing.expectEqualStrings("", source.slice(.{ .start = 4, .end = 4 }).?);
    try testing.expectEqual(null, source.slice(.{ .start = 2, .end = 1 }));
    try testing.expectEqual(null, source.slice(.{ .start = 4, .end = 5 }));
}

test "CRLF, consecutive newlines and trailing EOF" {
    var index = try LineIndex.init(testing.allocator, "é\t\r\n\n");
    defer index.deinit(testing.allocator);
    try testing.expectEqual(Location{ .line = 1, .column = 5 }, index.location(4).?);
    try testing.expectEqual(Location{ .line = 2, .column = 1 }, index.location(5).?);
    try testing.expectEqual(Location{ .line = 3, .column = 1 }, index.location(6).?);
    try testing.expectEqual(null, index.location(7));
}

test "index limits leave room for one-based EOF" {
    const max = std.math.maxInt(u32);
    const index: LineIndex = .{ .len = try LineIndex.checkedLen(max - 1), .newlines = &.{} };
    try testing.expectEqual(max, index.location(max - 1).?.column);
    try testing.expectEqual(null, index.location(max));
    try testing.expectError(error.SourceTooLarge, LineIndex.checkedLen(max));
    try testing.expectError(error.OutOfMemory, LineIndex.init(testing.failing_allocator, "\n"));
}

test "generated files agree with Zig's linear scan at every byte and EOF" {
    const seed = 0xb52;
    var rng: std.Random.DefaultPrng = .init(seed);
    const random = rng.random();
    var buf: [256]u8 = undefined;
    for (0..buf.len + 1) |len| {
        const bytes = buf[0..len];
        for (bytes) |*b| b.* = "a\n\r\n\t\x00\xffz"[random.int(u3)];
        var index = try LineIndex.init(testing.allocator, bytes);
        defer index.deinit(testing.allocator);
        for (0..len + 1) |i| {
            const offset = len - i;
            errdefer print("seed {x}, len {d}, offset {d}\n", .{ seed, len, offset });
            const expected = std.zig.findLineColumn(bytes, offset);
            const actual = index.location(@intCast(offset)).?;
            try testing.expectEqual(expected.line + 1, actual.line);
            try testing.expectEqual(expected.column + 1, actual.column);
        }
    }
}
