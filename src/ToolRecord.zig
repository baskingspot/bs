//! The records of outputs bs makes with upstream's tools (translate-c's
//! Zig files, Clang's objects): `<local cache>/bs/tc/<key>` lists every
//! file the tool read (from its `-MD` depfile) with its stat and content
//! hash, the files that must not exist because the tool would have read
//! them instead (`CInclude.zig`), and the output's hash; the output is
//! `<local cache>/o/<key>/`.
//! The key covers the tool, its arguments and the source path, not the
//! files' contents, so the output keeps its path across header edits, and
//! a build whose files all stat as recorded runs nothing (docs/
//! architecture.md, "C interop"). The cache's trimming counts a record and
//! its output directory as one entry, by the record's mtime.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const cache = @import("cache.zig");
const CInclude = @import("CInclude.zig");

/// A record: `Header`, `n` `Entry`s, then the paths.
const record_magic = "ZAPTC004".*;
const Header = extern struct {
    magic: [8]u8 = record_magic,
    output_hash: cache.Hash,
    n: u32,
    paths_len: u32,
};
const Entry = extern struct {
    inode: u64,
    size: u64,
    /// Nanoseconds, or `racy_ctime` when the file was too new to trust.
    ctime: i64,
    path_len: u32,
    _pad: u32 = 0,
    hash: cache.Hash,

    /// A file changed within the timestamp granularity of its last read
    /// could change again without changing its ctime, so it is recorded
    /// with this ctime and rehashed by the next build (Frontend's rule).
    const racy_ctime = std.math.minInt(i64);
    /// The ctime of a file that must not exist.
    const missing_ctime = racy_ctime + 1;
    const racy_window_ns = 2 * std.time.ns_per_s;

    fn matches(e: Entry, st: Io.File.Stat) bool {
        return e.ctime != racy_ctime and e.inode == st.inode and e.size == st.size and e.ctime == st.ctime.toNanoseconds();
    }

    /// A changed timestamp alone need not start Clang. After a content
    /// hit, the new stamp is trusted only outside this build's racy window.
    fn refresh(e: *Entry, st: Io.File.Stat, bytes: []const u8, start_ns: i96) bool {
        if (bytes.len != st.size or cache.hash(0, bytes) != e.hash) return false;
        e.* = entry(st, e.hash, e.path_len, start_ns);
        return true;
    }
};

fn entry(st: Io.File.Stat, hash: cache.Hash, path_len: usize, start_ns: i96) Entry {
    const ctime: i64 = @intCast(st.ctime.toNanoseconds());
    return .{
        .inode = @intCast(st.inode),
        .size = st.size,
        .ctime = if (ctime >= start_ns - Entry.racy_window_ns) Entry.racy_ctime else ctime,
        .path_len = @intCast(path_len),
        .hash = hash,
    };
}

/// A record's key: the tool that makes the output (`tool_id`: upstream
/// zig's identity for Clang, the binary's content hash for translate-c),
/// the working directory, the zig lib directory and the arguments, which
/// end with the source. Not bs's identity: bs only chooses the
/// arguments, and everything else the tool reads is a recorded file,
/// checked by content.
pub fn key(gpa: Allocator, io: Io, kind: []const u8, tool_id: []const u8, lib: []const u8, args: []const []const u8) !cache.Hash {
    var id: std.ArrayList(u8) = .empty;
    defer id.deinit(gpa);
    const cwd = try std.process.currentPathAlloc(io, gpa);
    defer gpa.free(cwd);
    try id.print(gpa, "{s}\x00{s}\x00{s}\x00{s}\x00", .{ kind, tool_id, cwd, lib });
    for (args) |a| try id.print(gpa, "{s}\x00", .{a});
    return cache.hash(4, id.items);
}

/// Goes before the path of a file that must not exist, in the lists of
/// files that records and builds hand on. Such a file is an input: `build
/// --watch` waits for it to appear.
pub const missing_mark = 1;

pub const Check = union(enum) {
    /// The recorded files, zero-separated, some with `missing_mark`.
    hit: []const u8,
    /// The output's recorded hash.
    miss: cache.Hash,
};

/// The stats of files that `check` already read in this build, by path,
/// null for one that does not exist, for records that share headers:
/// SDL3's 473 sources read 190k headers, a few thousand distinct.
pub const Stats = std.StringHashMapUnmanaged(?Io.File.Stat);

/// Compares the record's files with the file system: a hit when every
/// file stats as recorded or, rehashed, has the recorded contents (the
/// record then takes the new stats). Null without a usable record.
/// `stats` keeps what it stats for later checks, in `stats_gpa`.
pub fn check(arena: Allocator, stats_gpa: Allocator, io: Io, record_path: []const u8, out_path: []const u8, start_ns: i96, stats: ?*Stats) !?Check {
    const cwd = Io.Dir.cwd();
    const rec = cwd.readFileAlloc(io, record_path, arena, .limited(64 << 20)) catch return null;
    if (rec.len < @sizeOf(Header)) return null;
    const header = std.mem.bytesToValue(Header, rec[0..@sizeOf(Header)]);
    const entries_end = @sizeOf(Header) + @as(usize, header.n) * @sizeOf(Entry);
    if (!std.mem.eql(u8, &header.magic, &record_magic) or rec.len != entries_end + header.paths_len) return null;
    const entries = try arena.alloc(Entry, header.n);
    @memcpy(std.mem.sliceAsBytes(entries), rec[@sizeOf(Header)..entries_end]);
    const paths = rec[entries_end..];
    _ = cwd.statFile(io, out_path, .{}) catch return .{ .miss = header.output_hash };
    var inputs: std.ArrayList(u8) = .empty;
    var changed = false;
    var at: usize = 0;
    for (entries) |*e| {
        const p = paths[at..][0..e.path_len];
        at += e.path_len;
        const must_miss = e.ctime == Entry.missing_ctime;
        if (inputs.items.len != 0) try inputs.append(arena, 0);
        if (must_miss) try inputs.append(arena, missing_mark);
        try inputs.appendSlice(arena, p);
        if (stats != null or must_miss) {
            const st = if (stats) |m| known: {
                const gop = try m.getOrPut(stats_gpa, p);
                if (!gop.found_existing) {
                    gop.key_ptr.* = try stats_gpa.dupe(u8, p);
                    gop.value_ptr.* = cwd.statFile(io, p, .{}) catch null;
                }
                break :known gop.value_ptr.*;
            } else cwd.statFile(io, p, .{}) catch null;
            if ((st == null) != must_miss) return .{ .miss = header.output_hash };
            if (must_miss or e.matches(st.?)) continue;
        }
        const f = cwd.openFile(io, p, .{}) catch return .{ .miss = header.output_hash };
        defer f.close(io);
        const st = f.stat(io) catch return .{ .miss = header.output_hash };
        if (e.matches(st)) continue;
        const bytes = try arena.alloc(u8, st.size);
        const n = f.readPositionalAll(io, bytes, 0) catch return .{ .miss = header.output_hash };
        if (!e.refresh(st, bytes[0..n], start_ns)) return .{ .miss = header.output_hash };
        changed = true;
    }
    if (changed) {
        cache.writeReplace(io, cwd, record_path, &.{ rec[0..@sizeOf(Header)], std.mem.sliceAsBytes(entries), paths }) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
    } else {
        // The record's mtime is its last use, for trimming the cache.
        cache.setTimestamps(io, cwd, record_path, .{ .access_timestamp = .now, .modify_timestamp = .now }) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
    }
    return .{ .hit = inputs.items };
}

test "header edits: a racy stat needs content verification until a later build" {
    var st: Io.File.Stat = undefined;
    st.inode = 12;
    st.size = 3;
    st.ctime = .fromNanoseconds(100);
    const boundary = 100 + Entry.racy_window_ns;
    for ([_]i96{ boundary - 1, boundary, boundary + 1 }) |start| {
        var e = entry(st, cache.hash(0, "abc"), 7, start);
        try testing.expectEqual(start > boundary, e.matches(st));
        const before = e;
        try testing.expect(!e.refresh(st, "abd", start));
        try testing.expect(!e.refresh(st, "ab", start));
        try testing.expectEqualDeep(before, e);
        try testing.expect(e.refresh(st, "abc", boundary + 1));
        try testing.expect(e.matches(st));
        var replaced = st;
        replaced.inode += 1;
        try testing.expect(!e.matches(replaced));
        try testing.expect(e.refresh(replaced, "abc", boundary + 1));
        try testing.expect(e.matches(replaced) and !e.matches(st));
    }
}

pub const Commit = struct {
    record_path: []const u8,
    out_path: []const u8,
    /// Where the tool wrote the output and its depfile (empty if none).
    tmp_out: []const u8,
    dep_path: []const u8,
    /// The tool's arguments, which name its include directories.
    argv: []const []const u8,
    /// The source's absolute path, recorded first.
    source: []const u8,
    /// The output's hash in the record `check` found, if any.
    old_output: ?cache.Hash,
    start_ns: i96,
};

/// Records a run of the tool: moves its output into place unless the bytes
/// did not change, then writes the record. Returns the record's files as `check`
/// does.
pub fn commit(arena: Allocator, io: Io, c: Commit) ![]const u8 {
    const cwd = Io.Dir.cwd();
    const cwd_path = try std.process.currentPathAlloc(io, arena);
    // Every file the tool read, from the depfile: the source, then
    // headers. Without one (`dep_path` empty), the source alone.
    const dep = if (c.dep_path.len == 0) "" else try cwd.readFileAlloc(io, c.dep_path, arena, .unlimited);
    var paths: std.ArrayList([]const u8) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var it: std.Build.Cache.DepTokenizer = .{ .bytes = dep };
    while (it.next()) |tok| switch (tok) {
        .target, .target_must_resolve => {},
        .prereq, .prereq_must_resolve => {
            var buf: std.ArrayList(u8) = .empty;
            if (tok == .prereq_must_resolve) try tok.resolve(arena, &buf);
            const p = try Io.Dir.path.resolveAlloc(arena, &.{ cwd_path, if (tok == .prereq) tok.prereq else buf.items });
            if (!(try seen.getOrPut(arena, p)).found_existing) try paths.append(arena, p);
        },
        else => return error.InvalidDepFile,
    };
    if (!seen.contains(c.source)) try paths.insert(arena, 0, c.source);

    var entries: std.ArrayList(Entry) = .empty;
    var path_bytes: std.ArrayList(u8) = .empty;
    const files = try arena.alloc(CInclude.File, paths.items.len);
    for (paths.items, files) |p, *file| {
        const f = try cwd.openFile(io, p, .{});
        defer f.close(io);
        const st = try f.stat(io);
        const bytes = try arena.alloc(u8, st.size);
        _ = try f.readPositionalAll(io, bytes, 0);
        file.* = .{ .path = p, .bytes = bytes };
        try entries.append(arena, entry(st, cache.hash(0, bytes), p.len, c.start_ns));
        try path_bytes.appendSlice(arena, p);
    }
    // Without a depfile the source includes nothing.
    if (c.dep_path.len != 0) for (try CInclude.missing(arena, io, cwd_path, c.argv, files, c.start_ns - Entry.racy_window_ns)) |p| {
        try entries.append(arena, .{ .inode = 0, .size = 0, .ctime = Entry.missing_ctime, .path_len = @intCast(p.len), .hash = 0 });
        try path_bytes.appendSlice(arena, p);
        try paths.append(arena, try std.mem.concat(arena, u8, &.{ &.{missing_mark}, p }));
    };

    // The output: left alone when its bytes did not change, so that its
    // stat stays as the step that reads it recorded.
    const output = try cwd.readFileAlloc(io, c.tmp_out, arena, .unlimited);
    const output_hash = cache.hash(0, output);
    const same = c.old_output == output_hash and same: {
        const old = cwd.readFileAlloc(io, c.out_path, arena, .unlimited) catch break :same false;
        break :same std.mem.eql(u8, old, output);
    };
    if (!same) {
        try cwd.createDirPath(io, Io.Dir.path.dirname(c.out_path).?);
        try cwd.rename(c.tmp_out, cwd, c.out_path, io);
    }
    // Then the record, so that a record never names an output that is not
    // there.
    try cwd.createDirPath(io, Io.Dir.path.dirname(c.record_path).?);
    const header: Header = .{ .output_hash = output_hash, .n = @intCast(entries.items.len), .paths_len = @intCast(path_bytes.items.len) };
    try cache.writeReplace(io, cwd, c.record_path, &.{ std.mem.asBytes(&header), std.mem.sliceAsBytes(entries.items), path_bytes.items });
    return std.mem.join(arena, "\x00", paths.items);
}
