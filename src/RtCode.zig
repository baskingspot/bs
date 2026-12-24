//! compiler_rt's functions as LLVM optimizes them, for the programs that bs
//! compiles. Upstream Zig builds compiler_rt in ReleaseFast for a Debug
//! program too; a program whose time goes to `@exp` or `@sin` shows it.
//!
//! Upstream zig compiles compiler_rt to an object when bs is built, and bs
//! carries it (`rtCode` in build.zig). Analysis, CodeGen and the caches do not
//! know: they go on with the code that bs's backend makes of compiler_rt. The
//! link swaps in LLVM's (`Atom.Swaps`), so what resolves to compiler_rt is
//! decided as before. A function that cannot go alone into a program keeps
//! bs's code, and so do all of them for a CPU without the object's features or
//! a lib directory whose sources are not the ones bs was built from.

const std = @import("std");
const elf = std.elf;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;
const build_options = @import("build_options");

const rt_code = @import("rt_code");

const cache = @import("cache.zig");
const compilation = @import("compilation.zig");
const exports = @import("compiler_rt_exports.zig").exports;
const Atom = @import("link/Atom.zig");
const ElfInput = @import("link/ElfInput.zig");
const ElfObject = @import("link/ElfObject.zig");
const options_mod = @import("options.zig");
const ToolRecord = @import("ToolRecord.zig");
const Entry = ToolRecord.Entry;
const Zcu = @import("Zcu.zig");

const RtCode = @This();

object: ElfInput.Object,
/// The object's functions, by the symbol of bs's code for each
/// (`Zcu.compilerRtKey`): indexes into `object.syms`.
by_symbol: std.AutoHashMapUnmanaged(Atom.SymbolKey, u32),

/// The code to swap into `job`'s output, in `arena`, or null if its
/// functions all keep bs's.
pub fn init(arena: Allocator, io: Io, job: *const compilation.Job) !?RtCode {
    const opts = &job.opts;
    if (opts.bs_target != .x86_64_linux or opts.c_only) return null;
    if (!opts.cpu.hasAll(.x86, &.{ .cmov, .sse2, .x87 })) return null;
    if (!try pristine(arena, io, job.zig_lib_dir, job.cache_dirs.global)) return null;
    return try fromObject(arena, rt_code.object);
}

fn fromObject(arena: Allocator, bytes: []const u8) !RtCode {
    var r: RtCode = .{ .object = try ElfInput.parseObject(arena, "compiler_rt.o", bytes), .by_symbol = .empty };
    const o = &r.object;
    var defined: std.StringHashMapUnmanaged(u32) = .empty;
    for (o.syms[o.first_global..], o.first_global..) |sym, i| {
        if (sym.st_shndx != elf.SHN_UNDEF and sym.st_shndx < o.shdrs.len) try defined.put(arena, o.symName(sym), @intCast(i));
    }
    try r.by_symbol.ensureTotalCapacity(arena, exports.len);
    for (exports) |e| {
        const sym = defined.get(e[0]) orelse continue;
        var buf: [128]u8 = undefined;
        const gop = r.by_symbol.getOrPutAssumeCapacity(.fromName(Zcu.compilerRtKey(&buf, e[1], e[2])));
        if (!gop.found_existing) gop.value_ptr.* = sym;
    }
    return r;
}

/// What a link of `len` atoms swaps: `atoms` are the functions among them that
/// `by_symbol` has, at `indexes`. The caller adds the debug info that its
/// input wants (`Atom.Swaps.debug`).
pub fn swaps(r: *const RtCode, arena: Allocator, len: usize, indexes: []const usize, atoms: []const Atom) !*Atom.Swaps {
    const s = try arena.create(Atom.Swaps);
    s.* = try .init(arena, len);
    for (indexes, atoms) |i, a| if (try code(arena, &r.object, r.by_symbol.get(a.key).?)) |c| try s.put(arena, i, a, c);
    return s;
}

/// A section, or the constant at `offset` of a section of equal constants.
const Piece = struct { section: u32, offset: u32 };

/// The function at symbol `root` with all that it reaches, the function
/// first, or null if that cannot be one read-only atom: it has variables or
/// absolute addresses.
fn code(arena: Allocator, o: *const ElfInput.Object, root: u32) !?Atom.Code {
    if (o.syms[root].st_value != 0) return null;
    var places: std.array_hash_map.Auto(Piece, usize) = .empty;
    var out: std.ArrayList(u8) = .empty;
    var alignment: std.mem.Alignment = .@"1";
    const Fixup = struct { at: usize, piece: usize, offset: i64 };
    var fixups: std.ArrayList(Fixup) = .empty;
    try places.put(arena, .{ .section = o.syms[root].st_shndx, .offset = 0 }, 0);
    var next: usize = 0;
    while (next < places.count()) : (next += 1) {
        const piece = places.keys()[next];
        const sh = o.shdrs[piece.section];
        if (sh.sh_flags & elf.SHF_ALLOC == 0 or sh.sh_flags & (elf.SHF_WRITE | elf.SHF_TLS) != 0 or sh.sh_type == elf.SHT_NOBITS) return null;
        const section = o.sectionBytes(piece.section);
        const a: std.mem.Alignment = .fromByteUnits(@max(sh.sh_addralign, 1));
        alignment = alignment.max(a);
        try out.appendNTimes(arena, 0xcc, a.forward(out.items.len) - out.items.len);
        const place = out.items.len;
        places.values()[next] = place;
        try out.appendSlice(arena, if (sh.sh_flags & elf.SHF_MERGE != 0) section[piece.offset..][0..sh.sh_entsize] else section);
        if (o.rela_of[piece.section] == 0) continue;
        for (std.mem.bytesAsSlice(elf.Elf64_Rela, o.sectionBytes(o.rela_of[piece.section]))) |rel| {
            switch (@as(elf.R_X86_64, @fromBackingInt(rel.r_type()))) {
                .PC32, .PLT32 => {},
                else => return null,
            }
            if (rel.r_sym() >= o.syms.len or rel.r_offset + 4 > section.len) return error.InvalidObject;
            const sym = o.syms[rel.r_sym()];
            if (sym.st_shndx == elf.SHN_UNDEF or sym.st_shndx >= o.shdrs.len) return null;
            const target = o.shdrs[sym.st_shndx];
            var to: Piece = .{ .section = sym.st_shndx, .offset = 0 };
            if (target.sh_flags & elf.SHF_MERGE != 0) {
                // A reference to the section does not say which constant.
                if (sym.st_type() == elf.STT_SECTION or target.sh_flags & elf.SHF_STRINGS != 0) return null;
                to.offset = @intCast(sym.st_value - sym.st_value % target.sh_entsize);
                if (to.offset + target.sh_entsize > target.sh_size) return error.InvalidObject;
            }
            const gop = try places.getOrPut(arena, to);
            if (!gop.found_existing) gop.value_ptr.* = 0;
            try fixups.append(arena, .{ .at = place + rel.r_offset, .piece = gop.index, .offset = @as(i64, @intCast(sym.st_value - to.offset)) + rel.r_addend });
        }
    }
    for (fixups.items) |f| {
        const to = @as(i64, @intCast(places.values()[f.piece])) + f.offset;
        std.mem.writeInt(i32, out.items[f.at..][0..4], @intCast(to - @as(i64, @intCast(f.at))), .little);
    }
    return .{ .bytes = out.items, .alignment = alignment };
}

/// Whether the files of `lib` that the object was compiled from
/// (`rt_code.sources`) are the ones bs was built with. `<global
/// cache>/bs/o/<hash>/rt` has their stats when they last were, so that a build
/// reads none of them.
fn pristine(arena: Allocator, io: Io, lib: []const u8, global: []const u8) !bool {
    const cwd = Io.Dir.cwd();
    const start_ns = Io.Clock.real.now(io).toNanoseconds();
    const at = try arena.print("{s}/bs/o/{x:0>32}/rt", .{ global, cache.hash(5, lib) });
    var entries: [rt_code.sources.len]Entry = undefined;
    const bytes = std.mem.sliceAsBytes(&entries);
    const recorded = if (cwd.readFile(io, at, bytes)) |r| r.len == bytes.len else |err| switch (err) {
        error.Canceled => |e| return e,
        else => false,
    };
    var changed = false;
    for (&rt_code.sources, &entries) |*s, *e| {
        const path = try Io.Dir.path.join(arena, &.{ lib, s[0] });
        const st = cwd.statFile(io, path, .{}) catch |err| return if (err == error.Canceled) error.Canceled else false;
        // Another bs's record may be of other contents.
        if (recorded and e.hash == std.mem.readInt(u128, &s[1], .little) and e.matches(st)) continue;
        const text = cwd.readFileAlloc(io, path, arena, .limited(1 << 28)) catch |err| switch (err) {
            error.Canceled, error.OutOfMemory => |x| return x,
            else => return false,
        };
        var digest: [16]u8 = undefined;
        std.crypto.hash.Blake3.hash(text, &digest, .{});
        if (!std.mem.eql(u8, &digest, &s[1])) return false;
        e.* = ToolRecord.entry(st, std.mem.readInt(u128, &digest, .little), 0, start_ns);
        changed = true;
    }
    if (changed) {
        cwd.createDirPath(io, Io.Dir.path.dirname(at).?) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
        cache.writeReplace(io, cwd, at, &.{bytes}) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
    } else cache.setTimestamps(io, cwd, at, .{ .access_timestamp = .now, .modify_timestamp = .now }) catch {}; // ziglint-ignore: Z026 -- cache upkeep is best effort
    return true;
}

test "a function's code takes what it reaches with it, or the function keeps bs's" {
    const gpa = testing.allocator;
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();
    // call g; call g; add eax, [k]; ret
    const f: Atom.SymbolKey = .fromName("f");
    const g: Atom.SymbolKey = .fromName("g");
    const k: Atom.SymbolKey = .fromName("k");
    const f_code = [_]u8{ 0xe8, 0, 0, 0, 0, 0xe8, 0, 0, 0, 0, 0x03, 0x05, 0, 0, 0, 0, 0xc3 };
    const g_code = [_]u8{ 0xb8, 40, 0, 0, 0, 0xc3 };
    const constant = [_]u8{ 2, 0, 0, 0 };
    const f_atom: Atom = .{ .key = f, .name = "f", .section = .text, .alignment = .@"16", .bytes = &f_code, .targets = &.{ g, k }, .relocs = &.{ .init(1, .x86_64_pc32, 0, -4), .init(6, .x86_64_pc32, 0, -4), .init(12, .x86_64_pc32, 1, -4) }, .zero_fill = 0, .unwind = .none };
    const g_atom: Atom = .{ .key = g, .name = "g", .section = .text, .alignment = .@"32", .bytes = &g_code, .targets = &.{}, .relocs = &.{}, .zero_fill = 0, .unwind = .none };
    const k_atom: Atom = .{ .key = k, .name = "k", .section = .rodata, .alignment = .@"4", .bytes = &constant, .targets = &.{}, .relocs = &.{}, .zero_fill = 0, .unwind = .none };
    const symbols: ElfObject.Symbols = .{ .exports = &.{.{ .key = f, .name = "f" }}, .imports = &.{} };
    const of = struct {
        fn of(a: Allocator, atoms: []const Atom, s: ElfObject.Symbols) !?Atom.Code {
            const o = try ElfInput.parseObject(a, "o", try ElfObject.emit(a, testing.io, atoms, .{ .entry = null }, s));
            for (o.syms, 0..) |sym, i| if (std.mem.eql(u8, o.symName(sym), "f")) return code(a, &o, @intCast(i));
            unreachable;
        }
    }.of;
    const blob = (try of(arena, &.{ f_atom, g_atom, k_atom }, symbols)).?;
    try testing.expectEqual(.@"32", blob.alignment);
    const lands = struct {
        fn at(bytes: []const u8, field: usize) usize {
            return @intCast(@as(i64, @intCast(field + 4)) + std.mem.readInt(i32, bytes[field..][0..4], .little));
        }
    }.at;
    for ([_]usize{ 1, 6 }) |call| {
        const at = lands(blob.bytes, call);
        try testing.expect(std.mem.isAligned(at, 32));
        try testing.expectEqualStrings(&g_code, blob.bytes[at..][0..g_code.len]);
    }
    try testing.expectEqualStrings(&constant, blob.bytes[lands(blob.bytes, 12)..][0..4]);

    var variable = k_atom;
    variable.section = .data;
    try testing.expectEqual(null, try of(arena, &.{ f_atom, g_atom, variable }, symbols));
    var address = k_atom;
    address.alignment = .@"8";
    address.bytes = &@as([8]u8, @splat(0));
    address.targets = &.{f};
    address.relocs = &.{.init(0, .x86_64_abs64, 0, 0)};
    try testing.expectEqual(null, try of(arena, &.{ f_atom, g_atom, address }, symbols));
    var foreign = symbols;
    foreign.imports = &.{.{ .key = g, .name = "printf" }};
    try testing.expectEqual(null, try of(arena, &.{ f_atom, k_atom }, foreign));

    // What bs carries: all of compiler_rt but variables and the atomics that
    // lock, each function small, though LLVM pools the constants of all of
    // them.
    const r = try fromObject(arena, rt_code.object);
    var kept: usize = 0;
    var it = r.by_symbol.valueIterator();
    while (it.next()) |sym| {
        const c = try code(arena, &r.object, sym.*) orelse {
            kept += 1;
            continue;
        };
        try testing.expect(c.bytes.len < 20 << 10);
    }
    try testing.expect(r.by_symbol.count() > 400 and kept < 25);
}

test "an edited lib directory keeps bs's code" {
    const io = testing.io;
    var scratch: std.heap.ArenaAllocator = .init(testing.allocator);
    defer scratch.deinit();
    const arena = scratch.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try Io.Dir.path.join(arena, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    for (rt_code.sources) |s| {
        if (Io.Dir.path.dirname(s[0])) |d| try tmp.dir.createDirPath(io, d);
        try tmp.dir.writeFile(io, .{ .sub_path = s[0], .data = try Io.Dir.cwd().readFileAlloc(io, try Io.Dir.path.join(arena, &.{ build_options.zig_lib_dir, s[0] }), arena, .unlimited) });
    }
    // The second time from the record.
    for (0..2) |_| try testing.expect(try pristine(arena, io, root, root));
    const name = "compiler_rt/sin.zig";
    const text = try tmp.dir.readFileAlloc(io, name, arena, .unlimited);
    const edited = try arena.dupe(u8, text);
    edited[edited.len - 2] ^= 1;
    try tmp.dir.writeFile(io, .{ .sub_path = name, .data = edited });
    try testing.expect(!try pristine(arena, io, root, root));
    try tmp.dir.writeFile(io, .{ .sub_path = name, .data = text });
    try testing.expect(try pristine(arena, io, root, root));
    try tmp.dir.deleteFile(io, name);
    try testing.expect(!try pristine(arena, io, root, root));
}
