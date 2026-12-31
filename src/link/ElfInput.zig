//! ELF relocatable objects and archives as link inputs (x86_64-linux, and
//! static executables on aarch64-linux; "Object, archive and
//! shared-library inputs" in docs/slop/architecture.md).
//! Objects are read in place. Each allocated section becomes one Atom, or
//! one per entry for mergeable sections, so the link stays one pass over
//! atoms and nothing downstream knows an atom came from C.
//!
//! `ElfInput` resolves names across the objects, pulls archive members on
//! demand, and converts the loaded objects into atoms. The caller (Emit)
//! supplies the Zig side of resolution: the compilation's exports, which
//! come first, and compiler_rt, which comes after the inputs.

const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const elf = std.elf;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const Archive = @import("archive.zig");
const Atom = @import("Atom.zig");
const SymbolKey = Atom.SymbolKey;
const Elf = @import("elf.zig");
const ElfDynamic = @import("elf_dynamic.zig");
const ElfMerge = @import("elf_merge.zig");
const ElfObject = @import("elf_object.zig");
const ElfShared = @import("ElfShared.zig");
const MachOObject = @import("macho_object.zig");
const MachOInput = @import("MachOInput.zig");
const Sections = @import("sections.zig");

const ElfInput = @This();

arena: Allocator,
/// What the caller added, in order, and how much of it `pull` took.
inputs: std.ArrayList(Input),
taken: usize,
/// The loaded objects, in link order (`pull`).
objects: std.ArrayList(Object),
/// The objects' `Object.hash`es, each one's own.
hashes: std.AutoHashMapUnmanaged(u64, void),
/// The first archive member that defines each name.
members: std.StringHashMapUnmanaged(Place),
/// The members loaded so far.
pulled: std.AutoHashMapUnmanaged(Place, void),
/// Undefined names to look for in `members`, the next one last.
wanted: std.ArrayList([]const u8),
/// Each global name the loaded objects define, strong over weak, else
/// the first in input order.
defs: std.StringHashMapUnmanaged(Def),
/// The most constraining visibility (STV_INTERNAL 1, STV_HIDDEN 2,
/// STV_PROTECTED 3) of the names that any object's symbol, a reference
/// or a definition, gives one other than STV_DEFAULT, as the ELF gABI
/// and lld merge it: a name defined with default visibility but
/// referenced as hidden is hidden. Names not here are STV_DEFAULT.
visibility: std.StringHashMapUnmanaged(u2),
/// COMMON symbols: the largest size and alignment of each name, which one
/// zero-filled atom gets, unless an object defines the name.
commons: std.array_hash_map.String(Common),
/// COMDAT group signatures, each kept in its first object.
groups: std.StringHashMapUnmanaged(void),
/// Names referenced before anything defined them. Not weak references,
/// which pull no archive member.
undefs: std.StringHashMapUnmanaged(void),
/// Problems found while loading, as messages for the caller to report.
errors: std.ArrayList([]const u8),
/// The output is a shared object (`build-lib -dynamic`): thread-locals
/// keep their dynamic models, and absolute 32-bit addresses are errors.
shared: bool,
/// The loader relocates the output (an executable linking glibc, or a
/// shared object): GNU indirect functions resolve through it
/// (`ifuncAtoms`); otherwise they are errors.
dynamic: bool,
/// The shared libraries the link imports from. Upstream's linker sees
/// them before the C++ runtime's archives (`addArchive`'s `runtime`), so
/// a name one of them defines pulls no member from those archives.
shared_libs: []const ElfShared,
/// A C-only program, which upstream links with lld: the objects' globals
/// of default or protected visibility are listed in .symtab as global
/// (`Elf.LocalSymbol.bind`), as lld lists them, rather than local, as
/// upstream's own linker lists them in programs with Zig code. The two
/// also order the members of archives differently (`pull`).
lld: bool,
/// The architecture of the objects the link takes.
arch: Atom.Unwind.Arch,

/// A link without inputs yet, for a static x86_64 executable.
pub fn init(arena: Allocator) ElfInput {
    return .{ .arena = arena, .inputs = .empty, .taken = 0, .objects = .empty, .hashes = .empty, .members = .empty, .pulled = .empty, .wanted = .empty, .defs = .empty, .visibility = .empty, .commons = .empty, .groups = .empty, .undefs = .empty, .errors = .empty, .shared = false, .dynamic = false, .shared_libs = &.{}, .lld = false, .arch = .x86_64 };
}

pub const Def = struct { object: u32, sym: u32, weak: bool };
pub const Common = struct { size: u64, alignment: u64 };

const Input = union(enum) {
    object: Object,
    archive: struct {
        path: []const u8,
        reader: Archive.Reader,
        runtime: bool,
    },
};

/// Where an object comes from: its index in `inputs`, and in an archive
/// its header's offset.
const Place = struct { input: u32, header: u64 };

pub const Error = error{ OutOfMemory, InvalidObject, InvalidArchive, ThinArchive };

/// One object, read in place.
pub const Object = struct {
    /// As errors name it: the path, or `archive(member)`.
    path: []const u8,
    bytes: []const u8,
    /// Of the contents, for the atoms' keys: stable across paths and
    /// worktrees. `load` tells objects with the same contents apart.
    hash: u64,
    /// Each section's atom key (`sectionKey`), which relocations look up
    /// often enough that hashing it each time shows; empty until `load`.
    keys: []SymbolKey,
    shdrs: []align(1) const elf.Elf64_Shdr,
    syms: []align(1) const elf.Elf64_Sym,
    /// Per symbol: its section where that needs more than 16 bits
    /// (SHT_SYMTAB_SHNDX), or empty. Read it with `symSection`.
    wide_sections: []align(1) const u32,
    strtab: []const u8,
    shstrtab: []const u8,
    first_global: u32,
    /// Per section: dropped as a later copy of a COMDAT group.
    discarded: []bool,
    /// Set by `pull`.
    place: Place,
    /// Whether `takeUndefined` listed its names.
    listed: bool,
    /// Per section: the SHT_RELA section applying to it, or 0.
    rela_of: []u32,
    /// Per section: where its atoms go, or null if the link drops it.
    kinds: []const ?Atom.Section,
    /// Per section: a merged section's entries, in order, else null.
    pieces: []const ?[]const Piece,

    pub fn symName(o: *const Object, sym: elf.Elf64_Sym) []const u8 {
        const name = o.rawName(sym);
        const at = std.mem.findScalar(u8, name, '@') orelse return name;
        return if (std.mem.startsWith(u8, name[at..], "@@")) name[0..at] else name;
    }

    /// `sym`'s name with the version that `.symver` binds it to:
    /// `name@@version`, the default one, which defines `name` too, or
    /// `name@version`.
    pub fn rawName(o: *const Object, sym: elf.Elf64_Sym) []const u8 {
        return std.mem.sliceTo(o.strtab[sym.st_name..], 0);
    }

    pub fn sectionName(o: *const Object, index: usize) []const u8 {
        return std.mem.sliceTo(o.shstrtab[o.shdrs[index].sh_name..], 0);
    }

    /// The index of the section that defines symbol `s`, SHN_UNDEF, or
    /// from `first_reserved` on a reserved index such as `abs_section`.
    /// Those are above every section, which SHN_ABS is not.
    pub fn symSection(o: *const Object, s: usize) u32 {
        const index = o.syms[s].st_shndx;
        if (index == shn_xindex) return o.wide_sections[s];
        return if (index >= elf.SHN_LORESERVE) reserved(index) else index;
    }

    /// The words of section group `sh`: its flags, then its sections.
    pub fn group(o: *const Object, sh: elf.Elf64_Shdr) []align(1) const u32 {
        return std.mem.bytesAsSlice(u32, o.bytes[@intCast(sh.sh_offset)..][0..@intCast(sh.sh_size)]);
    }

    /// The name of section group `sh`: its symbol's, or its section's where
    /// an old LLVM made the symbol a section's, which has no name.
    pub fn groupSignature(o: *const Object, sh: elf.Elf64_Shdr) []const u8 {
        const sym = o.syms[sh.sh_info];
        const section = o.symSection(sh.sh_info);
        return if (sym.st_type() == elf.STT_SECTION and section < o.shdrs.len) o.sectionName(section) else o.symName(sym);
    }

    pub fn sectionBytes(o: *const Object, index: usize) []const u8 {
        const sh = o.shdrs[index];
        if (sh.sh_type == elf.SHT_NOBITS) return &.{};
        return o.bytes[@intCast(sh.sh_offset)..][0..@intCast(sh.sh_size)];
    }

    /// The relocations of section `index` but `r_none`, sorted by offset.
    pub fn sortedRelas(o: *const Object, arena: Allocator, index: usize) ![]elf.Elf64_Rela {
        if (o.rela_of[index] == 0) return &.{};
        const src = std.mem.bytesAsSlice(elf.Elf64_Rela, o.sectionBytes(o.rela_of[index]));
        var relas: std.ArrayList(elf.Elf64_Rela) = try .initCapacity(arena, src.len);
        for (src) |r| if (r.r_type() != r_none) relas.appendAssumeCapacity(r);
        std.sort.pdq(elf.Elf64_Rela, relas.items, {}, struct {
            fn lt(_: void, a: elf.Elf64_Rela, b: elf.Elf64_Rela) bool {
                return a.r_offset < b.r_offset;
            }
        }.lt);
        return relas.items;
    }
};

/// In `st_shndx` and `e_shstrndx`: the index is elsewhere.
const shn_xindex = 0xffff;

fn reserved(index: u16) u32 {
    return 0xffff_0000 | @as(u32, index);
}
pub const first_reserved = reserved(elf.SHN_LORESERVE);
pub const abs_section = reserved(elf.SHN_ABS);
pub const common_section = reserved(elf.SHN_COMMON);

/// Whether a symbol of visibility `vis` (`visibility`'s values) is local
/// to the output: STV_INTERNAL or STV_HIDDEN.
fn hidden(vis: u2) bool {
    return vis == 1 or vis == 2;
}

/// Parses an ELF64 x86_64 ET_REL in place.
pub fn parseObject(arena: Allocator, path: []const u8, bytes: []const u8) Error!Object {
    return parseObjectFor(arena, path, bytes, .x86_64);
}

/// Whether ELF object `bytes` references, without defining, a symbol whose
/// name starts with `prefix`; true if it does not parse.
pub fn referencesUndefined(arena: Allocator, bytes: []const u8, arch: Atom.Unwind.Arch, prefix: []const u8) Allocator.Error!bool {
    const o = parseObjectFor(arena, "", bytes, arch) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return true,
    };
    for (o.syms) |sym| if (sym.st_shndx == elf.SHN_UNDEF and std.mem.startsWith(u8, o.symName(sym), prefix)) return true;
    return false;
}

/// Whether the link knows what section `sh` holds, if it is part of the
/// program.
fn isKnownType(sh: elf.Elf64_Shdr) bool {
    return switch (sh.sh_type) {
        elf.SHT_NULL, elf.SHT_PROGBITS, elf.SHT_NOBITS, elf.SHT_NOTE, elf.SHT_PREINIT_ARRAY, elf.SHT_INIT_ARRAY, elf.SHT_FINI_ARRAY => true,
        elf.SHT_LOOS...elf.SHT_HIPROC => true,
        else => sh.sh_flags & elf.SHF_ALLOC == 0,
    };
}

/// Parses an ELF64 ET_REL of `arch` in place. What would make the link
/// leave out or misread part of a damaged object is an error, as lld's.
pub fn parseObjectFor(arena: Allocator, path: []const u8, bytes: []const u8, arch: Atom.Unwind.Arch) Error!Object {
    if (bytes.len < @sizeOf(elf.Elf64_Ehdr) or !std.mem.eql(u8, bytes[0..4], elf.MAGIC)) return error.InvalidObject;
    const eh = std.mem.bytesToValue(elf.Elf64_Ehdr, bytes[0..@sizeOf(elf.Elf64_Ehdr)]);
    if (eh.e_ident[elf.EI.CLASS] != elf.ELFCLASS64 or eh.e_ident[elf.EI.DATA] != elf.ELFDATA2LSB) return error.InvalidObject;
    if (eh.e_type != .REL or eh.e_machine != @as(elf.EM, switch (arch) {
        .x86_64 => .X86_64,
        .aarch64 => .AARCH64,
    })) return error.InvalidObject;
    if (eh.e_shentsize != @sizeOf(elf.Elf64_Shdr)) return error.InvalidObject;
    const n_sections = try Archive.sectionCount(bytes, eh);
    if (n_sections >= first_reserved) return error.InvalidObject;
    const sh_end = std.math.add(u64, eh.e_shoff, n_sections * @sizeOf(elf.Elf64_Shdr)) catch return error.InvalidObject;
    if (sh_end > bytes.len) return error.InvalidObject;
    const shdrs = std.mem.bytesAsSlice(elf.Elf64_Shdr, bytes[@intCast(eh.e_shoff)..@intCast(sh_end)]);
    for (shdrs) |sh| {
        if (sh.sh_addralign > std.math.maxInt(u32) or sh.sh_addralign & (sh.sh_addralign -| 1) != 0) return error.InvalidObject;
        if (!isKnownType(sh) or (sh.sh_flags & elf.SHF_ALLOC != 0 and sh.sh_flags & elf.SHF_COMPRESSED != 0)) return error.InvalidObject;
        if (sh.sh_type == elf.SHT_NOBITS) {
            if (sh.sh_size > max_size) return error.InvalidObject;
            continue;
        }
        const end = std.math.add(u64, sh.sh_offset, sh.sh_size) catch return error.InvalidObject;
        if (end > bytes.len) return error.InvalidObject;
    }
    var o: Object = .{
        .path = path,
        .bytes = bytes,
        // Wyhash: about 12 GB/s here, where std's XxHash3 does 0.4.
        .hash = std.hash.Wyhash.hash(0, bytes),
        .keys = &.{},
        .shdrs = shdrs,
        .syms = &.{},
        .wide_sections = &.{},
        .strtab = "",
        .shstrtab = undefined,
        .first_global = 0,
        .discarded = try arena.alloc(bool, shdrs.len),
        .place = undefined,
        .listed = false,
        .rela_of = try arena.alloc(u32, shdrs.len),
        .kinds = &.{},
        .pieces = &.{},
    };
    o.shstrtab = try stringTable(&o, if (eh.e_shstrndx == shn_xindex and shdrs.len != 0) shdrs[0].sh_link else eh.e_shstrndx);
    @memset(o.discarded, false);
    for (shdrs) |sh| {
        if (sh.sh_name >= o.shstrtab.len) return error.InvalidObject;
        if (sh.sh_type != elf.SHT_SYMTAB) continue;
        if (sh.sh_entsize != @sizeOf(elf.Elf64_Sym) or sh.sh_size % @sizeOf(elf.Elf64_Sym) != 0 or sh.sh_info > sh.sh_size / @sizeOf(elf.Elf64_Sym)) return error.InvalidObject;
        o.syms = std.mem.bytesAsSlice(elf.Elf64_Sym, bytes[@intCast(sh.sh_offset)..][0..@intCast(sh.sh_size)]);
        o.strtab = try stringTable(&o, sh.sh_link);
        o.first_global = sh.sh_info;
    }
    for (shdrs) |sh| {
        if (sh.sh_type != elf.SHT_SYMTAB_SHNDX) continue;
        if (sh.sh_size != o.syms.len * 4) return error.InvalidObject;
        o.wide_sections = std.mem.bytesAsSlice(u32, bytes[@intCast(sh.sh_offset)..][0..@intCast(sh.sh_size)]);
    }
    for (o.syms, 0..) |sym, i| {
        if (sym.st_shndx == shn_xindex and (o.wide_sections.len == 0 or o.wide_sections[i] >= shdrs.len)) return error.InvalidObject;
        if (sym.st_shndx < elf.SHN_LORESERVE and sym.st_shndx >= shdrs.len) return error.InvalidObject;
        if (sym.st_name >= o.strtab.len or isGlobal(sym) != (i >= o.first_global)) return error.InvalidObject;
        if (sym.st_shndx == elf.SHN_COMMON and (sym.st_value == 0 or sym.st_value > std.math.maxInt(u32) or sym.st_size > max_size)) return error.InvalidObject;
    }
    for (shdrs) |sh| {
        if (sh.sh_type != elf.SHT_GROUP) continue;
        if (sh.sh_size == 0 or sh.sh_size % 4 != 0 or sh.sh_info >= o.syms.len) return error.InvalidObject;
        const words = o.group(sh);
        if (words[0] & ~@as(u32, elf.GRP_COMDAT) != 0) return error.InvalidObject;
        for (words[1..]) |m| if (m >= shdrs.len) return error.InvalidObject;
    }
    @memset(o.rela_of, 0);
    for (shdrs, 0..) |sh, i| {
        if (sh.sh_type != elf.SHT_RELA) continue;
        if (sh.sh_info >= shdrs.len or sh.sh_entsize != @sizeOf(elf.Elf64_Rela) or sh.sh_size % @sizeOf(elf.Elf64_Rela) != 0 or o.rela_of[sh.sh_info] != 0) return error.InvalidObject;
        switch (shdrs[sh.sh_info].sh_type) {
            elf.SHT_NULL, elf.SHT_SYMTAB, elf.SHT_STRTAB, elf.SHT_RELA, elf.SHT_GROUP => return error.InvalidObject,
            else => {},
        }
        o.rela_of[sh.sh_info] = @intCast(i);
    }
    const kinds = try arena.alloc(?Atom.Section, shdrs.len);
    for (kinds, 0..) |*k, i| k.* = sectionOf(&o, i);
    o.kinds = kinds;
    const pieces = try arena.alloc(?[]const Piece, shdrs.len);
    for (pieces, kinds, 0..) |*p, kind, i| {
        p.* = null;
        if (kind == null or !isMerged(&o, i)) continue;
        var list: std.ArrayList(Piece) = .empty;
        var it = mergeIterator(&o, i);
        while (it.next()) |piece| try list.append(arena, piece);
        p.* = list.items;
    }
    o.pieces = pieces;
    return o;
}

/// The largest zero-filled section or COMMON symbol: a process's address
/// space, so that the sum of a program's sizes fits u64.
const max_size = 1 << 47;

fn stringTable(o: *const Object, index: usize) Error![]const u8 {
    if (index >= o.shdrs.len or o.shdrs[index].sh_type != elf.SHT_STRTAB) return error.InvalidObject;
    const bytes = o.sectionBytes(index);
    if (bytes.len == 0 or bytes[bytes.len - 1] != 0) return error.InvalidObject;
    return bytes;
}

/// Adds an object given on the command line.
pub fn addObject(in: *ElfInput, path: []const u8, bytes: []const u8) Error!void {
    try in.inputs.append(in.arena, .{ .object = try parseObjectFor(in.arena, path, bytes, in.arch) });
}

/// Adds an archive, whose members load when they define a name the
/// inputs or the caller need (`pull`).
/// `runtime` marks an archive the link adds after every input, as
/// upstream's linker sees libc++, libc++abi, libunwind and
/// libc_nonshared.a (`shared_libs`).
pub fn addArchive(in: *ElfInput, path: []const u8, bytes: []const u8, runtime: bool) Error!void {
    try in.inputs.append(in.arena, .{ .archive = .{ .path = path, .reader = try .init(in.arena, bytes), .runtime = runtime } });
}

fn load(in: *ElfInput, parsed: Object, place: Place) Error!void {
    var o = parsed;
    o.place = place;
    // Two objects with the same contents, such as two sources that only
    // register a constructor, are two objects.
    while ((try in.hashes.getOrPut(in.arena, o.hash)).found_existing) o.hash +%= 1;
    o.keys = try in.arena.alloc(SymbolKey, o.shdrs.len);
    for (o.keys, 0..) |*k, i| {
        var buf: [64]u8 = undefined;
        k.* = .fromName(std.mem.print(&buf, "obj:{x:0>16}:{d}", .{ o.hash, i }) catch unreachable);
    }
    try in.objects.append(in.arena, o);
    try in.define(@intCast(in.objects.items.len - 1));
    // The first one is the next to look for.
    var s = o.syms.len;
    while (s > o.first_global) {
        s -= 1;
        const sym = o.syms[s];
        if (sym.st_shndx == elf.SHN_UNDEF and isGlobal(sym) and sym.st_bind() != elf.STB_WEAK) try in.wanted.append(in.arena, o.symName(sym));
    }
}

/// Enters the names of object `index` after those of the objects before it.
fn define(in: *ElfInput, index: u32) Error!void {
    const obj = &in.objects.items[index];
    @memset(obj.discarded, false);
    // COMDAT: a group whose signature an earlier object kept is dropped,
    // and its symbols resolve to the kept copy by name.
    for (obj.shdrs) |sh| {
        if (sh.sh_type != elf.SHT_GROUP) continue;
        const members = obj.group(sh);
        // A group without the flag only keeps its members together.
        if (members[0] & elf.GRP_COMDAT == 0) continue;
        const gop = try in.groups.getOrPut(in.arena, obj.groupSignature(sh));
        if (!gop.found_existing) continue;
        for (members[1..]) |m| obj.discarded[m] = true;
    }
    for (obj.syms[obj.first_global..], obj.first_global..) |sym, s| {
        if (!isGlobal(sym)) continue;
        const bind = sym.st_bind();
        const name = obj.symName(sym);
        const vis: u2 = @truncate(sym.st_other);
        if (vis != 0) {
            const v = try in.visibility.getOrPut(in.arena, name);
            if (!v.found_existing or vis < v.value_ptr.*) v.value_ptr.* = vis;
        }
        const section = obj.symSection(s);
        if (section == elf.SHN_UNDEF or (section < first_reserved and obj.discarded[section])) {
            if (bind != elf.STB_WEAK and !in.defs.contains(name)) try in.undefs.put(in.arena, name, {});
            continue;
        }
        // A COMMON symbol is a definition that replaces weak ones, as lld's.
        if (sym.st_shndx == elf.SHN_COMMON) {
            if (in.defs.get(name)) |d| if (d.weak) {
                _ = in.defs.remove(name);
            };
            const gop = try in.commons.getOrPut(in.arena, name);
            if (!gop.found_existing) gop.value_ptr.* = .{ .size = 0, .alignment = 1 };
            gop.value_ptr.size = @max(gop.value_ptr.size, sym.st_size);
            gop.value_ptr.alignment = @max(gop.value_ptr.alignment, sym.st_value);
            continue;
        }
        const weak = bind == elf.STB_WEAK;
        if (weak and in.commons.contains(name)) continue;
        const gop = try in.defs.getOrPut(in.arena, name);
        if (gop.found_existing) {
            const prev = gop.value_ptr.*;
            if (!prev.weak and !weak) {
                try in.errors.append(in.arena, try in.arena.print("duplicate symbol: {s}, defined in {s} and {s}", .{ name, in.objects.items[prev.object].path, obj.path }));
            } else if (prev.weak and !weak) gop.value_ptr.* = .{ .object = index, .sym = @intCast(s), .weak = false };
            continue;
        }
        gop.value_ptr.* = .{ .object = index, .sym = @intCast(s), .weak = weak };
    }
}

/// Loads the inputs added since the last call, and the archive members
/// that define a name the loaded objects or `wanted` (the Zig code's
/// externs) need and nothing defines yet, wherever the archive stands
/// among the inputs. `ctx.zigExport(name)` names what the compilation
/// itself defines, which no member replaces.
///
/// The objects' order decides that of their constructors and which weak
/// definition or COMDAT group the link keeps. Upstream's own linker, which
/// links programs with Zig code, puts each member at its archive's place,
/// in the archive's order, and prefers the objects given as such to define
/// a name. In a C-only program (`lld`) a member follows the object that
/// first needs it, or the archive if one before it does.
pub fn pull(in: *ElfInput, wanted: []const []const u8, ctx: anytype) !void {
    const first = in.objects.items.len;
    for (wanted) |name| {
        try in.undefs.put(in.arena, name, {});
        try in.wanted.append(in.arena, name);
    }
    if (in.lld) try in.loadWanted(ctx);
    while (in.taken < in.inputs.items.len) {
        const input: u32 = @intCast(in.taken);
        in.taken += 1;
        switch (in.inputs.items[input]) {
            .object => |o| {
                try in.load(o, .{ .input = input, .header = 0 });
                if (in.lld) try in.loadWanted(ctx);
            },
            .archive => |ar| for (ar.reader.symbols) |sym| {
                const gop = try in.members.getOrPut(in.arena, sym.name);
                if (gop.found_existing) continue;
                gop.value_ptr.* = .{ .input = input, .header = sym.member };
                if (!in.undefs.contains(sym.name)) continue;
                try in.wanted.append(in.arena, sym.name);
                if (in.lld) try in.loadWanted(ctx);
            },
        }
    }
    try in.loadWanted(ctx);
    if (in.lld or in.objects.items.len == first or in.errors.items.len != 0) return;
    const before = struct {
        fn f(_: void, a: Object, b: Object) bool {
            return if (a.place.input != b.place.input) a.place.input < b.place.input else a.place.header < b.place.header;
        }
    }.f;
    if (std.sort.isSorted(Object, in.objects.items, {}, before)) return;
    std.mem.sortUnstable(Object, in.objects.items, {}, before);
    in.defs.clearRetainingCapacity();
    in.visibility.clearRetainingCapacity();
    in.commons.clearRetainingCapacity();
    in.groups.clearRetainingCapacity();
    for (0..in.objects.items.len) |i| try in.define(@intCast(i));
}

/// Loads the archive members that define `wanted`, each followed by those
/// that it needs.
fn loadWanted(in: *ElfInput, ctx: anytype) !void {
    while (in.wanted.pop()) |name| {
        if (in.defs.contains(name) or in.commons.contains(name)) continue;
        const place = in.members.get(name) orelse continue;
        if (try ctx.zigExport(name) != null) continue;
        const ar = &in.inputs.items[place.input].archive;
        if (ar.runtime and for (in.shared_libs) |lib| {
            if (lib.symbols.contains(name)) break true;
        } else false) continue;
        if ((try in.pulled.getOrPut(in.arena, place)).found_existing) continue;
        const m = try ar.reader.member(place.header);
        const path = try in.arena.print("{s}({s})", .{ ar.path, m.name });
        try in.load(parseObjectFor(in.arena, path, m.bytes, in.arch) catch |err| switch (err) {
            error.InvalidObject => {
                try in.errors.append(in.arena, try in.arena.print("{s}: not a valid {t} ELF relocatable object", .{ path, in.arch }));
                continue;
            },
            else => |e| return e,
        }, place);
    }
}

/// The names that the objects loaded since the last call reference and
/// that neither the objects nor COMMON define, for the caller to request
/// from compiler_rt.
pub fn takeUndefined(in: *ElfInput, out: *std.ArrayList([]const u8), gpa: Allocator) Allocator.Error!void {
    for (in.objects.items) |*o| {
        if (o.listed) continue;
        o.listed = true;
        for (o.syms[o.first_global..]) |sym| {
            if (sym.st_shndx != elf.SHN_UNDEF) continue;
            const name = o.symName(sym);
            if (in.defs.contains(name) or in.commons.contains(name)) continue;
            try out.append(gpa, name);
        }
    }
}

/// Where a name the objects define resolves: an atom key and an offset in
/// that atom.
// ast-grep-ignore: public-struct-field-default -- flag: not an import unless told
pub const Target = struct {
    key: SymbolKey,
    offset: u64,
    /// A shared library's symbol (`ctx.importSym`), which the loader
    /// binds: code reaches it through a slot, calls through a stub.
    import: bool = false,
};

/// Whether symbol `s` of `o` is the definition the link keeps for `name`.
fn isKept(in: *const ElfInput, o: *const Object, s: u32, name: []const u8) bool {
    const d = in.defs.get(name) orelse return false;
    return &in.objects.items[d.object] == o and d.sym == s;
}

/// Whether `sym` is one that other objects see: GCC gives the statics of
/// C++ templates and inline functions STB_GNU_UNIQUE.
fn isGlobal(sym: elf.Elf64_Sym) bool {
    return switch (sym.st_bind()) {
        elf.STB_GLOBAL, elf.STB_WEAK, elf.STB_GNU_UNIQUE => true,
        else => false,
    };
}

/// The definition objects give `name`, or null. Once every input is
/// loaded, for the bounds of a section.
pub fn lookup(in: *ElfInput, name: []const u8) Allocator.Error!?Target {
    if (in.defs.get(name)) |d| {
        const o = &in.objects.items[d.object];
        const sym = o.syms[d.sym];
        if (sym.st_shndx == elf.SHN_ABS) return .{ .key = absKey(sym.st_value), .offset = 0 };
        const result = try in.symTarget(o, d.sym, 0);
        return result;
    }
    if (in.commons.contains(name)) return .{ .key = commonKey(name), .offset = 0 };
    return null;
}

/// Whether an object has a section `name` that the link keeps, whose bounds
/// it then defines (`Sections.boundOf`).
pub fn hasSection(in: *const ElfInput, name: []const u8) bool {
    for (in.objects.items) |*o| for (0..o.shdrs.len) |i| {
        if (!o.discarded[i] and o.kinds[i] != null and std.mem.eql(u8, o.sectionName(i), name)) return Sections.isKept(name);
    };
    return false;
}

/// Whether section `index` of `o`, which the link takes, is split into
/// atoms that equal ones merge with. Not one the link keeps by name: its
/// bounds enclose every entry. Nor one that is not made of read-only
/// entries of `sh_entsize`, which may be 0, as Rust once wrote. Nor one
/// with relocations, as GCC's pairs of pointers without `-fPIC`: equal
/// bytes may be different addresses.
fn isMerged(o: *const Object, index: usize) bool {
    const sh = o.shdrs[index];
    return sh.sh_flags & elf.SHF_MERGE != 0 and sh.sh_flags & elf.SHF_WRITE == 0 and sh.sh_type != elf.SHT_NOBITS and
        o.rela_of[index] == 0 and sh.sh_entsize != 0 and sh.sh_size % sh.sh_entsize == 0 and !Sections.isKept(o.sectionName(index));
}

/// The key of absolute value `value`, which `convert` lists in its
/// values.
fn absKey(value: u64) SymbolKey {
    var buf: [32]u8 = undefined;
    return .fromName(std.mem.print(&buf, "obj:abs:{x}", .{value}) catch unreachable);
}

fn commonKey(name: []const u8) SymbolKey {
    var buf: [256]u8 = undefined;
    return .fromName(std.mem.print(&buf, "common.{s}", .{name}) catch name);
}

/// The place of offset `at` of section `index` of `o`, which is not a
/// merged one.
fn sectionTarget(o: *const Object, index: usize, at: u64) Target {
    return .{ .key = o.keys[index], .offset = at };
}

/// The key of the value 0 that an undefined weak symbol resolves to.
pub const undefined_weak_key: SymbolKey = .fromName("obj:undefined-weak");

/// Where local or defined symbol `s` of `o` points, `addend` bytes on (an
/// addend only moves a section symbol's target, as lld's), or null for an
/// absolute symbol or one of a section that the link drops.
fn symTarget(in: *ElfInput, o: *const Object, s: u32, addend: i64) Allocator.Error!?Target {
    const sym = o.syms[s];
    const shndx = o.symSection(s);
    if (shndx >= first_reserved or shndx == elf.SHN_UNDEF) return null;
    // An indirect function is its stub, the address calls and pointers
    // use, as upstream's canonical PLT entry.
    if (sym.st_type() == elf.STT_GNU_IFUNC and in.dynamic) return .{ .key = (try in.ifuncAtoms(o, s)).stub.key, .offset = 0 };
    if (o.kinds[shndx] == null) return null;
    const offset: u64 = sym.st_value;
    if (o.pieces[shndx]) |pieces| {
        const at: u64 = if (sym.st_type() == elf.STT_SECTION) @bitCast(@as(i64, @bitCast(offset)) +% addend) else offset;
        const piece = mergePiece(pieces, at) orelse return null;
        return .{ .key = piece.key, .offset = offset -% piece.start };
    }
    return sectionTarget(o, shndx, offset);
}

/// GNU indirect function `s` of `o`: an 8-byte slot the loader fills
/// with the address its resolver returns (`x86_64_irelative`,
/// `aarch64_irelative`), and the stub `jmp [rip + slot]` (aarch64:
/// `adrp x16, slot; ldr x16, [x16, :lo12:slot]; br x16`) that stands for
/// the function. Content-addressed, so the symbols of one resolver share
/// them.
fn ifuncAtoms(in: *ElfInput, o: *const Object, s: u32) Allocator.Error!struct { slot: Atom, stub: Atom } {
    const sym = o.syms[s];
    const a64 = in.arch == .aarch64;
    const zeros: []const u8 = &@as([8]u8, @splat(0));
    const jmp: []const u8 = if (a64)
        &[_]u8{ 0x10, 0x00, 0x00, 0x90, 0x10, 0x02, 0x40, 0xf9, 0x00, 0x02, 0x1f, 0xd6, 0x00, 0x00, 0x20, 0xd4 } // ... brk #0
    else
        &[_]u8{ 0xff, 0x25, 0, 0, 0, 0, 0xcc, 0xcc };
    const resolver = sectionTarget(o, o.symSection(s), sym.st_value);
    const slot_targets = try in.arena.dupe(SymbolKey, &.{resolver.key});
    const slot_relocs = try in.arena.dupe(Atom.Reloc, &.{.init(0, if (a64) .aarch64_irelative else .x86_64_irelative, 0, @intCast(resolver.offset))});
    const slot: Atom = .{ .key = .fromContents(.data, .@"8", zeros, slot_targets, slot_relocs), .name = "", .section = .data, .alignment = .@"8", .bytes = zeros, .targets = slot_targets, .relocs = slot_relocs, .zero_fill = 0, .unwind = .none };
    const stub_targets = try in.arena.dupe(SymbolKey, &.{slot.key});
    const stub_relocs: []const Atom.Reloc = if (a64)
        try in.arena.dupe(Atom.Reloc, &.{ .init(0, .aarch64_page21, 0, 0), .init(4, .aarch64_pageoff12, 0, 0) })
    else
        try in.arena.dupe(Atom.Reloc, &.{.init(2, .x86_64_pc32, 0, -4)});
    const stub: Atom = .{ .key = .fromContents(.text, .@"8", jmp, stub_targets, stub_relocs), .name = o.symName(sym), .section = .text, .alignment = .@"8", .bytes = jmp, .targets = stub_targets, .relocs = stub_relocs, .zero_fill = 0, .unwind = .none };
    return .{ .slot = slot, .stub = stub };
}

const Piece = struct { start: u64, end: u64, key: SymbolKey };

/// The entry of a merged section's `pieces` containing offset `at`.
fn mergePiece(pieces: []const Piece, at: u64) ?Piece {
    var lo: usize = 0;
    var hi: usize = pieces.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (pieces[mid].end <= at) lo = mid + 1 else hi = mid;
    }
    if (lo == pieces.len or at < pieces[lo].start) return null;
    return pieces[lo];
}

const MergeIterator = struct {
    bytes: []const u8,
    entsize: u64,
    strings: bool,
    alignment: std.mem.Alignment,
    section: Atom.Section,
    at: u64 = 0,

    fn next(it: *MergeIterator) ?Piece {
        if (it.at >= it.bytes.len) return null;
        const start = it.at;
        var end = start + it.entsize;
        if (it.strings) {
            // An entry ends at a NUL character of `entsize` bytes.
            end = start;
            while (end + it.entsize <= it.bytes.len) {
                const c = it.bytes[@intCast(end)..][0..@intCast(it.entsize)];
                end += it.entsize;
                if (std.mem.allEqual(u8, c, 0)) break;
            }
        }
        end = @min(end, it.bytes.len);
        it.at = end;
        const b = it.bytes[@intCast(start)..@intCast(end)];
        return .{ .start = start, .end = end, .key = .fromContents(it.section, it.alignment, b, &.{}, &.{}) };
    }

    fn pieceBytes(it: *const MergeIterator, p: Piece) []const u8 {
        return it.bytes[@intCast(p.start)..@intCast(p.end)];
    }
};

fn mergeIterator(o: *const Object, index: usize) MergeIterator {
    const sh = o.shdrs[index];
    return .{
        .bytes = o.sectionBytes(index),
        .entsize = sh.sh_entsize,
        .strings = sh.sh_flags & elf.SHF_STRINGS != 0,
        .alignment = sectionAlignment(sh),
        .section = o.kinds[index].?,
    };
}

fn sectionAlignment(sh: elf.Elf64_Shdr) std.mem.Alignment {
    return .fromByteUnits(@max(1, sh.sh_addralign));
}

/// The `Atom.Section` an input section's atoms go to, or null for one the
/// link drops (not allocated, .eh_frame, which `inputSections` copies, and
/// .note.gnu.property, which describes an object and not the program).
fn sectionOf(o: *const Object, index: usize) ?Atom.Section {
    const sh = o.shdrs[index];
    if (sh.sh_flags & elf.SHF_ALLOC == 0 or sh.sh_flags & elf.SHF_EXCLUDE != 0 or sh.sh_type == elf.SHT_NULL) return null;
    // GCC's .eh_frame is PROGBITS.
    const name = o.sectionName(index);
    if (std.mem.eql(u8, name, ".eh_frame") or std.mem.eql(u8, name, ".note.gnu.property")) return null;
    switch (sh.sh_type) {
        elf.SHT_GROUP, elf.SHT_X86_64_UNWIND => return null,
        else => {},
    }
    switch (sh.sh_type) {
        elf.SHT_PREINIT_ARRAY => return .preinit_array,
        elf.SHT_INIT_ARRAY => return .init_array,
        elf.SHT_FINI_ARRAY => return .fini_array,
        else => {},
    }
    if (sh.sh_flags & elf.SHF_TLS != 0) return if (sh.sh_type == elf.SHT_NOBITS) .tbss else .tdata;
    if (sh.sh_type == elf.SHT_NOBITS) return .bss;
    if (sh.sh_flags & elf.SHF_EXECINSTR != 0) return .text;
    if (sh.sh_flags & elf.SHF_WRITE != 0) return .data;
    return .rodata;
}

/// The atoms of the loaded objects, and the link-time values they use.
pub const Converted = struct {
    atoms: []const Atom,
    values: []const Elf.Value,
    /// The objects' functions and objects within their sections' atoms,
    /// for .symtab, except those that name their atom.
    symbols: []const Elf.LocalSymbol,
    /// Their unwind and debug sections, which the link copies.
    sections: []const Elf.InputSection,
    /// The atoms of init and fini arrays and of sections the link keeps by
    /// name (`Sections.isKept`), and whether there are any of the latter.
    places: []const PlacedAtom,
    named: bool,
};

/// R_X86_64_NONE and R_AARCH64_NONE: changes nothing, and may be past the
/// end of its section.
pub const r_none = 0;

/// Clang's `-Wa,--crel`.
pub const sht_crel = 0x40000014;
pub const sht_llvm_call_graph_profile = 0x6fff4c09;

const PlacedAtom = struct { key: SymbolKey, name: []const u8 };

/// The name and version that `.symver` gives the definition of `name`.
pub fn boundVersion(in: *const ElfInput, name: []const u8) ?struct { name: []const u8, version: []const u8 } {
    const d = in.defs.get(name) orelse return null;
    const o = &in.objects.items[d.object];
    const base, const version = std.mem.cutScalar(u8, o.rawName(o.syms[d.sym]), '@') orelse return null;
    return .{ .name = base, .version = std.mem.cutPrefix(u8, version, "@") orelse version };
}

/// Converts every loaded object into atoms. `ctx` resolves what the
/// objects leave undefined: `zigExport(name) !?SymbolKey` (the
/// compilation's exports, which come before the objects') and
/// `rtExport(name) !?SymbolKey` (compiler_rt, after them). Undefined
/// strong names and unsupported relocations go to `errors`.
pub fn convert(in: *ElfInput, ctx: anytype) !Converted {
    const arena = in.arena;
    var atoms: std.ArrayList(Atom) = .empty;
    var values: std.ArrayList(Elf.Value) = .empty;
    var symbols: std.ArrayList(Elf.LocalSymbol) = .empty;
    var sections: std.ArrayList(Elf.InputSection) = .empty;
    var weak_used = false;
    var ifuncs: std.AutoHashMapUnmanaged(SymbolKey, void) = .empty;
    var c: Converter(@TypeOf(ctx)) = .{ .in = in, .ctx = ctx, .atoms = &atoms, .sections = &sections, .weak_used = &weak_used };
    // Two strong definitions of a name, one Zig's, are an error, as ld's.
    var defs = in.defs.iterator();
    while (defs.next()) |d| if (!d.value_ptr.weak) if (try ctx.zigExport(d.key_ptr.*) != null) {
        try in.errors.append(arena, try arena.print("duplicate symbol: {s}, defined by the Zig code and in {s}", .{ d.key_ptr.*, in.objects.items[d.value_ptr.object].path }));
    };
    for (in.objects.items) |*o| {
        c.o = o;
        c.names = try arena.realloc(c.names, o.shdrs.len);
        @memset(c.names, 0);
        var s = o.syms.len;
        while (s > o.first_global) {
            s -= 1;
            const sym = o.syms[s];
            // A global names its section's atom when it covers the whole
            // section, so that the atom's symbol has the symbol's size;
            // a hidden one stays a symbol of its own, with its visibility
            // (`Elf.LocalSymbol.visibility`).
            const section = o.symSection(s);
            if (sym.st_value == 0 and section != elf.SHN_UNDEF and section < o.shdrs.len and
                sym.st_size == o.shdrs[section].sh_size and !hidden(in.visibility.get(o.symName(sym)) orelse 0)) c.names[section] = @intCast(s);
        }
        c.whole = try arena.realloc(c.whole, o.shdrs.len);
        @memset(c.whole, false);
        for (o.shdrs, 0..) |sh, i| {
            // LLVM writes those of its call graph profile, an excluded
            // section, as REL everywhere.
            if ((sh.sh_type == elf.SHT_REL or sh.sh_type == sht_crel) and
                (sh.sh_info >= o.shdrs.len or o.shdrs[sh.sh_info].sh_flags & elf.SHF_EXCLUDE == 0)) try c.fail("{s}: bs does not link the relocations of section '{s}', which are {s} rather than RELA, yet", .{ o.path, o.sectionName(i), if (sh.sh_type == elf.SHT_REL) "REL" else "CREL" });
            try c.section(@intCast(i));
        }
        try c.inputSections();
        // GNU indirect functions (`ifunc`, `target_clones`): their stubs
        // and slots where the loader calls the resolvers, else refused
        // rather than linked as the resolvers.
        for (o.syms, 0..) |sym, s_index| if (sym.st_type() == elf.STT_GNU_IFUNC and sym.st_shndx != elf.SHN_UNDEF and
            o.symSection(s_index) < o.shdrs.len and !o.discarded[o.symSection(s_index)])
        {
            if (!in.dynamic) {
                try in.errors.append(arena, try arena.print("{s}: bs links GNU indirect functions (STT_GNU_IFUNC, from __attribute__((ifunc)) or __attribute__((target_clones))) only into executables that link libc and shared libraries, whose loader calls their resolvers: {s}", .{ o.path, o.symName(sym) }));
                continue;
            }
            const ifunc = try in.ifuncAtoms(o, @intCast(s_index));
            if ((try ifuncs.getOrPut(arena, ifunc.stub.key)).found_existing) continue;
            try atoms.appendSlice(arena, &.{ ifunc.slot, ifunc.stub });
        };
        for (o.syms, 0..) |sym, s_index| {
            const ty = sym.st_type();
            // Assembly labels are STT_NOTYPE; the assembler's own `.L`
            // labels stay out, as upstream's.
            if (ty != elf.STT_FUNC and ty != elf.STT_OBJECT and ty != elf.STT_TLS and ty != elf.STT_NOTYPE) continue;
            const section = o.symSection(s_index);
            if (section >= o.shdrs.len or !c.whole[section]) continue;
            const name = o.symName(sym);
            if (name.len == 0 or std.mem.startsWith(u8, name, ".L")) continue;
            // A global's merged visibility, a local's own.
            const vis: u2 = if (s_index >= o.first_global) in.visibility.get(name) orelse 0 else @truncate(sym.st_other);
            // The definition the link keeps, unless the merged visibility
            // hides it.
            const bind: @FieldType(Elf.LocalSymbol, "bind") = if (in.lld and s_index >= o.first_global and in.isKept(o, @intCast(s_index), name) and !hidden(vis))
                if (sym.st_bind() == elf.STB_WEAK) .weak else .global
            else
                .local;
            if (bind == .local and c.names[section] == s_index) continue;
            const at = sectionTarget(o, section, sym.st_value);
            try symbols.append(arena, .{ .name = name, .atom = at.key, .offset = at.offset, .size = sym.st_size, .bind = bind, .visibility = @fromBackingInt(@intCast(vis)) });
        }
    }
    for (in.commons.keys(), in.commons.values()) |name, common| {
        if (in.defs.contains(name)) continue;
        try atoms.append(arena, .{
            .key = commonKey(name),
            .name = name,
            .section = .bss,
            .alignment = .fromByteUnits(std.math.ceilPowerOfTwoAssert(u64, @max(1, common.alignment))),
            .bytes = &.{},
            .zero_fill = common.size,
            .targets = &.{},
            .relocs = &.{},
            .unwind = .none,
        });
    }
    // A global absolute definition (`.set sym, 0x1234`) binds through
    // `lookup`, the Zig code's externs included, which no object
    // relocation goes through, so its value is listed whether or not one
    // names it.
    var abs_defs = in.defs.valueIterator();
    while (abs_defs.next()) |d| {
        const sym = in.objects.items[d.object].syms[d.sym];
        if (sym.st_shndx == elf.SHN_ABS) _ = try c.absolute(sym.st_value);
    }
    try c.reportUndefined();
    try sortArrays(arena, atoms.items, c.arrays.items);
    if (weak_used) try values.append(arena, .{ .key = undefined_weak_key, .value = 0 });
    try values.appendSlice(arena, c.abs_values.items);
    return .{ .atoms = atoms.items, .values = values.items, .symbols = symbols.items, .sections = sections.items, .places = c.places.items, .named = c.named };
}

/// The objects' globals a shared object exports, after `convert`: those
/// with default or protected visibility that the Zig code does not
/// define (`skip`), at their place in their sections' atoms, sorted by
/// name.
pub fn dynamicExports(in: *ElfInput, skip: anytype) ![]ElfDynamic.Export {
    var out: std.ArrayList(ElfDynamic.Export) = .empty;
    var it = in.defs.iterator();
    while (it.next()) |d| {
        const name = d.key_ptr.*;
        if (try skip.zigExport(name) != null) continue;
        const o = &in.objects.items[d.value_ptr.object];
        const sym = o.syms[d.value_ptr.sym];
        const vis = in.visibility.get(name) orelse 0;
        if (vis == 1 or vis == 2) continue;
        const t = try in.symTarget(o, d.value_ptr.sym, 0) orelse continue;
        const base, const version = std.mem.cutScalar(u8, o.rawName(sym), '@') orelse .{ name, null };
        try out.append(in.arena, .{ .key = t.key, .name = base, .bound = version, .offset = t.offset, .size = sym.st_size, .weak = d.value_ptr.weak, .visibility = if (vis == 3) .protected else .default });
    }
    for (in.commons.keys(), in.commons.values()) |name, common| {
        if (in.defs.contains(name) or try skip.zigExport(name) != null) continue;
        const vis = in.visibility.get(name) orelse 0;
        if (vis == 1 or vis == 2) continue;
        try out.append(in.arena, .{ .key = commonKey(name), .name = name, .size = common.size, .visibility = if (vis == 3) .protected else .default });
    }
    std.mem.sortUnstable(ElfDynamic.Export, out.items, {}, struct {
        fn lt(_: void, a: ElfDynamic.Export, b: ElfDynamic.Export) bool {
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lt);
    return out.items;
}

/// The contents of SHF_COMPRESSED section `bytes` (`-gz`), or null if they
/// are not what its header says.
pub fn decompress(arena: Allocator, bytes: []const u8) Allocator.Error!?[]const u8 {
    if (bytes.len < @sizeOf(elf.Elf64_Chdr)) return null;
    const header = std.mem.bytesToValue(elf.Elf64_Chdr, bytes[0..@sizeOf(elf.Elf64_Chdr)]);
    // The densest there is: zstd's block of 128 KiB of one byte takes four.
    if (header.ch_size / (1 << 15) > bytes.len) return null;
    var in: Io.Reader = .fixed(bytes[@sizeOf(elf.Elf64_Chdr)..]);
    var out: Io.Writer = .fixed(try arena.alloc(u8, @intCast(header.ch_size)));
    switch (header.ch_type) {
        .ZLIB => {
            var stream: std.compress.flate.Decompress = .init(&in, .zlib, &.{});
            _ = stream.reader.streamRemaining(&out) catch return null;
        },
        .ZSTD => {
            const zstd = std.compress.zstd;
            var stream: zstd.Decompress = .init(&in, try arena.alloc(u8, zstd.default_window_len + zstd.block_size_max), .{});
            _ = stream.reader.streamRemaining(&out) catch return null;
        },
        else => return null,
    }
    return if (out.end == out.buffer.len) out.buffer else null;
}

// Random inputs, each object with a name of its own that others reference,
// against a direct reading of what upstream's two linkers do.
test "the order of objects and archive members" {
    const n = 9;
    const names = [n][]const u8{ "a", "b", "c", "d", "e", "f", "g", "h", "i" };
    const Ctx = struct {
        const Self = @This();

        pub fn zigExport(_: Self, _: []const u8) !?SymbolKey {
            return null;
        }
    };
    const Model = struct {
        const Self = @This();

        /// The names each object references, and its archive (0: none).
        refs: [n][2]u8,
        archive: [n]u8,
        order: std.ArrayList(u8) = .empty,
        /// The archive members seen so far.
        seen: [n]bool = @splat(false),

        fn has(m: *const Self, i: u8) bool {
            return std.mem.findScalar(u8, m.order.items, i) != null;
        }
        fn add(m: *Self, gpa: Allocator, i: u8) !void {
            if (m.has(i)) return;
            try m.order.append(gpa, i);
            for (m.refs[i]) |r| if (m.seen[r]) try m.add(gpa, r);
        }
    };
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    for (0..200) |seed| {
        errdefer print("seed {d}\n", .{seed});
        _ = arena_state.reset(.retain_capacity);
        const arena = arena_state.allocator();
        var prng: std.Random.DefaultPrng = .init(seed);
        const random = prng.random();
        var m: Model = .{ .refs = undefined, .archive = undefined };
        // Objects 0 to 8 stand in that order, neighbors in one archive.
        for (&m.refs, &m.archive, 0..) |*r, *a, i| {
            for (r) |*x| x.* = random.uintLessThan(u8, n);
            a.* = if (random.uintLessThan(u8, 3) == 0) 0 else if (i > 0 and m.archive[i - 1] != 0 and random.boolean()) m.archive[i - 1] else @intCast(i + 1);
        }
        for ([_]bool{ false, true }) |lld| {
            var in: ElfInput = .init(arena);
            in.lld = lld;
            var members: std.ArrayList(Archive.Input) = .empty;
            for (names, m.refs, m.archive, 0..) |name, refs, archive, i| {
                const targets = [2]SymbolKey{ .fromName(names[refs[0]]), .fromName(names[refs[1]]) };
                const atom: Atom = .{ .key = .fromName(name), .name = name, .section = .data, .alignment = .@"8", .bytes = &@as([16]u8, @splat(0)), .targets = &targets, .relocs = &.{ .init(0, .x86_64_abs64, 0, 0), .init(8, .x86_64_abs64, 1, 0) }, .zero_fill = 0, .unwind = .none };
                var imports: std.ArrayList(ElfObject.Import) = .empty;
                for (refs, 0..) |r, k| if (r != i and (k == 0 or r != refs[0])) try imports.append(arena, .{ .key = .fromName(names[r]), .name = names[r] });
                const bytes = try ElfObject.emit(arena, testing.io, &.{atom}, .{ .entry = null }, .{ .exports = &.{ .{ .key = atom.key, .name = name }, .{ .key = atom.key, .name = "weak", .weak = true } }, .imports = imports.items });
                if (archive == 0) {
                    try in.addObject(name, bytes);
                    continue;
                }
                try members.append(arena, .{ .name = name, .bytes = bytes });
                if (i + 1 < n and m.archive[i + 1] == archive) continue;
                try in.addArchive("", try Archive.build(arena, members.items), false);
                members.clearRetainingCapacity();
            }
            try in.pull(&.{"e"}, Ctx{});

            // LLD reads the inputs once: what an object references and an
            // archive before it has follows the object.
            m.order = .empty;
            m.seen = @splat(!lld);
            var wanted: [n]bool = @splat(false);
            for (m.archive, 0..) |archive, i| {
                m.seen[i] = archive != 0;
                for (m.order.items) |o| for (m.refs[o]) |r| {
                    wanted[r] = true;
                };
                if (archive == 0 or i == 4 or wanted[i]) try m.add(arena, @intCast(i));
            }
            if (!lld) {
                // Upstream's own keeps what the objects reach where it is.
                for (0..n) |_| for (0..m.order.items.len) |k| {
                    for (m.refs[m.order.items[k]]) |r| if (!m.has(r)) try m.order.append(arena, r);
                };
                std.mem.sortUnstable(u8, m.order.items, {}, std.sort.asc(u8));
            }
            try testing.expectEqual(0, in.errors.items.len);
            try testing.expectEqual(m.order.items.len, in.objects.items.len);
            for (m.order.items, in.objects.items) |i, o| try testing.expect(std.mem.containsAtLeast(u8, o.path, 1, names[i]));
            try testing.expectEqual(0, in.defs.get("weak").?.object);
        }
    }
}

test "one strong reference makes an import strong" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const Ctx = struct {
        weak: *bool,

        const Self = @This();
        pub fn zigExport(_: Self, _: []const u8) !?SymbolKey {
            return null;
        }
        pub fn rtExport(_: Self, _: []const u8) !?SymbolKey {
            return null;
        }
        pub fn sectionBound(_: Self, _: []const u8) !?SymbolKey {
            return null;
        }
        pub fn importSym(self: Self, name: []const u8, weak: bool) !?SymbolKey {
            self.weak.* = self.weak.* and weak;
            return .fromName(name);
        }
        pub fn weakImport(_: Self, _: []const u8) !?SymbolKey {
            return null;
        }
        pub fn copySym(_: Self, _: []const u8) !?u64 {
            return null;
        }
    };
    // Bit i of `strong`: object i's reference is.
    inline for (.{ ElfInput, MachOInput }) |Linker| for (0..4) |strong| {
        const elf_input = Linker == ElfInput;
        var in: Linker = .init(arena);
        for ([_][]const u8{ "a", "b" }, 0..) |name, i| {
            const atom: Atom = .{ .key = .fromName(name), .name = name, .section = .data, .alignment = .@"8", .bytes = &@as([8]u8, @splat(0)), .targets = &.{.fromName("x")}, .relocs = &.{.init(0, if (elf_input) .x86_64_abs64 else .aarch64_abs64, 0, 0)}, .zero_fill = 0, .unwind = .none };
            const exports = [_]ElfObject.Export{.{ .key = atom.key, .name = name }};
            const imports = [_]ElfObject.Import{.{ .key = .fromName("x"), .name = "x", .weak = strong >> @intCast(i) & 1 == 0 }};
            try in.addObject(name, if (elf_input)
                try ElfObject.emit(arena, testing.io, &.{atom}, .{ .entry = null }, .{ .exports = &exports, .imports = &imports })
            else
                try MachOObject.emit(arena, &.{atom}, .{ .exports = &exports, .imports = &imports }));
        }
        var weak = true;
        const ctx: Ctx = .{ .weak = &weak };
        try in.pull(&.{}, ctx);
        _ = try in.convert(ctx);
        try testing.expectEqual(0, in.errors.items.len);
        try testing.expectEqual(strong == 0, weak);
    };
}

test "unwind info names a personality function of a shared library or an error" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const Ctx = struct {
        library: bool,

        const Self = @This();
        pub fn zigExport(_: Self, _: []const u8) !?SymbolKey {
            return null;
        }
        pub fn rtExport(_: Self, name: []const u8) !?SymbolKey {
            return if (std.mem.eql(u8, name, "personality")) null else .fromName(name);
        }
        pub fn sectionBound(_: Self, _: []const u8) !?SymbolKey {
            return null;
        }
        pub fn importSym(self: Self, name: []const u8, _: bool) !?SymbolKey {
            return if (self.library) .fromName(name) else null;
        }
        pub fn weakImport(_: Self, _: []const u8) !?SymbolKey {
            return null;
        }
        pub fn copySym(_: Self, _: []const u8) !?u64 {
            return null;
        }
    };
    for ([_]bool{ true, false }) |library| {
        var in: ElfInput = .init(arena);
        try in.addObject("every.o", @embedFile("elf_input_every.o"));
        const ctx: Ctx = .{ .library = library };
        try in.pull(&.{}, ctx);
        const c = try in.convert(ctx);
        if (!library) {
            try testing.expectEqual(1, in.errors.items.len);
            try testing.expect(std.mem.find(u8, in.errors.items[0], "personality") != null);
            continue;
        }
        try testing.expectEqual(0, in.errors.items.len);
        const stub = for (c.atoms) |a| {
            if (std.mem.eql(u8, a.name, "personality@plt")) break a.key;
        } else return error.NoStub;
        var reached = false;
        for (c.sections) |s| for (s.relocs) |r| {
            if (s.kind == .eh_frame and r.kind == .abs32) reached = reached or s.targets[r.target] == stub;
        };
        try testing.expect(reached);
    }
}

/// Tests' damage to a field: a small, neighboring or boundary value.
pub fn damage(random: std.Random, field: []u8) void {
    const old = std.mem.readVarInt(u64, field, .little);
    const new = switch (random.uintLessThan(u8, 6)) {
        0 => random.uintLessThan(u64, 40),
        1 => old +% 1,
        2 => old -% 1,
        3 => old ^ @as(u64, 1) << random.int(u6),
        4 => @as(u64, 1) << random.int(u6),
        else => @as(u64, std.math.maxInt(u64)) << random.uintLessThan(u6, 5),
    };
    for (field, 0..) |*b, i| b.* = @truncate(new >> @intCast(8 * i));
}

// A damaged object is an error, or links as what it now says. Debug's safety
// checks catch a read past a section, and the test's time an endless loop.
test "damaged objects" {
    try damagedObjects(@embedFile("elf_input_every.o"), .x86_64);
    try damagedObjects(@embedFile("elf_input_every_aarch64.o"), .aarch64);
}

/// `object` with `shift` empty sections before its own, so that their
/// indices need the forms for more than 16 bits.
fn withSectionsBefore(arena: Allocator, object: []const u8, shift: u32) ![]u8 {
    var eh = std.mem.bytesToValue(elf.Elf64_Ehdr, object[0..@sizeOf(elf.Elf64_Ehdr)]);
    const shdrs = try arena.alloc(elf.Elf64_Shdr, eh.e_shnum);
    @memcpy(std.mem.sliceAsBytes(shdrs), object[@intCast(eh.e_shoff)..][0 .. shdrs.len * @sizeOf(elf.Elf64_Shdr)]);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, object);
    var wide: elf.Elf64_Shdr = std.mem.zeroes(elf.Elf64_Shdr);
    for (shdrs, 0..) |*sh, i| {
        const bytes: []u8 = if (sh.sh_type == elf.SHT_NOBITS) &.{} else out.items[@intCast(sh.sh_offset)..][0..@intCast(sh.sh_size)];
        if (sh.sh_link != 0) sh.sh_link += shift;
        switch (sh.sh_type) {
            elf.SHT_RELA => sh.sh_info += shift,
            elf.SHT_GROUP => for (std.mem.bytesAsSlice(u32, bytes)[1..]) |*m| {
                m.* += shift;
            },
            elf.SHT_SYMTAB => {
                const syms = std.mem.bytesAsSlice(elf.Elf64_Sym, bytes);
                const table = try arena.alloc(u32, syms.len);
                for (syms, table) |*sym, *section| {
                    const own = sym.st_shndx != 0 and sym.st_shndx < elf.SHN_LORESERVE;
                    section.* = if (own) sym.st_shndx + shift else 0;
                    if (own) sym.st_shndx = 0xffff;
                }
                wide.sh_type = elf.SHT_SYMTAB_SHNDX;
                wide.sh_link = @intCast(i + shift);
                wide.sh_size = table.len * 4;
                wide.sh_entsize = 4;
                wide.sh_offset = out.items.len;
                try out.appendSlice(arena, std.mem.sliceAsBytes(table));
            },
            else => {},
        }
    }
    const before = try arena.alloc(elf.Elf64_Shdr, shift + 1);
    @memset(before, std.mem.zeroes(elf.Elf64_Shdr));
    before[0].sh_size = shift + shdrs.len + 1;
    before[0].sh_link = eh.e_shstrndx + shift;
    eh.e_shoff = out.items.len;
    eh.e_shnum = 0;
    eh.e_shstrndx = 0xffff;
    try out.appendSlice(arena, std.mem.sliceAsBytes(before));
    try out.appendSlice(arena, std.mem.sliceAsBytes(shdrs[1..]));
    try out.appendSlice(arena, std.mem.asBytes(&wide));
    @memcpy(out.items[0..@sizeOf(elf.Elf64_Ehdr)], std.mem.asBytes(&eh));
    return out.items;
}

fn damagedObjects(every: []const u8, arch: Atom.Unwind.Arch) !void {
    const Ctx = struct {
        const Self = @This();
        pub fn zigExport(_: Self, _: []const u8) !?SymbolKey {
            return null;
        }
        pub fn rtExport(_: Self, _: []const u8) !?SymbolKey {
            return .fromName("once");
        }
        pub fn sectionBound(_: Self, _: []const u8) !?SymbolKey {
            return null;
        }
        pub fn importSym(_: Self, _: []const u8, _: bool) !?SymbolKey {
            return null;
        }
        pub fn weakImport(_: Self, _: []const u8) !?SymbolKey {
            return null;
        }
        pub fn copySym(_: Self, _: []const u8) !?u64 {
            return null;
        }
    };
    const Link = struct {
        /// The image the object links to, or null if it does not.
        fn f(arena: Allocator, bytes: []const u8, cpu: Atom.Unwind.Arch) !?[]const u8 {
            var in: ElfInput = .init(arena);
            in.arch = cpu;
            in.addObject("every.o", bytes) catch |err| return if (err == error.InvalidObject) null else err;
            try in.pull(&.{}, Ctx{});
            const c = try in.convert(Ctx{});
            if (in.errors.items.len != 0) return null;
            var atoms: std.ArrayList(Atom) = .empty;
            try atoms.append(arena, .{ .key = .fromName("once"), .name = "external", .section = .text, .alignment = .@"1", .bytes = &.{0xc3}, .targets = &.{}, .relocs = &.{}, .zero_fill = 0, .unwind = .none });
            // The image is in memory here.
            for (c.atoms) |a| if (a.alignment.toByteUnits() > 1 << 16) return "";
            try atoms.appendSlice(arena, c.atoms);
            var diag: Elf.Diagnostic = .{};
            return Elf.emit(arena, testing.io, atoms.items, .{ .arch = cpu, .entry = null, .threads = 1, .diag = &diag, .values = c.values, .local_symbols = c.symbols, .input_sections = c.sections }) catch |err| switch (err) {
                error.RelocationOverflow, error.InvalidRelocation, error.InvalidInput, error.AlignmentTooLarge, error.OutOfMemory => return null,
                else => return err,
            };
        }
    };
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const image = try Link.f(arena_state.allocator(), every, arch);
    try testing.expect(image != null);
    // Section indices past 16 bits change nothing. The first section's is
    // what SHN_ABS is in 16 bits.
    const many = try withSectionsBefore(arena_state.allocator(), every, elf.SHN_ABS - 1);
    try testing.expectEqualSlices(u8, image.?, (try Link.f(arena_state.allocator(), many, arch)).?);

    const o = try parseObjectFor(arena_state.allocator(), "", every, arch);
    const shoff = @intFromPtr(o.shdrs.ptr) - @intFromPtr(o.bytes.ptr);
    // Where the fields of each table are, and their sizes.
    const Table = struct { at: usize, n: usize, entry: usize, fields: []const [2]u8 };
    var tables: std.ArrayList(Table) = .empty;
    defer tables.deinit(testing.allocator);
    const headers: Table = .{ .at = shoff, .n = o.shdrs.len, .entry = 64, .fields = &.{ .{ 0, 4 }, .{ 4, 4 }, .{ 8, 8 }, .{ 24, 8 }, .{ 32, 8 }, .{ 40, 4 }, .{ 44, 4 }, .{ 48, 8 }, .{ 56, 8 } } };
    try tables.appendNTimes(testing.allocator, headers, 8);
    try tables.append(testing.allocator, .{ .at = 0, .n = 1, .entry = 64, .fields = &.{ .{ 16, 2 }, .{ 40, 8 }, .{ 58, 2 }, .{ 60, 2 }, .{ 62, 2 } } });
    for (o.shdrs) |sh| if (sh.sh_type != elf.SHT_NOBITS and sh.sh_size >= 8) try tables.append(testing.allocator, .{
        .at = @intCast(sh.sh_offset),
        .n = @intCast(sh.sh_size / @max(sh.sh_entsize, 8)),
        .entry = @intCast(@max(sh.sh_entsize, 8)),
        .fields = switch (sh.sh_type) {
            elf.SHT_SYMTAB => &.{ .{ 0, 4 }, .{ 4, 1 }, .{ 5, 1 }, .{ 6, 2 }, .{ 8, 8 }, .{ 16, 8 } },
            elf.SHT_RELA => &.{ .{ 0, 8 }, .{ 8, 4 }, .{ 12, 4 }, .{ 16, 8 } },
            else => &.{ .{ 0, 1 }, .{ 0, 4 }, .{ 4, 4 }, .{ 0, 8 } },
        },
    });
    var linked: usize = 0;
    const seeds = 1500;
    for (0..seeds) |seed| {
        errdefer print("{t} seed {d}\n", .{ arch, seed });
        var prng: std.Random.DefaultPrng = .init(seed);
        const random = prng.random();
        _ = arena_state.reset(.retain_capacity);
        const bytes = try arena_state.allocator().dupe(u8, every);
        for (0..1 + random.uintLessThan(usize, 2)) |_| {
            const t = tables.items[random.uintLessThan(usize, tables.items.len)];
            const field = t.fields[random.uintLessThan(usize, t.fields.len)];
            damage(random, bytes[t.at + random.uintLessThan(usize, t.n) * t.entry + field[0] ..][0..field[1]]);
        }
        const len = if (random.uintLessThan(u8, 20) == 0) random.uintLessThan(usize, bytes.len) else bytes.len;
        const links = try Link.f(arena_state.allocator(), bytes[0..len], arch) != null;
        linked += @intFromBool(links);
        // `build-obj` of the object is an error, or another object.
        var diag: []const u8 = "";
        const both: []const ElfMerge.Input = &.{ .{ .path = "every.o", .bytes = bytes[0..len] }, .{ .path = "again.o", .bytes = bytes[0..len] } };
        const merged = ElfMerge.merge(arena_state.allocator(), arena_state.allocator(), both[0 .. 1 + seed % 2], arch, &diag) catch |err| {
            if (err == error.OutOfMemory) return err;
            try testing.expect(diag.len != 0);
            if (std.mem.find(u8, diag, "FDE points at no record") != null) try testing.expect(!links);
            continue;
        };
        const again = try Link.f(arena_state.allocator(), merged, arch) != null;
        if (seed % 2 == 0) try testing.expectEqual(links, again);
    }
    // Neither every object nor none.
    try testing.expect(linked > seeds / 10 and linked < seeds * 9 / 10);
}

test decompress {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const text = "abcabcabcabcabcabc-end";
    for ([_]elf.COMPRESS{ .ZLIB, .ZSTD }, [_][]const u8{
        "\x78\xda\x4b\x4c\x4a\x4e\x44\x45\xba\xa9\x79\x29\x00\x60\x33\x08\x49",
        "\x28\xb5\x2f\xfd\x24\x16\x6d\x00\x00\x38\x61\x62\x63\x2d\x65\x6e\x64\x01\x00\x76\x6e\x08\x6e\x51\xf5\x91",
    }) |kind, data| for ([_]u64{ text.len, text.len + 1, text.len - 1 }) |size| {
        const header: elf.Elf64_Chdr = .{ .ch_type = kind, .ch_size = size, .ch_addralign = 1 };
        const got = try decompress(arena.allocator(), try std.mem.concat(arena.allocator(), u8, &.{ std.mem.asBytes(&header), data }));
        try testing.expectEqualDeep(if (size == text.len) @as([]const u8, text) else null, got);
    };
}

const ArrayAtom = struct { atom: u32, priority: u32 };

/// Orders the atoms of each init and fini array by priority, keeping the
/// input order among equal ones, within the places those atoms hold in
/// `atoms`.
fn sortArrays(arena: Allocator, atoms: []Atom, arrays: []const ArrayAtom) !void {
    if (arrays.len == 0) return;
    const sorted = try arena.alloc(ArrayAtom, arrays.len);
    const moved = try arena.alloc(Atom, arrays.len);
    for ([_]Atom.Section{ .preinit_array, .init_array, .fini_array }) |kind| {
        var n: usize = 0;
        for (arrays) |e| if (atoms[e.atom].section == kind) {
            sorted[n] = e;
            n += 1;
        };
        std.sort.insertion(ArrayAtom, sorted[0..n], {}, struct {
            fn lessThan(_: void, x: ArrayAtom, y: ArrayAtom) bool {
                return x.priority < y.priority;
            }
        }.lessThan);
        for (sorted[0..n], moved[0..n]) |e, *m| m.* = atoms[e.atom];
        var k: usize = 0;
        for (arrays) |e| if (atoms[e.atom].section == kind) {
            atoms[e.atom] = moved[k];
            k += 1;
        };
    }
}

fn Converter(comptime Ctx: type) type {
    return struct {
        in: *ElfInput,
        ctx: Ctx,
        o: *const Object = undefined,
        atoms: *std.ArrayList(Atom),
        sections: *std.ArrayList(Elf.InputSection),
        weak_used: *bool,
        abs_values: std.ArrayList(Elf.Value) = .empty,
        list: Atom.RelocList = .{},
        /// Per section of `o`: the symbol naming its atom, or 0.
        names: []u32 = &.{},
        /// Per section of `o`: whether it became one atom of its own.
        whole: []bool = &.{},
        /// Per section of `o`: its index in `sections`, or `no_input`.
        input_of: []u32 = &.{},
        /// How each global name the objects reference resolved.
        resolved: std.StringHashMapUnmanaged(Resolved) = .empty,
        /// `Converted.places` and `Converted.named`.
        places: std.ArrayList(PlacedAtom) = .empty,
        named: bool = false,
        /// The init and fini arrays' atoms, in input order.
        arrays: std.ArrayList(ArrayAtom) = .empty,
        /// The strong names nothing defines, each with the objects that
        /// reference it, in input order, for one error per name.
        undefs: std.array_hash_map.String(std.ArrayList([]const u8)) = .empty,

        const Self = @This();

        fn undefinedSymbol(c: *Self, name: []const u8) Allocator.Error!void {
            const gop = try c.undefs.getOrPut(c.in.arena, name);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            const objects = gop.value_ptr;
            // Objects convert one at a time, so a repeat is the last one.
            if (objects.items.len == 0 or objects.items[objects.items.len - 1].ptr != c.o.path.ptr) try objects.append(c.in.arena, c.o.path);
        }

        /// Reports `undefs`: "undefined symbol: X (referenced by a.o,
        /// b.o and 3 more objects)".
        fn reportUndefined(c: *Self) Allocator.Error!void {
            const max_listed = 8;
            for (c.undefs.keys(), c.undefs.values()) |name, objects| {
                var msg: std.ArrayList(u8) = .empty;
                try msg.print(c.in.arena, "undefined symbol: {s} (referenced by ", .{name});
                for (objects.items[0..@min(objects.items.len, max_listed)], 0..) |path, i| {
                    if (i != 0) try msg.appendSlice(c.in.arena, ", ");
                    try msg.appendSlice(c.in.arena, path);
                }
                if (objects.items.len > max_listed) try msg.print(c.in.arena, " and {d} more objects", .{objects.items.len - max_listed});
                try msg.append(c.in.arena, ')');
                try c.in.errors.append(c.in.arena, msg.items);
            }
        }

        fn fail(c: *Self, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
            try c.in.errors.append(c.in.arena, try c.in.arena.print(fmt, args));
        }

        fn section(c: *Self, index: u32) !void {
            const o = c.o;
            if (o.discarded[index]) return;
            const kind = o.kinds[index] orelse return;
            const sh = o.shdrs[index];
            const name = o.sectionName(index);
            if (std.mem.startsWith(u8, name, ".ctors") or std.mem.startsWith(u8, name, ".dtors")) {
                return c.fail("{s}: bs does not link section '{s}' (legacy constructors and destructors); compile with .init_array", .{ o.path, name });
            }
            const arena = c.in.arena;
            if (o.pieces[index]) |pieces| {
                const it = mergeIterator(o, index);
                for (pieces) |p| try c.atoms.append(arena, .{
                    .key = p.key,
                    .name = "",
                    .section = kind,
                    .alignment = it.alignment,
                    .bytes = it.pieceBytes(p),
                    .zero_fill = 0,
                    .targets = &.{},
                    .relocs = &.{},
                    .unwind = .none,
                });
                return;
            }
            var bytes = o.sectionBytes(index);
            c.list.targets.clearRetainingCapacity();
            c.list.relocs.clearRetainingCapacity();
            if (o.rela_of[index] != 0) {
                const rela = o.rela_of[index];
                const relas = std.mem.bytesAsSlice(elf.Elf64_Rela, o.sectionBytes(rela));
                var copy: ?[]u8 = null;
                var k: usize = 0;
                while (k < relas.len) : (k += 1) {
                    if (relas[k].r_type() == r_none) continue;
                    k += try c.reloc(index, relas, k, bytes, &copy);
                }
                if (copy) |b| bytes = b;
                c.list.sort();
            }
            switch (kind) {
                .preinit_array, .init_array, .fini_array => try c.arrays.append(arena, .{
                    .atom = @intCast(c.atoms.items.len),
                    .priority = Sections.priority(name) orelse return c.fail("{s}: section '{s}' has an invalid priority", .{ o.path, name }),
                }),
                else => {},
            }
            c.whole[index] = true;
            const at = sectionTarget(o, index, 0);
            const array = Sections.arrayOf(name) != null;
            if (array or Sections.isKept(name)) {
                try c.places.append(arena, .{ .key = at.key, .name = name });
                c.named = c.named or !array;
            }
            try c.atoms.append(arena, .{
                .key = at.key,
                .name = c.atomName(index),
                .section = kind,
                .alignment = sectionAlignment(sh),
                .bytes = if (kind.isZeroFill()) &.{} else bytes,
                .zero_fill = if (kind.isZeroFill()) sh.sh_size else 0,
                .targets = try arena.dupe(SymbolKey, c.list.targets.keys()),
                .relocs = try arena.dupe(Atom.Reloc, c.list.relocs.items),
                .unwind = .none,
            });
        }

        const no_input = std.math.maxInt(u32);

        /// Adds `o`'s unwind and debug sections to `sections`: each debug
        /// section whole, and .eh_frame without the FDEs of sections the
        /// link dropped (later copies of a COMDAT group).
        fn inputSections(c: *Self) !void {
            const o = c.o;
            const arena = c.in.arena;
            c.input_of = try arena.realloc(c.input_of, o.shdrs.len);
            @memset(c.input_of, no_input);
            for (o.shdrs, 0..) |sh, i| {
                if (o.discarded[i] or sh.sh_type == elf.SHT_NOBITS or sh.sh_type == elf.SHT_RELA) continue;
                const name = o.sectionName(i);
                const kind = Elf.InputKind.fromName(name) orelse continue;
                // Only an allocated .eh_frame is the unwinder's.
                if ((kind == .eh_frame) != (sh.sh_flags & elf.SHF_ALLOC != 0)) continue;
                var bytes = o.sectionBytes(i);
                if (sh.sh_flags & elf.SHF_COMPRESSED != 0) bytes = try decompress(arena, bytes) orelse {
                    try c.fail("{s}: section '{s}' is not compressed as its header says", .{ o.path, name });
                    continue;
                };
                c.input_of[i] = @intCast(c.sections.items.len);
                try c.sections.append(arena, .{ .kind = kind, .name = o.path, .bytes = bytes });
            }
            for (c.input_of, 0..) |n, i| {
                if (n == no_input) continue;
                const s = &c.sections.items[n];
                c.list.targets.clearRetainingCapacity();
                var relocs: std.ArrayList(Elf.InputReloc) = .empty;
                if (s.kind == .eh_frame) try c.ehFrame(@intCast(i), s, &relocs) else try c.debugRelocs(@intCast(i), s, &relocs);
                s.targets = try arena.dupe(SymbolKey, c.list.targets.keys());
                s.relocs = relocs.items;
            }
        }

        const InputTarget = union(enum) {
            atom: Target,
            /// An input section of `sections`, and the offset in it.
            section: struct { index: u32, offset: u64 },
            constant: u64,
            /// Dropped by the link, or undefined.
            none,
        };

        /// Where a relocation of an unwind or debug section against
        /// symbol `s` points, `addend` bytes on. Unwind sections, `unwind`,
        /// reach a shared library's personality function, which non-PIC
        /// code names without the GOT, through a stub.
        fn inputTarget(c: *Self, s: u32, addend: i64, unwind: bool) !InputTarget {
            const o = c.o;
            if (s >= o.syms.len) {
                try c.fail("{s}: relocation against symbol {d}, which does not exist", .{ o.path, s });
                return .none;
            }
            const sym = o.syms[s];
            const bind = sym.st_bind();
            const plus: u64 = @bitCast(addend);
            if (s >= o.first_global and isGlobal(sym)) {
                if (try c.global(o.symName(sym), bind == elf.STB_WEAK)) |t| {
                    if (!t.import) return .{ .atom = t };
                    if (!unwind) return .none;
                    return .{ .atom = .{ .key = if (c.in.arch == .aarch64) try c.stubA64(t, .aarch64_abs64) else try c.stub(t, .x86_64_abs64, o.symName(sym)), .offset = 0 } };
                }
                if (sym.st_shndx == elf.SHN_ABS) return .{ .constant = sym.st_value +% plus };
                if (unwind and bind != elf.STB_WEAK) try c.undefinedSymbol(o.symName(sym));
                return .none;
            }
            const shndx = o.symSection(s);
            if (shndx == abs_section) return .{ .constant = sym.st_value +% plus };
            if (shndx == elf.SHN_UNDEF or shndx >= first_reserved) return .none;
            if (c.input_of[shndx] != no_input) return .{ .section = .{ .index = c.input_of[shndx], .offset = sym.st_value } };
            if (o.discarded[shndx]) return .none;
            return if (try c.in.symTarget(o, s, addend)) |t| .{ .atom = t } else .none;
        }

        /// Converts relocation `r` of an unwind or debug section. A
        /// reference to what the link dropped becomes `tombstone`, as
        /// lld's.
        fn inputReloc(c: *Self, index: u32, relocs: *std.ArrayList(Elf.InputReloc), r: elf.Elf64_Rela, new_offset: u64, tombstone: u64, unwind: bool) !void {
            const R = elf.R_X86_64;
            // aarch64's data relocations, as x86_64's of the same width.
            const ty: R = if (c.in.arch == .aarch64) switch (std.enums.fromInt(elf.R_AARCH64, r.r_type()) orelse return c.unsupported(index, r.r_type())) {
                .ABS32 => .@"32",
                .ABS64 => .@"64",
                .PREL32 => .PC32,
                .PREL64 => .PC64,
                else => return c.unsupported(index, r.r_type()),
            } else std.enums.fromInt(R, r.r_type()) orelse return c.unsupported(index, r.r_type());
            const wide = switch (ty) {
                .@"32", .PC32, .DTPOFF32 => false,
                .@"64", .PC64, .DTPOFF64 => true,
                else => return c.unsupported(index, r.r_type()),
            };
            var rel: Elf.InputReloc = .{ .offset = @intCast(new_offset), .target = 0, .addend = r.r_addend, .kind = undefined };
            switch (try c.inputTarget(r.r_sym(), r.r_addend, unwind)) {
                .atom => |t| {
                    rel.kind = switch (ty) {
                        .@"32" => .abs32,
                        .@"64" => .abs64,
                        .PC32 => .pc32,
                        .PC64 => .pc64,
                        .DTPOFF32 => .dtpoff32,
                        .DTPOFF64 => .dtpoff64,
                        else => unreachable,
                    };
                    const gop = try c.list.targets.getOrPut(c.in.arena, t.key);
                    rel.target = @intCast(gop.index);
                    rel.addend = @as(i64, @bitCast(t.offset)) +% r.r_addend;
                },
                .section => |t| {
                    if (ty != .@"32" and ty != .@"64") return c.unsupported(index, r.r_type());
                    rel.kind = if (wide) .offset64 else .offset32;
                    rel.target = t.index;
                    rel.addend = @as(i64, @bitCast(t.offset)) +% r.r_addend;
                },
                .constant => |v| {
                    rel.kind = if (wide) .const64 else .const32;
                    rel.addend = @bitCast(v);
                },
                .none => {
                    rel.kind = if (wide) .const64 else .const32;
                    rel.addend = @bitCast(tombstone);
                },
            }
            try relocs.append(c.in.arena, rel);
        }

        fn debugRelocs(c: *Self, index: u32, s: *Elf.InputSection, relocs: *std.ArrayList(Elf.InputReloc)) !void {
            // A dropped function's range would end a DWARF 4 range or
            // location list as (0, 0); lld writes 1 there.
            const tombstone: u64 = @intFromBool(s.kind == .debug_ranges or s.kind == .debug_loc);
            for (try c.o.sortedRelas(c.in.arena, index)) |r| {
                if (r.r_offset >= s.bytes.len) return c.fail("{s}: relocation at offset {d} past the end of section '{s}'", .{ c.o.path, r.r_offset, c.o.sectionName(index) });
                try c.inputReloc(index, relocs, r, r.r_offset, tombstone, false);
            }
        }

        /// Converts .eh_frame section `index`: its CIEs, and the FDEs of
        /// the sections the link keeps, each FDE's initial location a
        /// PC-relative relocation, as the unwinder's binary search table
        /// needs. The records stop at a terminator, if any.
        fn ehFrame(c: *Self, index: u32, s: *Elf.InputSection, relocs: *std.ArrayList(Elf.InputReloc)) !void {
            const o = c.o;
            const bytes = s.bytes;
            const arena = c.in.arena;
            const relas = try o.sortedRelas(arena, index);
            // Each record's start and length, whether it is dropped, and
            // how many bytes before it are.
            const Rec = struct { off: usize, len: usize, drop: bool, removed: usize };
            var recs: std.ArrayList(Rec) = .empty;
            var removed: usize = 0;
            var off: usize = 0;
            var ri: usize = 0;
            while (bytes.len - off >= 4) {
                const len = std.mem.readInt(u32, bytes[off..][0..4], .little);
                if (len == 0) break;
                if (len == 0xffffffff or len < 4 or len > bytes.len - off - 4) return c.fail("{s}: malformed or 64-bit record at offset {d} of .eh_frame", .{ o.path, off });
                var drop = false;
                if (std.mem.readInt(u32, bytes[off + 4 ..][0..4], .little) != 0) {
                    while (ri < relas.len and relas[ri].r_offset < off + 8) ri += 1;
                    const pc32: u32 = if (c.in.arch == .aarch64) @backingInt(elf.R_AARCH64.PREL32) else @backingInt(elf.R_X86_64.PC32);
                    if (ri == relas.len or relas[ri].r_offset != off + 8 or relas[ri].r_type() != pc32)
                        return c.fail("{s}: the FDE at offset {d} of .eh_frame is not PC-relative, which bs does not link yet", .{ o.path, off });
                    drop = switch (try c.inputTarget(relas[ri].r_sym(), relas[ri].r_addend, false)) {
                        .atom => false,
                        else => true,
                    };
                }
                try recs.append(arena, .{ .off = off, .len = 4 + len, .drop = drop, .removed = removed });
                off += 4 + len;
                if (drop) removed += 4 + len;
            }
            // Without dropped records, the section is copied as it is.
            const kept: ?[]u8 = if (removed != 0) try arena.alloc(u8, off - removed) else null;
            ri = 0;
            for (recs.items) |rec| {
                while (ri < relas.len and relas[ri].r_offset < rec.off) ri += 1;
                if (rec.drop) continue;
                if (kept) |k| @memcpy(k[rec.off - rec.removed ..][0..rec.len], bytes[rec.off..][0..rec.len]);
                const id = std.mem.readInt(u32, bytes[rec.off + 4 ..][0..4], .little);
                if (id != 0) {
                    const cie = std.sort.binarySearch(Rec, recs.items, @as(usize, rec.off + 4) -% id, struct {
                        fn order(at: usize, r: Rec) std.math.Order {
                            return std.math.order(at, r.off);
                        }
                    }.order) orelse return c.fail("{s}: the FDE at offset {d} of .eh_frame points at no record", .{ o.path, rec.off });
                    // The pointer spans the records dropped between them.
                    if (kept) |k| std.mem.writeInt(u32, k[rec.off - rec.removed + 4 ..][0..4], @intCast(id - (rec.removed - recs.items[cie].removed)), .little);
                }
                while (ri < relas.len and relas[ri].r_offset < rec.off + rec.len) : (ri += 1) {
                    try c.inputReloc(index, relocs, relas[ri], relas[ri].r_offset - rec.removed, 0, true);
                }
            }
            s.bytes = kept orelse bytes[0..off];
            for (relocs.items) |r| switch (r.kind) {
                .pc32, .pc64, .abs64, .abs32 => {},
                else => if (r.addend != 0 or (r.kind != .const32 and r.kind != .const64))
                    return c.fail("{s}: .eh_frame references a dropped section or a shared library's symbol, which bs does not link yet", .{o.path}),
            };
        }

        /// The section's first global symbol at its start, else its name.
        fn atomName(c: *Self, index: u32) []const u8 {
            const s = c.names[index];
            return if (s != 0) c.o.symName(c.o.syms[s]) else c.o.sectionName(index);
        }

        /// Where symbol `s` resolves, `addend` bytes on, or null after
        /// reporting it undefined.
        fn target(c: *Self, s: u32, addend: i64) !?Target {
            const o = c.o;
            if (s >= o.syms.len) {
                try c.fail("{s}: relocation against symbol {d}, which does not exist", .{ o.path, s });
                return null;
            }
            const sym = o.syms[s];
            const bind = sym.st_bind();
            if (s >= o.first_global and isGlobal(sym)) {
                const name = o.symName(sym);
                if (try c.global(name, bind == elf.STB_WEAK)) |t| return t;
                if (sym.st_shndx == elf.SHN_ABS) return try c.absolute(sym.st_value);
                if (bind == elf.STB_WEAK) {
                    c.weak_used.* = true;
                    return .{ .key = undefined_weak_key, .offset = 0 };
                }
                try c.undefinedSymbol(name);
                return null;
            }
            if (sym.st_shndx == elf.SHN_ABS) return try c.absolute(sym.st_value);
            const shndx = o.symSection(s);
            if (shndx == elf.SHN_UNDEF or shndx >= first_reserved) {
                try c.fail("{s}: relocation against local symbol {d} with section index {d}", .{ o.path, s, sym.st_shndx });
                return null;
            }
            if (o.discarded[shndx] or o.kinds[shndx] == null) {
                try c.fail("{s}: relocation against discarded or unallocated section '{s}'", .{ o.path, o.sectionName(shndx) });
                return null;
            }
            return try c.in.symTarget(o, s, addend) orelse {
                try c.fail("{s}: relocation into the middle of nothing in merged section '{s}'", .{ o.path, o.sectionName(shndx) });
                return null;
            };
        }

        const Resolved = struct { target: ?Target, weak: bool };

        /// `resolve`, once per name, and again for the first strong
        /// reference after weak ones: it makes the import strong,
        /// which keeps its library needed.
        fn global(c: *Self, name: []const u8, weak: bool) !?Target {
            const gop = try c.resolved.getOrPut(c.in.arena, name);
            const r = gop.value_ptr;
            if (!gop.found_existing or (r.weak and !weak and r.target != null and r.target.?.import))
                r.* = .{ .target = try c.resolve(name, weak), .weak = weak };
            return r.target;
        }

        /// The compilation's exports come first, then the objects', then
        /// compiler_rt, as upstream links them.
        fn resolve(c: *Self, name: []const u8, weak: bool) !?Target {
            if (try c.ctx.zigExport(name)) |key| return .{ .key = key, .offset = 0 };
            if (try c.in.lookup(name)) |t| return t;
            if (try c.ctx.sectionBound(name)) |key| return .{ .key = key, .offset = 0 };
            if (try c.ctx.rtExport(name)) |key| return .{ .key = key, .offset = 0 };
            // The image's own handle, which C++ code passes to
            // `__cxa_atexit` and `__cxa_thread_atexit`: crtbegin.o defines
            // it, which bs does not link, so the linker does, as lld.
            // Only its address matters, which must be in the image.
            if (std.mem.eql(u8, name, "__dso_handle")) {
                const key: SymbolKey = .fromName("obj:__dso_handle");
                try c.atoms.append(c.in.arena, .{ .key = key, .name = name, .section = .rodata, .alignment = .@"8", .bytes = &@as([8]u8, @splat(0)), .zero_fill = 0, .targets = &.{}, .relocs = &.{}, .unwind = .none });
                return .{ .key = key, .offset = 0 };
            }
            if (try c.ctx.importSym(name, weak)) |key| return .{ .key = key, .offset = 0, .import = true };
            return null;
        }

        fn absolute(c: *Self, value: u64) Allocator.Error!Target {
            const key = absKey(value);
            for (c.abs_values.items) |v| if (v.key == key) return .{ .key = key, .offset = 0 };
            try c.abs_values.append(c.in.arena, .{ .key = key, .value = value });
            return .{ .key = key, .offset = 0 };
        }

        fn add(c: *Self, offset: u64, kind: Atom.Reloc.Kind, t: Target, addend: i64) Allocator.Error!void {
            const a = @as(i64, @bitCast(t.offset)) +% addend;
            const a32 = std.math.cast(i32, a) orelse return c.fail("{s}: relocation addend {d} out of range", .{ c.o.path, a });
            try c.list.append(c.in.arena, @intCast(offset), kind, t.key, a32);
        }

        /// Converts relocation `k` of section `index`, rewriting the code
        /// in `copy` (a copy of `bytes` made on the first rewrite) when it
        /// relaxes an instruction sequence. Returns how many relocations
        /// after `k` the rewrite consumed.
        fn reloc(c: *Self, index: u32, relas: []align(1) const elf.Elf64_Rela, k: usize, bytes: []const u8, copy: *?[]u8) !usize {
            if (c.in.arch == .aarch64) {
                try c.relocA64(index, relas[k], bytes, copy);
                return 0;
            }
            const o = c.o;
            const r = relas[k];
            const off = r.r_offset;
            const ty = r.r_type();
            const R = elf.R_X86_64;
            if (off >= bytes.len) {
                try c.fail("{s}: relocation at offset {d} past the end of section '{s}'", .{ o.path, off, o.sectionName(index) });
                return 0;
            }
            // TLS descriptors (-mtls-dialect=gnu2, GCC's default in some
            // distributions): `lea rax, [rip + x@tlsdesc]; call [rax]`
            // leaves x's offset from the thread pointer in rax. An
            // executable's own thread-locals are in its static block, so
            // the lea becomes `mov rax, x@tpoff` (local-exec), a shared
            // library's `mov rax, [rip + slot]` (initial-exec, `slot`),
            // and the call a 2-byte nop, as ld relaxes them.
            // `_TLS_MODULE_BASE_`, the local-dynamic form's base, becomes
            // 0: its DTPOFF32 offsets become TPOFF32 ones, as after a
            // relaxed TLSLD.
            //
            // In a shared object the lea addresses the variable's descriptor
            // (`tlsPair`), which the loader completes, and the call stays.
            if (c.in.shared) switch (@as(R, @fromBackingInt(@intCast(ty)))) {
                .TLSDESC_CALL => return 0,
                .GOTPC32_TLSDESC => {
                    if (c.isTlsModuleBase(r.r_sym())) {
                        try c.fail("{s}: bs does not link _TLS_MODULE_BASE_ into shared objects yet; recompile with -mtls-dialect=gnu", .{o.path});
                        return 0;
                    }
                    const t = try c.target(r.r_sym(), 0) orelse return 0;
                    if (try c.sharedTlsImport(r, t)) return 0;
                    try c.add(off, .x86_64_pc32, .{ .key = try c.tlsPair(t, .x86_64_tlsdesc, try c.preemptible(r.r_sym())), .offset = 0 }, r.r_addend);
                    return 0;
                },
                // Initial-exec code reads the variable's offset from the
                // thread pointer, which the loader writes.
                .GOTTPOFF => {
                    const t = try c.target(r.r_sym(), 0) orelse return 0;
                    if (try c.sharedTlsImport(r, t)) return 0;
                    const kind: Atom.Reloc.Kind = if (try c.preemptible(r.r_sym())) .x86_64_tpoff64_sym else .x86_64_tpoff64;
                    try c.add(off, .x86_64_pc32, .{ .key = try c.slot(t, kind), .offset = 0 }, r.r_addend);
                    return 0;
                },
                .TPOFF32, .@"32", .@"32S" => {
                    try c.fail("{s}: relocation R_X86_64_{s} in section '{s}' cannot be used in a shared object; recompile with -fPIC", .{
                        o.path, @tagName(@as(R, @fromBackingInt(@intCast(ty)))), o.sectionName(index),
                    });
                    return 0;
                },
                else => {},
            };
            if (ty == @backingInt(R.TLSDESC_CALL)) {
                if (off + 2 > bytes.len or !std.mem.eql(u8, bytes[@intCast(off)..][0..2], &.{ 0xff, 0x10 })) {
                    try c.unsupported(index, ty);
                    return 0;
                }
                (try c.writable(bytes, copy))[@intCast(off)..][0..2].* = .{ 0x66, 0x90 };
                return 0;
            }
            if (ty == @backingInt(R.GOTPC32_TLSDESC)) {
                // lea r64, [rip + disp32], with r64 rax in practice.
                const rex = if (off >= 3) bytes[@intCast(off - 3)] else 0;
                const modrm = if (off >= 3) bytes[@intCast(off - 1)] else 0;
                if ((rex != 0x48 and rex != 0x4c) or bytes[@intCast(off - 2)] != 0x8d or modrm & 0xc7 != 0x05) {
                    try c.unsupported(index, ty);
                    return 0;
                }
                const b = try c.writable(bytes, copy);
                if (c.isTlsModuleBase(r.r_sym())) {
                    b[@intCast(off - 3)..][0..7].* = .{ if (rex == 0x4c) 0x49 else 0x48, 0xc7, 0xc0 | (modrm >> 3 & 7), 0, 0, 0, 0 };
                    return 0;
                }
                const t = try c.target(r.r_sym(), 0) orelse return 0;
                if (t.import) {
                    b[@intCast(off - 2)] = 0x8b; // lea -> mov
                    try c.add(off, .x86_64_pc32, .{ .key = try c.slot(t, .x86_64_tpoff64), .offset = 0 }, r.r_addend);
                    return 0;
                }
                b[@intCast(off - 3)..][0..3].* = .{ if (rex == 0x4c) 0x49 else 0x48, 0xc7, 0xc0 | (modrm >> 3 & 7) };
                try c.add(off, .x86_64_tpoff32, t, 0);
                return 0;
            }
            const t = try c.target(r.r_sym(), r.r_addend) orelse return 0;
            if (t.import) switch (@as(R, @fromBackingInt(@intCast(ty)))) {
                .TLSGD, .TLSLD, .DTPOFF32 => if (try c.sharedTlsImport(r, t)) return 0,
                else => {},
            };
            if (t.import) return c.importReloc(index, relas, k, bytes, copy);
            // A weak name nothing defines: a C-only executable that the
            // loader relocates imports it for its GOT loads and calls, as
            // lld does, so that a library loaded at run time (LD_PRELOAD)
            // may define it; its other references stay 0.
            if (t.key == undefined_weak_key and c.in.dynamic and !c.in.shared) switch (@as(R, @fromBackingInt(@intCast(ty)))) {
                .PLT32, .GOTPCREL, .GOTPCRELX, .REX_GOTPCRELX => |rt| if (try c.ctx.weakImport(c.o.symName(c.o.syms[r.r_sym()]))) |key| {
                    const imp: Target = .{ .key = key, .offset = 0, .import = true };
                    const via = if (rt == .PLT32) try c.stub(imp, .x86_64_abs64, c.o.symName(c.o.syms[r.r_sym()])) else try c.slot(imp, .x86_64_abs64);
                    try c.add(off, .x86_64_pc32, .{ .key = via, .offset = 0 }, r.r_addend);
                    return 0;
                },
                else => {},
            };
            // A shared object reaches its exports with default visibility
            // through the loader, so that a definition in the executable
            // or an earlier library preempts them, as upstream's: -fPIC
            // code addresses them through the GOT and calls them through
            // the PLT for that. Others bind here.
            if (c.in.shared) switch (@as(R, @fromBackingInt(@intCast(ty)))) {
                .@"64", .PLT32, .GOTPCREL, .GOTPCRELX, .REX_GOTPCRELX => if (try c.preemptible(r.r_sym())) {
                    try c.preemptReloc(index, r, t, bytes, copy);
                    return 0;
                },
                else => {},
            };
            switch (@as(R, @fromBackingInt(@intCast(ty)))) {
                .@"64" => try c.add(off, .x86_64_abs64, t, r.r_addend),
                .PC32, .PLT32 => try c.add(off, .x86_64_pc32, t, r.r_addend),
                .@"32" => try c.add(off, .x86_64_abs32, t, r.r_addend),
                .@"32S" => try c.add(off, .x86_64_abs32s, t, r.r_addend),
                .GOTPCREL, .GOTPCRELX, .REX_GOTPCRELX => {
                    // Every target is the image's own: relax as ld does
                    // where the instruction allows, else go through a slot.
                    if (ty != @backingInt(R.GOTPCREL) and off >= 2) {
                        const op = bytes[@intCast(off - 2)];
                        const modrm = bytes[@intCast(off - 1)];
                        if (op == 0x8b) {
                            (try c.writable(bytes, copy))[@intCast(off - 2)] = 0x8d; // mov -> lea
                            try c.add(off, .x86_64_pc32, t, r.r_addend);
                            return 0;
                        }
                        if (op == 0xff and modrm == 0x15) {
                            const b = try c.writable(bytes, copy);
                            b[@intCast(off - 2)..][0..2].* = .{ 0x67, 0xe8 }; // addr32 call
                            try c.add(off, .x86_64_pc32, t, r.r_addend);
                            return 0;
                        }
                        if (op == 0xff and modrm == 0x25 and off + 4 <= bytes.len) {
                            const b = try c.writable(bytes, copy);
                            b[@intCast(off - 2)] = 0xe9; // jmp rel32; nop
                            @memmove(b[@intCast(off - 1)..][0..4], bytes[@intCast(off)..][0..4]);
                            b[@intCast(off + 3)] = 0x90;
                            try c.add(off - 1, .x86_64_pc32, t, r.r_addend);
                            return 0;
                        }
                    }
                    try c.add(off, .x86_64_pc32, .{ .key = try c.slot(t, .x86_64_abs64), .offset = 0 }, r.r_addend);
                },
                // Every thread-local of an executable is its own: the
                // dynamic models relax to local exec, as ld relaxes them.
                .TPOFF32 => try c.add(off, .x86_64_tpoff32, t, r.r_addend),
                .GOTTPOFF => {
                    if (off < 3) {
                        try c.unsupported(index, ty);
                        return 0;
                    }
                    const rex = bytes[@intCast(off - 3)];
                    const op = bytes[@intCast(off - 2)];
                    const reg = bytes[@intCast(off - 1)] >> 3 & 7;
                    if ((rex != 0x48 and rex != 0x4c) or (op != 0x8b and op != 0x03)) {
                        try c.unsupported(index, ty);
                        return 0;
                    }
                    const b = try c.writable(bytes, copy);
                    b[@intCast(off - 3)..][0..3].* = .{ if (rex == 0x4c) 0x49 else 0x48, if (op == 0x8b) 0xc7 else 0x81, 0xc0 | reg };
                    try c.add(off, .x86_64_tpoff32, t, 0);
                },
                .TLSGD => {
                    // In a shared object the module's own thread-local:
                    // rdi points at a (module, offset) pair the loader
                    // completes (`tlsPair`), and the call stays.
                    if (c.in.shared) {
                        try c.add(off, .x86_64_pc32, .{ .key = try c.tlsPair(t, .x86_64_dtpmod64, try c.preemptible(r.r_sym())), .offset = 0 }, r.r_addend);
                        return 0;
                    }
                    if (!c.isTlsGd(relas, k, bytes)) {
                        try c.unsupported(index, ty);
                        return 0;
                    }
                    const b = try c.writable(bytes, copy);
                    // mov rax, fs:0; lea rax, [rax + x@tpoff]
                    b[@intCast(off - 4)..][0..16].* = .{ 0x64, 0x48, 0x8b, 0x04, 0x25, 0, 0, 0, 0, 0x48, 0x8d, 0x80, 0, 0, 0, 0 };
                    try c.add(off + 8, .x86_64_tpoff32, t, 0);
                    return 1;
                },
                .TLSLD => {
                    // In a shared object, the module's pair (`ElfDynamic`),
                    // whatever thread-local of it names the module.
                    if (c.in.shared) {
                        try c.add(off, .x86_64_tlsld, .{ .key = t.key, .offset = 0 }, r.r_addend);
                        return 0;
                    }
                    // lea rdi, [rip + x@tlsld]; call __tls_get_addr
                    const end = c.tlsGetAddrCall(relas, k, bytes, off + 4) orelse 0;
                    if (end == 0 or off < 3 or !std.mem.eql(u8, bytes[@intCast(off - 3)..][0..3], &.{ 0x48, 0x8d, 0x3d })) {
                        try c.unsupported(index, ty);
                        return 0;
                    }
                    const b = try c.writable(bytes, copy);
                    // mov rax, fs:0, after 3 or 4 data16
                    @memset(b[@intCast(off - 3)..@intCast(end - 9)], 0x66);
                    b[@intCast(end - 9)..][0..9].* = .{ 0x64, 0x48, 0x8b, 0x04, 0x25, 0, 0, 0, 0 };
                    return 1;
                },
                // With rax the thread pointer after the relaxed TLSLD; in a
                // shared object, the module's block.
                .DTPOFF32 => try c.add(off, if (c.in.shared) .x86_64_dtpoff32 else .x86_64_tpoff32, t, r.r_addend),
                else => try c.unsupported(index, ty),
            }
            return 0;
        }

        /// A relocation to a shared library's symbol: an absolute address
        /// stays one, which the loader writes; a call goes through a stub
        /// that jumps through the symbol's slot; GOT-relative code uses
        /// the slot. Data the code reaches PC-relative or by a 32-bit
        /// address (GCC's -fPIE and non-PIC code) is copied into the
        /// executable (`ctx.copySym`), and every reference then uses the
        /// copy. A thread-local is reached initial-exec, through a slot
        /// the loader writes its offset from the thread pointer into
        /// (`slot`): ld's relaxations of general-dynamic to
        /// initial-exec. Returns how many relocations after `k` the
        /// rewrite consumed, as `reloc`.
        fn importReloc(c: *Self, index: u32, relas: []align(1) const elf.Elf64_Rela, k: usize, bytes: []const u8, copy: *?[]u8) !usize {
            const r = relas[k];
            const o = c.o;
            const off = r.r_offset;
            const sym = o.syms[r.r_sym()];
            const t: Target = .{ .key = (try c.target(r.r_sym(), r.r_addend)).?.key, .offset = 0 };
            const R = elf.R_X86_64;
            const ty: R = @fromBackingInt(@intCast(r.r_type()));
            switch (ty) {
                // Code (movabs) is not the loader's to write.
                .@"64" => try c.add(off, .x86_64_abs64, if (o.shdrs[index].sh_flags & elf.SHF_EXECINSTR == 0) t else .{ .key = try c.copied(index, sym, t, .x86_64_abs64_sym) orelse return 0, .offset = 0 }, r.r_addend),
                .GOTPCREL, .GOTPCRELX, .REX_GOTPCRELX => try c.add(off, .x86_64_pc32, .{ .key = try c.slot(t, .x86_64_abs64), .offset = 0 }, r.r_addend),
                .PLT32, .PC32 => {
                    const op = if (off >= 1) bytes[@intCast(off - 1)] else 0;
                    if (ty == .PLT32 or op == 0xe8 or op == 0xe9) {
                        try c.add(off, .x86_64_pc32, .{ .key = try c.stub(t, .x86_64_abs64, c.o.symName(c.o.syms[r.r_sym()])), .offset = 0 }, r.r_addend);
                        return 0;
                    }
                    try c.add(off, .x86_64_pc32, .{ .key = try c.copied(index, sym, t, .x86_64_abs64_sym) orelse return 0, .offset = 0 }, r.r_addend);
                },
                .@"32", .@"32S" => try c.add(off, if (ty == .@"32") .x86_64_abs32 else .x86_64_abs32s, .{ .key = try c.copied(index, sym, t, .x86_64_abs64_sym) orelse return 0, .offset = 0 }, r.r_addend),
                // mov or add reg, [rip + x@gottpoff]: the slot is the GOT
                // entry, as is.
                .GOTTPOFF => try c.add(off, .x86_64_pc32, .{ .key = try c.slot(t, .x86_64_tpoff64), .offset = 0 }, r.r_addend),
                .TLSGD => {
                    if (!c.isTlsGd(relas, k, bytes)) {
                        try c.unsupported(index, @backingInt(ty));
                        return 0;
                    }
                    const b = try c.writable(bytes, copy);
                    // mov rax, fs:0; add rax, [rip + x@gottpoff]
                    b[@intCast(off - 4)..][0..16].* = .{ 0x64, 0x48, 0x8b, 0x04, 0x25, 0, 0, 0, 0, 0x48, 0x03, 0x05, 0, 0, 0, 0 };
                    try c.add(off + 8, .x86_64_pc32, .{ .key = try c.slot(t, .x86_64_tpoff64), .offset = 0 }, -4);
                    return 1;
                },
                else => try c.fail("{s}: bs does not link relocation R_X86_64_{s} against {s}, which a shared library defines, yet", .{ o.path, @tagName(ty), o.symName(sym) }),
            }
            return 0;
        }

        /// The executable's copy of the data object `t`, which `sym` names,
        /// or its stub for the function, whose slot's relocation is of
        /// `kind`: an atom with the import's own key, so that every
        /// reference uses it. Null after reporting that a shared object has
        /// neither.
        fn copied(c: *Self, index: u32, sym: elf.Elf64_Sym, t: Target, kind: Atom.Reloc.Kind) !?SymbolKey {
            const o = c.o;
            const name = o.symName(sym);
            const size = try c.ctx.copySym(name) orelse {
                try c.fail("{s}: section '{s}' takes the address of {s}, which another module defines, without the GOT (non-PIC code does); compile it with -fPIC", .{ o.path, o.sectionName(index), name });
                return null;
            };
            if (size == 0) {
                _ = if (kind == .x86_64_abs64_sym) try c.stub(t, kind, name) else try c.stubA64(t, kind);
                c.atoms.items[c.atoms.items.len - 1].key = t.key;
            }
            return t.key;
        }

        /// A stub that jumps through `t`'s slot (`jmp [rip + slot]`, the
        /// slot's relocation of `kind`), content-addressed, so all calls
        /// to one target share it.
        fn stub(c: *Self, t: Target, kind: Atom.Reloc.Kind, name: []const u8) Allocator.Error!SymbolKey {
            const arena = c.in.arena;
            const targets = try arena.dupe(SymbolKey, &.{try c.slot(t, kind)});
            const relocs = try arena.dupe(Atom.Reloc, &.{.init(2, .x86_64_pc32, 0, -4)});
            const code: []const u8 = &.{ 0xff, 0x25, 0, 0, 0, 0 };
            const key: SymbolKey = .fromContents(.text, .@"8", code, targets, relocs);
            try c.atoms.append(arena, .{ .key = key, .name = try arena.print("{s}@plt", .{name}), .section = .text, .alignment = .@"8", .bytes = code, .targets = targets, .relocs = relocs, .zero_fill = 0, .unwind = .none });
            return key;
        }

        /// Whether `s` is `_TLS_MODULE_BASE_`, which the linker defines.
        fn isTlsModuleBase(c: *Self, s: u32) bool {
            return s < c.o.syms.len and std.mem.eql(u8, c.o.symName(c.o.syms[s]), "_TLS_MODULE_BASE_");
        }

        /// Whether thread-local `t`, which relocation `r` names, is another
        /// module's in a shared object, which bs does not link yet, after
        /// reporting it.
        fn sharedTlsImport(c: *Self, r: elf.Elf64_Rela, t: Target) !bool {
            if (!c.in.shared or !t.import) return false;
            try c.fail("{s}: bs does not import thread-local {s} into shared objects yet", .{ c.o.path, c.o.symName(c.o.syms[r.r_sym()]) });
            return true;
        }

        /// Whether symbol `s`, which the shared object defines, is one it
        /// exports with default visibility (`ElfInput.dynamicExports`),
        /// which an executable may preempt. Indirect functions and the Zig
        /// code's exports bind locally.
        fn preemptible(c: *Self, s: u32) !bool {
            const sym = c.o.syms[s];
            if (s < c.o.first_global or sym.st_bind() == elf.STB_LOCAL) return false;
            const name = c.o.symName(sym);
            if (try c.ctx.zigExport(name) != null) return false;
            if (c.in.visibility.contains(name)) return false;
            const d = c.in.defs.get(name) orelse return c.in.commons.contains(name);
            return c.in.objects.items[d.object].syms[d.sym].st_type() != elf.STT_GNU_IFUNC;
        }

        /// Converts relocation `r` against `t`, an export another module
        /// may preempt (`preemptible`): an address in data is the
        /// loader's, against the export, with the relocation's addend in
        /// the field; a GOT load reads a slot the loader fills; a call
        /// jumps through such a slot.
        fn preemptReloc(c: *Self, index: u32, r: elf.Elf64_Rela, t: Target, bytes: []const u8, copy: *?[]u8) !void {
            const off = r.r_offset;
            switch (@as(elf.R_X86_64, @fromBackingInt(@intCast(r.r_type())))) {
                .@"64" => {
                    if (off + 8 > bytes.len) return c.unsupported(index, r.r_type());
                    std.mem.writeInt(i64, (try c.writable(bytes, copy))[@intCast(off)..][0..8], r.r_addend, .little);
                    try c.add(off, .x86_64_abs64_sym, t, 0);
                },
                .PLT32 => try c.add(off, .x86_64_pc32, .{ .key = try c.stub(t, .x86_64_abs64_sym, c.o.symName(c.o.syms[r.r_sym()])), .offset = 0 }, r.r_addend),
                else => try c.add(off, .x86_64_pc32, .{ .key = try c.slot(t, .x86_64_abs64_sym), .offset = 0 }, r.r_addend),
            }
        }

        /// A shared object's 16-byte pair for its thread-local `t`, which
        /// the loader completes: with `.x86_64_dtpmod64`, the (module,
        /// offset) pair `__tls_get_addr` takes; with `.x86_64_tlsdesc` or
        /// `.aarch64_tlsdesc`, its TLS descriptor. Relative to the symbol if `preempt`, so
        /// that an executable's definition wins as upstream's; else the
        /// module's own, whose offset in its block is known.
        /// Content-addressed, so references to one variable share it.
        fn tlsPair(c: *Self, t: Target, kind: Atom.Reloc.Kind, preempt: bool) Allocator.Error!SymbolKey {
            const arena = c.in.arena;
            const targets = try arena.dupe(SymbolKey, &.{t.key});
            const off = std.math.cast(i32, t.offset) orelse {
                try c.fail("{s}: thread-local offset out of range", .{c.o.path});
                return t.key;
            };
            const relocs = if (kind == .x86_64_tlsdesc)
                try arena.dupe(Atom.Reloc, &.{.init(0, if (preempt) .x86_64_tlsdesc_sym else .x86_64_tlsdesc, 0, off)})
            else if (kind == .aarch64_tlsdesc)
                try arena.dupe(Atom.Reloc, &.{.init(0, if (preempt) .aarch64_tlsdesc_sym else .aarch64_tlsdesc, 0, off)})
            else if (preempt)
                try arena.dupe(Atom.Reloc, &.{ .init(0, .x86_64_dtpmod64_sym, 0, off), .init(8, .x86_64_dtpoff64_sym, 0, off) })
            else
                try arena.dupe(Atom.Reloc, &.{ .init(0, .x86_64_dtpmod64, 0, 0), .init(8, .x86_64_dtpoff32, 0, off) });
            const zeros: []const u8 = &@as([16]u8, @splat(0));
            const key: SymbolKey = .fromContents(.data, .@"8", zeros, targets, relocs);
            try c.atoms.append(arena, .{ .key = key, .name = "", .section = .data, .alignment = .@"8", .bytes = zeros, .targets = targets, .relocs = relocs, .zero_fill = 0, .unwind = .none });
            return key;
        }

        /// Whether relocation `k` is in general-dynamic's 16 bytes:
        /// `data16 lea rdi, [rip + x@tlsgd]`, then the call, padded.
        fn isTlsGd(c: *Self, relas: []align(1) const elf.Elf64_Rela, k: usize, bytes: []const u8) bool {
            const off = relas[k].r_offset;
            if (off < 4 or off + 12 > bytes.len or !std.mem.eql(u8, bytes[@intCast(off - 4)..][0..4], &.{ 0x66, 0x48, 0x8d, 0x3d })) return false;
            const padding = std.mem.findNone(u8, bytes[@intCast(off + 4)..], &.{0x66}) orelse return false;
            if (bytes[@intCast(off + 4 + padding)] != 0x48) return false;
            return c.tlsGetAddrCall(relas, k, bytes, off + 5 + padding) == off + 12;
        }

        /// The end of the call of __tls_get_addr at offset `at`, which the
        /// relocation after `k` binds: `call rel32`, or `call [rip + slot]`
        /// (-fno-plt). Null when there is none.
        fn tlsGetAddrCall(c: *Self, relas: []align(1) const elf.Elf64_Rela, k: usize, bytes: []const u8, at: u64) ?u64 {
            if (k + 1 >= relas.len or at + 2 > bytes.len) return null;
            const n = relas[k + 1];
            const field = at + @as(u64, switch (@as(elf.R_X86_64, @fromBackingInt(@intCast(n.r_type())))) {
                .PLT32, .PC32 => if (bytes[@intCast(at)] == 0xe8) 1 else return null,
                .GOTPCREL, .GOTPCRELX, .REX_GOTPCRELX => if (std.mem.eql(u8, bytes[@intCast(at)..][0..2], &.{ 0xff, 0x15 })) 2 else return null,
                else => return null,
            });
            if (n.r_offset != field or field + 4 > bytes.len or n.r_sym() >= c.o.syms.len) return null;
            return if (std.mem.eql(u8, c.o.symName(c.o.syms[n.r_sym()]), "__tls_get_addr")) field + 4 else null;
        }

        fn unsupported(c: *Self, index: u32, ty: u32) Allocator.Error!void {
            const prefix, const name = switch (c.in.arch) {
                .x86_64 => .{ "R_X86_64_", std.enums.tagName(elf.R_X86_64, @fromBackingInt(ty)) },
                .aarch64 => .{ "R_AARCH64_", std.enums.tagName(elf.R_AARCH64, @fromBackingInt(ty)) },
            };
            try c.fail("{s}: bs does not link relocation {s}{s} ({d}) in section '{s}' yet", .{ c.o.path, prefix, name orelse "unknown", ty, c.o.sectionName(index) });
        }

        /// Converts aarch64 relocation `r` of section `index`. In an
        /// executable every target but imports is the image's own: GOT loads
        /// keep their kinds, which the linker relaxes to the target's
        /// address (`Elf.aarch64Reloc`), and thread-locals reached through
        /// TLS descriptors or the GOT (initial-exec) become local-exec,
        /// rewriting the code in `copy` as lld relaxes it: the
        /// descriptor's `adrp` and `ldr` become nops, its `add` and `blr`
        /// `movz x0, #tprel_g1, lsl #16; movk x0, #tprel_g0_nc`, and the
        /// initial-exec `adrp` and `ldr` the same pair into their own
        /// register.
        fn relocA64(c: *Self, index: u32, r: elf.Elf64_Rela, bytes: []const u8, copy: *?[]u8) !void {
            const o = c.o;
            if (r.r_offset +| 4 > bytes.len) return c.fail("{s}: relocation at offset {d} past the end of section '{s}'", .{ o.path, r.r_offset, o.sectionName(index) });
            const R = elf.R_AARCH64;
            const ty = std.enums.fromInt(R, r.r_type()) orelse return c.unsupported(index, r.r_type());
            const at: usize = @intCast(r.r_offset);
            const insn = std.mem.readInt(u32, bytes[at..][0..4], .little);
            // In a shared object, as x86_64's (`reloc`): a TLS descriptor
            // sequence addresses the variable's descriptor (`tlsPair`),
            // which the loader completes, and the call stays; initial-exec
            // code reads its offset from a slot; local-exec is refused.
            if (c.in.shared) switch (ty) {
                .TLSDESC_CALL => return,
                .TLSDESC_ADR_PAGE21, .TLSDESC_LD64_LO12, .TLSDESC_ADD_LO12 => {
                    const t = try c.target(r.r_sym(), r.r_addend) orelse return;
                    if (try c.sharedTlsImport(r, t)) return;
                    const desc: Target = .{ .key = try c.tlsPair(t, .aarch64_tlsdesc, try c.preemptible(r.r_sym())), .offset = 0 };
                    return c.add(r.r_offset, if (ty == .TLSDESC_ADR_PAGE21) .aarch64_page21 else .aarch64_pageoff12, desc, 0);
                },
                .TLSIE_ADR_GOTTPREL_PAGE21, .TLSIE_LD64_GOTTPREL_LO12_NC => {
                    const t = try c.target(r.r_sym(), r.r_addend) orelse return;
                    if (try c.sharedTlsImport(r, t)) return;
                    const ie = try c.slot(t, if (try c.preemptible(r.r_sym())) .aarch64_tprel64_sym else .aarch64_tprel64);
                    return c.add(r.r_offset, if (ty == .TLSIE_ADR_GOTTPREL_PAGE21) .aarch64_page21 else .aarch64_pageoff12, .{ .key = ie, .offset = 0 }, 0);
                },
                .TLSLE_ADD_TPREL_HI12, .TLSLE_ADD_TPREL_LO12, .TLSLE_ADD_TPREL_LO12_NC, .TLSLE_MOVW_TPREL_G1, .TLSLE_MOVW_TPREL_G0_NC => return c.fail("{s}: relocation R_AARCH64_{s} in section '{s}' cannot be used in a shared object; recompile with -fPIC", .{ o.path, @tagName(ty), o.sectionName(index) }),
                else => {},
            };
            switch (ty) {
                .TLSDESC_ADR_PAGE21, .TLSDESC_LD64_LO12, .TLSDESC_ADD_LO12, .TLSDESC_CALL, .TLSIE_ADR_GOTTPREL_PAGE21, .TLSIE_LD64_GOTTPREL_LO12_NC => {
                    const t = try c.target(r.r_sym(), r.r_addend) orelse return;
                    if (t.import) return c.tlsImportA64(index, r, ty, insn, bytes, copy, t);
                },
                else => {},
            }
            // The relaxed instruction, if this one changes.
            const relaxed: ?u32 = switch (ty) {
                .TLSDESC_ADR_PAGE21, .TLSDESC_LD64_LO12 => {
                    std.mem.writeInt(u32, (try c.writable(bytes, copy))[at..][0..4], 0xd503201f, .little); // nop
                    return;
                },
                .TLSDESC_ADD_LO12 => 0xd2a00000, // movz x0, #0, lsl #16
                .TLSDESC_CALL => 0xf2800000, // movk x0, #0
                .TLSIE_ADR_GOTTPREL_PAGE21 => if (insn & 0x9f000000 == 0x90000000) 0xd2a00000 | (insn & 0x1f) else return c.unsupported(index, r.r_type()),
                .TLSIE_LD64_GOTTPREL_LO12_NC => if (insn & 0xffc00000 == 0xf9400000) 0xf2800000 | (insn & 0x1f) else return c.unsupported(index, r.r_type()),
                else => null,
            };
            const kind: Atom.Reloc.Kind = switch (ty) {
                .TLSDESC_ADD_LO12, .TLSIE_ADR_GOTTPREL_PAGE21, .TLSLE_MOVW_TPREL_G1 => .aarch64_tprel_g1,
                .TLSDESC_CALL, .TLSIE_LD64_GOTTPREL_LO12_NC, .TLSLE_MOVW_TPREL_G0_NC => .aarch64_tprel_g0_nc,
                .ABS64 => .aarch64_abs64,
                .ABS32 => .aarch64_abs32,
                .PREL32 => .aarch64_prel32,
                .PREL64 => .aarch64_prel64,
                .CALL26, .JUMP26 => .aarch64_branch26,
                .CONDBR19 => .aarch64_condbr19,
                .TSTBR14 => .aarch64_tstbr14,
                .ADR_PREL_PG_HI21, .ADR_PREL_PG_HI21_NC => .aarch64_page21,
                .ADD_ABS_LO12_NC, .LDST8_ABS_LO12_NC, .LDST16_ABS_LO12_NC, .LDST32_ABS_LO12_NC, .LDST64_ABS_LO12_NC, .LDST128_ABS_LO12_NC => .aarch64_pageoff12,
                .ADR_GOT_PAGE => .aarch64_got_load_page21,
                .LD64_GOT_LO12_NC => .aarch64_got_load_pageoff12,
                .TLSLE_ADD_TPREL_HI12 => .aarch64_tprel_hi12,
                .TLSLE_ADD_TPREL_LO12, .TLSLE_ADD_TPREL_LO12_NC => .aarch64_tprel_lo12_nc,
                else => return c.unsupported(index, r.r_type()),
            };
            if ((kind == .aarch64_got_load_page21 or kind == .aarch64_got_load_pageoff12) and r.r_addend != 0)
                return c.fail("{s}: GOT relocation with addend {d} in section '{s}'", .{ o.path, r.r_addend, o.sectionName(index) });
            const t = try c.target(r.r_sym(), r.r_addend) orelse return;
            if (t.import) return c.importA64(index, r, kind, .{ .key = t.key, .offset = 0 });
            // A shared object's exports with default visibility, through
            // the loader, as x86_64's (`preemptReloc`).
            if (c.in.shared) switch (kind) {
                .aarch64_abs64, .aarch64_branch26, .aarch64_got_load_page21, .aarch64_got_load_pageoff12 => if (try c.preemptible(r.r_sym())) {
                    switch (kind) {
                        .aarch64_abs64 => {
                            if (r.r_offset + 8 > bytes.len) return c.unsupported(index, r.r_type());
                            std.mem.writeInt(i64, (try c.writable(bytes, copy))[at..][0..8], r.r_addend, .little);
                            try c.add(r.r_offset, .aarch64_abs64_sym, t, 0);
                        },
                        .aarch64_branch26 => try c.add(r.r_offset, .aarch64_branch26, .{ .key = try c.stubA64(t, .aarch64_abs64_sym), .offset = 0 }, r.r_addend),
                        .aarch64_got_load_page21 => try c.add(r.r_offset, .aarch64_page21, .{ .key = try c.slot(t, .aarch64_abs64_sym), .offset = 0 }, 0),
                        else => try c.add(r.r_offset, .aarch64_pageoff12, .{ .key = try c.slot(t, .aarch64_abs64_sym), .offset = 0 }, 0),
                    }
                    return;
                },
                else => {},
            };
            // A weak name nothing defines, as x86_64's (`reloc`): GOT loads
            // and calls of a C-only executable go through an import.
            if (t.key == undefined_weak_key and c.in.dynamic and !c.in.shared) switch (kind) {
                .aarch64_branch26, .aarch64_got_load_page21, .aarch64_got_load_pageoff12 => if (try c.ctx.weakImport(o.symName(o.syms[r.r_sym()]))) |key|
                    return c.importA64(index, r, kind, .{ .key = key, .offset = 0, .import = true }),
                else => {},
            };
            // Other branches to one go to the next instruction, as the ABI
            // says: address 0 may be out of a branch's range.
            if (t.key == undefined_weak_key and kind == .aarch64_branch26) {
                std.mem.writeInt(u32, (try c.writable(bytes, copy))[at..][0..4], insn & 0xfc000000 | 1, .little);
                return;
            }
            if (relaxed) |v| std.mem.writeInt(u32, (try c.writable(bytes, copy))[at..][0..4], v, .little);
            try c.add(r.r_offset, kind, t, r.r_addend);
        }

        /// aarch64 relocation `r` of `kind` to a shared library's
        /// symbol, as `importReloc`: an absolute address stays one, which
        /// the loader writes; a call or jump goes through a stub that
        /// branches through the symbol's slot; a GOT load reads the slot;
        /// and PC-relative data references use the executable's copy.
        fn importA64(c: *Self, index: u32, r: elf.Elf64_Rela, kind: Atom.Reloc.Kind, t: Target) !void {
            const o = c.o;
            const sym = o.syms[r.r_sym()];
            switch (kind) {
                .aarch64_abs64 => try c.add(r.r_offset, .aarch64_abs64, t, r.r_addend),
                .aarch64_branch26 => try c.add(r.r_offset, .aarch64_branch26, .{ .key = try c.stubA64(t, .aarch64_abs64), .offset = 0 }, r.r_addend),
                .aarch64_got_load_page21 => try c.add(r.r_offset, .aarch64_page21, .{ .key = try c.slot(t, .aarch64_abs64), .offset = 0 }, 0),
                .aarch64_got_load_pageoff12 => try c.add(r.r_offset, .aarch64_pageoff12, .{ .key = try c.slot(t, .aarch64_abs64), .offset = 0 }, 0),
                .aarch64_page21, .aarch64_pageoff12 => try c.add(r.r_offset, kind, .{ .key = try c.copied(index, sym, t, .aarch64_abs64_sym) orelse return, .offset = 0 }, r.r_addend),
                else => try c.fail("{s}: bs does not link relocation R_AARCH64_{s} against {s}, which a shared library defines, yet", .{ o.path, @tagName(@as(elf.R_AARCH64, @fromBackingInt(r.r_type()))), o.symName(sym) }),
            }
        }

        /// aarch64 TLS descriptor or initial-exec relocation `r` to a
        /// shared library's thread-local `t`: initial-exec through the
        /// slot the loader writes its offset into (`slot`), as lld
        /// relaxes descriptors: `adrp x0, slot; ldr x0, [x0, :lo12:slot];
        /// nop; nop`, and the initial-exec pair reads the slot as is.
        fn tlsImportA64(c: *Self, index: u32, r: elf.Elf64_Rela, ty: elf.R_AARCH64, insn: u32, bytes: []const u8, copy: *?[]u8, t: Target) !void {
            const at: usize = @intCast(r.r_offset);
            const ie: Target = .{ .key = try c.slot(t, .aarch64_tprel64), .offset = 0 };
            switch (ty) {
                .TLSDESC_ADR_PAGE21, .TLSIE_ADR_GOTTPREL_PAGE21 => {
                    if (insn & 0x9f000000 != 0x90000000) return c.unsupported(index, r.r_type());
                    try c.add(r.r_offset, .aarch64_page21, ie, 0);
                },
                .TLSDESC_LD64_LO12, .TLSIE_LD64_GOTTPREL_LO12_NC => {
                    if (insn & 0xffc00000 != 0xf9400000) return c.unsupported(index, r.r_type());
                    // The descriptor's `ldr x1, [x0, ...]` loads into x0.
                    if (ty == .TLSDESC_LD64_LO12) std.mem.writeInt(u32, (try c.writable(bytes, copy))[at..][0..4], insn & ~@as(u32, 0x1f), .little);
                    try c.add(r.r_offset, .aarch64_pageoff12, ie, 0);
                },
                else => std.mem.writeInt(u32, (try c.writable(bytes, copy))[at..][0..4], 0xd503201f, .little), // nop
            }
        }

        /// `stub` for aarch64: `adrp x16, slot; ldr x16, [x16, :lo12:slot];
        /// br x16`, as lld's PLT entries use x16. `kind` is the slot's.
        fn stubA64(c: *Self, t: Target, kind: Atom.Reloc.Kind) Allocator.Error!SymbolKey {
            const arena = c.in.arena;
            const s = try c.slot(t, kind);
            const targets = try arena.dupe(SymbolKey, &.{s});
            const relocs = try arena.dupe(Atom.Reloc, &.{ .init(0, .aarch64_page21, 0, 0), .init(4, .aarch64_pageoff12, 0, 0) });
            const code: []const u8 = &.{ 0x10, 0x00, 0x00, 0x90, 0x10, 0x02, 0x40, 0xf9, 0x00, 0x02, 0x1f, 0xd6 };
            const key: SymbolKey = .fromContents(.text, .@"4", code, targets, relocs);
            try c.atoms.append(arena, .{ .key = key, .name = "", .section = .text, .alignment = .@"4", .bytes = code, .targets = targets, .relocs = relocs, .zero_fill = 0, .unwind = .none });
            return key;
        }

        fn writable(c: *Self, bytes: []const u8, copy: *?[]u8) Allocator.Error![]u8 {
            if (copy.*) |b| return b;
            const b = try c.in.arena.dupe(u8, bytes);
            copy.* = b;
            return b;
        }

        /// An 8-byte slot holding `t`'s address, for GOT-relative code that
        /// cannot be relaxed: content-addressed, so references to one
        /// target share it. `kind` is `.x86_64_abs64`, or for initial-exec
        /// code `.x86_64_tpoff64` or `.aarch64_tprel64`, `t`'s offset from
        /// the thread pointer; their `_sym` kinds are for an export the
        /// loader may preempt.
        fn slot(c: *Self, t: Target, kind: Atom.Reloc.Kind) Allocator.Error!SymbolKey {
            const arena = c.in.arena;
            const targets = try arena.dupe(SymbolKey, &.{t.key});
            const off = std.math.cast(i32, t.offset) orelse {
                try c.fail("{s}: GOT entry offset out of range", .{c.o.path});
                return t.key;
            };
            const relocs = try arena.dupe(Atom.Reloc, &.{.init(0, kind, 0, off)});
            const zeros: []const u8 = &@as([8]u8, @splat(0));
            const key: SymbolKey = .fromContents(.rodata, .@"8", zeros, targets, relocs);
            try c.atoms.append(arena, .{ .key = key, .name = "", .section = .rodata, .alignment = .@"8", .bytes = zeros, .targets = targets, .relocs = relocs, .zero_fill = 0, .unwind = .none });
            return key;
        }
    };
}
