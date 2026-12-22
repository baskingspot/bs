const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "a public alias can name a private member only in its own file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "export fn start() u8 { return @import(\"lib.zig\").read(); }" },
        .{ .path = "lib.zig", .bytes =
        \\pub const read = Impl.get;
        \\pub const Impl = struct { fn get() u8 { return 37; } };
        },
    };
    try tests.checkFiles(&s, &files, "start", 37);
    files[1].bytes =
        \\pub const read = Impl.get;
        \\pub const Impl = struct { fn get() u8 { return 19; } };
    ;
    try tests.checkFiles(&s, &files, "start", 19);
    files[0].bytes = "export fn start() u8 { return @import(\"lib.zig\").Impl.get(); }";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
}

test "a local comparator parameter names a record in the enclosing method's container" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Table = struct {
        \\    pub const Entry = struct { ts: i64, pos: u64 };
        \\    fn find(entries: []const Entry, ts: i64) usize {
        \\        const Context = struct {
        \\            fn compare(key: i64, entry: Entry) bool { return key < entry.ts; }
        \\        };
        \\        return @intFromBool(Context.compare(ts, entries[1]));
        \\    }
        \\};
        \\export fn start() usize {
        \\    const a = [_]Table.Entry{ .{ .ts = 3, .pos = 1 }, .{ .ts = 9, .pos = 2 } };
        \\    return Table.find(&a, 7);
        \\}
    , "start", 1);
}

test "a field follows the selected factory through a re-export" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const State = struct {
        \\    const Item = @import("lib.zig").Item;
        \\    item: Item,
        \\};
        \\export fn start() u8 { return @sizeOf(State); }
        },
        .{ .path = "lib.zig", .bytes = "pub const Item = @import(\"item.zig\").Selected;" },
        .{ .path = "item.zig", .bytes =
        \\const cpu = @import("builtin").cpu;
        \\pub const Selected = if (cpu.has(.x86, .avx)) Box(u8) else Box(u32);
        \\fn Box(comptime T: type) type { return struct { value: T }; }
        },
    };
    try tests.checkFiles(&s, &files, "start", 4);
    files[2].bytes =
        \\const cpu = @import("builtin").cpu;
        \\pub const Selected = if (cpu.has(.x86, .sse2)) Box(u16) else Box(u32);
        \\fn Box(comptime T: type) type { return struct { value: T }; }
    ;
    try tests.checkFiles(&s, &files, "start", 2);
}

test "a factory method parameter follows a sibling alias of a file namespace member" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Box = @import("box.zig").Box;
        \\export fn start() u8 { return Box(u8).read(.{ .n = 42 }); }
        },
        .{ .path = "mode.zig", .bytes = "pub const Mode = enum { fast, slow };" },
        .{ .path = "box.zig", .bytes =
        \\const Mode = @import("mode.zig").Mode;
        \\const Base = struct { pub const Config = struct { n: u8, mode: Mode = .slow }; };
        \\pub fn Box(comptime T: type) type {
        \\    return struct {
        \\        pub const Config = Base.Config;
        \\        pub fn read(c: Config) T { return if (c.mode == .slow) c.n else 0; }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "a file record forwards a method to another file and tracks its visibility" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Counter = @import("Counter.zig");
        \\export fn start() u8 { var c = Counter{ .n = 41 }; return c.add(2); }
        },
        .{ .path = "Counter.zig", .bytes =
        \\n: u8,
        \\const impl = @import("impl.zig");
        \\pub const add = impl.add;
        },
        .{ .path = "impl.zig", .bytes = "pub fn add(c: *@import(\"Counter.zig\"), n: u8) u8 { return c.n + n; }" },
    };
    try tests.checkFiles(&s, &files, "start", 43);
    files[2].bytes = files[2].bytes[4..];
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
}

test "a file record exposes a private method through a public alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Counter = @import("Counter.zig");
        \\export fn start() u8 {
        \\    var c: Counter = .{ .n = 13 };
        \\    c.add(29);
        \\    return c.n;
        \\}
        },
        .{ .path = "Counter.zig", .bytes =
        \\n: u8,
        \\pub const add = impl;
        \\fn impl(self: *@This(), amount: u8) void { self.n += amount; }
        },
    }, "start", 42);
}

test "a forwarded factory result points to the caller's optional record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Match = struct { name: []const u8, n: u8 };
        \\fn use(map: *lib.Map(?Match)) !u8 {
        \\    var value: ?Match = null;
        \\    var result = try map.find();
        \\    result.value_ptr = &value;
        \\    result.value_ptr.* = null;
        \\    result.value_ptr.* = .{ .name = "hello", .n = 37 };
        \\    return value.?.n + @as(u8, @intCast(value.?.name.len));
        \\}
        \\const Mode = union(enum) { given: u8, search: lib.Map(?Match) };
        \\fn run(mode: *Mode) !u8 {
        \\    switch (mode.*) {
        \\        .given => |v| return v,
        \\        .search => |*map| return use(map),
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var mode: Mode = .{ .search = .empty };
        \\    return run(&mode) catch 0;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Map(comptime V: type) type { return Impl(u8, V, 41); }
        \\fn Impl(comptime K: type, comptime V: type, comptime n: u8) type {
        \\    return struct {
        \\        pub const empty: @This() = .{};
        \\        size: K = n,
        \\        pub const Result = struct { value_ptr: *V, found: bool };
        \\        pub fn find(self: *@This()) error{Bad}!Result {
        \\            if (self.size == 0) return error.Bad;
        \\            return .{ .value_ptr = undefined, .found = true };
        \\        }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "a local record points through a captured alias of an imported type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    var c = lib.Counter{ .n = 37 };
        \\    const Item = lib.Counter;
        \\    const View = struct { ptr: *Item };
        \\    var v = View{ .ptr = &c };
        \\    v.ptr.n += 5;
        \\    return c.n;
        \\}
        },
        .{ .path = "lib.zig", .bytes = "pub const Counter = struct { n: u8 };" },
    }, "start", 42);
}

test "a global initialized from an imported member reads the defining file's literal" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\var c: @import("lib.zig").Counter = .init;
        \\export fn start() u8 { c.increment(); return c.n; }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Counter = struct {
        \\    n: u8,
        \\    pub fn increment(c: *Counter) void { c.n += 1; }
        \\    pub const init: Counter = .{ .n = 41 };
        \\};
        },
    }, "start", 42);
}

test "a union payload uses the same forwarded factory for layout and initialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Match = struct { n: u8 };
        \\const Mode = union(enum) { given: u8, search: lib.Map(?Match) };
        \\const Cmd = struct { mode: Mode, flag: bool };
        \\fn size(map: *const lib.Map(?Match)) u8 { return map.size; }
        \\fn run(enabled: bool) u8 {
        \\    var mode: ?Mode = null;
        \\    if (enabled) mode = .{ .given = 1 };
        \\    const cmd: Cmd = .{ .mode = mode orelse .{ .search = .empty }, .flag = enabled };
        \\    if (cmd.flag) return cmd.mode.given;
        \\    if (cmd.mode.search.size != 41) return 0;
        \\    return size(&cmd.mode.search);
        \\}
        \\export fn start() u8 { return run(true) + run(false); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Map(comptime V: type) type { return Impl(u8, V, 41); }
        \\fn Impl(comptime K: type, comptime V: type, comptime n: u8) type {
        \\    return struct {
        \\        pub const empty: @This() = .{};
        \\        size: u8 = n,
        \\        pub fn key() K { return 0; }
        \\        pub fn value() V { return null; }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "direct factory fields retain the scope of a sibling element type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const A = struct { n: u8 };
        \\const B = struct { n: u32 };
        \\const Pair = struct { a: lib.Make(A) = .{}, b: lib.Make(B) = .{}, tag: u8 };
        \\fn init(n: u8) Pair { return .{ .tag = n }; }
        \\export fn start() u8 { return init(42).tag; }
        },
        .{ .path = "lib.zig", .bytes =
        \\const lists = @import("lists.zig");
        \\pub fn Make(comptime T: type) type {
        \\    return struct {
        \\        pub const Entry = struct { value: T };
        \\        pub const List = lists.List(Entry);
        \\        items: List = .{},
        \\    };
        \\}
        },
        .{ .path = "lists.zig", .bytes =
        \\pub fn List(comptime T: type) type {
        \\    return struct {
        \\        len: usize = 0,
        \\        pub fn size() usize { return @sizeOf(T); }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "comptime layout with borrowed factory options resolves a sibling type argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Pair = struct {
        \\    a: lib.Make(.{}),
        \\    tag: u8,
        \\};
        \\fn offset() u8 { return @offsetOf(Pair, "tag"); }
        \\export fn start() u8 { return comptime offset(); }
        },
        .{ .path = "lib.zig", .bytes =
        \\const Config = struct { size: u8 = 7 };
        \\pub fn Make(comptime config: Config) type {
        \\    return struct {
        \\        const Entry = struct { value: [config.size]u8 };
        \\        const List = Wrap(Entry);
        \\        items: List = .{},
        \\    };
        \\}
        \\fn Wrap(comptime T: type) type {
        \\    return struct { len: usize = 0, pub fn size() usize { return @sizeOf(T); } };
        \\}
        },
    }, "start", 8);
}

test "a checked factory body borrows its nested record argument during comptime layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("fold.zig");
        \\const Pair = struct { a: lib.Make(.{}), tag: u8 };
        \\fn offset() u8 { return @offsetOf(Pair, "tag"); }
        \\export fn start() u8 { return comptime offset(); }
        },
        .{ .path = "fold.zig", .bytes =
        \\const Config = struct { size: u8 = 7 };
        \\pub fn Make(comptime config: Config) type {
        \\    return struct {
        \\        const Entry = struct { value: [config.size]u8 };
        \\        const List = Wrap(Entry, 3);
        \\        items: List,
        \\    };
        \\}
        \\fn Wrap(comptime T: type, comptime n: usize) type {
        \\    if (n == 0) @compileError("zero");
        \\    return struct { len: [n]usize, pub fn size() usize { return @sizeOf(T); } };
        \\}
        },
    }, "start", 24);
}

test "a field declaration literal uses its option factory during initialization and freezing" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("opts.zig");
        \\const Pair = struct {
        \\    a: lib.Make(.{ .size = 13 }),
        \\    tag: u8,
        \\    const instance: Pair = .{ .a = .init, .tag = 42 };
        \\};
        \\export fn start() u8 { const p = Pair.instance; return p.a.value + p.tag; }
        },
        .{ .path = "opts.zig", .bytes =
        \\const Config = struct { size: u8 = 7 };
        \\pub fn Make(comptime config: Config) type {
        \\    return struct {
        \\        const Self = @This();
        \\        pub const init: Self = .{};
        \\        value: u8 = config.size,
        \\    };
        \\}
        },
    }, "start", 55);
}

test "a frozen factory field retains null record pointers and the next field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("slots.zig");
        \\const Pair = struct {
        \\    a: lib.Make(.{}),
        \\    tag: u8,
        \\    const instance: Pair = .{ .a = .init, .tag = 3 };
        \\};
        \\export fn start() u8 {
        \\    const p = Pair.instance;
        \\    if (p.a.items[2] != null) return 1;
        \\    return p.a.value + p.tag;
        \\}
        },
        .{ .path = "slots.zig", .bytes =
        \\const Config = struct { count: u8 = 3 };
        \\pub fn Make(comptime config: Config) type {
        \\    return struct {
        \\        const Self = @This();
        \\        pub const init: Self = .{};
        \\        items: [config.count]?*Self = @splat(null),
        \\        value: u8 = 39,
        \\    };
        \\}
        },
    }, "start", 42);
}

test "a file alias follows edits to a qualified string slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const options = @import("opt.zig");
        \\const text = options.value;
        \\fn first(bytes: []const u8) u8 { return bytes[0]; }
        \\export fn start() u8 { return first(text); }
        },
        .{ .path = "opt.zig", .bytes = "pub const value: []const u8 = \"*abc\";" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const value: []const u8 = \"+abc\";";
    try tests.checkFiles(&s, &files, "start", 43);
}

test "a nested method follows edits to an imported factory alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const make =
        \\fn Outer(comptime T: type) type {
        \\    return struct {
        \\        const width = T.size;
        \\        pub const Inner = struct {
        \\            pub fn add(x: u8) u8 { return x + width; }
        \\        };
        \\    };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Alias = @import("outer.zig").A;
        \\export fn start() u8 { return Alias.Inner.add(25); }
        },
        .{ .path = "outer.zig", .bytes = make ++ "pub const A = Outer(struct { pub const size = 17; });" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = make ++ "pub const A = Outer(struct { pub const size = 8; });";
    try tests.checkFiles(&s, &files, "start", 33);
}

test "a nested factory member aliases a parent scalar in each specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Outer(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const width = T.size;
        \\        pub const Inner = struct {
        \\            pub const count = width;
        \\            pub const qualified = Self.width;
        \\        };
        \\    };
        \\}
        \\const A = Outer(struct { pub const size = 17; });
        \\const B = Outer(struct { pub const size = 8; });
        \\export fn start() u8 { return A.Inner.count + A.Inner.qualified + B.Inner.qualified; }
    , "start", 42);
}

test "method initializes a mutable This with an imported field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Box = struct {
        \\    item: @import("item.zig").Item,
        \\    fn make(n: u8) @This() {
        \\        var b = @This(){ .item = .{ .n = n } };
        \\        b.item.n += 2;
        \\        return b;
        \\    }
        \\};
        \\export fn start() u8 { return Box.make(40).item.n; }
        },
        .{ .path = "item.zig", .bytes = "pub const Item = struct { n: u8 };" },
    }, "start", 42);
}

test "a tagged array argument snapshots its payload before a later mutation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn mutate(x: *lib.U) u8 { x.* = .{ .a = 30 }; return 1; }
        \\fn sum(xs: [2]lib.U, n: u8) u8 { return xs[0].a + xs[1].b + n; }
        \\export fn start() u8 {
        \\    var x: [2]lib.U = undefined;
        \\    x[0] = .{ .a = 15 };
        \\    x[1] = .{ .b = 26 };
        \\    return sum(x, mutate(&x[0]));
        \\}
        },
        .{ .path = "lib.zig", .bytes = "pub const U = union(enum) { a: u8, b: u8 };" },
    }, "start", 42);
}

test "an imported inferred vector alias initializes a mutable float array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lanes = @import("lib.zig").lanes;
        \\export fn start() u8 {
        \\    var x: [4]f32 = lanes;
        \\    x[1] += x[0];
        \\    return @intFromFloat(x[1]);
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\fn fill(comptime T: type, v: T) @Vector(4, T) { return @splat(v); }
        \\pub const lanes = fill(f32, 21);
        },
    }, "start", 42);
}

test "mutable copies of an imported tagged array keep independent tags and payloads" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const init = @import("lib.zig").init;
        \\export fn start() u8 {
        \\    var x: [2]lib.U = init;
        \\    x[1] = .{ .b = 10 };
        \\    var y: [2]lib.U = init;
        \\    y[0] = .{ .b = 2 };
        \\    return x[0].a + x[1].b + y[0].b + y[1].a;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const U = union(enum) { a: u8, b: u8 };
        \\pub const init: [2]U = blk: {
        \\    var result: [2]U = undefined;
        \\    for (0..2) |i| result[i] = .{ .a = 15 };
        \\    break :blk result;
        \\};
        },
    }, "start", 42);
}

test "method on an imported constant annotated with the file's @This alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Mat = @import("mat.zig");
        \\export fn start() u8 {
        \\    const t = Mat.identity.add(1).add(1);
        \\    return @intFromFloat(t.n);
        \\}
        },
        .{ .path = "mat.zig", .bytes =
        \\const Mat = @This();
        \\const Float = f64;
        \\n: Float,
        \\pub const identity: Mat = .{ .n = 40 };
        \\pub fn add(m: Mat, n: Float) Mat { return .{ .n = m.n + n }; }
        },
    }, "start", 42);
}

test "a type argument alias follows a namespace member's factory across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const make = "fn Make(comptime n: u8) type { return struct { pub const value: u8 = n; }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Item = @import("catalog.zig").Kinds.Item;
        \\fn read(comptime T: type) u8 { return T.read(); }
        \\export fn start() u8 { return read(Item); }
        },
        .{ .path = "catalog.zig", .bytes =
        \\const data = @import("data.zig");
        \\pub const Kinds = struct { pub const Item = Wrap(data.Entry); };
        \\fn Wrap(comptime T: type) type {
        \\    return struct { pub fn read() u8 { return T.value; } };
        \\}
        },
        .{ .path = "data.zig", .bytes = "pub const Entry = Make(42);" ++ make },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "pub const Entry = Make(17);" ++ make;
    try tests.checkFiles(&s, &files, "start", 17);
}

test "a union payload named through a direct import follows record edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Event = union(enum) { idle, position: @import("cursor.zig").Cursor };
        \\const Result = struct { event: ?Event };
        \\fn parse(row: u16) Result {
        \\    return .{ .event = .{ .position = .{ .row = row, .col = 7 } } };
        \\}
        \\export fn start() usize {
        \\    const r = parse(35);
        \\    const event = r.event.?;
        \\    const pos = event.position;
        \\    return pos.row + @sizeOf(@TypeOf(pos));
        \\}
        },
        .{ .path = "cursor.zig", .bytes = "pub const Cursor = struct { row: u16, col: u16 };" },
    };
    try tests.checkFiles(&s, &files, "start", 39);
    files[1].bytes = "pub const Cursor = struct { row: u16, col: u32 };";
    try tests.checkFiles(&s, &files, "start", 43);
}

test "constant rows select a constructed method receiver through a namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct {
        \\    n: u8,
        \\    fn init(bytes: [2]u8) Row { return .{ .n = bytes[1] }; }
        \\    fn read(self: Row) u8 { return self.n; }
        \\    fn size(self: *const Row, extra: usize) usize { return self.n + extra; }
        \\};
        \\const Table = struct {
        \\    const pair = "a*".*;
        \\    const rows = struct { first: Row, last: Row }{
        \\        .first = Row.init("xy".*), .last = Row.init(pair),
        \\    };
        \\    fn first() u8 { return rows.first.read(); }
        \\};
        \\export fn start() usize {
        \\    const last = Table.rows.last;
        \\    var input: [3]u8 = undefined;
        \\    var output: [last.size(input.len)]u8 = undefined;
        \\    _ = &input;
        \\    _ = &output;
        \\    return output.len + Table.rows.last.read() + Table.first() + last.read();
        \\}
    , "start", 45 + 42 + 'y' + 42);
}

test "a factory alias calls a nested imported type across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Box = Make(@import("catalog.zig").Catalog);
        \\fn Make(comptime T: type) type {
        \\    return struct {
        \\        pub const Alias = T;
        \\        pub fn read() u8 { return Alias.items.Item.get(); }
        \\    };
        \\}
        \\export fn start() u8 { return Box.read(); }
        },
        .{ .path = "catalog.zig", .bytes = "pub const Catalog = struct { pub const items = @import(\"items.zig\"); };" },
        .{ .path = "items.zig", .bytes = "pub const Item = struct { pub fn get() u8 { return 17; } };" },
        .{ .path = "other.zig", .bytes = "pub const Item = struct { pub fn get() u8 { return 29; } };" },
    };
    try tests.checkFiles(&s, &files, "start", 17);
    files[2].bytes = "pub const Item = struct { pub fn get() u8 { return 42; } };";
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Catalog = struct { pub const items = @import(\"other.zig\"); };";
    try tests.checkFiles(&s, &files, "start", 29);
}

test "a factory query and default select the same sibling record in each specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Thing = struct { n: u8, pub const init: Thing = .{ .n = 37 }; };
        \\const Config = struct { flag: bool, Item: type = Thing };
        \\fn Box(c: Config) type {
        \\    return struct {
        \\        x: @TypeOf(initial) = initial,
        \\        const initial = if (c.flag) c.Item.init else Inner{};
        \\        const Inner = struct { m: u8 = 5 };
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const b: Box(.{ .flag = true }) = .{};
        \\    const a: Box(.{ .flag = false }) = .{};
        \\    return b.x.n + a.x.m;
        \\}
    , "start", 42);
}

test "an imported factory captures booleans and resolves its type default in the declaring file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Inner = struct { const Item = u64; };
        \\export fn start() u8 {
        \\    const b: lib.Box(.{ .first = false, .second = true }) = .{ .n = 40 };
        \\    return b.get() + lib.size(.{ .first = true, .second = false });
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\const Inner = struct { const Item = struct { n: u16 }; };
        \\pub const Config = struct { first: bool, second: bool, Item: type = Inner.Item };
        \\pub fn size(c: Config) u8 { return @intCast(@sizeOf(c.Item)); }
        \\pub fn Box(c: Config) type {
        \\    return struct {
        \\        n: u8,
        \\        pub fn get(self: @This()) u8 { return if (c.second and !c.first) self.n else 1; }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "a container re-exports an imported factory specialization and its constants" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Box = struct {
        \\    pub const Item = @import("items.zig").Item;
        \\    item: Item,
        \\};
        \\export fn start() u8 {
        \\    const box: Box = .{ .item = Box.Item.first };
        \\    return box.item.n;
        \\}
    ;
    const common =
        \\const Options = struct { n: comptime_int };
        \\pub fn Make(comptime options: Options) type {
        \\    return struct {
        \\        n: u8,
        \\        pub const first = @This(){ .n = options.n };
        \\    };
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "items.zig", .bytes = "const Make = @import(\"common.zig\").Make; pub const Item = Make(.{ .n = 42 });" },
        .{ .path = "common.zig", .bytes = common },
    }, "start", 42);
}

test "a factory method calls a namespace selected by an enum option across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const config = @import("config.zig");
        \\const impl = if (config.options.mode == .small) Small else Large;
        \\const Small = struct { fn size(x: anytype) usize { return x + 1; } };
        \\const Large = struct { fn size(x: anytype) usize { return x + 10; } };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        value: T,
        \\        fn read(self: @This()) usize { return impl.size(self.value); }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const b: Box(usize) = .{ .value = 32 };
        \\    return b.read();
        \\}
    ;
    const config =
        \\const Mode = enum { small, large };
        \\const Options = struct { mode: Mode = default };
        \\pub const options: Options = .{};
        \\const default =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "config.zig", .bytes = config ++ ".small;" },
    };
    try tests.checkFiles(&s, &files, "start", 33);
    files[1].bytes = config ++ ".large;";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "an imported factory re-exports a captured integer wider than the scalar reader" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Make = @import("maker.zig").Make;
        \\const Item = Make(.{ .Schema = @import("schema.zig"), .size = 0x
    ;
    const tail = "_0000000000000000_0000000000000000_0000000000000007 }); pub const size = Item.";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const items = @import("items.zig");
        \\export fn start() u8 {
        \\    const n: u256 = items.size;
        \\    return @truncate(n >> 192);
        \\}
        },
        .{ .path = "items.zig", .bytes = head ++ "2a" ++ tail ++ "size;" },
        .{ .path = "schema.zig", .bytes = "pub const Data = u8;" },
        .{ .path = "maker.zig", .bytes =
        \\const Options = struct { Schema: type, size: comptime_int };
        \\pub fn Make(comptime opts: Options) type {
        \\    const Schema = opts.Schema;
        \\    return struct { item: Schema.Data, pub const size = opts.size; const hidden = opts.size; };
        \\}
        },
    };
    const generic =
        \\const Catalog = struct { pub const items = @import("items.zig"); };
        \\fn read(comptime T: type) u8 {
        \\    const n: u256 = T.items.size;
        \\    return @truncate(n >> 192);
        \\}
        \\export fn start() u8 { return read(Catalog); }
    ;
    for ([_][:0]const u8{ files[0].bytes, generic }) |source| {
        files[0].bytes = source;
        files[1].bytes = head ++ "2a" ++ tail ++ "size;";
        try tests.checkFiles(&s, &files, "start", 42);
        files[1].bytes = head ++ "11" ++ tail ++ "size;";
        try tests.checkFiles(&s, &files, "start", 17);
        files[1].bytes = head ++ "11" ++ tail ++ "absent;";
        try testing.expectError(error.MissingMember, s.beginFiles(&files, "start"));
        files[1].bytes = head ++ "11" ++ tail ++ "hidden;";
        try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
    }
}

test "a factory method returns an integer wider than two words" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Make = @import("maker.zig").Make;
        \\const Item = Make(.{ .bits = 192 });
        \\export fn start() u8 {
        \\    return @truncate(Item.encode(42) >> 184);
        \\}
        },
        .{ .path = "maker.zig", .bytes =
        \\const Options = struct { bits: comptime_int };
        \\pub fn Make(comptime opts: Options) type {
        \\    return struct {
        \\        const Word = @Int(.unsigned, opts.bits);
        \\        pub fn encode(code: u8) Word { return @as(Word, code) << 184; }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a comptime call captures a local alias of an imported options factory" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Catalog = struct { pub const Item = @import("items.zig").Item; };
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\fn read(comptime T: type) u8 {
        \\    const Item = T.Item;
        \\    comptime check(Item.size == 42);
        \\    return Item.size;
        \\}
        \\export fn start() u8 { return read(Catalog); }
        },
        .{ .path = "items.zig", .bytes =
        \\const Make = @import("maker.zig").Make;
        \\pub const Item = Make(.{ .Schema = @import("schema.zig"), .size = 42 });
        },
        .{ .path = "schema.zig", .bytes = "pub const Data = u8;" },
        .{ .path = "maker.zig", .bytes =
        \\const Options = struct { Schema: type, size: comptime_int };
        \\pub fn Make(comptime opts: Options) type {
        \\    const Schema = opts.Schema;
        \\    return struct { item: Schema.Data, pub const size = opts.size; };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a comptime constructor returns the caller's specialized record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Catalog = struct { pub const Item = @import("items.zig").Item; };
        \\fn read(comptime T: type) u8 {
        \\    const Item = T.Item;
        \\    const item = comptime Item.init(40) catch unreachable;
        \\    return item.code;
        \\}
        \\export fn start() u8 { return read(Catalog); }
        },
        .{ .path = "items.zig", .bytes =
        \\const Make = @import("maker.zig").Make;
        \\pub const Item = Make(.{ .offset = 2 });
        },
        .{ .path = "maker.zig", .bytes =
        \\const Options = struct { offset: comptime_int };
        \\pub fn Make(comptime opts: Options) type {
        \\    return struct {
        \\        code: u8,
        \\        pub fn init(code: u8) error{Invalid}!@This() {
        \\            if (code == 0) return error.Invalid;
        \\            return .{ .code = code + opts.offset };
        \\        }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a nested field alias selects a namespace by switch then if" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const builtin = @import("builtin");
        \\const os = builtin.os.tag;
        \\const A = struct { n: u8, fn init() A { return .{ .n = 42 }; } };
        \\const B = struct { other: u32 };
        \\const Wrapper = struct {
        \\    const Inner = switch (os) {
        \\        .linux => if (!builtin.link_libc or builtin.abi == .musl and builtin.link_mode == .static) A else B,
        \\        else => B,
        \\    };
        \\    inner: Inner,
        \\    fn init() Wrapper {
        \\        if (Inner == A) return .{ .inner = Inner.init() };
        \\        unreachable;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const w = Wrapper.init();
        \\    return w.inner.n;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "captured struct methods use the imported file or nested namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Widget = @import("Widget.zig");
        \\fn Reader(comptime T: type) type {
        \\    return struct {
        \\        fn read() u8 {
        \\            var value = T.init(.{});
        \\            value.n += 1;
        \\            return @intCast(value.n);
        \\        }
        \\    };
        \\}
        \\const A = Reader(Widget.Small);
        \\const B = Reader(Widget);
        \\export fn start() u8 { return 10 * A.read() + B.read(); }
    ;
    const widget =
        \\n: u64,
        \\const Self = @This();
        \\pub const Options = struct {};
        \\pub fn init(_: Options) Self { return .{ .n = 2 }; }
        \\pub const Small = struct {
        \\    n: u8,
        \\    pub fn init(_: Options) Small { return .{ .n = 4 }; }
        \\};
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "Widget.zig", .bytes = widget },
    }, "start", 53);
}

test "a returned record uses an imported factory type through a namespace member" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Shelf = struct {
        \\    pub const Item = @import("item.zig").Item;
        \\};
        \\const Result = struct { item: Shelf.Item };
        \\fn obtain(n: u8) Result { return .{ .item = .{ .n = n } }; }
        \\export fn start() u8 { return obtain(37).item.n; }
    ;
    const item =
        \\fn Box(comptime T: type) type { return struct { n: T }; }
        \\pub const Item = Box(u8);
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "item.zig", .bytes = item },
    }, "start", 37);
}

test "a sibling field alias follows an imported options factory across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const factory =
        \\const Options = struct { count: comptime_int };
        \\pub fn Make(comptime opts: Options) type {
        \\    return struct {
        \\        data: [opts.count]u8,
    ;
    const initial = "pub const initial = @This(){ .data = @splat(7) }; }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Shelf = struct {
        \\    pub const Item = @import("item.zig").Item;
        \\    item: Item,
        \\    spare: Item = Item.initial,
        \\    pub const full = Shelf{ .item = Item.initial };
        \\};
        \\export fn start() u8 {
        \\    const shelf = Shelf.full;
        \\    return shelf.item.data[2] + shelf.spare.data[0];
        \\}
        },
        .{ .path = "item.zig", .bytes =
        \\const common = @import("common.zig");
        \\const Make = common.Make;
        \\pub const Item = Make(.{ .count = 3 });
        },
        .{ .path = "common.zig", .bytes = factory ++ initial },
    };
    try tests.checkFiles(&s, &files, "start", 14);
    files[2].bytes = factory ++ "pub const initial = @This(){ .data = @splat(19) }; }; }";
    try tests.checkFiles(&s, &files, "start", 38);
}

test "a returned record copies an imported field with a named default" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Item = @import("item.zig").Item;
        \\const initial: Item = .{ .n = 3 };
        \\const Box = struct { item: Item = initial };
        \\const Owner = struct { box: Box };
        \\const Result = struct { copy: Box };
        \\fn obtain(owner: *Owner) Result { return .{ .copy = owner.box }; }
        \\export fn start() u8 {
        \\    var owner: Owner = .{ .box = .{} };
        \\    const result = obtain(&owner);
        \\    return result.copy.item.n;
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "item.zig", .bytes = "pub const Item = struct { n: u8 };" },
    }, "start", 3);
}

test "a returned record initializes a sibling factory alias with a declaration literal" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const lib = @import("lib.zig");
        \\const Key = enum { a, b };
        \\const Result = struct {
        \\    const Table = lib.Map(Key, void, false);
        \\    table: Table = .empty,
        \\    id: u8,
        \\};
        \\fn obtain(id: u8) Result { return .{ .id = id }; }
        \\export fn start() u8 { const r = obtain(5); return r.table.len + r.id; }
    ;
    const lib =
        \\pub fn Map(comptime K: type, comptime V: type, comptime flag: bool) type { return struct {
        \\    const Self = @This();
        \\    pub const enabled = flag;
        \\    pub const Entry = struct { key: K, value: V };
        \\    len: u8,
    ;
    const tail = "const empty: Self = .{ .len = 37 }; }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "lib.zig", .bytes = lib ++ "pub " ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = lib ++ tail;
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
}

test "a switch initializes an untagged field from optional imported records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller =
        \\const data = @import("data.zig");
        \\const Choice = union(enum) { first: ?data.Small, second: ?data.Large };
        \\const Options = struct { choice: Choice };
        \\const Box = struct { item: union { first: data.Small, second: data.Large }, marker: u8 };
        \\fn read(options: Options, which: u8) u8 {
        \\    return inspect(.{
        \\        .item = switch (options.choice) {
        \\            .first => |opt| if (opt) |v| .{ .first = v } else undefined,
        \\            .second => |opt| if (opt) |v| .{ .second = v } else undefined,
        \\        },
        \\        .marker = 3,
        \\    }, which);
        \\}
        \\fn inspect(box: Box, which: u8) u8 {
        \\    if (which == 0) return box.marker;
        \\    if (which == 1) return box.item.first.x;
        \\    return box.item.second.y;
        \\}
        \\export fn start() u8 {
        \\    if (read(.{ .choice = .{ .first = null } }, 0) != 3) return 1;
        \\    if (read(.{ .choice = .{ .first = .{ .x = 9 } } }, 1) != 9) return 2;
        \\    return read(.{ .choice = .{ .second = .{ .x = 17, .y = 42 } } }, 2);
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = caller },
        .{ .path = "data.zig", .bytes = "pub const Small = struct { x: u8 }; pub const Large = struct { x: u64, y: u8 };" },
    }, "start", 42);
}

test "switch captures optional imported records in a union field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller =
        \\const data = @import("data.zig");
        \\const Choice = union(enum) { first: ?data.Small, second: ?data.Large };
        \\const Options = struct { choice: Choice };
        \\fn read(options: Options) u8 {
        \\    switch (options.choice) {
        \\        .first => |opt| if (opt) |v| { return v.x; },
        \\        .second => |opt| if (opt) |v| { return v.y; },
        \\    }
        \\    return 3;
        \\}
        \\export fn start() u8 {
        \\    if (read(.{ .choice = .{ .first = null } }) != 3) return 1;
        \\    if (read(.{ .choice = .{ .first = .{ .x = 9 } } }) != 9) return 2;
        \\    return read(.{ .choice = .{ .second = .{ .x = 17, .y = 42 } } });
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = caller },
        .{ .path = "data.zig", .bytes = "pub const Small = struct { x: u8 }; pub const Large = struct { x: u64, y: u8 };" },
    }, "start", 42);
}

test "a union field method distinguishes tags with null imported record payloads" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller =
        \\const data = @import("data.zig");
        \\const Owner = struct {
        \\    const Choice = union(enum) {
        \\        first: ?data.Small,
        \\        second: ?data.Large,
        \\        fn isSecond(self: @This()) bool { return self == .second; }
        \\    };
        \\    const Options = struct { choice: Choice = .{ .first = null } };
        \\    fn check(options: Options) bool { return options.choice.isSecond(); }
        \\};
        \\export fn start() u8 {
        \\    if (Owner.check(.{})) return 1;
        \\    return if (Owner.check(.{ .choice = .{ .second = null } })) 42 else 2;
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = caller },
        .{ .path = "data.zig", .bytes = "pub const Small = struct { x: u8 }; pub const Large = struct { x: u64 };" },
    }, "start", 42);
}

test "a sibling record with imported fields supplies a declaration literal call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller =
        \\const data = @import("data.zig");
        \\const Owner = struct {
        \\    const Box = struct {
        \\        value: data.Item,
        \\        fn init(n: u8) Box { return .{ .value = .{ .n = n } }; }
        \\    };
        \\    fn read(n: u8) u8 {
        \\        const box: Box = .init(n);
        \\        return box.value.n;
        \\    }
        \\};
        \\export fn start() u8 { return Owner.read(42); }
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = caller },
        .{ .path = "data.zig", .bytes = "pub const Item = struct { n: u8 };" },
    }, "start", 42);
}

test "file factory aliases distinguish imported records with identical layouts" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller =
        \\const lib = @import("lib.zig");
        \\const A = Make(lib.types.First);
        \\const B = Make(lib.types.Second);
        \\fn Make(comptime T: type) type {
        \\    return struct {
        \\        const width = T.count;
        \\        fn read() u8 { return width; }
        \\    };
        \\}
        \\export fn answer() u8 {
        \\    const buf: [A.width]u8 = undefined;
        \\    return @as(u8, buf.len) + A.read() * 10 + B.read();
        \\}
    ;
    const head = "pub const types = struct { pub const First = @import(\"a.zig\"); pub const Second = ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = caller },
        .{ .path = "lib.zig", .bytes = head ++ "@import(\"b.zig\"); };" },
        .{ .path = "a.zig", .bytes = "x: u8, pub const count = 3;" },
        .{ .path = "b.zig", .bytes = "x: u8, pub const count = 9;" },
    };
    try tests.checkFiles(&s, &files, "answer", 42);
    files[1].bytes = head ++ "@import(\"b.zig\").Missing; };";
    try testing.expectError(error.UnknownFunction, s.beginFiles(&files, "answer"));
    files[1].bytes = head ++ "@import(\"a.zig\"); };";
    try tests.checkFiles(&s, &files, "answer", 36);
    files[2].bytes = "x: u8, pub const count = 5;";
    try tests.checkFiles(&s, &files, "answer", 60);
}

test "a nested factory alias passed to anytype captures its sibling type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Make(comptime T: anytype) type {
        \\    return struct { fn width() u8 { return @sizeOf(T); } };
        \\}
        \\fn read(ns: anytype) u8 { return ns.width(); }
        \\const Outer = struct {
        \\    fn run() u8 { return read(Inner.Box); }
        \\    const Inner = struct {
        \\        const Box = Make(Item);
        \\        const Item = extern struct { x:
    ;
    const tail = " }; }; }; export fn start() u8 { return Outer.run(); }";
    try tests.checkSource(&s, head ++ "u16" ++ tail, "start", 2);
    try tests.checkSource(&s, head ++ "u64" ++ tail, "start", 8);
}

test "factory methods initialize and mutate a captured record with defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Make(comptime Impl: anytype) type {
        \\    return struct {
        \\        fn run(n: u8) u8 {
        \\            var obj: Impl = .{};
        \\            obj.add(n);
        \\            return obj.x;
        \\        }
        \\    };
        \\}
        \\fn read(ns: anytype, n: u8) u8 { return ns.run(n); }
        \\const Outer = struct {
        \\    fn run() u8 { return read(Inner.Box, 5); }
        \\    const Inner = struct {
        \\        const Box = Make(Item);
        \\        const Item = struct {
        \\            fn add(self: *Item, n: u8) void { self.x += n; }
        \\            x: u8 =
    ;
    const tail = " }; }; }; export fn start() u8 { return Outer.run(); }";
    try tests.checkSource(&s, head ++ "12" ++ tail, "start", 17);
    try tests.checkSource(&s, head ++ "24" ++ tail, "start", 29);
}

test "inline iteration reads nested tuple pairs with qualified constant addresses" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Model = struct { id: u8 };
        \\const Catalog = struct {
        \\    const first: Model = .{ .id = 17 };
        \\    const second: Model = .{ .id = 42 };
        \\};
        \\const Lookup = struct {
        \\    model: ?*const Model = null,
        \\    const pairs = .{ .{ "a", &Catalog.first }, .{ "bb", &Catalog.second } };
        \\    fn set(self: *Lookup, n: usize) void {
        \\        inline for (pairs) |pair| {
        \\            if (pair[0].len == n) self.model = pair[1];
        \\        }
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var lookup: Lookup = .{};
        \\    lookup.set(3);
        \\    if (lookup.model != null) return 1;
        \\    lookup.set(1);
        \\    if (lookup.model != &Catalog.first) return 2;
        \\    lookup.set(2);
        \\    return lookup.model.?.id;
        \\}
    , "start", 42);
}

test "nested record array length follows enclosing constant edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Shelf = struct { const capacity = ";
    const tail =
        \\; const Row = extern struct { cells: [capacity]u8 };
        \\    fn width() u8 { return measure(Row); }
        \\};
        \\fn measure(comptime T: anytype) u8 { return @sizeOf(T); }
        \\export fn start() u8 { return Shelf.width(); }
    ;
    try tests.checkSource(&s, head ++ "7" ++ tail, "start", 7);
    try tests.checkSource(&s, head ++ "11" ++ tail, "start", 11);
}

test "reflect a constructor through a record type parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Point = struct {
        \\    x: u8,
        \\    pub fn init(x: u8) Point { return .{ .x = x }; }
        \\};
        \\fn count(comptime T: anytype) u8 {
        \\    const info = @typeInfo(@TypeOf(T.init)).@"fn";
        \\    return info.param_types.len;
        \\}
        \\export fn start() u8 { return count(Point); }
    , "start", 1);
}

test "a named record literal projects fields from another namespace constant" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct {
        \\    n: u8,
        \\    const first = Item{ .n = 7 };
        \\    const second = Item{ .n = 35 };
        \\};
        \\const Catalog = struct {
        \\    a: Item, b: Item,
        \\    const defaults = Catalog{ .a = Item.first, .b = Item.second };
        \\    fn difference() u8 { return read(View.defaults.a) - read(View.defaults.b); }
        \\};
        \\const View = struct {
        \\    a: Item, b: Item,
        \\    const defaults = View{ .a = Catalog.defaults.b, .b = Catalog.defaults.a };
        \\};
        \\fn read(x: Item) u8 { return x.n; }
        \\export fn start() u8 { return Catalog.difference(); }
    , "start", 28);
}

test "methods read record constants through imported type aliases across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller =
        \\const Counter = struct {
        \\    const T = @import("units.zig").Unit;
        \\    fn next(comptime delta: u8) u8 {
        \\        var value = T.one;
        \\        value.n[0] += delta;
        \\        return value.n[0];
        \\    }
        \\};
        \\export fn start() u8 { return Counter.next(1); }
    ;
    const head = "pub const Unit = struct { n: [2]u8, pub const one = Unit{ .n = .{ ";
    inline for (.{ .{ "1", 2 }, .{ "41", 42 } }) |edit| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = caller },
            .{ .path = "units.zig", .bytes = head ++ edit[0] ++ ", 7 } }; };" },
        }, "start", edit[1]);
    }
}

test "a sibling record literal receives a method across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ .{ "49", 42 }, .{ "21", 14 } }) |edit| {
        try tests.checkSource(&s,
            \\const Score = struct {
            \\    points: u8,
            \\    const initial = Score{ .points =
        ++ edit[0] ++
            \\    };
            \\    fn sub(self: Score, other: Score) Score { return .{ .points = self.points - other.points }; }
            \\    fn remaining(a: Score) Score { return initial.sub(a); }
            \\};
            \\export fn start() u8 { return Score.remaining(.{ .points = 7 }).points; }
        , "start", edit[1]);
    }
}

test "a member literal receives methods after an imported field constant changes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller =
        \\const Counter = struct {
        \\    const T = @import("units.zig").Unit;
        \\    x: T,
        \\    pub const initial = Counter{ .x = T.one };
        \\    fn next(self: Counter) u8 { return self.x.n[0] + 1; }
        \\};
        \\export fn start() u8 { return Counter.initial.next(); }
    ;
    const head = "pub const Unit = struct { n: [2]u8, pub const one = Unit{ .n = .{ ";
    inline for (.{ .{ "41", 42 }, .{ "10", 11 } }) |edit| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = caller },
            .{ .path = "units.zig", .bytes = head ++ edit[0] ++ ", 7 } }; };" },
        }, "start", edit[1]);
    }
}

test "nested methods read lexical constants across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Outer = struct { const factor = ";
    const method = "; const Inner = struct { fn scale(x: u8) u8 { return x *% ";
    const end =
        \\; } }; };
        \\export fn start() u8 { return Outer.Inner.scale(7); }
    ;
    const tail = method ++ "factor" ++ end;
    try tests.checkSource(&s, head ++ "3" ++ tail, "start", 21);
    const alias = head ++ "@This().base; const base = ";
    try tests.checkSource(&s, alias ++ "5" ++ tail, "start", 35);
    try tests.checkSource(&s, alias ++ "6" ++ tail, "start", 42);
    // Move the unchanged method between siblings with the same member names.
    const before = "const Before = struct { const factor = 2; const Inner = struct {}; };";
    const after = "const After = struct { const factor = 8; const Inner = struct {}; };";
    try tests.checkSource(&s, before ++ head ++ "4" ++ tail ++ after, "start", 28);
    try tests.checkSource(&s, after ++ head ++ "3" ++ tail ++ before, "start", 21);
    try testing.expectError(error.Lowering, s.begin("const factor = 9; " ++ head ++ "3" ++ tail, "start"));
    try testing.expectEqualStrings("ambiguous reference", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.MissingMember, s.begin(head ++ "3" ++ method ++ "@This().factor" ++ end, "start"));
    try tests.checkSource(&s, head ++ "3" ++ tail, "start", 21);
}

const catalog = "pub const formats = struct { pub const fixed = struct { pub const Row = @import(\"rows.zig\").Small; }; };";

fn rowSource(comptime skip: u8) [:0]const u8 {
    return std.fmt.comptimePrint(
        \\pub const Small = Make(7);
        \\fn Make(comptime n: usize) type {{
        \\    return struct {{
        \\        pub const width = 2;
        \\        pub const skip = {d};
        \\        pub fn value() u8 {{ return n; }}
        \\    }};
        \\}}
    , .{skip});
}

test "builtin membership distinguishes public declarations from fields and missing names" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const b = @import(\"builtin\"); const x = b";
    const tail =
        \\; export fn start() usize {
        \\    if (!@hasDecl(b, "link_libcpp") or @hasField(b, "mode")) return 2;
        \\    if (@hasDecl(b, "std") or @hasDecl(b, "test_functions")) return 3;
        \\    return @sizeOf(@TypeOf(x));
        \\}
    ;
    try tests.checkSource(&s, head ++ ".is_test" ++ tail, "start", 1);
    try testing.expectError(error.MissingMember, s.begin(head ++ ".unknown" ++ tail, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqual(head.len + 1, d.location.column);
    try testing.expectEqualStrings("root source file struct 'builtin' has no member named 'unknown'", d.reason.lowering);
    try testing.expectEqualStrings("struct declared here", d.notes[0].message);
}

test "a sibling factory alias selects a specialized method across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Make = @import("lib.zig").Make;
        \\const Outer = struct {
        \\    fn read() u8 { return Inner.value(); }
        \\    const Inner = Make(
    ;
    const tail = "); }; export fn start() u8 { return Outer.read(); }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "7" ++ tail },
        .{ .path = "lib.zig", .bytes = "pub fn Make(comptime n: u8) type { return struct { pub fn value() u8 { return n; } }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 7);
    files[0].bytes = head ++ "31" ++ tail;
    try tests.checkFiles(&s, &files, "start", 31);
    const record =
        \\const Make = @import("lib.zig").Make;
        \\const Outer = struct {
        \\    item: Inner,
        \\    fn init() Outer { return .{ .item = Inner.init() }; }
        \\    const Inner = Make(
    ;
    const end = "); }; export fn start() u8 { return Outer.init().item.value; }";
    files[0].bytes = record ++ "void" ++ end;
    files[1].bytes =
        \\pub fn Make(comptime T: type) type { return Table([]const u8, T, limit); }
        \\const limit = 17;
        \\fn Table(comptime K: type, comptime V: type, comptime n: u8) type {
        \\    return struct {
        \\        value: u8,
        \\        pub fn init() @This() { return .{ .value = @sizeOf(K) + @sizeOf(V) + n }; }
        \\    };
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 33);
    files[0].bytes = record ++ "u32" ++ end;
    try tests.checkFiles(&s, &files, "start", 37);
    const nested =
        \\const Context = struct { code: u8 };
        \\pub fn Make(comptime T: type) type { return Table([]const u8, T, Context, count); }
        \\fn Table(comptime K: type, comptime V: type, comptime C: type, comptime n: u8) type {
        \\    return struct {
        \\        const Entry = Storage(V, K, C, n);
        \\        item: Entry,
        \\        ctx: C,
        \\        value: u8,
        \\        pub fn init() @This() { return .{ .item = .{ .data = 5 }, .ctx = .{ .code = 2 }, .value = Entry.width() }; }
        \\    };
        \\}
        \\fn Storage(comptime A: type, comptime B: type, comptime C: type, comptime limit: u8) type {
        \\    if (limit == 0) @compileError("zero");
        \\    return struct {
        \\        data: A,
        \\        fn width() u8 { return 2 * @sizeOf(A) + @sizeOf(B) + @sizeOf(C) + limit; }
        \\    };
        \\}
        \\const count =
    ;
    files[1].bytes = nested ++ "13;";
    try tests.checkFiles(&s, &files, "start", 38);
    files[1].bytes = nested ++ "0;";
    try testing.expectError(error.ComptimeError, s.beginFiles(&files, "start"));
    files[1].bytes = nested ++ "15;";
    files[0].bytes = record ++ "u16" ++ end;
    try tests.checkFiles(&s, &files, "start", 36);
}

test "a method returns a scalar projected through a sibling factory alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Make = @import("lib.zig").Make;
        \\const Outer = struct {
        \\    const Inner = Make(u16);
        \\    fn count() Inner.Size { return 301; }
        \\};
        \\export fn start() u8 { return @truncate(Outer.count()); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Make(comptime T: type) type {
        \\    return struct {
        \\        const Base = Storage(u8, T);
        \\        pub const Size = Base.Size;
        \\    };
        \\}
        \\fn Storage(comptime K: type, comptime V: type) type {
        \\    return struct { pub const Key = K; pub const Size = V; };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 45);
}

test "a factory method returns a generated iterator projected from a specialized field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Storage(comptime K: type, comptime V: type) type {
        \\    return struct {
        \\        n: u8,
        \\        const Meta = packed struct { tag: u7, used: bool };
        \\        const Keys = Iterator(K);
        \\        const Values = Iterator(V);
        \\        fn Iterator(comptime T: type) type {
        \\            return struct { metadata: [*]const Meta, width: u8, first: T };
        \\        }
        \\        fn keys(self: @This()) Keys { return .{ .metadata = undefined, .width = @sizeOf(K), .first = self.n }; }
        \\    };
        \\}
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Inner = Storage(T, u8);
        \\        const Keys = Inner.Keys;
        \\        inner: Inner,
        \\        fn keys(self: @This()) Keys { return self.inner.keys(); }
        \\    };
        \\}
        \\const Outer = struct {
        \\    table: Map,
        \\    fn init() Outer { return .{ .table = .{ .inner = .{ .n = 17 } } }; }
        \\    const Map = Table(
    ;
    const end = "); }; export fn start() u8 { const it = Outer.init().table.keys(); return @intCast(it.first + it.width); }";
    try tests.checkSource(&s, source ++ "u32" ++ end, "start", 21);
    try tests.checkSource(&s, source ++ "u16" ++ end, "start", 19);
}

test "zero argument sibling aliases distinguish factories and constructed receivers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8, fn read(self: Item) u8 { return self.n; } };
        \\fn make() Item { return .{ .n = 19 }; }
        \\const Outer = struct { const item = make(); fn get() u8 { return item.read(); } };
        \\export fn start() u8 { return Outer.get(); }
    , "start", 19);
    try tests.checkSource(&s,
        \\fn make() type {
        \\    if (@sizeOf(u8) != 1) @compileError("unexpected size");
        \\    return struct { fn read() u8 { return 23; } };
        \\}
        \\const Outer = struct { const Item = make(); fn get() u8 { return Item.read(); } };
        \\export fn start() u8 { return Outer.get(); }
    , "start", 23);
}

test "nested imported factory alias retains the method selector" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const Row = @import(\"catalog.zig\").formats.fixed.Row; export fn start() u8 { return Row.value(); }" },
        .{ .path = "catalog.zig", .bytes = catalog },
        .{ .path = "rows.zig", .bytes = rowSource(2) },
    };
    try tests.checkFiles(&s, &files, "start", 7);
    files[1].bytes =
        \\fn check() void { @compileError("bad"); }
        \\pub const formats = struct { pub const fixed = struct {
        \\    pub const Row = blk: { check(); break :blk @import("rows.zig").Small; };
        \\}; };
    ;
    try testing.expectError(error.ExpectedNamespace, s.beginFiles(&files, "start"));
    files[1].bytes = catalog;
    files[2].bytes = "const Small = struct {};";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
}

test "nested imported factory alias supplies a field slice bound" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Row = @import("catalog.zig").formats.fixed.Row;
        \\const Buffer = @This();
        \\const Data = [2 * Row.width]u8;
        \\data: Data,
        \\fn read(self: *Buffer) u8 {
        \\    const tail = self.data[Row.skip..];
        \\    return tail[0];
        \\}
        \\export fn start() u8 { var b: Buffer = .{ .data = .{ 3, 5, 8, 13 } }; return read(&b); }
        },
        .{ .path = "catalog.zig", .bytes = catalog },
        .{ .path = "rows.zig", .bytes = rowSource(2) },
    };
    try tests.checkFiles(&s, &files, "start", 8);
    files[2].bytes = rowSource(3);
    try tests.checkFiles(&s, &files, "start", 13);
    files[2].bytes = rowSource(5);
    try testing.expectError(error.IndexOutOfBounds, s.beginFiles(&files, "start"));
}

test "nested imported factory computes a scalar with a checked array argument" {
    const source =
        \\const Pair = [2]u16;
        \\fn Make(comptime pair: Pair, bits: comptime_int) type {
        \\    return struct {
        \\        pub const width = bits / 8;
        \\        pub const origin = pair;
        \\    };
        \\}
        \\
    ;
    const call = "pub const Small = Make(seed, 72);";
    const seed = "const seed = Pair{ 3, 500 };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const Row = @import(\"catalog.zig\").formats.fixed.Row; export fn start() u8 { return Row.width; }" },
        .{ .path = "catalog.zig", .bytes = catalog },
        .{ .path = "rows.zig", .bytes = source ++ seed ++ call },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 9);
    files[2].bytes = source ++ "const seed = Pair{ 4, 501 };" ++ call;
    try tests.checkFiles(&s, &files, "start", 9);
    try testing.expectEqual(1, s.committed.?.reused);
    files[2].bytes = source ++ "const seed = Pair{ 3 };" ++ call;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[2].bytes = source ++ "const seed = Pair{ 3, 65536 };" ++ call;
    try testing.expectError(error.OutOfRange, s.beginFiles(&files, "start"));
    files[2].bytes = source ++ "const Other = [2]u8; const seed = Other{ 3, 5 };" ++ call;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[2].bytes = source ++ seed ++ "pub const Small = Make(seed, 104);";
    try tests.checkFiles(&s, &files, "start", 13);
    try testing.expectEqual(0, s.committed.?.reused);
    files[2].bytes = source ++ seed ++ call;
    try tests.checkFiles(&s, &files, "start", 9);
}

test "array arguments use the declared length of a file constant" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Row = @import("catalog.zig").formats.fixed.Row;
        \\const pad: [Row.skip]u8 = @splat(9);
        \\fn sum(a: [2]u8, b: [2]u8) u8 { return a[1] + b[0]; }
        \\export fn start() u8 { return sum(.{ 3, 5 }, pad); }
        },
        .{ .path = "catalog.zig", .bytes = catalog },
        .{ .path = "rows.zig", .bytes = rowSource(2) },
    };
    try tests.checkFiles(&s, &files, "start", 14);
    files[2].bytes = rowSource(3);
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a method initializes its sibling record with a borrowed suffix and an imported node" {
    const head =
        \\const Queue = struct {
        \\    const Put = struct { remaining: []const u8, needed: usize, node: @import("list.zig").Node };
        \\    fn put(bytes: []const u8, n: usize) u8 {
        \\        var pending: Put = .{ .remaining = bytes[n..], .needed = n, .node = .{} };
        \\        pending.needed += pending.remaining.len;
        \\        return pending.remaining[0] + @as(u8, @intCast(pending.needed)) + pending.node.tag;
        \\    }
        \\};
        \\export fn start() u8 { return Queue.put("a!c", 1); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head },
        .{ .path = "list.zig", .bytes = "pub const Node = struct { tag: u8 = 6 };" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Node = struct { guard: u64 = 1, tag: u8 = 7 };";
    try tests.checkFiles(&s, &files, "start", 43);
    files[1].bytes = "pub const Node = struct { tag: u8 };";
    try testing.expectError(error.MissingMember, s.beginFiles(&files, "start"));
}

test "type predicates follow switched aliases and distinguish nominal alternatives across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const lib = @import("lib.zig");
        \\const Choice = if (lib.Native == noreturn) Missing else if (lib.Original != lib.Native) Other else Same;
        \\const Missing = struct { pub fn call() u8 { return 7; } };
        \\const Other = struct { pub fn call() u8 { return 19; } };
        \\const Same = struct { pub fn call() u8 { return 42; } };
        \\export fn start() u8 { return Choice.call(); }
    ;
    const lib =
        \\const root = @import("root");
        \\pub const Original = struct {};
        \\pub const Native = if (@hasDecl(root, "custom") and @hasDecl(root.custom, "Context"))
        \\    root.custom.Context
        \\else switch (@import("builtin").target.cpu.arch) {
        \\    .x86_64 => Alias, else => noreturn,
        \\};
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "lib.zig", .bytes = lib ++ "\nconst Alias = Original;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = lib ++ "\nconst Alias: type = noreturn;";
    try tests.checkFiles(&s, &files, "start", 7);
    files[0].bytes = source ++ "\npub const custom = struct { pub const Context = struct {}; };";
    try tests.checkFiles(&s, &files, "start", 19);
    files[1].bytes = "pub const Native = if (Native == u8) u8 else noreturn;";
    try testing.expectError(error.NameTooDeep, s.beginFiles(&files, "start"));
}

test "optional fields use the selected pointer alias's null representation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Handle = if (lib.Native == noreturn) noreturn else *const lib.Native;
        \\const Options = struct { context: ?Handle = null, n: u8 };
        \\fn read(options: Options) u8 { return options.n; }
        \\export fn start() u8 { return read(.{ .n = 31 }) + @offsetOf(Options, "n"); }
        },
        .{ .path = "lib.zig", .bytes = "pub const Native = struct { data: [32]u8 };" },
    };
    try tests.checkFiles(&s, &files, "start", 39);
}

test "size selectors choose imported record aliases across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const records =
        \\const Small = struct { n: u8 = 17 };
        \\const Large = struct { pad: usize = 0, n: u8 = 42 };
        \\pub const Header = switch (
    ;
    const arms = ") { 1...4 => Small, 8 => Large, else => @compileError(\"unknown size\") };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() u8 {
        \\    const h: api.Header = .{};
        \\    return h.n;
        \\}
        },
        .{ .path = "api.zig", .bytes = records ++ "@sizeOf(usize)" ++ arms },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = records ++ "@sizeOf(u16)" ++ arms;
    try tests.checkFiles(&s, &files, "start", 17);
    files[1].bytes = records ++ "@bitSizeOf(u16)) { 2 => Small, else => Large };";
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = records ++ "@sizeOf(usize)) { 8 => Large, 1...4, 4 => Small, else => Large };";
    try testing.expectError(error.DuplicateSwitchValue, s.beginFiles(&files, "start"));
}

test "undefined scalar defaults permit writes and overrides across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api = "pub const Entry = extern struct { id: u32, events: i16, ready: i16 = ";
    const source =
        \\const Entry = @import("api.zig").Entry;
        \\export fn start() i16 {
        \\    var item = Entry{ .id = 1, .events = 16 };
        \\    const other = Entry{ .id = 2, .events = 5, .ready = 9 };
        \\    item.events += 1;
    ;
    const tail = " return item.ready + item.events + other.ready; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source ++ " item.ready = 16;" ++ tail },
        .{ .path = "api.zig", .bytes = api ++ "undefined };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = api ++ "7 };";
    files[0].bytes = source ++ tail;
    try tests.checkFiles(&s, &files, "start", 33);
}

test "an imported config snapshots a null optional record beside a scalar" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() u8 { return api.run(.{ .size = 40 }, 2); }
        },
        .{ .path = "api.zig", .bytes =
        \\const Config = struct {
        \\    size: u8 = 1,
        \\    handle: ?@import("handle.zig") = null,
        \\};
        \\pub fn run(config: Config, comptime extra: u8) u8 { return config.size + extra; }
        },
        .{ .path = "handle.zig", .bytes = "word: usize," },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "word: usize, other: usize,";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a scalar type predicate follows the selected function or void placeholder across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const left = "pub const system = @import(\"left.zig\");";
    const right = "pub const system = @import(\"right.zig\");";
    const present = "pub fn lock() void { @compileError(\"body not demanded\"); }";
    const absent = "pub const lock = {};";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const enabled = @TypeOf(api.system.lock) != void;
        \\const disabled = void == @TypeOf(api.system.lock);
        \\export fn start() u8 {
        \\    if (enabled) return api.system.id;
        \\    if (disabled) return 7;
        \\    return 0;
        \\}
        },
        .{ .path = "api.zig", .bytes = left },
        .{ .path = "left.zig", .bytes = present ++ "pub const id = 31;" },
        .{ .path = "right.zig", .bytes = absent },
    };
    try tests.checkFiles(&s, &files, "start", 31);
    files[1].bytes = right;
    try tests.checkFiles(&s, &files, "start", 7);
    files[3].bytes = present ++ "pub const id = 53;";
    try tests.checkFiles(&s, &files, "start", 53);
    files[1].bytes = left;
    try tests.checkFiles(&s, &files, "start", 31);
    files[2].bytes = absent;
    try tests.checkFiles(&s, &files, "start", 7);
    const alias =
        \\const Impl = struct { extern fn lock() void; };
        \\pub const id = 42;
        \\pub const lock = switch (@import("builtin").os.tag) {
        \\    .linux =>
    ;
    files[2].bytes = alias ++ " Impl.lock, else => {}, };";
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = alias ++ " {}, else => Impl.lock, };";
    try tests.checkFiles(&s, &files, "start", 7);

    files[0].bytes =
        \\const api = @import("api.zig");
        \\export fn start() u8 {
        \\    if (@TypeOf(api.system.lock) != void) return 23;
        \\    if (void == @TypeOf(api.system.lock)) return 7;
        \\    return 0;
        \\}
    ;
    files[2].bytes = alias ++ " Impl.lock, else => {}, };";
    try tests.checkFiles(&s, &files, "start", 23);
    files[2].bytes = alias ++ " {}, else => Impl.lock, };";
    try tests.checkFiles(&s, &files, "start", 7);
}

test "guarded breaks select a private extern through a platform alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller =
        \\const api = @import("api.zig");
        \\export fn query(x: u8) u8 { return x + 17; }
        \\export fn start() u8 {
        \\    const f = func: {
        \\        if (@TypeOf(api.first) != void) break :func api.first;
        \\        if (@TypeOf(api.second) != void) break :func api.second;
        \\        if (@TypeOf(api.third) != void) break :func api.third;
        \\        return 0;
        \\    };
        \\    return f(6);
        \\}
    ;
    const api =
        \\const os = @import("builtin").os.tag;
        \\const Impl = struct { extern fn query(u8) u8; };
        \\pub const first = switch (os) { .windows => Impl.query, else => {} };
        \\pub const second = switch (os) { .linux => Impl.query, else => {} };
        \\pub const third = switch (os) { .macos => Impl.query, else => {} };
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = caller }, .{ .path = "api.zig", .bytes = api } }, "start", 23);
}

test "an imported platform switch supplies the layout of a mutable extern record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const os = @import("builtin").os.tag;
        \\pub const Attr = switch (os) {
        \\    .linux, .emscripten => extern struct { data: [
    ;
    const tail = "]u8, word: c_long }, else => void };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Impl = struct {
        \\    const api = lib.api;
        \\    fn run() usize {
        \\        var attr: api.Attr = undefined;
        \\        attr.word = 11;
        \\        return @intFromPtr(&attr.word) - @intFromPtr(&attr) + @as(usize, @intCast(attr.word));
        \\    }
        \\};
        \\export fn start() usize { return Impl.run(); }
        },
        .{ .path = "lib.zig", .bytes = "pub const api = @import(\"api.zig\");" },
        .{ .path = "api.zig", .bytes = head ++ "17" ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 35);
    files[2].bytes = head ++ "56" ++ tail;
    try tests.checkFiles(&s, &files, "start", 67);
}

test "nested platform namespaces select a fallible result type across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const builtin = @import("builtin");
        \\pub const Op = union(enum) {
        \\    query: Query,
        \\    pub const Query = switch (builtin.os.tag) {
        \\        .windows => noreturn,
    ;
    const tail = "else => struct { pub const Result = i32; }, }; };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn query() error{Failed}!api.Op.Query.Result { return -7; }
        \\export fn start() u8 {
        \\    const value = query() catch return 1;
        \\    if (value != -7) return 2;
        \\    return @sizeOf(@TypeOf(value));
        \\}
        },
        .{ .path = "api.zig", .bytes = head ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 4);
    files[1].bytes = head ++ ".linux => struct { pub const Result = i16; }," ++ tail;
    try tests.checkFiles(&s, &files, "start", 2);
}

test "a type alias selects its namespace before binding the call across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const choice =
        \\const lib = @import("lib.zig");
        \\pub const Choice: type = pick: {
        \\    if (@hasDecl(lib, "Override")) {
        \\        if (@TypeOf(lib.Override) != type) break :pick lib.Legacy;
        \\        break :pick lib.Override;
        \\    }
        \\    break :pick lib.Default;
        \\};
    ;
    const fallback = "pub const Default = struct { pub fn call() u8 { return 29; } };";
    const custom = "pub const Override = struct { pub fn call() u8 { return 53; } };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "export fn start() u8 { return @import(\"api.zig\").Choice.call(); }" },
        .{ .path = "api.zig", .bytes = choice },
        .{ .path = "lib.zig", .bytes = fallback },
    };
    try tests.checkFiles(&s, &files, "start", 29);
    files[2].bytes = fallback ++ custom;
    try tests.checkFiles(&s, &files, "start", 53);
    files[2].bytes = custom;
    try tests.checkFiles(&s, &files, "start", 53);
    try testing.expectEqual(2, s.committed.?.reused);
    files[2].bytes = "pub fn Override() void {} pub const Legacy = struct { pub fn call() u8 { return 61; } };";
    try tests.checkFiles(&s, &files, "start", 61);
    files[2].bytes = custom;
    files[1].bytes = "pub const Choice: u8 = @import(\"lib.zig\").Override;";
    try testing.expectError(error.ExpectedNamespace, s.beginFiles(&files, "start"));
    files[1].bytes =
        \\const Obj = struct { n: u8, pub fn call(self: Obj) u8 { return self.n; } };
        \\const obj = Obj{ .n = 4 };
        \\pub const Choice: type = obj;
    ;
    try testing.expectError(error.ExpectedNamespace, s.beginFiles(&files, "start"));
    files[1].bytes = "pub const Choice: type = @import(\"lib.zig\").Override;";
    try tests.checkFiles(&s, &files, "start", 53);
}

test "a labeled type alias selects the imported factory before specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const lib = @import("lib.zig");
        \\pub const Choice: type = pick: {
        \\    if (@hasDecl(lib, "Override")) break :pick lib.Override;
        \\    break :pick switch (@import("builtin").zig_backend) {
        \\        .stage2_powerpc => lib.Other,
        \\        else => lib.Make(
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "export fn start() u8 { return @import(\"api.zig\").Choice.call(); }" },
        .{ .path = "api.zig", .bytes = source ++ "7), }; };" },
        .{ .path = "lib.zig", .bytes = "pub fn Make(comptime k: u8) type { return struct { pub fn call() u8 { return k + 8; } }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 15);
    files[1].bytes = source ++ "23), }; };";
    try tests.checkFiles(&s, &files, "start", 31);
}

test "an imported array element alias follows the selected factory across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\pub const State = Wide.Bitsliced;
        \\fn Batch(comptime n: usize) type {
        \\    return struct {
        \\        const Word = @Int(.unsigned, 32 * n);
        \\        pub const Bitsliced = [4]Word;
        \\    };
        \\}
        \\const Wide = if (wide) Batch(2) else Batch(1);
        \\const wide =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const T = [3]lib.State;
        \\    return @sizeOf(T);
        \\}
        },
        .{ .path = "lib.zig", .bytes = source ++ "true;" },
    };
    try tests.checkFiles(&s, &files, "start", 96);
    files[1].bytes = source ++ "false;";
    try tests.checkFiles(&s, &files, "start", 48);
}

test "factory aliases keep callback identity across body edits and rebinding" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const choices =
        \\const lib = @import("lib.zig");
        \\const ops = @import("ops.zig");
        \\pub const A: type = lib.Wrap(ops.first);
        \\pub const B: type = lib.Wrap(
    ;
    const first = "pub fn first(x: u8) u8 { return x + 3; }";
    const second = "pub fn second(x: u8) u8 { return x + 11; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() u8 { return 2 * api.A.call(1) + api.B.call(2) + 3 * api.A.run(4) + 4 * api.B.run(8); }
        },
        .{ .path = "api.zig", .bytes = choices ++ "ops.second);" },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Wrap(comptime f: fn (u8) u8) type {
        \\    return struct {
        \\        pub const call = f;
        \\        pub fn run(x: u8) u8 { return f(x); }
        \\    };
        \\}
        },
        .{ .path = "ops.zig", .bytes = first ++ second },
        .{ .path = "other.zig", .bytes = "pub fn first(x: u8) u8 { return x + 9; }" },
    };
    try tests.checkFiles(&s, &files, "start", 118);
    files[3].bytes = first ++ "pub fn second(x: u8) u8 { return x + 17; }";
    try tests.checkFiles(&s, &files, "start", 148);
    try testing.expectEqual(4, s.committed.?.reused);
    files[1].bytes = choices ++ "ops.first);";
    try tests.checkFiles(&s, &files, "start", 78);
    files[1].bytes = choices ++ "@import(\"other.zig\").first);";
    try tests.checkFiles(&s, &files, "start", 108);
    files[1].bytes = choices ++ "ops.second);";
    files[3].bytes = first ++ "pub fn second(x: i8) u8 { return @intCast(x); }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[3].bytes = second ++ first;
    try tests.checkFiles(&s, &files, "start", 118);
}

test "nested record parameters preserve padded integers and their file defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const net = @import("net.zig");
        \\fn next(options: net.Address.Options) u32 { return options.limit +% 1; }
        \\export fn start() u8 {
        \\    if (next(.{}) != 129) return 1;
        \\    if (next(.{ .limit = 0x7fffffff }) != 0) return 2;
        \\    return 0;
        \\}
        },
        .{ .path = "net.zig", .bytes =
        \\const default_limit = 128;
        \\pub const Address = struct {
        \\    pub const Options = struct { limit: u31 = default_limit };
        \\};
        },
    }, "start", 0);
}

test "an imported record parameter replays the call across body edits but not field moves" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const score = "const m = @import(\"model.zig\"); pub fn score(r: m.Row) u64 { return r.key + r.value * ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const m = @import("model.zig");
        \\const ops = @import("ops.zig");
        \\export fn start() u64 {
        \\    const r: m.Row = .{ .key = 5, .value = 11 };
        \\    return ops.score(r);
        \\}
        },
        .{ .path = "ops.zig", .bytes = score ++ "2; }" },
        .{ .path = "model.zig", .bytes = "pub const Row = struct { key: u64, value: u64 };" },
    };
    try tests.checkFiles(&s, &files, "start", 27);
    files[1].bytes = score ++ "3; }";
    try tests.checkFiles(&s, &files, "start", 38);
    try testing.expectEqual(1, s.committed.?.reused);
    // Only the callee's parameter changes. An identical layout in another
    // namespace must still fail before the next successful revision.
    files[1].bytes =
        \\const Row = struct { key: u64, value: u64 };
        \\pub fn score(r: Row) u64 { return r.key + r.value * 3; }
    ;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = score ++ "3; }";
    files[2].bytes = "pub const Row = struct { value: u64, key: u64 };";
    try tests.checkFiles(&s, &files, "start", 38);
    try testing.expectEqual(0, s.committed.?.reused);
}

test "factory method returns a borrowed element at the captured stride" {
    const head =
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Slice = []T;
        \\        items: Slice,
        \\        fn init(buf: Slice) Self { return .{ .items = buf }; }
        \\        fn last(self: *Self)
    ;
    const tail =
        \\        fn put(self: *Self, value: T) void {
        \\            self.last().* = value;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 3, 5, 7 };
        \\    var b = [_]u32{ 11, 13 };
        \\    var x = List(u8).init(&a);
        \\    var y = List(u32).init(&b);
        \\    x.put(23);
        \\    y.put(70001);
        \\    if (b[0] != 11 or b[1] != 70001) return 0;
        \\    if (x.last().* != 23) return 0;
        \\    return a[0] + a[1] + a[2];
        \\}
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const body = " { return &self.items[self.items.len - 1]; }";
    try tests.checkSource(&s, head ++ " *T" ++ body ++ tail, "start", 31);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " *const T" ++ body ++ tail, "start"));
    s.gpa.free(try s.compile(head ++
        \\ *T {
        \\            var buf = [_]T{ self.items[0] };
        \\            var tmp = Self.init(&buf);
        \\            return tmp.first();
        \\        }
        \\        fn first(self: *Self) *T { return &self.items[0]; }
    ++ tail, "start"));
}

test "fallible factory pointers preserve stride and borrows through forwarding and try" {
    const head =
        \\const Allocator = struct { const Error = error{OutOfMemory}; };
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Slice = []T;
        \\        items: Slice,
        \\        fn init(buf: Slice) Self { return .{ .items = buf }; }
        \\        fn last(self: *Self) *T { return &self.items[self.items.len - 1]; }
        \\        fn get(self: *Self, fail: bool) Allocator.Error!*T {
        \\            if (fail) return error.OutOfMemory;
        \\            return self.last();
        \\        }
        \\        fn forward(self: *Self, fail: bool) Allocator.Error!*T {
    ;
    const tail =
        \\        }
        \\        fn put(self: *Self, fail: bool, value: T) Allocator.Error!void {
        \\            const p = try self.forward(fail);
        \\            p.* = value;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 3, 5, 7 };
        \\    var b = [_]u32{ 11, 13 };
        \\    var x = List(u8).init(&a);
        \\    var y = List(u32).init(&b);
        \\    x.put(false, 23) catch return 1;
        \\    y.put(false, 70001) catch return 2;
        \\    if (b[0] != 11 or b[1] != 70001) return 3;
        \\    if (a[0] != 3 or a[1] != 5 or a[2] != 23) return 4;
        \\    y.put(true, 42) catch return if (b[1] == 70001) 0 else 5;
        \\    return 6;
        \\}
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s, head ++ "return self.get(fail);" ++ tail, "start", 0);
    try tests.checkSource(&s, head ++ "return try self.get(fail);" ++ tail, "start", 0);
    // The pointers into buf expire on return, including through try.
    s.gpa.free(try s.compile(head ++ "var buf = [_]T{ self.items[0] }; if (fail) return error.OutOfMemory; return &buf[0];" ++ tail, "start"));
    const local = head ++ "var buf = [_]T{ self.items[0] }; var tmp = Self.init(&buf);";
    s.gpa.free(try s.compile(local ++ "return tmp.get(fail);" ++ tail, "start"));
    s.gpa.free(try s.compile(local ++ "const p = try tmp.get(fail); return p;" ++ tail, "start"));
}

test "fallible factory slices preserve the captured element and error path" {
    const source =
        \\const Pool = struct { const Error = error{Full}; };
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Slice = []T;
        \\        items: Slice,
        \\        fn init(buf: Slice) Self { return .{ .items = buf }; }
        \\        fn tail(self: *Self, index: usize) Pool.Error![]T {
        \\            if (index >= self.items.len) return error.Full;
        \\            return self.items[index..];
        \\        }
        \\        fn put(self: *Self, index: usize, value: T) Pool.Error!void {
        \\            const rest = try self.tail(index);
        \\            rest[0] = value;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 3, 5, 7 };
        \\    var b = [_]u32{ 11, 13 };
        \\    var x = List(u8).init(&a);
        \\    var y = List(u32).init(&b);
        \\    x.put(2, 23) catch return 1;
        \\    y.put(1, 70001) catch return 2;
        \\    if (a[0] != 3 or a[1] != 5 or a[2] != 23) return 3;
        \\    if (b[0] != 11 or b[1] != 70001) return 4;
        \\    y.put(2, 42) catch return 0;
        \\    return 5;
        \\}
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 0);
}

test "fallible slice transfer snapshots the descriptor before resetting the receiver" {
    const head =
        \\const Pool = struct { const Failure = error{Busy}; };
        \\fn Bag(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const View = []T;
        \\        items: View,
        \\        capacity: usize,
        \\        const vacant: Self = .{ .items = &.{}, .capacity = 0 };
        \\        fn init(buf: View) Self { return .{ .items = buf, .capacity = buf.len }; }
        \\        fn take(self: *Self, fail: bool) Pool.Failure!View {
        \\            if (fail) return error.Busy;
        \\            const old = self.items;
        \\            self.* = .vacant;
        \\            return old;
        \\        }
        \\        fn forward(self: *Self, fail: bool) Pool.Failure![]T {
    ;
    const tail =
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var x: Bag(u8) = .vacant;
        \\    const empty = x.take(false) catch return 1;
        \\    if (empty.len != 0) return 2;
        \\    var b = [_]u32{ 11, 13 };
        \\    var y = Bag(u32).init(&b);
        \\    const v = y.forward(false) catch return 3;
        \\    if (v.len != 2 or y.items.len != 0 or y.capacity != 0) return 4;
        \\    v[1] = 70001;
        \\    if (b[0] != 11 or b[1] != 70001) return 5;
        \\    const unexpected = y.forward(true) catch return 0;
        \\    return @intCast(unexpected.len + 6);
        \\}
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s, head ++ "return try self.take(fail);" ++ tail, "start", 0);
    const local = head ++ "var buf = [_]T{ self.items[0] }; var tmp = Self.init(&buf);";
    s.gpa.free(try s.compile(local ++ "return tmp.take(fail);" ++ tail, "start"));
    s.gpa.free(try s.compile(local ++ "return try tmp.take(fail);" ++ tail, "start"));
}

test "optional enum factory arguments distinguish aliases and direct method calls" {
    const source =
        \\const Mode = enum { a, b };
        \\fn Make(comptime mode: ?Mode) type {
        \\    return struct {
        \\        pub fn score() u8 {
        \\            if (mode) |m| { if (m == .a) return 5; return 11; }
        \\            return 2;
        \\        }
        \\    };
        \\}
        \\const A = Make(null);
        \\const B = Make(.a);
        \\export fn start() u8 { return A.score() + B.score() + Make(.b).score() * 6; }
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 73);
}

test "forwarded factories keep the defining file and rebind imported field defaults" {
    const caller =
        \\fn Wrap(comptime T: type) type { return @import("core.zig").Make(T, null); }
        \\export fn start() usize {
        \\    var a: [7]u8 = undefined;
        \\    var b: [3]u32 = undefined;
        \\    const x = Wrap(u8).init(&a);
        \\    const y = Wrap(u32).init(&b);
        \\    return x.score() * 10 + y.score();
        \\}
    ;
    const core =
        \\const Mode = enum { other };
        \\const aux = @import("aux.zig");
        \\pub fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    if (mode) |m| { if (m == .other) return Make(T, null); }
        \\    return struct {
        \\        const Self = @This();
        \\        const Slice = if (mode) |m| ([]align(@backingInt(m) + 1) T) else []T;
        \\        items: Slice, capacity: usize, meta: aux.Meta,
        \\        pub fn init(buf: Slice) Self {
        \\            return .{ .items = buf[0..0], .capacity = buf.len, .meta = .{} };
        \\        }
        \\        pub fn score(self: Self) usize {
        \\            if (self.meta.state == .other) return self.items.len;
        \\            return self.capacity + @sizeOf(T);
        \\        }
        \\    };
        \\}
    ;
    const aux =
        \\const enabled = @import("builtin").mode.runtimeSafety();
        \\pub const Meta = struct {
        \\    const State = if (enabled) enum(usize) { ready, other } else enum { disabled };
        \\    state: State = if (enabled)
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for ([_]bool{ true, false, true }) |ready| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = caller },
            .{ .path = "core.zig", .bytes = core },
            .{ .path = "aux.zig", .bytes = if (ready) aux ++ " .ready else .disabled, };" else aux ++ " .other else .disabled, };" },
        }, "start", if (ready) 87 else 0);
    }
}

test "local factory aliases specialize by options and rebind captured callbacks" {
    const caller =
        \\const chosen = @import("ops.zig").selected;
        \\fn Make(comptime op: anytype, comptime opts: struct { delta: u8 = 2 }) type {
        \\    return struct {
        \\        fn apply(x: u8) u8 { return op(x) + opts.delta; }
        \\    };
        \\}
        \\export fn answer() u8 {
        \\    const A = Make(chosen, .{});
        \\    const Alias = A;
        \\    const B = Make(chosen, .{ .delta = 5 });
        \\    return Alias.apply(10) + B.apply(7);
        \\}
    ;
    const twice = "pub const selected = twice; fn twice(x: u8) u8 { return x * 2; }";
    const plus = "pub const selected = plus; fn plus(x: u8) u8 { return x + ";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ twice, 41, 0 },
        .{ plus ++ "3; }", 30, 0 },
        .{ plus ++ "5; }", 34, 2 },
        .{ "const unrelated = 1; " ++ plus ++ "5; }", 34, 3 },
    }) |edit| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = caller },
            .{ .path = "ops.zig", .bytes = edit[0] },
        }, "answer", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }

    // The method changes without changing either specialization's key.
    // Only the callback can keep its code.
    const pos = comptime std.mem.find(u8, caller, "+ opts.delta").?;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = caller[0..pos] ++ "-" ++ caller[pos + 1 ..] },
        .{ .path = "ops.zig", .bytes = "const unrelated = 1; " ++ plus ++ "5; }" },
    }, "answer", 20);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "a generic sibling calls a captured operation at comptime and runtime" {
    const source =
        \\fn Make(comptime op: anytype) type {
        \\    return struct {
        \\        fn run() u8 { return pair(u8, 9, 4); }
        \\        fn pair(comptime T: type, comptime x: T, y: T) T {
        \\            const a = comptime op(T, x, x);
        \\            return a + op(T, x, y);
        \\        }
        \\    };
        \\}
        \\inline fn add(comptime T: type, a: T, b: T) T { return a + b; }
        \\export fn answer() u8 { const A = Make(add); return A.run(); }
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkFiles(&s, &.{.{ .path = "root.zig", .bytes = source }}, "answer", 31);
}

test "factory receivers follow their constructor through re-exports and capture edits" {
    const caller =
        \\const api = @import("api.zig");
        \\export fn answer() u8 {
        \\    var a = api.A.init();
        \\    var b = api.B.init();
        \\    b.update();
        \\    a.update();
        \\    b.update();
        \\    if (b.final() != 25) return 0;
        \\    return a.final();
        \\}
    ;
    const lib =
        \\fn Make(comptime T: type, comptime step: T) type {
        \\    return struct {
        \\        const Self = @This();
        \\        value: T,
        \\        pub fn init() Self { return Self{ .value = 10 }; }
        \\        pub fn update(self: *Self) void { self.value +%= step; }
        \\        pub fn final(self: *Self) T { return self.value +% step; }
        \\    };
        \\}
        \\pub const A = Make(u8, 3);
        \\pub const C = Make(u8, 7);
        \\pub const B = Make(
    ;
    const api = "pub const B = @import(\"lib.zig\").B; pub const A = @import(\"lib.zig\").";
    const pos = comptime std.mem.find(u8, lib, "pub fn update").?;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for ([_]struct { [:0]const u8, [:0]const u8, error{PrivateFunction}!u8, usize }{
        .{ api ++ "A;", lib ++ "u8, 5);", 16, 0 },
        .{ api ++ "C;", lib ++ "u8, 5);", 24, 4 },
        .{ api ++ "C;", lib ++ "u64, 5);", 24, 3 },
        .{ api ++ "C;", lib[0..pos] ++ lib[pos + 4 ..] ++ "u64, 5);", error.PrivateFunction, 0 },
        .{ api ++ "C;", "const extra = 1;\n" ++ lib ++ "u64, 5);", 24, 7 },
    }) |edit| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = caller },
            .{ .path = "api.zig", .bytes = edit[0] },
            .{ .path = "lib.zig", .bytes = edit[1] },
        };
        const expected = edit[2] catch |err| {
            try testing.expectError(err, s.beginFiles(&files, "answer"));
            continue;
        };
        try tests.checkFiles(&s, &files, "answer", expected);
        try testing.expectEqual(edit[3], s.committed.?.reused);
    }
}

test "factory methods borrow distinct caller-owned records with specialized field offsets" {
    const source =
        \\fn Make(comptime T: type, comptime seed: T) type {
        \\    return struct {
        \\        const This = @This();
        \\        value: T, count: u8,
        \\        noinline fn init() This { return This{ .value = seed, .count = 0 }; }
        \\        noinline fn append(self: *This, bytes: []const u8) void { self.add(bytes); }
        \\        fn add(self: *This, bytes: []const u8) void {
        \\            for (bytes) |b| {
        \\                self.value +%= b;
        \\                self.count += 1;
        \\            }
        \\        }
        \\        noinline fn read(self: *const This) T { return self.value +% self.count; }
        \\        fn run(bytes: []const u8) T {
        \\            var a = This.init();
        \\            var b = This.init();
        \\            a.append(bytes);
        \\            b.add("A");
        \\            return a.read() +% b.read();
        \\        }
        \\    };
        \\}
        \\const Small = Make(u8, 200);
        \\const Large = Make(u64, 4294967296);
        \\export fn answer() u8 {
        \\    if (Small.run("BC") != 89) return 1;
        \\    if (Large.run("BC") != 8589934793) return 2;
        \\    return 42;
        \\}
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s, source, "answer", 42);
    try tests.checkSource(&s, "const extra = 0;\n" ++ source, "answer", 42);
    try testing.expectEqual(11, s.committed.?.reused);
    const pos = comptime std.mem.find(u8, source, "var a").?;
    try testing.expectError(error.TypeMismatch, s.begin(source[0..pos] ++ "const" ++ source[pos + 3 ..], "answer"));
}

test "static calls rebind factory captures without demanding layout or unused methods" {
    const caller = "export fn answer() u8 { return @import(\"lib.zig\").A.get() + @import(\"lib.zig\").B.get(); }";
    const prefix = "fn Make(comptime T: type, comptime n: T) type { return struct { " ++
        "value: @compileError(\"unused field\"), pub fn dead() void { @compileError(\"unused method\"); } " ++
        "pub fn get() T { return n + ";
    const suffix = "; } }; } pub const B = Make(u8, 4); pub const A = Make(u8, ";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for ([_]struct { [:0]const u8, error{OutOfRange}!u8, usize }{
        .{ prefix ++ "1" ++ suffix ++ "36);", 42, 0 },
        .{ prefix ++ "1" ++ suffix ++ "256);", error.OutOfRange, 0 },
        .{ prefix ++ "1" ++ suffix ++ "36);", 42, 3 },
        .{ prefix ++ "1" ++ suffix ++ "10);", 16, 2 },
        .{ prefix ++ "2" ++ suffix ++ "10);", 18, 1 },
        .{ prefix ++ "2" ++ suffix ++ "10); const unused = Make(u8, 999);", 18, 3 },
    }) |edit| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = caller },
            .{ .path = "lib.zig", .bytes = edit[0] },
        };
        const expected = edit[1] catch |err| {
            try testing.expectError(err, s.beginFiles(&files, "answer"));
            continue;
        };
        try tests.checkFiles(&s, &files, "answer", expected);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
}

test "labeled namespace arms select only the live import across edits" {
    const head = "const builtin = @import(\"builtin\"); const enabled = builtin.cpu.has(.x86, .";
    const tail =
        \\);
        \\const api = if (builtin.cpu.arch == .x86_64 and enabled) pick: {
        \\    break :pick @import("first.zig");
        \\} else if (builtin.cpu.arch == .aarch64 and builtin.cpu.has(.aarch64, .neon)) pick: {
        \\    break :pick @import("missing.zig");
        \\} else pick: {
        \\    break :pick @import("last.zig");
        \\};
        \\pub const run = api.run;
    ;
    const first = head ++ "sse2" ++ tail;
    const last = head ++ "avx" ++ tail;
    const original = "pub fn run() u8 { return 17; }";
    const edited = "pub fn run() u8 { return 31; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]struct { [:0]const u8, [:0]const u8, u8 }{
        .{ last, original, 42 },
        .{ last, edited, 42 },
        .{ first, edited, 31 },
        .{ first, original, 17 },
        .{ last, original, 42 },
    }, 0..) |edit, n| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = "export fn answer() u8 { return @import(\"std\").run(); }" },
            .{ .path = "std:std.zig", .bytes = edit[0] },
            .{ .path = "std:first.zig", .bytes = edit[1] },
            .{ .path = "std:last.zig", .bytes = "pub fn run() u8 { return 42; }" },
        };
        const image = try s.compileFiles(&files, "answer");
        defer s.gpa.free(image);
        if (n == 1) try testing.expectEqual(2, s.committed.?.reused);
        try testing.expectEqual(3, s.committed.?.files.by_path.count());
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try fresh.beginFiles(&files, "answer");
        try tests.checkScalarRevision(&fresh, image, edit[2], if (edit[2] == 42) "std:last.zig:run" else "std:first.zig:run");
    }
}

test "labeled namespace arms cannot discard a statement before the import" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = if (true) pick: {
        \\    check();
        \\    break :pick @import("lib.zig");
        \\} else struct {};
        \\fn check() void { @compileError("must not be ignored"); }
        \\export fn answer() u8 { return api.run(); }
        },
        .{ .path = "lib.zig", .bytes = "pub fn run() u8 { return 17; }" },
    };
    try testing.expectError(error.ExpectedNamespace, s.beginFiles(&files, "answer"));
}

test "target namespace replay follows the selected import across edits and ABI changes" {
    const router =
        \\const b = @import("builtin");
        \\const arch = b.cpu.arch;
        \\const abi = b.abi;
        \\const bits = switch (arch) {
        \\    .x86_64 => switch (abi) {
        \\        .gnux32, .muslx32, .x32 => @import("missing.zig"),
        \\        .gnu => @import("gnu.zig"),
        \\        else => @import("other.zig"),
        \\    },
        \\    else => @compileError("wrong arch"),
        \\};
        \\const api = if (arch.isThumb()) @import("thumb.zig") else bits;
        \\pub const run = api.run;
    ;
    const original = "pub fn run() u8 { return 17; }";
    const edited = "pub fn run() u8 { return 31; }";
    const unrelated = router ++ "\nconst unrelated = 5;";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]struct { std.Target.Abi, [:0]const u8, [:0]const u8, u8, usize }{
        .{ .musl, router, original, 17, 0 },
        .{ .musl, unrelated, original, 17, 2 },
        .{ .musl, unrelated, edited, 31, 1 },
        .{ .gnu, unrelated, edited, 42, 0 },
        .{ .musl, unrelated, edited, 31, 0 },
    }) |edit| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = "export fn answer() u8 { return @import(\"std\").run(); }" },
            .{ .path = "std:std.zig", .bytes = edit[1] },
            .{ .path = "std:gnu.zig", .bytes = "pub fn run() u8 { return 42; }" },
            .{ .path = "std:other.zig", .bytes = edit[2] },
        };
        s.abi = edit[0];
        const image = try s.compileFiles(&files, "answer");
        defer s.gpa.free(image);
        try testing.expectEqual(edit[4], s.committed.?.reused);
        try testing.expectEqual(3, s.committed.?.files.by_path.count());
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        fresh.abi = edit[0];
        try fresh.beginFiles(&files, "answer");
        try tests.checkScalarRevision(&fresh, image, edit[3], if (edit[0] == .gnu) "std:gnu.zig:run" else "std:other.zig:run");
    }
}

test "a target predicate cannot survive replacing its receiver with a user namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller = "export fn answer() u8 { return if (arch.isThumb()) 19 else 3; }";
    try tests.checkSource(&s, "const arch = @import(\"builtin\").cpu.arch;" ++ caller, "answer", 3);
    try tests.checkSource(&s, "const arch = struct { pub fn isThumb() bool { return true; } };" ++ caller, "answer", 19);
}

test "hasDecl uses the selected struct rather than the enclosing switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Box = switch (@import("builtin").cpu.arch) {
        \\    .x86_64 => struct { pub const item = 7; },
        \\    else => struct {},
        \\};
        \\export fn answer() u8 { return if (@hasDecl(Box, "item")) 23 else 5; }
    , "answer", 23);
}

test "taking the address of a function alias resolves the target across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller: Session.Source = .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const left = api.first;
        \\const right = api.forward;
        \\fn read(flag: bool) u8 {
        \\    const f = if (flag) &left else &right;
        \\    return f();
        \\}
        \\export fn start() u8 { return read(true) * 2 + read(false); }
    };
    const api =
        \\pub fn first() u8 { return 13; }
        \\fn second() u8 { return 29; }
        \\pub const forward =
    ;
    inline for (.{ "second;", "first;" }, .{ 55, 39 }) |name, expected| {
        try tests.checkFiles(&s, &.{ caller, .{ .path = "api.zig", .bytes = api ++ name } }, "start", expected);
    }
}

test "sibling calls follow the selected nested namespace across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Outer = struct {
        \\    const Impl = if (enabled) struct {
        \\        fn get() u8 { return 42; }
        \\    } else struct {
        \\        fn get() u8 { return 3; }
        \\    };
        \\    fn run() u8 { return Impl.get(); }
        \\};
        \\export fn start() u8 { return Outer.run(); }
        \\const enabled =
    ;
    try tests.checkSource(&s, source ++ "true;", "start", 42);
    try tests.checkSource(&s, source ++ "false;", "start", 3);
}

test "a file alias calls a private function of an anonymous struct" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller: Session.Source = .{ .path = "root.zig", .bytes = "export fn start() u8 { return @import(\"api.zig\").step(20); }" };
    const api =
        \\const base = 20;
        \\pub const step = struct {
        \\    const extra = 2;
        \\    fn add(x: u8) u8 { return x + extra; }
        \\    fn f(x: u8) u8 { return add(x) + base; }
        \\}.f;
    ;
    try tests.checkFiles(&s, &.{ caller, .{ .path = "api.zig", .bytes = api } }, "start", 42);
    try testing.expectError(error.PrivateFunction, s.beginFiles(&.{ caller, .{ .path = "api.zig", .bytes = api[0..17] ++ api[21..] } }, "start"));
}

test "conditional function aliases reach only the selected anonymous namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller: Session.Source = .{ .path = "root.zig", .bytes = "export fn start() usize { return @import(\"api.zig\").lookup(6); }" };
    const head = "pub const lookup = if (use_local) struct { ";
    const tail =
        \\    fn lookup(x: usize) usize { return step(x); }
        \\    fn step(x: usize) usize { return x * 7; }
        \\}.lookup else fallback;
        \\fn fallback(x: usize) usize { return x + 5; }
        \\const use_local =
    ;
    const bad = "comptime { @compileError(\"selected\"); } ";
    try tests.checkFiles(&s, &.{ caller, .{ .path = "api.zig", .bytes = head ++ bad ++ tail ++ "false;" } }, "start", 11);
    try tests.checkFiles(&s, &.{ caller, .{ .path = "api.zig", .bytes = head ++ tail ++ "true;" } }, "start", 42);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.ComptimeError, s.beginFiles(&.{ caller, .{ .path = "api.zig", .bytes = head ++ bad ++ tail ++ "true;" } }, "start"));
    try tests.checkSource(&s,
        \\const lookup = if (!@import("builtin").link_libc) struct {
        \\    extern fn query(x: usize) usize;
        \\}.query else @compileError("unused");
        \\export fn query(x: usize) usize { return x + 17; }
        \\export fn start() usize { return lookup(6); }
    , "start", 23);
}

test "static calls follow re-exports, private siblings and edits without resolving fields" {
    const caller = "export fn answer() u8 { return @import(\"api.zig\").Hash.mix(6); }";
    const api = "pub const Hash = @import(\"lib.zig\").";
    const first = "pub const A = struct { comptime {} pub fn mix(v: u8) u8 { return step(v); } fn step(v: u8) u8 { return v * ";
    const second = "pub const B = struct { x: @compileError(\"unused field\"), pub fn mix(v: u8) u8 { return v + 5; } };";
    const original = first ++ "7; } };" ++ second;
    const edited = first ++ "4; } };" ++ second;
    const failing = first ++ "4; }\ncomptime { @compileError(\"bad mix\"); } };" ++ second;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]struct { [:0]const u8, [:0]const u8, error{ PrivateFunction, ComptimeError }!u8, usize }{
        .{ api ++ "A;", original, 42, 0 },
        .{ api ++ "A;", edited, 24, 2 },
        .{ api ++ "A;", failing, error.ComptimeError, 0 },
        .{ api ++ "A;", edited, 24, 3 },
        .{ api ++ "A;", "pub const A = struct { fn mix(v: u8) u8 { return v; } };", error.PrivateFunction, 0 },
        .{ api ++ "A;", edited, 24, 3 },
        .{ api ++ "B;", failing, 11, 1 },
    }) |edit| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = caller },
            .{ .path = "api.zig", .bytes = edit[0] },
            .{ .path = "lib.zig", .bytes = edit[1] },
        };
        const expected = edit[2] catch |err| {
            try testing.expectError(err, s.beginFiles(&files, "answer"));
            switch (err) {
                error.PrivateFunction => try testing.expectEqualStrings("mix", s.diagnostic.?.reason.lookup.name),
                error.ComptimeError => {
                    try testing.expectEqualStrings("lib.zig", s.diagnostic.?.file);
                    try testing.expectEqual(2, s.diagnostic.?.location.line);
                    try testing.expectEqualStrings("bad mix", s.diagnostic.?.reason.lowering);
                },
            }
            continue;
        };
        try tests.checkFiles(&s, &files, "answer", expected);
        try testing.expectEqual(null, s.diagnostic);
        try testing.expectEqual(edit[3], s.committed.?.reused);
    }
}

test "local method lookup cannot skip the container's comptime effects" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.ComptimeError, s.begin(
        \\export fn answer() u8 {
        \\    const Local = struct {
        \\        fn run() u8 { return 42; }
        \\        comptime { @compileError("local check"); }
        \\    };
        \\    return Local.run();
        \\}
    , "answer"));
}

test "import equality follows the resolved file across alias edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for ([_][:0]const u8{
        "pub const target = @import(\"a.zig\");",
        "pub const target = @import(\"b.zig\");",
    }, [_]u8{ 19, 3 }) |router, expected| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes =
            \\const chosen = @import("router.zig").target;
            \\export fn answer() u8 {
            \\    if (@import("a.zig") != @import("./a.zig")) return 0;
            \\    return if (chosen == @import("a.zig")) 19 else 3;
            \\}
            },
            .{ .path = "router.zig", .bytes = router },
            .{ .path = "a.zig", .bytes = "" },
            .{ .path = "b.zig", .bytes = "" },
        };
        try tests.checkFiles(&s, &files, "answer", expected);
    }
}

test "file @This compares by namespace identity through rebindings" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller =
        \\const chosen = @import("router.zig").target;
        \\pub const Inner = struct {};
        \\comptime { if (@import("root") != @This()) @compileError("not the root"); }
        \\export fn answer() u8 {
        \\    if (@This() == Inner) return 0;
        \\    return if (@This() == chosen) 19 else 3;
        \\}
    ;
    const here = "pub const target = @import(\"root\");";
    const there = "pub const target = @This();";
    for ([_][:0]const u8{ here, there, here, here }, [_]u8{ 19, 3, 19, 19 }, [_]usize{ 0, 0, 0, 1 }) |router, expected, reused| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = caller },
            .{ .path = "router.zig", .bytes = router },
        };
        try tests.checkFiles(&s, &files, "answer", expected);
        try testing.expectEqual(reused, s.committed.?.reused);
    }
}

test "@hasDecl on a direct import reaches only the selected namespace" {
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\export fn answer() u8 {
        \\    return if (@hasDecl(@import("api.zig"), "Box"))
        \\        if (@hasDecl(@import("api.zig").Box, "pick")) 19 else 3
        \\    else @import("dead.zig").run();
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub const Box = struct { pub fn pick() void { @compileError(\"unused\"); } };" },
        .{ .path = "dead.zig", .bytes = "comptime { @compileError(\"unselected\"); }" },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compileFiles(&files, "answer");
    defer s.gpa.free(image);
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try fresh.beginFiles(&files, "answer");
    try tests.checkScalarRevision(&fresh, image, 19, null);
}

test "file @This aliases resolve members in the declaring file with the lookup site's visibility" {
    const lib =
        \\pub const Self = @This();
        \\const alias = Self;
        \\pub const exposed = alias.hidden;
        \\fn hidden() u8 { return 9; }
        \\pub fn read() u8 { return alias.hidden(); }
    ;
    const caller =
        \\const api = @import("lib.zig").Self;
        \\export fn answer() u8 {
        \\    if (@hasDecl(api, "hidden")) return 1;
        \\    return api.read() + api.exposed();
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = caller },
        .{ .path = "lib.zig", .bytes = lib },
    };
    try tests.checkFiles(&s, &files, "answer", 18);
    files[0].bytes = "export fn answer() u8 { return @import(\"lib.zig\").Self.hidden(); }";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "answer"));
}

test "signature paths distinguish quoted dots from nested declarations across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn first() lib.@"A.B" { return 7; }
        \\fn second() lib.A.B { return 300; }
        \\export fn start() u32 { return @as(u32, first()) + second() - 256; }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const @"A.B" = u8;
        \\pub const A = struct { pub const B = u16; };
        },
    };
    try tests.checkFiles(&s, &files, "start", 51);
    files[1].bytes = "pub const @\"A.B\" = u16; pub const A = struct { pub const B = u8; };";
    try testing.expectError(error.OutOfRange, s.beginFiles(&files, "start"));
}

test "membership replays field and public declaration answers independently" {
    const caller =
        \\const Box = @import("model.zig").Box;
        \\pub const marker = @compileError("not demanded");
        \\export fn answer() u8 {
        \\    if (!@hasDecl(@This(), "_marker!"[1..7])) return 0;
        \\    if (@hasField(Box, "item")) return 11;
        \\    return if (@hasDecl(Box, "item")) 23 else 37;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]struct { model: [:0]const u8, expected: u8, reused: usize }{
        .{ .model = "pub const Box = struct { item: u8 };", .expected = 11, .reused = 0 },
        .{ .model = "pub const Box = union { item: u32 };", .expected = 11, .reused = 1 },
        .{ .model = "pub const Box = enum { other, pub const item = 1; };", .expected = 23, .reused = 0 },
        .{ .model = "pub const Box = enum { other, const item = 1; };", .expected = 37, .reused = 0 },
        .{ .model = "pub const Box = enum { item };", .expected = 11, .reused = 0 },
    }) |edit| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = caller },
            .{ .path = "model.zig", .bytes = edit.model },
        };
        try tests.checkFiles(&s, &files, "answer", edit.expected);
        try testing.expectEqual(edit.reused, s.committed.?.reused);
    }
}

test "membership uses the declaring scope in methods and scalar initializers" {
    const prefix =
        \\pub const marker = 0;
        \\const Box = struct {
        \\    const Self = @This();
        \\    const Nested = struct { item: u8 };
        \\    const has_item = @hasField(Nested, "#item"[1..]);
        \\    fn read() u8 {
        \\        if (!has_item or !@hasField(Self, "value")) return 1;
        \\        return if (@hasDecl(@This(), "marker")) 2 else 3;
        \\    }
    ;
    const suffix = "}; export fn answer() u8 { return Box.read(); }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, prefix ++ "value: u8," ++ suffix, "answer", 3);
    try tests.checkSource(&s, prefix ++ "value: u8, pub const marker = 1;" ++ suffix, "answer", 2);
    try tests.checkSource(&s, prefix ++ "other: u8, pub const marker = 1;" ++ suffix, "answer", 1);
}

test "reflection follows a sibling import in a field, scalar and method" {
    const caller =
        \\const Reader = struct {
        \\    const model = @import("model.zig");
        \\    const T = model.Item;
        \\    child: T,
        \\    const present = @hasField(T, "#x"[1..]);
        \\    fn read() u8 {
        \\        if (!present or !@hasField(model.Item, "x")) return 1;
        \\        if (!@hasDecl(T, "ok")) return 2;
        \\        return if (@FieldType(T, "x") == u8) 3 else 4;
        \\    }
        \\};
        \\export fn answer() u8 {
        \\    if (@FieldType(Reader, "child") != Reader.T) return 5;
        \\    return Reader.read();
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]struct { [:0]const u8, u8 }{
        .{ "pub const Item = struct { x: u8, pub const ok = 1; };", 3 },
        .{ "pub const Item = struct { x: i8, pub const ok = 1; };", 4 },
        .{ "pub const Item = struct { x: u8, const ok = 1; };", 2 },
        .{ "pub const Item = struct { y: u8, pub const ok = 1; };", 1 },
    }) |edit| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = caller },
            .{ .path = "model.zig", .bytes = edit[0] },
        }, "answer", edit[1]);
    }
}

test "membership distinguishes tuple indices, anonymous fields and sequence properties" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const NamedRecord = struct { a: u8, pub const next = 1; };
        \\const Holder = struct { child: NamedRecord };
        \\fn matches(comptime T: type) bool { return @FieldType(Holder, "child") == T; }
        \\export fn answer() u8 {
        \\    const v: NamedRecord = .{ .a = 4 };
        \\    if (!@hasDecl(@TypeOf(v), "next") or !@hasField(@TypeOf(v), "a")) return 0;
        \\    if (@FieldType(Holder, "child") != @TypeOf(v) or !matches(NamedRecord)) return 7;
        \\    const Pair = @TypeOf(.{ 4, 9 });
        \\    if (!@hasField(Pair, "1") or @hasField(Pair, "2") or @hasField(Pair, "01")) return 1;
        \\    if (@hasField(Pair, "0_1") or @hasField(Pair, "4294967296") or @hasField(Pair, "len")) return 2;
        \\    const Named = @TypeOf(.{ .@"01" = 4, .next = 9 });
        \\    if (!@hasField(Named, "01") or @hasField(Named, "1") or @hasDecl(Named, "next")) return 3;
        \\    if (!@hasField([0]u8, "len") or @hasField([1]u8, "ptr")) return 4;
        \\    if (!@hasField([]u8, "ptr") or !@hasField([]const u8, "len")) return 5;
        \\    return 6;
        \\}
    , "answer", 6);
    try testing.expectError(error.TypeMismatch, s.compile("export fn answer() u8 { return if (@hasField(i32, \"x\")) 1 else 0; }", "answer"));
    try testing.expectError(error.ExpectedNamespace, s.compile("export fn answer() u8 { return if (@hasDecl([]u8, \"ptr\")) 1 else 0; }", "answer"));
    try testing.expectError(error.IndexOutOfBounds, s.compile("export fn answer() u8 { return if (@hasDecl(@This(), \"x\"[1..0])) 1 else 0; }", "answer"));
}

test "@hasDecl observes the selected bytes of a named conditional string" {
    const caller =
        \\const name = if (choose) "found" else "other";
        \\pub const found = 1;
        \\export fn answer() u8 { return if (@hasDecl(@This(), name)) 42 else 7; }
    ;
    const yes = caller ++ "\nconst choose = true;";
    const no = caller ++ "\nconst choose = false;";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_][:0]const u8{ yes, no, yes }, [_]u8{ 42, 7, 42 }) |source, expected| {
        const image = try s.compile(source, "answer");
        defer s.gpa.free(image);
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try fresh.begin(source, "answer");
        try tests.checkScalarRevision(&fresh, image, expected, null);
    }
}

test "@hasDecl rebinds the namespace and reuses only unchanged answers" {
    const caller =
        \\const chosen = @import("router.zig").target;
        \\export fn answer() u8 {
        \\    const alias = chosen;
        \\    return if (@hasDecl(alias, "flag")) 42 else 7;
        \\}
    ;
    const a = "pub const target = @import(\"a.zig\");";
    const b = "pub const target = @import(\"b.zig\");";
    const present = "pub const flag = @compileError(\"not demanded\");";
    const hidden = "const flag = 1;";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]struct { router: [:0]const u8, lib: [:0]const u8, answer: ?u8, reused: usize }{
        .{ .router = a, .lib = "", .answer = 7, .reused = 0 },
        .{ .router = a, .lib = hidden, .answer = 7, .reused = 1 },
        .{ .router = a, .lib = present, .answer = 42, .reused = 0 },
        .{ .router = b, .lib = present, .answer = 42, .reused = 1 },
        .{ .router = b, .lib = "", .answer = 7, .reused = 0 },
        .{ .router = "const target = @import(\"a.zig\");", .lib = present, .answer = null, .reused = 0 },
        .{ .router = b, .lib = "", .answer = 7, .reused = 1 },
        .{ .router = a, .lib = present, .answer = 42, .reused = 0 },
    }) |edit| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = caller },
            .{ .path = "router.zig", .bytes = edit.router },
            .{ .path = if (std.mem.eql(u8, edit.router, b)) "b.zig" else "a.zig", .bytes = edit.lib },
        };
        const expected = edit.answer orelse {
            try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "answer"));
            continue;
        };
        const image = try s.compileFiles(&files, "answer");
        defer s.gpa.free(image);
        try testing.expectEqual(edit.reused, s.committed.?.reused);
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try fresh.beginFiles(&files, "answer");
        try tests.checkScalarRevision(&fresh, image, expected, null);
    }
}

const root =
    \\const chosen = @import("router.zig").target;
    \\const alias = chosen;
    \\test { const local = alias; _ = local; _ = @import("cycle.zig"); _ = @import("cycle.zig"); }
    \\test "gate" { _ = @import("extra.zig"); }
    \\const unused = @import("dead.zig");
;

fn build(s: *Session, router: [:0]const u8, filters: []const []const u8) ![]u8 {
    var next: ?[]const u8 = try s.requestTests("root.zig", filters);
    while (next) |path| {
        const source: [:0]const u8 = if (std.mem.eql(u8, path, "root.zig"))
            root
        else if (std.mem.eql(u8, path, "router.zig"))
            router
        else if (std.mem.eql(u8, path, "cycle.zig"))
            "test { _ = @import(\"root.zig\"); }"
        else
            "test \"keep\" {}";
        next = try s.supply(source);
    }
    try s.generate();
    return s.finish();
}

test "reflected declaration addresses reach public imports in declaration order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.requestTests("main.zig", &.{});
    var next = try s.supply(
        \\pub const z = first;
        \\const first = @import("z.zig");
        \\const hidden = @import("hidden.zig");
        \\pub fn generic(_: anytype) void { @compileError("uninstantiated"); }
        \\pub const alias = touch;
        \\fn touch() void { _ = @import("body.zig"); }
        \\pub const E = enum { item, test {} };
        \\pub const a = @import("a.zig");
        \\test "root" { @import("visitor.zig").visit(@This()); }
    );
    const visitor =
        \\pub fn visit(comptime T: type) void {
        \\    inline for (comptime names(T)) |name| _ = &@field(T, name);
        \\}
        \\fn names(comptime T: type) []const [:0]const u8 {
        \\    return switch (@typeInfo(T)) {
        \\        .@"struct" => |info| info.decl_names,
        \\        else => comptime unreachable,
        \\    };
        \\}
    ;
    while (next) |path| next = try s.supply(if (std.mem.eql(u8, path, "visitor.zig")) visitor else "test {}");
    const selected = s.state.building.tests.?;
    const expected = [_][]const u8{ "main.test.root", "z.test_0", "main.E.test_0", "a.test_0", "body.test_0" };
    try testing.expectEqual(expected.len, selected.len);
    for (selected, expected) |t, name| try testing.expectEqualStrings(name, t.name);
}

test "reflected declaration addresses check callback slots through opaque pointer aliases" {
    const prefix =
        \\const Event = *opaque {};
        \\const cc: @import("std").builtin.CallingConvention = .{ .x86_64_win = .{} };
        \\fn visit(comptime T: type) void { _ = &@field(T, "Notify"); }
        \\export fn start() u8 { visit(@This()); return 7; }
        \\pub const Notify = *const fn (
    ;
    const suffix = ", *anyopaque) callconv(cc) void;";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, prefix ++ "Event" ++ suffix, "start", 7);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "noreturn" ++ suffix, "start"));
}

test "reflected declaration addresses specialize factories with fixed byte array fields" {
    const prefix =
        \\const Key = extern struct { id: u32, bytes: [2]u8 };
        \\fn Make(key: Key) type {
        \\    return struct { pub fn read() u8 { return key.bytes[1]; } };
        \\}
        \\fn visit(comptime T: type) void { _ = &@field(T, "Item"); }
        \\export fn start() u8 { visit(@This()); return Item.read(); }
        \\pub const Item = Make(.{ .id = 17, .bytes = [_]u8{ 1,
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, prefix ++ "3 } });", "start", 3);
    try tests.checkSource(&s, prefix ++ "91 } });", "start", 91);
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "300 } });", "start"));
}

test "reflected type switch follows an imported enum constant across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const options = @import("options.zig");
        \\pub const Float = switch (options.precision) { .single => f32, .double => f64 };
        \\fn visit(comptime T: type) void { _ = &@field(T, "Float"); }
        \\export fn start() u8 { visit(@This()); return @sizeOf(Float); }
    ;
    const options =
        \\pub const Precision = enum(u1) { single = 1, double = 0 };
        \\pub const precision: Precision =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "options.zig", .bytes = options ++ " .double;" },
    };
    try tests.checkFiles(&s, &files, "start", 8);
    files[1].bytes = options ++ " .single;";
    try tests.checkFiles(&s, &files, "start", 4);
    files[1].bytes =
        \\pub const Precision = enum(u1) { single = 0, double = 0 };
        \\pub const precision: Precision = .single;
    ;
    try testing.expectError(error.DuplicateEnumTag, s.beginFiles(&files, "start"));
}

test "reflected declaration addresses discover tests in a re-exported tagged union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.requestTests("main.zig", &.{});
    try testing.expectEqualStrings("types.zig", (try s.supply(
        \\pub const Item = @import("types.zig").Choice;
        \\fn visit(comptime T: type) void { _ = &@field(T, "Item"); }
        \\test { visit(@This()); }
    )).?);
    try testing.expectEqual(null, try s.supply(
        \\const Tag = enum { off, on };
        \\pub const Choice = union(Tag) {
        \\    off: void,
        \\    on: u8,
        \\    test "inside" {}
        \\};
    ));
    const selected = s.state.building.tests.?;
    try testing.expectEqual(2, selected.len);
    try testing.expectEqualStrings("types.Choice.test.inside", selected[1].name);
}

test "reflected nested enum declarations keep the full path and demand ordinary methods" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.requestTests("main.zig", &.{});
    try testing.expectEqualStrings("body.zig", (try s.supply(
        \\const Outer = struct {
        \\    pub const E = enum {
        \\        a,
        \\        pub const Child = enum { b, test "inner" {} };
        \\        pub const alias = pred;
        \\        pub inline fn pred(e: E) bool { return e == .a; }
        \\        pub fn text() []const u8 { _ = @import("body.zig"); return "abc"; }
        \\    };
        \\};
        \\fn visit(comptime T: type) void {
        \\    inline for (@typeInfo(T).@"enum".decl_names) |name| _ = &@field(T, name);
        \\}
        \\test "root" { visit(Outer.E); }
    )).?);
    try testing.expectEqual(null, try s.supply(""));
    const selected = s.state.building.tests.?;
    try testing.expectEqual(2, selected.len);
    try testing.expectEqualStrings("main.Outer.E.Child.test.inner", selected[1].name);
}

test "a scalar read reaches the imported struct's tests without resolving its fields, including on replay" {
    const names = [_][]const u8{ "root.test_0", "lib.test_0", "lib.Box.test_0", "lib.Box.test.inner" };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_][]const u8{ "absent", "inner" }, 0..) |filter, i| {
        _ = try s.requestTests("root.zig", &.{filter});
        try testing.expectEqualStrings("lib.zig", (try s.supply(
            \\test { if (@import("lib.zig").Box.n != 3) return error.Bad; }
        )).?);
        try testing.expectEqual(null, try s.supply(
            \\pub const Box = struct {
            \\    value: @compileError("unused field type"),
            \\    pub const n: u8 = 3;
            \\    test {}
            \\    test "inner" {}
            \\};
            \\test {}
        ));
        try s.generate();
        s.gpa.free(try s.finish());
        const selected = s.committed.?.tests.?;
        try testing.expectEqual(3 + i, selected.len);
        for (selected, names[0..selected.len]) |t, name| try testing.expectEqualStrings(name, t.name);
        if (i == 1) try testing.expectEqual(3, s.committed.?.reused);
    }
}

test "discarding a namespace alias to an imported generic checks only its prototype" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{"selected"});
    try testing.expectEqualStrings("lib.zig", (try s.supply(
        \\const api = struct { pub const Make = @import("lib.zig").create; };
        \\test { _ = api.Make; }
    )).?);
    try testing.expectEqual(null, try s.supply(
        \\pub fn create(comptime T: type) type { @compileError(@typeName(T)); }
        \\test "selected" {}
    ));
    const selected = s.state.building.tests.?;
    try testing.expectEqual(2, selected.len);
    try testing.expectEqualStrings("lib.test.selected", selected[1].name);
}

test "discarding a merged error set follows a sibling import" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.requestTests("set.zig", &.{});
    try testing.expectEqualStrings("source.zig", (try s.supply(
        \\const api = struct {
        \\    pub const Error = Base || error{Extra};
        \\    const Base = source.Error || error{Local};
        \\    const source = @import("source.zig");
        \\};
        \\test { _ = api.Error; }
    )).?);
    try testing.expectEqual(null, try s.supply(
        \\pub const Error = error{Remote};
        \\test "selected" {}
    ));
    const selected = s.state.building.tests.?;
    try testing.expectEqual(2, selected.len);
    try testing.expectEqualStrings("source.test.selected", selected[1].name);
}

test "a nested namespace alias reaches the struct behind a private sibling import" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.requestTests("nested.zig", &.{"selected"});
    try testing.expectEqualStrings("types.zig", (try s.supply(
        \\const api = struct {
        \\    const source = @import("types.zig");
        \\    pub const Widget = source.Widget;
        \\};
        \\test { _ = api.Widget; }
    )).?);
    try testing.expectEqual(null, try s.supply(
        \\pub const Widget = struct {
        \\    test "selected" {}
        \\};
    ));
    const selected = s.state.building.tests.?;
    try testing.expectEqual(2, selected.len);
    try testing.expectEqualStrings("types.Widget.test.selected", selected[1].name);
}

test "discarding a public alias discovers the defining struct's tests on replay" {
    const owners =
        \\const A = struct { test {} };
        \\const B = struct { test {} };
        \\pub const target =
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_][:0]const u8{ owners ++ " A;", owners ++ " B;" }, 0..) |router, i| {
        const image = try build(&s, router, &.{"none"});
        defer s.gpa.free(image);
        const selected = s.committed.?.tests.?;
        try testing.expectEqual(3, selected.len);
        try testing.expectEqualStrings(if (i == 0) "router.A.test_0" else "router.B.test_0", selected[1].name);
        if (i == 1) try testing.expectEqual(2, s.committed.?.reused);
    }
}

test "namespace discards follow only selected tests and rebind aliases on replay" {
    const a = "pub const target = @import(\"a.zig\"); test \"keep\" {}";
    const b = "pub const target = @import(\"b.zig\"); test \"keep\" {}";
    const scalar = "pub const target: u8 = 7; test \"keep\" {}";
    const Edit = struct { router: [:0]const u8, filters: []const []const u8, reused: usize };
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for ([_]Edit{
        .{ .router = a, .filters = &.{}, .reused = 0 },
        .{ .router = a, .filters = &.{"keep"}, .reused = 4 },
        .{ .router = b, .filters = &.{"keep"}, .reused = 3 },
        .{ .router = b, .filters = &.{"keep"}, .reused = 4 },
        .{ .router = scalar, .filters = &.{"keep"}, .reused = 2 },
        .{ .router = b, .filters = &.{"keep"}, .reused = 2 },
        .{ .router = b, .filters = &.{"none"}, .reused = 2 },
        .{ .router = a, .filters = &.{}, .reused = 2 },
    }) |edit| {
        const image = try build(&s, edit.router, edit.filters);
        defer s.gpa.free(image);
        var clean = Session.init(s.gpa);
        defer clean.deinit();
        const expected_image = try build(&clean, edit.router, edit.filters);
        defer s.gpa.free(expected_image);
        try testing.expectEqualSlices(u8, expected_image, image);

        // Zig 0.17.1 analyzes gate first if selected. Only the two unnamed
        // tests survive a nonmatching filter. The unused file never joins.
        var expected: std.ArrayList([]const u8) = .empty;
        defer expected.deinit(s.gpa);
        try expected.append(s.gpa, "root.test_0");
        if (edit.filters.len == 0) try expected.appendSlice(s.gpa, &.{ "root.test.gate", "extra.test.keep" });
        if (edit.filters.len == 0 or std.mem.eql(u8, edit.filters[0], "keep")) {
            try expected.append(s.gpa, "router.test.keep");
            if (!std.mem.eql(u8, edit.router, scalar)) {
                try expected.append(s.gpa, if (std.mem.eql(u8, edit.router, a)) "a.test.keep" else "b.test.keep");
            }
        }
        try expected.append(s.gpa, "cycle.test_0");
        const actual = s.committed.?.tests.?;
        try testing.expectEqual(expected.items.len, actual.len);
        for (expected.items, actual) |name, t| try testing.expectEqualStrings(name, t.name);
        try testing.expectEqual(edit.reused, s.committed.?.reused);
    }
    try testing.expectError(error.PrivateFunction, build(&s, "const target = @import(\"a.zig\");", &.{}));
    try testing.expectError(error.UnsupportedExpression, build(&s, "pub const target: u8 = @import(\"a.zig\");", &.{}));
    const restored = try build(&s, a, &.{});
    defer s.gpa.free(restored);
    try testing.expectEqual(6, s.committed.?.reused);
}
