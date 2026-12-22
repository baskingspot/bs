const std = @import("std");
const Io = std.Io;
const testing = std.testing;

const paths = @import("import_path");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "an array of string slices relocates computed rows after an imported edit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const paths = @import("paths.zig");
        \\const rows = [_][]const u8{ paths.path, "a" ++ paths.sep ++ "*" };
        \\export fn start() u8 {
        \\    if (rows[0][0] != rows[1][1]) return 2;
        \\    for (rows) |row| if (row.len == 3) return row[1];
        \\    return 1;
        \\}
    };
    inline for (.{ "/", ":" }, .{ '/', ':' }) |sep, expected| {
        const data: Session.Source = .{ .path = "paths.zig", .bytes = "pub const sep = \"" ++ sep ++ "\"; pub const path = \"" ++ sep ++ "x\";" };
        try tests.checkFiles(&s, &.{ root, data }, "start", expected);
    }
}

test "a slice default follows edits to a computed constant in another file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn start() u8 { return @import("api.zig").read(.{}); }
    };
    const api: Session.Source = .{ .path = "api.zig", .bytes =
        \\const paths = @import("paths.zig");
        \\const Options = struct { dir: []const u8 = paths.path };
        \\pub fn read(opts: Options) u8 { return opts.dir[opts.dir.len - 1]; }
    };
    const joined: Session.Source = .{ .path = "paths.zig", .bytes =
        \\pub const path = "ab" ++ "c/*";
    };
    try tests.checkFiles(&s, &.{ root, api, joined }, "start", '*');
    inline for (.{ "a!", "b?" }, .{ '!', '?' }) |text, expected| {
        const paths_source: Session.Source = .{ .path = "paths.zig", .bytes = "pub const path = make(); fn make() *const [2]u8 { return \"" ++ text ++ "\"; }" };
        try tests.checkFiles(&s, &.{ root, api, paths_source }, "start", expected);
    }
}

test "re-exported typed string slices retain their data and length" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn read(x: []const u8) usize { return x[1] + x.len; }
        \\export fn start() usize { return read(api.text); }
    };
    const api: Session.Source = .{ .path = "api.zig", .bytes =
        \\pub const text = @import("data.zig").text;
    };
    inline for (.{ "xyz", "ab" }, .{ 124, 100 }) |text, expected| {
        const data: Session.Source = .{ .path = "data.zig", .bytes = "pub const text: []const u8 = \"" ++ text ++ "\";" };
        try tests.checkFiles(&s, &.{ root, api, data }, "start", expected);
    }
}

test "a constant matrix of slices supports two runtime indices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const table = [_][3][]const u8{ .{ "a", "b", "1234" }, .{ "", "xyz", "z" } };
        \\fn get(i: usize, j: usize) []const u8 { return table[i][j]; }
        \\export fn start() u8 {
        \\    if (get(1, 1)[1] != 'y' or get(0, 2)[3] != '4') return 1;
        \\    return @intCast(get(0, 2).len * 10 + get(1, 1).len + get(1, 0).len);
        \\}
    , "start", 43);
}

test "switch peers preserve the width of rows of aliased strings" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Str = []const u8;
        \\const S = struct {
        \\    const a = [_][2]Str{ .{ "x", "xx" }, .{ "yy", "y" } };
        \\    const b = [_][2]Str{ .{ "1", "2" }, .{ "3", "4" } };
        \\    fn get(v: bool, i: usize, j: usize) Str {
        \\        const m = switch (v) { true => a, false => b };
        \\        return m[i][j];
        \\    }
        \\};
        \\export fn start() u8 {
        \\    if (S.get(true, 1, 0)[1] != 'y') return 1;
        \\    return S.get(false, 0, 1)[0];
        \\}
    , "start", '2');
}

test "reflected string defaults point to the slice descriptor" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = struct { s: []const u8 = "hello", t: []const u8 = "" };
        \\fn get(comptime T: type, raw: ?*const anyopaque) T {
        \\    return @as(*align(1) const T, @ptrCast(raw.?)).*;
        \\}
        \\export fn start() u8 {
        \\    const info = @typeInfo(A).@"struct";
        \\    inline for (info.field_types, info.field_attrs, 0..) |T, attr, i| {
        \\        const text = get(T, attr.default_value_ptr);
        \\        if (i == 0 and (text.len != 5 or text[4] != 'o')) return 1;
        \\        if (i == 1 and text.len != 0) return 2;
        \\    }
        \\    return 42;
        \\}
    , "start", 42);
}

test "an inferred root constant keeps a folded array pointer in a tuple" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const label = make();
        \\fn read(args: anytype) u8 { return args[0][2]; }
        \\export fn start() u8 { return read(.{label}); }
    ;
    try tests.checkSource(&s, source ++ "fn make() *const [4]u8 { return \"AxyB\"; }", "start", 'y');
    try tests.checkSource(&s, source ++ "fn make() *const [4]u8 { return \"AxzB\"; }", "start", 'z');
}

test "a typed byte array names a field in an inline loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { a: u8, b: u8 };
        \\fn sum(r: R) u8 {
        \\    var n: u8 = 0;
        \\    inline for ("ab") |field| n += @field(r, &[_]u8{field});
        \\    return n;
        \\}
        \\export fn start() u8 { return sum(.{ .a = 2, .b = 40 }); }
    , "start", 42);
}

test "address of concatenated byte splats coerces to a slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const text = &(@as([2]u8, @splat('A')) ++ @as([3]u8, @splat('z')));
        \\fn read(bytes: []const u8) usize { return bytes.len + bytes[1] + bytes[2] + bytes[4]; }
        \\export fn start() usize { return read(text); }
    , "start", 5 + 'A' + 'z' * 2);
}

test "file constants preserve typed splats and flattened row concatenation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const fill: *const [4]u8 = &@splat('Q');
        \\const text = rows: {
        \\    const part = "abc";
        \\    const buf: [2][part.len]u8 = @splat(part.*);
        \\    const flat: []const u8 = @ptrCast(&buf);
        \\    break :rows flat ++ "!";
        \\};
        \\fn read(a: []const u8, b: []const u8) usize { return a.len + a[3] + b.len + b[3] + b[5] + b[6]; }
        \\export fn start() usize { return read(fill, text); }
    , "start", 4 + 'Q' + 7 + 'a' + 'c' + '!');
}

test "sibling string passed as a generic slice argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime T: type, a: []const T, b: []const T) T { return a[0] + b[1]; }
        \\const Table = struct {
        \\    const text = "xy";
        \\    fn get() u8 { return read(u8, "ab", text); }
        \\};
        \\export fn start() u8 { return Table.get(); }
    , "start", 'a' + 'y');
}

test "constant rows concatenate in a slice argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(bytes: []const u8) usize { return bytes.len + bytes[5] + bytes[6]; }
        \\export fn start() usize {
        \\    const text: []const u8 = rows: {
        \\        const buf: [2][3]u8 = @splat("abc".*);
        \\        break :rows @ptrCast(&buf);
        \\    };
        \\    return read(text ++ "xy");
        \\}
    , "start", 8 + 'c' + 'x');
}

test "constant byte splat concatenation tracks sibling length edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\    const text = @as([count]u8, @splat('Q')) ++ "xy";
        \\    fn read() usize {
        \\        return size(text.len) + text[1] + text[count];
        \\    }
        \\};
        \\fn size(comptime n: usize) usize { return n; }
        \\export fn start() usize { return Box.read(); }
    ;
    const head = "const Box = struct { const count = ";
    try tests.checkSource(&s, head ++ "4;\n" ++ body, "start", 6 + 'Q' + 'x');
    try tests.checkSource(&s, head ++ "7;\n" ++ body, "start", 9 + 'Q' + 'x');
}

test "comptime block flattens splatted rows into an array pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const text: *const [6]u8 = comptime rows: {
        \\        const buf: [2][3]u8 = @splat("abc".*);
        \\        break :rows @ptrCast(&buf);
        \\    };
        \\    return text.len + text[2] + text[3];
        \\}
    , "start", 6 + 'c' + 'a');
}

test "comptime slice of splatted rows retains its bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const text: []const u8 = comptime rows: {
        \\        const part = "a.Z";
        \\        const buf: [2][part.len]u8 = @splat(part.*);
        \\        break :rows @ptrCast(&buf);
        \\    };
        \\    for ("a.Za.Z", 0..) |c, i| if (text[i] != c) return i;
        \\    return text.len;
        \\}
    , "start", 6);
}

test "inline slice of splatted rows retains its bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn rows(comptime count: usize, comptime text: []const u8) []const u8 {
        \\    const data: [count][text.len]u8 = @splat(text[0..text.len].*);
        \\    return @ptrCast(&data);
        \\}
        \\export fn start() usize {
        \\    const a = rows(3, "ab");
        \\    const b = rows(2, "!xyz?"[1..4]) ++ "!";
        \\    return a.len + a[5] + b[3] + b[6];
        \\}
    , "start", 6 + 'b' + 'x' + '!');
}

test "imported concatenation follows both string declarations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() usize {
        \\    const text: [:0]const u8 = api.text;
        \\    return text.len + text[1] + text[text.len];
        \\}
    };
    inline for (.{ "A", "BC" }, .{ 68, 70 }) |suffix, expected| {
        const api: Session.Source = .{ .path = "api.zig", .bytes =
            \\pub const text = prefix ++ suffix;
            \\const prefix = "a";
        ++ "const suffix = \"" ++ suffix ++ "!\";" };
        try tests.checkFiles(&s, &.{ root, api }, "start", expected);
    }
}

test "target switch selects an imported string alias for concatenation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const path = @import("path.zig");
        \\export fn start() usize {
        \\    const name = "a" ++ path.sep ++ "b";
        \\    return name.len + name[1];
        \\}
    };
    inline for (.{ "/", "::" }, .{ 50, 62 }) |sep, expected| {
        const path: Session.Source = .{ .path = "path.zig", .bytes =
            \\const native_os = @import("builtin").os.tag;
            \\pub const sep = switch (native_os) {
            \\    .windows, .uefi => "!",
            \\    else => posix,
            \\};
        ++ "\nconst posix = \"" ++ sep ++ "\";" };
        try tests.checkFiles(&s, &.{ root, path }, "start", expected);
    }
}

test "namespace slice concatenation rebinds the selected imported string" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn read(text: []const u8) usize { return text[2]; }
        \\export fn start() usize { return api.Names.text.len * 10 + read(api.Names.text); }
    };
    const api: Session.Source = .{ .path = "api.zig", .bytes =
        \\const path = @import("path.zig");
        \\pub const Names = struct {
        \\    const prefix = "ab";
        \\    pub const text: []const u8 = prefix ++ path.sep ++ "xyz";
        \\};
    };
    inline for (.{ "/", ":", "::" }, .{ 107, 118, 128 }, 0..) |sep, expected, rev| {
        const path: Session.Source = .{ .path = "path.zig", .bytes =
            \\const native_os = @import("builtin").os.tag;
            \\pub const sep = switch (native_os) { .windows => "!", else => posix };
        ++ "\nconst posix = \"" ++ sep ++ "\";" };
        try tests.checkFiles(&s, &.{ root, api, path }, "start", expected);
        if (rev != 0) try testing.expectEqual(if (rev == 1) 2 else 1, s.committed.?.reused);
    }
}

test "slice literal defaults survive a record return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const tail =
        \\fn make() R { return .{}; }
        \\export fn start() u8 {
        \\    const r = make();
        \\    if (r.empty.len != 0 or r.text.len != 2) return 1;
        \\    return r.text[1];
        \\}
    ;
    const head = "const R = struct { empty: []const u8 = \"\", text: []const u8 = ";
    try tests.checkSource(&s, head ++ "\"ab\" };" ++ tail, "start", 98);
    try tests.checkSource(&s, head ++ "\"ac\" };" ++ tail, "start", 99);
}

test "slice literal union local returns through an error union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = union(enum) { done, text: []const u8 };
        \\fn make(bytes: []const u8) error{Bad}!T {
        \\    const t = T{ .text = bytes };
        \\    return t;
        \\}
        \\export fn start() u8 {
        \\    const t = make("xyz") catch return 1;
        \\    return t.text[1];
        \\}
    , "start", 121);
}

test "imported namespace string members rebind bytes and sentinel lengths across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Names = api.Names;
        \\fn read(version: [:0]const u8, symbol: []const u8) usize {
        \\    if (version[version.len] != 0) return 0;
        \\    return version.len * 10 + version[version.len - 1] + symbol[0];
        \\}
        \\export fn start() usize { return read(Names.version, Names.symbol); }
    };
    inline for (.{ "a1", "a2", "abc3" }, .{ 134, 135, 156 }, 0..) |version, expected, rev| {
        const api: Session.Source = .{ .path = "api.zig", .bytes = "pub const Names = struct { pub const version = \"" ++ version ++ "\"; pub const symbol = \"A\"; };" };
        try tests.checkFiles(&s, &.{ root, api }, "start", expected);
        if (rev != 0) try testing.expectEqual(if (rev == 1) 2 else 1, s.committed.?.reused);
    }
    const slice: Session.Source = .{ .path = "api.zig", .bytes =
        \\pub const Names = struct { pub const version: []const u8 = "abc3"; pub const symbol = "A"; };
    };
    try testing.expectError(error.TypeMismatch, s.beginFiles(&.{ root, slice }, "start"));
}

test "returned @src preserves sentinel slices across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn spot() @import("std").builtin.SourceLocation { return @src(); }
        \\export fn main() u32 {
        \\    const site = spot();
        \\    if (@TypeOf(site.file) != [:0]const u8 or @TypeOf(site.fn_name) != [:0]const u8) return 1;
        \\    const f: [*:0]const u8 = site.file;
        \\    const n: [*:0]const u8 = site.fn_name;
        \\    if (site.file.len != 8 or f[7] != 'g' or f[8] != 0) return 2;
        \\    if (site.fn_name.len != 4 or n[3] != 't' or n[4] != 0) return 3;
        \\    if (site.module.len != 4 or site.module[0] != 'r' or site.module[4] != 0) return 4;
        \\    return site.line * 10 + site.column;
        \\}
    ;
    for ([_][:0]const u8{ body, "\n" ++ body }, 0..) |source, i| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = source },
            .{ .path = "std:std.zig", .bytes = "pub const builtin = @import(\"lang.zig\");" },
            .{ .path = "std:lang.zig", .bytes = "pub const SourceLocation = struct { module: [:0]const u8, file: [:0]const u8, fn_name: [:0]const u8, line: u32, column: u32 };" },
        }, "main", @intCast(68 + 10 * i));
        try testing.expectEqual(i, s.committed.?.reused);
    }
}

test "static names and embedded bytes decay to sentinel pointers across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const ptr: [*:0]const u8 = text;
        \\export fn main() u8 {
        \\    if (@TypeOf(text) != *const [2:0]u8) return 1;
        \\    if (@TypeOf(ptr) != [*:0]const u8) return 2;
        \\    return ptr[0..text.len][1] + ptr[text.len];
        \\}
    ;
    try tests.checkSource(&s, "const E = enum { ab }; const text = @tagName(E.ab);\n" ++ body, "main", 'b');
    try testing.expectError(error.MissingMember, s.begin("const E = enum { ac }; const text = @tagName(E.ab);\n" ++ body, "main"));
    try tests.checkSource(&s, "const E = enum { ac }; const text = @tagName(E.ac);\n" ++ body, "main", 'c');
    try tests.checkSource(&s, "const E = error{cd}; const text = @errorName(E.cd);\n" ++ body, "main", 'd');
    try tests.checkSource(&s, "const text = @typeName(u8);\n" ++ body, "main", '8');
    const root: Session.Source = .{ .path = "root.zig", .bytes = "const text = @embedFile(\"bin\");\n" ++ body };
    for ([_][:0]const u8{ "\x00e", "\x00f" }) |bytes| {
        try tests.checkFiles(&s, &.{ root, .{ .path = "bin", .bytes = bytes } }, "main", bytes[1]);
    }
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const text: []const u8 = "ab";
        \\const ptr: [*:0]const u8 = text;
        \\export fn main() u8 { return ptr[0]; }
    , "main"));
}

test "an embedded file path resolves in its container across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const F = struct {
        \\    const path = "bin";
        \\    const data = @embedFile(path);
        \\};
        \\fn read(bytes: []const u8) u8 { return bytes[0]; }
        \\export fn main() u8 { return read(F.data); }
    };
    for ([_][:0]const u8{ "a", "b" }) |bytes| {
        try tests.checkFiles(&s, &.{ root, .{ .path = "bin", .bytes = bytes } }, "main", bytes[0]);
    }
}

test "target-selected optional string arrays and inferred slice aliases across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const start =
        \\const platform = @import("builtin");
        \\const format = platform.target.ofmt;
        \\const count = 2;
        \\const rows: ?[count][]const u8 = switch (format) {
    ;
    const end =
        \\};
        \\const index = 1;
        \\const word = rows.?[index];
        \\export fn main() usize {
        \\    if (rows == null) return 9;
        \\    return word.len + word[0] + rows.?[0].len;
        \\}
    ;
    try tests.checkSource(&s, start ++ ".elf => .{\"a\", \"BC\"}, else => null," ++ end, "main", 69);
    try tests.checkSource(&s, start ++ ".elf => .{\"a\", \"BC\"}, else => @compileError(\"unused\")," ++ end, "main", 69);
    try tests.checkSource(&s, start ++ ".elf => .{\"\", \"xyz\"}, else => null," ++ end, "main", 123);
    try tests.checkSource(&s, start ++ ".coff => .{\"a\", \"BC\"}, else => null," ++ end, "main", 9);
}

test "assignment into an undefined record initializes captured elements and snapshots string bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Item = struct { x: u8 = 3, comptime tag: u64 = 7 };
        \\    const R = struct { items: [2]Item, bytes: [2]u8, z: [2]void };
        \\    var p = "ab";
        \\    var r: R = undefined;
        \\    r = .{ .items = .{ .{}, .{ .x = 9 } }, .bytes = p.*, .z = .{ {}, {} } };
        \\    const saved = r.bytes;
        \\    r.bytes[0] = 0;
        \\    p = "xy";
        \\    const P = packed struct { lo: u3, hi: u5 };
        \\    var bits: P = undefined;
        \\    const alias = &bits.hi;
        \\    alias.* = @intCast(r.items[1].x);
        \\    bits.lo = @intCast(r.items[0].x);
        \\    return @as(u8, @bitCast(bits)) + saved[0] + p[2] + @as(u8, @intCast(r.z.len));
        \\}
    , "start", 174);
}

test "union snapshots keep captured defaults and nested alias reads across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\export fn main() u8 {
        \\    const Scope = struct { const Row = [count]u16; };
        \\    const Item = struct { x: u8 = 3, comptime tag: u64 = k };
        \\    const R = struct { items: [2]Item, bytes: [2]u8, comptime marker: u32 = 7 };
        \\    const U = union { r: R };
        \\    var p = "ab";
        \\    var r = R{ .items = .{ .{}, .{ .x = 9 } }, .bytes = p.* };
        \\    p = "xy";
        \\    var u = U{ .r = r };
        \\    _ = &u;
        \\    r.bytes[0] = 0;
        \\    r.items[0].x = 0;
        \\    if (@sizeOf(R) != 4) return 1;
        \\    return u.r.bytes[0] + u.r.items[0].x + u.r.items[1].x + @as(u8, @intCast(u.r.items[1].tag)) + @as(u8, @intCast(u.r.marker)) + p[2] + @sizeOf(Scope.Row);
        \\}
    ;
    try tests.checkSource(&s, "const k = 11; const count = 3;\n" ++ body, "main", 133);
    try tests.checkSource(&s, "const k = 17; const count = 3;\n" ++ body, "main", 139);
    try testing.expectError(error.OutOfRange, s.begin("const k = -1; const count = 3;\n" ++ body, "main"));
    try tests.checkSource(&s, "const k = 17; const count = 5;\n" ++ body, "main", 143);
    try tests.checkSource(&s, "const pad = 0; const k = 17; const count = 5;\n" ++ body, "main", 143);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "a reassigned string pointer keeps its fixed extent including the accessible zero" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var p = "ab";
        \\    const first = p[0..p.len + 1].*;
        \\    p = "cd";
        \\    const second = p.*;
        \\    const tail = "xyz"[1..4].*;
        \\    return first[0] + first[2] + second[1] + second[2] + tail[2];
        \\}
    , "main", 197);
    try testing.expectError(error.ArrayLengthMismatch, s.compile(
        \\export fn main() u8 { var p = "ab"; p = "xyz"; return p[0]; }
    , "main"));
    try testing.expectError(error.TypeMismatch, s.compile(
        \\export fn main() u8 { var p = "ab"; const a = [2:7]u8{ 1, 2 }; p = &a; return p[0]; }
    , "main"));
    testing.allocator.free(try s.compile(
        \\fn bad() []const u8 { var p = "ab"; var a = "cd".*; p = &a; return p; }
        \\export fn main() u8 { return bad()[0]; }
    , "main"));
}

test "reassigning a pointer to an aligned array preserves alignment and mutable storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var a: [2:7]u8 align(8) = .{ 1, 2 };
        \\    var b: [2:7]u8 align(8) = .{ 3, 4 };
        \\    var p = &a;
        \\    const old = p.*;
        \\    p = &b;
        \\    const view: []align(8) u8 = p;
        \\    view[0] = 32;
        \\    return old[1] + b[0] + p[2];
        \\}
    , "main", 41);
}

test "inferred string pointer tables preserve decoded length and sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(i: usize) usize {
        \\    const names = [_]*const [3:0]u8{ "one", "t\x77o", "cat" };
        \\    const name = names[i];
        \\    return names.len + name.len + name[1] + name[3] + names[2][2];
        \\}
        \\export fn main() usize { return read(1); }
    , "main", 6 + 'w' + 't');
    const read = "export fn main() u8 { return a[1][0] + a[0][1]; }";
    try tests.checkSource(&s, "const a = [_]*const [1:0]u8{ \"x\", \"y\" };" ++ read, "main", 'y');
    try tests.checkSource(&s, "const a = [_]*const [1:0]u8{ \"x\", \"z\" };" ++ read, "main", 'z');
    const start = "export fn main() u8 { const a = [_]*const [3:";
    const end = " }; return a[0][0]; }";
    try testing.expectError(error.ArrayLengthMismatch, s.compile(start ++ "0]u8{ \"one\", \"ca\"" ++ end, "main"));
    try testing.expectError(error.ArrayLengthMismatch, s.compile(start ++ "0]u8{ \"one\", \"cats\"" ++ end, "main"));
    try testing.expectError(error.TypeMismatch, s.compile(start ++ "1]u8{ \"one\"" ++ end, "main"));
}

test "string array copies preserve or drop the sentinel independently" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var a: [2:0]u8 = "ab".*;
        \\    var b: [2]u8 = "ab".*;
        \\    var c = @as([2]u8, "ab".*);
        \\    a[0] = 1;
        \\    b[0] = 2;
        \\    c[0] = 4;
        \\    return a[0] + a[2] + b[0] + c[0] + "ab"[0];
        \\}
    , "main", 104);
    try testing.expectError(error.TypeMismatch, s.compile("export fn main() u8 { var a: [2:1]u8 = \"ab\".*; a[0] = 1; return a[0]; }", "main"));
    try testing.expectError(error.IndexOutOfBounds, s.compile("export fn main() u8 { const a: [2]u8 = \"ab\".*; return a[2]; }", "main"));
}

test "a union copies a record containing coerced sentinel arrays" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    const S = struct { a: [3]u8, b: [2]u8 };
        \\    const U = union { s: S };
        \\    const bytes = [2:7]u8{ 4, 5 };
        \\    var source = S{ .a = "abc".*, .b = bytes };
        \\    var u = U{ .s = source };
        \\    source.a[2] = 0;
        \\    _ = &u;
        \\    return u.s.a[2] + u.s.b[0] + u.s.b[1];
        \\}
    , "main", 108);
}

test "dereferenced strings initialize independent mutable byte arrays" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { name: [3]u8 = "a\x00b".*, n: u8 };
        \\export fn main() u8 {
        \\    var first = Item{ .n = 2 };
        \\    const second = Item{ .n = 5 };
        \\    first.name[0] = 3;
        \\    return first.name[0] + first.name[1] + first.name[2] + second.name[0];
        \\}
    , "main", 198);
    var plain: [3]u8 = "a\x00b".*;
    var terminated = "a\x00b".*;
    plain[0] = 3;
    terminated[2] = 5;
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var plain: [3]u8 = "a\x00b".*;
        \\    var terminated = "a\x00b".*;
        \\    plain[0] = 3;
        \\    terminated[2] = 5;
        \\    return plain[0] + plain[1] + plain[2] + terminated[0] + terminated[2] + terminated[3];
        \\}
    , "main", plain[0] + plain[1] + plain[2] + terminated[0] + terminated[2] + terminated[3]);
    try tests.checkSource(&s,
        \\export fn main() usize {
        \\    var a: [0]u8 = "".*;
        \\    var b = "".*;
        \\    var c: [0:0]u8 = "".*;
        \\    _ = &a; _ = &b; _ = &c;
        \\    return a.len + b.len + c.len + b[0] + c[0];
        \\}
    , "main", 0);
    try testing.expectError(error.IndexOutOfBounds, s.compile(
        \\export fn main() u8 { var a: [0]u8 = "".*; _ = &a; return a[0]; }
    , "main"));
    try testing.expectError(error.ArrayLengthMismatch, s.compile(
        \\export fn main() u8 { var a: [2]u8 = "x".*; _ = &a; return a[1]; }
    , "main"));
    try testing.expectError(error.TypeMismatch, s.compile(
        \\export fn main() u8 { var a: [1:1]u8 = "x".*; _ = &a; return a[1]; }
    , "main"));
}

test "@src follows the declaration across line and column edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes = "export fn main() u32 { return @import(\"sub/site.zig\").where(); }" };
    const body =
        \\pub fn where() u32 { const loc = @src();
        \\    if (@TypeOf(loc.line) != u32 or @TypeOf(loc.file) != [:0]const u8) return 4;
        \\    if (loc.file.len != 12 or loc.file[3] != '/' or loc.file[loc.file.len] != 0) return 1;
        \\    if (loc.fn_name.len != 5 or loc.fn_name[0] != 'w' or loc.fn_name[5] != 0) return 2;
        \\    if (loc.module.len != 4 or loc.module[0] != 'r' or loc.module[4] != 0) return 3;
        \\    return loc.line * 10 + loc.column;
        \\}
    ;
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ body, 44, 0 },
        .{ "\n" ++ body, 54, 1 },
        .{ "\n   " ++ body, 57, 1 },
        .{ "\n   " ++ body ++ "\n", 57, 2 },
        .{ body, 44, 1 },
    }) |edit| {
        try tests.checkFiles(&s, &.{ root, .{ .path = "sub/site.zig", .bytes = edit[0] } }, "main", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
}

test "direct @src projections retain distinct columns" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, "export fn main() u32 { return @src().column + @src().column; }", "main", 78);
}

test "@src arguments keep the caller's identity across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\export fn main() u32 {
        \\    const site = @src();
        \\    const lib = @import("lib.zig");
        \\    if (lib.Id(site) != lib.Id(site) or lib.Id(@src()) == lib.Id(@src())) return 1;
        \\    return lib.read(.{@src()});
        \\}
    ;
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ body, 73, 0 },
        .{ "\n" ++ body, 83, 0 },
        .{ "\n" ++ body ++ "\n", 83, 1 },
        .{ body, 73, 0 },
    }) |edit| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = edit[0] },
            .{ .path = "lib.zig", .bytes =
            \\const Location = @import("std").lang.SourceLocation;
            \\pub fn Id(comptime site: Location) type { return struct { comptime { _ = site; } }; }
            \\pub fn read(args: anytype) u32 {
            \\    if (args[0].fn_name[0] != 'm' or args[0].file[0] != 'r') return 2;
            \\    return position(args[0]);
            \\}
            \\fn position(comptime loc: Location) u32 { return loc.line * 10 + loc.column; }
            },
            .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\");" },
            .{ .path = "std:lang.zig", .bytes = "pub const SourceLocation = struct { line: u32, column: u32 };" },
        }, "main", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
}

test "@src specialization replays by value and moves with the caller" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body = "export fn main() u32 { return pos(@src()); }\nfn pos(loc: anytype) u32 { return loc.line * 100 + loc.column; }";
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ body, 135, 0 },
        .{ body ++ "\n", 135, 2 },
        .{ body, 135, 2 },
        .{ "  " ++ body, 137, 0 },
        .{ "\n  " ++ body, 237, 0 },
        .{ "\n  " ++ body ++ "\n", 237, 2 },
    }) |edit| {
        try tests.checkSource(&s, edit[0], "main", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
}

test "@src rebinds the root module even with identical files" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_][]const u8{ "first", "other" }) |name| {
        var modules: paths.Modules = .empty;
        defer modules.deinit(testing.allocator);
        try modules.put(testing.allocator, name, .{ .root = "root.zig", .deps = .empty });
        _ = try s.request("root.zig", "main");
        s.setModules(modules);
        try testing.expectEqual(null, try s.supply("export fn main() u8 { return @src().module[0]; }"));
        try s.generate();
        testing.allocator.free(try s.finish());
        try testing.expectEqualStrings(name, s.committed.?.data.values()[0].bytes[0..name.len]);
    }
}

test "@src uses the generated test function name without its namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.requestTests("site.zig", &.{});
    try testing.expectEqual(null, try s.supply(
        \\const test_0 = 1;
        \\test { if (@src().fn_name.len == 0) unreachable; }
        \\test "a.b" { if (@src().fn_name.len == 0) unreachable; }
    ));
    const data = s.state.building.data.values();
    try testing.expectEqual(2, data.len);
    for ([_][]const u8{ "test_0_0\x00", "test.a.b\x00" }) |expected| {
        for (data) |item| {
            if (std.mem.eql(u8, expected, item.bytes)) break;
        } else return error.MissingTestName;
    }
}

test "imported byte slices relink changed bytes and invalidate changed lengths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const cfg = @import("config.zig");
        \\export fn main() usize { return cfg.label.len + cfg.label[0]; }
    };
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ "pub const label: []const u8 = \"ab\";", 99, 0 },
        .{ "pub const label: []const u8 = \"zb\";", 124, 1 },
        .{ "pub const label: []const u8 = \"zbc\";", 125, 0 },
    }) |edit| {
        try tests.checkFiles(&s, &.{ root, .{ .path = "config.zig", .bytes = edit[0] } }, "main", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }

    // Coercing the literal to a slice removes access to its trailing zero.
    const last: Session.Source = .{ .path = "root.zig", .bytes = "export fn main() u8 { return @import(\"config.zig\").label[2]; }" };
    try tests.checkFiles(&s, &.{ last, .{ .path = "config.zig", .bytes = "pub const label = \"ab\";" } }, "main", 0);
    try testing.expectError(error.IndexOutOfBounds, s.compileFiles(&.{ last, .{ .path = "config.zig", .bytes = "pub const label: []const u8 = \"ab\";" } }, "main"));
}

test "chained string concatenation specializes by bytes but not runtime array contents" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const read =
        \\fn read(comptime fmt: []const u8) u8 { return fmt[1] + fmt[3]; }
        \\
    ;
    try tests.checkSource(&s, read ++
        \\fn format(comptime T: type) u8 {
        \\    const part = if (T == u8) "A" else "B";
        \\    return read("[" ++ part ++ ":" ++ part ++ "]");
        \\}
        \\export fn main() u8 { return format(u16) - format(u8); }
    , "main", 2);
    try testing.expectError(error.RuntimeArgument, s.compile(read ++
        \\fn format(part: *const [1]u8) u8 { return read("[" ++ part ++ ":" ++ part ++ "]"); }
        \\export fn main() u8 { return format("A"); }
    , "main"));
}

test "string concatenation specializes with a typed array of comptime bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const read =
        \\fn read(comptime text: []const u8) u8 {
        \\    if (text.len != 4 or text[0] != 'x' or text[1] != 0 or text[2] != 37 or text[3] != 9) @compileError("wrong bytes");
        \\    return text[2];
        \\}
    ;
    const head = read ++ "fn wrap(comptime prefix: []const u8, ";
    const body =
        \\end: u8) u8 { return read(prefix ++ [3]u8{ 0, end, 9 }); }
        \\export fn main() u8 { return wrap("x",
    ;
    try testing.expectError(error.RuntimeArgument, s.begin(head ++ body ++ "37); }", "main"));
    const known = head ++ "comptime " ++ body;
    try testing.expectError(error.ComptimeError, s.begin(known ++ "38); }", "main"));
    try s.begin(known ++ "37); }", "main");
}

test "queued specialization keeps computed bytes while another function requests a file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn read() u8 { return @embedFile("binary")[0]; }
        \\fn second(comptime bytes: []const u8) u8 { return bytes[1]; }
        \\fn run(comptime prefix: []const u8) u8 {
        \\    return read() + second(prefix ++ "!");
        \\}
        \\export fn main() u8 { return run("a"); }
    };
    try tests.checkFiles(&s, &.{ root, .{ .path = "binary", .bytes = "\x09" } }, "main", 42);
}

test "embedFile tracks concatenated paths per specialization across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn get(comptime name: []const u8) []const u8 {
        \\    return @embedFile("docs/" ++ name ++ ".md");
        \\}
        \\const Key = enum { a, b };
        \\fn lookup(key: Key) []const u8 {
        \\    return switch (key) { inline else => |k| get(@tagName(k)) };
        \\}
        \\export fn main() u8 { return lookup(.a)[0] - lookup(.b)[0]; }
    };
    for ([_][:0]const u8{ "8", "3" }) |b| {
        try tests.checkFiles(&s, &.{
            root,
            .{ .path = "docs/a.md", .bytes = "9" },
            .{ .path = "docs/b.md", .bytes = b },
        }, "main", '9' - b[0]);
    }
}

test "invalid embedFile paths blame the selected literal without requesting bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]struct { []const u8, []const u8 }{
        .{ "", "file path name cannot be empty" },
        .{ "../data", "embed of file outside package path: '../data'" },
        .{ "a\\x00b", "failed opening \"a\\x00b\": BadPathName" },
    }) |case| {
        const src = try testing.allocator.printSentinel("export fn main() u8 {{ return @embedFile(\n    \"{s}\")[0]; }}", .{case[0]}, 0);
        defer testing.allocator.free(src);
        _ = try s.request("root.zig", "main");
        try testing.expectError(error.UnsupportedImport, s.supply(src));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings(case[1], d.reason.lowering);
        try testing.expectEqual(2, d.location.line);
        try testing.expectEqual(5, d.location.column);
    }
}

test "a local method captures embedded bytes across revisions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn read(data: []const u8) u8 { return data[1]; }
        \\export fn start() u8 {
        \\    const data = @embedFile("binary");
        \\    const Test = struct {
        \\        fn f() u8 { return read(data); }
        \\    };
        \\    return Test.f();
        \\}
    ;
    for ([_][:0]const u8{ "Z*", "Z!" }) |bytes| {
        const inputs = [_]Session.Source{ .{ .path = "root.zig", .bytes = body }, .{ .path = "binary", .bytes = bytes } };
        try tests.checkFiles(&s, &inputs, "start", bytes[1]);
    }
}

test "local embedFile rebinds the path when its source moves and checks specialized bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn read(comptime bytes: []const u8) u8 { return bytes[0]; }
        \\export fn main() u8 {
        \\    const local = @embedFile("binary");
        \\    return read(local) + @embedFile("binary")[1];
        \\}
    ;
    for ([_]struct { [:0]const u8, [:0]const u8, usize }{
        .{ body, "\x02\x06", 0 },
        .{ "const earlier = 42;\n" ++ body, "\x02\x06", 2 },
        .{ body, "\x03\x06", 0 },
        .{ body, "\x03\x06", 2 },
    }) |edit| {
        const inputs = [_]Session.Source{ .{ .path = "root.zig", .bytes = edit[0] }, .{ .path = "binary", .bytes = edit[1] } };
        try tests.checkFiles(&s, &inputs, "main", edit[1][0] + edit[1][1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
}

test "a module can shadow an embedded sibling for one revision" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const named = "mod:asset:input.bin";
    var name = named.*;
    var graph = std.heap.ArenaAllocator.init(testing.allocator);
    defer graph.deinit();
    const a = graph.allocator();
    var deps: paths.Deps = .empty;
    try deps.put(a, "payload", "asset");
    var modules: paths.Modules = .empty;
    try modules.put(a, "app", .{ .root = "root.zig", .deps = deps });
    try modules.put(a, "asset", .{ .root = &name, .deps = .empty });
    for ([_]bool{ false, true, false }, 0..) |shadow, i| {
        _ = try s.request("root.zig", "main");
        if (shadow) s.setModules(modules);
        const path = if (shadow) named else "payload";
        const data: [:0]const u8 = if (shadow) "\xff\x00" else "\x0a\x00";
        try testing.expectEqualStrings(path, (try s.supply("export fn main() u8 { return @embedFile(\"payload\")[0]; }")).?);
        try testing.expect(s.wantsBytes());
        try testing.expectEqual(null, try s.supply(data));
        // Discovery has released the borrowed module graph.
        if (shadow) @memset(&name, 0);
        try testing.expectEqualStrings(data, s.state.building.files.embeds.get(path) orelse return error.MissingFile);
        try testing.expectEqualStrings(data, s.state.building.data.values()[0].bytes[0..data.len]);
        try s.generate();
        testing.allocator.free(try s.finish());
        try testing.expectEqual(@as(usize, @intFromBool(i != 0)), s.committed.?.reused);
    }
}

test "local row slice in an anonymous array with an undefined byte default" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { a, b };
        \\export fn start() usize {
        \\    const Row = struct { kind: Kind, value: []const u8 = undefined, err: ?anyerror = null };
        \\    const cases = [_]struct { data: []const u8, rows: []const Row, err: ?anyerror = null }{
        \\        .{ .data = "a", .rows = &[_]Row{} },
        \\        .{ .data = "xyz", .rows = &[_]Row{ .{ .kind = .a, .value = "!" }, .{ .kind = .b, .err = error.Bad } } },
        \\    };
        \\    var sum: usize = 0;
        \\    for (cases) |case| {
        \\        sum += case.data.len;
        \\        for (case.rows) |row| {
        \\            if (row.err != null) { sum += 5; continue; }
        \\            sum += row.value[0];
        \\        }
        \\    }
        \\    return sum;
        \\}
    , "start", 42);
}

test "named record projects an embedded file with a sibling table" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Bundle = struct { data: []const u8, labels: []const []const u8 };
        \\const bundle: Bundle = .{ .data = @embedFile("bin"), .labels = &[_][]const u8{"a"} };
        \\export fn start() usize { return read(bundle.data); }
        \\fn read(bytes: []const u8) usize { return bytes.len + bytes[1]; }
    };
    try tests.checkFiles(&s, &.{ root, .{ .path = "bin", .bytes = "\x00\x28" } }, "start", 42);
}

test "named record freezes splatted rows inside a slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { name: []const u8 };
        \\const Bundle = struct { entries: []const Entry };
        \\const bundle: Bundle = .{ .entries = &[_]Entry{
        \\    .{ .name = @ptrCast(&@as([2][3]u8, @splat("abc".*))) },
        \\    .{ .name = text: {
        \\        const buf: [3][2]u8 = @splat("xy".*);
        \\        const prefix: []const u8 = @ptrCast(&buf);
        \\        break :text prefix ++ "!";
        \\    } },
        \\} };
        \\export fn start() usize {
        \\    const b = bundle;
        \\    const name = b.entries[0].name;
        \\    const other = b.entries[1].name;
        \\    if (other.len != 7 or other[5] != 'y' or other[6] != '!') return 0;
        \\    return name.len + name[2] + name[3];
        \\}
    , "start", 6 + 'c' + 'a');
}

test "named records keep embedded bytes and nested slice bounds across files" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib: Session.Source = .{ .path = "sub/lib.zig", .bytes =
        \\pub const Bundle = struct {
        \\    const Row = struct { name: []const u8, id: u32 = 3, extra: []const u8 = &[0]u8{} };
        \\    data: []const u8,
        \\    labels: []const []const u8 = &[_][]const u8{},
        \\    rows: []const Row = &[_]@This().Row{},
        \\    err: ?anyerror = null,
        \\};
        \\pub const empty: Bundle = .{ .data = "", .err = error.Empty };
        \\pub const bundle: Bundle = .{
        \\    .data = @embedFile("blob"),
        \\    .rows = &[_]Bundle.Row{ .{ .name = "a" }, .{ .name = "xyz", .id = 9 } },
        \\    .labels = &[_][]const u8{ "xy", "q" },
        \\};
    };
    const head =
        \\const lib = @import("sub/lib.zig");
        \\export fn start() usize { return read(lib.bundle); }
        \\fn read(b: lib.Bundle) usize {
        \\    const empty = lib.empty;
        \\    if (empty.err.? != error.Empty or b.err != null) return 6;
        \\    if (empty.rows.len != 0 or empty.labels.len != 0 or b.rows[1].extra.len != 0) return 5;
        \\    if (b.rows.len != 2 or b.rows[0].id != 3 or b.rows[1].id != 9) return 1;
        \\    if (b.rows[1].name.len != 3 or b.rows[1].name[2] != 'z') return 2;
        \\    if (b.labels.len != 2 or b.labels[0].len != 2 or b.labels[1][0] != 'q') return 3;
        \\    if (b.data.len != 3 or b.data[0] != 255 or b.data[1] != 0) return 4;
    ;
    var files = [_]Session.Source{ .{ .path = "root.zig", .bytes = head ++ "return b.data[2]; }" }, lib, .{ .path = "sub/blob", .bytes = "\xff\x00\x2a" } };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "\xff\x00\x17";
    try tests.checkFiles(&s, &files, "start", 23);
    files[0].bytes = head ++ "return b.rows[0].name[1]; }";
    try tests.checkFiles(&s, &files, "start", error.OutOfBounds);
    files[0].bytes = head ++ "return b.labels[2].len; }";
    try tests.checkFiles(&s, &files, "start", error.OutOfBounds);
}

test "embedFile reobserves binary data after edits and a missing file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const unused = @embedFile("absent");
        \\const data = @embedFile("assets/blob.bin");
        \\export fn main() usize { return data.len + data[1] + data[2] + data[data.len]; }
    };
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ "\xff\x00\x19", 28, 0 },
        .{ "\xff\x03\x1a", 32, 1 },
        .{ "\xff\x03\x1a\x07", 33, 0 },
    }, 0..) |edit, i| {
        if (i == 1) try testing.expectError(error.MissingFile, s.compileFiles(&.{root}, "main"));
        const inputs = [_]Session.Source{ root, .{ .path = "assets/blob.bin", .bytes = edit[0] } };
        try tests.checkFiles(&s, &inputs, "main", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
        try testing.expectEqual(@as(usize, @intFromBool(i == 0)), s.committed.?.files.parsed);
    }
}

test "embedFile resolves relative to the declaring file and never parses byte demands" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", "main");
    try testing.expectEqualStrings("sub/lib.zig", (try s.supply(
        \\const data = @embedFile("blob.zig");
        \\export fn main() usize { return data.len + @import("sub/lib.zig").read(); }
    )).?);
    try testing.expect(!s.wantsBytes());
    try testing.expectEqualStrings("blob.zig", (try s.supply(
        \\const data = @embedFile("./blob.zig");
        \\const other = @embedFile("../blob.zig");
        \\pub fn read() usize { return data.len + data[0] + other[0]; }
    )).?);
    try testing.expect(s.wantsBytes());
    try testing.expectEqualStrings("sub/blob.zig", (try s.supply("")).?);
    try testing.expect(s.wantsBytes());
    try testing.expectEqual(null, try s.supply("\x11\xff"));
    try s.generate();
    const image = try s.finish();
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 19 });
}

test "an import and embedFile share one observation in either demand order" {
    const read = "@import(\"dep.zig\").value()";
    const size = "@embedFile(\"dep.zig\").len";
    inline for (.{ false, true }) |bytes_first| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        _ = try s.request("root.zig", "main");
        try testing.expectEqualStrings("std:std.zig", (try s.supply("export fn main() usize { return @import(\"std\").read(); }")).?);
        const expr = if (bytes_first) size ++ " + " ++ read else read ++ " + " ++ size;
        try testing.expectEqualStrings("std:dep.zig", (try s.supply("pub fn read() usize { return " ++ expr ++ "; }")).?);
        try testing.expectEqual(bytes_first, s.wantsBytes());
        try testing.expectEqual(null, try s.supply("pub fn value() usize { return 17; }"));
        try testing.expectEqual(3, s.state.building.files.parsed);
        try testing.expectEqual(1, s.state.building.files.embeds.count());
    }
}

test "string bytes match every hex escape, embedded zero and UTF-8 before codegen" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var buf: [1200]u8 = undefined;
    var out = Io.Writer.fixed(&buf);
    try out.writeAll("export fn main() usize { return \"");
    var expected: [256]u8 = undefined;
    for (&expected, 0..) |*byte, i| {
        byte.* = @intCast(i);
        try out.print("\\x{x:0>2}", .{i});
    }
    try out.writeAll("\\n\\u{1f600}\\x00\".len; }\x00");
    try s.begin(buf[0 .. out.end - 1 :0], "main");
    const data = s.state.building.data.values();
    try testing.expectEqual(1, data.len);
    try testing.expectEqualSlices(u8, &expected, data[0].bytes[0..256]);
    try testing.expectEqualSlices(u8, "\n😀\x00\x00", data[0].bytes[256..]);
}

test "string bindings replay across new files and recheck named lengths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn sum(xs: []const u8) usize {
        \\    var total: usize = xs.len;
        \\    for (xs) |x| total += x;
        \\    return total;
        \\}
        \\export fn main() usize {
        \\    const local = "\x01\x00\n";
        \\    const alias = word;
        \\    var n: usize = local.len;
        \\    for (local) |c| n += c;
        \\    return n + sum(alias) + sum("A") + sum("") + local[1..][2] + ""[0];
        \\}
    ;
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ "const word = \"B\";" ++ body, 147, 0 },
        .{ "const word = \"\\x43\";" ++ body, 148, 2 },
        .{ "const word = \"D\";" ++ body, 149, 2 },
        .{ "const word = \"DE\";" ++ body, 219, 1 },
    }) |case| {
        try tests.checkSource(&s, case[0], "main", case[1]);
        try testing.expectEqual(case[2], s.committed.?.reused);
    }
}

test "string iteration omits the sentinel and explicit bounds can include it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\const text = "abc";
        \\fn pick(xs: []const u8) u8 { return xs[1]; }
        \\export fn main() usize {
        \\    var n: usize = text.len;
        \\    for ("\x01\x00\x02") |c| n += c + 1;
        \\    return n + pick(text) + text[2..4].len + text[2..4][1] + text[1..3][2] + "!"[0];
        \\}
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 142 });
}

test "string sentinel is accessible only until coercion to a plain slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.IndexOutOfBounds, s.compile("export fn main() u8 { return \"x\"[2]; }", "main"));
    try testing.expectError(error.IndexOutOfBounds, s.compile("export fn main() u8 { return \"xy\"[0..1][1]; }", "main"));
    try testing.expectError(error.TypeMismatch, s.compile("fn f(x: []const u16) usize { return x.len; } export fn main() usize { return f(\"x\"); }", "main"));
    const image = try s.compile(
        \\fn at(xs: []const u8, i: usize) u8 { return xs[i]; }
        \\export fn main() u8 { return at("x", 1); }
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .signal = .ILL });
}

test "a string constant selects a part and follows an imported edit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const on = @import("options.zig").on;
        \\const text = "one " ++ (if (on) "two " else "") ++ "three" ++ (if (on) "" else "zz");
        \\export fn start() u8 {
        \\    if (text[text.len] != 0) return 1;
        \\    return @intCast(text.len + text[4]);
        \\}
    };
    for ([_][:0]const u8{ "pub const on = true;", "pub const on = false;", "pub const on = true;" }, [_]u64{ 13 + 't', 11 + 't', 13 + 't' }) |options, expected|
        try tests.checkFiles(&s, &.{ root, .{ .path = "options.zig", .bytes = options } }, "start", expected);
    try testing.expectError(error.ExpectedNamespace, s.begin("const text = \"a\" ++ (if (true) 5 else \"\"); export fn start() u8 { return text.len; }", "start"));
}
