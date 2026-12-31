//! The records of outputs bs makes with upstream's tools (translate-c's
//! Zig files, Clang's objects): `<local cache>/bs/tc/<key>` lists every
//! file the tool read (from its `-MD` depfile) with its stat and content
//! hash, the files that must not exist because the tool would have read
//! them instead (`c_include.zig`), and the output's hash; the output is
//! `<local cache>/o/<key>/`.
//! The key covers the tool, its arguments and the source path, not the
//! files' contents, so the output keeps its path across header edits, and
//! a build whose files all stat as recorded runs nothing (docs/slop/
//! architecture.md, "C interop"). The cache's trimming counts a record and
//! its output directory as one entry, by the record's mtime.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const CInclude = @import("c_include.zig");
const cache = @import("cache.zig");

/// A record: `Header`, `n` `Entry`s, their paths, then `Missing`'s fields.
const record_magic = "ZAPTC006".*;
const Header = extern struct {
    magic: [8]u8 = record_magic,
    output_hash: cache.Hash,
    /// The output's inode: another build of the same source can move its
    /// output over this one's before this record is written.
    output_inode: u64,
    n: u32,
    paths_len: u32,
    n_dirs: u32,
    dirs_len: u32,
    rows_len: u32,
    missing_len: u32,
};
// ast-grep-ignore: public-struct-field-default -- extern record: _pad is padding
pub const Entry = extern struct {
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
    const racy_window_ns = 2 * std.time.ns_per_s;

    pub fn matches(e: Entry, st: Io.File.Stat) bool {
        return e.ctime != racy_ctime and e.inode == st.inode and e.size == st.size and e.ctime == st.ctime.toNanoseconds();
    }

    /// A changed timestamp alone need not start Clang. After a content
    /// hit, the new stamp is trusted only outside this build's racy window.
    pub fn refresh(e: *Entry, st: Io.File.Stat, bytes: []const u8, start_ns: i96) bool {
        if (bytes.len != st.size or cache.hash(0, bytes) != e.hash) return false;
        e.* = entry(st, e.hash, e.path_len, start_ns);
        return true;
    }
};

pub fn entry(st: Io.File.Stat, hash: cache.Hash, path_len: usize, start_ns: i96) Entry {
    const ctime: i64 = @intCast(st.ctime.toNanoseconds());
    return .{
        .inode = @intCast(st.inode),
        .size = st.size,
        .ctime = if (ctime >= start_ns - Entry.racy_window_ns) Entry.racy_ctime else ctime,
        .path_len = @intCast(path_len),
        .hash = hash,
    };
}

/// How far a file's ctime can lag the clock: the kernel stamps files with
/// the time of its last tick, 10 ms apart at most.
const ctime_lag_ns = 10 * std.time.ns_per_ms;

/// Whether a file may have changed since `start_ns`, when a tool started
/// that has read it: what bs reads now may not be what the tool read.
pub fn changedSince(st: Io.File.Stat, start_ns: i96) bool {
    return st.ctime.toNanoseconds() >= start_ns - ctime_lag_ns;
}

/// The entry of a file that the tool read before bs did. One that may have
/// changed in between matches no contents, so that the next build runs the
/// tool again.
fn toolEntry(st: Io.File.Stat, hash: cache.Hash, path_len: usize, start_ns: i96) Entry {
    return entry(st, if (changedSince(st, start_ns)) ~hash else hash, path_len, start_ns);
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

/// The files a record lists.
pub const Inputs = struct {
    /// Those the tool read, zero-separated.
    files: []const u8,
    missing: CInclude.Missing,

    pub const empty: Inputs = .{ .files = "", .missing = .empty };

    /// Appends the paths to `list`, those that must not exist with
    /// `missing_mark`, without the ones that `seen` says another record's
    /// inputs had.
    pub fn append(inputs: *const Inputs, arena: Allocator, list: *std.ArrayList(u8), seen: *CInclude.Missing.Seen) !void {
        if (inputs.files.len == 0) return;
        if (list.items.len != 0) try list.append(arena, 0);
        try list.appendSlice(arena, inputs.files);
        var it = try inputs.missing.iterate(arena, seen);
        while (try it.next()) |p| try list.print(arena, "\x00{c}{s}", .{ missing_mark, p });
    }
};

pub const Check = union(enum) {
    hit: Inputs,
    miss: Miss,
};

/// What a record says of the last run that succeeded, after an edit.
pub const Miss = struct {
    output_hash: cache.Hash,
    /// What that run read, zero-separated: the inputs of a run that fails,
    /// whose tool writes no depfile. `build --watch` waits for the next
    /// edit of any of them.
    files: []const u8,
};

/// What `check` already saw in this build, for records that share headers:
/// SDL3's 473 sources read 190k headers, a few thousand distinct.
pub const Stats = struct {
    /// By path.
    files: std.StringHashMapUnmanaged(Io.File.Stat),
    missing: CInclude.Missing.Seen,

    pub const empty: Stats = .{ .files = .empty, .missing = .empty };
};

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
    const dirs_at = entries_end + header.paths_len;
    const rows_at = dirs_at + header.dirs_len;
    const missing_at = rows_at + header.rows_len;
    if (!std.mem.eql(u8, &header.magic, &record_magic) or rec.len != missing_at + header.missing_len) return null;
    const missing: CInclude.Missing = .{ .n_dirs = header.n_dirs, .dirs = rec[dirs_at..rows_at], .rows = rec[rows_at..missing_at], .paths = rec[missing_at..] };
    const entries = try arena.alloc(Entry, header.n);
    @memcpy(std.mem.sliceAsBytes(entries), rec[@sizeOf(Header)..entries_end]);
    const paths = rec[entries_end..dirs_at];
    var files: std.ArrayList(u8) = try .initCapacity(arena, paths.len + entries.len);
    var end: usize = 0;
    for (entries) |e| {
        if (end != 0) files.appendAssumeCapacity(0);
        files.appendSliceAssumeCapacity(paths[end..][0..e.path_len]);
        end += e.path_len;
    }
    const miss: Check = .{ .miss = .{ .output_hash = header.output_hash, .files = files.items } };
    const out = cwd.statFile(io, out_path, .{}) catch return miss;
    if (out.inode != header.output_inode) return miss;
    var changed = false;
    var at: usize = 0;
    for (entries) |*e| {
        const p = paths[at..][0..e.path_len];
        at += e.path_len;
        if (stats) |known| {
            const gop = try known.files.getOrPut(stats_gpa, p);
            if (!gop.found_existing) {
                gop.key_ptr.* = try stats_gpa.dupe(u8, p);
                gop.value_ptr.* = cwd.statFile(io, p, .{}) catch {
                    known.files.removeByPtr(gop.key_ptr);
                    return miss;
                };
            }
            if (e.matches(gop.value_ptr.*)) continue;
        }
        const f = cwd.openFile(io, p, .{}) catch return miss;
        defer f.close(io);
        const st = f.stat(io) catch return miss;
        if (e.matches(st)) continue;
        const bytes = try arena.alloc(u8, st.size);
        const n = f.readPositionalAll(io, bytes, 0) catch return miss;
        if (!e.refresh(st, bytes[0..n], start_ns)) return miss;
        changed = true;
    }
    var seen: CInclude.Missing.Seen = .empty;
    var it = try missing.iterate(stats_gpa, if (stats) |known| &known.missing else &seen);
    while (it.next() catch return null) |p| if (cwd.statFile(io, p, .{})) |_| {
        // Other records with this path must see it too.
        if (stats) |known| known.missing.clearRetainingCapacity();
        return miss;
    } else |_| {};
    if (changed) {
        cache.writeReplace(io, cwd, record_path, &.{ rec[0..@sizeOf(Header)], std.mem.sliceAsBytes(entries), rec[entries_end..] }) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
    } else {
        // The record's mtime is its last use, for trimming the cache.
        cache.setTimestamps(io, cwd, record_path, .{ .access_timestamp = .now, .modify_timestamp = .now }) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
    }
    return .{ .hit = .{ .files = files.items, .missing = missing } };
}

/// The absolute path of each file that depfile `dep` names as an input.
fn depfileInputs(arena: Allocator, dep: []const u8, cwd: []const u8) !std.ArrayList([]const u8) {
    var paths: std.ArrayList([]const u8) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    // The target is the output's path, in which std's tokenizer takes no
    // colon; a space in it has a backslash before it.
    const rest = if (std.mem.find(u8, dep, ": ")) |colon| try std.mem.concat(arena, u8, &.{ "x", dep[colon..] }) else dep;
    var it: std.Build.Cache.DepTokenizer = .{ .bytes = rest };
    while (it.next()) |tok| switch (tok) {
        .target, .target_must_resolve => {},
        .prereq, .prereq_must_resolve => {
            var buf: std.ArrayList(u8) = .empty;
            if (tok == .prereq_must_resolve) try tok.resolve(arena, &buf);
            const p = try Io.Dir.path.resolveAlloc(arena, &.{ cwd, if (tok == .prereq) tok.prereq else buf.items });
            if (!(try seen.getOrPut(arena, p)).found_existing) try paths.append(arena, p);
        },
        else => return error.InvalidDepFile,
    };
    return paths;
}

test "a depfile's inputs, with a colon and a space in the output's path" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "/a/m.o", "/a:b\\ c/m.o" }) |target| {
        const dep = try arena.allocator().print("{s}: \\\n  m.c \"/a:b c/h.h\" m.c /d\\ e.h\n", .{target});
        const paths = try depfileInputs(arena.allocator(), dep, "/w");
        try testing.expectEqualDeep(@as([]const []const u8, &.{ "/w/m.c", "/a:b c/h.h", "/d e.h" }), paths.items);
    }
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

test "a header edited while the tool runs makes the next build run it again" {
    var st: Io.File.Stat = undefined;
    st.inode = 12;
    st.size = 3;
    st.ctime = .fromNanoseconds(5 * std.time.ns_per_s);
    const edit = st.ctime.toNanoseconds();
    const later = edit + 2 * Entry.racy_window_ns;
    // The tool started before the edit, or within the clock's lag after it.
    for ([_]i96{ edit - std.time.ns_per_s, edit, edit + ctime_lag_ns }) |start| {
        var e = toolEntry(st, cache.hash(0, "new"), 7, start);
        try testing.expect(!e.matches(st) and !e.refresh(st, "new", later));
    }
    // It started after the edit, so it read what bs hashed.
    var e = toolEntry(st, cache.hash(0, "new"), 7, edit + ctime_lag_ns + 1);
    try testing.expect(!e.matches(st) and e.refresh(st, "new", later) and e.matches(st));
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
/// did not change, then writes the record. Returns the record's files, in
/// `result_arena`, as `check` does.
pub fn commit(gpa: Allocator, result_arena: Allocator, io: Io, known: *CInclude.Known, c: Commit) !Inputs {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();
    const cwd = Io.Dir.cwd();
    const cwd_path = try std.process.currentPathAlloc(io, arena);
    // Every file the tool read, from the depfile: the source, then
    // headers. Without one (`dep_path` empty), the source alone.
    const dep = if (c.dep_path.len == 0) "" else try cwd.readFileAlloc(io, c.dep_path, arena, .unlimited);
    var paths = try depfileInputs(arena, dep, cwd_path);
    for (paths.items) |path| {
        if (std.mem.eql(u8, path, c.source)) break;
    } else try paths.insert(arena, 0, c.source);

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
        try entries.append(arena, toolEntry(st, cache.hash(0, bytes), p.len, c.start_ns));
        try path_bytes.appendSlice(arena, p);
    }
    // Without a depfile the source includes nothing.
    const missing: CInclude.Missing = if (c.dep_path.len == 0) .empty else try CInclude.missing(arena, io, known, cwd_path, c.argv, files, c.start_ns - Entry.racy_window_ns);

    // The output: left alone when its bytes did not change, so that its
    // stat stays as the step that reads it recorded.
    const output = try cwd.readFileAlloc(io, c.tmp_out, arena, .unlimited);
    const output_hash = cache.hash(0, output);
    const same = c.old_output == output_hash and same: {
        const old = cwd.readFileAlloc(io, c.out_path, arena, .unlimited) catch break :same false;
        break :same std.mem.eql(u8, old, output);
    };
    // A rename keeps the inode.
    const output_stat = try cwd.statFile(io, if (same) c.out_path else c.tmp_out, .{});
    if (!same) {
        try cwd.createDirPath(io, Io.Dir.path.dirname(c.out_path).?);
        try cwd.rename(c.tmp_out, cwd, c.out_path, io);
    }
    // Then the record, so that a record never names an output that is not
    // there.
    try cwd.createDirPath(io, Io.Dir.path.dirname(c.record_path).?);
    const header: Header = .{ .output_hash = output_hash, .output_inode = @intCast(output_stat.inode), .n = @intCast(entries.items.len), .paths_len = @intCast(path_bytes.items.len), .n_dirs = missing.n_dirs, .dirs_len = @intCast(missing.dirs.len), .rows_len = @intCast(missing.rows.len), .missing_len = @intCast(missing.paths.len) };
    try cache.writeReplace(io, cwd, c.record_path, &.{ std.mem.asBytes(&header), std.mem.sliceAsBytes(entries.items), path_bytes.items, missing.dirs, missing.rows, missing.paths });
    return .{
        .files = try std.mem.join(result_arena, "\x00", paths.items),
        .missing = .{ .n_dirs = missing.n_dirs, .dirs = try result_arena.dupe(u8, missing.dirs), .rows = try result_arena.dupe(u8, missing.rows), .paths = try result_arena.dupe(u8, missing.paths) },
    };
}

test "a record vouches for the output it was written with" {
    const io = testing.io;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const source, const record, const out, const tmp_out = .{
        try arena.print("{s}/a.s", .{dir}),   try arena.print("{s}/record", .{dir}),
        try arena.print("{s}/o/a.o", .{dir}), try arena.print("{s}/tmp.o", .{dir}),
    };
    try tmp.dir.writeFile(io, .{ .sub_path = "a.s", .data = "nop" });
    const written = Io.Clock.real.now(io).toNanoseconds();
    const later = written + 2 * Entry.racy_window_ns;
    var known: CInclude.Known = .init(arena);
    // A tool that started before the source was written, then one after.
    for ([_]i96{ written - Entry.racy_window_ns, later }) |start| {
        try tmp.dir.writeFile(io, .{ .sub_path = "tmp.o", .data = "ours" });
        _ = try commit(testing.allocator, arena, io, &known, .{
            .record_path = record,
            .out_path = out,
            .tmp_out = tmp_out,
            .dep_path = "",
            .argv = &.{},
            .source = source,
            .old_output = null,
            .start_ns = start,
        });
        const hit = (try check(arena, arena, io, record, out, later, null)).? == .hit;
        try testing.expectEqual(start == later, hit);
    }
    // Another build's output takes its place.
    try tmp.dir.writeFile(io, .{ .sub_path = "tmp.o", .data = "theirs" });
    try Io.Dir.cwd().rename(tmp_out, Io.Dir.cwd(), out, io);
    try testing.expect((try check(arena, arena, io, record, out, later, null)).? == .miss);
}
