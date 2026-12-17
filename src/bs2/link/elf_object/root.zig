//! ELF64 little-endian x86_64 Linux relocatables. Reader and all functions
//! borrow the caller's immutable bytes. No allocation or relocation processing.

const std = @import("std");
const elf = std.elf;
const Elf = elf.Elf64;
const mem = std.mem;
const testing = std.testing;

pub const Function = struct { name: []const u8, code: []const u8 };
pub const Error = error{ InvalidObject, UnsupportedObject, UnsupportedRelocation };

pub const Reader = struct {
    bytes: []const u8,
    sections: []align(1) const Elf.Shdr,
    symbols: []align(1) const Elf.Sym,
    strings: []const u8,

    pub fn init(bytes: []const u8) Error!Reader {
        if (!mem.startsWith(u8, bytes, elf.MAGIC)) return error.InvalidObject;
        if (bytes.len < @sizeOf(elf.Ident)) return error.InvalidObject;
        const id = mem.bytesAsValue(elf.Ident, bytes[0..@sizeOf(elf.Ident)]);
        if (id.class != .@"64" or id.data != .@"2LSB" or
            (id.osabi != .NONE and id.osabi != .GNU)) return error.UnsupportedObject;
        if (bytes.len < @sizeOf(Elf.Ehdr)) return error.InvalidObject;
        const h = mem.bytesAsValue(Elf.Ehdr, bytes[0..@sizeOf(Elf.Ehdr)]);
        if (h.type != .REL or h.machine != .X86_64) return error.UnsupportedObject;
        if (id.version != 1 or h.version != 1 or h.ehsize != @sizeOf(Elf.Ehdr) or
            h.shentsize != @sizeOf(Elf.Shdr) or h.shoff < h.ehsize) return error.InvalidObject;
        if (h.shnum == 0) return error.UnsupportedObject; // Extended numbering.
        const sections = mem.bytesAsSlice(Elf.Shdr, try range(bytes, h.shoff, @as(usize, h.shnum) * @sizeOf(Elf.Shdr)));
        if (sections[0].type != .NULL) return error.InvalidObject;
        var table: ?Elf.Shdr = null;
        for (sections) |s| {
            if (s.type != .NOBITS) _ = try range(bytes, s.offset, s.size);
            switch (s.type) {
                .SYMTAB => {
                    if (table != null) return error.InvalidObject;
                    table = s;
                },
                .REL, .RELA, .RELR => {
                    // Debug and unwind relocations do not patch the code we copy.
                    if (s.info >= sections.len) return error.InvalidObject;
                    if (s.size != 0 and (s.info == 0 or sections[s.info].flags.shf.EXECINSTR))
                        return error.UnsupportedRelocation;
                },
                else => {},
            }
        }
        const sym = table orelse return error.UnsupportedObject;
        if (sym.entsize != @sizeOf(Elf.Sym) or sym.size == 0 or sym.size % @sizeOf(Elf.Sym) != 0 or
            sym.link >= sections.len) return error.InvalidObject;
        const str = sections[sym.link];
        if (str.type != .STRTAB) return error.InvalidObject;
        if (sym.flags.shf.COMPRESSED or str.flags.shf.COMPRESSED) return error.UnsupportedObject;
        const strings = try range(bytes, str.offset, str.size);
        if (strings.len == 0 or strings[0] != 0 or strings[strings.len - 1] != 0) return error.InvalidObject;
        return .{
            .bytes = bytes,
            .sections = sections,
            .symbols = mem.bytesAsSlice(Elf.Sym, try range(bytes, sym.offset, sym.size)),
            .strings = strings,
        };
    }

    /// Defined STB_GLOBAL functions in symbol order. Failure ends iteration
    /// without invalidating earlier slices. Local and weak symbols are skipped.
    pub fn next(r: *Reader) Error!?Function {
        errdefer r.symbols = &.{};
        while (r.symbols.len != 0) {
            const sym = r.symbols[0];
            r.symbols = r.symbols[1..];
            if (sym.info.bind != .GLOBAL or sym.info.type != .FUNC or sym.shndx == elf.SHN_UNDEF) continue;
            if (sym.shndx >= elf.SHN_LORESERVE or sym.size == 0) return error.UnsupportedObject;
            if (sym.shndx >= r.sections.len or sym.name >= r.strings.len) return error.InvalidObject;
            const name = mem.sliceTo(r.strings[sym.name..], 0);
            if (name.len == 0) return error.InvalidObject;
            const s = r.sections[sym.shndx];
            if (s.type != .PROGBITS or !s.flags.shf.ALLOC or !s.flags.shf.EXECINSTR or
                s.flags.shf.COMPRESSED) return error.UnsupportedObject;
            const text = try range(r.bytes, s.offset, s.size);
            return .{ .name = name, .code = try range(text, sym.value, sym.size) };
        }
        return null;
    }
};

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
    // Null, local function, global data, undefined function, two definitions.
    for ([_]u8{ 2, 0x11, 0x12, 0x12, 0x12 }, 0..) |info, i| {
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
    try testing.expectEqualDeep(Function{ .name = "one", .code = "\x90\xc3" }, first);
    try testing.expectEqualDeep(Function{ .name = "two", .code = "\x31\xc0\xc3" }, second);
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

test "reject other targets and code relocations, allow metadata relocations" {
    for ([_]usize{ 4, 5, 16, 18 }) |i| {
        var b = fixture();
        b[i] = 3;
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
