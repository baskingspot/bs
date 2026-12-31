//! The dynamic sections of an x86_64 ELF shared object (`bs build-lib
//! -dynamic`), which `Elf` lays out and writes when `Options.dynamic` is
//! set: .dynsym, .dynstr, .hash, .gnu.hash, the .plt stubs, and .dynamic.
//! See "Position-independent code and shared libraries" in
//! docs/slop/architecture.md.
//!
//! Everything here depends only on the exports' and imports' names, so it
//! is built before layout; only the defined symbols' values, which need
//! addresses, are filled in afterwards (`writeSymbols`).
//!
//! .dynsym holds the null symbol, the imports (undefined) in input order,
//! then the exports with default or protected visibility, ordered by GNU
//! hash bucket as .gnu.hash requires. A version script's named nodes
//! (`Options.versions`) become .gnu.version_d, as lld writes it, and each
//! export's .gnu.version entry names its node. Binding is eager: each import has a
//! GOT slot, which an R_X86_64_GLOB_DAT fills at load time, and a PLT stub
//! that jumps through it, so the output needs no lazy-binding machinery.

const std = @import("std");
const assert = std.debug.assert;
const elf = std.elf;
const Allocator = std.mem.Allocator;

const a64 = @import("aarch64.zig");
const Atom = @import("Atom.zig");
const SymbolKey = Atom.SymbolKey;

/// A symbol the output defines for other modules: the atom `key` (or a
/// part of it), as `name`.
// ast-grep-ignore: public-struct-field-default -- record: flags from its declaration
pub const Export = struct {
    key: SymbolKey,
    name: []const u8,
    /// Where in the atom the symbol is, and its size, if not the whole
    /// atom: an input object's symbol in its section's atom.
    offset: u64 = 0,
    size: ?u64 = null,
    weak: bool = false,
    visibility: std.lang.SymbolVisibility = .default,
    /// Its .gnu.version index: `VER_NDX.GLOBAL` (unversioned), or 2 and
    /// on for `Options.versions.names`.
    version: u16 = @backingInt(elf.VER_NDX.GLOBAL),
    /// The version an object binds it to with `.symver`: `@` and the name
    /// for the default one, else the name.
    bound: ?[]const u8 = null,
    /// In an executable: the atom is a copy of a library's data object,
    /// which the loader fills from the library's (R_X86_64_COPY), and
    /// which every module then uses, the library too. Versioned as the
    /// import it replaces (`Import.version` and `Import.library`).
    copy: ?Copy = null,

    // ast-grep-ignore: public-struct-field-default -- flag: not an alias unless told
    pub const Copy = struct {
        version: ?[]const u8,
        library: u32,
        /// Another name of an earlier export's copy, which the library
        /// defines at the same address (`environ` and `__environ`): it
        /// gets a symbol but no relocation of its own.
        alias: bool = false,
        /// The atom is not a copy but a stub that jumps to the library's
        /// function, whose address non-PIC code takes: every module uses
        /// the stub's address as the function's. Its symbol is undefined
        /// with a value, which the loader binds every reference to but
        /// the stub's own slot (R_X86_64_JUMP_SLOT).
        stub: bool = false,
    };
};

/// A symbol the output references and another module defines. Relocations
/// name it by `key`, which no atom may have.
// ast-grep-ignore: public-struct-field-default -- record: flags from its declaration
pub const Import = struct {
    key: SymbolKey,
    name: []const u8,
    weak: bool = false,
    /// Reached PC-relative, so the final link must define it in its module
    /// (STV_HIDDEN, and R_X86_64_PC32 rather than PLT32). Only objects
    /// have hidden imports.
    hidden: bool = false,
    /// A thread-local (STT_TLS): in an executable, reached through slots
    /// the loader writes with TPOFF64 relocations.
    tls: bool = false,
    /// A function in the library that defines it (STT_FUNC), or data
    /// (STT_OBJECT), as lld writes them; otherwise STT_NOTYPE, as for a
    /// weak name nothing defines.
    func: bool = false,
    object: bool = false,
    /// With glibc: the symbol version the import binds to
    /// (`GLIBC_2.2.5`), or null for none, and the index in
    /// `Options.needed` of the library that defines it.
    version: ?[]const u8 = null,
    library: u32 = 0,
};

/// What makes an image a shared object.
// ast-grep-ignore: public-struct-field-default -- options bag: the dynamic section's knobs
pub const Options = struct {
    exports: []const Export = &.{},
    imports: []const Import = &.{},
    /// DT_SONAME, or null for none.
    soname: ?[]const u8 = null,
    /// DT_RUNPATH, directories separated by ':', or null for none.
    runpath: ?[]const u8 = null,
    /// A dynamically linked executable (ET_EXEC) rather than a shared
    /// object: PT_INTERP names `interp`, and the image is not
    /// position-independent. Its extern slots are its GOT, so imports get
    /// neither PLT stubs nor GOT slots: only an absolute relocation to an
    /// import needs the loader.
    interp: ?[]const u8 = null,
    /// The libraries the image links (DT_NEEDED), which imports with a
    /// version name (.gnu.version, .gnu.version_r): an executable's or a
    /// shared object's that links glibc.
    needed: []const []const u8 = &.{},
    /// A version script's named nodes, the versions the exports are
    /// defined in (.gnu.version_d).
    versions: ?Versions = null,

    pub const Versions = struct {
        /// The base definition's name, index 1: the soname, else the
        /// file's name, as lld's.
        base: []const u8,
        /// The nodes, index 2 and on, in the script's order.
        names: []const []const u8,
    };

    pub fn executable(o: *const Options) bool {
        return o.interp != null;
    }
};

/// The key of `_DYNAMIC`, the address of .dynamic, which the linker
/// defines (std.dynamic_library reads it through a weak hidden extern).
pub const dynamic_key: SymbolKey = .fromName("link._DYNAMIC");

/// One PLT stub per import: on x86_64 `jmp [rip + slot]` and a 2-byte
/// nop; on aarch64 `adrp x16, slot; ldr x17, [x16, :lo12:slot]; br x17;
/// nop`, as lld's entries use x16 and x17.
pub fn pltEntrySize(arch: Atom.Unwind.Arch) u32 {
    return if (arch == .aarch64) 16 else 8;
}

// ast-grep-ignore: public-struct-field-default -- accumulator: offsets filled when written
pub const Tables = struct {
    /// Indices in `Options.exports` of the exports in .dynsym, in .dynsym
    /// order, after the imports.
    exports: []const u32,
    n_imports: u32,
    dynstr: []const u8,
    /// Offset in `dynstr` of each symbol after the null one.
    names: []const u32,
    soname: ?u32,
    runpath: ?u32 = null,
    hash: []const u8,
    gnu_hash: []const u8,
    /// An executable's: the offset in `dynstr` of each needed library, and
    /// .gnu.version and .gnu.version_r (empty without versioned imports).
    needed: []const u32 = &.{},
    versym: []const u8 = &.{},
    verneed: []const u8 = &.{},
    verneed_count: u32 = 0,
    /// .gnu.version_d, with `Options.versions`.
    verdef: []const u8 = &.{},
    verdef_count: u32 = 0,

    pub fn symbolCount(t: *const Tables) u32 {
        return 1 + t.n_imports + @as(u32, @intCast(t.exports.len));
    }

    pub fn dynsymSize(t: *const Tables) u64 {
        return @as(u64, t.symbolCount()) * @sizeOf(elf.Elf64.Sym);
    }
};

/// Builds the tables that depend only on names, in `arena`.
pub fn tables(arena: Allocator, o: Options) Allocator.Error!Tables {
    var exports: std.ArrayList(u32) = .empty;
    for (o.exports, 0..) |x, i| {
        if (x.visibility == .hidden) continue;
        try exports.append(arena, @intCast(i));
    }
    const n_imports: u32 = @intCast(o.imports.len);
    const n_syms: u32 = 1 + n_imports + @as(u32, @intCast(exports.items.len));

    // .gnu.hash: the exports sorted by bucket (stably, so the order is the
    // input's within a bucket).
    const n_buckets: u32 = @max(1, @as(u32, @intCast(exports.items.len / 4)));
    const hashes = try arena.alloc(u32, o.exports.len);
    for (exports.items) |i| hashes[i] = gnuHash(o.exports[i].name);
    const Ctx = struct {
        hashes: []const u32,
        n_buckets: u32,
        const Self = @This();
        fn lessThan(c: Self, a: u32, b: u32) bool {
            const ba = c.hashes[a] % c.n_buckets;
            const bb = c.hashes[b] % c.n_buckets;
            return ba < bb or (ba == bb and a < b);
        }
    };
    std.mem.sort(u32, exports.items, Ctx{ .hashes = hashes, .n_buckets = n_buckets }, Ctx.lessThan);

    // .dynstr: the null string, the soname and the runpath, then the
    // names.
    var dynstr: std.ArrayList(u8) = .empty;
    try dynstr.append(arena, 0);
    var soname: ?u32 = null;
    var runpath: ?u32 = null;
    for ([_]?[]const u8{ o.soname, o.runpath }, [_]*?u32{ &soname, &runpath }) |str, off| if (str) |s| {
        off.* = @intCast(dynstr.items.len);
        try dynstr.appendSlice(arena, s);
        try dynstr.append(arena, 0);
    };
    const needed = try arena.alloc(u32, o.needed.len);
    for (needed, o.needed) |*off, lib| {
        off.* = @intCast(dynstr.items.len);
        try dynstr.appendSlice(arena, lib);
        try dynstr.append(arena, 0);
    }
    const names = try arena.alloc(u32, n_syms - 1);
    for (o.imports, 0..) |imp, k| {
        names[k] = @intCast(dynstr.items.len);
        // Without the version of one bound to it (`Glibc.get`).
        try dynstr.appendSlice(arena, std.mem.sliceTo(imp.name, '@'));
        try dynstr.append(arena, 0);
    }
    for (exports.items, n_imports..) |i, k| {
        names[k] = @intCast(dynstr.items.len);
        try dynstr.appendSlice(arena, o.exports[i].name);
        try dynstr.append(arena, 0);
    }

    // .hash (SysV): every symbol, chained per bucket.
    const sysv_buckets: u32 = @max(1, n_syms / 2);
    const hash = try arena.alloc(u32, 2 + sysv_buckets + n_syms);
    @memset(hash, 0);
    hash[0] = sysv_buckets;
    hash[1] = n_syms;
    const buckets = hash[2..][0..sysv_buckets];
    const chains = hash[2 + sysv_buckets ..];
    for (1..n_syms) |k| {
        const name = std.mem.sliceTo(dynstr.items[names[k - 1]..], 0);
        const b = sysvHash(name) % sysv_buckets;
        chains[k] = buckets[b];
        buckets[b] = @intCast(k);
    }

    // .gnu.hash: header, bloom filter, buckets, then a chain value per
    // hashed symbol, whose low bit marks the last of its bucket.
    const sym_offset = 1 + n_imports;
    const n_hashed: u32 = @intCast(exports.items.len);
    const bloom_size: u32 = std.math.ceilPowerOfTwoAssert(u32, @max(1, n_hashed / 2));
    const bloom_shift = 26;
    const gnu = try arena.alignedAlloc(u8, .@"8", 16 + bloom_size * 8 + n_buckets * 4 + n_hashed * 4);
    @memset(gnu, 0);
    const header: *[4]u32 = @ptrCast(gnu[0..16]);
    header.* = .{ n_buckets, sym_offset, bloom_size, bloom_shift };
    const bloom: []align(1) u64 = std.mem.bytesAsSlice(u64, gnu[16..][0 .. bloom_size * 8]);
    const gnu_buckets: []align(1) u32 = std.mem.bytesAsSlice(u32, gnu[16 + bloom_size * 8 ..][0 .. n_buckets * 4]);
    const gnu_chain: []align(1) u32 = std.mem.bytesAsSlice(u32, gnu[16 + bloom_size * 8 + n_buckets * 4 ..]);
    for (exports.items, 0..) |i, k| {
        const h = hashes[i];
        bloom[(h / 64) % bloom_size] |= @as(u64, 1) << @intCast(h % 64) | @as(u64, 1) << @intCast((h >> bloom_shift) % 64);
        const b = h % n_buckets;
        if (gnu_buckets[b] == 0) gnu_buckets[b] = sym_offset + @as(u32, @intCast(k));
        const last = k + 1 == exports.items.len or hashes[exports.items[k + 1]] % n_buckets != b;
        gnu_chain[k] = (h & ~@as(u32, 1)) | @intFromBool(last);
    }

    // .gnu.version: one index per .dynsym entry (0 local, 1 global, then
    // the versions defined, then those needed); .gnu.version_d: a Verdef
    // and its Verdaux per version defined, the base first;
    // .gnu.version_r: per library with versioned imports, a Verneed and a
    // Vernaux per version, indices in that order.
    var versym: []u16 = &.{};
    var verdef: std.ArrayList(u8) = .empty;
    var verdef_count: u32 = 0;
    var verneed: std.ArrayList(u8) = .empty;
    var verneed_count: u32 = 0;
    const versioned = o.versions != null or for (o.imports) |imp| {
        if (imp.version != null) break true;
    } else for (o.exports) |x| {
        if (x.copy != null and x.copy.?.version != null) break true;
    } else false;
    if (versioned) {
        versym = try arena.alloc(u16, n_syms);
        @memset(versym, 1);
        versym[0] = 0;
        for (exports.items, 1 + n_imports..) |i, k| versym[k] = o.exports[i].version;
        if (o.versions) |v| {
            verdef_count = @intCast(1 + v.names.len);
            for (0..verdef_count) |j| {
                const name = if (j == 0) v.base else v.names[j - 1];
                const def: elf.Verdef = .{
                    .version = 1,
                    .flags = if (j == 0) elf.VER_FLG_BASE else 0,
                    .ndx = @fromBackingInt(@intCast(j + 1)),
                    .cnt = 1,
                    .hash = sysvHash(name),
                    .aux = @sizeOf(elf.Verdef),
                    .next = if (j + 1 < verdef_count) @sizeOf(elf.Verdef) + @sizeOf(elf.Verdaux) else 0,
                };
                const aux: elf.Verdaux = .{ .name = @intCast(dynstr.items.len), .next = 0 };
                try dynstr.appendSlice(arena, name);
                try dynstr.append(arena, 0);
                try verdef.appendSlice(arena, std.mem.asBytes(&def));
                try verdef.appendSlice(arena, std.mem.asBytes(&aux));
            }
        }
        var next_index: u16 = @intCast(1 + verdef_count + @intFromBool(verdef_count == 0));
        var prev_need_at: usize = 0;
        for (o.needed, needed, 0..) |_, file, lib| {
            var versions: std.ArrayList([]const u8) = .empty;
            for (0..n_syms - 1) |k| {
                const v, const in_lib = if (k < n_imports)
                    .{ o.imports[k].version orelse continue, o.imports[k].library }
                else c: {
                    const cp = o.exports[exports.items[k - n_imports]].copy orelse continue;
                    break :c .{ cp.version orelse continue, cp.library };
                };
                if (in_lib != lib) continue;
                const vi = for (versions.items, 0..) |seen, j| {
                    if (std.mem.eql(u8, seen, v)) break j;
                } else blk: {
                    try versions.append(arena, v);
                    break :blk versions.items.len - 1;
                };
                versym[k + 1] = next_index + @as(u16, @intCast(vi));
            }
            if (versions.items.len == 0) continue;
            const need_at = verneed.items.len;
            const need: elf.Verneed = .{
                .version = 1,
                .cnt = @intCast(versions.items.len),
                .file = file,
                .aux = @sizeOf(elf.Verneed),
                .next = 0,
            };
            try verneed.appendSlice(arena, std.mem.asBytes(&need));
            for (versions.items, 0..) |v, j| {
                const name: u32 = @intCast(dynstr.items.len);
                try dynstr.appendSlice(arena, v);
                try dynstr.append(arena, 0);
                const aux: elf.Vernaux = .{
                    .hash = sysvHash(v),
                    .flags = 0,
                    .other = next_index + @as(u16, @intCast(j)),
                    .name = name,
                    .next = if (j + 1 < versions.items.len) @sizeOf(elf.Vernaux) else 0,
                };
                try verneed.appendSlice(arena, std.mem.asBytes(&aux));
            }
            next_index += @intCast(versions.items.len);
            // Link the previous Verneed to this one.
            if (verneed_count > 0) {
                const prev_next: *align(1) u32 = @ptrCast(verneed.items[prev_need_at + @offsetOf(elf.Verneed, "next") ..][0..4]);
                prev_next.* = @intCast(need_at - prev_need_at);
            }
            prev_need_at = need_at;
            verneed_count += 1;
        }
    }

    return .{
        .needed = needed,
        .versym = std.mem.sliceAsBytes(versym),
        .verneed = verneed.items,
        .verneed_count = verneed_count,
        .verdef = verdef.items,
        .verdef_count = verdef_count,
        .exports = exports.items,
        .n_imports = n_imports,
        .dynstr = dynstr.items,
        .names = names,
        .soname = soname,
        .runpath = runpath,
        .hash = std.mem.sliceAsBytes(hash),
        .gnu_hash = gnu,
    };
}

/// A defined symbol's place, as `Elf` resolved it.
pub const Defined = struct {
    value: u64,
    size: u64,
    shndx: u16,
    type: elf.STT,
};

/// Writes .dynsym into `out`: the imports, then the exports, whose
/// places `defined` gives in `t.exports`' order.
pub fn writeSymbols(out: []u8, t: *const Tables, o: Options, defined: []const Defined) void {
    var syms: []align(1) elf.Elf64.Sym = std.mem.bytesAsSlice(elf.Elf64.Sym, out[0..t.dynsymSize()]);
    syms[0] = std.mem.zeroes(elf.Elf64.Sym);
    for (o.imports, 1.., t.names[0..t.n_imports]) |imp, k, name| syms[k] = .{
        .name = name,
        .info = .{ .type = if (imp.tls) .TLS else if (imp.func) .FUNC else if (imp.object) .OBJECT else .NOTYPE, .bind = if (imp.weak) .WEAK else .GLOBAL },
        .other = .{ .visibility = .DEFAULT },
        .shndx = elf.SHN_UNDEF,
        .value = 0,
        .size = 0,
    };
    for (t.exports, defined, t.names[t.n_imports..], 1 + t.n_imports..) |i, d, name, k| {
        const x = o.exports[i];
        syms[k] = .{
            .name = name,
            .info = .{ .type = d.type, .bind = if (x.weak) .WEAK else .GLOBAL },
            .other = .{ .visibility = if (x.visibility == .protected) .PROTECTED else .DEFAULT },
            .shndx = d.shndx,
            .value = d.value,
            .size = d.size,
        };
    }
}

/// The PLT stub at `stub` into `e` (`pltEntrySize(arch)` bytes), jumping
/// through the GOT slot at `slot`.
pub fn pltEntry(arch: Atom.Unwind.Arch, e: []u8, stub: u64, slot: u64) void {
    switch (arch) {
        .x86_64 => {
            e[0..8].* = .{ 0xff, 0x25, 0, 0, 0, 0, 0x66, 0x90 };
            std.mem.writeInt(i32, e[2..6], @intCast(@as(i64, @bitCast(slot -% (stub + 6)))), .little);
        },
        .aarch64 => {
            const insns = [4]u32{
                a64.patchAdrp(0x90000010, a64.pageDelta(slot, stub)), // adrp x16
                a64.patchImm12(0xf9400211, @intCast((slot & 0xfff) / 8)), // ldr x17, [x16, #lo12]
                0xd61f0220, // br x17
                0xd503201f, // nop
            };
            for (insns, 0..) |insn, k| std.mem.writeInt(u32, e[4 * k ..][0..4], insn, .little);
        },
    }
}

/// The addresses .dynamic points at.
// ast-grep-ignore: public-struct-field-default -- counters: filled when tables are written
pub const Addresses = struct {
    dynsym: u64,
    dynstr: u64,
    hash: u64,
    gnu_hash: u64,
    rela: u64,
    rela_size: u64,
    versym: u64 = 0,
    verneed: u64 = 0,
    verdef: u64 = 0,
    /// A shared object whose code reaches thread-locals initial-exec, so
    /// that they need a place in the static TLS block (DF_STATIC_TLS).
    static_tls: bool = false,
    /// The address and size of .preinit_array, .init_array and
    /// .fini_array, which the loader runs. Empty ones get no entries.
    arrays: [3]Array = @splat(.{}),

    // ast-grep-ignore: public-struct-field-default -- record: an empty array entry
    pub const Array = struct { addr: u64 = 0, size: u64 = 0 };
};

/// The number of .dynamic entries `writeDynamic` writes, with `n_arrays`
/// of `Addresses.arrays` not empty.
pub fn dynamicCount(t: *const Tables, o: Options, n_arrays: u64) u64 {
    const exe: u64 = @intFromBool(o.executable());
    const versions: u64 = @as(u64, @intFromBool(t.versym.len > 0)) + 2 * @as(u64, @intFromBool(t.verneed_count > 0)) + 2 * @as(u64, @intFromBool(t.verdef_count > 0));
    return 12 + @as(u64, @intFromBool(t.soname != null)) + @intFromBool(t.runpath != null) + t.needed.len + exe + versions + 2 * n_arrays;
}

/// The size of the largest .dynamic `writeDynamic` writes without
/// libraries.
const max_fixed_entries = 25;

pub fn writeDynamic(out: []u8, t: *const Tables, o: Options, a: Addresses) void {
    var at: usize = 0;
    const put = struct {
        fn f(buf: []u8, pos: *usize, tag: i64, val: u64) void {
            const e: elf.Elf64_Dyn = .{ .d_tag = tag, .d_val = val };
            @memcpy(buf[pos.*..][0..@sizeOf(elf.Elf64_Dyn)], std.mem.asBytes(&e));
            pos.* += @sizeOf(elf.Elf64_Dyn);
        }
    }.f;
    for (t.needed) |lib| put(out, &at, elf.DT_NEEDED, lib);
    if (t.soname) |s| put(out, &at, elf.DT_SONAME, s);
    if (t.runpath) |r| put(out, &at, elf.DT_RUNPATH, r);
    var fixed: [max_fixed_entries]struct { i64, u64 } = undefined;
    var n: usize = 0;
    for ([_]struct { i64, u64 }{
        .{ elf.DT_HASH, a.hash },
        .{ elf.DT_GNU_HASH, a.gnu_hash },
        .{ elf.DT_SYMTAB, a.dynsym },
        .{ elf.DT_SYMENT, @sizeOf(elf.Elf64.Sym) },
        .{ elf.DT_STRTAB, a.dynstr },
        .{ elf.DT_STRSZ, t.dynstr.len },
        .{ elf.DT_RELA, a.rela },
        .{ elf.DT_RELASZ, a.rela_size },
        .{ elf.DT_RELAENT, @sizeOf(elf.Elf64.Rela) },
    }) |e| {
        fixed[n] = e;
        n += 1;
    }
    if (t.versym.len > 0) {
        fixed[n] = .{ elf.DT_VERSYM, a.versym };
        n += 1;
    }
    if (t.verdef_count > 0) {
        fixed[n..][0..2].* = .{ .{ elf.DT_VERDEF, a.verdef }, .{ elf.DT_VERDEFNUM, t.verdef_count } };
        n += 2;
    }
    if (t.verneed_count > 0) {
        fixed[n..][0..2].* = .{ .{ elf.DT_VERNEED, a.verneed }, .{ elf.DT_VERNEEDNUM, t.verneed_count } };
        n += 2;
    }
    if (o.executable()) {
        // Where the loader publishes `r_debug` for debuggers.
        fixed[n] = .{ elf.DT_DEBUG, 0 };
        n += 1;
    }
    var n_arrays: u64 = 0;
    for (a.arrays, [_][2]i64{ .{ elf.DT_PREINIT_ARRAY, elf.DT_PREINIT_ARRAYSZ }, .{ elf.DT_INIT_ARRAY, elf.DT_INIT_ARRAYSZ }, .{ elf.DT_FINI_ARRAY, elf.DT_FINI_ARRAYSZ } }) |arr, tags| {
        if (arr.size == 0) continue;
        fixed[n..][0..2].* = .{ .{ tags[0], arr.addr }, .{ tags[1], arr.size } };
        n += 2;
        n_arrays += 1;
    }
    fixed[n..][0..3].* = .{ .{ elf.DT_FLAGS, @as(u64, elf.DF_BIND_NOW) | if (a.static_tls) @as(u64, elf.DF_STATIC_TLS) else 0 }, .{ elf.DT_FLAGS_1, elf.DF_1_NOW }, .{ elf.DT_NULL, 0 } };
    n += 3;
    for (fixed[0..n]) |e| put(out, &at, e[0], e[1]);
    assert(at == dynamicCount(t, o, n_arrays) * @sizeOf(elf.Elf64_Dyn));
}

/// The GNU hash of `name` (DJB).
pub fn gnuHash(name: []const u8) u32 {
    var h: u32 = 5381;
    for (name) |c| h = h *% 33 +% c;
    return h;
}

/// The SysV ELF hash of `name`.
pub fn sysvHash(name: []const u8) u32 {
    var h: u32 = 0;
    for (name) |c| {
        h = (h << 4) +% c;
        const g = h & 0xf0000000;
        if (g != 0) h ^= g >> 24;
        h &= ~g;
    }
    return h;
}
