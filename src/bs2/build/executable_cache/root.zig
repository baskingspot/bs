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
// One replaceable index and specialization per invocation, even across racing writers.
pub const edit_limit = 64 << 10;
pub const base_limit = max_size - edit_limit;
pub const cwd_prefix = @backingInt(std.zig.Server.Message.PathPrefix.cwd) + 1;

/// The manifest is scoped to this compiler binary. On hosts with hardware
/// AES, fold large inputs to 128 bits before feeding the ordered cache hash.
/// The fixed key is public: this is a fingerprint, not authentication.
pub fn hashContent(hash: *Cache.HashHelper, bytes: []const u8) void {
    if (!std.crypto.core.aes.has_hardware_support) return hash.addBytes(bytes);
    var digest: Digest = undefined;
    std.crypto.auth.aegis.Aegis128LMac_128.create(&digest, bytes, &@splat(0));
    hash.addBytes(&digest);
}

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
        hashContent(&hash, bytes);
        return hash.peekBin();
    }

    pub fn remaining(inputs: []const u8) usize {
        return (base_limit - header) -| inputs.len;
    }

    /// The driver keeps these bytes immutable in its revision arena. A group
    /// hit can return that exact slice, even when the index has changed.
    pub const Verified = struct {
        original: []const u8,
        bytes: []const u8,
        patch: []const u8 = &.{},
        digest: Digest,
        base: Digest,
    };

    fn reused(e: Entry, previous: ?Verified) ?Verified {
        const old = previous orelse return null;
        if (old.original.ptr != e.declarations.ptr or old.original.len != e.declarations.len) return null;
        return old;
    }

    // A specialization changes length fields at the front and inserts or
    // replaces one run in the middle. Compare whole blocks so the cache
    // doesn't need to understand the session's declaration format.
    const block = 1024;
    const prefix = 32;
    const metadata = 8 + prefix;

    fn makePatch(e: Entry, arena: std.mem.Allocator, old: Verified, budget: usize) !?[]const u8 {
        const next = e.declarations;
        if (next.ptr == old.bytes.ptr and next.len == old.bytes.len) return old.patch;
        const raw = old.original;
        const common = @min(raw.len, next.len);
        if (common < prefix or budget < metadata) return null;
        var start: usize = prefix;
        while (start + block <= common and std.mem.eql(u8, raw[start..][0..block], next[start..][0..block])) start += block;
        var tail: usize = 0;
        while (tail + block <= common - start and std.mem.eql(u8, raw[raw.len - tail - block ..][0..block], next[next.len - tail - block ..][0..block])) tail += block;
        const changed = next[start .. next.len - tail];
        if (changed.len > budget - metadata or metadata + changed.len >= next.len) return null;
        const patch = try arena.alloc(u8, metadata + changed.len);
        std.mem.writeInt(u32, patch[0..4], @intCast(start), .little);
        std.mem.writeInt(u32, patch[4..8], @intCast(tail), .little);
        @memcpy(patch[8..metadata], next[0..prefix]);
        @memcpy(patch[metadata..], changed);
        return patch;
    }

    pub fn encodeEdit(e: Entry, arena: std.mem.Allocator, previous: ?Verified) !?[]u8 {
        const old = previous orelse return null;
        if (e.inputs.len > edit_limit - header or e.declarations.len == 0 or e.declarations.len > remaining(e.inputs)) return null;
        const budget = edit_limit - header - e.inputs.len;
        const patch = try e.makePatch(arena, old, budget) orelse return null;
        if (patch.len > budget) return null;
        var edit = e;
        edit.declarations = patch;
        const index = try edit.encodeIndex(arena, &old.base, null);
        if (patch.len == 0) return index;
        const bytes = try std.mem.concat(arena, u8, &.{ index, patch });
        return bytes;
    }

    pub fn encodeIndex(e: Entry, gpa: std.mem.Allocator, path: []const u8, previous: ?Verified) ![]u8 {
        if (e.inputs.len > base_limit - header or e.declarations.len > remaining(e.inputs)) return error.RecordTooLarge;
        var count: [4]u8 = undefined;
        std.mem.writeInt(u32, &count, @intCast(e.inputs.len), .little);
        const payload = if (e.reused(previous)) |old| old.digest else payloadDigest(e.declarations);
        const sum = e.checksum(path, header + e.inputs.len + e.declarations.len, payload);
        return std.mem.concat(gpa, u8, &.{ &e.output, &e.sources, &e.first, &sum, &payload, &count, &.{@intFromBool(e.uses_library)}, e.inputs });
    }

    pub fn indexSize(bytes: *const [header]u8, total: usize) ?usize {
        if (total <= header or total > base_limit or bytes[header - 1] > 1) return null;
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

    fn editKey(index: *const [header]u8, len: usize) Digest {
        var hash: Cache.HashHelper = .{};
        hash.add(index[3 * size ..][0..size].*);
        hash.add(len);
        return hash.peekBin();
    }

    /// An edit is keyed by the checked base checksum instead of the path.
    /// A late writer for a different base can at worst lose an image hit.
    pub fn decodeEdit(base: *const [header]u8, bytes: []const u8, payload_len: usize) ?Edit {
        if (bytes.len < header or bytes.len > edit_limit) return null;
        const key = editKey(base, payload_len);
        const entry = decode(&key, bytes) orelse return null;
        const patch = entry.declarations;
        var edit: Edit = .{ .entry = entry, .patch = patch, .base = key };
        edit.entry.declarations = &.{};
        const limit = remaining(entry.inputs);
        if (patch.len == 0) return if (payload_len <= limit) edit else null;
        if (patch.len < metadata) return null;
        edit.start = std.mem.readInt(u32, patch[0..4], .little);
        edit.tail = std.mem.readInt(u32, patch[4..8], .little);
        if (edit.start < prefix or edit.start > payload_len or edit.tail > payload_len - edit.start) return null;
        if (edit.start + edit.tail + (patch.len - metadata) > limit) return null;
        return edit;
    }

    pub const Edit = struct {
        entry: Entry,
        patch: []const u8,
        base: Digest,
        start: usize = 0,
        tail: usize = 0,

        /// Always splice into the verified original, never a previous edit.
        pub fn apply(edit: Edit, arena: std.mem.Allocator, old: Verified) !Verified {
            if (!std.mem.eql(u8, &edit.base, &old.base)) return error.WrongBase;
            var result = old;
            result.patch = edit.patch;
            result.bytes = old.original;
            if (edit.patch.len == 0) return result;
            result.bytes = try std.mem.concat(arena, u8, &.{
                edit.patch[8..metadata], old.original[prefix..edit.start],
                edit.patch[metadata..],  old.original[old.original.len - edit.tail ..],
            });
            return result;
        }
    };

    /// Use the same header checked by decodeIndex, never a reopened file.
    pub fn verify(index: *const [header]u8, bytes: []const u8) ?Verified {
        const digest = payloadDigest(bytes);
        if (!std.mem.eql(u8, &digest, index[4 * size .. 5 * size])) return null;
        return .{ .original = bytes, .bytes = bytes, .digest = digest, .base = editKey(index, bytes.len) };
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
        const edit = try entry.encodeEdit(testing.allocator, old);
        defer if (edit) |data| testing.allocator.free(data);
        try testing.expectEqual(std.mem.eql(u8, bytes, "first"), edit != null);
        const next = try entry.encodeIndex(testing.allocator, "key", old);
        defer testing.allocator.free(next);
        const decoded = Entry.decodeIndex("key", next, next.len + bytes.len).?;
        try testing.expectEqual(entry.output, decoded.output);
        try testing.expect(Entry.verify(next[0..Entry.header], bytes) != null);
    }
}

test "a late edit only applies to its own base, even with identical declarations" {
    var entry: Entry = .{ .output = @splat(1), .sources = @splat(2), .first = @splat(3), .inputs = "\x01app", .declarations = "data" };
    const base = try entry.encodeIndex(testing.allocator, "path", null);
    defer testing.allocator.free(base);
    const old = Entry.verify(base[0..Entry.header], entry.declarations).?;
    entry.output = @splat(4);
    entry.inputs = "\x01app\x00\x01import";
    const edit = (try entry.encodeEdit(testing.allocator, old)).?;
    defer testing.allocator.free(edit);
    const other = try entry.encodeIndex(testing.allocator, "path", null);
    defer testing.allocator.free(other);
    try testing.expect(Entry.decodeEdit(other[0..Entry.header], edit, 4) == null);
    try testing.expect(Entry.decodeEdit(base[0..Entry.header], edit, 5) == null);
    for (edit, 0..) |*b, i| {
        try testing.expect(Entry.decodeEdit(base[0..Entry.header], edit[0..i], 4) == null);
        b.* ^= 1;
        try testing.expect(Entry.decodeEdit(base[0..Entry.header], edit, 4) == null);
        b.* ^= 1;
    }
    const decoded = Entry.decodeEdit(base[0..Entry.header], edit, 4).?.entry;
    try testing.expectEqual(entry.output, decoded.output);
    try testing.expectEqualStrings(entry.inputs, decoded.inputs);
    const paths: [edit_limit - Entry.header + 1]u8 = @splat('x');
    entry.inputs = &paths;
    try testing.expect(try entry.encodeEdit(testing.allocator, old) == null);
    entry.inputs = paths[1..];
    const full = (try entry.encodeEdit(testing.allocator, old)).?;
    defer testing.allocator.free(full);
    try testing.expectEqual(edit_limit, full.len);
    try testing.expectEqual(8 << 20, Entry.remaining(entry.inputs) + Entry.header + entry.inputs.len + edit_limit);
}

test "partial and full hits replace one edit against the original verified bytes" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const a = pool.allocator();
    const left: [4096]u8 = @splat('a');
    const right: [4096]u8 = @splat('b');
    const original = try std.mem.concat(a, u8, &.{ &@as([32]u8, @splat('h')), &left, "old", &right });
    var entry: Entry = .{ .output = @splat(1), .sources = @splat(2), .first = @splat(3), .inputs = "\x01app", .declarations = original };
    const base = (try entry.encodeIndex(a, "path", null))[0..Entry.header];
    const other = (try entry.encodeIndex(a, "elsewhere", null))[0..Entry.header];
    const raw = Entry.verify(base, original).?;
    var previous = raw;
    for ([_][]const u8{ "longer", "", "new" }, 0..) |middle, i| {
        entry.output[0] += 1;
        const expected = try std.mem.concat(a, u8, &.{ &@as([32]u8, @splat('x')), &left, middle, &right });
        entry.declarations = expected;
        const bytes = try entry.encodeEdit(a, previous) orelse return error.ExpectedPartialHit;
        try testing.expect(bytes.len < 512);
        try testing.expect(Entry.decodeEdit(other, bytes, original.len) == null);
        const edit = Entry.decodeEdit(base, bytes, original.len).?;
        try testing.expectError(error.WrongBase, edit.apply(a, Entry.verify(other, original).?));
        try testing.expectError(error.OutOfMemory, edit.apply(testing.failing_allocator, raw));
        previous = try edit.apply(a, raw);
        try testing.expectEqualSlices(u8, expected, previous.bytes);
        entry.declarations = previous.bytes;
        entry.output[0] += 1;
        const full = (try entry.encodeEdit(a, previous)).?;
        const replay = Entry.decodeEdit(base, full, original.len).?;
        try testing.expectEqual(entry.output, replay.entry.output);
        try testing.expectEqualSlices(u8, expected, (try replay.apply(a, raw)).bytes);
        if (i == 0) for (bytes, 0..) |*b, end| {
            try testing.expect(Entry.decodeEdit(base, bytes[0..end], original.len) == null);
            b.* ^= 1;
            try testing.expect(Entry.decodeEdit(base, bytes, original.len) == null);
            b.* ^= 1;
        };
    }
    // The watch list and patch share the same allowance, even if a full
    // hit reuses the patch and only the watch list grows.
    const paths: [edit_limit]u8 = @splat('a');
    const room = edit_limit - Entry.header - previous.patch.len;
    entry.inputs = paths[0..room];
    try testing.expectEqual(edit_limit, (try entry.encodeEdit(a, previous)).?.len);
    entry.inputs = paths[0 .. room + 1];
    try testing.expect(try entry.encodeEdit(a, previous) == null);
    entry.inputs = "\x01app";
    entry.declarations = try std.mem.concat(a, u8, &.{ &paths, original });
    try testing.expect(try entry.encodeEdit(a, previous) == null);
}

test "even a checksummed edit cannot copy outside its base" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const a = pool.allocator();
    const raw: [100]u8 = @splat(0);
    var entry: Entry = .{ .output = @splat(1), .sources = @splat(2), .first = @splat(3), .inputs = "\x01app", .declarations = &raw };
    const base = (try entry.encodeIndex(a, "path", null))[0..Entry.header];
    const old = Entry.verify(base, &raw).?;
    var patch: [Entry.metadata]u8 = @splat(0);
    entry.declarations = &patch;
    for ([_][2]u32{ .{ 31, 0 }, .{ 101, 0 }, .{ 40, 61 }, .{ 32, 0xffffffff } }) |bounds| {
        std.mem.writeInt(u32, patch[0..4], bounds[0], .little);
        std.mem.writeInt(u32, patch[4..8], bounds[1], .little);
        const index = try entry.encodeIndex(a, &old.base, null);
        const bytes = try std.mem.concat(a, u8, &.{ index, &patch });
        try testing.expect(Entry.decodeEdit(base, bytes, raw.len) == null);
    }
}
