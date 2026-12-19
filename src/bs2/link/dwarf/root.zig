//! DWARF 4 for contiguous text. File names and line rows stay borrowed.

const std = @import("std");
const Io = std.Io;
const Writer = Io.Writer;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const Atom = @import("atom").Atom;
const import_path = @import("import_path");

/// x86_64 .eh_frame for naked functions that explicitly end the caller chain.
/// One shared CIE, then fixed-size FDEs in text order. The initial location
/// is PC-relative, either bound by the executable or relocated by the linker.
pub const Frames = struct {
    pub const cie = "\x14\x00\x00\x00\x00\x00\x00\x00" ++
        "\x01zR\x00\x01\x78\x10\x01\x1b" ++ // code scale 1, data scale -8, RIP, pcrel sdata4
        "\x0c\x07\x08\x90\x01\x00\x00"; // CFA = RSP + 8, RIP at CFA - 8
    pub const stride = 24;
    pub const pc_offset = 8;

    pub fn count(atoms: []const Atom) usize {
        var n: usize = 0;
        for (atoms) |a| n += @intFromBool(a.undefined_rip != null);
        return n;
    }

    pub fn write(w: *Writer, offset: usize, delta: i32, a: Atom) !void {
        try w.writeInt(u32, stride - 4, .little);
        try w.writeInt(u32, @intCast(offset + 4), .little); // distance back to CIE
        try w.writeInt(i32, delta, .little);
        try w.writeInt(u32, @intCast(a.code.len), .little);
        try w.writeByte(0); // no augmentation data
        if (a.undefined_rip.? == 0) {
            try w.splatByteAll(0, 5); // DW_CFA_nop, no location change at entry
        } else {
            try w.writeByte(0x04); // DW_CFA_advance_loc4
            try w.writeInt(u32, @intCast(a.undefined_rip.?), .little);
        }
        try w.writeAll("\x07\x10"); // DW_CFA_undefined RIP
    }
};

pub const Dwarf = struct {
    files: Files,
    header_size: u32,
    info_size: u32,
    line_size: u32,

    pub const empty: Dwarf = .{
        .files = .empty,
        .header_size = line_header.len + 1, // file table terminator
        .info_size = 0,
        .line_size = 0,
    };

    pub fn deinit(d: *Dwarf, gpa: Allocator) void {
        d.files.deinit(gpa);
        d.* = undefined;
    }

    pub fn addFiles(d: *Dwarf, gpa: Allocator, atom: Atom) !void {
        try d.addFile(gpa, atom.file);
        for (atom.locations orelse &.{}) |loc| try d.addFile(gpa, loc.file);
    }

    fn addFile(d: *Dwarf, gpa: Allocator, file: []const u8) !void {
        if (d.files.contains(file)) return;
        if (!import_path.canonical(file)) return error.InvalidAtom;
        const size = d.header_size + file.len + 4; // NUL, directory, timestamp, size
        if (size >= 0xfffffff0) return error.ImageTooLarge;
        try d.files.putNoClobber(gpa, file, {});
        d.header_size = @intCast(size);
    }

    pub fn measure(d: *Dwarf, atoms: []const Atom, name: []const u8, low: usize) !void {
        const size = 11 + 1 + name.len + 1 + 4 + 8 + 8;
        if (size >= 0xfffffff0) return error.ImageTooLarge;
        d.info_size = @intCast(size);
        // Avoid a virtual drain for every opcode and LEB128 byte while sizing.
        var scratch: [256]u8 = undefined;
        var counter = Writer.Discarding.init(&scratch);
        try writeLines(&counter.writer, atoms, &d.files, d.header_size, low);
        const lines = counter.fullCount() + 4;
        if (lines >= 0xfffffff0) return error.ImageTooLarge;
        d.line_size = @intCast(lines);
    }

    /// Section-relative field offsets for linkers that must relocate these bytes.
    pub const abbrev_offset = 6;
    pub fn stmtList(d: *const Dwarf) u32 {
        return d.info_size - 20;
    }

    pub fn setAddress(d: *const Dwarf) u32 {
        return 10 + d.header_size + 3;
    }

    pub fn write(d: *const Dwarf, w: *Writer, atoms: []const Atom, name: []const u8, low: u64, high: u64) !void {
        try w.writeAll(cu_abbrev);
        try w.writeInt(u32, d.info_size - 4, .little);
        try w.writeInt(u16, 4, .little);
        try w.writeInt(u32, 0, .little); // abbrev offset
        try w.writeAll("\x08\x01"); // address size, abbreviation
        try w.writeAll(name);
        try w.writeByte(0);
        try w.writeInt(u32, 0, .little); // stmt_list
        try w.writeInt(u64, low, .little);
        try w.writeInt(u64, high, .little);
        try w.writeInt(u32, d.line_size - 4, .little);
        try writeLines(w, atoms, &d.files, d.header_size, low);
    }

    // One compilation unit connects the address range to the line program.
    pub const cu_abbrev = "\x01\x11\x00" ++ // compile_unit, no children
        "\x03\x08\x10\x17" ++ // name: string, stmt_list: sec_offset
        "\x11\x01\x12\x01" ++ // low_pc and high_pc: addr
        "\x00\x00\x00";
};

// DWARF 4 file numbers start at one, in order of first use in .text.
const Files = std.array_hash_map.String(void);
const line_header = "\x01\x01\x01\xfb\x0e\x0d" ++ // min instruction, max ops, is_stmt, line base/range, opcode base
    "\x00\x01\x01\x01\x01\x00\x00\x00\x01\x00\x00\x01" ++ // standard opcode operand counts
    "\x00"; // no include directories

/// Inverse of writeLines for one unrelocated bs2 text section. The ELF
/// reader groups helpers into spans, so partition by byte count, not symbol.
/// Return the set_address operand offset. The arena owns the changes; file
/// names borrow the object bytes. Discard the spans on failure.
pub fn readLines(arena: Allocator, bytes: []const u8, atoms: []Atom) !usize {
    if (bytes.len < 10) return error.InvalidLines;
    var r = Io.Reader.fixed(bytes);
    if (try r.takeInt(u32, .little) != bytes.len - 4 or try r.takeInt(u16, .little) != 4) return error.InvalidLines;
    const header = try r.takeInt(u32, .little);
    if (header < line_header.len or header > r.bufferedLen()) return error.InvalidLines;
    var h = Io.Reader.fixed(try r.take(header));
    if (!std.mem.eql(u8, try h.take(line_header.len), line_header)) return error.InvalidLines;
    var files: std.ArrayList([]const u8) = .empty;
    while (try h.peekByte() != 0) {
        const name = try h.takeSentinel(0);
        if (!import_path.canonical(name) or try h.takeInt(u24, .little) != 0) return error.InvalidLines;
        try files.append(arena, name);
    }
    if (h.bufferedLen() != 1 or !std.mem.eql(u8, try r.take(3), "\x00\x09\x02")) return error.InvalidLines;
    const address = r.seek;
    if (try r.takeInt(u64, .little) != 0) return error.InvalidLines;
    var file: usize = 1;
    var line: i64 = 1;
    for (atoms) |*a| {
        var changes: std.ArrayList(Atom.Location) = .empty;
        var offset: usize = 0;
        while (offset < a.code.len) {
            if (try r.peekByte() == 4) {
                r.toss(1);
                file = try r.takeLeb128(u32);
            }
            if (file == 0 or file > files.items.len or try r.takeByte() != 3) return error.InvalidLines;
            line += try r.takeLeb128(i33);
            if (line < 1 or line > std.math.maxInt(u32) or try r.takeByte() != 1) return error.InvalidLines;
            const name = files.items[file - 1];
            if (offset == 0) {
                a.file = name;
                a.line = @intCast(line);
            } else try changes.append(arena, .{ .offset = offset, .file = name, .line = @intCast(line) });
            if (try r.takeByte() != 2) return error.InvalidLines;
            const advance = try r.takeLeb128(u32);
            if (advance == 0 or advance > a.code.len - offset) return error.InvalidLines;
            offset += advance;
        }
        a.locations = changes.items;
    }
    if (!std.mem.eql(u8, r.buffered(), "\x00\x01\x01")) return error.InvalidLines;
    return address;
}

fn setFile(w: *Writer, files: *const Files, file: *usize, name: []const u8) !void {
    if (std.mem.eql(u8, files.keys()[file.* - 1], name)) return;
    file.* = files.getIndex(name).? + 1;
    try w.writeByte(4);
    try w.writeLeb128(file.*);
}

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
    try w.writeInt(u64, first, .little);
    var file: usize = 1;
    var line: i64 = 1;
    var pc = first;
    for (atoms, 0..) |atom, i| {
        try setFile(w, files, &file, atom.file);
        try writeRow(w, &line, atom.line);
        var offset: usize = 0;
        for (atom.rows orelse &.{}) |row| {
            try w.writeByte(2); // advance_pc
            try w.writeLeb128(row.offset - offset);
            offset = row.offset;
            try writeRow(w, &line, atom.line + row.line_delta);
        }
        for (atom.locations orelse &.{}) |loc| {
            try w.writeByte(2);
            try w.writeLeb128(loc.offset - offset);
            offset = loc.offset;
            try setFile(w, files, &file, loc.file);
            try writeRow(w, &line, loc.line);
        }
        try w.writeByte(2); // advance_pc
        const end = pc + atom.code.len;
        const next = if (i + 1 < atoms.len) try atoms[i + 1].place(end, std.math.maxInt(usize)) else end;
        try w.writeLeb128(next - pc - offset);
        pc = next;
    }
    try w.writeAll("\x00\x01\x01"); // end_sequence
}

fn writeRow(w: *Writer, line: *i64, next: i64) !void {
    try w.writeByte(3); // advance_line
    try w.writeLeb128(next - line.*);
    line.* = next;
    try w.writeByte(1); // copy
}

test "line rows switch files, move backwards and end at the text boundary" {
    const atoms = [_]Atom{
        .{ .name = "a", .file = "a.zig", .line = 9, .code = "abc", .calls = &.{} },
        .{ .name = "b", .file = "b.zig", .line = 2, .code = "xy", .calls = &.{} },
        .{ .name = "c", .file = "a.zig", .line = 3, .code = "z", .calls = &.{} },
    };
    var d: Dwarf = .empty;
    defer d.deinit(testing.allocator);
    for (atoms) |a| try d.addFiles(testing.allocator, a);
    try d.measure(&atoms, "a.zig", 0);
    var buf: [256]u8 = undefined;
    var w = Writer.fixed(&buf);
    try d.write(&w, &atoms, "a.zig", 42, 48);
    try testing.expectEqual(Dwarf.cu_abbrev.len + d.info_size + d.line_size, w.end);
    try testing.expectEqualSlices(u8, &.{
        0, 9, 2, 42, 0, 0, 0, 0, 0,    0, 0,
        3, 8, 1, 2,  3, 4, 2, 3, 0x79, 1, 2,
        2, 4, 1, 3,  1, 1, 2, 1, 0,    1, 1,
    }, buf[w.end - 33 .. w.end]);
}
