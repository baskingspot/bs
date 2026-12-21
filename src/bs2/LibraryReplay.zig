//! Reuse a library body only after seeing the same ordered library inputs.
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

const Locator = @import("DeclLocator.zig");
const Files = @import("Files.zig");
const Sema = @import("Sema.zig");

pub const Prefix = struct {
    hash: Cache.HashHelper = .{},
    count: usize = 0,
    // Stop accumulating optional transcripts long before a large application
    // could retain a whole lowering arena's worth of them per declaration.
    remaining: usize = 4 << 20,

    pub fn key(p: *Prefix, files: *const Files, decl: Files.Decl, quota: u32) ?Cache.BinDigest {
        if (import_path.stdRelative(decl.file.path) == null or files.is_test or files.embeds.count() != 0) return null;
        _ = Locator.save(decl) orelse return null;
        // The owner and its methods can read any earlier library file. A
        // library import cannot select an application module except via root.
        for (files.by_path.values()[p.count..files.observed]) |file| {
            if (import_path.library(file.path) == null) continue;
            p.hash.addBytes(file.path);
            p.hash.addBytes(file.program.tree.source);
        }
        p.count = files.observed;
        var hash = p.hash;
        hash.addBytes(decl.file.path);
        hash.addBytes(decl.symbol);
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
const Demand = struct { file: []const u8, symbol: []const u8, quota: u32, locator: ?Locator };
const Reference = struct { kind: enum { call, address, literal }, offset: u32, value: []const u8 };

pub const Transcript = struct {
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
            const file = library(files, v.file) orelse return null;
            const zir = &file.program.zir;
            if (v.container >= zir.instructions.len) return null;
            const inst: Inst.Index = @fromBackingInt(v.container);
            if (namespace.containerIndex(zir, inst.toRef()) == null) return null;
        }
        for (t.demands) |d| {
            const file = library(files, d.file) orelse return null;
            if (d.locator) |locator| _ = locator.resolve(file, d.symbol) orelse return null;
        }
        var end: usize = 0;
        for (t.references) |r| {
            if (r.offset < end or r.offset > code_len or code_len - r.offset < 4) return null;
            end = @as(usize, r.offset) + 4;
            if (r.kind != .literal and r.value.len == 0) return null;
        }
        return t;
    }

    fn library(files: *const Files, path: []const u8) ?*const Files.File {
        if (import_path.stdRelative(path) == null) return null;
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

    pub fn start(id: Cache.BinDigest, sema: *const Sema) ?Recorder {
        const o = sema.files.observations;
        if (sema.files.embeds.count() != 0 or o.root or o.error_codes or sema.evaluation.reads_error_codes or sema.export_aliases.count() != 0 or
            sema.bindings.items.len > Writer.limit / @sizeOf(Reference) or
            !std.meta.eql(sema.output_facts, Sema.OutputFacts.empty)) return null;
        for (sema.bindings.items) |b| {
            if (b.dependency.require_outputs.len != 0) return null;
            switch (b.dependency.kind) {
                .call => if (b.decl.decl.linkage == .@"extern") return null,
                .string => |str| if (str != .literal or b.dependency.target != null) return null,
                else => return null,
            }
        }
        for (sema.queries.items) |b| if (b.dependency.export_name != null) return null;
        return .{ .id = id, .arena = sema.arena, .files = sema.files };
    }

    pub fn visit(r: *Recorder, index: usize, container: Inst.Index, name: ?[]const u8) void {
        if (r.failed or (index == 0 and container == .main_struct_inst)) return;
        const file = r.files.by_path.values()[index];
        if (import_path.stdRelative(file.path) == null or r.seen.count() >= Writer.limit / @sizeOf(Visit)) {
            r.failed = true;
            return;
        }
        // An executable does not discover tests. A file without checks has
        // no first-visit effects; nested owners can still have @exports.
        if (container == .main_struct_inst and file.program.checks.len == 0) return;
        const prior = r.seen.getOrPut(r.arena, .{ index, container }) catch {
            r.failed = true;
            return;
        };
        if (prior.found_existing) return;
        if (container != .main_struct_inst) {
            const zir = &file.program.zir;
            for (zir.typeDecls(container)) |i| {
                const decl = zir.getDeclaration(i);
                if (decl.linkage == .@"export" or decl.kind == .@"comptime") break;
            } else return;
        }
        r.visits.append(r.arena, .{ .file = file.path, .container = @backingInt(container), .name = name }) catch {
            r.failed = true;
        };
    }

    pub fn demand(r: *Recorder, decl: Files.Decl, quota: u32) void {
        if (r.failed) return;
        if (import_path.stdRelative(decl.file.path) == null or r.demands.items.len >= Writer.limit / @sizeOf(Demand)) {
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
            .locator = Locator.save(decl),
        }) catch {
            r.failed = true;
        };
    }

    pub fn save(r: *const Recorder, arena: Allocator, sema: *const Sema, relocations: []const TextReloc, remaining: *usize) ?Saved {
        if (r.failed or r.files.observations.root or r.files.observations.error_codes) return null;
        const references = r.arena.alloc(Reference, relocations.len) catch return null;
        for (references, relocations, sema.bindings.items) |*ref, rel, b| {
            const kind = b.dependency.kind;
            ref.* = .{
                .kind = if (kind == .string) .literal else if (rel.kind == .code_address) .address else .call,
                .offset = @intCast(rel.offset),
                .value = if (kind == .string) kind.string.literal else rel.target,
            };
        }
        const trace: Transcript = .{
            .membership = r.files.observations.membership,
            .visits = r.visits.items,
            .demands = r.demands.items,
            .references = references,
        };
        var w: Writer = .{ .out = .init(r.arena) };
        w.put(trace) catch return null;
        if (w.out.written().len > @min(Writer.limit, remaining.*)) return null;
        const bytes = arena.dupe(u8, w.out.written()) catch return null;
        remaining.* -= bytes.len;
        return .{ .id = r.id, .bytes = bytes };
    }
};

// Compiler-local records: only byte slices, counted arrays, optionals,
// u32 indices and one-byte tags. No process pointers or struct padding.
const Writer = struct {
    out: std.Io.Writer.Allocating,

    fn put(w: *Writer, value: anytype) !void {
        const T = @TypeOf(value);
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

    fn take(r: *Reader, n: usize) ![]const u8 {
        if (n > r.bytes.len) return error.InvalidRecord;
        const slice = r.bytes[0..n];
        r.bytes = r.bytes[n..];
        return slice;
    }

    fn get(r: *Reader, comptime T: type) !T {
        switch (@typeInfo(T)) {
            .@"struct" => |s| {
                var value: T = undefined;
                inline for (s.field_names) |name| @field(value, name) = try r.get(@FieldType(T, name));
                return value;
            },
            .pointer => |p| {
                const n = try r.get(u32);
                if (T == []const u8) return r.take(n);
                if (n > r.remaining / @sizeOf(p.child) or n > r.bytes.len) return error.InvalidRecord;
                r.remaining -= n * @sizeOf(p.child);
                const items = try r.arena.alloc(p.child, n);
                for (items) |*item| item.* = try r.get(p.child);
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
