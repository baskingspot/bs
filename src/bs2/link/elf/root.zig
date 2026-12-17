//! Static x86_64 Linux image. Only the headers and .text are loaded.

const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const Elf = std.elf.Elf64;
const Io = std.Io;
const Writer = Io.Writer;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const Atom = @import("atom").Atom;
const Rel32 = @import("atom").Rel32;

const start = "\xe8\x00\x00\x00\x00" ++ // call entry
    "\x0f\xb6\xf8" ++ // movzbl %al, %edi
    "\xb8\x3c\x00\x00\x00\x0f\x05"; // exit(edi)
const base = 0x400000;
const text = @sizeOf(Elf.Ehdr) + 2 * @sizeOf(Elf.Phdr);
const first = text + start.len;
const names = "\x00_start\x00.text\x00.symtab\x00.strtab\x00.debug_abbrev\x00.debug_info\x00.debug_line\x00";
const sections = 7;

pub fn link(gpa: Allocator, atoms: []const Atom, entry: []const u8) ![]u8 {
    // Bound the whole text range so every difference fits a signed rel32.
    var offsets: std.StringHashMapUnmanaged(i32) = .empty;
    defer offsets.deinit(gpa);
    var files: Files = .empty;
    defer files.deinit(gpa);
    var entry_file: ?[]const u8 = null;
    var header_size: usize = line_header.len + 1; // file table terminator
    var end: usize = first;
    var strings: usize = names.len;
    for (atoms) |atom| {
        try atom.validate();
        if (atom.code.len > std.math.maxInt(i32) - end or
            atom.name.len >= std.math.maxInt(u32) - strings) return error.ImageTooLarge;
        const slot = try offsets.getOrPut(gpa, atom.name);
        if (slot.found_existing or std.mem.eql(u8, atom.name, "_start")) return error.DuplicateSymbol;
        slot.value_ptr.* = @intCast(end);
        if (std.mem.eql(u8, atom.name, entry)) entry_file = atom.file;
        if (!(try files.getOrPut(gpa, atom.file)).found_existing) {
            if (atom.file.len == 0 or std.mem.findAny(u8, atom.file, "\x00/\\") != null or
                std.mem.eql(u8, atom.file, ".") or std.mem.eql(u8, atom.file, "..")) return error.InvalidAtom;
            header_size += atom.file.len + 4; // NUL, directory, timestamp, size
            if (header_size >= 0xfffffff0) return error.ImageTooLarge;
        }
        end += atom.code.len;
        strings += atom.name.len + 1;
    }
    const cu_name = entry_file orelse return error.MissingSymbol;
    const entry_offset = offsets.get(entry).?;
    const cu_size = 11 + 1 + cu_name.len + 1 + 4 + 8 + 8;
    if (cu_size >= 0xfffffff0) return error.ImageTooLarge;
    const shoff = std.mem.alignForward(usize, end, 8);
    const sym = shoff + sections * @sizeOf(Elf.Shdr);
    const str = sym + (atoms.len + 2) * @sizeOf(Elf.Sym);
    const abbrev = str + strings;
    const info = abbrev + cu_abbrev.len;
    const line = info + cu_size;
    var measure = Writer.Discarding.init(&.{});
    try writeLines(&measure.writer, atoms, &files, @intCast(header_size));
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
        .phnum = 2,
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
    try w.writeStruct(std.mem.zeroInit(Elf.Phdr, .{
        .type = std.elf.PT.GNU_STACK,
        .flags = std.elf.PF{ .R = true, .W = true },
        .@"align" = 16,
    }), .little);

    try w.writeAll(start);
    std.mem.writeInt(i32, image[text + 1 ..][0..4], entry_offset - (text + 5), .little);
    for (atoms) |atom| {
        const at = w.end;
        try w.writeAll(atom.code);
        for (atom.calls) |call| {
            const dest = offsets.get(call.target) orelse return error.MissingSymbol;
            const next: i32 = @intCast(at + call.offset + 4);
            std.mem.writeInt(i32, image[at + call.offset ..][0..4], dest - next, .little);
        }
    }
    try w.splatByteAll(0, shoff - end);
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

    try w.splatByteAll(0, @sizeOf(Elf.Sym));
    try w.writeStruct(function(1, text, start.len), .little);
    var name: usize = names.len;
    var pc: usize = first;
    for (atoms) |atom| {
        try w.writeStruct(function(name, pc, atom.code.len), .little);
        name += atom.name.len + 1;
        pc += atom.code.len;
    }
    try w.writeAll(names);
    for (atoms) |atom| {
        try w.writeAll(atom.name);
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
    try writeLines(&w, atoms, &files, @intCast(header_size));
    assert(w.end == image.len);
    return image;
}

fn section(comptime name: []const u8, offset: usize, end: usize) Elf.Shdr {
    return std.mem.zeroInit(Elf.Shdr, .{
        .name = comptime std.mem.find(u8, names, name).?,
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

fn writeLines(w: *Writer, atoms: []const Atom, files: *const Files, header_size: u32) !void {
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

test "forward and backward calls use the end of each displacement" {
    const gpa = testing.allocator;
    const caller = "\xe8\x00\x00\x00\x00\xe8\x00\x00\x00\x00\xc3";
    const atoms = [_]Atom{
        .{ .name = "before", .file = "a.zig", .line = 1, .code = "\x90\xc3", .calls = &.{} },
        .{ .name = "main", .file = "a.zig", .line = 2, .code = caller, .calls = &.{
            .{ .target = "after", .offset = 1 },
            .{ .target = "before", .offset = 6 },
        } },
        .{ .name = "after", .file = "b.zig", .line = 3, .code = "\xc3", .calls = &.{} },
    };
    const image = try link(gpa, &atoms, "main");
    defer gpa.free(image);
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
                edge.* = .{ .offset = w.end, .target = labels[target] };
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
        var pc = h.entry - load.vaddr + start.len;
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
