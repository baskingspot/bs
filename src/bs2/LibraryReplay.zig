//! Reuse a library body only after seeing the same set of library inputs.
//! A changed application may reach it through a different path. Replay its
//! namespace visits and demands, never the previous queue's reachability.

const std = @import("std");
const Cache = std.Build.Cache;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const TextReloc = @import("atom").TextReloc;
const Inst = @import("frontend").Zir.Inst;
const import_path = @import("import_path");
const namespace = @import("local_namespace");

const Table = @import("constant_data.zig").Table;
const Locator = @import("DeclLocator.zig");
const Files = @import("Files.zig");
const Sema = @import("Sema.zig");

pub const Prefix = struct {
    hash: Cache.HashHelper = .{},
    inputs: std.ArrayList(Cache.BinDigest) = .empty,
    modules: []Cache.HashHelper = &.{},
    root: ?Cache.BinDigest = null,
    count: usize = 0,
    // Stop accumulating optional transcripts long before a large application
    // could retain a whole lowering arena's worth of them per declaration.
    remaining: usize = 4 << 20,

    fn order(a: Cache.BinDigest, b: Cache.BinDigest) std.math.Order {
        return std.mem.order(u8, &a, &b);
    }

    // A library can read a root option whose initializer uses any named
    // dependency. Guard those inputs only for bodies that read root values.
    // Relative application imports still veto recording.
    pub fn rootKey(p: *Prefix, files: *const Files) ?[]const u8 {
        if (files.observed != p.count or files.zon.count() != 0 or files.embeds.count() != 0) return null;
        if (p.root == null) {
            var h: Cache.HashHelper = .{};
            const file = files.by_path.values()[0];
            h.addBytes(files.root_module);
            h.addBytes(file.path);
            h.addBytes(file.program.tree.source);
            h.addListOfBytes(files.modules.keys());
            for (files.modules.values(), p.modules) |module, inputs| {
                h.addBytes(module.root);
                h.addListOfBytes(module.deps.keys());
                h.addListOfBytes(module.deps.values());
                h.addBytes(&inputs.peekBin());
            }
            p.root = h.peekBin();
        }
        return &p.root.?;
    }

    pub fn key(p: *Prefix, scratch: Allocator, files: *const Files, decl: Files.Decl, quota: u32) ?Cache.BinDigest {
        const named = import_path.named(decl.file.path);
        if (named == null and import_path.stdRelative(decl.file.path) == null) return null;
        if (files.is_test or files.embeds.count() != 0) return null;
        if (named != null and files.zon.count() != 0) return null;
        const target = Locator.Target.capture(scratch, files, decl) orelse return null;
        // Hash each source once. Discovery order can change error numbers,
        // but Recorder rejects folded codes and replay relocates by name.
        if (p.count != files.observed) {
            const added = files.by_path.values()[p.count..files.observed];
            const arena = files.discovery.?.arena;
            p.inputs.ensureUnusedCapacity(arena, added.len) catch return null;
            if (p.modules.len == 0 and files.modules.count() != 0) {
                p.modules = arena.alloc(Cache.HashHelper, files.modules.count()) catch return null;
                @memset(p.modules, .{});
            }
            for (added) |file| {
                if (import_path.named(file.path)) |n| {
                    const module = &p.modules[files.modules.getIndex(n.module) orelse continue];
                    module.addBytes(file.path);
                    module.addBytes(file.program.tree.source);
                    continue;
                }
                if (import_path.library(file.path) == null) continue;
                var input: Cache.HashHelper = .{};
                input.addBytes(file.path);
                input.addBytes(file.program.tree.source);
                const digest = input.peekBin();
                const index = std.sort.lowerBound(Cache.BinDigest, p.inputs.items, digest, order);
                p.inputs.insertAssumeCapacity(index, digest);
            }
            p.count = files.observed;
            p.root = null;
            p.hash = .{};
            p.hash.addBytes(std.mem.sliceAsBytes(p.inputs.items));
        }
        var hash = p.hash;
        // A dependency can see std and its own transitive imports, not
        // siblings selected by the application. Guard the aliases as well
        // as the sources: two already observed modules can trade names.
        if (named) |n| {
            var reachable: std.array_hash_map.String(void) = .empty;
            reachable.put(scratch, n.module, {}) catch return null;
            var i: usize = 0;
            while (i < reachable.count()) : (i += 1) {
                const name = reachable.keys()[i];
                const index = files.modules.getIndex(name) orelse return null;
                if (index == 0) return null;
                const module = &files.modules.values()[index];
                hash.addBytes(module.root);
                hash.addBytes(&p.modules[index].peekBin());
                hash.add(module.deps.count());
                for (module.deps.keys(), module.deps.values()) |alias, target_name| {
                    hash.addBytes(alias);
                    hash.addBytes(target_name);
                    reachable.put(scratch, target_name, {}) catch return null;
                }
            }
        }
        hash.addBytes(decl.file.path);
        hash.addBytes(decl.symbol);
        // The same qualified method can be reached through a receiver or
        // a namespace. Only the latter necessarily has a lookup parent.
        hash.add(target.locator.root);
        hash.add(target.locator.member != null);
        if (target.locator.member) |m| {
            hash.add(m.owner);
            hash.add(m.slot);
            hash.add(m.has_parent);
            hash.add(m.has_file);
        }
        hash.addBytes(target.arguments);
        hash.add(quota);
        return hash.peekBin();
    }
};

pub const Saved = struct {
    id: Cache.BinDigest,
    bytes: []const u8,
};

// An unrelated application import can change every file index.
const Visit = struct { file: []const u8, container: u32, name: ?[]const u8 };
const Demand = struct { file: []const u8, symbol: []const u8, quota: u32, target: ?Locator.Target };
const Reference = struct {
    kind: enum { call, address, literal, aggregate, error_name, error_base, error_strings },
    offset: u32,
    value: []const u8,
    table: ?*const Table = null,
};

const SlotKind = enum { interior, descriptor, callback, named };

pub const Transcript = struct {
    root: ?[]const u8 = null,
    membership: @FieldType(Files.Observations, "membership"),
    visits: []const Visit,
    demands: []const Demand,
    references: []const Reference,

    /// Resolve every input before mutating discovery. Symbols borrow bytes,
    /// so the caller must retain the encoded record for the whole snapshot.
    pub fn read(scratch: Allocator, bytes: []const u8, files: *const Files, code_len: usize) ?Transcript {
        if (bytes.len > Writer.limit) return null;
        var reader: Reader = .{ .arena = scratch, .bytes = bytes, .remaining = 16 * bytes.len };
        const t = reader.get(Transcript) catch return null;
        if (reader.bytes.len != 0) return null;
        const seen: Files.Observations = .{ .membership = t.membership };
        if (!seen.validRoot(files)) return null;
        for (t.visits) |v| {
            if (import_path.isMain(v.file)) {
                if (v.container != @backingInt(Inst.Index.main_struct_inst) or !files.by_path.contains(v.file)) return null;
                continue;
            }
            const file = library(files, v.file) orelse return null;
            const zir = &file.program.zir;
            if (v.container >= zir.instructions.len) return null;
            const inst: Inst.Index = @fromBackingInt(v.container);
            if (namespace.containerIndex(zir, inst.toRef()) == null) return null;
        }
        for (t.demands) |d| {
            if (import_path.isMain(d.file)) {
                if (d.target != null or !files.by_path.contains(d.file)) return null;
            } else _ = library(files, d.file) orelse return null;
        }
        var end: usize = 0;
        for (t.references) |r| {
            if (r.offset < end or r.offset > code_len or code_len - r.offset < 4) return null;
            end = @as(usize, r.offset) + 4;
            switch (r.kind) {
                .literal => {},
                .error_base, .error_strings => if (r.value.len != 0) return null,
                else => if (r.value.len == 0) return null,
            }
            if ((r.kind == .aggregate) != (r.table != null)) return null;
            if (r.table != null and std.mem.findScalar(u8, r.value, 0) != null) return null;
        }
        return t;
    }

    fn library(files: *const Files, path: []const u8) ?*const Files.File {
        if (import_path.stdRelative(path) == null and import_path.named(path) == null) return null;
        const index = files.by_path.getIndex(path) orelse return null;
        if (index >= files.observed) return null;
        return files.by_path.values()[index];
    }
};

/// Scratch data survives only the current body. An unsupported effect turns
/// recording off without affecting analysis or publication of other units.
pub const Recorder = struct {
    arena: Allocator,
    files: *const Files,
    id: Cache.BinDigest,
    visits: std.ArrayList(Visit) = .empty,
    demands: std.ArrayList(Demand) = .empty,
    seen: std.AutoHashMapUnmanaged(struct { usize, Inst.Index }, void) = .empty,
    failed: bool = false,
    named: bool = false,
    application: bool = false,

    fn covered(r: *const Recorder, path: []const u8) bool {
        if (r.application) return import_path.isMain(path);
        return import_path.stdRelative(path) != null or (r.named and import_path.named(path) != null);
    }

    pub fn start(id: Cache.BinDigest, sema: *const Sema) ?Recorder {
        const o = sema.files.observations;
        const application = import_path.isMain(sema.caller.file.path);
        if (sema.files.embeds.count() != 0 or (o.sibling and !application) or o.error_codes or sema.evaluation.reads_error_codes or sema.export_aliases.count() != 0 or
            sema.bindings.items.len > Writer.limit / @sizeOf(Reference) or
            !std.meta.eql(sema.output_facts, Sema.OutputFacts.empty)) return null;
        for (sema.bindings.items) |b| {
            if (b.dependency.require_outputs.len != 0) return null;
            switch (b.dependency.kind) {
                .call => if (b.decl.decl.linkage == .@"extern") return null,
                .string => |str| if (str != .literal or b.dependency.target != null) return null,
                .literal_aggregate => |table| if (table.public != null or b.dependency.is_tls) return null,
                .error_name, .error_base, .error_strings => {},
                else => return null,
            }
        }
        for (sema.queries.items) |b| if (b.dependency.export_name != null) return null;
        const file = sema.caller.file;
        return .{
            .id = id,
            .arena = sema.arena,
            .files = sema.files,
            .named = import_path.named(file.path) != null,
            .application = application,
        };
    }

    pub fn visit(r: *Recorder, index: usize, container: Inst.Index, name: ?[]const u8) void {
        if (r.failed or (index == 0 and container == .main_struct_inst)) return;
        const file = r.files.by_path.values()[index];
        if (!r.covered(file.path) or (r.application and container != .main_struct_inst) or r.seen.count() >= Writer.limit / @sizeOf(Visit)) {
            r.failed = true;
            return;
        }
        // The next library boundary compares every visited namespace, even
        // those without checks or exports. Replay the same set on a body hit.
        const prior = r.seen.getOrPut(r.arena, .{ index, container }) catch {
            r.failed = true;
            return;
        };
        if (prior.found_existing) return;
        r.visits.append(r.arena, .{ .file = file.path, .container = @backingInt(container), .name = name }) catch {
            r.failed = true;
        };
    }

    pub fn demand(r: *Recorder, decl: Files.Decl, quota: u32) void {
        if (r.failed) return;
        const valid = r.covered(decl.file.path) and (!r.application or (decl.instance.len == 0 and decl.enclosing == null));
        if (!valid or r.demands.items.len >= Writer.limit / @sizeOf(Demand)) {
            r.failed = true;
            return;
        }
        if (r.demands.getLastOrNull()) |last| {
            if (quota <= last.quota and std.mem.eql(u8, decl.symbol, last.symbol)) return;
        }
        r.demands.append(r.arena, .{
            .file = decl.file.path,
            .symbol = decl.symbol,
            .quota = quota,
            // The graph permits application declarations to change slots.
            .target = if (r.application) null else Locator.Target.capture(r.arena, r.files, decl),
        }) catch {
            r.failed = true;
        };
    }

    pub fn save(r: *const Recorder, arena: Allocator, sema: *const Sema, relocations: []const TextReloc, prefix: *Prefix) ?Saved {
        if (r.failed or (r.files.observations.sibling and !r.application) or r.files.observations.error_codes) return null;
        const references = r.arena.alloc(Reference, relocations.len) catch return null;
        for (references, relocations, sema.bindings.items) |*ref, rel, *b| {
            const kind = &b.dependency.kind;
            ref.* = .{
                .kind = switch (kind.*) {
                    .string => .literal,
                    .literal_aggregate => .aggregate,
                    .error_name => .error_name,
                    .error_base => .error_base,
                    .error_strings => .error_strings,
                    else => if (rel.kind == .code_address) .address else .call,
                },
                .offset = @intCast(rel.offset),
                .value = switch (kind.*) {
                    .string => |str| str.literal,
                    .error_name => |name| name,
                    .error_base, .error_strings => "",
                    else => rel.target,
                },
                .table = if (kind.* == .literal_aggregate) &kind.literal_aggregate else null,
            };
        }
        const trace: Transcript = .{
            // ApplicationGraph guards individual application reads, even
            // across relative imports. Library bodies need the whole root.
            .root = if (!r.application and r.files.observations.root) prefix.rootKey(r.files) orelse return null else null,
            .membership = r.files.observations.membership,
            .visits = r.visits.items,
            .demands = r.demands.items,
            .references = references,
        };
        var w: Writer = .{ .out = .init(r.arena), .queries = sema.queries.items, .demands = trace.demands };
        w.put(trace) catch return null;
        if (w.out.written().len > @min(Writer.limit, prefix.remaining)) return null;
        const bytes = arena.dupe(u8, w.out.written()) catch return null;
        prefix.remaining -= bytes.len;
        return .{ .id = r.id, .bytes = bytes };
    }
};

// Compiler-local records: only byte slices, counted arrays, optionals,
// u32 indices and one-byte tags. No process pointers or struct padding.
const Writer = struct {
    out: std.Io.Writer.Allocating,
    queries: []const Sema.Binding = &.{},
    demands: []const Demand = &.{},
    callback_indices: std.StringHashMapUnmanaged(u32) = .empty,
    tables: std.StringHashMapUnmanaged(void) = .empty,

    // Preserve initializer order, including default callbacks after explicit
    // fields. Queue.table sorts the finished pointers only after interning.
    fn table(w: *Writer, t: *const Table, child: bool) anyerror!void {
        if (t.public != null or t.slots.len > limit / 9) return error.UnsupportedTable;
        try w.put(t.bytes);
        try w.put(t.alignment);
        try w.put(@as(u32, @intCast(t.slots.len)));
        for (t.slots) |slot| {
            if (w.out.written().len >= limit) return error.TooLarge;
            try w.put(slot.offset);
            switch (slot.target) {
                .interior => |offset| {
                    try w.put(@as(SlotKind, if (slot.string_descriptor) .descriptor else .interior));
                    try w.put(offset);
                },
                .callback, .evaluated => {
                    const symbol = if (slot.target == .callback) w.queries[slot.target.callback].decl.symbol else slot.target.evaluated;
                    // A table may contain thousands of callbacks. Index only
                    // bodies that need the mapping from query to demand.
                    if (w.callback_indices.count() == 0) {
                        for (w.demands, 0..) |d, i| try w.callback_indices.put(w.out.allocator, d.symbol, @intCast(i));
                    }
                    try w.put(SlotKind.callback);
                    try w.put(w.callback_indices.get(symbol) orelse return error.UnsupportedTable);
                },
                // A mutable global belongs to its own unit, not to this record.
                .data => return error.UnsupportedTable,
                .named => |named| {
                    if (child or named.offset != 0) return error.UnsupportedTable;
                    try w.put(SlotKind.named);
                    try w.put(named.table.symbol orelse return error.UnsupportedTable);
                    try w.table(named.table, true);
                },
                .sibling => return error.UnsupportedTable,
            }
        }
    }

    fn put(w: *Writer, input: anytype) !void {
        const T = @TypeOf(input);
        var value = input;
        if (T == *const Table) return w.table(value, false);
        // A relocation to an already defined cell needs only its name. Keep
        // tables with slots in full: their children have initializer effects.
        if (T == Reference and value.kind == .aggregate) if (value.table) |t| {
            if (t.slots.len == 0 and (try w.tables.getOrPut(w.out.allocator, value.value)).found_existing)
                value.table = null;
        };
        const out = &w.out.writer;
        switch (@typeInfo(T)) {
            .@"struct" => |s| inline for (s.field_names) |name| try w.put(@field(value, name)),
            .pointer => {
                if (value.len > limit -| w.out.written().len) return error.TooLarge;
                try w.put(@as(u32, @intCast(value.len)));
                if (T == []const u8) return out.writeAll(value);
                for (value) |item| try w.put(item);
            },
            .optional => {
                try w.put(value != null);
                if (value) |v| try w.put(v);
            },
            .bool => try out.writeByte(@intFromBool(value)),
            .@"enum" => try out.writeByte(@backingInt(value)),
            .int => try out.writeInt(T, value, .little),
            else => unreachable,
        }
    }

    const limit = 256 << 10;
};

const Reader = struct {
    arena: Allocator,
    bytes: []const u8,
    remaining: usize,
    demands: []const Demand = &.{},
    tables: std.StringHashMapUnmanaged(*const Table) = .empty,

    fn table(r: *Reader, name: ?[]const u8) anyerror!*const Table {
        const bytes = try r.get([]const u8);
        const alignment = try r.get(u32);
        const n = try r.get(u32);
        if (bytes.len == 0 or alignment == 0 or !std.math.isPowerOfTwo(alignment) or
            n > bytes.len / 8 or n > r.bytes.len / 9 or n > r.remaining / @sizeOf(Table.Slot)) return error.InvalidRecord;
        r.remaining -= n * @sizeOf(Table.Slot);
        const slots = try r.arena.alloc(Table.Slot, n);
        const used: []bool = if (n == 0) &.{} else try r.arena.alloc(bool, bytes.len);
        @memset(used, false);
        for (slots) |*slot| {
            const offset = try r.get(u32);
            const kind = try r.get(SlotKind);
            const width: usize = if (kind == .descriptor) 16 else 8;
            if (offset > bytes.len or width > bytes.len - offset) return error.InvalidRecord;
            for (used[offset..][0..width]) |*occupied| {
                if (occupied.*) return error.InvalidRecord;
                occupied.* = true;
            }
            slot.* = .{ .offset = offset, .string_descriptor = kind == .descriptor, .target = switch (kind) {
                .interior, .descriptor => blk: {
                    const target = try r.get(u32);
                    if (target >= bytes.len) return error.InvalidRecord;
                    if (kind == .descriptor) {
                        const len = std.mem.readInt(u64, bytes[offset + 8 ..][0..8], .little);
                        if (len >= bytes.len - target or bytes[target + len] != 0) return error.InvalidRecord;
                    }
                    break :blk .{ .interior = target };
                },
                .callback => blk: {
                    const i = try r.get(u32);
                    if (i >= r.demands.len) return error.InvalidRecord;
                    const symbol = r.demands[i].symbol;
                    if (symbol.len == 0 or std.mem.findScalar(u8, symbol, 0) != null) return error.InvalidRecord;
                    break :blk .{ .evaluated = symbol };
                },
                .named => blk: {
                    const symbol = try r.get([]const u8);
                    if (name != null or symbol.len == 0 or std.mem.findScalar(u8, symbol, 0) != null) return error.InvalidRecord;
                    break :blk .{ .named = .{ .table = try r.table(symbol) } };
                },
            } };
        }
        const t = try r.arena.create(Table);
        t.* = .{ .bytes = bytes, .alignment = alignment, .symbol = name, .slots = slots };
        return t;
    }

    fn take(r: *Reader, n: usize) ![]const u8 {
        if (n > r.bytes.len) return error.InvalidRecord;
        const slice = r.bytes[0..n];
        r.bytes = r.bytes[n..];
        return slice;
    }

    fn get(r: *Reader, comptime T: type) !T {
        if (T == *const Table) return r.table(null);
        switch (@typeInfo(T)) {
            .@"struct" => |s| {
                var value: T = undefined;
                inline for (s.field_names) |name| @field(value, name) = try r.get(@FieldType(T, name));
                if (T == Reference and value.kind == .aggregate) {
                    if (value.table) |t| {
                        if (t.slots.len == 0) try r.tables.put(r.arena, value.value, t);
                    } else value.table = r.tables.get(value.value) orelse return error.InvalidRecord;
                }
                return value;
            },
            .pointer => |p| {
                const n = try r.get(u32);
                if (T == []const u8) return r.take(n);
                if (n > r.remaining / @sizeOf(p.child) or n > r.bytes.len) return error.InvalidRecord;
                r.remaining -= n * @sizeOf(p.child);
                const items = try r.arena.alloc(p.child, n);
                for (items) |*item| item.* = try r.get(p.child);
                if (T == []const Demand) r.demands = items;
                return items;
            },
            .optional => |o| return if (try r.get(bool)) try r.get(o.child) else null,
            .bool => return switch (try r.get(u8)) {
                0 => false,
                1 => true,
                else => error.InvalidRecord,
            },
            .@"enum" => return std.enums.fromInt(T, try r.get(u8)) orelse error.InvalidRecord,
            .int => return std.mem.readInt(T, (try r.take(@sizeOf(T)))[0..@sizeOf(T)], .little),
            else => unreachable,
        }
    }
};

test "library replay rejects malformed aggregate slots before discovery" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var data: [26]u8 = @splat(0);
    data[24] = 'a';
    for ([_]struct { u32, u32, u8, bool }{
        .{ 16, 24, 1, true },
        .{ 12, 24, 1, false }, // overlaps the descriptor length
        .{ 19, 24, 1, false }, // partial pointer
        .{ 16, 24, 2, false }, // no trailing zero
        .{ 16, 26, 1, false }, // outside the table
    }) |case| {
        const offset, const target, const len, const valid = case;
        data[8] = len;
        const slots = [_]Table.Slot{
            .{ .offset = offset, .target = .{ .interior = 0 } },
            .{ .offset = 0, .target = .{ .interior = target }, .string_descriptor = true },
        };
        const table: Table = .{ .alignment = 8, .bytes = &data, .slots = &slots };
        const refs = [_]Reference{.{ .kind = .aggregate, .value = "table", .offset = 0, .table = &table }};
        const trace: Transcript = .{ .membership = null, .visits = &.{}, .demands = &.{}, .references = &refs };
        var w: Writer = .{ .out = .init(a) };
        try w.put(trace);
        const bytes = w.out.written();
        const result = Transcript.read(a, bytes, &.empty, 4);
        if (valid) {
            try testing.expectEqualDeep(table, result.?.references[0].table.?.*);
            for (0..bytes.len) |i| try testing.expect(Transcript.read(a, bytes[0..i], &.empty, 4) == null);
        } else try testing.expect(result == null);
    }
}

test "library replay stores one definition for repeated reads of a named table" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try a.alloc(u8, Writer.limit / 2);
    @memset(data, 43);
    const table: Table = .{ .alignment = 4, .bytes = data, .slots = &.{} };
    var refs = [_]Reference{
        .{ .kind = .aggregate, .offset = 0, .value = "rows", .table = &table },
        .{ .kind = .literal, .offset = 4, .value = "rows" },
        .{ .kind = .aggregate, .offset = 8, .value = "rows", .table = &table },
    };
    const trace: Transcript = .{ .membership = null, .visits = &.{}, .demands = &.{}, .references = &refs };
    var w: Writer = .{ .out = .init(a) };
    try w.put(trace);
    try testing.expectEqualDeep(trace, Transcript.read(a, w.out.written(), &.empty, 12).?);
    // A literal with the same spelling is not a table definition.
    refs[0].value = "other";
    refs[2].table = null;
    w = .{ .out = .init(a) };
    try w.put(trace);
    try testing.expect(Transcript.read(a, w.out.written(), &.empty, 12) == null);
}

test "library replay requires complete and disjoint relocations within code" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var refs = [_]Reference{
        .{ .kind = .literal, .offset = 2, .value = "" },
        .{ .kind = .address, .offset = 6, .value = "target" },
    };
    const trace: Transcript = .{ .membership = null, .visits = &.{}, .demands = &.{}, .references = &refs };
    var w: Writer = .{ .out = .init(a) };
    try w.put(trace);
    const bytes = w.out.written();
    try testing.expectEqualDeep(trace, Transcript.read(a, bytes, &.empty, 10).?);
    for (0..bytes.len) |i| try testing.expect(Transcript.read(a, bytes[0..i], &.empty, 10) == null);
    try testing.expect(Transcript.read(a, bytes, &.empty, 9) == null);
    try w.out.writer.writeByte(0);
    try testing.expect(Transcript.read(a, w.out.written(), &.empty, 10) == null);
    refs[1].offset = 5;
    w = .{ .out = .init(a) };
    try w.put(trace);
    try testing.expect(Transcript.read(a, w.out.written(), &.empty, 10) == null);
    try testing.expect(Transcript.read(testing.failing_allocator, "\x00\xff\xff\xff\xff", &.empty, 10) == null);
}
