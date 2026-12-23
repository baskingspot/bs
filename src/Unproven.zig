//! What `--unproven` prints: the safety checks (`codegen/Checks.zig`) in
//! the program's own files.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const Checks = @import("codegen/Checks.zig");
const diag = @import("diag.zig");
const Frontend = @import("Frontend.zig");
const Incremental = @import("Incremental.zig");
const Zcu = @import("Zcu.zig");

/// A safety check outside the Zig library, one-based as a diagnostic.
pub const Check = struct {
    path: []const u8,
    line: u32,
    column: u32,
    /// What may be wrong where it fails.
    message: []const u8,
    /// Its copies in inlined calls and generic instances, and those the
    /// check remains in.
    copies: u32,
    left: u32,
    /// The index's type, if not `usize`, and the length, if constant.
    index: ?std.lang.Type.Int,
    len: ?u64,
};

/// The checks in the program's own files, in source order.
pub fn own(arena: Allocator, paths: diag.Paths, fe: *const Frontend, zcu: *const Zcu, checks: *const Checks) ![]const Check {
    var out: std.ArrayList(Check) = .empty;
    var path: std.ArrayList(u8) = .empty;
    for (checks.sites.keys(), checks.sites.values()) |site, n| {
        const f = zcu.file(site.file);
        try Incremental.inputPath(arena, &path, fe, f.module, f.sub_path);
        const shown, const in_lib = try paths.display(arena, path.items);
        if (in_lib) continue;
        try out.append(arena, .{
            .path = try arena.dupe(u8, shown),
            .line = site.line + 1,
            .column = site.column + 1,
            .message = Checks.kinds.get(zcu.ip.stringSlice(site.handler)).?,
            .copies = n.copies,
            .left = n.left,
            .index = if (n.bounds) |b| if (b.index) |i| .{ .signedness = i.signedness, .bits = i.bits } else null else null,
            .len = if (n.bounds) |b| b.len else null,
        });
    }
    std.mem.sort(Check, out.items, {}, struct {
        fn before(_: void, a: Check, b: Check) bool {
            return switch (std.mem.order(u8, a.path, b.path)) {
                .lt => true,
                .gt => false,
                .eq => if (a.line != b.line) a.line < b.line else if (a.column != b.column) a.column < b.column else std.mem.lessThan(u8, a.message, b.message),
            };
        }
    }.before);
    return out.items;
}

pub fn print(arena: Allocator, io: Io, checks: []const Check) !void {
    var buf: [4096]u8 = undefined;
    var stderr = Io.File.stderr().writerStreaming(io, &buf);
    try write(arena, io, checks, &stderr.interface);
    try stderr.interface.flush();
}

/// Each check that remains, with its line, then how many do.
pub fn write(arena: Allocator, io: Io, checks: []const Check, w: *Io.Writer) !void {
    var copies: usize = 0;
    var left: usize = 0;
    var places: usize = 0;
    var path: []const u8 = "";
    var lines: std.mem.SplitIterator(u8, .scalar) = undefined;
    var line: u32 = 0;
    var text: ?[]const u8 = null;
    for (checks) |c| {
        copies += c.copies;
        left += c.left;
        if (c.left == 0) continue;
        places += 1;
        if (!std.mem.eql(u8, path, c.path)) {
            path = c.path;
            // A file gone since is still named.
            lines = std.mem.splitScalar(u8, Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 28)) catch "", '\n');
            line = 0;
        }
        while (line < c.line) : (line += 1) text = lines.next();
        try w.print("{s}:{d}:{d}: unproven: {s}", .{ c.path, c.line, c.column, c.message });
        if (c.index) |index| try w.print(", index {c}{d}", .{ @as(u8, if (index.signedness == .signed) 'i' else 'u'), index.bits });
        if (c.len) |len| try w.print(", length {d}", .{len});
        if (c.left != c.copies) try w.print(", in {d} of {d} copies", .{ c.left, c.copies });
        try w.writeByte('\n');
        if (text) |t| try w.print("    {s}\n", .{std.mem.trim(u8, t, " \t\r")});
    }
    try w.print("{d} of {d} checks proven. {d} remain, at {d} places.\n", .{ copies - left, copies, left, places });
}
