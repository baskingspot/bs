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
const Frames = @import("dwarf").Frames;

const names = "\x00.text\x00.rodata\x00.rela.text\x00.symtab\x00.strtab\x00.note.GNU-stack\x00" ++
    ".data\x00.bss\x00.debug_abbrev\x00.debug_info\x00.debug_line\x00.rela.debug_info\x00.rela.debug_line\x00" ++
    ".rela.rodata\x00.rela.data\x00.eh_frame\x00.rela.eh_frame\x00";
const tls_names = names ++ ".tdata\x00.tbss\x00.rela.tdata\x00";
const text = 1;
const rodata = 2;
const rela = 3;
const symtab = 4;
const strtab = 5;
const stack = 6;
const rw = 7;
const bss = 8;
const abbrev = 9;
const info = 10;
const line = 11;
const rela_info = 12;
const rela_line = 13;
const frame = 14;
const rela_frame = 15;

const Kind = enum {
    rodata,
    data,
    bss,
    tdata,
    tbss,

    fn of(d: atom.Data) Kind {
        return switch (d.kind) {
            .rodata => .rodata,
            .data => if (d.is_tls) .tdata else .data,
            .bss => if (d.is_tls) .tbss else .bss,
        };
    }
};
const initialized = [_]Kind{ .rodata, .data, .tdata };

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
    dwarf: Dwarf = .empty,
    sections: [rela_frame + 1 + 2 + initialized.len]Elf.Shdr = @splat(std.mem.zeroes(Elf.Shdr)),
    indices: std.enums.EnumArray(Kind, u16) = .init(.{ .rodata = rodata, .data = rw, .bss = bss, .tdata = 0, .tbss = 0 }),
    shnum: u16 = bss + 1,
    size: usize = 0,
    section_names: []const u8 = names,
    strings: usize = 0,
    first_global: u32 = 1,

    fn add(l: *Layout, gpa: Allocator, name: []const u8, section: u16, kind: std.elf.STT, value: usize, size: usize) !void {
        if (name.len >= std.math.maxInt(u32) - l.strings) return error.ImageTooLarge;
        const slot = try l.symbols.getOrPut(gpa, name);
        if (slot.found_existing) return error.DuplicateSymbol;
        const private = local(name);
        slot.value_ptr.* = .{
            .entry = .{
                .name = @intCast(l.strings),
                .info = .{ .bind = if (private) .LOCAL else .GLOBAL, .type = kind },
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
        // NOBITS has a conceptual aligned offset but consumes no file space.
        const nobits = index == bss or index == l.indices.get(.tbss);
        if (!nobits) {
            if (offset + size > std.math.maxInt(u32)) return error.ImageTooLarge;
            l.size = offset + size;
        }
        l.sections[index] = std.mem.zeroInit(Elf.Shdr, .{
            .name = comptime std.mem.find(u8, tls_names, name).?,
            .type = if (nobits) std.elf.SHT.NOBITS else std.elf.SHT.PROGBITS,
            .offset = offset,
            .size = size,
            .addralign = alignment,
        });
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
            l.shnum = rela_line + 1;
        }
        const frames = Frames.count(atoms);
        if (frames != 0) l.shnum = rela_frame + 1;
        // Append only present TLS sections after optional debug and unwind
        // headers. Ordinary objects keep their section and string offsets.
        var present: std.enums.EnumSet(Kind) = .{};
        for (data) |d| {
            if (d.is_tls) present.insert(Kind.of(d));
        }
        for ([_]Kind{ .tdata, .tbss }) |kind| {
            if (!present.contains(kind)) continue;
            l.indices.set(kind, l.shnum);
            l.shnum += 1;
            l.section_names = tls_names;
        }
        l.strings = l.section_names.len;
        // Bound each payload to 32 bits before doing layout arithmetic in usize.
        var code: usize = 0;
        var code_alignment: usize = 1;
        var refs: usize = 0;
        for (atoms) |a| {
            try a.validate();
            if (a.weak != null) return error.UnsupportedRelocation;
            if (a.alignment) |alignment| code_alignment = @max(code_alignment, alignment);
            code = try a.place(code, std.math.maxInt(u32));
            try l.add(gpa, a.name, text, .FUNC, code, a.code.len);
            for (a.aliases orelse &.{}) |alias| {
                if (alias.weak) return error.UnsupportedRelocation;
                try l.add(gpa, alias.name, text, .FUNC, code, a.code.len);
            }
            try l.dwarf.addFiles(gpa, a);
            code += a.code.len;
            refs += a.calls.len; // Each field occupies four disjoint bytes.
        }
        const Part = struct { size: usize = 0, alignment: usize = 1, pointers: usize = 0 };
        var parts: std.enums.EnumArray(Kind, Part) = .initFill(.{});
        for (data) |d| {
            try d.validate();
            if (d.alignment > std.math.maxInt(u32)) return error.ImageTooLarge;
            const section = l.indices.get(Kind.of(d));
            const kind: std.elf.STT = if (d.is_tls) .TLS else .OBJECT;
            const part = parts.getPtr(Kind.of(d));
            part.alignment = @max(part.alignment, d.alignment);
            const start = std.mem.alignForward(usize, part.size, d.alignment);
            if (start > std.math.maxInt(u32) or d.size() > std.math.maxInt(u32) - start) return error.ImageTooLarge;
            try l.add(gpa, d.name, section, kind, start, d.size());
            for (d.aliases) |alias| try l.add(gpa, alias, section, kind, start, d.size());
            if (d.public) |def| {
                try l.add(gpa, def.name, section, kind, start, d.size());
                if (def.weak) l.symbols.getPtr(def.name).?.entry.info.bind = .WEAK;
            }
            part.size = start + d.size();
            part.pointers += d.pointers.len;
        }
        // Table entries require definitions. Resolve them before adding
        // undefined symbols for external references.
        for (data) |d| for (d.pointers) |p| {
            if (p.weak_addend != null or p.encoding == .pc32) return error.UnsupportedRelocation;
            const target = l.symbols.get(p.target) orelse return error.MissingSymbol;
            if (target.entry.info.type == .TLS) return error.WrongSymbolKind;
            if (p.encoding == .callback64 and target.entry.info.type != .FUNC) return error.WrongSymbolKind;
            if (p.target_offset > target.entry.size) return error.InvalidAtom;
            if (target.entry.info.type == .FUNC and p.target_offset != 0) return error.UnsupportedRelocation;
        };
        for (atoms) |a| for (a.calls) |ref| {
            if (ref.weak_addend != null or ref.absolute()) return error.UnsupportedRelocation;
            const kind: std.elf.STT = switch (ref.kind) {
                .data => .OBJECT,
                .tpoff32 => .TLS,
                else => .FUNC,
            };
            if (l.symbols.get(ref.target)) |s| {
                if (s.entry.info.type != kind) return error.WrongSymbolKind;
                if (kind != .FUNC and s.entry.shndx != std.elf.SHN_UNDEF and ref.target_offset >= s.entry.size) return error.InvalidCall;
            } else {
                if (ref.target.len == 0 or std.mem.findScalar(u8, ref.target, 0) != null) return error.InvalidCall;
                if (local(ref.target)) return error.MissingSymbol;
                try l.add(gpa, ref.target, std.elf.SHN_UNDEF, kind, 0, 0);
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
        var next = l.shnum;
        for (initialized) |kind| {
            if (parts.get(kind).pointers != 0) l.shnum += 1;
        }
        l.size = @sizeOf(Elf.Ehdr) + l.shnum * @sizeOf(Elf.Shdr);
        try l.place(text, ".text", code_alignment, code);
        sh[text].flags.shf = .{ .ALLOC = true, .EXECINSTR = true };
        inline for (std.enums.values(Kind)) |kind| {
            const index = l.indices.get(kind);
            const part = parts.get(kind);
            if (index != 0) {
                try l.place(index, "." ++ @tagName(kind), part.alignment, part.size);
                sh[index].flags.shf = .{ .ALLOC = true, .WRITE = kind != .rodata, .TLS = kind == .tdata or kind == .tbss };
            }
        }
        try l.placeRela(rela, ".rela.text", text, refs);
        inline for (initialized) |kind| {
            const count = parts.get(kind).pointers;
            if (count != 0) {
                try l.placeRela(next, ".rela." ++ @tagName(kind), l.indices.get(kind), count);
                next += 1;
            }
        }
        try l.place(symtab, ".symtab", 8, @as(usize, global) * @sizeOf(Elf.Sym));
        sh[symtab].type = .SYMTAB;
        sh[symtab].link = strtab;
        sh[symtab].info = l.first_global;
        sh[symtab].entsize = @sizeOf(Elf.Sym);
        try l.place(strtab, ".strtab", 1, l.strings);
        sh[strtab].type = .STRTAB;
        try l.place(stack, ".note.GNU-stack", 1, 0);
        if (atoms.len == 0) return;
        try l.dwarf.measure(atoms, atoms[0].file, 0);
        try l.place(abbrev, ".debug_abbrev", 1, Dwarf.cu_abbrev.len);
        try l.place(info, ".debug_info", 1, l.dwarf.info_size);
        try l.place(line, ".debug_line", 1, l.dwarf.line_size);
        try l.placeRela(rela_info, ".rela.debug_info", info, 4);
        try l.placeRela(rela_line, ".rela.debug_line", line, 1);
        if (frames != 0) {
            try l.place(frame, ".eh_frame", 8, Frames.cie.len + frames * Frames.stride);
            sh[frame].type = std.elf.SHT.X86_64_UNWIND;
            sh[frame].flags.shf = .{ .ALLOC = true };
            try l.placeRela(rela_frame, ".rela.eh_frame", frame, frames);
        }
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
            const base = l.symbols.get(a.name).?.entry.value;
            try w.splatByteAll(0xcc, sh[text].offset + base - w.end);
            try w.writeAll(a.code);
            for (a.calls) |ref| {
                const s = l.symbols.get(ref.target).?;
                const kind: std.elf.R_X86_64 = switch (ref.kind) {
                    .tpoff32 => .TPOFF32,
                    .call => if (s.entry.info.bind == .GLOBAL) .PLT32 else .PC32,
                    else => .PC32,
                };
                try relocations.writeStruct(Elf.Rela{
                    .offset = base + ref.offset,
                    .info = .{ .type = @backingInt(kind), .sym = s.index },
                    .addend = if (kind == .TPOFF32) ref.target_offset else @as(i64, ref.target_offset) - 4 - ref.trailing,
                }, .little);
            }
        }
        assert(relocations.end == sh[rela].size);
        for (initialized) |kind| for (data) |d| {
            if (Kind.of(d) != kind) continue;
            const base = l.symbols.get(d.name).?.entry.value;
            const at = sh[l.indices.get(kind)].offset + base;
            try w.splatByteAll(0, at - w.end);
            try w.writeAll(d.bytes);
            for (d.pointers) |p| {
                try relocations.writeStruct(Elf.Rela{
                    .offset = base + p.offset,
                    .info = .{ .type = @backingInt(std.elf.R_X86_64.@"64"), .sym = l.symbols.get(p.target).?.index },
                    .addend = p.target_offset,
                }, .little);
            }
        };
        try w.splatByteAll(0, sh[rela].offset - w.end);
        assert(relocations.end == sh[symtab].offset - sh[rela].offset);
        w.end = sh[symtab].offset;
        try w.splatByteAll(0, @sizeOf(Elf.Sym));
        if (atoms.len != 0) for (targets) |section| {
            try w.writeStruct(std.mem.zeroInit(Elf.Sym, .{
                .info = .{ .bind = .LOCAL, .type = .SECTION },
                .shndx = section,
            }), .little);
        };
        var strings = Writer.fixed(image[sh[strtab].offset..]);
        try strings.writeAll(l.section_names);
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
        if (sh.len > frame and sh[frame].type == std.elf.SHT.X86_64_UNWIND) {
            try w.writeAll(Frames.cie);
            var rel = Writer.fixed(image[sh[rela_frame].offset..]);
            for (atoms) |a| {
                if (a.undefined_rip == null) continue;
                const offset = w.end - sh[frame].offset;
                try Frames.write(&w, offset, 0, a);
                try rel.writeStruct(Elf.Rela{
                    .offset = offset + Frames.pc_offset,
                    .info = .{ .type = @backingInt(std.elf.R_X86_64.PC32), .sym = comptime std.mem.findScalar(u16, &targets, text).? + 1 },
                    .addend = @intCast(l.symbols.get(a.name).?.entry.value),
                }, .little);
            }
            w.end += rel.end;
        }
        assert(w.end == image.len);
    }
};

test "TLS symbols use section offsets, local-exec addends and relocated template pointers" {
    var data = [_]atom.Data{
        .bss("pad", 3, 1),
        .initialized("prefix", .data, "x", 1, &.{}),
        .initialized("ordinary", .data, "AB", 1, &.{}),
        .bss("a:z", 1 << 24, 64),
        .initialized("a:p", .data, "........", 16, &.{.{ .offset = 0, .target = "ordinary", .encoding = .abs64, .target_offset = 1 }}),
    };
    for ([_]usize{ 0, 1, 3, 4 }) |i| data[i].is_tls = true;
    data[4].aliases = &.{"alias"};
    data[4].public = .{ .name = "weak", .weak = true, .order = 0 };
    const image = try link(testing.allocator, &.{.{
        .name = "f",
        .file = "a",
        .line = 1,
        .undefined_rip = 1,
        .code = "............",
        .calls = &.{
            .{ .kind = .tpoff32, .target = "a:z", .offset = 0, .target_offset = 5, .trailing = 0 },
            .{ .kind = .tpoff32, .target = "alias", .offset = 4, .target_offset = 7, .trailing = 0 },
            .{ .kind = .tpoff32, .target = "external", .offset = 8, .target_offset = 2, .trailing = 0 },
        },
    }}, &data);
    defer testing.allocator.free(image);
    try testing.expect(image.len < 4096);
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
    const sh = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
    const strings = image[sh[h.shstrndx].offset..];
    var checked: usize = 0;
    for (sh) |s| {
        const name = std.mem.sliceTo(strings[s.name..], 0);
        if (s.flags.shf.TLS) {
            try testing.expect(s.flags.shf.ALLOC and s.flags.shf.WRITE and !s.flags.shf.EXECINSTR);
            try testing.expect(s.offset % s.addralign == 0);
            if (std.mem.eql(u8, name, ".tbss")) {
                try testing.expect(s.type == .NOBITS and s.size == 64 + (1 << 24) and s.addralign == 64);
            } else {
                try testing.expectEqualStrings(".tdata", name);
                try testing.expect(s.type == .PROGBITS and s.size == 24 and s.addralign == 16);
                try testing.expectEqualStrings("x" ++ @as([15]u8, @splat(0)) ++ "........", image[s.offset..][0..s.size]);
            }
            checked += 1;
        }
        if (s.type != .RELA) continue;
        const table = sh[s.link];
        const syms = std.mem.bytesAsSlice(Elf.Sym, image[table.offset..][0..table.size]);
        const rels = std.mem.bytesAsSlice(Elf.Rela, image[s.offset..][0..s.size]);
        if (std.mem.eql(u8, name, ".rela.text")) {
            try testing.expectEqual(3, rels.len);
            for (rels, 0..) |r, i| {
                const sym = syms[r.info.sym];
                try testing.expect(r.info.type == 23 and r.offset == 4 * i and sym.info.type == .TLS);
                try testing.expectEqual(([_]i64{ 5, 7, 2 })[i], r.addend);
                try testing.expectEqual(([_]u64{ 64, 16, 0 })[i], sym.value);
                try testing.expectEqualStrings(([_][]const u8{ "a:z", "alias", "external" })[i], std.mem.sliceTo(strings[sym.name..], 0));
                try testing.expectEqualStrings(([_][]const u8{ ".tbss", ".tdata", "" })[i], std.mem.sliceTo(strings[sh[sym.shndx].name..], 0));
            }
            for (syms) |sym| {
                if (!std.mem.eql(u8, std.mem.sliceTo(strings[sym.name..], 0), "weak")) continue;
                try testing.expect(sym.info.bind == .WEAK and sym.info.type == .TLS and sym.value == 16 and sym.shndx == syms[rels[1].info.sym].shndx);
                checked += 1;
            }
            checked += 1;
        } else if (std.mem.eql(u8, name, ".rela.tdata")) {
            try testing.expectEqualStrings(".tdata", std.mem.sliceTo(strings[sh[s.info].name..], 0));
            try testing.expectEqual(1, rels.len);
            const r = rels[0];
            try testing.expect(r.info.type == 1 and r.offset == 16 and r.addend == 1);
            try testing.expectEqualStrings("ordinary", std.mem.sliceTo(strings[syms[r.info.sym].name..], 0));
            checked += 1;
        }
    }
    try testing.expectEqual(5, checked);
}

test "TLS rejects mismatched references, static addresses and overflows" {
    const gpa = testing.allocator;
    var d: atom.Data = .bss("x", 4, 4);
    var ref: atom.TextReloc = .{ .kind = .tpoff32, .target = "x", .offset = 0, .target_offset = 0, .trailing = 0 };
    var f: atom.Atom = .{ .name = "f", .file = "a", .line = 1, .code = "........", .calls = (&ref)[0..1] };
    try testing.expectError(error.WrongSymbolKind, link(gpa, &.{f}, &.{d}));
    d.is_tls = true;
    ref.target_offset = 4;
    try testing.expectError(error.InvalidCall, link(gpa, &.{f}, &.{d}));
    ref.target_offset = 0;
    f.calls = &.{ ref, .data("x", 4, 0, 0) };
    try testing.expectError(error.WrongSymbolKind, link(gpa, &.{f}, &.{}));
    f.calls = &.{.call("x", 0)};
    try testing.expectError(error.WrongSymbolKind, link(gpa, &.{f}, &.{d}));
    try testing.expectError(error.WrongSymbolKind, link(gpa, &.{}, &.{ d, .initialized("p", .data, "........", 8, &.{.{ .offset = 0, .target = "x", .encoding = .abs64, .target_offset = 0 }}) }));
    var large: atom.Data = .bss("large", std.math.maxInt(u32), 1);
    large.is_tls = true;
    try testing.expectError(error.ImageTooLarge, link(gpa, &.{}, &.{ large, d }));
}

test "relocations follow local-first symbols and use section-relative offsets" {
    const image = try link(testing.allocator, &.{
        .{ .name = "f", .file = "a", .line = 1, .code = "\xe8....\xe8....\xc3", .calls = &.{
            .call("a:g", 1),
            .call("ext", 6),
        } },
        .{ .name = "a:g", .file = "a", .line = 2, .alignment = 4096, .code = "\xe8....\x8b\x05....\x48\x8d\x05....\xc3", .calls = &.{
            .call("ext", 1),
            .data("a:d", 7, 2, 0),
            .{ .kind = .code_address, .target = "ext", .offset = 14, .target_offset = 0, .trailing = 0 },
        } },
    }, &.{
        .rodata("first", "x", 1),
        .rodata("a:d", "abcd", 16),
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
    try testing.expect(syms[8].shndx == 0 and syms[4].value == 4096);
    try testing.expect(sh[text].addralign == 4096 and sh[text].offset % 4096 == 0);
    try testing.expectEqual(0xe8, image[sh[text].offset + 4096]);
    const ro = sh[syms[5].shndx];
    try testing.expect(ro.addralign == 16 and ro.offset % 16 == 0 and !ro.flags.shf.WRITE);
    try testing.expectEqual(16, syms[5].value);
    try testing.expectEqualStrings("x" ++ @as([15]u8, @splat(0)) ++ "abcd", image[ro.offset..][0..ro.size]);
    try testing.expectEqual(5, rels.len);
    for (rels, [_]u64{ 1, 6, 4097, 4103, 4110 }, [_]u32{ 4, 8, 8, 5, 8 }, [_]u32{ 2, 4, 4, 2, 2 }) |rel, offset, index, kind| {
        try testing.expect(rel.offset == offset and rel.info.sym == index);
        try testing.expectEqual(@as(i64, if (index == 5) -2 else -4), rel.addend);
        try testing.expectEqual(kind, rel.info.type);
    }
}

test "interleaved data has independent section offsets and writable PC32 targets" {
    const image = try link(testing.allocator, &.{.{
        .name = "step",
        .file = "a.zig",
        .line = 1,
        .code = "\x83\x05....\x01\x8b\x05....\xc3",
        .calls = &.{
            .data("a:x", 2, 0, 1),
            .data("y", 9, 3, 0),
        },
    }}, &.{
        .bss("pad", 5, 1),
        .initialized("first", .data, "A", 1, &.{}),
        .rodata("ro", "xyz", 2),
        .bss("y", 1 << 24, 64),
        .initialized("a:x", .data, "BCDE", 8, &.{}),
    });
    defer testing.allocator.free(image);
    try testing.expect(image.len < 4096);
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
    const sh = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
    const strings = image[sh[h.shstrndx].offset..];
    for (sh) |s| {
        if (s.type != .RELA or !std.mem.eql(u8, std.mem.sliceTo(strings[s.name..], 0), ".rela.text")) continue;
        const table = sh[s.link];
        const syms = std.mem.bytesAsSlice(Elf.Sym, image[table.offset..][0..table.size]);
        const rels = std.mem.bytesAsSlice(Elf.Rela, image[s.offset..][0..s.size]);
        try testing.expectEqual(2, rels.len);
        for (rels, 0..) |r, i| {
            const x = syms[r.info.sym];
            const part = sh[x.shndx];
            try testing.expectEqualStrings(if (i == 0) "a:x" else "y", std.mem.sliceTo(strings[x.name..], 0));
            try testing.expectEqualStrings(if (i == 0) ".data" else ".bss", std.mem.sliceTo(strings[part.name..], 0));
            try testing.expect(x.info.type == .OBJECT and (r.info.sym < table.info) == (i == 0));
            try testing.expect(x.info.bind == (if (i == 0) std.elf.STB.LOCAL else std.elf.STB.GLOBAL));
            try testing.expect(part.flags.shf.ALLOC and part.flags.shf.WRITE and !part.flags.shf.EXECINSTR);
            try testing.expect(part.addralign == x.value and part.offset % part.addralign == 0);
            try testing.expectEqual(x.value + x.size, part.size);
            try testing.expectEqual(2, r.info.type);
            if (i == 0) {
                try testing.expect(r.offset == 2 and r.addend == -5);
                try testing.expect(part.type == .PROGBITS and x.value == 8 and x.size == 4);
                try testing.expectEqualStrings("A" ++ @as([7]u8, @splat(0)) ++ "BCDE", image[part.offset..][0..part.size]);
            } else {
                try testing.expect(r.offset == 9 and r.addend == -1);
                try testing.expect(part.type == .NOBITS and x.value == 64 and x.size == 1 << 24);
            }
        }
        return;
    }
    return error.MissingTextRelocations;
}

test "absolute pointers use source section offsets and symbol-relative addends" {
    const image = try link(testing.allocator, &.{.{ .name = "a:f", .file = "a.zig", .line = 7, .code = "\xc3", .calls = &.{} }}, &.{
        .rodata("prefix", "x", 1),
        .initialized("table", .data, "................", 8, &.{
            .{ .offset = 0, .target = "a:f", .encoding = .abs64, .target_offset = 0 },
            .{ .offset = 8, .target = "a:slot", .encoding = .abs64, .target_offset = 8 },
        }),
        .initialized("a:slot", .rodata, "x........", 32, &.{.{ .offset = 1, .target = "zero", .encoding = .abs64, .target_offset = 0xffff_fffe }}),
        .bss("zero", 0xffff_ffff, 64),
    });
    defer testing.allocator.free(image);
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
    const sh = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
    const strings = image[sh[h.shstrndx].offset..];
    var count: usize = 0;
    for (sh) |s| {
        if (s.type != .RELA or s.size == 0) continue;
        const name = std.mem.sliceTo(strings[s.name..], 0);
        if (std.mem.startsWith(u8, name, ".rela.debug")) continue;
        const ro = std.mem.eql(u8, name, ".rela.rodata");
        if (!ro) try testing.expectEqualStrings(".rela.data", name);
        const source = sh[s.info];
        try testing.expectEqualStrings(name[5..], std.mem.sliceTo(strings[source.name..], 0));
        try testing.expect(source.flags.shf.WRITE != ro and source.addralign == @as(u64, if (ro) 32 else 8));
        try testing.expect(s.flags.shf.INFO_LINK and s.entsize == 24 and s.addralign == 8);
        const table = sh[s.link];
        const syms = std.mem.bytesAsSlice(Elf.Sym, image[table.offset..][0..table.size]);
        const rels = std.mem.bytesAsSlice(Elf.Rela, image[s.offset..][0..s.size]);
        try testing.expectEqual(@as(usize, if (ro) 1 else 2), rels.len);
        for (rels, 0..) |r, i| {
            const sym = syms[r.info.sym];
            try testing.expectEqualStrings(if (ro) "zero" else if (i == 0) "a:f" else "a:slot", std.mem.sliceTo(strings[sym.name..], 0));
            try testing.expect((sym.info.bind == .GLOBAL) == ro and (r.info.sym >= table.info) == ro);
            try testing.expectEqual(1, r.info.type);
            try testing.expectEqual(if (ro) 33 else i * 8, r.offset);
            try testing.expectEqual(@as(i64, if (ro) 0xffff_fffe else @intCast(i * 8)), r.addend);
            count += 1;
        }
    }
    try testing.expectEqual(3, count);
}

test "the object writer rejects imported switch table encodings" {
    var ref: atom.TextReloc = .data("table", 2, 0, 0);
    const f: atom.Atom = .{ .name = "f", .file = "a", .line = 1, .code = "\x48\xb8........", .calls = (&ref)[0..1] };
    const table = atom.Data.rodata("table", "........", 8);
    inline for (.{ .abs32s, .abs64 }) |kind| {
        ref.kind = kind;
        try testing.expectError(error.UnsupportedRelocation, link(testing.allocator, &.{f}, &.{table}));
    }
    ref.kind = .data;
    try testing.expectError(error.UnsupportedRelocation, link(testing.allocator, &.{f}, &.{
        .initialized("table", .rodata, "........", 8, &.{.{ .offset = 0, .target = "f", .encoding = .pc32, .target_offset = 0 }}),
    }));
}

test "pointer targets must exist and fit their own atom" {
    var p: atom.Pointer = .{ .offset = 0, .target = "missing", .encoding = .abs64, .target_offset = 0 };
    const d: atom.Data = .initialized("p", .data, "........", 8, (&p)[0..1]);
    const gpa = testing.allocator;
    try testing.expectError(error.MissingSymbol, link(gpa, &.{}, &.{d}));
    const f: atom.Atom = .{ .name = "f", .file = "a", .line = 1, .code = "\xe8....", .calls = &.{.call("missing", 1)} };
    try testing.expectError(error.MissingSymbol, link(gpa, &.{f}, &.{d}));
    p.target = "f";
    p.target_offset = 1;
    try testing.expectError(error.UnsupportedRelocation, link(gpa, &.{f}, &.{d}));
    p.target = "p";
    p.target_offset = 9;
    try testing.expectError(error.InvalidAtom, link(gpa, &.{}, &.{ d, .initialized("next", .data, "x", 1, &.{}) }));
    p.target_offset = 0;
    p.offset = 1;
    try testing.expectError(error.InvalidAtom, link(gpa, &.{}, &.{d}));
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

test "data-only end pointer needs one relocation section and no DWARF" {
    const image = try link(testing.allocator, &.{}, &.{
        .initialized("p", .data, "........", 8, &.{.{ .offset = 0, .target = "p", .encoding = .abs64, .target_offset = 8 }}),
    });
    defer testing.allocator.free(image);
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
    const sh = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
    try testing.expectEqual(10, sh.len);
    const s = sh[9];
    try testing.expect(s.type == .RELA and s.info == rw and s.size == 24);
    const r = std.mem.bytesAsValue(Elf.Rela, image[s.offset..][0..@sizeOf(Elf.Rela)]);
    try testing.expect(r.info.sym == 1 and r.offset == 0 and r.addend == 8);
}

test "data alone needs no compilation unit or section symbols" {
    const image = try link(testing.allocator, &.{}, &.{.rodata("x", "data", 8)});
    defer testing.allocator.free(image);
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
    const sh = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
    try testing.expectEqual(9, sh.len);
    try testing.expect(sh[rw].type == .PROGBITS and sh[rw].size == 0 and sh[rw].addralign == 1);
    try testing.expect(sh[bss].type == .NOBITS and sh[bss].size == 0 and sh[bss].addralign == 1);
    try testing.expectEqual(1, sh[symtab].info);
    try testing.expectEqual(2 * @sizeOf(Elf.Sym), sh[symtab].size);
}

test "BSS alone bounds memory independently of the file" {
    const gpa = testing.allocator;
    const large: atom.Data = .bss("a:z", std.math.maxInt(u32), 8192);
    const image = try link(gpa, &.{}, &.{large});
    defer gpa.free(image);
    try testing.expect(image.len < 1024);
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
    const sh = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
    try testing.expect(sh.len == 9 and sh[text].size == 0 and sh[rodata].size == 0 and sh[rw].size == 0);
    try testing.expect(sh[bss].type == .NOBITS and sh[bss].size == 0xffff_ffff and sh[bss].addralign == 8192);
    try testing.expect(sh[symtab].info == 2 and sh[symtab].size == 2 * @sizeOf(Elf.Sym));
    try testing.expectError(error.ImageTooLarge, link(gpa, &.{}, &.{ large, .bss("extra", 2, 2) }));
}

test "only external symbols may remain unresolved" {
    var ref: atom.TextReloc = .call("a:g", 1);
    const a: atom.Atom = .{ .name = "f", .file = "a", .line = 1, .code = "\xe8....", .calls = (&ref)[0..1] };
    const gpa = testing.allocator;
    try testing.expectError(error.MissingSymbol, link(gpa, &.{a}, &.{}));
    ref.target = "bad\x00name";
    try testing.expectError(error.InvalidCall, link(gpa, &.{a}, &.{}));
    ref.kind = .data;
    ref.target = "a:d";
    try testing.expectError(error.MissingSymbol, link(gpa, &.{a}, &.{}));
    ref.target = "f";
    try testing.expectError(error.WrongSymbolKind, link(gpa, &.{a}, &.{}));
    try testing.expectError(error.DuplicateSymbol, link(gpa, &.{a}, &.{.rodata("f", "x", 1)}));
    try testing.expectError(error.ImageTooLarge, link(gpa, &.{}, &.{.rodata("d", "x", 1 << 63)}));
}
