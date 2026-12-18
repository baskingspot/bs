//! DWARF 4 for contiguous text. File names and line rows stay borrowed.

const std = @import("std");
const Io = std.Io;
const Writer = Io.Writer;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const Atom = @import("atom").Atom;
const import_path = @import("import_path");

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

    pub fn addFile(d: *Dwarf, gpa: Allocator, file: []const u8) !void {
        if (d.files.contains(file)) return;
        if (!import_path.canonical(file)) return error.InvalidAtom;
        const size = d.header_size + file.len + 4; // NUL, directory, timestamp, size
        if (size >= 0xfffffff0) return error.ImageTooLarge;
        try d.files.putNoClobber(gpa, file, {});
        d.header_size = @intCast(size);
    }

    pub fn measure(d: *Dwarf, atoms: []const Atom, name: []const u8) !void {
        const size = 11 + 1 + name.len + 1 + 4 + 8 + 8;
        if (size >= 0xfffffff0) return error.ImageTooLarge;
        d.info_size = @intCast(size);
        // Avoid a virtual drain for every opcode and LEB128 byte while sizing.
        var scratch: [256]u8 = undefined;
        var counter = Writer.Discarding.init(&scratch);
        try writeLines(&counter.writer, atoms, &d.files, d.header_size, 0);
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
    for (atoms) |atom| {
        if (!std.mem.eql(u8, files.keys()[file - 1], atom.file)) {
            const next = files.getIndex(atom.file).? + 1;
            try w.writeByte(4); // set_file
            try w.writeLeb128(next);
            file = next;
        }
        try writeRow(w, &line, atom.line);
        var offset: usize = 0;
        for (atom.rows orelse &.{}) |row| {
            try w.writeByte(2); // advance_pc
            try w.writeLeb128(row.offset - offset);
            offset = row.offset;
            try writeRow(w, &line, atom.line + row.line_delta);
        }
        try w.writeByte(2); // advance_pc
        try w.writeLeb128(atom.code.len - offset);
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
    for (atoms) |a| try d.addFile(testing.allocator, a.file);
    try d.measure(&atoms, "a.zig");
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
