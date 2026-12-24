//! Every Atom one compilation last linked, in one append-only file, so a
//! relink reads one mapped file instead of an entry per unit. A build
//! appends the Atoms it regenerated (`append`) and links from the mapping,
//! reading the records in place (`LinkAtoms`); which records are live is recorded in the manifest as
//! `AtomRef`s. Old records stay where they are, so a manifest written
//! before an append still describes the pack; when dead records outgrow
//! live ones, `compactOwn` rewrites the pack with only the live records
//! under a new id that the next manifest records (a lazy build does this
//! when it folds the manifest's log).
//!
//! A pack can also have base packs: global store packs hard-linked into
//! the compilation's directory (`linkBase`), whose entries hold the Atoms
//! of the build that wrote them. A first build writes its Atoms once, to
//! the store, and links the pack it wrote; the link keeps the file alive
//! when the store merges or trims it. `AtomRef.pack` says which pack a
//! record is in. Base packs also hold entry headers, dependencies, and
//! other builds' entries; those count as dead bytes for `shouldCompact`,
//! and `compact` moves every live record into the pack itself.
//!
//! The caller holds the compilation's lock (`cache.lock`).
//!
//! File: `Header`, then atom records (`cache.atoms`), each 16-byte aligned.

const std = @import("std");
const assert = std.debug.assert;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const cache = @import("../cache.zig");
const Hash = cache.Hash;
const Atom = @import("../link/Atom.zig");
const atoms_codec = @import("atoms.zig");

const Pack = @This();

file: Io.File,
/// Random, new for each file; the manifest records which pack it refers to.
id: Hash,
/// File length: where the next record goes.
len: u64,
/// Maps `[0, len)`.
map: Io.File.MemoryMap,
/// Mappings replaced by appends, kept until `close` so atoms read from
/// them stay valid.
retired: std.ArrayList(Io.File.MemoryMap),
/// Base packs, mapped: pack index `i` is `bases.items[i - 1]`.
bases: std.ArrayList(Io.File.MemoryMap),

/// Where a record is: 12 bytes, since a manifest holds one per Atom.
// ast-grep-ignore: public-struct-field-default -- record: the pack itself is pack zero
pub const AtomRef = extern struct {
    /// Offset in 16-byte units, so a pack can grow to 64 GiB.
    offset16: u32,
    len: u32,
    /// 0 for the pack itself, else a base pack.
    pack: u32 = 0,

    pub fn init(off: u64, len: u32) AtomRef {
        return initIn(0, off, len);
    }

    pub fn initIn(pack: u32, off: u64, len: u32) AtomRef {
        assert(off % atoms_codec.alignment == 0);
        return .{ .offset16 = @intCast(off / atoms_codec.alignment), .len = len, .pack = pack };
    }

    pub fn offset(r: AtomRef) u64 {
        return @as(u64, r.offset16) * atoms_codec.alignment;
    }
};

const magic = "ZAPPACK7".*;

const Header = extern struct {
    magic: [8]u8 = magic,
    unused: [8]u8 = @splat(0),
    id: Hash,
};

const sub_path = "pack";

/// Opens the pack in `dir`, or creates an empty one if there is none or it
/// is damaged.
pub fn open(io: Io, dir: Io.Dir) !Pack {
    const file = dir.openFile(io, sub_path, .{ .mode = .read_write }) catch |err| switch (err) {
        error.FileNotFound => return create(io, dir),
        else => |e| return e,
    };
    errdefer file.close(io);
    var header: Header = undefined;
    const len = try file.length(io);
    if (len < @sizeOf(Header) or len % atoms_codec.alignment != 0 or
        try file.readPositionalAll(io, std.mem.asBytes(&header), 0) != @sizeOf(Header) or
        !std.mem.eql(u8, &header.magic, &magic))
    {
        file.close(io);
        return create(io, dir);
    }
    return .{ .file = file, .id = header.id, .len = len, .map = try cache.mapOpenFile(io, file, len, false), .retired = .empty, .bases = .empty };
}

/// Replaces the pack in `dir` with an empty one with a new id.
pub fn create(io: Io, dir: Io.Dir) !Pack {
    var header: Header = .{ .id = undefined };
    io.random(std.mem.asBytes(&header.id));
    try writeEmpty(io, dir, header.id);
    const file = try dir.openFile(io, sub_path, .{ .mode = .read_write });
    errdefer file.close(io);
    return .{ .file = file, .id = header.id, .len = @sizeOf(Header), .map = try cache.mapOpenFile(io, file, @sizeOf(Header), false), .retired = .empty, .bases = .empty };
}

/// Replaces the pack in `dir` with an empty one with id `id`, which a
/// manifest already names.
pub fn writeEmpty(io: Io, dir: Io.Dir, id: Hash) !void {
    const header: Header = .{ .id = id };
    try cache.writeReplace(io, dir, sub_path, &.{std.mem.asBytes(&header)});
}

/// Whether the pack holds no records of its own.
pub fn isEmpty(p: *const Pack) bool {
    return p.len == @sizeOf(Header);
}

pub fn close(p: *Pack, gpa: Allocator, io: Io) void {
    for (p.retired.items) |*m| m.destroy(io);
    p.retired.deinit(gpa);
    for (p.bases.items) |*m| m.destroy(io);
    p.bases.deinit(gpa);
    p.map.destroy(io);
    p.file.close(io);
}

/// Appends `atoms`, each with its entry in `debug` (sorted by `atom`, an
/// index into `atoms`) if it has one, with one write, and stores where each
/// went in `refs`. Append the build's new Atoms at once: each append maps
/// the file again.
pub fn append(p: *Pack, gpa: Allocator, io: Io, atoms: []const Atom, debug: []const Atom.Debug, refs: []AtomRef) !void {
    var total: usize = 0;
    var cursor: atoms_codec.DebugCursor = .{ .debug = debug };
    for (atoms, refs, 0..) |*a, *r, i| {
        const len = atoms_codec.encodedLen(a, cursor.of(i));
        r.* = .init(p.len + total, @intCast(len));
        total += len;
    }
    const buf = try gpa.alignedAlloc(u8, .@"16", total);
    defer gpa.free(buf);
    cursor = .{ .debug = debug };
    for (atoms, refs, 0..) |*a, r, i| atoms_codec.encode(a, cursor.of(i), buf[r.offset() - p.len ..][0..r.len]);
    try p.file.writePositionalAll(io, buf, p.len);
    try p.retired.ensureUnusedCapacity(gpa, 1);
    const map = try cache.mapOpenFile(io, p.file, p.len + total, false);
    p.retired.appendAssumeCapacity(p.map);
    p.map = map;
    p.len += total;
}

pub const DecodeError = atoms_codec.DecodeError;

/// Hard-links `name` from `from` (the global store's directory) into
/// `dir`, or copies it if they are on different file systems. Then maps it
/// as the next base pack and returns its pack index.
pub fn linkBase(p: *Pack, gpa: Allocator, io: Io, from: Io.Dir, name: []const u8, dir: Io.Dir) !u32 {
    from.hardLink(name, dir, name, io, .{}) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        error.CrossDevice, error.OperationUnsupported => try from.copyFile(name, dir, name, io, .{}),
        else => |e| return e,
    };
    return p.addBase(gpa, io, dir, name);
}

/// Maps `name` in `dir` as the next base pack and returns its pack index.
pub fn addBase(p: *Pack, gpa: Allocator, io: Io, dir: Io.Dir, name: []const u8) !u32 {
    try p.bases.ensureUnusedCapacity(gpa, 1);
    const map = try cache.mapFile(io, dir, name) orelse return error.FileNotFound;
    p.bases.appendAssumeCapacity(map);
    return @intCast(p.bases.items.len);
}

/// The bytes of every pack, for `shouldCompact`.
pub fn totalBytes(p: *const Pack) u64 {
    var n: u64 = p.len - @sizeOf(Header);
    for (p.bases.items) |m| n += m.memory.len;
    return n;
}

pub fn record(p: *const Pack, ref: AtomRef) DecodeError![]align(16) const u8 {
    const off = ref.offset();
    const mem: []align(16) const u8, const start: u64 = if (ref.pack == 0)
        .{ p.map.memory[0..p.len], @sizeOf(Header) }
    else if (ref.pack <= p.bases.items.len)
        .{ p.bases.items[ref.pack - 1].memory, 0 }
    else
        return error.CorruptAtom;
    if (off < start or off + ref.len > mem.len) return error.CorruptAtom;
    return @alignCast(mem[off..][0..ref.len]);
}

/// Decodes the record at `ref`, with `arch`'s unwind records. Its slices
/// point into the mapping.
pub fn decode(p: *const Pack, ref: AtomRef, arch: Atom.Unwind.Arch) DecodeError!atoms_codec.Decoded {
    const d = try atoms_codec.decode(try p.record(ref), arch);
    if (d.len != ref.len) return error.CorruptAtom;
    return d;
}

/// Interned debug source paths (see `Manifest.debug_files`): the atom at
/// `refs[i]` has its debug info's path at `names[of[i]]`.
pub const DebugFiles = struct {
    of: []const u32,
    names: []const []const u8,
};

/// The atoms at `refs` as the linker's input (`Elf.linkInput`), read in
/// place from the mapped records: nothing is decoded up front. Valid until
/// `close`, as mappings replaced by `append` or `compact` stay mapped until
/// then. `arch` is the architecture whose unwind records `check` accepts.
/// Free with `LinkAtoms.deinit`.
pub fn linkAtoms(p: *const Pack, gpa: Allocator, arch: Atom.Unwind.Arch, refs: []const AtomRef, debug_atoms: []const u32, files: ?DebugFiles) !LinkAtoms {
    if (files) |f| assert(f.of.len == refs.len);
    const mems = try gpa.alloc([]align(16) const u8, 1 + p.bases.items.len);
    mems[0] = p.map.memory[0..p.len];
    for (mems[1..], p.bases.items) |*m, b| m.* = b.memory;
    return .{ .mems = mems, .arch = arch, .refs = refs, .debug_atoms = debug_atoms, .files = files };
}

/// The linker's input read from mapped packs (see `linkAtoms`), with the
/// declarations of `Elf.AtomSlice`. `check` validates a record once; then
/// `atom` and `debug` build their values from its header without checks.
pub const LinkAtoms = struct {
    /// Each pack's mapped bytes, by pack index.
    mems: []const []align(16) const u8,
    arch: Atom.Unwind.Arch,
    refs: []const AtomRef,
    /// The atoms with debug info, ascending (`Manifest.LinkInput`).
    debug_atoms: []const u32,
    /// Without them, debug paths are the records' own copies.
    files: ?DebugFiles,
    /// The atom at `refs[i]` is named `names[i]`: records keep no names
    /// (`Manifest.atom_names`). Without them, names are empty.
    names: ?[]const []const u8 = null,
    /// The atoms whose records an earlier link of the same packs already
    /// checked (`Incremental.linkFrom`): `check` tests only their bounds.
    /// Packs are append-only and base packs never change, so a record
    /// that was well-formed stays so.
    trusted: ?std.bit_set.Dynamic = null,
    /// What this link puts in place of some atoms. Their records keep what
    /// the build generated.
    swaps: ?*const Atom.Swaps = null,

    pub fn deinit(in: LinkAtoms, gpa: Allocator) void {
        gpa.free(in.mems);
        if (in.trusted) |t| {
            var bits = t;
            bits.deinit(gpa);
        }
    }

    pub inline fn len(in: LinkAtoms) usize {
        return in.refs.len;
    }

    inline fn rec(in: LinkAtoms, i: usize) [*]align(16) const u8 {
        const r = in.refs[i];
        return @alignCast(in.mems[r.pack].ptr + r.offset());
    }

    /// Whether atom `i`'s record lies in its pack and is well-formed,
    /// debug info included (`atoms_codec.check`).
    pub inline fn check(in: LinkAtoms, i: usize) bool {
        const r = in.refs[i];
        if (r.pack >= in.mems.len) return false;
        const mem = in.mems[r.pack];
        const off = r.offset();
        if ((r.pack == 0 and off < @sizeOf(Header)) or off > mem.len or r.len > mem.len - off) return false;
        if (in.trusted) |t| if (t.isSet(i)) return true;
        return atoms_codec.check(@alignCast(mem[off..][0..r.len]), in.arch) == r.len;
    }

    pub inline fn atom(in: LinkAtoms, i: usize) Atom {
        if (in.swaps) |s| if (s.atom(i)) |a| return a.*;
        var a = atoms_codec.view(in.rec(i)).atom;
        if (in.names) |ns| a.name = ns[i];
        return a;
    }

    pub inline fn debugLen(in: LinkAtoms) usize {
        return in.debug_atoms.len;
    }

    pub inline fn debugAtom(in: LinkAtoms, j: usize) u32 {
        return in.debug_atoms[j];
    }

    /// Debug entry `j`, with its interned path. A listed atom whose record
    /// has no debug info, or whose path index is out of range (a damaged
    /// manifest), gets empty debug info rather than a read out of bounds.
    pub inline fn debug(in: LinkAtoms, j: usize) Atom.Debug {
        const i = in.debug_atoms[j];
        var d = atoms_codec.view(in.rec(i)).debug orelse
            return .{ .file = "", .name = "", .base_line = 0, .lines = &.{} };
        if (in.files) |fs| {
            const f = fs.of[i];
            d.file = if (f < fs.names.len) fs.names[f] else "";
        }
        if (in.swaps) |s| if (s.set.isSet(i)) return Atom.Swaps.debugOf(d);
        return d;
    }

    pub inline fn prefetch(in: LinkAtoms, i: usize, comptime keys: bool) void {
        _ = keys;
        const p = in.rec(i);
        @prefetch(p, .{});
        @prefetch(p + 64, .{});
    }

    pub inline fn prefetchDebug(in: LinkAtoms, j: usize) void {
        @prefetch(in.rec(in.debug_atoms[j]), .{});
    }
};

/// Whether dead bytes (records no longer referenced, and the base packs'
/// other contents) outweigh live ones, given the bytes of the records
/// still referenced.
pub fn shouldCompact(p: *const Pack, live_bytes: u64) bool {
    return p.totalBytes() > 2 * live_bytes;
}

pub fn liveBytes(refs: []const AtomRef) u64 {
    var n: u64 = 0;
    for (refs) |r| n += r.len;
    return n;
}

/// Whether the pack's own dead records outgrow its live ones among `refs`,
/// so that `compactOwn` pays off. Base packs are not counted: they are
/// shared with the store, and rewriting their records here would store
/// them twice.
pub fn shouldCompactOwn(p: *const Pack, refs: []const AtomRef) bool {
    return p.len - @sizeOf(Header) > 2 * ownBytes(refs);
}

fn ownBytes(refs: []const AtomRef) u64 {
    var n: u64 = 0;
    for (refs) |r| n += if (r.pack == 0) r.len else 0;
    return n;
}

/// Rewrites the pack with only the records at `refs`, in that order, under
/// a new id, moving records out of base packs, and updates `refs`. Atoms
/// decoded before stay valid until `close`. The caller writes a manifest
/// with the new refs and id, and no base packs, next, then deletes the
/// base packs' links; a manifest left with the old id is ignored, which
/// costs a rebuild from the global store but never a wrong link.
pub fn compact(p: *Pack, gpa: Allocator, io: Io, dir: Io.Dir, refs: []AtomRef) !void {
    return p.rewrite(gpa, io, dir, refs, .all);
}

/// `compact` for the pack's own records only: refs into base packs and
/// the base packs stay as they are.
pub fn compactOwn(p: *Pack, gpa: Allocator, io: Io, dir: Io.Dir, refs: []AtomRef) !void {
    return p.rewrite(gpa, io, dir, refs, .own);
}

fn rewrite(p: *Pack, gpa: Allocator, io: Io, dir: Io.Dir, refs: []AtomRef, scope: enum { all, own }) !void {
    var header: Header = .{ .id = undefined };
    io.random(std.mem.asBytes(&header.id));
    const buf = try gpa.alignedAlloc(u8, .@"16", @sizeOf(Header) + if (scope == .all) liveBytes(refs) else ownBytes(refs));
    defer gpa.free(buf);
    @memcpy(buf[0..@sizeOf(Header)], std.mem.asBytes(&header));
    var off: u64 = @sizeOf(Header);
    for (refs) |*r| {
        if (scope == .own and r.pack != 0) continue;
        @memcpy(buf[off..][0..r.len], try p.record(r.*));
        r.* = .init(off, r.len);
        off += r.len;
    }
    try cache.writeReplace(io, dir, sub_path, &.{buf});
    const file = try dir.openFile(io, sub_path, .{ .mode = .read_write });
    errdefer file.close(io);
    try p.retired.ensureUnusedCapacity(gpa, 1 + p.bases.items.len);
    const map = try cache.mapOpenFile(io, file, buf.len, false);
    p.retired.appendAssumeCapacity(p.map);
    if (scope == .all) {
        p.retired.appendSliceAssumeCapacity(p.bases.items);
        p.bases.clearRetainingCapacity();
    }
    p.file.close(io);
    p.* = .{ .file = file, .id = header.id, .len = buf.len, .map = map, .retired = p.retired, .bases = p.bases };
}

test "append, reopen, decode, and compact" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const atoms = [_]Atom{
        .{ .key = .fromName("a"), .name = "t:a", .section = .text, .bytes = &.{ 0x90, 0xc3 }, .unwind = .{ .kind = .frame_pointer, .saved = 0x5 }, .alignment = .@"1", .zero_fill = 0, .targets = &.{}, .relocs = &.{} },
        .{ .key = .fromName("b"), .name = "t:b", .section = .data, .alignment = .@"8", .bytes = "12345678", .zero_fill = 0, .targets = &.{}, .relocs = &.{}, .unwind = .none },
        .{ .key = .fromName("c"), .name = "t:c", .section = .bss, .zero_fill = 64, .alignment = .@"1", .bytes = &.{}, .targets = &.{}, .relocs = &.{}, .unwind = .none },
    };
    const debug = [_]Atom.Debug{.{ .atom = 0, .file = "t.zig", .name = "a", .base_line = 9, .lines = &.{0x13} }};
    var refs: [3]AtomRef = undefined;
    var id: Hash = undefined;
    {
        var p: Pack = try .open(io, tmp.dir);
        defer p.close(gpa, io);
        id = p.id;
        try p.append(gpa, io, atoms[0..2], &debug, refs[0..2]);
        const a = (try p.decode(refs[0], .x86_64)).atom;
        try p.append(gpa, io, atoms[2..], &.{}, refs[2..]);
        // Decoded before the second append, still valid.
        try atoms_codec.expectEqualAtoms(atoms[0], a);
    }
    var p: Pack = try .open(io, tmp.dir);
    defer p.close(gpa, io);
    try testing.expectEqual(id, p.id);
    // Read in place as the linker's input. Atom a comes second here, and
    // its debug entry takes its file's one interned copy.
    const no_file = std.math.maxInt(u32);
    const names: []const []const u8 = &.{ "x.zig", "t.zig" };
    const order = [_]AtomRef{ refs[1], refs[0], refs[2], .init(p.len, 64), .initIn(1, 0, 64), refs[0] };
    const of = [_]u32{ no_file, 1, no_file, no_file, no_file, no_file };
    const input = try p.linkAtoms(gpa, .x86_64, &order, &.{1}, .{ .of = &of, .names = names });
    defer input.deinit(gpa);
    for ([_]usize{ 1, 0, 2 }, 0..) |e, i| {
        try testing.expect(input.check(i));
        try atoms_codec.expectEqualAtoms(atoms[e], input.atom(i));
    }
    try testing.expectEqual(1, input.debugLen());
    try testing.expectEqual(1, input.debugAtom(0));
    const d = input.debug(0);
    try atoms_codec.expectEqualDebug(&debug[0], &d);
    try testing.expectEqual(names[1].ptr, d.file.ptr);
    // Records keep no names; the manifest supplies them.
    try testing.expectEqualStrings("", input.atom(0).name);
    var named = input;
    named.names = &.{ "x.b", "x.a", "", "", "", "" };
    try testing.expectEqualStrings("x.b", named.atom(0).name);
    try testing.expectEqualStrings("x.a", named.atom(1).name);
    // Past the end of the pack, in a pack that is not there.
    try testing.expect(!input.check(3));
    try testing.expect(!input.check(4));
    // A reference whose length is not its record's.
    var short = order;
    short[5].len -= 16;
    const input_short = try p.linkAtoms(gpa, .x86_64, &short, &.{}, .{ .of = &of, .names = names });
    defer input_short.deinit(gpa);
    try testing.expect(!input_short.check(5));
    try testing.expectError(error.CorruptAtom, p.decode(.init(p.len, 64), .x86_64));

    // Only b and a are live, in that order.
    var live = [_]AtomRef{ refs[1], refs[0] };
    try testing.expect(!p.shouldCompact(liveBytes(&live)));
    try testing.expect(p.shouldCompact(liveBytes(live[0..1])));
    try p.compact(gpa, io, tmp.dir, &live);
    try testing.expect(p.id != id);
    try testing.expectEqual(32 + liveBytes(&live), p.len);
    try atoms_codec.expectEqualAtoms(atoms[1], (try p.decode(live[0], .x86_64)).atom);
    const a = try p.decode(live[1], .x86_64);
    try atoms_codec.expectEqualAtoms(atoms[0], a.atom);
    try atoms_codec.expectEqualDebug(&debug[0], &a.debug.?);
    // Read before compaction, still valid.
    try atoms_codec.expectEqualAtoms(atoms[2], input.atom(2));
}

test "base packs are linked, decoded, and compacted away" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const store_dir = try tmp.dir.createDirPathOpen(io, "store", .{});
    defer store_dir.close(io);
    const dir = try tmp.dir.createDirPathOpen(io, "c", .{});
    defer dir.close(io);

    // A store pack: 48 bytes of something else, then a record.
    const atom: Atom = .{ .key = .fromName("f"), .name = "t:f", .section = .text, .bytes = &.{ 0x90, 0x90, 0x90, 0xc3 }, .alignment = .@"1", .zero_fill = 0, .targets = &.{}, .relocs = &.{}, .unwind = .none };
    const debug: Atom.Debug = .{ .file = "t.zig", .name = "f", .base_line = 1, .lines = &.{1} };
    const len = atoms_codec.encodedLen(&atom, &debug);
    const bytes = try gpa.alloc(u8, 48 + len);
    defer gpa.free(bytes);
    @memset(bytes[0..48], 0x77);
    atoms_codec.encode(&atom, &debug, bytes[48..]);
    try store_dir.writeFile(io, .{ .sub_path = "p1.zsp", .data = bytes });

    var p: Pack = try .open(io, dir);
    defer p.close(gpa, io);
    try testing.expectEqual(1, try p.linkBase(gpa, io, store_dir, "p1.zsp", dir));
    // The link outlives the store's name.
    try store_dir.deleteFile(io, "p1.zsp");
    var refs = [_]AtomRef{.initIn(1, 48, @intCast(len))};
    const d = try p.decode(refs[0], .x86_64);
    try atoms_codec.expectEqualAtoms(atom, d.atom);
    try atoms_codec.expectEqualDebug(&debug, &d.debug.?);
    try testing.expectError(error.CorruptAtom, p.decode(.initIn(2, 0, 64), .x86_64));

    // Compacting the pack's own records leaves the base's alone and drops
    // the two dead own records.
    var own: [1]AtomRef = undefined;
    for (0..3) |_| try p.append(gpa, io, &.{atom}, &.{}, &own);
    var both = [_]AtomRef{ refs[0], own[0] };
    try testing.expect(p.shouldCompactOwn(&both));
    try p.compactOwn(gpa, io, dir, &both);
    try testing.expectEqual(refs[0], both[0]);
    try testing.expectEqual(AtomRef.init(@sizeOf(Header), own[0].len), both[1]);
    try testing.expectEqual(@sizeOf(Header) + own[0].len, p.len);
    try testing.expectEqual(1, p.bases.items.len);
    try testing.expect(!p.shouldCompactOwn(&both));
    try atoms_codec.expectEqualAtoms(atom, (try p.decode(both[0], .x86_64)).atom);
    try atoms_codec.expectEqualAtoms(atom, (try p.decode(both[1], .x86_64)).atom);

    // 48 foreign bytes against `len` live ones: not yet worth compacting.
    try testing.expect(!p.shouldCompact(liveBytes(&refs)));
    try p.compact(gpa, io, dir, &refs);
    try testing.expectEqual(0, refs[0].pack);
    try testing.expectEqual(0, p.bases.items.len);
    try atoms_codec.expectEqualAtoms(atom, (try p.decode(refs[0], .x86_64)).atom);
}
