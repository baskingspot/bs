const std = @import("std");
const assert = std.debug.assert;
const Io = std.Io;
const testing = std.testing;
const gpa = testing.allocator;

const paths = @import("import_path");

const Session = @import("Session.zig");
const helpers = @import("tests.zig");

test "a returned switch arm calls an imported function through try" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Tag = enum { a, b };
        \\fn read(comptime method: []const u8, x: u8) error{Bad}!u8 {
        \\    return switch (@field(Tag, method)) {
        \\        .a => try @import("lib.zig").value(x),
        \\        .b => 7,
        \\    };
        \\}
        \\export fn start() u8 { return read("a", 42) catch 1; }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn value(x: u8) error{Bad}!u8 { if (x == 0) return error.Bad; return x; }
        },
    }, "start", 42);
}

test "a re-exported opaque namespace exposes its constructor and methods" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() u8 { const p = api.Cursor.create(); return p.value(); }
        },
        .{ .path = "api.zig", .bytes = "pub const Cursor = @import(\"cursor.zig\").Cursor;" },
        .{ .path = "cursor.zig", .bytes =
        \\pub const Cursor = opaque {
        \\    pub fn create() *Cursor { return @ptrFromInt(8); }
        \\    pub fn value(self: *Cursor) u8 { return @intCast(@intFromPtr(self) + 34); }
        \\};
        },
    }, "start", 42);
}

test "a type switch recognizes reflected factory enum fields and aliases" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Pool = @import("lib.zig").Make(.{});
        \\const Id = Pool.Id;
        \\const R = struct { a: u32, b: Id, c: Pool.Id };
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    inline for (@typeInfo(R).@"struct".field_types) |T| {
        \\        switch (T) { Pool.Id => n += 15, u32 => n += 12, else => n += 1 }
        \\    }
        \\    return n;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\const Config = struct { wide: bool = true };
        \\pub fn Make(comptime config: Config) type {
        \\    return struct { pub const Id = enum(u32) { _ }; wide: bool = config.wide, };
        \\}
        },
    }, "start", 42);
}

test "type parameter member constant names its enclosing enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkSource(&s,
        \\const Scope = struct {
        \\    const Tag = enum(u8) { a = 1, b = 42 };
        \\    const Child = struct { const kind: Tag = .b; };
        \\};
        \\fn kind(comptime T: type) u8 { return @backingInt(T.kind); }
        \\export fn start() u8 { return kind(Scope.Child); }
    , "start", 42);
}

test "a constant record can have an inactive slice variant" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkSource(&s,
        \\const U = union(enum) { n: u32, bytes: []const u8 };
        \\const R = struct { u: U };
        \\const answer: R = .{ .u = .{ .n = 42 } };
        \\fn use(r: R) u8 { return @intCast(r.u.n); }
        \\export fn start() u8 { return use(answer); }
    , "start", 42);
}

test "nested extern field resolves an enum in its enclosing namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkSource(&s,
        \\const Message = struct {
        \\    const Header = extern struct { tag: Tag, len: u32 };
        \\    const Tag = enum(u32) { exit, update };
        \\};
        \\fn read(h: Message.Header) u8 { return @intCast(@backingInt(h.tag) + h.len); }
        \\export fn start() u8 { return read(.{ .tag = .update, .len = 41 }); }
    , "start", 42);
}

test "embedding builtin reads generated source before any import" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const src = @embedFile("builtin");
        \\export fn start() u8 { return if (src.len > 0 and src[src.len] == 0) 42 else 0; }
        },
        .{ .path = "builtin", .bytes = "" },
    }, "start", 42);
}

test "embedded builtin follows output and module changes with unchanged source" {
    var s = Session.init(gpa);
    defer s.deinit();
    var pool = std.heap.ArenaAllocator.init(gpa);
    defer pool.deinit();
    const a = pool.allocator();
    var modules: paths.Modules = .empty;
    try modules.put(a, "app", .{ .root = "root.zig", .deps = .empty });
    try modules.put(a, "lib", .{ .root = "mod:lib:lib.zig", .deps = .empty, .single_threaded = true });
    try modules.getPtr("app").?.deps.put(a, "lib", "lib");
    for ([_]bool{ false, true, false }) |library| {
        _ = if (library) try s.requestLibrary("root.zig") else try s.request("root.zig", null);
        s.setModules(modules);
        try testing.expectEqualStrings("mod:lib:lib.zig", (try s.supply(
            \\export fn read(i: usize) u8 { return @embedFile("builtin")[i] ^ @import("lib").read(i); }
        )).?);
        try testing.expectEqual(null, try s.supply(
            \\pub fn read(i: usize) u8 { return @embedFile("builtin")[i]; }
        ));
        try s.generate();
        const image = try s.finish();
        defer gpa.free(image);
        try testing.expect(std.mem.find(u8, image, if (library) "std.lang.OutputMode = .Lib;" else "std.lang.OutputMode = .Obj;") != null);
        try testing.expect(std.mem.find(u8, image, "pub const single_threaded = true;") != null);
        try testing.expect(std.mem.find(u8, image, "pub const single_threaded = false;") != null);
        try testing.expect(std.mem.find(u8, image, "pub var test_functions:") == null);
    }
}

test "a pointer field accepts a slice of imported records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Row = @import("row.zig").Row;
        \\const Table = struct { rows: []Row = &.{} };
        \\fn fill(t: *Table, rows: []Row) void { t.rows = rows; }
        \\export fn start() u8 {
        \\    var t = Table{};
        \\    var a = [_]Row{.{ .id = 42 }};
        \\    fill(&t, &a);
        \\    return t.rows[0].id;
        \\}
        },
        .{ .path = "row.zig", .bytes = "pub const Row = struct { id: u8 };" },
    }, "start", 42);
}

test "a slice result names an enum through an imported factory alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Pool = @import("lib.zig").Make(.{});
        \\const Id = Pool.Id;
        \\fn ids(words: []const u32) []const Id { return @ptrCast(words); }
        \\export fn start() u8 {
        \\    const words = [_]u32{ 5, 42 };
        \\    return @intCast(@backingInt(ids(&words)[1]));
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\const Config = struct { wide: bool = true };
        \\pub fn Make(comptime config: Config) type {
        \\    return struct { pub const Id = enum(u32) { _ }; wide: bool = config.wide, };
        \\}
        },
    }, "start", 42);
}

test "members of an imported namespace keep separate tables" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const common = @import("item.zig").common;
        \\const Item = @import("item.zig");
        \\const Row = struct { k: u32, item: Item };
        \\const rows = [_]Row{ .{ .k = 1, .item = common.a }, .{ .k = 2, .item = common.b } };
        \\export fn start() u8 {
        \\    var sum: usize = 0;
        \\    for (&rows) |*r| sum += r.k * (r.item.n + r.item.name.len);
        \\    return @intCast(sum);
        \\}
        },
        .{ .path = "item.zig", .bytes =
        \\const Item = @This();
        \\n: u32,
        \\name: []const u8,
        \\pub const common = struct {
        \\    pub const a: Item = .{ .n = 5, .name = "a" };
        \\    pub const b: Item = .{ .n = 15, .name = "bcd" };
        \\};
        },
    }, "start", 42);
}

test "factory column reflects a captured record slice as its element type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Key = []const u8;
        \\const Item = struct { id: u8 };
        \\const Edit = struct { changes: ?lib.Table(Key, []const Item) = null };
        \\export fn start() u8 {
        \\    const list = [_]Item{.{ .id = 42 }};
        \\    const e: Edit = .{ .changes = .{ .map = .init(&.{&list}) } };
        \\    return e.changes.?.map.value[0].id;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Table(comptime K: type, comptime V: type) type {
        \\    if (K != []const u8) @compileError("unsupported key");
        \\    return Wrapper(V);
        \\}
        \\fn Wrapper(comptime V: type) type { return struct { map: @import("box.zig").Wrap(V) }; }
        },
        .{ .path = "box.zig", .bytes =
        \\pub fn Wrap(comptime V: type) type { return Box([]const u8, V, Context, true); }
        \\const Context = struct {};
        \\fn Box(comptime K: type, comptime V: type, comptime _: type, comptime _: bool) type {
        \\    return struct {
        \\        pub const Data = struct { value: V, x: K };
        \\        pub const DataList = @import("list.zig").List(Data);
        \\        value: V, data: DataList,
        \\        pub fn init(list: []const V) @This() {
        \\            const result: @This() = .{ .value = list[0], .data = .{ .x = 0 } };
        \\            if (result.data.items(true).len != 0) unreachable;
        \\            return result;
        \\        }
        \\    };
        \\}
        },
        .{ .path = "list.zig", .bytes =
        \\pub fn List(comptime T: type) type {
        \\    return struct {
        \\        x: u32,
        \\        fn FieldType(comptime _: bool) type { return @FieldType(T, "value"); }
        \\        pub fn items(_: @This(), comptime flag: bool) []const FieldType(flag) {
        \\            const F = FieldType(flag);
        \\            return &[_]F{};
        \\        }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "factory method accepts a slice of captured record slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Key = []const u8;
        \\const Item = struct { id: u8 };
        \\const Edit = struct { changes: ?lib.Table(Key, []const Item) = null };
        \\export fn start() u8 {
        \\    const list = [_]Item{.{ .id = 42 }};
        \\    const e: Edit = .{ .changes = .init(&.{&list}) };
        \\    return e.changes.?.value[0].id;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Table(comptime K: type, comptime V: type) type {
        \\    if (K != []const u8) @compileError("unsupported key");
        \\    return Box(V);
        \\}
        \\fn Box(comptime V: type) type {
        \\    return struct {
        \\        value: V,
        \\        pub fn init(list: []const V) @This() { return .{ .value = list[0] }; }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "optional imported factory field initializes and loads through a pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Edit = struct { changes: ?lib.Pair(u8, u16) = null };
        \\fn get(e: *const Edit) u8 {
        \\    const pair = e.changes orelse return 1;
        \\    return pair.key;
        \\}
        \\export fn start() u8 {
        \\    const e: Edit = .{ .changes = .{ .key = 41, .value = 3 } };
        \\    const empty: Edit = .{};
        \\    return get(&e) + get(&empty);
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Pair(comptime K: type, comptime V: type) type {
        \\    return struct { key: K, value: V };
        \\}
        },
    }, "start", 42);
}

test "optional imported factory forwards a captured record slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Key = []const u8;
        \\const Item = struct { id: u8 };
        \\const Edit = struct { changes: ?lib.Table(Key, []const Item) = null };
        \\export fn start() u8 { return @sizeOf(Edit); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Table(comptime K: type, comptime V: type) type {
        \\    if (K != []const u8) @compileError("unsupported key");
        \\    return Box(V);
        \\}
        \\fn Box(comptime V: type) type { return struct { values: V }; }
        },
    }, "start", 24);
}

test "copied result with an optional union and an imported nested optional payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const State = @import("state.zig");
        \\const Node = struct {
        \\    const Iter = struct { state: State };
        \\    fn iter(x: u8) Iter { return .{ .state = .{ .value = x } }; }
        \\};
        \\export fn start() u8 { return Node.iter(42).state.value; }
        },
        .{ .path = "state.zig", .bytes =
        \\const Token = union(enum) { id: Id, other: void };
        \\const Id = struct {
        \\    value: ?Value,
        \\    const Value = struct { kind: enum { a, b }, loc: Loc };
        \\};
        \\const Loc = @import("loc.zig");
        \\value: u8,
        \\pending: ?Token = null,
        },
        .{ .path = "loc.zig", .bytes = "offset: u32," },
    }, "start", 42);
}

test "qualified file record initialized by a conditional with a fallible arm" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn read(b: bool) !u8 {
        \\    var file: lib.io.File = if (b) blk: {
        \\        break :blk try lib.io.File.open();
        \\    } else lib.io.File.input();
        \\    file.n += 1;
        \\    return file.n;
        \\}
        \\export fn start() u8 { return (read(true) catch 0) + (read(false) catch 0); }
        },
        .{ .path = "lib.zig", .bytes = "pub const io = @import(\"io.zig\");" },
        .{ .path = "io.zig", .bytes = "pub const File = @import(\"File.zig\");" },
        .{ .path = "File.zig", .bytes =
        \\n: u8,
        \\pub fn open() !@This() { return .{ .n = 32 }; }
        \\pub fn input() @This() { return .{ .n = 8 }; }
        },
    }, "start", 42);
}

test "qualified calls keep sibling imports separate across specializations" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const A = struct {
        \\    const lib = @import("a.zig");
        \\    fn get(comptime n: u8) u8 { return lib.read() + n; }
        \\};
        \\const B = struct {
        \\    const lib = @import("b.zig");
        \\    fn get() u8 { return lib.read(); }
        \\};
        \\export fn probe() u8 { return A.get(1) + A.get(2) + B.get(); }
        },
        .{ .path = "a.zig", .bytes = "pub fn read() u8 { return 10; }" },
        .{ .path = "b.zig", .bytes = "pub fn read() u8 { return 19; }" },
    }, "probe", 42);
}

test "a local record field selects a union through a captured import member" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\export fn probe() u8 {
        \\    const Color = @import("types.zig").Color;
        \\    const cases = [_]struct { bg: Color.Args }{ .{ .bg = .{ .a = 42 } } };
        \\    return cases[0].bg.a;
        \\}
        },
        .{ .path = "types.zig", .bytes =
        \\pub const Color = struct { pub const Args = union(enum) { a: u8, b: u8 }; };
        },
    };
    try helpers.checkFiles(&s, &files, "probe", 42);
}

test "unionInit resolves an imported union as the declared result type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const types = @import("types.zig");
        \\export fn probe() u8 {
        \\    const v: types.U = @unionInit(types.U, "a", 42);
        \\    return v.a;
        \\}
        },
        .{ .path = "types.zig", .bytes =
        \\pub const U = union(enum) { a: u8, b: u8 };
        },
    };
    try helpers.checkFiles(&s, &files, "probe", 42);
}

test "an imported block constructs a method receiver in its own file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const cells = @import("cell.zig");
        \\export fn start() u8 { return cells.list.get(); }
        },
        .{ .path = "cell.zig", .bytes =
        \\const Cell = struct {
        \\    n: u8,
        \\    pub fn get(self: Cell) u8 { return self.n; }
        \\};
        \\fn init(n: u8) Cell { return .{ .n = n }; }
        \\pub const list = blk: {
        \\    @setEvalBranchQuota(3000);
        \\    break :blk init(42);
        \\};
        },
    }, "start", 42);
}

test "a file field can use a union tag returned by a type function" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() u8 {
        \\    var item: api.Item = .init(40);
        \\    item.n += 2;
        \\    return if (item.tag == .ok) item.n else 0;
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub const Item = @import(\"Item.zig\");" },
        .{ .path = "Item.zig", .bytes =
        \\const meta = @import("meta.zig");
        \\const U = union(enum) { bad: u32, ok };
        \\tag: meta.Tag(U),
        \\n: u8,
        \\pub fn init(n: u8) @This() { return .{ .n = n, .tag = .ok }; }
        },
        .{ .path = "meta.zig", .bytes =
        \\pub fn Tag(comptime T: type) type { return @typeInfo(T).@"union".tag_type.?; }
        },
    }, "start", 42);
}

test "a generic calls methods on distinct inline union fields of an imported struct" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Pair = @import("lib.zig").Pair;
        \\fn read(value: anytype) u8 { return value.get(); }
        \\fn sum(p: *const Pair) u8 { return read(p.left) + read(p.right); }
        \\export fn start() u8 {
        \\    const pair: Pair = .{ .left = .{ .n = 7 }, .right = .{ .n = 5 } };
        \\    return sum(&pair);
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Pair = struct {
        \\    left: union(enum) { n: u8, pub fn get(self: @This()) u8 { return self.n; } },
        \\    right: union(enum) { n: u8, pub fn get(self: @This()) u8 { return self.n + 30; } },
        \\};
        },
    }, "start", 42);
}

test "an imported inline union payload has its own method scope" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Packet = @import("lib.zig").Packet;
        \\fn get(p: *const Packet) u8 { return p.data.x.read(); }
        \\export fn start() u8 {
        \\    var p: Packet = undefined;
        \\    p.data = .{ .x = .{ .n = .yes } };
        \\    return get(&p);
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Packet = struct {
        \\    pub const Kind = enum(u8) { no, yes };
        \\    pub const Data = union {
        \\        x: struct { n: Kind, pub fn read(self: @This()) u8 { return if (self.n == .yes) 42 else 0; } },
        \\        y: u16,
        \\    };
        \\    data: Data,
        \\};
        },
    }, "start", 42);
}

test "an imported tagged union can name a file as its payload type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\export fn start() u8 { return @import("data.zig").value(.{ .code = 42 }); }
        },
        .{ .path = "data.zig", .bytes =
        \\pub const Reason = union(enum) { note: @import("note.zig"), code: u8 };
        \\pub fn value(r: Reason) u8 { return r.code; }
        },
        .{ .path = "note.zig", .bytes = "n: usize," },
    }, "start", 42);
}

test "factory callbacks distinguish anonymous namespaces with the same method name" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkSource(&s,
        \\fn Box(comptime f: fn (u8) u8) type { return struct { pub const call = f; }; }
        \\const A: type = Box(struct { fn handler(n: u8) u8 { return n + 4; } }.handler);
        \\const B: type = Box(struct { fn handler(n: u8) u8 { return n - 2; } }.handler);
        \\export fn start() u8 { return A.call(29) + B.call(11); }
    , "start", 42);
}

test "a type selector distinguishes a function alias from a namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkSource(&s,
        \\const Impl = struct { pub fn f() u8 { return 37; } };
        \\const handler = foo;
        \\fn foo() void {}
        \\const Selected: type = b: {
        \\    if (@TypeOf(handler) != type) break :b Impl;
        \\    break :b handler;
        \\};
        \\export fn start() u8 { return Selected.f(); }
    , "start", 37);
}

test "a nested global copies an imported record member initializer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const State = struct {
        \\    var g: lib.Value = .init;
        \\    fn get() u32 { g.x += 2; return g.x; }
        \\};
        \\export fn start() u32 { return State.get(); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Value = extern struct { x: u32, pub const init: Value = .{ .x = 29 }; };
        },
    };
    try helpers.checkFiles(&s, &files, "start", 31);
}

test "constant array with an imported element type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\pub const Item = struct { n: u8 };
        \\export fn start() u8 {
        \\    var sum: u8 = 0;
        \\    for (@import("data.zig").items) |item| sum += item.n;
        \\    return sum;
        \\}
        },
        .{ .path = "data.zig", .bytes =
        \\pub const items = [_]@import("root.zig").Item{ .{ .n = 40 }, .{ .n = 2 } };
        },
    };
    try helpers.checkFiles(&s, &files, "start", 42);
}

test "imported record slices keep their strings across returns and edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\pub const Item = struct { label: []const u8, text: []const u8 };
        \\pub const rows: []const Item = &.{
        \\    .{ .label = "a", .text = "foo" },
        \\    .{ .label = "b", .text =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const m = @import("rows.zig");
        \\noinline fn get() []const m.Item { return m.rows; }
        \\export fn start() u8 { return get()[1].text[0]; }
        },
        .{ .path = "rows.zig", .bytes = head ++ "\"*\" }, };" },
    };
    try helpers.checkFiles(&s, &files, "start", 42);
    files[1].bytes = head ++ "\"!\" }, };";
    try helpers.checkFiles(&s, &files, "start", 33);
}

test "imported rows relocate slices of records" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Item = struct { n: u32 };
        \\pub const Row = struct { items: []const Item };
        \\export fn start() u32 {
        \\    var sum: u32 = 0;
        \\    for (@import("data.zig").rows) |row| {
        \\        for (row.items) |item| sum += item.n;
        \\    }
        \\    return sum;
        \\}
        },
        .{ .path = "data.zig", .bytes =
        \\pub const rows = [_]@import("root.zig").Row{
        \\    .{ .items = &.{ .{ .n = 30 }, .{ .n = 5 } } },
        \\    .{ .items = &.{ .{ .n = 7 } } },
        \\};
        },
    };
    try helpers.checkFiles(&s, &files, "start", 42);
}

test "a result factory captures a computed record slice and function table" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Slot(comptime T: type) type { return struct { n: T, label: []const u8 }; }
        \\fn make(comptime s: []const u8) [s.len]Slot(u16) {
        \\    return .{ .{ .n = 7, .label = "first" }, .{ .n = 40, .label = "last" } };
        \\}
        \\fn Field(comptime T: type, comptime slots: []const Slot(T)) type {
        \\    return if (slots.len == 2) T else u8;
        \\}
        \\fn Result(comptime T: type, comptime slots: []const Slot(T), comptime ops: anytype) type {
        \\    return struct {
        \\        n: Field(T, slots),
        \\        fn read(self: @This()) T {
        \\            if (slots[1].label[0] != 'l') return 0;
        \\            return ops.add(slots[1].n) + self.n;
        \\        }
        \\    };
        \\}
        \\fn apply(comptime T: type, comptime slots: []const Slot(T), comptime ops: anytype) !Result(T, slots, ops) {
        \\    inline for (slots) |*slot| {
        \\        switch (slot.n) {
        \\            7, 40 => {},
        \\            else => @compileError("unexpected slot"),
        \\        }
        \\    }
        \\    return .{ .n = 1 };
        \\}
        \\const global = make("ab");
        \\const GlobalResult = Result(u16, &global, @import("ops.zig").ops);
        \\fn readGlobal(r: GlobalResult) u16 { return r.read(); }
        \\export fn start() u16 {
        \\    const slots = comptime make("ab");
        \\    const other = apply(u16, &global, @import("ops.zig").ops) catch return 0;
        \\    if (readGlobal(other) != 42) return 0;
        \\    const result = apply(u16, &slots, @import("ops.zig").ops) catch return 0;
        \\    return result.read();
        \\}
    ;
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "ops.zig", .bytes = "fn inc(n: u16) u16 { return n + 1; } pub const ops = .{ .add = inc };" },
    };
    try helpers.checkFiles(&s, &files, "start", 42);
}

test "a comptime switch selects a function table entry for a runtime call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\fn apply(comptime which: u8, comptime table: anytype, x: u8) u8 {
        \\    const f = comptime switch (which) { 0 => null, else => @field(table, "inc") };
        \\    return f(x);
        \\}
        \\export fn start() u8 { return apply(1, @import("ops.zig").ops, 41); }
        },
        .{ .path = "ops.zig", .bytes =
        \\fn inc(x: u8) u8 { return x + 1; }
        \\pub const ops = .{ .inc = inc };
        },
    }, "start", 42);
}

test "a constant inferred from an imported enum member follows edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const defaults = @import("defaults.zig");
        \\const Format = @import("types.zig").Format;
        \\fn select(flag: bool) Format { return if (flag) .a else defaults.format; }
        \\export fn start() u8 { return @intFromEnum(select(false)); }
        },
        .{ .path = "defaults.zig", .bytes = "const t = @import(\"types.zig\"); pub const format = t.Format.b;" },
        .{ .path = "types.zig", .bytes = "pub const Format = enum(u8) { a = 7, b = 42 };" },
    };
    try helpers.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "const t = @import(\"types.zig\"); pub const format = t.Format.a;";
    try helpers.checkFiles(&s, &files, "start", 7);
}

test "a function table calls a re-exported factory with a caller enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Choice = enum { a, b };
        \\const parsers = .{ .command = lib.ops.make(Choice), .number = lib.ops.inc };
        \\fn apply(comptime table: anytype) u8 {
        \\    const choice = table.command(table.number(0)) catch return 0;
        \\    return if (choice == .b) 42 else 1;
        \\}
        \\export fn start() u8 { return apply(parsers); }
        },
        .{ .path = "lib.zig", .bytes = "pub const ops = @import(\"ops.zig\");" },
        .{ .path = "ops.zig", .bytes =
        \\pub fn inc(x: u8) u8 { return x + 1; }
        \\pub fn make(comptime T: type) fn(u8) error{Bad}!T {
        \\    return struct { fn parse(x: u8) error{Bad}!T { return if (x == 1) .b else error.Bad; } }.parse;
        \\}
        },
    }, "start", 42);
}

test "an imported comptime function table keeps each factory specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    const operations =
        \\fn inc(x: u16) u16 { return x + 1; }
        \\fn add(comptime T: type, comptime n: u16) fn(u16) error{Bad}!T {
        \\    return struct { fn run(x: u16) error{Bad}!T { return x + n; } }.run;
        \\}
        \\pub const ops = .{ .first = inc, .second = add(u16, 3), .third = add(u16,
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\fn Result(comptime nums: []const u16, comptime table: anytype) type {
        \\    _ = nums; _ = table; return u16;
        \\}
        \\fn apply(comptime nums: []const u16, comptime table: anytype) Result(nums, table) {
        \\    const x = table.second(table.first(nums[0])) catch return 0;
        \\    return table.third(x) catch 0;
        \\}
        \\export fn start() u16 { return apply(&.{31}, @import("ops.zig").ops); }
        },
        .{ .path = "ops.zig", .bytes = operations ++ "7) };" },
    };
    try helpers.checkFiles(&s, &files, "start", 42);
    files[1].bytes = operations ++ "9) };";
    try helpers.checkFiles(&s, &files, "start", 44);
}

test "a sibling factory takes a named integer and exports another specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const rows = @import("rows.zig");
        \\const Sheet = struct {
        \\    const width = 7;
        \\    const Line = rows.Row(width);
        \\    const Item = Line.Item;
        \\    fn size() usize { return Item.size(); }
        \\    const Page = struct {
        \\        line: Line,
        \\        item: Item,
        \\        fn make() Page { return undefined; }
        \\    };
        \\};
        \\export fn start() usize {
        \\    const page = Sheet.Page.make();
        \\    return @sizeOf(@TypeOf(page)) + Sheet.size();
        \\}
        },
        .{ .path = "rows.zig", .bytes =
        \\fn Cell(comptime n: comptime_int) type {
        \\    return struct { bytes: [n]u8, pub fn size() usize { return n; } };
        \\}
        \\pub fn Row(comptime n: comptime_int) type {
        \\    return struct { pub const Item = Cell(n); cell: Item };
        \\}
        },
    };
    try helpers.checkFiles(&s, &files, "start", 21);
}

test "typed empty record defaults preserve borrows through optional output pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const lib = @import("lib.zig");
        \\fn save(out: ?*lib.Info) void {
    ;
    const tail =
        \\    if (out) |p| p.* = .{ .name = name };
        \\}
        \\export fn start() u8 {
        \\    var info = lib.Info{};
        \\    save(&info);
        \\    return info.name.long.?[0];
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "const name = lib.Name{ .long = \"*\" };" ++ tail },
        .{ .path = "lib.zig", .bytes =
        \\pub const Name = struct { long: ?[]const u8 = null };
        \\pub const Info = struct { name: Name = Name{} };
        },
    };
    try helpers.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "var buf = [_]u8{42}; const name = lib.Name{ .long = &buf };" ++ tail;
    gpa.free(try s.compileFiles(&files, "start"));
}

test "reflection follows an imported anonymous record alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const source = @import("table.zig");
        \\const tables = source.tables;
        \\export fn start() u8 {
        \\    const info = @typeInfo(@TypeOf(tables)).@"struct";
        \\    return @sizeOf(info.field_types[1]);
        \\}
        },
        .{ .path = "table.zig", .bytes = "pub const tables = .{ .a = @as(u8, 1), .b = @as(u16, 2) };" },
    };
    try helpers.checkFiles(&s, &files, "start", 2);
    files[1].bytes = "pub const tables = .{ .a = @as(u8, 1), .b = @as(u32, 2) };";
    try helpers.checkFiles(&s, &files, "start", 4);
}

test "a multiline forwarding factory binds qualified types, enum literals and functions" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Outer = struct { inner: lib.Wrap(u8) };
        \\fn read(obj: Outer) u8 { return obj.inner.second.x; }
        \\export fn start() u8 { return read(.{ .inner = .{ .first = 1, .second = .{ .x = 42 } } }); }
        },
        .{ .path = "lib.zig", .bytes =
        \\const types = @import("types.zig");
        \\const Kind = enum { left, right };
        \\fn accept(x: u8) bool { return x != 0; }
        \\fn Pair(comptime T: type, comptime U: type, comptime k: Kind, comptime check: fn (u8) bool) type {
        \\    return struct {
        \\        first: T, second: U,
        \\        pub fn ok() bool { return k == .left and check(1); }
        \\    };
        \\}
        \\pub fn Wrap(comptime T: type) type {
        \\    return Pair(
        \\        T,
        \\        types.Val,
        \\        .left,
        \\        accept,
        \\    );
        \\}
        },
        .{ .path = "types.zig", .bytes = "pub const Val = struct { x: u8 };" },
    };
    try helpers.checkFiles(&s, &files, "start", 42);
    files[0].bytes =
        \\const lib = @import("lib.zig");
        \\const Outer = struct { inner: lib.Wrap(u8) };
        \\fn read(obj: Outer) u8 { return @backingInt(obj.inner.second); }
        \\export fn start() u8 { return read(.{ .inner = .{ .first = 1, .second = .answer } }); }
    ;
    files[2].bytes = "pub const Val = enum(u8) { zero, answer = 37 };";
    try helpers.checkFiles(&s, &files, "start", 37);
    const edited = try gpa.dupeSentinel(u8, files[1].bytes, 0);
    defer gpa.free(edited);
    const member = std.mem.find(u8, edited, "left, right").?;
    @memcpy(edited[member..][0..4], "back");
    files[1].bytes = edited;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "slice pointer comparisons reconcile incomplete imported elements in either order" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Screen = @import("screen.zig");
        \\const Cursor = Screen.Cursor;
        \\const View = struct {
        \\    screen: Screen,
        \\    state: struct { prev: []const Cursor = &.{} } = .{},
        \\    fn check(self: *View) u8 {
        \\        const changed = self.state.prev.ptr != self.screen.items.ptr;
        \\        const same = self.screen.items.ptr == self.state.prev.ptr;
        \\        return if (changed != same) 42 else 0;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var view: View = .{ .screen = .{} };
        \\    return view.check();
        \\}
        },
        .{ .path = "screen.zig", .bytes =
        \\pub const Cursor = struct { row: u16 = 0, col: u16 = 0 };
        \\items: []Cursor = &.{},
        },
    };
    try helpers.checkFiles(&s, &files, "start", 42);
}

test "file result field computes its integer type from an imported function" {
    var s = Session.init(gpa);
    defer s.deinit();
    const row =
        \\const h = @import("helper.zig");
        \\n: h.Backing(Kind),
        \\pub fn init(n: u16) @This() { return .{ .n = n }; }
        \\const Kind =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Row = @import("row.zig");
        \\export fn start() u8 { return @truncate(Row.init(298).n); }
        },
        .{ .path = "row.zig", .bytes = row ++ " enum(u16) { a, _ };" },
        .{ .path = "helper.zig", .bytes =
        \\pub fn Backing(comptime T: type) type {
        \\    return switch (@typeInfo(T)) {
        \\        .@"enum" => |e| e.tag_type,
        \\        else => @compileError("expected enum"),
        \\    };
        \\}
        },
    };
    try helpers.checkFiles(&s, &files, "start", 42);
    files[1].bytes = row ++ " enum(u8) { a, _ };";
    try testing.expectError(error.NarrowingReturn, s.compileFiles(&files, "start"));
}

test "loop const infers a declaration literal call from the imported result type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const T = @import("types.zig");
        \\fn go(cpu: T.Cpu, os: T.Os, abis: []const T.Abi) u8 {
        \\    var len: u8 = 0;
        \\    for (abis) |abi| {
        \\        const ld: T.Link = .standard(cpu, os.tag, abi);
        \\        len += ld.len;
        \\    }
        \\    return len;
        \\}
        \\export fn start() u8 { return go(.{ .n = 10 }, .{ .tag = .b }, &.{ .b, .a, .b }); }
    ;
    const types =
        \\pub const Cpu = struct { n: u8 };
        \\pub const Os = struct { tag: Tag, pub const Tag = enum { a, b }; };
        \\pub const Abi = enum { a, b };
        \\pub const Link = struct {
        \\    len: u8,
        \\    pub fn standard(cpu: Cpu, tag: Os.Tag, abi: Abi) Link {
        \\        return .{ .len = cpu.n + @as(u8, @backingInt(tag)) + weight * @as(u8, @backingInt(abi)) };
        \\    }
        \\};
        \\const weight =
    ;
    inline for (.{ " 2;", " 5;" }, .{ 37, 43 }) |weight, expected| {
        try helpers.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "types.zig", .bytes = types ++ weight },
        }, "start", expected);
    }
}

test "reflected pointer slices freeze named records and their interior strings across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const R = struct { n: u8, name: []const u8 };
        \\fn run(comptime T: type) []const *const R {
        \\    const names = @typeInfo(T).@"struct".decl_names;
        \\    var ptrs: [names.len]*const R = undefined;
        \\    for (names, 0..) |name, i| ptrs[i] = &@field(T, name);
        \\    const final = ptrs;
        \\    return &final;
        \\}
        \\export fn start() u8 {
        \\    const list =
    ;
    const suffix =
        \\ run(Items);
        \\    if (list[0] != &Items.a) return 0;
        \\    return list[0].n - list[1].n + list[1].name[2];
        \\}
        \\const Items = struct {
        \\    pub const a: R = .{ .n = 42, .name = "xyz" };
        \\    pub const b: R = .{ .n = 4, .name =
    ;
    const source = prefix ++ " comptime" ++ suffix;
    try helpers.checkSource(&s, source ++ " \"abc\" }; };", "start", 137);
    try helpers.checkSource(&s, source ++ " \"abd\" }; };", "start", 138);
    // Runtime iteration is valid, but @field requires a comptime-known name.
    try testing.expectError(error.RuntimeArgument, s.compile(prefix ++ suffix ++ " \"abc\" }; };", "start"));
}

test "a late import retries frozen rows and named records only within this revision" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Row = struct { n: u8, name: []const u8 };
        \\const rows = blk: {
        \\    var a: [1]Row = undefined;
        \\    a[0] = .{ .n = @import("input.zig").n, .name = "ab" };
        \\    break :blk a;
        \\};
        \\const Items = struct { pub const item: Row = .{ .n = 0, .name = "xyz" }; };
        \\export fn start() u8 {
        \\    const a: []const Row = &rows;
        \\    const b = &Items.item;
        \\    return a[0].n + a[0].name[1] + b.name[0] - @import("std").n;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "input.zig", .bytes = "pub const n = 0;" },
        .{ .path = "std:std.zig", .bytes = "pub const n = 176;" },
    };
    _ = try s.request("root.zig", "start");
    try testing.expectEqualStrings("input.zig", (try s.supply(root)).?);
    try testing.expectEqualStrings("std:std.zig", (try s.supply(files[1].bytes)).?);
    try testing.expectEqual(2, s.state.discovering.queue.?.initializers.ready);
    try testing.expectEqual(null, try s.supply(files[2].bytes));
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    try helpers.checkImage(&files, "start", 42, image);
    files[1].bytes = "pub const n = 2;";
    try helpers.checkFiles(&s, &files, "start", 44);
}

test "late imports replay generated labels but edits recompute them" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\export fn start() u8 {
        \\    const E = @Enum(u8, .exhaustive, names: {
        \\        var names: [2][]const u8 = undefined;
        \\        names[0] = @import("input.zig").first;
        \\        names[1] = @import("input.zig").second;
        \\        break :names &names;
        \\    }, &.{ 37, 9 });
        \\    return @backingInt(E.long) + @import("std").n;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "input.zig", .bytes = "pub const first = \"long\"; pub const second = \"b\";" },
        .{ .path = "std:std.zig", .bytes = "pub const n = 5;" },
    };
    _ = try s.request("root.zig", "start");
    try testing.expectEqualStrings("input.zig", (try s.supply(root)).?);
    try testing.expectEqualStrings("std:std.zig", (try s.supply(files[1].bytes)).?);
    try testing.expectEqual(1, s.state.discovering.queue.?.initializers.ready);
    try testing.expectEqual(null, try s.supply(files[2].bytes));
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    try helpers.checkImage(&files, "start", 42, image);
    files[1].bytes = "pub const first = \"b\"; pub const second = \"long\";";
    try helpers.checkFiles(&s, &files, "start", 14);
}

test "empty imported arrays retain nominal record identity after alias edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const tail = "; pub const items: [0]Item = .{};";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const table = @import("table.zig");
        \\fn list() []const api.Cpu.Feature { return &table.items; }
        \\export fn start() usize { return list().len; }
        },
        .{ .path = "api.zig", .bytes =
        \\pub const Cpu = struct {
        \\    pub const Feature = struct { name: []const u8, other: ?[:0]const u8 };
        \\    pub const Model = struct { name: []const u8, other: ?[:0]const u8 };
        \\};
        },
        .{ .path = "table.zig", .bytes = "const api = @import(\"api.zig\"); const Item = api.Cpu.Feature" ++ tail },
    };
    try helpers.checkFiles(&s, &files, "start", 0);
    files[2].bytes = "const api = @import(\"api.zig\"); const Item = api.Cpu.Model" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "named record addresses share storage across callers and follow initializer edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api =
        \\pub const Cpu = struct { pub const Model = struct { n: u8, name: []const u8, llvm: ?[:0]const u8 }; };
        \\const Model = Cpu.Model;
        \\pub const cpu = struct { pub const generic: Model = .{ .name = "arm", .llvm =
    ;
    const present = api ++ " \"llvm\", .n =";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn read(model: *const api.Cpu.Model) u8 {
        \\    const str = model.llvm;
        \\    if (str == null) return model.n + 1;
        \\    return if (model == &api.cpu.generic and str.?[2] == 'v' and model.name[1] == 'r') model.n else 0;
        \\}
        \\export fn start() u8 { const ptr = &api.cpu.generic; return read(ptr); }
        },
        .{ .path = "api.zig", .bytes = present ++ " 42 }; };" },
    };
    try helpers.checkFiles(&s, &files, "start", 42);
    files[1].bytes = api ++ " null, .n = 42 }; };";
    try helpers.checkFiles(&s, &files, "start", 43);
    files[1].bytes = present ++ " 17 }; };";
    try helpers.checkFiles(&s, &files, "start", 17);
}

test "foreign nested pointer fields follow their declaring record across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api =
        \\pub const Cpu = struct {
        \\    pub const Model = struct { n: u8 };
        \\    pub const Other = struct { n: u8 };
        \\    model: *const
    ;
    const valid = api ++ " Model, };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Cpu = @import("api.zig").Cpu;
        \\fn read(cpu: *const Cpu, model: *const Cpu.Model) u8 {
        \\    return if (cpu.model == model) cpu.model.n else 0;
        \\}
        \\export fn start() u8 {
        \\    const m = Cpu.Model{ .n = 42 };
        \\    const cpu = Cpu{ .model = &m };
        \\    return read(&cpu, &m);
        \\}
        },
        .{ .path = "api.zig", .bytes = valid },
    };
    try helpers.checkFiles(&s, &files, "start", 42);
    files[1].bytes = api ++ " Other, };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = valid;
    try helpers.checkFiles(&s, &files, "start", 42);
}

test "a fallible record return initializes an imported union tuple" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Node = @import("api.zig").Node;
        \\const Group = struct { len: usize, data: Node.Data, trailing: bool };
        \\fn make(items: []const Node.Index) error{Full}!Group {
        \\    if (items.len > 2) return error.Full;
        \\    return Group{
        \\        .len = items.len,
        \\        .data = .{ .pair = .{
        \\            if (items.len >= 1) items[0].convert() else .none,
        \\            if (items.len >= 2) items[1].convert() else .none,
        \\        } },
        \\        .trailing = false,
        \\    };
        \\}
        \\fn read(node: Node) u32 { return @backingInt(node.data.pair[1]); }
        \\export fn start() u32 {
        \\    const a = make(&.{.first}) catch return 1;
        \\    const b = make(&.{.first, .second}) catch return 2;
        \\    return read(.{ .data = a.data }) + read(.{ .data = b.data });
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\pub const Node = struct {
        \\    data: Data,
        \\    pub const Index = enum(u32) {
        \\        first = 2, second = 35,
        \\        pub fn convert(i: Index) Opt { return @fromBackingInt(@backingInt(i)); }
        \\    };
        \\    pub const Opt = enum(u32) { none = 7, _ };
        \\    const Flags = packed struct(u32) { count: u31, last: bool };
        \\    const Range = struct { start: Index, end: Index };
        \\    pub const Data = union { pair: struct { Opt, Opt }, flags: struct { Index, Flags }, range: Range };
        \\};
        },
    };
    try helpers.checkFiles(&s, &files, "start", 42);
}

test "anytype distinguishes imported nested records with the same leaf name" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn read(x: anytype) u16 { return @backingInt(x.index); }
        \\export fn start() u16 {
        \\    return read(api.A.Pair{ .index = .first }) + read(api.B.Pair{ .index = .second });
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\pub const A = struct {
        \\    const Index = enum(u8) { first = 7 };
        \\    pub const Pair = struct { index: Index };
        \\};
        \\pub const B = struct {
        \\    const Index = enum(u16) { second = 305 };
        \\    pub const Pair = struct { index: Index };
        \\};
        },
    };
    try helpers.checkFiles(&s, &files, "start", 312);
}

test "imported union tuple literals resolve payloads in the declaring file" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Node = @import("api.zig").Node;
        \\fn read(flag: bool) u16 {
        \\    var buf: [1]Node.Data = undefined;
        \\    buf[0] = .{ .pair = .{ .first, if (flag) Node.get() else .first } };
        \\    return @backingInt(buf[0].pair[1]);
        \\}
        \\export fn start() u16 { return read(true) - read(false); }
        },
        .{ .path = "api.zig", .bytes =
        \\pub const Node = struct {
        \\    const Index = enum(u16) { first = 7, last = 315 };
        \\    pub fn get() Index { return .last; }
        \\    pub const Data = union { pair: struct { Index, Index }, token: u32 };
        \\};
        },
    };
    try helpers.checkFiles(&s, &files, "start", 308);
}

test "file field switch binds a constant union payload for the array length and default" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Buffer = @import("Buffer.zig");
        \\export fn start() u8 {
        \\    const b: Buffer = .{};
        \\    return @intCast(b.bytes.len + b.bytes[1]);
        \\}
    };
    const debug = "switch (@import(\"builtin\").mode) { .debug, .safe => true, .fast, .small => false }";
    inline for (.{ "9", "24", "25", "25" }, .{ debug, debug, debug, "false" }, .{ 9, 10, 11, 21 }) |bits, enabled, expected| {
        const buffer: Session.Source = .{ .path = "Buffer.zig", .bytes =
            \\bytes: switch (policy) {
            \\    .fixed => |n| [(n + 7) >> 3]u8,
            \\    .off => [4]u8,
            \\} = switch (policy) {
            \\    .fixed => @splat(7),
            \\    .off => @splat(17),
            \\},
            \\const policy: @TypeOf(hint) = if (enabled) hint else .off;
            \\const hint: union(enum) { fixed: usize, off } = .{ .fixed =
        ++ bits ++ " }; const enabled = " ++ enabled ++ ";" };
        try helpers.checkFiles(&s, &.{ root, buffer }, "start", expected);
    }
}

test "file field selects an anonymous enum and replays its conditional default" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Choice = @import("Choice.zig");
        \\export fn start() u8 {
        \\    const b: Choice = .{};
        \\    return if (b.mode == .high) 37 else 12;
        \\}
    };
    inline for (.{ ".high", ".low" }, .{ 37, 12 }) |value, expected| {
        const choice: Session.Source = .{ .path = "Choice.zig", .bytes =
            \\const active = switch (@import("builtin").mode) { .debug, .safe => true, .fast, .small => false };
            \\mode: if (active) enum { low, high } else void = if (active)
        ++ value ++ " else {}," };
        try helpers.checkFiles(&s, &.{ root, choice }, "start", expected);
    }
}

test "return coercion locates each nominal type in the current revision" {
    var s = Session.init(gpa);
    defer s.deinit();
    const lib = "pub const Item = struct { n: u8 };\npub fn read() Item { return .{ .n = 42 }; }";
    const head = "const lib = @import(\"lib.zig\");\nconst Row = struct { n: u8 };\nfn get() ";
    const tail = " { return lib.read(); }\nexport fn start() u8 { return get().n; }";
    const good = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "lib.Item" ++ tail },
        .{ .path = "lib.zig", .bytes = lib },
    };
    try helpers.checkFiles(&s, &good, "start", 42);
    for ([_]bool{ false, true }) |moved| {
        const bad = head ++ "Row" ++ tail;
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = if (moved) "\n" ++ bad else bad },
            .{ .path = "lib.zig", .bytes = if (moved) "\n\n" ++ lib else lib },
        };
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        for ([_]*Session{ &s, &fresh }) |session| {
            try testing.expectError(error.TypeMismatch, session.beginFiles(&files, "start"));
            var buf: [384]u8 = undefined;
            var w = Io.Writer.fixed(&buf);
            try session.diagnostic.?.write(&w);
            try testing.expectEqualStrings(if (moved)
                "root.zig:4:31: error: expected type 'root.Row', found 'lib.Item'\nlib.zig:3:18: note: struct declared here\nroot.zig:3:13: note: struct declared here\nroot.zig:4:10: note: function return type declared here\n"
            else
                "root.zig:3:31: error: expected type 'root.Row', found 'lib.Item'\nlib.zig:1:18: note: struct declared here\nroot.zig:2:13: note: struct declared here\nroot.zig:3:10: note: function return type declared here\n", w.buffered());
        }
    }
    try helpers.checkFiles(&s, &good, "start", 42);
}

test "an imported factory method rebinds its caller-local record across successive edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const Item = struct {
    ;
    const tail =
        \\    };
        \\    var box: lib.Box(Item) = .{ .key = 0 };
        \\    return box.read(.{ .pad = 7, .n =
    ;
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\pub fn Box(comptime T: type) type {
        \\    return struct {
        \\        key: u8,
        \\        pub fn read(self: *@This(), item: T) u8 { return item.n + self.key; }
        \\    };
        \\}
    };
    // The third build reads the second build's proof after the first has been freed.
    inline for (.{ "41", "42", "43", "44" }, 41..) |n, expected| {
        const fields = if (expected == 44) "pad: u8, n: u8" else "n: u8, pad: u8";
        const root: Session.Source = .{ .path = "root.zig", .bytes = head ++ fields ++ tail ++ " " ++ n ++ " }); }" };
        try helpers.checkFiles(&s, &.{ root, lib }, "start", expected);
        try testing.expectEqual(@as(usize, if (expected == 42 or expected == 43) 1 else 0), s.committed.?.reused);
    }
}

test "builtin zig_version_string passes the pinned release as a byte slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkSource(&s,
        \\const builtin = @import("builtin");
        \\fn check(bytes: []const u8) u8 {
        \\    const expected = "0.17.1";
        \\    if (bytes.len != expected.len) return 0;
        \\    for (bytes, 0..) |byte, i| if (byte != expected[i]) return 1;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(builtin.zig_version_string); }
    , "start", 42);
}

test "builtin zig_version calls the imported record method at comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Version = @import("std").SemanticVersion;
        \\export fn answer() u8 {
        \\    const other: Version = .{ .major = 0, .minor = 18, .patch = 0, .pre = "dev" };
        \\    const earlier = comptime @import("builtin").zig_version.order(other) == .lt;
        \\    return if (earlier) 42 else 0;
        \\}
    };
    const library: Session.Source = .{ .path = "std:std.zig", .bytes =
        \\pub const SemanticVersion = @import("SemanticVersion.zig");
    };
    const version: Session.Source = .{ .path = "std:SemanticVersion.zig", .bytes =
        \\const Version = @This();
        \\major: usize, minor: usize, patch: usize, pre: ?[]const u8 = null, build: ?[]const u8 = null,
        \\pub const Order = enum { lt, eq, gt };
        \\pub fn order(lhs: Version, rhs: Version) Order {
        \\    if (lhs.major != 0 or lhs.minor != 17 or lhs.patch != 1) return .eq;
        \\    if (lhs.pre != null or lhs.build != null) return .gt;
        \\    if (rhs.pre == null or rhs.pre.?.len != 3 or rhs.pre.?[1] != 'e') return .eq;
        \\    if (lhs.minor < rhs.minor) return .lt;
        \\    return .gt;
        \\}
    };
    try helpers.checkFiles(&s, &.{ root, library, version }, "answer", 42);
    try helpers.checkFiles(&s, &.{ root, library, version }, "answer", 42);
    try testing.expectEqual(0, s.committed.?.files.parsed);
}

test "comptime calls pass the target OS by value across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const library: Session.Source = .{ .path = "std:std.zig", .bytes =
        \\pub const Target = @import("Target.zig");
        \\pub const process = struct { pub const Init = struct { pub const Minimal = struct {}; }; };
    };
    const target: Session.Source = .{ .path = "std:Target.zig", .bytes =
        \\pub const Os = struct { tag: Tag, pub const Tag = enum { windows, linux }; };
    };
    const body =
        \\const std = @import("std");
        \\const system = @import("builtin").target.os;
        \\export fn answer() u8 { return comptime check(system, 42); }
        \\fn check(os: std.Target.Os, n: u8) u8 {
        \\    return if (os.tag ==
    ;
    inline for (.{ ".linux", ".windows" }, .{ 42, 7 }) |tag, expected| {
        const root: Session.Source = .{ .path = "root.zig", .bytes = body ++ " " ++ tag ++ ") n else 7; }" };
        try helpers.checkFiles(&s, &.{ root, library, target }, "answer", expected);
    }
}

test "optional enum fallback resolves the requested ABI as Target.Abi" {
    var s = Session.init(gpa);
    defer s.deinit();
    s.abi = .musl;
    const body =
        \\const builtin = @import("builtin");
        \\fn pick(a: ?Abi) u8 {
        \\    const abi = a orelse builtin.abi;
        \\    return if (abi == .musl) 40 else 2;
        \\}
        \\export fn answer() u8 { return pick(null) + pick(.gnu); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const Abi = @import(\"std\").Target.Abi;\n" ++ body },
        .{ .path = "std:std.zig", .bytes = "pub const Target = @import(\"Target.zig\");" },
        .{ .path = "std:Target.zig", .bytes = "pub const Abi = enum { gnu, musl };" },
    };
    try helpers.checkFiles(&s, &files, "answer", 42);
    files[0].bytes = "const Abi = enum { gnu, musl };\n" ++ body;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "answer"));
}

test "optional enum fallback keeps the builtin architecture and OS nominal types across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const library: Session.Source = .{ .path = "std:std.zig", .bytes =
        \\pub const Target = @import("Target.zig");
    };
    const target: Session.Source = .{ .path = "std:Target.zig", .bytes =
        \\pub const Cpu = struct { pub const Arch = enum { aarch64, x86_64 }; };
        \\pub const Os = struct { pub const Tag = enum { macos, linux }; };
    };
    const body =
        \\const builtin = @import("builtin");
        \\fn choose(a: ?Arch) u8 {
        \\    const arch = a orelse builtin.cpu.arch;
        \\    return if (arch == .x86_64) 40 else 2;
        \\}
        \\fn os(a: ?Tag) u8 {
        \\    const tag = a orelse builtin.os.tag;
        \\    return if (tag == .linux) 4 else 1;
        \\}
        \\export fn answer() u8 { return choose(null) + choose(.aarch64) + os(null) + os(.macos); }
    ;
    const arch = "const Arch = @import(\"std\").Target.Cpu.Arch;\n";
    const tag = "const Tag = @import(\"std\").Target.Os.Tag;\n";
    const root: Session.Source = .{ .path = "root.zig", .bytes = arch ++ tag ++ body };
    const wrong: Session.Source = .{ .path = "root.zig", .bytes = "const Arch = enum { aarch64, x86_64 };\n" ++ tag ++ body };
    const wrong_os: Session.Source = .{ .path = "root.zig", .bytes = arch ++ "const Tag = enum { macos, linux };\n" ++ body };
    try helpers.checkFiles(&s, &.{ root, library, target }, "answer", 47);
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ wrong, library, target }, "answer"));
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ wrong_os, library, target }, "answer"));
    try helpers.checkFiles(&s, &.{ root, library, target }, "answer", 47);
}

test "comptime enum predicates and field queries follow the target alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const builtin = @import("builtin");
        \\const arch = builtin.cpu.arch;
        \\const tags = @import("tags.zig");
        \\const Tags = switch (arch) { .x86_64 => tags.Native, else => tags.Other };
        \\export fn answer() u8 {
        \\    if (comptime arch.isSPARC()) return 3;
        \\    if (@hasField(Tags, "second")) return 42;
        \\    if (comptime arch.isX86()) return 17;
        \\    return 5;
        \\}
    };
    const other = "pub const Other = enum(usize) { second };";
    const present = other ++ "pub const Native = enum(usize) { first, second };";
    const absent = other ++ "pub const Native = enum(usize) { first, third };";
    for ([_][:0]const u8{ present, absent, present }, [_]u8{ 42, 17, 42 }) |bytes, expected| {
        try helpers.checkFiles(&s, &.{ root, .{ .path = "tags.zig", .bytes = bytes } }, "answer", expected);
    }
}

test "integer casts to optional imported record pointers check alignment across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const lib: Session.Source = .{ .path = "def.zig", .bytes =
        \\pub const Entry = extern struct { code: u16, value: u32 };
    };
    const head = "const lib = @import(\"def.zig\");";
    const read = head ++
        \\fn read(addr: usize) u8 {
        \\    const entry: ?*lib.Entry = @ptrFromInt(addr);
        \\    const p = entry orelse return 7;
        \\    return @intCast(p.value - p.code);
        \\}
        \\export fn start() u8 {
        \\    const a = [_]u32{ 11, 46 };
    ;
    var root: Session.Source = .{ .path = "root.zig", .bytes = read ++ "return read(@intFromPtr(&a)) + read(0); }" };
    try helpers.checkFiles(&s, &.{ root, lib }, "start", 42);
    root.bytes = read ++ "return read(@intFromPtr(&a) + 2); }";
    try helpers.checkFiles(&s, &.{ root, lib }, "start", error.ReachedUnreachable);

    const find = head ++
        \\export fn start() u8 { return @intCast(find().?.value); }
        \\fn find() ?*lib.Entry {
        \\    var a = [_]u32{ 18, 53 };
    ;
    root.bytes = find ++
        \\    var result: ?*lib.Entry = null;
        \\    var addr: usize = 0;
        \\    var i: usize = 0;
        \\    while (i < 2) : (i += 1) {
        \\        result = @ptrFromInt(addr);
        \\        addr = @intFromPtr(&a);
        \\    }
        \\    return result;
        \\}
    ;
    gpa.free(try s.compileFiles(&.{ root, lib }, "start"));
}

test "optional many pointers retain imported record stride and identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\pub const Entry = extern struct { id: u32, code: u8 };
        \\pub const Other = extern struct { id: u32, code: u8 };
    };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Entry = lib.Entry;
        \\fn read(addr: usize) u8 {
        \\    var items: ?[*]lib.Entry = null;
        \\    items = @ptrFromInt(addr);
        \\    const ptr = items orelse return 7;
        \\    return ptr[0].code * 10 + ptr[1].code;
        \\}
        \\export fn start() u8 {
        \\    var a: [2]Entry = undefined;
        \\    a[0].code = 3;
        \\    a[1].code = 5;
        \\    return read(@intFromPtr(&a)) + read(0);
        \\}
    };
    try helpers.checkFiles(&s, &.{ root, lib }, "start", 42);
    const wrong: Session.Source = .{ .path = root.path, .bytes =
        \\const lib = @import("lib.zig");
        \\const Other = lib.Other;
        \\export fn start() u8 {
        \\    var a: [2]Other = undefined;
        \\    const items: ?[*]lib.Entry = &a;
        \\    return items.?[1].code;
        \\}
    };
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ wrong, lib }, "start"));
}

test "nested function calls distinguish owners and recheck visibility across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Group = @import("lib.zig").Group;
        \\export fn main() u8 { return Group.Task.create() * 10 + Group.Other.create(); }
    };
    const group = "pub const Group = struct { pub const Other = struct { pub fn create() u8 { return 2; } }; ";
    const task = "const Task = struct { ";
    const create = "fn create() u8 { return 4; } }; };";
    var lib: Session.Source = .{ .path = "lib.zig", .bytes = group ++ "pub " ++ task ++ "pub " ++ create };
    try helpers.checkFiles(&s, &.{ root, lib }, "main", 42);
    lib.bytes = group ++ task ++ "pub " ++ create;
    try testing.expectError(error.PrivateFunction, s.compileFiles(&.{ root, lib }, "main"));
    lib.bytes = group ++ "pub " ++ task ++ create;
    try testing.expectError(error.PrivateFunction, s.compileFiles(&.{ root, lib }, "main"));
    lib.bytes = group ++ "pub " ++ task ++ "pub fn create() u8 { return 7; } }; };";
    try helpers.checkFiles(&s, &.{ root, lib }, "main", 72);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "calls through a local alias of a nested imported namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn main() u8 {
        \\    const api = lib.api;
        \\    const alias = lib;
        \\    return api.add(alias.api.add(36));
        \\}
    };
    const lib: Session.Source = .{ .path = "lib.zig", .bytes = "pub const api = @import(\"api.zig\");" };
    const api: Session.Source = .{ .path = "api.zig", .bytes = "pub fn add(x: u8) u8 { return x + 3; }" };
    try helpers.checkFiles(&s, &.{ root, lib, api }, "main", 42);
}

test "local arrays follow imported record aliases across stride edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const os = @import("os.zig");
        \\const Entry = os.Entry;
        \\export fn main() u8 {
        \\    var a: [3]Entry = undefined;
        \\    a[2].events = 7;
        \\    return @intCast(@intFromPtr(&a[2]) - @intFromPtr(&a[0]) + a[2].events);
        \\}
    };
    const small: Session.Source = .{ .path = "os.zig", .bytes = "pub const Entry = extern struct { fd: i32, events: u16 };" };
    const large: Session.Source = .{ .path = "os.zig", .bytes = "pub const Entry = extern struct { fd: i64, events: u16 };" };
    try helpers.checkFiles(&s, &.{ root, small }, "main", 23);
    try helpers.checkFiles(&s, &.{ root, large }, "main", 39);
    try testing.expectEqual(0, s.committed.?.reused);
    try helpers.checkFiles(&s, &.{ root, large }, "main", 39);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "a comptime anytype argument retains a ZON tuple slice across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Data = struct { rows: []const struct { []const u8, u8 } };
        \\const data: Data = @import("data.zon");
        \\fn score(comptime rows: anytype) usize { return rows.len + rows[1][0].len; }
        \\export fn main() u8 { return @intCast(score(data.rows)); }
    };
    const data: Session.Source = .{ .path = "data.zon", .bytes =
        \\.{ .rows = .{ .{ "ab", 4 }, .{ "def", 8 } } }
    };
    const edit: Session.Source = .{ .path = "data.zon", .bytes =
        \\.{ .rows = .{ .{ "abc", 4 }, .{ "x", 8 }, .{ "", 0 } } }
    };
    try helpers.checkFiles(&s, &.{ root, data }, "main", 5);
    try helpers.checkFiles(&s, &.{ root, edit }, "main", 4);
}

test "ZON record slices relocate nested optional strings and string lists" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Data = struct { desc: ?[]const u8, prefixes: []const []const u8 };
        \\const Row = struct { name: []const u8, data: Data };
        \\const Table = struct { rows: []const Row };
        \\const table: Table = @import("data.zon");
        \\export fn start() usize {
        \\    const rows = table.rows;
        \\    if (rows[0].data.desc != null) return 0;
        \\    return rows[1].data.desc.?.len + rows[1].data.prefixes[1].len + rows[0].name.len;
        \\}
    };
    const data: Session.Source = .{ .path = "data.zon", .bytes =
        \\.{ .rows = .{
        \\    .{ .name = "aa", .data = .{ .desc = null, .prefixes = .{} } },
        \\    .{ .name = "b", .data = .{ .desc = "four", .prefixes = .{ "a", "xyz" } } },
        \\} }
    };
    try helpers.checkFiles(&s, &.{ root, data }, "start", 9);
}

test "ZON file constants rebind string slices and tagged tuple rows across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Options = struct {
        \\    rows: []const struct { []const u8, Value },
        \\    labels: []const []const u8,
        \\    const Value = union(enum) { skip, use: []const u8 };
        \\};
        \\const table: Options = @import("data.zon");
        \\export fn main() u8 {
        \\    var count: usize = table.labels[1].len;
        \\    for (table.rows) |row| {
        \\        count += row[0].len;
        \\        switch (row[1]) {
        \\            .skip => {},
        \\            .use => |text| count += text[1],
        \\        }
        \\    }
        \\    return @intCast(count);
        \\}
    };
    const data: Session.Source = .{ .path = "data.zon", .bytes =
        \\.{ .rows = .{ .{ "ab", .skip }, .{ "def", .{ .use = "x!" } } }, .labels = .{ "", "test" } }
    };
    const edit: Session.Source = .{ .path = "data.zon", .bytes =
        \\.{ .labels = .{ "abc", "xy" }, .rows = .{ .{ "a", .{ .use = "xA" } }, .{ "b", .skip } } }
    };
    try helpers.checkFiles(&s, &.{ root, data }, "main", 42);
    try helpers.checkFiles(&s, &.{ root, edit }, "main", 69);
    try helpers.checkFiles(&s, &.{ root, data }, "main", 42);
}

test "ZON tuple slice checks every row even when only its length is read" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Data = struct { rows: []const struct { u16, u8 } };
        \\const data: Data = @import("data.zon");
        \\export fn main() usize { return data.rows.len; }
    };
    const bad: Session.Source = .{ .path = "data.zon", .bytes = ".{ .rows = .{ .{ 512, 2 }, .{ 1, 256 } } }" };
    try testing.expectError(error.OutOfRange, s.compileFiles(&.{ root, bad }, "main"));
    const good: Session.Source = .{ .path = "data.zon", .bytes = ".{ .rows = .{ .{ 512, 2 }, .{ 1, 255 } } }" };
    try helpers.checkFiles(&s, &.{ root, good }, "main", 2);
}

test "ZON enum literals keep their names through generic calls and edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn equal(a: anytype, b: anytype) u8 { return compare(@TypeOf(a, b), a, b); }
        \\fn compare(comptime T: type, a: T, b: T) u8 { return @intFromBool(a == b); }
        \\export fn main() u8 { return equal(.foo, @as(@TypeOf(.foo), @import("tag.zon"))); }
    };
    const tag: Session.Source = .{ .path = "tag.zon", .bytes = ".foo" };
    try helpers.checkFiles(&s, &.{ root, tag }, "main", 1);
    try helpers.checkFiles(&s, &.{ root, .{ .path = "tag.zon", .bytes = ".bar" } }, "main", 0);
    try helpers.checkFiles(&s, &.{ root, tag }, "main", 1);
}

test "ZON comptime fields compare converted values against the current defaults" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn main() u8 {
        \\    const V = struct { comptime x: f32 = 1.5, comptime y: f32 = 2.0 };
        \\    const v: V = @import("v.zon");
        \\    return @intFromBool(v.x != v.y);
        \\}
    };
    try helpers.checkFiles(&s, &.{ root, .{ .path = "v.zon", .bytes = ".{ .x = 1.5, .y = 2 }" } }, "main", 1);
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ root, .{ .path = "v.zon", .bytes = ".{ .y = 3 }" } }, "main"));
    try helpers.checkFiles(&s, &.{ root, .{ .path = "v.zon", .bytes = ".{}" } }, "main", 1);
}

test "ZON floating fields and lanes round integers beyond the literal carrier" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn main() u8 {
        \\    const t: struct { f128, f32 } = @import("nums.zon");
        \\    const v: @Vector(2, f64) = @import("nums.zon");
        \\    if (t[0] != -0x1.0000000000000001p160 or t[1] != 0x1p65) return 1;
        \\    if (v[0] != -0x1p160 or v[1] != 0x1p65) return 2;
        \\    return 42;
        \\}
    };
    const nums: Session.Source = .{ .path = "nums.zon", .bytes = ".{ -0x1_00000000_00000001_00000000_00000000_00000001, 36893488147419103231 }" };
    try helpers.checkFiles(&s, &.{ root, nums }, "main", 42);

    // Unlike ZON, an implicit Zig conversion must be exact.
    const source = "export fn main() u8 { const t: struct { f64, f32 } = .{ 1, 36893488147419103231 }; return @intFromFloat(t[0]); }";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{.{ .path = "root.zig", .bytes = source }}, "main"));
    const span = s.diagnostic.?.span;
    try testing.expectEqualStrings("36893488147419103231", source[span.start..span.end]);
    try testing.expectEqualStrings("type 'f32' cannot represent integer value '36893488147419103231'", s.diagnostic.?.reason.lowering);
}

test "ZON boolean vectors preserve shape and lanes across generic calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn check(v: anytype) u8 {
        \\    return inner(@TypeOf(v), v);
        \\}
        \\fn inner(comptime T: type, v: T) u8 {
        \\    const info = @typeInfo(T).vector;
        \\    const a: [info.len]info.child = v;
        \\    if (info.child != bool) return 1;
        \\    if (a.len == 0) return 12;
        \\    if (!a[0] or a[1] or a[2]) return 2;
        \\    return 30;
        \\}
        \\export fn main() u8 {
        \\    const empty: @Vector(0, bool) = @import("empty.zon");
        \\    const mask: @Vector(3, bool) = @import("mask.zon");
        \\    return check(empty) + check(mask);
        \\}
    };
    const empty: Session.Source = .{ .path = "empty.zon", .bytes = ".{}" };
    const mask: Session.Source = .{ .path = "mask.zon", .bytes = ".{ true, false, false }" };
    try helpers.checkFiles(&s, &.{ root, empty, mask }, "main", 42);
}

test "ZON tuple fields retain both words and extended float precision" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn main() u8 {
        \\    const T = struct { u65, i66, f128, f128 };
        \\    const expected: T = .{ 36893488147419103231, -36893488147419103232, 36893488147419103231.0, -0.125 };
        \\    const actual: T = @import("nums.zon");
        \\    if (actual[0] != expected[0] or actual[1] != expected[1]) return 1;
        \\    if (actual[2] != expected[2] or actual[3] != expected[3]) return 2;
        \\    return 42;
        \\}
    };
    const nums: Session.Source = .{ .path = "nums.zon", .bytes = ".{ 0x1ffffffffffffffff, -0x20000000000000000, 0x1ffffffffffffffff, -0x1p-3 }" };
    try helpers.checkFiles(&s, &.{ root, nums }, "main", 42);
    try testing.expectError(error.OutOfRange, s.compileFiles(&.{ root, .{ .path = "nums.zon", .bytes = ".{ 0x20000000000000000, 0, 0, 0 }" } }, "main"));
}

test "ZON checks each optional chain before lowering a local tuple" {
    var s = Session.init(gpa);
    defer s.deinit();
    const input: Session.Source = .{ .path = "c.zon", .bytes = ".{ null, 0, 42 }" };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn main() u8 {
        \\    const V = struct { ?u8, ?u8, u8 };
        \\    const x: V = @import("c.zon");
        \\    if (x[0] != null) return 0;
        \\    return (x[1] orelse 99) + x[2];
        \\}
    };
    try helpers.checkFiles(&s, &.{ root, input }, "main", 42);
    const bad: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn main() u8 {
        \\    const V = struct { ?u8, ??u8, u8 };
        \\    const x: V = @import("c.zon");
        \\    _ = x;
        \\    return 0;
        \\}
    };
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ bad, input }, "main"));
    var text: Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    try s.diagnostic.?.write(&text.writer);
    try testing.expectEqualStrings("root.zig:3:26: error: type '??u8' is not available in ZON\n" ++
        "root.zig:3:26: note: ZON does not allow nested optionals\n", text.written());
}

test "ZON follows aliases through recursive records before checking the document shape" {
    var s = Session.init(gpa);
    defer s.deinit();
    const valid: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Maybe = ?u8;
        \\const Pair = struct { first: Maybe, second: Maybe };
        \\export fn main() u8 {
        \\    const x: Pair = @import("c.zon");
        \\    return x.first orelse x.second orelse 99;
        \\}
    };
    try helpers.checkFiles(&s, &.{ valid, .{ .path = "c.zon", .bytes = ".{ .first = null, .second = 42 }" } }, "main", 42);
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Maybe = ?u8;
        \\const Alias = Maybe;
        \\const Node = struct { next: ?*const Node, child: struct { ok: Maybe, bad: ?*const Alias } };
        \\export fn main() u8 {
        \\    const x: Node = @import("c.zon");
        \\    _ = x;
        \\    return 0;
        \\}
    };
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ root, .{ .path = "c.zon", .bytes = "-inf" } }, "main"));
    var text: Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    try s.diagnostic.?.write(&text.writer);
    try testing.expectEqualStrings("root.zig:5:29: error: type '?*const ?u8' is not available in ZON\n" ++
        "root.zig:5:29: note: ZON does not allow nested optionals\n", text.written());
}

test "ZON lane mismatch points to the failing child and import" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn main() u8 {
        \\    const f: @Vector(2, bool) = @import("v.zon");
        \\    _ = f;
        \\    return 0;
        \\}
    };
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ root, .{ .path = "v.zon", .bytes = ".{ true,\n   3 }" } }, "main"));
    var text: Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    try s.diagnostic.?.write(&text.writer);
    try testing.expectEqualStrings("v.zon:2:4: error: expected type 'bool'\nroot.zig:2:41: note: imported here\n", text.written());
}

test "ZON scalar range error names the literal and the failing import" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn main() u8 {
        \\    const x: i6 = @import("n.zon");
        \\    const y: i5 = @import("n.zon");
        \\    return @intFromBool(x == y);
        \\}
    };
    for ([_][:0]const u8{ "// value\n  -17", "// value\n  -17.0" }) |bytes| {
        try testing.expectError(error.OutOfRange, s.compileFiles(&.{ root, .{ .path = "n.zon", .bytes = bytes } }, "main"));
        var text: Io.Writer.Allocating = .init(gpa);
        defer text.deinit();
        try s.diagnostic.?.write(&text.writer);
        try testing.expectEqualStrings("n.zon:2:3: error: type 'i5' cannot represent integer value '-17'\nroot.zig:3:27: note: imported here\n", text.written());
    }
}

test "ZON inferred aggregates, zero lanes and immutable integer addresses survive edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn main() u8 {
        \\    const data = @import("data.zon");
        \\    const v: @Vector(0, f32) = @import("empty.zon");
        \\    const expected: @Vector(0, f32) = .{};
        \\    if (@TypeOf(v) != @TypeOf(expected) or @typeInfo(@TypeOf(v)).vector.child != f32) return 1;
        \\    if (data[0].flag or data[1][1] != 123) return 2;
        \\    if (@as(*const i16, @import("n.zon")).* != -1234) return 3;
        \\    return data[0].label[1];
        \\}
    };
    const empty: Session.Source = .{ .path = "empty.zon", .bytes = ".{}" };
    const n: Session.Source = .{ .path = "n.zon", .bytes = "-1234" };
    for ([_]u8{ 'o', 'a' }) |c| {
        var text = ".{ .{ .flag = false, .label = \"foo\" }, .{ null, 123, .bar, .{} } }".*;
        text[std.mem.find(u8, &text, "foo").? + 1] = c;
        try helpers.checkFiles(&s, &.{ root, empty, n, .{ .path = "data.zon", .bytes = &text } }, "main", c);
    }
}

test "ZON null has its own type distinct from an absent optional" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\    if (v != null) return 3;
        \\    const n: @TypeOf(v) = null;
        \\    if (n != null) return 2;
        \\    return @intFromBool(@TypeOf(v) == @TypeOf(null));
        \\}
        \\export fn main() u8 { return read(); }
    ;
    const optional = "fn read() u8 { const v: ?u32 = @import(\"data.zon\");\n" ++ body;
    const singleton = "fn read() u8 { const v: @TypeOf(null) = @import(\"data.zon\");\n" ++ body;
    const none: Session.Source = .{ .path = "data.zon", .bytes = "null" };
    const root: Session.Source = .{ .path = "root.zig", .bytes = singleton };
    const opt: Session.Source = .{ .path = "root.zig", .bytes = optional };
    try helpers.checkFiles(&s, &.{ opt, .{ .path = "data.zon", .bytes = "0" } }, "main", 3);
    try helpers.checkFiles(&s, &.{ opt, none }, "main", 0);
    try helpers.checkFiles(&s, &.{ opt, .{ .path = "data.zon", .bytes = " null" } }, "main", 0);
    try testing.expectEqual(2, s.committed.?.reused);
    try helpers.checkFiles(&s, &.{ root, none }, "main", 1);
    try testing.expectEqual(1, s.committed.?.reused);
    for ([_]struct { [:0]const u8, anyerror }{
        .{ "0", error.TypeMismatch },
        .{ "false", error.TypeMismatch },
        .{ "", error.Syntax },
        .{ "1 + 2", error.Lowering },
    }) |bad| {
        try testing.expectError(bad[1], s.compileFiles(&.{ root, .{ .path = "data.zon", .bytes = bad[0] } }, "main"));
        try testing.expect(s.state == .idle);
    }
    try helpers.checkFiles(&s, &.{ root, none }, "main", 1);
    try testing.expect(s.diagnostic == null);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "ZON local records take their declared type through @as" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn check(v: anytype) u8 {
        \\    if (v.@"0" != 1.5 or v.foo != 2 or v.z != 123.4) return 0;
        \\    return 42;
        \\}
        \\export fn main() u8 {
        \\    const Vec = struct { @"0": f32, foo: f32, z: f32 = 123.4 };
        \\    return check(@as(Vec, @import("data.zon")));
        \\}
    };
    try helpers.checkFiles(&s, &.{ root, .{ .path = "data.zon", .bytes = ".{ .@\"foo\" = 2, .@\"0\" = 1.5 }" } }, "main", 42);
}

test "ZON defaults and inline enum order replay independently of the input" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn read() u8 {
        \\    const b: T = @import("data.zon");
        \\    return b.n + @intFromEnum(b.x);
        \\}
        \\export fn main() u8 { return read(); }
    ;
    const first = "const T = struct { x: enum { x, y, z }, n: u8 = 40 };\n" ++ body;
    const second = "const T = struct { x: enum { x, y, z }, n: u8 = 17 };\n" ++ body;
    const third = "const T = struct { x: enum { z, y, x }, n: u8 = 17 };\n" ++ body;
    const data = ".{ .x = .z }";
    const override = ".{ .n = 8, .x = .y }";
    for ([_]struct { [:0]const u8, [:0]const u8, u8, usize }{
        .{ first, data, 42, 0 }, .{ first, data, 42, 2 },    .{ second, data, 19, 1 },
        .{ third, data, 17, 1 }, .{ third, override, 9, 1 }, .{ third, override, 9, 2 },
    }) |edit| {
        try helpers.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = edit[0] }, .{ .path = "data.zon", .bytes = edit[1] } }, "main", edit[2]);
        try testing.expectEqual(edit[3], s.committed.?.reused);
    }
    for ([_]struct { [:0]const u8, anyerror }{
        .{ ".{}", error.MissingMember },
        .{ ".{ .x = .z, .other = 4 }", error.MissingMember },
        .{ ".{ .x = .z, .@\"x\" = .y }", error.Lowering },
    }) |bad| try testing.expectError(bad[1], s.compileFiles(&.{ .{ .path = "root.zig", .bytes = third }, .{ .path = "data.zon", .bytes = bad[0] } }, "main"));
}

test "ZON tuples check explicit comptime fields and fill only fixed trailing slots" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn main() u8 {
        \\    const T = struct { u8, comptime []const u8 = "hi", comptime u8 = 7 };
        \\    const t: T = @import("data.zon");
        \\    return t[0] + t[1][1] + t[2];
        \\}
    };
    for ([_][:0]const u8{ ".{ 3 }", ".{ 3, \"hi\", 7 }" }) |data|
        try helpers.checkFiles(&s, &.{ root, .{ .path = "data.zon", .bytes = data } }, "main", 115);
    for ([_]struct { [:0]const u8, anyerror }{
        .{ ".{}", error.ArrayLengthMismatch },
        .{ ".{ 3, \"ha\" }", error.TypeMismatch },
        .{ ".{ 3, \"hi\", 8 }", error.TypeMismatch },
    }) |bad| try testing.expectError(bad[1], s.compileFiles(&.{ root, .{ .path = "data.zon", .bytes = bad[0] } }, "main"));
}

test "ZON records observe nested arrays, enum tags and omitted defaults across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Tag = enum { red, blue };
        \\const Row = struct { a: [2:73]u8, scale: f32 = 1.5 };
        \\const Config = struct { tag: Tag, row: Row };
        \\fn read() u8 {
        \\    const c: Config = @import("data.zon");
        \\    if (c.tag != .blue or c.row.scale != 1.5 or c.row.a[2] != 73) return 0;
        \\    return c.row.a[1];
        \\}
        \\export fn main() u8 { return read() + 1; }
    };
    const first = ".{ .row = .{ .a = .{ 9, 41.0 } }, .tag = .blue }";
    const second = ".{ .row = .{ .a = .{ 9, 17.0 } }, .tag = .blue }";
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ first, 42, 0 }, .{ first, 42, 2 }, .{ second, 18, 1 }, .{ second, 18, 2 },
    }) |edit| {
        try helpers.checkFiles(&s, &.{ root, .{ .path = "data.zon", .bytes = edit[0] } }, "main", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
    for ([_]struct { [:0]const u8, anyerror }{
        .{ ".{ .tag = .blue }", error.MissingMember },
        .{ ".{ .tag = .green }", error.MissingMember },
        .{ ".{ .row = .{ .a = .{ 7 } } }", error.ArrayLengthMismatch },
        .{ ".{ .row = .{ .a = .{ 256, 1 } } }", error.OutOfRange },
    }) |bad| try testing.expectError(bad[1], s.compileFiles(&.{ root, .{ .path = "data.zon", .bytes = bad[0] } }, "main"));
    try helpers.checkFiles(&s, &.{ root, .{ .path = "data.zon", .bytes = second } }, "main", 18);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "empty ZON vectors retain their pointer lane type through generic calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\inline fn length(a: anytype, b: anytype) u8 {
        \\    return count(@TypeOf(a, b), a, b);
        \\}
        \\inline fn count(comptime T: type, a: T, b: T) u8 {
        \\    _ = a;
        \\    _ = b;
        \\    return @typeInfo(T).vector.len;
        \\}
        \\export fn main() u8 {
        \\    const a: @Vector(0, *const u8) = @import("empty.zon");
        \\    const b: @Vector(0, *const u8) = .{};
        \\    const c: @Vector(0, ?*const u8) = @import("empty.zon");
        \\    const d: @Vector(0, ?*const u8) = .{};
        \\    return length(a, b) + length(c, d);
        \\}
    };
    try helpers.checkFiles(&s, &.{ root, .{ .path = "empty.zon", .bytes = ".{}" } }, "main", 0);
}

test "ZON pointer vectors preserve literal identity and nullable lanes across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn read() u8 {
        \\    const a: @Vector(3, *const u8) = @import("a.zon");
        \\    const b: @Vector(3, ?*const u8) = @import("b.zon");
        \\    const expected: @Vector(3, ?*const u8) = .{ &2, null, &6 };
        \\    if (b[0] != expected[0] or b[1] != null or b[2] != expected[2]) return 0;
        \\    return a[0].* + a[1].* + b[2].?.*;
        \\}
        \\export fn main() u8 { return read(); }
    };
    const b: Session.Source = .{ .path = "b.zon", .bytes = ".{ 2, null, 6 }" };
    const first = ".{ 3, 9, 2 }";
    const second = ".{ 3, 4, 2 }";
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ first, 18, 0 }, .{ first, 18, 2 }, .{ first, 18, 2 }, .{ second, 13, 1 },
    }) |edit| {
        try helpers.checkFiles(&s, &.{ root, b, .{ .path = "a.zon", .bytes = edit[0] } }, "main", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
    for ([_]struct { [:0]const u8, anyerror }{
        .{ ".{ 3, 4 }", error.ArrayLengthMismatch },
        .{ ".{ 3, null, 2 }", error.TypeMismatch },
        .{ ".{ 3, 256, 2 }", error.OutOfRange },
    }) |bad| try testing.expectError(bad[1], s.compileFiles(&.{ root, b, .{ .path = "a.zon", .bytes = bad[0] } }, "main"));
    try helpers.checkFiles(&s, &.{ root, b, .{ .path = "a.zon", .bytes = second } }, "main", 13);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "ZON optional pointers keep their type beside null through generic calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn read(comptime T: type, a: T, b: T) u8 {
        \\    if (a != null) return a.?.*;
        \\    if (b != null) return b.?.*;
        \\    return 7;
        \\}
        \\inline fn first(a: anytype, b: anytype) u8 {
        \\    return read(@TypeOf(a, b), a, b);
        \\}
        \\export fn main() u8 {
        \\    const ptr: ?*const u8 = @import("value.zon");
        \\    return first(null, ptr) + first(ptr, null) + first(ptr, ptr);
        \\}
    };
    var data: Session.Source = .{ .path = "value.zon", .bytes = "null" };
    try helpers.checkFiles(&s, &.{ root, data }, "main", 21);
    data.bytes = "256";
    try testing.expectError(error.OutOfRange, s.compileFiles(&.{ root, data }, "main"));
    data.bytes = "0";
    try helpers.checkFiles(&s, &.{ root, data }, "main", 0);
    data.bytes = "13";
    try helpers.checkFiles(&s, &.{ root, data }, "main", 39);
}

test "ZON const pointer chains preserve the optional layer across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn read() u8 {
        \\    const x = @as(*const *const *const u8, @import("a.zon")).*.*.*;
        \\    if (@as(*const ?*const u8, @import("a.zon")).*.?.* != x) return 1;
        \\    if (@as(?*const *const u8, @import("a.zon")).?.*.* != x) return 2;
        \\    if (@as(*const *const ?u8, @import("a.zon")).*.*.? != x) return 3;
        \\    return x;
        \\}
        \\export fn main() u8 {
        \\    if (@as(?*const *const u8, @import("none.zon")) != null) return 7;
        \\    if (@as(*const ?*const u8, @import("none.zon")).* != null) return 5;
        \\    if (@as(*const *const ?u8, @import("none.zon")).*.* != null) return 6;
        \\    const a = @as(*const [3]u8, @import("arr.zon")).*;
        \\    return read() + a[1];
        \\}
    };
    const none: Session.Source = .{ .path = "none.zon", .bytes = "null" };
    const arr: Session.Source = .{ .path = "arr.zon", .bytes = ".{ 2, 4, 6 }" };
    try helpers.checkFiles(&s, &.{ root, none, arr, .{ .path = "a.zon", .bytes = "'a'" } }, "main", 101);
    try helpers.checkFiles(&s, &.{ root, none, arr, .{ .path = "a.zon", .bytes = "0" } }, "main", 4);
    try testing.expectEqual(1, s.committed.?.reused);
    for ([_]struct { [:0]const u8, anyerror }{
        .{ "null", error.TypeMismatch },
        .{ "256", error.OutOfRange },
        .{ "1.5", error.TypeMismatch },
    }) |bad| try testing.expectError(bad[1], s.compileFiles(&.{ root, none, arr, .{ .path = "a.zon", .bytes = bad[0] } }, "main"));
}

test "ZON distinguishes an optional pointer to an empty record from a pointer to an optional record" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn main() u8 {
        \\    const R = struct {};
        \\    const p: ?*const R = @import("value.zon");
        \\    return @intFromBool(p != null);
        \\}
    };
    var data: Session.Source = .{ .path = "value.zon", .bytes = ".{}" };
    try helpers.checkFiles(&s, &.{ root, data }, "main", 1);
    data.bytes = "null";
    try helpers.checkFiles(&s, &.{ root, data }, "main", 0);
    const invalid: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn main() u8 {
        \\    const R = struct { a: u8 };
        \\    const p: *const ?R = @import("value.zon");
        \\    return p.a;
        \\}
    };
    data.bytes = ".{ .a = 8 }";
    try testing.expectError(error.UnsupportedSignature, s.compileFiles(&.{ invalid, data }, "main"));
}

test "ZON pointers to nullable records and byte slices keep distinct slots across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn read() u8 {
        \\    const Inner = struct { a: *const ?*const []const u8, b: *const ?*const []const u8 };
        \\    const Outer = struct { x: *const ?*const Inner, y: *const ?*const Inner };
        \\    const expected: Outer = .{ .x = &&.{ .a = &null, .b = &&"foo" }, .y = &null };
        \\    const found: ?*const Outer = @import("tree.zon");
        \\    if (found == null) return 9;
        \\    const outer = found.?.*;
        \\    if (outer.y.* != null or expected.y.* != null) return 1;
        \\    const inner = outer.x.*.?.*;
        \\    const other = expected.x.*.?.*;
        \\    if (inner.a.* != null or other.a.* != null) return 2;
        \\    const text = inner.b.*.?.*;
        \\    const reference = other.b.*.?.*;
        \\    if (reference[0] != 'f' or text.len != 3) return 3;
        \\    return text[1];
        \\}
        \\export fn main() u8 { return read(); }
    };
    const prefix = ".{ .x = .{ .b = ";
    const suffix = ", .a = null }, .y = null }";
    var data: Session.Source = .{ .path = "tree.zon", .bytes = prefix ++ "\"foo\"" ++ suffix };
    try helpers.checkFiles(&s, &.{ root, data }, "main", 'o');
    try helpers.checkFiles(&s, &.{ root, data }, "main", 'o');
    try testing.expectEqual(2, s.committed.?.reused);
    data.bytes = prefix ++ "true" ++ suffix;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ root, data }, "main"));
    data.bytes = "null";
    try helpers.checkFiles(&s, &.{ root, data }, "main", 9);
    data.bytes = prefix ++ "\"x\\x00z\"" ++ suffix;
    try helpers.checkFiles(&s, &.{ root, data }, "main", 0);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "ZON recursive records follow immutable links across edits and failed revisions" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn read() u8 {
        \\    const Node = struct { n: u8, next: ?*const @This() };
        \\    const expected: Node = .{ .n = 3, .next = &.{ .n = 5, .next = null } };
        \\    const r: Node = @import("tree.zon");
        \\    if (r.n != expected.n or r.next.?.n != expected.next.?.n) return 1;
        \\    if (r.next.?.next == null) return 2;
        \\    const last = r.next.?.next.?;
        \\    if (last.next != null) return 3;
        \\    return last.n;
        \\}
        \\export fn main() u8 { return read(); }
    };
    const prefix = ".{ .n = 3, .next = .{ .n = 5, .next = ";
    const suffix = " } }";
    const full: Session.Source = .{ .path = "tree.zon", .bytes = prefix ++ ".{ .next = null, .n = 9 }" ++ suffix };
    try helpers.checkFiles(&s, &.{ root, full }, "main", 9);
    try helpers.checkFiles(&s, &.{ root, .{ .path = "tree.zon", .bytes = prefix ++ "null" ++ suffix } }, "main", 2);
    try testing.expectEqual(1, s.committed.?.reused);
    for ([_]struct { [:0]const u8, anyerror }{
        .{ prefix ++ "true" ++ suffix, error.TypeMismatch },
        .{ prefix ++ ".{ .n = 9 }" ++ suffix, error.MissingMember },
        .{ prefix ++ ".{ .n = 256, .next = null }" ++ suffix, error.OutOfRange },
    }) |bad| try testing.expectError(bad[1], s.compileFiles(&.{ root, .{ .path = "tree.zon", .bytes = bad[0] } }, "main"));
    try helpers.checkFiles(&s, &.{ root, full }, "main", 9);
}

test "ZON unions distinguish void tags from payloads and recheck only the importer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn number() u8 {
        \\    const U = union(enum) { x: f32, y: bool, z: void };
        \\    const v: U = comptime @import("x.zon");
        \\    return @intFromFloat(v.x * 2);
        \\}
        \\fn flag() u8 {
        \\    const U = union { x: f32, y: bool, z: void };
        \\    const v: U = @import("y.zon");
        \\    const empty: U = @import("z.zon");
        \\    const z: void = empty.z;
        \\    _ = z;
        \\    return @intFromBool(v.y);
        \\}
        \\export fn main() u8 { return number() + flag(); }
    };
    const y: Session.Source = .{ .path = "y.zon", .bytes = ".{ .y = true }" };
    const z: Session.Source = .{ .path = "z.zon", .bytes = ".z" };
    const x: Session.Source = .{ .path = "x.zon", .bytes = ".{ .x = 1.5 }" };
    try helpers.checkFiles(&s, &.{ root, x, y, z }, "main", 4);
    try helpers.checkFiles(&s, &.{ root, .{ .path = "x.zon", .bytes = ".{ .x = 0x1.4p1 }" }, y, z }, "main", 6);
    try testing.expectEqual(2, s.committed.?.reused);
    for ([_]struct { [:0]const u8, anyerror }{
        .{ ".{}", error.TypeMismatch },
        .{ ".x", error.TypeMismatch },
        .{ ".{ .z = .{} }", error.TypeMismatch },
        .{ ".{ .x = true }", error.TypeMismatch },
        .{ ".{ .x = 1, .y = true }", error.TypeMismatch },
        .{ ".missing", error.MissingMember },
    }) |bad| try testing.expectError(bad[1], s.compileFiles(&.{ root, .{ .path = "x.zon", .bytes = bad[0] }, y, z }, "main"));
    try helpers.checkFiles(&s, &.{ root, x, y, z }, "main", 4);
}

test "ZON packed fields use declaration offsets, defaults and union overlays" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn read() u8 {
        \\    const U = packed union { x: f32, y: u32 };
        \\    const S = packed struct { x: u3 = 2, y: f32, z: i7 };
        \\    const u: U = @import("u.zon");
        \\    const v: S = @import("s.zon");
        \\    if (u.y != 0x3f000000 or v.y != u.x or v.z != -10) return 0;
        \\    return v.x;
        \\}
        \\export fn main() u8 { return read(); }
    };
    const u: Session.Source = .{ .path = "u.zon", .bytes = ".{ .x = 0.5 }" };
    const first: Session.Source = .{ .path = "s.zon", .bytes = ".{ .z = -10, .y = 0.5 }" };
    const second: Session.Source = .{ .path = "s.zon", .bytes = ".{ .z = -10, .x = 7, .y = 0.5 }" };
    try helpers.checkFiles(&s, &.{ root, u, first }, "main", 2);
    try helpers.checkFiles(&s, &.{ root, u, second }, "main", 7);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ root, second, .{ .path = "u.zon", .bytes = ".{ .x = 0.5, .y = 1 }" } }, "main"));
    for ([_]struct { [:0]const u8, anyerror }{
        .{ ".{ .y = 0.5 }", error.MissingMember },
        .{ ".{ .y = 0.5, .z = -65 }", error.OutOfRange },
        .{ ".{ .y = 0.5, .z = 1, .z = 2 }", error.Lowering },
    }) |bad| try testing.expectError(bad[1], s.compileFiles(&.{ root, u, .{ .path = "s.zon", .bytes = bad[0] } }, "main"));
    try helpers.checkFiles(&s, &.{ root, u, second }, "main", 7);
    // Packed layout and defaults are evaluated again. The caller can replay.
    try testing.expectEqual(1, s.committed.?.reused);
}

test "ZON lists take their destination type and decoded strings survive replay" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn main() u8 {
        \\    const a: [2:7]u8 = @import("a.zon");
        \\    const b: []const u8 = @import("a.zon");
        \\    const v: @Vector(2, u8) = @import("a.zon");
        \\    const mask: @Vector(2, bool) = @import("flags.zon");
        \\    if (mask[0] or !mask[1]) return 1;
        \\    const t: struct { f32, bool, []const u8 } = @import("t.zon");
        \\    if (!t[1] or t[0] != 2.0 or t[2][0] != 0) return 0;
        \\    return a[2] + b[0] + v[1] + t[2][1];
        \\}
    };
    const list: Session.Source = .{ .path = "a.zon", .bytes = ".{ 3, 5 }" };
    const flags: Session.Source = .{ .path = "flags.zon", .bytes = ".{ false, true }" };
    for ([_]u8{ 'a', 'a', 'a', 'b' }) |c| {
        var text = ".{ 2, true, \"\\x00a\" }".*;
        text[text.len - 4] = c;
        try helpers.checkFiles(&s, &.{ root, list, flags, .{ .path = "t.zon", .bytes = &text } }, "main", c + 15);
        @memset(&text, 0);
    }
}

test "ZON scalars replay only the functions that observed the same value" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn read() u8 { return @import("data.zon"); }
        \\export fn main() u8 { return read() + 1; }
    };
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ "41", 42, 0 },
        .{ "41", 42, 2 },
        .{ "17", 18, 1 },
        .{ "0x11", 18, 2 },
        .{ "22.0", 23, 1 },
    }) |edit| {
        try helpers.checkFiles(&s, &.{ root, .{ .path = "data.zon", .bytes = edit[0] } }, "main", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
    try testing.expectError(error.MissingFile, s.compileFiles(&.{root}, "main"));
    for ([_]struct { [:0]const u8, anyerror }{
        .{ "", error.Syntax },
        .{ "1 + 2", error.Lowering },
        .{ "true", error.TypeMismatch },
        .{ "1.5", error.TypeMismatch },
        .{ "256", error.OutOfRange },
        .{ ".{ 1, 2 }", error.UnsupportedZonValue },
    }) |bad| {
        try testing.expectError(bad[1], s.compileFiles(&.{ root, .{ .path = "data.zon", .bytes = bad[0] } }, "main"));
    }
    try helpers.checkFiles(&s, &.{ root, .{ .path = "data.zon", .bytes = "29" } }, "main", 30);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "ZON float replay compares bits and converts integers in the result type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const f: f32 = @import("value.zon");
        \\export fn main() u32 { return @bitCast(f); }
    };
    for ([_]struct { [:0]const u8, u32, usize }{
        .{ "0.0", 0, 0 },
        .{ "-0.0", 0x80000000, 0 },
        .{ "-inf", 0xff800000, 0 },
        .{ "16777217", 0x4b800000, 0 },
        .{ "16777216", 0x4b800000, 1 },
    }) |edit| {
        try helpers.checkFiles(&s, &.{ root, .{ .path = "value.zon", .bytes = edit[0] } }, "main", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
}

test "ZON scalar floats replay integers wider than the integer literal carrier" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const f: f64 = @import("value.zon");
        \\export fn main() u64 {
        \\    const x: f64 = @import("value.zon");
        \\    if (f != x) return 1;
        \\    return @bitCast(x);
        \\}
    };
    // 2^160 and 2^160 + 1 round to the same value even at f128 precision.
    const prefix = "0x1_00000000_00000000_00000000_00000000_0000000";
    var data: Session.Source = .{ .path = "value.zon", .bytes = prefix ++ "0" };
    try helpers.checkFiles(&s, &.{ root, data }, "main", 0x49f0000000000000);
    data.bytes = prefix ++ "1";
    try helpers.checkFiles(&s, &.{ root, data }, "main", 0x49f0000000000000);
    try testing.expectEqual(1, s.committed.?.reused);
    data.bytes = prefix ++ "0 + 1";
    try testing.expectError(error.Lowering, s.compileFiles(&.{ root, data }, "main"));
    try testing.expectEqualStrings(data.path, s.diagnostic.?.file);
    data.bytes = "-" ++ prefix ++ "0";
    try helpers.checkFiles(&s, &.{ root, data }, "main", 0xc9f0000000000000);
    try testing.expectEqual(0, s.committed.?.reused);
}

test "ZON notes survive rollback in frontend order" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", "main");
    _ = try s.supply("const unused = @import(\"n.zon\");");
    try testing.expectError(error.Lowering, s.supply("\n-0"));
    var buf: [256]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    try s.diagnostic.?.write(&w);
    try testing.expectEqualStrings("n.zon:2:2: error: integer literal '-0' is ambiguous\n" ++
        "n.zon:2:2: note: use '0' for an integer zero\n" ++
        "n.zon:2:2: note: use '-0.0' for a floating-point signed zero\n", w.buffered());
}

test "ZON is checked even when unused, and shares bytes across spellings and embedFile" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", "main");
    try testing.expectEqualStrings("n.zon", (try s.supply(
        \\const unused = @import("./n.zon");
        \\export fn main() u8 { return 1; }
    )).?);
    try testing.expect(s.wantsBytes());
    try testing.expectError(error.Lowering, s.supply("\n1 + 2"));
    try testing.expectEqualStrings("n.zon", s.diagnostic.?.file);
    try testing.expectEqual(2, s.diagnostic.?.location.line);
    try testing.expectEqual(3, s.diagnostic.?.location.column);

    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const cfg = @import("sub/cfg.zig");
        \\export fn main() u8 { return cfg.n + @as(u8, @import("./n.zon")) + @embedFile("n.zon")[0]; }
    };
    const cfg: Session.Source = .{ .path = "sub/cfg.zig", .bytes = "pub const n: u8 = @import(\"../n.zon\");" };
    for ([_][:0]const u8{ "3", "8" }) |text| {
        _ = try s.request(root.path, "main");
        try testing.expectEqualStrings(cfg.path, (try s.supply(root.bytes)).?);
        try testing.expectEqualStrings("n.zon", (try s.supply(cfg.bytes)).?);
        try testing.expect(s.wantsBytes());
        try testing.expectEqual(null, try s.supply(text));
        try s.generate();
        const image = try s.finish();
        defer gpa.free(image);
        try helpers.checkImage(&.{ root, cfg, .{ .path = "n.zon", .bytes = text } }, "main", 2 * (text[0] - '0') + text[0], image);
    }
}

test "ZON literals use ordinary scalar and optional coercions" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const n: i64 = @import("negative.zon");
        \\export fn main() u8 {
        \\    const c = @import("c.zon");
        \\    const x: ?u8 = @import("some.zon");
        \\    const y: ?u8 = @import("none.zon");
        \\    const f: f32 = @import("f.zon");
        \\    if (!@as(bool, @import("flag.zon"))) return 1;
        \\    if (n != -4294967297 or f != 1.25 or y != null) return 2;
        \\    return c + (x orelse 0);
        \\}
    };
    try helpers.checkFiles(&s, &.{
        root,
        .{ .path = "negative.zon", .bytes = "-4_294_967_297" },
        .{ .path = "c.zon", .bytes = "'\\u{61}'" },
        .{ .path = "some.zon", .bytes = "0x0a" },
        .{ .path = "none.zon", .bytes = "null" },
        .{ .path = "f.zon", .bytes = "1.25" },
        .{ .path = "flag.zon", .bytes = "true" },
    }, "main", 107);
}

test "a projected constant preserves nested array rows across constructor evaluation" {
    var s = Session.init(gpa);
    defer s.deinit();
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\const Item = struct {
        \\    table: [4][256]u32, pad: ?u8,
        \\    fn init(column: u8) Item {
        \\        var item = Item{ .table = @splat(@splat(5)), .pad = 7 };
        \\        item.table[3][column] = 30;
        \\        return item;
        \\    }
        \\};
        \\const Bundle = struct { item: Item };
        \\pub const bundle = Bundle{ .item = Item.init(255) };
    };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn main() u8 {
        \\    const item = @import("lib.zig").bundle.item;
        \\    if (item.table.len != 4 or item.table[0].len != 256) return 0;
        \\    return @intCast(item.table[3][255] + item.table[0][255] + item.pad.?);
        \\}
    };
    const image = try s.compileFiles(&.{ root, lib }, "main");
    defer gpa.free(image);
    if (helpers.native) try helpers.execute(image, .{ .exited = 42 });
}

test "equal storage does not make nested array fields interchangeable" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "[2][3]u16", "[3][2]u16", "[2][3]i16" }, 0..) |ty, i| {
        const source = "const R = struct { a: [2][3]u16, b: " ++ ty ++ " };\n" ++
            \\export fn main() u16 {
            \\    var r = R{ .a = @splat(@splat(7)), .b = @splat(@splat(1)) };
            \\    const before = r.a[0];
            \\    r.a = r.b;
            \\    return before[0] + r.a[0][0];
            \\}
        ;
        if (i == 0) try helpers.checkSource(&s, source, "main", 8) else try testing.expectError(error.TypeMismatch, s.compile(source, "main"));
    }
}

test "a nested constant receiver writes through a borrowed slice across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn main() u8 {
        \\    var buf = [_]u8{ 3, 7, 1 };
        \\    const out = lib.bundle.item.write(&buf);
        \\    buf[1] += 3;
        \\    return out[0];
        \\}
    };
    const prefix =
        \\const Item = struct {
        \\    n: u8,
        \\    pub fn write(self: *const Item, dst: []u8) []const u8 {
        \\        dst[1] = self.n;
        \\        return dst[1..2];
        \\    }
        \\};
        \\const Bundle = struct { other: u8, item: Item };
        \\pub const bundle = Bundle{ .item =
    ;
    inline for (.{ ".{ .n = 39 }", "Item{ .n = 14 }", "Item{ .n = 14 }" }, .{ 42, 17, 17 }) |item, expected| {
        const lib: Session.Source = .{ .path = "lib.zig", .bytes = prefix ++ item ++ ", .other = 21 };" };
        try helpers.checkFiles(&s, &.{ root, lib }, "main", expected);
    }
}

test "a constant receiver executes its constructor in the declaring file on every edit" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn main() u8 {
        \\    const item = lib.bundle.item;
        \\    const first = item.read();
        \\    if (first != lib.bundle.item.read()) return 0;
        \\    return first;
        \\}
    };
    const prefix =
        \\const Item = struct {
        \\    a: [4]u8, b: ?u8,
        \\    fn init(a: [4]u8, b: ?u8) Item {
        \\        if (!@inComptime()) unreachable;
        \\        // The initializer fits the branch quota once, not twice.
        \\        var n: usize = 0;
        \\        while (n < 550) : (n += 1) {}
        \\        return Item{ .a = a, .b = b };
        \\    }
        \\    pub fn read(self: *const Item) u8 { return self.a[2] + self.b.?; }
        \\};
        \\const Bundle = struct { item: Item };
        \\const table = @import("table.zig");
        \\pub const bundle = Bundle{ .item =
    ;
    // Only read survives the edit. An identical revision reuses main too.
    const call = "Item.init(table.digits, '=')";
    inline for (.{
        .{ call, "8341", 113, 0 },
        .{ call, "8391", 118, 1 },
        .{ call, "8391", 118, 2 },
        .{ ".{ .a = table.digits, .b = '!' }", "8391", 90, 1 },
    }) |edit| {
        const item, const digits, const expected, const reused = edit;
        const lib: Session.Source = .{ .path = "lib.zig", .bytes = prefix ++ item ++ " };" };
        const table: Session.Source = .{ .path = "table.zig", .bytes = "pub const digits = \"" ++ digits ++ "\".*;" };
        try helpers.checkFiles(&s, &.{ root, lib, table }, "main", expected);
        try testing.expectEqual(reused, s.committed.?.reused);
    }
}

test "an inferred constant receiver keeps its imported enum layout after evaluation" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Item = @import("lib.zig").Item;
        \\const item = Item.init(.second, false, .first);
        \\export fn main() u8 { return item.read(); }
    };
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\pub const Item = struct {
        \\    kind: Kind, flag: bool, group: Group,
        \\    pub const Kind = enum(u16) { first = 2, second = 37, _ };
        \\    pub const Group = enum(u2) { second, first };
        \\    pub fn init(kind: Kind, flag: bool, group: Group) Item {
        \\        return .{ .kind = kind, .flag = flag, .group = group };
        \\    }
        \\    pub fn read(self: Item) u8 {
        \\        if (self.flag or self.group != .first) return 0;
        \\        return @intCast(@intFromEnum(self.kind));
        \\    }
        \\};
    };
    try helpers.checkFiles(&s, &.{ root, lib }, "main", 37);
}

test "unsupported types follow the imported signature and body across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const call = "export fn main() u8 { return lib.run(1, 2); }";
    for ([_]struct { path: []const u8, source: [:0]const u8, line: u32, column: u32, ty: []const u8 }{
        .{ .path = "a.zig", .source = "pub fn run(_: u8, _: [2]u128) u8 { return 0; }", .line = 1, .column = 22, .ty = "[2]u128" },
        .{ .path = "b.zig", .source = "\npub fn run(_: u8, _: u8) ?u256 { return 0; }", .line = 2, .column = 26, .ty = "?u256" },
        .{ .path = "b.zig", .source = "\n\npub fn run(_: anytype, _: [2]u128) u8 { return 0; }", .line = 3, .column = 27, .ty = "[2]u128" },
        .{ .path = "b.zig", .source = "pub fn run(_: u8, _: u8) u8 {\n    var x: [2]?u256 = undefined;\n    _ = &x; return 0; }", .line = 2, .column = 12, .ty = "[2]?u256" },
    }) |edit| {
        var buf: [128]u8 = undefined;
        const root = try std.mem.printSentinel(&buf, "const lib = @import(\"{s}\");\n{s}", .{ edit.path, call }, 0);
        const good = try s.compileFiles(&.{ .{ .path = "root.zig", .bytes = root }, .{ .path = edit.path, .bytes = "pub fn run(_: u8, _: u8) u8 { return 0; }" } }, "main");
        defer gpa.free(good);
        try testing.expect(s.diagnostic == null);
        try testing.expectError(error.UnsupportedSignature, s.compileFiles(&.{ .{ .path = "root.zig", .bytes = root }, .{ .path = edit.path, .bytes = edit.source } }, "main"));
        const d = s.diagnostic orelse return error.ExpectedDiagnostic;
        try testing.expectEqualStrings(edit.path, d.file);
        try testing.expectEqual(edit.line, d.location.line);
        try testing.expectEqual(edit.column, d.location.column);
        try testing.expectEqualStrings(edit.ty, edit.source[d.span.start..d.span.end]);
    }
    inline for (.{ "u128", "u256" }, .{ 100, 200 }) |ty, shift| {
        const fixed: Session.Source = .{ .path = "b.zig", .bytes = std.fmt.comptimePrint(
            \\pub fn run(a: u8, b: u8) u8 {{
            \\    var x: [2]{0s} = undefined;
            \\    x[0] = @as({0s}, a) << {1d};
            \\    x[1] = b;
            \\    return @truncate((x[0] >> {1d}) + x[1]);
            \\}}
        , .{ ty, shift }) };
        try helpers.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = "const lib = @import(\"b.zig\");\n" ++ call }, fixed }, "main", 3);
        try testing.expect(s.diagnostic == null);
    }
}

test "unsupported generic types distinguish a caller argument from a returned type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\pub fn make(comptime T: type) type {
        \\    return [2]T;
        \\}
    };
    inline for (.{ "anyopaque", "comptime_int" }, .{ "root.zig", "lib.zig" }, .{ "anyopaque", "[2]T" }) |arg, path, ty| {
        const root: Session.Source = .{ .path = "root.zig", .bytes = "const lib = @import(\"lib.zig\");\nexport fn main() u8 { const R = lib.make(" ++ arg ++ "); _ = R; return 0; }" };
        try testing.expectError(error.UnsupportedSignature, s.compileFiles(&.{ root, lib }, "main"));
        const d = s.diagnostic orelse return error.ExpectedDiagnostic;
        try testing.expectEqualStrings(path, d.file);
        const source = if (std.mem.eql(u8, path, root.path)) root.bytes else lib.bytes;
        try testing.expectEqualStrings(ty, source[d.span.start..d.span.end]);
    }
    inline for (.{ "u128", "u256" }, .{ 100, 200 }) |ty, shift| {
        const wide: Session.Source = .{ .path = "root.zig", .bytes = std.fmt.comptimePrint(
            \\const lib = @import("lib.zig");
            \\export fn main() u8 {{
            \\    const R = lib.make({0s});
            \\    const a = R{{ 17, 25 << {1d} }};
            \\    return @truncate(a[0] + (a[1] >> {1d}));
            \\}}
        , .{ ty, shift }) };
        try helpers.checkFiles(&s, &.{ wide, lib }, "main", 42);
    }
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn main() u8 {
        \\    const R = lib.make(u8);
        \\    const a = R{ 17, 25 };
        \\    return a[0] + a[1];
        \\}
    };
    try helpers.checkFiles(&s, &.{ root, lib }, "main", 42);
}

test "unsupported nested expression follows the imported function across revisions" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn main() u8 { return @intFromFloat(lib.run(4)); }
    };
    const good = "pub fn run(x: f32) f32 { return x; }";
    const bad =
        \\pub fn run(x: f80) f80 {
        \\    return 1.0 +
        \\        @divExact(x, 2);
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    var path: [64]u8 = undefined;
    s.failure_path = &path;
    inline for (.{ "", "const pad = 1;\n\n" }, .{ 3, 5 }) |prefix, line| {
        const image = try s.compileFiles(&.{ root, .{ .path = "lib.zig", .bytes = prefix ++ good } }, "main");
        defer gpa.free(image);
        try testing.expect(s.diagnostic == null);
        const source = prefix ++ bad;
        try testing.expectError(error.UnsupportedExpression, s.compileFiles(&.{ root, .{ .path = "lib.zig", .bytes = source } }, "main"));
        const d = s.diagnostic orelse return error.ExpectedDiagnostic;
        try testing.expect(s.failed_decl == null);
        try testing.expectEqualStrings("@divExact(x, 2)", source[d.span.start..d.span.end]);
        try testing.expectEqual(d.span.start, d.span.main);
        var buf: [128]u8 = undefined;
        var w = Io.Writer.fixed(&buf);
        try d.write(&w);
        try testing.expectFmt(w.buffered(), "lib.zig:{d}:9: error: UnsupportedExpression while analyzing expression\n", .{line});
    }
}

test "an unsupported nested statement follows its imported body across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes = "const lib = @import(\"lib.zig\"); export fn main() u8 { return lib.run(); }" };
    const body = "pub fn run() u8 {\n    {\n        defer unreachable;\n    }\n    return 1;\n}";
    inline for (.{ "", "const pad = 1;\n\n" }, .{ 3, 5 }) |prefix, line| {
        const source = prefix ++ body;
        try testing.expectError(error.UnsupportedBody, s.compileFiles(&.{ root, .{ .path = "lib.zig", .bytes = source } }, "main"));
        const d = s.diagnostic orelse return error.ExpectedDiagnostic;
        try testing.expectEqualStrings("defer unreachable", source[d.span.start..d.span.end]);
        try testing.expectEqual(d.span.start, d.span.main);
        var buf: [128]u8 = undefined;
        var w = Io.Writer.fixed(&buf);
        try d.write(&w);
        try testing.expectFmt(w.buffered(), "lib.zig:{d}:9: error: UnsupportedBody while analyzing statement\n", .{line});
    }
}

test "a redirected type query demands its body without taking the runtime call slot" {
    const body = "export fn main() usize { return @sizeOf(@TypeOf(lib.probe())) + lib.run(); }";
    const left = "const lib = @import(\"a.zig\");\n";
    const right = "const lib = @import(\"b.zig\");\n";
    const narrow = "pub fn probe() u8 { unreachable; }";
    const wide = "pub fn probe() u16 { unreachable; }";
    const broken = "pub fn probe() u16 { return 65536; }";
    const run = "\npub fn run() usize { return 40; }";
    var s = Session.init(gpa);
    defer s.deinit();
    // Redirect both bindings, reject replay after the runtime binding matched,
    // then move the caller and finally change the queried width successfully.
    for ([_]struct { root: [:0]const u8, path: []const u8, lib: [:0]const u8, line: u32, hits: usize, result: ?u64 }{
        .{ .root = left ++ body, .path = "a.zig", .lib = narrow ++ run, .line = 2, .hits = 0, .result = 41 },
        .{ .root = right ++ body, .path = "b.zig", .lib = narrow ++ run, .line = 2, .hits = 1, .result = 41 },
        .{ .root = right ++ body, .path = "b.zig", .lib = broken ++ run, .line = 2, .hits = 0, .result = null },
        .{ .root = right ++ "\n" ++ body, .path = "b.zig", .lib = narrow ++ run, .line = 3, .hits = 3, .result = 41 },
        .{ .root = right ++ "\n" ++ body, .path = "b.zig", .lib = wide ++ run, .line = 3, .hits = 1, .result = 42 },
    }) |edit| {
        const files = [_]Session.Source{ .{ .path = "root.zig", .bytes = edit.root }, .{ .path = edit.path, .bytes = edit.lib } };
        const expected = edit.result orelse {
            try testing.expectError(error.OutOfRange, s.compileFiles(&files, "main"));
            try testing.expectEqualStrings(edit.path, s.diagnostic.?.file);
            continue;
        };
        try helpers.checkFiles(&s, &files, "main", expected);
        const snapshot = &s.committed.?;
        try testing.expectEqual(edit.hits, snapshot.reused);
        try testing.expectEqual(3, snapshot.units.count());
        var buf: [32]u8 = undefined;
        try testing.expect(snapshot.units.contains(try std.mem.print(&buf, "{s}:probe", .{edit.path})));
        const main = snapshot.units.get("main").?;
        try testing.expectEqual(edit.line, main.line);
        try testing.expectEqual(1, main.bindings().len);
        try testing.expectEqual(1, main.queries().len);
        try testing.expectEqualStrings("run", main.bindings()[0].target.?.fields[0]);
        try testing.expectEqualStrings("probe", main.queries()[0].target.?.fields[0]);
        try testing.expectEqual(1, main.relocations.len);
        try testing.expectEqualStrings(try std.mem.print(&buf, "{s}:run", .{edit.path}), main.relocations[0].target);
    }
}

test "failed conversions belong to the innermost operand in the current imported source" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn answer() u8 { return lib.run(); }
    };
    const prefix =
        \\fn take(a: bool, b: u8) u8 { return if (a) b else 0; }
        \\pub fn run() u8 {
        \\    const S = struct { fn inner(x: u16) u8 {
        \\        return
    ++ " ";
    const suffix = "; } }; return S.inner(1); }\nconst flag = true;";
    const good: Session.Source = .{ .path = "lib.zig", .bytes = prefix ++ "@intCast(x)" ++ suffix };
    var s = Session.init(gpa);
    defer s.deinit();
    const initial = try s.compileFiles(&.{ root, good }, "answer");
    defer gpa.free(initial);
    for ([_]struct { [:0]const u8, anyerror, []const u8, u32, []const u8 }{
        .{ "x", error.NarrowingReturn, "x", 16, "expected type 'u8', found 'u16'\nlib.zig:4:16: note: unsigned 8-bit int cannot represent all possible unsigned 16-bit values\nlib.zig:3:41: note: function return type declared here" },
        .{ "@as(u8, x)", error.NarrowingReturn, "x", 24, "expected type 'u8', found 'u16'\nlib.zig:4:24: note: unsigned 8-bit int cannot represent all possible unsigned 16-bit values" },
        .{ "if (x == 0) 1 else 256", error.OutOfRange, "256", 35, "type 'u8' cannot represent integer value '256'" },
        .{ "take(true, take(x == 0, -1))", error.ArgumentOutOfRange, "-1", 40, "type 'u8' cannot represent integer value '-1'" },
        .{ "take(true, x)", error.NarrowingReturn, "x", 27, "expected type 'u8', found 'u16'\nlib.zig:4:27: note: unsigned 8-bit int cannot represent all possible unsigned 16-bit values\nlib.zig:1:21: note: parameter type declared here" },
        .{ "take(x, 0)", error.UnsupportedCondition, "x", 21, "expected type 'bool', found 'u16'\nlib.zig:1:12: note: parameter type declared here" },
        .{ "take(42, @intCast(x))", error.UnsupportedCondition, "42", 21, "expected type 'bool', found 'comptime_int'\nlib.zig:1:12: note: parameter type declared here" },
        .{ "take(x == 0, true)", error.UnsupportedExpression, "true", 29, "expected type 'u8', found 'bool'\nlib.zig:1:21: note: parameter type declared here" },
        .{ "take(x == 0, flag)", error.TypeMismatch, "flag", 29, "expected type 'u8', found 'bool'\nlib.zig:1:21: note: parameter type declared here" },
    }) |case| {
        const source = try gpa.printSentinel("{s}{s}{s}", .{ prefix, case[0], suffix }, 0);
        {
            defer gpa.free(source);
            try testing.expectError(case[1], s.beginFiles(&.{ root, .{ .path = "lib.zig", .bytes = source } }, "answer"));
        }
        const d = s.diagnostic orelse return error.ExpectedDiagnostic;
        var buf: [256]u8 = undefined;
        var w = Io.Writer.fixed(&buf);
        try d.write(&w);
        try testing.expectFmt(w.buffered(), "lib.zig:4:{d}: error: {s}\n", .{ case[3], case[4] });
        w = Io.Writer.fixed(&buf);
        try d.writeMessage(&w);
        try testing.expectFmt(w.buffered(), "{s}\n", .{std.mem.sliceTo(case[4], '\n')});
        const start = prefix.len + case[3] - 16;
        try testing.expectEqual(start, d.span.start);
        try testing.expectEqual(start, d.span.main);
        try testing.expectEqual(start + case[2].len, d.span.end);
    }
    const restored = try s.compileFiles(&.{ root, good }, "answer");
    defer gpa.free(restored);
    try testing.expectEqual(null, s.diagnostic);
    try testing.expectEqualSlices(u8, initial, restored);
}

test "failed imported scalar edits use the current initializer, store or return span" {
    const root: Session.Source = .{ .path = "root.zig", .bytes = "export fn main() u8 { return if (@import(\"lib.zig\").flag()) 1 else 0; }" };
    const prefix = "pub fn flag() bool { return run(3) == 7; }\nfn run(v: i8) u8 {\n    var x: u3 = @intCast(v);\n";
    const suffix = "; return x; }";
    const good: Session.Source = .{ .path = "lib.zig", .bytes = prefix ++ "    x = 7" ++ suffix };
    var heap = helpers.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const initial = try s.compileFiles(&.{ root, good }, "main");
    defer s.gpa.free(initial);
    for ([_]struct { [:0]const u8, anyerror, []const u8, []const u8 }{
        .{ "pub fn flag() bool { return @addWithOverflow(@as(u3, 7), 8)[1] == 0; }", error.OutOfRange, "8", "lib.zig:1:58: error: type 'u3' cannot represent integer value '8'\n" },
        .{ "pub fn flag() bool { const bit = @subWithOverflow(@as(u3, 0), 1)[1]; return bit; }", error.UnsupportedCondition, "bit", "lib.zig:1:77: error: expected type 'bool', found 'u1'\nlib.zig:1:15: note: function return type declared here\n" },
        .{ prefix ++ "    x = 8" ++ suffix, error.OutOfRange, "8", "lib.zig:4:9: error: type 'u3' cannot represent integer value '8'\n" },
        .{ prefix ++ "\n    x = v" ++ suffix, error.NarrowingReturn, "v", "lib.zig:5:9: error: expected type 'u3', found 'i8'\nlib.zig:5:9: note: unsigned 3-bit int cannot represent all possible signed 8-bit values\n" },
        .{ "pub fn flag() bool { return run(3) == 7; }\nfn run(v: i8) u16 {\n    var x: u16 = 7;\n    x = v" ++ suffix, error.NarrowingReturn, "v", "lib.zig:4:9: error: expected type 'u16', found 'i8'\nlib.zig:4:9: note: unsigned 16-bit int cannot represent all possible signed 8-bit values\n" },
        .{ prefix ++ " x = true" ++ suffix, error.UnsupportedExpression, "true", "lib.zig:4:6: error: expected type 'u3', found 'bool'\n" },
        .{ "pub fn flag() bool {\n    const n: i8 = -129; return n == 0; }", error.OutOfRange, "-129", "lib.zig:2:19: error: type 'i8' cannot represent integer value '-129'\n" },
        .{ "fn bad() u8 { return true; }\npub fn flag() bool { return bad() == 0; }", error.UnsupportedExpression, "true", "lib.zig:1:22: error: expected type 'u8', found 'bool'\nlib.zig:1:10: note: function return type declared here\n" },
        .{ "fn bad() i32 { const z = \"ab\"; return z; }\npub fn flag() bool { return bad() == 0; }", error.UnsupportedExpression, "z", "lib.zig:1:39: error: expected type 'i32', found '*const [2:0]u8'\nlib.zig:1:10: note: function return type declared here\n" },
        .{ "pub fn flag() bool {\n    const n: u8 = false; return n == 0; }", error.UnsupportedExpression, "false", "lib.zig:2:19: error: expected type 'u8', found 'bool'\n" },
        .{ "pub fn flag() bool { var n: u8 = false; n += 1; return n == 0; }", error.UnsupportedExpression, "false", "lib.zig:1:34: error: expected type 'u8', found 'bool'\n" },
        .{ "\npub fn flag() bool {\n    return -7; }", error.UnsupportedCondition, "-7", "lib.zig:3:12: error: expected type 'bool', found 'comptime_int'\nlib.zig:2:15: note: function return type declared here\n" },
        .{ "\npub fn flag() bool {\n    const n: i16 = -3;\n    return n; }", error.UnsupportedCondition, "n", "lib.zig:4:12: error: expected type 'bool', found 'i16'\nlib.zig:2:15: note: function return type declared here\n" },
    }) |case| {
        const files = [_]Session.Source{ root, .{ .path = good.path, .bytes = case[0] } };
        var fresh = Session.init(heap.allocator());
        defer fresh.deinit();
        for ([_]*Session{ &s, &fresh }) |session| {
            try testing.expectError(case[1], session.beginFiles(&files, "main"));
            const d = session.diagnostic orelse return error.ExpectedDiagnostic;
            const start = std.mem.findLast(u8, case[0], case[2]).?;
            try testing.expectEqual(start, d.span.start);
            try testing.expectEqual(start, d.span.main);
            try testing.expectEqual(start + case[2].len, d.span.end);
            var buf: [256]u8 = undefined;
            var w = Io.Writer.fixed(&buf);
            try d.write(&w);
            try testing.expectEqualStrings(case[3], w.buffered());
        }
    }
    const restored = try s.compileFiles(&.{ root, good }, "main");
    defer s.gpa.free(restored);
    try testing.expectEqualSlices(u8, initial, restored);
    try testing.expectEqual(null, s.diagnostic);
    try testing.expectEqual(3, s.committed.?.reused);
}

test "a member initializer owns its range error, the caller owns a rejected call result" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn take(ok: bool) u8 { return if (ok) 1 else 0; }
        \\export fn answer() u8 { return take(lib.flag()); }
    };
    const prefix = "const C = struct { const n: i8 = ";
    const suffix = "; };\npub fn flag() bool { return C.n == 0; }";
    var s = Session.init(gpa);
    defer s.deinit();
    const good: Session.Source = .{ .path = "lib.zig", .bytes = prefix ++ "-128" ++ suffix };
    gpa.free(try s.compileFiles(&.{ root, good }, "answer"));
    try testing.expectError(error.OutOfRange, s.beginFiles(&.{ root, .{ .path = "lib.zig", .bytes = prefix ++ "-129" ++ suffix } }, "answer"));
    const member = s.diagnostic.?;
    try testing.expectEqualStrings("lib.zig", member.file);
    try testing.expectEqual(prefix.len, member.span.start);
    try testing.expectEqual(prefix.len, member.span.main);
    try testing.expectEqual(prefix.len + 4, member.span.end);
    try testing.expectEqual(-129, member.reason.out_of_range.value);
    try testing.expectError(error.UnsupportedCondition, s.beginFiles(&.{ root, .{ .path = "lib.zig", .bytes = "pub fn flag() i8 { return 0; }" } }, "answer"));
    const call = s.diagnostic.?;
    try testing.expectEqualStrings("root.zig", call.file);
    try testing.expectEqualStrings("lib.flag()", root.bytes[call.span.start..call.span.end]);
    try testing.expectEqual(call.span.start + "lib.flag".len, call.span.main);
    var buf: [128]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    try call.write(&w);
    try testing.expectEqualStrings("root.zig:3:45: error: expected type 'bool', found 'i8'\nroot.zig:2:13: note: parameter type declared here\n", w.buffered());
}

test "failed scalar edits point to the leaf, typed alias or argument that rejected the value" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn take(n: u8) u8 { return n; }
        \\export fn main() u8 { return take(lib.value); }
    };
    const typed: Session.Source = .{ .path = "lib.zig", .bytes =
        \\const leaf = @import("leaf.zig");
        \\pub const value: u8 = leaf.n;
    };
    const plain: Session.Source = .{ .path = "lib.zig", .bytes = "pub const value = @import(\"leaf.zig\").n;" };
    const good: Session.Source = .{ .path = "leaf.zig", .bytes = "pub const n = 255;" };
    var s = Session.init(gpa);
    defer s.deinit();
    gpa.free(try s.compileFiles(&.{ root, typed, good }, "main"));
    for ([_]struct { Session.Source, [:0]const u8, anyerror, usize, []const u8, []const u8 }{
        .{ typed, "\npub const n: i8 = -129;", error.ArgumentOutOfRange, 2, "-129", "leaf.zig:2:19: error: type 'i8' cannot represent integer value '-129'\n" },
        .{ typed, "pub const n = 300;", error.ArgumentOutOfRange, 1, "leaf.n", "lib.zig:2:27: error: type 'u8' cannot represent integer value '300'\n" },
        .{ typed, "pub const n = true;", error.TypeMismatch, 1, "leaf.n", "lib.zig:2:27: error: expected type 'u8', found 'bool'\n" },
        .{ plain, "pub const n = true;", error.TypeMismatch, 0, "lib.value", "root.zig:3:38: error: expected type 'u8', found 'bool'\nroot.zig:2:12: note: parameter type declared here\n" },
    }) |case| {
        const files = [_]Session.Source{ root, case[0], .{ .path = good.path, .bytes = case[1] } };
        try testing.expectError(case[2], s.beginFiles(&files, "main"));
        const d = s.diagnostic.?;
        const owner = files[case[3]];
        try testing.expectEqualStrings(owner.path, d.file);
        try testing.expectEqualStrings(case[4], owner.bytes[d.span.start..d.span.end]);
        try testing.expectEqual(d.span.start + (std.mem.findScalar(u8, case[4], '.') orelse 0), d.span.main);
        var buf: [128]u8 = undefined;
        var w = Io.Writer.fixed(&buf);
        try d.write(&w);
        try testing.expectEqualStrings(case[5], w.buffered());
    }
    gpa.free(try s.compileFiles(&.{ root, typed, good }, "main"));
    try testing.expectEqual(2, s.committed.?.reused);
}

test "module-local aliases and same-named siblings rebind across edits and rollback" {
    const root =
        \\const unused = @import("unused");
        \\export fn answer() u8 { return @import("api").pick() + @import("std").pick(); }
    ;
    const api =
        \\const unused = @import("never.zig");
        \\pub fn pick() u8 { return @import("sub/pick.zig").pick(); }
    ;
    const sibling = "pub fn pick() u8 { return @import(\"api\").pick(); }";
    const one = "pub fn pick() u8 { return 1; }";
    const two = "pub fn pick() u8 { return 2; }";
    var heap = helpers.simulationHeap();
    defer assert(heap.deinit() == 0);
    var retained = Session.init(heap.allocator());
    defer retained.deinit();
    // Redirect the lazy sibling first without invalidating the eager root.
    for ([_]struct { []const u8, [:0]const u8, usize, []const u8 }{
        .{ "left", one, 0, "right" },
        .{ "left", two, 4, "right" },
        .{ "right", one, 4, "right" },
        .{ "left", one, 4, "left" },
    }) |edit| {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var modules: paths.Modules = .empty;
        try modules.put(a, "main", .{ .root = "std.zig", .deps = .empty });
        for ([_][]const u8{ "std", "left", "right" }) |id| {
            try modules.put(a, id, .{ .root = try a.print("mod:{s}:std.zig", .{id}), .deps = .empty });
        }
        try modules.getPtr("main").?.deps.put(a, "api", "std");
        try modules.getPtr("main").?.deps.put(a, "unused", edit[3]);
        try modules.getPtr("std").?.deps.put(a, "api", edit[0]);
        const expected = if (std.mem.eql(u8, edit[0], "left")) "mod:left:std.zig" else "mod:right:std.zig";
        var fresh = Session.init(retained.gpa);
        defer fresh.deinit();
        var clean: []u8 = undefined;
        for ([_]*Session{ &fresh, &retained }) |s| {
            _ = try s.request("std.zig", "answer");
            s.setModules(modules);
            try testing.expectEqualStrings("mod:std:std.zig", (try s.supply(root)).?);
            try testing.expectEqualStrings("std:std.zig", (try s.supply(api)).?);
            try testing.expectEqualStrings("mod:std:sub/pick.zig", (try s.supply("pub fn pick() u8 { return 9; }")).?);
            try testing.expectEqualStrings(expected, (try s.supply(sibling)).?);
            try testing.expectEqual(null, try s.supply(edit[1]));
            try s.generate();
            const image = try s.finish();
            defer s.gpa.free(image);
            if (s == &fresh) clean = try a.dupe(u8, image) else try testing.expectEqualSlices(u8, clean, image);
        }
        try testing.expectEqual(edit[2], retained.committed.?.reused);
        _ = try retained.request("std.zig", "answer");
        try testing.expectError(error.UnsupportedImport, retained.supply(root));
    }
}

test "disk replay guards named dependencies but ignores edits in sibling modules" {
    var pool = std.heap.ArenaAllocator.init(gpa);
    defer pool.deinit();
    const a = pool.allocator();
    var modules: paths.Modules = .empty;
    try modules.put(a, "main", .{ .root = "root.zig", .deps = .empty });
    for ([_][]const u8{ "api", "left", "right", "other" }) |id| {
        try modules.put(a, id, .{ .root = try a.print("mod:{s}:lib.zig", .{id}), .deps = .empty });
        try modules.getPtr("main").?.deps.put(a, id, id);
    }
    const root =
        \\export fn start() u8 {
        \\    return @import("left").n + @import("right").n + @import("other").n + @import("api").value();
        \\}
    ;
    const one = "pub const n: u8 = 1;";
    const two = "pub const n: u8 = 2;";
    const api = "pub fn value() u8 { return @import(\"mid\").n; }";
    const right = "pub const n: u8 = 7;";
    // The reachable set stays fixed even when cfg changes its target.
    try modules.put(a, "mid", .{ .root = "mod:mid:lib.zig", .deps = .empty });
    try modules.getPtr("api").?.deps.put(a, "mid", "mid");
    try modules.getPtr("mid").?.deps.put(a, "a", "left");
    try modules.getPtr("mid").?.deps.put(a, "b", "right");
    var retained = Session.init(gpa);
    defer retained.deinit();
    var saved: []const u8 = &.{};
    for ([_]struct { []const u8, [:0]const u8, [:0]const u8, u8, usize }{
        .{ "left", one, one, 10, 0 },
        .{ "left", one, two, 11, 1 },
        .{ "left", two, two, 13, 0 },
        .{ "right", two, two, 18, 0 },
    }) |step| {
        try modules.getPtr("mid").?.deps.put(a, "cfg", step[0]);
        var disk = Session.init(gpa);
        defer disk.deinit();
        for ([_]*Session{ &retained, &disk }) |s| {
            _ = try s.request("root.zig", "start");
            s.setModules(modules);
            s.restoreDeclarations(saved);
            try testing.expectEqualStrings("mod:left:lib.zig", (try s.supplyAndGenerate(root)).?);
            try testing.expectEqualStrings("mod:right:lib.zig", (try s.supplyAndGenerate(step[1])).?);
            try testing.expectEqualStrings("mod:other:lib.zig", (try s.supplyAndGenerate(right)).?);
            try testing.expectEqualStrings("mod:api:lib.zig", (try s.supplyAndGenerate(step[2])).?);
            try testing.expectEqualStrings("mod:mid:lib.zig", (try s.supplyAndGenerate(api)).?);
            try testing.expectEqual(null, try s.supplyAndGenerate("pub const n = @import(\"cfg\").n;"));
            const image = try s.finish();
            defer gpa.free(image);
            if (helpers.native) try helpers.execute(image, .{ .exited = step[3] });
        }
        try testing.expectEqual(step[4], disk.committed.?.reused);
        saved = try disk.saveDeclarations(a, 4096);
    }
}

test "disk requests stop at a changed named import before a later demand" {
    var pool = std.heap.ArenaAllocator.init(gpa);
    defer pool.deinit();
    const a = pool.allocator();
    var modules: paths.Modules = .empty;
    try modules.put(a, "main", .{ .root = "main.zig", .deps = .empty });
    try modules.put(a, "api", .{ .root = "mod:api:api.zig", .deps = .empty });
    try modules.getPtr("main").?.deps.put(a, "api", "api");
    try modules.put(a, "left", .{ .root = "mod:left:first.zig", .deps = .empty });
    try modules.put(a, "right", .{ .root = "mod:right:first.zig", .deps = .empty });
    const api = "pub fn value() u8 { return @import(\"cfg\").n + @import(\"last.zig\").n; }";
    const root = "export fn start() u8 { return @import(\"api\").value() + ";
    var saved: []const u8 = &.{};
    const Step = enum { cold, edit, earlier_error, redirect };
    for (std.enums.values(Step)) |step| {
        try modules.getPtr("api").?.deps.put(a, "cfg", if (step == .redirect) "right" else "left");
        const source = if (step == .cold) root ++ "1; }" else root ++ "2; }";
        var clean: []const u8 = undefined;
        for ([_]bool{ false, true }) |disk| {
            var s = Session.init(gpa);
            defer s.deinit();
            _ = try s.request("main.zig", "start");
            s.setModules(modules);
            if (disk) s.restoreDeclarations(saved);
            try testing.expectEqualStrings("mod:api:api.zig", (try s.supplyAndGenerate(source)).?);
            const before = s.state.discovering.snapshot.seed.startup.len;
            const first = if (step == .redirect) "mod:right:first.zig" else "mod:left:first.zig";
            try testing.expectEqualStrings(first, (try s.supplyAndGenerate(api)).?);
            const after = s.state.discovering.snapshot.seed.startup.len;
            if (disk and (step == .edit or step == .earlier_error)) try testing.expect(before > after and after != 0);
            if (step == .earlier_error) {
                try testing.expectError(error.ComptimeError, s.supplyAndGenerate("pub const n = @compileError(\"first changed\");"));
                continue;
            }
            try testing.expectEqualStrings("mod:api:last.zig", (try s.supplyAndGenerate("pub const n = 10;")).?);
            if (step == .edit) try testing.expectEqual(0, s.state.discovering.snapshot.seed.startup.len);
            try testing.expectEqual(null, try s.supplyAndGenerate("pub const n = 30;"));
            const image = try s.finish();
            defer gpa.free(image);
            if (!disk) {
                clean = try a.dupe(u8, image);
                continue;
            }
            try testing.expectEqualSlices(u8, clean, image);
            try testing.expectEqual(@as(usize, @intFromBool(step == .edit)), s.committed.?.reused);
            saved = try s.saveDeclarations(a, 4096);
        }
    }
}

test "prefetched named imports still claim unused files before the next demand" {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var modules: paths.Modules = .empty;
    var deps: paths.Deps = .empty;
    try deps.put(a, "a", "left");
    try deps.put(a, "b", "right");
    try modules.put(a, "app", .{ .root = "main.zig", .directory = "/app", .deps = deps });
    try modules.put(a, "left", .{ .root = "mod:left:a.zig", .directory = "/src", .deps = .empty });
    try modules.put(a, "right", .{ .root = "mod:right:b.zig", .directory = "/src", .deps = .empty });
    const root = "export fn start() u8 { return @import(\"std\").n + @import(\"a\").n + @import(\"b\").n + @import(\"a\").m; }";
    const left = "const unused = @import(\"shared.zig\"); pub const n = 11; pub const m = @import(\"more.zig\").m;";
    const right = "const first = @import(\"extra.zig\"); const unused = @import(\"shared.zig\"); pub const n = 14;";
    for ([_]bool{ false, true }) |changed| for ([_]bool{ false, true }) |prefetch| {
        var s = Session.init(gpa);
        defer s.deinit();
        _ = try s.request("main.zig", "start");
        s.setModules(modules);
        s.restoreDeclarations(&.{});
        try testing.expectEqualStrings("std:std.zig", (try s.supplyAndGenerate(root)).?);
        var batch: Session.Candidates = .{ .len = 2 };
        batch.items[0] = .{ .path = "mod:right:b.zig", .input = .{ .bytes = right } };
        batch.items[1] = .{ .path = "mod:left:a.zig", .input = .{ .bytes = left } };
        if (prefetch) s.candidates = &batch;
        var next = try s.supplyAndGenerate("pub const n = 17;");
        if (!prefetch) {
            try testing.expectEqualStrings("mod:left:a.zig", next.?);
            next = try s.supplyAndGenerate(left);
        }
        try testing.expectEqual(@as(usize, @intFromBool(prefetch)), batch.consumed);
        try testing.expectEqualStrings("mod:right:b.zig", next.?);
        if (changed) {
            // The real read no longer imports either file. The rejected
            // candidate's first claim must not block left's later import.
            try testing.expectEqualStrings("mod:left:more.zig", (try s.supplyAndGenerate("pub const n = 14;")).?);
            try testing.expect(try s.supplyAndGenerate("const x = @import(\"extra.zig\"); pub const m = 1;") == null);
            gpa.free(try s.finish());
            continue;
        }
        try testing.expectError(error.ModuleConflict, s.supplyAndGenerate(right));
        try testing.expectEqualStrings("file exists in modules 'left' and 'right'", s.diagnostic.?.reason.lowering);
    };
}

test "file ownership follows imported modules even when the importer is reused" {
    const root = "export fn answer() u8 { return @import(\"a\").pick() + @import(\"b\").pick(); }";
    const lib = "pub fn pick() u8 { return 12; }";
    var retained = Session.init(gpa);
    defer retained.deinit();
    for ([_]bool{ false, true, false }, 0..) |collision, i| {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var modules: paths.Modules = .empty;
        var deps: paths.Deps = .empty;
        try deps.put(a, "a", "left");
        try deps.put(a, "b", "right");
        try modules.put(a, "app", .{ .root = "main.zig", .directory = "/app", .deps = deps });
        try modules.put(a, "left", .{ .root = "mod:left:lib.zig", .directory = "/app/src", .deps = .empty });
        try modules.put(a, "right", .{ .root = "mod:right:lib.zig", .directory = if (collision) "/app/src" else "/other", .deps = .empty });
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        var clean: []u8 = undefined;
        for ([_]*Session{ &fresh, &retained }) |s| {
            _ = try s.request("main.zig", "answer");
            s.setModules(modules);
            if (collision) {
                try testing.expectError(error.ModuleConflict, s.supply(root));
                try testing.expectEqualStrings("file exists in modules 'left' and 'right'", s.diagnostic.?.reason.lowering);
                _ = try s.request("main.zig", "answer");
                s.setModules(modules);
                try testing.expectError(error.ModuleConflict, s.supply(
                    \\const unused = @import("a");
                    \\export fn answer() u8 { return @import("src/./lib.zig").pick(); }
                ));
                try testing.expectEqualStrings("file exists in modules 'left' and 'app'", s.diagnostic.?.reason.lowering);
                continue;
            }
            try testing.expectEqualStrings("mod:left:lib.zig", (try s.supply(root)).?);
            try testing.expectEqualStrings("mod:right:lib.zig", (try s.supply(lib)).?);
            try testing.expectEqual(null, try s.supply(lib));
            try s.generate();
            const image = try s.finish();
            defer gpa.free(image);
            if (s == &fresh) clean = try a.dupe(u8, image) else try testing.expectEqualSlices(u8, clean, image);
        }
        if (i == 2) try testing.expectEqual(3, retained.committed.?.reused);
    }
}

test "a redirected alias diagnoses the failing segment after library demand and rollback" {
    const root =
        \\const lib = @import("std");
        \\fn wrap(x: u8) u8 { return x; }
        \\export fn answer() u8 {
        \\    return wrap(lib.api.pick());
        \\}
    ;
    const left = "pub const api = @import(\"a.zig\");";
    const right = "pub const api = @import(\"b.zig\");";
    const good = "pub fn pick() u8 { return 7; }";
    var s = Session.init(gpa);
    defer s.deinit();
    const initial = try s.compileFiles(&.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "std:std.zig", .bytes = left },
        .{ .path = "std:a.zig", .bytes = good },
    }, "answer");
    defer gpa.free(initial);
    for ([_]struct { [:0]const u8, [:0]const u8, anyerror, []const u8 }{
        .{ right, "fn pick() u8 { return 8; }", error.PrivateFunction, "root.zig:4:25: error: 'pick' is not marked 'pub'\n" },
        .{ right, "", error.UnknownFunction, "root.zig:4:25: error: unknown function 'pick'\n" },
        .{ "", "", error.UnknownNamespace, "root.zig:4:21: error: unknown namespace 'api'\n" },
        .{ "pub const api = 42;", "", error.ExpectedNamespace, "root.zig:4:21: error: expected namespace, found 'api'\n" },
        .{ "pub const api = @import(\"b.zig\").other;", "", error.UnknownNamespace, "std\\x3astd.zig:1:34: error: unknown namespace 'other'\n" },
    }) |case| {
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        for ([_]*Session{ &s, &fresh }) |session| {
            _ = try session.request("root.zig", "answer");
            try testing.expectEqual(null, session.diagnostic);
            try testing.expectEqualStrings("std:std.zig", (try session.supply(root)).?);
            if (std.mem.find(u8, case[0], "b.zig") != null) {
                try testing.expectEqualStrings("std:b.zig", (try session.supply(case[0])).?);
                try testing.expectEqual(null, session.diagnostic);
                try testing.expectError(case[2], session.supply(case[1]));
            } else try testing.expectError(case[2], session.supply(case[0]));
            const d = session.diagnostic orelse return error.ExpectedDiagnostic;
            var buf: [128]u8 = undefined;
            var w = Io.Writer.fixed(&buf);
            try d.write(&w);
            try testing.expectEqualStrings(case[3], w.buffered());
            const source = if (std.mem.eql(u8, d.file, "root.zig")) root else case[0];
            try testing.expectEqualStrings(d.reason.lookup.name, source[d.span.start..d.span.end]);
        }
    }
    s.cancel();
    try testing.expectEqual(null, s.diagnostic);
    const restored = try s.compileFiles(&.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "std:std.zig", .bytes = left },
        .{ .path = "std:a.zig", .bytes = good },
    }, "answer");
    defer gpa.free(restored);
    try testing.expectEqualSlices(u8, initial, restored);
    try testing.expectEqual(3, s.committed.?.reused);
}

test "lookup points at the source spelling in tests, field reads and namespace probes" {
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, anyerror, []const u8 }{
        .{ "const lib = @import(\"root.zig\"); test { if (lib.@\"not here\"() != 1) return error.Bad; }", error.UnknownFunction, "@\"not here\"" },
        .{ "const lib = @import(\"root.zig\"); export fn f() u8 { return lib(); }", error.ExpectedFunction, "lib" },
        .{ "const X = struct {}; export fn f() u8 { return X.missing; }", error.MissingMember, "missing" },
        .{ "const X = 1; export fn f() u8 { return X.y; }", error.ExpectedNamespace, "X" },
        .{ "const X = 1; export fn f() u8 { return if (@hasDecl(X, \"y\")) 1 else 0; }", error.ExpectedNamespace, "X" },
    }) |case| {
        _ = try s.requestTests("root.zig", &.{});
        try testing.expectError(case[1], s.supply(case[0]));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings(case[2], d.reason.lookup.name);
        try testing.expectEqual(std.mem.findLast(u8, case[0], case[2]).?, d.span.main);
    }
}

test "missing named modules are diagnosed only when used" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root = "const lib = @import(\"lib.zig\"); export fn answer() u8 { return lib.read(); }";
    const prefix = "const opt = @import(\"unknown\");\n";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = prefix ++ "pub fn read() u8 { return 42; }" },
    };
    try helpers.checkFiles(&s, &files, "answer", 42);
    for ([_][:0]const u8{
        prefix ++ "pub fn read() u8 { return opt.value(); }",
        prefix ++ "comptime { _ = opt; } pub fn read() u8 { return 42; }",
    }) |source| {
        files[1].bytes = source;
        try testing.expectError(error.UnsupportedImport, s.compileFiles(&files, "answer"));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings("lib.zig", d.file);
        try testing.expectEqualStrings("\"unknown\"", source[d.span.start..d.span.end]);
        try testing.expectEqualStrings("no module named 'unknown' available within module 'root'", d.reason.lowering);
    }
}

test "canonical requests collapse aliases and cycles without admitting package escapes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.UnsupportedImport, s.request("sub/app.zig", "answer"));
    const root =
        \\const a = @import("./sub//lib.zig");
        \\const b = @import("sub/x/../lib.zig");
        \\export fn answer() u8 { return a.leaf() + b.leaf(); }
    ;
    for ([_][:0]const u8{ "../../outside.zig", "/abs.zig", "std:std.zig", "../../outside.zon", "/abs.zon", "std:fake.zon" }) |bad| {
        _ = try s.request("app.zig", "answer");
        try testing.expectEqualStrings("sub/lib.zig", (try s.supply(root)).?);
        const src = try gpa.printSentinel("const bad = @import(\"{s}\");", .{bad}, 0);
        defer gpa.free(src);
        try testing.expectError(error.UnsupportedImport, s.supply(src));
        if (std.mem.findScalar(u8, bad, ':') != null) continue;
        const d = s.diagnostic.?;
        try testing.expectEqualStrings("sub/lib.zig", d.file);
        try testing.expectEqualStrings(bad, src[d.span.start + 1 .. d.span.end - 1]);
        try testing.expectEqualStrings("import of file outside module path", d.reason.lowering);
    }
    _ = try s.request("app.zig", "answer");
    try testing.expectEqualStrings("sub/lib.zig", (try s.supply(root)).?);
    try testing.expectEqual(null, try s.supply(
        \\const app = @import("../app.zig");
        \\const builtin = @import("builtin");
        \\pub fn leaf() u8 { return 7; }
    ));
}

test "reordered siblings survive rollback with a pending request and reuse by path" {
    const a = "const a = @import(\"a.zig\");\n";
    const b = "const b = @import(\"b.zig\");\n";
    const body = "export fn answer() u8 { return a.leaf() + b.leaf(); }";
    const leaf = "pub fn leaf() u8 { return 7; }";
    var sources = [_]Session.Source{
        .{ .path = "root.zig", .bytes = a ++ b ++ body },
        .{ .path = "a.zig", .bytes = leaf },
        .{ .path = "b.zig", .bytes = leaf },
    };
    var s = Session.init(gpa);
    defer s.deinit();
    gpa.free(try s.compileFiles(&sources, "answer"));
    sources[0].bytes = b ++ a ++ body;
    _ = try s.request("root.zig", "answer");
    try testing.expectEqualStrings("b.zig", (try s.supply(sources[0].bytes)).?);
    try testing.expectEqualStrings("a.zig", (try s.supply(leaf)).?);
    try testing.expectError(error.UnsupportedImport, s.supply("const x = @import(\"../bad.zig\");"));

    const edited = try s.compileFiles(&sources, "answer");
    defer gpa.free(edited);
    try testing.expectEqual(1, s.committed.?.files.parsed);
    var fresh = Session.init(gpa);
    defer fresh.deinit();
    const clean = try fresh.compileFiles(&sources, "answer");
    defer gpa.free(clean);
    try testing.expectEqualSlices(u8, clean, edited);
}

test "rebinding an imported call to builtin cannot reuse the old implementation" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body = "export fn answer() u8 { return lib.leaf(); }";
    const image = try s.compileFiles(&.{
        .{ .path = "root.zig", .bytes = "const lib = @import(\"builtin.zig\");" ++ body },
        .{ .path = "builtin.zig", .bytes = "pub fn leaf() u8 { return 7; }" },
    }, "answer");
    defer gpa.free(image);
    try testing.expectError(error.UnsupportedImport, s.compile("const lib = @import(\"builtin\");" ++ body, "answer"));
}

test "backend guards read the builtin namespace through aliases, never its spelling" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn answer() u8 {
        \\    if (.stage2_llvm == @import("builtin").zig_backend or platform.zig_backend != .stage2_x86_64) return bad();
        \\    return 42;
        \\}
        \\fn bad() u8 { return 256; }
    ;
    const direct = "const platform = @import(\"builtin\");\n" ++ body;
    const alias = "const platform = info; const info = @import(\"builtin\");\n" ++ body;
    const initial = try s.compile(direct, "answer");
    defer gpa.free(initial);
    try testing.expectEqual(1, s.committed.?.units.count());
    const redirected = try s.compile(alias, "answer");
    defer gpa.free(redirected);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectEqualSlices(u8, initial, redirected);
    try testing.expectError(error.MissingMember, s.begin("const platform = struct {};\n" ++ body, "answer"));
    try testing.expectError(error.InvalidBackendMember, s.begin("export fn answer() u8 { return if (@import(\"builtin\").zig_backend == .missing) 1 else 0; }", "answer"));
    const restored = try s.compile(direct, "answer");
    defer gpa.free(restored);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectEqualSlices(u8, initial, restored);
}

test "each caller observes the output mode of a shared namespace selector" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const A = struct { fn read() u8 { return 1; } };
        \\const B = struct { fn read() u8 { return 2; } };
        \\const Selected = if (@import("builtin").output_mode == .Obj) A else B;
        \\export fn first() u8 { return Selected.read(); }
        \\export fn second() u8 { return Selected.read(); }
    ;
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(source));
    try s.generate();
    gpa.free(try s.finish());
    for ([_][]const u8{ "first", "second" }) |name| {
        try testing.expect(s.committed.?.units.get(name).?.reads_output_mode);
    }
}

test "builtin output and test modes follow the request in unchanged source" {
    const source =
        \\const platform = @import("builtin");
        \\const output = platform.output_mode;
        \\fn object() u8 { return 2; }
        \\fn library() u8 { return 3; }
        \\fn mode() u8 {
        \\    if (output == .Exe and platform.link_mode == .static) return if (platform.is_test) 1 else 0;
        \\    return switch (output) { .Obj => object(), .Lib => library(), .Exe => 4 };
        \\}
        \\export fn answer() u8 { return mode(); }
        \\test "selected" { if (mode() != 1) return error.Bad; }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkSource(&s, source, "answer", 0);
    for ([_]bool{ false, true }) |library| {
        _ = if (library) try s.requestLibrary("root.zig") else try s.request("root.zig", null);
        try testing.expectEqual(null, try s.supply(source));
        try s.generate();
        gpa.free(try s.finish());
        try testing.expectEqual(!library, s.committed.?.units.contains("root.zig:object"));
        try testing.expectEqual(library, s.committed.?.units.contains("root.zig:library"));
    }
    _ = try s.requestTests("root.zig", &.{"selected"});
    try testing.expectEqual(null, try s.supply(source));
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    if (helpers.native) try helpers.executeOutput(image, .{ .exited = 0 }, "\x00");
    try helpers.checkSource(&s, source, "answer", 0);
    try testing.expectError(error.InvalidBackendMember, s.begin("export fn answer() u8 { return if (@import(\"builtin\").output_mode == .Test) 1 else 0; }", "answer"));
    try testing.expectError(error.MissingMember, s.begin("const platform = struct {}; export fn answer() u8 { return if (platform.output_mode == .Exe) 1 else 0; }", "answer"));
}

test "libc changes builtin decisions even when every source is unchanged" {
    const source =
        \\const b = @import("builtin");
        \\fn dynamic() u8 { return 11; }
        \\fn sharedCode() u8 { return 22; }
        \\fn static() u8 { return 33; }
        \\pub fn main() u8 {
        \\    if (b.position_independent_executable) @compileError("unexpected PIE");
        \\    if (!b.link_libc) return 0;
        \\    if (b.link_mode == .dynamic) return dynamic();
        \\    if (b.position_independent_code) return sharedCode();
        \\    return static();
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    const Case = struct { libc: bool, abi: std.Target.Abi, object: bool, expected: ?[]const u8 };
    for ([_]Case{
        .{ .libc = false, .abi = .gnu, .object = false, .expected = null },
        .{ .libc = true, .abi = .gnu, .object = false, .expected = "root.zig:dynamic" },
        .{ .libc = true, .abi = .gnu, .object = true, .expected = "root.zig:sharedCode" },
        .{ .libc = true, .abi = .musl, .object = false, .expected = "root.zig:static" },
        .{ .libc = false, .abi = .musl, .object = false, .expected = null },
    }) |case| {
        s.link_libc = case.libc;
        s.abi = case.abi;
        _ = if (case.object) try s.request("root.zig", null) else try s.requestMain("root.zig");
        try testing.expectEqual(null, try s.supplyAndGenerate(source));
        gpa.free(try s.finish());
        const units = &s.committed.?.units;
        try testing.expectEqual(if (case.expected != null) @as(usize, 2) else 1, units.count());
        if (case.expected) |symbol| try testing.expect(units.contains(symbol));
    }
}

test "libc version guards follow the target and the selected comparison arm" {
    const root =
        \\const b = @import("builtin");
        \\const abi = b.abi;
        \\inline fn available(comptime minimum: @import("std").SemanticVersion) bool {
        \\    return comptime blk: {
        \\        if (!b.link_libc) break :blk false;
        \\        if (abi.isMusl()) break :blk true;
        \\        if (b.target.isGnuLibC()) {
        \\            const actual = b.os.versionRange().gnuLibCVersion().?;
        \\            break :blk switch (actual.order(minimum)) {
        \\                .eq, .gt => true, .lt => false,
        \\            };
        \\        } else break :blk false;
        \\    };
        \\}
        \\const api = if (available(.{ .major = 2, .minor = 35, .patch = 1 })) New else Old;
        \\const recent = available(if (b.abi.isAndroid())
        \\    .{ .major = 30, .minor = 0, .patch = 0 }
        \\else
        \\    .{ .major = 2, .minor = 35, .patch = 1 });
        \\const New = struct { pub fn call() u8 { return 42; } };
        \\const Old = struct { pub fn call() u8 { return 7; } };
        \\fn recentOnly() u8 { return 1; }
        \\pub fn main() u8 { return api.call() + if (recent) recentOnly() else 0; }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    const Case = struct { linked: bool, abi: std.Target.Abi, patch: usize, enabled: bool };
    for ([_]Case{
        .{ .linked = false, .abi = .musl, .patch = 2, .enabled = false },
        .{ .linked = true, .abi = .musl, .patch = 0, .enabled = true },
        .{ .linked = true, .abi = .gnu, .patch = 0, .enabled = false },
        .{ .linked = true, .abi = .gnu, .patch = 1, .enabled = true },
        .{ .linked = true, .abi = .gnu, .patch = 2, .enabled = true },
        .{ .linked = true, .abi = .gnu, .patch = 0, .enabled = false },
    }) |case| {
        s.link_libc = case.linked;
        s.abi = case.abi;
        s.glibc = .{ .major = 2, .minor = 35, .patch = case.patch };
        _ = try s.requestMain("root.zig");
        try testing.expectEqual(null, try s.supplyAndGenerate(root));
        gpa.free(try s.finish());
        const units = &s.committed.?.units;
        try testing.expectEqual(case.enabled, units.contains("root.zig:New:call"));
        try testing.expectEqual(!case.enabled, units.contains("root.zig:Old:call"));
        try testing.expectEqual(case.enabled, units.contains("root.zig:recentOnly"));
    }
}

test "direct target glibc version comparisons use all three components" {
    const root =
        \\const b = @import("builtin");
        \\fn recent() u8 { return 41; }
        \\fn exact() u8 { return 1; }
        \\pub fn main() u8 {
        \\    if (comptime b.target.isGnuLibC() and b.target.os.version_range.linux.glibc.order(
        \\        .{ .major = 2, .minor = 34, .patch = 1 },
        \\    ).compare(.gte)) {
        \\        return recent() + if (comptime b.os.version_range.linux.glibc.order(
        \\            .{ .major = 2, .minor = 34, .patch = 1 },
        \\        ).compare(.eq)) exact() else 0;
        \\    }
        \\    return 0;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    s.link_libc = true;
    for ([_]usize{ 0, 1, 2, 1, 0, 2 }, 0..) |patch, i| {
        s.abi = if (i == 5) .musl else .gnu;
        s.glibc = .{ .major = 2, .minor = 34, .patch = patch };
        _ = try s.requestMain("root.zig");
        try testing.expectEqual(null, try s.supplyAndGenerate(root));
        gpa.free(try s.finish());
        const units = &s.committed.?.units;
        try testing.expectEqual(i != 5 and patch >= 1, units.contains("root.zig:recent"));
        try testing.expectEqual(i != 5 and patch == 1, units.contains("root.zig:exact"));
    }
}

test "libc permits a demanded C extern only while linked" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source = "extern \"c\" fn abs(c_int) c_int; export fn result(n: c_int) c_int { return abs(n); }";
    for ([_]bool{ false, true, false }) |linked| {
        s.link_libc = linked;
        _ = try s.request("root.zig", null);
        if (linked) {
            try testing.expectEqual(null, try s.supplyAndGenerate(source));
            gpa.free(try s.finish());
        } else {
            try testing.expectError(error.UnsupportedDeclaration, s.supply(source));
        }
    }
}

test "changing PIE invalidates builtin decisions but repeated requests reuse them" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const b = @import("builtin");
        \\export fn answer() u8 {
        \\    if (b.position_independent_executable) return if (b.position_independent_code) 42 else 1;
        \\    return if (b.position_independent_code) 2 else 17;
        \\}
    ;
    for ([_]bool{ false, true, true, false }, [_]usize{ 0, 0, 1, 0 }) |pie, reused| {
        s.pie = pie;
        try helpers.checkSource(&s, source, "answer", if (pie) 42 else 17);
        try testing.expectEqual(reused, s.committed.?.reused);
    }
}

test "single_threaded follows the builtin import through aliases, not its name" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const builtin = info;
        \\export fn answer() u8 {
        \\    if (builtin.single_threaded) return 17;
        \\    return 42;
        \\}
    ;
    const real = "const info = @import(\"builtin\");\n" ++ body;
    const shadow = "const info = struct { pub const single_threaded = true; };\n" ++ body;
    try helpers.checkSource(&s, real, "answer", 42);
    try helpers.checkSource(&s, shadow, "answer", 17);
    try helpers.checkSource(&s, real, "answer", 42);
    s.single_threaded = true;
    try helpers.checkSource(&s, real, "answer", 17);
    try helpers.checkSource(&s, real, "answer", 17);
    try testing.expectEqual(1, s.committed.?.reused);
    s.single_threaded = false;
    try helpers.checkSource(&s, real, "answer", 42);
}

test "single_threaded moving between modules invalidates retained and restored code" {
    var pool = std.heap.ArenaAllocator.init(gpa);
    defer pool.deinit();
    var saved: []const u8 = &.{};
    var retained = Session.init(gpa);
    defer retained.deinit();
    for ([_]bool{ false, true, true, false }, [_]u8{ 42, 17, 17, 42 }, [_]usize{ 0, 0, 2, 0 }) |single, expected, reused| {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var modules: paths.Modules = .empty;
        try modules.put(a, "app", .{ .root = "root.zig", .deps = .empty });
        try modules.put(a, "lib", .{ .root = "mod:lib:lib.zig", .deps = .empty, .single_threaded = single });
        try modules.put(a, "other", .{ .root = "mod:other:other.zig", .deps = .empty, .single_threaded = !single });
        for ([_][]const u8{ "lib", "other" }) |name| try modules.getPtr("app").?.deps.put(a, name, name);
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        var disk = Session.init(gpa);
        defer disk.deinit();
        for ([_]*Session{ &retained, &fresh, &disk }) |s| {
            _ = try s.request("root.zig", "answer");
            s.setModules(modules);
            if (s == &disk) s.restoreDeclarations(saved);
            try testing.expectEqualStrings("mod:lib:lib.zig", (try s.supply("export fn answer() u8 { return @import(\"lib\").pick(); }")).?);
            try testing.expectEqual(null, try s.supply("pub fn pick() u8 { return if (@import(\"builtin\").single_threaded) 17 else 42; }"));
        }
        try retained.generate();
        const image = try retained.finish();
        defer gpa.free(image);
        try helpers.checkScalarRevision(&fresh, image, expected, "mod:lib:lib.zig:pick");
        try testing.expectEqual(reused, retained.committed.?.reused);
        try disk.generate();
        const restored = try disk.finish();
        defer gpa.free(restored);
        if (helpers.native) try helpers.execute(restored, .{ .exited = expected });
        try testing.expectEqualSlices(u8, image, restored);
        try testing.expectEqual(@as(usize, @intFromBool(reused != 0)), disk.committed.?.reused);
        saved = try disk.saveDeclarations(pool.allocator(), 4096);
    }
}

test "restored library tracks target ABI and switches between ordinary storage and mixed TLS" {
    var pool = std.heap.ArenaAllocator.init(gpa);
    defer pool.deinit();
    const a = pool.allocator();
    var modules: paths.Modules = .empty;
    try modules.put(a, "app", .{ .root = "root.zig", .deps = .empty });
    try modules.put(a, "lib", .{ .root = "mod:lib:lib.zig", .deps = .empty });
    try modules.getPtr("app").?.deps.put(a, "lib", "lib");
    var saved: []const u8 = &.{};
    var retained = Session.init(gpa);
    defer retained.deinit();
    const Mode = enum { single, mixed, multi, multi_gnu };
    var previous: ?Mode = null;
    for ([_]Mode{ .single, .mixed, .mixed, .single, .multi, .multi_gnu, .multi_gnu, .multi, .single }) |mode| {
        modules.getPtr("lib").?.single_threaded = mode == .single;
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        var disk = Session.init(gpa);
        defer disk.deinit();
        var clean: []const u8 = undefined;
        for ([_]*Session{ &fresh, &retained, &disk }) |s| {
            s.single_threaded = mode == .single or mode == .mixed;
            s.abi = if (mode == .multi_gnu) .gnu else .musl;
            _ = try s.request("root.zig", "start");
            if (s == &disk) s.restoreDeclarations(saved);
            s.setModules(modules);
            try testing.expectEqualStrings("std:std.zig", (try s.supplyAndGenerate("export fn start() u8 { return @import(\"std\").read(); }")).?);
            try testing.expectEqualStrings("std:inc.zig", (try s.supplyAndGenerate("threadlocal var n: u8 = 41; pub fn read() u8 { n += @import(\"inc.zig\").delta; return n; }")).?);
            try testing.expectEqual(null, try s.supplyAndGenerate("pub const delta: u8 = if (@import(\"builtin\").abi == .gnu) 5 else 1;"));
            const image = try s.finish();
            defer gpa.free(image);
            if (helpers.native) try helpers.execute(image, .{ .exited = if (mode == .multi_gnu) 46 else 42 });
            if (s == &fresh) clean = try a.dupe(u8, image) else try testing.expectEqualSlices(u8, clean, image);
        }
        try testing.expectEqual(previous == mode, disk.committed.?.cached != null);
        previous = mode;
        saved = try disk.saveDeclarations(a, 4096);
    }
}

test "Debug keeps frame pointers for unsafe stack unwinding" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const builtin = @import("builtin");
        \\fn allowed(allow_unsafe: bool) bool {
        \\    return allow_unsafe and !builtin.omit_frame_pointer;
        \\}
        \\export fn answer() u8 {
        \\    if (allowed(false)) return 1;
        \\    return if (allowed(true)) 42 else 2;
        \\}
    ;
    try helpers.checkSource(&s, source, "answer", 42);
}

test "platform guards follow a redirected import even when a user namespace has the same field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const builtin = info;
        \\export fn answer() u8 {
        \\    if (builtin.link_libc) { return 17; }
        \\    if (.x86_64 != builtin.target.cpu.arch or builtin.os.tag != .linux) return bad();
        \\    if (!builtin.cpu.arch.isX86() or builtin.target.os.tag.isDarwin()) return bad();
        \\    return if (@import("builtin").mode == .debug) 42 else bad();
        \\}
        \\fn bad() u8 { return 256; }
    ;
    const direct = "const info = @import(\"builtin\");\n" ++ body;
    const redirected = "const info = other; const other = @import(\"builtin\");\n" ++ body;
    const shadow = "const info = struct { pub const link_libc = true; };\n" ++ body;
    for ([_][:0]const u8{ direct, redirected, shadow, direct }, [_]u8{ 42, 42, 17, 42 }, [_]usize{ 0, 1, 0, 0 }) |source, expected, reused| {
        const image = try s.compile(source, "answer");
        defer gpa.free(image);
        try testing.expectEqual(reused, s.committed.?.reused);
        if (helpers.native) try helpers.execute(image, .{ .exited = expected });
    }
}

test "reused nested calls track a sibling, a redirect and edits after the old files are released" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body = "pub fn pick() u8 { return lib.leaf(); }";
    const sibling = "const lib = @import(\"leaf.zig\");" ++ body;
    const parent = "const lib = @import(\".././leaf.zig\");" ++ body;
    const one = "pub fn leaf() u8 { return 1; }";
    const two = "pub fn leaf() u8 { return 2; }";
    const edits = [_]struct { [:0]const u8, []const u8, [:0]const u8 }{
        .{ sibling, "sub/leaf.zig", one },
        .{ sibling, "sub/leaf.zig", two },
        .{ parent, "leaf.zig", one },
        .{ parent, "leaf.zig", two },
        .{ sibling, "sub/leaf.zig", one },
    };
    for (edits, 0..) |edit, i| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes =
            \\const sub = @import("./sub/lib.zig");
            \\export fn answer() u8 { return sub.pick(); }
            },
            .{ .path = "sub/lib.zig", .bytes = edit[0] },
            .{ .path = edit[1], .bytes = edit[2] },
        };
        const image = try s.compileFiles(&files, "answer");
        defer gpa.free(image);
        if (i != 0) try testing.expectEqual(2, s.committed.?.reused);
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        const clean = try fresh.compileFiles(&files, "answer");
        defer gpa.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
    }
}

test "test discovery keeps the namespace of a member read through a type pointer" {
    const source =
        \\const Table = struct {
        \\    const T = u64;
        \\    fn verify(comptime n: u8) !void { if (n != 17) return error.Wrong; }
        \\    test "nested" { try verify(17); }
        \\};
        \\fn check(comptime A: anytype) bool { return if (A.T == u64) ok() else false; }
        \\fn ok() bool { return true; }
        \\test "single" { if (!check(&Table)) return error.Bad; }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(source));
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    const tests = s.committed.?.tests.?;
    try testing.expectEqual(2, tests.len);
    try testing.expectEqualStrings("root.test.single", tests[0].name);
    try testing.expectEqualStrings("root.Table.test.nested", tests[1].name);
    if (helpers.native) try helpers.execute(image, .{ .exited = 0 });

    const root = tests[0].decl;
    _ = try s.requestSelectedTests("root.zig", .{ .root_decl = root });
    try testing.expectEqual(null, try s.supply(source));
    try s.generate();
    const selected = try s.finish();
    defer gpa.free(selected);
    const exact = s.committed.?.tests.?;
    try testing.expectEqual(1, exact.len);
    try testing.expect(exact[0].isRoot());
    try testing.expectEqual(root, exact[0].decl);
    if (helpers.native) try helpers.execute(selected, .{ .exited = 0 });
}

test "test discovery reaches discarded enum namespaces through an import" {
    const api =
        \\pub const Mode = enum(u10) {
        \\    on = 2, off = 7, _,
        \\    test { if (@intFromEnum(Mode.on) != 2) return error.Bad; }
        \\    test {}
        \\    test "excluded" { @compileError("filtered"); }
        \\};
        \\const Unused = enum { a, test { @compileError("unused"); } };
        \\test { _ = Mode; }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    for (0..2) |_| {
        _ = try s.requestTests("root.zig", &.{"no_match"});
        try testing.expectEqualStrings("nested/api.zig", (try s.supply("test { _ = @import(\"nested/api.zig\"); }")).?);
        try testing.expectEqual(null, try s.supply(api));
        try s.generate();
        gpa.free(try s.finish());
        const tests = s.committed.?.tests.?;
        try testing.expectEqual(4, tests.len);
        try testing.expectEqualStrings("nested.api.Mode.test_0", tests[2].name);
        try testing.expectEqualStrings("nested.api.Mode.test_1", tests[3].name);
    }
}

test "test discovery follows selected callers and replays nested calls in namespace order" {
    const sources = std.StaticStringMap([:0]const u8).initComptime(.{
        .{
            "root.zig",
            \\const inner = @import("inner.zig");
            \\const outer = @import("sub/outer.zig");
            \\const other = @import("other.zig");
            \\const dead = @import("dead.zig");
            \\pub fn base() u8 { return 1; }
            \\test "keep" { if (outer.id(inner.one()) != 1) return error.Bad; }
            \\test "other" { if (other.one() != 1) return error.Bad; }
        },
        .{
            "sub/outer.zig",
            \\const app = @import("../root.zig");
            \\pub fn id(x: u8) u8 { return x; }
            \\test "keep" { if (app.base() != 1) return error.Bad; }
        },
        .{
            "inner.zig",
            \\const leaf = @import("sub/leaf.zig");
            \\pub fn one() u8 { return leaf.one(); }
            \\test "keep" {}
        },
        .{ "sub/leaf.zig", "pub fn one() u8 { return 1; } test \"keep\" {}" },
        .{
            "other.zig",
            \\const inner = @import("inner.zig");
            \\pub fn one() u8 { return 1; }
            \\test "keep" { if (inner.one() != 1) return error.Bad; }
        },
        .{ "dead.zig", "export fn bad() u8 { @compileError(\"unused\"); } test \"keep\" { @compileError(\"unused\"); }" },
    });
    const all = &.{ "root.test.keep", "root.test.other", "other.test.keep", "sub.outer.test.keep", "inner.test.keep", "sub.leaf.test.keep" };
    const keep = &.{ "root.test.keep", "sub.outer.test.keep", "inner.test.keep", "sub.leaf.test.keep" };
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { []const []const u8, []const []const u8, usize }{
        .{ &.{}, all, 0 },
        .{ &.{}, all, 11 },
        // The three imported tests keep their identities when their slots move.
        .{ &.{"keep"}, keep, 8 },
        .{ &.{"keep"}, keep, 8 },
        .{ &.{"sub.leaf"}, &.{}, 0 },
    }) |case| {
        var path: ?[]const u8 = try s.requestTests("root.zig", case[0]);
        while (path) |name| path = try s.supply(sources.get(name).?);
        try s.generate();
        gpa.free(try s.finish());
        const tests = s.committed.?.tests.?;
        try testing.expectEqual(case[1].len, tests.len);
        for (case[1], tests) |expected, actual| try testing.expectEqualStrings(expected, actual.name);
        try testing.expectEqual(case[2], s.committed.?.reused);
    }
}

test "test filters defer export attributes and sections until their file is reached" {
    const root =
        \\const tls = @import("tls.zig");
        \\test "skip" {}
        \\test "reach" { _ = tls; }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_][:0]const u8{
        "export var _tls_start: ?*anyopaque linksection(\".tls\") = null;",
        "export var index: u32 linksection(\".custom\") = 0;",
    }) |source| {
        _ = try s.requestTests("root.zig", &.{"skip"});
        try testing.expectEqualStrings("tls.zig", (try s.supply(root)).?);
        try testing.expect(try s.supply(source) == null);
        try s.generate();
        gpa.free(try s.finish());

        _ = try s.requestTests("root.zig", &.{"reach"});
        try testing.expectEqualStrings("tls.zig", (try s.supply(root)).?);
        try testing.expectError(error.UnsupportedDeclaration, s.supply(source));
        const d = s.diagnostic orelse return error.ExpectedDiagnostic;
        try testing.expectEqualStrings("tls.zig", d.file);
        try testing.expectEqual(8, d.location.column);
        try testing.expectEqual(error.UnsupportedDeclaration, d.reason.declaration_failure);
    }
}

test "a rejected selection keeps parsed files but rechecks bytes and module edges" {
    const root =
        \\const api = @import("api");
        \\test "reject" { _ = api.value(); @compileError("reject"); }
        \\test "accept" { if (api.value() != 2) return error.Bad; }
    ;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var modules: paths.Modules = .empty;
    try modules.put(a, "app", .{ .root = "root.zig", .deps = .empty });
    try modules.put(a, "left", .{ .root = "mod:left:lib.zig", .deps = .empty });
    try modules.put(a, "right", .{ .root = "mod:right:lib.zig", .deps = .empty });
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_][]const u8{ "left", "right" }) |target| {
        try modules.getPtr("app").?.deps.put(a, "api", target);
        const path = try a.print("mod:{s}:lib.zig", .{target});
        _ = try s.requestTests("root.zig", &.{"reject"});
        s.setModules(modules);
        try testing.expectEqualStrings(path, (try s.supply(root)).?);
        try testing.expectError(error.ComptimeError, s.supply("pub fn value() u8 { return 1; }"));
        try testing.expectEqualStrings("reject", s.diagnostic.?.reason.lowering);
        try testing.expect(s.committed == null);
    }
    _ = try s.requestTests("root.zig", &.{"accept"});
    s.setModules(modules);
    try testing.expectEqualStrings("mod:right:lib.zig", (try s.supply(root)).?);
    try testing.expectEqual(null, try s.supply("pub fn value() u8 { return 2; }"));
    try testing.expectEqual(1, s.state.building.files.parsed);
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    var fresh = Session.init(gpa);
    defer fresh.deinit();
    _ = try fresh.requestTests("root.zig", &.{"accept"});
    fresh.setModules(modules);
    _ = try fresh.supply(root);
    _ = try fresh.supply("pub fn value() u8 { return 2; }");
    try fresh.generate();
    const clean = try fresh.finish();
    defer gpa.free(clean);
    try testing.expectEqualSlices(u8, clean, image);
}

test "library demand suspends one declaration and rebinds aliases after cancellation and redirects" {
    const root =
        \\const lib = @import("std");
        \\const local = @import("std.zig");
        \\const get = lib.api.pick;
        \\export fn first() u8 { return local.pick(); }
        \\export fn answer() u16 { return get(); }
    ;
    const local = "pub fn pick() u8 { return 17; }";
    const left = "pub const api = @import(\"lib/a.zig\"); const unused = @import(\"no.zig\");";
    const right = "pub const api = @import(\"b.zig\");";
    const narrow = "pub fn pick() u8 { return 42; }";
    const wide = "pub fn pick() u16 { return 999; }";
    var heap = helpers.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for ([_]struct { [:0]const u8, []const u8, [:0]const u8, usize }{
        .{ left, "std:lib/a.zig", narrow, 0 },
        .{ right, "std:b.zig", narrow, 3 },
        .{ right, "std:b.zig", wide, 2 },
        .{ right, "std:b.zig", wide, 4 },
        .{ left, "std:lib/a.zig", narrow, 2 },
    }) |edit| {
        const sources = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "std.zig", .bytes = local },
            .{ .path = "std:std.zig", .bytes = edit[0] },
            .{ .path = edit[1], .bytes = edit[2] },
        };
        try testing.expectError(error.MissingFile, s.beginFiles(sources[0..3], "answer"));
        _ = try s.request("root.zig", "answer");
        try testing.expectEqualStrings("std.zig", (try s.supply(root)).?);
        try testing.expectEqualStrings("std:std.zig", (try s.supply(local)).?);
        try testing.expectEqualStrings(edit[1], (try s.supply(edit[0])).?);
        try testing.expectError(error.Pending, s.finish());
        try testing.expectEqual(null, try s.next(gpa));
        s.cancel();
        const image = try s.compileFiles(&sources, "answer");
        defer s.gpa.free(image);
        try testing.expectEqual(edit[3], s.committed.?.reused);
        try testing.expectEqual(4, s.committed.?.files.by_path.count());
        try testing.expectEqualStrings(edit[1], s.committed.?.files.by_path.keys()[3]);
        var fresh = Session.init(s.gpa);
        defer fresh.deinit();
        const clean = try fresh.compileFiles(&sources, "answer");
        defer fresh.gpa.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
    }
    _ = try s.request("root.zig", "answer");
    _ = try s.supply(root);
    _ = try s.supply(local);
    try testing.expectError(error.PrivateFunction, s.supply("const api = @import(\"lib/a.zig\");"));
    const unused = "const lib = @import(\"std\"); export fn answer() u8 { return 17; }";
    s.gpa.free(try s.compile(unused, "answer"));
    try testing.expectEqual(1, s.committed.?.files.by_path.count());
}

test "test discovery visits intermediate aliases in the project and excludes library tests" {
    const sources = std.StaticStringMap([:0]const u8).initComptime(.{
        .{
            "root.zig",
            \\const choose = @import("facade.zig").api.choose;
            \\test "first" { if (choose() != 7) return error.Bad; }
            \\test "second" { try @import("std").testing.expect(choose() == 7); }
        },
        .{ "facade.zig", "pub const api = @import(\"leaf.zig\"); test \"middle\" {}" },
        .{ "leaf.zig", "pub fn choose() u8 { return 7; } test \"last\" {}" },
        .{ "std:std.zig", "pub const testing = @import(\"testing.zig\"); test { @compileError(\"library\"); }" },
        .{ "std:testing.zig", "pub fn expect(ok: bool) !void { if (!ok) return error.Bad; } test \"never\" {}" },
    });
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]usize{ 0, 6 }) |expected_reuse| {
        var requested: ?[]const u8 = try s.requestTests("root.zig", &.{});
        while (requested) |path| requested = try s.supply(sources.get(path).?);
        try s.generate();
        gpa.free(try s.finish());
        const tests = s.committed.?.tests.?;
        try testing.expectEqual(4, tests.len);
        for ([_][]const u8{ "root.test.first", "root.test.second", "facade.test.middle", "leaf.test.last" }, tests) |name, t| {
            try testing.expectEqualStrings(name, t.name);
        }
        try testing.expectEqual(expected_reuse, s.committed.?.reused);
    }
}

test "testing std shares its import identity and discovers only its own tests" {
    const sources = std.StaticStringMap([:0]const u8).initComptime(.{
        .{
            "std:std.zig",
            \\const unused = @import("unused.zig");
            \\pub fn value() u8 { return 42; }
            \\test { if (@import("sub/leaf.zig").get() != 42) return error.Bad; }
        },
        .{
            "std:sub/leaf.zig",
            \\pub fn get() u8 { return @import("std").value(); }
            \\test "selected" { if (@import("root").answer != get()) return error.Bad; }
            \\test "hidden" {}
        },
        .{ "compiler:test_runner.zig", "pub const answer: u8 = 42; test { @compileError(\"runner\"); }" },
    });
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_][]const []const u8{ &.{}, &.{"sub.leaf.test.selected"}, &.{} }) |filters| {
        var requested: ?[]const u8 = try s.requestSelectedTests("std:std.zig", .{ .filters = filters });
        var count: usize = 0;
        while (requested) |path| {
            count += 1;
            requested = try s.supply(sources.get(path) orelse return error.UnexpectedFile);
        }
        try testing.expectEqual(3, count);
        try s.generate();
        gpa.free(try s.finish());
        const expected = [_][]const u8{ "std.test_0", "sub.leaf.test.selected", "sub.leaf.test.hidden" };
        const tests = s.committed.?.tests.?;
        try testing.expectEqual(if (filters.len == 0) @as(usize, 3) else 2, tests.len);
        for (tests, 0..) |t, i| try testing.expectEqualStrings(expected[i], t.name);
    }
    for ([_][]const u8{ "std:../std.zig", "std:/std.zig", "compiler:test_runner.zig", "mod:user:std.zig" }) |path| {
        try testing.expectError(error.UnsupportedImport, s.requestSelectedTests(path, .{ .filters = &.{} }));
    }
}

test "the std test root runs file checks but uses the test runner's startup" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\pub const start = @import("start.zig");
        \\comptime { _ = start; }
        \\test "main" {}
    ;
    const startup =
        \\fn _start() callconv(.naked) noreturn { @compileError("second startup"); }
        \\comptime { if (@import("builtin").is_test) @export(&_start, .{ .name = "_start" }); }
        \\test "startup" {}
    ;
    for ([_]bool{ false, true, false }) |broken| {
        _ = try s.requestSelectedTests("std:std.zig", .{ .filters = &.{} });
        try testing.expectEqualStrings("std:start.zig", (try s.supply(root)) orelse return error.MissingStartup);
        if (broken) {
            try testing.expectError(error.ComptimeError, s.supply(startup ++ "\ncomptime { @compileError(\"other check\"); }"));
            try testing.expectEqualStrings("other check", s.diagnostic.?.reason.lowering);
            continue;
        }
        try testing.expectEqual(null, try s.supply(startup));
        try s.generate();
        gpa.free(try s.finish());
        try testing.expectEqual(2, s.committed.?.tests.?.len);
    }
    _ = try s.requestSelectedTests("std:std.zig", .{ .filters = &.{} });
    try testing.expectError(error.ComptimeError, s.supply("comptime { @compileError(\"root check\"); }"));
    try testing.expectEqualStrings("root check", s.diagnostic.?.reason.lowering);
}

test "runner hooks follow the selected allocator, environment and I/O cells across revisions" {
    const plain = "test { try @import(\"std\").testing.expect(true); }";
    const alloc_body =
        \\    if (@import("root").value != 42) return error.Bad;
        \\    const a = @import("std").testing.allocator;
        \\    if (a.n != 7) return error.Bad;
        \\    a.n = 0;
    ;
    const user = "test {" ++ alloc_body ++ "}";
    const leak = "test { const a = @import(\"std\").testing.allocator; a.n = 1; }";
    const env_body =
        \\    const t = @import("std").testing;
        \\    if (t.environ.block.slice.len != 1) return error.Bad;
        \\    if (t.environ.block.slice[0].?[0] != 'X') return error.Bad;
    ;
    const env_user = "test {" ++ env_body ++ "}";
    const io_body =
        \\    const io = &@import("std").testing.io_instance;
        \\    if (io.initial != 7) return error.Bad;
        \\    io.initial = 0;
    ;
    const io_user = "test {" ++ io_body ++ "}";
    const sources = std.StaticStringMap([:0]const u8).initComptime(.{
        .{ "compiler:test_runner.zig", "pub const value = @import(\"bs2_test_allocator.zig\").value;" },
        .{ "compiler:bs2_test_allocator.zig", "pub const value: u8 = 42;" },
        .{
            "std:std.zig",
            \\pub const testing = @import("testing.zig");
            \\pub const heap = @import("heap.zig");
            \\pub const Io = @import("Io.zig");
            \\pub const process = @import("process.zig");
        },
        .{
            "std:process.zig",
            \\pub const Init = struct { pub const Minimal = struct {}; };
            \\pub const Environ = @import("Environ.zig");
        },
        .{
            "std:Environ.zig",
            \\block: Block,
            \\const Block = struct { slice: [:null]const ?[*:0]const u8 };
        },
        .{
            "std:Io.zig",
            \\const Allocator = @import("testing.zig").SafeAllocator;
            \\const Environ = @import("process.zig").Environ;
            \\const Options = struct { environ: Environ };
            \\pub const Threaded = struct {
            \\    a: *Allocator,
            \\    initial: usize,
            \\    pub fn init(a: *Allocator, options: Options) Threaded {
            \\        _ = options;
            \\        return .{ .a = a, .initial = a.n };
            \\    }
            \\    pub fn deinit(self: *Threaded) void { self.a.n = self.initial; }
            \\};
        },
        .{
            "std:testing.zig",
            \\const builtin = @import("builtin");
            \\const std = @import("std.zig");
            \\const Environ = std.process.Environ;
            \\pub var environ: Environ = if (builtin.is_test) undefined else @compileError("not testing");
            \\pub fn empty() Environ { return .{ .block = .{ .slice = &.{} } }; }
            \\pub fn expect(ok: bool) !void { if (!ok) return error.Bad; }
            \\pub var io_instance: @import("Io.zig").Threaded = undefined;
            \\pub const allocator: *SafeAllocator = &allocator_instance;
            \\pub var allocator_instance: SafeAllocator = undefined;
            \\pub const SafeAllocator = struct {
            \\    n: usize,
            \\    const Options = struct { canary: u32, check_write_after_free: bool };
            \\    pub fn init(page: usize, options: Options) SafeAllocator {
            \\        _ = options;
            \\        return .{ .n = page };
            \\    }
            \\    pub fn deinit(self: *SafeAllocator) usize { return self.n; }
            \\};
        },
        .{ "std:heap.zig", "pub const SafeAllocator = @import(\"testing.zig\").SafeAllocator; pub const page_allocator: usize = 7;" },
    });
    var s = Session.init(gpa);
    defer s.deinit();
    var env = std.process.Environ.Map.init(gpa);
    defer env.deinit();
    try env.put("X", "42");
    const Step = enum { unrelated, reject, add, replay, leaking, io, env_only, env_replay, env_alloc, env_io };
    revisions: for ([_]Step{ .unrelated, .reject, .add, .reject, .replay, .io, .io, .env_io, .env_alloc, .env_only, .env_replay, .leaking, .unrelated, .add }) |step| {
        _ = try s.requestTests("root.zig", &.{});
        var requested = try s.supply(switch (step) {
            .unrelated => plain,
            .leaking => leak,
            .io => io_user ++ "\n" ++ io_user,
            .env_io => "test {" ++ env_body ++ io_body ++ "t.environ = t.empty(); }\ntest {" ++ env_body ++ io_body ++ "}",
            .env_alloc => "test {" ++ env_body ++ alloc_body ++ "}",
            .env_only, .env_replay => env_user ++ "\n" ++ env_user,
            else => user,
        });
        while (requested) |path| {
            if (step == .reject and std.mem.eql(u8, path, "std:heap.zig")) {
                try testing.expectError(error.Syntax, s.supply("pub const"));
                continue :revisions;
            }
            requested = try s.supply(sources.get(path).?);
        }
        try testing.expect(step != .reject);
        try s.generate();
        const image = try s.finish();
        defer gpa.free(image);
        const snapshot = &s.committed.?;
        try testing.expectEqual(step == .io or step == .env_io, snapshot.files.by_path.contains("std:Io.zig"));
        try testing.expectEqual(step != .unrelated and step != .env_only and step != .env_replay, snapshot.files.by_path.contains("std:heap.zig"));
        try testing.expectEqual(step != .unrelated, snapshot.files.by_path.contains(paths.test_allocator));
        if (step == .replay) try testing.expectEqual(snapshot.units.count(), snapshot.reused);
        // Both readers replay. The hooks return an imported record and may need fresh analysis.
        if (step == .env_replay) try testing.expect(snapshot.reused >= 2);
        const status: u8 = @intFromBool(step == .leaking);
        const output: []const u8 = switch (step) {
            .io, .env_io, .env_only, .env_replay => &.{ 0, 0 },
            else => &.{status},
        };
        if (helpers.native) try helpers.executeEnv(image, .{ .exited = status }, output, &env);
    }
}

test "a record stores an optional pointer to an imported file struct" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Spin = @import("spin.zig");
        \\const Runner = struct {
        \\    const State = struct {
        \\        name: []const u8,
        \\        spinner: ?*Spin,
        \\        kind: union(enum) { none, list: []const ?[]const u8 } = .none,
        \\    };
        \\};
        \\fn forward(state: *Runner.State, n: u8) u8 {
        \\    if (state.spinner) |spinner| {
        \\        spinner.tick(n);
        \\        return 1;
        \\    } else return 2;
        \\}
        \\fn length(state: *const Runner.State) usize {
        \\    const spinner = state.spinner orelse return 10;
        \\    if (!spinner.on()) return 0;
        \\    return spinner.count;
        \\}
        \\export fn start() u8 {
        \\    var spin: Spin = .{ .frames = &.{"a"} };
        \\    var state: Runner.State = .{ .name = "abc", .spinner = null };
        \\    var n = forward(&state, 4) + length(&state);
        \\    state.spinner = &spin;
        \\    n += forward(&state, 29) + length(&state);
        \\    return @intCast(n);
        \\}
        },
        .{ .path = "spin.zig", .bytes =
        \\const Spin = @This();
        \\frames: []const []const u8,
        \\count: u8 = 0,
        \\thread: ?struct { id: u32 } = null,
        \\pub fn tick(s: *Spin, n: u8) void {
        \\    s.count += n;
        \\}
        \\pub fn on(s: *const Spin) bool {
        \\    return s.count != 0;
        \\}
        },
    }, "start", 42);
}

test "a loop break joins an imported record with its declared type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const m = @import("mod.zig");
        \\fn connect(try_no: *u32, ok_at: u32) error{Refused}!m.net.Stream {
        \\    try_no.* += 1;
        \\    if (try_no.* < ok_at) return error.Refused;
        \\    return .{ .socket = .{ .handle = 30 + try_no.*, .address = .{ .ip4 = .{ .bytes = .{ 1, 2, 3, 4 }, .port = 9 } } } };
        \\}
        \\fn dial(ok_at: u32) !u32 {
        \\    var n: u32 = 0;
        \\    var waits: u32 = 0;
        \\    const s: m.net.Stream = for (0..5) |_| {
        \\        if (connect(&n, ok_at)) |s| break s else |_| waits += 0;
        \\    } else return error.ConnectionRefused;
        \\    return s.socket.handle + waits + switch (s.socket.address) { .ip4 => |a| a.port, .ip6 => 100 };
        \\}
        \\export fn start() u8 {
        \\    if (dial(6)) |_| return 1 else |err| if (err != error.ConnectionRefused) return 2;
        \\    return @intCast(dial(3) catch return 3);
        \\}
        },
        .{ .path = "mod.zig", .bytes =
        \\pub const net = @import("net.zig");
        },
        .{ .path = "net.zig", .bytes =
        \\const Address = union(enum) {
        \\    ip4: Ip4,
        \\    ip6: Ip6,
        \\    const Ip4 = struct { bytes: [4]u8, port: u16 };
        \\    const Ip6 = struct { port: u16, bytes: [16]u8, flow: u32 = 0, interface: Interface = .none };
        \\    const Interface = struct { index: u32, const none: Interface = .{ .index = 0 }; };
        \\};
        \\const Socket = struct { handle: u32, address: Address };
        \\pub const Stream = struct { socket: Socket };
        },
    }, "start", 42);
}

test "a record stores pointers to imported opaque types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const ts = @import("ts.zig");
        \\const E = error{OutOfMemory};
        \\const Alloc = struct {
        \\    cap: usize,
        \\    fn create(a: Alloc, comptime T: type) E!*T {
        \\        if (@sizeOf(T) > a.cap) return error.OutOfMemory;
        \\        return @ptrCast(&bytes);
        \\    }
        \\};
        \\const Cache = struct {
        \\    parser: *ts.Parser,
        \\    language: *const ts.Language,
        \\    state: u32 = 7,
        \\
        \\    var instance: ?*Cache = null;
        \\
        \\    fn get(a: Alloc) !*Cache {
        \\        if (instance) |cache| return cache;
        \\        const parser = ts.Parser.create();
        \\        const cache = try a.create(Cache);
        \\        cache.* = .{ .parser = parser, .language = @ptrCast(&ts.lang) };
        \\        instance = cache;
        \\        return cache;
        \\    }
        \\};
        \\var bytes: [64]u8 align(8) = undefined;
        \\export fn start() u8 {
        \\    const a: Alloc = .{ .cap = 64 };
        \\    const c = Cache.get(a) catch return 1;
        \\    const d = Cache.get(a) catch return 1;
        \\    if (c != d) return 2;
        \\    return c.parser.id() + d.language.id() + @as(u8, @intCast(d.state));
        \\}
        },
        .{ .path = "ts.zig", .bytes =
        \\pub const Parser = opaque {
        \\    pub fn create() *Parser { return @ptrCast(&store); }
        \\    pub fn id(p: *Parser) u8 { return @as(*const u8, @ptrCast(p)).*; }
        \\};
        \\pub const Language = opaque {
        \\    pub fn id(p: *const Language) u8 { return @as(*const u8, @ptrCast(p)).*; }
        \\};
        \\pub var store: u8 = 20;
        \\pub var lang: u8 = 15;
        },
    }, "start", 42);
}

test "a nested default calls a method on its initializer block's constant" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const o = @import("opts.zig");
        \\const Config = struct { options: o.Options = .single };
        \\var c: Config = .{};
        \\export fn start() u8 {
        \\    return c.options.size + c.options.extra + @as(u8, if (c.options.ready) 11 else 0);
        \\}
        },
        .{ .path = "opts.zig", .bytes =
        \\const Table = struct {
        \\    rows: []const u8,
        \\    const empty: Table = .{ .rows = &.{} };
        \\    fn isEmpty(t: Table) bool {
        \\        return t.rows.len == 0;
        \\    }
        \\    fn get(t: Table, i: usize) u8 {
        \\        return t.rows[i];
        \\    }
        \\};
        \\const table: Table = .{ .rows = &.{ 5, 30, 7 } };
        \\pub const Options = struct {
        \\    size: u8 = table.get(1),
        \\    extra: u8 = 2,
        \\    ready: bool = false,
        \\    pub const single: Options = init: {
        \\        const t: Table = .empty;
        \\        break :init .{ .size = 30, .extra = 1, .ready = t.isEmpty() };
        \\    };
        \\};
        },
    }, "start", 42);
}

test "a container factory's enum outlives the declaration that resolves it" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const c = @import("lib.zig");
        \\fn first(d: *const c.Deps) u32 {
        \\    const at: c.Deps.Index = @fromBackingInt(1);
        \\    return at.get(d);
        \\}
        \\fn second() u32 {
        \\    return c.Storage.width(c.Deps);
        \\}
        \\fn noise(a: u32) u32 {
        \\    const E = enum(u8) { a = 200, b, c, d, e, f, g };
        \\    const e: E = @fromBackingInt(@as(u8, @truncate(a)));
        \\    return if (e == .b) 0 else 1;
        \\}
        \\export fn start() u8 {
        \\    const raw = [_]c.Step.Index{ @fromBackingInt(3), @fromBackingInt(40) };
        \\    const d: c.Deps = .{ .steps = .{ .slice = &raw } };
        \\    return @intCast(first(&d) + noise(201) + second());
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Storage = enum {
        \\    prefixed,
        \\    pub fn List(comptime ElemArg: type) type {
        \\        return struct {
        \\            slice: []const Elem,
        \\            pub const storage: Storage = .prefixed;
        \\            pub const Elem = ElemArg;
        \\        };
        \\    }
        \\    pub fn width(comptime T: type) u32 {
        \\        const info = @typeInfo(T).@"struct";
        \\        var n: u32 = 0;
        \\        inline for (info.field_types) |F| n += one(F);
        \\        return n;
        \\    }
        \\    fn one(comptime Field: type) u32 {
        \\        return switch (Field.storage) {
        \\            .prefixed => @divExact(@sizeOf(Field.Elem), @sizeOf(u16)),
        \\        };
        \\    }
        \\};
        \\pub const Step = struct {
        \\    pub const Index = enum(u32) { _ };
        \\};
        \\pub const Deps = struct {
        \\    steps: Storage.List(Step.Index),
        \\    pub const Index = enum(u32) {
        \\        _,
        \\        pub fn get(i: Index, d: *const Deps) u32 {
        \\            return @backingInt(d.steps.slice[@backingInt(i)]);
        \\        }
        \\    };
        \\};
        },
    }, "start", 42);
}

test "a type factory reads an imported file after runtime effects" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\fn wanted(name: []const u8) bool { return name[0] == 'p'; }
        \\fn MessageType(comptime T: type) type {
        \\    var methods: []const [:0]const u8 = &.{};
        \\    for (@typeInfo(T).@"struct".decl_names) |n| {
        \\        if (wanted(n)) methods = methods ++ [1][:0]const u8{n};
        \\    }
        \\    const field_names: []const []const u8 = methods ++ .{"other"};
        \\    var field_types: [methods.len + 1]type = undefined;
        \\    for (field_types[0 .. field_types.len - 1]) |*ty| ty.* = u32;
        \\    field_types[methods.len] = u32;
        \\    const Tag = @Enum(u8, .exhaustive, field_names, &.{ 0, 1, 2 });
        \\    const U = @Union(.auto, Tag, field_names, &field_types, &@splat(.{}));
        \\    return Holder(U);
        \\}
        \\fn Holder(comptime P: type) type {
        \\    return struct {
        \\        params: P,
        \\        fn pong(n: u32) error{Bad}!@This() { if (n == 7) return error.Bad; return .{ .params = .{ .pong = n } }; }
        \\        fn value(self: @This()) u32 { return switch (self.params) { .pong => |n| n + 2, else => 0 }; }
        \\    };
        \\}
        \\const M = MessageType(@import("h.zig"));
        \\fn touch(p: *u32) void { p.* += 30; }
        \\export fn start() u32 {
        \\    var word: u32 = 10;
        \\    touch(&word);
        \\    const m = M.pong(word) catch return 1;
        \\    return m.value();
        \\}
        },
        .{ .path = "h.zig", .bytes =
        \\pub fn ping() u32 { return 1; }
        \\pub fn pong() u32 { return 2; }
        },
    }, "start", 42);
}

test "reflection visits an optional field built by an imported type factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const m = @import("m2.zig");
        \\const Uri = []const u8;
        \\const Edit = struct { n: u32, text: []const u8 };
        \\const W = struct { changes: ?m.Map(Uri, []const Edit) = null };
        \\fn count(comptime T: type, v: T) u32 { var n: u32 = 0; inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |name, F| { if (@typeInfo(F) != .optional) return 0; if (@field(v, name)) |c| n += c.sum(); } return n; }
        \\export fn start() u32 {
        \\    const e = [_][]const Edit{ &.{ .{ .n = 1, .text = "a" } }, &.{} };
        \\    const w: W = .{ .changes = .{ .items = .{ .rows = &e } } };
        \\    return count(W, w) + 40 + count(W, .{});
        \\}
        },
        .{ .path = "m2.zig", .bytes =
        \\const l = @import("l.zig");
        \\pub fn Map(comptime Key: type, comptime Value: type) type {
        \\    if (Key != []const u8) @compileError("no");
        \\    return l.inner.List(Value);
        \\}
        },
        .{ .path = "l.zig", .bytes =
        \\pub const inner = struct { pub fn List(comptime T: type) type { return struct { items: Map(T) = .empty, pub fn sum(self: @This()) u32 { return @intCast(self.items.rows.len); } }; } };
        \\fn Map(comptime T: type) type { return struct { rows: []const T, pub const empty: @This() = .{ .rows = &.{} }; }; }
        },
    }, "start", 42);
}

test "imported transport defaults keep their callback table" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const c = @import("lib.zig");
        \\const Message = struct {
        \\    transport: c.Transport = .{ .vtable = &.{ .read = readOne, .write = writeOne } },
        \\    n: u32 = 2,
        \\    fn readOne(_: *c.Transport, n: u32) c.Transport.ReadError!u32 {
        \\        return n + session.n;
        \\    }
        \\    fn writeOne(_: *c.Transport, _: u32) void {}
        \\};
        \\var session: Message = .{};
        \\export fn start() u8 {
        \\    return @intCast(session.transport.get(40) catch 1);
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Transport = struct {
        \\    vtable: *const VTable,
        \\    pub const VTable = struct {
        \\        read: *const fn (t: *Transport, n: u32) ReadError!u32,
        \\        write: *const fn (t: *Transport, n: u32) void,
        \\    };
        \\    pub const ReadError = error{Bad};
        \\    pub fn get(t: *Transport, n: u32) ReadError!u32 {
        \\        return t.vtable.read(t, n);
        \\    }
        \\};
        },
    }, "start", 42);
}

test "computed imported results fill through erased pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const c = @import("lib.zig");
        \\fn run(method: []const u8, p: *const anyopaque, r: *anyopaque) !void {
        \\    if (method.len == 3) {
        \\        const t: *const c.Text = @ptrCast(@alignCast(p));
        \\        const out: *?u32 = @ptrCast(@alignCast(r));
        \\        out.* = @intCast(t.bytes.len);
        \\    }
        \\}
        \\fn emptyResult(comptime T: type) T {
        \\    if (T == void) return {};
        \\    return switch (@typeInfo(T)) {
        \\        .optional => null,
        \\        .void => {},
        \\        else => @compileError("unsupported"),
        \\    };
        \\}
        \\fn send(n: u32, comptime method: []const u8, params: c.Params(method)) !c.Result(method) {
        \\    if (n > 100) return error.Big;
        \\    var result: c.Result(method) = emptyResult(c.Result(method));
        \\    try run(method, @ptrCast(&params), @ptrCast(&result));
        \\    return result;
        \\}
        \\fn len(n: u32, t: c.Text) !?u32 {
        \\    return send(n, "len", t);
        \\}
        \\export fn start() u8 {
        \\    const a = (len(1, .{ .bytes = "abc" }) catch return 1) orelse return 2;
        \\    send(1, "stop", {}) catch return 3;
        \\    if (len(101, .{ .bytes = "" })) |_| return 4 else |_| {}
        \\    return @intCast(39 + a);
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Text = struct { bytes: []const u8 };
        \\pub fn Params(comptime method: []const u8) type {
        \\    if (method.len == 3) return Text;
        \\    return void;
        \\}
        \\pub fn Result(comptime method: []const u8) type {
        \\    if (method.len == 3) return ?u32;
        \\    return void;
        \\}
        },
    }, "start", 42);
}

test "a local imported union fills a nested optional slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const c = @import("lib.zig");
        \\const Kind = c.Position.Kind;
        \\fn pick(n: u32) Kind {
        \\    return if (n == 0) .a else .{ .custom = "abc" };
        \\}
        \\fn len(p: c.Params) u32 {
        \\    var n: u32 = 0;
        \\    const g = p.caps.general orelse return 0;
        \\    for (g.kinds orelse return 0) |k| switch (k) {
        \\        .a => n += 1,
        \\        .b => n += 2,
        \\        .custom => |s| n += @intCast(s.len),
        \\    };
        \\    return n;
        \\}
        \\fn run(p: c.Params) u32 {
        \\    const k = pick(3);
        \\    var q = p;
        \\    if (q.caps.general) |*general| {
        \\        general.kinds = &.{k};
        \\    }
        \\    return len(q);
        \\}
        \\export fn start() u8 {
        \\    return @intCast(39 + run(.{ .caps = .{ .general = .{} } }));
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Position = struct {
        \\    line: u32,
        \\    pub const Kind = union(enum) {
        \\        a,
        \\        b,
        \\        custom: []const u8,
        \\    };
        \\};
        \\pub const Caps = struct {
        \\    general: ?General = null,
        \\    pub const General = struct {
        \\        kinds: ?[]const Position.Kind = null,
        \\        n: u32 = 1,
        \\    };
        \\};
        \\pub const Params = struct { caps: Caps };
        },
    }, "start", 42);
}

test "an extern prototype selects its result type and follows the condition" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const os = @import("os.zig");
        \\extern fn recv(fd: c_int, buf: ?*anyopaque, len: usize) if (os.windows) c_int else isize;
        \\export fn start() u8 { return if (@TypeOf(recv(1, null, 0)) == isize) 8 else @sizeOf(@TypeOf(recv(1, null, 0))); }
    };
    for ([_][:0]const u8{ "pub const windows = false;", "pub const windows = true;", "pub const windows = false;" }, [_]u64{ 8, 4, 8 }) |os, expected|
        try helpers.checkFiles(&s, &.{ root, .{ .path = "os.zig", .bytes = os } }, "start", expected);
    try testing.expectError(error.UnsupportedSignature, s.begin("extern fn read() if (true) 5 else u8; export fn start() u8 { return read(); }", "start"));
}

test "a declaration literal follows aliases beside it across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const Options = @import(\"options.zig\");\n";
    const root: Session.Source = .{ .path = "root.zig", .bytes = head ++
        \\const Local = struct {
        \\    n: u8,
        \\    pub const default = best;
        \\    const best = high;
        \\    pub const high: Local = .{ .n = 20 };
        \\};
        \\fn total(o: Options, l: Local) u8 { return o.good + o.chain + l.n; }
        \\export fn start() u8 { return total(.default, .default); }
    };
    const options =
        \\good: u8,
        \\chain: u8,
        \\const Options = @This();
        \\pub const low: Options = .{ .good = 1, .chain = 2 };
        \\const high: Options = .{ .good = 10, .chain = 12 };
        \\pub const default =
    ;
    for ([_][:0]const u8{ options ++ " high;", options ++ " low;", options ++ " high;" }, [_]u64{ 42, 23, 42 }) |bytes, expected|
        try helpers.checkFiles(&s, &.{ root, .{ .path = "options.zig", .bytes = bytes } }, "start", expected);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const Options = struct {
        \\    good: u8,
        \\    pub const default = other;
        \\    pub const other: struct { good: u8 } = .{ .good = 1 };
        \\};
        \\fn total(o: Options) u8 { return o.good; }
        \\export fn start() u8 { return total(.default); }
    , "start"));
}

test "a record copies a pointer wrapper from a file constant" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Value = @import("a.zig").Value;
        \\const Pool = struct {
        \\    n: u32,
        \\    head: Value(?*Node),
        \\    const Node = struct { next: ?*Node };
        \\    const base: Pool = init: {
        \\        const k: u32 = 3;
        \\        break :init .{ .n = k, .head = .init(null) };
        \\    };
        \\    fn make(n: u32) Pool {
        \\        return .{ .n = n, .head = base.head };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const t = Pool.make(42);
        \\    return if (t.head.load() == null) @intCast(t.n) else 1;
        \\}
        },
        .{ .path = "a.zig", .bytes =
        \\pub fn Value(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn init(value: T) Self {
        \\            return .{ .raw = value };
        \\        }
        \\        pub inline fn load(self: *const Self) T {
        \\            return @atomicLoad(T, &self.raw, .monotonic);
        \\        }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "a generic returns an optional imported file record it captured" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Doc = @import("doc.zig");
        \\fn Map(comptime V: type) type {
        \\    return struct {
        \\        key: u32 = 0,
        \\        value: V,
        \\        const Self = @This();
        \\        fn get(self: Self, key: u32) ?V {
        \\            return self.find(key);
        \\        }
        \\        fn find(self: Self, key: anytype) ?V {
        \\            if (key == self.key) return self.value;
        \\            return null;
        \\        }
        \\    };
        \\}
        \\const Handler = struct { files: Map(Doc) };
        \\fn count(h: *Handler, key: u32) usize {
        \\    const file = h.files.get(key) orelse return 1;
        \\    return file.src.len + file.n;
        \\}
        \\export fn start() u8 {
        \\    var h: Handler = .{ .files = .{ .key = 7, .value = .{ .src = "abc", .n = 38 } } };
        \\    return @intCast(count(&h, 7) + count(&h, 8));
        \\}
        },
        .{ .path = "doc.zig", .bytes =
        \\const Doc = @This();
        \\const Lang = enum { html, xml };
        \\lang: Lang = .html,
        \\src: []const u8,
        \\n: u32,
        },
    }, "start", 42);
}

test "imported element and work types survive a reflected walk" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const c = @import("mg1c.zig");
        \\fn walk(value: anytype) u32 {
        \\    const T = @TypeOf(value.*);
        \\    switch (@typeInfo(T)) {
        \\        .@"struct" => |info| {
        \\            var n: u32 = 0;
        \\            inline for (info.field_names, info.field_types) |name, F| {
        \\                if (F == []const u8) n += 100;
        \\                n += walk(&@field(value.*, name));
        \\            }
        \\            return n;
        \\        },
        \\        .@"union" => switch (value.*) {
        \\            inline else => |*p| return walk(p),
        \\        },
        \\        .optional => {
        \\            if (value.*) |*p| return walk(p);
        \\            return 0;
        \\        },
        \\        .pointer => {
        \\            var n: u32 = 0;
        \\            for (value.*) |*p| n += walk(p);
        \\            return n;
        \\        },
        \\        .int => return value.*,
        \\        else => return 0,
        \\    }
        \\}
        \\fn read(n: u32) ?c.Work {
        \\    if (n == 0) return null;
        \\    return .{ .n = 42 };
        \\}
        \\export fn start() u8 {
        \\    var w = read(1).?;
        \\    return @intCast(walk(&w));
        \\}
        },
        .{ .path = "mg1c.zig", .bytes =
        \\pub fn Parser(comptime T: type) type {
        \\    return struct {
        \\        pub fn parse(n: u32) T {
        \\            _ = n;
        \\            return undefined;
        \\        }
        \\    };
        \\}
        \\pub const TextEdit = struct {
        \\    range: u32,
        \\    newText: []const u8,
        \\};
        \\pub const TextDocument = struct {
        \\    uri: []const u8,
        \\    pub const Edit = struct {
        \\        n: u32,
        \\        edits: []const union(enum) {
        \\            text: TextEdit,
        \\            snippet: Snippet,
        \\            pub const parse = Parser(@This()).parse;
        \\        },
        \\        pub const Snippet = struct { m: u32 };
        \\    };
        \\};
        \\pub const Create = struct { uri: []const u8 };
        \\pub const Work = struct {
        \\    list: ?[]const union(enum) {
        \\        a: TextDocument.Edit,
        \\        b: Create,
        \\        pub const parse = Parser(@This()).parse;
        \\    } = null,
        \\    n: u32 = 0,
        \\};
        },
    }, "start", 42);
}

test "qualified type functions select fallible results" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("kl_lib.zig");
        \\const Error = error{Bad};
        \\fn b(comptime m: []const u8, n: usize) lib.P(m) { return @intCast(n); }
        \\fn c(comptime m: []const u8, n: usize) Error!lib.P(m) { if (n == 0) return error.Bad; return @intCast(n); }
        \\fn d(comptime m: []const u8, n: usize) Error!lib.R(m) { if (n == 0) return error.Bad; if (n == 1) return null; return .{ .a = @intCast(n) }; }
        \\export fn start() u8 {
        \\    if (c("x", 0)) |_| return 1 else |_| {}
        \\    if ((d("x", 1) catch return 2) != null) return 3;
        \\    return b("x", 12) + (c("x", 20) catch return 4) + @as(u8, @intCast((d("x", 10) catch return 5).?.a));
        \\}
        },
        .{ .path = "kl_lib.zig", .bytes =
        \\pub const Loc = struct { a: u32, b: ?[]const u8 = null };
        \\pub fn P(comptime m: []const u8) type {
        \\    if (m.len == 1) return u8;
        \\    if (m.len == 2) return Loc;
        \\    @compileError("unknown " ++ m);
        \\}
        \\pub fn R(comptime m: []const u8) type {
        \\    if (m.len == 1) return ?Loc;
        \\    if (m.len == 2) return ?[]const u8;
        \\    @compileError("unknown " ++ m);
        \\}
        },
    }, "start", 42);
}

test "nested factory maps reflect their fields across files" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const json = @import("nj_json.zig");
        \\const Work = struct { changes: json.ArrayHashMap(u32), n: u32 = 10 };
        \\fn walk(value: anytype) u32 {
        \\    const T = @TypeOf(value.*);
        \\    switch (@typeInfo(T)) {
        \\        .@"struct" => |info| {
        \\            var n: u32 = 0;
        \\            inline for (info.field_names, info.field_types) |name, F| {
        \\                if (F == []const u8) n += 2;
        \\                n += walk(&@field(value.*, name));
        \\            }
        \\            return n;
        \\        },
        \\        .int => return value.*,
        \\        else => return 0,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var w: Work = .{ .changes = .{ .map = .{ .vals = &.{}, .uri = "ab", .n = 30 } } };
        \\    return @intCast(walk(&w));
        \\}
        },
        .{ .path = "nj_json.zig", .bytes =
        \\const map = @import("nj_map.zig");
        \\pub fn ArrayHashMap(comptime T: type) type {
        \\    return struct {
        \\        map: map.String(T),
        \\        const Self = @This();
        \\        pub fn count(s: *const Self) u32 {
        \\            return s.map.n;
        \\        }
        \\    };
        \\}
        },
        .{ .path = "nj_map.zig", .bytes =
        \\pub fn String(comptime V: type) type {
        \\    return struct {
        \\        vals: []const V,
        \\        uri: []const u8,
        \\        n: u32,
        \\    };
        \\}
        },
    }, "start", 42);
}

test "reflected construction fills a field with a slice of unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const t = @import("qb_t.zig");
        \\fn parse(comptime T: type, n: u8) error{Bad}!T {
        \\    switch (@typeInfo(T)) {
        \\        .int => return n,
        \\        .@"struct" => |info| {
        \\            var r: T = undefined;
        \\            var i: usize = 0;
        \\            while (i < info.field_names.len) : (i += 1) {
        \\                inline for (info.field_names, info.field_types, 0..) |name, F, k| {
        \\                    if (k == i) {
        \\                        @field(r, name) = try parse(F, n);
        \\                        break;
        \\                    }
        \\                } else return error.Bad;
        \\            }
        \\            return r;
        \\        },
        \\        .pointer => {
        \\            if (n == 0) return error.Bad;
        \\            return &.{ .quick, .{ .custom = "abcd" } };
        \\        },
        \\        else => return error.Bad,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const c = parse(t.Caps, 34) catch return 1;
        \\    const s = c.opts.set;
        \\    return c.n + switch (s[1]) {
        \\        .custom => |b| @as(u8, @intCast(b.len)),
        \\        else => 9,
        \\    } + @as(u8, @intCast(s.len)) * 2;
        \\}
        },
        .{ .path = "qb_t.zig", .bytes =
        \\const types = @This();
        \\pub const Action = struct {
        \\    pub const Kind = union(enum) { empty, quick, custom: []const u8 };
        \\};
        \\pub const Caps = struct {
        \\    pub const Options = struct { set: []const types.Action.Kind };
        \\    opts: Options,
        \\    n: u8,
        \\};
        },
    }, "start", 42);
}

test "a pointer to an imported record stores a slice of unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const t = @import("qb_t.zig");
        \\fn kinds(n: u8) error{Bad}![]const t.Action.Kind {
        \\    if (n == 0) return error.Bad;
        \\    return &.{ .quick, .{ .custom = "abcd" } };
        \\}
        \\fn fill(o: *t.Caps.Options, n: u8) !void {
        \\    o.set = &.{};
        \\    o.set = try kinds(n);
        \\}
        \\export fn start() u8 {
        \\    var c: t.Caps = .{ .opts = .{ .set = &.{} }, .n = 34 };
        \\    fill(&c.opts, 0) catch {
        \\        if (c.opts.set.len != 0) return 1;
        \\        fill(&c.opts, 1) catch return 2;
        \\        return c.n + @as(u8, @intCast(c.opts.set.len)) * 2 + @as(u8, @intCast(c.opts.set[1].custom.len));
        \\    };
        \\    return 3;
        \\}
        },
        .{ .path = "qb_t.zig", .bytes =
        \\const types = @This();
        \\pub const Action = struct {
        \\    pub const Kind = union(enum) { empty, quick, custom: []const u8 };
        \\};
        \\pub const Caps = struct {
        \\    pub const Options = struct { set: []const types.Action.Kind };
        \\    opts: Options,
        \\    n: u8,
        \\};
        },
    }, "start", 42);
}

test "switch arms call declarations through inline imports" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Tag = enum { init, @"a/b", none, other };
        \\fn R(comptime m: []const u8) type {
        \\    return if (m.len == 4 and m[0] == 'i') u32 else ?u32;
        \\}
        \\fn call(n: *u32, comptime m: []const u8, p: u32) error{Bad}!R(m) {
        \\    return switch (@field(Tag, m)) {
        \\        .init => try begin(n, p),
        \\        .@"a/b" => try @import("lib.zig").@"a/b"(n, p),
        \\        .none => null,
        \\        .other => return null,
        \\    };
        \\}
        \\fn begin(n: *u32, p: u32) error{Bad}!u32 {
        \\    n.* += p;
        \\    return n.*;
        \\}
        \\export fn start() u8 {
        \\    var n: u32 = 3;
        \\    const a = call(&n, "init", 5) catch return 1;
        \\    const b = (call(&n, "a/b", 7) catch return 2) orelse return 3;
        \\    if (call(&n, "a/b", 0)) |_| return 4 else |_| {}
        \\    if ((call(&n, "other", 0) catch return 5) != null) return 6;
        \\    return @intCast(a + b + n + 8);
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn @"a/b"(n: *u32, p: u32) error{Bad}!?u32 {
        \\    n.* += 1;
        \\    if (p == 0) return error.Bad;
        \\    return p + n.*;
        \\}
        },
    }, "start", 42);
}

test "a generic call returns a qualified record slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const l = @import("re_l.zig");
        \\var store: [2]l.Config.Module = undefined;
        \\fn collect(src: anytype, path: ?[]const u8) ![]const l.Config.Module {
        \\    if (src.n == 0) return error.Empty;
        \\    store[0] = .{ .name = "zx", .path = path orelse "none" };
        \\    store[1] = .{ .name = "ab", .path = src.name };
        \\    return store[0..src.n];
        \\}
        \\fn plain(src: anytype) []const l.Config.Module {
        \\    return store[0..src.n];
        \\}
        \\export fn start() u8 {
        \\    if (collect(.{ .n = @as(usize, 0), .name = "q" }, null)) |_| return 1 else |_| {}
        \\    const got = blk: {
        \\        defer store[1].name = "abc";
        \\        break :blk collect(.{ .n = @as(usize, 2), .name = "wxyz" }, "abcde") catch return 2;
        \\    };
        \\    return @intCast(got[0].path.len * 4 + got[1].path.len * 3 + got[1].name.len + got.len + plain(.{ .n = @as(usize, 1) }).len * 5);
        \\}
        },
        .{ .path = "re_l.zig", .bytes =
        \\pub const Config = struct {
        \\    pub const Module = struct { name: []const u8, path: []const u8 };
        \\};
        },
    }, "start", 42);
}

test "a fallible call returns an optional slice of imported unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const l = @import("rg_l.zig");
        \\fn actions(room: []l.Action.Result, items: []const l.Action.Item, n: u32) error{Bad}!?[]const l.Action.Result {
        \\    if (n == 0) return error.Bad;
        \\    if (n == 1) return null;
        \\    const result: []l.Action.Result = room[0..items.len];
        \\    for (items, result) |item, *out| out.* = .{ .action = item };
        \\    return result;
        \\}
        \\fn dispatch(room: []l.Action.Result, items: []const l.Action.Item, n: u32) error{Bad}!?[]const l.Action.Result {
        \\    return switch (n) {
        \\        9 => null,
        \\        else => try actions(room, items, n),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var room: [2]l.Action.Result = undefined;
        \\    const items = [_]l.Action.Item{ .{ .title = "wxyz", .kind = .fix }, .{ .title = "ab", .kind = .{ .custom = "q" } } };
        \\    if (dispatch(&room, &items, 0)) |_| return 1 else |_| {}
        \\    if ((dispatch(&room, &items, 1) catch return 2) != null) return 3;
        \\    if ((dispatch(&room, &items, 9) catch return 4) != null) return 5;
        \\    const got = (dispatch(&room, &items, 2) catch return 6) orelse return 7;
        \\    return switch (got[1]) {
        \\        .command => 8,
        \\        .action => |a| switch (a.kind) {
        \\            .fix => 9,
        \\            .custom => |c| @as(u8, @intCast(c.len + a.title.len * 10 + got.len * 9 + 3)),
        \\        },
        \\    };
        \\}
        },
        .{ .path = "rg_l.zig", .bytes =
        \\pub const Action = struct {
        \\    pub const Kind = union(enum) { fix, custom: []const u8 };
        \\    pub const Result = union(enum) { command: u32, action: Item };
        \\    pub const Item = struct { title: []const u8, kind: Kind };
        \\};
        },
    }, "start", 42);
}

test "type switches select slices of qualified records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Config = @import("rh_l.zig");
        \\fn size(comptime T: type, value: T) error{Bad}!usize {
        \\    const val = switch (@typeInfo(T)) {
        \\        .optional => if (value) |v| v else return 1,
        \\        else => value,
        \\    };
        \\    switch (@TypeOf(val)) {
        \\        []const []const u8 => return val[0].len * 5,
        \\        []const Config.Module => {
        \\            var n: usize = 0;
        \\            for (val) |m| n += m.name.len + m.path.len * 2;
        \\            return n;
        \\        },
        \\        []const u8 => return val.len,
        \\        else => return val,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const c: Config = .{ .name = "abcd", .modules = &.{ .{ .name = "x", .path = "yz" }, .{ .name = "pqr", .path = "" } }, .n = 20 };
        \\    var n: usize = 0;
        \\    inline for (@typeInfo(Config).@"struct".field_names, @typeInfo(Config).@"struct".field_types) |name, T|
        \\        n += size(T, @field(c, name)) catch return 1;
        \\    const words = [_][]const u8{"ab"};
        \\    n += size([]const []const u8, &words) catch return 2;
        \\    return @intCast(n);
        \\}
        },
        .{ .path = "rh_l.zig", .bytes =
        \\pub const Module = struct { name: []const u8, path: []const u8 };
        \\name: ?[]const u8 = null,
        \\modules: []const Module = &.{},
        \\n: u32 = 0,
        },
    }, "start", 42);
}

test "a union method alias selects a factory specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try helpers.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const types = @import("al_types.zig");
        \\fn read(comptime T: type, n: u32) error{Bad}!T {
        \\    if (@typeInfo(T) == .@"union" and @hasDecl(T, "parse")) return T.parse(n);
        \\    return error.Bad;
        \\}
        \\fn fill(comptime T: type, n: u32) error{Bad}!T {
        \\    var r: T = undefined;
        \\    inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |name, F| {
        \\        @field(r, name) = try read(F, if (name.len == 1) n else 5);
        \\    }
        \\    return r;
        \\}
        \\const Pair = struct { a: types.Token, other: types.Token };
        \\export fn start() u8 {
        \\    if (fill(Pair, 0)) |_| return 1 else |_| {}
        \\    const p = fill(Pair, 36) catch return 2;
        \\    return @intCast(p.a.integer + p.other.text.len);
        \\}
        },
        .{ .path = "al_types.zig", .bytes =
        \\const lib = @import("al_lib.zig");
        \\pub const Token = union(enum) {
        \\    integer: u32,
        \\    text: []const u8,
        \\    pub const parse = lib.Parser(@This()).parse;
        \\};
        },
        .{ .path = "al_lib.zig", .bytes =
        \\pub fn Parser(comptime T: type) type {
        \\    return struct {
        \\        pub fn parse(n: u32) error{Bad}!T {
        \\            if (n == 0) return error.Bad;
        \\            return if (n > 9) .{ .integer = n } else .{ .text = "abcdef" };
        \\        }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "an imported extern variable keeps its declaration through edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const l = @import("lib.zig");
        \\export var ev: u64 = 0x200000001;
        \\fn pick(b: bool) *l.S {
        \\    return switch (b) {
        \\        true => &l.ev,
        \\        false => &l.other,
        \\    };
        \\}
        \\export var other: u64 = 0x700000006;
        \\export fn start() u32 {
        \\    return pick(true).b * 10 + pick(false).b;
        \\}
    };
    const vars = "pub extern var ev: S; pub extern var other: S;";
    const lib = "pub const S = extern struct { a: u32, b: u32 }; ";
    try helpers.checkFiles(&s, &.{ root, .{ .path = "lib.zig", .bytes = lib ++ vars } }, "start", 27);
    try helpers.checkFiles(&s, &.{ root, .{ .path = "lib.zig", .bytes = "pub const S = extern struct { b: u32, a: u32 }; " ++ vars } }, "start", 16);
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ root, .{ .path = "lib.zig", .bytes = lib ++ "pub extern const ev: S; pub extern var other: S;" } }, "start"));
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ root, .{ .path = "lib.zig", .bytes = lib ++ "pub extern var ev: T; pub extern var other: S; const T = extern struct { a: u64 };" } }, "start"));
    try helpers.checkFiles(&s, &.{ root, .{ .path = "lib.zig", .bytes = lib ++ vars } }, "start", 27);
}

test "a zeroed C record default stays addressable beside a local replacement" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const std = @import("std");
        \\const Type = extern struct { size: usize, elements: [*c][*c]Type };
        \\const Cif = extern struct { n: c_uint, args: [*c][*c]Type, rtype: [*c]Type, sum: usize };
        \\const Raw = extern struct { n: c_uint, sum: usize };
        \\const Box = struct { cif: Cif = std.mem.zeroes(Cif), k: u32 };
        \\var boxed: Box = .{ .k = 2 };
        \\fn get(b: bool) ?*Box { return if (b) &boxed else null; }
        \\fn fill(p: *Cif, n: usize) void { p.n = 5; p.sum = n; }
        \\fn read(p: *const Cif) usize { return p.sum + p.n; }
        \\fn run(k: u32) usize {
        \\    const box = get(k != 9) orelse return 100;
        \\    var use = &box.cif;
        \\    var local: Cif = undefined;
        \\    if (k > box.k) {
        \\        fill(&local, k);
        \\        use = &local;
        \\    }
        \\    use.sum += 1;
        \\    return read(use);
        \\}
        \\export fn start() usize {
        \\    const fresh: Box = .{ .k = 3 };
        \\    return run(1) * 1000 + run(5) * 10 + boxed.cif.sum + fresh.cif.sum + fresh.cif.n;
        \\}
    };
    // The default is recognized by name, as for arrays; its body never runs.
    const std_file: Session.Source = .{ .path = "std:std.zig", .bytes = "pub const mem = struct { pub fn zeroes(comptime T: type) T { return undefined; } };" };
    try helpers.checkFiles(&s, &.{ root, std_file }, "start", 1111);
    const bad = try gpa.dupeSentinel(u8, root.bytes, 0);
    defer gpa.free(bad);
    const call = "zeroes(";
    @memcpy(bad[std.mem.find(u8, bad, call).? + call.len ..][0..3], "Raw");
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ .{ .path = "root.zig", .bytes = bad }, std_file }, "start"));
}
