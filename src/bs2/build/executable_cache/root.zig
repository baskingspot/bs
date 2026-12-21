//! A successful executable can outlive its compiler session. The driver
//! checks the current source bytes and executable against these two digests.
//! Damage, a different invocation or an oversized record means a cache miss.

const std = @import("std");
const Cache = std.Build.Cache;
const Digest = Cache.BinDigest;
const testing = std.testing;

// Include the emitted code, line tables and discovery records. A small
// executable using std.process.Init already needs more than one MiB.
pub const max_size = 8 << 20;
pub const cwd_prefix = @backingInt(std.zig.Server.Message.PathPrefix.cwd) + 1;

pub const Invocation = struct {
    compiler: Digest,
    args: []const []const u8,
    cwd: []const u8,
    cpu: []const u8,
    abi: std.Target.Abi,
    linux_range: std.SemanticVersion.Range,

    pub fn key(inv: Invocation) Cache.HexDigest {
        var hash: Cache.HashHelper = .{};
        hash.add(inv.compiler);
        hash.addListOfBytes(inv.args);
        hash.addBytes(inv.cwd);
        hash.addBytes(inv.cpu);
        hash.add(inv.abi);
        hash.add(inv.linux_range.min);
        hash.add(inv.linux_range.max);
        return hash.final();
    }
};

pub const Entry = struct {
    output: Digest,
    sources: Digest,
    /// Checkpoint of sources after the first file, for early misses only.
    first: Digest,
    /// Only rediscover the library if this build actually read from it.
    uses_library: bool = false,
    /// Maker's NUL-separated watch list, borrowed from the encoded entry.
    inputs: []const u8,
    /// Independently keyed results for the next edit, even on an image miss.
    declarations: []const u8 = &.{},

    const size = Cache.bin_digest_len;
    pub const header = 5 * size + 4 + 1;

    fn checksum(e: Entry, path: []const u8, total: usize, payload: Digest) Digest {
        var hash: Cache.HashHelper = .{};
        hash.addBytes(path);
        hash.add(e.output);
        hash.add(e.sources);
        hash.add(e.first);
        hash.add(e.uses_library);
        hash.addBytes(e.inputs);
        hash.add(total);
        hash.add(payload);
        return hash.peekBin();
    }

    fn payloadDigest(bytes: []const u8) Digest {
        var hash: Cache.HashHelper = .{};
        hash.addBytes(bytes);
        return hash.peekBin();
    }

    pub fn remaining(inputs: []const u8) usize {
        return (max_size - header) -| inputs.len;
    }

    /// The driver keeps these bytes immutable in its revision arena. A group
    /// hit can return that exact slice, even when the index has changed.
    pub const Verified = struct { bytes: []const u8, digest: Digest };

    pub fn encodeIndex(e: Entry, gpa: std.mem.Allocator, path: []const u8, previous: ?Verified) ![]u8 {
        if (e.inputs.len > max_size - header or e.declarations.len > remaining(e.inputs)) return error.RecordTooLarge;
        var count: [4]u8 = undefined;
        std.mem.writeInt(u32, &count, @intCast(e.inputs.len), .little);
        const payload = reuse: {
            if (previous) |old| {
                if (old.bytes.ptr == e.declarations.ptr and old.bytes.len == e.declarations.len) break :reuse old.digest;
            }
            break :reuse payloadDigest(e.declarations);
        };
        const sum = e.checksum(path, header + e.inputs.len + e.declarations.len, payload);
        return std.mem.concat(gpa, u8, &.{ &e.output, &e.sources, &e.first, &sum, &payload, &count, &.{@intFromBool(e.uses_library)}, e.inputs });
    }

    pub fn indexSize(bytes: *const [header]u8, total: usize) ?usize {
        if (total <= header or total > max_size or bytes[header - 1] > 1) return null;
        const count = std.mem.readInt(u32, bytes[5 * size ..][0..4], .little);
        if (count > total - header) return null;
        return header + count;
    }

    /// The image depends only on this prefix. Never expose declarations
    /// until verify has also checked their bytes against the bound digest.
    pub fn decodeIndex(path: []const u8, bytes: []const u8, total: usize) ?Entry {
        if (bytes.len < header or bytes.len != (indexSize(bytes[0..header], total) orelse return null)) return null;
        const entry: Entry = .{
            .output = bytes[0..size].*,
            .sources = bytes[size..][0..size].*,
            .first = bytes[2 * size ..][0..size].*,
            .uses_library = bytes[header - 1] == 1,
            .inputs = bytes[header..],
        };
        const sum = entry.checksum(path, total, bytes[4 * size ..][0..size].*);
        if (!std.mem.eql(u8, &sum, bytes[3 * size .. 4 * size])) return null;
        var paths = std.mem.splitScalar(u8, entry.inputs, 0);
        while (paths.next()) |input| {
            if (input.len < 2 or input[0] != cwd_prefix) return null;
        }
        return entry;
    }

    /// Use the same header checked by decodeIndex, never a reopened file.
    pub fn verify(index: *const [header]u8, bytes: []const u8) ?Verified {
        const digest = payloadDigest(bytes);
        if (!std.mem.eql(u8, &digest, index[4 * size .. 5 * size])) return null;
        return .{ .bytes = bytes, .digest = digest };
    }

    fn decode(path: []const u8, bytes: []const u8) ?Entry {
        if (bytes.len < header) return null;
        const end = indexSize(bytes[0..header], bytes.len) orelse return null;
        var entry = decodeIndex(path, bytes[0..end], bytes.len) orelse return null;
        entry.declarations = (verify(bytes[0..header], bytes[end..]) orelse return null).bytes;
        return entry;
    }
};

test "each resolved input and argument boundary contributes to the invocation" {
    const inv: Invocation = .{
        .compiler = @splat(1),
        .args = &.{ "build-exe", "a", "bc" },
        .cwd = "/work",
        .cpu = "x86_64",
        .abi = .musl,
        .linux_range = .{
            .min = .{ .major = 5, .minor = 4, .patch = 0 },
            .max = .{ .major = 6, .minor = 1, .patch = 2 },
        },
    };
    var keys: [8]Cache.HexDigest = undefined;
    for (&keys, 0..) |*key, i| {
        var changed = inv;
        switch (i) {
            0 => {},
            1 => changed.compiler[0] += 1,
            2 => changed.args = &.{ "build-exe", "ab", "c" },
            3 => changed.cwd = "/elsewhere",
            4 => changed.cpu = "x86_64_v2",
            5 => changed.abi = .gnu,
            6 => changed.linux_range.min.minor += 1,
            7 => changed.linux_range.max.patch += 1,
            else => unreachable,
        }
        key.* = changed.key();
        for (keys[0..i]) |other| try testing.expect(!std.mem.eql(u8, key, &other));
    }
}

test "a manifest belongs to one invocation and rejects truncation and damaged fields" {
    const entry: Entry = .{ .output = @splat(42), .sources = @splat(7), .first = @splat(8), .inputs = "\x01app.zig\x00\x01src/two words.zig", .declarations = "\x00\x01other.zig\xff" };
    const index = try entry.encodeIndex(testing.allocator, "one", null);
    defer testing.allocator.free(index);
    const bytes = try std.mem.concat(testing.allocator, u8, &.{ index, entry.declarations });
    defer testing.allocator.free(bytes);
    try testing.expectEqualDeep(entry, Entry.decode("one", bytes).?);
    try testing.expect(Entry.decode("two", bytes) == null);
    for (bytes, 0..) |*b, i| {
        try testing.expect(Entry.decode("one", bytes[0..i]) == null);
        b.* ^= 1;
        try testing.expect(Entry.decode("one", bytes) == null);
        b.* ^= 1;
    }
    for ([_][]const u8{ "", "\x01", "\x02other", "\x01first\x00", "\x01first\x00\x00\x01second" }) |paths| {
        var invalid = entry;
        invalid.inputs = paths;
        const encoded = try invalid.encodeIndex(testing.allocator, "one", null);
        defer testing.allocator.free(encoded);
        try testing.expect(Entry.decodeIndex("one", encoded, encoded.len + invalid.declarations.len) == null);
    }
}

test "only the complete verified slice can keep its digest across an edit" {
    var entry: Entry = .{ .output = @splat(1), .sources = @splat(2), .first = @splat(3), .inputs = "\x01app.zig", .declarations = "first" };
    const index = try entry.encodeIndex(testing.allocator, "key", null);
    defer testing.allocator.free(index);
    const old = Entry.verify(index[0..Entry.header], entry.declarations).?;
    entry.output = @splat(4);
    for ([_][]const u8{ old.bytes, old.bytes[0..4], "other", "" }) |bytes| {
        entry.declarations = bytes;
        const next = try entry.encodeIndex(testing.allocator, "key", old);
        defer testing.allocator.free(next);
        const decoded = Entry.decodeIndex("key", next, next.len + bytes.len).?;
        try testing.expectEqual(entry.output, decoded.output);
        try testing.expect(Entry.verify(next[0..Entry.header], bytes) != null);
    }
}
