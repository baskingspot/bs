//! Static ar archives. Reader and every Member borrow the caller's
//! immutable archive, including across subsequent calls to next. Reading allocates nothing.

const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const elf = std.elf;
const Io = std.Io;
const mem = std.mem;
const testing = std.testing;

pub const Member = struct { name: []const u8, bytes: []const u8 };

pub const Indexed = struct {
    name: []const u8,
    bytes: []const u8,
    exports: []const []const u8,

    fn long(m: Indexed) bool {
        return m.name.len >= 16 or mem.findScalar(u8, m.name, ' ') != null;
    }
};

/// Borrow members and their ordered definitions until return. The caller owns
/// the deterministic archive. Bound the entire image to GNU 32-bit offsets.
pub fn write(gpa: mem.Allocator, members: []const Indexed) ![]u8 {
    const prefix = elf.ARMAG.len + @sizeOf(elf.ar_hdr);
    const limit = std.math.maxInt(u32);
    var size: usize = 4;
    var count: usize = 0;
    var names: usize = 0;
    var total: usize = prefix;
    for (members) |m| {
        if (m.bytes.len > limit or m.name.len > limit) return error.ImageTooLarge;
        if (m.name.len == 0 or mem.findAny(u8, m.name, "/\n\x00") != null) return error.InvalidMemberName;
        if (m.long()) names += m.name.len + 2;
        total += @sizeOf(elf.ar_hdr) + m.bytes.len + m.bytes.len % 2;
        if (names + total > limit) return error.ImageTooLarge;
        count += m.exports.len;
        for (m.exports) |name| {
            if (name.len > limit or size + 5 + name.len > limit) return error.ImageTooLarge;
            if (name.len == 0 or mem.findScalar(u8, name, 0) != null) return error.InvalidSymbol;
            size += 4 + name.len + 1;
        }
    }
    // GNU ar counts the final NUL padding in the index, but excludes the
    // newline after an odd object. Offsets point to the member header.
    size += size % 2;
    names += names % 2;
    if (names != 0) total += @sizeOf(elf.ar_hdr) + names;
    if (total + size > limit) return error.ImageTooLarge;
    const bytes = try gpa.alloc(u8, total + size);
    errdefer gpa.free(bytes);
    var w = Io.Writer.fixed(bytes);
    const record = "{s: <16}{d: <12}{d: <6}{d: <6}{o: <8}{d: <10}`\n";
    try w.writeAll(elf.ARMAG);
    try w.print(record, .{ "/", 0, 0, 0, 0, size });
    try w.writeInt(u32, @intCast(count), .big);
    var offsets = Io.Writer.fixed(try w.writableSlice(count * 4));
    for (members) |m| for (m.exports) |name| {
        try w.writeAll(name);
        try w.writeByte(0);
    };
    if (w.end % 2 != 0) try w.writeByte(0);
    if (names != 0) {
        try w.print(record, .{ "//", 0, 0, 0, 0, names });
        for (members) |m| if (m.long()) try w.print("{s}/\n", .{m.name});
        if (w.end % 2 != 0) try w.writeByte('\n');
    }
    var at: usize = 0;
    for (members) |m| {
        for (m.exports) |_| try offsets.writeInt(u32, @intCast(w.end), .big);
        var buf: [16]u8 = undefined;
        const name = if (m.long()) blk: {
            const ref = try mem.print(&buf, "/{d}", .{at});
            at += m.name.len + 2;
            break :blk ref;
        } else try mem.print(&buf, "{s}/", .{m.name});
        try w.print(record, .{ name, 0, 0, 0, 0o644, m.bytes.len });
        try w.writeAll(m.bytes);
        if (m.bytes.len % 2 != 0) try w.writeByte('\n');
    }
    assert(w.end == bytes.len);
    return bytes;
}

pub const Reader = struct {
    remaining: []const u8,
    names: ?[]const u8,

    pub fn init(bytes: []const u8) error{ ThinArchive, InvalidArchive }!Reader {
        if (mem.startsWith(u8, bytes, elf.ARMAG_THIN)) return error.ThinArchive;
        return .{ .remaining = mem.cutPrefix(u8, bytes, elf.ARMAG) orelse return error.InvalidArchive, .names = null };
    }

    /// Visit members in file order, skipping symbol indexes and the GNU name
    /// table. An invalid record ends iteration; earlier members remain valid.
    pub fn next(r: *Reader) error{InvalidArchive}!?Member {
        errdefer r.remaining = "";
        while (r.remaining.len != 0) {
            const len = @sizeOf(elf.ar_hdr);
            if (r.remaining.len < len) return error.InvalidArchive;
            const h = mem.bytesAsValue(elf.ar_hdr, r.remaining[0..len]);
            if (!mem.eql(u8, &h.ar_fmag, elf.ARFMAG)) return error.InvalidArchive;
            const size = try decimal(mem.trimEnd(u8, &h.ar_size, " "));
            const body = r.remaining[len..];
            if (size > body.len) return error.InvalidArchive;
            var bytes = body[0..size];
            r.remaining = body[size..];
            if (size % 2 != 0) {
                // GNU ar pads with newline, Zig's linker with NUL.
                if (r.remaining.len == 0 or (r.remaining[0] != '\n' and r.remaining[0] != 0)) return error.InvalidArchive;
                r.remaining = r.remaining[1..];
            }

            if (h.isSymtab() or h.isSymtab64()) continue;
            if (h.isStrtab()) {
                if (r.names != null) return error.InvalidArchive;
                r.names = bytes;
                continue;
            }
            var name = mem.trimEnd(u8, &h.ar_name, " ");
            if (mem.cutPrefix(u8, name, "#1/")) |digits| {
                // BSD includes the entire padded name in the member size.
                const n = try decimal(digits);
                if (n > bytes.len) return error.InvalidArchive;
                name = mem.trimEnd(u8, bytes[0..n], "\x00");
                bytes = bytes[n..];
            } else if (mem.cutPrefix(u8, name, "/")) |digits| {
                const table = r.names orelse return error.InvalidArchive;
                const at = try decimal(digits);
                if (at >= table.len or (at != 0 and !mem.endsWith(u8, table[0..at], "/\n"))) return error.InvalidArchive;
                const end = mem.findScalarPos(u8, table, at, '\n') orelse return error.InvalidArchive;
                name = mem.cutSuffix(u8, table[at..end], "/") orelse return error.InvalidArchive;
            } else {
                name = mem.cutSuffix(u8, name, "/") orelse name;
            }
            if (name.len == 0 or mem.findScalar(u8, name, 0) != null) return error.InvalidArchive;
            if (mem.eql(u8, name, "__.SYMDEF") or mem.eql(u8, name, "__.SYMDEF SORTED") or
                mem.eql(u8, name, "__.SYMDEF_64") or mem.eql(u8, name, "__.SYMDEF_64 SORTED")) continue;
            return .{ .name = name, .bytes = bytes };
        }
        return null;
    }
};

fn decimal(field: []const u8) error{InvalidArchive}!usize {
    if (mem.findScalar(u8, field, '_') != null) return error.InvalidArchive;
    return std.fmt.parseUnsigned(usize, field, 10) catch return error.InvalidArchive;
}

fn header(comptime name: []const u8, comptime size: []const u8) *const [60]u8 {
    return std.fmt.comptimePrint("{s: <48}{s: <10}`\n", .{ name, size });
}

test "GNU index preserves export order and points at the object header" {
    const bytes = try write(testing.allocator, &.{.{ .name = "bs2.o", .bytes = "abc", .exports = &.{ "sum", "bias" } }});
    defer testing.allocator.free(bytes);
    // 8 magic + 60 header + 4 count + 8 offsets + 9 names + 1 pad = 90.
    try testing.expectEqualStrings("!<arch>\n/               0           0     0     0       22        `\n" ++
        "\x00\x00\x00\x02\x00\x00\x00\x5a\x00\x00\x00\x5asum\x00bias\x00\x00" ++
        "bs2.o/          0           0     0     644     3         `\nabc\n", bytes);
}

test "no exports still emits a zero-count index and even objects have no padding" {
    const bytes = try write(testing.allocator, &.{.{ .name = "bs2.o", .bytes = "xy", .exports = &.{} }});
    defer testing.allocator.free(bytes);
    try testing.expectEqualStrings("4         `\n\x00\x00\x00\x00bs2.o/", bytes[56..78]);
    try testing.expectEqualStrings("2         `\nxy", bytes[120..]);
}

test "reject ambiguous symbol names" {
    for ([_][]const u8{ "", "a\x00b" }) |name| {
        try testing.expectError(error.InvalidSymbol, write(testing.allocator, &.{.{ .name = "x.o", .bytes = "xy", .exports = &.{name} }}));
    }
}

test "index skips unexported members and distinguishes duplicate names across padding" {
    const members = [_]Indexed{
        .{ .name = "same.o", .bytes = "a", .exports = &.{"x"} },
        .{ .name = "123456789012345.o", .bytes = "abc", .exports = &.{} },
        .{ .name = "same.o", .bytes = "cd", .exports = &.{ "x", "y" } },
    };
    const bytes = try write(testing.allocator, &members);
    defer testing.allocator.free(bytes);
    // 68 + 22 index + 60 + 20 names = 170. Skip 62 and 64 to reach 296.
    try testing.expectEqualStrings("\x00\x00\x00\x03\x00\x00\x00\xaa\x00\x00\x01\x28\x00\x00\x01\x28x\x00x\x00y\x00", bytes[68..90]);
    var r = try Reader.init(bytes);
    for (members) |m| try testing.expectEqualDeep(Member{ .name = m.name, .bytes = m.bytes }, (try r.next()).?);
    try testing.expectEqual(null, try r.next());
}

test "GNU indexes, out-of-order long names, odd padding and duplicate members" {
    const data = "!<arch>\n" ++ header("/", "0") ++ header("/SYM64/", "0") ++
        header("//", "19") ++ "one.o/\ntwo long.o/\n\n" ++ header("/7", "3") ++ "abc\n" ++
        header("x.o/", "1") ++ "z\x00" ++ header("/0", "0") ++ header("x.o/", "2") ++ "xy";
    var r = try Reader.init(data);
    const first = (try r.next()).?;
    try testing.expectEqualDeep(Member{ .name = "x.o", .bytes = "z" }, (try r.next()).?);
    try testing.expectEqualDeep(Member{ .name = "one.o", .bytes = "" }, (try r.next()).?);
    try testing.expectEqualDeep(Member{ .name = "x.o", .bytes = "xy" }, (try r.next()).?);
    try testing.expectEqual(null, try r.next());
    try testing.expectEqualDeep(Member{ .name = "two long.o", .bytes = "abc" }, first);
    try testing.expect(first.name.ptr == data[195..].ptr);
    try testing.expect(first.bytes.ptr == data[268..].ptr);
}

test "BSD names exclude NUL padding and preserve the first object byte" {
    const data = "!<arch>\n" ++ header("__.SYMDEF SORTED", "0") ++ header("#1/12", "12") ++
        "__.SYMDEF\x00\x00\x00" ++ header("#1/5", "7") ++ "a b\x00\x00\x00X\n" ++
        header("__.SYMDEF.o", "0");
    var r = try Reader.init(data);
    try testing.expectEqualDeep(Member{ .name = "a b", .bytes = "\x00X" }, (try r.next()).?);
    try testing.expectEqualDeep(Member{ .name = "__.SYMDEF.o", .bytes = "" }, (try r.next()).?);
    try testing.expectEqual(null, try r.next());
}

test "only complete record boundaries are valid prefixes" {
    const data = "!<arch>\n" ++ header("x/", "3") ++ "abc\n" ++ header("y/", "2") ++ "yz";
    try testing.expectError(error.ThinArchive, Reader.init("!<thin>\n"));
    for (0..data.len + 1) |n| {
        if (n < 8) {
            try testing.expectError(error.InvalidArchive, Reader.init(data[0..n]));
            continue;
        }
        var r = try Reader.init(data[0..n]);
        if (n >= 72) try testing.expectEqualStrings("abc", (try r.next()).?.bytes);
        if (n == data.len) try testing.expectEqualStrings("yz", (try r.next()).?.bytes);
        if (n != 8 and n != 72 and n != data.len) try testing.expectError(error.InvalidArchive, r.next());
        try testing.expectEqual(null, try r.next());
    }
}

test "reject malformed records and references" {
    for ([_][]const u8{
        header("x", ""),
        header("x", "+0"),
        header("x", "-1"),
        header("x", "0_0"),
        header("x", "9999999999"),
        header("x", "0")[0..58] ++ "!\n",
        header("x", "1") ++ "a!",
        header("", "0"),
        header("#1/3", "2") ++ "ab",
        header("#1/3", "3") ++ "a\x00b\n",
        header("/0", "0"),
        header("//", "4") ++ "ab/\n" ++ header("/1", "0"),
        header("//", "4") ++ "ab/\n" ++ header("/4", "0"),
        header("//", "4") ++ "ab/\n" ++ header("/999999999999999", "0"),
        header("//", "4") ++ "abcd" ++ header("/0", "0"),
        header("//", "4") ++ "abc\n" ++ header("/0", "0"),
    }) |record| {
        errdefer print("record: {s}\n", .{record});
        var buf: [256]u8 = undefined;
        var r = try Reader.init(try mem.print(&buf, "!<arch>\n{s}", .{record}));
        try testing.expectError(error.InvalidArchive, r.next());
    }
}
