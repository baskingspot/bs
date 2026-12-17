//! ELF64 little-endian x86_64 Linux relocatables. Reader and all functions
//! borrow the caller's immutable bytes. One sorted text RELA table, with
//! global functions in address order in that section. E8 rel32 calls
//! (PLT32 or PC32, addend -4), PC32 data references and relaxable GOT loads.
//! ELF symbols do not describe C signatures. No allocation.

const std = @import("std");
const elf = std.elf;
const Elf = elf.Elf64;
const mem = std.mem;
const testing = std.testing;

pub const Function = struct { name: []const u8, code: []const u8, calls: Calls };
pub const Call = struct {
    target: []const u8,
    /// First byte of the rel32 displacement, relative to Function.code.
    offset: usize,
    /// Null for calls, SHN_UNDEF for external data, otherwise a local section.
    section: ?u16 = null,
    relax_mov: bool = false,
    /// Section offset for local data, signed displacement from an external symbol otherwise.
    target_offset: i64 = 0,
    trailing: u3 = 0,
};

pub const Calls = struct {
    entries: []align(1) const Elf.Rela,
    symbols: []align(1) const Elf.Sym,
    strings: []const u8,
    base: u64,
    code: []const u8 = &.{},

    pub const empty: Calls = .{ .entries = &.{}, .symbols = &.{}, .strings = &.{}, .base = 0 };

    pub fn next(c: *Calls) ?Call {
        if (c.entries.len == 0) return null;
        const rel = c.entries[0];
        c.entries = c.entries[1..];
        const sym = c.symbols[rel.info.sym];
        const before = c.code[0 .. rel.offset - c.base];
        if (dataTarget(sym, before)) {
            const trailing = immediateSize(before);
            return .{
                .target = if (sym.shndx == elf.SHN_UNDEF) mem.sliceTo(c.strings[sym.name..], 0) else "",
                .offset = rel.offset - c.base,
                .section = sym.shndx,
                .relax_mov = rel.info.type != @backingInt(elf.R_X86_64.PC32),
                .target_offset = @intCast(dataOffset(sym, rel, trailing)),
                .trailing = trailing,
            };
        }
        return .{ .target = mem.sliceTo(c.strings[sym.name..], 0), .offset = rel.offset - c.base };
    }
};
pub const Error = error{ InvalidObject, UnsupportedObject, UnsupportedRelocation };

fn dataTarget(sym: Elf.Sym, before: []const u8) bool {
    // Undefined C names are usually NOTYPE. E8 is never a RIP ModR/M.
    if (sym.shndx == elf.SHN_UNDEF) return sym.info.bind == .GLOBAL and
        (sym.info.type == .NOTYPE or sym.info.type == .OBJECT) and before[before.len - 1] != 0xe8;
    return switch (sym.info.type) {
        .OBJECT => sym.info.bind == .LOCAL or sym.info.bind == .GLOBAL,
        .SECTION, .NOTYPE => sym.info.bind == .LOCAL,
        else => false,
    };
}

// Debug C stores and comparisons can have an immediate after disp32.
// ELF counts from the field; the CPU counts from the end of the immediate.
fn immediateSize(before: []const u8) u3 {
    const op = before.len - 2;
    return switch (before[op]) {
        0xc6, 0x80, 0x83 => 1,
        0xc7, 0x81 => if (op != 0 and before[op - 1] == 0x66) 2 else 4,
        else => 0,
    };
}

fn dataOffset(sym: Elf.Sym, rel: Elf.Rela, trailing: u3) i128 {
    return @as(i128, sym.value) + rel.addend + 4 + trailing;
}

pub const Reader = struct {
    bytes: []const u8,
    sections: []align(1) const Elf.Shdr,
    symbols: []align(1) const Elf.Sym,
    strings: []const u8,
    remaining: []align(1) const Elf.Sym,
    relocated: u32,
    relas: []align(1) const Elf.Rela,
    previous_end: u64,
    shstrndx: u16,

    pub fn init(bytes: []const u8) Error!Reader {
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
        var table: ?usize = null;
        var rela: ?Elf.Shdr = null;
        for (sections, 0..) |s, i| {
            if (s.type != .NOBITS) _ = try range(bytes, s.offset, s.size);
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
                    if (try isData(bytes, sections, h.shstrndx, sections[s.info])) return error.UnsupportedRelocation;
                    if (!sections[s.info].flags.shf.EXECINSTR) continue;
                    if (s.type != .RELA or rela != null or s.flags.shf.COMPRESSED or s.flags.shf.GROUP or
                        s.entsize != @sizeOf(Elf.Rela) or s.size % @sizeOf(Elf.Rela) != 0)
                        return error.UnsupportedRelocation;
                    rela = s;
                },
                // Unknown section formats with a target may also patch text.
                else => if (s.size != 0 and s.flags.shf.INFO_LINK) return error.UnsupportedRelocation,
            }
        }
        const index = table orelse return error.UnsupportedObject;
        const sym = sections[index];
        if (sym.entsize != @sizeOf(Elf.Sym) or sym.size == 0 or sym.size % @sizeOf(Elf.Sym) != 0 or
            sym.link >= sections.len) return error.InvalidObject;
        const str = sections[sym.link];
        if (str.type != .STRTAB) return error.InvalidObject;
        if (sym.flags.shf.COMPRESSED or str.flags.shf.COMPRESSED) return error.UnsupportedObject;
        const strings = try range(bytes, str.offset, str.size);
        if (strings.len == 0 or strings[0] != 0 or strings[strings.len - 1] != 0) return error.InvalidObject;
        const symbols = mem.bytesAsSlice(Elf.Sym, try range(bytes, sym.offset, sym.size));
        var reader: Reader = .{
            .bytes = bytes,
            .sections = sections,
            .symbols = symbols,
            .remaining = symbols,
            .strings = strings,
            .relocated = 0,
            .relas = &.{},
            .previous_end = 0,
            .shstrndx = h.shstrndx,
        };
        if (rela) |s| {
            if (s.link != index) return error.InvalidObject;
            reader.relocated = s.info;
            reader.relas = mem.bytesAsSlice(Elf.Rela, try range(bytes, s.offset, s.size));
            // Reject orphan patches even when a consumer stops at its first match.
            var check = reader;
            while (try check.next()) |_| {}
        }
        return reader;
    }

    /// Defined STB_GLOBAL functions in symbol order. Failure ends iteration
    /// without invalidating earlier slices. Weak symbols are skipped.
    pub fn next(r: *Reader) Error!?Function {
        errdefer {
            r.remaining = &.{};
            r.relas = &.{};
        }
        while (r.remaining.len != 0) {
            const sym = r.remaining[0];
            r.remaining = r.remaining[1..];
            if (sym.shndx == elf.SHN_COMMON) return error.UnsupportedObject;
            if (sym.info.type != .FUNC or sym.shndx == elf.SHN_UNDEF) continue;
            // Calls to static helpers can be assembled without relocations.
            // Dropping the helper would leave a stale displacement in the caller.
            if (sym.info.bind == .LOCAL) return error.UnsupportedObject;
            if (sym.info.bind != .GLOBAL) continue;
            if (sym.shndx >= elf.SHN_LORESERVE or sym.size == 0) return error.UnsupportedObject;
            if (sym.shndx >= r.sections.len or sym.name >= r.strings.len) return error.InvalidObject;
            const name = mem.sliceTo(r.strings[sym.name..], 0);
            if (name.len == 0) return error.InvalidObject;
            const s = r.sections[sym.shndx];
            if (s.type != .PROGBITS or !s.flags.shf.ALLOC or !s.flags.shf.EXECINSTR or
                s.flags.shf.COMPRESSED) return error.UnsupportedObject;
            const text = try range(r.bytes, s.offset, s.size);
            const code = try range(text, sym.value, sym.size);
            const calls = if (sym.shndx == r.relocated) try r.takeCalls(sym.value, code) else Calls.empty;
            return .{ .name = name, .code = code, .calls = calls };
        }
        if (r.relas.len != 0) return error.UnsupportedRelocation;
        return null;
    }

    pub const DataSymbol = struct { name: []const u8, section: u16, offset: u64 };

    pub fn dataSymbol(r: *const Reader, sym: Elf.Sym) Error!?DataSymbol {
        if (sym.info.type != .OBJECT or sym.info.bind != .GLOBAL or sym.shndx == elf.SHN_UNDEF) return null;
        if (sym.shndx >= elf.SHN_LORESERVE) return error.UnsupportedObject;
        if (sym.name >= r.strings.len or r.strings[sym.name] == 0) return error.InvalidObject;
        _ = try r.dataSection(sym);
        return .{ .name = mem.sliceTo(r.strings[sym.name..], 0), .section = sym.shndx, .offset = sym.value };
    }

    fn dataSection(r: *const Reader, sym: Elf.Sym) Error!Elf.Shdr {
        if (sym.shndx >= elf.SHN_LORESERVE) return error.UnsupportedRelocation;
        if (sym.shndx >= r.sections.len) return error.InvalidObject;
        const s = r.sections[sym.shndx];
        if (s.size == 0 or !try isData(r.bytes, r.sections, r.shstrndx, s)) return error.UnsupportedRelocation;
        if (sym.value > s.size or sym.size > s.size - sym.value) return error.InvalidObject;
        return s;
    }

    fn takeCalls(r: *Reader, base: u64, code: []const u8) Error!Calls {
        if (base < r.previous_end) return error.UnsupportedRelocation;
        r.previous_end = base + code.len;
        const entries = r.relas;
        var end = base;
        for (entries) |rel| {
            if (rel.offset >= r.previous_end) break;
            if (rel.offset <= end or r.previous_end - rel.offset < 4) return error.UnsupportedRelocation;
            const kind: elf.R_X86_64 = @fromBackingInt(rel.info.type);
            const got = kind == .REX_GOTPCRELX or kind == .GOTPCREL;
            if (kind != .PLT32 and kind != .PC32 and !got) return error.UnsupportedRelocation;
            if (rel.info.sym == 0 or rel.info.sym >= r.symbols.len) return error.InvalidObject;
            const target = r.symbols[rel.info.sym];
            const gap = rel.offset - end;
            end = rel.offset + 4;
            r.relas = r.relas[1..];
            const before = code[0 .. rel.offset - base];
            if (dataTarget(target, before)) {
                // RIP-relative ModR/M: mod=00, r/m=101, any register.
                if (gap < 2 or before[before.len - 1] & 0xc7 != 0x05 or kind == .PLT32) return error.UnsupportedRelocation;
                // Only movq name@GOTPCREL(%rip), reg can become a direct lea.
                if (got and (gap < 3 or before[before.len - 3] & 0xfb != 0x48 or
                    before[before.len - 2] != 0x8b or rel.addend != -4)) return error.UnsupportedRelocation;
                const trailing = immediateSize(before);
                if (trailing > r.previous_end - end) return error.UnsupportedRelocation;
                end += trailing;
                const at = dataOffset(target, rel, trailing);
                if (at > std.math.maxInt(u32)) return error.UnsupportedRelocation;
                if (target.shndx == elf.SHN_UNDEF) {
                    if (target.value != 0 or target.name >= r.strings.len or r.strings[target.name] == 0) return error.InvalidObject;
                } else if (at < 0 or at >= (try r.dataSection(target)).size) return error.UnsupportedRelocation;
                continue;
            }
            if (got or before[before.len - 1] != 0xe8 or rel.addend != -4) return error.UnsupportedRelocation;
            // zig cc emits PLT32 even for calls within the translation unit.
            // init walks every definition, including forward call targets.
            if (target.info.bind != .GLOBAL) return error.UnsupportedRelocation;
            switch (target.info.type) {
                .FUNC => {},
                .NOTYPE => if (target.shndx != elf.SHN_UNDEF) return error.UnsupportedRelocation,
                else => return error.UnsupportedRelocation,
            }
            if (target.name >= r.strings.len or r.strings[target.name] == 0) return error.InvalidObject;
        }
        if (entries.len == r.relas.len) return .empty;
        return .{ .entries = entries[0 .. entries.len - r.relas.len], .symbols = r.symbols, .strings = r.strings, .base = base, .code = code };
    }
};

fn isData(bytes: []const u8, sections: []align(1) const Elf.Shdr, index: u16, s: Elf.Shdr) Error!bool {
    const flags: u64 = @bitCast(s.flags);
    if (flags == elf.SHF_ALLOC | elf.SHF_WRITE) {
        const name = try sectionName(bytes, sections, index, s.name);
        return switch (s.type) {
            .PROGBITS => mem.eql(u8, name, ".data") or mem.startsWith(u8, name, ".data."),
            .NOBITS => mem.eql(u8, name, ".bss") or mem.startsWith(u8, name, ".bss."),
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
    try testing.expectEqualDeep(Function{ .name = "one", .code = "\x90\xc3", .calls = .empty }, first);
    try testing.expectEqualDeep(Function{ .name = "two", .code = "\x31\xc0\xc3", .calls = .empty }, second);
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

test "PLT32 and PC32 displacements borrow undefined FUNC or NOTYPE targets" {
    for ([_]u8{ 0x12, 0x10 }) |info| {
        var b = callFixture();
        b[156] = info;
        var reader = try Reader.init(&b);
        var leaf = (try reader.next()).?;
        var caller = (try reader.next()).?;
        try testing.expectEqual(null, try reader.next());
        try testing.expectEqual(null, leaf.calls.next());
        for ([_]usize{ 2, 7 }) |offset| {
            const call = caller.calls.next().?;
            try testing.expectEqualDeep(Call{ .target = "ext", .offset = offset }, call);
            try testing.expect(call.target.ptr == b[633..].ptr);
        }
        try testing.expectEqual(null, caller.calls.next());
    }
}

test "zig cc calls a global definition and an external declaration from one function" {
    var b = callFixture();
    b[588] = 4;
    b[156] = 0x10;
    var r = try Reader.init(&b);
    _ = try r.next();
    var caller = (try r.next()).?;
    try testing.expectEqualDeep(Call{ .target = "one", .offset = 2 }, caller.calls.next().?);
    try testing.expectEqualDeep(Call{ .target = "ext", .offset = 7 }, caller.calls.next().?);
    try testing.expectEqual(null, caller.calls.next());
    b[180] = 0x10; // A defined NOTYPE symbol would not produce a function.
    try testing.expectError(error.UnsupportedRelocation, Reader.init(&b));
}

test "reject local helpers even without text relocations" {
    var b = fixture();
    b[108] = 2;
    var r = try Reader.init(&b);
    try testing.expectError(error.UnsupportedObject, r.next());
}

test "reject malformed call tables, unsupported targets and unowned patches" {
    for ([_]usize{ 536, 540, 588, 152 }) |i| {
        var b = callFixture();
        b[i] = 255;
        try testing.expectError(error.InvalidObject, Reader.init(&b));
    }
    for ([_][2]u16{
        .{ 552, 16 }, .{ 528, 47 }, .{ 505, 8 }, // entry size, truncation, compression
        .{ 584, 1 }, .{ 592, 0 }, .{ 564, 0xe9 }, // type, addend, jump
        .{ 156, 0x22 }, .{ 156, 0x11 }, .{ 156, 2 }, // weak, data, local
        .{ 576, 3 }, .{ 576, 2 }, .{ 600, 5 }, // missing opcode, padding, duplicate
        .{ 216, 10 }, .{ 600, 16 }, .{ 607, 255 }, // overrun, orphan, huge offset
    }) |change| {
        var b = callFixture();
        b[change[0]] = @intCast(change[1]);
        try testing.expectError(error.UnsupportedRelocation, Reader.init(&b));
    }
}

test "nonempty allocated data, including NOBITS, cannot be discarded" {
    var common = fixture();
    mem.writeInt(u16, common[134..136], elf.SHN_COMMON, .little);
    var r = try Reader.init(&common);
    try testing.expectError(error.UnsupportedObject, r.next());
    for ([_]u8{ 1, 8 }) |kind| {
        var b = fixture();
        b[500] = kind;
        b[504] = 2;
        try testing.expectError(error.UnsupportedObject, Reader.init(&b));
        b[528] = 0;
        _ = try Reader.init(&b);
    }
}
