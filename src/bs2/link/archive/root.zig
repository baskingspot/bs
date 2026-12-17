//! Sequential static ar inputs. Reader and every Member borrow the caller's
//! immutable archive, including across subsequent calls to next. No allocation.

const std = @import("std");
const print = std.debug.print;
const elf = std.elf;
const mem = std.mem;
const testing = std.testing;

pub const Member = struct { name: []const u8, bytes: []const u8 };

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
