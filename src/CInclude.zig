//! Where Clang and Aro look for the headers that C includes. A depfile
//! lists the files a compile opened, but not the places it looked before:
//! a header that appears in one of those changes what the source means.
//! `missing` finds them, so that a record (`ToolRecord`) can say which
//! files must not exist.
//!
//! The names come from the text of the files the compile read, those in
//! skipped `#if` branches and comments too: one name too many costs a
//! `stat`. The names in an `#if` count, since `__has_include`'s answer
//! changes with a new header too, and so do macros that are a name. A name
//! that macros paste together is known only from the file it found, so a
//! `__has_include` of one that finds nothing goes unseen.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

pub const File = struct { path: []const u8, bytes: []const u8 };

const Dir = struct { path: []const u8, framework: bool = false };
const Kind = enum { include, embed };

/// The search directories of a command line, absolute, in search order.
const Search = struct {
    quoted: []const Dir,
    /// `-I`, then the system directories, then `-idirafter`'s.
    angled: []const Dir,
    embed: []const Dir,
    /// `-include` and `-imacros` files.
    forced: []const []const u8,

    fn parse(arena: Allocator, cwd: []const u8, argv: []const []const u8) !Search {
        const Group = enum { quoted, user, user_framework, system, system_framework, after, embed, forced };
        // An option that starts with another goes before it.
        const flags = [_]struct { []const u8, Group }{
            .{ "-iframeworkwithsysroot", .system_framework }, .{ "-iframework", .system_framework },
            .{ "-iwithsysroot", .system },                    .{ "-isystem", .system },
            .{ "-idirafter", .after },                        .{ "-iquote", .quoted },
            .{ "-include", .forced },                         .{ "-imacros", .forced },
            .{ "--embed-dir=", .embed },                      .{ "--embed-dir", .embed },
            .{ "-I", .user },                                 .{ "-F", .user_framework },
        };
        var groups: std.EnumArray(Group, std.ArrayList(Dir)) = .initFill(.empty);
        var forced: std.ArrayList([]const u8) = .empty;
        var system: std.StringHashMapUnmanaged(void) = .empty;
        var i: usize = 0;
        while (i < argv.len) : (i += 1) for (flags) |flag| {
            var value = std.mem.cutPrefix(u8, argv[i], flag[0]) orelse continue;
            if (value.len == 0) {
                i += 1;
                if (i == argv.len) break;
                value = argv[i];
            }
            if (flag[1] == .forced) {
                try forced.append(arena, value);
                break;
            }
            const path = try Io.Dir.path.resolveAlloc(arena, &.{ cwd, value });
            if (flag[1] == .system or flag[1] == .after) try system.put(arena, path, {});
            try groups.getPtr(flag[1]).append(arena, .{ .path = path, .framework = flag[1] == .user_framework or flag[1] == .system_framework });
            break;
        };
        var angled: std.ArrayList(Dir) = .empty;
        for ([_]Group{ .user, .user_framework, .system, .system_framework, .after }) |group| for (groups.get(group).items) |dir| {
            // As Clang: `-I` of a system directory changes nothing.
            if (group == .user and system.contains(dir.path)) continue;
            try angled.append(arena, dir);
        };
        return .{ .quoted = groups.get(.quoted).items, .angled = angled.items, .embed = groups.get(.embed).items, .forced = forced.items };
    }
};

/// The files that would have been read had they existed, for a compile with
/// `argv` that read `files`. Of a missing directory, the directory. A
/// header that appeared while the compile ran, which it may have missed, is
/// one too: it exists now, and changed after `fresh_ns`.
pub fn missing(arena: Allocator, io: Io, cwd: []const u8, argv: []const []const u8, files: []const File, fresh_ns: i96) ![]const []const u8 {
    var f: Finder = .{ .arena = arena, .io = io, .search = try .parse(arena, cwd, argv), .fresh_ns = fresh_ns };
    for (files) |file| try f.read.put(arena, file.path, {});
    for (f.search.forced) |name| try f.look(.{ .name = name, .from = try Io.Dir.path.join(arena, &.{ cwd, "-include" }), .quoted = true });
    for (files) |file| {
        const text = try scan(arena, file.bytes);
        for (text.names) |n| try f.look(.{ .name = n.text, .from = file.path, .quoted = n.quoted, .after_from = n.after_from, .kind = n.kind });
        // By every name that finds a file the compile read.
        if (text.computed) for (files) |found| for (f.search.angled) |dir| {
            const rest = std.mem.cutPrefix(u8, found.path, dir.path) orelse continue;
            const name = std.mem.cutPrefix(u8, rest, "/") orelse continue;
            try f.look(.{ .name = name, .from = file.path, .quoted = true });
        };
    }
    return f.found.keys();
}

const Finder = struct {
    arena: Allocator,
    io: Io,
    search: Search,
    fresh_ns: i96,
    read: std.StringHashMapUnmanaged(void) = .empty,
    /// Whether each path is there, by path.
    there: std.StringHashMapUnmanaged(bool) = .empty,
    found: std.array_hash_map.String(void) = .empty,

    const Look = struct {
        name: []const u8,
        /// The file with the include.
        from: []const u8,
        quoted: bool,
        /// `#include_next`: the search starts after the directory that has
        /// `from`.
        after_from: bool = false,
        kind: Kind = .include,
    };

    fn look(f: *Finder, l: Look) !void {
        if (l.name.len == 0 or std.mem.findScalar(u8, l.name, 0) != null) return;
        if (Io.Dir.path.isAbsolute(l.name)) {
            _ = try f.at(l.name);
            return;
        }
        const angled = if (l.kind == .embed) f.search.embed else f.search.angled;
        if (l.after_from) {
            const start = for (angled, 0..) |dir, i| {
                const path = try Io.Dir.path.join(f.arena, &.{ dir.path, l.name });
                if (std.mem.eql(u8, path, l.from)) break i + 1;
            } else 0;
            return f.walk(angled[start..], l.name);
        }
        if (l.quoted) {
            if (try f.at(try Io.Dir.path.join(f.arena, &.{ Io.Dir.path.dirname(l.from) orelse "/", l.name }))) return;
            for (f.search.quoted) |dir| if (try f.at(try Io.Dir.path.join(f.arena, &.{ dir.path, l.name }))) return;
        }
        return f.walk(angled, l.name);
    }

    fn walk(f: *Finder, dirs: []const Dir, name: []const u8) !void {
        for (dirs) |dir| {
            if (!dir.framework) {
                if (try f.at(try Io.Dir.path.join(f.arena, &.{ dir.path, name }))) return;
                continue;
            }
            const slash = std.mem.findScalar(u8, name, '/') orelse continue;
            for ([_][]const u8{ "Headers", "PrivateHeaders" }) |headers| {
                const bundle = try f.arena.print("{s}.framework", .{name[0..slash]});
                if (try f.at(try Io.Dir.path.join(f.arena, &.{ dir.path, bundle, headers, name[slash + 1 ..] }))) return;
            }
        }
    }

    /// Whether the compile read `path`, so that it looked no further. A
    /// file that is there but was not read is one of a skipped branch.
    fn at(f: *Finder, path: []const u8) !bool {
        const gop = try f.there.getOrPut(f.arena, path);
        if (!gop.found_existing) {
            const read = f.read.contains(try Io.Dir.path.resolveAlloc(f.arena, &.{path}));
            gop.value_ptr.* = read;
            if (!read) {
                const st = Io.Dir.cwd().statFile(f.io, path, .{}) catch null;
                // A directory of that name is no header, and is there to stay.
                if (st == null)
                    try f.found.put(f.arena, try f.firstMissing(path), {})
                else if (st.?.kind != .directory and st.?.ctime.toNanoseconds() >= f.fresh_ns)
                    try f.found.put(f.arena, path, {});
            }
        }
        return gop.value_ptr.*;
    }

    /// `path`, or its first directory that does not exist: most names of a
    /// libc's subdirectories then share one.
    fn firstMissing(f: *Finder, path: []const u8) ![]const u8 {
        var first = path;
        while (Io.Dir.path.dirname(first)) |parent| : (first = parent) {
            _ = Io.Dir.cwd().statFile(f.io, parent, .{}) catch continue;
            break;
        }
        return first;
    }
};

const Name = struct { text: []const u8, quoted: bool, after_from: bool = false, kind: Kind = .include };

/// The names that `text`'s directives include or ask for, and whether one
/// includes a name that is not in it.
fn scan(arena: Allocator, text: []const u8) !struct { names: []const Name, computed: bool } {
    var names: std.ArrayList(Name) = .empty;
    var computed = false;
    var at: usize = 0;
    while (std.mem.findScalarPos(u8, text, at, '#')) |hash| {
        const word_start = skipBlank(text, hash + 1);
        var word_end = word_start;
        while (word_end < text.len and (std.ascii.isAlphanumeric(text[word_end]) or text[word_end] == '_')) word_end += 1;
        at = @max(word_end, hash + 1);
        const Directive = enum { include, include_next, import, embed, @"if", elif, define };
        const directive = std.meta.stringToEnum(Directive, text[word_start..word_end]) orelse continue;
        var line = text[word_end..lineEnd(text, word_end)];
        switch (directive) {
            .include, .include_next, .import, .embed => {
                if (delimited(line, skipBlank(line, 0))) |n| {
                    try names.append(arena, .{ .text = n.text, .quoted = n.quoted, .after_from = directive == .include_next, .kind = if (directive == .embed) .embed else .include });
                } else computed = true;
            },
            // `#define HEADER <header.h>`.
            .define => {
                line = std.mem.trimEnd(u8, line, " \t\r");
                const start = std.mem.findAny(u8, line, "<\"") orelse continue;
                const n = delimited(line, start) orelse continue;
                if (n.end == line.len) try names.append(arena, .{ .text = n.text, .quoted = n.quoted });
            },
            .@"if", .elif => {
                const next = std.mem.find(u8, line, "_next") != null;
                const embed = std.mem.find(u8, line, "embed") != null;
                var from: usize = 0;
                while (std.mem.findAnyPos(u8, line, from, "<\"")) |start| {
                    const n = delimited(line, start) orelse {
                        from = start + 1;
                        continue;
                    };
                    from = n.end;
                    try names.append(arena, .{ .text = n.text, .quoted = n.quoted });
                    if (next) try names.append(arena, .{ .text = n.text, .quoted = n.quoted, .after_from = true });
                    if (embed) try names.append(arena, .{ .text = n.text, .quoted = n.quoted, .kind = .embed });
                }
            },
        }
    }
    return .{ .names = names.items, .computed = computed };
}

/// The name that starts with its delimiter at `start`.
fn delimited(line: []const u8, start: usize) ?struct { text: []const u8, quoted: bool, end: usize } {
    if (start >= line.len) return null;
    const close: u8 = switch (line[start]) {
        '"' => '"',
        '<' => '>',
        else => return null,
    };
    const end = std.mem.findScalarPos(u8, line, start + 1, close) orelse return null;
    const text = line[start + 1 .. end];
    if (std.mem.findScalar(u8, text, '\n') != null) return null;
    return .{ .text = text, .quoted = close == '"', .end = end + 1 };
}

/// Past the blanks, comments and escaped line ends at `start`.
fn skipBlank(text: []const u8, start: usize) usize {
    var i = start;
    while (i < text.len) {
        const rest = text[i..];
        if (rest[0] == ' ' or rest[0] == '\t') {
            i += 1;
        } else if (std.mem.startsWith(u8, rest, "\\\n")) {
            i += 2;
        } else if (std.mem.startsWith(u8, rest, "\\\r\n")) {
            i += 3;
        } else if (std.mem.startsWith(u8, rest, "/*")) {
            i = (std.mem.findPos(u8, text, i + 2, "*/") orelse return text.len) + 2;
        } else break;
    }
    return i;
}

/// The end of the directive's line, which an escaped line end continues.
fn lineEnd(text: []const u8, start: usize) usize {
    var i = start;
    while (std.mem.findScalarPos(u8, text, i, '\n')) |end| : (i = end + 1) {
        const before = std.mem.trimEnd(u8, text[start..end], "\r");
        if (!std.mem.endsWith(u8, before, "\\")) return end;
    }
    return text.len;
}

test "a new header is seen wherever the compiler would have found it first" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const Case = struct { text: []const u8, read: []const []const u8 = &.{}, there: []const []const u8 = &.{}, want: []const []const u8 };
    const argv = [_][]const u8{ "-idirafter", "after", "-isystem", "system", "-iquote", "quote", "-I", "first", "-Isecond", "-Isystem", "-iframework", "frameworks", "--embed-dir=data", "-DX" };
    for ([_]Case{
        .{ .text = "#include <x.h>", .read = &.{"second/x.h"}, .want = &.{"first/x.h"} },
        .{ .text = "#include \"x.h\"", .read = &.{"second/x.h"}, .want = &.{ "src/x.h", "quote/x.h", "first/x.h" } },
        .{ .text = "#include \"x.h\"", .read = &.{"src/x.h"}, .want = &.{} },
        // `-I` of a system directory is one, so `second` comes first.
        .{ .text = " # /* a */ include \\\n <x.h>", .read = &.{"system/x.h"}, .want = &.{ "first/x.h", "second/x.h" } },
        // The missing directory stands for what is in it.
        .{ .text = "#include <sub/deep/x.h>", .read = &.{"system/sub/deep/x.h"}, .want = &.{ "first/sub", "second/sub/deep" } },
        .{ .text = "#include \"../quote/x.h\"", .read = &.{"first/../quote/x.h"}, .want = &.{} },
        .{ .text = "#if __has_include(<x.h>)\n#endif", .want = &.{ "first/x.h", "second/x.h", "system/x.h", "after/x.h" } },
        .{ .text = "#define H <x.h>\n#include H", .read = &.{"second/x.h"}, .want = &.{ "first/x.h", "src/x.h", "quote/x.h" } },
        .{ .text = "#include PASTE(x)", .read = &.{"second/x.h"}, .want = &.{ "src/x.h", "quote/x.h", "first/x.h" } },
        .{ .text = "#embed <x.bin>", .want = &.{"data/x.bin"} },
        // Not read, so in a skipped branch: a header after it counts too.
        .{ .text = "#include <x.h>", .there = &.{"first/x.h"}, .want = &.{ "second/x.h", "system/x.h", "after/x.h" } },
        .{ .text = "#include <Kit/x.h>", .read = &.{"after/Kit/x.h"}, .want = &.{ "first/Kit", "second/Kit", "system/Kit", "frameworks/Kit.framework" } },
        .{ .text = "// include \"x.h\"\nint a = b < c;", .want = &.{} },
    }, 0..) |case, i| {
        const root = try Io.Dir.path.join(arena, &.{ try tmp.dir.realPathFileAlloc(io, ".", arena), try arena.print("{d}", .{i}) });
        for ([_][]const u8{ "src", "quote", "first", "second/sub", "system", "after", "frameworks", "data" }) |dir| try Io.Dir.cwd().createDirPath(io, try Io.Dir.path.join(arena, &.{ root, dir }));
        var files: std.ArrayList(File) = .empty;
        try files.append(arena, .{ .path = try Io.Dir.path.join(arena, &.{ root, "src/a.c" }), .bytes = case.text });
        for ([_][]const []const u8{ case.read, case.there }, [_]bool{ true, false }) |paths, read| for (paths) |path| {
            const abs = try Io.Dir.path.resolveAlloc(arena, &.{ root, path });
            try Io.Dir.cwd().createDirPath(io, Io.Dir.path.dirname(abs).?);
            try Io.Dir.cwd().writeFile(io, .{ .sub_path = abs, .data = "" });
            if (read) try files.append(arena, .{ .path = abs, .bytes = "" });
        };
        const got = try missing(arena, io, root, &argv, files.items, std.math.maxInt(i96));
        try testing.expectEqual(case.want.len, got.len);
        for (case.want, got) |want, path| try testing.expectEqualStrings(want, path[root.len + 1 ..]);
        // One that is there now, but was not when the compile looked.
        if (case.there.len != 0) {
            const racing = try missing(arena, io, root, &argv, files.items, 0);
            try testing.expectEqualStrings(case.there[0], racing[0][root.len + 1 ..]);
        }
    }
}

test "`#include_next` goes on after the directory of the file that has it" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    var files: [2]File = undefined;
    for ([_][]const u8{ "a", "b", "c" }) |dir| try tmp.dir.createDirPath(testing.io, dir);
    for (&files, [_][]const u8{ "a", "c" }, [_][]const u8{ "#include_next <x.h>", "" }) |*file, dir, text| {
        file.* = .{ .path = try Io.Dir.path.join(arena, &.{ root, dir, "x.h" }), .bytes = text };
        try Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = file.path, .data = text });
    }
    const got = try missing(arena, testing.io, root, &.{ "-Ia", "-Ib", "-Ic" }, &files, std.math.maxInt(i96));
    try testing.expectEqual(1, got.len);
    try testing.expectEqualStrings("b/x.h", got[0][root.len + 1 ..]);
}
