//! Static x86_64 Linux image. Separate RX, R and RW pages, BSS last.

const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const Elf = std.elf.Elf64;
const Io = std.Io;
const Writer = Io.Writer;
const Allocator = std.mem.Allocator;
const testing = std.testing;
const builtin = @import("builtin");

const Atom = @import("atom").Atom;
const Data = @import("atom").Data;
const Rel32 = @import("atom").Rel32;
const import_path = @import("import_path");

pub const Startup = enum {
    status,
    error_void,

    fn bytes(mode: Startup) []const u8 {
        const call = "\xe8\x00\x00\x00\x00";
        const exit = "\xb8\x3c\x00\x00\x00\x0f\x05";
        return switch (mode) {
            .status => call ++ "\x0f\xb6\xf8" ++ exit, // movzbl %al, %edi
            // Every error, including the test runner's skip code, exits 1.
            .error_void => call ++ "\x31\xff\x84\xc0\x40\x0f\x95\xc7" ++ exit, // xor edi,edi; test al,al; setne dil
        };
    }
};
const base = 0x400000;
const names = "\x00_start\x00.text\x00.symtab\x00.strtab\x00.debug_abbrev\x00.debug_info\x00.debug_line\x00";
const all_names = names ++ ".rodata\x00.data\x00.bss\x00";
const kinds = [_]Data.Kind{ .rodata, .data, .bss };
const Part = struct { alignment: usize = 0, index: u16 = 0, start: usize = 0, end: usize = 0 };

pub fn link(gpa: Allocator, atoms: []const Atom, entry: []const u8) ![]u8 {
    return linkWithData(gpa, atoms, &.{}, entry);
}

/// The caller owns the returned image. All inputs remain borrowed and symbolic.
pub fn linkWithData(gpa: Allocator, atoms: []const Atom, data: []const Data, entry: []const u8) ![]u8 {
    return linkExecutable(gpa, atoms, data, entry, .status);
}

pub fn linkExecutable(gpa: Allocator, atoms: []const Atom, data: []const Data, entry: []const u8, startup: Startup) ![]u8 {
    const start = startup.bytes();
    var parts: std.enums.EnumArray(Data.Kind, Part) = .initFill(.{});
    for (data) |d| {
        try d.validate();
        if (d.alignment > std.math.maxInt(i32)) return error.ImageTooLarge;
        const part = parts.getPtr(d.kind);
        part.alignment = @max(part.alignment, d.alignment);
    }
    const ro = parts.getPtr(.rodata);
    const rw = parts.getPtr(.data);
    const bss = parts.getPtr(.bss);
    const writable = rw.alignment != 0 or bss.alignment != 0;
    var phnum: u16 = 2;
    if (ro.alignment != 0) phnum += 1;
    if (writable) phnum += 1;
    const text = @sizeOf(Elf.Ehdr) + @as(usize, phnum) * @sizeOf(Elf.Phdr);
    const first = text + start.len;
    const table_names: []const u8 = if (data.len == 0) names else all_names;
    // Bound the whole loaded range so every difference fits a signed rel32.
    const Location = struct { start: i32, size: u32 };
    var offsets: std.StringHashMapUnmanaged(Location) = .empty;
    defer offsets.deinit(gpa);
    var files: Files = .empty;
    defer files.deinit(gpa);
    var entry_file: ?[]const u8 = null;
    var header_size: usize = line_header.len + 1; // file table terminator
    var end: usize = first;
    var strings: usize = table_names.len;
    for (atoms) |atom| {
        try atom.validate();
        if (atom.code.len > std.math.maxInt(i32) - end or
            atom.name.len >= std.math.maxInt(u32) - strings) return error.ImageTooLarge;
        const slot = try offsets.getOrPut(gpa, atom.name);
        if (slot.found_existing or std.mem.eql(u8, atom.name, "_start")) return error.DuplicateSymbol;
        slot.value_ptr.* = .{ .start = @intCast(end), .size = @intCast(atom.code.len) };
        if (std.mem.eql(u8, atom.name, entry)) entry_file = atom.file;
        if (!(try files.getOrPut(gpa, atom.file)).found_existing) {
            if (!import_path.canonical(atom.file)) return error.InvalidAtom;
            header_size += atom.file.len + 4; // NUL, directory, timestamp, size
            if (header_size >= 0xfffffff0) return error.ImageTooLarge;
        }
        end += atom.code.len;
        strings += atom.name.len + 1;
    }
    var sections: u16 = 7;
    var loaded = end;
    var file_end = end;
    for (kinds) |kind| {
        const part = parts.getPtr(kind);
        if (part.alignment == 0) continue;
        part.index = sections;
        sections += 1;
        const new_page = kind != .bss or rw.alignment == 0;
        const alignment = if (new_page) @max(4096, part.alignment) else part.alignment;
        loaded = std.mem.alignForward(usize, base + loaded, alignment) - base;
        part.start = loaded;
        for (data) |d| {
            if (d.kind != kind) continue;
            loaded = std.mem.alignForward(usize, base + loaded, d.alignment) - base;
            if (loaded > std.math.maxInt(i32) or d.size() > std.math.maxInt(i32) - loaded or
                d.name.len >= std.math.maxInt(u32) - strings) return error.ImageTooLarge;
            const slot = try offsets.getOrPut(gpa, d.name);
            if (slot.found_existing or std.mem.eql(u8, d.name, "_start")) return error.DuplicateSymbol;
            slot.value_ptr.* = .{ .start = @intCast(loaded), .size = @intCast(d.size()) };
            loaded += d.size();
            strings += d.name.len + 1;
        }
        part.end = loaded;
        if (kind != .bss) file_end = loaded;
    }
    const entry_offset = (offsets.get(entry) orelse return error.MissingSymbol).start;
    const cu_name = entry_file orelse return error.WrongSymbolKind;
    const cu_size = 11 + 1 + cu_name.len + 1 + 4 + 8 + 8;
    if (cu_size >= 0xfffffff0) return error.ImageTooLarge;
    const shoff = std.mem.alignForward(usize, file_end, 8);
    const sym = shoff + sections * @sizeOf(Elf.Shdr);
    const str = sym + (atoms.len + data.len + 2) * @sizeOf(Elf.Sym);
    const abbrev = str + strings;
    const info = abbrev + cu_abbrev.len;
    const line = info + cu_size;
    // Avoid a virtual drain for every opcode and LEB128 byte while sizing.
    var scratch: [256]u8 = undefined;
    var measure = Writer.Discarding.init(&scratch);
    try writeLines(&measure.writer, atoms, &files, @intCast(header_size), first);
    const line_size = measure.fullCount() + 4;
    if (line_size >= 0xfffffff0) return error.ImageTooLarge;

    const image = try gpa.alloc(u8, line + line_size);
    errdefer gpa.free(image);
    var w = Writer.fixed(image);
    try w.writeStruct(Elf.Ehdr{
        .ident = .{ .class = .@"64", .data = .@"2LSB", .version = 1, .osabi = .NONE, .abiversion = 0 },
        .type = .EXEC,
        .machine = .X86_64,
        .version = 1,
        .entry = base + text,
        .phoff = @sizeOf(Elf.Ehdr),
        .shoff = shoff,
        .flags = .{ .int = 0 },
        .ehsize = @sizeOf(Elf.Ehdr),
        .phentsize = @sizeOf(Elf.Phdr),
        .phnum = phnum,
        .shentsize = @sizeOf(Elf.Shdr),
        .shnum = sections,
        .shstrndx = 3, // Share .strtab between section and symbol names.
    }, .little);
    try w.writeStruct(Elf.Phdr{
        .type = .LOAD,
        .flags = .{ .R = true, .X = true },
        .offset = 0,
        .vaddr = base,
        .paddr = base,
        .filesz = end,
        .memsz = end,
        .@"align" = 4096,
    }, .little);
    if (ro.index != 0) try w.writeStruct(Elf.Phdr{
        .type = .LOAD,
        .flags = .{ .R = true },
        .offset = ro.start,
        .vaddr = base + ro.start,
        .paddr = base + ro.start,
        .filesz = ro.end - ro.start,
        .memsz = ro.end - ro.start,
        .@"align" = 4096,
    }, .little);
    if (writable) {
        const at = if (rw.index != 0) rw.start else bss.start;
        try w.writeStruct(Elf.Phdr{
            .type = .LOAD,
            .flags = .{ .R = true, .W = true },
            .offset = at,
            .vaddr = base + at,
            .paddr = base + at,
            .filesz = rw.end - rw.start,
            .memsz = loaded - at,
            .@"align" = 4096,
        }, .little);
    }
    try w.writeStruct(std.mem.zeroInit(Elf.Phdr, .{
        .type = std.elf.PT.GNU_STACK,
        .flags = std.elf.PF{ .R = true, .W = true },
        .@"align" = 16,
    }), .little);

    try w.writeAll(start);
    std.mem.writeInt(i32, image[text + 1 ..][0..4], entry_offset - @as(i32, @intCast(text + 5)), .little);
    for (atoms) |atom| {
        const at = w.end;
        try w.writeAll(atom.code);
        for (atom.calls) |ref| {
            const dest = offsets.get(ref.target) orelse return error.MissingSymbol;
            if ((dest.start >= end) != (ref.kind == .data)) return error.WrongSymbolKind;
            if (ref.target_offset >= dest.size) return error.InvalidCall;
            const next: i32 = @intCast(at + ref.offset + 4 + ref.trailing);
            const target = dest.start + @as(i32, @intCast(ref.target_offset));
            std.mem.writeInt(i32, image[at + ref.offset ..][0..4], target - next, .little);
        }
    }
    for ([_]Data.Kind{ .rodata, .data }) |kind| for (data) |d| {
        if (d.kind != kind) continue;
        const at: usize = @intCast(offsets.get(d.name).?.start);
        try w.splatByteAll(0, at - w.end);
        try w.writeAll(d.bytes);
    };
    try w.splatByteAll(0, shoff - file_end);
    try w.splatByteAll(0, @sizeOf(Elf.Shdr));
    var code = section(".text", text, end);
    code.flags.shf = .{ .ALLOC = true, .EXECINSTR = true };
    code.addr = base + text;
    try w.writeStruct(code, .little);
    var symbols = section(".symtab", sym, str);
    symbols.type = .SYMTAB;
    symbols.link = 3;
    symbols.info = 1; // Only the null symbol is local.
    symbols.addralign = 8;
    symbols.entsize = @sizeOf(Elf.Sym);
    try w.writeStruct(symbols, .little);
    var table = section(".strtab", str, abbrev);
    table.type = .STRTAB;
    try w.writeStruct(table, .little);
    try w.writeStruct(section(".debug_abbrev", abbrev, info), .little);
    try w.writeStruct(section(".debug_info", info, line), .little);
    try w.writeStruct(section(".debug_line", line, image.len), .little);
    inline for (kinds) |kind| {
        const part = parts.get(kind);
        if (part.index != 0) {
            var sh = section("." ++ @tagName(kind), part.start, part.end);
            sh.flags.shf = .{ .ALLOC = true, .WRITE = kind != .rodata };
            if (kind == .bss) sh.type = .NOBITS;
            sh.addr = base + part.start;
            sh.addralign = part.alignment;
            try w.writeStruct(sh, .little);
        }
    }

    try w.splatByteAll(0, @sizeOf(Elf.Sym));
    try w.writeStruct(function(1, text, start.len), .little);
    var name: usize = table_names.len;
    var pc: usize = first;
    for (atoms) |atom| {
        try w.writeStruct(function(name, pc, atom.code.len), .little);
        name += atom.name.len + 1;
        pc += atom.code.len;
    }
    for (data) |d| {
        const at: usize = @intCast(offsets.get(d.name).?.start);
        try w.writeStruct(Elf.Sym{
            .name = @intCast(name),
            .info = .{ .bind = .GLOBAL, .type = .OBJECT },
            .other = .{ .visibility = .DEFAULT },
            .shndx = parts.get(d.kind).index,
            .value = base + at,
            .size = d.size(),
        }, .little);
        name += d.name.len + 1;
    }
    try w.writeAll(table_names);
    for (atoms) |atom| {
        try w.writeAll(atom.name);
        try w.writeByte(0);
    }
    for (data) |d| {
        try w.writeAll(d.name);
        try w.writeByte(0);
    }
    try w.writeAll(cu_abbrev);
    try w.writeInt(u32, @intCast(cu_size - 4), .little);
    try w.writeInt(u16, 4, .little); // DWARF version
    try w.writeInt(u32, 0, .little); // abbrev offset
    try w.writeAll("\x08\x01"); // address size, abbreviation
    try w.writeAll(cu_name);
    try w.writeByte(0);
    try w.writeInt(u32, 0, .little); // stmt_list
    try w.writeInt(u64, base + first, .little);
    try w.writeInt(u64, base + end, .little);
    try w.writeInt(u32, @intCast(line_size - 4), .little);
    try writeLines(&w, atoms, &files, @intCast(header_size), first);
    assert(w.end == image.len);
    return image;
}

fn section(comptime name: []const u8, offset: usize, end: usize) Elf.Shdr {
    return std.mem.zeroInit(Elf.Shdr, .{
        .name = comptime std.mem.find(u8, all_names, name).?,
        .type = .PROGBITS,
        .offset = offset,
        .size = end - offset,
        .addralign = 1,
    });
}

fn function(name: usize, offset: usize, size: usize) Elf.Sym {
    return .{
        .name = @intCast(name),
        .info = .{ .bind = .GLOBAL, .type = .FUNC },
        .other = .{ .visibility = .DEFAULT },
        .shndx = 1,
        .value = base + offset,
        .size = size,
    };
}

// One compilation unit connects the address range to the line program.
const cu_abbrev = "\x01\x11\x00" ++ // compile_unit, no children
    "\x03\x08\x10\x17" ++ // name: string, stmt_list: sec_offset
    "\x11\x01\x12\x01" ++ // low_pc and high_pc: addr
    "\x00\x00\x00";

// DWARF 4 file numbers start at one, in order of first use in .text.
const Files = std.array_hash_map.String(void);
const line_header = "\x01\x01\x01\xfb\x0e\x0d" ++ // min instruction, max ops, is_stmt, line base/range, opcode base
    "\x00\x01\x01\x01\x01\x00\x00\x00\x01\x00\x00\x01" ++ // standard opcode operand counts
    "\x00"; // no include directories

fn writeLines(w: *Writer, atoms: []const Atom, files: *const Files, header_size: u32, first: usize) !void {
    try w.writeInt(u16, 4, .little);
    try w.writeInt(u32, header_size, .little);
    try w.writeAll(line_header);
    for (files.keys()) |name| {
        try w.writeAll(name);
        try w.writeAll("\x00\x00\x00\x00");
    }
    try w.writeByte(0);
    try w.writeAll("\x00\x09\x02"); // set_address
    try w.writeInt(u64, base + first, .little);
    var file: usize = 1;
    var line: i64 = 1;
    for (atoms) |atom| {
        if (!std.mem.eql(u8, files.keys()[file - 1], atom.file)) {
            const next = files.getIndex(atom.file).? + 1;
            try w.writeByte(4); // set_file
            try w.writeLeb128(next);
            file = next;
        }
        try w.writeByte(3); // advance_line
        try w.writeLeb128(@as(i64, atom.line) - line);
        line = atom.line;
        try w.writeByte(1); // copy
        try w.writeByte(2); // advance_pc
        try w.writeLeb128(atom.code.len);
    }
    try w.writeAll("\x00\x01\x01"); // end_sequence
}

test "DWARF file names preserve canonical package paths" {
    const a = testing.allocator;
    var main: Atom = .{ .name = "main", .file = "a/.../b\\c.zig", .line = 1, .code = "\xc3", .calls = &.{} };
    const image = try link(a, &.{main}, "main");
    defer a.free(image);
    try testing.expect(std.mem.find(u8, image, "a/.../b\\c.zig\x00\x00\x00\x00") != null);
    for ([_][]const u8{ "", ".", "..", "/a", "a/", "a//b", "a/./b", "a/../b", "a/..", "a\x00b", "a:b", "std:", "std:../x", "std:std:x" }) |bad| {
        main.file = bad;
        try testing.expectError(error.InvalidAtom, link(a, &.{main}, "main"));
    }
}

test "forward and backward calls use the end of each displacement" {
    const gpa = testing.allocator;
    const caller = "\xe8\x00\x00\x00\x00\xe8\x00\x00\x00\x00\xc3";
    const atoms = [_]Atom{
        .{ .name = "before", .file = "a.zig", .line = 1, .code = "\x90\xc3", .calls = &.{} },
        .{ .name = "main", .file = "a.zig", .line = 2, .code = caller, .calls = &.{
            .{ .target = "after", .offset = 1, .kind = .call },
            .{ .target = "before", .offset = 6, .kind = .call },
        } },
        .{ .name = "after", .file = "b.zig", .line = 3, .code = "\xc3", .calls = &.{} },
    };
    const image = try link(gpa, &atoms, "main");
    defer gpa.free(image);
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
    try testing.expectEqual(2, h.phnum);
    try testing.expectEqual(7, h.shnum);
    try testing.expect(std.mem.find(u8, image, "\x90\xc3\xe8\x06\x00\x00\x00\xe8\xf4\xff\xff\xff\xc3\xc3") != null);
    try testing.expectError(error.MissingSymbol, link(gpa, atoms[0..2], "main"));
    try testing.expectError(error.DuplicateSymbol, link(gpa, &.{ atoms[0], atoms[0] }, "before"));
}

test "generated calls reach the named function in shuffled ELF layouts" {
    const seed = 0xe1f;
    var rng: std.Random.DefaultPrng = .init(seed);
    const random = rng.random();
    const labels = [_][]const u8{ "a", "ab", "abc", "b", "c", "d", "e", "f" };
    for (0..64) |layout| {
        errdefer print("seed {x}, layout {d}\n", .{ seed, layout });
        var atoms: [labels.len]Atom = undefined;
        var code: [labels.len][128]u8 = undefined;
        var calls: [labels.len][8]Rel32 = undefined;
        for (&atoms, 0..) |*atom, i| {
            var w = Writer.fixed(&code[i]);
            // Mark each function start with mov al, id, independently of its name.
            try w.writeAll(&.{ 0xb0, @intCast(i) });
            const edges = calls[i][0..random.intRangeAtMost(usize, 3, calls[i].len)];
            for (edges, 0..) |*edge, j| {
                // A ring guarantees both directions in every order. Repeat its
                // edge after a self-call, then vary the remaining targets.
                const target = switch (j) {
                    0, 2 => (i + 1) % labels.len,
                    1 => i,
                    else => random.uintLessThan(usize, labels.len),
                };
                try w.splatByteAll(0x90, random.int(u3));
                try w.writeByte(0xe8);
                edge.* = .{ .offset = w.end, .target = labels[target], .kind = .call };
                try w.splatByteAll(0xcc, 4);
            }
            try w.writeByte(0xc3);
            atom.* = .{ .name = labels[i], .file = "a.zig", .line = 1, .code = w.buffered(), .calls = edges };
        }
        var shuffled = atoms;
        random.shuffle(Atom, &shuffled);
        const image = try link(testing.allocator, &shuffled, labels[0]);
        defer testing.allocator.free(image);

        // Walk the loaded instructions, without using linker offsets or call.offset.
        const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
        const load = std.mem.bytesAsValue(Elf.Phdr, image[h.phoff..][0..@sizeOf(Elf.Phdr)]);
        const bytes = image[load.offset..][0..load.filesz];
        var pc = h.entry - load.vaddr + Startup.status.bytes().len;
        var addresses: [labels.len]i64 = undefined;
        for (shuffled) |atom| {
            try testing.expectEqual(0xb0, bytes[pc]);
            const id = bytes[pc + 1];
            try testing.expectEqualStrings(atom.name, labels[id]);
            addresses[id] = @intCast(pc);
            pc += atom.code.len;
        }
        try testing.expectEqual(bytes.len, pc);
        try testing.expectEqual(addresses[0], try callDestination(bytes, h.entry - load.vaddr));
        for (addresses, atoms) |address, atom| {
            pc = @intCast(address + 2);
            for (atom.calls, 0..) |edge, j| {
                errdefer print("caller {s}, call {d}\n", .{ atom.name, j });
                while (bytes[pc] == 0x90) pc += 1;
                const dest = try callDestination(bytes, pc);
                const target = std.mem.findScalar(i64, &addresses, dest) orelse return error.NotFunctionStart;
                try testing.expectEqualStrings(edge.target, labels[target]);
                pc += 5;
            }
            try testing.expectEqual(0xc3, bytes[pc]);
        }
    }
}

fn callDestination(bytes: []const u8, pc: usize) !i64 {
    try testing.expectEqual(0xe8, bytes[pc]);
    const displacement = std.mem.readInt(i32, bytes[pc + 1 ..][0..4], .little);
    return @as(i64, @intCast(pc + 5)) + displacement;
}

const load_atom: Atom = .{
    .name = "main",
    .file = "a.zig",
    .line = 1,
    .code = "\x8a\x05\xcc\xcc\xcc\xcc\xc3", // mov data(%rip), %al; ret
    .calls = &.{.{ .target = "answer", .offset = 2, .kind = .data }},
};

test "code and data share one namespace but have distinct uses" {
    const a = testing.allocator;
    const d: Data = .{ .name = "answer", .bytes = "x", .alignment = 1 };
    try testing.expectError(error.MissingSymbol, link(a, &.{load_atom}, "main"));
    try testing.expectError(error.WrongSymbolKind, linkWithData(a, &.{load_atom}, &.{d}, "answer"));
    try testing.expectError(error.DuplicateSymbol, linkWithData(a, &.{load_atom}, &.{ d, d }, "main"));
    for ([_][]const u8{ "_start", "main" }) |name| {
        try testing.expectError(error.DuplicateSymbol, linkWithData(a, &.{load_atom}, &.{.{ .name = name, .bytes = "x", .alignment = 1 }}, "main"));
    }
    for ([_]usize{ 0, 3, 12 }) |alignment| {
        try testing.expectError(error.InvalidAtom, linkWithData(a, &.{load_atom}, &.{.{ .name = "answer", .bytes = "x", .alignment = alignment }}, "main"));
    }
    var bad = load_atom;
    bad.calls = &.{.{ .target = "answer", .offset = 2, .kind = .call }};
    try testing.expectError(error.WrongSymbolKind, linkWithData(a, &.{bad}, &.{d}, "main"));
    bad.calls = &.{.{ .target = "main", .offset = 2, .kind = .data }};
    try testing.expectError(error.WrongSymbolKind, link(a, &.{bad}, "main"));
    bad.calls = &.{.{ .target = "answer", .offset = 2, .kind = .data, .target_offset = 1 }};
    try testing.expectError(error.InvalidCall, linkWithData(a, &.{bad}, &.{ d, .{ .name = "next", .bytes = "y", .alignment = 1 } }, "main"));
}

test "decoded RIP target matches the aligned object and read-only mapping" {
    for ([_]usize{ 1, 2, 16, 4096, 8192 }) |alignment| {
        var load = load_atom;
        load.calls = &.{.{ .target = "answer", .offset = 2, .kind = .data, .target_offset = 1 }};
        const image = try linkWithData(testing.allocator, &.{load}, &.{
            .{ .name = "pad", .bytes = "abc", .alignment = 1 },
            .{ .name = "answer", .bytes = "\xad\x01", .alignment = alignment },
        }, "main");
        defer testing.allocator.free(image);
        const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
        try testing.expectEqual(3, h.phnum);
        const ph = std.mem.bytesAsSlice(Elf.Phdr, image[h.phoff..][0 .. h.phnum * h.phentsize]);
        const rx = ph[0];
        const ro = ph[1];
        try testing.expect(rx.type == .LOAD and rx.flags.R and rx.flags.X and !rx.flags.W);
        try testing.expect(ro.type == .LOAD and ro.flags.R and !ro.flags.X and !ro.flags.W);
        try testing.expectEqual(0, ro.vaddr % 4096);
        try testing.expectEqual(0, ro.offset % 4096);
        try testing.expect(rx.vaddr + rx.memsz <= ro.vaddr);
        const payload = image[ro.offset..][0..ro.filesz];
        try testing.expectEqualStrings("abc", payload[0..3]);
        var pos: usize = 3;
        while ((ro.vaddr + pos) % alignment != 0) : (pos += 1) try testing.expectEqual(0, payload[pos]);
        try testing.expectEqualStrings("\xad\x01", payload[pos..]);

        const bytes = image[rx.offset..][0..rx.filesz];
        const pc: usize = @intCast(try callDestination(bytes, h.entry - rx.vaddr));
        try testing.expectEqualStrings("\x8a\x05", bytes[pc..][0..2]);
        const disp = std.mem.readInt(i32, bytes[pc + 2 ..][0..4], .little);
        const next: i64 = @intCast(rx.vaddr + pc + 6);
        try testing.expect(next + disp == ro.vaddr + pos + 1);

        const sh = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. h.shnum * h.shentsize]);
        const strings = image[sh[h.shstrndx].offset..][0..sh[h.shstrndx].size];
        const symtab = sh[2];
        const syms = std.mem.bytesAsSlice(Elf.Sym, image[symtab.offset..][0..symtab.size]);
        const object = syms[syms.len - 1];
        try testing.expectEqualStrings("answer", std.mem.sliceTo(strings[object.name..], 0));
        try testing.expect(object.info.type == .OBJECT and object.info.bind == .GLOBAL);
        try testing.expectEqual(ro.vaddr + pos, object.value);
        try testing.expectEqual(2, object.size);
        const section_header = sh[object.shndx];
        try testing.expectEqualStrings(".rodata", std.mem.sliceTo(strings[section_header.name..], 0));
        const flags = section_header.flags.shf;
        try testing.expect(flags.ALLOC and !flags.WRITE and !flags.EXECINSTR);
        try testing.expectEqual(ro.vaddr, section_header.addr);
        try testing.expectEqual(ro.offset, section_header.offset);
        try testing.expectEqual(ro.filesz, section_header.size);
        try testing.expectEqual(alignment, section_header.addralign);
    }
}

test "interleaved input groups by permission; only memory pays for BSS alignment and size" {
    const a = testing.allocator;
    const image = try linkWithData(a, &.{load_atom}, &.{
        .{ .name = "answer", .kind = .bss, .bss_size = 5, .alignment = 8192 },
        .{ .name = "x", .kind = .data, .bytes = "abc", .alignment = 1 },
        .{ .name = "constant", .bytes = "z", .alignment = 1 },
        .{ .name = "large", .kind = .bss, .bss_size = 1 << 24, .alignment = 16 },
        .{ .name = "y", .kind = .data, .bytes = "de", .alignment = 8 },
    }, "main");
    defer a.free(image);
    try testing.expect(image.len < 12288);
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..64]);
    try testing.expectEqual(4, h.phnum);
    const ph = std.mem.bytesAsSlice(Elf.Phdr, image[64..288]);
    for (ph[0..3], [_]u32{ 5, 4, 6 }, [_]usize{ 0, 4096, 8192 }) |p, flags, offset| {
        try testing.expectEqual(std.elf.PT.LOAD, p.type);
        try testing.expectEqual(flags, @as(u32, @bitCast(p.flags)));
        try testing.expectEqual(offset, p.offset);
        try testing.expectEqual(0x400000 + offset, p.vaddr);
    }
    try testing.expectEqual(10, ph[2].filesz);
    try testing.expectEqual(8192 + 16 + (1 << 24), ph[2].memsz);
    try testing.expectEqualStrings("abc\x00\x00\x00\x00\x00de", image[8192..8202]);
    try testing.expectEqual(8208, h.shoff);
    const sh = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. h.shnum * h.shentsize]);
    const strings = image[sh[3].offset..][0..sh[3].size];
    try testing.expectEqualStrings(".data", std.mem.sliceTo(strings[sh[8].name..], 0));
    try testing.expectEqualStrings(".bss", std.mem.sliceTo(strings[sh[9].name..], 0));
    try testing.expect(sh[8].type == .PROGBITS and sh[9].type == .NOBITS);
    for (sh[8..10], [_]usize{ 8, 8192 }) |s, alignment| {
        try testing.expectEqual(3, @as(u64, @bitCast(s.flags)));
        try testing.expectEqual(alignment, s.addralign);
    }
    const syms = std.mem.bytesAsSlice(Elf.Sym, image[sh[2].offset..][0..sh[2].size]);
    for (syms[3..], [_]u16{ 9, 8, 7, 9, 8 }, [_]usize{ 0x404000, 0x402000, 0x401000, 0x404010, 0x402008 }) |s, index, addr| {
        try testing.expectEqual(index, s.shndx);
        try testing.expectEqual(addr, s.value);
    }
    try testing.expectEqual(1 << 24, syms[6].size);
    const pc: usize = @intCast(try callDestination(image, 288));
    const disp = std.mem.readInt(i32, image[pc + 2 ..][0..4], .little);
    try testing.expectEqual(0x404000, @as(i64, @intCast(0x400000 + pc + 6)) + disp);
    try testing.expectError(error.ImageTooLarge, linkWithData(a, &.{load_atom}, &.{
        .{ .name = "answer", .kind = .bss, .bss_size = std.math.maxInt(usize), .alignment = 1 },
    }, "main"));
}

test "Linux zeroes and permits stores in BSS with and without initialized data" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const data = [_]Data{
        .{ .name = "answer", .kind = .bss, .bss_size = 8193, .alignment = 1 },
        .{ .name = "prefix", .kind = .data, .bytes = "abc", .alignment = 1 },
    };
    for (1..3) |count| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var f = load_atom;
        // Read the first byte, store 42 at the far end, add it back.
        f.code = "\x8a\x05....\xc6\x05....\x2a\x02\x05....\xc3";
        f.calls = &.{
            .{ .kind = .data, .target = "answer", .offset = 2 },
            .{ .kind = .data, .target = "answer", .offset = 8, .target_offset = 8192, .trailing = 1 },
            .{ .kind = .data, .target = "answer", .offset = 15, .target_offset = 8192 },
        };
        const image = try linkWithData(a, &.{f}, data[0..count], "main");
        try testing.expect(image.len < 8192);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "app", .data = image, .flags = .{ .permissions = .executable_file } });
        const result = try std.process.run(a, testing.io, .{ .argv = &.{"./app"}, .cwd = .{ .dir = tmp.dir } });
        try testing.expectEqual(std.process.Child.Term{ .exited = 42 }, result.term);
    }
}

test "Linux loads through a function call and a RIP-relative byte read" {
    if (builtin.os.tag != .linux or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const image = try linkWithData(a, &.{
        load_atom,
        .{
            .name = "caller",
            .file = "a.zig",
            .line = 2,
            .code = "\xe8\x00\x00\x00\x00\x02\x05\x00\x00\x00\x00\xc3", // call main; add delta(%rip), %al; ret
            .calls = &.{ .{ .target = "main", .offset = 1, .kind = .call }, .{ .target = "delta", .offset = 7, .kind = .data } },
        },
    }, &.{ .{ .name = "delta", .bytes = "\x07", .alignment = 1 }, .{ .name = "answer", .bytes = "\xad", .alignment = 64 } }, "caller");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "app", .data = image, .flags = .{ .permissions = .executable_file } });
    const result = try std.process.run(a, testing.io, .{ .argv = &.{"./app"}, .cwd = .{ .dir = tmp.dir } });
    try testing.expectEqual(std.process.Child.Term{ .exited = 180 }, result.term);
}
