const std = @import("std");
const testing = std.testing;

const elf_relocatable = @import("elf_relocatable");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "singleton globals track the factory argument and reject different specializations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Counter(comptime initial: u8) type {
        \\    return struct {
        \\        n: u8,
        \\        pub const init: @This() = .{ .n = initial };
        \\    };
        \\}
        \\const A = Counter(30);
        \\const B = Counter(11);
        \\var a = A.init;
        \\export fn start() u8 { a.n += 1; return a.n + b.n; }
        \\
    ;
    try tests.checkSource(&s, head ++ "var b: B = B.init;", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "var b: B = A.init;", "start"));
    try tests.checkSource(&s, head ++ "var b: A = A.init;", "start", 61);
}

test "a global record slice aliases its named backing array across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const View = struct { bytes: []u8 };
        \\var view: View = .{ .bytes = &backing };
        \\export fn start() u8 {
        \\    view.bytes[1] = 39;
        \\    return backing[1] + @as(u8, @intCast(view.bytes.len));
        \\}
    ;
    try tests.checkSource(&s, source ++ "\nvar backing: [3]u8 = undefined;", "start", 42);
    try tests.checkSource(&s, source ++ "\nvar backing: [8]u8 = undefined;", "start", 47);
}

test "returning an optional global copies its payload before deferred clearing" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\threadlocal var last: ?R = null;
        \\fn take() ?R { defer last = null; return last; }
        \\export fn start() u8 {
        \\    last = .{ .n = 42 };
        \\    const r = take() orelse return 1;
        \\    if (take() != null) return 2;
        \\    last = .{ .n = 9 };
        \\    return r.n;
        \\}
    , "start", 42);
}

test "an imported integer splat shares mutable storage with its defining file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]u8{ 3, 0 }) |initial| {
        const table = try testing.allocator.printSentinel(
            \\const size: usize = 8;
            \\pub var counts: [size]u64 = @splat({d});
            \\pub fn bump() void {{ counts[7] +%= 36; }}
        , .{initial}, 0);
        defer testing.allocator.free(table);
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes =
            \\const m = @import("table.zig");
            \\export fn start() u8 { m.bump(); return @intCast(m.counts[7] + m.counts[0]); }
            },
            .{ .path = "table.zig", .bytes = table },
        }, "start", 36 + 2 * initial);
    }
}

test "a labeled loop search runs block defers on both match and exhaustion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var n: u8 = 0;
        \\fn add(x: u8) void { n += x; }
        \\fn pick(flag: bool, xs: []const u8) !u8 {
        \\    const x: u8 = if (flag) blk: {
        \\        defer add(2);
        \\        break :blk xs[0];
        \\    } else blk: {
        \\        defer add(3);
        \\        for (xs) |v| { if (v == 17) break :blk v; }
        \\        return error.Bad;
        \\    };
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    const a = pick(true, "\x11") catch return 1;
        \\    const b = pick(false, "\x11") catch return 2;
        \\    if (n != 5) return 3;
        \\    _ = pick(false, "") catch 0;
        \\    return a + b + n;
        \\}
    , "start", 42);
}

test "sibling array elements use the imported factory constructor and independent storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "api.zig", .bytes =
        \\pub fn Cell(comptime T: type) type {
        \\    return struct {
        \\        value: T,
        \\        pub fn init(v: T) @This() { return .{ .value = v }; }
        \\    };
        \\}
        },
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Rows = struct {
        \\    var cells: [2]api.Cell(i32) = .{ .init(12), .init(17) };
        \\    fn sum() i32 {
        \\        cells[1].value += 1;
        \\        var n: i32 = 0;
        \\        for (&cells) |*g| n = 2 * n + g.value;
        \\        return n;
        \\    }
        \\};
        \\export fn start() u8 { return @intCast(Rows.sum()); }
        },
    }, "start", 42);
}

test "a mutable global uses the integer type exported by another file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "api.zig", .bytes = "pub const Handle = i32;" },
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\var fd: api.Handle = -1;
        \\fn pair() error{Bad}![2]api.Handle { return .{ 12, 42 }; }
        \\fn run() !void {
        \\    if (fd != -1) return error.Bad;
        \\    const fds = try pair();
        \\    fd = fds[1];
        \\}
        \\export fn start() u8 { run() catch return 1; return @intCast(fd); }
        },
    }, "start", 42);
    try tests.checkFiles(&s, &.{
        .{ .path = "api.zig", .bytes = "pub const Handle = i32;" },
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const win = @import("builtin").os.tag == .windows;
        \\const Outer = struct {
        \\    const Id = if (win) u8 else api.Handle;
        \\    var current: Id = -1;
        \\    fn run() u8 {
        \\        if (current != -1) return 1;
        \\        current = 42;
        \\        return @intCast(current);
        \\    }
        \\};
        \\export fn start() u8 { return Outer.run(); }
        },
    }, "start", 42);
}

test "a global record slice selects an empty array or a concatenation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Item = struct { n: u8 };
        \\const items: []const Item = if (empty) &[_]Item{} else &[_]Item{.{ .n = 40 }} ++ &[_]Item{.{ .n = 3 }};
        \\export fn start() u8 { var sum: u8 = 0; for (items) |item| sum += item.n; return sum; }
    ;
    try tests.checkSource(&s, "const empty = false;" ++ body, "start", 43);
    try tests.checkSource(&s, "const empty = true;" ++ body, "start", 0);
}

test "a pointer to a file struct defers imported field layout for method dispatch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "num.zig", .bytes = "pub const N = u8;" },
        .{ .path = "single.zig", .bytes =
        \\const S = @This();
        \\n: @import("num.zig").N,
        \\var instance: S = .{ .n = 42 };
        \\pub const global: *S = &instance;
        \\pub fn get(self: *S) u8 { return self.n; }
        },
        .{ .path = "root.zig", .bytes =
        \\export fn start() u8 { return @import("single.zig").global.get(); }
        },
    }, "start", 42);
}

test "a global constructor uses an imported projection of a factory array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "items.zig", .bytes =
        \\pub const Item = struct { n: u8 };
        \\fn entries(comptime n: u8) type {
        \\    return struct {
        \\        const list: [1]Item = blk: {
        \\            var result: [1]Item = undefined;
        \\            result[0] = .{ .n = n };
        \\            break :blk result;
        \\        };
        \\        pub const val: *const [1]Item = &list;
        \\    };
        \\}
        \\pub const items = entries(40).val;
        \\pub const typed: []const Item = entries(3).val;
        },
        .{ .path = "root.zig", .bytes =
        \\const Item = @import("items.zig").Item;
        \\const Row = struct { list: []const Item };
        \\fn wrap(list: []const Item) Row { return .{ .list = list }; }
        \\const all: []const Row = &.{wrap(@import("items.zig").items), wrap(@import("items.zig").typed)};
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    for (all) |r| { for (r.list) |x| n += x.n; }
        \\    return n;
        \\}
        },
    }, "start", 43);
}

test "global record rows evaluate constructors in conditional fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const Row = struct { name: []const u8, item: Item };
        \\fn make(n: u8) Item { return .{ .n = n }; }
        \\const enabled = false;
        \\const rows: []const Row = &.{.{ .name = "abc", .item = if (enabled) make(3) else make(40) }};
        \\export fn start() u8 {
        \\    var sum: u8 = 0;
        \\    for (rows) |r| sum += r.item.n + @as(u8, @intCast(r.name.len));
        \\    return sum;
        \\}
    , "start", 43);
}

test "a global constructor returns empty and nonempty comptime union slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Param = union(enum) { a, b };
        \\const Entry = struct { list: []const Param, n: usize };
        \\fn make(comptime types: []const Param) Entry { return .{ .list = types, .n = types.len }; }
        \\const head: []const Entry = &.{make(&.{.b, .a}), make(&[_]Param{.a})};
        \\const all: []const Entry = head ++ &[_]Entry{make(&[_]Param{})};
        \\export fn start() u8 {
        \\    var sum: u8 = 0;
        \\    for (all) |entry| {
        \\        sum += @intCast(entry.n);
        \\        for (entry.list) |param| sum += switch (param) { .a => @as(u8, 1), .b => @as(u8, 40) };
        \\    }
        \\    return sum;
        \\}
    , "start", 45);
}

test "global rows keep different function captures in the same wrapper" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn first() u8 { return 1; }
        \\fn second() u8 { return 8; }
        \\const Row = struct { f: *const fn() u8 };
        \\fn make(comptime impl: anytype) Row {
        \\    const n: u8 = 17;
        \\    const Storage = struct { pub const offset: u8 = n; };
        \\    return .{ .f = struct {
        \\        fn call() u8 { return impl() + Storage.offset; }
        \\    }.call };
        \\}
        \\const rows: []const Row = &.{make(first), make(second)};
        \\export fn start() u8 {
        \\    var sum: u8 = 0;
        \\    for (rows) |row| sum += row.f();
        \\    return sum;
        \\}
    , "start", 43);
}

test "a global record slice retains a local constant tagged union array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Param = union(enum) { a, b };
        \\const Fn = *const fn() u8;
        \\fn answer() u8 { return 1; }
        \\const Row = struct { params: []const Param, f: Fn };
        \\fn make(comptime n: usize) Row {
        \\    const Storage = struct {
        \\        const specs: [n]Param = blk: {
        \\            var result: [n]Param = undefined;
        \\            for (0..n) |i| result[i] = .b;
        \\            break :blk result;
        \\        };
        \\    };
        \\    return .{ .params = &Storage.specs, .f = answer };
        \\}
        \\const all: []const Row = &.{make(0), make(1)};
        \\export fn start() u8 {
        \\    var sum: u8 = 40;
        \\    for (all) |row| {
        \\        for (row.params) |param| sum += switch (param) { .a => @as(u8, 40), .b => @as(u8, 3) };
        \\    }
        \\    return sum;
        \\}
    , "start", 43);
}

test "factory array aliases keep distinct callbacks through concatenation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "types.zig", .bytes = "pub const Item = struct { name: []const u8, f: *const fn() u8 };" },
        .{ .path = "root.zig", .bytes =
        \\const types = @import("types.zig");
        \\const Item = types.Item;
        \\const A = struct { pub fn foo() u8 { return 40; } };
        \\const B = struct { pub fn foo() u8 { return 11; } };
        \\fn entries(comptime T: type) type {
        \\    const names = @typeInfo(T).@"struct".decl_names;
        \\    const count = names.len;
        \\    return struct {
        \\        const list: [count]types.Item = blk: {
        \\            var result: [count]types.Item = undefined;
        \\            for (names, 0..) |name, i| {
        \\                const f = @field(T, name);
        \\                result[i] = .{ .name = name, .f = f };
        \\            }
        \\            break :blk result;
        \\        };
        \\        pub const val: *const [count]types.Item = &list;
        \\    };
        \\}
        \\const items: []const Item = entries(A).val ++ entries(B).val;
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    for (items) |item| { n += item.f(); n += @intCast(item.name.len); }
        \\    return n;
        \\}
        },
    }, "start", 57);
}

test "a global record slice concatenates callback and string relocations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { name: []const u8, f: *const fn() u8 };
        \\fn first() u8 { return 10; }
        \\fn second() u8 { return 30; }
        \\const items: []const Item = &[_]Item{.{ .name = "hi", .f = first }} ++ &[_]Item{.{ .name = "x", .f = second }};
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    for (items) |item| { n += item.f(); n += @intCast(item.name.len); }
        \\    return n;
        \\}
    , "start", 43);
}

test "a global record slice freezes empty and populated record rows" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn answer() u8 { return 41; }
        \\const Item = struct { f: *const fn() u8 };
        \\const Group = struct {
        \\    rows: []const []const Item,
        \\    fn init(rows: []const []const Item) Group { return .{ .rows = rows }; }
        \\};
        \\const groups: []const Group = &.{ Group.init(&.{ &.{.{ .f = answer }}, &.{} }) };
        \\export fn start() u8 {
        \\    var sum: u8 = 0;
        \\    for (groups) |group| {
        \\        sum += @intCast(group.rows.len);
        \\        for (group.rows) |row| { for (row) |item| sum += item.f(); }
        \\    }
        \\    return sum;
        \\}
    , "start", 43);
}

test "a global record slice freezes constructor results and their string pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Group = struct {
        \\    name: []const u8,
        \\    fn init(name: []const u8) Group { return .{ .name = name }; }
        \\};
        \\const groups: []const Group = &.{ Group.init("A"), Group.init("bc") };
        \\export fn start() u8 {
        \\    var n: u8 = @intCast(groups.len);
        \\    for (groups) |g| n += g.name[0];
        \\    return n;
        \\}
    , "start", 165);
}

test "a global optional record slice table distinguishes an empty view from null" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Spec = struct { value: u32 };
        \\var all: []const []const Spec = &.{};
        \\var cache: ?[]const []const Spec = null;
        \\export fn start() u8 {
        \\    if (cache != null) return 1;
        \\    cache = all;
        \\    if (cache) |table| { all = table; return @intCast(43 + all.len); }
        \\    return 2;
        \\}
    , "start", 43);
}

test "a qualified file record resolves its singleton in the defining file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\var state: lib.State = .initial;
        \\export fn start() u8 { state.n += 5; return state.n; }
        },
        .{ .path = "lib.zig", .bytes = "pub const State = @import(\"state.zig\");" },
        .{ .path = "state.zig", .bytes = "n: u8, pub const initial: @This() = .{ .n = 37 };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "n: u8, pub const initial: @This() = .{ .n = 9 };";
    try tests.checkFiles(&s, &files, "start", 14);
    files[2].bytes = "n: u8, const initial: @This() = .{ .n = 9 };";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
}

test "inferred globals copy record members with their own factory captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Counter(comptime initial: u8) type {
        \\    return struct {
        \\        n: u8,
        \\        pub const init: @This() = .{ .n = initial };
        \\    };
        \\}
        \\const A = Counter(30);
        \\const B = Counter(11);
        \\var a = A.init;
        \\var b = B.init;
        \\export fn start() u8 { a.n += 1; return a.n + b.n; }
    , "start", 42);
}

test "assign a payload-free variant through a global record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = union(enum) { off, on, value: u32 };
        \\const State = struct { mode: Mode };
        \\var state: State = .{ .mode = .off };
        \\export fn start() u8 {
        \\    state.mode = .on;
        \\    return if (state.mode == .on) 42 else 1;
        \\}
    , "start", 42);
}

test "memset writes the declared enum tag into a global array field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct {
        \\    const Parent = enum(u8) { unused = 254, none = 255, _ };
        \\};
        \\const State = struct { parents: [3]Node.Parent };
        \\var state: State = undefined;
        \\export fn start() u8 {
        \\    @memset(&state.parents, .unused);
        \\    return if (state.parents[2] == .unused) 42 else 1;
        \\}
    , "start", 42);
}

test "a sibling boolean selects the width of a factory field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Counter(comptime on: bool) type {
        \\    return struct {
        \\        const enabled = on;
        \\        const Index = if (enabled) u8 else u16;
        \\        index: Index,
        \\        pub const init: @This() = .{ .index = 41 };
        \\    };
        \\}
        \\const Narrow = Counter(true);
        \\const Wide = Counter(false);
        \\var narrow = Narrow.init;
        \\var wide = Wide.init;
        \\export fn start() u8 {
        \\    wide.index += 256;
        \\    if (wide.index != 297) return 1;
        \\    narrow.index += 1;
        \\    return narrow.index;
        \\}
    , "start", 42);
}

test "a factory singleton stores slice descriptors in a dependent array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Notes(comptime n: usize) type {
        \\    return struct {
        \\        rows: [n][]const u8,
        \\        pub const init: @This() = .{ .rows = undefined };
        \\    };
        \\}
        \\const Table = Notes(3);
        \\var table = Table.init;
        \\export fn start() u8 {
        \\    table.rows[2] = "*";
        \\    return table.rows[2][0];
        \\}
    , "start", 42);
}

test "an inferred constructor default computes both words of a wide field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const D = struct {
        \\    ns: i96,
        \\    pub fn from(x: i64) D { return .{ .ns = @as(i96, x) * 0x10000000000000003 }; }
        \\};
        \\const Options = struct { duration: D = .from(21) };
        \\fn get(opts: Options) u8 {
        \\    return if (opts.duration.ns == 0x15000000000000003f) 42 else 1;
        \\}
        \\export fn start() u8 { return get(.{}); }
    , "start", 42);
}

test "a record field default calls a constructor in a nested namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = extern struct {
        \\    bits: u64,
        \\    pub const new = struct { pub inline fn nil() Value { return .{ .bits = 43 }; } };
        \\};
        \\const Fiber = struct { result: Value = Value.new.nil(), tag: u8 };
        \\export fn start() u8 {
        \\    const f: Fiber = .{ .tag = 1 };
        \\    return @intCast(f.result.bits);
        \\}
    , "start", 43);
}

test "a threadlocal record defaults its array to undefined" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Buffer = struct { len: u32 = 2, data: [4]u32 = undefined };
        \\threadlocal var buf: Buffer = .{};
        \\export fn start() u8 {
        \\    buf.data[1] = 40;
        \\    return @intCast(buf.data[1] + buf.len);
        \\}
    , "start", 42);
}

test "a global field default copies a qualified record constant" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const State = struct { n: u32 = 2, item: lib.Item = lib.initial };
        \\var state: State = .{};
        \\export fn start() u32 { return state.n + state.item.value; }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Item = struct { value: u32 };
        \\pub const initial: Item = .{ .value = 40 };
        },
    }, "start", 42);
}

test "a file-level string slice passes both descriptors to a runtime call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const names: []const []const u8 = &.{ "a", "x*" };
        \\fn read(xs: []const []const u8) u8 {
        \\    if (xs.len != 2 or xs[0].len != 1 or xs[1].len != 2) return 0;
        \\    return xs[1][1];
        \\}
        \\export fn start() u8 { return read(names); }
    , "start", 42);
}

test "a record slice literal mixes inline and file-level records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Header = struct { name: []const u8, value: []const u8 };
        \\const Options = struct { headers: []const Header };
        \\const fixed: Header = .{ .name = "cache", .value = "!" };
        \\fn read(o: Options) u8 {
        \\    return o.headers[0].value[0] + o.headers[1].value[0] + @as(u8, @intCast(o.headers[1].name.len));
        \\}
        \\export fn start() u8 {
        \\    return read(.{ .headers = &.{ .{ .name = "other", .value = "\x04" }, fixed } });
        \\}
    , "start", 42);
}

test "a conditional threadlocal record evaluates only the selected constructor" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct {
        \\    n: u8,
        \\    fn init(n: u8) R { return .{ .n = n }; }
        \\};
        \\threadlocal var r: R = if (true) .init(41) else @compileError("wrong arm");
        \\export fn start() u8 { r.n += 1; return r.n; }
    , "start", 42);
}

test "a global factory singleton uses a queried void member default" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Counter(comptime enabled: bool) type {
        \\    return struct {
        \\        const initial = if (enabled) @as(u32, 7) else {};
        \\        count: @TypeOf(initial) = initial,
        \\        marker: u8 = 42,
        \\        pub const init: @This() = .{};
        \\    };
        \\}
        \\var state: Counter(false) = .init;
        \\export fn start() u8 { return state.marker; }
    , "start", 42);
}

test "a frozen conditional void default occupies no storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const disabled = false;
        \\const T = struct {
        \\    m: if (disabled) u8 else void = if (disabled) 2 else {},
        \\    n: u8,
        \\    pub const initial: T = init: {
        \\        const n: u8 = 42;
        \\        break :init .{ .n = n };
        \\    };
        \\};
        \\export fn start() u8 { const t: T = .initial; return t.n; }
    , "start", 42);
}

test "a frozen nested view relocates the named array even at an empty interior range" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const data = [_]u8{ 11, 39, 13, 8 };
        \\const View = struct { bytes: []const u8 };
        \\const T = struct {
        \\    view: View,
        \\    pub const initial: T = init: {
        \\        const buf: []const u8 = &data;
        \\        break :init .{ .view = .{ .bytes = buf[1..
    ;
    const tail =
        \\] } };
        \\    };
        \\};
        \\export fn start() u8 {
        \\    const t: T = .initial;
        \\    if (@intFromPtr(t.view.bytes.ptr) != @intFromPtr(&data[1])) return 1;
        \\    return 39 + @as(u8, @intCast(t.view.bytes.len));
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "1" ++ tail, "start", 39);
}

test "a frozen default keeps undefined subrecords distinct from pointer values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Child = @import("child.zig");
        \\const T = struct {
        \\    child: Child = .{ .ctx = undefined, .a = Child.number(), .b = 3 },
        \\    n: u8,
        \\    pub const initial: T = init: {
        \\        const n: u8 = 1;
        \\        break :init .{ .n = n };
        \\    };
        \\};
        \\export fn start() u8 { const t: T = .initial; return t.child.a + t.child.b; }
        },
        .{ .path = "child.zig", .bytes =
        \\a: u8,
        \\b: u8,
        \\ctx: Context,
        \\pub const Context = struct { userdata: ?*anyopaque, vtable: *const u8 };
        \\pub fn number() u8 { return 39; }
        },
    }, "start", 42);
}

test "a frozen error default has no live payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { a: u8, b: usize };
        \\const T = struct {
        \\    item: error{Bad}!Item = error.Bad,
        \\    n: u8,
        \\    pub const initial: T = init: {
        \\        const n: u8 = 42;
        \\        break :init .{ .n = n };
        \\    };
        \\};
        \\export fn start() u8 { const t: T = .initial; return t.n; }
    , "start", 42);
}

test "a frozen empty pointer slice retains its readable null sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Block = struct { slice: [:null]const ?[*:0]const u8 };
        \\const T = struct {
        \\    block: Block,
        \\    pub const initial: T = init: {
        \\        const b: Block = .{ .slice = &.{} };
        \\        break :init .{ .block = b };
        \\    };
        \\};
        \\export fn start() u8 {
        \\    const t: T = .initial;
        \\    return if (t.block.slice.len == 0 and t.block.slice[0] == null) 42 else 0;
        \\}
    , "start", 42);
}

test "resetting an extern wrapper initializes an optional opaque context" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Group = struct {
        \\    token: lib.Value(?*anyopaque),
        \\    state: usize,
        \\    pub const init: Group = .{ .token = .init(null), .state = 42 };
        \\};
        \\const Server = struct { group: Group };
        \\fn reset(s: *Server) void { s.group = .init; }
        \\export fn start() usize { var s: Server = undefined; reset(&s); return s.group.state; }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Value(comptime T: type) type {
        \\    return extern struct { raw: T, pub fn init(n: T) @This() { return .{ .raw = n }; } };
        \\}
        },
    }, "start", 42);
}

test "a frozen extern wrapper can hold an absent captured pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Node = struct { n: u8 };
        \\const T = struct {
        \\    head: lib.Value(?*Node),
        \\    n: u8,
        \\    pub const initial: T = init: {
        \\        const n: u8 = 42;
        \\        break :init .{ .head = .init(null), .n = n };
        \\    };
        \\};
        \\export fn start() u8 { const t: T = .initial; return t.n; }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Value(comptime T: type) type {
        \\    return extern struct { raw: T, pub fn init(n: T) @This() { return .{ .raw = n }; } };
        \\}
        },
    }, "start", 42);
}

test "a frozen undefined record does not require an active extern union member" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct {
        \\    const Handler = *const fn() callconv(.c) void;
        \\    handler: extern union { one: ?Handler, two: ?Handler },
        \\    flags: usize,
        \\};
        \\const T = struct {
        \\    old: S,
        \\    n: u8,
        \\    pub const initial: T = init: {
        \\        const n: u8 = 42;
        \\        break :init .{ .old = undefined, .n = n };
        \\    };
        \\};
        \\export fn start() u8 { const t: T = .initial; return t.n; }
    , "start", 42);
}

test "a contextual record constant evaluates its labeled block in declaration scope" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = struct {
        \\    n: u8,
        \\    pub const initial: T = init: {
        \\        const n: u8 = if (false) 1 else 41;
        \\        break :init .{ .n = n };
        \\    };
        \\};
        \\export fn start() u8 {
        \\    var t: T = .initial;
        \\    t.n += 1;
        \\    return t.n;
        \\}
    , "start", 42);
}

test "a file alias to an imported container array follows edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Data = @import("a.zig").Data;
        \\const order = Data.order;
        \\fn get(i: usize) u8 { return @intCast(order[i]); }
        \\export fn start() u8 { return get(1); }
        },
        .{ .path = "a.zig", .bytes = "pub const Data = struct { pub const order = [_]u32{ 12, 42, 6 }; };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Data = struct { pub const order = [_]u32{ 12, 17, 6 }; };";
    try tests.checkFiles(&s, &files, "start", 17);
}

test "comptime array loops read evaluated record fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Limits = struct { fn top() u8 { return 41; } };
        \\const Item = struct { n: u8 };
        \\const items = [2]Item{ .{ .n = Limits.top() }, .{ .n = 1 } };
        \\const sums = blk: {
        \\    var arr: [2]u8 = undefined;
        \\    for (items, 0..) |item, i| arr[i] = item.n + 1;
        \\    break :blk arr;
        \\};
        \\fn read(i: usize) u8 { return sums[i]; }
        \\export fn start() u8 { return read(0); }
    , "start", 42);
}

test "global record array fields evaluate namespace calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Limits = struct { fn top() u8 { return 255; } };
        \\const Item = struct { n: u8 };
        \\const items = [2]Item{ .{ .n = Limits.top() }, .{ .n = Limits.top() / 3 + 128 } };
        \\fn read(i: usize) u8 { return items[i].n; }
        \\export fn start() u8 { return read(0) - read(1); }
    , "start", 42);
}

test "small slice copies after a large inline expansion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    // The runtime function exceeds the interpreter's scratch capacity.
    testing.allocator.free(try s.compile(
        \\const U = union(enum) { n: u8, b: bool };
        \\const Tagged = struct { value: U };
        \\fn make() Tagged { return .{ .value = .{ .n = 1 } }; }
        \\const Pair = struct { a: []const u8 = "a", b: []const u8 = "b" };
        \\const Four = struct { x: Pair = .{}, y: Pair = .{} };
        \\const R = struct { buf: [80]u8, tail: []const u8, x: Four = .{}, y: Four = .{}, z: Four = .{} };
        \\fn check(input: *const R) u8 {
        \\    var n: u8 = 0;
        \\    inline for (0..950) |_| {
        \\        var r = input.*;
        \\        r.buf[1] = n;
        \\        n +%= r.buf[1] +% r.tail[0];
        \\    }
        \\    const t = comptime make();
        \\    return n +% t.value.n;
        \\}
        \\export fn start() u8 { return check(&.{ .buf = undefined, .tail = "x" }); }
    , "start"));
}

test "an undefined pointer default leaves adjacent fields intact" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Meta = struct { a: usize };
        \\const S = struct { field: *Meta = undefined, n: u8 = 42 };
        \\export fn start() u8 { const x: S = .{}; return x.n; }
    , "start", 42);
}

test "undefined context in a nested default does not replace the supplied record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = struct { ptr: *anyopaque, n: u8 };
        \\const Outer = struct { child: State = .{ .ptr = undefined, .n = 1 } };
        \\fn wrap(x: State) Outer { return .{ .child = x }; }
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    return wrap(.{ .ptr = &n, .n = 42 }).child.n;
        \\}
    , "start", 42);
}

test "a nested record overrides the default pointer to a file constant" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Box = struct { n: u8 };
        \\const one = Box{ .n = 1 };
        \\const Handle = struct { ptr: *const Box };
        \\const Envelope = struct { handle: Handle = .{ .ptr = &one } };
        \\fn wrap(h: Handle) Envelope { return .{ .handle = h }; }
        \\export fn start() u8 {
        \\    const initial: Envelope = .{};
        \\    if (initial.handle.ptr.n != 1) return 0;
        \\    const b = Box{ .n = 42 };
        \\    const result = wrap(.{ .ptr = &b });
        \\    return result.handle.ptr.n;
        \\}
    , "start", 42);
}

test "undefined callback leaves the neighboring table entry callable" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Table = struct { unused: *const fn () void, apply: *const fn (u8) u8 };
        \\fn inc(x: u8) u8 { return x + 1; }
        \\const table = Table{ .unused = undefined, .apply = inc };
        \\const Handle = struct { v: *const Table };
        \\fn get() Handle { return .{ .v = &table }; }
        \\export fn start() u8 { const h = get(); return h.v.apply(41); }
    , "start", 42);
}

test "method returns a pointer to a file callback table" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Table = struct { apply: *const fn (u8) u8 };
        \\fn inc(x: u8) u8 { return x + 1; }
        \\const table = Table{ .apply = inc };
        \\const Handle = struct { v: *const Table };
        \\const S = struct {
        \\    fn get() Handle { return .{ .v = &table }; }
        \\};
        \\export fn start() u8 { const h = S.get(); return h.v.apply(41); }
    , "start", 42);
}

test "mutable copies of a file record constant are independent" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Self = @This();
        \\const State = enum { idle, ready };
        \\state: State,
        \\count: u64,
        \\const init: Self = .{ .state = .ready, .count = 17 };
        \\export fn start() u8 {
        \\    var a = init;
        \\    var b = init;
        \\    a.state = .idle;
        \\    b.count = 25;
        \\    if (a.count != 17 or b.state != .ready) return 1;
        \\    if (a.state != .idle or b.count != 25) return 2;
        \\    a = init;
        \\    if (a.state != .ready or a.count != 17 or b.count != 25) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a reexported pointer to a private global is a method receiver" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("lib.zig").api;
        \\export fn start() u8 { _ = api.ptr.bump(); return api.again(); }
        },
        .{ .path = "lib.zig", .bytes = "pub const api = @import(\"api.zig\");" },
        .{ .path = "api.zig", .bytes =
        \\const Item = struct {
        \\    n: u8,
        \\    pub fn bump(self: *Item) u8 { self.n += 1; return self.n; }
        \\};
        \\var item: Item = .{ .n = 41 };
        \\pub const ptr: *Item = &item;
        \\pub fn again() u8 { return ptr.bump(); }
        },
    }, "start", 43);
}

test "a static pointer can borrow a record with an imported field type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() u8 { return api.ptr.set(42); }
        },
        .{ .path = "api.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Item = struct {
        \\    cell: lib.Cell,
        \\    pub fn set(self: *Item, n: u8) u8 { self.cell.n = n; return self.cell.n; }
        \\};
        \\var item: Item = undefined;
        \\pub const ptr: *Item = &item;
        },
        .{ .path = "lib.zig", .bytes = "pub const Cell = struct { n: u8 };" },
    }, "start", 42);
}

test "a contextual block preserves the offset and identity of a nested global view" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const View = struct { bytes: []u8 };
        \\const Store = struct { pad: u32, buf: [4]u8 };
        \\var store: Store = .{ .pad = 11, .buf = undefined };
        \\const T = struct {
        \\    view: View,
        \\    pub const initial: T = init: {
        \\        const buf: []u8 = &store.buf;
        \\        break :init .{ .view = .{ .bytes = buf[1..] } };
        \\    };
        \\};
        \\export fn start() u8 {
        \\    const t: T = .initial;
        \\    t.view.bytes[1] = 39;
        \\    return store.buf[2] + @as(u8, @intCast(t.view.bytes.len));
        \\}
    , "start", 42);
}

test "a nested constructor preserves a mutable slice of its enclosing global" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const View = struct { bytes: []u8 };
        \\const Writer = struct {
        \\    view: View,
        \\    fn init(buf: []u8, offset: usize) Writer { return .{ .view = .{ .bytes = buf[offset..] } }; }
        \\};
        \\const Stream = struct { buf: [4]u8, writer: Writer };
        \\var stream: Stream = .{ .buf = undefined, .writer = .init(&stream.buf, 1) };
        \\export fn start() u8 {
        \\    stream.writer.view.bytes[1] = 39;
        \\    return stream.buf[2] + @as(u8, @intCast(stream.writer.view.bytes.len));
        \\}
    , "start", 42);
}

test "a nested global field calls a constructor with multiple arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct {
        \\    a: u8, b: u8,
        \\    fn init(a: u8, b: u8) Pair { return .{ .a = a, .b = b }; }
        \\};
        \\const State = struct { prefix: u32, pair: Pair };
        \\var state: State = .{ .prefix = 9, .pair = .init(17, 25) };
        \\export fn start() u8 {
        \\    if (state.prefix != 9 or state.pair.a != 17) return 1;
        \\    return state.pair.a + state.pair.b;
        \\}
    , "start", 42);
}

test "an inferred constant from an imported constructor passes by value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const pair = lib.Pair.init(17, 25);
        \\fn sum(p: lib.Pair) u8 { return p.a + p.b; }
        \\export fn start() u8 { return sum(pair); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Pair = struct {
        \\    a: u8, b: u8,
        \\    pub fn init(a: u8, b: u8) Pair { return .{ .a = a, .b = b }; }
        \\};
        },
    }, "start", 42);
}

test "a typed constant calls a factory constructor with a nested union type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Data = struct { const Item = union(enum) { skip, number: u32 }; };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        value: usize,
        \\        pub fn init(n: usize) @This() { return .{ .value = n + @sizeOf(T) }; }
        \\    };
        \\}
        \\const item: Box(Data.Item) = .init(34);
        \\export fn start() u8 { const x = item; return @intCast(x.value); }
    , "start", 42);
}

test "a factory constructor passes a comptime array of captured unions to a generic slice parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { skip, number: u32 };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        value: u32,
        \\        fn fill(n: anytype, slots: []T) void { slots[1] = .{ .number = n }; }
        \\        pub inline fn init() @This() {
        \\            comptime {
        \\                var slots: [2]T = undefined;
        \\                fill(@as(u32, 42), &slots);
        \\                return .{ .value = slots[1].number };
        \\            }
        \\        }
        \\    };
        \\}
        \\const box: Box(Item) = .init();
        \\export fn start() u8 { const x = box; return @intCast(x.value); }
    , "start", 42);
}

test "a generic swap snapshots nested tagged union elements through pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Data = struct { const Item = union(enum) { skip, use: []const u8 }; };
        \\fn swap(comptime T: type, a: *T, b: *T) void {
        \\    const tmp = a.*;
        \\    a.* = b.*;
        \\    b.* = tmp;
        \\}
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        value: usize,
        \\        const Context = struct {
        \\            slots: []T,
        \\            fn exchange(ctx: @This()) void { swap(Element, &ctx.slots[0], &ctx.slots[1]); }
        \\        };
        \\        pub inline fn init() @This() {
        \\            comptime {
        \\                var slots: [2]T = undefined;
        \\                slots[0] = .{ .use = "x" };
        \\                slots[1] = .{ .use = "hello" };
        \\                const ctx = Context{ .slots = &slots };
        \\                ctx.exchange();
        \\                return .{ .value = slots[0].use.len * 10 + slots[1].use.len };
        \\            }
        \\        }
        \\    };
        \\}
        \\const box: Box(Data.Item) = .init();
        \\export fn start() u8 { const x = box; return @intCast(x.value); }
    ;
    try tests.checkSource(&s, "const Element = Data.Item;\n" ++ source, "start", 51);
    try testing.expectError(error.TypeMismatch, s.compile("const Element = union(enum) { skip, use: []const u8 };\n" ++ source, "start"));
}

test "a factory many pointer accepts a snapshot of its nested tagged elements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Data = struct { const Item = union(enum) { skip, use: []const u8 }; };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        value: usize,
        \\        const Context = struct { slots: [*]const T };
        \\        pub inline fn init() @This() {
        \\            comptime {
        \\                var slots: [2]T = undefined;
        \\                slots[1] = .{ .use = "hello" };
        \\                const saved = slots;
        \\                const ctx = Context{ .slots = &saved };
        \\                return .{ .value = ctx.slots[1].use.len };
        \\            }
        \\        }
        \\    };
        \\}
        \\const box: Box(Data.Item) = .init();
        \\export fn start() u8 { const x = box; return @intCast(x.value); }
    , "start", 5);
}

test "a comptime copy of a tagged array preserves byte slices across mutation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { skip, use: []const u8 };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        value: usize,
        \\        pub inline fn init() @This() {
        \\            comptime {
        \\                var slots: [2]T = undefined;
        \\                slots[1] = .{ .use = "forty" };
        \\                const saved = slots;
        \\                slots[1] = .{ .use = "x" };
        \\                return .{ .value = saved[1].use.len };
        \\            }
        \\        }
        \\    };
        \\}
        \\const box: Box(Item) = .init();
        \\export fn start() u8 { const x = box; return @intCast(x.value); }
    , "start", 5);
}

test "a factory slice field and a generic parameter share a nested union payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Data = struct { const Item = union(enum) { skip, use: []const u8 }; };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        value: usize,
        \\        const Context = struct { slots: []T };
        \\        fn size(n: anytype, slots: []T) usize {
        \\            const ctx = Context{ .slots = slots };
        \\            return ctx.slots.len + n;
        \\        }
        \\        pub inline fn init() @This() {
        \\            comptime {
        \\                var slots: [2]T = undefined;
        \\                return .{ .value = size(@as(usize, 40), &slots) };
        \\            }
        \\        }
        \\    };
        \\}
        \\const box: Box(Data.Item) = .init();
        \\export fn start() u8 { const x = box; return @intCast(x.value); }
    , "start", 42);
}

test "a captured slice of local unions keeps its array payload stride" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn View(comptime T: type) type {
        \\    return struct { items: []const T };
        \\}
        \\fn read(comptime T: type, items: []const T) u8 {
        \\    const view = View(T){ .items = items };
        \\    return switch (view.items[1]) { .bytes => |a| a[2], .other => 0 };
        \\}
        \\export fn start() u8 {
        \\    const U = union(enum) { bytes: [3]u8, other };
        \\    return read(U, &.{ .other, .{ .bytes = .{ 11, 22, 42 } } });
        \\}
    , "start", 42);
}

test "a factory pointer default resolves the union captured by its nested record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { skip, number: u32 };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        entries: *const Entries = &initial,
        \\        const Entries = struct { values: [*]const T, len: u32 };
        \\        const empty = [0]T{};
        \\        const initial = Entries{ .values = &empty, .len = 0 };
        \\        pub fn init() @This() { return .{}; }
        \\        pub fn size(self: @This()) u32 { return self.entries.len; }
        \\    };
        \\}
        \\const box: Box(Item) = .init();
        \\export fn start() u8 { return @intCast(box.size()); }
    , "start", 0);
}

test "a typed constant calls a constructor on a factory alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Pair = lib.Make(2, 3);
        \\const initial: Pair = Pair.init(7);
        \\export fn start() u8 {
        \\    const p = initial;
        \\    return p.a + p.b;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Make(comptime x: usize, comptime y: usize) type {
        \\    return struct {
        \\        a: u8, b: u8,
        \\        pub fn init(n: u8) @This() { return .{ .a = n * x, .b = n * (y + 1) }; }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "pointer capture of an optional factory field on a global" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const E = error{Failed};
        \\const Self = @This();
        \\worker: ?api.Job(E!void),
        \\marker: u8,
        \\var state: Self = .{ .worker = null, .marker = 42 };
        \\export fn start() u8 {
        \\    if (state.worker) |*worker| {
        \\        worker.cancel() catch return 1;
        \\        return 2;
        \\    }
        \\    return state.marker;
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\const Handle = opaque {};
        \\pub fn Job(Result: type) type {
        \\    return struct {
        \\        handle: ?*Handle,
        \\        result: Result,
        \\        pub fn cancel(self: *@This()) Result { return self.result; }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "record arrays distinguish omitted, null and present optional integers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Row = struct { tag: u16, n: ?u8 = null };
        \\const rows = [_]Row{ .{ .tag = 3 }, .{ .tag = 4, .n = null }, .{ .tag = 5, .n = 0 }, .{ .tag = 6, .n =
    ;
    const tail =
        \\ } };
        \\export fn start() u8 {
        \\    if (rows[0].n != null or rows[1].n != null) return 1;
        \\    if (rows[2].n.? != 0 or rows[3].tag != 6) return 2;
        \\    return rows[3].n.?;
        \\}
    ;
    try tests.checkSource(&s, head ++ "42" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "true" ++ tail, "start"));
}

test "a named record freezes a returned array of optional records without reading null payloads" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Pair = extern struct { a: i32, b: i32 };
        \\fn build(a: i32, b: i32) [3]?Pair {
        \\    const d = Pair{ .a = a, .b = b };
        \\    return .{ d, null, d };
        \\}
        \\const Item = struct { row: [3]?Pair };
        \\pub const item = Item{ .row = build(-7 * 3,
    ;
    const tail =
        \\) };
        \\const items = [_]*const Item{ &item };
        \\fn get(i: usize) ?*const Item { if (i < items.len) return items[i]; return null; }
        \\export fn start() u8 {
        \\    const v = get(0).?;
        \\    if (v.row[2].?.a != -21 or v.row[1] != null) return 1;
        \\    var n: i32 = 0;
        \\    for (v.row) |x| {
        \\        if (x) |q| n += q.b - q.a else n *= 2;
        \\    }
        \\    return @intCast(n);
        \\}
    ;
    try tests.checkSource(&s, head ++ "21" ++ tail, "start", 126);
    try tests.checkSource(&s, head ++ "4" ++ tail, "start", 75);
}

test "named record pointers freeze strings and canonical empty slices across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Kind = enum(u8) { small, large };
        \\const Item = struct { name: []const u8, kind: Kind, size: f64, ids: []const u32 = &.{} };
        \\pub const item = Item{ .name =
    ;
    const tail =
        \\, .kind = .small, .size = 42 };
        \\const items = [_]*const Item{ &item };
        \\fn get(i: usize) ?*const Item { if (i < items.len) return items[i]; return null; }
        \\export fn start() u8 {
        \\    const v = get(0).?;
        \\    if (v.size != 42 or v.kind != .small or v.name.len != 4 or v.ids.len != 0) return 1;
        \\    return v.name[1];
        \\}
    ;
    try tests.checkSource(&s, head ++ " \"bike\"" ++ tail, "start", 'i');
    try tests.checkSource(&s, head ++ " \"boat\"" ++ tail, "start", 'o');
}

test "null splats initialize independent optional record globals with stable payload addresses" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Item = struct { n: u32 };
        \\const Other = struct { n: u32 };
        \\const count = 3;
        \\var slots: [count]?Item =
    ;
    const tail =
        \\;
        \\fn get(i: usize) ?*const Item {
        \\    if (slots[i]) |*p| return p;
        \\    return null;
        \\}
        \\export fn start() u8 {
        \\    if (get(1) != null) return 1;
        \\    slots[1] = .{ .n = 17 };
        \\    const p = get(1).?;
        \\    slots[1] = .{ .n = 42 };
        \\    if (p.n != 42 or get(0) != null or get(2) != null) return 2;
        \\    slots[1] = null;
        \\    if (get(1) != null) return 3;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, head ++ " @as([count]?Item, @splat(null))" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ " @splat(null)" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " @as([2]?Item, @splat(null))" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " @as([3]?Other, @splat(null))" ++ tail, "start"));
}

test "global arrays of constant record pointers follow target edits and check identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Item = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\const a = Item{ .n = 10 };
        \\const b =
    ;
    const tail =
        \\ };
        \\const items = [_]*const Item{ &a, &b };
        \\fn get(id: u32) ?*const Item {
        \\    if (id == 0) return null;
        \\    if (id <= items.len) return items[id - 1];
        \\    return null;
        \\}
        \\export fn start() u8 {
        \\    if (get(0) != null or get(3) != null or get(1).?.n != 10) return 1;
        \\    return get(2).?.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ " Item{ .n = 32" ++ tail, "start", 32);
    try tests.checkSource(&s, head ++ " Item{ .n = 51" ++ tail, "start", 51);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " Other{ .n = 51" ++ tail, "start"));
}

test "record arrays relocate optional record pointers in their declaring namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Model = struct { id: u8 };
        \\const Other = struct { id: u8 };
        \\const Catalog = struct {
        \\    const one: Model = .{ .id = 17 };
        \\    const two: Model = .{ .id = 42 };
        \\    const wrong: Other = .{ .id = 42 };
        \\};
        \\const Lookup = struct {
        \\    const C = Catalog;
        \\    const Row = struct { a: ?*const Model = null, b: ?*const Model = null };
        \\    const rows = [_]Row{ Row{}, Row{ .a = &C.one, .b = null }, Row{ .b = &C.
    ;
    const tail =
        \\ } };
        \\    fn get(n: usize, second: bool) ?*const Model {
        \\        for (&rows, 0..) |row, i| if (i == n) return if (second) row.b else row.a;
        \\        return null;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    if (Lookup.get(0, false) != null or Lookup.get(1, true) != null) return 1;
        \\    if (Lookup.get(1, false) != &Catalog.one) return 2;
        \\    return Lookup.get(2, true).?.id;
        \\}
    ;
    try tests.checkSource(&s, head ++ "two" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "one" ++ tail, "start", 17);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "wrong" ++ tail, "start"));
}

test "namespace integers in static arrays follow edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const tail =
        \\; };
        \\const items = [_]u8{ 3, Codes.k, 5 };
        \\export fn start() u8 { return items[0] + items[1] * items[2]; }
    ;
    try tests.checkSource(&s, "const Codes = struct { const k = 7" ++ tail, "start", 38);
    try tests.checkSource(&s, "const Codes = struct { const k = 13" ++ tail, "start", 68);
}

test "tuple captures record with slice and const array pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const View = struct {
        \\    bytes: []const u8,
        \\    digits: *const [3]u8,
        \\    const first = "abc";
        \\    const second = "XYZ";
        \\};
        \\fn view(bytes: []const u8, pick: enum { a, b }) View {
        \\    return .{ .bytes = bytes, .digits = switch (pick) {
        \\        .a => View.first,
        \\        .b => View.second,
        \\    } };
        \\}
        \\fn read(args: anytype) u8 { return args[0].digits[args[0].bytes[1]]; }
        \\export fn start() u8 {
        \\    return read(.{view("\x00\x02", .a)}) - read(.{view("\x02\x01", .b)});
        \\}
    , "start", 'c' - 'Y');
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const View = struct { digits: *const [3]u8 };
        \\fn view() View { return .{ .digits = "abcd" }; }
        \\export fn start() u8 { return view().digits[0]; }
    , "start"));
}

test "a global inferred constructor takes its backing value and options across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const State = struct {
        \\    n: u8,
        \\    const Options = struct { extra: u8 = 11 };
        \\    fn init(backing: u8, options: Options) State {
        \\        return .{ .n = backing + options.extra };
        \\    }
        \\};
        \\export fn start() u8 { return state.n; }
        \\var state: State = .init(31,
    ;
    try tests.checkSource(&s, source ++ ".{});", "start", 42);
    try tests.checkSource(&s, source ++ ".{ .extra = 6 });", "start", 37);
}

test "a global constructor freezes each field of a padded record array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const State = struct {
        \\    const Cell = struct { _: void align(64) = {}, x: u8, y: usize };
        \\    cells: [3]Cell,
        \\    fn init(n: u8) State {
        \\        return .{ .cells = @splat(.{ .x = n, .y = 11 }) };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    state.cells[1].x = 9;
        \\    return @intCast(state.cells[2].x + state.cells[0].y + state.cells[1].x);
        \\}
        \\var state: State = .init(22);
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "local namespace array loads snapshot the mutable storage across calls and edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn start() u8 { const S = struct { var pair: [2]u8 = ";
    const body =
        \\    fn put(x: u8) void { pair = [2]u8{ x, 7 }; }
        \\};
        \\const old = S.pair;
        \\S.put(11);
        \\return old[1] + S.pair[0]; }
    ;
    try tests.checkSource(&s, prefix ++ ".{ 3, 19 };" ++ body, "start", 30);
    try tests.checkSource(&s, prefix ++ ".{ 3, 31 };" ++ body, "start", 42);
}

test "global error union captures snapshot both arms across stores and edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\export fn start() u8 {
        \\    if (state) |n| {
        \\        state = error.Changed;
        \\        if (state) |_| return 1 else |e| {
        \\            state = 17;
        \\            if (e != error.Changed) return 2;
        \\        }
        \\        if (state) |m| return n + m else |_| return 3;
        \\    } else |e| {
        \\        if (e == error.Initial) return 41;
        \\        return 4;
        \\    }
        \\}
    ;
    try tests.checkSource(&s, "var state: anyerror!u8 = 25;" ++ body, "start", 42);
    try tests.checkSource(&s, "var state: anyerror!u8 = 26;" ++ body, "start", 43);
    try testing.expect(s.committed.?.reused > 0);
    try tests.checkSource(&s, "var state: anyerror!u8 = error.Initial;" ++ body, "start", 41);
    try testing.expectError(error.OutOfRange, s.begin("var state: anyerror!u8 = 256;" ++ body, "start"));
    try tests.checkSource(&s, "var state: anyerror!u8 = 0;" ++ body, "start", 17);
    try tests.checkSource(&s,
        \\var state: anyerror!u32 = 0x80000001;
        \\export fn start() u8 {
        \\    if (state) |n| {
        \\        if (n == 0x80000001) return 42;
        \\    } else |_| return 1;
        \\    return 2;
        \\}
    , "start", 42);
}

test "global pointer assignment takes the optional payload or the fallback" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\var first: i32 = 31;
        \\var other: i32 = 42;
        \\export fn start() u8 {
        \\    selected = get() orelse &other;
        \\    return @intCast(selected.*);
        \\}
    ;
    const some = "fn get() ?*i32 { return &first; }" ++ body;
    const slot = "var selected: *i32 = undefined;";
    try tests.checkSource(&s, slot ++ some, "start", 31);
    try testing.expectError(error.TypeMismatch, s.begin("var selected: *u32 = undefined;" ++ some, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(slot ++ "fn get() ?*const i32 { return &first; }" ++ body, "start"));
    try tests.checkSource(&s, slot ++ "fn get() ?*i32 { return null; }" ++ body, "start", 42);
}

fn beginObject(s: *Session, source: [:0]const u8) !void {
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(source));
}

test "export options diagnose the offending field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn f() callconv(.c) void {}\ncomptime { @export(&f, .{\n    .";
    const tail = " }); }";
    try testing.expectError(error.InvalidSymbol, beginObject(&s, head ++ "name = \"\"" ++ tail));
    try testing.expectEqualStrings("exported symbol name cannot be empty", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(6, s.diagnostic.?.location.column);
    try testing.expectError(error.TypeMismatch, s.beginFiles(&.{
        .{ .path = "root.zig", .bytes = head ++ "name = \"\", .linkage = @as(u16, 1)" ++ tail ++ " export fn start() u8 { return 0; }" },
        .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes = "pub const GlobalLinkage = enum(u1) { strong, weak };" },
    }, "start"));
    try testing.expectEqualStrings("expected type 'lang.GlobalLinkage', found 'u16'", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("enum declared here", s.diagnostic.?.notes[0].message);
    try testing.expectEqualStrings("std:lang.zig", s.diagnostic.?.notes[0].file.?);
    try beginObject(&s, head ++ "linkage = .strong, .name = \"g\"" ++ tail);
}

test "exported data checks the value type at the export site" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const inferred = "const E = enum { a, b };\n";
    const publish = "const x: E = .b;\ncomptime { @export(&x, .{ .name = \"g\" }); }";
    try testing.expectError(error.TypeMismatch, beginObject(&s, inferred ++ "comptime { @export(&E, .{ .name = \"g\" }); }"));
    try testing.expectEqualStrings("unable to export type 'type'", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.TypeMismatch, beginObject(&s, inferred ++ publish));
    try testing.expectEqualStrings("unable to export type 'root.E'", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(3, s.diagnostic.?.location.line);
    try testing.expectEqualStrings("integer tag type of enum is inferred", s.diagnostic.?.notes[0].message);
    try testing.expectEqual(1, s.diagnostic.?.notes[2].location.line);
    try testing.expectError(error.TypeMismatch, beginObject(&s, "pub export var x: u3 = 2;"));
    try testing.expectEqualStrings("unable to export type 'u3'", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(5, s.diagnostic.?.location.column);
    try beginObject(&s, "const E = enum(u8) { a, b };\n" ++ publish);
}

test "extern data checks only demanded declarations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const use = "\nexport fn f() void { _ = x; }";
    try testing.expectError(error.TypeMismatch, beginObject(&s, "extern var x: i7;" ++ use));
    try testing.expectEqualStrings("extern variable cannot have type 'i7'", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(15, s.diagnostic.?.location.column);
    try testing.expectError(error.TypeMismatch, beginObject(&s, "const E = enum { a, b }; extern var x: E;" ++ use));
    try testing.expectEqual(2, s.diagnostic.?.notes.len);
    try testing.expectError(error.TypeMismatch, beginObject(&s, "const T = void; extern var x: T;" ++ use));
    try testing.expectEqualStrings("extern variable cannot have type 'void'", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.UnsupportedUnionType, beginObject(&s, "const S = extern struct { bad: u7 }; extern var x: S;" ++ use));
    try testing.expectEqualStrings("extern structs cannot contain fields of type 'u7'", s.diagnostic.?.reason.lowering);
    try beginObject(&s, "extern var bad: i7; extern var x: i8;" ++ use);
}

test "extern fields need a layout only when the pointee is loaded" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const S = extern struct { field: ?[*c]u8 };\nexport fn f(p: *S) void { _ = p";
    try testing.expectError(error.UnsupportedUnionType, beginObject(&s, head ++ ".*; }"));
    try testing.expectEqualStrings("extern structs cannot contain fields of type '?[*c]u8'", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.UnsupportedUnionType, beginObject(&s, "const E = enum(noreturn) {}; const S = extern struct { x: E }; export fn f() usize { return @sizeOf(S); }"));
    try testing.expectEqualStrings("enum tag type 'noreturn' is not extern compatible", s.diagnostic.?.notes[0].message);
    try beginObject(&s, head ++ "; }");
}

test "file exports give aliases the same enum storage and C entry" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const provider =
        \\pub const E = enum(c_int) { a = -13, b = 513 };
        \\export var cell: E = .b;
        \\export const fixed: E = .a;
        \\export fn give() E { return .b; }
        \\comptime {
        \\    @export(&cell, .{ .name = "first" });
        \\    @export(&cell, .{ .name = "second" });
        \\    @export(&fixed, .{ .name = "other" });
        \\    @export(&give, .{ .name = "fetch" });
        \\}
    ;
    const caller =
        \\const E = @import("provider.zig").E;
        \\extern var first: E;
        \\extern var second: E;
        \\extern const other: E;
        \\extern fn give() E;
        \\extern fn fetch() E;
        \\export fn probe() u8 {
        \\    var p: *const E = &first;
        \\    if (p != &second or second != .b) return 1;
        \\    p = &other;
        \\    if (p == &first or p.* != .a) return 2;
        \\    var f: *const fn () callconv(.c) E = &give;
        \\    if (f != &fetch) return 3;
        \\    f = &fetch;
        \\    return if (f() == .b) 73 else 4;
        \\}
    ;
    const image = try s.compileFiles(&.{ .{ .path = "root.zig", .bytes = caller }, .{ .path = "provider.zig", .bytes = provider } }, "probe");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 73 });
    const twin =
        \\const A = enum(c_int) { a };
        \\const B = enum(c_int) { a };
        \\extern var item: B;
        \\extern fn get() B;
    ;
    try testing.expectError(error.TypeMismatch, s.begin(twin ++ "export fn probe() u8 { var p: *const A = &item; p = &item; return @intFromEnum(p.*); }", "probe"));
    try testing.expectError(error.TypeMismatch, s.begin(twin ++ "export fn probe() u8 { var f: *const fn () callconv(.c) A = &get; f = &get; return @intFromEnum(f()); }", "probe"));
}

test "an opaque extern borrows the exported variable's live address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\var storage: u32 = 13;
        \\extern var handle: opaque {};
        \\export fn probe() u32 {
        \\    @export(&storage, .{ .name = "handle" });
        \\    storage = 83;
        \\    return @as(*align(1) u32, @ptrCast(&handle)).*;
        \\}
    ;
    const image = try s.compile(source, "probe");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 83 });
}

test "namespace exports keep the enum tag, nested declaration and extern reads distinct" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\export fn probe() u8 {
        \\    const S = struct {
        \\        const E = enum(c_int) { a = 3, b = 19 };
        \\        const e: E = .b;
        \\        const x: u32 = 77;
        \\        const Inner = struct { const x: u32 = 0x11223344; };
        \\        comptime { @export(&e, .{ .name = "tag" }); }
        \\        comptime { @export(&Inner.x, .{ .name = "number", .linkage = .strong }); }
        \\    };
        \\    const local: u8 = 41;
        \\    @export(&local, .{ .name = "last" });
        \\    const Ext = struct { extern const number: u32; extern const tag: c_int; extern const last: u8; };
        \\    if (S.e != .b or Ext.tag != 19 or Ext.number != S.Inner.x) return 0;
        \\    if (&S.Inner.x == &Ext.number) return 1;
        \\    return Ext.last;
        \\}
    ;
    const image = try s.compile(source, "probe");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 41 });
}

test "typed constructors initialize independent globals and recheck nested types after edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var other: Box = Box.make();
        \\fn read() u8 { return box.item.n; }
        \\export fn start() u8 {
        \\    box.item.n = 21;
        \\    return other.item.n + read();
        \\}
        \\const Box = struct {
        \\    item: Item,
        \\    pub const Item = struct { n: u8 };
        \\    pub const Other = struct { n: u8 };
        \\    fn make() @This() { return Box{ .item =
    ;
    const tail = " }; } }; ";
    const cell = "var box: Box = Box.make();";
    try tests.checkSource(&s, prefix ++ " Item{ .n = 7 }" ++ tail ++ cell, "start", 28);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ " Other{ .n = 7 }" ++ tail ++ cell, "start"));
    try tests.checkSource(&s, prefix ++ " Item{ .n = 19 }" ++ tail ++ cell, "start", 40);
}

test "splat rows share a symbol across qualified and lexical access and recover after edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const S = struct {
        \\        pub const Row = struct { n: usize, flag: u8 };
        \\        pub const Other = struct { n: usize, flag: u8 };
        \\        var rows: [3]Row = @splat(.{ .n =
    ;
    const middle = ", .flag = 2 }); fn write() void { rows[1] = ";
    const tail =
        \\{ .n = 91, .flag = 15 }; }
        \\    };
        \\    S.write();
        \\    if (S.rows[1].n != 91 or S.rows[2].flag != 2) return 0;
        \\    return @as(u8, @intCast(S.rows[0].n)) + S.rows[1].flag;
        \\}
    ;
    try tests.checkSource(&s, head ++ " 9" ++ middle ++ "Row" ++ tail, "start", 24);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " 9" ++ middle ++ "Other" ++ tail, "start"));
    try tests.checkSource(&s, head ++ " 41" ++ middle ++ "Row" ++ tail, "start", 56);
}

test "an inferred global address reads the live slice descriptor across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Item = struct { name: []const u8 };
        \\const alias = &item;
        \\export fn start() u8 {
        \\    const old = alias.name[1];
        \\    alias.name = "B";
        \\    return old + alias.name[0];
        \\}
    ;
    try tests.checkSource(&s, "var item = Item{ .name = \"za\" };" ++ body, "start", 'a' + 'B');
    try tests.checkSource(&s, "var item = Item{ .name = \"zc\" };" ++ body, "start", 'c' + 'B');
}

test "a constant pointer follows a writable global slice field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Foo = struct { name: []const u8 };
        \\var contents = Foo{ .name = "a" };
        \\const ref = &contents;
        \\export fn start() u8 {
        \\    const before = ref.name[0];
        \\    ref.name = "dog";
        \\    return ref.name[2] - before;
        \\}
    , "start", 6);
}

test "an optional slice field accepts and forwards only matching record borrows" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Entry = struct { code: usize, mark: usize };
        \\const Other = struct { code: usize, mark: usize };
        \\const State = struct { cache: ?[]Entry };
        \\const Raw = struct { cache: []Entry };
        \\fn read(items: []const
    ;
    const replace = ") usize { return items[1].mark; } fn replace(s: *State, entries: []";
    const tail =
        \\    if (s.cache) |cache| return read(cache);
        \\    return 1;
        \\}
        \\export fn start() usize {
        \\    var entries = [_]Entry{ .{ .code = 7, .mark = 3 }, .{ .code = 9, .mark = 39 } };
        \\    var raw = Raw{ .cache = entries[0..0] };
        \\    const n = replace(@ptrCast(&raw), &entries);
        \\    return n + raw.cache.len;
        \\}
    ;
    const store = "Entry) usize { s.cache = entries;" ++ tail;
    const prefix = head ++ " Entry" ++ replace;
    try tests.checkSource(&s, prefix ++ store, "start", 41);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " Other" ++ replace ++ store, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const " ++ store, "start"));
    const local =
        \\Entry) usize {
        \\    var tmp = [_]Entry{ .{ .code = entries.len, .mark = 3 }, .{ .code = 0, .mark = 9 } };
        \\    s.cache = tmp[0..];
    ;
    const edited = prefix ++ local ++ tail;
    const image = try s.compile(edited, "start");
    defer testing.allocator.free(image);
    try tests.compareFresh(testing.allocator, edited, "start", image);
    try tests.checkSource(&s, prefix ++ store, "start", 41);
}

test "global vector loads snapshot both lanes across stores and initializer edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn swap() void { v = @Vector(2, f32){ v[1], v[0] }; }
        \\export fn start() u8 {
        \\    const old = v;
        \\    swap();
        \\    if (v[0] != 7.5 or old[1] != 7.5 or v[1] != old[0]) return 0;
        \\    return @intFromFloat(v[1]);
        \\}
    ;
    try tests.checkSource(&s, "var v = @Vector(2, f32){ 13.0, 7.5 };" ++ body, "start", 13);
    try tests.checkSource(&s, "var v = @Vector(2, f32){ 31.0, 7.5 };" ++ body, "start", 31);
    try testing.expect(s.committed.?.reused > 0);
    const cell = s.committed.?.data.get("root.zig:v").?;
    try testing.expectEqual(@sizeOf(@Vector(2, f32)), cell.bytes.len);
    try testing.expectEqual(@alignOf(@Vector(2, f32)), cell.alignment);
    try testing.expectError(error.ArrayLengthMismatch, s.begin("var v = @Vector(2, f32){ 31.0 };" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("var v: @Vector(3, f32) = .{ 1.0, 2.0, 3.0 };" ++ body, "start"));
}

test "an extern global dispatches through an assigned callback across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Ops = extern struct { bias: i32, run: *const fn (i32) callconv(.c) i32 };
        \\var ops: Ops = undefined;
        \\var ready = false;
        \\fn step(x: i32) callconv(.c) i32 { return x * 2; }
        \\fn read() i32 { if (ready) return ops.run(ops.bias); return 3; }
        \\export fn start() i32 {
        \\    const first = read();
        \\    ops = Ops{ .bias =
    ;
    const suffix =
        \\, .run = step };
        \\    ready = true;
        \\    return first + read() + ops.run(7);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "5" ++ suffix, "start", 27);
    try tests.checkSource(&s, prefix ++ "9" ++ suffix, "start", 35);
    try testing.expect(s.committed.?.reused > 0);
}

test "a nullable global callback keeps its signature across stores and loads" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\var op: ?*const fn (u8) u8 = null;
        \\fn run() u8 { return op.?(11); }
        \\export fn start() u8 { op = step; return run(); }
    ;
    try tests.checkSource(&s, source ++ "fn step(x: u8) u8 { return x + 7; }", "start", 18);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn step(_: u16) u8 { return 18; }", "start"));
}

test "a method loads an imported global through its sibling alias across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Impl = struct {
        \\    const lib = @import("lib.zig");
        \\    fn read() usize { return lib.desc.alignment; }
        \\};
        \\export fn start() usize { return Impl.read(); }
    ;
    const lib =
        \\const Desc = struct { size: usize, alignment: usize };
        \\pub var desc: Desc = .{ .size = 71, .alignment =
    ;
    inline for (.{ "8", "32" }, .{ 8, 32 }, 0..) |value, expected, revision| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "lib.zig", .bytes = lib ++ value ++ " };" },
        }, "start", expected);
        try testing.expectEqual(2 * revision, s.committed.?.reused);
    }
}

test "a qualified enum global selects a tag and accepts an optional fallback across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api = "pub const Level = enum(u8) { normal = 5, special = 37, other = 9 }; pub const flag = ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("level.zig");
        \\var level: lib.Level = if (lib.flag) .special else .other;
        \\fn set(n: ?lib.Level) void { level = n orelse level; }
        \\export fn start() u8 {
        \\    set(null);
        \\    const old = @backingInt(level);
        \\    set(.normal);
        \\    return old + @backingInt(level);
        \\}
        },
        .{ .path = "level.zig", .bytes = api ++ "true;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = api ++ "false;";
    try tests.checkFiles(&s, &files, "start", 14);
}

test "inferred enum globals keep their tag type and writable storage across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const state = @import("state.zig");
        \\export fn start() u16 {
        \\    const old = @intFromEnum(state.level);
        \\    state.level = .quiet;
        \\    return old + @intFromEnum(state.level);
        \\}
    ;
    const prefix = "const api = @import(\"api.zig\"); pub var level = api.log.Level.";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "state.zig", .bytes = prefix ++ "warn;" },
        .{ .path = "api.zig", .bytes = "pub const log = struct { pub const Level = enum(u16) { quiet = 3, warn = 513 }; };" },
    };
    try tests.checkFiles(&s, &files, "start", 516);
    files[1].bytes = prefix ++ "quiet;";
    try tests.checkFiles(&s, &files, "start", 6);
    files[2].bytes = "pub const log = struct { pub const Level = enum(u16) { quiet = 21, warn = 513 }; };";
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = prefix ++ "missing;";
    try testing.expectError(error.MissingMember, s.compileFiles(&files, "start"));
}

test "a mutable pointer starts at the selected array element across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\var items = [_]u32{ 3, 27 };
        \\export fn start() u32 {
        \\    items[0] += 1;
        \\    items[1] += 1;
        \\    const first = ptr.*;
        \\    ptr = &items[0];
        \\    ptr.* = 9;
        \\    return first + items[0];
        \\}
    ;
    inline for (.{ "1", "0" }, .{ 37, 13 }, 0..) |index, expected, revision| {
        try tests.checkSource(&s, "var ptr = &items[" ++ index ++ "];" ++ body, "start", expected);
        try testing.expectEqual(revision, s.committed.?.reused);
    }
    try testing.expectError(error.OutOfBounds, s.begin("var ptr = &items[2];" ++ body, "start"));
    try testing.expectError(error.UnsupportedExpression, s.begin("var i: usize = 1; var ptr = &items[i];" ++ body, "start"));
}

test "comptime sees the extent of an undefined sibling array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "1024", "17" }, .{ 1024, 17 }) |len, expected| {
        try tests.checkSource(&s,
            \\export fn start() usize {
            \\    const S = struct {
            \\        var bytes: [
        ++ len ++
            \\]u8 = undefined;
            \\        fn count() usize { return bytes.len; }
            \\    };
            \\    return comptime S.count();
            \\}
        , "start", expected);
        try testing.expectEqual(0, s.committed.?.data.count());
    }
}

test "a file-level struct method indexes its sibling constant array across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\, 19 };
        \\    fn sum() u64 {
        \\        var result: u64 = 0;
        \\        inline for (0..2) |i| result += table[i + 1];
        \\        return result;
        \\    }
        \\};
        \\export fn start() u64 { return S.sum(); }
    ;
    inline for (.{ "5", "12" }, .{ 24, 31 }) |value, expected| {
        try tests.checkSource(&s, "const S = struct { const table = [_]u64{ 71, " ++ value ++ body, "start", expected);
    }
}

test "runtime field addresses in a container constant array follow row edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn start() i32 {
        \\    const S = struct {
        \\        const Row = struct { x: i32, y: i32 };
        \\        const rows = [_]Row{ Row{ .x = 41, .y = 3 }, Row{ .x = 52, .y =
    ;
    const body =
        \\} };
        \\        fn read(i: usize) i32 {
        \\            const ptr = &rows[i].y;
    ;
    const end =
        \\            if (@intFromPtr(ptr) - @intFromPtr(&rows[0].x) != i * 8 + 4) return 0;
        \\            return ptr.*;
        \\        }
        \\    };
    ;
    inline for (.{ "7", "9" }, .{ 37, 39 }) |y, expected| {
        try tests.checkSource(&s, prefix ++ y ++ body ++ end ++ "return S.read(0) * 10 + S.read(1); }", "start", expected);
    }
    try tests.checkSource(&s, prefix ++ "9" ++ body ++ end ++ "return S.read(2); }", "start", error.OutOfBounds);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "9" ++ body ++ "ptr.* = 4;" ++ end ++ "return S.read(0); }", "start"));
}

test "a labeled constant block passes its record array by address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Other = struct { n: u32 };
        \\const Item = struct {
        \\    n: u32,
        \\    fn make(n: u32) [2]Item {
        \\        var a: [2]Item = undefined;
        \\        a[0] = .{ .n = 7 };
        \\        a[1] = .{ .n = n };
        \\        return a;
        \\    }
        \\    const table = init: {
        \\        @setEvalBranchQuota(2000);
        \\        break :init make(35);
        \\    };
        \\    fn read() u32 { return sum(&table); }
        \\};
        \\export fn start() u32 { return Item.read(); }
        \\fn sum(a: *const
    ;
    const body = ") u32 { return a[0].n + a[1].n; }";
    try tests.checkSource(&s, prefix ++ " [2]Item" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ " [3]Item" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ " [2]Other" ++ body, "start"));
}

test "a file array freezes a qualified call after the block's statements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct {
        \\    x: u8,
        \\    fn make(n: u8) [2]Row { return .{ .{ .x = 11 }, .{ .x = n } }; }
        \\};
        \\const rows = blk: {
        \\    var n: u8 = 30;
        \\    n += 1;
        \\    break :blk Row.make(n);
        \\};
        \\fn read(p: *const [2]Row) u8 { return p[0].x + p[1].x; }
        \\export fn start() u8 { return read(&rows); }
    , "start", 42);
}

test "constant record arrays track constructor edits and nominal element types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const P = struct { x: i32, y: i32 };
        \\const Q = struct { x: i32, y: i32 };
        \\const points = [_]P{ make(1, 2), .{ .y = 5, .x = 6 }, make(3, 4) };
        \\export fn start() u8 { return @intCast(points[0].y * 100 + points[1].y * 10 + points[2].x); }
        \\fn make(x: i32, y: i32)
    ;
    try tests.checkSource(&s, prefix ++ " P { return P{ .x = x, .y = y }; }", "start", 253);
    try tests.checkSource(&s, prefix ++ " P { return P{ .x = y, .y = x }; }", "start", 154);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ " Q { return Q{ .x = x, .y = y }; }", "start"));
}

test "constant record arrays retain slices of different sized call results" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct {
        \\    data: []const u8,
        \\    name: []const u8,
        \\    fn init(comptime text: []const u8, name: []const u8) Row {
        \\        return .{ .data = &pick(text), .name = name };
        \\    }
        \\};
        \\fn pick(comptime text: []const u8) [text.len / 2]u8 {
        \\    var result: [text.len / 2]u8 = undefined;
        \\    for (&result, 0..) |*b, i| b.* = text[i * 2 + 1];
        \\    return result;
        \\}
        \\const rows = [_]Row{ Row.init("abcd", "bd"), Row.init("uvwxyz", "vxz") };
        \\export fn start() u8 {
        \\    var total: u8 = 0;
        \\    for (rows) |row| {
        \\        if (row.data.len != row.name.len) return 1;
        \\        for (row.data, row.name) |a, b| if (a != b) return 2;
        \\        total += @intCast(row.data.len);
        \\    }
        \\    return total;
        \\}
    , "start", 5);
}

test "constant record arrays round negative float fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const V = struct { x: f32 }; const W = struct { x: f32 }; const vs = [_]V{ ";
    const body = " }; export fn start() u8 { return @intFromBool(vs[0].x == @as(f32, -0.6)); }";
    inline for (.{ "-0.6", "0.6" }, .{ 1, 0 }) |x, expected| {
        try tests.checkSource(&s, prefix ++ "V{ .x = " ++ x ++ " }" ++ body, "start", expected);
    }
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "W{ .x = 0.6 }" ++ body, "start"));
}

test "constant record constructors preserve inline float arrays" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = struct { data: [3]f32 };
        \\fn vec(x: f32) V { return V{ .data = [_]f32{ 0.0, 1.0, x } }; }
        \\const v = vec(2.0);
        \\export fn start() u8 { return @intFromBool(v.data[2] == 2.0); }
    , "start", 1);
}

test "global factory singletons encode implicit and explicit null many pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Entry = struct { key: T };
        \\        first: ?[*]Entry = null,
        \\        second: ?[*]Entry = null,
        \\        size: u32,
        \\        pub const empty: @This() = .{ .second = null, .size = 42 };
        \\    };
        \\}
        \\var table: Table(u8) = .empty;
        \\export fn start() u32 { return table.size; }
    , "start", 42);
    try testing.expectEqualSlices(u8, &@as([16]u8, @splat(0)), s.committed.?.data.get("root.zig:table").?.bytes[0..16]);
}

test "factory globals copy a named initializer into independent writable cells" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\var a: lib.Box(u16) = .init;
        \\var b: lib.Box(u16) = .init;
        \\export fn start() u16 { a.value += 4; return a.value + b.value; }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Box(comptime T: type) type {
        \\    return struct {
        \\        value: T,
        \\        pub const init: @This() = .{ .value = 19 };
        \\    };
        \\}
        },
    }, "start", 42);
}

test "a global factory method sees the configuration from its type annotation across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Config = struct { n: u8 = 17 };
        \\fn Box(comptime config: Config) type {
        \\    return struct {
        \\        value: u8,
        \\        bytes: [3]u8,
        \\        empty: void,
        \\        pub const init: @This() = .{ .value = 20, .bytes = undefined, .empty = {} };
        \\        pub fn get(self: *@This()) u8 {
        \\            self.bytes[2] = config.n;
        \\            return self.value + self.bytes[2];
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return box.get(); }
    ;
    try tests.checkSource(&s, source ++ "var box: Box(.{}) = .init;", "start", 37);
    try tests.checkSource(&s, source ++ "var box: Box(.{ .n = 22 }) = .init;", "start", 42);
}

test "inferred globals use the factory constructor and rebind its argument across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const factory =
        \\pub fn Box(comptime T: type) type {
        \\    return struct {
        \\        prefix: u8,
        \\        number: T,
        \\        const Self = @This();
        \\        pub fn make(n: T) Self { return .{ .number = n, .prefix = 3 }; }
        \\    };
        \\}
    ;
    const source =
        \\const lib = @import("lib.zig");
        \\export fn start() u16 { box.number += 2; return box.number + box.prefix; }
        \\var box = lib.Box(u16).make(
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source ++ "513);" },
        .{ .path = "lib.zig", .bytes = factory },
    };
    try tests.checkFiles(&s, &files, "start", 518);
    files[0].bytes = source ++ "65536);";
    try testing.expectError(error.OutOfRange, s.compileFiles(&files, "start"));
    files[0].bytes = source ++ "37);";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "an inferred factory global keeps its writable receiver across initializer edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Counter(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn init(value: T) Self { return .{ .raw = value }; }
        \\        pub inline fn add(self: *Self, n: T) T { return @atomicRmw(T, &self.raw, .Add, n, .seq_cst); }
        \\    };
        \\}
        \\export fn start() u8 { const old = counter.add(8); return old + counter.raw; }
        \\var counter = Counter(u8).init(
    ;
    try tests.checkSource(&s, source ++ "0);", "start", 8);
    try tests.checkSource(&s, source ++ "17);", "start", 42);
}

test "a typed local static resolves its inferred constructor on the factory result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const lib = @import("lib.zig");
        \\fn next() u8 {
        \\    const State = struct { var count: lib.Cell(u8) =
    ;
    const tail =
        \\; };
        \\    const old = State.count.read();
        \\    State.count.write(old + 2);
        \\    return old;
        \\}
        \\export fn start() u8 { return next() + next(); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ ".make(20)" ++ tail },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn make(n: T) Self { return .{ .raw = n }; }
        \\        pub inline fn read(self: *const Self) T { return @atomicLoad(T, &self.raw, .unordered); }
        \\        pub inline fn write(self: *Self, n: T) void { @atomicStore(T, &self.raw, n, .unordered); }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ ".make(256)" ++ tail;
    try testing.expectError(error.OutOfRange, s.compileFiles(&files, "start"));
    files[0].bytes = head ++ "lib.Cell(u16).make(1)" ++ tail;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[0].bytes = head ++ ".make(0)" ++ tail;
    try tests.checkFiles(&s, &files, "start", 2);
}

test "declared storage identity keeps a record initializer separate from its mutable copy" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "1", "7" }, .{ 13, 79 }) |x, expected| {
        const source =
            \\export fn start() u8 {
            \\    const S = struct {
            \\        x: i32, y: i32,
            \\        const c = @This(){ .x =
        ++ x ++
            \\, .y = 2 };
            \\        var v: @This() = c;
            \\    };
            \\    var p = &S.c;
            \\    if (p != &S.c or p == &S.v) return 0;
            \\    S.v.x += S.v.y;
            \\    if (p.x != S.c.x) return 0;
            \\    const before = p.x;
            \\    p = &S.v;
            \\    return @intCast(before * 10 + p.x);
            \\}
        ;
        try tests.checkSource(&s, source, "start", expected);
    }
}

test "declared storage identity follows string aliases across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "a", "other", "a" }, .{ 'i', 'k', 'i' }, 0..) |name, expected, revision| {
        try tests.checkSource(&s, "const b = " ++ name ++ ";" ++
            \\const a = "hi";
            \\const other = "ok";
            \\fn same(x: *const u8, y: *const u8) bool { return x == y; }
            \\fn read() u8 { return b[1]; }
            \\export fn start() u8 {
            \\    const equal = comptime &a[0] == &b[0];
            \\    if (same(&a[0], &b[0]) != equal) return 0;
            \\    if (equal != (read() == 'i')) return 0;
            \\    return read();
            \\}
        , "start", expected);
        if (revision != 0) try testing.expectEqual(2, s.committed.?.reused);
    }
}

test "declared storage identity specializes nested types by comptime string contents" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "link", "line" }, .{ 1, 0 }) |name, expected| {
        try tests.checkSource(&s, "const key = \"" ++ name ++ "\";" ++
            \\fn F(comptime text: []const u8) type {
            \\    return struct { pub const Node = struct { pub const name = text; }; };
            \\}
            \\export fn start() u8 {
            \\    if (comptime F(key).Node == F("link").Node) return 1;
            \\    return 0;
            \\}
        , "start", expected);
    }
}

test "direct imports share public mutable storage across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const a = @import("state.zig");
        \\const b = @import("./state.zig");
        \\export fn start() u8 {
        \\    a.x += 5;
        \\    return b.x;
        \\}
        },
        .{ .path = "state.zig", .bytes = "pub var x: u8 = 37;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "var x: u8 = 37;";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
    inline for (.{
        .{ "pub var x: u8 = 37;", false, 42, 1 },
        .{ "pub var x: u8 = 38;", false, 43, 1 },
        .{ "pub threadlocal var x: u8 = 38;", true, 43, 0 },
        .{ "pub threadlocal var x: u8 = 39;", true, 44, 1 },
        .{ "pub var x: u8 = 39;", false, 44, 0 },
    }) |case| {
        files[1].bytes = case[0];
        try tests.checkFiles(&s, &files, "start", case[2]);
        const snapshot = &s.committed.?;
        try testing.expectEqual(case[3], snapshot.reused);
        try testing.expectEqual(1, snapshot.data.count());
        try testing.expectEqual(case[1], snapshot.data.values()[0].is_tls);
    }
}

test "TLS class changes rebuild addresses, initializer changes only relink" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const reader = "export fn start() i32 { return x; }";
    inline for (.{
        .{ "var x: i32 = 7;", false, 7, 0 },
        .{ "threadlocal var x: i32 = 7;", true, 7, 0 },
        .{ "threadlocal var x: i32 = 9;", true, 9, 1 },
        .{ "var x: i32 = 9;", false, 9, 0 },
    }) |case| {
        try tests.checkSource(&s, case[0] ++ reader, "start", case[2]);
        const snapshot = &s.committed.?;
        try testing.expectEqual(case[3], snapshot.reused);
        try testing.expectEqual(case[1], snapshot.data.values()[0].is_tls);
        try testing.expectEqual(if (case[1]) .tpoff32 else .data, snapshot.units.values()[0].relocations[0].kind);
    }
}

test "a nullable TLS pointer follows a qualified cell across alias edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Api = @import("data.zig").Api;
        \\export fn start() u8 { return Api.read() * 3 + Api.other(); }
    ;
    const cells =
        \\const Left = struct { var x: u8 = 4; };
        \\const Right = struct { threadlocal var x: u8 = 9; };
        \\pub const Api = struct {
        \\    threadlocal var p: ?*u8 = null;
        \\    pub fn read() u8 {
        \\        p = &Selected.x;
        \\        const saved = p;
        \\        p = null;
        \\        return saved.?.*;
        \\    }
        \\    pub fn other() u8 { return Left.x; }
        \\};
    ;
    inline for (.{ "Left", "Right", "Left" }, .{ 16, 31, 16 }, .{ 0, 2, 2 }) |name, expected, reused| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "data.zig", .bytes = cells ++ "const Selected = " ++ name ++ ";" },
        }, "start", expected);
        try testing.expectEqual(reused, s.committed.?.reused);
    }
}

test "nested readers share lexical optional statics only within their own scope across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn invoke(T: type) u16 { return T.read(); }
        \\fn other() u16 {
        \\    const State = struct { var n: ?u16 = null; };
        \\    const Writer = struct { fn clear() void { State.n = 0; } };
        \\    Writer.clear();
        \\    return State.n.?;
        \\}
        \\export fn start() u8 {
        \\    const State = struct { var n: ?u16 = null; };
        \\    if (State.n != null) return 1;
        \\    State.n = seed;
        \\    if (other() != 0) return 2;
        \\    const result = invoke(struct { fn read() u16 { return State.n.?; } });
        \\    return @intCast(result - 256);
        \\}
    ;
    try tests.checkSource(&s, "const seed: u16 = 298;" ++ body, "start", 42);
    try tests.checkSource(&s, "const seed: u16 = 273;" ++ body, "start", 17);
}

test "a TLS optional integer distinguishes zero from null across calls and edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Cache = struct {
        \\    threadlocal var id: ?Id = null;
        \\    fn get(next: Id) Id {
        \\        return id orelse {
        \\            id = next;
        \\            return next;
        \\        };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    if (Cache.get(0) != 0) return 1;
        \\    if (Cache.get(9) != 0) return 2;
        \\    Cache.id = 0x8123;
        \\    if (Cache.get(7) != 0x8123) return 3;
        \\    Cache.id = null;
        \\    return @intCast(Cache.get(42));
        \\}
    ;
    inline for (.{ u32, u16, u64, u32 }) |Id| {
        try tests.checkSource(&s, "const Id = " ++ @typeName(Id) ++ ";" ++ body, "start", 42);
        const cell = s.committed.?.data.values()[0];
        try testing.expect(cell.is_tls);
        try testing.expectEqual(@sizeOf(?Id), cell.bss_size);
        try testing.expectEqual(@alignOf(?Id), cell.alignment);
    }
}

test "a captured TLS pointer still targets the original record after replacing the slot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct {
        \\    value: u8,
        \\    threadlocal var current: ?*Node = null;
        \\};
        \\var first = Node{ .value = 11 };
        \\var other = Node{ .value = 23 };
        \\fn change() void {
        \\    if (Node.current) |p| {
        \\        Node.current = &other;
        \\        p.value = 42;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    Node.current = &first;
        \\    change();
        \\    if (other.value != 23) return 1;
        \\    return first.value;
        \\}
    , "start", 42);
}

test "an orelse payload from an incoming TLS pointer can escape in a record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Node = struct {
        \\    value: u8,
        \\    threadlocal var current: ?*Node = null;
        \\};
        \\const Slot = struct { node: ?*Node };
        \\fn get() error{Missing}!Slot {
    ;
    const body =
        \\    const n = Node.current orelse return .{ .node = null };
        \\    return .{ .node = n };
        \\}
        \\var node = Node{ .value = 42 };
        \\export fn start() u8 {
        \\    if ((get() catch return 1).node != null) return 2;
        \\    Node.current = &node;
        \\    const slot = get() catch return 3;
        \\    const n = slot.node orelse return 4;
        \\    return n.value;
        \\}
    ;
    try tests.checkSource(&s, head ++ body, "start", 42);
    testing.allocator.free(try s.compile(head ++
        \\    var local = Node{ .value = 9 };
        \\    Node.current = &local;
    ++ body, "start"));
}

test "local TLS array length captures an optional integer payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Options = struct { size: ?u64, label: []const u8 = "" };
        \\const options: Options = .{ .size =
    ;
    const body =
        \\};
        \\export fn start() usize {
        \\    const size = options.size orelse return 7;
    ;
    const storage =
        \\    const State = struct { threadlocal var buf: [size]u8 = undefined; };
        \\    return State.buf.len;
        \\}
    ;
    try tests.checkSource(&s, head ++ "42" ++ body ++ storage, "start", 42);
    try tests.checkSource(&s, head ++ "23" ++ body ++ storage, "start", 23);
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\export fn start() usize { return length(42); }
        \\fn length(size: usize) usize {
    ++ storage, "start"));
}

test "TLS container cells and arrays use the same slots as ordinary data" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\threadlocal var buf: [11]u8 = undefined;
        \\const State = struct { threadlocal var n: u8 = 0; };
        \\export fn start() u8 {
        \\    const Local = struct { threadlocal var value: u8 = 42; };
        \\    State.n += 1;
        \\    buf[3] = Local.value;
        \\    return State.n + buf[3];
        \\}
    , "start", 43);
    const snapshot = &s.committed.?;
    try testing.expectEqual(3, snapshot.data.count());
    for (snapshot.data.values()) |cell| try testing.expect(cell.is_tls);
}

test "C pointers to TLS records preserve nullable and full-width address fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Device = extern struct { rx: [*c]u32, tx: [*c]const u16, index: u8 };
        \\threadlocal var device = Device{ .rx = 0, .tx = 0x123456780, .index = 0xab };
        \\fn read(p: [*c]const Device) u8 {
        \\    if (p.*.rx != null or p.*.tx != 0x123456780) return 0;
        \\    return p.*.index;
        \\}
        \\export fn start() u8 { return read(&device); }
    , "start", 0xab);
    try testing.expect(s.committed.?.data.values()[0].is_tls);
}

test "TLS permits type queries but no static or comptime addresses" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "threadlocal var x: i32 = 4;";
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "const p: *i32 = &x; export fn start() i32 { return p.*; }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "export fn start() i32 { const p = comptime &x; return p.*; }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "fn addr() *i32 { return &x; } export fn start() i32 { const p = comptime addr(); return p.*; }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "const View = struct { p: *anyopaque }; var v: View = .{ .p = &x }; export fn start() usize { return @intFromPtr(v.p); }", "start"));
    const query = "export fn start() usize { return @sizeOf(@TypeOf(&x)); }";
    try tests.checkSource(&s, "var x: i32 = 4;" ++ query, "start", 8);
    try tests.checkSource(&s, prefix ++ query, "start", 8);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectEqual(0, s.committed.?.data.count());
    try testing.expectEqual(0, s.committed.?.units.values()[0].relocations.len);
}

test "single_threaded lowers threadlocal to ordinary storage without making its address comptime-known" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const builtin = @import(\"builtin\"); threadlocal var x: i32 = if (!builtin.single_threaded) 4 else 9;";
    for ([_]bool{ false, true, false }) |single| {
        s.single_threaded = single;
        try tests.checkSource(&s, prefix ++ "export fn start() i32 { x += 3; return x; }", "start", if (single) 12 else 7);
        try testing.expectEqual(!single, s.committed.?.data.values()[0].is_tls);
        try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "const p: *i32 = &x; export fn start() i32 { return p.*; }", "start"));
    }
}

test "objects and archives retain TLS definitions and local-exec references" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]bool{ false, true }) |library| {
        _ = if (library) try s.requestLibrary("root.zig") else try s.request("root.zig", null);
        _ = try s.supply(
            \\threadlocal var x: i32 = 4;
            \\threadlocal var y: i32 = 0;
            \\export fn step() i32 { y += x; return y; }
        );
        try s.generate();
        const output = try s.finish();
        defer testing.allocator.free(output);
        if (library) try testing.expectStringStartsWith(output, "!<arch>\n");
        const obj = output[std.mem.find(u8, output, "\x7fELF") orelse return error.MissingObject ..];
        const Elf = std.elf.Elf64;
        const h = std.mem.bytesAsValue(Elf.Ehdr, obj[0..@sizeOf(Elf.Ehdr)]);
        const sh = std.mem.bytesAsSlice(Elf.Shdr, obj[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
        var initialized = false;
        var zero = false;
        for (sh) |section| {
            if (section.type != .RELA) continue;
            const table = sh[section.link];
            const symbols = std.mem.bytesAsSlice(Elf.Sym, obj[table.offset..][0..table.size]);
            for (std.mem.bytesAsSlice(Elf.Rela, obj[section.offset..][0..section.size])) |r| {
                if (r.info.type != 23) continue;
                const target = sh[symbols[r.info.sym].shndx];
                try testing.expect(target.flags.shf.TLS);
                if (target.type == .PROGBITS) initialized = true;
                if (target.type == .NOBITS) zero = true;
            }
        }
        try testing.expect(initialized and zero);
    }
}

test "optional many globals track imported strides and rebind array addresses" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const Entry = lib.Entry;
        \\var items: [2]Entry = undefined;
        \\fn read() u8 {
        \\    const p = saved orelse return 7;
        \\    return p[0].code * 10 + p[1].code;
        \\}
        \\export fn start() u8 {
        \\    items[0].code = 3;
        \\    items[1].code = 5;
        \\    const first = read();
        \\    saved = &items;
        \\    if (read() != 35) return 1;
        \\    saved = null;
        \\    return first + read();
        \\}
    ;
    const initialized = root ++ "var saved: ?[*]lib.Entry = &items;";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "var saved: ?[*]lib.Entry = null;" },
        .{ .path = "lib.zig", .bytes = "pub const Entry = extern struct { id: u32, code: u8 };" },
    };
    try tests.checkFiles(&s, &files, "start", 14);
    try testing.expectEqual(8, s.committed.?.data.get("root.zig:saved").?.bss_size);
    files[0].bytes = initialized;
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqual(16, s.committed.?.data.get("root.zig:items").?.bss_size);
    files[1].bytes =
        \\pub const Entry = extern struct { id: if (@sizeOf(usize) == 8) u64 else u32, code: u8 };
        \\pub const Other = extern struct { id: u64, code: u8 };
    ;
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqual(32, s.committed.?.data.get("root.zig:items").?.bss_size);
    files[0].bytes = root ++ "var saved: ?[*]lib.Other = &items;";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "nullable pointer globals snapshot the address across clearing" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Thread = struct {
        \\    id: u8,
        \\    var current: ?*Thread = null;
        \\};
        \\var saved: ?*u8 = null;
        \\export fn start() u8 {
        \\    if (Thread.current != null) return 1;
        \\    var t = Thread{ .id = 37 };
        \\    Thread.current = &t;
        \\    const copy = Thread.current;
        \\    Thread.current = null;
        \\    if (Thread.current != null) return 2;
        \\    var id = copy.?.id;
        \\    saved = &id;
        \\    saved.?.* += 5;
        \\    saved = null;
        \\    if (saved != null) return 3;
        \\    return id;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    try testing.expectEqual(2, s.committed.?.data.count());
    for (s.committed.?.data.values()) |cell| {
        try testing.expectEqual(8, cell.bss_size);
        try testing.expectEqual(8, cell.alignment);
    }
}

test "nullable pointer globals share a member with its methods and check global addresses" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Thread = struct {
        \\    id: u8,
        \\    var current: ?*Thread = null;
        \\    fn read() u8 { return if (current) |ptr| ptr.id else 0; }
        \\};
        \\const Other = struct { id: u8 };
    ;
    const reader =
        \\export fn start() u8 { Thread.current = &t; return Thread.read(); }
    ;
    try tests.checkSource(&s, types ++ "var t = Thread{ .id = 61 };" ++ reader, "start", 61);
    try testing.expectError(error.TypeMismatch, s.compile(types ++ "var t = Other{ .id = 61 };" ++ reader, "start"));
}

test "nullable pointer globals retain nominal identity without laying out the pointee" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Thread = struct { next: ?*Thread, var current: ?*Thread = null; };
        \\const Other = struct { next: ?*Other };
    ;
    try tests.checkSource(&s, types ++
        \\export fn start() u8 { return if (Thread.current == null) 17 else 0; }
    , "start", 17);
    try testing.expectError(error.TypeMismatch, s.compile(types ++
        \\var other: ?*Other = null;
        \\export fn start() u8 { Thread.current = other; return 0; }
    , "start"));
}

test "opaque and typed extern pointers share the exported cell across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const reader =
        \\export fn start() i32 {
        \\    const a = @extern(*anyopaque, .{ .name = "mystery" });
        \\    const b: *i32 = @ptrCast(@alignCast(a));
        \\    const c = @extern(*const i32, .{ .name = "mys" ++ "tery" });
        \\    b.* += 7;
        \\    return c.*;
        \\}
    ;
    try tests.checkSource(&s, "export var mystery: i32 = 1234;" ++ reader, "start", 1241);
    try tests.checkSource(&s, "export var mystery: i32 = 19;" ++ reader, "start", 26);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.MissingSymbol, s.compile(reader, "start"));
}

test "a weak hidden many pointer relinks from null to an extern table and back" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Ns = struct { pub const Entry = extern struct { tag: u8 }; };
        \\fn get() ?[*]const Ns.Entry {
        \\    return @extern([*]const Ns.Entry, .{ .name = "table", .linkage = .weak, .visibility = .hidden });
        \\}
        \\export fn start() u8 {
        \\    const entries = get() orelse return 42;
        \\    return entries[1].tag;
        \\}
    ;
    const obj = try elf_relocatable.link(testing.allocator, &.{}, &.{.rodata("table", &.{ 19, 73 }, 1)});
    defer testing.allocator.free(obj);
    const absent = try s.compile(source, "start");
    defer testing.allocator.free(absent);
    if (tests.native) try tests.execute(absent, .{ .exited = 42 });
    try s.begin(source, "start");
    try testing.expect(s.state == .relink);
    const present = try s.finishWithInputs(&.{.{ .name = "table.o", .bytes = obj }}, &.{});
    defer testing.allocator.free(present);
    if (tests.native) try tests.execute(present, .{ .exited = 73 });
    const restored = try s.compile(source, "start");
    defer testing.allocator.free(restored);
    try testing.expectEqualSlices(u8, absent, restored);
    try testing.expectError(error.MissingSymbol, s.compile(
        \\export fn start() u8 {
        \\    const entries = @extern([*]const u8, .{ .name = "table" });
        \\    return entries[1];
        \\}
    , "start"));
}

test "extern data follows the strongest export and the first weak export on a tie" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const a: u8 = 42;
        \\    const b: u8 = 211;
        \\    @export(&b, .{ .name = "pick", .linkage = .weak });
    ;
    const strong =
        \\    const c: u8 = 123;
        \\    @export(&c, .{ .name = "pick", .linkage = .strong });
    ;
    const suffix =
        \\    @export(&a, .{ .name = "pick", .linkage = .weak });
        \\    const p = @extern(*const u8, .{ .name = "pick" });
        \\    return p.*;
        \\}
    ;
    const both = prefix ++ strong ++ suffix;
    const weak = prefix ++ suffix;
    inline for (.{ .{ both, 123 }, .{ weak, 211 } }) |case| {
        const image = try s.compile(case[0], "start");
        defer testing.allocator.free(image);
        if (tests.native) try tests.execute(image, .{ .exited = case[1] });
    }
    // A strong definition at a nonzero section offset can displace both
    // local weak definitions without changing the original relocations.
    const obj = try elf_relocatable.link(testing.allocator, &.{}, &.{
        .rodata("padding", "abc", 1), .rodata("pick", "\x61", 1),
    });
    defer testing.allocator.free(obj);
    try s.begin(weak, "start");
    try testing.expect(s.state == .relink);
    const linked = try s.finishWithInputs(&.{.{ .name = "strong.o", .bytes = obj }}, &.{});
    defer testing.allocator.free(linked);
    if (tests.native) try tests.execute(linked, .{ .exited = 97 });
    const restored = try s.compile(weak, "start");
    defer testing.allocator.free(restored);
    if (tests.native) try tests.execute(restored, .{ .exited = 211 });
    try testing.expectError(error.DuplicateSymbol, s.compile("export const pick: u8 = 5;" ++ both, "start"));
}

test "static union payload in a sibling record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() i32 {
        \\    const T = struct {
        \\        const U = union(enum) { a: i32, b: f64 };
        \\        const S = struct { u: U };
        \\        var s: S = .{ .u = .{ .a = 3 } };
        \\    };
        \\    T.s.u.a += 1;
        \\    return T.s.u.a;
        \\}
    , "start", 4);
}

test "static union payload singleton" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Foo1 = union(enum) { f: struct { x: usize } };
        \\var glbl: Foo1 = undefined;
        \\export fn start() usize {
        \\    glbl = Foo1{ .f = @typeInfo(Foo1).@"union".field_types[0]{ .x = 123 } };
        \\    return glbl.f.x;
        \\}
    , "start", 123);
}

test "static union payload void" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const U = union(enum) { b: u8, a, var u: @This() = .a; };
        \\    return @intFromBool(U.u == .a);
        \\}
    , "start", 1);
}

test "static union payload and tag relink independently of the reader" {
    const U = union(enum) { wide: u64, small: u16, empty };
    const Model = struct { prefix: u64, u: U, tail: u8 };
    const prefix =
        \\const U = union(enum) { wide: u64, small: u16, empty };
        \\const State = struct { prefix: u64, u: U, tail: u8 };
        \\var state: State = .{ .prefix = 9, .tail = 7, .u =
    ;
    const reader = " }; export fn start() u16 { return state.u.small; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, prefix ++ ".{ .small = 4660 }" ++ reader, "start", 4660);
    try tests.checkSource(&s, prefix ++ ".{ .small = 43981 }" ++ reader, "start", 43981);
    try testing.expectEqual(1, s.committed.?.reused);
    const atom = s.committed.?.data.get("root.zig:state").?;
    try testing.expectEqual(@sizeOf(Model), atom.bytes.len);
    try testing.expectEqual(@alignOf(Model), atom.alignment);
    const offset = @offsetOf(Model, "u");
    try testing.expectEqualSlices(u8, &.{ 0xcd, 0xab }, atom.bytes[offset..][0..2]);
    try testing.expectEqual(1, atom.bytes[offset + 8]);
    try testing.expectEqual(7, atom.bytes[@offsetOf(Model, "tail")]);
    try tests.checkSource(&s, prefix ++ ".empty" ++ reader, "start", error.ReachedUnreachable);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectEqual(2, s.committed.?.data.get("root.zig:state").?.bytes[offset + 8]);
    try testing.expectError(error.OutOfRange, s.compile(prefix ++ ".{ .small = 65536 }" ++ reader, "start"));
}

test "static union payload follows a leading tag at each array stride" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const U = union(enum) { a: u8, b: u8 }; var cells: [2]U = ";
    const reader = "return cells[0].b + cells[1].a; }";
    try tests.checkSource(&s, prefix ++ ".{ .{ .b = 29 }, .{ .a = 13 } }; export fn start() u8 {" ++ reader, "start", 42);
    try testing.expectEqualSlices(u8, &.{ 1, 29, 0, 13 }, s.committed.?.data.get("root.zig:cells").?.bytes);
    try tests.checkSource(&s, prefix ++ "undefined; export fn start() u8 { cells[1] = U{ .a = 19 }; cells[0] = U{ .b = 42 };" ++ reader, "start", 61);
}

test "a pointer capture updates only the mutable optional record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { n: u8 };
        \\fn update(input: S) u8 {
        \\    var value: ?S = input;
        \\    const old = value;
        \\    if (value) |*p| p.n += 2;
        \\    if (old.?.n != 40 or input.n != 40) return 1;
        \\    if (value) |v| return v.n;
        \\    return 2;
        \\}
        \\export fn start() u8 { return update(S{ .n = 40 }); }
    , "start", 42);
}

test "comptime optional type fields retain null and type identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { t: ?type };
        \\export fn start() u8 {
        \\    comptime {
        \\        const empty = S{ .t = null };
        \\        const full = S{ .t = u16 };
        \\        if (empty.t != null or full.t == null or full.t.? != u16) unreachable;
        \\    }
        \\    return 42;
        \\}
    , "start", 42);
}

test "constant record fields distinguish null from a present zero" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { n: ?i32 };
        \\const absent = S{ .n = null };
        \\const zero = S{ .n = 0 };
        \\export fn start() u8 {
        \\    if (absent.n != null) return 1;
        \\    if (zero.n == null) return 2;
        \\    return if (zero.n.? == 0) 42 else 3;
        \\}
    , "start", 42);
}

test "qualified global field stores and reads share storage across initializer edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const state = "pub const State = struct { alignment: u8 }; ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Reader = struct {
        \\    const platform = api;
        \\    fn read() u8 { return platform.tls.area.alignment; }
        \\};
        \\export fn start() u8 {
        \\    api.tls.area.alignment = Reader.read() + 31;
        \\    return Reader.read();
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub const tls = @import(\"state.zig\");" },
        .{ .path = "state.zig", .bytes = state ++ "pub var area: State = .{ .alignment = 11 };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = state ++ "pub var area: State = .{ .alignment = 19 };";
    try tests.checkFiles(&s, &files, "start", 50);
    try testing.expectEqual(2, s.committed.?.reused);
    const reexport = files[1].bytes;
    files[1].bytes = state ++ "pub const tls = struct { pub var area: State = .{ .alignment = 7 }; };";
    try tests.checkFiles(&s, &files, "start", 38);
    files[1].bytes = reexport;
    files[2].bytes = state ++ "pub const area: State = .{ .alignment = 23 };";
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&files, "start"));
    files[0].bytes =
        \\const api = @import("api.zig");
        \\export fn start() u8 { return api.tls.area.alignment; }
    ;
    try tests.checkFiles(&s, &files, "start", 23);
}

test "mutable global optional field reads follow stores and captures snapshot the payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { n: ?i32 };
        \\var state: S = undefined;
        \\export fn start() u8 {
        \\    state.n = null;
        \\    if (state.n) |_| return 1;
        \\    state.n = 0;
        \\    if (state.n) |n| {
        \\        state.n = -1234;
        \\        if (n != 0) return 2;
        \\        if (state.n) |m| {
        \\            state.n = null;
        \\            if (m == -1234 and state.n == null) return 42;
        \\        }
        \\    }
        \\    return 3;
        \\}
    , "start", 42);
}

test "inactive qualified record payload edits move the global tag and following field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Choice = union(enum) { word: u64, empty, value: api.Value };
        \\const State = struct { choice: Choice = .empty, marker: u8 = 42 };
        \\var state: State = .{};
        \\export fn start() u8 { return state.marker; }
        },
        .{ .path = "api.zig", .bytes = undefined },
    };
    inline for (.{ struct { bytes: [21]u8 }, struct { ticks: i96 } }, .{
        "pub const Value = struct { bytes: [21]u8 };",
        "pub const Value = struct { ticks: i96 };",
    }) |Value, source| {
        const Choice = union(enum) { word: u64, empty, value: Value };
        const State = struct { choice: Choice, marker: u8 };
        files[1].bytes = source;
        try tests.checkFiles(&s, &files, "start", 42);
        const atom = s.committed.?.data.get("root.zig:state").?;
        try testing.expectEqual(@sizeOf(State), atom.bytes.len);
        try testing.expectEqual(@alignOf(State), atom.alignment);
        try testing.expectEqual(1, atom.bytes[@sizeOf(Value)]);
        try testing.expectEqual(42, atom.bytes[@offsetOf(State, "marker")]);
    }
}

test "global error union defaults and overrides keep the error slot and member identity" {
    const E = error{ Busy, Missing, Invalid };
    const File = struct { handle: i32, flag: bool };
    const Mode = union(enum) { escape_codes, no_color, windows_api: noreturn };
    const Event = enum(u16) { idle = 300, set = 501 };
    const Model = struct { file: E!File, small: E!u8, tie: E!u16, err: ?E, mode: Mode, mutex: void, event: Event, tag: u8 };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const File = struct { handle: i32, flag: bool };
        \\const Mode = union(enum) { escape_codes, no_color, windows_api: noreturn };
        \\const Event = enum(u16) { idle = 300, set = 501 };
        \\const Environ = struct {
        \\    file: api.E!File = error.Missing,
        \\    small: api.E!u8 = error.Busy,
        \\    tie: api.E!u16,
        \\    err: ?api.E = null,
        \\    mode: Mode = .no_color,
        \\    mutex: void = {},
        \\    event: Event = .idle,
        \\    tag: u8 = 42,
        \\    pub const empty: Environ = .{ .small = error.Invalid, .tie = error.Invalid, .event = .set };
        \\};
        \\const State = struct { env: Environ = .empty };
        \\var state: State = .{};
        \\export fn start() u8 { return state.env.tag; }
        },
        .{ .path = "api.zig", .bytes = "pub const E = error{ Busy, Missing, Invalid };" },
    };
    for ([_]u8{ 2, 3 }, [_]u8{ 3, 1 }) |missing, invalid| {
        try tests.checkFiles(&s, &files, "start", 42);
        const atom = s.committed.?.data.get("root.zig:state").?;
        try testing.expectEqual(@sizeOf(Model), atom.bytes.len);
        try testing.expectEqual(@alignOf(Model), atom.alignment);
        try testing.expectEqual(1, atom.bytes[@offsetOf(Model, "mode")]);
        try testing.expectEqualSlices(u8, &.{ 0, 0 }, atom.bytes[@offsetOf(Model, "err")..][0..2]);
        try testing.expectEqualSlices(u8, &.{ 0xf5, 1 }, atom.bytes[@offsetOf(Model, "event")..][0..2]);
        try testing.expectEqualSlices(u8, &.{ missing, 0 }, atom.bytes[@offsetOf(Model, "file") + @sizeOf(File) ..][0..2]);
        try testing.expectEqualSlices(u8, &.{ invalid, 0 }, atom.bytes[@offsetOf(Model, "small")..][0..2]);
        try testing.expectEqualSlices(u8, &.{ invalid, 0 }, atom.bytes[@offsetOf(Model, "tie") + 2 ..][0..2]);
        files[1].bytes = "pub const E = error{ Invalid, Busy, Missing };";
    }
    files[1].bytes = "pub const E = error{ Invalid, Missing };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "global scalar fields evaluate constants and calls in the defining file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib =
        \\const std = @import("std");
        \\const Thread = struct { const invalid_id: std.Thread.Id = std.math.maxInt(std.Thread.Id); };
        \\const Self = @This();
        \\stack: usize,
        \\id: std.Thread.Id = Thread.invalid_id,
        \\offset: usize = std.math.maxInt(usize),
        \\pub fn read() usize {
        \\    if (state.id != 4294967295 or state.offset != 18446744073709551615) return 0;
        \\    return state.stack;
        \\}
        \\const initial: Self = .{ .stack = std.Thread.SpawnConfig.default_stack_size };
        \\var state: Self = .initial;
    ;
    const math =
        \\pub fn maxInt(comptime T: type) comptime_int {
        \\    const info = @typeInfo(T).int;
        \\    return (1 << (info.bits - @intFromBool(info.signedness == .signed))) - 1;
        \\}
    ;
    const thread = "pub const Id = u32; pub const SpawnConfig = struct { pub const default_stack_size = ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const lib = @import(\"lib.zig\"); export fn start() usize { return lib.read(); }" },
        .{ .path = "lib.zig", .bytes = lib },
        .{ .path = "std:std.zig", .bytes = "pub const math = @import(\"math.zig\"); pub const Thread = @import(\"Thread.zig\");" },
        .{ .path = "std:math.zig", .bytes = math },
        .{ .path = "std:Thread.zig", .bytes = thread ++ "16 * 1024 * 1024; };" },
    };
    try tests.checkFiles(&s, &files, "start", 16777216);
    files[4].bytes = thread ++ "42; };";
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqual(2, s.committed.?.reused);
    files[4].bytes = thread ++ "true; };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "global scalar fields evaluate direct and qualified calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const State = @This();
        \\const Child = struct { value: u8 };
        \\child: Child,
        \\n: u8,
        \\flag: bool,
        \\fn enabled() bool { return true; }
        \\export fn start() u8 { if (state.flag) return state.n + state.child.value; return 0; }
        \\const initial: State = .{ .flag = enabled(), .n = lib.number(2), .child = .{ .value = lib.number(5) } };
        \\var state: State = .initial;
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = "pub fn number(n: u8) u8 { return n * 6; }" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub fn number(n: u8) u8 { return n * 3; }";
    try tests.checkFiles(&s, &files, "start", 21);
    try testing.expectEqual(1, s.committed.?.reused);
    files[1].bytes = "pub fn number(n: u8) u16 { return 256 + @as(u16, n); }";
    try testing.expectError(error.OutOfRange, s.compileFiles(&files, "start"));
}

test "local namespace statics survive calls and stay distinct across declarations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn step(reset: bool) u8 {
        \\    const A = struct {
        \\        var n: u8 = undefined;
        \\        fn bump() void { n += 3; }
        \\    };
        \\    const B = struct { var n: u8 = undefined; };
        \\    if (reset) {
        \\        A.n = 5;
        \\        B.n = 17;
        \\    }
        \\    A.bump();
        \\    return A.n + B.n;
        \\}
        \\export fn start() u8 {
        \\    const first = step(true);
        \\    return first + step(false);
        \\}
    ;
    try tests.checkSource(&s, source, "start", 53);
    const edited = "const unrelated = 1;\n" ++ source;
    const image = try s.compile(edited, "start");
    defer testing.allocator.free(image);
    try tests.compareFresh(testing.allocator, edited, "start", image);
    if (tests.native) try tests.execute(image, .{ .exited = 53 });
}

test "a method writes through the pointer stored in its enclosing namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const Item = struct { n: u8 };
        \\        var ptr: *Item = undefined;
        \\        fn set() void { ptr.* = .{ .n = 42 }; }
        \\    };
        \\    var x: S.Item = .{ .n = 1 };
        \\    S.ptr = &x;
        \\    const old = x;
        \\    S.set();
        \\    return old.n + x.n;
        \\}
    , "start", 43);
}

test "global string slice keeps its initializer and generic replacement across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn forward(x: anytype) void { save(x); }
        \\fn save(x: anytype) void { view = x; }
        \\export fn start() u8 {
        \\    const old = view;
        \\    forward("abcde");
        \\    if (old.len != 2 or view.len != 5) return 0;
        \\    return old[1] + view[4];
        \\}
    ;
    try tests.checkSource(&s, "var view: []const u8 = \"xA\";" ++ body, "start", 'A' + 'e');
    try tests.checkSource(&s, "var view: []const u8 = \"xB\";" ++ body, "start", 'B' + 'e');
    try testing.expectError(error.TypeMismatch, s.begin("var view: []u8 = \"xB\";" ++ body, "start"));
}

test "returning a local array through a global string slice compiles" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    testing.allocator.free(try s.compile(
        \\var view: []const u8 = "";
        \\fn escape() []const u8 {
        \\    var bytes = [_]u8{42};
        \\    view = &bytes;
        \\    return view;
        \\}
        \\export fn start() u8 { return escape()[0]; }
    , "start"));
}

test "global string slice and empty scalar slice have writable descriptors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var numbers: []u16 = &.{};
        \\var text: [:0]const u8 = "hi";
        \\export fn start() u16 {
        \\    if (numbers.len != 0 or text[2] != 0) return 0;
        \\    var a = [_]u16{ 256, 42 };
        \\    numbers = &a;
        \\    text = "";
        \\    if (text.len != 0 or numbers.len != 2) return 0;
        \\    return numbers[1];
        \\}
    , "start", 42);
}

test "local static slice field updates keep both descriptor words" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct { var view: []const u8 = undefined; };
        \\    S.view = "abcde";
        \\    S.view.ptr += 1;
        \\    S.view.len -= 2;
        \\    if (S.view.len != 3) return 0;
        \\    return S.view[2];
        \\}
    , "start", 100);
}

test "local factory statics retain the captured slice element and constructor argument after edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Mode = enum { other };
        \\fn List(comptime T: type) type { return Make(T, null); }
        \\fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        items: Slice,
        \\        capacity: usize,
        \\        pub fn init(n: usize) Self { return Self{ .items = &[_]T{}, .capacity = n }; }
        \\    };
        \\}
        \\var data: [4]u32 = undefined;
        \\export fn start() u8 {
        \\    const S = struct { var list =
    ;
    const tail =
        \\; };
        \\    if (S.list.items.len != 0) return 1;
        \\    S.list.items = data[0..];
        \\    S.list.items.len = 2;
        \\    data[1] = 31;
        \\    if (S.list.items[1] != 31) return 2;
        \\    return @intCast(S.list.items.len + S.list.capacity);
        \\}
    ;
    try tests.checkSource(&s, head ++ " List(u32).init(13)" ++ tail, "start", 15);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " List(i32).init(13)" ++ tail, "start"));
    try tests.checkSource(&s, head ++ " List(u32).init(29)" ++ tail, "start", 31);
}

test "factory statics copy nominal record arguments and nested defaults across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Mode = enum { other };
        \\const Handle = struct { code: usize };
        \\const Other = struct { code: usize };
        \\const Lock = struct { state: usize = 7 };
        \\fn List(comptime T: type) type { return Make(T, null); }
        \\fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        items: Slice,
        \\        handle: Handle,
        \\        lock: Lock,
        \\        pub fn init(h: Handle) Self { return Self{ .items = &[_]T{}, .handle = h, .lock = .{} }; }
        \\    };
        \\}
        \\var data: [4]u32 = undefined;
        \\const seed:
    ;
    const tail =
        \\ };
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const handle = seed;
        \\        var list = List(u32).init(handle);
        \\    };
        \\    if (S.list.items.len != 0) return 1;
        \\    S.list.items = data[0..];
        \\    S.list.items.len = 2;
        \\    data[1] = 11;
        \\    return @intCast(S.list.items[1] + S.list.handle.code + S.list.lock.state);
        \\}
    ;
    try tests.checkSource(&s, head ++ " Handle = .{ .code = 19" ++ tail, "start", 37);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " Other = .{ .code = 19" ++ tail, "start"));
    try tests.checkSource(&s, head ++ " Handle = .{ .code = 23" ++ tail, "start", 41);
}

test "factory statics relocate selected method results beside a writable slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Mode = enum { other };
        \\const Table = struct { inc: *const fn (u8) u8 };
        \\const table: Table = .{ .inc = add };
        \\fn add(n: u8) u8 { return n + 1; }
        \\const Handle = struct { ptr: *anyopaque, tag: u8, vt: *const Table };
        \\fn make(ptr: *anyopaque) Handle { return .{ .ptr = ptr, .tag = 12, .vt = &table }; }
        \\const Cell = struct {
        \\    n: u8,
        \\    fn view(self: *Cell) Handle { return make(self); }
        \\};
        \\var left: Cell = undefined;
        \\var right: Cell = undefined;
        \\const selected = if (choose) left.view() else right.view();
        \\fn List(comptime T: type) type { return Make(T, null); }
        \\fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        items: Slice,
        \\        handle: Handle,
        \\        pub fn init(h: Handle) Self { return Self{ .items = &[_]T{}, .handle = h }; }
        \\    };
        \\}
        \\var data: [4]u32 = undefined;
        \\export fn start() u8 {
        \\    const S = struct { const h = selected; var list = List(u32).init(h); };
        \\    if (S.list.items.len != 0) return 0;
        \\    S.list.items = data[0..];
        \\    S.list.items.len = 2;
        \\    const n: u8 = @intCast(S.list.items.len);
        \\    const vt = S.list.handle.vt;
        \\    const tag = vt.inc(S.list.handle.tag);
        \\    if (@intFromPtr(S.list.handle.ptr) == @intFromPtr(&left)) return tag + n;
        \\    if (@intFromPtr(S.list.handle.ptr) == @intFromPtr(&right)) return tag - n;
        \\    return 0;
        \\}
        \\const choose =
    ;
    try tests.checkSource(&s, source ++ "true;", "start", 15);
    try tests.checkSource(&s, source ++ "false;", "start", 11);
}

test "a static record owns the slice length even when the elements are const" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const List = struct { items: []const u32 };
        \\var data: [3]u32 = undefined;
        \\export fn start() u8 {
        \\    const S = struct { var list: List = .{ .items = &.{} }; };
        \\    if (S.list.items.len != 0) return 1;
        \\    S.list.items = data[0..];
        \\    const saved = S.list.items;
        \\    S.list.items.len = 1;
        \\    if (saved.len != 3 or S.list.items.len != 1) return 2;
        \\    data[0] = 43;
        \\    return @intCast(S.list.items[0]);
        \\}
    ;
    try tests.checkSource(&s, source, "start", 43);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const List = struct { items: []u32 };
        \\export fn start() u8 {
        \\    const S = struct { const list: List = .{ .items = &.{} }; };
        \\    S.list.items.len = 0;
        \\    return 0;
        \\}
    , "start"));
}

test "record slice stores share a global array and invalidate on stride and access edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const small = "const Item = struct { n: u8 };";
    const wide = "const Item = struct { pad: u64, n: u8 };";
    const mutable = "const View = struct { items: []Item };";
    const storage = "var data: [3]Item = undefined; var view: View = undefined;";
    const body =
        \\fn update() void { view.items[1].n = 37; }
        \\export fn start() u8 {
        \\    var alias = View{ .items = data[0..] };
        \\    alias.items[0].n = 5;
        \\    view.items = data[0..];
        \\    view.items.len = 2;
        \\    update();
        \\    if (view.items.len != 2 or alias.items.len != 3) return 1;
        \\    return data[0].n + alias.items[1].n;
        \\}
    ;
    try tests.checkSource(&s, small ++ mutable ++ storage ++ body, "start", 42);
    try tests.checkSource(&s, "const unrelated = 0;" ++ small ++ mutable ++ storage ++ body, "start", 42);
    try testing.expectEqual(2, s.committed.?.reused);
    try tests.checkSource(&s, wide ++ mutable ++ storage ++ body, "start", 42);
    try testing.expectEqual(0, s.committed.?.reused);
    const other = "const Other = struct { pad: u64, n: u8 }; const View = struct { items: []Other };";
    try testing.expectError(error.TypeMismatch, s.begin(wide ++ other ++ storage ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(wide ++ "const View = struct { items: []const Item };" ++ storage ++ body, "start"));
    testing.allocator.free(try s.compile(small ++ mutable ++ storage ++
        \\export fn start() u8 {
        \\    var local: [3]Item = undefined;
        \\    view.items = local[0..];
        \\    return 0;
        \\}
    , "start"));
}

test "returning a stack address through a local static pointer compiles" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn escape() *u8 {
        \\    const S = struct { var ptr: *u8 = undefined; };
        \\    var x: u8 = 17;
        \\    S.ptr = &x;
        \\    return S.ptr;
        \\}
        \\export fn start() u8 { return escape().*; }
    ;
    testing.allocator.free(try s.compile(source, "start"));
}

test "a local static record receives a runtime initializer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        n: u8,
        \\        fn read() anyerror!u8 { return 31; }
        \\        var value: @This() = undefined;
        \\    };
        \\    S.value = .{ .n = S.read() catch 0 };
        \\    return S.value.n;
        \\}
    , "start", 31);
}

test "integer pointer round trips follow storage and alignment edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const alias = &cell;
        \\export fn start() u16 {
        \\    const aligned: *align(32) const u16 = alias;
        \\    const p = recover();
        \\    if (p != aligned or @intFromPtr(p) % 32 != 0) return 1;
        \\    return p.*;
        \\}
    ;
    const recover = "fn recover() *const u16 { return @ptrFromInt(@intFromPtr(&cell)); }";
    const first = "export const cell: u16 align(32) = 17;";
    try tests.checkSource(&s, body ++ recover ++ first, "start", 17);
    const files = [_]Session.Source{.{ .path = "root.zig", .bytes = body ++ recover ++ "export const cell: u16 align(32) = 53;" }};
    const image = try s.compileFiles(&files, "start");
    defer testing.allocator.free(image);
    try testing.expectEqual(2, s.committed.?.reused);
    try tests.checkImage(&files, "start", 53, image);
    if (tests.native) try tests.execute(image, .{ .exited = 53 });
    try testing.expectError(error.TypeMismatch, s.begin(body ++ recover ++ "export const cell: u16 align(16) = 53;", "start"));
    const local = body ++ first ++ "fn recover() *const u16 { var x: u16 align(32) = 9; return @ptrFromInt(@intFromPtr(&x)); }";
    const edited = try s.compile(local, "start");
    defer testing.allocator.free(edited);
    try tests.compareFresh(testing.allocator, local, "start", edited);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "a comptime opaque alias cannot regain write access after an export becomes const" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\ cell: u8 = 1;
        \\const V = struct { p: *anyopaque };
        \\fn view() V { return .{ .p = &cell }; }
        \\export fn start() u8 {
        \\    const v = comptime view();
        \\    if (@intFromPtr(v.p) != @intFromPtr(&cell)) return 1;
        \\    return 2;
        \\}
    ;
    try tests.checkSource(&s, "export var" ++ body, "start", 2);
    try testing.expectError(error.TypeMismatch, s.begin("export const" ++ body, "start"));
}

test "inferred static arrays relink initial values and preserve aliases across writes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\var pos = [2]f32{ -1.5, 0.0 };
        \\fn update(a: []u8, copy: [2]u8) u8 {
        \\    a[1] += 3;
        \\    pos = [2]f32{ 0.0, 1.0 };
        \\    return copy[1];
        \\}
        \\export fn start() u8 {
        \\    if (pos[0] != -1.5) return 1;
        \\    const saved = data;
        \\    if (update(&data, data) != saved[1]) return 3;
        \\    if (pos[1] != 1.0) return 2;
        \\    data[0] = 7;
        \\    return saved[0] + data[0] + data[1];
        \\}
        \\var data = [_]u8{ 4,
    ;
    try tests.checkSource(&s, source ++ " 5 };", "start", 19);
    try tests.checkSource(&s, source ++ " 11 };", "start", 25);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "replay cannot store into an array that became const" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\ data = [_]u8{ 3, 9 };
        \\export fn start() u8 {
        \\    data[0] = data[1];
        \\    return data[0];
        \\}
    ;
    try tests.checkSource(&s, "var" ++ source, "start", 9);
    try testing.expectError(error.UnsupportedBody, s.begin("const" ++ source, "start"));
}

test "a local namespace and its method share the array address at runtime and comptime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const data = [_]u8{ 2, 5, 8 };
        \\        fn same(view: []const u8) bool { return &view[1] == &data[1]; }
        \\    };
        \\    if (!comptime S.same(&S.data)) return 1;
        \\    if (!S.same(&S.data)) return 2;
        \\    return 3;
        \\}
    , "start", 3);
}

test "a data-only object defines each exported integer once with its ELF storage contract" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\export var first: u8 = 1;
        \\export var counter: i32 align(64) = -1234;
        \\export var blank: u64 = 0;
        \\export var explicit: u32 linksection(writable) = 0;
        \\const writable = ".data";
        \\export const @"if": u16 align(32) linksection(".rodata") = 0xabcd;
        \\export const file_tuple: c_int = @intFromBool(@typeInfo(@This()).@"struct".is_tuple);
        \\export const pair_tuple: u16 = @intFromBool(@typeInfo(struct { u8, u16 }).@"struct".is_tuple);
    ));
    try s.generate();
    const image = try s.finish();
    defer testing.allocator.free(image);

    const expected = [_]struct { name: []const u8, alignment: u64, writable: bool, bytes: ?[]const u8 }{
        .{ .name = "first", .alignment = 1, .writable = true, .bytes = "\x01" },
        .{ .name = "counter", .alignment = 64, .writable = true, .bytes = "\x2e\xfb\xff\xff" },
        .{ .name = "blank", .alignment = 8, .writable = true, .bytes = null },
        .{ .name = "explicit", .alignment = 4, .writable = true, .bytes = "\x00\x00\x00\x00" },
        .{ .name = "if", .alignment = 32, .writable = false, .bytes = "\xcd\xab" },
        .{ .name = "file_tuple", .alignment = 4, .writable = false, .bytes = "\x00\x00\x00\x00" },
        .{ .name = "pair_tuple", .alignment = 2, .writable = false, .bytes = "\x01\x00" },
    };
    var seen: [expected.len]bool = @splat(false);
    const Elf = std.elf.Elf64;
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
    const sections = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
    for (sections) |table| {
        if (table.type != .SYMTAB) continue;
        const strings = image[sections[table.link].offset..];
        for (std.mem.bytesAsSlice(Elf.Sym, image[table.offset..][0..table.size])) |sym| {
            if (sym.info.type != .OBJECT) continue;
            const name = std.mem.sliceTo(strings[sym.name..], 0);
            for (expected, &seen) |want, *found| {
                if (!std.mem.eql(u8, name, want.name)) continue;
                try testing.expect(!found.* and sym.info.bind == .GLOBAL and sym.shndx != 0);
                found.* = true;
                const section = sections[sym.shndx];
                const section_names = image[sections[h.shstrndx].offset..];
                try testing.expectEqualStrings(if (!want.writable) ".rodata" else if (want.bytes == null) ".bss" else ".data", std.mem.sliceTo(section_names[section.name..], 0));
                try testing.expect(section.flags.shf.ALLOC and section.flags.shf.WRITE == want.writable);
                try testing.expect(section.addralign >= want.alignment and sym.value % want.alignment == 0);
                if (want.bytes) |bytes| {
                    try testing.expect(section.type == .PROGBITS and sym.size == bytes.len);
                    try testing.expectEqualSlices(u8, bytes, image[section.offset + sym.value ..][0..sym.size]);
                } else try testing.expect(section.type == .NOBITS and sym.size == 8);
                break;
            } else return error.UnexpectedSymbol;
        }
    }
    try testing.expect(std.mem.allEqual(bool, &seen, true));
}

test "export edits rebind the same cell through direct and pointer accesses" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const ptr = &count;
        \\const delta = &step;
        \\export const step: u8 = 3;
        \\export fn start() u8 { ptr.* += delta.*; return count + step; }
    ;
    try tests.checkSource(&s, body ++ "\nvar count: u8 = 1;", "start", 7);
    try tests.checkSource(&s, body ++ "\nexport var count: u8 = 0;", "start", 6);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.TypeMismatch, s.begin(body ++ "\nexport const count: u8 = 2;", "start"));
    inline for (.{ "0", "3" }) |n| try testing.expectError(error.OutOfRange, s.begin(body ++ "\nexport var count: u8 align(" ++ n ++ ") = 4;", "start"));
    try tests.checkSource(&s, body ++ "\nexport var count: u8 align(32) = 19;", "start", 25);
    try tests.checkSource(&s, body ++ "\nexport var count: u8 align(32) = 73;", "start", 79);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, body ++ "\nvar count: u8 = 5;", "start", 11);
}

test "data and code exports share a namespace across files" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "export const cell: u8 = 2;", "export fn cell() u8 { return 2; }" }) |other| {
        try testing.expectError(error.DuplicateSymbol, s.beginFiles(&.{
            .{ .path = "root.zig", .bytes = "const dep = @import(\"dep.zig\"); export var cell: u8 = 1; export fn start() u8 { return cell; }" },
            .{ .path = "dep.zig", .bytes = other },
        }, "start"));
    }
}

test "global placement requires runtime storage even in the generic address space" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\fn target() void {}
        \\const a addrspace(.generic) = target;
        \\const b align(8) = 2.5;
        \\const c: comptime_int linksection(".rodata") = 4;
        \\const unused align(4) = target;
        \\comptime { _ = a; }
        \\comptime { _ = b; }
        \\comptime { _ = c; }
    ));
    for ([_][]const u8{
        "cannot specify addrspace of function alias",
        "cannot specify alignment of comptime-only type",
        "cannot specify linksection of comptime-only type",
    }, 0..) |message, i| {
        const d = s.diagnosticAt(i) orelse return error.MissingDiagnostic;
        try testing.expectEqualStrings(message, d.reason.lowering);
    }
    try testing.expect(s.diagnosticAt(3) == null);
}

test "generic address space uses ordinary storage and calls across declaration edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\export fn start() u8 { return add(&count, step); }
        \\fn add(n: *u8, by: u8) addrspace(.generic) u8 { n.* += by; return n.*; }
        \\const step: u8 addrspace(.generic) = 7;
        \\var count: u8
    ;
    try tests.checkSource(&s, source ++ " = 3;", "start", 10);
    try testing.expectError(error.UnsupportedDeclaration, s.begin(source ++ " addrspace(.gs) = 3;", "start"));
    try testing.expectError(error.UnsupportedDeclaration, s.begin(source ++ " addrspace(.generic) linksection(\".custom\") = 3;", "start"));
    try tests.checkSource(&s, source ++ " addrspace(.generic) = 12;", "start", 19);
    try testing.expect(s.committed.?.reused > 0);
}

test "one executable honors alignment and placement of code, immutable and writable data" {
    const source =
        \\export fn bump() align(8192) addrspace(.generic) linksection(code) u8 {
        \\    count += seed;
        \\    return count;
        \\}
        \\export const seed: u8 align(64) addrspace(.generic) linksection(".rodata") = 21;
        \\export var count: u8 align(128) addrspace(.generic) linksection(".data") = 0;
        \\const code = ".text";
        \\pub fn main() u8 { return bump() + bump(); }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.requestMain("root.zig");
    try testing.expectEqual(null, try s.supply(source));
    try s.generate();
    const image = try s.finish();
    defer testing.allocator.free(image);
    const Elf = std.elf.Elf64;
    const h = std.mem.bytesAsValue(Elf.Ehdr, image[0..@sizeOf(Elf.Ehdr)]);
    const sections = std.mem.bytesAsSlice(Elf.Shdr, image[h.shoff..][0 .. @as(usize, h.shnum) * h.shentsize]);
    const names = image[sections[h.shstrndx].offset..];
    const expected = [_]struct { []const u8, []const u8, u64 }{
        .{ "bump", ".text", 8192 }, .{ "seed", ".rodata", 64 }, .{ "count", ".data", 128 },
    };
    var seen: [expected.len]bool = @splat(false);
    for (sections) |table| {
        if (table.type != .SYMTAB) continue;
        const strings = image[sections[table.link].offset..];
        for (std.mem.bytesAsSlice(Elf.Sym, image[table.offset..][0..table.size])) |sym| {
            for (expected, &seen) |want, *found| {
                const symbol, const section, const alignment = want;
                if (!std.mem.eql(u8, symbol, std.mem.sliceTo(strings[sym.name..], 0))) continue;
                try testing.expect(!found.* and sym.value % alignment == 0);
                try testing.expectEqualStrings(section, std.mem.sliceTo(names[sections[sym.shndx].name..], 0));
                found.* = true;
            }
        }
    }
    try testing.expect(std.mem.allEqual(bool, &seen, true));
    if (tests.native) try tests.execute(image, .{ .exited = 63 });
}

test "replayed private code and data reject invalid attributes independently" {
    inline for (.{
        .{ "fn f()", " u8 { return 9; }", "f()", ".text" },
        .{ "const n: u8", " = 9;", "n", ".rodata" },
        .{ "var n: u8", " = 9;", "n", ".data" },
    }) |case| {
        const prefix, const suffix, const expr, const section = case;
        var s = Session.init(testing.allocator);
        defer s.deinit();
        const head = "export fn start() u8 { return " ++ expr ++ "; } " ++ prefix ++ " align(";
        const tail = " linksection(section)" ++ suffix ++ " const section = ";
        const valid = tail ++ "\"" ++ section ++ "\";";
        try tests.checkSource(&s, head ++ "32)" ++ valid, "start", 9);
        try testing.expectError(error.OutOfRange, s.begin(head ++ "3)" ++ valid, "start"));
        try testing.expectError(error.UnsupportedDeclaration, s.begin(head ++ "32) addrspace(.gs)" ++ valid, "start"));
        try testing.expectError(error.UnsupportedDeclaration, s.begin(head ++ "32)" ++ tail ++ "\".other\";", "start"));
        try tests.checkSource(&s, head ++ "64)" ++ valid, "start", 9);
    }
}

test "folded local constants recheck placement when only the section alias changes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\export fn start() u8 {
        \\    const S = struct { const n: u8 align(32) linksection(section) = 9; };
        \\    return S.n;
        \\}
        \\const section =
    ;
    try tests.checkSource(&s, source ++ "\".rodata\";", "start", 9);
    try testing.expectError(error.UnsupportedDeclaration, s.begin(source ++ "\".data\";", "start"));
}

test "target-selected strings track the selected arm and its optional payload across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const platform = @import("builtin");
        \\const word = words.?[1];
        \\export fn start() u8 {
        \\    if (null == words) return 41;
        \\    return word[2];
        \\}
        \\const words: ?[2][]const u8 = switch (platform.target.cpu.arch) {
        \\    .aarch64 => .{ "other", "abc" },
        \\    .x86_64 =>
    ;
    const end = ", else => null };";
    try tests.checkSource(&s, source ++ ".{ \"foo\", \"zig\" }" ++ end, "start", 'g');
    try tests.checkSource(&s, source ++ ".{ \"foo\", \"zap\" }" ++ end, "start", 'p');
    try tests.checkSource(&s, source ++ "null" ++ end, "start", 41);
}

test "placed globals recheck table length and index aliases on replay" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const b = @import("builtin");
        \\const sections: ?[count][]const u8 = switch (b.target.ofmt) {
        \\    .elf => .{ ".rodata", ".data" }, else => @compileError("unused"),
        \\};
        \\const section = sections.?[slot];
        \\var counter: u8 linksection(section) = 19;
        \\export fn main() u8 { counter += 3; return counter; }
    ;
    const valid = source ++ "const count = 2; const slot = 1;";
    try tests.checkSource(&s, valid, "main", 22);
    inline for (.{ "const count = 1; const slot = 1;", "const count = 2; const slot = 0;", "const count = 2; const slot = 2;" }) |edit| {
        try testing.expectError(error.UnsupportedDeclaration, s.begin(source ++ edit, "main"));
    }
    try tests.checkSource(&s, valid, "main", 22);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "nested statics and callbacks honor target-selected sections through anytype" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const target_info = @import("builtin");
        \\const code = names.?[0];
        \\const writable = names.?[1];
        \\export fn start() u8 {
        \\    const State = struct {
        \\        const seed: u8 addrspace(.generic) linksection(".rodata") = 13;
        \\        var count: u8 linksection(writable) = 0;
        \\        fn next() linksection(code) u8 { return 5; }
        \\        fn read(ptr: anytype) u8 { return ptr.*; }
        \\        fn invoke(f: anytype) u8 { return f(); }
        \\    };
        \\    State.count = State.read(&State.seed) + State.invoke(&State.next);
        \\    return State.read(&State.count) + (comptime State.read(&State.seed)) + comptime State.invoke(&State.next);
        \\}
        \\const names: ?[2][]const u8 = switch (target_info.target.ofmt) { .elf =>
    ;
    const end = ", else => null };";
    try tests.checkSource(&s, source ++ ".{ \".text\", \".data\" }" ++ end, "start", 36);
    inline for (.{ ".{ \".data\", \".text\" }", ".{ \".text\", \".bss\" }", ".{ \".other\", \".data\" }", "null" }) |arm| {
        try testing.expectError(error.UnsupportedDeclaration, s.begin(source ++ arm ++ end, "start"));
    }
}

test "placed integer constants recheck section aliases when rebinding addresses" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const seed: u8 linksection(section) = 43;
        \\fn read(p: anytype) u8 { return p.*; }
        \\export fn start() u8 { return read(&seed); }
        \\const section =
    ;
    try tests.checkSource(&s, source ++ "\".rodata\";", "start", 43);
    inline for (.{ "\".data\"", "blk: { break :blk \".rodata\"; }", "section" }) |name| {
        try testing.expectError(error.UnsupportedDeclaration, s.begin(source ++ name ++ ";", "start"));
    }
}

test "nested functions check the whole address space before runtime and comptime calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn start() u8 { const S = struct { fn get() addrspace(";
    const suffix = ") u8 { return 9; } }; return S.get() + comptime S.get(); }";
    try tests.checkSource(&s, prefix ++ ".generic" ++ suffix, "start", 18);
    inline for (.{ ".fs", ".unknown", "blk: { break :blk .generic; }" }) |space| {
        try testing.expectError(error.UnsupportedDeclaration, s.begin(prefix ++ space ++ suffix, "start"));
    }
}

test "an optional global resolves the selected record alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct { const Inner = struct { const R = struct { n: u8 }; }; };
        \\var file: ?Outer.Inner.R = null;
        \\export fn start() u8 {
        \\    if (file != null) return 1;
        \\    const f: Outer.Inner.R = .{ .n = 42 };
        \\    file = f;
        \\    return file.?.n;
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\const A = struct { value: u32 };
        \\const B = struct { other: u8 };
        \\const Selected = switch (@sizeOf(usize)) { 8 => A, else => B };
        \\var saved: ?Selected = null;
        \\fn save(a: A) void { saved = a; }
        \\export fn start() u32 {
        \\    if (saved != null) return 1;
        \\    save(.{ .value = 42 });
        \\    return saved.?.value;
        \\}
    , "start", 42);
}

test "a sibling method assigns an undefined factory global with a pointer field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(T: type) type { return struct { ptr: ?*u32, value: T }; }
        \\const Store = struct {
        \\    var box: Box(void) = undefined;
        \\    fn save(p: *u32) void { box = .{ .ptr = p, .value = {} }; }
        \\    fn read() u32 { return box.ptr.?.*; }
        \\};
        \\export fn start() u32 { var n: u32 = 42; Store.save(&n); return Store.read(); }
    , "start", 42);
}

test "a sibling method initializes a static array of records in place" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { handle: u32, flag: bool };
        \\const Pair = struct {
        \\    var entries: [2]Entry = undefined;
        \\    fn reset(n: u32) void {
        \\        entries = .{ .{ .handle = n, .flag = false }, .{ .handle = n + 1, .flag = true } };
        \\    }
        \\    fn read() u32 {
        \\        if (entries[0].flag or !entries[1].flag) return 1;
        \\        return entries[1].handle;
        \\    }
        \\};
        \\export fn start() u32 { Pair.reset(41); return Pair.read(); }
    , "start", 42);
}

test "named global records honor explicit storage alignment across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ 16, 4096 }) |alignment| {
        const source = std.fmt.comptimePrint(
            \\const Table = struct {{ n: u8 }};
            \\var storage: Table align({d}) = undefined;
            \\export fn start() u8 {{
            \\    storage = .{{ .n = 42 }};
            \\    if (@intFromPtr(&storage) % {d} != 0) return 1;
            \\    return storage.n;
            \\}}
        , .{ alignment, alignment });
        try tests.checkSource(&s, source, "start", 42);
        try testing.expectEqual(alignment, s.committed.?.data.get("root.zig:storage").?.alignment);
    }
}

test "undefined global arrays retain storage and follow imported alignment edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const cfg = @import("cfg.zig");
        \\var data: [7]u8 align(cfg.unit) = undefined;
        \\fn get() []align(32) u8 { return &data; }
        \\fn put(n: u8) void { get()[1] = n; }
        \\export fn start() u8 {
        \\    put(42);
        \\    const buf = get();
        \\    if (@intFromPtr(buf.ptr) % 32 != 0) return 1;
        \\    return buf[1];
        \\}
        },
        .{ .path = "cfg.zig", .bytes = "pub const unit: usize = 64;" },
    };
    const image = try s.compileFiles(&files, "start");
    defer testing.allocator.free(image);
    try tests.checkImage(&files, "start", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    try testing.expectEqual(64, s.committed.?.data.get("root.zig:data").?.alignment);
    files[1].bytes = "pub const unit: usize = 16;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    inline for (.{ "0", "3", "-1", "536870912", "true" }) |invalid| {
        files[1].bytes = "pub const unit = " ++ invalid ++ ";";
        try testing.expectError(error.OutOfRange, s.beginFiles(&files, "start"));
    }
    files[1].bytes = "pub const unit: usize = 32;";
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqual(32, s.committed.?.data.get("root.zig:data").?.alignment);
}

test "a global array length follows edits to the recursive comptime callee" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\var data: [@as(usize, @intCast(count(5)))]u8 = undefined;
        \\export fn start() usize { return data.len; }
        \\fn count(n: i32) i32 {
        \\    if (n == 0) return 3;
        \\    return count(n - 1) +
    ;
    try tests.checkSource(&s, source ++ " 2; }", "start", 13);
    try testing.expectError(error.OutOfRange, s.begin(source ++ " -1; }", "start"));
    try tests.checkSource(&s, source ++ " 4; }", "start", 23);
}

test "array length calls are lazy, charged once per declaration and retried after failure" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn size(n: usize) usize {
        \\    var i: usize = 0;
        \\    while (i < n) : (i += 1) {}
        \\    return i;
        \\}
        \\fn spin() usize { return spin(); }
        \\var unused: [spin()]u8 = undefined;
        \\fn read() usize { return data.len + data.len; }
        \\export fn start() usize {
        \\    var local: [size(3) + 1]u8 = undefined;
        \\    _ = &local;
        \\    return read() + local.len;
        \\}
        \\var data: [
    ;
    const tail = "]u8 = undefined;";
    try tests.checkSource(&s, prefix ++ "2" ++ tail, "start", 8);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ "spin()" ++ tail, "start"));
    try testing.expectEqual(1000, s.diagnostic.?.reason.branch_quota);
    // Two evaluations of the global type would exceed the default quota.
    try tests.checkSource(&s, prefix ++ "size(600) - 500" ++ tail, "start", 204);
}

test "deferred close reads the live handle on each exit, including split and inlined returns" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var events: u8 = 0;
        \\fn close(fd: u8) void { events = 4 * events + fd; }
    ;
    const source =
        \\fn work(early: bool, left: bool) u8 {
        \\    var fd: u8 = 1;
        \\    defer close(fd);
        \\    fd += 1;
        \\    if (early) return fd;
        \\    defer fd += 1;
        \\    defer close(fd);
        \\    return if (left) fd else fd + 1;
        \\}
        \\export fn start() u8 {
        \\    const result = work(
    ;
    const tail = "); return events * 4 + result; }";
    // The low digit is the saved result. The preceding digits are the
    // handles closed, in time order, independent of the ZIR representation.
    inline for (.{
        .{ "true, false", &[_]u8{2}, 2 },
        .{ "false, true", &[_]u8{ 2, 3 }, 2 },
        .{ "false, false", &[_]u8{ 2, 3 }, 3 },
    }) |case| {
        var trace: u8 = 0;
        for (case[1]) |handle| trace = trace * 4 + handle;
        const expected = trace * 4 + case[2];
        try tests.checkSource(&s, prefix ++ "\n" ++ source ++ case[0] ++ tail, "start", expected);
        try tests.checkSource(&s, prefix ++ "\ninline " ++ source ++ case[0] ++ tail, "start", expected);
    }
}

test "a return guard in a loop runs function cleanup exactly once" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var events: u32 = 0;
        \\fn close(n: u8) void { events = events * 10 + n; }
        \\fn scan(target: u8) u8 {
        \\    var i: u8 = 1;
        \\    defer close(i);
        \\    while (i < 5) : (i += 1) {
        \\        if (i == target) return i;
        \\        if (i == 3 and target == 0) return 9;
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u32 {
        \\    const a = scan(2);
        \\    const b = scan(0);
        \\    const c = scan(7);
        \\    return events * 1000 + @as(u32, a) * 100 + b * 10 + c;
        \\}
    , "start", 235290);
}

test "function defers run after reading the result, newest first, on each reached exit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var n: u8 = 2;
        \\fn bump() void { n += 3; }
        \\fn read(early: bool) u8 {
        \\    defer n *= 2;
        \\    if (early) return n;
        \\    defer
    ;
    const suffix =
        \\    n += 1;
        \\    return n;
        \\}
        \\fn write(early: bool) void {
        \\    defer bump();
        \\    if (early) return;
        \\    n += 2;
        \\}
        \\fn fail(b: bool) !u8 {
        \\    defer n += 1;
        \\    if (b) return error.Bad;
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    const a = read(true);
        \\    const b = read(false);
        \\    write(true);
        \\    write(false);
        \\    return fail(true) catch a + b + n;
        \\}
    ;
    // read returns 2 and 5, leaving (5 + 3) * 2. The void exits
    // add 3 and 5, then the error exit adds 1.
    try tests.checkSource(&s, prefix ++ " bump();\n" ++ suffix, "start", 32);
    try tests.checkSource(&s, prefix ++ " n += 7;\n" ++ suffix, "start", 40);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ " read(true);\n" ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ " bump();\n" ++ suffix, "start", 32);
}

test "a comptime errdefer runs only on error exits after its registration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var events: u8 = 0;
        \\fn mark(id: u8) void { events = events * 4 + id; }
        \\fn work(bad: bool) error{Bad}!u8 {
        \\    defer mark(2);
        \\    errdefer mark(3);
    ;
    const fail = "if (bad) return error.Bad;";
    const guard = "errdefer comptime unreachable;";
    const tail =
        \\    defer mark(1);
        \\    return 7;
        \\}
        \\export fn start() u8 {
        \\    const n = work(false) catch 0;
        \\    const m = work(true) catch 0;
        \\    return events + n + m;
        \\}
    ;
    // Success records 1,2 and failure records 3,2. The saved result adds 7.
    try tests.checkSource(&s, head ++ fail ++ guard ++ tail, "start", 117);
    try testing.expectError(error.ReachedUnreachable, s.begin(head ++ guard ++ fail ++ tail, "start"));
    try tests.checkSource(&s, head ++ "errdefer comptime { if (@sizeOf(u32) != 4) unreachable; };" ++ fail ++ tail, "start", 117);
}

test "errdefer follows the saved result and interleaves with reached defers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var events: u8 = 0;
        \\fn mark(id: u8) void { events = events * 4 + id; }
        \\fn read(bad: bool) !u8 { mark(1); if (bad) return error.Bad; return events; }
        \\fn work(bad: bool) !u8 {
        \\    defer mark(2);
        \\    errdefer mark(3);
        \\    defer mark(1);
    ;
    inline for (.{
        "mark(1); return if (bad) error.Bad else events;",
        "return read(bad);",
        "return try read(bad);",
        "const n = try read(bad); errdefer mark(2); return n;",
    }) |body| {
        const source = prefix ++ "\n" ++ body ++ "\n} export fn start() u8 { const n = work(";
        // Success saves 1 before marks 1,2. Failure records 1,1,3,2 and never reaches the late registration.
        try tests.checkSource(&s, source ++ "false) catch 0; return events + n; }", "start", 23);
        try tests.checkSource(&s, source ++ "true) catch 0; return events + n; }", "start", 94);
    }
}

test "a labeled value unwinds only the scopes crossed by each exit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\var events: u32 = 0;
        \\fn mark(id: u32) void { events = events * 10 + id; }
        \\fn work(path: u8) error{Bad}!u8 {
        \\    defer mark(1);
        \\    errdefer mark(2);
        \\    const x: u8 = out: {
        \\        defer mark(3);
        \\        errdefer mark(4);
        \\        mark(5);
        \\        if (path == 1) return 8;
        \\        if (path == 2) return error.Bad;
        \\        break :out 7;
        \\    };
        \\    mark(6);
        \\    if (path == 3) return error.Bad;
        \\    return x;
        \\}
        \\export fn start() u8 { const n = work(
    ;
    inline for (.{ "0", "1", "2", "3" }, .{ "5361", "531", "54321", "53621" }, .{ 7, 8, 9, 9 }) |path, trace, expected| {
        try tests.checkSource(&s, source ++ path ++ ") catch 9; if (events != " ++ trace ++ ") return 0; return n; }", "start", expected);
    }
}

test "a captured catch can skip a record binding and break to its enclosing label" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\var events: u32 = 0;
        \\fn mark(id: u32) void { events = events * 10 + id; }
        \\const Info = struct { kind: u8, size: usize };
        \\fn read(path: u8) error{Missing,Bad,Done}!Info {
        \\    mark(5);
        \\    if (path == 1) return error.Missing;
        \\    if (path == 2) return error.Bad;
        \\    if (path == 3) return error.Done;
        \\    return .{ .kind = 7, .size = 42 };
        \\}
        \\fn check(kind: u8) bool { mark(6); return kind == 7; }
        \\fn work(path: u8) error{Bad}!u8 {
        \\    defer mark(1);
        \\    errdefer mark(2);
        \\    const found = out: {
        \\        defer mark(3);
        \\        errdefer mark(4);
        \\        const info = read(path) catch |err| switch (err) {
        \\            error.Missing => { mark(7); break :out false; },
        \\            error.Done => return 3,
        \\            else => |e| return e,
        \\        };
        \\        break :out check(info.kind);
        \\    };
        \\    mark(8);
        \\    return if (found) 1 else 2;
        \\}
        \\export fn start() u8 { const n = work(
    ;
    inline for (.{ "0", "1", "2", "3" }, .{ "56381", "57381", "54321", "531" }, .{ 1, 2, 9, 3 }) |path, trace, expected| {
        try tests.checkSource(&s, source ++ path ++ ") catch 9; if (events != " ++ trace ++ ") return 0; return n; }", "start", expected);
    }
}

test "void error exits run only the actions registered before each guard" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\var n: u8 = 1;
        \\fn check(x: u8) !void { if (x == 1) return error.Bad; }
        \\fn work(x: u8) !void {
        \\    errdefer n *= 3;
        \\    if (x == 0) return error.Early;
        \\    defer n += 2;
        \\    errdefer n *= 5;
        \\    try check(x);
        \\    n += 10;
        \\}
        \\fn run(x: u8) !u8 { try work(x); return 100 + n; }
        \\export fn start() u8 { return run(
    ;
    const tail = ") catch n; }";
    try tests.checkSource(&s, source ++ "0" ++ tail, "start", 3);
    try tests.checkSource(&s, source ++ "1" ++ tail, "start", 21);
    try tests.checkSource(&s, source ++ "2" ++ tail, "start", 113);
}

test "discarded calls and scoped cleanups follow the taken loop exit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var events: u32 = 0;
        \\fn mark(id: u32) u32 { events = events * 10 + id; return events; }
        \\fn record(id: u32) void { _ = mark(id); }
        \\fn work(stop: bool) u32 {
        \\    defer _ = mark(9);
        \\    var i: u32 = 0;
        \\    while (i < 3) : (i += 1) {
        \\        _ = mark(1);
        \\        defer record(i + 2);
        \\        if (i == 0) continue;
        \\        defer _ = mark(4);
        \\        if (stop) return mark(5);
        \\        if (i == 1) break;
        \\    }
        \\    return mark(6);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "export fn start() u8 { const n = work(true); if (n != 1215) return 0; return @intFromBool(events == 1215439); }", "start", 1);
    try tests.checkSource(&s, prefix ++ "export fn start() u8 { const n = work(false); if (n != 121436) return 0; return @intFromBool(events == 1214369); }", "start", 1);
}

test "else-if loop breaks carry arm writes and skip the step after cleanup" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var events: u32 = 0;
        \\fn mark(n: u8) u32 { events = events * 10 + n; return events; }
        \\fn run(stop: u8) u8 {
        \\    var n: u8 = 0;
        \\    while (n < 5) : (n += 1) {
        \\        defer _ = mark(n);
        \\        if (stop == 0) { n += 3; break; }
        \\        else if (n < stop) { n += 1; }
        \\        else { n += 2; break; }
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    if (run(0) != 3) return 1;
        \\    if (run(2) != 4) return 2;
        \\    return @intFromBool(events != 314);
        \\}
    , "start", 0);
}

test "fallthrough leaves only the innermost scope and reads deferred arguments at exit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var events: u32 = 0;
        \\fn mark(id: u32) u32 { events = events * 10 + id; return events; }
        \\export fn start() u8 {
        \\    var id: u32 = 1;
        \\    {
        \\        defer _ = mark(id);
        \\        for (0..2) |_| {
        \\            defer _ = mark(id);
        \\            _ = mark(4);
        \\            id += 1;
        \\        }
        \\        id += 2;
        \\    }
        \\    return @intFromBool(events == 42435);
        \\}
    , "start", 1);
    try testing.expectError(error.TypeMismatch, s.compile("fn fail() !u8 { return error.Bad; } export fn start() u8 { for (0..2) |_| _ = fail(); return 0; }", "start"));
}

test "inline ranges leave each iteration before repeating or breaking" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var events: usize = 0;
        \\fn mark(id: usize) usize { events = events * 10 + id; return events; }
        \\export fn start() u8 {
        \\    {
        \\        defer _ = mark(9);
        \\        inline for (1..6) |i| {
        \\            defer _ = mark(i);
        \\            if (i == 2) continue;
        \\            if (i == 3) { break; }
        \\            _ = mark(4);
        \\        }
        \\        _ = mark(5);
        \\    }
        \\    return @intFromBool(events == 412359);
        \\}
    , "start", 1);
}

test "block exits publish deferred assignments in reverse order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var n: u8 = 0;
        \\export fn start() u8 {
        \\    { defer n += 1; }
        \\    var x: u8 = n;
        \\    blk: {
        \\        defer x += 3;
        \\        defer x *= 5;
        \\        break :blk;
        \\    }
        \\    const before = value: { defer x += 1; break :value x; };
        \\    if (before != 8) return 0;
        \\    return x;
        \\}
    , "start", 9);
}

test "scoped errdefer selects a switch arm using a cleanup local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var n: u8 = 0;
        \\fn note(x: u8) void { n += x; }
        \\fn work(x: u8) !void {
        \\    if (x != 0) {
        \\        errdefer {
        \\            const v = x + 2;
        \\            switch (v) {
        \\                3 => note(17),
        \\                else => note(v),
        \\            }
        \\        }
        \\        if (x != 2) return error.Bad;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    work(2) catch return 1;
        \\    if (n != 0) return 2;
        \\    work(1) catch {};
        \\    work(23) catch {};
        \\    return n;
        \\}
    , "start", 42);
}

test "scoped errdefer blocks call in source order only on escaping errors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var events: u32 = 0;
        \\fn mark(n: u32) void { events = events * 10 + n; }
        \\fn fail() error{Bad}!void { return error.Bad; }
        \\fn work(n: u8) error{Bad}!void {
        \\    defer mark(1);
        \\    if (n < 4) {
        \\        errdefer { mark(2); mark(3); }
        \\        defer mark(4);
        \\        if (n == 0) return;
        \\        if (n == 1) return error.Bad;
        \\        if (n == 2) {
        \\            defer mark(5);
        \\            try fail();
        \\        }
        \\    }
        \\    mark(6);
        \\    return error.Bad;
        \\}
        \\fn run(n: u8) u32 {
        \\    events = 0;
        \\    work(n) catch return events;
        \\    return events + 100;
        \\}
        \\export fn start() u8 {
        \\    if (run(0) != 141) return 1;
        \\    if (run(1) != 4231) return 2;
        \\    if (run(2) != 54231) return 3;
        \\    if (run(3) != 461) return 4;
        \\    return 42;
        \\}
    , "start", 42);
}

test "deferred blocks keep their loop exits local and unwind only the selected return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\var events: u8 = 0;
        \\fn mark(id: u8) void {
        \\    errdefer events = 0;
        \\    events = events * 4 + id;
        \\}
        \\fn work(ok: bool, limit: u8) !u8 {
        \\    defer { mark(1); }
        \\    errdefer { mark(2); }
        \\    defer {
        \\        var i: u8 = 0;
        \\        while (i < limit) : (i += 1) {
        \\            if (i < 2) continue;
        \\            if (i == 3) break;
        \\        }
        \\        mark(i);
        \\    }
        \\    return if (ok) events else error.Bad;
        \\}
        \\export fn start() u8 {
        \\    var offset: u8 = 1;
        \\    const n = work(
    ;
    const tail =
        \\, 7) catch |err| recover: {
        \\        if (err != error.Bad) return 0;
        \\        offset = 10;
        \\        break :recover 2;
        \\    };
        \\    return events + n + offset;
        \\}
    ;
    // Base-four digits 31 plus saved zero and 1, or 321 plus recovery 2 and 10.
    try tests.checkSource(&s, source ++ "true" ++ tail, "start", 14);
    try tests.checkSource(&s, source ++ "false" ++ tail, "start", 69);
}

test "a handled error resumes before the enclosing defer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var n: u8 = 0;
        \\fn attempt(bad: bool) error{Bad}!void { if (bad) return error.Bad; }
        \\fn work(bad: bool) !void {
        \\    var x: u8 = 1;
        \\    defer n += x;
        \\    attempt(bad) catch |err| switch (err) {
        \\        error.Bad => x += 3,
        \\        else => |e| return e,
        \\    };
        \\    n *= 10;
        \\}
        \\export fn start() u8 {
        \\    work(false) catch unreachable;
        \\    work(true) catch unreachable;
        \\    return n;
        \\}
    , "start", 14);
}

test "scoped defer handles a failing call before the next cleanup" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var n: u8 = 0;
        \\fn mark() void { n += 1; }
        \\fn attempt(bad: bool) error{Bad}!void {
        \\    n *= 2;
        \\    if (bad) return error.Bad;
        \\    n += 3;
        \\}
        \\fn work(active: bool, bad: bool) void {
        \\    if (active) {
        \\        defer mark();
        \\        defer attempt(bad) catch {};
        \\        n += 5;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    work(false, false);
        \\    work(true, false);
        \\    work(true, true);
        \\    return n;
        \\}
    , "start", 39);
}

test "an error leaving an if runs its errdefer before the caller catches it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var n: u8 = 0;
        \\fn fail() !u8 {
        \\    if (n == 0) {
        \\        errdefer n += 1;
        \\        return error.Inner;
        \\    }
        \\    return error.Bad;
        \\}
        \\export fn start() u8 { return fail() catch n; }
    , "start", 1);
}

test "comptime returns the selected global address across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var a: u8 = 3;
        \\var b: u8 = 7;
        \\fn choose() *u8 { return &
    ;
    const body =
        \\; }
        \\export fn start() u8 {
        \\    const p = comptime choose();
        \\    const q = comptime &a;
        \\    p.* = 11;
        \\    return q.* + b;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "a" ++ body, "start", 18);
    try tests.checkSource(&s, prefix ++ "b" ++ body, "start", 14);
}

test "comptime record preserves a pointer to mutable storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Cell = struct { n: u8 };
        \\var cell = Cell{ .n = 5 };
        \\const View = struct { ptr: *Cell };
        \\fn view() View { return .{ .ptr = &cell }; }
        \\export fn start() u8 {
        \\    const v = comptime view();
        \\    const p = v.ptr;
        \\    p.n += 4;
        \\    return cell.n;
        \\}
    , "start", 9);
}

test "comptime compares global identities without demanding runtime storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var a: u8 = 7;
        \\var b: u8 = 7;
        \\fn address() *u8 { return &a; }
        \\fn check() u8 {
        \\    if (address() != &a) return 1;
        \\    if (address() == &b) return 2;
        \\    return 3;
        \\}
        \\export fn start() u8 { return comptime check(); }
    , "start", 3);
    try testing.expectEqual(0, s.committed.?.data.count());
}

test "a method on a typed file constant receives the selected initializer across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib =
        \\const T = struct {
        \\    n: u8,
        \\    pub fn add(self: @This(), b: u8) u8 { return self.n + b; }
        \\};
        \\pub const value: T = if (choose) .{ .n = 9 } else .{ .n = 1 };
        \\const choose =
    ;
    inline for (.{ "true", "false" }, .{ 12, 4 }) |choice, expected| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes =
            \\const lib = @import("lib.zig");
            \\export fn start() u8 { return lib.value.add(3); }
            },
            .{ .path = "lib.zig", .bytes = lib ++ choice ++ ";" },
        }, "start", expected);
    }
}

test "selected global method freezes the declaring cell across selector and method edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\var left: u8 = 0;
        \\export fn start() u8 {
        \\    const view = lib.selected;
        \\    if (@intFromPtr(view.ptr) == @intFromPtr(&lib.left)) return view.tag;
        \\    if (@intFromPtr(view.ptr) == @intFromPtr(&lib.right)) return view.tag + 10;
        \\    return 0;
        \\}
    ;
    const lib =
        \\pub var left: Cell = undefined;
        \\pub var right: Cell = undefined;
        \\pub const selected = if (choose) left.view() else right.view();
        \\const View = struct { ptr: *anyopaque, tag: u8 };
        \\const Cell = struct {
        \\    n: u8,
        \\    fn view(self: *Cell) View { return .{ .ptr = self, .tag =
    ;
    inline for (.{ "3", "3", "7" }, .{ "true", "false", "false" }, .{ 3, 13, 17 }) |tag, choice, expected| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "lib.zig", .bytes = lib ++ tag ++ " }; } }; const choose = " ++ choice ++ ";" },
        }, "start", expected);
    }
}

test "selected global method takes an address without reading or leaking storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const View = struct { ptr: *anyopaque, tag: u8 };
        \\var cell: Cell = undefined;
        \\const selected = if (enabled) cell.view() else @compileError("disabled");
        \\export fn start() u8 {
        \\    const v = selected;
        \\    if (@intFromPtr(v.ptr) != @intFromPtr(&cell)) return 0;
        \\    return v.tag;
        \\}
        \\const Cell = struct { n: u8, fn view(self: *Cell) View {
    ;
    const suffix = " } }; const enabled = true;";
    const valid = prefix ++ "return .{ .ptr = self, .tag = 7 };";
    try tests.checkSource(&s, valid ++ suffix, "start", 7);
    try testing.expectError(error.ComptimeError, s.begin(valid ++ " } }; const enabled = false;", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "return .{ .ptr = self, .tag = self.n };" ++ suffix, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "_ = self; var local: u8 = 1; return .{ .ptr = &local, .tag = 1 };" ++ suffix, "start"));
}

test "comptime returns a mutable global as an opaque context" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Cell = struct { n: u8 };
        \\var cell = Cell{ .n = 5 };
        \\var other: u8 = 5;
        \\const View = struct { context: ?*anyopaque, second: *anyopaque };
        \\fn view(p: *Cell) View { return .{ .context = p, .second = &other }; }
        \\export fn start() u8 {
        \\    const v = comptime view(&cell);
        \\    if (@intFromPtr(v.context) != @intFromPtr(&cell)) return 1;
        \\    if (@intFromPtr(v.second) != @intFromPtr(&other)) return 2;
        \\    return 9;
        \\}
    , "start", 9);
}

test "comptime arguments and transitive callees cannot access runtime globals" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var n: u8 = 7;
        \\fn id(x: u8) u8 { return x; }
        \\fn read() u8 { return n; }
        \\fn write() void { n = 9; }
        \\fn address() *u8 { return &n; }
        \\fn indirect() u8 { const p = address(); return p.*; }
        \\fn store(p: *u8) void { p.* = 9; }
        \\fn leak() usize { return @intFromPtr(&n); }
        \\fn forged() *u8 { return @as(*u8, @ptrFromInt(0x8000000000000000)); }
        \\fn nested() void { write(); }
        \\export fn start() u8 {
    ;
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "return comptime id(n); }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "return comptime read(); }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "return comptime indirect(); }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "comptime store(&n); return n; }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "return comptime leak(); }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "const p = comptime forged(); return p.*; }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "comptime nested(); return n; }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "comptime { n += 1; } return n; }", "start"));
}

test "global edits relink initial bytes and recompile only users of a changed type" {
    const gpa = testing.allocator;
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn bump() void { count += 3; }
        \\fn read() usize { return count; }
        \\export fn main() usize {
        \\    const before = read();
        \\    bump();
        \\    bump();
        \\    return before + read();
        \\}
    ;
    for ([_]struct { [:0]const u8, usize, []const u8 }{
        .{ "var count: u8 = 0;" ++ body, 0, "" },
        .{ "var count: u8 = 17;" ++ body, 3, "\x11" },
        .{ "var count: u16 = 510;" ++ body, 1, "\xfe\x01" },
        .{ "var count: u16 = undefined;" ++ body, 3, "\xaa\xaa" },
    }) |case| {
        const image = try s.compile(case[0], "main");
        defer gpa.free(image);
        try testing.expectEqual(case[1], s.committed.?.reused);
        const data = s.committed.?.data.values();
        try testing.expectEqual(1, data.len);
        if (case[2].len == 0) {
            try testing.expectEqual(.bss, data[0].kind);
            try testing.expectEqual(1, data[0].bss_size);
            if (tests.native) try tests.execute(image, .{ .exited = 6 });
        } else try testing.expectEqual(.data, data[0].kind);
        try testing.expectEqualSlices(u8, case[2], data[0].bytes);
        try tests.compareFresh(gpa, case[0], "main", image);
    }
    try testing.expectError(error.OutOfRange, s.compile("var count: u16 = 65536;" ++ body, "main"));
    try testing.expectError(error.NarrowingReturn, s.compile("var count: i16 = 510;" ++ body, "main"));
    gpa.free(try s.compile("var count: u16 = 3;" ++ body, "main"));
    try testing.expectEqual(3, s.committed.?.reused);
}

test "a constructor result assigned to a global copies fields with opaque defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Inner = struct { n: u8 };
        \\const State = struct {
        \\    x: u8,
        \\    inner: Inner = undefined,
        \\    fn init() State { return seed; }
        \\};
        \\var seed: State = .{ .x = 35, .inner = .{ .n = 7 } };
        \\var state: State = undefined;
        \\export fn start() u8 {
        \\    state = .init();
        \\    seed.x = 0;
        \\    return state.x + state.inner.n;
        \\}
    , "start", 42);
}

test "record globals keep one address per declaration and relink defaults across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const methods =
        \\    fn bump(self: *Counter) void { self.n += self.step; }
        \\    fn address(self: *const Counter) usize { return @intFromPtr(self); }
        \\};
    ;
    const body =
        \\var b = Counter{};
        \\fn add(p: *Counter) void { p.bump(); }
        \\export fn start() u8 {
        \\    const p = &a;
        \\    const old = a;
        \\    a.bump();
        \\    add(&a);
        \\    p.n += 4;
        \\    b.n += 2;
        \\    if (p != &a) return 0;
        \\    if (a.address() != @intFromPtr(&a)) return 1;
        \\    if (a.address() == b.address()) return 2;
        \\    return @intCast(a.n + old.n + b.n);
        \\}
    ;
    // a advances twice by step and once by four. The snapshot keeps its
    // initial value and b advances from seven to nine independently.
    inline for (.{
        .{ "3", "u16", "var a: Counter = .{ .n = 11 };", 41, 0 },
        .{ "3", "u16", "var a: Counter = .{ .n = 13 };", 45, 4 },
        .{ "5", "u16", "var a: Counter = .{ .n = 13 };", 49, 4 },
        .{ "5", "u32", "var a: Counter = .{ .n = 13 };", 49, 0 },
        .{ "5", "u32", "var a = Counter{ .n = 11, .step = 6 };", 47, 4 },
        .{ "5", "u32", "var a: Counter = .{};", 37, 4 },
    }) |case| {
        const source = "const Counter = struct { step: u8 = " ++ case[0] ++ ", n: " ++ case[1] ++ " = 7," ++ methods ++ case[2] ++ body;
        try tests.checkSource(&s, source, "start", case[3]);
        try testing.expectEqual(2, s.committed.?.data.count());
        try testing.expectEqual(case[4], s.committed.?.reused);
    }
}

test "record assignment updates existing field pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\var a: R = .{ .x = -2 };
        \\var b: R = undefined;
        \\export fn start() u8 {
        \\    const x = &a.x;
        \\    b = a;
        \\    a = .{ .x = 11 };
        \\    const first = x.*;
        \\    a = .{};
        \\    if (!a.flag) return 0;
        \\    return @intCast(first + x.* + b.x);
        \\}
    ;
    try tests.checkSource(&s, "const R = struct { flag: bool = true, x: i8 = -3 };" ++ body, "start", 6);
}

test "relinking checks even overridden record defaults and preserves the last good revision" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const read = "export fn start() u8 { return a.x; }";
    const body = "var a: R = .{ .x = 9 };" ++ read;
    const good = "const R = struct { x: u8 = 3 };" ++ body;
    try tests.checkSource(&s, good, "start", 9);
    try testing.expectError(error.OutOfRange, s.compile("const R = struct { x: u8 = 256 };" ++ body, "start"));
    try testing.expectError(error.MissingMember, s.compile("const R = struct { x: u8 }; var a: R = .{};" ++ read, "start"));
    try testing.expectError(error.TypeMismatch, s.compile("const R = struct { x: u8 }; const T = struct { x: u8 }; var a: R = T{ .x = 1 };" ++ read, "start"));
    try tests.checkSource(&s, good, "start", 9);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "qualified and lexical stores share the declaring namespace across alias edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const A = struct {
        \\    var n: u16 = 5;
        \\    fn inc() void { n += 3; }
        \\};
        \\const B = struct { var n: u16 = 9; };
        \\const Selected =
    ;
    const body =
        \\export fn start() u16 {
        \\    Selected.n *= 2;
        \\    A.inc();
        \\    return A.n * 10 + B.n;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ " A;" ++ body, "start", 139);
    try tests.checkSource(&s, prefix ++ " B;" ++ body, "start", 98);
    try testing.expectEqual(2, s.committed.?.data.count());
    try testing.expectEqual(2, s.committed.?.reused);
    try tests.checkSource(&s, prefix ++ " A;" ++ body, "start", 139);
}

test "an inferred method result keeps the address of its mutable global receiver" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const View = struct { data: *State };
        \\const Options = struct { extra: u32 = extraValue() };
        \\const State = struct {
        \\    n: u32,
        \\    scratch: [2]usize,
        \\    fn init(n: u32, options: Options) State {
        \\        return .{ .n = n + options.extra, .scratch = undefined };
        \\    }
        \\    fn view(self: *State) View { return .{ .data = self }; }
        \\};
        \\const handle = state.view();
        \\var state = State.init(10, .{});
        \\export fn start() u32 {
        \\    const v = handle;
        \\    v.data.n += 25;
        \\    return state.n;
        \\}
        \\fn extraValue() u32 { return
    ;
    try tests.checkSource(&s, source ++ " 7; }", "start", 42);
    try tests.checkSource(&s, source ++ " 9; }", "start", 44);
}

test "a frozen receiver preserves the global pointer but cannot read mutable storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var state: State = .{ .n = 17 };
        \\const selected: ?*State = &state;
        \\const view: View = selected.?.view();
        \\const State = struct {
        \\    n: u32,
        \\    fn view(self: *State) View { return .{ .data = self
    ;
    const body =
        \\ }; }
        \\};
        \\const View = struct { data:
    ;
    const start = " }; export fn start() u32 { const v = view; ";
    const write = start ++ "v.data.n += 25; return state.n; }";
    try tests.checkSource(&s, prefix ++ body ++ "*State" ++ write, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ body ++ "*const State" ++ write, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ body ++ "*State" ++ start ++ "v.data = &state; return state.n; }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ ".n" ++ body ++ "u32" ++ start ++ "return v.data; }", "start"));
}

test "a forward receiver can erase its global address but not its const qualifier" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const state =
        \\const Self = @This();
        \\const Part = @import("part.zig").Part;
        \\part: Part,
        \\var state: Self = .{ .part = .{ .value = 7 } };
        \\pub const singleton: *Self = &state;
        \\pub const View = struct { data: ?*anyopaque, missing: ?*anyopaque };
        \\pub fn address() usize { return @intFromPtr(&state); }
        \\pub fn view(self: *
    ;
    const body = "Self) View { return .{ .data = self, .missing = null }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const State = @import("state.zig");
        \\const selected: ?*State = State.singleton;
        \\const frozen: State.View = selected.?.view();
        \\export fn start() u8 {
        \\    const v = frozen;
        \\    if (frozen.missing != null or frozen.data == null) return 0;
        \\    if (@intFromPtr(v.data.?) != State.address()) return 1;
        \\    return 42;
        \\}
        },
        .{ .path = "state.zig", .bytes = state ++ body },
        .{ .path = "part.zig", .bytes = "pub const Part = struct { value: usize };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = state ++ "const " ++ body;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "global fields evaluate calls in reified integer widths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\marker: u8,
        \\const Self = @This();
        \\var state: Self = .{ .word = undefined, .marker = 42 };
        \\export fn start() u8 { return state.marker; }
        \\const Width = struct {
        \\    fn widen(comptime T: type, n: T) T { if (n > 15) unreachable; return n + 5; }
        \\    const Word = @Int(.unsigned, widen(usize, @min(@bitSizeOf(Slot), 16)));
        \\    const Slot =
    ;
    inline for (.{ "", "[3]" }, .{ u18, [3]u18 }) |prefix, Word| {
        const State = struct { word: Word, marker: u8 };
        try tests.checkSource(&s, "word: " ++ prefix ++ "Width.Word," ++ source ++ "u13; };", "start", 42);
        const atom = s.committed.?.data.get("root.zig:state").?;
        try testing.expectEqual(@sizeOf(State), atom.bytes.len);
        try testing.expectEqual(42, atom.bytes[@offsetOf(State, "marker")]);
    }
    try testing.expectError(error.ReachedUnreachable, s.begin("word: Width.Word," ++ source ++ "u19; };", "start"));
}

test "namespace checks size qualified extern siblings with string bounds and packed fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Prefix = extern struct { magic: [bytes.len]u8, flags: u16 };
        \\const Format = struct {
        \\    const Word = u64;
        \\    const Header = extern struct {
        \\        prefix: Prefix,
        \\        bits: packed struct(u32) { x: u13, y: u19 },
        \\        flags: Flags,
        \\        addr: Format.Word,
        \\    };
        \\    fn touch() u8 { return 42; }
        \\    comptime { if (@sizeOf(Format.Header) != 24) @compileError("wrong size"); }
        \\};
        \\export fn start() u8 { return Format.touch(); }
        \\const Flags = packed union
    ;
    const fields = " { all: u32, parts: packed struct(u32) { x: u13, y: u19 } };";
    const six = "const bytes = \"a\\x00bcde\";";
    try tests.checkSource(&s, prefix ++ "(u32)" ++ fields ++ six, "start", 42);
    try testing.expectError(error.ComptimeError, s.begin(prefix ++ "(u32)" ++ fields ++ "const bytes = \"a\\x00bcdef\";", "start"));
    try testing.expectError(error.UnsupportedUnionType, s.begin(prefix ++ fields ++ six, "start"));
}

test "nested extern array bounds use the declaring namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Self = @This();
        \\items: [3]Node.Storage,
        \\marker: u8,
        \\var state: Self = .{ .items = undefined, .marker = 40 };
        \\export fn start() u8 { const width = 2; return state.marker + width; }
        \\const Other = struct { const width = 5; comptime { @compileError("inactive"); } };
        \\const Node = struct {
    ;
    const storage =
        \\const Storage = extern struct {
        \\    a: u32, b: u32, name: [width]u8 align(@alignOf(usize)),
    ;
    inline for (.{ 120, 9 }) |width| {
        const Storage = extern struct { a: u32, b: u32, name: [width]u8 align(@alignOf(usize)) };
        const State = struct { items: [3]Storage, marker: u8 };
        try tests.checkSource(&s, prefix ++ std.fmt.comptimePrint("const width = {d};", .{width}) ++ storage ++
            "comptime { if (@sizeOf(Storage) % 4 != 0) @compileError(\"stride\"); } }; };", "start", 42);
        const atom = s.committed.?.data.get("root.zig:state").?;
        try testing.expectEqual(@sizeOf(State), atom.bytes.len);
        try testing.expectEqual(@alignOf(State), atom.alignment);
        try testing.expectEqual(40, atom.bytes[@offsetOf(State, "marker")]);
        const query = std.fmt.comptimePrint("const Node = struct {{ const width = {d};", .{width}) ++ storage ++
            "comptime { if (@sizeOf(Storage) % 4 != 0) @compileError(\"stride\"); } }; };" ++
            "export fn start() u8 { return @sizeOf(Node.Storage); }";
        try tests.checkSource(&s, query, "start", @sizeOf(Storage));
    }
    const active = prefix ++ "const width = 120;" ++ storage;
    try testing.expectError(error.ComptimeError, s.begin(active ++ "comptime { if (@sizeOf(Storage) == 128) @compileError(\"active\"); } }; };", "start"));
    try testing.expectError(error.Lowering, s.begin(active ++ "const width = 8; }; };", "start"));
    try testing.expectError(error.Lowering, s.begin(prefix ++ storage ++ "}; };", "start"));
}

test "undefined array fields follow named lengths and qualified enum layouts" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Self = @This();
        \\const api = @import("api.zig");
        \\const count = api.capacity - 1;
        \\parents: [count]api.Node.Parent,
        \\marker: u8,
        \\var state: Self = .{ .parents = undefined, .marker = 41 };
        \\export fn start() u8 { state.marker += 1; return state.marker; }
        },
        .{ .path = "api.zig", .bytes = undefined },
    };
    inline for (.{ 4, 8, 8 }, .{ u8, u8, u16 }) |capacity, Tag| {
        const Parent = enum(Tag) { unused = std.math.maxInt(Tag) - 1, none = std.math.maxInt(Tag), _ };
        const State = struct { parents: [capacity - 1]Parent, marker: u8 };
        files[1].bytes = std.fmt.comptimePrint(
            \\pub const capacity = {d};
            \\pub const Node = struct {{
            \\    pub const Parent = enum({s}) {{ unused = {d}, none = {d}, _ }};
            \\    pub fn unused() void {{ @compileError("not demanded"); }}
            \\}};
        , .{ capacity, @typeName(Tag), std.math.maxInt(Tag) - 1, std.math.maxInt(Tag) });
        try tests.checkFiles(&s, &files, "start", 42);
        const atom = s.committed.?.data.get("root.zig:state").?;
        try testing.expectEqual(@sizeOf(State), atom.bytes.len);
        try testing.expectEqual(@alignOf(State), atom.alignment);
        const bytes: [@sizeOf(@FieldType(State, "parents"))]u8 = @splat(0xaa);
        try testing.expectEqualSlices(u8, &bytes, atom.bytes[@offsetOf(State, "parents")..][0..bytes.len]);
        try testing.expectEqual(41, atom.bytes[@offsetOf(State, "marker")]);
    }
}

test "null optional factory fields follow payload edits without demanding methods" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const E = error{Failed};
        \\const Self = @This();
        \\worker: ?api.Job(E!api.Payload),
        \\marker: u8,
        \\var state: Self = .{ .worker = null, .marker = 41 };
        \\export fn start() u8 { state.marker += 1; return state.marker + @sizeOf(Self); }
        },
        .{ .path = "api.zig", .bytes = undefined },
    };
    const factory =
        \\pub fn Job(Result: type) type {
        \\    return struct {
        \\        handle: ?*anyopaque,
        \\        result: Result,
        \\        pub fn unused() void { @compileError("not demanded"); }
        \\    };
        \\}
    ;
    inline for (.{ void, u64, u8 }) |Payload| {
        const Job = struct { handle: ?*anyopaque, result: error{Failed}!Payload };
        const State = struct { worker: ?Job, marker: u8 };
        files[1].bytes = factory ++ "\npub const Payload = " ++ @typeName(Payload) ++ ";";
        try tests.checkFiles(&s, &files, "start", 42 + @sizeOf(State));
        const atom = s.committed.?.data.get("root.zig:state").?;
        try testing.expectEqual(@sizeOf(State), atom.bytes.len);
        try testing.expectEqual(@alignOf(State), atom.alignment);
        try testing.expectEqual(0, atom.bytes[@offsetOf(State, "worker") + @sizeOf(Job)]);
        try testing.expectEqual(41, atom.bytes[@offsetOf(State, "marker")]);
    }
}

test "packed global fields encode enum and integer parts at their bit offsets" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Index = enum(u8) { none = 255, first = 3, _ };
        \\const Entry = packed struct(u32) { head: Index, generation: u24 };
        \\const Other = packed struct(u32) { head: Index, generation: u24 };
        \\entry: Entry,
        \\marker: u8,
        \\export fn start() u8 { return state.marker; }
        \\var state: @This() = .{ .marker = 42, .entry =
    ;
    try tests.checkSource(&s, source ++ ".{ .generation = 0x123456, .head = .none } };", "start", 42);
    const atom = s.committed.?.data.get("root.zig:state").?;
    try testing.expectEqualSlices(u8, &.{ 255, 0x56, 0x34, 0x12, 42 }, atom.bytes[0..5]);
    try tests.checkSource(&s, source ++ "undefined };", "start", 42);
    try testing.expectEqualSlices(u8, &.{ 0xaa, 0xaa, 0xaa, 0xaa, 42 }, s.committed.?.data.get("root.zig:state").?.bytes[0..5]);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "Other{ .head = .first, .generation = 0 } };", "start"));
    try testing.expectError(error.OutOfRange, s.begin(source ++ ".{ .head = .first, .generation = 0x1000000 } };", "start"));
}

test "inactive error set payloads reserve storage in tagged globals" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Status = union(enum) { failed: ";
    const tail =
        \\, ready };
        \\status: Status,
        \\marker: u8,
        \\export fn start() u8 { return state.marker; }
        \\var state: @This() = .{ .marker = 42, .status =
    ;
    inline for (.{ "error{}", "error{One}", "error{One,Two}" }) |errors| {
        try tests.checkSource(&s, head ++ errors ++ tail ++ ".ready };", "start", 42);
        const atom = s.committed.?.data.get("root.zig:state").?;
        try testing.expectEqual(6, atom.bytes.len);
        try testing.expectEqual(2, atom.alignment);
        try testing.expectEqual(1, atom.bytes[2]);
        try testing.expectEqual(42, atom.bytes[4]);
    }
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "error{One}" ++ tail ++ ".failed };", "start"));
}

test "a file singleton selects a tagged payload before laying out mutable fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Self = @This();
        \\const Mode = union(enum) { off: if (visible) void else noreturn, on, other: if (enabled) u64 else noreturn };
        \\mode: Mode,
        \\pending: bool,
        \\var state: Self = .{ .mode = .on, .pending = true };
        \\export fn start() u8 {
        \\    if (!state.pending) return 1;
        \\    state.pending = false;
        \\    if (state.pending) return 2;
        \\    return 42;
        \\}
    ;
    inline for (.{ false, true, true }, .{ false, false, true }) |visible, enabled| {
        const Mode = union(enum) { off: if (visible) void else noreturn, on, other: if (enabled) u64 else noreturn };
        const State = struct { mode: Mode, pending: bool };
        const flags = std.fmt.comptimePrint("const visible = {}; const enabled = {};\n", .{ visible, enabled });
        try tests.checkSource(&s, flags ++ body, "start", 42);
        const atom = s.committed.?.data.get("root.zig:state").?;
        try testing.expectEqual(@sizeOf(State), atom.bytes.len);
        try testing.expectEqual(1, atom.bytes[@offsetOf(State, "pending")]);
    }
}

test "a file singleton follows imported field layout changes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Self = @This();
        \\const Part = @import("child.zig").Part;
        \\part: Part,
        \\count: u8 = 3,
        \\const initial: Self = .{ .part = .{ .large = 21, .small = 18 } };
        \\var state: Self = .initial;
        \\export fn start() u32 {
        \\    state.count += 1;
        \\    return state.part.large * 2 + state.part.small + state.count;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "child.zig", .bytes = "pub const Part = struct { small: u8, large: u32 };" },
    };
    try tests.checkFiles(&s, &files, "start", 64);
    files[1].bytes = "pub const Part = struct { small: u32, large: u32 };";
    try tests.checkFiles(&s, &files, "start", 64);
    files[1].bytes = "pub const Part = struct { small: u32, large: u32, extra: u8 };";
    try testing.expectError(error.MissingMember, s.compileFiles(&files, "start"));
}

test "nested global defaults select only the live arm in the declaring scope across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const windows = true;
        \\const lib = @import("lib.zig");
        \\const Root = struct { state: lib.State = .{} };
        \\var data: Root = .{};
        \\export fn start() u8 { return data.state.writer.file.n; }
    ;
    const lib =
        \\const File = struct { n: u8 };
        \\const Writer = struct { file: File };
        \\pub const State = struct {
        \\    writer: Writer = .{ .file = if (windows) .{ .n = 19 } else .{ .n = if (windows) @compileError("dead") else 7 } },
        \\    const windows =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib ++ "false; };" },
    };
    try tests.checkFiles(&s, &files, "start", 7);
    files[1].bytes = lib ++ "true; };";
    try tests.checkFiles(&s, &files, "start", 19);
}

test "forwarded factories bind nested element types and recheck the selected initializer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const factory =
        \\pub const Mode = enum { special };
        \\pub fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    if (mode) |_| @compileError("inactive");
        \\    return struct {
        \\        const Self = @This();
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        items: Slice,
        \\        capacity: usize,
        \\        pub const empty: Self = .{ .items = &.{}, .capacity =
    ;
    const end = " }; }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const List = api.List;
        \\const Part = struct { id: u8, const Range = struct { size: usize }; };
        \\parts: api.List(Part),
        \\ranges: List(Part.Range),
        \\var state: @This() = .{ .parts = .empty, .ranges = .empty };
        \\export fn start() usize {
        \\    state.parts.capacity += 2;
        \\    return state.parts.capacity + state.ranges.capacity + state.ranges.items.len;
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\pub fn List(comptime T: type) type { return lib.Make(T, null); }
        },
        .{ .path = "lib.zig", .bytes = factory ++ " 20" ++ end },
    };
    const before = try s.compileFiles(&files, "start");
    defer testing.allocator.free(before);
    if (tests.native) try tests.execute(before, .{ .exited = 42 });
    files[2].bytes = factory ++ " -1" ++ end;
    try testing.expectError(error.OutOfRange, s.compileFiles(&files, "start"));
    files[2].bytes = factory ++ " 7" ++ end;
    const after = try s.compileFiles(&files, "start");
    defer testing.allocator.free(after);
    if (tests.native) try tests.execute(after, .{ .exited = 16 });
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    const clean = try fresh.compileFiles(&files, "start");
    defer testing.allocator.free(clean);
    try testing.expectEqualSlices(u8, clean, after);

    files[0].bytes =
        \\const api = @import("api.zig");
        \\const State = struct { stack: api.List(struct { id: usize }) = .empty, marker: usize };
        \\fn make() State { return .{ .marker = 42 }; }
        \\export fn start() usize { return make().marker; }
    ;
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = factory ++ " -1" ++ end;
    try testing.expectError(error.OutOfRange, s.beginFiles(&files, "start"));
    files[2].bytes = factory ++ " 7" ++ end;

    const head = "const api = @import(\"api.zig\"); const State = struct { stack: api.List(struct { id: usize, ";
    const tail = " }) }; export fn start() usize { return @sizeOf(State); }";
    files[0].bytes = head ++ "count: u8," ++ tail;
    try tests.checkFiles(&s, &files, "start", 24);
    files[0].bytes = head ++ "comptime { @compileError(\"not inert\"); }" ++ tail;
    try testing.expectError(error.UnsupportedDeclaration, s.beginFiles(&files, "start"));

    const size = factory ++
        \\ 0 };
        \\        pub fn size(self: *Self) usize {
        \\            const view = self.items.ptr[0..self.capacity];
        \\            return bytes(view);
        \\        }
        \\    };
        \\}
        \\fn bytes(view: anytype) usize {
    ;
    const measure = "return @sizeOf(@typeInfo(@TypeOf(view)).pointer.child); }";
    files[2].bytes = size ++ measure;
    const use =
        \\ }) = .empty };
        \\fn run(s: *State) usize { return s.stack.size(); }
        \\export fn start() usize { var state: State = .{}; return run(&state); }
    ;
    files[0].bytes = head ++ "code: u8" ++ use;
    try tests.checkFiles(&s, &files, "start", 16);
    files[0].bytes = head ++ use;
    try tests.checkFiles(&s, &files, "start", 8);
    files[0].bytes = "const Bad = 3; " ++ head ++ "code: Bad" ++ use;
    try testing.expectError(error.UnsupportedSignature, s.beginFiles(&files, "start"));

    const rule = "const Rule = union(enum) { none, pair: struct { x: u8, y: i64 }, data: ";
    const fields = " }; const Range = struct { first: usize, len: u8 }; " ++ head ++ "rule: Rule, range: Range" ++ use;
    files[0].bytes = rule ++ "[]const u8" ++ fields;
    try tests.checkFiles(&s, &files, "start", 48);
    files[0].bytes = rule ++ "[]u8" ++ fields;
    try tests.checkFiles(&s, &files, "start", 48);
    files[0].bytes = rule ++ "[]const u8, other: *u8" ++ fields;
    try tests.checkFiles(&s, &files, "start", 48);

    // Copying the empty slice is valid for all three same-stride payloads.
    files[2].bytes = size ++ "const n = view.len / 2; @memcpy(view[0..n], view[n..]);" ++ measure;
    try tests.checkFiles(&s, &files, "start", 48);
    files[0].bytes = rule ++ "[]u8" ++ fields;
    try tests.checkFiles(&s, &files, "start", 48);
    files[0].bytes = rule ++ "[]const u8" ++ fields;
    try tests.checkFiles(&s, &files, "start", 48);

    files[2].bytes = factory ++
        \\ 0 };
        \\        pub fn pop(self: *Self) ?T {
        \\            if (self.items.len == 0) return null;
        \\            const val = self.items[self.items.len - 1];
        \\            self.items[self.items.len - 1] = undefined;
        \\            self.items.len -= 1;
        \\            return val;
        \\        }
        \\    };
        \\}
    ;
    files[0].bytes = rule ++ "[]const u8 }; const Range = struct { first: usize, len: u8 }; " ++ head ++
        \\rule: Rule, range: Range }) = .empty };
        \\fn run(s: *State) usize {
        \\    const val = s.stack.pop() orelse return 0;
        \\    return val.range.first;
        \\}
        \\export fn start() usize {
        \\    var state: State = .{};
        \\    var data = [_]usize{ 0, 0, 0, 0, 19, 2, 0, 0, 0, 0, 42, 3 };
        \\    const raw: [*]usize = @ptrFromInt(@intFromPtr(&state));
        \\    raw[0] = @intFromPtr(&data);
        \\    raw[1] = 2;
        \\    raw[2] = 2;
        \\    if (run(&state) != 42 or run(&state) != 19) return 1;
        \\    return run(&state);
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 0);

    // A scalar-only declaration already has a file-cached record. The
    // element load and optional return must agree on that exact type.
    files[0].bytes = head ++
        \\code: usize }) = .empty };
        \\fn run(s: *State, alias: [*]usize) usize {
        \\    const val = s.stack.pop() orelse return 7;
        \\    alias[0] = 99;
        \\    return val.id * 10 + val.code;
        \\}
        \\export fn start() usize {
        \\    var state: State = .{};
        \\    var data = [_]usize{ 4, 2 };
        \\    const raw: [*]usize = @ptrFromInt(@intFromPtr(&state));
        \\    raw[0] = @intFromPtr(&data);
        \\    raw[1] = 1;
        \\    raw[2] = 1;
        \\    if (run(&state, &data) != 42 or data[0] != 99) return 1;
        \\    return run(&state, &data);
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 7);
}

test "labeled optional and error guards borrow only the successful field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const E = error{Missing};
        \\const Item = struct {
        \\    cached: ?(E!Data),
        \\    const Data = struct { n: usize };
        \\};
        \\const Raw = struct { n: usize, code: usize, present: usize };
        \\fn put(p: *Item) void {
        \\    found: {
        \\        const v = &(p.cached orelse break :found catch break :found);
        \\        v.n += 20;
        \\    }
        \\}
        \\export fn start() usize {
        \\    var absent: Raw = .{ .n = 3, .code = 0, .present = 0 };
        \\    var failed: Raw = .{ .n = 8, .code = 1, .present = 1 };
        \\    var ok: Raw = .{ .n = 11, .code = 0, .present = 1 };
        \\    put(@ptrCast(&absent));
        \\    put(@ptrCast(&failed));
        \\    put(@ptrCast(&ok));
        \\    if (absent.n != 3 or failed.n != 8) return 0;
        \\    return ok.n;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 31);
}

test "anytype pointers keep their declaring symbol across imported layout edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Ctx = struct { inner: api.Inner, n: usize };
        \\fn update(ctx: anytype) void { ctx.n += ctx.inner.x; }
        \\export fn start() usize {
        \\    var ctx: Ctx = .{ .inner = .{ .x = 13 }, .n = 29 };
        \\    update(&ctx);
        \\    return ctx.n;
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub const Inner = struct { x: usize };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Inner = struct { pad: usize = 7, x: usize };";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a slice of an imported record array borrows only the selected elements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Buffer = struct { buf: [3]api.Cell, len: usize };
        \\const Raw = struct { buf: [6]usize, len: usize };
        \\fn update(p: *Buffer) void {
        \\    for (p.buf[1..p.len]) |*item| item.bump();
        \\}
        \\export fn start() usize {
        \\    var raw: Raw = .{ .buf = .{ 1, 2, 13, 29, 4, 5 }, .len = 2 };
        \\    update(@ptrCast(&raw));
        \\    if (raw.buf[1] != 2 or raw.buf[5] != 5) return 1;
        \\    return raw.buf[3];
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\pub const Cell = struct {
        \\    a: usize,
        \\    b: usize,
        \\    pub fn bump(self: *Cell) void { self.b += self.a; }
        \\};
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "optional record slice fields distinguish null from a present empty slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Words = struct { ptr: usize, len: usize };
        \\const Entry = struct { code: usize, mark: usize };
        \\const enabled = true;
        \\const State = struct { cache: if (enabled) ?[]Entry else ?noreturn };
        \\const Raw = struct { cache: []Entry };
        \\fn lookup(s: *State) usize {
        \\    if (s.cache) |cache| {
        \\        if (cache.len == 0) return 2;
        \\        return cache[1].mark;
        \\    }
        \\    return 1;
        \\}
        \\export fn start() usize {
        \\    var entries = [_]Entry{ .{ .code = 7, .mark = 3 }, .{ .code = 9, .mark = 39 } };
        \\    var full: Raw = .{ .cache = &entries };
        \\    var empty: Raw = .{ .cache = entries[0..0] };
        \\    var absent = Words{ .ptr = 0, .len = 6 };
        \\    return lookup(@ptrCast(&full)) + lookup(@ptrCast(&empty)) + lookup(@ptrCast(&absent));
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "memset resolves a record literal in the slice element's file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Rule = union(enum) { skip, use: usize };
        \\pub const Entry = struct {
        \\    key: usize,
        \\    rule: Rule,
        \\    pub const reset: Entry = .{ .rule = undefined, .key =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const State = struct { cache: ?[]api.Entry };
        \\const Raw = struct { cache: []usize };
        \\fn reset(s: *State) usize {
        \\    if (s.cache) |cache| {
        \\        @memset(cache, .reset);
        \\        return cache[0].key + cache[1].key;
        \\    }
        \\    return 1;
        \\}
        \\export fn start() usize {
        \\    var words = [_]usize{ 1, 2, 3, 4, 5, 7, 6 };
        \\    var raw: Raw = .{ .cache = words[0..2] };
        \\    return reset(@ptrCast(&raw)) + words[6];
        \\}
        },
        .{ .path = "api.zig", .bytes = head ++ " 18 }; };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = head ++ " 11 }; };";
    try tests.checkFiles(&s, &files, "start", 28);
}

test "a forwarded slice uses its element stride for captures and indexed addresses" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api =
        \\pub const Mode = enum { special };
        \\pub fn List(comptime T: type) type { return Make(T, null); }
        \\fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        items: Slice,
        \\        const Self = @This();
        \\        pub const empty: Self = .{ .items = &.{} };
        \\        const Slice = if (mode) |_| []const T else
    ;
    const mutable = api ++ " []T; }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Entry = struct { start: usize, len: usize, index: usize };
        \\const State = struct { ranges: api.List(Entry) };
        \\const Raw = struct { items: []Entry };
        \\fn find(s: *State, addr: usize) error{Missing}!*Entry {
        \\    for (s.ranges.items) |*r| {
        \\        if (addr >= r.start and addr < r.start + r.len) return &s.ranges.items[r.index];
        \\    }
        \\    return error.Missing;
        \\}
        \\export fn start() usize {
        \\    var entries = [_]Entry{
        \\        .{ .start = 1, .len = 2, .index = 0 },
        \\        .{ .start = 8, .len = 4, .index = 2 },
        \\        .{ .start = 42, .len = 1, .index = 1 },
        \\    };
        \\    var raw: Raw = .{ .items = &entries };
        \\    const hit = find(@ptrCast(&raw), 11) catch return 1;
        \\    return hit.start;
        \\}
        },
        .{ .path = "api.zig", .bytes = mutable },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = api ++ " []const T; }; }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = mutable;
    try tests.checkFiles(&s, &files, "start", 42);

    const head =
        \\const api = @import("api.zig");
        \\const Node = struct { pub const Index = enum(
    ;
    const tail =
        \\) { first = 5, last = 42, _ }; };
        \\const State = struct { ids: api.List(Node.Index) };
        \\const Raw = struct { items: []u32 };
        \\fn read(s: *State) usize { return inspect(s.ids.items); }
        \\fn inspect(ids: anytype) usize {
        \\    const info = @typeInfo(@TypeOf(ids)).pointer;
        \\    return @alignOf(info.child) + @backingInt(ids[1]);
        \\}
        \\export fn start() usize {
        \\    const state: State = .{ .ids = .empty };
        \\    var ids = [_]u32{ 0x05050505, 42 };
        \\    var raw: Raw = .{ .items = &ids };
        \\    return state.ids.items.len + read(@ptrCast(&raw));
        \\}
    ;
    files[0].bytes = head ++ "u32" ++ tail;
    try tests.checkFiles(&s, &files, "start", 46);
    files[0].bytes = head ++ "u8" ++ tail;
    try tests.checkFiles(&s, &files, "start", 6);
}

test "forwarded factory methods take a captured record by value and return its address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Entry = struct { n: api.Number };
        \\const State = struct { list: api.List(Entry) };
        \\const Raw = struct { items: []Entry };
        \\fn write(s: *State) usize { return s.list.score(.{ .n = 40 }) catch 0; }
        \\export fn start() usize {
        \\    var entries: [2]Entry = undefined;
        \\    var raw: Raw = .{ .items = &entries };
        \\    const bytes = write(@ptrCast(&raw));
        \\    if (bytes != 16) return 1;
        \\    return entries[1].n + 2;
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\pub const Number = usize;
        \\const Mode = enum { special };
        \\pub fn List(comptime T: type) type { return Make(T, null); }
        \\fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        items: Slice,
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        fn second(self: *@This()) *T { return &self.items[1]; }
        \\        fn slot(self: *@This()) error{Short}!*T {
        \\            if (self.items.len < 2) return error.Short;
        \\            return self.second();
        \\        }
        \\        pub fn score(self: *@This(), item: T) error{Short}!usize {
        \\            const ptr = try self.slot();
        \\            ptr.* = item;
        \\            return self.items.len * @sizeOf(T);
        \\        }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a computed record view replaces only the captured slice pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Parent = struct { const Entry = struct { n: usize, m: usize, k: usize }; };
        \\const State = struct { list: api.List(Parent.Entry) };
        \\const Raw = struct { items: []Parent.Entry };
        \\fn slide(s: *State) void { s.list.slide(); }
        \\export fn start() usize {
        \\    var entries: [3]Parent.Entry = undefined;
        \\    entries[1] = .{ .n = 40, .m = 4, .k = 3 };
        \\    var raw: Raw = .{ .items = entries[0..2] };
        \\    slide(@ptrCast(&raw));
        \\    return raw.items[0].n + raw.items.len;
        \\}
        },
        .{ .path = "mode.zig", .bytes =
        \\pub const Mode = enum(u8) {
        \\    first = 42, second = 77,
        \\    fn choose(n: usize) Mode { return if (n == 8) .first else .second; }
        \\    pub inline fn of(comptime T: type) Mode { return comptime choose(@alignOf(T)); }
        \\};
        },
        .{ .path = "api.zig", .bytes =
        \\const Mode = @import("mode.zig").Mode;
        \\pub fn List(comptime T: type) type { return Make(T, null); }
        \\fn View(comptime P: type) type {
        \\    const info = @typeInfo(P).pointer;
        \\    return @Pointer(.slice, info.attrs, info.child, null);
        \\}
        \\fn tail(items: anytype) View(@TypeOf(items)) { return items[1..]; }
        \\inline fn aligned(comptime T: type, comptime alignment: ?Mode, items: []T) error{Short}![]align(@alignOf(T)) T {
        \\    const a: Mode = alignment orelse comptime .of(T);
        \\    if (a != .first or items.len == 0) return error.Short;
        \\    const p: [*]align(@alignOf(T)) T = @ptrCast(items.ptr);
        \\    return p[0..items.len];
        \\}
        \\fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        items: Slice,
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        pub fn slide(self: *@This()) void {
        \\            const rest = aligned(T, mode, tail(self.items)) catch return;
        \\            self.items.ptr = rest.ptr;
        \\        }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "writes through a borrowed factory field follow same-size specialization edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const factory =
        \\pub const Mode = enum { special };
        \\pub fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    if (mode) |_| @compileError("inactive");
        \\    return struct {
        \\        const Self = @This();
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        items: Slice,
    ;
    const end = " pub const empty: Self = .{ .items = &.{}, .capacity = 5, .guard = ";
    const state =
        \\const api = @import("api.zig");
        \\const A = struct { x: u32 };
        \\const B = struct { y: u32 };
        \\const Self = @This();
        \\pub const init: Self = .{ .left = .empty, .right = .empty };
        \\left: api.List(A),
        \\right: api.
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const State = @import("state.zig");
        \\inline fn get() !*State {
        \\    const S = struct { var cell: State = .init; };
        \\    return &S.cell;
        \\}
        \\export fn start() usize {
        \\    const first = get() catch return 1;
        \\    first.right.capacity = 30;
        \\    const second = get() catch return 2;
        \\    if (second.right.capacity != 30 or second.left.capacity != 5) return 3;
        \\    return second.right.guard;
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const alt = @import("alt.zig");
        \\pub fn List(comptime T: type) type { return lib.Make(T, null); }
        \\pub fn Other(comptime T: type) type { return alt.Make(T, null); }
        },
        .{ .path = "lib.zig", .bytes = factory ++ "capacity: usize, guard: usize," ++ end ++ "42 }; }; }" },
        .{ .path = "alt.zig", .bytes = factory ++ "guard: usize, capacity: usize," ++ end ++ "17 }; }; }" },
        .{ .path = "state.zig", .bytes = state ++ "List(A)," },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[4].bytes = state ++ "Other(B),";
    try tests.checkFiles(&s, &files, "start", 17);
    files[4].bytes = state ++ "List(B),";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "nested global enum defaults and overrides use their own files on replay" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Self = @This();
        \\const lib = @import("lib.zig");
        \\const selected: lib.Event = .set;
        \\mode: lib.Event = .idle,
        \\first: lib.Group = .init,
        \\second: lib.Group,
        \\marker: u32 = 42,
        \\var state: Self = .{ .second = .{ .event = selected } };
        \\export fn start() u32 { return state.marker; }
    ;
    const prefix =
        \\pub const Event = enum(u32) { idle = 3, unset = 11, set = 19 };
        \\pub const Group = struct {
        \\    const selected: Event = .unset;
        \\    const ready: Event = .set;
        \\    event: Event
    ;
    const init = ", pub const init: Group = .{";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = "" },
    };
    inline for (.{ init ++ ".event = .unset }; };", " = selected" ++ init ++ "}; };" }) |suffix| {
        files[1].bytes = prefix ++ suffix;
        try tests.checkFiles(&s, &files, "start", 42);
        try testing.expectEqualSlices(u8, std.mem.asBytes(&[4]u32{ 3, 11, 19, 42 }), s.committed.?.data.get("root.zig:state").?.bytes);
    }
    inline for (.{ init ++ "}; };", init ++ ".event = .absent }; };", " = .absent" ++ init ++ ".event = ready }; };" }) |suffix| {
        files[1].bytes = prefix ++ suffix;
        try testing.expectError(error.MissingMember, s.beginFiles(&files, "start"));
    }
    files[1].bytes = prefix ++ " = selected" ++ init ++ ".event = ready }; };";
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectEqualSlices(u8, std.mem.asBytes(&[4]u32{ 3, 19, 19, 42 }), s.committed.?.data.get("root.zig:state").?.bytes);
}

test "an undefined nested record needs its extent but not a field encoder" {
    const Action = struct { mask: [3]u32, flags: u64 };
    const State = struct { before: u8, action: Action, after: u16 };
    const head =
        \\const Mask = [96 / @bitSizeOf(u32)]u32;
        \\const Action = struct { mask: Mask, flags: u64 };
        \\const enabled = true;
        \\before: u8,
        \\action: if (enabled) Action else void,
        \\after: u16,
        \\var state: @This() = .{ .before = 7, .after = 513, .action =
    ;
    const tail = " }; export fn start() u16 { return state.after; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(head ++ " undefined" ++ tail, "start");
    const data = s.state.building.data.get("root.zig:state").?;
    try testing.expectEqual(@sizeOf(State), data.bytes.len);
    try testing.expectEqual(7, data.bytes[@offsetOf(State, "before")]);
    try testing.expectEqualSlices(u8, &.{ 1, 2 }, data.bytes[@offsetOf(State, "after")..][0..2]);
    try testing.expectEqualSlices(u8, &@as([@sizeOf(Action)]u8, @splat(0xaa)), data.bytes[@offsetOf(State, "action")..][0..@sizeOf(Action)]);
    s.cancel();
    try s.begin(head ++ " .{ .flags = 3, .mask = undefined }" ++ tail, "start");
    const bytes = s.state.building.data.get("root.zig:state").?.bytes[@offsetOf(State, "action")..];
    try testing.expectEqualSlices(u8, &@as([12]u8, @splat(0xaa)), bytes[@offsetOf(Action, "mask")..][0..12]);
    try testing.expectEqual(3, bytes[@offsetOf(Action, "flags")]);
    s.cancel();
    try testing.expectError(error.UnsupportedSignature, s.begin(head ++ " .{ .flags = 3, .mask = 1 }" ++ tail, "start"));
}

test "a global factory selects a qualified record member for a field default" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct {
        \\    x: u32,
        \\    pub const initial: Item = .{ .x = 40 };
        \\};
        \\fn State(comptime enabled: bool) type {
        \\    return struct {
        \\        const selected = if (enabled) Item.initial else {};
        \\        value: @TypeOf(selected) = selected,
        \\        n: u32 = 2,
        \\        pub const init: @This() = .{};
        \\    };
        \\}
        \\var state: State(true) = .init;
        \\export fn start() u32 { return state.value.x + state.n; }
    , "start", 42);
}

test "global record defaults call inferred constructors in their declaring file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const constructor =
        \\const Item = @This();
        \\const os = @import("builtin").os.tag;
        \\number: u32,
        \\flags: Flags,
        \\const Flags = struct { ready: bool };
        \\pub fn make() Item {
        \\    return switch (os) {
        \\        .windows => @compileError("wrong target"),
        \\        else => .{ .number = config.value, .flags = .{ .ready = true } },
        \\    };
        \\}
        \\const config = @import("config.zig");
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const config = struct { pub const value: u32 = 99; };
        \\const Holder = struct { item: @import("item.zig") };
        \\const State = struct { holder: Holder = .{ .item = .make() } };
        \\var state: State = .{};
        \\fn read() u32 { return if (state.holder.item.flags.ready) state.holder.item.number else 0; }
        \\export fn start() u32 { return read(); }
        },
        .{ .path = "item.zig", .bytes = constructor },
        .{ .path = "config.zig", .bytes = "pub const value: u32 = 17;" },
    };
    try tests.checkFiles(&s, &files, "start", 17);
    files[2].bytes = "pub const other: u32 = 43;";
    try testing.expectError(error.MissingMember, s.beginFiles(&files, "start"));
    files[2].bytes = "pub const value: u32 = 43;";
    try tests.checkFiles(&s, &files, "start", 43);
    try testing.expectEqual(1, s.committed.?.reused);

    files[1].bytes =
        \\number: u32 = 61,
        \\flags: Flags = .{ .ready = true },
        \\const Flags = struct { ready: bool };
        \\pub fn make() @This() { return .{}; }
    ;
    try tests.checkFiles(&s, &files, "start", 61);

    const nested =
        \\const Item = @import("item.zig");
        \\const Holder = struct { item: Item };
        \\const Outer = struct { holder: Holder };
        \\const State = struct {
        \\    const enabled = true;
        \\    outer: Outer = .{ .holder = .{ .item = if (enabled)
    ;
    const tail =
        \\ else undefined } },
        \\};
        \\var state: State = .{};
        \\export fn start() u32 { return state.outer.holder.item.number; }
    ;
    files[0].bytes = nested ++ " .make()" ++ tail;
    try tests.checkFiles(&s, &files, "start", 61);
    // The selected arm bypasses globalInit's top-level call check.
    files[0].bytes = "const other = Item.make;\n" ++ nested ++ " other()" ++ tail;
    try testing.expectError(error.UnsupportedSignature, s.beginFiles(&files, "start"));
}

test "global record defaults construct captured enum and packed values across files" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Self = @This();
        \\const lib = @import("lib.zig");
        \\lock: lib.Lock = .init,
        \\event: lib.Event = .init,
        \\marker: u32 = 42,
        \\var state: Self = .{};
        \\export fn start() u32 { return state.marker; }
    ;
    const prefix =
        \\const box = @import("box.zig");
        \\pub const Lock = extern struct {
        \\    word: box.Value(State),
        \\    const State = enum(u32) { free, busy = 19 };
        \\    pub const init: Lock = .{ .word = .init(
    ;
    const middle =
        \\) };
        \\};
        \\pub const Event = struct {
        \\    pair: box.Value(State),
        \\    epoch: box.Value(u32),
        \\    const State = packed struct(u32) { a: u16, b: u16 };
        \\    pub const init: Event = .{ .pair = .init(
    ;
    const suffix = "), .epoch = .init(0x87654321) }; };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = prefix ++ ".free" ++ middle ++ ".{ .a = 0, .b = 0 }" ++ suffix },
        .{ .path = "box.zig", .bytes =
        \\pub fn Value(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn init(value: T) Self { return .{ .raw = value }; }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqualSlices(u8, std.mem.asBytes(&[4]u32{ 0, 0, 0x87654321, 42 }), s.committed.?.data.get("root.zig:state").?.bytes);
    const pair = ".{ .b = 0xa12b, .a = 0x36f4 }";
    inline for (.{
        .{ ".absent", pair, error.MissingMember },
        .{ "19", pair, error.TypeMismatch },
        .{ ".busy", "0", error.TypeMismatch },
        .{ ".busy", ".{ .a = 65536, .b = 0 }", error.OutOfRange },
        .{ ".busy", ".{ .b = 0 }", error.MissingMember },
    }) |bad| {
        files[1].bytes = prefix ++ bad[0] ++ middle ++ bad[1] ++ suffix;
        try testing.expectError(bad[2], s.beginFiles(&files, "start"));
    }
    files[1].bytes = prefix ++ ".busy" ++ middle ++ pair ++ suffix;
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectEqualSlices(u8, std.mem.asBytes(&[4]u32{ 19, 0xa12b36f4, 0x87654321, 42 }), s.committed.?.data.get("root.zig:state").?.bytes);
    files[0].bytes =
        \\const lib = @import("lib.zig");
        \\const State = struct {
        \\    lock: lib.Lock = .{ .word = .init(.free) },
        \\    event: lib.Event = .{ .pair = .init(.{ .a = 1, .b = 2 }), .epoch = .init(3) },
        \\    marker: u32 = 42,
        \\};
        \\var state: State = .{};
        \\export fn start() u32 { return state.marker; }
    ;
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqualSlices(u8, std.mem.asBytes(&[4]u32{ 0, 0x20001, 3, 42 }), s.committed.?.data.get("root.zig:state").?.bytes);

    // The same declaration literal must also initialize fresh stack storage.
    files[0].bytes =
        \\const Pending = struct { event: @import("lib.zig").Event };
        \\export fn start() u8 {
        \\    var pending: Pending = .{ .event = .init };
        \\    const words: [*]const u32 = @ptrCast(&pending);
        \\    return if (words[0] == 0xa12b36f4 and words[1] == 0x87654321) 42 else 0;
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = prefix ++ ".busy" ++ middle ++ ".{ .a = 65536, .b = 0 }" ++ suffix;
    try testing.expectError(error.OutOfRange, s.beginFiles(&files, "start"));
}

test "qualified static constructors share a cell across aliases and follow edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const lib = @import("lib.zig");
        \\fn bump() u8 {
        \\    const S = struct { var value: lib.Counter = .init(lib.seed); };
        \\    const Alias = S;
        \\    Alias.value.n += 1;
        \\    return S.value.n;
        \\}
        \\export fn start() u8 { return bump() * 10 + bump(); }
    ;
    const counter =
        \\pub const Counter = struct {
        \\    n: u8,
        \\    pub fn init(x: u8) Counter { return .{ .n = x }; }
        \\};
        \\pub const seed: u8 =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = prefix },
        .{ .path = "lib.zig", .bytes = counter ++ "3;" },
    };
    try tests.checkFiles(&s, &files, "start", 45);
    files[1].bytes = counter ++ "7;";
    try tests.checkFiles(&s, &files, "start", 89);
    files[0].bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 { return read(4); }
        \\fn read(x: u8) u8 {
        \\    const S = struct { var value: lib.Counter = .init(x); };
        \\    return S.value.n;
        \\}
    ;
    try testing.expectError(error.UnsupportedExpression, s.beginFiles(&files, "start"));
}

test "global field constructors read scalar arguments in the caller" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Self = @This();
        \\const lib = @import("lib.zig");
        \\const Counter = lib.Counter;
        \\const seed = 17;
        \\first: Counter = .init(seed),
        \\second: lib.Box(u8),
        \\export fn start() u8 { return state.first.raw + state.second.raw; }
        \\var state: Self = .{ .second = .init(
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "lib.amount) };" },
        .{ .path = "lib.zig", .bytes =
        \\pub const amount: u8 = 25;
        \\const seed = 99;
        \\pub const Counter = struct { raw: u8, pub fn init(n: u8) Counter { return .{ .raw = n }; } };
        \\pub fn Box(comptime T: type) type {
        \\    return extern struct { raw: T, pub fn init(n: T) @This() { return .{ .raw = n }; } };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ "256) };";
    try testing.expectError(error.OutOfRange, s.beginFiles(&files, "start"));
    files[0].bytes = root ++ "31) };";
    try tests.checkFiles(&s, &files, "start", 48);
}

test "singleton copies imported record constants and defaults from their own file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Self = @This();
        \\const Part = @import("child.zig").Part;
        \\a: Part = .init,
        \\b: Part,
        \\c: Part,
        \\const initial: Self = blk: {
        \\    const which: Part = if (choose) .init else .other;
        \\    break :blk .{ .b = which, .c = .{ .n = 4 } };
        \\};
        \\var state: Self = .initial;
        \\export fn start() u8 {
        \\    state.a.n += 1;
        \\    return state.a.n * 2 + state.b.n + state.c.n + state.c.extra;
        \\}
    ;
    const part = "pub const Part = struct { n: u8, extra: u8 = ";
    const values = ", const seed = 10; pub const init: Part = .{ .n = seed }; pub const other: Part = .{ .n = 19 }; };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "const choose = true;" },
        .{ .path = "child.zig", .bytes = part ++ "6" ++ values },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ "const choose = false;";
    try tests.checkFiles(&s, &files, "start", 51);
    files[1].bytes = part ++ "256" ++ values;
    try testing.expectError(error.OutOfRange, s.beginFiles(&files, "start"));
    files[1].bytes = part ++ "9" ++ values;
    try tests.checkFiles(&s, &files, "start", 54);
    const changed = "9, pub const init: Part = .{ .n = 15 }; pub const other: ";
    files[1].bytes = part ++ changed ++ "Other = .{ .n = 19 }; }; const Other = struct { n: u8, extra: u8 = 9 };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = part ++ changed ++ "Part = .{ .n = 19 }; };";
    try tests.checkFiles(&s, &files, "start", 64);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "singleton field addresses follow the selected declaration and its imported layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Self = @This();
        \\const api = @import("api.zig");
        \\const enabled = api.Kind != void and @hasField(api.Kind, "ready");
        \\first: u32 = 7,
        \\part: if (enabled) api.Part else api.Other,
        \\last: u8 = 3,
        \\const initial: Self = .{ .part = undefined };
        \\var state: Self = .initial;
        \\export fn start() usize { return @intFromPtr(&state.last) - @intFromPtr(&state); }
        },
        .{ .path = "api.zig", .bytes = undefined },
    };
    inline for (.{ true, true, false, false, true }, .{ u64, u8, u8, u64, u64 }, .{ 0, 0, 0, 1, 0 }) |enabled, T, reused| {
        const kind = if (enabled) "pub const Kind = enum { ready };" else "pub const Kind = void;";
        files[1].bytes = kind ++ "pub const Part = struct { n: " ++ @typeName(T) ++ " }; pub const Other = struct { n: u16 };";
        const Model = struct { first: u32, part: struct { n: if (enabled) T else u16 }, last: u8 };
        try tests.checkFiles(&s, &files, "start", @offsetOf(Model, "last"));
        try testing.expectEqual(reused, s.committed.?.reused);
    }
    // The selected child can itself need the current file graph. Its field
    // type is not available from the file-local record cache.
    files[1].bytes =
        \\pub const Kind = enum { ready };
        \\const wide = false;
        \\pub const Part = struct { n: if (wide) u64 else u16 };
    ;
    const Nested = struct { first: u32, part: struct { n: u16 }, last: u8 };
    try tests.checkFiles(&s, &files, "start", @offsetOf(Nested, "last"));
    try testing.expectEqual(0, s.committed.?.reused);
}

test "a local static copies an imported file initializer and keeps its address across calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const state =
        \\const Self = @This();
        \\n: u8,
        \\context: *anyopaque,
        \\var storage: u32 = 9;
        \\pub const init: Self = .{ .context = &storage, .n =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const State = @import("state.zig");
        \\var storage: u32 = 0;
        \\inline fn get() !*State {
        \\    const S = struct { var cell: State = .init; };
        \\    if (@intFromPtr(S.cell.context) == @intFromPtr(&storage)) return error.Bad;
        \\    return &S.cell;
        \\}
        \\export fn start() u8 {
        \\    const first = get() catch return 2;
        \\    first.n += 5;
        \\    const second = get() catch return 3;
        \\    if (first != second) return 1;
        \\    return second.n;
        \\}
        },
        .{ .path = "state.zig", .bytes = state ++ "37 };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = state ++ "12 };";
    try tests.checkFiles(&s, &files, "start", 17);
}

test "a file record singleton copies a named initializer and relinks its opaque context" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Threaded = @This();
        \\busy_count: usize = 0,
        \\join_requested: bool = false,
        \\context: *anyopaque,
        \\var storage: u32 = 0;
        \\var other: u32 = 7;
        \\pub const init_single_threaded: Threaded = .{ .busy_count = 17, .context = &
    ;
    const body =
        \\ };
        \\var global_single_threaded_instance: Threaded = .init_single_threaded;
        \\pub const global_single_threaded: *Threaded = &global_single_threaded_instance;
        \\export fn start() usize {
        \\    const t = global_single_threaded;
        \\    t.busy_count += 25;
        \\    if (@intFromPtr(t.context) != @intFromPtr(&storage)) return 1;
        \\    return global_single_threaded.busy_count;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "storage" ++ body, "start", 42);
    try tests.checkSource(&s, prefix ++ "other" ++ body, "start", 1);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "singleton data checks void defaults and stores only instantiable payloadless tags" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Self = @This();
        \\const Mode = union(enum) { escape_codes, no_color, windows_api: noreturn, count: u32 };
        \\const native_os = @import("builtin").os.tag;
        \\const is_windows = native_os == .windows;
        \\n: u8,
        \\stderr_mode: Mode =
    ;
    const mutex = ", process_spawn_mutex: if (is_windows) u32 else void = if (is_windows) 1 else ";
    const suffix =
        \\,
        \\var state: Self = .initial;
        \\export fn start() u8 { return state.n; }
        \\fn fail() void { @compileError("effect"); }
        \\pub const initial: Self = .{ .n = 42,
    ;
    const valid = prefix ++ ".no_color" ++ mutex ++ "{}" ++ suffix;
    const override = ".stderr_mode = .escape_codes, .process_spawn_mutex = {} };";
    try tests.checkSource(&s, valid ++ "};", "start", 42);
    // Zig places the discriminant after the aligned u32 payload.
    try testing.expectEqual(1, s.committed.?.data.values()[0].bytes[4]);
    try tests.checkSource(&s, valid ++ override, "start", 42);
    try testing.expectEqual(0, s.committed.?.data.values()[0].bytes[4]);
    try tests.checkSource(&s, valid ++ ".process_spawn_mutex = undefined };", "start", 42);
    try testing.expectError(error.MissingMember, s.begin(prefix ++ ".no_color, process_spawn_mutex: void" ++ suffix ++ "};", "start"));
    try testing.expectError(error.MissingMember, s.begin(prefix ++ ".bad" ++ mutex ++ "{}" ++ suffix ++ override, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(valid ++ ".stderr_mode = .count };", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(valid ++ ".stderr_mode = .windows_api };", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(valid ++ ".process_spawn_mutex = 1 };", "start"));
    try testing.expectError(error.UnsupportedExpression, s.begin(prefix ++ "blk: { fail(); break :blk .no_color; }" ++ mutex ++ "{}" ++ suffix ++ override, "start"));
    try testing.expectError(error.UnsupportedExpression, s.begin(prefix ++ ".no_color" ++ mutex ++ "blk: { fail(); break :blk {}; }" ++ suffix ++ override, "start"));
}

test "singleton block bindings follow the defining file across edits and failed revisions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Self = @This();
        \\const Mode = enum(u8) { cold = 3, hot = 17 };
        \\n: usize,
        \\mode: Mode,
        \\pub const initial: Self = init: {
        \\    const m: Choice = if (hot) .hot else .cold;
        \\    const n0: usize =
    ;
    const suffix =
        \\;
        \\    break :init .{ .n = n0, .mode = m };
        \\};
        \\var state: Self = .initial;
        \\var other: Self = initial;
        \\pub const ptr: *Self = &state;
        \\pub fn bump() usize {
        \\    ptr.n += 1;
        \\    if (other.n == ptr.n) return 0;
        \\    return ptr.n + @backingInt(ptr.mode);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const hot = false;
        \\export fn start() usize { return @import("state.zig").bump(); }
        },
        .{ .path = "state.zig", .bytes = prefix ++ "24" ++ suffix ++ "const hot = true; const Choice = Mode;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = prefix ++ "24; stop()" ++ suffix ++ "const hot = true; const Choice = Mode; fn stop() void { @compileError(\"stop\"); }";
    try testing.expectError(error.UnsupportedExpression, s.beginFiles(&files, "start"));
    files[1].bytes = prefix ++ "24" ++ suffix ++ "const hot = true; const Choice = enum(u8) { cold = 3, hot = 17 };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = prefix ++ "24" ++ suffix ++ "const hot = false; const Choice = Mode;";
    try tests.checkFiles(&s, &files, "start", 28);
    try testing.expectEqual(2, s.committed.?.reused);
    files[1].bytes = prefix ++ "35" ++ suffix ++ "const hot = false; const Choice = Mode;";
    try tests.checkFiles(&s, &files, "start", 39);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "singleton predicates project a selected const in its own namespace across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Self = @This();
        \\const api = @import("api.zig");
        \\ready: bool,
        \\const initial: Self = init: {
        \\    const view: api.View = if (choose) .other else .first;
        \\    break :init .{ .ready = view.clear() };
        \\};
        \\var state: Self = .initial;
        \\var other: Self = .initial;
        \\export fn start() usize {
        \\    if (state.ready) {
        \\        state.ready = false;
        \\        if (other.ready) return 42;
        \\        return 1;
        \\    }
        \\    return 9;
        \\}
    ;
    const prefix =
        \\const Other = struct { data: []const u8, spare: []const u8 };
        \\pub const View = struct {
        \\    data: []const u8,
        \\    spare: []const u8,
        \\    pub const first: View = .{ .data = &.{}, .spare = "xyz" };
        \\    pub const other: View = .{ .spare = &.{}, .data = "abc" };
    ;
    const predicate = "pub fn clear(self: View) bool { return self.data.len == 0; } };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "const choose = false;" },
        .{ .path = "api.zig", .bytes = "pub const View = struct { data: [:null]const ?[*:0]const u8, pub const first: View = .{ .data = &.{} };" ++ predicate },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = prefix ++ "pub fn clear(self: Other) bool { return self.data.len == 0; } };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = prefix ++ "pub fn clear(self: View) bool { stop(); return self.data.len == 0; } }; fn stop() void { @compileError(\"stop\"); }";
    try testing.expectError(error.UnsupportedExpression, s.beginFiles(&files, "start"));
    files[1].bytes = prefix ++ "fn clear(self: View) bool { return self.data.len == 0; } };";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
    files[1].bytes = prefix ++ "pub fn clear(self: View) bool { return self.missing.len == 0; } };";
    try testing.expectError(error.MissingMember, s.beginFiles(&files, "start"));
    files[1].bytes = "pub const View = struct { data: []const u8, pub var first: View = .{ .data = &.{} };" ++ predicate;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = prefix ++ predicate;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ "const choose = true;";
    try tests.checkFiles(&s, &files, "start", 9);
    files[1].bytes = prefix ++ "pub fn clear(self: View) bool { return 2 < self.data.len; } };";
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "a global constructor preserves static byte slice addresses and bounds" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const data = [_]u8{ 91, 13, 37, 82, 99 };
        \\const Reader = struct {
        \\    buffer: []u8,
        \\    end: usize,
        \\    fn fixed(input: []const u8) Reader {
        \\        return .{ .buffer = @constCast(input), .end = input.len };
        \\    }
        \\};
        \\var reader: Reader = .fixed(
    ;
    const tail =
        \\);
        \\export fn start() usize {
        \\    const bytes = reader.buffer;
        \\    if (bytes.len != reader.end) return 0;
        \\    if (bytes.len == 0) return @intFromBool(@intFromPtr(bytes.ptr) == 0xaaaa_aaaa_aaaa_aaaa);
        \\    if (@intFromPtr(bytes.ptr) != @intFromPtr(&data[1])) return 2;
        \\    return bytes.len * 100 + bytes[0] + bytes[bytes.len - 1];
        \\}
    ;
    try tests.checkSource(&s, head ++ "data[1..4]" ++ tail, "start", 395);
    const reader = s.committed.?.data.get("root.zig:reader").?;
    try testing.expectEqual(1, reader.pointers.len);
    try testing.expectEqualStrings("root.zig:data", reader.pointers[0].target);
    try testing.expectEqual(1, reader.pointers[0].target_offset);
    try tests.checkSource(&s, head ++ "&.{}" ++ tail, "start", 1);
    try tests.checkSource(&s, head ++ "data[1..5]" ++ tail, "start", 512);
    try tests.checkSource(&s, head ++ "data[1..4]); export fn start() usize { return reader.buffer[3]; }", "start", error.OutOfBounds);
    try tests.checkSource(&s, head ++ "data[1..1]); export fn start() usize { return @intFromBool(reader.buffer.len == 0 and @intFromPtr(reader.buffer.ptr) == @intFromPtr(&data[1])); }", "start", 1);
}

test "a global constructor cannot retain a slice of local storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Reader = struct {
        \\    buffer: []u8,
        \\    fn make(n: u8) Reader {
        \\        var local = [_]u8{n};
        \\        return .{ .buffer = &local };
        \\    }
        \\};
        \\var reader: Reader = .make(42);
        \\export fn start() usize { return reader.buffer.len; }
    ;
    try testing.expectError(error.UnsupportedBody, s.compile(source, "start"));
}

test "a global default calls a file constructor with an empty buffer and a private callback" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const fields =
        \\const File = @import("file.zig");
        \\const State = @This();
        \\cookie: usize = 7,
        \\writer: File.Writer = .{ .iface = File.Writer.make(&.{}) },
    ;
    const overridden = fields ++ "var state: State = .{ .writer = undefined }; export fn start() usize { return state.cookie; }";
    const root = fields ++
        \\var state: State = .{};
        \\export fn start() usize {
        \\    const vt = state.writer.iface.table;
        \\    return vt.run(state.cookie) + state.writer.iface.buffer.len + state.writer.iface.end;
        \\}
    ;
    const factory =
        \\const File = @import("file.zig");
        \\iface: File.Interface,
        \\fn triple(x: usize) usize { return x * 3; }
        \\fn plus(x: usize) usize { return x + 2; }
        \\fn wrong() usize { return 0; }
        \\pub fn make(buffer: []u8) File.Interface {
        \\    return .{ .buffer = buffer, .table = &.{ .run =
    ;
    const interface =
        \\table: *const Table,
        \\buffer: []u8,
        \\end: usize = limits.end(),
        \\const limits = @import("limits.zig");
        \\pub const Table = struct { run: *const fn (usize) usize };
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "file.zig", .bytes = "pub const Writer = @import(\"writer.zig\"); pub const Interface = @import(\"iface.zig\");" },
        .{ .path = "writer.zig", .bytes = factory ++ "triple } }; }" },
        .{ .path = "iface.zig", .bytes = interface },
        .{ .path = "limits.zig", .bytes = "pub fn end() usize { return 3; }" },
    };
    try tests.checkFiles(&s, &files, "start", 24);
    const state = s.committed.?.data.get("root.zig:state").?;
    try testing.expectEqual(2, state.pointers.len);
    try testing.expectEqualStrings(":empty-slice", state.pointers[1].target);
    files[2].bytes = factory ++ "wrong } }; }";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[0].bytes = overridden;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[2].bytes = factory ++ "plus } }; }";
    try tests.checkFiles(&s, &files, "start", 7);
    try testing.expectEqual(1, s.committed.?.data.count());
    try testing.expectEqual(0, s.committed.?.data.get("root.zig:state").?.pointers.len);
    files[0].bytes = root;
    try tests.checkFiles(&s, &files, "start", 12);
}

test "a nested file constant keeps an addressable null pointer sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Self = @This();
        \\const api = @import("api.zig");
        \\const Failure = error{Failed};
        \\const Wrap = struct { process_environ: api, err: ?Failure = null };
        \\cookie: usize,
        \\environ: Wrap,
        \\ready: bool,
        \\const choose = false;
        \\const initial: Self = init: {
        \\    const block: api.Block = if (choose) .global else .empty;
        \\    break :init .{ .cookie = 42, .ready = block.isEmpty(), .environ = .{ .process_environ = .{ .block = block } } };
        \\};
        \\var state: Self = .initial;
        \\export fn start() usize { if (state.ready) return state.cookie; return 1; }
        },
        .{ .path = "api.zig", .bytes =
        \\block: Block,
        \\pub const Block = PosixBlock;
        \\pub const PosixBlock = struct {
        \\    slice: [:null]const ?[*:0]const u8,
        \\    pub const empty: PosixBlock = .{ .slice = &.{} };
        \\    pub fn isEmpty(block: PosixBlock) bool { return block.slice.len == 0; }
        \\};
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    const data = s.committed.?.data;
    const state = data.get("root.zig:state").?;
    try testing.expectEqual(1, state.pointers.len);
    try testing.expectEqual(8, state.pointers[0].offset);
    try testing.expectEqual(0, state.pointers[0].target_offset);
    try testing.expectEqual(0, std.mem.readInt(u64, state.bytes[16..24], .little));
    const backing = data.get(state.pointers[0].target).?;
    try testing.expectEqual(.rodata, backing.kind);
    try testing.expectEqual(8, backing.alignment);
    try testing.expectEqual(0, std.mem.readInt(u64, backing.bytes[0..8], .little));
}

test "an empty optional slice has a relocation while null has none" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Self = @This();
        \\const Views = struct {
        \\    plain: []const u8,
        \\    absent: ?[:0]const u8 = null,
        \\    present: ?[:0]const u8,
        \\    missing: ?[]const u8,
        \\    some: ?[]const u8,
        \\    pub const empty: Views = .{ .plain = &.{}, .present = &.{}, .missing = null, .some = &.{} };
        \\};
        \\views: Views,
        \\var state: Self = .{ .views = .empty };
        \\export fn start() usize {
        \\    if (state.views.missing != null) return 1;
        \\    if (state.views.some == null) return 2;
        \\    return state.views.plain.len;
        \\}
    , "start", 0);
    const state = s.committed.?.data.get("root.zig:state").?;
    try testing.expectEqualSlices(u8, &@as([80]u8, @splat(0)), state.bytes);
    try testing.expectEqual(3, state.pointers.len);
    for (state.pointers, [_]u32{ 0, 32, 64 }) |ptr, offset| try testing.expectEqual(offset, ptr.offset);
}

test "optional record slice globals distinguish null and present empty across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Entry = struct { n: usize };
        \\const enabled = true;
        \\items: if (enabled) ?[]Entry else ?noreturn,
        \\view: ?[]const Entry,
        \\export fn start() usize {
        \\    if (state.view == null) return 1;
        \\    if (state.items == null) return 17;
        \\    return 42;
        \\}
        \\var state: @This() = .{ .view = &.{}, .items =
    ;
    try tests.checkSource(&s, prefix ++ "null };", "start", 17);
    try tests.checkSource(&s, prefix ++ "&.{} };", "start", 42);
}

test "optional global record slices check bounds, qualifiers and local borrows" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Entry = struct { n: u8 };
        \\items: ?[]Entry,
        \\view: ?[]const Entry,
        \\var state: @This() = .{ .items = null, .view = &.{} };
        \\export fn start() u8 {
    ;
    try tests.checkSource(&s, prefix ++ "return state.view.?[0].n; }", "start", error.OutOfBounds);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "state.items = state.view; return 0; }", "start"));
    testing.allocator.free(try s.compile(prefix ++ "var a = [_]Entry{.{ .n = 1 }}; state.items = &a; return 0; }", "start"));
}

test "optional callback globals follow initializer edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Callback = *align(1) const fn (usize) callconv(.c) usize;
        \\fn one(n: usize) callconv(.c) usize { return n + 1; }
        \\fn two(n: usize) callconv(.c) usize { return n * 2; }
        \\fn wrong() callconv(.c) usize { return 0; }
        \\export fn start() usize {
        \\    if (slot == null) return 41;
        \\    const f = slot.?;
        \\    slot = null;
        \\    if (slot != null) return 0;
        \\    slot = f;
        \\    if (slot.? != f) return 1;
        \\    return f(7);
        \\}
        \\var slot: ?Callback =
    ;
    try tests.checkSource(&s, prefix ++ "&one;", "start", 8);
    const cell = s.committed.?.data.get("root.zig:slot").?;
    try testing.expectEqual(.data, cell.kind);
    try testing.expectEqual(.callback64, cell.pointers[0].encoding);
    try testing.expectEqualStrings("root.zig:one", cell.pointers[0].target);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "&wrong;", "start"));
    try tests.checkSource(&s, prefix ++ "null;", "start", 41);
    try testing.expectEqual(.bss, s.committed.?.data.get("root.zig:slot").?.kind);
    try testing.expectEqual(1, s.committed.?.units.count());
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, prefix ++ "&two;", "start", 14);
    try testing.expectEqualStrings("root.zig:two", s.committed.?.data.get("root.zig:slot").?.pointers[0].target);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "optional callback globals check nominal C parameters" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Id = enum(u32) { first, second };
        \\const Other = enum(u32) { first, second };
        \\const Out = extern struct { n: usize };
        \\const Callback = *align(1) const fn (Id, *Out) callconv(.c) usize;
        \\var slot: ?Callback = &read;
        \\export fn start() usize {
        \\    var out: Out = .{ .n = 17 };
        \\    const f = slot.?;
        \\    return f(.second, &out);
        \\}
        \\fn read(id:
    ;
    const suffix = ", out: *Out) callconv(.c) usize { return if (id == .second) out.n else 0; }";
    try tests.checkSource(&s, prefix ++ "Id" ++ suffix, "start", 17);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "Other" ++ suffix, "start"));
}

test "a recovered method receiver can pass a sibling address to an extern" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const View = struct { bytes: []u8 };
        \\const Table = struct { n: u32 };
        \\const Reader = struct {
        \\    table: *const Table, context: ?*anyopaque, view: View,
        \\    fn size(r: *Reader) u32 {
    ;
    const suffix =
        \\    }
        \\};
        \\fn discard(view: *View) u32 {
    ;
    const parent = "const r: *Reader = @alignCast(@fieldParentPtr(\"view\", view));";
    const tail =
        \\    return r.size();
        \\}
        \\export fn start() u32 {
        \\    var bytes = [_]u8{ 5, 9 };
        \\    const table = Table{ .n = 37 };
        \\    var reader = Reader{ .table = &table, .context = null, .view = .{ .bytes = &bytes } };
        \\    return discard(&reader.view);
        \\}
    ;
    const read = prefix ++ "return r.table.n + r.view.bytes[0];" ++ suffix;
    try tests.checkSource(&s, read ++ parent ++ tail, "start", 42);
    try s.begin(prefix ++ "save(&r.view.bytes[0]); return 0;" ++ suffix ++ parent ++ tail ++ "extern fn save(p: *u8) void;", "start");
    s.cancel();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const Reader = struct {
        \\    n: u32,
        \\    fn size(r: *Reader) u32 { return r.n; }
        \\};
        \\fn read(r: *align(1) Reader) u32 { return r.size(); }
        \\export fn start() u32 { var r = Reader{ .n = 42 }; return read(&r); }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(read ++ "const r: *const Reader = @alignCast(@fieldParentPtr(\"view\", view));" ++ tail, "start"));
    try tests.checkSource(&s, read ++ parent ++ tail, "start", 42);
}

test "a recovered writer forwards sibling pointers across callee edits" {
    const source =
        \\const View = struct { bytes: []u8, pos: usize };
        \\const Writer = @This();
        \\io: @import("types.zig").Handle, context: ?*anyopaque, view: View, pos: usize,
        \\export fn start() u32 { const cb: *const fn (*View, *View) u32 = send; _ = cb; return 42; }
        \\fn send(view: *View, reader: *View) u32 {
        \\    const w: *Writer = @alignCast(@fieldParentPtr("view", view));
        \\    return forward(w, reader);
        \\}
        \\fn forward(w: *Writer, reader: *View) u32 {
    ;
    const read = source ++ "_ = reader; return w.io.vtable.read(); }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = read },
        .{ .path = "types.zig", .bytes =
        \\pub const Table = struct { read: *const fn () u32 };
        \\pub const Handle = struct { vtable: *const Table };
        },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = source ++ "reader.pos = w.pos; return 0; }";
    try tests.checkFiles(&s, &files, "start", 42);
    inline for (.{
        "reader.bytes = w.view.bytes; return 0; }",
        "reader.pos = @intFromPtr(w.view.bytes.ptr); return 0; }",
        "reader.pos = @intFromPtr(&w.pos); return 0; }",
        "w.pos = @intFromPtr(w.view.bytes.ptr); reader.pos = w.pos; return 0; }",
        "_ = reader; save(&w.view.bytes[0]); return 0; } extern fn save(p: *u8) void;",
    }) |body| {
        files[0].bytes = source ++ body;
        try s.beginFiles(&files, "start");
        s.cancel();
    }
    files[0].bytes = source ++ "reader.bytes = reader.bytes[1..]; return w.io.vtable.read(); }";
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expect(s.committed.?.reused > 0);
    files[0].bytes = read;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a nested handle keeps its enclosing type's callback table across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Table = struct { read: *const fn () u32 };
        \\const Handle = struct { table: *const Table };
        \\const Owner = struct {
        \\    io: Handle,
        \\    fn make() Owner { return .{ .io = .{ .table = &table } }; }
        \\    fn first() u32 { return 42; }
        \\    fn second() u32 { return 17; }
        \\    const table: Table = .{ .read = Owner.
    ;
    const tail =
        \\ };
        \\};
        \\export fn start() u32 {
        \\    const owner = Owner.make();
        \\    return owner.io.table.read();
        \\}
    ;
    try tests.checkSource(&s, head ++ "first" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "second" ++ tail, "start", 17);
}

test "a nested handle selects a static callback table at runtime across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Table = struct { read: *const fn () u32 };
        \\const Handle = struct { table: *const Table };
        \\const Owner = struct {
        \\    io: Handle,
        \\    fn make(len: usize) Owner {
        \\        return .{ .io = .{ .table = if (len == 0) &direct else &indirect } };
        \\    }
        \\    fn first() u32 { return 4; }
        \\    fn second() u32 { return 2; }
        \\    const direct: Table = .{ .read = first };
        \\    const indirect: Table = .{ .read =
    ;
    const tail =
        \\ };
        \\};
        \\export fn start() u32 {
        \\    const a = Owner.make(0);
        \\    const b = Owner.make(7);
        \\    return a.io.table.read() * 10 + b.io.table.read();
        \\}
    ;
    try tests.checkSource(&s, head ++ "second" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "first" ++ tail, "start", 44);
    try tests.checkSource(&s, head ++ "second" ++ tail, "start", 42);
}

test "a handle borrows a local callback table" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Table = struct { read: *const fn () u32 };
        \\const Handle = struct { vtable: *const Table };
        \\fn read() u32 { return 42; }
    ;
    const local =
        \\const vt: Table = .{ .read = read };
        \\const io: Handle = .{ .vtable = &vt };
    ;
    try tests.checkSource(&s, types ++ "export fn start() u32 {" ++ local ++ "return io.vtable.read(); }", "start", 42);
    try tests.checkSource(&s, types ++
        \\fn get() Handle {
        \\    const G = struct { const table = Table{ .read = read }; };
        \\    return .{ .vtable = &G.table };
        \\}
        \\export fn start() u32 { const h = get(); return h.vtable.read(); }
    , "start", 42);
    try tests.checkSource(&s,
        \\fn inc(x: u8) u8 { return x + 1; }
        \\const Handle = struct {
        \\    const Table = struct { apply: *const fn (u8) u8 };
        \\    v: *const Table,
        \\    fn get() Handle { const G = struct { const table = Table{ .apply = inc }; }; return .{ .v = &G.table }; }
        \\};
        \\export fn start() u8 { const h = Handle.get(); return h.v.apply(41); }
    , "start", 42);
    try tests.checkSource(&s,
        \\fn inc(x: u8) u8 { return x + 1; }
        \\const Handle = struct {
        \\    const Table = struct { apply: ?*const fn (u8) u8, skip: ?*const fn (u8) u8 };
        \\    v: *const Table,
        \\    fn get(comptime enabled: bool) Handle {
        \\        const G = struct { const table = Table{ .apply = if (enabled) inc else null, .skip = null }; };
        \\        return .{ .v = &G.table };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const h = Handle.get(true);
        \\    const other = Handle.get(false);
        \\    return if (h.v.skip == null and other.v.apply == null) h.v.apply.?(41) else 1;
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\fn inc(x: u8) u8 { return x + 1; }
        \\const Handle = struct {
        \\    const Table = struct { apply: ?*const fn (u8) u8 };
        \\    v: *const Table,
        \\    fn get(comptime cb: ?fn (u8) u8) Handle {
        \\        const G = struct { const table = Table{ .apply = if (cb == null) null else inc }; };
        \\        return .{ .v = &G.table };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const h = Handle.get(inc);
        \\    const other = Handle.get(null);
        \\    return if (other.v.apply == null) h.v.apply.?(41) else 1;
        \\}
    , "start", 42);
    try tests.checkSource(&s, types ++
        \\fn other() u32 { return 17; }
        \\export fn start() u32 {
        \\    const vt = Table{ .read = other };
        \\    const io: Handle = .{ .vtable = &vt };
        \\    if (io.vtable.read != other) return 0;
        \\    return io.vtable.read();
        \\}
    , "start", 17);

    const global = types ++ "var saved: Handle = .{ .vtable = &.{ .read = read } };";
    try tests.checkSource(&s, global ++ "export fn start() u32 {" ++ local ++ "saved = io; return saved.vtable.read(); }", "start", 42);
    const call = global ++ "export fn start() u32 {" ++ local ++ "return use(io); } fn use(h: Handle) u32 {";
    try tests.checkSource(&s, call ++ "return h.vtable.read(); }", "start", 42);
    try tests.checkSource(&s, call ++ "saved = h; return h.vtable.read(); }", "start", 42);
    const recovered = global ++
        \\const Tag = struct { n: u32 };
        \\const Box = struct { io: Handle, tag: Tag };
        \\export fn start() u32 {
    ++ local ++
        \\    const box: Box = .{ .io = io, .tag = .{ .n = 3 } };
        \\    return extract(&box.tag);
        \\}
        \\fn extract(tag: *const Tag) u32 {
        \\    const box: *const Box = @alignCast(@fieldParentPtr("tag", tag));
    ;
    try tests.checkSource(&s, recovered ++ "return box.io.vtable.read(); }", "start", 42);
    try tests.checkSource(&s, recovered ++ "saved = box.io; return saved.vtable.read(); }", "start", 42);

    // Compile only: the table's defining function has returned before the call.
    const caller = "export fn start() u32 { return make().vtable.read(); }";
    testing.allocator.free(try s.compile(types ++ "fn make() Handle {" ++ local ++ "return io; }" ++ caller, "start"));
    testing.allocator.free(try s.compile(types ++
        \\const Outer = struct { io: Handle };
        \\fn make() Handle {
    ++ local ++ "const outer: Outer = .{ .io = io }; return outer.io; }" ++ caller, "start"));
    testing.allocator.free(try s.compile(types ++
        \\fn publish(out: *Handle) void {
    ++ local ++ "out.* = io; }" ++
        \\export fn start() u32 {
        \\    var out: Handle = .{ .vtable = &.{ .read = read } };
        \\    publish(&out);
        \\    return out.vtable.read();
        \\}
    , "start"));
    inline for (.{ "*Table", "*const Other" }) |ptr| {
        try testing.expectError(error.TypeMismatch, s.compile(types ++
            \\const Other = struct { read: *const fn () u32 };
            \\const Bad = struct { vtable:
        ++ ptr ++ " }; export fn start() u32 {" ++
            \\    const vt: Table = .{ .read = read };
            \\    const io: Bad = .{ .vtable = &vt };
            \\    return io.vtable.read();
            \\}
        , "start"));
    }
}

test "frozen handles share an imported table and preserve undefined contexts" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const Alias = lib;
        \\const Table = lib.Table;
        \\const Handle = struct { ptr: *anyopaque, vt: *const Table };
        \\const first: Handle = .{ .ptr = undefined, .vt = &lib.table };
        \\const second: Handle = .{ .ptr = undefined, .vt = &Alias.table };
        \\export fn start() u8 {
        \\    const a = first;
        \\    const b = second;
        \\    if (a.vt != b.vt) return 0;
        \\    return a.vt.read();
        \\}
    ;
    const lib =
        \\pub const Table = struct { read: *const fn () u8 };
        \\fn left() u8 { return 13; }
        \\fn right() u8 { return 37; }
        \\pub const table: Table = .{ .read =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib ++ "left };" },
    };
    try tests.checkFiles(&s, &files, "start", 13);
    files[1].bytes = lib ++ "right };";
    try tests.checkFiles(&s, &files, "start", 37);
}

test "frozen handles resolve nested tables and callbacks in their declaring namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const a = lib.first;
        \\    const b = lib.second;
        \\    const c = lib.other;
        \\    if (a.vt != b.vt or a.vt == c.vt) return 0;
        \\    return a.vt.read() + c.vt.read();
        \\}
    ;
    const lib =
        \\const Table = struct { read: *const fn () u8 };
        \\const Handle = struct { ptr: *anyopaque, vt: *const Table };
        \\pub const first: Handle = .{ .ptr = undefined, .vt = &Impl.table };
        \\const Alias = Impl;
        \\pub const second: Handle = .{ .ptr = undefined, .vt = &Alias.table };
        \\pub const other: Handle = .{ .ptr = undefined, .vt = &Other.Impl.table };
        \\const Other = struct {
        \\    const Impl = struct {
        \\        fn read() u8 { return 7; }
        \\        const table: Table = .{ .read = read };
        \\    };
        \\};
        \\const Impl = struct {
        \\    fn read() u8 { return 13; }
        \\    fn replacement() u8 { return 37; }
        \\    const table: Table = .{ .read =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib ++ "read }; };" },
    };
    try tests.checkFiles(&s, &files, "start", 20);
    files[1].bytes = lib ++ "replacement }; };";
    try tests.checkFiles(&s, &files, "start", 44);
}

test "qualified static constructors forward a handle through a method and relocate its table" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const S = struct { var box: lib.Box = .init(lib.handle); };
        \\    const Alias = S;
        \\    const vt = S.box.handle.vt;
        \\    return vt.read() + Alias.box.state.n;
        \\}
    ;
    const lib =
        \\const ops = @import("ops.zig");
        \\const Table = ops.Table;
        \\const Handle = struct { ptr: *anyopaque, vt: *const Table };
        \\pub const handle: Handle = .{ .ptr = undefined, .vt = &ops.table };
        \\pub const Box = struct {
        \\    state: State,
        \\    handle: Handle,
        \\    pub fn init(h: Handle) Box { return State.initial.wrap(h); }
        \\};
        \\const State = struct {
        \\    n: u8,
        \\    fn wrap(self: State, h: Handle) Box { return .{ .state = self, .handle = h }; }
        \\    const initial: State = .{ .n =
    ;
    const ops =
        \\pub const Table = struct { read: *const fn () u8 };
        \\fn left() u8 { return 13; }
        \\fn right() u8 { return 37; }
        \\pub const table: Table = .{ .read =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib ++ "5 }; };" },
        .{ .path = "ops.zig", .bytes = ops ++ "left };" },
    };
    try tests.checkFiles(&s, &files, "start", 18);
    const data = s.committed.?.data;
    try testing.expectEqual(2, data.count());
    const box = data.values()[0];
    try testing.expectEqualSlices(u8, &@as([8]u8, @splat(0xaa)), box.bytes[0..8]);
    try testing.expectEqual(1, box.pointers.len);
    try testing.expectEqual(8, box.pointers[0].offset);
    try testing.expectEqualStrings("ops.zig:table", box.pointers[0].target);
    files[2].bytes = ops ++ "wrong }; fn wrong() u16 { return 2; }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[2].bytes = ops ++ "right };";
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = lib ++ "9 }; };";
    try tests.checkFiles(&s, &files, "start", 46);
}

test "a comptime constructor preserves callback table targets across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Table = struct { inc: *const fn (usize) usize, scale: *const fn (usize) usize };
        \\const Handle = struct { vtable: *const Table };
        \\fn add(n: usize) usize { return n + 4; }
        \\fn triple(n: usize) usize { return n * 3; }
        \\fn wrong() usize { return 1; }
        \\fn relay() Handle { const result = comptime make(); return result; }
        \\const handle: Handle = relay();
        \\export fn start() usize {
        \\    const h = handle;
        \\    const vt = h.vtable;
        \\    const again = handle;
        \\    if (vt != again.vtable or vt.scale != triple) return 0;
        \\    return vt.scale(vt.inc(5));
        \\}
        \\fn make() Handle { return .{ .vtable = &.{ .scale = triple, .inc =
    ;
    const suffix = " } }; }";
    try tests.checkSource(&s, prefix ++ "add" ++ suffix, "start", 27);
    const table = for (s.committed.?.data.values()) |d| {
        if (d.pointers.len == 2) break d;
    } else return error.MissingTable;
    try testing.expectEqual(.rodata, table.kind);
    for (table.pointers, [_][]const u8{ "root.zig:add", "root.zig:triple" }, 0..) |ptr, target, i| {
        try testing.expectEqual(i * 8, ptr.offset);
        try testing.expectEqual(.callback64, ptr.encoding);
        try testing.expectEqualStrings(target, ptr.target);
    }
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "wrong" ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ "triple" ++ suffix, "start", 45);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, prefix ++ "add" ++ suffix, "start", 27);
}

test "a copied global callback table follows target edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Table = struct { read: *const fn () u32, scale: *const fn (u32) u32 };
        \\const Handle = struct { vtable: *const Table };
        \\fn triple(n: u32) u32 { return n * 3; }
        \\const initial: Handle = .{ .vtable = &.{ .scale = triple, .read = read } };
        \\export fn start() u32 {
        \\    const vt = initial.vtable.*;
        \\    return vt.scale(vt.read());
        \\}
        \\fn read() u32 { return
    ;
    try tests.checkSource(&s, prefix ++ " 14; }", "start", 42);
    try tests.checkSource(&s, prefix ++ " 17; }", "start", 51);
    try testing.expect(s.committed.?.reused != 0);
}

test "a global receiver and its method's named callback table retain distinct storage across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Pool = @import("pool.zig");
        \\const Handle = @import("handle.zig");
        \\const handle = pool.handle();
        \\const Mode = enum { other };
        \\fn List(comptime T: type) type { return Make(T, null); }
        \\fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        items: Slice,
        \\        handle: Handle,
        \\        pub fn init(h: Handle) Self { return Self{ .items = &[_]T{}, .handle = h }; }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const S = struct { var list = List(u32).init(handle); };
        \\    S.list.items.len = 0;
        \\    const vt = S.list.handle.vtable;
        \\    return vt.read(13);
        \\}
    ;
    const pool =
        \\const Pool = @This();
        \\const Handle = @import("handle.zig");
        \\value: usize,
        \\pub fn handle(self: *Pool) Handle { return .{ .ptr = self, .vtable = &vtable }; }
        \\fn add(x: usize) usize { return x + 7; }
        \\fn twice(x: usize) usize { return x * 2; }
        \\fn wrong() usize { return 0; }
        \\const vtable: Handle.Table = .{ .read =
    ;
    const handle =
        \\ptr: *anyopaque,
        \\vtable: *const Table,
        \\pub const Table = struct { read: *const fn (usize) usize };
    ;
    const initial = root ++ "var pool: Pool = .{ .value = 13 };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = initial },
        .{ .path = "pool.zig", .bytes = pool ++ " add };" },
        .{ .path = "handle.zig", .bytes = handle },
    };
    try tests.checkFiles(&s, &files, "start", 20);
    const data = s.committed.?.data;
    const list = data.values()[0];
    try testing.expectEqual(3, list.pointers.len);
    for (list.pointers, [_][]const u8{ ":empty-slice", "root.zig:pool", "pool.zig:vtable" }, [_]u32{ 0, 16, 24 }) |ptr, target, offset| {
        try testing.expectEqual(offset, ptr.offset);
        try testing.expectEqual(.abs64, ptr.encoding);
        try testing.expectEqualStrings(target, ptr.target);
    }
    const instance = data.get("root.zig:pool").?;
    try testing.expectEqual(.data, instance.kind);
    try testing.expectEqual(13, instance.bytes[0]);
    const table = data.get("pool.zig:vtable").?;
    try testing.expectEqual(.rodata, table.kind);
    try testing.expectEqual(.callback64, table.pointers[0].encoding);
    try testing.expectEqualStrings("pool.zig:add", table.pointers[0].target);
    files[1].bytes = pool ++ " wrong };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = pool ++ " twice };";
    try tests.checkFiles(&s, &files, "start", 26);
    try testing.expectEqualStrings("pool.zig:twice", s.committed.?.data.get("pool.zig:vtable").?.pointers[0].target);
    files[0].bytes = root ++ "const pool: Pool = .{ .value = 13 };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[0].bytes = root ++ "threadlocal var pool: Pool = undefined;";
    try testing.expectError(error.RuntimeArgument, s.compileFiles(&files, "start"));
    files[0].bytes = initial;
    try tests.checkFiles(&s, &files, "start", 26);
}

test "a copied file constant owns its callback table across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Self = @This();
        \\const Allocator = @import("alloc.zig");
        \\cookie: usize,
        \\allocator: Allocator,
        \\var state: Self = .{ .cookie = 5, .allocator = .failing };
        \\export fn start() usize {
        \\    const vt = state.allocator.vtable;
        \\    return vt.free(vt.alloc(state.cookie));
        \\}
    ;
    const prefix =
        \\const Allocator = @This();
        \\ptr: *anyopaque,
        \\vtable: *const VTable,
        \\const VTable = struct { alloc: *const fn (usize) usize, free: *const fn (usize) usize };
        \\fn add(n: usize) usize { return n + 4; }
        \\fn triple(n: usize) usize { return n * 3; }
        \\fn wrong() usize { return 1; }
        \\pub const failing: Allocator = .{ .ptr = undefined, .vtable = &.{ .free = triple, .alloc =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "alloc.zig", .bytes = prefix ++ "add } };" },
    };
    try tests.checkFiles(&s, &files, "start", 27);
    const data = s.committed.?.data;
    const state = data.get("root.zig:state").?;
    try testing.expectEqual(1, state.pointers.len);
    try testing.expectEqual(16, state.pointers[0].offset);
    try testing.expectEqual(.abs64, state.pointers[0].encoding);
    const table = data.get(state.pointers[0].target).?;
    try testing.expectEqual(.rodata, table.kind);
    try testing.expectEqual(2, table.pointers.len);
    for (table.pointers, [_][]const u8{ "alloc.zig:add", "alloc.zig:triple" }, 0..) |ptr, target, i| {
        try testing.expectEqual(i * 8, ptr.offset);
        try testing.expectEqual(.callback64, ptr.encoding);
        try testing.expectEqualStrings(target, ptr.target);
    }
    files[1].bytes = prefix ++ "wrong } };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = prefix ++ "triple } };";
    try tests.checkFiles(&s, &files, "start", 45);
    try testing.expectEqual(2, s.committed.?.reused);

    files[0].bytes =
        \\const Allocator = @import("alloc.zig");
        \\const Mode = enum { other };
        \\fn List(comptime T: type) type { return Make(T, null); }
        \\fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        items: Slice,
        \\        allocator: Allocator,
        \\        pub fn init(a: Allocator) Self { return Self{ .items = &[_]T{}, .allocator = a }; }
        \\    };
        \\}
        \\var backing: [3]u32 = .{ 7, 8, 9 };
        \\export fn start() usize {
        \\    const S = struct {
        \\        const allocator = Allocator.failing;
        \\        var list = List(u32).init(allocator);
        \\    };
        \\    S.list.items = &backing;
        \\    S.list.items.len = 1;
        \\    const vt = S.list.allocator.vtable;
        \\    return vt.alloc(S.list.items.len);
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 3);
    files[1].bytes = prefix ++ "add } };";
    try tests.checkFiles(&s, &files, "start", 5);

    const impl =
        \\const Allocator = @import("alloc.zig");
        \\fn add(n: usize) usize { return n + 8; }
        \\fn triple(n: usize) usize { return n * 3; }
        \\pub const table: Allocator.VTable = .{ .free = triple, .alloc =
    ;
    var named = [_]Session.Source{
        files[0],
        .{ .path = "alloc.zig", .bytes =
        \\const Allocator = @This();
        \\ptr: *anyopaque,
        \\vtable: *const VTable,
        \\pub const VTable = struct { alloc: *const fn (usize) usize, free: *const fn (usize) usize };
        \\const impl = @import("impl.zig");
        \\pub const failing: Allocator = .{ .ptr = undefined, .vtable = &impl.table };
        },
        .{ .path = "impl.zig", .bytes = impl ++ "add };" },
    };
    try tests.checkFiles(&s, &named, "start", 9);
    named[2].bytes = impl ++ "triple };";
    try tests.checkFiles(&s, &named, "start", 3);
}

test "global record edges follow edits independently of text reuse" {
    // Zig's own layout is the oracle. The initializer reverses both pointers,
    // and the backing cell is reachable only by following a relocation.
    const Model = struct {
        n: u8,
        next: *Self,
        prev: *const Self,

        const Self = @This();
    };
    const prefix =
        \\const Cell = struct { n: u8, next: *@This(), prev: *const @This() };
        \\pub const handle: *Cell = &a;
        \\export fn start() u8 {
        \\    const p = handle;
        \\    p.next.n = 25;
        \\    return handle.n + p.next.n;
        \\}
        \\var a: Cell = .{ .prev = &a, .n = 17, .next = &
    ;
    const other = "b }; var b: Cell = .{ .n = 9, .prev = &b, .next = &a };";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, prefix ++ "a };", "start", 50);
    try testing.expectEqual(1, s.committed.?.data.count());
    try tests.checkSource(&s, prefix ++ other, "start", 42);
    const snapshot = s.committed.?;
    try testing.expectEqual(1, snapshot.reused);
    try testing.expectEqual(2, snapshot.data.count());
    for ([_][]const u8{ "root.zig:a", "root.zig:b" }, 0..) |name, i| {
        const atom = snapshot.data.get(name).?;
        try testing.expectEqual(@sizeOf(Model), atom.bytes.len);
        try testing.expectEqual(@alignOf(Model), atom.alignment);
        try testing.expectEqual(@as(u8, if (i == 0) 17 else 9), atom.bytes[@offsetOf(Model, "n")]);
        try testing.expectEqual(2, atom.pointers.len);
        const offsets = [_]usize{ @offsetOf(Model, "next"), @offsetOf(Model, "prev") };
        const targets = [_][]const u8{ if (i == 0) "root.zig:b" else "root.zig:a", name };
        for (atom.pointers, offsets, targets) |ptr, offset, target| {
            try testing.expectEqual(offset, ptr.offset);
            try testing.expectEqualStrings(target, ptr.target);
            try testing.expectEqual(.abs64, ptr.encoding);
            try testing.expectEqual(0, ptr.target_offset);
        }
    }
    try testing.expectError(error.MissingMember, s.begin(prefix ++ "b }; var b: Cell = .{ .next = &a, .n = 1 };", "start"));
    try testing.expectError(error.Lowering, s.begin(prefix ++ "b };", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "b }; const b: Cell = undefined;", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "b }; var b: u8 = 0;", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "b }; const Other = struct { n: u8, next: *@This(), prev: *const @This() }; var b: Other = undefined;", "start"));
    try testing.expectEqual(2, s.committed.?.data.count());
    try tests.checkSource(&s, prefix ++ "a };", "start", 50);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectEqual(1, s.committed.?.data.count());
}

test "local static cycles preserve identity through writes and read-only edges" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\export fn start() u8 {
        \\    const S = struct {
        \\        other: *@This(), x: u8,
        \\        var a: @This() = .{ .other = &b, .x = undefined };
        \\        var b: @This() = .{ .other = &a, .x = undefined };
        \\    };
        \\    const T = struct {
        \\        other: *const @This(), x: u8,
        \\        const a: @This() = .{ .other = &a, .x = 2 };
        \\    };
        \\    S.a.other.x = 13;
        \\    S.a.other.other.x = 27;
        \\    if (S.b.other != &S.a or T.a.other != &T.a) return 0;
        \\    return S.b.x + S.a.x + T.a.other.x;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    const image = try s.compile("const unused = 42;\n" ++ source, "start");
    defer testing.allocator.free(image);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.compareFresh(testing.allocator, "const unused = 42;\n" ++ source, "start", image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "static pointers rebind the same global cells across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var a: u32 = 7;
        \\var b: u32 = 7;
        \\const p: *u32 = &a;
        \\const q: ?*const u32 =
    ;
    const body =
        \\export fn start() u32 {
        \\    p.* = 13;
        \\    if (q == null) return 42;
        \\    if (p == q.?) return q.?.*;
        \\    return a + q.?.*;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ " &a;" ++ body, "start", 13);
    try testing.expectEqual(1, s.committed.?.data.count());
    try tests.checkSource(&s, prefix ++ " &b;" ++ body, "start", 20);
    try testing.expectEqual(2, s.committed.?.data.count());
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, prefix ++ " null;" ++ body, "start", 42);
    try tests.checkSource(&s, prefix ++ " &a;" ++ body, "start", 13);
}

test "an imported pointer names its defining file's storage and retains its access checks on replay" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\var n: u16 = 9;
        \\fn bump(p: *u16) void { p.* += 3; }
        \\export fn start() u16 {
        \\    if (lib.p == &n) return 0;
        \\    bump(lib.p);
        \\    return lib.p.* + n;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = "var n: u16 = 5; pub const p = &n;" },
    };
    try tests.checkFiles(&s, &files, "start", 17);
    files[1].bytes = "var n: u16 = 510; pub const p: *u16 = &n;";
    try tests.checkFiles(&s, &files, "start", 522);
    try testing.expectEqual(2, s.committed.?.reused);
    inline for (.{ "*const u16", "?*u16", "*i16" }) |ty| {
        files[1].bytes = "var n: u16 = 5; pub const p: " ++ ty ++ " = &n;";
        try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    }
}

test "a global factory record defaults its pointer array to null" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Pool(comptime n: usize) type {
        \\    return struct {
        \\        const Node = struct { value: u32 };
        \\        slots: [n]?*Node = @splat(null),
        \\        marker: u32 = 42,
        \\        pub const init: @This() = .{};
        \\    };
        \\}
        \\var pool: Pool(3) = .init;
        \\export fn start() u32 { return pool.marker; }
    , "start", 42);
    try testing.expectEqualSlices(u8, &@as([24]u8, @splat(0)), s.committed.?.data.get("root.zig:pool").?.bytes[0..24]);
}

test "signed global stores in a loop and a callee share storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\var n: i16 = -12;
        \\fn inc() void { n = n + 1; }
        \\export fn main() u8 {
        \\    var i: u8 = 0;
        \\    while (i < 3) : (i += 1) { n += 3; }
        \\    inc();
        \\    if (n == -2) return 42;
        \\    return 0;
        \\}
    , "main");
    defer testing.allocator.free(image);
    try testing.expectEqualSlices(u8, "\xf4\xff", s.committed.?.data.values()[0].bytes);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "a qualified callback table keeps its declaration and follows target edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Space = struct {
        \\    const Table = struct { get: *const fn () u8 };
        \\    const Other = struct { get: *const fn () u8 };
        \\};
        \\const Handle = struct { table: *const Space.Table };
        \\fn first() u8 { return 37; }
        \\fn second() u8 { return 53; }
        \\fn handle() Handle { return .{ .table = &table }; }
        \\export fn start() u8 { return handle().table.get(); }
        \\const table: Space.
    ;
    try tests.checkSource(&s, head ++ "Table = .{ .get = first };", "start", 37);
    try tests.checkSource(&s, head ++ "Table = .{ .get = second };", "start", 53);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other = .{ .get = second };", "start"));
    try tests.checkSource(&s, head ++ "Table = .{ .get = first };", "start", 37);
}

test "reassign a record pointer to an indexed global array field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Entry = struct { _: void align(32) = {}, counts: [2]usize = @splat(1) };
        \\const Table = struct { entries: [3]Entry, tag: u8 };
        \\var table: Table = .{ .entries = @splat(.{}), .tag = 9 };
        \\fn first() *Entry { return &table.entries[0]; }
        \\fn add(p: *Entry, n: usize) usize { p.counts[1] += n; return p.counts[1]; }
    ;
    const source = head ++
        \\fn pick(i: u32) u8 {
        \\    var p = first();
        \\    _ = add(p, 7);
        \\    p = &table.entries[i];
        \\    return @intCast(add(first(), 0) + add(p, 24) + table.tag);
        \\}
        \\export fn start() u8 {
    ;
    try tests.checkSource(&s, source ++ "return pick(2); }", "start", 42);
    try tests.checkSource(&s, source ++ "return pick(3); }", "start", error.OutOfBounds);
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\const Other = struct { _: void align(32) = {}, counts: [2]usize = @splat(1) };
        \\const More = struct { entries: [3]Other };
        \\var more: More = .{ .entries = @splat(.{}) };
        \\export fn start() u8 { var p = first(); p = &more.entries[1]; return @intCast(add(p, 0)); }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\const fixed: Table = .{ .entries = @splat(.{}), .tag = 1 };
        \\export fn start() u8 { var p = first(); p = &fixed.entries[1]; return @intCast(add(p, 0)); }
    , "start"));
}

test "an optional global pointer preserves the imported factory specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const api = @import("api.zig");
        \\const State = struct {
        \\    var flag: ?*const api.Cell(bool) = null;
        \\    fn reset() void { flag = null; }
        \\    fn set(p: *const api.Cell(bool)) void { flag = p; }
        \\    fn check() bool { const p = flag orelse return false; return p.value; }
        \\};
        \\export fn start() u8 {
        \\    State.set(&val);
        \\    if (!State.check()) return 1;
        \\    State.reset();
        \\    return if (State.check()) 2 else 42;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source ++ "var val: api.Cell(bool) = .init(true);" },
        .{ .path = "api.zig", .bytes =
        \\pub fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        value: T,
        \\        pub fn init(v: T) @This() { return .{ .value = v }; }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = source ++ "var val: api.Cell(u8) = .init(1);";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "an undefined record array tracks imported element alignment and stride across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Self = @This();
        \\const config = @import("config.zig");
        \\const Thread = struct { _: void align(config.line) = {}, count: usize, next: ?*Thread };
        \\threads: [3]Thread,
        \\marker: u8,
        \\var pool: Self = .{ .threads = undefined, .marker = 39 };
        \\export fn start() u8 { pool.marker += 3; return pool.marker; }
        },
        .{ .path = "config.zig", .bytes = undefined },
    };
    inline for (.{ 32, 128, 64 }) |line| {
        const Thread = struct {
            const Self = @This();
            _: void align(line) = {},
            count: usize,
            next: ?*Self,
        };
        const Pool = struct { threads: [3]Thread, marker: u8 };
        files[1].bytes = std.fmt.comptimePrint("pub const line = {d};", .{line});
        try tests.checkFiles(&s, &files, "start", 42);
        const atom = s.committed.?.data.get("root.zig:pool").?;
        try testing.expectEqual(@alignOf(Pool), atom.alignment);
        try testing.expectEqual(@sizeOf(Pool), atom.bytes.len);
        try testing.expectEqual(39, atom.bytes[@offsetOf(Pool, "marker")]);
        const bytes: [@sizeOf([3]Thread)]u8 = @splat(0xaa);
        try testing.expectEqualSlices(u8, &bytes, atom.bytes[@offsetOf(Pool, "threads")..][0..bytes.len]);
    }
}
