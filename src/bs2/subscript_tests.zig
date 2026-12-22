const std = @import("std");
const assert = std.debug.assert;
const Io = std.Io;
const testing = std.testing;
const gpa = testing.allocator;

const ir = @import("ir");
const memory = @import("memory");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "named indexed field stores use the selected optional field as result location" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { a: ?u64, b: ?u64 };
        \\fn set(comptime field: []const u8, items: []R, i: u32, disc: u32, val: i64) error{Bad}!u32 {
        \\    @field(items[i], field) = if (disc != 0) @bitCast(val) else null;
        \\    return 0;
        \\}
        \\fn clear(comptime field: []const u8, item: *R) void {
        \\    @field(item.*, field) = null;
        \\}
        \\export fn start() u8 {
        \\    var items = [_]R{ .{ .a = 17, .b = 7 }, .{ .a = 3, .b = 1 } };
        \\    _ = set("b", &items, 1, 1, 25) catch return 2;
        \\    _ = set("a", &items, 1, 0, 123) catch return 3;
        \\    clear("b", &items[0]);
        \\    if (items[1].a != null or items[0].b != null) return 4;
        \\    return @intCast(items[0].a.? + items[1].b.?);
        \\}
    , "start", 42);
}

test "borrowing through a table of many pointers resolves the captured record stride" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { x: u32, y: u8 };
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        rows: [][*]T,
        \\        fn get(self: *@This(), i: usize, j: usize) *T { return &self.rows[i][j]; }
        \\        fn read(self: *@This(), i: usize, j: usize) u8 {
        \\            const p = &self.rows[i][j];
        \\            return p.y;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var items = [_]Item{ .{ .x = 12, .y = 3 }, .{ .x = 4, .y = 42 } };
        \\    var row: [*]Item = &items;
        \\    var data = [2]usize{ @intFromPtr(&row), 1 };
        \\    var table: Table(Item) = undefined;
        \\    @memcpy(@as([*]u8, @ptrCast(&table))[0..16], @as([*]const u8, @ptrCast(&data))[0..16]);
        \\    if (table.read(0, 0) != 3) return 1;
        \\    return table.get(0, 1).y;
        \\}
    , "start", 42);
}

test "array pointers borrow slice descriptors for indexed reads and writes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn copy(dst: *[3][]const u8, src: []const []const u8) void {
        \\    for (src, 0..) |arg, index| dst[index] = arg;
        \\}
        \\fn read(rows: *const [3][]const u8, i: usize) u8 {
        \\    return rows[i][rows[i].len - 1];
        \\}
        \\export fn start() u8 {
        \\    var dst: [3][]const u8 = undefined;
        \\    dst[2] = "!";
        \\    copy(&dst, &.{ "x", "a*" });
        \\    if (read(&dst, 0) != 'x' or read(&dst, 2) != '!') return 1;
        \\    return read(&dst, 1);
        \\}
    , "start", 42);
}

test "a fallible array of slices passes by value" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn list(k: u8, name: []const u8) ![3][]const u8 {
        \\    return switch (k) {
        \\        1 => .{ "X", name, "Y" },
        \\        2 => .{ "Z", "Y", name },
        \\        else => error.Bad,
        \\    };
        \\}
        \\fn read(args: [3][]const u8) u8 { return args[1][1]; }
        \\export fn start() u8 { return read(list(1, "a*") catch return 1); }
    , "start", 42);
}

test "external many pointer strides over nested values beside a slice" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pos = struct { n: u32 };
        \\const Range = struct { a: Pos, b: Pos };
        \\const Row = struct { range: Range, text: []const u8 };
        \\fn read(p: [*]align(@alignOf(Row)) u8) u8 {
        \\    const rows: [*]Row = @ptrCast(p);
        \\    return @intCast(rows[1].range.b.n);
        \\}
        \\export fn start() u8 {
        \\    var buf: [@sizeOf(Row) * 2]u8 align(@alignOf(Row)) = @splat(0);
        \\    buf[@sizeOf(Row) + @offsetOf(Row, "range") + @offsetOf(Range, "b")] = 42;
        \\    return read(&buf);
        \\}
    , "start", 42);
}

test "destructuring a block result keeps both optional slices" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn f(a: ?[]const u8, b: ?[]const u8) u8 {
        \\    const x, const y = blk: {
        \\        const left = a;
        \\        const right = b;
        \\        break :blk .{ left, right };
        \\    };
        \\    if (x != null) return 1;
        \\    const r = y orelse return 2;
        \\    return r[0];
        \\}
        \\export fn start() u8 { return f(null, "*"); }
    , "start", 42);
}

test "a captured entry updates a field through its mutable pointer" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { id: u8, refs: u8 };
        \\const Entry = struct { value_ptr: *Row };
        \\fn bump(entry: ?Entry) void {
        \\    if (entry) |kv| kv.value_ptr.refs += 1;
        \\}
        \\export fn start() u8 {
        \\    var r: Row = .{ .id = 9, .refs = 41 };
        \\    bump(null);
        \\    bump(.{ .value_ptr = &r });
        \\    if (r.id != 9) return 1;
        \\    return r.refs;
        \\}
    , "start", 42);
}

test "a for pointer capture initializes a union field" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Size = union(enum) { one, named: []const u8 };
        \\const Item = struct { size: Size };
        \\fn set(items: []Item) void {
        \\    for (items) |*item| {
        \\        item.size = .{ .named = "abc" };
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var items: [2]Item = undefined;
        \\    set(&items);
        \\    return @intCast(36 + items[0].size.named.len + items[1].size.named.len);
        \\}
    , "start", 42);
}

test "a sibling result forwards a slice of tagged unions" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Content = union(enum) { text: []const u8, node: *Node };
        \\const Node = struct {
        \\    children: []Content,
        \\    const Iterator = struct { items: []Content, i: usize };
        \\    fn iterator(self: Node) Iterator {
        \\        return .{ .items = self.children, .i = 7 };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var items: [35]Content = undefined;
        \\    const node = Node{ .children = &items };
        \\    const it = node.iterator();
        \\    return @intCast(it.i + it.items.len);
        \\}
    , "start", 42);
}

test "concatenating mutable record arrays snapshots their slice descriptors" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { text: []const u8 };
        \\export fn start() u8 {
        \\    var rows = [_]R{.{ .text = "aa" }};
        \\    const before = rows ++ rows;
        \\    rows[0].text = "abcd";
        \\    return @intCast(before[1].text.len + 10 * rows[0].text.len);
        \\}
    , "start", 42);
}

test "a loop initializes a tagged field through an indexed record address" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u8, other };
        \\const R = struct { value: U };
        \\export fn start() u8 {
        \\    const items = [_]R{.{ .value = .other }};
        \\    var total: u8 = 0;
        \\    for (0..2) |_| {
        \\        var batch = items ++ items;
        \\        batch[1].value = .{ .n = 21 };
        \\        total += batch[1].value.n;
        \\    }
        \\    return total;
        \\}
    , "start", 42);
}

test "an array of tuples keeps the resolved union and the adjacent slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u8, other };
        \\export fn start() u8 {
        \\    const cases = [_]struct { U, []const u8 }{
        \\        .{ .{ .n = 37 }, "abc" },
        \\        .{ .other, "xy" },
        \\    };
        \\    var total: u8 = 0;
        \\    for (cases) |item| {
        \\        switch (item[0]) { .n => |n| total += n, .other => {} }
        \\        total += @intCast(item[1].len);
        \\    }
        \\    return total;
        \\}
    , "start", 42);
}

test "a sibling result copies a sentinel slice alongside a qualified enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Info = struct { const Kind = enum { a, b }; };
        \\const Parser = struct {
        \\    const Iter = struct { src: [:0]const u8, kind: Info.Kind };
        \\    fn iter(src: [:0]const u8) Iter { return .{ .src = src, .kind = .a }; }
        \\};
        \\export fn start() u8 { return Parser.iter("*").src[0]; }
    , "start", 42);
}

test "an indexed union payload accepts a record assignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { a: u8, b: u8 };
        \\const U = union { pair: Pair, other: u16 };
        \\fn update(rows: []U, i: usize) void { rows[i].pair = .{ .a = 17, .b = 25 }; }
        \\export fn start() u8 {
        \\    var rows = [_]U{ .{ .other = 5 }, .{ .pair = .{ .a = 1, .b = 2 } } };
        \\    update(&rows, 1);
        \\    return rows[1].pair.a + rows[1].pair.b;
        \\}
    , "start", 42);
}

test "a tuple array initializer resolves a record alias in the declaring file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = @This();
        \\n: u8,
        \\inline fn read(comptime a: anytype) u8 { return a[0][1].n + @as(u8, @intCast(a[0][0].len)); }
        \\const answer = blk: {
        \\    break :blk read([_]struct { []const u8, V }{ .{ "xy", .{ .n = 40 } } });
        \\};
        \\export fn start() u8 { return answer; }
    , "start", 42);
}

test "comptime tuple rows retain both optional payload and presence" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = @This();
        \\n: ?u8,
        \\inline fn read(comptime a: anytype) u8 { return (a[0][1].n orelse 0) + (a[1][1].n orelse 2); }
        \\const answer = blk: {
        \\    break :blk read([_]struct { []const u8, V }{ .{ "xy", .{ .n = 40 } }, .{ "x", .{ .n = null } } });
        \\};
        \\export fn start() u8 { return answer; }
    , "start", 42);
}

test "a typed mutable local copies the current record capture on every iteration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u32 };
        \\export fn start() u32 {
        \\    const items = [_]Item{ .{ .n = 10 }, .{ .n = 30 } };
        \\    var sum: u32 = 0;
        \\    for (items) |first| {
        \\        var prev: Item = first;
        \\        prev.n += 1;
        \\        sum += prev.n;
        \\    }
        \\    return sum;
        \\}
    , "start", 42);
}

test "switch joins null and a slice of a qualified enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Self = @This();
        \\const Parent = struct { const Code = enum(u32) { a, b, _ }; };
        \\fn pick(xs: []const Parent.Code, n: usize) ?[]const Self.Parent.Code {
        \\    const slice: ?[]const Self.Parent.Code = switch (n) { 0 => null, else => xs };
        \\    return slice;
        \\}
        \\export fn start() u8 {
        \\    if (pick(&.{.a}, 0) != null) return 7;
        \\    return @intCast((pick(&.{.a, .b}, 2) orelse return 0).len);
        \\}
    , "start", 2);
}

test "return a mutable slice of ordinary union storage from a many pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Op = struct { pub const Storage = union { n: u8, word: usize }; };
        \\fn view(base: usize, len: usize) []Op.Storage {
        \\    const ptr: [*]Op.Storage = @ptrFromInt(base);
        \\    return ptr[0..len];
        \\}
        \\export fn start() u8 {
        \\    var data: [4]usize = undefined;
        \\    const items = view(@intFromPtr(&data), 2);
        \\    items[0] = .{ .n = 2 };
        \\    items[1] = .{ .n = 40 };
        \\    return items[0].n + items[1].n;
        \\}
    , "start", 42);
}

test "replace a mutable slice in an array field through a pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Context = struct { vec: [1][]u8 };
        \\fn write(c: *Context, bytes: []u8) void {
        \\    c.vec[0] = bytes[1..];
        \\    c.vec[0][0] = 42;
        \\}
        \\export fn start() u8 {
        \\    var c: Context = undefined;
        \\    var bytes = [_]u8{ 1, 2 };
        \\    write(&c, &bytes);
        \\    return bytes[1];
        \\}
    , "start", 42);
}

test "return a tagged union from an indexed array field after advancing the index" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Event = union(enum) { ready, data: usize, text: []const u8 };
        \\fn Queue(comptime T: type) type { return struct {
        \\    buf: [2]T = undefined,
        \\    index: usize = 1,
        \\    fn pop(self: *@This()) T {
        \\        const event = self.buf[self.index];
        \\        if (self.index != 0) self.index = 0;
        \\        return event;
        \\    }
        \\}; }
        \\export fn start() u8 {
        \\    var q: Queue(Event) = undefined;
        \\    q.index = 1;
        \\    q.buf[1] = .{ .data = 42 };
        \\    const event = q.pop();
        \\    return @intCast(event.data + q.index);
        \\}
    , "start", 42);
}

test "anytype loop recovers the record element of a forwarded factory field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Child = struct { id: u32 };
        \\const Row = struct { children: lib.List(Child) };
        \\fn sum(list: anytype) u32 {
        \\    var n: u32 = 0;
        \\    for (list.items) |item| n += item.id;
        \\    return n;
        \\}
        \\fn total(row: Row) u32 { return sum(row.children); }
        \\export fn start() u32 {
        \\    var buf = [_]Child{ .{ .id = 8 }, .{ .id = 34 } };
        \\    const list: lib.List(Child) = .{ .items = &buf, .capacity = 2 };
        \\    return total(.{ .children = list });
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\const Mode = enum { special };
        \\pub fn List(comptime T: type) type { return Make(T, null); }
        \\fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        items: Slice, capacity: usize,
        \\    };
        \\}
        },
    }, "start", 42);
}

test "destructure a runtime union capture into an optional record and a bool" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = struct { x: u32, y: u32 };
        \\const State = union(enum) { initial, hit: struct { point: P, flag: bool } };
        \\fn read(out: *u8, state: State) error{Bad}!void {
        \\    var point: ?P, const flag: bool = switch (state) {
        \\        .initial => .{ null, false },
        \\        .hit => |h| .{ h.point, h.flag },
        \\    };
        \\    if (point) |pt| { point = null; out.* = if (flag) @intCast(pt.x) else 1; return; }
        \\    try read(out, .{ .hit = .{ .point = .{ .x = 42, .y = 4 }, .flag = true } });
        \\}
        \\export fn start() u8 { var n: u8 = 0; read(&n, .initial) catch return 1; return n; }
    , "start", 42);
}

test "destructure into a new mutable optional record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Point = struct { x: u32, y: u32 };
        \\fn read(p: Point) u8 {
        \\    var a: ?Point, const b: u8 = .{ p, 2 };
        \\    const n: u8 = @intCast(a.?.x);
        \\    a = null;
        \\    return if (a == null) n + b else 1;
        \\}
        \\export fn start() u8 { return read(.{ .x = 40, .y = 9 }); }
    , "start", 42);
}

test "qualified union slice fields check identity and const when borrowing a parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const n = @import(\"node.zig\"); const View = struct { items: ";
    const tail =
        \\ };
        \\fn run(items: []const n.Node) u8 {
        \\    const v = View{ .items = items };
        \\    return v.items[1].b;
        \\}
        \\export fn start() u8 {
        \\    var data = [_]n.Node{ .{ .a = 3 }, .{ .b = 42 } };
        \\    const items: []n.Node = &data;
        \\    return run(items);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "[]const n.Node" ++ tail },
        .{ .path = "node.zig", .bytes =
        \\pub const Node = union(enum) { a: u16, b: u8 };
        \\pub const Other = union(enum) { a: u16, b: u8 };
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "[]n.Node" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ "[]const n.Other" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a const union slice parameter borrows a mutable slice field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { a: u8, b: u16 };
        \\const List = struct { items: []Item };
        \\fn read(items: []const Item) u8 { return items[0].a + @as(u8, @intCast(items.len)); }
        \\export fn start() u8 {
        \\    var data = [_]Item{ .{ .a = 40 }, .{ .b = 9 } };
        \\    const list = List{ .items = &data };
        \\    return read(list.items);
        \\}
    , "start", 42);
}

test "compaction copies a record with a tagged slice field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const item = "const Item = struct { value: union(enum) { bytes: []const u8, int: u31 } };\n";
    try tests.checkSource(&s, item ++
        \\fn compact(items: []Item) usize {
        \\    var n: usize = 0;
        \\    for (items) |it| {
        \\        if (it.value == .int) continue;
        \\        items[n] = it;
        \\        n += 1;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    var a = [_]Item{ .{ .value = .{ .int = 1 } }, .{ .value = .{ .bytes = "*" } } };
        \\    if (compact(&a) != 1) return 1;
        \\    return a[0].value.bytes[0];
        \\}
    , "start", 42);
    try tests.checkSource(&s, item ++
        \\fn put(out: []Item) void {
        \\    var bytes = [_]u8{42};
        \\    const it = Item{ .value = .{ .bytes = &bytes } };
        \\    out[0] = it;
        \\}
        \\export fn start() u8 {
        \\    var a = [_]Item{ .{ .value = .{ .int = 1 } } };
        \\    put(&a);
        \\    return 0;
        \\}
    , "start", 0);
}

test "a computed subscript copies a row from a slice field across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Batch = struct { rows: [][2]u32, index: usize };
        \\fn read(b: Batch) u32 {
        \\    const row = b.rows[
    ;
    const tail =
        \\];
        \\    return row[1];
        \\}
        \\export fn start() u32 {
        \\    var data = [4][2]u32{ .{ 1, 2 }, .{ 3, 4 }, .{ 5, 42 }, .{ 7, 19 } };
        \\    return read(.{ .rows = &data, .index = 1 });
        \\}
    ;
    try tests.checkSource(&s, head ++ "b.index * 2" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "b.index * 2 + 1" ++ tail, "start", 19);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "true" ++ tail, "start"));
}

test "a returned record keeps computed row bounds across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const Box = struct {
        \\    rows: [depth + 1][3]u16,
        \\    fn make() Box { return .{ .rows = undefined }; }
        \\};
        \\export fn start() u8 {
        \\    var b = Box.make();
        \\    b.rows[4][1] = 42;
        \\    return @intCast(b.rows[4][1]);
        \\}
    ;
    try tests.checkSource(&s, "const depth = 4;" ++ body, "start", 42);
    try testing.expectError(error.IndexOutOfBounds, s.begin("const depth = 3;" ++ body, "start"));
}

test "inferred calls through pointer captures borrow tuple arguments with factory fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn Cell(comptime T: type) type {
        \\    return extern struct { raw: T, fn init(x: T) @This() { return .{ .raw = x }; } };
        \\}
        \\const State = enum(u32) { idle, busy };
        \\const Runner = extern struct { state: Cell(State), n: Cell(u32) };
        \\var sink: usize = 0;
        \\const Item = struct {
        \\    n: usize,
        \\    fn make(args: anytype) error{Bad}!Item {
    ;
    const tail =
        \\        if (args[1] == 3) return error.Bad;
        \\        return .{ .n = args[0].n.raw + args[1] };
        \\    }
        \\};
        \\fn fill() error{Bad}!usize {
        \\    var run: Runner = .{ .state = .init(.idle), .n = .init(1) };
        \\    var items: [2]Item = undefined;
        \\    for (&items, 0..) |*t, i| t.* = try .make(.{ &run, i });
        \\    return items[0].n * 10 + items[1].n;
        \\}
        \\export fn start() usize { return fill() catch 99; }
    ;
    try tests.checkSource(&s, head ++ tail, "start", 12);
    try tests.checkSource(&s, head ++ "sink = @intFromPtr(args[0]);" ++ tail, "start", 12);
}

test "fallible record stores keep pointer fields local through a by-value loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = struct {
        \\    ptr: *u8,
        \\    adjustment: u8,
        \\    fn make(p: *u8) error{Empty}!Item {
        \\        if (p.* == 0) return error.Empty;
        \\        return .{ .ptr = p, .adjustment = 0 };
        \\    }
        \\    fn read(item: Item) u8 { return item.ptr.* + item.adjustment; }
        \\};
        \\fn fill(n: u8) error{Empty}!u8 {
        \\    var input = [_]u8{ 10, n };
        \\    var items: [2]Item = undefined;
        \\    for (&items, &input) |*slot, *p| slot.* = try Item.make(p);
        \\    var sum: u8 = 0;
        \\    for (items) |item| {
        \\        items[1].adjustment = 5;
        \\        sum += item.read();
        \\    }
        \\    return sum;
        \\}
    ;
    try tests.checkSource(&s, head ++ "export fn start() u8 { return fill(32) catch 99; }", "start", 42);
    try tests.checkSource(&s, head ++ "export fn start() u8 { return fill(0) catch 99; }", "start", 99);
    const escape = head ++
        \\fn save(out: *Item) error{Empty}!void {
        \\    var local: u8 = 1;
        \\    out.* = try Item.make(&local);
        \\}
        \\export fn start() u8 {
        \\    var item: Item = undefined;
        \\    save(&item) catch return 99;
        \\    return item.read();
        \\}
    ;
    gpa.free(try s.compile(escape, "start"));
}

test "selected array factory preserves the chosen element type across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const make = @import("make.zig").make;
        \\const data = if (flag) make(u8, 2, 3) else make(u16, 512, 6);
        \\export fn start() u16 { const a: [2]u16 = data; return a[0]; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "\nconst flag = false;" },
        .{ .path = "make.zig", .bytes = "pub fn make(comptime T: type, a: T, b: T) [2]T { return .{a,b}; }" },
    };
    const image = try s.compileFiles(&files, "start");
    defer gpa.free(image);
    files[0].bytes = root ++ "\nconst flag = true;";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "array results preserve qualified record elements across layout edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Lib = @import("lib.zig");
        \\fn pair(x: u32) [2]Lib.Item {
        \\    return .{ .{ .a = x, .b = 7 }, .{ .a = 11, .b = x + 3 } };
        \\}
        \\export fn start() u32 {
        \\    const items = pair(5);
        \\    return items[0].b * 10 + items[1].b + @offsetOf(Lib.Item, "b");
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = "pub const Item = extern struct { a: u32, b: u32 };" },
    };
    try tests.checkFiles(&s, &files, "start", 82);
    files[1].bytes = "pub const Item = extern struct { b: u32, a: u32 };";
    try tests.checkFiles(&s, &files, "start", 78);
    files[1].bytes = "pub const Item = extern struct { b: u32, a: u8 };";
    try testing.expectError(error.NarrowingReturn, s.beginFiles(&files, "start"));
}

test "a record copies an array of qualified enum tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Token = struct { const Tag = enum(u16) { first = 1, last = 513 }; };
        \\const Buffer = struct { tags: [3]Token.Tag, len: u8 };
        \\fn make() Buffer {
        \\    var result: Buffer = .{ .tags = undefined, .len = 3 };
        \\    result.tags[2] = .last;
        \\    return result;
        \\}
        \\export fn start() u16 {
        \\    const result = make();
        \\    return @backingInt(result.tags[result.len - 1]);
        \\}
    , "start", 513);
}

test "array reassignment gives a splat its element type and preserves the sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var bits: [3:7]u4 = undefined;
        \\    bits = @splat(9);
        \\    bits[1] = 3;
        \\    bits = @splat(bits[1] + 1);
        \\    return @as(u8, bits[0]) + bits[1] + bits[2] + bits[3];
        \\}
    , "start", 19);
}

test "sentinel array pointer parameter tracks a named length" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn read(bytes: *[count:7]u8) usize { return bytes.len + bytes[count]; }
        \\export fn start() usize {
        \\    var bytes: [count:7]u8 = @splat(1);
        \\    return read(&bytes);
        \\}
    ;
    try tests.checkSource(&s, "const count = 3;" ++ body, "start", 10);
    try tests.checkSource(&s, "const count = 5;" ++ body, "start", 12);
}

test "mutable imported array aliases check and own call results" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\export fn start() u16 {
        \\    var words: lib.Words = lib.make();
        \\    words[0] += 3;
        \\    return words[0] + words[1];
        \\}
    ;
    const make = "pub fn make() [2]u16 { return .{ 7, 513 }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = "pub const Words = [2]u16;" ++ make },
    };
    try tests.checkFiles(&s, &files, "start", 523);
    files[1].bytes = "pub const Words = [3]u16;" ++ make;
    try testing.expectError(error.ArrayLengthMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = "pub const Words = [2]u32;" ++ make;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "shifted array dimensions preserve nested record width and length" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Table = union(enum) {
        \\    rows: []const Row, byte: u8,
        \\    const Row = struct { symbol: u8, baseline: u16, bits: u8 };
        \\};
        \\fn fill(rows: *[
    ;
    const suffix =
        \\]Table.Row) usize {
        \\    rows[rows.len - 1] = .{ .symbol = 9, .baseline = 513, .bits = 7 };
        \\    return rows.len * @sizeOf(Table.Row);
        \\}
        \\export fn start() usize {
        \\    var entries: [64]Table.Row = undefined;
        \\    const bytes = fill(&entries);
        \\    return bytes + entries[63].baseline;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "1 << 6" ++ suffix, "start", 769);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "3 << 5" ++ suffix, "start"));
    inline for (.{ "1 << 64", "2 << 63" }) |dim| {
        try testing.expectError(error.Overflow, s.begin(prefix ++ dim ++ suffix, "start"));
    }
}

test "undefined error union arrays use the aligned record stride" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Entry = @import("lib.zig").Entry;
        \\export fn start() usize {
        \\    var items: [3]Entry.Failure!Entry = undefined;
        \\    const bytes: []u8 = @ptrCast(&items);
        \\    return bytes.len;
        \\}
        },
        .{ .path = "lib.zig", .bytes = "pub const Entry = struct { word: u64, pub const Failure = error{Closed}; };" },
    };
    try tests.checkFiles(&s, &files, "start", 48);
    files[1].bytes = "pub const Entry = struct { word: u8, pub const Failure = error{Closed}; };";
    try tests.checkFiles(&s, &files, "start", 12);
}

test "factory slice parameters preserve the error set and record payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const Entry = lib.Entry;
        \\const Other = struct { word: u64 };
        \\export fn start() usize {
        \\    var items: [3]Entry.Failure!Entry = undefined;
        \\    const q = lib.Queue(
    ;
    const tail = ").init(&items); return q.bytes.len; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "Entry.Failure!Entry" ++ tail },
        .{ .path = "lib.zig", .bytes =
        \\pub const Entry = struct { word: u64, pub const Failure = error{Closed, Full}; };
        \\pub fn Queue(Elem: type) type {
        \\    return struct {
        \\        bytes: []u8,
        \\        pub fn init(buffer: []Elem) @This() { return .{ .bytes = @ptrCast(buffer) }; }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 48);
    files[0].bytes = root ++ "error{Full, Closed}!Entry" ++ tail;
    try tests.checkFiles(&s, &files, "start", 48);
    inline for (.{ "error{Full, Empty}!Entry", "Entry.Failure!Other" }) |ty| {
        files[0].bytes = root ++ ty ++ tail;
        try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    }
}

test "pointer captures of tagged union slices preserve element writability" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Op = union(enum) { a: u32, b: u32 };
        \\fn view(comptime T: type, data: []T)
    ;
    const tail =
        \\ { return data; }
        \\export fn start() usize {
        \\    var buf: [2]Op = undefined;
        \\    const items = view(Op, &buf);
        \\    for (items, 0..) |*op, i| { op.* = .{ .b = @intCast(i + 20) }; }
        \\    return items[0].b + items[1].b;
        \\}
    ;
    try tests.checkSource(&s, head ++ "[]T" ++ tail, "start", 41);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "[]const T" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "[]T" ++ tail, "start", 41);
}

test "a mutable slice of a captured tagged union retains its byte extent and identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = union(enum) { a: u32, b: u8 };
        \\const Other = union(enum) { a: u32, b: u8 };
        \\fn Queue(Elem: type) type {
        \\    return struct {
        \\        bytes: []u8,
        \\        pub fn init(buf: []Elem) @This() { return .{ .bytes = @ptrCast(buf) }; }
        \\    };
        \\}
        \\export fn start() usize {
        \\    var buf: [3]
    ;
    const tail =
        \\ = undefined;
        \\    const q: Queue(Item) = .init(&buf);
        \\    q.bytes[23] = 18;
        \\    const view: Queue(Item) = .init(&buf);
        \\    return q.bytes.len + view.bytes[23];
        \\}
    ;
    try tests.checkSource(&s, head ++ "Item" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
}

test "a factory lends a captured union array with a record variant to a mutable slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Name = struct { bytes: []const u8 };
        \\const Item = union(enum) { number: u64, name: Name };
        \\const Other = union(enum) { number: u64, name: Name };
        \\fn Queue(Elem: type) type {
        \\    return struct {
        \\        mode: u8,
        \\        fn fill(q: *@This(), items: []Elem) void {
        \\            const bytes: []u8 = @ptrCast(items);
        \\            bytes[bytes.len - 1] = q.mode;
        \\        }
        \\        fn get(q: *@This()) usize {
        \\            var buf: [1]Elem = undefined;
        \\            q.fill(&buf);
        \\            const bytes: []const u8 = @ptrCast(&buf);
        \\            return bytes.len + bytes[23];
        \\        }
        \\    };
        \\}
        \\export fn start() usize {
        \\    var q = Queue(Item){ .mode = 18 };
        \\    return q.get();
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    for ([_][2][]const u8{
        .{ "[1]Elem", "[1]Other" },
        .{ "var buf", "const buf" },
    }) |edit| {
        const bad = try std.mem.replaceOwned(u8, gpa, source ++ "\x00", edit[0], edit[1]);
        defer gpa.free(bad);
        try testing.expectError(error.TypeMismatch, s.begin(bad[0 .. bad.len - 1 :0], "start"));
    }
}

test "returning a tagged array element tracks edits to the slice helper" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Item = union(enum) { bytes: []const u8, empty };
        \\const Scratch = struct { buf: [2]u8 };
        \\export fn start() u8 {
        \\    const item = Queue(Item).get() catch return 0;
        \\    return item.bytes[1];
        \\}
        \\fn Queue(Elem: type) type {
        \\    return struct {
        \\        fn get() error{Closed}!Elem {
        \\            var scratch = Scratch{ .buf = .{ 7, 19 } };
        \\            const items = [1]Elem{.{ .bytes = view(&scratch) }};
        \\            return items[0];
        \\        }
        \\    };
        \\}
        \\fn view(p: *Scratch) []const u8 {
    ;
    try tests.checkSource(&s, source ++ "_ = p; return \"A*\"; }", "start", 42);
    const escape = source ++ "return &p.buf; }";
    // Zig accepts the return, but reading the bytes after get returns is invalid.
    const edited = try s.compile(escape, "start");
    defer gpa.free(edited);
    var fresh = Session.init(gpa);
    defer fresh.deinit();
    const clean = try fresh.compile(escape, "start");
    defer gpa.free(clean);
    try testing.expectEqualSlices(u8, clean, edited);
    try tests.checkSource(&s, source ++ "_ = p; return \"A+\"; }", "start", 43);
    const direct = try std.mem.replaceOwned(u8, gpa, escape ++ "\x00", "view(&scratch)", "&scratch.buf");
    defer gpa.free(direct);
    gpa.free(try s.compile(direct[0 .. direct.len - 1 :0], "start"));
}

test "a factory returns a captured tagged union through an error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { a: u32, b: u8 };
        \\fn Queue(Elem: type) type {
        \\    return struct {
        \\        mode: u8,
        \\        fn fill(q: *@This(), items: []Elem) void {
        \\            const bytes: []u8 = @ptrCast(items);
        \\            @memset(bytes, 0);
        \\            bytes[0] = q.mode;
        \\        }
        \\        fn get(q: *@This()) error{Closed}!Elem {
        \\            if (q.mode == 0) return error.Closed;
        \\            var buf: [1]Elem = undefined;
        \\            q.fill(&buf);
        \\            return buf[0];
        \\        }
        \\    };
        \\}
        \\fn read(mode: u8) u8 {
        \\    var q = Queue(Item){ .mode = mode };
        \\    const result = q.get() catch return 7;
        \\    return @intCast(result.a);
        \\}
        \\export fn start() u8 { return read(0) + read(35); }
    , "start", 42);
}

test "factory pointer parameters preserve forwarded slice mutability" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Mode = enum { a, b };
        \\fn Queue(T: type) type { return Inner(T, null); }
        \\fn Inner(T: type, comptime mode: ?Mode) type {
        \\    return struct { count: u8, pub const Item = T; pub const kind = mode; };
        \\}
        \\fn use(q: *Queue([]const u8)) u8 { return q.count; }
        \\export fn start() u8 {
        \\    var q = Queue(
    ;
    const tail =
        \\){ .count = 42 };
        \\    return use(&q);
        \\}
    ;
    try tests.checkSource(&s, head ++ "[]const u8" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "[]u8" ++ tail, "start"));
}

test "factory pointer parameters distinguish error union payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Entry = struct { word: u64 };
        \\const Other = struct { word: u64 };
        \\const Network = struct { pub const Failure = error{Busy, Absent}; };
        \\fn Queue(Elem: type) type {
        \\    return struct { mode: u8, pub const Item = Elem; };
        \\}
        \\fn use(q: *Queue(Network.Failure!Entry)) u8 { return q.mode; }
        \\export fn start() u8 {
        \\    var q = Queue(Network.Failure!
    ;
    const tail =
        \\){ .mode = 42 };
        \\    return use(&q);
        \\}
    ;
    try tests.checkSource(&s, head ++ "Entry" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
}

test "a factory forwards a captured error record parameter in an array literal" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Entry = struct { word: u64 };
        \\const Other = struct { word: u64 };
        \\fn Queue(Elem: type) type {
        \\    return struct {
        \\        mode: u8,
        \\        fn put(q: *@This(), items: []const Elem) u8 {
        \\            const saved = items[0];
        \\            if (saved) |v| return if (v.word == 0x100000007) q.mode else 0 else |e| return if (e == error.Busy) 7 else 8;
        \\        }
        \\        fn putOne(q: *@This(), item: Elem) u8 { return q.put(&.{item}); }
        \\    };
        \\}
        \\fn make(mode: u8) error{Absent, Busy}!Entry {
        \\    if (mode == 1) return error.Busy;
        \\    if (mode == 2) return error.Absent;
        \\    return .{ .word = 0x100000007 };
        \\}
        \\fn run(mode: u8) u8 {
        \\    var q = Queue(error{Busy, Blocked, Absent}!Entry){ .mode = 42 };
        \\    const saved = make(mode);
        \\    return q.putOne(saved);
        \\}
        \\export fn start() u8 {
        \\    if (run(1) != 7 or run(2) != 8) return 1;
        \\    return run(0);
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    for ([_][2][]const u8{
        .{ "Busy}!Entry", "Busy}!Other" },
        .{ "Absent, Busy", "Absent, Busy, Extra" },
    }) |edit| {
        const bad = try std.mem.replaceOwned(u8, gpa, source ++ "\x00", edit[0], edit[1]);
        defer gpa.free(bad);
        try testing.expectError(error.TypeMismatch, s.begin(bad[0 .. bad.len - 1 :0], "start"));
    }
}

test "a factory returns a captured error union through a second error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Entry = struct { word: u64 };
        \\const Closed = error{Closed};
        \\const Canceled = error{Canceled};
        \\fn Queue(Elem: type) type {
        \\    return struct {
        \\        mode: u8,
        \\        fn get(q: *@This(), items: []Elem) (Closed || Canceled)!void {
        \\            if (q.mode == 1) return error.Closed;
        \\            if (q.mode == 2) {
        \\                items[0] = error.Busy;
        \\                return;
        \\            }
        \\            const bytes: []u8 = @ptrCast(items);
        \\            if (bytes.len != @sizeOf(Elem)) unreachable;
        \\            @memset(bytes, 0);
        \\            bytes[0] = 42;
        \\        }
        \\        fn getOne(q: *@This()) (Closed || Canceled)!Elem {
        \\            var buf: [1]Elem = undefined;
        \\            try q.get(&buf);
        \\            return buf[0];
        \\        }
        \\    };
        \\}
        \\fn read(mode: u8) u64 {
        \\    var q = Queue(error{Busy, Absent}!Entry){ .mode = mode };
        \\    if (q.getOne()) |result| {
        \\        if (result) |entry| return entry.word else |err| return if (err == error.Busy) 7 else 8;
        \\    } else |err| return if (err == error.Closed) 11 else 12;
        \\}
        \\export fn start() u64 {
        \\    if (read(1) != 11 or read(2) != 7) return 1;
        \\    return read(0);
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    for ([_][2][]const u8{
        .{ "items: []Elem", "items: []const Elem" },
        .{ "items[0] = error.Busy", "items[0] = error.Closed" },
    }) |edit| {
        const bad = try std.mem.replaceOwned(u8, gpa, source ++ "\x00", edit[0], edit[1]);
        defer gpa.free(bad);
        try testing.expectError(error.TypeMismatch, s.begin(bad[0 .. bad.len - 1 :0], "start"));
    }
}

test "a method lends an array of sibling records to a slice parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct {
        \\    const Table = struct {
        \\        saved: [3]Row,
        \\        const Row = struct { prefix: u16, weight: u4 };
        \\        fn fill(rows: []Row) void {
        \\            rows[rows.len - 1] = .{ .prefix = 37, .weight = 5 };
        \\        }
        \\        fn run(n: usize) u16 {
        \\            var rows: [3]Row = undefined;
        \\            fill(rows[0..n]);
        \\            const table: Table = .{ .saved = rows };
        \\            rows[1].prefix = 0;
        \\            return table.saved[1].prefix + table.saved[1].weight;
        \\        }
        \\    };
        \\};
        \\export fn start() u16 { return Outer.Table.run(2); }
    , "start", 42);
}

test "fixed array pointers load and update both words of wide elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn change(a: *[5]u128, i: usize) void { a[i] += @as(u64, @truncate(a[i - 1])); }
        \\fn check(a: *const [5]u128) bool {
        \\    return a[1] == 0x30000000000000005 and a[2] == 0x20000000000000003 and a[3] == 17;
        \\}
        \\export fn start() u8 {
        \\    var a: [5]u128 = .{ 1, 0x30000000000000005, 0x1fffffffffffffffe, 17, 9 };
        \\    change(&a, 2);
        \\    return if (check(&a)) 42 else 1;
        \\}
    , "start", 42);
}

test "wide array pointers respect alignment and writable access" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\    a[1] = 0x2000000000000002a;
        \\}
        \\export fn start() u8 {
        \\    var a: [2]u128 align(1) = undefined;
        \\    put(&a);
        \\    return if (a[1] == 0x2000000000000002a) 42 else 1;
        \\}
    ;
    try tests.checkSource(&s, "fn put(a: *align(1) [2]u128) void {" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin("fn put(a: *[2]u128) void {" ++ body, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin("fn put(a: *align(1) const [2]u128) void {" ++ body, "start"));
    try testing.expectEqualStrings("cannot assign to constant", s.diagnostic.?.reason.lowering);
}

test "fixed array pointers preserve narrow element widths and stride" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn change(a: *[3]u4) void { a[1] +%= 3; }
        \\fn sum(a: *const [3]u4) u8 {
        \\    return @as(u8, a[0]) + @as(u8, a[1]) * 10 + a[2];
        \\}
        \\export fn start() u8 {
        \\    var a: [3]u4 = .{ 9, 15, 13 };
        \\    change(&a);
        \\    return sum(&a);
        \\}
    , "start", 42);
}

test "string literals share addresses across slice array initializers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn same(a: []const []const u8, b: []const []const u8) bool {
        \\    return a[0].ptr == b[1].ptr and a[1].ptr == b[0].ptr and a[0].ptr != b[0].ptr;
        \\}
        \\export fn start() u8 {
        \\    var a = [_][]const u8{ "a", "a\x00b" };
        \\    if (!same(&a, &.{ "a\x00b", "a" })) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "row pointer captures write through while iteration snapshots the dereferenced records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\export fn start() u8 {
        \\    var cases = [2][2]Item{ .{ .{ .n = 1 }, .{ .n = 2 } }, .{ .{ .n = 3 }, .{ .n = 4 } } };
        \\    var sum: u8 = 0;
        \\    for (&cases) |*row| {
        \\        for (row.*) |item| {
        \\            row.*[1].n += 5;
        \\            sum += item.n;
        \\        }
        \\    }
        \\    return sum + cases[0][1].n + cases[1][1].n;
        \\}
    , "start", 36);
}

test "a one-element slice borrows an enum payload through its union pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u32) { x = 1, y = 42 };
        \\const Item = union(enum) { e: E, other: u32 };
        \\fn read(values: []const E) u32 { return @backingInt(values[0]); }
        \\fn selected(item: *const Item) u32 { return read((&item.e)[0..1]); }
        \\export fn start() u32 {
        \\    const item = Item{ .e = .y };
        \\    return selected(&item);
        \\}
    , "start", 42);
}

test "destructure into an enum array element and a new binding" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u32) { a = 3, b = 8 };
        \\const Data = union { pair: struct { Index, Index }, other: usize };
        \\fn write(out: *[2]Index, i: usize) u32 {
        \\    const data = Data{ .pair = .{ .b, .a } };
        \\    const first, out[i] = data.pair;
        \\    return @backingInt(first);
        \\}
        \\export fn start() u32 {
        \\    var buf: [2]Index = undefined;
        \\    buf[0] = .b;
        \\    const first = write(&buf, 1);
        \\    return first * 100 + @backingInt(buf[0]) * 10 + @backingInt(buf[1]);
        \\}
    , "start", 883);
}

test "an enum tuple field supplies an array argument in index order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u32) { a = 3, b = 8 };
        \\const Data = union { pair: struct { Index, Index }, other: usize };
        \\fn combine(items: [2]Index) u32 { return @backingInt(items[0]) * 10 + @backingInt(items[1]); }
        \\export fn start() u32 {
        \\    const data = Data{ .pair = .{ .b, .a } };
        \\    return combine(data.pair);
        \\}
    , "start", 83);
}

test "a borrowed union tuple field supplies a singleton enum slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Index = enum(u32) { a = 12, b = 30 };
        \\const Data = union { pair: struct { Index, Index }, n: u32 };
        \\const Parts = struct { inputs: []const Index, next: Index };
        \\
    ;
    try tests.checkSource(&s, head ++
        \\fn sum(p: Parts) u32 { return @backingInt(p.inputs[0]) + @backingInt(p.next); }
        \\fn read(nodes: []Data, i: usize) u32 {
        \\    const data = &nodes[i].pair;
        \\    return sum(.{ .inputs = (&data[0])[0..1], .next = data[1] });
        \\}
        \\export fn start() u32 {
        \\    var nodes = [_]Data{Data{ .pair = .{ .a, .b } }};
        \\    return read(&nodes, 0);
        \\}
    , "start", 42);
    try tests.checkCompileOnly(&s, head ++
        \\fn escape() Parts {
        \\    const nodes = [_]Data{Data{ .pair = .{ .a, .b } }};
        \\    const data = &nodes[0].pair;
        \\    return .{ .inputs = (&data[0])[0..1], .next = data[1] };
        \\}
        \\export fn start() u32 { return @backingInt(escape().inputs[0]); }
    , "start");
}

test "a cast enum tuple address keeps the original slice backing" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u32) { a = 12, b = 30 };
        \\const Maybe = enum(u32) { none = 0, present = 12, _ };
        \\const Data = union { pair: struct { Maybe, Index }, n: u32 };
        \\const Parts = struct { values: []const Index, next: Index };
        \\fn read(nodes: []Data, i: usize) Parts {
        \\    const first, const next = nodes[i].pair;
        \\    return .{ .values = if (first == .none) &.{} else (@as(*const Index, @ptrCast(&nodes[i].pair[0])))[0..1], .next = next };
        \\}
        \\export fn start() u32 {
        \\    var nodes = [_]Data{ Data{ .pair = .{ .none, .b } }, Data{ .pair = .{ .present, .b } } };
        \\    if (read(&nodes, 0).values.len != 0) return 1;
        \\    const parts = read(&nodes, 1);
        \\    if (@intFromPtr(parts.values.ptr) != @intFromPtr(&nodes[1].pair[0])) return 2;
        \\    return @backingInt(parts.values[0]) + @backingInt(parts.next);
        \\}
    , "start", 42);
}

test "inner for continues a counting while after decrement" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn scan(text: []const u8, skip: []const u8) ?usize {
        \\    var i = text.len;
        \\    outer: while (i != 0) {
        \\        i -= 1;
        \\        for (skip) |c| {
        \\            if (text[i] == c) continue :outer;
        \\        }
        \\        return i;
        \\    }
        \\    return null;
        \\}
        \\export fn start() u8 {
        \\    if (scan("abba", "ab") != null) return 0;
        \\    return @intCast(scan("abcba", "ab").?);
        \\}
    , "start", 2);
}

test "nested guards carry an inferred slice past the block tail" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(n: u8, a: []const u8, b: []u8, hits: *u32) u32 {
        \\    const bytes = out: {
        \\        const enabled = n != 0;
        \\        if (enabled) {
        \\            const first = n == 1;
        \\            if (first) break :out a;
        \\            if (n == 2) break :out b[1..];
        \\        }
        \\        hits.* += 1;
        \\        break :out b;
        \\    };
        \\    return bytes[0] + @as(u32, @intCast(bytes.len));
        \\}
        \\export fn start() u32 {
        \\    var hits: u32 = 0;
        \\    var b = [_]u8{ 10, 20, 30 };
        \\    const x = pick(0, "a", &b, &hits);
        \\    const y = pick(1, "a", &b, &hits);
        \\    const z = pick(2, "a", &b, &hits);
        \\    const w = pick(3, "a", &b, &hits);
        \\    return x + y + z + w + hits * 100;
        \\}
    , "start", 346);
}

test "nested slice exits still require compatible elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn pick(n: u8, a: []const u16, b: []u8) usize {
        \\    const bytes = out: {
        \\        if (n != 0) {
        \\            if (n == 1) break :out a;
        \\        }
        \\        break :out b;
        \\    };
        \\    return bytes.len;
        \\}
        \\export fn start() usize {
        \\    var b = [_]u8{1};
        \\    return pick(1, &.{2}, &b);
        \\}
    , "start"));
}

test "an argument tuple forwards a slice of records without copying the backing" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { count: u32 };
        \\fn update(args: anytype) void { args[0][1].count += @intCast(args[0].len); }
        \\fn use(rows: []Row) void { update(.{rows}); }
        \\export fn start() u32 {
        \\    var rows = [_]Row{ .{ .count = 1 }, .{ .count = 40 } };
        \\    use(&rows);
        \\    return rows[1].count;
        \\}
    , "start", 42);
}

test "a referenced array literal resolves a qualified enum alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tree = struct { const Issue = struct { const Tag = enum { left, right }; }; };
        \\const Tag = Tree.Issue.Tag;
        \\fn check(keys: []const Tag) u32 {
        \\    return if (keys.len == 2 and keys[0] == .right and keys[1] == .left) 42 else 0;
        \\}
        \\export fn start() u32 { return check(&[_]Tag{ .right, .left }); }
    , "start", 42);
}

test "inline indexed multiplication updates both words of each element" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn scale(a: u128, b: u128) u8 {
        \\    var r: [2]u128 = undefined;
        \\    r[0] = a;
        \\    r[1] = b;
        \\    comptime var i = 0;
        \\    inline while (i < 2) : (i += 1) {
        \\        r[i] *= 2;
        \\    }
        \\    return if (r[0] == 0x2469_0000000000000006 and r[1] == 0x68ac_000000000000000a) 42 else 1;
        \\}
        \\export fn main() u8 { return scale(0x1234_8000000000000003,
    ;
    try run(&s, prefix ++ "0x3456_0000000000000005); }", .{ .exited = 42 });
    try run(&s, prefix ++ "0x8000000000000000_0000000000000000); }", .{ .signal = .ILL });
}

test "a local array preserves the stride of a wide integer alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Word = u128;
        \\export fn start() u8 {
        \\    var data: [2]Word = undefined;
        \\    data[0] = 0x290000000000000003;
        \\    data[1] = 17;
        \\    return if (data[0] == 0x290000000000000003 and data[1] == 17) 42 else 0;
        \\}
    , "start", 42);
}

test "runtime indexing of wide integer array literals retains each word" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(comptime T: type, i: usize) T {
        \\    return switch (T) {
        \\        u128 => ([2]u128{ 3, 0x290000000000000001 })[i],
        \\        else => unreachable,
        \\    };
        \\}
        \\export fn run() u8 {
        \\    return if (get(u128, 1) == 0x290000000000000001 and get(u128, 0) == 3) 42 else 1;
        \\}
    , "run", 42);
}

test "a single-element slice addresses the selected enum tuple field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u32) { item = 42, next = 17, _ };
        \\const Data = union { pair: struct { Index, Index }, raw: u64 };
        \\export fn start() u32 {
        \\    const data = Data{ .pair = .{ .next, .item } };
        \\    const pair = &data.pair;
        \\    const inputs = (&pair[1])[0..1];
        \\    return @backingInt(inputs[0]);
        \\}
    , "start", 42);
}

test "sequence conversion diagnostics distinguish arrays, tuple storage and unbounded pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn main() u8 { ";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const a = [_]u8{1,2}; const b: [2]u16 = a; _ = b; return 0; }", "main"));
    try testing.expect(s.diagnostic.?.reason == .lowering);
    try testing.expectEqualStrings("expected type '[2]u16', found '[2]u8'", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "var pair = .{ 1, 2 }; _ = @as([]u16, &pair); return 0; }", "main"));
    try testing.expectEqualStrings("cannot cast pointer to tuple to '[]u16'", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const p: [*]const u8 = \"ab\"; _ = @as([]const u8, p); return 0; }", "main"));
    try testing.expectEqualStrings("expected type '[]const u8', found '[*]const u8'", s.diagnostic.?.reason.lowering);
}

test "a slice field needs the address of its array of rows" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const S = struct { cells: []const [3]u16 };\nexport fn main() u8 {\n    const v = S{ .cells = ";
    const suffix = "[_][3]u16{[_]u16{1,2,3}} }; _ = v; return 42; }";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ suffix, "main"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("array literal requires address-of operator (&) to coerce to slice type '[]const [3]u16'", d.reason.lowering);
    try testing.expectEqual(prefix.len + "[_][3".len, d.span.main);
    try tests.checkSource(&s, prefix ++ "&" ++ suffix, "main", 42);
}

test "deferred copy back selects between input and scratch slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Buf = struct { bytes: []u8 };
        \\const Outer = struct { inner: Buf, scratch: []u8 };
        \\fn update(dst: *Buf) void {
        \\    var a = [_]u8{ 3, 4 };
        \\    var tmp: Outer = .{ .scratch = &a, .inner = .{ .bytes = dst.bytes } };
        \\    defer dst.bytes = tmp.
    ;
    const tail =
        \\;
        \\    tmp.inner.bytes = tmp.inner.bytes[1..];
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 1, 42 };
        \\    var b: Buf = .{ .bytes = &a };
        \\    update(&b);
        \\    return b.bytes[0];
        \\}
    ;
    try tests.checkSource(&s, head ++ "inner.bytes" ++ tail, "start", 42);
    gpa.free(try s.compile(head ++ "scratch" ++ tail, "start"));
}

test "inferred array literals use imported integer aliases for runtime elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Word = @import("types.zig").Word;
        \\fn read(items: []const Word, i: usize) Word {
        \\    const a = [_]Word{items[i], if (i >= 1) items[i-1] else 0, if (i >= 2) items[i-2] else 0};
        \\    return a[0] - a[1] + a[2];
        \\}
        \\export fn start() u8 { return @intCast(read(&[_]usize{ 260, 302 }, 1)); }
        },
        .{ .path = "types.zig", .bytes = "pub const Word = usize;" },
    }, "start", 42);
}

test "typed sentinel pointer arrays initialize slice fields" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Args = struct { items: []const [*:0]const u8 };
        \\export fn start() u8 {
        \\    const empty: Args = .{ .items = &[_][*:0]const u8{} };
        \\    const full: Args = .{ .items = &[_][*:0]const u8{ "a", "*" } };
        \\    if (empty.items.len != 0 or full.items.len != 2) return 0;
        \\    return full.items[1][0];
        \\}
    , "start", 42);
}

test "referenced inferred array literals snapshot runtime elements in slice fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Word = @import("types.zig").Word;
        \\const View = struct { items: []const Word, positive: bool };
        \\fn read(x: Word) Word {
        \\    const b: View = .{ .items = &[_]Word{x}, .positive = true };
        \\    return b.items[0] >> 8;
        \\}
        \\export fn start() u8 { return @intCast(read(0x2a01)); }
        },
        .{ .path = "types.zig", .bytes = "pub const Word = usize;" },
    }, "start", 42);
}

test "qualified factory methods resolve slice elements in their specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const rows = @import("rows.zig");
        \\export fn start() u16 {
        \\    var data = [_]u16{ 7, 300 };
        \\    rows.Large.add(&data);
        \\    return rows.Large.read(&data, 1);
        \\}
        },
        .{ .path = "rows.zig", .bytes =
        \\pub const Large = if (@bitSizeOf(usize) >= 64) Grid(2) else Grid(1);
        \\fn Grid(comptime width: usize) type {
        \\    return struct {
        \\        const Word = @Int(.unsigned, 8 * width);
        \\        pub fn add(items: []Word) void { items[1] += items[0]; }
        \\        pub fn read(items: []const Word, comptime index: usize) u16 { return items[index]; }
        \\    };
        \\}
        },
    }, "start", 307);
}

test "generic slice parameters resolve imported integer aliases" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Word = @import("types.zig").Word;
        \\fn write(items: []Word, value: anytype) void { items[1] = value; }
        \\fn read(items: []const Word, index: anytype) u8 { return @intCast(items[index] >> 8); }
        \\export fn start() u8 {
        \\    var data: [2]Word = undefined;
        \\    write(&data, @as(u16, 0x1234));
        \\    return read(&data, 1);
        \\}
        },
        .{ .path = "types.zig", .bytes = "pub const Word = usize;" },
    }, "start", 18);
}

test "mutable and const slice parameters resolve imported integer aliases" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Word = @import("types.zig").Word;
        \\fn write(items: []Word) void { items[1] = 0x1234; }
        \\fn read(items: []const Word) u8 { return @intCast(items[1] >> 8); }
        \\export fn start() u8 {
        \\    var data = [_]u16{0, 0};
        \\    write(&data);
        \\    return read(&data);
        \\}
        },
        .{ .path = "types.zig", .bytes = "pub const Word = u16;" },
    };
    try tests.checkFiles(&s, &files, "start", 18);
    files[1].bytes = "pub const Word = u32;";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "tuple borrows a returned record slice from its enclosing namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Box = struct {
        \\    items: []const Item,
        \\    const Item = struct { n: u8 };
        \\    const View = struct { items: []const Item };
        \\    fn view(self: *const Box) View { return .{ .items = self.items }; }
        \\};
        \\fn sum(args: anytype) u8 {
        \\    var result: u8 = 0;
        \\    for (args[0].items) |item| result += item.n;
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    const items = [_]Box.Item{ .{ .n = 13 }, .{ .n = 29 } };
        \\    const box: Box = .{ .items = &items };
        \\    return sum(.{box.view()});
        \\}
    , "start", 42);
}

test "an empty frozen record array still evaluates its initializer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn check(fail: bool) void { if (fail) unreachable; }
        \\const Item = struct { name: []const u8 };
        \\const data = blk: {
        \\    var result: [0]Item = undefined;
    ;
    const tail =
        \\    for (&result) |*elem| elem.name = "hello";
        \\    break :blk result;
        \\};
        \\export fn start() usize { return data.len; }
    ;
    try tests.checkSource(&s, head ++ "check(false);" ++ tail, "start", 0);
    try testing.expectError(error.ReachedUnreachable, s.begin(head ++ "check(true);" ++ tail, "start"));
}

test "frozen record arrays relocate reflected names and optional strings after edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const Item = struct { name: []const u8 = undefined, other: ?[:0]const u8, n: u8 };
        \\const data align(32) = blk: {
        \\    var result: [2]Item = undefined;
        \\    result[0] = .{ .other = null, .n = 1 };
        \\    result[1] = .{ .other = "ok", .n = 3 };
        \\    const ti = @typeInfo(E);
        \\    for (&result, 0..) |*elem, i| {
        \\        elem.name = ti.@"enum".field_names[i];
        \\    }
        \\    break :blk result;
        \\};
        \\fn read(i: usize) u8 {
        \\    if (data[i].other) |v| return data[i].name[0] + v[1] + data[i].n;
        \\    return data[i].n;
        \\}
        \\export fn start() u8 { return read(0) + read(1); }
    ;
    try tests.checkSource(&s, "const E = enum { one, two };" ++ body, "start", 227);
    try tests.checkSource(&s, "const E = enum { one, six };" ++ body, "start", 226);
    try testing.expectEqual(32, s.committed.?.data.get("root.zig:data").?.alignment);
}

test "a nested loop guard selects a frozen optional record or the switch fallback" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Version = struct { major: u8, suffix: ?[]const u8 = null };
        \\const Row = struct { version: ?Version = null, label: ?[]const u8 = null };
        \\const rows = [_]Row{
        \\    .{},
        \\    .{ .version = .{ .major = 3, .suffix = "!" }, .label = "ok" },
        \\    .{ .version = .{ .major = 6 } },
        \\};
        \\fn scan(x: u8, b: bool) u8 {
        \\    const selected = blk: {
        \\        const fallback: Version = switch (x) {
        \\            1 => if (b) .{ .major = 2 } else .{ .major = 4 },
        \\            else => .{ .major = 7 },
        \\        };
        \\        for (rows) |row| {
        \\            if (row.version) |v| {
        \\                if (v.major > fallback.major) break :blk v;
        \\            }
        \\        }
        \\        break :blk fallback;
        \\    };
        \\    if (selected.suffix) |text| return text[0];
        \\    return selected.major;
        \\}
        \\export fn start() u8 { return scan(1, true) + scan(1, false) + scan(0, true); }
    , "start", 46);
}

test "frozen record array rejects a const view of mutable comptime storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = struct { name: []const u8 };
        \\const data = blk: {
        \\    var result: [1]Item = undefined;
    ;
    const tail =
        \\    break :blk result;
        \\};
        \\export fn start() u8 { return data[0].name[0]; }
    ;
    const bad = head ++ "var bytes = [_]u8{ 42, 99 }; result[0] = .{ .name = bytes[0..] };" ++ tail;
    try tests.checkSource(&s, head ++ "result[0] = .{ .name = \"*c\" };" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(bad, "start"));
    var fresh = Session.init(gpa);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(bad, "start"));
}

test "comptime field name indexing reads the relocated bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const data = blk: {
        \\    var result: [2]u8 = undefined;
        \\    const ti = @typeInfo(E);
        \\    for (&result, 0..) |*elem, i| {
        \\        elem.* = ti.@"enum".field_names[i][0];
        \\    }
        \\    break :blk result[1];
        \\};
        \\export fn start() u8 { return data; }
    ;
    try tests.checkSource(&s, "const E = enum { one, two };" ++ body, "start", 't');
    try tests.checkSource(&s, "const E = enum { one, six };" ++ body, "start", 's');
}

test "reflected field names support checked dynamic indexing across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn name(i: usize) [:0]const u8 { return @typeInfo(E).@"enum".field_names[i]; }
        \\fn read() u8 {
        \\    var n: u8 = 0;
        \\    for (0..3) |i| n += @intCast(name(i).len);
        \\    return n;
        \\}
        \\export fn start() u8 { return name(1)[1] + (comptime read()); }
    ;
    try tests.checkSource(&s, "const E = enum { a, long, z };" ++ body, "start", 117);
    try tests.checkSource(&s, "const E = enum { a, ab, z };" ++ body, "start", 102);
    try testing.expectError(error.IndexOutOfBounds, s.begin("const E = enum { a, ab };" ++ body, "start"));
}

test "reflected field name slices retain comptime labels and runtime descriptors across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn run() u8 {
        \\    const names = @typeInfo(E).@"enum".field_names[1..];
        \\    var n: u8 = 0;
        \\    for (names, 0..) |name, i| n += @intCast((i + 1) * @backingInt(@field(E, name)));
        \\    return n;
        \\}
        \\fn byte(lo: usize) u8 { return @typeInfo(E).@"enum".field_names[lo..][0][1]; }
        \\export fn start() u8 { return (comptime run()) + byte(1); }
    ;
    try tests.checkSource(&s, "const E = enum(u8) { skip, blue = 4, red = 13 };" ++ body, "start", 138);
    try tests.checkSource(&s, "const E = enum(u8) { skip, gray = 5, red = 13 };" ++ body, "start", 145);
}

test "reflected field name slices check bounds against the selected range" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const S = struct { first: u8, second: u32, third: u8 };
        \\export fn start() u8 {
        \\    const names = @typeInfo(S).@"struct".field_names[1..3];
    ;
    try tests.checkSource(&s, head ++
        \\    const tail = names[1..][0..1];
        \\    var size: usize = names[2..].len;
        \\    for (names) |name| size += name.len;
        \\    return names[0][0] + tail[0][1] + @as(u8, @intCast(size));
        \\}
    , "start", 230);
    inline for (.{ "3..", "0..3", "2..1", "1..][0..2" }) |range| {
        try testing.expectError(error.IndexOutOfBounds, s.begin(head ++ "return @intCast(names[" ++ range ++ "].len); }", "start"));
    }
}

test "assigning undefined through a record pointer invalidates only the slice field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Row = struct { left: usize, name: []const u8, right: usize };
        \\fn clear(row: *Row) void { row.name = undefined; }
        \\fn read() u8 {
        \\    var row: Row = .{ .left = 11, .name = "old", .right = 29 };
        \\    clear(&row);
    ;
    const tail =
        \\    return @intCast(row.left + row.name.len + row.right);
        \\}
        \\export fn start() u8 { return comptime read(); }
    ;
    try tests.checkSource(&s, head ++ "row.name = \"ok\";" ++ tail, "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(head ++ tail, "start"));
}

test "undefined slice defaults stay uninitialized until the descriptor is written" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Feature = struct { name: []const u8 = undefined, n: u8 };
        \\fn read(n: u8) u8 {
    ;
    const tail =
        \\    return r.n + @as(u8, @intCast(r.name.len));
        \\}
        \\export fn start() u8 { return comptime read(40); }
    ;
    try tests.checkSource(&s, head ++ "var r: Feature = .{ .n = n }; r.name = \"ab\";" ++ tail, "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(head ++ "const r: Feature = .{ .n = n };" ++ tail, "start"));
}

test "namespace slices freeze inferred record constructors in the declaring scope" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Entry = extern struct {
        \\    flag: u64, n: u64,
        \\    inline fn make(T: type, value: T, n: u64) Entry {
        \\        return .{ .flag = @intFromBool(value), .n = n };
        \\    }
        \\};
        \\const Other = extern struct { flag: u64, n: u64 };
        \\const Table = struct {
        \\    const entries: []const Entry = &.{ .make(bool, false, 39),
    ;
    const tail =
        \\    };
        \\};
        \\fn read(rows: []const Entry) u64 { return rows[0].n + rows[1].flag + rows[1].n; }
        \\export fn start() u64 { return read(Table.entries); }
    ;
    try tests.checkSource(&s, head ++ ".make(bool, true, 2)" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ ".make(bool, false, 8)" ++ tail, "start", 47);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other{ .flag = 1, .n = 2 }" ++ tail, "start"));
    try tests.checkSource(&s, head ++ ".make(bool, true, 2)" ++ tail, "start", 42);
}

test "imported extern record array literals initialize packed fields and defaults" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() u32 {
        \\    const entries = [_]api.Entry{
        \\        .{ .flags = .{ .size = .small, .active = false } },
        \\        .{ .flags = .{ .size = .large, .active = true } },
        \\    };
        \\    return @as(u32, @bitCast(entries[1].flags)) + entries[0].extra;
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\const Size = enum(u2) { small = 1, large = 2 };
        \\const Flags = packed struct(u32) { size: Size, pad: u5 = 0, active: bool, rest: u24 = 0 };
        \\pub const Entry = extern struct { flags: Flags, extra: u32 = 9 };
        },
    }, "start", 139);
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() u32 {
        \\    const entries = [_]api.Entry{api.Other{ .n = 5 }};
        \\    return entries[0].n;
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub const Entry = extern struct { n: u32 }; pub const Other = extern struct { n: u32 };" },
    }, "start"));
}

test "runtime selection of comptime elements blames the index or loop input" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn f() void {}\nexport fn start(i: usize) void {\n";
    inline for (.{
        .{ "const xs: [*]const type = &.{u8, bool};\n_ = xs[i];", "type", 8 },
        .{ "const xs: []const type = &.{u8, bool};\n_ = xs[i];", "type", 8 },
        .{ "const F = fn () void; const xs = [_]F{f, f};\n_ = &xs[i];", "fn () void", 9 },
        .{ "const xs = [_]type{u8, bool}; _ = i;\nfor (xs) |v| { _ = v; }", "type", 6 },
    }) |case| {
        _ = try s.request("obj.zig", null);
        try testing.expectError(error.RuntimeArgument, s.supply(prefix ++ case[0] ++ "\n}"));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings("values of type '" ++ case[1] ++ "' must be comptime-known, but index value is runtime-known", d.reason.lowering);
        try testing.expectEqual(4, d.location.line);
        try testing.expectEqual(case[2], d.location.column);
        try testing.expectEqual(1, d.notes.len);
    }
    try tests.checkSource(&s,
        \\const Row = struct { T: type };
        \\export fn start() u8 {
        \\    const xs: [*]const type = &.{u8, u32};
        \\    const rows: [2]Row = .{.{.T=u8}, .{.T=u16}};
        \\    var n: u8 = @sizeOf(xs[1]);
        \\    inline for (rows) |r| { n += @sizeOf(r.T); }
        \\    for (rows) |_| { n += 1; }
        \\    return n;
        \\}
    , "start", 9);
}

test "indexing a named struct reports its declaration and leaves tuple indexing valid" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\export fn start() void {
        \\    const Pair = struct { a: u8, b: u8 };
        \\    var p: Pair = undefined;
        \\    p[1] = 7;
        \\}
    ));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("type 'obj.start.Pair' does not support indexing", d.reason.lowering);
    try testing.expectEqual(2, d.notes.len);
    try testing.expectEqualStrings("struct declared here", d.notes[1].message);
    try testing.expectEqual(2, d.notes[1].location.line);
    try tests.checkSource(&s, "export fn start() u8 { const p = .{@as(u8,1), @as(u8,7)}; return p[1]; }", "start", 7);
}

test "for diagnostics distinguish operands, discarded bodies and exhaustion" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn get() u16 { return 4; }\nexport fn start() u8 {\n    ";
    const suffix = "\n    return 42; }";
    inline for (.{
        .{ "for (false) |_| {}", 10, "type 'bool' is not indexable and not a range", 1 },
        .{ "for (2..6, 1..4) |_, _| {}", 5, "non-matching for loop lengths", 2 },
        .{ "for (2..5) |_| true;", 20, "value of type 'bool' ignored", 2 },
        .{ "const x = for (2..5) |_| get() else false; _ = x;", 33, "value of type 'u16' ignored", 2 },
        .{ "for (1..4) |_| { break get(); }", 5, "incompatible types: 'u16' and 'void'", 1 },
        .{ "for (3..7) |i| { break i; }", 5, "incompatible types: 'usize' and 'void'", 1 },
        .{ "for (0..&.{1, 2}) |_| {}", 13, "expected type 'usize', found pointer", 1 },
    }) |case| {
        if (s.begin(prefix ++ case[0] ++ suffix, "start")) |_| return error.TestUnexpectedResult else |err| if (err == error.OutOfMemory) return err;
        const d = s.diagnostic orelse return error.TestUnexpectedResult;
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings(case[2], d.reason.lowering);
        try testing.expectEqual(3, d.location.line);
        try testing.expectEqual(case[1], d.location.column);
        try testing.expectEqual(case[3], d.notes.len);
    }
    try tests.checkSource(&s, prefix ++ "const x = for (2..6, 1..5) |_, _| { break get(); } else 0; return @intCast(x); }", "start", 4);
}

test "for diagnostics only reject a comptime address when the capture needs it" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn start() u8 {\n    comptime var a: [4]u16 = undefined;\n    var n: u8 = 0;\n    for (&a) |";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "v| { _ = v; n += 1; } return n; }", "start"));
    const d = s.diagnostic orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings("runtime value contains reference to comptime var", d.reason.lowering);
    try testing.expectEqual(4, d.location.line);
    try testing.expectEqual(2, d.notes.len);
    try testing.expectEqual(2, d.notes[1].location.line);
    try tests.checkSource(&s, prefix ++ "_| { n += 1; } return n; }", "start", 4);
}

test "slice members distinguish values, calls and type namespaces" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn start() void { const x: []const u8 = \"abc\";\n";
    inline for (.{
        .{ "_ = x.other;", 7, "no member named 'other' in '[]const u8'" },
        .{ "_ = &x.bad;", 8, "no member named 'bad' in '[]const u8'" },
        .{ "_ = @field(x, \"missing\");", 15, "no member named 'missing' in '[]const u8'" },
        .{ "x.search(1);", 2, "no field or member function named 'search' in '[]const u8'" },
        .{ "x.len();", 2, "no field or member function named 'len' in '[]const u8'" },
        .{ "_ = @TypeOf(x).ptr;", 15, "type '[]const u8' has no members" },
        .{ "_ = x; _ = ([]i32).len;", 19, "type '[]i32' has no members" },
        .{ "_ = x; _ = ([]bool).flag;", 20, "type '[]bool' has no members" },
        .{ "_ = x; var y: []i32 = undefined; y.bad = 1;", 36, "no member named 'bad' in '[]i32'" },
    }) |case| {
        _ = try s.request("obj.zig", null);
        try testing.expectError(error.MissingMember, s.supply(head ++ case[0] ++ " }"));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings(case[2], d.reason.lowering);
        try testing.expectEqual(case[1], d.location.column);
        if (comptime std.mem.startsWith(u8, case[2], "type ")) {
            try testing.expectEqualStrings("slice values have 'len' and 'ptr' members", d.notes[0].message);
            try testing.expectEqual(d.location, d.notes[0].location);
        } else try testing.expectEqual(0, d.notes.len);
    }
    try tests.checkSource(&s, "export fn start() u8 { const x: []const u8 = \"abc\"; return x.ptr[x.len - 1]; }", "start", 'c');
}

test "array initializer diagnostics distinguish the type and the opening brace" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn start() u8 { const x =\n";
    const tail = "; _ = x; return 0; }";
    inline for (.{
        .{ "[]u8{1,2}", 1, "type '[]u8' does not support array initialization syntax", error.TypeMismatch },
        .{ "[]u8{}", 5, "type '[]u8' does not support array initialization syntax", error.TypeMismatch },
        .{ "[*][*]const u8{null}", 1, "type '[*][*]const u8' does not support array initialization syntax", error.TypeMismatch },
        .{ "void{}", 5, "type 'void' does not support array initialization syntax", error.TypeMismatch },
        .{ "[2]u8{1,2,3}", 6, "expected 2 array elements; found 3", error.ArrayLengthMismatch },
        .{ "[1]u8{}", 6, "expected 1 array elements; found 0", error.ArrayLengthMismatch },
        .{ "@Vector(3, f32){1,2,3,4}", 16, "expected 3 vector elements; found 4", error.ArrayLengthMismatch },
    }) |case| {
        try testing.expectError(case[3], s.begin(head ++ case[0] ++ tail, "start"));
        const d = s.diagnostic.?;
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings(case[2], d.reason.lowering);
        try testing.expectEqual(case[1], d.location.column);
        if (comptime std.mem.startsWith(u8, case[0], "[]")) {
            try testing.expectEqualStrings("inferred array length is specified with an underscore: '[_]u8'", d.notes[0].message);
        } else try testing.expectEqual(0, d.notes.len);
    }
    try tests.checkSource(&s, head ++ "[_]u8{40,2}; return x[0]+x[1]; }", "start", 42);
}

test "array initializer diagnostics point into a referenced declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin("const data = [*][*]const u8{null}; export fn start() u8 { _ = data; return 0; }", "start"));
    try testing.expectEqualStrings("type '[*][*]const u8' does not support array initialization syntax", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(14, s.diagnostic.?.location.column);
}

test "array initializer diagnostics distinguish a slice argument from its address" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "var data: [2]i32 = undefined; fn f(_: []i32) void {} export fn start() u8 { f(\n";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "data); return 0; }", "start"));
    try testing.expectEqualStrings("array literal requires address-of operator (&) to coerce to slice type '[]i32'", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, head ++ "&data); return 42; }", "start", 42);
}

test "array initializer diagnostics use the parameter type for a dot literal" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "fn f(_: u32) void {} export fn start() u8 { f(\n";
    inline for (.{ .{ ".{1,2}", 2 }, .{ ".{}", 2 }, .{ "u32{1}", 1 } }) |case| {
        try testing.expectError(error.TypeMismatch, s.begin(head ++ case[0] ++ "); return 0; }", "start"));
        try testing.expectEqualStrings("type 'u32' does not support array initialization syntax", s.diagnostic.?.reason.lowering);
        try testing.expectEqual(case[1], s.diagnostic.?.location.column);
    }
    try tests.checkSource(&s, head ++ "42); return 42; }", "start", 42);
}

test "invalid projections distinguish the operand from the index" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{
        .{ "*i32", "x[1]", "type '*i32' does not support indexing", "x[1]" },
        .{ "bool", "x[0]", "type 'bool' does not support indexing", "x[0]" },
        .{ "u32", "&x[0]", "type 'u32' does not support indexing", "x[0]" },
        .{ "i32", "x.*", "cannot dereference non-pointer type 'i32'", "x.*" },
        .{ "[*]i32", "x.*", "index syntax required for unknown-length pointer type '[*]i32'", "x.*" },
        .{ "*anyopaque", "x.*", "cannot load opaque type 'anyopaque'", "x.*" },
        .{ "[*]u8", "x[1.5]", "fractional component prevents float value '1.5' from coercion to type 'usize'", "1.5" },
        .{ "[*]u8", "&x[false]", "expected type 'usize', found 'bool'", "false" },
        .{ "[*]u8, bad: bool", "x[bad]", "expected type 'usize', found 'bool'", "bad" },
        .{ "[*]u8, bad: f32", "x[bad]", "expected type 'usize', found 'f32'", "bad" },
        .{ "[*]u8, bad: i32", "x[bad]", "expected type 'usize', found 'i32'", "bad" },
    }) |case| {
        const source = "export fn start(x: " ++ case[0] ++ ") void { _ = " ++ case[1] ++ "; }";
        _ = try s.request("tmp.zig", null);
        if (s.supply(source)) |_| return error.ExpectedDiagnostic else |err| switch (err) {
            error.TypeMismatch, error.UnsupportedExpression, error.NarrowingReturn => {},
            else => return err,
        }
        const d = s.diagnostic orelse return error.ExpectedDiagnostic;
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings(case[2], d.reason.lowering);
        try testing.expectEqualStrings(case[3], source[d.span.start..d.span.end]);
        if (comptime std.mem.startsWith(u8, case[3], "x[")) {
            try testing.expectEqual(1, d.notes.len);
            try testing.expectEqualStrings("operand must be an array, slice, tuple, or vector", d.notes[0].message);
        } else if (comptime std.mem.endsWith(u8, case[0], "bad: i32")) {
            try testing.expectEqual(1, d.notes.len);
            try testing.expectEqualStrings("unsigned 64-bit int cannot represent all possible signed 32-bit values", d.notes[0].message);
        } else {
            try testing.expectEqual(0, d.notes.len);
        }
    }
    try tests.checkSource(&s,
        \\fn read(p: [*]const u8, i: u16) u8 { return p[i]; }
        \\export fn start() u8 { const a = [_]u8{ 3, 39 }; const p = &a[0]; return p.* + read(&a, 1); }
    , "start", 42);
}

test "invalid pointer operands name the value and locate the operator or argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{
        .{ "export fn f(v: i16) usize { return @intFromPtr(v); }", "v", "expected pointer, found 'i16'", "" },
        .{ "export fn f() void { const ptr: *u16 = undefined; _ = *ptr; }", "ptr", "expected type 'type', found '*u16'", "use '.*' to dereference pointer" },
        .{ "export fn f(ptr: *u8) void { _ = *ptr; }", "ptr", "unable to resolve comptime value", "types must be comptime-known" },
        .{ "export fn f(p: *[4]u8) void { p.*.* = 3; }", "p.*.*", "cannot dereference non-pointer type '[4]u8'", "" },
        .{ "const R = extern struct { n: u32 }; export fn f(p: *R) void { p.*.*.n = 2; }", "p.*.*", "cannot dereference non-pointer type 'tmp.R'", "struct declared here" },
        .{ "const R = struct { n: i32 }; export fn f() void { var r = R{ .n = 1 }; const p = &r; p.*.*.n = 2; }", "p.*.*", "cannot dereference non-pointer type 'tmp.R'", "struct declared here" },
        .{ "const E = enum { a, b }; comptime { const e = E.a; switch (e.*) { else => {} } }", "e.*", "cannot dereference non-pointer type 'tmp.E'", "enum declared here" },
        .{ "var buf: [7]u8 = undefined; export fn f() void { var p = &buf; _ = &p; p.*.* = 3; }", "p.*.*", "cannot dereference non-pointer type '[7]u8'", "" },
    }) |case| {
        _ = try s.request("tmp.zig", null);
        try testing.expectError(error.TypeMismatch, s.supply(case[0]));
        const d = s.diagnostic orelse return error.ExpectedDiagnostic;
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings(case[2], d.reason.lowering);
        try testing.expectEqualStrings(case[1], case[0][d.span.start..d.span.end]);
        try testing.expectEqual(@intFromBool(case[3].len != 0), d.notes.len);
        if (case[3].len != 0) try testing.expectEqualStrings(case[3], d.notes[0].message);
    }
}

test "invalid projections in a store blame the destination before the right hand side" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{
        .{ "'a'.* = 1;", "'a'.*", "cannot dereference non-pointer type 'comptime_int'" },
        .{ "var x: bool = undefined; x[0] = x[0];", "x[0]", "type 'bool' does not support indexing" },
        .{ "var a = \"aoeu\"; var bad = false; a[bad] = a[bad]; _ = &bad;", "bad]", "expected type 'usize', found 'bool'" },
    }) |case| {
        const source = "export fn start() u8 { " ++ case[0] ++ " return 0; }";
        try testing.expectError(error.TypeMismatch, s.compile(source, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqual(std.mem.find(u8, source, case[1]).?, d.span.start);
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings(case[2], d.reason.lowering);
    }
}

test "assignment diagnoses the immutable destination, not the binding of a writable view" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const S = struct { n: u8 }; const g: u8 = 0; export fn start() u8 { ";
    inline for (.{
        .{ "const x = 1;", "x", " += 2;", 1 },
        .{ "", "g", " = 3;", 1 },
        .{ "const x: S = .{ .n = 1 };", "x", " = .{ .n = 3 };", 1 },
        .{ "const x = S{ .n = 1 };", "x.n", " = 3;", 2 },
        .{ "var buf: []const u8 = \"abc\";", "buf[1]", " = 3;", 4 },
        .{ "const x: u8 = 2; const p = &x;", "p.*", " = 3;", 2 },
        .{ "var p = &@as(u32, 2);", "p.*", " = 3; _ = &p;", 2 },
        .{ "var p = &false;", "p.*", " = true; _ = &p;", 2 },
        .{ "var p = &@returnAddress();", "p.*", " = 1; _ = &p;", 2 },
        .{ "var p = &S{ .n = 2 };", "p.n", " = 3;", 2 },
    }) |case| {
        const source = prefix ++ case[0] ++ "\n" ++ case[1] ++ case[2] ++ " return 0; }";
        if (s.begin(source, "start")) return error.ExpectedDiagnostic else |err| switch (err) {
            error.UnsupportedBody, error.TypeMismatch => {},
            else => return err,
        }
        const d = s.diagnostic orelse return error.ExpectedDiagnostic;
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings("cannot assign to constant", d.reason.lowering);
        try testing.expectEqualStrings(case[1], source[d.span.start..d.span.end]);
        try testing.expectEqual(2, d.location.line);
        try testing.expectEqual(case[3], d.location.column);
    }
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var a = [_]u8{ 3, 4 };
        \\    const buf: []u8 = &a;
        \\    const p = &a[0];
        \\    buf[1] = 37;
        \\    p.* += 2;
        \\    return a[0] + a[1];
        \\}
    , "start", 42);
}

test "undefined sentinel slice fields retain their type through a union pointer capture" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { off, on: struct { src: [:0]const u8 = undefined, n: u8 } };
        \\const State = struct { u: U };
        \\fn update(s: *State, src: [:0]const u8) u8 {
        \\    switch (s.u) {
        \\        .off => return 0,
        \\        .on => |*p| {
        \\            p.src = src;
        \\            return p.src[1] + p.n;
        \\        },
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var s: State = .{ .u = .{ .on = .{ .n = 9 } } };
        \\    return update(&s, "a!");
        \\}
    , "start", 42);
}

test "undefined sentinel slice fields require a descriptor before use" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const View = struct { n: u8, bytes: [:0]const u8 };
        \\fn read(n: u8) u8 {
    ;
    const tail =
        \\    return v.n + v.bytes[0] + v.bytes[v.bytes.len];
        \\}
    ;
    const default_head =
        \\const View = struct { n: u8, bytes: [:0]const u8 = undefined };
        \\fn read(n: u8) u8 {
    ;
    try tests.checkSource(&s, default_head ++
        \\    var v = View{ .n = n };
        \\    v.bytes = "!";
    ++ tail ++ "export fn start() u8 { return read(9); }", "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(default_head ++
        \\    const v = View{ .n = n };
    ++ tail ++ "export fn start() u8 { return comptime read(9); }", "start"));
    try tests.checkSource(&s, head ++
        \\    var v = View{ .n = n, .bytes = undefined };
        \\    v.bytes = "!";
    ++ tail ++ "export fn start() u8 { return read(9); }", "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(head ++
        \\    const v = View{ .n = n, .bytes = undefined };
    ++ tail ++ "export fn start() u8 { return comptime read(9); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\    const bytes: []const u8 = "!";
        \\    const v = View{ .n = n, .bytes = bytes };
    ++ tail ++ "export fn start() u8 { return read(9); }", "start"));
}

test "pointer distance uses nominal record identity across union and slice views" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Loc = struct { start: u32, end: u32 };
        \\const Node = struct { loc: Loc = undefined, index: u32, next: u32 = 0, tag: enum(u8) { a, b } = .a };
        \\const Event = union(enum) { exit: *const Node, done };
        \\const Ast = struct { nodes: []const Node };
        \\fn dist(ast: Ast, event: Event) u8 {
        \\    switch (event) {
        \\        .exit => |node| return @intCast(node - ast.nodes.ptr),
        \\        .done => return 0,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const nodes = [_]Node{.{.index=5}, .{.index=6}, .{.index=7}};
        \\    return 40 + dist(.{.nodes=&nodes}, .{.exit=&nodes[2]});
        \\}
    , "start", 42);
}

test "a mutable sentinel byte slice stays writable through a by-value record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Doc = struct { src: [:0]u8 };
        \\fn edit(doc: Doc) u8 {
        \\    doc.src[0] += 2;
        \\    return doc.src[doc.src.len];
        \\}
        \\export fn start() u8 {
        \\    var buf = [_:0]u8{40, 3};
        \\    const end = edit(.{.src=&buf});
        \\    return buf[0] + end;
        \\}
    , "start", 42);
}

test "a sentinel slice through a record pointer includes the endpoint" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const View = struct { bytes: [:0]const u8, index: usize };
        \\fn read(v: *View) u8 {
        \\    return v.bytes[v.index] + v.bytes[v.bytes.len];
        \\}
        \\export fn start() u8 {
        \\    var view = View{ .bytes = "a*", .index = 1 };
        \\    return read(&view);
        \\}
    , "start", 42);
}

test "a runtime prefix of an imported array literal follows edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const token = @import("token.zig");
        \\fn sum(n: u8) u32 {
        \\    var result: u32 = 0;
        \\    for (token.order[0..n]) |i| result += i;
        \\    return result;
        \\}
        \\export fn start() u32 { return sum(0) + sum(2); }
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "token.zig", .bytes = "pub const order: [3]u8 = .{ 16, 17, 18 };" },
    }, "start", 33);
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "token.zig", .bytes = "pub const order: [3]u8 = .{ 16, 23, 18 };" },
    }, "start", 39);
}

test "optional record captures can copy a caller slice after a loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Name = struct { bytes: []const u8 };
        \\export fn start() u8 { return pick("ab")[0]; }
        \\fn pick(bytes: []const u8) []const u8 {
        \\    var found: ?Name = null;
        \\    var i: usize = 0;
        \\    while (i < bytes.len) : (i += 1) {
        \\        found = .{ .bytes = bytes[i..] };
    ;
    const suffix =
        \\    }
        \\    if (found) |name| return name.bytes;
        \\    return bytes;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ suffix, "start", 'b');
    try tests.checkCompileOnly(&s, prefix ++ "var tmp = [_]u8{9}; found = .{ .bytes = &tmp };" ++ suffix, "start");

    const decode =
        \\const Name = struct { bytes: []const u8 };
        \\export fn start() u8 { return pick("ab")[0]; }
        \\fn pick(bytes: []const u8) []const u8 {
        \\    var found: ?Name = null;
        \\    var packet = [_]u8{ 1, 0 };
        \\    _, found = parse(&packet, bytes) catch return bytes;
        \\    if (found) |name| return name.bytes;
        \\    return bytes;
        \\}
        \\fn parse(packet: []const u8, dest: []const u8) error{Bad}!struct { usize, Name } {
        \\    if (packet[0] >= dest.len) return error.Bad;
    ;
    const good = decode ++ "return .{ 1, .{ .bytes = dest[packet[0]..] } }; }";
    try tests.checkSource(&s, good, "start", 'b');
    gpa.free(try s.compile(decode ++ "return .{ 1, .{ .bytes = packet } }; }", "start"));
    try tests.checkSource(&s, good, "start", 'b');
}

test "forwarded slices lend the array but copy its values" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Handle = struct { context: *anyopaque };
        \\const Sink = struct { value: usize };
        \\export fn start() usize {
        \\    var sink = Sink{ .value = 0 };
        \\    send(&sink, .{ .context = &sink });
        \\    return sink.value;
        \\}
        \\fn send(out: *Sink, h: Handle) void {
        \\    var tmp = [_]u8{ 7, 42 };
        \\    forward(out, h, &tmp);
        \\}
        \\fn forward(out: *Sink, h: Handle, items: []const u8) void {
        \\    take(out, h, items);
        \\    take(out, h, items[1..]);
        \\}
        \\fn take(sink: *Sink, h: Handle, items: []const u8) void {
        \\    _ = h.context;
    ;
    const copy = source ++ "sink.value = items[0]; }";
    try tests.checkSource(&s, copy, "start", 42);
    gpa.free(try s.compile(source ++ "sink.value = @intFromPtr(items.ptr); }", "start"));
    try tests.checkSource(&s, copy, "start", 42);
}

test "rotating a slice of captured unions snapshots each tag and payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn rotate(comptime T: type, start: usize) u8 {
        \\    const Value = union(enum) { generic: T, reg: u8, wide: u64 };
        \\    var a: [4]Value = undefined;
        \\    a[0] = .{ .reg = 3 };
        \\    a[1] = .{ .generic = 70001 };
        \\    a[2] = .{ .reg = 29 };
        \\    a[3] = .{ .wide = 0x100000007 };
        \\    const items = a[start..4];
        \\    const n = items.len;
        \\    const first = items[n - 1];
        \\    items[n - 1] = items[n - 2];
        \\    items[n - 2] = items[n - 3];
        \\    items[n - 3] = first;
        \\    if (a[0].reg != 3 or a[1].wide != 0x100000007) return 1;
        \\    if (a[2].generic != 70001 or a[3].reg != 29) return 2;
        \\    return 0;
        \\}
        \\export fn entry() u8 { return rotate(u32, 1); }
    , "entry", 0);
}

test "array splat defaults follow edits and leave explicit fields alone in record arguments" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const FileEntry = struct { path: []const u8, md5: [16]u8 = @splat(";
    const body =
        \\) };
        \\fn take(entry: FileEntry) u8 {
        \\    return entry.path[0] + entry.md5[0] + entry.md5[7] + entry.md5[15];
        \\}
        \\export fn start() u8 {
        \\    return take(.{ .path = "A" }) + take(.{ .path = "B", .md5 = @splat(7) });
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "0" ++ body, "start", 152);
    try tests.checkSource(&s, prefix ++ "13" ++ body, "start", 191);
    const typed = "const FileEntry = struct { path: []const u8, md5: [16]u8 = @as(";
    const fill = ", @splat(13)" ++ body;
    try tests.checkSource(&s, typed ++ "[16]u8" ++ fill, "start", 191);
    try testing.expectError(error.TypeMismatch, s.begin(typed ++ "[15]u8" ++ fill, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(typed ++ "[16]u16" ++ fill, "start"));

    const set = "const Set = struct { ints: [2]u8, const empty: Set = .{ .ints = @splat(";
    const query =
        \\) }; };
        \\const Query = struct { add: Set = .empty };
        \\export fn start() u8 { const q: Query = .{}; return q.add.ints[1]; }
    ;
    try tests.checkSource(&s, set ++ "42" ++ query, "start", 42);
    try testing.expectError(error.OutOfRange, s.begin(set ++ "256" ++ query, "start"));
}

test "indexed record row stores check length and element identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = struct { value: u32 };
        \\const Other = struct { value: u32 };
        \\export fn start() u32 {
        \\    var grid: [2][2]Item = undefined;
        \\    for (0..2) |i| {
        \\        grid[i] =
    ;
    const tail =
        \\;
        \\    }
        \\    return grid[0][0].value + grid[1][1].value;
        \\}
    ;
    const values = "{ .{ .value = 11 }, .{ .value = 31 } }";
    try tests.checkSource(&s, head ++ "[2]Item" ++ values ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "[2]Other" ++ values ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "[1]Item{.{ .value = 11 }}" ++ tail, "start"));
}

test "nested record arrays copy rows at runtime and comptime across layout edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn probe() u8 { const Item = struct { a: ";
    const body =
        \\, b: u8 };
        \\var grid = [_][2]Item{
        \\    [_]Item{ .{ .a = 123, .b = 5 }, .{ .a = 9, .b = 13 } },
        \\    [_]Item{ .{ .a = 7, .b = 19 }, .{ .a = 3, .b = 41 } },
        \\};
        \\const old = grid[1];
        \\grid[1][0].b = 10;
        \\return old[0].b + grid[1][0].b + grid[0][1].b;
        \\}
        \\export fn start() u8 { return probe() + (comptime probe()); }
    ;
    try tests.checkSource(&s, prefix ++ "u32" ++ body, "start", 84);
    try tests.checkSource(&s, prefix ++ "u8" ++ body, "start", 84);
}

test "an array receiver borrows its owner and a partial copy keeps the rows' slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Handle = struct { context: *anyopaque };
        \\const Row = struct {
        \\    bytes: []const u8,
        \\    value: u8,
        \\    inline fn visit(row: *Row, h: Handle) error{Empty}!void {
        \\        const extra: *u8 = @ptrCast(h.context);
        \\        if (row.bytes.len == 0) return error.Empty;
        \\        row.value = row.bytes[0] + extra.*;
        \\    }
        \\};
        \\const Table = struct { rows: [3]Row, len: usize };
        \\fn read(bytes: []const u8, h: Handle) error{Empty}!Table {
        \\    var table: Table = .{ .rows = undefined, .len = 2 };
        \\    table.rows[0] = .{ .bytes = bytes, .value = 0 };
    ;
    const tail =
        \\    table.rows[1] = .{ .bytes = rest, .value = 1 };
        \\    for (table.rows[0..table.len]) |*r| try r.visit(h);
        \\    return table;
        \\}
        \\export fn start() u8 {
        \\    var extra: u8 = 3;
        \\    const result = read(&.{ 11, 25 }, .{ .context = &extra }) catch return 1;
        \\    return result.rows[0].value + result.rows[1].value;
        \\}
    ;
    const good = head ++ "const rest = bytes[1..];" ++ tail;
    try tests.checkSource(&s, good, "start", 42);
    try tests.checkSource(&s, head ++ "const rest = bytes[2..];" ++ tail, "start", 1);
    const local = "var buf = [_]u8{0}; buf[0] = bytes[1]; const rest: []const u8 = &buf;";
    try tests.checkSource(&s, head ++ local ++ tail, "start", 42);
    try tests.checkSource(&s, good, "start", 42);
}

test "an undefined imported array alias supplies mutable storage to an optional output pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Mask = @import("defs.zig").Mask;
        \\fn fill(out: ?*Mask) void { if (out) |m| { m[1] = 42; } }
        \\fn read(in: ?*const Mask) u8 { return if (in) |m| m[1] else 0; }
        \\export fn start() u8 {
        \\    var saved: Mask = undefined;
        \\    fill(&saved);
        \\    return read(&saved);
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "defs.zig", .bytes = "const N = 16; pub const Mask = [N / @bitSizeOf(u8)]u8;" },
    }, "start", 42);
}

test "inline struct results carry named records across ordinary and comptime calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const width = 2;
        \\const Row = struct {
        \\    cells: [width]u32,
        \\    fn pair(a: Row, b: Row) struct { left: Row, right: Row } {
        \\        return .{ .left = b, .right = a };
        \\    }
        \\};
        \\fn mark(row: Row, comptime n: u32) struct { row: Row, count: u32 } {
        \\    return .{ .row = row, .count = n };
        \\}
        \\export fn start() u32 {
        \\    const rows = Row.pair(.{ .cells = .{ 10, 20 } }, .{ .cells = .{ 3, 5 } });
        \\    const marked = mark(rows.left, 7);
        \\    return rows.right.cells[1] + marked.row.cells[0] + marked.count;
        \\}
    , "start", 30);
}

test "inline struct results resolve an outer array alias and only the array destructures" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Store = struct {
        \\    const Row = [2]u8;
        \\    const Item = struct {
        \\        value: Row,
        \\        fn parts(self: Item) struct { row: Row, count: u16 } {
        \\            return .{ .row = self.value, .count = 12 };
        \\        }
        \\    };
        \\};
        \\export fn start() u16 {
        \\    const item = Store.Item{ .value = .{ 10, 30 } };
    ;
    try tests.checkSource(&s, head ++
        \\    const result = item.parts();
        \\    const a, const b = result.row;
        \\    return a + b + result.count;
        \\}
    , "start", 52);
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\    const row, const count = item.parts();
        \\    return row[1] + count;
        \\}
    , "start"));
}

test "inline struct results keep the method's imported record alias across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Catalog = struct {
        \\    const Entry = @import("entry.zig").Entry;
        \\    fn pair(a: Entry, b: Entry) struct { left: Entry, right: Entry, swapped: bool } {
        \\        return .{ .left = b, .right = a, .swapped = true };
        \\    }
        \\};
        \\export fn start() u16 {
        \\    const pair = Catalog.pair(.{ .code = 7 }, .{ .code = 49 });
        \\    return if (pair.swapped) pair.left.code - pair.right.code else 0;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "entry.zig", .bytes = "pub const Entry = struct { code: u16 };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Entry = struct { code: u8 };";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "index and mask from a function's inline struct result update the selected word" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Word = u8;
        \\fn index(i: usize) struct { word: usize, mask: Word } {
        \\    return .{ .word = i, .mask = 32 };
        \\}
        \\fn set(p: *[2]u8, i: usize) void {
        \\    const bit = index(i);
        \\    (p.*)[bit.word] |= bit.mask;
        \\}
        \\export fn start() u8 {
        \\    var words = [2]u8{ 1, 10 };
        \\    set(&words, 1);
        \\    return words[1];
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn first() struct { x: u8 } { return .{ .x = 42 }; }
        \\fn second() struct { x: u8 } { return first(); }
        \\export fn start() u8 { return second().x; }
    , "start"));
}

test "indexed array pointer arguments distinguish whole rows from scalar elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn one(single: *[1]u8) void { single[0] = 5; }
        \\fn write(i: usize) u8 {
        \\    var rows: [2][3]u8 = undefined;
        \\    fill(&rows[i]);
        \\    one(&rows[0][2]);
        \\    return rows[0][2] + rows[1][2];
        \\}
        \\export fn start() u8 { return write(1); }
    ;
    try tests.checkSource(&s, source ++ "fn fill(row: *[3]u8) void { row[2] = 37; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn fill(row: *[2]u8) void { row[1] = 37; }", "start"));
}

test "an indexed borrow passes a whole row or one scalar without repeating the index" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const rows: [3][2]u64 = .{ .{ 1, 2 }, .{ 3, 4 }, .{ 0xfedcba9876543210, 0x123456789abcdef } };
        \\var calls: u8 = 0;
        \\fn index(i: usize) usize { calls += 1; return i; }
        \\fn pair(m: *const [2]u64) bool { return m[0] == 0xfedcba9876543210 and m[1] == 0x123456789abcdef; }
        \\fn single(m: *const [1]u64) u64 { return m[0]; }
        \\export fn start() u8 {
        \\    const m = &rows[index(
    ;
    const tail =
        \\)];
        \\    if (!pair(m)) return 1;
        \\    if (single(&m[index(1)]) != 0x123456789abcdef) return 3;
        \\    return calls;
        \\}
    ;
    try tests.checkSource(&s, head ++ "2" ++ tail, "start", 2);
    try tests.checkSource(&s, head ++ "3" ++ tail, "start", error.OutOfBounds);
    try tests.checkSource(&s, head ++ "1" ++ tail, "start", 1);
}

test "a preceding byte cannot misalign a sixteen-byte global array" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var first: [1]u8 = undefined;
        \\var buf: [16]u8 = undefined;
        \\export fn probe() u8 {
        \\    first[0] = 42;
        \\    const ptr: *align(16) u8 = @alignCast(&buf[0]);
        \\    ptr.* = first[0];
        \\    return buf[0];
        \\}
    , "probe", 42);
}

test "enum array borrows share writes and reinitialization but not snapshots" {
    var s = Session.init(gpa);
    defer s.deinit();
    const box = "fn Box(comptime V: type) type { return struct { const View = struct { vals: []";
    const body =
        \\V };
        \\    inline fn read() usize {
        \\        comptime {
        \\            var vals: [3]V = undefined;
        \\            vals = .{ .red, .green, .blue };
        \\            const a = View{ .vals = &vals };
        \\            const b = View{ .vals = &vals };
    ;
    const end =
        \\        }
        \\    }
        \\}; }
        \\export fn start() usize {
        \\    const E = @Enum(u8, .exhaustive, &.{"red", "green", "blue"}, &.{3, 7, 12});
        \\    return Box(E).read();
        \\}
    ;
    const alias = "a.vals[0] = a.vals[1]; vals[2] = .red; return @backingInt(vals[0]) + @backingInt(b.vals[0]) + @backingInt(a.vals[2]);";
    const reset = "vals = undefined; a.vals[0] = .green; return @backingInt(b.vals[0]);";
    const copy = "const old = vals; a.vals[0] = .green; return @backingInt(b.vals[0]) + @backingInt(old[0]);";
    try tests.checkSource(&s, box ++ body ++ alias ++ end, "start", 17);
    try tests.checkSource(&s, box ++ body ++ reset ++ end, "start", 7);
    try tests.checkSource(&s, box ++ body ++ "vals = .{ .blue, .red, .green }; return @backingInt(a.vals[0]) + @backingInt(b.vals[2]);" ++ end, "start", 19);
    try tests.checkSource(&s, box ++ body ++ copy ++ end, "start", 10);
    try testing.expectError(error.Uninitialized, s.begin(box ++ body ++ "vals = undefined; a.vals[1] = .red; return @backingInt(b.vals[0]);" ++ end, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(box ++ "const " ++ body ++ alias ++ end, "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(box ++ body ++ "a.vals[0] = .green; return @intFromPtr(b.vals.ptr);" ++ end, "start"));
}

test "comptime scalar slice and local view share edited global data" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\inline fn first(comptime w: []const f32) f32 { return w[0]; }
        \\export fn probe() u8 {
        \\    const view: []const f32 = &weights;
        \\    return @intFromFloat(first(&weights) * 10 + view[1]);
        \\}
    ;
    try tests.checkSource(&s, "const weights = [_]f32{ 1, 2, 3 };" ++ body, "probe", 12);
    try tests.checkSource(&s, "const weights = [_]f32{ 4, 7, 3 };" ++ body, "probe", 47);
}

test "comptime block preserves edited slice bounds on either side of concat" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn probe() usize {
        \\    const part = comptime blk: {
        \\        const b = text;
        \\        break :blk b[1..end];
        \\    };
        \\    const a = "!" ++ part;
        \\    const b = part ++ "?";
        \\    return a.len + a[1] + b[b.len - 2];
        \\}
    ;
    try tests.checkSource(&s, "const text = \"xAZ\"; const end = 2;" ++ body, "probe", 132);
    try tests.checkSource(&s, "const text = \"xCZ\"; const end = 2;" ++ body, "probe", 136);
    try tests.checkSource(&s, "const text = \"xCZ\"; const end = 3;" ++ body, "probe", 160);
    try testing.expectError(error.IndexOutOfBounds, s.begin("const text = \"xCZ\"; const end = 5;" ++ body, "probe"));
}

test "folded enum arrays retain the nominal lane through reflected pointer captures" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn Box(comptime V: type) type {
        \\    return struct {
        \\        inline fn read() u8 {
        \\            comptime {
        \\                const names = @typeInfo(V).@"enum".field_names;
        \\                var vals: [names.len]V = undefined;
        \\                for (&vals, @typeInfo(V).@"enum".field_values) |*x, i| x.* =
    ;
    const cast = " @fromBackingInt(@intCast(i))";
    const suffix = "; return @backingInt(vals[";
    const entry = "]); } } }; } export fn start() u8 { const E = ";
    const ty = "@Enum(u8, .exhaustive, &.{\"red\", \"green\", \"blue\"}, &.{3, 7, 12})";
    const end = "; return Box(E).read(); }";
    const read = suffix ++ "1" ++ entry ++ ty ++ end;
    try tests.checkSource(&s, prefix ++ cast ++ read, "start", 7);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ " @as(" ++ ty ++ "," ++ cast ++ ")" ++ read, "start"));
    try testing.expectError(error.InvalidEnumTag, s.begin(prefix ++ " @fromBackingInt(@as(u8, @intCast(i)) + 1)" ++ read, "start"));
    try tests.checkSource(&s, prefix ++ cast ++ suffix ++ "0" ++ entry ++ "@Enum(u0, .exhaustive, &.{\"one\"}, &.{0})" ++ end, "start", 0);
}

test "a reflected name subrange copies descriptors without changing the original" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const E = @Enum(u8, .exhaustive, &.{"red", "green", "blue"}, &.{3, 7, 12});
        \\    const names = @typeInfo(E).@"enum".field_names;
        \\    var a: [2][]const u8 = names[1..
    ;
    const suffix =
        \\].*;
        \\    a[0] = a[1];
        \\    return a[0][2] + names[1][0];
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "names.len" ++ suffix, "start", 'u' + 'g');
    try testing.expectError(error.ArrayLengthMismatch, s.begin(prefix ++ "2" ++ suffix, "start"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "4" ++ suffix, "start"));
}

test "a comptime anytype argument retains tuple array fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Tag = enum { a, b, c };
        \\const Pair = struct { []const u8, Tag };
        \\inline fn score(comptime rows: anytype) u32 {
        \\    return @intCast(rows[1][0].len + @intFromEnum(rows[0][1]));
        \\}
    ;
    try tests.checkSource(&s, source ++
        \\export fn probe() u32 {
        \\    const rows = [_]Pair{ .{ "abc", .c }, .{ "x", .b } };
        \\    return score(rows) + score([_]Pair{ .{ "q", .a }, .{ "four", .c } });
        \\}
    , "probe", 7);
    try testing.expectError(error.RuntimeArgument, s.compile(source ++
        \\fn run(tag: Tag) u32 {
        \\    const rows = [_]Pair{ .{ "abc", tag }, .{ "x", .b } };
        \\    return score(rows);
        \\}
        \\export fn probe() u32 { return run(.c); }
    , "probe"));
}

test "inline tuple array initializers match the element type structurally" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u32 {
        \\    const rows = [_]struct { []const u8, u8 }{ .{ "abc", 2 }, .{ "x", 1 } };
        \\    return @intCast(rows[0][0].len + rows[1][1]);
        \\}
    , "probe", 4);
}

test "inline for reads a slice and a nested imported record from each tuple array element" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("item.zig");
        \\export fn start() u32 {
        \\    const cases: [2]struct { []const u8, lib.Item } = .{
        \\        .{ "ab", .{ .major = 1, .minor = 2, .patch = 3 } },
        \\        .{ "xyzw", .{ .major = 5, .minor = 7, .patch = 9 } },
        \\    };
        \\    var sum: u32 = 0;
        \\    inline for (cases) |case| { sum = sum * 10 + case[1].minor + case[0][0]; }
        \\    return sum;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "item.zig", .bytes = "pub const Item = struct { major: u32, minor: u32, patch: u32 };" },
    };
    try tests.checkFiles(&s, &files, "start", 1117);
    const bad = try std.mem.replaceOwned(u8, gpa, root ++ "\x00", ", .{ .major = 5, .minor = 7, .patch = 9 }", "");
    defer gpa.free(bad);
    files[0].bytes = bad[0 .. bad.len - 1 :0];
    try testing.expectError(error.ArrayLengthMismatch, s.beginFiles(&files, "start"));
}

test "tuple array elements retain slice lengths and enum tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum { a, b, c };
        \\const Pair = struct { []const u8, Tag };
        \\export fn probe() u32 {
        \\    const rows = [_]Pair{ .{ "abc", .c }, .{ "x", .b } };
        \\    if (rows[0][1] != .c or rows[1][0][0] != 'x') return 0;
        \\    return @intCast(rows[0][0].len + @intFromEnum(rows[1][1]));
        \\}
    , "probe", 4);
}

test "tuple array reads use padded stride and copy the element before mutation" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn probe() u32 { const S = struct { ";
    const body =
        \\ rows: [2]struct { u32, u8, void } = .{ .{ 4, 3, {} }, .{ 31, 7, {} } };
        \\    };
        \\    const saved = S.rows[1];
        \\    S.rows[1][0] = 10;
        \\    if (S.rows[0][0] != 4 or S.rows[1][0] != 10 or saved[2] != {}) return 0;
        \\    return saved[0] + S.rows[1][1];
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "var" ++ body, "probe", 38);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const" ++ body, "probe"));
}

test "a tuple exposes an empty union field type without requiring its layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn probe() u8 {
        \\    const T = struct { union {} };
        \\    const field = @typeInfo(T).@"struct".field_types[0];
        \\    return if (@typeInfo(field) == .@"union") 42 else 0;
        \\}
    , "probe", 42);
}

test "a zipped loop initializes a local tagged union from the second capture" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Context = struct { pub const Word = usize; };
        \\const Rule = union(enum) { skip, value: usize, other: usize };
        \\fn sum(x: usize) usize {
        \\    var rules: [3]Rule = undefined;
        \\    rules[0] = .{ .value = x };
        \\    rules[1] = .{ .skip = {} };
        \\    rules[2] = .{ .other = 5 };
        \\    const regs = [_]usize{ 2, 11, 7 };
        \\    var total: usize = 0;
        \\    for (regs, rules) |reg, rule| {
        \\        const result: union(enum) { same, val: Context.Word } = switch (rule) {
        \\            .skip => done: { break :done .same; },
        \\            .value => |v| done: {
        \\                const next = v + 1;
        \\                break :done .{ .val = next };
        \\            },
        \\            .other => |v| .{ .val = v },
        \\        };
        \\        switch (result) {
        \\            .same => {},
        \\            .val => |v| total += reg * v,
        \\        }
        \\    }
        \\    return total;
        \\}
        \\export fn entry() usize { return sum(3); }
    , "entry", 43);
}

test "a nested switch breaks to the union initializer or returns an error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { bad: u8, generic: usize };
        \\const State = struct { value: Value };
        \\const Rule = union(enum) { skip, evaluate: usize };
        \\fn sum(state: State) error{Invalid}!usize {
        \\    var rules: [2]Rule = undefined;
        \\    rules[0] = .{ .skip = {} };
        \\    rules[1] = .{ .evaluate = 3 };
        \\    var total: usize = 0;
        \\    for (rules) |rule| {
        \\        const result: union(enum) { same, val: usize } = switch (rule) {
        \\            .skip => .same,
        \\            .evaluate => |offset| done: {
        \\                const value = state.value;
        \\                switch (value) {
        \\                    .generic => |v| break :done .{ .val = v + offset },
        \\                    else => return error.Invalid,
        \\                }
        \\            },
        \\        };
        \\        switch (result) {
        \\            .same => total += 2,
        \\            .val => |v| total += v,
        \\        }
        \\    }
        \\    return total;
        \\}
        \\export fn entry() usize {
        \\    const good = sum(.{ .value = .{ .generic = 29 } }) catch return 1;
        \\    const bad = sum(.{ .value = .{ .bad = 0 } }) catch 7;
        \\    return good + bad;
        \\}
    , "entry", 41);
}

test "zipped arrays snapshot nested tagged union fields and retain nominal identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api =
        \\pub const Item = struct { handle: u32 };
        \\pub const Options = struct {
        \\    pub const Choice = union(enum) { keep, item: Item, ignore, pipe, close };
        \\    a: Choice, b: Choice, c: Choice,
        \\};
    ;
    const root =
        \\const lib = @import("options.zig");
        \\fn sum(o: lib.Options) u32 {
        \\    var n: u32 = 0;
        \\    const choices: [3]Choice = [_]lib.Options.Choice{ o.a, o.b, o.c };
        \\    for (choices, [_]u32{ 2, 3, 5 }, [_]u32{ 7, 11, 13 }) |choice, a, b| switch (choice) {
        \\        .keep => {},
        \\        .item => |i| n += i.handle * a,
        \\        .ignore => n += b,
        \\        .pipe => n += a,
        \\        .close => n += a * b,
        \\    };
        \\    return n;
        \\}
        \\export fn start() u32 {
        \\    const x = sum(.{ .a = .keep, .b = .{ .item = .{ .handle = 17 } }, .c = .ignore });
        \\    const y = sum(.{ .a = .pipe, .b = .close, .c = .{ .item = .{ .handle = 19 } } });
        \\    return x * 1000 + y;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "const Choice = lib.Options.Choice;" },
        .{ .path = "options.zig", .bytes = api },
        .{ .path = "other.zig", .bytes = api },
    };
    try tests.checkFiles(&s, &files, "start", 64130);
    files[0].bytes = root ++ "const Choice = union(enum) { keep, item: lib.Item, ignore, pipe, close };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    // Identical sources give the two declarations the same ZIR index.
    files[0].bytes = root ++ "const Choice = @import(\"other.zig\").Options.Choice;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "qualified untagged union arrays keep a safety tag per element" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Operation = union(enum) {
        \\    action: u8,
        \\    pub const Storage = union {
        \\        unused: List.DoubleNode,
        \\        pending: Pending,
        \\        pub const Pending = struct { x: usize };
        \\    };
        \\    pub const List = struct {
        \\        pub const DoubleNode = struct { prev: u32, next: u32 };
        \\    };
        \\};
        \\export fn start() u8 {
        \\    var storage: [2]Operation.Storage = undefined;
        \\    storage[0] = .{ .unused = .{ .prev = 20, .next = 5 } };
        \\    storage[1] = .{ .pending = .{ .x = 22 } };
    ;
    try tests.checkSource(&s, head ++ "return @intCast(storage[0].unused.prev + storage[1].pending.x); }", "start", 42);
    try tests.checkSource(&s, head ++ "return @intCast(storage[0].pending.x); }", "start", error.ReachedUnreachable);
    try tests.checkSource(&s, head ++ "storage[0] = .{ .pending = .{ .x = 13 } }; return @intCast(storage[0].pending.x + storage[1].pending.x); }", "start", 35);
}

test "a nested union payload resolves sibling node fields without overwriting its operation" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Op = union(enum) {
        \\    action: u32,
        \\    skip,
        \\    const List = struct { const Node = struct { next: u32 }; };
        \\    const Storage = union {
        \\        free: List.Node,
        \\        submission: Submission,
        \\        const Submission = struct { node: List.Node, op: Op };
        \\    };
        \\};
        \\export fn start() u32 {
        \\    var items: [2]Op.Storage = undefined;
    ;
    const submit = head ++ "items[1] = .{ .submission = .{ .node = .{ .next = 10 }, .op = .{ .action = 11 } } };";
    const read = "return items[1].submission.node.next + items[1].submission.op.action; }";
    try tests.checkSource(&s, submit ++ read, "start", 21);
    try tests.checkSource(&s, submit ++ "items[1].submission.node.next = 42;" ++ read, "start", 53);
    try tests.checkSource(&s, head ++ "items[1] = .{ .free = .{ .next = 10 } }; items[1].submission.node.next = 42; return 0; }", "start", error.ReachedUnreachable);
}

test "expanded operation stores keep both tags across constructor edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const List = struct { const Element = struct { i: u32 }; };
        \\const Payload = struct { value: u32, bytes: []List.Element, data: []u8 = &.{} };
        \\const Op = union(enum) {
        \\    skip, action: Payload,
        \\    const Storage = union {
        \\        free: Node, submission: Submission,
        \\        const Submission = struct { node: Node, op: Op };
        \\    };
        \\};
        \\const Node = struct { next: u32 };
        \\const Batch = struct {
        \\    storage: []Op.Storage,
        \\    userdata: ?*anyopaque,
        \\    fn init(items: []Op.Storage) Batch {
        \\        for (items) |*item| item.* = .{ .free = .{ .next = 9 } };
        \\        return .{ .storage = items, .userdata = null };
        \\    }
        \\    fn add(b: *Batch, op: Op) void {
        \\        const item = &b.storage[0];
        \\        const node = item.free;
        \\        item.* = .{ .submission = .{ .node = .{ .next = node.next }, .op = op } };
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var items: [1]Op.Storage = undefined;
        \\    var b = Batch.init(&items);
    ;
    const add = "b.add(.{ .action = .{ .value = 33, .bytes = &.{} } });";
    const tail = "return items[0].submission.node.next + items[0].submission.op.action.value; }";
    try tests.checkSource(&s, head ++ add ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ add ++ add ++ tail, "start", error.ReachedUnreachable);
    try tests.checkSource(&s, head ++ "var messages: [1]List.Element = undefined; b.add(.{ .action = .{ .value = 33, .bytes = &messages } });" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "b.add(.{ .action = .{ .value = 18, .bytes = &.{} } });" ++ tail, "start", 27);

    const start = comptime std.mem.find(u8, head, "export fn start").?;
    const forward =
        \\fn submit(op: Op) u32 {
        \\    var items: [1]Op.Storage = undefined;
        \\    var b = Batch.init(&items);
        \\    b.add(op);
        \\    return @intCast(items[0].submission.op.action.bytes.len * 10 + items[0].submission.op.action.data.len);
        \\}
        \\export fn start() u32 {
        \\    var messages: [2]List.Element = undefined;
        \\    var data: [7]u8 = undefined;
        \\    return submit(.{ .action = .{ .value = 33, .bytes = &messages, .data = &data } });
        \\}
    ;
    try tests.checkSource(&s, head[0..start] ++ forward, "start", 27);
    // The constructor now returns an empty slice. Indexing it would trap.
    const end = comptime std.mem.find(u8, head, ", .userdata").?;
    gpa.free(try s.compile(head[0..end] ++ "[0..0]" ++ head[end..start] ++ forward, "start"));
    try tests.checkSource(&s, head[0..start] ++ forward, "start", 27);
}

test "expanded union stores preserve scalar fields beside local buffer tables" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Payload = struct { value: u32, data: []const []u8 };
        \\const Action = union(enum) {
        \\    skip, read: Payload,
        \\    const Slot = union { free: u32, used: Entry };
        \\};
        \\const Entry = struct { action: Action };
        \\const Queue = struct {
        \\    slots: []Action.Slot,
        \\    fn init(slots: []Action.Slot) Queue { return .{ .slots = slots }; }
        \\    fn put(q: *Queue, index: u32, action: Action) void {
        \\        const slot = &q.slots[index];
        \\        slot.* = .{ .used = .{ .action = action } };
        \\    }
        \\};
    ;
    const local =
        \\export fn start() u32 {
        \\    var a: [5]u8 = undefined;
        \\    var b: [7]u8 = undefined;
        \\    var slots: [2]Action.Slot = undefined;
        \\    var q = Queue.init(&slots);
        \\    q.put(1, .{ .read = .{ .value = 31, .data = &.{&a} } });
        \\    q.put(0, .{ .read = .{ .value = 11, .data = &.{&b} } });
        \\    return @intCast(slots[1].used.action.read.data[0].len * 2 + slots[0].used.action.read.data[0].len);
        \\}
    ;
    const escape =
        \\fn fill(slots: []Action.Slot) void {
        \\    var a: [5]u8 = undefined;
        \\    var q = Queue.init(slots);
        \\    q.put(1, .{ .read = .{ .value = 31, .data = &.{&a} } });
        \\}
        \\export fn start() u32 {
        \\    var slots: [2]Action.Slot = undefined;
        \\    fill(&slots);
        \\    return slots[1].used.action.read.value;
        \\}
    ;
    try tests.checkSource(&s, head ++ local, "start", 17);
    try tests.checkSource(&s, head ++ escape, "start", 31);
}

test "assign a reflected union field to a slice element" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Data = union { a: u32, b: u64 };
        \\const Node = struct { data: Data };
        \\fn put(items: []Data, elem: Node) void {
        \\    items[1] = @field(elem, "data");
        \\}
        \\export fn start() u32 {
        \\    var items: [2]Data = undefined;
        \\    put(&items, .{ .data = .{ .a = 42 } });
        \\    return items[1].a;
        \\}
    , "start", 42);
}

test "copying ordinary union slices preserves each safety tag" {
    var s = Session.init(gpa);
    defer s.deinit();
    const copy =
        \\const U = union { a: u32, b: u64 };
        \\fn copy(to: []U, from: []U) void { @memcpy(to, from); }
        \\export fn start() u64 {
        \\    var x: [2]U = undefined;
        \\    x[0] = .{ .a = 4 };
        \\    x[1] = .{ .b = 25 };
        \\    var y: [2]U = undefined;
        \\    copy(&y, &x);
        \\    return y[0].a + y[1].
    ;
    try tests.checkSource(&s, copy ++ "b; }", "start", 29);
    try tests.checkSource(&s, copy ++ "a; }", "start", error.ReachedUnreachable);
}

test "mutable ordinary union slices check the declaration, writer and active member" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Op = struct { const Storage = union { free: Node, wide: u64 }; };
        \\const Other = union { free: Node, wide: u64 };
        \\const Node = struct { prev: usize, next: usize };
        \\fn fill(items: []Op.Storage) void {
        \\    for (items, 0..) |*item, i| item.* = .{ .free = .{ .prev = i, .next = i + 40 } };
        \\    items[items.len - 1].free.prev =
    ;
    const body = "; } export fn start() usize { ";
    const tail = " = undefined; fill(&items); return items[0].free.next + items[1].free.prev; }";
    const array = "var items: [2]Op.Storage";
    try tests.checkSource(&s, head ++ "2" ++ body ++ array ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "7" ++ body ++ array ++ tail, "start", 47);
    try tests.checkSource(&s, head ++ "7" ++ body ++ array ++ " = undefined; fill(&items); return items[1].wide; }", "start", error.ReachedUnreachable);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "7" ++ body ++ "const items: [2]Op.Storage" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "7" ++ body ++ "var items: [2]Other" ++ tail, "start"));
    try tests.checkCompileOnly(&s,
        \\const Node = struct { bytes: []const u8 };
        \\const U = union { free: Node, wide: u64 };
        \\fn fill(items: []U) void {
        \\    var local: [1]u8 = undefined;
        \\    local[0] = 42;
        \\    for (items) |*item| item.* = .{ .free = .{ .bytes = &local } };
        \\}
        \\export fn start() u8 {
        \\    var items: [2]U = undefined;
        \\    fill(&items);
        \\    return items[0].free.bytes[0];
        \\}
    , "start");
}

test "a returned union slice aliases its backing array" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Op = struct { const Storage = union { free: Node, wide: u64 }; };
        \\const Node = struct { prev: usize, next: usize };
        \\const Batch = struct {
        \\    storage: []Op.Storage,
        \\    fn init(items: []Op.Storage) Batch {
        \\        for (items, 0..) |*item, i| item.* = .{ .free = .{ .prev = i, .next = i + 40 } };
        \\        return .{ .storage = items };
        \\    }
        \\};
    ;
    const start = head ++ "export fn start() usize { var items: [2]Op.Storage = undefined; const b = Batch.init(&items); ";
    const read = "return b.storage[0].free.next + b.storage.len; }";
    try tests.checkSource(&s, start ++ read, "start", 42);
    try tests.checkSource(&s, start ++ "items[0].free.next = 33; " ++ read, "start", 35);
    try tests.checkCompileOnly(&s, head ++
        \\fn escape() Batch { var items: [2]Op.Storage = undefined; return Batch.init(&items); }
        \\export fn start() usize { const b = escape();
    ++ read, "start");
}

test "undefined extern union arrays address distinct padded elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Header = extern struct { kind: u16, value: u16 };
        \\const U = extern union { header: Header, bytes: [5]u8 };
        \\fn fill(h: *Header, n: u16) void { h.* = .{ .kind = n, .value = n + 1 }; }
        \\fn read(u: *const U) u16 { return u.header.value; }
        \\export fn main() u16 {
        \\    var items: [2]U = undefined;
        \\    fill(&items[0].header, 12);
        \\    fill(&items[1].header, 31);
        \\    return read(&items[0]) * 3 + read(&items[1]);
        \\}
    , "main", 71);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const U = extern union { word: u32 };
        \\const V = extern union { word: u32 };
        \\fn fill(v: *V) void { v.word = 42; }
        \\export fn main() u32 {
        \\    var items: [2]U = undefined;
        \\    fill(&items[1]);
        \\    return items[1].word;
        \\}
    , "main"));
}

test "borrowed record slice fields keep their declaring type and access across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api =
        \\pub const Item = struct { pad: u64, n: u32 };
        \\pub const Group = struct {
        \\    pub const Entry = Item;
        \\    pub const Other = struct { pad: u64, n: u32 };
        \\};
        \\pub fn check(i: usize) u32 {
        \\    var data: [2]Item = undefined;
        \\    data[0].n = 5;
        \\    data[1].n = 30;
        \\    const raw = Raw{ .items = &data };
        \\    run(&raw, i);
        \\    return data[0].n * 2 + data[1].n;
        \\}
        \\const Raw = struct { items: []Item };
        \\fn update(p: *Item) void { p.n += 7; }
        \\fn run(raw: *const anyopaque, i: usize) void {
        \\    const v: *const View = @ptrCast(@alignCast(raw));
        \\    const item = &v.items[i];
        \\    update(item);
        \\}
        \\pub const View = struct { items: []
    ;
    const root = "export fn start() u32 { return @import(\"api.zig\").check(";
    const tail = "); }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "1" ++ tail },
        .{ .path = "api.zig", .bytes = api ++ "Group.Entry };" },
    };
    try tests.checkFiles(&s, &files, "start", 47);
    files[0].bytes = root ++ "2" ++ tail;
    try tests.checkFiles(&s, &files, "start", error.OutOfBounds);
    files[0].bytes = root ++ "0" ++ tail;
    try tests.checkFiles(&s, &files, "start", 54);
    files[1].bytes = api ++ "align(8) Group.Entry };";
    try tests.checkFiles(&s, &files, "start", 54);
    files[1].bytes = api ++ "align(1) Group.Entry };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = api ++ "const Group.Entry };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = api ++ "Group.Other };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "record slice initializers store parallel pointer captures and loop locals" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Dep = struct { n: usize };
        \\const Row = struct { value: *Dep, flag: ?u8 };
        \\fn put(rows: []Row, deps: []
    ;
    const body =
        \\Dep) void {
        \\    for (deps, 0..) |*dep, i| { rows[i] = .{ .value = dep, .flag = 7 }; }
        \\}
    ;
    const caller =
        \\export fn start() usize {
        \\    var rows: [2]Row = undefined;
        \\    var deps = [_]Dep{ .{ .n = 11 }, .{ .n = 35 } };
        \\    put(&rows, &deps);
        \\    return rows[1].value.n + (rows[0].flag orelse 0);
        \\}
    ;
    try tests.checkSource(&s, head ++ body ++ caller, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ body ++ caller, "start"));
    const temporary =
        \\Dep) void {
        \\    for (deps, 0..) |*dep, i| {
        \\        var tmp: Dep = .{ .n = dep.n };
        \\        rows[i] = .{ .value = &tmp, .flag = 7 };
        \\    }
        \\}
    ;
    gpa.free(try s.compile(head ++ temporary ++ caller, "start"));
    const escape = head ++ body ++
        \\fn publish(rows: []Row) void {
        \\    var deps = [_]Dep{ .{ .n = 11 }, .{ .n = 35 } };
        \\    put(rows, &deps);
        \\}
        \\export fn start() usize {
        \\    var rows: [2]Row = undefined;
        \\    publish(&rows);
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, escape, "start", 42);
    try tests.checkSource(&s, head ++ body ++ caller, "start", 42);
}

test "record slice initializers resolve sibling types in the declaring record" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Entry = struct {
        \\    const Attr = struct { id: u64 };
        \\    const Other = struct { id: u64 };
        \\    fields: []Attr,
        \\};
        \\fn count(e: Entry) usize { return e.fields.len; }
        \\export fn start() usize {
        \\    var storage: [3]Entry.
    ;
    const tail = " = undefined; return count(.{ .fields = &storage }); }";
    try tests.checkSource(&s, source ++ "Attr" ++ tail, "start", 3);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "Other" ++ tail, "start"));
}

test "nested options preserve a qualified record slice and its empty default" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Data = struct {
        \\    const Item = struct { n: u32 };
        \\    const Other = struct { n: u32 };
        \\};
        \\const Request = struct {
        \\    const Options = struct { items: []const Data.Item = &.{} };
        \\    const Stream = struct { options: Options = .{} };
        \\    fn count(o: Stream) usize { return o.options.items.len; }
        \\};
        \\export fn start() usize {
        \\    var items: [3]Data.
    ;
    const tail =
        \\ = undefined;
        \\    return Request.count(.{}) + Request.count(.{ .options = .{ .items = &items } });
        \\}
    ;
    try tests.checkSource(&s, source ++ "Item" ++ tail, "start", 3);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "Other" ++ tail, "start"));
}

test "a returned view resolves its slice element in the enclosing record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Box = struct {
        \\    items: []const Item,
        \\    const Item = struct { n: u32 };
        \\    const View = struct { items: []const Item };
        \\    fn view(self: *const Box) View { return .{ .items = self.items }; }
        \\};
        \\export fn start() u8 {
        \\    var items: [3]Box.Item = undefined;
        \\    const box: Box = .{ .items = &items };
        \\    const v = box.view();
        \\    return @intCast(v.items.len);
        \\}
    , "start", 3);
}

test "record array keeps enum defaults and nested string slices across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Row = struct {
        \\    name: []const u8,
        \\    kind: enum(u8) { a = 2, b = 7 } = .a,
        \\    args: []const []const u8,
        \\};
        \\const rows = [_]Row{
        \\    .{ .name = "a", .args = &.{} },
        \\    .{ .name = "xyz", .kind = .b, .args = &.{ "one",
    ;
    const tail =
        \\    } },
        \\};
        \\export fn start() usize {
        \\    var n: usize = 0;
        \\    for (rows) |row| {
        \\        n += @backingInt(row.kind) * row.name.len;
        \\        for (row.args) |arg| n += arg[0] + arg.len;
        \\    }
        \\    return n;
        \\}
    ;
    try tests.checkSource(&s, head ++ "\"two\"" ++ tail, "start", 256);
    try tests.checkSource(&s, head ++ "\"a\"" ++ tail, "start", 235);
}

test "a const array pointer field observes writes to a live local array" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const View = struct { digits: *const [3]u8 = "abc" };
        \\export fn start() u8 {
        \\    var digits = [3]u8{ 7, 11, 13 };
        \\    const view = View{ .digits = &digits };
        \\    digits[1] = 42;
        \\    return view.digits[1];
        \\}
    , "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\const View = struct { digits: *const [3]u8 = "abc" };
        \\fn make() View {
        \\    var digits = [3]u8{ 7, 11, 13 };
        \\    const view = View{ .digits = &digits };
        \\    digits[1] = 42;
        \\    return view;
        \\}
        \\const frozen = make();
        \\export fn start() u8 { return frozen.digits[1]; }
    , "start"));
}

test "iteration projects a constant record slice with fixed string pointers across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Card = struct { items: []const Item };
        \\const Item = struct { id: usize, code: *const [3]u8 };
        \\const card = Card{ .items = &[_]Item{
        \\    .{ .id = 2, .code = "abc" },
        \\    .{ .id = 5, .code =
    ;
    const tail =
        \\    },
        \\} };
        \\fn score(id: usize, code: [3]u8) usize { return id * code[1]; }
        \\export fn start() usize {
        \\    const a = card.items;
        \\    const b = card.items;
        \\    if (a.ptr != b.ptr) return 0;
        \\    var total: usize = 0;
        \\    for (card.items) |item| total += score(item.id, item.code.*);
        \\    return total;
        \\}
    ;
    try tests.checkSource(&s, head ++ "\"def\"" ++ tail, "start", 701);
    try tests.checkSource(&s, head ++ "\"d!f\"" ++ tail, "start", 361);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "\"de\"" ++ tail, "start"));
}

test "iteration reads a record slice through a fallible pointer result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { id: u64 };
        \\const Table = struct { entries: []Entry };
        \\fn lookup(t: *Table) error{Bad}!*const Table { return t; }
        \\fn total(table: *Table) error{Bad}!u64 {
        \\    const t = try lookup(table);
        \\    var sum: u64 = 0;
        \\    for (t.entries) |e| sum += e.id;
        \\    return sum;
        \\}
        \\export fn start() u64 {
        \\    var storage: [2]Entry = undefined;
        \\    storage[0].id = 13;
        \\    storage[1].id = 7;
        \\    var t = Table{ .entries = &storage };
        \\    return total(&t) catch 0;
        \\}
    , "start", 20);
}

test "passing a qualified record slice field preserves identity and access across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api =
        \\const Item = struct { pad: u64, n: u32 };
        \\const Group = struct {
        \\    pub const Entry = Item;
        \\    pub const Other = struct { pad: u64, n: u32 };
        \\};
        \\const Raw = struct { items: []Item };
        \\fn update(items: []Item) void { items[items.len - 1].n += 7; }
        \\fn run(raw: *const anyopaque) void {
        \\    const v: *const View = @ptrCast(@alignCast(raw));
        \\    update(v.items);
        \\}
        \\pub fn check() u8 {
        \\    var data: [2]Item = undefined;
        \\    data[0].n = 5;
        \\    data[1].n = 25;
        \\    const raw = Raw{ .items = &data };
        \\    run(&raw);
        \\    return @intCast(data[0].n * 2 + data[1].n);
        \\}
        \\const View = struct { items: []
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "export fn start() u8 { return @import(\"api.zig\").check(); }" },
        .{ .path = "api.zig", .bytes = api ++ "Group.Entry };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = api ++ "Group.Other };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = api ++ "const Group.Entry };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = api ++ "align(1) Group.Entry };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = api ++ "align(8) Group.Entry };";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "indexed union slice field uses the descriptor length and the whole union stride" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Raw = struct { items: []u64 };
        \\const View = @import("view.zig").View;
        \\fn run(raw: *const anyopaque, i: usize) usize {
        \\    const v: *const View = @ptrCast(@alignCast(raw));
        \\    const p = &v.items[i].small;
        \\    p.* += 3;
        \\    return p.* + v.items.len;
        \\}
        \\export fn start() usize {
        \\    var data = [_]u64{ 10, 39 };
        \\    const raw = Raw{ .items = &data };
        \\    return run(&raw,
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source ++ "1); }" },
        .{ .path = "view.zig", .bytes =
        \\const Group = struct { const Slot = extern union { wide: u64, small: u32 }; };
        \\pub const View = struct { items: []Group.Slot };
        },
    };
    try tests.checkFiles(&s, &files, "start", 44);
    files[0].bytes = source ++ "2); }";
    try tests.checkFiles(&s, &files, "start", error.OutOfBounds);
}

test "zipped pointer captures update the selected extern union array range" {
    const source =
        \\const Cell = extern union { word: u32, bytes: [12]u8 };
        \\fn fill(end: usize) u8 {
        \\    var cells: [4]Cell = undefined;
        \\    const view = (&cells)[1..end];
        \\    const values = [_]u32{ 23, 19 };
        \\    for (view, values) |*cell, value| cell.word = value;
        \\    return @intCast(cells[1].word + cells[2].word);
        \\}
        \\export fn start() u8 { return fill(
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "3); }", "start", 42);
    try tests.checkSource(&s, source ++ "5); }", "start", error.OutOfBounds);
    try tests.checkSource(&s, source ++ "0); }", "start", error.OutOfBounds);
}

test "nested enum store checks the union slot once and keeps its active tag" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Raw = struct { items: []u64 };
        \\const View = struct { items: []Slot };
        \\const Index = enum(u32) { done = 42, _ };
        \\const Node = struct { code: u32, tail: Index };
        \\const Slot = union { wide: u64, entry: Entry };
        \\const Entry = struct { node: Node };
        \\var calls: u32 = 0;
        \\fn idx(i: usize) usize { calls += 1; return i; }
        \\fn run(raw: *const anyopaque, i: usize) void {
        \\    const v: *const View = @ptrCast(@alignCast(raw));
        \\    v.items[idx(i)].entry.node.tail = .done;
        \\}
        \\export fn start() u32 {
        \\    var data = [_]u64{ 10, 1, 39,
    ;
    const call = " }; const raw = Raw{ .items = data[0..2] }; run(&raw, ";
    const tail =
        \\    );
        \\    if (calls != 1 or data[0] != 10 or data[3] != 1) return 0;
        \\    return if (data[2] == 0x2a00000027) 42 else 0;
        \\}
    ;
    try tests.checkSource(&s, source ++ "1" ++ call ++ "1" ++ tail, "start", 42);
    try tests.checkSource(&s, source ++ "1" ++ call ++ "2" ++ tail, "start", error.OutOfBounds);
    try tests.checkSource(&s, source ++ "0" ++ call ++ "1" ++ tail, "start", error.ReachedUnreachable);
}

test "direct and saved union elements accept a record containing a computed tagged result" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api =
        \\const Shape = union(enum) { off, on: u32 };
        \\pub const Operation = struct {
        \\    pub const Result = result: {
        \\        const info = @typeInfo(Shape).@"union";
        \\        break :result @Union(.auto, info.tag_type.?, info.field_names, info.field_types, &@splat(.{}));
        \\    };
        \\    pub const Slot = union {
        \\        wide: u64, entry: Entry,
        \\        pub const Entry = struct { result: Result };
        \\    };
        \\};
        \\pub fn compute() error{Canceled}!Operation.Result { return .{ .on = 42 }; }
        \\pub const View = struct { items: []
    ;
    const head =
        \\const api = @import("api.zig");
        \\const Raw = struct { items: []u64 };
        \\fn run(raw: *const anyopaque, i: usize) void {
        \\    const v: *const api.View = @ptrCast(@alignCast(raw));
        \\    const result = api.compute() catch unreachable;
    ;
    const tail =
        \\ = .{ .entry = .{ .result = result } };
        \\}
        \\export fn start() u32 {
        \\    var data = [_]u64{ 10, 0, 17, 0 };
        \\    const raw = Raw{ .items = data[0..2] };
        \\    run(&raw, 1);
        \\    if (data[0] != 10 or data[2] != 0x10000002a or data[3] != 1) return 0;
        \\    return 42;
        \\}
    ;
    inline for (.{ "const slot = &v.items[i]; slot.*", "v.items[i]" }) |dest| {
        var files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = head ++ dest ++ tail },
            .{ .path = "api.zig", .bytes = api ++ "Operation.Slot };" },
        };
        try tests.checkFiles(&s, &files, "start", 42);
        files[1].bytes = api ++ "const Operation.Slot };";
        try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    }
}

test "an optional sibling result keeps the computed union after reusing its slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Shape = union(enum) { off, on: u32 };
        \\const Operation = struct {
        \\    pub const Result = result: {
        \\        const info = @typeInfo(Shape).@"union";
        \\        break :result @Union(.auto, info.tag_type.?, info.field_names, info.field_types, &@splat(.{}));
        \\    };
        \\    pub const Slot = union {
        \\        wide: Wide, entry: Entry,
        \\        pub const Wide = struct { n: u64 };
        \\        pub const Entry = struct { result: Result };
        \\    };
        \\};
        \\const View = struct {
        \\    items: []Operation.Slot,
        \\    const Item = struct { index: u32, result: Operation.Result };
        \\    fn take(v: *View) ?Item {
        \\        const entry = v.items[0].entry;
        \\        v.items[0] = .{ .wide = .{ .n = 7 } };
        \\        return .{ .index = 2, .result = entry.result };
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var slots: [1]Operation.Slot = undefined;
        \\    slots[0] = .{ .entry = .{ .result = .{
    ;
    const tail =
        \\    } } };
        \\    var v = View{ .items = &slots };
        \\    const item = v.take().?;
        \\    const result = item.result;
        \\    return item.index + result.on;
        \\}
    ;
    try tests.checkSource(&s, head ++ ".on = 40" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ ".off = {}" ++ tail, "start", error.ReachedUnreachable);
    try tests.checkSource(&s, head ++ ".on = 17" ++ tail, "start", 19);
}

test "a saved union element copies a result-location local on break and exhaustion" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "api.zig", .bytes =
        \\const Input = union(enum) {
        \\    number: A, pair: B,
        \\    const A = struct { pub const Output = u32; };
        \\    const B = struct { const E = error{Closed, Full}; pub const Output = struct { ?E, usize }; };
        \\};
        \\pub const Op = struct {
        \\    pub const Out = map: {
        \\        const info = @typeInfo(Input).@"union";
        \\        var types: [info.field_names.len]type = undefined;
        \\        for (info.field_types, &types) |F, *ty| ty.* = F.Output;
        \\        break :map @Union(.auto, info.tag_type.?, info.field_names, &types, &@splat(.{}));
        \\    };
        \\    pub const Slot = union { wide: u64, entry: Entry, pub const Entry = struct { result: Out }; };
        \\};
        \\pub const View = struct { items: []Op.Slot };
        },
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Raw = struct { items: []u64 };
        \\fn fill(raw: *const anyopaque, n: usize, stop: usize) void {
        \\    const v: *const api.View = @ptrCast(@alignCast(raw));
        \\    const slot = &v.items[1];
        \\    const result: api.Op.Out = .{ .pair = for (0..n) |i| {
        \\        if (i == stop) break .{ error.Full, i };
        \\    } else .{ null, n } };
        \\    slot.* = .{ .entry = .{ .result = result } };
        \\}
        \\fn read(raw: *const anyopaque) usize {
        \\    const v: *const api.View = @ptrCast(@alignCast(raw));
        \\    const r = v.items[1].entry.result;
        \\    if (r.pair.@"0" == null) return r.pair.@"1";
        \\    if (r.pair.@"0".? != error.Full) return 0;
        \\    return r.pair.@"1" + 40;
        \\}
        \\export fn start() usize {
        \\    var data = [_]u64{ 10, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
        \\    const raw = Raw{ .items = data[0..2] };
        \\    fill(&raw, 3, 2);
        \\    if (read(&raw) != 42) return 1;
        \\    fill(&raw, 1, 2);
        \\    if (read(&raw) != 1 or data[0] != 10) return 2;
        \\    return 42;
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "saved union element pointers retain bounds and access across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api =
        \\const Group = struct {
        \\    const Slot = extern union { wide: u64, entry: extern struct { code: u32 } };
        \\};
        \\pub const View = struct { items: []
    ;
    const source =
        \\const Raw = struct { items: []u64 };
        \\const View = @import("view.zig").View;
        \\fn run(raw: *const anyopaque, i: usize) u32 {
        \\    const v: *const View = @ptrCast(@alignCast(raw));
        \\    const slot = &v.items[i];
        \\    const entry = &slot.entry;
    ;
    const tail =
        \\    return entry.code;
        \\}
        \\export fn start() u32 {
        \\    var data = [_]u64{ 10, 39 };
        \\    const raw = Raw{ .items = &data };
        \\    return run(&raw,
    ;
    const edit = source ++ " entry.code += 3;" ++ tail;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = edit ++ "1); }" },
        .{ .path = "view.zig", .bytes = api ++ "Group.Slot };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = edit ++ "2); }";
    try tests.checkFiles(&s, &files, "start", error.OutOfBounds);
    const capture = source ++ "const items = v.items; for (items[1..2]) |*cell| cell.wide = 42;" ++ tail ++ "1); }";
    files[0].bytes = capture;
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = api ++ "const Group.Slot };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = source ++ tail ++ "1); }";
    try tests.checkFiles(&s, &files, "start", 39);
    files[0].bytes = edit ++ "1); }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "replacing an incoming union copies nested data and slice descriptors" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Input = struct { n: u8, data: []const u8 };
        \\const Out = struct {
        \\    copy: Input,
        \\    text: []const u8,
        \\    fn init(p: *const Input) Out {
        \\        return .{ .copy = p.*, .text = text };
        \\    }
        \\};
        \\const U = union(enum) { first: *const Input, done: Out, num: usize };
        \\fn advance(u: *U) void {
        \\    switch (u.*) {
        \\        .first => |p|
    ;
    const tail =
        \\        .done => |*o| {
        \\            const n = o.copy.n + o.copy.data[0] + o.text[0];
        \\            u.* = .{ .num = n };
        \\        },
        \\        .num => unreachable,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var input = Input{ .n = 3, .data = "!" };
        \\    var u = U{ .first = &input };
        \\    advance(&u);
        \\    input.n = 99;
        \\    advance(&u);
        \\    return @intCast(u.num);
        \\}
    ;
    const good = head ++ " u.* = .{ .done = .init(p) }," ++ tail;
    const local_view = head ++
        \\{
        \\    var tmp = [_]u8{ p.n, 2 };
        \\    const local = Input{ .n = p.n, .data = tmp[0..] };
        \\    u.* = .{ .done = .init(&local) };
        \\},
    ++ tail;
    const first = "const text = \"A\";";
    try tests.checkSource(&s, first ++ good, "start", 101);
    try tests.checkCompileOnly(&s, first ++ local_view, "start");
    try tests.checkSource(&s, "const text = \"J\";" ++ good, "start", 110);
}

test "a saved union element supplies a value or a pointer to its field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\    var items: [2]U = undefined;
        \\    items[i] = U{ .small = 39 };
        \\    const slot = &items[i];
        \\    const p = &slot.small;
        \\    p.* += 3;
    ;
    inline for (.{ "union(enum)", "union" }) |kind| {
        const head = "const U = " ++ kind ++ " { small: u32, wide: u64 }; fn pick(i: usize)";
        try tests.checkSource(&s, head ++ " u32 {" ++ body ++ "return p.*; } export fn start() u32 { return pick(1); }", "start", 42);
        try tests.checkCompileOnly(&s, head ++ " *u32 {" ++ body ++ "return p; } export fn start() u32 { return pick(1).*; }", "start");
    }
}

test "nested union slice field follows enclosing payload declarations across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api =
        \\pub const View = struct { items: []Group.Slot };
        \\const Group = struct {
        \\    const Slot = union { small: u32, node: List.Pair };
        \\    const List = struct { const Pair = struct { prev: Index, next: Index }; };
        \\    const Index = enum(
    ;
    const tail = ") { none, _ }; };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Raw = struct { items: []u64 };
        \\const View = @import("view.zig").View;
        \\fn stride(raw: *const anyopaque) usize {
        \\    const v: *const View = @ptrCast(@alignCast(raw));
        \\    return @intFromPtr(&v.items[1].small) - @intFromPtr(&v.items[0].small);
        \\}
        \\export fn start() usize {
        \\    var data = [_]u64{ 0, 0, 0, 0, 0, 0 };
        \\    const raw = Raw{ .items = &data };
        \\    return stride(&raw);
        \\}
        },
        .{ .path = "view.zig", .bytes = api ++ "u32" ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 12);
    files[1].bytes = api ++ "u64" ++ tail;
    try tests.checkFiles(&s, &files, "start", 24);
}

test "by-value single pointer arrays borrow pointees and preserve slot layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn start() u64 {
        \\    var data = [_]u64{ 3, 7, 11 };
        \\    update(.{ &data[2], &data[0], &data[2] });
        \\    return data[2] + data[0];
        \\}
    ;
    try tests.checkSource(&s, body ++
        \\fn update(xs: [3]*u64) void {
        \\    xs[0].* += xs[1].*;
        \\    xs[2].* *= 2;
        \\}
    , "start", 31);
    try testing.expectError(error.TypeMismatch, s.begin(body ++ "fn update(_: [2]*u64) void {}", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(body ++ "fn update(xs: [3]*const u64) void { xs[1].* = 0; }", "start"));
    try testing.expectError(error.Overflow, s.begin(body ++ "fn update(_: [536870912]*u8) void {}", "start"));
}

test "by-value pointer arrays forward a local pointer through a slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\    var x: u8 = 7;
        \\    var y: u8 = 42;
        \\    const slots = [2]*u8{ &x, &y };
        \\    return last(slots);
        \\}
    ;
    try tests.checkSource(&s, "fn last(xs: [2]*u8) u8 { return xs[1].*; } export fn start() u8 {" ++ body, "start", 42);
    try tests.checkCompileOnly(&s, "fn last(xs: [2]*u8) *u8 { return xs[1]; } fn escape() *u8 {" ++ body ++
        \\export fn start() u8 { return escape().*; }
    , "start");
}

test "by-value many pointer arrays preserve count edits and element constness" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "fn last(comptime n: comptime_int, slots: [n][*]";
    const body =
        \\u8) u8 {
        \\    return slots[n - 1][1];
        \\}
        \\export fn start() u8 {
    ;
    const two =
        \\    const slots = [2][*]const u8{ "ab", "cd" };
        \\    return last(2, slots);
        \\}
    ;
    const three =
        \\    const slots = [3][*]const u8{ "ab", "cd", "ef" };
        \\    return last(3, slots);
        \\}
    ;
    try tests.checkSource(&s, head ++ "const " ++ body ++ two, "start", 'd');
    try tests.checkSource(&s, head ++ "const " ++ body ++ three, "start", 'f');
    try testing.expectError(error.TypeMismatch, s.begin(head ++ body ++ two, "start"));
}

test "many pointer cursors preserve the stride and writability of pointer slots" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\[*]const u8) void {
        \\    var p = slots.ptr;
        \\    p += 1;
        \\    p[0] = slots[0];
        \\}
        \\export fn start() u8 {
        \\    var slots = [2][*]const u8{ "ab", "cd" };
        \\    replace(&slots);
        \\    return slots[1][1];
        \\}
    ;
    try tests.checkSource(&s, "fn replace(slots: []" ++ body, "start", 'b');
    try testing.expectError(error.TypeMismatch, s.begin("fn replace(slots: []const " ++ body, "start"));
    try testing.expectEqualStrings("cannot assign to constant", s.diagnostic.?.reason.lowering);
}

test "generic many pointers retain nonzero sentinel arguments" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn scan(comptime T: type, comptime end: T, p: [*:end]const T) usize {
        \\    var i: usize = 0;
        \\    while (p[i] != end) i += 1;
        \\    return i;
        \\}
        \\export fn start() usize {
        \\    return scan(u16, 513, &[_:513]u16{ 0, 1, 2 });
        \\}
    , "start", 3);
}

test "many pointers preserve typed sentinels past the last element" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    const E = enum(u8) { item = 3, end = 91 };
        \\    var tags: [*:.end]const E = &[_:.end]E{.item};
        \\    _ = &tags;
        \\    const opts: [*:null]const ?i32 = &[_:null]?i32{0};
        \\    const nums: [*:2.5]const f32 = &[_:2.5]f32{1.25};
        \\    const bytes: [*:7]const u8 = @ptrCast(&[_:7]u8{2});
        \\    if (bytes[1] != 7) return 0;
        \\    if (opts[0] == null or opts[1] != null or nums[1] != 2.5) return 0;
        \\    return @backingInt(tags[1]);
        \\}
    , "main", 91);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn main() u8 {
        \\    var p: [*:null]const ?i32 = &[_:0]?i32{1};
        \\    _ = &p;
        \\    return @intFromBool(p[1] == null);
        \\}
    , "main"));
}

test "inferred arrays of record slices keep separate lengths and access" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() usize {
        \\    const T = struct { v: bool };
        \\    const a = [_][]const T{ &[_]T{.{ .v = false }}, &[_]T{.{ .v = false }, .{ .v = true }} };
        \\    var b = [_][]const T{&[_]T{.{ .v = false }}};
        \\    b[0] = a[1];
        \\    if (!b[0][1].v) return 0;
        \\    return a.len * 1000 + b.len * 100 + a[0].len * 10 + b[0].len;
        \\}
    , "main", 2112);

    const prefix =
        \\export fn main() u8 {
        \\    const T = struct { v: bool };
        \\    var items = [_]T{.{ .v = false }};
    ;
    try tests.checkSource(&s, prefix ++
        \\    const a = [_][]T{&items};
        \\    a[0][0].v = true;
        \\    return @intFromBool(items[0].v);
        \\}
    , "main", 1);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++
        \\    var a = [_][]const T{&items};
        \\    _ = &a;
        \\    a[0][0].v = true;
        \\    return 0;
        \\}
    , "main"));
}

test "a borrowed field's union alias follows its declaring file across edits" {
    const api =
        \\pub const Box = struct { pub const U = union(enum) { a: u8, b: u8 }; };
        \\const U = union(enum) { a: u8, b: u8 };
        \\pub const Item = extern struct { ptr: *const Alias };
        \\const Alias =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const U = api.Box.U;
        \\const Ops = struct { f: *const fn ([]api.Item) u8 = sum };
        \\fn get(p: *const U) u8 { return p.a; }
        \\fn sum(rs: []api.Item) u8 {
        \\    var result: u8 = 0;
        \\    for (rs) |*r| result += get(r.ptr);
        \\    return result;
        \\}
        \\export fn main() u8 { const ops = Ops{}; _ = ops; return 0; }
        },
        .{ .path = "api.zig", .bytes = api ++ " Box.U;" },
    };
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "main", 0);
    files[1].bytes = api ++ " U;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "main"));
}

test "paired loop captures forward a union pointer field and a writable union element" {
    const head =
        \\const U = union(enum) { a: u8, b: u8 };
        \\const R = extern struct { ptr: *const U };
        \\const Out = extern union { n: u8, long: u32 };
        \\const Other = extern union { n: u8, long: u32 };
        \\fn get(p:
    ;
    const tail =
        \\) void { o.n = p.a + 1; }
        \\fn sum(rs: []R) u8 {
        \\    var buf: [2]Out = undefined;
        \\    var result: u8 = 0;
        \\    for (rs, buf[0..rs.len]) |*r, *out| {
        \\        get(r.ptr, out);
        \\        result = result * 2 + out.n;
        \\    }
        \\    return result;
        \\}
        \\export fn main() u8 {
        \\    var a: U = .{ .a = 3 };
        \\    var b: U = .{ .a = 11 };
        \\    var rs = [2]R{ .{ .ptr = &a }, .{ .ptr = &b } };
        \\    return sum(&rs);
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ " *const U, o: *Out" ++ tail, "main", 20);
    inline for (.{ " *U, o: *Out", " *align(16) const U, o: *Out", " *const U, o: *align(16) Out", " *const U, o: *Other" }) |params| {
        try testing.expectError(error.TypeMismatch, s.begin(head ++ params ++ tail, "main"));
    }
}

test "casting address words cannot manufacture a slice of borrowed union pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const U = union(enum) { a: u8, b: u8 };
        \\const R = extern struct { ptr: *const U };
        \\fn read(rs: []R) usize { return rs.len; }
        \\export fn main() usize {
        \\    var a: U = .{ .a = 3 };
        \\    var rs = [_]usize{ @intFromPtr(&a) };
        \\    return read(@ptrCast(&rs));
        \\}
    , "main"));
}

test "array element initialization writes an empty slice default and rechecks its initializer on replay" {
    const root =
        \\const Item = @import("item.zig");
        \\export fn start() u8 {
        \\    var items: [2]Item = undefined;
        \\    for (0..2) |i| items[i] = .{ .n = 7 };
        \\    items[1] = .{ .n = 8, .bytes = "#" };
        \\    if (@intFromPtr(items[0].bytes.ptr) == 0) return 0;
        \\    return items[0].n + @as(u8, @intCast(items[0].bytes.len)) + items[1].bytes[0];
        \\}
    ;
    const head = "n: u8, bytes: []const u8 = ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "item.zig", .bytes = head ++ "&.{}," },
    };
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = head ++ "&.{9},";
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
    files[1].bytes = head ++ "&.{},";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a slice of named records gets an empty slice default at the call site" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u64 };
        \\const Options = struct { items: []const Item = &.{}, code: u8 };
        \\fn read(options: Options) u8 {
        \\    if (@intFromPtr(options.items.ptr) == 0) return 1;
        \\    return options.code + @as(u8, @intCast(options.items.len));
        \\}
        \\export fn start() u8 {
        \\    return read(.{ .code = 42 });
        \\}
    , "start", 42);
}

test "copy a nested record with a typed empty slice default" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = struct { id: u8 };
        \\const Other = struct { id: u8 };
        \\const Registry = struct { items: []Item = &[_]
    ;
    const tail =
        \\{} };
        \\const Parsed = struct { value: Registry };
        \\fn get(parsed: Parsed) Registry { return parsed.value; }
        \\export fn start() u8 {
        \\    if (get(.{ .value = .{} }).items.len != 0) return 1;
        \\    var buf = [_]Item{.{ .id = 42 }};
        \\    const result = get(.{ .value = .{ .items = &buf } });
        \\    return result.items[0].id;
        \\}
    ;
    try tests.checkSource(&s, head ++ "Item" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "Other" ++ tail, "start"));
}

test "a writable slice default borrows the global array rather than its current contents" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var buffer: [3]u8 = undefined;
        \\const Options = struct { buf: []u8 = &buffer };
        \\fn write(opts: Options) void { opts.buf[opts.buf.len - 1] = 42; }
        \\export fn start() u8 { write(.{}); return buffer[2]; }
    , "start", 42);
}

test "borrowed slice projections read the live descriptor even with a default" {
    const head =
        \\const U = union(enum) { a: u8, b: u8 };
        \\const R = struct { a: *const U, extra: []const u8 = &.{} };
        \\fn sum(rs: []R) u8 {
        \\    var result: u8 = 0;
        \\    for (rs) |*r| {
    ;
    const tail =
        \\        const p: [*]u8 = @constCast(r.extra.ptr);
        \\        result = result * 2 + p[r.extra.len - 1];
        \\    }
        \\    return result;
        \\}
        \\export fn main() u8 {
        \\    var a: U = .{ .a = 3 };
        \\    var rs = [2]R{
        \\        .{ .a = &a, .extra = "a\x0b" },
        \\        .{ .a = &a, .extra = "\x13" },
        \\    };
        \\    return sum(&rs);
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ tail, "main", 41);
    try tests.checkSource(&s, head ++ "var buf = [_]u8{ result + 3, result + 10 }; r.extra.ptr = &buf;" ++ tail, "main", 33);
}

test "loop captures replace records with pointers to iteration locals" {
    const head =
        \\const R = struct { a: ?*const u8, n: u8 };
        \\fn get(x: ?*const u8) u8 { return x.?.*; }
        \\fn save(r: *R, x: *const u8) void { r.a = x; }
        \\fn sum(rs: []R) u8 {
        \\    var result: u8 = 0;
        \\    for (rs) |*r| {
    ;
    const tail =
        \\        result = result * 2 + get(r.a) + r.n;
        \\    }
        \\    return result;
        \\}
        \\export fn main() u8 {
        \\    const a: u8 = 3;
        \\    const b: u8 = 7;
        \\    var rs = [_]R{ .{ .a = &a, .n = 1 }, .{ .a = &b, .n = 2 } };
        \\    return sum(&rs);
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ tail, "main", 17);
    const local = head ++ "const tmp: u8 = r.n; ";
    try tests.checkSource(&s, local ++ "r.a = &tmp;" ++ tail, "main", 8);
    try tests.checkSource(&s, local ++ "r.* = .{ .a = &tmp, .n = 1 };" ++ tail, "main", 7);
    try tests.checkSource(&s, local ++ "save(r, &tmp);" ++ tail, "main", 8);
}

test "a writable loop capture accepts a record with a fallible tagged field" {
    const head =
        \\const Value = union(enum) { number: u64, other: u8 };
        \\const Attr = struct { link: ?*const u8, id: u64, value: Value };
        \\fn parse(id: u64) error{Bad}!Value {
        \\    if (id == 0) return error.Bad;
        \\    return .{ .number = id + 1 };
        \\}
        \\fn fill(items: []
    ;
    const loop =
        \\Attr, ids: []const u64) error{Bad}!void {
        \\    for (items, ids) |*item, id| item.* = .{ .link = null, .id = id, .value = try parse(id) };
        \\}
        \\export fn start() u64 {
        \\    var items: [2]Attr = undefined;
        \\    const ids = [_]u64{ 7,
    ;
    const tail =
        \\    };
        \\    fill(&items, &ids) catch return 99;
        \\    return items[0].id + items[1].value.number;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ loop ++ "34" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ loop ++ "0" ++ tail, "start", 99);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ loop ++ "34" ++ tail, "start"));
}

test "writable loop captures update scalar fields and slice descriptors" {
    const head =
        \\const Item = struct { link: ?*const u8, count: usize, bytes: []const u8 };
        \\fn update(items: []
    ;
    const loop =
        \\Item, sizes: []const u32) void {
        \\    for (items, sizes) |*item, size| {
    ;
    const tail =
        \\    }
        \\}
        \\export fn start() usize {
        \\    const n: u8 = 7;
        \\    var items = [_]Item{
        \\        .{ .link = &n, .count = 1, .bytes = "a" },
        \\        .{ .link = &n, .count = 2, .bytes = "bc" },
        \\    };
        \\    var sizes = [_]u32{ 13, 29 };
        \\    update(&items, &sizes);
        \\    return items[0].count * 3 + items[1].count;
        \\}
    ;
    const store = "item.count = size;";
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ loop ++ store ++ tail, "start", 68);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ loop ++ store ++ tail, "start"));
    const replace = "_ = size; item.bytes = \"x\"; item.count = item.bytes.len + item.bytes[0];";
    try tests.checkSource(&s, head ++ loop ++ replace ++ tail, "start", 484);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ loop ++ replace ++ tail, "start"));
    try tests.checkCompileOnly(&s, head ++ loop ++ "var tmp = [_]u32{size}; item.count = @intFromPtr(tmp[0..].ptr);" ++ tail, "start");
}

test "record replacement can keep a caller view beside a stack pointer" {
    const out =
        \\const Out = struct { data: []u8, control: []u8 };
    ;
    const head = out ++
        \\const Header = extern struct { scratch: ?*anyopaque, control: ?*anyopaque, len: usize };
        \\fn replace(out: *Out, bytes: []u8, use: bool) void {
        \\    var tmp = [_]u8{ 3, 4 };
        \\    var h = Header{ .scratch = tmp[0..].ptr, .control = out.control.ptr, .len = 2 };
        \\    if (!use) h.control = null;
        \\    inspect(&h);
        \\    out.* = .{ .data = bytes[1..], .control = if (h.
    ;
    const caller =
        \\export fn start() u8 {
        \\    var a = [_]u8{ 6, 7, 8, 9 };
        \\    var b = [_]u8{ 10, 11, 12, 13, 14 };
        \\    var out = Out{ .data = &a, .control = &b };
        \\    replace(&out, &a, false);
        \\    if (out.data.len != 3 or out.data[0] != 7 or out.control.len != 5 or out.control[4] != 14) return 0;
        \\    replace(&out, &a, true);
        \\    if (out.control.len != 2) return 0;
        \\    return out.control[1];
        \\}
    ;
    const tail =
        \\) |ptr| @as([*]u8, @ptrCast(ptr))[0..h.len] else out.control };
        \\}
    ++ caller ++
        \\fn inspect(h: *Header) void {
    ;
    const read = "_ = h; }";
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "control" ++ tail ++ read, "start", 11);
    const shuffle = "const bytes: [*]u8 = @ptrCast(h); @memcpy(bytes[8..16], bytes[0..8]); }";
    gpa.free(try s.compile(head ++ "control" ++ tail ++ shuffle, "start"));
    gpa.free(try s.compile(head ++ "control" ++ tail ++ "h.* = .{ .scratch = null, .control = h.scratch, .len = 2 }; }", "start"));
    gpa.free(try s.compile(head ++ "scratch" ++ tail ++ read, "start"));

    const slices = out ++ caller ++
        \\fn replace(out: *Out, bytes: []u8, use: bool) void {
        \\    var tmp = [_]u8{ 3, 4 };
        \\    const pair = Out{ .data = &tmp, .control = out.control };
        \\    out.* = .{ .data = bytes[1..], .control = if (use) pair.
    ;
    const fallback = "[0..2] else out.control }; }";
    try tests.checkSource(&s, slices ++ "control" ++ fallback, "start", 11);
    gpa.free(try s.compile(slices ++ "data" ++ fallback, "start"));
}

test "error propagation preserves an independent caller pointer in a mixed record" {
    const head =
        \\const Out = struct { bytes: []u8 };
        \\const Header = extern struct { scratch: ?*anyopaque, data: ?*anyopaque };
        \\fn check(fail: bool) error{Stop}!void {
        \\    if (fail) return error.Stop;
        \\}
        \\fn replace(out: *Out, fail: bool) error{Stop}!void {
        \\    var tmp = [_]u8{ 3, 4 };
        \\    var h = Header{ .scratch = tmp[0..].ptr, .data = out.bytes.ptr };
        \\    try check(fail);
        \\    inspect(&h);
        \\    out.* = .{ .bytes = if (h.
    ;
    const tail =
        \\) |p| @as([*]u8, @ptrCast(p))[0..2] else out.bytes };
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 6, 17, 8 };
        \\    var out = Out{ .bytes = &a };
        \\    replace(&out, true) catch {};
        \\    if (out.bytes.len != 3) return 1;
        \\    replace(&out, false) catch return 2;
        \\    if (out.bytes.len != 2) return 3;
        \\    return out.bytes[1];
        \\}
        \\fn inspect(h: *Header) void {
    ;
    const read = "_ = h; }";
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "data" ++ tail ++ read, "start", 17);
    gpa.free(try s.compile(head ++ "scratch" ++ tail ++ read, "start"));
    const pos = comptime std.mem.find(u8, tail, "[*]u8").? + 3;
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "data" ++ tail[0..pos] ++ "align(8) " ++ tail[pos..] ++ read, "start"));
}

test "mixed header forwarding tracks syscall number and argument order edits" {
    const caller =
        \\const Out = struct { bytes: []u8 };
        \\const Header = extern struct {
        \\    scratch: ?*anyopaque, size: u32, vectors: usize, count: usize,
        \\    data: ?*anyopaque, len: usize, flags: u32,
        \\};
        \\fn replace(out: *Out) void {
        \\    var tmp = [_]u8{ 3, 4 };
        \\    var h = Header{ .scratch = tmp[0..].ptr, .size = 2, .vectors = 0, .count = 0,
        \\        .data = out.bytes.ptr, .len = 2, .flags = 0 };
        \\    _ = invoke(42, &h, 0);
        \\    out.* = .{ .bytes = if (h.data) |p| @as([*]u8, @ptrCast(p))[0..h.len] else out.bytes };
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 6, 17, 8 };
        \\    var out = Out{ .bytes = &a };
        \\    replace(&out);
        \\    return out.bytes[1];
        \\}
        \\fn invoke(fd: u32, h: *Header, flags: u32) usize {
    ;
    const forward = "return raw(47, fd, @intFromPtr(h), flags); }";
    const signature = "fn raw(n: usize, a: usize, b: usize, c: usize) usize {";
    const body =
        \\    return asm volatile ("syscall"
        \\        : [out] "={rax}" (-> u64),
        \\        : [nr] "{rax}" (n), [fd] "{rdi}" (a), [msg] "{rsi}" (b), [flags] "{rdx}" (c),
        \\        : .{ .rcx = true, .r11 = true, .memory = true });
        \\}
    ;
    const leaf = signature ++ body;
    // Compile only. Change each side of the forwarding edge independently.
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(caller ++ forward ++ leaf, "start");
    defer gpa.free(image);
    try tests.checkCompileOnly(&s, caller ++ "h.data = h.scratch; " ++ forward ++ leaf, "start");
    gpa.free(try s.compile(caller ++ "return raw(46, fd, @intFromPtr(h), flags); }" ++ leaf, "start"));
    gpa.free(try s.compile(caller ++ forward ++
        "fn raw(a: usize, n: usize, b: usize, c: usize) usize {" ++ body, "start"));
    const recovered = try s.compile(caller ++ forward ++ leaf, "start");
    defer gpa.free(recovered);
    try testing.expectEqualSlices(u8, image, recovered);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "Linux sends and futex waits pass stack addresses across helper edits" {
    const source =
        \\const Vec = extern struct { ptr: [*]u8, len: usize };
        \\const Header = extern struct { vec: [*]const Vec, count: usize };
        \\const Timeout = extern struct { sec: isize, nsec: isize };
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 3, 5 };
        \\    var vec: [1]Vec = undefined;
        \\    vec[0] = .{ .ptr = &bytes, .len = 2 };
        \\    var headers: [1]Header = undefined;
        \\    headers[0] = .{ .vec = &vec, .count = 1 };
        \\    var word: u32 = 0;
        \\    var ts = Timeout{ .sec = 1, .nsec = 0 };
        \\    _ = one(42, headers[0..].ptr, 0);
        \\    _ = many(42, headers[0..].ptr, 1, 0);
        \\    _ = wait(&word, 128, 0, &ts);
        \\    return bytes[0];
        \\}
        \\fn one(fd: u32, h: [*]const Header, flags: u32) usize {
        \\    return three(46, fd, @intFromPtr(h), flags);
        \\}
        \\fn many(fd: u32, h: [*]Header, count: u32, flags: u32) usize {
        \\    return four(307, fd, @intFromPtr(h), count, flags);
        \\}
        \\fn wait(p: *const anyopaque, op: u32, val: u32, ts: ?*const Timeout) usize {
        \\    return four(202, @intFromPtr(p), op, val, @intFromPtr(ts));
        \\}
        \\fn three(n: usize, a: usize, b: usize, c: usize) usize {
        \\    return asm volatile ("syscall"
        \\        : [out] "={rax}" (-> u64),
        \\        : [nr] "{rax}" (n), [a] "{rdi}" (a), [b] "{rsi}" (b), [c] "{rdx}" (c),
        \\        : .{ .rcx = true, .r11 = true, .memory = true });
        \\}
        \\fn four(n: usize, a: usize, b: usize, c: usize, d: usize) usize {
        \\    const rc = asm volatile ("syscall"
        \\        : [out] "={rax}" (-> u64),
        \\        : [nr] "{rax}" (n), [a] "{rdi}" (a), [b] "{rsi}" (b), [c] "{rdx}" (c), [d] "{r10}" (d),
        \\        : .{ .rcx = true, .r11 = true, .memory = true });
    ;
    const valid = source ++ "return rc; }";
    // Compile only. The edited helper returns its fourth argument on failure.
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(valid, "start");
    defer gpa.free(image);
    gpa.free(try s.compile(source ++ "return if (rc > 0xfffffffffffff000) d else rc; }", "start"));
    const recovered = try s.compile(valid, "start");
    defer gpa.free(recovered);
    try testing.expectEqualSlices(u8, image, recovered);
    try testing.expectEqual(3, s.committed.?.reused);
}

test "a loop consumer can save a local slice through an aligned context pointer" {
    const head =
        \\const Sink = struct { saved: []u8 };
        \\const Header = struct { context: *anyopaque, bytes: []u8 };
        \\export fn start() u8 {
        \\    var original = [_]u8{ 3, 5 };
        \\    var sink = Sink{ .saved = &original };
        \\    return run(&sink);
        \\}
        \\fn run(sink: *Sink) u8 {
        \\    var bytes = [_]u8{ 13, 27 };
        \\    var headers = [_]Header{.{ .context = sink, .bytes = &bytes }};
        \\    var i: usize = 0;
        \\    while (i < 2) : (i += 1) consume(headers[0..].ptr, i);
        \\    return bytes[0] + bytes[1];
        \\}
        \\fn consume(h: [*]Header, i: usize) void { leaf(h, i); }
        \\fn leaf(h: [*]Header, i: usize) void {
    ;
    const read = head ++ "h[0].bytes[i] += 1; }";
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, read, "start", 42);
    try tests.checkSource(&s, head ++
        \\    const out: *Sink = @ptrCast(@alignCast(h[0].context));
        \\    if (i == 1) out.saved = h[0].bytes;
        \\}
    , "start", 40);
    try testing.expectError(error.UnsupportedExpression, s.begin(head ++ "const out: *Sink = @ptrCast(h[0].context); out.saved[i] = 5; }", "start"));
    try testing.expectEqual(16, s.diagnostic.?.location.line);
    try tests.checkSource(&s, read, "start", 42);
}

test "whole record loop stores target the selected array" {
    const source =
        \\const Slot = struct { value: ?*const u8, id: u8 };
        \\fn run(n: usize) u8 {
        \\    var data = [_]u8{ 5, 9 };
        \\    var slots = [_]Slot{ .{ .value = null, .id = 0 }, .{ .value = null, .id = 0 } };
        \\    for (data[0..n], slots[0..n]) |*p, *slot| {
        \\        slot.* = .{ .value = p, .id = p.* + 2 };
        \\    }
        \\    data[0] = 11;
        \\    var total: u8 = 0;
        \\    for (slots[0..n]) |*slot| total = total * 2 + slot.value.?.* + slot.id;
        \\    return total;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "export fn main() u8 { return run(2); }", "main", 56);
    try tests.checkSource(&s, source ++ "export fn main() u8 { return run(1); }", "main", 18);
    try tests.checkSource(&s, source ++ "export fn main() u8 { return run(0); }", "main", 0);
    const selected =
        \\const Slot = struct { value: ?*const u8, id: u8 };
        \\fn leak(out: []Slot, choose_local: bool) void {
        \\    var local = [_]Slot{.{ .value = null, .id = 0 }};
        \\    var data: u8 = 5;
        \\    const slots: []Slot = if (choose_local) local[0..] else out;
        \\    for (slots) |*slot| slot.* = .{ .value = &data, .id = data };
        \\}
        \\export fn main() u8 {
        \\    var out = [_]Slot{.{ .value = null, .id = 0 }};
        \\    leak(&out, true);
        \\    return out[0].id;
        \\}
    ;
    try tests.checkSource(&s, selected, "main", 0);
}

test "indexed record initializers keep borrowed union addresses in the local array" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "inner.zig", .bytes = "pub const Inner = union(enum) { small: u8, big: u32 };" },
        .{ .path = "root.zig", .bytes =
        \\const Inner = @import("inner.zig").Inner;
        \\const Message = struct { address: *const Inner, n: usize };
        \\fn read(n: usize) usize {
        \\    var rows: [2]Inner = undefined;
        \\    rows[0] = .{ .small = 11 };
        \\    rows[1] = .{ .small = 7 };
        \\    var messages: [2]Message = undefined;
        \\    var i: usize = 0;
        \\    for (rows[0..n]) |*item| {
        \\        messages[i] = .{ .address = item, .n = i + 5 };
        \\        i += 1;
        \\    }
        \\    return messages[1].n;
        \\}
        \\export fn start() usize { return read(2); }
        },
    }, "start", 6);
}

test "indexed record initializers keep many pointer borrows through element copies" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const Message = struct { data: [*]const u8, n: usize };";
    const body =
        \\    var bytes = [_]u8{11, 7};
        \\    const data = bytes[0..n];
        \\    var messages: [2]Message = undefined;
        \\    var i: usize = 0;
        \\    while (i < n) : (i += 1) {
        \\        messages[i] = .{ .data = data.ptr, .n = i + 1 };
        \\    }
        \\    const copy = messages[index];
    ;
    const read = head ++ "fn read(n: usize, index: usize) usize {" ++ body ++
        \\    messages[index].n = 99;
        \\    bytes[1] = 13;
        \\    return copy.n + copy.data[1];
        \\}
    ;
    try tests.checkSource(&s, read ++ "export fn start() usize { return read(2, 1); }", "start", 15);
    try tests.checkSource(&s, read ++ "export fn start() usize { return read(2, 0); }", "start", 14);
    try tests.checkCompileOnly(&s, head ++ "fn leak(n: usize, index: usize) [*]const u8 {" ++ body ++
        \\    return copy.data;
        \\}
        \\export fn start() u8 { return leak(2, 0)[0]; }
    , "start");

    const put = head ++
        \\const Ops = struct { put: *const fn ([]Message, usize, []const u8) void = put };
        \\export fn start() u8 { const ops = Ops{}; _ = ops; return 0; }
        \\fn put(out: []Message, i: usize, bytes: []const u8) void {
    ;
    const store = "out[i] = .{ .data = view.ptr, .n = view.len }; }";
    try s.begin(put ++ "const view = bytes;" ++ store, "start");
    s.cancel();
    gpa.free(try s.compile(put ++ "var tmp = [_]u8{ 5, 9 }; const view = tmp[0..bytes.len];" ++ store, "start"));
}

test "indexed optional union assignment stores the active payload and presence" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Text = struct { value: []const u8 };
        \\const Doc = union(enum) { plain: []const u8, rich: Text };
        \\const Item = struct { id: u32, doc: ?Doc = null };
        \\fn fill(items:
    ;
    const body =
        \\, i: usize, name: []const u8) void {
        \\    items[i].doc = .{ .rich = .{ .value = name } };
        \\}
        \\export fn start() u8 {
        \\    var items = [_]Item{ .{ .id = 9 }, .{ .id = 7 } };
        \\    fill(&items,
    ;
    const tail =
        \\, "*");
        \\    if (items[0].doc != null or items[1].id != 7) return 1;
        \\    if (items[1].doc) |doc| switch (doc) {
        \\        .rich => |text| return text.value[0],
        \\        .plain => return 2,
        \\    };
        \\    return 3;
        \\}
    ;
    try tests.checkSource(&s, head ++ "[]Item" ++ body ++ "1" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "[]Item" ++ body ++ "2" ++ tail, "start", error.OutOfBounds);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "[]const Item" ++ body ++ "1" ++ tail, "start"));
}

test "borrowed element initialization clears optional record slices beside an enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Child = struct { id: u32 };
        \\const Kind = enum(u8) { first = 3, second = 11 };
        \\const Item = struct { label: []const u8, kind: ?Kind = null, edits: ?[]const Child = null };
        \\fn fill(items:
    ;
    const body =
        \\, i: usize, name: []const u8) void {
        \\    items[i] = .{ .label = name, .kind = .second };
        \\}
        \\export fn start() u8 {
        \\    const edits = [_]Child{.{ .id = 37 }};
        \\    var items = [_]Item{ .{ .label = "old", .kind = .first }, .{ .label = "a*b", .edits = &edits } };
        \\    fill(&items,
    ;
    const tail =
        \\, items[1].label[1..2]);
        \\    if (items[0].label.len != 3 or items[0].kind != .first) return 1;
        \\    if (items[1].kind != .second or items[1].edits != null or items[1].label.len != 1) return 2;
        \\    return items[1].label[0];
        \\}
    ;
    try tests.checkSource(&s, head ++ "[]Item" ++ body ++ "1" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "[]Item" ++ body ++ "2" ++ tail, "start", error.OutOfBounds);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "[]const Item" ++ body ++ "1" ++ tail, "start"));
}

test "indexed record initializers check slices inside nested records" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const View = struct { items: []u8 };
        \\const Cell = struct { view: View };
        \\export fn start() u8 {
        \\    var cells: [2]Cell = undefined;
        \\    var data = [_]u8{ 5, 37 };
        \\    put(&cells, &data);
        \\    return cells[0].view.items[0] + cells[1].view.items[0];
        \\}
        \\fn put(buf: []Cell, incoming: []u8) void {
    ;
    const body =
        \\    for (buf, 0..) |_, i| {
        \\        buf[i] = .{ .view = .{ .items = bytes[i..] } };
        \\    }
        \\}
    ;
    try tests.checkSource(&s, head ++ "const bytes = incoming;" ++ body, "start", 42);
    gpa.free(try s.compile(head ++ "var local = [_]u8{ 5, 37 }; const bytes = local[0..incoming.len];" ++ body, "start"));
}

test "whole initializers through array fields preserve packed state beside pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Entry = struct { data: [*]u8, state: packed struct(u8) { n: u6, flags: u2 } };
        \\const Table = struct { entries: [2]Entry };
        \\export fn start() u8 {
        \\    var t: Table = undefined;
        \\    put(&t, 0, 7);
        \\    put(&t, 1, 35);
        \\    return @as(u8, t.entries[0].state.n) + t.entries[1].state.n;
        \\}
    ;
    const put = head ++ "fn put(t: *Table, i: usize, n: u6) void {";
    const tail = ", .state = .{ .n = n, .flags = 2 } }; }";
    const clear = "t.entries[i] = .{ .data = undefined" ++ tail;
    try tests.checkSource(&s, put ++ clear, "start", 42);
    try tests.checkSource(&s, put ++ "var local = [_]u8{1}; t.entries[i] = .{ .data = local[0..].ptr" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "fn put(t: *const Table, i: usize, n: u6) void {" ++ clear, "start"));
}

test "record slice element aliases can replace a pointer without changing its old target" {
    const head =
        \\const Entry = struct { p: *u8, n: u8 };
        \\const Other = struct { p: *u8, n: u8 };
        \\fn edit(rows: []
    ;
    const indexed = "Entry, i: usize, replacement: *u8) void { set(&rows[i], replacement); }";
    const captured = "Entry, i: usize, replacement: *u8) void { for (rows, 0..) |*row, j| { if (i == j) set(row, replacement); } }";
    const setter = "fn set(row: *";
    const tail =
        \\, replacement: *u8) void {
        \\    row.p = replacement;
        \\    row.n += 3;
        \\    row.p.* += 7;
        \\}
        \\export fn start() u8 {
        \\    var a: u8 = 2;
        \\    var b: u8 = 11;
        \\    var rows = [_]Entry{ .{ .p = &a, .n = 4 }, .{ .p = &a, .n = 15 } };
        \\    edit(&rows, 1, &b);
        \\    if (rows[0].p != &a or rows[1].p != &b or rows[0].n != 4 or a != 2) return 1;
        \\    return rows[1].n + b;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ indexed, captured }) |edit| {
        try tests.checkSource(&s, head ++ edit ++ setter ++ "align(8) Entry" ++ tail, "start", 36);
        try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ edit ++ setter ++ "Entry" ++ tail, "start"));
        inline for (.{ "Other", "align(16) Entry" }) |ty|
            try testing.expectError(error.TypeMismatch, s.begin(head ++ edit ++ setter ++ ty ++ tail, "start"));
    }
}

test "borrowed record slices preserve pointer identity across whole element copies" {
    const head =
        \\const Info = struct { x: usize };
        \\const Entry = struct { pc: usize, info: *const Info };
        \\const Ops = struct {
        \\    get: *const fn ([]const Entry, usize) ?*const Entry = find,
        \\    put: *const fn (*const Entry, []Entry, usize) void = populate,
        \\};
        \\export fn start() u8 { const ops = Ops{}; _ = ops; return 0; }
        \\fn find(entries: []const Entry, pc: usize) ?*const Entry {
        \\    const entry = &entries[pc % entries.len];
        \\    return if (entry.pc == pc) entry else null;
        \\}
        \\fn populate(entry: *const Entry, entries: []Entry, i: usize) void {
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(head ++ "entries[i] = entry.*; }", "start");
    const put = s.state.building.units.get("root.zig:populate").?;
    const get = s.state.building.units.get("root.zig:find").?.state.ready;
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const out = try mem.alloc(32, 8);
    const src = try mem.alloc(16, 8);
    try mem.store(out, 8, 27);
    try mem.store(src, 8, 3);
    try mem.store(src + 8, 8, 104);
    var scratch: [128]u64 = undefined;
    _ = try put.state.ready.executeMemory(&.{ src, out, 2, 1 }, &.{}, &scratch, 128, &mem, &.{});
    try testing.expectEqual(27, try mem.load(out, 8));
    try testing.expectEqual(104, try mem.load(out + 24, 8));
    try testing.expectEqual(out + 16, try get.executeMemory(&.{ out, 2, 3 }, &.{}, &scratch, 128, &mem, &.{}));
    try testing.expectEqual(0, try get.executeMemory(&.{ out, 2, 5 }, &.{}, &scratch, 128, &mem, &.{}));
    try testing.expectError(error.OutOfBounds, put.state.ready.executeMemory(&.{ src, out, 2, 2 }, &.{}, &scratch, 128, &mem, &.{}));
    s.cancel();
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const view: []const Entry = entries; view[i] = entry.*; }", "start"));
}

test "a record slice field can point to an input element or a local" {
    const head =
        \\const Info = struct { x: usize };
        \\const Entry = struct { pc: usize, info: *Info };
        \\const Ops = struct { put: *const fn ([]Entry, []Info, usize) void = put };
        \\export fn start() u8 { const ops = Ops{}; _ = ops; return 0; }
        \\fn put(entries: []Entry, src: []Info, i: usize) void {
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(head ++ "entries[i].info = &src[i]; }", "start");
    const field = s.state.building.units.get("root.zig:put").?;
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const out = try mem.alloc(32, 8);
    const src = try mem.alloc(16, 8);
    try mem.store(out + 16, 8, 3);
    var scratch: [128]u64 = undefined;
    _ = try field.state.ready.executeMemory(&.{ out, 2, src, 2, 1 }, &.{}, &scratch, 128, &mem, &.{});
    try testing.expectEqual(3, try mem.load(out + 16, 8));
    try testing.expectEqual(src + 8, try mem.load(out + 24, 8));
    try testing.expectError(error.OutOfBounds, field.state.ready.executeMemory(&.{ out, 2, src, 1, 1 }, &.{}, &scratch, 128, &mem, &.{}));
    s.cancel();
    try s.begin(head ++ "entries[0] = .{ .info = entries[i].info, .pc = entries[i].pc + src.len }; }", "start");
    const copy = s.state.building.units.get("root.zig:put").?;
    _ = try copy.state.ready.executeMemory(&.{ out, 2, src, 2, 1 }, &.{}, &scratch, 128, &mem, &.{});
    try testing.expectEqual(5, try mem.load(out, 8));
    try testing.expectEqual(src + 8, try mem.load(out + 8, 8));
    try testing.expectError(error.OutOfBounds, copy.state.ready.executeMemory(&.{ out, 2, src, 2, 2 }, &.{}, &scratch, 128, &mem, &.{}));
    s.cancel();
    try s.begin(head ++ "entries[src.len - 1] = entries[i]; }", "start");
    const replace = s.state.building.units.get("root.zig:put").?;
    try mem.store(out + 8, 8, src);
    for (0..2) |i| {
        _ = try replace.state.ready.executeMemory(&.{ out, 2, src, 2, i }, &.{}, &scratch, 128, &mem, &.{});
        try testing.expectEqual(5, try mem.load(out + 16, 8));
        try testing.expectEqual(src, try mem.load(out + 24, 8));
    }
    s.cancel();
    try tests.checkCompileOnly(&s, head ++ "var tmp = [_]Info{.{ .x = src.len }}; const rows = [_]Entry{.{ .pc = 1, .info = &tmp[0] }}; entries[i] = rows[0]; }", "start");
    try tests.checkCompileOnly(&s, head ++ "var tmp = [_]Info{.{ .x = src.len }}; entries[i].info = &tmp[0]; }", "start");
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const view: []const Entry = entries; view[i].pc = src[i].x; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const view: []const Info = src; entries[i].info = &view[i]; }", "start"));
}

test "fallible field stores in a record slice preserve the destination on error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Peer = struct { x: u32 };
        \\const Row = struct { n: i64, peer: *Peer };
        \\fn read(comptime T: type, fail: bool) !T {
        \\    if (fail) return error.No;
        \\    return if (T == i32) -7 else 0x100000001;
        \\}
        \\fn fill(rows: []Row, narrow: bool, fail: bool) !void {
        \\    rows[1].n = if (narrow) try read(i32, fail) else try read(i64, fail);
        \\}
        \\export fn start() u8 {
        \\    var rows: [2]Row = undefined;
        \\    fill(&rows, true, false) catch return 1;
        \\    if (rows[1].n != -7) return 2;
        \\    fill(&rows, false, false) catch return 3;
        \\    if (fill(&rows, true, true)) return 4 else |err| if (err != error.No) return 5;
        \\    if (fill(&rows, false, true)) return 6 else |err| if (err != error.No) return 7;
        \\    return if (rows[1].n == 0x100000001) 42 else 8;
        \\}
    , "start", 42);
}

test "whole record element stores accept incoming and local slices" {
    const head =
        \\const Entry = struct { name: []const u8, inode: u64 };
        \\const Ops = struct { put: *const fn ([]Entry, usize, []const u8) void = put };
        \\export fn start() u8 { const ops = Ops{}; _ = ops; return 0; }
        \\fn put(out: []Entry, i: usize, bytes: []const u8) void {
    ;
    const store = "out[i] = .{ .name = bytes[1..], .inode = 73 }; }";
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(head ++ store, "start");
    const unit = s.state.building.units.get("root.zig:put").?;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const out = try mem.alloc(48, 8);
    try mem.store(out + 16, 8, 29);
    var scratch: [64]u64 = undefined;
    _ = try unit.state.ready.executeMemory(&.{ out, 2, 1, 101, 7 }, &.{}, &scratch, 32, &mem, &.{});
    try testing.expectEqual(29, try mem.load(out + 16, 8));
    try testing.expectEqual(102, try mem.load(out + 24, 8));
    try testing.expectEqual(6, try mem.load(out + 32, 8));
    try testing.expectEqual(73, try mem.load(out + 40, 8));
    s.cancel();
    const relay = "save(out, i, view); } fn save(out: []Entry, i: usize, bytes: []const u8) void {" ++ store;
    try s.begin(head ++ "const view = bytes[1..]; " ++ relay, "start");
    s.cancel();
    const local = "var tmp = [_]u8{ bytes[0], bytes[1], bytes[2] }; const view: []const u8 = tmp[1..]; ";
    gpa.free(try s.compile(head ++ local ++ "out[i] = .{ .name = view, .inode = 73 }; }", "start"));
    gpa.free(try s.compile(head ++ local ++ relay, "start"));
    const field = "out[i].name = bytes; }";
    try s.begin(head ++ field, "start");
    s.cancel();
    gpa.free(try s.compile(head ++ local ++ "save(out, i, view); } fn save(out: []Entry, i: usize, bytes: []const u8) void {" ++ field, "start"));
}

test "mutable record subslices can refer to input and local arrays" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const Column = struct { x: u32 };";
    try tests.checkSource(&s, head ++
        \\fn row(cols: []Column, first: usize, n: usize) []Column {
        \\    if (n == 0) return &.{};
        \\    return cols[first..][0..n];
        \\}
        \\export fn start() u32 {
        \\    var items = [_]Column{ .{ .x = 4 }, .{ .x = 11 }, .{ .x = 9 } };
        \\    const tail = row(&items, 1, 2);
        \\    tail[0].x += 7;
        \\    return items[1].x + @as(u32, @intCast(tail.len + row(&items, 9, 0).len));
        \\}
    , "start", 20);
    try tests.checkCompileOnly(&s, head ++
        \\fn row() []Column {
        \\    var items = [_]Column{ .{ .x = 4 }, .{ .x = 11 } };
        \\    return items[1..];
        \\}
        \\export fn start() usize { return row().len; }
    , "start");
}

test "a slice field forwards its qualified record element type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Vm = struct { pub const Column = struct { x: u8 }; };
        \\const Row = struct { cols: []Vm.Column };
        \\fn count(cols: []const Vm.Column) usize { return cols.len; }
        \\fn run(row: *const Row) usize { return count(row.cols); }
        \\export fn start() usize {
        \\    const Raw = extern struct { addr: usize, len: usize };
        \\    const raw = Raw{ .addr = 1, .len = 0 };
        \\    return run(@ptrCast(&raw));
        \\}
    , "start", 0);
}

test "a qualified record subslice uses its declared stride" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Vm = struct { pub const Column = struct { x: u32 }; };
        \\const Row = struct { cols: []Vm.Column };
        \\fn count(cols: []const Vm.Column) usize { return cols[0].x + cols.len; }
        \\fn run(row: *const Row) usize { return count(row.cols[1..]); }
        \\export fn start() usize {
        \\    var x = [_]u32{ 1, 2, 3 };
        \\    const Raw = extern struct { addr: usize, len: usize };
        \\    const raw = Raw{ .addr = @intFromPtr(&x), .len = 3 };
        \\    return run(@ptrCast(&raw));
        \\}
    , "start", 4);
}

test "a failed inline try exits the else arm of a slice expression" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(bad: bool) ![]const u8 {
        \\    if (bad) return error.Bad;
        \\    return "abc";
        \\}
        \\inline fn pick(first: bool, bad: bool) !usize {
        \\    const bytes = if (first) "a" else try read(bad);
        \\    return bytes.len;
        \\}
        \\fn call(first: bool, bad: bool) usize {
        \\    return pick(first, bad) catch 7;
        \\}
        \\export fn start() usize {
        \\    return call(true, true) * 100 + call(false, false) * 10 + call(false, true);
        \\}
    , "start", 137);
}

test "a failed inline try exits a labeled slice fallback before using its result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn step(bad: bool, n: *u32) !void {
        \\    n.* += 1;
        \\    if (bad) return error.Bad;
        \\}
        \\inline fn pick(first: bool, bad: bool, x: []const u8, y: []const u8, n: *u32) !u32 {
        \\    const bytes: []const u8 = out: {
        \\        if (first) { break :out x; }
        \\        try step(bad, n);
        \\        break :out y;
        \\    };
        \\    n.* += 10;
        \\    return bytes[0] + @as(u32, @intCast(bytes.len));
        \\}
        \\fn call(first: bool, bad: bool, n: *u32) u32 {
        \\    return pick(first, bad, "a", "xyz", n) catch 7;
        \\}
        \\export fn start() u32 {
        \\    var n: u32 = 0;
        \\    const a = call(true, true, &n);
        \\    const b = call(false, false, &n);
        \\    const c = call(false, true, &n);
        \\    return a * 10 + b + c + n;
        \\}
    , "start", 1132);
}

test "a braced break joins the slice address and length without running the fallback" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(first: bool, x: []const u8, y: []const u8, n: *u32) u32 {
        \\    const bytes: []const u8 = out: {
        \\        if (first) { break :out x; }
        \\        n.* += 1;
        \\        break :out y;
        \\    };
        \\    return bytes[0] + @as(u32, @intCast(bytes.len));
        \\}
        \\export fn start() u32 {
        \\    var n: u32 = 0;
        \\    const a = pick(true, "a", "xyz", &n);
        \\    const b = pick(false, "a", "xyz", &n);
        \\    return a * 10 + b + n;
        \\}
    , "start", 1104);
}

test "guarded slice break leaves the loop and skips the labeled fallback" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(bytes: []u8, first: usize) []u8 {
        \\    var i = first;
        \\    const selected = while (true) {
        \\        const n = if (false) 0 else out: {
        \\            const pos = i;
        \\            if (pos < bytes.len) {
        \\                break bytes[pos..];
        \\            }
        \\            break :out pos;
        \\        };
        \\        i = n - 3;
        \\    };
        \\    return selected;
        \\}
        \\export fn start() u8 {
        \\    var data = [_]u8{ 9, 12, 31, 5 };
        \\    const a = pick(&data, 5);
        \\    a[1] = 11;
        \\    return if (a.len == 2) a[0] + data[3] else 0;
        \\}
    , "start", 42);
    // The first break returns a view of tmp, so do not read it after the call.
    try tests.checkCompileOnly(&s,
        \\fn bad(bytes: []u8, i: usize) []u8 {
        \\    var tmp = [_]u8{ 4, 5 };
        \\    const selected = while (true) {
        \\        if (i < 2) break tmp[i..];
        \\        break bytes[i..];
        \\    };
        \\    return selected;
        \\}
        \\export fn start() u8 {
        \\    var data = [_]u8{ 1, 2, 3 };
        \\    return bad(&data, 1)[0];
        \\}
    , "start");
}

test "only the C pointer in a mixed extern record accepts null" {
    var s = Session.init(gpa);
    defer s.deinit();
    const pair = "const Pair = extern struct { c: [*c]const u8, many: [*]const u8 };";
    try tests.checkSource(&s, pair ++
        \\export fn start() u8 {
        \\    const p = Pair{ .c = null, .many = "az" };
        \\    if (p.c != null or @intFromPtr(p.many) == 0) return 0;
        \\    return p.many[1] - p.many[0];
        \\}
    , "start", 25);
    try testing.expectError(error.TypeMismatch, s.begin(pair ++
        \\export fn start() u8 {
        \\    const p = Pair{ .c = null, .many = null };
        \\    return p.many[0];
        \\}
    , "start"));
}

test "local extern array preserves many pointer fields and ABI stride" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const os = @import("os.zig");
        \\export fn start() u8 {
        \\    var v: [3]os.Entry = undefined;
        \\    v[0].base = "a";
        \\    v[0].len = 1;
        \\    const bytes: []const u8 = "xyz";
        \\    v[2] = .{ .base = bytes.ptr, .len = bytes.len };
        \\    if (@intFromPtr(&v[2]) - @intFromPtr(&v[0]) != 32) return 1;
        \\    if (@intFromPtr(&v[2].len) - @intFromPtr(&v[2]) != 8) return 2;
        \\    if (v[0].len != 1 or v[2].len != 3) return 3;
        \\    return v[2].base[1] - v[0].base[0];
        \\}
        },
        .{ .path = "os.zig", .bytes = "pub const Entry = extern struct { base: [*]const u8, len: usize };" },
    }, "start", 24);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const Entry = extern struct { base: [*]u8, len: usize };
        \\export fn start() u8 {
        \\    var v: [2]Entry = undefined;
        \\    v[1].base = "immutable";
        \\    return 0;
        \\}
    , "start"));
}

test "specialized headers lay out many pointers and slices of a captured struct" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\start_index: u32,
        \\end: u32,
        \\fn Map(comptime K: type) type {
        \\    return struct {
        \\        const Header = struct { keys: [*]K, values: []const K, capacity: u32 };
        \\        fn layout(_: *@This()) usize {
        \\            return @alignOf(Header) + @sizeOf(Header);
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var m: Map(@This()) = .{};
        \\    return @intCast(m.layout());
        \\}
    , "start", 40);
}

test "many pointer results preserve a captured record's stride and writability" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\first: u32,
        \\last: u32,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        items: [*]T,
        \\        fn edit(self: @This()) [*]T { return self.items; }
        \\        fn view(self: @This()) [*]const T { return self.items; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var rows = [_]@This(){ .{ .first = 1, .last = 2 }, .{ .first = 5, .last = 42 } };
        \\    const table: Table(@This()) = .{ .items = &rows };
        \\    table.
    ;
    const tail =
        \\()[1].last += 7;
        \\    return @intCast(table.view()[1].last);
        \\}
    ;
    try tests.checkSource(&s, source ++ "edit" ++ tail, "start", 49);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "view" ++ tail, "start"));
}

test "extern headers keep named many pointers one word wide" {
    var s = Session.init(gpa);
    defer s.deinit();
    const header =
        \\const Address = extern struct { family: u16 };
        \\const Entry = extern struct { base: [*]const u8, len: usize };
        \\const Header = extern struct {
        \\    name: ?*Address, namelen: u32, iov: [*]Entry, iovlen: usize,
        \\    control: ?*anyopaque, controllen: usize, flags: u32,
        \\};
    ;
    const body =
        \\, control: []u8) u8 {
        \\    var msg: Header = .{
        \\        .name = null, .namelen = 0, .iov = dest.ptr, .iovlen = dest.len,
        \\        .control = control.ptr, .controllen = @intCast(control.len), .flags = 2,
        \\    };
        \\    if (@intFromPtr(&msg.flags) - @intFromPtr(&msg) != 48) return 2;
        \\    msg.flags += 1;
        \\    if (msg.iovlen != 2 or msg.controllen != 5) return 1;
        \\    return @intCast(msg.iov[1].len + msg.flags);
        \\}
        \\export fn start() u8 {
        \\    var v: [2]Entry = undefined;
        \\    v[1].len = 39;
        \\    var buf: [5]u8 = undefined;
        \\    return read(&v, &buf);
        \\}
    ;
    try tests.checkSource(&s, header ++ "fn read(dest: []Entry" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(header ++ "fn read(dest: []const Entry" ++ body, "start"));
    try tests.checkCompileOnly(&s, header ++
        \\fn leak() Header {
        \\    var v: [2]Entry = undefined;
        \\    return .{ .name = null, .namelen = 0, .iov = &v, .iovlen = 2, .control = null, .controllen = 0, .flags = 1 };
        \\}
        \\export fn start() u8 { const h = leak(); return @intCast(h.flags); }
    , "start");
}

test "extern header borrows a union field and a single record as a one-element array" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const os = @import("os.zig");
        \\const Storage = extern union { any: os.Address, bytes: [16]u8 };
        \\export fn start() u8 {
        \\    var storage: Storage = undefined;
        \\    var entry: os.Entry = .{ .size = 16 };
        \\    const msg: os.Header = .{ .name = &storage.any, .iov =
    ;
    const tail =
        \\    };
        \\    const addr = msg.name.?;
        \\    addr.family = 26;
        \\    return @intCast(storage.any.family + msg.iov[0].size);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ " (&entry)[0..1]" ++ tail },
        .{ .path = "os.zig", .bytes =
        \\pub const Address = extern struct { family: u16 };
        \\pub const Entry = extern struct { size: usize };
        \\pub const Header = extern struct { name: ?*Address, iov: [*]Entry };
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ " (&entry)[0..2]" ++ tail;
    try testing.expectError(error.IndexOutOfBounds, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ " entry[0..1]" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "an optional sentinel many pointer takes one extern field word" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Info = extern struct { name: ?[*:0]const u8, count: usize };
        \\fn read(info: *const Info) usize { return info.count; }
        \\export fn start() usize {
        \\    var info: Info = undefined;
        \\    info.count = 42;
        \\    if (@offsetOf(Info, "count") != @sizeOf(usize)) return 1;
        \\    return read(&info);
        \\}
    , "start", 42);
}

test "an extern optional many pointer distinguishes null from its byte payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Info = extern struct { name: ?[*:0]const u8 };
        \\fn read(info: *const Info) usize {
        \\    const name = info.name orelse return 13;
        \\    return name[1];
        \\}
        \\export fn start() usize {
        \\    var bytes = [3]u8{ 7, 29, 0 };
        \\    var word: usize = 0;
        \\    const p: *const Info = @ptrFromInt(@intFromPtr(&word));
        \\    const missing = read(p);
        \\    word = @intFromPtr(&bytes);
        \\    return missing + read(p);
        \\}
    , "start", 42);
}

test "an extern many pointer walks qualified records at their declared stride" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Types = struct { pub const Row = extern struct { pad: usize, n: usize }; };
        \\const Info = extern struct { rows: [*]const Types.Row, count: usize };
        \\fn read(info: *const Info) usize {
        \\    var total: usize = 0;
        \\    for (info.rows[0..info.count]) |row| total += row.n;
        \\    return total;
        \\}
        \\export fn start() usize {
        \\    var words = [4]usize{ 3, 13, 5, 29 };
        \\    var header = [2]usize{ @intFromPtr(&words), 2 };
        \\    const info: *const Info = @ptrFromInt(@intFromPtr(&header));
        \\    return read(info);
        \\}
    , "start", 42);
}

test "undefined slice reads diagnose the first required value" {
    var s = Session.init(gpa);
    defer s.deinit();
    const illegal = "use of undefined value here causes illegal behavior";
    inline for (.{
        .{ "comptime { var a: []u8 = undefined;", "_ = a[0..0];", 6, "slice of undefined" },
        .{ "comptime { const a: []u8 = undefined;", "_ = a[0..undefined];", 10, illegal },
        .{ "comptime { const a: []u8 = undefined;", "_ = a[undefined..undefined];", 7, illegal },
        .{ "comptime { var a: []u8 = undefined;", "a[0] = 2;", 2, illegal },
        .{ "comptime { var a: [*c]u8 = null;", "_ = a[0..0];", 6, "slice of null pointer" },
        .{ "comptime { const a: [*c]u8 = null;", "_ = a[undefined..0];", 6, "slice of null pointer" },
        .{ "comptime { const a: [*]u8 = undefined;", "_ = a[3..4];", 6, "non-zero length slice of undefined pointer" },
        .{ "export fn f() void {", "    const n = @as([*]i32, undefined)[3]; _ = n;", 37, illegal },
        .{ "comptime { const a: [*]u16 = undefined;", "_ = a[0];", 6, illegal },
        .{ "comptime { const a: *u8 = undefined;", "_ = a.*;", 6, "cannot dereference undefined value" },
        .{ "export fn f() void { comptime var a: []const u16 = &.{ 1, 2 }; a.len = undefined;", "_ = &a.*;", 7, "cannot dereference slice with undefined length" },
        .{ "export fn f() void { comptime var a: []const u8 = \"abc\"; a.len = undefined;", "@compileError(a);", 15, "use of slice with undefined length here causes illegal behavior" },
    }) |case| {
        _ = try s.request("obj.zig", null);
        if (s.supply(case[0] ++ "\n" ++ case[1] ++ " }")) |_| return error.TestUnexpectedResult else |err| if (err == error.OutOfMemory) return err;
        const d = s.diagnostic orelse return error.TestUnexpectedResult;
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings(case[3], d.reason.lowering);
        try testing.expectEqual(2, d.location.line);
        try testing.expectEqual(case[2], d.location.column);
    }
    try tests.checkSource(&s, "export fn start() u8 { comptime var a: []const u8 = \"abc\"; a.len = undefined; return a.ptr[1]; }", "start", 'b');
    try tests.checkSource(&s, "export fn start() usize { comptime var a: []const u16 = &.{ 1, 2 }; a.len = undefined; a.len = 2; return a.*.len; }", "start", 2);
}

test "empty ranges on undefined many pointers need no address" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const empty = @as([*]align(8) const u16, undefined)[6..6];
        \\    if (@TypeOf(empty) != *align(4) const [0]u16) return 1;
        \\    return empty.len;
        \\}
    , "start", 0);
    try testing.expectError(error.Uninitialized, s.begin("export fn start() usize { return @as([*]u16, undefined)[6..7].len; }", "start"));
}

test "returned record pointers from an undefined empty range" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Item = struct { name: []const u8 };
        \\fn items() []*Item { return @as([*]*Item, undefined)[3..
    ;
    const suffix =
        \\]; }
        \\export fn start() u8 {
        \\    var result: u8 = 7;
        \\    for (items()) |item| result += item.name[0];
        \\    return result;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "3" ++ suffix, "start", 7);
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "4" ++ suffix, "start"));
}

test "returned record pointers resolve the enclosing namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const Item = struct { name: []const u8 };
        \\        const List = struct {
        \\            fn items(self: *List) []*Item {
        \\                _ = self;
        \\                return @as([*]*Item, undefined)[0..0];
        \\            }
        \\        };
        \\        fn run() u8 {
        \\            var list: List = undefined;
        \\            for (list.items()) |item| return item.name[0];
        \\            return 42;
        \\        }
        \\    };
        \\    return S.run();
        \\}
    , "start", 42);
}

test "returned record pointers load each pointee in order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { name: []const u8, links: [2]*@This() };
        \\fn items(node: *Node) []*Node { return node.links[0..]; }
        \\export fn start() u8 {
        \\    var a: Node = undefined;
        \\    var b: Node = undefined;
        \\    a = Node{ .name = "A", .links = .{ &b, &a } };
        \\    b = Node{ .name = "C", .links = .{ &a, &b } };
        \\    var result: u8 = 0;
        \\    for (items(&a)) |item| result = result * 2 + item.name[0];
        \\    return result;
        \\}
    , "start", 199);
}

test "returning a mutable slice of record pointers requires writable slots" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const Node = struct { links: [2]*@This() }; ";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++
        \\fn items(node: *const Node) []*Node { return node.links[0..]; }
        \\export fn start() usize {
        \\    var a: Node = undefined;
        \\    a = Node{ .links = .{ &a, &a } };
        \\    return items(&a).len;
        \\}
    , "start"));
    try tests.checkCompileOnly(&s, prefix ++
        \\fn items() []*Node {
        \\    var a: Node = undefined;
        \\    a = Node{ .links = .{ &a, &a } };
        \\    return a.links[0..];
        \\}
        \\export fn start() usize { return items().len; }
    , "start");
}

test "root pointer slices scale integer addresses and retain remaining length" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const tail = span[3..];
        \\export fn start() u8 {
        \\    if (span.len != 8 or tail.len != 5) return 1;
        \\    return @intCast(@intFromPtr(tail) - 4096);
        \\}
    ;
    try tests.checkSource(&s, source ++ "const span = @as([*]u16, @ptrFromInt(4096))[2..10];", "start", 10);
    try tests.checkSource(&s, source ++ "const span = @as([*]u16, @ptrFromInt(4100))[2..10];", "start", 14);
    try testing.expectError(error.OutOfRange, s.begin(source ++ "const span = @as([*]u16, @ptrFromInt(4097))[2..10];", "start"));
    try testing.expectError(error.IndexOutOfBounds, s.begin("const span = @as([*]u16, @ptrFromInt(4096))[2..4]; const tail = span[3..]; export fn start() usize { return tail.len; }", "start"));
}

test "single pointer ranges borrow at most one element" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn start() u8 { var n: u8 = 5; var ptr = &n; ";
    try tests.checkSource(&s, prefix ++ "const a = ptr[0..1]; a[0] += 4; if (ptr[1..1].len != 0) return 1; return n; }", "start", 9);
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "return ptr[0..2][0]; }", "start"));
    try testing.expectEqualStrings("expected '1', found '2'", s.diagnostic.?.notes[0].message);
    const alias = "const n: u8 = 42; const p = &n; export fn start() u8 { ";
    try testing.expectError(error.IndexOutOfBounds, s.begin(alias ++ "_ = p[1..2]; return 0; }", "start"));
    try testing.expectEqualStrings("expected '0', found '1'", s.diagnostic.?.notes[0].message);
    try tests.checkSource(&s, alias ++ "_ = p[0..0]; _ = p[1..1]; return p[0..1][0]; }", "start", 42);
}

test "invalid slices blame the operation, requested sentinel or child sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn start() u8 { ";
    const tail = "; return 0; }";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "_ = 123[0..]" ++ tail, "start"));
    try testing.expectEqualStrings("slice of non-array type 'comptime_int'", s.diagnostic.?.reason.lowering);
    const many = prefix ++ "const p: [*:0]const u8 = \"ab\"; _ = p[1.. :";
    try testing.expectError(error.TypeMismatch, s.begin(many ++ "2]" ++ tail, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqual(many.len, d.span.main);
    try testing.expectEqualStrings("expected sentinel '0', found '2'", d.notes[0].message);
    try testing.expectEqualStrings("use @ptrCast to cast pointer sentinel", d.notes[1].message);
    try tests.checkSource(&s, many ++ "0]" ++ tail, "start", 0);
    const record = "const S = struct {}; const stop: S = .{}; " ++ prefix ++ "_ = ";
    inline for (.{ "[0:stop]S", "[:stop]S", "[*:stop]S", "@Pointer(.many, .{}, S, stop)" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(record ++ ty ++ tail, "start"));
        try testing.expectEqual(record.len + std.mem.find(u8, ty, "stop").?, s.diagnostic.?.span.main);
        try testing.expectEqualStrings("struct declared here", s.diagnostic.?.notes[0].message);
    }
}

test "a single pointer to a record with a qualified field lends the caller's element" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Api = struct { const Handle = u32; };
        \\const Item = struct { id: u8, handle: Api.Handle };
        \\export fn start() u8 {
        \\    var item: Item = undefined;
        \\    item.id = 37;
        \\    const items = one(&item);
        \\    if (items.len != 1) return 0;
        \\    item.id = 41;
        \\    return items[0].id;
        \\}
    ;
    const one = head ++ "fn one(p: *const Item) []const Item { return ";
    try tests.checkSource(&s, one ++ "p[0..1]; }", "start", 41);
    try testing.expectError(error.IndexOutOfBounds, s.begin(one ++ "p[0..2]; }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(one ++ "p[0..p.id]; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "fn one(p: *const Item) []Item { return p[0..1]; }", "start"));
}

test "an addressed record parameter lends one read-only element" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Item = struct { id: u8, active: bool };
        \\export fn start() u8 { return one(.{ .id = 37, .active = true }); }
        \\fn one(item: Item) u8 { return read(
    ;
    const tail =
        \\); }
        \\fn read(items: []const Item) u8 {
        \\    if (items.len != 1 or !items[0].active) return 0;
        \\    return items[0].id;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "(&item)[0..1]" ++ tail, "start", 37);
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "(&item)[0..2]" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "item[0..1]" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "(&item)[0..1]); } fn read(items: []Item) u8 { return items[0].id; }", "start"));
}

test "open sentinel slice has a fixed extent only during comptime execution" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn assert(ok: bool) void { if (!ok) unreachable; }
        \\fn check() u8 {
        \\    var a = [3:0]u8{ 9, 7, 5 };
        \\    var view: [:0]u8 = &a;
        \\    comptime assert(@TypeOf(view[0..1]) == *[1]u8);
        \\    if (@inComptime()) {
        \\        comptime if (@TypeOf(view[1..]) != *[2:0]u8) unreachable;
        \\    } else {
        \\        comptime if (@TypeOf(view[1..]) != [:0]u8) unreachable;
        \\    }
        \\    return view[1];
        \\}
        \\export fn start() u8 { return check() + (comptime check()); }
    , "start", 14);
}

test "pointer array peers weaken access without copying pointees or sharing slots" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var x: u8 = 4;
        \\    var y: u8 = 9;
        \\    const a = [_]*u8{ &x, &y };
        \\    const b = [_]*const u8{ &y, &x };
        \\    if (@TypeOf(a, b) != [2]*const u8 or @TypeOf(b, a) != [2]*const u8) return 1;
        \\    if (@TypeOf(a[0], b[0]) != *const u8 or @sizeOf(@TypeOf(a)) != 16) return 2;
        \\    var c: @TypeOf(b, a) = a;
        \\    c[0] = c[1];
        \\    a[1].* += 3;
        \\    return a[0].* + c[0].* + b[0].*;
        \\}
    , "main", 28);
    const prefix = "export fn main() u8 { var x: u8 = 3; const a = [1]*const u8{&x}; ";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "a[0].* = 9; return x; }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const b: [1]*u8 = a; return b[0].*; }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "var y: u16 = 5; const b = [1]*u16{&y}; return @sizeOf(@TypeOf(a,b)); }", "main"));
    try tests.checkCompileOnly(&s,
        \\fn leak() *u8 { var x: u8 = 3; const a = [_]*u8{&x}; return a[0]; }
        \\export fn main() u8 { return leak().*; }
    , "main");
}

test "runtime pointer array peers select independent slots and keep aliases" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn choose(t: bool) u8 {
        \\    var x: u8 = 3;
        \\    var y: u8 = 7;
        \\    const a = [2]*u8{ &x, &y };
        \\    const b = [2]*const u8{ &y, &x };
        \\    var c = if (t) a else b;
        \\    const d = if (t) b else a;
        \\    if (@TypeOf(c) != [2]*const u8 or @TypeOf(d) != @TypeOf(a, b)) return 0;
        \\    c[0] = c[1];
        \\    x += 1;
        \\
    ;
    const end = "} export fn start() u8 { return choose(true) + choose(false) * 2; }";
    try tests.checkSource(&s, source ++ "return c[0].* * 10 + d[1].* + a[0].*;" ++ end, "start", 180);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "d[0].* = 0; return c[0].*;" ++ end, "start"));
}

test "mutable array and tuple peers snapshot the selected array" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(t: bool) i32 {
        \\    const a = [3]i32{1, 2, 3};
        \\    const b = .{4, 5, 6};
        \\    var x = if (t) a else b;
        \\    var y = if (t) b else a;
        \\    x[0] += 10;
        \\    y[1] += 20;
        \\    return x[0] + y[1] * 2 + a[0] + a[1];
        \\}
        \\export fn start() i32 { return choose(true) + choose(false) * 2; }
    , "start", 186);
}

test "generic array peers pass addresses by value and preserve pointee access" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn same(a: anytype, b: @TypeOf(a)) bool { return a == b; }
        \\fn read(comptime T: type, a: T, b: T) u8 {
        \\    const info = @typeInfo(@TypeOf(a)).array;
        \\    if (info.child != *const u8 or info.len != 2) return 0;
        \\    if (!same(a[0], b[0]) or same(a[0], b[1])) return 1;
    ;
    const suffix =
        \\    return a[0].* * 2 + b[1].*;
        \\}
        \\fn pair(a: anytype, b: anytype) u8 { return read(@TypeOf(a, b), a, b); }
        \\export fn start() u8 {
        \\    var x: u8 = 9;
        \\    var y: u8 = 24;
        \\    var a = [_]*u8{ &x, &y };
        \\    _ = &a;
        \\    const b = [_]*const u8{ &x, &y };
        \\    return pair(a, b);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "a[0].* = 2;" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn set(a: anytype, b: @TypeOf(a)) void { b.* = a.*; }
        \\export fn start() u8 {
        \\    var x: u8 = 3;
        \\    const a = [_]*u8{&x};
        \\    const b = [_]*const u8{&x};
        \\    set(a[0], b[0]);
        \\    return x;
        \\}
    , "start"));
}

test "indexed pointer branches keep the selected address and the weaker permission" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(flag: bool) u8 {
        \\    var x: u8 = 5;
        \\    var y: u8 = 8;
        \\    const a = [_]*u8{&x};
        \\    const b = [_]*const u8{&y};
        \\    const p = if (flag) a[0] else b[0];
        \\    if (@TypeOf(p) != *const u8) return 0;
        \\    return p.*;
        \\}
        \\export fn main() u8 { return choose(true) * 10 + choose(false); }
    , "main", 58);
}

test "a global accepts literal and stack pointer tables" {
    var s = Session.init(gpa);
    defer s.deinit();
    const global = "var table: [*]const [*]const u8 = undefined; ";
    const source = global ++
        \\fn set() void { const a = [_][*]const u8{ "ab", "xyz" }; table = &a; }
        \\export fn main() u8 { set(); return table[1][2] - table[0][0] + table[1][3]; }
    ;
    try tests.checkSource(&s, source, "main", 25);
    // Loading the table and storing it in the global are the only code
    // references. Its entries must not add instructions to the setter.
    try testing.expectEqual(2, s.committed.?.units.get("root.zig:set").?.relocations.len);
    try tests.checkSource(&s, source, "main", 25);
    try testing.expectEqual(2, s.committed.?.reused);
    try tests.checkSource(&s, global ++
        \\fn set() void { const a = [_][*]const u8{ "", "a\x00*" }; table = &a; }
        \\export fn main() u8 { set(); return table[1][2] - table[0][0] + table[1][3]; }
    , "main", 42);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, global ++
        \\export fn main() u8 {
        \\    var a: [1][*]const u8 = undefined;
        \\    a[0] = "local";
        \\    table = &a;
        \\    return 0;
        \\}
    , "main", 0);
}

test "tuple elements widen once in order before the sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn next(n: *u8) u8 { n.* += 1; return n.*; }
        \\export fn main() u8 {
        \\    var n: u8 = 199;
        \\    const t = .{ next(&n), 513, next(&n) };
        \\    const a: [3:0x1234]u16 = t;
        \\    if (n != 201 or a.len != 3) return 1;
        \\    if (a[0] != 200 or a[1] != 513 or a[2] != 201) return 2;
        \\    if (a[3] != 0x1234) return 3;
        \\    return 0;
        \\}
    , "main", 0);
}

test "array conversion checks unread elements, length and sentinel independently" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn main() u8 { const t = ";
    const suffix = "; return a[0]; }";
    inline for (.{
        .{ ".{1, 256}; const a: [2:7]u8 = t", error.OutOfRange },
        .{ ".{1, true}; const a: [2:7]u8 = t", error.TypeMismatch },
        .{ ".{1, 2}; const a: [3:7]u8 = t", error.ArrayLengthMismatch },
        .{ ".{1, 2}; const a: [2:256]u8 = t", error.OutOfRange },
        .{ "[2:8]u8{1, 2}; const a: [2:7]u8 = t", error.TypeMismatch },
    }) |case| try testing.expectError(case[1], s.compile(prefix ++ case[0] ++ suffix, "main"));
    try testing.expectError(error.OutOfRange, s.compile(
        \\export fn main() u16 {
        \\    const S = struct {
        \\        const v: @Vector(2, u8) = .{ 1, 256 };
        \\        var a: [2:7]u16 = v;
        \\    };
        \\    return S.a[0];
        \\}
    , "main"));
}

test "referenced array exposes both sentinel bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var c: u16 = 300; _ = &c;
        \\    const f = &[_:0x1234]u16{c};
        \\    const g = @as(*const [4]u8, @ptrCast(f));
        \\    if (g[0] != 44 or g[1] != 1) return 1;
        \\    if (g[2] != 52 or g[3] != 18) return 2;
        \\    return 0;
        \\}
    , "main", 0);
}

test "static tuple and vector initializers append the destination sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "", ": @Vector(3, u8)" }) |ty| {
        try tests.checkSource(&s, "export fn main() u8 { const S = struct { const a" ++ ty ++ " = .{ 2, 7, 241 };" ++
            \\    var b: [3:91]u8 = a;
            \\};
            \\if (S.b[0] != 2 or S.b[1] != 7 or S.b[2] != 241) return 1;
            \\return S.b[3]; }
        , "main", 91);
    }
}

test "tuple reference supplies each result type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    const T = struct { u64, *const u32 };
        \\    const v: *const T = &.{ @intCast(12345), @ptrFromInt(0x1000) };
        \\    if (v[0] != 12345 or @intFromPtr(v[1]) != 0x1000) return 1;
        \\    return 0;
        \\}
    , "main", 0);
}

test "references pass result types to fields and optional slice elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(n: u32) u8 {
        \\    const S = struct { a: u8, b: u16 };
        \\    const p: *const *const *const S = &&&.{ .b = @intCast(n), .a = @truncate(n) };
        \\    const x: ?*const u16 = &@intCast(n);
        \\    const y: ?[]const u8 = &.{ @intCast(123), @truncate(n) };
        \\    if (p.*.*.b != x.?.* or p.*.*.a != y.?[1] or y.?.len != 2) return 1;
        \\    return y.?[0] ^ p.*.*.a;
        \\}
        \\export fn main() u8 { return check(0xabcd); }
    , "main", 0xb6);
}

test "field casts through opaque pointers preserve the referenced bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    const S = struct { a: u8, ptr: *const anyopaque };
        \\    const s: *const S = &.{ .ptr = @ptrCast("abc"), .a = @truncate(0x1234) };
        \\    const bytes: *const [3]u8 = @ptrCast(s.ptr);
        \\    return bytes[2] ^ s.a;
        \\}
    , "main", 0x57);
}

test "references forward optional and error union result types into initializers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(n: u32) u16 {
        \\    const E = error{Bad};
        \\    const T = *const ?E!struct { a: ?*const E!?u16 };
        \\    var p: T = &.{ .a = &@truncate(n) };
        \\    _ = &p;
        \\    const v = p.*.? catch unreachable;
        \\    return (v.a.?.* catch unreachable).?;
        \\}
        \\export fn main() u16 { return check(0x12345); }
    , "main", 0x2345);
}

test "null sentinel follows present zero in optional slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(v: [:null]const ?u8) u8 {
        \\    if (v.len != 2 or v[0] != 0 or v[2] != null) return 1;
        \\    return v[1].?;
        \\}
        \\export fn main() u8 {
        \\    var n: u8 = 42; _ = &n;
        \\    if (read(&[_:null]?u8{0, n}) != 42) return 2;
        \\    return read(&.{0, n});
        \\}
    , "main", 42);
    try testing.expectError(error.TypeMismatch, s.compile(
        \\fn read(v: [:null]const ?u8) u8 { return v[0].?; }
        \\export fn main() u8 { return read(&[_:0]?u8{42}); }
    , "main"));
}

test "array in anonymous record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    const x = .{ .foo = [2]u16{ @intCast(10), @intCast(20) } };
        \\    if (x.foo.len != 2 or x.foo[0] != 10) return 1;
        \\    return @intCast(x.foo[1]);
        \\}
    , "main", 20);
}

fn run(s: *Session, source: [:0]const u8, expected: std.process.Child.Term) !void {
    const image = try s.compile(source, "main");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, expected);
}

test "a zero stride slice needs no backing storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn view(n: usize) []u0 {
        \\    const p: [*]u0 = if (@sizeOf(u0) == 0) undefined else unreachable;
        \\    return p[0..n];
        \\}
        \\fn count(xs: anytype) usize {
        \\    const bytes: []u8 = @ptrCast(xs);
        \\    if (bytes.len != 0) return 1;
        \\    return xs.len;
        \\}
        \\export fn start() usize { return count(view(13)); }
    , "start", 13);
}

test "zero stride slices preserve void through reflected returns and anytype" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn View(comptime T: type) type {
        \\    return @Pointer(.slice, .{ .@"const" = true }, T, null);
        \\}
        \\fn empty(comptime T: type) View(T) { return &[0]T{}; }
        \\fn count(xs: anytype) usize {
        \\    if (@typeInfo(@TypeOf(xs)).pointer.child != void) return 1;
        \\    const bytes: []const u8 = @ptrCast(xs);
        \\    if (bytes.len != 0) return 2;
        \\    return xs.len;
        \\}
        \\export fn start() usize {
        \\    var items: [13]void = undefined;
        \\    const xs: []void = &items;
        \\    if (count(empty(void)) != 0) return 3;
        \\    return count(xs);
        \\}
    , "start", 13);
}

test "a pointer capture over void elements preserves the iteration count" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn sum(xs: []const void) usize {
        \\    var n: usize = 0;
        \\    for (xs, 0..) |*item, i| {
        \\        if (item.* == {}) n += i + 1;
        \\    }
        \\    return n;
        \\}
        \\export fn start() usize {
        \\    const items: [5]void = undefined;
        \\    return sum(&items) + sum(&.{});
        \\}
    , "start", 15);
}

test "zero stride aligned slice copies can change length without changing storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn view(comptime T: type, bytes: [*]align(8) u8, n: usize) []align(8) T {
        \\    const p: [*]align(8) T = @ptrCast(bytes);
        \\    return p[0..n];
        \\}
        \\fn resize(xs: anytype, n: usize) ?[]align(8) void {
        \\    var copy = xs;
        \\    copy.len = n;
        \\    return copy;
        \\}
        \\export fn start() usize {
        \\    const xs = view(void, @ptrFromInt(16), 13);
        \\    const ys = resize(xs, 29) orelse return 1;
        \\    if (xs.len != 13 or @intFromPtr(ys.ptr) != 16) return 2;
        \\    const bytes: []align(8) u8 = @ptrCast(ys);
        \\    if (bytes.len != 0) return 3;
        \\    return ys.len;
        \\}
    , "start", 29);
}

test "zero stride preserves element count, index and value effects, and pointer identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn index(n: *u8) usize { n.* += 1; return 2; }
        \\fn zero(n: *u8) u0 { n.* += 10; return 0; }
        \\export fn main() u8 {
        \\    var n: u8 = 0;
        \\    var a: [4]u0 = undefined;
        \\    a[index(&n)] = zero(&n);
        \\    const view: []u0 = &a;
        \\    const many: [*]const u0 = view.ptr;
        \\    if (&many[index(&n)] != &view[1]) return 1;
        \\    for (view[1..]) |*p| { p.* = zero(&n); }
        \\    if (@sizeOf(@TypeOf(a)) != 0 or view.len != 4) return 2;
        \\    if (view[index(&n)] != 0) return 3;
        \\    return n;
        \\}
    , "main", 43);
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var a: [4]void = undefined;
        \\    a[0] = {};
        \\    a[1] = a[2];
        \\    const p = &a[0];
        \\    p.* = a[1];
        \\    if (p != &a[3]) return 2;
        \\    const b = [_]u16{ 12, 34 };
        \\    if (&b[0] == &b[1]) return 1;
        \\    return a.len + @sizeOf(@TypeOf(a)) + @sizeOf(@TypeOf(b));
        \\}
    , "main", 8);
}

test "zero stride does not bypass bounds or checked stores" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn f(i: usize, x: u8) u8 { var a: [2]u0 = undefined; a[i] = @intCast(x); return 7; } export fn main() u8 { return f(";
    try run(&s, prefix ++ "1, 0); }", .{ .exited = 7 });
    try run(&s, prefix ++ "2, 0); }", .{ .signal = .ILL });
    try run(&s, prefix ++ "1, 1); }", .{ .signal = .ILL });
    const read = "fn f(a: []const u0, i: usize) u8 { return a[i]; } export fn main() u8 { return f(&.{0, 0}, ";
    try run(&s, read ++ "1); }", .{ .exited = 0 });
    try run(&s, read ++ "2); }", .{ .signal = .ILL });
    inline for (.{ "u0", "u16" }) |ty| {
        try testing.expectError(error.IndexOutOfBounds, s.begin("export fn main() u8 { var a: [0]" ++ ty ++ " = undefined; a[0] = 0; return 0; }", "main"));
    }
}

test "references to explicitly cast arrays coerce to slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(a: []const u8) u8 { return if (a.len == 0) 1 else a[0]; }
        \\export fn start() u8 { return read(&@as([0]u8, .{})) + read(&@as([1]u8, .{41})); }
    , "start", 42);
}

test "anonymous array references take the element and sentinel from the result location" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "[:999]const u16", "[*:999]const u16", "*const [2:999]u16" }) |ty| {
        try tests.checkSource(&s, "fn read(n: u32) u16 { const a: " ++ ty ++
            \\ = &.{ @intCast(n), @truncate(n + 65537) };
            \\    if (a[2] != 999) return 1;
            \\    return a[0] * 10 + a[1];
            \\}
            \\export fn main() u16 { return read(3); }
        , "main", 34);
    }
}

test "array pointer aliases supply the anonymous reference result type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(x: u32, y: u64) u16 {
        \\    const T = *const [2:999]u16;
        \\    const a: T = &.{ @intCast(x), @truncate(y) };
        \\    return a[0] + a[1] + a[2];
        \\}
        \\export fn main() u16 { return check(513, 65992); }
    , "main", 1968);
    const prefix = "export fn main() u16 { const T = ";
    const suffix = "; const a: T = &.{1, 2}; return a[0]; }";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "*[2:999]u16" ++ suffix, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "*const [3]u16" ++ suffix, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "*const [2:999]u16; const a: T = &[2:7]u16{1, 2}; return a[0]; }", "main"));
}

test "an empty tuple and an array pointer peer to a const slice in either order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(flag: bool) u32 {
        \\    var a = [3]u32{31, 9, 2};
        \\    const x = if (flag) &a else &.{};
        \\    const y = if (flag) &.{} else &a;
        \\    if (@TypeOf(x) != []const u32 or @TypeOf(y) != []const u32) return 99;
        \\    if (x.len + y.len != 3) return 98;
        \\    if (x.len != 0) return x[1];
        \\    return y[0];
        \\}
        \\export fn start() u32 {
        \\    var a: [3]u32 align(16) = .{1, 2, 3};
        \\    var b: [0]u32 = .{};
        \\    var c: [3:0]u32 = .{1, 2, 3};
        \\    if (@TypeOf(&a, &.{}) != []align(1) const u32) return 1;
        \\    if (@TypeOf(&.{}, &b) != []const u32) return 2;
        \\    if (@TypeOf(&c, &.{}) != []const u32) return 3;
        \\    return pick(true) * 10 + pick(false);
        \\}
    , "start", 121);
}

test "empty references without an array result location point to an empty tuple" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn T(x: anytype) type { return @TypeOf(x); }
        \\export fn main() u8 {
        \\    const ptr: *const anyopaque = &.{};
        \\    const casted: *const @TypeOf(.{}) = @ptrCast(@alignCast(ptr));
        \\    const loaded = casted.*;
        \\    if (@TypeOf(loaded) != @TypeOf(.{})) return 1;
        \\    if (T(&.{}) != @TypeOf(&.{})) return 2;
        \\    const empty = &.{};
        \\    if (@TypeOf(empty) != *const @TypeOf(.{})) return 3;
        \\    const view: [:true]const bool = empty;
        \\    comptime { if (!view[0]) unreachable; }
        \\    return @intCast(view.len);
        \\}
    , "main", 0);
}

test "empty arrays keep a readable sentinel at zero in both address spaces" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "const end = 17;", "const end = 23;", "const end = 23;" }, .{ 17, 23, 23 }, .{ 0, 1, 2 }) |decl, expected, reused| {
        const source = decl ++
            \\fn read() u8 {
            \\    const a: [:end]const u8 = &.{};
            \\    const b: [*:end]const u8 = a;
            \\    comptime { if (a.len != 0 or a.ptr != b or a[0] != b[0]) unreachable; }
            \\    return b[0];
            \\}
            \\export fn main() u8 { return read(); }
        ;
        try tests.checkSource(&s, source, "main", expected);
        try testing.expectEqual(reused, s.committed.?.reused);
        try run(&s, source, .{ .exited = expected });
    }
}

test "type queries discard their addresses before comptime reads through offset views" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    const a: [:7]const u8 = &.{5, 6};
        \\    const b = a[1..];
        \\    comptime {
        \\        if (@TypeOf(a[1]) != u8 or a[2] != 7) unreachable;
        \\        if (b[0] != 6 or b[1] != 7) unreachable;
        \\    }
        \\    const p: [*:7]const u8 = a;
        \\    return p[2.. :7][0];
        \\}
    , "main", 7);
}

test "comptime array arms resolve constructors from the slice parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    const items =
        \\const Item = struct {
        \\    n: u8,
        \\    fn make(n: u8) Item { return .{ .n = n }; }
        \\};
        \\fn read(xs: []const Item) u8 { return xs[1].n; }
        \\
    ;
    try tests.checkSource(&s, items ++
        \\fn pick(b: bool) u8 {
        \\    return read(if (b) comptime &.{ .make(1), .make(13) } else comptime &.{ .make(2), .make(29) });
        \\}
        \\export fn start() u8 { return pick(false) - pick(true); }
    , "start", 16);
    try testing.expectError(error.RuntimeArgument, s.begin(items ++
        \\fn pick(n: u8) u8 { return read(comptime &.{ .make(1), .make(n) }); }
        \\export fn start() u8 { return pick(13); }
    , "start"));
}

test "anonymous array references give constant and runtime casts their element type" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "[]const u16", "[*]const u16", "*const [2]u16", "[:999]const u16", "[*:999]const u16", "*const [2:999]u16" }) |ty| {
        try tests.checkSource(&s, "fn check(x: u32, y: u64) u8 { const a: " ++ ty ++
            \\ = &.{ @intCast(x), @truncate(y) };
            \\    if (a[0] != 513 or a[1] != 456) return 1;
            \\    return 42;
            \\}
            \\export fn main() u8 { return check(513, 65992); }
        , "main", 42);
    }
    try tests.checkSource(&s,
        \\export fn main() u16 {
        \\    const a: [:999]const u16 = comptime &.{ @intCast(65535), @truncate(@as(u64, 0x100000007)) };
        \\    if (a.len != 2 or a[0] != 65535 or a[1] != 7) return 0;
        \\    return a[a.len];
        \\}
    , "main", 999);
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\fn read(n: u32) u16 {
        \\    const a: *const [1]u16 = comptime &.{ @truncate(n) };
        \\    return a[0];
        \\}
        \\export fn main() u16 { return read(1); }
    , "main"));
    inline for (.{ "[]const u16", "[*]const u16", "*const [2]u16" }) |ty| {
        try tests.checkSource(&s, "fn get() " ++ ty ++
            \\ { return &.{ @intCast(513), @truncate(@as(u32, 65992)) }; }
            \\export fn main() u8 {
            \\    const a = get();
            \\    if (a[0] != 513 or a[1] != 456) return 1;
            \\    return 42;
            \\}
        , "main", 42);
    }
    try testing.expectError(error.OutOfRange, s.begin(
        \\export fn main() u16 { const a: []const u16 = &.{ @intCast(65992) }; return a[0]; }
    , "main"));
    try tests.checkCompileOnly(&s,
        \\fn get(n: u32) []const u16 { return &.{ @intCast(513), @truncate(n) }; }
        \\export fn main() u16 { return get(65992)[1]; }
    , "main");
}

test "sentinel views of a returned literal share an address" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn get() [:0]const u8 { return &.{ 4, 5 }; }
        \\export fn main() u8 {
        \\    const a = get();
        \\    const b: [*:0]const u8 = a;
        \\    if (a.len != 2 or @intFromPtr(a.ptr) != @intFromPtr(b)) return 1;
        \\    return a[0] + b[1] + b[a.len];
        \\}
    ;
    try tests.checkSource(&s, source, "main", 9);
    try run(&s, source, .{ .exited = 9 });
    try tests.checkSource(&s,
        \\fn get() [*:0]const u8 { return &.{3}; }
        \\fn empty() *const [0]u8 { return &.{}; }
        \\export fn main() u8 {
        \\    const b: [*:0]const u8 = get();
        \\    if (empty().len != 0) return 1;
        \\    return b[0] + b[1];
        \\}
    , "main", 3);
    try tests.checkCompileOnly(&s,
        \\fn get(n: u8) [:0]const u8 { return &.{ n }; }
        \\export fn main() u8 { return get(4)[0]; }
    , "main");
}

test "array reference coercions check length, mutability and the exact sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{
        "*const [2:4]u8 = &.{3}",
        "*const [1:4]u8 = &.{}",
        "*[0]u8 = &.{}",
        "[:0]u8 = &.{}",
        "[*:4]u8 = &.{1}",
        "[:7]const u8 = &[_:8]u8{3}",
        "[*:7]const u8 = &[_]u8{3}",
        "[*:7]const u8 = @as([*:8]const u8, &.{3})",
        "[*c]const u8 = &.{}",
        "[*:0]const u8 = @as([*:7]const u8, &.{3})[1.. :0]",
    }) |init| {
        try testing.expectError(error.TypeMismatch, s.begin("export fn main() u8 { const a: " ++ init ++ "; _ = a; return 0; }", "main"));
    }
}

test "nested scalar arrays preserve the selected float address across a call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pair(p: *const f32) u8 {
        \\    const a = @as([*]const f32, @ptrCast(p));
        \\    if (a[0] != 6.5 or a[1] != -3.25) return 0;
        \\    return 42;
        \\}
        \\fn read(i: usize) u8 {
        \\    const a = [_][3]f32{ .{ 1, 2, 3 }, .{ 4, 6.5, -3.25 } };
        \\    return pair(&a[i][1]);
        \\}
        \\export fn main() u8 { return read(1); }
    , "main", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn write(p: *f32) void { p.* = 4; }
        \\export fn main() u8 {
        \\    const a = [_][2]f32{.{ 1, 2 }};
        \\    write(&a[0][1]);
        \\    return 0;
        \\}
    , "main"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn read(p: *const f32) u8 { return @intFromFloat(p.*); }
        \\export fn main() u8 {
        \\    var a align(1) = [_][1][2]f32{.{.{ 1, 2 }}};
        \\    a[0][0][1] = 3;
        \\    return read(&a[0][0][1]);
        \\}
    , "main"));
}

test "nested scalar arrays check each dimension and copy planes by value" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn read(i: usize) u8 {
        \\    var a = [_][2][3]u8{
        \\        .{ .{ 1, 2, 3 }, .{ 4, 5, 6 } },
        \\        .{ .{ 7, 8, 9 }, .{ 10, 11, 12 } },
        \\    };
        \\    const plane = a[i];
        \\    a[i][0][2] = 30;
    ;
    const suffix = "; } export fn main() u8 { return read(1); }";
    try tests.checkSource(&s, prefix ++ "return plane[0][2] + a[i][0][2] + a[0][1][1]" ++ suffix, "main", 44);
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "return plane[0][2] + a[0][2][0]" ++ suffix, "main"));
    try tests.checkSource(&s, prefix ++ "return plane[0][2] + a[0][i + 1][0]" ++ suffix, "main", error.OutOfBounds);
    try tests.checkSource(&s, prefix ++ "return plane[1][0] + a[0][i][2]" ++ suffix, "main", 16);
    try testing.expectError(error.ArrayLengthMismatch, s.begin(
        \\export fn main() u8 {
        \\    const a = [_][2][3]u8{.{.{ 1, 2, 3 }}};
        \\    return a[0][0][0];
        \\}
    , "main"));
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    const a = [_][1][1][1]u8{.{.{.{9}}}};
        \\    return a[0][0][0][0];
        \\}
    , "main", 9);
}

test "deep array bitcasts pack logical lanes across the word boundary" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn pack(a: [2][1][2][5]u4) u80 { return @bitCast(a); }
        \\export fn main() u8 {
        \\    const a: [2][1][2][5]u4 = .{
        \\        .{.{ .{ 0, 1, 2, 3, 4 }, .{ 5, 6, 7, 8, 9 } }},
        \\        .{.{ .{ 10, 11, 12, 13, 14 }, .{ 15, 3, 1, 7, 9 } }},
        \\    };
    ;
    try tests.checkSource(&s, prefix ++
        \\    if (pack(a) != 0x9713_fedc_ba98_7654_3210) return 3;
        \\    if (comptime pack(a) != 0x9713_fedc_ba98_7654_3210) return 2;
        \\    return a[1][0][1][2];
        \\}
    , "main", 1);
    try testing.expectError(error.InvalidBitCast, s.begin(prefix ++ "return @truncate(@as(u81, @bitCast(a))); }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(
        "fn other(a: [2][2][1][5]u4) u8 { return a[0][0][0][0]; }" ++ prefix ++ "return other(a); }",
        "main",
    ));
}

test "aligned many pointer to slices advances by descriptor size" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn address(args: anytype) usize { return @intFromPtr(args[0].ptr); }
        \\export fn start() usize {
        \\    var i: usize = 2;
        \\    _ = &i;
        \\    const p = @as([*]align(1) const []const u8, @ptrFromInt(17));
        \\    return address(.{p[i..i]});
        \\}
    , "start", 49);
}

test "a tagged array field supplies an indexed slice argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Data = union(enum) { one: []const u8, many: [2][]const u8 };
        \\const Row = struct { data: Data, index: usize };
        \\fn read(bytes: []const u8) usize { return bytes[0] + bytes.len; }
        \\fn pick(row: *Row) usize { return read(row.data.many[row.index]); }
        \\export fn start() usize {
        \\    var row = Row{ .data = .{ .many = .{ "!", "abcd" } }, .index = 0 };
        \\    const a = pick(&row);
        \\    row.index = 1;
        \\    return 2 * a + pick(&row);
        \\}
    , "start", 169);
}

test "a switch captures an array of slices from a record parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Data = union(enum) { one: []const u8, many: [2][]const u8 };
        \\const Row = struct { data: Data, index: usize };
        \\fn read(out: *u8, bytes: []const u8) !void {
        \\    if (bytes.len == 0) return error.Empty;
        \\    out.* += bytes[0];
        \\}
        \\fn pick(out: *u8, row: Row) !void {
        \\    switch (row.data) {
        \\        .one => |s| try read(out, s),
        \\        .many => |a| try read(out, a[row.index]),
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var out: u8 = 0;
        \\    pick(&out, .{ .data = .{ .one = "!" }, .index = 0 }) catch return 1;
        \\    pick(&out, .{ .data = .{ .many = .{ "", "\t" } }, .index = 1 }) catch return 2;
        \\    return out;
        \\}
    , "start", 42);
}

test "nested slice arrays load each descriptor at runtime and comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(a: []const []const []const u16) u16 {
        \\    return a[1][1][0] + a[0][0][1];
        \\}
        \\fn read(n: u16) u16 {
        \\    const a = [_][]const []const u16{
        \\        &[_][]const u16{&[_]u16{1, 7}},
        \\        &[_][]const u16{&[_]u16{2}, &[_]u16{n}},
        \\    };
        \\    return pick(&a);
        \\}
        \\export fn main() u16 { return read(19) + comptime read(10); }
    , "main", 43);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn flat(a: []const []const u16) u16 { return a[0][0]; }
        \\export fn main() u16 {
        \\    const a = [_][]const []const u16{&[_][]const u16{&[_]u16{1}}};
        \\    return flat(&a);
        \\}
    , "main"));
    try tests.checkCompileOnly(&s,
        \\fn leak(n: u16) []const u16 {
        \\    const a = [_][]const []const u16{&[_][]const u16{&[_]u16{n}}};
        \\    return a[0][0];
        \\}
        \\export fn main() u16 { return leak(9)[0]; }
    , "main");
}

test "constant integer rows preserve both sides of an edited boundary" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const table: [2][3]u64 = .{ .{ 0xfedcba9876543210, 2, ";
    const suffix =
        \\, 13, 31 } };
        \\fn get(i: usize) [3]u64 { return table[i]; }
        \\export fn start() u8 {
        \\    const a = get(0);
        \\    const b = get(1);
        \\    if (a[0] != 0xfedcba9876543210 or a[1] != 2 or a[2] != 0x8000000000000001) return 1;
        \\    if (b[0] != 0x1234567890abcdef or b[1] != 13 or b[2] != 31) return 2;
        \\    return 0;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "0x8000000000000001 }, [3]u64{ 0x1234567890abcdef" ++ suffix, "start", 0);
    try tests.checkSource(&s, prefix ++ "0x8000000000000002 }, [3]u64{ 0x1234567890abcdef" ++ suffix, "start", 1);
    try tests.checkSource(&s, prefix ++ "0x8000000000000001 }, [3]u64{ 0x1234567890abcdee" ++ suffix, "start", 2);
    try testing.expectError(error.ArrayLengthMismatch, s.begin(prefix ++ "}, .{ 1" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "3 }, [3]i64{ 1" ++ suffix, "start"));
}

test "nested slice arrays in constant storage relocate strings after edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const a = [_][]const []const u8{ &.{"a"}, &.{ "bc",
    ;
    const suffix =
        \\} };
        \\fn read() usize { return a[1].len + a[1][1].len + a[1][1][1]; }
        \\export fn main() usize {
        \\    const folded = comptime read();
        \\    return if (read() == folded) folded else 0;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "\"xyz\"" ++ suffix, "main", 126);
    try tests.checkSource(&s, prefix ++ "\"12\"" ++ suffix, "main", 54);
    try tests.checkSource(&s, prefix ++ "\"12\", \"extra\"" ++ suffix, "main", 55);
    try tests.checkSource(&s,
        \\export fn main() usize {
        \\    const S = struct { const a = [_][]const []const u8{ &.{}, &.{"ab", "c"} }; };
        \\    return S.a[0].len + S.a[1].len + S.a[1][0][1];
        \\}
    , "main", 100);
}

test "static rows preserve full-width cells and each axis across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn get(i: usize) [2]u64 { return data[i]; }
        \\export fn main() u8 {
        \\    const x = get(1);
        \\    if (x[0] != 0xffffffffffffffff or x[1] != 0x8102030405060708) return 0;
        \\    return @intCast(get(0)[1] * 10 + get(2)[0]);
        \\}
        \\const data: [3][2]u64 = .{ [2]u64{ 1, 2 }, .{ 0xffffffffffffffff, 0x8102030405060708 },
    ;
    try tests.checkSource(&s, source ++ ".{ 9, 10 } };", "main", 29);
    try tests.checkSource(&s, source ++ ".{ 4, 10 } };", "main", 24);
    try testing.expectError(error.ArrayLengthMismatch, s.begin(source ++ ".{ 4 } };", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "[2]u32{ 4, 10 } };", "main"));
    try tests.checkSource(&s,
        \\const cube: [2][3][2]i16 = .{
        \\    .{ .{ 1, 2 }, .{ 3, 4 }, .{ 5, 6 } },
        \\    [3][2]i16{ .{ 7, 8 }, .{ -32768, 10 }, .{ 11, 12 } },
        \\};
        \\fn read(i: usize, j: usize) i16 { return cube[i][j][0]; }
        \\export fn main() i16 { return if (read(1, 1) == -32768) read(0, 2) else 0; }
    , "main", 5);
}

test "a receiver retains array field alignment when assigning a slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct {
        \\    buffer: []align(8) u8,
        \\    bytes: [8]u8 align(8),
        \\    fn update(it: *R) void {
        \\        it.buffer = &it.bytes;
        \\        it.buffer[2] = 42;
        \\    }
        \\};
        \\export fn main() u8 {
        \\    var r: R = undefined;
        \\    r.update();
        \\    return r.bytes[2];
        \\}
    , "main", 42);
}

test "local record arrays resolve fields of the enclosing file type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Parent = @This();
        \\id: u32,
        \\fn read(comptime T: type, items: []const T) u32 {
        \\    return items[1].parent.id + items[1].tag;
        \\}
        \\export fn main() u32 {
        \\    const Item = struct {
        \\        parent: Parent,
        \\        tag: u8,
        \\        fn update(n: u32, items: []@This()) void {
        \\            for (items) |*item| item.parent.id += n;
        \\        }
        \\    };
        \\    var items: [2]Item = undefined;
        \\    items[1] = .{ .parent = .{ .id = 34 }, .tag = 3 };
        \\    Item.update(5, items[1..]);
        \\    return read(Item, &items);
        \\}
    , "main", 42);
}

test "local records take nested array rows by value" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "", "extern " }) |layout| {
        try tests.checkSource(&s, "export fn main() u16 { const R = " ++ layout ++
            \\struct { a: [2][3]u16 };
            \\    var rows = [_][3]u16{ .{ 1, 2, 3 }, [3]u16{ 4, 5, 6 } };
            \\    const r = R{ .a = rows };
            \\    rows[1][2] = 9;
            \\    return r.a[0][1] * 10 + r.a[1][2];
            \\}
        , "main", 26);
    }
    try tests.checkSource(&s,
        \\fn read() u8 {
        \\    var row = [2]u8{ 5, 7 };
        \\    var rows: [3][2]u8 = @splat(row);
        \\    row[0] = 1;
        \\    rows[0][1] = 2;
        \\    return rows[1][0] * 10 + rows[2][1];
        \\}
        \\export fn main() u8 { return read() + comptime read(); }
    , "main", 114);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn main() u8 {
        \\    const rows = [_][2]u8{ [3]u8{ 1, 2, 3 } };
        \\    return rows[0][0];
        \\}
    , "main"));
}

test "record swaps through overlapping views preserve equal-key order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { key: u8, id: u16 };
        \\export fn main() u8 {
        \\    var rows = [_]Row{ .{ .key = 2, .id = 513 }, .{ .key = 1, .id = 7 }, .{ .key = 1, .id = 31 } };
        \\    const tail = rows[1..];
        \\    var i: usize = 0;
        \\    while (i < tail.len) : (i += 1) {
        \\        var j = i + 1;
        \\        while (j > 0 and rows[j].key < rows[j - 1].key) : (j -= 1) {
        \\            const old = tail[j - 1];
        \\            rows[j] = rows[j - 1];
        \\            rows[j - 1] = old;
        \\        }
        \\    }
        \\    tail[1] = rows[2];
        \\    if (rows[0].id != 7 or rows[1].id != 31 or rows[2].id != 513) return 1;
        \\    if (rows[0].key != 1 or rows[1].key != 1 or rows[2].key != 2) return 2;
        \\    return 0;
        \\}
    , "main", 0);
}

test "a for pointer capture can clear lengths without replacing the borrowed slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn clear(rows: [][]const u8) usize {
        \\    for (rows) |*row| row.len = 0;
        \\    return rows[0].len + rows[1].len;
        \\}
        \\export fn start() usize {
        \\    var rows = [_][]const u8{ "xy", "hello", "abc", "q" };
        \\    const saved = rows[1];
        \\    const sum = clear(rows[1..3]);
        \\    return sum + rows[0].len * 10 + rows[3].len + saved.len;
        \\}
    , "start", 26);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn clear(rows: []const []const u8) void {
        \\    for (rows) |*row| row.len = 0;
        \\}
        \\export fn start() usize {
        \\    const rows = [_][]const u8{ "xy", "hello" };
        \\    clear(&rows);
        \\    return rows[0].len;
        \\}
    , "start"));
    try tests.checkCompileOnly(&s,
        \\fn publish(rows: [][]const u8) void {
        \\    var local = [_]u8{ 1, 2, 3 };
        \\    for (rows) |*row| row.* = &local;
        \\}
        \\export fn start() usize {
        \\    var rows = [_][]const u8{ "xy", "hello" };
        \\    publish(&rows);
        \\    return rows[0].len;
        \\}
    , "start");
}

test "dynamic slice selection and swaps preserve the captured descriptor" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn exchange(rows: [][]const u8, i: usize, j: usize) usize {
        \\    const selected = if (i < j) rows[i] else rows[j];
        \\    const old = rows[i];
        \\    rows[i] = rows[j];
        \\    rows[j] = old;
        \\    var score = selected.len * 256 + selected[0];
        \\    for (rows, rows) |word, peer| {
        \\        score = score * 1024 + word.len * 256 + peer[0];
        \\    }
        \\    return score;
        \\}
        \\export fn probe(i: usize, j: usize) usize {
        \\    var rows = [_][]const u8{ "q", "abc", "XY" };
        \\    return exchange(&rows, i, j);
        \\}
        \\export fn main() usize { return probe(2, 0); }
    , "main");
    var frames: [2]ir.Frame = undefined;
    var scratch: [256]u64 = undefined;
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    for (0..4) |i| for (0..4) |j| {
        var invocation = mem;
        const result = graph.execute(&.{ i, j }, &frames, &scratch, .{ .blocks = 64 }, &invocation);
        const words = [_][]const u8{ "q", "abc", "XY" };
        if (i >= words.len or j >= words.len) {
            try testing.expectError(error.OutOfBounds, result);
            continue;
        }
        const first = words[@min(i, j)];
        var expected = first.len * 256 + first[0];
        for (0..words.len) |k| {
            const word = words[if (k == i) j else if (k == j) i else k];
            expected = expected * 1024 + word.len * 256 + word[0];
        }
        try testing.expectEqual(expected, try result);
    };
}

test "a writable many pointer can replace a descriptor without writable bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const Table = struct { keys: [*]";
    const suffix =
        \\[]const u8 };
        \\fn pick(rows: [*][]const u8, i: usize) u8 {
        \\    const t = Table{ .keys = rows };
        \\    t.keys[1] = "12Y";
        \\    const key = t.keys[i];
        \\    if (key.len != 3) return 1;
        \\    return key[2];
        \\}
        \\export fn start() u8 {
        \\    var rows = [_][]const u8{ "A", "bc", "qq" };
        \\    return pick(&rows, 1);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ suffix, "start", 'Y');
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "const " ++ suffix, "start"));
}

test "generic descriptor pointers share storage but loads capture both words" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn exchange(comptime T: type, a: *T, b: *T) usize {
        \\    const saved = a.*;
        \\    a.* = b.*;
        \\    b.* = "test";
        \\    const observed = a.*;
        \\    const seen = b.*;
        \\    b.* = saved;
        \\    return observed.len * 256 + seen[0];
        \\}
        \\export fn probe(i: usize, j: usize) usize {
        \\    var rows = [_][]const u8{ "q", "abc", "XY" };
        \\    var score = exchange([]const u8, &rows[i], &rows[j]);
        \\    for (rows) |word| score = score * 1024 + word.len * 256 + word[0];
        \\    return score;
        \\}
        \\export fn main() usize { return probe(1, 2); }
    , "main");
    var frames: [2]ir.Frame = undefined;
    var scratch: [256]u64 = undefined;
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    for (0..4) |i| for (0..4) |j| {
        var invocation = mem;
        const result = graph.execute(&.{ i, j }, &frames, &scratch, .{ .blocks = 64 }, &invocation);
        const words = [_][]const u8{ "q", "abc", "XY" };
        if (i >= words.len or j >= words.len) {
            try testing.expectError(error.OutOfBounds, result);
            continue;
        }
        const observed = if (i == j) "test" else words[j];
        var expected = observed.len * 256 + 't';
        for (0..words.len) |k| {
            const word = words[if (k == i) j else if (k == j) i else k];
            expected = expected * 1024 + word.len * 256 + word[0];
        }
        try testing.expectEqual(expected, try result);
    };
}

test "aligned byte views cover one descriptor and modify its original slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try run(&s,
        \\fn copy(comptime T: type, dst: *T, src: *const T) usize {
        \\    const out: []align(@alignOf(T)) u8 = @ptrCast(dst);
        \\    const in: []align(@alignOf(T)) const u8 = @ptrCast(src);
        \\    for (out, in) |*d, *b| d.* = b.*;
        \\    return out.len;
        \\}
        \\export fn main() usize {
        \\    var rows = [_][]const u8{"q", "abc"};
        \\    const n = copy([]const u8, &rows[0], &rows[1]);
        \\    return n + rows[0].len + rows[0][0];
        \\}
    , .{ .exited = 116 });
}

test "scoped defer stores the saved descriptor at the exit index on success and error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(fail: bool) error{Full}!void {
        \\    if (fail) return error.Full;
        \\}
        \\fn edit(rows: [][]const u8, fail: bool) error{Full}!void {
        \\    var i: usize = 0;
        \\    {
        \\        const saved = rows[i];
        \\        defer rows[i] = saved;
        \\        defer rows[3] = rows[0];
        \\        rows[i] = saved[1..];
        \\        i += 1;
        \\        try check(fail);
        \\        i += 1;
        \\    }
        \\    if (rows[2].len != 3) unreachable;
        \\}
        \\fn probe(fail: bool) u8 {
        \\    var rows = [_][]const u8{ "abc", "x", "yz", "q" };
        \\    const failed = if (edit(&rows, fail)) |_| false else |_| true;
        \\    if (failed != fail or rows[3].len != 2 or rows[3][0] != 'b') return 0;
        \\    if (rows[0].len != 2 or rows[0][0] != 'b') return 0;
        \\    if (fail) return if (rows[1].len == 3 and rows[1][0] == 'a' and rows[2][0] == 'y') 20 else 0;
        \\    if (rows[2][0] != 'a' or rows[1][0] != 'x') return 0;
        \\    return 22;
        \\}
        \\export fn start() u8 { return probe(false) + probe(true); }
    , "start", 42);
    try tests.checkCompileOnly(&s,
        \\fn leak(rows: [][]const u8) void {
        \\    var tmp = [_]u8{1};
        \\    { defer rows[0] = &tmp; }
        \\}
        \\export fn start() usize { var rows = [_][]const u8{"q"}; leak(&rows); return rows[0].len; }
    , "start");
}

test "descriptor pointers preserve const access when transferring slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    const call = "export fn main() usize { var rows = [_][]const u8{\"q\"}; put([]const u8, &rows[0]); return rows[0].len; }";
    const put = "fn put(comptime T: type, dst: *T) void { ";
    const read_only = "fn put(comptime T: type, dst: *const T) void { ";
    try testing.expectError(error.UnsupportedBody, s.begin(read_only ++ "dst.* = \"ok\"; }" ++ call, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(read_only ++ "const bytes: []u8 = @ptrCast(dst); bytes[0] = 0; }" ++ call, "main"));
    try tests.checkCompileOnly(&s, put ++ "var tmp = [_]u8{1}; dst.* = &tmp; }" ++ call, "main");
    try testing.expectError(error.TypeMismatch, s.begin(put ++ "dst.* = \"ok\"; } export fn main() usize { const rows = [_][]const u8{\"q\"}; put([]const u8, &rows[0]); return rows[0].len; }", "main"));
    try tests.checkCompileOnly(&s,
        \\fn move(comptime T: type, dst: *T, src: *const T) void { dst.* = src.*; }
        \\fn publish(rows: [][]const u8) void {
        \\    var tmp = [_]u8{1};
        \\    const other = [_][]const u8{&tmp};
        \\    move([]const u8, &rows[0], &other[0]);
        \\}
        \\export fn main() usize { var rows = [_][]const u8{"q"}; publish(&rows); return rows[0].len; }
    , "main");
}

test "mapping a named record through a comptime function parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Cell = struct {
        \\    value: u32,
        \\    fn bump(c: Cell) Cell { return .{ .value = c.value + 3 }; }
        \\};
        \\fn Batch(comptime n: usize) type {
        \\    return struct {
        \\        const Self = @This();
        \\        items: [n]Cell,
        \\        fn map(b: Self, comptime op: fn (Cell) Cell) Self {
        \\            var result: Self = undefined;
        \\            inline for (0..n) |i| result.items[i] = op(b.items[i]);
        \\            return result;
        \\        }
        \\        fn update(b: Self) Self { return map(b, Cell.bump); }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    const b = Batch(2){ .items = .{ .{ .value = 1 }, .{ .value = 6 } } };
        \\    const result = b.update();
        \\    return result.items[0].value * 10 + result.items[1].value;
        \\}
    , "start", 49);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const Cell = struct { value: u32 };
        \\const Other = struct { value: u32 };
        \\fn wrong(c: Cell) Other { return .{ .value = c.value }; }
        \\fn bind(comptime op: fn (Cell) Cell) u32 { _ = op; return 1; }
        \\export fn start() u32 { return bind(wrong); }
    , "start"));
}

test "binary mapping selects the cell method instead of the batch method" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Cell = struct {
        \\    value: u32,
        \\    fn join(a: Cell, b: Cell) Cell { return .{ .value = a.value * 10 + b.value }; }
        \\};
        \\fn Batch(comptime n: u8) type {
        \\    return struct {
        \\        items: [n]Cell,
        \\        const Self = @This();
        \\        fn mapBinary(a: Self, b: Self, comptime op: fn (Cell, Cell) Cell) Self {
        \\            var result: Self = undefined;
        \\            inline for (0..n) |i| result.items[i] = op(a.items[i], b.items[i]);
        \\            return result;
        \\        }
        \\        fn join(a: Self, b: Self) Self { return mapBinary(a, b, Cell.join); }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    const a = Batch(2){ .items = .{ .{ .value = 1 }, .{ .value = 4 } } };
        \\    const b = Batch(2){ .items = .{ .{ .value = 3 }, .{ .value = 5 } } };
        \\    const result = a.join(b);
        \\    return result.items[1].value - result.items[0].value;
        \\}
    , "start", 32);
}

test "a factory alias supplies a mutable copy of a nested record splat" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Cell = struct {
        \\    values: [2]u32,
        \\    const initial: Cell = .{ .values = @splat(7) };
        \\};
        \\fn Batch(comptime n: u8) type {
        \\    return struct {
        \\        items: [n]Cell,
        \\        const Self = @This();
        \\        const initial: Self = .{ .items = @splat(.initial) };
        \\    };
        \\}
        \\fn Maker(comptime n: u8) type {
        \\    return struct {
        \\        const Output = Batch(n);
        \\        fn make() Output {
        \\            var result = Output.initial;
        \\            result.items[1].values[0] = 3;
        \\            return result;
        \\        }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    const result = Maker(3).make();
        \\    return result.items[1].values[0] * 10 + result.items[2].values[1];
        \\}
    , "start", 37);
}

test "slice callbacks read captured words after their slots change" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn count(comptime T: type, rows: []T, comptime size: fn (T) usize) usize {
        \\    var saved: [1]T = undefined;
        \\    var total: usize = 0;
        \\    for (rows, 0..) |word, i| {
        \\        rows[i] = rows[0];
        \\        saved[0] = word;
        \\        total += size(saved[0]);
        \\    }
        \\    return total;
        \\}
        \\export fn main() usize {
        \\    const original = [_][]const u8{"X", "abc"};
        \\    var copy = original;
        \\    const n = count([]const u8, &copy, length);
        \\    return n + copy[1][0] + original[1].len;
        \\}
    ;
    try run(&s, body ++ "fn length(word: []const u8) usize { return word.len; }", .{ .exited = 95 });
    try testing.expectError(error.TypeMismatch, s.begin(body ++ "fn length(word: []u8) usize { return word.len; }", "main"));
}

test "a conditional descriptor can come from either table" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(rows: [][]const u8, i: usize) usize {
        \\    const pick = if (i == 0) rows[0] else rows[1];
        \\    rows[0] = pick;
        \\    return rows[0].len;
        \\}
        \\export fn main() usize {
        \\    var rows = [_][]const u8{ "a", "bbb" };
        \\    return choose(&rows, 0) * 10 + choose(&rows, 1);
        \\}
    , "main", 13);
    try tests.checkSource(&s,
        \\fn publish(dst: [][]const u8, src: []const []const u8, i: usize) void {
        \\    const word = if (i == 0) dst[0] else src[0];
        \\    dst[0] = word;
        \\}
        \\export fn main() usize {
        \\    var dst = [_][]const u8{"a"};
        \\    publish(&dst, &.{"bc"}, 1);
        \\    return dst[0].len;
        \\}
    , "main", 2);
}

test "a direct leaf can gather slices into scratch and update a caller record" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const R = struct { saved: []u8, address: usize, ptr: [*]const u8 };
        \\fn gather(r: *R, out: [][]u8, parts: []const []u8) void {
        \\    for (parts, 0..) |buf, i| out[i] = buf;
        \\    out[parts.len] = r.saved[1..];
    ;
    const caller =
        \\fn run(r: *R) void {
        \\    var bytes = [_]u8{9};
        \\    var data = [_][]u8{&bytes};
        \\    var tmp: [2][]u8 = undefined;
        \\    gather(r, &tmp, &data);
        \\    tmp[1][0] += tmp[0][0];
        \\}
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 7, 33 };
        \\    var r = R{ .saved = &bytes, .address = 0, .ptr = "a" };
        \\    run(&r);
        \\    return bytes[1];
        \\}
    ;
    try tests.checkSource(&s, head ++ "}" ++ caller, "start", 42);
    inline for (.{
        "r.saved = parts[0]; }",
        "r.* = .{ .saved = parts[0], .address = 0, .ptr = parts[0].ptr }; }",
        "r.ptr = parts[0].ptr; }",
        "r.address = @intFromPtr(parts[0].ptr); }",
        "save(r, parts[0]); } fn save(r: *R, p: []u8) void { r.saved = p; }",
    }) |edit| try tests.checkSource(&s, head ++ edit ++ caller, "start", 42);
    try tests.checkCompileOnly(&s, head ++ "var bytes = [_]u8{1}; out[0] = &bytes; }" ++ caller, "start");
}

test "scratch slice stores compile across body edits, aliases and loop back edges" {
    var s = Session.init(gpa);
    defer s.deinit();
    const setter = "fn put(out: [][]u8, i: usize, x: []u8) void { out[i] = x; }";
    const caller =
        \\fn relay(out: [][]u8) void {
        \\    var tmp: [1][]u8 = undefined;
        \\    var bytes = [_]u8{9};
    ;
    const tail = "} export fn start() u8 { var a: [1][]u8 = undefined; relay(&a); return 7; }";
    const borrowed = caller ++ "put(&tmp, 0, &bytes); put(out, 0, &bytes);" ++ tail;
    try tests.checkSource(&s, "fn put(out: [][]u8, i: usize, x: []u8) void { _ = out; _ = i; _ = x; }" ++ borrowed, "start", 7);
    try tests.checkSource(&s, setter ++ borrowed, "start", 7);
    const copy = "const view = tmp[0..]; @memcpy(view, out); @memcpy(out, &tmp);";
    const put = "put(&tmp, 0, &bytes);";
    try tests.checkCompileOnly(&s, setter ++ caller ++ copy ++ put ++ tail, "start");
    try tests.checkCompileOnly(&s, setter ++ caller ++ put ++ copy ++ tail, "start");
    try tests.checkSource(&s, setter ++
        \\const Ops = struct { put: *const fn ([][]u8, usize, []u8) void = put };
        \\export fn start() u8 { const ops = Ops{}; _ = ops; return 0; }
    , "start", 0);
    try tests.checkCompileOnly(&s, setter ++
        \\export fn start() u8 {
        \\    var tmp: [2][]u8 = undefined;
        \\    for (0..2) |i| {
        \\        var bytes = [_]u8{9};
        \\        put(&tmp, i, &bytes);
        \\    }
        \\    tmp[1][0] = 77;
        \\    return tmp[0][0];
        \\}
    , "start");
}

test "a generic predicate receives nested slices through ordinary calls and literals" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn sep(b: u8) bool { return b == '/'; }
        \\fn join(comptime predicate: fn (u8) bool, paths: []const []const u8) usize {
        \\    if (paths.len == 0) return 0;
        \\    return paths[0].len + paths[1].len + @as(usize, @intFromBool(predicate(paths[1][0])));
        \\}
        \\fn plain(paths: []const []const u8) usize { return join(sep, paths); }
        \\export fn start() usize {
        \\    return plain(&.{ "ab", "/cd" }) + join(sep, &.{ "d", "abc" }) + plain(&.{});
        \\}
    , "start", 10);
}

test "a loop over a slice tail assigns the inner for result on break and exhaustion" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn count(rows: []const []const u8) usize {
        \\    var n: usize = 0;
        \\    var special = false;
        \\    for (rows[1..]) |row| {
        \\        special = for (row) |c| {
        \\            if (c == 'x') break true;
        \\        } else row.len == 0;
        \\        if (special) n += 1;
        \\    }
        \\    return n;
        \\}
        \\export fn start() usize { return count(&.{ "x", "ax", "ab", "" }); }
    , "start", 2);
}

test "nested slice calls preserve independent access to slots and bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn empty(rows: [][]u8) usize { return rows.len; }
        \\fn poke(rows: []const []u8) void { rows[0][1] = 42; }
        \\fn replace(rows: [][]const u8) void { rows[1] = "xy"; }
        \\fn read(rows: []const []const u8) usize { return rows[0][1]; }
        \\fn size(comptime T: type, rows: []const T) usize { return rows[1].len; }
        \\export fn main() usize {
        \\    var bytes: [2]u8 = undefined;
        \\    var rows: [1][]u8 = undefined;
        \\    rows[0] = &bytes;
        \\    poke(&rows);
        \\    var words = [_][]const u8{ "a", "b" };
        \\    replace(&words);
        \\    return empty(&.{}) + read(&rows) + read(&.{"AB"}) + words[1][1] + size([]const u8, &.{"z", "cat"});
        \\}
    , "main", 232);
}

test "an inline store to a returned table publishes its slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn view(rows: [][]const u8) [][]const u8 {
        \\    if (rows.len == 0) return &.{};
        \\    return rows[1..];
        \\}
        \\inline fn set(rows: [][]const u8, bytes: []const u8) void {
    ;
    const tail =
        \\}
        \\fn put(rows: [][]const u8, bytes: []const u8) void { set(rows, bytes); }
        \\export fn start() usize {
        \\    var rows = [_][]const u8{ "x", "y" };
        \\    put(&rows, "abc");
        \\    return rows[1].len;
        \\}
    ;
    inline for (.{ "", "inline " }) |prefix| {
        try tests.checkSource(&s, prefix ++ head ++ "view(rows)[0] = bytes;" ++ tail, "start", 3);
    }
    try tests.checkCompileOnly(&s, head ++ "var buf: [3]u8 = undefined; buf[0] = bytes[0]; view(rows)[0] = &buf;" ++ tail, "start");
}

test "a table alias stores returned pointers to global or local input" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\var bytes = [_]u8{ 17, 40, 9 };
        \\const State = struct { buf: [3]u8 };
        \\fn get(ctx: *anyopaque, n: usize) ?[*]u8 {
        \\    const state: *State = @ptrCast(@alignCast(ctx));
        \\    if (state.buf[0] == n) return null;
        \\    return &
    ;
    const tail =
        \\;
        \\}
        \\fn view(rows: [][]u8) [][]u8 { return rows[1..]; }
        \\fn put(rows: [][]u8, n: usize) void {
        \\    var state = State{ .buf = .{ 5, 6, 7 } };
        \\    const slot = &view(rows)[0];
        \\    const ptr = get(&state, n) orelse return;
        \\    slot.* = ptr[0..n];
        \\}
        \\export fn start() usize {
        \\    var rows: [2][]u8 = undefined;
        \\    put(&rows, 2);
        \\    return rows[1][1] + rows[1].len;
        \\}
    ;
    const good = head ++ "bytes" ++ tail;
    try tests.checkSource(&s, good, "start", 42);
    gpa.free(try s.compile(head ++ "state.buf" ++ tail, "start"));
    try tests.checkSource(&s, good, "start", 42);
}

test "returned nested slices alias the caller's descriptors across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const main =
        \\fn forward(rows: [][]const u8) [][]const u8 { return view(rows); }
        \\export fn main() usize {
        \\    var rows = [_][]const u8{ "A", "bc", "XYZ" };
        \\    const result = forward(&rows);
        \\    const old = result[0];
        \\    result[0] = result[1];
        \\    result[1] = old;
        \\    return rows[0][0] + rows[1].len * 10 + result.len + forward(&rows)[0].len;
        \\}
    ;
    const all = "fn view(rows: [][]const u8) [][]const u8 { return rows; }" ++ main;
    const tail = "fn view(rows: [][]const u8) [][]const u8 { return rows[1..]; }" ++ main;
    try tests.checkSource(&s, all, "main", 113);
    try tests.checkSource(&s, tail, "main", 100);
    try testing.expectError(error.TypeMismatch, s.begin("fn view(rows: [][]const u8) []const []const u8 { return rows; }" ++ main, "main"));
    try tests.checkSource(&s, all, "main", 113);
}

test "returned nested slices distinguish slot and element mutability" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn view(rows: [][]u16) []const []u16 { return rows; }
        \\export fn main() u16 {
        \\    var data: [2]u16 = undefined;
        \\    var rows: [1][]u16 = undefined;
        \\    rows[0] = &data;
        \\    const result = view(&rows);
        \\    result[0][1] = 42;
        \\    return data[1];
        \\}
    , "main", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn view(rows: []const []const u8) [][]const u8 { return rows; }
        \\export fn main() usize { return view(&.{"x"}).len; }
    , "main"));
}

test "returned array element follows descriptor writes across helper edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Entry = struct { name: []const u8 };
        \\fn fill(src: []const u8, other: []const u8, out: []Entry) error{Failed}!usize {
        \\    if (src.len == 0 or other.len == 0) return error.Failed;
        \\    const alias = out;
        \\    alias[0] = .{ .name =
    ;
    const tail =
        \\    };
        \\    return 1;
        \\}
        \\fn next(src: []const u8) error{Failed}!?Entry {
        \\    var local = [_]u8{17};
        \\    var buffer: [1]Entry = undefined;
        \\    while (true) {
        \\        const n = try fill(src, &local, &buffer);
        \\        if (n == 1) return buffer[0];
        \\        if (n == 0) return null;
        \\    }
        \\}
        \\export fn answer() u8 {
        \\    const entry = (next("*") catch return 1) orelse return 2;
        \\    return entry.name[0];
        \\}
    ;
    try tests.checkSource(&s, head ++ " src" ++ tail, "answer", 42);
    gpa.free(try s.compile(head ++ " other" ++ tail, "answer"));
    try tests.checkSource(&s, head ++ " src" ++ tail, "answer", 42);
}

test "returned nested slices can refer to locals or transfer descriptors between tables" {
    var s = Session.init(gpa);
    defer s.deinit();
    const same = "fn same(rows: [][]const u8) [][]const u8 { return rows; }";
    try tests.checkCompileOnly(&s, same ++
        \\fn leak() [][]const u8 { var rows = [_][]const u8{"x"}; return same(&rows); }
        \\export fn main() usize { return leak().len; }
    , "main");
    try tests.checkCompileOnly(&s, same ++
        \\fn leak() []const u8 {
        \\    var bytes = [_]u8{42};
        \\    var rows = [_][]const u8{&bytes};
        \\    return same(&rows)[0];
        \\}
        \\export fn main() u8 { return leak()[0]; }
    , "main");
    try tests.checkSource(&s, same ++
        \\fn publish(dst: [][]const u8, src: [][]const u8) void {
        \\    const out = same(dst);
        \\    const in = same(src);
        \\    out[0] = in[0];
        \\}
        \\export fn main() usize {
        \\    var a = [_][]const u8{"x"};
        \\    var b = [_][]const u8{"yz"};
        \\    publish(&a, &b);
        \\    return a[0].len;
        \\}
    , "main", 2);
}

test "local slice length writes preserve copies and bound subsequent accesses" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "u8", "u32" }) |elem| {
        const prefix = "export fn main() usize { var data = [_]" ++ elem ++ "{ 1, 2, 3, 4 }; var view: []" ++ elem ++ " = &data; ";
        try tests.checkSource(&s, prefix ++
            \\const copy = view;
            \\view.len = 2;
            \\view[1] = 37;
            \\if (copy.len != 4 or copy[1] != 37 or copy[3] != 4) return 0;
            \\return view.len;
            \\}
        , "main", 2);
        try tests.checkSource(&s, prefix ++ "view.len = 2; view[2] = 9; return view.len; }", "main", error.OutOfBounds);
    }
    try tests.checkSource(&s,
        \\fn trim(n: usize) usize {
        \\    var view: []const u8 = "abcd";
        \\    if (n != 4) view.len = 3;
        \\    while (view.len > n) view.len -= 1;
        \\    return view.len;
        \\}
        \\export fn main() usize { return trim(1) * 100 + trim(5) * 10 + trim(4); }
    , "main", 134);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn main() usize {
        \\    var data = [_]u8{ 1, 2 };
        \\    const view: []u8 = &data;
        \\    view.len = 1;
        \\    return view.len;
        \\}
    , "main"));
}

test "slice field addresses follow the descriptor while copied views keep their pointees" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn main() usize {
        \\    var a = [_]u16{ 1, 2, 3 };
        \\    var b = [_]u16{ 9, 10 };
        \\    var view: []u16 = &a;
        \\    const old = view;
        \\    const len = &view.len;
        \\    const ptr = &view.ptr;
        \\    len.* -= 1;
        \\    ptr.* = &b;
        \\    old[1] = 72;
        \\    view[1] = 43;
        \\    if (old.len != 3 or len.* != 2 or a[1] != 72 or b[1] != 43) return 0;
    ;
    try tests.checkSource(&s, prefix ++ "return ptr.*[0]; }", "main", 9);
    try tests.checkSource(&s, prefix ++ "return view[2]; }", "main", error.OutOfBounds);
    try tests.checkSource(&s, prefix ++ "view = &a; return ptr.*[1] + len.*; }", "main", 75);
    try tests.checkSource(&s,
        \\fn shrink(len: *usize) void { len.* -= 1; }
        \\export fn main() u8 {
        \\    var view: []const u8 = "abc";
        \\    const descriptor = &view;
        \\    const saved = descriptor.*;
        \\    if (@TypeOf(&descriptor.ptr) != *[*]const u8 or @TypeOf(&saved.ptr) != *const [*]const u8) return 0;
        \\    shrink(&descriptor.len);
        \\    descriptor.ptr += 1;
        \\    if (saved.len != 3 or saved[0] != 'a' or descriptor.len != 2) return 0;
        \\    return view[1];
        \\}
    , "main", 'c');
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn main() usize {
        \\    var a = [_]u8{1};
        \\    const view: []u8 = &a;
        \\    const ptr = &view.ptr;
        \\    ptr.* = &a;
        \\    return view.len;
        \\}
    , "main"));
}

test "comptime slice snapshots retain the original backing across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn main() usize { const a: [2]u8 = .{ 10, ";
    const body =
        \\};
        \\    comptime var view: []const u8 = a[0..0];
        \\    view.len += 1;
        \\    const first = view;
        \\    view.len += 1;
        \\    const second = view;
        \\    if (first.len != 1 or first[0] != 10 or second.len != 2) return 0;
    ;
    try tests.checkSource(&s, prefix ++ "20" ++ body ++ "return second[1]; }", "main", 20);
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "30" ++ body ++ "view.len += 1; return view[2]; }", "main"));
    try tests.checkSource(&s, prefix ++ "41" ++ body ++ "return second[1]; }", "main", 41);
    const offset =
        \\export fn main() u16 {
        \\    const a: [3]u16 = .{ 40, 510, 720 };
        \\    comptime var view: []const u16 = a[1..1];
        \\    const len = &view.len;
    ;
    try tests.checkSource(&s, offset ++ "len.* += 2; return view[1]; }", "main", 720);
    try testing.expectError(error.IndexOutOfBounds, s.begin(offset ++ "len.* += 3; return view[2]; }", "main"));
}

test "empty array pointers initialize and reset writable slice descriptors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn clear(rows: [][]u8) void { rows[0] = ""; }
        \\fn edit(rows: []const []u8) void { rows[0][0] = 81; }
        \\export fn main() u8 {
        \\    var rows: [1][]u8 = .{""};
        \\    if (rows[0].len != 0) return 99;
        \\    var bytes = [_]u8{5};
        \\    rows[0] = &bytes;
        \\    edit(&rows);
        \\    clear(&rows);
        \\    if (rows[0].len != 0) return 98;
        \\    return bytes[0];
        \\}
    , "main", 81);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn main() usize { const rows: [1][]u8 = .{"x"}; return rows[0].len; }
    , "main"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn main() usize { const v: []const u8 = ""; const w: []u8 = v; return w.len; }
    , "main"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn main() usize { const w: [:0]u8 = ""; return w.len; }
    , "main"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn main() usize { const w = @as(*[0:0]u8, ""); return w.len; }
    , "main"));
}

test "a loop lends a temporary slice table beside a handle with opaque userdata" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Handle = struct { userdata: ?*anyopaque };
        \\fn write(h: Handle, rows: []const []const u8) error{Oops}!usize {
        \\    if (h.userdata == null) return error.Oops;
        \\    return rows[0].len;
        \\}
        \\fn all(h: Handle, bytes: []const u8) error{Oops}!usize {
        \\    var index: usize = 1;
        \\    while (index < bytes.len) {
        \\        index += try write(h, &.{bytes[index..]});
        \\    }
        \\    return index;
        \\}
        \\export fn start() usize {
        \\    var n: u8 = 7;
        \\    return all(.{ .userdata = &n }, "hello") catch 0;
        \\}
    , "start", 5);
}

test "string literals form a slice of sentinel pointers at a call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(rows: []const [*:0]const u8) usize {
        \\    return rows.len + rows[0][0] + rows[1][1] + rows[1][2];
        \\}
        \\export fn start() usize { return read(&.{ "A", "bc" }); }
    , "start", 166);
}

test "an array of sentinel pointers decays to a read-only many pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const read =
        \\export fn read(rows: [*]const [*:0]const u8) u8 { return rows[1][0]; }
    ;
    try tests.checkSource(&s, read ++
        \\export fn start() u8 {
        \\    const rows = [2][*:0]const u8{ "a", "*" };
        \\    return read(&rows);
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(read ++
        \\export fn start() u8 {
        \\    const rows = [2][*]const u8{ "a", "*" };
        \\    return read(&rows);
        \\}
    , "start"));
}

test "nested slice arguments capture runtime bytes and descriptors in order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn next(p: *u8) u8 { p.* += 1; return p.*; }
        \\fn read(rows: []const []const u8, n: u8) usize {
        \\    return rows[0][0] * 10 + rows[0].len + rows[rows.len - 1][0] + n;
        \\}
        \\fn probe(f: *const fn ([]const []const u8, u8) usize, byte: u8, bytes: []const u8) usize {
        \\    var i: u8 = 0;
        \\    const a = read(&.{&.{byte}}, 0);
        \\    const b = f(&.{bytes}, 0);
        \\    const c = f(&.{&.{next(&i)}, &.{next(&i)}}, next(&i));
        \\    return a + b + c;
        \\}
        \\export fn main() usize { return probe(read, 4, "\x05x"); }
    , "main", 118);
}

test "generic nested slice arguments preserve the child sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn end(comptime T: type, rows: []const T) u8 {
        \\    if (rows.len == 0) return 42;
        \\    const row = rows[0];
        \\    return row[row.len];
        \\}
        \\export fn start() u8 { return end(
    ;
    try tests.checkSource(&s, source ++ "[:0]const u8, &.{}); }", "start", 42);
    try tests.checkSource(&s, source ++ "[:0]const u8, &.{\"hi\"}); }", "start", 0);
    try tests.checkSource(&s, source ++ "[:7]const u8, &.{&[_:7]u8{1}}); }", "start", 7);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "[:0]const u8, &.{&[_:7]u8{1}}); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "[:0]const u8, &[_][]const u8{\"hi\"}); }", "start"));

    const take = "fn take(comptime T: type, rows: ";
    const call = " T) usize { return rows.len; } export fn start() usize { var a: [1][:0]u8 = undefined; return take([]u8, &a); }";
    try tests.checkSource(&s, take ++ "[]const" ++ call, "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin(take ++ "[]" ++ call, "start"));
}

test "nested slice coercion cannot grant writes to either level" {
    var s = Session.init(gpa);
    defer s.deinit();
    const temporary = "fn pass(byte: u8) usize { return f(&.{&.{byte}}); } export fn main() usize { return pass(42); }";
    try testing.expectError(error.TypeMismatch, s.begin("fn f(rows: [][]const u8) usize { return rows.len; }" ++ temporary, "main"));
    try testing.expectError(error.TypeMismatch, s.begin("fn f(rows: []const []u8) usize { return rows.len; }" ++ temporary, "main"));
    const main = "export fn main() usize { var a: [2]u8 = undefined; var rows: [1][]u8 = undefined; rows[0] = &a; f(&rows); return rows[0].len; }";
    try testing.expectError(error.TypeMismatch, s.begin("fn f(rows: [][]const u8) void { rows[0] = \"hi\"; }" ++ main, "main"));
    try testing.expectError(error.UnsupportedBody, s.begin("fn f(rows: []const []const u8) void { rows[0] = \"hi\"; }" ++ main, "main"));
    try testing.expectError(error.UnsupportedBody, s.begin("fn f(rows: []const []const u8) void { rows[0] = undefined; }" ++ main, "main"));
    try testing.expectError(error.UnsupportedBody, s.begin("fn f(rows: []const []const u8) void { rows[0][0] = 1; }" ++ main, "main"));
}

test "advancing a nested slice can save the last row or the remaining table" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Box = struct { n: usize, row: []const u8, table: []const []const u8 };
        \\export fn start() usize {
        \\    var box = Box{ .n = 0, .row = "", .table = &.{} };
        \\    pass(&box, 35);
        \\    return box.n;
        \\}
        \\fn pass(box: *Box, byte: u8) void { consume(box, &.{"a", "bc", "d", "e", "f", &.{byte}}); }
        \\fn consume(box: *Box, rows: []const []const u8) void {
        \\    box.row = "saved";
        \\    var rest = rows;
        \\    while (rest.len > 1) {
        \\        box.n += rest[0].len;
        \\        rest = rest[1..];
        \\    }
        \\    box.n += rest[0].len + rest[0][0];
    ;
    try tests.checkSource(&s, head ++ "}", "start", 42);
    try tests.checkSource(&s, head ++ "box.row = rest[0]; }", "start", 42);
    try tests.checkSource(&s, head ++ "box.table = rest; }", "start", 42);
}

test "a helper can save a temporary slice table while returning a caller slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Box = struct { saved: []const []const u8 };
        \\fn maybe(path: []const u8) ?[]const u8 { return path; }
        \\fn search(box: *Box, x: []const u8) ?[]const u8 {
        \\    const full = pick(box, &.{"prefix", x});
        \\    if (maybe(full)) |found| return found;
        \\    return null;
        \\}
        \\export fn start() u8 {
        \\    var box = Box{ .saved = &.{} };
        \\    return search(&box, "*").?[0];
        \\}
        \\fn pick(box: *Box, parts: []const []const u8) []const u8 {
    ;
    const valid = head ++ "_ = box; return parts[1]; }";
    try tests.checkSource(&s, valid, "start", 42);
    try tests.checkSource(&s, head ++ "box.saved = parts; return parts[1]; }", "start", 42);
    try tests.checkSource(&s, valid, "start", 42);
}

test "clearing one copied optional slice leaves the other present" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const V = struct { n: usize, pre: ?[]const u8, build: ?[]const u8 };
        \\fn parse(bytes: []const u8) V { return .{ .n = bytes.len, .pre = bytes, .build = bytes }; }
        \\fn strip() V {
        \\    var a: [3]u8 = .{ 1, 2, 3 };
        \\    const ver = parse(&a);
        \\    var stripped = ver;
    ;
    const tail =
        \\    return stripped;
        \\}
        \\export fn start() u8 {
        \\    const v = strip();
        \\    if (v.n != 3 or v.pre != null or v.build != null) return 0;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, head ++ "stripped.pre = null; stripped.build = null;" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "stripped.pre = null;" ++ tail, "start", 0);
    try tests.checkSource(&s, head ++ "stripped.build = null;" ++ tail, "start", 0);
}

test "nested calls can return or store slices of local arrays" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkCompileOnly(&s,
        \\fn first(rows: []const []const u8) []const u8 { return rows[0]; }
        \\fn leak(byte: u8) []const u8 { return first(&.{&.{byte}}); }
        \\export fn main() u8 { return leak(42)[0]; }
    , "main");
    try tests.checkCompileOnly(&s,
        \\fn first(rows: []const []const u8) []const u8 { return rows[0]; }
        \\fn leak() []const u8 {
        \\    var bytes: [2]u8 = undefined;
        \\    bytes[0] = 42;
        \\    return first(&.{&bytes});
        \\}
        \\export fn main() u8 { return leak()[0]; }
    , "main");
    try tests.checkCompileOnly(&s,
        \\fn leak(rows: [][]const u8) void {
        \\    var bytes: [2]u8 = undefined;
        \\    bytes[0] = 42;
        \\    rows[0] = &bytes;
        \\}
        \\export fn main() usize { var rows: [1][]const u8 = undefined; leak(&rows); return rows[0].len; }
    , "main");
}

test "local slice slots snapshot both words and check both dimensions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn probe(slot: usize, n: usize, end: usize, j: usize) usize {
        \\    var words: [2][]const u8 = undefined;
        \\    words[0] = "abc";
        \\    words[1] = "z";
        \\    const old = words[slot];
        \\    const replacement: []const u8 = "WXYZ";
        \\    words[slot] = replacement[0..n];
        \\    var sum = old.len * 1000 + old[0];
        \\    for (words[0..end]) |word| sum = sum * 10 + word.len;
        \\    return sum + words[slot][j];
        \\}
        \\export fn main() usize { return probe(0, 2, 2, 1); }
    , "main");
    var frames: [1]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    for (0..3) |slot| for (0..6) |n| for (0..4) |end| for (0..5) |j| {
        var invocation = mem;
        const result = graph.execute(&.{ slot, n, end, j }, &frames, &scratch, .{ .blocks = 32 }, &invocation);
        var words = [_][]const u8{ "abc", "z" };
        if (slot >= words.len or n > 4 or end > words.len or j >= n) {
            try testing.expectError(error.OutOfBounds, result);
            continue;
        }
        var expected = words[slot].len * 1000 + words[slot][0];
        words[slot] = "WXYZ"[0..n];
        for (words[0..end]) |word| expected = expected * 10 + word.len;
        try testing.expectEqual(expected + words[slot][j], try result);
    };
}

test "a slice slot can forward a local view to the result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkCompileOnly(&s,
        \\fn leak() []const u8 {
        \\    var bytes: [1]u8 = undefined;
        \\    bytes[0] = 42;
        \\    var words: [1][]const u8 = undefined;
        \\    words[0] = &bytes;
        \\    return words[0];
        \\}
        \\export fn main() u8 { return leak()[0]; }
    , "main");
}

test "overaligned local arrays keep their last byte inside the slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var a: [64]u8 align(128) = undefined;
        \\    a[63] = 42;
        \\    if (@intFromPtr(&a[0]) % 128 != 0) return 1;
        \\    return a[63];
        \\}
    , "main", 42);
    const initialized =
        \\export fn main() u8 {
        \\    var a align(64) = [_:3]u8{ 5, 7, 11 };
        \\    var b: [3]u8 align(128) = .{ 13, 17, 19 };
        \\    b[2] += a[1];
        \\    a[2] += a[a.len];
        \\    if (@intFromPtr(&a) % 64 != 0 or @intFromPtr(&b) % 128 != 0) return 1;
        \\    return a[0] + a[2] + b[0] + b[2];
        \\}
    ;
    try tests.checkSource(&s, initialized, "main", 58);
    try run(&s, initialized, .{ .exited = 58 });
}

test "indexed record initializers write fields in source order inside a loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { x: u16, y: u16 };
        \\fn set(p: *usize, n: anytype) void { p.* = n; }
        \\export fn main() u16 {
        \\    var a: [2]Pair = undefined;
        \\    a[0] = .{ .x = 12, .y = 7 };
        \\    const before = a[0];
        \\    var i: usize = 0;
        \\    while (i < 2) : (i += 1) {
        \\        var j: usize = 2;
        \\        set(&j, i);
        \\        a[j] = .{ .x = a[0].y, .y = a[0].x };
        \\    }
        \\    return before.x + a[1].x + a[1].y * 2;
        \\}
    , "main", 33);
}

test "nested field stores evaluate the checked record index once" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Span = struct { ptr: u16, len: u16 };
        \\const Entry = struct { count: u32, span: Span };
        \\var calls: usize = 0;
        \\fn next() usize { calls += 1; return calls; }
        \\export fn main() u16 {
        \\    var a: [2]Entry = undefined;
        \\    a[0].span.len = 5;
        \\    a[1].span.ptr = 10;
        \\    a[1].span.len = 37;
        \\    if (a[1].span.ptr == 10) a[next()].span.len -= a[0].span.len;
        \\    return a[1].span.ptr + a[1].span.len;
        \\}
    ;
    try tests.checkSource(&s, source, "main", 42);
}

test "indexing a tuple literal evaluates even unselected fields once in source order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var trace: u16 = 0;
        \\fn mark(x: u8) u8 { trace = trace * 10 + x; return x; }
        \\export fn main() u16 {
        \\    const i = 2;
        \\    const x = .{ mark(3), false, @as(u16, mark(7)), mark(1) }[i];
        \\    return trace + x;
        \\}
    , "main", 378);
}

test "a tuple of an empty sibling struct adds no storage to its owner" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() usize {
        \\    const State = struct {
        \\        const Self = @This();
        \\        const Inner = struct {};
        \\        data: @Tuple(&.{Inner}),
        \\        fn size(this: Self) usize { return @sizeOf(@TypeOf(this)); }
        \\    };
        \\    var state: State = undefined;
        \\    return state.size();
        \\}
    , "main", 0);
}

test "empty tuple fields retain distinct struct identities" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    const T = struct { struct {}, u8, struct {}, struct { pad: [0]u64 } };
        \\    const fields = @typeInfo(T).@"struct".field_types;
        \\    if (@typeInfo(fields[0]) != .@"struct") return 4;
        \\    if (fields[0] == fields[2]) return 2;
        \\    if (fields[0] != @FieldType(T, "0")) return 3;
        \\    if (@typeInfo(@FieldType(T, "0")) != .@"struct") return 6;
        \\    if (@sizeOf(fields[0]) != 0) return 7;
        \\    if (@alignOf(T) != 8 or @offsetOf(T, "1") != 0) return 5;
        \\    return @sizeOf(T);
        \\}
    , "main", 1);
}

test "empty struct fields share no bytes with the mutable tuple element" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    const T = struct { struct {}, u8, struct {} };
        \\    var t: T = .{ .{}, 37, .{} };
        \\    t[1] += 5;
        \\    if (@TypeOf(t[0]) == @TypeOf(t[2])) return 0;
        \\    return t[1];
        \\}
    , "main", 42);
}

test "typed tuple stores preserve a snapshot and evaluate initializers once" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var trace: u16 = 0;
        \\fn mark(x: u8) u8 { trace = trace * 10 + x; return x; }
        \\export fn main() u16 {
        \\    const T = @Tuple(&.{ u8, void, bool, u16 });
        \\    var t: T = .{ mark(3), {}, true, mark(7) };
        \\    const copy = t;
        \\    t[0] = 5;
        \\    t[2] = false;
        \\    t[3] += 256;
        \\    if (!copy[2] or t[2]) return 0;
        \\    return trace + copy[0] + copy[3] + t[0] + t[3];
        \\}
    , "main", 315);
}

test "tuple aliases don't replay calls when copied into new storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var calls: u8 = 0;
        \\fn next() u8 { calls += 1; return calls; }
        \\export fn main() u32 {
        \\    const pair = struct { u8, u16 }{ next(), next() };
        \\    var first = pair;
        \\    var second: struct { u16, u32 } = first;
        \\    first[1] = 5;
        \\    second[1] += 256;
        \\    const both = first ++ second;
        \\    if (calls != 2 or pair[1] != 2) return 0;
        \\    return both[3] + both[1];
        \\}
    , "main", 263);
}

test "named tuple initializers run in source order and destructure in field order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var calls: u8 = 0;
        \\fn next() u8 { calls += 1; return calls; }
        \\export fn main() u16 {
        \\    const T = struct { u8, comptime bool = true, u16, f32 };
        \\    const x, const flag, const y, const z = T{ .@"2" = next(), .@"3" = 0.5, .@"0" = next() };
        \\    if (!flag or z != 0.5) return 0;
        \\    return y * 10 + x;
        \\}
    , "main", 12);
}

test "destructure takes lvalues first, streams literal stores and snapshots array values" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u16 {
        \\    var a = [_]u8{ 3, 5 };
        \\    var i: usize = 0;
        \\    i, a[i] = .{ 1, 7 };
        \\    a[1], a[0] = a;
        \\    var x, const y: u16 = a;
        \\    x, a[1] = .{ a[1], x };
        \\    return @as(u16, a[0]) * 1000 + y * 100 + @as(u16, x) * 10 + a[1];
        \\}
    , "main", 5777);
}

test "literal and typed destructures agree with ordered writes under all index aliases" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn probe(i: usize, j: usize, k: usize, l: usize) usize {
        \\    var a = [_]u8{ 2, 5, 7 };
        \\    var b = [_]u8{ 2, 5, 7 };
        \\    a[i], a[j] = .{ a[k], a[l] };
        \\    b[i], b[j] = [2]u8{ b[k], b[l] };
        \\    return @as(usize, a[0]) * 100000 + @as(usize, a[1]) * 10000 + @as(usize, a[2]) * 1000 + @as(usize, b[0]) * 100 + b[1] * 10 + b[2];
        \\}
        \\export fn main() usize { return probe(0, 1, 1, 0); }
    , "main");
    var frames: [2]ir.Frame = undefined;
    var scratch: [256]u64 = undefined;
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    for (0..4) |i| for (0..4) |j| for (0..4) |k| for (0..4) |l| {
        var invocation = mem;
        const actual = graph.execute(&.{ i, j, k, l }, &frames, &scratch, .{ .blocks = 64 }, &invocation);
        const initial = [_]u8{ 2, 5, 7 };
        if (@max(i, j, k, l) >= initial.len) {
            try testing.expectError(error.OutOfBounds, actual);
            continue;
        }
        var a = initial;
        var b = initial;
        a[i] = a[k];
        a[j] = a[l];
        b[i] = initial[k];
        b[j] = initial[l];
        var expected: usize = 0;
        for (a ++ b) |digit| expected = expected * 10 + digit;
        try testing.expectEqual(expected, try actual);
    };
}

test "destructure preserves ignored effects, projection indices and selected exits" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var calls: u8 = 0;
        \\fn next() u8 { calls += 1; return calls; }
        \\fn select(flag: bool) u16 {
        \\    const x: u16, const y: u8 = blk: {
        \\        if (flag) break :blk .{ next(), next() };
        \\        break :blk .{ 9, next() };
        \\    };
        \\    return x * 10 + y;
        \\}
        \\export fn main() u16 {
        \\    _, const a = .{ next(), next() };
        \\    const b, _, const c = [_]u8{ next(), next(), next() };
        \\    if (a != 2 or b != 3 or c != 5) return 0;
        \\    return select(false) * 100 + select(true);
        \\}
    , "main", 9678);
}

test "catch return destructures the successful tuple into an optional record" {
    const head =
        \\const Name = struct { bytes: []const u8 };
        \\fn expand(bytes: []const u8) error{Bad}!struct { usize, Name } {
        \\    if (bytes.len == 0) return error.Bad;
        \\    return .{ bytes.len, .{ .bytes = bytes } };
        \\}
        \\fn read(bytes: []const u8) error{Invalid}!u8 {
        \\    var name: ?Name = null;
    ;
    const tail =
        \\    = expand(bytes) catch return error.Invalid;
        \\    return name.?.bytes[0];
        \\}
        \\export fn start() u8 {
        \\    const a = read("#") catch return 0;
        \\    const b = read("") catch 7;
        \\    return a + b;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "_, name" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "name, _" ++ tail, "start"));
}

test "orelse destructures an optional tuple only on the live edge" {
    var s = Session.init(gpa);
    defer s.deinit();
    const pair =
        \\var calls: u8 = 0;
        \\fn pair(n: u8) ?struct { u8, u8 } {
        \\    calls += 1;
        \\    if (n == 0) return null;
        \\    return .{ n, 3 };
        \\}
    ;
    try tests.checkSource(&s, pair ++
        \\fn read(n: u8) u8 {
        \\    const a, const b = pair(n) orelse return 5;
        \\    return a - b;
        \\}
        \\export fn start() u8 { return read(38) + read(0) + calls; }
    , "start", 42);
    try tests.checkSource(&s, pair ++
        \\fn fallback() u8 { calls += 4; return 12; }
        \\fn read(n: u8) u8 {
        \\    const a, const b = pair(n) orelse .{ fallback(), 4 };
        \\    return a - b;
        \\}
        \\export fn start() u8 { return read(31) + read(0) + calls; }
    , "start", 42);
    try tests.checkSource(&s, pair ++
        \\fn sum(n: u8) u8 {
        \\    var total: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < n) : (i += 1) {
        \\        const a, const b = pair(i) orelse continue;
        \\        total += a + b;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return sum(3) + calls; }
    , "start", 12);
    try testing.expectError(error.TypeMismatch, s.compile(pair ++
        \\export fn start() u8 { const a, _, _ = pair(1) orelse return 0; return a; }
    , "start"));
}

test "a conditional fallible optional tuple joins a literal fallback" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pair(present: bool) error{Bad}!?struct { u8, u8 } {
        \\    return if (present) .{ 12, 13 } else null;
        \\}
        \\fn run(present: bool) !u8 {
        \\    const a, const b = try pair(present) orelse .{ 1, 16 };
        \\    return a + b;
        \\}
        \\export fn start() u8 { return (run(true) catch return 1) + (run(false) catch return 2); }
    , "start", 42);
}

test "tuple fallback clears the global and binds a null slice only on absence" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { id: u8 };
        \\var saved: ?Item = null;
        \\fn pair(id: u8) error{Bad}!?struct { Item, []const u8 } {
        \\    if (id == 0) return null;
        \\    if (id == 1) return error.Bad;
        \\    return .{ .{ .id = id }, "abcde" };
        \\}
        \\fn run(id: u8) !u8 {
        \\    saved, const name = try pair(id) orelse .{ null, null };
        \\    if (name) |bytes| return saved.?.id + @as(u8, @intCast(bytes.len));
        \\    return if (saved == null) 0 else 1;
        \\}
        \\export fn start() u8 {
        \\    const n = run(37) catch return 2;
        \\    const failed = run(1) catch 99;
        \\    if (failed != 99 or saved == null or saved.?.id != 37) return 4;
        \\    return n + (run(0) catch return 3);
        \\}
    , "start", 42);
}

test "a fallible tuple preserves a writable record slice beside const bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: u8 };
        \\fn pair(rows: []Row) error{Empty}!struct { []Row, []const u8 } {
        \\    if (rows.len == 0) return error.Empty;
        \\    return .{ rows, "ab" };
        \\}
        \\export fn start() u8 {
        \\    var data = [_]Row{.{ .n = 40 }};
        \\    const rows, const text = pair(&data) catch return 1;
        \\    rows[0].n += @intCast(text.len);
        \\    return data[0].n;
        \\}
    , "start", 42);
}

test "a fallible optional tuple returns a qualified record and a slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct { const Inner = struct { const R = struct { n: u8 }; }; };
        \\fn pair(n: u8) error{Bad}!?struct { Outer.Inner.R, []const u8 } {
        \\    if (n == 0) return null;
        \\    if (n == 1) return error.Bad;
        \\    return .{ .{ .n = n }, "abcde" };
        \\}
        \\fn run(n: u8) !u8 {
        \\    const item, const text = try pair(n) orelse return 2;
        \\    return item.n + @as(u8, @intCast(text.len));
        \\}
        \\export fn start() u8 {
        \\    const a = run(32) catch return 0;
        \\    const b = run(0) catch return 1;
        \\    const c = run(1) catch 3;
        \\    return a + b + c;
        \\}
    , "start", 42);
}

test "a named tuple result preserves field order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { u32, u32 };
        \\fn make(n: u32) Pair { return .{ n - 1, n }; }
        \\export fn start() u32 {
        \\    const p = make(15);
        \\    return p[0] * 3 + p[1];
        \\}
    , "start", 57);
}

test "generic tuple results preserve scalar field widths and order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pair(comptime T: type, data: []const T) struct { T, T } {
        \\    return .{ data[1], data[0] };
        \\}
        \\export fn start() u16 {
        \\    const a, const b = pair(u16, &[_]u16{ 14, 513 });
        \\    return a - b;
        \\}
    , "start", 499);
}

test "generic optional tuples preserve both slice bounds and element widths" {
    var s = Session.init(gpa);
    defer s.deinit();
    const split =
        \\fn split(comptime T: type, data: []const T, at: usize) ?struct { []const T, []const T } {
        \\    if (at >= data.len) return null;
        \\    return .{ data[0..at], data[at + 1 ..] };
        \\}
    ;
    try tests.checkSource(&s, split ++
        \\inline fn missing(value: anytype) bool { return value == null; }
        \\export fn start() u8 {
        \\    if (missing(split(u8, "abc", 1))) return 2;
        \\    return @intFromBool(missing(split(u8, "abc", 3)));
        \\}
    , "start", 1);
    try tests.checkSource(&s, split ++
        \\inline fn missing(a: anytype, b: anytype) bool {
        \\    const T = @TypeOf(a, b);
        \\    return both(T, a, b);
        \\}
        \\fn both(comptime T: type, a: T, b: T) bool { return a == null and b == null; }
        \\export fn start() u8 {
        \\    if (missing(null, split(u8, "abc", 1))) return 2;
        \\    return @intFromBool(missing(split(u8, "abc", 3), null));
        \\}
    , "start", 1);
    try tests.checkSource(&s, split ++
        \\fn read(at: usize) usize {
        \\    const data = [_]u16{ 300, 12, 7, 501 };
        \\    const a, const b = split(u16, &data, at) orelse return 9;
        \\    return a[0] + b[1] + a.len * 10 + b.len;
        \\}
        \\fn first(bytes: []const u8) u8 { return bytes[0]; }
        \\export fn start() usize {
        \\    const x, const y = split(u8, "a:b", 1) orelse return 0;
        \\    return read(1) + read(4) + first(x) + first(y);
        \\}
    , "start", 1017);
    try tests.checkCompileOnly(&s, split ++
        \\fn escape() []const u8 {
        \\    var data = [_]u8{ 1, 2, 3 };
        \\    const a, _ = split(u8, &data, 1) orelse return "";
        \\    return a;
        \\}
        \\export fn start() usize { return escape().len; }
    , "start");
}

test "destructure suggests unwrapping only for destructurable payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ .{ "struct { u8, u16 }", 2 }, .{ "u32", 1 } }) |case| {
        const source = "export fn start() u8 { const T = " ++ case[0] ++ "; const x: anyerror!T = error.Failed;\n    _, _ = x; return 0; }";
        try testing.expectError(error.TypeMismatch, s.begin(source, "start"));
        const d = s.diagnostic.?;
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings("type 'anyerror!" ++ case[0] ++ "' cannot be destructured", d.reason.lowering);
        try testing.expectEqual(12, d.location.column);
        try testing.expectEqual(case[1], d.notes.len);
        try testing.expectEqual(10, d.notes[0].location.column);
        try testing.expectEqualStrings("result destructured here", d.notes[0].message);
        if (case[1] == 2) try testing.expectEqualStrings("consider using 'try', 'catch', or 'if'", d.notes[1].message);
    }
}

test "destructure reports the inferred comptime field after a discard" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    var t = true;
        \\    _ = &t;
        \\    _, const a = if (t) .{ 1, .a } else .{ 2, .b };
        \\    _ = a;
        \\    return 0;
        \\}
    , "start"));
    try testing.expectEqualStrings("value with comptime-only type '@EnumLiteral()' depends on runtime control flow", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(8, s.diagnostic.?.location.column);
}

test "destructure validates arity before discards, destination types and comptime inputs" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn main() u8 { ";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "_, _, _ = [_]u8{1,2}; return 0; }", "main"));
    try testing.expect(s.diagnostic.?.reason == .lowering);
    try testing.expectEqualStrings("expected 3 elements for destructure, found 2", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const a, _ = [_]u8{1,2,3}; return a; }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const a, _ = @as(u8, 1); return a; }", "main"));
    try testing.expectEqualStrings("type 'u8' cannot be destructured", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "const a: u8, _ = .{256, 2}; return a; }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const a, _ = .{1, error.Oops}; return a; }", "main"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "var a:u8 = 1; comptime var x, const y = .{a, 2}; x += y; a += 1; return x; }", "main"));
    try tests.checkSource(&s, prefix ++ "comptime var a, var b = .{2, 5}; comptime { a += b; b *= 3; } return a + b; }", "main", 22);
    try tests.checkSource(&s, prefix ++ "comptime { const a, var b = .{2, 5}; b += a; if (b != 7) unreachable; } return 1; }", "main", 1);
}

test "tuple type identity and layout follow edits to the declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\export fn main() u16 {
        \\    const t = T{ 9, 23 };
        \\    if (@TypeOf(t) != T) return 0;
        \\    if (T == struct { u8, u32 }) return @offsetOf(T, "1");
        \\    return @sizeOf(T);
        \\}
    ;
    try tests.checkSource(&s, "const T = @Tuple(&.{ u8, u32 });" ++ source, "main", 4);
    try tests.checkSource(&s, "const T = struct { u8, u64 };" ++ source, "main", 16);
}

test "concatenated type fields preserve the runtime field snapshot and address" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(t: anytype) u8 {
        \\    if (t.len != 4 or t[0] != u8 or t[2] != noreturn or !t[3]) return 0;
        \\    return t[1];
        \\}
        \\export fn main() u8 {
        \\    var n: u8 = 42;
        \\    const t = .{u8} ++ .{n} ++ .{ noreturn, true };
        \\    if (&t.@"1" == &n) return 0;
        \\    n = 7;
        \\    return read(t);
        \\}
    , "main", 42);
}

test "tuple coercion widens runtime fields and retains comptime defaults" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn number() u8 { return 7; }
        \\export fn main() i16 {
        \\    const T = struct { i16, comptime i16 = -10 };
        \\    const info = @typeInfo(T).@"struct";
        \\    if (!info.field_attrs[1].@"comptime") return 0;
        \\    if (info.field_types[0] != i16) return 0;
        \\    const a = T{ 20 };
        \\    const b = .{ number(), -10 };
        \\    const c: T = b;
        \\    return a[0] + a[1] + c[0];
        \\}
    , "main", 17);
}

test "tuple parameters coerce saved and literal fields in order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = @Tuple(&.{ u8, u16 });
        \\fn diff(x: Pair) u16 { return x[1] - x[0]; }
        \\fn forward(x: struct { u8, u16 }) u16 { return diff(x); }
        \\fn number() u8 { return 31; }
        \\export fn main() u16 {
        \\    const T = @Tuple(&.{ u8, u16 });
        \\    const S = struct {
        \\        fn read(x: T) u16 { return forward(x); }
        \\    };
        \\    const src = .{ 7, number() };
        \\    return S.read(src) + S.read(.{ 3, 300 });
        \\}
    , "main", 321);
}

test "generic tuple forwarding keeps both integer words and signedness" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(t: anytype) u8 {
        \\    if (@TypeOf(t) != struct { u128, i128 }) return 5;
        \\    if (@TypeOf(t[0]) != u128 or @TypeOf(t[1]) != i128) return 1;
        \\    if (t[0] != 0x8123456789abcdef_0123456789abcdef) return 2;
        \\    if (t[1] != -0x123456789abcdef0_fedcba9876543210) return 3;
        \\    return 42;
        \\}
        \\fn forward(t: anytype) u8 { return read(t); }
        \\fn pack(a: u128, b: i128) u8 {
        \\    const t = .{a, b};
        \\    if (t[0] != a or t[1] != b) return 4;
        \\    return forward(t);
        \\}
        \\export fn answer() u8 { return pack(0x8123456789abcdef_0123456789abcdef, -0x123456789abcdef0_fedcba9876543210); }
    , "answer", 42);
}

test "generic tuple forwarding keeps extended float types and payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(t: anytype) u8 {
        \\    if (@TypeOf(t[0]) != f80 or @TypeOf(t[1]) != f128) return 1;
        \\    if (@as(u80, @bitCast(t[0])) != 0x8000_0000000000000000) return 2;
        \\    if (@as(u128, @bitCast(t[1])) != 0x7fff800000000001_0123456789abcdef) return 3;
        \\    return 42;
        \\}
        \\fn forward(t: anytype) u8 { return read(t); }
        \\fn pack(a: f80, b: f128) u8 { return forward(.{a, b}); }
        \\export fn answer() u8 { return pack(-0.0, @bitCast(@as(u128, 0x7fff800000000001_0123456789abcdef))); }
    , "answer", 42);
}

test "fixed tuple identity includes the high word and floating zero sign" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(t: anytype) u8 {
        \\    if (@TypeOf(t) != @TypeOf(.{@as(u128, 0x8000000000000000_0000000000000001), @as(f80,-0.0)})) return 1;
        \\    if (@TypeOf(t) == @TypeOf(.{@as(u128, 1), @as(f80,-0.0)})) return 2;
        \\    if (@TypeOf(t) == @TypeOf(.{@as(u128, 0x8000000000000000_0000000000000001), @as(f80,0.0)})) return 3;
        \\    return 42;
        \\}
        \\export fn answer() u8 { return read(.{@as(u128, 0x8000000000000000_0000000000000001), @as(f80,-0.0)}); }
    , "answer", 42);
}

test "tuple variable keeps a fixed record beside a runtime field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn number() u8 { return 31; }
        \\export fn main() usize {
        \\    const Bytes = struct { tag: u8, id: usize };
        \\    var tmp = .{ .id = number(), .name = Bytes{ .id = 20, .tag = 5 } };
        \\    tmp.id += 1;
        \\    if (@sizeOf(@TypeOf(tmp)) != 1) return 0;
        \\    const copy: @TypeOf(tmp) = .{ .id = tmp.id };
        \\    return copy.id - copy.name.id + tmp.name.tag;
        \\}
    , "main", 17);
}

test "tuple record with a runtime field has storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn number() u8 { return 31; }
        \\export fn main() usize {
        \\    const Bytes = struct { id: usize };
        \\    var tmp = .{ .id = 7, .name = Bytes{ .id = number() } };
        \\    _ = &tmp;
        \\    if (@sizeOf(@TypeOf(tmp)) != @sizeOf(Bytes)) return 0;
        \\    return tmp.name.id - tmp.id;
        \\}
    , "main", 24);
}

test "tuple pointer to a comptime variable follows writes without fixing the field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\export fn main() u8 {
        \\    comptime var a: u8 = 3;
        \\    const tuple = .{&a};
        \\    comptime check(@TypeOf(tuple) == struct { *u8 });
        \\    a = 19;
        \\    comptime check(tuple[0].* == 19);
        \\    return tuple[0].*;
        \\}
    , "main", 19);
}

test "anonymous initializers keep field names, fixed values and auto layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() i32 {
        \\    const T = @TypeOf(.{ .foo = @as(i32, 1), .bar = @as(i32, 2) });
        \\    var a = T{ .bar = 2, .foo = 1 };
        \\    _ = &a;
        \\    return a.bar - a.foo;
        \\}
    , "main", 1);
    try tests.checkSource(&s,
        \\export fn main() u32 {
        \\    var x: u32 = 15;
        \\    var y: u8 = 7;
        \\    _ = .{ &x, &y };
        \\    const T = @TypeOf(.{ .foo = @as(i32, -1234), .len = y, .bar = x });
        \\    var a: T = .{ .bar = x + 1, .len = y };
        \\    a.bar += 1;
        \\    if (a.foo != -1234 or @offsetOf(T, "len") != 4 or @offsetOf(T, "bar") != 0) return 0;
        \\    const U = @TypeOf(a);
        \\    if (@sizeOf(U) != 8 or @offsetOf(U, "len") != 4 or @offsetOf(U, "bar") != 0) return 0;
        \\    const b: U = .{ .bar = a.bar, .len = y };
        \\    if (b.foo != -1234) return 0;
        \\    return a.bar + a.len;
        \\}
    , "main", 24);
    const prefix = "export fn main() u8 { const T = @TypeOf(.{ .x = @as(u8, 7) }); const a = T{";
    const suffix = "}; return a.x; }";
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ ".x = 8" ++ suffix, "main"));
    try testing.expectError(error.MissingMember, s.compile(prefix ++ ".y = 7" ++ suffix, "main"));
}

test "saved aggregates retain declaration identity across assignment edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const A = struct { n: u8 };
        \\const B = struct { n: u8 };
        \\export fn main() u8 { const a = A{ .n = 37 }; const b = @as(
    ;
    const tail = ", a); return b.n; }";
    try tests.checkSource(&s, head ++ "A" ++ tail, "main", 37);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "B" ++ tail, "main"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("expected type 'root.B', found 'root.A'", d.reason.lowering);
    try testing.expectEqual(1, d.notes[0].location.line);
    try testing.expectEqual(2, d.notes[1].location.line);
    const anon = "export fn main() u8 { const a = .{ .n = @as(u8, 37) }; ";
    try testing.expectError(error.TypeMismatch, s.begin(anon ++ "const c = .{ .n = @as(u8, 37) }; const b = @as(@TypeOf(a), c); return b.n; }", "main"));
    try tests.checkSource(&s, anon ++ "const b = @as(@TypeOf(a), a); return b.n; }", "main", 37);
}

test "tuple initialization checks even unread fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn main() u8 { const t = struct { u8, u8 }{";
    const suffix = "}; return t[0]; }";
    try testing.expectError(error.ArrayLengthMismatch, s.compile(prefix ++ "1" ++ suffix, "main"));
    try testing.expectError(error.ArrayLengthMismatch, s.compile(prefix ++ "1,2,3" ++ suffix, "main"));
    try testing.expectError(error.OutOfRange, s.compile(prefix ++ "1,256" ++ suffix, "main"));
    try testing.expectError(error.TypeMismatch, s.compile("export fn main() u8 { const t = struct { u8, comptime u8 = 1 }{ 2, 3" ++ suffix, "main"));
    const body = "var x: u32 = 7; _ = &x; const T = @TypeOf(.{ 13, x }); var t = T{";
    const end = "}; _ = &t; }";
    const runtime = "export fn main() void { " ++ body;
    _ = try s.request("root.zig", null);
    try testing.expectError(error.ArrayLengthMismatch, s.supply(runtime ++ end));
    _ = try s.request("root.zig", null);
    try testing.expectError(error.IndexOutOfBounds, s.supply(runtime ++ ".@\"0\" = 13, .@\"2\" = 5, .@\"1\" = 7" ++ end));
    try testing.expectEqualStrings("index '2' out of bounds of tuple 'struct { comptime comptime_int = 13, u32 }'", s.diagnostic.?.reason.lowering);
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply("comptime { " ++ body ++ end));
}

test "tuple literal indices must be static and in range" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn main() u8 { return .{ true, @as(u8, 9) }[";
    try testing.expectError(error.IndexOutOfBounds, s.compile("export fn main() u8 { return .{}[0]; }", "main"));
    try testing.expectError(error.IndexOutOfBounds, s.compile(prefix ++ "2]; }", "main"));
    try testing.expectError(error.IndexOutOfBounds, s.compile(prefix ++ "-1]; }", "main"));
    try testing.expectError(error.RuntimeArgument, s.compile("fn index() usize { return 1; }" ++ prefix ++ "index()]; }", "main"));
}

test "byte-aligned many pointers count whole words from an unaligned address" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn words(xs: []const u8, first: usize, seed: u32) u32 {
        \\    var sum = seed;
        \\    for (@as([*]align(1) const u32, @ptrCast(xs.ptr))[first..xs.len >> 2]) |word| sum +%= word;
        \\    return sum;
        \\}
        \\export fn probe(off: usize, len: usize, first: usize, seed: u32) u32 {
        \\    return words("0123456789abcdef"[off..off+len], first, seed);
        \\}
        \\export fn main() u32 { return probe(1, 11, 0, 7); }
    ;
    try s.begin(source, "main");
    var frames: [2]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    const data = "0123456789abcdef";
    for (0..4) |off| for (0..13) |len| for (0..2) |first| {
        const seed = std.math.maxInt(u32) - @as(u32, @intCast(len));
        const result = graph.execute(&.{ off, len, first, seed }, &frames, &scratch, .{ .blocks = 64 }, &mem);
        if (first > len / 4) {
            try testing.expectError(error.OutOfBounds, result);
            continue;
        }
        var expected = seed;
        for (first..len / 4) |i| expected +%= std.mem.readInt(u32, data[off + 4 * i ..][0..4], .little);
        try testing.expectEqual(expected, try result);
    };
}

test "many pointer casts count complete destination elements and drop sentinel guarantees" {
    var s = Session.init(gpa);
    defer s.deinit();
    const words =
        \\export fn main() u32 {
        \\    const xs: []const u8 = "abcdef";
        \\    const p: [*]align(1) const u32 = @ptrCast(xs);
    ;
    try tests.checkSource(&s, words ++ "return p[0]; }", "main", 0x64636261);
    try testing.expectError(error.IndexOutOfBounds, s.begin(words ++ "return p[1]; }", "main"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(words ++ "return p[1..2][0]; }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin("fn word(p: [*]const u32) u32 { return p[0]; }" ++ words ++ "return word(p); }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn terminated(p: [*:0]const u8) u8 { return p[0]; }
        \\export fn main() u8 {
        \\    const xs: [:0]const u8 = "abc";
        \\    const p: [*]const u8 = @ptrCast(xs);
        \\    return terminated(p);
        \\}
    , "main"));
}

test "many pointer views preserve const and alignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    const start = "fn read(xs: []const u8) u32 { const p = @as(";
    const end = ", @ptrCast(xs.ptr)); return p[0]; } export fn main() u32 { return read(\"abcd\"); }";
    try tests.checkSource(&s, start ++ "[*]align(1) const u16" ++ end, "main", 0x6261);
    try testing.expectError(error.TypeMismatch, s.compile(start ++ "[*]align(1) u32" ++ end, "main"));
    try testing.expectError(error.TypeMismatch, s.compile(start ++ "[*]align(2) const u32" ++ end, "main"));
    try testing.expectError(error.TypeMismatch, s.compile(start ++ "[*]const u32" ++ end, "main"));
    try testing.expectError(error.TypeMismatch, s.compile(
        \\fn read(xs: []const u8) []const u32 { return @as([*]align(1) const u32, @ptrCast(xs.ptr))[0..xs.len >> 2]; }
        \\export fn main() usize { return read("abcd").len; }
    , "main"));
    const view = "fn view(p: [*]const u8) []const u8 { return p[0..1]; }";
    try tests.checkSource(&s, view ++ "export fn main() usize { return view(\"abc\").len; }", "main", 1);
    try tests.checkCompileOnly(&s, view ++
        \\fn bad() []const u8 { const data = [_]u8{1}; const xs: []const u8 = &data; return view(xs.ptr); }
        \\export fn main() usize { return bad().len; }
    , "main");
}

test "mixed concatenation snapshots both sides before repeating the row" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\var calls: u8 = 0;
        \\fn next() u8 { calls += 1; return calls; }
        \\export fn main() u16 {
        \\    var middle = [2]u16{ next(), next() };
        \\    const row = .{next()} ++ middle ++ .{next()};
        \\    middle[0] = 9;
        \\    var rows: [2][4]u16 = @splat(row);
        \\    rows[0][2] = 8;
        \\    if (calls != 4 or row.len != 4 or rows[1][2] != 2) return 0;
        \\    return row[0] * 1000 + row[1] * 100 + rows[0][2] * 10 + row[3];
        \\}
    ;
    try tests.checkSource(&s, source, "main", 3184);
    try run(&s, source, .{ .exited = 3184 % 256 });
}

test "enum concatenation coerces tuple fields at their use and preserves sparse tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const E = enum(u8) { a=5, b=37 };\nexport fn start() u8 { const a = [_]E{.a}; ";
    const tail = "; return @backingInt(c[0]) + @backingInt(c[1]); }";
    try tests.checkSource(&s, head ++ "const b = .{.b}; const c = a ++ b" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "const c = .{.b} ++ a" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "const c = a ++ [_]E{.b}" ++ tail, "start", 42);
    inline for (.{
        .{ "_ = a ++ .{.a,.bad};", 16 },
        .{ "_ = .{.bad} ++ a;", 8 },
        .{ "const b = .{.bad};\n_ = a ++ b;", 10 },
    }) |case| {
        try testing.expectError(error.MissingMember, s.begin(head ++ "\n" ++ case[0] ++ " return 0; }", "start"));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings("no field named 'bad' in enum 'root.E'", d.reason.lowering);
        try testing.expectEqual(case[1], d.location.column);
        try testing.expectEqualStrings("enum declared here", d.notes[0].message);
        try testing.expectEqual(1, d.notes[0].location.line);
    }
}

test "concatenation resolves array peers by type even when every value fits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn start() u8 { const a = [_]comptime_int{2}; ";
    try tests.checkSource(&s, head ++ "const c = a ++ [_]comptime_int{40}; return c[0] + c[1]; }", "start", 42);
    try tests.checkSource(&s, head ++ "const c = .{@as(u8,42)} ++ a; return c[0]; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const b = [_]u8{40};\n_ = a ++ b; return 0; }", "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("incompatible types: 'comptime_int' and 'u8'", d.reason.lowering);
    try testing.expectEqual(7, d.location.column);
    try testing.expectEqual(5, d.notes[0].location.column);
    try testing.expectEqual(10, d.notes[1].location.column);
    try tests.checkSource(&s, "const a = [_]u8{1} ++ [_]u8{2}; export fn start() usize { return @sizeOf(@TypeOf(a)); }", "start", 2);
    try testing.expectError(error.TypeMismatch, s.begin("const n:u16 = 1; const a = \"x\" ++ n; export fn start() usize { return @sizeOf(@TypeOf(a)); }", "start"));
    try testing.expectEqualStrings("expected indexable; found 'u16'", s.diagnostic.?.reason.lowering);
}

test "array defaults check the field shape and array children require types" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const T = struct {\ndata:[2]u8 = .{";
    const tail = "} }; export fn start() u8 { _ = T{}; return 42; }";
    try tests.checkSource(&s, head ++ "1,2" ++ tail, "start", 42);
    try testing.expectError(error.ArrayLengthMismatch, s.begin(head ++ "1,2,3" ++ tail, "start"));
    try testing.expectEqualStrings("expected 2 array elements; found 3", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(2, s.diagnostic.?.location.line);
    try testing.expectError(error.TypeMismatch, s.begin("fn make(_:u8) u32 { return 42; } export fn start() u8 { _ = [3]make; return 0; }", "start"));
    try testing.expectEqualStrings("expected type 'type', found 'fn (u8) u32'", s.diagnostic.?.reason.lowering);
}

test "integer concatenation widens each side and owns the converted sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\export fn main() u8 {
        \\    var a = [2:-1]i8{ -128, 127 };
        \\    var b = [1:-1]i32{-70000};
        \\    var c = [2:255]u8{ 128, 254 };
        \\    const signed = &a ++ &b;
        \\    const mixed = b ++ c;
        \\    a[0] = 1;
        \\    b[0] = 2;
        \\    c[1] = 3;
        \\    if (@TypeOf(signed) != *const [3:-1]i32 or @TypeOf(mixed) != [3]i32) return 1;
        \\    const ptr: [*]const i32 = signed;
        \\    if (ptr[0] != -128 or ptr[1] != 127 or ptr[2] != -70000 or ptr[3] != -1) return 2;
        \\    if (mixed[0] != -70000 or mixed[1] != 128 or mixed[2] != 254) return 3;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, source, "main", 42);
    try run(&s, source, .{ .exited = 42 });
    try testing.expectError(error.UnsupportedMixedSign, s.begin(
        \\export fn main() u8 {
        \\    const a = [1]i8{-1} ++ [1]u8{255};
        \\    return a.len;
        \\}
    , "main"));
}

test "optional extern union keeps its final byte beyond the most aligned member" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    const U = extern union { head: extern struct { n: u32 }, bytes: [11]u8 };
        \\    var a: ?U = .{ .bytes = @splat(37) };
        \\    _ = &a;
        \\    if (a == null) return 1;
        \\    return a.?.bytes[10];
        \\}
    , "main", 37);
}

test "direct C union expansion preserves the double and checks inactive fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn main() u8 {
        \\    const N = struct {
        \\        const Header = extern struct { n: c_int };
        \\        const U = extern union { d: f64, header: Header, other:
    ;
    const tail =
        \\        };
        \\        fn copy(arg: U) callconv(.c) U { var u = arg; _ = &u; return u; }
        \\    };
        \\    var v = N.U{ .d = 1.25 };
        \\    v = N.copy(N.U{ .d = -9.75 });
        \\    return if (v.d == -9.75) 41 else 0;
        \\}
    ;
    try run(&s, head ++ "c_long" ++ tail, .{ .exited = 41 });
    inline for (.{ "f32", "u128", "[8]u8" }) |field| {
        try testing.expectError(error.UnsupportedSignature, s.begin(head ++ field ++ tail, "main"));
    }
}

test "anonymous union parameters take a register-sized field by value" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() usize {
        \\    const S = struct {
        \\        fn read(u: extern union { x: usize, y: [2]usize }) usize { return u.x; }
        \\    };
        \\    var x: usize = 73;
        \\    _ = &x;
        \\    return S.read(.{ .x = x });
        \\}
    , "main", 73);
}

test "union array literals preserve padded payloads and nominal element types" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn read() u8 {
        \\    const U = extern union { word: u32, bytes: [5]u8 };
        \\    var a = [2]U{ .{ .bytes = @splat(17) }, U{ .word = 53 } };
        \\    _ = &a;
        \\    if (a[1].word != 53) return 0;
        \\    return a[0].bytes[4];
        \\}
        \\export fn main() u8 { return read() + comptime read(); }
    ;
    try tests.checkSource(&s, source, "main", 34);
    try testing.expectError(error.Uninitialized, s.begin(
        \\fn read() u8 {
        \\    const U = extern union { word: u32, bytes: [5]u8 };
        \\    var a = [_]U{ .{ .word = 53 }, .{ .bytes = @splat(17) } };
        \\    _ = &a;
        \\    return a[0].bytes[4];
        \\}
        \\export fn main() u8 { return comptime read() + 1; }
    , "main"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn main() u8 {
        \\    const U = extern union { word: u32 };
        \\    const V = extern union { word: u32 };
        \\    var a = [_]U{V{ .word = 53 }};
        \\    _ = &a;
        \\    return 0;
        \\}
    , "main"));
}

test "nested union reads snapshot the active payload before array replacement" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read() u8 {
        \\    const B = union(enum) { big: u16, small: u8 };
        \\    const A = union(enum) { other: u8, inner: B };
        \\    var a = [_]A{ .{ .other = 11 }, A{ .inner = B{ .small = 29 } } };
        \\    const b = a[1].inner;
        \\    a[1] = A{ .other = 4 };
        \\    return b.small + a[0].other + a[1].other;
        \\}
        \\export fn main() u8 { return read() + comptime read(); }
    , "main", 88);
}

test "array peers snapshot union tuple payloads in order" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const U = union { n: u8, flag: bool, text: []const u8 };
        \\fn read() u8 {
        \\    var x: U = .{ .n = 7 };
        \\    const t = .{ x, U{ .flag = true }, U{ .text = "AB" } };
        \\    x.n = 9;
        \\    const a: [3]U = t;
        \\    if (!a[1].flag) return 1;
        \\    return a[0].n + a[2].text[1];
        \\}
        \\export fn main() u8 { return read() + comptime read(); }
    ;
    try tests.checkSource(&s, source, "main", 146);
    try run(&s, source, .{ .exited = 146 });
}

test "array peers preserve slice order and snapshot runtime storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\export fn main() u8 {
        \\    var a = [1]u8{7};
        \\    const b = (comptime @as([]const u8, &.{2, 3})) ++ &a;
        \\    const c = &a ++ (comptime @as([]const u8, &.{4}));
        \\    a[0] = 9;
        \\    return b[0] + b[1]*2 + b[2]*3 + c[0]*4 + c[1]*5;
        \\}
    ;
    try tests.checkSource(&s, source, "main", 77);
    try run(&s, source, .{ .exited = 77 });
}

test "array peers widen undefined tuple fields without reading them" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read() u16 {
        \\    const prefix = .{ undefined, 3 };
        \\    var a = prefix ++ [1]u16{7} ++ .{ @as(u8, undefined), 5 };
        \\    a[0] = 2;
        \\    a[3] = 4;
        \\    return a[0] + a[1]*2 + a[2]*3 + a[3]*4 + a[4]*5;
        \\}
        \\export fn main() u16 { return read() + comptime read(); }
    , "main", 140);
    try tests.checkSource(&s,
        \\fn read() u64 {
        \\    var a = @as(struct { u16, u32 }, undefined) ++ [1]u64{7} ++ @as(struct { u8 }, undefined);
        \\    a[0] = 1;
        \\    a[1] = 2;
        \\    a[3] = 4;
        \\    return a[0] + a[1]*2 + a[2]*3 + a[3]*4;
        \\}
        \\export fn main() u64 { return read() + comptime read(); }
    , "main", 84);
    try testing.expectError(error.Uninitialized, s.begin(
        \\fn read() u64 {
        \\    const a = [1]u64{7} ++ @as(struct { u8 }, undefined);
        \\    return a[1] + 1;
        \\}
        \\export fn main() u64 { return comptime read(); }
    , "main"));
}

test "array peers distinguish present zero from null on either side" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    const a = [1]u8{0} ++ [1]?u16{null} ++ [1]u16{37};
        \\    if (a[0].? != 0 or a[1] != null) return 1;
        \\    return @intCast(a[2].?);
        \\}
    , "main", 37);
}

test "typed concatenation checks length and owns its initializer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var a: [3]u8 = [1]u8{1} ++ [2]u8{ 2, 3 };
        \\    a[1] = 7;
        \\    return a[0] + a[1] * 10 + a[2];
        \\}
    , "main", 74);
    try testing.expectError(error.ArrayLengthMismatch, s.begin(
        \\export fn main() u8 {
        \\    const a: [2]u8 = [1]u8{1} ++ [2]u8{ 2, 3 };
        \\    return a[0];
        \\}
    , "main"));
}

test "concatenated undefined storage can be initialized on either side" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read() u8 {
        \\    var a = @as([1]u8, undefined) ++ [1]u8{2} ++ @as([2]u8, undefined);
        \\    a[0] = 1;
        \\    a[2] = 3;
        \\    a[3] = 4;
        \\    return a[0] + a[1] * 10 + a[2] + a[3];
        \\}
        \\export fn main() u8 { return read() + comptime read(); }
    , "main", 56);
}

test "array splats own their elements before copying and concatenation" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() usize {
        \\    const a: [3]u8 = @splat(5);
        \\    var b = a;
        \\    b[2] = 3;
        \\    const str = @as([9]u8, @splat(a[2])) ++ "\xc0";
        \\    return str.len + str[0] + str[8] + str[9] + str[10] + b[2];
        \\}
    , "main", 10 + 5 + 5 + 192 + 0 + 3);
}

test "splat row literals retain both array dimensions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn score(n: u16) usize {
        \\    const rows: [3][2]u16 = @splat(.{ 17, n });
        \\    return rows.len * 100 + rows[1].len * 10 + rows[2][1];
        \\}
        \\export fn start() usize { return score(513); }
    , "start", 833);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() usize {
        \\    const rows: [3][2]u8 = @splat(.{ 1, 2, 3 });
        \\    return rows.len;
        \\}
    , "start"));
}

test "constant splat row literals concatenate in byte order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const rows: [2][3]u8 = @splat(.{ 'a', '.', 'Z' });
        \\    const bytes: []const u8 = @ptrCast(&rows);
        \\    const text = bytes ++ "!";
        \\    for ("a.Za.Z!", 0..) |c, i| if (text[i] != c) return i;
        \\    return text.len;
        \\}
    , "start", 7);
}

test "a labeled slice argument concatenates a byte view of constant splat rows" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn score(s: []const u8) usize { return s.len + s[0] + s[3] + s[4] + s[6]; }
        \\export fn start() usize {
        \\    return score(blk: {
        \\        const part = "ab";
        \\        const buf: [3][part.len]u8 = @splat(part.*);
        \\        const s: []const u8 = @ptrCast(&buf);
        \\        break :blk s ++ "!";
        \\    });
        \\}
    , "start", 7 + 'a' + 'b' + 'a' + '!');
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\fn read(part: *const [2]u8) u8 {
        \\    const buf: [3][2]u8 = @splat(part.*);
        \\    const s: []const u8 = @ptrCast(&buf);
        \\    const v = s ++ "b";
        \\    return v[2];
        \\}
        \\export fn start() u8 { return read("ab"); }
    , "start"));
}

test "array splats resolve a local method's captured record parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u16 {
        \\    const Pair = struct { x: u16, y: u8 };
        \\    const S = struct {
        \\        fn sum(pair: Pair) u16 {
        \\            const a: [3]Pair = @splat(pair);
        \\            var total: u16 = 0;
        \\            for (a) |v| total += v.x + v.y;
        \\            return total;
        \\        }
        \\    };
        \\    if (comptime S.sum(.{ .x = 401, .y = 2 }) != 1209) return 1;
        \\    return S.sum(.{ .x = 23, .y = 4 });
        \\}
    , "main", 81);
}

test "returned array fields splat aligned records with nullable links" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Entry = struct {
        \\    _: void align(64) = {},
        \\    next: ?*Entry,
        \\    count: usize,
        \\};
        \\const Pool = struct { entries: [3]Entry, len: usize };
        \\fn make(n: usize) Pool {
        \\    return .{ .entries = @splat(.{ .next = null, .count = n }), .len = n };
        \\}
    ;
    try tests.checkSource(&s, head ++
        \\export fn start() u8 {
        \\    const p = make(14);
        \\    if (p.entries[1].next != null) return 1;
        \\    return @intCast(p.entries[0].count + p.entries[2].count + p.len);
        \\}
    , "start", 42);
    try tests.checkSource(&s, head ++
        \\const State = struct { marker: usize, pool: Pool };
        \\const Context = struct { state: *State };
        \\fn install(ctx: Context) void { ctx.state.pool = make(14); }
        \\export fn start() u8 {
        \\    var state: State = undefined;
        \\    state.marker = 3;
        \\    install(.{ .state = &state });
        \\    if (state.pool.entries[1].next != null) return 1;
        \\    return @intCast(state.pool.entries[0].count + state.pool.entries[2].count + state.pool.len + state.marker);
        \\}
    , "start", 45);
    const store = head ++
        \\const Context = struct { state: *State };
        \\const State = struct { pool: Pool };
        \\export fn start() usize {
        \\    var state: State = undefined;
        \\    install(.{ .state = &state });
        \\    return state.pool.len;
        \\}
        \\fn install(ctx: Context) void {
        \\    var entry = Entry{ .next = null, .count = 2 };
        \\    ctx.state.pool = borrow(&entry);
        \\}
        \\fn borrow(p: *Entry) Pool {
    ;
    try tests.checkSource(&s, store ++ "return make(p.count); }", "start", 2);
    try tests.checkSource(&s, store ++
        \\    return .{ .entries = @splat(.{ .next = p, .count = 1 }), .len = p.count };
        \\}
    , "start", 2);
}

test "record splats copy empty and local slices alongside undefined fields" {
    const head =
        \\const Msg = struct {
        \\    data: []u8,
        \\    control: []u8,
        \\    flags: Flags,
        \\    n: u8,
        \\    const Flags = packed struct(u8) { bits: u8 };
        \\    pub const init: Msg = .{ .data = undefined, .control = &.{}, .flags = undefined, .n = 5 };
        \\};
        \\export fn start() u8 {
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++
        \\    var a: [3]Msg = @splat(.init);
        \\    a[1].n = 32;
        \\    if (a[0].control.len != 0 or a[2].control.len != 0) return 1;
        \\    return a[0].n + a[1].n + a[2].n;
        \\}
    , "start", 42);
    try tests.checkSource(&s, head ++
        \\    var bytes = [_]u8{42};
        \\    const a: [3]Msg = @splat(Msg{ .data = undefined, .control = &bytes, .flags = undefined, .n = 5 });
        \\    return a[2].control[0];
        \\}
    , "start", 42);
}

test "empty splats keep operand effects and expose the sentinel through a generic many pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn bump(p: *u8) u8 { p.* += 1; return p.*; }
        \\fn empty(comptime T: type, comptime end: T) T {
        \\    var x: T = undefined;
        \\    x = undefined;
        \\    const a: [0:end]T = @splat(x);
        \\    const p: [*]const T = &a;
        \\    const v = comptime p[0];
        \\    return v;
        \\}
        \\fn repeat(comptime T: type, x: T, comptime end: T) T {
        \\    const a: [3:end]T = @splat(x);
        \\    const p: [*]const T = &a;
        \\    return p[0] + p[2] + p[3];
        \\}
        \\export fn main() u16 {
        \\    var n: u8 = 3;
        \\    const a: [0:19]u8 = @splat(bump(&n));
        \\    const b: [0]u8 = @splat(bump(&n));
        \\    if (a[0] != 19 or b.len != 0) return 1;
        \\    if (n != 5 or empty(u16, 371) != 371) return 2;
        \\    if (comptime empty(u16, 217) != 217) return 3;
        \\    return repeat(u16, 23, 613);
        \\}
    , "main", 659);
    const prefix = "export fn main() u16 { var x: u16 = undefined; x = undefined; ";
    try testing.expectError(error.NarrowingReturn, s.begin(prefix ++ "const a: [0:7]u8 = @splat(x); return a[0]; }", "main"));
}

test "nullable pointer splats keep the sentinel separate from the repeated address" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime T: type, x: T, comptime end: T) bool {
        \\    const a: [3:end]T = @splat(x);
        \\    const p: [*]const T = &a;
        \\    var unused: T = undefined;
        \\    unused = undefined;
        \\    const b: [0:end]T = @splat(unused);
        \\    const q: [*]const T = &b;
        \\    if (comptime q[0] != null) return false;
        \\    if (!@inComptime() and @intFromPtr(p[0]) != 0x3210) return false;
        \\    return p[0] == x and p[1] == x and p[2] == x and p[3] == null;
        \\}
        \\fn run() bool { return check(?*anyopaque, @ptrFromInt(0x3210), null); }
        \\fn bump(n: *usize) usize { n.* += 1; return n.*; }
        \\export fn main() u8 {
        \\    if (!run()) return 1;
        \\    if (comptime !run()) return 2;
        \\    var n: usize = 100;
        \\    const c: [0:null]?*anyopaque = @splat(@ptrFromInt(bump(&n)));
        \\    if (n != 101 or c[0] != null) return 3;
        \\    const d: [2:null]?*anyopaque = @splat(@ptrFromInt(bump(&n)));
        \\    if (n != 102 or @intFromPtr(d[0]) != 102 or @intFromPtr(d[1]) != 102 or d[2] != null) return 4;
        \\    return 42;
        \\}
    , "main", 42);
}

test "bool array membership tracks both splat values and byte endpoints" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn duplicate(chars: []const u8) u8 {
        \\    var seen: [256]bool = @splat(false);
        \\    var free: [256]bool = @splat(true);
        \\    for (chars) |c| {
        \\        if (seen[c] == free[c]) return 2;
        \\        if (seen[c]) return 1;
        \\        seen[c] = true;
        \\        free[c] = false;
        \\    }
        \\    return 0;
        \\}
        \\export fn main() u8 { return comptime duplicate(
    ;
    try tests.checkSource(&s, prefix ++ "\"\\xff\\x00ab\"); }", "main", 0);
    try tests.checkSource(&s, prefix ++ "\"\\xff\\x00ab\\xff\"); }", "main", 1);
}

test "bool array reads and writes check the logical length" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn at(i: usize) u8 { var a: [3]bool = @splat(true); ";
    const suffix = " } export fn main() u8 { return at(3); }";
    try tests.checkSource(&s, prefix ++ "a[i] = false; return @intFromBool(a[0]);" ++ suffix, "main", error.OutOfBounds);
    try tests.checkSource(&s, prefix ++ "a[0] = false; return @intFromBool(a[i]);" ++ suffix, "main", error.OutOfBounds);
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "a[3] = false; return @intFromBool(a[i]);" ++ suffix, "main"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "a[i] = false; return @intFromBool(a[3]);" ++ suffix, "main"));
}

test "sentinel storage survives edits without extending iteration" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn main() usize {
        \\    var n: usize = a.len;
        \\    for (a) |x| n += x;
        \\    return n + a[1..][1] + a[2..3][0] + @sizeOf([2:7]u16) + @bitSizeOf([2:7]u16);
        \\}
    ;
    try tests.checkSource(&s, "const a = [_:301]u16{3, 11};" ++ body, "main", 672);
    try tests.checkSource(&s, "const end = 9; const a: [2:end]u16 = .{3, 11};" ++ body, "main", 88);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.IndexOutOfBounds, s.compile("const a = [_]u16{3, 11};" ++ body, "main"));
}

test "explicit array elements give checked and truncating casts their width" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn pair(x: usize, y: u32) u8 {
        \\    const a = [2]u8{ @truncate(y), @intCast(x) };
        \\    return a[1] -% a[0];
        \\}
        \\export fn main() u8 { return pair(
    ;
    try tests.checkSource(&s, prefix ++ "255, 263); }", "main", 248);
    try run(&s, prefix ++ "256, 263); }", .{ .signal = .ILL });
}

test "aligned local arrays keep their address, stride and sentinel across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn main() u8 { var a: [3:0]u8 align(";
    const body =
        \\) = .{ 11, 22, 33 };
        \\    const xs: [:0]u8 = &a;
        \\    const tail: []u8 = a[1..3];
        \\    if (@intFromPtr(xs.ptr) % 16 != 0) return 1;
        \\    if (@intFromPtr(tail.ptr) != @intFromPtr(&a) + 1) return 2;
        \\    if (xs.len != 3 or tail.len != 2 or xs[3] != 0) return 3;
        \\    tail[1] = 42;
        \\    return a[2];
        \\}
    ;
    try run(&s, head ++ "16" ++ body, .{ .exited = 42 });
    const borrow = ") = .{ 11, 22, 33 }; const xs: []align(8) u8 = &a; return xs[1]; }";
    try run(&s, head ++ "8" ++ borrow, .{ .exited = 22 });
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "4" ++ borrow, "main"));
    try testing.expectError(error.OutOfRange, s.begin(head ++ "3" ++ body, "main"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(head ++ "4) = .{ 1, 2, 3 }; a[4] = 1; return 0; }", "main"));
    try run(&s, "export fn main() u8 { var a align(8) = [_]u8{1,2,3}; const xs: []align(8) u8 = &a; xs[0] = 42; return a[0]; }", .{ .exited = 42 });
}

test "aligned storage charges padding and the sentinel but no trailing padding" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ 4, 16, 2, 128, 4096 }) |alignment| {
        try s.begin("export fn main() usize { var a: [2:0]u8 align(" ++ std.fmt.comptimePrint("{d}", .{alignment}) ++ ") = .{ 1, 2 }; return @intFromPtr(&a) + a[2]; }", "main");
        var worker = std.heap.ArenaAllocator.init(gpa);
        defer worker.deinit();
        const job = (try s.next(worker.allocator())).?;
        const scratch = try worker.allocator().alloc(u64, job.input.values.len);
        // Address 1 is occupied. The next aligned address is alignment.
        var cells: [alignment + 2]memory.Cell = undefined;
        var short = memory.Memory.init(cells[0 .. cells.len - 1]);
        _ = try short.alloc(1, 1);
        try testing.expectError(error.Exhausted, job.input.executeMemory(&.{}, &.{}, scratch, 1, &short, &.{}));
        var mem = memory.Memory.init(&cells);
        _ = try mem.alloc(1, 1);
        try testing.expectEqual(alignment, try job.input.executeMemory(&.{}, &.{}, scratch, 1, &mem, &.{}));
        s.cancel();
    }
}

test "local sentinel is populated after runtime elements and writable at len" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn at(x: u16, i: usize) u16 {
        \\    var a: [1:37]u16 = .{x};
        \\    a[1] += 2;
        \\    return a[0] + a[i];
        \\}
        \\export fn main() u16 { return at(11,
    ;
    try tests.checkSource(&s, prefix ++ "1); }", "main", 50);
    try run(&s, prefix ++ "1); }", .{ .exited = 50 });
    try run(&s, prefix ++ "2); }", .{ .signal = .ILL });
}

test "sentinel slice calls and moves preserve logical lengths and the end byte" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn tail(xs: [:0]const u8) [:0]const u8 { return xs[1..]; }
        \\fn shift(xs: [:0]u8) usize {
        \\    @memset(xs, 9);
        \\    if (xs[xs.len] != 0) return 1;
        \\    @memmove(xs, "abc");
        \\    @memmove(xs[1..], xs[0..2]);
        \\    const v = tail(xs);
        \\    return xs.len + v.len + v[1] + v[v.len];
        \\}
        \\export fn main() usize {
        \\    var a = [_:0]u8{ 1, 2, 3 };
        \\    return shift(&a);
        \\}
    ;
    try tests.checkSource(&s, source, "main", 103);
    try run(&s, source, .{ .exited = 103 });
    const prefix = "fn at(xs: [:0]const u8, i: usize) u8 { return xs[i]; } export fn main() u8 { ";
    try run(&s, prefix ++ "return at(\"\", 0); }", .{ .exited = 0 });
    try run(&s, prefix ++ "return at(\"\", 1); }", .{ .signal = .ILL });
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const xs: []const u8 = \"a\"; return at(xs, 1); }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "return at(&[_:7]u8{1}, 1); }", "main"));
}

test "a writable byte view of an empty array aliases its sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn main() u8 { var a: [0:37]u8 = undefined; var bytes: *[";
    const suffix = "]u8 = @ptrCast(&a); bytes[0] = 37; return a[a.len]; }";
    try tests.checkSource(&s, prefix ++ "1" ++ suffix, "main", 37);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "2" ++ suffix, "main"));
    try testing.expectError(error.TypeMismatch, s.compile("export fn main() u8 { const a = [_:37]u8{}; var p: *[1]u8 = @ptrCast(&a); _ = &p; return p[0]; }", "main"));
}

test "extern array fields retain physical endpoints across copies and edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const T = extern struct { pre: u8, data: [0:";
    const body =
        \\]u8, post: u8 };
        \\export fn main() u8 {
        \\    const x = T{ .pre = 19, .data = .{}, .post = 71 };
        \\    var y = x;
        \\    const bytes = @as(*const [@sizeOf(T)]u8, @ptrCast(&y));
        \\    if (bytes.len != 3 or bytes[0] != 19 or bytes[2] != 71) return 1;
        \\    if (y.data.len != 0 or y.data[0] != bytes[1]) return 2;
        \\    return bytes[1];
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "37" ++ body, "main", 37);
    try tests.checkSource(&s, prefix ++ "89" ++ body, "main", 89);
    try testing.expectEqual(0, s.committed.?.reused);
    try tests.checkSource(&s, prefix ++ "89" ++ body, "main", 89);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s,
        \\const W = extern struct { data: [1:0x5319]u16, post: u16 };
        \\export fn main() u8 {
        \\    var x = W{ .data = .{0x1234}, .post = 0x7632 };
        \\    const b = @as(*const [@sizeOf(W)]u8, @ptrCast(&x));
        \\    if (x.data.len != 1 or b.len != 6 or b[2] != 0x19 or b[3] != 0x53) return 1;
        \\    return b[4];
        \\}
    , "main", 0x32);
}

test "array fields copy only the destination extent and check the required sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const T = extern struct { data: [2]u8, post: u8 }; export fn main() u8 { const t = T{ .post = 17, .data = ";
    const suffix = " }; return t.data[1] + t.post; }";
    try tests.checkSource(&s, prefix ++ "\"ab\".*" ++ suffix, "main", 115);
    try tests.checkSource(&s, prefix ++ "[2:99]u8{ 5, 8 }" ++ suffix, "main", 25);
    const required = "const T = extern struct { data: [2:73]u8 }; export fn main() u8 { const t = T{ .data = ";
    const read = " }; return t.data[t.data.len]; }";
    try tests.checkSource(&s, required ++ ".{ 3, 5 }" ++ read, "main", 73);
    try tests.checkSource(&s, required ++ "[2:73]u8{ 3, 5 }" ++ read, "main", 73);
    inline for (.{ "[2:74]u8{ 3, 5 }", "[2]u8{ 3, 5 }", "[1:73]u8{3}", "\"ab\".*" }) |src|
        try testing.expectError(error.TypeMismatch, s.compile(required ++ src ++ read, "main"));
}

test "sentinel type and physical size are checked even for empty arrays" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn main() i16 { const a = [_:-17]i16{}; return ";
    try tests.checkSource(&s, prefix ++ "a[0] + 20; }", "main", 3);
    try testing.expectError(error.IndexOutOfBounds, s.compile(prefix ++ "a[1]; }", "main"));
    try tests.checkSource(&s, "export fn main() u8 { const a = [_:true]bool{false}; return @intFromBool(a[1]); }", "main", 1);
    try tests.checkSource(&s, "export fn main() u16 { const a = [_:2]u8{1}; return @bitCast(a); }", "main", 513);
    try tests.checkSource(&s, "export fn main() u8 { var a: [0:0]u8 = undefined; a[0] = 5; return a[0]; }", "main", 5);
    try testing.expectError(error.TypeMismatch, s.compile("export fn main() u8 { const a: [1:2]u8 = [_:3]u8{1}; return a[1]; }", "main"));
    try testing.expectError(error.OutOfRange, s.compile("export fn main() usize { return @sizeOf([0:256]u8); }", "main"));
}

test "constant subscripts diagnose impossible bounds, including a known empty array" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn main() usize { const a = [_]u8{7, 11, 23}; return ";
    inline for (.{ "a[3]", "a[4..].len", "a[1..2][1]" }) |expr| {
        try testing.expectError(error.IndexOutOfBounds, s.compile(prefix ++ expr ++ "; }", "main"));
        try testing.expect(s.diagnostic.?.reason == .bounds);
    }
    try testing.expectError(error.IndexOutOfBounds, s.compile(prefix ++ "a[1..4].len; }", "main"));
    try testing.expectEqualStrings("end index 4 out of bounds for array of length 3", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.IndexOutOfBounds, s.compile(prefix ++ "a[2..1].len; }", "main"));
    try testing.expectEqualStrings("start index 2 is larger than end index 1", s.diagnostic.?.reason.lowering);
    const empty = "fn at(i: usize) u8 { const a = [_]u8{}; return a[i]; } export fn main() u8 { return at(0); }";
    try testing.expectError(error.IndexOutOfBounds, s.compile(empty, "main"));
    try testing.expectEqual(.empty_index, s.diagnostic.?.reason);
    try run(&s, prefix ++ "a[3..].len + a[0..0].len + a[1]; }", .{ .exited = 11 });
}

test "a guarded store evaluates its index and value only on the taken edge" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\var trace: u16 = 0;
        \\fn index(i: usize) usize { trace = trace * 10 + 1; return i; }
        \\fn delta() u8 { trace = trace * 10 + 2; return 9; }
        \\export fn update(n: usize) u32 {
        \\    trace = 0;
        \\    var a = [_]u8{ 3, 7, 251 };
        \\    if (n < a.len) a[index(n)] +%= delta();
        \\    if (n == a.len) trace += 3;
        \\    return (@as(u32, trace) << 24) | (@as(u32, a[0]) << 16) | (@as(u32, a[1]) << 8) | a[2];
        \\}
    ));
    var frames: [2]ir.Frame = undefined;
    var scratch: [96]u64 = undefined;
    var cells: [32]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "update", &mem);
    const expected = [_]u32{ 0x0c0c07fb, 0x0c0310fb, 0x0c030704, 0x030307fb, 0x000307fb };
    for (expected, 0..) |word, n| {
        try testing.expectEqual(word, try graph.execute(&.{n}, &frames, &scratch, .{ .blocks = 16 }, &mem));
    }
}

test "guarded stores use successive indices across both loop headers" {
    const source =
        \\export fn probe(start: usize, take: usize) usize {
        \\    var data = [_]usize{ 7, 8, 9 };
        \\    var used = start;
        \\    var sum: usize = 0;
        \\    var row: usize = 0;
        \\    while (row < 2) : (row += 1) {
        \\        for (0..2) |col| {
        \\            const i = row * 2 + col;
        \\            if (i < take) {
        \\                data[used] = i + 1;
        \\                used += 1;
        \\                sum += data[used - 1];
        \\            }
        \\        }
        \\    }
        \\    return sum * 10000 + used * 1000 + data[0] * 100 + data[1] * 10 + data[2];
        \\}
        \\export fn main() usize { return probe(0, 3); }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(source, "main");
    var frames: [1]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    for (0..5) |start| for (0..5) |take| {
        mem.reset();
        const result = graph.execute(&.{ start, take }, &frames, &scratch, .{ .blocks = 64 }, &mem);
        if (take != 0 and start + take > 3) {
            try testing.expectError(error.OutOfBounds, result);
            continue;
        }
        var data = [_]usize{ 7, 8, 9 };
        for (0..take) |i| data[start + i] = i + 1;
        const sum = take * (take + 1) / 2;
        try testing.expectEqual(sum * 10000 + (start + take) * 1000 + data[0] * 100 + data[1] * 10 + data[2], try result);
    };
}

test "paired search carries each inline update through break to the scalar tail" {
    const bytes = "abacdefghai";
    const source =
        \\fn find(slice: []const u8, start: usize, value: u8) ?usize {
        \\    if (start >= slice.len) return null;
        \\    var i = start;
        \\    if (i + 2 < slice.len) {
        \\        while (true) {
        \\            inline for (0..2) |_| {
        \\                const c = slice[i];
        \\                if (c == value) return i;
        \\                i += 1;
        \\            }
        \\            if (i + 2 >= slice.len) break;
        \\        }
        \\    }
        \\    for (slice[i..], i..) |c, j| {
        \\        if (c == value) return j;
        \\    }
        \\    return null;
        \\}
        \\export fn probe(n: usize, start: usize, value: u8) usize {
    ++ "const bytes: []const u8 = \"" ++ bytes ++ "\";" ++
        \\    return find(bytes[0..n], start, value) orelse 255;
        \\}
        \\export fn main() usize { return probe(11, 1, 'h'); }
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try s.begin(source, "main");
    var frames: [2]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var initial = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &initial);
    for (0..bytes.len + 1) |n| for (0..n + 2) |start| for ("abcdefghi!") |value| {
        var mem = initial;
        var i = start;
        while (i < n and bytes[i] != value) i += 1;
        const expected = if (i < n) i else 255;
        try testing.expectEqual(expected, try graph.execute(&.{ n, start, value }, &frames, &scratch, .{ .blocks = 64 }, &mem));
    };
}

test "a slice cursor snapshots the old view and carries both words through reslicing" {
    const source =
        \\fn advance(buf: []u16, skip: bool, n: usize) []u16 {
        \\    var rest = buf;
        \\    if (skip) rest = rest[1..] else rest = rest[0..4];
        \\    var i: usize = 0;
        \\    while (i < n) : (i += 1) rest = rest[1..];
        \\    return rest;
        \\}
        \\export fn probe(skip: bool, n: usize) usize {
        \\    var data = [_]u16{ 3, 101, 257, 509, 701, 911 };
        \\    var cursor: []u16 = &data;
        \\    const old = cursor;
        \\    cursor = advance(cursor, skip, n);
        \\    cursor[0] += 11;
        \\    return cursor.len * 10000 + old.len * 1000 + old[0] + cursor[0];
        \\}
        \\export fn main() usize { return probe(true, 2); }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(source, "main");
    var frames: [2]ir.Frame = undefined;
    var scratch: [192]u64 = undefined;
    var cells: [96]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    const orig = [_]u16{ 3, 101, 257, 509, 701, 911 };
    for (0..2) |skip| for (0..7) |n| {
        mem.reset();
        const result = graph.execute(&.{ skip, n }, &frames, &scratch, .{ .blocks = 128 }, &mem);
        const len = 4 + skip;
        if (n >= len) {
            try testing.expectError(error.OutOfBounds, result);
            continue;
        }
        var data = orig;
        data[skip + n] += 11;
        try testing.expectEqual((len - n) * 10000 + 6000 + data[0] + data[skip + n], try result);
    };
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 171 });
}

test "rebinding a terminated slice preserves its end byte and rejects plain slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn tail(xs: [:0]const u8, plain: []const u8) usize {
        \\    var rest: [:0]const u8 = xs;
        \\    rest =
    ;
    const suffix =
        \\    return rest.len + rest[rest.len];
        \\}
        \\export fn main() usize { return tail("abc", "b"); }
    ;
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ " plain;\n" ++ suffix, "main"));
    try tests.checkSource(&s, prefix ++ " rest[plain.len..];\n" ++ suffix, "main", 2);
}

test "cursor rebinding preserves const access and can select a local view" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.compile(
        \\fn bad(buf: []u8) u8 { var c = buf; c = "abc"; return c[0]; }
        \\export fn main() u8 { var a = [_]u8{1}; return bad(&a); }
    , "main"));
    try testing.expectError(error.UnsupportedBody, s.compile(
        \\fn bad(buf: []u8) u8 { var c: []const u8 = buf; c = buf[1..]; c[0] = 7; return c[0]; }
        \\export fn main() u8 { var a = [_]u8{1, 2}; return bad(&a); }
    , "main"));
    try tests.checkCompileOnly(&s,
        \\fn bad(buf: []const u8, flag: bool) []const u8 {
        \\    const a = [_]u8{1, 2};
        \\    var c = buf;
        \\    if (flag) { c = &a; }
        \\    return c[1..];
        \\}
        \\export fn main() u8 { return bad("ab", true)[0]; }
    , "main");
    const loop =
        \\fn copy(buf: []const u8, n: usize) []const u8 {
        \\    var a = [_]u8{ 1, 2 };
        \\    var c = buf;
        \\    var i: usize = 0;
        \\    while (i < n) : (i += 1) {
        \\        if (i == 1) return c;
        \\        c = &a;
        \\    }
        \\    return buf;
        \\}
        \\export fn main() u8 { return copy("ab", 2)[0]; }
    ;
    try tests.checkCompileOnly(&s, loop, "main");
}

test "fixed array arguments snapshot mutable inputs before later arguments and callee writes" {
    const source =
        \\fn change(a: []u8) u8 { a[0] = 31; return 7; }
        \\fn read(x: [3]u8, n: u8, y: [2]u8, a: []u8) u8 {
        \\    a[1] = 43;
        \\    return x[0] + x[1] + n + y[0] + y[1] + a[1];
        \\}
        \\export fn main() u8 {
        \\    var a = [_]u8{ 3, 11, 19 };
        \\    return read(a, change(&a), a[0..2].*, &a);
        \\}
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s, source, "main", 106);
    try tests.checkSource(&s,
        \\fn difference(x: [2]i16) i16 { return x[1] - x[0]; }
        \\export fn main() i16 {
        \\    var a = [_]i16{ -37, 52 };
        \\    const saved = a;
        \\    a[0] = 29;
        \\    return difference(saved) - difference(a);
        \\}
    , "main", 66);
}

test "array parameters give nested literals their shape and evaluate each lane once" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn next(n: *u8) f32 { n.* += 1; return @floatFromInt(n.*); }
        \\fn read(a: [1]f32, b: [2][3]f32, n: u8) u8 {
        \\    if (a[0] != 1 or b[0][2] != 2 or b[1][0] != 3 or b[1][2] != 9) unreachable;
        \\    return n;
        \\}
        \\export fn main() u8 {
        \\    var n: u8 = 0;
        \\    return read(.{next(&n)}, .{ .{ 7, 8, next(&n) }, .{ next(&n), 4, 9 } }, n);
        \\}
    , "main", 3);
}

test "inferred mutable array snapshots a record field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const Set = struct { ints: [2]usize }; fn check(set: *";
    const suffix =
        \\Set) u8 {
        \\    var old = set.ints;
        \\    set.ints[0] = 13;
        \\    old[1] = 17;
        \\    return @intCast(old[0] + set.ints[1] + old[1]);
        \\}
        \\export fn start() u8 {
        \\    var set = Set{ .ints = .{ 5, 7 } };
        \\    return check(&set);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ suffix, "start", 29);
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "const " ++ suffix, "start"));
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var set = struct { ints: [2]usize }{ .ints = .{ 5, 7 } };
        \\    var old = @field(set, "ints");
        \\    set.ints[0] = 13;
        \\    old[1] = 17;
        \\    return @intCast(old[0] + set.ints[1] + old[1]);
        \\}
    , "start", 29);
}

test "array reassignment from a field checks length and snapshots each iteration" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Set = struct { ints: [2]usize };
        \\fn check(set: *Set) u8 {
        \\    var old = [_]usize{ 1, 2 };
        \\    while (true) {
        \\        if (old[0] == 5) return @intCast(old[1] + set.ints[1]);
        \\        old =
    ;
    const suffix =
        \\        set.ints[1] = 13;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var set = Set{ .ints = .{ 5, 7 } };
        \\    return check(&set);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ " set.ints;" ++ suffix, "start", 20);
    try tests.checkSource(&s, prefix ++ " @field(set, \"ints\");" ++ suffix, "start", 20);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ " (struct { a: [1]usize }{ .a = .{5} }).a;" ++ suffix, "start"));
}

test "a named array copy survives writes through the original pointer" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    const S = struct {
        \\        const Pair = [2]u8;
        \\        fn replace(dst: *Pair, saved: Pair, src: *Pair) void {
        \\            src.* = undefined;
        \\            dst.* = saved;
        \\        }
        \\    };
        \\    var src: S.Pair = .{ 7, 35 };
        \\    var dst: S.Pair = .{ 8, 9 };
        \\    const ptr = &src;
        \\    const saved = ptr.*;
        \\    src[0] = 12;
        \\    S.replace(&dst, saved, ptr);
        \\    return dst[0] + dst[1];
        \\}
    , "main", 42);
}

test "fixed array arguments from checked views, contextual literals and forwarded parameters" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pair(a: [2]u8) u8 { return a[1]; }
        \\inline fn triple(a: [3]u8) u8 { return a[0] + pair(a[1..3].*); }
        \\fn last(comptime N: usize, a: [N]u8) u8 { return a[a.len - 1]; }
        \\fn forward(a: [4]u8) u8 { return last(4, a); }
        \\fn read(s: []const u8) u8 {
        \\    return pair(s[0..2].*) + triple(s[1..4].*) + forward(s[0..4].*) + pair(.{ 5, 7 });
        \\}
        \\export fn main() u8 { const a = [_]u8{ 2, 13, 17, 41 }; return read(&a); }
    , "main", 115);
}

test "fixed array pointer parameters resolve integer aliases in the callee" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\export fn start() u32 {
        \\    var a = [_]i32{ -11, 70000 };
        \\    api.edit(&a);
        \\    return @intCast(a[1]);
        \\}
    ;
    const edit = "pub fn edit(p: *[2]Word) void { p[1] += p[0]; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = "const Word = i32; " ++ edit },
    };
    try tests.checkFiles(&s, &files, "start", 69989);
    files[1].bytes = "const Word = u32; " ++ edit;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "fixed array call replay checks length, element and passing mode" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const tail = ") u16 { return x[1]; } export fn main() u16 { return read([_]u16{ 17, 513 }); }";
    const prefix = "fn read(x: ";
    inline for (.{ "[3]u16", "[2]u8", "[2]i16", "*const [2]u16" }) |wrong| {
        try tests.checkSource(&s, prefix ++ "[2]u16" ++ tail, "main", 513);
        try testing.expectError(error.TypeMismatch, s.compile(prefix ++ wrong ++ tail, "main"));
    }
    const contextual = ") u16 { return x[1]; } export fn main() u16 { return read(.{ 17, 83 }); }";
    try tests.checkSource(&s, prefix ++ "[2]u8" ++ contextual, "main", 83);
    try tests.checkSource(&s, prefix ++ "[2]u16" ++ contextual, "main", 83);
    try testing.expectEqual(0, s.committed.?.reused);
    try testing.expectError(error.UnsupportedSignature, s.begin("export fn main(a: [2]u8) u8 { return a[1]; }", "main"));
}

test "checked fixed views read bytes before and after an aliased write" {
    const source =
        \\fn read(xs: []u8, n: usize, i: usize, x: u8) u64 {
        \\    const view = xs[n..][0..4];
        \\    const before: u32 = @bitCast(xs[n..][0..4].*);
        \\    xs[i] = x;
        \\    return (@as(u64, before) << 32) | @as(u32, @bitCast(view.*));
        \\}
        \\export fn probe(n: usize, i: usize, x: u8) u64 {
        \\    var a = [_]u8{ 1, 2, 3, 4, 5, 6 };
        \\    return read(&a, n, i, x);
        \\}
        \\export fn main() u64 { return probe(1, 2, 255); }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(source, "main");
    var frames: [2]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    const orig = [_]u8{ 1, 2, 3, 4, 5, 6 };
    for ([_]usize{ 0, 1, 2, 3, 4, 5, 6, 7, std.math.maxInt(usize) }) |n| for (0..orig.len) |i| {
        mem.reset();
        const x = 255 - i;
        const result = graph.execute(&.{ n, i, x }, &frames, &scratch, .{ .blocks = 32 }, &mem);
        if (n > orig.len - 4) {
            try testing.expectError(if (n == std.math.maxInt(usize)) error.Overflow else error.OutOfBounds, result);
            continue;
        }
        var changed = orig;
        changed[i] = @intCast(x);
        const before: u32 = @bitCast(orig[n..][0..4].*);
        const after: u32 = @bitCast(changed[n..][0..4].*);
        try testing.expectEqual((@as(u64, before) << 32) | after, try result);
    };
}

test "array results pass straight into calls and retain the pre-write snapshot" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const source =
        \\fn keep(a: [2]u8, alias: []u8) [2]u8 {
        \\    alias[0] = 41;
        \\    return a;
        \\}
        \\fn flip(a: [2]u8) [2]u8 { return .{ a[1], a[0] }; }
        \\fn again(a: [2]u8) [2]u8 { return flip(a); }
        \\export fn main() u8 {
        \\    var a = [_:7]u8{ 3, 19 };
        \\    const saved = a;
        \\    var b = again(keep(a, &a));
        \\    b[0] += 5;
        \\    return b[0] + 2 * b[1] + a[0] + saved[0] + saved[2];
        \\}
    ;
    try tests.checkSource(&s, source, "main", 81);
    try tests.checkSource(&s,
        \\fn replace(dst: *[2]u8, src: *const [2]u8) void { dst.* = src.*; }
        \\export fn main() u8 {
        \\    var a = [_:7]u8{ 1, 21 };
        \\    const saved = a[0..].*;
        \\    a[1] = 30;
        \\    replace(&a, &saved);
        \\    a[0] = 18;
        \\    return saved[0] + a[1] + saved[2] + a[2] + a[0];
        \\}
    , "main", 54);
}

test "fixed results own their elements and track the caller's extent" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const main =
        \\export fn main() usize {
        \\    const a = get(7);
        \\    const b = get(9);
        \\    return a[0] + b[1] + get(3).len;
        \\}
    ;
    try tests.checkSource(&s, "fn get(n: u16) [2]u16 { return .{n, n + 300}; }" ++ main, "main", 318);
    try tests.checkSource(&s, "fn get(n: u16) [2]u16 { return [_]u16{n, n + 301}; }" ++ main, "main", 319);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, "fn get(n: u16) [3]u16 { var a = [_]u16{n, n, 0}; a[1] += 301; return a; }" ++ main, "main", 320);
    try testing.expectEqual(0, s.committed.?.reused);
    try testing.expectError(error.ArrayLengthMismatch, s.begin("fn get(n: u16) [2]u16 { return .{n}; }" ++ main, "main"));
    try testing.expectError(error.TypeMismatch, s.begin("fn get(n: u16) [2]u8 { return [_]u16{n,2}; }" ++ main, "main"));
    try testing.expectError(error.UnsupportedSignature, s.begin("export fn get(n: u16) [2]u16 { return .{n,2}; }" ++ main, "main"));
}

test "digit pairs can be copied or sliced after a call" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const pair = "fn pair(n: u8) [2]u8 { return \"000102\"[n * 2 ..][0..2].*; }";
    try tests.checkSource(&s, pair ++
        \\fn digits(n: u8) [2]u8 { return .{ @intCast('0' + n / 10), @intCast('0' + n % 10) }; }
        \\export fn main() u8 {
        \\    const a: [2]u8 = pair(1);
        \\    var b = digits(73);
        \\    b[0..2].* = pair(2);
        \\    return a[1] + b[1] + digits(73)[0];
        \\}
    , "main", '1' + '2' + '7');
    try tests.checkCompileOnly(&s, pair ++ "fn leak() []const u8 { const a = pair(1); return &a; } export fn main() usize { return leak().len; }", "main");
}

test "returned slices keep the selected offset and length across nested calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn part(comptime T: type, xs: []const T, lo: usize, hi: usize) []const T {
        \\    return xs[lo..hi];
        \\}
        \\inline fn choose(xs: []const u16, n: usize) []const u16 {
        \\    return if (n == 0) xs[0..0] else part(u16, xs, 1, n);
        \\}
        \\fn suffix(xs: []const u16) []const u16 { return xs[1..]; }
        \\export fn probe(n: usize, i: usize) usize {
        \\    const xs = [_]u16{ 3, 270, 500, 901 };
        \\    const view = choose(&xs, n);
        \\    if (view.len == 0) return choose(&xs, n).len;
        \\    return part(u16, view, 0, view.len)[i] + suffix(choose(&xs, n)).len * 1000;
        \\}
        \\export fn main() usize { return probe(4, 2); }
    , "main");
    var frames: [3]ir.Frame = undefined;
    var scratch: [160]u64 = undefined;
    var cells: [192]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    const values = [_]u16{ 270, 500, 901 };
    const endpoints = [_]u64{ 0, 1, 2, 3, 4, 5, 1 << 32, std.math.maxInt(u64) };
    for (endpoints) |n| for (endpoints) |i| {
        var invocation = mem;
        const result = graph.execute(&.{ n, i }, &frames, &scratch, .{ .blocks = 32 }, &invocation);
        if (n < 2) {
            try testing.expectEqual(0, try result);
        } else if (n > 4 or i >= n - 1) {
            try testing.expectError(error.OutOfBounds, result);
        } else try testing.expectEqual(values[i] + (n - 2) * 1000, try result);
    };
}

test "returned mutable views alias their source and cannot restore write access" {
    var s = Session.init(gpa);
    defer s.deinit();
    const main =
        \\export fn main() u8 {
        \\    var xs = [_]u8{ 1, 2, 3 };
        \\    const view = tail(u8, &xs);
        \\    view[0] = 42;
        \\    return xs[1];
        \\}
    ;
    try tests.checkSource(&s, "fn tail(comptime T: type, x: []T) []T { return x[1..]; }" ++ main, "main", 42);
    try testing.expectError(error.TypeMismatch, s.begin("fn tail(comptime T: type, x: []const T) []T { return x[1..]; }" ++ main, "main"));
}

test "conditional slices carry both words across aliases and execute only the selected call once" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Bytes = []const u8;
        \\var trace: u16 = 0;
        \\fn cond(x: bool) bool { trace = trace * 10 + 1; return x; }
        \\fn mark(n: u8, bytes: Bytes) Bytes { trace = trace * 10 + n; return bytes; }
        \\fn pick(x: bool) usize {
        \\    const selected: Bytes = if (cond(x)) mark(2, "A") else mark(3, "xyz");
        \\    const alias = selected;
        \\    return alias.len + alias[alias.len - 1];
        \\}
        \\export fn main() u16 {
        \\    if (pick(true) != 66) return 1;
        \\    if (pick(false) != 125) return 2;
        \\    return trace;
        \\}
    , "main", 1213);
}

test "conditional slice assignment snapshots the selected descriptor" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Bytes = []const u8;
        \\fn size(xs: Bytes) usize { return xs.len; }
        \\fn pick(x: bool) usize {
        \\    var view: Bytes = "start";
        \\    view = if (x) "A" else "z";
        \\    const old = view;
        \\    view = if (x) "" else "abc";
        \\    return old[0] + size(if (x) old else view);
        \\}
        \\export fn main() usize { return pick(true) + pick(false); }
    , "main", 66 + 125);
}

test "conditional slices preserve a borrow from either arm through a call and alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn id(xs: []const u8) []const u8 { return xs; }
        \\fn pick(x: bool) []const u8 {
        \\    const buf = [_]u8{1, 2};
        \\    const view: []const u8 = if (x)
    ;
    const suffix =
        \\;
        \\    const alias = view;
        \\    return alias;
        \\}
        \\export fn main() u8 { return pick(false)[0]; }
    ;
    inline for (.{ " id(&buf) else \"x\"", " \"x\" else id(buf[1..])", " \"x\" else &.{@intFromBool(x), buf[0]}" }) |arms| {
        try tests.checkCompileOnly(&s, prefix ++ arms ++ suffix, "main");
    }
}

test "copying a record preserves a qualified many pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ns = struct { pub const Entry = struct { n: u8 }; };
        \\const Info = struct { entries: [*]const Ns.Entry, count: u8 };
        \\const Wrapper = struct { info: Info };
        \\fn wrap(info: Info) Wrapper { return .{ .info = info }; }
        \\export fn start() u8 {
        \\    var info: Info = undefined;
        \\    info.count = 42;
        \\    return wrap(info).info.count;
        \\}
    , "start", 42);
    const types =
        \\const Ns = struct { pub const Entry = extern struct { tag: u8, pad: usize }; };
        \\const Info = struct { entries: [*]Ns.Entry };
        \\const Wrapper = struct { info: Info };
    ;
    try tests.checkSource(&s, types ++
        \\fn wrap(info: Info) Wrapper { return .{ .info = info }; }
        \\export fn start() u8 {
        \\    var a: [2]Ns.Entry = undefined;
        \\    a[0].tag = 7;
        \\    a[1].tag = 35;
        \\    const info: Info = .{ .entries = &a };
        \\    const w = wrap(info);
        \\    return w.info.entries[0].tag + w.info.entries[1].tag;
        \\}
    , "start", 42);
    try tests.checkCompileOnly(&s, types ++
        \\fn leak() Wrapper {
        \\    var a: [2]Ns.Entry = undefined;
        \\    const info: Info = .{ .entries = &a };
        \\    return .{ .info = info };
        \\}
        \\export fn start() u8 { return leak().info.entries[0].tag; }
    , "start");
}

test "an extern many pointer field retains the qualified record target" {
    const head =
        \\const Ns = struct { pub const Entry = extern struct { tag: u8, pad: usize }; };
        \\const Info = extern struct { entries:
    ;
    const tail =
        \\Ns.Entry };
        \\fn sum(items: []Ns.Entry) u8 {
        \\    const info: Info = .{ .entries = items.ptr };
        \\    return info.entries[0].tag + info.entries[1].tag;
        \\}
        \\export fn start() u8 {
        \\    var a: [2]Ns.Entry = undefined;
        \\    a[0].tag = 7;
        \\    a[1].tag = 35;
        \\    return sum(&a);
        \\}
    ;
    inline for (.{ "[*]", "[*c]const ", "[*c]" }) |ptr| {
        var s = Session.init(gpa);
        defer s.deinit();
        try tests.checkSource(&s, head ++ ptr ++ tail, "start", 42);
    }
}

test "a borrowed extern field slices a C pointer to qualified records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ns = opaque { pub const Entry = extern struct { n: u32 }; };
        \\const Raw = extern struct { n: u16, ptr: [*c]const Ns.Entry };
        \\fn read(r: *Raw) []const Ns.Entry {
        \\    return if (r.n == 0) &[_]Ns.Entry{} else r.ptr[0..r.n];
        \\}
        \\export fn start() u8 {
        \\    const rows = [_]Ns.Entry{.{ .n = 41 }};
        \\    var r: Raw = undefined;
        \\    r = .{ .n = 1, .ptr = &rows };
        \\    const first = read(&r)[0].n;
        \\    r.n = 0;
        \\    return @intCast(first + @as(u32, @intFromBool(read(&r).len == 0)));
        \\}
    , "start", 42);
}

test "a qualified record slice result retains writable storage and padded stride" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ns = struct { pub const Entry = extern struct { tag: u8, pad: usize }; };
        \\fn view(items: []Ns.Entry) []Ns.Entry { return items; }
        \\export fn start() u8 {
        \\    var a: [2]Ns.Entry = undefined;
        \\    a[0].tag = 7;
        \\    view(&a)[1].tag = 35;
        \\    return a[0].tag + a[1].tag;
        \\}
    , "start", 42);
}

test "slice results invalidate callers on a stride change and accept local views" {
    var s = Session.init(gpa);
    defer s.deinit();
    const main = "export fn main() usize { return get()[1]; }";
    try tests.checkSource(&s, "fn get() []const u8 { return \"12\"; }" ++ main, "main", '2');
    try tests.checkSource(&s, "const xs = [_]u16{11, 502}; fn get() []const u16 { return &xs; }" ++ main, "main", 502);
    try testing.expectEqual(0, s.committed.?.reused);
    try testing.expectError(error.TypeMismatch, s.begin("fn get() []const u16 { return \"12\"; }" ++ main, "main"));
    const f = "fn id(xs: []const u8) []const u8 { return xs; }";
    try tests.checkCompileOnly(&s, f ++ "fn get() []const u8 { const xs = [_]u8{3, 4, 5}; return id(xs[1..]); }" ++ main, "main");
    try testing.expectError(error.UnsupportedSignature, s.begin("export fn get() []const u8 { return \"12\"; }" ++ main, "main"));
}

test "slice replay checks both full-width bounds, the offset and the length passed to a call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn consume(xs: []const u16) usize { return xs.len; }
        \\fn window(xs: []const u16, i: usize, j: usize) usize {
        \\    const part = xs[i..j];
        \\    return consume(part[0..]);
        \\}
        \\export fn main() usize { const a = [_]u16{5}; return window(&a, 0, 1); }
    , "main");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:window")) continue;
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        const endpoints = [_]u64{ 0, 1, 2, 3, 4, 1 << 32, std.math.maxInt(u64) };
        for (endpoints) |i| for (endpoints) |j| {
            const params = &[_]u64{ 16, 3, i, j };
            if (i <= j and j <= 3) {
                const args = &[_]u64{ 16 + 2 * i, j - i };
                try testing.expectEqual(91, try job.input.execute(params, &.{.{ .arguments = args, .result = 91 }}, scratch, 1));
            } else try testing.expectError(error.OutOfBounds, job.input.execute(params, &.{}, scratch, 1));
        };
        return;
    }
    return error.MissingSliceFunction;
}

test "slice pointer comparisons use full addresses without reading storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn mark(i: usize) usize { return i; }
        \\fn same(a: []const u16, b: []const u16) u8 {
        \\    if (a[mark(1)..].ptr == b[mark(2)..].ptr) return 1;
        \\    const p = a.ptr;
        \\    return if (p != b.ptr) 2 else 3;
        \\}
        \\export fn main() u8 { const x = [_]u16{7, 7, 7}; return same(&x, &x); }
    , "main");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:same")) continue;
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        const calls = &[_]ir.Call{
            .{ .arguments = &.{1}, .result = 1 },
            .{ .arguments = &.{2}, .result = 2 },
        };
        const replay = try job.input.prepareReplay();
        try testing.expectEqual(3, try replay.execute(&.{ 16, 3, 16, 3 }, calls, scratch, 8));
        try testing.expectEqual(1, try replay.execute(&.{ 18, 1, 16, 3 }, calls, scratch, 8));
        try testing.expectEqual(2, try replay.execute(&.{ 18 + (1 << 32), 1, 16, 3 }, calls, scratch, 8));
        return;
    }
    return error.MissingSliceFunction;
}

test "slice pointers reject ordering, integers and incompatible elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn f(a: []const u16, b: []const u8) u8 { if (b.len == 0) return 0; return if (";
    const suffix = ") 1 else 0; } export fn main() u8 { return f(&[_]u16{1}, \"a\"); }";
    inline for (.{ "a.ptr < a.ptr", "0 != a.ptr", "a.ptr == b.ptr" }) |expr| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ expr ++ suffix, "main"));
    }
}

test "half-open slice arguments preserve offsets, lengths and empty endpoints" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn sum(xs: []const u16) u16 {
        \\    var n: u16 = 0;
        \\    for (xs) |x| n += x;
        \\    return n;
        \\}
        \\fn window(xs: []const u16, i: u8, j: usize) u16 {
        \\    const part = xs[i..j];
        \\    return sum(part[0..]);
        \\}
        \\export fn main() u16 { const a = [_]u16{99, 5, 17, 31};
    ;
    try run(&s, prefix ++ "return window(a[1..], 1, 3) + window(a[1..], 3, 3); }", .{ .exited = 48 });
    try run(&s, prefix ++ "return window(a[1..], 2, 1); }", .{ .signal = .ILL });
    try run(&s, prefix ++ "return window(a[1..], 1, 4); }", .{ .signal = .ILL });
}

test "runtime element checks guard the load, including mutable indices and empty slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn at(xs: []const u8, i: usize) u8 { return xs[i]; }
        \\export fn main() u8 { const a = [_]u8{ 11, 31, 65 };
    ;
    try run(&s, prefix ++ "return at(a[1..3], 1); }", .{ .exited = 65 });
    try run(&s, prefix ++ "return at(a[1..3], 2); }", .{ .signal = .ILL });
    try run(&s, prefix ++ "return at(a[3..], 0); }", .{ .signal = .ILL });
    try run(&s, prefix ++ "var i: usize = 0; i += 3; return a[i]; }", .{ .signal = .ILL });
}

test "indexed booleans guard indexed record fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try run(&s,
        \\const P = struct { x: u8, y: u32 };
        \\const Filter = struct { flags: []const bool };
        \\fn pick(xs: []const P, flags: []const bool) u32 {
        \\    const filter = Filter{ .flags = flags };
        \\    return if (!flags[0] and filter.flags[1]) xs[1].y else xs[2].y;
        \\}
        \\export fn main() u32 {
        \\    const a = [_]P{ .{ .x = 3, .y = 7 }, .{ .x = 5, .y = 42 } };
        \\    return pick(&a, &[_]bool{ false, true });
        \\}
    , .{ .exited = 42 });
}

test "mutable array overwrites match every cell of a seeded trace" {
    var s = Session.init(gpa);
    defer s.deinit();
    var rng: std.Random.DefaultPrng = .init(0xb52a);
    const random = rng.random();
    var model = [_]i16{ -7, 301, 53, -4096 };
    var buf: [8192]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    try w.writeAll("fn trace(i: usize) u8 { var a = [_]i16{-7, 301, 53, -4096}; const view = a[0..];\n");
    for (1..25) |step| {
        const dst = random.int(u2);
        if (random.boolean()) {
            const src = random.int(u2);
            model[dst] = model[src];
            try w.print("a[i + {d}] = a[{d}];\n", .{ dst, src });
        } else {
            model[dst] = random.int(i16);
            try w.print("a[i + {d}] = {d};\n", .{ dst, model[dst] });
        }
        for (model, 0..) |value, index| {
            try w.print("if (view[{d}] != {d}) return {d};\n", .{ index, value, step });
        }
    }
    try w.writeAll("return 0; } export fn main() u8 { return trace(0); }");
    buf[w.end] = 0;
    try run(&s, buf[0..w.end :0], .{ .exited = 0 });
}

test "undefined arrays initialize only stored cells and check both subscripts" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.IndexOutOfBounds, s.begin("export fn main() u8 { var a: [2]u8 = undefined; a[2] = 1; return 0; }", "main"));
    try testing.expectError(error.Overflow, s.begin("export fn main() u8 { var a: [536870912]u64 = undefined; a[0] = 1; return 0; }", "main"));
    try s.begin(
        \\extern fn index() usize;
        \\export fn main() u16 {
        \\    var a: [3]u16 = undefined;
        \\    a[index()] = 0x1234;
        \\    return a[index()];
        \\}
    , "main");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    const scratch = try worker.allocator().alloc(u64, job.input.values.len);
    var cells: [6]memory.Cell = undefined;
    var short = memory.Memory.init(cells[0..5]);
    try testing.expectError(error.Exhausted, job.input.executeMemory(&.{}, &.{}, scratch, 1, &short, &.{}));
    var mem = memory.Memory.init(&cells);
    for (0..4) |dst| for (0..4) |src| {
        mem.reset();
        const result = job.input.executeMemory(&.{}, &.{
            .{ .arguments = &.{}, .result = dst },
            .{ .arguments = &.{}, .result = src },
        }, scratch, 1, &mem, &.{});
        if (dst == 3 or src == 3) {
            try testing.expectError(error.OutOfBounds, result);
        } else if (src != dst) {
            try testing.expectError(error.Uninitialized, result);
        } else try testing.expectEqual(0x1234, try result);
    };
}

test "compound element assignment computes one address before the right hand side" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\extern fn index(which: u8) usize;
        \\export fn main() u32 {
        \\    var xs: [3]u8 = .{ 250, 9, 7 };
        \\    xs[index(1)] +%= xs[index(2)];
        \\    return @as(u32, xs[0]) * 65536 + @as(u32, xs[1]) * 256 + xs[2];
        \\}
    , "main");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    const scratch = try worker.allocator().alloc(u64, job.input.values.len);
    for (0..3) |dst| for (0..3) |src| {
        var xs = [_]u8{ 250, 9, 7 };
        xs[dst] +%= xs[src];
        var cells: [3]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const result = try job.input.executeMemory(&.{}, &.{
            .{ .arguments = &.{1}, .result = dst },
            .{ .arguments = &.{2}, .result = src },
        }, scratch, 1, &mem, &.{});
        try testing.expectEqual(std.mem.readInt(u24, &xs, .big), result);
    };
}

test "loop stores see preceding iterations without carrying array contents as scalars" {
    var s = Session.init(gpa);
    defer s.deinit();
    try run(&s,
        \\export fn main() u8 {
        \\    var a = [_]u8{ 7, 11, 23, 41 };
        \\    var i: usize = 1;
        \\    while (i < a.len) : (i += 1) a[i] = a[i - 1] + 3;
        \\    for (a[0..], 0..) |x, j| a[j] = x + 1;
        \\    return a[0] + a[3];
        \\}
    , .{ .exited = 25 });
}

test "paired slice values check lengths before iteration and return at the first difference" {
    const same =
        \\fn same(comptime T: type, a: []const T, b: []const T) bool {
        \\    if (a.len != b.len) return false;
        \\    if (a.len == 0) return true;
        \\    for (a, b) |x, y| {
        \\        if (x != y) return false;
        \\    }
        \\    return true;
        \\}
        \\export fn main() u8 { return @intFromBool(same(u8,
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, same ++ "\"abc\", \"abc\")); }", "main", 1);
    try tests.checkSource(&s, same ++ "\"abc\", \"abd\")); }", "main", 0);
    try tests.checkSource(&s, same ++ "\"abc\", \"ab\")); }", "main", 0);
    try tests.checkSource(&s, same ++ "\"\", \"\")); }", "main", 1);

    const raw =
        \\fn first(a: []const u8, b: []const u8) u8 {
        \\    for (a, b) |x, y| {
        \\        if (x != y) return y;
        \\        if (x == 33) unreachable;
        \\    }
        \\    return 0;
        \\}
        \\export fn main() u8 { return first(
    ;
    try tests.checkSource(&s, raw ++ "\"a!\", \"b!\"); }", "main", 'b');
    try tests.checkSource(&s, raw ++ "\"a!\", \"a!\"); }", "main", error.ReachedUnreachable);
    try tests.checkSource(&s, raw ++ "\"a!\", \"b\"); }", "main", error.ReachedUnreachable);
    try tests.checkSource(&s, raw ++ "\"\", \"b\"); }", "main", error.ReachedUnreachable);
}

test "bounded and open counters share the element position through continue and break" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn copy(start: usize, end: usize, src: []const u8, dst: []u8) void {
        \\    for (start..end, src, 7.., dst) |i, x, j, *y| {
        \\        if (x == 'b') continue;
        \\        if (x == 'd') break;
        \\        y.* = @intCast(i + 2 * j + x);
        \\    }
        \\}
        \\export fn main() u8 {
        \\    var buf = [_]u8{ 1, 2, 3, 4 };
        \\    copy(3,
    ;
    try tests.checkSource(&s, source ++ "7, \"abcd\", &buf); return buf[0] + buf[1] + buf[2] + buf[3]; }", "main", 242);
    try tests.checkSource(&s, source ++ "2, \"abcd\", &buf); return 0; }", "main", error.Overflow);
    try tests.checkSource(&s, source ++ "3, \"abcd\", &buf); return 0; }", "main", error.ReachedUnreachable);
    try tests.checkSource(&s, source ++ "7, \"abcd\", buf[0..3]); return 0; }", "main", error.ReachedUnreachable);
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn count(n: usize) usize { for (0..n, 1..3, 0..3) |_, _, _| {} return n; }
        \\export fn main() usize { return count(2); }
    , "main"));
}

test "overlapping captures and counter bounds agree with a single cursor" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn probe(n: usize, start: usize, end: usize, offset: usize) usize {
        \\    var buf = [_]u8{ 2, 7, 3, 5, 11 };
        \\    for (buf[1..n + 1], start..end, buf[0..n], offset..) |*y, i, x, j| {
        \\        if (i == 3) continue;
        \\        if (j == 6) break;
        \\        y.* = @intCast(x + i + 2 * j);
        \\    }
        \\    var word: usize = 0;
        \\    for (buf) |b| word = word * 256 + b;
        \\    return word;
        \\}
        \\export fn main() usize { return probe(4, 2, 6, 3); }
    , "main");
    var frames: [1]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [32]memory.Cell = undefined;
    var initial = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &initial);
    for (0..5) |n| for (0..6) |start| for (0..8) |offset| {
        var mem = initial;
        var buf = [_]u8{ 2, 7, 3, 5, 11 };
        var pos: usize = 0;
        while (pos < n) : (pos += 1) {
            if (start + pos == 3) continue;
            if (offset + pos == 6) break;
            buf[pos + 1] = @intCast(buf[pos] + start + 2 * offset + 3 * pos);
        }
        const args = [_]u64{ n, start, start + n, offset };
        try testing.expectEqual(std.mem.readInt(u40, &buf, .big), try graph.execute(&args, &frames, &scratch, .{ .blocks = 64 }, &mem));
    };
}

test "a discarded bound and two captured counters evaluate their inputs once in order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn next(p: *usize) usize {
        \\    const n = p.*;
        \\    p.* += 1;
        \\    return n;
        \\}
        \\export fn main() usize {
        \\    var n: usize = 0;
        \\    var result: usize = 0;
        \\    for (next(&n)..next(&n), next(&n).., next(&n)..next(&n)) |_, i, j| result = i * 100 + j * 10;
        \\    return result + n;
        \\}
    , "main", 235);
}

test "array snapshots, live pointers and addressable zero-based counters" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() usize {
        \\    var data = [_]u8{ 1, 2, 3 };
        \\    var sum: usize = 0;
        \\    for (data, &data, 0..) |a, *b, i| {
        \\        data[2] = 9;
        \\        sum += (&a).* * 10 + b.* + (&i).*;
        \\    }
        \\    inline for (.{ 1, 3, 5 }, 0..) |x, i| sum += (&x).* + (&i).*;
        \\    return sum;
        \\}
    , "main", 75 + 12);
}

test "inline loops capture comptime integer values and sliced rows in order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn term(comptime n: comptime_int) u8 { return 10 + n; }
        \\export fn main() u8 {
        \\    var sum: u8 = 0;
        \\    inline for ([_]comptime_int{ 3, -2, 7 }) |x| sum = sum * 2 + term(x);
        \\    return sum;
        \\}
    , "main", 85);
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    const a = [3][2]comptime_int{ .{ 1, 2 }, .{ 3, 5 }, .{ 7, 11 } };
        \\    var sum: u8 = 0;
        \\    inline for (a[1..]) |row| sum = sum * 2 + row[1];
        \\    return sum;
        \\}
    , "main", 21);
}

test "inline tuple pointer captures project each field in declaration order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() usize {
        \\    const S = struct { u32, u16, u8 };
        \\    var data: S = .{ 7, 2, 9 };
        \\    var n: usize = 0;
        \\    inline for (&data, 0..) |*x, i| {
        \\        n = n * 10 + x.*;
        \\        x.* = i;
        \\    }
        \\    inline for (&data) |x| n = n * 10 + x;
        \\    return n;
        \\}
    , "main", 729012);
}

test "a mutable table snapshots a helper-filled comptime block result" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn fill(t: *[3]u64) void {
        \\    t[0] = 11;
        \\    t[2] = 23;
    ;
    const block =
        \\}
        \\export fn start() u8 {
        \\    var a = comptime blk: {
        \\        var t: [3]u64 = undefined;
        \\        fill(&t);
    ;
    const end = "break :blk t; };";
    const tail = "a[0] += 1; return @intCast(a[0] + a[1] + a[2]); }";
    try tests.checkSource(&s, head ++ "if (t[0] == 11) t[1] = 7 else t[1] = 8;" ++ block ++ end ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "if (t[0] != 11) t[1] = 7 else t[1] = 8;" ++ block ++ end ++ tail, "start", 43);
    try tests.checkSource(&s, head ++ block ++ end ++ "a[1] = 9;" ++ tail, "start", 44);
    try testing.expectError(error.Uninitialized, s.begin(head ++ block ++ "if (t[1] == 7) unreachable;" ++ end ++ tail, "start"));
}

test "inline for passes frozen narrow integers to comptime parameters" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn magnitude(comptime n: i12) u8 { return @intCast(-n); }
        \\export fn start() u8 {
        \\    const data = comptime blk: {
        \\        var out: [4]i12 = undefined;
        \\        for (0..4) |j| {
        \\            const n = j + 5;
        \\            out[j] = -@as(i12, @intCast(n));
        \\        }
        \\        break :blk out;
        \\    };
        \\    var sum: u8 = 0;
        \\    inline for (data) |n| { sum += magnitude(n); }
        \\    return sum;
        \\}
    , "start", 26);
}

test "inline for sizes buffers from constant record fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { len: usize, label: [:0]const u8 };
        \\export fn start() usize {
        \\    const rows = [_]Row{
        \\        .{ .len = 3, .label = "a" },
        \\        .{ .len = 0, .label = "bc" },
        \\        .{ .len = 7, .label = "d" },
        \\    };
        \\    var result: usize = 0;
        \\    inline for (rows) |row| {
        \\        var buffer: [row.len]u8 = undefined;
        \\        _ = &buffer;
        \\        result = result * 10 + buffer.len;
        \\    }
        \\    return result;
        \\}
    , "start", 307);
}

test "inline for sizes buffers from constant record slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { bytes: []const u8 };
        \\export fn start() usize {
        \\    const rows: [3]Row = .{ .{ .bytes = "ab" }, .{ .bytes = "" }, .{ .bytes = "cdef" } };
        \\    var result: usize = 0;
        \\    inline for (rows) |row| {
        \\        var buffer: [row.bytes.len]u8 = undefined;
        \\        _ = &buffer;
        \\        result = result * 10 + buffer.len;
        \\    }
        \\    return result;
        \\}
    , "start", 204);
}

test "inline for keeps slice lengths beside nested records across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() usize { return size(2); }
        \\fn size(n: usize) usize {
        \\    const Meta = struct { a: u8, b: u32 };
        \\    const Row = struct { meta: Meta, bytes: []const u8 };
        \\    const rows = [_]Row{
        \\        .{ .meta = .{ .a = 1, .b = 5 }, .bytes = "hi" },
        \\        .{ .meta = .{ .a = 3, .b = 6 }, .bytes =
    ;
    const tail =
        \\        },
        \\    };
        \\    var result: usize = 0;
        \\    inline for (rows) |row| {
        \\        var buffer: [row.bytes.len]u8 = undefined;
        \\        _ = &buffer;
        \\        result = result * 10 + buffer.len;
        \\    }
        \\    return result + n;
        \\}
    ;
    try tests.checkSource(&s, head ++ "\"there\"" ++ tail, "start", 27);
    try testing.expectError(error.RuntimeArgument, s.begin(head ++ "\"there\"[0..n]" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "\"x\"" ++ tail, "start", 23);
    try tests.checkSource(&s, head ++ "&([_]u8{ 'a', 'b', 'c' })" ++ tail, "start", 25);
}

test "inline for rejects runtime record lengths in buffer types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\const Row = struct { len: usize, label: [:0]const u8 };
        \\export fn start() usize { return size(2); }
        \\fn size(n: usize) usize {
        \\    const rows = [_]Row{ .{ .len = n, .label = "a" } };
        \\    inline for (rows) |row| {
        \\        var buffer: [row.len]u8 = undefined;
        \\        _ = &buffer;
        \\    }
        \\    return n;
        \\}
    , "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\const Row = struct { bytes: []const u8 };
        \\export fn start() usize { return size(2); }
        \\fn size(n: usize) usize {
        \\    const rows = [_]Row{ .{ .bytes = "abc"[0..n] } };
        \\    inline for (rows) |row| {
        \\        var buffer: [row.bytes.len]u8 = undefined;
        \\        _ = &buffer;
        \\    }
        \\    return n;
        \\}
    , "start"));
}

test "an inline loop can allocate aligned scratch space inside a runtime loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn loop(n: usize) u8 {
        \\    var count = n;
        \\    var total: u8 = 0;
        \\    while (count > 0) {
        \\        inline for ([_]usize{ 2, 1 }) |batch| {
        \\            if (count >= batch) {
        \\                var b: [batch]u8 align(16) = undefined;
        \\                b[0] = batch;
        \\                total += b[0];
        \\                count -= batch;
        \\                break;
        \\            }
        \\        }
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return loop(5); }
    , "start", 5);
}

test "an inline for initializer can continue the surrounding runtime loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn scan(n: u8) u8 {
        \\    var i: u8 = 0;
        \\    var total: u8 = 0;
        \\    while (i < n) : (i += 1) {
        \\        const x: u8 = inline for ([_]u8{1, 3, 4}) |a| {
        \\            if (i == a) break a + 10;
        \\        } else continue;
        \\        total += x;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return scan(6); }
    , "start", 38);
}

test "inline value break skips later trips without an else" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() usize {
        \\    var n: usize = 0;
        \\    const x = inline for (0..3) |i| {
        \\        n = n * 10 + i + 1;
        \\        if (i == 1) {
        \\            var idx: u32 = 6;
        \\            idx += 1;
        \\            break idx;
        \\        }
        \\        if (i == 2) @compileError("late");
        \\    };
        \\    return n * 10 + x;
        \\}
    , "main", 127);
}

test "guarded for break preserves the selected slice and peer slot across continue" {
    const source =
        \\fn match(keys: []const []const u8, values: [][]const u8, ids: []const u8) u8 {
        \\    var total: u8 = 0;
        \\    for (ids) |id| {
        \\        const key, const slot = for (keys, values) |k, *v| {
        \\            if (k[0] == id) break .{ k, v };
        \\        } else continue;
        \\        total += key[1] + @as(u8, @intCast(slot.len));
        \\    }
        \\    return total;
        \\}
        \\export fn main() u8 {
        \\    const keys = [_][]const u8{ "ab", "cd" };
        \\    var values = [_][]const u8{ "1", "1234" };
        \\    return match(&keys, &values, "cxc");
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "main", 208);
    const end = comptime std.mem.find(u8, source, "v }").?;
    try testing.expectError(error.Lowering, s.begin(source[0..end] ++ "id, " ++ source[end..], "main"));
}

test "a destructured for capture writes the selected slice descriptor" {
    const head = "fn match(keys: []const []const u8, ids: []const u8) u8 { var buffer: [2][]";
    const body =
        \\u8 = undefined;
        \\    const values = buffer[0..keys.len];
        \\    for (values) |*slot| slot.len = 0;
        \\    const bytes = [_]u8{ 42, 43 };
        \\    var total: u8 = 0;
        \\    for (ids) |id| {
        \\        const key, const slot = for (keys, values) |k, *v| {
        \\            if (k[0] == id) break .{ k, v };
        \\        } else continue;
        \\        if (slot.len != 0) continue;
        \\        const reply = bytes[0..key.len];
        \\        slot.* = reply;
        \\        total += values[1][0];
        \\    }
        \\    return total;
        \\}
        \\export fn main() u8 {
        \\    const keys = [_][]const u8{ "ab", "c" };
        \\    return match(&keys, "cxc");
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "const " ++ body, "main", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ body, "main"));
}

test "for exhaustion distinguishes null from false and zero breaks" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn find(target: usize) usize {
        \\    const opt = for (0..2) |i| {
        \\        if (i == target) break i != 0;
        \\    } else null;
        \\    const index = for (0..2) |i| {
        \\        if (i == target) break i;
        \\    } else null;
        \\    const flag: usize = if (opt) |b| @intFromBool(b) else 3;
        \\    return flag * 10 + (index orelse 4);
        \\}
        \\export fn main() usize { return find(0) * 10000 + find(1) * 100 + find(2); }
    , "main", 11 * 100 + 34);
}

test "constant bytes drive inline iteration over a raw pointer and runtime range" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn emit(comptime x: u8, i: usize) u8 { return @intCast(x + i); }
        \\fn fill(out: [*]u8, start: usize) void {
        \\    const text = "abcd";
        \\    inline for (out, text[1..3], start..5) |*p, c, i| p.* = emit(c, i);
        \\}
        \\export fn main() usize {
        \\    var out: [2]u8 = undefined;
        \\    fill(&out, 3);
        \\    return @as(usize, out[0]) * 256 + out[1];
        \\}
    , "main", 101 * 256 + 103);
}

test "paired slice iteration offsets the captured index, not the element loads" {
    const source =
        \\fn first(a: []const u8, b: []const u8) u8 {
        \\    for (a, b, 7..) |x, y, i| {
        \\        if (x != y) return @intCast(i);
        \\    }
        \\    return 0;
        \\}
        \\export fn main() u8 { return first(
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "\"abc\", \"abc\"); }", "main", 0);
    try tests.checkSource(&s, source ++ "\"abc\", \"axy\"); }", "main", 8);
    try tests.checkSource(&s, source ++ "\"abc\", \"x\"); }", "main", error.ReachedUnreachable);
}

test "paired values load before body writes and observe earlier iterations through aliases" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn sum(a: []u8, b: []const u8) u8 {
        \\    var n: u8 = 0;
        \\    for (a, b) |x, y| {
        \\        a[0] = 7;
        \\        n += x + y;
        \\    }
        \\    return n;
        \\}
        \\export fn main() u8 {
        \\    var a = [_]u8{ 1, 2, 3 };
        \\    return sum(a[1..3], a[0..2]);
        \\}
    , "main", 13);
}

test "offset counters advance independently of element loads and discarded captures" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn score(xs: []const u8, start: usize) usize {
        \\    var sum: usize = 0;
        \\    for (xs, start..) |x, i| {
        \\        if (x == 8) continue;
        \\        sum += i + x;
        \\        if (x == 5) break;
        \\    }
        \\    var row: usize = 0;
        \\    var col: usize = 0;
        \\    while (row < xs.len) : (row += 1) {
        \\        col = 0;
        \\        while (col <= row) : (col += 1) sum += 1;
        \\    }
        \\    for (xs, sum..) |_, i| sum += i;
        \\    return sum;
        \\}
        \\export fn main() u8 {
        \\    const a = [_]u8{ 3, 8, 5, 90 };
        \\    var n: usize = 0;
        \\    for (a, 1..) |x, i| n += x * i;
        \\    for (a, 0..) |_, i| {
        \\        if (i == 1) continue;
        \\        n += i;
        \\        if (i == 2) break;
        \\    }
        \\    for (a) |_| n += 1;
        \\    for (2..5) |_| n += 1;
        \\    return @intCast(score(&a, 7) + n - 400);
        \\}
    , "main");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    var checked = false;
    while (try s.next(worker.allocator())) |job| {
        if (std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:score")) {
            const scratch = try worker.allocator().alloc(u64, job.input.values.len);
            const items = [_]u8{ 3, 8, 5, 90 };
            var cells: [16]memory.Cell = undefined;
            for (0..items.len + 1) |len| for (0..12) |start| {
                var mem = memory.Memory.init(&cells);
                const ptr = try mem.input(&items, 1);
                var expected = len * (len + 1) / 2;
                for (items[0..len], 0..) |x, pos| {
                    if (x != 8) expected += start + pos + x;
                    if (x == 5) break;
                }
                // The final counter snapshots the sum before it changes.
                const offset = expected;
                for (0..len) |pos| expected += offset + pos;
                try testing.expectEqual(expected, try job.input.executeMemory(&.{ ptr, len, start }, &.{}, scratch, 256, &mem, &.{}));
            };
            checked = true;
        }
        try testing.expect(try s.accept(try job.run()));
    }
    try testing.expect(checked);
    const image = try s.finish();
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 179 });
}

test "known empty iterables skip unsupported statements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try run(&s,
        \\export fn main() u8 {
        \\    const a = [_]u8{};
        \\    const b: []const u8 = &.{};
        \\    for (b) |x| { _ = x; @compileError("loop reached"); }
        \\    for (a) |x| { _ = x; @compileError("loop reached"); }
        \\    for (a[0..], 2..) |_, i| { _ = i; @compileError("loop reached"); }
        \\    for (2..2) |_| @compileError("loop reached");
        \\    return 42;
        \\}
    , .{ .exited = 42 });
    try testing.expectError(error.ComptimeError, s.compile(
        \\fn probe(xs: []const u8) u8 {
        \\    for (xs) |x| { _ = x; @compileError("loop reached"); }
        \\    return 42;
        \\}
        \\export fn main() u8 { return probe(&.{}); }
    , "main"));
}

test "slice parameters cannot regain write access after a read-only borrow" {
    var s = Session.init(gpa);
    defer s.deinit();
    const set = "fn set(xs: []u8) void { xs[0] = 42; } ";
    const call = "export fn main() u8 { var a = [_]u8{7}; relay(&a); return a[0]; }";
    try tests.checkSource(&s, set ++ "fn relay(xs: []u8) void { set(xs); } " ++ call, "main", 42);
    try testing.expectError(error.TypeMismatch, s.begin(set ++ "fn relay(xs: []const u8) void { set(xs); } " ++ call, "main"));
    try testing.expectError(error.UnsupportedBody, s.begin("fn relay(xs: []const u8) void { xs[0] = 42; } " ++ call, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(set ++ "export fn main() u8 { const a = [_]u8{7}; set(&a); return a[0]; }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(set ++ "export fn main() u8 { var a = [_]i8{7}; set(&a); return 0; }", "main"));
}

test "comptime pointer views check the backing bytes at the load" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u32 {
        \\    comptime {
        \\        const a: [6]u8 = "xyABCD".*;
        \\        const p: *const u24 = @ptrCast(@alignCast(a[
    ;
    const load = "..])); const n = p";
    const suffix =
        \\.*;
        \\        if (n != 0x434241) @compileError("wrong bytes");
        \\    }
        \\    const f: f32 align(8) = 1.5;
        \\    const bits: *const u32 = @ptrCast(&f);
        \\    return bits.*;
        \\}
    ;
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "3" ++ load ++ suffix, "start"));
    try testing.expectEqualStrings("dereference of '*const u24' exceeds bounds of containing decl of type '[6]u8'", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(prefix.len + 1 + load.len, s.diagnostic.?.span.main);
    try tests.checkSource(&s, prefix ++ "2" ++ load ++ suffix, "start", 0x3fc00000);
}

test "comptime sentinel checks use the last write and distinguish the bound from the load" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    comptime {
        \\        var a = [_:5]i16{ 3, 11, 13 };
        \\        var p: [*]i16 = &a;
        \\        p[1] = -8;
        \\        _ = p
    ;
    const suffix = "; } return 42; }";
    try testing.expectError(error.ReachedUnreachable, s.begin(prefix ++ "[0..1 :7]" ++ suffix, "start"));
    const mismatch = s.diagnostic.?;
    try testing.expectEqualStrings("value in memory does not match slice sentinel", mismatch.reason.lowering);
    try testing.expectEqual(prefix.len, mismatch.span.main);
    try testing.expectEqualStrings("expected '7', found '-8'", mismatch.notes[0].message);
    try testing.expectError(error.OutOfBounds, s.begin(prefix ++ "[0..4 :5]" ++ suffix, "start"));
    const bounds = s.diagnostic.?;
    try testing.expectEqualStrings("slice end index 4 exceeds bounds of containing decl of type '[3:5]i16'", bounds.reason.lowering);
    try testing.expectEqual(prefix.len + 4, bounds.span.main);
    try tests.checkSource(&s, prefix ++ "[0..1 :-8]" ++ suffix, "start", 42);
}

test "comptime slice length writes leave the allocation unchanged until dereference" {
    var s = Session.init(gpa);
    defer s.deinit();
    const start = "export fn start() u8 { comptime { ";
    const end = "; } return 42; }";
    const empty = start ++ "var x: []u16 = &.{}; x.len = 2; ";
    try testing.expectError(error.TypeMismatch, s.begin(empty ++ "_ = x ++ x" ++ end, "start"));
    try testing.expectEqualStrings("dereference of '*[2]u16' exceeds bounds of containing decl of type '[0]u16'", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(empty.len + "_ = ".len, s.diagnostic.?.span.main);
    try tests.checkSource(&s, empty ++ "x.len = 0; _ = x ++ x" ++ end, "start", 42);

    const tail = start ++ "var a: [3]u16 = undefined; var x: []u16 = a[1..2]; x.len += 2; ";
    try testing.expectError(error.TypeMismatch, s.begin(tail ++ "x[2] = 42" ++ end, "start"));
    try testing.expectEqualStrings("dereference of '*u16' exceeds bounds of containing decl of type '[3]u16'", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(tail.len + "x[2] ".len, s.diagnostic.?.span.main);
    try testing.expectError(error.TypeMismatch, s.begin(tail ++ "_ = a ++ x" ++ end, "start"));
    try testing.expectEqualStrings("dereference of '*[3]u16' exceeds bounds of containing decl of type '[3]u16'", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(tail.len + "_ = a ++ ".len, s.diagnostic.?.span.main);
    try tests.checkSource(&s, tail ++ "x[1] = 42; _ = x[1]" ++ end, "start", 42);
}

test "discarding a function address at comptime still checks the slice return type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn view() [:0]u8 {
        \\    const x: []u8 = undefined;
        \\    return x;
        \\}
        \\comptime { _ = &view; }
    ;
    _ = try s.request("tmp.zig", null);
    if (s.supply(source)) |_| return error.ExpectedDiagnostic else |err| switch (err) {
        error.TypeMismatch, error.Uninitialized => {},
        else => return err,
    }
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("expected type '[:0]u8', found '[]u8'", d.reason.lowering);
    try testing.expectEqualStrings("x", source[d.span.start..d.span.end]);
    try testing.expectEqualStrings("destination pointer requires '0' sentinel", d.notes[0].message);
    try testing.expectEqualStrings("function return type declared here", d.notes[1].message);
    try testing.expectEqual(1, d.notes[1].location.line);
}

test "fused sentinel slices check the endpoint before reading it" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source = "fn f(a: []u8, i: usize) u8 { const x = a[i..][0..1 :19]; return x[0]+x[1]; } " ++
        "export fn main() u8 { var a = [_]u8{7,11,19}; return f(&a, ";
    try tests.checkSource(&s, source ++ "1); }", "main", 30);
    try tests.checkSource(&s, source ++ "0); }", "main", error.ReachedUnreachable);
    try tests.checkSource(&s, source ++ "2); }", "main", error.OutOfBounds);
}

test "empty sentinel views require an accessible matching endpoint" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn main() u8 { return 1; } comptime { const a = [_:0]u8{7,11,19}; _ = a";
    try tests.checkSource(&s, prefix ++ "[3..3 :0]; }", "main", 1);
    try tests.checkSource(&s, prefix ++ "[1..2][1.. :19]; }", "main", 1);
    try testing.expectError(error.ReachedUnreachable, s.begin(prefix ++ "[2..2 :11]; }", "main"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "[4..4 :0]; }", "main"));
}

test "array pointer coercion borrows exactly the known slice range" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\    var a = [_]u16{ 7, 13, 29, 51 };
        \\    const xs: []u16 = a[1..3];
        \\    const p:
    ;
    const prefix = "export fn main() u8 { return 1; } comptime {" ++ body;
    const write = " = xs; p[0] = 42; if (a[1] != 42 or xs[1] != 29) unreachable; }";
    const image = try s.compile(prefix ++ "*[2]u16" ++ write, "main");
    defer gpa.free(image);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "*[1]u16" ++ write, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "*[4]u16" ++ write, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "*[2]i16" ++ write, "main"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "*const [2]u16" ++ write, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "*[2]u16 = @as([]const u16, xs); _ = p; }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn main() u16 {" ++ body ++ "*[2]u16 = xs; return p[0]; }", "main"));
}

test "known slice bounds survive array pointer arguments and returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn read(p: *const [2]u8) u8 { return p[0] + p[1]; }
        \\fn get() *const [2]u8 {
        \\    const bytes: [:0]const u8 = "xab";
        \\    const tail: [:0]const u8 = bytes[1..];
        \\    return tail;
        \\}
        \\export fn main() u8 {
    ;
    try tests.checkSource(&s, prefix ++ "const xs: []const u8 = get(); return xs[0] + xs[1]; }", "main", 195);
    try tests.checkSource(&s, prefix ++ "const xs: [:0]const u8 = \"ab\"; return read(xs); }", "main", 195);
    inline for (.{ "\"a\"", "\"abc\"" }, .{ "1", "3" }) |literal, len| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const xs: [:0]const u8 = " ++ literal ++ "; return read(xs); }", "main"));
        try testing.expect(s.diagnostic.?.reason == .lowering);
        try testing.expectEqualStrings("slice of length " ++ len ++ " cannot cast into array pointer type '*const [2]u8'", s.diagnostic.?.reason.lowering);
    }
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "var a = [_]u8{ 1, 2 }; const xs: []u8 = &a; return read(xs); }", "main"));
    try testing.expectEqualStrings("coercion from slice to array pointer type '*const [2]u8' requires length to be known at compile-time", s.diagnostic.?.reason.lowering);
}

test "array pointer assignment checks the slice sentinel separately from its length" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn main() u8 { const xs: [:7]const u8 = &[_:7]u8{ 8, 9 }; ";
    const assign = "var p: *const [2:7]u8 = &.{ 1, 2 }; p = xs; return p[1] + p[2]; }";
    try tests.checkSource(&s, prefix ++ assign, "main", 16);
    try tests.checkSource(&s, "export fn main() u8 { const a = &[_:7]u8{ 8, 9 }; const xs: [:7]const u8 = a; " ++ assign, "main", 16);
    try tests.checkSource(&s, "export fn main() u8 { const xs: [:7]const u8 = &.{}; var p: *const [0:7]u8 = &.{}; p = xs; return p[0]; }", "main", 7);
    const plain = prefix ++ "var p: *const [2]u8 = &.{ 1, 2 }; p = xs; ";
    try tests.checkSource(&s, plain ++ "return p[1]; }", "main", 9);
    try testing.expectError(error.IndexOutOfBounds, s.begin(plain ++ "return p[2]; }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn main() u8 { var n: u8 = 8; n += 1; const xs: [:7]const u8 = &[_:7]u8{ n, 9 }; " ++ assign, "main"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn main() u8 { const xs: []const u8 = &[_:7]u8{ 8, 9 }; " ++ assign, "main"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn main() u8 { const xs: [:8]const u8 = &[_:8]u8{ 8, 9 }; " ++ assign, "main"));
    try testing.expectError(error.ArrayLengthMismatch, s.begin("export fn main() u8 { const xs: [:7]const u8 = &[_:7]u8{ 8 }; " ++ assign, "main"));
}

test "by-value record snapshots preserve optional array tags and bounds" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Entry = struct { n: u8 };
        \\const Slots = [3]?Entry;
        \\const Table = struct {
        \\    entries: Slots,
        \\    fn read(t: Table, i: usize) u8 {
        \\        return if (t.entries[i]) |e| e.n else 7;
        \\    }
        \\};
        \\fn run(bytes: []u8) u8 {
        \\    const t: *Table = @ptrCast(bytes);
        \\    if (t.read(0) != 13 or t.read(1) != 7) return 1;
    ;
    const suffix =
        \\}
        \\export fn main() u8 {
        \\    var buf = [_]u8{ 13, 1, 77, 0, 42, 1 };
        \\    return run(&buf);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "return t.read(2);" ++ suffix, "main", 42);
    try tests.checkSource(&s, prefix ++ "return t.read(3);" ++ suffix, "main", error.OutOfBounds);
}

test "mutable slice stores check the borrowed length, not the backing array" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn set(xs: []u8, i: usize) void { xs[i] = 42; } export fn main() u8 { var a = [_]u8{1,2,3}; ";
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "set(a[1..4], 0); return a[1]; }", "main"));
    try tests.checkSource(&s, prefix ++ "set(a[1..2], 1); return a[2]; }", "main", error.OutOfBounds);
    try tests.checkSource(&s, prefix ++ "set(a[1..2], 0); return a[1]; }", "main", 42);
}

test "element stores enforce bounds, integer range and ownership" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn main() u8 { var a = [_]u8{7, 11}; ";
    try testing.expectError(error.IndexOutOfBounds, s.compile(prefix ++ "a[2] = 1; return 0; }", "main"));
    try testing.expectError(error.IndexOutOfBounds, s.compile("export fn main() u8 { var a = [_]u8{}; a[0] = 1; return 0; }", "main"));
    try testing.expectError(error.OutOfRange, s.compile(prefix ++ "a[1] = 256; return 0; }", "main"));
    try testing.expectError(error.UnsupportedBody, s.compile("export fn main() u8 { const a = [_]u8{7}; a[0] = 1; return a[0]; }", "main"));
    try testing.expectError(error.UnsupportedBody, s.compile("export fn main() u8 { const a = [_]u8{7}; const b = a[0..]; b[0] = 1; return a[0]; }", "main"));
    try testing.expectError(error.UnsupportedBody, s.compile(prefix ++ "const b = a; a[0] = 2; b[0] = 1; return a[0]; }", "main"));
    try run(&s, "export fn main() u8 { var x: u8 = 7; const a = [_]u8{x, 5}; x += 1; var b = a; b[1] = 1; return b[0] + a[1]; }", .{ .exited = 12 });
    try run(&s, prefix ++ "var i: usize = 0; i += 4294967296; a[i] = 1; return 0; }", .{ .signal = .ILL });
}

test "a labeled slice initializer scopes destructured bounds and retains the borrow" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Value = union(enum) { empty, text: []const u8 };
        \\fn get(input: []const u8, meta: []const u32) Value {
        \\    return .{ .text = b: {
        \\        const off, const len = meta[0..2].*;
    ;
    const tail =
        \\    } };
        \\}
        \\export fn start() u8 {
        \\    const v = get("x(abc", &.{1, 2});
        \\    return v.text[0] + @as(u8, @intCast(v.text.len));
        \\}
    ;
    try tests.checkSource(&s, head ++ "break :b input[off..][0..len];" ++ tail, "start", 42);
    try tests.checkCompileOnly(&s, head ++ "const local = [_]u8{input[off], 0}; break :b local[0..len];" ++ tail, "start");
}

test "record slice initializers check qualified scalar aliases" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Bag = struct { words: []types.Word, count: usize };
        \\fn bag(words: []usize) Bag { return .{ .words = words, .count = words.len }; }
        \\export fn start() usize {
        \\    var words = [_]usize{ 2, 42 };
        \\    const b = bag(&words);
        \\    return b.count;
        \\}
    ;
    try tests.checkSource(&s, "const types = struct { const Word = usize; };\n" ++ source, "start", 2);
    try testing.expectError(error.TypeMismatch, s.begin("const types = struct { const Word = isize; };\n" ++ source, "start"));
}

test "runtime while preserves alignment of a local row buffer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = [3]u8;
        \\fn total(n: u8) u8 {
        \\    var sum: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < n) : (i += 1) {
        \\        var rows: [2]Row align(16) = undefined;
        \\        rows[1][2] = 13 + i;
        \\        if (@intFromPtr(&rows) % 16 != 0) return 1;
        \\        sum += rows[1][2];
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 { return total(3); }
    , "start", 42);
}

test "clearing a vacated tagged union element preserves both neighbours" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u8, text: []const u8 };
        \\fn remove(xs: []U, index: usize) void {
        \\    xs[index] = xs[xs.len - 1];
        \\    xs[xs.len - 1] = undefined;
        \\}
        \\export fn start() u8 {
        \\    var xs = [_]U{ .{ .text = "abc" }, .{ .n = 37 }, .{ .n = 5 } };
        \\    remove(xs[0..2], 0);
        \\    return xs[0].n + xs[2].n;
        \\}
    , "start", 42);
}

test "inferred mutable array copy snapshots a loaded local" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn change(row: *[4]u8) void { row[1] = 33; }
        \\fn read(flag: bool) u8 {
        \\    var row = [4]u8{1,2,3,4};
        \\    change(&row);
        \\    if (flag) {
        \\        var copy = row;
        \\        copy[1] = 9;
        \\        return row[1] + copy[1];
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u8 { return read(true); }
    , "start", 42);
}
