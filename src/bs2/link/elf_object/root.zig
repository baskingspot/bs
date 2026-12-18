//! ELF64 little-endian x86_64 Linux relocatables. Reader and all functions
//! borrow the caller's immutable bytes. One sorted RELA table per text section.
//! Either one section with ordered locals and globals or one per function.
//! E8 calls and E9 tail jumps (PLT32 or PC32, addend -4), PC32 data
//! references, relaxable GOT loads and absolute 32S/64 data addresses.
//! Sorted data patches are absolute addresses or PC32 offsets to local text.
//! ELF symbols do not describe C signatures. No allocation.

const std = @import("std");
const elf = std.elf;
const Elf = elf.Elf64;
const mem = std.mem;
const testing = std.testing;

pub const Function = struct {
    name: []const u8,
    aliases: []align(1) const Elf.Sym,
    code: []const u8,
    calls: Calls,
    private: bool,
    section: u16,
    comdat: bool,
    weak: bool,
};
pub const Call = struct {
    target: []const u8,
    /// First byte of the patch, relative to Function.code.
    offset: usize,
    /// Null for branches, SHN_UNDEF for symbolic addresses, otherwise a local section.
    section: ?u16,
    relax_mov: bool,
    /// An untyped symbol can name a function when taking its address.
    address: bool,
    /// Section offset for local data, signed displacement from an external symbol otherwise.
    target_offset: i64,
    trailing: u3,

    fn direct(target: []const u8, offset: usize) Call {
        return .{ .target = target, .offset = offset, .section = null, .relax_mov = false, .address = false, .target_offset = 0, .trailing = 0 };
    }
};

pub const Calls = struct {
    entries: []align(1) const Elf.Rela,
    symbols: []align(1) const Elf.Sym,
    strings: []const u8,
    base: u64,
    code: []const u8,

    pub const empty: Calls = .{ .entries = &.{}, .symbols = &.{}, .strings = &.{}, .base = 0, .code = &.{} };

    pub fn next(c: *Calls) ?Call {
        if (c.entries.len == 0) return null;
        const rel = c.entries[0];
        c.entries = c.entries[1..];
        const sym = c.symbols[rel.info.sym];
        const before = c.code[0 .. rel.offset - c.base];
        if (dataTarget(sym, before)) {
            const kind: elf.R_X86_64 = @fromBackingInt(rel.info.type);
            const trailing = if (absolute(kind)) 0 else immediateSize(before);
            const section = if (sym.info.type == .FUNC or replaceableData(sym)) elf.SHN_UNDEF else sym.shndx;
            return .{
                .target = if (section == elf.SHN_UNDEF) mem.sliceTo(c.strings[sym.name..], 0) else "",
                .offset = rel.offset - c.base,
                .section = section,
                .relax_mov = kind == .REX_GOTPCRELX or kind == .GOTPCREL,
                .address = takesAddress(kind, before),
                .target_offset = @intCast(dataOffset(sym, rel, trailing)),
                .trailing = trailing,
            };
        }
        return Call.direct(mem.sliceTo(c.strings[sym.name..], 0), rel.offset - c.base);
    }
};
pub const Error = error{ InvalidObject, UnsupportedObject, UnsupportedRelocation };

// Both instructions count from the end of disp32. Neither opcode can be
// a RIP-relative ModR/M byte, even when the symbol carries no type.
fn directBranch(before: []const u8) bool {
    const opcode = before[before.len - 1];
    return opcode == 0xe8 or opcode == 0xe9;
}

fn dataTarget(sym: Elf.Sym, before: []const u8) bool {
    if (directBranch(before)) return false;
    if (sym.info.type == .FUNC) return external(sym);
    if (sym.shndx == elf.SHN_UNDEF and sym.info.bind == .WEAK) return sym.info.type == .NOTYPE;
    if (sym.shndx == elf.SHN_UNDEF) return sym.info.bind == .GLOBAL and
        (sym.info.type == .NOTYPE or sym.info.type == .OBJECT);
    return definedDataTarget(sym);
}

fn external(sym: Elf.Sym) bool {
    return sym.info.bind == .GLOBAL or sym.info.bind == .WEAK;
}

// Even a reference from the defining object must follow the selected label.
pub fn replaceableData(sym: Elf.Sym) bool {
    return sym.info.type == .OBJECT and sym.shndx != elf.SHN_UNDEF and
        (sym.info.bind == .WEAK or sym.shndx == elf.SHN_COMMON);
}

fn definedDataTarget(sym: Elf.Sym) bool {
    return switch (sym.info.type) {
        .OBJECT => sym.info.bind == .LOCAL or external(sym),
        .SECTION, .NOTYPE => sym.info.bind == .LOCAL,
        else => false,
    };
}

// Stores, comparisons and PINSRW can have an immediate after disp32.
// ELF counts from the field; the CPU counts from the end of the immediate.
fn immediateSize(before: []const u8) u3 {
    const op = before.len - 2;
    return switch (before[op]) {
        0xc4 => if (op != 0 and before[op - 1] == 0x0f) 1 else 0,
        0xc6, 0x80, 0x83 => 1,
        0xc7, 0x81 => if (op != 0 and before[op - 1] == 0x66) 2 else 4,
        else => 0,
    };
}

fn absolute(kind: elf.R_X86_64) bool {
    return kind == .@"32S" or kind == .@"64";
}

fn takesAddress(kind: elf.R_X86_64, before: []const u8) bool {
    return absolute(kind) or kind == .GOTPCREL or kind == .REX_GOTPCRELX or before[before.len - 2] == 0x8d;
}

fn dataOffset(sym: Elf.Sym, rel: Elf.Rela, trailing: u3) i128 {
    const at = @as(i128, if (sym.info.type == .FUNC or replaceableData(sym)) 0 else sym.value) + rel.addend;
    return if (absolute(@fromBackingInt(rel.info.type))) at else at + 4 + trailing;
}

fn symbolTable(bytes: []const u8, sections: []align(1) const Elf.Shdr, sym: Elf.Shdr) Error!struct { []align(1) const Elf.Sym, []const u8 } {
    if (sym.entsize != @sizeOf(Elf.Sym) or sym.size == 0 or sym.size % @sizeOf(Elf.Sym) != 0 or
        sym.link >= sections.len) return error.InvalidObject;
    const str = sections[sym.link];
    if (str.type != .STRTAB) return error.InvalidObject;
    if (sym.flags.shf.COMPRESSED or str.flags.shf.COMPRESSED) return error.UnsupportedObject;
    const strings = try range(bytes, str.offset, str.size);
    if (strings.len == 0 or strings[0] != 0 or strings[strings.len - 1] != 0) return error.InvalidObject;
    const symbols = mem.bytesAsSlice(Elf.Sym, try range(bytes, sym.offset, sym.size));
    return .{ symbols, strings };
}

/// Archive indexing needs definitions, not the ability to relocate the code.
/// The arena owns the list; names borrow bytes.
pub fn exports(arena: mem.Allocator, bytes: []const u8) ![]const []const u8 {
    _, const sections = try Reader.headers(bytes);
    var names: std.ArrayList([]const u8) = .empty;
    var found = false;
    for (sections) |s| {
        if (s.type != .NOBITS) _ = try range(bytes, s.offset, s.size);
        if (s.type != .SYMTAB) continue;
        if (found) return error.InvalidObject;
        found = true;
        const symbols, const strings = try symbolTable(bytes, sections, s);
        for (symbols) |sym| {
            if (sym.name >= strings.len) return error.InvalidObject;
            if (sym.shndx >= sections.len and sym.shndx < elf.SHN_LORESERVE) return error.InvalidObject;
            if (sym.shndx == elf.SHN_UNDEF or sym.info.bind == .LOCAL) continue;
            if (sym.info.bind != .GLOBAL and sym.info.bind != .WEAK and sym.info.bind != elf.STB.GNU_UNIQUE) return error.UnsupportedObject;
            try names.append(arena, mem.sliceTo(strings[sym.name..], 0));
        }
    }
    return names.items;
}

pub const Reader = struct {
    bytes: []const u8,
    sections: []align(1) const Elf.Shdr,
    symbols: []align(1) const Elf.Sym,
    strings: []const u8,
    remaining: []align(1) const Elf.Sym,
    helpers: ?[]align(1) const Elf.Sym,
    split: bool,
    text_offsets: bool,
    adjacent_relas: bool,
    relocated: u32,
    relas: []align(1) const Elf.Rela,
    previous_end: u64,
    shstrndx: u16,

    fn headers(bytes: []const u8) Error!struct { *align(1) const Elf.Ehdr, []align(1) const Elf.Shdr } {
        if (!mem.startsWith(u8, bytes, elf.MAGIC)) return error.InvalidObject;
        if (bytes.len < @sizeOf(elf.Ident)) return error.InvalidObject;
        const id = mem.bytesAsValue(elf.Ident, bytes[0..@sizeOf(elf.Ident)]);
        if (id.class != .@"64" or id.data != .@"2LSB" or
            (id.osabi != .NONE and id.osabi != .GNU) or id.abiversion != 0) return error.UnsupportedObject;
        if (bytes.len < @sizeOf(Elf.Ehdr)) return error.InvalidObject;
        const h = mem.bytesAsValue(Elf.Ehdr, bytes[0..@sizeOf(Elf.Ehdr)]);
        if (h.type != .REL or h.machine != .X86_64 or h.flags.int != 0) return error.UnsupportedObject;
        if (id.version != 1 or h.version != 1 or h.ehsize != @sizeOf(Elf.Ehdr) or
            h.shentsize != @sizeOf(Elf.Shdr) or h.shoff < h.ehsize) return error.InvalidObject;
        if (h.shnum == 0) return error.UnsupportedObject; // Extended numbering.
        const sections = mem.bytesAsSlice(Elf.Shdr, try range(bytes, h.shoff, @as(usize, h.shnum) * @sizeOf(Elf.Shdr)));
        if (sections[0].type != .NULL) return error.InvalidObject;
        return .{ h, sections };
    }

    pub fn init(bytes: []const u8) Error!Reader {
        const h, const sections = try headers(bytes);
        var table: ?usize = null;
        var group: ?Elf.Shdr = null;
        var member: ?usize = null;
        var member_rela: ?usize = null;
        var text_count: usize = 0;
        var rela_count: usize = 0;
        var adjacent_relas = true;
        for (sections, 0..) |s, i| {
            if (s.type != .NOBITS) _ = try range(bytes, s.offset, s.size);
            // One COMDAT: its weak signature's text and optionally that
            // text's RELA table, in that order. Both follow the group.
            if (s.type == .GROUP) {
                if (group != null or @as(u64, @bitCast(s.flags)) != 0 or (s.size != 8 and s.size != 12) or s.entsize != 4)
                    return error.UnsupportedObject;
                const words = mem.bytesAsSlice(u32, bytes[s.offset..][0..s.size]);
                if (words[0] != elf.GRP_COMDAT or words[1] <= i or words[1] >= sections.len) return error.UnsupportedObject;
                group = s;
                member = words[1];
                if (words.len == 3) {
                    if (words[2] <= i or words[2] == words[1] or words[2] >= sections.len) return error.UnsupportedObject;
                    member_rela = words[2];
                }
            }
            if (i == member_rela) {
                if (s.type != .RELA or s.size == 0 or s.info != member or
                    @as(u64, @bitCast(s.flags)) != elf.SHF_GROUP | elf.SHF_INFO_LINK) return error.UnsupportedRelocation;
                // Fall through to the same validation and ownership checks as ordinary text.
            } else if (s.flags.shf.GROUP or i == member) {
                if (i != member or s.type != .PROGBITS or s.size == 0 or
                    @as(u64, @bitCast(s.flags)) != elf.SHF_ALLOC | elf.SHF_EXECINSTR | elf.SHF_GROUP) return error.UnsupportedObject;
                text_count += 1;
                continue;
            }
            if (s.size != 0 and s.flags.shf.ALLOC) {
                const flags: u64 = @bitCast(s.flags);
                if (try isData(bytes, sections, h.shstrndx, s)) {
                    if (s.addralign != 0 and !std.math.isPowerOfTwo(s.addralign)) return error.InvalidObject;
                    continue;
                }
                if (flags == elf.SHF_ALLOC and (s.type == elf.SHT.X86_64_UNWIND or
                    (s.type == .PROGBITS and mem.eql(u8, try sectionName(bytes, sections, h.shstrndx, s.name), ".eh_frame")))) continue;
                if (s.type != .PROGBITS or flags != (elf.SHF_ALLOC | elf.SHF_EXECINSTR))
                    return error.UnsupportedObject;
                text_count += 1;
            }
            switch (s.type) {
                .SYMTAB => {
                    if (table != null) return error.InvalidObject;
                    table = i;
                },
                .REL, .RELA, .RELR => {
                    // Debug and unwind relocations do not patch the code we copy.
                    if (s.info >= sections.len) return error.InvalidObject;
                    if (s.size == 0) continue;
                    if (s.info == 0) return error.UnsupportedRelocation;
                    const dest = sections[s.info];
                    if (dest.type == .GROUP or (dest.flags.shf.GROUP and i != member_rela)) return error.UnsupportedRelocation;
                    const data = try isData(bytes, sections, h.shstrndx, dest);
                    if (!data and !dest.flags.shf.EXECINSTR) continue;
                    if (s.type != .RELA or s.flags.shf.COMPRESSED or
                        s.entsize != @sizeOf(Elf.Rela) or s.size % @sizeOf(Elf.Rela) != 0)
                        return error.UnsupportedRelocation;
                    if (data) {
                        if (dest.type == .NOBITS) return error.UnsupportedRelocation;
                        continue;
                    }
                    if (!dest.flags.shf.ALLOC or dest.size == 0) return error.UnsupportedRelocation;
                    if (i != s.info + 1) adjacent_relas = false;
                    rela_count += 1;
                },
                // Unknown section formats with a target may also patch text.
                else => if (s.size != 0 and s.flags.shf.INFO_LINK) return error.UnsupportedRelocation,
            }
        }
        const index = table orelse return error.UnsupportedObject;
        const symbols, const strings = try symbolTable(bytes, sections, sections[index]);
        if (group) |g| {
            if (g.link != index or g.info == 0 or g.info >= symbols.len) return error.UnsupportedObject;
            const signature = symbols[g.info];
            if (signature.shndx != member or signature.info.type != .FUNC or signature.info.bind != .WEAK or
                @as(u8, @bitCast(signature.other)) != 0) return error.UnsupportedObject;
        }
        var reader: Reader = .{
            .bytes = bytes,
            .sections = sections,
            .symbols = symbols,
            .remaining = symbols,
            .helpers = null,
            .strings = strings,
            .split = text_count > 1 or group != null,
            .text_offsets = false,
            .adjacent_relas = adjacent_relas,
            .relocated = 0,
            .relas = &.{},
            .previous_end = 0,
            .shstrndx = h.shstrndx,
        };
        for (sections) |s| {
            if (s.type == .RELA and s.size != 0 and sections[s.info].flags.shf.EXECINSTR) {
                if (s.link != index) return error.InvalidObject;
                if (!reader.split) {
                    if (rela_count > 1) return error.UnsupportedRelocation;
                    reader.relocated = s.info;
                    reader.relas = mem.bytesAsSlice(Elf.Rela, bytes[s.offset..][0..s.size]);
                }
                continue;
            }
            const entries = try reader.dataRelas(s) orelse continue;
            if (s.link != index) return error.InvalidObject;
            const size = sections[s.info].size;
            var end: u64 = 0;
            for (entries) |rel| {
                const width: u64 = switch (rel.info.type) {
                    @backingInt(elf.R_X86_64.@"64") => 8,
                    @backingInt(elf.R_X86_64.PC32) => 4,
                    else => return error.UnsupportedRelocation,
                };
                if (rel.offset < end or rel.offset > size or size - rel.offset < width) return error.UnsupportedRelocation;
                end = rel.offset + width;
                if (rel.info.sym == 0 or rel.info.sym >= symbols.len) return error.InvalidObject;
                const target = symbols[rel.info.sym];
                if (width == 4) {
                    if (target.info.bind != .LOCAL or target.info.type != .SECTION or target.value != 0 or
                        target.shndx == elf.SHN_UNDEF or target.shndx >= sections.len) return error.UnsupportedRelocation;
                    const text = sections[target.shndx];
                    // A jump table adds the slot distance from the table base
                    // to the label offset. That distance is at most rel.offset.
                    if (!text.flags.shf.ALLOC or !text.flags.shf.EXECINSTR or text.flags.shf.GROUP or text.size == 0 or
                        rel.addend < 0 or rel.addend > std.math.maxInt(u32) or
                        @as(i128, rel.addend) - rel.offset >= text.size) return error.UnsupportedRelocation;
                    reader.text_offsets = true;
                    continue;
                }
                if (try reader.textPointer(rel, !sections[s.info].flags.shf.WRITE) != null) continue;
                if (target.shndx == elf.SHN_UNDEF or target.info.type == .FUNC or replaceableData(target)) {
                    if (!external(target)) return error.UnsupportedRelocation;
                    switch (target.info.type) {
                        .FUNC => if (rel.addend != 0) return error.UnsupportedRelocation,
                        .OBJECT => if (target.shndx == elf.SHN_UNDEF and target.info.bind == .WEAK) return error.UnsupportedRelocation,
                        .NOTYPE => {},
                        else => return error.UnsupportedRelocation,
                    }
                    if (target.name >= strings.len or strings[target.name] == 0 or
                        (target.shndx == elf.SHN_UNDEF and target.value != 0)) return error.InvalidObject;
                } else {
                    if (!definedDataTarget(target)) return error.UnsupportedRelocation;
                    const section = try reader.dataSection(target);
                    const at = @as(i128, target.value) + rel.addend;
                    if (at < 0 or at > section.size or at > std.math.maxInt(u32)) return error.UnsupportedRelocation;
                }
            }
        }
        if (reader.split) {
            try reader.checkSplit(text_count, rela_count);
            return reader;
        }
        // Section-relative labels and aligned bs2 line programs include
        // padding between functions even when there are no local helpers.
        if (reader.text_offsets or (sections.len > 1 and sections[1].addralign > 1 and try reader.bs2Lines() != null)) reader.helpers = &.{};
        for (symbols, 0..) |fun, i| {
            if (fun.info.type == .FUNC and fun.info.bind == .LOCAL and fun.shndx != elf.SHN_UNDEF) {
                reader.helpers = symbols[i..];
                break;
            }
        }
        if (rela_count != 0 or reader.helpers != null) {
            // Reject orphan patches even when a consumer stops at its first match.
            var check = reader;
            while (try check.next()) |_| {}
            if (reader.text_offsets and check.previous_end == 0) return error.UnsupportedRelocation;
        }
        return reader;
    }

    // Every nonempty text section must have one owner. Count consumed tables
    // separately so even a duplicate or orphan table fails before iteration.
    fn checkSplit(r: Reader, text_count: usize, rela_count: usize) Error!void {
        var check = r;
        var seen: std.bit_set.Static(65536) = .empty;
        var functions: usize = 0;
        var tables: usize = 0;
        while (try check.next()) |f| {
            if (seen.isSet(f.section)) return error.UnsupportedObject;
            seen.set(f.section);
            functions += 1;
            if (f.calls.entries.len != 0) tables += 1;
        }
        if (tables != rela_count) return error.UnsupportedRelocation;
        if (functions != text_count) return error.UnsupportedObject;
    }

    /// Global entries and an optional private span before the first global per section.
    /// With helpers, concatenate the spans in order without padding.
    /// Failure ends iteration without invalidating earlier slices.
    pub fn next(r: *Reader) Error!?Function {
        errdefer {
            r.remaining = &.{};
            r.relas = &.{};
            r.helpers = null;
        }
        while (r.remaining.len != 0) {
            const sym = r.remaining[0];
            r.remaining = r.remaining[1..];
            if (sym.shndx == elf.SHN_COMMON and (sym.info.type != .OBJECT or sym.info.bind != .GLOBAL)) return error.UnsupportedObject;
            if (sym.info.type != .FUNC or sym.shndx == elf.SHN_UNDEF) continue;
            const private = sym.info.bind == .LOCAL;
            if (private and !r.split) {
                // Only a leading helper needs its own span. All later helpers
                // travel with the preceding entry, even across padding.
                if (sym.value != 0 or r.helpers.?.len != r.remaining.len + 1) continue;
                r.helpers = r.remaining;
            } else if (!private and !external(sym)) {
                if (r.split or r.helpers != null) return error.UnsupportedObject;
                continue;
            }
            if (sym.shndx >= elf.SHN_LORESERVE or sym.size == 0) return error.UnsupportedObject;
            if (sym.shndx >= r.sections.len or sym.name >= r.strings.len) return error.InvalidObject;
            const name = mem.sliceTo(r.strings[sym.name..], 0);
            if (name.len == 0) return error.InvalidObject;
            const s = r.sections[sym.shndx];
            if (s.type != .PROGBITS or !s.flags.shf.ALLOC or !s.flags.shf.EXECINSTR or
                s.flags.shf.COMPRESSED) return error.UnsupportedObject;
            const text = try range(r.bytes, s.offset, s.size);
            var code = try range(text, sym.value, sym.size);
            // Consecutive strong definitions of the exact same function
            // share one span, including its relocations and line records.
            const rest = r.remaining;
            if (sym.info.bind == .GLOBAL and !s.flags.shf.GROUP) {
                for (rest) |alias| {
                    if (alias.info.type != .FUNC or alias.info.bind != .GLOBAL or alias.shndx != sym.shndx or
                        alias.value != sym.value or alias.size != sym.size) break;
                    if (alias.name >= r.strings.len or r.strings[alias.name] == 0) return error.InvalidObject;
                    if (@as(u8, @bitCast(alias.other)) != 0 or @as(u8, @bitCast(sym.other)) != 0) return error.UnsupportedObject;
                    r.remaining = r.remaining[1..];
                }
            }
            const aliases = rest[0 .. rest.len - r.remaining.len];
            if (r.split) {
                if (sym.value != 0 or sym.size != text.len) return error.UnsupportedObject;
                r.previous_end = 0;
                // GCC and clang normally put each table immediately after its text.
                const after = r.sections[sym.shndx + 1 ..];
                const candidates = if (r.adjacent_relas) after[0..@min(1, after.len)] else r.sections;
                for (candidates) |table| {
                    if (table.type != .RELA or table.size == 0 or table.info != sym.shndx) continue;
                    r.relas = mem.bytesAsSlice(Elf.Rela, r.bytes[table.offset..][0..table.size]);
                    break;
                }
            }
            const entries = r.relas;
            if (r.helpers != null) {
                code = try r.takeSpan(sym, text);
            } else if (r.split or sym.shndx == r.relocated) try r.takeCalls(sym, text, sym.value);
            if (r.split and r.relas.len != 0) return error.UnsupportedRelocation;
            const calls: Calls = if (entries.len == r.relas.len) .empty else .{
                .entries = entries[0 .. entries.len - r.relas.len],
                .symbols = r.symbols,
                .strings = r.strings,
                .base = sym.value,
                .code = code,
            };
            return .{ .name = name, .aliases = aliases, .code = code, .calls = calls, .private = private, .section = sym.shndx, .comdat = s.flags.shf.GROUP, .weak = sym.info.bind == .WEAK };
        }
        if (r.helpers) |locals| if (locals.len != 0) return error.UnsupportedObject;
        if (r.relas.len != 0) return error.UnsupportedRelocation;
        return null;
    }

    /// elf_relocatable emits one line sequence starting at .text+0. Recognize
    /// its section symbols and shared string table, leaving foreign DWARF alone.
    pub fn bs2Lines(r: *const Reader) Error!?struct { bytes: []const u8, address: u64 } {
        // Optional .rela.rodata and .rela.data follow the fixed DWARF sections.
        if (r.sections.len < 14 or r.sections.len > 16 or r.shstrndx != 5 or r.symbols.len < 4 or
            r.sections[4].type != .SYMTAB or r.sections[4].link != r.shstrndx or
            r.split or !r.sections[1].flags.shf.EXECINSTR) return null;
        for (r.sections[14..]) |s| {
            if (s.type != .RELA or (s.info != 2 and s.info != 7)) return null;
        }
        for (r.symbols[1..4], [_]u16{ 1, 9, 11 }) |sym, index| {
            if (sym.info.type != .SECTION or sym.info.bind != .LOCAL or sym.shndx != index or sym.value != 0) return null;
        }
        const lines = r.sections[11];
        const rel = r.sections[13];
        if (lines.name >= r.strings.len or !mem.eql(u8, mem.sliceTo(r.strings[lines.name..], 0), ".debug_line")) return null;
        if (lines.type != .PROGBITS or lines.flags.shf.ALLOC or lines.flags.shf.COMPRESSED or
            rel.type != .RELA or rel.info != 11 or rel.link != 4 or rel.size != @sizeOf(Elf.Rela)) return error.InvalidObject;
        const patch = mem.bytesAsValue(Elf.Rela, r.bytes[rel.offset..][0..@sizeOf(Elf.Rela)]);
        if (patch.info.sym != 1 or patch.info.type != @backingInt(elf.R_X86_64.@"64") or patch.addend != 0) return error.InvalidObject;
        return .{ .bytes = r.bytes[lines.offset..][0..lines.size], .address = patch.offset };
    }

    /// Pass a section header from this reader. init validates every returned field.
    pub fn dataRelas(r: *const Reader, s: Elf.Shdr) Error!?[]align(1) const Elf.Rela {
        if (s.type != .RELA or s.size == 0 or !try isData(r.bytes, r.sections, r.shstrndx, r.sections[s.info])) return null;
        return mem.bytesAsSlice(Elf.Rela, r.bytes[s.offset..][0..s.size]);
    }

    /// Read-only switch tables name labels inside functions via SECTION+A.
    /// Calls and FUNC references still require an exact helper entry.
    pub fn textPointer(r: *const Reader, rel: Elf.Rela, allow_labels: bool) Error!?struct { owner: Elf.Sym, offset: u32 } {
        const sym = r.symbols[rel.info.sym];
        if (sym.info.bind != .LOCAL or sym.shndx == elf.SHN_UNDEF) return null;
        const at: u64 = switch (sym.info.type) {
            .FUNC => if (rel.addend == 0) sym.value else return error.UnsupportedRelocation,
            .SECTION => blk: {
                if (sym.shndx >= r.sections.len or !r.sections[sym.shndx].flags.shf.EXECINSTR) return null;
                if (sym.value != 0 or rel.addend < 0) return error.UnsupportedRelocation;
                break :blk @intCast(rel.addend);
            },
            else => return null,
        };
        var found = sym.info.type == .FUNC;
        var owner: ?Elf.Sym = null;
        for (r.symbols) |f| {
            if (f.shndx != sym.shndx or f.info.type != .FUNC or f.value > at) continue;
            if (allow_labels and sym.info.type == .SECTION and at - f.value < f.size) {
                if (external(f)) return .{
                    .owner = f,
                    .offset = std.math.cast(u32, at - f.value) orelse return error.UnsupportedRelocation,
                };
                if (f.info.bind == .LOCAL) found = true;
            }
            if (f.info.bind == .LOCAL and f.value == at) found = true;
            if (external(f) or (f.info.bind == .LOCAL and f.value == 0 and owner == null)) owner = f;
        }
        const span = owner orelse return error.UnsupportedRelocation;
        if (!found or at - span.value > std.math.maxInt(u32)) return error.UnsupportedRelocation;
        return .{ .owner = span, .offset = @intCast(at - span.value) };
    }

    pub fn dataName(r: *const Reader, sym: Elf.Sym) Error!?[]const u8 {
        if (sym.info.type != .OBJECT or sym.shndx == elf.SHN_UNDEF) return null;
        // Never turn an unsupported definition into a null optional reference.
        if (!external(sym)) return null;
        if (replaceableData(sym) and @as(u8, @bitCast(sym.other)) != 0) return error.UnsupportedObject;
        if (sym.name >= r.strings.len or r.strings[sym.name] == 0) return error.InvalidObject;
        if (sym.shndx == elf.SHN_COMMON) {
            // st_value is the requested alignment, not a section offset.
            if (sym.size == 0) return error.UnsupportedObject;
            if (sym.value == 0 or !std.math.isPowerOfTwo(sym.value)) return error.InvalidObject;
        } else {
            if (sym.shndx >= elf.SHN_LORESERVE) return error.UnsupportedObject;
            _ = try r.dataSection(sym);
        }
        return mem.sliceTo(r.strings[sym.name..], 0);
    }

    fn dataSection(r: *const Reader, sym: Elf.Sym) Error!Elf.Shdr {
        if (sym.shndx >= elf.SHN_LORESERVE) return error.UnsupportedRelocation;
        if (sym.shndx >= r.sections.len) return error.InvalidObject;
        const s = r.sections[sym.shndx];
        if (s.size == 0 or !try isData(r.bytes, r.sections, r.shstrndx, s)) return error.UnsupportedRelocation;
        if (sym.value > s.size or sym.size > s.size - sym.value) return error.InvalidObject;
        return s;
    }

    // clang resolves calls to static functions in the assembler. Merge the two
    // symbol streams to keep their distances and validate patches per function.
    fn takeSpan(r: *Reader, sym: Elf.Sym, text: []const u8) Error![]const u8 {
        if (sym.value != r.previous_end) return error.UnsupportedObject;
        if (r.relocated != 0 and r.relocated != sym.shndx) return error.UnsupportedRelocation;
        const limit = for (r.remaining) |next_sym| {
            if (next_sym.info.type != .FUNC or next_sym.shndx == elf.SHN_UNDEF or !external(next_sym)) continue;
            if (next_sym.shndx != sym.shndx) return error.UnsupportedObject;
            break next_sym.value;
        } else text.len;
        if (limit < sym.value + sym.size or limit > text.len) return error.UnsupportedObject;
        try r.takeCalls(sym, text, sym.value);
        const locals = &r.helpers.?;
        while (locals.len != 0) : (locals.* = locals.*[1..]) {
            const local = locals.*[0];
            if (local.info.type != .FUNC or local.info.bind != .LOCAL or local.shndx == elf.SHN_UNDEF) continue;
            if (local.shndx != sym.shndx or local.size == 0 or local.value < r.previous_end) return error.UnsupportedObject;
            if (local.value >= limit) break;
            if (local.size > limit - local.value) return error.UnsupportedObject;
            try r.takeCalls(local, text, sym.value);
        }
        r.previous_end = limit;
        return text[sym.value..limit];
    }

    fn takeCalls(r: *Reader, sym: Elf.Sym, text: []const u8, base: u64) Error!void {
        if (sym.value < r.previous_end) return error.UnsupportedRelocation;
        r.previous_end = sym.value + sym.size;
        var end = sym.value;
        for (r.relas) |rel| {
            if (rel.offset >= r.previous_end) break;
            const kind: elf.R_X86_64 = @fromBackingInt(rel.info.type);
            const width: u64 = if (kind == .@"64") 8 else 4;
            if (rel.offset <= end or r.previous_end - rel.offset < width) return error.UnsupportedRelocation;
            const got = kind == .REX_GOTPCRELX or kind == .GOTPCREL;
            if (kind != .PLT32 and kind != .PC32 and !got and !absolute(kind)) return error.UnsupportedRelocation;
            if (rel.info.sym == 0 or rel.info.sym >= r.symbols.len) return error.InvalidObject;
            const target = r.symbols[rel.info.sym];
            const gap = rel.offset - end;
            end = rel.offset + width;
            r.relas = r.relas[1..];
            const before = text[base..rel.offset];
            if (dataTarget(target, before)) {
                // RIP-relative ModR/M: mod=00, r/m=101, any register.
                if (!absolute(kind) and (gap < 2 or before[before.len - 1] & 0xc7 != 0x05 or kind == .PLT32)) return error.UnsupportedRelocation;
                // Only movq name@GOTPCREL(%rip), reg can become a direct lea.
                if (got and (gap < 3 or before[before.len - 3] & 0xfb != 0x48 or
                    before[before.len - 2] != 0x8b or rel.addend != -4)) return error.UnsupportedRelocation;
                const trailing = if (absolute(kind)) 0 else immediateSize(before);
                // A padding byte before a helper cannot be an operand-size prefix.
                if (trailing == 2 and rel.offset - sym.value == 2) return error.UnsupportedRelocation;
                if (trailing > r.previous_end - end) return error.UnsupportedRelocation;
                end += trailing;
                const at = dataOffset(target, rel, trailing);
                if (at > std.math.maxInt(u32)) return error.UnsupportedRelocation;
                if (target.info.type == .FUNC and (at != 0 or !takesAddress(kind, before))) return error.UnsupportedRelocation;
                if (target.shndx == elf.SHN_UNDEF or replaceableData(target)) {
                    if (target.name >= r.strings.len or r.strings[target.name] == 0 or
                        (target.shndx == elf.SHN_UNDEF and target.value != 0)) return error.InvalidObject;
                } else if (target.info.type != .FUNC and (at < 0 or at >= (try r.dataSection(target)).size)) return error.UnsupportedRelocation;
                continue;
            }
            // A private callback's RIP-relative LEA uses the same displacement
            // as a direct branch. Keep it local even if another object names it.
            const local_lea = target.info.bind == .LOCAL and target.info.type == .FUNC and kind == .PC32 and
                gap >= 2 and before[before.len - 2] == 0x8d and before[before.len - 1] & 0xc7 == 0x05;
            if (got or absolute(kind) or (!directBranch(before) and !local_lea) or rel.addend != -4) return error.UnsupportedRelocation;
            // zig cc emits PLT32 even for calls within the translation unit.
            // init walks every definition, including forward call targets.
            if (target.info.bind == .LOCAL) {
                if (r.split) {
                    // GCC uses PC32 and clang PLT32 against the helper's section.
                    var pointer = rel;
                    pointer.addend = 0;
                    _ = try r.textPointer(pointer, false) orelse return error.UnsupportedRelocation;
                    if (target.name >= r.strings.len) return error.InvalidObject;
                    continue;
                }
                if (kind != .PC32 or target.info.type != .FUNC or target.shndx != sym.shndx or
                    std.math.cast(i32, @as(i128, target.value) - end) == null) return error.UnsupportedRelocation;
            } else if (!external(target)) return error.UnsupportedRelocation;
            switch (target.info.type) {
                .FUNC => {},
                .NOTYPE => if (target.shndx != elf.SHN_UNDEF) return error.UnsupportedRelocation,
                else => return error.UnsupportedRelocation,
            }
            if (target.name >= r.strings.len or r.strings[target.name] == 0) return error.InvalidObject;
        }
    }
};

fn isData(bytes: []const u8, sections: []align(1) const Elf.Shdr, index: u16, s: Elf.Shdr) Error!bool {
    const flags: u64 = @bitCast(s.flags);
    if (flags == elf.SHF_ALLOC | elf.SHF_WRITE) {
        const name = try sectionName(bytes, sections, index, s.name);
        return switch (s.type) {
            .PROGBITS => mem.eql(u8, name, ".data") or mem.startsWith(u8, name, ".data."),
            // zig cc also emits a COMMON section alongside SHN_COMMON symbols.
            .NOBITS => mem.eql(u8, name, ".bss") or mem.startsWith(u8, name, ".bss.") or mem.eql(u8, name, "COMMON"),
            else => false,
        };
    }
    if (s.type != .PROGBITS or flags & ~@as(u64, elf.SHF_MERGE | elf.SHF_STRINGS) != elf.SHF_ALLOC) return false;
    const name = try sectionName(bytes, sections, index, s.name);
    return mem.eql(u8, name, ".rodata") or mem.startsWith(u8, name, ".rodata.");
}

fn sectionName(bytes: []const u8, sections: []align(1) const Elf.Shdr, index: u16, name: u32) Error![]const u8 {
    if (index == 0) return "";
    if (index >= sections.len) return error.InvalidObject;
    const s = sections[index];
    if (s.type != .STRTAB or s.flags.shf.COMPRESSED or name >= s.size) return error.InvalidObject;
    const names = try range(bytes, s.offset, s.size);
    if (names[names.len - 1] != 0) return error.InvalidObject;
    return mem.sliceTo(names[name..], 0);
}

fn range(bytes: []const u8, offset: u64, size: u64) Error![]const u8 {
    if (offset > bytes.len or size > bytes.len - offset) return error.InvalidObject;
    return bytes[offset..][0..size];
}

// Fixed ELF wire offsets, independent of the reader's struct layout.
fn fixture() [560]u8 {
    var b: [560]u8 = @splat(0);
    @memcpy(b[0..7], "\x7fELF\x02\x01\x01");
    b[16] = 1;
    b[18] = 62;
    b[20] = 1;
    mem.writeInt(u64, b[40..48], 240, .little);
    b[52] = 64;
    b[58] = 64;
    b[60] = 5;
    @memcpy(b[64..70], "\x90\xc3\xcc\x31\xc0\xc3");
    @memcpy(b[70..80], "\x00one\x00two\x00\x00");
    // Null, local section, global data, undefined function, two definitions.
    for ([_]u8{ 3, 0x11, 0x12, 0x12, 0x12 }, 0..) |info, i| {
        const at = 104 + i * 24;
        b[at] = if (i == 4) 5 else 1;
        b[at + 4] = info;
        b[at + 6] = if (i == 2) 0 else 1;
        b[at + 8] = if (i == 4) 3 else 0;
        b[at + 16] = if (i == 4) 3 else 2;
    }
    // Text, strings, symbols, non-executable metadata.
    b[308] = 1;
    b[312] = 6;
    b[328] = 64;
    b[336] = 6;
    b[372] = 3;
    b[392] = 70;
    b[400] = 10;
    b[436] = 2;
    b[456] = 80;
    b[464] = 144;
    b[472] = 2;
    b[476] = 2;
    b[488] = 24;
    b[500] = 1;
    b[520] = 224;
    b[528] = 16;
    return b;
}

test "borrow exact symbol extents, excluding padding and non-definitions" {
    const b = fixture();
    var r = try Reader.init(&b);
    const first = (try r.next()).?;
    const second = (try r.next()).?;
    try testing.expectEqual(null, try r.next());
    try testing.expectEqualDeep(Function{ .name = "one", .aliases = &.{}, .code = "\x90\xc3", .calls = .empty, .private = false, .section = 1, .comdat = false, .weak = false }, first);
    try testing.expectEqualDeep(Function{ .name = "two", .aliases = &.{}, .code = "\x31\xc0\xc3", .calls = .empty, .private = false, .section = 1, .comdat = false, .weak = false }, second);
    try testing.expect(second.code.ptr == b[67..].ptr);
    try testing.expect(first.name.ptr == b[71..].ptr);
}

test "reject truncations, bad links and overflowing offsets" {
    var b = fixture();
    for (0..b.len) |n| try testing.expectError(error.InvalidObject, Reader.init(b[0..n]));
    for ([_]usize{ 47, 335, 407, 472, 488, 79 }) |i| {
        b = fixture();
        b[i] = 255;
        try testing.expectError(error.InvalidObject, Reader.init(&b));
    }
}

test "bad second symbol ends iteration, including a one-byte section overrun" {
    for ([_]usize{ 200, 206, 215, 216, 223 }) |i| {
        var b = fixture();
        b[i] = if (i == 216) 4 else 255;
        var r = try Reader.init(&b);
        _ = try r.next();
        try testing.expectError(error.InvalidObject, r.next());
        try testing.expectEqual(null, try r.next());
    }
}

test "reject other targets and unsupported code relocations, allow metadata relocations" {
    for ([_]usize{ 4, 5, 7, 8, 16, 18, 48 }) |i| {
        var b = fixture();
        b[i] = 9;
        try testing.expectError(error.UnsupportedObject, Reader.init(&b));
    }
    var b = fixture();
    b[500] = 9; // SHT_REL
    b[536] = 3;
    b[540] = 2;
    b[552] = 16;
    _ = try Reader.init(&b);
    b[540] = 1;
    try testing.expectError(error.UnsupportedRelocation, Reader.init(&b));
    b[500] = 4; // SHT_RELA
    try testing.expectError(error.UnsupportedRelocation, Reader.init(&b));
}

fn callFixture() [637]u8 {
    var b = fixture() ++ @as([77]u8, @splat(0));
    mem.writeInt(u64, b[328..336], 560, .little);
    b[336] = 16;
    @memcpy(b[560..576], "\x90\xc3\xcc\x55\xe8\x00\x00\x00\x00\xe8\x00\x00\x00\x00\x5d\xc3");
    b[216] = 13; // second function starts at 3
    mem.writeInt(u64, b[392..400], 624, .little);
    b[400] = 13;
    @memcpy(b[624..], "\x00one\x00two\x00ext\x00");
    b[152] = 9;
    b[168] = 0;
    b[500] = 4;
    mem.writeInt(u64, b[520..528], 576, .little);
    b[528] = 48;
    b[536] = 3;
    b[540] = 1;
    b[552] = 24;
    for ([_]usize{ 576, 600 }, 0..) |at, i| {
        b[at] = if (i == 0) 5 else 10;
        b[at + 8] = if (i == 0) 4 else 2;
        b[at + 12] = 3;
        mem.writeInt(i64, b[at + 16 ..][0..8], -4, .little);
    }
    return b;
}

test "PLT32 and PC32 calls and tail jumps borrow undefined FUNC or NOTYPE targets" {
    for ([_]u8{ 0x12, 0x10 }) |info| for ([_]u8{ 0xe8, 0xe9 }) |opcode| {
        var b = callFixture();
        b[564] = opcode;
        b[569] = opcode;
        b[156] = info;
        var reader = try Reader.init(&b);
        var leaf = (try reader.next()).?;
        var caller = (try reader.next()).?;
        try testing.expectEqual(null, try reader.next());
        try testing.expectEqual(null, leaf.calls.next());
        for ([_]usize{ 2, 7 }) |offset| {
            const call = caller.calls.next().?;
            try testing.expectEqualDeep(Call.direct("ext", offset), call);
            try testing.expect(call.target.ptr == b[633..].ptr);
        }
        try testing.expectEqual(null, caller.calls.next());
    };
}

test "zig cc calls a global definition and an external declaration from one function" {
    var b = callFixture();
    b[588] = 4;
    b[156] = 0x10;
    var r = try Reader.init(&b);
    _ = try r.next();
    var caller = (try r.next()).?;
    try testing.expectEqualDeep(Call.direct("one", 2), caller.calls.next().?);
    try testing.expectEqualDeep(Call.direct("ext", 7), caller.calls.next().?);
    try testing.expectEqual(null, caller.calls.next());
    b[180] = 0x10; // A defined NOTYPE symbol would not produce a function.
    try testing.expectError(error.UnsupportedRelocation, Reader.init(&b));
}

test "local symbol before globals preserves both sides of a section-local call" {
    var b = callFixture();
    b[528] = 0; // no relocations
    b[108] = 2; // local helper at 9, before both globals in the symbol table
    b[112] = 9;
    b[120] = 1;
    b[192] = 6;
    b[208] = 11;
    b[216] = 5;
    @memcpy(b[560..576], "\xe8\x04\x00\x00\x00\xc3\x90\x90\x90\xc3\x90\xe8\xf9\xff\xff\xff");
    var r = try Reader.init(&b);
    const first = (try r.next()).?;
    const second = (try r.next()).?;
    try testing.expectEqualStrings("one", first.name);
    try testing.expectEqualStrings("two", second.name);
    try testing.expectEqualSlices(u8, b[560..571], first.code);
    try testing.expectEqualSlices(u8, b[571..576], second.code);
    try testing.expectEqual(null, try r.next());
    b[112] = 5; // overlapping the caller
    try testing.expectError(error.UnsupportedObject, Reader.init(&b));
}

test "a leading helper must not overlap the first global entry" {
    var b = fixture();
    b[108] = 2;
    b[182] = 0;
    var reader = try Reader.init(&b);
    try testing.expect((try reader.next()).?.private);
    try testing.expect(!(try reader.next()).?.private);
    b[120] = 4;
    try testing.expectError(error.UnsupportedObject, Reader.init(&b));
}

test "reject malformed call tables, unsupported targets and unowned patches" {
    for ([_]usize{ 536, 540, 588, 152 }) |i| {
        var b = callFixture();
        b[i] = 255;
        try testing.expectError(error.InvalidObject, Reader.init(&b));
    }
    for ([_][2]u16{
        .{ 552, 16 }, .{ 528, 47 }, .{ 505, 8 }, // entry size, truncation, compression
        .{ 584, 1 }, .{ 592, 0 }, .{ 564, 0xeb }, // type, addend, short jump
        .{ 156, 0x32 }, .{ 156, 0x11 }, .{ 156, 2 }, // reserved, data, local
        .{ 576, 3 }, .{ 576, 2 }, .{ 600, 5 }, // missing opcode, padding, duplicate
        .{ 216, 10 }, .{ 600, 16 }, .{ 607, 255 }, // overrun, orphan, huge offset
    }) |change| {
        var b = callFixture();
        b[change[0]] = @intCast(change[1]);
        try testing.expectError(error.UnsupportedRelocation, Reader.init(&b));
    }
}

test "common storage needs a nonempty global object and power-of-two alignment" {
    var common = fixture();
    mem.writeInt(u16, common[134..136], elf.SHN_COMMON, .little);
    for ([_]u8{ 0, 3, 64 }) |alignment| {
        common[136] = alignment;
        const r = try Reader.init(&common);
        const name = r.dataName(r.symbols[2]);
        if (alignment == 64) try testing.expectEqualStrings("one", (try name).?) else try testing.expectError(error.InvalidObject, name);
    }
    common[144] = 0;
    const empty = try Reader.init(&common);
    try testing.expectError(error.UnsupportedObject, empty.dataName(empty.symbols[2]));
    for ([_]u8{ 1, 0x21, 0x12 }) |info| {
        common[132] = info;
        var r = try Reader.init(&common);
        try testing.expectError(error.UnsupportedObject, r.next());
    }
}

test "nonempty allocated data, including NOBITS, cannot be discarded" {
    for ([_]u8{ 1, 8 }) |kind| {
        var b = fixture();
        b[500] = kind;
        b[504] = 2;
        try testing.expectError(error.UnsupportedObject, Reader.init(&b));
        b[528] = 0;
        _ = try Reader.init(&b);
    }
}
