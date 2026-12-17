//! x86_64 Linux ET_REL. Section and symbol names share one string table.

const std = @import("std");
const assert = std.debug.assert;
const Elf = std.elf.Elf64;
const Io = std.Io;
const Writer = Io.Writer;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const atom = @import("atom");

const names = "\x00.text\x00.rodata\x00.rela.text\x00.symtab\x00.strtab\x00.note.GNU-stack\x00";
const text = 1;
const rodata = 2;
const rela = 3;
const symtab = 4;
const strtab = 5;
const stack = 6;

/// The caller owns the object. Code, data and references remain borrowed.
pub fn link(gpa: Allocator, atoms: []const atom.Atom, data: []const atom.Data) ![]u8 {
    var layout: Layout = .{};
    defer layout.symbols.deinit(gpa);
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
    sections: [stack + 1]Elf.Shdr = @splat(std.mem.zeroes(Elf.Shdr)),
    size: usize = @sizeOf(Elf.Ehdr) + (stack + 1) * @sizeOf(Elf.Shdr),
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

    fn plan(l: *Layout, gpa: Allocator, atoms: []const atom.Atom, data: []const atom.Data) !void {
        // Bound each payload to 32 bits before doing layout arithmetic in usize.
        var code: usize = 0;
        var refs: usize = 0;
        for (atoms) |a| {
            try a.validate();
            if (a.code.len > std.math.maxInt(u32) - code) return error.ImageTooLarge;
            try l.add(gpa, a.name, text, code, a.code.len);
            code += a.code.len;
            refs += a.calls.len; // Each field occupies four disjoint bytes.
        }
        var bytes: usize = 0;
        var alignment: usize = 1;
        for (data) |d| {
            try d.validate();
            if (d.kind != .rodata) return error.UnsupportedObject;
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
        try l.place(text, ".text", 1, code);
        sh[text].flags.shf = .{ .ALLOC = true, .EXECINSTR = true };
        try l.place(rodata, ".rodata", alignment, bytes);
        sh[rodata].flags.shf = .{ .ALLOC = true };
        try l.place(rela, ".rela.text", 8, refs * @sizeOf(Elf.Rela));
        sh[rela].type = .RELA;
        sh[rela].flags.shf = .{ .INFO_LINK = true };
        sh[rela].link = symtab;
        sh[rela].info = text;
        sh[rela].entsize = @sizeOf(Elf.Rela);
        try l.place(symtab, ".symtab", 8, @as(usize, global) * @sizeOf(Elf.Sym));
        sh[symtab].type = .SYMTAB;
        sh[symtab].link = strtab;
        sh[symtab].info = l.first_global;
        sh[symtab].entsize = @sizeOf(Elf.Sym);
        try l.place(strtab, ".strtab", 1, l.strings);
        sh[strtab].type = .STRTAB;
        try l.place(stack, ".note.GNU-stack", 1, 0);
    }

    fn fill(l: *const Layout, image: []u8, atoms: []const atom.Atom, data: []const atom.Data) !void {
        const sh = &l.sections;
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
            .shnum = sh.len,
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
        var strings = Writer.fixed(image[sh[strtab].offset..]);
        try strings.writeAll(names);
        for (l.symbols.keys(), l.symbols.values()) |name, s| {
            w.end = sh[symtab].offset + @as(usize, s.index) * @sizeOf(Elf.Sym);
            try w.writeStruct(s.entry, .little);
            try strings.writeAll(name);
            try strings.writeByte(0);
        }
        assert(strings.end == l.strings);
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
    try testing.expect(table.info == 3 and syms.len == 6);
    for (syms[1..], [_][]const u8{ "a:g", "a:d", "f", "first", "ext" }, 1..) |s, name, i| {
        try testing.expectEqualStrings(name, std.mem.sliceTo(strings[s.name..], 0));
        try testing.expect(s.info.bind == (if (i < table.info) std.elf.STB.LOCAL else std.elf.STB.GLOBAL));
    }
    try testing.expect(syms[5].shndx == 0 and syms[1].value == 11);
    const ro = sh[syms[2].shndx];
    try testing.expect(ro.addralign == 16 and ro.offset % 16 == 0 and !ro.flags.shf.WRITE);
    try testing.expectEqual(16, syms[2].value);
    try testing.expectEqualStrings("x" ++ @as([15]u8, @splat(0)) ++ "abcd", image[ro.offset..][0..ro.size]);
    try testing.expectEqual(4, rels.len);
    for (rels, [_]u64{ 1, 6, 12, 18 }, [_]u32{ 1, 5, 5, 2 }) |rel, offset, index| {
        try testing.expect(rel.offset == offset and rel.info.sym == index);
        try testing.expectEqual(@as(i64, if (index == 2) -2 else -4), rel.addend);
        try testing.expectEqual(@as(u32, if (index == 5) 4 else 2), rel.info.type);
    }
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
