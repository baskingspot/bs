//! x86_64 Linux ET_REL. Section and symbol names share one string table.

const std = @import("std");
const assert = std.debug.assert;
const Elf = std.elf.Elf64;
const Io = std.Io;
const Writer = Io.Writer;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const atom = @import("atom");
const Dwarf = @import("dwarf").Dwarf;

const names = "\x00.text\x00.rodata\x00.rela.text\x00.symtab\x00.strtab\x00.note.GNU-stack\x00" ++
    ".debug_abbrev\x00.debug_info\x00.debug_line\x00.rela.debug_info\x00.rela.debug_line\x00";
const text = 1;
const rodata = 2;
const rela = 3;
const symtab = 4;
const strtab = 5;
const stack = 6;
const abbrev = 7;
const info = 8;
const line = 9;
const rela_info = 10;
const rela_line = 11;

// The first three local symbols after STN_UNDEF identify the sections
// referenced by DWARF, independent of which exported symbols win at link time.
const targets = [_]u16{ text, abbrev, line };

fn debugReloc(offset: u32, comptime section: u16, addend: i64) Elf.Rela {
    const kind: std.elf.R_X86_64 = if (section == text) .@"64" else .@"32";
    const index = comptime std.mem.findScalar(u16, &targets, section).? + 1;
    return .{ .offset = offset, .info = .{ .type = @backingInt(kind), .sym = index }, .addend = addend };
}

/// The caller owns the object. Code, data and references remain borrowed.
pub fn link(gpa: Allocator, atoms: []const atom.Atom, data: []const atom.Data) ![]u8 {
    var layout: Layout = .{};
    defer layout.symbols.deinit(gpa);
    defer layout.dwarf.deinit(gpa);
    try layout.plan(gpa, atoms, data);
    const image = try gpa.alloc(u8, layout.size);
    errdefer gpa.free(image);
    try layout.fill(image, atoms, data);
    return image;
}

const Symbol = struct { entry: Elf.Sym, index: u32 };

fn local(name: []const u8) bool {
    return std.mem.findScalar(u8, name, ':') != null;
}

const Layout = struct {
    symbols: std.array_hash_map.String(Symbol) = .empty,
    dwarf: Dwarf = .{},
    sections: [rela_line + 1]Elf.Shdr = @splat(std.mem.zeroes(Elf.Shdr)),
    shnum: u16 = stack + 1,
    size: usize = 0,
    strings: usize = names.len,
    first_global: u32 = 1,

    fn add(l: *Layout, gpa: Allocator, name: []const u8, section: u16, value: usize, size: usize) !void {
        if (name.len >= std.math.maxInt(u32) - l.strings) return error.ImageTooLarge;
        const slot = try l.symbols.getOrPut(gpa, name);
        if (slot.found_existing) return error.DuplicateSymbol;
        const private = local(name);
        slot.value_ptr.* = .{
            .entry = .{
                .name = @intCast(l.strings),
                .info = .{ .bind = if (private) .LOCAL else .GLOBAL, .type = if (section == rodata) .OBJECT else .FUNC },
                .other = .{ .visibility = .DEFAULT },
                .shndx = section,
                .value = value,
                .size = size,
            },
            .index = if (private) l.first_global else 0,
        };
        if (private) l.first_global += 1;
        l.strings += name.len + 1;
    }

    fn place(l: *Layout, index: usize, comptime name: []const u8, alignment: usize, size: usize) !void {
        const offset = std.mem.alignForward(usize, l.size, alignment);
        if (offset + size > std.math.maxInt(u32)) return error.ImageTooLarge;
        l.sections[index] = std.mem.zeroInit(Elf.Shdr, .{
            .name = comptime std.mem.find(u8, names, name).?,
            .type = .PROGBITS,
            .offset = offset,
            .size = size,
            .addralign = alignment,
        });
        l.size = offset + size;
    }

    fn placeRela(l: *Layout, index: usize, comptime name: []const u8, section: u32, count: usize) !void {
        try l.place(index, name, 8, count * @sizeOf(Elf.Rela));
        const s = &l.sections[index];
        s.type = .RELA;
        s.flags.shf = .{ .INFO_LINK = true };
        s.link = symtab;
        s.info = section;
        s.entsize = @sizeOf(Elf.Rela);
    }

    fn plan(l: *Layout, gpa: Allocator, atoms: []const atom.Atom, data: []const atom.Data) !void {
        if (atoms.len != 0) {
            l.first_global += targets.len;
            l.shnum = l.sections.len;
        }
        // Bound each payload to 32 bits before doing layout arithmetic in usize.
        var code: usize = 0;
        var refs: usize = 0;
        for (atoms) |a| {
            try a.validate();
            if (a.code.len > std.math.maxInt(u32) - code) return error.ImageTooLarge;
            try l.add(gpa, a.name, text, code, a.code.len);
            try l.dwarf.addFile(gpa, a.file);
            code += a.code.len;
            refs += a.calls.len; // Each field occupies four disjoint bytes.
        }
        var bytes: usize = 0;
        var alignment: usize = 1;
        for (data) |d| {
            try d.validate();
            if (d.kind != .rodata) return error.UnsupportedObject;
            if (d.pointers.len != 0) return error.UnsupportedRelocation;
            if (d.alignment > std.math.maxInt(u32)) return error.ImageTooLarge;
            alignment = @max(alignment, d.alignment);
            bytes = std.mem.alignForward(usize, bytes, d.alignment);
            if (bytes > std.math.maxInt(u32) or d.bytes.len > std.math.maxInt(u32) - bytes) return error.ImageTooLarge;
            try l.add(gpa, d.name, rodata, bytes, d.bytes.len);
            bytes += d.bytes.len;
        }
        for (atoms) |a| for (a.calls) |ref| {
            if (l.symbols.get(ref.target)) |s| {
                if ((s.entry.shndx == rodata) != (ref.kind == .data)) return error.WrongSymbolKind;
                if (ref.kind == .data and ref.target_offset >= s.entry.size) return error.InvalidCall;
            } else {
                if (ref.target.len == 0 or std.mem.findScalar(u8, ref.target, 0) != null) return error.InvalidCall;
                if (ref.kind == .data or local(ref.target)) return error.MissingSymbol;
                try l.add(gpa, ref.target, std.elf.SHN_UNDEF, 0, 0);
            }
        };
        // ELF requires every local symbol before the first global.
        var global = l.first_global;
        for (l.symbols.values()) |*s| {
            if (s.index != 0) continue;
            s.index = global;
            global += 1;
        }

        const sh = &l.sections;
        l.size = @sizeOf(Elf.Ehdr) + l.shnum * @sizeOf(Elf.Shdr);
        try l.place(text, ".text", 1, code);
        sh[text].flags.shf = .{ .ALLOC = true, .EXECINSTR = true };
        try l.place(rodata, ".rodata", alignment, bytes);
        sh[rodata].flags.shf = .{ .ALLOC = true };
        try l.placeRela(rela, ".rela.text", text, refs);
        try l.place(symtab, ".symtab", 8, @as(usize, global) * @sizeOf(Elf.Sym));
        sh[symtab].type = .SYMTAB;
        sh[symtab].link = strtab;
        sh[symtab].info = l.first_global;
        sh[symtab].entsize = @sizeOf(Elf.Sym);
        try l.place(strtab, ".strtab", 1, l.strings);
        sh[strtab].type = .STRTAB;
        try l.place(stack, ".note.GNU-stack", 1, 0);
        if (atoms.len == 0) return;
        try l.dwarf.measure(atoms, atoms[0].file);
        try l.place(abbrev, ".debug_abbrev", 1, Dwarf.cu_abbrev.len);
        try l.place(info, ".debug_info", 1, l.dwarf.info_size);
        try l.place(line, ".debug_line", 1, l.dwarf.line_size);
        try l.placeRela(rela_info, ".rela.debug_info", info, 4);
        try l.placeRela(rela_line, ".rela.debug_line", line, 1);
    }

    fn fill(l: *const Layout, image: []u8, atoms: []const atom.Atom, data: []const atom.Data) !void {
        const sh = l.sections[0..l.shnum];
        var w = Writer.fixed(image);
        try w.writeStruct(Elf.Ehdr{
            .ident = .{ .class = .@"64", .data = .@"2LSB", .version = 1, .osabi = .NONE, .abiversion = 0 },
            .type = .REL,
            .machine = .X86_64,
            .version = 1,
            .entry = 0,
            .phoff = 0,
            .shoff = @sizeOf(Elf.Ehdr),
            .flags = .{ .int = 0 },
            .ehsize = @sizeOf(Elf.Ehdr),
            .phentsize = 0,
            .phnum = 0,
            .shentsize = @sizeOf(Elf.Shdr),
            .shnum = l.shnum,
            .shstrndx = strtab,
        }, .little);
        for (sh) |s| try w.writeStruct(s, .little);
        var relocations = Writer.fixed(image[sh[rela].offset..sh[symtab].offset]);
        for (atoms) |a| {
            const base = w.end - sh[text].offset;
            try w.writeAll(a.code);
            for (a.calls) |ref| {
                const s = l.symbols.get(ref.target).?;
                const kind: std.elf.R_X86_64 = if (ref.kind == .call and s.entry.info.bind == .GLOBAL) .PLT32 else .PC32;
                try relocations.writeStruct(Elf.Rela{
                    .offset = base + ref.offset,
                    .info = .{ .type = @backingInt(kind), .sym = s.index },
                    .addend = @as(i64, ref.target_offset) - 4 - ref.trailing,
                }, .little);
            }
        }
        for (data) |d| {
            const at = sh[rodata].offset + l.symbols.get(d.name).?.entry.value;
            try w.splatByteAll(0, at - w.end);
            try w.writeAll(d.bytes);
        }
        try w.splatByteAll(0, sh[rela].offset - w.end);
        assert(relocations.end == sh[rela].size);
        w.end = sh[symtab].offset;
        try w.splatByteAll(0, @sizeOf(Elf.Sym));
        if (atoms.len != 0) for (targets) |section| {
            try w.writeStruct(std.mem.zeroInit(Elf.Sym, .{
                .info = .{ .bind = .LOCAL, .type = .SECTION },
                .shndx = section,
            }), .little);
        };
        var strings = Writer.fixed(image[sh[strtab].offset..]);
        try strings.writeAll(names);
        for (l.symbols.keys(), l.symbols.values()) |name, s| {
            w.end = sh[symtab].offset + @as(usize, s.index) * @sizeOf(Elf.Sym);
            try w.writeStruct(s.entry, .little);
            try strings.writeAll(name);
            try strings.writeByte(0);
        }
        assert(strings.end == l.strings);
        if (atoms.len == 0) return;
        w.end = sh[abbrev].offset;
        try l.dwarf.write(&w, atoms, atoms[0].file, 0, 0);
        try w.splatByteAll(0, sh[rela_info].offset - w.end);
        const stmt = l.dwarf.stmtList();
        try w.writeStruct(debugReloc(Dwarf.abbrev_offset, abbrev, 0), .little);
        try w.writeStruct(debugReloc(stmt, line, 0), .little);
        try w.writeStruct(debugReloc(stmt + 4, text, 0), .little);
        try w.writeStruct(debugReloc(stmt + 12, text, @intCast(sh[text].size)), .little);
        try w.writeStruct(debugReloc(l.dwarf.setAddress(), text, 0), .little);
        assert(w.end == image.len);
    }
};

test "relocations follow local-first symbols and use section-relative offsets" {
    const image = try link(testing.allocator, &.{
        .{ .name = "f", .file = "a", .line = 1, .code = "\xe8....\xe8....\xc3", .calls = &.{
            .{ .kind = .call, .target = "a:g", .offset = 1 },
            .{ .kind = .call, .target = "ext", .offset = 6 },
        } },
        .{ .name = "a:g", .file = "a", .line = 2, .code = "\xe8....\x8b\x05....\xc3", .calls = &.{
            .{ .kind = .call, .target = "ext", .offset = 1 },
            .{ .kind = .data, .target = "a:d", .offset = 7, .target_offset = 2 },
        } },
    }, &.{
        .{ .name = "first", .bytes = "x", .alignment = 1 },
        .{ .name = "a:d", .bytes = "abcd", .alignment = 16 },
    });
    defer testing.allocator.free(image);
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
    try testing.expect(h.type == .REL and h.machine == .X86_64 and h.phnum == 0);
    const sh = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
    const r = sh[3];
    try testing.expect(r.type == .RELA and r.info == 1);
    const rels = std.mem.bytesAsSlice(Elf.Rela, image[r.offset..][0..r.size]);
    const table = sh[r.link];
    const syms = std.mem.bytesAsSlice(Elf.Sym, image[table.offset..][0..table.size]);
    const strings = image[sh[table.link].offset..];
    try testing.expect(table.info == 6 and syms.len == 9);
    for (syms[4..], [_][]const u8{ "a:g", "a:d", "f", "first", "ext" }, 4..) |s, name, i| {
        try testing.expectEqualStrings(name, std.mem.sliceTo(strings[s.name..], 0));
        try testing.expect(s.info.bind == (if (i < table.info) std.elf.STB.LOCAL else std.elf.STB.GLOBAL));
    }
    try testing.expect(syms[8].shndx == 0 and syms[4].value == 11);
    const ro = sh[syms[5].shndx];
    try testing.expect(ro.addralign == 16 and ro.offset % 16 == 0 and !ro.flags.shf.WRITE);
    try testing.expectEqual(16, syms[5].value);
    try testing.expectEqualStrings("x" ++ @as([15]u8, @splat(0)) ++ "abcd", image[ro.offset..][0..ro.size]);
    try testing.expectEqual(4, rels.len);
    for (rels, [_]u64{ 1, 6, 12, 18 }, [_]u32{ 4, 8, 8, 5 }) |rel, offset, index| {
        try testing.expect(rel.offset == offset and rel.info.sym == index);
        try testing.expectEqual(@as(i64, if (index == 5) -2 else -4), rel.addend);
        try testing.expectEqual(@as(u32, if (index == 8) 4 else 2), rel.info.type);
    }
}

test "DWARF relocates both section offsets and the full text range" {
    const image = try link(testing.allocator, &.{
        .{ .name = "f", .file = "a.zig", .line = 8, .code = "abc", .calls = &.{} },
        .{ .name = "b:g", .file = "b.zig", .line = 2, .code = "de", .calls = &.{} },
    }, &.{});
    defer testing.allocator.free(image);
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
    const sh = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
    const strings = image[sh[h.shstrndx].offset..];
    var count: usize = 0;
    for (sh) |s| {
        if (s.type != .RELA or s.size == 0) continue;
        const table = sh[s.link];
        const syms = std.mem.bytesAsSlice(Elf.Sym, image[table.offset..][0..table.size]);
        const target = std.mem.sliceTo(strings[sh[s.info].name..], 0);
        const rels = std.mem.bytesAsSlice(Elf.Rela, image[s.offset..][0..s.size]);
        for (rels) |r| {
            const sym = syms[r.info.sym];
            try testing.expect(sym.info.type == .SECTION and sym.info.bind == .LOCAL and r.info.sym < table.info);
            const section = std.mem.sliceTo(strings[sh[sym.shndx].name..], 0);
            // DWARF 4 CU header, abbreviation code and "a.zig\0" precede stmt_list.
            // Line header: 10 fixed bytes, 19 parameters, two 9-byte files, NUL, set_address.
            const i = count;
            try testing.expect(i < 5);
            try testing.expectEqualStrings(if (i == 4) ".debug_line" else ".debug_info", target);
            try testing.expectEqualStrings(([_][]const u8{ ".debug_abbrev", ".debug_line", ".text", ".text", ".text" })[i], section);
            try testing.expectEqual(([_]u64{ 6, 18, 22, 30, 51 })[i], r.offset);
            try testing.expectEqual(@as(u32, if (i < 2) 10 else 1), r.info.type);
            try testing.expectEqual(@as(i64, if (i == 3) 5 else 0), r.addend);
            count += 1;
        }
    }
    try testing.expectEqual(5, count);
}

test "data alone needs no compilation unit or section symbols" {
    const image = try link(testing.allocator, &.{}, &.{.{ .name = "x", .bytes = "data", .alignment = 8 }});
    defer testing.allocator.free(image);
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
    const sh = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
    try testing.expectEqual(7, sh.len);
    try testing.expectEqual(1, sh[symtab].info);
    try testing.expectEqual(2 * @sizeOf(Elf.Sym), sh[symtab].size);
}

test "only external calls may remain unresolved" {
    var ref: atom.Rel32 = .{ .kind = .call, .target = "a:g", .offset = 1 };
    const a: atom.Atom = .{ .name = "f", .file = "a", .line = 1, .code = "\xe8....", .calls = (&ref)[0..1] };
    const gpa = testing.allocator;
    try testing.expectError(error.MissingSymbol, link(gpa, &.{a}, &.{}));
    ref.target = "bad\x00name";
    try testing.expectError(error.InvalidCall, link(gpa, &.{a}, &.{}));
    ref.kind = .data;
    ref.target = "d";
    try testing.expectError(error.MissingSymbol, link(gpa, &.{a}, &.{}));
    ref.target = "f";
    try testing.expectError(error.WrongSymbolKind, link(gpa, &.{a}, &.{}));
    try testing.expectError(error.DuplicateSymbol, link(gpa, &.{a}, &.{.{ .name = "f", .bytes = "x", .alignment = 1 }}));
    try testing.expectError(error.ImageTooLarge, link(gpa, &.{}, &.{.{ .name = "d", .bytes = "x", .alignment = 1 << 63 }}));
}
