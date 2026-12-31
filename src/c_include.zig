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
const print = std.debug.print;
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

/// The files that must not exist. A source of SDL3 looks for 950 names in
/// 47 `-I` directories, so `rows` holds each name once with the directories
/// it is not in, instead of each path.
pub const Missing = struct {
    /// The search directories, each followed by a zero byte.
    dirs: []const u8,
    n_dirs: u32,
    /// Names relative to a directory, each followed by a zero byte and then
    /// a bit for each directory.
    rows: []const u8,
    /// The paths in no search directory, zero-separated.
    paths: []const u8,

    pub const empty: Missing = .{ .dirs = "", .n_dirs = 0, .rows = "", .paths = "" };

    fn rowBits(n_dirs: usize) usize {
        return std.math.divCeil(usize, n_dirs, 8) catch unreachable;
    }

    /// Rows already seen, for sources that share most of them.
    pub const Seen = std.AutoHashMapUnmanaged(u128, void);

    /// The paths of `m`, without those of the rows in `seen`, to which it
    /// adds the others.
    pub fn iterate(m: *const Missing, arena: Allocator, seen: *Seen) !Iterator {
        const dirs = try arena.alloc([]const u8, m.n_dirs);
        var it = std.mem.splitScalar(u8, m.dirs, 0);
        for (dirs) |*dir| dir.* = it.next() orelse return error.InvalidRecord;
        return .{ .arena = arena, .dirs = dirs, .dirs_hash = std.hash.Wyhash.hash(0, m.dirs), .rows = m.rows, .paths = std.mem.tokenizeScalar(u8, m.paths, 0), .seen = seen, .name = "", .bits = "", .dir = 0 };
    }

    pub const Iterator = struct {
        arena: Allocator,
        dirs: []const []const u8,
        dirs_hash: u64,
        rows: []const u8,
        paths: std.mem.TokenIterator(u8, .scalar),
        seen: *Seen,
        /// The row it is in, and the next directory there.
        name: []const u8,
        bits: []const u8,
        dir: usize,

        pub fn next(it: *Iterator) !?[]const u8 {
            while (true) {
                while (it.dir < it.bits.len * 8) {
                    const i = it.dir;
                    it.dir += 1;
                    if (it.bits[i / 8] >> @intCast(i % 8) & 1 == 0) continue;
                    if (i >= it.dirs.len) return error.InvalidRecord;
                    const path = try Io.Dir.path.join(it.arena, &.{ it.dirs[i], it.name });
                    return path;
                }
                if (it.rows.len == 0) return it.paths.next();
                const name_len = std.mem.findScalar(u8, it.rows, 0) orelse return error.InvalidRecord;
                const row_len = name_len + 1 + rowBits(it.dirs.len);
                if (row_len > it.rows.len) return error.InvalidRecord;
                const row = it.rows[0..row_len];
                it.rows = it.rows[row_len..];
                const hash = @as(u128, std.hash.Wyhash.hash(it.dirs_hash, row)) << 64 | std.hash.Wyhash.hash(~it.dirs_hash, row);
                if ((try it.seen.getOrPut(it.arena, hash)).found_existing) continue;
                it.name = row[0..name_len];
                it.bits = row[name_len + 1 ..];
                it.dir = 0;
            }
        }
    };
};

/// The paths found missing, for a thread's later compiles, which look for
/// mostly the same names in the same directories. One that has appeared
/// since is recorded as missing still, so the next build compiles again.
pub const Known = struct {
    arena: std.heap.ArenaAllocator,
    /// Directories and names, by index.
    strings: std.array_hash_map.String(void),
    missing: std.AutoHashMapUnmanaged(Path, First),

    const Path = struct { dir: u32, name: u32 };
    /// The first part of a path that does not exist, in the path's directory
    /// or, when that does not exist, a whole path.
    const First = struct { in_dir: bool, string: u32 };

    pub fn init(gpa: Allocator) Known {
        return .{ .arena = .init(gpa), .strings = .empty, .missing = .empty };
    }

    pub fn deinit(k: *Known) void {
        k.arena.deinit();
        k.* = undefined;
    }

    fn intern(k: *Known, text: []const u8) !u32 {
        const arena = k.arena.allocator();
        const gop = try k.strings.getOrPut(arena, text);
        if (!gop.found_existing) gop.key_ptr.* = try arena.dupe(u8, text);
        return @intCast(gop.index);
    }
};

/// The files that would have been read had they existed, for a compile with
/// `argv` that read `files`. Of a missing directory, the directory. A
/// header that appeared while the compile ran, which it may have missed, is
/// one too: it exists now, and changed after `fresh_ns`.
pub fn missing(arena: Allocator, io: Io, known: *Known, cwd: []const u8, argv: []const []const u8, files: []const File, fresh_ns: i96) !Missing {
    const search: Search = try .parse(arena, cwd, argv);
    var f: Finder = .{ .arena = arena, .io = io, .known = known, .search = search, .fresh_ns = fresh_ns };
    for ([_][]const Dir{ search.quoted, search.angled, search.embed }) |group| for (group) |dir|
        try f.dirs.append(arena, try known.intern(dir.path));
    for (files) |file| try f.read.put(arena, file.path, {});
    for (search.forced) |name| try f.look(.{ .name = name, .from = try Io.Dir.path.join(arena, &.{ cwd, "-include" }), .quoted = true });
    for (files) |file| {
        const text = try scan(arena, file.bytes);
        for (text.names) |n| try f.look(.{ .name = n.text, .from = file.path, .quoted = n.quoted, .after_from = n.after_from, .kind = n.kind });
        // By every name that finds a file the compile read.
        if (text.computed) for (files) |found| for (search.angled) |dir| {
            const rest = std.mem.cutPrefix(u8, found.path, dir.path) orelse continue;
            const name = std.mem.cutPrefix(u8, rest, "/") orelse continue;
            try f.look(.{ .name = name, .from = file.path, .quoted = true });
        };
    }
    var dirs: std.ArrayList(u8) = .empty;
    for (f.dirs.items) |dir| try dirs.print(arena, "{s}\x00", .{known.strings.keys()[dir]});
    var rows: std.ArrayList(u8) = .empty;
    const row_bits = Missing.rowBits(f.dirs.items.len);
    for (f.rows.keys(), 0..) |name, i| {
        try rows.print(arena, "{s}\x00", .{known.strings.keys()[name]});
        try rows.appendSlice(arena, f.bits.items[i * row_bits ..][0..row_bits]);
    }
    return .{ .dirs = dirs.items, .n_dirs = @intCast(f.dirs.items.len), .rows = rows.items, .paths = try std.mem.join(arena, "\x00", f.paths.keys()) };
}

const Finder = struct {
    arena: Allocator,
    io: Io,
    known: *Known,
    search: Search,
    /// The search's directories, as `Known.strings`: `quoted`, then `angled`,
    /// then `embed`.
    dirs: std.ArrayList(u32) = .empty,
    fresh_ns: i96,
    read: std.StringHashMapUnmanaged(void) = .empty,
    /// The walks done, and what they answered.
    walked: std.AutoHashMapUnmanaged(struct { first: u32, end: u32, name: u32 }, bool) = .empty,
    /// By name, a row of `bits`: `Missing.rows`.
    rows: std.array_hash_map.Auto(u32, void) = .empty,
    bits: std.ArrayList(u8) = .empty,
    /// `Missing.paths`.
    paths: std.array_hash_map.String(void) = .empty,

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
        const n_quoted: u32 = @intCast(f.search.quoted.len);
        const angled_end: u32 = @intCast(n_quoted + f.search.angled.len);
        if (Io.Dir.path.isAbsolute(l.name)) {
            _ = try f.at(null, try f.known.intern("/"), try f.known.intern(std.mem.trimStart(u8, l.name, "/")));
            return;
        }
        const name = try f.known.intern(l.name);
        var first, const end = if (l.kind == .embed) .{ angled_end, @as(u32, @intCast(f.dirs.items.len)) } else .{ n_quoted, angled_end };
        if (l.after_from) {
            const angled = if (l.kind == .embed) f.search.embed else f.search.angled;
            for (angled, first..) |dir, i| {
                const rest = std.mem.cutPrefix(u8, l.from, dir.path) orelse continue;
                if (!std.mem.eql(u8, std.mem.cutPrefix(u8, rest, "/") orelse continue, l.name)) continue;
                first = @intCast(i + 1);
                break;
            }
        } else if (l.quoted) {
            if (try f.at(null, try f.known.intern(Io.Dir.path.dirname(l.from) orelse "/"), name)) return;
            if (try f.walk(0, n_quoted, name)) return;
        }
        _ = try f.walk(first, end, name);
    }

    /// Whether the compile found `name` in the directories `first..end`.
    fn walk(f: *Finder, first: u32, end: u32, name: u32) !bool {
        const gop = try f.walked.getOrPut(f.arena, .{ .first = first, .end = end, .name = name });
        if (!gop.found_existing) gop.value_ptr.* = try f.searchDirs(first, end, name);
        return gop.value_ptr.*;
    }

    fn searchDirs(f: *Finder, first: u32, end: u32, name: u32) !bool {
        for (first..end) |i| {
            const framework = i >= f.search.quoted.len and i - f.search.quoted.len < f.search.angled.len and f.search.angled[i - f.search.quoted.len].framework;
            if (!framework) {
                if (try f.at(@intCast(i), f.dirs.items[i], name)) return true;
                continue;
            }
            const text = f.known.strings.keys()[name];
            const slash = std.mem.findScalar(u8, text, '/') orelse continue;
            for ([_][]const u8{ "Headers", "PrivateHeaders" }) |headers| {
                const in_bundle = try f.arena.print("{s}.framework/{s}/{s}", .{ text[0..slash], headers, text[slash + 1 ..] });
                if (try f.at(@intCast(i), f.dirs.items[i], try f.known.intern(in_bundle))) return true;
            }
        }
        return false;
    }

    /// Whether the compile read `name` in `dir`, so that it looked no
    /// further. A file that is there but was not read is one of a skipped
    /// branch. `index` is `dir`'s in `dirs`, if it is there.
    fn at(f: *Finder, index: ?u32, dir: u32, name: u32) !bool {
        const known = f.known;
        const first = known.missing.get(.{ .dir = dir, .name = name }) orelse first: {
            const dir_path = known.strings.keys()[dir];
            const path = try Io.Dir.path.join(f.arena, &.{ dir_path, known.strings.keys()[name] });
            if (f.read.contains(try Io.Dir.path.resolveAlloc(f.arena, &.{path}))) return true;
            if (Io.Dir.cwd().statFile(f.io, path, .{})) |st| {
                // A directory of that name is no header, and is there to stay.
                if (st.kind == .directory or st.ctime.toNanoseconds() < f.fresh_ns) return false;
                try f.paths.put(f.arena, path, {});
                return false;
            } else |_| {}
            const path_first = try f.firstMissing(path);
            const start = if (dir_path.len == 1) 1 else dir_path.len + 1;
            const found: Known.First = if (path_first.len > start)
                .{ .in_dir = true, .string = try known.intern(path_first[start..]) }
            else
                .{ .in_dir = false, .string = try known.intern(path_first) };
            try known.missing.put(known.arena.allocator(), .{ .dir = dir, .name = name }, found);
            break :first found;
        };
        const text = known.strings.keys()[first.string];
        if (!first.in_dir) {
            try f.paths.put(f.arena, text, {});
        } else if (index) |i| {
            const row_bits = Missing.rowBits(f.dirs.items.len);
            const row = try f.rows.getOrPut(f.arena, first.string);
            if (!row.found_existing) try f.bits.appendNTimes(f.arena, 0, row_bits);
            f.bits.items[row.index * row_bits + i / 8] |= @as(u8, 1) << @intCast(i % 8);
        } else {
            try f.paths.put(f.arena, try Io.Dir.path.join(f.arena, &.{ known.strings.keys()[dir], text }), {});
        }
        return false;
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
        // The second time from `known`.
        var known: Known = .init(testing.allocator);
        defer known.deinit();
        for (0..2) |_| try expectMissing(arena, root, case.want, try missing(arena, io, &known, root, &argv, files.items, std.math.maxInt(i96)));
        // One that is there now, but was not when the compile looked.
        if (case.there.len != 0) {
            const want = try std.mem.concat(arena, []const u8, &.{ case.there, case.want });
            try expectMissing(arena, root, want, try missing(arena, io, &known, root, &argv, files.items, 0));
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
    var known: Known = .init(testing.allocator);
    defer known.deinit();
    try expectMissing(arena, root, &.{"b/x.h"}, try missing(arena, testing.io, &known, root, &.{ "-Ia", "-Ib", "-Ic" }, &files, std.math.maxInt(i96)));
}

test "a name missing from many directories is recorded once" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    var argv: [20][]const u8 = undefined;
    var want: [argv.len][]const u8 = undefined;
    for (&argv, &want, 0..) |*arg, *path, i| {
        arg.* = try arena.print("-Idir{d}", .{i});
        path.* = try arena.print("dir{d}/a_long_name.h", .{i});
        try tmp.dir.createDirPath(testing.io, arg.*[2..]);
    }
    var known: Known = .init(testing.allocator);
    defer known.deinit();
    const source: File = .{ .path = try Io.Dir.path.join(arena, &.{ root, "a.c" }), .bytes = "#include <a_long_name.h>" };
    const got = try missing(arena, testing.io, &known, root, &argv, &.{source}, std.math.maxInt(i96));
    try expectMissing(arena, root, &want, got);
    try testing.expectEqual("a_long_name.h".len + 1 + 3, got.rows.len);
}

/// That `got`'s paths are `want`'s, which are relative to `root`, in any
/// order, and that a record that has the same rows adds none of them.
fn expectMissing(arena: Allocator, root: []const u8, want: []const []const u8, got: Missing) !void {
    var seen: Missing.Seen = .empty;
    var paths: std.StringHashMapUnmanaged(void) = .empty;
    var it = try got.iterate(arena, &seen);
    while (try it.next()) |path| try testing.expect(!(try paths.getOrPut(arena, path[root.len + 1 ..])).found_existing);
    for (want) |path| testing.expect(paths.contains(path)) catch |err| {
        print("not found: {s}\n", .{path});
        return err;
    };
    try testing.expectEqual(want.len, paths.count());
    var again = try got.iterate(arena, &seen);
    while (try again.next()) |path| try testing.expect(std.mem.find(u8, got.paths, path) != null);
}
