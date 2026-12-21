//! An executable can reuse the remaining library graph as one link input.
//! The caller certifies the application boundary. Check every later source
//! in demand order, stopping at the first changed file, before taking a hit.

const std = @import("std");
const Cache = std.Build.Cache;
const Allocator = std.mem.Allocator;

const Data = @import("atom").Data;
const atom_cache = @import("atom_cache");
const import_path = @import("import_path");

const Files = @import("Files.zig");
const Runtime = @import("math_symbols.zig").Runtime;

pub const Literals = std.StringHashMapUnmanaged(struct {
    symbol: []const u8,
    offset: u32 = 0,
    used: bool = true,
});

pub const Boundary = struct {
    id: Cache.BinDigest,
    units: usize,
    data: usize,
    files: usize,
    literals: []const atom_cache.Literal = &.{},

    /// A library literal either reused the first address in the application
    /// or allocated its own. Remember misses too: a later edit can create a
    /// new alias. Borrow bytes from permanent cells, never from the queue.
    pub fn record(cut: *Boundary, arena: Allocator, pool: *const Literals, cells: *const std.array_hash_map.String(Data)) !void {
        if (pool.count() > atom_cache.max_size / @sizeOf(atom_cache.Literal)) return error.RecordTooLarge;
        const entries = try arena.alloc(atom_cache.Literal, pool.count());
        var n: usize = 0;
        var it = pool.iterator();
        while (it.next()) |entry| {
            const loc = entry.value_ptr;
            if (!loc.used) continue;
            const index = cells.getIndex(loc.symbol).?;
            const cell = cells.values()[index];
            const bytes = cell.bytes[loc.offset..][0..entry.key_ptr.len];
            std.debug.assert(std.mem.eql(u8, bytes, entry.key_ptr.*));
            entries[n] = .{
                .bytes = bytes,
                .prefix = if (index < cut.data) .{ .symbol = cell.name, .offset = loc.offset } else null,
            };
            n += 1;
        }
        cut.literals = entries[0..n];
    }
};

const source_limit = 32 << 20;

fn digest(bytes: []const u8) Cache.BinDigest {
    var h: Cache.HashHelper = .{};
    h.addBytes(bytes);
    return h.peekBin();
}

/// The four-byte length separates the optional group from independent
/// declaration records. Either can miss without invalidating the other.
pub const Seed = struct {
    record: []const u8 = &.{},
    declarations: []const u8 = &.{},

    pub fn split(bytes: []const u8) Seed {
        if (bytes.len < 4) return .{};
        const len = std.mem.readInt(u32, bytes[0..4], .little);
        if (len > bytes.len - 4) return .{};
        return .{ .record = bytes[4..][0..len], .declarations = bytes[4 + @as(usize, len) ..] };
    }

    pub fn write(out: *std.Io.Writer.Allocating, limit: usize, cut: Boundary, files: *const Files, math: Runtime, auxv: ?[]const u8, image: atom_cache.Image) !void {
        if (limit < 4 + cut.id.len) return;
        var inputs: std.ArrayList(atom_cache.Input) = .empty;
        var remaining: usize = source_limit;
        for (files.by_path.values()[cut.files..]) |file| {
            // Compiler-generated inputs are fixed by the enclosing manifest.
            if (std.mem.eql(u8, file.path, import_path.builtin)) continue;
            if (import_path.stdRelative(file.path) == null) return;
            const source = file.program.tree.source;
            if (source.len > remaining) return;
            remaining -= source.len;
            try inputs.append(out.allocator, .{ .path = file.path, .digest = digest(source) });
        }
        if (inputs.items.len == 0) return;
        const group: atom_cache.Group = .{ .inputs = inputs.items, .literals = cut.literals, .image = image, .runtime = @backingInt(math), .auxv = auxv };
        try out.writer.writeAll(&cut.id);
        try group.write(&out.writer, limit - 4 - cut.id.len);
    }
};

/// The snapshot owns both the record and the slices decoded from it.
pub const Hit = struct {
    record: []const u8,
    group: atom_cache.Group,
    math: Runtime,

    pub fn open(arena: Allocator, scratch: Allocator, record: []const u8, id: Cache.BinDigest, files: *const Files, pool: *const Literals) !?Hit {
        if (!std.mem.startsWith(u8, record, &id) or record.len > atom_cache.max_size) return null;
        const owned = try arena.dupe(u8, record);
        const group = try atom_cache.Group.read(arena, owned[id.len..]);
        const math = std.enums.fromInt(Runtime, group.runtime) orelse return null;
        if (group.image.atoms.len == 0 or group.inputs.len == 0) return null;
        for (group.literals) |literal| {
            const current = pool.get(literal.bytes);
            if (literal.prefix) |expected| {
                const loc = current orelse return null;
                if (loc.offset != expected.offset or !std.mem.eql(u8, loc.symbol, expected.symbol)) return null;
            } else if (current != null) return null;
        }
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        for (group.inputs) |input| {
            if (import_path.stdRelative(input.path) == null or !import_path.canonical(input.path) or
                !std.mem.endsWith(u8, input.path, ".zig") or files.by_path.contains(input.path)) return null;
            if ((try seen.getOrPut(scratch, input.path)).found_existing) return null;
        }
        return .{ .record = owned, .group = group, .math = math };
    }
};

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

    pub fn observe(p: *Probe, arena: Allocator, bytes: [:0]const u8) !enum { more, hit, miss } {
        const expected = p.hit.group.inputs[p.cursor];
        if (bytes.len > p.remaining or !std.meta.eql(digest(bytes), expected.digest)) return .miss;
        p.cursor += 1;
        if (p.cursor == p.hit.group.inputs.len) return .hit;
        p.remaining -= bytes.len;
        try p.buffered.put(arena, expected.path, try arena.dupeSentinel(u8, bytes, 0));
        return .more;
    }
};
