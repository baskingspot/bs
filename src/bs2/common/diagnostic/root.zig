//! A compile error as the session hands it to the driver. All strings and
//! notes are borrowed.

const std = @import("std");
const Io = std.Io;
const testing = std.testing;

const Diagnostic = @This();

at: Site,
message: []const u8,
notes: []const Note = &.{},
/// The compilation's `@compileLog` output, on one of its errors.
compile_log: []const u8 = "",

pub const Note = struct { at: Site, message: []const u8 };

/// One-based line and byte column, and byte offsets into the file.
pub const Site = struct {
    file: []const u8,
    line: u32 = 1,
    column: u32 = 1,
    span: Span = .{ .start = 0, .main = 0, .end = 0 },

    pub const Span = struct { start: u32, main: u32, end: u32 };

    /// Uses Zig string escapes, also for the field separator, so that a
    /// program can split the line.
    pub fn format(site: Site, w: *Io.Writer) Io.Writer.Error!void {
        var parts = std.mem.splitScalar(u8, site.file, ':');
        try std.zig.stringEscape(parts.first(), w);
        while (parts.next()) |part| {
            try w.writeAll("\\x3a");
            try std.zig.stringEscape(part, w);
        }
        try w.print(":{d}:{d}", .{ site.line, site.column });
    }
};

pub fn write(d: Diagnostic, w: *Io.Writer) Io.Writer.Error!void {
    try w.print("{f}: error: {s}\n", .{ d.at, d.message });
    var notes = d.notes;
    while (notes.len != 0) {
        const note = notes[0];
        var count: usize = 1;
        for (notes[1..]) |next| {
            if (next.at.line != note.at.line or next.at.column != note.at.column or
                !std.mem.eql(u8, next.at.file, note.at.file) or !std.mem.eql(u8, next.message, note.message)) break;
            count += 1;
        }
        try w.print("{f}: note: {s}", .{ note.at, note.message });
        if (count > 1) try w.print(" ({d} times)", .{count});
        try w.writeByte('\n');
        notes = notes[count..];
    }
    if (d.compile_log.len != 0) try w.print("\nCompile Log Output:\n{s}", .{d.compile_log});
}

test "an escaped path stays in one field, and only adjacent equal notes are counted together" {
    const file = "é:\\n\n\r\t\x1b\xff:";
    const note: Note = .{ .at = .{ .file = file, .line = 2, .column = 3 }, .message = "here" };
    const other: Note = .{ .at = .{ .file = "other", .line = 2, .column = 3 }, .message = "here" };
    const d: Diagnostic = .{ .at = .{ .file = file, .column = 7 }, .message = "syntax error", .notes = &.{ note, note, other, note }, .compile_log = "log\n" };
    const escaped = "é\\x3a\\\\n\\n\\r\\t\\x1b\\xff\\x3a";
    var buf: [256]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    try d.write(&w);
    try testing.expectEqualStrings(escaped ++ ":1:7: error: syntax error\n" ++ escaped ++ ":2:3: note: here (2 times)\nother:2:3: note: here\n" ++
        escaped ++ ":2:3: note: here\n\nCompile Log Output:\nlog\n", w.buffered());
}
