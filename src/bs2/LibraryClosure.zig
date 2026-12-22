//! An executable can reuse the remaining library graph as one link input.
//! The caller certifies the application boundary. Check every later source
//! in demand order, stopping at the first changed file, before taking a hit.

const std = @import("std");
const Cache = std.Build.Cache;
const Allocator = std.mem.Allocator;

const atom = @import("atom");
const Data = atom.Data;
const atom_cache = @import("atom_cache");
const import_path = @import("import_path");
const hashContent = @import("source").hashContent;

const Files = @import("Files.zig");
const Runtime = @import("math_symbols.zig").Runtime;

pub const Literals = std.StringHashMapUnmanaged(Location);
pub const Location = struct {
    symbol: []const u8,
    offset: u32 = 0,
    used: bool = true,
    earlier: bool = false,
    fallback: ?*const atom_cache.Literal.Placement = null,
    earlier_fallback: ?*const atom_cache.Literal.Placement = null,
};

pub const Boundary = struct {
    // Reserve a digest that never hits for a group with only a usable tail.
    pub const unavailable: Cache.BinDigest = @splat(0);

    id: Cache.BinDigest,
    units: usize,
    data: usize,
    files: usize,
    reads: Files.Observations = .{},
    literals: []const atom_cache.Literal = &.{},
    reverse: []const atom_cache.Reverse = &.{},

    /// A library literal either reused the first address in the application
    /// or allocated its own. Remember misses too: a later edit can create a
    /// new alias. Borrow bytes from permanent cells, never from the queue.
    pub fn record(cut: *Boundary, arena: Allocator, pool: *const Literals, cells: *const std.array_hash_map.String(Data), full: bool) !void {
        // Discovery owns the list. Its names already live in the snapshot.
        if (cut.reads.membership) |reads| cut.reads.membership = try arena.dupe(atom_cache.Membership, reads);
        if (pool.count() > atom_cache.max_size / @sizeOf(atom_cache.Literal)) return error.RecordTooLarge;
        const entries = try arena.alloc(atom_cache.Literal, pool.count());
        var n: usize = 0;
        var it = pool.iterator();
        while (it.next()) |entry| {
            const loc = entry.value_ptr;
            if (!loc.used and !(full and loc.earlier)) continue;
            const index = cells.getIndex(loc.symbol).?;
            const cell = cells.values()[index];
            const bytes = cell.bytes[loc.offset..][0..entry.key_ptr.len];
            std.debug.assert(std.mem.eql(u8, bytes, entry.key_ptr.*));
            const fallback = if (full and loc.earlier) loc.earlier_fallback else loc.fallback;
            entries[n] = .{
                .bytes = bytes,
                .symbol = cell.name,
                .offset = loc.offset,
                .prefix = index < cut.data,
                .fallback = if (index < cut.data and fallback != null) fallback.?.* else null,
            };
            if (entries[n].fallback) |*f| f.index -= cut.data;
            n += 1;
        }
        cut.literals = entries[0..n];
    }
};

// A miss must be able to resume ordinary discovery without a second read.
pub const source_limit = 32 << 20;

pub fn digest(bytes: []const u8) Cache.BinDigest {
    var h: Cache.HashHelper = .{};
    hashContent(&h, bytes);
    return h.peekBin();
}

/// Keep one alternate set of specializations alongside the original group.
/// A new format string replaces that small prefix, not the shared tail.
pub const Seed = struct {
    target: ?*const Cache.BinDigest = null,
    record: []const u8 = &.{},
    recent: []const u8 = &.{},
    declarations: []const u8 = &.{},
    graph: []const u8 = &.{},
    reached: []const u8 = &.{},
    persistent: ?[]const u8 = null,
    startup: []const u8 = &.{},

    pub const header_size = 20 + @sizeOf(Cache.BinDigest);

    pub fn hasTail(seed: Seed, id: Cache.BinDigest) bool {
        return seed.record.len >= 2 * id.len and std.mem.startsWith(u8, seed.record[id.len..], &id);
    }

    pub fn targetKey(files: *const Files) Cache.BinDigest {
        var h: Cache.HashHelper = .{};
        h.addBytes(files.cpu.model.name);
        h.add(files.abi);
        h.add(files.linux_range.min);
        h.add(files.linux_range.max);
        h.add(files.glibc);
        h.add(files.is_test);
        h.add(files.output_mode);
        h.add(files.single_threaded);
        h.add(files.link_libc);
        h.add(files.pie);
        h.addListOfBytes(files.thread_overrides.keys());
        return h.peekBin();
    }

    pub fn split(bytes: []const u8) Seed {
        if (bytes.len < header_size) return .{};
        const len: usize = std.mem.readInt(u32, bytes[0..4], .little);
        const startup: usize = std.mem.readInt(u32, bytes[4..8], .little);
        const recent: usize = std.mem.readInt(u32, bytes[8..12], .little);
        const graph: usize = std.mem.readInt(u32, bytes[12..16], .little);
        const reached: usize = std.mem.readInt(u32, bytes[16..20], .little);
        const payload = bytes[header_size..];
        if (len > payload.len or startup > payload.len - len or recent > payload.len - len - startup) return .{};
        const rest = payload[len + startup + recent ..];
        if (reached > rest.len or graph > rest.len - reached) return .{};
        return .{
            .target = bytes[20..header_size],
            .record = payload[0..len],
            .startup = payload[len..][0..startup],
            .recent = payload[len + startup ..][0..recent],
            .reached = rest[0..reached],
            .graph = rest[reached..][0..graph],
            .declarations = rest[reached + graph ..],
        };
    }

    pub fn write(out: *std.Io.Writer.Allocating, limit: usize, cut: Boundary, tail: ?Boundary, files: *const Files, math: Runtime, auxv: ?[]const u8, image: atom_cache.Image, part: enum { original, recent }) !void {
        if (tail == null and std.meta.eql(cut.id, Boundary.unavailable)) return;
        if (limit - out.written().len < 2 * cut.id.len) return;
        var inputs: std.ArrayList(atom_cache.Input) = .empty;
        var remaining: usize = source_limit;
        for (files.by_path.values()[cut.files..]) |file| {
            // Compiler-generated inputs are fixed by the enclosing manifest.
            if (std.mem.eql(u8, file.path, import_path.builtin)) continue;
            if (import_path.stdRelative(file.path) == null) return;
            const source = file.program.tree.source;
            if (source.len > remaining) return;
            remaining -= source.len;
            try inputs.append(out.allocator, .{ .path = file.path, .len = @intCast(source.len), .digest = digest(source) });
        }
        if (inputs.items.len == 0 and part == .original) return;
        var group: atom_cache.Group = .{ .membership = cut.reads.membership, .inputs = inputs.items, .literals = cut.literals, .image = image, .runtime = @backingInt(math), .auxv = auxv };
        if (part == .original) if (tail) |t| {
            var skip: usize = 0;
            for (files.by_path.keys()[cut.files..t.files]) |path| {
                if (!std.mem.eql(u8, path, import_path.builtin)) skip += 1;
            }
            group.tail = .{ .inputs = skip, .atoms = t.units - cut.units, .data = t.data - cut.data, .literals = t.literals, .reverse = t.reverse };
        };
        try out.writer.writeAll(&cut.id);
        try out.writer.writeAll(if (tail) |*t| &t.id else &cut.id);
        try group.write(&out.writer, limit - out.written().len);
    }
};

/// Decoded slices borrow the persistent seed or the snapshot's own copy.
pub const Hit = struct {
    record: []const u8,
    recent: []const u8,
    group: atom_cache.Group,
    math: Runtime,

    pub fn open(arena: Allocator, scratch: Allocator, seed: Seed, id: Cache.BinDigest, files: *const Files, pool: *const Literals, tail: bool) !?Hit {
        if (std.meta.eql(id, Boundary.unavailable)) return null;
        if (seed.record.len < 2 * id.len or seed.record.len > atom_cache.max_size) return null;
        const offset: usize = if (tail) id.len else 0;
        const alternate = !std.mem.startsWith(u8, seed.record[offset..], &id);
        if (alternate and (tail or !std.mem.startsWith(u8, seed.recent, &id) or
            !std.mem.startsWith(u8, seed.recent[id.len..], seed.record[id.len .. 2 * id.len]))) return null;
        const record = if (seed.persistent != null) seed.record else try arena.dupe(u8, seed.record);
        const recent = if (seed.persistent != null) seed.recent else try arena.dupe(u8, seed.recent);
        var group = try atom_cache.Group.read(arena, record[2 * id.len ..]);
        if (tail or alternate) {
            const t = group.tail orelse return null;
            if (t.inputs >= group.inputs.len or t.atoms == 0 or t.atoms >= group.image.atoms.len or t.data > group.image.data.len) return null;
            group.inputs = group.inputs[t.inputs..];
            group.image.atoms = group.image.atoms[t.atoms..];
            group.image.data = group.image.data[t.data..];
            group.literals = t.literals;
        }
        const reads: Files.Observations = .{ .membership = group.membership };
        if (!reads.validRoot(files)) return null;
        const math = std.enums.fromInt(Runtime, group.runtime) orelse return null;
        if (group.image.atoms.len == 0 or group.inputs.len == 0) return null;
        if (alternate) {
            var prefix = try atom_cache.Group.read(arena, recent[2 * id.len ..]);
            const observed: Files.Observations = .{ .membership = prefix.membership };
            if (!observed.validRoot(files) or prefix.tail != null or prefix.image.atoms.len == 0) return null;
            if (!try rebind(arena, scratch, &prefix, pool)) return null;
            // Recreate the pool at the second cut. The shared tail can use
            // a literal owned by either the application or the new prefix.
            var expanded = try pool.clone(scratch);
            for (prefix.literals) |literal| {
                if (expanded.contains(literal.bytes)) continue;
                const loc: Location = if (literal.prefix)
                    .{ .symbol = (literal.fallback orelse return null).symbol }
                else
                    .{ .symbol = literal.symbol, .offset = literal.offset };
                try expanded.put(scratch, literal.bytes, loc);
            }
            if (!try rebind(arena, scratch, &group, &expanded)) return null;
            group.inputs = try std.mem.concat(arena, atom_cache.Input, &.{ prefix.inputs, group.inputs });
            group.image.atoms = try std.mem.concat(arena, atom.Atom, &.{ prefix.image.atoms, group.image.atoms });
            group.image.data = try std.mem.concat(arena, Data, &.{ prefix.image.data, group.image.data });
        } else if (!try rebind(arena, scratch, &group, pool)) return null;
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        for (group.inputs) |input| {
            if (import_path.stdRelative(input.path) == null or !import_path.canonical(input.path) or
                !std.mem.endsWith(u8, input.path, ".zig") or files.by_path.contains(input.path)) return null;
            if ((try seen.getOrPut(scratch, input.path)).found_existing) return null;
        }
        return .{ .record = record, .recent = recent, .group = group, .math = math };
    }
};

/// Only Queue.literalName creates these binding-private symbols. The same
/// name survives declaration replay, unlike the original Sema dependencies.
pub fn privateLiteral(symbol: []const u8) bool {
    return std.mem.startsWith(u8, symbol, ":str:") or std.mem.startsWith(u8, symbol, ":str-band:");
}

const Replacements = std.StringHashMapUnmanaged(struct { symbol: []const u8, offset: u32 });

/// The machine code contains relocations, not the addresses of pooled
/// strings. If the first owner changed, replay the storage decision without
/// analyzing its users again. A table can also own non-string addresses at
/// the same symbol, so never replace a table's references wholesale.
fn rebind(arena: Allocator, scratch: Allocator, group: *atom_cache.Group, pool: *const Literals) !bool {
    const Insert = struct {
        placement: atom_cache.Literal.Placement,
        bytes: []const u8,

        const Self = @This();

        fn before(_: void, a: Self, b: Self) bool {
            return a.placement.order < b.placement.order;
        }
    };
    var insertions: std.ArrayList(Insert) = .empty;
    var changes: Replacements = .empty;
    for (group.literals) |literal| {
        const current = pool.get(literal.bytes);
        if (current) |loc| {
            if (literal.prefix and loc.offset == literal.offset and std.mem.eql(u8, loc.symbol, literal.symbol)) continue;
        } else if (!literal.prefix) continue;
        if (literal.offset != 0 or !privateLiteral(literal.symbol)) return false;
        if (current) |loc| {
            try changes.put(scratch, literal.symbol, .{ .symbol = loc.symbol, .offset = loc.offset });
        } else {
            const f = literal.fallback orelse return false;
            try insertions.append(scratch, .{ .placement = f, .bytes = literal.bytes });
            try changes.put(scratch, literal.symbol, .{ .symbol = f.symbol, .offset = 0 });
        }
    }
    if (changes.count() == 0) return true;

    // Keep the seed immutable. The same record can supply both probes and
    // survive another edit, even one that reverses this exact substitution.
    const atoms = try arena.dupe(atom.Atom, group.image.atoms);
    for (atoms) |*a| try retarget(arena, changes, &a.calls);
    const cells = try arena.alloc(Data, group.image.data.len + insertions.items.len);
    std.mem.sortUnstable(Insert, insertions.items, {}, Insert.before);
    var pending = insertions.items;
    var n: usize = 0;
    for (0..group.image.data.len + 1) |i| {
        while (pending.len != 0 and pending[0].placement.index == i) {
            const next = pending[0];
            const storage = try arena.dupeSentinel(u8, next.bytes, 0);
            cells[n] = .rodata(next.placement.symbol, storage[0 .. storage.len + 1], 1);
            n += 1;
            pending = pending[1..];
        }
        if (i == group.image.data.len) break;
        const cell = group.image.data[i];
        if (changes.contains(cell.name)) continue;
        cells[n] = cell;
        try retarget(arena, changes, &cells[n].pointers);
        n += 1;
    }
    if (pending.len != 0) return false;
    group.image = .{ .atoms = atoms, .data = cells[0..n] };
    return true;
}

fn retarget(arena: Allocator, changes: Replacements, refs: anytype) !void {
    const T = std.meta.Elem(@TypeOf(refs.*));
    var copy: ?[]T = null;
    for (refs.*, 0..) |ref, i| {
        const loc = changes.get(ref.target) orelse continue;
        if (copy == null) copy = try arena.dupe(T, refs.*);
        copy.?[i].target = loc.symbol;
        copy.?[i].target_offset = try std.math.add(u32, loc.offset, ref.target_offset);
    }
    if (copy) |c| refs.* = c;
}

/// Failed validation replays only the prefix already read. The compiler
/// consumes each source at the same point as on a cold build, not eagerly.
pub const Probe = struct {
    hit: Hit,
    cursor: usize = 0,
    remaining: usize = source_limit,
    buffered: Files.Inputs = .empty,

    pub fn next(p: *const Probe) []const u8 {
        return p.hit.group.inputs[p.cursor].path;
    }

    pub fn observe(p: *Probe, arena: Allocator, bytes: [:0]const u8, retained: ?Cache.BinDigest) !enum { more, hit, miss } {
        const expected = p.hit.group.inputs[p.cursor];
        if (bytes.len != expected.len or bytes.len > p.remaining or !std.meta.eql(retained orelse digest(bytes), expected.digest)) return .miss;
        p.cursor += 1;
        if (p.cursor == p.hit.group.inputs.len) return .hit;
        p.remaining -= bytes.len;
        try p.buffered.put(arena, expected.path, if (retained != null) bytes else try arena.dupeSentinel(u8, bytes, 0));
        return .more;
    }
};
