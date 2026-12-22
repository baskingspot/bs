const std = @import("std");
const print = std.debug.print;
const testing = std.testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "anonymous union in a field factory argument sees sibling payloads" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Storage = struct {
        \\    fn Word(comptime T: type, comptime U: type) type {
        \\        return enum(u32) { _, fn a() T { unreachable; } fn b() U { unreachable; } };
        \\    }
        \\};
        \\const Step = extern struct {
        \\    word: Storage.Word(u32, union(Tag) { a: A, b: B }),
        \\    const Tag = enum { a, b };
        \\    const A = struct { x: u32 };
        \\    const B = struct { y: u32 };
        \\};
        \\fn read(s: *const Step) u32 { return @backingInt(s.word); }
        \\export fn start() u32 { const s = Step{ .word = @fromBackingInt(42) }; return read(&s); }
    , "start", 42);
}

test "extern defaults copy a nested named array including its sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Header = extern struct {
        \\    mode: [2:9]u8 = defaults.file,
        \\    tail: u8 = 3,
        \\    const defaults = struct { const file = [_:9]u8{ 10, 20 }; };
        \\};
        \\export fn start() u8 {
        \\    const h: Header = .{};
        \\    return h.mode[0] + h.mode[1] + h.mode[2] + h.tail;
        \\}
    , "start", 42);
}

test "extern records align long double after an integer with and without explicit alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Wide = extern struct { a: c_longlong, b: c_longdouble };
        \\const Explicit = extern struct { a: c_longlong align(8), b: c_longdouble };
        \\export fn start() u8 {
        \\    if (@alignOf(Wide) != 16 or @offsetOf(Wide, "b") != 16) return 1;
        \\    if (@sizeOf(Wide) != 32) return 2;
        \\    return @alignOf(Explicit);
        \\}
    , "start", 16);
}

test "an anonymous callback survives an inline switch label querying its table" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { name: []const u8, cb: *const fn (u8) u8 };
        \\const Box = struct {
        \\    items: []const Row,
        \\    fn init(items: []const Row) Box { return .{ .items = items }; }
        \\    inline fn index(b: Box, name: []const u8) u32 {
        \\        inline for (b.items, 0..) |r, i| { if (r.name.ptr == name.ptr) return i; }
        \\        @compileError("missing");
        \\    }
        \\};
        \\fn add(x: u8) u8 { return x + 1; }
        \\const global: Box = .init(&.{
        \\    .{ .name = "a", .cb = add },
        \\    .{ .name = "b", .cb = struct { fn custom(x: u8) u8 { return x + 2; } }.custom },
        \\});
        \\fn check(i: u32) u8 {
        \\    switch (i) { global.index("b") => return global.items[i].cb(40), else => return 0 }
        \\}
        \\export fn start() u8 { return check(1); }
    , "start", 42);
}

test "a comptime loop with a raised branch quota can execute multiple blocks per row" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn total() usize {
        \\    @setEvalBranchQuota(50000);
        \\    var i: usize = 0;
        \\    var n: usize = 0;
        \\    while (i < 40000) : (i += 1) {
        \\        if (i % 2 == 0) n += 2;
        \\    }
        \\    return n;
        \\}
        \\const sum = total();
        \\export fn start() usize { return sum; }
    , "start", 40000);
}

test "a captured tuple array stays indexable in a nested comptime loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { []const u8, usize };
        \\inline fn count(comptime rows: anytype) usize {
        \\    comptime {
        \\        var n: usize = 0;
        \\        for (rows) |row| { n += row.@"0".len + row.@"1"; }
        \\        return n;
        \\    }
        \\}
        \\fn make() usize {
        \\    @setEvalBranchQuota(30000);
        \\    var rows: [4096]Row = undefined;
        \\    for (&rows, 0..) |*r, i| r.* = .{ "aa", i };
        \\    return count(rows);
        \\}
        \\const sum = make();
        \\export fn start() usize { return sum; }
    , "start", 4096 * 2 + 4095 * 4096 / 2);
}

test "a frozen array can hold 512 KiB of descriptors plus their strings" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\const Row = struct { a: []const u8, b: []const u8, c: []const u8, label: []const u8 };
        \\fn make() [8192]Row {
        \\    @setEvalBranchQuota(20000);
        \\    var rows: [8192]Row = undefined;
        \\    for (&rows, 0..) |*row, i| row.* = .{
        \\        .a = "aa", .b = "bb", .c = "cc", .label = if (i == 8191) "last" else "one",
        \\    };
        \\    return rows;
        \\}
        \\const list = make();
        \\fn get(i: usize) usize { return list[i].label.len; }
        \\export fn start() usize { return get(0) + get(8191); }
    , "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 7 });
}

test "comptime projection through an optional row returns a nested record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Name = struct { text: []const u8 };
        \\const Rule = union(enum) {
        \\    none, list: List,
        \\    const List = struct { names: []const Name };
        \\};
        \\const Item = struct { rule: Rule };
        \\const Box = struct {
        \\    items: []const Item,
        \\    fn init(items: []const Item) Box { return .{ .items = items }; }
        \\    fn get(b: Box, i: usize) ?Item { if (i >= b.items.len) return null; return b.items[i]; }
        \\};
        \\const box: Box = .init(&.{ .{ .rule = .none }, .{ .rule = .{ .list = .{ .names = &.{ .{ .text = "a" }, .{ .text = "bye" } } } } } });
        \\export fn start() usize {
        \\    const list = comptime box.get(1).?.rule.list;
        \\    return list.names[1].text.len;
        \\}
    , "start", 3);
}

test "a constant table row's active union payload sizes an array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { label: []const u8 };
        \\const List = struct {
        \\    completions: []const Row,
        \\    inline fn size(list: *const List) usize { return comptime list.completions.len; }
        \\};
        \\fn callback(n: u32) u32 { return n + 1; }
        \\const Item = struct { rule: union(enum) { cb: *const fn (u32) u32, list: List } };
        \\const Box = struct {
        \\    items: []const Item,
        \\    fn init(items: []const Item) Box { return .{ .items = items }; }
        \\};
        \\const a: Box = .init(&.{ .{ .rule = .{ .cb = callback } }, .{ .rule = .{ .list = .{
        \\    .completions = &.{ .{ .label = "hi" }, .{ .label = "bye" } },
        \\} } } });
        \\fn read(i: usize) usize {
        \\    const list = a.items[1].rule.list;
        \\    var flags: [list.completions.len]bool = @splat(false);
        \\    if (list.size() != flags.len) return 9;
        \\    flags[i] = true;
        \\    return if (flags[1]) flags.len else 0;
        \\}
        \\export fn start() usize { return read(0) + read(1); }
    , "start", 2);
}

test "an optional factory field sizes a sibling from the captured enum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\const S = struct { items: ?api.Set(K), marker: u8 };
        \\export fn start() u8 { return @sizeOf(S); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "const K = enum { a, b, c };" },
        .{ .path = "api.zig", .bytes =
        \\const bits = @import("bits.zig");
        \\fn Info(comptime E: type) type {
        \\    return struct { pub const count = @typeInfo(E).@"enum".field_names.len; };
        \\}
        \\pub fn Set(comptime E: type) type {
        \\    return struct {
        \\        const Index = Info(E);
        \\        const Masks = bits.Array(Index.count);
        \\        data: Masks,
        \\    };
        \\}
        },
        .{ .path = "bits.zig", .bytes = "pub fn Array(comptime n: usize) type { return extern struct { masks: [n]u32 }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 20);
    files[0].bytes = root ++ "const K = enum { a, b };";
    try tests.checkFiles(&s, &files, "start", 16);
    files[0].bytes =
        \\const api = @import("api.zig");
        \\const K = enum { a, b, c };
        \\fn Identity(comptime T: type) type { return T; }
        \\const S = struct { items: ?api.Set(Identity(K)), marker: u8 };
        \\export fn start() u8 { return @sizeOf(S); }
    ;
    try tests.checkFiles(&s, &files, "start", 20);
}

test "sibling factories bind type arguments separately for each field layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct {
        \\    x: Box(u16),
        \\    z: Box(u16),
        \\    y: Box(u32),
        \\    fn Box(comptime T: type) type { return struct { v: T }; }
        \\};
        \\export fn start() u8 { return @sizeOf(Outer) + 34; }
    , "start", 42);
}

test "optional captured fields use the payload layout and a presence byte" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { x: u32 };
        \\const Outer = struct {
        \\    x: Box(Item, Context),
        \\    y: Box(u16, Context),
        \\    const Context = struct {};
        \\    fn Box(comptime T: type, comptime C: type) type {
        \\        return struct { v: ?T, const ContextType = C; };
        \\    }
        \\};
        \\export fn start() u8 { return @sizeOf(Outer) + 30; }
    , "start", 42);
}

test "a sibling type factory retains nested records in a direct field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Lock = extern struct { state: u32 };
        \\const Outer = struct {
        \\    x: Box(u16),
        \\    fn Box(comptime T: type) type { return struct { lock: Lock, v: ?T }; }
        \\};
        \\export fn start() u8 { return @sizeOf(Outer) + 34; }
    , "start", 42);
}

test "a conditional factory local selects its declaration literal before initialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct { x: T = 40, pub const init: @This() = .{}; };
        \\}
        \\const flag = true;
        \\export fn start() u8 {
        \\    var b: if (flag) Box(u8) else void = if (flag) .init else {};
        \\    b.x += 2;
        \\    return b.x;
        \\}
    , "start", 42);
}

test "a factory field inferred from a sibling initializer keeps its method receiver" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime enabled: bool) type {
        \\    return struct {
        \\        item: @TypeOf(initial) = initial,
        \\        const initial = if (enabled) @as(u8, 1) else Empty{};
        \\        const Empty = struct {
        \\            pub fn read(_: *Empty, n: u8) u8 { return n + 2; }
        \\        };
        \\        pub fn run(self: *@This()) u8 { return self.item.read(40); }
        \\    };
        \\}
        \\export fn start() u8 { var box: Box(false) = .{}; return box.run(); }
    , "start", 42);
}

test "an array alias supplies a field factory's type argument across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const lib = @import("map.zig");
        \\const Outer = struct { table: lib.Map(Key, u16) };
        \\export fn start() u8 { return @sizeOf(Outer) + 36; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const Key = [3]u8;" ++ body },
        .{ .path = "map.zig", .bytes = "pub fn Map(comptime K: type, comptime V: type) type { return struct { a: [@sizeOf(K)]V }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = "const Key = [5]u8;" ++ body;
    try tests.checkFiles(&s, &files, "start", 46);
}

test "a nested field factory supplies a specialized record argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const lib = @import("pair.zig");
        \\const Outer = struct { table: lib.Pair(u16, lib.Box(T)) };
        \\export fn start() u8 { return @sizeOf(Outer) + 34; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const T = u32;" ++ body },
        .{ .path = "pair.zig", .bytes =
        \\pub fn Box(comptime T: type) type { return struct { x: T }; }
        \\pub fn Pair(comptime K: type, comptime V: type) type { return struct { key: K, value: V }; }
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = "const T = u16;" ++ body;
    try tests.checkFiles(&s, &files, "start", 38);
    files[0].bytes = "const T = enum(u32) { _ };" ++ body;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = "const T = enum(u64) { _ };" ++ body;
    try tests.checkFiles(&s, &files, "start", 50);
}

test "a nested forwarding call binds the enclosing slice argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("wlib.zig");
        \\const R = struct { deps: lib.Wrapper([]const u8) };
        \\export fn start() u8 { return @sizeOf(R) + 18; }
        },
        .{ .path = "wlib.zig", .bytes =
        \\pub fn Wrapper(comptime T: type) type { return struct { inner: String(T) }; }
        \\fn String(comptime T: type) type { return Pair(u16, T, true); }
        \\fn Pair(comptime K: type, comptime V: type, comptime enabled: bool) type { return struct { k: K, v: V, flag: bool = enabled }; }
        },
    }, "start", 42);
}

test "a forwarded named union still runs its namespace checks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const lib = @import("lib.zig");
        \\const U = union(enum) {
        \\    a: u32, b: u8,
        \\    comptime { if (@sizeOf(u32) != size) @compileError("bad size"); }
        \\};
        \\const R = struct { list: lib.List(U) };
        \\export fn start() u8 { return @sizeOf(R) + 18; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const size = 4;" ++ body },
        .{ .path = "lib.zig", .bytes = "pub fn List(comptime T: type) type { return struct { bytes: []u8, len: usize, const Item = T; }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = "const size = 3;" ++ body;
    try testing.expectError(error.ComptimeError, s.beginFiles(&files, "start"));
}

test "a field factory checks its returned namespace against the union argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const lib = @import("lib.zig");
        \\const R = struct { list: lib.List(U) };
        \\export fn start() u8 { return @sizeOf(R) + 18; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const U = union(enum) { a: u32, b: u8 };" ++ body },
        .{ .path = "lib.zig", .bytes =
        \\pub fn List(comptime T: type) type {
        \\    return struct {
        \\        bytes: []u8, len: usize,
        \\        comptime { if (@sizeOf(T) != 8) @compileError("bad item"); }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = "const U = union(enum) { a: u64, b: u8 };" ++ body;
    try testing.expectError(error.ComptimeError, s.beginFiles(&files, "start"));
}

test "a conditional field uses the selected factory call body" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const lib = @import("lib.zig");
        \\const Item = struct { value: u32 };
        \\const Holder = struct { data: if (enabled) lib.Box(Item) else void, flag: u8 };
        \\export fn start() usize { return @sizeOf(Holder); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const enabled = true;" ++ body },
        .{ .path = "lib.zig", .bytes = "pub fn Box(comptime T: type) type { return struct { item: T }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 8);
    files[0].bytes = "const enabled = false;" ++ body;
    try tests.checkFiles(&s, &files, "start", 1);
}

test "a sibling array literal sets the field dimension without its sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Code = struct {
        \\    const names = [_][]const u8{ "abc", "de", "f" };
        \\    const digits = [_:0]u8{ 1, 2 };
        \\    data: [names.len + digits.len]u8,
        \\};
        \\export fn start() usize { const c: Code = undefined; return @sizeOf(@TypeOf(c)); }
    ;
    try tests.checkSource(&s, source, "start", 5);
}

test "named record alignment in a sibling method follows qualified fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Types = struct { const Reader = struct { n: usize }; };
        \\const Context = struct { byte: u8, reader: Types.Reader, vec: [1][]u8 };
        \\const Streams = extern struct {
        \\    len: u32,
        \\    fn alignment() usize { return @alignOf(Context); }
        \\};
        \\export fn start() usize { return Streams.alignment(); }
    , "start", 8);
}

test "factory rows take their width from a record layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Child = struct { n: u32 };
        \\const Context = struct { item: Child, byte: u8 };
        \\fn Buffer(comptime n: usize) type {
        \\    return extern struct { rows: [n][@sizeOf(Context)]u8 align(@alignOf(Context)) };
        \\}
        \\export fn start() u8 {
        \\    var buf: Buffer(3) = undefined;
        \\    _ = &buf;
        \\    return @sizeOf(@TypeOf(buf));
        \\}
    , "start", 24);
}

test "factory rows take their width from a nested ordinary union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Op = union(enum) {
        \\    action: u8,
        \\    pub const Storage = union { byte: u8, word: usize };
        \\};
        \\fn Buffer(comptime n: usize) type {
        \\    return extern struct { rows: [n][@sizeOf(Op.Storage)]u8 align(@alignOf(Op.Storage)) };
        \\}
        \\export fn start() u8 {
        \\    var buf: Buffer(3) = undefined;
        \\    _ = &buf;
        \\    return @sizeOf(@TypeOf(buf));
        \\}
    , "start", 48);
}

test "layout queries follow a local factory alias across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Packet(comptime n: comptime_int) type {
        \\    return struct {
        \\        pub const Header = extern struct { bytes: [n]u8 };
        \\    };
        \\}
        \\export fn start() u8 {
    ;
    const tail = "return @sizeOf(P.Header); }";
    try tests.checkSource(&s, head ++ "const P = Packet(7);" ++ tail, "start", 7);
    try tests.checkSource(&s, head ++ "const P = Packet(11);" ++ tail, "start", 11);
}

test "a by-value imported union preserves its factory payload through a record copy" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const data: Session.Source = .{ .path = "data.zig", .bytes =
        \\fn Packet(comptime n: comptime_int) type {
        \\    return union {
        \\        a: A,
        \\        b: B,
        \\        const A = struct { bytes: [n]u8 };
        \\        const B = struct { word: u32 };
        \\    };
        \\}
        \\pub const Value = union(enum) { small: u8, large: Packet(11) };
    };
    const head =
        \\const Value = @import("data.zig").Value;
        \\const Box = struct { value: Value };
        \\fn read(v: Value) u8 {
        \\    const box = Box{ .value = v };
        \\    return switch (box.value) {
        \\        .small => |n| n + @sizeOf(Value),
        \\        .large => |packet| @intCast(packet.b.word),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    return read(.{ .small = 7 }) + read(.{ .large = .{ .b = .{
    ;
    const tail = " = 42 } } }); }";
    var root: Session.Source = .{ .path = "root.zig", .bytes = head ++ ".word" ++ tail };
    // The inner safety tag fits beside 11 bytes. The outer tag rounds 13 up to 16.
    try tests.checkFiles(&s, &.{ root, data }, "start", 7 + 16 + 42);
    root.bytes = head ++ ".wrong" ++ tail;
    try testing.expectError(error.MissingMember, s.beginFiles(&.{ root, data }, "start"));
}

test "method layout queries follow sibling and outer record aliases across imports and edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Wire = struct {
        \\    const Header = @import("data.zig").Header;
        \\    fn space() u8 { return @sizeOf(Header) + @alignOf(Header); }
        \\    const Reader = struct {
        \\        fn space() u8 { return @sizeOf(Header) + @alignOf(Header); }
        \\    };
        \\};
        \\export fn start() u8 { return Wire.space() + Wire.Reader.space(); }
    };
    var data: Session.Source = .{ .path = "data.zig", .bytes = "pub const Header = extern struct { n: u32, x: u8 };" };
    try tests.checkFiles(&s, &.{ root, data }, "start", 24);
    data.bytes = "pub const Header = extern struct { n: u16, x: u8 };";
    try tests.checkFiles(&s, &.{ root, data }, "start", 12);
}

test "a factory method returns one row per input record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Item = struct { n: u8 };
        \\fn Table(comptime cols: usize) type {
        \\    return struct {
        \\        const Row = [cols]u8;
        \\        fn fill(items: anytype) [items.len]Row {
        \\            var rows: [items.len]Row = undefined;
        \\            inline for (items, 0..) |item, i| rows[i] = @splat(item.n);
        \\            return rows;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const items = [_]Item{ .{ .n = 7 }, .{ .n = 19 } };
        \\    const rows = Table(3).fill(items);
        \\    return rows[1][2];
        \\}
    ;
    try tests.checkSource(&s, root, "start", 19);
}

test "a generic array pointer uses an imported row from a private factory alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const grid = @import("grid.zig");
        \\fn read(comptime n: usize, items: *const [n + 1]grid.Line) u8 {
        \\    return items[n][1];
        \\}
        \\export fn start() u8 {
        \\    const items = [3][2]u8{ .{ 1, 2 }, .{ 3, 5 }, .{ 7, 11 } };
        \\    return read(2, &items);
        \\}
    ;
    const grid =
        \\fn Cell(comptime cols: usize) type { return struct { const Row = [cols]u8; }; }
        \\const Pair = Cell(2);
        \\pub const Line = Pair.Row;
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "grid.zig", .bytes = grid },
    }, "start", 11);
}

test "a factory result method divides a sibling constant for its array parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\fn Tile(comptime Spec: type) type {
        \\    return struct {
        \\        cells: [Spec.rows]u8,
        \\        fn init(line: [Spec.width / 3]u8) @This() {
        \\            return .{ .cells = .{ 1, 2, 3, 4, line[7] } };
        \\        }
        \\    };
        \\}
        \\const Grid = struct {
        \\    const width: usize = 24;
        \\    const rows = (width - 4) / 5 + 1;
        \\    fn make(line: [width / 3]u8) Tile(Grid) {
        \\        return Tile(Grid).init(line);
        \\    }
        \\};
        \\const Strip = struct {
        \\    const width: usize = 32;
        \\    const rows = width / 8;
        \\    fn make(line: [width / 8]u8) Tile(Strip) {
        \\        return .{ .cells = line };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const tile = Grid.make(.{ 1, 2, 3, 4, 5, 6, 7, 13 });
        \\    const strip = Strip.make(.{ 8, 9, 10, 29 });
        \\    return tile.cells[4] + strip.cells[3];
        \\}
    ;
    try tests.checkSource(&s, root, "start", 42);
}

test "fieldParentPtr follows a re-exported factory argument across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const make = "fn Make(comptime n: usize) type { return struct { pub const width = n; }; }";
    const alias = "const Item = Make(9);";
    const api = "const Item = @import(\"impl.zig\").Item;";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn Storage(comptime T: type, comptime skip: comptime_int) type {
        \\    return union {
        \\        data: Data,
        \\        const Data = struct { bytes: [T.width - skip]u8 };
        \\    };
        \\}
        \\const Choice = union(enum) { a: Storage(api.Item, 2), b: u8 };
        \\const Leaf = struct { n: u8 };
        \\const Parent = struct { choice: Choice, child: Leaf };
        \\fn offset(child: *Leaf) usize {
        \\    const parent: *Parent = @alignCast(@fieldParentPtr("child", child));
        \\    return @intFromPtr(child) - @intFromPtr(parent);
        \\}
        \\export fn start() usize {
        \\    var storage: [64]u8 = undefined;
        \\    return offset(@ptrCast(&storage[32]));
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub " ++ api },
        .{ .path = "impl.zig", .bytes = make ++ "pub " ++ alias },
    };
    try tests.checkFiles(&s, &files, "start", 8);
    files[2].bytes = make ++ "pub const Item = Make(14);";
    try tests.checkFiles(&s, &files, "start", 13);
    files[2].bytes = make ++ alias;
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
    files[2].bytes = make ++ "pub " ++ alias;
    files[1].bytes = api;
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
}

test "fieldParentPtr follows a sibling factory on a captured type in a union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("line.zig");
        \\const Format = struct { pub const columns = 5; };
        \\fn Page(comptime T: type) type {
        \\    return union {
        \\        const FormatType = T;
        \\        const Row = lib.Line(FormatType);
        \\        const count = Row.width;
        \\        data: Data,
        \\        const Data = extern struct { cells: [count]u8 };
        \\    };
        \\}
        \\const Choice = union(enum) { page: Page(Format), empty };
        \\const Leaf = struct { n: u8 };
        \\const Parent = struct { choice: Choice, child: Leaf };
        \\fn offset(child: *Leaf) usize {
        \\    const parent: *Parent = @alignCast(@fieldParentPtr("child", child));
        \\    return @intFromPtr(child) - @intFromPtr(parent);
        \\}
        \\export fn start() usize {
        \\    var storage: [64]u8 = undefined;
        \\    return offset(@ptrCast(&storage[32]));
        \\}
        },
        .{ .path = "line.zig", .bytes = "pub fn Line(comptime F: type) type { return struct { pub const width = F.columns; }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 6);
    files[1].bytes = "pub fn Line(comptime F: type) type { return struct { pub const width = F.columns + 3; }; }";
    try tests.checkFiles(&s, &files, "start", 9);
}

test "fieldParentPtr accounts for nested union factory captures and checks the child identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const A = struct { pub const width = 11; };
        \\const B = struct { pub const width = 7; };
        \\fn Storage(comptime T: type, comptime U: type, comptime skip: comptime_int) type {
        \\    return union {
        \\        wide: Wide, narrow: Narrow,
        \\        const Format = T;
        \\        const count = Format.width - skip;
        \\        const Wide = extern struct { bytes: [count]u8 };
        \\        const Item = U;
        \\        const Narrow = struct { bytes: [Item.width]u8 };
        \\    };
        \\}
        \\const Choice = union(enum) { a: Storage(B, Input, 5), b: Storage(A, B, 2) };
        \\const Leaf = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\const Parent = struct { choice: Choice, child: Leaf };
        \\fn offset(child: *Child) usize {
        \\    const parent: *Parent = @alignCast(@fieldParentPtr("child", child));
        \\    return @intFromPtr(child) - @intFromPtr(parent);
        \\}
        \\export fn start() usize {
        \\    var storage: [64]u8 = undefined;
        \\    return offset(@ptrCast(&storage[32]));
        \\}
    ;
    try tests.checkSource(&s, "const Input = B; const Child = Leaf;" ++ body, "start", 11);
    try tests.checkSource(&s, "const Input = A; const Child = Leaf;" ++ body, "start", 13);
    try testing.expectError(error.TypeMismatch, s.begin("const Input = A; const Child = Other;" ++ body, "start"));
}

test "a factory field uses the array type selected by a helper" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const enabled = true;
        \\fn Storage(comptime n: usize) type {
        \\    return if (enabled) [n + 1]u16 else void;
        \\}
        \\fn Table(comptime n: usize) type {
        \\    return struct { data: Storage(n) };
        \\}
        \\export fn start() u8 { return @sizeOf(Table(20)); }
    , "start", 42);
}

test "an array pointer dimension reads a forwarded factory constant" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Block = @import("block.zig").wide(3);
        \\fn set(out: *[Block.width]u8) void { out[3] = 42; }
        \\export fn start() u8 {
        \\    var out: [4]u8 = undefined;
        \\    set(&out);
        \\    return out[3];
        \\}
        },
        .{ .path = "block.zig", .bytes =
        \\pub fn wide(comptime n: usize) type { return Make(u32, n); }
        \\fn Make(comptime T: type, comptime n: usize) type {
        \\    return struct { pub const width = @sizeOf(T); data: [n]u8 };
        \\}
        },
    }, "start", 42);
}

test "factory constants use the captured enum backing layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Limits(comptime Key: type) type {
        \\    return struct {
        \\        const capacity = 64 / @max(1, @sizeOf(Key));
        \\        pub fn count() u8 { return capacity; }
        \\    };
        \\}
        \\const A = enum(u16) { one, _ };
        \\const B = enum(u64) { two, _ };
        \\export fn start() u8 {
        \\    return Limits(A).count() + Limits(B).count() + 2;
        \\}
    , "start", 42);
}

test "a pointer to a sibling record needs no copy of its union field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Owner = struct {
        \\    pub const Item = struct {
        \\        code: u8,
        \\        handle: union { word: u64, number: u32 },
        \\    };
        \\    pub fn set(item: *Item, code: u8) void { item.code = code; }
        \\};
        \\export fn start() u8 {
        \\    var item: Owner.Item = undefined;
        \\    Owner.set(&item, 42);
        \\    return item.code;
        \\}
    , "start", 42);
}

test "extern size uses explicit field alignment with packed flags" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = packed struct(u16) { ready: bool, _: u15 };
        \\const Header = extern struct { prefix: u8, flags: Flags align(1), size: u32 align(1) };
        \\export fn start() u8 { return @sizeOf(Header) * 10 + @alignOf(Header); }
    , "start", 71);
}

test "a union payload record uses its narrow integer alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = u6;
        \\const Path = struct { prefix: Index, bytes: []const u8 };
        \\const Choice = union(enum) { empty, path: Path };
        \\const Options = struct { choice: Choice, code: u8 };
        \\fn read(o: Options) u8 { return if (o.choice == .empty) o.code else 0; }
        \\export fn start() u8 { return read(.{ .choice = .empty, .code = 42 }); }
    , "start", 42);
}

test "extern aggregate arrays resolve named elements in the declaring file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api: Session.Source = .{ .path = "api.zig", .bytes =
        \\const Item = extern struct { kind: u8, data: u32 };
        \\pub const Packet = extern struct { tag: u8, items: [3]Item, tail: u16 };
        \\pub const Overlay = extern union { items: [3]Item, other: u64 };
    };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Item = u16;
        \\export fn start() u8 {
        \\    if (@sizeOf(api.Packet) != 32 or @alignOf(api.Packet) != 4) return 1;
        \\    if (@offsetOf(api.Packet, "items") != 4 or @offsetOf(api.Packet, "tail") != 28) return 2;
        \\    if (@sizeOf(api.Overlay) != 24 or @alignOf(api.Overlay) != 8) return 3;
        \\    return 0;
        \\}
    };
    try tests.checkFiles(&s, &.{ root, api }, "start", 0);
}

test "extern aggregate arrays use sibling unions including tail padding" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = extern struct {
        \\    const Cell = extern union { a: u64, b: [9]u8 };
        \\    tag: u8,
        \\    payload: [2]Cell,
        \\};
        \\export fn start() u8 {
        \\    if (@sizeOf(S) != 40 or @alignOf(S) != 8) return 1;
        \\    if (@offsetOf(S, "payload") != 8) return 2;
        \\    return 0;
        \\}
    , "start", 0);
}

test "extern aggregate arrays reject named elements with automatic layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "struct", "union" }) |kind| {
        try testing.expectError(error.UnsupportedUnionType, s.begin("const Item = struct { x: u32 }; const T = extern " ++ kind ++ " { items: [2]Item };" ++
            "export fn start() usize { return @sizeOf(T); }", "start"));
    }
}

test "layout of a reflected nested array distinguishes the pointer and child" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(ptr: anytype) u8 {
        \\    const info = @typeInfo(@TypeOf(ptr)).pointer;
        \\    const T = info.child;
        \\    if (@sizeOf(T) != 12 or @bitSizeOf(T) != 78) return 1;
        \\    if (@sizeOf(@TypeOf(ptr)) != 8) return 2;
        \\    if ((info.attrs.@"align" orelse @alignOf(T)) != 2) return 3;
        \\    return 0;
        \\}
        \\export fn start() u8 { var a: [2][3]u13 = undefined; return check(&a); }
    , "start", 0);
}

test "generic size excludes comptime fields but retains runtime defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(comptime T: type) usize { return @sizeOf(T); }
        \\export fn start() u8 {
        \\    const A = struct { comptime tag: u64 = 1, x: u32 };
        \\    const B = struct { tag: u64 = 1, x: u32 };
        \\    if (size(A) != 4) return 1;
        \\    if (size(B) != 16) return 2;
        \\    return 0;
        \\}
    , "start", 0);
}

test "file constant measures an extern record with a sibling enum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const stride = @sizeOf(Packet);
        \\const Packet = extern struct {
        \\    data: [2:0]u8 = Codes.empty,
        \\    kind: Kind = .one,
        \\    const Codes = struct { const empty = [_:0]u8{ 0, 0 }; };
        \\    const Kind = enum(u16) { one, two };
        \\};
        \\export fn start() usize { return stride; }
    , "start", 6);
}

test "sizeOf resolves a computed array bound in the field's namespace across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const config = @import("config.zig");
        \\const Scale = struct {
        \\    factor: usize,
        \\    fn size(self: *const Scale, n: usize) usize { return self.factor * n; }
        \\};
        \\const Options = struct { scale: Scale };
        \\const options = Options{ .scale = .{ .factor = 4 } };
        \\const Packet = struct {
        \\    bytes: [len]u8,
        \\    const count = config.count;
        \\    const len = options.scale.size(count);
        \\};
        \\fn other() usize { return 3; }
        \\export fn start() usize { return @sizeOf(Packet) + other(); }
    };
    var config: Session.Source = .{ .path = "config.zig", .bytes = "pub const count = 4;" };
    try tests.checkFiles(&s, &.{ root, config }, "start", 19);
    config.bytes = "pub const count = 7;";
    try tests.checkFiles(&s, &.{ root, config }, "start", 31);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "a nested record queries its own specialized alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Row = struct {
        \\            x: T,
        \\            fn alignment() usize { return @alignOf(Row); }
        \\        };
        \\        fn run() usize { return Row.alignment(); }
        \\    };
        \\}
        \\export fn start() usize { return Table(u8).run() * 10 + Table(u64).run(); }
    , "start", 18);
}

test "nested @This result follows its imported field layout across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("tags.zig");
        \\const Outer = struct {
        \\    const Item = struct {
        \\        tag: api.Tag,
        \\        id: u32,
        \\        fn make(id: u32) @This() { return .{ .tag = @enumFromInt(3), .id = id }; }
        \\    };
        \\};
        \\export fn start() u32 { return Outer.Item.make(42).id; }
        },
        .{ .path = "tags.zig", .bytes = "pub const Tag = enum(u32) { _ };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Tag = enum(u64) { _ };";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "comptime type arguments resolve imported fields of a sibling extern struct" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("tags.zig");
        \\const Outer = struct {
        \\    const Item = extern struct { tag: api.Tag, id: u32 };
        \\    comptime { if (width(Item) != 8) @compileError("wrong width"); }
        \\    fn width(T: type) usize { return @sizeOf(T); }
        \\    fn run() u8 { return 42; }
        \\};
        \\export fn start() u8 { return Outer.run(); }
        },
        .{ .path = "tags.zig", .bytes = "pub const Tag = enum(u32) { _ };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Tag = enum(u64) { _ };";
    try testing.expectError(error.ComptimeError, s.beginFiles(&files, "start"));
}

test "a slice result uses the sibling extern record's imported layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("tags.zig");
        \\const Outer = struct {
        \\    const Item = extern struct { tag: api.Tag, id: u32 };
        \\    fn view(items: []const Item) []const Item { return items[1..]; }
        \\};
        \\export fn start() u8 {
        \\    var items: [3]Outer.Item = undefined;
        \\    items[1].id = 40;
        \\    const tail = Outer.view(&items);
        \\    return @intCast(tail[0].id + tail.len);
        \\}
        },
        .{ .path = "tags.zig", .bytes = "pub const Tag = enum(u32) { _ };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a named extern union honors reduced alignment inside an imported record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const api = @import(\"api.zig\"); export fn start() u32 { const e = api.Event{ .n = 9, .data = api.";
    const tail =
        \\{ .bits = 0x123456789abcdef0 } };
        \\    const words: [*]const u32 = @ptrCast(&e);
        \\    if (words[0] != 9 or words[1] != 0x9abcdef0) return 1;
        \\    return words[2];
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "Data" ++ tail },
        .{ .path = "api.zig", .bytes =
        \\const arch = @import("builtin").cpu.arch;
        \\pub const Data = extern union { bits: u64, low: u32 };
        \\pub const Other = extern union { bits: u64, low: u32 };
        \\pub const Event = extern struct { n: u32, data: Data align(switch (arch) { .x86_64 => 4, else => 8 }) };
        },
    };
    try tests.checkFiles(&s, &files, "start", 0x12345678);
    files[0].bytes = head ++ "Other" ++ tail;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "record splats and direct fields initialize each specialized extent" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ false, true }) |defaults| {
        const fields = if (defaults)
            "slots: [3]Level(2) = @splat(.{}), single: Level(3) = .{},"
        else
            "slots: [3]Level(2), single: Level(3),";
        const init = if (defaults) "" else ".slots = @splat(.{}), .single = .{},";
        try tests.checkSource(&s, "const Tree = struct {" ++ fields ++
            \\    mark: u8,
            \\    fn Level(comptime n: usize) type {
            \\        return struct { x: [1 << n]u16 = @splat(1) };
            \\    }
            \\};
        ++ "fn make() !Tree { return .{ " ++ init ++ " .mark = 39 }; }" ++
            \\export fn start() u8 {
            \\    var v = make() catch return 0;
            \\    v.mark += 1;
            \\    const b: [*]const u8 = @ptrCast(&v);
            \\    return v.mark + b[22] + b[38];
            \\}
        , "start", 42);
    }
}

test "a partial record copy preserves bytes in both sibling factory specializations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tree = struct {
        \\    slots: [3]Level(2),
        \\    single: Level(3),
        \\    mark: u8,
        \\    fn Level(comptime n: usize) type {
        \\        return struct { x: [1 << n]u16 = @splat(1) };
        \\    }
        \\};
        \\fn make() !Tree {
        \\    var v: Tree = undefined;
        \\    v.mark = 1;
        \\    const bytes: [*]u8 = @ptrCast(&v);
        \\    bytes[1] = 11;
        \\    bytes[33] = 29;
        \\    return v;
        \\}
        \\export fn start() u8 {
        \\    var v = make() catch return 0;
        \\    v.mark += 1;
        \\    const bytes: [*]const u8 = @ptrCast(&v);
        \\    return v.mark + bytes[1] + bytes[33];
        \\}
    , "start", 42);
}

test "sibling factory array dimensions use each call's captured integer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Tree = struct { slots: [3]Level(";
    const tail =
        \\), single: Level(3),
        \\    fn Level(comptime n: usize) type {
        \\        return struct { x: [1 << n]u16 = @splat(1) };
        \\    }
        \\};
        \\fn width(_: *Tree) usize { return @sizeOf(Tree); }
        \\export fn start() u8 { var v: Tree = undefined; return @intCast(width(&v)); }
    ;
    try tests.checkSource(&s, head ++ "2" ++ tail, "start", 40);
    try tests.checkSource(&s, head ++ "1" ++ tail, "start", 28);
}

test "sibling field factories accept comptime_int dimensions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct {
        \\    a: Row(1),
        \\    b: Row(20),
        \\    fn Row(comptime n: comptime_int) type {
        \\        return struct { data: [n]u16 };
        \\    }
        \\};
        \\export fn start() u8 { return @sizeOf(Pair); }
    , "start", 42);
}

test "sibling field factories resolve captured integer aliases beside tagged slice arrays" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Data = union(enum) { empty, views: [3][]const u8 };
        \\const Pair = struct {
        \\    a: Row(8),
        \\    b: Row(9),
        \\    fn Row(comptime bits: comptime_int) type {
        \\        return struct {
        \\            index: @This().Index,
        \\            data: Data,
        \\            pad: [7]u8,
        \\            const Index = @Int(.unsigned, bits);
        \\        };
        \\    }
        \\};
        \\export fn start() u8 { return @sizeOf(Pair); }
    ;
    // Three slices and the padded tag occupy 56 bytes. Only the second
    // index crosses the next eight-byte boundary with the seven-byte pad.
    try tests.checkSource(&s, source, "start", 64 + 72);
}

test "layout diagnostics count tail padding and the Debug union tag before narrowing" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ "struct { word: u16, data: [4294967293]u8 }", "struct layout requires size 4294967296" },
        .{ "union { word: u64, data: [2147483648]u16 }", "union layout requires size 4294967304" },
    }) |case| {
        const source = "const T = " ++ case[0] ++ ";\nexport fn start() usize { return @sizeOf(T); }";
        try testing.expectError(error.TypeMismatch, s.begin(source, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings(case[1] ++ ", this compiler implementation supports up to 4294967295", d.reason.lowering);
        try testing.expectEqual(1, d.location.line);
        try testing.expectEqual(11, d.location.column);
    }
    try tests.checkSource(&s,
        \\const T = struct { data: [4294967295]u8 };
        \\export fn start() usize { return @sizeOf(T); }
    , "start", 4294967295);
}

test "layout diagnostics distinguish opaque storage from a pointer through an alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const O = opaque {}; const A = O;\n";
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\const T = struct { child: A };
        \\export fn start() u8 { var z: T = undefined; _ = &z; return 0; }
    , "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("cannot directly embed opaque type 'root.O' in struct", d.reason.lowering);
    try testing.expectEqualStrings("opaque types have unknown size", d.notes[0].message);
    try testing.expectEqualStrings("opaque declared here", d.notes[1].message);
    try tests.checkSource(&s, head ++
        \\const T = struct { child: *A };
        \\export fn start() usize { return @sizeOf(T); }
    , "start", 8);
}

test "reflection queries: reject non-container operands at the type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ "hasDecl", "u16", "expected struct, enum, union, or opaque; found 'u16'" },
        .{ "hasDecl", "Alias", "expected struct, enum, union, or opaque; found 'i32'" },
        .{ "hasDecl", "[]u8", "expected struct, enum, union, or opaque; found '[]u8'" },
        .{ "hasField", "bool", "type 'bool' does not support '@hasField'" },
        .{ "hasField", "Alias", "type 'i32' does not support '@hasField'" },
        .{ "hasField", "O", "type 'root.O' does not support '@hasField'" },
        .{ "offsetOf", "Alias", "expected struct type, found 'i32'" },
        .{ "offsetOf", "O", "expected struct type, found 'root.O'" },
        .{ "bitOffsetOf", "f32", "expected struct type, found 'f32'" },
        .{ "bitOffsetOf", "u17", "expected struct type, found 'u17'" },
    }) |case| {
        const prefix = "    _ = @" ++ case[0] ++ "(";
        const source = "const Alias = i32; const O = opaque {};\nexport fn start() u8 {\n" ++ prefix ++ case[1] ++ ", \"x\"); return 0; }";
        const err = if (std.mem.eql(u8, case[0], "hasDecl")) error.ExpectedNamespace else error.TypeMismatch;
        try testing.expectError(err, s.begin(source, "start"));
        const d = s.diagnostic.?;
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings(case[2], d.reason.lowering);
        try testing.expectEqual(3, d.location.line);
        try testing.expectEqual(prefix.len + 1, d.location.column);
        if (std.mem.eql(u8, case[1], "O")) try testing.expectEqualStrings("opaque declared here", d.notes[0].message);
    }
    try tests.checkSource(&s,
        \\const T = extern struct { a: u32, x: u8 };
        \\export fn start() usize {
        \\    if (@hasDecl(anyopaque, "x")) return 1;
        \\    if (@hasDecl(T, "x") or !@hasField(T, "x")) return 0;
        \\    return @offsetOf(T, "x") + @bitOffsetOf(T, "x");
        \\}
    , "start", 36);
}

test "reflection queries: size requires runtime storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ "@TypeOf(null)", "@TypeOf(null)" },
        .{ "comptime_float", "comptime_float" },
        .{ "S", "root.S" },
        .{ "[3]fn (u8) bool", "[3]fn (u8) bool" },
    }) |case| {
        const source = "const S = struct { x: u8, y: type };\nexport fn start() usize {\n    return @sizeOf(" ++ case[0] ++ "); }";
        try testing.expectError(error.TypeMismatch, s.begin(source, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings("no size available for comptime-only type '" ++ case[1] ++ "'", d.reason.lowering);
        try testing.expectEqual(20, d.location.column);
        if (std.mem.eql(u8, case[0], "S")) try testing.expectEqualStrings("struct declared here", d.notes[0].message);
    }
    try tests.checkSource(&s, "export fn start() usize { return @sizeOf([3]*const fn (u8) bool); }", "start", 24);
    try tests.checkSource(&s, "export fn start() usize { return @alignOf(comptime_int); }", "start", 1);
}

test "reflection queries: zero-length arrays need no element storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "export fn start() usize {\n    return @sizeOf([";
    inline for (.{ "fn () void", "fn (u8) bool", "comptime_int", "type" }) |elem| {
        try tests.checkSource(&s, head ++ "0]" ++ elem ++ "); }", "start", 0);
        try testing.expectError(error.TypeMismatch, s.begin(head ++ "1]" ++ elem ++ "); }", "start"));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings("no size available for comptime-only type '[1]" ++ elem ++ "'", d.reason.lowering);
        try testing.expectEqual(20, d.location.column);
    }
    try tests.checkSource(&s, head ++ "2]u32); }", "start", 8);
}

test "reflection queries: an empty array still needs a valid element type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "0", "1" }) |len| {
        const source = "export fn start() usize {\n    return @sizeOf([" ++ len ++ "]noreturn); }";
        try testing.expectError(error.TypeMismatch, s.begin(source, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings("array of 'noreturn' not allowed", d.reason.lowering);
        try testing.expectEqual(2, d.location.line);
        try testing.expectEqual(23, d.location.column);
    }
    const head = "export fn start() usize { return @sizeOf([0]fn (";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "noreturn) void); }", "start"));
    try testing.expectEqualStrings("parameter of type 'noreturn' not allowed", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, head ++ "u8) noreturn); }", "start", 0);
}

test "reflection queries: opaque pointer has no fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const T = opaque {};
        \\export fn start() u8 { var x: u8 = 0; return read(@ptrCast(&x)); }
        \\fn read(p: *T) u8 {
        \\    return p.a;
        \\}
    ;
    try testing.expectError(error.TypeMismatch, s.begin(source, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("type '*root.T' does not support field access", d.reason.lowering);
    try testing.expectEqual(13, d.location.column);
}

test "uninstantiable layout: empty extern and packed unions fail at the declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "extern", "packed" }) |kind| {
        const head = "export fn start() u8 {\n    const U = " ++ kind ++ " union {";
        const tail = "};\n    _ = @as(U, undefined);\n    return 0;\n}";
        try testing.expectError(error.EmptyUnion, s.begin(head ++ tail, "start"));
        const d = s.diagnostic.?;
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings(kind ++ " union has no fields", d.reason.lowering);
        try testing.expectEqual(2, d.location.line);
        try testing.expectEqual(22, d.location.column);
        try tests.checkSource(&s, head ++ " a: u16, b: i16 " ++ tail, "start", 0);
    }
}

test "uninstantiable layout: naming a union does not require storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "extern union", "packed union", "union", "union(enum)" }) |kind| {
        const source = "export fn start() usize { const U = " ++ kind ++ " {}; ";
        try tests.checkSource(&s, source ++ "_ = U; return 0; }", "start", 0);
        try tests.checkSource(&s, source ++ "return @sizeOf(*U); }", "start", 8);
    }
    const tail = "; export fn start() usize { return @sizeOf(?U); }";
    try tests.checkSource(&s, "const U = union {}" ++ tail, "start", 0);
    try tests.checkSource(&s, "const U = union { n: u32 }" ++ tail, "start", 8);
}

test "uninstantiable layout: query points to the type and notes its declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "size", "align" }) |query| {
        const head = "export fn start() usize {\n    return @" ++ query ++ "Of(";
        const message = "no " ++ query ++ " available for uninstantiable type '";
        try testing.expectError(error.TypeMismatch, s.begin(head ++ "noreturn);\n}", "start"));
        try testing.expectEqualStrings(message ++ "noreturn'", s.diagnostic.?.reason.lowering);
        try testing.expectEqual(0, s.diagnostic.?.notes.len);
        inline for (.{
            .{ "union {}", "union" },
            .{ "union(enum(noreturn)) {}", "union" },
            .{ "union(enum) { x: noreturn }", "union" },
            .{ "enum {}", "enum" },
            .{ "struct { a: u32, b: noreturn }", "struct" },
        }) |case| {
            const source = "const T = " ++ case[0] ++ ";\n" ++ head ++ "T);\n}";
            try testing.expectError(error.TypeMismatch, s.begin(source, "start"));
            const d = s.diagnostic.?;
            try testing.expectEqualStrings(message ++ "root.T'", d.reason.lowering);
            try testing.expectEqual(3, d.location.line);
            try testing.expectEqual(16 + query.len, d.location.column);
            try testing.expectEqualStrings(case[1] ++ " declared here", d.notes[0].message);
            try testing.expectEqual(1, d.notes[0].location.line);
            try testing.expectEqual(11, d.notes[0].location.column);
        }
    }
}

test "uninstantiable layout: aliases and nested fields retain the queried type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const E = enum {};\nconst S = struct { field: E };\nconst Alias = S;\n";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "export fn start() usize { return @alignOf(Alias); }", "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("no align available for uninstantiable type 'root.S'", d.reason.lowering);
    try testing.expectEqual(2, d.notes[0].location.line);
}

test "uninstantiable layout: alternatives and indirection still admit values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Unused = extern union {};
        \\const U = union(enum) { x: noreturn, y: u32 };
        \\const E = extern union { a: u32, b: u8 };
        \\const P = packed union { a: u16, b: i16 };
        \\const S = struct { a: u32, b: noreturn };
        \\export fn start() usize {
        \\    return @sizeOf(E) + @alignOf(P) + @sizeOf(U) + @sizeOf(*S) + @sizeOf(?noreturn) + @alignOf(struct {});
        \\}
    , "start", 19);
}

test "layout loop diagnostics follow field edits and ignore unused declarations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Unused = struct { x: Unused };\nconst A = struct {\n    a: ";
    const tail = ",\n};\nexport fn start() usize { return @sizeOf(A); }";
    try testing.expectError(error.UnsupportedSignature, s.begin(head ++ "A" ++ tail, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("type 'root.A' depends on itself for field declared here", d.reason.lowering);
    try testing.expectEqual(3, d.location.line);
    try testing.expectEqual(8, d.location.column);
    try tests.checkSource(&s, head ++ "?*A" ++ tail, "start", 8);
    try testing.expect(s.diagnostic == null);
}

test "discarded packed values report recursive field queries and recover on edit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Bits = packed struct {\n    part: ";
    const tail = ",\n};\ncomptime { _ = @as(Bits, undefined); }\nexport fn start() usize { return @bitSizeOf(Bits); }";
    try testing.expectError(error.UnsupportedExpression, s.begin(head ++ "(T: { _ = @hasField(Bits, \"part\"); break :T void; })" ++ tail, "start"));
    try testing.expectEqualStrings("type 'root.Bits' depends on itself for field query here", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.ExpressionTooDeep, s.begin(head ++ "@Int(.unsigned, @sizeOf(Bits))" ++ tail, "start"));
    try testing.expectEqualStrings("type 'root.Bits' depends on itself for size query here", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, head ++ "@Int(.unsigned, @sizeOf(u32))" ++ tail, "start", 4);
    try testing.expect(s.diagnostic == null);
}

test "runtime storage distinguishes inferred literals from coerced values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "export fn start() u8 { var n";
    const tail = "; _ = &n; return 42; }";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " = 42" ++ tail, "start"));
    try testing.expectEqualStrings("variable of type 'comptime_int' must be const or comptime", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(head.len, s.diagnostic.?.location.column);
    try tests.checkSource(&s, head ++ " = @as(u8, 42)" ++ tail, "start", 42);
}

test "runtime storage follows nested by-value fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Outer = struct { inner: Inner };
        \\const Inner = struct { callback: fn () u8 };
        \\export fn start() u8 { var obj: Outer = undefined; _ = &obj; return 42; }
    ;
    try testing.expectError(error.TypeMismatch, s.begin(source, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("variable of type 'root.Outer' must be const or comptime", d.reason.lowering);
    try testing.expectEqual(1, d.notes[0].location.line);
    try testing.expectEqual(2, d.notes[1].location.line);
    try testing.expectEqualStrings("use '*const fn () u8' for a function pointer type", d.notes[2].message);
}

test "only demanded function types and runtime fields require a complete declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const F = fn () ?*const F;
        \\const Node = struct { next: ?*Node };
        \\const Pair = union { link: *Pair, callback: fn () void };
        \\export fn start() usize {
    ;
    const tail = "return @sizeOf(Node); }";
    try tests.checkSource(&s, head ++ tail, "start", 8);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "var p: Pair = undefined; _ = &p;" ++ tail, "start"));
    try testing.expectEqualStrings("variable of type 'root.Pair' must be const or comptime", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("union requires comptime because of this field", s.diagnostic.?.notes[0].message);
    try testing.expectEqual(3, s.diagnostic.?.notes[0].location.line);
    try tests.checkSource(&s, head ++ tail, "start", 8);
}

test "enum loop only diagnoses a demanded field value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Unused = enum(u8) { bad = Unused.bad };
        \\const E = enum(u8) {
        \\    const n: @typeInfo(E).@"enum".tag_type = 0;
        \\    a =
    ;
    const tail = ", };\nexport fn start() u8 { return @intFromEnum(E.a); }";
    try tests.checkSource(&s, head ++ " if (false) E.missing else 2" ++ tail, "start", 2);
    try testing.expectError(error.DepthExceeded, s.begin(head ++ " E.missing" ++ tail, "start"));
    try testing.expectEqualStrings("type 'root.E' depends on itself for field usage here", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.ExpectedName, s.begin(head ++ " n" ++ tail, "start"));
    try testing.expectEqualStrings("dependency loop with length 3", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(4, s.diagnostic.?.notes.len);
    try tests.checkSource(&s, head ++ " 3" ++ tail, "start", 3);
    try testing.expect(s.diagnostic == null);
}

test "extern layout diagnoses the field type before computing its storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "struct", "union" }) |kind| {
        const head = "const T = extern " ++ kind ++ " {\n    x: ";
        const tail = ",\n};\nexport fn start() usize { return @sizeOf(T); }";
        inline for (.{
            .{ "struct { u32 }", "tuples have no guaranteed in-memory representation" },
            .{ "?[*c]u8", "non-pointer optionals have no guaranteed in-memory representation" },
            .{ "[2]u31", "only integers with 0 or power of two bits are extern compatible" },
            .{ "[]const u8", "slices have no guaranteed in-memory representation" },
            .{ "*const fn () void", "extern function must specify calling convention" },
            .{ "fn () callconv(.c) void", "type has no guaranteed in-memory representation" },
        }) |case| {
            try testing.expectError(error.UnsupportedUnionType, s.begin(head ++ case[0] ++ tail, "start"));
            const d = s.diagnostic.?;
            try testing.expectEqualStrings("extern " ++ kind ++ "s cannot contain fields of type '" ++ case[0] ++ "'", d.reason.lowering);
            try testing.expectEqual(2, d.location.line);
            try testing.expectEqual(8, d.location.column);
            try testing.expectEqual(d.location, d.notes[0].location);
            try testing.expectEqualStrings(case[1], d.notes[0].message);
            if (case[0][0] == 'f') try testing.expectEqualStrings("use '*const ' to make a function pointer type", d.notes[1].message);
        }
        const failure = if (std.mem.eql(u8, kind, "struct")) error.TypeMismatch else error.UnsupportedUnionType;
        try testing.expectError(failure, s.begin(head ++ "extern struct { a: u8 }, y: struct {}" ++ tail, "start"));
        const anon = s.diagnostic.?;
        try testing.expectEqualStrings("extern " ++ kind ++ "s cannot contain fields of type 'root.T__struct_1'", anon.reason.lowering);
        try testing.expectEqualStrings("struct declared here", anon.notes[1].message);
        try tests.checkSource(&s, head ++ "[2]u32" ++ tail, "start", 8);
        try tests.checkSource(&s, head ++ "?[*]u8" ++ tail, "start", 8);
        try tests.checkSource(&s, head ++ "*const fn () callconv(.c) void" ++ tail, "start", 8);
    }
}

test "extern layout distinguishes the field site from its backing type declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const tail = "\nconst T = extern struct {\n    x: E,\n};\ncomptime { _ = @as(T, undefined); }\nexport fn start() u8 { return 0; }";
    try testing.expectError(error.UnsupportedUnionType, s.begin("const E = packed union { bits: u32 };" ++ tail, "start"));
    const packed_diag = s.diagnostic.?;
    try testing.expectEqualStrings("extern structs cannot contain fields of type 'root.E'", packed_diag.reason.lowering);
    try testing.expectEqual(3, packed_diag.location.line);
    try testing.expectEqual(packed_diag.location, packed_diag.notes[0].location);
    try testing.expectEqualStrings("inferred backing integer of packed union has unspecified signedness", packed_diag.notes[0].message);
    try testing.expectEqualStrings("union declared here", packed_diag.notes[1].message);
    try testing.expectEqual(1, packed_diag.notes[1].location.line);
    try testing.expectEqual(18, packed_diag.notes[1].location.column);

    const layout = "\nconst T = extern union { x: E };\nexport fn start() usize { return @sizeOf(T); }";
    try testing.expectError(error.UnsupportedUnionType, s.begin("const E = enum(u31) { a, b };" ++ layout, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("enum tag type 'u31' is not extern compatible", d.notes[0].message);
    try testing.expectEqualStrings("only integers with 0 or power of two bits are extern compatible", d.notes[1].message);
    try testing.expectEqualStrings("enum declared here", d.notes[2].message);
    for (d.notes) |note| {
        try testing.expectEqual(1, note.location.line);
        try testing.expectEqual(11, note.location.column);
    }
    try tests.checkSource(&s, "const E = enum(u8) { a, b };" ++ layout, "start", 1);
    try tests.checkSource(&s, "const E = packed struct(u32) { bits: u32 };" ++ layout, "start", 4);
}

test "an anonymous packed field resolves its enclosing enum during comptime layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Packet = extern struct {
        \\    bits: packed struct(u8) { status: Status, _: u6 = 0 },
        \\    const Status = enum(u2) { idle, busy };
        \\};
        \\comptime {
        \\    const Bits = @typeInfo(Packet).@"struct".field_types[0];
        \\    if (@bitSizeOf(Bits) != 8) @compileError("bad size");
        \\}
        \\export fn start() u8 { return @sizeOf(Packet); }
    , "start", 1);
}

test "layout query selects the platform before a returning fallback" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const builtin = @import("builtin");
        \\fn size() !usize {
        \\    const expected = switch (builtin.cpu.arch) {
        \\        .x86_64, .aarch64 => .{ .size = 32 },
        \\        else => return error.Other,
        \\    };
        \\    return if (@sizeOf(u129) == expected.size) @sizeOf(extern struct { x: u128, y: u8 }) else 0;
        \\}
        \\export fn start() usize { return size() catch 1; }
    , "start", 32);
}

test "layout query reflects a packed field of an undefined file constant" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const data: packed struct { x: u5, y: u3 } = undefined;
        \\export fn start() u8 { return @intFromBool(@TypeOf(&data.y) == *align(1:5:1) const u3); }
    , "start", 1);
}

test "layout query counts anonymous fields containing packed values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn count(v: anytype) usize { return @typeInfo(@TypeOf(v)).@"struct".field_names.len; }
        \\export fn start() usize {
        \\    const T = packed struct { flag: bool = false };
        \\    return count(.{ .p = T{}, .n = 3 });
        \\}
    , "start", 2);
}

test "layout query through local record with recursive union slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = union(enum) { n: i64, children: []const A };
        \\const B = union(enum) { n: i64, children: []const C };
        \\const C = union(enum) { flag: bool, children: []const B };
        \\fn make(comptime U: type) error{Missing}!U {
        \\    var result: ?U = null;
        \\    if (result != null) return error.Missing;
        \\    result = @unionInit(U, "n", 58);
        \\    const saved = result.?;
        \\    result = null;
        \\    if (result != null) return error.Missing;
        \\    return saved;
        \\}
        \\fn size(comptime T: type) usize {
        \\    const info = @typeInfo(T).@"struct";
        \\    const U = info.field_types[0];
        \\    if (info.field_attrs[0].defaultValue(U) != null) return 1;
        \\    const value = make(U) catch return 2;
        \\    if (value.n != 58) return 3;
        \\    return @sizeOf(T);
        \\}
        \\export fn start() usize {
        \\    const R = struct { first: A, second: B };
        \\    return size(R);
        \\}
    , "start", 48);
}

test "layout query reflects recursive union slice children and mutability" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = union(enum) { n: i64, children: []const A };
        \\const B = union(enum) { n: i64, children: []const C };
        \\const C = union(enum) { flag: bool, children: []B };
        \\fn List(comptime T: type) type { return struct { items: []T }; }
        \\fn check(comptime U: type, comptime Child: type, comptime read_only: bool) usize {
        \\    inline for (@typeInfo(U).@"union".field_types, 0..) |T, i| {
        \\        if (i == 1) {
        \\            const ptr = @typeInfo(T).pointer;
        \\            if (ptr.child != Child) return 1;
        \\            if (ptr.attrs.@"const" != read_only) return 2;
        \\            if (@sizeOf(List(ptr.child)) != 16) return 3;
        \\            return @sizeOf(T);
        \\        }
        \\    }
        \\    return 0;
        \\}
        \\export fn start() usize {
        \\    return check(A, A, true) + check(B, C, true) + check(C, B, false);
        \\}
    , "start", 48);
}

test "layout query passes reflected recursive union slice as fallible result type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const U = union(enum) { n: i64, children: []const U };
        \\fn List(comptime Item: type) type {
        \\    return struct {
        \\        fn empty() error{Bad}![]Item { return &[_]Item{}; }
        \\    };
        \\}
        \\fn read(comptime T: type, fail: bool) error{Bad}!T {
        \\    if (fail) return error.Bad;
        \\    return try List(@typeInfo(T).pointer.child).empty();
        \\}
        \\fn run(fail: bool) usize {
        \\    inline for (@typeInfo(U).@"union".field_types, 0..) |T, i| {
        \\        if (i == 1) {
        \\            const items = read(T, fail) catch return 42;
        \\            return items.len;
        \\        }
        \\    }
        \\    return 1;
        \\}
        \\export fn start() usize {
        \\    if (run(false) != 0) return 2;
        \\    return run(true);
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    const before, const after = comptime std.mem.cut(u8, source, "@typeInfo(T).pointer.child").?;
    const other = "const Other = union(enum) { n: i64, children: []const Other };\n";
    try testing.expectError(error.TypeMismatch, s.begin(other ++ before ++ "Other" ++ after, "start"));
}

test "recursive union runtime specializations follow the reflected slice child" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = union(enum) { n: usize, children: []const A };
        \\const B = union(enum) { n: usize, children: []const C };
        \\const C = union(enum) { n: usize, children: []const B };
        \\fn walk(comptime T: type, depth: usize) error{Bad}!T {
        \\    const base: usize = if (T == C) 33 else 1;
        \\    if (depth == 0) return @unionInit(T, "n", base);
        \\    inline for (@typeInfo(T).@"union".field_types, 0..) |F, i| {
        \\        if (i == 1) {
        \\            const child = try walk(@typeInfo(F).pointer.child, depth - 1);
        \\            return @unionInit(T, "n", child.n + 1);
        \\        }
        \\    }
        \\    return error.Bad;
        \\}
        \\export fn start() usize {
        \\    const a = walk(A, 3) catch return 1;
        \\    const b = walk(B, 5) catch return 2;
        \\    return a.n + b.n;
        \\}
    , "start", 42);
}

test "a factory method stores a recursive union through a returned pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = union(enum) { n: usize, children: []const Node };
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        fn first(self: *@This()) *T { return &self.items[0]; }
        \\        fn put(self: *@This(), item: T) void { self.first().* = item; }
        \\    };
        \\}
        \\fn make(n: usize) error{Bad}!Node { return .{ .n = n }; }
        \\export fn start() usize {
        \\    var storage: [1]Node = undefined;
        \\    var list = List(Node){ .items = &storage };
        \\    list.put(make(42) catch return 1);
        \\    return storage[0].n;
        \\}
    , "start", 42);
}

test "layout query returns empty slice of recursive union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: *U };
        \\fn empty(comptime T: type) []T { return &[_]T{}; }
        \\export fn start() usize { return empty(U).len; }
    , "start", 0);
}

test "layout query evaluates sibling calls for static array alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const S = struct {
        \\        fn alignment() usize { return 8; }
        \\        var bytes: [3]u8 align(alignment()) = @splat(7);
        \\        fn read() usize {
        \\            const p: *align(8) [3]u8 = &bytes;
        \\            return @intFromPtr(p) % 8 + p[2];
        \\        }
        \\    };
        \\    return S.read();
        \\}
    , "start", 7);
}

test "layout query aligns destructured arrays independently" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn alignment() usize { return 8; }
        \\export fn start() usize {
        \\    var a: [3]u8 align(4), var b: [3]u8 align(alignment()) = .{ @splat(2), @splat(5) };
        \\    return @intFromPtr(&a) % 4 + @intFromPtr(&b) % 8 + a[0] + b[2];
        \\}
    , "start", 7);
}

test "layout query evaluates ordinary union field alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const S = struct {
        \\        fn alignment() usize { return 8; }
        \\        fn check() usize {
        \\            const U = union { x: [3]u8 align(alignment()) };
        \\            var u: U = .{ .x = @splat(1) };
        \\            return @intFromPtr(&u.x) % 8 + @sizeOf(U);
        \\        }
        \\    };
        \\    return S.check();
        \\}
    , "start", 8);
}

test "namespace field lists follow edits to the reflected struct" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const labels = @typeInfo(Elem).@"struct".field_names;
        \\const types = @typeInfo(Elem).@"struct".field_types;
        \\const attrs = @typeInfo(Elem).@"struct".field_attrs;
        \\fn count() usize {
        \\    return comptime blk: {
        \\        var sizes: [labels.len]usize = undefined;
        \\        for (types, attrs, 0..) |T, attr, i| {
        \\            sizes[i] = @sizeOf(T) + (attr.@"align" orelse @alignOf(T));
        \\        }
        \\        break :blk sizes[0] + sizes[1] + labels.len;
        \\    };
        \\}
    ;
    inline for (.{ false, true }) |nested| {
        const prefix = if (nested) "const Ns = struct {" else "";
        const suffix = body ++ if (nested) "}; export fn start() usize { return Ns.count(); }" else "export fn start() usize { return count(); }";
        try tests.checkSource(&s, prefix ++ "const Elem = struct { a: u8, b: u16 align(4) };" ++ suffix, "start", 10);
        try tests.checkSource(&s, prefix ++ "const Elem = struct { a: u32, b: u8 align(8), c: u8 };" ++ suffix, "start", 20);
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const Elem = enum { a, b };" ++ suffix, "start"));
    }
    const reflected = "const Elem = struct { a: u64, b: Row };" ++ body ++ "export fn start() usize { return count(); }";
    try tests.checkSource(&s, "const Row = struct { data: []const u8, opt: ?struct { cols: []u8 } };" ++ reflected, "start", 66);
    try tests.checkSource(&s, "const Row = struct { data: []const u8, opt: ?struct { n: u64, cols: []u8 } };" ++ reflected, "start", 74);
}

test "a record field uses the nested layout of an imported factory alias across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const state =
        \\const lib = @import("lib.zig");
        \\const List = lib.Table(Row);
        \\view: List.Slice,
        \\offset: usize,
        \\pub fn init() @This() { return .{ .view = undefined, .offset = 30 }; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const State = @import(\"state.zig\"); export fn start() usize { const s = State.init(); return s.view.ptrs.len + s.offset; }" },
        .{ .path = "state.zig", .bytes = state ++ "const Row = struct { a: u8, b: u16 };" },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Elem = switch (@typeInfo(T)) { .@"struct" => T, else => @compileError("wrong") };
        \\        const names = @typeInfo(Elem).@"struct".field_names;
        \\        pub const Slice = struct { ptrs: [names.len][*]u8, len: usize };
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 32);
    files[1].bytes =
        \\const lib = @import("lib.zig");
        \\const Row = struct { a: u8, b: u16, c: u32, d: u64 };
        \\view: lib.Table(Row).Slice,
        \\offset: usize,
        \\pub fn init() @This() { return .{ .view = undefined, .offset = 30 }; }
    ;
    try tests.checkFiles(&s, &files, "start", 34);
    files[1].bytes = state ++ "const Row = struct { a: u8, b: u16, c: u32, comptime { if (@sizeOf(u8) != 1) unreachable; } };";
    try tests.checkFiles(&s, &files, "start", 33);
    files[1].bytes = state ++ "const Row = struct { data: Data, const Index = enum(u32) { _ }; const Data = union { i: Index, pair: struct { Index, Index } }; };";
    try tests.checkFiles(&s, &files, "start", 31);
    files[1].bytes = state ++ "const Row = struct { a: u8, b: u16, c: u32, comptime { unreachable; } };";
    try testing.expectError(error.ReachedUnreachable, s.compileFiles(&files, "start"));
}

test "nested union payload follows a parent declaration across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Node = struct { const Index = ";
    const tail =
        \\; const Data = union { index: Index, byte: u8 }; };
        \\export fn start() usize { return @sizeOf(Node.Data); }
    ;
    try tests.checkSource(&s, head ++ "u16" ++ tail, "start", 4);
    try tests.checkSource(&s, head ++ "u64" ++ tail, "start", 16);
}

test "a nested tagged union field follows its sibling enum's backing type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Reader = struct {
        \\    state: State,
        \\    const Count = enum(
    ;
    const tail =
        \\) { first, _ };
        \\    const State = union(enum) { ready, remaining: Count };
        \\};
        \\const Server = struct { reader: Reader };
        \\fn init() Server { return .{ .reader = .{ .state = .ready } }; }
        \\export fn start() usize {
        \\    const server = init();
        \\    return @sizeOf(@TypeOf(server));
        \\}
    ;
    try tests.checkSource(&s, head ++ "u16" ++ tail, "start", 4);
    try tests.checkSource(&s, head ++ "u64" ++ tail, "start", 16);
}

test "inline union layout follows a qualified enum's backing type locally and through imports" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Token = struct { pub const Tag = enum(";
    const tail =
        \\) { a, b }; };
        \\pub const Entry = struct {
        \\    extra: union { none: void, expected: Token.Tag, offset: u8 } = .{ .none = {} },
        \\    token: u32,
        \\};
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const lib = @import(\"lib.zig\"); export fn start() usize { return @sizeOf(lib.Entry); }" },
        .{ .path = "lib.zig", .bytes = head ++ "u16" ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 8);
    files[1].bytes = head ++ "u64" ++ tail;
    try tests.checkFiles(&s, &files, "start", 24);
    try tests.checkSource(&s, head ++ "u16" ++ tail ++ "export fn start() usize { return @sizeOf(Entry); }", "start", 8);
}

test "mutable record copy follows the slice element alias in its defining file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Buffer = @import("buffer.zig").Buffer;
        \\export fn start() usize {
        \\    var buf = Buffer.init();
        \\    buf.offset += 7;
        \\    return buf.offset;
        \\}
        },
        .{ .path = "buffer.zig", .bytes =
        \\const Word = @import("word.zig").Word;
        \\pub const Buffer = struct {
        \\    data: []Word,
        \\    offset: usize,
        \\    pub fn init() Buffer { return .{ .data = undefined, .offset = 35 }; }
        \\};
        },
        .{ .path = "word.zig", .bytes = "pub const Word = usize;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "mutable copy of an imported file record defers the slice element layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const State = @import("state.zig");
        \\export fn start() usize {
        \\    var state = State.init();
        \\    state.offset += 7;
        \\    return state.offset;
        \\}
        },
        .{ .path = "state.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\meta: lib.Meta,
        \\errors: []const Error,
        \\offset: usize,
        \\const Error = struct { extra: union { none: void, pos: usize } };
        \\pub fn init() @This() { return .{ .meta = undefined, .errors = undefined, .offset = 35 }; }
        },
        .{ .path = "lib.zig", .bytes = "pub const Meta = struct { id: u32 };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "nested result sizes its pointer array from the factory for caller and local bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\fn run(state: *State) u8 {
        \\    state.table.set(41);
        \\    var bytes = [_]u8{ 9, 1, 7, 2, 5, 6 };
        \\    return state.table.read(&bytes);
        \\}
        \\export fn start() u8 { var state: State = undefined; return run(&state); }
        \\
    ;
    const prefix =
        \\pub fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        n: u8,
        \\        const Elem = switch (@typeInfo(T)) { .@"struct" => T, else => @compileError("wrong") };
        \\        const names = @typeInfo(Elem).@"struct".field_names;
        \\        const Slice = struct {
        \\            ptrs: [names.len][*]u8,
        \\            len: u8,
        \\            fn last(self: Slice) Column {
        \\                return .{ .bytes = self.ptrs[self.ptrs.len - 1] };
        \\            }
        \\            const Column = struct { bytes: [*]u8 };
        \\        };
        \\        pub fn set(self: *Self, value: u8) void { self.n = value; }
        \\        fn slice(self: Self, bytes: []u8) Slice {
        \\            var result: Slice = .{ .ptrs = undefined, .len = self.n };
        \\
    ;
    const suffix =
        \\            for (0..result.ptrs.len) |i| {
        \\                result.ptrs[i] = ptr;
        \\                ptr += 2;
        \\            }
        \\            return result;
        \\        }
        \\        pub fn read(self: Self, bytes: []u8) u8 {
        \\            const view = self.slice(bytes);
        \\            const column = view.last();
        \\            return column.bytes[1] + view.len;
        \\        }
        \\    };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "const State = struct { table: lib.Table(struct { id: u64, cost: u32 }) };" },
        .{ .path = "lib.zig", .bytes = prefix ++ "var ptr: [*]u8 = bytes.ptr;" ++ suffix },
    };
    try tests.checkFiles(&s, &files, "start", 43);
    files[0].bytes = root ++ "const State = struct { table: lib.Table(struct { id: u64, cost: u32, tag: u8 }) };";
    try tests.checkFiles(&s, &files, "start", 47);
    files[1].bytes = prefix ++ "var local = [_]u8{ 9, 1, 7, bytes[3], 5, 6 }; var ptr: [*]u8 = &local;" ++ suffix;
    s.gpa.free(try s.compileFiles(&files, "start"));
}

test "inline switch selects the same imported record for size and aligned slice stride" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("types.zig");
        \\fn apply(ctx: anytype, comptime cb: fn (@TypeOf(ctx)) usize) usize {
        \\    const Wrapper = struct {
        \\        sub: @TypeOf(ctx),
        \\        fn invoke(c: @TypeOf(ctx)) usize { return cb(c); }
        \\    };
        \\    const wrapper = Wrapper{ .sub = ctx };
        \\    return Wrapper.invoke(wrapper.sub);
        \\}
        \\fn read(flag: bool, data: []const u8) usize {
        \\    switch (flag) {
        \\        inline true, false => |wide| {
        \\            const T = if (wide) lib.Wide else lib.Small;
        \\            const items: []align(1) const T = @ptrCast(data);
        \\            const Context = struct {
        \\                entries: []align(1) const T,
        \\                fn inspect(ctx: @This()) usize {
        \\                    var copy = ctx.entries[0];
        \\                    copy.n += 1;
        \\                    return copy.n + ctx.entries[0].n + ctx.entries.len;
        \\                }
        \\            };
        \\            const n = apply(@as(Context, .{ .entries = items }), Context.inspect);
        \\            return @sizeOf(T) * 10 + count(T, items) + n;
        \\        },
        \\    }
        \\}
        \\export fn start() usize {
        \\    const data = "\x03\x00\x00\x00abcd";
        \\    return read(true, data) * 100 + read(false, data);
        \\}
    ;
    const prefix = root ++ "\nfn count(comptime T: type, items: []align(";
    const suffix = ") const T) usize { return items.len + items[0].n; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = prefix ++ "1" ++ suffix },
        .{ .path = "types.zig", .bytes =
        \\pub const Wide = extern struct { n: u32, tail: u32 };
        \\pub const Small = extern struct { n: u32 };
        },
    };
    try tests.checkFiles(&s, &files, "start", 9254);
    files[0].bytes = prefix ++ "4" ++ suffix;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a sibling layout query follows edits to its nested union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Outer = struct {
        \\    const Inner = struct { n: usize, u: U, const U = union { small: u8, big:
    ;
    const suffix =
        \\ }; };
        \\    fn size() usize { return @sizeOf(Inner); }
        \\};
        \\export fn start() usize { return Outer.size(); }
    ;
    try tests.checkSource(&s, prefix ++ " usize" ++ suffix, "start", 24);
    try tests.checkSource(&s, prefix ++ " u8" ++ suffix, "start", 16);
}

test "array fields follow sibling scalar aliases across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const R = extern struct {
        \\    x: [31]Word,
        \\    sp: Word,
        \\    const Word = Register;
        \\    const Register =
    ;
    const suffix =
        \\;
        \\};
        \\export fn start() usize { return @offsetOf(R, "sp"); }
    ;
    try tests.checkSource(&s, prefix ++ " u64" ++ suffix, "start", 248);
    try tests.checkSource(&s, prefix ++ " u32" ++ suffix, "start", 124);
    try tests.checkSource(&s, prefix ++ " u64" ++ suffix, "start", 248);
}

test "a factory array uses the full stride of a captured wide integer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Words(comptime T: type, comptime bits: usize) type {
        \\    return extern struct {
        \\        const Mask = T;
        \\        const width = @bitSizeOf(Mask);
        \\        const count = (bits + width - 1) / width;
        \\        masks: [count]Mask,
        \\    };
        \\}
        \\fn size(comptime Set: type) usize { return @sizeOf(Set); }
        \\export fn start() usize { return size(Words(
    ;
    try tests.checkSource(&s, prefix ++ "u64, 129)); }", "start", 24);
    try tests.checkSource(&s, prefix ++ "u128, 129)); }", "start", 32);
    try tests.checkSource(&s, prefix ++ "u128, 0)); }", "start", 0);
}

test "a non-type sibling array element fails only when the layout is needed" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const record = "const R = struct { x: [31]Word, const Word = 5; };";
    try tests.checkSource(&s, record ++ "export fn start() usize { return 17; }", "start", 17);
    try testing.expectError(error.UnsupportedSignature, s.begin(record ++ "export fn start() usize { return @sizeOf(R); }", "start"));
}

test "nested constant calls an outer helper and reads factory options" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { count: usize };
        \\fn Shelf(comptime opt: Options) type {
        \\    return struct {
        \\        fn width() usize { return 3; }
        \\        pub const Row = struct {
        \\            pub const size: usize = 1 + width() * opt.count;
        \\            pub fn bytes() [size]u8 { return @splat(0); }
        \\        };
        \\    };
        \\}
        \\const A = Shelf(.{ .count = 2 });
        \\const B = Shelf(.{ .count = 5 });
        \\export fn start() usize { return A.Row.bytes().len * 10 + B.Row.bytes().len; }
    , "start", 86);
}

test "fixed array result resolves the sibling length in its declaring namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Packet = struct {
        \\    const size = 3;
        \\    fn make() [size]u8 {
        \\        var out: [size]u8 = undefined;
        \\        out[2] = 39;
        \\        return out;
        \\    }
        \\};
        \\export fn start() usize {
        \\    const size = 8;
        \\    const data = Packet.make();
        \\    if (data.len == size) return 1;
        \\    return data.len + data[2];
        \\}
    , "start", 42);
}

test "named array results follow element and length edits with unchanged total size" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("words.zig");
        \\const Mask = lib.Mask;
        \\const Action = struct { mask: Mask, flags: u8 };
        \\fn read(a: Action) usize { return a.mask[1] + a.flags + a.mask.len; }
        \\fn empty() Mask { return lib.empty(); }
        \\export fn start() usize { return read(.{ .mask = empty(), .flags = 7 }); }
    ;
    const words =
        \\pub const Mask = [128 / @bitSizeOf(Word)]Word;
        \\pub fn empty() Mask { return @splat(3); }
        \\const Word =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "words.zig", .bytes = words ++ "c_ulong;" },
    };
    try tests.checkFiles(&s, &files, "start", 12);
    files[1].bytes = words ++ "u32;";
    try tests.checkFiles(&s, &files, "start", 14);
}

test "array field elements follow the array's declaring file across word edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Word = u8;
        \\const Action = struct { mask: @import("mask.zig").Mask, flags: Word };
        \\fn read(a: Action) usize { return a.mask[1] + a.flags + @sizeOf(@import("mask.zig").Mask); }
        \\export fn start() usize { return read(.{ .mask = .{ 512, 31 }, .flags = 3 }); }
    ;
    const mask = "pub const Mask = [2]Word; const Word = ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "mask.zig", .bytes = mask ++ "c_ulong;" },
    };
    try tests.checkFiles(&s, &files, "start", 50);
    files[1].bytes = mask ++ "u16;";
    try tests.checkFiles(&s, &files, "start", 38);
}

test "extern union callback sentinels occupy the pointer word and follow edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Action = struct { pub const Handler = *align(";
    const body =
        \\) const fn (u8) callconv(.c) void;
        \\    pub const Other = *const fn (u32, ?*anyopaque) callconv(.c) void;
        \\    callback: extern union { one: ?Handler, two: ?Other, bits: usize },
        \\    flags: u32,
        \\};
        \\const Codes = struct { pub const choice: ?Action.
    ;
    const suffix =
        \\; };
        \\fn read(a: Action) usize { return a.callback.bits + a.flags; }
        \\export fn start() u8 {
        \\    const a = read(.{ .callback = .{ .one = Codes.choice }, .flags = 4 });
        \\    const b = read(.{ .callback = .{ .two = null }, .flags = 5 });
        \\    return @intCast(a * 7 + b);
        \\}
    ;
    const prefix = head ++ "1" ++ body;
    try tests.checkSource(&s, prefix ++ "Handler = @ptrFromInt(0)" ++ suffix, "start", 33);
    try tests.checkSource(&s, prefix ++ "Handler = @ptrFromInt(1)" ++ suffix, "start", 40);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "Other = @ptrFromInt(1)" ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ "Handler = @ptrFromInt(13)" ++ suffix, "start", 124);
    const aligned = head ++ "8" ++ body;
    try testing.expectError(error.TypeMismatch, s.begin(aligned ++ "Handler = @ptrFromInt(13)" ++ suffix, "start"));
    try tests.checkSource(&s, aligned ++ "Handler = @ptrFromInt(8)" ++ suffix, "start", 89);
}

test "extern union callback sentinel checks distinct aliases across files" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Signal = @import("api.zig").Signal;
        \\const Action = extern struct {
        \\    pub const Handler = *align(1) const fn (Signal) callconv(.c) void;
        \\    slot: extern union { one: ?Handler, bits: usize },
        \\};
        \\export fn start() u8 {
        \\    const a = Action{ .slot = .{ .one = Signal.choice } };
        \\    return @intCast(a.slot.bits + 41);
        \\}
    ;
    const api =
        \\pub const Signal = enum(c_int) {
        \\    foo,
        \\    pub const choice: ?Action.Handler = @ptrFromInt(1);
        \\};
        \\const Other = enum(c_int) { foo };
        \\pub const Action = struct { pub const Handler = *align(
    ;
    const tail = ") callconv(.c) void; };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = api ++ "1) const fn (Signal" ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = api ++ "1) const fn (Other" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = api ++ "8) const fn (Signal" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a typed enum selected by the target chooses the record layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const arch = @import("builtin").cpu.arch;
        \\const Flavor = enum { small, large };
        \\const flavor: Flavor = switch (arch) { .x86_64 =>
    ;
    const tail =
        \\, else => @compileError("wrong target") };
        \\const Header = switch (flavor) {
        \\    .small => extern struct { a: u8 },
        \\    .large => extern struct { a: usize, b: usize },
        \\};
        \\export fn start() usize { return @sizeOf(Header); }
    ;
    try tests.checkSource(&s, head ++ ".large" ++ tail, "start", 16);
    try tests.checkSource(&s, head ++ ".small" ++ tail, "start", 1);
    try testing.expectError(error.MissingMember, s.compile(head ++ ".absent" ++ tail, "start"));
}

test "extern pointer offsets follow qualified lengths and enum backing types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const Limits = struct { pub const count = ";
    const suffix = "; }; pub const Header = extern struct { bytes: [Limits.count]u8, tail: u32 };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() usize {
        \\    const h = @as(*api.Header, @ptrFromInt(4096));
        \\    return @intFromPtr(&h.tail) - 4096;
        \\}
        },
        .{ .path = "api.zig", .bytes = prefix ++ "5" ++ suffix },
    };
    try tests.checkFiles(&s, &files, "start", 8);
    files[1].bytes = prefix ++ "16" ++ suffix;
    try tests.checkFiles(&s, &files, "start", 16);
    files[1].bytes = "const Kind = enum(u16) { a, _ }; pub const Header = extern struct { kind: Kind, tail: u32 };";
    try tests.checkFiles(&s, &files, "start", 4);
    files[1].bytes = "const Word = u64; const Kind = enum(Word) { a, _ }; pub const Header = extern struct { kind: Kind, tail: u32 };";
    try tests.checkFiles(&s, &files, "start", 8);
    files[1].bytes = "const Kind = enum(u3) { a, _ }; pub const Header = extern struct { kind: Kind, tail: u32 };";
    try testing.expectError(error.UnsupportedUnionType, s.beginFiles(&files, "start"));
    try tests.checkSource(&s,
        \\const Message = struct {
        \\    const Header = extern struct { tag: Tag, bytes: u32 };
        \\    const Tag = enum(u32) { a, b };
        \\};
        \\export fn start() usize { return @sizeOf(Message.Header); }
    , "start", 8);
}

test "explicit callback casts in extern initializers preserve addresses and alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const Hooks = struct { const Entry = *";
    const body =
        \\const fn () callconv(.c) void; };
        \\const Dest = extern struct { pad: usize, entry: Hooks.Entry };
        \\fn stub() align(1) callconv(.naked) noreturn { asm volatile ("retq"); }
        \\export fn start() usize {
        \\    const ptr = &stub;
        \\    var dest: Dest = undefined;
        \\    dest = .{ .entry = @ptrCast(ptr), .pad = 71 };
        \\    if (@intFromPtr(dest.entry) != @intFromPtr(ptr)) return 1;
        \\    return dest.pad;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ body, "start", 71);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "align(16) " ++ body, "start"));
}

test "extern union optional callback initializes from a function and checks the alias prototype" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Source = struct { const Fn = *align(1) const fn (";
    const body =
        \\) callconv(.c) u8;
        \\    flags: usize,
        \\    slot: extern union { handler: ?Fn, bits: usize },
        \\};
        \\fn add(x: u32) callconv(.c) u8 { return @intCast(x + 3); }
        \\export fn start() u8 {
        \\    const a = Source{ .flags = 4, .slot = .{ .handler = add } };
        \\    return a.slot.handler.?(39);
        \\}
    ;
    try tests.checkSource(&s, head ++ "u32" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "u64" ++ body, "start"));
}

test "extern initialization copies optional union callbacks and checks the alias prototype" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Hooks = @import("hooks.zig");
        \\const Source = struct {
        \\    const Fn = *align(1) const fn (u32) callconv(.c) void;
        \\    flags: usize,
        \\    slot: extern union { handler: ?Fn, bits: usize },
        \\};
        \\const Dest = extern struct { pad: usize, handler: Hooks.Handler, flags: usize };
        \\fn copy(src: *const Source) usize {
        \\    var dest: Dest = undefined;
        \\    dest = .{ .pad = 71, .handler = src.slot.handler, .flags = src.flags };
        \\    return @intFromPtr(dest.handler) + dest.flags;
        \\}
        \\export fn start() usize {
        \\    const a = Source{ .flags = 4, .slot = .{ .handler = @ptrFromInt(37) } };
        \\    const b = Source{ .flags = 9, .slot = .{ .handler = null } };
        \\    if (copy(&b) != 9) return 1;
        \\    return copy(&a);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "hooks.zig", .bytes = "pub const Handler = ?*align(1) const fn (u32) callconv(.c) void;" },
    };
    try tests.checkFiles(&s, &files, "start", 41);
    files[1].bytes = "pub const Handler = ?*align(1) const fn (u64) callconv(.c) void;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "array field assignment through an optional pointer checks the alias element type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Words = @import("types.zig").Words;
        \\const Source = extern struct { flags: usize, mask: [2]u32 };
        \\const Dest = extern struct { pad: usize, mask: Words, tail: usize };
        \\fn copy(dst: ?*Dest, x: u32) void {
        \\    var src: Source = undefined;
        \\    src = .{ .flags = 7, .mask = .{ x, 41 } };
        \\    if (dst) |out| out.mask = src.mask;
        \\}
        \\export fn start() usize {
        \\    var dest = Dest{ .pad = 17, .mask = .{ 0, 0 }, .tail = 53 };
        \\    copy(&dest, 37);
        \\    copy(null, 5);
        \\    if (dest.mask[0] != 37 or dest.mask[1] != 41 or dest.pad != 17) return 1;
        \\    return dest.tail;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "types.zig", .bytes = "pub const Words = [2]u32;" },
    };
    try tests.checkFiles(&s, &files, "start", 53);
    files[1].bytes = "pub const Words = [2]i32;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "assignment through an optional pointer checks the union callback alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Hooks = @import("hooks.zig");
        \\const Source = extern struct { flags: usize, handler: Hooks.Handler };
        \\const Dest = extern struct {
        \\    const Fn = *align(1) const fn (u32) callconv(.c) void;
        \\    pad: usize,
        \\    slot: extern union { handler: ?Fn, bits: usize },
        \\    tail: usize,
        \\};
        \\fn copy(dst: ?*Dest, bits: usize) void {
        \\    var src: Source = undefined;
        \\    src = .{ .flags = 7, .handler = @ptrFromInt(bits) };
        \\    if (dst) |out| out.slot.handler = src.handler;
        \\}
        \\export fn start() usize {
        \\    var dest = Dest{ .pad = 17, .slot = .{ .handler = null }, .tail = 53 };
        \\    copy(&dest, 37);
        \\    copy(null, 9);
        \\    if (dest.slot.bits != 37) return 1;
        \\    copy(&dest, 0);
        \\    if (dest.slot.bits != 0 or dest.pad != 17) return 2;
        \\    return dest.tail;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "hooks.zig", .bytes = "pub const Handler = ?*align(1) const fn (u32) callconv(.c) void;" },
    };
    try tests.checkFiles(&s, &files, "start", 53);
    files[1].bytes = "pub const Handler = ?*align(1) const fn (u64) callconv(.c) void;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "extern field aliases keep callback slots word-sized and resolve the array in its own scope" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Hooks = @import("hooks.zig");
        \\const Word = u8;
        \\const Action = extern struct {
        \\    handler: Hooks.Handler,
        \\    flags: c_ulong,
        \\    restore: Hooks.Restore,
        \\    mask: Hooks.Mask,
        \\};
        \\export fn start() usize {
        \\    var a: Action = undefined;
        \\    a.flags = 3;
        \\    return @sizeOf(Action) + @sizeOf(@TypeOf(a.mask)) + a.flags;
        \\}
    ;
    const hooks =
        \\pub const Handler = ?*align(1) const fn (u32) callconv(.c) void;
        \\pub const Restore = *const fn () callconv(.c) void;
        \\pub const Mask = [2]Word;
        \\const Word =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "hooks.zig", .bytes = hooks ++ "c_ulong;" },
    };
    try tests.checkFiles(&s, &files, "start", 59);
    files[1].bytes = hooks ++ "u16;";
    try tests.checkFiles(&s, &files, "start", 39);
    files[1].bytes = hooks ++ "u3;";
    try testing.expectError(error.UnsupportedUnionType, s.beginFiles(&files, "start"));
}

test "imported extern record results copy defaulted integer arrays" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("types.zig").Outer.R;
        \\fn make(x: u32) R { return .{ .x = x }; }
        \\export fn start() u32 {
        \\    const r = make(27);
        \\    const data = r.data;
        \\    return r.x + data[0] + data[2];
        \\}
        },
        .{ .path = "types.zig", .bytes =
        \\pub const Outer = struct {
        \\    pub const R = extern struct { x: u32, data: [3]u16 = [3]u16{ 103, 7, 501 } };
        \\};
        },
    };
    try tests.checkFiles(&s, &files, "start", 631);
}

test "field alignment follows layout extrema across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const R = extern struct {
        \\    tag: u8,
        \\    data: u8 align(@max(@alignOf(?*anyopaque),
    ;
    const suffix =
        \\)),
        \\};
        \\export fn start() usize { return @offsetOf(R, "data") + @sizeOf(R); }
    ;
    try tests.checkSource(&s, prefix ++ "4" ++ suffix, "start", 24);
    try tests.checkSource(&s, prefix ++ "16" ++ suffix, "start", 48);
    try tests.checkSource(&s, prefix ++ "@min(64, 2 * @sizeOf(usize), 32)" ++ suffix, "start", 48);
    try tests.checkSource(&s, prefix ++ "4" ++ suffix, "start", 24);
}

test "sibling array aliases retain size and field alignment across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("api.zig").Pending;
        \\export fn start() usize {
        \\    return @sizeOf(R) * 10000 + @alignOf(R) * 100 + @offsetOf(R, "tag");
        \\}
        },
        .{ .path = "api.zig", .bytes = undefined },
    };
    inline for (.{ 7, 3, 3, 7 }, .{ 4, 4, 16, 4 }) |count, alignment| {
        files[1].bytes = std.fmt.comptimePrint(
            \\pub const Pending = struct {{
            \\    tag: u8,
            \\    data: Buffer align(@max(@alignOf(usize), {d})),
            \\    pub const Buffer = [slots]usize;
            \\    const slots = {d};
            \\}};
        , .{ alignment, count });
        const R = struct { tag: u8, data: [count]usize align(@max(@alignOf(usize), alignment)) };
        try tests.checkFiles(&s, &files, "start", @sizeOf(R) * 10000 + @alignOf(R) * 100 + @offsetOf(R, "tag"));
    }
}

test "record layout follows a sibling union folded from scoped result types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api =
        \\pub const Op = union(enum) {
        \\    read: Read, close: Close,
        \\    const Read = struct { const E = error{Failed}; pub const Result = E!
    ;
    const tail =
        \\; };
        \\    const Close = struct { pub const Result = u8; };
        \\    const Tag = @typeInfo(Op).@"union".tag_type.?;
        \\    pub const Output = make: {
        \\        const info = @typeInfo(Op).@"union";
        \\        var types: [info.field_names.len]type = undefined;
        \\        for (info.field_types, &types) |F, *ty| ty.* = F.Result;
        \\        break :make @Union(.auto, Tag, info.field_names, &types, &@splat(.{}));
        \\    };
        \\    pub const Completion = struct { result: Output, marker: u8 };
        \\};
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("api.zig").Op.Completion;
        \\export fn start() usize {
        \\    return @sizeOf(R) * 10000 + @alignOf(R) * 100 + @offsetOf(R, "marker");
        \\}
        },
        .{ .path = "api.zig", .bytes = undefined },
    };
    inline for (.{ u32, u64, u32 }) |T| {
        files[1].bytes = api ++ @typeName(T) ++ tail;
        const R = struct { result: union(enum) { read: error{Failed}!T, close: u8 }, marker: u8 };
        try tests.checkFiles(&s, &files, "start", @sizeOf(R) * 10000 + @alignOf(R) * 100 + @offsetOf(R, "marker"));
    }
}

test "by-value records follow an imported union tag across the zero-bit boundary" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("options.zig").Options;
        \\fn read(r: R) usize { return r.port; }
        \\export fn start() usize {
        \\    const r: R = .{ .port = 37, .end = 9 };
        \\    return @sizeOf(R) * 1000000 + @alignOf(R) * 100000 + @offsetOf(R, "port") * 10000 +
        \\        @offsetOf(R, "buf") * 1000 + @offsetOf(R, "kind") * 100 + @offsetOf(R, "end") + read(r);
        \\}
        },
        .{ .path = "options.zig", .bytes =
        \\const Address = @import("address.zig").Address;
        \\const capacity = 254;
        \\pub const Options = struct { port: u16, buf: ?*[capacity]u8 = null, kind: ?Address.Kind = null, end: u8 };
        },
        .{ .path = "address.zig", .bytes = undefined },
    };
    inline for (.{ true, false, true }) |two| {
        files[2].bytes = "pub const Address = union(enum) { a: u64, " ++ (if (two) "b: u32," else "") ++
            "pub const Kind = @typeInfo(Address).@\"union\".tag_type.?; };";
        const Kind = if (two) enum { a, b } else enum { a };
        const R = struct { port: u16, buf: ?*[254]u8, kind: ?Kind, end: u8 };
        try tests.checkFiles(&s, &files, "start", @sizeOf(R) * 1000000 + @alignOf(R) * 100000 + @offsetOf(R, "port") * 10000 +
            @offsetOf(R, "buf") * 1000 + @offsetOf(R, "kind") * 100 + @offsetOf(R, "end") + 37);
    }
}

test "field layout follows the type of a selected typed null" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Stats = @import("stats.zig").Stats;
        \\export fn start() usize {
        \\    if (@offsetOf(Stats, "usage") != 0) return 0;
        \\    return @sizeOf(Stats) * 10000 + @alignOf(Stats) * 100 + @offsetOf(Stats, "flag");
        \\}
        },
        .{ .path = "stats.zig", .bytes =
        \\const native_os = @import("builtin").os.tag;
        \\const api = @import("api.zig");
        \\pub const Stats = struct {
        \\    flag: bool,
        \\    usage: @TypeOf(initial) = initial,
        \\    const initial = switch (native_os) {
        \\        .linux, .freebsd => @as(?api.Usage, null),
        \\        else => {},
        \\    };
        \\};
        },
        .{ .path = "api.zig", .bytes =
        \\const Time = extern struct { seconds: i64, micros: i64 };
        \\pub const Usage = extern struct { time: Time, pages: [3]u32 = @splat(0) };
        },
    };
    try tests.checkFiles(&s, &files, "start", 48 * 10000 + 8 * 100 + 40);
    files[2].bytes = "pub const Usage = extern struct { pages: u16 };";
    try tests.checkFiles(&s, &files, "start", 6 * 10000 + 2 * 100 + 4);
    files[0].bytes =
        \\const Stats = @import("stats.zig").Stats;
        \\fn make(flag: bool) Stats { return .{ .flag = flag }; }
        \\export fn start() u8 {
        \\    const stats = make(true);
        \\    if (stats.usage != null or !stats.flag) return 1;
        \\    return 42;
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "error union layout includes each nested error code" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    if (@alignOf(anyerror!noreturn) != @alignOf(anyerror)) return 1;
        \\    if (@alignOf(anyerror!anyerror!noreturn) != @alignOf(anyerror)) return 2;
        \\    if (@sizeOf(anyerror!anyerror!noreturn) != 4) return 3;
        \\    if (@alignOf(anyerror!u64) != 8) return 4;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { return @alignOf(anyerror!anyerror); }", "start"));
}

test "captured records keep their identity and defaults in stored arrays and fixed fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const A = struct { x: u8 = 7 };
        \\    const B = struct { x: u8 = 7 };
        \\    const R = struct { values: [2]A, comptime tag: A =
    ;
    const init = "{}, other: B }; const r = R{ .values = .{ .{}, .{ .x = 21 } }, .other = .{}, .tag = ";
    const tail = " }; if (@sizeOf(R) != 3) return 0; return r.values[0].x + r.values[1].x + r.tag.x + r.other.x; }";
    try tests.checkSource(&s, head ++ "A" ++ init ++ "A{ .x = 7 }" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "A" ++ init ++ "A{}" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "B" ++ init ++ "A{ .x = 7 }" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "A" ++ init ++ "B{ .x = 7 }" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "A" ++ init ++ "A{ .x = 8 }" ++ tail, "start"));
}

test "fixed fields have no storage and writes must preserve their value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const R = struct { x: u8, comptime k: u64 = 37 }; export fn start() u8 { ";
    const init = "var r: R = .{ .x = 5, .k = 37 }; ";
    try tests.checkSource(&s, head ++ init ++
        \\r.k = 37;
        \\if (@sizeOf(R) != 1 or @alignOf(R) != 1) return 1;
        \\return r.x + @as(u8, @intCast(r.k)); }
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const r: R = .{ .x = 5, .k = 38 }; return r.x; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ init ++ "r.k = 38; return r.x; }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(head ++ init ++ "r.k = r.x; return r.x; }", "start"));
}

test "a reflected comptime field accepts only its default without touching storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const R = struct { comptime k: f32 = 1.5, x: u8 };
        \\export fn start() u8 {
        \\    var r: R = .{ .x = 42 };
        \\    const info = @typeInfo(R).@"struct";
        \\    if (info.field_attrs[0].defaultValue(f32)) |v| @field(&r, info.field_names[0]) =
    ;
    const tail = "; return r.x; }";
    try tests.checkSource(&s, head ++ " v" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " v + 1" ++ tail, "start"));
}

test "a reflected nested slice field borrows the table and its rows" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const R = struct { rows: []const []const u8 };
        \\const Index = enum(u32) { root, _ };
        \\fn set(out: anytype) void {
        \\    if (@TypeOf(out.*) == Index) unreachable;
    ;
    const tail =
        \\}
        \\export fn start() u8 {
        \\    var r: R = undefined;
        \\    set(&@field(r, "rows"));
        \\    return r.rows[1][0];
        \\}
    ;
    try tests.checkSource(&s, head ++ "out.* = &.{ \"A\", \"B\" };" ++ tail, "start", 'B');
    s.gpa.free(try s.compile(head ++ "var rows = [_][]const u8{ \"A\", \"B\" }; out.* = &rows;" ++ tail, "start"));
}

test "fixed aggregates compare in logical order including subfield writes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const T = struct { a: u32, b: u8 };
        \\const R = struct { comptime first: [2]u32 = [2]u32{ 1, 2 }, comptime second: T = T{ .a = 3, .b = 4 }, data: u8 };
        \\export fn start() u8 {
        \\    var r: R = .{ .data = 36, .first = .{ 1, 2 }, .second = .{ .a = 3, .b = 4 } };
    ;
    try tests.checkSource(&s, head ++
        \\    r.first = [2]u32{ 1, 2 };
        \\    r.second = T{ .b = 4, .a = 3 };
        \\    r.first[1] = 2;
        \\    r.second.b = 4;
        \\    return r.data + @as(u8, @intCast(r.first[1])) + r.second.b;
        \\}
    , "start", 42);
    inline for (.{ "r.first = [2]u32{ 2, 1 }", "r.second = T{ .b = 3, .a = 4 }", "r.first[1] = 1", "r.second.b = 3" }) |store| {
        try testing.expectError(error.TypeMismatch, s.begin(head ++ store ++ "; return r.data; }", "start"));
    }
}

test "fixed callbacks compare targets even when signatures and results agree" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const R = struct {
        \\        comptime f: fn () u8 = one,
        \\        comptime ptr: *const fn () u8 = one,
        \\        fn one() u8 { return 21; }
        \\        fn other() u8 { return 21; }
        \\    };
        \\    if (@sizeOf(R) != 0) return 1;
        \\    const r: R = .{ .ptr = R.
    ;
    const tail = " }; return r.f() + (r.ptr)(); }";
    try tests.checkSource(&s, head ++ "one" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "other" ++ tail, "start"));
}

test "captured array elements preserve defaults and order through concatenation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Item = struct { x: u8 = 9, y: u32 = 55, comptime k: u64 = 7 };
        \\    const Batch = struct { items: [3]Item };
        \\    const b = Batch{ .items = .{Item{ .x = 24 }} ++ @as([2]Item, @splat(.{})) };
        \\    if (@sizeOf(Batch) != 24 or b.items[0].x != 24 or b.items[2].k != 7 or b.items[1].y != 55) return 1;
        \\    return b.items[0].x + b.items[1].x + b.items[2].x;
        \\}
    , "start", 42);
}

test "local array fields distinguish equal-layout record types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const A = struct { x: u8 };
        \\    const B = struct { x: u8 };
        \\    const Pair = struct { items: [2]A, other: B };
        \\    const p = Pair{ .other = .{ .x = 4 }, .items = .{ .{ .x = 1 },
    ;
    const tail = "{ .x = 38 } } }; return p.other.x + p.items[1].x; }";
    try tests.checkSource(&s, head ++ "A" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "B" ++ tail, "start"));
}

test "a method's local record follows its parent closure for element and extent" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "export fn start() u8 { const Item = struct { x: ";
    const tail =
        \\ };
        \\    const Scope = struct {
        \\        fn run() u8 {
        \\            const Batch = struct { items: [@sizeOf(Item)]Item };
        \\            const b = Batch{ .items = undefined };
        \\            return @sizeOf(Batch) + b.items.len;
        \\        }
        \\    };
        \\    return Scope.run();
        \\}
    ;
    try tests.checkSource(&s, head ++ "u16" ++ tail, "start", 6);
    try tests.checkSource(&s, head ++ "u32" ++ tail, "start", 20);
}

test "local array and slice fields follow the captured record across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "export fn start() u8 { const Item = struct { x: ";
    const tail =
        \\ };
        \\    const Batch = struct { items: [3]Item, view: []const Item };
        \\    const b = Batch{ .items = undefined, .view = &.{Item{ .x = 7 }} };
        \\    return @sizeOf(Batch) + @as(u8, @intCast(b.view[0].x));
        \\}
    ;
    try tests.checkSource(&s, head ++ "u8" ++ tail, "start", 31);
    try tests.checkSource(&s, head ++ "u32" ++ tail, "start", 39);
}

test "anonymous local storage follows imported value, pointer and slice fields across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\pub const Cell = extern struct { n: u32, value: u16 };
        \\pub const Batch = struct { value: u32 };
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const types = @import("types.zig");
        \\const Config = types.Config;
        \\fn run(config: Config, b: *types.Batch) usize {
        \\    var buffer: [3]types.Cell = undefined;
        \\    var storage: struct {
        \\        config: Config,
        \\        batch: *types.Batch,
        \\        slice: []types.Cell,
        \\        len: u32,
        \\    } = .{ .config = config, .batch = b, .slice = &buffer, .len = 0 };
        \\    storage.len = storage.config.value;
        \\    storage.slice[1].n = 20;
        \\    return @sizeOf(@TypeOf(storage)) + buffer[1].n + storage.len + storage.slice.len;
        \\}
        \\export fn start() usize {
        \\    var b = types.Batch{ .value = 4 };
        \\    return run(.{ .value = 19 }, &b);
        \\}
        },
        .{ .path = "types.zig", .bytes = types ++ "pub const Config = struct { value: u32 };" },
    };
    try tests.checkFiles(&s, &files, "start", 74);
    files[1].bytes = types ++ "pub const Config = struct { value: u32, extra: u64 = 0 };";
    try tests.checkFiles(&s, &files, "start", 90);
}

test "layout-only records resolve sibling types and selected storage before assigning offsets" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api = "pub const Fail = error{Oops}; pub const Tables = struct { pub const Word = @import(\"word.zig\").Word; }; ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const enabled = true;
        \\const absent = @TypeOf(api.read) == void and enabled;
        \\const Extra = if (absent) struct { n: u64 } else struct {};
        \\const Data = [2 * api.Tables.Word.width]u8;
        \\const R = struct {
        \\    const Flag = struct { x: bool = false };
        \\    const Err = error{Missing};
        \\    data: Data,
        \\    flag: Flag = .{},
        \\    extra: Extra,
        \\    status: ?Err = null,
        \\    result: api.Fail!u32,
        \\    guard: if (enabled) u8 else void,
        \\};
        \\export fn start() usize {
        \\    return @sizeOf(R) * 10000 + @alignOf(R) * 100 + @offsetOf(R, "flag");
        \\}
        },
        .{ .path = "api.zig", .bytes = undefined },
        .{ .path = "word.zig", .bytes = undefined },
    };
    inline for (.{ false, true, true }, .{ 7, 7, 11 }) |absent, width| {
        files[1].bytes = api ++ if (absent) "pub const read = {};" else "pub fn read() void {}";
        files[2].bytes = "pub const Word = Make(8); fn Make(comptime n: usize) type { return struct { pub const value = n; pub const width = " ++ std.fmt.comptimePrint("{d}", .{width}) ++ "; }; }";
        const R = struct {
            data: [2 * width]u8,
            flag: struct { x: bool },
            extra: if (absent) struct { n: u64 } else struct {},
            status: ?error{Missing},
            result: error{Oops}!u32,
            guard: u8,
        };
        try tests.checkFiles(&s, &files, "start", @sizeOf(R) * 10000 + @alignOf(R) * 100 + @offsetOf(R, "flag"));
    }
}

test "labeled field type aliases select the first matching guard in their own scope" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 { return @sizeOf(lib.R) + @alignOf(lib.R); }
        },
        .{ .path = "lib.zig", .bytes =
        \\const config = @import("config.zig");
        \\pub const R = struct {
        \\    flag: u8 = 0,
        \\    state: State,
        \\    const Word = u16;
        \\    const wide = config.wide;
        \\    const State = pick: {
        \\        if (wide) break :pick config.Word;
        \\        if (config.enabled) break :pick Word;
        \\        break :pick void;
        \\    };
        \\};
        },
        .{ .path = "config.zig", .bytes = "pub const wide = false; pub const enabled = false;" },
    };
    try tests.checkFiles(&s, &files, "start", 2);
    files[2].bytes = "pub const wide = false; pub const enabled = true;";
    try tests.checkFiles(&s, &files, "start", 6);
    files[2].bytes = "pub const wide = true; pub const Word = u64;";
    try tests.checkFiles(&s, &files, "start", 24);
}

test "conditional field layout follows type and membership edits in the declaring file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 { return @sizeOf(lib.R) + @alignOf(lib.R); }
        },
        .{ .path = "lib.zig", .bytes =
        \\const api = @import("api.zig");
        \\const enabled = api.Kind != void and @hasField(api.Kind, "ready");
        \\pub const R = struct { flag: u8, state: if (enabled) api.State else void };
        },
        .{ .path = "api.zig", .bytes = "pub const Kind = void;" },
    };
    try tests.checkFiles(&s, &files, "start", 2);
    const enabled = "pub const Kind = enum { ready }; ";
    files[2].bytes = enabled ++ "pub const State = struct { n: u64 };";
    try tests.checkFiles(&s, &files, "start", 24);
    files[2].bytes = enabled ++ "pub const State = struct { n: u16 };";
    try tests.checkFiles(&s, &files, "start", 6);
    files[2].bytes = "pub const Kind = enum { pending };";
    try tests.checkFiles(&s, &files, "start", 2);
    files[1].bytes =
        \\const api = @import("api.zig");
        \\pub const R = struct { flag: u8 = 0, state: if (void == api.Kind) void else api.State };
    ;
    files[2].bytes = "pub const Kind = void;";
    try tests.checkFiles(&s, &files, "start", 2);
    files[2].bytes = enabled ++ "pub const State = struct { n: u32 };";
    try tests.checkFiles(&s, &files, "start", 12);
}

test "nested sentinel array fields replay the defining namespace's length and sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const limit = 1;
        \\export fn start() u8 {
        \\    return @sizeOf(lib.Parent.Child) * 10 + @alignOf(lib.Parent.Child);
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\const cfg = @import("cfg.zig");
        \\pub const Parent = struct {
        \\    pub const Child = struct {
        \\        bytes: [limit:end]u16,
        \\        const limit = if (@TypeOf(cfg.count) == void) 0 else cfg.count - 1;
        \\        const end = cfg.last + 1;
        \\    };
        \\};
        },
        .{ .path = "cfg.zig", .bytes = "pub const count = 7; pub const last = 4;" },
    };
    try tests.checkFiles(&s, &files, "start", 142);
    files[2].bytes = "pub const count = 7; pub const last = 2 + 2;";
    try tests.checkFiles(&s, &files, "start", 142);
    try testing.expectEqual(1, s.committed.?.reused);
    files[2].bytes = "pub const count = 7; pub const last = 5;";
    try tests.checkFiles(&s, &files, "start", 142);
    try testing.expectEqual(0, s.committed.?.reused);
    files[2].bytes = "pub const count = {}; pub const last = 4;";
    try tests.checkFiles(&s, &files, "start", 22);
    files[2].bytes = "pub const count = 3; pub const last = 4;";
    try tests.checkFiles(&s, &files, "start", 62);
    files[2].bytes = "pub const count = 3; pub const last = 65535;";
    try testing.expectError(error.OutOfRange, s.beginFiles(&files, "start"));
}

test "a file record counts its literal sentinel after a computed length" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const R = struct {
        \\    bytes: [limit:0]u8,
        \\    const limit = count - 1;
        \\};
        \\export fn start() u8 { return @sizeOf(R); }
    ;
    try tests.checkSource(&s, source ++ "const count = 9;", "start", 9);
    try tests.checkSource(&s, source ++ "const count = 1;", "start", 1);
}

test "file-level field alias selects void without demanding the other arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib =
        \\const api = @import("api.zig");
        \\const needed = switch (@import("builtin").os.tag) { .netbsd, .illumos => true, else => false };
        \\const Extra = if (needed) api.Missing else void;
        \\const Flag = if (api.enabled) api.Word else void;
        \\pub const R = struct { n: u8 = 0, extra: Extra, flag: Flag };
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 { return @sizeOf(lib.R) + @alignOf(lib.R); }
        },
        .{ .path = "lib.zig", .bytes = lib },
        .{ .path = "api.zig", .bytes = "pub const enabled = false;" },
    };
    try tests.checkFiles(&s, &files, "start", 2);
    files[2].bytes = "pub const enabled = true; pub const Word = u32;";
    try tests.checkFiles(&s, &files, "start", 12);
    files[2].bytes = "pub const enabled = true; pub const Word = u16;";
    try tests.checkFiles(&s, &files, "start", 6);
    files[2].bytes = "pub const enabled = false;";
    try tests.checkFiles(&s, &files, "start", 2);
}

test "a slice of a pointed union record writes through to its array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Body = extern struct { tag: u16, data: [4]u8 };
        \\const U = extern union { body: Body, raw: u64 };
        \\fn fill(u: *U, src: []const u8) void {
        \\    u.body.tag = 31;
        \\    const n = src.len;
        \\    @memcpy(u.body.data[0..n], src[0..]);
        \\    if (n < u.body.data.len) u.body.data[n] = 9;
        \\}
        \\export fn start() u32 {
        \\    var u: U = undefined;
        \\    fill(&u, "abc");
        \\    const data = u.body.data;
        \\    return @as(u32, data[0]) * 10000 + @as(u32, data[2]) * 100 + data[3];
        \\}
    ;
    try tests.checkSource(&s, source, "start", 979909);
}

test "extern union storage follows qualified record payloads across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const U = extern union { small: u8, full: api.Header.Body };
        \\export fn start() usize {
        \\    const u = U{ .small = 7 };
        \\    return @sizeOf(U) * 1000 + @alignOf(U) * 100 + @as(usize, u.small);
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub const Header = extern struct { pub const Body = extern struct { tag: u16 = 0, data: [9]u8 }; };" },
    };
    try tests.checkFiles(&s, &files, "start", 12207);
    files[1].bytes = "pub const Header = extern struct { pub const Body = extern struct { tag: u32, data: [13]u8 }; };";
    try tests.checkFiles(&s, &files, "start", 20407);
    files[1].bytes = "pub const Header = extern struct { pub const Body = struct { tag: u32 }; };";
    try testing.expectError(error.UnsupportedUnionType, s.compileFiles(&files, "start"));
}

test "record byte array field snapshots integer arrays at their full width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\export fn start() u8 {
        \\    var words = [_]u16{ 0x1203, 4, 5, 6, 7, 8, 9, 0x150a };
        \\    const packet = Packet{ .bytes = @bitCast(words) };
        \\    words[0] = 0;
        \\    return packet.bytes[0] + packet.bytes[1] + packet.bytes[15];
        \\}
    ;
    try tests.checkSource(&s, "const Packet = struct { bytes: [16]u8 };\n" ++ body, "start", 42);
    try testing.expectError(error.InvalidBitCast, s.begin("const Packet = struct { bytes: [17]u8 };\n" ++ body, "start"));
}

test "inline extern union bitcast copies the sentinel and preserves adjacent fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const R = @import("api.zig").Request;
        \\const Name = @import("api.zig").Name;
        \\fn read(name: *const Name) usize {
        \\    var r: R = .{ .pre = 3, .head = .{ .bytes = @bitCast(name.bytes) }, .body = undefined, .post = 7 };
        \\    r.body.value = 13;
        \\    return @as(usize, r.head.bytes[0]) + r.head.bytes[3] + r.head.bytes[4] + r.body.value + r.pre + r.post;
        \\}
        \\export fn start() usize {
        \\    const name = Name{ .bytes = .{ 11, 2, 3, 17 } };
        \\    return read(&name) + @sizeOf(R) * 10000 + @offsetOf(R, "body") * 100;
        \\}
    ;
    const prefix =
        \\const Map = extern struct { a: u64, b: u32 };
        \\pub const Name = struct { bytes: [n:9]u8, pub const n = @import("limits.zig").size; };
        \\pub const Request = extern struct {
        \\    pre: u8,
        \\    head: extern union { bytes: [len]u8 },
        \\    body: extern union { map: Map, value: u32 },
        \\    post: u8,
        \\};
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = prefix ++ "const len = 5;" },
        .{ .path = "limits.zig", .bytes = "pub const size = 4;" },
    };
    try tests.checkFiles(&s, &files, "start", 320860);
    files[1].bytes = prefix ++ "const len = 6;";
    try testing.expectError(error.InvalidBitCast, s.compileFiles(&files, "start"));
}

test "inline extern unions lay out named records, backed flags and nullable many pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Flags = packed struct(u16) { bits: u16 };
        \\const Entry = extern struct { a: u32, b: u32, c: u32 };
        \\pub const Request = extern struct {
        \\    head: extern union { flags: Flags, byte: u8 },
        \\    code: u8,
        \\    body: extern union { item: Entry, data:
    ;
    const suffix = " }, tail: u8 };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("api.zig").Request;
        \\export fn start() usize { return @sizeOf(R) * 10000 + @offsetOf(R, "code") * 100 + @offsetOf(R, "tail"); }
        },
        .{ .path = "api.zig", .bytes = prefix ++ "?[*]u8" ++ suffix },
    };
    try tests.checkFiles(&s, &files, "start", 320224);
    inline for (.{ "?[*]allowzero u8", "?[*c]u8", "?*allowzero u8", "?[]u8" }) |invalid| {
        files[1].bytes = prefix ++ invalid ++ suffix;
        try testing.expectError(error.UnsupportedUnionType, s.compileFiles(&files, "start"));
    }
}

test "selected record includes optional callbacks, computed array and target switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const arch = @import("builtin").cpu.arch;
        \\const Word = u32;
        \\const Mask = [bits / @bitSizeOf(Word)]Word;
        \\const Action = struct {
        \\    const Handler = *align(1) const fn (u8) callconv(.c) void;
        \\    const Other = *const fn (u32, ?*anyopaque) callconv(.c) void;
        \\    callback: extern union { one: ?Handler, two: ?Other },
        \\    mask: Mask,
        \\    flags: switch (arch) { .x86_64 => u64, else => u16 },
        \\};
        \\pub const R = struct { action: if (disabled) void else Action };
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const lib = @import(\"lib.zig\"); export fn start() u8 { return @sizeOf(lib.R); }" },
        .{ .path = "lib.zig", .bytes = source ++ "const disabled = false; const bits = 96;" },
    };
    try tests.checkFiles(&s, &files, "start", 32);
    files[1].bytes = source ++ "const disabled = false; const bits = 32;";
    try tests.checkFiles(&s, &files, "start", 24);
    files[1].bytes = source ++ "const disabled = true; const bits = 32;";
    try tests.checkFiles(&s, &files, "start", 0);
    try tests.checkSource(&s, source ++ "const disabled = false; const bits = 96; export fn start() u8 { return @sizeOf(R); }", "start", 32);
}

test "record field alignment changes borrow type even when offsets and stride stay fixed" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const R = struct { k: u64, x: u8 align(64), y: u16";
    const body =
        \\ };
        \\export fn start() u8 {
        \\    var r: R = undefined;
        \\    r.x = 100;
        \\    if (@sizeOf(R) != 64 or @offsetOf(R, "k") != 8 or @offsetOf(R, "y") != 16) return 1;
        \\    if (@TypeOf(&r.x) != *align(64) u8 or @intFromPtr(&r.x) % 64 != 0) return 2;
        \\    if (@TypeOf(&r.y) == *align(2) u16) return 42;
        \\    return r.x;
        \\}
    ;
    try tests.checkSource(&s, head ++ body, "start", 100);
    try tests.checkSource(&s, head ++ " align(2)" ++ body, "start", 42);
}

test "zero-bit extern defaults keep ABI offsets and logical array lengths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const R = extern struct { a: u8, b: void = {}, c: u0 = 0, pad: [0]u32 = .{}, e: [";
    const suffix =
        \\]void = @splat({}), f: u16 };
        \\export fn start() usize {
        \\    var r: R = .{ .a = 1, .f = 3 };
        \\    if (@sizeOf(R) != 8 or @alignOf(R) != 4) return 1;
        \\    if (@offsetOf(R, "b") != 1 or @offsetOf(R, "c") != 1) return 2;
        \\    if (@offsetOf(R, "pad") != 4 or @offsetOf(R, "f") != 4) return 3;
        \\    if (@intFromPtr(&r.e) - @intFromPtr(&r) != 4) return 4;
        \\    return r.e.len;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "12" ++ suffix, "start", 12);
    try tests.checkSource(&s, prefix ++ "128" ++ suffix, "start", 128);
    const bad =
        \\const R = extern struct { bad: struct {} = .{} };
        \\export fn start() u8 { var r: R = .{}; _ = &r; return 0; }
    ;
    try testing.expectError(error.TypeMismatch, s.begin(bad, "start"));
    const span = s.diagnostic.?.span;
    try testing.expectEqualStrings("struct {}", bad[span.start..span.end]);
}

test "a defaulted empty array shares its padded extern offset with the next field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const R = extern struct { x: u8, pad: [0]u32 = .{}, y: u16 };
    ;
    try tests.checkSource(&s, head ++
        \\    var r: R = .{ .x = 13, .y = 29 };
        \\    var v: void align(32) = {};
        \\    if (@intFromPtr(&v) % 32 != 0 or @sizeOf(R) != 8) return 1;
        \\    if (@intFromPtr(&r.pad) - @intFromPtr(&r) != 4) return 2;
        \\    if (@intFromPtr(&r.y) != @intFromPtr(&r.pad)) return 3;
        \\    if (@as(*R, @fieldParentPtr("pad", &r.pad)) != &r) return 4;
        \\    return r.x + @as(u8, @intCast(r.y));
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\    var other: [1]u32 = .{0};
        \\    const p: *R = @fieldParentPtr("pad", &other);
        \\    return p.x;
        \\}
    , "start"));
}

test "copying a nested unaligned field preserves bytes without strengthening its borrow" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn read(x: *u16) u8 { return @truncate(x.*); }
        \\export fn start() u8 {
        \\    const T = struct { a: u8, b: struct { c: u16 align(1) } };
        \\    const init: T = .{ .a = 9, .b = .{ .c = 0x122a } };
        \\    var t: T = init;
    ;
    try tests.checkSource(&s, head ++
        \\    if (@sizeOf(T) != 3 or @TypeOf(&t.b.c) != *align(1) u16) return 1;
        \\    if (t.a != 9 or t.b.c != 0x122a) return 2;
        \\    t.b.c = 0;
        \\    return @truncate(init.b.c);
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "return read(&t.b.c); }", "start"));
}

test "record parameters weaken field borrows without changing the returned value layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const R = extern struct { x: u32 };
        \\fn natural(p: *R) R { return p.*; }
        \\fn read(p: *align(1) R) R {
    ;
    const suffix =
        \\}
        \\export fn start() u8 {
        \\    var buf: [5]u8 align(4) = .{ 9, 42, 3, 4, 5 };
        \\    const r = read(@ptrCast(buf[1..]));
        \\    if (@alignOf(R) != 4 or r.x != 0x0504032a) return 1;
        \\    return @truncate(r.x);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "if (@TypeOf(&p.x) != *align(1) u32) unreachable; return p.*;" ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "return natural(p);" ++ suffix, "start"));
}

test "record parameter alignment strengthens only fields at compatible offsets" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const R = extern struct { a: u32, b: u32 };
        \\fn read(p: *align(16) R) u32 {
        \\    if (@TypeOf(&p.a) != *align(16) u32 or @TypeOf(&p.b) != *align(4) u32) unreachable;
        \\    return p.b;
        \\}
        \\export fn start() u32 { var r: R
    ;
    const tail = " = .{ .a = 1, .b = 42 }; return read(&r); }";
    try tests.checkSource(&s, head ++ " align(16)" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " align(8)" ++ tail, "start"));
}

test "an extern field override places the full payload at a weaker offset" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const U = extern union { low: u16, word: u64 };
        \\    const R = extern struct { x: u32, data: U align(4) };
        \\    var n: u64 = 0x2a00000000000003;
        \\    _ = &n;
        \\    const r = &R{ .x = 7, .data = .{ .word = n } };
        \\    const bytes = @as(*const [12]u8, @ptrCast(r));
        \\    if (@alignOf(R) != 4 or @sizeOf(R) != 12 or bytes[4] != 3) return 1;
        \\    return bytes[11];
        \\}
    , "start", 42);
}

test "local structs lay out captured argument tuples per specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const box = @import("box.zig");
        \\const Mark = box.Value(enum(if (@import("builtin").zig_backend == .stage2_x86_64) u32 else u8) { a, b });
        \\const State = struct { n: u8 };
        \\const Pool = struct {
        \\    const Header = struct { mark: Mark };
        \\    inline fn measure(args: anytype) usize {
        \\        const Args = @TypeOf(args);
        \\        const Instance = struct { args: Args, header: Header };
        \\        return @sizeOf(Instance) * 1000 + @alignOf(Instance) * 100 +
        \\            @offsetOf(Instance, "args") * 10 + @offsetOf(Instance, "header");
        \\    }
        \\};
        \\fn run(t: *State, n: u16) u8 {
        \\    if (Pool.measure(.{t}) != 16808) return 1;
        \\    if (Pool.measure(.{n}) != 8440) return 2;
        \\    if (Pool.measure(.{ n, t }) != 24816) return 3;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    var state: State = .{ .n = 3 };
        \\    return run(&state, 7);
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "box.zig", .bytes = "pub fn Value(comptime T: type) type { return extern struct { raw: T }; }" },
    }, "start", 42);
}

test "overaligned rows need only the captured layout, not a materialized payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const A = struct { rows: [1][]u8, err: ?anyerror };
        \\    const B = union(enum) {
        \\        x: struct { list: []const []u8, item: Item },
        \\        y: u8,
        \\        const Item = union { none: void, value: anyerror!usize };
        \\    };
        \\    const Header = extern struct { n: u32 };
        \\    const R = extern struct {
        \\        n: u32,
        \\        a: [2][@sizeOf(A)]u8 align(@alignOf(A)),
        \\        b: [2][@sizeOf(B)]u8 align(@alignOf(B)),
        \\        fn header(r: *@This()) *Header { r.n = 42; return @ptrCast(r); }
        \\    };
        \\    var r: R = undefined;
        \\    const h = r.header();
        \\    if (@intFromPtr(&r.a) - @intFromPtr(&r.n) != 8) return 1;
        \\    if (@intFromPtr(&r.b) - @intFromPtr(&r.n) != 56) return 2;
        \\    if (@sizeOf(R) != 152) return 3;
        \\    return h.n;
        \\}
    , "start", 42);
}

test "a local record field evaluates its enclosing namespace's alignment function" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn alignment() usize { return 32; }
        \\        fn check() u8 {
        \\            var r: struct { x: [3]u8 align(alignment()) } = .{ .x = @splat(0) };
        \\            if (@intFromPtr(&r.x) % alignment() != 0) return 1;
        \\            return @sizeOf(@TypeOf(r));
        \\        }
        \\    };
        \\    return S.check();
        \\}
    , "start", 32);
}

test "result queries resolve extern peers without emitting calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const R = extern struct { x: u8 };
        \\extern fn left([*c]R) c_long;
        \\extern fn right([*c]const u8, noalias [*c]R) c_int;
    ;
    try tests.checkSource(&s, prefix ++
        \\fn choose() @TypeOf(left(null), right(null, null)) { return 42; }
        \\export fn start() u8 { return @intCast(choose()); }
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++
        \\fn bad() @TypeOf(left(true)) { return 1; }
        \\export fn start() u8 { return @intCast(bad()); }
    , "start"));
}

test "result queries preserve the identity and fields of C record pointees" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = extern struct { x: u8 };
        \\extern fn open([*c]const u8) [*c]R;
        \\fn read(a: c_long) @TypeOf(open("test").*) { _ = a; return .{ .x = 12 }; }
        \\fn field(a: anytype) @TypeOf(open("test").*.x) { _ = a; return 3; }
        \\export fn start() u8 {
        \\    const item = read(0);
        \\    if (@TypeOf(item) != R) return 0;
        \\    return item.x + field(0);
        \\}
    , "start", 15);
}

test "result queries index comptime string parameters" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn second(comptime items: anytype) @TypeOf(items[1]) { return items[1]; }
        \\export fn start() u8 { return second("ab"); }
    , "start", 'b');
    try testing.expectError(error.IndexOutOfBounds, s.begin(
        \\fn bad(comptime items: anytype) @TypeOf(items[3]) { return 0; }
        \\export fn start() u8 { return bad("ab"); }
    , "start"));
}

test "a null peer makes the self pointer optional without resolving its pointee" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn start() u8 { const Node = struct { next: ";
    const suffix = " }; var n: Node = .{ .next = null }; _ = &n; return @intFromBool(n.next == null); }";
    try tests.checkSource(&s, prefix ++ "?*const @This()" ++ suffix, "start", 1);
    try tests.checkSource(&s, prefix ++ "@TypeOf(@as(*const @This(), undefined), null)" ++ suffix, "start", 1);
    try testing.expectError(error.UnsupportedDeclaration, s.begin(prefix ++ "@TypeOf(@as(*const @This(), true), null)" ++ suffix, "start"));
}

test "result queries index an unevaluated slice dereference" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn item() @TypeOf(@as(*[]u8, @ptrFromInt(0x10)).*[0]) { return 8; }
        \\export fn start() u8 { return item(); }
    , "start", 8);
}

test "peer queries read variable types and never dereference null" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var a: u8 = undefined;
        \\    var b: u32 = undefined;
        \\    _ = &a;
        \\    _ = &b;
        \\    if (@TypeOf(a, b) != u32) return 1;
        \\    if (@TypeOf(@as([*c]u16, null).*) != u16) return 2;
        \\    if (@TypeOf(&@as([*c]const u16, null).*) != *const u16) return 3;
        \\    return 4;
        \\}
    , "start", 4);
}

test "local static array uses its declared extent across replay" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\export fn start() u8 {
        \\    const S = struct { var buf: [3]u8 = undefined; };
        \\    S.buf[@sizeOf(u16)..][0] = 43;
        \\    return S.buf[2];
        \\}
    ;
    try tests.checkSource(&s, body, "start", 43);
    try tests.checkSource(&s, "const changed = true;" ++ body, "start", 43);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "optional union layout and padded field offsets agree with Zig" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const U = union { x: usize };
    const R = struct { x: u3, y: u9, z: u32 };
    // C pointers can hold zero, so the optional needs its own tag.
    try check(&s,
        \\export fn start() usize { return @sizeOf(?*u8) * 10000 + @sizeOf(?[*c]u8) * 100 + @sizeOf(?[]u16); }
    , @sizeOf(?*u8) * 10000 + @sizeOf(?*allowzero u8) * 100 + @sizeOf(?[]u16));
    try check(&s,
        \\const U = union { x: usize };
        \\const R = struct { x: u3, y: u9, z: u32 };
        \\export fn start() usize { return @sizeOf(?U) * 100 + @bitOffsetOf(R, "x"); }
    , @sizeOf(?U) * 100 + @bitOffsetOf(R, "x"));
}

test "discarded function address checks both runtime arms" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "fn checkSize(b: bool) void { const n: usize = 7; _ = if (b) n else ";
    const suffix = "; } export fn start() u8 { _ = &checkSize; return 3; }";
    try tests.checkSource(&s, prefix ++ "@sizeOf(u64)" ++ suffix, "start", 3);
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "@as(u8, 256)" ++ suffix, "start"));
}

test "packed offsets need no runtime carrier and check the entire backing type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const at = @bitOffsetOf(P, "z");
        \\export fn start() usize {
        \\    return @bitSizeOf(P) * 10000 + at * 100 + @offsetOf(P, "tail");
        \\}
    ;
    const P = packed struct { head: u64, b: u5, z: u0, tail: u3 };
    try check(&s, "const P = packed struct { head: u64, b: u5, z: u0, tail: u3 };" ++ body, @bitSizeOf(P) * 10000 + @bitOffsetOf(P, "z") * 100 + @offsetOf(P, "tail"));
    const query = "export fn start() usize { return @bitOffsetOf(P, \"a\"); }";
    try testing.expectError(error.TypeMismatch, s.begin("const P = packed struct(u8) { a: u3, b: u4 };" ++ query, "start"));
    try testing.expectError(error.MissingMember, s.begin("const P = packed struct { b: u4 };" ++ query, "start"));
}

test "reached namespace exports are roots even without a call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\extern fn stride() u8;
        \\comptime { _ = Impl; }
        \\const Impl = struct {
        \\    const Word = u32;
        \\    export fn stride() u8 { return
    ;
    const suffix = "; } }; export fn start() u8 { return stride(); }";
    try tests.checkSource(&s, prefix ++ " @sizeOf(Word)" ++ suffix, "start", 4);
    try tests.checkSource(&s, prefix ++ " 17" ++ suffix, "start", 17);
    const invalid = "const Impl = struct { export fn bad() u8 { return 256; } }; export fn start() u8 { return 1; }";
    try tests.checkSource(&s, invalid, "start", 1);
    try testing.expectError(error.OutOfRange, s.begin("comptime { _ = Impl; }" ++ invalid, "start"));
    try testing.expectError(error.DuplicateSymbol, s.begin("comptime { _ = Impl; } const Impl = struct { export fn start() u8 { return 2; } }; export fn start() u8 { return 1; }", "start"));
}

test "layout-only demand rechecks exports after an equal-layout edit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body = "export fn start() u8 { return @sizeOf(R); }";
    try tests.checkSource(&s, "const R = struct { n: u8 };" ++ body, "start", 1);
    try testing.expectError(error.OutOfRange, s.begin("const R = struct { n: u8, export fn bad() u8 { return 256; } };" ++ body, "start"));
}

test "a factory slice defaults to an empty array of the captured type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn List(comptime T: type) type {
        \\    return struct { items: []T = &[_]T{} };
        \\}
        \\export fn start() usize {
        \\    const list: List(u32) = .{};
        \\    return list.items.len + 42;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "field defaults query the layout of each factory instance" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Box = @import("box.zig").Box;
        \\export fn start() u8 {
        \\    const a: Box(u8) = .seed;
        \\    const b: Box(u32) = .seed;
        \\    return a.stride * 10 + b.stride + b.alignment;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "box.zig", .bytes =
        \\pub fn Box(comptime T: type) type {
        \\    return struct {
        \\        payload: T,
        \\        stride: u8 = @sizeOf(@This()),
        \\        alignment: u8 = @alignOf(@This()),
        \\        pub const seed: @This() = .{ .payload = 0 };
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "partial nested record defaults preserve explicit fields and fill siblings" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Lock = struct { state: u8, const init: Lock = .{ .state = 3 }; };
        \\const Gate = struct { lock: Lock = .init, permits: u8 = 9, bias: u8
    ;
    const body =
        \\};
        \\export fn start() u8 {
        \\    const Context = struct { gate: Gate = .{ .permits = 4 } };
        \\    const ctx: Context =
    ;
    const tail =
        \\;
        \\    return ctx.gate.lock.state * 10 + ctx.gate.permits + ctx.gate.bias;
        \\}
    ;
    const explicit = ".{ .gate = .{ .permits = 6, .bias = 7 } }";
    try tests.checkSource(&s, head ++ " = 2" ++ body ++ ".{}" ++ tail, "start", 36);
    try tests.checkSource(&s, head ++ " = 5" ++ body ++ ".{}" ++ tail, "start", 39);
    try tests.checkSource(&s, head ++ " = 5" ++ body ++ explicit ++ tail, "start", 43);
    try testing.expectError(error.MissingMember, s.begin(head ++ body ++ explicit ++ tail, "start"));
}

test "nested defaults replay sibling constants and check overridden layout expressions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Header = extern struct {
        \\    const start_offset = @offsetOf(@This(), "value");
        \\    size: u8 = @sizeOf(@This()) + bias,
        \\    pos: u8 = start_offset + extra,
        \\    value: u32,
        \\};
        \\const Packet = struct { header: Header, tail: u64 };
        \\export fn start() u8 {
        \\    const p = Packet{ .header = .{ .value = 0, .pos = 3 }, .tail = 0 };
        \\    return p.header.size + p.header.pos;
        \\}
    ;
    try tests.checkSource(&s, "const bias = 1; const extra = 0;" ++ body, "start", 12);
    try tests.checkSource(&s, "const bias = 1; const extra = 251;" ++ body, "start", 12);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.OutOfRange, s.compile("const bias = 1; const extra = 252;" ++ body, "start"));
    try tests.checkSource(&s, "const bias = 2; const extra = 0;" ++ body, "start", 13);
}

fn check(s: *Session, source: [:0]const u8, expected: u64) !void {
    errdefer print("{s}\n", .{source});
    try s.begin(source, "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())) orelse return error.StaleLayout;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    try testing.expectEqual(expected, try job.input.execute(&.{}, &.{}, scratch, 1));
    try testing.expect(try s.accept(try job.run()));
    while (try s.next(arena.allocator())) |dep| try testing.expect(try s.accept(try dep.run()));
    testing.allocator.free(try s.finish());
}

test "layout queries distinguish logical bits from ABI storage and fold before coercion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ bool, u0, void, u1, u5, i8, u16, i32, usize, [0]u64, [7]bool, [3][5]u3, [9]i64 }) |T| {
        const source = comptime std.fmt.comptimePrint(
            \\export fn start() u64 {{
            \\    const bytes: u8 = @sizeOf({0s});
            \\    return @as(u64, bytes) * 100000 + @alignOf({0s}) * 1000 + @bitSizeOf({0s});
            \\}}
        , .{@typeName(T)});
        try check(&s, source, @sizeOf(T) * 100000 + @alignOf(T) * 1000 + @bitSizeOf(T));
    }
}

test "a second inhabited union arm adds storage even when it carries no bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const U = @import("api.zig").U;
        \\export fn start() usize { return @sizeOf(U) * 100 + @alignOf(U); }
        },
        .{ .path = "api.zig", .bytes = undefined },
    };
    inline for (.{ noreturn, void, noreturn }) |Other| {
        files[1].bytes = "pub const U = union(enum) { a: u32, b: " ++ @typeName(Other) ++ " };";
        const U = union(enum) { a: u32, b: Other };
        try tests.checkFiles(&s, &files, "start", @sizeOf(U) * 100 + @alignOf(U));
    }
}

test "imported union takes size and alignment from different sibling records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() usize { return @sizeOf(api.U) * 100 + @alignOf(api.U); }
        },
        .{ .path = "api.zig", .bytes =
        \\const data = @import("data.zig");
        \\pub const U = union(enum) {
        \\    a: A, b: B,
        \\    const A = struct { bytes: [21]u8 };
        \\    const B = struct { word: data.Word };
        \\};
        },
        .{ .path = "data.zig", .bytes = "pub const Word = u64;" },
    };
    const U = union(enum) { a: struct { bytes: [21]u8 }, b: struct { word: u64 } };
    try tests.checkFiles(&s, &files, "start", @sizeOf(U) * 100 + @alignOf(U));

    files[2].bytes = "pub const Word = packed struct(u128) { active: bool = false, rest: u127 };";
    const Flags = packed struct(u128) { active: bool = false, rest: u127 };
    const V = union(enum) { a: struct { bytes: [21]u8 }, b: struct { word: Flags } };
    try tests.checkFiles(&s, &files, "start", @sizeOf(V) * 100 + @alignOf(V));
}

test "an imported record specializes direct factory aliases independently" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib =
        \\const Symbol = packed struct(u16) { value: u12 = 0, bits: u4 = 0 };
        \\fn Table(comptime n: u16, comptime bits: u4) type {
        \\    const mask = (1 << bits) - 1;
        \\    return struct {
        \\        data: [n]u8 = undefined,
        \\        lookup: [1 << bits]Symbol = undefined,
        \\        linked: if (bits == 3) void else [n]struct { sym: Symbol, code: u16 } = undefined,
        \\        pub fn index(x: u16) u16 { return x & mask; }
        \\    };
        \\}
        \\const Small = Table(7, 3);
        \\const Large = Table(11, 4);
        \\pub const Reader = struct { small: Small, large: Large, offset: u16 };
    ;
    const root =
        \\const lib = @import("lib.zig");
        \\export fn start() usize {
        \\    var r: lib.Reader = .{ .small = .{}, .large = .{}, .offset = 0 };
        \\    r.offset = 22;
        \\    return @sizeOf(lib.Reader) + r.offset;
        \\}
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = lib } }, "start", 136);
}

test "an imported record stores a union tagged by its enclosing enum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib =
        \\pub const Format = enum {
        \\    raw, framed,
        \\    pub const Metadata = union(Format) {
        \\        raw: void,
        \\        framed: struct { checksum: u32 = 0, count: u32 = 0 },
        \\    };
        \\};
        \\pub const Reader = struct {
        \\    metadata: Format.Metadata,
        \\    offset: u32,
        \\    pub fn init(n: u32) Reader { return .{ .metadata = .raw, .offset = n }; }
        \\};
    ;
    const root =
        \\const lib = @import("lib.zig");
        \\export fn start() usize {
        \\    var r: lib.Reader = .init(25);
        \\    r.offset += 1;
        \\    return @sizeOf(lib.Reader) + r.offset;
        \\}
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = lib } }, "start", 42);
}

test "imported untagged union layout follows sibling payload edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api =
        \\pub const Op = union(enum) {
        \\    read, write,
        \\    pub const Storage = union {
        \\        small: u16, large: Large,
        \\        pub const Large = struct { word:
    ;
    const root =
        \\const api = @import("api.zig");
        \\export fn start() usize { return @sizeOf([2]api.Op.Storage) * 100 + @alignOf(api.Op.Storage); }
    ;
    inline for (.{ u64, u8, u32 }) |Word| {
        const U = union { small: u16, large: struct { word: Word } };
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "api.zig", .bytes = api ++ @typeName(Word) ++ " }; }; };" },
        }, "start", @sizeOf([2]U) * 100 + @alignOf(U));
    }
}

test "untagged union tuple layout follows nested enum edits locally and across imports" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var local = Session.init(testing.allocator);
    defer local.deinit();
    const query = "export fn start() usize { return @sizeOf(Node.Data) * 100 + @alignOf(Node.Data); }";
    inline for (.{ u32, u8, u64 }) |Word| {
        const Index = enum(Word) { root, _ };
        const Data = union { pair: struct { Index, Index }, byte: u8 };
        const expected = @sizeOf(Data) * 100 + @alignOf(Data);
        const model = "pub const Node = struct { pub const Index = enum(" ++ @typeName(Word) ++
            ") { root, _ }; pub const Data = union { pair: struct { Index, Index }, byte: u8 }; };";
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = "const Node = @import(\"model.zig\").Node;" ++ query },
            .{ .path = "model.zig", .bytes = model },
        }, "start", expected);
        try tests.checkFiles(&local, &.{.{ .path = "root.zig", .bytes = model ++ query }}, "start", expected);
    }
}

test "destructuring a union tuple preserves packed fields and enum identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u32) { item = 12, _ };
        \\const Count = packed struct(u32) { len: u31, present: bool };
        \\const Data = union { pair: struct { Index, Count }, raw: u64 };
        \\export fn start() u32 {
        \\    const data = Data{ .pair = .{ .item, Count{ .len = 30, .present = true } } };
        \\    const first, const second = data.pair;
        \\    return if (second.present) @backingInt(first) + second.len else 0;
        \\}
    , "start", 42);
}

test "destructuring an imported union tuple preserves sibling enum identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const tree =
        \\const Tree = @This();
        \\data: []const Node.Data,
        \\pub fn nodeData(tree: *const Tree) Node.Data { return tree.data[0]; }
        \\pub const Node = struct {
        \\    pub const Index = enum(u32) { a, _ };
        \\    pub const Data = union { pair: struct { Index, Index }, token: u32 };
        \\};
    ;
    const root =
        \\const Tree = @import("Tree.zig");
        \\fn read(tree: *const Tree) u32 {
        \\    const a, const b = tree.nodeData().pair;
        \\    return take(a) + @backingInt(b);
        \\}
        \\export fn start() u32 { var tree: Tree = undefined; return read(&tree); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "\nfn take(a: Tree.Node.Index) u32 { return @backingInt(a); }" },
        .{ .path = "Tree.zig", .bytes = tree },
    };
    const image = try s.compileFiles(&files, "start");
    defer s.gpa.free(image);
    files[0].bytes = root ++ "\nconst Other = enum(u32) { a, _ }; fn take(a: Other) u32 { return @backingInt(a); }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    try testing.expectEqualStrings("incompatible enum types from distinct declarations", s.diagnostic.?.reason.lowering);
}

test "imported union layout reaches a nested enum before its named value across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Node = @import("model.zig").Node;
        \\const base = 1;
        \\export fn start() u8 { return @alignOf(Node.Data) + @backingInt(Node.Index.none); }
        },
        .{ .path = "model.zig", .bytes =
        \\const base = @import("cfg.zig").base;
        \\pub const Node = struct {
        \\    pub const Index = enum(u8) { none = base + 2, _ };
        \\    pub const Data = union { index: Index, byte: u8 };
        \\    pub const Unused = enum(u8) { bad = @compileError("unused") };
        \\};
        },
        .{ .path = "cfg.zig", .bytes = "pub const base = 40;" },
    };
    try tests.checkFiles(&s, &files, "start", 43);
    files[2].bytes = "pub const base = 254;";
    try testing.expectError(error.OutOfRange, s.compileFiles(&files, "start"));
    files[2].bytes = "pub const base = 17;";
    try tests.checkFiles(&s, &files, "start", 20);
}

test "captured unions keep their stride in records with empty union arrays" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const U = union(enum) { n: u128, empty };
        \\    const S = struct { first: U, second: U, tail: [0]U };
        \\    var s: S = undefined;
        \\    _ = &s;
        \\    var n = U{ .n = 18446744073709551623 };
        \\    _ = &n;
        \\    s.second = n;
        \\    if (s.second.n != 18446744073709551623) return 0;
        \\    return @intFromPtr(&s.second) - @intFromPtr(&s.first) + s.tail.len;
        \\}
    , "start", @sizeOf(union(enum) { n: u128, empty }));
}

test "union arrays snapshot tags and preserve both words across a padded stride" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const Tag = enum { n, bytes };
    const U = union(Tag) { n: i128, bytes: [17]u8 };
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const Tag = enum { n, bytes };
        \\    const U = union(Tag) { n: i128, bytes: [17]u8 };
        \\    var a: [2]U = undefined;
        \\    a[0] = .{ .n = -18446744073709551617 };
        \\    a[1] = .{ .n = 42 };
        \\    if (a[0].n != -18446744073709551617 or a[1].n != 42) return 0;
        \\    var count: usize = 0;
        \\    for (a) |v| {
        \\        a[1] = .{ .bytes = undefined };
        \\        switch (v) {
        \\            .n => count += 1,
        \\            else => return 0,
        \\        }
        \\    }
        \\    return 10000 * @sizeOf(U) + 100 * @alignOf(U) + count;
        \\}
    , "start", 10000 * @sizeOf(U) + 100 * @alignOf(U) + 2);
}

test "union layout separates payload size, alignment and packed width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\export fn start() usize {
        \\    const Bits = packed union { a: i13, b: u13 };
        \\    return @sizeOf([2]U) * 10000 + @alignOf(U) * 1000 + @sizeOf(Bits) * 100 + @bitSizeOf(Bits);
        \\}
    ;
    try check(&s, "const U = extern union { a: [9]u8, b: u32 };" ++ body, 24 * 10000 + 4000 + 213);
    try check(&s, "const U = extern union { a: [9]u8, b: *u8 };" ++ body, 32 * 10000 + 8000 + 213);
    try check(&s, "const U = union { a: u32, b: u16 };" ++ body, 16 * 10000 + 4000 + 213);
    try check(&s, "const U = union { a: void };" ++ body, 1000 + 213);
    inline for (.{
        .{ "union { a: i32, b: f64 }", union { a: i32, b: f64 } },
        .{ "extern union { a: i32, b: f64 }", extern union { a: i32, b: f64 } },
        .{ "union { a: i32, b: struct { data: []const u8 } }", union { a: i32, b: struct { data: []const u8 } } },
        .{ "union { a: u64 }", union { a: u64 } },
    }) |case| {
        try check(&s, "const U = " ++ case[0] ++ ";" ++ body, @sizeOf([2]case[1]) * 10000 + @alignOf(case[1]) * 1000 + 213);
    }
    try testing.expectError(error.TypeMismatch, s.begin("const U = packed union(u16) { a: i13, b: u13 };" ++ body, "start"));
}

test "vector aliases keep lane identity and layout through scalar replay and specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const V = @Vector(n, Lane);
        \\const stride = @sizeOf([2]V);
        \\inline fn bits(comptime T: type) usize { return @bitSizeOf(T); }
        \\export fn start() usize {
        \\    const Local = @Vector(n, Lane);
        \\    if (Local != V) return 0;
        \\    return stride * 1000000 + @alignOf(Local) * 10000 + bits(V);
        \\}
    ;
    // These are baseline x86_64-linux strides and alignments, even on AVX hosts.
    inline for (.{ bool, u1, i13, f32, u128 }, .{ 25, 25, 9, 3, 0 }, .{ 8, 64, 64, 32, 0 }, .{ 4, 16, 16, 16, 1 }) |Lane, n, stride, alignment| {
        const V = @Vector(n, Lane);
        const prefix = comptime std.fmt.comptimePrint("const Lane = {s}; const n = {d};\n", .{ @typeName(Lane), n });
        try check(&s, prefix ++ body, stride * 1000000 + alignment * 10000 + @bitSizeOf(V));
    }
}

test "wrapped vector types reflect the actual child and never lower as arrays" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try check(&s,
        \\export fn start() usize {
        \\    const info = @typeInfo(@Vector(3, i32));
        \\    if (info != .vector or info.vector.child != i32) return 0;
        \\    if (@Vector(3, i32) == @Vector(3, u32)) return 0;
        \\    return @sizeOf([3]@Vector(5, f32)) + @alignOf(@Vector(2, u1)) + info.vector.len;
        \\}
    , 3 * 32 + 16 + 3);
    try check(&s,
        \\const builtin = @import("builtin");
        \\export fn start() usize {
        \\    const V = @Vector(17, u8);
        \\    if (@alignOf(V) != switch (builtin.zig_backend) { .stage2_x86_64 => 16, else => 32 }) return 0;
        \\    return switch (@typeInfo(V)) { .vector => |v| v.len + @sizeOf(v.child), else => 0 };
        \\}
    , 18);
    try check(&s, "export fn start() u8 { const v = @Vector(2, u8){1, 2}; return v[0]; }", 1);
    try testing.expectError(error.UnsupportedSignature, s.compile("export fn start() usize { return @sizeOf(@Vector(2, void)); }", "start"));
    try testing.expectError(error.Overflow, s.compile("export fn start() usize { return @sizeOf(@Vector(4294967296, bool)); }", "start"));
}

test "record queries invalidate unchanged bodies even when only offsets change" {
    const A = struct { a: u8, b: u32, c: u16 };
    const B = extern struct { a: u8, b: u32, c: u16 };
    const C = extern struct { c: u16, b: u32, a: u8 };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ A, B, C }, .{ "struct { a:u8, b:u32, c:u16 }", "extern struct { a:u8, b:u32, c:u16 }", "extern struct { c:u16, b:u32, a:u8 }" }) |T, decl| {
        const source = "const R = " ++ decl ++ ";\n" ++
            \\const stride = @sizeOf(R);
            \\export fn start() u64 {
            \\    const size = @sizeOf([3]R);
            \\    return size * 1000000 + stride * 10000 + @alignOf(R) * 100 + @offsetOf(R, "a");
            \\}
        ;
        try check(&s, source, @sizeOf([3]T) * 1000000 + @sizeOf(T) * 10000 + @alignOf(T) * 100 + @offsetOf(T, "a"));
    }
    try testing.expectError(error.NoBitSize, s.compile("const R = struct { a:u8 }; export fn start() u64 { return @bitSizeOf(R); }", "start"));
    try testing.expectError(error.MissingMember, s.compile("const R = struct { a:u8 }; export fn start() u64 { return @offsetOf(R, \"b\"); }", "start"));
}

test "record slice layout stops at the descriptor across child edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\export fn start() usize { return @sizeOf(D) * 100 + @alignOf(D) * 10 + @offsetOf(D, "errors"); }
    ;
    const outer = "const D = struct { errors: []const E };" ++ body;
    try check(&s, outer ++ "const E = struct { n: u8 };", 1680);
    testing.allocator.free(try s.compile(outer ++ "const E = struct { parent: D, n: u64 };", "start"));
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.UnsupportedSignature, s.begin(outer ++ "const E = 5;", "start"));
    const nested = "const D = struct { n: u8, errors: []E, const E = struct { x: @compileError(\"lazy\") }; };";
    try check(&s, nested ++ body, 2480);
    // Indexing now resolves E and reaches its unsupported field declaration.
    try testing.expectError(error.UnsupportedDeclaration, s.begin(nested ++
        \\fn read(d: *const D) u8 { return d.errors[0].x; }
        \\export fn start() u8 { var d: D = undefined; return read(&d); }
    , "start"));
    try check(&s, "const D = struct { errors: []@This() };" ++ body, 1680);
    try testing.expectError(error.UnsupportedSignature, s.begin("const D = struct { errors: D };" ++ body, "start"));
}

test "scalar replay reevaluates record queries without a direct layout read" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const bytes = @sizeOf([2]R);
        \\const offset = @offsetOf(R, "last");
        \\export fn start() u64 { return bytes * 100 + offset; }
    ;
    inline for (.{ u16, u64 }, .{ "u16", "u64" }) |T, name| {
        const R = extern struct { first: T, last: u8 };
        try check(&s, "const R = extern struct { first: " ++ name ++ ", last: u8 };\n" ++ body, @sizeOf([2]R) * 100 + @offsetOf(R, "last"));
    }
}

test "comptime size assertions follow factory field layout edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const Job = struct { state: lib.Cell(u32), tag: u8 };
        \\fn assert(ok: bool) void { if (!ok) unreachable; }
        \\comptime { assert(@sizeOf(Job) == 8); }
        \\export fn start() u8 { return @sizeOf(Job); }
    ;
    const cell = "pub fn Cell(comptime T: type) type { return extern struct { raw: T";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = cell ++ " }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 8);
    files[1].bytes = cell ++ ", extra: u32 }; }";
    try testing.expectError(error.ReachedUnreachable, s.beginFiles(&files, "start"));
    files[1].bytes = cell ++ " }; }";
    try tests.checkFiles(&s, &files, "start", 8);
}

test "a recursive tagged union follows its list factory's layout across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const list =
        \\pub fn List(comptime T: type) type { return Make(T, null); }
        \\const Mode = enum { special };
        \\fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    if (mode) |_| @compileError("inactive");
        \\    return struct {
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        items: Slice,
        \\        capacity: usize,
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Value = @import("tree.zig").Value;
        \\fn size(comptime T: type) usize { return @sizeOf(T); }
        \\export fn start() usize { return size(Value); }
        },
        .{ .path = "tree.zig", .bytes =
        \\const lib = @import("list.zig");
        \\const Array = lib.List(Value);
        \\pub const Value = union(enum) { number: u64, array: Array, none };
        },
        .{ .path = "list.zig", .bytes = list ++ " }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 32);
    files[2].bytes = list ++ " guard: bool, }; }";
    try tests.checkFiles(&s, &files, "start", 40);
    const guarded = files[2].bytes;
    files[2].bytes = list ++ " comptime { @compileError(\"active\"); } }; }";
    try testing.expectError(error.UnsupportedDeclaration, s.beginFiles(&files, "start"));

    files[2].bytes = guarded;
    files[0].bytes =
        \\const Value = @import("tree.zig").Value;
        \\fn Box(comptime T: type) type { return struct { value: T }; }
        \\fn make(comptime T: type) error{Bad}!Box(T) { return .{ .value = .none }; }
        \\export fn start() usize {
        \\    const b = make(Value) catch return 1;
        \\    return @sizeOf(@TypeOf(b));
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 40);
    files[2].bytes = list ++ " }; }";
    try tests.checkFiles(&s, &files, "start", 32);
    files[0].bytes =
        \\const Value = @import("tree.zig").Value;
        \\fn read(v: Value) usize {
        \\    return switch (v) { .number => |n| n + @sizeOf(Value), else => 1 };
        \\}
        \\export fn start() usize { return read(.{ .number = 10 }); }
    ;
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = guarded;
    try tests.checkFiles(&s, &files, "start", 50);
    files[2].bytes = list ++ " }; }";
    files[0].bytes =
        \\const Value = @import("tree.zig").Value;
        \\var words = [_]u64{ 17, 0, 0, 0, 0, 0, 0, 1 };
        \\fn stride(items: anytype) usize { return @sizeOf(@TypeOf(items[0])); }
        \\fn view(comptime T: type) error{Bad}![]align(@alignOf(T)) T {
        \\    const bytes: []u8 = @ptrCast(&words);
        \\    return @ptrCast(@alignCast(bytes));
        \\}
        \\export fn start() u64 {
        \\    const ptr = view(Value) catch return 2;
        \\    if (stride(ptr) != 32) return 1;
        \\    @memcpy(ptr[1..2], ptr[0..1]);
        \\    return ptr[1].number;
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 17);
}

test "a union payload forwards its type alongside the wrapper's fixed arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const wrapper = "const Context = struct {}; pub fn Table(comptime V: type) type { return Make([]const u8, V, Context, ";
    const factory =
        \\); }
        \\fn Make(comptime K: type, comptime V: type, comptime C: type, comptime hashed: bool) type {
        \\    return struct {
        \\        pub const Pair = struct { key: K, value: V, context: C, hash: if (hashed) u32 else void };
        \\        keys: K,
        \\        count: usize,
    ;
    const table = wrapper ++ "true" ++ factory;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Value = @import("map.zig").Value;
        \\fn size(comptime T: type) usize { return @sizeOf(T); }
        \\export fn start() usize { return size(Value); }
        },
        .{ .path = "map.zig", .bytes =
        \\const Make = @import("dict.zig").Table;
        \\const Object = Make(Value);
        \\pub const Value = union(enum) { none, object: Object };
        },
        .{ .path = "dict.zig", .bytes = table ++ " }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 32);
    files[2].bytes = table ++ " guard: bool, }; }";
    try tests.checkFiles(&s, &files, "start", 40);
    files[2].bytes = wrapper ++ "u8" ++ factory ++ " }; }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[2].bytes = table ++ " }; }";
    files[0].bytes =
        \\const Value = @import("map.zig").Value;
        \\export fn start() usize {
        \\    const v = Value{ .object = .{ .keys = "abc", .count = 3 } };
        \\    return v.object.keys.len;
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 3);
    files[2].bytes = table ++
        \\        pub const empty: @This() = .{ .keys = &.{}, .count = 0 };
        \\        const Entry = struct { ptr: *V, index: usize };
        \\        pub fn get(self: *@This()) Entry { return .{ .ptr = undefined, .index = self.count }; }
        \\    };
        \\}
    ;
    const head = "const Value = @import(\"map.zig\").Value; export fn start() usize { ";
    const tail =
        \\v = Value{ .object = .empty };
        \\const ptr = &v.object;
        \\ptr.count = 42;
        \\const entry = ptr.get();
        \\return entry.index;
        \\}
    ;
    files[0].bytes = head ++ "var " ++ tail;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "const " ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes =
        \\const Make = @import("dict.zig").Table;
        \\const Object = Make(Value);
        \\const Value = union(enum) { none, object: Object };
        \\fn get() ?Value { return .{ .object = .empty }; }
        \\export fn start() usize { const v = get().?; return v.object.count; }
    ;
    try tests.checkFiles(&s, &files, "start", 0);
}

test "layout factories resolve nested list elements in the returned namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const list =
        \\pub const Mode = enum { special };
        \\pub fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    if (mode) |_| @compileError("inactive");
        \\    return struct {
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        items: Slice,
        \\        capacity: usize,
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const State = struct { vm: lib.Machine(.{ .wide = true }) };
        \\export fn start() usize { return @sizeOf(State); }
        },
        .{ .path = "lib.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Options = struct { wide: bool };
        \\pub fn Machine(comptime opts: Options) type {
        \\    const Word = if (opts.wide) u64 else u32;
        \\    return struct {
        \\        const Value = union(enum) { word: Word, pair: struct { x: Word, y: Word } };
        \\        stack: api.List(Value) = .empty,
        \\        pub fn size(self: *@This()) usize { return self.stack.size(); }
        \\    };
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\const lib = @import("list.zig");
        \\pub fn List(comptime T: type) type { return lib.Make(T, null); }
        },
        .{ .path = "list.zig", .bytes = list ++ " }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 24);
    files[3].bytes = list ++ " guard: bool, }; }";
    try tests.checkFiles(&s, &files, "start", 32);
    files[0].bytes =
        \\const lib = @import("lib.zig");
        \\const State = struct { vm: lib.Machine(.{ .wide = true }), marker: usize };
        \\fn make() State { return .{ .vm = .{}, .marker = 42 }; }
        \\export fn start() usize { return make().marker; }
    ;
    try testing.expectError(error.MissingMember, s.beginFiles(&files, "start"));
    const init = " const Self = @This(); pub const empty: Self = .{ .items = &.{}, .capacity = 0 }; }; }";
    files[3].bytes = list ++ init;
    try tests.checkFiles(&s, &files, "start", 42);
    files[3].bytes = list ++ " guard: bool," ++ init;
    try testing.expectError(error.MissingMember, s.beginFiles(&files, "start"));

    files[3].bytes = list ++
        \\        const Self = @This();
        \\        pub const empty: Self = .{ .items = &.{}, .capacity = 0 };
        \\        pub fn size(self: *Self) usize { return bytes(self.items.ptr[0..self.capacity]); }
        \\    };
        \\}
        \\fn bytes(view: anytype) usize { return @sizeOf(@typeInfo(@TypeOf(view)).pointer.child); }
    ;
    const head = "const lib = @import(\"lib.zig\"); const State = struct { vm: lib.Machine(.{ .wide = ";
    const tail =
        \\ }) };
        \\fn run(state: *State) usize { return state.vm.size(); }
        \\export fn start() usize { var state: State = .{ .vm = .{} }; return run(&state); }
    ;
    files[0].bytes = head ++ "true" ++ tail;
    try tests.checkFiles(&s, &files, "start", 24);
    files[0].bytes = head ++ "false" ++ tail;
    try tests.checkFiles(&s, &files, "start", 12);
}

test "a forwarded layout factory takes a null enum option and a default flag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const State = struct { entry: lib.Entry(u32) };
        \\export fn start() usize { return @sizeOf(State); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Entry(comptime T: type) type { return Extra(T, .{ .mode = null }); }
        \\const Mode = enum { first, second };
        \\const Options = struct { mode: ?Mode = null, wide: bool = true };
        \\fn Extra(comptime T: type, comptime opts: Options) type {
        \\    if (opts.mode) |_| return struct { x: u8 };
        \\    if (opts.wide) return struct { a: T, b: T };
        \\    return struct { a: T };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 8);
}

test "a forwarded layout factory borrows the enum through a conditional return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const lib = @import(\"lib.zig\"); const Key = enum { ";
    const tail = " }; const State = struct { entry: lib.Entry(Key, u32) }; export fn start() usize { return @sizeOf(State); }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "a, b" ++ tail },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Entry(comptime K: type, comptime V: type) type {
        \\    return Bank(K, V);
        \\}
        \\fn Bank(comptime K: type, comptime V: type) type {
        \\    if (@typeInfo(K).@"enum".field_names.len == 2) return struct { first: V };
        \\    return struct { first: V, second: V };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 4);
    files[0].bytes = head ++ "a, b, c" ++ tail;
    try tests.checkFiles(&s, &files, "start", 8);
    files[1].bytes =
        \\pub fn Entry(comptime K: type, comptime V: type) type {
        \\    return Bank(K, V);
        \\}
        \\fn Bank(comptime K: type, comptime V: type) type {
        \\    if (V == void) @compileError("missing value");
        \\    return struct {
        \\        first: V,
        \\        comptime {
        \\            if (@typeInfo(K).@"enum".field_names.len != 3) @compileError("expected three keys");
        \\        }
        \\    };
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 4);
    files[0].bytes = head ++ "a, b" ++ tail;
    try testing.expectError(error.ComptimeError, s.beginFiles(&files, "start"));
}

test "a factory optional pointer to a file record needs only its address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\pub fn Table(comptime K: type, comptime V: type) type {
        \\    return struct { key: K, value: V, header: ?*const Header = null };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const lib = @import(\"lib.zig\"); const State = struct { data: lib.Table(u32, u8) }; export fn start() usize { return @sizeOf(State); }" },
        .{ .path = "lib.zig", .bytes = "const Header = struct { n: [32]u64 };" ++ body },
    };
    try tests.checkFiles(&s, &files, "start", 16);
    files[1].bytes = "const Header = struct {};" ++ body;
    try tests.checkFiles(&s, &files, "start", 16);
}

test "a factory field alias calls a qualified factory with a nested type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const lib = @import(\"lib.zig\"); const State = struct { data: lib.Table(u32, u8) }; export fn start() usize { return @sizeOf(State); }" },
        .{ .path = "lib.zig", .bytes =
        \\const rows = @import("rows.zig");
        \\pub fn Table(comptime K: type, comptime V: type) type {
        \\    return struct {
        \\        entries: Entries,
        \\        const Row = struct { key: K, value: V };
        \\        const Entries = rows.List(Row);
        \\    };
        \\}
        },
        .{ .path = "rows.zig", .bytes = "pub fn List(comptime T: type) type { return struct { first: T }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 8);
    files[2].bytes = "pub fn List(comptime T: type) type { return struct { first: T, last: T }; }";
    try tests.checkFiles(&s, &files, "start", 16);
}

test "a slice type can be forwarded to a factory alongside other arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root = "const lib = @import(\"lib.zig\"); const State = struct { data: lib.List([]const u8) }; export fn start() usize { return @sizeOf(State); }";
    const head = "pub fn List(comptime T: type) type { return Storage([]const u8, T, ";
    const tail =
        \\); }
        \\fn Storage(comptime K: type, comptime V: type, comptime both: bool) type {
        \\    if (both) return struct { key: K, value: V };
        \\    return struct { value: V };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = head ++ "true" ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 32);
    files[1].bytes = head ++ "false" ++ tail;
    try tests.checkFiles(&s, &files, "start", 16);
}

test "a captured enum gives factory fields their declared tag width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const lib = @import(\"lib.zig\"); const Key = enum(";
    const tail = ") { a, b }; const State = struct { entry: lib.Entry(Key, u8) }; export fn start() usize { return @sizeOf(State); }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "u8" ++ tail },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Entry(comptime K: type, comptime V: type) type {
        \\    return struct {
        \\        key: K,
        \\        value: V,
        \\        const Pair = struct { key: K, value: V };
        \\        comptime { _ = @as(Pair, undefined); }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 2);
    files[0].bytes = head ++ "u32" ++ tail;
    try tests.checkFiles(&s, &files, "start", 8);
}

test "a void factory argument contributes no storage to a nested record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const lib = @import(\"lib.zig\"); const State = struct { entry: lib.Entry(u32, ";
    const tail = "), tag: u8 }; export fn start() usize { return @sizeOf(State); }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "void" ++ tail },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Entry(comptime K: type, comptime V: type) type {
        \\    return struct { key: K, value: V };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 8);
    files[0].bytes = head ++ "u64" ++ tail;
    try tests.checkFiles(&s, &files, "start", 24);
}

test "array assignment copies a specialized field without reading its undefined pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const State = struct { table: lib.Table(struct { id: u64 }), tag: u8 };
        \\fn make(n: u8) State {
        \\    var src: State = undefined;
        \\    src.table.set(n);
        \\    src.tag = 5;
        \\    return src;
        \\}
        \\fn read(src: *State) u8 { return src.table.read() + src.tag; }
        \\export fn start() u8 {
        \\    var states: [2]State = undefined;
        \\    states[1] = make(37);
        \\    return read(&states[1]);
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        bytes: [*]u8 = undefined,
        \\        len: u8,
        \\        pub fn set(self: *Self, n: u8) void { self.len = n; }
        \\        pub fn read(self: *const Self) u8 { _ = T; return self.len; }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a factory stores slices of many pointers to its captured row" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Row = struct { n: u32 };
        \\const Table = lib.Table(Row, 2);
        \\const State = struct { table: Table, flag: if (true) u8 else void };
        \\export fn start() usize { return @sizeOf(State); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Table(comptime T: type, comptime n: usize) type {
        \\    return struct { rows: [n]T, pages: [][*]T };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 32);
}

test "factory field unwraps an optional many pointer to sibling packed metadata" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const State = struct { table: @import("lib.zig").Table(struct { id: u32 }) };
        \\fn read(state: *const State) u16 {
        \\    return state.table.read(1);
        \\}
        \\export fn start() u16 {
        \\    const words = [_]u16{ 5, 0x8123 };
        \\    const addr = @intFromPtr(&words);
        \\    const empty: usize = 0;
        \\    return read(@ptrCast(&addr)) + read(@ptrCast(&empty));
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Meta = packed struct {
        \\            tag: u15, used: bool,
        \\            fn active(m: Meta) bool { return m.used; }
        \\        };
        \\        metadata: ?[*]const Meta = null,
        \\        pub fn read(self: *const Self, i: usize) u16 {
        \\            if (self.metadata == null) return @sizeOf(T);
        \\            const m = self.metadata.? + i;
        \\            return if (m[0].active()) m[0].tag else 0;
        \\        }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 295);
}

test "factory field methods keep their inline struct argument and receiver access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const lib = @import("lib.zig");
        \\const State = struct { table: lib.Table(struct { id: u64, cost: u32 }) };
        \\fn run(state: *
    ;
    const tail =
        \\State) u8 {
        \\    state.table.set(41);
        \\    return state.table.read();
        \\}
        \\export fn start() u8 { var state: State = undefined; return run(&state); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ tail },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        bytes: [*]u8 = undefined,
        \\        n: u8,
        \\        pub fn set(self: *Self, value: u8) void { self.n = value; }
        \\        pub fn read(self: Self) u8 {
        \\            const tmp: Self = .{ .n = self.n };
        \\            return tmp.n + @as(u8, @intCast(@typeInfo(T).@"struct".field_names.len));
        \\        }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 43);
    files[0].bytes = head ++ "const " ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a factory field keeps a null optional type in its options" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const State = struct { vm: lib.Machine(.{}) };
        \\export fn start() u8 {
        \\    var state: State = undefined;
        \\    return state.vm.width();
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Options = struct { Word: ?type = null };
        \\pub fn Machine(comptime opts: Options) type {
        \\    return struct {
        \\        n: u8,
        \\        pub fn width(_: *const @This()) u8 { return if (opts.Word == null) 4 else 8; }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 4);
}

test "methods on an options factory field share the projected storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const State = struct { vm: lib.Machine(.{ .wide = true }) };
        \\fn run(state: *State) u8 {
        \\    state.vm.set(21);
        \\    const a = state.vm.read();
        \\    state.vm.set(22);
        \\    return a + state.vm.read();
        \\}
        \\export fn start() u8 { var state: State = undefined; return run(&state); }
        },
        .{ .path = "lib.zig", .bytes =
        \\const Options = struct { wide: bool };
        \\pub fn Machine(comptime opts: Options) type {
        \\    const Word = if (opts.wide) u64 else u32;
        \\    return struct {
        \\        const Self = @This();
        \\        n: Word,
        \\        pub fn set(self: *Self, value: u8) void { self.n = value; }
        \\        pub fn read(self: *Self) u8 { return @intCast(self.n); }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 43);
    // Both calls to each method share one runtime specialization.
    try testing.expectEqual(4, s.committed.?.units.count());
}

test "a factory alias selects a record using captured options" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const lib = @import("lib.zig");
        \\const State = struct { vm: lib.Machine(.{ .wide =
    ;
    const tail = " }) }; export fn start() usize { return @sizeOf(State); }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = body ++ "true" ++ tail },
        .{ .path = "lib.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Options = struct { wide: bool };
        \\pub fn Machine(comptime opts: Options) type {
        \\    return struct {
        \\        value: Word,
        \\        const Word = if (opts.wide) api.Wide else Small;
        \\        const Small = struct { n: u16 };
        \\    };
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub const Wide = struct { n: u64 };" },
    };
    try tests.checkFiles(&s, &files, "start", 8);
    files[0].bytes = body ++ "false" ++ tail;
    try tests.checkFiles(&s, &files, "start", 2);
}

test "a list method receives a union specialized by its caller's factory" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const machine =
        \\const api = @import("api.zig");
        \\const arch = @import("builtin").cpu.arch;
        \\const native = arch.endian();
        \\const Options = struct { wide: bool, order: @import("std").lang.Endian = native, size: u8 = @sizeOf(usize) };
        \\pub fn Machine(comptime options: Options) type {
        \\    const Word = if (options.wide) u64 else u32;
        \\    return struct {
        \\        const Self = @This();
        \\        list: api.List(Value),
    ;
    const run = machine ++
        \\        const Value = union(enum) { empty, data: Word };
        \\        fn wrap(x: anytype) Value { return .{ .data = x }; }
        \\        pub fn run(self: *Self, x: u64) u64 {
        \\            if (options.order != native or !options.wide or options.size != 8) @compileError("wrong options");
    ;
    const list =
        \\pub const Mode = enum { special };
        \\pub fn Make(T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        items: Slice,
        \\        capacity: usize,
        \\        fn last(self: *Self) *T { return &self.items[self.items.len - 1]; }
        \\        pub fn pop(self: *Self) ?T {
        \\            if (self.items.len == 0) return null;
        \\            const item = self.items[self.items.len - 1];
        \\            self.items[self.items.len - 1] = undefined;
        \\            self.items.len -= 1;
        \\            return item;
        \\        }
        \\        fn add(self: *Self) error{Full}!*T {
        \\            if (self.items.len == self.capacity) return error.Full;
        \\            self.items.len += 1;
        \\            return self.last();
        \\        }
        \\        pub fn push(self: *Self, item: T) u64 {
    ;
    const append =
        \\            const ptr = self.add() catch return 7;
        \\            ptr.* = item;
        \\            return 0;
        \\        }
        \\    };
        \\}
    ;
    const backing =
        \\var old: [2]u64 = .{ 17, 1 };
        \\var words: [4]u64 = .{ 0, 0, 0, 0 };
        \\fn allocate(comptime T: type, n: usize) error{Full}![]align(@alignOf(T)) T {
        \\    if (n > @sizeOf(@TypeOf(words)) / @sizeOf(T)) return error.Full;
        \\    const bytes: [*]u8 = @ptrCast(&words);
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(@alignCast(bytes));
        \\    return ptr[0..n];
        \\}
    ;
    const grow =
        \\            const initial: []u8 = @ptrCast(&old);
        \\            const first: []T = @ptrCast(@alignCast(initial));
        \\            self.items.ptr = first.ptr;
        \\            self.items.len = 1;
        \\            const fresh = allocate(T, self.items.len + 1) catch return 6;
        \\            words[2] = 0;
        \\            @memcpy(fresh[0..self.items.len], self.items);
        \\            self.items.ptr = fresh.ptr;
        \\            self.capacity = fresh.len;
        \\            const ptr = self.add() catch return 7;
        \\            @memcpy(self.items[1..2], self.items[0..1]);
        \\            if (words[2] != 17) return 8;
        \\            ptr.* = item;
        \\            const bytes: []u8 = @ptrCast(&words);
        \\            if (words[0] != 17 or bytes[8] != 1 or bytes[24] != 1 or self.items.len != 2) return 9;
        \\            return words[2] + @sizeOf(T);
        \\        }
        \\    };
        \\}
    ;
    const api =
        \\const lib = @import("lib.zig");
        \\pub fn List(comptime T: type) type { return lib.Make(T, null); }
    ;
    const push = run ++ "return self.list.push(wrap(x)); } }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("machine.zig");
        \\const State = struct { machine: lib.Machine(.{ .wide = true }) };
        \\fn run(state: *State) u64 { return state.machine.run(4294967338); }
        \\export fn start() u64 { var state: State = undefined; return run(&state); }
        },
        .{ .path = "machine.zig", .bytes = push },
        .{ .path = "api.zig", .bytes = api },
        .{ .path = "lib.zig", .bytes = list ++ "switch (item) { .data => |x| return x + @sizeOf(T), else => {} }" ++ append },
        .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes = "pub const Endian = enum { big, little };" },
    };
    try tests.checkFiles(&s, &files, "start", 4294967338 + @sizeOf(union(enum) { empty, data: u64 }));
    const original = files[0].bytes;
    files[0].bytes = push ++
        \\export fn start() u64 {
        \\    const options = Options{ .wide = true };
        \\    var state = Machine(options){ .list = undefined };
        \\    return state.run(4294967338);
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 4294967338 + @sizeOf(union(enum) { empty, data: u64 }));
    files[0].bytes = original;
    files[1].bytes = run ++
        \\            _ = self.list.push(wrap(x));
        \\            return self.list.push(self.list.items[self.list.items.len - 1]);
        \\        }
        \\    };
        \\}
    ;
    files[3].bytes = backing ++ list ++ grow;
    try tests.checkFiles(&s, &files, "start", 4294967338 + @sizeOf(union(enum) { empty, data: u64 }));
    files[1].bytes = run ++
        \\            _ = self.list.push(wrap(x));
        \\            api.exchange(Value, &self.list.items[self.list.items.len - 1], &self.list.items[self.list.items.len - 2]);
        \\            const first = self.list.pop() orelse return 10;
        \\            const second = self.list.pop() orelse return 11;
        \\            if (second.data != x) return 12;
        \\            return first.data;
        \\        }
        \\    };
        \\}
    ;
    files[2].bytes = api ++
        \\pub fn exchange(comptime T: type, noalias a: *T, noalias b: *T) void {
        \\    const left: []align(@alignOf(T)) u8 = @ptrCast(a);
        \\    const right: []align(@alignOf(T)) u8 = @ptrCast(b);
        \\    for (left, right) |*l, *r| {
        \\        const saved = l.*;
        \\        l.* = r.*;
        \\        r.* = saved;
        \\    }
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 17);
    files[1].bytes = run ++
        \\            _ = self.list.push(wrap(x));
        \\            const value = self.list.pop() orelse return 10;
        \\            _ = self.list.pop();
        \\            if (self.list.pop() != null) return 12;
        \\            return value.data;
        \\        }
        \\    };
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 4294967338);
    // The receiver and its captures must survive queuing the method.
    for (s.committed.?.units.values()) |unit| {
        if (std.mem.eql(u8, unit.file, "machine.zig")) break;
    } else return error.MissingMethod;

    files[1].bytes = run ++
        \\            _ = self.list.push(wrap(x));
        \\            const saved = self.list.items[1];
        \\            self.list.items[1] = self.list.items[0];
        \\            self.list.items[0] = saved;
        \\            const last = self.list.pop() orelse return 10;
        \\            const first = self.list.pop() orelse return 11;
        \\            if (last.data != 17) return 13;
        \\            return first.data;
        \\        }
        \\    };
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 4294967338);

    files[1].bytes = machine ++
        \\        const Value = union(enum) {
        \\            empty, data: Word,
        \\            fn number(v: Value) !Word {
        \\                return switch (v) { .data => |n| n, .empty => error.Empty };
        \\            }
        \\        };
        \\        pub fn run(self: *Self, x: u64) u64 {
        \\            _ = self.list.push(.{ .data = x });
        \\            const a = self.list.items[0].number() catch return 1;
        \\            self.list.items[1] = .{ .data = (self.list.items[1].number() catch return 3) + 5 };
        \\            const old = self.list.items[1];
        \\            self.list.items[1] = switch (old) {
        \\                .empty => .{ .data = 99 },
        \\                .data => |n| .{ .data = n + 7 },
        \\            };
        \\            const b = self.list.pop().?.number() catch return 2;
        \\            return a + b;
        \\        }
        \\    };
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 4294967367);

    // Both stores compile. Only the static view remains valid after run returns.
    const bytes = machine ++
        \\        const Value = union(enum) { empty, data: Word, bytes: []const u8 };
        \\        pub fn run(self: *Self, x: u64) u64 {
    ;
    const store = "return self.list.push(.{ .bytes = buf[0..] }); } }; }";
    files[3].bytes = list ++ append;
    files[1].bytes = bytes ++ "_ = x; const buf = \"hi\";" ++ store;
    const image = try s.compileFiles(&files, "start");
    defer s.gpa.free(image);
    files[1].bytes = bytes ++ "var buf = [_]u8{ @truncate(x), 17 };" ++ store;
    s.gpa.free(try s.compileFiles(&files, "start"));

    // Both lists capture the same union instruction. Their payload sizes
    // depend on different options, then change without editing the list.
    files[0].bytes =
        \\const m = @import("machine.zig");
        \\const State = struct { a: m.Machine(.{ .wide = true }), b: m.Machine(.{ .wide = false }) };
        \\fn run(state: *State) usize { return state.a.measure() * 10 + state.b.measure(); }
        \\export fn start() usize { var state: State = undefined; return run(&state); }
    ;
    files[3].bytes = list ++ "_ = item; _ = self; return @sizeOf(T); } }; }";
    const measure = "pub fn measure(self: *Self) usize { return self.list.push(.empty); } }; }";
    files[1].bytes = machine ++ "const Value = union(enum) { empty, data: Word };" ++ measure;
    try tests.checkFiles(&s, &files, "start", 168);
    var methods: usize = 0;
    for (s.committed.?.units.values()) |unit| {
        if (std.mem.eql(u8, unit.file, "lib.zig")) methods += 1;
    }
    try testing.expectEqual(2, methods);
    files[1].bytes = machine ++ "const Value = union(enum) { empty, data: Word, other: u64 };" ++ measure;
    try tests.checkFiles(&s, &files, "start", 176);
}

test "layout option defaults follow architecture aliases and check the endian declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib =
        \\const cpu_arch = @import("builtin").cpu.arch;
        \\const native = cpu_arch.endian();
        \\const Options = struct { order: Order = native, active: bool = false };
        \\pub fn Wrap(comptime opt: Options) type {
        \\    if (opt.active and opt.order == .little) return struct { n: u32 };
        \\    return struct { n: u8 };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const State = struct { a: lib.Wrap(.{ .active = true }) };
        \\export fn start() usize { return @sizeOf(State); }
        },
        .{ .path = "lib.zig", .bytes = lib ++ "const Order = @import(\"std\").lang.Endian;" },
        .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes = "pub const Endian = enum { big, little };" },
    };
    try tests.checkFiles(&s, &files, "start", 4);
    files[1].bytes = lib ++ "const Order = enum { big, little };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "layout factories bind named options and recompute defaults in the defining file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const A = struct { a: lib.Wrap(.{ .large = true }) };
        \\const B = struct { b: lib.Wrap(.{ .width = 2, .large = true }) };
        \\export fn start() usize { return @sizeOf(A) * 10 + @sizeOf(B); }
    ;
    const head = "const Options = struct { width: u8 = ";
    const tail =
        \\, large: bool = false };
        \\pub fn Wrap(comptime opt: Options) type {
        \\    const T = switch (opt.width) { 8 => u64, 2 => u16, else => @compileError("bad size") };
        \\    if (opt.large) return struct { value: T };
        \\    return struct { small: u8 };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = head ++ "@sizeOf(usize)" ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 82);
    files[1].bytes = head ++ "2" ++ tail;
    try tests.checkFiles(&s, &files, "start", 22);
    files[1].bytes = head ++ "256" ++ tail;
    try testing.expectError(error.OutOfRange, s.beginFiles(&files, "start"));
    // The inactive payload determines the hidden result slot. Its option
    // constants must not consume the first argument's IR index.
    files[0].bytes =
        \\const lib = @import("lib.zig");
        \\const U = union(enum) { data: lib.Data, value: u8 };
        \\fn make(n: u8) U { return .{ .value = n }; }
        \\export fn start() u8 {
        \\    const u = make(42);
        \\    switch (u) { .value => |x| return x, .data => return 0 }
        \\}
    ;
    files[1].bytes = head ++ "8" ++ tail ++ "pub const Data = struct { a: @import(\"lib.zig\").Wrap(.{ .large = true }) };";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "factory reads a nested constant through an imported type parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\fn Row(comptime T: type, comptime extra: usize) type {
        \\    const n = T.cell.width;
        \\    comptime { if (n == 0) @compileError("empty"); }
        \\    return struct { pub const size = T.stride + extra; };
        \\}
        \\export fn start() usize {
        \\    const R = Row(@import("lib.zig").Table, 2);
        \\    return R.size;
        \\}
    ;
    const table = "pub const Table = struct { pub const cell = Cell; ";
    const cell = "const stride: usize = 5; }; const Cell = struct { pub const width = 3; };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = table ++ "pub " ++ cell },
    };
    try tests.checkFiles(&s, &files, "start", 7);
    files[1].bytes = table ++ cell;
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
    files[1].bytes = table ++ "pub const stride: usize = 9; }; const Cell = struct { pub const width = 0; };";
    try testing.expectError(error.ComptimeError, s.beginFiles(&files, "start"));
}

test "a factory constant follows an imported namespace on a captured type across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Table = @import("lib.zig").Table;
        \\fn Row(comptime T: type, comptime extra: usize) type {
        \\    return struct {
        \\        pub const size = T.cell.width;
        \\        pub const stride = size * extra;
        \\    };
        \\}
        \\const Wide = Row(Table, 3);
        \\export fn start() usize {
        \\    const R = Wide;
        \\    return R.stride;
        \\}
        },
        .{ .path = "lib.zig", .bytes = "pub const Table = struct { pub const cell = @import(\"cell.zig\"); };" },
        .{ .path = "cell.zig", .bytes = "pub const width = 7;" },
    };
    try tests.checkFiles(&s, &files, "start", 21);
    files[2].bytes = "pub const width = 11;";
    try tests.checkFiles(&s, &files, "start", 33);
    files[2].bytes = "const width = 11;";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
}

test "sibling aliases follow a factory's forwarded type arguments across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const Cache = struct {
        \\    const Item = struct { id: u32 };
        \\    const Map = lib.Auto(u64, Item);
        \\    map: Map,
        \\};
        \\export fn start() usize { return @sizeOf(Cache); }
    ;
    const lib =
        \\pub fn Auto(comptime K: type, comptime V: type) type { return Custom(K, V); }
        \\fn Custom(comptime K: type, comptime V: type) type { return struct { key: *K, items: []V,
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib ++ " }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 24);
    files[1].bytes = lib ++ " len: usize }; }";
    try tests.checkFiles(&s, &files, "start", 32);
}

test "layout follows a conditional sibling alias to a captured record or void" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime Context: type, comptime skip: bool) type {
        \\    return struct {
        \\        const Selected = if (skip) void else Context;
        \\        const Index = if (skip) u32 else void;
        \\        const width = @sizeOf(Index);
        \\        fn size(_: @This()) usize { return @sizeOf(Selected) + width; }
        \\    };
        \\}
        \\const C = struct { x: u64 };
        \\export fn start() usize {
        \\    const a: Box(C, false) = .{};
        \\    const b: Box(C, true) = .{};
        \\    return a.size() + 3 * b.size();
        \\}
    , "start", 20);
}

test "a conditional factory field resolves its selected declaration literal default" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const enabled = true;
        \\const State = struct {
        \\    pair: if (enabled) lib.Pair(u32, u8) else void = if (enabled) .initial else {},
        \\};
        \\export fn start() u8 { const s: State = .{}; return s.pair.value; }
    ;
    const head = "pub fn Pair(comptime K: type, comptime V: type) type { return struct { key: K, value: V, pub const ";
    const tail = ": @This() = .{ .key = 31, .value = 42 }; }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = head ++ "initial" ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = head ++ "renamed" ++ tail;
    try testing.expectError(error.MissingMember, s.beginFiles(&files, "start"));
}

test "a specialized factory field uses its own declaration literal default" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const State = struct { pair: lib.Pair(u32, u8) = .initial };
        \\fn read(state: State) u32 { return @sizeOf(@TypeOf(state)); }
        \\export fn start() u32 { return read(.{}); }
    ;
    const head = "pub fn Pair(comptime K: type, comptime V: type) type { return struct { key: K, value: V, pub const ";
    const tail = ": @This() = .{ .key = 31, .value = 7 }; }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = head ++ "initial" ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 8);
    files[1].bytes = head ++ "renamed" ++ tail;
    try testing.expectError(error.MissingMember, s.beginFiles(&files, "start"));
}

test "a factory field default calls an inferred constructor with a scalar argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const State = struct { a: lib.Cell(bool), b: lib.Cell(bool), counter: lib.Cell(i32) = .init(42) };
        \\fn make() State { return .{ .a = .init(false), .b = .init(true) }; }
        \\export fn start() i32 {
        \\    const state = make();
        \\    if (state.a.raw or !state.b.raw) return 1;
        \\    return state.counter.raw;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn init(n: T) Self { return .{ .raw = n }; }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "an explicit declaration literal initializes an imported factory field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const State = struct { pair: lib.Pair(u32, u8) };
        \\export fn start() u8 { const s: State = .{ .pair = .initial }; return s.pair.value; }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Pair(comptime K: type, comptime V: type) type {
        \\    return struct { key: K, value: V, pub const initial: @This() = .{ .key = 31, .value = 42 }; };
        \\}
        },
    }, "start", 42);
}

test "record assignment copies an imported factory field without a default" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const State = struct { pair: lib.Pair(u32, u8), count: u8 };
        \\const Box = struct { state: State };
        \\fn put(dst: *Box, src: *const State) void { dst.state = src.*; }
        \\export fn start() u8 {
        \\    var dst: Box = undefined;
        \\    var src: State = undefined;
        \\    src.count = 42;
        \\    put(&dst, &src);
        \\    return dst.state.count;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Pair(comptime K: type, comptime V: type) type { return struct { key: K, value: V }; }
        },
    }, "start", 42);
}

test "bitCast reads a packed factory field by value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Holder = struct { flags: lib.Small(32) };
        \\fn get(x: Holder) u32 { return @bitCast(x.flags); }
        \\export fn start() u8 { return @intCast(get(.{ .flags = .{ .mask = 42 } })); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Small(comptime size: u16) type { return packed struct { mask: @Int(.unsigned, size) }; }
        },
    }, "start", 42);
}

test "a qualified field factory selects storage from an integer argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const A = struct { bits: lib.Static(32), flag: bool };
        \\const B = struct { bits: lib.Static(96), flag: bool };
        \\export fn start() usize { return @sizeOf(A) + @sizeOf(B); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Static(comptime size: usize) type {
        \\    if (size <= @bitSizeOf(usize)) return Small(size) else return Large(size);
        \\}
        \\fn Small(comptime size: u16) type { return packed struct { mask: @Int(.unsigned, size) }; }
        \\fn Large(comptime size: usize) type { return struct { words: [size / 32]u32 }; }
        },
    }, "start", 24);
}

test "a qualified factory alias initializes its nested factory defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const Outer = struct { const Cache = struct {
        \\    const Item = struct { id: u32 };
        \\    const Map = lib.Auto(u64, Item);
        \\}; };
        \\fn read(map: *Outer.Cache.Map) usize { return map.entries.len; }
        \\export fn start() usize {
        \\    var map: Outer.Cache.Map = .{};
        \\    return read(&map);
        \\}
    ;
    const lib =
        \\pub fn Auto(comptime K: type, comptime V: type) type { return Custom(K, V); }
        \\fn Custom(comptime K: type, comptime V: type) type { return struct {
        \\    const Pair = struct { key: K, value: V };
        \\    const Data = @import("list.zig").List(Pair);
        \\    entries: Data = .{},
        \\}; }
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib },
        .{ .path = "list.zig", .bytes = "pub fn List(comptime T: type) type { return struct { pub const Item = T; bytes: [*]u8 = undefined, len: usize = 37 }; }" },
    }, "start", 37);
}

test "a result with a factory field stores mutable and const slices of named records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const File = struct { path: []const u8, md5: [16]u8 = @splat(0) };
        \\const Outer = struct {
        \\    const Cache = struct {
        \\        const Entry = struct { id: u32 };
        \\        const Map = lib.Auto(u64, Entry);
        \\        table: Map,
        \\        dirs: []const File,
        \\        files: []File,
        \\    };
        \\};
        \\fn build(files: []File) !Outer.Cache {
        \\    const table: Outer.Cache.Map = .{};
        \\    return .{ .table = table, .dirs = files, .files = files };
        \\}
        \\fn populate(files: []File) !u8 {
        \\    var cache: Outer.Cache = undefined;
        \\    cache = try build(files);
        \\    cache.files[0].md5[3] = 52;
        \\    return cache.dirs[0].md5[3];
        \\}
        \\export fn start() u8 {
        \\    var files = [_]File{.{ .path = "a" }};
        \\    return populate(&files) catch 1;
        \\}
    ;
    const lib =
        \\pub fn Auto(comptime K: type, comptime V: type) type { return Custom(K, V); }
        \\fn Custom(comptime K: type, comptime V: type) type { return struct {
        \\    pub const Pair = struct { key: K, value: V };
        \\    len: usize = 0,
        \\}; }
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib },
    }, "start", 52);
}

test "nested fields bind both factory arguments in the declaring scope across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const h = @import("holder.zig");
        \\const U = union(enum) { a: h.First, fp: u8 };
        \\const V = union(enum) { a: h.Second, fp: u8 };
        \\export fn start() usize { return @sizeOf(U) * 100 + @sizeOf(V); }
    ;
    const holder =
        \\const pair = @import("pair.zig");
        \\const Small = struct {
        \\    const Key = u8;
        \\    const Value = Word;
        \\    data: pair.Pair(Key, Value),
        \\};
        \\const Big = struct {
        \\    const Key = u64;
        \\    const Value = u16;
        \\    data: pair.Pair(Key, Value),
        \\};
        \\pub const First = struct { inner: Small };
        \\pub const Second = struct { inner: Big };
        \\const Word =
    ;
    const pair = "pub fn Pair(comptime K: type, comptime V: type) type { return extern struct { key: K, value: V";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "holder.zig", .bytes = holder ++ " u32;" },
        .{ .path = "pair.zig", .bytes = pair ++ " }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 1224);
    files[1].bytes = holder ++ " u16;";
    try tests.checkFiles(&s, &files, "start", 624);
    files[2].bytes = pair ++ ", extra: u64 }; }";
    try tests.checkFiles(&s, &files, "start", 2432);
    files[1].bytes = holder ++ " false;";
    try testing.expectError(error.UnsupportedSignature, s.beginFiles(&files, "start"));

    const bank =
        \\const Index = @import("index.zig").Index;
        \\pub fn Pair(comptime K: type, comptime V: type) type {
        \\    return struct {
        \\        const ByKey = Index(K);
        \\        const ByValue = Index(V);
        \\        data: [Selected.count]V,
        \\        const Selected =
    ;
    const index = "pub fn Index(comptime T: type) type { return struct { pub const count = @sizeOf(T)";
    files[1].bytes = holder ++ " u32;";
    files[2].bytes = bank ++ " ByKey; }; }";
    var graph = files ++ [_]Session.Source{.{ .path = "index.zig", .bytes = index ++ "; }; }" }};
    try tests.checkFiles(&s, &graph, "start", 818);
    graph[2].bytes = bank ++ " ByValue; }; }";
    try tests.checkFiles(&s, &graph, "start", 2006);
    graph[3].bytes = index ++ " + 1; }; }";
    try tests.checkFiles(&s, &graph, "start", 2408);
    graph[3].bytes = "pub fn Index(comptime T: type) type { return struct { pub const other = @sizeOf(T); }; }";
    try testing.expectError(error.MissingMember, s.beginFiles(&graph, "start"));
}

test "a two-type factory field takes an alias of another factory's enum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Pool = lib.Pool(struct { n: u32 });
        \\const Id = Pool.Id;
        \\const State = struct { pair: lib.Pair(Id, u8) };
        \\export fn start() usize { return @sizeOf(State); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Pool(comptime T: type) type {
        \\    return struct { value: T, pub const Id = enum(u32) { ready, _ }; };
        \\}
        \\pub fn Pair(comptime Key: type, comptime Value: type) type {
        \\    return struct { key: Key, value: Value };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 8);
}

test "factory method parameters follow an enum alias through another specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib =
        \\pub fn Map(comptime E: type, comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Order = Make(E);
        \\        const Tag = Order.Item;
        \\        const Val = T;
        \\        table: [Order.count]Val,
        \\        pub fn read(self: Self, tag: Tag) Val { return self.table[Order.pos(tag)]; }
        \\    };
        \\}
        \\fn Make(comptime K: type) type {
        \\    return struct {
        \\        pub const Item = K;
        \\        pub const count = @typeInfo(K).@"enum".field_names.len;
        \\        pub fn pos(k: K) usize { return @backingInt(k); }
        \\    };
        \\}
    ;
    const root =
        \\const lib = @import("map.zig");
        \\const C = struct { m: lib.Map(Tag, u64) };
        \\fn read(c: *const C) u64 { return c.m.read(.x); }
        \\export fn start() u8 {
        \\    var c: C = undefined;
        \\    c.m.table[0] = 17;
        \\    c.m.table[1] = 9;
        \\    c.m.table[2] = 42;
        \\    return @intCast(read(&c));
        \\}
        \\const Tag =
    ;
    var files = [_]Session.Source{ .{ .path = "root.zig", .bytes = root ++ " enum { z, y, x };" }, .{ .path = "map.zig", .bytes = lib } };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ " enum { x, y, z };";
    try tests.checkFiles(&s, &files, "start", 17);
}

test "field types evaluate imported zero argument predicates across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib =
        \\pub const Mode = struct {
        \\    pub inline fn enabled() bool { if (!active) return false; return true; }
        \\};
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Mode = @import("lib.zig").Mode;
        \\const State = struct { field: if (Mode.enabled()) u64 else u8 };
        \\export fn start() usize { return @sizeOf(State); }
        },
        .{ .path = "lib.zig", .bytes = lib ++ "const active = true;" },
    };
    try tests.checkFiles(&s, &files, "start", 8);
    files[1].bytes = lib ++ "const active = false;";
    try tests.checkFiles(&s, &files, "start", 1);
}

test "a record field uses a file alias of an options factory enum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Pool = @import("lib.zig").Pool(.{});
        \\const Id = Pool.Id;
        \\const enabled = true;
        \\const Row = struct { id: Id, n: if (enabled) u8 else void };
        \\export fn start() usize { return @sizeOf(Row); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Options = struct { wide: bool = true };
        \\pub fn Pool(comptime opts: Options) type {
        \\    return struct {
        \\        pub const wide = opts.wide;
        \\        pub const Id = enum(u32) { ready = 42, _ };
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 8);
}

test "a nested factory alias sizes optional record elements across a fallible return and copy" {
    const head =
        \\const lib = @import("lib.zig");
        \\const Item = struct {
        \\    bytes: []const u8,
        \\    const Array = lib.Bank(Item.Key, ?Item);
        \\    const Key = enum { a, b,
    ;
    const tail =
        \\    };
        \\};
        \\const Result = struct { items: Item.Array, tag: u8 };
        \\fn load(n: u8) error{Bad}!Result {
        \\    if (n == 0) return error.Bad;
        \\    return .{ .items = undefined, .tag = n };
        \\}
        \\export fn start() u8 {
        \\    var r = load(41) catch |err| switch (err) { error.Bad => return 0 };
        \\    r.tag += 1;
        \\    return r.tag;
        \\}
    ;
    const lib =
        \\pub fn Bank(comptime K: type, comptime V: type) type {
        \\    return struct {
        \\        const Value = V;
        \\        data: [@typeInfo(K).@"enum".field_names.len]Value,
        \\    };
        \\}
    ;
    var files = [_]Session.Source{ .{ .path = "root.zig", .bytes = head ++ tail }, .{ .path = "lib.zig", .bytes = lib } };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ " c, d," ++ tail;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a forwarding field factory can reorder a captured optional record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Key = struct { n: u32 };
        \\const Item = struct { value: u64 };
        \\const Pool = struct { items: lib.Outer(Key, ?Item), n: u8 };
        \\noinline fn init(n: u8) Pool { return .{ .items = undefined, .n = n }; }
        \\export fn start() u8 { const x = init(42); return x.n; }
        },
        .{ .path = "lib.zig", .bytes =
        \\fn Inner(comptime V: type, comptime K: type) type {
        \\    return struct { entries: [2]V, pub const KeyType = K; };
        \\}
        \\pub fn Outer(comptime K: type, comptime V: type) type { return Inner(V, K); }
        },
    }, "start", 42);
}

test "a field factory accepts optional record types alongside comptime values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Key = struct { n: u32 };
        \\const Item = struct { value: u64 };
        \\const Pool = struct { items: lib.Box(Key, ?Item, 8), n: u8 };
        \\noinline fn init(n: u8) Pool { return .{ .items = undefined, .n = n }; }
        \\export fn start() u8 { const x = init(42); return x.n; }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Box(comptime K: type, comptime V: type, comptime count: u8) type {
        \\    return struct {
        \\        bytes: [count]u8,
        \\        pub const KeyType = K;
        \\        pub const Value = V;
        \\    };
        \\}
        },
    }, "start", 42);
}

test "a typed local uses the nested factory alias for its initializer and methods" {
    const root =
        \\const lib = @import("lib.zig");
        \\const Item = struct {
        \\    bytes: []const u8,
        \\    const Array = lib.Bank(Item.Key, ?Item);
        \\    const Key = enum { a, b, c };
        \\};
        \\const Entry = struct {
        \\    n: u32,
        \\    const Array = lib.Bank(Entry.Key, ?Entry);
        \\    const Key = enum { a, b, c };
        \\};
        \\const Result = struct { items: Entry.Array };
        \\fn load() Result {
        \\    var items: Entry.Array = .filled(null);
        \\    items.put(.b, .{ .n = 42 });
        \\    return .{ .items = items };
        \\}
        \\export fn start() u8 {
        \\    var items: Item.Array = .filled(null);
        \\    items.put(.b, .{ .bytes = "hello" });
        \\    if (items.get(.a) != null or items.get(.c) != null) return 1;
        \\    const b = items.get(.b) orelse return 2;
        \\    if (b.bytes.len != 5) return 3;
        \\    var more: Item.Array = .filled(.{ .bytes = "xy" });
        \\    more.put(.a, null);
        \\    if (more.get(.a) != null or more.get(.c) == null) return 4;
        \\    const result = load();
        \\    if (result.items.get(.a) != null) return 5;
        \\    const entry = result.items.get(.b) orelse return 6;
        \\    return @intCast(entry.n);
        \\}
    ;
    const lib =
        \\pub fn Bank(comptime K: type, comptime V: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Value = V;
        \\        data: [@typeInfo(K).@"enum".field_names.len]Value,
        \\        pub fn filled(v: Value) Self {
        \\            var self: Self = undefined;
        \\            @memset(&self.data, v);
        \\            return self;
        \\        }
        \\        pub fn put(self: *Self, key: K, v: Value) void { self.data[@backingInt(key)] = v; }
        \\        pub fn get(self: Self, key: K) Value { return self.data[@backingInt(key)]; }
        \\    };
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = lib } }, "start", 42);
}

test "factory methods read and write present and absent record elements through a type alias" {
    const root =
        \\const lib = @import("lib.zig");
        \\const Item = struct {
        \\    bytes: []const u8,
        \\    const Array = lib.Bank(Item.Key, ?Item);
        \\    const Key = enum { a, b, c };
        \\};
        \\const Result = struct { items: Item.Array, tag: u8 };
        \\fn load(n: u8) error{Bad}!Result {
        \\    if (n == 0) return error.Bad;
        \\    return .{ .items = .{ .data = .{ null, .{ .bytes = "hello" }, null } }, .tag = n };
        \\}
        \\fn move(r: *Result) void {
        \\    r.items.set(.a, r.items.get(.b));
        \\    r.items.set(.b, null);
        \\}
        \\export fn start() u8 {
        \\    var r = load(41) catch |err| switch (err) { error.Bad => return 0 };
        \\    r.tag += 1;
        \\    if (r.items.get(.b) == null or r.items.get(.a) != null) return 0;
        \\    move(&r);
        \\    if (r.items.get(.b) != null) return 1;
        \\    const item = r.items.get(.a) orelse return 2;
        \\    if (item.bytes[1] != 'e') return 3;
        \\    return r.tag;
        \\}
    ;
    const lib =
        \\pub fn Bank(comptime K: type, comptime V: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Value = V;
        \\        data: [@typeInfo(K).@"enum".field_names.len]Value,
        \\        pub fn get(self: Self, key: K) Value { return self.data[@backingInt(key)]; }
        \\        pub fn set(self: *Self, key: K, value: Value) void { self.data[@backingInt(key)] = value; }
        \\    };
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = lib } }, "start", 42);
}

test "a file factory alias takes a qualified type and count in a field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const List = @import("lib.zig").List;
        \\const Types = struct { pub const Row = struct { n: u32 }; };
        \\const enabled = true;
        \\const State = struct { items: List(Types.Row, 3), flag: if (enabled) u8 else void };
        \\export fn start() usize { return @sizeOf(State); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn List(comptime T: type, comptime n: usize) type { return struct { slots: [n]T }; }
        },
    };
    try tests.checkFiles(&s, &files, "start", 16);
}

test "factory array lengths reflect the captured enum's declared names" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const h = @import("holder.zig");
        \\const A = union(enum) { a: h.First, end };
        \\const B = union(enum) { b: h.Second, end };
        \\export fn start() usize { return @sizeOf(A) * 100 + @sizeOf(B); }
    ;
    const holder =
        \\const lib = @import("lib.zig");
        \\pub const First = struct { data: lib.Bank(Key, u16) };
        \\pub const Second = struct { data: lib.Bank(Other, u16) };
        \\const Other = enum(u8) { x, y, z, _ };
        \\const Key =
    ;
    const lib =
        \\pub fn Bank(comptime K: type, comptime V: type) type {
        \\    return struct {
        \\        const Info = Index(K);
        \\        data: [Info.count]V,
        \\    };
        \\}
        \\fn Index(comptime T: type) type {
    ;
    const direct = lib ++
        \\    return struct { pub const count: comptime_int = @typeInfo(T).@"enum".field_names.len; };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "holder.zig", .bytes = holder ++ " enum(u8) { a = 5, b = 90 };" },
        .{ .path = "lib.zig", .bytes = direct },
    };
    try tests.checkFiles(&s, &files, "start", 608);
    files[1].bytes = holder ++ " enum(u8) { a, b, c, d };";
    try tests.checkFiles(&s, &files, "start", 1008);
    files[1].bytes = holder ++ " u8;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));

    files[2].bytes = lib ++
        \\    const n = @typeInfo(T).@"enum".field_names.len;
        \\    if (n == 2) return struct { pub const count = @compileError("two keys"); };
        \\    return struct {
        \\        pub const unused = @compileError("unused member");
        \\        pub const count: comptime_int = n;
        \\    };
        \\}
    ;
    files[1].bytes = holder ++ " enum(u8) { a, b, c, d };";
    try tests.checkFiles(&s, &files, "start", 1008);
    files[1].bytes = holder ++ " enum(u8) { a, b };";
    try testing.expectError(error.ComptimeError, s.beginFiles(&files, "start"));
    files[1].bytes = holder ++ " enum(u8) { a };";
    try tests.checkFiles(&s, &files, "start", 408);

    files[2].bytes = lib ++
        \\    const n = @typeInfo(T).@"enum".field_names.len;
        \\    @setEvalBranchQuota(budget(n));
        \\    inline for (0..1001) |_| {}
        \\    return struct { pub const count: comptime_int = n; };
        \\}
        \\fn budget(n: usize) usize { return n * 500; }
    ;
    files[1].bytes = holder ++ " enum(u8) { a, b, c, d };";
    try tests.checkFiles(&s, &files, "start", 1008);
    files[1].bytes = holder ++ " enum(u8) { a };";
    try testing.expectError(error.BranchQuotaExceeded, s.beginFiles(&files, "start"));

    files[2].bytes = lib ++
        \\    const n = @typeInfo(T).@"enum".field_names.len;
        \\    var values = @typeInfo(T).@"enum".field_values[1..n].*;
        \\    values[0] = values[1] + 2;
        \\    if (values[0] != 4) @compileError("wrong element");
        \\    if (@typeInfo(T).@"enum".field_values[1] != 1) @compileError("aliased reflection");
        \\    const size = values.len + 1;
        \\    return struct { pub const count: comptime_int = size; };
        \\}
    ;
    files[1].bytes = holder ++ " enum(u8) { a, b, c, d };";
    try tests.checkFiles(&s, &files, "start", 1008);
    files[1].bytes = holder ++ " enum(u8) { a, b };";
    try testing.expectError(error.IndexOutOfBounds, s.beginFiles(&files, "start"));
}

test "imported extern records place named packed fields, aliases and arrays in declaration order" {
    const root =
        \\const R = @import("api.zig").R;
        \\fn size(comptime T: type) usize { return @sizeOf(T); }
        \\export fn start() usize {
        \\    return size(R) * 10000000000 + @alignOf(R) * 100000000 + @offsetOf(R, "mask") * 1000000 +
        \\        @offsetOf(R, "id") * 10000 + @offsetOf(R, "stamp") * 100 + @offsetOf(R, "tail");
        \\}
    ;
    const api =
        \\const Id = u16;
        \\const Stamp = extern struct { sec: i64, nanos: u32 };
        \\pub const R = extern struct { tag: u8, mask: Mask, id: Id, stamp: Stamp, tail: [3]u32 };
        \\
    ;
    var files = [_]Session.Source{ .{ .path = "root.zig", .bytes = root }, .{ .path = "api.zig", .bytes = undefined } };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ u32, u64, u128, u32 }) |T| {
        const name = @typeName(T);
        const Mask = packed struct(T) { flags: T };
        const R = extern struct { tag: u8, mask: Mask, id: u16, stamp: extern struct { sec: i64, nanos: u32 }, tail: [3]u32 };
        files[1].bytes = api ++ "const Mask = packed struct(" ++ name ++ ") { flags: " ++ name ++ " };";
        try tests.checkFiles(&s, &files, "start", @sizeOf(R) * 10000000000 + @alignOf(R) * 100000000 + @offsetOf(R, "mask") * 1000000 +
            @offsetOf(R, "id") * 10000 + @offsetOf(R, "stamp") * 100 + @offsetOf(R, "tail"));
    }
    inline for (.{ "packed struct { flags: u32 }", "packed struct(u24) { flags: u24 }", "struct { flags: u32 }" }) |bad| {
        files[1].bytes = api ++ "const Mask = " ++ bad ++ ";";
        try testing.expectError(error.UnsupportedUnionType, s.beginFiles(&files, "start"));
    }
}

test "extern register arrays use the context's scalar alias, not the caller's" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Reader = struct {
        \\    const Gpr = u8;
        \\    fn read() usize { return @sizeOf(Context) + @sizeOf(Gpr); }
        \\};
        \\export fn start() usize { return Reader.read(); }
        \\const Context = extern struct { x: [31]Gpr, sp: Gpr, pc: Gpr, pub const Gpr = Word;
    ;
    try tests.checkSource(&s, source ++ "const Word = u64; };", "start", 265);
    try tests.checkSource(&s, source ++ "const Word = u32; };", "start", 133);
    try testing.expectError(error.NameTooDeep, s.begin(source ++ "const Word = Gpr; };", "start"));
}

test "file checks and replay follow nested extern layouts without runtime records" {
    const body =
        \\const UnusedContext = extern struct { x: [31]Gpr, sp: Gpr, pub const Gpr: type = u64; };
        \\const Outer = extern struct { tag: u8, flags: Flags, pairs: [2]Pair, tail: [1]u32 };
        \\const Flags = packed struct(u32) { active: bool = false, pad: u31 = 0 };
        \\const Id = u32;
        \\fn assert(ok: bool) void { if (!ok) unreachable; }
        \\export fn start() u64 { return @sizeOf(Outer); }
        \\
    ;
    const small = body ++ "const Pair = extern struct { id: Id, value: u16 };\n";
    const large = body ++ "const Pair = extern struct { id: Id, value: u64 };\n";
    const guard = "comptime { assert(@sizeOf(Outer) == 28); }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try check(&s, small ++ guard, 28);
    try testing.expectError(error.ReachedUnreachable, s.begin(large ++ guard, "start"));
    try check(&s, large ++ "comptime { assert(@sizeOf(Outer) == 48); }", 48);
    testing.allocator.free(try s.compile(large, "start"));
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.ExpressionTooDeep, s.begin(body ++ "const Pair = extern struct { parent: Outer };", "start"));
}

test "scalar replay checks packed field widths and nested array stride" {
    const body =
        \\const Packet = extern struct { flags: Flags, data: [3]u8 };
        \\const bytes = @sizeOf([2]Packet);
        \\export fn start() u64 { return bytes; }
        \\
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try check(&s, body ++ "const Flags = packed struct(u16) { n: u16 };", 12);
    try check(&s, body ++ "const Flags = packed struct(u64) { n: u64 };", 32);
    try testing.expectError(error.TypeMismatch, s.begin(body ++ "const Flags = packed struct(u64) { n: u16 };", "start"));
}

test "layout queries bind generic types, aliases and unevaluated expressions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\inline fn shape(comptime T: type, x: T) usize {
        \\    const U = @TypeOf(x);
        \\    return @sizeOf([2][3]T) * 10000 + @alignOf(U) * 100 + @bitSizeOf(@TypeOf(x));
        \\}
        \\const stride = @sizeOf(Alias);
        \\export fn start() usize { return shape(bool, true) + shape(Alias, 1) + stride + @sizeOf(@TypeOf(other())); }
    ;
    inline for (.{ u16, u32 }, .{ "u16", "u32" }) |T, name| {
        const source = "const Alias = " ++ name ++ "; fn other() u64 { unreachable; }\n" ++ body;
        const expected = 60101 + @sizeOf([2][3]T) * 10000 + @alignOf(T) * 100 + @bitSizeOf(T) + @sizeOf(T) + 8;
        try check(&s, source, expected);
    }
}

test "factory array layout follows a CPU-selected import's named record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const builtin = @import(\"builtin\"); const enabled = builtin.cpu.has(.x86, .";
    const tail =
        \\);
        \\const api = if (builtin.cpu.arch == .x86_64 and enabled) @import("wide.zig") else @import("small.zig");
        \\export fn start() usize { return api.size(); }
    ;
    const body =
        \\fn Row(comptime n: usize) type { return struct { cells: [n + 1]Cell }; }
        \\pub fn size() usize { return @sizeOf(Row(2)); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "avx" ++ tail },
        .{ .path = "small.zig", .bytes = "const Cell = struct { x: u16 };" ++ body },
        .{ .path = "wide.zig", .bytes = "const Cell = struct { x: u32 align(16) };" ++ body },
    };
    try tests.checkFiles(&s, &files, "start", 6);
    files[0].bytes = head ++ "sse2" ++ tail;
    try tests.checkFiles(&s, &files, "start", 48);
    files[2].bytes = "const Cell = u32;" ++ body;
    try tests.checkFiles(&s, &files, "start", 12);
}

test "an options factory lays out a nested multi-argument field call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const State = struct { data: lib.Buffer(.{}) };
        \\export fn start() usize { return @sizeOf(State); }
        },
        .{ .path = "lib.zig", .bytes =
        \\const api = @import("api.zig");
        \\pub const Options = struct { count: usize = 3 };
        \\pub fn Buffer(comptime opts: Options) type {
        \\    return struct { entries: api.Table(u32, opts.count), flag: u8 };
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\pub fn Table(comptime T: type, comptime n: usize) type { return struct { slots: [n]T }; }
        },
    };
    try tests.checkFiles(&s, &files, "start", 16);
}

test "factory array defaults fit the receiver element type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn Level(comptime n: usize) type { return struct { x: [1 << n]u16 = @splat(";
    const tail =
        \\),
        \\        fn read(self: *@This()) u16 { return self.x[(1 << n) - 1]; }
        \\    };
        \\}
        \\export fn start() u8 { var v: Level(2) = .{}; return @intCast(v.read() / 32); }
    ;
    try tests.checkSource(&s, head ++ "1024" ++ tail, "start", 32);
    try testing.expectError(error.OutOfRange, s.begin(head ++ "65536" ++ tail, "start"));
}

test "array and direct sibling receivers call separate method specializations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tree = struct {
        \\    slots: [3]Level(2) = @splat(.{}),
        \\    single: Level(3) = .{},
        \\    fn Level(comptime n: usize) type {
        \\        return struct {
        \\            x: [1 << n]u16 = @splat(1024),
        \\            fn read(self: *@This()) u16 { return self.x[(1 << n) - 1] + @as(u16, @intCast(n)); }
        \\        };
        \\    }
        \\};
        \\fn read(t: *Tree, i: usize) u16 { return t.slots[i].read() + t.single.read(); }
        \\export fn start() u8 { var v: Tree = .{}; return @intCast(read(&v, 1) - 2048); }
    , "start", 5);
}

test "a factory field checks a qualified row type before using a declaration literal" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const bag =
        \\pub fn Bag(T: type) type {
        \\    return struct {
        \\        comptime { if (@sizeOf(T) != 4) @compileError("wrong size"); }
        \\        pub const empty: @This() = .{ .count = 0 };
        \\        count: usize,
        \\    };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Self = @This();
        \\bag: lib.Bag(lib.Outer.Row),
        \\export fn start() usize {
        \\    var v: Self = .{ .bag = .empty };
        \\    v.bag.count += 42;
        \\    return v.bag.count;
        \\}
        },
        .{ .path = "lib.zig", .bytes = bag ++ "pub const Outer = struct { pub const Row = struct { n: u32 }; };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = bag ++ "pub const Outer = struct { pub const Row = struct { n: u64 }; };";
    try testing.expectError(error.ComptimeError, s.beginFiles(&files, "start"));
}

test "record assignment copies an options factory alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Buffer = @import("lib.zig").Buffer(.{});
        \\const State = struct { data: Buffer, count: u8 };
        \\const Box = struct { state: State };
        \\fn put(dst: *Box, src: *const State) void { dst.state = src.*; }
        \\export fn start() u8 {
        \\    var dst: Box = undefined;
        \\    var src: State = undefined;
        \\    src.count = 42;
        \\    put(&dst, &src);
        \\    return dst.state.count;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Options = struct { count: usize = 3 };
        \\pub fn Buffer(comptime options: Options) type { return struct { bytes: [options.count]u8 }; }
        },
    }, "start", 42);
}

test "a field alias specializes imported factory options" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib =
        \\pub const Options = struct { count: usize = 3 };
        \\pub fn Buffer(comptime options: Options) type { return struct { bytes: [options.count]u8 }; }
    ;
    const body =
        \\const enabled = true;
        \\const Holder = struct { data: if (enabled) Buffer else void, flag: u8 };
        \\export fn start() usize { return @sizeOf(Holder); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const Buffer = @import(\"lib.zig\").Buffer(.{});" ++ body },
        .{ .path = "lib.zig", .bytes = lib },
    };
    try tests.checkFiles(&s, &files, "start", 4);
    files[0].bytes = "const Buffer = @import(\"lib.zig\").Buffer(.{ .count = 6 });" ++ body;
    try tests.checkFiles(&s, &files, "start", 7);
}
