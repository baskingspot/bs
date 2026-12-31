//! Relocatable links (`ld -r`): one x86_64 or aarch64 ET_REL from several, for
//! `bs build-obj` with object inputs or C sources, as upstream's
//! `flushObject` merges its Zig object with them (docs/slop/architecture.md,
//! "Relocatable links").
//!
//! The inputs stay as they are, not converted to Atoms: sections with the
//! same name (and COMDAT group) are concatenated in input order, each
//! input's piece at its alignment; symbols and relocations are renumbered
//! and moved by the pieces' offsets, so the output links as the inputs
//! would.
//!
//! - An archive stands for its members that define a name the inputs need
//!   and lack, as in a link.
//! - COMDAT: a group whose signature an earlier input has is dropped, with
//!   its members; their global symbols resolve to the kept copy by name.
//!   Kept groups get a `.group` section listing their members and the
//!   members' relocation sections.
//! - Symbols: each output section's section symbol, then every input's
//!   local symbols (not section symbols, which become the output
//!   section's, with the piece's offset in the relocation's addend), then
//!   the globals, one per name in first-seen order: a strong definition
//!   over COMMON (the largest) over a weak one over references; two strong
//!   definitions are an error; a reference is weak only if every
//!   reference is; the most restrictive visibility wins.
//! - .eh_frame: each input's records up to its zero terminator, as a link
//!   reads them, without the FDEs of dropped sections.
//! - Relocations against a dropped section's symbols from a debug section
//!   become relocations to nothing (value 0); from an allocated one, an
//!   error.
//! - `.llvm_addrsig` (symbol indices for identical-code folding) is
//!   dropped.

const std = @import("std");
const print = std.debug.print;
const elf = std.elf;
const Allocator = std.mem.Allocator;

const Archive = @import("archive.zig");
const Atom = @import("Atom.zig");
const ElfObject = @import("elf_object.zig");
const ElfInput = @import("ElfInput.zig");

pub const Input = struct { path: []const u8, bytes: []const u8 };

pub const Error = error{ OutOfMemory, InvalidObject, DuplicateSymbol, UnsupportedObject };

const Object = ElfInput.Object;

/// An output section: the input sections placed in it.
const OutSection = struct {
    name: []const u8,
    type: u32,
    flags: u64,
    entsize: u64,
    alignment: u64 = 1,
    size: u64 = 0,
    /// The kept group whose member it is, or `no_group`.
    group: u32,
    pieces: std.ArrayList(Piece) = .empty,
    relas: std.ArrayList(elf.Elf64_Rela) = .empty,
};

const Piece = struct { object: u32, section: u32, bytes: []const u8, offset: u64 };

const no_group = std.math.maxInt(u32);
const unmapped = std.math.maxInt(u32);

const Global = struct {
    name: []const u8,
    sym: elf.Elf64_Sym,
    /// Defined: an input symbol's section, as an output section and
    /// offset (or SHN_ABS / SHN_COMMON); else undefined.
    defined: bool = false,
    weak_def: bool = false,
    common: bool = false,
    /// Some reference is strong.
    strong_ref: bool = false,
    path: []const u8,
};

/// `given` with each archive replaced by its members that the inputs need.
/// `link` is an empty link of the target's objects, an `ElfInput` or a
/// `MachOInput`, which finds them. `diag` gets a message for an error other
/// than `OutOfMemory`, allocated with `arena`.
pub fn resolveArchives(arena: Allocator, given: []const Input, link: anytype, diag: *[]const u8) (Allocator.Error || error{InvalidObject})![]const Input {
    for (given) |in| {
        if (Archive.isArchive(in.bytes)) break;
    } else return given;
    for (given) |in| {
        const added = if (!Archive.isArchive(in.bytes))
            link.addObject(in.path, in.bytes)
        else if (@TypeOf(link) == *ElfInput)
            link.addArchive(in.path, in.bytes, false)
        else
            link.addArchive(in.path, in.bytes);
        added catch |err| {
            diag.* = switch (err) {
                error.OutOfMemory => |e| return e,
                error.InvalidObject => try arena.print("{s}: not a valid relocatable object", .{in.path}),
                error.InvalidArchive => try arena.print("{s}: not a valid archive", .{in.path}),
                error.ThinArchive => try arena.print("bs does not link thin archives ('{s}') yet", .{in.path}),
            };
            return error.InvalidObject;
        };
    }
    const Ctx = struct {
        const Self = @This();
        pub fn zigExport(_: Self, _: []const u8) Allocator.Error!?Atom.SymbolKey {
            return null;
        }
    };
    link.pull(&.{}, Ctx{}) catch |err| switch (err) {
        error.OutOfMemory => |e| return e,
        else => {
            diag.* = "an archive member is damaged";
            return error.InvalidObject;
        },
    };
    if (link.errors.items.len != 0) {
        diag.* = link.errors.items[0];
        return error.InvalidObject;
    }
    const inputs = try arena.alloc(Input, link.objects.items.len);
    for (inputs, link.objects.items) |*in, o| in.* = .{ .path = o.path, .bytes = o.bytes };
    return inputs;
}

/// The merged object, allocated with `gpa`. `diag` gets a message for an
/// error other than `OutOfMemory`, allocated with `arena`.
pub fn merge(gpa: Allocator, arena: Allocator, given: []const Input, arch: Atom.Unwind.Arch, diag: *[]const u8) Error![]u8 {
    var link: ElfInput = .init(arena);
    link.arch = arch;
    const inputs = try resolveArchives(arena, given, &link, diag);
    const objects = try arena.alloc(Object, inputs.len);
    for (objects, inputs) |*o, in| o.* = ElfInput.parseObjectFor(arena, in.path, in.bytes, arch) catch |err| switch (err) {
        error.OutOfMemory => |e| return e,
        else => {
            diag.* = try arena.print("{s}: not a valid {t} ELF relocatable object", .{ in.path, arch });
            return error.InvalidObject;
        },
    };

    // COMDAT groups: the first of each signature is kept.
    const Group = struct { object: u32, section: u32, sig: u32 };
    var kept_groups: std.ArrayList(Group) = .empty;
    var signatures: std.StringHashMapUnmanaged(void) = .empty;
    const group_of = try arena.alloc([]u32, objects.len);
    for (objects, group_of, 0..) |*o, *g, oi| {
        g.* = try arena.alloc(u32, o.shdrs.len);
        @memset(g.*, no_group);
        for (o.shdrs, 0..) |sh, si| {
            if (sh.sh_type != elf.SHT_GROUP) continue;
            const words = o.group(sh);
            const comdat = words[0] & elf.GRP_COMDAT != 0;
            const drop = comdat and (try signatures.getOrPut(arena, o.groupSignature(sh))).found_existing;
            const index: u32 = @intCast(kept_groups.items.len);
            if (!drop) try kept_groups.append(arena, .{ .object = @intCast(oi), .section = @intCast(si), .sig = sh.sh_info });
            for (words[1..]) |m| {
                if (drop) o.discarded[m] = true else g.*[m] = index;
            }
        }
    }

    // Output sections, by name and group, in first-seen order.
    var outs: std.ArrayList(OutSection) = .empty;
    var out_index: std.StringHashMapUnmanaged(u32) = .empty;
    // Per input section: its output section and offset there.
    const place = try arena.alloc([]u32, objects.len);
    const base = try arena.alloc([]u64, objects.len);
    // Per input .eh_frame: kept bytes' offsets (`EhMap`).
    const eh_maps = try arena.alloc([]?EhMap, objects.len);
    for (objects, place, base, eh_maps, 0..) |*o, *p, *b, *em, oi| {
        p.* = try arena.alloc(u32, o.shdrs.len);
        b.* = try arena.alloc(u64, o.shdrs.len);
        em.* = try arena.alloc(?EhMap, o.shdrs.len);
        @memset(p.*, unmapped);
        @memset(em.*, null);
        for (o.shdrs, 0..) |sh, si| {
            if (o.discarded[si] or !isContent(sh)) continue;
            const name = o.sectionName(si);
            const is_eh = std.mem.eql(u8, name, ".eh_frame");
            var bytes = o.sectionBytes(si);
            // Sections of one name follow each other, uncompressed.
            const compressed = sh.sh_flags & elf.SHF_COMPRESSED != 0;
            if (compressed) bytes = try ElfInput.decompress(arena, bytes) orelse
                return unsupported("{s}: section '{s}' is not compressed as its header says", arena, diag, .{ o.path, name });
            if (is_eh) {
                const m = try ehFrame(arena, o, @intCast(si), diag);
                bytes = m.bytes;
                em.*[si] = m;
            }
            const flags = sh.sh_flags & ~@as(u64, elf.SHF_GROUP | elf.SHF_COMPRESSED);
            const group = group_of[oi][si];
            const key = if (group == no_group) name else try arena.print("{s}\x00{d}", .{ name, group });
            const gop = try out_index.getOrPut(arena, key);
            if (!gop.found_existing) {
                gop.value_ptr.* = @intCast(outs.items.len);
                try outs.append(arena, .{
                    .name = name,
                    .type = if (is_eh and arch == .x86_64) elf.SHT_X86_64_UNWIND else sh.sh_type,
                    .flags = flags,
                    .entsize = sh.sh_entsize,
                    .group = group,
                });
            }
            const out = &outs.items[gop.value_ptr.*];
            if (out.type != sh.sh_type and !is_eh) {
                // .bss pieces in a PROGBITS section are zeros.
                if (out.type == elf.SHT_NOBITS and sh.sh_type == elf.SHT_PROGBITS) out.type = elf.SHT_PROGBITS else if (!(out.type == elf.SHT_PROGBITS and sh.sh_type == elf.SHT_NOBITS))
                    return unsupported("{s}: section '{s}' has type {d}, another input's {d}", arena, diag, .{ o.path, name, sh.sh_type, out.type });
            }
            // Merged entries of another size are only concatenated.
            if (out.flags & elf.SHF_MERGE != 0 and (flags & elf.SHF_MERGE == 0 or out.entsize != sh.sh_entsize or (out.flags ^ flags) & elf.SHF_STRINGS != 0)) {
                out.flags &= ~@as(u64, elf.SHF_MERGE | elf.SHF_STRINGS);
                out.entsize = 0;
            }
            out.flags |= flags & ~@as(u64, elf.SHF_MERGE | elf.SHF_STRINGS);
            // The header's own alignment, not the contents'.
            const alignment = if (compressed) 1 else @max(sh.sh_addralign, 1);
            out.alignment = @max(out.alignment, alignment);
            // .eh_frame records follow each other without padding, which
            // linkers would read as a terminator; they are 4-byte aligned.
            out.size = std.mem.alignForward(u64, out.size, if (is_eh) 4 else alignment);
            p.*[si] = gop.value_ptr.*;
            b.*[si] = out.size;
            try out.pieces.append(arena, .{ .object = @intCast(oi), .section = @intCast(si), .bytes = if (sh.sh_type == elf.SHT_NOBITS) &.{} else bytes, .offset = out.size });
            const size = if (sh.sh_type == elf.SHT_NOBITS) sh.sh_size else bytes.len;
            out.size += size;
            if (!is_eh and o.rela_of[si] != 0) {
                for (std.mem.bytesAsSlice(elf.Elf64_Rela, o.sectionBytes(o.rela_of[si]))) |r| {
                    if (r.r_offset >= size and r.r_type() != ElfInput.r_none) return invalid(arena, diag, o, "relocation past the end of its section");
                }
            }
        }
    }

    // The null section, the groups, the contents and their relocations, and
    // the symbol and string tables. Symbols name a section by 16 bits.
    var n_sections = 1 + kept_groups.items.len + outs.items.len + 3;
    for (outs.items) |out| {
        n_sections += for (out.pieces.items) |p| {
            if (objects[p.object].rela_of[p.section] != 0) break 1;
        } else 0;
    }
    if (n_sections >= elf.SHN_LORESERVE) return unsupported("the {d} sections of the output are too many", arena, diag, .{n_sections});

    // Symbols: section symbols, locals, then globals.
    var locals: std.ArrayList(elf.Elf64_Sym) = .empty;
    var strtab: std.ArrayList(u8) = .empty;
    try strtab.append(arena, 0);
    var globals: std.ArrayList(Global) = .empty;
    var global_index: std.StringHashMapUnmanaged(u32) = .empty;
    const sym_map = try arena.alloc([]u32, objects.len);
    // Global symbols' indices are relative to the first global until all
    // locals are known (`global_bit`).
    const global_bit: u32 = 1 << 31;
    for (objects, sym_map, 0..) |*o, *sm, oi| {
        sm.* = try arena.alloc(u32, o.syms.len);
        @memset(sm.*, 0);
        for (o.syms, 0..) |sym, s| {
            if (s == 0) continue;
            const bind = sym.st_bind();
            const shndx = o.symSection(s);
            const in_section = shndx != elf.SHN_UNDEF and shndx < ElfInput.first_reserved;
            if (s < o.first_global) {
                // Section symbols map through `relocTarget`.
                if (sym.st_type() == elf.STT_SECTION) continue;
                if (in_section and place[oi][shndx] == unmapped) continue;
                var out = sym;
                out.st_name = try addString(arena, &strtab, o.rawName(sym));
                if (in_section) {
                    out.st_shndx = @intCast(sectionIndex(kept_groups.items.len, place[oi][shndx]));
                    out.st_value +%= base[oi][shndx];
                }
                sm.*[s] = @intCast(1 + outs.items.len + locals.items.len);
                try locals.append(arena, out);
                continue;
            }
            const name = o.rawName(sym);
            const gop = try global_index.getOrPut(arena, name);
            if (!gop.found_existing) {
                gop.value_ptr.* = @intCast(globals.items.len);
                try globals.append(arena, .{ .name = name, .sym = std.mem.zeroes(elf.Elf64_Sym), .path = o.path });
                globals.items[gop.value_ptr.*].sym.st_info = sym.st_info;
                globals.items[gop.value_ptr.*].sym.st_other = sym.st_other;
            }
            sm.*[s] = global_bit | gop.value_ptr.*;
            const g = &globals.items[gop.value_ptr.*];
            // The most restrictive visibility; a type a reference gives.
            const vis = sym.st_other & 3;
            const gvis = g.sym.st_other & 3;
            if (vis != 0 and (gvis == 0 or vis < gvis)) g.sym.st_other = (g.sym.st_other & ~@as(u8, 3)) | vis;
            if (g.sym.st_type() == elf.STT_NOTYPE and sym.st_type() != elf.STT_NOTYPE) g.sym.st_info = (g.sym.st_info & 0xf0) | sym.st_type();
            const undefined_here = shndx == elf.SHN_UNDEF or (in_section and place[oi][shndx] == unmapped);
            if (undefined_here) {
                if (bind == elf.STB_GLOBAL) g.strong_ref = true;
                continue;
            }
            // GCC's unique globals may repeat, as weak ones.
            const weak = bind == elf.STB_WEAK or bind == elf.STB_GNU_UNIQUE;
            if (shndx == ElfInput.common_section) {
                // It replaces a weak definition, as in `ElfInput.define`.
                if (g.defined and !g.weak_def) continue;
                g.sym.st_size = if (g.common) @max(g.sym.st_size, sym.st_size) else sym.st_size;
                g.sym.st_value = if (g.common) @max(g.sym.st_value, sym.st_value) else sym.st_value;
                g.defined = false;
                g.common = true;
                g.sym.st_shndx = elf.SHN_COMMON;
                g.sym.st_info = sym.st_info;
                continue;
            }
            if (weak and g.common) continue;
            if (g.defined) {
                if (!g.weak_def and !weak) return dup(arena, diag, name, g.path, o.path);
                if (!g.weak_def or weak) continue;
            }
            g.defined = true;
            g.common = false;
            g.weak_def = weak;
            g.path = o.path;
            g.sym.st_info = sym.st_info;
            g.sym.st_size = sym.st_size;
            g.sym.st_shndx = if (in_section) @intCast(sectionIndex(kept_groups.items.len, place[oi][shndx])) else sym.st_shndx;
            g.sym.st_value = sym.st_value +% if (in_section) base[oi][shndx] else 0;
        }
    }
    const first_global: u32 = @intCast(1 + outs.items.len + locals.items.len);
    for (globals.items) |*g| {
        g.sym.st_name = try addString(arena, &strtab, g.name);
        if (!g.defined and !g.common) {
            g.sym.st_shndx = elf.SHN_UNDEF;
            g.sym.st_value = 0;
            g.sym.st_size = 0;
            const bind: u8 = if (g.strong_ref) elf.STB_GLOBAL else elf.STB_WEAK;
            g.sym.st_info = (bind << 4) | g.sym.st_type();
        }
    }

    // Relocations, renumbered and moved.
    for (objects, 0..) |*o, oi| {
        for (o.shdrs, 0..) |sh, ri| {
            const dropped = sh.sh_info < o.shdrs.len and place[oi][sh.sh_info] == unmapped;
            if ((sh.sh_type == elf.SHT_REL or sh.sh_type == ElfInput.sht_crel) and !dropped) return unsupported("{s}: section '{s}' has relocations that are not RELA", arena, diag, .{ o.path, o.sectionName(ri) });
            if (sh.sh_type != elf.SHT_RELA) continue;
            const target = sh.sh_info;
            if (place[oi][target] == unmapped) continue;
            const out = &outs.items[place[oi][target]];
            const alloc = out.flags & elf.SHF_ALLOC != 0;
            const relas = std.mem.bytesAsSlice(elf.Elf64_Rela, o.sectionBytes(ri));
            try out.relas.ensureUnusedCapacity(arena, relas.len);
            for (relas) |r| {
                var offset = r.r_offset;
                if (eh_maps[oi][target]) |m| offset = m.map(offset) orelse continue;
                var addend = r.r_addend;
                var sym: u32 = 0;
                const s = r.r_sym();
                if (s >= o.syms.len) return invalid(arena, diag, o, try arena.print("relocation against symbol {d} of section '{s}', which does not exist", .{ s, o.sectionName(target) }));
                if (s != 0) {
                    const isym = o.syms[s];
                    const section = o.symSection(s);
                    const mapped = sym_map[oi][s];
                    if (mapped & global_bit != 0) {
                        sym = first_global + (mapped & ~global_bit);
                    } else if (mapped != 0) {
                        sym = mapped;
                    } else if (isym.st_type() == elf.STT_SECTION and section < o.shdrs.len and place[oi][section] != unmapped) {
                        sym = 1 + place[oi][section];
                        addend +%= @bitCast(isym.st_value +% base[oi][section]);
                    } else if (!alloc) {
                        // A dropped section's: nothing.
                        addend = 0;
                    } else {
                        return unsupported("{s}: section '{s}' refers to dropped section '{s}'", arena, diag, .{ o.path, o.sectionName(target), if (section < o.shdrs.len) o.sectionName(section) else "?" });
                    }
                }
                out.relas.appendAssumeCapacity(.{
                    .r_offset = offset + base[oi][target],
                    .r_info = (@as(u64, sym) << 32) | r.r_type(),
                    .r_addend = addend,
                });
            }
        }
    }

    return write(gpa, arena, objects, outs.items, kept_groups.items, sym_map, locals.items, globals.items, first_global, strtab.items, arch);
}

/// Section header index of output section `i`: after the null section
/// and the groups.
fn sectionIndex(n_groups: usize, i: u32) usize {
    return 1 + n_groups + i;
}

fn write(
    gpa: Allocator,
    arena: Allocator,
    objects: []const Object,
    outs: []OutSection,
    groups: anytype,
    sym_map: []const []const u32,
    locals: []const elf.Elf64_Sym,
    globals: []const Global,
    first_global: u32,
    strtab: []const u8,
    arch: Atom.Unwind.Arch,
) Error![]u8 {
    const n_groups = groups.len;
    // Output sections with relocations get a .rela section each, after the
    // contents.
    var n_rela: usize = 0;
    for (outs) |o| n_rela += @intFromBool(o.relas.items.len != 0);
    const n_sections = 1 + n_groups + outs.len + n_rela + 3;
    const symtab_index = n_sections - 3;
    var shstrtab: std.ArrayList(u8) = .empty;
    try shstrtab.append(arena, 0);
    const shdrs = try arena.alloc(elf.Elf64_Shdr, n_sections);
    shdrs[0] = std.mem.zeroes(elf.Elf64_Shdr);

    // Each kept group: its members and their relocation sections.
    const rela_index = try arena.alloc(u32, outs.len);
    {
        var next: u32 = @intCast(1 + n_groups + outs.len);
        for (outs, rela_index) |o, *ri| {
            ri.* = 0;
            if (o.relas.items.len == 0) continue;
            ri.* = next;
            next += 1;
        }
    }
    const group_words = try arena.alloc(std.ArrayList(u32), n_groups);
    for (group_words) |*words| {
        words.* = .empty;
        try words.append(arena, elf.GRP_COMDAT);
    }
    for (outs, rela_index, 0..) |o, rela, i| if (o.group != no_group) {
        const words = &group_words[o.group];
        try words.append(arena, @intCast(sectionIndex(n_groups, @intCast(i))));
        if (rela != 0) try words.append(arena, rela);
    };
    const group_bytes = try arena.alloc([]u8, n_groups);
    for (groups, group_bytes, group_words, 0..) |g, *gb, words, gi| {
        gb.* = std.mem.sliceAsBytes(words.items);
        const o = &objects[g.object];
        const words_in = std.mem.bytesAsSlice(u32, o.bytes[@intCast(o.shdrs[g.section].sh_offset)..][0..4]);
        words.items[0] = words_in[0];
        const sig = sym_map[g.object][g.sig];
        shdrs[1 + gi] = .{
            .sh_name = try addString(arena, &shstrtab, ".group"),
            .sh_type = elf.SHT_GROUP,
            .sh_flags = 0,
            .sh_addr = 0,
            .sh_offset = 0,
            .sh_size = gb.len,
            .sh_link = @intCast(symtab_index),
            .sh_info = if (sig & (1 << 31) != 0) first_global + (sig & ~@as(u32, 1 << 31)) else if (sig != 0)
                sig
                // Its first section's symbol, when the signature was a
                // section symbol.
            else if (words.items.len > 1) words.items[1] - @as(u32, @intCast(n_groups)) else 1,
            .sh_addralign = 4,
            .sh_entsize = 4,
        };
    }

    // Layout: the header, then each section's bytes at its alignment, then
    // the section headers.
    var off: u64 = @sizeOf(elf.Elf64_Ehdr);
    for (group_bytes, 0..) |gb, gi| {
        off = std.mem.alignForward(u64, off, 4);
        shdrs[1 + gi].sh_offset = off;
        off += gb.len;
    }
    for (outs, 0..) |o, i| {
        const idx = sectionIndex(n_groups, @intCast(i));
        off = std.mem.alignForward(u64, off, o.alignment);
        shdrs[idx] = .{
            .sh_name = try addString(arena, &shstrtab, o.name),
            .sh_type = o.type,
            .sh_flags = o.flags | if (o.group != no_group) @as(u64, elf.SHF_GROUP) else 0,
            .sh_addr = 0,
            .sh_offset = off,
            .sh_size = o.size,
            .sh_link = 0,
            .sh_info = 0,
            .sh_addralign = o.alignment,
            .sh_entsize = o.entsize,
        };
        if (o.type != elf.SHT_NOBITS) off += o.size;
    }
    for (outs, 0..) |o, i| {
        if (rela_index[i] == 0) continue;
        off = std.mem.alignForward(u64, off, 8);
        const name = try arena.print(".rela{s}", .{o.name});
        shdrs[rela_index[i]] = .{
            .sh_name = try addString(arena, &shstrtab, name),
            .sh_type = elf.SHT_RELA,
            .sh_flags = elf.SHF_INFO_LINK | if (o.group != no_group) @as(u64, elf.SHF_GROUP) else 0,
            .sh_addr = 0,
            .sh_offset = off,
            .sh_size = o.relas.items.len * @sizeOf(elf.Elf64_Rela),
            .sh_link = @intCast(symtab_index),
            .sh_info = @intCast(sectionIndex(n_groups, @intCast(i))),
            .sh_addralign = 8,
            .sh_entsize = @sizeOf(elf.Elf64_Rela),
        };
        off += o.relas.items.len * @sizeOf(elf.Elf64_Rela);
    }
    const n_syms = 1 + outs.len + locals.len + globals.len;
    off = std.mem.alignForward(u64, off, 8);
    shdrs[symtab_index] = .{
        .sh_name = try addString(arena, &shstrtab, ".symtab"),
        .sh_type = elf.SHT_SYMTAB,
        .sh_flags = 0,
        .sh_addr = 0,
        .sh_offset = off,
        .sh_size = n_syms * @sizeOf(elf.Elf64_Sym),
        .sh_link = @intCast(symtab_index + 1),
        .sh_info = first_global,
        .sh_addralign = 8,
        .sh_entsize = @sizeOf(elf.Elf64_Sym),
    };
    off += n_syms * @sizeOf(elf.Elf64_Sym);
    shdrs[symtab_index + 1] = .{
        .sh_name = try addString(arena, &shstrtab, ".strtab"),
        .sh_type = elf.SHT_STRTAB,
        .sh_flags = 0,
        .sh_addr = 0,
        .sh_offset = off,
        .sh_size = strtab.len,
        .sh_link = 0,
        .sh_info = 0,
        .sh_addralign = 1,
        .sh_entsize = 0,
    };
    off += strtab.len;
    const shstr_name = try addString(arena, &shstrtab, ".shstrtab");
    shdrs[symtab_index + 2] = .{
        .sh_name = shstr_name,
        .sh_type = elf.SHT_STRTAB,
        .sh_flags = 0,
        .sh_addr = 0,
        .sh_offset = off,
        .sh_size = shstrtab.items.len,
        .sh_link = 0,
        .sh_info = 0,
        .sh_addralign = 1,
        .sh_entsize = 0,
    };
    off += shstrtab.items.len;
    off = std.mem.alignForward(u64, off, 8);
    const shoff = off;
    off += n_sections * @sizeOf(elf.Elf64_Shdr);

    const out = try gpa.alloc(u8, @intCast(off));
    errdefer gpa.free(out);
    @memset(out, 0);
    const eh: elf.Elf64_Ehdr = .{
        .e_ident = .{ 0x7f, 'E', 'L', 'F', elf.ELFCLASS64, elf.ELFDATA2LSB, 1, 0 } ++ @as([8]u8, @splat(0)),
        .e_type = .REL,
        .e_machine = switch (arch) {
            .x86_64 => .X86_64,
            .aarch64 => .AARCH64,
        },
        .e_version = 1,
        .e_entry = 0,
        .e_phoff = 0,
        .e_shoff = shoff,
        .e_flags = 0,
        .e_ehsize = @sizeOf(elf.Elf64_Ehdr),
        .e_phentsize = 0,
        .e_phnum = 0,
        .e_shentsize = @sizeOf(elf.Elf64_Shdr),
        .e_shnum = @intCast(n_sections),
        .e_shstrndx = @intCast(symtab_index + 2),
    };
    @memcpy(out[0..@sizeOf(elf.Elf64_Ehdr)], std.mem.asBytes(&eh));
    for (group_bytes, 0..) |gb, gi| @memcpy(out[@intCast(shdrs[1 + gi].sh_offset)..][0..gb.len], gb);
    for (outs, 0..) |o, i| {
        if (o.type == elf.SHT_NOBITS) continue;
        const start = shdrs[sectionIndex(n_groups, @intCast(i))].sh_offset;
        for (o.pieces.items) |p| @memcpy(out[@intCast(start + p.offset)..][0..p.bytes.len], p.bytes);
    }
    for (outs, 0..) |o, i| {
        if (rela_index[i] == 0) continue;
        @memcpy(out[@intCast(shdrs[rela_index[i]].sh_offset)..][0 .. o.relas.items.len * @sizeOf(elf.Elf64_Rela)], std.mem.sliceAsBytes(o.relas.items));
    }
    var syms = std.mem.bytesAsSlice(elf.Elf64_Sym, out[@intCast(shdrs[symtab_index].sh_offset)..][0 .. n_syms * @sizeOf(elf.Elf64_Sym)]);
    syms[0] = std.mem.zeroes(elf.Elf64_Sym);
    for (outs, 1..) |_, i| syms[i] = .{
        .st_name = 0,
        .st_info = elf.STT_SECTION, // STB_LOCAL
        .st_other = 0,
        .st_shndx = @intCast(sectionIndex(n_groups, @intCast(i - 1))),
        .st_value = 0,
        .st_size = 0,
    };
    @memcpy(syms[1 + outs.len ..][0..locals.len], locals);
    for (globals, syms[first_global..]) |g, *s| s.* = g.sym;
    @memcpy(out[@intCast(shdrs[symtab_index + 1].sh_offset)..][0..strtab.len], strtab);
    @memcpy(out[@intCast(shdrs[symtab_index + 2].sh_offset)..][0..shstrtab.items.len], shstrtab.items);
    @memcpy(out[@intCast(shoff)..][0 .. n_sections * @sizeOf(elf.Elf64_Shdr)], std.mem.sliceAsBytes(shdrs));
    return out;
}

/// Whether input section `sh` is content the output keeps.
fn isContent(sh: elf.Elf64_Shdr) bool {
    return switch (sh.sh_type) {
        elf.SHT_NULL, elf.SHT_SYMTAB, elf.SHT_STRTAB, elf.SHT_RELA, elf.SHT_REL, ElfInput.sht_crel, elf.SHT_GROUP, elf.SHT_SYMTAB_SHNDX => false,
        // Symbol indices for identical-code folding, which a merge would
        // have to renumber.
        elf.SHT_LLVM_ADDRSIG => false,
        // Hints for ordering functions, by symbol index too.
        ElfInput.sht_llvm_call_graph_profile => false,
        else => true,
    };
}

/// An input .eh_frame up to its zero terminator, without the FDEs of dropped
/// sections: the kept bytes, and where kept input offsets moved.
const EhMap = struct {
    bytes: []const u8,
    /// Kept records' input offsets and lengths, and where each moved.
    recs: []const EhRec,

    fn map(m: EhMap, offset: u64) ?u64 {
        const r = m.recs[std.sort.binarySearch(EhRec, m.recs, offset, EhRec.order) orelse return null];
        return offset - r.off + r.to;
    }
};

const EhRec = struct {
    off: u64,
    len: u64,
    to: u64,

    fn order(offset: u64, r: EhRec) std.math.Order {
        return if (offset < r.off) .lt else if (offset < r.off + r.len) .eq else .gt;
    }
};

fn ehFrame(arena: Allocator, o: *const Object, index: u32, diag: *[]const u8) Error!EhMap {
    const bytes = o.sectionBytes(index);
    const relas = try o.sortedRelas(arena, index);
    var ri: usize = 0;
    var recs: std.ArrayList(EhRec) = .empty;
    var kept: std.ArrayList(u8) = .empty;
    var off: u64 = 0;
    while (bytes.len - off >= 4) {
        const len = std.mem.readInt(u32, bytes[@intCast(off)..][0..4], .little);
        if (len == 0) break;
        if (len == 0xffffffff or len < 4 or len > bytes.len - off - 4) return invalid(arena, diag, o, "malformed or 64-bit .eh_frame record");
        const rec: EhRec = .{ .off = off, .len = 4 + @as(u64, len), .to = kept.items.len };
        off += rec.len;
        const id = std.mem.readInt(u32, bytes[@intCast(rec.off + 4)..][0..4], .little);
        if (id != 0) {
            // An FDE: dropped with the section its pc_begin points into.
            while (ri < relas.len and relas[ri].r_offset < rec.off + 8) ri += 1;
            if (ri < relas.len and relas[ri].r_offset == rec.off + 8 and relas[ri].r_sym() < o.syms.len) {
                const s = o.syms[relas[ri].r_sym()];
                if (s.st_shndx != elf.SHN_UNDEF and s.st_shndx < o.shdrs.len and o.discarded[s.st_shndx]) continue;
            }
        }
        try kept.appendSlice(arena, bytes[@intCast(rec.off)..][0..@intCast(rec.len)]);
        if (id != 0) {
            // The CIE pointer, minus the bytes removed between.
            const at = rec.off + 4 -% id;
            const cie = std.sort.binarySearch(EhRec, recs.items, at, EhRec.order) orelse return invalid(arena, diag, o, ".eh_frame FDE points at no record");
            if (recs.items[cie].off != at) return invalid(arena, diag, o, ".eh_frame FDE points at no record");
            std.mem.writeInt(u32, kept.items[@intCast(rec.to + 4)..][0..4], @intCast(rec.to + 4 - recs.items[cie].to), .little);
        }
        try recs.append(arena, rec);
    }
    return .{ .bytes = kept.items, .recs = recs.items };
}

fn addString(arena: Allocator, table: *std.ArrayList(u8), s: []const u8) Allocator.Error!u32 {
    if (s.len == 0) return 0;
    const at: u32 = @intCast(table.items.len);
    try table.appendSlice(arena, s);
    try table.append(arena, 0);
    return at;
}

fn invalid(arena: Allocator, diag: *[]const u8, o: *const Object, what: []const u8) Error {
    diag.* = try arena.print("{s}: {s}", .{ o.path, what });
    return error.InvalidObject;
}

fn unsupported(comptime fmt: []const u8, arena: Allocator, diag: *[]const u8, args: anytype) Error {
    diag.* = try arena.print("bs does not merge this object yet: " ++ fmt, args);
    return error.UnsupportedObject;
}

fn dup(arena: Allocator, diag: *[]const u8, name: []const u8, a: []const u8, b: []const u8) Error {
    diag.* = try arena.print("duplicate symbol: {s}, defined in {s} and {s}", .{ name, a, b });
    return error.DuplicateSymbol;
}

// A strong definition wins over COMMON symbols, whose sizes and alignments
// combine, and those over weak definitions, of which the first wins, in
// whatever order the objects stand.
test "which definition of a name an object keeps" {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const Kind = enum { reference, weak, common, large_common, strong };
    const kinds = std.enums.values(Kind);
    for (0..kinds.len * kinds.len * kinds.len) |n| {
        const order = [3]Kind{ kinds[n % 5], kinds[n / 5 % 5], kinds[n / 25] };
        errdefer print("{any}\n", .{order});
        var inputs: [order.len]Input = undefined;
        for (order, &inputs, [_][]const u8{ "a", "b", "c" }, 1..) |kind, *in, own, i| {
            const x: Atom = .{ .key = .fromName("x"), .name = "x", .section = .data, .alignment = .@"8", .bytes = &@as([8]u8, @splat(@intCast(i))), .targets = &.{}, .relocs = &.{}, .zero_fill = 0, .unwind = .none };
            const user: Atom = .{ .key = .fromName(own), .name = own, .section = .data, .alignment = .@"8", .bytes = &@as([8]u8, @splat(0)), .targets = &.{x.key}, .relocs = &.{.init(0, .x86_64_abs64, 0, 0)}, .zero_fill = 0, .unwind = .none };
            const defines = kind == .weak or kind == .strong;
            const bytes = try ElfObject.emit(arena, testing.io, if (defines) &.{ user, x } else &.{user}, .{ .entry = null }, .{
                .exports = if (defines) &.{.{ .key = x.key, .name = "x", .weak = kind == .weak }} else &.{},
                .imports = if (defines) &.{} else &.{.{ .key = x.key, .name = "x" }},
            });
            if (kind == .common or kind == .large_common) {
                const sym = @constCast(try findSymbol(arena, bytes, "x"));
                sym.st_shndx = elf.SHN_COMMON;
                sym.st_size = if (kind == .common) 4 else 32;
                sym.st_value = if (kind == .common) 16 else 8;
            }
            in.* = .{ .path = own, .bytes = bytes };
        }
        var diag: []const u8 = "";
        const strong = std.mem.countScalar(Kind, &order, .strong);
        const merged = merge(testing.allocator, arena, &inputs, .x86_64, &diag) catch |err| {
            try testing.expectEqual(error.DuplicateSymbol, err);
            try testing.expect(strong > 1);
            continue;
        };
        defer testing.allocator.free(merged);
        try testing.expect(strong <= 1);
        const sym = try findSymbol(arena, merged, "x");
        const small = std.mem.findScalar(Kind, &order, .common) != null;
        const large = std.mem.findScalar(Kind, &order, .large_common) != null;
        if (strong == 0 and (small or large)) {
            try testing.expectEqual(elf.SHN_COMMON, sym.st_shndx);
            try testing.expectEqual(@as(u64, if (large) 32 else 4), sym.st_size);
            try testing.expectEqual(@as(u64, if (small) 16 else 8), sym.st_value);
        } else if (std.mem.findScalar(Kind, &order, if (strong == 1) .strong else .weak)) |i| {
            const o = try ElfInput.parseObjectFor(arena, "", merged, .x86_64);
            try testing.expectEqual(i + 1, o.sectionBytes(sym.st_shndx)[@intCast(sym.st_value)]);
            try testing.expectEqual(@as(u8, if (strong == 1) elf.STB_GLOBAL else elf.STB_WEAK), sym.st_bind());
        } else try testing.expectEqual(elf.SHN_UNDEF, sym.st_shndx);
    }
}

test "an archive stands for the members that the inputs need" {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Each object defines its own name and refers to another: `main` needs
    // `first`, which needs `last`, and nothing needs `spare`.
    const names = [_][2][]const u8{ .{ "main", "first" }, .{ "last", "main" }, .{ "spare", "nowhere" }, .{ "first", "last" } };
    var objects: [names.len]Archive.Input = undefined;
    for (names, &objects) |name, *o| {
        const atom: Atom = .{ .key = .fromName(name[0]), .name = name[0], .section = .data, .alignment = .@"8", .bytes = &@as([8]u8, @splat(0)), .targets = &.{.fromName(name[1])}, .relocs = &.{.init(0, .x86_64_abs64, 0, 0)}, .zero_fill = 0, .unwind = .none };
        o.* = .{ .name = name[0], .bytes = try ElfObject.emit(arena, testing.io, &.{atom}, .{ .entry = null }, .{
            .exports = &.{.{ .key = atom.key, .name = name[0] }},
            .imports = &.{.{ .key = .fromName(name[1]), .name = name[1] }},
        }) };
    }
    const archive: Input = .{ .path = "lib.a", .bytes = try Archive.build(arena, objects[1..]) };
    const object: Input = .{ .path = "main.o", .bytes = objects[0].bytes };
    var diag: []const u8 = "";
    for ([_][2]Input{ .{ archive, object }, .{ object, archive } }) |inputs| {
        const merged = try merge(testing.allocator, arena, &inputs, .x86_64, &diag);
        defer testing.allocator.free(merged);
        for ([_][]const u8{ "main", "first", "last" }) |name| try testing.expect((try findSymbol(arena, merged, name)).st_shndx != elf.SHN_UNDEF);
        try testing.expectError(error.NoSymbol, findSymbol(arena, merged, "spare"));
    }
    try testing.expectError(error.InvalidObject, merge(testing.allocator, arena, &.{ object, .{ .path = "thin.a", .bytes = "!<thin>\n" } }, .x86_64, &diag));
    try testing.expectEqualStrings("bs does not link thin archives ('thin.a') yet", diag);
}

test "compressed sections of one name are joined uncompressed" {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = "abcabcabcabcabcabc-end";
    const header: elf.Elf64_Chdr = .{ .ch_type = .ZLIB, .ch_size = text.len, .ch_addralign = 1 };
    const contents = try std.mem.concat(arena, u8, &.{ std.mem.asBytes(&header), "\x78\xda\x4b\x4c\x4a\x4e\x44\x45\xba\xa9\x79\x29\x00\x60\x33\x08\x49" });
    const atom: Atom = .{ .key = .fromName("a"), .name = "a", .section = .data, .alignment = .@"8", .bytes = contents, .targets = &.{}, .relocs = &.{}, .zero_fill = 0, .unwind = .none };
    const bytes = try ElfObject.emit(arena, testing.io, &.{atom}, .{ .entry = null }, .{});
    // `-gz` compresses sections that are not loaded.
    const o = try ElfInput.parseObjectFor(arena, "", bytes, .x86_64);
    for (o.shdrs, 0..) |*sh, i| if (std.mem.startsWith(u8, o.sectionName(i), ".data")) {
        @constCast(sh).sh_flags = elf.SHF_COMPRESSED;
    };
    var diag: []const u8 = "";
    const merged = try merge(testing.allocator, arena, &.{ .{ .path = "a", .bytes = bytes }, .{ .path = "b", .bytes = bytes } }, .x86_64, &diag);
    defer testing.allocator.free(merged);
    const m = try ElfInput.parseObjectFor(arena, "", merged, .x86_64);
    for (m.shdrs, 0..) |sh, i| if (std.mem.startsWith(u8, m.sectionName(i), ".data")) {
        try testing.expectEqual(0, sh.sh_flags);
        return testing.expectEqualStrings(text ++ text, m.sectionBytes(i));
    };
    return error.NoSection;
}

test "relocations other than RELA are an error" {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]u32{ elf.SHT_REL, ElfInput.sht_crel }) |t| {
        const bytes = try arena.alignedAlloc(u8, .@"8", @embedFile("elf_input_every.o").len);
        @memcpy(bytes, @embedFile("elf_input_every.o"));
        const o = try ElfInput.parseObject(arena, "every.o", bytes);
        const at = @intFromPtr(o.shdrs.ptr) - @intFromPtr(bytes.ptr);
        for (o.shdrs, 0..) |sh, i| {
            if (sh.sh_type == elf.SHT_RELA) std.mem.writeInt(u32, bytes[at + i * @sizeOf(elf.Elf64_Shdr) + 4 ..][0..4], t, .little);
        }
        var diag: []const u8 = "";
        try testing.expectError(error.UnsupportedObject, merge(arena, arena, &.{.{ .path = "every.o", .bytes = bytes }}, .x86_64, &diag));
        // Those of a call graph profile go with it.
        for (o.shdrs) |sh| {
            if (sh.sh_type == t) std.mem.writeInt(u32, bytes[at + sh.sh_info * @sizeOf(elf.Elf64_Shdr) + 4 ..][0..4], ElfInput.sht_llvm_call_graph_profile, .little);
        }
        const merged = try merge(arena, arena, &.{.{ .path = "every.o", .bytes = bytes }}, .x86_64, &diag);
        const m = try ElfInput.parseObject(arena, "merged.o", @alignCast(merged));
        for (m.shdrs) |sh| try testing.expect(sh.sh_type != t and sh.sh_type != ElfInput.sht_llvm_call_graph_profile);
    }
}

fn findSymbol(arena: Allocator, bytes: []const u8, name: []const u8) !*align(1) const elf.Elf64_Sym {
    const o = try ElfInput.parseObjectFor(arena, "", bytes, .x86_64);
    for (o.syms) |*sym| if (std.mem.eql(u8, o.symName(sym.*), name)) return sym;
    return error.NoSymbol;
}
