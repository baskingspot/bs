//! The global store: cache entries shared by every project on the machine,
//! like Go's build cache. An entry is the Atoms generated from a node of
//! a build's graph (`Incremental.record`) and the hash of its result.
//! Entries are named by their key, which covers the node and its source;
//! a build that computed a result finds the entry that has the same one,
//! and links its atoms from there instead of writing them again.
//!
//! Entries live in immutable packs, git-style: a build writes its new
//! entries as one pack (`PackWriter`), the entries, then their keys sorted,
//! with a fan-out table on the keys' top byte. That is one file creation
//! per build; one file per entry cost ~25-30 µs each to create on the orb,
//! about 0.7 s for a first build of 30k units. `open` maps every pack, and
//! `peek` searches them newest first. When there are more than
//! `max_packs`, `commitPack` merges the smallest into one, under a lock
//! that only maintenance takes.
//!
//! Concurrent builds need no locks: each writes a pack under a new random
//! name and links it into place. Packs are deleted only by maintenance;
//! a build that mapped a pack before it was deleted keeps reading it, and
//! one that listed it but had not opened it yet skips it, which costs
//! cache misses but never a wrong result. A key has one live entry, the
//! newest; packs may hold older copies until they are merged.
//!
//! Trimming is per pack: a pack records its last use in its mtime
//! (refreshed at most hourly), and maintenance deletes packs unused for
//! `max_unused_ns`, and the least recently used ones while the packs total
//! more than `max_bytes`. So that a pack does not live on for a few of its
//! entries, a hit in a pack older than `copy_forward_ns` is written again
//! by the build's `commitPack`; live entries move to young packs and old packs
//! fall out of use.
//!
//! The global cache's ZIR (`<global cache>/bs/zir/<32 hex>`, every
//! project's, `Frontend`) counts and goes with the packs: each file is a
//! candidate by its mtime, which a build that maps it renews daily.
//!
//! Pack file: `PackHeader`; entries, each 16-byte aligned (`Header`, then
//! `atoms_len` atom records (`cache.atoms`) up to the entry's end); then
//! the index: `count` sorted keys, `count` `Loc`s, and a 257-entry fan-out
//! table.

const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const cache = @import("../cache.zig");
const Hash = cache.Hash;

const Store = @This();

/// `<global cache>/bs/store`.
dir: Io.Dir,
/// Newest first.
packs: []PackFile,
/// When `open` ran, which ages are measured against.
opened: Io.Timestamp,
/// Hits in old packs, written again by the next `commitPack`.
forward: std.ArrayList(Forward),
/// `commitPack` evicts the least recently used packs while they total more.
max_bytes: u64,
/// The size of the packs `open` found but could not read: another bs's
/// format, or damaged. They count toward `max_bytes` too.
other_bytes: u64,
forward_mutex: Io.Mutex,

pub const Key = Hash;

const entry_magic = "ZAPUNT03".*;

/// Starts an entry. Its atom records follow, one after another.
pub const Header = extern struct {
    magic: [8]u8,
    atoms_len: u32,
    unused: u32,
    result_hash: Hash,

    pub fn init(atoms_len: usize, result_hash: Hash) Header {
        return .{ .magic = entry_magic, .atoms_len = @intCast(atoms_len), .unused = 0, .result_hash = result_hash };
    }
};

const pack_magic = "ZAPSTP08".*;
const pack_ext = ".zsp";
/// Donors (`Incremental.publishDonor`): directories each holding a
/// compilation's manifest and links to the packs it names. `maintain`
/// trims them with the packs, by last use, counting the manifest and the
/// linked packs the store itself no longer has.
pub const donors_dir = "donors";
/// A donor being written; `maintain` deletes one older than an hour.
pub const donor_tmp_prefix = "tmp-";

const PackHeader = extern struct {
    magic: [8]u8 = pack_magic,
    count: u32,
    unused: u32 = 0,
    /// Offset of the index: keys, then `Loc`s, then the fan-out table.
    index_off: u64,
    /// When the oldest of its entries was written, in nanoseconds; decides
    /// copying forward.
    created: i64,
    /// When the newest of its entries was written: lookups search packs in
    /// decreasing `order`.
    order: i64,
    unused2: u64 = 0,

    fn indexLen(count: usize) usize {
        return std.mem.alignForward(usize, count * (@sizeOf(Hash) + @sizeOf(Loc)) + fanout_len * 4, 16);
    }
};

/// Where an entry is in its pack: offset in 16-byte units, and length.
const Loc = extern struct { offset16: u32, len: u32 };

/// `fanout[b]` is the index of the first key whose top byte is `b` or more.
const fanout_len = 257;

comptime {
    assert(@sizeOf(Header) == 32);
    assert(@sizeOf(PackHeader) == 48);
}

pub const max_packs = 16;
pub const used_refresh_ns = 60 * std.time.ns_per_min;
pub const max_unused_ns = 5 * std.time.ns_per_day;
pub const copy_forward_ns = max_unused_ns / 2;
const trim_interval_ns = 24 * std.time.ns_per_hour;
/// `maintainStale` and `commitPack` run `maintain` at least this often, so
/// that what the packs' sizes do not show (donors, the global ZIR) is
/// counted against the limit within minutes of being written.
const scan_interval_ns = 10 * std.time.ns_per_min;

/// Whether stamp file `name` in the store's directory is older than
/// `interval_ns`, or missing.
fn stampDue(dir: Io.Dir, io: Io, name: []const u8, now: Io.Timestamp, interval_ns: i96) bool {
    const stat = dir.statFile(io, name, .{}) catch return true;
    return stat.mtime.durationTo(now).toNanoseconds() >= interval_ns;
}

const PackFile = struct {
    name: [32 + pack_ext.len]u8,
    /// Open for `peek`, which reads entry headers without touching `map`.
    file: Io.File,
    map: Io.File.MemoryMap,
    created: i64,
    order: i64,
    /// The file's mtime when opened: its last use.
    mtime: Io.Timestamp,
    size: u64,
    keys: []const Hash,
    locs: []const Loc,
    fanout: *const [fanout_len]u32,
    used: std.atomic.Value(bool) = .init(false),

    fn find(p: *const PackFile, key: Key) ?usize {
        const b: u8 = @intCast(key >> 120);
        var lo: usize = p.fanout[b];
        var hi: usize = p.fanout[@as(usize, b) + 1];
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const k = p.keys[mid];
            if (k < key) lo = mid + 1 else if (k > key) hi = mid else return mid;
        }
        return null;
    }

    fn close(p: *PackFile, io: Io) void {
        p.map.destroy(io);
        p.file.close(io);
    }

    fn entryBytes(p: *const PackFile, i: usize) []align(16) const u8 {
        const loc = p.locs[i];
        return @alignCast(p.map.memory[@as(usize, loc.offset16) * 16 ..][0..loc.len]);
    }
};

const Forward = struct { key: Key, bytes: []align(16) const u8 };

pub const pack_header_len = @sizeOf(PackHeader);

pub const PackName = [32 + pack_ext.len]u8;

/// The size of pack `i`.
pub fn packSize(store: *const Store, i: u32) u64 {
    return store.packs[i].size;
}

/// The file name of pack `i` in `dir`.
pub fn packName(store: *const Store, i: u32) []const u8 {
    return &store.packs[i].name;
}

/// A name for a new pack.
pub fn newName(io: Io) PackName {
    var id: Hash = undefined;
    io.random(std.mem.asBytes(&id));
    var name: PackName = undefined;
    _ = std.mem.print(&name, "{x:0>32}" ++ pack_ext, .{id}) catch unreachable;
    return name;
}

/// Maps every pack in `<global_cache>/bs/store`.
pub fn open(gpa: Allocator, io: Io, global_cache: Io.Dir) !Store {
    const dir = try global_cache.createDirPathOpen(io, "bs/store", .{ .open_options = .{ .iterate = true } });
    errdefer dir.close(io);
    var others: std.ArrayList(OtherPack) = .empty;
    defer others.deinit(gpa);
    const packs = try loadPacks(gpa, io, dir, &others);
    var other_bytes: u64 = 0;
    for (others.items) |o| other_bytes += o.size;
    return .{ .dir = dir, .packs = packs, .opened = Io.Clock.real.now(io), .forward = .empty, .max_bytes = cache.default_max_bytes, .other_bytes = other_bytes, .forward_mutex = .init };
}

/// A pack that `openPack` cannot read: written by a bs whose pack format
/// differs (which may still use it), or damaged. Maintenance counts it
/// toward the size limit and deletes it by its mtime, as any other pack,
/// but never because it is unreadable, so that two bs versions sharing
/// a store do not delete each other's packs.
const OtherPack = struct { name: [32 + pack_ext.len]u8, size: u64, mtime: Io.Timestamp };

/// Maps the packs in `dir`, newest first, and appends those it cannot
/// read to `others`.
fn loadPacks(gpa: Allocator, io: Io, dir: Io.Dir, others: *std.ArrayList(OtherPack)) ![]PackFile {
    var packs: std.ArrayList(PackFile) = .empty;
    errdefer {
        for (packs.items) |*p| p.close(io);
        packs.deinit(gpa);
    }
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        if (e.kind != .file or e.name.len != 32 + pack_ext.len or !std.mem.endsWith(u8, e.name, pack_ext)) continue;
        try packs.ensureUnusedCapacity(gpa, 1);
        if (try openPack(io, dir, e.name)) |p| {
            packs.appendAssumeCapacity(p);
        } else if (dir.statFile(io, e.name, .{})) |stat| {
            try others.append(gpa, .{ .name = e.name[0 .. 32 + pack_ext.len].*, .size = stat.size, .mtime = stat.mtime });
        } else |_| {}
    }
    std.mem.sortUnstable(PackFile, packs.items, {}, struct {
        fn newer(_: void, a: PackFile, b: PackFile) bool {
            return a.order > b.order or (a.order == b.order and std.mem.order(u8, &a.name, &b.name) == .lt);
        }
    }.newer);
    return packs.toOwnedSlice(gpa);
}

/// Maps a pack, or returns null if it is gone (merged by another build) or
/// damaged.
fn openPack(io: Io, dir: Io.Dir, name: []const u8) !?PackFile {
    const f = dir.openFile(io, name, .{}) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => |e| return e,
    };
    var keep = false;
    defer if (!keep) f.close(io);
    const stat = try f.stat(io);
    if (stat.size < @sizeOf(PackHeader) + PackHeader.indexLen(0)) return null;
    var map = try cache.mapOpenFile(io, f, stat.size, false);
    errdefer map.destroy(io);
    const mem = map.memory;
    const h: *const PackHeader = @ptrCast(mem.ptr);
    if (!std.mem.eql(u8, &h.magic, &pack_magic) or h.index_off % 16 != 0 or
        h.index_off + PackHeader.indexLen(h.count) != stat.size)
    {
        map.destroy(io);
        return null;
    }
    const keys_off: usize = @intCast(h.index_off);
    const locs_off = keys_off + h.count * @sizeOf(Hash);
    const fanout_off = locs_off + h.count * @sizeOf(Loc);
    var p: PackFile = .{
        .name = undefined,
        .file = f,
        .map = map,
        .created = h.created,
        .order = h.order,
        .mtime = stat.mtime,
        .size = stat.size,
        .keys = @ptrCast(@alignCast(mem[keys_off..locs_off])),
        .locs = @ptrCast(@alignCast(mem[locs_off..fanout_off])),
        .fanout = @ptrCast(@alignCast(mem[fanout_off..][0 .. fanout_len * 4])),
    };
    if (p.fanout[fanout_len - 1] != h.count) {
        map.destroy(io);
        return null;
    }
    @memcpy(&p.name, name);
    keep = true;
    return p;
}

/// Records which packs this build used, and unmaps them.
pub fn close(store: *Store, gpa: Allocator, io: Io) void {
    store.refreshUsed(io);
    for (store.packs) |*p| p.close(io);
    gpa.free(store.packs);
    store.forward.deinit(gpa);
    store.dir.close(io);
}

/// Sets the mtime of the packs `peek` found entries in, if it is older than
/// `used_refresh_ns`, so that trimming keeps them.
fn refreshUsed(store: *Store, io: Io) void {
    for (store.packs) |*p| {
        if (!p.used.swap(false, .monotonic)) continue;
        if (p.mtime.durationTo(store.opened).toNanoseconds() < used_refresh_ns) continue;
        cache.setTimestamps(io, store.dir, &p.name, .{ .access_timestamp = .now, .modify_timestamp = .now }) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
        p.mtime = store.opened;
    }
}

/// The newest entry for `key`, or null if there is none or it is damaged.
/// Reads its header from the pack file instead of the mapping, so that a
/// lookup of every unit of a build (`Incremental.record`) maps in no pack
/// page: it made a warm-store record's resident memory 230 MB larger on
/// the zig workload. Thread-safe.
pub fn peek(store: *Store, gpa: Allocator, io: Io, key: Key) Allocator.Error!?Peeked {
    for (store.packs, 0..) |*p, pack_index| {
        const i = p.find(key) orelse continue;
        const loc = p.locs[i];
        const offset = @as(u64, loc.offset16) * 16;
        if (loc.len < @sizeOf(Header)) return null;
        var h: Header = undefined;
        const n = p.file.readPositionalAll(io, std.mem.asBytes(&h), offset) catch return null;
        if (n != @sizeOf(Header) or !std.mem.eql(u8, &h.magic, &entry_magic)) return null;
        try store.noteUse(gpa, io, p, key, p.entryBytes(i));
        return .{ .pack = @intCast(pack_index), .offset = offset, .len = loc.len, .result_hash = h.result_hash, .atoms_len = h.atoms_len };
    }
    return null;
}

pub const Peeked = struct {
    pack: u32,
    offset: u64,
    /// The entry's length: its header and its atom records.
    len: u32,
    result_hash: Hash,
    atoms_len: u32,
};

/// Marks pack `p` used, and queues the entry to be copied forward if the
/// pack is old.
fn noteUse(store: *Store, gpa: Allocator, io: Io, p: *PackFile, key: Key, bytes: []align(16) const u8) Allocator.Error!void {
    if (!p.used.load(.monotonic)) p.used.store(true, .monotonic);
    if (store.opened.toNanoseconds() - p.created > copy_forward_ns) {
        store.forward_mutex.lockUncancelable(io);
        defer store.forward_mutex.unlock(io);
        try store.forward.append(gpa, .{ .key = key, .bytes = bytes });
    }
}

/// Where an entry is in a pack: its key, and offset and length.
pub const IndexEntry = struct {
    key: Key,
    loc: Loc,

    pub fn init(key: Key, offset: u64, len: usize) IndexEntry {
        assert(offset % 16 == 0);
        return .{ .key = key, .loc = .{ .offset16 = @intCast(offset / 16), .len = @intCast(len) } };
    }
};

/// A pack whose entries the caller writes in place, from several threads
/// if it likes (`beginPack`, `writeAt`, `commitPack`), so that a build's
/// entries are never all in memory: the caller lays them out from
/// `pack_header_len`, each 16-byte aligned.
pub const PackWriter = struct {
    af: Io.File.Atomic,
    /// `af` refers to it, so a `PackWriter` must not move.
    name: PackName,

    pub fn writeAt(w: *PackWriter, io: Io, bytes: []const u8, offset: u64) !void {
        try w.af.file.writePositionalAll(io, bytes, offset);
    }

    /// Discards the pack, unless `commitPack` placed it.
    pub fn deinit(w: *PackWriter, io: Io) void {
        w.af.deinit(io);
        w.* = undefined;
    }
};

/// Starts pack `name` (`newName`) in `w`, in `dir`: the store's, or the
/// `keep` that `commitPack` takes.
pub fn beginPack(io: Io, dir: Io.Dir, name: *const PackName, w: *PackWriter) !void {
    w.name = name.*;
    w.af = try dir.createFileAtomic(io, &w.name, .{});
}

/// Finishes a pack from `beginPack`, whose entries are at `entries` and end
/// at `end`: adds the entries `peek` found in old packs, writes the index
/// and header, links (or, across file systems, copies) the pack from
/// `keep` into the store, and merges or trims packs if due. Another
/// build's maintenance cannot delete the pack before the caller has it,
/// since it stays in `keep`. Of entries with the same key, the first is
/// kept.
pub fn commitPack(store: *Store, gpa: Allocator, io: Io, w: *PackWriter, entries: []const IndexEntry, end: u64, keep: Io.Dir) !void {
    var all: std.ArrayList(IndexEntry) = try .initCapacity(gpa, entries.len + store.forward.items.len);
    defer all.deinit(gpa);
    all.appendSliceAssumeCapacity(entries);
    var off = end;
    for (store.forward.items) |f| {
        try w.writeAt(io, f.bytes, off);
        all.appendAssumeCapacity(.init(f.key, off, f.bytes.len));
        off += std.mem.alignForward(u64, f.bytes.len, 16);
    }
    store.forward.clearRetainingCapacity();
    const now: i64 = @intCast(store.opened.toNanoseconds());
    try finishPack(gpa, io, w, all.items, off, now, now);
    keep.hardLink(&w.name, store.dir, &w.name, io, .{}) catch |err| switch (err) {
        error.CrossDevice, error.OperationUnsupported => try keep.copyFile(&w.name, store.dir, &w.name, io, .{}),
        else => |e| return e,
    };
    store.refreshUsed(io);
    store.maintainIfDue(gpa, io, off + PackHeader.indexLen(all.items.len));
}

/// Sorts `index` (absolute offsets; of repeated keys, the earliest entry
/// stays), writes it at `end` and the header at 0, and links the pack under
/// its name.
fn finishPack(gpa: Allocator, io: Io, w: *PackWriter, index: []IndexEntry, end: u64, created: i64, order: i64) !void {
    std.sort.pdq(IndexEntry, index, {}, struct {
        fn lt(_: void, a: IndexEntry, b: IndexEntry) bool {
            return a.key < b.key or (a.key == b.key and a.loc.offset16 < b.loc.offset16);
        }
    }.lt);
    var n: usize = 0;
    for (index, 0..) |e, i| {
        if (i > 0 and e.key == index[n - 1].key) continue;
        index[n] = e;
        n += 1;
    }
    const index_len = PackHeader.indexLen(n);
    const index_bytes = try gpa.alignedAlloc(u8, .@"16", index_len);
    defer gpa.free(index_bytes);
    @memset(index_bytes, 0);
    const keys: []Hash = @ptrCast(@alignCast(index_bytes[0 .. n * @sizeOf(Hash)]));
    const locs: []Loc = @ptrCast(@alignCast(index_bytes[n * @sizeOf(Hash) ..][0 .. n * @sizeOf(Loc)]));
    const fanout: *[fanout_len]u32 = @ptrCast(@alignCast(index_bytes[n * (@sizeOf(Hash) + @sizeOf(Loc)) ..][0 .. fanout_len * 4]));
    var b: usize = 0;
    for (index[0..n], keys, locs, 0..) |e, *k, *l, i| {
        k.* = e.key;
        l.* = e.loc;
        const top: usize = @intCast(e.key >> 120);
        while (b <= top) : (b += 1) fanout[b] = @intCast(i);
    }
    while (b < fanout_len) : (b += 1) fanout[b] = @intCast(n);
    const header: PackHeader = .{
        .count = @intCast(n),
        .index_off = end,
        .created = created,
        .order = order,
    };
    try w.writeAt(io, index_bytes, end);
    try w.writeAt(io, std.mem.asBytes(&header), 0);
    try w.af.link(io);
}

/// After a commit that wrote a pack of `new_bytes`: merges packs when there
/// are more than `max_packs`, evicts packs when they total more than
/// `max_bytes`, and deletes unused ones once a day, unless another build is
/// doing so. Maintenance is best effort; its failures do not fail the
/// commit.
fn maintainIfDue(store: *const Store, gpa: Allocator, io: Io, new_bytes: u64) void {
    const now = Io.Clock.real.now(io);
    const trim_due = stampDue(store.dir, io, "trim", now, trim_interval_ns);
    var bytes = new_bytes + store.other_bytes;
    for (store.packs) |*p| bytes += p.size;
    const n_packs = store.packs.len + @intFromBool(new_bytes != 0);
    if (!trim_due and !stampDue(store.dir, io, "scan", now, scan_interval_ns) and n_packs <= max_packs and bytes <= store.max_bytes) return;
    _ = maintain(gpa, io, store.dir, .{ .trim = trim_due, .now = now, .max_bytes = store.max_bytes }) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
}

const CandidateKind = union(enum) { pack, donor, zir };
const Candidate = struct { name: []const u8, size: u64, mtime: Io.Timestamp, order: i64, live: ?*const PackFile, kind: CandidateKind = .pack };

const Eviction = struct {
    expired: []Candidate,
    kept: []Candidate,
    excess: u64,
    cursor: usize = 0,

    /// Partition out expired files before testing the limit. Only under
    /// pressure do we sort and aim for three quarters of the budget.
    fn init(files: []Candidate, options: MaintainOptions) Eviction {
        var expired: usize = 0;
        var total: u64 = 0;
        for (files) |*c| {
            if (options.trim and c.mtime.durationTo(options.now).toNanoseconds() > max_unused_ns) {
                std.mem.swap(Candidate, c, &files[expired]);
                expired += 1;
            } else total += c.size;
        }
        const kept = files[expired..];
        var excess: u64 = 0;
        if (total > options.max_bytes) {
            std.mem.sortUnstable(Candidate, kept, {}, older);
            excess = total - (options.max_bytes - options.max_bytes / 4);
        }
        return .{ .expired = files[0..expired], .kept = kept, .excess = excess };
    }

    fn older(_: void, a: Candidate, b: Candidate) bool {
        return a.mtime.compare(.lt, b.mtime) or (a.mtime.compare(.eq, b.mtime) and a.order < b.order);
    }

    fn next(e: *Eviction) ?*Candidate {
        if (e.excess == 0 or e.cursor == e.kept.len) return null;
        defer e.cursor += 1;
        return &e.kept[e.cursor];
    }

    /// Failed deletions still count against the limit and can be merged.
    fn removed(e: *Eviction, c: *Candidate) void {
        e.excess -|= c.size;
        c.live = null;
    }
};

fn deleteCandidate(io: Io, dir: Io.Dir, donors: ?Io.Dir, zirs: ?Io.Dir, kind: CandidateKind, name: []const u8) !void {
    switch (kind) {
        .pack => try dir.deleteFile(io, name),
        .donor => try donors.?.deleteTree(io, name),
        .zir => try zirs.?.deleteFile(io, name),
    }
}

/// `maintain`, if the daily trim or the scan (`scan_interval_ns`) is
/// due: for builds that commit nothing to the store but write ZIR or use
/// donors, so that the global cache's limit holds without a commit. One
/// stat when nothing is due.
pub fn maintainStale(gpa: Allocator, io: Io, dir: Io.Dir, max_bytes: u64) ?MaintainResult {
    const now = Io.Clock.real.now(io);
    const trim_due = stampDue(dir, io, "trim", now, trim_interval_ns);
    if (!trim_due and !stampDue(dir, io, "scan", now, scan_interval_ns)) return null;
    return maintain(gpa, io, dir, .{ .trim = trim_due, .now = now, .max_bytes = max_bytes }) catch null;
}

// ast-grep-ignore: public-struct-field-default -- options bag: the byte budget knob
pub const MaintainOptions = struct {
    trim: bool,
    now: Io.Timestamp,
    max_bytes: u64 = cache.default_max_bytes,
};

// ast-grep-ignore: public-struct-field-default -- counters: maintenance adds to zero
pub const MaintainResult = struct { deleted: u32 = 0, evicted: u32 = 0, merged: u32 = 0 };

/// Under the store's maintenance lock, unless another build holds it:
/// deletes packs unused for `max_unused_ns` if `options.trim`; while the
/// packs total more than `options.max_bytes`, deletes the least recently
/// used down to three quarters of it; then, while there are more than
/// `max_packs`, merges the smallest into one.
pub fn maintain(gpa: Allocator, io: Io, dir: Io.Dir, options: MaintainOptions) !MaintainResult {
    const lock_file = try dir.createFile(io, "lock", .{ .truncate = false });
    defer lock_file.close(io);
    if (!try lock_file.tryLock(io, .exclusive)) return .{};
    try dir.writeFile(io, .{ .sub_path = "scan", .data = "" });
    // Half a merged pack, say. Builds write here without the lock.
    cache.deleteTemporary(io, dir, options.now.subDuration(.fromNanoseconds(std.time.ns_per_day)));
    var result: MaintainResult = .{};
    // Packs written since this build opened the store count too.
    var others: std.ArrayList(OtherPack) = .empty;
    defer others.deinit(gpa);
    const packs = try loadPacks(gpa, io, dir, &others);
    defer {
        for (packs) |*p| p.close(io);
        gpa.free(packs);
    }
    // Every pack, readable (`live`) or not (`OtherPack`), as candidates
    // for deletion.
    var candidates: std.ArrayList(Candidate) = .empty;
    defer candidates.deinit(gpa);
    var live: std.ArrayList(*const PackFile) = .empty;
    defer live.deinit(gpa);
    for (packs) |*p| try candidates.append(gpa, .{ .name = &p.name, .size = p.size, .mtime = p.mtime, .order = p.order, .live = p });
    for (others.items) |*o| try candidates.append(gpa, .{ .name = &o.name, .size = o.size, .mtime = o.mtime, .order = std.math.minInt(i64), .live = null });
    var names: std.StringHashMapUnmanaged(void) = .empty;
    defer names.deinit(gpa);
    for (candidates.items) |c| try names.put(gpa, c.name, {});
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    var donors: ?Io.Dir = dir.openDir(io, donors_dir, .{ .iterate = true }) catch null;
    defer if (donors) |*d| d.close(io);
    if (donors) |d| {
        var it = d.iterate();
        while (try it.next(io)) |e| {
            if (e.kind != .directory) continue;
            if (std.mem.startsWith(u8, e.name, donor_tmp_prefix)) {
                const st = d.statFile(io, e.name, .{}) catch continue;
                if (st.mtime.durationTo(options.now).toNanoseconds() > std.time.ns_per_hour) d.deleteTree(io, e.name) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
                continue;
            }
            var dd = d.openDir(io, e.name, .{ .iterate = true }) catch continue;
            defer dd.close(io);
            const manifest = dd.statFile(io, "manifest", .{}) catch continue;
            var size = manifest.size;
            var dit = dd.iterate();
            while (try dit.next(io)) |f| {
                if (!std.mem.endsWith(u8, f.name, pack_ext) or names.contains(f.name)) continue;
                size += (dd.statFile(io, f.name, .{}) catch continue).size;
            }
            try candidates.append(gpa, .{
                .name = try arena_state.allocator().dupe(u8, e.name),
                .size = size,
                .mtime = manifest.mtime,
                .order = std.math.minInt(i64),
                .live = null,
                .kind = .donor,
            });
        }
    }
    var zirs: ?Io.Dir = dir.openDir(io, ".." ++ Io.Dir.path.sep_str ++ "zir", .{ .iterate = true }) catch null;
    defer if (zirs) |*d| d.close(io);
    if (zirs) |d| {
        var it = d.iterate();
        while (try it.next(io)) |e| {
            var hash: [16]u8 = undefined;
            if (e.kind != .file or e.name.len != 2 * hash.len) continue;
            _ = std.fmt.hexToBytes(&hash, e.name) catch continue;
            const st = d.statFile(io, e.name, .{}) catch continue;
            try candidates.append(gpa, .{
                .name = try arena_state.allocator().dupe(u8, e.name),
                .size = st.size,
                .mtime = st.mtime,
                .order = std.math.minInt(i64),
                .live = null,
                .kind = .zir,
            });
        }
    }
    var eviction: Eviction = .init(candidates.items, options);
    for (eviction.expired) |c| {
        deleteCandidate(io, dir, donors, zirs, c.kind, c.name) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
        result.deleted += 1;
    }
    if (options.trim) try dir.writeFile(io, .{ .sub_path = "trim", .data = "" });

    // A compilation directory's links keep occupying space until that
    // directory drops them (`cache.maintainCompilations`).
    while (eviction.next()) |c| {
        deleteCandidate(io, dir, donors, zirs, c.kind, c.name) catch continue;
        eviction.removed(c);
        result.evicted += 1;
    }
    // Newest first, as `packs` is.
    for (packs) |*p| {
        for (eviction.kept) |c| if (c.live == p) {
            try live.append(gpa, p);
            break;
        };
    }
    const plan = try planMerge(gpa, live.items) orelse return result;
    defer gpa.free(plan.selected);
    var bytes: std.ArrayList(u8) = try .initCapacity(gpa, @intCast(plan.size));
    defer bytes.deinit(gpa);
    var index: std.ArrayList(IndexEntry) = try .initCapacity(gpa, plan.entries);
    defer index.deinit(gpa);
    // `finishPack` keeps the first copy of a key: the newest pack's.
    for (live.items, plan.selected, 0..) |p, selected, pi| if (selected) {
        for (p.keys, 0..) |k, i| {
            if (plan.shadowed(live.items, pi, k)) continue;
            const entry = p.entryBytes(i);
            index.appendAssumeCapacity(.init(k, pack_header_len + bytes.items.len, entry.len));
            try bytes.appendSlice(gpa, entry);
            try bytes.appendNTimes(gpa, 0, std.mem.alignForward(usize, bytes.items.len, 16) - bytes.items.len);
        }
    };
    const name = newName(io);
    var w: PackWriter = undefined;
    try beginPack(io, dir, &name, &w);
    defer w.deinit(io);
    try w.writeAt(io, bytes.items, pack_header_len);
    try finishPack(gpa, io, &w, index.items, pack_header_len + bytes.items.len, plan.created, plan.order);
    try dir.setTimestamps(io, &name, .{ .modify_timestamp = .{ .new = plan.mtime } });
    for (live.items, plan.selected) |p, selected| if (selected) dir.deleteFile(io, &p.name) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
    result.merged = plan.count;
    return result;
}

const Merge = struct {
    selected: []bool,
    count: u32,
    size: u64 = 0,
    entries: usize = 0,
    created: i64 = std.math.maxInt(i64),
    order: i64 = std.math.minInt(i64),
    mtime: Io.Timestamp = .zero,

    /// The result takes the newest input's position. Don't promote an
    /// older copy over a newer one in a pack left out of the merge.
    fn shadowed(plan: Merge, live: []const *const PackFile, i: usize, key: Key) bool {
        for (live[0..i], plan.selected[0..i]) |p, selected| {
            if (!selected and p.find(key) != null) return true;
        }
        return false;
    }
};

/// Merge the smallest packs down to half the limit so that large packs
/// are rarely rewritten. `live` is in lookup order, newest first.
fn planMerge(gpa: Allocator, live: []const *const PackFile) !?Merge {
    if (live.len <= max_packs) return null;
    const by_size = try gpa.alloc(u32, live.len);
    defer gpa.free(by_size);
    for (by_size, 0..) |*s, i| s.* = @intCast(i);
    std.mem.sortUnstable(u32, by_size, live, struct {
        fn smaller(ps: []const *const PackFile, a: u32, b: u32) bool {
            return ps[a].size < ps[b].size or (ps[a].size == ps[b].size and a < b);
        }
    }.smaller);
    var plan: Merge = .{ .selected = try gpa.alloc(bool, live.len), .count = @intCast(live.len - max_packs / 2 + 1) };
    @memset(plan.selected, false);
    for (by_size[0..plan.count]) |i| {
        plan.selected[i] = true;
        const p = live[i];
        plan.size += p.size;
        plan.entries += p.keys.len;
        plan.created = @min(plan.created, p.created);
        plan.order = @max(plan.order, p.order);
        if (p.mtime.compare(.gt, plan.mtime)) plan.mtime = p.mtime;
    }
    return plan;
}

test "eviction matches repeatedly taking the oldest remaining file" {
    var rng: std.Random.DefaultPrng = .init(0xe71c7);
    const rand = rng.random();
    for (0..512) |trial| {
        errdefer print("eviction trial {d}\n", .{trial});
        const trim = rand.boolean();
        var files: [32]Candidate = undefined;
        var packs: [files.len]PackFile = undefined;
        var times: [files.len]i64 = undefined;
        var pending: [files.len]bool = @splat(false);
        var total: u64 = 0;
        const n = trial % (files.len + 1);
        for (0..n) |i| {
            // The cutoff is 10; ties go to the lowest order (the index).
            times[i] = rand.intRangeAtMost(i64, 8, 13);
            files[i] = .{ .name = "", .size = rand.int(u4), .mtime = .fromNanoseconds(times[i]), .order = @intCast(i), .live = &packs[i] };
            pending[i] = !trim or times[i] >= 10;
            if (pending[i]) total += files[i].size;
        }
        const limit = if (trial % 4 == 0) total else rand.intRangeAtMost(u64, 0, total + 1);
        const target = if (total > limit) (3 * limit + 3) / 4 else total;
        var eviction: Eviction = .init(files[0..n], .{ .trim = trim, .now = .fromNanoseconds(max_unused_ns + 10), .max_bytes = limit });
        try testing.expectEqual(std.mem.countScalar(bool, pending[0..n], false), eviction.expired.len);
        for (eviction.expired) |c| try testing.expect(!pending[@intCast(c.order)]);
        while (total > target) {
            var oldest: ?usize = null;
            for (0..n) |i| {
                if (pending[i] and (oldest == null or times[i] < times[oldest.?])) oldest = i;
            }
            const i = oldest orelse break;
            pending[i] = false;
            const c = eviction.next() orelse return error.TestUnexpectedResult;
            try testing.expectEqual(@as(i64, @intCast(i)), c.order);
            try testing.expect(c.live == &packs[i]);
            if (rand.int(u2) == 0) continue; // deletion failed
            total -= c.size;
            eviction.removed(c);
            try testing.expect(c.live == null);
        }
        try testing.expect(eviction.next() == null);
    }
}

test "merging matches keeping the largest packs and the first writer in lookup order" {
    var rng: std.Random.DefaultPrng = .init(0x51a11);
    const rand = rng.random();
    // One key per pack, all in fanout bucket zero.
    var fanout: [fanout_len]u32 = @splat(1);
    fanout[0] = 0;
    for (0..256) |trial| {
        errdefer print("merge trial {d}\n", .{trial});
        var packs: [2 * max_packs]PackFile = undefined;
        var keys: [packs.len]Key = undefined;
        var live: [packs.len]*const PackFile = undefined;
        const n = trial % (packs.len + 1);
        for (0..n) |i| {
            keys[i] = rand.int(u3);
            packs[i].keys = keys[i..][0..1];
            packs[i].fanout = &fanout;
            packs[i].order = @intCast(n - i);
            packs[i].size = 100 + @as(u64, rand.int(u3));
            packs[i].created = rand.int(u6);
            packs[i].mtime = .fromNanoseconds(rand.int(u6));
            live[i] = &packs[i];
        }
        const result = try planMerge(testing.allocator, live[0..n]);
        defer if (result) |plan| testing.allocator.free(plan.selected);
        try testing.expectEqual(n > max_packs, result != null);
        const plan = result orelse continue;
        var keep: [packs.len]bool = @splat(false);
        for (1..max_packs / 2) |_| {
            var largest: ?usize = null;
            for (0..n) |i| {
                if (!keep[i] and (largest == null or packs[i].size >= packs[largest.?].size)) largest = i;
            }
            keep[largest.?] = true;
        }
        try testing.expectEqual(max_packs / 2, n - plan.count + 1);
        var newest: [8]?usize = @splat(null);
        var merged: [8]?usize = @splat(null);
        var created: i64 = std.math.maxInt(i64);
        var used: i96 = 0;
        for (0..n) |i| {
            try testing.expectEqual(!keep[i], plan.selected[i]);
            const k: usize = @intCast(keys[i]);
            if (newest[k] == null) newest[k] = i;
            if (keep[i]) continue;
            created = @min(created, packs[i].created);
            used = @max(used, packs[i].mtime.toNanoseconds());
            if (merged[k] == null and !plan.shadowed(live[0..n], i, k)) merged[k] = i;
        }
        // A key belongs in the result exactly when its newest copy was selected.
        for (newest, merged) |owner, actual| {
            try testing.expectEqual(if (owner != null and keep[owner.?]) null else owner, actual);
        }
        try testing.expectEqual(created, plan.created);
        try testing.expectEqual(used, plan.mtime.toNanoseconds());
        const first = std.mem.findScalar(bool, keep[0..n], false).?;
        try testing.expectEqual(packs[first].order, plan.order);
    }
}

fn countPacks(io: Io, dir: Io.Dir) !usize {
    var n: usize = 0;
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        if (std.mem.endsWith(u8, e.name, pack_ext)) n += 1;
    }
    return n;
}

/// An entry of the tests: its key, its result's hash, and what stands for
/// its atom records.
const TestEntry = struct { Key, Hash, []const u8 };

/// Writes `entries` as a pack, in reverse order, as threads may.
fn testCommit(store: *Store, keep: Io.Dir, entries: []const TestEntry) !PackName {
    const gpa = testing.allocator;
    const io = testing.io;
    const name = newName(io);
    var w: PackWriter = undefined;
    try beginPack(io, keep, &name, &w);
    defer w.deinit(io);
    var index: std.ArrayList(IndexEntry) = .empty;
    defer index.deinit(gpa);
    var end: u64 = pack_header_len;
    for (entries) |e| {
        try index.append(gpa, .init(e[0], end, @sizeOf(Header) + e[2].len));
        end = std.mem.alignForward(u64, end + @sizeOf(Header) + e[2].len, 16);
    }
    var i = entries.len;
    while (i > 0) {
        i -= 1;
        const off = @as(u64, index.items[i].loc.offset16) * 16;
        try w.writeAt(io, entries[i][2], off + @sizeOf(Header));
        try w.writeAt(io, std.mem.asBytes(&Header.init(3, entries[i][1])), off);
    }
    try store.commitPack(gpa, io, &w, index.items, end, keep);
    return name;
}

fn testHash(store: *Store, key: Key) !?Hash {
    return if (try store.peek(testing.allocator, testing.io, key)) |e| e.result_hash else null;
}

fn expectRecords(expected: []const u8, store: *Store, key: Key) !void {
    const e = (try store.peek(testing.allocator, testing.io, key)).?;
    try testing.expectEqual(3, e.atoms_len);
    try testing.expectEqualStrings(expected, store.packs[e.pack].map.memory[@intCast(e.offset)..][@sizeOf(Header)..e.len]);
}

test "entries round-trip through packs, are copied forward, merged, and trimmed" {
    const gpa = testing.allocator;
    const io = testing.io;
    const t = testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const keep = try tmp.dir.createDirPathOpen(io, "c", .{});
    defer keep.close(io);

    // Keys 7 and 7 + 2^127 share no fan-out bucket; 8 shares 7's.
    const k2: Key = 7 + (1 << 127);
    {
        var store: Store = try .open(gpa, io, tmp.dir);
        defer store.close(gpa, io);
        try t.expectEqual(null, try testHash(&store, 7));
        const name = try testCommit(&store, keep, &.{ .{ 7, 100, "result" }, .{ k2, 2, "x" }, .{ 8, 4, "" } });
        // In the store, and kept in `keep`.
        _ = try keep.statFile(io, &name, .{});
    }
    {
        var store: Store = try .open(gpa, io, tmp.dir);
        defer store.close(gpa, io);
        try t.expectEqual(1, store.packs.len);
        try t.expectEqual(100, try testHash(&store, 7));
        try expectRecords("result", &store, 7);
        try expectRecords("x", &store, k2);
        try t.expectEqual(4, try testHash(&store, 8));
        try t.expectEqual(null, try testHash(&store, 9));

        // A newer entry for key 8 wins. Once the pack is three days old,
        // the entry hit in it (7) is written again.
        store.packs[0].created -= 3 * std.time.ns_per_day;
        _ = try testHash(&store, 7);
        _ = try testCommit(&store, keep, &.{.{ 8, 5, "" }});
    }
    {
        var store: Store = try .open(gpa, io, tmp.dir);
        defer store.close(gpa, io);
        try t.expectEqual(2, store.packs.len);
        try t.expectEqual(5, try testHash(&store, 8));
        try t.expectEqual(2, store.packs[0].keys.len);
        try t.expect(store.packs[0].find(7) != null);
        try expectRecords("result", &store, 7);
    }

    // Past `max_packs`, the smallest packs are merged; the newest copy of
    // each key survives.
    for (0..max_packs - 1) |i| {
        var store: Store = try .open(gpa, io, tmp.dir);
        defer store.close(gpa, io);
        _ = try testCommit(&store, keep, &.{ .{ 8, 6 + i, "" }, .{ 1000 + i, 0, "" } });
    }
    var store_dir = try tmp.dir.openDir(io, "bs/store", .{ .iterate = true });
    defer store_dir.close(io);
    try t.expectEqual(max_packs / 2, try countPacks(io, store_dir));
    {
        var store: Store = try .open(gpa, io, tmp.dir);
        defer store.close(gpa, io);
        try t.expectEqual(6 + max_packs - 2, try testHash(&store, 8));
        for (0..max_packs - 1) |i| try t.expectEqual(0, try testHash(&store, 1000 + i));
        try expectRecords("result", &store, 7);
        try expectRecords("x", &store, k2);
    }

    // Packs unused for `max_unused_ns` are deleted.
    const later = Io.Clock.real.now(io).addDuration(.fromNanoseconds(max_unused_ns + std.time.ns_per_s));
    const r = try maintain(gpa, io, store_dir, .{ .trim = true, .now = later });
    try t.expectEqual(max_packs / 2, r.deleted);
    try t.expectEqual(0, try countPacks(io, store_dir));
}

test "merges leave large packs alone, and the size limit evicts the least recently used" {
    const gpa = testing.allocator;
    const io = testing.io;
    const t = testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const keep = try tmp.dir.createDirPathOpen(io, "c", .{});
    defer keep.close(io);
    const big = try gpa.alloc(u8, 64 << 10);
    defer gpa.free(big);
    @memset(big, 'b');
    const start = Io.Clock.real.now(io);
    // Key 5 in the oldest pack, then again in a large one; then small packs
    // until a commit merges. The merge takes the smallest, which include
    // the oldest pack and are newer than the large one as a group, so the
    // oldest pack's copy of 5 must not shadow the large pack's.
    for (0..max_packs + 1) |i| {
        var store: Store = try .open(gpa, io, tmp.dir);
        defer store.close(gpa, io);
        // `commitPack` takes the pack's lookup order from the open time.
        store.opened = start.addDuration(.fromNanoseconds(@intCast(i)));
        // The oldest pack is the smallest.
        const entries = [_]TestEntry{ .{ 100 + i, i, if (i == 0) "" else big[0..256] }, .{ 5, i + 1, if (i == 0) "" else big } };
        _ = try testCommit(&store, keep, entries[0..if (i < 2) 2 else 1]);
    }
    var store_dir = try tmp.dir.openDir(io, "bs/store", .{ .iterate = true });
    defer store_dir.close(io);
    try t.expectEqual(max_packs / 2, try countPacks(io, store_dir));
    var big_name: PackName = undefined;
    {
        var store: Store = try .open(gpa, io, tmp.dir);
        defer store.close(gpa, io);
        try t.expectEqual(2, try testHash(&store, 5));
        for (0..max_packs + 1) |i| try t.expectEqual(i, try testHash(&store, 100 + i));
        // The large pack was not rewritten: it still holds one entry
        // besides 5. The oldest pack was merged, without its 5.
        var largest: ?*const PackFile = null;
        for (store.packs) |*p| if (largest == null or p.size > largest.?.size) {
            largest = p;
        };
        try t.expectEqual(2, largest.?.keys.len);
        big_name = largest.?.name;
        for (store.packs) |*p| if (p != largest) try t.expect(p.find(5) == null);
    }
    // Over the limit, the least recently used packs go first: here the
    // large one, after which the rest fit.
    const now = Io.Clock.real.now(io);
    try store_dir.setTimestamps(io, &big_name, .{ .modify_timestamp = .{ .new = now.addDuration(.fromNanoseconds(-std.time.ns_per_hour)) } });
    const r = try maintain(gpa, io, store_dir, .{ .trim = false, .now = now, .max_bytes = 64 << 10 });
    try t.expectEqual(1, r.evicted);
    try t.expectError(error.FileNotFound, store_dir.statFile(io, &big_name, .{}));
    {
        var store: Store = try .open(gpa, io, tmp.dir);
        defer store.close(gpa, io);
        try t.expectEqual(null, try testHash(&store, 5));
        try t.expectEqual(0, try testHash(&store, 100));
    }
    // A pack in another format stays while it fits, and counts toward the
    // limit like any other.
    const other_name = "ffffffffffffffffffffffffffffffff" ++ pack_ext;
    const other_bytes = try gpa.alloc(u8, 1 << 20);
    defer gpa.free(other_bytes);
    @memset(other_bytes, 'Z');
    try store_dir.writeFile(io, .{ .sub_path = other_name, .data = other_bytes });
    try store_dir.setTimestamps(io, other_name, .{ .modify_timestamp = .{ .new = now.addDuration(.fromNanoseconds(-std.time.ns_per_hour)) } });
    {
        var store: Store = try .open(gpa, io, tmp.dir);
        defer store.close(gpa, io);
        try t.expectEqual(1 << 20, store.other_bytes);
    }
    try t.expectEqual(0, (try maintain(gpa, io, store_dir, .{ .trim = false, .now = now, .max_bytes = 2 << 20 })).evicted);
    try t.expectEqual(1, (try maintain(gpa, io, store_dir, .{ .trim = false, .now = now, .max_bytes = 1 << 20 })).evicted);
    try t.expectError(error.FileNotFound, store_dir.statFile(io, other_name, .{}));
    {
        var store: Store = try .open(gpa, io, tmp.dir);
        defer store.close(gpa, io);
        try t.expectEqual(0, try testHash(&store, 100));
    }
    // The global cache's ZIR counts and goes with the packs, by mtime: an
    // hour-old file is evicted before the newer packs, and one unused for
    // `max_unused_ns` is trimmed. Its other files are not candidates.
    try tmp.dir.createDirPath(io, "bs/zir");
    var zd = try tmp.dir.openDir(io, "bs/zir", .{});
    defer zd.close(io);
    const zir_old = "0123456789abcdef0123456789abcdef";
    const zir_new = "fedcba9876543210fedcba9876543210";
    try zd.writeFile(io, .{ .sub_path = zir_old, .data = other_bytes });
    try zd.setTimestamps(io, zir_old, .{ .modify_timestamp = .{ .new = now.addDuration(.fromNanoseconds(-std.time.ns_per_hour)) } });
    try zd.writeFile(io, .{ .sub_path = zir_new, .data = "z" });
    try zd.writeFile(io, .{ .sub_path = "index", .data = other_bytes });
    try t.expectEqual(0, (try maintain(gpa, io, store_dir, .{ .trim = false, .now = now, .max_bytes = 2 << 20 })).evicted);
    try t.expectEqual(1, (try maintain(gpa, io, store_dir, .{ .trim = false, .now = now, .max_bytes = 1 << 20 })).evicted);
    try t.expectError(error.FileNotFound, zd.statFile(io, zir_old, .{}));
    _ = try zd.statFile(io, zir_new, .{});
    const later = now.addDuration(.fromNanoseconds(max_unused_ns + std.time.ns_per_s));
    _ = try maintain(gpa, io, store_dir, .{ .trim = true, .now = later });
    try t.expectError(error.FileNotFound, zd.statFile(io, zir_new, .{}));
    _ = try zd.statFile(io, "index", .{});
}

test "the store's limit holds for ZIR written by builds that commit nothing" {
    const gpa = testing.allocator;
    const io = testing.io;
    const t = testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var store_dir = try tmp.dir.createDirPathOpen(io, "bs/store", .{ .open_options = .{ .iterate = true } });
    defer store_dir.close(io);
    var zd = try tmp.dir.createDirPathOpen(io, "bs/zir", .{});
    defer zd.close(io);
    // No pack, so a commit's estimate sees nothing; 2 MiB of ZIR against a
    // 1.5 MiB limit, the older file written an hour ago.
    const bytes = try gpa.alloc(u8, 1 << 20);
    defer gpa.free(bytes);
    @memset(bytes, 'Z');
    const now = Io.Clock.real.now(io);
    const zir_old = "0123456789abcdef0123456789abcdef";
    const zir_new = "fedcba9876543210fedcba9876543210";
    try zd.writeFile(io, .{ .sub_path = zir_old, .data = bytes });
    try zd.setTimestamps(io, zir_old, .{ .modify_timestamp = .{ .new = now.addDuration(.fromNanoseconds(-std.time.ns_per_hour)) } });
    try zd.writeFile(io, .{ .sub_path = zir_new, .data = bytes });
    // Half-written packs: one that a killed build left, and one in progress.
    const half_old = "0123456789abcdef";
    const half_new = "fedcba9876543210";
    for ([_][]const u8{ half_old, half_new }) |name| try store_dir.writeFile(io, .{ .sub_path = name, .data = "" });
    try store_dir.setTimestamps(io, half_old, .{ .modify_timestamp = .{ .new = now.addDuration(.fromNanoseconds(-2 * std.time.ns_per_day)) } });
    // Due on the first build (no scan yet), not again within the interval.
    try t.expectEqual(1, maintainStale(gpa, io, store_dir, 3 << 19).?.evicted);
    try t.expectError(error.FileNotFound, zd.statFile(io, zir_old, .{}));
    _ = try zd.statFile(io, zir_new, .{});
    try t.expectError(error.FileNotFound, store_dir.statFile(io, half_old, .{}));
    _ = try store_dir.statFile(io, half_new, .{});
    try zd.writeFile(io, .{ .sub_path = zir_old, .data = bytes });
    try t.expectEqual(null, maintainStale(gpa, io, store_dir, 3 << 19));
    try store_dir.setTimestamps(io, "scan", .{ .modify_timestamp = .{ .new = now.addDuration(.fromNanoseconds(-scan_interval_ns)) } });
    try t.expectEqual(1, maintainStale(gpa, io, store_dir, 3 << 19).?.evicted);
}
