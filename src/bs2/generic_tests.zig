const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const ir = @import("ir");
const memory = @import("memory");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "array bounds follow nested declarations on a captured type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const B = struct { const scalar = struct { const encoded_length = 7; }; };
        \\fn Buffer(comptime T: type) type {
        \\    return struct {
        \\        const Format = T;
        \\        fn size(h: [3]u8) usize {
        \\            const bytes: [h.len + Format.scalar.encoded_length]u8 = @splat(0);
        \\            return bytes.len;
        \\        }
        \\    };
        \\}
        \\export fn start() usize { return Buffer(A).size(@splat(0)) * 10 + Buffer(B).size(@splat(0)); }
    ;
    try tests.checkSource(&s, "const A = struct { const scalar = struct { const encoded_length = 2; }; };\n" ++ body, "start", 60);
    try tests.checkSource(&s, "const A = struct { const scalar = struct { const encoded_length = 4; }; };\n" ++ body, "start", 80);
}

test "inferred error union returns a slice of specialized records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Id = struct { value: u8 };
        \\fn Item(comptime T: type) type { return struct { id: T }; }
        \\fn select(items: []Item(Id), fail: bool) ![]Item(Id) {
        \\    if (fail) return error.Missing;
        \\    return items;
        \\}
        \\export fn start() usize {
        \\    var items = [_]Item(Id){ .{ .id = .{ .value = 7 } }, .{ .id = .{ .value = 40 } } };
        \\    const result = select(&items, false) catch return 1;
        \\    _ = select(result, true) catch return result[1].id.value + result.len;
        \\    return 2;
        \\}
    , "start", 42);
}

test "array result computes its length and specializes its record element independently" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Id = struct { value: u8 };
        \\fn Item(comptime T: type) type { return struct { id: T }; }
        \\fn count(s: []const u8) usize { return s.len - 1; }
        \\fn make(comptime s: []const u8) [count(s)]Item(Id) {
        \\    return .{ .{ .id = .{ .value = 7 } }, .{ .id = .{ .value = 40 } } };
        \\}
        \\export fn start() usize {
        \\    const items = comptime make("abc");
        \\    return items[1].id.value + items.len;
        \\}
    , "start", 42);
}

test "factory method takes the nested record captured from its tagged union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Machine(comptime T: type) type {
        \\    return struct {
        \\        const Mode = union(enum) {
        \\            idle,
        \\            reading: Cursor,
        \\            const Cursor = struct { bytes: []const u8, pos: usize };
        \\        };
        \\        mode: Mode = .idle,
        \\        bias: T,
        \\        fn next(self: *@This()) T {
        \\            switch (self.mode) {
        \\                .idle => return 0,
        \\                .reading => |cursor| return self.read(cursor),
        \\            }
        \\        }
        \\        fn read(self: *@This(), cursor: Mode.Cursor) T {
        \\            return self.bias + cursor.bytes[cursor.pos];
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var m = Machine(u8){ .bias = 1, .mode = .{ .reading = .{ .bytes = "a)", .pos = 1 } } };
        \\    return m.next();
        \\}
    , "start", 42);
}

test "borrow a comptime call's array result as a slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime n: u8) [2]u8 { return .{ 7, n }; }
        \\fn second(items: []const u8) u8 { return items[1]; }
        \\export fn start() u8 { return second(&comptime make(42)); }
    , "start", 42);
}

test "inferred error union returns a direct record factory payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Item(comptime T: type) type { return struct { id: T }; }
        \\fn parse(n: u8) !Item(u8) {
        \\    if (n == 0) return error.Empty;
        \\    return .{ .id = n };
        \\}
        \\export fn start() u8 {
        \\    const it = parse(42) catch return 1;
        \\    _ = parse(0) catch return it.id;
        \\    return 2;
        \\}
    , "start", 42);
}

test "record factory uses sibling record and enum defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Meta = struct { code: u8 = 38 };
        \\const Kind = enum { first, second };
        \\fn Item(comptime T: type) type {
        \\    return struct { id: T, meta: Meta = Meta{}, kind: Kind = .second };
        \\}
        \\export fn start() u8 {
        \\    const it = Item(u8){ .id = 4 };
        \\    if (it.kind != .second) return 1;
        \\    return it.meta.code + it.id;
        \\}
    , "start", 42);
}

test "slice parameter with a direct record factory element" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Item(comptime T: type) type { return struct { id: T }; }
        \\fn second(items: []const Item(u16)) u8 { return @truncate(items[1].id); }
        \\export fn start() u8 {
        \\    const items = [_]Item(u16){ .{ .id = 7 }, .{ .id = 298 } };
        \\    return second(&items);
        \\}
    , "start", 42);
}

test "factory method defaults use the field's declaring file and specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Holder = @import("lib.zig").Holder;
        \\export fn start() u8 {
        \\    const h: Holder = .{};
        \\    return if (h.enabled.raw) h.count.raw else 0;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\const cell = @import("cell.zig");
        \\pub const Holder = struct {
        \\    count: cell.Value(u8) = cell.Value(u8).init(42),
        \\    enabled: cell.Value(bool) = cell.Value(bool).init(true),
        \\};
        },
        .{ .path = "cell.zig", .bytes =
        \\pub fn Value(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn init(v: T) Self { return .{ .raw = v }; }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "anytype row slices retain their byte length through a reflected view" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn View(comptime P: type) type {
        \\    const info = @typeInfo(P).pointer;
        \\    return @Pointer(.slice, info.attrs, info.child, null);
        \\}
        \\fn view(memory: anytype) View(@TypeOf(memory)) { return memory; }
        \\fn release(memory: anytype) usize {
        \\    const bytes: []u8 = @ptrCast(view(memory));
        \\    return bytes.len;
        \\}
        \\fn check(comptime T: type, storage: [*]align(2) u8, count: usize) u8 {
        \\    const ptr: [*]align(@alignOf(T))
    ;
    const tail =
        \\ T = @ptrCast(storage);
        \\    const rows = ptr[0..count];
        \\    const bytes = release(rows);
        \\    if (bytes != count * @sizeOf(T)) return 1;
        \\    return @intCast(bytes);
        \\}
        \\export fn start() u8 {
        \\    var buf: [42]u8 align(2) = undefined;
        \\    return check([3]u16, &buf, 7);
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " const" ++ tail, "start"));
}

test "generic fallible slice results preserve array stride and constness" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn select(comptime T: type, rows: []T, n: usize) error{Short}![]";
    const tail =
        \\T {
        \\    if (n > rows.len) return error.Short;
        \\    return rows[0..n];
        \\}
        \\export fn start() u8 {
        \\    var rows = [2][3]u8{ .{ 1, 2, 3 }, .{ 4, 5, 6 } };
        \\    const part: [][3]u8 = select([3]u8, &rows, 2) catch return 1;
        \\    part[1][2] = 42;
        \\    return rows[1][2];
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ tail, "start"));
}

test "generic factory method returns a captured local record across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Box(comptime T: type) type {
        \\    const Result = struct { value: T };
        \\    return struct {
        \\        pub fn make(comptime args: anytype) Result {
        \\            return Result{ .value = args.n };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Box(u8).make(.{ .n =
    ;
    const tail = " }).value; }";
    try tests.checkSource(&s, head ++ " 42" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ " false" ++ tail, "start"));
    try tests.checkSource(&s, head ++ " 17" ++ tail, "start", 17);
}

test "factory methods capture reflected enum metadata" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Table(comptime E: type) type {
        \\    const info = @typeInfo(E).@"enum";
        \\    return struct {
        \\        pub fn count(comptime n: anytype) u8 {
        \\            if (info.mode == .nonexhaustive) return 0;
        \\            return n + info.field_names.len;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Table(Key).count(40); }
    ;
    try tests.checkSource(&s, "const Key = enum { a, b };\n" ++ source, "start", 42);
    try tests.checkSource(&s, "const Key = enum(u8) { a, _ };\n" ++ source, "start", 0);
    try tests.checkSource(&s, "const Key = enum { a, b, c };\n" ++ source, "start", 43);
}

test "a local result captures an enum factory alias across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Key = enum { a, b };
        \\fn Entry(comptime E: type, comptime T: type) type {
        \\    return struct { key: E, value: T };
        \\}
        \\fn Table(comptime E: type, comptime T: type) type {
        \\    const Cell = Entry(E, T);
        \\    const Result = struct { cell: Cell };
        \\    return struct {
        \\        pub fn make(comptime n: anytype) Result {
        \\            return .{ .cell = .{ .key = .b, .value = n } };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return
    ;
    try tests.checkSource(&s, head ++ " Table(Key, u8).make(42).cell.value; }", "start", 42);
    try testing.expectError(error.UnsupportedExpression, s.compile(head ++ " Table(Key, u8).make(false).cell.value; }", "start"));
    try testing.expect(s.diagnostic.?.reason == .found_bool);
    try tests.checkSource(&s, head ++ " @truncate(Table(Key, u16).make(299).cell.value); }", "start", 43);
}

test "a local result captures an enum factory with an array of slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Key = enum { a, b };
        \\fn Entries(comptime E: type, comptime V: type) type {
        \\    return struct {
        \\        const Value = V;
        \\        values: [@typeInfo(E).@"enum".field_names.len]Value,
        \\    };
        \\}
        \\fn Table(comptime E: type) type {
        \\    const Cells = Entries(E, []const u8);
        \\    const Result = struct { cells: Cells };
        \\    return struct {
        \\        pub fn make() Result { return .{ .cells = .{ .values = undefined } }; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const table = Table(Key).make();
        \\    return @sizeOf(@TypeOf(table));
        \\}
    , "start", 32);
}

test "a local result field forwards its captured type through an imported factory" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const lib = @import("lib.zig");
        \\fn Box(comptime T: type) type {
        \\    const Result = struct { cell: lib.Cell(T) };
        \\    return struct {
        \\        pub fn make(comptime n: anytype) Result {
        \\            return .{ .cell = .{ .value = n } };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ " Box(u8).make(42).cell.value; }" },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Cell(comptime T: type) type { return Custom(T, equal); }
        \\fn equal(a: []const u8, b: []const u8) bool { return a.len == b.len; }
        \\fn Custom(comptime T: type, comptime eq: fn ([]const u8, []const u8) bool) type {
        \\    return struct {
        \\        value: T,
        \\        pub fn matches() bool { return eq("a", "b"); }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ " Box(u8).make(false).cell.value; }";
    try testing.expectError(error.UnsupportedExpression, s.compileFiles(&files, "start"));
    try testing.expect(s.diagnostic.?.reason == .found_bool);
    files[0].bytes = head ++ " @truncate(Box(u16).make(299).cell.value); }";
    try tests.checkFiles(&s, &files, "start", 43);
}

test "array pointer length combines a comptime argument and a namespace constant" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Row = struct { const width = 3; };
        \\fn mark(comptime n: comptime_int, out: *[n * Row.width]u8) void {
        \\    out[out.len - 1] = 42;
        \\}
        \\export fn start() u8 {
        \\    var bytes: [6]u8 = undefined;
        \\    mark(
    ;
    const end = ", &bytes); return bytes[5]; }";
    try tests.checkSource(&s, source ++ "2" ++ end, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "3" ++ end, "start"));
}

test "generic array length uses enum tag bits in parameter order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Kind = enum(u3) { a, b };
        \\const Code = enum(u8) { x, y };
        \\fn pack(comptime A: type, comptime B: type, bytes: anytype) [@bitSizeOf(A) + 2 * @bitSizeOf(B)]u8 {
        \\    return bytes;
        \\}
        \\export fn start() u8 {
        \\    const a = pack(Kind, Code, "
    ;
    const tail =
        \\".*);
        \\    const b = pack(Code, Kind, "abcdefghijklmn".*);
        \\    return a.len + b.len;
        \\}
    ;
    testing.allocator.free(try s.compile(head ++ "abcdefghijklmnopqrs" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "abcdefghijklmnopqr" ++ tail, "start"));
}

test "generic array length combines integer and enum bit sizes with tuple length" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Shade = enum(u16) { red, green };
        \\fn pack(comptime A: type, comptime B: type, items: anytype) [@divExact(@bitSizeOf(A), 8) + @divExact(@bitSizeOf(B), 8) * items.len]u8 {
        \\    return "abcdefg".*;
        \\}
        \\export fn start() u8 {
        \\    const a: [7]u8 = pack(u8, Shade, .{ .red, .green, .red });
        \\    return a.len;
        \\}
    ;
    testing.allocator.free(try s.compile(source, "start"));
}

test "method calls through an imported factory alias retain the enclosing argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const data = @import("units.zig");
        \\fn Table(comptime n: u7) type {
        \\    return struct {
        \\        const Entry = data.Row(n);
        \\        fn read(x: u32) u32 { return Entry.scale(x); }
        \\    };
        \\}
        \\export fn start() u32 { return Table(3).read(5) + Table(2).read(7); }
    };
    var units: Session.Source = .{ .path = "units.zig", .bytes =
        \\pub fn Row(comptime count: comptime_int) type {
        \\    return struct { pub fn scale(x: u32) u32 { return x * count; } };
        \\}
    };
    try tests.checkFiles(&s, &.{ root, units }, "start", 29);
    units.bytes =
        \\pub fn Row(comptime count: comptime_int) type {
        \\    return struct { pub fn scale(x: u32) u32 { return x + count; } };
        \\}
    ;
    try tests.checkFiles(&s, &.{ root, units }, "start", 17);
}

test "array elements follow an imported factory alias in each specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const data = @import("data.zig");
        \\fn Table(comptime n: u7) type {
        \\    return struct {
        \\        const Entry = data.Row(n);
        \\        const Self = @This();
        \\        rows: [6]Entry,
        \\        fn init() Self { return undefined; }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    const a = Table(3).init();
        \\    const b = Table(2).init();
        \\    return @sizeOf(@TypeOf(a)) * 10 + @sizeOf(@TypeOf(b));
        \\}
    };
    const data: Session.Source = .{ .path = "data.zig", .bytes =
        \\pub fn Row(comptime count: comptime_int) type {
        \\    return struct { const width = count; bytes: [width]u8 };
        \\}
    };
    try tests.checkFiles(&s, &.{ root, data }, "start", 192);
}

test "a type argument selects an integer constructor with a reflected width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const score =
        \\fn score(comptime T: type) u32 {
        \\    return if (@typeInfo(T).int.signedness == .signed) @bitSizeOf(T) else 0;
        \\}
    ;
    try tests.checkSource(&s, score ++
        \\fn choose(comptime T: type) u32 {
        \\    const info = @typeInfo(T);
        \\    const Item = if (info.int.signedness == .unsigned) @Int(.signed, info.int.bits) else T;
        \\    return score(Item);
        \\}
        \\export fn start() u32 { return choose(u16) * 100 + choose(i8); }
    , "start", 1608);
    try testing.expectError(error.RuntimeArgument, s.compile(score ++
        \\fn choose(width: u16) u32 {
        \\    const Item = if (true) @Int(.signed, width) else i8;
        \\    return score(Item);
        \\}
        \\export fn start() u32 { return choose(16); }
    , "start"));
}

test "a constant array loop passes an earlier call result to a comptime parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn seed() u32 { return 7; }
        \\fn add(comptime T: type, comptime a: T, b: T) T { return a + b; }
        \\fn build() [3]u32 {
        \\    var arr: [3]u32 = undefined;
        \\    const a = seed();
        \\    for (0..3) |i| arr[i] = add(u32, a, @intCast(i));
        \\    return arr;
        \\}
        \\const values = build();
        \\export fn start() u32 { return values[0] * 100 + values[1] * 10 + values[2]; }
    , "start", 789);
}

test "reflected factory array fields preserve both words of a generic splat result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn init(comptime T: type) T {
        \\    switch (@typeInfo(T)) {
        \\        .@"struct" => |info| {
        \\            var value: T = undefined;
        \\            inline for (info.field_names, info.field_types) |name, Field| {
        \\                @field(value, name) = init(Field);
        \\            }
        \\            return value;
        \\        },
        \\        .array => |info| return @splat(init(info.child)),
        \\        .int => return @as(T, 0x1000000000000002a),
        \\        else => unreachable,
        \\    }
        \\}
        \\fn Item(comptime len: usize) type {
        \\    return struct { data: [len]u128 };
        \\}
        \\export fn start() u8 {
        \\    const a = init(Item(2));
        \\    if (a.data[0] != 0x1000000000000002a or a.data[1] != 0x1000000000000002a) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a factory method alias compares an optional call result across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn size(comptime T: type) ?comptime_int {
        \\    if (@bitSizeOf(T) >= 64) return null;
        \\    return @divExact(64, @bitSizeOf(T));
        \\}
        \\fn Reader(comptime T: type) type {
        \\    return struct {
        \\        fn many() u8 { return 11; }
        \\        fn one() u8 { return 42; }
        \\        const read = if (size(T) != null) many else one;
        \\        fn run() u8 { return read(); }
        \\    };
        \\}
        \\export fn start() u8 { return Reader(
    ;
    try tests.checkSource(&s, source ++ "u64).run(); }", "start", 42);
    try tests.checkSource(&s, source ++ "u32).run(); }", "start", 11);
}

test "a factory method calls a sibling alias selected by labeled breaks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Counter(comptime up: bool) type {
        \\    return struct {
        \\        fn inc(n: u8) u8 { return n + 1; }
        \\        fn dec(n: u8) u8 { return n - 1; }
        \\        const fallback = switch (@import("builtin").cpu.arch) { .wasm32 => inc, else => dec };
        \\        const step = if (up) pick: { break :pick inc; } else pick: { break :pick fallback; };
        \\        fn read() u8 { return step(41); }
        \\    };
        \\}
        \\export fn start() u8 { return Counter(
    ;
    try tests.checkSource(&s, source ++ "true).read(); }", "start", 42);
    try tests.checkSource(&s, source ++ "false).read(); }", "start", 40);
}

test "nested factory constants forward captured integers across imports" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const data = @import("rows.zig");
        \\fn Table(comptime n: u7) type {
        \\    return struct {
        \\        const Entry = data.Row(n);
        \\        const alignment = Entry.unit;
        \\    };
        \\}
        \\fn Store(comptime n: u7) type {
        \\    return struct {
        \\        const Inner = Table(n);
        \\        const alignment = Inner.alignment;
        \\        fn size() u32 { return alignment; }
        \\    };
        \\}
        \\export fn start() u32 { return Store(3).size() * 10 + Store(2).size(); }
    };
    var rows: Session.Source = .{ .path = "rows.zig", .bytes =
        \\pub fn Row(comptime count: comptime_int) type { return struct { pub const unit = count * 4; }; }
    };
    try tests.checkFiles(&s, &.{ root, rows }, "start", 128);
    rows.bytes =
        \\pub fn Row(comptime count: comptime_int) type { return struct { pub const unit = count * 2; }; }
    ;
    try tests.checkFiles(&s, &.{ root, rows }, "start", 64);
}

test "an imported factory alias forwards arguments to a member constant" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 { return lib.Small.width; }
    };
    const factory =
        \\fn Make(comptime n: u11) type { return Inner(n, 4); }
        \\fn Inner(comptime n: u11, comptime extra: u8) type {
        \\    return struct { pub const width = n * 2 + extra; };
        \\}
    ;
    var lib: Session.Source = .{ .path = "lib.zig", .bytes = "pub const Small = Make(19);\n" ++ factory };
    try tests.checkFiles(&s, &.{ root, lib }, "start", 42);
    lib.bytes = "pub const Small = Make(5);\n" ++ factory;
    try tests.checkFiles(&s, &.{ root, lib }, "start", 14);
}

test "comptime block loops update enclosing typed integers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct {
        \\    value: u8,
        \\    fn make(comptime count: u8, x: u8, data: *const [4]u8) Row {
        \\        comptime var index: usize = undefined;
        \\        comptime var extra: u8 = 1;
        \\        comptime {
        \\            index = count;
        \\            while (index > 2) : (index -= 1) {}
        \\            for (0..count) |_| extra += 2;
        \\        }
        \\        return .{ .value = data[index] + x + extra };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const data: [4]u8 = .{ 1, 2, 30, 4 };
        \\    return Row.make(3, 5, &data).value;
        \\}
    , "start", 42);
}

test "a dependent return type follows a field type parameter across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Wire = struct {
        \\    const Header = @import("data.zig").Header;
        \\    fn next(n: @FieldType(Header, "len")) @TypeOf(n) { return n +% 1; }
        \\};
        \\export fn start() u32 { return Wire.next(255); }
    };
    var data: Session.Source = .{ .path = "data.zig", .bytes = "pub const Header = extern struct { len: u8 };" };
    try tests.checkFiles(&s, &.{ root, data }, "start", 0);
    data.bytes = "pub const Header = extern struct { len: u16 };";
    try tests.checkFiles(&s, &.{ root, data }, "start", 256);
}

test "a factory constant follows edits through a qualified type alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Device = struct { pub const wire = @import("format.zig"); };
        \\fn Store(comptime T: type) type {
        \\    return struct {
        \\        pub const Source = T;
        \\        pub const width = Source.wire.count;
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const S = Store(Device);
        \\    var data: [S.width]u8 = undefined;
        \\    data[0] = 1;
        \\    return data.len;
        \\}
    };
    var format: Session.Source = .{ .path = "format.zig", .bytes = "pub const count = 7;" };
    try tests.checkFiles(&s, &.{ root, format }, "start", 7);
    format.bytes = "pub const count = 19;";
    try tests.checkFiles(&s, &.{ root, format }, "start", 19);
}

test "a specialized argument reads an array dimension through a captured namespace member" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Plan = @import("plan.zig");
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        pub const Item = T.Item;
        \\        pub const width = Item.width;
        \\        n: u8,
        \\        fn init(n: u8) @This() { return .{ .n = n }; }
        \\    };
        \\}
        \\fn read(comptime T: type, ctx: T, data: [T.width]u8) u8 {
        \\    return ctx.n + data[data.len - 1];
        \\}
        \\export fn start() u8 {
        \\    const ctx = Box(Plan).init(14);
        \\    return read(@TypeOf(ctx), ctx, .{ 1, 2, 9 });
        \\}
    };
    const plan = "pub const Item = Cell; const Cell = struct { pub const width = ";
    var lib: Session.Source = .{ .path = "plan.zig", .bytes = plan ++ "3; };" };
    try tests.checkFiles(&s, &.{ root, lib }, "start", 23);
    lib.bytes = plan ++ "2; };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&.{ root, lib }, "start"));
}

test "a nested method parameter captures a record computed in the parent factory" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Wrapper(comptime T: type) type {
        \\    return struct { value: T };
        \\}
        \\fn Factory(comptime T: type) type {
        \\    const Context = Wrapper(T);
        \\    return struct {
        \\        const Entry = struct {
        \\            value: T,
        \\            fn init(ctx: Context) Entry { return .{ .value = ctx.value }; }
        \\        };
        \\        fn get(v: T) T {
        \\            const e = Entry.init(Wrapper(T){ .value = v });
        \\            return e.value;
        \\        }
        \\    };
        \\}
        \\export fn start() u32 { return Factory(u32).get(300) + Factory(u8).get(7); }
    ;
    try tests.checkSource(&s, source, "start", 307);
}

test "a nested method result preserves the row width of an aliased array field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Row = [2]u8;
        \\const Context = struct { value: u32 };
        \\fn Factory(comptime T: type) type {
        \\    return struct {
        \\        const Entry = struct {
        \\            value: T,
        \\            table: [3]Row = undefined,
        \\            fn init(ctx: Context) Entry { return .{ .value = ctx.value }; }
        \\        };
        \\    };
        \\}
        \\export fn start() u32 {
        \\    const e = Factory(u32).Entry.init(.{ .value = 42 });
        \\    return e.value + @sizeOf(@TypeOf(e));
        \\}
    ;
    try tests.checkSource(&s, source, "start", 54);
}

test "a nested method result uses a sibling record with an aliased type parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Point = struct { x: u8, y: u8 };
        \\fn Store(comptime T: type) type {
        \\    return struct {
        \\        pub const Item = T;
        \\        pub const Entry = struct { data: Item };
        \\        pub const Pair = struct {
        \\            entry: Entry,
        \\            pub fn make(x: u8) Pair {
        \\                return .{ .entry = .{ .data = .{ .x = x, .y = 7 } } };
        \\            }
        \\        };
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const S = Store(Point);
        \\    const pair = S.Pair.make(35);
        \\    return pair.entry.data.x - pair.entry.data.y;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 28);
}

test "a factory field uses a sibling array alias in a record returned by value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Shelf(comptime count: usize) type {
        \\    return struct {
        \\        const Slots = [count]u16;
        \\        items: Slots,
        \\    };
        \\}
        \\const Storage = Shelf(3);
        \\const Cart = struct {
        \\    storage: Storage,
        \\    const Options = struct {};
        \\    fn init(_: Options) Cart {
        \\        return .{ .storage = .{ .items = .{ 11, 24, 42 } } };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const c = Cart.init(.{});
        \\    return @intCast(c.storage.items[2] - c.storage.items[0]);
        \\}
    ;
    try tests.checkSource(&s, source, "start", 31);
}

test "a nested field follows a factory alias into an imported namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Device = struct { pub const wire = @import("wire.zig"); };
        \\fn Store(comptime T: type) type {
        \\    return struct {
        \\        pub const Source = T;
        \\        pub const Entry = struct { data: Source.wire.Bytes };
        \\        pub const Pair = struct {
        \\            entry: Entry,
        \\            pub fn make(x: u8) Pair {
        \\                return .{ .entry = .{ .data = .{ x, 4, 7 } } };
        \\            }
        \\        };
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const S = Store(Device);
        \\    const pair = S.Pair.make(35);
        \\    return pair.entry.data[0] - pair.entry.data[2];
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "wire.zig", .bytes = "const count = 3; pub const Bytes = [count]u8;" },
    }, "start", 28);
}

test "type switch distinguishes factory captures and rejects equivalent labels" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Box(comptime n: u8) type { return struct { pub const size = n; }; }
        \\const Small = Box(1);
        \\const Other = Box(3);
        \\fn Choose(comptime T: type) type {
        \\    const N = switch (T) { Small => 1, Large => 2, else => 3 };
        \\    return struct { pub const value = N; };
        \\}
        \\export fn start() u8 {
        \\    const A = Choose(Small);
        \\    const B = Choose(Large);
        \\    const C = Choose(Other);
        \\    return A.value * 100 + B.value * 10 + C.value;
        \\}
        \\const Large = Box(
    ;
    try tests.checkSource(&s, source ++ "2);", "start", 123);
    try testing.expectError(error.DuplicateSwitchValue, s.begin(source ++ "1);", "start"));
}

test "a method returns a record array sized by a comptime sum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Item = struct {
        \\    const Data = @import("data.zig").Data;
        \\    data: Data,
        \\    fn repeat(item: Item, comptime count: usize) [1 + count]Item {
        \\        var items: [1 + count]Item = @splat(item);
        \\        items[0].data.n = 2;
        \\        return items;
        \\    }
        \\    fn total(item: Item) usize {
        \\        const a = repeat(item, 0);
        \\        const b = repeat(item, 2);
        \\        return a[0].data.n + b[2].data.n + b.len;
        \\    }
        \\};
        \\export fn start() usize {
        \\    return Item.total(.{ .data = .{ .n = 37 } });
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "data.zig", .bytes = "pub const Data = struct { n: u8 };" },
    }, "start", 42);
}

test "a generic function takes record and byte arrays of the same length by value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { x: u32, y: u32 };
        \\fn sum(comptime n: usize, rows: [n]Row, bytes: [n][2]u8) u32 {
        \\    var total: u32 = 0;
        \\    for (rows, bytes, 0..) |row, pair, i| {
        \\        total += row.y + pair[i];
        \\    }
        \\    return total;
        \\}
        \\export fn start() u32 {
        \\    const a = Row{ .x = 8, .y = 11 };
        \\    const b = Row{ .x = 9, .y = 23 };
        \\    return sum(2, .{ a, b }, .{ .{ 3, 7 }, .{ 1, 5 } });
        \\}
    , "start", 42);
}

test "a counted record array borrows byte slices beside nested values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Table = struct {
        \\    const Header = struct { bytes: [2]u8 };
        \\    const Row = struct { header: Header, text: []const u8 };
        \\    fn read(comptime count: usize, rows: [count]Row) u8 {
        \\        return rows[0].header.bytes[1] + rows[1].text[0];
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var bytes = [2]u8{ 31, 9 };
        \\    var rows = [_]Table.Row{
        \\        .{ .header = .{ .bytes = .{ 2, 5 } }, .text = "abc" },
        \\        .{ .header = .{ .bytes = .{ 3, 7 } }, .text = &bytes },
        \\    };
        \\    if (Table.read(2, rows) != 36) return 1;
        \\    const next = Table.Header{ .bytes = .{ 8, 11 } };
        \\    rows[0].header = next;
        \\    return Table.read(rows.len, rows);
        \\}
    , "start", 42);
}

test "a nested method resolves its parent helper and array result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct {
        \\    const Adjust = struct { fn apply(x: u8) u8 { return x + 3; } };
        \\    const Table = struct {
        \\        const width = 2;
        \\        fn row(x: u8) [width]u8 { return .{ x, x + 1 }; }
        \\        const Reader = struct {
        \\            fn read(x: u8) u8 {
        \\                const values = row(x);
        \\                return Adjust.apply(values[1]);
        \\            }
        \\        };
        \\    };
        \\};
        \\export fn start() u8 { return Outer.Table.Reader.read(38); }
    , "start", 42);
}

test "a method initializes a generic array result from an imported splat" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Table = struct {
        \\    const values = @import("values.zig");
        \\    fn read(comptime n: usize) [n]u8 {
        \\        var result = values.initial;
        \\        result[0] = 11;
        \\        return result;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const row = Table.read(3);
        \\    return row[0] + row[2];
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "values.zig", .bytes = "pub const initial: [3]u8 = @splat(31);" },
    }, "start", 42);
}

test "a factory method takes a pointer to rows named by a sibling array alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const grid = @import("grid.zig");
        \\export fn start() u8 {
        \\    const rows = [2][3]u8{ .{ 1, 2, 3 }, .{ 5, 7, 19 } };
        \\    return grid.Wide.last(2, &rows);
        \\}
    ;
    const grid =
        \\fn Grid(comptime width: usize) type {
        \\    return struct {
        \\        const Row = [width]u8;
        \\        pub fn last(comptime n: usize, rows: *const [n]Row) u8 {
        \\            return rows[n - 1][width - 1];
        \\        }
        \\    };
        \\}
        \\pub const Wide = Grid(3);
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "grid.zig", .bytes = grid },
    }, "start", 19);
}

test "a comptime anytype factory captures a struct from a namespace path" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Ns = struct {
        \\    pub const core = struct {
        \\        pub const implementation = struct {
        \\            pub const Item = struct { pub const width = 42; };
        \\            pub const Empty = struct { pub const width = 0; };
        \\        };
        \\    };
        \\};
        \\fn Box(comptime T: anytype) type {
        \\    comptime if (T.width == 0) @compileError("empty");
        \\    return struct { pub const size = T.width; };
        \\}
        \\export fn start() u8 { const T = Result; return T.size; }
        \\const Result = Box(Ns.core.implementation.
    ;
    try tests.checkSource(&s, source ++ "Item);", "start", 42);
    try testing.expectError(error.ComptimeError, s.begin(source ++ "Empty);", "start"));
    try testing.expectEqualStrings("empty", s.diagnostic.?.reason.lowering);
}

test "a namespace reexports a guarded root type call through its own import" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const grid =
        \\fn Box(comptime rows: u7, comptime cols: u9) type {
        \\    comptime if (rows == 0) @compileError("empty");
        \\    return struct { pub const width = cols + rows; };
        \\}
        \\pub const Grid = Box(
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Ns = struct {
        \\    const variants = @import("lib.zig");
        \\    pub const Item = variants.Grid;
        \\};
        \\export fn start() u16 { const T = Ns.Item; return T.width; }
        },
        .{ .path = "lib.zig", .bytes = grid ++ "1, 128);" },
    };
    try tests.checkFiles(&s, &files, "start", 129);
    files[1].bytes = grid ++ "128, 128);";
    try testing.expectError(error.ArgumentOutOfRange, s.compileFiles(&files, "start"));
}

test "factory result retains a named array and both words of a wide default" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = [2]u64;
        \\fn Box(comptime pair: Pair) type {
        \\    return struct {
        \\        const Self = @This();
        \\        values: Pair,
        \\        total: u128 = (1 << 80) | 23,
        \\        pub fn init() Self {
        \\            return .{ .values = pair };
        \\        }
        \\    };
        \\}
        \\const seed = Pair{ 4, 7 };
        \\const A = Box(seed);
        \\export fn start() u8 {
        \\    const a = A.init();
        \\    if (a.total != 0x100000000000000000017) return 0;
        \\    return @intCast(a.values[0] + 2 * a.values[1]);
        \\}
    , "start", 18);
}

test "a returned array type retains its row and length across files and edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const grid = @import("grid.zig");
        \\export fn start() u8 {
        \\    const T = grid.Rows(n);
        \\    if (T != [n + 1][4]u32) return 1;
        \\    if (T == [n + 1][4]i32) return 2;
        \\    if (T == grid.Rows(n + 1)) return 3;
        \\    return @sizeOf(grid.Box(n));
        \\}
        \\const n =
    ;
    const grid =
        \\pub fn Rows(comptime count: usize) type {
        \\    return [count + 1][4]u32;
        \\}
        \\pub fn Box(comptime count: usize) type {
        \\    return struct { data: Rows(count) };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "2;" },
        .{ .path = "grid.zig", .bytes = grid },
    };
    try tests.checkFiles(&s, &files, "start", 48);
    files[0].bytes = root ++ "4;";
    try tests.checkFiles(&s, &files, "start", 80);
}

test "a comptime record carries an imported file as a type alongside a ZON value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Params = struct { module: type };
        \\fn Box(comptime params: Params) type {
        \\    return struct {
        \\        pub fn read() u8 { return params.module.answer; }
        \\    };
        \\}
        \\const B = Box(.{ .module = @import("lib.zig") });
        \\export fn probe() u8 {
        \\    const n: u8 = @import("n.zon");
        \\    return B.read() + n;
        \\}
    };
    var lib: Session.Source = .{ .path = "lib.zig", .bytes = "pub const answer = 42;" };
    const n: Session.Source = .{ .path = "n.zon", .bytes = "17" };
    try tests.checkFiles(&s, &.{ root, lib, n }, "probe", 59);
    lib.bytes = "pub const answer = 5;";
    try tests.checkFiles(&s, &.{ root, lib, n }, "probe", 22);
}

test "a returned type switch checks the selected void or integer result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn make(T: type) T {
        \\    return switch (@typeInfo(T)) {
        \\        .void =>
    ;
    const suffix =
        \\        else => @compileError("unexpected type"),
        \\    };
        \\}
        \\export fn start() u8 { make(void); return make(u8); }
    ;
    try tests.checkSource(&s, prefix ++ "{}, .int => 42," ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "42, .int => 42," ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "{}, .int => {}," ++ suffix, "start"));
}

test "anonymous factory result lays out sibling types with a computed field size" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Config = struct { count: usize };
        \\fn Grid(comptime p: Config) type {
        \\    return struct {
        \\        fn width() usize { return p.count + 3; }
        \\        pub const Row = struct { data: [width() * p.count]u8 };
        \\        pub const Mark = struct { value: u32 };
        \\        pub fn make(x: u32) struct { row: Row, mark: Mark } {
        \\            var row: Row = undefined;
        \\            row.data[0] = 5;
        \\            return .{ .row = row, .mark = .{ .value = x } };
        \\        }
        \\    };
        \\}
        \\const G = Grid(.{ .count = 3 });
        \\const H = Grid(.{ .count = 2 });
        \\export fn probe() usize {
        \\    const pair = G.make(19);
        \\    const second = H.make(17);
        \\    return second.row.data.len + pair.row.data.len + pair.mark.value + pair.row.data[0];
        \\}
    ;
    try tests.checkSource(&s, source, "probe", 52);
}

test "anonymous method result captures factory records through a nested builder" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Pair(comptime T: type) type {
        \\    return struct {
        \\        const Left = struct { x: T };
        \\        const Right = struct { y: u8 };
        \\        pub const Builder = struct {
        \\            pub fn make(x: T) struct { a: Left, b: Right } {
        \\                return .{ .a = .{ .x = x }, .b = .{ .y = 7 } };
        \\            }
        \\        };
        \\    };
        \\}
        \\export fn probe() u32 {
        \\    const small = Pair(u8).Builder.make(35);
        \\    const large = Pair(u32).Builder.make(1000);
        \\    return large.a.x + small.a.x + large.b.y;
        \\}
    , "probe", 1042);
}

test "reified field arrays freeze optional defaults before the next iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const std = @import("std");
        \\fn Box(comptime Fields: type) type {
        \\    return struct {
        \\        const Values = blk: {
        \\            var names: [3][]const u8 = undefined;
        \\            var types: [3]type = undefined;
        \\            var attrs: [3]std.lang.Type.Struct.FieldAttributes = undefined;
        \\            const info = @typeInfo(Fields).@"struct";
        \\            for (info.field_names, info.field_types, &names, &types, &attrs) |name, T, *n, *t, *a| {
        \\                n.* = name;
        \\                t.* = ?T;
        \\                const d: ?
    ;
    const tail =
        \\ = null;
        \\                a.* = .{ .default_value_ptr = &d };
        \\            }
        \\            break :blk @Struct(.auto, null, &names, &types, &attrs);
        \\        };
        \\        pub fn read(v: Values) u64 {
        \\            if (v.x != null or v.y == null) return 1;
        \\            return v.z orelse 42;
        \\        }
        \\    };
        \\}
        \\export fn probe() u64 {
        \\    const B = Box(struct { x: i32, y: bool, z: u64 });
        \\    return B.read(.{ .y = true });
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "T" ++ tail },
        .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes =
        \\pub const Type = union(enum) {
        \\    pub const Struct = struct { pub const FieldAttributes = struct { default_value_ptr: ?*const anyopaque = null }; };
        \\};
        },
    };
    try tests.checkFiles(&s, &files, "probe", 42);
    files[0].bytes = head ++ "u16" ++ tail;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "probe"));
}

test "qualified literal reads a reified member block's default" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Kind = enum { first, second,
        \\    const Values = blk: {
        \\        const n: u8 = 42;
        \\        break :blk @Struct(.auto, null, &.{"count"}, &.{u8}, &.{.{ .default_value_ptr = &n }});
        \\    };
        \\};
        \\export fn probe() u8 { return @field(Kind.Values{}, "count") - @field(Kind.Values{ .count = 7 }, "count"); }
    ;
    try tests.checkSource(&s, source, "probe", 35);
}

test "factory method parameter resolves a reified sibling block in its specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Values = blk: {
        \\            break :blk @Struct(.auto, null, &.{"x"}, &.{T}, &.{.{}});
        \\        };
        \\        pub fn read(v: Values) u16 { return v.x; }
        \\    };
        \\}
        \\export fn probe() u16 {
        \\    const A = Box(u8);
        \\    const B = Box(u16);
        \\    return A.read(.{ .x =
    ;
    const tail = " }) + B.read(.{ .x = 300 }); }";
    try tests.checkSource(&s, source ++ "2" ++ tail, "probe", 302);
    try testing.expectError(error.OutOfRange, s.compile(source ++ "300" ++ tail, "probe"));
}

test "computed pointer result keeps the selected field type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Access(comptime Fields: type) type {
        \\    return struct {
        \\        const Key = enum { flag, number };
        \\        fn Field(comptime key: Key) type {
        \\            return @typeInfo(Fields).@"struct".field_types[@backingInt(key)];
        \\        }
        \\        pub fn ptr(p: [*]align(@alignOf(Fields)) u8, comptime key: Key) *Field(key) {
        \\            return @ptrCast(@alignCast(p));
        \\        }
        \\        pub fn read(p: [*]align(@alignOf(Fields)) const u8, comptime key: Key) *const Field(key) {
        \\            return @ptrCast(@alignCast(p));
        \\        }
        \\    };
        \\}
        \\export fn probe() u8 {
        \\    const A = Access(struct { flag: bool, number: u32 });
        \\    var bytes: [8]u8 align(4) = undefined;
        \\    A.ptr(&bytes, .flag).* = true;
        \\    const number: *u32 = A.ptr(bytes[4..],
    ;
    const tail =
        \\);
        \\    number.* = 0x12345629;
        \\    const flag: *const bool = A.read(&bytes, .flag);
        \\    return @as(u8, @truncate(number.*)) + @intFromBool(flag.*);
        \\}
    ;
    try tests.checkSource(&s, source ++ ".number" ++ tail, "probe", 42);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ ".flag" ++ tail, "probe"));
    try testing.expectError(error.TypeMismatch, s.compile(source ++ ".number); A.read(&bytes, .flag).* = false; return @truncate(number.*); }", "probe"));
}

test "generic many pointer alignment follows the captured record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Reader(comptime Fields: type) type {
        \\    return struct {
        \\        pub fn read(p: [*]align(@alignOf(Fields)) const u8, comptime n: u8) u8 {
        \\            return p[0] + n;
        \\        }
        \\    };
        \\}
        \\export fn probe() u8 {
        \\    const bytes: [1]u8 align(8) = .{39};
        \\    const p: [*]align(4) const u8 = &bytes;
        \\    const R = Reader(struct { x: u8, y:
    ;
    const tail = " }); return R.read(p, 3); }";
    try tests.checkSource(&s, source ++ "u32" ++ tail, "probe", 42);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "u64" ++ tail, "probe"));
    try tests.checkSource(&s, source ++ "u16" ++ tail, "probe", 42);
}

test "non-generic many pointer checks captured alignment and element type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Writer(comptime Fields: type) type {
        \\    return struct {
        \\        pub fn put(p: [*]align(@alignOf(Fields)) u8, n: u8) void { p[0] = n; }
        \\    };
        \\}
        \\export fn probe() u8 {
        \\    const W = Writer(struct { x: u8, y: u32 });
        \\    var bytes: [8]u8 align(8) = undefined;
        \\    const p: [*]align(
    ;
    const tail = " = @ptrCast(&bytes); W.put(p, 42); return bytes[0]; }";
    try tests.checkSource(&s, source ++ "4) u8" ++ tail, "probe", 42);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "2) u8" ++ tail, "probe"));
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "4) u16" ++ tail, "probe"));
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "4) const u8" ++ tail, "probe"));
    try tests.checkSource(&s, source ++ "8) u8" ++ tail, "probe", 42);
}

test "anonymous array elements capture a local factory result by type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Holder(comptime n: usize) type {
        \\    return struct { data: [n]u64, len: usize };
        \\}
        \\fn sum(x: usize, y: usize) usize {
        \\    const Box = Holder(4);
        \\    const first: Box = .{ .data = @splat(0), .len = x };
        \\    const second: Box = .{ .data = @splat(0), .len = y };
        \\    var total: usize = 0;
        \\    for ([_]struct { a: Box, b: Box, flag: u1 }{
        \\        .{ .a = first, .b = second, .flag = 0 },
        \\        .{ .a = second, .b = first, .flag = 1 },
        \\    }) |row| {
        \\        total += row.a.len;
        \\        if (row.flag == 1) total += row.b.len;
        \\    }
        \\    return total;
        \\}
        \\export fn start() usize { return sum(7, 3); }
    , "start", 17);
}

test "factory callback prototype captures a local record beside a named result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Order = enum { lt, gt };
        \\fn Pair(comptime T: type, comptime compare: fn (T, T) Order) type {
        \\    return struct {
        \\        pub fn before(a: T, b: T) bool { return compare(a, b) == .lt; }
        \\    };
        \\}
        \\export fn probe() u8 {
        \\    const Item = struct { size: u32 };
        \\    const P = Pair(Item, struct {
        \\        fn order(a: Item, b: Item) Order { return if (a.size < b.size) .lt else .gt; }
        \\    }.order);
        \\    return @intFromBool(P.before(.{ .size = 3 }, .{ .size = 9 }));
        \\}
    , "probe", 1);
}

test "factory member type call receives its captured record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Meta = struct {
        \\    fn Tag(comptime T: type) type {
        \\        return @Enum(u8, .exhaustive, @typeInfo(T).@"struct".field_names, &.{3, 7});
        \\    }
        \\    fn Values(comptime T: type) type {
        \\        const names = @typeInfo(T).@"struct".field_names;
        \\        return @Struct(.auto, null, names, &@splat(u8), &@splat(.{}));
        \\    }
        \\};
        \\fn Flags(comptime Fields: type) type {
        \\    return struct {
        \\        pub const Field = Meta.Tag(Fields);
        \\        pub const count = @typeInfo(Fields).@"struct".field_names.len;
        \\        const Active = Meta.Values(Fields);
        \\        pub fn read(v: Active) u8 { return v.b; }
        \\    };
        \\}
        \\export fn probe() u8 {
        \\    const F = Flags(struct { a: u32, b: bool });
        \\    return @backingInt(F.Field.b) + @as(u8, @intCast(F.count)) + F.read(.{ .a = 5, .b = 22 });
        \\}
    , "probe", 31);
}

test "reflected slice child keeps the local record layout in an array pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn empty(items: anytype) usize {
        \\    const T = @typeInfo(@TypeOf(items)).pointer.child;
        \\    const p: *[0]T = @ptrFromInt(16);
        \\    return @intFromPtr(p) + @sizeOf(T);
        \\}
        \\export fn probe() u8 {
        \\    const Item = struct { a: u32, b: u8 };
        \\    const items: []const Item = &.{};
        \\    return @intCast(empty(items));
        \\}
    , "probe", 24);
}

test "anytype sees the selected nested switch arm's integer type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn score(x: anytype) u8 { return @as(u8, @intCast(x)) + @bitSizeOf(@TypeOf(x)); }
        \\fn forward(x: anytype) u8 {
        \\    return score(switch (@typeInfo(@TypeOf(x))) {
        \\        .int => |info| switch (info.signedness) {
        \\            .unsigned => x,
        \\            .signed => @as(u8, @intCast(x)),
        \\        },
        \\        else => @compileError("not an integer"),
        \\    });
        \\}
        \\export fn start() u8 { return forward(@as(u16, 11)) + forward(@as(i16, 7)); }
    , "start", 42);
}

test "an integer cast width can adjust the captured bit count" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn width(x: anytype) u8 { return @bitSizeOf(@TypeOf(x)); }
        \\fn forward(x: anytype) u8 {
        \\    return width(switch (@typeInfo(@TypeOf(x))) {
        \\        .int => |info| switch (info.signedness) {
        \\            .unsigned => @as(@Int(.signed, info.bits + 1), x),
        \\            .signed => @as(@Int(.unsigned, info.bits -| 1), @intCast(x)),
        \\        },
        \\        else => @compileError("not an integer"),
        \\    });
        \\}
        \\export fn start() u8 { return 2 * forward(@as(u16, 11)) + forward(@as(i8, 7)); }
    , "start", 41);
}

test "a file container supplies the result type for a dot call in a generic function" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\box: Box,
        \\const Box = @import("box.zig");
        \\const Self = @This();
        \\pub fn init(n: u8) Self { return .{ .box = .{ .n = n } }; }
        \\fn read(T: type, n: T) u8 {
        \\    var item: @This() = .init(n);
        \\    item.box.n += 1;
        \\    return item.box.n;
        \\}
        \\export fn answer() u8 { return read(u8, 41); }
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "box.zig", .bytes = "n: u8," },
    }, "answer", 42);
}

test "typed local copies an aligned array field of a factory instance" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Box(comptime n: usize) type {
        \\    return struct {
        \\        data: [n]u32 align(16),
        \\        fn read(self: *@This()) u32 {
        \\            var copy:
    ;
    const tail =
        \\u32 = self.data;
        \\            self.data[0] = 15;
        \\            copy[1] = 20;
        \\            if (self.data[0] != 15 or copy[1] != 20) return 0;
        \\            return copy[0] + self.data[1];
        \\        }
        \\    };
        \\}
        \\const Pair = Box(2);
        \\export fn start() u32 {
        \\    var box: Pair = .{ .data = .{ 12, 30 } };
        \\    return box.read();
        \\}
    ;
    try tests.checkSource(&s, head ++ "[2]" ++ tail, "start", 42);
    try testing.expectError(error.ArrayLengthMismatch, s.begin(head ++ "[3]" ++ tail, "start"));
}

test "nested formatting at comptime passes a record with an inline array through a tuple" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const View = struct {
        \\    bytes: [4]u8,
        \\    name: ?[]const u8,
        \\    fn format(v: *const View) usize {
        \\        const n: usize = if (v.name) |text| text.len else 0;
        \\        return n + v.bytes[3];
        \\    }
        \\};
        \\fn print(args: anytype) usize { return args[0].format() + args[1]; }
        \\fn render(port: u16) usize {
        \\    const v: View = .{ .bytes = .{ 1, 2, 3, 5 }, .name = null };
        \\    return print(.{ v, port });
        \\}
        \\export fn start() usize { return comptime render(37); }
    , "start", 42);
}

test "factory captures a wide integer of a dependent type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Box(comptime T: type, comptime value: T) type {
        \\    return struct {
        \\        n: T,
        \\        pub fn init() @This() { return .{ .n = value }; }
        \\    };
        \\}
        \\export fn start() u8 { return @intCast(Item.init().n >> 120); }
        \\const Item = Box(
    ;
    try tests.checkSource(&s, source ++ "u128, 0x07000000000000000000000000000003);", "start", 7);
    try tests.checkSource(&s, source ++ "u128, 0x87000000000000000000000000000003);", "start", 135);
    try testing.expectError(error.ArgumentOutOfRange, s.begin(source ++ "u127, 0x87000000000000000000000000000003);", "start"));
}

test "comptime anytype supplies the return type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Box(comptime U: type) type {
        \\    return struct {
        \\        n: U,
        \\        pub fn init(n: U) @This() { return .{ .n = n }; }
        \\    };
        \\}
        \\const Item = Box(u8);
        \\fn make(comptime T: anytype, n: anytype) T { return T.init(n); }
        \\fn read(comptime T: anytype) u8 { return make(T, @as(u8, 7)).n; }
        \\export fn start() u8 { return read(
    ;
    try tests.checkSource(&s, source ++ "Item); }", "start", 7);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "3); }", "start"));
}

test "a comptime anytype follows nested type members through a factory alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const format =
        \\const Page = struct {
        \\    pub const layout = struct { pub const columns = if (wide) 13 else 7; };
        \\};
        \\pub const Book = struct { const page = Page; };
        \\pub fn Reader(comptime Format: type) type {
        \\    return struct { offset: u8, pub const page = Format.page; };
        \\}
        \\const wide =
    ;
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const fmt = @import("format.zig");
        \\fn width(comptime T: anytype, reader: T) u8 {
        \\    const n = T.page.layout.columns;
        \\    return n + reader.offset;
        \\}
        \\export fn start() u8 {
        \\    const reader = fmt.Reader(fmt.Book){ .offset = 4 };
        \\    return width(@TypeOf(reader), reader);
        \\}
    };
    var source: Session.Source = .{ .path = "format.zig", .bytes = format ++ " true;" };
    try tests.checkFiles(&s, &.{ root, source }, "start", 17);
    source.bytes = format ++ " false;";
    try tests.checkFiles(&s, &.{ root, source }, "start", 11);
}

test "a comptime anytype supplies the record type of a later argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Box(comptime n: usize) type {
        \\    return struct {
        \\        pub const width = n;
        \\        base: u8,
        \\        fn init(b: u8) @This() { return .{ .base = b }; }
        \\    };
        \\}
        \\fn read(comptime T: anytype, ctx: T, data: [T.width]u8) u8 {
        \\    return ctx.base + data[T.width - 1];
        \\}
        \\export fn start() u8 {
        \\    const ctx = Box(3).init(14);
        \\    return read(@TypeOf(ctx),
    ;
    try tests.checkSource(&s, source ++ "ctx, .{ 1, 2, 9 }); }", "start", 23);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "Box(2).init(14), .{ 1, 2, 9 }); }", "start"));
}

test "comptime scratch array of captured records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        rows: *const Rows,
        \\        len: u32,
        \\        const Rows = struct { items: [*]const T };
        \\        fn index(self: @This(), out: []u32) void { out[0] = @intCast(self.rows.items[0].contents.len); }
        \\        fn swap(a: *T, b: *T) void { const tmp = a.*; a.* = b.*; b.* = tmp; }
        \\        fn fill(pairs: anytype, vals: []T) void {
        \\            vals[0] = pairs[0][1];
        \\            vals[1] = pairs[1][1];
        \\            swap(&vals[0], &vals[1]);
        \\        }
        \\        inline fn init(comptime pairs: anytype) @This() {
        \\            comptime {
        \\                var vals: [pairs.len]T = undefined;
        \\                fill(pairs, &vals);
        \\                const copy = vals;
        \\                var table = @This(){ .rows = &.{ .items = &copy }, .len = 0 };
        \\                var indexes: [1]u32 = undefined;
        \\                table.index(&indexes);
        \\                table.len = indexes[0];
        \\                return table;
        \\            }
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const Item = struct { contents: []const u8 };
        \\    const table = Table(Item).init(.{ .{ "a", Item{ .contents = "xx" } }, .{ "b", Item{ .contents = "*" } } });
        \\    return @intCast(table.rows.items[0].contents[0] + table.len);
        \\}
    , "start", 43);
}

test "factory array default captures a record element" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        values: [*]const T = &empty,
        \\        count: u8 = 42,
        \\        const empty = [0]T{};
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const Item = struct { contents: []const u8 };
        \\    const table = Table(Item){};
        \\    return table.count;
        \\}
    , "start", 42);
}

test "local record in comptime tuple pairs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u16) { a = 0, b = 8, _ };
        \\inline fn read(comptime pairs: anytype) u8 {
        \\    return pairs[0][1].contents[0];
        \\}
        \\export fn start() u8 {
        \\    const Item = struct { contents: []const u8, kind: Kind };
        \\    return read(.{ .{ "key", Item{ .contents = "*", .kind = .b } } });
        \\}
    , "start", 42);
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\inline fn read(comptime pairs: anytype) u8 { return pairs[0][1].n; }
        \\fn run(n: u8) u8 {
        \\    const Item = struct { n: u8 };
        \\    return read(.{ .{ "key", Item{ .n = n } } });
        \\}
        \\export fn start() u8 { return run(42); }
    , "start"));
}

test "computed result types use comptime integers in helper arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Word(comptime base: comptime_int, comptime extra: comptime_int) type {
        \\    return @Int(.unsigned, base + extra);
        \\}
        \\fn narrow(x: anytype, comptime n: comptime_int) Word(2, n - 1) {
        \\    return @truncate(x);
        \\}
        \\export fn start() u8 {
        \\    const x: u16 = 253;
        \\    return if (narrow(x, 2) == 5 and narrow(x, 6) == 125) 7 else 0;
        \\}
    , "start", 7);
}

test "return type selects a declaration on each comptime type argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flag = struct { const Output = bool; const empty = false; };
        \\const Text = struct { const Output = ?[:0]const u8; const empty = null; };
        \\fn read(comptime S: type) S.Output {
        \\    return S.empty;
        \\}
        \\export fn start() u8 {
        \\    return if (!read(Flag) and read(Text) == null) 37 else 0;
        \\}
    , "start", 37);
}

test "dependent overflow tuples pass multiword vectors at runtime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = @Vector(2, u129);
        \\fn same(expected: anytype, actual: @TypeOf(expected)) bool {
        \\    return @reduce(.And, expected[0] == actual[0]) and @reduce(.And, expected[1] == actual[1]);
        \\}
        \\fn check(comptime T: type, x: T) bool {
        \\    const expected = @addWithOverflow(T{ 1 << 128, 3 }, T{ 1 << 128, 7 });
        \\    return same(expected, @addWithOverflow(x, T{ 1 << 128, 7 }));
        \\}
        \\export fn start() u8 {
        \\    return if (check(V, V{ 1 << 128, 3 }) and !check(V, V{ 0, 3 })) 7 else 0;
        \\}
    , "start", 7);
}

test "dependent null arguments compare as the singleton null value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn same(a: anytype, b: @TypeOf(a)) bool {
        \\    return a == b and !(a != b);
        \\}
        \\export fn start() u8 {
        \\    return if (same(null, null)) 7 else 0;
        \\}
    , "start", 7);
}

test "anonymous fields carry present and absent optional local records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(v: anytype) u8 {
        \\    const types = @typeInfo(@TypeOf(v)).@"struct".field_types;
        \\    if (types[0] != types[1] or types[0] != @TypeOf(v.a)) unreachable;
        \\    if (v.b != null) unreachable;
        \\    return v.a.?.x;
        \\}
        \\export fn start() u8 {
        \\    const S = struct { x: u8 };
        \\    return read(.{ .a = @as(?S, .{ .x = 7 }), .b = @as(?S, null) });
        \\}
    , "start", 7);
}

test "anonymous comptime integer fields preserve signed spills and reflected defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(v: anytype) u8 {
        \\    const info = @typeInfo(@TypeOf(v)).@"struct";
        \\    if (info.field_types[0] != comptime_int) unreachable;
        \\    const a: *const comptime_int = @ptrCast(@alignCast(info.field_attrs[0].default_value_ptr.?));
        \\    if (a.* != (1 << 130) + 11 or v.neg != -((1 << 130) + 4)) unreachable;
        \\    return v.pos + v.neg;
        \\}
        \\export fn start() u8 {
        \\    return read(.{ .pos = 1361129467683753853853498429727072845835, .neg = -1361129467683753853853498429727072845828 });
        \\}
    , "start", 7);
}

test "dependent enum literal arguments compare their names" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn same(a: anytype, b: @TypeOf(a)) bool { return a == b; }
        \\export fn start() u8 {
        \\    if (same(.hot, .cold)) return 1;
        \\    return if (same(.@"hot tea", .@"hot tea")) 42 else 2;
        \\}
    , "start", 42);
}

test "anonymous argument keeps enum literal and named enum distinct" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { @"hot tea", cold };
        \\fn names(x: anytype) usize {
        \\    const info = @typeInfo(@TypeOf(x)).@"struct";
        \\    const fields = info.field_types;
        \\    if (fields[0] != @TypeOf(.cold) or fields[1] != Kind) return 0;
        \\    if (info.field_attrs[0].default_value_ptr) |ptr| {
        \\        const default: *const fields[0] = @ptrCast(@alignCast(ptr));
        \\        return @tagName(default.*).len * 10 + @tagName(x.b).len;
        \\    }
        \\    return 1;
        \\}
        \\export fn start() usize { return names(.{ .a = .@"hot tea", .b = Kind.cold }); }
    , "start", 74);
}

test "generic operands cast a volatile byte array to a scalar pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn View(comptime B: type) type {
        \\    var attrs = @typeInfo(B).pointer.attrs;
    ;
    const suffix =
        \\    return @Pointer(.one, attrs, u32, null);
        \\}
        \\fn view(bytes: anytype) View(@TypeOf(bytes)) { return @ptrCast(bytes); }
        \\export fn start() u8 {
        \\    const data align(16) = [4]u8{ 42, 1, 2, 3 };
        \\    const bytes = @as(*align(16) const volatile [4]u8, @ptrCast(&data))[0..];
        \\    return @truncate(view(bytes).*);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "attrs.@\"align\" = 8;" ++ suffix, "start", 42);
    inline for (.{ "attrs.@\"volatile\" = false;", "attrs.@\"const\" = false;", "attrs.@\"align\" = 32;" }) |change| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ change ++ suffix, "start"));
    }
}

test "generic operands concatenate named type arrays for inline iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const a = [_]type{ u2, i3 };
        \\    const b = [_]type{ u4 };
        \\    var n: u8 = 0;
        \\    inline for (a ++ b) |T| n = n * 4 + @bitSizeOf(T);
        \\    return n;
        \\}
    , "start", 48);
}

test "comptime callback matches a named record by value and identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Item = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\fn apply(comptime f: fn (Item, u8) u8) u8 { return f(Item{ .n = 37 }, 5); }
        \\fn add(item:
    ;
    const tail =
        \\, x: u8) u8 { return item.n + x; }
        \\export fn start() u8 { return apply(add); }
    ;
    try tests.checkSource(&s, head ++ "Item" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
}

test "a generic method keeps its captured enum parameter type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Key = enum(u16) { first = 300, second = 342 };
        \\fn Table(comptime K: type) type {
        \\    return struct {
        \\        pub fn lookup(base: anytype, key: K) u8 {
        \\            if (key == .first) return 0;
        \\            return @intCast(@backingInt(key) - base);
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    return Table(Key).lookup(@as(u16, 300), Key.second);
        \\}
    , "start", 42);
}

test "dependent slice output through a generic pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fill(T: type, out: *T, input: []const u8) error{Bad}!void {
        \\    out.* = input;
        \\}
        \\fn read(T: type, input: []const u8) error{Bad}!T {
        \\    var value: T = undefined;
        \\    try fill(T, &value, input);
        \\    return value;
        \\}
        \\export fn start() usize { return (read([]const u8, "abc") catch return 0).len; }
    , "start", 3);
}

test "loop replaces a nested record in a local variable" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { flag: bool = false, code: usize = 3 };
        \\const State = struct { options: Options = .{} };
        \\export fn start() usize {
        \\    var state: State = .{};
        \\    var n: usize = 0;
        \\    for ([2]bool{ true, false }) |b| {
        \\        state.options = .{ .flag = b };
        \\        n += state.options.code + @intFromBool(state.options.flag);
        \\        state.options.code = 9;
        \\    }
        \\    return n;
        \\}
    , "start", 7);
}

test "nested statement blocks inside runtime and inline loops" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn add(n: *usize, b: bool) error{Bad}!void { n.* += if (b) @as(usize, 5) else 2; }
        \\fn run() error{Bad}!usize {
        \\    var n: usize = 0;
        \\    for ([2]bool{ true, false }) |b| {
        \\        { try add(&n, b); }
        \\    }
        \\    inline for (.{ true, false }) |b| {
        \\        { try add(&n, b); }
        \\    }
        \\    return n;
        \\}
        \\export fn start() usize { return run() catch 0; }
    , "start", 14);
}

test "generic array helper forwards a sentinel array without iterating its sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn sum(comptime A: type, array: *const A) usize {
        \\    var total: usize = array.len;
        \\    for (array) |elem| total += elem;
        \\    return total + array[array.len];
        \\}
        \\fn pass(val: anytype) usize { return sum(@TypeOf(val), &val); }
        \\export fn start() usize { return pass([3:9]u8{ 2, 5, 8 }); }
    , "start", 27);
}

test "generic error result keeps the enclosing local enum in an anonymous field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn set(pair: anytype) void { pair.x = .a; }
        \\fn fill(out: anytype) void { set(&@field(out, "pair")); }
        \\fn make(T: type, yes: bool) error{Bad}!T {
        \\    const Pair = @typeInfo(T).@"struct".field_types[0];
        \\    const Mode = @typeInfo(Pair).@"struct".field_types[1];
        \\    if (@typeInfo(Mode).@"enum".field_names.len != 3) return error.Bad;
        \\    if (!yes) return error.Bad;
        \\    var value: T = .{ .pair = .{} };
        \\    fill(&value);
        \\    return value;
        \\}
        \\export fn start() u8 {
        \\    const Config = struct {
        \\        const Mode = enum { a, b, c };
        \\        pair: struct { x: Mode = .c, y: Mode = .b },
        \\    };
        \\    const value = make(Config, true) catch return 1;
        \\    return if (value.pair.x == .a and value.pair.y == .b) 42 else 2;
        \\}
    , "start", 42);
}

test "a by-value argument reads the new tag of a local union after a writable loan" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn change(p: anytype) void { p.* = .{ .foo = .{ .x = 42 } }; }
        \\fn read(v: anytype) u32 { return switch (v) { .none => 0, .foo => |f| f.x }; }
        \\export fn start() u32 {
        \\    const U = union(enum) { none, foo: struct { x: u32 } };
        \\    var v: U = .none;
        \\    change(&v);
        \\    return read(v);
        \\}
    , "start", 42);
}

test "forwarded anytype record field addresses keep their pointees" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn write(out: anytype) void {
        \\    if (@TypeOf(out.*) == []const u8) {
        \\        out.* = "ok";
        \\    } else if (@TypeOf(out.*) == bool) {
        \\        out.* = true;
        \\    } else if (@TypeOf(out.*) == u32) {
        \\        out.* = 1234;
        \\    } else out.* = .b;
        \\}
        \\fn update(T: type, value: *T) void {
        \\    inline for (@typeInfo(T).@"struct".field_names) |name| write(&@field(value, name));
        \\}
        \\export fn start() u8 {
        \\    const Config = struct { mode: enum { a, b }, other: enum { b, a }, text: []const u8, flag: bool, count: u32 };
        \\    var value: Config = .{ .mode = .a, .other = .a, .text = "", .flag = false, .count = 0 };
        \\    update(Config, &value);
        \\    if (value.text.len != 2 or !value.flag or value.count != 1234) return 1;
        \\    return if (value.mode == .b and value.other == .b) 42 else 3;
        \\}
    , "start", 42);
}

test "inline switch passes the selected scalar field to a fallible anytype writer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn write(out: anytype, value: u32) error{Zero}!void {
        \\    if (value == 0) return error.Zero;
        \\    out.* = value;
        \\}
        \\fn fill(out: anytype, index: usize, value: u32) !void {
        \\    const names = @typeInfo(@TypeOf(out.*)).@"struct".field_names;
        \\    switch (index) {
        \\        inline 0...(names.len - 1) => |i| try write(&@field(out, names[i]), value),
        \\        else => unreachable,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var pair = struct { a: u32, b: u32 }{ .a = 7, .b = 9 };
        \\    fill(&pair, 1, 35) catch return 1;
        \\    fill(&pair, 0, 0) catch return @intCast(pair.a + pair.b);
        \\    return 2;
        \\}
    , "start", 42);
}

test "reflected enum defaults preserve absence and the declared tag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(T: type) u8 {
        \\    const info = @typeInfo(T).@"struct";
        \\    if (info.field_attrs[0].defaultValue(info.field_types[0])) |_| return 1;
        \\    if (info.field_attrs[1].defaultValue(info.field_types[1])) |v| {
        \\        return if (v == .b) 42 else 2;
        \\    }
        \\    return 3;
        \\}
        \\export fn start() u8 {
        \\    const Config = struct { mode: enum { a, b }, other: enum(u8) { a, b = 17 } = .b };
        \\    return read(Config);
        \\}
    , "start", 42);
}

test "inline type switch groups bind the selected field list" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn count(T: type) u8 {
        \\    switch (@typeInfo(T)) {
        \\        inline .@"struct", .@"enum" => |info| return info.field_names.len,
        \\        else => return 0,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const S = struct { x: u8, y: u8 };
        \\    const E = enum { a, b, c, d };
        \\    return count(E) * 10 + count(S);
        \\}
    , "start", 42);
}

test "generic tuple results preserve extended signed zero and the adjacent tag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum { a, b };
        \\fn make(comptime T: type, positive: bool) struct { T, E } {
        \\    return .{ if (positive) 0.0 else -0.0, .b };
        \\}
        \\fn take(x: anytype) bool {
        \\    return @as(u128, @bitCast(x[0])) == 1 << 127 and x[1] == .b;
        \\}
        \\export fn start() u8 {
        \\    return @intFromBool(take(make(f128, false)) and !take(make(f128, true)));
        \\}
    , "start", 1);
}

test "@Int width reads the bit size of a named integer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Limb = u19;
        \\export fn start() u8 {
        \\    const S = @Int(.signed, @bitSizeOf(Limb));
        \\    return @bitSizeOf(S) + @as(u8, @intFromBool(@as(S, -1) < 0));
        \\}
    , "start", 20);
}

test "generic swap updates the pointer and length of both slice variables" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn swap(comptime T: type, a: *T, b: *T) void {
        \\    const tmp = a.*;
        \\    a.* = b.*;
        \\    b.* = tmp;
        \\}
        \\fn run(a: []u8, b: []u8) u8 {
        \\    var x = a;
        \\    var y = b;
        \\    swap([]u8, &x, &y);
        \\    if (x.len != 1 or y[0] != 1) return 0;
        \\    return x[0] + @as(u8, @intCast(y.len));
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 1, 2 };
        \\    var b = [_]u8{40};
        \\    return run(&a, &b);
        \\}
    , "start", 42);
}

test "generic pointer parameters preserve nonbuiltin integer widths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn write(comptime T: type, out: *T, n: T) void { out.* = n; }
        \\fn read(comptime T: type, ptr: *const T) T { return ptr.*; }
        \\export fn start() u8 {
        \\    var a: i14 = 0;
        \\    var b: u9 = 0;
        \\    write(i14, &a, -8192);
        \\    write(u9, &b, 511);
        \\    if (read(i14, &a) != -8192) return 1;
        \\    if (read(u9, &b) != 511) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "defer replaces a whole factory field through a pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Pair(comptime T: type) type { return extern struct { first: T, second: T }; }
        \\const Owner = struct { prefix: u32, pair: Pair(u16) };
        \\const View = struct {
        \\    pair: *const Pair(u16),
        \\    fn sum(v: @This()) u32 { return v.pair.first + v.pair.second; }
        \\};
        \\fn make(n: u16) Pair(u16) { return .{ .first = n, .second = n + 3 }; }
        \\fn replace(o: *Owner, n: u16) void {
        \\    defer o.pair = make(n);
        \\    o.prefix = 7;
        \\}
        \\var target: Owner = undefined;
        \\export fn start() u32 {
        \\    replace(&target, 14);
        \\    const view: View = .{ .pair = &target.pair };
        \\    return target.prefix + view.sum();
        \\}
    , "start", 38);
}

test "nested method constructs its packed factory through a captured self alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Header = struct { const Flag = enum(u1) { off, on }; };
        \\fn payloadBits(comptime T: type) comptime_int { return if (T == u8) 4 else 2; }
        \\fn Packet(comptime T: type) type {
        \\    const bits = if (T == u8) 3 else 5;
        \\    return packed struct {
        \\        const Self = @This();
        \\        const Payload = @Int(.unsigned, payloadBits(T));
        \\        const Code = @Int(.signed, bits);
        \\        const Kind = enum(@Int(.unsigned, bits)) {
        \\            end = (1 << bits) - 2,
        \\            _,
        \\            const Raw = @typeInfo(Kind).@"enum".tag_type;
        \\            fn from(code: Code) Kind {
        \\                return @fromBackingInt(@intCast(@backingInt(Kind.end) +% @as(Raw, @bitCast(code))));
        \\            }
        \\        };
        \\        payload: Payload,
        \\        kind: Kind,
        \\        flag: Header.Flag,
        \\        upper: u24,
        \\        const Builder = struct {
        \\            value: u8,
        \\            fn encode(b: Builder, flag: Header.Flag) f32 {
        \\                return @bitCast(Self{ .payload = @truncate(b.value), .kind = .from(-1), .flag = flag, .upper = 0x3f8000 });
        \\            }
        \\        };
        \\    };
        \\}
        \\fn encode(comptime T: type) u32 {
        \\    const P = Packet(T);
        \\    const b: P.Builder = .{ .value = 19 };
        \\    return @bitCast(b.encode(.on));
        \\}
        \\export fn start() u32 { return encode(u8) + encode(u16); }
    , "start", 0x7f0001ca);
}

test "generic operands borrow anonymous comptime integer slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn diff(comptime T: type, a: []const T, b: []const T) T {
        \\    if (a.ptr == b.ptr) return 0;
        \\    return a[1] - b[0];
        \\}
        \\export fn probe() u8 { return comptime diff(comptime_int, &.{ 7, 38 }, &.{-3}); }
    , "probe", 41);
}

test "generic operands take a wide integer address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: anytype) u8 { return @truncate(p.* >> 64); }
        \\fn pass(v: anytype) u8 { return read(&v); }
        \\export fn probe() u8 {
        \\    return pass(@as(u96, 0x200000000000000004)) + pass(@as(u200, 0x090000000000000003));
        \\}
    , "probe", 41);
}

test "generic operands compute an integer cast width from a call and a lower bound" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn widen(n: u16) u16 { return n + 2; }
        \\fn width(v: anytype) u8 {
        \\    const info = @typeInfo(@TypeOf(v)).int;
        \\    const x = @as(@Int(info.signedness, @max(8, widen(info.bits))), v);
        \\    return @bitSizeOf(@TypeOf(x));
        \\}
        \\export fn probe() u8 { return width(@as(u3, 4)) + width(@as(i31, -1)); }
    , "probe", 41);
}

test "integer widths bound a fallible comptime call in either operand" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn checked(n: u16) error{TooWide}!u16 {
        \\    if (n > 64) return error.TooWide;
        \\    return n + 1;
        \\}
        \\fn check(comptime T: type, comptime Floor: type, comptime Cap: type) !bool {
        \\    const sign = @typeInfo(T).int.signedness;
        \\    const A = @Int(sign, @max(8, try checked(@bitSizeOf(T))));
        \\    const B = @Int(sign, @min(try checked(@bitSizeOf(T)), 8));
        \\    return A == Floor and B == Cap;
        \\}
        \\export fn start() u8 {
        \\    if (!(check(u3, u8, u4) catch false)) return 1;
        \\    if (!(check(i9, i10, i8) catch false)) return 2;
        \\    return 3;
        \\}
    , "start", 3);
}

test "generic slice result preserves both words of integer elements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn view(comptime T: type, xs: []T) error{Empty}![]align(@alignOf(T)) T {
        \\    if (xs.len == 0) return error.Empty;
        \\    const bytes: [*]align(@alignOf(T)) u8 = @ptrCast(xs.ptr);
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(bytes);
        \\    return ptr[1..xs.len];
        \\}
        \\fn high(xs: anytype) u8 {
        \\    if (@typeInfo(@TypeOf(xs)).pointer.child != u128) return 2;
        \\    return @truncate(xs[0] >> 64);
        \\}
        \\export fn start() u8 {
        \\    var data = [_]u128{ 1, 0x2a0000000000000000 };
        \\    const tail = view(u128, &data) catch return 1;
        \\    return high(tail);
        \\}
    , "start", 42);
}

test "generic floating slice captures write through reflected views" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn View(comptime S: type) type {
        \\    const p = @typeInfo(S).pointer;
        \\    return @Pointer(.slice, p.attrs, p.child, null);
        \\}
        \\fn view(xs: anytype) View(@TypeOf(xs)) { return xs; }
        \\fn fill(comptime T: type, xs: []T) void {
        \\    for (view(xs), 0..) |*v, i| v.* = @as(T, @floatFromInt(i));
        \\}
        \\export fn start() u8 {
        \\    const F =
    ;
    const suffix =
        \\;
        \\    var data: [3]F = undefined;
        \\    fill(F, &data);
        \\    return if (data[2] == 2 and data[1] == 1) 42 else 0;
        \\}
    ;
    inline for (.{ "f128", "f16", "f32", "f64" }) |ty| try tests.checkSource(&s, prefix ++ ty ++ suffix, "start", 42);
}

test "generic operands lend both words to a computed byte view" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Bytes(comptime P: type) type {
        \\    const info = @typeInfo(P).pointer;
        \\    return @Pointer(.one, info.attrs, [@sizeOf(info.child)]u8, null);
        \\}
        \\fn bytes(p: anytype) Bytes(@TypeOf(p)) { return @ptrCast(p); }
    ;
    try tests.checkSource(&s, head ++
        \\export fn start() u8 {
        \\    var x: u128 = 0x11000000000000000000000000000003;
        \\    const b = bytes(&x);
        \\    b[15] += 22;
        \\    return @as(u8, @truncate(x >> 120)) + b[0];
        \\}
    , "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++
        \\fn escape() *[16]u8 { var x: u128 = 1; return bytes(&x); }
        \\export fn start() u8 { return escape()[0]; }
    , "start"));
}

test "generic operands compute signed and unsigned widths through try" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn checked(n: u16) error{TooWide}!u16 {
        \\    if (n > 128) return error.TooWide;
        \\    if (n > 64) return 128;
        \\    return n;
        \\}
        \\fn width(comptime T: type, comptime Expected: type) !u16 {
        \\    const U = @Int(@typeInfo(T).int.signedness, try checked(@bitSizeOf(T)));
        \\    return @intFromBool(U == Expected);
        \\}
        \\export fn start() u16 { return width(
    ;
    const suffix = ") catch 42; }";
    inline for (.{ "u0, u0", "u1, u1", "i8, i8", "u9, u9", "i64, i64", "u65, u128", "i86, i128", "i128, i128" }) |types| {
        try tests.checkSource(&s, prefix ++ types ++ suffix, "start", 1);
    }
    try testing.expectError(error.ReachedUnreachable, s.begin(prefix ++ "i129, i128" ++ suffix, "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\fn checked(n: u16) !u16 { return n; }
        \\fn width(n: u16) !u16 { const U = @Int(.unsigned, try checked(n)); return @bitSizeOf(U); }
        \\export fn start() u16 { return width(8) catch 42; }
    , "start"));
}

test "generic operands cast to an optional sentinel pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: anytype) u16 {
        \\    if (@TypeOf(p.?) != [*:5]u16) return 0;
        \\    return p.?[1];
        \\}
        \\export fn probe() u16 {
        \\    var a = [_]u16{ 7, 41, 5 };
        \\    const ptr = @as(?[*:5]u16, @ptrCast(&a));
        \\    return read(ptr);
        \\}
    , "probe", 41);
}

test "generic operands store exact byte counts from integer switch arms" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn put(comptime T: type, p: *[@divExact(@bitSizeOf(T), 8)]u8, v: T, swap: bool) void {
        \\    p.* = switch (swap) { true => @bitCast(@byteSwap(v)), false => @bitCast(v) };
        \\}
        \\export fn probe() u8 {
        \\    var z: [0]u8 = undefined;
        \\    put(u0, &z, 0, true);
        \\    var b: [16]u8 = @splat(3);
        \\    put(u72, b[0..9], 0x110000000000000015, true);
        \\    if (b[0] != 17 or b[8] != 21 or b[9] != 3) return 0;
        \\    put(u24, b[0..3], 0x290102, false);
        \\    if (b[0] != 2 or b[1] != 1 or b[3] != 0) return 0;
        \\    return b[2];
        \\}
    , "probe", 41);
}

test "qualified factory child initializer resolves its own integer aliases" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Repr(comptime Float: type) type {
        \\    const bits = if (Float == f32) 23 else 52;
        \\    const exp = if (Float == f32) 8 else 11;
        \\    return packed struct {
        \\        pub const Normalized = struct {
        \\            fraction: Fraction,
        \\            exponent: Normalized.Exponent,
        \\            pub const Fraction = @Int(.unsigned, bits);
        \\            pub const Exponent = @Int(.signed, 1 + exp);
        \\        };
        \\    };
        \\}
        \\fn read(comptime Float: type, n: u64) u32 {
        \\    const R = Repr(Float);
        \\    const value: R.Normalized = .{ .fraction = @truncate(n), .exponent = -3 };
        \\    if (value.exponent != -3) return 0;
        \\    return @intCast(value.fraction);
        \\}
        \\export fn start() u32 { return read(f32, 8388613) + read(f64, 37); }
    , "start", 42);
}

test "optional reflected slice children distinguish records from bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(items: anytype) usize {
        \\    const p = @typeInfo(@TypeOf(items)).pointer;
        \\    const item: ?type = if (p.size == .slice) p.child else null;
        \\    if (item == u8) return 1;
        \\    return items.len + 41;
        \\}
        \\export fn start() usize {
        \\    const Node = struct { children: []const @This() };
        \\    var nodes = [_]Node{.{ .children = &.{} }};
        \\    const view: []const Node = &nodes;
        \\    return read(view);
        \\}
    , "start", 42);
}

test "generic calls borrow a read-only recursive slice without letting it escape" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Node = struct { children: []const @This() };
        \\var saved: usize = 0;
        \\export fn start() usize {
        \\    var nodes = [_]Node{.{ .children = &.{} }};
        \\    nodes[0].children = &nodes;
        \\    const view: []const Node = &nodes;
        \\    return read(view);
        \\}
        \\fn read(nodes: anytype) usize {
    ;
    try tests.checkSource(&s, head ++ "return nodes[0].children.len; }", "start", 1);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = @intFromPtr(nodes[0].children.ptr); return saved; }", "start"));
}

test "generic functions distinguish missing, empty and nonempty optional slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(name: ?[]const u8, n: anytype) usize {
        \\    const bytes = name orelse return n;
        \\    if (bytes.len == 0) return 3;
        \\    return bytes[1] + bytes.len;
        \\}
        \\export fn start() usize { return read(null, 4) + read("", 1) + read("a!", 2); }
    , "start", 42);
}

test "generic depth inputs borrow optional temporaries" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: anytype) u32 {
        \\    if (@TypeOf(p) != *const ?u32) return 0;
        \\    return p.* orelse 9;
        \\}
        \\export fn start() u32 { return read(&@as(?u32, 33)) + read(&@as(?u32, null)); }
    , "start", 42);
}

test "generic depth inputs check tagged defaults even when overridden" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Options = struct { mode: union(enum) { count: usize, flag: bool } = .{ .flag = ";
    const tail =
        \\ } };
        \\fn read(o: Options) usize { return switch (o.mode) { .count => |n| n, .flag => |b| if (b) 9 else 1 }; }
    ;
    const run = "export fn start() usize { return read(.{}) + read(.{ .mode = .{ .count = 33 } }); }";
    try tests.checkSource(&s, head ++ "true" ++ tail ++ run, "start", 42);
    try tests.checkSource(&s, head ++ "false" ++ tail ++ run, "start", 34);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "7" ++ tail ++ "export fn start() usize { return read(.{ .mode = .{ .count = 33 } }); }", "start"));
}

test "nested dot arguments infer named and positional fields independently" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(v: anytype) u8 { return v.a.x + v.b[1].x + v.c.y; }
        \\const C = struct { y: u8 = 9 };
        \\export fn start() u8 { return read(.{ .a = .{ .x = 30 }, .b = .{ 7, .{ .x = 3 } }, .c = C{} }); }
    , "start", 42);
}

test "nested dot arguments expose child tuple types in field order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(v: anytype) u8 {
        \\    const types = @typeInfo(@TypeOf(v)).@"struct".field_types;
        \\    const inner = @typeInfo(types[1]).@"struct";
        \\    if (types[0] != comptime_int or !inner.is_tuple or inner.field_types[0] != u16) return 1;
        \\    if (inner.field_types[1] != comptime_int) return 2;
        \\    return v[0] + v[1][1];
        \\}
        \\export fn start() u8 { return read(.{ 40, .{ @as(u16, 9), 2 } }); }
    , "start", 42);
}

test "nested factory member width follows the outer specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Repr(comptime Float: type) type {
        \\    const bits = if (Float == f32) 23 else 52;
        \\    return packed struct {
        \\        pub const Normalized = struct {
        \\            fraction: Fraction,
        \\            exponent: Normalized.Exponent,
        \\            pub const Fraction = @Int(.unsigned, bits);
        \\            pub const Exponent = @Int(.signed, 1 + bits);
        \\        };
        \\    };
        \\}
        \\fn width(comptime Float: type) u32 {
        \\    const R = Repr(Float);
        \\    return @bitSizeOf(R.Normalized.Fraction);
        \\}
        \\export fn start() u32 { return width(f32) + width(f64); }
    , "start", 75);
}

test "computed array length uses the width of a factory member" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Repr(comptime Float: type) type {
        \\    const bits = if (Float == f32) 23 else 52;
        \\    return packed struct {
        \\        pub const Mantissa = @Int(.unsigned, 1 + bits);
        \\    };
        \\}
        \\fn count(bits: usize) usize { return @divCeil(bits, 8); }
        \\fn size(comptime Float: type) u32 {
        \\    const R = Repr(Float);
        \\    var bytes: [count(1 + @bitSizeOf(R.Mantissa))]u8 = undefined;
        \\    bytes[0] = 0;
        \\    return bytes.len;
        \\}
        \\export fn start() u32 { return size(f32) * 10 + size(f64); }
    , "start", 47);
}

test "array results round up a projected type member per specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = struct { const bits: usize = 17; };
        \\const B = struct { const bits = 65; };
        \\const C = struct { const bits = 24; };
        \\fn bytes(comptime T: type) [@divCeil(T.bits, 8)]u8 {
        \\    const buf: [@divCeil(T.bits, 8)]u8 = @splat(7);
        \\    return buf;
        \\}
        \\export fn start() u32 {
        \\    const a = bytes(A);
        \\    const b = bytes(B);
        \\    const c = bytes(C);
        \\    if (a.len != 3 or b.len != 9 or c.len != 3) return 1;
        \\    return b[8];
        \\}
    , "start", 7);
}

test "generic method returns a float and a named enum in a runtime tuple" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Exactness = enum { inexact, exact };
        \\const Number = struct {
        \\    zero: bool,
        \\    fn pair(self: Number, comptime Float: type) struct { Float, Exactness } {
        \\        if (self.zero) return .{ 0.0, .exact };
        \\        return .{ 1.5, .inexact };
        \\    }
        \\};
        \\export fn start() u32 {
        \\    const n: Number = .{ .zero = false };
        \\    const result = n.pair(f32);
        \\    if (result[0] != 1.5 or result[1] != .inexact) return 1;
        \\    const zero: Number = .{ .zero = true };
        \\    const wide = zero.pair(f64);
        \\    if (wide[0] != 0.0 or wide[1] != .exact) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a sentinel array parameter takes its length from an anytype namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Small = struct { const width = 1; };
        \\const Large = struct { const width = 3; };
        \\fn size(comptime T: anytype, comptime text: *const [T.width * 2:0]u8) usize {
        \\    return text.len;
        \\}
        \\export fn start() usize { return 10 * size(Small, "ab") + size(Large,
    ;
    try tests.checkSource(&s, source ++ "\"abcdef\"); }", "start", 26);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "\"ab\"); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "&[6]u8{1,2,3,4,5,6}); }", "start"));
}

test "runtime sentinel array pointer depends on a comptime namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Shape = struct { const size = 2; };
        \\fn last(comptime Maker: anytype, text: *const [Maker.size * 2:0]u8) u8 {
        \\    return text[text.len - 1];
        \\}
        \\export fn start() u8 {
        \\    var bytes:
    ;
    const tail =
        \\u8 = .{ 1, 2, 3, 4 };
        \\    bytes[3] = 42;
        \\    return last(Shape, &bytes);
        \\}
    ;
    try tests.checkSource(&s, source ++ "[4:0]" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "[4]" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "[4:1]" ++ tail, "start"));
}

test "dependent sentinel array pointer forwards to a comptime sentinel slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Shape = struct { const size = 2; };
        \\fn read(comptime text: [:0]const u8) u8 { return text[3] + text[text.len]; }
        \\fn last(comptime Maker: anytype, comptime text: *const [Maker.size * 2:0]u8) u8 {
        \\    return read(text);
        \\}
        \\export fn start() u8 { return
    ;
    try tests.checkSource(&s, source ++ " last(Shape, \"abc*\"); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ " read(&[4]u8{1,2,3,4}); }", "start"));
}

test "imported dependent label takes its length from a factory type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\pub fn check(comptime T: anytype, comptime label: *const [T.width * 2:0]u8) void {
        \\    if (label.len != 6) unreachable;
        \\}
    };
    const prefix =
        \\const lib = @import("lib.zig");
        \\fn Box(comptime bits: usize) type {
        \\    return struct { pub const width = bits / 8; };
        \\}
        \\const Wide = Box(24);
        \\export fn start() u8 { lib.check(Wide,
    ;
    const suffix = "); return 7; }";
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = prefix ++ "\"abcdef\"" ++ suffix }, lib }, "start", 7);
    inline for (.{
        "\"abcd\"",
        "&[6:0]i8{1,2,3,4,5,6}",
        "&[6:0]u16{1,2,3,4,5,6}",
        "&[6]u8{1,2,3,4,5,6}",
        "&[6:1]u8{1,2,3,4,5,6}",
    }) |arg| {
        const root: Session.Source = .{ .path = "root.zig", .bytes = prefix ++ arg ++ suffix };
        try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ root, lib }, "start"));
    }
}

test "generic fallible untagged union results preserve the active member" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Index = enum { first, last };
        \\fn fill(out: anytype, n: u8) void {
        \\    if (@TypeOf(out.*) == Index) unreachable;
        \\    const info = @typeInfo(@TypeOf(out.*)).@"union";
        \\    if (info.tag_type != null) unreachable;
        \\    out.* = @unionInit(@TypeOf(out.*), info.field_names[1], undefined);
        \\    out.small = n;
        \\}
        \\fn forward(comptime T: type, out: *T, n: u8) void { fill(out, n); }
        \\fn make(comptime T: type, n: u8) error{Empty}!T {
        \\    if (n == 0) return error.Empty;
        \\    var result: T = undefined;
        \\    forward(T, &result, n);
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    const U = union { wide: u32, small: u8 };
        \\    const value = make(U, 42) catch return 1;
    ;
    try tests.checkSource(&s, head ++ "return value.small; }", "start", 42);
    try tests.checkSource(&s, head ++ "return @intCast(value.wide); }", "start", error.ReachedUnreachable);
    try tests.checkSource(&s, head ++ "const empty = make(U, 0) catch return value.small; return empty.small; }", "start", 42);
}

test "generic arguments borrow tagged union array addresses" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn diff(comptime T: type, a: []const T, b: []const T) u8 { return a[1].n - b[0].n; }
        \\export fn start() u8 {
        \\    const U = union(enum) { n: u8, empty };
        \\    var arr = [_]U{ .empty, .{ .n = 49 } };
        \\    return diff(U, &arr, &([_]U{ .{ .n = 7 }, .empty }));
        \\}
    , "start", 42);
}

test "generic tagged union arguments preserve the tag and array payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn diff(a: anytype, b: @TypeOf(a)) u8 {
        \\    return switch (a) {
        \\        inline else => |v, tag| return v[1] - @field(b, @tagName(tag))[0],
        \\    };
        \\}
        \\fn read(comptime T: type, items: []const T) u8 {
        \\    if (T == u8) return 1;
        \\    return diff(items[0], items[1]);
        \\}
        \\export fn start() u8 {
        \\    const U = union(enum) { x: [2]u8, y: [3]u8 };
        \\    const arr = [_]U{ .{ .y = .{ 1, 50, 3 } }, .{ .y = .{ 8, 2, 5 } } };
        \\    return read(U, &arr);
        \\}
    , "start", 42);
}

test "generic union pointer through a mutable slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(comptime T: type, ptr: *T) usize {
        \\    const bytes: []align(@alignOf(T)) u8 = @ptrCast(ptr);
        \\    return bytes.len;
        \\}
        \\fn first(comptime T: type, items: []T) usize { return size(T, &items[0]); }
        \\export fn start() usize {
        \\    const U = union(enum) { n: u32, empty };
        \\    var arr = [_]U{ .empty };
        \\    return first(U, arr[0..]);
        \\}
    , "start", 8);
}

test "generic optional captured element pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    const P = @Pointer(.one, @typeInfo(T).pointer.attrs, u8, null);
        \\    return struct {
        \\        ptr: [*]u8,
        \\        fn at(self: *@This(), n: usize) ?P {
        \\            if (n >= 2) return null;
        \\            return &self.ptr[n];
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var arr = [_]u8{ 7, 41 };
        \\    var box = Box([]u8){ .ptr = &arr };
        \\    if (box.at(2) != null) return 1;
        \\    box.at(1).?.* += 1;
        \\    return arr[1];
        \\}
    , "start", 42);
}

test "generic mutable slice of a local tagged union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn copyFirst(comptime T: type, items: []T) void { items[items.len - 1] = items[0]; }
        \\export fn start() u8 {
        \\    const U = union(enum) { n: u8, empty };
        \\    var arr = [_]U{ .{ .n = 7 }, .{ .n = 42 }, .empty };
        \\    copyFirst(U, arr[1..]);
        \\    return arr[2].n;
        \\}
    , "start", 42);
}

test "generic factory result depends on a string literal pointer type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    const P = @Pointer(.many, @typeInfo(T).pointer.attrs, u8, 0);
        \\    return struct { ptr: P, len: usize };
        \\}
        \\fn box(x: anytype) Box(@TypeOf(x)) { return .{ .ptr = x.ptr, .len = x.len }; }
        \\export fn start() u8 {
        \\    const b = box("abc");
        \\    return b.ptr[b.len - 1];
        \\}
    , "start", 'c');
}

test "generic results preserve extern union storage at runtime and comptime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime T: type, n: u32) T {
        \\    var x: T = undefined;
        \\    x.b = n;
        \\    return x;
        \\}
        \\export fn start() u32 {
        \\    const U = extern union { a: u8, b: u32 };
        \\    const x = make(U, 43);
        \\    const y = comptime make(U, 513);
        \\    if (y.b != 513 or y.a != 1) return 0;
        \\    return x.b;
        \\}
    , "start", 43);
}

test "generic array results keep the sentinel outside the logical length" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fill(comptime T: type, n: u8) T { return @splat(n); }
        \\export fn start() u32 {
        \\    const a = fill([3:7]u8, 11);
        \\    const b = comptime fill([3:9]u8, 13);
        \\    if (a.len != 3 or a[2] != 11 or a[3] != 7) return 0;
        \\    if (b.len != 3 or b[2] != 13) return 1;
        \\    return b[3];
        \\}
    , "start", 9);
}

test "generic null results support optional single and C pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn none(comptime T: type) T { return null; }
        \\export fn start() u32 {
        \\    if (none(?*u8) != null or none([*c]u16) != null) return 0;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a nested factory result keeps the captured enum pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Key = enum(u32) { first = 7, second = 42, _ };
        \\const Other = enum(u32) { first = 7, second = 42, _ };
        \\fn Table(comptime K: type, comptime P: type) type {
        \\    return struct {
        \\        const Entry = struct { key: *
    ;
    const body =
        \\ };
        \\        fn get(keys: []K) error{Empty}!Entry {
        \\            if (keys.len == 0) return error.Empty;
        \\            return .{ .key = &keys[0] };
        \\        }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    var keys: [2]Key = undefined;
        \\    keys[1] = .first;
        \\    const entry = Table(Key,
    ;
    const tail =
        \\).get(keys[1..]) catch return 1;
        \\    if (entry.key.* != .first) return 2;
        \\    entry.key.* = .second;
        \\    return @backingInt(keys[1]);
        \\}
    ;
    const valid = source ++ "P" ++ body ++ "Key" ++ tail;
    try tests.checkSource(&s, valid, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "const P" ++ body ++ "Key" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "P" ++ body ++ "Other" ++ tail, "start"));
    try tests.checkSource(&s, valid, "start", 42);
}

test "a generic layout query borrows the enum factory until expansion finishes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Key = enum(u8) { a = 17, b = 29 };
        \\fn alignment(comptime T: type, n: u8) u8 { return @alignOf(T) + n; }
        \\fn Table(comptime K: type) type {
        \\    return struct {
        \\        size: u32 = 0,
        \\        const Self = @This();
        \\        fn score(key: K) u8 { return alignment(Self, @backingInt(key)); }
        \\    };
        \\}
        \\export fn start() u8 { return Table(Key).score(.b); }
    , "start", 33);
    // A queued alignment body would retain the caller's temporary Self factory.
    for (s.committed.?.units.keys()) |key| try testing.expect(std.mem.find(u8, key, ":alignment") == null);
}

test "a factory method passes a sibling alias of an imported record as a type argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const list = @import("list.zig");
        \\fn alignment(comptime T: type) usize { return @alignOf(T); }
        \\fn Pool(comptime Item: type) type {
        \\    return struct {
        \\        const Link = list.Node;
        \\        pub const size = @max(@sizeOf(Link), @sizeOf(Item));
        \\        pub fn run() usize { return alignment(Link); }
        \\    };
        \\}
        \\export fn start() usize { return Pool(u16).run() + Pool(u16).size; }
    };
    var list: Session.Source = .{ .path = "list.zig", .bytes =
        \\pub const Node = struct {
        \\    next: ?*Node = null,
        \\    pub fn empty(n: Node) bool { return n.next == null; }
        \\};
    };
    try tests.checkFiles(&s, &.{ root, list }, "start", 16);
    list.bytes = "pub const Node = struct { value: u32, tag: u8 };";
    try tests.checkFiles(&s, &.{ root, list }, "start", 12);
}

test "generic fallible identity preserves pointer slice elements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Plain(comptime T: type) type {
        \\    const info = @typeInfo(T).pointer;
        \\    return @Pointer(.slice, info.attrs, info.child, null);
        \\}
        \\fn take(items: anytype) error{Bad}!@TypeOf(items) { return items; }
        \\fn view(items: anytype) error{Bad}!Plain(@TypeOf(items)) { return try take(items); }
        \\export fn start() u8 {
        \\    var n: u8 = 35;
        \\    const slots = [_]*u8{ &n, &n };
        \\    const s: []const *u8 = &slots;
        \\    const result = view(s) catch return 1;
        \\    result[1].* += 7;
        \\    return n;
        \\}
    , "start", 42);
}

test "a callback parameter keeps the nominal union type across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const A = union(enum) { n: u8, empty: void };
        \\const B = union(enum) { n: u8, empty: void };
        \\fn apply(comptime T: type, comptime op: fn (T) u8) u8 {
        \\    _ = op;
        \\    return 42;
        \\}
        \\export fn start() u8 { return apply(A, read); }
        \\fn read(x:
    ;
    // No call inside apply can catch a missed signature mismatch.
    const tail = ") u8 { _ = x; return 0; }";
    try tests.checkSource(&s, source ++ "A" ++ tail, "start", 42);
    inline for (.{ "B", "usize", "?A", "*const A" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.compile(source ++ ty ++ tail, "start"));
    }
    try tests.checkSource(&s, source ++ "A" ++ tail, "start", 42);
}

test "a return type captures a method selected by an enum literal" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Box(comptime T: type, comptime op: fn (T) u8) type {
        \\    return struct {
        \\        data: T,
        \\        pub fn get(self: @This()) u8 { return op(self.data); }
        \\    };
        \\}
        \\fn bind(x: anytype, comptime name: @EnumLiteral()) Box(@TypeOf(x), @field(@TypeOf(x), @tagName(name))) {
        \\    return .{ .data = x };
        \\}
    ;
    const local =
        \\export fn start() u8 {
        \\    const Item = struct {
        \\        n: u8,
        \\        pub fn first(x: @This()) u8 { return x.n; }
        \\        pub fn second(x: @This()) u8 { return x.n + 2; }
        \\    };
        \\    const x = Item{ .n = 40 };
        \\    const b = bind(x, .
    ;
    const tail = "); return b.get(); }";
    try tests.checkSource(&s, source ++ local ++ "first" ++ tail, "start", 40);
    try tests.checkSource(&s, source ++ local ++ "second" ++ tail, "start", 42);

    const caller = source ++
        \\export fn start() u8 {
        \\    const b = bind(Item{ .n = 40 }, .read);
        \\    return b.get();
        \\}
        \\const Item = struct { n: u8, pub fn read(x: @This())
    ;
    try tests.checkSource(&s, caller ++ " u8 { return x.n; } };", "start", 40);
    try tests.checkSource(&s, caller ++ " u8 { return x.n + 3; } };", "start", 43);
    try testing.expectError(error.TypeMismatch, s.compile(caller ++ " u16 { return x.n; } };", "start"));
}

test "generic forwarding resolves a union slice in a factory record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn List(comptime T: type) type { return struct { const Slice = []const T; items: Slice }; }
        \\const Value = union(enum) { number: u32, empty };
        \\fn inspect(items: anytype) usize {
        \\    if (items.len == 0) return 42;
        \\    return items[0].number;
        \\}
        \\fn read(list: anytype) usize { return inspect(list.items); }
        \\export fn start() usize {
        \\    return read(List(Value){ .items = &.{} });
        \\}
    , "start", 42);
}

test "generic pointer receivers resolve the nested declaration before the file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Outer = struct {
        \\    const Info = struct { delta: u32 };
        \\    const Decode = struct {
        \\        info: Info,
        \\        n: u32,
        \\        fn bump(self: *
    ;
    const tail =
        \\, comptime amount: u32) void { self.n += amount; }
        \\    };
        \\};
        \\fn apply(d: *Outer.Decode) void { d.bump(7); }
        \\export fn start() u32 {
        \\    var d: Outer.Decode = .{ .info = .{ .delta = 5 }, .n = 30 };
        \\    apply(&d);
        \\    return d.n + d.info.delta;
        \\}
    ;
    try tests.checkSource(&s, head ++ "Decode" ++ tail, "start", 42);
    const other = "const Decode = struct { n: u32 };";
    try testing.expectError(error.Lowering, s.begin(other ++ head ++ "Decode" ++ tail, "start"));
    try testing.expectEqualStrings("ambiguous reference", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, other ++ head ++ "@This()" ++ tail, "start", 42);
}

test "generic mutable pointer preserves byte widths in packed records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn units(n: usize) usize { return n; }
        \\fn alignment(comptime T: type) usize { return comptime units(@alignOf(T)); }
        \\fn update(comptime T: type, p: *T) void {
        \\    if (alignment(T) != 4) return;
        \\    p.* = @bitCast(@byteSwap(@as(u24, @bitCast(p.*))));
        \\}
        \\export fn start() u8 {
        \\    const R = packed struct(u24) { b: u8, n: u16 };
        \\    var r = R{ .b = 0x12, .n = 0x2a34 };
        \\    update(R, &r);
        \\    if (r.n != 0x1234) return 1;
        \\    return r.b;
        \\}
    , "start", 42);
}

test "generic value parameters accept projected extern unions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn inner(comptime T: type, a: T, b: T) u16 {
        \\    const info = @typeInfo(T).@"union";
        \\    return @field(a, info.field_names[0]) + @field(b, info.field_names[1]);
        \\}
        \\inline fn sum(a: anytype, b: anytype) u16 { return inner(@TypeOf(a, b), a, b); }
        \\export fn start() u16 {
        \\    const R = extern struct { pad: u16, u: extern union { x: u16, y: u16 } };
        \\    const a = R{ .pad = 8, .u = .{ .x = 17 } };
        \\    const b = R{ .pad = 9, .u = .{ .y = 25 } };
        \\    return sum(a.u, b.u);
        \\}
    , "start", 42);
}

test "bitCast reads a float through a generic pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn reverse(comptime T: type, p: *T) void {
        \\    const bits: u32 = @bitCast(p.*);
        \\    p.* = @bitCast(@byteSwap(bits));
        \\}
        \\export fn start() u32 {
        \\    var x: f32 = @bitCast(@as(u32, 0x41234567));
        \\    reverse(f32, &x);
        \\    return @bitCast(x);
        \\}
    , "start", 0x67452341);
}

test "reflected nested record and union addresses write through to their parent" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn update(comptime T: type, p: *T) void {
        \\    switch (@typeInfo(T)) {
        \\        .@"struct" => |info| inline for (info.field_types, info.field_names) |F, name| {
        \\            if (F != u16) update(F, &@field(p, name));
        \\        },
        \\        .@"union" => |info| {
        \\            const q = &@field(p, info.field_names[1]);
        \\            q.* = @byteSwap(q.*);
        \\        },
        \\        else => unreachable,
        \\    }
        \\}
        \\export fn start() u16 {
        \\    const Inner = extern struct { u: extern union { a: u16, b: u16 } };
        \\    const Outer = extern struct { guard: u16, inner: Inner };
        \\    var r = Outer{ .guard = 9, .inner = .{ .u = .{ .b = 0x1234 } } };
        \\    update(Outer, &r);
        \\    if (r.guard != 9) return 0;
        \\    return r.inner.u.b;
        \\}
    , "start", 0x3412);
}

test "nested factory record preserves an optional array beside a captured sibling type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Counter = struct { value: u8 };
        \\fn Factory(comptime C: type) type {
        \\    return struct {
        \\        const Device = C;
        \\        const width =
    ;
    const tail =
        \\;
        \\        pub const Port = struct {
        \\            state: Device,
        \\            extra: ?[width]u8,
        \\            fn open(extra: ?[3]u8) Port {
        \\                return Port{ .state = .{ .value = 7 }, .extra = extra };
        \\            }
        \\        };
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const Port = Factory(Counter).Port;
        \\    const empty = Port.open(null);
        \\    if (empty.extra != null) return 0;
        \\    const port = Port.open("abc".*);
        \\    return port.state.value + port.extra.?[1];
        \\}
    ;
    try tests.checkSource(&s, head ++ "3" ++ tail, "start", 105);
    try testing.expectError(error.ArrayLengthMismatch, s.begin(head ++ "4" ++ tail, "start"));
}

test "captured type supplies a constant record receiver across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Meter = @import("meter.zig").Meter;
        \\fn Reader(comptime T: type) type {
        \\    return struct {
        \\        const Device = T;
        \\        pub const Port = struct {
        \\            fn read(n: u8) u8 { return Device.initial.add(n); }
        \\        };
        \\    };
        \\}
        \\export fn start() u8 { return Reader(Meter).Port.read(5); }
    ;
    const meter =
        \\pub const Meter = struct {
        \\    value: u8,
        \\    pub fn add(self: Receiver, n: u8) u8 { return self.value + n; }
        \\    pub const initial = Meter{ .value =
    ;
    const valid = "const Receiver = Meter;" ++ meter;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "meter.zig", .bytes = valid ++ " 37 }; };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = valid ++ " 9 }; };";
    try tests.checkFiles(&s, &files, "start", 14);
    files[1].bytes = "const Receiver = struct { value: u8 };" ++ meter ++ " 9 }; };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "captured namespace result lays out a field specialized with type options" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Table = struct { pub const inner = @import("inner.zig"); };
        \\fn Reader(comptime Outer: type) type {
        \\    return struct {
        \\        fn read() Outer.inner.Row { return undefined; }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const row = Reader(Table).read();
        \\    return @sizeOf(@TypeOf(row));
        \\}
        },
        .{ .path = "inner.zig", .bytes =
        \\const Options = struct { module: type };
        \\fn Box(comptime opts: Options) type {
        \\    const data = opts.module;
        \\    const Items = data.Items;
        \\    return struct { items: Items };
        \\}
        \\const Storage = Box(.{ .module = @import("data.zig") });
        \\pub const Row = struct { storage: Storage };
        },
        .{ .path = "data.zig", .bytes = "pub const Items = [3]u32;" },
    };
    try tests.checkFiles(&s, &files, "start", 12);
    files[2].bytes = "pub const Items = [5]u64;";
    try tests.checkFiles(&s, &files, "start", 40);
    files[2].bytes = "const Items = [5]u64;";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
}

test "factory method signature follows chained captured namespaces across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const data =
        \\const width = 2;
        \\pub const Input = [width]u8;
        \\pub const Output = struct { value:
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Table = struct { pub const data = @import("data.zig"); };
        \\fn Reader(comptime Source: type) type {
        \\    return struct {
        \\        pub const T = Source;
        \\        fn read(input: T.data.Input) T.data.Output {
        \\            return .{ .value = input[1] };
        \\        }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const result = Reader(Table).read(.{ 3, 7 });
        \\    return result.value + @sizeOf(@TypeOf(result));
        \\}
        },
        .{ .path = "data.zig", .bytes = data ++ " u16 };" },
    };
    try tests.checkFiles(&s, &files, "start", 9);
    files[1].bytes = data ++ " u32 };";
    try tests.checkFiles(&s, &files, "start", 11);
    files[1].bytes = "const Input = [2]u8; pub const Output = struct { value: u32 };";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
}

test "factory method parameter uses a sibling alias computed from the captured type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Index(comptime T: type) type { return @Int(.unsigned, @bitSizeOf(T) / 8); }
        \\const Width = struct {
        \\    pub fn Half(comptime T: type) type { return @Int(.unsigned, @bitSizeOf(T) / 16); }
        \\};
        \\fn Box(comptime T: type) type {
        \\    return extern struct {
        \\        value: T,
        \\        const Self = @This();
        \\        const I = Index(T);
        \\        const J = Width.Half(T);
        \\        pub inline fn add(self: *Self, n: I, m: J, comptime extra: bool) T {
        \\            return self.value + n + m + @intFromBool(extra);
        \\        }
        \\    };
        \\}
        \\export fn start() usize {
        \\    var b = Box(usize){ .value = 3 };
        \\    return b.add(200, 11, true);
        \\}
    , "start", 215);
}

test "record factory result joins runtime field types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return struct { value: T }; }
        \\fn Identity(comptime T: type) type { return T; }
        \\const Pair = struct { small: u8, large: u32 };
        \\fn first(p: anytype) Identity(@TypeOf(p.small)) { return p.small; }
        \\fn combine(p: anytype) Box(@TypeOf(p.small, p.large)) {
        \\    return .{ .value = first(p) + p.large };
        \\}
        \\export fn start() u32 {
        \\    return combine(Pair{ .small = 7, .large = 300 }).value;
        \\}
    , "start", 307);
}

test "comptime enum selects a callback passed alongside a named tuple of slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Word = u64;
        \\const Row = struct { usize, []const Word, []const Word };
        \\fn first(out: []Word, data: []const Word, index: usize) usize { out[0] = data[index]; return 1; }
        \\fn last(out: []Word, data: []const Word, index: usize) usize { out[0] = data[data.len - 1 - index]; return 1; }
        \\fn apply(f: fn ([]Word, []const Word, usize) usize, row: Row) u64 {
        \\    var out: [1]Word = undefined;
        \\    return out[f(&out, row[1], row[0]) - 1] + row[2][0];
        \\}
        \\fn read(comptime which: enum { a, b }, row: Row) u64 {
        \\    const f = if (which == .a) first else last;
        \\    return apply(f, row);
        \\}
        \\export fn start() u64 {
        \\    return read(.a, .{1, &.{3, 7}, &.{9, 11}}) + read(.b, .{0, &.{2, 5}, &.{13}});
        \\}
    , "start", 34);
}

test "reflected optional union fields forward through nested generic calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Part = union(enum) { raw: []const u8, encoded: []const u8 };
        \\const Row = struct { first: ?Part, second: ?Part };
        \\fn count(value: anytype) usize {
        \\    switch (@typeInfo(@TypeOf(value))) {
        \\        .@"struct" => |info| {
        \\            var n: usize = 0;
        \\            inline for (info.field_names) |name| n = n * 10 + count(@field(value, name));
        \\            return n;
        \\        },
        \\        .optional => return if (value) |v| count(v) else 0,
        \\        else => return switch (value) { .raw => |x| x.len, .encoded => |x| x.len + 1 },
        \\    }
        \\}
        \\export fn start() usize {
        \\    var row = Row{ .first = null, .second = null };
        \\    row.first = .{ .encoded = "abc" };
        \\    return count(row);
        \\}
    , "start", 40);
}

test "reflected record copies in argument tuples follow field renames" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "b", "tail", "b" }, .{ 133, 136, 133 }) |field, expected| {
        const source =
            \\const Leaf = struct { bytes: []const u8 };
            \\fn read(args: anytype) u8 {
            \\    return args[1].bytes[0] + @as(u8, @intCast(args[0].len));
            \\}
            \\fn sum(x: Pair) u8 {
            \\    var n: u8 = 0;
            \\    inline for (@typeInfo(Pair).@"struct".field_names) |name| {
            \\        n += read(.{name, @field(x, name)});
            \\    }
            \\    return n;
            \\}
            \\export fn start() u8 { return sum(.{ .a = .{ .bytes = "A" }, .
        ++ field ++ " = .{ .bytes = \"B\" } }); }\n" ++
            "const Pair = struct { a: Leaf, " ++ field ++ ": Leaf };";
        try tests.checkSource(&s, source, "start", expected);
    }
}

test "selected struct field keeps the captured union tag across edits" {
    const source =
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        const Elem = switch (@typeInfo(T)) {
        \\            .@"union" => |u| struct {
        \\                const Tag = u.tag_type orelse @compileError("untagged");
        \\                tags: Tag,
        \\            },
        \\            else => @compileError("not union"),
        \\        };
        \\        pub fn Field() type { return @FieldType(Elem, "tags"); }
        \\    };
        \\}
        \\const A = union(enum) { a: u32, b: []const u8 };
        \\const B = union(enum) { a: u32, b: []const u8 };
        \\export fn start() u8 {
        \\    if (List(A).Field() == List(B).Field()) return 1;
        \\    return if (List(Selected).Field() == @typeInfo(A).@"union".tag_type.?) 17 else 42;
        \\}
        \\const Selected =
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ " A;", "start", 17);
    try tests.checkSource(&s, source ++ " B;", "start", 42);
    try tests.checkSource(&s, source ++ " A;", "start", 17);
}

test "selected struct round trips a bare union and preserves literal addresses across edits" {
    const source =
        \\fn Payload(comptime T: type) type {
        \\    const u = switch (@typeInfo(T)) { .@"union" => |u| u, else => @compileError("not union") };
        \\    return @Union(u.layout, null, u.field_names, u.field_types[0..], u.field_attrs[0..]);
        \\}
        \\fn TagOf(comptime T: type) type { return @typeInfo(T).@"union".tag_type.?; }
        \\fn activeTag(x: anytype) TagOf(@TypeOf(x)) {
        \\    const T = @TypeOf(x);
        \\    return @as(TagOf(T), x);
        \\}
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        const Elem = switch (@typeInfo(T)) {
        \\            .@"union" => |u| struct {
        \\                const Tag = u.tag_type orelse @compileError("untagged");
        \\                const Bare = Payload(T);
        \\                tags: Tag,
        \\                data: Bare,
        \\                fn pack(x: T) @This() {
        \\                    const tag = activeTag(x);
        \\                    return .{ .tags = tag, .data = switch (tag) {
        \\                        inline else => |t| @unionInit(Bare, @tagName(t), @field(x, @tagName(t))),
        \\                    } };
        \\                }
        \\                fn unpack(tag: Tag, bare: Bare) T {
        \\                    return switch (tag) {
        \\                        inline else => |t| @unionInit(T, @tagName(t), @field(bare, @tagName(t))),
        \\                    };
        \\                }
        \\            },
        \\            else => @compileError("not union"),
        \\        };
        \\        const Slice = struct {
        \\            n: u32,
        \\            fn get(self: @This(), elem: T) T {
        \\                _ = self;
        \\                const e = switch (@typeInfo(T)) { .@"union" => Elem.pack(elem), else => unreachable };
        \\                return switch (@typeInfo(T)) { .@"union" => Elem.unpack(e.tags, e.data), else => unreachable };
        \\            }
        \\        };
        \\        pub fn check() T {
        \\            const s: Slice = .{ .n = 1 };
        \\            return s.get(.{ .b = "zigzag" });
        \\        }
        \\    };
        \\}
        \\const A = union(enum) { a: u32, b: []const u8 };
        \\const B = union(enum) { a: u32, b: []const u8 };
        \\const C = union(enum) { a: i32, b: []const u8 };
        \\export fn start() u8 {
        \\    if (Payload(A) != Payload(B)) return 1;
        \\    if (Payload(A) == Payload(C)) return 2;
        \\    if (Payload(A) == A) return 3;
        \\    const result = List(A).check();
        \\    const want: []const u8 =
    ;
    const end = "; return if (result.b.ptr == want.ptr) 42 else 17; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "\"zigzag\"" ++ end, "start", 42);
    try tests.checkSource(&s, source ++ "\"zigzog\"" ++ end, "start", 17);
    try tests.checkSource(&s, source ++ "\"zigzag\"" ++ end, "start", 42);
}

test "nested methods capture constants from the right parent specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime width: usize) type {
        \\    return struct {
        \\        const stride = width + 1;
        \\        const Row = struct {
        \\            fn offset(i: usize) usize { return stride * i; }
        \\        };
        \\        fn run() usize { return Row.offset(3); }
        \\    };
        \\}
        \\export fn start() usize { return Table(13).run() - Table(3).run(); }
    , "start", 30);
}

test "a generic array pointer takes its length from the struct field names" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: usize, str: []const u8, ready: bool };
        \\fn mark(comptime T: type, seen: *[@typeInfo(T).@"struct".field_names.len]bool) void {
        \\    seen[seen.len - 1] = true;
        \\}
        \\export fn start() u8 {
        \\    var flags = [_]bool{ false, false, false };
        \\    mark(Row, &flags);
        \\    if (flags[0] or flags[1]) return 1;
        \\    return if (flags[2]) 42 else 2;
        \\}
    , "start", 42);
}

test "a fallible generic result preserves the slice type and writable storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn take(comptime T: type, x: T, ok: bool) error{Bad}!T {
        \\    if (!ok) return error.Bad;
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    const text = take([]const u8, "abc", true) catch return 1;
        \\    if (text.len != 3 or text[1] != 'b') return 2;
        \\    var buf = [_]u8{ 3, 4 };
        \\    const bytes = take([]u8, &buf, true) catch return 3;
        \\    bytes[1] = 42;
        \\    _ = take([]const u8, "abc", false) catch return buf[1];
        \\    return 5;
        \\}
    , "start", 42);
}

test "generic optional word pairs keep both words and a separate presence tag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn narrow(comptime T: type, x: anytype) ?T {
        \\    if (x > 0x7fffffffffffffffffffffffffffffff) return null;
        \\    return @as(T, @intCast(x));
        \\}
        \\fn forward(x: u128) ?i128 { return narrow(i128, x); }
        \\fn check(x: u128) i128 {
        \\    if (forward(x)) |ok| return -ok;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    if (check(0) != 0) return 1;
        \\    if (check(0x70000000000000000000000000000013) != -0x70000000000000000000000000000013) return 2;
        \\    return @intCast(check(0x80000000000000000000000000000000));
        \\}
    , "start", 42);
}

test "type factory member layout follows namespace and argument edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Options = struct { name: []const u8, width: u8 };
        \\fn Label(comptime opts: Options) type {
        \\    return struct { bytes: [opts.width]u8 };
        \\}
        \\const Small = struct { pub const A = Label(.{ .name = "a", .width = 3 }); };
        \\const Large = struct { pub const A = Label(.{ .name = "b", .width =
        \\
    ;
    const tail = ".A; export fn start() u8 { return @sizeOf(T) * 10 + @sizeOf(Large.A); }";
    try tests.checkSource(&s, source ++ "5 }); }; const T = Small" ++ tail, "start", 35);
    try tests.checkSource(&s, source ++ "5 }); }; const T = Large" ++ tail, "start", 55);
    try tests.checkSource(&s, source ++ "7 }); }; const T = Large" ++ tail, "start", 77);
}

test "inline for reads factory aliases from a file array of types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { wide: bool = false, width: u8 };
        \\fn Box(comptime opts: Options) type {
        \\    return struct {
        \\        pub const wide = opts.wide;
        \\        pub const size = opts.width;
        \\    };
        \\}
        \\const Small = struct { pub const Item = Box(.{ .width = 3 }); };
        \\const Large = struct { pub const Item = Box(.{ .width = 6, .wide = true }); };
        \\const items = [_]type{ Small.Item, Large.Item };
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    inline for (items) |T| n = n * 10 + T.size + @intFromBool(T.wide);
        \\    return n;
        \\}
    , "start", 37);
}

test "type factory members project distinct names and sizes from comptime records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { name: []const u8, width: usize };
        \\fn Label(comptime opts: Options) type {
        \\    return struct {
        \\        pub const name = opts.name;
        \\        pub const size = opts.width;
        \\    };
        \\}
        \\const A = Label(.{ .name = "ax", .width = 3 });
        \\const B = Label(.{ .name = "byz", .width = 7 });
        \\export fn start() u8 {
        \\    const First = A;
        \\    const Second = B;
        \\    if (First.name[0] != 'a' or Second.name[0] != 'b') return 1;
        \\    return First.size * 10 + Second.size;
        \\}
    , "start", 37);
}

test "type factory captures a comptime record with a string slice across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Options = struct { name: []const u8, width: u8, enabled: bool = false };
        \\fn Label(comptime opts: Options) type {
        \\    return struct {
        \\        pub fn read() u8 {
        \\            const text = opts.name;
        \\            return if (opts.enabled) text[0] + opts.width else opts.width;
        \\        }
        \\    };
        \\}
        \\const A = Label(.{ .name = "ax", .width = 3, .enabled = true });
        \\export fn start() u8 {
        \\    const B = Label(
        \\
    ;
    const tail = "); return A.read() + B.read(); }";
    try tests.checkSource(&s, source ++ ".{ .name = \"bx\", .width = 3, .enabled = true }" ++ tail, "start", 201);
    try tests.checkSource(&s, source ++ ".{ .name = \"cx\", .width = 3, .enabled = true }" ++ tail, "start", 202);
    try tests.checkSource(&s, source ++ ".{ .name = \"cx\", .width = 7 }" ++ tail, "start", 107);
}

test "type factory folds a computed label without retaining a runtime address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn count(args: anytype) usize { return args[0]; }
        \\inline fn name(args: anytype) *const [count(args):0]u8 {
        \\    comptime {
        \\        var buf: [count(args):0]u8 = undefined;
        \\        buf[0] = 'x';
        \\        buf[1] = 'y';
        \\        const final = buf;
        \\        return &final;
        \\    }
        \\}
        \\fn Make(comptime n: usize) type {
        \\    var names: [n][]const u8 = undefined;
        \\    for (&names) |*item| item.* = name(.{@as(usize, 2)});
        \\    return @Struct(.@"extern", null, &names, &@splat(u32), &@splat(.{}));
        \\}
        \\export fn start() usize { return @sizeOf(Make(1)); }
    , "start", 4);
}

test "Struct reads names from a populated comptime array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const make =
        \\fn Make(comptime n: usize) type {
        \\    var names: [n][]const u8 = undefined;
        \\    for (&names, 0..) |*name, i| name.* = if (i == 0) "left" else "right";
        \\    return @Struct(.@"extern", null, &names, &@splat(u32), &@splat(.{}));
        \\}
        \\
    ;
    try tests.checkSource(&s, make ++
        \\fn size(comptime T: type) usize { return @sizeOf(T); }
        \\export fn start() usize { return size(Make(2)); }
    , "start", 8);
    try tests.checkSource(&s, make ++
        \\fn Wrap(comptime T: type) type {
        \\    return struct { fn size() usize { return @sizeOf(T) / @sizeOf(@FieldType(T, "left")); } };
        \\}
        \\export fn start() usize { return Wrap(Make(1)).size() * 10 + Wrap(Make(2)).size(); }
    , "start", 12);
}

test "computed array result rebuilds fixed tuple fields in the dimension graph" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn length(args: anytype) usize { return args[0] + args[1]; }
        \\inline fn build(args: anytype) [length(args)]u8 { return @splat(3); }
        \\export fn start() usize { return build(.{@as(usize, 2),5}).len; }
    , "start", 7);
    try tests.checkSource(&s,
        \\fn length(args: anytype) usize { return if (args[0] == -1.25) 4 else 5; }
        \\inline fn build(args: anytype) [length(args)]u8 { return @splat(3); }
        \\export fn start() usize { return build(.{-1.25}).len * 10 + build(.{1.25}).len; }
    , "start", 45);
}

test "factory switch exposes the selected struct schema to a generic call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Fields(comptime T: type) type {
        \\    return struct {
        \\        const Elem = switch (@typeInfo(T)) {
        \\            .@"struct" => T,
        \\            .@"union" => |u| struct {
        \\                const Tag = u.tag_type.?;
        \\                tags: Tag,
        \\                data: u32,
        \\            },
        \\            else => unreachable,
        \\        };
        \\        fn count() usize { return len(Elem); }
        \\    };
        \\}
        \\fn len(comptime T: type) usize { return @typeInfo(T).@"struct".field_names.len; }
        \\export fn start() usize { return Fields(union(enum) { a: u8, b: u32, c: void }).count(); }
    , "start", 2);
}

test "anonymous type argument resolves an imported enum field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn size(comptime T: type) usize { return @sizeOf(T); }
        \\export fn start() usize { return size(struct { tag: lib.Token.Tag, byte: u8 }); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Token = struct { pub const Tag = enum(u16) { a, b }; };
        },
    }, "start", 4);
}

test "nested methods look up enum fields by name in their parent factory" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Tags(comptime T: type) type {
        \\    return @Enum(u1, .exhaustive, @typeInfo(T).@"struct".field_names, &.{0, 1});
        \\}
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Key = Tags(T);
        \\        const View = struct {
        \\            n: usize,
        \\            fn code(self: View) usize {
        \\                var sum = self.n;
        \\                inline for (@typeInfo(Key).@"enum".field_names) |name| {
        \\                    sum += @backingInt(@field(Key, name)) * name.len;
        \\                }
        \\                return sum;
        \\            }
        \\        };
        \\        fn read() usize { const v: View = .{ .n = 10 }; return v.code(); }
        \\    };
        \\}
        \\export fn start() usize { return Table(struct { a: u8, beta: u8 }).read(); }
    , "start", 14);
}

test "factory enum constants and expanded runtime specializations own their quotas" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Tags(comptime T: type) type {
        \\    inline for (0..350) |_| {}
        \\    return @Enum(u1, .exhaustive, @typeInfo(T).@"struct".field_names, &.{0, 1});
        \\}
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Key = Tags(T);
        \\        fn index(comptime k: Key) usize {
        \\            inline for (0..400) |_| {}
        \\            return @backingInt(k);
        \\        }
        \\    };
        \\}
        \\const A = struct { a: u8, b: u8 };
        \\const B = struct { b: u8, a: u8 };
        \\export fn start() usize {
        \\    inline for (0..400) |_| {}
        \\    return Table(A).index(.b) + Table(A).index(.a) + Table(B).index(.a);
        \\}
    , "start", 2);
}

test "an imported factory alias exposes the specialized result namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\pub const Rows = @import("rows.zig").Table(struct { a: u8, b: u32 });
        \\pub fn Table(comptime T: type) type {
        \\    return struct {
    ;
    const suffix = "const View = struct { len: usize, const Row = T; }; }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Rows = @import("rows.zig").Rows;
        \\fn view() Rows.View {
        \\    var v: Rows.View = .{ .len = 3 };
        \\    v.len += 4;
        \\    return v;
        \\}
        \\export fn start() usize { return view().len; }
        },
        .{ .path = "rows.zig", .bytes = prefix ++ "pub " ++ suffix },
    };
    try tests.checkFiles(&s, &files, "start", 7);
    files[1].bytes = prefix ++ suffix;
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
}

test "nested factory record sizes an array from reflected names" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Elem = switch (@typeInfo(T)) { .@"struct" => T, else => unreachable };
        \\        const names = @typeInfo(Elem).@"struct".field_names;
        \\        const View = struct { ptrs: [names.len][*]u8 };
        \\        fn count() usize { const v: View = undefined; return v.ptrs.len; }
        \\    };
        \\}
        \\export fn start() usize { return Table(struct { a: u8, b: u32 }).count(); }
    , "start", 2);
}

test "factory method result initializes a nested field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { other };
        \\fn Box(comptime T: type) type { return Inner(T, null); }
        \\fn Inner(comptime T: type, comptime mode: ?Mode) type {
        \\    if (mode) |_| @compileError("bad");
        \\    return struct {
        \\        const Slice = if (mode) |_| []align(2) T else []T;
        \\        items: Slice,
        \\        value: u8,
        \\        fn init(n: u8) @This() { return .{ .items = &[_]T{}, .value = n }; }
        \\    };
        \\}
        \\const Pair = struct {
        \\    box: Box(u8),
        \\    bias: u8 = 9,
        \\    fn init(n: u8) @This() { return .{ .box = Box(u8).init(n) }; }
        \\};
        \\export fn start() u8 {
        \\    const pair = Pair.init(33);
        \\    return pair.box.value + pair.bias;
        \\}
    , "start", 42);
}

test "nested field calls a specialized sibling type's method" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Bits(comptime n: usize) type {
        \\    return struct {
        \\        bytes: [n]u8,
        \\        pub fn Cursor(comptime more: usize) type {
        \\            return struct { bytes: [n]u8, tail: [more]u8 };
        \\        }
        \\    };
        \\}
        \\fn Table(comptime n: usize) type {
        \\    return struct {
        \\        const Storage = Bits(n);
        \\        bits: Storage,
        \\        const Iter = struct { cursor: Storage.Cursor(3) };
        \\        fn iter(self: *@This()) Iter {
        \\            _ = self;
        \\            return undefined;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var table: Table(5) = undefined;
        \\    const it = table.iter();
        \\    return @sizeOf(@TypeOf(it));
        \\}
    , "start", 8);
}

test "factory method returns a const slice of a file alias across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Buffer(comptime n: usize) type {
        \\    return struct {
        \\        const Self = @This();
        \\        items: [n]usize,
        \\        used: usize,
        \\        fn view(self: *const Self) []const Item { return self.items[0..self.used]; }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const b: Buffer(3) = .{ .items = .{ 11, 40, 9 }, .used = 2 };
        \\    const items = b.view();
        \\    return items[1] + items.len;
        \\}
    ;
    try tests.checkSource(&s, source ++ "\nconst Item = usize;", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "\nconst Item = u16;", "start"));
}

test "nested method returns a slice of the enclosing factory's computed integer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Pool(comptime bits: usize) type {
        \\    return struct {
        \\        const Size = @Int(.unsigned, bits);
        \\        const Header = struct {
        \\            data: [2]u16,
        \\            fn sizes(h: *Header) []Size { return h.data[0..]; }
        \\        };
        \\        fn read(_: @This()) usize {
        \\            var h = Header{ .data = .{ 17, 25 } };
        \\            const sizes = h.sizes();
        \\            return sizes[0] + sizes[1];
        \\        }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const pool: Pool(width) = .{};
        \\    return pool.read();
        \\}
    ;
    try tests.checkSource(&s, source ++ "\nconst width = 16;", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "\nconst width = 15;", "start"));
}

test "pointer result of a nested factory member keeps the enclosing specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Entry = struct {
        \\            value: T,
        \\            fn from(addr: *Entry) *Entry { return addr; }
        \\        };
        \\        fn run(_: @This()) usize {
        \\            var e: Entry = .{ .value = 42 };
        \\            const got: *Entry = .from(&e);
        \\            return got.value;
        \\        }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const t: Table(usize) = .{};
        \\    return t.run();
        \\}
    , "start", 42);
}

test "inline field type switches select enum and integer projections" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { const Index = enum(u32) { first = 4 }; };
        \\const Pair = struct { left: Node.Index, right: u32 };
        \\fn read(extra: anytype) u32 {
        \\    const info = @typeInfo(@TypeOf(extra)).@"struct";
        \\    var sum: u32 = 0;
        \\    inline for (info.field_names, info.field_types) |name, T| {
        \\        const data: u32 = switch (T) {
        \\            Node.Index => @backingInt(@field(extra, name)),
        \\            u32 => @field(extra, name),
        \\            else => @compileError("unexpected field"),
        \\        };
        \\        sum = sum * 10 + data;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u32 { return read(Pair{ .left = .first, .right = 2 }); }
    , "start", 42);
}

test "generic single pointers preserve bool and float pointees" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn set(T: type, dst: *T, value: T) void { dst.* = value; }
        \\export fn start() u8 {
        \\    var b = false;
        \\    var f: f32 = 0;
        \\    set(bool, &b, true);
        \\    set(f32, &f, 3.5);
        \\    return if (b and f == 3.5) 42 else 1;
        \\}
    , "start", 42);
}

test "instantiation diagnostics check use of types returned by captured union methods" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\fn Pair(comptime A: type, comptime B: type) type {
        \\    return union { a: A, b: B,
        \\        fn add(comptime x: anytype) type { return Pair(A, Pair(@TypeOf(x), void)); }
        \\    };
        \\}
        \\fn make(x: anytype) Pair(@TypeOf(x), void) { return .{ .a = x }; }
        \\export fn start() void {
        \\    _ = @TypeOf(make(3)).add(4);
        \\    @TypeOf(make(3)).add(4);
        \\}
    ));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("value of type 'type' ignored", d.reason.lowering);
    try testing.expectEqual(9, d.location.line);
}

test "dependent TypeOf parameters bind distinct type values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn widths(expected: anytype, actual: @TypeOf(expected)) u32 {
        \\    return 10 * @bitSizeOf(expected) + @bitSizeOf(actual);
        \\}
        \\export fn start() u32 {
        \\    return widths(enum(u3) { a }, enum(u5) { b }) + widths(u4, u7);
        \\}
    , "start", 82);
}

test "instantiation diagnostics point to the dependent parameter before ABI erasure" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "fn pair(x: anytype, _: @TypeOf(x)) void {}\nexport fn start() void { pair(@as(u0, 0), ";
    _ = try s.request("root.zig", null);
    try testing.expectError(error.UnsupportedExpression, s.supply(prefix ++ "\"bad\"); }"));
    const d = s.diagnostic.?;
    try testing.expectEqual(1, d.notes.len);
    try testing.expectEqualStrings("parameter type declared here", d.notes[0].message);
    try testing.expectEqual(24, d.notes[0].location.column);
}

test "instantiation diagnostics distinguish a runtime argument from a comptime peer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\fn pair(x: anytype, _: @TypeOf(x)) void {}
        \\export fn start(y: u32) void { pair(3, y); }
    ));
    const d = s.diagnostic.?;
    try testing.expectEqual(1, d.notes.len);
    try testing.expectEqualStrings("value casted to 'comptime_int' must be comptime-known", d.notes[0].message);
}

test "instantiation diagnostics use the returned function's result type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\const Pred = fn(type) bool;
        \\fn predicate(comptime _: bool) Pred { return testType; }
        \\fn testType(comptime _: type) bool { return false; }
        \\fn apply(x: anytype) predicate(true)(@TypeOf(x)) {}
        \\export fn start() void { _ = apply(1); }
    ));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("expected type 'type', found 'bool'", d.reason.lowering);
    try testing.expectEqual(37, d.location.column);
    try testing.expectEqualStrings("generic function instantiated here", d.notes[0].message);
    try testing.expectEqual(35, d.notes[0].location.column);
}

test "instantiation diagnostics reject a non-inline callback before expansion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\fn noop() void {}
        \\inline fn apply(comptime f: fn () callconv(.@"inline") void) void { f(); }
        \\export fn start() void { apply(noop); }
    ));
    const d = s.diagnostic.?;
    try testing.expectEqual(32, d.location.column);
    try testing.expectEqualStrings("expected type 'fn () callconv(.@\"inline\") void', found 'fn () void'", d.reason.lowering);
    try testing.expectEqual(2, d.notes.len);
    try testing.expectEqualStrings("parameter type declared here", d.notes[1].message);
}

test "instantiation diagnostics trace arity through an inline callback parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectError(error.ArgumentCount, s.supply(
        \\inline fn noop() void {}
        \\inline fn apply(comptime f: fn () callconv(.@"inline") void) void { f(1); }
        \\export fn start() void { apply(noop); }
    ));
    const d = s.diagnostic.?;
    try testing.expectEqual(2, d.notes.len);
    try testing.expectEqualStrings("called inline here", d.notes[1].message);
}

test "instantiation diagnostics only trace the still active inline call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectError(error.NarrowingReturn, s.supply(
        \\inline fn inner(x: i32) i32 { return x; }
        \\inline fn outer(x: i32) u32 { return @as(u32, inner(x)); }
        \\export fn start(y: i32) u32 { return outer(y); }
    ));
    const d = s.diagnostic.?;
    try testing.expectEqual(2, d.notes.len);
    try testing.expectEqualStrings("called inline here", d.notes[1].message);
    try testing.expectEqual(3, d.notes[1].location.line);
}

test "file constant passes a returned comparator as a comptime argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime T: type) fn(T, T) bool {
        \\    return struct { fn less(a: T, b: T) bool { return a < b; } }.less;
        \\}
        \\const lessByte = make(u8);
        \\fn apply(comptime f: fn(u8, u8) bool) u8 { return if (f(1, 2)) 42 else 0; }
        \\export fn start() u8 { return apply(lessByte); }
    , "start", 42);
}

test "factory method takes a captured single pointer by value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Cell(comptime T: type) type {
        \\    return struct {
        \\        delta: u64,
        \\        fn add(self: *@This(), item: T) void { item.* += self.delta; }
        \\    };
        \\}
        \\export fn start() u64 {
        \\    var cell: Cell(*u64) = .{ .delta = 17 };
        \\    var n: u64 = 25;
        \\    cell.add(&n);
        \\    return n;
        \\}
    , "start", 42);
}

test "nested iterator captures a many pointer to its parent factory's packed type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { n: usize };
        \\fn Table(comptime V: type) type {
        \\    return struct {
        \\        const Metadata = packed struct {
        \\            used: u1, tag: u7,
        \\            fn isUsed(self: Metadata) bool { return self.used == 1; }
        \\        };
        \\        metadata: ?[*]Metadata = null,
        \\        const Values = Fields(V);
        \\        fn Fields(comptime T: type) type {
        \\            return struct {
        \\                len: usize, metadata: [*]const Metadata, items: [*]T,
        \\                fn next(self: *@This()) ?*T {
        \\                    if (self.len == 0) return null;
        \\                    if (self.metadata[0].isUsed()) return &self.items[0];
        \\                    return null;
        \\                }
        \\            };
        \\        }
        \\        fn values(self: @This()) Values {
        \\            if (self.metadata) |m| return .{ .len = 1, .metadata = m, .items = undefined };
        \\            return .{ .len = 0, .metadata = undefined, .items = undefined };
        \\        }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const Map = Table(Entry);
        \\    const t: Map = .{};
        \\    var it = t.values();
        \\    return if (it.next() == null) 0 else 1;
        \\}
    , "start", 0);
}

test "iterator advances a many pointer field by the captured element size" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Cursor(comptime T: type) type {
        \\    return struct {
        \\        items: [*]T,
        \\        fn next(self: *@This()) ?*T {
        \\            const item = &self.items[0];
        \\            self.items += 1;
        \\            return item;
        \\        }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    var items = [_]u32{13, 29};
        \\    var it: Cursor(u32) = .{ .items = &items };
        \\    const a = it.next().?;
        \\    const b = it.next().?;
        \\    return a.* + b.*;
        \\}
    , "start", 42);
}

test "selected local record methods take captured enum and record parameters" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Shelf(comptime enabled: bool) type {
        \\    const Mode = enum(u8) { idle = 3, busy =
    ;
    const body =
        \\    };
        \\    const Change = struct { count: u8 };
        \\    const State = if (enabled) struct {
        \\        mode: Mode = .idle,
        \\        fn set(self: *@This(), mode: Mode) void { self.mode = mode; }
        \\        fn read(self: *const @This(), change: Change) u8 {
        \\            return @intFromEnum(self.mode) + change.count;
        \\        }
        \\    } else struct {};
        \\    return struct { state: State = .{} };
        \\}
        \\export fn start() u8 {
        \\    const S = Shelf(true);
        \\    var shelf: S = .{};
        \\    shelf.state.set(.busy);
        \\    return shelf.state.read(.{ .count =
    ;
    const tail = " }); }";
    try tests.checkSource(&s, head ++ "35" ++ body ++ "7" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "15" ++ body ++ "7" ++ tail, "start", 22);
    try tests.checkSource(&s, head ++ "15" ++ body ++ "9" ++ tail, "start", 24);
}

test "factory captures the selected local struct across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Shelf(comptime enabled: bool) type {
        \\    const Mode = enum { idle, busy };
        \\    const State = if (enabled) struct { mode: Mode = .busy, count: u8 = 7 } else struct { count: u32 = 32 };
        \\    return struct { state: State = .{} };
        \\}
        \\export fn start() usize {
        \\    const S = Shelf(
    ;
    const tail =
        \\);
        \\    const shelf: S = .{};
        \\    return @as(usize, shelf.state.count) + @sizeOf(S);
        \\}
    ;
    try tests.checkSource(&s, head ++ "true" ++ tail, "start", 9);
    try tests.checkSource(&s, head ++ "false" ++ tail, "start", 36);
    try tests.checkSource(&s, head ++ "true); const shelf: S = .{}; return @intFromEnum(shelf.state.mode); }", "start", 1);
}

test "local type factory call captures a named array constant" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Row = [2]u64;
        \\fn Table(comptime values: Row, index: comptime_int) type {
        \\    return struct {
        \\        fn get() u8 { return @intCast(values[index]); }
        \\    };
        \\}
        \\export fn start() u8 { const T = Table(prices, 1); return T.get(); }
    ;
    try tests.checkSource(&s, source ++ "const prices = Row{ 5, 42 };", "start", 42);
    try tests.checkSource(&s, source ++ "const prices = Row{ 5, 19 };", "start", 19);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "const Small = [2]u32; const prices = Small{ 5, 19 };", "start"));
}

test "factory snapshots a mutated comptime array at each call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Row = [2]u64;
        \\const initial = Row{ 7, 26 };
        \\fn Table(comptime row: Row) type {
        \\    return struct {
        \\        fn read() u64 { return row[1]; }
        \\    };
        \\}
        \\fn rows() Row {
        \\    comptime var row = initial;
        \\    inline for (&row) |*item| item.* += 9;
        \\    const A = Table(row);
        \\    row[1] = 7;
        \\    const B = Table(row);
        \\    return Row{ A.read(), B.read() };
        \\}
        \\export fn start() u8 {
    ;
    const tail =
        \\rows();
        \\    return @intCast(a[0] + a[1]);
        \\}
    ;
    try tests.checkSource(&s, source ++ "const a = comptime " ++ tail, "start", 42);
    try tests.checkSource(&s, source ++ "const a = " ++ tail, "start", 42);
}

test "comptime variable copies a named array initializer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Row = [2]u64;
        \\const initial = Row{ 7, 26 };
        \\fn total() u8 {
        \\    comptime var row = initial;
        \\    row[1] += 9;
        \\    if (initial[1] != 26) return 0;
        \\    return @intCast(row[1] + initial[0]);
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { return comptime total(); }", "start", 42);
    try tests.checkSource(&s, source ++ "export fn start() u8 { return total(); }", "start", 42);
}

test "factory captures a computed fixed array by value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = [2]u64;
        \\fn row(n: comptime_int) Row {
        \\    return Row{ n, n + 7 };
        \\}
        \\fn Table(comptime values: Row, index: comptime_int) type {
        \\    return struct {
        \\        fn get() u8 { return @intCast(values[index]); }
        \\    };
        \\}
        \\const T = Table(row(35), 1);
        \\export fn start() u8 { return T.get(); }
    , "start", 42);
}

test "factory method returns its captured array through an early return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Slot(T: type) type {
        \\    return struct {
        \\        pending: ?*anyopaque,
        \\        result: T,
        \\        fn get(f: *@This()) T {
        \\            const p = f.pending orelse return f.result;
        \\            const value: *u8 = @ptrCast(p);
        \\            f.result[31] = value.*;
        \\            f.pending = null;
        \\            return f.result;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var f: Slot([32]u8) = .{ .pending = null, .result = @splat(5) };
        \\    f.result[31] = 11;
        \\    const a = f.get();
        \\    var n: u8 = 37;
        \\    f.pending = &n;
        \\    const b = f.get();
        \\    if (a[31] != 11 or b[0] != 5 or f.pending != null) return 1;
        \\    return a[0] + b[31];
        \\}
    , "start", 42);
}

test "local callback casts erased storage to its captured result type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const callback =
        \\fn run(function: anytype, out: *B) void {
        \\    const Result = @typeInfo(@TypeOf(function)).@"fn".return_type.?;
        \\    const S = struct {
        \\        fn start(result: *anyopaque) void {
        \\            const ptr: *Result = @ptrCast(@alignCast(result));
        \\            ptr.* = @call(.auto, function, .{});
        \\        }
        \\    };
        \\    S.start(@ptrCast(out));
        \\}
        \\export fn start() u8 {
        \\    var a: B = undefined;
        \\    run(make, &a);
        \\    return a
    ;
    try tests.checkSource(&s,
        \\const B = [32]u8;
        \\fn make() B { return @splat(5); }
    ++ callback ++ "[31]; }", "start", 5);
    try tests.checkSource(&s,
        \\const B = struct { x: [32]u8 align(32) };
        \\fn make() B { return .{ .x = @splat(7) }; }
    ++ callback ++ ".x[31]; }", "start", 7);
}

test "factory captured array type keeps its default across independent edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Row(comptime bits: u16) type {
        \\    const Item = @Int(.unsigned, bits);
        \\    const Cells = [3]Item;
        \\    return struct { cells: Cells = @splat(
    ;
    const middle = ") }; }\nexport fn start() usize { const R = Row(";
    const tail =
        \\);
        \\    const a: R = .{};
        \\    const b: R = .{ .cells = @splat(7) };
        \\    return @as(usize, a.cells[2]) + b.cells[0] + @sizeOf(R);
        \\}
    ;
    try tests.checkSource(&s, head ++ "32" ++ middle ++ "8" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "32" ++ middle ++ "16" ++ tail, "start", 45);
    try tests.checkSource(&s, head ++ "10" ++ middle ++ "16" ++ tail, "start", 23);
    try testing.expectError(error.OutOfRange, s.begin(head ++ "256" ++ middle ++ "8" ++ tail, "start"));
}

test "factory constant calls a sibling with a captured width and local array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Units(comptime width: u16) type {
        \\    const labels = [_]u5{ 3, 1, 4 };
        \\    return struct {
        \\        pub const count = width / 2;
        \\        pub fn label() u5 { return labels[2]; }
        \\    };
        \\}
        \\fn Shelf(comptime width: u16, comptime reserved: u16) type {
        \\    return struct {
        \\        const free = Units(width).count - reserved;
        \\        slots: [free]u8 = undefined,
        \\    };
        \\}
        \\export fn start() usize { return @as(usize, Units(10).label()) + @sizeOf(Shelf(
    ;
    try tests.checkSource(&s, source ++ "90, 3)); }", "start", 46);
    try tests.checkSource(&s, source ++ "80, 3)); }", "start", 41);
    try tests.checkSource(&s, source ++ "80, 8)); }", "start", 36);
}

test "factory constructor takes nested options with captured defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Storage(comptime width: usize) type {
        \\    return struct { value: u8, bytes: [width]u8 = undefined };
        \\}
        \\fn Box(comptime width: usize, comptime initial: u8) type {
        \\    const State = Storage(width * 2);
        \\    return struct {
        \\        const Self = @This();
        \\        state: State,
        \\        pub const Options = struct { value: u8 = initial };
        \\        pub fn init(options: Options) Self { return Self{ .state = .{ .value = options.value } }; }
        \\    };
        \\}
        \\const A = Box(2, 7);
        \\const B = Box(3, 23);
        \\export fn start() u8 {
        \\    return 2 * A.init(.{}).state.value + B.init(.{}).state.value + A.init(.{ .value = 5 }).state.value;
        \\}
    , "start", 42);
}

test "nested iterator points to the parent factory's Self alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime V: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        value: V,
        \\        const Iterator = struct { table: *const Self, index: usize = 0 };
        \\        fn iterator(self: *const Self) Iterator { return .{ .table = self }; }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const t: Table(usize) = .{ .value = 42 };
        \\    return t.iterator().table.value;
        \\}
    , "start", 42);
}

test "factory nested method reads its parent's specialized scalar bound" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Config = struct { limit: usize };
        \\fn Table(comptime config: Config) type {
        \\    return struct {
        \\        const bound = config.limit;
        \\        const Entry = struct {
        \\            n: usize,
        \\            fn count(self: *Entry) usize {
        \\                var len: usize = 0;
        \\                while (len < bound and len < self.n) len += 1;
        \\                return len + @sizeOf(Entry) + @alignOf(Entry);
        \\            }
        \\        };
        \\        fn run(_: @This()) usize {
        \\            var e: Entry = .{ .n = 8 };
        \\            return e.count();
        \\        }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const t: Table(.{ .limit = 5 }) = .{};
        \\    const u: Table(.{ .limit = 10 }) = .{};
        \\    return t.run() * 10 + u.run();
        \\}
    , "start", 234);
}

test "factory nested method captures the index type and result array length" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { first, last };
        \\const Config = struct { limit: usize };
        \\fn Table(comptime config: Config) type {
        \\    return struct {
        \\        const bound = config.limit;
        \\        const Index = @Int(.unsigned, config.limit);
        \\        const Entry = struct {
        \\            n: [bound]usize,
        \\            fn data(self: *Entry, i: Index, kind: Kind) *[bound]usize {
        \\                self.n[i] = @backingInt(kind);
        \\                return &self.n;
        \\            }
        \\        };
        \\        fn read(ptr: *[bound]usize) usize {
        \\            return ptr.len * 10 + ptr[1];
        \\        }
        \\        fn run(_: @This()) usize {
        \\            var e: Entry = undefined;
        \\            return read(e.data(1, .last));
        \\        }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const t: Table(.{ .limit = 5 }) = .{};
        \\    return t.run();
        \\}
    , "start", 51);
}

test "factory nested header stores many pointers to captured records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { data: [33]u8 };
        \\fn Table(comptime V: type) type {
        \\    return struct {
        \\        const Header = struct { values: [*]V, size: u32 };
        \\        fn measure(_: @This()) usize { return @sizeOf(Header) * 10 + @alignOf(Header); }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const table: Table(Entry) = .{};
        \\    return table.measure();
        \\}
    , "start", 168);
}

test "factory nested fields select scalar or void storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime enabled: bool) type {
        \\    return struct {
        \\        const Entry = struct {
        \\            size: if (enabled) usize else void,
        \\            flag: if (enabled) bool else void,
        \\            tag: u8,
        \\        };
        \\        fn measure(_: @This()) usize { return @sizeOf(Entry); }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const a: Table(true) = .{};
        \\    const b: Table(false) = .{};
        \\    return a.measure() * 10 + b.measure();
        \\}
    , "start", 161);
}

test "factory conditional field retains a qualified enum layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Types = struct { pub const Mode = enum(u32) { a, b }; };
        \\fn Record(comptime enabled: bool) type {
        \\    return struct { mode: if (enabled) Types.Mode else void, tag: u8 };
        \\}
        \\export fn start() usize {
        \\    const a: Record(true) = undefined;
        \\    const b: Record(false) = undefined;
        \\    return @sizeOf(@TypeOf(a)) * 10 + @sizeOf(@TypeOf(b));
        \\}
    , "start", 81);
}

test "a fallible result alias forwards both types through a wrapper" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Pair(comptime K: type, comptime V: type) type {
        \\    return struct { key: K, value: V };
        \\}
        \\fn Wrap(comptime K: type, comptime V: type) type {
        \\    return Pair(V, K);
        \\}
        \\const Entry = Wrap(u8, u16);
        \\fn make(n: u8) error{Bad}!Entry {
        \\    if (n == 0) return error.Bad;
        \\    return .{ .key = 300, .value = n };
        \\}
        \\export fn start() u16 {
        \\    const e = make(7) catch return 1;
        \\    return e.key + e.value - 265;
        \\}
    , "start", 42);
}

test "a factory method computes its fallible result through a file alias after anytype inference" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Table = Custom;
        \\fn Custom(comptime T: type, comptime C: type, comptime n: u8) type {
        \\    return struct {
        \\        value: T, ctx: C,
    ;
    const suffix =
        \\        fn clone(self: @This(), ctx: anytype) error{Bad}!Table(T, @TypeOf(ctx), n) {
        \\            const other: Table(T, @TypeOf(ctx), n) = .{ .value = self.value + n, .ctx = ctx };
        \\            return other;
        \\        }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    const t: Table(u32, u8, 4) = .{ .value = 29, .ctx = 3 };
        \\    const r = t.clone(@as(u16, 9)) catch return 0;
        \\    return r.value + r.ctx;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ suffix, "start", 42);
    const reject = "comptime { if (C == u16) @compileError(\"bad context\"); }";
    try testing.expectError(error.ComptimeError, s.begin(prefix ++ reject ++ suffix, "start"));
}

test "TypeOf a factory value exposes its specialized child namespace but a pointer does not" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Inner(comptime T: type) type {
        \\    return struct { item: T, pub const capacity = 42; };
        \\}
        \\fn Table(comptime T: type) type {
        \\    return struct { const Child = Inner(T); child: Child };
        \\}
        \\export fn start() u32 {
        \\    const t: Table(u32) = .{ .child = .{ .item = 17 } };
        \\    return @TypeOf(
    ;
    const suffix = ").Child.capacity; }";
    try tests.checkSource(&s, prefix ++ "t" ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "&t" ++ suffix, "start"));
}

test "fallible generic method projects a nested factory record through an alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const E = error{Bad};
        \\fn Inner(comptime T: type) type {
        \\    return struct { pub const Entry = struct { item: T }; };
        \\}
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        value: T,
        \\        const Child = Inner(T);
        \\        const Entry = Child.Entry;
        \\        fn get(self: *@This(), extra: anytype) E!Entry { return .{ .item = self.value + extra }; }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    var t: Table(u32) = .{ .value = 31 };
        \\    const e = t.get(@as(u32, 11)) catch return 0;
        \\    return e.item;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "generic method takes a captured small integer by value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        fn read(base: anytype, key: T, extra: u8) u8 { return base + key + extra; }
        \\    };
        \\}
        \\export fn start() u8 { return Table(
    ;
    try tests.checkSource(&s, prefix ++ "u0).read(@as(u8, 30), 0, 5); }", "start", 35);
    try tests.checkSource(&s, prefix ++ "u3).read(@as(u8, 30), 7, 5); }", "start", 42);
    try testing.expectError(error.ArgumentOutOfRange, s.begin(prefix ++ "u3).read(@as(u8, 30), 8, 5); }", "start"));
    try testing.expectError(error.UnsupportedExpression, s.begin(prefix ++ "u3).read(@as(u8, 30), true, 5); }", "start"));
    try testing.expectEqual(3, s.diagnostic.?.reason.found_bool.bits);
}

test "generic method returns an optional captured small integer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        fn get(value: anytype, present: bool) ?T { return if (present) value else null; }
        \\    };
        \\}
        \\export fn start() u8 { return Table(
    ;
    try tests.checkSource(&s, prefix ++ "u0).get(@as(u0, 0), true) orelse return 99; }", "start", 0);
    try tests.checkSource(&s, prefix ++ "u0).get(@as(u0, 0), false) orelse return 99; }", "start", 99);
    try tests.checkSource(&s, prefix ++ "u5).get(@as(u5, 23), true) orelse return 99; }", "start", 23);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "u5).get(true, true) orelse return 99; }", "start"));
}

test "factory method takes a pointer to a captured integer including a zero-bit payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const table =
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        fn find() ?*T { return @ptrFromInt(42); }
        \\        fn addr(p: *const T) usize { return @intFromPtr(p); }
        \\        fn write(p: *T) void { p.* = 17; }
        \\    };
        \\}
    ;
    try tests.checkSource(&s, table ++
        \\export fn start() usize {
        \\    const V = Table(u0);
        \\    if (V.find()) |p| return V.addr(p);
        \\    return 0;
        \\}
    , "start", 42);
    const prefix = table ++ "export fn start() u8 { var n: u8 = 1; const p: *";
    const suffix = " = &n; Table(u8).write(p); return n; }";
    try tests.checkSource(&s, prefix ++ "u8" ++ suffix, "start", 17);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const u8" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(table ++ "export fn start() u16 { var n: u16 = 1; Table(u8).write(&n); return n; }", "start"));
}

test "factory method queries packed sibling layout without building a record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        value: T,
        \\        const Flags = packed struct { code: u9, used: u1 };
        \\        fn measure(_: @This()) usize { return @sizeOf(Flags) * 100 + @bitSizeOf(Flags); }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const table: Table(u32) = .{ .value = 7 };
        \\    return table.measure();
        \\}
    , "start", 210);
}

test "factory method returns a sibling factory call alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime V: type) type {
        \\    return struct {
        \\        value: V,
        \\        const View = Box(V);
        \\        fn Box(comptime T: type) type { return struct { item: T }; }
        \\        fn view(self: @This()) View { return .{ .item = self.value }; }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    const a: Table(u32) = .{ .value = 317 };
        \\    const b = a.view();
        \\    return b.item;
        \\}
    , "start", 317);
}

test "extended float field supplies the bit cast destination" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { x: f80, y: f128 };
        \\fn read(a: u80, b: u128) u8 {
        \\    var p: R = undefined;
        \\    p.x = @bitCast(a);
        \\    p.y = @bitCast(b);
        \\    return if (p.x == -1.5 and p.y == 3.25) 42 else 1;
        \\}
        \\export fn start() u8 { return read(0xbfffc000000000000000, 0x4000a000000000000000000000000000); }
    , "start", 42);
}

test "factory vector fields preserve lane values across record returns" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Pair(comptime T: type) type { return struct { x: T, y: T }; }
        \\fn make(x: anytype) Pair(@TypeOf(x)) { return .{ .x = x, .y = @trunc(x) }; }
        \\export fn start() u8 {
        \\    inline for ([_]type{ f32, f80 }) |T| {
        \\        const V = @Vector(2, T);
        \\        var p: Pair(V) = undefined;
        \\        p = make(V{ 1.5, -2.75 });
        \\        if (p.x[0] != 1.5 or p.y[1] != -2.0) return 1;
        \\    }
        \\    return 42;
        \\}
    , "start", 42);
}

test "a pointer field follows an imported factory alias across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const State = struct { ptr: *const lib.Item };
        \\export fn start() u8 {
        \\    const item: lib.Byte = .{ .n = 42 };
        \\    const state: State = .{ .ptr = &item };
        \\    return state.ptr.n;
        \\}
    };
    const head =
        \\fn Box(comptime T: type) type { return struct { n: T }; }
        \\pub const Byte = Box(u8);
        \\pub const Item = Box(
    ;
    var lib: Session.Source = .{ .path = "lib.zig", .bytes = head ++ "u8);" };
    try tests.checkFiles(&s, &.{ root, lib }, "start", 42);
    lib.bytes = head ++ "u16);";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&.{ root, lib }, "start"));
}

test "extended float fields survive assignment and a record return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Pair(comptime T: type) type { return struct { x: T, y: i32 }; }
        \\fn make(x: anytype) Pair(@TypeOf(x)) {
        \\    var p: Pair(@TypeOf(x)) = undefined;
        \\    p.y = -3;
        \\    p.x = x;
        \\    return p;
        \\}
        \\export fn start() u8 {
        \\    inline for ([_]type{ f80, f128 }) |T| {
        \\        var p: Pair(T) = undefined;
        \\        p = make(@as(T, 1.5));
        \\        if (p.x != 1.5 or p.y != -3) return 1;
        \\    }
        \\    return 42;
        \\}
    , "start", 42);
}

test "a defaulted factory receiver can borrow layout storage even with scalar arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("cell.zig");
        \\const Inner = struct { map: lib.Cell(u8, u8) = .empty };
        \\const Outer = struct { value: Inner };
        \\fn check(arg: *Outer) u8 { return arg.value.map.get(25); }
        \\export fn start() u8 { var o: Outer = .{ .value = .{} }; return check(&o); }
        },
        .{ .path = "cell.zig", .bytes =
        \\pub fn Cell(comptime K: type, comptime V: type) type {
        \\    return struct {
        \\        size: V = 17,
        \\        pub const empty: @This() = .{};
        \\        pub fn get(self: @This(), k: K) V { return self.size + k; }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "a field factory borrowing an enum resolves a sibling type in its initializer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("table.zig");
        \\const Key = enum(u16) { one, two };
        \\const State = struct { flag: u8, table: lib.Table(Key, u8) = .{} };
        \\export fn start() u8 { const st: State = .{ .flag = 3 }; return st.table.entries.n; }
    };
    const head =
        \\fn List(comptime Item: type) type { return struct { n: u8 = @sizeOf(Item) }; }
        \\pub fn Table(comptime K: type, comptime V: type) type {
        \\    return struct {
        \\        entries: Entries = .{},
        \\        const Row = struct { key: K, val: V };
        \\        const count = 17;
        \\        const Entries = List(
    ;
    const tail = "); }; }";
    var lib: Session.Source = .{ .path = "table.zig", .bytes = head ++ "Row" ++ tail };
    try tests.checkFiles(&s, &.{ root, lib }, "start", 4);
    lib.bytes = head ++ "count" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&.{ root, lib }, "start"));
}

test "a sibling factory field borrows its enum for a method call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("cell.zig");
        \\const Outer = struct {
        \\    const Key = enum(u8) { x = 25 };
        \\    const Map = lib.Cell(Key, u8, true);
        \\    map: Map,
        \\    fn check(arg: *Outer) u8 { return arg.map.get(.x); }
        \\};
        \\export fn start() u8 { var o: Outer = undefined; return o.check(); }
        },
        .{ .path = "cell.zig", .bytes =
        \\const lib = @import("list.zig");
        \\pub fn Cell(comptime K: type, comptime V: type, comptime add: bool) type {
        \\    return struct {
        \\        const Entry = struct { key: K };
        \\        const List = lib.List(Entry);
        \\        list: List,
        \\        pub fn get(self: *@This(), k: K) V {
        \\            self.list.size = if (add) 17 else 0;
        \\            return self.list.view().count() + @backingInt(k);
        \\        }
        \\    };
        \\}
        },
        .{ .path = "list.zig", .bytes =
        \\pub fn List(comptime T: type) type {
        \\    return struct {
        \\        size: u8,
        \\        pub const View = struct {
        \\            size: u8,
        \\            pub fn count(self: View) u8 {
        \\                return self.size * @sizeOf(@FieldType(T, "key"));
        \\            }
        \\        };
        \\        pub fn view(self: @This()) View { return .{ .size = self.size }; }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "a method on a defaulted factory field borrows its enum argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("cell.zig");
        \\const Key = enum(u8) { x = 25, y = 4 };
        \\const Inner = struct { map: lib.Cell(Key, u8) = .empty };
        \\const Outer = struct { value: Inner };
        \\fn check(arg: *Outer) u8 { return arg.value.map.get(.x); }
        \\export fn start() u8 { var o: Outer = .{ .value = .{} }; return check(&o); }
        },
        .{ .path = "cell.zig", .bytes =
        \\pub fn Cell(comptime K: type, comptime V: type) type {
        \\    return Impl(K, V, Context(K));
        \\}
        \\fn Context(comptime K: type) type {
        \\    return struct { pub const code = makeCode(K, @This()); };
        \\}
        \\fn makeCode(comptime K: type, comptime C: type) fn(C, K) u8 {
        \\    return struct { fn code(_: C, k: K) u8 { return @intFromEnum(k); } }.code;
        \\}
        \\fn Impl(comptime K: type, comptime V: type, comptime C: type) type {
        \\    return struct {
        \\        size: V = 17,
        \\        pub const empty: @This() = .{};
        \\        pub fn get(self: @This(), k: K) V { return self.read(k, undefined); }
        \\        fn read(self: @This(), k: K, ctx: C) V { return self.adapt(k, ctx); }
        \\        fn adapt(self: @This(), k: anytype, ctx: anytype) V { return self.size + ctx.code(k); }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "a returned callback cannot substitute a different enum with the same tags" {
    const prefix =
        \\const A = enum(u8) { x = 42, y = 4 };
        \\const B = enum(u8) { x = 42, y = 4 };
        \\fn Context(comptime K: type) type { return struct { pub const code = makeCode(K, @This()); }; }
        \\export fn start() u8 { const ctx = Context(A){}; return ctx.code(.x); }
        \\fn makeCode(comptime K: type, comptime C: type) fn(C, K) u8 {
    ;
    const guard = "comptime { if (K == []const u8) @compileError(\"slice key\"); }";
    const method = "return struct { fn code(_: C, k:";
    const suffix = ") u8 { return @intFromEnum(k); } }.code; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, prefix ++ guard ++ method ++ "K" ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ guard ++ method ++ "B" ++ suffix, "start"));
    const reject = "comptime { if (K != []const u8) @compileError(\"expected slice\"); }";
    try testing.expectError(error.ComptimeError, s.begin(prefix ++ reject ++ method ++ "K" ++ suffix, "start"));
}

test "local aliases retain imported factory options" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const A = lib.Small;
        \\    const B = lib.Other;
        \\    return @as(u8, A.get()) * 10 + B.get();
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Small = Make(u3, .{ .n = 5, .flag = true });
        \\pub const Other = if (false) @compileError("unselected") else Make(u3, .{ .n = 5, .flag = false });
        \\fn Config(comptime T: type) type { return struct { n: T, flag: bool }; }
        \\fn Make(comptime T: type, comptime cfg: Config(T)) type {
        \\    return struct { pub fn get() T { return if (cfg.flag) cfg.n else 2; } };
        \\}
        },
    }, "start", 52);
}

test "a typed variable resolves its initializer through an imported factory alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const A = lib.Small;
        \\fn inc(comptime T: type, n: T, a: *A) void { a.n += n; }
        \\export fn start() u32 {
        \\    var a: A = .init();
        \\    inc(u32, 5, &a);
        \\    return a.n;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Small = Make(u32, .{ .n = 37, .flag = true });
        \\fn Config(comptime T: type) type { return struct { n: T, flag: bool }; }
        \\fn Make(comptime T: type, comptime cfg: Config(T)) type {
        \\    return struct {
        \\        n: T,
        \\        pub fn init() @This() { return .{ .n = if (cfg.flag) cfg.n else 8 }; }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "factory width selection preserves nonbuiltin integer types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const I = if (@bitSizeOf(T) < 8) u8 else T;
        \\        value: I,
        \\        pub fn read(x: I) I {
        \\            const b: @This() = .{ .value = x };
        \\            return b.value +% 1;
        \\        }
        \\    };
        \\}
        \\const A = Box(u3);
        \\const B = Box(u11);
        \\export fn start() u8 { return A.read(20) + @as(u8, @intCast(B.read(2047))); }
    , "start", 21);
}

test "factory options retain both words of a captured integer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Params(comptime T: type) type { return struct { n: T }; }
        \\fn Make(comptime T: type, comptime cfg: Params(T)) type {
        \\    return struct {
        \\        const I = if (@bitSizeOf(T) < 8) u8 else T;
        \\        fn identity(x: I) I { return x; }
        \\        pub fn get() T { return identity(cfg.n); }
        \\    };
        \\}
        \\const A = Make(u82, .{ .n = 0x100000000000000000009 });
        \\export fn start() u8 {
        \\    const C = A;
        \\    return @truncate((C.get() >> 80) + C.get());
        \\}
    , "start", 10);
}

test "a tuple parameter exposes its padded storage as a borrowed byte slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(args: struct { u16, u8 }) u8 {
        \\    const bytes: []const u8 = @ptrCast(&args);
        \\    return bytes[1] + @as(u8, @intCast(bytes.len));
        \\}
        \\export fn start() u8 { return read(.{ 0x2651, 91 }); }
    , "start", 42);
}

test "an optional opaque pointer in a factory is not a self pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Token = opaque {};
        \\fn Box(comptime T: type) type { return struct { token: ?*Token, result: T }; }
        \\fn run(ptr: *Token) u8 {
        \\    var box: Box(u8) = undefined;
        \\    box.token = ptr;
        \\    return if (box.token == null) 1 else 42;
        \\}
        \\export fn start() u8 { return run(@ptrFromInt(4096)); }
    , "start", 42);
}

test "a factory lays out a reflected inferred error union beside an optional opaque pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Token = opaque {};
        \\fn Box(comptime T: type) type { return struct { token: ?*Token, result: T }; }
        \\fn answer() !void { return error.No; }
        \\fn units(n: usize) u8 { return @intCast(n); }
        \\inline fn alignment(comptime T: type) u8 { return comptime units(@alignOf(T)); }
        \\export fn start() u8 {
        \\    const T = @typeInfo(@TypeOf(answer)).@"fn".return_type.?;
        \\    return @sizeOf(Box(T)) + @sizeOf(T) + alignment(T);
        \\}
    , "start", 20);
}

test "a factory method returns the captured callback error set" {
    const source =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        n: u8,
        \\        fn wait(b: *@This()) T { if (b.n == 0) return error.Busy; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const T = @typeInfo(@TypeOf(work)).@"fn".return_type.?;
        \\    var b = Box(T){ .n = 1 };
        \\    b.wait() catch return 2;
        \\    b.n = 0;
        \\    b.wait() catch |e| return if (e == error.Busy) 42 else 3;
        \\    return 4;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "fn work() !void { return error.Busy; }", "start", 42);
    try tests.checkSource(&s, source ++ "fn work() error{Z,Busy}!void {}", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn work() error{Z}!void {}", "start"));
}

test "a captured void error field returns success and the stored error name" {
    const source =
        \\inline fn alignment(comptime T: type) usize { return @alignOf(T); }
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        result: T,
        \\        fn wait(b: *@This()) T {
        \\            if (alignment(T) != 2) unreachable;
        \\            return b.result;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const T = @typeInfo(@TypeOf(work)).@"fn".return_type.?;
        \\    var ok = Box(T){ .result = {} };
        \\    ok.wait() catch return 2;
        \\    var bad = Box(T){ .result = error.Z };
        \\    bad.wait() catch |e| return if (e == error.Z) 42 else 3;
        \\    return 4;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "fn work() error{Z,A}!void {}", "start", 42);
    try tests.checkSource(&s, source ++ "fn work() !void { return error.Z; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn work() !void { return error.A; }", "start"));
}

test "a captured error field lends exactly its own bytes to a writer" {
    const source =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        pad: usize,
        \\        result: T,
        \\        fn wait(b: *@This()) T { return b.result; }
        \\    };
        \\}
        \\fn work() !void { return error.Z; }
        \\fn clear(bytes: []u8) void { if (bytes.len == 2) @memset(bytes, 0); }
        \\export fn start() u8 {
        \\    const T = @typeInfo(@TypeOf(work)).@"fn".return_type.?;
    ;
    const tail =
        \\ b = Box(T){ .pad = 42, .result = error.Z };
        \\    clear(@ptrCast(&b.result));
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "var" ++ tail ++ " b.wait() catch return 2; return @intCast(b.pad); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "const" ++ tail ++ " return 0; }", "start"));
}

test "generic result storage lends a reflected field to an indirect writer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var saved: usize = 0;
        \\const Item = struct { buf: []u8 };
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var types: [params.len]type = undefined;
        \\    inline for (params, 0..) |param, i| types[i] = param.?;
        \\    return @Tuple(&types);
        \\}
        \\const Token = opaque {};
        \\fn Box(T: type) type { return struct {
        \\    token: ?*Token, result: T,
        \\    fn wait(b: *@This()) T { return b.result; }
        \\}; }
        \\const Handle = struct { ctx: ?*anyopaque, write: *const fn (?*anyopaque, []u8, []const u8) ?*Token };
        \\fn clear(_: ?*anyopaque, bytes: []u8, args: []const u8) ?*Token {
        \\    if (args.len != 8) unreachable;
        \\    if (bytes.len != 2) unreachable;
    ;
    const tail =
        \\    @memset(bytes, 0);
        \\    return null;
        \\}
        \\fn run(h: Handle, f: anytype, args: Args(@TypeOf(f))) Box(@typeInfo(@TypeOf(f)).@"fn".return_type.?) {
        \\    const T = @typeInfo(@TypeOf(f)).@"fn".return_type.?;
        \\    var b: Box(T) = undefined;
        \\    b.token = h.write(h.ctx, @ptrCast(&b.result), @ptrCast(&args));
        \\    return b;
        \\}
        \\fn work(_: *Item) error{Busy}!void {}
        \\fn use(h: Handle) u8 {
        \\    var buf = [_]u8{42};
        \\    var item = Item{ .buf = &buf };
        \\    var b = run(h, work, .{&item});
        \\    b.wait() catch return 1;
        \\    return buf[0];
        \\}
        \\export fn start() u8 { return use(.{ .ctx = null, .write = clear }); }
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    inline for (.{ "bytes", "args" }) |view| {
        try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = @intFromPtr(" ++ view ++ ".ptr);" ++ tail, "start"));
        try tests.checkSource(&s, head ++ tail, "start", 42);
    }
}

test "a fresh expanded record checks its scratch and result separately from an earlier address" {
    const head =
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var types: [params.len]type = undefined;
        \\    inline for (params, 0..) |param, i| types[i] = param.?;
        \\    return @Tuple(&types);
        \\}
        \\const Token = opaque {};
        \\fn Box(T: type) type { return struct {
        \\    next: ?*Token, data: T,
        \\    fn take(self: *@This()) T { return self.data; }
        \\}; }
        \\const Queue = struct {
        \\    ctx: ?*anyopaque, run: *const fn (?*anyopaque, []u8) ?*Token,
        \\    fn make(q: Queue, f: anytype, args: Args(@TypeOf(f))) Box(@typeInfo(@TypeOf(f)).@"fn".return_type.?) {
        \\        _ = args;
        \\        const R = @typeInfo(@TypeOf(f)).@"fn".return_type.?;
        \\        var b: Box(R) = undefined;
        \\        b.next = q.run(q.ctx, @ptrCast(&b.data));
        \\        return b;
        \\    }
        \\};
        \\fn bytes() [4]u8 { return @splat(5); }
        \\var saved: usize = 0;
        \\const Item = struct { n: u8 };
        \\fn note(x: *Item) void { saved = @intFromPtr(x); }
        \\export fn start() u8 {
        \\    var y = Item{ .n = 7 };
        \\    note(&y);
        \\    saved = 0;
        \\    const q: Queue = .{ .ctx = &y, .run = run };
        \\    var b = q.make(bytes, .{});
        \\    const arr = b.take();
        \\    return arr[1] + arr[3];
        \\}
        \\fn run(ctx: ?*anyopaque, p: []u8) ?*Token {
        \\    @memset(p, 11);
        \\    p[3] = 31;
    ;
    const safe = head ++ "_ = ctx; return null; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, safe, "start", 42);
    inline for (.{ "_ = ctx; saved = @intFromPtr(p.ptr);", "saved = @intFromPtr(ctx);" }) |leak| {
        try testing.expectError(error.UnsupportedBody, s.begin(head ++ leak ++ "return null; }", "start"));
        try tests.checkSource(&s, safe, "start", 42);
    }
}

test "an erased writer calls a void callback without writing to its result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var count: u8 = 0;
        \\fn work() void { count += 1; }
        \\fn run(f: anytype) u8 {
        \\    const Result = @typeInfo(@TypeOf(f)).@"fn".return_type.?;
        \\    const C = struct {
        \\        fn invoke(out: *anyopaque) void {
        \\            const ptr: *Result = @ptrCast(@alignCast(out));
        \\            ptr.* = f();
        \\        }
        \\    };
        \\    var word: u8 = 41;
        \\    C.invoke(&word);
        \\    return word + count;
        \\}
        \\export fn start() u8 { return run(work); }
    , "start", 42);
}

test "an erased writer stores the reflected void error result" {
    const source =
        \\fn run(f: anytype) u16 {
        \\    const Result = @typeInfo(@TypeOf(f)).@"fn".return_type.?;
        \\    const C = struct {
        \\        fn invoke(out: *anyopaque) void {
        \\            const ptr: *Result = @ptrCast(@alignCast(out));
        \\            ptr.* = f();
        \\        }
        \\    };
        \\    var word: u16 = 65535;
        \\    C.invoke(&word);
        \\    return word;
        \\}
        \\fn ok() !void {}
        \\fn fail() !void { return error.Busy; }
        \\export fn start() u8 {
        \\    if (run(ok) != 0) return 1;
        \\    const code = run(fail);
        \\    return if (code != 0 and code != 65535) 42 else 2;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "a fallible factory result reflects each callback and short circuits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Counter = struct { value: u8 };
        \\fn Box(T: type) type { return struct {
        \\    token: ?*Counter, result: T,
        \\    fn take(b: *@This()) T {
        \\        const n = b.token orelse return b.result;
        \\        n.value += 1;
        \\        b.token = null;
        \\        return b.result;
        \\    }
        \\}; }
        \\const Failure = error{Busy};
        \\fn run(f: anytype, n: *Counter, fail: bool) Failure!Box(@typeInfo(@TypeOf(f)).@"fn".return_type.?) {
        \\    if (fail) return error.Busy;
        \\    return .{ .token = n, .result = f() };
        \\}
        \\fn nothing() void {}
        \\fn answer() u8 { return 40; }
        \\export fn start() u8 {
        \\    var n = Counter{ .value = 0 };
        \\    var a = run(nothing, &n, false) catch return 1;
        \\    a.take();
        \\    a.take();
        \\    var b = run(answer, &n, false) catch return 2;
        \\    if (b.take() != 40) return 3;
        \\    _ = run(answer, &n, true) catch return b.take() + n.value;
        \\    return 4;
        \\}
    , "start", 42);
}

test "factory methods return captured error unions without changing error ranks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { value: u32 };
        \\const Failure = error{Zed, Alpha};
        \\fn Box(T: type) type { return struct {
        \\    result: T,
        \\    fn take(b: *@This()) T { return b.result; }
        \\}; }
        \\fn run(f: anytype, n: u8) Box(@typeInfo(@TypeOf(f)).@"fn".return_type.?) {
        \\    return .{ .result = f(n) };
        \\}
        \\fn number(n: u8) Failure!u32 {
        \\    if (n == 1) return error.Alpha;
        \\    if (n == 2) return error.Zed;
        \\    return 65537;
        \\}
        \\fn item(n: u8) Failure!Item { return .{ .value = try number(n) }; }
        \\export fn start() u8 {
        \\    var a = run(number, 0);
        \\    var b = run(item, 0);
        \\    if ((a.take() catch return 1) != 65537) return 2;
        \\    const x = b.take() catch return 3;
        \\    if (x.value != 65537) return 4;
        \\    var c = run(number, 2);
        \\    if (c.take()) |_| return 5 else |e| if (e != error.Zed) return 6;
        \\    var d = run(item, 1);
        \\    if (d.take()) |_| return 7 else |e| if (e != error.Alpha) return 8;
        \\    var e1 = run(number, 1);
        \\    if (e1.take()) |_| return 9 else |e| if (e != error.Alpha) return 10;
        \\    var e2 = run(item, 2);
        \\    if (e2.take()) |_| return 11 else |e| if (e != error.Zed) return 12;
        \\    return 42;
        \\}
    , "start", 42);
}

test "an erased writer stores captured integer and record error unions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { value: u32 };
        \\fn number() error{A,B}!u64 { return 0x100000001; }
        \\fn item() error{A,B}!Item { return error.B; }
        \\fn Box(T: type) type { return struct {
        \\    result: T,
        \\    fn take(b: *@This()) T {
        \\        const bytes: []u8 = @ptrCast(&b.result);
        \\        if (bytes.len != @sizeOf(T)) unreachable;
        \\        return b.result;
        \\    }
        \\}; }
        \\fn run(f: anytype) Box(@typeInfo(@TypeOf(f)).@"fn".return_type.?) {
        \\    const T = @typeInfo(@TypeOf(f)).@"fn".return_type.?;
        \\    const C = struct {
        \\        fn write(out: *anyopaque) void {
        \\            const ptr: *T = @ptrCast(@alignCast(out));
        \\            ptr.* = f();
        \\        }
        \\    };
        \\    var b: Box(T) = undefined;
        \\    C.write(&b);
        \\    return b;
        \\}
        \\export fn start() u8 {
        \\    var a = run(number);
        \\    if ((a.take() catch return 1) != 0x100000001) return 2;
        \\    var b = run(item);
        \\    if (b.take()) |_| return 3 else |e| if (e != error.B) return 4;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a fallible factory result captures a callback error union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\fn Box(T: type) type { return struct { result: T, tag: u8 }; }
        \\const Failure = error{Busy};
        \\fn run(f: anytype) Failure!Box(@typeInfo(@TypeOf(f)).@"fn".return_type.?) {
        \\    const T = @typeInfo(@TypeOf(f)).@"fn".return_type.?;
        \\    var b: Box(T) = undefined;
        \\    b.tag = @sizeOf(Box(T)) + @sizeOf(T);
        \\    return b;
        \\}
        \\fn work() error{Canceled}!u32 { return 7; }
        \\export fn start() u8 {
        \\    const a = run(work) catch return 1;
        \\    const b = run(@import("other.zig").work) catch return 2;
        \\    return a.tag * 2 + b.tag;
        \\}
        },
        .{ .path = "other.zig", .bytes =
        \\const Item = struct { value: u64 };
        \\pub fn work() error{Canceled}!Item { return error.Canceled; }
        },
    }, "start", 80);
}

test "a computed factory result reflects the callback parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return struct { result: T }; }
        \\fn run(f: anytype) Box(@typeInfo(@TypeOf(f)).@"fn".return_type.?) { return .{ .result = f() }; }
        \\fn answer() u8 { return 42; }
        \\export fn start() u8 { return run(answer).result; }
    , "start", 42);
}

test "a generic result reflects each callback return type directly" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(comptime f: anytype, x: u8) @typeInfo(@TypeOf(f)).@"fn".return_type.? {
        \\    const F = @typeInfo(@TypeOf(f)).@"fn";
        \\    if (@typeInfo(F.param_types[0].?) == .int) return f(x);
        \\    unreachable;
        \\}
        \\fn wide(x: u8) u16 { return 256 + @as(u16, x); }
        \\fn odd(x: u8) bool { return x & 1 != 0; }
        \\export fn start() u8 { return if (run(odd, 3) and run(wide, 7) == 263) 42 else 1; }
    , "start", 42);
}

test "a frozen record preserves a scalar factory field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Cell = @import("lib.zig").Cell;
        \\const Inner = struct { epoch: Cell(u32), const init: Inner = .{ .epoch = .init(42) }; };
        \\const Outer = struct { inner: Inner };
        \\const initial: Outer = .{ .inner = .init };
        \\fn read(o: Outer) u8 { return @intCast(@field(o.inner, "epoch").raw); }
        \\export fn start() u8 { return read(initial); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Cell(comptime T: type) type { return extern struct { raw: T, pub fn init(x: T) @This() { return .{ .raw = x }; } }; }
        },
    }, "start", 42);
}

test "a local record layout ignores method-only integer captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const limit: usize = 1000;
        \\    const Item = struct {
        \\        n: u8,
        \\        fn check(i: usize) bool { return i < limit; }
        \\    };
        \\    var item: Item = .{ .n = 39 };
        \\    item.n += 3;
        \\    return item.n;
        \\}
    , "start", 42);
}

test "a local record initializes an imported factory field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u32 {
        \\    const Item = struct { count: lib.Cell(u32) };
        \\    const item: Item = .{ .count = .init(42) };
        \\    return item.count.raw;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Cell(comptime T: type) type { return extern struct { raw: T, pub fn init(x: T) @This() { return .{ .raw = x }; } }; }
        },
    }, "start", 42);
}

test "a nested extern factory copy preserves a nominal tag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Value = @import("lib.zig").Cell;
        \\const Inner = extern struct { state: Value(State), const State = enum(u32) { idle, busy = 42 }; };
        \\const Outer = struct { inner: Inner };
        \\fn wrap(arg: Inner) Outer { return .{ .inner = arg }; }
        \\export fn start() u8 {
        \\    const o = wrap(.{ .state = .init(.busy) });
        \\    const bytes: [*]const u8 = @ptrCast(&o);
        \\    return if (bytes[0] == 42) @intCast(@intFromEnum(@field(o.inner, "state").raw)) else 0;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Cell(comptime T: type) type { return extern struct { raw: T, pub fn init(x: T) @This() { return .{ .raw = x }; } }; }
        },
    }, "start", 42);
}

test "a factory record is passed by value to an ordinary function" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Pair(comptime T: type) type { return struct { a: T, b: T }; }
        \\fn read(p: Pair(u16)) u16 { return p.a + p.b; }
        \\export fn start() u16 { const p: Pair(u16) = .{ .a = 7, .b = 513 }; return read(p); }
    , "start", 520);
}

test "a factory method computes a slice with a captured element and a nonzero sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Alignment = enum(u8) { four = 4 };
        \\fn Buffer(comptime T: type, comptime alignment: ?Alignment) type {
        \\    return struct {
        \\        fn Slice(comptime end: T) type {
        \\            return if (alignment) |a| ([:end]align(@intFromEnum(a)) T) else [:end]T;
        \\        }
        \\        fn view(data: []T, comptime end: T) Slice(end) {
        \\            return data[0 .. data.len - 1 :end];
        \\        }
        \\    };
        \\}
        \\export fn start() u16 {
        \\    var buf = [_]u16{ 1, 2, 513 };
        \\    const got = Buffer(u16, null).view(&buf, 513);
        \\    return got[got.len];
        \\}
    , "start", 513);
}

test "factory result keeps a file enum alongside a captured slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u8) { a = 4, b = 17 };
        \\fn View(comptime T: type) type { return struct { kind: Kind, items: []const T }; }
        \\fn parse(comptime T: type, data: []const T) View(T) { return .{ .kind = .b, .items = data }; }
        \\export fn start() usize {
        \\    const v = parse(u8, "abc");
        \\    return @as(usize, @intFromEnum(v.kind)) + v.items.len;
        \\}
    , "start", 20);
}

test "a nested parameter copy preserves defaulted factory fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("table.zig");
        \\const Inner = struct { map: lib.Table(u32, u8) = .empty, count: u8 = 7 };
        \\const Outer = struct { value: Inner };
        \\fn check(arg: Inner) u8 {
        \\    var o: Outer = .{ .value = arg };
        \\    o.value.count += 3;
        \\    const bytes: [*]const u8 = @ptrCast(&o);
        \\    return o.value.count + arg.count + bytes[0] + bytes[4];
        \\}
        \\export fn start() u8 { return check(.{}); }
        },
        .{ .path = "table.zig", .bytes =
        \\pub fn Table(comptime T: type, comptime V: type) type {
        \\    return struct { size: T = 19, other: V = 3, pub const empty: @This() = .{}; };
        \\}
        },
    }, "start", 39);
}

test "anytype receives reflected optional record fields with their presence" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Stamp = struct { ns: u8 };
        \\const Pair = struct { a: ?Stamp, b: Stamp };
        \\fn read(x: anytype) u8 {
        \\    if (@typeInfo(@TypeOf(x)) == .optional) return if (x) |v| v.ns else 7;
        \\    return x.ns;
        \\}
        \\fn inspect(x: Pair) u8 {
        \\    var n: u8 = 0;
        \\    inline for (@typeInfo(@TypeOf(x)).@"struct".field_names) |name| n += read(@field(x, name));
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    return inspect(.{ .a = .{ .ns = 19 }, .b = .{ .ns = 11 } }) + inspect(.{ .a = null, .b = .{ .ns = 5 } });
        \\}
    , "start", 42);
}

test "for break preserves both words of a wide element" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Buffer(comptime T: type) type {
        \\    return struct {
        \\        data: [2]T,
        \\        fn first(self: @This()) ?usize {
        \\            var i: usize = 0;
        \\            const word = for (self.data) |v| {
        \\                if (v != 0) break v;
        \\                i += 128;
        \\            } else return null;
        \\            return i + @ctz(word);
        \\        }
        \\    };
        \\}
        \\export fn start() usize {
        \\    var a = Buffer(u128){ .data = @splat(0) };
        \\    if (a.first() != null) return 1;
        \\    a.data[1] = @as(u128, 1) << 70;
        \\    return a.first() orelse 2;
        \\}
    , "start", 198);
}

test "factory method returns a captured wide integer through a sibling alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Words(comptime T: type) type {
        \\    return struct {
        \\        const Word = T;
        \\        fn bit(n: u7) Word { return @as(Word, 1) << n; }
        \\        pub fn high(n: u7) u8 { return @intCast(bit(n) >> 64); }
        \\    };
        \\}
        \\export fn start() u8 { return Words(u128).high(69); }
    , "start", 32);
}

test "factory scalar members follow the type parameter specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Bucket(comptime T: type, comptime n: usize) type {
        \\    return struct {
        \\        items: [2]T,
        \\        pub const capacity: usize = n;
        \\    };
        \\}
        \\fn size(comptime B: type) usize { return @as(usize, B.capacity); }
        \\export fn start() usize { return size(Bucket(u8, 4)) + size(Bucket(u8,
    ;
    try tests.checkSource(&s, source ++ " 11)); }", "start", 15);
    try tests.checkSource(&s, source ++ " 21)); }", "start", 25);
}

test "a qualified factory alias sizes an array across length edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Page(comptime Row: type) type {
        \\    return struct { pub const width = Row.size; };
        \\}
        \\const Catalog = struct { pub const Small = Page(Entry); };
        \\export fn start() usize {
        \\    const bytes: [Catalog.Small.width]u8 = undefined;
        \\    return bytes.len;
        \\}
        \\fn Line(comptime n: usize) type {
        \\    return struct { data: u8, pub const size = n; };
        \\}
        \\const Entry = Line(
    ;
    try tests.checkSource(&s, source ++ "13);", "start", 13);
    try tests.checkSource(&s, source ++ "27);", "start", 27);
}

test "a qualified factory alias calls a static method without a receiver" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Offset(comptime n: u8) type {
        \\    return struct {
        \\        pub fn apply(value: u8) u8 { return value + n; }
        \\    };
        \\}
        \\export fn start() u8 { return Catalog.Small.apply(8); }
        \\const Catalog = struct { pub const Small = Offset(
    ;
    try tests.checkSource(&s, source ++ "5); };", "start", 13);
    try tests.checkSource(&s, source ++ "19); };", "start", 27);
}

test "nested array length follows a captured type's imported member" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Page = @import("page.zig").Page;
        \\export fn start() usize {
        \\    const bytes: [Page.Row.size]u8 = undefined;
        \\    return bytes.len;
        \\}
    };
    const page: Session.Source = .{ .path = "page.zig", .bytes =
        \\pub const Page = Make(@import("format.zig").Format);
        \\fn Make(comptime T: type) type {
        \\    return struct {
        \\        pub const Format = T;
        \\        pub const Row = struct {
        \\            pub const size = 1 + 2 * Format.Cell.width;
        \\        };
        \\    };
        \\}
    };
    const format: Session.Source = .{ .path = "format.zig", .bytes =
        \\pub const Format = struct { pub const Cell = @import("cell.zig").Cell; };
    };
    const prefix =
        \\fn CellType(comptime n: usize) type { return struct { pub const width = n; }; }
        \\
    ;
    var cell: Session.Source = .{ .path = "cell.zig", .bytes = prefix ++ "pub const Cell = CellType(3);" };
    try tests.checkFiles(&s, &.{ root, page, format, cell }, "start", 7);
    cell.bytes = prefix ++ "pub const Cell = CellType(8);";
    try tests.checkFiles(&s, &.{ root, page, format, cell }, "start", 17);
    cell.bytes = "pub const Cell = struct { pub const height = 3; };";
    try testing.expectError(error.MissingMember, s.compileFiles(&.{ root, page, format, cell }, "start"));
}

test "captured nested aliases preserve constants of same-layout specializations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Small = struct { pub const Item = @import("rows.zig").A; };
        \\const Large = struct { pub const Item = @import("rows.zig").B; };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Plan = T;
        \\        pub const size = Plan.Item.width;
        \\    };
        \\}
        \\const Left = Box(Small);
        \\const Right = Box(Large);
        \\export fn start() u8 {
        \\    const a: [Left.size]u8 = "abc".*;
        \\    const b: [Right.size]u8 = "abcde".*;
        \\    return a.len + b.len;
        \\}
    };
    const rows =
        \\fn Row(comptime n: usize) type {
        \\    return struct { x: u8, pub const width = n; };
        \\}
        \\
    ;
    var lib: Session.Source = .{ .path = "rows.zig", .bytes = rows ++ "pub const A = Row(3); pub const B = Row(5);" };
    testing.allocator.free(try s.compileFiles(&.{ root, lib }, "start"));
    lib.bytes = rows ++ "pub const A = Row(5); pub const B = Row(3);";
    try testing.expectError(error.ArrayLengthMismatch, s.compileFiles(&.{ root, lib }, "start"));
}

test "a factory reads nested constants in the type argument's namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Row = struct { pub const size = 90; };
        \\const size = 80;
        \\fn Make(comptime Container: type) type {
        \\    const n = Container.Row.size;
        \\    return struct { pub const width = n; };
        \\}
        \\export fn start() usize { return Make(A).width; }
        \\const A = struct {
    ;
    try tests.checkSource(&s, source ++ "pub const Row = struct { pub const size = 13; }; };", "start", 13);
    try tests.checkSource(&s, source ++ "pub const Row = Item; }; const Item = struct { pub const size: usize = 27; };", "start", 27);
    try testing.expectError(error.MissingMember, s.compile(source ++ "};", "start"));
    try testing.expectError(error.MissingMember, s.compile(source ++ "pub const Row = struct {}; };", "start"));
    try testing.expectError(error.ExpectedNamespace, s.compile(source ++ "pub const Row = 4; };", "start"));
}

test "a re-exported factory keeps its options in a comptime argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib =
        \\const Options = struct { width: comptime_int };
        \\fn Cell(comptime opts: Options) type {
        \\    return struct { pub const width = opts.width; };
        \\}
        \\pub const Box = struct { pub const Row = Item; };
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\fn read(comptime n: usize) usize { return n; }
        \\fn Make(comptime T: type) type {
        \\    return struct {
        \\        fn size() usize { return read(T.Row.width); }
        \\    };
        \\}
        \\export fn start() usize { return Make(@import("lib.zig").Box).size(); }
        },
        .{ .path = "lib.zig", .bytes = lib ++ "pub const Item = Cell(.{ .width = 42 });" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = lib ++ "pub const Item = Cell(.{ .width = 17 });";
    try tests.checkFiles(&s, &files, "start", 17);
}

test "a factory checks visibility at each selector of an imported type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\fn Make(comptime Container: type) type {
        \\    const n = Container.Row.size;
        \\    return struct { pub const width = n; };
        \\}
        \\export fn start() usize { return Make(@import("lib.zig").A).width; }
        },
        .{ .path = "lib.zig", .bytes = "pub const A = struct { pub const Row = Item; }; const Item = struct { pub const size: usize = 13; };" },
    };
    try tests.checkFiles(&s, &files, "start", 13);
    files[1].bytes = "pub const A = struct { const Row = struct { pub const size = 13; }; };";
    try testing.expectError(error.PrivateFunction, s.compileFiles(&files, "start"));
    files[1].bytes = "pub const A = struct { pub const Row = struct { const size = 13; }; };";
    try testing.expectError(error.PrivateFunction, s.compileFiles(&files, "start"));
}

test "factory constant blocks infer the record from a mutable local across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Box(comptime Writer: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        data: [2]u8,
        \\        pub const initial = init: {
        \\            var b: Self = undefined;
        \\            Writer.fill(&b.data);
        \\            break :init b;
        \\        };
        \\    };
        \\}
        \\const B = Box(Ops);
        \\export fn start() u8 {
        \\    const b = B.initial;
        \\    return b.data[0] + b.data[1];
        \\}
        \\const Ops = struct {
        \\    fn fill(out: *[2]u8) void {
        \\        out[0] = 3;
        \\        out[1] =
    ;
    try tests.checkSource(&s, source ++ " 39; } };", "start", 42);
    try tests.checkSource(&s, source ++ " 16; } };", "start", 19);
}

test "factory methods copy a qualified record constant field into an inferred array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Box(comptime Writer: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        data: [2]u8,
        \\        const offset: Self = Self{ .data = @splat(5) };
        \\        pub const initial = init: {
        \\            var b: Self = undefined;
        \\            Writer.fill(&b.data);
        \\            break :init b;
        \\        };
        \\        pub fn read() u8 {
        \\            var copy = Self.initial.
    ;
    const suffix =
        \\;
        \\            var delta = Self.offset.data;
        \\            delta[1] = 0;
        \\            copy[0] += delta[0] + delta[1];
        \\            return copy[0] + copy[1] + initial.data[0];
        \\        }
        \\    };
        \\}
        \\const B = Box(Ops);
        \\export fn start() u8 { return B.read(); }
        \\const Ops = struct {
        \\    fn fill(out: *[2]u8) void { out[0] = 3; out[1] =
    ;
    try tests.checkSource(&s, prefix ++ "data" ++ suffix ++ " 31; } };", "start", 42);
    try testing.expectError(error.MissingMember, s.compile(prefix ++ "absent" ++ suffix ++ " 31; } };", "start"));
    try tests.checkSource(&s, prefix ++ "data" ++ suffix ++ " 8; } };", "start", 19);
}

test "factory methods return sibling record blocks with inferred and declared types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Box(comptime Writer: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        data: [2]u8,
        \\        pub fn read() Self { return initial; }
        \\        pub fn last() u8 { return initial.data[1]; }
        \\        const initial
    ;
    const suffix =
        \\ = init: {
        \\            var b: Self = undefined;
        \\            Writer.fill(&b.data);
        \\            break :init b;
        \\        };
        \\    };
        \\}
        \\const Ops = struct {
        \\    fn fill(out: *[2]u8) void { out[0] = 7; out[1] = 35; }
        \\};
        \\const B = Box(Ops);
        \\export fn start() u8 {
        \\    const b = B.read();
        \\    return b.data[0] + B.last();
        \\}
    ;
    try tests.checkSource(&s, prefix ++ suffix, "start", 42);
    try tests.checkSource(&s, prefix ++ ": Self" ++ suffix, "start", 42);
}

test "factory constant blocks mutate local arrays before returning a record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Words(comptime T: type, comptime bits: usize) type {
        \\    return extern struct {
        \\        const Self = @This();
        \\        const Mask = T;
        \\        const width = @bitSizeOf(Mask);
        \\        const count = (bits + width - 1) / width;
        \\        const padding = width * count - bits;
        \\        const last = ~@as(Mask, 0) >> padding;
        \\        items: [count]Mask,
        \\        pub const filled: Self = make: {
        \\            var a: [count]Mask = @splat(~@as(Mask, 0));
        \\            if (count > 0) a[count - 1] = last;
        \\            break :make .{ .items = a };
        \\        };
        \\    };
        \\}
        \\fn read(comptime W: type) u8 {
        \\    var w = W.filled;
        \\    _ = &w;
        \\    return
    ;
    const start = "; } export fn start() u8 { return read(Words(";
    try tests.checkSource(&s, source ++ " w.items[1]" ++ start ++ "u8, 11)); }", "start", 7);
    try tests.checkSource(&s, source ++ " w.items[1]" ++ start ++ "u8, 13)); }", "start", 31);
    try tests.checkSource(&s, source ++ " w.items[0]" ++ start ++ "u8, 11)); }", "start", 255);
    try tests.checkSource(&s, source ++ " w.items.len" ++ start ++ "u8, 0)); }", "start", 0);
    try tests.checkSource(&s, source ++ " @intCast(w.items[1] >> 64)" ++ start ++ "u128, 197)); }", "start", 31);
}

test "a type parameter reads a factory record literal with array fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Words(comptime T: type, comptime n: usize) type {
        \\    return extern struct {
        \\        const Self = @This();
        \\        items: [n]T,
        \\        pub const filled: Self = .{ .items = @splat(
    ;
    const read =
        \\) };
        \\    };
        \\}
        \\fn read(comptime W: type) u8 {
        \\    var w = W.filled;
        \\    _ = &w;
        \\    return
    ;
    const start = "; } export fn start() u8 { return read(Words(";
    try tests.checkSource(&s, source ++ "7" ++ read ++ " w.items[1]" ++ start ++ "u8, 2)); }", "start", 7);
    try tests.checkSource(&s, source ++ "0x2a_00000000_00000007" ++ read ++ " @intCast(w.items[1] >> 64)" ++ start ++ "u128, 2)); }", "start", 42);
    try tests.checkSource(&s, source ++ "0" ++ read ++ " w.items.len" ++ start ++ "u128, 0)); }", "start", 0);
}

test "comptime method returns a named bare function across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Mode = enum {
        \\    a, b,
        \\    const Op = fn (u8) u8;
        \\    fn get(comptime mode: Mode) Op {
        \\        return switch (mode) { .a => inc, .b => dec };
        \\    }
        \\};
        \\fn inc(n: u8) u8 { return n + 1; }
        \\fn dec(n: u8) u8 { return n - 1; }
        \\fn apply(f: *const Mode.Op, n: u8) u8 { return f(n); }
        \\export fn start() u8 { const choice = Mode.
    ;
    const tail = "; return apply(choice.get(), 10); }";
    try tests.checkSource(&s, source ++ "a" ++ tail, "start", 11);
    try tests.checkSource(&s, source ++ "b" ++ tail, "start", 9);
}

test "method result follows a sibling factory's type member across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Outer(comptime T: type, comptime n: u8) type {
        \\    return struct {
        \\        child: Child,
        \\        const Child = Inner(T, n);
        \\        const Size = Child.Size;
        \\        fn count(self: @This()) Size { return self.child.count(); }
        \\    };
        \\}
        \\export fn answer() u8 {
        \\    const outer: Outer(u8, 9) = .{ .child = .{ .x = 33 } };
        \\    return outer.count();
        \\}
        \\fn Inner(comptime T: type, comptime n: u8) type {
        \\    return struct {
        \\        x: T,
    ;
    try tests.checkSource(&s, source ++ "const Size = T; fn count(self: @This()) Size { return self.x + n; } }; }", "answer", 42);
    try tests.checkSource(&s, source ++ "const Size = u8; fn count(self: @This()) Size { return self.x - n; } }; }", "answer", 24);
}

test "method result dispatch follows the returned factory across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Outer(comptime T: type) type {
        \\    return struct {
        \\        x: T,
        \\        fn move(self: @This()) Inner(T) { return .{ .x = self.x }; }
        \\        fn add(self: @This(), n: T) T {
        \\            const inner = self.move();
        \\            return inner.add(n, 2);
        \\        }
        \\    };
        \\}
        \\export fn answer() u8 {
        \\    const outer: Outer(u8) = .{ .x = 33 };
        \\    return outer.add(7);
        \\}
        \\fn Inner(comptime T: type) type {
        \\    return struct {
        \\        x: T,
        \\        fn add(self: @This(), a: T, b: T) T {
    ;
    try tests.checkSource(&s, source ++ "return self.x + a + b; } }; }", "answer", 42);
    try tests.checkSource(&s, source ++ "return self.x + a - b; } }; }", "answer", 38);
}

test "runtime argument identifies the comptime parameter after anytype" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.requestLibrary("root.zig");
    try testing.expectError(error.RuntimeArgument, s.supply(
        \\fn take(_: anytype, comptime _: u8) void {}
        \\export fn start(x: u8) void {
        \\    take(1, x);
        \\}
    ));
    var buf: [512]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buf);
    try s.diagnostic.?.write(&writer);
    try testing.expectEqualStrings(
        \\root.zig:3:13: error: unable to resolve comptime value
        \\root.zig:3:13: note: argument to comptime parameter must be comptime-known
        \\root.zig:1:21: note: parameter declared comptime here
        \\
    , writer.buffered());
}

test "anytype forwards generated types through a common type parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime n: u16) type {
        \\    return packed struct(Mask) { const Mask = @Int(.unsigned, n); bits: Mask };
        \\}
        \\fn Alias(comptime n: usize) type { return Box(n); }
        \\inline fn same(a: anytype, b: anytype) bool {
        \\    const T = @TypeOf(a, b);
        \\    return equal(T, a, b);
        \\}
        \\fn equal(comptime T: type, a: T, b: T) bool { return a == b; }
        \\export fn start() u8 {
        \\    if (!same(Box(0), Alias(0))) return 1;
        \\    if (same(Box(0), Alias(5))) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "anytype pointee type compares with a nested imported enum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Api = @import("api.zig");
        \\fn set(out: anytype) void {
        \\    if (@TypeOf(out.*) == Api.Node.Index) {
        \\        out.* = .root;
        \\        return;
        \\    }
        \\    out.n = 42;
        \\}
        \\export fn start() u8 {
        \\    var item = struct { n: u8 }{ .n = 1 };
        \\    set(&item);
        \\    return item.n;
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub const Node = struct { pub const Index = enum(u32) { root, _ }; };" },
    }, "start", 42);
}

test "anytype pointers distinguish imported file structs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const A = @import("a.zig");
        \\const B = @import("b.zig");
        \\fn read(p: anytype) u8 {
        \\    if (@TypeOf(p.*) == A) return p.n;
        \\    return p.n + p.pad;
        \\}
        \\fn size(comptime T: type) usize { return @sizeOf(T); }
        \\export fn start() u8 {
        \\    if (size(A) != 1 or size(B) != 2) return 1;
        \\    var a = A{ .n = 11 };
        \\    var b = B{ .pad = 3, .n = 28 };
        \\    return read(&a) + read(&b);
        \\}
        },
        .{ .path = "a.zig", .bytes = "n: u8," },
        .{ .path = "b.zig", .bytes = "pad: u8, n: u8," },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "comptime slice of anonymous tagged unions keeps each payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn read(comptime xs: []const union(enum) { n: u8, text: []const u8 }) u8 {
        \\    return xs[0].n + xs[1].text[xs.len - 1];
        \\}
    ;
    try tests.checkSource(&s, source ++
        \\export fn start() u8 { return read(&.{ .{ .n = 7 }, .{ .text = "ab" } }); }
    , "start", 105);
    try tests.checkSource(&s, source ++
        \\const S = struct { pad: u64 = 8, a: [3]u8 = .{ 3, 35, 9 } };
        \\export fn start() u8 {
        \\    const s: S = .{};
        \\    return read(&.{ .{ .n = 7 }, .{ .text = &s.a } });
        \\}
    , "start", 42);
    try tests.checkSource(&s, source ++
        \\const S = struct { pad: u64 = 8, b: bool = true, v: @Vector(3, u8) = .{ 22, 44, 99 } };
        \\export fn start() u8 {
        \\    const s: S = .{};
        \\    return read(&.{ .{ .n = @intFromBool(s.b) }, .{ .text = &@as([3]u8, s.v) } });
        \\}
    , "start", 45);
    try testing.expectError(error.RuntimeArgument, s.compile(source ++
        \\const S = struct { b: bool, v: @Vector(3, u8) = .{ 22, 44, 99 } };
        \\fn run(b: bool) u8 {
        \\    const s: S = .{ .b = b };
        \\    return read(&.{ .{ .n = @intFromBool(s.b) }, .{ .text = "ab" } });
        \\}
        \\export fn start() u8 { return run(true); }
    , "start"));
    try testing.expectError(error.UnsupportedUnionType, s.compile(source ++
        \\fn run(v: @Vector(3, u8)) u8 {
        \\    return read(&.{ .{ .n = 7 }, .{ .text = &@as([3]u8, v) } });
        \\}
        \\export fn start() u8 { return run(.{ 22, 44, 99 }); }
    , "start"));
    try testing.expectError(error.UnsupportedUnionType, s.compile(source ++
        \\const S = struct { a: [3]u8 = .{ 3, 35, 9 } };
        \\export fn start() u8 {
        \\    var s: S = .{};
        \\    s.a[1] = 5;
        \\    return read(&.{ .{ .n = 7 }, .{ .text = &s.a } });
        \\}
    , "start"));
    try testing.expectError(error.RuntimeArgument, s.compile(source ++
        \\fn run(x: u8) u8 { return read(&.{ .{ .n = x }, .{ .text = "ab" } }); }
        \\export fn start() u8 { return run(7); }
    , "start"));
}

test "an anytype parameter preserves a forwarded enum type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn decode(T: anytype, x: u8) T { return @fromBackingInt(x); }
        \\fn wrap(T: type, x: u8) T { return decode(T, x); }
        \\export fn start() u8 { return @backingInt(wrap(enum(u8) { a, b }, 1)); }
    , "start", 1);
}

test "a selected block inherits the return type for a bit cast" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn bits(T: type, x: u8) T {
        \\    return switch (@typeInfo(T)) {
        \\        .int => blk: {
        \\            const y = x + 1;
        \\            break :blk @bitCast(y);
        \\        },
        \\        else => 0,
        \\    };
        \\}
        \\export fn start() u8 { return @intFromBool(bits(i8, 254) == -1); }
    , "start", 1);
}

test "array results evaluate fallible dimensions in each specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn size(n: u8) !usize { if (n == 0) return error.Empty; return n + 1; }
        \\fn make(comptime n: u8) [size(n) catch |err| @compileError(@errorName(err))]u8 { return @splat(7); }
        \\export fn start() usize { const a = make(
    ;
    const suffix = "); const b = make(4); return a[2] + b[4] + a.len + 5*b.len; }";
    try tests.checkSource(&s, prefix ++ "2" ++ suffix, "start", 42);
    try testing.expectError(error.ComptimeError, s.begin(prefix ++ "0" ++ suffix, "start"));
    try testing.expectEqualStrings("Empty", s.diagnostic.?.reason.lowering);
}

test "a direct result call and a caught local call agree on the array length" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(n: u8) usize { return n + 1; }
        \\fn checked(n: u8) !usize { if (n == 0) return error.Empty; return n + 1; }
        \\fn make(comptime n: u8) [size(n)]u8 {
        \\    const a: [checked(n) catch unreachable]u8 = @splat(21);
        \\    return a;
        \\}
        \\export fn start() u8 { const a = make(2); return a[0] + a[2]; }
    , "start", 42);
}

test "a computed array pointer checks length and preserves the sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn size(text: []const u8) !usize { if (text.len == 0) return error.Empty; return text.len; }
        \\fn make(comptime text: []const u8) *const [size(text) catch |err| @compileError(err):0]u8 { return "AB"; }
        \\export fn start() u8 { const a = make(
    ;
    const suffix = "); return a[0] + a[2]; }";
    try tests.checkSource(&s, prefix ++ "\"xy\"" ++ suffix, "start", 65);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "\"xyz\"" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "\"\"" ++ suffix, "start"));
}

test "a comptime block forwards the same captured enum twice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum(u8) { a = 3, b = 7 };
        \\fn pick(comptime m: Mode) u8 { return @intFromEnum(m); }
        \\fn twice(comptime m: Mode) u8 {
        \\    return comptime blk: {
        \\        const first = pick(m);
        \\        break :blk first + pick(m);
        \\    };
        \\}
        \\export fn start() u8 { return twice(.a) + twice(.b); }
    , "start", 20);
}

test "a computed array pointer borrows the frozen copy from a comptime block" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn size(text: []const u8) !usize { if (text.len == 0) return error.Empty; return text.len; }
        \\fn make(comptime text: []const u8) *const [size(text) catch |err| @compileError(err):0]u16 {
        \\    return comptime blk: {
        \\        const n = size(text) catch |err| @compileError(err);
        \\        var a: [n:0]u16 = @splat(2);
        \\        a[1] = 0x1234;
    ;
    const suffix =
        \\    };
        \\}
        \\export fn start() u16 { const p = make("ab"); return p[0] + p[1] + p[2]; }
    ;
    try tests.checkSource(&s, prefix ++ "const final = a; a[1] = 1; break :blk &final;" ++ suffix, "start", 0x1236);
    try testing.expectError(error.UnsupportedExpression, s.begin(prefix ++ "break :blk &a;" ++ suffix, "start"));
}

test "a generic record initializer coerces only the selected arm to the local type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = extern struct { x: u8, y: u8 };
        \\const B = struct { x: u8, y: u8 };
        \\fn seed() A { return .{ .x = 1, .y = 30 }; }
        \\fn make(comptime T: type) T {
        \\    switch (@typeInfo(T)) {
        \\        .@"struct" => |info| {
        \\            var v: T = if (info.layout == .@"extern") seed() else undefined;
        \\            v.x = 6;
        \\            if (info.layout != .@"extern") v.y = 0;
        \\            return v;
        \\        },
        \\        else => unreachable,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const a = make(A);
        \\    const b = make(B);
        \\    return a.x + a.y + b.x + b.y;
        \\}
    , "start", 42);
}

test "a comptime callback takes a record pointer and returns a fallible enum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u32) { ok = 42 };
        \\const Error = error{Bad} || error{OutOfMemory};
        \\const P = struct {
        \\    n: u32,
        \\    fn get(p: *P) Error!Index {
        \\        if (p.n == 0) return error.Bad;
        \\        return .ok;
        \\    }
        \\    fn read(p: *P, comptime f: fn (*P) Error!Index) !Index {
        \\        return try f(p);
        \\    }
        \\    fn run(p: *P) !Index { return try p.read(get); }
        \\};
        \\export fn start() u32 {
        \\    var p = P{ .n = 1 };
        \\    return @backingInt(p.run() catch return 1);
        \\}
    , "start", 42);
}

test "a comptime callback checks a qualified error set" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Sink = struct { pub const Error = error{Full,Closed}; };
        \\fn run(comptime write: fn () Sink.Error!void) u8 {
        \\    write() catch return 42;
        \\    return 1;
        \\}
        \\export fn start() u8 { return run(send); }
    ;
    try tests.checkSource(&s, prefix ++ "fn send() error{Full}!void { return error.Full; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "fn send() error{Other}!void { return error.Other; }", "start"));
}

test "an array pointer result uses the enclosing factory's element type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Buffer(comptime T: type) type {
        \\    return struct {
        \\        pub fn first(items: []T, comptime n: usize) *[n]T { return items[0..n]; }
        \\    };
        \\}
        \\export fn start() usize {
        \\    var items = [_]u16{ 1, 2, 3 };
        \\    const pair = Buffer(u16).first(&items, 2);
        \\    pair[1] = 500;
        \\    return items[1] + pair.len;
        \\}
    , "start", 502);
}

test "a generic parameter points to a specialized factory record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { other };
        \\fn Box(comptime T: type) type { return Make(T, null); }
        \\fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct { n: T, const choice = mode; };
        \\}
        \\fn put(b: *Box(u8), comptime n: u8) void { b.n = n; }
        \\export fn start() u8 {
        \\    var b: Box(u8) = .{ .n = 1 };
        \\    put(&b, 42);
        \\    return b.n;
        \\}
    , "start", 42);
}

test "factory aliases supply the namespace for declaration literals and initializer calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Cell(comptime T: type, comptime Context: type, comptime op: fn (Context, T) T) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Change = struct { amount: T };
        \\        n: T,
        \\        ctx: Context,
        \\        const seed: Self = .{ .n = 17, .ctx = undefined };
        \\        fn init(n: T) Self { return .{ .n = n, .ctx = undefined }; }
        \\        fn apply(self: *Self, change: Change) void { self.n = op(self.ctx, self.n) + change.amount; }
        \\        fn step(self: *Self) void { self.apply(.{ .amount = 3 }); }
        \\    };
        \\}
        \\fn twice(_: void, n: u32) u32 { return n * 2; }
        \\const C = Cell(u32, void, twice);
        \\export fn start() u32 {
        \\    var a: C = .seed;
        \\    var b: C = .init(5);
        \\    a.step();
        \\    b.step();
        \\    return a.n + b.n;
        \\}
    , "start", 50);
}

test "nested factory alias calls its specialized field constructor" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Counter(comptime T: type, comptime step: T) type {
        \\    return struct {
        \\        value: T,
        \\        fn init(n: T) @This() { return .{ .value = n + step }; }
        \\    };
        \\}
        \\fn Box(comptime T: type, comptime step: T) type {
        \\    return struct {
        \\        const Item = Counter(T, step);
        \\        item: Item,
        \\        fn init(n: T) @This() { return .{ .item = Item.init(n) }; }
        \\    };
        \\}
        \\const A = Box(u8, 3);
        \\const B = Box(u8, 9);
        \\export fn start() u8 {
        \\    const a = A.init(10);
        \\    const b = B.init(7);
        \\    return 2 * a.item.value + b.item.value;
        \\}
    , "start", 42);
}

test "a forwarded factory alias binds its static constructor without a receiver" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { other };
        \\fn List(comptime T: type) type { return Inner(T, null); }
        \\fn Inner(comptime T: type, comptime mode: ?Mode) type {
        \\    if (mode) |_| @compileError("bad");
        \\    return struct {
        \\        const Self = @This();
        \\        n: T,
        \\        fn init(n: T) Self { return .{ .n = n }; }
        \\    };
        \\}
        \\const A = List(u8);
        \\export fn start() u8 { const a = A.init(37); return a.n; }
    , "start", 37);
}

test "factory slice alias selects the optional enum alignment for fields and results" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const A = enum(u6) {
        \\    four = 2,
        \\    fn bytes(a: A) usize { return @as(usize, 1) << @intFromEnum(a); }
        \\};
        \\fn F(comptime T: type, comptime alignment: ?A) type {
        \\    return struct {
        \\        const Slice = if (alignment) |a| ([]align(a.bytes()) T) else []T;
        \\        items: Slice,
        \\        fn init() @This() { return .{ .items = &[_]T{} }; }
        \\        fn get(self: *@This()) Slice { return self.items; }
        \\    };
        \\}
        \\export fn start() u8 {
    ;
    const init = " = .{ 3, 42 }; var f = F(u8, ";
    const get = ").init(); f.items = &b; const x: []";
    const end = "u8 = f.get(); return x[1]; }";
    const aligned = init ++ ".four" ++ get ++ "align(4) " ++ end;
    const plain = init ++ "null" ++ get ++ end;
    try tests.checkSource(&s, head ++ "var b: [2]u8 align(4)" ++ aligned, "start", 42);
    try tests.checkSource(&s, head ++ "var b: [2]u8" ++ plain, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "var b: [2]u8 align(1)" ++ aligned, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "const b: [2]u8 align(4)" ++ aligned, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "const b: [2]u8" ++ plain, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "var b: [2]u8 align(4)" ++ init ++ "null" ++ get ++ "align(4) " ++ end, "start"));
}

test "a forwarded slice exposes its union element outside the factory" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var words: [4]usize = .{ 0, 17, 0, 0 };
        \\const Mode = enum { other };
        \\fn List(comptime T: type) type { return Inner(T, null); }
        \\fn Inner(comptime T: type, comptime mode: ?Mode) type {
        \\    if (mode) |_| @compileError("bad");
        \\    return struct {
        \\        const Self = @This();
        \\        items: Slice,
        \\        count: usize,
        \\        pub const Slice = if (mode) |_| []align(8) T else []T;
        \\        fn init() Self { return Self{ .items = &.{}, .count = 42 }; }
        \\        fn put(self: *Self, item: T) void {
        \\            const bytes: []u8 = @ptrCast(&words);
        \\            const items: []T = @ptrCast(@alignCast(bytes));
        \\            self.items.ptr = items.ptr;
        \\            self.items.len = 1;
        \\            self.items[0] = item;
        \\        }
        \\        fn pop(self: *Self) ?T {
        \\            if (self.items.len == 0) return null;
        \\            const item = self.items[self.items.len - 1];
        \\            self.items[self.items.len - 1] = undefined;
        \\            self.items.len -= 1;
        \\            return item;
        \\        }
        \\    };
        \\}
        \\const Value = union(enum) { none, array:
    ;
    const aliases =
        \\, object: u8 };
        \\const ns = @This();
        \\const A = ns.List(Value);
    ;
    const tail = aliases ++
        \\export fn start() u8 {
        \\    const a = A.init();
        \\    return @intFromBool(a.items.len == 0 or a.items[a.items.len - 1] == .array);
        \\}
    ;
    try tests.checkSource(&s, head ++ "u32" ++ tail, "start", 1);
    try tests.checkSource(&s, head ++ "A" ++ tail, "start", 1);

    const init = head ++ "A" ++ aliases ++
        \\const B = ns.List(u8);
        \\export fn start() u8 {
        \\    const v = Value{ .array =
    ;
    const check = ".init() }; return @intFromBool(v == .array); }";
    try tests.checkSource(&s, init ++ "A" ++ check, "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin(init ++ "B" ++ check, "start"));

    try tests.checkSource(&s, head ++ "A" ++ aliases ++
        \\fn bump(a: *A, n: anytype) void { a.count += n; }
        \\export fn start() usize {
        \\    var a = A.init();
        \\    bump(&a, @as(usize, 5));
        \\    return a.count;
        \\}
    , "start", 47);

    try tests.checkSource(&s, head ++ "A" ++ aliases ++
        \\export fn start() u8 {
        \\    var a = A.init();
        \\    a.put(Value{ .array = A.init() });
        \\    const bytes: []u8 = @ptrCast(&words);
        \\    return @intFromBool(words[1] == 0 and words[2] == 42 and bytes[24] == 1);
        \\}
    , "start", 1);
    try tests.checkSource(&s, head ++ "A" ++ aliases ++
        \\export fn start() u8 {
        \\    var a = A.init();
        \\    a.put(Value{ .array = A.init() });
        \\    const v = a.pop() orelse return 2;
        \\    if (a.pop() != null) return 3;
        \\    return @intFromBool(v == .array);
        \\}
    , "start", 1);
    const forward = head ++ "A" ++ aliases ++
        \\fn pass(n: anytype, v: Value) !?Value {
        \\    if (n == 0) return null;
        \\    return v;
        \\}
    ;
    try tests.checkSource(&s, forward ++
        \\fn run() !u8 {
        \\    var a = A.init();
        \\    a.put(Value{ .array = A.init() });
        \\    const v = try pass(@as(u8, 1), a.pop().?) orelse return 2;
        \\    return @intFromBool(v == .array);
        \\}
        \\export fn start() u8 { return run() catch 3; }
    , "start", 1);
    const escape = forward ++
        \\fn escape() !Value {
        \\    var a = A.init();
        \\    a.put(Value{ .array = A.init() });
        \\    const v = try pass(@as(u8, 1), a.pop().?) orelse return error.Empty;
        \\    return v;
        \\}
        \\export fn start() u8 { const v = escape() catch return 3; return @intFromBool(v == .array); }
    ;
    try tests.checkSource(&s, escape, "start", 1);
    const publish = try std.mem.replaceOwned(u8, testing.allocator, escape ++ "\x00", "return item;", "words[0] = @intFromPtr(self); return item;");
    defer testing.allocator.free(publish);
    try testing.expectError(error.UnsupportedBody, s.begin(publish[0 .. publish.len - 1 :0], "start"));
    try tests.checkSource(&s, escape, "start", 1);
    try tests.checkSource(&s, head ++ "A, text: []const u8" ++ aliases ++
        \\fn change(v: Value) u8 {
        \\    var copy = v;
        \\    copy = Value{ .object = 12 };
        \\    return @intFromBool(v == .array and copy == .object);
        \\}
        \\export fn start() u8 {
        \\    var a = A.init();
        \\    a.put(Value{ .array = A.init() });
        \\    return change(a.pop().?);
        \\}
    , "start", 1);
    try tests.checkSource(&s, head ++ "A, text: []const u8" ++ aliases ++
        \\fn change(a: *A, n: anytype) void {
        \\    switch (a.items[n]) {
        \\        .array => |*x| x.count += 5,
        \\        else => {},
        \\    }
        \\}
        \\export fn start() usize {
        \\    var a = A.init();
        \\    a.put(Value{ .array = A.init() });
        \\    change(&a, @as(usize, 0));
        \\    return words[2];
        \\}
    , "start", 47);
    try tests.checkSource(&s, head ++ "A, text: []const u8" ++ aliases ++
        \\export fn start() u8 {
        \\    var a = A.init();
        \\    a.put(Value{ .array = A.init() });
        \\    var value = a.pop().?;
        \\    a.put(value);
        \\    value = Value{ .object = 12 };
        \\    return @intFromBool(words[2] == 42 and a.pop().? == .array);
        \\}
    , "start", 1);
}

test "a generic method takes a writable slice of its captured enum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u8) { a = 5, b = 42 };
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        pub fn put(i: anytype, values: []T) void { values[i] = .b; }
        \\    };
        \\}
        \\inline fn read() u8 {
        \\    comptime {
        \\        var values: [2]E = undefined;
        \\        Table(E).put(@as(usize, 1), &values);
        \\        return @backingInt(values[1]);
        \\    }
        \\}
        \\export fn start() u8 { return read(); }
    , "start", 42);
}

test "fallible generic returns a pointer to a named record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Cell = struct { n: u8 };
        \\fn add(p: *Cell, T: type) !*Cell {
        \\    if (p.n == 0) return error.Empty;
        \\    p.n += @sizeOf(T);
        \\    return p;
        \\}
        \\export fn start() u8 {
        \\    var cell = Cell{ .n = 39 };
        \\    const p = add(&cell, u16) catch return 0;
        \\    p.n += 1;
        \\    return cell.n;
        \\}
    , "start", 42);
}

test "fallible generic single pointers preserve errors and borrows" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const E = error{Full};
        \\fn get(comptime T: type, p: *T, fail: bool) E!*T {
        \\    if (fail) return error.Full;
        \\    return p;
        \\}
    ;
    try tests.checkSource(&s, head ++
        \\fn run(p: *u8) !u8 {
        \\    const q = try get(u8, p, false);
        \\    q.* = 42;
        \\    _ = get(u8, p, true) catch |err| {
        \\        if (err == error.Full) return p.*;
        \\        return 1;
        \\    };
        \\    return 2;
        \\}
        \\export fn start() u8 { var x: u8 = 0; return run(&x) catch 3; }
    , "start", 42);
    try tests.checkSource(&s, head ++
        \\export fn start() usize {
        \\    var a = [_]u32{ 1, 2, 3 };
        \\    const q = get([3]u32, &a, false) catch return 0;
        \\    q[2] = 39;
        \\    _ = get([3]u32, &a, true) catch return a[2] + q.len;
        \\    return 1;
        \\}
    , "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++
        \\fn leak() E!*u8 { var x: u8 = 0; return get(u8, &x, false); }
        \\export fn start() u8 { return (leak() catch return 1).*; }
    , "start"));
    try tests.checkSource(&s, head ++
        \\fn borrow(comptime T: type, p: *T) !*const T { return try get(T, p, false); }
        \\export fn start() u16 { var x: u16 = 513; return (borrow(u16, &x) catch return 1).*; }
    , "start", 513);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn overstate(comptime T: type, p: *T) error{Bad}!*align(8) T { return p; }
        \\export fn start() u8 { var x: u8 = 0; return (overstate(u8, &x) catch return 1).*; }
    , "start"));
}

test "fallible generic nested array pointers keep row stride and both bounds" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var data: [3][5]u16 = undefined;
        \\fn get(comptime T: type) error{Bad}!*align(@alignOf(T)) T {
        \\    if (@sizeOf(T) != 30 or @alignOf(T) != 2) return error.Bad;
        \\    return &data;
        \\}
        \\export fn start() u16 {
        \\    const p = get([3][5]u16) catch return 1;
        \\    if (p.len != 3 or p[1].len != 5) return 2;
        \\    p[0] = @splat(2);
        \\    p[1] = @splat(3);
        \\    for (&p[0], p[1]) |*a, b| a.* += b;
        \\    if (data[0][4] != 5) return 3;
        \\    p[1][4] = 333;
        \\    p[2][0] = 111;
    ;
    try tests.checkSource(&s, head ++ "return data[1][4] - data[2][0]; }", "start", 222);
    try testing.expectError(error.IndexOutOfBounds, s.begin(head ++ "return p[3][0]; }", "start"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(head ++ "return p[0][5]; }", "start"));
}

test "generic nested array casts require enough aligned bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn put(comptime T: type, bytes: anytype) void {
        \\    const p: *align(@alignOf(T)) T = @ptrCast(bytes);
        \\    p[2][4] = 513;
        \\}
        \\export fn start() u8 {
        \\    var bytes:
    ;
    const tail = " = undefined; put([3][5]u16, &bytes); return bytes[28]; }";
    try tests.checkSource(&s, head ++ "[30]u8 align(2)" ++ tail, "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "[29]u8 align(2)" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "[30]u8" ++ tail, "start"));
}

test "fallible generic single pointers keep their lifetime through anytype and byte views" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var x: u8 = 40;
        \\fn get(comptime T: type) error{Full}!*align(@alignOf(T)) T { return &x; }
        \\const Pool = struct {
        \\    ctx: *anyopaque,
        \\    release: *const fn (*anyopaque, []u8) void,
        \\    inline fn free(self: Pool, buf: []u8) void { self.release(self.ctx, buf); }
        \\    fn destroy(self: Pool, ptr: anytype) void {
        \\        const T = @typeInfo(@TypeOf(ptr)).pointer.child;
        \\        const bytes = @as([*]u8, @ptrCast(@constCast(ptr)));
        \\        self.free(bytes[0..@sizeOf(T)]);
        \\    }
        \\};
        \\fn release(_: *anyopaque, buf: []u8) void { buf[0] += 2; }
        \\export fn start() u8 {
        \\    const pool = Pool{ .ctx = &x, .release = release };
        \\    const p = get(u8) catch return 1;
        \\    pool.destroy(p);
    ;
    try tests.checkSource(&s, head ++ "return x; }", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var y: u8 = 1; pool.destroy(&y); return y; }", "start"));
}

test "an inline vtable dispatch can lend a scalar parameter but cannot publish it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const View = struct { bytes: []u8, address: usize };
        \\const Ops = struct { release: *const fn (*anyopaque, []u8) void };
        \\const Pool = struct {
        \\    ctx: *anyopaque,
        \\    ops: *const Ops,
        \\    inline fn free(self: Pool, buf: []u8) void { self.ops.release(self.ctx, buf); }
        \\    fn destroy(self: Pool, ptr: anytype) void {
        \\        const bytes: [*]u8 = @ptrCast(ptr);
        \\        self.free(bytes[0..1]);
        \\    }
        \\};
        \\fn lend(pool: Pool) u8 {
        \\    var x: u8 = 40;
        \\    pool.destroy(&x);
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    var dst: View = undefined;
        \\    return lend(.{ .ctx = &dst, .ops = &.{ .release = release } });
        \\}
        \\fn release(ctx: *anyopaque, buf: []u8) void {
    ;
    const consume = head ++ "_ = ctx; buf[0] += 2; }";
    const publish = head ++ "const dst: *View = @ptrCast(@alignCast(ctx)); ";
    try tests.checkSource(&s, consume, "start", 42);
    inline for (.{ "dst.bytes = buf; }", "dst.address = @intFromPtr(buf.ptr); }" }) |store| {
        try testing.expectError(error.UnsupportedBody, s.begin(publish ++ store, "start"));
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(publish ++ store, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
        try tests.checkSource(&s, consume, "start", 42);
    }
}

test "a local method retains its inline caller's type and value after lowering" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn read(comptime T: type, x: struct { n: T }) struct { sum: T } {
        \\    return .{ .sum = x.n + 1 };
        \\}
        \\inline fn inner(comptime T: type, comptime bias: u8, x: T) u8 {
        \\    const Local = struct {
        \\        fn run(n: T) u8 { return @as(u8, @intCast(read(T, .{ .n = n }).sum)) + bias; }
        \\    };
        \\    return Local.run(x);
        \\}
        \\inline fn outer(comptime T: type, comptime bias: u8, x: T) u8 { return inner(T, bias, x); }
        \\export fn start() u8 { return outer(u8, 3, 10) + outer(W, B, 20); }
    ;
    const first = "const W = u32; const B = 7;\n" ++ body;
    try tests.checkSource(&s, first, "start", 42);
    try tests.checkSource(&s, "const shift = 123;\n" ++ first, "start", 42);
    try testing.expectEqual(2, s.committed.?.reused);
    try tests.checkSource(&s, "const W = u16; const B = 9;\n" ++ body, "start", 44);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, first, "start", 42);
}

test "a sibling factory specializes slice types, a context and a boolean for a by-value receiver" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.beginFiles(&.{
        .{ .path = "factory.zig", .bytes =
        \\pub fn Table(comptime K: type, comptime V: type, comptime Context: type, comptime extra: bool) type {
        \\    return struct {
        \\        len: usize,
        \\        const Entry = struct { first: *K, key: *K };
        \\        pub const Iterator = struct {
        \\            keys: [*]K,
        \\            len: usize,
        \\            index: usize = 0,
        \\            pub fn next(it: *Iterator) ?Entry {
        \\                if (it.index >= it.len) return null;
        \\                const entry = Entry{ .first = &it.keys[0], .key = &it.keys[it.index] };
        \\                it.index += 1;
        \\                return entry;
        \\            }
        \\        };
        \\        pub fn iterator(self: @This(), keys: []K) Iterator {
        \\            return .{ .keys = keys.ptr, .len = self.len };
        \\        }
        \\        pub fn count(self: @This()) usize {
        \\            return self.len + @sizeOf(K) + @sizeOf(V) + @sizeOf(Context) + @intFromBool(extra);
        \\        }
        \\        pub fn matches(_: @This(), key: K, ctx: Context) bool {
        \\            return checked(ctx, key.len, key);
        \\        }
        \\        fn checked(ctx: anytype, len: anytype, key: K) bool { return ctx.eql(key, len); }
        \\        pub fn get(self: @This(), key: K) ?V { return self.getAdapted(key); }
        \\        fn getAdapted(self: @This(), key: anytype) ?V {
        \\            if (self.len == 0) return null;
        \\            return key;
        \\        }
        \\        pub fn getPtr(self: @This(), values: []V) ?*V { return getPtrAdapted(values, self.len); }
        \\        fn getPtrAdapted(values: [][]const u8, len: anytype) ?*V {
        \\            if (len == 0) return null;
        \\            return &values[len - 1];
        \\        }
        \\    };
        \\}
        },
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("factory.zig");
        \\const Map = struct {
        \\    const Context = struct {
        \\        pub fn eql(_: @This(), key: []const u8, len: usize) bool { return matchesKey(key, len); }
        \\    };
        \\    fn matchesKey(key: []const u8, len: usize) bool { return len == 3 and key[1] == 'b'; }
        \\    const A = lib.Table([]const u8, []const u8, Context, false);
        \\    const B = lib.Table([]const u8, []const u8, Context, true);
        \\    a: A,
        \\    b: B,
        \\    fn iterator(self: *const Map, keys: [][]const u8) A.Iterator { return self.a.iterator(keys); }
        \\    fn last(self: *const Map, values: [][]const u8) ?*[]const u8 { return self.a.getPtr(values); }
        \\    fn count(self: Map) usize { return self.a.count() + self.b.count(); }
        \\};
        \\fn firstByte(key: []const u8) u8 { return key[0]; }
        \\fn read(raw: *const anyopaque) usize {
        \\    const map: *const Map = @ptrCast(@alignCast(raw));
        \\    var keys = [_][]const u8{ "abc", "hello world" };
        \\    if (!map.a.matches(keys[0], undefined) or map.a.matches(keys[1], undefined)) return 0;
        \\    const value = map.a.get(keys[1]) orelse return 0;
        \\    if (value.len != 11 or map.b.get(keys[0]) != null) return 0;
        \\    const last = map.last(&keys) orelse return 0;
        \\    if (@intFromPtr(last) != @intFromPtr(&keys[1]) or last.len != 11) return 0;
        \\    var it = map.iterator(&keys);
        \\    var total = map.count();
        \\    while (it.next()) |entry| {
        \\        total += entry.key.len;
        \\        total += firstByte(entry.key.*);
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 {
        \\    const Ops = struct { f: *const fn (*const anyopaque) usize };
        \\    const ops: *const Ops = &.{ .f = read };
        \\    _ = ops;
        \\    return 0;
        \\}
        },
    }, "start");
    var cells: [512]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:read", &mem);
    const ptr = try mem.alloc(16, 8);
    try mem.store(ptr, 8, 2);
    try mem.store(ptr + 8, 8, 0);
    var frames: [6]ir.Frame = undefined;
    var scratch: [512]u64 = undefined;
    try testing.expectEqual(81 + 'a' + 'h', try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 128 }, &mem));
}

test "a forwarded factory method recognizes the caller's enum declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const lib = @import("list.zig");
        \\const Node = struct { pub const Index = enum(u32) { root = 67, _ }; };
        \\const Other = enum(u32) { root = 67, _ };
        \\const Parser = struct {
        \\    scratch: lib.List(Node.Index) = .empty,
        \\    fn parse(p: *@This()) void { p.scratch.append(
    ;
    const tail =
        \\.root); }
        \\};
        \\export fn start() usize {
        \\    var p: Parser = .{};
        \\    p.parse();
        \\    return p.scratch.capacity;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "Node.Index" ++ tail },
        .{ .path = "list.zig", .bytes =
        \\const impl = @import("impl.zig");
        \\pub fn List(comptime T: type) type { return impl.Aligned(T, null); }
        },
        .{ .path = "impl.zig", .bytes =
        \\const Alignment = enum { a, fn toByteUnits(_: @This()) u32 { return 1; } };
        \\pub fn Aligned(comptime T: type, comptime alignment: ?Alignment) type {
        \\    return struct {
        \\        const Self = @This();
        \\        pub const Slice = if (alignment) |a| []align(a.toByteUnits()) T else []T;
        \\        items: Slice,
        \\        capacity: usize,
        \\        pub const empty: Self = .{ .items = &.{}, .capacity = 0 };
        \\        pub fn append(self: *Self, v: T) void { self.capacity = @backingInt(v); }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 67);
    files[0].bytes = head ++ "Other" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "factory fields and locals agree on the nested record argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const lib = @import("lib.zig");
        \\const Owner = struct {
        \\    const Item = struct { value: usize };
        \\    const Other = struct { value: usize };
        \\    list: lib.List(Item),
        \\};
        \\fn make() Owner {
        \\    const list: lib.List(Owner.
    ;
    const tail =
        \\) = .empty;
        \\    return .{ .list = list };
        \\}
        \\export fn start() usize {
        \\    const owner = make();
        \\    return owner.list.capacity;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "Item" ++ tail },
        .{ .path = "lib.zig", .bytes =
        \\pub fn List(comptime T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        capacity: usize,
        \\        pub const empty: @This() = .{ .items = &.{}, .capacity = 42 };
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "Other" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "generic factory methods accept a captured sibling struct beside an inferred argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "factory.zig", .bytes =
        \\pub fn Table(comptime Context: type) type {
        \\    return struct {
        \\        value: u8,
        \\        pub fn read(self: @This(), ctx: Context) u8 {
        \\            return adapted(self.value, ctx);
        \\        }
        \\        fn adapted(value: anytype, ctx: Context) u8 { return value + ctx.bias; }
        \\    };
        \\}
        },
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("factory.zig");
        \\const Map = struct {
        \\    const Context = struct { bias: u8 };
        \\    const Table = lib.Table(Context);
        \\    table: Table,
        \\    fn read(self: Map) u8 { return self.table.read(.{ .bias = 5 }); }
        \\};
        \\export fn start() u8 {
        \\    const map = Map{ .table = .{ .value = 37 } };
        \\    return map.read();
        \\}
        },
    }, "start", 42);
}

test "a file factory alias sizes an empty literal across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn Table(comptime bits: u4) type {
        \\    return struct { data: [1 << bits]u8 = undefined };
        \\}
        \\export fn start() u8 {
        \\    var t: Small = .{};
        \\    t.data[3] = 34;
        \\    return @intCast(t.data[3] + t.data.len);
        \\}
    ;
    try tests.checkSource(&s, "const Small = Table(3);\n" ++ body, "start", 42);
    try tests.checkSource(&s, "const Small = Table(2);\n" ++ body, "start", 38);
}

test "a file alias specializes an imported factory on an anonymous struct" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Root = @This();
        \\const api = @import("list.zig");
        \\const Reader = @import("reader.zig");
        \\const Row = struct { tag: u8, start: u16 };
        \\pub const Rows = api.List(Row);
        \\pub const List = api.List(struct { tag: u8, start:
    ;
    const tail =
        \\ });
        \\fn count(slice: Root.List.Slice) usize {
        \\    const reader: Reader = .{ .slice = slice, .rows = .{ .len = 3 } };
        \\    return reader.slice.total() + reader.rows.len;
        \\}
        \\export fn start() usize {
        \\    var list = Root.List{};
        \\    return count(list.add(.{ .tag = 4, .start = 30 }));
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ " u32" ++ tail },
        .{ .path = "reader.zig", .bytes =
        \\const Root = @import("root.zig");
        \\slice: Root.List.Slice,
        \\rows: Root.Rows,
        },
        .{ .path = "list.zig", .bytes =
        \\pub fn List(comptime T: type) type {
        \\    return struct {
        \\        len: usize = 0,
        \\        const layout = blk: {
        \\            const info = @typeInfo(T).@"struct";
        \\            var sizes: [2]usize = undefined;
        \\            for (info.field_types, 0..) |F, i| sizes[i] = @sizeOf(F);
        \\            break :blk .{ .sizes = sizes };
        \\        };
        \\        pub const Slice = struct {
        \\            len: usize,
        \\            pub fn total(self: Slice) usize { return self.len + layout.sizes[1]; }
        \\        };
        \\        pub fn add(self: *@This(), item: T) Slice {
        \\            self.len += @sizeOf(T);
        \\            return .{ .len = self.len + item.tag + item.start };
        \\        }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 49);
    files[0].bytes = head ++ " u16" ++ tail;
    try tests.checkFiles(&s, &files, "start", 43);
}

test "an imported factory constant exposes a scalar with a qualified enum argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Row = @import("rows.zig").Row;
        \\export fn start() usize { return Row.width; }
        },
        .{ .path = "rows.zig", .bytes =
        \\const options = @import("options.zig");
        \\pub const Row = Table(.wide, false);
        \\fn Table(comptime size: options.Size, comptime extra: bool) type {
        \\    return struct {
        \\        pub const kind = size;
        \\        pub const width: usize = if (extra) 43 else 42;
        \\    };
        \\}
        },
        .{ .path = "options.zig", .bytes = "pub const Size = enum { small, wide };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "pub const Size = enum { small, medium };";
    try testing.expectError(error.MissingMember, s.beginFiles(&files, "start"));
}

test "an imported factory alias binds integer arguments in the declaring file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("table.zig");
        \\export fn start() u8 {
        \\    var t: api.Small = .{};
        \\    t.data[7] = 34;
        \\    return @intCast(t.data[7] + t.data.len);
        \\}
        },
        .{ .path = "table.zig", .bytes =
        \\pub const Small = Table(3);
        \\fn Table(comptime bits: u4) type {
        \\    return struct { data: [1 << bits]u8 = undefined };
        \\}
        },
    }, "start", 42);
}

test "an integer cast takes its width from a factory capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime bits: u4) type {
        \\    return struct {
        \\        fn reverse(i: usize) u8 {
        \\            return @bitReverse(@as(@Int(.unsigned, bits), @intCast(i)));
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Table(7).reverse(11); }
    , "start", 104);
}

test "a queued factory method takes an anonymous record by value and tracks its size across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const Rule = union(enum) { none, pair: struct { x: u8, y: ";
    const tail = " } };\n" ++
        \\const api = @import("list.zig");
        \\const State = struct {
        \\    stack: api.List(struct { rule: Rule, code: u8 }),
        \\    rule: Rule,
        \\    code: u8,
        \\};
        \\fn save(vm: *State) u8 {
        \\    return vm.stack.append(.{ .rule = vm.rule, .code = vm.code });
        \\}
        \\export fn start() u8 {
        \\    var vm: State = undefined;
        \\    vm.rule = .none;
        \\    vm.code = 10;
        \\    return save(&vm);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "i64" ++ tail },
        .{ .path = "list.zig", .bytes =
        \\fn aligned(comptime T: type, buf: []align(16) u8, n: usize) error{Empty}![]align(@alignOf(T)) T {
        \\    if (n == 0) return error.Empty;
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(buf.ptr);
        \\    return ptr[0..n];
        \\}
        \\pub fn List(comptime T: type) type {
        \\    return struct {
        \\        n: u8,
        \\        pub fn append(self: *@This(), item: T) u8 {
        \\            _ = self;
        \\            var data: [64]u8 align(16) = undefined;
        \\            const result = aligned(T, &data, 2) catch return 0;
        \\            result[1] = item;
        \\            return result[1].code + @sizeOf(T);
        \\        }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "i32" ++ tail;
    try tests.checkFiles(&s, &files, "start", 26);
}

test "anonymous method result captures the specialized receiver type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Group(comptime n: usize) type {
        \\    return struct {
        \\        const Self = @This();
        \\        bytes: [n]u8,
        \\        fn pair(self: Self, comptime k: u32) struct { item: Self, count: u32 } {
        \\            return .{ .item = self, .count = k };
        \\        }
        \\    };
        \\}
        \\const Row = Group(3);
        \\const Long = Group(5);
        \\export fn start() u32 {
        \\    const r = Row{ .bytes = .{ 1, 2, 10 } };
        \\    const l = Long{ .bytes = .{ 3, 4, 5, 6, 22 } };
        \\    const a = r.pair(7);
        \\    const b = l.pair(3);
        \\    return a.item.bytes[2] + a.count + b.item.bytes[4] + b.count;
        \\}
    , "start", 42);
}

test "pop forwards the anonymous record returned by a factory getter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const list =
        \\pub fn List(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        len: usize,
        \\        pub fn pop(self: *Self) ?T {
        \\            if (self.len == 0) return null;
        \\            const val = self.get(self.len - 1);
        \\            self.len -= 1;
        \\            return val;
        \\        }
        \\        fn get(self: Self, index: usize) T {
        \\            return self.slice().get(index);
        \\        }
        \\        fn slice(self: Self) Slice {
        \\            return .{ .len = self.len };
        \\        }
        \\        const Elem = switch (@typeInfo(T)) { .@"struct" => T, else => @compileError("not a record") };
        \\        const fields = @typeInfo(Elem).@"struct".field_names;
        \\        const Slice = struct {
        \\            len: usize,
        \\            fn get(self: Slice, index: usize) T {
        \\                var result: Elem = undefined;
        \\                inline for (fields, 0..) |name, i| {
        \\                    @field(result, name) = if (i == 0) self.len + index else 39;
        \\                }
        \\                return switch (@typeInfo(T)) { .@"struct" => result, else => unreachable };
        \\            }
        \\        };
        \\    };
        \\}
    ;
    const root =
        \\const State = struct { list: @import("list.zig").List(struct { offset: usize, code: u8 }) };
        \\const Other = struct { offset: usize, code: u8 };
        \\export fn start() usize {
        \\    var state: State = undefined;
        \\    state.list.len = 2;
        \\    const item
    ;
    const tail = " = state.list.pop() orelse return 0; return item.offset + item.code; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ tail },
        .{ .path = "list.zig", .bytes = list },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ ": Other" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "factory slice fields preserve captured record elements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn View(comptime T: type) type { return struct { items: []const T }; }
        \\export fn start() u8 {
        \\    const Item = struct { value: u8 };
        \\    const data = [_]Item{ .{ .value = 13 }, .{ .value = 42 } };
        \\    const view = View(Item){ .items = &data };
        \\    return view.items[1].value;
        \\}
    , "start", 42);
}

test "a factory method initializes a mutable slice from an empty array of its captured record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { value: u8 };
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        items: []T,
        \\        fn init() Self { return Self{ .items = &[_]T{} }; }
        \\    };
        \\}
        \\export fn start() usize { return List(Item).init().items.len; }
    , "start", 0);
}

test "factory slice fields accept reflected array elements from another file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\export fn start() u8 {
        \\    const Item = struct { value: u8 };
        \\    const List = struct { data: [2]Item };
        \\    const list = List{ .data = .{ .{ .value = 13 }, .{ .value = 42 } } };
        \\    return @import("view.zig").last(List, list);
        \\}
        },
        .{ .path = "view.zig", .bytes =
        \\fn View(comptime T: type) type { return struct { items: []const T }; }
        \\pub fn last(comptime L: type, list: L) u8 {
        \\    return read(list.data);
        \\}
        \\inline fn read(data: anytype) u8 {
        \\    const T = @typeInfo(@TypeOf(data)).array.child;
        \\    const view = View(T){ .items = &data };
        \\    return view.items[1].value;
        \\}
        },
    }, "start", 42);
}

test "frozen record fields preserve a specialized enum wrapper" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const box = @import("box.zig");
        \\const Lock = extern struct {
        \\    state: box.Value(State),
        \\    const State = enum(u32) { locked, ready = 73 };
        \\    const init: Lock = .{ .state = .init(.
    ;
    const end =
        \\) };
        \\};
        \\export fn start() u8 {
        \\    const lock = Lock.init;
        \\    const ptr: *const u32 = @ptrCast(&lock);
        \\    return @intCast(ptr.*);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "ready" ++ end },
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
    try tests.checkFiles(&s, &files, "start", 73);
    files[0].bytes = root ++ "absent" ++ end;
    try testing.expectError(error.MissingMember, s.beginFiles(&files, "start"));
}

test "factory @TypeOf selects a record constant without losing nominal identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Lock = extern struct { state: u32, const init: Lock = .{ .state = 43 }; };
        \\const Other = extern struct { state: u32, const init: Other = .{ .state = 17 }; };
        \\fn Guard(comptime enabled: bool) type {
        \\    return struct {
        \\        const initial = if (enabled) Lock.init else {};
        \\        lock: @TypeOf(initial) =
    ;
    const run =
        \\; }
        \\export fn start() u8 {
        \\    const g = Guard(true){};
        \\    return @intCast(g.lock.state);
        \\}
    ;
    try tests.checkSource(&s, body ++ "initial, }" ++ run, "start", 43);
    try testing.expectError(error.TypeMismatch, s.begin(body ++ "Other.init, }" ++ run, "start"));
    try tests.checkSource(&s, body ++ "initial, }; }\n" ++
        \\export fn start() u8 { const g = Guard(false){}; return @sizeOf(@TypeOf(g)); }
    , "start", 0);
}

test "factory @TypeOf fields follow sibling defaults across specializations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Options = struct { track: bool = false };
        \\fn seed(comptime T: type) comptime_int { return @sizeOf(T) + 29; }
        \\fn Counter(comptime options: Options) type {
        \\    return struct {
        \\        total: @TypeOf(initial) = initial,
        \\        marker: u8 = 5,
        \\        const initial = if (options.track) @as(usize, seed(usize)) else {};
        \\    };
        \\}
    ;
    try tests.checkSource(&s, body ++
        \\export fn start() u8 {
        \\    const c = Counter(.{}){};
        \\    return c.marker + @sizeOf(@TypeOf(c));
        \\}
    , "start", 6);
    try tests.checkSource(&s, body ++
        \\export fn start() u8 {
        \\    const c = Counter(.{ .track = true }){};
        \\    return @intCast(c.total + @sizeOf(@TypeOf(c)));
        \\}
    , "start", 53);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn Bad(comptime n: usize) type {
        \\    return struct { value: @TypeOf(initial) = n, const initial = {}; };
        \\}
        \\export fn start() u8 { const b = Bad(3){}; return @sizeOf(@TypeOf(b)); }
    , "start"));
}

test "nested factory arrays take their length from the parent specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn List(comptime n: usize) type {
        \\    return struct {
        \\        const width = n + 1;
        \\        const Item = struct { words: [width]u16 };
        \\        fn size() u8 { return @sizeOf(Item); }
        \\    };
        \\}
        \\export fn start() u8 { return List(2).size() * 10 + List(3).size(); }
    , "start", 68);
}

test "a many pointer retains its storage when the captured element is void" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Header = struct { values: [*]T, n: usize };
        \\        fn size() usize { return @sizeOf(Header); }
        \\    };
        \\}
        \\export fn start() usize { return Table(void).size(); }
    , "start", 16);
}

test "nested array pointers capture both the index factory and the value alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Index(comptime E: type) type {
        \\    const n = @typeInfo(E).@"enum".field_names.len;
        \\    return struct {
        \\        pub const Key = E;
        \\        pub const count: comptime_int = n;
        \\        pub fn key() E { return .b; }
        \\    };
        \\}
        \\fn Map(comptime E: type, comptime T: type) type {
        \\    return struct {
        \\        const Indexer = Index(E);
        \\        const Value = T;
        \\        const Key = Indexer.Key;
        \\        values: [Indexer.count]Value,
        \\        const Entry = struct { key: Key, value: *Value };
        \\        const Iter = struct {
        \\            values: *[Indexer.count]Value,
        \\            fn next(it: @This()) ?Entry {
        \\                return Entry{ .key = Indexer.key(), .value = &it.values[2] };
        \\            }
        \\        };
        \\        fn iter(self: *@This()) Iter { return .{ .values = &self.values }; }
        \\    };
        \\}
        \\export fn start() u16 {
        \\    const E = enum { a, b, c };
        \\    var table: Map(E, u16) = .{ .values = .{ 1, 2, 42 } };
        \\    const it = table.iter();
        \\    const entry = it.next().?;
        \\    if (entry.key != .b) return 0;
        \\    return entry.value.*;
        \\}
    , "start", 42);
}

test "factory fields use the full stride of a captured array row" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Matrix(comptime n: usize) type {
        \\    return struct {
        \\        const width = n + 1;
        \\        const Block = struct { rows: [3][width]u16 };
        \\        fn size() u8 { return @sizeOf(Block); }
        \\    };
        \\}
        \\export fn start() u8 { return Matrix(4).size(); }
    , "start", 30);
}

test "factory pointer arrays default every slot to null" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn List(comptime n: usize) type {
        \\    return struct {
        \\        heads: [n]?*Item = @splat(null),
        \\        marker: u8 = 41,
        \\        const Item = struct { value: u8 };
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const list = List(3){};
        \\    if (list.heads[0] != null or list.heads[1] != null or list.heads[2] != null) return 1;
        \\    return list.marker;
        \\}
    , "start", 41);
}

test "factory methods pass pointer array elements to sibling functions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn List(comptime n: usize) type {
        \\    return struct {
        \\        const Self = @This();
        \\        heads: [n]?*Item = @splat(null),
        \\        const Other = struct { value: u8 };
        \\        const Item = struct { value: u8 };
        \\        fn read(item: *Item) u8 { return item.value; }
        \\        fn first(self: *Self) u8 {
        \\            for (self.heads) |head| if (head) |item| return read(item);
        \\            return 1;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const L = List(3);
        \\    var list = L{};
        \\    var items: [1]L.
    ;
    const tail =
        \\ = undefined;
        \\    items[0].value = 57;
        \\    list.heads[2] = &items[0];
        \\    return list.first();
        \\}
    ;
    try tests.checkSource(&s, head ++ "Item" ++ tail, "start", 57);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
}

test "a generic call forwards a computed array of optional record pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn List(comptime n: usize) type {
        \\    return struct {
        \\        heads: [n]?*Item = @splat(null),
        \\        const Item = struct { value: u8 };
        \\    };
        \\}
        \\fn visit(value: anytype) u8 {
        \\    switch (@typeInfo(@TypeOf(value))) {
        \\        .array => |a| {
        \\            if (@typeInfo(a.child) != .optional) return 2;
        \\            return scan(&value);
        \\        },
        \\        else => unreachable,
        \\    }
        \\}
        \\fn scan(ptr: anytype) u8 {
        \\    for (ptr, 0..) |head, i| if (head) |it| return it.value + @as(u8, @intCast(i));
        \\    return 1;
        \\}
        \\export fn start() u8 {
        \\    const L = List(3);
        \\    var list = L{};
        \\    var items: [1]L.Item = undefined;
        \\    items[0].value = 40;
        \\    list.heads[2] = &items[0];
        \\    return visit(@field(list, "heads"));
        \\}
    , "start", 42);
}

test "optional pointer array iteration snapshots slots but not pointees" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn List(comptime n: usize) type {
        \\    return struct {
        \\        heads: [n]?*Item = @splat(null),
        \\        const Item = struct { value: u8 };
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const L = List(3);
        \\    var list = L{};
        \\    var items: [1]L.Item = undefined;
        \\    items[0].value = 17;
        \\    list.heads[2] = &items[0];
        \\    for (list.heads, 0..) |head, i| {
        \\        list.heads[2] = null;
        \\        items[0].value = 43;
        \\        if (head) |it| return it.value + @as(u8, @intCast(i));
        \\    }
        \\    return 1;
        \\}
    , "start", 45);
}

test "factory pointer arrays keep nested record types through collisions and zero-bit keys" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var saved: usize = 0;
        \\fn List(comptime K: type, comptime bits: comptime_int, comptime V: type) type {
        \\    const Index = @Int(.unsigned, bits);
        \\    return struct {
        \\        const Self = @This();
        \\        heads: [1 << bits]?*Item,
        \\        const Item = struct {
        \\            key: K, value: V, next: ?*Item,
        \\            fn init(it: *Item, k: K, v: V) void { it.key = k; it.value = v; it.next = null; }
        \\        };
        \\        fn empty() Self { return .{ .heads = @splat(null) }; }
        \\        fn index(k: K) Index { return @intCast(k >> (@bitSizeOf(K) - bits)); }
        \\        fn push(self: *Self, it: *Item) void {
        \\            const i = Self.index(it.key);
        \\            it.next = self.heads[i];
        \\            self.heads[i] = it;
    ;
    const suffix =
        \\        }
        \\        fn find(self: *Self, k: K) ?*Item {
        \\            var current = self.heads[Self.index(k)];
        \\            while (current) |it| : (current = it.next) {
        \\                if (it.key == k) return it;
        \\            }
        \\            return null;
        \\        }
        \\    };
        \\}
        \\fn run(comptime K: type, comptime bits: comptime_int, comptime n: comptime_int) u8 {
        \\    const L = List(K, bits, void);
        \\    var list = L.empty();
        \\    var items: [n]L.Item = undefined;
        \\    for (&items, 0..) |*it, i| {
        \\        const key: K = @intCast(i);
        \\        if (list.find(key) != null) return 1;
        \\        it.init(key, {});
        \\        list.push(it);
        \\    }
        \\    for (&items, 0..) |*it, i| {
        \\        if (list.find(@intCast(i)) != it) return 2;
        \\    }
        \\    return 42;
        \\}
        \\export fn answer() u8 { return run(
    ;
    const collisions = suffix ++ "u3, 2, 3); }";
    try tests.checkSource(&s, prefix ++ collisions, "answer", 42);
    // An edit to push alone can turn a link within the frame into an escape.
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "saved = @intFromPtr(it);" ++ collisions, "answer"));
    try tests.checkSource(&s, prefix ++ suffix ++ "u0, 0, 1); }", "answer", 42);
}

test "factory methods specialize on signed comptime_int arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Offset(comptime n: comptime_int) type {
        \\    return struct { fn apply(x: i16) i16 { return x + n; } };
        \\}
        \\export fn answer() u8 {
        \\    const A = Offset(-3);
        \\    const B = Offset(
    ;
    const tail = "); return @intCast(B.apply(A.apply(40))); }";
    try tests.checkSource(&s, head ++ "5" ++ tail, "answer", 42);
    try tests.checkSource(&s, head ++ "7" ++ tail, "answer", 44);
}

test "comptime optional byte arguments distinguish null from zero on forwarding" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn byte(comptime x: ?u8) u8 { return x orelse 7; }
        \\fn forward(comptime x: ?u8) u8 { return byte(x); }
        \\export fn start() u8 { return forward(null) + forward(0) + forward(
    ;
    try tests.checkSource(&s, head ++ "35); }", "start", 42);
    try testing.expectError(error.OutOfRange, s.begin(head ++ "256); }", "start"));
    try tests.checkSource(&s, head ++ "null); }", "start", 14);
}

test "optional capture selects the sentinel of a fallible slice result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Bad};
        \\fn choose(buf: []u8, comptime end: ?u8) E!(if (end) |v| [:v]u8 else []u8) {
        \\    if (end) |v| return buf[0..2 :v];
        \\    return buf;
        \\}
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 1, 2, 7 };
        \\    const a = choose(&buf, null) catch return 0;
        \\    const b = choose(&buf, 7) catch return 0;
        \\    return @intCast(a.len + b.len + b[b.len]);
        \\}
    , "start", 12);
}

test "comptime integer arguments keep their optional and error union wrappers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn maybe(comptime x: ?comptime_int) comptime_int { return x orelse 7; }
        \\fn checked(comptime x: error{}!comptime_int) comptime_int { return x catch unreachable; }
        \\export fn start() u8 { return maybe(null) + maybe(39) + checked(-4); }
    , "start", 42);
}

test "imported tuple forwarding preserves distinct caller-local record pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const forward = @import("forward.zig").forward;
        \\fn get(comptime T: type, p: *T) error{Bad}!*T { return p; }
        \\export fn start() u8 {
        \\    const A = extern struct { n: u8, pad: u8 };
        \\    const B = extern struct { pad: u8, n: u8 };
        \\    var a = A{ .n = 40, .pad = 7 };
        \\    var b = B{ .n = 2, .pad = 9 };
        \\    return forward(get(A, &a)) + forward(get(B, &b));
        \\}
        },
        .{ .path = "forward.zig", .bytes =
        \\pub fn forward(x: anytype) u8 {
        \\    if (x) |p| return via(.{p}) else |_| return 0;
        \\}
        \\fn via(args: anytype) u8 { return read(args[0]); }
        \\fn read(p: anytype) u8 { return p.n; }
        },
    }, "start", 42);
}

test "recursive calls through an expanded tuple retain the caller-local specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const walk = @import("walk.zig");
        \\fn start(x: anytype) u8 { return walk.forward(.{x.next}); }
        \\export fn main() u8 {
        \\    const Node = struct { next: ?*const @This() };
        \\    const a: Node = @import("list.zon");
        \\    return start(a);
        \\}
        },
        .{ .path = "walk.zig", .bytes =
        \\fn visit(x: anytype) u8 {
        \\    switch (@typeInfo(@TypeOf(x))) {
        \\        .@"struct" => return 1 + visit(x.next),
        \\        .optional => if (x) |p| return visit(p) else return 0,
        \\        .pointer => return visit(x.*),
        \\        else => return 100,
        \\    }
        \\}
        \\pub fn forward(args: anytype) u8 { return visit(args[0]); }
        },
        .{ .path = "list.zon", .bytes = ".{ .next = .{ .next = null } }" },
    };
    try tests.checkFiles(&s, &files, "main", 1);
    files[2].bytes = ".{ .next = null }";
    try tests.checkFiles(&s, &files, "main", 0);
}

test "comptime branch returns an immutable suffix including an empty one" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn tail(comptime text: []const u8) []const u8 { return text[1..]; }
        \\fn get(comptime text: []const u8) u8 {
        \\    const suffix = comptime if (text.len > 0 and text[0] == '?') tail(text) else @compileError("missing");
        \\    return if (suffix.len == 0) 9 else suffix[0];
        \\}
        \\export fn start() u8 { return get("?!") + get("?"); }
    , "start", 42);
}

test "tuple calls share a body per ordered error mapping across runtime statuses" {
    const source =
        \\fn score(args: anytype) u8 { return if (args[0] == error.A) 3 else 7; }
        \\fn first(x: bool) error{A,B}!void { if (x) return error.A; return error.B; }
        \\fn second(x: bool) error{C,A}!void { if (x) return error.A; return error.C; }
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    first(true) catch |e| { n += score(.{e}); };
        \\    first(false) catch |e| { n += score(.{e}); };
        \\    second(false) catch |e| { n += score(.{e}); };
        \\    return n;
        \\}
    ;
    // start, first, second and two specializations of score.
    try checkRevisions(&.{.{ source, 17, 5, 0 }});
}

test "tuple expansion preserves open error identities across generic calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(value: anytype) u8 {
        \\    if (value) |v| return v else |err| return @errorName(err)[0] - 'A';
        \\}
        \\fn get(args: anytype) u8 { return read(args[0]); }
        \\fn call(value: anyerror!u8) u8 { return get(.{value}); }
        \\export fn start() u8 {
        \\    const fail: anyerror!u8 = error.Cat;
        \\    return call(35) + call(error.Fox) + get(.{fail});
        \\}
    , "start", 42);
}

test "tuple expansion keeps a successful slice's error union type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(value: anytype) u8 {
        \\    if (@typeInfo(@TypeOf(value)) != .error_union) @compileError("lost union");
        \\    if (value) |v| return v[1] else |_| return 0;
        \\}
        \\fn get(args: anytype) u8 { return read(args[0]); }
        \\export fn start() u8 {
        \\    const data: anyerror![]const u8 = "a*";
        \\    return get(.{data});
        \\}
    , "start", 42);
}

test "tuple expansion preserves packed and separate optional status" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(args: anytype) u64 { return (args[0] orelse 5) + (args[1] orelse 7); }
        \\fn call(a: ?u8, b: ?u64) u64 { return get(.{ a, b }); }
        \\export fn start() u64 { return call(10, null) + call(null, 20); }
    , "start", 42);
}

test "tuple expansion keeps a generic record's optional self link" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: anytype) u8 { return p.*.n; }
        \\fn visit(link: anytype) u8 {
        \\    if (link) |p| return read(p);
        \\    return 3;
        \\}
        \\fn forward(args: anytype) u8 { return visit(args[0]); }
        \\fn start(x: anytype) u8 { return forward(.{x.next}); }
        \\export fn main() u8 {
        \\    const Node = struct { next: ?*const @This(), n: u8 };
        \\    const a: Node = .{ .next = &.{ .next = null, .n = 39 }, .n = 2 };
        \\    const b: Node = .{ .next = null, .n = 12 };
        \\    return start(a) + start(b);
        \\}
    , "main", 42);
}

test "forwarding a comptime string choice observes the selected bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn second(comptime bytes: []const u8) u8 { return bytes[1]; }
        \\fn choose(comptime fmt: []const u8) u8 {
        \\    const selected = comptime if (fmt.len > 0 and fmt[0] == '?') "bc" else fallback;
        \\    return second(selected);
        \\}
        \\export fn main() u8 { return choose("?") + choose(""); }
    ;
    try tests.checkSource(&s, "const fallback = \"ax\";" ++ body, "main", 219);
    try tests.checkSource(&s, "const fallback = \"ay\";" ++ body, "main", 220);
}

test "comptime integer pointer views propagate undefined until a value is required" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn view(comptime T: type, comptime U: type, x: T) U { return @as(";
    const tail = ", @ptrCast(&x)).*; } export fn start() u8 { comptime { const y = view(";
    const finish = " } return 42; }";
    const view = head ++ "*const U" ++ tail ++ "u32, u16, ";
    try tests.checkSource(&s, view ++ "undefined); _ = y;" ++ finish, "start", 42);
    try tests.checkSource(&s, view ++ "0x12345678); if (y != 0x5678) unreachable;" ++ finish, "start", 42);
    try testing.expectError(error.Uninitialized, s.compile(view ++ "undefined); if (y == 0) unreachable;" ++ finish, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "*U" ++ tail ++ "u32, u16, undefined); _ = y;" ++ finish, "start"));
    try testing.expectError(error.OutOfBounds, s.compile(head ++ "*align(1) const U" ++ tail ++ "u16, u32, undefined); _ = y;" ++ finish, "start"));
    try tests.checkSource(&s,
        \\fn low(x: u32) u16 {
        \\    const p: *const u16 = @ptrCast(&x);
        \\    const y = p.*;
        \\    return y;
        \\}
        \\export fn start() u8 { comptime { _ = low(undefined); } return 42; }
    , "start", 42);
}

test "an anytype result array divides the argument's bit width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn digits(x: anytype) [@typeInfo(@TypeOf(x)).int.bits / 4]u8 {
        \\    var out: [@typeInfo(@TypeOf(x)).int.bits / 4]u8 = undefined;
        \\    var i: usize = 0;
        \\    while (i < out.len) : (i += 1) {
        \\        out[i] = @truncate(x);
        \\    }
        \\    return out;
        \\}
        \\export fn start() u8 {
        \\    const a = digits(@as(u15, 0x101));
        \\    const b = digits(@as(u64, 0x129));
        \\    if (a.len != 3 or b.len != 16) return 1;
        \\    return a[2] + b[15];
        \\}
    , "start", 42);
}

test "one function export per specialization despite distinct runtime slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn foo() callconv(.c) void {}
        \\        fn copy(comptime T: type, dest: []T, src: []const T) void {
        \\            @export(&foo, .{ .name = "published" });
        \\            for (src, 0..) |x, i| dest[i] = x
    ;
    const tail =
        \\;
        \\        }
        \\    };
        \\    var buf: [4]u8 = undefined;
        \\    S.copy(u8, &buf, "abc");
        \\    S.copy(u8, &buf, "*");
    ;
    const end = "return buf[0]; }";
    try tests.checkSource(&s, head ++ tail ++ end, "start", 42);
    try testing.expect(s.committed.?.units.contains("published"));
    try tests.checkSource(&s, head ++ " + 1" ++ tail ++ end, "start", 43);
    try testing.expectError(error.DuplicateSymbol, s.begin(head ++ tail ++ "var words: [2]u16 = undefined; S.copy(u16, &words, &words);" ++ end, "start"));
}

test "comptime union byte slices distinguish contents and length across body edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() usize {
        \\    const S = struct {
        \\        const U = union(enum) { s: []const u8 };
        \\        fn read(comptime u: U) usize { return u.s
    ;
    const tail =
        \\; }
        \\    };
        \\    return S.read(.{ .s = "a" }) + S.read(.{ .s = "ab" }) + S.read(.{ .s = "z" });
        \\}
    ;
    try tests.checkSource(&s, head ++ ".len" ++ tail, "start", 4);
    try tests.checkSource(&s, head ++ "[0]" ++ tail, "start", 316);
}

test "peer type of a tuple literal and a runtime tuple result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pair(x: usize) struct { usize, usize } { return .{ x, 5 }; }
        \\inline fn check(a: anytype, b: anytype) usize {
        \\    const T = @TypeOf(a, b);
        \\    return diff(T, a, b);
        \\}
        \\fn diff(comptime T: type, a: T, b: T) usize { return b[0] - a[1]; }
        \\export fn start() usize { return check(.{ 3, 5 }, pair(47)); }
    , "start", 42);
}

test "generic function returns an anonymous tuple from a runtime loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pair(comptime T: type, x: T) struct { usize, usize } {
        \\    var i: usize = 0;
        \\    while (i < x) : (i += 1) {
        \\        if (i == 5) return .{ x, i };
        \\    }
        \\    return .{ i, 0 };
        \\}
        \\export fn start() usize { const p = pair(usize, 47); return p[0] - p[1]; }
    , "start", 42);
}

test "tuple result types capture their enclosing specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Capture(comptime T: type) type {
        \\    return struct {
        \\        pub fn foo(comptime x: usize) struct { T } { return .{x
    ;
    const tail =
        \\}; }
        \\    };
        \\}
        \\export fn start() u16 {
        \\    const F = Capture(f64);
        \\    const I = Capture(u16);
        \\    const f = F.foo(123);
        \\    const i = I.foo(300);
        \\    if (f[0] != 123.0) return 1;
        \\    return i[0];
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 300);
    try tests.checkSource(&s, head ++ " + 1" ++ tail, "start", 1);
}

test "anytype preserves null terminated C pointer arrays" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn address(ptr: anytype) usize { return @intFromPtr(ptr); }
        \\export fn start() usize {
        \\    return address(@as([*:null]const [*c]const u8, @ptrFromInt(8))) + address(@as([*:null][*c]u16, @ptrFromInt(32)));
        \\}
    , "start", 40);
}

test "anytype forwards a many pointer to optional opaque pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn address(ptr: anytype) usize {
        \\    switch (@typeInfo(@TypeOf(ptr))) {
        \\        .pointer => |info| {
        \\            const name = @typeName(info.child);
        \\            if (name.len != 11 or name[0] != '?' or name[1] != '*') return 1;
        \\            return @intFromPtr(ptr);
        \\        },
        \\        else => return 2,
        \\    }
        \\}
        \\export fn start() usize {
        \\    const view: []const ?*anyopaque = @as(*const [2]?*anyopaque, @ptrFromInt(4096));
        \\    return address(view.ptr);
        \\}
    , "start", 4096);
}

test "anytype forwards a record pointer selected by field name" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { x: u8 };
        \\fn set(ptr: anytype) void { ptr.x = 42; }
        \\fn forward(ptr: *S) void {
        \\    const args = .{ptr};
        \\    set(@field(args, "0"));
        \\}
        \\export fn start() u8 {
        \\    var obj: S = .{ .x = 3 };
        \\    forward(&obj);
        \\    return obj.x;
        \\}
    , "start", 42);
}

test "reflection distinguishes tuples reified from type arrays from named structs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime n: usize) type {
        \\    var fields: [n]type = undefined;
        \\    inline for (0..n) |i| fields[i] = f16;
        \\    return @Tuple(&fields);
        \\}
        \\fn check(comptime T: type) u8 {
        \\    const info = @typeInfo(T).@"struct";
        \\    if (!info.is_tuple) return 0;
        \\    if (info.field_names.len == 0) return 2;
        \\    if (info.field_types[0] != f16) return 1;
        \\    if (T != @Tuple(&.{f16})) return 3;
        \\    if (@Tuple(&.{u16}) == T) return 4;
        \\    return 40;
        \\}
        \\export fn start() u8 {
        \\    return check(make(0)) + check(make(1)) + check(struct { x: f16 });
        \\}
    , "start", 42);
}

test "reflected argument tuples preserve enum identity and supply the backing type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Index = enum(u8) { none = 255, _ };
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var fields: [params.len]type = undefined;
        \\    inline for (params, 0..) |arg, i| fields[i] = arg.?;
        \\    return @Tuple(&fields);
        \\}
        \\fn take(index: Index) u8 { return @backingInt(index); }
        \\fn apply(f: anytype, args: Args(@TypeOf(f))) u8 { return @call(.auto, f, args); }
        \\export fn start() u8 { return run(42); }
    ;
    try tests.checkSource(&s, head ++
        \\fn run(i: usize) u8 { return apply(take, .{@fromBackingInt(@intCast(i))}); }
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++
        \\const Other = enum(u8) { none = 255, _ };
        \\fn run(i: usize) u8 { return apply(take, .{@as(Other, @fromBackingInt(@intCast(i)))}); }
    , "start"));
}

test "reflected argument tuples preserve integer and local record pointers through erasure" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var fields: [params.len]type = undefined;
        \\    inline for (params, 0..) |arg, i| fields[i] = arg.?;
        \\    return @Tuple(&fields);
        \\}
        \\fn add(n: usize, dest: *usize) void { dest.* += n; }
    ;
    const direct = "fn run(f: anytype, args: Args(@TypeOf(f))) void { f(args[0], args[1]); }";
    const erased =
        \\fn run(f: anytype, args: Args(@TypeOf(f))) void {
        \\    const A = @TypeOf(args);
        \\    const C = struct {
        \\        fn invoke(ctx: *const anyopaque) void {
        \\            const a: *const A = @ptrCast(@alignCast(ctx));
        \\            @call(.auto, f, a.*);
        \\        }
        \\    };
        \\    C.invoke(@ptrCast(&args));
        \\}
    ;
    const start =
        \\export fn start() usize {
    ;
    const tail =
        \\ a = [_]usize{ 7, 11 };
        \\    run(add, .{ 24, &a[1] });
        \\    return 2 * a[0] + a[1];
        \\}
    ;
    inline for (.{ direct, erased }) |run| {
        try tests.checkSource(&s, head ++ run ++ start ++ "var" ++ tail, "start", 49);
        try testing.expectError(error.TypeMismatch, s.compile(head ++ run ++ start ++ "const" ++ tail, "start"));
    }
    const slices = head ++ erased ++
        \\fn read(bytes: []const u8, dest: *usize) void {
        \\    dest.* += bytes.len + bytes[0];
        \\}
        \\fn terminated(bytes: [:0]const u8, dest: *usize) void {
        \\    dest.* += bytes.len + bytes[1];
        \\}
    ++ start ++
        \\    var n: usize = 1;
        \\    run(read, .{ "A", &n });
        \\    if (n != 67) return 0;
        \\    run(terminated, .{ "xyz", &n });
        \\    return n;
        \\}
    ;
    try tests.checkSource(&s, slices, "start", 191);
    const local = head ++ erased ++
        \\var saved: []const u8 = "";
        \\fn read(bytes: []const u8, dest: *usize) void {
        \\    dest.* += bytes.len + bytes[1];
    ;
    const call = "}" ++ start ++
        \\    const data = [_]u8{ 7, 38, 5 };
        \\    var n: usize = 1;
        \\    run(read, .{ &data, &n });
        \\    return n;
        \\}
    ;
    try tests.checkSource(&s, local ++ call, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.compile(local ++ "saved = bytes;" ++ call, "start"));
    const byte_loan = head ++ erased ++
        \\const Handle = struct { ctx: ?*anyopaque, ptr: *const usize };
        \\var total: usize = 0;
        \\var saved: usize = 0;
        \\inline fn read(h: Handle, bytes: []const u8) void {
        \\    if (h.ctx != null) return;
        \\    total += h.ptr.* + bytes.len + bytes[1];
    ;
    const consume = "}" ++ start ++
        \\    const data = [_]u8{ 7, 38, 5 };
        \\    const one: usize = 1;
        \\    const h = Handle{ .ctx = null, .ptr = &one };
        \\    run(read, .{ h, &data });
        \\    return total;
        \\}
    ;
    try tests.checkSource(&s, byte_loan ++ consume, "start", 42);
    inline for (.{ "h.ptr", "bytes.ptr" }) |ptr| {
        try testing.expectError(error.UnsupportedBody, s.compile(byte_loan ++ "saved = @intFromPtr(" ++ ptr ++ ");" ++ consume, "start"));
        try tests.checkSource(&s, byte_loan ++ consume, "start", 42);
    }
    const mixed = head ++ erased ++
        \\const Input = struct { n: usize, bias: u8 };
        \\const Other = struct { n: usize, bias: u8 };
        \\fn apply(x: Input, factor: u8, dest: *usize) void { dest.* += x.n * factor + x.bias; }
    ++ start ++
        \\    var out: usize = 3;
        \\    const x:
    ;
    const invoke =
        \\ = .{ .n = 7, .bias = 4 };
        \\    run(apply, .{ x, 5, &out });
        \\    return out;
        \\}
    ;
    try tests.checkSource(&s, mixed ++ "Input" ++ invoke, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(mixed ++ "Other" ++ invoke, "start"));
    const tagged = head ++ erased ++
        \\const Input = union(enum) { n: usize, bias: u8 };
        \\const Other = union(enum) { n: usize, bias: u8 };
        \\fn apply(x: Input, dest: *usize) void {
        \\    dest.* += switch (x) { .n => |n| n, .bias => |b| 2 * b };
        \\}
    ++ start ++
        \\    var out: usize = 3;
        \\    const x:
    ;
    const send =
        \\ = .{ .n = 25 };
        \\    const y: Input = .{ .bias = 7 };
        \\    run(apply, .{ x, &out });
        \\    run(apply, .{ y, &out });
        \\    return out;
        \\}
    ;
    try tests.checkSource(&s, tagged ++ "Input" ++ send, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(tagged ++ "Other" ++ send, "start"));
    const factory = head ++ erased ++
        \\const Item = union(enum) { a: u8, b: u32 };
        \\const Other = union(enum) { a: u8, b: u32 };
        \\fn Queue(Elem: type) type {
        \\    return struct {
        \\        pub const Value = Elem;
        \\        n: usize,
        \\        fn bump(q: *@This()) void { q.n += 7; }
        \\    };
        \\}
        \\const Options = struct { port: u16, buf: ?*[8]u8 = null };
        \\fn update(q: *Queue(Item), opts: Options) void {
        \\    if (opts.port == 80) q.bump();
        \\}
        \\export fn start() usize {
        \\    var q = Queue(Item){ .n = 35 };
        \\    var buf: [8]u8 = undefined;
        \\    run(update, .{ &q, .{ .port = 80, .buf = &buf } });
        \\    return q.n;
        \\}
    ;
    try tests.checkSource(&s, factory, "start", 42);
    for ([_][2][]const u8{
        .{ "var q = Queue(Item)", "var q = Queue(Other)" },
        .{ "var q", "const q" },
    }) |edit| {
        const bad = try std.mem.replaceOwned(u8, testing.allocator, factory ++ "\x00", edit[0], edit[1]);
        defer testing.allocator.free(bad);
        try testing.expectError(error.TypeMismatch, s.compile(bad[0 .. bad.len - 1 :0], "start"));
    }
    const loan = head ++ erased ++
        \\const Handle = struct { ctx: *anyopaque };
        \\const Box = struct { n: usize };
        \\const Options = struct { bias: usize };
        \\var saved: usize = 0;
        \\fn read(h: Handle) usize {
        \\    const n: *usize = @ptrCast(@alignCast(h.ctx));
        \\    return n.*;
        \\}
        \\export fn start() usize {
        \\    var n: usize = 30;
        \\    var box = Box{ .n = 5 };
        \\    const h = Handle{ .ctx = &n };
        \\    const opts = Options{ .bias = 7 };
        \\    run(update, .{ h, &box, opts });
        \\    return box.n;
        \\}
        \\inline fn update(h: Handle, box: *Box, opts: Options) void {
        \\    box.n += read(h) + opts.bias;
    ;
    try tests.checkSource(&s, loan ++ "}", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.compile(loan ++ "saved = @intFromPtr(box); }", "start"));
    try tests.checkSource(&s, loan ++ "}", "start", 42);
    const leak = try std.mem.replaceOwned(u8, testing.allocator, loan ++ "}\x00", "return n.*;", "saved = @intFromPtr(h.ctx); return n.*;");
    defer testing.allocator.free(leak);
    try testing.expectError(error.UnsupportedBody, s.compile(leak[0 .. leak.len - 1 :0], "start"));
    try tests.checkSource(&s, head ++ erased ++ start ++
        \\    const Context = struct {
        \\        value: usize,
        \\        fn bump(self: *@This()) void { self.value += 7; }
        \\    };
        \\    var c: Context = .{ .value = 35 };
        \\    run(Context.bump, .{&c});
        \\    return c.value;
        \\}
    , "start", 42);
    const root = head ++ erased ++ start ++
        \\    const api = @import("api.zig");
        \\    const step = api.step;
        \\    const other = api.other;
        \\    const Context = struct {
        \\        value: usize,
        \\        fn bump(self: *@This()) void { self.value += step.n; }
        \\    };
        \\    const Other = struct {
        \\        value: usize,
        \\        fn bump(self: *@This()) void { self.value += other.n; }
        \\    };
        \\    var c: Context = .{ .value = 35 };
        \\    var d: Other = .{ .value = 1 };
        \\    run(Context.bump, .{&c});
        \\    run(
    ;
    const end =
        \\.bump, .{&d});
        \\    return c.value + d.value;
        \\}
    ;
    const api: Session.Source = .{ .path = "api.zig", .bytes =
        \\pub const Step = struct { n: usize };
        \\pub const step: Step = .{ .n = 7 };
        \\pub const other: Step = .{ .n = 11 };
    };
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root ++ "Other" ++ end }, api }, "start", 54);
    try testing.expectError(error.TypeMismatch, s.beginFiles(&.{ .{ .path = "root.zig", .bytes = root ++ "Context" ++ end }, api }, "start"));
}

test "a factory freezes tuples built from function parameters across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Args(comptime F: type) type {
        \\    const info = @typeInfo(F).@"fn";
        \\    var fields: [info.param_types.len]type = undefined;
        \\    inline for (info.param_types, 0..) |t, i| fields[i] = t.?;
        \\    return @Tuple(&fields);
        \\}
        \\export fn start() u16 {
        \\    const S = struct {
        \\        fn Box(comptime F: type) type {
        \\            const T = Args(F);
        \\            return struct { t: T };
        \\        }
        \\        const Flag = Box(fn (bool) void);
        \\        const Count = Box(fn (u16, u8) void);
        \\        const Some = Box(fn (?Flag) void);
        \\    };
        \\    var a: S.Some = undefined;
        \\    a.t[0] = null;
        \\    if (a.t[0] != null) return 1;
        \\    var b: S.Count = undefined;
        \\    b.t[0] = 320;
        \\    b.t[1] = 7;
        \\    return b.t[0]
    ;
    try tests.checkSource(&s, head ++ " + b.t[1]; }", "start", 327);
    try tests.checkSource(&s, head ++ " - b.t[1]; }", "start", 313);
}

test "a zero-argument factory returns the method, not the factory" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn make() fn (u8) u8 { comptime { return struct { fn add(x: u8) ";
    const tail = " { return x + 7; } }.add; } } export fn start() u8 { const f = make(); return f(35); }";
    try tests.checkSource(&s, head ++ "u8" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "u16" ++ tail, "start"));
}

test "comptime anytype checks array elements and anonymous fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn pick(comptime a: anytype) u8 { return a[0][1]; }
        \\fn field(comptime a: anytype) u8 { return a.n; }
    ;
    try tests.checkSource(&s, head ++ "export fn start() u8 { return pick(.{[_]u8{9, @sizeOf(u16)}}) + field(.{.n = @sizeOf([40]u8)}); }", "start", 42);
    const runtime = head ++ "export fn start() u8 { return use(42); } fn use(x: u8) u8 { return ";
    try testing.expectError(error.RuntimeArgument, s.compile(runtime ++ "pick(.{[_]u8{9, x}}); }", "start"));
    try testing.expectError(error.RuntimeArgument, s.compile(runtime ++ "field(.{.n = x}); }", "start"));
}

test "the target selects the convention of both an extern field and its method" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const builtin = @import("builtin");
        \\export fn start() u8 {
        \\    const S = extern struct {
        \\        f: *const fn () callconv(if (builtin.target.cpu.arch == .x86) .auto else .c) u8,
        \\        fn get()
    ;
    const tail = " u8 { return 42; } }; var s: S = undefined; s.f = S.get; return s.f(); }";
    try tests.checkSource(&s, head ++ " callconv(if (builtin.target.cpu.arch == .x86_64) .c else .auto)" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ tail, "start"));
}

test "a typed convention constant selects the Debug arm for ordinary functions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const std = @import("std");
        \\const builtin = @import("builtin");
        \\const choice: std.builtin.CallingConvention = switch (builtin.mode) {
        \\    .safe, .fast => .@"inline",
        \\    .debug, .small =>
    ;
    const function =
        \\, };
        \\fn plus(n: u8) callconv(choice) u8 { return n + 2; }
    ;
    const direct = function ++ "export fn start() u8 { return plus(40); }";
    const callback = function ++ "export fn start() u8 { const f: *const fn (u8) callconv(.c) u8 = &plus; return f(40); }";
    try tests.checkSource(&s, head ++ ".auto" ++ direct, "start", 42);
    try tests.checkSource(&s, head ++ ".c" ++ callback, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ ".auto" ++ callback, "start"));
    try testing.expectError(error.UnsupportedSignature, s.compile(head ++ ".bogus" ++ direct, "start"));
}

test "a convention switch reads the current constant before laying out an anonymous result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn wrap(x: u8) callconv(blk: {
        \\    const v: struct { key: u8 } = .{ .key = choice };
        \\    break :blk switch (v.key) { 3 => .c, else => .auto };
        \\}) struct { n: u8 } { return .{ .n = x + 2 }; }
        \\export fn start() u8 { return wrap(40).n; }
    ;
    try tests.checkSource(&s, "const choice = 4;" ++ source, "start", 42);
    try testing.expectError(error.UnsupportedSignature, s.compile("const choice = 3;" ++ source, "start"));
}

test "factory fields use the captured type's state specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Cell(comptime bias: u8) type {
        \\    return struct {
        \\        n: u8,
        \\        fn init(a: [2]u8, b: [3]u8) @This() {
        \\            return .{ .n = a[1] + b[2] + bias };
        \\        }
        \\    };
        \\}
        \\fn Model(comptime bias: u8) type {
        \\    return struct {
        \\        const State = Cell(bias);
        \\        const width = 2;
        \\        const height = 3;
        \\    };
        \\}
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const cols = T.width;
        \\        const rows = T.height;
        \\        state: T.
    ;
    const method =
        \\,
        \\        fn both(a: *const [cols]u8, b: *const [rows]u8) Self {
        \\            return .{ .state =
    ;
    const tail =
        \\.init(a.*, b.*) };
        \\        }
        \\        fn one(a: *const [cols]u8) Self {
        \\            return .{ .state = .init(a.*, @splat(0)) };
        \\        }
        \\    };
        \\}
        \\const A = Model(1);
        \\const B = Model(4);
        \\const First = Table(A);
        \\const Second = Table(B);
        \\export fn start() u8 {
        \\    const a = [2]u8{ 9, 5 };
        \\    const b = [3]u8{ 0, 1, 7 };
        \\    return First.both(&a, &b).state.n + Second.one(&a).state.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ "State" ++ method ++ "T.State" ++ tail, "start", 22);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "State" ++ method ++ "Cell(4)" ++ tail, "start"));
    try testing.expectError(error.MissingMember, s.compile(head ++ "Missing" ++ method ++ "T.State" ++ tail, "start"));
}

test "array elements use the sibling alias of an imported factory specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\pub fn Item(comptime count: comptime_int) type {
        \\    return struct {
        \\        const Self = @This();
        \\        data: [2]u8,
        \\        pub fn make(x: u8) Self { return .{ .data = @splat(x + count) }; }
        \\        pub fn plus(a: Self, b: Self) Self { return make(a.data[0] + b.data[0]); }
        \\    };
        \\}
    };
    const head =
        \\const lib = @import("lib.zig");
        \\fn Group(comptime size: u7) type {
        \\    return struct {
        \\        const Row = lib.Item(size);
        \\        rows: [3]Row,
        \\        fn init(x: u8) @This() {
        \\            const a = Row.make(x);
        \\            const b = Row.make(3);
        \\            const rows = [3]Row{ a.plus(b), b, lib.Item(
    ;
    const tail =
        \\).make(x) };
        \\            return .{ .rows = rows };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Group(2).init(5).rows[0].data[1]; }
    ;
    var root: Session.Source = .{ .path = "root.zig", .bytes = head ++ "2" ++ tail };
    try tests.checkFiles(&s, &.{ root, lib }, "start", 14);
    root.bytes = head ++ "3" ++ tail;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ root, lib }, "start"));
}

test "an imported factory has the same identity in a return type and a local annotation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\pub fn Box(comptime T: type) type {
        \\    return struct { n: T, pub const init: @This() = .{ .n = 42 }; };
        \\}
    };
    const head = "fn get() @import(\"lib.zig\").Box(u8) { const x: @import(\"lib.zig\").Box(";
    const tail = ") = .init; return x; } export fn start() u8 { return get().n; }";
    var root: Session.Source = .{ .path = "root.zig", .bytes = head ++ "u8" ++ tail };
    try tests.checkFiles(&s, &.{ root, lib }, "start", 42);
    root.bytes = head ++ "u16" ++ tail;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ root, lib }, "start"));
}

test "nested comptime calls read array length without capturing tuple storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum { a, b };
        \\const Row = struct { []const u8, E };
        \\fn quota(n: usize) usize { return 100 * n; }
        \\inline fn count(comptime rows: anytype) usize {
        \\    comptime {
        \\        @setEvalBranchQuota(quota(rows.len));
        \\        return rows.len;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const rows = [_]Row{ .{ "hi", .b }, .{ "x", .a } };
        \\    return @intCast(count(rows));
        \\}
    , "start", 2);
}

test "contextual comptime string lists retain order and edited bytes through forwarding" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn code(comptime names: []const []const u8) u8 {
        \\    if (names.len == 0) return 0;
        \\    return @intCast(names[0].len * 10 + names[1].len + names[1][1]);
        \\}
        \\fn forward(comptime names: []const []const u8) u8 { return code(names); }
    ;
    try tests.checkSource(&s, source ++
        \\export fn start() u8 { return forward(&.{ "x", "abc" }); }
    , "start", 111);
    try tests.checkSource(&s, source ++
        \\export fn start() u8 { return forward(&.{ "x", "azc" }); }
    , "start", 135);
    try tests.checkSource(&s, source ++
        \\export fn start() u8 { return forward(&.{}); }
    , "start", 0);
    try testing.expectError(error.RuntimeArgument, s.compile(source ++
        \\fn read(name: []const u8) u8 { return forward(&.{ name, "abc" }); }
        \\export fn start() u8 { return read("x"); }
    , "start"));
}

test "comptime string list length sizes the result array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn lengths(comptime names: []const []const u8) [names.len]u8 {
        \\    var out: [names.len]u8 = undefined;
        \\    inline for (names, 0..) |name, i| out[i] = @intCast(name.len);
        \\    return out;
        \\}
        \\export fn start() u8 {
        \\    const lens = lengths(&.{ "one", "", "seven" });
        \\    return lens[0] * 10 + lens[1] + lens[2];
        \\}
    , "start", 35);
}

test "comptime record slices keep distinct type fields across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Field = struct { name: [:0]const u8, ty: type };
        \\const fields: []const Field = &.{
        \\    .{ .name = "small", .ty = u8 },
        \\    .{ .name = "big", .ty =
    ;
    const suffix =
        \\ }, };
        \\fn size(comptime fs: []const Field) u8 {
        \\    return @sizeOf(fs[0].ty) * 10 + @sizeOf(fs[1].ty);
        \\}
        \\export fn start() u8 { return size(fields); }
    ;
    try tests.checkSource(&s, prefix ++ " u32" ++ suffix, "start", 14);
    try tests.checkSource(&s, prefix ++ " u16" ++ suffix, "start", 12);
}

test "comptime record slices check the nominal element even when empty" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Row = struct { T: type };
        \\const Other = struct { T: type };
        \\fn count(comptime rows: []const Row) u8 { return @intCast(rows.len); }
    ;
    try tests.checkSource(&s, source ++
        \\export fn start() u8 { return count(&.{.{ .T = u8 }}) + count(&.{}); }
    , "start", 1);
    try testing.expectError(error.TypeMismatch, s.compile(source ++
        \\const wrong: []const Other = &.{};
        \\export fn start() u8 { return count(wrong); }
    , "start"));
}

test "comptime record slices resolve defaults and type operands in their own files" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const schema = @import("schema.zig");
        \\const rows: []const schema.Row = &.{
        \\    .{ .T = []const schema.Code },
        \\    .{ .T = u64, .mode = .other, .weight = 7 },
        \\};
        \\export fn start() u8 { return schema.read(rows); }
        },
        .{ .path = "schema.zig", .bytes =
        \\pub const Code = enum(u4) { a, b };
        \\pub const Row = struct {
        \\    T: type, mode: Mode = .first, weight: u8 = 3,
        \\    pub const Mode = enum { first, other };
        \\};
        \\pub fn read(comptime rows: []const Row) u8 {
        \\    if (rows[0].mode != .first or rows[1].mode != .other) return 0;
        \\    return @sizeOf(rows[0].T) + rows[0].weight + rows[1].weight;
        \\}
        },
    }, "start", 26);
}

test "comptime record arrays capture strings and enum tags but reject runtime fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const E = enum { a, b };
        \\const Row = struct { []const u8, E };
        \\inline fn pick(comptime rows: anytype) u8 {
        \\    comptime {
        \\        return if (rows[0].@"1" == .b) rows[1].@"0"[0] else 0;
        \\    }
        \\}
    ;
    try tests.checkSource(&s, source ++
        \\export fn start() u8 {
        \\    const rows = [_]Row{ .{ "hi", .b }, .{ "x", .a } };
        \\    return pick(rows);
        \\}
    , "start", 'x');
    try tests.checkSource(&s, source ++
        \\fn read(rows: anytype) u8 { return rows[0].@"0"[1]; }
        \\export fn start() u8 {
        \\    const rows: []const Row = &.{ .{ "hi", .b }, .{ "x", .a } };
        \\    return pick(rows) - read(rows);
        \\}
    , "start", 'x' - 'i');
    try testing.expectError(error.RuntimeArgument, s.compile(source ++
        \\fn read(key: []const u8) u8 {
        \\    const rows = [_]Row{ .{ "hi", .b }, .{ key, .a } };
        \\    return pick(rows);
        \\}
        \\export fn start() u8 { return read("x"); }
    , "start"));
}

test "generic array arguments can borrow literal strings in records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { []const u8, u8 };
        \\fn read(rows: anytype) u8 { return rows[0].@"1" + rows[1].@"0"[1]; }
        \\export fn start() u8 {
        \\    const rows = [_]Row{ .{ "x", 7 }, .{ "ab", 3 } };
        \\    return read(rows);
        \\}
    , "start", 105);
}

test "comptime anytype accepts a named array copied from a string" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime a: anytype, i: usize) u8 { return a[i]; }
        \\export fn start() u8 {
        \\    const a: [3]u8 = "abc".*;
        \\    return read(a, 1);
        \\}
    , "start", 'b');
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\fn read(comptime a: anytype) u8 { return a[1]; }
        \\export fn start() u8 {
        \\    var x: u8 = 2;
        \\    _ = &x;
        \\    const a = [3]u8{1, x, 3};
        \\    return read(a);
        \\}
    , "start"));
}

test "an inferred tuple forwards an immutable array to a comptime parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(comptime bytes: anytype, i: usize) u8 { return bytes[i]; }
        \\fn read(args: anytype, i: usize) u8 { return pick(args[0], i); }
        \\fn forward(comptime a: anytype, i: usize) u8 { return read(.{a}, i); }
        \\export fn start() u8 {
        \\    const a: [3]u8 = "abc".*;
        \\    return forward(a, 1);
        \\}
    , "start", 'b');
}

test "comptime arrays keep distinct storage across calls and pointer offsets" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime a: anytype, i: usize) u16 {
        \\    const s: []const @typeInfo(@TypeOf(a)).array.child = &a;
        \\    if (&(s.ptr + i)[0] != &a[i]) return 0;
        \\    if (&(s.ptr + 2 - i)[0] != &s.ptr[1..][0]) return 0;
        \\    return s[i];
        \\}
        \\export fn start() u8 {
        \\    if (read([2]u16{7, 500}, 1) != 500) return 1;
        \\    if (read([2]u16{7, 501}, 1) != 501) return 2;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\fn head(comptime a: anytype) u8 { return a[0]; }
        \\export fn start() u8 { var x: u8 = 7; _ = &x; return head([1]u8{x}); }
    , "start"));
}

test "a reflected slice and pointer capture read both words at the same stride" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime a: anytype, index: usize) u128 {
        \\    var s: []const @typeInfo(@TypeOf(a)).array.child = undefined;
        \\    s = &a;
        \\    inline for (&a, 0..) |*ptr, i| {
        \\        if (&(s.ptr + i)[0] != ptr or s[i] != ptr.*) return 0;
        \\    }
        \\    return s.ptr[index];
        \\}
        \\export fn start() u8 {
        \\    if (read([2]u128{5, 0xfedcba98765432100000000000000005}, 1) != 0xfedcba98765432100000000000000005) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "local function computes parameter and result types from a captured vector type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Scalar(comptime T: type) type {
        \\    return switch (@typeInfo(T)) { .vector => |v| v.child, else => T };
        \\}
        \\fn run(comptime T: type, a: Scalar(T), b: Scalar(T)) Scalar(T) {
        \\    const rem = struct {
        \\        fn rem(x: Scalar(T), y: Scalar(T)) Scalar(T) { return @rem(x, y); }
        \\    }.rem;
        \\    return rem(a, b);
        \\}
        \\export fn start() u8 { return if (comptime run(@Vector(2, f32), -7.5, 4.0) == -3.5) 42 else 1; }
    , "start", 42);
}

test "dependent anyerror parameters accept payloads and propagate failures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime T: type, input: anyerror!T, comptime scale: T, expected: T) !void {
        \\    if (expected == 0) return error.Zero;
        \\    const x = try input;
        \\    if (x * scale != expected) return error.Wrong;
        \\}
        \\fn read(ok: bool) anyerror!i64 {
        \\    if (!ok) return error.Bad;
        \\    return -9;
        \\}
        \\export fn start() u8 {
        \\    check(i8, -7, -3, 21) catch return 1;
        \\    check(i64, 4294967296, -2, -8589934592) catch return 2;
        \\    check(i64, read(true), -3, 27) catch return 3;
        \\    check(i64, read(false), -3, 27) catch |err| return if (err == error.Bad) 42 else 4;
        \\    return 5;
        \\}
    , "start", 42);
}

test "anytype retains the reflected type of each argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn classify(info: anytype) u8 {
        \\    if (info == .@"struct") return 17;
        \\    return 3;
        \\}
        \\export fn start() u8 { return classify(@typeInfo(@TypeOf(.{}))) - classify(@typeInfo(u8)); }
    , "start", 14);
}

test "a callback captures the record pointer type without capturing its address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "*anyopaque", "*const anyopaque" }, 0..) |context, index| {
        const source =
            \\const Cell = struct { x: u32 };
        ++ "const Action = struct { ctx: " ++ context ++ ", call: *const fn(" ++ context ++ ", []u8) void };" ++
            \\fn make(pointer: anytype, comptime op: fn(@TypeOf(pointer), []u8) void) Action {
            \\    const Ptr = @TypeOf(pointer);
            \\    const Gen = struct {
        ++ "fn invoke(raw: " ++ context ++ ", buf: []u8) void {" ++
            \\            const ptr: Ptr = @ptrCast(@alignCast(raw));
            \\            op(ptr, buf);
            \\        }
            \\    };
            \\    return .{ .ctx = pointer, .call = Gen.invoke };
            \\}
            \\fn add(ptr: *Cell, buf: []u8) void { ptr.x += buf[0]; }
            \\export fn start() u32 {
            \\    var c: Cell = .{ .x = 5 };
            \\    const a = make(&c, add);
            \\    var buf = [_]u8{14};
            \\    a.call(a.ctx, &buf);
            \\    return c.x;
            \\}
        ;
        if (index == 0) try tests.checkSource(&s, source, "start", 19) else try testing.expectError(error.TypeMismatch, s.begin(source, "start"));
    }
}

test "a sibling factory result carries the address of the caller's field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Handle(comptime T: type, comptime op: fn (T, u32) void) type {
        \\    return struct {
        \\        ptr: T,
        \\        inline fn erase(self: *const @This()) Action {
        \\            return .{ .ctx = @ptrCast(&self.ptr), .call = invoke };
        \\        }
        \\        fn invoke(ctx: *const anyopaque, x: u32) void {
        \\            const slot: *const T = @ptrCast(@alignCast(ctx));
        \\            op(slot.*, x);
        \\        }
        \\    };
        \\}
        \\const Action = struct {
        \\    ctx: *const anyopaque,
        \\    call: *const fn (*const anyopaque, u32) void,
        \\    fn apply(a: Action, x: u32) void { a.call(a.ctx, x); }
        \\};
        \\const Cell = struct {
        \\    x: u32,
        \\    const H = Handle(*u32, add);
        \\    fn handle(c: *Cell) H {
    ;
    const tail =
        \\    }
        \\    fn add(p: *u32, x: u32) void { p.* += x; }
        \\};
        \\fn run() u32 {
        \\    var c: Cell = .{ .x = 5 };
        \\    const h = c.handle();
        \\    h.erase().apply(3);
        \\    h.erase().apply(11);
        \\    return c.x;
        \\}
        \\export fn start() u32 { return comptime run(); }
    ;
    const valid = head ++ "return .{ .ptr = &c.x };" ++ tail;
    try tests.checkSource(&s, valid, "start", 19);
    try testing.expectError(error.Uninitialized, s.begin(head ++ "c.x = undefined; return .{ .ptr = &c.x };" ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var copy = c.x; return .{ .ptr = &copy };" ++ tail, "start"));
    try tests.checkSource(&s, valid, "start", 19);
}

test "factory methods borrow a record slot but pop an independent value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const stack =
        \\const Item = struct { a: u32, b: u32 };
        \\fn Stack(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        items: []T,
        \\        fn push(self: *Self) !*T {
        \\            if (self.items.len != 0) return error.Full;
        \\            self.items.len += 1;
        \\            return &self.items[0];
        \\        }
        \\        fn pop(self: *Self) ?T {
        \\            if (self.items.len == 0) return null;
        \\            const val = self.items[0];
        \\            self.items[0] = undefined;
        \\            self.items.len -= 1;
        \\            return val;
        \\        }
        \\    };
        \\}
    ;
    const setup =
        \\    var data = [_]Item{ .{ .a = 4, .b = 10 } };
        \\    var list: Stack(Item) = .{ .items = data[0..0] };
    ;
    try tests.checkSource(&s, stack ++ "export fn answer() u32 {" ++ setup ++
        \\    const x = list.push() catch return 1;
        \\    x.a = 9;
        \\    const val = list.pop() orelse return 1;
        \\    return val.a + val.b;
        \\}
    , "answer", 19);
    try testing.expectError(error.UnsupportedBody, s.begin(stack ++ "fn leak() !*Item {" ++ setup ++
        \\    const p = try list.push();
        \\    return p;
        \\}
        \\export fn answer() u32 { const p = leak() catch return 0; return p.a; }
    , "answer"));
}

test "a generic method borrows a pointer field through an incomplete receiver" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Reader = struct {
        \\    n: u32,
        \\    fn take(r: *Reader, comptime T: type, x: T) T {
        \\        r.n += x;
        \\        return r.n;
        \\    }
        \\};
        \\const Box = struct { input: *
    ;
    const tail =
        \\Reader, mode: @import("mode.zig").Mode };
        \\fn make(r: *Reader) Box { return .{ .input = r, .mode = .a }; }
        \\fn run(b: *Box, n: u32) u32 {
        \\    const in = b.input;
        \\    return in.take(u32, n);
        \\}
        \\export fn start() u32 {
        \\    var r: Reader = .{ .n = 17 };
        \\    var b = make(&r);
        \\    const x = run(&b, 25);
        \\    if (x != r.n) return 0;
        \\    return x;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ tail },
        .{ .path = "mode.zig", .bytes = "pub const Mode = enum { a, b };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "const " ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ tail;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "factory pointer field addresses and generic methods share storage across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        pad: u32,
        \\        raw: T,
        \\        fn load(self: *const @This(), comptime acquire: bool) T {
        \\            if (!acquire) return 0;
        \\            return @atomicLoad(T, &self.raw, .acquire);
        \\        }
        \\    };
        \\}
        \\fn store(p: *u32, x: u32) void { p.* = x; }
        \\fn read(p: *const u32, timeout: ?u64) u32 {
        \\    if (timeout) |n| return if (n == 0x100000001) p.* else 2;
        \\    return 11;
        \\}
        \\fn wait(a: *Cell(u32), b: *Cell(u32), enabled: bool, ns: u64) u32 {
        \\    const before = read(&a.raw,
    ;
    const suffix =
        \\    return before + a.load(true);
        \\}
        \\export fn start() u8 {
        \\    var a: Cell(u32) = .{ .pad = 1, .raw = 7 };
        \\    var b: Cell(u32) = .{ .pad = 2, .raw = 9 };
        \\    if (wait(&a, &b, false, 0) != 18) return 1;
        \\    return @intCast(wait(&a, &a, true, 0x100000001));
        \\}
    ;
    const original = prefix ++ "if (enabled) ns else null); store(&b.raw, 31);" ++ suffix;
    const edited = prefix ++ "if (!enabled) null else ns); store(&b.raw, 41);" ++ suffix;
    try tests.checkSource(&s, original, "start", 38);
    try tests.checkSource(&s, edited, "start", 48);
    try tests.checkSource(&s, original, "start", 38);
}

test "factory specializations distinguish nested records with the same leaf name" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const A = struct { const Item = struct { x: u64, y: u8 }; };
        \\fn Size(comptime T: type) type {
        \\    return struct { fn bytes() usize { return @sizeOf(T); } };
        \\}
        \\export fn start() usize { return Size(A.Item).bytes() + Size(B.Item).bytes(); }
        \\const B = struct { const Item = struct { x:
    ;
    try tests.checkSource(&s, source ++ "u16 }; };", "start", 18);
    try tests.checkSource(&s, source ++ "u32 }; };", "start", 20);
}

test "a direct table field keeps forwarded type arguments and their checks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const probe =
        \\const tables = @import("tables.zig");
        \\fn offset(bytes: []u8) usize {
        \\    const p: *Cache = @ptrCast(@alignCast(bytes));
        \\    return @intFromPtr(&p.version) - @intFromPtr(p);
        \\}
        \\export fn start() usize {
        \\    var buf: [64]u8 align(8) = undefined;
        \\    return offset(&buf);
        \\}
    ;
    const root = probe ++ "const Cache = struct { table: tables.auto(u64, Entry), version: u16 };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "const Entry = struct { line: u32 };" },
        .{ .path = "tables.zig", .bytes =
        \\pub fn auto(comptime K: type, comptime V: type) type {
        \\    return struct { key: K, value: V };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 16);
    files[1].bytes =
        \\pub fn auto(comptime K: type, comptime V: type) type {
        \\    return custom(K, V, 80);
        \\}
        \\fn custom(comptime K: type, comptime V: type, comptime limit: u64) type {
        \\    if (limit >= 100) @compileError("bad limit");
        \\    return struct {
        \\        key: K, value: V,
        \\        const Pair = struct { k: K, v: V };
        \\        comptime { _ = @as(Pair, undefined); }
        \\    };
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 16);
    files[0].bytes = probe ++ "const Cache = struct { table: tables.auto(u32, []const u8), version: u16 };";
    try tests.checkFiles(&s, &files, "start", 24);
    files[0].bytes = root ++ "const Entry = struct { line: u64, column: u64 };";
    try tests.checkFiles(&s, &files, "start", 24);
    files[0].bytes = root ++ "const Entry = struct { line: u32, comptime { @compileError(\"bad entry\"); } };";
    try testing.expectError(error.ComptimeError, s.beginFiles(&files, "start"));
}

test "a factory field alias can call an imported type factory" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const tables = @import("tables.zig");
        \\fn Cache(comptime T: type) type {
        \\    return struct {
        \\        table: Table,
        \\        const Table = tables.make(T);
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const c = Cache(u16){ .table = .{ .index = 513 } };
        \\    return @intCast(c.table.index >> 3);
        \\}
        },
        .{ .path = "tables.zig", .bytes = "pub fn make(comptime T: type) type { return struct { index: T }; }" },
    }, "start", 64);
}

test "a sibling table alias follows the returned factory's field namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const tables = @import("tables.zig");
        \\const Cache = struct {
        \\    table: Table,
        \\    version: u16,
        \\    const Table = tables.auto(u64, Entry);
        \\    const Entry = struct { line: u32 };
        \\};
        \\fn make() Cache {
        \\    return .{ .table = .{ .entries = undefined, .index = 17 }, .version = 42 };
        \\}
        \\fn offset(bytes: []u8) usize {
        \\    const p: *Cache = @ptrCast(@alignCast(bytes));
        \\    return @intFromPtr(&p.version) - @intFromPtr(p);
        \\}
        \\export fn start() usize {
        \\    var t: Cache.Table = .{};
        \\    t.entries.len += 3;
        \\    if (t.entries.len != 8 or t.index != 11) return 1;
        \\    const c = make();
        \\    if (c.table.index != 17 or c.version != 42) return 0;
        \\    var buf: [64]u8 align(8) = undefined;
        \\    return offset(&buf);
        \\}
        },
        .{ .path = "tables.zig", .bytes =
        \\const storage = @import("storage.zig");
        \\pub fn auto(comptime K: type, comptime V: type) type {
        \\    return custom(K, V);
        \\}
        \\fn custom(comptime K: type, comptime V: type) type {
        \\    return struct {
        \\        entries: List = .{},
        \\        index: usize = 11,
        \\        const Data = struct { key: K, value: V };
        \\        const List = storage.list(Data);
        \\    };
        \\}
        },
        .{ .path = "storage.zig", .bytes =
        \\pub fn list(comptime T: type) type {
        \\    return struct { bytes: [*]u8 = undefined, len: usize = 5, pub const Element = T; };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 24);
}

test "a nested view returns its outer factory's record with specialized fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const tables = @import("tables.zig");
        \\const Map = struct {
        \\    const Table = tables.Table([]const u8, []const u8, false);
        \\    table: Table,
        \\};
        \\export fn start() u8 {
        \\    const map = Map{ .table = .{ .entries = .{ .len = 2 } } };
        \\    return map.table.read();
        \\}
        },
        .{ .path = "tables.zig", .bytes =
        \\const storage = @import("storage.zig");
        \\pub fn Table(comptime K: type, comptime V: type, comptime store_hash: bool) type {
        \\    return struct {
        \\        const Hash = if (store_hash) u32 else void;
        \\        const Data = struct { hash: Hash, key: K, value: V };
        \\        const Items = storage.List(Data);
        \\        entries: Items,
        \\        pub fn read(self: @This()) u8 {
        \\            const item = self.entries.get();
        \\            if (item.value.len != 3 or item.key.len != 2) return 0;
        \\            return item.key[1];
        \\        }
        \\    };
        \\}
        },
        .{ .path = "storage.zig", .bytes =
        \\pub fn List(comptime T: type) type {
        \\    return struct {
        \\        len: usize,
        \\        const View = struct {
        \\            len: usize,
        \\            fn get(self: View) T {
        \\                return .{ .hash = {}, .key = "x*"[0..self.len], .value = "xyz" };
        \\            }
        \\        };
        \\        fn view(self: @This()) View { return .{ .len = self.len }; }
        \\        pub fn get(self: @This()) T { return self.view().get(); }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "sibling table methods follow the returned declaration and its captures across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const tables = @import("tables.zig");
        \\const A = struct {
        \\    table: Table,
        \\    const Table = tables.auto(u64, Entry);
        \\    const Entry = struct { line: u32 };
        \\};
        \\fn clear(bytes: []u8) usize {
        \\    const a: *A = @ptrCast(@alignCast(bytes));
        \\    const b: *B = @ptrCast(@alignCast(bytes));
        \\    var n: usize = 0;
        \\    a.table.deinit(&n);
        \\    b.table.deinit(&n);
        \\    return n;
        \\}
        \\export fn start() usize {
        \\    var buf: [64]u8 align(8) = undefined;
        \\    return clear(&buf);
        \\}
        \\const B = struct {
        \\    table: Table,
        \\    const Table = tables.auto(u64, Entry);
        \\    const Entry = struct { line:
    ;
    const tables =
        \\pub fn auto(comptime K: type, comptime V: type) type {
        \\    return custom(K, V);
        \\}
        \\fn custom(comptime K: type, comptime V: type) type {
        \\    return struct {
        \\        index: usize,
        \\        entries: List,
        \\        const Data = struct { key: K, value: V };
        \\        const List = @import("storage.zig").list(Data);
        \\        const Self = @This();
        \\        pub fn deinit(self: *Self, out: *usize) void {
        \\            self.entries.deinit(out);
        \\            self.* = undefined;
        \\            out.* += @sizeOf(K) + @sizeOf(V)
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "u16 }; };" },
        .{ .path = "tables.zig", .bytes = tables ++ "; } }; }" },
        .{ .path = "storage.zig", .bytes =
        \\pub fn list(comptime T: type) type {
        \\    return struct {
        \\        bytes: [*]u8,
        \\        len: usize,
        \\        pub const Element = T;
        \\        pub fn deinit(self: *@This(), out: *usize) void {
        \\            inline for (@typeInfo(T).@"struct".field_types) |Field| out.* += @sizeOf(Field);
        \\            const Key = @FieldType(T, "key");
        \\            const Value = @FieldType(T, "value");
        \\            out.* += @sizeOf(Key) + 2 * @sizeOf(Value);
        \\            self.* = undefined;
        \\        }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 72);
    // Each list uses the same Data declaration but captures a different V.
    var methods: usize = 0;
    for (s.committed.?.units.keys(), s.committed.?.units.values()) |key, unit| {
        if (!std.mem.endsWith(u8, key, ":deinit")) continue;
        try testing.expect(unit.evaluated);
        methods += 1;
    }
    try testing.expectEqual(4, methods);
    files[0].bytes = root ++ "u8 }; };";
    try tests.checkFiles(&s, &files, "start", 68);
    files[1].bytes = tables ++ " + 3; } }; }";
    try tests.checkFiles(&s, &files, "start", 74);
}

test "a computed slice child determines the return type and preserves the caller's storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Child(comptime wide: bool) type { return if (wide) u16 else u8; }
        \\fn view(comptime wide: bool, data: []u16) []Child(wide) { return data; }
        \\export fn start() u16 {
        \\    var arr = [_]u16{ 8, 513 };
        \\    const xs = view(
    ;
    const tail =
        \\, &arr);
        \\    xs[0] = xs[1];
        \\    return arr[0];
        \\}
    ;
    try tests.checkSource(&s, head ++ "true" ++ tail, "start", 513);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "false" ++ tail, "start"));
}

test "factory methods distinguish captured comptime integers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Offset(comptime base: usize, comptime delta: comptime_int) type {
        \\    return struct {
        \\        fn value() u8 { return base + delta; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    return Offset(10, 2).value() + Offset(10,
    ;
    try tests.checkSource(&s, source ++ "3).value(); }", "start", 25);
    try tests.checkSource(&s, source ++ "7).value(); }", "start", 29);
}

test "a factory method returns its sibling array alias at the specialized length" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Table(comptime n: comptime_int) type {
        \\    return struct {
        \\        const Row = [2 * n]u8;
        \\        fn make() Row { return @splat(7); }
        \\    };
        \\}
        \\export fn start() u8 { const row = Table(
    ;
    const end = ").make(); return @intCast(row[5] + row.len); }";
    try tests.checkSource(&s, source ++ "3" ++ end, "start", 13);
    try tests.checkSource(&s, source ++ "5" ++ end, "start", 17);
    try testing.expectError(error.IndexOutOfBounds, s.begin(source ++ "2" ++ end, "start"));
}

test "optional typeof a many pointer preserves alignment and stride" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn advance(ptr: anytype, n: usize) ?@TypeOf(ptr) {
        \\    if (n == 0) return null;
        \\    return @alignCast(ptr + n);
        \\}
        \\export fn start() usize {
        \\    const ptr: [*]align(8) const u16 = @ptrFromInt(32);
        \\    if (advance(ptr, 0) != null) return 1;
        \\    const next: [*]align(8) const u16 = advance(ptr,
    ;
    const end = ").?; return @intFromPtr(next); }";
    try tests.checkSource(&s, source ++ "4" ++ end, "start", 40);
    const image = try s.compile(source ++ "3" ++ end, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .signal = .ILL });
}

test "an anytype borrow divides the caller's wide integer in place" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn digits(buf: []u8, x: anytype, count: usize) void {
        \\    var i: usize = 0;
        \\    while (i < count) : (i += 1) {
        \\        buf[count - i - 1] = '0' + @as(u8, @intCast(x.* % 10));
        \\        x.* /= 10;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var x: u128 = 0xfedcba98765432100123456789abcdef;
        \\    var buf: [3]u8 = undefined;
        \\    digits(&buf, &x,
    ;
    const tail =
        \\);
        \\    if (buf[0] != '4' or buf[1] != '1' or buf[2] != '5') return 1;
        \\    if (x != 338770000845734292516042252062085074) return 2;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, head ++ "4" ++ tail, "start", error.OutOfBounds);
    try tests.checkSource(&s, head ++ "3" ++ tail, "start", 42);
}

test "a comptime namespace selects constants, table rows and a file function alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const offset = 1;
        \\const rows: [3][2]u64 = .{ .{ 0, 9 }, .{ 7, 3 }, .{ 0x8000000000000000, 42 } };
        \\fn combine(pair: [2]u64) u64 { return pair[0] + pair[1]; }
        \\const Tables = struct {
        \\    const bias = offset;
        \\    const add = combine;
        \\    fn get(i: u32) [2]u64 { return rows[i]; }
        \\};
        \\fn lookup(comptime tables: anytype, i: u32) u64 {
        \\    const pair = tables.get(i + tables.bias);
        \\    return tables.add(pair);
        \\}
        \\export fn start() u8 {
        \\    const t = &Tables;
        \\    if (lookup(t, 0) != 10 or lookup(t, 1) != 0x800000000000002a) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a factory record parameter can be copied and replaced without changing the input" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Decimal(comptime T: type) type { return struct { m: T, e: i32 }; }
        \\fn make(comptime T: type, n: T) Decimal(T) { return .{ .m = n, .e = -2 }; }
        \\fn read(comptime T: type, input: Decimal(T), replace: bool) T {
        \\    var d = input;
        \\    if (replace) d = make(T, 30);
        \\    return input.m + d.m;
        \\}
        \\export fn start() u8 {
        \\    const d = make(u64, 12);
        \\    if (read(u64, d, false) != 24 or read(u64, d, true) != 42) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a returned factory member resolves after the evaluation arena is gone" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Box(comptime V: type) type {
        \\    return struct {
        \\        const Inner = struct { vals: [*]const V, n: u8 };
        \\        inner: *const Inner,
        \\        inline fn make() @This() {
        \\            comptime {
        \\                const names = @typeInfo(V).@"enum".field_names;
        \\                var work: [names.len]V = undefined;
        \\                for (&work, @typeInfo(V).@"enum".field_values) |*x, i| x.* = @fromBackingInt(@intCast(i));
        \\                const final = work;
        \\                var result: @This() = undefined;
        \\                result.inner = &.{ .vals = &final, .n = 7 };
        \\                return result;
        \\            }
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const E =
    ;
    const end =
        \\    const x = Box(E).make();
        \\    return x.inner.n + @as(u8, @backingInt(x.inner.vals[0]));
        \\}
    ;
    try tests.checkSource(&s, source ++ "@Enum(u8, .exhaustive, &.{\"red\"}, &.{5});" ++ end, "start", 12);
    try tests.checkSource(&s, source ++ "@Enum(u0, .exhaustive, &.{\"red\"}, &.{0});" ++ end, "start", 7);
    try tests.checkSource(&s, source ++ "@Enum(u8, .exhaustive, &.{\"red\"}, &.{9});" ++ end, "start", 16);
}

test "forwarded factory members keep their method scope and the comptime caller's storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn change(ctx: anytype) void { mutate(ctx); }
        \\fn mutate(ctx: anytype) void { if (ctx.longer(1, 0)) ctx.move(0, 1); }
        \\fn Box(comptime V: type) type {
        \\    return struct {
        \\        const Context = struct {
        \\            keys: [][]const u8,
        \\            vals: []V,
        \\            pub fn longer(c: @This(), a: usize, b: usize) bool { return c.keys[a].len > c.keys[b].len; }
        \\            pub fn move(c: @This(), a: usize, b: usize) void { c.vals[a] = c.vals[b]; }
        \\        };
        \\        inline fn read() u8 {
        \\            comptime {
        \\                const names = @typeInfo(V).@"enum".field_names;
        \\                var keys: [names.len][]const u8 = names[0..names.len].*;
        \\                var vals: [names.len]V = undefined;
        \\                for (&vals, @typeInfo(V).@"enum".field_values) |*x, i| x.* = @fromBackingInt(@intCast(i));
        \\                change(Context{ .keys = &keys, .vals = &vals });
        \\                return @backingInt(vals[0]);
        \\            }
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { const E = @Enum(u8, .exhaustive,
    ;
    const end = ", &.{3, 7, 12}); return Box(E).read(); }";
    try tests.checkSource(&s, source ++ " &.{\"red\", \"green\", \"blue\"}" ++ end, "start", 7);
    try tests.checkSource(&s, source ++ " &.{\"green\", \"red\", \"blue\"}" ++ end, "start", 3);
}

test "inline signatures use known arguments without specializing ordinary runtime calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn pick(small: bool, n: if (small) u8 else u16) if (small) bool else u32 {
        \\    if (small) return n == 7 else return n * 10;
        \\}
    ;
    try tests.checkSource(&s, "inline " ++ source ++
        \\export fn start() u32 {
        \\    if (!pick(true, 7)) return 0;
        \\    return pick(false, 300);
        \\}
    , "start", 3000);
    try tests.checkSource(&s, source ++
        \\export fn start() u32 { return @call(.always_inline, pick, .{ false, 400 }); }
    , "start", 4000);
    try testing.expectError(error.RuntimeArgument, s.begin(source ++ "export fn start() u32 { return pick(false, 300); }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin("inline " ++ source ++ "export fn start() u32 { var flag = false; _ = &flag; return pick(flag, 300); }", "start"));
}

test "only the inline result type runs in the helper's comptime context" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u16 {
        \\    const S = struct {
        \\        inline fn requireKnown(x: anytype) @TypeOf(x) {
        \\            if (!@inComptime()) comptime unreachable;
        \\            return x;
        \\        }
        \\        inline fn widen(x: anytype) requireKnown(u16) {
        \\            if (@inComptime()) return 0;
        \\            return x;
        \\        }
        \\    };
        \\    return S.widen(513);
        \\}
    , "start", 513);
}

test "comptime array results freeze bytes without accepting runtime dimensions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn bytes(n: u32) [3]u8 {
        \\    const a: [n]u8 = .{ 7, 11 };
        \\    const b: [1]u8 = .{13};
        \\    return a ++ b;
        \\}
        \\export fn start() u8 { const a =
    ;
    const tail = " bytes(2); return a[1] * 2 + a[2]; }";
    try tests.checkSource(&s, source ++ " comptime" ++ tail, "start", 35);
    try testing.expectError(error.RuntimeArgument, s.begin(source ++ tail, "start"));
}

test "generic slice results resolve a fixed record child in the declaring namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = extern struct { x: u32 };
        \\fn read(data: anytype) []const Row { return data; }
        \\export fn start() u32 {
        \\    var arr = [_]Row{.{ .x = 3 }, .{ .x = 513 }};
        \\    const slice: []Row = &arr;
        \\    return read(slice)[1].x;
        \\}
    , "start", 513);
}

test "a computed slice child keeps the nominal identity of a reflected record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Row = struct { x: u32 };
        \\const Other = struct { x: u32 };
        \\const Schema = struct { cost:
    ;
    const tail =
        \\ };
        \\fn Child(comptime T: type) type { return @FieldType(T, "cost"); }
        \\fn read(comptime T: type, data: anytype) []Child(T) { return data; }
        \\export fn start() u32 {
        \\    var arr = [_]Row{.{ .x = 3 }, .{ .x = 513 }};
        \\    const slice: []Row = &arr;
        \\    const xs = read(Schema, slice);
        \\    return xs[1].x;
        \\}
    ;
    try tests.checkSource(&s, head ++ "Row" ++ tail, "start", 513);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
}

test "aligned byte pointers borrow a generic record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { x: u32 };
        \\fn put(comptime T: type, bytes: [*]align(4) u8) void {
        \\    const ptr: *align(@alignOf(T)) T = @ptrCast(bytes);
        \\    ptr.x = 513;
        \\}
        \\export fn start() u32 {
        \\    var bytes: [4]u8 align(4) = @splat(0);
        \\    put(Row, &bytes);
        \\    return bytes[0] + @as(u32, bytes[1]) * 256;
        \\}
    , "start", 513);
}

test "field type follows a factory's captured type through a type argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Row(comptime K: type) type { return struct { key: K }; }
        \\fn Child(comptime T: type) type { return @FieldType(T, "key"); }
        \\export fn start() usize { return @sizeOf(Child(Row(
    ;
    try tests.checkSource(&s, head ++ "[]const u8))); }", "start", 16);
    try tests.checkSource(&s, head ++ "u32))); }", "start", 4);
    try tests.checkSource(&s, "const Value = union(enum) { none, n: u64 };" ++ head ++ "Value))); }", "start", 16);
    try tests.checkSource(&s,
        \\fn Row(comptime K: type) type { return struct { key: K }; }
        \\fn width(comptime T: type) usize {
        \\    const fields = @typeInfo(T).@"struct".field_types;
        \\    return @sizeOf(fields[0]);
        \\}
        \\export fn start() usize { return width(Row(u32)) + width(Row([]const u8)); }
    , "start", 20);
}

test "field type resolves an alias in the declaring parent factory" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Child(comptime T: type) type { return @FieldType(T, "hash"); }
        \\fn Table(comptime enabled: bool) type {
        \\    return struct {
        \\        const Hash = if (enabled) u32 else void;
        \\        const Data = struct { hash: Hash };
        \\        fn width() usize { return @sizeOf(Child(Data)); }
        \\    };
        \\}
        \\export fn start() usize { return Table(
    ;
    try tests.checkSource(&s, head ++ "true).width(); }", "start", 4);
    try tests.checkSource(&s, head ++ "false).width(); }", "start", 0);
}

test "a computed mutable slice checks the identity of a tagged union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Value = union(enum) { n: u64, none };
        \\const Other = union(enum) { n: u64, none };
        \\var words = [_]u64{ 9, 0, 42, 0 };
        \\fn Child(comptime T: type) type { return @FieldType(T, "key"); }
        \\fn read(comptime T: type) []Child(T) {
        \\    const bytes: [*]u8 = @ptrCast(&words);
        \\    const ptr: [*]Value = @ptrCast(@alignCast(bytes));
        \\    return ptr[0..2];
        \\}
        \\export fn start() u64 { const ptr = &read(struct { key:
    ;
    const tail = " })[1]; return ptr.n; }";
    try tests.checkSource(&s, head ++ "Value" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "Value }).ptr[1]; return ptr.n; }", "start", 42);
}

test "a file alias used inside its row type diagnoses a missing comptime field at the argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const lib = @import("lib.zig");
        \\const Store = lib.Store(Row);
        \\export fn start() usize { var s = Store{}; return Row.read(&s); }
        \\const Row = struct {
        \\    x: u32, y: i32,
        \\    fn read(s: *Store) usize { return s.get(.
    ;
    const end = "); } };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "y" ++ end },
        .{ .path = "lib.zig", .bytes =
        \\fn Keys(comptime T: type) type {
        \\    return @Enum(u1, .exhaustive, @typeInfo(T).@"struct".field_names, &.{0, 1});
        \\}
        \\pub fn Store(comptime T: type) type {
        \\    return struct {
        \\        n: usize = 41,
        \\        const Self = @This();
        \\        const Key = Keys(T);
        \\        comptime { if (@sizeOf(usize) < 4) @compileError("small"); }
        \\        pub fn get(self: Self, comptime key: Key) usize { return self.n + @backingInt(key); }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "z" ++ end;
    try testing.expectError(error.MissingMember, s.beginFiles(&files, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("enum 'lib.Keys(root.Row)' has no member named 'z'", d.reason.lowering);
    try testing.expectEqualStrings(".z", files[0].bytes[d.span.start..d.span.end]);
    try testing.expectEqual(1, d.notes.len);
    try testing.expectEqualStrings("lib.zig", d.notes[0].file.?);
    try testing.expectEqualStrings("enum declared here", d.notes[0].message);
}

test "a qualified factory enum tag follows the imported row's field order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "pub const Rows = @import(\"lib.zig\").Table(struct { ";
    const tail = " });";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Rows = @import("rows.zig").Rows;
        \\export fn start() u8 { return @backingInt(Rows.Field.cost); }
        },
        .{ .path = "rows.zig", .bytes = head ++ "id: u64, cost: u32" ++ tail },
        .{ .path = "lib.zig", .bytes =
        \\fn Fields(comptime T: type) type { return @Enum(u8, .exhaustive, @typeInfo(T).@"struct".field_names, &.{3, 7}); }
        \\pub fn Table(comptime T: type) type { return struct { pub const Field = Fields(T); }; }
        },
    };
    try tests.checkFiles(&s, &files, "start", 7);
    files[1].bytes = head ++ "cost: u32, id: u64" ++ tail;
    try tests.checkFiles(&s, &files, "start", 3);
}

test "a factory method's comptime enum follows the captured struct's field order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const lib = @import(\"lib.zig\"); const State = struct { table: lib.Table(struct { ";
    const tail =
        \\ }) };
        \\fn run(state: *State) u8 {
        \\    state.table.set(41);
        \\    var data = [_]u32{ 3, 513 };
        \\    const xs = state.table.read(.cost, &data);
        \\    return @intCast(xs[1]);
        \\}
        \\export fn start() u8 { var state: State = undefined; return run(&state); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "id: u64, cost: u32" ++ tail },
        .{ .path = "lib.zig", .bytes =
        \\fn Fields(comptime T: type) type { return @Enum(u1, .exhaustive, @typeInfo(T).@"struct".field_names, &.{0, 1}); }
        \\pub fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        n: u8,
        \\        const Elem = switch (@typeInfo(T)) { .@"struct" => T, else => @compileError("expected struct") };
        \\        const Field = Fields(Elem);
        \\        pub fn set(self: *Self, value: u8) void {
        \\            const field = @as(Field, @fromBackingInt(@intCast(1)));
        \\            self.n = value + @backingInt(field);
        \\        }
        \\        fn Child(comptime field: Field) type { return @FieldType(Elem, @tagName(field)); }
        \\        pub fn read(self: Self, comptime field: Field, data: []u32) []Child(field) {
        \\            data[1] = self.n + @backingInt(field);
        \\            return data;
        \\        }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 43);
    files[0].bytes = head ++ "cost: u32, id: u64" ++ tail;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a nested method captures the parent factory's enum and slice element helper across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const lib = @import("lib.zig");
        \\const Row = struct { n: u32 };
        \\const State = struct { table: lib.Table(struct {
    ;
    const tail =
        \\ }) };
        \\fn run(state: *State) u8 {
        \\    var data = [_]u32{ 3, 513 };
        \\    const xs = state.table.column(.cost, &data);
        \\    return @intCast(data[1] + xs.len);
        \\}
        \\export fn start() u8 { var state: State = undefined; return run(&state); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "id: u64, cost: Row" ++ tail },
        .{ .path = "lib.zig", .bytes =
        \\fn Fields(comptime T: type) type { return @Enum(u1, .exhaustive, @typeInfo(T).@"struct".field_names, &.{0, 1}); }
        \\pub fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        n: u8,
        \\        const Elem = switch (@typeInfo(T)) { .@"struct" => T, else => @compileError("expected struct") };
        \\        const Field = Fields(Elem);
        \\        fn Child(comptime field: Field) type { return @FieldType(Elem, @tagName(field)); }
        \\        pub fn view(self: *Self) View { self.n = 41; return .{ .n = self.n }; }
        \\        pub fn column(self: *Self, comptime field: Field, data: []u32) []Child(field) {
        \\            return self.view().read(field, data);
        \\        }
        \\        pub const View = struct {
        \\            n: u8,
        \\            pub fn read(self: View, comptime field: Field, data: []u32) []Child(field) {
        \\                const F = Child(field);
        \\                data[1] = self.n + @backingInt(field) + @sizeOf(F);
        \\                return &[_]F{};
        \\            }
        \\        };
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 46);
    files[0].bytes = head ++ "cost: Row, id: u64" ++ tail;
    try tests.checkFiles(&s, &files, "start", 45);
    files[0].bytes = head ++ "cost: u16, id: u64" ++ tail;
    try tests.checkFiles(&s, &files, "start", 43);
}

test "a nested column recovers plain and borrowed records from a copied pointer table" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const plain =
        \\const lib = @import("lib.zig");
        \\const Row = struct { line: u32, n: u32, file: u32 };
    ;
    const types =
        \\const lib = @import("lib.zig");
        \\const Row = struct { data: []const u8, n: u32, kind: enum { a, b } };
    ;
    const storage =
        \\    var data: [2]Row = undefined;
        \\    data[1].n = 37;
    ;
    const bytes = "const bytes: [*]u8 = @ptrCast(&data);";
    const run = types ++ "fn run(state: *State) u8 {" ++ storage;
    const read =
        \\    const xs = state.table.column(.cost, bytes);
        \\    xs[1].n += 4;
        \\    return @intCast(data[1].n + xs.len + state.table.n);
        \\}
        \\export fn start() u8 { var state: State = undefined; return run(&state); }
    ;
    const state = "const State = struct { table: lib.Table(struct {";
    const edited = state ++ "cost: Row, id: u64 }) };";
    const head =
        \\fn Fields(comptime T: type) type { return @Enum(u1, .exhaustive, @typeInfo(T).@"struct".field_names, &.{0, 1}); }
        \\pub fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        n: usize,
        \\        const Elem = switch (@typeInfo(T)) { .@"struct" => T, else => @compileError("expected struct") };
        \\        const Field = Fields(Elem);
        \\        fn Child(comptime field: Field) type { return @FieldType(Elem, @tagName(field)); }
        \\        pub fn column(self: *Self, comptime field: Field, data: [*]u8) []Child(field) {
        \\            self.n = @backingInt(field);
        \\            var v: View = .{ .ptrs = undefined, .len = 2 };
        \\            v.ptrs[@backingInt(field)] = data;
        \\            return v.read(field);
        \\        }
        \\        pub const View = struct {
        \\            ptrs: [2][*]
    ;
    const middle =
        \\u8, len: usize,
        \\            pub fn read(self: View, comptime field: Field) []Child(field) {
        \\                const F = Child(field);
        \\                const bytes = self.ptrs[
    ;
    const slot = "@backingInt(field)";
    const target =
        \\];
        \\                const p: [*]F =
    ;
    const tail =
        \\;
        \\                return p[0..self.len];
        \\            }
        \\        };
        \\    };
        \\}
    ;
    const cast = "@ptrCast(@alignCast(bytes))";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = run ++ bytes ++ read ++ state ++ "id: u64, cost: Row }) };" },
        .{ .path = "lib.zig", .bytes = head ++ middle ++ slot ++ target ++ cast ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 44);
    files[0].bytes = run ++ "const buf: []u8 = @ptrCast(&data); const bytes = buf[1..].ptr;" ++ read ++ edited;
    try tests.checkFiles(&s, &files, "start", error.ReachedUnreachable);
    const escape = edited ++ "fn run(state: *State) []Row {" ++ storage ++ bytes ++
        \\    return state.table.column(.cost, bytes);
        \\}
        \\export fn start() usize { var state: State = undefined; return run(&state).len; }
    ;
    inline for (.{ plain, types }) |schema| {
        files[0].bytes = schema ++ escape;
        try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
        files[0].bytes = schema ++ "fn run(state: *State) u8 {" ++ storage ++ bytes ++ read ++ edited;
        try tests.checkFiles(&s, &files, "start", 43);
    }
    const rows = files[0].bytes;
    files[0].bytes = "const lib = @import(\"lib.zig\");" ++ state ++ "id: u64, cost: [*]u8 }) };" ++
        \\fn run(state: *State) u8 {
        \\    var buf = [_]u8{ 3, 41, 7 };
        \\    var data = [_][*]u8{ &buf, buf[1..].ptr };
        \\    const bytes: [*]u8 = @ptrCast(&data);
        \\    const xs = state.table.column(.cost, bytes);
        \\    xs[1][0] += 2;
        \\    return buf[1];
        \\}
        \\export fn start() u8 { var state: State = undefined; return run(&state); }
    ;
    try tests.checkFiles(&s, &files, "start", 43);
    files[0].bytes = "const lib = @import(\"lib.zig\");" ++ state ++ "id: u64, cost: []const u8 }) };" ++
        \\fn run(state: *State) u8 {
        \\    var data = [_][]const u8{ "first", "*" };
        \\    const bytes: [*]u8 = @ptrCast(&data);
        \\    const xs = state.table.column(.cost, bytes);
        \\    return xs[1][0];
        \\}
        \\export fn start() u8 { var state: State = undefined; return run(&state); }
    ;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = types ++ edited ++ "fn run(state: *State) u8 { var data = [_]u64{ 8, 37 };" ++ bytes ++
        \\    const xs = state.table.column(.id, bytes);
        \\    xs[1] += 4;
        \\    return @intCast(data[1] + xs.len + state.table.n);
        \\}
        \\export fn start() u8 { var state: State = undefined; return run(&state); }
    ;
    try tests.checkFiles(&s, &files, "start", 44);
    files[1].bytes = head ++ middle ++ "0" ++ target ++ cast ++ tail;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
    files[0].bytes = rows;
    files[1].bytes = head ++ middle ++ "1" ++ target ++ cast ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = head ++ middle ++ slot ++ target ++ "@ptrCast(bytes)" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = head ++ "const " ++ middle ++ slot ++ target ++ cast ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "reflection follows a sibling type switch across schema edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Schema(comptime T: type) type {
        \\    return struct {
        \\        const Elem = switch (@typeInfo(T)) { .@"struct" => T, else => @compileError("not a record") };
        \\        const columns = @typeInfo(Elem).@"struct".field_names;
        \\        fn count() usize { return columns.len; }
        \\    };
        \\}
        \\export fn start() usize { return Schema(Row).count(); }
    ;
    try tests.checkSource(&s, source ++ "\nconst Row = struct { a: u32, b: u16 };", "start", 2);
    try tests.checkSource(&s, source ++ "\nconst Row = struct { a: u32 };", "start", 1);
}

test "a type switch returns the name and value selected by a computed enum parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Index(comptime _: type) type { return @Enum(u1, .exhaustive, &.{"A", "Beta"}, &.{0, 1}); }
        \\fn get(comptime T: type, comptime key: Index(T)) switch (@typeInfo(T)) {
        \\    .@"enum" => struct { name: [:0]const u8, value: comptime_int },
        \\    else => void,
        \\} {
        \\    return switch (@typeInfo(T)) {
        \\        .@"enum" => |info| .{
        \\            .name = info.field_names[@backingInt(key)],
        \\            .value = info.field_values[@backingInt(key)],
        \\        },
        \\        else => unreachable,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const E = enum(u8) { A = 6, Beta = 19 };
        \\    const b = get(E, .Beta);
        \\    return b.name[0] + b.value;
        \\}
    , "start", 'B' + 19);
}

test "a computed enum parameter sees the error set of a name record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Index(comptime T: type) type {
        \\    return @Enum(u1, .exhaustive, @typeInfo(T).error_set.error_names.?, &.{0, 1});
        \\}
        \\fn get(comptime T: type, comptime key: Index(T)) switch (@typeInfo(T)) {
        \\    .error_set => struct { name: [:0]const u8 },
        \\    else => void,
        \\} {
        \\    return switch (@typeInfo(T)) {
        \\        .error_set => |info| .{ .name = info.error_names.?[@backingInt(key)] },
        \\        else => unreachable,
        \\    };
        \\}
        \\export fn start() u8 { return get(error{ A, Beta }, .
    ;
    try tests.checkSource(&s, source ++ "Beta).name[1]; }", "start", 'e');
    try testing.expectError(error.MissingMember, s.compile(source ++ "Missing).name[1]; }", "start"));
}

test "selected field records preserve the attribute declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Type = @import("std").lang.Type;
        \\fn field(comptime T: type) switch (@typeInfo(T)) {
        \\    .@"struct" => struct { child: type, attrs: Type.
    ;
    const tail =
        \\.FieldAttributes },
        \\    else => void,
        \\} {
        \\    return switch (@typeInfo(T)) {
        \\        .@"struct" => |info| .{ .child = info.field_types[0], .attrs = info.field_attrs[0] },
        \\        else => unreachable,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const x = field(struct { a: u16 align(8) });
        \\    if (comptime x.child != u16) return 1;
        \\    return x.attrs.@"align" orelse 0;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "Struct" ++ tail },
        .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes =
        \\pub const Type = union(enum) {
        \\    pub const Struct = struct { pub const FieldAttributes = struct { @"align": ?usize }; };
        \\    pub const Union = struct { pub const FieldAttributes = struct { @"align": ?usize }; };
        \\};
        },
    };
    try tests.checkFiles(&s, &files, "start", 8);
    files[0].bytes = head ++ "Union" ++ tail;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "comptime tag arrays retain the declared length and element type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn names(comptime T: type) []const [:0]const u8 {
        \\    return switch (@typeInfo(T)) { .@"enum" => |i| i.field_names, .error_set => |i| i.error_names.?, else => unreachable };
        \\}
        \\fn all(comptime T: type) *const [
    ;
    const tail =
        \\]T {
        \\    return comptime blk: {
        \\        const keys = names(T);
        \\        var tmp: [keys.len]T = undefined;
        \\        for (keys, 0..) |key, i| tmp[i] = @field(T, key);
    ;
    const snapshot =
        \\        const final = tmp;
        \\        tmp[0] = @field(T, keys[1]);
        \\        break :blk &final;
    ;
    const end =
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const E = enum(i16) { first = -5, second = 275 };
        \\    const a = all(E);
        \\    if (a.len != 2 or a[0] != .first or a[1] != .second) return 1;
        \\    const b = all(error{ A, B });
        \\    if (b.len != 2 or b[1] != error.B) return 2;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, head ++ "names(T).len" ++ tail ++ snapshot ++ end, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "3" ++ tail ++ snapshot ++ end, "start"));
    try testing.expectError(error.UnsupportedBody, s.compile(head ++ "names(T).len" ++ tail ++ "break :blk &tmp;" ++ end, "start"));
}

test "recursive factory member traversal stops at a runtime depth" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Box(comptime Key: type) type {
        \\    return struct { const Node = struct { key: Key }; };
        \\}
        \\fn visit(x: anytype, depth: usize) u8 {
        \\    if (depth == 0) return 0;
        \\    return x.key + visit(x, depth - 1);
        \\}
        \\const B = Box(u8);
        \\const NodeType = B.Node;
        \\export fn start() u8 {
        \\    var nodes: [1]NodeType = undefined;
        \\    nodes[0].key = 14;
        \\    return visit(&nodes[0], 3);
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "recursive self pointers specialize ordinary calls for the record, optional link and payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\noinline fn count(comptime T: type, x: T) u8 {
        \\    switch (@typeInfo(T)) {
        \\        .@"struct" => return 1 + visit(x.next),
        \\        .optional => if (x) |p| return visit(p) else return 0,
        \\        .pointer => return visit(x.*),
        \\        else => return 100,
        \\    }
        \\}
        \\inline fn visit(x: anytype) u8 { return count(@TypeOf(x), x); }
        \\export fn main() u8 {
        \\    const Node = struct { next: ?*const @This() };
        \\    const a: Node = .{ .next = &.{ .next = null } };
        \\    return visit(a);
        \\}
    ;
    try tests.checkSource(&s, source, "main", 2);
    try testing.expectEqual(4, s.committed.?.units.count());
    try tests.checkSource(&s, "const unrelated = 0;\n" ++ source, "main", 2);
    try testing.expectEqual(4, s.committed.?.units.count());
}

test "inline generic reflection distinguishes an immutable slot from its optional pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime T: type, a: T, b: T) u8 {
        \\    switch (@typeInfo(@TypeOf(a))) {
        \\        .pointer => |ptr| switch (ptr.size) {
        \\            .one => switch (@typeInfo(ptr.child)) {
        \\                .optional => return pair(a.*, b.*),
        \\                .@"struct" => return a.*.n,
        \\                .pointer => return b.*[1],
        \\                else => return 1,
        \\            },
        \\            else => return 2,
        \\        },
        \\        .optional => |opt| switch (@typeInfo(opt.child)) {
        \\            .pointer => {
        \\                if (a != null) return pair(a.?, a.?);
        \\                if (b != null) return pair(b.?, b.?);
        \\                return 7;
        \\            },
        \\            else => return 3,
        \\        },
        \\        else => return 4,
        \\    }
        \\}
        \\inline fn pair(a: anytype, b: anytype) u8 {
        \\    return read(@TypeOf(a, b), a, b);
        \\}
        \\export fn main() u8 {
        \\    const R = struct { n: u8 };
        \\    const O = struct { x: *const ?*const R, y: *const ?*const R, z: *const ?*const []const u8 };
        \\    const r: O = .{ .x = &&.{ .n = 11 }, .y = &null, .z = &&"bc" };
        \\    return pair(r.y, r.x) + pair(r.y, r.y) + pair(r.z, r.z);
        \\}
    , "main", 117);
}

test "generic tuple forwarding preserves C and many pointer fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn read(args: anytype) u8 {
        \\    if (@TypeOf(args[0]) != [*c]u8 or @TypeOf(args[1]) != [*]const u8) return 1;
        \\    if (args[0] == null) return 2;
        \\    return args[0][0] + args[1][1];
        \\}
        \\fn forward(comptime fmt: []const u8, args: anytype) u8 {
        \\    return read(args) + fmt[0];
        \\}
        \\fn pair(a: [*c]u8, b: [*]const u8) u8 { return forward("!", .{ a, b }); }
        \\export fn start() u8 {
        \\    var left = [_]u8{ 7, 11 };
        \\    var right = [_]u8{ 13, 2 };
        \\    return pair(&left, &right);
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "comptime parameter address selects both argument and result types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pass(comptime x: u8, y: if (&x == &x) u16 else u8) if (&x != &x) unreachable else u16 {
        \\    return y;
        \\}
        \\fn trap() u16 { unreachable; }
        \\export fn start() u16 {
        \\    if (@TypeOf(pass(1, trap())) != u16) return 0;
        \\    var value: u16 = 300;
        \\    _ = &value;
        \\    return pass(1, value);
        \\}
    , "start", 300);
}

test "a fallible loop callback can consume a local handle alongside a borrowed handle" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var saved: usize = 0;
        \\const Handle = struct { ctx: *anyopaque };
        \\const Owner = struct {
        \\    n: u8,
        \\    parent: ?*anyopaque = null,
        \\    fn handle(self: *Owner) Handle { return .{ .ctx = self }; }
        \\};
        \\export fn start() u8 {
        \\    var total = Owner{ .n = 39 };
        \\    const h = Handle{ .ctx = &total };
        \\    run(h) catch return 0;
        \\    return total.n;
        \\}
        \\fn run(extra: Handle) !void {
        \\    for (0..3) |i| {
        \\        var x = Owner{ .n = @intCast(i) };
        \\        if (@call(.auto, take, .{x.handle(), extra})) |_| {
        \\            return error.Unexpected;
        \\        } else |err| switch (err) {
        \\            error.Next => {},
        \\            else => |e| return e,
        \\        }
        \\    }
        \\}
        \\fn take(h: Handle, dest: Handle) !void {
        \\    add(h, dest);
        \\    const p: *Owner = @ptrCast(@alignCast(h.ctx));
        \\    if (p.n == 4) return error.Bad;
        \\    return error.Next;
        \\}
        \\fn add(h: Handle, dest: Handle) void {
        \\    const p: *Owner = @ptrCast(@alignCast(h.ctx));
        \\    const q: *Owner = @ptrCast(@alignCast(dest.ctx));
        \\    q.n += p.n;
    ;
    try tests.checkSource(&s, head ++ "}", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = @intFromPtr(h.ctx); }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "q.parent = h.ctx; }", "start"));
    try tests.checkSource(&s, head ++ "}", "start", 42);
}

test "expanded handle loans ignore a separate temporary address but reject saving the context" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Handle = struct { ctx: *anyopaque };
        \\const Item = struct { n: u32 };
        \\var saved: usize = 0;
        \\var g = Item{ .n = 19 };
        \\fn note(x: *Item) void { saved = @intFromPtr(x); }
        \\inline fn send(h: Handle, other: Handle) void { add(h, other); }
        \\export fn start() u32 {
        \\    var y = Item{ .n = 7 };
        \\    note(&y);
        \\    saved = 0;
        \\    var x = Item{ .n = 23 };
        \\    @call(.auto, send, .{Handle{ .ctx = &x }, Handle{ .ctx = &g }});
        \\    return x.n;
        \\}
        \\fn add(h: Handle, other: Handle) void {
        \\    const x: *Item = @ptrCast(@alignCast(h.ctx));
        \\    const y: *Item = @ptrCast(@alignCast(other.ctx));
        \\    x.n += y.n;
    ;
    try tests.checkSource(&s, head ++ "}", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = @intFromPtr(h.ctx); }", "start"));
    try tests.checkSource(&s, head ++ "}", "start", 42);
}

test "an immediate call lends a local handle only to a non-retaining callback" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var saved: usize = 0;
        \\const Handle = struct { ctx: *anyopaque };
        \\const Owner = struct {
        \\    n: u8,
        \\    fn handle(self: *Owner) Handle { return .{ .ctx = self }; }
        \\};
        \\fn run(extra: struct { u8 }) u8 {
        \\    var x = Owner{ .n = 40 };
        \\
    ;
    const invoke = "@call(.auto, take, .{x.handle()} ++ extra);";
    const tail =
        \\    return x.n;
        \\}
        \\export fn start() u8 { return run(.{2}); }
        \\fn take(h: Handle, n: u8)
    ;
    const consume =
        \\ void {
        \\    const p: *Owner = @ptrCast(@alignCast(h.ctx));
        \\    p.n += n;
    ;
    const source = head ++ invoke ++ tail ++ consume;
    try tests.checkSource(&s, source ++ "}", "start", 42);
    const leak = source ++ " saved = @intFromPtr(h.ctx); }";
    try testing.expectError(error.UnsupportedBody, s.begin(leak, "start"));
    try testing.expectEqual(9, s.diagnostic.?.location.line);
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(leak, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, source ++ "}", "start", 42);
    const stored = "const args = .{x.handle()} ++ extra; @call(.auto, take, args);";
    try testing.expectError(error.UnsupportedExpression, s.begin(head ++ stored ++ tail ++ consume ++ "}", "start"));
    try testing.expectError(error.UnsupportedExpression, s.begin(head ++ "_ = " ++ invoke ++ tail ++ " Handle { _ = n; return h; }", "start"));
}

test "a stored tuple parameter concatenates into call arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn combine(a: u8, b: u32, c: u16) u32 { return a + b * 10 + c; }
        \\fn invoke(args: struct { u32, u16 }) u32 {
        \\    return @call(.auto, combine, .{@as(u8, 5)} ++ args);
        \\}
        \\export fn start() u32 { return invoke(.{3, 7}); }
    , "start", 42);
}

test "a computed tuple parameter coerces its arguments after callback edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn Tail(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var types: [params.len - 1]type = undefined;
        \\    inline for (1..params.len) |i| types[i - 1] = params[i].?;
        \\    return @Tuple(&types);
        \\}
        \\fn width(comptime f: anytype, args: Tail(@TypeOf(f))) u8 {
        \\    return @intCast(args[0] + args[1] + @sizeOf(@TypeOf(args[0])));
        \\}
        \\export fn start() u8 { return width(callback,
    ;
    const wide = "fn callback(_: u8, _: u32, _: u16) !void {}\n";
    const narrow = "fn callback(_: u8, _: u16, _: u16) !void {}\n";
    const args = " .{30, 8}); }";
    try tests.checkSource(&s, wide ++ body ++ args, "start", 42);
    try tests.checkSource(&s, narrow ++ body ++ args, "start", 40);
    try testing.expectError(error.ArrayLengthMismatch, s.begin(narrow ++ body ++ " .{30}); }", "start"));
}

test "a slice of reflected tuple fields feeds a new tuple in order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Tail(comptime T: type) type {
        \\    const fields = @typeInfo(T).@"struct".field_types;
        \\    var types: [fields.len - 1]type = undefined;
        \\    for (&types, fields[1..]) |*arg, field| arg.* = field;
        \\    return @Tuple(&types);
        \\}
        \\export fn start() u8 {
        \\    const fields = @typeInfo(Tail(struct { u8, u32, u16 })).@"struct".field_types;
        \\    if (fields.len != 2 or fields[0] != u32 or fields[1] != u16) return 1;
        \\    if (fields[1..2][0] != u16 or fields[2..].len != 0) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "copying reflected tuple fields preserves the caller's anonymous parameter across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const T = lib.Tail(@TypeOf(callback));
        \\    const field = @typeInfo(T).@"struct".field_types[0];
        \\    if (field != @typeInfo(@TypeOf(callback)).@"fn".param_types[1].?) return 1;
        \\    return @sizeOf(field) + lib.read(callback,
    ;
    const literal = root ++ " .{.{ .n = 34 }}); }";
    const wide = "fn callback(_: u8, _: struct { n: u64 }) void {}";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = literal ++ "fn callback(_: u8, _: struct { n: u16 }) void {}" },
        .{ .path = "lib.zig", .bytes =
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var all: [params.len]type = undefined;
        \\    inline for (params, 0..) |param, i| all[i] = param.?;
        \\    return @Tuple(&all);
        \\}
        \\pub fn Tail(comptime F: type) type {
        \\    const T = Args(F);
        \\    const fields = @typeInfo(T).@"struct".field_types;
        \\    var types: [fields.len - 1]type = undefined;
        \\    for (&types, fields[1..]) |*arg, field| arg.* = field;
        \\    return @Tuple(&types);
        \\}
        \\pub fn read(comptime f: anytype, args: Tail(@TypeOf(f))) u8 {
        \\    return @intCast(args[0].n);
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 36);
    files[0].bytes = literal ++ wide;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ " .{Other{ .n = 34 }}); } const Other = struct { n: u64 };" ++ wide;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a reflected pointer tuple parameter follows callback edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Item = struct { n: u32 };
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var types: [params.len]type = undefined;
        \\    inline for (params, 0..) |param, i| types[i] = param.?;
        \\    return @Tuple(&types);
        \\}
        \\fn run(comptime cb: anytype, args: Args(@TypeOf(cb))) u32 {
        \\    return args[0].n + @sizeOf(@TypeOf(args[1]));
        \\}
        \\export fn start() u32 {
        \\    var item = Item{ .n = 38 };
        \\    return run(callback, .{&item, 7});
        \\}
    ;
    try tests.checkSource(&s, body ++ "fn callback(_: *Item, _: u32) void {}", "start", 42);
    try tests.checkSource(&s, body ++ "fn callback(_: *const Item, _: u16) void {}", "start", 40);
    const other = "const Other = struct { n: u32 }; fn callback(_: *const Other, _: u16) void {}";
    try testing.expectError(error.TypeMismatch, s.begin(body ++ other, "start"));
}

test "a computed tuple preserves the nominal type of a borrowed enum pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const State = enum(u32) { idle, ready };
        \\const Other = enum(u32) { idle, ready };
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var types: [params.len]type = undefined;
        \\    inline for (params, 0..) |param, i| types[i] = param.?;
        \\    return @Tuple(&types);
        \\}
        \\export fn start() u32 {
        \\    var x: State = .ready;
        \\    return run(callback, .{&x});
        \\}
        \\fn run(comptime cb: anytype, args: Args(@TypeOf(cb))) u32 {
    ;
    const end = "return @intFromEnum(args[0].*); }";
    const callback = "fn callback(_: *State) void {}";
    try tests.checkSource(&s, body ++ end ++ callback, "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin(body ++ end ++ "fn callback(_: *Other) void {}", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin("var saved: usize = 0;" ++ body ++ "saved = @intFromPtr(args[0]);" ++ end ++ callback, "start"));
    try tests.checkSource(&s, body ++ end ++ "fn callback(_: *const State) void {}", "start", 1);
}

test "a computed tuple preserves an imported factory pointer specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const Item = struct { data: lib.Data };
        \\export fn start() u32 {
        \\    var x = lib.Cell(u32){ .n = 39 };
        \\    const item = Item{ .data = .{ .n = 3 } };
        \\    return lib.run(callback, .{item, &x});
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "\nfn callback(_: Item, _: *lib.Cell(u32)) void {}" },
        .{ .path = "lib.zig", .bytes =
        \\pub const Data = struct { n: u32 };
        \\pub fn Cell(T: type) type { return struct { n: T }; }
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var types: [params.len]type = undefined;
        \\    inline for (params, 0..) |param, i| types[i] = param.?;
        \\    return @Tuple(&types);
        \\}
        \\pub fn run(comptime cb: anytype, args: Args(@TypeOf(cb))) u32 {
        \\    return args[0].data.n + args[1].n;
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ "\nfn callback(_: Item, _: *lib.Cell(i32)) void {}";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "a computed tuple resolves a pointed-to record with an imported field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "lib.zig", .bytes = "pub const Data = struct { n: u32 };" },
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Item = struct { data: lib.Data };
        \\fn callback(_: *Item) void {}
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var types: [params.len]type = undefined;
        \\    inline for (params, 0..) |param, i| types[i] = param.?;
        \\    return @Tuple(&types);
        \\}
        \\export fn start() u32 {
        \\    var x = Item{ .data = .{ .n = 39 } };
        \\    return run(callback, .{&x});
        \\}
        \\fn run(comptime cb: anytype, args: Args(@TypeOf(cb))) u32 {
        \\    return @sizeOf(lib.Data) + args[0].data.n;
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 43);
    files[0].bytes = "pub const Data = struct { n: u32, pad: u32 = 0 };";
    try tests.checkFiles(&s, &files, "start", 47);
}

test "an expanded void call borrows a copied context alongside options only until return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const State = struct { n: u8 };
        \\const Context = struct { ptr: *anyopaque, state: *State, buf: []u8 };
        \\const Options = struct { n: u8 };
        \\var saved: usize = 0;
        \\inline fn call(ctx: anytype, opt: Options) error{Bad}!void { return run(ctx, opt); }
        \\export fn start() u8 {
        \\    var state = State{ .n = 0 };
        \\    var buf = [_]u8{40};
        \\    call(Context{ .ptr = &state, .buf = &buf, .state = &state }, .{ .n = 2 }) catch return 0;
        \\    return state.n;
        \\}
        \\fn run(ctx: Context, opt: Options) error{Bad}!void {
        \\    if (opt.n == 0) return error.Bad;
    ;
    const tail = "ctx.state.n = ctx.buf[0] + opt.n; }";
    try tests.checkSource(&s, head ++ tail, "start", 42);
    inline for (.{ "ctx.ptr", "ctx.buf.ptr" }) |ptr| {
        try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = @intFromPtr(" ++ ptr ++ "); " ++ tail, "start"));
        try tests.checkSource(&s, head ++ tail, "start", 42);
    }
}

test "an expanded method borrows a copied handle and a tuple record pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Handle = struct { ctx: *anyopaque };
        \\const Item = struct {
        \\    n: u8,
        \\    fn run(self: *Item, h: Handle, f: anytype, args: Args(@TypeOf(f))) void {
        \\        apply(self, h, args[0]);
        \\    }
        \\};
        \\const Output = struct { bytes: [2]u8 };
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var fields: [params.len]type = undefined;
        \\    inline for (params, 0..) |arg, i| fields[i] = arg.?;
        \\    return @Tuple(&fields);
        \\}
        \\fn callback(_: *Output) void {}
        \\var saved: usize = 0;
        \\export fn start() u8 {
        \\    var x = Item{ .n = 7 };
        \\    var y = Item{ .n = 35 };
        \\    var z = Output{ .bytes = .{ 1, 2 } };
        \\    const h = Handle{ .ctx = &y };
        \\    x.run(h, callback, .{&z});
        \\    return z.bytes[1];
        \\}
        \\fn apply(x: *Item, h: Handle, z: *Output) void {
        \\    const y: *Item = @ptrCast(@alignCast(h.ctx));
    ;
    const tail = "z.bytes[1] = x.n + y.n; }";
    try tests.checkSource(&s, head ++ tail, "start", 42);
    inline for (.{ "z", "h.ctx" }) |ptr| {
        try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = @intFromPtr(" ++ ptr ++ "); " ++ tail, "start"));
        try tests.checkSource(&s, head ++ tail, "start", 42);
    }
}

test "a computed tuple lends a handle and a pointer only while the callback consumes them" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\var saved: usize = 0;
        \\const Item = struct { n: u32 };
        \\const Handle = struct { ctx: *anyopaque };
        \\fn callback(_: *Item, _: Handle) void {}
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var types: [params.len]type = undefined;
        \\    inline for (params, 0..) |param, i| types[i] = param.?;
        \\    return @Tuple(&types);
        \\}
        \\export fn start() u32 {
        \\    var x = Item{ .n = 19 };
        \\    var y = Item{ .n = 23 };
        \\    const handle = Handle{ .ctx = &y };
        \\    return run(callback, .{&x, handle});
        \\}
        \\fn run(comptime cb: anytype, args: Args(@TypeOf(cb))) u32 {
        \\    const p: *Item = @ptrCast(@alignCast(args[1].ctx));
    ;
    const end = "return args[0].n + p.n; }";
    try tests.checkSource(&s, body ++ end, "start", 42);
    inline for (.{ "args[0]", "args[1].ctx" }) |source| {
        const leak = body ++ "saved = @intFromPtr(" ++ source ++ ");" ++ end;
        try testing.expectError(error.UnsupportedBody, s.begin(leak, "start"));
        try testing.expectEqual(15, s.diagnostic.?.location.line);
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        try testing.expectError(error.UnsupportedBody, fresh.begin(leak, "start"));
        try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
        try tests.checkSource(&s, body ++ end, "start", 42);
    }
}

test "a computed tuple preserves sentinel and plain slices without publishing their storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\var saved: usize = 0;
        \\fn callback(_: [:0]const u8, _: []const u8) void {}
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var types: [params.len]type = undefined;
        \\    inline for (params, 0..) |param, i| types[i] = param.?;
        \\    return @Tuple(&types);
        \\}
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 3, 7, 9 };
        \\    return run(callback, .{"!", buf[0..]});
        \\}
        \\fn run(comptime cb: anytype, args: Args(@TypeOf(cb))) u8 {
        \\    if (@TypeOf(args[0]) != [:0]const u8 or @TypeOf(args[1]) != []const u8) return 1;
    ;
    const end = "return args[0][0] + args[1][2]; }";
    try tests.checkSource(&s, body ++ end, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(body ++ "saved = @intFromPtr(args[1].ptr);" ++ end, "start"));
    try testing.expectEqual(11, s.diagnostic.?.location.line);
}

test "a reified argument tuple preserves nominal pointer qualifiers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u32 };
        \\fn callback(_: *Item, _: *const Item) void {}
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var types: [params.len]type = undefined;
        \\    inline for (params, 0..) |param, i| types[i] = param.?;
        \\    return @Tuple(&types);
        \\}
        \\export fn start() u8 {
        \\    const fields = @typeInfo(Args(@TypeOf(callback))).@"struct".field_types;
        \\    if (fields[0] != *Item or fields[1] != *const Item) return 1;
        \\    if (fields[0] == fields[1]) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "reflected field types compare with a reexported file type in either order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("types.zig");
        \\fn callback(_: lib.Item, _: u32) void {}
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var types: [params.len]type = undefined;
        \\    inline for (params, 0..) |param, i| types[i] = param.?;
        \\    return @Tuple(&types);
        \\}
        \\export fn start() u8 {
        \\    const fields = @typeInfo(Args(@TypeOf(callback))).@"struct".field_types;
        \\    if (fields[0] != lib.Item) return 1;
        \\    if (lib.Item == fields[1]) return 2;
        \\    return 42;
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "types.zig", .bytes = "pub const Item = @import(\"item.zig\");" },
        .{ .path = "item.zig", .bytes = "value: u32," },
    }, "start", 42);
}

test "a dependent parameter follows edits to the caller's callback prototype" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 { return lib.width(callback, 42); }
        \\fn callback(_: lib.Context, _:
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ " u16) !void {}" },
        .{ .path = "lib.zig", .bytes =
        \\pub const Context = struct { n: u32 };
        \\fn Arg(comptime F: type) type {
        \\    return @typeInfo(F).@"fn".param_types[1].?;
        \\}
        \\pub fn width(comptime f: anytype, x: Arg(@TypeOf(f))) u8 {
        \\    return @sizeOf(@TypeOf(x));
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 2);
    files[0].bytes = root ++ " u64) !void {}";
    try tests.checkFiles(&s, &files, "start", 8);
}

test "a reflected argument tuple evaluates record fields once in source order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var n: u8 = 0;
        \\fn next() u8 { n += 1; return n; }
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var types: [params.len]type = undefined;
        \\    inline for (params, 0..) |param, i| types[i] = param.?;
        \\    return @Tuple(&types);
        \\}
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn pack(x: struct { a: u8, b: u8 }) u8 { return x.a * 10 + x.b; }
        \\    };
        \\    const T = Args(@TypeOf(S.pack));
        \\    const x = @call(.always_inline, S.pack, T{.{ .b = next(), .a = next() }});
        \\    const y = comptime @call(.always_inline, S.pack, T{.{ .a = 1, .b = 9 }});
        \\    return x + y + n;
        \\}
    , "start", 42);
}

test "a type switch selects a comptime integer return before the value switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn count(comptime T: type) switch (@typeInfo(T)) { .@"struct" => comptime_int, else => unreachable } {
        \\    return switch (@typeInfo(T)) { .@"struct" => |info| info.field_names.len, else => unreachable };
        \\}
        \\export fn start() u8 {
        \\    const n = count(@TypeOf(.{}));
        \\    comptime { if (n != 0) unreachable; }
        \\    return count(struct { a: u8, b: bool });
        \\}
    , "start", 2);
}

test "a union method specializes on the captured type even without payload bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const U = union(enum) {
        \\        T: type, N: void,
        \\        fn Key(comptime q: @This()) type {
        \\            return struct { fn get() type { return q.T; } };
        \\        }
        \\    };
        \\    const A = U.Key(U{ .T = u32 });
        \\    const B = U.Key(U{ .T = u64 });
        \\    if (A == B or A != U.Key(.{ .T = u32 })) return 1;
        \\    if (B.get() != u64 or A.get() != u32) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a local constant borrows its sibling global through optional anyopaque" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        x: u8,
        \\        var storage: @This() = undefined;
        \\        const ptr = &storage;
        \\        fn present(p: ?*anyopaque) bool { return p != null; }
        \\    };
        \\    if (S.present(null)) return 1;
        \\    if (!S.present(S.ptr)) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "comptime unions preserve the declared type, active field and payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const union_decl = "const U = union(enum) { x: u8, y: u8 };\n";
    try tests.checkSource(&s, union_decl ++
        \\fn Key(comptime u: U) type {
        \\    return struct { fn get() u8 { return u.x; } };
        \\}
        \\export fn start() u8 {
        \\    const A = Key(U{ .x = 17 });
        \\    if (A != Key(.{ .x = 17 })) return 1;
        \\    if (A == Key(.{ .y = 17 })) return 2;
        \\    if (A == Key(.{ .x = 18 })) return 3;
        \\    const S = struct {
        \\        const E = extern union { x: u8, y: u8 };
        \\        fn read(comptime e: E) u8 { return e.x; }
        \\    };
        \\    const e = S.E{ .x = 25 };
        \\    return A.get() + S.read(e);
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(union_decl ++
        \\const V = union(enum) { x: u8, y: u8 };
        \\fn read(comptime u: U) u8 { return u.x; }
        \\export fn start() u8 { return read(V{ .x = 17 }); }
    , "start"));
}

test "a selected record keeps its declaration when passed as a type argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Flavor = enum { first, second };
        \\const flavor: Flavor = switch (@import("builtin").cpu.arch) { .x86_64 => .second, else => .first };
        \\const Header = switch (flavor) {
        \\    .first => extern struct { n: u8 },
        \\    .second => extern struct { a: usize, b: usize },
        \\};
        \\inline fn view(comptime T: type, ptr: [*]u8) *T { return @ptrCast(@alignCast(ptr)); }
        \\fn prepare(area: []u8) void {
        \\    const p = view(Header, area.ptr + 8);
        \\    p.b = 29;
        \\}
        \\export fn start() u8 {
        \\    var bytes: [24]u8 align(8) = @splat(0);
        \\    prepare(&bytes);
        \\    return bytes[16];
        \\}
    ;
    try tests.checkSource(&s, source, "start", 29);
}

test "generic result switches follow the callee's type aliases and only demand the selected arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Api = @import("api.zig").Api;
        \\const A = struct {};
        \\const B = struct {};
        \\const Impl = A;
        \\const Word = u8;
        \\export fn start() u8 { return @intCast(Api.pick(@as(u16, 298)) - 256); }
    ;
    const head =
        \\pub const Api = struct {
        \\    const A = struct {};
        \\    const B = struct {};
        \\    const Word = u16;
        \\    const Impl =
    ;
    const body =
        \\;
        \\    pub fn pick(x: anytype) switch (Impl) {
        \\        A => @compileError("wrong type"),
        \\        B => Word,
    ;
    const tail =
        \\        else => @compileError("wrong fallback"),
        \\    } { return x; }
        \\};
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = head ++ "B" ++ body ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = head ++ "A" ++ body ++ tail;
    try testing.expectError(error.ComptimeError, s.beginFiles(&files, "start"));
    files[1].bytes = head ++ "B" ++ body ++ "Impl => u8," ++ tail;
    try testing.expectError(error.DuplicateSwitchValue, s.beginFiles(&files, "start"));
}

test "ptrFromInt uses the captured layout of each local @This()" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn spawn(arg: anytype) u8 {
        \\    const Args = @TypeOf(arg);
        \\    const Instance = struct {
        \\        args: Args,
        \\        extra: u8,
        \\        fn entry(raw: usize) callconv(.c) u8 {
        \\            const self = @as(*@This(), @ptrFromInt(raw));
        \\            return @intCast(self.args + self.extra);
        \\        }
        \\    };
        \\    const instance = Instance{ .args = arg, .extra = 3 };
        \\    return Instance.entry(@intFromPtr(&instance));
        \\}
        \\export fn start() u8 {
        \\    return spawn(@as(u16, 17)) + spawn(@as(u32, 31));
        \\}
    , "start", 54);
}

test "local entry points retain tuple offsets across inline expansions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pool = struct {
        \\    const Header = struct { value: u32 };
        \\    inline fn spawn(args: anytype, bytes: []u8) u8 {
        \\        const Args = @TypeOf(args);
        \\        const Instance = struct {
        \\            args: Args,
        \\            header: Header,
        \\            fn entry(raw: usize) callconv(.c) u8 {
        \\                const self = @as(*@This(), @ptrFromInt(raw));
        \\                return read(&self.header.value);
        \\            }
        \\        };
        \\        const p: *Instance = @ptrCast(@alignCast(&bytes[0]));
        \\        return Instance.entry(@intFromPtr(p));
        \\    }
        \\};
        \\fn read(p: *u32) u8 { return @intCast(p.*); }
        \\fn run(a: u64, b: u16) u8 {
        \\    var bytes: [16]u8 align(8) = @splat(0);
        \\    bytes[0] = 13;
        \\    bytes[8] = 29;
        \\    return Pool.spawn(.{a}, &bytes) + Pool.spawn(.{b}, &bytes);
        \\}
        \\export fn start() u8 { return run(5, 7); }
    , "start", 42);
}

test "generic many pointer casts preserve the result record and require its alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Pair = extern struct { a: usize, b: usize };
        \\inline fn view(comptime T: type, ptr: [*]u8) *T {
        \\    return @ptrCast(
    ;
    const tail =
        \\);
        \\}
        \\fn prepare(area: []u8) void {
        \\    const p = view(Pair, area.ptr + 8);
        \\    p.a = 13;
        \\    p.b = 29;
        \\    const first = view(usize, area.ptr);
        \\    first.* = difference(p);
        \\}
        \\export fn start() u8 {
        \\    var bytes: [24]u8 align(8) = @splat(0);
        \\    prepare(&bytes);
        \\    return bytes[0] + bytes[8] + bytes[16];
        \\}
    ;
    const read = "fn difference(p: *Pair) usize { return p.b - p.a; }";
    const aligned = head ++ "@alignCast(ptr)" ++ tail;
    try tests.checkSource(&s, aligned ++ read, "start", 58);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "ptr" ++ tail ++ read, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(aligned ++
        \\const Other = extern struct { a: usize, b: usize };
        \\fn difference(p: *Other) usize { return p.b - p.a; }
    , "start"));
}

test "comptime alignment follows a reflected result through an inline parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const B = struct { x: [64]u8 align(";
    const tail =
        \\) };
        \\fn make() B { return .{ .x = @splat(5) }; }
        \\fn bytes(n: usize) usize { return n; }
        \\inline fn alignment(comptime T: type) usize { return comptime bytes(@alignOf(T)); }
        \\fn run(function: anytype) usize {
        \\    const Result = @typeInfo(@TypeOf(function)).@"fn".return_type.?;
        \\    return alignment(Result);
        \\}
        \\export fn start() usize { return run(make); }
    ;
    try tests.checkSource(&s, head ++ "64" ++ tail, "start", 64);
    try tests.checkSource(&s, head ++ "32" ++ tail, "start", 32);
}

test "comptime alignment takes a file or nested record's own type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const E = enum(u6) {
        \\    weak = 0, half = 1, full = 2, big = 3, _,
        \\    pub inline fn of(comptime T: type) E { return comptime fromBytes(@alignOf(T)); }
        \\    fn fromBytes(n: usize) E { return @fromBackingInt(@intCast(@ctz(n))); }
        \\};
        \\fn take(comptime a: ?E) usize { return @backingInt(a.?); }
        \\const Job = struct {
        \\    bytes: []align(8) u8,
        \\    fn read() usize { return take(.of(Job)); }
        \\};
        \\const Outer = struct {
        \\    const Item = struct {
        \\        n: u32,
        \\        fn read() usize { return take(.of(Item)); }
        \\    };
        \\};
        \\export fn start() usize { return Job.read() * 10 + Outer.Item.read(); }
    ;
    try tests.checkSource(&s, source, "start", 32);
}

test "dependent comptime defaults distinguish false and zero from absence" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(comptime T: type, comptime default: ?T, fallback: T) T {
        \\    return default orelse fallback;
        \\}
        \\export fn start() u8 {
        \\    if (choose(bool, false, true)) return 1;
        \\    return choose(u8, 0, 7) + choose(u8, null, 19) + choose(u8, 23, 9);
        \\}
    , "start", 42);
    try testing.expectError(error.RuntimeArgument, s.compile(
        \\fn read(comptime T: type, comptime x: ?T) T { return x orelse 7; }
        \\export fn start() u8 { var x: u8 = 1; _ = &x; return read(u8, x); }
    , "start"));
}

test "dependent comptime defaults distinguish absent from present null" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn classify(comptime T: type, comptime x: ?T) u32 {
        \\    if (x) |v| return v orelse 7;
        \\    return 2;
        \\}
        \\export fn start() u32 {
        \\    if (classify(?u32, null) != 2) return 1;
        \\    if (classify(?u32, @as(?u32, null)) != 7) return 3;
        \\    return classify(?u32, 42);
        \\}
    , "start", 42);
}

test "dependent comptime slice defaults preserve empty strings" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime T: type, comptime x: ?T) usize {
        \\    if (x) |v| return v.len;
        \\    return 39;
        \\}
        \\export fn start() usize {
        \\    return read([]const u8, "abc") + read([]const u8, "") + read([]const u8, null);
        \\}
    , "start", 42);
}

test "optional dependent sentinel distinguishes absence from a null pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn classify(comptime T: type, comptime end: ?T) u8 {
        \\    if (end) |value| {
        \\        if (value == null) return 7;
        \\        return value.?[0];
        \\    }
        \\    return 2;
        \\}
        \\fn forward(comptime T: type, comptime end: T) u8 {
        \\    return classify(T, end);
        \\}
        \\export fn start() u8 {
        \\    if (classify(?[*:0]const u8, null) != 2) return 1;
        \\    if (forward(?[*:0]const u8, null) != 7) return 3;
        \\    if (classify(?[*:0]const u8, "a") != 'a') return 4;
        \\    return forward(?[*:0]const u8, "*");
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    const image = try s.compile(source, "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "computed slice result keeps a present null sentinel through the type helper" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Payload(comptime T: type, comptime end: ?T) type {
        \\    if (end) |z| {
        \\        return [:z]align(@alignOf(T)) const T;
        \\    } else {
        \\        return []align(@alignOf(T)) const T;
        \\    }
        \\}
        \\fn make(comptime T: type, comptime end: ?T) error{Bad}!Payload(T, end) {
        \\    return &.{"abc"};
        \\}
        \\fn forward(comptime T: type, comptime end: T) error{Bad}![:end]const T {
        \\    return make(T, end);
        \\}
        \\export fn start() u8 {
        \\    const a = forward(?[*:0]const u8, null) catch return 1;
        \\    if (a[a.len] != null) return 2;
        \\    const b = make(?[*:0]const u8, null) catch return 3;
        \\    if (b.len != 1 or b[0].?[1] != 'b') return 4;
        \\    const c = forward(?[*:0]const u8, @ptrFromInt(4096)) catch return 5;
        \\    if (@intFromPtr(c[c.len].?) != 4096) return 6;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    const image = try s.compile(source, "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "null terminated many pointer keeps optional entries and the inner byte sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn fill(comptime T: type, comptime end: T, bytes: [*]align(8) u8, n: usize) error{Bad}![:end]T {
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(bytes);
        \\    const table = ptr[0..n + 1];
        \\    table[n] = end;
        \\    return table[0..n :end];
        \\}
        \\fn first(p: [*:0]const u8) u8 { return p[0] + p[1]; }
        \\fn read(argv: [*:null]const ?[*:0]const u8) u8 {
        \\    if (argv[1] != null or argv[3] != null) return 2;
        \\    return first(argv[0].?) + first(argv[2].?);
        \\}
        \\fn forward(argv: [*:null]?[*:0]const u8) u8 {
        \\    const result = read(argv);
        \\    argv[1] = "a";
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    var buf: [32]u8 align(8) = undefined;
        \\    const a = fill(
    ;
    const tail =
        \\, &buf, 3) catch return 1;
        \\    a[0] = "!";
        \\    a[1] = null;
        \\    a[2] = "\t";
        \\    const result = forward(a.ptr);
        \\    if (a[1].?[0] != 'a') return 3;
        \\    return result;
        \\}
    ;
    const source = head ++ "?[*:0]const u8, null" ++ tail;
    try tests.checkSource(&s, source, "start", 42);
    const image = try s.compile(source, "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "?[*]const u8, null" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "?[*:0]const u8, @ptrFromInt(4096)" ++ tail, "start"));
}

test "aligned pointer tables check the stored address before granting the sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn fill(comptime T: type, comptime end: T, bytes: [*]align(8) u8, n: usize) error{Bad}![:end]T {
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(bytes);
        \\    const table = ptr[0..n + 1];
        \\    table[n] =
    ;
    const tail =
        \\    return table[0..n :end];
        \\}
        \\export fn start() u8 {
        \\    var buf: [24]u8 align(8) = undefined;
        \\    const a = fill(?[*:0]const u8, null, &buf, 2) catch return 1;
        \\    if (a[a.len] != null) return 2;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, head ++ " end;" ++ tail, "start", 42);
    if (tests.native) {
        const image = try s.compile(head ++ " \"wrong\";" ++ tail, "start");
        defer s.gpa.free(image);
        try tests.execute(image, .{ .signal = .ILL });
    }
}

test "fallible generic slices preserve single pointer elements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var n: i32 = 42;
        \\var a: [1]*i32 = undefined;
        \\fn get(comptime T: type) error{Bad}![]T { return a[0..]; }
        \\export fn start() u8 {
        \\    const xs = get(*i32) catch return 1;
        \\    xs[0] = &n;
        \\    return @intCast(xs[0].*);
        \\}
    , "start", 42);
}

test "fallible generic slice keeps its null pointer sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const make =
        \\fn make(comptime T: type, comptime end: T, fail: bool) error{Bad}![:end]const T {
        \\    if (fail) return error.Bad;
        \\    return &.{"abc"};
        \\}
    ;
    const source = make ++
        \\export fn start() u8 {
        \\    const a = make(?[*:0]const u8, null, false) catch return 1;
        \\    if (a.len != 1 or a[0].?[2] != 'c') return 4;
        \\    if (a[a.len] != null) return 2;
        \\    _ = make(?[*:0]const u8, null, true) catch return 42;
        \\    return 3;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    const image = try s.compile(source, "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    try testing.expectError(error.TypeMismatch, s.compile(make ++
        \\export fn start() u8 {
        \\    _ = make(?[*:0]u8, null, false) catch return 1;
        \\    return 0;
        \\}
    , "start"));
    try testing.expectError(error.TypeMismatch, s.compile(
        \\fn make(comptime T: type, comptime U: type, comptime end: U) error{Bad}![:end]T {
        \\    return error.Bad;
        \\}
        \\export fn start() u8 {
        \\    _ = make(?[*:0]const u8, ?[*]const u8, null) catch return 1;
        \\    return 0;
        \\}
    , "start"));
}

test "a dependent null sentinel preserves the optional many pointer type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn classify(comptime T: type, comptime end: T) u8 {
        \\    if (end != null) return 1;
        \\    if (@TypeOf(end) != T) return 3;
        \\    if (T == ?[*:0]const u8) return 40;
        \\    return 2;
        \\}
        \\fn forward(comptime T: type, comptime end: T) u8 {
        \\    return classify(?[*:0]const u8, end);
        \\}
        \\export fn start() u8 { return forward(?[*:0]u8, null) +
        \\
    ;
    try tests.checkSource(&s, head ++ "classify(?[*:1]const u8, null); }", "start", 42);
    try tests.checkSource(&s, head ++ "classify(?[*:0]u8, null); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "forward(?[*:1]const u8, null); }", "start"));
}

test "file records with comptime fields fold the selected return initializer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const info =
        \\const Self = @This();
        \\min: comptime_int,
        \\max: comptime_int,
        \\pub fn from(comptime T: type) Self {
        \\    return switch (T) {
        \\        f32 => .{ .min = -4, .max = 10 },
        \\        f64 => .{ .max = 1 << 53, .min = lower },
        \\        else => unreachable,
        \\    };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Info = @import("info.zig");
        \\export fn start() u8 {
        \\    const a = Info.from(f32);
        \\    const b = Info.from(f64);
        \\    if (b.max != 9007199254740992) return 0;
        \\    return a.max + a.min - b.min;
        \\}
        },
        .{ .path = "info.zig", .bytes = info ++ "const lower = -22;" },
    };
    try tests.checkFiles(&s, &files, "start", 28);
    files[1].bytes = info ++ "const lower = -36;";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "assigning a factory result to a parameter copy reads the old fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Pair(comptime T: type) type { return struct { a: T, b: T }; }
        \\fn Other(comptime T: type) type { return struct { a: T, b: T }; }
        \\fn make(comptime T: type) Pair(T) { return .{ .a = 3, .b = 8 }; }
        \\fn check(comptime T: type, original: Pair(T)) T {
        \\    var p = original;
        \\    p = change(T, p, p.a);
        \\    if (original.a != 3 or original.b != 8) return 0;
        \\    return p.a * 10 + p.b;
        \\}
        \\export fn start() u8 { return check(u8, make(u8)); }
        \\fn change(comptime T: type, p: Pair(T), bias: T)
    ;
    const body = "(T) { return .{ .a = p.b + bias, .b = p.a }; }";
    try tests.checkSource(&s, source ++ " Pair" ++ body, "start", 113);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ " Other" ++ body, "start"));
}

test "computed factory fields preserve both integer words through an optional result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Bits(comptime T: type) type {
        \\    return switch (T) { f32, f64 => u64, f80, f128 => u128, else => unreachable };
        \\}
        \\fn Box(comptime T: type) type {
        \\    const N = Bits(T);
        \\    return struct { n: N, other: Bits(T), mark: bool };
        \\}
        \\fn make(comptime T: type, ok: bool) ?Box(T) {
        \\    if (!ok) return null;
        \\    return .{ .n = 0x290000000000000001, .other = 0x10000000000000002, .mark = true };
        \\}
        \\export fn run() u8 {
        \\    const b = make(f80, true) orelse return 0;
        \\    return if (b.mark and b.other == 0x10000000000000002 and b.n == 0x290000000000000001) 42 else 1;
        \\}
    , "run", 42);
}

test "computed record parameters use the producing factory specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Decimal(comptime T: type) type {
        \\    return struct { mantissa: T, sign: bool };
        \\}
        \\fn make(comptime T: type, n: T) Decimal(T) {
        \\    return .{ .mantissa = n, .sign = true };
        \\}
        \\fn render(comptime T: type, d: Decimal(T)) T {
        \\    return if (d.sign) d.mantissa + 1 else d.mantissa;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { return render(u8, make(u8, 6)); }", "start", 7);
    try tests.checkSource(&s, source ++ "export fn start() u16 { return render(u16, make(u16, 300)); }", "start", 301);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "export fn start() u16 { return render(u16, make(u8, 6)); }", "start"));
}

test "method calls and function addresses follow sibling and file aliases across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn plus(n: u8) u8 { return n + 10; }
        \\const alias = plus;
        \\fn use(f: *const fn(u8) u8, n: u8) u8 { return f(n); }
        \\fn run(comptime tables: anytype, n: u8) u8 { return tables.indirect(n); }
        \\export fn start() u8 { return use(&A.direct, 1) + use(&A.indirect, 2) + run(&A, 3); }
        \\const A = struct {
        \\    fn direct(n: u8) u8 { return n + 3; }
        \\    const indirect = selected;
        \\    const selected =
    ;
    try tests.checkSource(&s, source ++ " alias; };", "start", 29);
    try tests.checkSource(&s, source ++ " direct; };", "start", 15);
    try testing.expectError(error.NameTooDeep, s.begin(source ++ " indirect; };", "start"));
    try tests.checkSource(&s, source ++ " alias; };", "start", 29);
}

test "comptime type addresses specialize by declaration across edits" {
    const source =
        \\const A = struct {
        \\    const T = u16;
        \\    fn add(n: u8) u8 { return n + 10; }
        \\};
        \\const B = struct {
        \\    const T = u16;
        \\    fn add(n: u8) u8 { return n + offset; }
        \\};
        \\fn identify(comptime tables: anytype, n: u8) u8 {
        \\    if (tables.T != u16) return 0;
        \\    if (tables.* == A) return tables.add(n);
        \\    if (tables.* == B) return tables.add(n) + 1;
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    const tables = if (true) &A else &B;
        \\    return identify(tables, 2) + identify(&B, 3);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "const offset = 20;", "start", 36);
    try tests.checkSource(&s, source ++ "const offset = 26;", "start", 42);
}

test "qualified array parameter bounds follow edits in the declaring namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const limits = struct { pub const size = 7; };
        \\export fn start() u8 {
        \\    var buf: [3]u8 = undefined;
        \\    lib.fill(&buf);
        \\    return buf[2];
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\const limits = @import("limits.zig");
        \\pub fn fill(buf: *[limits.size]u8) void { buf[2] = 42; }
        },
        .{ .path = "limits.zig", .bytes = "pub const size = 3;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "pub const size = 4;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    var clean = Session.init(testing.allocator);
    defer clean.deinit();
    try testing.expectError(error.TypeMismatch, clean.beginFiles(&files, "start"));
}

test "an unqualified array parameter bound follows the callee's imported constant" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\const n = 7;
        \\export fn start() u8 { return api.take([_]u8
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "{ 9, 42 }); }" },
        .{ .path = "api.zig", .bytes =
        \\const n = @import("bounds.zig").size;
        \\pub fn take(a: [n]u8) u8 { return a[a.len - 1]; }
        },
        .{ .path = "bounds.zig", .bytes = "pub const size: usize = 2;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "pub const size: usize = 3;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = root ++ "{ 9, 42, 13 }); }";
    try tests.checkFiles(&s, &files, "start", 13);
}

test "named comptime record arguments retain string descriptors and the active payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Config = struct {
        \\    parts: []const []const u8,
        \\    result: union(enum) { none, amount: usize },
        \\};
        \\fn read(comptime c: Config) usize {
        \\    switch (c.result) {
        \\        .amount => |n| return n + c.parts[1][0],
        \\        .none => return c.parts[0].len,
        \\    }
        \\}
        \\export fn start() usize {
        \\    return read(.{ .parts = &.{ "", "xy" }, .result = .{ .amount = 7 } }) +
        \\        read(.{ .parts = &.{"abc"}, .result = .none });
        \\}
    , "start", 130);
}

test "named comptime record arguments select contextual literals across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const policy = @import("policy.zig");
        \\const first = policy.allow(if (choose) .{ .major = 30, .minor = 0 } else .{ .major = 2, .minor = 28 });
        \\const second = policy.allow(if (choose) .{ .major = 28, .minor = 0 } else .{ .major = 2, .minor = 25 });
        \\export fn start() u8 { return (if (first) @as(u8, 4) else 0) + (if (second) @as(u8, 2) else 0); }
    ;
    const policy =
        \\const api = @import("api.zig");
        \\pub inline fn allow(comptime v: api.Release) bool {
        \\    return comptime blk: {
        \\        if (v.major == 2) break :blk v.minor >= limit;
        \\        if (v.major == 28) break :blk true else break :blk false;
        \\    };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const choose = false;" ++ root },
        .{ .path = "policy.zig", .bytes = "const limit = 27;" ++ policy },
        .{ .path = "api.zig", .bytes = "pub const Release = @import(\"Release.zig\");" },
        .{ .path = "Release.zig", .bytes = "major: usize, minor: usize, pre: ?[]const u8 = null," },
    };
    try tests.checkFiles(&s, &files, "start", 4);
    files[0].bytes = "const choose = true;" ++ root;
    try tests.checkFiles(&s, &files, "start", 2);
    files[0].bytes = "const choose = false;" ++ root;
    try tests.checkFiles(&s, &files, "start", 4);
    files[1].bytes = "const limit = 25;" ++ policy;
    try tests.checkFiles(&s, &files, "start", 6);
    try tests.checkFiles(&s, &files, "start", 6);
    try testing.expect(s.committed.?.reused != 0);
}

test "named comptime record arguments preserve file constants in factory captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Options = struct { enabled: bool = true, size: usize = 39 };
        \\fn Make(comptime opts: Options) type {
        \\    return struct {
        \\        fn read() u8 { return if (opts.enabled) opts.size else 7; }
        \\    };
        \\}
        \\export fn start() u8 { return Make(config).read(); }
        \\const config: Options =
    ;
    try tests.checkSource(&s, body ++ ".{};", "start", 39);
    try tests.checkSource(&s, body ++ ".{ .enabled = false };", "start", 7);
}

test "factory options preserve optional enum fields across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const modes: Session.Source = .{ .path = "modes.zig", .bytes = "pub const Mode = enum { small, large };" };
    const head =
        \\const Mode = @import("modes.zig").Mode;
        \\const Options = struct { mode: ?Mode = null, enabled: bool = true };
        \\fn Make(comptime T: type, comptime opts: Options) type {
        \\    if (opts.mode) |m| {
        \\        if (m == .small) return struct { fn read() u8 { return 3; } };
        \\    }
        \\    return struct {
        \\        fn read() u8 {
        \\            if (!opts.enabled) return 7;
        \\            if (opts.mode) |m| return if (m == .large) 42 else 99;
        \\            return @sizeOf(T);
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Wrap(u16).read(); }
        \\fn Wrap(comptime T: type) type { return Make(T,
    ;
    var root: Session.Source = .{ .path = "root.zig", .bytes = head ++ ".{ .mode = null }); }" };
    try tests.checkFiles(&s, &.{ root, modes }, "start", 2);
    root.bytes = head ++ ".{ .mode = .small }); }";
    try tests.checkFiles(&s, &.{ root, modes }, "start", 3);
    root.bytes = head ++ ".{ .mode = .large }); }";
    try tests.checkFiles(&s, &.{ root, modes }, "start", 42);
    root.bytes = head ++ ".{ .enabled = false }); }";
    try tests.checkFiles(&s, &.{ root, modes }, "start", 7);
}

test "factory sibling constants project captured record fields per specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { enabled: bool, size: u8 };
        \\fn Make(comptime opts: Options) type {
        \\    return struct {
        \\        const size = opts.size;
        \\        const enabled = opts.enabled;
        \\        fn read() u8 { return if (enabled) size else 2; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    return Make(.{ .enabled = true, .size = 5 }).read() * 10 + Make(.{ .enabled = false, .size = 9 }).read();
        \\}
    , "start", 52);
}

test "named comptime record arguments reject runtime fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.RuntimeArgument, s.compile(
        \\const Options = struct { size: u8 };
        \\fn read(comptime opts: Options) u8 { return opts.size; }
        \\fn run(n: u8) u8 { return read(.{ .size = n }); }
        \\export fn start() u8 { return run(42); }
    , "start"));
}

test "anytype preserves singleton error identity across calls and edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const fail = "fn fail(err: anytype) @TypeOf(err) { return err; }";
    const prefix =
        \\fn choose(first: bool) error{Red, Blue}!void {
        \\    if (first) return fail(
    ;
    const suffix =
        \\);
        \\    return fail(error.Red);
        \\}
        \\fn code(first: bool) u32 {
        \\    choose(first) catch |err| return if (err == error.Red) 2 else 7;
        \\    return 0;
        \\}
        \\export fn start() u32 { return code(true) * 10 + code(false); }
    ;
    try tests.checkSource(&s, fail ++ prefix ++ "error.Blue" ++ suffix, "start", 72);
    try testing.expectError(error.TypeMismatch, s.begin(fail ++ prefix ++ "@as(error{Blue, Green}, error.Blue)" ++ suffix, "start"));
    try tests.checkSource(&s, fail ++ prefix ++ "error.Red" ++ suffix, "start", 22);
    const known = "fn fail(comptime err: anytype) @TypeOf(err) { return err; }";
    try tests.checkSource(&s, known ++ prefix ++ "error.Blue" ++ suffix, "start", 72);
}

test "a boolean coerces to its error union peer in a typed call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn pair(a: anytype, b: anytype) bool { return inner(@TypeOf(a, b), a, b); }
        \\fn inner(comptime T: type, a: T, b: T) bool {
        \\    return (a catch return false) == (b catch return false);
        \\}
        \\fn check(actual: error{Missing}!bool) bool { return pair(true, actual); }
        \\export fn start() u8 {
        \\    if (!check(true) or check(false) or check(error.Missing)) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "anytype forwards an error union peer type and both values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn outer(a: anytype, b: anytype) u32 {
        \\    const T = @TypeOf(a, b);
        \\    return inner(T, a, b);
        \\}
        \\fn inner(comptime T: type, a: T, b: T) u32 {
        \\    if (T != error{Z}!u32) return 0;
        \\    const x = a catch return 0;
        \\    const y = b catch |err| return inspect(.{ x, err });
        \\    return x + y;
        \\}
        \\fn inspect(pair: anytype) u32 {
        \\    return pair[0] + code(@TypeOf(pair[1]), pair[1]);
        \\}
        \\fn code(comptime T: type, err: T) u32 {
        \\    return if (err == error.Z) 30 else 0;
        \\}
        \\export fn start() u32 {
        \\    const a: error{Z}!u32 = 12;
        \\    const b: error{Z}!u32 = error.Z;
        \\    if (outer(a, a) != 24 or outer(b, b) != 0) return 1;
        \\    return outer(a, b);
        \\}
    , "start", 42);
}

test "factory result captures a type read from a mutable local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Buffer(comptime n: usize) type {
        \\    var element = u8;
        \\    _ = &element;
        \\    const T = element;
        \\    return struct { data: [n]T };
        \\}
        \\export fn start() u8 {
        \\    var b: Buffer(5) = undefined;
        \\    b.data[4] = 42;
        \\    return b.data[4];
        \\}
    , "start", 42);
}

test "factory result forwards a specialized record with an array field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn List(comptime T: type) type { return Buffer(T, 7); }
        \\fn Buffer(comptime T: type, comptime n: usize) type {
        \\    return struct { items: []T, length: usize, data: [n]T };
        \\}
        \\export fn start() usize {
        \\    var b: List(i32) = undefined;
        \\    b.length = 3;
        \\    return b.length + b.data.len;
        \\}
    , "start", 10);
}

test "a qualified result factory branches on a constant enum method" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = enum(u6) {
        \\    one, two, four,
        \\    fn bytes(a: A) usize { return @as(usize, 1) << @backingInt(a); }
        \\};
        \\const ns = struct {
        \\    fn Pick(comptime a: A) type {
        \\        if (a.bytes() == 4) return u32;
        \\        return u8;
        \\    }
        \\};
        \\fn amount(comptime a: A) ns.Pick(a) { if (a == .four) return 300; return 7; }
        \\export fn start() u8 { return @intCast(amount(.four) - 270 + amount(.one)); }
    , "start", 37);
}

test "conditional result promotes integer literals and preserves typed arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn twice(x: anytype) if (@TypeOf(x) == comptime_int) comptime_float else @TypeOf(x) {
        \\    return x * 2.0;
        \\}
        \\export fn start() u8 {
        \\    if (@TypeOf(twice(-3)) != comptime_float or twice(-3) != -6.0) return 1;
        \\    const y = twice(@as(f32, -0.25));
        \\    if (@TypeOf(y) != f32 or y != -0.5) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "computed result can return the comptime float argument type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Result(T: type) type { return switch (@typeInfo(T)) { .int => u8, else => T }; }
        \\fn root(x: anytype) Result(@TypeOf(x)) { return @sqrt(x); }
        \\export fn start() u8 {
        \\    const y = root(0.0625);
        \\    if (@TypeOf(y) != comptime_float or y != 0.25) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "computed result follows the scalar or vector shape of a runtime argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Shape(comptime T: type, comptime Lane: type) type {
        \\    return switch (@typeInfo(T)) {
        \\        .vector => |v| @Vector(v.len, Lane),
        \\        else => Lane,
        \\    };
        \\}
        \\fn sign(x: anytype) Shape(@TypeOf(x), bool) {
        \\    const I = Shape(@TypeOf(x), i32);
        \\    const zero: I = if (@typeInfo(I) == .vector) @splat(0) else 0;
        \\    return @as(I, @bitCast(x)) < zero;
        \\}
        \\export fn start() u8 {
        \\    if (!sign(@as(f32, -0.0)) or sign(@as(f32, 0.0))) return 1;
        \\    const v = sign(@as(@Vector(4, f32), .{ -0.0, 0.0, 3.25, -2.5 }));
        \\    if (!v[0] or v[1] or v[2] or !v[3]) return 2;
        \\    return 0;
        \\}
    , "start", 0);
}

test "recursive factory pointers and methods bind the current specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Node(comptime T: type) type {
        \\    return struct {
        \\        value: T,
        \\        next: ?*Node(T),
        \\        fn get(n: *const Node(T)) T { return n.value; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var a = Node(u8){ .value = 42, .next = null };
        \\    var b = Node(u32){ .value = 513, .next = null };
        \\    return if (b.get() == 513) a.get() else 0;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    try tests.checkSource(&s, "const unrelated = 0;\n" ++ source, "start", 42);
    try testing.expect(s.committed.?.reused >= 2);
}

test "signature records and nested unions retain each captured type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Box(comptime T: type) type { return struct { value: union { n: T } }; }
        \\fn read(comptime T: type, x: struct { n: T }, comptime y: struct { n: T }) struct { sum: T } {
        \\    return .{ .sum = x.n + y.n };
        \\}
        \\export fn start() u8 {
        \\    var small = Box(u8){ .value = .{ .n = 17 } };
        \\    small.value.n = 40;
        \\    const large = Box(u32){ .value = .{ .n = 512 } };
        \\    var a = read(u8, .{ .n = small.value.n }, .{ .n = 1 });
        \\    const b = read(u32, .{ .n = large.value.n }, .{ .n = 3 });
        \\    a = read(u8, .{ .n = a.sum }, .{ .n = 1 });
        \\    return if (b.sum == 515) a.sum else 0;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    try tests.checkSource(&s, "const unrelated = 0;\n" ++ source, "start", 42);
    try testing.expect(s.committed.?.reused >= 2);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn Box(comptime T: type) type { return struct { val: union { n: T } }; }
        \\export fn start() u8 {
        \\    const a = Box(i8){ .val = .{ .n = 42 } };
        \\    const b = Box(u8){ .val = a.val };
        \\    return b.val.n;
        \\}
    , "start"));
}

test "optional pointer factory fields retain the caller's recursive type without laying it out" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const Self = @This();
        \\const Node = struct { owner: Self };
        \\const Alias = Node;
        \\const Other = struct { owner: Self };
        \\a: lib.Wrap(?*Node),
        \\b: lib.Wrap(?*Alias),
        \\c: lib.Wrap(?*Other),
        \\d: lib.Wrap(?*const Node),
        \\e: lib.Wrap(?*anyopaque),
        \\f: lib.Wrap(?*const anyopaque),
        \\tail: u8,
        \\var state: Self = .{ .a = undefined, .b = undefined, .c = undefined, .d = undefined, .e = undefined, .f = undefined, .tail = 42 };
        \\export fn start() u8 { return state.tail; }
    ;
    const wrap = "pub fn Wrap(comptime T: type) type { return extern struct { payload: T";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = wrap ++ " }; }" },
    };
    for ([_]u32{ 8, 16 }) |size| {
        try tests.checkFiles(&s, &files, "start", 42);
        const fields = s.committed.?.units.get("start").?.bindings()[0].kind.global.ty.record.fields;
        const a = fields[0].ty.record;
        try testing.expectEqual(size, a.layout.size);
        try testing.expectEqual(8, a.layout.alignment);
        try testing.expectEqual(6 * size, fields[6].offset);
        try testing.expect(a.sameType(fields[1].ty.record));
        try testing.expect(!a.sameType(fields[2].ty.record));
        try testing.expect(!a.sameType(fields[3].ty.record));
        const erased = fields[4].ty.record;
        try testing.expect(!a.sameType(erased));
        try testing.expect(!erased.sameType(fields[5].ty.record));
        files[1].bytes = wrap ++ ", suffix: u8 }; }";
    }
}

test "global field constructors check the specialized parameter and replay the returned literal" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const Self = @This();
        \\const Node = struct { owner: Self };
        \\head: lib.Wrap(?*Node),
        \\tail: u8,
        \\const initial: Self = blk: {
        \\    break :blk .{ .tail = 42, .head = .make(
    ;
    const end = ") }; }; var state: Self = .initial; export fn start() u8 { return state.tail; }";
    const wrap =
        \\pub fn Wrap(comptime T: type) type {
        \\    return extern struct {
        \\        payload: T, marker: u8,
        \\        const Self = @This();
        \\        pub fn make(value:
    ;
    const result = "return .{ .marker = 17, .payload = value }; } }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "null" ++ end },
        .{ .path = "lib.zig", .bytes = wrap ++ " T) Self { " ++ result },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 0, 0, 0, 0, 17 }, s.committed.?.data.get("root.zig:state").?.bytes[0..9]);
    files[1].bytes = wrap ++ " u64) Self { " ++ result;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = wrap ++ " T) Other { " ++ result ++ " const Other = extern struct { payload: ?*u8, marker: u8 };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = wrap ++ " T) Self { stop(); " ++ result ++ " fn stop() void { @compileError(\"stop\"); }";
    try testing.expectError(error.UnsupportedExpression, s.beginFiles(&files, "start"));
    files[1].bytes = wrap ++ " T) Self { return .{ .payload = value, .marker = 39 }; } }; }";
    files[0].bytes = root ++ "12" ++ end;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    try testing.expectEqual(17, s.committed.?.data.get("root.zig:state").?.bytes[8]);
    files[0].bytes = root ++ "null" ++ end;
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqual(39, s.committed.?.data.get("root.zig:state").?.bytes[8]);
}

test "aggregate peers forward through a dependent parameter type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn add(comptime T: type, a: []const T, b: []const T) T { return a[0] + b[1]; }
        \\fn inner(comptime T: type, a: T, b: T) u32 {
        \\    if (@TypeOf(a) != T or @TypeOf(b) != T) return 0;
        \\    switch (@typeInfo(@TypeOf(b))) {
        \\        .array => |info| return add(info.child, &a, &b),
        \\        else => return a[0] + b[1],
        \\    }
        \\}
        \\inline fn pair(a: anytype, b: anytype) u32 {
        \\    const T = @TypeOf(a, b);
        \\    return inner(T, a, b);
        \\}
        \\export fn start() u32 {
        \\    var b: [2:0]u32 = .{ 3, 40 };
        \\    _ = &b;
        \\    const S = struct { u32, u32 };
        \\    if (pair(S{ 5, 7 }, S{ 9, 8 }) != 13) return 1;
        \\    if (pair(b, [2]u32{ 5, 9 }) != 12) return 2;
        \\    return pair([2:0]u32{ 2, 7 }, b);
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn first(comptime T: type, a: T) u8 { return a[0]; }
        \\export fn start() u8 { return first([1:7]u8, [1:0]u8{3}); }
    , "start"));
}

test "singleton arguments retain their types across peer resolution and specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn classify(comptime T: type, a: T, b: T) u8 {
        \\    if (@TypeOf(a) != @TypeOf(b)) return 9;
        \\    switch (@typeInfo(@TypeOf(b))) {
        \\        .null => return 1,
        \\        .undefined => return 2,
        \\        else => return 3,
        \\    }
        \\}
        \\fn pair(a: anytype, b: anytype) u8 {
        \\    return classify(@TypeOf(a, b), a, b);
        \\}
        \\export fn start() u8 {
        \\    const none: ?u32 = null;
        \\    const unknown: ?u32 = undefined;
        \\    if (@TypeOf(unknown, null) != ?u32) return 8;
        \\    if (@TypeOf(none, null) != ?u32) return 4;
        \\    if (@TypeOf(undefined, none) != ?u32) return 5;
        \\    if (@TypeOf(null, undefined) != @TypeOf(null)) return 6;
        \\    if (@TypeOf(undefined, @as(u16, 1)) != u16) return 7;
        \\    return
    ;
    const good = prefix ++ " pair(null, null) * 10 + pair(undefined, undefined) + pair(undefined, null); }";
    try tests.checkSource(&s, good, "start", 13);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ " classify(@TypeOf(null), null, none); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ " classify(@TypeOf(undefined), null, undefined); }", "start"));
    try tests.checkSource(&s, good, "start", 13);
}

test "imported extern factories lay out lexical types again after edits on either side" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const packet =
        \\const types = @import("types.zig");
        \\pub const Packet = extern struct {
        \\    first: u8, cell: types.Wrap(Code), tail: u8,
        \\    const Code =
    ;
    const wrap = "pub fn Wrap(comptime T: type) type { return extern struct { payload: T";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    return @sizeOf(lib.Packet) + @alignOf(lib.Packet) +
        \\        @offsetOf(lib.Packet, "cell") + @offsetOf(lib.Packet, "tail");
        \\}
        },
        .{ .path = "lib.zig", .bytes = packet ++ " enum(u32) { a, b }; };" },
        .{ .path = "types.zig", .bytes = wrap ++ " }; }" },
        .{ .path = "bits.zig", .bytes = "pub const Half = u16;" },
    };
    try tests.checkFiles(&s, &files, "start", 12 + 4 + 4 + 8);
    files[1].bytes = packet ++ " packed struct(u32) { lo: u16, hi: u16 }; };";
    try tests.checkFiles(&s, &files, "start", 12 + 4 + 4 + 8);
    files[1].bytes = packet ++ " packed struct(u32) { lo: u16, hi: @import(\"bits.zig\").Half }; };";
    try tests.checkFiles(&s, &files, "start", 12 + 4 + 4 + 8);
    files[3].bytes = "pub const Half = u8;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = packet ++ " packed struct(u24) { lo: u16, hi: u8 }; };";
    try testing.expectError(error.UnsupportedSignature, s.beginFiles(&files, "start"));
    files[1].bytes = packet ++ " packed struct(u16) { lo: u7, hi: u9 }; };";
    try tests.checkFiles(&s, &files, "start", 6 + 2 + 2 + 4);
    files[1].bytes = packet ++ " enum(u16) { a, b }; };";
    try tests.checkFiles(&s, &files, "start", 6 + 2 + 2 + 4);
    files[2].bytes = wrap ++ ", extra: u8 }; }";
    try tests.checkFiles(&s, &files, "start", 8 + 2 + 2 + 6);
    files[2].bytes = "fn Wrap(comptime T: type) type { return extern struct { payload: T, extra: u8 }; }";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
    files[2].bytes = wrap ++ ", extra: u8 }; }";
    files[1].bytes = packet ++ " enum { a, b }; };";
    try testing.expectError(error.UnsupportedEnum, s.beginFiles(&files, "start"));
    files[1].bytes = packet ++ " enum(u32) { a = 1, b = 1 }; };";
    try testing.expectError(error.DuplicateEnumTag, s.beginFiles(&files, "start"));
    files[1].bytes = packet ++ " f32; };";
    try tests.checkFiles(&s, &files, "start", 16 + 4 + 4 + 12);
    files[1].bytes = "const types = @import(\"types.zig\"); pub const Packet = extern struct { first: u8, cell: types.Wrap(u64), tail: u8 };";
    try tests.checkFiles(&s, &files, "start", 32 + 8 + 8 + 24);
    files[0].bytes = packet ++ " enum(u16) { a, b }; }; export fn start() u8 { return @sizeOf(Packet); }";
    try tests.checkFiles(&s, &files, "start", 8);
}

test "dependent field calls select the inferred argument's namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn width(x: anytype, y: @TypeOf(x).Inner()) u8 { return @bitSizeOf(@TypeOf(y)); }
        \\export fn start() u8 {
        \\    const A = struct { fn Inner() type { return u9; } };
    ;
    const suffix =
        \\    return width(A{}, 300) + width(B{}, 300);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "const B = struct { fn Inner() type { return u32; } };" ++ suffix, "start", 41);
    try tests.checkSource(&s, prefix ++ "const B = struct { fn Inner() type { return u16; } };" ++ suffix, "start", 25);
}

test "a type parameter's field call supplies the next argument's scalar type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Flag = struct { fn Item() type { return bool; } };
        \\fn flag(comptime T: type, x: T.Item()) @TypeOf(x) { return x; }
        \\export fn start() u8 { return @intFromBool(flag(Flag, true)); }
    ;
    try tests.checkSource(&s, source, "start", 1);
}

test "dependent field calls pass inferred wide types to the type function" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Math = struct {
        \\    fn Shift(comptime T: type) type {
        \\        const bits: u16 = @typeInfo(T).int.bits;
        \\        const count = 16 - @clz(bits - 1);
        \\        return @Int(.unsigned, count);
        \\    }
        \\};
        \\fn shift(x: anytype, y: Math.Shift(@TypeOf(x))) @TypeOf(x) { return x <<| y; }
        \\export fn start() u8 { return @truncate(shift(@as(u128, 3), 127)); }
    , "start", 255);
}

test "inline for calls distinct generic functions in array order across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const add = @import("lib.zig").add;
        \\fn twice(x: anytype) u8 { return x * 2; }
        \\export fn start() u8 {
        \\    var n: u8 = 5;
        \\    inline for (ops) |op| n = op(n);
        \\    return n;
        \\}
        \\const ops = &[_]fn (anytype) u8{
    ;
    const lib: Session.Source = .{ .path = "lib.zig", .bytes = "pub fn add(x: anytype) u8 { return x + 3; }" };
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = source ++ "add, twice };" }, lib }, "start", 16);
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = source ++ "twice, add };" }, lib }, "start", 13);
}

test "indexed functions follow index and initializer edits before specialization" {
    const functions =
        \\fn first(x: anytype) u8 { return x + 1; }
        \\fn second(x: anytype) u8 { return x + 7; }
    ;
    const table = functions ++ "const table = [_]fn (anytype) u8{ first, second };";
    const call = "export fn start() u8 { return table[index](@as(u8, 10)); }";
    const zero = "const index = 0;" ++ call;
    const one = "const index = 1;" ++ call;
    try checkRevisions(&.{
        .{ table ++ zero, 11, 2, 0 },
        .{ table ++ one, 17, 2, 0 },
        .{ "const unrelated = 42;" ++ table ++ one, 17, 2, 2 },
        .{ functions ++ "const table = [_]fn (anytype) u8{ second, first };" ++ one, 11, 2, 0 },
    });
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.IndexOutOfBounds, s.compile(table ++ "const index = 2;" ++ call, "start"));
    try testing.expectError(error.RuntimeArgument, s.compile(table ++
        \\fn pick(i: usize) u8 { return table[i](@as(u8, 10)); }
        \\export fn start() u8 { return pick(1); }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.compile(functions ++
        \\fn wrong(x: u8) u8 { return x; }
        \\const table = [_]fn (anytype) u8{ wrong, second };
    ++ one, "start"));
}

test "indexed reflection sees the unspecialized prototype across edits" {
    const body =
        \\export fn start() u32 {
        \\    const info = @typeInfo(@TypeOf(table[1])).@"fn";
        \\    if (!info.is_generic or info.param_types[0] != null) return 0;
        \\    const x = table[1](@as(u8, 10));
        \\    if (info.return_type == u8) return x + 8;
        \\    return x + 16;
        \\}
    ;
    const narrow =
        \\fn unused(_: anytype) u8 { @compileError("unused"); }
        \\fn add(x: anytype) u8 { return x + 7; }
        \\const table = [_]fn (anytype) u8{ unused, add };
    ;
    const wide =
        \\fn add(x: anytype) u16 { return x + 7; }
        \\const table = [_]fn (anytype) u16{ unused, add };
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, narrow ++ body, "start", 25);
    try tests.checkSource(&s, "fn unused(_: anytype) u16 { unreachable; }" ++ wide ++ body, "start", 33);
    try testing.expectError(error.TypeMismatch, s.begin("fn unused(_: anytype) u8 { unreachable; }" ++ wide ++ body, "start"));
}

test "a captured comptime record calls its checked function field without a receiver" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const Op = struct { apply: fn (u8) u8 };
        \\    const S = struct {
        \\        fn run(comptime op: Op) u8 { return op.apply(11); }
    ;
    const suffix = "}; return S.run(Op{ .apply = S.step }); }";
    try tests.checkSource(&s, prefix ++ "fn step(x: u8) u8 { return x + 7; }" ++ suffix, "start", 18);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "fn step(_: u16) u8 { return 18; }" ++ suffix, "start"));
}

test "comptime table reads track the field type, initializer and unselected prototypes" {
    const functions =
        \\fn inc(x: u8) u8 { return x + 2; }
        \\fn dec(x: u8) u8 { return x - 3; }
    ;
    const schema = "const Op = struct { name: []const u8, apply: fn (u8) u8 };";
    const table = "const ops = [_]Op{ .{ .apply = inc, .name = \"i\" }, .{ .name = \"d\", .apply = dec } };";
    const call = "export fn start() u8 { return ops[0].apply(10); }";
    const source = functions ++ schema ++ table ++ call;
    try checkRevisions(&.{
        .{ source, 12, 2, 0 },
        .{ "const unrelated = 9;" ++ source, 12, 2, 2 },
        .{ functions ++ schema ++ "const ops = [_]Op{ .{ .name = \"d\", .apply = dec } };" ++ call, 7, 2, 0 },
    });
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 12);
    try testing.expectError(error.TypeMismatch, s.begin(functions ++ "const Op = struct { name: []const u8, apply: fn (u16) u8 };" ++ table ++ call, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("fn inc(x: u8) u8 { return x + 2; } fn dec(_: u16) u8 { unreachable; }" ++ schema ++ table ++ call, "start"));
    try testing.expectError(error.ArgumentCount, s.begin(functions ++ schema ++ table ++ "export fn start() u8 { return ops[0].apply(); }", "start"));
}

test "an address returned through anytype keeps its local namespace identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const A = struct {
        \\        fn addr(f: anytype) *const @TypeOf(f) { return &f; }
        \\        fn value() u8 { return 19; }
        \\        const list = &[_]*const fn () u8{addr(value)};
        \\    };
        \\    const B = struct { fn value() u8 { return 23; } };
        \\    if (A.list[0] != &A.value or A.list[0] == &B.value) return 0;
        \\    return A.list[0]();
        \\}
    , "start", 19);
}

test "generic tuple arguments preserve enum and error literal names" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(args: anytype) u8 {
        \\    return @intCast(@tagName(args[0]).len * 10 + @tagName(args[1]).len);
        \\}
        \\export fn start() u8 { return size(.{ .red, .blue }); }
    , "start", 34);
    try tests.checkSource(&s,
        \\fn size(args: anytype) u8 {
        \\    return @intCast(@errorName(args[0]).len * 10 + @errorName(args[1]).len);
        \\}
        \\export fn start() u8 { return size(.{ error.Blue, error.Red }); }
    , "start", 43);
}

test "inline tuple dispatch propagates the selected namespace's error" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const A = struct { fn value() error{}!u8 { return 17; } };
        \\    const B = struct { fn value() error{Stop}!u8 { return error.Stop; } };
        \\    var sum: u8 = 0;
        \\    inline for (.{ A, B }) |T| { sum += T.value() catch return sum; }
        \\    return 0;
        \\}
    , "start", 17);
}

test "indexed calls distinguish bare functions from runtime pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const functions =
        \\fn inc(x: u8) u8 { return x + 3; }
        \\fn dec(x: u8) u8 { return x - 2; }
    ;
    try tests.checkSource(&s, functions ++
        \\export fn start() u8 {
        \\    const table = [_]fn (u8) u8{ inc, dec };
        \\    const f = table[1];
        \\    return f(9);
        \\}
    , "start", 7);
    try tests.checkSource(&s, functions ++
        \\fn pick(i: usize) u8 {
        \\    const table = [_]*const fn (u8) u8{ inc, dec };
        \\    return table[i](9);
        \\}
        \\export fn start() u8 { return pick(0) + pick(1); }
    , "start", 19);
}

test "implicit type arguments specialize fallible calls without a runtime slot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const parse =
        \\fn parse(T: type, x: u8) error{OutOfMemory, ParseZon}!T { return x; }
    ;
    try tests.checkSource(&s, parse ++
        \\export fn start() u8 {
        \\    const wide = parse(u16, 255) catch return 1;
        \\    if (wide + 1 != 256) return 2;
        \\    return parse(u8, 44) catch 3;
        \\}
    , "start", 44);
    try testing.expectError(error.TypeMismatch, s.compile(parse ++
        \\fn bad(x: u8) u8 { return parse(x, 44) catch 3; }
        \\export fn start() u8 { return bad(7); }
    , "start"));
}

test "forwarded local records keep distinct method namespaces through anytype" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn apply(ctx: anytype, key: u32) u32 { return ctx.hash(key); }
        \\fn forward(ctx: anytype, key: u32) u32 { return apply(ctx, key); }
        \\export fn start() u32 {
        \\    const A = struct { fn hash(_: @This(), key: u32) u32 { return key + 13; } };
        \\    const B = struct { fn hash(_: @This(), key: u32) u32 { return key * 3; } };
        \\    return forward(A{}, 8) + forward(B{}, 7);
        \\}
    , "start", 42);
}

test "forwarded local records bind typed parameters in their declaring namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib =
        \\fn inner(comptime T: type, a: T, b: T) u8 { return a.x * 10 + b.x; }
        \\pub inline fn outer(a: anytype, b: anytype) u8 {
        \\    const T = @TypeOf(a, b);
        \\    return inner(T, a, b);
        \\}
    ;
    const root =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const S = struct { x: u8 };
        \\    const U = struct { x: u8 };
        \\    return lib.outer(S{ .x = 4 }, S{ .x = 2 }) + lib.outer(U{ .x = 1 }, U{ .x = 7 });
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib },
    }, "start", 59);
    try testing.expectEqual(3, s.committed.?.units.count());
}

test "local record type arguments specialize by owner and follow layout edits" {
    const prefix =
        \\fn pass(comptime T: type) u8 { _ = T; return 7; }
        \\fn width(comptime T: type) u8 { return @sizeOf(T); }
        \\export fn start() u8 {
        \\    const R = struct {
    ;
    const suffix =
        \\        comptime { if (false) @compileError("check"); }
        \\    };
        \\    const Alias = R;
        \\    const Other = struct { x: u16 };
        \\    return pass(R) + pass(Alias) + pass(Other) + width(R) * 10 + width(Other);
        \\}
    ;
    const first = prefix ++ "x: u16," ++ suffix;
    const empty = prefix ++ suffix;
    try checkRevisions(&.{
        .{ first, 43, 5, 0 },
        .{ empty, 23, 5, 2 },
        .{ "const unrelated = 42;\n" ++ empty, 23, 5, 2 },
        .{ first, 43, 5, 2 },
    });
}

test "local record type arguments retain the enclosing specialization across files" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\fn outer(comptime T: type) u8 {
        \\    const R = struct { x: T };
        \\    return lib.width(R);
        \\}
        \\export fn start() u8 { return outer(u8) * 10 + outer(u32); }
    ;
    const lib = "pub fn width(comptime T: type) u8 { return @sizeOf(T); }";
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib },
    }, "start", 14);
}

test "record type arguments retain nominal specializations across layout edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const A = struct { x: ";
    const suffix =
        \\ };
        \\const B = struct { x: u8 };
        \\fn width(comptime C: type) u8 { return 2 + @sizeOf(C); }
        \\export fn start() u8 { return width(A) * 10 + width(B); }
    ;
    try tests.checkSource(&s, prefix ++ "u8" ++ suffix, "start", 33);
    try testing.expectEqual(3, s.committed.?.units.count());
    try tests.checkSource(&s, prefix ++ "u32" ++ suffix, "start", 63);
    try testing.expectEqual(2, s.committed.?.reused);
    try tests.checkSource(&s, prefix ++ "u32" ++ suffix, "start", 63);
    try testing.expectEqual(3, s.committed.?.reused);
}

test "generic results retain the nominal record and follow its layout edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "const A = extern struct { x: ";
    const suffix =
        \\ };
        \\const B = extern struct { x: u8 };
        \\fn make(comptime T: type) T { return .{ .x = @sizeOf(T) }; }
        \\export fn start() u8 {
        \\    const a: A = make(A);
        \\    const b: B = make(B);
        \\    return @intCast(a.x * 10 + b.x);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "u8" ++ suffix, "start", 11);
    try testing.expectEqual(3, s.committed.?.units.count());
    try tests.checkSource(&s, prefix ++ "u32" ++ suffix, "start", 41);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, prefix ++ "u32" ++ suffix, "start", 41);
    try testing.expectEqual(3, s.committed.?.reused);
}

test "a generic byte view borrows the enum parameter's tag storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u32) { x = 0x12342a56, _ };
        \\fn Bytes(comptime P: type) type {
        \\    const p = @typeInfo(P).pointer;
        \\    var attrs = p.attrs;
        \\    attrs.@"align" = @alignOf(p.child);
        \\    return @Pointer(.one, attrs, [@sizeOf(p.child)]u8, null);
        \\}
        \\fn bytes(p: anytype) Bytes(@TypeOf(p)) { return @ptrCast(@alignCast(p)); }
        \\fn read(key: E) u8 {
        \\    const data = bytes(&key);
        \\    if (data.len != 4 or data[3] != 0x12) return 1;
        \\    return data[1];
        \\}
        \\export fn start() u8 { return read(.x); }
    , "start", 42);
}

test "a specialized field retains its nullable many pointer to a packed sibling" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("table.zig");
        \\const State = struct { table: lib.Table(usize, u8, 13) };
        \\export fn start() u8 {
        \\    var state: State = .{ .table = .{} };
        \\    if (state.table.read(1) != 13) return 1;
        \\    var bytes = [3]u8{ 3, 170, 5 };
        \\    state.table.init(&bytes);
        \\    return state.table.read(1);
        \\}
        },
        .{ .path = "table.zig", .bytes =
        \\pub fn Table(comptime K: type, comptime V: type, comptime limit: u8) type {
        \\    return struct {
        \\        const Entry = packed struct { key: u7, used: u1 };
        \\        items: ?[*]Entry = null,
        \\        pub fn init(self: *@This(), memory: []u8) void {
        \\            self.items = @ptrCast(@alignCast(memory.ptr));
        \\        }
        \\        pub fn read(self: *@This(), idx: K) V {
        \\            if (self.items == null) return limit;
        \\            const it = self.items.? + idx;
        \\            return it[0].key;
        \\        }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "a factory field unwraps a nullable many pointer to its packed member" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Entry = packed struct {
        \\            const Bits = u7;
        \\            const free: Bits = 5;
        \\            key: Bits, used: u1 = 0,
        \\            const slot_free: u8 = @bitCast(Entry{ .key = free });
        \\            pub fn isFree(self: Entry) bool { return @as(u8, @bitCast(self)) == slot_free; }
        \\            fn clear(self: *Entry) void { self.used = 0; self.key = free; }
        \\        };
        \\        items: ?[*]Entry = null,
        \\        size: T = 42,
        \\        fn init(self: *@This(), memory: []u8) void {
        \\            self.items = @ptrCast(@alignCast(memory.ptr));
        \\        }
        \\        fn read(self: @This()) T {
        \\            if (self.items == null) return self.size;
        \\            var it = self.items.? + 2;
        \\            it[0].key = Entry.free;
        \\            it += 1;
        \\            if (it[0].isFree()) return 0;
        \\            self.items.?[3].clear();
        \\            return @intCast(@intFromPtr(it) - @intFromPtr(self.items.?));
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var t: Table(u8) = .{};
        \\    if (t.read() != 42) return 1;
        \\    var bytes = [4]u8{ 1, 2, 131, 170 };
        \\    t.init(&bytes);
        \\    if (t.read() != 3) return 2;
        \\    if (bytes[2] != 133) return 3;
        \\    return bytes[3];
        \\}
    , "start", 5);
}

test "a factory casts bytes to its sibling record with alignment and const checks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Header = struct { counts: [*]T };
        \\        fn put(memory:
    ;
    const tail =
        \\            p.counts = @ptrCast(@alignCast(memory.ptr + 8));
        \\            p.counts[0] = 0x2a01;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var bytes: [16]u8 align(8) = @splat(0);
        \\    Box(u16).put(&bytes);
        \\    return bytes[9];
        \\}
    ;
    const cast = ") void { const p = @as(*Header, @ptrCast(";
    const aligned = cast ++ "@alignCast(memory.ptr)));" ++ tail;
    try tests.checkSource(&s, head ++ " []u8" ++ aligned, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " []const u8" ++ aligned, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " []u8" ++ cast ++ "memory.ptr));" ++ tail, "start"));
}

test "an allocation header pointer keeps the factory member's captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Entry = packed struct { key: u7, used: u1 };
        \\        const Header = struct { keys: [*]T, capacity: u32 };
        \\        items: ?[*]Entry = null,
        \\        fn header(self: @This()) *Header {
        \\            return @ptrCast(@as([*]Header, @ptrCast(@alignCast(self.items.?))) - 1);
        \\        }
        \\        fn keys(self: @This()) [*]T { return self.header().keys; }
        \\        fn read(self: @This()) u32 {
        \\            if (self.items == null) return 42;
        \\            const key = &self.keys()[0];
        \\            if (key.* == .empty) return 0;
        \\            return self.header().capacity;
        \\        }
        \\    };
        \\}
        \\const Key = enum(u32) { empty, full };
        \\export fn start() u8 { const t: Table(Key) = .{}; return @intCast(t.read()); }
    , "start", 42);
}

test "a generic method returns the captured optional enum including tag zero" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Key = enum(u32) { a, b };
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        size: u32 = 2,
        \\        fn get(self: @This(), k: anytype) ?T {
        \\            if (self.size == k) return .a;
        \\            return null;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const t: Table(Key) = .{};
        \\    if (t.get(@as(u32, 1)) != null) return 1;
        \\    return if (t.get(@as(u32, 2)).? == .a) 42 else 2;
        \\}
    , "start", 42);
}

test "a packed member method uses integer aliases from both lexical scopes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Hash = u64;
        \\        const Entry = packed struct {
        \\            const Bits = u7;
        \\            key: Bits, used: u1,
        \\            pub fn fingerprint(hash: Hash) Bits {
        \\                const shift = @typeInfo(Hash).int.bits - @typeInfo(Bits).int.bits;
        \\                return @truncate(hash >> shift);
        \\            }
        \\        };
        \\        size: T = 0,
        \\        fn read(self: @This(), hash: Hash) u8 { return self.size + Entry.fingerprint(hash); }
        \\    };
        \\}
        \\export fn start() u8 { const t: Table(u8) = .{}; return t.read(0x5400000000000000); }
    , "start", 42);
}

test "a bound record local uses its specialization's storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = extern struct { x: u8, y: u32 };
        \\const B = extern struct { y: u16, x: u8 };
        \\fn Bytes(comptime P: type) type {
        \\    const p = @typeInfo(P).pointer;
        \\    var attrs = p.attrs;
        \\    attrs.@"align" = @alignOf(p.child);
        \\    return @Pointer(.one, attrs, [@sizeOf(p.child)]u8, null);
        \\}
        \\fn bytes(p: anytype) Bytes(@TypeOf(p)) { return @ptrCast(@alignCast(p)); }
        \\fn make(comptime T: type, n: u8) T {
        \\    var item: T = undefined;
        \\    @memset(bytes(&item), n);
        \\    item.x = @sizeOf(T);
        \\    return item;
        \\}
        \\export fn start() u8 {
        \\    const a = make(A, 10);
        \\    const b = make(B, 20);
        \\    if (a.y != 0x0a0a0a0a or b.y != 0x1414) return 1;
        \\    return a.x + b.x;
        \\}
    , "start", 12);
}

test "a local record checks its namespace at declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn start() u8 { const R = struct { x: u16, comptime { if (";
    const suffix = ") @compileError(\"check\"); } }; return @sizeOf(R); }";
    try tests.checkSource(&s, prefix ++ "false" ++ suffix, "start", 2);
    try testing.expectError(error.ComptimeError, s.compile(prefix ++ "true" ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ "false" ++ suffix, "start", 2);
}

test "only a referenced nested record runs checks even when the generic ignores the type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn pass(comptime T: type) u8 { _ = T; return 7; }
        \\export fn start() u8 { return A.read(); }
        \\const A = struct {
        \\    const R = struct { x: u16, comptime { if (
    ;
    const body = ") @compileError(\"check\"); } }; fn read() u8 { return ";
    try tests.checkSource(&s, prefix ++ "true" ++ body ++ "1; } };", "start", 1);
    inline for (.{ "pass(R)", "@sizeOf(R)" }, .{ 7, 2 }) |expr, expected| {
        const suffix = body ++ expr ++ "; } };";
        try tests.checkSource(&s, prefix ++ "false" ++ suffix, "start", expected);
        try testing.expectError(error.ComptimeError, s.compile(prefix ++ "true" ++ suffix, "start"));
        try tests.checkSource(&s, prefix ++ "false" ++ suffix, "start", expected);
    }
}

test "a caller slot can point at a named record during the call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Lib = @import("lib.zig");
        \\const State = struct { raw: usize, calls: u32 };
        \\var global: usize = 0;
        \\const Group = struct {
        \\    ptr: *State,
        \\    fn slot(g: Group) **Lib.Box(u32) {
        \\        g.ptr.calls += 1;
    ;
    const tail =
        \\    }
        \\};
        \\fn run(state: *State) u32 {
        \\    const g: Group = .{ .ptr = state };
        \\    var local: Lib.Box(u32) = .{ .value = 7 };
        \\    g.slot().* = &local;
        \\    const ptr = g.slot().*;
        \\    ptr.value += 33;
        \\    return local.value + state.calls;
        \\}
        \\export fn start() u32 {
        \\    var state: State = .{ .raw = 0, .calls = 0 };
        \\    return run(&state);
        \\}
    ;
    const caller = head ++ "return @ptrCast(&g.ptr.raw);" ++ tail;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = caller },
        .{ .path = "lib.zig", .bytes = "pub fn Box(comptime T: type) type { return extern struct { value: T }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "return @ptrCast(&global);" ++ tail;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ "return @ptrFromInt(4096);" ++ tail;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
    files[0].bytes = caller;
    try tests.checkFiles(&s, &files, "start", 42);

    const direct =
        \\const Lib = @import("lib.zig");
        \\var global: usize = 0;
        \\fn slot(raw: *usize) **Lib.Box(u32) { return @ptrCast(raw); }
        \\fn run(raw: *usize) u32 {
        \\    var a: Lib.Box(u32) = .{ .value = 7 };
        \\    var b: Lib.Box(u32) = .{ .value = 30 };
    ;
    const read =
        \\    const saved = slot(raw).*;
        \\    slot(raw).* = &b;
        \\    saved.value += 5;
        \\    const current = slot(raw).*;
        \\    return a.value + current.value;
        \\}
        \\export fn start() u32 { var raw: usize = 0; return run(&raw); }
    ;
    files[0].bytes = direct ++ "slot(raw).* = &a;" ++ read;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = direct ++ "slot(&global).* = &a;" ++ read;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
    files[0].bytes = direct ++ "a.value += 1; slot(raw).* = &Lib.Box(u32){ .value = a.value };" ++ read;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
}

test "factory pointer results distinguish the slot from its pointee" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Lib = @import("lib.zig");
        \\var raw: usize = 0;
        \\var item: u32 = 42;
    ;
    const tail =
        \\Lib.Box(u32) { return @ptrCast(&raw); }
        \\export fn start() u32 {
        \\    raw = @intFromPtr(&item);
        \\    const ptr = slot().*;
        \\    ptr.value += 1;
        \\    return ptr.value;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "fn slot() **" ++ tail },
        .{ .path = "lib.zig", .bytes = "pub fn Box(comptime T: type) type { return extern struct { value: T }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 43);
    files[0].bytes = head ++ "fn slot() *const *" ++ tail;
    try tests.checkFiles(&s, &files, "start", 43);
    files[0].bytes = head ++ "fn slot() **const " ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ "fn slot() ***" ++ tail;
    try testing.expectError(error.UnsupportedSignature, s.beginFiles(&files, "start"));

    const store =
        \\ { return @ptrCast(&raw); }
        \\export fn start() u32 {
        \\    var local: Lib.Box(u32) = .{ .value = 7 };
        \\    slot().* = &local;
        \\    return 0;
        \\}
    ;
    files[0].bytes = head ++ "fn slot() *const *Lib.Box(u32)" ++ store;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ "fn slot() **Lib.Box(u32)" ++ store;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ "fn slot() **Lib.Box(i32)" ++ store;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    const clear =
        \\Lib.Box(u32) { return @ptrCast(&raw); }
        \\export fn start() usize {
        \\    raw = @intFromPtr(&item);
        \\    const ptr = slot().*;
        \\    slot().* = undefined;
        \\    ptr.value += 1;
        \\    if (item != 43) return 0;
        \\    return @intFromPtr(&raw);
        \\}
    ;
    files[0].bytes = head ++ "fn slot() *const *" ++ clear;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ "fn slot() **" ++ clear;
    try s.beginFiles(&files, "start");
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "start", &mem);
    var frames: [4]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    const slot = try graph.execute(&.{}, &frames, &scratch, .{ .blocks = 32 }, &mem);
    try testing.expect(slot != 0);
    for (0..8) |i| try testing.expectError(error.Uninitialized, mem.load(slot + i, 1));
    try s.generate();
    testing.allocator.free(try s.finish());
    files[0].bytes = head ++
        \\fn one() *Lib.Box(u32) { return @ptrCast(&item); }
        \\export fn start() u32 { const ptr = one(); return ptr.value; }
    ;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a factory check demands the nested record in its specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Make(comptime T: type) type {
        \\    return struct {
        \\        const R = struct {
        \\            x: T,
        \\            comptime { if (@sizeOf(T) == 2) @compileError("check"); }
        \\        };
        \\        comptime { if (@sizeOf(R) > 4) @compileError("outer"); }
        \\    };
        \\}
        \\export fn start() u8 { return @sizeOf(Make(u8)) + @sizeOf(Make(
    ;
    try tests.checkSource(&s, prefix ++ "u32)); }", "start", 0);
    try testing.expectError(error.ComptimeError, s.compile(prefix ++ "u16)); }", "start"));
    try tests.checkSource(&s, prefix ++ "u32)); }", "start", 0);
}

test "a factory alias names the current specialization until edited to a distinct record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        n: T = 7,
        \\        const Current =
    ;
    const suffix =
        \\        fn read() T {
        \\            const x: Current = .{};
        \\            if (Current == Box(u8)) return x.n;
        \\            return x.n + 1;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (Box(u16).read() != 8) return 1;
        \\    return Box(u8).read();
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "@This();" ++ suffix, "start", 7);
    try tests.checkSource(&s, prefix ++ "struct { n: T = 7 };" ++ suffix, "start", 8);
    try tests.checkSource(&s, prefix ++ "@This();" ++ suffix, "start", 7);
    try tests.checkSource(&s, prefix ++ "@This(); fn read() T { return @sizeOf(Current); } }; }" ++
        "export fn start() u8 { if (Box(u16).read() != 2) return 0; return Box(u8).read(); }", "start", 1);
}

test "a typed comptime block forwards a factory's frozen tuple projection across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        ptr: [*]const T,
        \\        const Self = @This();
        \\        inline fn make(comptime rows: anytype) Self {
        \\            comptime {
        \\                var items: [rows.len]T = undefined;
        \\                fill(rows, &items);
        \\                const frozen = items;
        \\                const result = Self{ .ptr = &frozen };
        \\                return result;
        \\            }
        \\        }
        \\        fn fill(rows: anytype, items: []T) void {
        \\            for (rows, 0..) |row, i| {
        \\                items[i] = row.@"0".len + row.@"1";
        \\            }
        \\        }
        \\        fn read(self: Self) T { return self.ptr[1]; }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const x: List(usize) = comptime b: {
        \\        var rows: [2]struct { []const u8, usize } = undefined;
        \\        rows[0] = .{ "xyz", 13 };
    ;
    const suffix =
        \\        break :b .make(rows);
        \\    };
        \\    return x.read();
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "rows[1] = .{ \"ab\", 40 };" ++ suffix, "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ "rows[1] = .{ \"longer\", 73 };" ++ suffix, "start", 79);
}

test "factory many-pointer defaults address the sibling array across returns and edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        blank: [*]const u32 = &empty,
    ;
    const suffix =
        \\        const empty = [0]u32{};
        \\        fn make() @This() { return .{}; }
        \\        inline fn frozen() @This() { comptime { const x = @This(){}; return x; } }
        \\        fn read() T {
        \\            const a = make();
        \\            const b: @This() = .{};
        \\            const c = frozen();
        \\            const source: [*]const u32 = &ids;
        \\            if (a.indexes != b.indexes or a.indexes != source) return 1;
        \\            if (a.indexes[0] != 513) return 2;
        \\            return @intCast(c.indexes[1]);
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Box(u8).read(); }
    ;
    const field = "indexes: [*]const u32 = &ids,";
    const ids = "const ids = [2]u32{ 513, 42 };";
    try tests.checkSource(&s, prefix ++ field ++ ids ++ suffix, "start", 42);
    try tests.checkSource(&s, prefix ++ field ++ "const ids = [2]u32{ 513, 79 };" ++ suffix, "start", 79);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "indexes: [*]u32 = &ids," ++ ids ++ suffix, "start"));
    try testing.expectError(error.ArrayLengthMismatch, s.begin(prefix ++ field ++ "const ids = [3]u32{ 513, 42 };" ++ suffix, "start"));
}

test "default pointers share a factory constant after return and follow edits to its bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Box = @import("box.zig").Box;
        \\export fn start() u8 {
        \\    const x = Box(u8).read();
        \\    if (Box(u16).read() != x) return 2;
        \\    return x;
        \\}
    ;
    const prefix =
        \\pub fn Box(comptime T: type) type {
        \\    return struct {
        \\        data: *const Data = &empty,
        \\        const Data = struct { item: T };
        \\        fn make() @This() { return .{}; }
        \\        pub fn read() T {
        \\            const first = make();
        \\            const other: @This() = .{};
        \\            const custom: @This() = .{ .data = &.{ .item = 5 } };
        \\            if (custom.data.item != 5) return 3;
        \\            if (first.data != other.data) return 1;
        \\            return first.data.item;
        \\        }
        \\        const empty = Data{ .item =
    ;
    const suffix = " }; }; }";
    const a = prefix ++ "42" ++ suffix;
    const b = prefix ++ "79" ++ suffix;
    for ([_][:0]const u8{ a, b, "const unrelated = 0;" ++ b, a }, [_]u8{ 42, 79, 79, 42 }, 0..) |lib, expected, i| {
        try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "box.zig", .bytes = lib } }, "start", expected);
        if (i == 2) try testing.expect(s.committed.?.reused >= 2);
    }
}

test "factory scalar defaults evaluate qualified calls and check overridden values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Limits = struct { fn limit(comptime T: type) comptime_int { return (1 << @bitSizeOf(T)) -
    ;
    const factory =
        \\; } };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        n: T = Limits.limit(u8),
        \\        fn read() T { const x: @This() =
    ;
    const suffix = "; return x.n; } }; } export fn start() u16 { return Box(u16).read(); }";
    try tests.checkSource(&s, prefix ++ " 1" ++ factory ++ " .{}" ++ suffix, "start", 255);
    try tests.checkSource(&s, prefix ++ " 3" ++ factory ++ " .{}" ++ suffix, "start", 253);
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ " 257" ++ factory ++ " .{ .n = 12 }" ++ suffix, "start"));
}

test "factory table defaults borrow empty sibling arrays with their element alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        ptr: *const Data = &blank,
        \\        const Data = struct { keys: [*]const []const u8, vals: [*]const T, len: u32 };
        \\        const blank = Data{ .keys = &words, .vals = &values, .len = 7 };
        \\        const words = [0][]const u8{};
        \\        const values = [0]
    ;
    const read =
        \\{};
        \\        fn read(expected: usize) usize {
        \\            const x: @This() = .{};
        \\            if (@intFromPtr(x.ptr.keys) != 0xaaaa_aaaa_aaaa_aab0) return 1;
        \\            if (@intFromPtr(x.ptr.vals) != expected) return 2;
        \\            return x.ptr.len;
        \\        }
        \\    };
        \\}
        \\export fn start() usize {
    ;
    const value = read ++
        \\    const E = @Enum(u0, .exhaustive, &.{"ok"}, &.{0});
        \\    return Box(E).read(0xaaaa_aaaa_aaaa_aaaa);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "T" ++ value, "start", 7);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "u8" ++ value, "start"));
    try tests.checkSource(&s, prefix ++ "T" ++ read ++ "return Box(u32).read(0xaaaa_aaaa_aaaa_aaac); }", "start", 7);
}

test "nested factory tables stride by a descriptor and preserve both levels of const" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Box(comptime V: type) type {
        \\    return struct {
        \\        const Data = struct { keys: [*]
    ;
    const fields = ", values: [*]const V, len: u32 };";
    const suffix = fields ++
        \\        fn read(rows: []const []const u8, vals: []const u8) u8 {
        \\            const t = Data{ .keys = rows.ptr, .values = vals.ptr, .len = 3 };
        \\            if (@intFromPtr(t.keys + 1) - @intFromPtr(t.keys) != 16) return 2;
        \\            const key = t.keys[1];
        \\            if (key.len != 3) return 1;
        \\            return key[2] + t.values[1];
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const rows = [_][]const u8{ "A", "abZ", "qq" };
        \\    const vals = [_]u8{ 3, 11, 22 };
        \\    return Box(u8).read(&rows, &vals);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "const []const u8" ++ suffix, "start", 'Z' + 11);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "[]const u8" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const []u8" ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ "const []const u8" ++ fields ++
        \\        fn size() u8 { return @sizeOf(Data); }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const T = @Enum(u0, .exhaustive, &.{"ok"}, &.{0});
        \\    return Box(T).size();
        \\}
    , "start", 24);
}

test "factory pointers read the nested record in each specialization across layout edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        data: *const Data,
        \\        const Data = struct {
    ;
    const suffix =
        \\            item: T,
        \\        };
        \\        fn read(x: T) T {
        \\            const box: @This() = .{ .data = &.{ .item = x } };
        \\            return box.data.item;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (@sizeOf(Box(u8)) != @sizeOf(usize)) return 1;
        \\    if (Box(u16).read(513) != 513) return 2;
        \\    return Box(u8).read(42);
        \\}
    ;
    const plain = prefix ++ suffix;
    const padded = prefix ++ "pad: u64 = 0," ++ suffix;
    const shifted = "const unrelated = 123;" ++ padded;
    for ([_][:0]const u8{ plain, padded, shifted, plain }, 0..) |source, i| {
        try tests.checkSource(&s, source, "start", 42);
        if (i == 2) try testing.expect(s.committed.?.reused >= 2);
    }
}

test "a nested cursor points back to the exact enclosing specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Box(comptime T: type, comptime U: type) type {
        \\    return struct {
        \\        value: T,
        \\        other: U,
        \\        const Cursor = struct {
        \\            box: *Box(
    ;
    const suffix =
        \\            ),
        \\            pos: usize,
        \\            fn next(it: *Cursor) ?T {
        \\                if (it.pos != 0) return null;
        \\                it.pos += 1;
        \\                return it.box.value;
        \\            }
        \\        };
        \\        fn cursor(self: *@This()) Cursor { return .{ .box = self, .pos = 0 }; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var b: Box(u8, i8) = .{ .value = 7, .other = 3 };
        \\    var it = b.cursor();
        \\    b.value = 42;
        \\    return it.next().?;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "T, U" ++ suffix, "start", 42);
    try testing.expectError(error.UnsupportedSignature, s.begin(prefix ++ "U, T" ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ "T, U" ++ suffix, "start", 42);
}

test "a nested record pointer requires the same factory arguments even at equal width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        data: *const Data,
        \\        const Data = struct { item: T };
        \\        fn make() Data { return .{ .item = 42 }; }
        \\        fn read() T {
        \\            const data = Box(
    ;
    const suffix =
        \\            ).make();
        \\            const box: @This() = .{ .data = &data };
        \\            return box.data.item;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return @intCast(Box(u16).read()); }
    ;
    try tests.checkSource(&s, prefix ++ "u16" ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "i16" ++ suffix, "start"));
}

test "bare nested records specialize by namespace and captures across layout edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Word = u64;
        \\export fn start() u8 { return @import("lib.zig").run(); }
    ;
    const prefix =
        \\fn width(comptime T: type) u8 { return @sizeOf(T); }
        \\const A = struct {
        \\    fn read() u8 { return width(Word) * 10 + @sizeOf(Word); }
        \\    const Word = struct { x:
    ;
    const suffix =
        \\ };
        \\};
        \\const B = struct {
        \\    const Word = struct { x: u16 };
        \\    comptime { if (@sizeOf(Word) != 2) @compileError("layout"); }
        \\    fn read() u8 { return width(B.Word); }
        \\};
        \\fn Make(comptime W: type) type {
        \\    return struct {
        \\        const Word = struct { x: W };
        \\        fn read() u8 { return width(Word) + @sizeOf(Word); }
        \\    };
        \\}
        \\pub fn run() u8 {
        \\    return A.read() + B.read() + Make(u16).read() + Make(i16).read() + Make(u32).read();
        \\}
    ;
    const narrow = prefix ++ "u16" ++ suffix;
    const wide = prefix ++ "u32" ++ suffix;
    for ([_][:0]const u8{ narrow, wide, wide, narrow }, [_]u8{ 40, 62, 62, 40 }, 0..) |lib, expected, i| {
        try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = lib } }, "start", expected);
        // Five distinct width instances, even when four have the same layout.
        try testing.expectEqual(12, s.committed.?.units.count());
        if (i == 2) try testing.expect(s.committed.?.reused >= 6);
    }
}

test "type factories forward named and generated record arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Empty = struct {};
        \\const Item = struct { x: u16 };
        \\fn Context(comptime T: type) type { return struct { pub const Key = T; }; }
        \\fn Box(comptime C: type) type { return struct { context: C, tag: u8 }; }
        \\fn same(comptime A: type, comptime B: type) u8 { return if (A == B) 10 else 0; }
        \\fn width(comptime C: type) u8 { return @sizeOf(Box(C)); }
        \\export fn start() u8 {
        \\    return width(Item) + width(Empty) + width(Context(u8)) +
        \\        same(Context(u8), Context(u8)) + same(Context(u8), Context(u16)) + same(Empty, Context(u8));
        \\}
    ;
    try tests.checkSource(&s, source, "start", 16);
    try tests.checkSource(&s, source, "start", 16);
}

test "generated field aliases follow the inner factory across edits and cycles" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\fn Wrap(comptime T: type) type {
        \\    return struct {
        \\        const Child = Inner(T);
        \\        const Alias = Child;
        \\        x: Alias, y: Child,
        \\        comptime { if (@sizeOf(T) == 1) @compileError("small"); }
        \\    };
        \\}
        \\fn same(comptime A: type, comptime B: type) u8 { return if (A == B) 1 else 0; }
        \\export fn start() u8 {
        \\    return @sizeOf(Wrap(u16)) + @sizeOf(Wrap(u32)) +
        \\        same(Wrap(u16), Wrap(i16)) + same(Wrap(u16), Wrap(u16));
        \\}
        \\const Inner = Make;
        \\fn Make(comptime C: type) type { return struct { data: C,
    ;
    try tests.checkSource(&s, root ++ " }; }", "start", 13);
    try tests.checkSource(&s, root ++ " flag: u8 }; }", "start", 25);
    try testing.expectError(error.DependencyLoop, s.compile(root ++ " next: Loop, const Loop = Wrap(C); }; }", "start"));
    try testing.expectError(error.ComptimeError, s.compile(root ++ " comptime { @compileError(\"bad\"); } }; }", "start"));
    try tests.checkSource(&s, root ++ " }; }", "start", 13);
}

test "factory checks run with each instance's captures across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        data: T,
        \\        comptime { if (@sizeOf(Box(T)) != @sizeOf(@This())) @compileError("layout"); }
        \\        comptime { if (@sizeOf(T) == 4) @compileError("wide"); }
        \\        comptime { if (@sizeOf(T) == 1) @compileError("narrow"); }
        \\    };
        \\}
        \\export fn start() u8 { return @sizeOf(Box(u16)) + @sizeOf(Box(
    ;
    const end = ")); }";
    try tests.checkSource(&s, root ++ "i16" ++ end, "start", 4);
    try testing.expectError(error.ComptimeError, s.compile(root ++ "u32" ++ end, "start"));
    try testing.expectError(error.ComptimeError, s.compile(root ++ "u8" ++ end, "start"));
    try tests.checkSource(&s, root ++ "u64" ++ end, "start", 10);
}

test "reflected local array children bind slice parameters across files" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\export fn start() u8 {
        \\    const A = struct { n: u8 };
        \\    return @import("lib.zig").pair([1]A{.{ .n = 4 }}, [1]A{.{ .n = 2 }});
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub inline fn pair(a: anytype, b: anytype) u8 {
        \\    const T = @TypeOf(a);
        \\    return slices(@typeInfo(T).array.child, &a, &b);
        \\}
        \\fn slices(comptime T: type, a: []const T, b: []const T) u8 {
        \\    return a[0].n * 10 + b[0].n;
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes =
        \\export fn start() u8 {
        \\    const A = struct { n: u8 };
        \\    const B = struct { n: u8 };
        \\    return @import("lib.zig").pair([1]A{.{ .n = 4 }}, [1]B{.{ .n = 2 }});
        \\}
    ;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "dependent parameters preserve the nominal type of indexed records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\export fn start() u8 {
        \\    const A = struct { n: u8 };
        \\    const xs = [2]A{ .{ .n = 4 }, .{ .n = 2 } };
        \\    return @import("lib.zig").check(xs, xs);
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub inline fn check(xs: anytype, ys: anytype) u8 {
        \\    if (!same(xs[1], ys[1])) return 1;
        \\    if (same(xs[0], ys[1])) return 2;
        \\    return 42;
        \\}
        \\fn same(a: anytype, b: @TypeOf(a)) bool { return a.n == b.n; }
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes =
        \\const A = struct { n: u8 };
        \\export fn start() u8 {
        \\    const xs = [2]A{ .{ .n = 4 }, .{ .n = 2 } };
        \\    return @import("lib.zig").check(xs, xs);
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqual(2, s.committed.?.units.count());
    files[0].bytes =
        \\export fn start() u8 {
        \\    const A = struct { n: u8 };
        \\    const B = struct { n: u8 };
        \\    const xs = [2]A{ .{ .n = 4 }, .{ .n = 2 } };
        \\    const ys = [2]B{ .{ .n = 4 }, .{ .n = 2 } };
        \\    return @import("lib.zig").check(xs, ys);
        \\}
    ;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "static factory aliases validate captures again after edits" {
    const make =
        \\pub fn Make(comptime k: u8) type {
        \\    return struct {
        \\        comptime { if (k == 0) @compileError("zero"); }
        \\        pub fn get() u8 { return k + 8; }
        \\    };
        \\}
    ;
    inline for (.{ make, "const Make = @import(\"lib.zig\").Make;" }) |prefix| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        const head = prefix ++ "const Box = Make(";
        const tail = "); export fn start() u8 { return Box.get(); }";
        var files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = head ++ "3" ++ tail },
            .{ .path = "lib.zig", .bytes = make },
        };
        try tests.checkFiles(&s, &files, "start", 11);
        files[0].bytes = head ++ "0" ++ tail;
        try testing.expectError(error.ComptimeError, s.compileFiles(&files, "start"));
        files[0].bytes = head ++ "5" ++ tail;
        try tests.checkFiles(&s, &files, "start", 13);
    }
}

test "a void tag of a union with a comptime integer does not need runtime storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime T: type, a: T, b: T) bool {
        \\    const Tag = @typeInfo(T).@"union".tag_type.?;
        \\    if (@as(Tag, a) != @as(Tag, b)) return false;
        \\    switch (a) {
        \\        inline else => |payload, tag| return payload == @field(b, @tagName(tag)),
        \\    }
        \\}
        \\inline fn pair(a: anytype, b: anytype) bool { return check(@TypeOf(a, b), a, b); }
        \\export fn start() u8 {
        \\    const U = union(enum) { a: void, b: void, c: comptime_int };
        \\    return @intFromBool(pair(U{ .a = {} }, .a) and !pair(U{ .a = {} }, .b));
        \\}
    , "start", 1);
}

test "a local union payload holds a pointer back to a sibling union value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pointed(comptime T: type, a: T, b: T) bool {
        \\    const p = @typeInfo(T).pointer;
        \\    if (@typeInfo(p.child) != .@"union") return false;
        \\    return a.* == .b and b.* == .b;
        \\}
        \\inline fn pointers(a: anytype, b: anytype) bool {
        \\    return pointed(@TypeOf(a,b),a,b);
        \\}
        \\fn inspect(comptime T: type, a: T, b: T) bool {
        \\    return a.a.* == .b and pointers(a.a,b.a);
        \\}
        \\inline fn pair(a: anytype, b: anytype) bool {
        \\    return inspect(@TypeOf(a,b),a,b);
        \\}
        \\export fn start() u8 {
        \\    const N = struct {
        \\        const A = union(enum) { b: B, c: C };
        \\        const B = struct {};
        \\        const C = struct { a: *const A };
        \\    };
        \\    const leaf = N.A{ .b = .{} };
        \\    const node = N.A{ .c = .{ .a = &leaf } };
        \\    return if (node.c.a.* == .b and pair(node.c,node.c)) 42 else 0;
        \\}
    , "start", 42);
}

test "a generic pointer to rows reflects its array child and dereferences without losing shape" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime T: type, ptr: T) u8 {
        \\    const p = @typeInfo(T).pointer;
        \\    if (p.size != .one or @typeInfo(p.child).array.len != 2) return 0;
        \\    const a = ptr.*;
        \\    return a[1][2];
        \\}
        \\fn pair(a: anytype, b: anytype) u8 {
        \\    const T = @TypeOf(a,b);
        \\    return read(T,a) + read(T,b);
        \\}
        \\export fn start() u8 {
        \\    const a = [2][3]u8{ .{1,2,3}, .{4,5,10} };
        \\    const b = [2][3]u8{ .{6,7,8}, .{9,10,32} };
        \\    return pair(&a,&b);
        \\}
    , "start", 42);
}

test "type of an anytype nested array binds the second argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn pick(a: anytype, b: @TypeOf(a)) u8 { return a[0][1] + b[1][0]; }
        \\export fn start() u8 {
        \\    const a = [2][2]u8{ .{1,10}, .{3,4} };
        \\    const b = [2][2]
    ;
    const tail = "{ .{5,6}, .{32,8} }; return pick(a,b); }";
    try tests.checkSource(&s, head ++ "u8" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "u16" ++ tail, "start"));
}

test "type of an anytype optional pointer binds the second argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn eql(a: anytype, b: @TypeOf(a)) bool {
        \\    const x = a orelse return b == null;
        \\    const y = b orelse return false;
        \\    return x == y;
        \\}
        \\export fn start() u8 {
        \\    const p: ?*u8 = @ptrFromInt(8);
        \\    const q: ?*u8 = null;
        \\    return if (eql(p,p) and eql(q,null) and !eql(q,p)) 42 else 0;
        \\}
    , "start", 42);
}

test "an optional pointer vector keeps null lanes in a reflected array and slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime T: type, xs: []const T) u8 {
        \\    return if (xs[0] == null and xs[1] != null) 42 else 0;
        \\}
        \\fn convert(v: anytype) u8 {
        \\    const info = @typeInfo(@TypeOf(v)).vector;
        \\    const a: [info.len]info.child = v;
        \\    return check(info.child, &a);
        \\}
        \\export fn start() u8 { return convert(@Vector(2, ?*u8){ null, @ptrFromInt(8) }); }
    , "start", 42);
}

test "null tuple peers with an optional pointer vector in either order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime T: type, a: T, b: T) bool { return a[0] == null and b[0] == null; }
        \\inline fn pair(a: anytype, b: anytype) bool { return check(@TypeOf(a, b), a, b); }
        \\export fn start() u8 {
        \\    const a = .{null};
        \\    const b = @Vector(1, ?*u8){null};
        \\    return @intFromBool(pair(a, b) and pair(b, a));
        \\}
    , "start", 1);
}

test "a loop over a generic row slice snapshots the row before mutation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime T: type, rows: []T) u8 {
        \\    var total: u8 = 0;
        \\    for (rows, 0..) |row, i| {
        \\        rows[i][1] = 0;
        \\        total += row[1];
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 {
        \\    var a = [2][3]u8{ .{ 1, 7, 3 }, .{ 4, 35, 6 } };
        \\    return read([3]u8, &a) + a[0][1];
        \\}
    , "start", 42);
}

test "a factory captures the array element of a slice field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn View(comptime T: type) type {
        \\    return struct {
        \\        rows: []const T,
        \\        fn read(self: @This()) u8 { return self.rows[1][0]; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const a = [2][3]u8{ .{ 1, 2, 3 }, .{ 42, 5, 6 } };
        \\    const v = View([3]u8){ .rows = &a };
        \\    return v.read();
        \\}
    , "start", 42);
}

test "a factory method resets a record field from its defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        before: T,
        \\        state: State,
        \\        fn reset(self: *@This()) void { self.state = .{}; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var b = Box(u8){ .before = 5, .state = .{ .a = 0, .b = 4 } };
        \\    b.reset();
        \\    return b.before + b.state.a * 10 + b.state.b;
        \\}
    ;
    try tests.checkSource(&s, source ++ "const State = struct { a: u8 = 3, b: u8 = 7 };", "start", 42);
    try testing.expectError(error.MissingMember, s.begin(source ++ "const State = struct { a: u8, b: u8 = 7 };", "start"));
}

test "a factory pointer field preserves a captured array's length and access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Entry(comptime T: type) type {
        \\    return struct { key: *T };
        \\}
        \\export fn start() u8 {
    ;
    const use =
        \\    const e = Entry([3]u8){ .key = &a };
        \\    e.key[1] = 42;
        \\    return a[1];
        \\}
    ;
    try tests.checkSource(&s, source ++ "var a = [3]u8{ 1, 2, 3 };" ++ use, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "const a = [3]u8{ 1, 2, 3 };" ++ use, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "var a = [2]u8{ 1, 2 };" ++ use, "start"));
}

test "a factory many-pointer layout uses one word even for a zero-bit child" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn View(comptime T: type) type {
        \\    return struct {
        \\        fn measure() u8 { return @sizeOf([*]T); }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    return View(u32).measure() + View([2]u32).measure() + View(void).measure();
        \\}
    , "start", 24);
}

test "a factory many-pointer result indexes captured rows by their stride" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn View(comptime T: type) type {
        \\    return struct {
        \\        fn base(rows: []const T) [*]const T { return rows.ptr; }
        \\        fn write(rows: []T) [*]T { return rows.ptr; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var a = [2][3]u8{ .{ 1, 2, 9 }, .{ 14, 42, 3 } };
        \\    const V = View([3]u8);
        \\    const ptr = V.write(&a);
        \\    const result = V.base(&a)[1][1];
        \\    ptr[1] = undefined;
        \\    ptr[1] = a[0];
        \\    if (a[1][2] != 9) return 0;
        \\    return result;
        \\}
    , "start", 42);
}

test "a returned many pointer to captured void has zero stride" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Entry = struct { data: *T };
        \\        fn base() [*]T { return @ptrFromInt(42); }
        \\        fn entry() Entry { return .{ .data = &base()[7] }; }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const p = Table(void).base();
        \\    const v = Table(void).entry();
        \\    if (@intFromPtr(v.data) != 42) return 1;
        \\    return @intFromPtr(p + 3);
        \\}
    , "start", 42);
}

test "a factory field pointing to void occupies an address but stores no payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Entry = struct { data: *T, tag: u8 };
        \\        fn entry(p: *void) Entry { return .{ .data = p, .tag = 42 }; }
        \\    };
        \\}
        \\fn address(p: anytype) usize {
        \\    if (@typeInfo(@TypeOf(p)).pointer.child != void) return 0;
        \\    return @intFromPtr(p);
        \\}
        \\export fn start() u8 {
        \\    var byte: u8 = 7;
        \\    const p: *void = @ptrCast(&byte);
        \\    const v = Table(void).entry(p);
        \\    if (@sizeOf(@TypeOf(v)) != 16) return 1;
        \\    v.data.* = {};
        \\    if (byte != 7) return 2;
        \\    if (address(v.data) != @intFromPtr(p)) return 3;
        \\    return v.tag;
        \\}
    , "start", 42);
}

test "a generic factory method returns an optional pointer to its captured scalar" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        fn find(p: anytype, yes: anytype) ?*T {
        \\            if (yes) return p;
        \\            return null;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var x: u8 = 41;
        \\    if (Table(u8).find(&x, false) != null) return 1;
        \\    Table(u8).find(&x, true).?.* += 1;
        \\    return x;
        \\}
    , "start", 42);
    try testing.expectError(error.UnsupportedSignature, s.begin(
        \\const E = enum(u8) { a = 42 };
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        fn find(_: anytype) ?*T { return null; }
        \\    };
        \\}
        \\export fn start() usize {
        \\    if (Table(E).find(true)) |p| return @intFromPtr(p);
        \\    return 42;
        \\}
    , "start"));
}

test "a factory passes an optional row address to a captured array pointer parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn View(comptime T: type) type {
        \\    return struct {
        \\        fn read(x: *const T) u8 { return x[2]; }
        \\        fn first(rows: []const T) ?*const T {
        \\            if (rows.len == 0) return null;
        \\            return &rows[0];
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const a = [1][3]u8{.{ 1, 2, 42 }};
        \\    const V = View([3]u8);
        \\    if (V.first(&.{}) != null) return 0;
        \\    return V.read(V.first(&a).?);
        \\}
    , "start", 42);
}

test "a generic slice of rows uses the row stride and runtime length" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime T: type, rows: []const T) u8 {
        \\    return rows[rows.len - 1][1];
        \\}
        \\export fn start() u8 {
        \\    const a = [2][3]u8{ .{ 1, 2, 3 }, .{ 4, 42, 6 } };
        \\    return read([3]u8, &a);
        \\}
    , "start", 42);
}

test "a generic tuple snapshots a scalar array row" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(args: anytype) u8 { return args[1][0] + args[0]; }
        \\export fn start() u8 {
        \\    var a = [2][2]u8{ .{ 1, 2 }, .{ 35, 4 } };
        \\    const args = .{ @as(u8, 7), a[1] };
        \\    a[1][0] = 0;
        \\    return read(args);
        \\}
    , "start", 42);
}

test "nested slice peers pass through typed calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn pair(a: anytype, b: anytype) bool { return inner(@TypeOf(a, b), a, b); }
        \\fn inner(comptime T: type, a: T, b: T) bool {
        \\    if (a.len != b.len) return false;
        \\    for (a, b) |x, y| {
        \\        if (x.len != y.len) return false;
        \\        for (x, y) |m, n| if (m != n) return false;
        \\    }
        \\    return true;
        \\}
        \\fn check(rows: [][]const u8) u8 {
        \\    if (!pair(&[_][]const u8{ "AB", "" }, rows)) return 1;
        \\    if (pair(&[_][]const u8{ "AC", "" }, rows)) return 2;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    var rows = [_][]const u8{ "AB", "" };
        \\    return check(&rows);
        \\}
    , "start", 42);
}

test "array peers keep row and slice children through typed calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\inline fn pair(a: anytype, b: anytype) u8 { return inner(@TypeOf(a, b), a, b); }
        \\fn inner(comptime T: type, a: T, b: T) u8 {
        \\    if (@typeInfo(T).array.child != @TypeOf(a[0])) return 0;
        \\    return a[0][1] + b[1][0];
        \\}
    ;
    try tests.checkSource(&s, prefix ++
        \\export fn start() u8 {
        \\    const a = [2][2]u8{ .{ 1, 7 }, .{ 2, 3 } };
        \\    const b = [2][2]u8{ .{ 4, 5 }, .{ 35, 6 } };
        \\    return pair(a, b);
        \\}
    , "start", 42);
    try tests.checkSource(&s, prefix ++
        \\export fn start() u8 {
        \\    return pair([_][]const u8{ "AB", "CD" }, [_][]const u8{ "EF", "GH" });
        \\}
    , "start", 137);
}

test "record array peers require equal lengths and nominal element identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\inline fn pair(a: anytype, b: anytype) u8 {
        \\    const T = @TypeOf(a, b);
        \\    return inner(T, a, b);
        \\}
        \\fn inner(comptime T: type, a: T, b: T) u8 {
        \\    if (@typeInfo(T).array.child != @TypeOf(a[0])) return 0;
        \\    return a[0].n * 10 + b[0].n + @typeInfo(T).array.len;
        \\}
        \\export fn start() u8 {
        \\    const A = struct { n: u8 };
    ;
    const call = "return pair([1]A{.{ .n = 4 }}, ";
    try tests.checkSource(&s, prefix ++ call ++ "[1]A{.{ .n = 1 }}); }", "start", 42);
    try tests.checkSource(&s, prefix ++
        \\    var a = [1]A{.{ .n = 42 }};
        \\    _ = &a;
        \\    const T = @TypeOf(a, a);
        \\    return @typeInfo(T).array.len;
        \\}
    , "start", 1);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "const B = struct { n: u8 };" ++ call ++ "[1]B{.{ .n = 1 }}); }", "start"));
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ call ++ "[2]A{.{ .n = 1 }, .{ .n = 3 }}); }", "start"));
}

test "a reflected array pointer specializes a generic aligned parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Header = extern struct { ident: [16]u8 };
        \\fn change(comptime T: type, ptr: *align(1) T) void {
        \\    changeElements(@typeInfo(T).array.child, ptr);
        \\}
        \\fn changeElements(comptime E: type, items: []E) void {
        \\    items[items.len - 1] += 2;
        \\}
        \\export fn start() u8 {
        \\    var h: Header = .{ .ident = @splat(40) };
        \\    inline for (@typeInfo(Header).@"struct".field_types, @typeInfo(Header).@"struct".field_names) |T, name| {
        \\        change(T, &@field(&h, name));
        \\    }
        \\    return h.ident[15];
        \\}
    , "start", 42);
}

test "reflected record fields store into slices by value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Item = struct { n: u8, m: u8 };
        \\const Row = struct { item: Item };
        \\fn set(dst: []Dest, row: Row) void {
        \\    inline for (@typeInfo(Row).@"struct".field_names) |name| {
        \\        dst[1] = @field(row, name);
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var items = [2]Dest{ .{ .n = 1, .m = 3 }, .{ .n = 5, .m = 7 } };
        \\    set(&items, .{ .item = .{ .n = 4, .m = 2 } });
        \\    return items[0].n + items[1].n * 10 + items[1].m;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "const Dest = Item;", "start", 43);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "const Dest = struct { n: u8, m: u8 };", "start"));
    try testing.expectError(error.UnsupportedBody, s.compile(
        \\const Item = struct { bytes: []const u8 };
        \\const Row = struct { item: Item };
        \\fn set(dst: []Item) void {
        \\    var buf = [1]u8{42};
        \\    const row = Row{ .item = .{ .bytes = &buf } };
        \\    dst[0] = @field(row, "item");
        \\}
        \\export fn start() u8 {
        \\    var items: [1]Item = undefined;
        \\    set(&items);
        \\    return items[0].bytes[0];
        \\}
    , "start"));
}

test "a generic array result writes exactly the reflected field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const S = extern struct { before: u32, data: [3]u32, after: u32 };
        \\fn fill(comptime T: type, n: u32) T { return @splat(n); }
        \\fn set(n: u32) S {
        \\    var s: S = .{ .before = 3, .data = .{ 1, 2, 3 }, .after = 6 };
        \\    const name = @typeInfo(S).@"struct".field_names[1];
        \\    @field(s, name) = fill(
    ;
    const tail =
        \\, n);
        \\    return s;
        \\}
        \\export fn start() u8 {
        \\    const s = set(11);
        \\    return @intCast(s.before + s.data[0] + s.data[1] + s.data[2] + s.after);
        \\}
    ;
    try tests.checkSource(&s, head ++ "@TypeOf(@field(s, name))" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "[2]u32" ++ tail, "start"));
}

test "reflected record array fields pass by value to generic functions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn read(xs: anytype) u8 { return xs[0].n * 10 + xs[1].n; }
        \\fn project(comptime T: type, value: T) u8 {
        \\    inline for (@typeInfo(@TypeOf(value)).@"struct".field_names) |name| {
        \\        return read(@field(value, name));
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const Item = struct { n: u8 };
        \\    const Row = struct { items: [2]Item };
        \\    return project(Row, Row{ .items = .{ .{ .n = 4 }, .{ .n = 2 } } });
        \\}
    , "start", 42);
}

test "inline peer forwarding retains the caller's local record across files" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const A = struct { n: u8 };
        \\    return lib.pair(A{ .n = 4 }, A{ .n = 2 }) catch return 1;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub inline fn pair(a: anytype, b: anytype) !u8 {
        \\    const T = @TypeOf(a, b);
        \\    return inner(T, a, b);
        \\}
        \\fn inner(comptime T: type, a: T, b: T) !u8 { return a.n * 10 + b.n; }
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "forwarded record pointers retain a proven alias without sharing it across calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn different() u8 { return 2; }
        \\fn inner(comptime T: type, a: T, b: T) u8 {
        \\    if (a != b) return different();
        \\    return 40;
        \\}
        \\inline fn pair(a: anytype, b: anytype) u8 {
        \\    return inner(@TypeOf(a, b), a, b);
        \\}
        \\fn check(comptime A: type) u8 {
        \\    const a = A{ .n = 3 };
        \\    const b = A{ .n = 5 };
        \\    const p: *const A = @fieldParentPtr("marker", &a.marker);
        \\    return pair(&a, p)
    ;
    const end =
        \\;
        \\}
        \\export fn start() u8 { return check(struct { n: u8, marker: void = {} }); }
    ;
    try tests.checkSource(&s, source ++ " + b.n" ++ end, "start", 45);
    try testing.expect(!s.committed.?.units.contains("root.zig:different"));
    try tests.checkSource(&s, source ++ " + pair(&b, p)" ++ end, "start", 42);
    try testing.expect(s.committed.?.units.contains("root.zig:different"));
}

test "record type parameters preserve nominal identity on replay" {
    const helpers =
        \\const A = struct { n: u8 };
        \\const B = struct { n: u8 };
        \\fn read(comptime T: type, a: T) u8 { return a.n; }
    ;
    const source = helpers ++
        \\export fn start() u8 {
        \\    return read(A, A{ .n = 40 }) + read(B, B{ .n = 2 });
        \\}
    ;
    try checkRevisions(&.{
        .{ source, 42, 3, 0 },
        .{ "const unrelated = 1;\n" ++ source, 42, 3, 3 },
    });
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.compile(helpers ++ "export fn start() u8 { return read(A, B{ .n = 42 }); }", "start"));
}

test "anytype record arguments rebind each named layout on replay" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const A = struct { n: u8, pad: u8 };
        \\fn read(a: anytype) u8 { return a.n; }
        \\export fn start() u8 {
        \\    const a = A{ .n = 3, .pad = 9 };
        \\    const b = B{ .n = 5, .pad = 1 };
        \\    return read(a) * 10 + read(b);
        \\}
        \\const B = struct {
    ;
    try tests.checkSource(&s, root ++ " pad: u8, n: u8 };", "start", 35);
    try tests.checkSource(&s, root ++ " n: u8, pad: u8 };", "start", 35);
    try testing.expectEqual(3, s.committed.?.units.count());
    try tests.checkSource(&s, root ++ " n: u8, pad: u8 };", "start", 35);
    try testing.expectEqual(3, s.committed.?.reused);
}

test "generated receivers snapshot nullable pointers and forward context to generic methods" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Ctx = struct {};
        \\const Lock = struct { state: u8 = 3 };
        \\fn Map(comptime V: type, comptime C: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Table = Storage(V, C);
        \\        table: Table, ctx: C, tag: u8,
        \\        fn init() Self { return .{ .table = .empty, .ctx = undefined, .tag = 1 }; }
        \\        fn get(self: Self, key: u8) ?V { return self.table.lookup(key, self.ctx); }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var m = Map(u8, Ctx).init();
        \\    m.tag = 2;
        \\    if (m.get(0) != null) return 1;
        \\    return (m.get(5) orelse 0) + m.tag;
        \\}
        \\fn Storage(comptime V: type, comptime C: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Entry = struct { n: V };
        \\        ptr: ?[*]Entry = null, lock: Lock = .{}, n: V,
        \\        fn lookup(self: Self, key: u8, ctx: C) ?V { return self.adapted(key, ctx); }
        \\        fn adapted(self: Self, key: anytype, ctx: anytype) ?V {
        \\            _ = ctx;
        \\            if (key == 0) return null;
        \\            return self.n + self.lock.state;
        \\        }
        \\        const empty: Self = .{ .ptr = null, .n =
    ;
    try tests.checkSource(&s, root ++ " 37 }; }; }", "start", 42);
    try tests.checkSource(&s, root ++ " 11 }; }; }", "start", 16);
}

test "generated record checks observe nested packed types and imported edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 { return @sizeOf(lib.Table(u32)); }
    ;
    const lib =
        \\const builtin = @import("builtin");
        \\pub fn Table(comptime T: type) type {
        \\    return struct {
        \\        ptr: ?[*]Entry = null,
        \\        size: Size = 0,
        \\        const Size = u32;
        \\        const Pair = struct { key: T, value: u8 };
        \\        comptime {
        \\            if (!builtin.strip_debug_info) switch (builtin.zig_backend) {
        \\                .stage2_x86_64 => _ = @as(Pair, undefined),
        \\                else => @compileError("backend"),
        \\            };
        \\        }
        \\        comptime { if (@sizeOf(Entry) != 1) @compileError("entry"); }
        \\        const Entry = packed struct { bits: Bits, flag: u1, const Bits =
    ;
    const end = "; }; }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib ++ " u7" ++ end },
    };
    try tests.checkFiles(&s, &files, "start", 16);
    files[1].bytes = lib ++ " u8" ++ end;
    try testing.expectError(error.ComptimeError, s.compileFiles(&files, "start"));
    files[1].bytes = lib ++ " u7" ++ end;
    try tests.checkFiles(&s, &files, "start", 16);
    files[0].bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const T = lib.Table([3]u16);
        \\    return @sizeOf(T);
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 16);
}

test "a named factory method forwards the current record across file edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const Item = struct { x: u8 };
        \\export fn start() u8 { return lib.width(Item) * 10 + lib.width(lib.Item) + lib.Box.size(); }
    ;
    const lib =
        \\pub fn width(comptime T: type) u8 { return @sizeOf(T); }
        \\fn Make(comptime C: type) type {
        \\    return struct { pub fn size() u8 { return width(C); } };
        \\}
        \\pub const Box = Make(Item);
        \\pub const Item = struct { x:
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib ++ " u8 };" },
    };
    try tests.checkFiles(&s, &files, "start", 12);
    files[1].bytes = lib ++ " u32 };";
    try tests.checkFiles(&s, &files, "start", 18);
    try tests.checkFiles(&s, &files, "start", 18);
    try testing.expectEqual(4, s.committed.?.reused);
}

test "factory locals bind methods by specialization across imported member edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Box = @import("box.zig").Box;
        \\export fn start() u8 {
        \\    var wide: Box(u32, 7) = .seed;
        \\    const a: Box(u8, 11) = .seed;
        \\    const b: Box(u8, 19) = .seed;
        \\    wide.set(70001);
        \\    if (wide.get() != 70008) return 1;
        \\    return a.get() + b.get();
        \\}
    ;
    const factory =
        \\pub fn Box(comptime T: type, comptime n: u8) type {
        \\    return struct {
        \\        const Self = @This();
        \\        value: T,
        \\        pub const seed: Self = .{ .value = 3 };
        \\        pub fn get(self: *const Self) T { return self.value + n; }
        \\        pub fn set(self: *Self, x: T) void { self.value =
    ;
    const end = "; } }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "box.zig", .bytes = factory ++ " x" ++ end },
    };
    try tests.checkFiles(&s, &files, "start", 36);
    files[1].bytes = factory ++ " x + 1" ++ end;
    try tests.checkFiles(&s, &files, "start", 1);
    files[0].bytes =
        \\const Box = @import("box.zig").Box;
        \\export fn start() u8 {
        \\    const a: Box(u8, 11) = .seed;
        \\    a.set(5);
        \\    return a.get();
        \\}
    ;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "factory record constants evaluate field calls in each specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Fill = struct {
        \\    fn row(comptime T: type) T { return @splat(@sizeOf(T)); }
        \\};
        \\fn Box(comptime Row: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        data: Row,
        \\        pub const defaults: Self = Self{ .data = Fill.row(Row) };
        \\    };
        \\}
        \\const A = Box([2]u8);
        \\const B = Box([3]u8);
        \\export fn start() u8 {
        \\    const a = A.defaults;
        \\    const b = B.defaults;
        \\    return a.data[1] * 10 + b.data[2];
        \\}
    , "start", 23);
}

test "factory declaration literals give each variable its own initialized record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        items: []T,
        \\        value: T,
        \\        pub const seed: Self = .{ .items = &.{}, .value =
    ;
    const suffix =
        \\ };
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var a: Box(u32) = .seed;
        \\    const b: Box(u32) = .seed;
        \\    const c: Box(u8) = .seed;
        \\    a.value = 70001;
        \\    if (a.value != 70001 or a.items.len != 0) return 1;
        \\    if (b.value != c.value) return 2;
        \\    for ("ABC") |byte| {
        \\        var local: Box(u8) = .seed;
        \\        local.value += byte;
        \\        if (local.value != c.value + byte or local.items.len != 0) return 3;
        \\    }
        \\    return c.value;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "37" ++ suffix, "start", 37);
    try tests.checkSource(&s, prefix ++ "53" ++ suffix, "start", 53);
}

test "imported factory literals retain captures, nested defaults and nominal type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Box = @import("box.zig").Box;
        \\export fn start() u8 {
        \\    const a: Box(7) = .first;
        \\    const b: Box(19) = .first;
        \\    if (a.value != 7 or b.value != 19) return 1;
        \\    return a.meta.code;
        \\}
    ;
    const factory =
        \\const meta = @import("meta.zig");
        \\pub fn Box(comptime n: u8) type {
        \\    return struct {
        \\        value: u8,
        \\        meta: meta.Info,
        \\        pub const first: @This() = .{ .value = n, .meta = .{} };
        \\    };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "box.zig", .bytes = factory },
        .{ .path = "meta.zig", .bytes = "pub const Info = struct { code: u8 = 41 };" },
    };
    try tests.checkFiles(&s, &files, "start", 41);
    files[2].bytes = "pub const Info = struct { code: u8 = 67 };";
    try tests.checkFiles(&s, &files, "start", 67);
    files[1].bytes =
        \\const meta = @import("meta.zig");
        \\pub fn Box(comptime n: u8) type {
        \\    return struct {
        \\        value: u8,
        \\        meta: meta.Info,
        \\        const Other = struct { value: u8, meta: meta.Info };
        \\        pub const first: Other = .{ .value = n, .meta = .{} };
        \\    };
        \\}
    ;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "record pointer alignment calls a method of a prior comptime argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Entry = extern struct { n: u32 };
        \\const A = enum(u6) {
        \\    word = 2, double = 3,
        \\    fn bytes(a: A) usize { return @as(usize, 1) << @backingInt(a); }
        \\};
        \\fn update(comptime T: type, comptime a: A, p: *align(a.bytes()) T) void {
        \\    p.n += 2;
        \\}
        \\export fn start() u32 {
        \\    var x = Entry{ .n = 40 };
        \\    update(Entry, .
    ;
    const end = ", &x); return x.n; }";
    try tests.checkSource(&s, source ++ "word" ++ end, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "double" ++ end, "start"));
}

const aligned_factory =
    \\const A = enum(u6) {
    \\    word = 2, pair = 3,
    \\    fn pick(a: A) A { return a; }
    \\    fn bytes(a: A) usize { return @as(usize, 1) << @backingInt(a); }
    \\};
    \\fn View(comptime T: type, comptime unit: A) type {
    \\    return struct {
    \\        const alignment: A = A.pick(unit);
    \\        const count = @sizeOf(T);
    \\        const Ptr = *align(alignment.bytes()) T;
    \\        fn get(p: *align(8) u32) error{Bad}!Ptr { return p; }
    \\        fn array(p: *align(8) [4]u8) error{Bad}!*align(alignment.bytes()) [count]u8 { return p; }
    \\    };
    \\}
    \\export fn start() usize {
    \\    const V = View(u32,
;

test "fallible factory method returns an aligned pointer alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const tail = "); var n: u32 align(8) = 42; const p = V.get(&n) catch return 1; return @typeInfo(@TypeOf(p)).pointer.attrs.@\"align\".?; }";
    try tests.checkSource(&s, aligned_factory ++ ".word" ++ tail, "start", 4);
    try tests.checkSource(&s, aligned_factory ++ ".pair" ++ tail, "start", 8);
}

test "a factory pointer alias supplies the cast target without relaxing alignment or const" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn View(comptime T: type) type {
        \\    return struct {
        \\        const Ptr = *align(8) T;
        \\        fn get(raw: *
    ;
    const cast = "anyopaque) error{Bad}!Ptr { const ptr: Ptr = @ptrCast(";
    const tail =
        \\);
        \\            return ptr;
        \\        }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    var n: u32 align(8) = 42;
        \\    const p = View(u32).get(&n) catch return 1;
        \\    return p.*;
        \\}
    ;
    try tests.checkSource(&s, head ++ cast ++ "@alignCast(raw)" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ cast ++ "raw" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ cast ++ "@alignCast(raw)" ++ tail, "start"));
    const record_tail =
        \\);
        \\            return ptr;
        \\        }
        \\    };
        \\}
        \\fn read() error{Bad}!u32 {
        \\    const Item = struct { n: u32 };
        \\    var item: Item align(8) = .{ .n = 42 };
        \\    const p: *align(8) Item = try View(Item).get(&item);
        \\    return p.n;
        \\}
        \\export fn start() u32 { return read() catch 1; }
    ;
    try tests.checkSource(&s, head ++ cast ++ "@alignCast(raw)" ++ record_tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ cast ++ "raw" ++ record_tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ cast ++ "@alignCast(raw)" ++ record_tail, "start"));
}

test "a comptime fallback can return instead of joining a runtime pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn pick(use_first: bool, a: *u32, b: *u32) error{Empty}!*u32 {
        \\    const ptr = if (use_first) a else if (allow) b else return error.Empty;
        \\    return ptr;
        \\}
        \\export fn start() u32 {
        \\    var a: u32 = 42;
        \\    var b: u32 = 17;
        \\    const p = pick(
    ;
    const tail = ", &a, &b) catch return 9; return p.*; }";
    try tests.checkSource(&s, "const allow = false;" ++ head ++ "true" ++ tail, "start", 42);
    try tests.checkSource(&s, "const allow = false;" ++ head ++ "false" ++ tail, "start", 9);
    try tests.checkSource(&s, "const allow = true;" ++ head ++ "false" ++ tail, "start", 17);
}

test "factory constants query the layout of captured local records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn View(comptime T: type) type {
        \\    return struct {
        \\        const width = @max(2, @sizeOf(T));
        \\        fn size() usize { return width; }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const Item = struct { n: u32 align(
    ;
    const tail = ") }; return View(Item).size(); }";
    try tests.checkSource(&s, head ++ "16" ++ tail, "start", 16);
    try tests.checkSource(&s, head ++ "4" ++ tail, "start", 4);
}

test "factory pointer alias parameters retain their alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn View(comptime T: type) type {
        \\    return struct {
        \\        const Ptr = *align(8) T;
        \\        fn put(ptr: Ptr) void { ptr.* = 42; }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    var n: u32 align(
    ;
    const tail = ") = 1; View(u32).put(&n); return n; }";
    try tests.checkSource(&s, head ++ "8" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "4" ++ tail, "start"));
}

test "fallible factory method returns an aligned array pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const tail = "); var buf: [4]u8 align(8) = undefined; const p = V.array(&buf) catch return 1; return p.len + @typeInfo(@TypeOf(p)).pointer.attrs.@\"align\".?; }";
    try tests.checkSource(&s, aligned_factory ++ ".word" ++ tail, "start", 8);
    try tests.checkSource(&s, aligned_factory ++ ".pair" ++ tail, "start", 12);
}

test "factory slice alignment follows edits to a sibling block's enum field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const A = enum(u6) {
        \\    word = 2, pair = 3, _,
        \\    fn make(n: usize) A { return @fromBackingInt(@intCast(@ctz(n))); }
        \\    fn bytes(a: A) usize { return @as(usize, 1) << @backingInt(a); }
        \\};
        \\fn View(comptime T: type) type {
        \\    return struct {
        \\        const layout = blk: {
        \\            var n: usize = 2;
        \\            n *=
    ;
    const suffix =
        \\;
        \\            break :blk .{ .unit = A.make(n), .width = @sizeOf(T) };
        \\        };
        \\        fn get(buf: []align(8) u8) []align(layout.unit.bytes()) u8 { return buf; }
        \\    };
        \\}
        \\export fn start() usize {
        \\    var buf: [8]u8 align(8) = undefined;
        \\    const x = View(u32).get(&buf);
        \\    return @typeInfo(@TypeOf(x)).pointer.attrs.@"align".?;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ " 2" ++ suffix, "start", 4);
    try tests.checkSource(&s, prefix ++ " 4" ++ suffix, "start", 8);
}

test "inline for reads signed words from a sibling block across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Plan(comptime T: type) type {
        \\    return struct {
        \\        const result = blk: {
        \\            var widths: [2]i16 = undefined;
        \\            widths[0] = -261;
        \\            widths[1] = 300 + @sizeOf(T);
        \\            break :blk .{ .widths = widths };
        \\        };
        \\        fn cost(n: i16) i16 {
        \\            comptime var sum: i16 = 0;
        \\            inline for (result.widths) |w| sum += w;
        \\            return sum * n;
        \\        }
        \\    };
        \\}
        \\export fn start() i16 { return Plan(
    ;
    try tests.checkSource(&s, source ++ "u16).cost(2); }", "start", 82);
    try tests.checkSource(&s, source ++ "u64).cost(2); }", "start", 94);
}

test "generic slice parameter alignment uses the earlier comptime argument" {
    const source =
        \\const A = enum(u6) {
        \\    word = 2, _,
        \\    fn bytes(a: A) usize { return @as(usize, 1) << @backingInt(a); }
        \\};
        \\fn read(comptime a: A, data: []align(a.bytes()) u8) u8 { return data[1]; }
        \\export fn start() u8 { var b: [2]u8 align(
    ;
    const tail = ") = .{ 1, 42 }; return read(.word, &b); }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "4" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "1" ++ tail, "start"));
}

test "try inside an aligned many pointer cast returns a borrowed typed slice" {
    const source =
        \\const Entry = extern struct { n: u32, flags: u16 };
        \\const A = enum(u6) {
        \\    word = 2, _,
        \\    fn toByteUnits(a: A) usize { return @as(usize, 1) << @backingInt(a); }
        \\};
        \\const Error = error{Empty};
        \\fn bytes(buf: []u32, comptime size: usize, comptime a: A, n: usize) Error![*]align(a.toByteUnits()) u8 {
        \\    if (n * size > buf.len * 4) return error.Empty;
        \\    const raw: [*]align(4) u8 = @ptrCast(buf.ptr);
        \\    return raw;
        \\}
        \\inline fn view(buf: []u32, comptime T: type, comptime alignment: A, n: usize) Error![]align(alignment.toByteUnits()) T {
        \\    const a: A = alignment;
        \\    const ptr: [*]align(a.toByteUnits()) T = @ptrCast(try bytes(buf, @sizeOf(T), a, n));
        \\    return ptr[0..n];
        \\}
        \\export fn records() u32 {
        \\    var data = [_]u32{11, 3, 29, 5};
        \\    const entries = view(&data, Entry, .word, 2) catch return 1;
        \\    entries[1].n += 2;
        \\    return entries[0].n + data[2];
        \\}
        \\export fn start() u8 {
        \\    var data = [_]u32{0x0017000b, 29, 37};
        \\    const result = view(&data, u16, .word, 2) catch return 1;
        \\    if (result.len != 2) return 2;
        \\    if (result[1] != 23) return 3;
        \\    result[1] = 41;
        \\    if (data[0] != 0x0029000b) return 4;
        \\    _ = view(&data, u16, .word, 7) catch return 42;
        \\    return 5;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
    try tests.checkSource(&s, source, "records", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++
        \\fn cast(comptime T: type, p: [*]align(2) u8) u32 {
        \\    const entries: [*]align(4) T = @ptrCast(p);
        \\    return entries[0].n;
        \\}
        \\export fn weak() u32 {
        \\    var data: [8]u8 align(2) = @splat(0);
        \\    return cast(Entry, &data);
        \\}
    , "weak"));
}

test "ordinary and generic method parameters select a captured context or void" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime Context: type, comptime skip: bool) type {
        \\    return struct {
        \\        const Selected = if (skip) void else Context;
        \\        fn run(self: @This(), ctx: Context) u8 { return self.read(if (skip) {} else ctx); }
        \\        fn read(self: @This(), ctx: Selected) u8 { return self.get(ctx, u8); }
        \\        fn get(_: @This(), ctx: Selected, comptime I: type) I {
        \\            if (skip) return 7;
        \\            return ctx.x;
        \\        }
        \\    };
        \\}
        \\const C = struct { x: u8 };
        \\export fn start() u8 {
        \\    const a: Box(C, false) = .{};
        \\    const b: Box(C, true) = .{};
        \\    return a.run(.{ .x = 39 }) + b.run(.{ .x = 8 });
        \\}
    , "start", 46);
}

test "a local struct in a factory method captures its anytype parameter and sibling record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        val: T,
        \\        const View = struct { n: T };
        \\        fn read(self: @This(), ctx: anytype) u8 {
        \\            const pair: struct {
        \\                sub_ctx: @TypeOf(ctx),
        \\                view: View,
        \\                fn sum(p: @This()) u8 { return p.sub_ctx.x + p.view.n; }
        \\            } = .{ .sub_ctx = ctx, .view = View{ .n = self.val } };
        \\            return pair.sum();
        \\        }
        \\    };
        \\}
        \\const C = struct { x: u8 };
        \\export fn start() u8 {
        \\    const a: Box(u8) = .{ .val = 5 };
        \\    return a.read(C{ .x = 36 }) + a.read(struct { pad: u64, x: u8 }{ .pad = 1, .x = 17 });
        \\}
    , "start", 63);
}

test "a local method iterates reflected field types from its enclosing factory" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Elem = switch (@typeInfo(T)) { .@"struct" => T, else => @compileError("expected struct") };
        \\        const types = @typeInfo(Elem).@"struct".field_types;
        \\        fn read(ctx: anytype) u8 {
        \\            const pair: struct {
        \\                sub: @TypeOf(ctx),
        \\                fn sum(p: @This()) u8 {
        \\                    var result = p.sub;
        \\                    inline for (types) |F| result += @sizeOf(F);
        \\                    return result;
        \\                }
        \\            } = .{ .sub = ctx };
        \\            return pair.sum();
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    return Box(struct { x: u16, y: u64 }).read(@as(u8, 23));
        \\}
    , "start", 33);
}

test "a local wrapper calls anonymous and named local context methods from another file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\pub fn apply(ctx: anytype) u8 {
        \\    const wrap: struct {
        \\        sub: @TypeOf(ctx),
        \\        fn read(self: @This()) u8 { return self.sub.score(); }
        \\    } = .{ .sub = ctx };
        \\    return wrap.read();
        \\}
    };
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\export fn start() u8 {
        \\    return @import("lib.zig").apply(struct {
        \\        x: u8,
        \\        pub fn score(self: @This()) u8 { return self.x + 7; }
        \\    }{ .x = 36 });
        \\}
        },
        lib,
    }, "start", 43);
    const head =
        \\export fn start() u8 {
        \\    const C = struct {
        \\        x: u8,
        \\        pub fn score(self: @This())
    ;
    const tail = " }; return @import(\"lib.zig\").apply(C{ .x = 36 }); }";
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = head ++ " u8 { return self.x + 3; }" ++ tail }, lib }, "start", 39);
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = head ++ " u8 { return self.x - 3; }" ++ tail }, lib }, "start", 33);
    try testing.expectError(error.UnsupportedExpression, s.beginFiles(&.{ .{ .path = "root.zig", .bytes = head ++ " bool { return self.x == 3; }" ++ tail }, lib }, "start"));
    try testing.expectEqual(8, s.diagnostic.?.reason.found_bool.bits);
}

test "generic methods keep captured record parameters including empty contexts" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime Context: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        fn read(_: *Self, n: anytype, ctx: Context) u8 {
        \\            if (@sizeOf(Context) == 0) return n;
        \\            return ctx.x + n;
        \\        }
        \\    };
        \\}
        \\const C = struct { x: u8 };
        \\const Empty = struct {};
        \\export fn start() u8 {
        \\    var a: Box(C) = .{};
        \\    var b: Box(Empty) = .{};
        \\    return a.read(@as(u8, 6), C{ .x = 39 }) + b.read(@as(u8, 2), undefined);
        \\}
    , "start", 47);
}

test "generic method takes its file record by value through a This alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Pool = @import("Pool.zig");
        \\export fn start() usize {
        \\    var data = [_]u8{11,23};
        \\    const pool = Pool{ .data = &data };
        \\    const a = pool.take(u8, 2);
        \\    return a[1];
        \\}
        },
        .{ .path = "Pool.zig", .bytes =
        \\const Pool = @This();
        \\data: []u8,
        \\pub fn take(self: Pool, comptime T: type, n: usize) []T { return self.data[0..n]; }
        },
    }, "start", 23);
}

test "comptime enum fallback feeds a dependent pointer cast and a fallible generic call" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix =
        \\const E = enum(u6) {
        \\    weak = 0, half = 1, full = 2, _,
        \\    pub fn bytes(a: E) usize { return @as(usize, 1) << @backingInt(a); }
        \\    pub inline fn of(comptime T: type) E { return comptime fromBytes(@alignOf(T)); }
        \\    fn fromBytes(n: usize) E { return @fromBackingInt(@intCast(@ctz(n))); }
        \\};
        \\const Error = error{Short};
        \\fn many(xs: []u32, comptime size: usize, comptime a: E, n: usize, ret: usize) Error![*]align(a.bytes()) u8 {
        \\    if (size * n > xs.len * 4 or ret != 37) return error.Short;
        \\    const p: [*]align(4) u8 = @ptrCast(xs.ptr);
        \\    return p;
        \\}
        \\inline fn take(xs: []u32, comptime T: type, comptime opt: ?E, n: usize, ret: usize) Error![]align(if (opt) |a| a.bytes() else @alignOf(T)) T {
        \\    const a: E = opt orelse comptime .of(T);
        \\    const p: [*]align(a.bytes()) T = @ptrCast(try many(xs, @sizeOf(T), a, n, ret));
        \\    return p[0..n];
        \\}
        \\export fn start() usize {
        \\    var words = [_]u32{7, 23};
        \\    const x = take(&words,
    ;
    const suffix =
        \\    , 37) catch return 99;
        \\    return 10 * @typeInfo(@TypeOf(x)).pointer.attrs.@"align".? + x.len + x[1];
        \\}
    ;
    const words = [_]u32{ 7, 23 };
    inline for (.{ u32, u16, u32, u16, u32 }, .{ "null", "null", ".half", ".full", "null" }, .{ 4, 2, 2, 4, 4 }, .{ 2, 4, 2, 4, 3 }) |T, opt, alignment, n| {
        const source = prefix ++ std.fmt.comptimePrint("{s}, {s}, {d}", .{ @typeName(T), opt, n }) ++ suffix;
        const elements = std.mem.bytesAsSlice(T, std.mem.asBytes(&words));
        const expected = if (n > elements.len) 99 else 10 * alignment + n + elements[1];
        try tests.checkSource(&s, source, "start", expected);
    }
}

test "edited enum methods determine fallible slice and many pointer alignments" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix =
        \\const E = enum(u6) {
        \\    small = 1, large = 4, _,
        \\    pub fn bytes(a: E) usize { return @as(usize,
    ;
    const suffix =
        \\    ) << @backingInt(a); }
        \\};
        \\const Error = error{Oops};
        \\inline fn take(self: []u32, comptime T: type, comptime alignment: ?E, n: usize, address: usize) Error![]align(if (alignment) |a| a.bytes() else @alignOf(T)) T {
        \\    _ = n; _ = address; return self;
        \\}
        \\fn many(self: []u32, comptime size: usize, comptime alignment: E, n: usize, address: usize) Error![*]align(alignment.bytes()) u8 {
        \\    _ = size; _ = n; _ = address;
        \\    const ptr: [*]align(4) u8 = @ptrCast(self.ptr);
        \\    return ptr;
        \\}
        \\fn forward(self: []u32, comptime T: type, comptime alignment: ?E, n: usize) Error![]align(if (alignment) |a| a.bytes() else @alignOf(T)) T {
        \\    return take(self, T, alignment, n, 0);
        \\}
        \\export fn start() usize {
        \\    var x = [_]u32{11,22};
        \\    const a = forward(&x, u32, .small, 2) catch return 9;
        \\    const b = many(&x, 4, .small, 2, 0) catch return 8;
        \\    const c = forward(&x, u32, null, 2) catch return 7;
        \\    return 10 * @typeInfo(@TypeOf(a)).pointer.attrs.@"align".? + @typeInfo(@TypeOf(b)).pointer.attrs.@"align".? + b[0] + a.len + @typeInfo(@TypeOf(c)).pointer.attrs.@"align".?;
        \\}
    ;
    // Natural alignment stays four even as the explicit alignments change.
    inline for (.{ "1", "2", "1" }, .{ 2, 4, 2 }) |base, explicit| {
        try tests.checkSource(&s, prefix ++ base ++ suffix, "start", 11 * explicit + 11 + 2 + @alignOf(u32));
    }
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "3" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "4" ++ suffix, "start"));
}

test "fallible single pointer alignment follows the optional comptime argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = enum(u6) {
        \\    small = 1, _,
        \\    pub fn units(a: A) usize { return @as(usize, 1) << @backingInt(a); }
        \\};
        \\const Error = error{Empty};
        \\fn get(comptime T: type, comptime opt: ?A) Error!*align(if (opt) |a| a.units() else @alignOf(T)) T {
        \\    return @ptrFromInt(64);
        \\}
        \\export fn start() usize {
        \\    const V = struct { x: f32, y: f32, z: f32 };
        \\    const x = get(@typeInfo(*V).pointer.child, null) catch return 1;
        \\    const y = get(@typeInfo(*V).pointer.child, .small) catch return 2;
        \\    return 10 * @typeInfo(@TypeOf(x)).pointer.attrs.@"align".? + @typeInfo(@TypeOf(y)).pointer.attrs.@"align".?;
        \\}
    , "start", 42);
}

test "fallible single pointer alignment belongs to the optional record pointer slot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const A = enum(u6) {
        \\    small = 1, natural = 3, large = 4, _,
        \\    pub fn units(a: A) usize { return @as(usize, 1) << @backingInt(a); }
        \\};
        \\const Error = error{Empty};
        \\fn get(comptime T: type, comptime opt: ?A) Error!*align(if (opt) |a| a.units() else @alignOf(T)) T {
        \\    const bytes: [*]align(16) u8 = @ptrFromInt(64);
        \\    const a: A = opt orelse .natural;
        \\    const p: *align(a.units()) T = @ptrCast(bytes);
        \\    return p;
        \\}
        \\fn forward(comptime T: type, comptime opt: ?A) Error!*align(@alignOf(T)) T {
        \\    return get(T, opt);
        \\}
        \\export fn start() usize {
        \\    const R = struct { n: u8 };
        \\    const Box = struct { link: *const ?*const R };
        \\    const b: Box = .{ .link = &null };
        \\    const T = @TypeOf(b.link.*);
        \\    const x = get(T, null) catch return 1;
        \\    const y = get(T, .small) catch return 2;
        \\    const z = forward(T,
    ;
    const suffix =
        \\) catch return 3;
        \\    return 10 * @typeInfo(@TypeOf(x)).pointer.attrs.@"align".? + @typeInfo(@TypeOf(y)).pointer.attrs.@"align".? + @typeInfo(@TypeOf(z)).pointer.attrs.@"align".?;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ ".large" ++ suffix, "start", 90);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ ".small" ++ suffix, "start"));
}

test "byte casts to reflected optional record pointer slots check alignment and mutability" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "fn check(comptime T: type, bytes: [*]";
    const suffix =
        \\u8) u8 {
        \\    const p: *T = @ptrCast(bytes);
        \\    p.* = null;
        \\    return if (p.* == null) 42 else 1;
        \\}
        \\export fn start() u8 {
        \\    const R = struct { n: u8 };
        \\    const Box = struct { link: *const ?*const R };
        \\    const b: Box = .{ .link = &null };
        \\    var bytes: [8]u8 align(8) = @splat(255);
        \\    const x = check(@TypeOf(b.link.*), &bytes);
        \\    return x + bytes[7];
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "align(8) " ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "align(2) " ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "align(8) const " ++ suffix, "start"));
}

test "generic methods distinguish null from an optional enum with tag zero" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const A = enum(u6) {
        \\    zero = 0, _,
        \\    pub fn units(a: A) usize { return @as(usize, 1) << @backingInt(a); }
        \\};
        \\const Pool = struct {
        \\    data: []u8,
        \\    fn get(self: Pool, comptime T: type, comptime opt: ?A, n: usize, address: usize) error{Empty}![]align(if (opt) |a| a.units() else @alignOf(T)) T {
        \\        _ = n; _ = address;
        \\        if (opt == null) return error.Empty;
        \\        return self.data;
        \\    }
        \\};
        \\export fn start() usize {
        \\    var data = [_]u8{19};
        \\    const pool = Pool{ .data = &data };
        \\    const a = pool.get(u8, .zero, 1, 0) catch return 1;
        \\    const b = pool.get(u8, null, 1, 0) catch return a[0];
        \\    return b.len;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 19);
}

test "inline tuple edits bind fresh locals and reuse distinct type specializations" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix =
        \\noinline fn addSize(comptime T: type, x: usize) usize { return x + @sizeOf(T); }
        \\export fn start() usize {
        \\    var sum: usize = 0;
        \\    inline for (.{
    ;
    const suffix =
        \\    }, 2..) |T, i| {
        \\        const next = addSize(T, i);
        \\        var term: usize = next;
        \\        term *= i;
        \\        sum += term;
        \\    }
        \\    return sum;
        \\}
    ;
    inline for (.{ .{ u8, u32, u8 }, .{ u32, u8 }, .{ u8, u32, u8 } }, 0..) |types, revision| {
        comptime var fields: []const u8 = "";
        var expected: usize = 0;
        inline for (types, 2..) |T, i| {
            fields = fields ++ @typeName(T) ++ ",";
            expected += (@sizeOf(T) + i) * i;
        }
        try tests.checkSource(&s, prefix ++ fields ++ suffix, "start", expected);
        try testing.expectEqual(3, s.committed.?.units.count());
        if (revision != 0) try testing.expectEqual(2, s.committed.?.reused);
    }
}

test "inline for over a pointer to a tuple captures types in order" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    var sum: usize = 0;
        \\    inline for (&.{ f32, f64 }) |T| sum = sum * 10 + @sizeOf(T);
        \\    return sum;
        \\}
    , "start", 48);
}

test "inline scalar tuples capture values and check only reached indices" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    var sum: usize = 0;
        \\    inline for (.{}) |_| @compileError("empty");
        \\    inline for (.{ 7, 3, 5 }, 0..) |n, i| sum = sum * 3 + n + i;
        \\    inline for (.{ true, false, true }) |b| sum = sum * 2 + @intFromBool(b);
        \\    inline for (.{ 3.5, @as(f32, 1.5) }) |x| sum += @as(usize, @intFromFloat(x));
        \\    return sum;
        \\}
    , "start", 82 * 8 + 5 + 4);
    const prefix = "export fn start() usize { var sum: usize = 0; inline for (.{ 1, 2 }, 18446744073709551615..) |_, i| { sum = i; ";
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "} return sum; }", "start"));
    try tests.checkSource(&s, prefix ++ "break; } return sum; }", "start", std.math.maxInt(usize));
}

test "inline ranges fill independent generic array results in a runtime loop" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const source =
        \\inline fn flip(comptime N: usize, comptime T: type, xs: []T) [N]T {
        \\    var out: [N]T = undefined;
        \\    inline for (1..N + 1) |i| {
        \\        out[i - 1] = xs[N - i];
        \\    }
        \\    return out;
        \\}
        \\fn pairs(comptime T: type, xs: []T) void {
        \\    var i: usize = 0;
        \\    while (i + 3 <= xs.len) : (i += 3) {
        \\        const chunk = xs[i .. i + 3];
        \\        const result: [3]T = flip(3, T, chunk);
        \\        @memcpy(chunk, &result);
        \\    }
        \\}
        \\export fn start() usize {
        \\    var xs = [_]u16{ 1, 4, 2, 7, 8, 5, 9 };
        \\    pairs(u16, &xs);
        \\    var digits: usize = 0;
        \\    for (xs) |x| digits = digits * 10 + x;
        \\    return digits;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 2415879);
}

test "array length specializes dependent returns while the alphabet stays runtime" {
    const helper =
        \\fn encode(xs: anytype, upper: bool) [xs.len * 2]u8 {
        \\    if (xs.len == 0) return [_]u8{};
        \\    comptime check(@TypeOf(xs[0]) == u8);
        \\    const table = "0123456789" ++ if (upper) "ABCDEF" else "abcdef";
        \\    var buf: [xs.len * 2]u8 = undefined;
        \\    for (xs, 0..) |x, i| {
        \\        buf[i * 2] = table[x >> 4];
        \\        buf[i * 2 + 1] = table[x & 15];
        \\    }
        \\    return buf;
        \\}
        \\export fn start() u8 {
        \\    const xs = [_]u8{ 0xab, 0, 0xf1 };
        \\    const lo = encode(xs, false);
        \\    const hi = encode(xs, true);
        \\    if (lo.len != 6 or lo[0] != 'a' or lo[2] != '0' or lo[4] != 'f') return 1;
        \\    if (hi[1] != 'B' or hi[3] != '0' or hi[4] != 'F') return 2;
        \\
    ;
    const one = helper ++ "const tail = encode([_]u8{0xcd}, true); return tail[1]; }";
    const two = helper ++ "const tail = encode([_]u8{0xcd, 0xe9}, false); return tail[2]; }";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const check = "fn check(ok: bool) void { if (!ok) unreachable; }\n";
    try tests.checkSource(&s, check ++ helper ++ "const tail = encode([_]u8{}, true); return tail.len; }", "start", 0);
    try tests.checkSource(&s, check ++ one, "start", 'D');
    try testing.expectEqual(3, s.committed.?.units.count());
    try tests.checkSource(&s, check ++ two, "start", 'e');
    // Replay the caller, but re-evaluate both specializations' comptime checks.
    try testing.expectError(error.ReachedUnreachable, s.begin("fn check(ok: bool) void { if (ok) unreachable; }\n" ++ two, "start"));
    try tests.checkSource(&s, "const moved = 1;\n" ++ check ++ two, "start", 'e');
    try testing.expectEqual(1, s.committed.?.reused);
}

test "source parameters and runtime words have independent limits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix =
        \\noinline fn last(comptime T: type, comptime a: T, comptime b: T, comptime c: T,
        \\    _: T, _: T, _: T, _: T, _: T, _: T, _: T, _: T,
        \\    _: T, _: T, _: T, _: T, _: T, _: T, _: T,
    ;
    const body =
        \\ x: T) T { return a + b + c + d + x; }
        \\export fn start() u8 {
        \\    return last(u8, 1, 2, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    ;
    const end = " 4, 32); }";
    try tests.checkSource(&s, prefix ++ "comptime d: T," ++ body ++ end, "start", 42);
    try tests.checkSource(&s, prefix ++ "d: T," ++ body ++ end, "start", 42);
    try testing.expectError(error.UnsupportedSignature, s.compile(prefix ++ tests.repeat("comptime _: T, ", 44) ++ "comptime d: T," ++ body ++ tests.repeat(" 0,", 44) ++ end, "start"));
    const records =
        \\fn last(_: anytype, _: anytype, _: anytype, _: anytype,
        \\        _: anytype, _: anytype, _: anytype, _: anytype,
        \\        _: anytype, _: anytype, _: anytype, _: anytype,
        \\        _: anytype, _: anytype, _: anytype,
    ;
    const caller =
        \\ x: anytype) u8 { return x.n; }
        \\fn run(comptime T: type) T {
        \\    const R = struct { n: T };
        \\    const r = R{ .n = 42 };
        \\    return last(r, r, r, r, r, r, r, r, r, r, r, r, r, r, r,
    ;
    const finish = " r); } export fn start() u8 { return run(u8); }";
    try tests.checkSource(&s, records ++ caller ++ finish, "start", 42);
    try tests.checkSource(&s, records ++ "_: anytype," ++ caller ++ " r," ++ finish, "start", 42);
}

test "discarded undefined scalars preserve stack arguments across edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const caller =
        \\export fn start() u8 {
        \\    return mix(undefined, undefined, undefined, undefined, undefined, undefined, undefined, undefined,
        \\        u8, 3, 4, undefined, undefined, undefined, undefined, 2);
        \\}
        \\noinline fn mix(_: u64, _: u64, _: u64, _: u64, _: u64, _: u64, _: u64, _: u64,
        \\    comptime T: type, comptime bias: T, x: T, _: T, _: T, _: T,
    ;
    try tests.checkSource(&s, caller ++ "_: T, y: T) T { return x * 10 + y + bias; }", "start", 45);
    // The old caller's placeholder is no longer valid after naming the parameter.
    try tests.checkSource(&s, caller ++ "z: T, y: T) T { return x * 10 + y + bias + @sizeOf(@TypeOf(z)); }", "start", 46);
}

test "only literal undefined bypasses scalar coercion for a discard" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const pad = "noinline fn pad(_: u8, x: u8) u8 { return x; }";
    const call = "export fn start() u8 { return pad(undefined, 71); }";
    try tests.checkSource(&s, pad ++ call, "start", 71);
    try tests.checkSource(&s, "noinline fn pad(y: u8, x: u8) u8 { return x + @sizeOf(@TypeOf(y)); }" ++ call, "start", 72);
    try testing.expectError(error.UnsupportedExpression, s.compile("extern fn pad(u8, u8) u8;" ++ call, "start"));
    try testing.expectError(error.ArgumentOutOfRange, s.compile(pad ++ "export fn start() u8 { return pad(256, 71); }", "start"));
}

test "a slice and discarded scalars leave one last runtime slot" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const source =
        \\const data = [_]u8{13, 29};
        \\noinline fn last(xs: []const u8,
        \\    _: u64, _: u64, _: u64, _: u64, _: u64,
        \\    _: u64, _: u64, _: u64, _: u64, _: u64, _: u64, _: u64,
        \\    _: u64, _: u64, _: u64, _: u64, _: u64, _: u64, x: u8) u8 { return xs[1] + x; }
        \\export fn start() u8 {
        \\    return last(data[0..], undefined, undefined, undefined, undefined, undefined, undefined, undefined,
        \\        undefined, undefined, undefined, undefined, undefined,
        \\        undefined, undefined, undefined, undefined, undefined, undefined, 7);
        \\}
    ;
    try tests.checkSource(&s, source, "start", 36);
}

test "comptime enum switches select imported generic functions across replay" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const ops = @import("ops.zig");
        \\fn apply(comptime mode: enum { up, down }, x: u8) u8 {
        \\    const op = switch (mode) { .up => ops.inc, .down => ops.dec };
        \\    return op(u8, x);
        \\}
        \\export fn start() u8 { return apply(.up, 3) * 10 + apply(.down, 7); }
    };
    const ops =
        \\pub fn inc(comptime T: type, x: T) T { return x + 1; }
        \\pub fn dec(comptime T: type, x: T) T { return x - amount; }
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkFiles(&s, &.{ root, .{ .path = "ops.zig", .bytes = ops ++ "\nconst amount = 1;" } }, "start", 46);
    try tests.checkFiles(&s, &.{ root, .{ .path = "ops.zig", .bytes = ops ++ "\nconst amount = 3;" } }, "start", 44);
    // Only dec reads amount. Both apply specializations, inc and start survive.
    try testing.expectEqual(4, s.committed.?.reused);
}

test "a result alias selects the factory for a declaration literal across edits" {
    const prefix =
        \\const builtin = @import("builtin");
        \\const os = builtin.os.tag;
        \\const Mode = Options.ModeAlias;
        \\const Options = struct {
        \\    const ModeAlias = Choice;
        \\    const Choice = enum(u8) { left = 4 + 5, right = 1 };
        \\};
        \\fn Box(comptime mode: Mode, comptime T: type) type {
        \\    return struct {
        \\        data: []const T,
        \\        const Self = @This();
        \\        fn wrap(data: []const T) Self { return .{ .data = data }; }
        \\        fn read(self: Self) T {
        \\            return switch (mode) { .left => self.data[0], .right => self.data[1] };
        \\        }
        \\    };
        \\}
        \\fn make(data: []const u8) Native { return .wrap(data); }
        \\fn checked(comptime T: type, data: []const T) !Native {
        \\    if (data.len < 2) return error.Short;
        \\    return .wrap(data);
        \\}
        \\export fn start() u8 {
        \\    const box = make("ab");
        \\    const other = checked(u8, "ab") catch return 0;
        \\    if (other.read() != box.read()) return 1;
        \\    return box.read();
        \\}
        \\const Native = Box(switch (os) { .windows => @compileError("inactive"), else => .
    ;
    const suffix = " }, u8);";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s, prefix ++ "left" ++ suffix, "start", 'a');
    try tests.checkSource(&s, prefix ++ "right" ++ suffix, "start", 'b');
    try testing.expectError(error.MissingMember, s.compile(prefix ++ "missing" ++ suffix, "start"));
    try tests.checkSource(&s, "const pad = 42;\n" ++ prefix ++ "left" ++ suffix, "start", 'a');
}

test "free constructor preserves the returned factory's captures across method calls" {
    const root =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const group = lib.group(u8, "abg", "ga");
        \\    if (!group.contains('a') or group.contains('b')) return 9;
        \\    var it = lib.make(u8, "abg", 1);
        \\    const first = it.peek() orelse return 5;
        \\    const a = it.take() orelse return 1;
        \\    const b = it.take() orelse return 2;
        \\    if (it.take() != null) return 3;
        \\    if (it.take() != null) return 4;
        \\    if (it.peek() != null) return 7;
        \\    if (first.value != a[0]) return 8;
        \\    it = lib.reset(u8, "wxyz", 1);
        \\    if (it.first()[0] != 'w') return 9;
        \\    return b[0] - a[0];
        \\}
    ;
    const lib =
        \\const Kind = enum { many, one, other };
        \\pub fn group(comptime T: type, bytes: []const T, step: []const T) Cursor(T, .many) {
        \\    return .{ .bytes = bytes, .pos = 0, .step = step };
        \\}
        \\pub fn make(comptime T: type, bytes: []const T, step: T) Cursor(T, .one) {
        \\    return .{ .bytes = bytes, .pos = 0, .step = step };
        \\}
        \\fn Cursor(comptime T: type, comptime kind: Kind) type {
        \\    return struct {
        \\        bytes: []const T,
        \\        pos: ?usize,
        \\        step: switch (kind) { .many => []const T, .one, .other => T },
        \\        const Self = @This();
        \\        pub fn contains(self: Self, target: T) bool {
        \\            for (self.step) |item| {
        \\                if (item == target) return true;
        \\            }
        \\            return false;
        \\        }
        \\        const Item = struct { value: switch (kind) { .many => []const T, .one, .other => T } };
        \\        pub fn peek(self: *Self) ?Item {
        \\            const pos = self.pos orelse return null;
        \\            return .{ .value = self.bytes[pos] };
        \\        }
        \\        pub fn first(self: *Self) []const T { return self.take().?; }
        \\        pub fn take(self: *Self) ?[]const T {
        \\            const pos = self.pos orelse return null;
        \\            const end = if (pos == 0) blk: {
        \\                self.pos = pos + switch (kind) { .many => self.step.len, .one, .other => 2 };
        \\                break :blk self.step;
        \\            } else blk: {
        \\                self.pos = null;
        \\                break :blk self.bytes.len;
        \\            };
        \\            return self.bytes[pos..end];
        \\        }
        \\    };
        \\}
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const reset = lib ++ "\npub fn reset(comptime T: type, bytes: []const T, step: T) Cursor(T, .";
    const tail = ") { return .{ .bytes = bytes, .pos = 0, .step = step }; }";
    var files = [_]Session.Source{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = reset ++ "one" ++ tail } };
    try tests.checkFiles(&s, &files, "start", 6);
    files[1].bytes = reset ++ "other" ++ tail;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = "const extra = 1;\n" ++ reset ++ "one" ++ tail;
    try tests.checkFiles(&s, &files, "start", 6);

    // Each trip must start with a fresh mutable cursor, even after exhaustion.
    files[0].bytes =
        \\const lib = @import("lib.zig");
        \\fn first(bytes: []const u8) u8 { return bytes[0]; }
        \\export fn start() u8 {
        \\    var hash: u8 = 0;
        \\    for (0..2) |i| {
        \\        var it = lib.make(u8, "abg", @intCast(i));
        \\        while (it.take()) |part| {
        \\            hash = hash *% 3 +% first(if (part.len == 0) "." else part);
        \\        }
        \\    }
        \\    return hash;
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", ((@as(u8, '.') *% 3 +% 'g') *% 3 +% 'a') *% 3 +% 'g');
}

test "dependent parameters preserve signedness and logical width across replay" {
    const helper =
        \\fn check(comptime T: type, lhs: T, rhs: T, expected: T) !void {
        \\    var x = lhs;
        \\    x +|= rhs;
        \\    if (x != expected) return error.Wrong;
        \\}
    ;
    const caller =
        \\export fn start() u8 {
        \\    check(i2, 1, 1, 1) catch unreachable;
        \\    check(u2, 1, 1, 2) catch unreachable;
        \\    check(i3, 1, 1, 2) catch unreachable;
        \\    check(i2, -2, -1, -2) catch unreachable;
        \\    return 5;
        \\}
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s, helper ++ caller, "start", 5);
    try testing.expectEqual(4, s.committed.?.units.count());
    try tests.checkSource(&s, "const moved = 0;\n" ++ helper ++ caller, "start", 5);
    try testing.expectEqual(4, s.committed.?.reused);
}

test "constant switch demands only the selected generic function and follows imported aliases" {
    const root =
        \\const math = @import("math.zig");
        \\const Sign = enum { pos, neg };
        \\fn apply(x: u8) u8 {
        \\    const sign: Sign = if (math.mode == 0) .pos else .neg;
        \\    const add = switch (sign) { .pos => math.add, .neg => math.sub };
        \\    return add(u8, x, 7) catch 0;
        \\}
        \\export fn start() u8 { return apply(34); }
    ;
    const ops: Session.Source = .{ .path = "ops.zig", .bytes =
        \\pub fn add(comptime T: type, a: T, b: T) error{Overflow}!T {
        \\    const sum = @addWithOverflow(a, b);
        \\    if (sum[1] != 0) return error.Overflow;
        \\    return sum[0];
        \\}
        \\pub fn sub(comptime T: type, a: T, b: T) error{Overflow}!T {
        \\    const diff = @subWithOverflow(a, b);
        \\    if (diff[1] != 0) return error.Overflow;
        \\    return diff[0];
        \\}
    };
    const math = "const ops = @import(\"ops.zig\"); pub const add = ops.add; pub const sub = ";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ math ++ "ops.missing; pub const mode: u8 = 0;", 41, 0 },
        .{ math ++ "ops.sub; pub const mode: u8 = 0;", 41, 3 },
        .{ math ++ "ops.sub; pub const mode: u8 = 1;", 27, 1 },
        .{ math ++ "ops.add; pub const mode: u8 = 1;", 41, 2 },
    }) |edit| {
        try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "math.zig", .bytes = edit[0] }, ops }, "start", edit[1]);
        try testing.expectEqual(3, s.committed.?.units.count());
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
}

test "generic slice values snapshot the descriptor but share the bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime T: type, items: []T, value: T, bytes: []u8) usize {
        \\    items[0] = items[1];
        \\    bytes[0] = 7;
        \\    return value.len * 10 + value[0];
        \\}
        \\export fn start() usize {
        \\    var bytes = [_]u8{ 3, 4 };
        \\    var items = [_][]const u8{ &bytes, "xyz" };
        \\    const result = read([]const u8, &items, items[0], &bytes);
        \\    return result + items[0].len;
        \\}
    , "start", 30);
}

test "returned slots borrow the backing table, not the receiver" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const stack =
        \\const Part = []const u8;
        \\fn Stack(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        items: []T,
        \\        src: T,
        \\        fn init(buf: []T, src: T) Self { return .{ .items = buf[0..0], .src = src }; }
        \\        fn next(self: *Self) *T {
        \\            self.items.len += 1;
        \\            return &self.items[self.items.len - 1];
        \\        }
        \\        fn push(self: *Self, x: T) void { self.next().* = x; }
        \\        fn move(self: *Self) void { self.push(self.src); }
        \\        fn pop(self: *Self) ?T {
        \\            if (self.items.len == 0) return null;
        \\            const x = self.items[self.items.len - 1];
        \\            self.items[self.items.len - 1] = undefined;
        \\            self.items.len -= 1;
        \\            return x;
        \\        }
        \\        fn fill(self: *Self) void {
    ;
    const tail =
        \\            a.move();
        \\        }
        \\    };
        \\}
        \\export fn start() usize {
        \\    var buf: [2][]const u8 = undefined;
        \\    var outer = Stack(Part).init(&buf, "x");
        \\    outer.items.len = 1;
        \\    outer.fill();
        \\    const x = outer.pop() orelse return 1;
        \\    if (outer.pop() != null) return 2;
        \\    return x[1] + x.len;
        \\}
    ;
    try tests.checkSource(&s, stack ++ "var a = Self.init(self.items, \"abc\");" ++ tail, "start", 101);
    try testing.expectError(error.UnsupportedBody, s.begin(stack ++
        "var local = [_]u8{ 1, 2 }; var a = Self.init(self.items, &local);" ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(stack ++
        "var local = [_]u8{ 1, 2 }; var a = Self.init(self.items, \"x\"); a.push(&local);" ++ tail, "start"));
}

test "local generic methods swap slice descriptors only within one table" {
    const source =
        \\fn swap(comptime T: type, a: *T, b: *T) void {
        \\    const old = a.*;
        \\    a.* = b.*;
        \\    b.* = old;
        \\}
        \\fn run(comptime T: type, xs: []T, ys: []T, i: usize) void {
        \\    const View = struct {
        \\        left: []T,
        \\        right: []T,
        \\        fn exchange(v: @This(), j: usize) void {
        \\            swap(T, &v.left[0], &v.
    ;
    const tail =
        \\[j]);
        \\        }
        \\    };
        \\    const view = View{ .left = xs, .right = ys };
        \\    view.exchange(i);
        \\}
        \\export fn start() usize {
        \\    var a = [_][]const u8{ "a", "xyz" };
        \\    var b = [_][]const u8{ "b", "cd" };
        \\    run([]const u8, &a, &b,
    ;
    const end = "); return a[0].len * 10 + a[1].len + a[0][0]; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "left" ++ tail ++ "1" ++ end, "start", 151);
    try tests.checkSource(&s, source ++ "left" ++ tail ++ "0" ++ end, "start", 110);
    try tests.checkSource(&s, source ++ "left" ++ tail ++ "2" ++ end, "start", error.OutOfBounds);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ "right" ++ tail ++ "1" ++ end, "start"));
}

test "a generic scalar result uses the concrete type in its helper body" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Narrow(comptime T: type) type {
        \\    const bits: u16 = @typeInfo(T).int.bits;
        \\    const width = 16 - @clz(bits - 1);
        \\    return @Int(.unsigned, width);
        \\}
        \\fn low(comptime T: type, x: T) Narrow(T) { return @truncate(x); }
        \\export fn start() u8 { return @as(u8, low(u16, 0x412a)) + low(u64, 0x412a); }
    , "start", 52);
    try tests.checkSource(&s,
        \\fn Half(comptime T: type) type {
        \\    return switch (@typeInfo(T)) {
        \\        .int => |info| @Int(.unsigned, (info.bits + 1) / 2),
        \\        else => T,
        \\    };
        \\}
        \\fn low(x: anytype) Half(@TypeOf(x)) { return @truncate(x); }
        \\export fn start() u16 { return @as(u16, low(@as(u16, 0x1234))) + low(@as(u32, 0x1234)); }
    , "start", 0x34 + 0x1234);
}

test "a generic branch can initialize a named record field by field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { x: usize, y: usize };
        \\fn read(comptime T: type, n: T) usize {
        \\    if (n > 0) {
        \\        var pair: Pair = undefined;
        \\        pair.x = n;
        \\        pair.y = 1;
        \\        return pair.x + pair.y;
        \\    }
        \\    return 0;
        \\}
        \\export fn start() usize { return read(usize, 8); }
    , "start", 9);
}

test "nested loop exits call the local receiver in its declaring file" {
    const root =
        \\fn run(comptime T: type, xs: []T) void {
        \\    const View = struct {
        \\        data: []T,
        \\        pub fn add(v: @This(), i: usize) void { v.data[i] += 3; }
        \\    };
        \\    @import("other.zig").apply(View{ .data = xs }, xs.len);
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 1, 2 };
        \\    run(u8, &a);
        \\    return a[0] * 10 + a[1];
        \\}
    ;
    const other =
        \\pub fn apply(view: anytype, n: usize) void {
        \\    var i: usize = 0;
        \\    while (i < n) : (i += 1) {
        \\        if (i != 0) {
        \\            if (n == 2) { break view.add(i); } else { break view.add(0); }
        \\        }
        \\        if (n == 1) break view.add(0);
        \\    }
        \\}
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for ([_][:0]const u8{ root, "const moved = 1;\n" ++ root, root }) |source| {
        try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = source }, .{ .path = "other.zig", .bytes = other } }, "start", 15);
    }
}

test "local records borrow slices and bind callbacks per specialization across edits" {
    const source =
        \\fn put(comptime T: type, dest: *T, x: T) void { dest.* = x; }
        \\fn apply(view: anytype) void {
        \\    var i: usize = 0;
        \\    while (i < 2) : (i += 1) {
        \\        var j = i;
        \\        while (j > 0) : (j -= 1) { view.update(j); }
        \\    }
        \\}
        \\fn run(comptime T: type, xs: []T, bias: anytype, comptime op: fn (@TypeOf(bias), T) T) void {
        \\    const View = struct {
        \\        values: []T,
        \\        amount: @TypeOf(bias),
        \\        fn update(v: @This(), i: usize) void {
        \\            put(T, &v.values[i], op(v.amount, v.values[i]));
        \\        }
        \\    };
        \\    apply(View{ .values = xs, .amount = bias });
        \\}
        \\fn twice(_: void, x: u16) u16 { return x * 2; }
        \\export fn start() u16 {
        \\    var a = [_]u16{ 7, 11 };
        \\    run(u16, &a, {}, twice);
        \\    run(u16, &a, @as(u16, 3), shift);
        \\    return a[0] * 10 + a[1];
        \\}
    ;
    const add = "\nfn shift(n: u16, x: u16) u16 { return x + n; }";
    const sub = "\nfn shift(n: u16, x: u16) u16 { return x - n; }";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s, source ++ add, "start", 95);
    try tests.checkSource(&s, "const moved = 1;\n" ++ source ++ sub, "start", 89);
    try tests.checkSource(&s, source ++ add, "start", 95);
}

test "factory methods forward captured and inferred result types across helper edits" {
    const caller =
        \\const lib = @import("lib.zig");
        \\export fn start() usize {
        \\    const a = lib.A.get(@as(u8, 17));
        \\    const b = lib.B.get(@as(u8, 31));
        \\    if (a != 17 or b != 31) return 0;
        \\    return 10 * @sizeOf(@TypeOf(a)) + @sizeOf(@TypeOf(b));
        \\}
    ;
    const lib =
        \\fn Make(comptime T: type) type {
        \\    return struct {
        \\        fn Choose(comptime X: type, comptime Y: type) type { return Pick(Y, X, u32); }
        \\        pub fn get(x: anytype) Choose(@TypeOf(x), T) { return x; }
        \\    };
        \\}
        \\pub const A = Make(u16);
        \\pub const B = Make(u64);
    ;
    const captured = "\nfn Pick(comptime T: type, comptime _: type, comptime _: type) type { return T; }";
    const inferred = "\nfn Pick(comptime _: type, comptime T: type, comptime _: type) type { return T; }";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, usize, usize }{
        .{ lib ++ captured, 28, 0 },
        .{ "const moved = 0;\n" ++ lib ++ captured, 28, 3 },
        .{ lib ++ inferred, 11, 0 },
        .{ lib ++ captured, 28, 0 },
    }) |edit| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = caller },
            .{ .path = "lib.zig", .bytes = edit[0] },
        }, "start", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
}

test "computed record parameters keep the factory specialization of the result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Box(comptime T: type) type { return struct { value: T, tag: u8 }; }
        \\fn make(comptime T: type, x: T) Box(T) { return .{ .value = x, .tag = 2 }; }
        \\fn read(comptime T: type, extra: u8, box: Box(T), tail: u8) u8 {
        \\    return @as(u8, @intCast(box.value)) + box.tag + extra + tail;
        \\}
        \\export fn start() u8 {
        \\    const a = make(u64, 5);
        \\    const b = Box(u32){ .value = 13, .tag = 2 };
        \\    return read(Input, 1, a, 3) + read(u32, 7, b, 9);
        \\}
        \\const Input =
    ;
    try tests.checkSource(&s, source ++ " u64;", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ " i64;", "start"));
}

test "type functions in generic results preserve slices and follow helper edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const caller =
        \\fn Forward(comptime T: type) type { return Result(T); }
        \\fn tail(n: usize, xs: anytype) Forward(@TypeOf(xs)) { return xs[n..]; }
        \\export fn start() u16 {
        \\    var a = [_]u16{ 13, 521, 9 };
        \\    const xs: []u16 = &a;
        \\    tail(1, xs)[0] = 713;
        \\    const view: []const u16 = xs;
        \\    return tail(1, view)[0];
        \\}
    ;
    try tests.checkSource(&s, caller ++ "\nfn Result(comptime T: type) type { return T; }", "start", 713);
    const fixed =
        \\fn Pick(comptime _: type, comptime T: type) type { return T; }
        \\export fn start() u16 {
        \\    const a = [_]u16{ 513, 913 };
        \\    return second(u16, &a);
        \\}
        \\fn second(comptime T: type, s: []const T) Pick(
    ;
    try tests.checkSource(&s, fixed ++ "@TypeOf(s), T) { return s[1]; }", "start", 913);
    inline for (.{ "T", "1, T", "@compileError(\"stop\"), T" }) |args| {
        try testing.expectError(error.UnsupportedSignature, s.begin(fixed ++ args ++ ") { return s[1]; }", "start"));
    }
    const scalar =
        \\fn value(x: anytype) Result(@TypeOf(x)) { return x; }
        \\export fn start() usize { return @sizeOf(@TypeOf(value(@as(u8, 7)))); }
    ;
    try tests.checkSource(&s, scalar ++ "\nfn Result(comptime T: type) type { return T; }", "start", 1);
    try tests.checkSource(&s, scalar ++ "\nfn Result(comptime _: type) type { return u32; }", "start", 4);
    try testing.expectError(error.ComptimeError, s.begin(scalar ++ "\nfn Result(comptime T: type) type { if (T == u8) @compileError(\"stop\"); return T; }", "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin(scalar ++ "\nfn Result(comptime T: type) type { return Result(T); }", "start"));
}

test "nested result calls track both helpers across edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const caller =
        \\fn value(x: anytype) Outer(u16, Inner(@TypeOf(x))) { return x; }
        \\export fn start() usize { return @sizeOf(@TypeOf(value(@as(u8, 7)))); }
    ;
    const identity = "\nfn Inner(comptime T: type) type { return T; }";
    const widen = "\nfn Inner(comptime _: type) type { return u32; }";
    const second = "\nfn Outer(comptime _: type, comptime T: type) type { return T; }";
    const first = "\nfn Outer(comptime T: type, comptime _: type) type { return T; }";
    try tests.checkSource(&s, caller ++ identity ++ second, "start", 1);
    try tests.checkSource(&s, caller ++ widen ++ second, "start", 4);
    try tests.checkSource(&s, caller ++ widen ++ first, "start", 2);
    try tests.checkSource(&s, caller ++ widen ++ first, "start", 2);
    try testing.expect(s.committed.?.reused > 0);
}

test "nested aliases preserve the error set and slice payload" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const caller =
        \\const Error = error{Fail};
        \\const Outer = Pick;
        \\const Inner = Identity;
        \\fn Pick(comptime T: type) type { return T; }
        \\fn tail(n: usize, xs: anytype) Error!Outer(Inner(@TypeOf(xs))) { return xs[n..]; }
        \\export fn start() u16 {
        \\    var a = [_]u16{ 13, 521, 9 };
        \\    const xs: []u16 = &a;
        \\    const t = tail(1, xs) catch return 1;
        \\    return t[0];
        \\}
    ;
    try tests.checkSource(&s, caller ++ "\nfn Identity(comptime T: type) type { return T; }", "start", 521);
    try testing.expectError(error.UnsupportedSignature, s.begin(caller ++ "\nfn Identity(comptime _: type) type { return u32; }", "start"));
}

test "a forwarded null coerces to its optional slice peer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn inner(comptime T: type, a: T, b: T) u8 {
        \\    if (a != null) return 1;
        \\    const bytes = b orelse return 2;
        \\    return bytes[0];
        \\}
        \\inline fn forward(a: anytype, b: anytype) u8 {
        \\    const T = @TypeOf(a, b);
        \\    return inner(T, a, b);
        \\}
        \\export fn start() u8 {
        \\    const bytes: ?[]const u8 = "*";
        \\    return forward(null, bytes);
        \\}
    , "start", 42);
}

test "nested type calls preserve runtime optional slices" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Identity(comptime T: type) type { return T; }
        \\fn tail(xs: anytype, n: usize) ?Identity(Identity(@TypeOf(xs))) {
        \\    if (n > xs.len) return null;
        \\    return @ptrCast(@alignCast(xs[n..]));
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 13, 211, 9 };
        \\    const xs: []u8 = &a;
        \\    if (tail(xs, 4) != null) return 1;
        \\    const t = tail(xs, 1) orelse return 2;
        \\    if (t.len != 2) return 3;
        \\    return t[0];
        \\}
    , "start", 211);
}

test "anonymous comptime enum members select distinct instances across edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const caller = "export fn start() u8 { return adjust(10, .pos) + adjust(8, .neg); }";
    const body =
        \\) u8 {
        \\    if (sign == .neg) return x - 3;
        \\    return x + 1;
        \\}
    ;
    const prefix = "fn adjust(x: u8, comptime sign: enum ";
    try tests.checkSource(&s, caller ++ prefix ++ "{ pos, neg }" ++ body, "start", 16);
    try testing.expectEqual(3, s.committed.?.units.count());
    try tests.checkSource(&s, caller ++ prefix ++ "{ neg, pos }" ++ body, "start", 16);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.MissingMember, s.compile(caller ++ prefix ++ "{ neg, other }" ++ body, "start"));
    try testing.expect(s.diagnostic != null);
}

test "comptime enum literals distinguish scopes and reuse unchanged specializations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn scoped(comptime scope: @EnumLiteral()) type {
        \\    return struct {
        \\        fn value() u8 { return weight(scope); }
        \\    };
        \\}
        \\fn weight(comptime scope: @EnumLiteral()) u8 {
        \\    if (scope == .red) return 4;
        \\    if (scope == .tan) return 2;
        \\    return 7;
        \\}
        \\const default = scoped(other);
        \\const value = default.value;
        \\export fn start() u8 { return scoped(.red).value() * 10 + value(); }
    ;
    try tests.checkSource(&s, body ++ "const other = .tan;", "start", 42);
    try testing.expectEqual(5, s.committed.?.units.count());
    try tests.checkSource(&s, body ++ "const other = .sky;", "start", 47);
    try testing.expectEqual(2, s.committed.?.reused);
    try tests.checkSource(&s, body ++ "const other = .red;", "start", 44);
    try testing.expectEqual(3, s.committed.?.units.count());
    try testing.expectEqual(2, s.committed.?.reused);
}

test "inferred aliases of imported factories keep their captured scope across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const a = lib.scoped(.red);
        \\export fn start() u8 { return a.value(9) * 10 + b.value(9); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "const b = lib.scoped(.tan);" },
        .{ .path = "lib.zig", .bytes =
        \\pub fn scoped(comptime scope: @EnumLiteral()) type {
        \\    return struct {
        \\        pub fn value(arg: anytype) u8 { return if (scope == .red) arg - 5 else arg - 7; }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ "const b = lib.scoped(.red);";
    try tests.checkFiles(&s, &files, "start", 44);
    try testing.expect(s.committed.?.reused != 0);
}

test "named factory methods rebind typed record captures across edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix =
        \\fn Settings(comptime T: type) type {
        \\    return struct { seed: T, flip: bool, mask: T };
        \\}
        \\fn Make(comptime T: type, comptime config: Settings(T)) type {
        \\    return struct {
        \\        fn compute(x: T) T {
        \\            if (config.flip) return (x + config.seed) ^ config.mask;
        \\            return x + config.seed;
        \\        }
        \\    };
        \\}
        \\const A = Make(u8, .{ .seed = 9, .flip = true, .mask = 3 });
        \\export fn start() u8 { return A.compute(4) + B.compute(4); }
        \\const B = Make(u8, .{ .mask = 3,
    ;
    try tests.checkSource(&s, prefix ++ ".flip = false, .seed = 9 });", "start", 27);
    try testing.expectEqual(3, s.committed.?.units.count());
    try tests.checkSource(&s, prefix ++ ".flip = true, .seed = 9 });", "start", 28);
    try testing.expectEqual(2, s.committed.?.units.count());
    try testing.expectEqual(2, s.committed.?.reused);
    try testing.expectError(error.MissingMember, s.compile(prefix ++ ".flip = true });", "start"));
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ ".flip = 1, .seed = 9 });", "start"));
    try testing.expectError(error.OutOfRange, s.compile(prefix ++ ".flip = true, .seed = 256 });", "start"));
    try tests.checkSource(&s, prefix ++ ".flip = true, .seed = 10 });", "start", 27);
    try testing.expectEqual(3, s.committed.?.units.count());
    try testing.expectEqual(2, s.committed.?.reused);
}

test "direct factory literals follow captured slice types and factory edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\export fn start() u8 {
        \\    const a = View(u8){ .items = "ab" };
        \\    const b = View(u16){ .items = &[_]u16{ 4, 513 } };
        \\    const c = View(f32){ .items = &[_]f32{ 1.5, 2.5 } };
        \\    const d = View(u3){ .items = &[_]u3{ 2, 7 } };
        \\    if (b.items[1] != 513) return 0;
        \\    if (c.items[1] != 2.5) return 1;
        \\    if (d.items[1] != 7) return 2;
        \\    return a.items[a.index];
        \\}
        \\fn View(comptime T: type) type {
        \\    return struct { items: []const T, index: usize =
    ;
    try tests.checkSource(&s, source ++ "0 }; }", "start", 'a');
    try tests.checkSource(&s, source ++ "1 }; }", "start", 'b');
}

test "direct factory literals resolve qualified union fields across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const v = lib.Box(u8){ .item = 9, .state = .{ .code = 33 } };
        \\    return v.item + v.state.code;
        \\}
    ;
    const factory =
        \\const types = @import("types.zig");
        \\pub fn Box(comptime T: type) type {
        \\    return struct { item: T, state: types.State };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "lib.zig", .bytes = factory },
        .{ .path = "types.zig", .bytes = "pub const State = union(enum) { code: u8, idle };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "pub const State = union(enum) { idle, other: u64, code: u8 };";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a nested try supplies a factory record pointer field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Owner = struct { n: u8 };
        \\fn Box(comptime T: type) type { return struct { owner: *Owner, value: T }; }
        \\fn get(p: *Owner, fail: bool) error{Bad}!*Owner {
        \\    if (fail) return error.Bad;
        \\    return p;
        \\}
        \\fn read(p: *Owner, fail: bool) error{Bad}!u8 {
        \\    const b = Box(u8){ .owner = try get(p, fail), .value = 10 };
        \\    return b.owner.n + b.value;
        \\}
        \\export fn start() u8 {
        \\    var owner = Owner{ .n = 32 };
        \\    if (read(&owner, true)) |_| return 1 else |_| {}
        \\    return read(&owner, false) catch return 2;
        \\}
    , "start", 42);
}

test "a conditional factory captures a declared union for its methods" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { code: u8, empty };
        \\fn Box(comptime T: type, comptime small: bool) type {
        \\    if (small) return u8;
        \\    return struct {
        \\        value: T,
        \\        fn read(self: @This()) u8 { return self.value.code; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const b = Box(Item, false){ .value = .{ .code = 42 } };
        \\    return b.read();
        \\}
    , "start", 42);
}

test "fallible factory results carry a union argument and a file-level pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Owner = struct { n: u8 };
        \\const Item = union(enum) {
        \\    float: f64, extra: Owner, code: u8,
        \\    pub fn init(fail: anytype) error{Bad}!@This() {
        \\        if (fail) return error.Bad;
        \\        return .{ .code = 42 };
        \\    }
        \\};
        \\fn Box(comptime T: type) type { return struct { value: T }; }
        \\fn Owned(comptime T: type) type {
        \\    return struct {
        \\        owner: *Owner, value: T,
        \\        pub fn read(self: @This()) u8 { return self.owner.n; }
        \\    };
        \\}
        \\fn missing(comptime T: type) error{Bad}!Owned(T) { return error.Bad; }
        \\fn item(comptime T: type, fail: bool) error{Bad}!T {
        \\    return T.init(fail);
        \\}
        \\fn make(comptime T: type, fail: bool) error{Bad}!Box(T) {
        \\    return .{ .value = try item(T, fail) };
        \\}
        \\export fn start() u8 {
        \\    if (missing(Item)) |_| return 4 else |err| if (err != error.Bad) return 5;
        \\    var owner = Owner{ .n = 7 };
        \\    const owned = Owned(Item){ .owner = &owner, .value = .{ .code = 6 } };
        \\    if (owned.owner.n != 7) return 6;
        \\    if (owned.read() != 7) return 7;
        \\    const b = make(Item, false) catch return 1;
        \\    if (make(Item, true)) |_| return 2 else |err| if (err != error.Bad) return 3;
        \\    return b.value.code;
        \\}
    , "start", 42);
}

test "factory slice elements keep their stride and child type across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Slice = []T;
        \\        items: Slice,
        \\        capacity: usize,
        \\        fn init(buffer: Slice) Self {
        \\            return .{ .items = buffer, .capacity = buffer.len };
        \\        }
        \\        fn second(self: *const Self) ?T { return self.items[1]; }
        \\    };
        \\}
        \\const Words = List([]const u16);
        \\export fn start() u8 {
        \\    var a = [_][]const u8{ "x", "ab" };
        \\    var b = [_][]const u16{ &[_]u16{1}, &[_]u16{2, 513} };
        \\    const x = List([]const u8).init(&a);
        \\    const y = Words.init(&b);
        \\    if (x.capacity != 2) return 1;
        \\    if (y.second()) |words| {
        \\        if (words[1] != 513) return 2;
        \\    } else return 3;
        \\    if (x.second()) |bytes| return bytes[
    ;
    try tests.checkSource(&s, source ++ "0]; return 4; }", "start", 'a');
    try tests.checkSource(&s, source ++ "1]; return 4; }", "start", 'b');
    try testing.expectEqual(4, s.committed.?.reused);
}

test "factory slice aliases retain record identity and access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Item = struct { value: u32 };
        \\const Other = struct { value: u32 };
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        const Slice = []
    ;
    const middle =
        \\T;
        \\        items: Slice,
        \\        fn init(buffer: Slice) @This() { return .{ .items = buffer }; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var buf: [2]Item = undefined;
        \\    const list = List(
    ;
    const suffix =
        \\).init(&buf);
        \\    list.items[1].value = 73;
        \\    return @intCast(buf[1].value);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ middle ++ "Item" ++ suffix, "start", 73);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const " ++ middle ++ "Item" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ middle ++ "Other" ++ suffix, "start"));
}

test "factory record slots retain identity, access and lifetime through a call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Item = struct { name: ?[]const u8 };
        \\const Other = struct { name: ?[]const u8 };
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Slice = []T;
        \\        items: Slice,
        \\        fn init(buf: Slice) Self { return .{ .items = buf[0..0] }; }
        \\        fn next(self: *Self)
    ;
    const next =
        \\T {
        \\            self.items.len += 1;
        \\            return &self.items[self.items.len - 1];
        \\        }
        \\        fn push(self: *Self, x:
    ;
    const push = ") void { self.next().* = x; }";
    const tail =
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var buf: [2]Item = undefined;
        \\    var list = List(Item).init(&buf);
        \\    list.push(.{ .name = "abc" });
        \\    list.push(.{ .name = "xy" });
        \\    if (list.items.len != 2 or buf[0].name.?[1] != 'b') return 1;
        \\    return buf[1].name.?[1];
        \\}
    ;
    const direct = head ++ " *";
    const fallible = head ++ " error{Full}!*";
    const checked = ") void { const slot = self.next() catch return; slot.* = x; }";
    try testing.expectError(error.UnsupportedBody, s.begin(direct ++ next ++
        \\T) void {
        \\            var b = [_]u8{ 1, 2 };
        \\            const y = Item{ .name = &b };
        \\            self.next().* = y;
        \\            _ = x;
        \\        }
    ++ tail, "start"));
    // The receiver is local, but its backing array belongs to the caller.
    const escape =
        \\    };
        \\}
        \\fn put(buf: []Item) void {
        \\    var list = List(Item).init(buf);
        \\    var b = [_]u8{ 1, 2 };
        \\    list.push(.{ .name = &b });
        \\}
        \\export fn start() u8 {
        \\    var buf: [2]Item = undefined;
        \\    put(&buf);
        \\    return buf[0].name.?[0];
        \\}
    ;
    inline for (.{ direct, fallible }, .{ push, checked }) |prefix, body| {
        try tests.checkSource(&s, prefix ++ next ++ "T" ++ body ++ tail, "start", 'y');
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const " ++ next ++ "T" ++ body ++ tail, "start"));
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ next ++ "Other" ++ body ++ tail, "start"));
        try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ next ++ "T" ++ body ++ escape, "start"));
    }
}

test "forwarded factory fields support whole stores and by-value @This receivers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const State = struct {
        \\    guard: usize,
        \\    cell: lib.Cell(u8),
        \\    fn replace(p: *State, v: lib.Cell(u8)) void {
        \\        defer p.cell = v;
        \\    }
        \\};
        \\export fn start() usize {
        \\    var state: State = .{ .guard = 13, .cell = .empty };
        \\    var v: lib.Cell(u8) = .empty;
        \\    v.n = 29;
        \\    state.replace(v);
        \\    return state.guard + state.cell.n;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\const impl = @import("impl.zig");
        \\pub fn Cell(comptime T: type) type { return impl.Make(T, null); }
        },
        .{ .path = "impl.zig", .bytes =
        \\pub const Mode = enum { special };
        \\pub fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    if (mode) |_| @compileError("inactive");
        \\    return struct {
        \\        const Self = @This();
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        items: Slice,
        \\        n: usize,
        \\        pub const empty: Self = .{ .items = &.{}, .n = 1 };
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes =
        \\const lib = @import("lib.zig");
        \\const Reader = struct {
        \\    item: *const lib.Cell(u8),
        \\    fn read(self: @This()) usize { return self.item.n; }
        \\};
        \\export fn start() usize {
        \\    var item: lib.Cell(u8) = .empty;
        \\    item.n = 42;
        \\    const r: Reader = .{ .item = &item };
        \\    return r.read();
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "forwarded factory pointees bind the defining namespace and null capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const Item = struct { value: u32, name: ?[]const u8 };
        \\fn List(comptime T: type) type { return lib.Make(T, null); }
        \\export fn start() u8 {
        \\    var buf: [2]Item = undefined;
        \\    var list = List(Item).init(&buf);
        \\    set(&list);
        \\    return @intCast(buf[1].value);
        \\}
        \\fn set(list: *List(
    ;
    const end = ")) void { list.items[1].value = 51; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "Item" ++ end },
        .{ .path = "lib.zig", .bytes =
        \\pub const Item = struct { value: u32, name: ?[]const u8 };
        \\const Mode = enum { special };
        \\pub fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        items: Slice,
        \\        pub fn get(_: *@This(), item: T) u32 { return item.value; }
        \\        pub fn init(buffer: Slice) @This() { return .{ .items = buffer }; }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 51);
    files[0].bytes = root ++ "lib.Item" ++ end;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));

    const holder =
        \\const lib = @import("lib.zig");
        \\const Item = struct { value: u32, name: ?[]const u8 };
        \\fn List(comptime T: type) type { return lib.Make(T, null); }
        \\fn read(h: Holder) u8 { return h.guard; }
        \\export fn start() u8 {
        \\    var buf: [2]Item = undefined;
        \\    var list = List(Item).init(&buf);
        \\    return read(.{ .list = &list, .guard = 42 });
        \\}
        \\const Holder = struct { guard: u8, list: *List(
    ;
    files[0].bytes = holder ++ "Item) };";
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = holder ++ "lib.Item) };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));

    const field =
        \\const lib = @import("lib.zig");
        \\const Item = struct { value: u32, name: ?[]const u8 };
        \\fn List(comptime T: type) type { return lib.Make(T, null); }
        \\const Container = struct { list: List(Item) };
        \\export fn start() u32 {
        \\    var c: Container = undefined;
        \\    return read(&c);
        \\}
        \\fn read(c: *Container) u32 { return c.list.get(
    ;
    const item = "{ .value = 57, .name = null }); }";
    files[0].bytes = field ++ "." ++ item;
    try tests.checkFiles(&s, &files, "start", 57);
    files[0].bytes = field ++ "lib.Item" ++ item;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "factory slice parameters preserve element stride and access per specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const factory =
        \\fn View(comptime T: type) type {
        \\    return struct {
        \\        fn second(xs: []const T) T { return xs[1]; }
        \\        fn put(xs: []
    ;
    const body =
        \\T) void { xs[1] = 0x81234567; }
        \\    };
        \\}
        \\const Bytes = View(u8);
        \\const Words = View(u32);
        \\export fn main() u8 {
        \\    var a = [_]u32{ 11, 22, 33 };
        \\    Words.put(&a);
        \\    if (a[0] != 11 or a[2] != 33) return 1;
        \\    if (Bytes.second(&[_]u8{ 7, 13 }) != 13) return 2;
        \\    if (Words.second(&a) != 0x81234567) return 3;
        \\    return 0;
        \\}
    ;
    try tests.checkSource(&s, factory ++ body, "main", 0);
    try testing.expectError(error.UnsupportedBody, s.begin(factory ++ "const " ++ body, "main"));
}

test "a second by-value Self parameter keeps the receiver's factory identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Sample(comptime n: u8) type {
        \\    return struct {
        \\        const Self = @This();
        \\        f: u64,
        \\        e: i32,
        \\        fn init(x: u64) Self { return .{ .f = x, .e = n }; }
        \\        fn eql(self: Self, other: Self) bool { return self.f == other.f and self.e == other.e; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const x = Sample(1).init(9);
        \\    if (!x.eql(Other.init(9))) return 1;
        \\    if (x.eql(Other.init(8))) return 2;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, source ++ "const Other = Sample(1);", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "const Other = Sample(2);", "start"));
}

test "factory width aliases agree in Self fields, signatures and method bodies across edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix =
        \\fn Make(comptime Word: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        value: I,
        \\        fn width(x: I) I { return x + @bitSizeOf(I); }
        \\        fn init() Self { return .{ .value = width(1) }; }
        \\        fn read() u8 { const state = Self.init(); return @intCast(state.value); }
        \\        const I = if (@bitSizeOf(Word)
    ;
    const suffix =
        \\ 16) u32 else Word;
        \\    };
        \\}
        \\const A = Make(u8);
        \\const B = Make(u16);
        \\export fn start() u8 { return A.read() + B.read(); }
    ;
    try tests.checkSource(&s, prefix ++ " <" ++ suffix, "start", 50);
    try tests.checkSource(&s, prefix ++ " <=" ++ suffix, "start", 66);
}

test "a qualified factory supplies the type for a local constructor" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    var n: lib.Box(u8) = .init(seed);
        \\    n.raw += 1;
        \\    return n.raw;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "const seed = 41;" },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Box(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn init(value: T) Self { return .{ .raw = value }; }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ "const seed = 256;";
    try testing.expectError(error.ArgumentOutOfRange, s.beginFiles(&files, "start"));
    files[0].bytes = root ++ "const seed = 10;";
    try tests.checkFiles(&s, &files, "start", 11);
}

test "named comptime enum tags distinguish forwarded factory instances across edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const body =
        \\fn Make(comptime mode: Mode, comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        path: []const T,
        \\        fn init(path: []const T) Self { return .{ .path = path }; }
        \\        fn read(self: *Self) u8 { return self.path[@intFromEnum(mode)]; }
        \\    };
        \\}
        \\fn forward(comptime mode: Mode, path: []const u8) u8 {
        \\    var it: Make(mode, u8) = .init(path);
        \\    return it.read();
        \\}
        \\export fn start() u8 { return forward(.a, "az") + forward(Mode.b, "bc"); }
    ;
    try tests.checkSource(&s, body ++ "const Mode = enum(u8) { a, b };", "start", 'a' + 'c');
    try testing.expectEqual(7, s.committed.?.units.count());
    try tests.checkSource(&s, body ++ "const Mode = enum(u8) { b, a };", "start", 'z' + 'b');
    try testing.expectError(error.MissingMember, s.compile(body ++ "const Mode = enum(u8) { b, other };", "start"));
    const prefix = "const Mode = enum { a, b }; fn pick(comptime m: Mode) u8 { return @intFromEnum(m); } ";
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "const Other = enum { a, b }; export fn start() u8 { return pick(Other.a); }", "start"));
    try testing.expectError(error.RuntimeArgument, s.compile(prefix ++ "fn run(m: Mode) u8 { return pick(m); } export fn start() u8 { return run(.a); }", "start"));
}

test "named comptime enum selects a borrowed optional byte slice" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const source =
        \\const Mode = enum { take, skip };
        \\fn select(comptime m: Mode, path: []const u8) ?[]const u8 {
        \\    if (m == .skip) return null;
        \\    return path[1..];
        \\}
        \\export fn start() u8 {
        \\    if (select(.skip, "xy")) |_| return 1;
        \\    if (select(.take, "abc")) |p| return p[0];
        \\    return 2;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 'b');
}

test "noinline calls keep separate bodies across edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "7", "8" }, 0..) |expected, revision| {
        _ = try s.requestTests("root.zig", &.{});
        try testing.expectEqual(null, try s.supply(
            \\test { try run(); }
            \\noinline fn run() !void { try check(u8, 7); }
            \\noinline fn check(comptime T: type, comptime x: T) !void {
            \\    if (x !=
        ++ " " ++ expected ++ ") return error.Unexpected; }"));
        try s.generate();
        const image = try s.finish();
        defer gpa.free(image);
        try testing.expectEqual(3, s.committed.?.units.count());
        try testing.expectEqual(2 * revision, s.committed.?.reused);
        if (tests.native) try tests.executeOutput(image, .{ .exited = revision }, &.{revision});
    }
}

test "noinline error comparisons use the specialization's exits across calls and edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const calls =
        \\export fn start() u8 {
        \\    if (check(@as(u8, 0)) == error.First) return 1;
        \\    if (check(@as(u16, 1)) != error.Second) return 2;
        \\    if (check(@as(u8, 1)) == error.Second) return 3;
        \\    if (error.First != check(@as(u8, 1))) return 4;
        \\    return 0;
        \\}
        \\noinline fn check(x: anytype) !void {
        \\    if (@TypeOf(x) == u16) return error.Second;
        \\    if (x != 0) return error.
    ;
    inline for (.{ "First", "Second" }, .{ 0, 3 }) |name, expected| {
        try tests.checkSource(&s, calls ++ name ++ "; }", "start", expected);
        try testing.expectEqual(3, s.committed.?.units.count());
    }
    try testing.expectError(error.UnsupportedSignature, s.begin(
        \\noinline fn check(x: u8) !void {
        \\    if (x == 0) return error.First;
        \\    return error.Second;
        \\}
        \\export fn start() u8 { return @intFromBool(check(0) == error.First); }
    , "start"));
}

test "noinline preserves noalias checks and runtime arguments" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\noinline fn read(noalias p: *const u8) u8 { return p.*; }
        \\noinline fn get(comptime T: type, noalias p: *const T) T { return read(p); }
        \\export fn start() u8 { const x: u8 = 42; return get(u8, &x); }
    , "start", 42);
    try testing.expectError(error.UnsupportedSignature, s.begin(
        \\noinline fn id(noalias x: u8) u8 { return x; }
        \\export fn start() u8 { return id(7); }
    , "start"));
}

test "always_inline cannot expand a noinline function" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.UnsupportedSignature, s.begin(
        \\noinline fn id(x: anytype) @TypeOf(x) { return x; }
        \\export fn start() u8 { return @call(.always_inline, id, .{@as(u8, 7)}); }
    , "start"));
}

test "comptime byte slice identity includes the interval, not just the selected bytes" {
    const prefix =
        \\fn address(comptime data: []const u8) *const []const u8 {
        \\    return &struct { const held: []const u8 = data; }.held;
        \\}
        \\export fn start() u8 {
        \\    const word = "abab";
        \\    return if (address(word[0..2]) == address(word[
    ;
    const suffix = "])) 31 else 43; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, prefix ++ "0..2" ++ suffix, "start", 31);
    try tests.checkSource(&s, prefix ++ "2..4" ++ suffix, "start", 43);
    try tests.checkSource(&s, prefix ++ "0..1" ++ suffix, "start", 43);
}

test "captured slices retain the array declaration and nominal child across edits" {
    const pool =
        \\export fn start() u8 {
        \\    const Pool = struct {
        \\        const Item = struct { n: u16 };
        \\        const Other = struct { n: u16 };
        \\        const red: [3]Item = undefined;
        \\        const blue: [3]Item = undefined;
        \\        const wrong: [3]Other = undefined;
        \\        fn Handle(items: []const Item) type {
        \\            return struct { const base: [*]const
    ;
    const bind = " = items.ptr; }; } }; const H = Pool.Handle(&Pool.";
    const compare = "); return if (H.base == &Pool.red) 17 else 29; }";
    const valid = pool ++ " Item" ++ bind;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, valid ++ "red" ++ compare, "start", 17);
    try tests.checkSource(&s, valid ++ "blue" ++ compare, "start", 29);
    try testing.expectError(error.TypeMismatch, s.begin(valid ++ "wrong" ++ compare, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(pool ++ " Other" ++ bind ++ "red" ++ compare, "start"));
    try tests.checkSource(&s, valid ++ "red); return if (H == Pool.Handle(&Pool.blue)) 17 else 29; }", "start", 29);
}

test "a slice of constant records outlives its initializer frame" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { x: u8, y: u16 };
        \\fn rows() []const R { return &[_]R{ R{ .x = 8, .y = 257 }, R{ .x = 42, .y = 513 } }; }
        \\export fn start() u8 {
        \\    const items = rows();
        \\    return if (items[0].y == 257 and items[1].y == 513) items[1].x else 0;
        \\}
    , "start", 42);
}

test "anytype record slices borrow the elements and reflect the declared view" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Cell = extern struct { n: u32, extra: u16 };
        \\fn bump(items: anytype) void { items[1].n += 3; }
        \\fn read(items: anytype) usize {
        \\    const info = @typeInfo(@TypeOf(items)).pointer;
        \\    if (info.size != .slice) return 0;
        \\    if (!info.attrs.@"const") return 1;
        \\    return items[1].n + items.len + @alignOf(info.child);
        \\}
        \\export fn start() usize {
        \\    var cells: [3]Cell = undefined;
        \\    const slice: []Cell = &cells;
        \\    slice[1].n = 36;
        \\    const view: []const Cell = slice;
    ;
    try tests.checkSource(&s, source ++ "bump(slice); return read(view); }", "start", 46);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "bump(view); return read(view); }", "start"));
}

test "type-of aggregate slice parameters share a type but not storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const U = union(enum) { a: u8, b: u32 };
        \\const Other = union(enum) { a: u8, b: u32 };
        \\fn same(a: anytype, b: @TypeOf(a)) bool { return a.ptr == b.ptr and a.len == b.len; }
        \\export fn start() u8 {
        \\    var a: [2]U = undefined;
        \\    const x: []U = &a;
    ;
    const tail = "return if (same(x, x) and !same(x, y) and !same(x, x[0..1])) 42 else 1; }";
    try tests.checkSource(&s, source ++ "var b: [2]U = undefined; const y: []U = &b;" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "const y: []const U = x;" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "var b: [2]Other = undefined; const y: []Other = &b;" ++ tail, "start"));
}

test "type-of aggregate slice parameters retain the second argument's lifetime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Cell = struct { n: u32 };
        \\fn second(a: anytype, b: @TypeOf(a)) @TypeOf(a) { return b; }
        \\export fn start() usize { var a: [2]Cell = undefined; return view(&a).len; }
        \\fn view(a: []const Cell) []const Cell {
    ;
    try tests.checkSource(&s, source ++ "return second(a, a); }", "start", 2);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++
        \\    var tmp: [2]Cell = undefined;
        \\    const b: []const Cell = &tmp;
        \\    return second(a, b);
        \\}
    , "start"));
}

test "anytype incoming record slices preserve borrowed byte fields and child layout" {
    const source =
        \\const Location = struct { file: []const u8 };
        \\const Symbol = struct { name: ?[]const u8, location: ?Location };
        \\fn measure(items: anytype) usize {
        \\    const info = @typeInfo(@TypeOf(items)).pointer;
        \\    const T = info.child;
        \\    const bytes: []u8 = @ptrCast(items);
        \\    @memset(bytes, undefined);
        \\    if (bytes.len != items.len * @sizeOf(T)) return 0;
        \\    return bytes.len + @alignOf(info.child);
        \\}
        \\fn lend(items: []Symbol) usize { return measure(items); }
        \\export fn start() usize {
        \\    var a: [2]Symbol = undefined;
        \\    const items: []Symbol = &a;
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const Location = struct { file: []const u8 };
    const Symbol = struct { name: ?[]const u8, location: ?Location };
    try tests.checkSource(&s, source ++ "return lend(items); }", "start", @sizeOf([2]Symbol) + @alignOf(Symbol));
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ "return measure(items); }", "start"));
}

test "aligned many pointers can back records with const pointers and union arrays" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Cie = struct { id: usize };
        \\const Rule = union(enum) { none, offset: i64, expression: []const u8 };
        \\const Entry = struct { pc: usize, cie: *const Cie, rule: Rule, regs: [3]u16, rules: [3]Rule };
        \\fn entries(bytes: [*]
    ;
    const tail =
        \\u8, n: usize) []Entry {
        \\    const ptr: [*]Entry = @ptrCast(bytes);
        \\    return ptr[0..n];
        \\}
        \\export fn start() usize {
        \\    var buf: [512]u8 align(8) = undefined;
        \\    return entries(&buf, 2).len;
        \\}
    ;
    try tests.checkSource(&s, head ++ "align(8) " ++ tail, "start", 2);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "align(8) const " ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ tail, "start"));
}

test "many pointer casts keep the stride of a record with a pointer and optional scalar" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Dep = struct { n: usize };
        \\const Row = struct { value: *Dep, flag: ?u8 };
        \\fn entries(bytes: [*]
    ;
    const tail =
        \\u8, n: usize) []Row {
        \\    const ptr: [*]Row = @ptrCast(bytes);
        \\    return ptr[0..n];
        \\}
        \\export fn start() usize {
        \\    var buf: [64]u8 align(8) = undefined;
        \\    const rows = entries(&buf, 2);
        \\    return @intFromPtr(rows.ptr + 1) - @intFromPtr(rows.ptr);
        \\}
    ;
    try tests.checkSource(&s, head ++ "align(8) " ++ tail, "start", 16);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "align(8) const " ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ tail, "start"));
}

test "incoming record slices keep inline bytes and optional error storage across byte views" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const File = struct { path: []const u8, size: u64, digest: [width]u8 };
        \\const Info = struct { bytes: []const u8 };
        \\const Module = struct { offset: usize, name: []const u8, info: ?(error{Bad}!Info) };
        \\fn lend(files: []const File, dst: []Module, src: []Module) usize {
        \\    return measure(files) + copy(dst, src);
        \\}
        \\export fn start() usize {
        \\    var f: [2]File = undefined;
        \\    var a: [2]Module = undefined;
        \\    var b: [2]Module = undefined;
        \\    f[1].size = 13;
        \\    b[1].offset = 29;
        \\    return lend(&f, &a, &b);
        \\}
        \\fn measure(items: anytype) usize {
        \\    const view: []const u8 = @ptrCast(items);
        \\    if (!@typeInfo(@TypeOf(items)).pointer.attrs.@"const") return 0;
    ;
    const copy =
        \\fn copy(dst: anytype, src: anytype) usize {
        \\    const bytes: []u8 = @ptrCast(dst);
        \\    const out: []Module = @ptrCast(@alignCast(bytes));
        \\    @memcpy(out, src);
    ;
    const source = "const width = 16;" ++ body;
    const read = "return view.len + items[1].size; }" ++ copy;
    const valid = source ++ read;
    const result = "return out[1].offset + bytes.len; }";
    const File = struct { path: []const u8, size: u64, digest: [16]u8 };
    const Info = struct { bytes: []const u8 };
    const Module = struct { offset: usize, name: []const u8, info: ?(error{Bad}!Info) };
    try tests.checkSource(&s, valid ++ result, "start", 42 + @sizeOf([2]File) + @sizeOf([2]Module));
    const Larger = struct { path: []const u8, size: u64, digest: [24]u8 };
    try tests.checkSource(&s, "const width = 24;" ++ body ++ read ++ result, "start", 42 + @sizeOf([2]Larger) + @sizeOf([2]Module));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "items[1].size = 0; return view.len; }" ++ copy ++ result, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(valid ++
        \\    const alias = out;
        \\    var local = [_]u8{42};
        \\    alias[0].name = &local;
    ++ result, "start"));
}

test "an anytype borrow can discard records with mutable children but cannot manufacture them from bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Item = struct { children: []u8, id: usize, padding: [width]u8 };
        \\export fn start() usize {
        \\    var a: [2]Item = undefined;
        \\    a[1].id = 13;
        \\    const items: []Item = &a;
    ;
    const lend = "return lend(items); } fn lend(items: []Item) usize { return discard(items); }";
    const discard =
        \\fn discard(items: anytype) usize {
        \\    const id = items[1].id;
        \\    const bytes: []u8 = @ptrCast(items);
    ;
    const result = "@memset(bytes, undefined); return bytes.len + id; }";
    const source = "const width = 1;" ++ body;
    const Item = struct { children: []u8, id: usize, padding: [1]u8 };
    const Larger = struct { children: []u8, id: usize, padding: [17]u8 };
    try tests.checkSource(&s, source ++ lend ++ discard ++ result, "start", 13 + @sizeOf([2]Item));
    try tests.checkSource(&s, "const width = 17;" ++ body ++ lend ++ discard ++ result, "start", 13 + @sizeOf([2]Larger));
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ "return discard(items); }" ++ discard ++ result, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "return lend(items); } fn lend(items: []const Item) usize { return discard(items); }" ++ discard ++ result, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ lend ++ discard ++
        \\    const forged: []Item = @ptrCast(@alignCast(bytes));
        \\    return forged.len + id;
        \\}
    , "start"));
}

test "a generic incoming record slice cannot retain a second argument's local bytes" {
    const source =
        \\const Item = struct { bytes: []const u8 };
        \\export fn start() usize {
        \\    var items = [_]Item{.{ .bytes = "x" }};
        \\    return lend(&items);
        \\}
        \\fn lend(items: []Item) usize {
        \\    var a = [_]u8{ 9, 8 };
        \\    return use(items, &a);
        \\}
        \\fn use(items: anytype, bytes: []const u8) usize {
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source ++ "return items[0].bytes.len + bytes.len; }", "start", 3);
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ "items[0].bytes = bytes; return items[0].bytes.len; }", "start"));
}

test "computed record slice result keeps alignment, constness and the caller's borrow" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const helper =
        \\const Cell = extern struct { n: u32, extra: u16 };
        \\fn View(comptime P: type) type {
        \\    const info = @typeInfo(P).pointer;
        \\    return @Pointer(.slice, info.attrs, info.child, null);
        \\}
        \\fn view(items: anytype) View(@TypeOf(items)) {
        \\    if (@typeInfo(@TypeOf(items)).pointer.sentinel_ptr == null) return items;
        \\    return items.ptr[0 .. items.len + 1];
        \\}
    ;
    const caller = helper ++
        \\export fn start() usize {
        \\    var cells: [3]Cell align(8) = undefined;
        \\    const slice: []align(8) Cell = &cells;
        \\    const ro: []align(8) const Cell = slice;
        \\    const dst = view(slice);
        \\    dst[1].n = 39;
        \\    const src = view(ro);
        \\    const info = @typeInfo(@TypeOf(src)).pointer;
        \\    if (info.attrs.@"align" != 8) return 1;
    ;
    try tests.checkSource(&s, caller ++ "return src[1].n + src.len; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(caller ++ "src[1].n += 1; return src.len; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(helper ++
        \\fn escape() *u32 {
        \\    var cells: [3]Cell = undefined;
        \\    const slice: []Cell = &cells;
        \\    const v = view(slice);
        \\    return &v[0].n;
        \\}
        \\export fn start() usize { return escape().*; }
    , "start"));
}

test "anytype slice results preserve mutability and stride on replay" {
    const caller =
        \\fn pass(xs: anytype) @TypeOf(xs) { return part(xs); }
        \\inline fn id(xs: anytype) @TypeOf(xs) { return xs; }
        \\export fn start() usize {
        \\    var a = [_]u16{ 5, 300, 701 };
        \\    const b = [_]u8{ 7, 17, 39 };
        \\    const dst: []u16 = &a;
        \\    const src: []const u16 = dst;
        \\    const small: []const u8 = &b;
        \\    const view = id(pass(dst));
        \\    view[0] = 42;
        \\    return a[0] + pass(src)[1] + pass(small)[0] + view.len;
        \\}
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, caller ++ "\nfn part(xs: anytype) @TypeOf(xs) { return xs; }", "start", 352);
    try tests.checkSource(&s, caller ++ "\nfn part(xs: anytype) @TypeOf(xs) { return xs[1..]; }", "start", 725);
    try testing.expectEqual(3, s.committed.?.reused);
}

test "peer comptime integer pointers retain both pointees through a typed call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn diff(comptime T: type, a: T, b: T) u8 { return a.* - b.*; }
        \\inline fn forward(a: anytype, b: anytype) u8 { return diff(@TypeOf(a, b), a, b); }
        \\export fn start() u8 { return comptime forward(&49, &7); }
    , "start", 42);
}

test "a peer function type preserves distinct declarations in a typed call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn first() void {}
        \\fn second() void {}
        \\fn same(comptime T: type, a: T, b: T) bool { return a == b; }
        \\inline fn check(a: anytype, b: anytype) bool { return same(@TypeOf(a, b), a, b); }
    ;
    try tests.checkSource(&s, source ++
        \\export fn start() u8 { return @intFromBool(check(first, first) and !check(first, second)); }
    , "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin(source ++
        \\fn other(_: u8) void {}
        \\export fn start() u8 { return @intFromBool(same(@TypeOf(first), first, other)); }
    , "start"));
}

test "a peer array pointer binds both parameters of a typed generic call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pair(comptime T: type, a: T, b: T) u8 {
        \\    if (@TypeOf(a) != *const [2:0]u8) return 0;
        \\    return a[0] + b[1];
        \\}
        \\inline fn forward(a: anytype, b: anytype) u8 { return pair(@TypeOf(a, b), a, b); }
        \\export fn start() u8 { return forward("AB", "CD"); }
    , "start", 133);
}

test "anytype forwards a record array parameter by address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u32 };
        \\fn read(p: anytype) u32 {
        \\    if (@TypeOf(p) != *const [2]Item) return 0;
        \\    return p[1].n;
        \\}
        \\fn forward(v: anytype) u32 { return read(&v); }
        \\export fn start() u32 { return forward([_]Item{ .{ .n = 13 }, .{ .n = 42 } }); }
    , "start", 42);
}

test "anytype preserves the declaration and loans of a tagged union array through reflection" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types: Session.Source = .{ .path = "types.zig", .bytes =
        \\pub const Value = union(enum) { number: u8, text: []const u8 };
        \\pub const Other = union(enum) { number: u8, text: []const u8 };
    };
    const head =
        \\const Value = @import("types.zig").Value;
        \\const Other = @import("types.zig").Other;
        \\fn read(v: anytype) u8 {
        \\    const info = @typeInfo(@TypeOf(v)).array;
        \\    if (info.child != Value or info.child == Other or info.len != 2) return 1;
        \\    return ptr(&v);
        \\}
        \\fn ptr(p: anytype) u8 {
        \\    const Slice = []const Elem(@typeInfo(@TypeOf(p)).pointer.child);
        \\    return consume(@as(Slice, p));
        \\}
        \\fn consume(p: anytype) u8 {
        \\    if (@typeInfo(@TypeOf(p)).pointer.child != Value) return 2;
        \\    return p[1].number + p[0].text[0];
        \\}
    ;
    const init =
        \\    var buf = [_]u8{17};
        \\    const a = [_]Value{ .{ .text = &buf }, .{ .number = 22 } };
        \\    buf[0] = 20;
    ;
    const root = head ++ "export fn start() u8 {" ++ init ++ "return read(a); }";
    const good = root ++ "fn Elem(comptime T: type) type { switch (@typeInfo(T)) { .array => |a| return a.child, else => unreachable } }";
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = good }, types }, "start", 42);
    const wrong = root ++ "fn Elem(comptime T: type) type { switch (@typeInfo(T)) { .array => return Other, else => unreachable } }";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ .{ .path = "root.zig", .bytes = wrong }, types }, "start"));
    const escape =
        \\const Value = @import("types.zig").Value;
        \\fn leak(v: anytype) []const u8 { return v[0].text; }
        \\fn escape() []const u8 {
    ++ init ++
        \\    return leak(a);
        \\}
        \\export fn start() u8 { return escape()[0]; }
    ;
    try testing.expectError(error.UnsupportedBody, s.compileFiles(&.{ .{ .path = "root.zig", .bytes = escape }, types }, "start"));
}

test "a reflected record array element forms a slice type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u32 };
        \\fn Elem(comptime T: type) type {
        \\    switch (@typeInfo(T)) { .array => |a| return a.child, else => unreachable }
        \\}
        \\fn read(p: anytype) u32 {
        \\    const Slice = []const Elem(@typeInfo(@TypeOf(p)).pointer.child);
        \\    return @as(Slice, p)[1].n;
        \\}
        \\export fn start() u32 { return read(&[_]Item{ .{ .n = 13 }, .{ .n = 42 } }); }
    , "start", 42);
}

test "anytype specializes array pointers by type, not by address or bytes" {
    const body =
        \\fn pick(x: anytype) usize { return x.len + x[0]; }
        \\export fn start() usize {
        \\    var a = [_]u8{ 5, 2 };
        \\    const p: *const [2]u8 = &a;
        \\    return pick("AB") + pick("CD") + pick("E") + pick(&a) + pick(p) + pick(a);
        \\}
    ;
    // Two string extents, mutable and const pointers without a sentinel, and a value.
    try checkRevisions(&.{
        .{ body, 67 + 69 + 70 + 3 * 7, 6, 0 },
        .{ "const pad = 1;\n" ++ body, 227, 6, 6 },
    });
}

test "anytype keeps the sentinel at the logical end across edits" {
    const body =
        \\fn end(p: anytype) u8 { return p[p.len]; }
        \\export fn start() u8 { return end(&a) + end(&[_:7]u8{33}) + end("e") + end(""); }
    ;
    try checkRevisions(&.{
        .{ "const a = [_:3]u8{22};" ++ body, 10, 5, 0 },
        .{ "const a = [_:3]u8{44};" ++ body, 10, 5, 5 },
        .{ "const a = [_:7]u8{44};" ++ body, 14, 4, 3 },
    });
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.IndexOutOfBounds, s.compile("const a = [_]u8{22};" ++ body, "start"));
}

test "dependent slice parameters check both endpoints and retain their type across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn ends(comptime T: type, comptime sentinel: T, expected: [:sentinel]const T, actual: [:sentinel]const T) T {
        \\    return expected[expected.len] + actual[actual.len];
        \\}
        \\export fn start() u16 { return
    ;
    const original = prefix ++ " ends(u16, 999, &.{1, 2}, &[_:999]u16{}); }";
    try tests.checkSource(&s, original, "start", 1998);
    try tests.checkSource(&s, prefix ++ " ends(u16, 7, &.{}, &[_:7]u16{4}); }", "start", 14);
    try tests.checkSource(&s, prefix ++ " ends(u8, 7, &.{}, &[_:7]u8{4}); }", "start", 14);
    try tests.checkSource(&s, prefix ++ " ends(u8, 0, \"abc\", \"\"); }", "start", 0);
    inline for (.{
        " ends(u16, 7, &[_:8]u16{}, &.{}); }",
        " ends(u16, 7, &.{}, &[_:8]u16{1}); }",
        " ends(u16, 7, &.{}, &[_:7]i16{1}); }",
        " ends(u16, 7, &.{}, &[_]u16{}); }",
    }) |call| try testing.expectError(error.TypeMismatch, s.compile(prefix ++ call, "start"));
    try tests.checkSource(&s, original, "start", 1998);
}

test "editing only the sentinel binding retypes the caller's anonymous array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "fn read(comptime T: type, comptime a: T, comptime b: T, xs: [:";
    const suffix =
        \\]const T) T { return xs[xs.len] + a + b; }
        \\export fn start() u16 { return read(u16, 3, 999, &.{8}); }
    ;
    try tests.checkSource(&s, prefix ++ "a" ++ suffix, "start", 1005);
    try tests.checkSource(&s, prefix ++ "b" ++ suffix, "start", 2001);
}

test "local record type arguments lay out float slices, inline record slices and sibling unions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(comptime T: type) usize {
        \\    var n: usize = 0;
        \\    inline for (@typeInfo(T).@"struct".field_types) |F| {
        \\        switch (@typeInfo(F)) {
        \\            .pointer => |p| n += @sizeOf(p.child),
        \\            else => n += @sizeOf(F),
        \\        }
        \\    }
        \\    return n;
        \\}
        \\export fn start() usize {
        \\    const R = struct {
        \\        samples: []f64,
        \\        rows: []const struct { label: []const u8 },
        \\        choice: Choice,
        \\        const Choice = union(enum) { n: u8, real: f64, text: []const u8 };
        \\    };
        \\    return size(R);
        \\}
    , "start", 48);
}

test "a factory captures reflected anonymous slice elements across files" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\export fn start() usize {
        \\    const R = struct { a: []struct { x: u8 }, b: []const struct { y: u64 } };
        \\    return @import("inspect.zig").size(R);
        \\}
    ;
    const inspect =
        \\fn Box(comptime T: type) type {
        \\    return struct { fn width() usize { return @sizeOf(T); } };
        \\}
        \\pub fn size(comptime R: type) usize {
        \\    var n: usize = 0;
        \\    inline for (@typeInfo(R).@"struct".field_types) |F| {
        \\        const B = Box(@typeInfo(F).pointer.child);
        \\        n += B.width();
        \\    }
        \\    return n;
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "inspect.zig", .bytes = inspect },
    }, "start", 9);
}

test "local record type arguments retain integer slice sentinels" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn read(comptime T: type) i32 {
        \\    var v: T = undefined;
        \\    inline for (@typeInfo(T).@"struct".field_types) |F| {
        \\        const data: F = &[_:99]i32{ 1, 2 };
        \\        v.data = data;
        \\    }
        \\    return v.data[v.data.len];
        \\}
        \\export fn start() i32 {
        \\    const R = struct { data:
    ;
    const tail = "const i32 }; return read(R); }";
    try tests.checkSource(&s, head ++ "[:99]" ++ tail, "start", 99);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "[:98]" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "[]" ++ tail, "start", error.OutOfBounds);
}

test "factory sentinel slices keep the bound across a method call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn F(comptime T: type) type {
        \\    return struct {
        \\        fn view(comptime end: T, xs: [:end]T) [:end]T { return xs; }
        \\    };
        \\}
        \\export fn start() u16 {
    ;
    const tail = "{3, 42}; const xs = F(u16).view(999, &a); return xs[";
    const valid = head ++ "var a = [_:999]u16" ++ tail;
    try tests.checkSource(&s, valid ++ "xs.len]; }", "start", 999);
    try tests.checkSource(&s, valid ++ "xs.len + 1]; }", "start", error.OutOfBounds);
    inline for (.{
        "var a = [_:998]u16",
        "var a = [_]u16",
        "var a = [_:999]i16",
        "const a = [_:999]u16",
        "var a align(1) = [_:999]u16",
    }) |decl| try testing.expectError(error.TypeMismatch, s.compile(head ++ decl ++ tail ++ "0]; }", "start"));
}

test "dependent sentinel admits len but traps at len plus one" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn at(comptime T: type, comptime end: T, xs: [:end]const T, i: usize) T { return xs[i]; }
        \\export fn start() u8 { return at(u8, 42, &.{5},
    ;
    try tests.checkSource(&s, source ++ "1); }", "start", 42);
    try tests.checkSource(&s, source ++ "2); }", "start", error.OutOfBounds);
}

test "anytype writes through aliased array pointers on every call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "", "inline " }) |prefix| {
        const bump = prefix ++ "fn bump(x: anytype, y: anytype) u16 { x[1] += 3; return y[1]; }";
        try tests.checkSource(&s, bump ++
            \\export fn start() u16 {
            \\    var a = [_]u16{ 1, 300 };
            \\    const p: *[2]u16 = &a;
            \\    const first = bump(&a, p);
            \\    const second = bump(p, p);
            \\    return first + second + a[1];
            \\}
        , "start", 303 + 306 + 306);
        try testing.expectError(error.UnsupportedBody, s.compile(bump ++ "export fn start() u16 { return bump(\"ab\", \"cd\"); }", "start"));
    }
}

test "inline tuples keep the external record pointer through forwarding" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = struct { bytes: []const u8, n: u8 };
        \\const Other = struct { bytes: []const u8, n: u8 };
        \\fn read(args: anytype) u8 {
        \\    if (@TypeOf(args[0]) != *State or @TypeOf(args[0]) == *Other) return 0;
        \\    return args[0].bytes[1] + args[0].n;
        \\}
        \\fn forward(args: anytype) u8 { return read(args); }
        \\fn run(userdata: ?*anyopaque) u8 {
        \\    const t: *State = @ptrCast(@alignCast(userdata));
        \\    const args = .{t};
        \\    t.n = 9;
        \\    return forward(args);
        \\}
        \\export fn start() u8 {
        \\    var state: State = .{ .bytes = "a!", .n = 1 };
        \\    return run(&state);
        \\}
    , "start", 42);
}

test "a forwarded record with an imported enum keeps its generic identity across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Kind = @import("kind.zig").Kind;
        \\const Other = struct { bytes: []const u8, kind: Kind };
        \\const View = struct {
        \\    bytes: []const u8, kind: Kind,
        \\    fn size(self:
    ;
    const tail =
        \\    ) usize { return self.bytes.len + @backingInt(self.kind); }
        \\};
        \\fn read(v: anytype) usize { return v.size(); }
        \\fn forward(args: anytype) usize { return read(args[0]); }
        \\fn run(v: View) usize { return forward(.{v}); }
        \\export fn start() usize { return run(.{ .bytes = "abc", .kind = .item }); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ " View" ++ tail },
        .{ .path = "kind.zig", .bytes = "pub const Kind = enum(u8) { item = 39, _ };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Kind = enum(u16) { item = 513, _ };";
    try tests.checkFiles(&s, &files, "start", 516);
    files[0].bytes = head ++ " Other" ++ tail;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "generic tuples pass a plain record alongside a runtime index" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn read(args: anytype) u8 { return args[0] + args[1].n; }
        \\fn run(index: u8, item: Item) u8 { return read(.{ index, item }); }
        \\export fn start() u8 { return run(7, .{ .n = 35 }); }
    , "start", 42);
}

test "an immediate tuple lends a nested slice only while its consumer does not retain it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const View = struct { words: []usize };
        \\const Wrap = struct { view: View };
        \\const Owner = struct {
        \\    data: [2]usize,
        \\    fn view(self: *Owner) View { return .{ .words = self.data[0..] }; }
        \\};
        \\var tmp: usize = 0;
        \\noinline fn publish(p: *usize) void { tmp = @intFromPtr(p); }
        \\var saved: usize = 0;
        \\fn take(args: anytype) void { consume(args[0].view.words); }
        \\export fn start() usize {
        \\    var x = Owner{ .data = .{ 11, 42 } };
        \\    var scratch: usize = 9;
        \\    publish(&scratch);
        \\    defer tmp = 0;
        \\
    ;
    const call = "    take(.{Wrap{ .view = x.view() }});";
    const tail =
        \\    return saved;
        \\}
        \\noinline fn consume(words: []usize) void { saved =
    ;
    const read = tail ++ " words[1]; }";
    try tests.checkSource(&s, head ++ call ++ read, "start", 42);
    const leak = head ++ call ++ tail ++ " @intFromPtr(words.ptr); }";
    try testing.expectError(error.UnsupportedBody, s.begin(leak, "start"));
    try testing.expectEqual(16, s.diagnostic.?.location.line);
    var fresh = Session.init(testing.allocator);
    defer fresh.deinit();
    try testing.expectError(error.UnsupportedBody, fresh.begin(leak, "start"));
    try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
    try tests.checkSource(&s, head ++ call ++ read, "start", 42);
    const stored = "const args = .{Wrap{ .view = x.view() }}; take(args);";
    try testing.expectError(error.UnsupportedExpression, s.begin(head ++ stored ++ read, "start"));
}

test "inline tuples snapshot slice records without exporting their storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const view = "const View = struct { bytes: []const u8, n: u8 };";
    try tests.checkSource(&s, view ++
        \\fn read(args: anytype) u8 { return args[0].bytes[1] + args[0].n; }
        \\fn forward(args: anytype) u8 { return read(args); }
        \\fn run(v: View) u8 {
        \\    var copy = v;
        \\    const args = .{copy};
        \\    copy.n = 20;
        \\    return forward(args);
        \\}
        \\export fn start() u8 { return run(.{ .bytes = "a!", .n = 9 }); }
    , "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(view ++
        \\fn leak(v: View) *const u8 { const args = .{v}; return &args[0].n; }
        \\export fn start() u8 { return leak(.{ .bytes = "a!", .n = 9 }).*; }
    , "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(view ++
        \\fn read(args: anytype) []const u8 { return args[0].bytes[1..]; }
        \\fn forward(v: View) []const u8 { return read(.{v}); }
        \\fn leak() []const u8 {
        \\    var buf = [_]u8{ 1, 2 };
        \\    _ = &buf;
        \\    return forward(.{ .bytes = &buf, .n = 9 });
        \\}
        \\export fn start() usize { return leak().len; }
    , "start"));
}

test "inline tuples reject pointers projected from local records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.UnsupportedExpression, s.begin(
        \\const State = struct { n: u8 };
        \\fn read(args: anytype) u8 { return args[0].n; }
        \\export fn start() u8 {
        \\    var state: State = .{ .n = 42 };
        \\    const raw: *anyopaque = &state;
        \\    const t: *State = @ptrCast(@alignCast(raw));
        \\    return read(.{t});
        \\}
    , "start"));
}

test "inline tuple record pointers count against the call borrow budget" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const State = struct { n: u8 };
        \\fn read(args: anytype) u8 { return args[0][0].n; }
        \\fn run(t: *const State) u8 {
        \\    const row = .{ t, t, t, t, t, t, t, t };
        \\    return read(.{ row, row, row, row, row, row, row, row
    ;
    const tail =
        \\    });
        \\}
        \\export fn start() u8 {
        \\    const state: State = .{ .n = 42 };
        \\    return run(&state);
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.BudgetExceeded, s.begin(head ++ ", t" ++ tail, "start"));
}

test "anytype forwards tuple strings and named pointers to fixed parameters" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn last(p: *const [2]u8) u8 { return p[1]; }
        \\fn read(p: anytype) u8 { return last(p); }
        \\fn pair(args: anytype) u8 { return read(args[0]) + read(args[1]); }
        \\export fn start() u8 {
        \\    const a = [_]u8{ 3, 9 };
        \\    const p = &a;
        \\    return pair(.{ "AB", "CD" }) + read(p) + last(p);
        \\}
    , "start", 'B' + 'D' + 9 + 9);
}

test "anytype preserves slice borrows and does not coerce array pointers" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const funcs =
        \\fn id(xs: anytype) @TypeOf(xs) { return xs; }
        \\inline fn pass(xs: anytype) @TypeOf(xs) { return id(xs); }
    ;
    const get = "fn get() []const u8 { const a = [_]u8{1}; const xs: []const u8 = &a; return pass(xs); }";
    try testing.expectError(error.UnsupportedBody, s.begin(funcs ++ get ++ "export fn start() usize { return get().len; }", "start"));
    const call = "export fn start() usize { const a = [_]u8{1}; const xs: []const u8 = &a; return ";
    try testing.expectError(error.TypeMismatch, s.begin(funcs ++ "fn write(x: []u8) usize { return x.len; }" ++ call ++ "write(pass(xs)); }", "start"));
    inline for (.{ "a[0..]", "\"abc\"" }) |arg| {
        try testing.expectError(error.UnsupportedSignature, s.begin(funcs ++ "export fn start() usize { const a = [_]u8{1}; return id(" ++ arg ++ ").len + a.len; }", "start"));
    }
}

test "generic floats preserve precision and signed zero across specializations" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn add(comptime T: type, x: T) T { return identity(x) + 1.0; }
        \\fn identity(x: anytype) @TypeOf(x) { return x; }
        \\fn bits(comptime x: f32) u32 { return @bitCast(x); }
        \\fn width(comptime T: type) u8 { return @bitSizeOf(T); }
        \\export fn start() u8 {
        \\    if (add(f32, 16777216.0) != 16777216.0) return 1;
        \\    if (add(f64, 16777216.0) != 16777217.0) return 2;
        \\    if (bits(0.0) != 0 or bits(-0.0) != 0x80000000) return 3;
        \\    return width(f32) + width(f64);
        \\}
    , "start", 96);
    try tests.checkSource(&s,
        \\fn wrap(comptime T: type, x: T) ?T { return x; }
        \\export fn start() u8 { return @intFromFloat(wrap(f32, 1) orelse 0); }
    , "start", 1);
}

test "array borrows replay with resolved options and signed float keys" {
    const head = "fn pick(comptime x: f32, p: *const [2]u8, comptime o: struct { last: bool = ";
    const tail =
        \\ }) u8 {
        \\    if (o.last) return p[1];
        \\    if (@as(u32, @bitCast(x)) != 0) return p[0];
        \\    return 1;
        \\}
        \\export fn start() u8 {
        \\    return pick(0.0, "AZ", .{}) + pick(-0.0, "AZ", .{ .last = false }) + pick(-0.0, "AZ", .{ .last = true });
        \\}
    ;
    try checkRevisions(&.{
        .{ head ++ "false" ++ tail, 156, 4, 0 },
        .{ "const pad = 1;\n" ++ head ++ "false" ++ tail, 156, 4, 4 },
        .{ head ++ "true" ++ tail, 245, 4, 0 },
    });
}

test "a labeled optional arm can leave the arm or supply the enclosing value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(comptime o: struct { text: ?[]const u8 = null, skip: bool = false }) u8 {
        \\    const x = answer: {
        \\        if (o.text) |text| attempt: {
        \\            if (o.skip) break :attempt;
        \\            break :answer text.len;
        \\        }
        \\        break :answer 7;
        \\    };
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    return choose(.{}) + choose(.{ .text = "abc" }) + choose(.{ .text = "a", .skip = true });
        \\}
    , "start", 17);
}

test "comptime guards skip statements after either labeled exit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(comptime take: bool) u8 {
        \\    const value = outer: {
        \\        if (true) inner: {
        \\            if (take) break :outer 13;
        \\            if (!take) break :inner;
        \\            @compileError("after break");
        \\        }
        \\        if (take) @compileError("fallback");
        \\        break :outer 23;
        \\    };
        \\    return value;
        \\}
        \\export fn start() u8 { return pick(true) + pick(false); }
    , "start", 36);
}

test "comptime fields specialize by resolved value and replay changed defaults" {
    const head =
        \\const Mode = enum { low, high };
        \\fn score(comptime o: struct { label: ?[]const u8 = null, mode: Mode =
    ;
    const tail =
        \\, n: u8 = 7, enabled: bool = true }) u8 {
        \\    if (o.label != null) return 1;
        \\    if (o.enabled and o.mode == .high) return o.n;
        \\    return 3;
        \\}
        \\export fn start() u8 {
        \\    return score(.{}) + score(.{ .mode = .high, .n = 7 }) +
        \\        score(.{ .n = 7, .mode = .high }) + score(.{ .label = "" }) + score(.{ .label = "x" });
        \\}
    ;
    try checkRevisions(&.{
        .{ head ++ ".high" ++ tail, 23, 4, 0 },
        .{ "const pad = 123;\n" ++ head ++ ".high" ++ tail, 23, 4, 4 },
        .{ head ++ ".low" ++ tail, 19, 5, 0 },
    });
}

test "comptime option enums follow imports and compare by declaration across edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const modes = @import("modes.zig");
        \\const Compare = modes.Compare;
        \\const Other = modes.Other;
        \\fn score(comptime o: struct { compare: Compare = .relaxed, other: Other = .strict }) u8 {
        \\    if (o.compare == o.other) return 1;
        \\    return @intFromEnum(o.compare);
        \\}
        \\export fn start() u8 { return score(.{}) + score(.{ .compare = .strict }); }
    };
    const a: Session.Source = .{ .path = "a.zig", .bytes = "pub const Mode = enum(u8) { strict, relaxed = 7 };" };
    const b: Session.Source = .{ .path = "b.zig", .bytes = "pub const Mode = enum(u8) { strict, relaxed = 42 };" };
    const first = "pub const Compare = @import(\"a.zig\").Mode;";
    const second = "pub const Compare = @import(\"b.zig\").Mode;";
    const alias = "pub const Other = Compare;";
    var modes: Session.Source = .{ .path = "modes.zig", .bytes = first ++ alias };
    try tests.checkFiles(&s, &.{ root, modes, a, b }, "start", 8);
    modes.bytes = second ++ alias;
    try tests.checkFiles(&s, &.{ root, modes, a, b }, "start", 43);
    modes.bytes = second ++ "pub const Other = @import(\"a.zig\").Mode;";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ root, modes, a, b }, "start"));
    modes.bytes = second ++ "const Other = Compare;";
    try testing.expectError(error.PrivateFunction, s.compileFiles(&.{ root, modes, a, b }, "start"));
    const changed: Session.Source = .{ .path = b.path, .bytes = "pub const Mode = enum(u8) { strict, other };" };
    modes.bytes = second ++ alias;
    try testing.expectError(error.MissingMember, s.compileFiles(&.{ root, modes, a, changed }, "start"));
}

test "optional byte fields preserve the payload across edits and distinguish equal lengths" {
    const prefix =
        \\fn first(comptime o: struct { text: ?[]const u8 = null }, fallback: u8) u8 {
        \\    if (o.text) |text| return text[0];
        \\    return fallback;
        \\}
        \\export fn start() u8 { return first(.{}, 2) + first(.{ .text = "A" }, 0) + first(.{ .text =
    ;
    try checkRevisions(&.{
        .{ prefix ++ "\"B\" }, 0); }", 133, 4, 0 },
        .{ prefix ++ "\"A\" }, 0); }", 132, 3, 2 },
    });
}

test "invalid option defaults fail even when overridden" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn read(comptime o: struct { n: u8 = ";
    const suffix = " }) u8 { return o.n; } export fn start() u8 { return read(.{ .n = 6 }); }";
    try tests.checkSource(&s, prefix ++ "255" ++ suffix, "start", 6);
    try testing.expectError(error.OutOfRange, s.compile(prefix ++ "256" ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ "1" ++ suffix, "start", 6);
}

test "mixed generic arguments leave the seventh slot for the wide optional status" {
    const body =
        \\fn number(comptime T: type, x: T, y: f32) f64 {
        \\    return @as(f64, @floatFromInt(x +% 1)) + y;
        \\}
        \\fn pick(comptime T: type, x: T, a: f32, xs: []const u8, b: f64, base: usize) ?usize {
        \\    if (number(T, x, a) != b) return null;
        \\    return base + xs[1];
        \\}
        \\fn check(x: u8) u8 {
        \\    const xs = [_]u8{ 1, x };
        \\    const n = pick(A, 31, 1.5, &xs, 1.5, 0xffffffffffffffd5) orelse return 91;
        \\    if (n != 0xffffffffffffffff) return 1;
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    const replay = comptime check(42);
        \\    if (check(42) != replay) return 2;
        \\    return replay;
        \\}
    ;
    const cases = [_]Revision{
        .{ "const A = u5;\n" ++ body, 42, 4, 0 },
        .{ "const A = u6;\n" ++ body, 91, 4, 0 },
        .{ "const pad = 17; const A = u6;\n" ++ body, 91, 4, 3 },
    };
    try checkRevisions(&cases);
    // Only machine code passes the status pointer on the stack.
    if (tests.native) {
        var heap = tests.simulationHeap();
        defer assert(heap.deinit() == 0);
        const gpa = heap.allocator();
        var session = Session.init(gpa);
        defer session.deinit();
        for (cases[0..2]) |case| {
            const image = try session.compile(case[0], "start");
            defer gpa.free(image);
            try tests.execute(image, .{ .exited = case[1] });
        }
    }
}

test "generic slice search returns a full-width optional or takes the fallback" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    try session.begin(
        \\fn last(comptime T: type, xs: []const T, key: T, base: usize) ?usize {
        \\    var i: usize = xs.len;
        \\    while (i != 0) {
        \\        i -= 1;
        \\        if (xs[i] == key) return base + i;
        \\    }
        \\    return null;
        \\}
        \\export fn probe(key: u16, base: usize) usize {
        \\    const xs = [_]u16{ 7, 263, 9, 263 };
        \\    return last(u16, &xs, key, base) orelse 91;
        \\}
        \\export fn start() u8 { return @intCast(probe(263, 0)); }
    , "start");
    var stack: [2]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&session, "probe", &mem);
    const max = std.math.maxInt(u64);
    for ([_][3]u64{ .{ 7, 0, 0 }, .{ 263, max - 3, max }, .{ 9, 40, 42 }, .{ 8, max, 91 } }) |case| {
        try testing.expectEqual(case[2], try graph.execute(case[0..2], &stack, &scratch, .{ .blocks = 32 }, &mem));
    }
}

test "function arguments specialize by declaration and forward through inline calls" {
    const body =
        \\fn add(_: void, x: u8, y: u8) u8 { return x + y; }
        \\fn sub(_: void, x: u8, y: u8) u8 { return x - y; }
        \\fn apply(comptime T: type, ctx: anytype, comptime op: fn (@TypeOf(ctx), T, T) T, x: T, y: T) T {
        \\    return op(ctx, x, y);
        \\}
        \\inline fn pass(comptime f: fn (void, u8, u8) u8, x: u8) u8 { return apply(u8, {}, f, x, 3); }
        \\export fn start() u8 { return pass(add, 20) + pass(sub, 22) + pass(chosen, 8); }
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, "const chosen = add;\n" ++ body, "start", 53);
    try testing.expectEqual(5, s.committed.?.units.count());
    try tests.checkSource(&s, "const chosen = sub;\n" ++ body, "start", 47);
    try testing.expectEqual(5, s.committed.?.units.count());
    try testing.expectEqual(4, s.committed.?.reused);
}

test "comptime anytype forwards declarations and replays the selected callback" {
    const body =
        \\fn add(x: u8) u8 { return x + 3; }
        \\fn sub(x: u8) u8 { return x - 3; }
        \\fn apply(comptime op: anytype, x: u8) u8 { return op(x); }
        \\inline fn pass(comptime op: anytype, x: u8) u8 { return apply(op, x); }
        \\export fn start() u8 { return pass(add, 20) + pass(sub, 22) + pass(chosen, 8); }
    ;
    try checkRevisions(&.{
        .{ "const chosen = add;\n" ++ body, 53, 5, 0 },
        .{ "const chosen = sub;\n" ++ body, 47, 5, 4 },
    });
}

test "generic callback arguments keep their defining file and recheck the prototype after edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn score(x: anytype) u8 { return x + 2; }
        \\export fn start() u8 { return lib.apply(score, 10) + lib.apply(lib.score, 20); }
    };
    const apply = "pub fn apply(comptime op: fn(anytype) u8, x: u8) u8 { return op(x); }";
    var files = [_]Session.Source{ root, .{ .path = "lib.zig", .bytes = apply ++ "pub fn score(x: anytype) u8 { return x + 7; }" } };
    try tests.checkFiles(&s, &files, "start", 39);
    files[1].bytes = apply ++ "pub fn score(x: anytype) u8 { return x - 4; }";
    try tests.checkFiles(&s, &files, "start", 28);
    files[1].bytes = apply ++ "pub fn score(x: anytype) bool { return x == 20; }";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "generic callbacks propagate errors through their declared result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn apply(comptime op: fn(anytype) anyerror!u8, n: u8) anyerror!u8 { return try op(n); }
        \\fn read(x: anytype) anyerror!u8 { if (x == 3) return error.Bad; return x + 7; }
        \\export fn start() u8 { return (apply(read, 4) catch 1) + (apply(read, 3) catch 19); }
    , "start", 30);
    try testing.expectError(error.TypeMismatch, s.compile(
        \\fn ignore(comptime _: fn(anytype) anyerror!u8) void {}
        \\fn other(_: anytype) anyerror!bool { return false; }
        \\export fn start() u8 { ignore(other); return 0; }
    , "start"));
}

test "generic addresses specialize at calls and share only the declaring namespace's storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\export fn start() u8 {
        \\    const A = struct { var bit = false; fn put(x: anytype) void { bit = x; } };
        \\    const B = struct { var bit: bool = true; fn put(x: anytype) void { bit = x; } };
        \\    const a = &A.put;
        \\    const b = &B.put;
        \\    a(true);
        \\    b(false);
        \\    const f = &score;
        \\    if (A.bit and !B.bit) return f(@as(u8, 10)) + f(@as(u4, 6));
        \\    return 0;
        \\}
    ;
    try tests.checkSource(&s, "fn score(x: anytype) u8 { return @bitSizeOf(@TypeOf(x)); }" ++ body, "start", 12);
    try tests.checkSource(&s, "fn score(x: anytype) u8 { return x - 1; }" ++ body, "start", 14);
}

test "comptime anytype delays generic callback specialization until the call" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn boolNot(comptime T: type, rhs: T) T { return !rhs; }
        \\fn unary(comptime op: anytype, rhs: bool) bool { return op(bool, rhs); }
        \\export fn start() u8 { return if (unary(boolNot, false)) 42 else 1; }
    , "start", 42);
}

test "generic callback views specialize independently of the original and each other" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn val(_: anytype, x: anytype) u8 { return if (@TypeOf(x) == u16) 1 else if (@TypeOf(x) == u32) 2 else 3; }
        \\fn invoke(comptime f: anytype) u8 { return f({}, 42); }
        \\export fn start() u8 {
        \\    const a: fn(anytype, u16) u8 = val;
        \\    const b: fn(anytype, u32) u8 = val;
        \\    if (@TypeOf(a) == @TypeOf(val)) return 0;
        \\    return 100 * invoke(a) + 10 * invoke(b) + invoke(val);
        \\}
    ;
    try tests.checkSource(&s, source, "start", 123);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn val(_: anytype, _: u32) u8 { return 1; }
        \\export fn start() u8 { const a: fn(anytype, u16) u8 = val; return a({}, 42); }
    , "start"));
    try tests.checkSource(&s, source, "start", 123);
}

test "comptime anytype keeps named integers distinct from callbacks" {
    const body =
        \\const n = 40;
        \\fn pass(comptime x: anytype) u8 { return use(x); }
        \\export fn start() u8 { return pass(n); }
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, body ++ "\nfn use(comptime x: anytype) u8 { return x + 2; }", "start", 42);
    try testing.expectError(error.ExpectedFunction, s.compile(body ++ "\nfn use(comptime x: anytype) u8 { return x(2); }", "start"));
}

test "comptime calls keep callback identity with identical scalar words" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn add(ctx: u8, x: u8) u8 { return ctx + x; }
        \\fn sub(ctx: u8, x: u8) u8 { return ctx - x; }
        \\fn apply(ctx: anytype, comptime op: fn (@TypeOf(ctx), u8) u8) u8 { return op(ctx, 5); }
        \\fn run(ctx: u8) u8 { return apply(ctx, add) + apply(ctx, sub); }
        \\export fn start() u8 { return comptime run(21); }
    , "start", 42);
    try testing.expectEqual(1, s.committed.?.units.count());
}

test "private and imported callbacks with the same name keep distinct loop bodies on replay" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn cmp(_: void, x: u8, y: u8) bool { return x < y; }
        \\export fn start() u8 {
        \\    if (!lib.check(u8, "aac", {}, cmp)) return 1;
        \\    if (lib.check(u8, "aba", {}, cmp)) return 2;
        \\    if (!lib.check(u8, "", {}, cmp)) return 3;
        \\    if (!lib.check(u8, "cba", {}, lib.cmp)) return 4;
        \\    return 42;
        \\}
    };
    const check =
        \\pub fn check(comptime T: type, xs: []const T, ctx: anytype, comptime less: fn (@TypeOf(ctx), T, T) bool) bool {
        \\    var i: usize = 1;
        \\    while (i < xs.len) : (i += 1) {
        \\        if (less(ctx, xs[i], xs[i - 1])) return false;
        \\    }
        \\    return true;
        \\}
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ check ++ "\npub fn cmp(_: void, x: u8, y: u8) bool { return x > y; }", 42, 0 },
        .{ check ++ "\npub fn cmp(_: void, x: u8, y: u8) bool { return x < y; }", 4, 3 },
    }) |case| {
        const sources = [_]Session.Source{ root, .{ .path = "lib.zig", .bytes = case[0] } };
        try tests.checkFiles(&s, &sources, "start", case[1]);
        try testing.expectEqual(case[2], s.committed.?.reused);
    }
}

test "forwarded factories keep the defining file and callback across edits" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn equal(a: []const u8, b: []const u8) bool { return a.len != b.len; }
        \\export fn start() u8 {
        \\    return lib.wrap(u8).get() + lib.withEql(u8, equal).get();
        \\}
    };
    const lib =
        \\pub inline fn wrap(comptime V: type) type { return withEql(V, equal); }
        \\pub fn withEql(comptime V: type, comptime eql: fn (a: []const u8, b: []const u8) bool) type {
        \\    return struct {
        \\        pub fn get() V { return if (eql("a", "b")) 72 else 1; }
        \\    };
        \\}
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const equal = "\nfn equal(a: []const u8, b: []const u8) bool { return a.len == b.len; }";
    const different = "\nfn equal(a: []const u8, b: []const u8) bool { return a.len != b.len; }";
    try tests.checkFiles(&s, &.{ root, .{ .path = "lib.zig", .bytes = lib ++ equal } }, "start", 73);
    try tests.checkFiles(&s, &.{ root, .{ .path = "lib.zig", .bytes = lib ++ different } }, "start", 2);
    try testing.expect(s.committed.?.reused > 0);
    // Move both declarations to new ZIR indices without editing the caller.
    try tests.checkFiles(&s, &.{ root, .{ .path = "lib.zig", .bytes = equal ++ "\n" ++ lib } }, "start", 73);
    inline for (.{
        "fn equal(_: []u8, _: []const u8) bool { return true; }",
        "fn equal(_: []const u8, _: []const u16) bool { return true; }",
        "fn equal(_: []const u8) bool { return true; }",
        "fn equal(_: []const u8, _: []const u8) u8 { return 1; }",
    }) |bad| try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ root, .{ .path = "lib.zig", .bytes = lib ++ "\n" ++ bad } }, "start"));
    try tests.checkFiles(&s, &.{ root, .{ .path = "lib.zig", .bytes = lib ++ equal } }, "start", 73);
}

test "a forwarded factory alias captures a callback beside an enum type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn wrap(comptime V: type) type { return withEql(V, equal); }
        \\fn withEql(comptime V: type, comptime eql: fn ([]const u8, []const u8) bool) type {
        \\    return struct {
        \\        n: u8,
        \\        const Self = @This();
        \\        pub fn init() Self { return .{ .n = if (eql("a", "b")) @sizeOf(V) else 0 }; }
        \\    };
        \\}
        \\const E = enum { a, b };
        \\const A = wrap(E);
        \\export fn probe() u8 { const a = A.init(); return a.n; }
    ;
    try tests.checkSource(&s, source ++ "\nfn equal(a: []const u8, b: []const u8) bool { return a.len == b.len; }", "probe", 1);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "\nfn equal(a: []const u8, b: []const u8) u8 { return @intFromBool(a.len == b.len); }", "probe"));
}

test "anytype callback identity follows the captures of each nested type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn asc(a: anytype, b: anytype) bool { return a < b; }
        \\fn desc(a: anytype, b: anytype) bool { return a > b; }
        \\fn Tree(comptime Key: type, comptime less: anytype) type {
        \\    return struct {
        \\        root: ?*Node = null,
        \\        state: State = .{},
        \\        const State = struct { count: usize = 0 };
        \\        pub const Item = struct { key: Key };
        \\        pub const Node = struct { key: Key, parent: ?*Node, children: [2]?*Node };
        \\        pub fn before(a: Key, b: Key) bool { return less(a, b); }
        \\    };
        \\}
        \\const A = Tree(u64, asc);
        \\const N = A.Node;
        \\const B = Tree(u64, desc);
        \\const C = Tree(u64, asc);
        \\const D = Tree(i64, asc);
        \\export fn start() u8 {
        \\    if (A != C or A == B or A == D) return 1;
        \\    if (N != C.Node or N == B.Node or N == D.Node) return 2;
        \\    if (A.Item != B.Item or A.Item == D.Item) return 3;
        \\    const tree = A{};
        \\    if (@sizeOf(A) != 16 or @sizeOf([3]N) != 96) return 5;
        \\    var nodes: [3]N = undefined;
        \\    nodes[1].key = 3;
        \\    if (!A.before(nodes[1].key, 7) or B.before(nodes[1].key, 7)) return 4;
        \\    return @intCast(tree.state.count);
        \\}
    , "start", 0);
}

test "typed factory parameters preserve callback identity alongside enum arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const E = enum { a, b };
        \\fn Box(comptime V: type, comptime eq: fn ([]const u8, []const u8) bool) type {
        \\    return struct {
        \\        n: u8,
        \\        const Self = @This();
        \\        pub fn init() Self { return .{ .n = @sizeOf(V) }; }
        \\        pub fn check(self: Self) bool { return self.n == 1 and eq("a", "x"); }
        \\    };
        \\}
        \\fn other(a: []const u8, b: []const u8) bool { return a.len != b.len; }
        \\const A = Box(E, same);
        \\const B = Box(E, other);
        \\fn use(box: A) bool { return box.check(); }
        \\export fn start() u8 { return @intFromBool(use(
    ;
    const equal = ".init())); } fn same(a: []const u8, b: []const u8) bool { return a.len == b.len; }";
    try tests.checkSource(&s, source ++ "A" ++ equal, "start", 1);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "B" ++ equal, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "A.init())); } fn same(a: []u8, b: []const u8) bool { return a.len == b.len; }", "start"));
    try tests.checkSource(&s, source ++ "A" ++ equal, "start", 1);
}

test "factory type arguments retain both factories' callback identities" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn inc(n: u8) u8 { return n + 1; }
        \\fn twice(n: u8) u8 { return n * 2; }
        \\fn Variant(comptime T: type, comptime map: fn (u8) u8) type {
        \\    return struct {
        \\        x: T,
        \\        pub fn run(n: u8) u8 { return map(n); }
        \\    };
        \\}
        \\fn Wrapper(comptime V: type, comptime op: fn (u8) u8) type {
        \\    return struct {
        \\        pub fn score() u8 { return op(V.run(@sizeOf(V))); }
        \\    };
        \\}
        \\const A = Variant(u32, inc);
        \\const X = Wrapper(A, inc);
        \\const Y = Wrapper(A, twice);
        \\const Z = Wrapper(B, inc);
        \\export fn start() u8 { return X.score() + Y.score() + Z.score(); }
        \\const B = Variant(u32,
    ;
    try tests.checkSource(&s, source ++ "twice);", "start", 25);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "bad); fn bad(n: u16) u8 { return @truncate(n); }", "start"));
    try tests.checkSource(&s, source ++ "inc);", "start", 22);
}

test "forwarded and direct factory records agree only for the same callback" {
    const source =
        \\fn equal(a: []const u8, b: []const u8) bool { return a.len == b.len; }
        \\fn other(a: []const u8, b: []const u8) bool { return a.len != b.len; }
        \\fn wrap(comptime V: type) type { return withEql(V, equal); }
        \\fn withEql(comptime V: type, comptime eql: fn ([]const u8, []const u8) bool) type {
        \\    return struct {
        \\        n: V,
        \\        const Self = @This();
        \\        pub fn init() Self { return .{ .n = if (eql("a", "b")) 73 else 1 }; }
        \\    };
        \\}
        \\export fn start() u8 { const x: wrap(u8) = withEql(u8,
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s, source ++ "equal).init(); return x.n; }", "start", 73);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "other).init(); return x.n; }", "start"));
}

test "local comparator captures a slice type and a void context type" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn shorter(_: void, a: []const u8, b: []const u8) bool { return a.len < b.len; }
        \\fn check(comptime T: type, items: []const T, ctx: anytype, comptime cmp: fn(@TypeOf(ctx), T, T) bool) u8 {
        \\    const less = if (true) struct {
        \\        fn compare(n: @TypeOf(ctx), x: T, y: T) bool {
        \\            const lt = cmp(n, x, y);
        \\            const gt = cmp(n, y, x);
        \\            if (lt and gt) unreachable;
        \\            return lt;
        \\        }
        \\    }.compare else cmp;
        \\    if (less(ctx, items[0], items[1])) return 1;
        \\    if (less(ctx, items[1], items[0])) return 42;
        \\    return 2;
        \\}
        \\export fn start() u8 {
        \\    var words: [2][]const u8 = undefined;
        \\    words[0] = "abc";
        \\    words[1] = "z";
        \\    return check([]const u8, words[0..2], {}, shorter);
        \\}
    , "start", 42);
}

test "direct anonymous comparators keep source sites and captured arguments distinct" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const source =
        \\fn check(comptime T: type, ctx: anytype, comptime less: fn(@TypeOf(ctx), T, T) bool) u8 {
        \\    return if (less(ctx, 2, 5)) 1 else 0;
        \\}
        \\fn run(comptime T: type, comptime mask: T) u8 {
        \\    const a = check(T, {}, struct {
        \\        fn cmp(_: void, x: T, y: T) bool { return (x ^ mask) < (y ^ mask); }
        \\    }.cmp);
        \\    const b = check(T, {}, struct {
        \\        fn cmp(_: void, x: T, y: T) bool { return x > y; }
        \\    }.cmp);
        \\    return a * 2 + b;
        \\}
        \\export fn start() u8 { return run(u8, 0) * 10 + run(u8,
    ;
    const end = ") + run(comptime_int, 0) * 50; }";
    try tests.checkSource(&s, source ++ "4" ++ end, "start", 120);
    try tests.checkSource(&s, "const moved = 1;\n" ++ source ++ "4" ++ end, "start", 120);
    try tests.checkSource(&s, source ++ "0" ++ end, "start", 122);
}

test "direct comparator arguments check the specialized prototype before use" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn check(comptime T: type, ctx: anytype, comptime less: fn(@TypeOf(ctx), T, T) bool) u8 {
        \\    return if (less(ctx, 2, 5)) 42 else 1;
        \\}
        \\export fn start() u8 { return check(comptime_int, @as(u8, 1), struct { fn cmp(
    ;
    const end = " }.cmp); }";
    try tests.checkSource(&s, head ++ "_: u8, a: comptime_int, b: comptime_int) bool { return a < b; }" ++ end, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "_: void, a: comptime_int, b: comptime_int) bool { return a < b; }" ++ end, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "_: u8, a: comptime_int, b: u8) bool { return a < b; }" ++ end, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "_: u8, a: comptime_int, b: comptime_int) u8 { return a + b; }" ++ end, "start"));
}

test "local comparators keep lexical owners and captured arguments across edits" {
    const wrap =
        \\fn apply(comptime op: fn(u8, u8, u8) bool, n: u8) bool { return op(n, 2, 5); }
        \\fn check(comptime T: type, ctx: anytype, comptime cmp: fn(@TypeOf(ctx), T, T) bool) u8 {
        \\    const forward = if (true) struct {
        \\        fn compare(n: @TypeOf(ctx), x: T, y: T) bool { return cmp(n, x, y); }
        \\    }.compare else cmp;
        \\    const reverse = struct {
        \\        fn compare(n: @TypeOf(ctx), x: T, y: T) bool { return cmp(n, y, x); }
        \\    }.compare;
        \\    if (forward(ctx, 2, 5) != apply(forward, ctx)) return 9;
        \\    if (apply(reverse, ctx)) return 2;
        \\    if (apply(forward, ctx)) return 1;
        \\    return 0;
        \\}
        \\fn desc(n: u8, x: u8, y: u8) bool { return x > y + n; }
        \\export fn start() u8 {
        \\    return check(u8, @as(u8, 1), asc) * 10 + check(u8, @as(u8, 2), desc);
        \\}
    ;
    const asc = "fn asc(n: u8, x: u8, y: u8) bool { return x + n < y; }\n";
    const edit = "fn asc(n: u8, x: u8, y: u8) bool { return x + n + 2 < y; }\n";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s, asc ++ wrap, "start", 12);
    try tests.checkSource(&s, "const moved = 42;\n" ++ asc ++ wrap, "start", 12);
    try tests.checkSource(&s, edit ++ wrap, "start", 2);
    try tests.checkSource(&s, asc ++ wrap, "start", 12);
}

test "a factory captures a returned comparator and replays optional comptime edits" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn Make(comptime less: anytype) type {
        \\    return struct {
        \\        fn run() u8 {
        \\            const n = comptime lib.amount();
        \\            if (less({}, 1, 2)) return n orelse 42;
        \\            return 7;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const A = Make(lib.order(u8));
        \\    return A.run();
        \\}
    };
    const order = "pub fn order(comptime T: type) fn(void, T, T) bool { return struct { fn cmp(_: void, x: T, y: T) bool { return x ";
    const amount = " y; } }.cmp; } pub fn amount() ?comptime_int { return ";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ .{ "<", "null", 42 }, .{ "<", "0", 0 }, .{ ">", "0", 7 }, .{ "<", "19", 19 } }, 0..) |edit, index| {
        const lib: Session.Source = .{ .path = "lib.zig", .bytes = order ++ edit[0] ++ amount ++ edit[1] ++ "; }" };
        try tests.checkFiles(&s, &.{ root, lib }, "start", edit[2]);
        if (index == 1) try testing.expectEqual(1, s.committed.?.reused);
    }
}

test "a generic receiver binds returned methods to its captured key and @This()" {
    const source =
        \\fn Context(comptime K: type) type {
        \\    return struct {
        \\        pub const hash = makeHash(K, @This());
        \\        pub const eql = makeEql(K, @This());
        \\    };
        \\}
        \\fn makeHash(comptime K: type, comptime C: type) fn(C, K) u32 {
        \\    return struct { fn hash(_: C, key: K) u32 { return key + 7; } }.hash;
        \\}
        \\fn makeEql(comptime K: type, comptime C: type) fn(C, K, K, usize) bool {
        \\    return struct { fn eql(_: C, a: K, b: K, i: usize) bool { return a == b and i == 3; } }.eql;
        \\}
        \\fn checkedHash(ctx: anytype, key: anytype) u32 { return ctx.hash(key); }
        \\fn checkedEql(ctx: anytype, a: anytype, b: u16, i: usize) bool { return ctx.eql(a, b, i); }
        \\export fn start() u8 {
        \\    const ctx = Context(u16){};
        \\    if (checkedHash(ctx, @as(u16, 300)) != 307) return 1;
        \\    if (!checkedEql(ctx, @as(u16, 300), 300, 3)) return 2;
        \\    if (checkedEql(ctx, @as(u16, 300), 301, 3)) return 3;
        \\    return 42;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "a returned method checks its captured array parameter against the prototype" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Context(comptime K: type) type {
        \\    return struct { pub const read = make(K, @This()); };
        \\}
        \\fn make(comptime K: type, comptime C: type) fn(C, K) u8 {
        \\    return struct { fn read(_: C, key:
    ;
    const suffix =
        \\) u8 { return @intCast(key[1]); } }.read;
        \\}
        \\fn apply(ctx: anytype, key: anytype) u8 { return ctx.read(key); }
        \\export fn start() u8 {
        \\    const ctx = Context([3]u8){};
        \\    const key = [3]u8{ 1, 42, 5 };
        \\    return apply(ctx, key);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ " K" ++ suffix, "start", 42);
    inline for (.{ " [2]u8", " [3]i8", " *const [3]u8" }) |ty|
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ ty ++ suffix, "start"));
}

test "returned methods keep factory, file and captured type distinct across replay" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const a = @import("a.zig");
        \\const b = @import("b.zig");
        \\fn apply(comptime op: anytype) bool { return op({}, 1, 2); }
        \\fn check(comptime less: fn(void, u8, u8) bool) bool { return less({}, 1, 2); }
        \\export fn start() u8 {
        \\    const smaller = a.order(u8);
        \\    if (!check(smaller)) return 1;
        \\    if (!apply(a.order(u16))) return 2;
        \\    if (!apply(smaller)) return 5;
        \\    if (check(a.reverse(u8))) return 3;
        \\    if (check(b.order(u8))) return 4;
        \\    return 42;
        \\}
    };
    const factory = "(comptime T: type) fn(void, T, T) bool { return struct { fn cmp(_: void, x: T, y: T) bool { return x ";
    const asc = "pub fn order" ++ factory ++ "< y; } }.cmp; }";
    const desc = "pub fn order" ++ factory ++ "> y; } }.cmp; }";
    const a: Session.Source = .{ .path = "a.zig", .bytes = asc ++ "\npub fn reverse" ++ factory ++ "> y; } }.cmp; }" };
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, u8, usize, usize }{
        .{ desc, 42, 10, 0 },
        .{ "const moved = 1;\n" ++ desc, 42, 10, 9 },
        .{ asc, 4, 10, 8 },
        .{ "pub const order = @import(\"a.zig\").reverse;", 42, 8, 7 },
    }) |case| {
        try tests.checkFiles(&s, &.{ root, a, .{ .path = "b.zig", .bytes = case[0] } }, "start", case[1]);
        try testing.expectEqual(case[2], s.committed.?.units.count());
        try testing.expectEqual(case[3], s.committed.?.reused);
    }
}

test "returned comparators specialize forwarded calls by scalar capture across edits" {
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\pub fn order(comptime T: type, comptime mask: T) fn(void, T, T) bool {
        \\    return struct {
        \\        fn less(_: void, x: T, y: T) bool { return (x ^ mask) < (y ^ mask); }
        \\    }.less;
        \\}
    };
    const root =
        \\const order = @import("lib.zig").order;
        \\fn apply(comptime less: fn(void, u8, u8) bool) u8 { return if (less({}, 5, 2)) 1 else 0; }
        \\fn forward(comptime cmp: anytype) u8 { return apply(cmp); }
        \\export fn start() u8 {
        \\    return forward(order(u8, 4)) * 10 + forward(order(u8,
    ;
    const end = ")); }";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for ([_]struct { [:0]const u8, u8, usize, usize }{
        .{ root ++ "0" ++ end, 10, 7, 0 },
        .{ root ++ "4" ++ end, 11, 4, 2 },
        .{ root ++ "0" ++ end, 10, 7, 2 },
        .{ root ++ "0" ++ end ++ "\nconst unused = 1;", 10, 7, 4 },
    }) |case| {
        try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = case[0] }, lib }, "start", case[1]);
        try testing.expectEqual(case[2], s.committed.?.units.count());
        try testing.expectEqual(case[3], s.committed.?.reused);
    }
}

test "delegated methods bind siblings and file functions and isolate edited captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Foo = struct {
        \\    a: u64 = 10,
        \\    const two = sibling;
        \\    fn sibling(self: Foo) u64 { return self.a + 2; }
        \\    const three = outside;
        \\    const first = make(Foo,
    ;
    const tail =
        \\);
        \\    const second = make(Foo, 9);
        \\};
        \\const Bar = struct {
        \\    pad: u64 = 3,
        \\    a: u64 = 20,
        \\    const other = make(Bar, 9);
        \\};
        \\fn outside(self: Foo) u64 { return self.a + 3; }
        \\fn make(comptime T: type, comptime n: u64) fn (T) u64 {
        \\    return struct { fn get(self: T) u64 { return self.a + n; } }.get;
        \\}
        \\export fn start() u8 {
        \\    const foo = Foo{};
        \\    const bar = Bar{};
        \\    if (foo.two() != 12 or foo.three() != 13 or foo.second() != 19) return 1;
        \\    if (bar.other() != 29) return 2;
        \\    return @intCast(foo.first());
        \\}
    ;
    try tests.checkSource(&s, head ++ "4" ++ tail, "start", 14);
    try tests.checkSource(&s, head ++ "7" ++ tail, "start", 17);
}

test "returned method must match both prototypes without discarding factory work" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const identity = "fn make(comptime T: type) fn(T) T { return struct { fn copy(x: T) T { return x; } }.copy; }";
    try tests.checkSource(&s, identity ++ "export fn start() u8 { const copy = make(u8); return copy(77); }", "start", 77);
    const prefix =
        \\fn apply(comptime f: fn(u8) bool) u8 { _ = f; return 42; }
        \\export fn start() u8 { return apply(make(u8)); }
    ;
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ identity, "start"));
    const factory = prefix ++ "fn make(comptime T: type) fn(T) bool {";
    try testing.expectError(error.TypeMismatch, s.begin(factory ++ "return struct { fn f(x: T) T { return x; } }.f; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(factory ++ "guard(); return struct { fn f(x: T) bool { return x != 0; } }.f; } fn guard() void { @compileError(\"stop\"); }", "start"));
}

test "callback pointer parameters use the enclosing value type and preserve const" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn use(x: anytype, comptime _: fn (*@TypeOf(x)) void) u8 { return x; }
        \\export fn start() u8 { return use(@as(u8, 41), fill); }
    ;
    try tests.checkSource(&s, source ++ "fn fill(_: *const u8) void {}", "start", 41);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "fn fill(_: *i8) void {}", "start"));
    try testing.expectError(error.TypeMismatch, s.compile(
        \\fn use(x: anytype, comptime _: fn (*const @TypeOf(x)) void) u8 { return x; }
        \\fn fill(_: *u8) void {}
        \\export fn start() u8 { return use(@as(u8, 41), fill); }
    , "start"));
}

test "generic extern identity distinguishes declarations without calling them" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        extern fn first() void;
        \\        extern fn second() void;
        \\        inline fn Tag(comptime f: anytype) type {
        \\            return struct { comptime { _ = f; } };
        \\        }
        \\    };
        \\    return if (S.Tag(S.first) != S.Tag(S.second)) 42 else 1;
        \\}
    , "start", 42);
}

test "generic C supplier specializes its return type and checks the convention" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn get(comptime T: type, supplier: fn () callconv(.c) T) T { return supplier(); }
        \\fn wide() callconv(.c) u16 { return 512; }
        \\export fn start() u8 {
        \\    if (get(u16, wide) != 512) return 1;
        \\    return get(u8, small);
        \\}
    ;
    try tests.checkSource(&s, source ++ "fn small() callconv(.c) u8 { return 42; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "fn small() u8 { return 42; }", "start"));
}

test "generic optional callback parameter binds the pointer child" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn absent(comptime T: type, comptime cb: ?*const fn (?*T) callconv(.c) void) bool { return cb == null; }
        \\export fn start() u8 {
        \\    if (absent(u32, destroy)) return 1;
        \\    return if (absent(u32, null)) 42 else 2;
        \\}
    ;
    try tests.checkSource(&s, source ++ "fn destroy(p: ?*u32) callconv(.c) void { _ = p; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "fn destroy(p: ?*u8) callconv(.c) void { _ = p; }", "start"));
}

test "generic optional callback result specializes an error union payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read() error{}!u8 { return 42; }
        \\fn lookup(comptime T: type) ?*const fn () error{}!T {
        \\    if (T == void) return null;
        \\    return read;
        \\}
        \\export fn start() u8 {
        \\    if (null != lookup(void)) return 1;
        \\    const cb = lookup(u8).?;
        \\    return cb() catch 2;
        \\}
    , "start", 42);
}

test "runtime callback parameter and return types specialize independently at one declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn apply(comptime T: type, f: *const fn (T) T, x: T) T { return f(x); }
        \\fn inc(x: u8) u8 { return x + 1; }
        \\export fn start() u8 {
        \\    if (apply(u16, wide, 512) != 515) return 1;
        \\    return apply(u8, inc, 41);
        \\}
    ;
    try tests.checkSource(&s, source ++ "fn wide(x: u16) u16 { return x + 3; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "fn wide(x: u8) u16 { return x; }", "start"));
}

test "generic indirect calls propagate open error status without inventing names" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn check(x: u16) anyerror!void { if (x != 512) return error.Bad; }
        \\fn apply(comptime T: type, f: *const fn (T) anyerror!void, x: T) anyerror!void {
    ;
    const suffix =
        \\}
        \\export fn start() u8 {
        \\    apply(u16, check, 512) catch return 1;
        \\    apply(u16, check, 513) catch return 42;
        \\    return 2;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "try f(x);" ++ suffix, "start", 42);
    try testing.expectError(error.UnsupportedSignature, s.compile(prefix ++ "f(x) catch |err| return err;" ++ suffix, "start"));
}

test "a generic slice parameter computes its record element from earlier arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Slot(comptime T: type) type { return extern struct { n: T }; }
        \\fn write(comptime T: type, slots: []Slot(T)) void { slots[1].n = 301; }
        \\fn read(comptime T: type, slots: []const Slot(T)) T { return slots[1].n; }
        \\export fn start() u8 {
    ;
    const suffix =
        \\    write(u16, &slots);
        \\    return if (read(u16, &slots) == 301) 42 else 0;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "var slots: [2]Slot(u16) = undefined;" ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "var slots: [2]Slot(i16) = undefined;" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "const slots: [2]Slot(u16) = undefined;" ++ suffix, "start"));
}

test "computed field slices retain nominal identity and stride across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\ };
        \\const Key = enum { a, b };
        \\fn Child(comptime field: Key) type { return @FieldType(R, @tagName(field)); }
        \\fn items(comptime field: Key, bytes: [*]u8, n: usize) []Child(field) {
        \\    const F = Child(.a);
        \\    if (n == 0) return &[_]F{};
        \\    const p: [*]F = @ptrCast(@alignCast(bytes));
        \\    return p[0..n];
        \\}
        \\export fn start() usize {
        \\    var data: [8]u64 = undefined;
        \\    const bytes: [*]u8 = @ptrCast(&data);
        \\    const xs = items(.b, bytes, 2);
    ;
    const stride = "return @intFromPtr(&xs[1]) - @intFromPtr(&xs[0]) + items(.b, bytes, 0).len; }";
    inline for (.{ u8, u32 }) |Word| {
        const U = union { pair: struct { Word, Word }, second: u8 };
        const E = enum(Word) { first, second };
        inline for (.{ E, U }) |T| {
            const ty = if (T == E) "enum(" ++ @typeName(Word) ++ ") { first, second }" else "union { pair: struct { Word, Word }, second: u8 }";
            const head = "const Word = " ++ @typeName(Word) ++ "; const A = " ++ ty ++ "; const B = " ++ ty ++ "; const R = struct { a: A, b: ";
            try tests.checkSource(&s, head ++ "A" ++ body ++ stride, "start", @sizeOf(T));
            try testing.expectError(error.TypeMismatch, s.compile(head ++ "B" ++ body ++ stride, "start"));
            if (T == U) try tests.checkSource(&s, head ++ "A" ++ body ++
                \\    xs[1] = .{ .second = 42 };
                \\    const copy = xs[1];
                \\    xs[1] = .{ .second = 3 };
                \\    return copy.second;
                \\}
            , "start", 42);
        }
    }
}

test "a captured void slice keeps its length through a comptime array and sibling record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const View = struct { items: []T };
        \\        fn count(items: []T, _: anytype) usize {
        \\            const view = View{ .items = items };
        \\            return view.items.len;
        \\        }
        \\        inline fn size(comptime n: usize) usize {
        \\            comptime {
        \\                var items: [n]T = undefined;
        \\                return count(&items, n);
        \\            }
        \\        }
        \\    };
        \\}
        \\export fn start() usize { return Box(void).size(42); }
    , "start", 42);
}

test "a computed void slice result retains its descriptor" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Element(comptime T: type) type { return T; }
        \\fn items(comptime T: type, len: usize) []Element(T) {
        \\    const F = Element(T);
        \\    if (len == 0) return &[_]F{};
        \\    const ptr: [*]F = if (@sizeOf(F) == 0) undefined else unreachable;
        \\    return ptr[0..len];
        \\}
        \\export fn start() usize { return items(void, 42).len + items(void, 0).len; }
    , "start", 42);
}

test "returned nested view methods keep the producing factory's specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const View = struct {
        \\            n: u8,
        \\            fn read(self: View, comptime bias: u8) u8 { return self.n + bias + @sizeOf(T); }
        \\        };
        \\        fn view(n: u8) View { return .{ .n = n }; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const a = Box(u16).view(10);
        \\    const b = Box(u64).view(20);
        \\    return a.read(1) + b.read(1);
        \\}
    , "start", 42);
}

test "a nested view returns its enclosing specialization across equal-layout edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Owner = @This();
        \\        bytes: [*]u8 = undefined,
        \\        n: u8,
        \\        const View = struct {
        \\            value: u8,
        \\            fn restore(self: View) Owner { return .{ .n = self.value }; }
        \\        };
        \\        fn view(n: u8) View { return .{ .value = n }; }
        \\        fn read(self: Owner) u8 { return self.n + @sizeOf(T); }
        \\    };
        \\}
        \\const A = Box(u16);
        \\const B = Box(
    ;
    const tail =
        \\ = A.view(12).restore();
        \\    const b = B.view(20).restore();
        \\    return a.read() + b.read();
        \\}
    ;
    const middle = ");\nexport fn start() u8 {\n    const a";
    try tests.checkSource(&s, head ++ "u64" ++ middle ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "u32" ++ middle ++ tail, "start", 38);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "u32" ++ middle ++ ": B" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "u32" ++ middle ++ ": A" ++ tail, "start", 38);
}

test "factory result pointers retain captured integer and record types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn Pair(comptime K: type, comptime V: type) type {
        \\    return struct {
        \\        const Result = struct { key: *K, value: *V };
        \\        fn get(k: *u64, v: *Item) error{Missing}!Result {
        \\            return .{ .key = k, .value = v };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var key: u64 = 1;
        \\    var item: Item = .{ .n = 2 };
        \\    const pair = Pair(u64, Item).get(&key, &item) catch return 0;
        \\    pair.key.* = 301;
        \\    pair.value.n = 42;
        \\    return if (key == 301) item.n else 0;
        \\}
    , "start", 42);
}

test "factory result pointers publish slices without a private output table" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Table(comptime K: type) type {
        \\    return struct {
        \\        const Entry = struct { slot: *K };
        \\        fn get(slots: []K) error{Missing}!Entry {
        \\            return .{ .slot = &slots[1] };
        \\        }
        \\    };
        \\}
        \\fn put(slots: [][]const u8, data: []const u8) void {
        \\    const entry = Table([]const u8).get(slots) catch return;
    ;
    const start =
        \\export fn start() u8 {
        \\    var slots = [_][]const u8{ "abc", "q" };
        \\    put(&slots, "x*!");
        \\    if (slots[0].len != 3 or slots[1].len != 2) return 3;
        \\    return slots[1][0];
        \\}
    ;
    const put = head ++ "entry.slot.* = data[1..]; }";
    try tests.checkSource(&s, put ++ start, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var tmp = [_]u8{data[0], 42}; entry.slot.* = &tmp; }" ++ start, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(put ++
        \\fn relay(slots: [][]const u8) void {
        \\    var buf = [_]u8{ 1, 42, 3 };
        \\    put(slots, &buf);
        \\}
        \\export fn start() u8 {
        \\    var slots = [_][]const u8{ "abc", "q" };
        \\    relay(&slots);
        \\    return slots[1][0];
        \\}
    , "start"));
}

test "void parameters leave captured record pointers in the first runtime slot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const R = struct { x: u8 };
        \\    const N = struct {
        \\        fn read(v: void, r: *R, comptime T: type) T {
        \\            _ = @as(void, v);
        \\            return r.x;
        \\        }
        \\    };
        \\    var r: R = .{ .x = 43 };
        \\    return N.read({}, &r, u8);
        \\}
    , "start", 43);
}

test "callback parameter and result types are checked even when unused" {
    const body =
        \\fn apply(comptime _: fn (void, u8) bool) u8 { return 42; }
        \\export fn start() u8 { return apply(f); }
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{
        "fn f(_: u8) bool { return false; }",
        "fn f(_: void, _: i8) bool { return false; }",
        "fn f(_: void, _: u8) u8 { return 1; }",
    }) |bad| try testing.expectError(error.TypeMismatch, s.compile(bad ++ "\n" ++ body, "start"));
}

test "a noreturn callback adopts the expected result only after its parameters match" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn apply(comptime f: fn (u8) void) u8 { return if (@TypeOf(f) == fn (u8) void) 42 else 0; }
        \\export fn start() u8 { return apply(stop); }
    ;
    try tests.checkSource(&s, "fn stop(_: u8) noreturn { unreachable; }\n" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin("fn stop(_: u16) noreturn { unreachable; }\n" ++ body, "start"));
    const c_stop = "fn stop(_: u8) callconv(.c) noreturn { unreachable; }\n";
    try testing.expectError(error.TypeMismatch, s.begin(c_stop ++ body, "start"));
    try tests.checkSource(&s, c_stop ++
        \\fn apply(comptime _: fn (u8) callconv(.c) u32) u8 { return 42; }
        \\export fn start() u8 { return apply(stop); }
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn done() void {}
        \\fn apply(comptime _: fn () noreturn) u8 { return 42; }
        \\export fn start() u8 { return apply(done); }
    , "start"));
}

test "a comptime callback checks named pointers, inferred context and supplied errors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Item = struct { n: usize };
        \\const Other = struct { n: usize };
        \\const Ctx = struct { count: usize };
        \\fn walk(ctx: anytype, comptime E: type, comptime cb: fn (*Item, @TypeOf(ctx)) E!void) E!void {
        \\    var item: Item = .{ .n = 13 };
        \\    try cb(&item, ctx);
        \\}
        \\fn add(item: *
    ;
    const tail =
        \\ {
        \\    if (item.n == 0) return error.Stop;
        \\    ctx.count += item.n;
        \\}
        \\export fn start() usize {
        \\    var ctx: Ctx = .{ .count = 29 };
        \\    walk(&ctx, error{Stop}, add) catch return 1;
        \\    return ctx.count;
        \\}
    ;
    try tests.checkSource(&s, head ++ "Item, ctx: *Ctx) error{Stop}!void" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other, ctx: *Ctx) error{Stop}!void" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Item, ctx: *Ctx) error{Stop, Extra}!void" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Item, ctx: *Ctx) anyerror!void" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "Item, ctx: *Ctx) !void" ++ tail, "start", 42);
}

test "generic writes recheck callback and error set edits across a void context" {
    const set = "const E = error{OutOfOrder};\n";
    const less = "fn less(_: void, a: u8, b: u8) bool { return a < b; }\n";
    const body =
        \\const cmp = less;
        \\fn update(comptime T: type, noalias x: *T, ctx: anytype, comptime before: fn (@TypeOf(ctx), T, T) bool, y: T) E!T {
        \\    if (before(ctx, y, x.*)) return error.OutOfOrder;
        \\    x.* = y;
        \\    return y;
        \\}
        \\export fn start() u8 {
        \\    var x: u8 = 12;
        \\    const first = update(u8, &x, {}, cmp, 42) catch return 1;
        \\    if (first != 42) return 2;
        \\    return update(u8, &x, {}, cmp, 7) catch return x;
        \\}
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, set ++ less ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(set ++ "fn less(_: u8, a: u8, b: u8) bool { return a < b; }\n" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("const E = error{Other};\n" ++ less ++ body, "start"));
    try tests.checkSource(&s, "const unrelated = 1;\n" ++ set ++ less ++ body, "start", 42);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "replay rechecks a generic borrow when the callee starts writing" {
    const caller = "export fn start() u8 { const x: u8 = 17; return get(u8, &x); }";
    const read = "fn get(comptime T: type, noalias p: *const T) T { return p.*; }";
    const write = "fn get(comptime T: type, noalias p: *T) T { p.* += 1; return p.*; }";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, read ++ caller, "start", 17);
    try testing.expectError(error.TypeMismatch, s.begin(write ++ caller, "start"));
    try tests.checkSource(&s, read ++ caller, "start", 17);
    try testing.expectEqual(2, s.committed.?.reused);
    try tests.checkSource(&s, write ++ "export fn start() u8 { var x: u8 = 17; const n = get(u8, &x); return n + x; }", "start", 36);
    try testing.expectEqual(0, s.committed.?.reused);
}

test "byte views cannot discard const, increase alignment or overrun the shorter borrow" {
    const head = "fn copy(comptime T: type, comptime U: type, a: ";
    const tail = ", b: *const U) void { const dst: []align(@alignOf(";
    const body =
        \\)) u8 = @ptrCast(a);
        \\    const src: []align(@alignOf(U)) const u8 = @ptrCast(b);
        \\    for (dst, src) |*x, *y| x.* = y.*;
        \\}
        \\export fn start() u8 { var x: u8 = 7; const y: u16 = 3; copy(u8, u16, &x, &y); return x; }
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*const T" ++ tail ++ "T" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*T" ++ tail ++ "U" ++ body, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "*T" ++ tail ++ "T" ++ body, "start"));
}

test "conditional pointer captures replace only matching bytes inside the borrowed range" {
    const source =
        \\fn replace(comptime T: type, slice: []T, match: T, replacement: T) void {
        \\    for (slice) |*e| {
        \\        if (e.* == match) e.* = replacement;
        \\    }
        \\}
        \\export fn start() u32 {
        \\    var bytes = [_]u8{ '-', 'a', '-', '-' };
        \\    const alias: []const u8 = &bytes;
        \\    replace(u8, bytes[
    ;
    const tail =
        \\], '-', '_');
        \\    return @as(u32, alias[0]) * 16777216 + @as(u32, alias[1]) * 65536 + @as(u32, alias[2]) * 256 + alias[3];
        \\}
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (.{ "0..4", "1..3", "1..2", "2..2", "4..4" }, .{ "_a__", "-a_-", "-a--", "-a--", "-a--" }) |range, expected| {
        try tests.checkSource(&s, source ++ range ++ tail, "start", std.mem.readInt(u32, expected, .big));
    }
}

test "indexed pointer captures see live aliases and preserve read-only access" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head =
        \\export fn start() u16 {
        \\    var a = [_]u16{ 300, 2, 3 };
        \\    const view: []const u16 = &a;
        \\    for (
    ;
    const tail =
        \\, 0..) |*x, i| {
        \\        if (i != 0) x.* += view[i - 1];
        \\    }
        \\    return view[2];
        \\}
    ;
    try tests.checkSource(&s, head ++ "&a" ++ tail, "start", 305);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "view" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "a" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "view) |*x| { if (x.* > 2) return x.*; } return 0; }", "start", 300);
}

test "conditional generic writes through paired byte views survive caller and callee edits" {
    const head =
        \\fn exchange(comptime T: type, noalias a: *T, noalias b: *T) void {
        \\    const left: []align(@alignOf(T)) u8 = @ptrCast(a);
        \\    const right: []align(@alignOf(T)) u8 = @ptrCast(b);
        \\    for (left, right) |*x, *y| {
        \\        const saved = x.*;
        \\        x.* = y.*;
        \\        y.* = saved
    ;
    const body =
        \\; } }
        \\fn order(x: u16, y: u16) u32 {
        \\    var a = x;
        \\    var b = y;
        \\    if (a > b) exchange(u16, &a, &b);
        \\    return @as(u32, a) * 65536 + b;
        \\}
        \\export fn start() u32 { return order(
    ;
    const swap = head ++ body;
    const changed = head ++ " ^ 1" ++ body;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, u32, usize }{
        .{ swap ++ "0x4567, 0x1234); }", 0x12344567, 0 },
        .{ swap ++ "0x1234, 0x4567); }", 0x12344567, 2 },
        .{ swap ++ "0x9876, 0x4321); }", 0x43219876, 2 },
        .{ changed ++ "0x9876, 0x4321); }", 0x43219977, 2 },
        .{ changed ++ "0x9876, 0x4321); }", 0x43219977, 3 },
    }) |case| {
        try tests.checkSource(&s, case[0], "start", case[1]);
        try testing.expectEqual(3, s.committed.?.units.count());
        try testing.expectEqual(case[2], s.committed.?.reused);
    }
}

test "anytype tuples forward both words of a runtime integer between scalar fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn read(args: anytype) u8 {
        \\    if (args[1] != 0x123456789abcdef0_1122334455667788) return 1;
        \\    return args[0] + args[2];
        \\}
        \\fn run(n: u128) u8 { return relay(.{ @as(u8, 13), n, @as(u8, 29) }); }
        \\export fn start() u8 { return run(0x123456789abcdef0_1122334455667788); }
    ;
    try tests.checkSource(&s, source ++ "\nfn relay(args: anytype) u8 { return read(args); }", "start", 42);
    try testing.expectError(error.RuntimeArgument, s.compile(source ++ "\nfn relay(comptime args: anytype) u8 { return read(args); }", "start"));
}

test "forward slices and a wide literal through inline tuple expansion across format edits" {
    const body =
        \\export fn start() u8 { return read(u8, fmt, "*9", 3); }
        \\fn read(comptime T: type, comptime pattern: []const u8, xs: []const T, n: T) T {
        \\    return pick(T, pattern, xs, .{ n, wide(18446744073709551615) }, n);
        \\}
        \\fn wide(x: anytype) @TypeOf(x) { return x; }
        \\fn first(comptime pattern: []const u8) comptime_int { return pattern[0]; }
        \\inline fn pick(comptime T: type, comptime pattern: []const u8, xs: []const T, args: anytype, bias: T) T {
        \\    if (args[1] != 18446744073709551615) return 0;
        \\    const key = first(pattern);
        \\    if (key == 'L') return xs[0] + args[0];
        \\    if (key == 'R') return xs[1] - bias;
        \\    @compileError("invalid pattern");
        \\}
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    const left = "const fmt = \"L\";\n" ++ body;
    const right = "const fmt = \"R\";\n" ++ body;
    for ([_]struct { [:0]const u8, u8 }{ .{ left, 45 }, .{ right, 54 } }) |case| {
        const image = try session.compile(case[0], "start");
        defer gpa.free(image);
        try testing.expectEqual(2, session.committed.?.units.count());
        if (tests.native) try tests.execute(image, .{ .exited = case[1] });
    }
    try testing.expectError(error.ComptimeError, session.compile("const fmt = \"X\";\n" ++ body, "start"));
    const recovered = try session.compile(right, "start");
    defer gpa.free(recovered);
    if (tests.native) try tests.execute(recovered, .{ .exited = 54 });
}

test "comptime byte slices specialize by content across named edits and replay" {
    const body =
        \\fn read(comptime fmt: []const u8) usize { return if (fmt[0] == 0) fmt.len + fmt[1] else @compileError("bad prefix"); }
        \\fn wrap(comptime fmt: []const u8) usize { return read(fmt); }
        \\export fn start() usize { return wrap("\x00A") + wrap(word); }
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    for ([_]struct { [:0]const u8, usize, usize }{
        .{ "const word = \"\\x00B\";\n" ++ body, 5, 0 },
        .{ "const word = \"\\x00A\";\n" ++ body, 3, 2 },
        .{ "const word = \"\\x00\\x41\";\n" ++ body, 3, 3 },
        .{ "const word = \"\\x00C\";\n" ++ body, 5, 2 },
    }) |case| {
        const image = try session.compile(case[0], "start");
        defer gpa.free(image);
        try testing.expectEqual(case[1], session.committed.?.units.count());
        try testing.expectEqual(case[2], session.committed.?.reused);
        var clean = Session.init(gpa);
        defer clean.deinit();
        const fresh = try clean.compile(case[0], "start");
        defer gpa.free(fresh);
        try testing.expectEqualSlices(u8, fresh, image);
    }
}

test "record factories forward optional byte captures across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Empty = Inner(7, "");
        \\fn Record(comptime name: ?[]const u8) type { return Inner(7, name); }
        \\fn Inner(comptime fallback: u8, comptime name: ?[]const u8) type {
        \\    return struct {
        \\        fn read() u8 {
        \\            if (name) |bytes| return if (bytes.len == 0) 3 else bytes[0];
        \\            return fallback;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (Record(null).read() != 7 or Empty.read() != 3) return 1;
        \\    return Current.read();
        \\}
    ;
    try tests.checkSource(&s, "const Current = Record(\"A\");\n" ++ body, "start", 'A');
    try tests.checkSource(&s, "const Current = Record(\"B\");\n" ++ body, "start", 'B');
    try tests.checkSource(&s, "const Current = Record(null);\n" ++ body, "start", 7);
    try tests.checkSource(&s, "const Current = Record(\"\");\n" ++ body, "start", 3);
}

test "contextual byte literals specialize by ordered content like strings" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { a: u8, b: u8 };
        \\fn read(comptime cs: []const u8) u8 { return cs[0] * 10 + cs[1]; }
        \\inline fn call(comptime opt: Options) u8 { return read(&.{ opt.a, opt.b }); }
        \\export fn start() u8 {
        \\    if (call(.{ .a = 2, .b = 7 }) != 27) return 1;
        \\    if (call(.{ .a = 7, .b = 2 }) != 72) return 2;
        \\    return read("\x02\x07");
        \\}
    , "start", 27);
    // start and two read instances: the string reuses the first literal.
    try testing.expectEqual(3, s.committed.?.units.count());
    try testing.expectError(error.RuntimeArgument, s.compile(
        \\fn read(comptime cs: []const u8) u8 { return cs[0]; }
        \\fn call(v: u8) u8 { return read(&.{v}); }
        \\export fn start() u8 { return call(3); }
    , "start"));
}

test "tuple argument evaluates the selected arm once between its neighbors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn mark(p: *u8, digit: u8) u32 { p.* = p.* * 10 + digit; return digit; }
        \\fn read(xs: anytype) u8 {
        \\    if (@TypeOf(xs[1]) != u32) return 99;
        \\    return @intCast(xs[1]);
        \\}
        \\fn run(flag: bool) u8 {
        \\    var n: u8 = 0;
        \\    const v = read(.{ mark(&n, 1), if (flag) mark(&n, 2) else mark(&n, 3), mark(&n, 4) });
        \\    if (v != (if (flag) @as(u8, 2) else @as(u8, 3))) return 0;
        \\    return n;
        \\}
        \\export fn start() u8 { return if (run(true) == 124) run(false) else 0; }
    , "start", 134);
}

test "inline iteration reads nested file tuple literals" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const pairs = .{ .{ "abc", "d" }, .{ "ef", "ghi" } };
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    inline for (pairs) |p| n += p[0].len * 10 + p[1].len;
        \\    return n;
        \\}
    , "start", 54);
}

test "file tuple blocks concatenate flattened row splats and bounded slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const cases = blk: {
        \\    const left: *const [3]u8 = &@splat('a');
        \\    const rows: [3][2]u8 = @splat("bc".*);
        \\    const flat: []const u8 = @ptrCast(&rows);
        \\    break :blk .{ .{ null, left ++ "d" }, .{ error.No, flat ++ left[0..2] } };
        \\};
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    inline for (cases) |pair| {
        \\        const str = pair[1];
        \\        n += str.len;
        \\        if (str.len == 8) n += str[1];
        \\    }
        \\    return n;
        \\}
    , "start", 111);
}

test "file comptime loops freeze concatenated strings for runtime iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const stems = .{ .{ "a", "bc" }, .{ "", "d" } };
        \\const table = blk: {
        \\    var list: []const []const u8 = &[_][]const u8{};
        \\    for (stems[0]) |a| {
        \\        for (stems[1]) |b| {
        \\            list = list ++ &[_][]const u8{a ++ b};
        \\        }
        \\    }
        \\    break :blk list;
        \\};
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    for (table) |str| n = n * 4 + (str[str.len - 1] - 'a');
        \\    return n;
        \\}
    , "start", 59);
}

test "named anytype field keeps a runtime choice of equal length strings" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(args: anytype) u8 {
        \\    if (@TypeOf(args.op) != *const [3:0]u8) return 0;
        \\    return args.op[1];
        \\}
        \\fn run(n: u8) u8 {
        \\    const op = switch (n) { 1 => "add", else => "orr" };
        \\    return read(.{ .op = op });
        \\}
        \\export fn start() u8 { return run(2) - run(1); }
    , "start", 14);
}

test "nested tuple switch keeps the selected string length and sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(n: u8) u8 {
        \\    const xs = .{if (n == 0) "" else switch (n) { 1 => "up", 2 => "down", else => "x" }};
        \\    if (@TypeOf(xs[0]) != [:0]const u8) return 99;
        \\    if (xs[0].len == 0) return 1;
        \\    return @as(u8, @intCast(xs[0].len)) + (xs[0][0] - 'a');
        \\}
        \\export fn start() u8 {
        \\    if (run(0) != 1 or run(1) != 22 or run(2) != 7) return 0;
        \\    return run(3);
        \\}
    , "start", 24);
}

test "inline tuples evaluate all elements once in argument order" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(
        \\fn first() u8 { return 2; }
        \\fn unused() u8 { return 9; }
        \\fn last() u8 { return 4; }
        \\fn after() u8 { return 1; }
        \\inline fn read(xs: anytype, n: u8) u8 {
        \\    if (xs.len != 4) return 99;
        \\    if (xs[1]) return xs[3] * 10 + xs[0] + xs[0] + n;
        \\    return 88;
        \\}
        \\export fn start() u8 { return read(.{ first(), true, unused(), last() }, after()); }
    , "start");
    defer gpa.free(image);
    const calls = session.committed.?.units.get("start").?.relocations;
    try testing.expectEqual(4, calls.len);
    for (calls, [_][]const u8{ "root.zig:first", "root.zig:unused", "root.zig:last", "root.zig:after" }) |call, expected| {
        try testing.expectEqualStrings(expected, call.target);
    }
    if (tests.native) try tests.execute(image, .{ .exited = 45 });
}

test "inline tuples preserve scalar types and static indices across forwarding" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    _ = try session.request("root.zig", null);
    try testing.expectEqual(null, try session.supply(
        \\inline fn equal(xs: anytype) bool { return xs[0] == xs[xs.len - 1]; }
        \\inline fn check(expected: anytype, actual: anytype) u8 {
        \\    const pair = .{ expected, actual };
        \\    return if (equal(pair)) 42 else 8;
        \\}
        \\export fn start(x: u16) u8 { return check(300, x); }
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try session.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    try testing.expectEqual(42, try job.input.execute(&.{300}, &.{}, scratch, 16));
    try testing.expectEqual(8, try job.input.execute(&.{44}, &.{}, scratch, 16));
}

test "a vector forcing expansion preserves earlier tuple slots and the trailing scalar" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn mix(t: anytype, comptime bias: u8, v: anytype, x: u8) u8 {
        \\    return @max(t[0], v[1]) + x + bias;
        \\}
        \\export fn start() u8 { return mix(.{ @as(u8, 7) }, 2, @Vector(2, u8){ 3, 31 }, 9); }
    , "start", 42);
    try tests.checkSource(&s,
        \\fn mix(t: anytype, v: anytype, x: u8) u8 {
        \\    const p = t[0];
        \\    p[1] = v[0];
        \\    return t[1] + x;
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 0, 1 };
        \\    const n = mix(.{ &a, @as(u8, 7) }, @Vector(2, u8){ 26, 31 }, 9);
        \\    return n + a[1];
        \\}
    , "start", 42);
}

test "computed optional scalar results preserve runtime and comptime arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Identity(comptime T: type) type { return T; }
        \\noinline fn pick(comptime T: type, x: T, comptime low: T) ?Identity(T) {
        \\    if (x < low) return null;
        \\    return @max(x, low);
        \\}
        \\export fn start() u8 {
        \\    if (pick(u8, 4, 5) != null) return 2;
        \\    return pick(u8, 42, 5) orelse 1;
        \\}
    , "start", 42);
}

test "nested comptime tuples keep mixed fields and row boundaries across edits" {
    const prefix =
        \\fn select(rows: anytype, key: u8) u8 {
        \\    if (rows.len != 3 or rows[2].len != 0) return 2;
        \\    if (!rows[0][2] or rows[1][2]) return 4;
        \\    if (@sizeOf(rows[0][3]) != 2 or @sizeOf(rows[1][3]) != 4) return 5;
        \\    if (rows[0][0][0] == key) return rows[0][1];
        \\    if (rows[1][0][0] == key) return rows[1][1];
        \\    return 0;
        \\}
        \\fn pass(comptime rows: anytype, key: u8) u8 { return select(rows, key); }
        \\fn run(key: u8) u8 {
        \\    return pass(.{ .{ "a", @as(u8, 86), true, u16 },
    ;
    const suffix =
        \\        .{} }, key);
        \\}
        \\export fn start() u8 { return run('a') - run('b'); }
    ;
    try checkRevisions(&.{
        .{ prefix ++ ".{ \"b\", 13, false, u32 }," ++ suffix, 73, 2, 0 },
        .{ prefix ++ ".{ \"c\", 13, false, u32 }," ++ suffix, 86, 2, 1 },
        .{ prefix ++ ".{ \"b\", 16, false, u32 }," ++ suffix, 70, 2, 1 },
    });
}

test "nested generic argument preserves a comptime @Tuple result beside runtime slots" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pair(x: u8, y: u8) @Tuple(&.{ u8, u8 }) { return .{ x, y }; }
        \\fn read(a: u8, rows: anytype, b: u8) u8 { return a + rows[0][0] - rows[0][1] - b; }
        \\export fn start() u8 {
        \\    const row = comptime pair(81, 9);
        \\    return read(4, .{row}, 3);
        \\}
    , "start", 73);
}

test "an anytype parameter retains a returned union's type and tag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { left: u8, right: u8 };
        \\fn make(b: bool) Item {
        \\    if (b) return .{ .left = 1 };
        \\    return .{ .right = 2 };
        \\}
        \\fn size(item: anytype) u8 {
        \\    if (@TypeOf(item) != Item) @compileError("wrong union");
        \\    return @intCast(@tagName(item).len);
        \\}
        \\export fn start() u8 { return size(make(true)) * 10 + size(make(false)); }
    , "start", 45);
}

test "an inferred tuple preserves a union's active scalar field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(args: anytype) u8 { return args[0].code; }
        \\export fn start() u8 {
        \\    const U = union(enum) { code: u8, f: f32 };
        \\    const u: U = .{ .code = 42 };
        \\    return read(.{u});
        \\}
    , "start", 42);
}

test "a tuple forwards a returned tagged union and the selected slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Item = union(enum) { text: []const u8, other };
        \\fn make(bytes: []const u8) Item { return .{ .text = bytes }; }
        \\export fn start() u8 {
        \\    const item = make("!\x09");
        \\    switch (item) {
        \\        .text => |bytes| return read(.{ item, bytes }),
        \\        .other => return 1,
        \\    }
        \\}
    ;
    try tests.checkSource(&s, source ++ "fn read(args: anytype) u8 { return args[0].text[0] + args[1][1]; }", "start", 42);
    try testing.expectError(error.RuntimeArgument, s.begin(source ++ "fn read(comptime args: anytype) u8 { return args[0].text[0]; }", "start"));
}

test "tuple snapshots a nested union payload and checks its declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const E = union(enum) { text: []const u8 };
        \\    const W = union(enum) { item: E };
    ;
    const body =
        \\    var e = Source{ .text = "aI" };
        \\    const row = .{W{ .item = e }};
        \\    e = Source{ .text = "ab" };
        \\    return row[0].item.text[1];
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "const Source = E;" ++ body, "start", 73);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "const Source = union(enum) { text: []const u8 };" ++ body, "start"));
}

test "nested tuple literals and returned tuples share a peer type across generic calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn put(ptr: anytype, v: u8) void { ptr.* = v; }
        \\fn fill(out: anytype, n: u8) void {
        \\    put(&out[0], 5);
        \\    put(&out[1], 6);
        \\    const child = &out[2];
        \\    put(&child[0], 7);
        \\    put(&child[1], n);
        \\}
        \\fn make(T: type, n: u8) T {
        \\    var x: T = undefined;
        \\    fill(&x, n);
        \\    return x;
        \\}
        \\fn combine(x: anytype, y: anytype) u8 {
        \\    const T = @TypeOf(x, y);
        \\    return inner(T, x, y);
        \\}
        \\fn inner(T: type, x: T, y: T) u8 {
        \\    return x[0] + x[1] * 2 + x[2][0] * 3 + y[2][1] * 4 + y[0];
        \\}
        \\export fn start() u8 {
        \\    const Nested = struct { u8, u8, struct { u8, u8 } };
        \\    const info = @typeInfo(Nested).@"struct";
        \\    if (info.field_attrs[2].defaultValue(info.field_types[2])) |_| return 1;
        \\    return combine(Nested{ 1, 2, .{ 3, 4 } }, make(Nested, 8));
        \\}
    , "start", 51);
}

test "nested tuple arguments check unused runtime fields and inner bounds" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller =
        \\fn use(x: u8) u8 { return read(.{ .{ "k", 76 }, .{ "v", x } }); }
        \\export fn start() u8 { return use(3); }
    ;
    try tests.checkSource(&s, "fn read(rows: anytype) u8 { return rows[0][1] - rows[1][1]; }\n" ++ caller, "start", 73);
    try testing.expectError(error.RuntimeArgument, s.compile("fn read(comptime rows: anytype) u8 { return rows[0][1]; }\n" ++ caller, "start"));
    try testing.expectError(error.IndexOutOfBounds, s.compile("fn read(rows: anytype) u8 { return rows[0][2]; }\n" ++ caller, "start"));
}

test "private tuples preserve void fields without consuming argument slots" {
    const source =
        \\fn read(xs: anytype, tail: u8) u8 {
        \\    const first: void = xs[0];
        \\    _ = first;
        \\    if (xs.len == 1) return tail;
        \\    return xs[1] - tail;
        \\}
        \\export fn start() u8 {
        \\    return read(.{{}}, 5) + read(.{ {}, @as(u8, 40) }, 3);
        \\}
    ;
    try checkRevisions(&.{.{ source, 42, 3, 0 }});
}

test "private tuples forward runtime slots and specialize by shape, type and literal" {
    const body =
        \\fn pick(a: i32, xs: anytype, b: i32) i32 {
        \\    if (xs.len == 3) return a - b + xs[0] + xs[1] + 3;
        \\    return a - b + xs[0] + xs[1] + 2;
        \\}
        \\fn pass(xs: anytype) i32 { return pick(20, xs, 3); }
        \\export fn start() i32 { return pass(.{
    ;
    const a = body ++ "@as(i16, -4), 6 }); }";
    const b = body ++ "@as(i16, -2), 6 }); }";
    try checkRevisions(&.{
        .{ a, 21, 3, 0 },
        .{ b, 23, 3, 2 },
        .{ b, 23, 3, 3 },
        .{ body ++ "@as(i16, -2), 9 }); }", 26, 3, 0 },
        .{ body ++ "@as(i32, -2), 9 }); }", 26, 3, 0 },
        .{ body ++ "@as(i32, -2), 9, true }); }", 27, 3, 0 },
    });
}

test "private tuples forward byte slices and reuse code across length edits" {
    const body =
        \\fn pick(xs: anytype, i: usize) usize { return xs[0] + xs[1].len + xs[1][i] + xs[2]; }
        \\fn pass(xs: anytype) usize { return pick(xs, 1); }
        \\fn run(s: []const u8) usize { return pass(.{ @as(usize, 2), s, 7 }); }
        \\export fn start() usize { return run(
    ;
    const a = body ++ "\"cat\"); }";
    const b = body ++ "\"horse\"); }";
    try checkRevisions(&.{
        .{ a, 109, 4, 0 },
        .{ b, 125, 4, 3 },
        .{ b, 125, 4, 4 },
    });
}

test "only empty array pointers can strengthen alignment through a tuple" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn size(t: anytype) u8 {
        \\    const p = t[0];
        \\    const x: []align(4) const u8 = p;
        \\    return @intCast(x.len);
        \\}
        \\export fn start() u8 { return size(.{
    ;
    try tests.checkSource(&s, prefix ++ "\"\"}); }", "start", 0);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "\"a\"}); }", "start"));
    try tests.checkSource(&s, prefix ++ "\"\"}); }", "start", 0);
}

test "factory methods return pointers to aligned slice descriptors through error unions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Pool = struct { const Error = error{Full}; };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        items:
    ;
    const body =
        \\,
        \\        fn at(self: *Self) *T { return &self.items[0]; }
        \\        fn get(self: *Self, fail: bool) Pool.Error!*T {
        \\            if (fail) return error.Full;
    ;
    const tail =
        \\        }
        \\        fn put(self: *Self, item: T, fail: bool) Pool.Error!void {
        \\            const slot = try self.get(fail);
        \\            slot.* = item;
        \\        }
        \\    };
        \\}
        \\fn run(comptime T: type, bytes: T) u8 {
        \\    var rows: [1]T = undefined;
        \\    var box: Box(T) = .{ .items = &rows };
        \\    box.put(bytes, false) catch return 1;
        \\    box.put(bytes, true) catch return rows[0][0];
        \\    return 2;
        \\}
        \\export fn start() u8 {
        \\    var bytes: [1]u8 align(16) = .{42};
        \\    return run([]align(16) u8, &bytes);
        \\}
    ;
    const mutable = head ++ " []T" ++ body;
    const direct = " return &self.items[0];" ++ tail;
    try tests.checkSource(&s, mutable ++ " return self.at();" ++ tail, "start", 42);
    try tests.checkSource(&s, mutable ++ direct, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " []const T" ++ body ++ direct, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(mutable ++ " var temp: [1]T = undefined; _ = self; return &temp[0];" ++ tail, "start"));
}

test "factory methods return pointer slots through error unions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        items: []
    ;
    const body =
        \\,
        \\        fn put(self: *Self, value: T) error{Full}!void {
        \\            const slot = try self.add();
        \\            slot.* = value;
        \\        }
        \\        fn add(self: *Self) error{Full}!*T {
        \\            if (self.items.len == 0) return error.Full;
        \\            return self.last();
        \\        }
        \\        fn last(self: *Self) *T { return &self.items[self.items.len - 1]; }
        \\    };
        \\}
    ;
    const run =
        \\export fn start() u8 {
        \\    var x: u64 = 11;
        \\    var y: u64 = 31;
        \\    var slots = [_]*u64{ &x, &x };
        \\    var list = List(*u64){ .items = &slots };
        \\    list.put(&y) catch return 1;
        \\    if (slots[0] != &x) return 2;
        \\    return @intCast(slots[0].* + slots[1].*);
        \\}
    ;
    try tests.checkSource(&s, head ++ "T" ++ body ++ run, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const T" ++ body ++ run, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "T" ++ body ++
        \\fn leak(slots: []*u64) void {
        \\    var list = List(*u64){ .items = slots };
        \\    var x: u64 = 31;
        \\    list.put(&x) catch unreachable;
        \\}
        \\export fn start() u8 {
        \\    var y: u64 = 11;
        \\    var slots = [_]*u64{&y};
        \\    leak(&slots);
        \\    return @intCast(slots[0].*);
        \\}
    , "start"));
}

test "a factory returns an optional captured pointer from a slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        fn pop(self: *@This()) ?T {
        \\            if (self.items.len == 0) return null;
        \\            const value = self.items[self.items.len - 1];
        \\            self.items.len -= 1;
        \\            return value;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var x: u8 = 42;
        \\    var slots = [_]*u8{&x};
        \\    var list = List(*u8){ .items = &slots };
        \\    const p = list.pop() orelse return 1;
        \\    if (list.pop() != null) return 2;
        \\    return p.*;
        \\}
    , "start", 42);
}

test "factory methods return scalar slice element pointers through error unions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        items: []
    ;
    const body =
        \\,
        \\        fn add(self: *Self) error{Full}!*T {
        \\            if (self.items.len == 0) return error.Full;
        \\            return self.last();
        \\        }
        \\        fn last(self: *Self) *T { return &self.items[self.items.len - 1]; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var a =
    ;
    const call = " var list: List(bool) = .{ .items = &a }; const p = list.add() catch unreachable; p.* = true;";
    const good = body ++ " [_]bool{false,false};" ++ call ++ " return @intFromBool(a[1]); }";
    try tests.checkSource(&s, head ++ "T" ++ good, "start", 1);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "const T" ++ good, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "u8" ++ body ++ " [_]u8{0,0};" ++ call ++ " return a[1]; }", "start"));
}

test "anytype record pointers keep alignment through a second parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const S = extern struct { n: u16 };
        \\fn read(a: anytype, b: @TypeOf(a)) u16 { return a.n + b.n; }
        \\fn weak(p: *align(1) const S, q: *const S) u16 { return read(
    ;
    const tail =
        \\); }
        \\export fn start() u16 {
        \\    const a = S{ .n = 13 };
        \\    const b = S{ .n = 29 };
        \\    return weak(&a, &b);
        \\}
    ;
    try tests.checkSource(&s, head ++ "p, q" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "p, p) + read(q, q" ++ tail, "start", 84);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "q, p" ++ tail, "start"));
}

test "generic pointer arguments retain explicit alignment and enum identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const read =
        \\fn read(comptime T: type, p: *align(@alignOf(u32)) const T) T { return p.*; }
        \\export fn start() u8 { var b: u8 align(
    ;
    const call = ") = 42; return read(u8, &b); }";
    try tests.checkSource(&s, read ++ "4" ++ call, "start", 42);
    try tests.checkSource(&s, read ++ "8" ++ call, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(read ++ "1" ++ call, "start"));

    const enums =
        \\const E = enum(u8) { ok = 42 };
        \\const F = enum(u8) { ok = 42 };
        \\fn read(comptime T: type, p: *align(4) const T) u8 { return @intFromEnum(p.*); }
        \\export fn start() u8 { var b: E align(
    ;
    try tests.checkSource(&s, enums ++ "4) = .ok; return read(E, &b); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(enums ++ "1) = .ok; return read(E, &b); }", "start"));
    try testing.expectError(error.TypeMismatch, s.compile(enums ++ "4) = .ok; return read(F, &b); }", "start"));
}

test "factory parameters retain slice alignment and sentinel requirements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const factory =
        \\fn F(comptime T: type) type {
        \\    return struct { fn get(x: T) u8 { return x[1]; } };
        \\}
    ;
    const aligned = " = [_]u8{97,98}; return F([]align(4) const u8).get(&b); }";
    const start = factory ++ "export fn start() u8 { const b";
    try tests.checkSource(&s, start ++ " align(4)" ++ aligned, "start", 98);
    try testing.expectError(error.TypeMismatch, s.compile(start ++ aligned, "start"));
    const terminated = factory ++ "export fn start() u8 { return F([:0]const u8).get(";
    try tests.checkSource(&s, terminated ++ "\"ab\"); }", "start", 98);
    try testing.expectError(error.TypeMismatch, s.compile(terminated ++ "&[_:7]u8{97,98}); }", "start"));
}

test "replay distinguishes a global array pointer from its backing array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const read = "; export fn start() u8 { const x: []const u8 = a; return x[0]; }";
    try tests.checkSource(&s, "const a = &[_]u8{42}" ++ read, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile("const a = [_]u8{42}" ++ read, "start"));
    try tests.checkSource(&s, "const a = &[_]u8{43}" ++ read, "start", 43);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "a factory method distinguishes an absent result from a present null integer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        fn init(items: []T) @This() { return .{ .items = items }; }
        \\        fn at(self: @This(), n: usize) ?T {
        \\            if (n >= self.items.len) return null;
        \\            return self.items[n];
        \\        }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    var a = [_]?u32{ null, 42, 0, 0xffffffff };
        \\    const list = List(?u32).init(&a);
        \\    if (list.at(4) != null) return 2;
        \\    if (list.at(0).? != null) return 1;
        \\    if (list.at(2).?.? != 0) return 3;
        \\    if (list.at(3).?.? != 0xffffffff) return 4;
        \\    return list.at(1).?.?;
        \\}
    , "start", 42);
}

test "a factory returns a fallible pointer to an optional integer element" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        fn init(items: []T) @This() { return .{ .items = items }; }
        \\        fn at(self: @This(), i: usize) error{Bad}!*T {
        \\            if (i >= self.items.len) return error.Bad;
        \\            return &self.items[i];
        \\        }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    var a = [_]?u32{ 9, null };
        \\    const list = List(?u32).init(&a);
        \\    const ptr = list.at(1) catch return 1;
        \\    ptr.* = 33;
        \\    return a[0].? + a[1].?;
        \\}
    , "start", 42);
}

test "reflecting a slice of optional integers preserves its pointer attributes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn View(comptime T: type) type {
        \\    const info = @typeInfo(T).pointer;
        \\    return @Pointer(.slice, info.attrs, info.child, null);
        \\}
        \\fn identity(x: anytype) View(@TypeOf(x)) { return x; }
        \\fn read(memory: anytype) usize {
        \\    const p = @typeInfo(@TypeOf(memory)).pointer;
        \\    if (p.size != .slice or p.child != ?u32) @compileError("wrong child");
        \\    if (!p.attrs.@"const") @compileError("expected const");
        \\    return p.attrs.@"align".? + memory.len;
        \\}
        \\export fn start() usize {
        \\    var a = [_]?u32{ null, 42 };
        \\    return forward(?u32, &a);
        \\}
        \\fn pass(comptime T: type, x: []T) error{Bad}![]align(@alignOf(T)) T {
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(x.ptr);
        \\    return ptr[0..x.len];
        \\}
        \\fn forward(comptime T: type, a: []T) usize {
        \\    const natural: []T = pass(T, a) catch unreachable;
        \\    const view: []align(1)
    ;
    const tail = " ?u32 = natural; return read(identity(view)); }";
    try tests.checkSource(&s, head ++ " const" ++ tail, "start", 3);
    try testing.expectError(error.ComptimeError, s.begin(head ++ tail, "start"));
    try testing.expectEqualStrings("expected const", s.diagnostic.?.reason.lowering);
}

test "a factory passes optional integer elements to an inferred slice parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(items: anytype) u32 {
        \\    if (items[0] != null) return 1;
        \\    return items[1].?;
        \\}
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        fn init(items: []T) @This() { return .{ .items = items }; }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    var a = [_]?u32{ null, 42 };
        \\    const list = List(?u32).init(&a);
        \\    return read(list.items);
        \\}
    , "start", 42);
}

test "a tuple carries the array pointer payload of a fallible call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(p: *[2]u32) error{Bad}!*[2]u32 { return p; }
        \\fn write(args: anytype) void { args[1][1] = args[0]; }
        \\fn check(result: anytype, n: u32) void {
        \\    if (result) |ptr| write(.{ n, ptr }) else |_| {}
        \\}
        \\export fn start() u32 {
        \\    var a = [_]u32{ 7, 11 };
        \\    check(get(&a), 35);
        \\    return a[0] + a[1];
        \\}
    , "start", 42);
}

test "tuple forwarding preserves byte array pointer types and aliases" {
    var session = Session.init(testing.allocator);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn pick(xs: anytype) u8 {
        \\    const p = xs[0];
        \\    if (!@typeInfo(@TypeOf(p)).pointer.attrs.@"const") p[1] = 40;
        \\    const bytes: []const u8 = p;
        \\    return bytes[1];
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 0, 1 };
        \\    const b = [_]u8{ 0, 2 };
        \\    if (pick(.{&a}) != 40) return 99;
        \\    return a[1] + pick(.{&b});
        \\}
    , "start", 42);
}

test "inline tuple forwarding keeps mutable and const slice instances distinct" {
    try checkRevisions(&.{.{
        \\fn head(s: []const u8) usize { return s[0] + s.len; }
        \\fn forward(xs: anytype) usize { return head(xs[0]); }
        \\inline fn bridge(xs: anytype) usize { return forward(xs); }
        \\fn mix(s: []u8, t: []const u8) usize { return bridge(.{s}) + bridge(.{t}); }
        \\export fn start() usize { var a = [_]u8{9, 23}; return mix(&a, "ok"); }
        ,
        124,
        5,
        0,
    }});
}

test "forwarded tuples preserve incomplete pointer identity and access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Handle = opaque {};
        \\const Other = opaque {};
        \\fn use(p: *Handle) u8 { return @truncate(@intFromPtr(p)); }
        \\fn read(xs: anytype) u8 { return use(xs[0]); }
        \\fn pass(xs: anytype) u8 { return read(xs); }
    ;
    const tail =
        \\export fn start() u8 {
        \\    const p = open() catch return 1;
        \\    return pass(.{p});
        \\}
    ;
    try tests.checkSource(&s, head ++ "fn open() error{Busy}!*Handle { return @ptrFromInt(42); }" ++ tail, "start", 42);
    inline for (.{ "*const Handle", "*Other" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(head ++ "fn open() error{Busy}!" ++ ty ++ " { return @ptrFromInt(42); }" ++ tail, "start"));
    }
}

test "forwarded tuples preserve pointer types, nulls and caller borrows" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(xs: anytype) u8 {
        \\    if (@FieldType(@TypeOf(xs), "1") != [*c]u8 or @FieldType(@TypeOf(xs), "2") != ?*u8) return 1;
        \\    if (xs[0] != xs[2].? or xs[1] != null or xs[3] != null) return 0;
        \\    return xs[0].*;
        \\}
        \\fn pass(xs: anytype) u8 { return read(xs); }
        \\fn check(p: *u8, c: [*c]u8, q: ?*u8, absent: ?*u8) u8 {
        \\    const xs = .{ p, c, q, absent };
        \\    return pass(xs);
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 42;
        \\    return check(&n, null, &n, null);
        \\}
    , "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn read(xs: anytype) []const u8 { const p = xs[0]; return p[0..1]; }
        \\fn pass(xs: anytype) []const u8 { return read(xs); }
        \\fn escape() []const u8 { const n = [_]u8{42}; const a: []const u8 = &n; return pass(.{a.ptr}); }
        \\export fn start() usize { return escape().len; }
    , "start"));
}

test "inferred tuple arguments preserve integer slice width and signedness" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn read(args: anytype) i16 { return args[0][1] + args[1]; }
        \\export fn start() u8 {
        \\    const words = [_]i16{ 7, -300 };
        \\    const view: []const i16 = &words;
        \\    return @intCast(read(.{ view, @as(i16, 342) }));
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "storing through a returned many pointer publishes the slice argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        fn base(rows: []T) [*]T { return rows.ptr; }
        \\        fn set(rows: []T, key: T) void { base(rows)[1] = key; }
        \\    };
        \\}
        \\fn put(xs: [][]const u8) void {
    ;
    const tail =
        \\}
        \\export fn start() usize {
        \\    var xs = [2][]const u8{ "a", "b" };
        \\    put(&xs);
        \\    return xs[1].len;
        \\}
    ;
    try tests.checkSource(&s, head ++ "Table([]const u8).set(xs, \"hello\");" ++ tail, "start", 5);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var tmp = [_]u8{17}; tmp[0] += 1; Table([]const u8).set(xs, &tmp);" ++ tail, "start"));
}

test "anytype preserves writable access to a slice descriptor with const bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn replace(p: anytype) void {
        \\    if (@typeInfo(@TypeOf(p)).pointer.attrs.@"const") return;
        \\    p.* = "world!";
        \\}
        \\fn pick(xs: [][]const u8) void { replace(&xs[0]); }
        \\export fn start() usize {
        \\    var xs = [1][]const u8{"hello"};
        \\    pick(&xs);
        \\    return xs[0].len;
        \\}
    , "start", 6);
}

test "a tuple forwards factory members outside their declaring specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Entry = struct { tag: T };
        \\        fn entry(x: T) Entry { return .{ .tag = x }; }
        \\    };
        \\}
        \\fn read(v: anytype) u8 { return @intCast(v.tag); }
        \\fn pass(args: anytype) u8 { return read(args[0]); }
        \\export fn start() u8 {
        \\    return pass(.{Table(u8).entry(19)}) + pass(.{Table(u16).entry(23)});
        \\}
    , "start", 42);
}

test "a direct tuple call tracks the backing of a returned record across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var saved: usize = 0;
        \\var global: u8 = 42;
        \\const Owner = struct { x: u8 };
        \\const Entry = struct { value: *u8 };
        \\fn get(owner: *Owner) error{Missing}!Entry {
        \\    if (owner.x == 0) return error.Missing;
    ;
    const tail =
        \\}
        \\fn read(args: anytype) u8 {
        \\    saved = @intFromPtr(args[0].value);
        \\    return args[0].value.*;
        \\}
        \\export fn start() u8 {
        \\    var unrelated: u8 = 10;
        \\    saved = @intFromPtr(&unrelated);
        \\    var owner: Owner = .{ .x = 9 };
        \\    const e = get(&owner) catch return 0;
        \\    return read(.{e});
        \\}
    ;
    const safe = head ++ "return .{ .value = &global };" ++ tail;
    try tests.checkSource(&s, safe, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "return .{ .value = &owner.x };" ++ tail, "start"));
    try tests.checkSource(&s, safe, "start", 42);
}

test "direct callback tuples preserve optional opaque handles and writable arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Handle = struct { userdata: ?*anyopaque, table: *const u8 };
        \\const State = enum(u32) { unset, set };
        \\const Other = enum(u32) { unset, set };
        \\fn notify(io: Handle, n: *usize, state: *State) void {
        \\    if (io.userdata != null) return;
        \\    n.* += io.table.*;
        \\    state.* = .set;
        \\}
        \\fn invoke(comptime f: anytype, args: anytype) u8 {
        \\    @call(.auto, f, args);
        \\    return 1;
        \\}
        \\inline fn run(comptime f: anytype, args: anytype, bytes: []u8) u8 {
        \\    const Args = @TypeOf(args);
        \\    const Packet = struct {
        \\        args: Args,
        \\        count: u32,
        \\        fn entry(raw: usize) callconv(.c) u8 {
        \\            const self = @as(*@This(), @ptrFromInt(raw));
        \\            return invoke(f, self.args);
        \\        }
        \\    };
        \\    if (@offsetOf(Packet, "count") != 32 or @sizeOf(Packet) != 40) return 0;
        \\    const p: *Packet = @ptrCast(@alignCast(&bytes[0]));
        \\    p.* = .{ .args = args, .count = 2 };
        \\    return Packet.entry(@intFromPtr(p));
        \\}
        \\const inc: u8 = 7;
        \\fn execute(io: Handle, out: *
    ;
    const body =
        \\) usize {
        \\    var n: usize = 35;
        \\    var bytes: [40]u8 align(8) = undefined;
        \\    if (run(notify, .{ io, &n, out }, &bytes) != 1) return 0;
        \\    return n;
        \\}
        \\export fn start() usize {
        \\    var state:
    ;
    const tail =
        \\ = .unset;
        \\    const n = execute(.{ .userdata = null, .table = &inc }, &state);
        \\    return if (state == .set) n else 0;
        \\}
    ;
    const valid = head ++ "State" ++ body ++ "State" ++ tail;
    try tests.checkSource(&s, valid, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ body ++ "Other" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const State" ++ body ++ "State" ++ tail, "start"));
    try tests.checkSource(&s, valid, "start", 42);
}

test "direct tuple calls cannot publish a local opaque context" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var sink: ?*anyopaque = null;
        \\const Handle = struct { ctx: ?*anyopaque };
        \\fn use(args: anytype) u8 {
    ;
    const tail =
        \\    return if (args[0].ctx != null) 42 else 0;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 3;
        \\    const handle = Handle{ .ctx = &n };
        \\    return use(.{handle});
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "sink = args[0].ctx;" ++ tail, "start"));
}

test "a direct tuple call lends a mutable slice of records without letting it escape" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var saved: usize = 0;
        \\const Entry = extern struct { value: u32 };
        \\const Queue = struct { items: []Entry };
        \\fn read(args: anytype) u32 {
    ;
    const tail =
        \\    return args[0].items[0].value;
        \\}
        \\export fn start() u32 {
        \\    var entries = [_]Entry{.{ .value = 42 }};
        \\    const q = Queue{ .items = &entries };
        \\    return read(.{q});
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = @intFromPtr(args[0].items.ptr);" ++ tail, "start"));
    try tests.checkSource(&s, head ++ tail, "start", 42);
}

test "a direct tuple call preserves single and many pointer union payloads" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Handle = union(enum) { list: [*]u32, ptr: *u32 };
        \\const View = struct { handle: Handle, data: []u8 };
        \\fn read(args: anytype) u32 {
        \\    return switch (args[0].handle) { .list => |p| p[1], .ptr => |p| p.* };
        \\}
        \\export fn start() u32 {
        \\    var items = [_]u32{ 17, 25 };
        \\    const a = View{ .handle = .{ .list = &items }, .data = &.{} };
        \\    const b = View{ .handle = .{ .ptr = &items[0] }, .data = &.{} };
        \\    return read(.{a}) + read(.{b});
        \\}
    , "start", 42);
}

test "a direct tuple call reflects many pointers in a fallible record capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = packed struct(u16) { lo: u8, hi: u8 };
        \\const Entry = extern struct { n: u32 };
        \\const View = struct { items: [*]Entry, flags: ?[*]Flags, bytes: []u8 };
        \\fn inspect(x: anytype, comptime size: usize) void {
        \\    const P = @typeInfo(@TypeOf(x)).pointer;
        \\    if (P.size != .many or @sizeOf(P.child) != size) @compileError("wrong pointer type");
        \\}
        \\fn read(args: anytype) void {
        \\    inspect(args[0].items, 4);
        \\    if (args[0].flags) |f| inspect(f, 2);
        \\}
        \\fn get() error{Missing}!View { return error.Missing; }
        \\fn check(result: anytype) u8 {
        \\    if (result) |v| read(.{v}) else |err| return if (err == error.Missing) 42 else 0;
        \\    return 0;
        \\}
        \\export fn start() u8 { return check(get()); }
    , "start", 42);
}

test "a direct tuple call lends a record's pointer without letting it escape" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var sink: *u8 = undefined;
        \\const Entry = struct { value: *u8 };
        \\fn read(args: anytype) u8 {
    ;
    const tail =
        \\}
        \\export fn start() u8 {
        \\    var x: u8 = 42;
        \\    const e = Entry{ .value = &x };
        \\    return read(.{e});
        \\}
    ;
    const read = head ++ "return args[0].value.*;" ++ tail;
    try tests.checkSource(&s, read, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "sink = args[0].value; return 42;" ++ tail, "start"));
    try tests.checkSource(&s, read, "start", 42);
}

test "tuple slices count both words and preserve caller borrows through forwarding" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix =
        \\fn read(n: usize, xs: anytype) usize { return n + xs[10].len + xs[10][0]; }
        \\fn run(a: []const u8, b: []const u8) usize { return read(4, .{ a, a, a, a, a, a, a, a, true, false,
    ;
    const suffix = " }); } export fn start() usize { return run(\"xx\", \"cat\"); }";
    try tests.checkSource(&s, prefix ++ "b" ++ suffix, "start", 106);
    try tests.checkSource(&s, prefix ++ "b }); } export fn start() usize { return run(\"xx\", \"\"); }", "start", error.OutOfBounds);
    try testing.expectError(error.UnsupportedSignature, s.begin(prefix ++ "b" ++ tests.repeat(", a", 22) ++ suffix, "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin(prefix ++ "b" ++ tests.repeat(", a", 21) ++ ", true, b" ++ suffix, "start"));

    const get =
        \\fn read(xs: anytype) []const u8 { return xs[0]; }
        \\inline fn pass(xs: anytype) []const u8 { return read(xs); }
        \\fn get() []const u8 { const a = [_]u8{9}; const xs: []const u8 = &a; return
    ;
    inline for (.{ "read", "pass" }) |callee| {
        try testing.expectError(error.UnsupportedBody, s.begin(get ++ " " ++ callee ++ "(.{xs}); } export fn start() usize { return get().len; }", "start"));
    }
}

test "expanded pointer slice loans recheck publication through a copied context" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var saved: usize = 0;
        \\const Handle = struct {
        \\    ctx: *anyopaque,
        \\    get: *const fn (*anyopaque) u8,
        \\    inline fn select(h: Handle, items: anytype, n: usize) error{Bad}!@TypeOf(items) {
        \\        if (h.get(h.ctx) != n) return error.Bad;
    ;
    const body =
        \\        return items[0..n];
        \\    }
        \\    inline fn fits(h: Handle, items: anytype) bool {
        \\        return items.len == h.get(h.ctx);
        \\    }
        \\    inline fn add(h: Handle, items: anytype) void {
        \\        items[0].* += h.get(h.ctx);
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var count: u8 = 1;
        \\    const h = Handle{ .ctx = &count, .get = read };
        \\    var value: u8 = 41;
        \\    var slots = [_]*u8{ &value, &count };
        \\    const items: []*u8 = &slots;
        \\    const out = h.select(items, 1) catch return 0;
        \\    if (!h.fits(out)) return 0;
        \\    h.add(out);
        \\    return value;
        \\}
        \\fn read(ctx: *anyopaque) u8 {
        \\    const n: *u8 = @ptrCast(ctx);
    ;
    const tail = "return n.*; }";
    try tests.checkSource(&s, head ++ body ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ body ++ "saved = @intFromPtr(n);" ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = @intFromPtr(items.ptr);" ++ body ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = @intFromPtr(items[0]);" ++ body ++ tail, "start"));
    try tests.checkSource(&s, head ++ body ++ tail, "start", 42);
}

test "expanded slice result with a copied handle and local tuple checks publication on edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var saved: usize = 0;
        \\var count: u8 = 0;
        \\const Handle = struct { ctx: *anyopaque };
        \\export fn start() u8 {
        \\    var a = [_]u8{ 7, 9 };
        \\    const h = Handle{ .ctx = &count };
        \\    const bytes = forward(h, .{&a}) catch return 0;
        \\    return bytes[0];
        \\}
        \\inline fn forward(h: Handle, args: anytype) error{Invalid}![]const u8 {
        \\    return select(h, args);
        \\}
        \\fn read(h: Handle) u8 {
        \\    const n: *u8 = @ptrCast(h.ctx);
        \\    return n.*;
        \\}
        \\inline fn select(h: Handle, args: anytype) error{Invalid}![]const u8 {
        \\    if (args[0][1] == read(h)) return error.Invalid;
    ;
    const tail = "return \"Z\"; }";
    try tests.checkSource(&s, head ++ tail, "start", 'Z');
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = @intFromPtr(args[0]);" ++ tail, "start"));
}

test "forwarded fallible slice can read a local tuple without returning it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var output = [_]u8{ 42, 17 };
        \\export fn start() u8 {
        \\    const bytes = make(7) catch return 0;
        \\    _ = make(9) catch return bytes[0];
        \\    return 1;
        \\}
        \\fn make(n: u8) ![]u8 {
        \\    var a = [_]u8{ n, 9 };
        \\    return forward(.{a[0..]});
        \\}
        \\fn forward(args: anytype) error{Invalid}![]u8 {
        \\    return select(args);
        \\}
        \\fn select(args: anytype) error{Invalid}![]u8 {
        \\    if (args[0][0] == args[0][1]) return error.Invalid;
    ;
    try tests.checkSource(&s, head ++ "return &output; }", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.compile(head ++ "return args[0]; }", "start"));
    const through_call = head ++
        \\    return pick(args[0]);
        \\}
        \\fn pick(bytes: []u8) error{Invalid}![]u8 {
        \\    if (bytes.len == 0) return error.Invalid;
    ;
    try tests.checkSource(&s, through_call ++ "return &output; }", "start", 42);
    try testing.expectError(error.UnsupportedBody, s.compile(through_call ++ "return bytes; }", "start"));
}

test "expanded fallible record checks byte loans across loop iterations and edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Handle = struct { ctx: *anyopaque };
        \\const Item = struct { value: u32 };
        \\var count: u8 = 5;
        \\var saved: usize = 0;
        \\fn read(h: Handle) u8 {
        \\    const n: *u8 = @ptrCast(h.ctx);
        \\    return n.*;
        \\}
        \\export fn start() u32 { return run(.{ .ctx = &count }); }
        \\fn run(h: Handle) u32 {
        \\    var bytes = [_]u8{ 5, 9 };
        \\    var sum: u32 = 0;
        \\    for (0..2) |i| {
        \\        if (make(h, bytes[i..])) |item| {
        \\            sum += item.value;
        \\        } else |err| {
        \\            if (err == error.Denied) sum += 20;
        \\        }
        \\    }
        \\    return sum;
        \\}
        \\inline fn make(h: Handle, bytes: []const u8) error{Denied}!Item {
        \\    if (bytes[0] == read(h)) return error.Denied;
    ;
    const tail = "return .{ .value = bytes[0] }; }";
    try tests.checkSource(&s, head ++ tail, "start", 29);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "saved = @intFromPtr(bytes.ptr);" ++ tail, "start"));
}

test "comptime forwarding binds tuple words after all parameters" {
    try checkRevisions(&.{.{
        \\fn pick(xs: anytype, n: u8) u8 {
        \\    if (xs[0]) return xs[1] + xs[2] + n;
        \\    @compileError("bad flag");
        \\}
        \\fn pass(xs: anytype) u8 { return pick(xs, 3); }
        \\export fn start() u8 { return comptime pass(.{ true, 4, @as(u8, 35) }); }
        ,
        42,
        1,
        0,
    }});
}

test "tuple boundaries distinguish instances with identical flattened fields" {
    const body = "fn count(x: anytype, y: anytype) usize { return 10 * x.len + y.len; }\n";
    try checkRevisions(&.{
        .{ body ++ "export fn start() usize { return count(.{}, .{ 4, 5 }); }", 2, 2, 0 },
        .{ body ++ "export fn start() usize { return count(.{4}, .{5}); }", 11, 2, 0 },
        .{ body ++ "export fn start() usize { return count(.{ 4, 5 }, .{}); }", 20, 2, 0 },
    });
}

test "private tuple slots include adjacent parameters and evaluate unused fields once" {
    const prefix =
        \\fn first() u8 { return 2; }
        \\fn unused() u8 { return 9; }
        \\fn last() u8 { return 4; }
        \\fn after() u8 { return 1; }
        \\fn read(xs: anytype, n: u8) u8 { return xs[20] * 10 + xs[0] + xs[0] + n; }
        \\fn run(x: u8) u8 { return read(.{ first(), 3, unused(), x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, last(),
    ;
    const suffix = " }, after()); } export fn start() u8 { return run(7); }";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(prefix ++ suffix, "start");
    defer gpa.free(image);
    const calls = session.committed.?.units.get("root.zig:run").?.relocations;
    try testing.expectEqual(5, calls.len);
    for (calls[0..4], [_][]const u8{ "root.zig:first", "root.zig:unused", "root.zig:last", "root.zig:after" }) |call, expected| {
        try testing.expectEqualStrings(expected, call.target);
    }
    if (tests.native) try tests.execute(image, .{ .exited = 45 });
    try testing.expectError(error.UnsupportedSignature, session.compile(prefix ++ tests.repeat("x, ", 44) ++ suffix, "start"));
    try testing.expectError(error.UnsupportedSignature, session.compile(prefix ++ tests.repeat("x, ", 45) ++ suffix, "start"));
}

test "tuple reflection keeps two independent arities across edits" {
    const body =
        \\fn count(args: anytype, other: anytype) usize {
        \\    const ArgsType = @TypeOf(args);
        \\    const info = @typeInfo(ArgsType);
        \\    if (info != .@"struct") @compileError("expected struct");
        \\    const field_names = info.@"struct".field_names;
        \\    if (!info.@"struct".is_tuple) return 99;
        \\    return field_names.len * 10 + @typeInfo(@TypeOf(other)).@"struct".field_names.len;
        \\}
        \\export fn start() usize { return count(
    ;
    const pair = body ++ ".{ @as(i16, 7), true }, .{ 4 }); }";
    try checkRevisions(&.{
        .{ body ++ ".{}, .{ 4 }); }", 1, 2, 0 },
        .{ pair, 21, 2, 0 },
        .{ pair, 21, 2, 2 },
        .{ body ++ ".{ @as(i16, 7), true }, .{ 4, 5, 6 }); }", 23, 2, 0 },
    });
}

test "tuple field names are decimal and select the corresponding runtime argument" {
    const body =
        \\fn pick(args: anytype) u8 {
        \\    const names = @typeInfo(@TypeOf(args)).@"struct".field_names;
        \\    if (@field(args, names[0])) return 99;
        \\    return @field(args, names[1]);
        \\}
        \\fn digit(args: anytype) u8 {
        \\    const names = switch (@typeInfo(@TypeOf(args))) {
        \\        .@"struct" => |info| info.field_names,
        \\        else => @compileError("expected struct"),
        \\    };
        \\    const name = names[10];
        \\    if (name.len != 2 or name[0] != '1') return 99;
        \\    return name[1];
        \\}
        \\export fn start() u8 {
        \\    return digit(.{0,1,2,3,4,5,6,7,8,9,10}) + pick(.{false, @as(u8, 17)});
        \\}
    ;
    try checkRevisions(&.{.{ body, 65, 3, 0 }});
}

const reflected_names =
    \\fn labels(comptime T: type) []const [:0]const u8 {
    \\    return switch (@typeInfo(T)) {
    \\        .@"struct" => |info| info.field_names,
    \\        else => comptime unreachable,
    \\    };
    \\}
;

test "ordinary reflected field names support runtime indexing" {
    var session = Session.init(testing.allocator);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn labels(comptime T: type) []const [:0]const u8 {
        \\    return switch (@typeInfo(T)) {
        \\        .@"struct" => |info| info.field_names,
        \\        .@"union" => |info| info.field_names,
        \\        .@"enum" => |info| info.field_names,
        \\        .error_set => |info| info.error_names.?,
        \\        else => comptime unreachable,
        \\    };
        \\}
        \\fn read(i: usize) u8 {
        \\    const E = enum { a, b };
        \\    const Errors = error{Bad};
        \\    const U = union { x: u8, y: void };
        \\    const S = struct { a: bool, long: u8 };
        \\    const tags = labels(E);
        \\    const errors = labels(Errors);
        \\    const variants = labels(U);
        \\    if (tags[i][0] != 'b' or errors[0][1] != 'a' or variants[i][0] != 'y') return 2;
        \\    const names = labels(S);
        \\    if (names.len != 2 or names[i].len != 4) return 1;
        \\    return names[i][2];
        \\}
        \\export fn start() u8 { return read(1); }
    , "start", 'n');
}

test "reflected field type slices retain declaration order across comptime calls" {
    var session = Session.init(testing.allocator);
    defer session.deinit();
    const head =
        \\fn types(comptime T: type) []const type {
        \\    return switch (@typeInfo(T)) {
        \\        .@"struct" => |s| s.field_types,
        \\        .@"union" => |u| u.field_types,
        \\        else => comptime unreachable,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const S = struct { a: u16, b: bool };
        \\    const U = union { a: u8, b: void };
        \\    const a = comptime types(S);
        \\    const b = comptime types(U);
        \\    if (a.len != 2 or a[0] != u16 or a[1] != bool) return 1;
        \\    if (b.len != 2 or b[0] != u8 or b[1] != void) return 2;
    ;
    try tests.checkSource(&session, head ++ "return 42; }", "start", 42);
    try testing.expectError(error.TypeMismatch, session.begin(
        \\fn types(comptime T: type) []const type { return @typeInfo(T).@"struct".field_attrs; }
        \\export fn start() usize { return types(struct { x: u8 }).len; }
    , "start"));
}

test "comptime field names select reordered and repeated heterogeneous arguments" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var session = Session.init(heap.allocator());
    defer session.deinit();
    const body = reflected_names ++
        \\fn pick(args: anytype, comptime i: usize, comptime j: usize) usize {
        \\    const names = comptime labels(@TypeOf(args));
        \\    if (@field(args, names[1])) return 99;
        \\    return @field(args, names[i]) * 10 + @field(args, names[j]) + @field(args, names[2]).len;
        \\}
        \\fn run(n: usize, b: bool, text: []const u8, m: u8) usize { return pick(.{ n, b, text, m },
    ;
    const tail = "); } export fn start() usize { return run(7, false, \"cat\", 4); }";
    // Model choices by source positions, independently of tuple word offsets.
    for ([_]usize{ 0, 3 }) |i| for ([_]usize{ 0, 3 }) |j| {
        const source = try heap.allocator().printSentinel("{s}{d}, {d}{s}", .{ body, i, j, tail }, 0);
        defer heap.allocator().free(source);
        const values = [_]usize{ 7, 0, 0, 4 };
        try tests.checkSource(&session, source, "start", values[i] * 10 + values[j] + 3);
    };
    try testing.expectError(error.IndexOutOfBounds, session.compile(body ++ "4, 0" ++ tail, "start"));
    const call = "export fn start() u8 { return pick(.{ 7, true }, 0); }";
    try testing.expectError(error.RuntimeArgument, session.compile(reflected_names ++
        \\fn pick(args: anytype, i: usize) u8 {
        \\    const names = comptime labels(@TypeOf(args));
        \\    return @field(args, names[i]);
        \\}
    ++ call, "start"));
    try testing.expectError(error.RuntimeArgument, session.compile(reflected_names ++
        \\fn pick(args: anytype, comptime i: usize) u8 {
        \\    const names = labels(@TypeOf(args));
        \\    return @field(args, names[i]);
        \\}
    ++ call, "start"));
}

test "reflected record names select by spelling across declaration orders" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var session = Session.init(heap.allocator());
    defer session.deinit();
    const body = reflected_names ++
        \\const B = struct { n: u8, flag: bool };
        \\fn pick(args: A, other: B) u8 {
        \\    const names = comptime labels(@TypeOf(other));
        \\    if (@field(args, names[1])) return 99;
        \\    return @field(args, names[0]);
        \\}
    ;
    try tests.checkSource(&session, body ++
        \\const A = struct { flag: bool, n: u8 };
        \\export fn start() u8 { return pick(.{.flag=false,.n=37}, .{.flag=true,.n=4}); }
    , "start", 37);
    try testing.expectError(error.MissingMember, session.compile(body ++
        \\const A = struct { flag: bool, x: u8 };
        \\export fn start() u8 { return pick(.{.flag=false,.x=37}, .{.flag=true,.n=4}); }
    , "start"));
}

test "reflected tuple fields forward runtime words across string edits" {
    const body =
        \\fn pick(args: anytype, comptime i: usize, comptime j: usize) usize {
        \\    const names = @typeInfo(@TypeOf(args)).@"struct".field_names;
        \\    const n = @field(args, names[i]);
        \\    if (@field(args, names[j]).len == 0) return n;
        \\    return n + @field(args, names[j])[0] + @field(args, names[j]).len;
        \\}
        \\fn pass(xs: anytype) usize { return pick(xs, 1, 0); }
        \\fn run(n: usize, s: []const u8) usize { return pass(.{ s, n }); }
        \\export fn start() usize { return run(
    ;
    const empty = body ++ "13, \"\"); }";
    try checkRevisions(&.{
        .{ body ++ "7, \"cat\"); }", 109, 4, 0 },
        .{ empty, 13, 4, 3 },
        .{ empty, 13, 4, 4 },
    });
}

test "reflected string pointers specialize by extent and forward their address" {
    const body =
        \\fn pick(args: anytype, bias: usize) usize {
        \\    const names = @typeInfo(@TypeOf(args)).@"struct".field_names;
        \\    const text = @field(args, names[0]);
        \\    return text.len + text[0] + @field(args, names[1]) + bias;
        \\}
        \\fn pass(xs: anytype) usize { return pick(xs, 2); }
        \\export fn start() usize { return pass(.{
    ;
    try checkRevisions(&.{
        .{ body ++ "\"ab\", @as(usize, 5) }); }", 106, 3, 0 },
        .{ body ++ "\"xy\", @as(usize, 7) }); }", 131, 3, 2 },
        .{ body ++ "\"xyz\", @as(usize, 7) }); }", 132, 3, 0 },
    });
}

test "reflected tuple slices alias the same bytes" {
    try checkRevisions(&.{.{
        \\fn edit(args: anytype) usize {
        \\    const names = @typeInfo(@TypeOf(args)).@"struct".field_names;
        \\    const dst = @field(args, names[0]);
        \\    const src = @field(args, names[1]);
        \\    dst[1] = @field(args, names[2]);
        \\    return src[1] + src.len;
        \\}
        \\fn run(a: []u8, b: []const u8, n: u8) usize { return edit(.{ a, b, n }); }
        \\export fn start() usize { var a = [_]u8{ 7, 9 }; return run(&a, &a, 31); }
        ,
        33,
        3,
        0,
    }});
}

test "array pointer reflection preserves extent, sentinel and mutability through generic calls" {
    var session = Session.init(testing.allocator);
    defer session.deinit();
    const source =
        \\fn kind(v: anytype) u8 {
        \\    const T = @TypeOf(v);
        \\    switch (@typeInfo(T)) {
        \\        .pointer => |info| switch (info.size) {
        \\            .one => return if (info.attrs.@"const") 1 else 2,
        \\            .slice => return 3,
        \\            else => return 4,
        \\        },
        \\        else => return 5,
        \\    }
        \\}
        \\fn same(a: anytype, b: anytype) bool { return @TypeOf(a) == @TypeOf(b); }
        \\export fn start() u8 {
        \\    const slice: []const u8 = "az";
        \\    var data: [2]u8 = .{ 1, 2 };
        \\    const fixed: [2]u8 = .{ 3, 4 };
        \\    if (!same("az", "bc") or same("az", "abc") or same("az", slice)) return 98;
        \\    if (same("az", &fixed) or same(&fixed, &data)) return 99;
        \\    if (@typeInfo(@TypeOf("az")).pointer.size != .one) return 100;
        \\    return kind("az") * 100 + kind(&data) * 10 + kind(slice);
        \\}
    ;
    try tests.checkSource(&session, source, "start", 123);
}

test "named anytype arguments preserve source order through a folded field lookup" {
    const body =
        \\fn find(comptime T: type) ?comptime_int {
        \\    inline for (@typeInfo(T).@"struct".field_names, 0..) |name, i| {
        \\        if (name[0] == 'a') return i;
        \\    }
        \\    return null;
        \\}
        \\fn read(xs: anytype) u8 {
        \\    const names = @typeInfo(@TypeOf(xs)).@"struct".field_names;
        \\    const i = comptime find(@TypeOf(xs)) orelse unreachable;
        \\    return @field(xs, names[i]) * 10 + i;
        \\}
        \\export fn start() u8 { return run(3, 7); }
        \\fn run(x: u8, y: u8) u8 { return read(
    ;
    var session = Session.init(testing.allocator);
    defer session.deinit();
    try tests.checkSource(&session, body ++ ".{ .a = x, .b = y }); }", "start", 30);
    try tests.checkSource(&session, body ++ ".{ .b = x, .a = y }); }", "start", 71);
    try tests.checkSource(&session,
        \\fn read(xs: anytype) u8 {
        \\    const names = @typeInfo(@TypeOf(xs)).@"struct".field_names;
        \\    const bytes = @field(xs, names[1]);
        \\    if (bytes.len != 3) return 1;
        \\    return bytes[1] + xs.offset;
        \\}
        \\fn run(bytes: []const u8, n: u8) u8 { return read(.{ .offset = n, .data = bytes }); }
        \\export fn start() u8 { return run("a!b", 9); }
    , "start", 42);
}

test "a nested comptime lookup uses the switch payload before reading a runtime field" {
    var session = Session.init(testing.allocator);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Key = union(enum) { none, named: []const u8 };
        \\fn find(comptime T: type, comptime key: []const u8) ?comptime_int {
        \\    inline for (@typeInfo(T).@"struct".field_names, 0..) |name, i| {
        \\        if (name[0] == key[0]) return i;
        \\    }
        \\    return null;
        \\}
        \\fn read(xs: anytype, comptime key: Key) u8 {
        \\    const value = switch (key) {
        \\        .none => 0,
        \\        .named => |name| blk: {
        \\            const i = comptime find(@TypeOf(xs), name) orelse unreachable;
        \\            break :blk @field(xs, name) + i;
        \\        },
        \\    };
        \\    return value;
        \\}
        \\fn run(x: u8, y: u8) u8 { return read(.{ .a = x, .b = y }, .{ .named = "b" }); }
        \\export fn start() u8 { return run(3, 7); }
    , "start", 8);
}

test "literal tuple names select logical fields when repacking generic arguments" {
    const body =
        \\fn combine(xs: anytype) usize { return xs[0] + xs[1].len + xs[2]; }
        \\fn reorder(xs: anytype) usize {
        \\    return combine(.{ @field(xs, "10"), xs.@"1", @field(xs, "0") });
        \\}
        \\fn run(n: usize, s: []const u8) usize { return reorder(.{ n, s, 2, 3, 4, 5, 6, 7, 8, 9, 31 }); }
        \\export fn start() usize { return run(8, "abc"); }
    ;
    try checkRevisions(&.{.{ body, 42, 4, 0 }});
}

test "tuple reads require static in-range indices" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    const body = "fn pick(xs: anytype, i: usize) u8 { return xs[i]; }";
    const call = "fn index() usize { return 1; } export fn start() u8 { return pick(.{ 7, 9 }, index()); }";
    try testing.expectError(error.RuntimeArgument, session.compile("inline " ++ body ++ call, "start"));
    try testing.expectError(error.RuntimeArgument, session.compile(body ++ call, "start"));
    const pair = "export fn start() u8 { return pick(.{7,9}); }";
    try testing.expectError(error.MissingMember, session.compile("fn pick(xs: anytype) u8 { return @field(xs, \"01\"); }" ++ pair, "start"));
    try testing.expectError(error.IndexOutOfBounds, session.compile("fn pick(xs: anytype) u8 { return xs.@\"2\"; }" ++ pair, "start"));
    try testing.expectError(error.RuntimeArgument, session.compile(
        \\fn pick(xs: anytype, i: usize) u8 {
        \\    const names = @typeInfo(@TypeOf(xs)).@"struct".field_names;
        \\    return @field(xs, names[i]);
        \\}
    ++ call, "start"));
    try testing.expectError(error.IndexOutOfBounds, session.compile("inline " ++ body ++ "export fn start() u8 { return pick(.{ 7, 9 }, 2); }", "start"));
    const named =
        \\fn pick(xs: anytype, other: anytype) u8 {
        \\    const names = @typeInfo(@TypeOf(other)).@"struct".field_names;
        \\    return @field(xs, names[1]);
        \\}
    ;
    try testing.expectError(error.IndexOutOfBounds, session.compile(named ++ "export fn start() u8 { return pick(.{7}, .{8,9}); }", "start"));
    try testing.expectError(error.IndexOutOfBounds, session.compile(named ++ "export fn start() u8 { return pick(.{7,8}, .{9}); }", "start"));
    try testing.expectError(error.UnsupportedExpression, session.compile(
        \\fn same(x: anytype, y: anytype) bool { return @TypeOf(x) == @TypeOf(y); }
        \\export fn start() u8 { return @intFromBool(same(.{true}, .{7})); }
    , "start"));
}

test "inline calls rejoin the caller and follow body and convention edits" {
    const body = "fn f(x: u8) u8 { if (x == 0) return 7; return if (x == 1) 8 else x; }\n";
    const calls = "fn run(x: u8) u8 { return f(x) + f(x + 1); } export fn start() u8 { return run(0) + run(1); }";
    try checkRevisions(&.{
        .{ body ++ calls, 25, 3, 0 },
        .{ "inline " ++ body ++ calls, 25, 2, 1 },
        .{ "inline fn f(x: u8) u8 { return x + 3; }\n" ++ calls, 16, 2, 1 },
        .{ body ++ calls, 25, 3, 1 },
    });
}

test "@call checks the pointee and mutability of saved record pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const State = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\fn worker(t: *State) void { t.n += 7; }
        \\fn dispatch(comptime f: anytype, args: anytype) void { @call(.auto, f, args); }
        \\fn run(t: *
    ;
    const body =
        \\) void { dispatch(worker, .{t}); }
        \\export fn start() u8 {
        \\    var state:
    ;
    const tail =
        \\ = .{ .n = 35 };
        \\    run(&state);
        \\    return state.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ "State" ++ body ++ "State" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const State" ++ body ++ "State" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ body ++ "Other" ++ tail, "start"));
}

test "@call consumes saved tuple fields once in order across direct and indirect calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var n: u8 = 0;
        \\fn next() u8 { n += 1; return n; }
        \\fn pack(a: u16, _: void, b: u8) u16 { return a * 10 + b; }
        \\export fn start() u16 {
        \\    const T = @Tuple(&.{ u8, void, u8 });
        \\    var args: T = .{ next(), {}, next() };
        \\    const saved = args;
        \\    args[0] = next();
        \\    const a = @call(.always_inline, pack, saved);
        \\    const b = @call(.never_inline, pack, args);
        \\    const c = @call(.no_suspend, pack, .{ next(), {}, next() });
        \\    if (a != 12 or b != 32 or c != 45) return 0;
        \\    return n;
        \\}
    , "start", 5);
    try tests.checkSource(&s,
        \\fn pack(a: u8, b: u8) u8 { return a * 10 + b; }
        \\fn swap(a: u8, b: u8) u8 { return b * 10 + a; }
        \\export fn start() u8 {
        \\    var fp = &pack;
        \\    const args = .{ 4, 2 };
        \\    const a = @call(.never_tail, fp, args);
        \\    fp = &swap;
        \\    return a - @call(.never_inline, fp, .{ 4, 2 });
        \\}
    , "start", 18);
    try tests.checkSource(&s,
        \\fn add(comptime T: type, a: T, b: anytype) T { return a + b; }
        \\fn read(a: i16, b: []const u8) i16 { return a + b[1]; }
        \\export fn start() i16 {
        \\    const generic = .{ i16, @as(i8, -60), @as(u8, 4) };
        \\    const args = .{ @call(.auto, add, generic), "ab" };
        \\    return @call(.auto, read, args);
        \\}
    , "start", 42);
}

test "@call snapshots the current slice descriptor but shares its bytes across tuple stores" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn read(a: []const u8, b: u8) usize { return a[0] + a.len * 10 + b; }
        \\export fn start() usize {
        \\    var fp = &read;
        \\    _ = &fp;
        \\    var a = [_]u8{ 1, 3 };
        \\    const T = @Tuple(&.{ []const u8, u8 });
        \\    var args: T = .{ &a, 1 };
        \\    const saved = args;
        \\    const first = @call(.auto, read, args);
        \\    a[0] = 2;
        \\    args[0] =
    ;
    const suffix =
        \\    const second = @call(.auto, fp, args);
        \\    args = .{ "X", 3 };
        \\    const third = @call(.auto, read, args);
        \\    args = saved;
        \\    if (first != 22 or third != 101) return 0;
        \\    return second + @call(.auto, fp, args);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "\"abc\";" ++ suffix, "start", 151);
    try tests.checkSource(&s, prefix ++ "\"Z\";" ++ suffix, "start", 124);

    const escape =
        \\fn id(a: []const u8) []const u8 { return a; }
        \\fn bad() []const u8 {
        \\    const T = @Tuple(&.{[]const u8});
        \\    var args: T = .{"ab"};
        \\    const x = [_]u8{1};
        \\    args[0] = &x;
        \\    return @call(.auto, id, args);
        \\}
        \\export fn start() usize { return bad().len; }
    ;
    try testing.expectError(error.UnsupportedBody, s.begin(escape, "start"));
}

test "@call distinguishes evaluating a call from forcing its arguments to comptime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn f(x: u8) u8 { return if (@inComptime()) x else 0; }
        \\fn next() u8 { return 1; }
        \\export fn start() u8 {
    ;
    try tests.checkSource(&s, prefix ++
        \\    const args = .{@as(u8, 40)};
        \\    const a = @call(.compile_time, f, args);
        \\    const b = comptime @call(.always_tail, f, .{2});
        \\    return a + b;
        \\}
    , "start", 42);
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "return @call(.compile_time, f, .{next()}); }", "start"));
    const generic = "fn g(comptime x: u8) u8 { return x; } " ++ prefix;
    try tests.checkSource(&s, generic ++ "const args = .{42}; return @call(.auto, g, args); }", "start", 42);
    try testing.expectError(error.RuntimeArgument, s.begin(generic ++ "return @call(.auto, g, .{next()}); }", "start"));
    try testing.expectError(error.UnsupportedExpression, s.begin(prefix ++ "return @call(.always_tail, f, .{1}); }", "start"));
    inline for (.{ "never_tail", "never_inline" }) |mode| {
        try testing.expectError(error.UnsupportedExpression, s.begin(prefix ++ "return comptime @call(." ++ mode ++ ", f, .{1}); }", "start"));
    }
    try testing.expectError(error.ArgumentCount, s.begin(prefix ++ "const args = .{1, 2}; return @call(.auto, f, args); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const args = .{true}; return @call(.auto, f, args); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "return @call(.auto, f, [1]u8{1}); }", "start"));
    try testing.expectError(error.MissingMember, s.begin(prefix ++ "return @call(.sometimes, f, .{1}); }", "start"));
    try testing.expectError(error.UnsupportedExpression, s.begin(prefix ++ "var fp = &f; _ = &fp; return @call(.always_inline, fp, .{1}); }", "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin("inline " ++ prefix ++ "return @call(.never_inline, f, .{1}); }", "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin("noinline " ++ prefix ++ "return @call(.always_inline, f, .{1}); }", "start"));
}

test "@call converts saved tuple fields and allows never_tail on an inline function" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "inline fn f(x: u32) u32 { return x; } export fn start() u32 { const args = .{";
    const suffix = "}; return @call(.never_tail, f, args); }";
    const bad = prefix ++ "42.5" ++ suffix;
    try testing.expectError(error.TypeMismatch, s.begin(bad, "start"));
    const span = s.diagnostic.?.span;
    try testing.expectEqualStrings("args", bad[span.start..span.end]);
    try tests.checkSource(&s, prefix ++ "42.0" ++ suffix, "start", 42);
}

test "optional callees require unwrapping and inline pointers require a known target" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "fn f(x: u32) u32 { return x; } export fn start() u32 { ";
    inline for (.{ "const p: ?fn (u32) u32 = f; ", "const p: ?*const fn (u32) u32 = &f; " }) |binding| {
        const bad = prefix ++ binding ++ "return p(42); }";
        try testing.expectError(error.TypeMismatch, s.begin(bad, "start"));
        const span = s.diagnostic.?.span;
        try testing.expectEqualStrings("p", bad[span.start..span.end]);
        try tests.checkSource(&s, prefix ++ binding ++ "return p.?(42); }", "start", 42);
    }
    try tests.checkSource(&s, "inline " ++ prefix ++ "const p = &f; return p(42); }", "start", 42);
    try tests.checkSource(&s, prefix ++ "const p = &f; return @call(.compile_time, p, .{19}) + @call(.always_inline, p, .{23}); }", "start", 42);
    try testing.expectError(error.UnsupportedSignature, s.begin("inline " ++ prefix ++ "var p = &f; p = p; return p(42); }", "start"));
    try testing.expectEqualStrings("function being called inline must be comptime-known", s.diagnostic.?.notes[0].message);
    try tests.checkSource(&s, prefix ++ "var p: *const fn (u32) u32 = undefined; p = &f; return p(42); }", "start", 42);
}

test "always_inline through a container alias evaluates arguments once in order and follows method edits" {
    const prefix =
        \\fn next() u8 { n += 1; return n; }
        \\export fn start() u8 { return Pair.read(); }
        \\const Pair = struct {
        \\    const Owner = @This();
        \\    fn read() u8 { return @call(.always_inline, Owner.pack, .{ next(), next() }); }
        \\    fn pack(a: u8, b: u8) u8 { return
    ;
    const first = "var n: u8 = 0;\n" ++ prefix ++ " a * 10 + b; } };";
    const swapped = prefix ++ " b * 10 + a; } };";
    try checkRevisions(&.{
        .{ first, 12, 3, 0 },
        .{ first, 12, 3, 3 },
        .{ "var n: u8 = 0;\n" ++ swapped, 21, 3, 2 },
        .{ "var n: u8 = 3;\n" ++ swapped, 54, 3, 2 },
    });
}

test "always_inline resolves a method on the reflected child of an imported pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Sink = @import("sink.zig").Sink;
        \\fn feed(sink: anytype, bytes: anytype) void {
        \\    const Owner = @typeInfo(@TypeOf(sink)).pointer.child;
        \\    @call(.always_inline, Owner.update, .{ sink, &bytes });
        \\}
        \\export fn start() usize {
        \\    var sink = Sink{ .n = 7 };
        \\    feed(&sink, [_]u8{ 32, 4, 2 });
        \\    return sink.n;
        \\}
        },
        .{ .path = "sink.zig", .bytes =
        \\pub const Sink = struct {
        \\    n: usize,
        \\    pub fn update(self: *Sink, bytes: []const u8) void {
        \\        self.n += bytes.len + bytes[0];
        \\    }
        \\};
        },
    }, "start", 42);
}

test "always_inline passes a pointer word and a padded integer prefix as byte views" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Bytes(comptime P: type) type { return *const [@sizeOf(@typeInfo(P).pointer.child)]u8; }
        \\fn view(p: anytype) Bytes(@TypeOf(p)) { return @ptrCast(p); }
        \\const Sink = struct {
        \\    n: usize,
        \\    fn update(self: *Sink, bytes: []const u8) void {
        \\        self.n += bytes.len + bytes[0] + 2 * bytes[1];
        \\    }
        \\};
        \\fn feed(sink: anytype, key: anytype) void {
        \\    const Owner = @typeInfo(@TypeOf(sink)).pointer.child;
        \\    @call(.always_inline, Owner.update, .{ sink, view(&key) });
        \\}
        \\export fn start() usize {
        \\    var sink = Sink{ .n = 7 };
        \\    const p: *const u8 = @ptrFromInt(0x060f);
        \\    feed(&sink, p);
        \\    const n: u24 = 0x100a0c;
        \\    @call(.always_inline, Sink.update, .{ &sink, view(&n)[0..3] });
        \\    return sink.n;
        \\}
    , "start", 77);
}

test "generic byte views preserve vector lane order and the array pointer itself" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Bytes(comptime P: type) type { return *const [@sizeOf(@typeInfo(P).pointer.child)]u8; }
        \\fn view(p: anytype) Bytes(@TypeOf(p)) { return @ptrCast(p); }
        \\fn read(key: anytype) usize {
        \\    const bytes = view(&key);
        \\    return bytes.len + bytes[0] + 2 * bytes[1] + bytes[bytes.len - 1];
        \\}
        \\export fn start() usize {
        \\    const v: @Vector(4, u32) = .{ 0x0302, 5, 13, 0x07000000 };
        \\    const p: *const [5]u8 = @ptrFromInt(0x0401);
        \\    return read(v) + read(p);
        \\}
    , "start", 48);
}

test "always_inline binds generic pointers and callbacks across method edits" {
    const prefix =
        \\fn double(x: u8) u8 { return x * 2; }
        \\const Ops = struct {
        \\    payload: []const u8,
        \\    const Owner = @This();
        \\    fn read() u8 {
        \\        const Row = struct { n: u8 = 17 };
        \\        const row = Row{};
        \\        const bytes = [_]u8{ row.n, 1 };
        \\        var n: u8 = @truncate(@as(u16, @bitCast(bytes)));
        \\        @call(.always_inline, Owner.update, .{ u8, &n, double });
        \\        return n;
        \\    }
        \\    fn update(comptime T: type, noalias p: *T, comptime op: fn (T) T) void {
        \\        p.* = @call(.always_inline, op, .{p.*}) +
    ;
    const suffix = "; } }; export fn start() u8 { return Ops.read(); }";
    const first = prefix ++ " 8" ++ suffix;
    try checkRevisions(&.{
        .{ first, 42, 2, 0 },
        .{ first, 42, 2, 2 },
        .{ prefix ++ " 3" ++ suffix, 37, 2, 1 },
    });
}

test "always_inline checks the alias and diagnoses the callee before tuple operands" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    const prefix =
        \\export fn start() u8 { return Pair.read(); }
        \\const Pair = struct {
        \\    fn pack(a: u8, b: u8) u8 { return a + b; }
        \\    fn read() u8 { return @call(.always_inline, Owner.
    ;
    const suffix = "); } const Owner = @This(); };";
    const valid = prefix ++ "pack, .{ 1, 2 }" ++ suffix;
    const initial = try session.compile(valid, "start");
    defer gpa.free(initial);
    for ([_]struct { [:0]const u8, anyerror, []const u8 }{
        .{ prefix ++ "missing, .{ 300, 301 }" ++ suffix, error.UnknownFunction, "missing" },
        .{ prefix ++ "pack, .{ 1, 301 }" ++ suffix, error.ArgumentOutOfRange, "301" },
        .{ prefix ++ "pack, .{ 1, 2 }); } const Owner = 0; };", error.ExpectedNamespace, "Owner" },
    }) |case| {
        try testing.expectError(case[1], session.compile(case[0], "start"));
        const span = session.diagnostic.?.span;
        try testing.expectEqualStrings(case[2], case[0][span.start..span.end]);
    }
    try testing.expectError(error.ArgumentCount, session.compile(prefix ++ "pack, .{}" ++ suffix, "start"));
    const restored = try session.compile(valid, "start");
    defer gpa.free(restored);
    try testing.expectEqualSlices(u8, initial, restored);
}

test "always_inline preserves error propagation and catch in both arms" {
    const source =
        \\const Pair = struct {
        \\    const Owner = @This();
        \\    fn get(x: u8) !u8 { if (x == 0) return error.Bad; return x; }
        \\    fn read(x: u8) !u8 { return try @call(.always_inline, Owner.get, .{x}); }
        \\    fn check(x: u8) u8 { return @call(.always_inline, Owner.read, .{x}) catch 17; }
        \\};
        \\export fn start() u8 { return Pair.check(0) + Pair.check(25); }
    ;
    try checkRevisions(&.{.{ source, 42, 2, 0 }});
}

test "inline returns in a guarded block rejoin before the outer false edge" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    _ = try session.request("root.zig", null);
    try testing.expectEqual(null, try session.supply(
        \\inline fn examine(x: u8) u8 {
        \\    if (x == 7) return 1;
        \\    if (x < 12) {
        \\        if (x < 5) return 3;
        \\        if (x == 9) return 8;
        \\        return 11;
        \\    }
        \\    return 17;
        \\}
        \\export fn twice(x: u8) u8 { return examine(x) * 2; }
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try session.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    for (0..256) |x| {
        const expected: u8 = switch (x) {
            0...4 => 6,
            7 => 2,
            9 => 16,
            5, 6, 8, 10, 11 => 22,
            else => 34,
        };
        try testing.expectEqual(expected, try job.input.execute(&.{x}, &.{}, scratch, 16));
    }
}

test "imported inline bodies bind arguments once and resolve helpers in their own file" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compileFiles(&.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn source() u8 { return 17; }
        \\fn add(x: u8) u8 { return x + 1; }
        \\export fn start() u8 { return add(lib.twice(u8, source(), 7)); }
        },
        .{ .path = "lib.zig", .bytes =
        \\fn add(x: u8, y: u8) u8 { return x + y; }
        \\pub inline fn twice(comptime T: type, x: T, comptime n: T) T { return add(x + x, n); }
        },
    }, "start");
    defer gpa.free(image);
    const calls = session.committed.?.units.get("start").?.relocations;
    try testing.expectEqual(3, calls.len);
    try testing.expectEqualStrings("root.zig:source", calls[0].target);
    try testing.expectEqualStrings("lib.zig:add", calls[1].target);
    try testing.expectEqualStrings("root.zig:add", calls[2].target);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "inline parameters retain call-site constants" {
    try checkRevisions(&.{.{
        \\inline fn choose(x: anytype) @TypeOf(x) { return if (x == 3) x else @compileError("cold"); }
        \\export fn start() u8 { return choose(@as(u8, 3)) + 1; }
        ,
        4,
        1,
        0,
    }});
}

test "inline recursion stops at the expansion limit" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    try testing.expectError(error.DepthExceeded, session.compile(
        \\inline fn again(x: u8) u8 { return again(x); }
        \\export fn start() u8 { return again(1); }
    , "start"));
}

test "generic inline wrappers propagate errors" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    _ = try session.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try session.supply(
        \\fn actual() u16 { return 300; }
        \\fn inner(comptime T: type, a: T, b: T) !void { if (a != b) return error.Bad; }
        \\pub inline fn check(a: anytype, b: anytype) !void { return inner(u16, a, b); }
        \\inline fn outer(x: u16) !void { try check(x, x); if (x == 301) return error.Bad; }
        \\test "pass" { try outer(actual()); }
        \\test "fail" { try check(actual(), @as(u16, 301)); return error.SkipZigTest; }
    ));
    try session.generate();
    const image = try session.finish();
    defer gpa.free(image);
    try testing.expectEqual(4, session.committed.?.units.count());
    if (tests.native) try tests.executeOutput(image, .{ .exited = 1 }, "\x00\x01");
}

test "comptime values follow constant edits and parameter type changes" {
    const narrow = "fn adjust(x: i16, comptime n: i8, comptime plus: bool, y: i16) i16 { return if (plus) x + n + y else x - n + y; }\n";
    const wide = "fn adjust(x: i16, comptime n: i16, comptime plus: bool, y: i16) i16 { return if (plus) x + n + y else x - n + y; }\n";
    const calls = "export fn start() i16 { return adjust(8, k, true, 2) + adjust(9, 3, false, 1) + adjust(7, 5, true, 3) + adjust(6, 1 + 2, true, 4); }";
    try checkRevisions(&.{
        .{ narrow ++ "const k = 3;\n" ++ calls, 48, 4, 0 },
        .{ "const cold = false;\n" ++ narrow ++ "const k = 3;\n" ++ calls, 48, 4, 4 },
        .{ narrow ++ "const k = 4;\n" ++ calls, 49, 5, 3 },
        .{ wide ++ "const k = 4;\n" ++ calls, 49, 5, 0 },
        .{ wide ++ "const k = 5;\n" ++ calls, 50, 4, 3 },
    });
}

test "dependent runtime operands retain high words and lanes after comptime erasure" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Padding = @Vector(16, u8);
        \\noinline fn same(_: Padding, comptime T: type, comptime x: T, y: T, z: T) bool {
        \\    return x == y and y != z;
        \\}
        \\noinline fn forward(comptime T: type, comptime a: T, comptime b: T) bool {
        \\    return same(undefined, T, a, a, b);
        \\}
        \\noinline fn distinct(comptime T: type, x: T) bool { return x[1] != x[0]; }
        \\noinline fn vector(comptime T: type, comptime a: T) bool { return distinct(T, a); }
        \\noinline fn signed(comptime T: type, x: T) bool { return x[1] == -1 and x[0] != -1; }
        \\fn signedLanes(comptime T: type, comptime a: T) bool { return signed(T, a); }
        \\export fn start() u8 {
        \\    if (!forward(i257, -1, -(1 << 256) + 1)) return 1;
        \\    if (!forward(u129, 1 << 128, 0)) return 2;
        \\    if (!vector(@Vector(2, u257), .{ 0, 1 << 256 })) return 3;
        \\    if (!vector(@Vector(3, bool), .{ false, true, false })) return 4;
        \\    if (!vector(@Vector(4, u32), .{ 1, 2, 3, 4 })) return 5;
        \\    if (!signedLanes(@Vector(2, i129), .{ (1 << 128) - 1, -1 })) return 6;
        \\    if (!signedLanes(@Vector(2, i65), .{ (1 << 64) - 1, -1 })) return 7;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.ArgumentOutOfRange, s.compile(
        \\fn take(comptime T: type, _: T) u8 { return 0; }
        \\export fn start() u8 { return take(u129, 1 << 129); }
    , "start"));
}

test "noinline dependent vectors specialize by type and lane values across edits" {
    const prefix =
        \\noinline fn rank(comptime T: type, comptime a: T, comptime b: T) u8 {
        \\    if (@inComptime()) return 100;
        \\    return if (a[0] == b[1]) 1 else 3;
        \\}
        \\noinline fn forward(comptime T: type, comptime a: T) u8 { return rank(T, a, a); }
        \\export fn start() u8 {
        \\    return forward(@Vector(2, i1), .{ -1, 0 }) +
        \\        forward(@Vector(2, i257), .{ -0x10000000000000000000000000000000000, 0 }) +
        \\        rank(@Vector(2, i1), .{ -1, 0 }, .{ -1, 0 }) +
        \\        rank(@Vector(2, bool), .{ true, false }, .{ true, false }) +
        \\        rank(@Vector(2, i1), .{ -1, 0 }, .{ -1,
    ;
    const same = prefix ++ " 0 }); }";
    const changed = prefix ++ " -1 }); }";
    try checkRevisions(&.{
        .{ same, 15, 6, 0 },
        .{ "const cold = 0;\n" ++ same, 15, 6, 6 },
        .{ changed, 13, 7, 5 },
        .{ same, 15, 6, 5 },
    });
}

test "dependent float vectors preserve lane bits in specialization keys" {
    const prefix =
        \\noinline fn score(comptime T: type, comptime a: T) u8 {
        \\    const bits: u32 = @bitCast(a[0]);
        \\    return if (bits == 0x80000000) 7 else 3;
        \\}
        \\export fn start() u8 {
        \\    return score(@Vector(1, f32), .{0.0}) + score(@Vector(1, f32), .{
    ;
    const positive = prefix ++ "0.0}); }";
    const negative = prefix ++ "-0.0}); }";
    try checkRevisions(&.{
        .{ positive, 6, 2, 0 },
        .{ negative, 10, 3, 1 },
        .{ "const cold = 0;\n" ++ negative, 10, 3, 3 },
        .{ positive, 6, 2, 1 },
    });
}

test "dependent vector arguments check length, lane range and comptime availability" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix = "noinline fn pick(comptime T: type, comptime a: T) u8 { return a[0]; } export fn start() u8 { return pick(@Vector(2, u3), ";
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ ".{ 1 }); }", "start"));
    try testing.expectError(error.ArgumentOutOfRange, s.compile(prefix ++ ".{ 1, 8 }); }", "start"));
    try testing.expectError(error.RuntimeArgument, s.compile(
        \\noinline fn pick(comptime T: type, comptime a: T) u8 { return a[0]; }
        \\fn run(x: u8) u8 { return pick(@Vector(2, u8), .{ 1, x }); }
        \\export fn start() u8 { return run(2); }
    , "start"));
}

test "dependent comptime integers specialize by type and both values across edits" {
    const prefix =
        \\noinline fn rank(comptime T: type, comptime lhs: T, comptime rhs: T) u8 {
        \\    if (lhs < rhs) return 1;
        \\    if (lhs == rhs) return 2;
        \\    return 3;
        \\}
        \\export fn start() u8 {
        \\    return rank(i1, -1, 0) + rank(i3, -1, 0) + rank(i3, -1, 0) +
        \\        rank(i3, 0, 0) + rank(i63, -0x4000000000000000, 1) +
        \\        rank(u3, 7, 0) + rank(i3, -1,
    ;
    const equal = prefix ++ " -1); }";
    const greater = prefix ++ " -4); }";
    try checkRevisions(&.{
        .{ equal, 11, 7, 0 },
        .{ "const moved = 0;\n" ++ equal, 11, 7, 7 },
        .{ greater, 12, 7, 5 },
    });
}

test "dependent comptime arguments share instances with equivalent helper results" {
    const calls =
        \\noinline fn score(comptime T: type, comptime a: T, comptime b: T) u8 {
        \\    if (@inComptime()) return 100;
        \\    return if (a == b) 1 else 3;
        \\}
        \\fn bias(comptime n: comptime_int) u8 { return n + 5; }
        \\export fn start() u8 {
        \\    return score(bool, @inComptime(), false) + score(bool, true, false) +
        \\        score(i3, -4, -4) + score(i3, number(), -4) +
        \\        score(u64, 0xffffffffffffffff, 0) + score(u64, 0x7fffffffffffffff, 0) +
        \\        bias(number()) + bias(-4);
        \\}
    ;
    const same = "fn number() i8 { return if (@inComptime()) -4 else 0; }\n" ++ calls;
    const changed = "fn number() i8 { return if (@inComptime()) -3 else 0; }\n" ++ calls;
    try checkRevisions(&.{
        .{ same, 16, 6, 0 },
        .{ changed, 19, 8, 5 },
        .{ same, 16, 6, 5 },
    });
}

test "wide comptime integers retain high bits across helper edits and failed conversions" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const calls =
        \\noinline fn rank(comptime T: type, comptime a: T, comptime b: T) u8 {
        \\    if (a < b) return 1;
        \\    return if (a == b) 2 else 3;
        \\}
        \\export fn start() u8 {
        \\    return rank(i65, -1 << 64, 0) * 10 + rank(u65, 0, 0) +
        \\        rank(u65, 1 << shift(), 1 << 64) + rank(u65, 18446744073709551616, 1 << 64);
        \\}
    ;
    try tests.checkSource(&s, "fn shift() u8 { return 64; }\n" ++ calls, "start", 16);
    try testing.expectEqual(4, s.committed.?.units.count());
    try testing.expectError(error.ArgumentOutOfRange, s.begin("fn shift() u8 { return 65; }\n" ++ calls, "start"));
    try tests.checkSource(&s, "fn shift() u8 { return 63; }\n" ++ calls, "start", 15);
    try testing.expectEqual(5, s.committed.?.units.count());
    try testing.expectEqual(3, s.committed.?.reused);
}

test "comptime parameter widths can exceed the literal carrier" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix =
        \\noinline fn less(comptime T: type, comptime a: T, comptime b: T) u8 {
        \\    return if (a < b) 1 else 0;
        \\}
        \\export fn start() u8 { return less(i129, -1 << 128, 0) * 10 + less(
    ;
    const valid = prefix ++ "u256, 0, 1 << 128); }";
    try tests.checkSource(&s, valid, "start", 11);
    try testing.expectError(error.ArgumentOutOfRange, s.begin(prefix ++ "i129, 0, 1 << 128); }", "start"));
    try testing.expectError(error.ArgumentOutOfRange, s.begin(prefix ++ "u256, -1, 0); }", "start"));
    try testing.expectEqual(@as(u16, 256), s.diagnostic.?.reason.out_of_range.bits);
    try tests.checkSource(&s, prefix ++ "u256, 1 << 128, 0); }", "start", 10);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "spilled tuple literals take no runtime slots beside signed scalars and word slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\noinline fn pick(x: i8, n: anytype, words: []const i16, comptime limit: i257, y: i16) i16 {
        \\    return if (n == limit) words[0] + x else words[1] + y;
        \\}
        \\export fn start() u8 {
        \\    const words = [_]i16{ -300, 510 };
        \\    var sum: i16 = 0;
        \\    inline for (.{ -1 << 256, 0, 1 << 256 }) |n| {
        \\        sum += pick(-7, n, &words, -1 << 256, -310);
        \\    }
        \\    return @intCast(sum);
        \\}
    ;
    try tests.checkSource(&s, source, "start", 93);
    try tests.checkSource(&s, source ++ "\n// replay", "start", 93);
    try testing.expectEqual(4, s.committed.?.reused);
}

test "inline type loops pass inferred slices beside spilled comptime arguments" {
    const prefix =
        \\noinline fn pick(comptime T: type, comptime a: T, bytes: anytype, comptime b: T) u8 {
        \\    return if (a < b) bytes[0] else bytes[1];
        \\}
        \\fn sum(bytes: []const u8) u8 {
        \\    var result: u8 = 0;
        \\    inline for (.{ u129, u255, u512, u800 }) |T| {
        \\        result += pick(T,
    ;
    const suffix =
        \\        , bytes, 0x100000000000000000000000000000001);
        \\    }
        \\    return result;
        \\}
        \\export fn start() u8 { return sum("17"); }
    ;
    const less = prefix ++ "1 << 128" ++ suffix;
    const equal = prefix ++ "0x100000000000000000000000000000001" ++ suffix;
    try checkRevisions(&.{
        .{ less, 4 * '1', 6, 0 },
        .{ less ++ "\n// replay", 4 * '1', 6, 6 },
        .{ equal, 4 * '7', 6, 1 },
        .{ less, 4 * '1', 6, 1 },
    });
}

test "spilled arguments survive rollback, caller replay and helper edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const rank =
        \\noinline fn rank(comptime T: type, comptime a: T, comptime b: T) u8 {
        \\    if (a < b) return 1;
        \\    return if (a == b) 2 else 3;
        \\}
    ;
    const forward =
        \\noinline fn forward(comptime n: comptime_int) u8 {
        \\    return rank(i257, n, 1 << 192);
        \\}
    ;
    const calls =
        \\export fn start() u8 {
        \\    return forward(1 << 192) * 10 + forward(0x1000000000000000000000000000000000000000000000000) +
        \\        forward(-1 << 192) + forward(1 << 193) + rank(i257, -1 << 256, 0);
        \\}
    ;
    const valid = rank ++ forward ++ calls;
    try tests.checkSource(&s, valid, "start", 27);
    try testing.expectEqual(8, s.committed.?.units.count());
    inline for (.{ "1 << 256", "-0x10000000000000000000000000000000000000000000000000000000000000001" }) |bad| {
        const source = rank ++ forward ++ "export fn start() u8 { return forward(1 << 201) + rank(i257, " ++ bad ++ ", 0); }";
        try testing.expectError(error.ArgumentOutOfRange, s.begin(source, "start"));
        try testing.expectEqual(257, s.diagnostic.?.reason.wide_out_of_range.bits);
        // Change the file to force replay instead of a same-input relink.
        try tests.checkSource(&s, valid ++ "\n// rejected " ++ bad, "start", 27);
        try testing.expectEqual(8, s.committed.?.reused);
    }
    const edited = "noinline fn rank(comptime T: type, comptime a: T, comptime b: T) u8 { return if (b < a) 5 else 1; }\n" ++ forward ++ calls;
    try tests.checkSource(&s, edited, "start", 18);
    try testing.expectEqual(4, s.committed.?.reused);
}

test "u128 comptime arguments distinguish the high bit and reuse equivalent literals" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const calls =
        \\noinline fn high(comptime n: u128) u8 {
        \\    if (n == 0xffffffffffffffffffffffffffffffff) return 4;
        \\    return if (n >= 1 << 127) 2 else 1;
        \\}
        \\fn relay(comptime T: type, comptime n: T) u8 { return high(n); }
        \\export fn start() u8 {
        \\    return relay(u128, 1 << shift()) + relay(u128, 0x80000000000000000000000000000000) +
        \\        high(0) + high(0xffffffffffffffffffffffffffffffff);
        \\}
    ;
    try tests.checkSource(&s, "fn shift() u8 { return 127; }\n" ++ calls, "start", 9);
    try testing.expectEqual(5, s.committed.?.units.count());
    try testing.expectError(error.ArgumentOutOfRange, s.begin("fn shift() u8 { return 128; }\n" ++ calls, "start"));
    try tests.checkSource(&s, "fn shift() u8 { return 126; }\n" ++ calls, "start", 8);
    try testing.expectEqual(7, s.committed.?.units.count());
    try testing.expectEqual(4, s.committed.?.reused);
}

test "dependent comptime integers check the logical range before padding" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix =
        \\noinline fn check(comptime T: type, comptime a: T, comptime b: T) !void {
        \\    if (a == b) return error.Same;
        \\}
        \\test { try check(
    ;
    const suffix = "); }";
    inline for (.{ "i1, 0, 1", "i3, -5, 0", "i3, 0, 4", "u3, -1, 0", "u3, 0, 8", "u64, 0, 18446744073709551616" }) |args| {
        _ = try s.requestTests("root.zig", &.{});
        try testing.expectError(error.ArgumentOutOfRange, s.supply(prefix ++ args ++ suffix));
    }
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(prefix ++ "i1, 0, -1" ++ suffix));
}

test "forward typed constants but reject runtime values" {
    const helpers =
        \\fn take(comptime T: type, comptime n: T, x: @TypeOf(n), comptime add: bool) T { return if (add) x + n else x - n; }
        \\fn wrap(comptime n: i8, comptime add: bool, x: i8) i8 { return take(i8, n, x, !add); }
        \\fn choose(comptime T: type, comptime a: T, comptime b: bool, x: T) T { return if (b) a else x; }
        \\
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(helpers ++ "export fn start() i8 { return if (choose(bool, true, true, false)) wrap(-12, true, 30) else 0; }", "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    try testing.expectError(error.ArgumentOutOfRange, session.compile(helpers ++ "export fn start() i8 { return wrap(128, true, 0); }", "start"));
    inline for (.{
        "fn run(x: i8) i8 { return wrap(x, false, 1); }",
        "fn run(x: i8) i8 { return wrap(1, x == 0, 1); }",
    }) |run| {
        try testing.expectError(error.RuntimeArgument, session.compile(helpers ++ run ++ "export fn start() i8 { return run(1); }", "start"));
    }
}

test "generic instances follow demand, signatures and body edits" {
    const id = "fn id(comptime T: type, x: T) T { return x; }\n";
    const inc = "fn id(comptime T: type, x: T) T { return x + 1; }\n";
    const wide = "fn id(comptime T: type, x: T) u32 { return x + 1; }\n";
    const both = "export fn start() u32 { return id(u8, 3) + id(u16, 530) - 500 + id(u8, 9); }";
    const one = "export fn start() u32 { return id(u16, 530) - 500; }";
    const pad = "fn cold(comptime T: type) T { @compileError(\"cold\"); }\n";
    try checkRevisions(&.{
        .{ id ++ both, 42, 3, 0 },
        .{ pad ++ id ++ both, 42, 3, 3 },
        .{ inc ++ both, 45, 3, 1 },
        .{ wide ++ both, 45, 3, 0 },
        .{ wide ++ one, 31, 2, 1 },
        .{ wide ++ both, 45, 3, 1 },
    });
}

test "private array borrows preserve extent and element type on replay" {
    const head = "fn pick(comptime T: type, comptime n: usize, p: *const [n]T, i: usize) T { return p[i]; }\n";
    const tail =
        \\fn forward(p: *const [2]u16, i: usize) u16 {
        \\    const copy = p.*;
        \\    return pick(u16, 2, p, i) + copy[0];
        \\}
        \\export fn start() u16 {
        \\    const data = [_]u16{ 300, 17, 25 };
        \\    return forward(data[1..3], 1);
        \\}
    ;
    try checkRevisions(&.{
        .{ head ++ tail, 42, 3, 0 },
        .{ "const pad = 1;\n" ++ head ++ tail, 42, 3, 3 },
    });
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    const call = "export fn start() u8 { return first(\"ab\"); }";
    try tests.checkSource(&session, "fn first(p: *const [2]u8) u8 { return p[0]; }" ++ call, "start", 'a');
    try testing.expectError(error.TypeMismatch, session.compile("fn first(p: *const [3]u8) u8 { return p[0]; }" ++ call, "start"));
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "export fn start() u8 { return pick(u8, 1, \"ab\", 0); }", "start"));
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "export fn start() i8 { return pick(i8, 2, \"ab\", 0); }", "start"));
    const forward = "fn f(s: []const u8) u8 { return pick(u8, 2, s, 0); } export fn start() u8 { return f(\"ab\"); }";
    try tests.checkSource(&session, head ++ "inline " ++ forward, "start", 'a');
    try testing.expectError(error.TypeMismatch, session.begin(head ++ forward, "start"));
}

test "inline and ordinary calls keep mutable slices distinct from aliased const arrays" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    inline for (.{ "", "inline " }) |prefix| {
        try tests.checkSource(&session, prefix ++
            \\fn change(comptime T: type, dst: []T, src: *const [2]T, n: T) T {
            \\    const before = src.*;
            \\    dst[1] = n;
            \\    return before[1] + src[1];
            \\}
            \\export fn start() u8 {
            \\    var a = [_]u8{ 9, 4, 12 };
            \\    const sum = change(u8, a[1..], a[1..3], 15);
            \\    return sum + a[2];
            \\}
        , "start", 42);
        try testing.expectError(error.TypeMismatch, session.begin(prefix ++
            \\fn forward(src: *const [2]u8) void { write(src); }
            \\fn write(dst: []u8) void { dst[0] = 1; }
            \\export fn start() u8 { forward("ab"); return 0; }
        , "start"));
    }
}

test "array pointer and trailing scalar fit in the final two private slots" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(
        \\fn last(_: []const u8, _: []const u8, _: []const u8, _: []const u8,
        \\    _: []const u8, _: []const u8, _: []const u8, p: *const [2]u8, n: u8) u8 {
        \\    return p[1] + n;
        \\}
        \\export fn start() u8 { return last("", "", "", "", "", "", "", "a!", 9); }
    , "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "dereferencing a borrowed array snapshots it before a write through another pointer" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn read(a: *const [2]u8, p: *u8) u8 {
        \\    const before = a.*;
        \\    p.* = 21;
        \\    if (@as(u16, @bitCast(before)) != 0x1401) return 0;
        \\    return before[1] + a.*[1];
        \\}
        \\fn first(p: *const [2]u8) u8 { return p[0]; }
        \\export fn start() u8 {
        \\    var a = [_]u8{ 1, 20 };
        \\    return read(&a, &a[1]) + first(&.{ 1, 9 });
        \\}
    , "start", 42);
}

test "generic byte folds take a named runtime order and a computed shift type" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    try session.begin(
        \\const Order = enum { big, little };
        \\fn shiftType(comptime T: type) type {
        \\    const bits: u16 = @typeInfo(T).int.bits;
        \\    const width = 16 - @clz(bits - 1);
        \\    return @Int(.unsigned, width);
        \\}
        \\fn fold(comptime T: type, bytes: []const u8, order: Order) T {
        \\    const bits = @typeInfo(T).int.bits;
        \\    const sign = @typeInfo(T).int.signedness;
        \\    const W = @Int(sign, @max(16, bits));
        \\    var n: W = 0;
        \\    switch (order) {
        \\        .big => { for (bytes) |b| { n = (n << 8) | b; } },
        \\        .little => {
        \\            const S = shiftType(W);
        \\            for (bytes, 0..) |b, i| { n = n | (@as(W, b) << @as(S, @intCast(i * 8))); }
        \\        },
        \\    }
        \\    return @truncate(n);
        \\}
        \\fn probe(a: u8, b: u8, c: u8, d: u8, len: usize, little: bool) u32 {
        \\    const bytes = [_]u8{ a, b, c, d };
        \\    if (little) return fold(u32, bytes[0..len], .little);
        \\    return fold(u32, bytes[0..len], .big);
        \\}
        \\export fn start() u32 { return probe(1, 2, 3, 4, 4, false); }
    , "start");
    var stack: [3]ir.Frame = undefined;
    var scratch: [256]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&session, "root.zig:probe", &mem);
    for ([_][4]u8{ .{ 0, 0, 0, 0 }, .{ 255, 255, 255, 255 }, .{ 128, 0, 37, 254 } }) |bytes| {
        for (0..5) |len| for (0..2) |little| {
            var expected: u64 = 0;
            for (0..len) |i| expected = expected * 256 + bytes[if (little == 1) len - i - 1 else i];
            const args = [_]u64{ bytes[0], bytes[1], bytes[2], bytes[3], len, little };
            mem.reset();
            try testing.expectEqual(expected, try graph.execute(&args, &stack, &scratch, .{ .blocks = 64 }, &mem));
        };
    }
}

test "generic calls forward named runtime parameters and recheck edited tags" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const types = @import("types.zig");
        \\const Base = u8;
        \\fn put(buf: []u8, x: anytype, base: Base, mode: types.Mode) void {
        \\    buf[0] = x + base;
        \\    buf[1] = @intFromEnum(mode);
        \\}
        \\fn render(mode: types.Mode) u8 {
        \\    var buf: [2]u8 = undefined;
        \\    put(&buf, @as(u8, 3), 10, mode);
        \\    return buf[0] + buf[1];
        \\}
        \\export fn start() u8 { return render(.high); }
    };
    var types: Session.Source = .{ .path = "types.zig", .bytes = "pub const Mode = enum(u8) { low = 7, high = 42 };" };
    try tests.checkFiles(&s, &.{ root, types }, "start", 55);
    types.bytes = "pub const Mode = enum(u8) { high = 9, low = 7 };";
    try tests.checkFiles(&s, &.{ root, types }, "start", 22);
    types.bytes = "pub const Mode = enum(u8) { other = 9, low = 7 };";
    try testing.expectError(error.MissingMember, s.compileFiles(&.{ root, types }, "start"));
}

test "generic calls bind record literals to the callee and forward them by value" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const fmt = @import("fmt.zig");
        \\export fn start() u8 {
        \\    return fmt.render(@as(i8, -2), .{}) + fmt.render(@as(u8, 3), .{ .fill = 17 });
        \\}
    };
    const writer: Session.Source = .{ .path = "writer.zig", .bytes =
        \\const fmt = @import("fmt.zig");
        \\pub inline fn write(x: anytype, options: fmt.Options) u8 {
        \\    switch (@TypeOf(x)) {
        \\        comptime_int => @compileError("expected a runtime integer"),
        \\        else => switch (@typeInfo(@TypeOf(x)).int.signedness) {
        \\            .signed => return @abs(x) + options.fill,
        \\            .unsigned => {},
        \\        },
        \\    }
        \\    return x + options.fill;
        \\}
    };
    const render =
        \\pub fn render(x: anytype, options: Options) u8 {
        \\    return @import("writer.zig").write(x, options);
        \\}
    ;
    var fmt: Session.Source = .{ .path = "fmt.zig", .bytes = "pub const Options = struct { fill: u8 = 20 };\n" ++ render };
    try tests.checkFiles(&s, &.{ root, fmt, writer }, "start", 42);
    fmt.bytes = "pub const Options = struct { pad: u8 = 1, fill: u8 = 7 };\n" ++ render;
    try tests.checkFiles(&s, &.{ root, fmt, writer }, "start", 29);
}

test "a field switch on @TypeOf distinguishes equal-layout extern records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = extern struct { n: u8 };
        \\const B = extern struct { n: u8 };
        \\const Out = struct { second: bool, n: u8 };
        \\fn classify(x: anytype) Out {
        \\    return .{
        \\        .second = switch (@TypeOf(x)) {
        \\            A => false,
        \\            B => true,
        \\            else => @compileError("bad type"),
        \\        },
        \\        .n = x.n,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const a = classify(A{ .n = 11 });
        \\    const b = classify(B{ .n = 31 });
        \\    if (a.second or !b.second) return 0;
        \\    return a.n + b.n;
        \\}
    , "start", 42);
}

test "generic record returns preserve both mantissa words across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Decimal(comptime T: type) type {
        \\    return struct { mantissa: T, exponent: i32, sign: bool };
        \\}
        \\noinline fn make(comptime T: type, n: T) Decimal(T) {
        \\    return .{ .mantissa = n, .exponent = -17, .sign = true };
        \\}
        \\export fn start() u8 {
        \\    const d = make(u128,
    ;
    const tail =
        \\);
        \\    if (d.mantissa >> 64 != 0xfedcba9876543210) return 1;
        \\    if (@as(u64, @truncate(d.mantissa)) != 0x0123456789abcdef) return 2;
        \\    if (d.exponent != -17 or !d.sign) return 3;
        \\    return 42;
        \\}
    ;
    const original = head ++ "0xfedcba98765432100123456789abcdef" ++ tail;
    try tests.checkSource(&s, original, "start", 42);
    try tests.checkSource(&s, head ++ "0x7edcba98765432100123456789abcdef" ++ tail, "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "true" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "0xfedcba98765432100123456789abcdee" ++ tail, "start", 2);
    try tests.checkSource(&s, original, "start", 42);
}

test "generic record fields resolve enum literals in the defining file across edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Mode = enum { second, first };
        \\fn score(x: anytype, opts: lib.Options) usize {
        \\    return x + (opts.width orelse 2) + @backingInt(opts.mode);
        \\}
        \\export fn start() usize {
        \\    return score(@as(usize, 1), .{}) * 10 + score(@as(usize, 2), .{ .width = 4, .mode = .second });
        \\}
    };
    const options = "pub const Options = struct { width: ?usize = null, mode: Mode = .first };\n";
    var lib: Session.Source = .{ .path = "lib.zig", .bytes = options ++ "const Mode = enum { first, second };" };
    try tests.checkFiles(&s, &.{ root, lib }, "start", 37);
    lib.bytes = options ++ "const Mode = enum { second, first };";
    try tests.checkFiles(&s, &.{ root, lib }, "start", 46);
}

test "generic method result follows a sibling type alias and freezes option fields across edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const source =
        \\const Wrapper = struct {
        \\    const Self = @This();
        \\    inner: Set,
        \\    pub const Iterator = Set.Iterator;
        \\    pub fn iterator(self: *const Self, comptime options: Options) Iterator(options) {
        \\        return self.inner.iterator(options);
        \\    }
        \\};
        \\const Set = struct {
        \\    const Self = @This();
        \\    mask: u8,
        \\    pub fn iterator(self: *const Self, comptime options: Options) Iterator(options) {
        \\        return Iterator(options).init(self.mask);
        \\    }
        \\    pub fn Iterator(comptime options: Options) type { return Word(u8, options); }
        \\};
        \\fn Word(comptime T: type, comptime options: Options) type {
        \\    const direction = options.direction;
        \\    const kind = options.kind;
        \\    return struct {
        \\        const Self = @This();
        \\        bits: T,
        \\        fn init(mask: T) Self { return .{ .bits = mask }; }
        \\        pub fn next(self: *const Self) T {
        \\            const n = switch (direction) { .forward => self.bits, .reverse => self.bits + 1 };
        \\            return if (kind == .set) n else n + 2;
        \\        }
        \\    };
        \\}
        \\fn score(a: anytype) u8 {
        \\    var first = a.iterator(.{});
        \\    var second = a.iterator(.{ .direction = .reverse });
        \\    var third = a.iterator(.{ .kind = .unset });
        \\    return first.next() * 40 + second.next() * 6 + third.next();
        \\}
        \\export fn start() u8 {
        \\    var a: Wrapper = .{ .inner = .{ .mask = 3 } };
        \\    return score(&a);
        \\}
        \\const Options = struct {
        \\    pub const Direction = enum { forward, reverse };
        \\    pub const Kind = enum { set, unset };
        \\    kind: Kind = .set,
        \\    direction: Direction =
    ;
    try tests.checkSource(&s, source ++ ".forward };", "start", 149);
    try tests.checkSource(&s, source ++ ".reverse };", "start", 190);
    try tests.checkSource(&s, source ++ ".forward };", "start", 149);
    try testing.expect(s.committed.?.reused != 0);
}

test "factory method accepts a captured wide parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Word(comptime T: type) type {
        \\    return struct {
        \\        fn high(x: T) u8 { return @intCast(x >> 64); }
        \\    };
        \\}
        \\export fn start() u8 { return Word(u128).high(@as(u128, 27) << 64); }
    , "start", 27);
}

test "empty array literal initializes a wide slice in a factory return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn View(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        words: []const T,
        \\        last: T,
        \\        fn init(x: T) Self {
        \\            return Self{ .words = &[_]T{}, .last = x };
        \\        }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const v = View(u128).init(@as(u128, 19) << 64);
        \\    return v.words.len + @as(usize, @intCast(v.last >> 64));
        \\}
    , "start", 19);
}

test "factory record with a slice of wide words" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Pair(comptime T: type) type {
        \\    return struct { bits: T, words: []const T };
        \\}
        \\fn Buffer(comptime T: type) type {
        \\    return struct {
        \\        data: [2]T,
        \\        fn make(self: *const @This()) Pair(T) {
        \\            return .{ .bits = 3, .words = &self.data };
        \\        }
        \\    };
        \\}
        \\export fn start() usize {
        \\    var a = Buffer(u128){ .data = @splat(5) };
        \\    a.data[1] = @as(u128, 13) << 64;
        \\    const p = a.make();
        \\    return p.words.len + @as(usize, @intCast(p.words[1] >> 64));
        \\}
    , "start", 15);
}

test "generic method result keeps outer type and inner option captures" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const source =
        \\const Options = struct { reverse: bool = false };
        \\fn Set(comptime T: type) type {
        \\    return struct {
        \\        mask: T,
        \\        fn iterator(self: *const @This(), comptime options: Options) Iterator(options) {
        \\            return .{ .bits = self.mask };
        \\        }
        \\        fn Iterator(comptime options: Options) type { return Word(options.reverse); }
        \\        fn Word(comptime reverse: bool) type {
        \\            return struct {
        \\                bits: T,
        \\                fn next(self: *const @This()) T { return if (reverse) self.bits + 1 else self.bits; }
        \\            };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var a: Set(u8) = .{ .mask = 3 };
        \\    var first = a.iterator(.{});
    ;
    try tests.checkSource(&s, source ++
        \\    first = a.iterator(.{ .reverse = false });
        \\    var second = a.iterator(.{ .reverse = true });
        \\    return first.next() * 10 + second.next();
        \\}
    , "start", 34);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "first = a.iterator(.{ .reverse = true }); return first.next(); }", "start"));
}

test "a nested method passes a record constant through a captured type alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Other = struct { n: u8 };
        \\const Row = struct {
        \\    n: u8,
        \\    pub const first =
    ;
    const tail =
        \\};
        \\fn read(row: Row) u8 { return row.n; }
        \\fn Table(comptime R: type) type {
        \\    return struct {
        \\        const Entry = R;
        \\        const Cursor = struct {
        \\            fn get() u8 { return read(Entry.first); }
        \\        };
        \\    };
        \\}
        \\export fn start() u8 { return Table(Row).Cursor.get(); }
    ;
    try tests.checkSource(&s, head ++ " Row{ .n = 42 };" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ " Row{ .n = 17 };" ++ tail, "start", 17);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " Other{ .n = 17 };" ++ tail, "start"));
}

test "record initializer reads a constant of a projected factory type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Row(comptime n: usize) type {
        \\    return struct {
        \\        const Self = @This();
        \\        cells: [n]u8,
        \\        used: usize,
        \\        pub const blank: Self = .{ .cells = @splat(40), .used = n };
        \\    };
        \\}
        \\fn Table(comptime n: usize) type {
        \\    return struct { const Line = Row(n); row: Line };
        \\}
        \\fn Page(comptime n: usize) type {
        \\    return struct {
        \\        const Data = Table(n);
        \\        const Entry = Data.Line;
        \\        fn read() usize {
        \\            const data = Data{ .row = Entry.
    ;
    const end =
        \\ };
        \\            return data.row.cells[0] + data.row.used;
        \\        }
        \\    };
        \\}
        \\export fn start() usize { return Page(width).read(); }
        \\const width =
    ;
    try tests.checkSource(&s, source ++ "blank" ++ end ++ "2;", "start", 42);
    try testing.expectError(error.MissingMember, s.begin(source ++ "absent" ++ end ++ "2;", "start"));
    try tests.checkSource(&s, source ++ "blank" ++ end ++ "3;", "start", 43);
}

test "by-value parameter follows a sibling factory member across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Row(comptime n: usize) type { return struct { cells: [n]u8 }; }
        \\fn Table(comptime n: usize) type {
        \\    return struct { const Line = Row(n); };
        \\}
        \\fn Page(comptime n: usize) type {
        \\    return struct {
        \\        const Data = Table(n);
        \\        const Entry = Data.
    ;
    const end =
        \\;
        \\        fn read(line: Entry) u8 { return line.cells[n - 1]; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const row: Row(width) = .{ .cells = @splat(40 + width) };
        \\    return Page(width).read(row);
        \\}
        \\const width =
    ;
    try tests.checkSource(&s, source ++ "Line" ++ end ++ "2;", "start", 42);
    try testing.expectError(error.MissingMember, s.begin(source ++ "Missing" ++ end ++ "2;", "start"));
    try tests.checkSource(&s, source ++ "Line" ++ end ++ "3;", "start", 43);
}

test "method takes a sibling factory call alias with specialized fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Row(comptime T: type, comptime n: u8) type {
        \\    return struct { cells: [n]T };
        \\}
        \\fn Page(comptime T: type, comptime width: u8) type {
        \\    return struct {
        \\        const Line = Row(T, width);
        \\        fn read(line: Line) u8 {
        \\            return @intCast(line.cells[width - 1] + @sizeOf(T) * width);
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const line: Row(Item, 3) = .{ .cells = .{ 1, 4, 9 } };
        \\    return Page(Item, 3).read(line);
        \\}
        \\const Item =
    ;
    try tests.checkSource(&s, source ++ "u8;", "start", 12);
    try tests.checkSource(&s, source ++ "u16;", "start", 15);
}

test "sibling factory signature projects a captured grid width across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Options = struct { height: u8, width: u8 };
        \\fn Row(comptime n: u8) type { return struct { cells: [n]u8 }; }
        \\fn Grid(comptime opts: Options) type {
        \\    return struct {
        \\        const Line = Row(opts.width);
        \\        const Sheet = struct {
        \\            line: Line,
        \\            fn width(line: Line) u8 { return @sizeOf(@TypeOf(line)); }
        \\        };
        \\        const View = struct { sheet: *const Sheet };
        \\        fn measure() u8 {
        \\            const sheet: Sheet = undefined;
        \\            const view: View = .{ .sheet = &sheet };
        \\            return @sizeOf(@TypeOf(view.sheet.*));
        \\        }
        \\    };
        \\}
        \\const A = Grid(.{ .height = 9, .width = 2 });
        \\export fn start() u8 {
        \\    if (A.Sheet.width(undefined) != A.measure()) return 1;
        \\    if (B.Sheet.width(undefined) != B.measure()) return 2;
        \\    return 10 * A.measure() + B.measure();
        \\}
        \\const B = Grid(.{ .height = 9, .width =
    ;
    try tests.checkSource(&s, source ++ "3 });", "start", 23);
    try tests.checkSource(&s, source ++ "5 });", "start", 25);
}

test "nested method takes a sibling record sized by the outer factory" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Format = struct { columns: u8, lines: u8 };
        \\fn Page(comptime format: Format) type {
        \\    return struct {
        \\        fn width() usize { return if (format.columns == 3) 5 else 7; }
        \\        const Row = struct {
        \\            cells: [size]u8,
        \\            const size = width() * format.lines;
        \\        };
        \\        const Reader = struct {
        \\            fn read(input: Row) u8 {
        \\                var row: Row = undefined;
        \\                row.cells = input.cells;
        \\                return @intCast(row.cells[row.cells.len - 1] + row.cells.len);
        \\            }
        \\        };
        \\        fn init(byte: u8) Row { return .{ .cells = @splat(byte) }; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const row = P.init(8);
        \\    return P.Reader.read(row);
        \\}
        \\const P = Page(.{ .lines = 4, .columns =
    ;
    try tests.checkSource(&s, source ++ "3 });", "start", 28);
    try tests.checkSource(&s, source ++ "6 });", "start", 36);
}

test "nested record method returns an array sized by the outer factory" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Format = struct { columns: u8, lines: u8 };
        \\fn Layout(comptime n: u8) type {
        \\    return struct {
        \\        cells: [n]u8,
        \\        const size = 2 * n;
        \\    };
        \\}
        \\fn Page(comptime format: Format) type {
        \\    return struct {
        \\        const Line = Layout(format.columns);
        \\        const width = Line.size * format.lines + 2;
        \\        const Row = struct {
        \\            line: Line,
        \\            fn fill(row: Row) [width]u8 { return @splat(row.line.cells[row.line.cells.len - 1]); }
        \\        };
        \\        fn init(byte: u8) Row {
        \\            var line: Line = undefined;
        \\            line.cells = @splat(byte);
        \\            return .{ .line = line };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const row = P.init(7);
        \\    const bytes = row.fill();
        \\    return @intCast(bytes[bytes.len - 1] + bytes.len);
        \\}
        \\const P = Page(.{ .lines = 2, .columns =
    ;
    try tests.checkSource(&s, source ++ "3 });", "start", 21);
    try tests.checkSource(&s, source ++ "8 });", "start", 41);
}

test "nested factory fields and methods share the outer integer result type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { reverse: bool = false };
        \\fn Box(comptime n: u16) type {
        \\    return packed struct(Word) {
        \\        const Word = @Int(.unsigned, n);
        \\        mask: Word,
        \\        fn bit(i: u7) Word { return @as(Word, 1) << i; }
        \\        fn set(self: *@This(), i: u7) void { self.mask = bit(i); }
        \\        fn iterator(self: *const @This(), comptime options: Options) Iterator(options) {
        \\            return .{ .bits = self.mask };
        \\        }
        \\        fn Iterator(comptime options: Options) type { return Inner(options.reverse); }
        \\        fn Inner(comptime reverse: bool) type {
        \\            return struct {
        \\                bits: Word,
        \\                fn read(self: *const @This()) u8 {
        \\                    return if (reverse) @bitSizeOf(Word) - @clz(self.bits) else @ctz(self.bits);
        \\                }
        \\            };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var a: Box(127) = .{ .mask = 3 };
        \\    a.set(119);
        \\    var it = a.iterator(.{ .reverse = true });
        \\    return it.read();
        \\}
    , "start", 120);
}

test "generic digit conversion uses reflected widths and a conditional switch operand" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Case = enum { lower, upper };
        \\fn digitChar(x: u8, case: Case) u8 {
        \\    return switch (x) {
        \\        0...9 => x + '0',
        \\        10...35 => x + ((if (case == .upper) @as(u8, 'A') else @as(u8, 'a')) - 10),
        \\        else => unreachable,
        \\    };
        \\}
        \\fn last(value: anytype, base: u8, case: Case) u8 {
        \\    const info = @typeInfo(@TypeOf(value)).int;
        \\    const bits = comptime @max(info.bits, 8);
        \\    const U = @Int(.unsigned, bits);
        \\    const magnitude: U = @abs(value);
        \\    return digitChar(@intCast(magnitude % base), case);
        \\}
        \\export fn start() u8 {
        \\    if (last(@as(i16, -32768), 10, .lower) != '8') return 1;
        \\    if (last(@as(u4, 15), 16, .upper) != 'F') return 2;
        \\    return last(@as(u8, 26), 16, .lower);
        \\}
    , "start", 'a');
}

test "reified integer parameters preserve sign and low bits across call storage boundaries" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\noinline fn raw(comptime n: usize, x: @Int(.signed, n)) @Int(.unsigned, n) {
        \\    return @as(@Int(.unsigned, n), @bitCast(x));
        \\}
        \\noinline fn signed(comptime n: usize, x: @Int(.unsigned, n)) @Int(.signed, n) {
        \\    return @as(@Int(.signed, n), @bitCast(x));
        \\}
        \\export fn start() u8 {
        \\    inline for (.{ 64, 65, 128, 129, 193 }) |n| {
        \\        const half = 1 << (n - 1);
        \\        if (raw(n, -half + 37) != half + 37) return 1;
        \\        if (signed(n, half + 37) != -half + 37) return 2;
        \\    }
        \\    return 0;
        \\}
    , "start", 0);
}

test "array results divide the inferred integer width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn bytes(x: anytype) [@typeInfo(@TypeOf(x)).int.bits / 3]u8 {
        \\    return @splat(9);
        \\}
        \\export fn start() usize {
        \\    const a = bytes(@as(u8, 1));
        \\    const b = bytes(@as(u16, 2));
        \\    return a.len * 10 + b.len;
        \\}
    , "start", 25);
    try testing.expectError(error.UnsupportedSignature, s.begin(
        \\fn bad(x: anytype) [@typeInfo(@TypeOf(x)).int.bits / 0]u8 { return @splat(0); }
        \\export fn start() usize { return bad(@as(u8, 1)).len; }
    , "start"));
}

test "inline bitcast stores both words into an unaligned byte array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn put(comptime T: type, dst: *[@divExact(@typeInfo(T).int.bits, 8)]u8, x: T) void {
        \\    dst.* = @bitCast(x);
        \\}
        \\fn write(bytes: []u8, bits: u128, at: usize) void {
        \\    put(u128, bytes[at..][0..16], bits);
        \\}
        \\export fn start() u8 {
        \\    var a: [22]u8 = @splat(0x55);
        \\    write(&a, 0xf102d334556677889abcdef0123456ab, 3);
        \\    if (a[2] != 0x55 or a[19] != 0x55) return 1;
        \\    if (a[3] != 0xab or a[10] != 0x9a or a[11] != 0x88) return 2;
        \\    return a[18];
        \\}
    , "start", 0xf1);
}

test "checked subslices feed inline integer loads and imported enum literals" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    const helper: Session.Source = .{ .path = "load.zig", .bytes =
        \\const Order = @import("order.zig").Order;
        \\pub inline fn load(comptime T: type, p: *const [@divExact(@typeInfo(T).int.bits, 8)]u8, order: Order) T {
        \\    const n: T = @bitCast(p.*);
        \\    return switch (order) { .keep => n, .swap => @byteSwap(n) };
        \\}
    };
    const root =
        \\const lib = @import("load.zig");
        \\fn parse(s: []const u8) u16 {
        \\    if (lib.load(u16, s[1..3], .swap) != 0x1234) return 1;
        \\    return lib.load(u16, s[1..3], .keep);
        \\}
    ;
    const order: Session.Source = .{ .path = "order.zig", .bytes = "pub const Order = enum { swap, keep, pub const other = 3; };" };
    const full: Session.Source = .{ .path = "root.zig", .bytes = root ++ "\nexport fn start() u16 { return parse(\"a\\x12\\x34\"); }" };
    try tests.checkFiles(&session, &.{ full, helper, order }, "start", 0x3412);
    const changed: Session.Source = .{ .path = order.path, .bytes = "pub const Order = enum { keep, other };" };
    try testing.expectError(error.MissingMember, session.compileFiles(&.{ full, helper, changed }, "start"));
    const short: Session.Source = .{ .path = "root.zig", .bytes = root ++ "\nexport fn start() u16 { return parse(\"ab\"); }" };
    try tests.checkFiles(&session, &.{ short, helper, order }, "start", error.OutOfBounds);
    const odd: Session.Source = .{ .path = "root.zig", .bytes = "export fn start() u7 { return @import(\"load.zig\").load(u7, \"\", .keep); }" };
    try testing.expectError(error.UnsupportedSignature, session.compileFiles(&.{ odd, helper, order }, "start"));
    const wide: Session.Source = .{ .path = "root.zig", .bytes =
        \\const load = @import("load.zig").load;
        \\fn read(bytes: []const u8) u128 {
        \\    return load(u128, bytes[1..17], .swap);
        \\}
        \\export fn start() u64 {
        \\    const x = read("_\x80\x01\x02\x03\x04\x05\x06\x07\x89\x0a\x0b\x0c\x0d\x0e\x0f\x10");
        \\    if (@as(u64, @truncate(x >> 64)) != 0x8001020304050607) return 1;
        \\    if (@as(u8, @truncate((x >> 60) & 0x3f)) != 0x38) return 2;
        \\    if (@as(u8, @truncate(x >> 127)) != 1) return 3;
        \\    const masked = x & 0xf00000000000000f000000000000ff00;
        \\    if (@as(u64, @truncate(masked >> 64)) != 0x8000000000000007) return 4;
        \\    if (@as(u64, @truncate(masked & x)) != 0x0f00) return 5;
        \\    return @truncate(x);
        \\}
    };
    try tests.checkFiles(&session, &.{ wide, helper, order }, "start", 0x890a0b0c0d0e0f10);
}

test "generic slices share an instance per element type across edits" {
    const params = "fn pick(comptime T: type, a: []const T, b: []const T) ";
    const guard = "{ if (a.len != b.len) return a[1]; ";
    const pick = params ++ "T " ++ guard ++ "return b[0]; }\n";
    const calls =
        \\export fn start() u16 {
        \\    const xs = [_]u16{ 9, 530, 33 };
        \\    return pick(u16, xs[0..], xs[1..]) - 500 + pick(u8, "xy", "\x05z") + pick(u8, "x\x07", "");
        \\}
    ;
    try checkRevisions(&.{
        .{ pick ++ calls, 42, 3, 0 },
        .{ "const pad = 0;\n" ++ pick ++ calls, 42, 3, 3 },
        .{ params ++ "T " ++ guard ++ "return b[1]; }\n" ++ calls, 159, 3, 1 },
        .{ params ++ "u16 " ++ guard ++ "return b[1]; }\n" ++ calls, 159, 3, 0 },
    });
}

test "mutable slice calls write into the caller's array across edits" {
    const head = "fn bump(comptime T: type, xs: []T, i: usize) void { xs[i] += ";
    const calls =
        \\fn change(bytes: []u8) void {
        \\    bytes[0] = 12;
        \\    bump(u8, bytes[1..], 1);
        \\}
        \\export fn start() u16 {
        \\    var a = [_]u8{ 1, 3, 23 };
        \\    var b: [2]u16 = .{ 2, 501 };
        \\    change(&a);
        \\    bump(u16, &b, 1);
        \\    return b[1] - 500 + a[0] + a[2];
        \\}
    ;
    try checkRevisions(&.{
        .{ head ++ "7; }\n" ++ calls, 50, 4, 0 },
        .{ head ++ "9; }\n" ++ calls, 54, 4, 2 },
    });
}

test "generic slices distinguish boolean and floating elements across edits" {
    const source =
        \\fn same(comptime T: type, a: []const T, b: []const T) bool {
        \\    if (a.len != b.len) return false;
        \\    for (a, b) |x, y| if (x != y) return false;
        \\    return true;
        \\}
        \\fn change(comptime T: type, xs: []T, value: T) []const T {
        \\    xs[1] = value;
        \\    return xs[1..];
        \\}
        \\fn update(xs: []f32) bool {
        \\    const tail = change(f32, xs, 4.0);
        \\    xs[1] += 0.5;
        \\    return same(f32, tail, &[_]f32{4.5});
        \\}
        \\export fn start() u8 {
        \\    var xs = [_]f32{ 2.5, -1.25 };
        \\    if (!update(&xs) or xs[0] != 2.5 or xs[1] != 4.5) return 0;
        \\    var flags = [_]bool{ true, false };
        \\    const view = change(bool, &flags, true);
        \\    if (!flags[1] or !same(f64, &[_]f64{-0.0}, &[_]f64{0.0})) return 0;
        \\    return @intFromBool(same(bool, view, &[_]bool{
    ;
    try checkRevisions(&.{
        .{ source ++ "false})); }", 0, 7, 0 },
        .{ source ++ "true})); }", 1, 7, 6 },
    });
}

test "generic slices require matching elements and runtime storage" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    const size = "fn size(comptime T: type, xs: []const T) usize { return xs.len; }\n";
    const call = "export fn start() usize { return size(u8, \"abc\"); }";
    const image = try session.compile(size ++ call, "start");
    defer gpa.free(image);
    try tests.checkSource(&session,
        \\fn view(comptime T: type, xs: []const T) []const T { return xs; }
        \\export fn start() u8 {
        \\    const flags = [_]u1{ 0, 1, 0 };
        \\    const values = [_]i17{ 7, -65536, 9 };
        \\    const zeros = [_]u0{ 0, 0 };
        \\    if (view(u0, &zeros).len != 2) return 98;
        \\    if (view(i17, &values)[1] != -65536) return 99;
        \\    return view(u1, &flags)[1];
        \\}
    , "start", 1);
    try testing.expectError(error.TypeMismatch, session.compile(size ++ "export fn start() usize { return size(u5, \"abc\"); }", "start"));
    try testing.expectError(error.TypeMismatch, session.compile(size ++ "export fn start() usize { return size(i8, \"abc\"); }", "start"));
    try testing.expectError(error.TypeMismatch, session.compile(size ++ "export fn start() usize { return size(bool, \"abc\"); }", "start"));
    try testing.expectError(error.TypeMismatch, session.compile(size ++ "export fn start() usize { return size(f32, &[_]u32{1}); }", "start"));
    try testing.expectError(error.UnsupportedBody, session.begin(
        \\fn view(comptime T: type, xs: []T) []T { return xs; }
        \\fn leak() []f32 { var xs = [_]f32{1.5}; return view(f32, &xs); }
        \\export fn start() usize { return leak().len; }
    , "start"));
    try testing.expectError(error.TypeMismatch, session.begin("fn size(comptime T: type, xs: []T) usize { return xs.len; }\n" ++ call, "start"));
    try testing.expectError(error.UnsupportedSignature, session.compile("fn size(comptime T: type, comptime xs: []const T) usize { return xs.len; }\n" ++ call, "start"));
    try testing.expectError(error.UnsupportedSignature, session.compile("fn size(comptime T: type, xs: []const T) @TypeOf(xs) { return xs[0]; }\n" ++ call, "start"));
}

test "generic slices count two runtime slots and type arguments count none" {
    const params = "fn last(comptime T: type, " ++ tests.repeat("_: []const T, ", 31) ++ "xs: []const T";
    const body = ") usize { return xs.len; } export fn start() usize { return last(u8, " ++ tests.repeat("\"\", ", 31) ++ "\"end\"";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(params ++ body ++ "); }", "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 3 });
    const replay = try session.compile("const pad = 0;\n" ++ params ++ body ++ "); }", "start");
    defer gpa.free(replay);
    try testing.expectEqual(2, session.committed.?.reused);
    if (tests.native) try tests.execute(replay, .{ .exited = 3 });
    try testing.expectError(error.UnsupportedSignature, session.compile(params ++ ", _: u8" ++ body ++ ", 0); }", "start"));
    try testing.expectError(error.UnsupportedSignature, session.compile(params ++ ", _: []const T" ++ body ++ ", \"\"); }", "start"));
}

const Revision = struct { [:0]const u8, u8, usize, usize };

fn checkRevisions(cases: []const Revision) !void {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var session = Session.init(heap.allocator());
    defer session.deinit();
    for (cases) |case| {
        try tests.checkSource(&session, case[0], "start", case[1]);
        try testing.expectEqual(case[2], session.committed.?.units.count());
        try testing.expectEqual(case[3], session.committed.?.reused);
    }
}

test "erased comptime scalars distinguish undefined from zero through forwarding" {
    const source =
        \\fn leaf(comptime T: type, comptime x: T) u8 { _ = x; return @bitSizeOf(T); }
        \\fn pass(comptime T: type, comptime x: T) u8 { return leaf(T, x); }
        \\export fn start() u8 { return pass(i1, undefined) + pass(i1, 0) + pass(i1, undefined); }
    ;
    try checkRevisions(&.{
        .{ source, 3, 5, 0 },
        .{ "const unrelated = 1;\n" ++ source, 3, 5, 5 },
    });
}

test "undefined numeric arguments retain their type across comptime and runtime calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\noinline fn take(comptime T: type, value: T, n: u8) u8 {
        \\    if (@TypeOf(value) != T) unreachable;
        \\    return n;
        \\}
        \\fn leaf(comptime T: type, comptime x: T) u8 {
        \\    if (@TypeOf(x) != T) unreachable;
        \\    return take(T, x, 17);
        \\}
        \\fn pass(comptime T: type, comptime x: T) u8 { return leaf(T, x); }
        \\export fn start() u8 {
        \\    return pass(i1, undefined) + pass(u65, undefined) + pass(i1025, undefined) +
        \\        pass(f80, undefined) + pass(@Vector(3, f32), undefined);
        \\}
    , "start", 85);
    try testing.expectError(error.Uninitialized, s.compile(
        \\fn read(comptime T: type, comptime x: T) u8 { return @intFromBool(x == 0); }
        \\export fn start() u8 { return read(i65, undefined); }
    , "start"));
}

test "an undefined anytype argument supplies the next cast's result type without a read" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn take(x: anytype, y: @TypeOf(x)) u16 { return
    ;
    const suffix =
        \\; }
        \\export fn start() u16 { return comptime take(@as(u16, undefined), @truncate(0x99990222)); }
    ;
    try tests.checkSource(&s, prefix ++ " y" ++ suffix, "start", 0x222);
    try testing.expectError(error.Uninitialized, s.compile(prefix ++ " if (x == y) 0 else y" ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ " y" ++ suffix, "start", 0x222);
}

test "editing an erased parameter type rekeys its forwarded undefined value" {
    const prefix =
        \\fn width(comptime x: anytype) u8 { return @bitSizeOf(@TypeOf(x)); }
        \\fn pass(comptime x:
    ;
    const suffix =
        \\) u8 { return width(x); }
        \\export fn start() u8 { return width(@as(i1, undefined)) + width(@as(u1, undefined)) + pass(undefined); }
    ;
    const first = prefix ++ "u8" ++ suffix;
    const edited = prefix ++ "u16" ++ suffix;
    try checkRevisions(&.{
        .{ first, 10, 5, 0 },
        .{ edited, 18, 5, 2 },
        .{ edited, 18, 5, 5 },
        .{ first, 10, 5, 2 },
    });
}

test "only a type-guaranteed integer comparison can ignore an undefined local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    var x: i4 = undefined;
        \\    _ = &x;
        \\    if (-8 > x) @compileError("below minimum");
        \\    const y: u130 = undefined;
        \\    if (y >= (1 << 130)) @compileError("above maximum");
        \\    return @intFromBool(
    ;
    try tests.checkSource(&s, prefix ++ "x <= 7); }", "start", 1);
    try testing.expectError(error.Uninitialized, s.compile(prefix ++ "x < 7); }", "start"));
    try testing.expectError(error.Uninitialized, s.compile(prefix ++ "x +% 1 <= 7); }", "start"));
    try testing.expectError(error.Uninitialized, s.compile(prefix ++ "y == 0); }", "start"));
}

test "reading a forwarded undefined comptime argument fails at the comparison" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn leaf(comptime T: type, comptime x: T) u8 { return if (x == 0) 1 else 2; }
        \\fn pass(comptime T: type, comptime x: T) u8 { return leaf(T, x); }
        \\export fn start() u8 { return pass(i1, undefined); }
    ;
    try testing.expectError(error.Uninitialized, s.compile(source, "start"));
    const span = s.diagnostic.?.span;
    try testing.expectEqualStrings("x == 0", source[span.start..span.end]);
    try testing.expectEqualStrings("use of undefined value here causes illegal behavior", s.diagnostic.?.reason.lowering);
}

test "generic peer types preserve runtime checks, literals and mixed widths" {
    const helpers =
        \\fn check(ok: bool) void { @disableInstrumentation(); if (!ok) unreachable; }
        \\fn limit(x: anytype, lo: anytype, hi: anytype) @TypeOf(x, lo, hi) {
        \\    check(lo <= hi);
        \\    return @max(lo, @min(x, hi));
        \\}
        \\fn sum(x: anytype, y: anytype) @TypeOf(x, y) { return x + y; }
        \\fn pass(x: u8, lo: i8, hi: i16) i16 { return limit(x, lo, hi); }
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(helpers ++
        \\export fn start() i16 { return pass(8, 30, 300) + sum(5, 3) + sum(2, @as(u8, 2)); }
    , "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    const trap = try s.compile(helpers ++ "export fn start() i16 { return pass(1, 3, 2); }", "start");
    defer gpa.free(trap);
    if (tests.native) try tests.execute(trap, .{ .signal = .ILL });
    const bad = "fn pick(x: anytype, y: anytype) @TypeOf(x, y) { return x; }";
    try testing.expectError(error.UnsupportedMixedSign, s.compile(bad ++ "export fn start() i8 { return pick(@as(i8, 1), @as(u8, 2)); }", "start"));
    try testing.expectError(error.TypeMismatch, s.compile(bad ++ "export fn start() u8 { return pick(true, 2); }", "start"));
}

test "runtime vector reduction guards a generic vector return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\fn checked(a: anytype, b: anytype) @TypeOf(a) {
        \\    check(@reduce(.And, a <= b));
        \\    return a;
        \\}
        \\export fn start() u8 {
        \\    const a = @Vector(3, f32){ 1, 42, -3 };
        \\    const b = @Vector(3, f32){ 2, 42,
    ;
    const tail = " }; return @intFromFloat(checked(a, b)[1]); }";
    try tests.checkSource(&s, source ++ "0" ++ tail, "start", 42);
    const trap = try s.compile(source ++ "-4" ++ tail, "start");
    defer testing.allocator.free(trap);
    if (tests.native) try tests.execute(trap, .{ .signal = .ILL });
}

test "generic result peers project anonymous arguments directly and inside a factory" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return struct { value: T }; }
        \\fn first(z: anytype) @TypeOf(z.re, z.im) { return z.re; }
        \\fn second(z: anytype) Box(@TypeOf(z.re, z.im)) { return .{ .value = z.im }; }
        \\fn sum(x: f32, y: f64) f64 {
        \\    const a = first(.{ .re = x, .im = y });
        \\    const b = second(.{ .re = y, .im = x });
        \\    if (@TypeOf(a) != f64 or @TypeOf(b.value) != f64) return 0;
        \\    return a + b.value;
        \\}
        \\export fn start() u8 { return @intFromFloat(sum(21, 9)); }
    , "start", 42);
}

test "generic result peers widen projected fields in either order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = struct { re: f32, im: f64 };
        \\const B = struct { re: f64, im: f32 };
        \\fn first(z: anytype) @TypeOf(z.re, z.im) { return z.re; }
        \\export fn start() u8 {
        \\    const a = first(A{ .re = 3, .im = 4 });
        \\    const b = first(B{ .re = 39, .im = 6 });
        \\    if (@TypeOf(a) != f64 or @TypeOf(b) != f64) return 1;
        \\    return @intFromFloat(a + b);
        \\}
    , "start", 42);
}

test "generic vector result peers widen lanes in either order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const pick =
        \\fn pick(a: anytype, b: anytype, c: anytype) @TypeOf(c, a, b) { return a; }
    ;
    try tests.checkSource(&s, pick ++
        \\export fn start() u8 {
        \\    const a = @Vector(3, f32){1, 42, 3};
        \\    const b = @Vector(3, f64){4, 5, 6};
        \\    const x = pick(a, b, a);
        \\    const y = comptime pick(b, a, b);
        \\    if (@TypeOf(x) != @Vector(3, f64) or @TypeOf(y) != @Vector(3, f64)) return 1;
        \\    if (y[2] != 6) return 2;
        \\    return @intFromFloat(x[1]);
        \\}
    , "start", 42);
    const bad = pick ++ "export fn start() u8 { const a = @Vector(3,u8){1,2,3}; _ = pick(a, a, ";
    try testing.expectError(error.TypeMismatch, s.begin(bad ++ "@Vector(2,f32){1,2}); return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(bad ++ "@as(f32, 2)); return 0; }", "start"));
    try testing.expectError(error.UnsupportedMixedSign, s.begin(bad ++ "@Vector(3,i8){1,2,3}); return 0; }", "start"));
}

test "parameter peers and known equal-width peers resolve in query order" {
    try checkRevisions(&.{.{
        \\fn pick(x: anytype, y: anytype, z: @TypeOf(y, x)) @TypeOf(x, y) { return z; }
        \\fn choose(comptime x: i8, y: anytype) @TypeOf(y, x) { return y; }
        \\export fn start() u8 {
        \\    if (!pick(true, false, true)) return 1;
        \\    if (pick(@as(u8, 1), @as(u16, 2), 300) != 300) return 2;
        \\    if (pick(3, 4, 99) != 99) return 3;
        \\    return choose(1, @as(u8, 242)) - 200;
        \\}
        ,
        42,
        4,
        0,
    }});
}

test "a type switch passes the selected namespace address through comptime anytype" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\const A = struct { const T = u64; fn get() u8 { return 3; } };
        \\const B = struct { const T = u128; fn get() u8 { return 7; } };
        \\fn read(comptime T: type, comptime ns: anytype) u8 {
        \\    if (T != ns.T) @compileError("wrong namespace");
        \\    return ns.get();
        \\}
        \\fn pick(comptime T: type) u8 {
        \\    const p = switch (T) {
        \\        u64 => if (@import("builtin").mode == .small) &B else &A,
        \\        u128 => &B,
        \\        else => unreachable,
        \\    };
        \\    return read(T, p);
        \\}
        \\export fn start() u8 { return 10 * pick(u64) + pick(u128); }
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 37 });
}

test "switch on peer type selects a primitive label or captures the actual type" {
    const helper =
        \\fn width(a: anytype, b: anytype) u16 {
        \\    const N = switch (@TypeOf(a, b)) {
        \\        u8, u16 => u32,
        \\        comptime_int => u16,
        \\        else => |T| T,
        \\    };
        \\    if (@typeInfo(N) != .int or @typeInfo(N).int.signedness != .unsigned) @compileError("unsigned only");
        \\    return @typeInfo(N).int.bits;
        \\}
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(helper ++
        \\export fn start() u16 { return width(@as(u8, 1), @as(u16, 2)) + width(1, 2) + width(@as(u64, 1), 2); }
    , "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 112 });
    try testing.expectError(error.ComptimeError, s.compile(helper ++ "export fn start() u16 { return width(true, false); }", "start"));
    try testing.expectError(error.ComptimeError, s.compile(helper ++ "export fn start() u16 { return width(@as(i8, 1), 2); }", "start"));
}

test "explicit comptime reads follow scalar value instances across edits" {
    const head =
        \\fn add(comptime n: i32, x: i32) i32 { return (comptime n) + x; }
        \\export fn start() i32 { return add(2, 5) + add(2, 7) + add(
    ;
    try checkRevisions(&.{
        .{ head ++ "-3, 8); }", 21, 3, 0 },
        .{ head ++ "2, 9); }", 27, 2, 1 },
        .{ head ++ "3, 9); }", 28, 3, 1 },
    });
}

test "specializing a scalar type does not freeze its runtime value" {
    var session = Session.init(testing.allocator);
    defer session.deinit();
    try testing.expectError(error.RuntimeArgument, session.compile(
        \\fn read(x: anytype) u8 { return comptime x; }
        \\export fn start() u8 { return read(@as(u8, 7)); }
    , "start"));
}

test "anytype forwarding keeps float peers concrete only when a peer supplies a width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const helpers =
        \\fn choose(a: anytype, b: anytype, x: @TypeOf(a, b)) @TypeOf(b, a) { return x; }
        \\fn relay(x: anytype) @TypeOf(x) { return choose(1.0, x, x); }
        \\fn equal(a: anytype, b: anytype) bool { return inner(@TypeOf(a, b), a, b); }
        \\fn inner(comptime T: type, a: T, b: T) bool { return a == b; }
    ;
    try tests.checkSource(&s, helpers ++
        \\export fn start() u8 {
        \\    const v: @Vector(4, f32) = .{ 1.5, -0.0, 3, 4 };
        \\    if (!equal(1.5, v[0]) or !equal(v[2], 3)) return 1;
        \\    if (@as(u32, @bitCast(relay(v[1]))) != 0x80000000) return 2;
        \\    const nan: f64 = @bitCast(@as(u64, 0x7ff8000000001234));
        \\    if (@as(u64, @bitCast(relay(nan))) != 0x7ff8000000001234) return 3;
        \\    if (@as(u16, @bitCast(relay(@as(f16, -0.0)))) != 0x8000) return 4;
        \\    const precise = choose(1, 1.0, 0x1.00000000000001p0);
        \\    if (@TypeOf(precise) != comptime_float or precise == 1.0) return 5;
        \\    if (!equal(1, 1.0) or !equal(@as(u24, 42), @as(f32, 42))) return 6;
        \\    if (@TypeOf(@as(u25, 1), v[0]) != f32) return 7;
        \\    return 42;
        \\}
    , "start", 42);
    inline for (.{ "true, 1.0", "1.5, @as(u8, 1)", "@as(u25, 1), @as(f32, 1)" }) |args| {
        try testing.expectError(error.TypeMismatch, s.compile(helpers ++ "export fn start() u8 { _ = choose(" ++ args ++ ", 1); return 0; }", "start"));
    }
    try testing.expectError(error.RuntimeArgument, s.compile(helpers ++
        \\fn bad(x: f32) void { _ = choose(1, 1.0, x); }
        \\export fn start() u8 { bad(1); return 0; }
    , "start"));
}

test "float peer instances follow ordered parameter types across edits" {
    const head =
        \\fn pick(a: anytype, b: anytype) @TypeOf(a, b) { return if (a > b) a else b; }
        \\export fn start() u8 {
        \\    if (pick(@as(f32, 3), @as(f64, 3.000000001)) != 3.000000001) return 1;
        \\    if (pick(@as(f64, -2), @as(f32, -3)) != -2) return 2;
        \\    return @intFromFloat(pick(@as(f32, 1), @as(
    ;
    try checkRevisions(&.{
        .{ head ++ "f64, 4))); }", 4, 3, 0 },
        .{ head ++ "f32, 5))); }", 5, 4, 2 },
        .{ head ++ "f32, 6))); }", 6, 4, 3 },
    });
}

test "peer result changes invalidate callers only for affected specializations" {
    const head = "fn pick(x: anytype, y: anytype, z: anytype) ";
    const body =
        \\fn narrow(x: u8, y: u8, z: u16) u8 { return if (pick(x, y, z) +% 255 == 1) 40 else 50; }
        \\fn wide(x: u8, y: u16, z: u16) u8 { return if (pick(x, y, z) +% 255 == 257) 2 else 3; }
        \\export fn start() u8 { return narrow(2, 0, 0) + wide(2, 0, 0); }
    ;
    const first = head ++ "@TypeOf(x, y) { _ = z; return x; }\n" ++ body;
    const second = head ++ "@TypeOf(x, y, z) { return x; }\n" ++ body;
    try checkRevisions(&.{
        .{ first, 42, 5, 0 },
        .{ second, 52, 5, 2 },
        .{ "const pad = 0;\n" ++ second, 52, 5, 5 },
        .{ first, 42, 5, 2 },
    });
}

test "same-width C alias edits keep distinct anytype and explicit type instances" {
    const body =
        \\fn id(comptime T: type, x: T) T { return x; }
        \\fn forward(x: anytype) i64 { return id(@TypeOf(x), x); }
        \\export fn start() i64 {
        \\    const T = Alias;
        \\    return forward(@as(T, -2)) + forward(@as(c_long, 20)) + forward(@as(i64, 24));
        \\}
    ;
    try checkRevisions(&.{
        .{ "const Alias = c_long;\n" ++ body, 42, 5, 0 },
        .{ "const Alias = c_longlong;\n" ++ body, 42, 7, 4 },
        .{ "const Alias = i64;\n" ++ body, 42, 5, 4 },
    });
}

test "private anytype specializes literals by value and runtime arguments by type across imports" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn start() u8 { return @import("lib.zig").run(2, 4); }
    };
    const run = "pub fn run(a: u8, b: u8) u8 { return add(-7) + add(5) + add(-7) + add(a) + add(b); }\n";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ run ++ "fn add(x: anytype) u8 { return x + 10; }", 47, 0 },
        .{ run ++ "fn add(x: anytype) u8 { return x + 11; }", 52, 2 },
    }) |case| {
        const sources = [_]Session.Source{ root, .{ .path = "lib.zig", .bytes = case[0] } };
        const image = try session.compileFiles(&sources, "start");
        defer gpa.free(image);
        try testing.expectEqual(5, session.committed.?.units.count());
        try testing.expectEqual(case[2], session.committed.?.reused);
        var clean = Session.init(gpa);
        defer clean.deinit();
        const fresh = try clean.compileFiles(&sources, "start");
        defer gpa.free(fresh);
        try testing.expectEqualSlices(u8, fresh, image);
        if (tests.native) try tests.execute(image, .{ .exited = case[1] });
    }
}

test "anytype preserves comptime integer arithmetic and runtime parameter positions" {
    try checkRevisions(&.{.{
        \\fn diff(a: u8, x: anytype, b: u8) u8 { return a - b + (x + 42 - 0xffffffffffffffff); }
        \\export fn start() u8 { return diff(8, 0xffffffffffffffff, 3); }
        ,
        47,
        2,
        0,
    }});
}

test "typed anytype emits each nested call once in argument order" {
    const source =
        \\fn first() i16 { return -11; }
        \\fn second() i16 { return 4; }
        \\fn sub(x: anytype, y: @TypeOf(x)) @TypeOf(y) { return y - x; }
        \\export fn start() i16 { return sub(first(), second()); }
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(source, "start");
    defer gpa.free(image);
    const calls = session.committed.?.units.get("start").?.relocations;
    try testing.expectEqual(3, calls.len);
    try testing.expectEqualStrings("root.zig:first", calls[0].target);
    try testing.expectEqualStrings("root.zig:second", calls[1].target);
    if (tests.native) try tests.execute(image, .{ .exited = 15 });
}

test "generic helpers preserve void calls and propagate the first error" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    _ = try session.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try session.supply(
        \\fn require(comptime T: type, x: T, y: T) !void {
        \\    if (x != y) return error.Mismatch;
        \\}
        \\fn consume(x: anytype) void { _ = x; }
        \\test "pass" { consume(@as(u16, 300)); try require(u16, 300, 300); }
        \\test "fail" { try require(bool, true, false); return error.SkipZigTest; }
    ));
    try session.generate();
    const image = try session.finish();
    defer gpa.free(image);
    try testing.expectEqual(5, session.committed.?.units.count());
    if (tests.native) try tests.executeOutput(image, .{ .exited = 1 }, "\x00\x01");
}

test "inline bound integer locals wrap at the source width" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\inline fn step(comptime T: type, x: T) T {
        \\    var y: T = x;
        \\    y +%= @as(T, 3);
        \\    return y;
        \\}
        \\export fn calc(x: u8) u8 { return step(u5, @truncate(x)); }
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    for (0..256) |x| {
        const expected = @as(u5, @truncate(x)) +% 3;
        try testing.expectEqual(expected, try job.input.execute(&.{x}, &.{}, scratch, 16));
    }
}

test "bound scalar locals and parameters keep their types across replay" {
    const body =
        \\fn next(comptime T: type, x: T) T {
        \\    var y: T = x;
        \\    y +%= 1;
        \\    return y;
        \\}
        \\fn flip(comptime T: type, x: T) T {
        \\    var y: T = x;
        \\    y = !y;
        \\    return y;
        \\}
        \\export fn start() u8 {
        \\    if (!flip(bool, false)) return 0;
        \\    return @as(u8, next(u5, 31)) + next(A, 31);
        \\}
    ;
    try checkRevisions(&.{
        .{ "const A = u6;\n" ++ body, 32, 4, 0 },
        .{ "const A = u5;\n" ++ body, 0, 3, 2 },
        .{ "const pad = 17; const A = u5;\n" ++ body, 0, 3, 3 },
    });
}

test "bound widths invalidate tuple instances without changing slice and float calls" {
    const body =
        \\const Mode = enum(u8) { a = 7, b = 8 };
        \\fn first(comptime T: type, xs: []const T) T { return xs[0]; }
        \\fn narrow(x: f64) f32 { return @floatCast(x); }
        \\fn step(xs: anytype) u8 {
        \\    const T = @TypeOf(xs[0]);
        \\    var y: T = xs[0];
        \\    y +%= 1;
        \\    return @as(u8, y) + xs[1];
        \\}
        \\fn pass(comptime T: type, x: T) u8 { return step(.{ x, @bitSizeOf(T) }); }
        \\export fn start() u8 {
        \\    const mode: Mode = @fromBackingInt(first(u8, "\x07"));
        \\    if (@TypeOf(mode) != Mode) return 1;
        \\    return pass(A, 31) + @as(u8, @intFromFloat(narrow(3.5)));
        \\}
    ;
    try checkRevisions(&.{
        .{ "const A = u6;\n" ++ body, 41, 5, 0 },
        .{ "const A = u5;\n" ++ body, 8, 5, 2 },
        .{ "const pad = 17; const A = u5;\n" ++ body, 8, 5, 5 },
    });
}

test "forwarded sub-byte arguments keep their bounds and reject bool" {
    const helpers =
        \\fn id(comptime T: type, x: T) T { return x; }
        \\fn wrap(comptime T: type, x: T) u8 {
        \\    var y: T = undefined;
        \\    y = id(@TypeOf(x), x);
        \\    return @as(u8, y) + @bitSizeOf(T);
        \\}
    ;
    try checkRevisions(&.{.{ helpers ++ "export fn start() u8 { return wrap(u0, 0) + wrap(u1, 1) + wrap(u7, 127); }", 136, 7, 0 }});
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.ArgumentOutOfRange, s.compile(helpers ++ "export fn start() u8 { return wrap(u5, 32); }", "start"));
    try testing.expectError(error.UnsupportedExpression, s.compile(helpers ++ "export fn start() u8 { return wrap(u5, true); }", "start"));
    try testing.expectEqual(5, s.diagnostic.?.reason.found_bool.bits);
    try testing.expectError(error.UnsupportedExpression, s.compile(
        \\fn bad(comptime T: type) T { var x: T = true; x = 1; return x; }
        \\export fn start() u8 { return bad(u5); }
    , "start"));
    try testing.expectEqual(5, s.diagnostic.?.reason.found_bool.bits);
}

test "padded peer types survive explicit error sets and switch captures" {
    const source =
        \\const E = error{TooLarge};
        \\fn pick(x: anytype, y: u9) E!@TypeOf(x, y) {
        \\    const T = switch (@TypeOf(x, y)) {
        \\        u29 => u29,
        \\        else => |U| U,
        \\    };
        \\    if (T != @TypeOf(x)) @compileError("lost width");
        \\    if (x > y) return error.TooLarge;
        \\    return x;
        \\}
        \\fn check(comptime T: type, x: T) u16 {
        \\    const n = pick(x, 511) catch return 42;
        \\    if (@TypeOf(n) != T) return 99;
        \\    return @intCast(n);
        \\}
        \\export fn start() u8 {
        \\    if (check(u9, 511) != 511 or check(u21, 511) != 511) return 1;
        \\    return @intCast(check(u29, 512));
        \\}
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(source, "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "forwarded type arguments and unsupported generic work" {
    const id = "fn id(comptime T: type, x: T) T { return x; }\n";
    const wrap = "fn wrap(comptime T: type, x: T) T { return id(T, x) + @as(T, 2); }\n";
    const caller = "export fn start() u16 { return wrap(u16, 530) - 500; }";
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const gpa = heap.allocator();
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(id ++ wrap ++ caller, "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 32 });
    try testing.expectError(error.UnsupportedSignature, session.compile("fn id(comptime _: type, x: anytype) @TypeOf(x + 1) { return x; }\n" ++ wrap ++ caller, "start"));
    try testing.expectError(error.UnsupportedSignature, session.compile(id ++
        "export fn start() u8 { return id(blk: { @compileLog(\"stop\"); break :blk u8; }, 1); }", "start"));
    try tests.checkSource(&session,
        \\fn bits(comptime T: type) u16 { return @bitSizeOf(T); }
        \\export fn start() u8 { return @intCast(bits(i5) + bits(u65) + bits(u128)); }
    , "start", 198);
    inline for (.{ "f80", "f128" }) |ty| {
        try tests.checkSource(
            &session,
            "fn ignore(comptime T: type, _: T) u8 { return 1; } export fn start() u8 { return ignore(" ++ ty ++ ", 1.0) + ignore(" ++ ty ++ ", undefined); }",
            "start",
            2,
        );
    }
    try checkRevisions(&.{.{ "fn f(x: anytype) @TypeOf(x) { return x; } export fn start() u8 { return f(3); }", 3, 1, 0 }});
    try testing.expectError(error.ArgumentOutOfRange, session.compile(id ++
        "export fn start() u8 { return id(u8, 256); }", "start"));
}

test "a root comptime_int call follows edits to the selected architecture arm" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head =
        \\const platform = @import("std");
        \\const size: comptime_int = choose(@import("builtin").cpu);
        \\export fn answer() u8 { return size + 1; }
        \\fn choose(c: platform.Target.Cpu) u16 {
        \\    return switch (c.arch) { .arm, .x86_64 =>
    ;
    const tail = ", else => @compileError(\"wrong arm\") }; }";
    try tests.checkSource(&s, head ++ "41" ++ tail, "answer", 42);
    try tests.checkSource(&s, head ++ "56" ++ tail, "answer", 57);
}

test "conditional type aliases read CPU features in their declaring file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\export fn answer() u8 {
        \\    const builtin = @import("builtin");
        \\    if (builtin.object_format == .coff and builtin.abi != .gnu) return 1;
        \\    return @sizeOf(@import("lib.zig").V);
        \\}
    ;
    const head = "const platform = @import(\"builtin\"); pub const V = if (platform.cpu.has(.x86, .";
    const tail = ")) @Vector(32, u8) else @Vector(16, u8);";
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ head ++ "avx" ++ tail, 16, 0 },
        .{ head ++ "sse2" ++ tail, 32, 0 },
        .{ head ++ "sse" ++ tail, 32, 1 },
        .{ "const enabled = @import(\"builtin\").cpu.has(.x86, .avx); pub const V = if (enabled) u32 else u64;", 8, 0 },
    }) |edit| {
        try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = edit[0] } }, "answer", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
    const entry = " export fn answer() u8 { return @sizeOf(V); }";
    try checkCpuChanges(&s, head ++ "sse4_2" ++ tail ++ entry, 16, 32);
    try testing.expectError(error.InvalidBackendMember, s.begin(head ++ "bogus" ++ tail ++ entry, "answer"));
    try testing.expectError(error.UnsupportedExpression, s.begin("const platform = struct { const cpu = 1; }; pub const V = if (platform.cpu.has(.x86, .sse4_2" ++ tail ++ entry, "answer"));
}

test "a CPU change refolds vector lengths even without a source edit" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    // Use an SSE4.2 gate to distinguish v2 from baseline. std.simd's SSE
    // gate alone gives the same lengths on both targets.
    const source =
        \\const std = @import("std");
        \\fn lanes(comptime T: type, comptime cpu: std.Target.Cpu) ?comptime_int {
        \\    if (cpu.hasAny(.x86, &.{ .avx, .avx2 })) return null;
        \\    const bits: u16 = if (cpu.hasAll(.x86, &.{ .sse, .sse4_2 })) 128 else 64;
        \\    return @divExact(bits, @bitSizeOf(T));
        \\}
        \\export fn answer() u8 {
        \\    const cpu = @import("builtin").cpu;
        \\    return 10 * lanes(u8, cpu).? + lanes(u16, cpu).?;
        \\}
    ;
    try checkCpuChanges(&s, source, 84, 168);
    s.cpu = &std.Target.x86.cpu.x86_64_v3;
    try testing.expectError(error.UnsupportedCpu, s.begin(source, "answer"));
}

fn checkCpuChanges(s: *Session, source: [:0]const u8, baseline: u8, v2: u8) !void {
    const cpu = std.Target.x86.cpu;
    for ([_]*const std.Target.Cpu.Model{ &cpu.x86_64, &cpu.x86_64_v2, &cpu.x86_64 }, [_]u8{ baseline, v2, baseline }) |model, expected| {
        s.cpu = model;
        const image = try s.compile(source, "answer");
        defer s.gpa.free(image);
        var fresh = Session.init(s.gpa);
        defer fresh.deinit();
        fresh.cpu = model;
        try fresh.begin(source, "answer");
        try tests.checkScalarRevision(&fresh, image, expected, null);
    }
}

test "ordinary CPU arguments in root calls follow aliases and CPU changes" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const body =
        \\const Cpu = @import("std").Target.Cpu;
        \\const selected = target;
        \\const n: comptime_int = line(selected, 7);
        \\fn line(cpu: Cpu, bias: u16) u16 {
        \\    const copy = cpu;
        \\    return switch (copy.arch) {
        \\        .x86_64, .x86 => if (copy.has(.x86, .sse4_2)) 100 + bias else 30 + bias,
        \\        else => 2,
        \\    };
        \\}
        \\export fn answer() u8 { return n; }
    ;
    const source = "const target = @import(\"builtin\").target.cpu;" ++ body;
    try checkCpuChanges(&s, source, 37, 107);
    const projected = "const target = platform.cpu;" ++ body;
    try checkCpuChanges(&s, "const platform = @import(\"builtin\").target;" ++ projected, 37, 107);
    try testing.expectError(error.TypeMismatch, s.begin("const platform = struct { const cpu = 1; };" ++ projected, "answer"));
    try testing.expectError(error.TypeMismatch, s.begin("const target = &@import(\"builtin\").cpu;" ++ body, "answer"));
    try testing.expectError(error.TypeMismatch, s.begin("const target = 1;" ++ body, "answer"));
    try tests.checkSource(&s, source ++ "\nexport fn run() u16 { const alias = selected; return line(alias, 9); }", "run", 39);
}

test "generic method alias checks the namespace and retains its enclosing result type" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head =
        \\const Cpu = struct {
        \\    const Feature = struct {
        \\        const Set = struct {
        \\            n: [len]u8,
        \\            const len = @divCeil(needed, 8);
        \\            const needed = 15;
        \\            const empty: Set = .{ .n = @splat(17) };
        \\        };
        \\        pub fn Methods(comptime F: type) type {
        \\            return struct {
    ;
    const body =
        \\                pub fn build(features: []const F) Set {
        \\                    if (features.len == 0) return Set.empty;
        \\                    return .{ .n = .{ 0, @backingInt(features[0]) } };
        \\                }
        \\            };
        \\        }
        \\    };
        \\};
        \\const Owner = Cpu.Feature;
        \\const Flag = enum(u8) { fast = 42 };
        \\const Wrong = enum(u8) { fast = 42 };
        \\const make = Owner.Methods(Flag).build;
        \\export fn start() u8 { return make(&
    ;
    const valid = body ++ ".{.fast}).n[1]; }";
    try tests.checkSource(&s, head ++ valid, "start", 42);
    try tests.checkSource(&s, head ++ body ++ "[_]Flag{}).n[1]; }", "start", 17);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ body ++ "[_]Wrong{}).n[1]; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ body ++ ".{Wrong.fast}).n[1]; }", "start"));
    try testing.expectError(error.ComptimeError, s.begin(head ++ "comptime { @compileError(\"invalid specialization\"); }" ++ valid, "start"));
}

test "imported generic method aliases follow the declaring file across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\const other = @import("other.zig");
        \\export fn start() u8 { return api.read(@as(u8, 3)) + other.read(@as(u8, 1)); }
    ;
    const lib =
        \\pub const Owner = struct {
        \\    pub fn Methods(comptime F: type) type {
        \\        return struct {
        \\            pub fn add(n: anytype) u8 { return n + @backingInt(F.fast); }
        \\            pub fn sub(n: anytype) u8 { return @backingInt(F.fast) - n; }
        \\        };
        \\    }
        \\};
    ;
    const api =
        \\const Owner = @import("lib.zig").Owner;
        \\const Flag = enum(u8) { fast = 39 };
        \\pub const read = Owner.Methods(Flag).
    ;
    inline for (.{ "add;", "sub;", "add;" }, .{ 82, 76, 82 }) |method, expected| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "api.zig", .bytes = api ++ method },
            .{ .path = "other.zig", .bytes = api ++ "add;" },
            .{ .path = "lib.zig", .bytes = lib },
        }, "start", expected);
    }
}

test "generic method alias takes its parameter type from the factory's defining scope" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Set = u32;
        \\const api = @import("api.zig");
        \\export fn start() u8 { return api.read(.{}, @as(u8, 3)); }
    ;
    const api =
        \\const Owner = @import("lib.zig").Owner;
        \\const Flag = enum(u8) { fast = 30 };
        \\const Set = bool;
        \\pub const read = Owner.Methods(Flag).read;
    ;
    const methods =
        \\    pub fn Methods(comptime F: type) type {
        \\        return struct {
        \\            pub fn read(set: Set, n: anytype) u8 { return @intCast(set.n + n + @backingInt(F.fast)); }
        \\        };
        \\    }
        \\};
    ;
    inline for (.{ "u8 = 9", "u16 = 15", "u8 = 9" }, .{ 42, 48, 42 }) |field, expected| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "api.zig", .bytes = api },
            .{ .path = "lib.zig", .bytes = "pub const Owner = struct { pub const Set = struct { n: " ++ field ++ " };" ++ methods },
        }, "start", expected);
    }
}

test "generic enum parameters keep the declaration selected by a comptime tag" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const source =
        \\const Target = @This();
        \\const arm = struct { const Feature = enum(u8) { fast = 42 }; };
        \\const x86 = struct { const Feature = enum(u8) { fast = 11 }; };
        \\const Cpu = struct {
        \\    const Arch = enum { a, b, const Family = enum { arm, x86 }; };
        \\    fn one(_: Cpu, comptime family: Arch.Family, f: @field(Target, @tagName(family)).Feature) u8 {
        \\        return @backingInt(f);
        \\    }
        \\    fn first(_: Cpu, comptime family: Arch.Family, fs: []const @field(Target, @tagName(family)).Feature) u8 {
        \\        return @backingInt(fs[0]);
        \\    }
        \\};
        \\export fn start() u8 { const cpu: Cpu = .{}; return
    ;
    try tests.checkSource(&s, source ++ " cpu.one(.arm, .fast) - cpu.one(.x86, .fast); }", "start", 31);
    try tests.checkSource(&s, source ++ " cpu.first(.arm, &.{.fast}) - cpu.first(.x86, &.{.fast}); }", "start", 31);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ " cpu.one(.arm, x86.Feature.fast); }", "start"));
    try testing.expectEqualStrings("incompatible enum types from distinct declarations", s.diagnostic.?.reason.lowering);
}

test "typed comptime CPU forwarding follows baseline feature and import edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const imports = "const std = @import(\"std\"); const b = @import(\"builtin\");\n";
    const header =
        \\fn inner(comptime cpu: std.Target.Cpu) u8 {
        \\    if (!cpu.arch.isX86() or cpu.arch != .x86_64) return 1;
        \\    if (cpu.has(.x86, .avx2)) return 2;
        \\    if (cpu.hasAny(.x86, &.{ .prefer_256_bit, .avx2 })) return 3;
        \\    if (!cpu.hasAll(.x86, &.{ .mmx, .sse2 })) return 4;
        \\    if (!cpu.hasAny(.x86, &.{ .avx2, .sse2 })) return 6;
        \\    if (cpu.hasAll(.x86, &.{ .sse2, .avx2 })) return 7;
    ;
    const tail =
        \\}
        \\fn outer(comptime x: std.Target.Cpu) u8 { return inner(x); }
        \\export fn answer() u8 { return comptime outer(b.cpu); }
    ;
    const yes = header ++ "return if (cpu.has(.x86, .sse)) 42 else 5;" ++ tail;
    const no = header ++ "return if (cpu.has(.x86, .sse4_2)) 42 else 5;" ++ tail;
    try tests.checkSource(&s, imports ++ yes, "answer", 42);
    try tests.checkSource(&s, imports ++ no, "answer", 5);
    try testing.expectError(error.TypeMismatch, s.begin("const std = @import(\"std\"); const b = struct { const cpu = 1; };" ++ no, "answer"));
    try testing.expectError(error.UnsupportedSignature, s.begin("const std = struct { const Target = struct { const Cpu = u8; }; }; const b = @import(\"builtin\");" ++ no, "answer"));
    try testing.expectError(error.InvalidBackendMember, s.begin(imports ++ header ++ "return if (cpu.hasAny(.x86, &.{ .sse, .bogus })) 1 else 2;" ++ tail, "answer"));
    try tests.checkSource(&s, imports ++ yes, "answer", 42);

    // A runtime caller can replay its specialization, but only while the
    // argument still resolves through the same CPU alias.
    const runtime = header ++ "return 42; } export fn answer() u8 { return inner(selected); }";
    const valid = imports ++ "const selected = b.cpu;" ++ runtime;
    try tests.checkSource(&s, valid, "answer", 42);
    try tests.checkSource(&s, valid ++ "\nconst unrelated = 1;", "answer", 42);
    try testing.expectEqual(2, s.committed.?.reused);
    try testing.expectError(error.TypeMismatch, s.begin(imports ++ "const selected = 1;" ++ runtime, "answer"));
}
test "inferred pointers to identically named nested records keep distinct specializations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = struct { const Item = struct { n: u8 }; };
        \\const B = struct { const Item = struct { pad: u32, n: u8 }; };
        \\const Data = struct { left: A.Item, right: B.Item };
        \\fn get(x: anytype) u8 { return x.n; }
        \\fn pair(d: *Data) u8 { return get(&d.left) + get(&d.right); }
        \\export fn start() u8 {
        \\    var d: Data = .{ .left = .{ .n = 13 }, .right = .{ .pad = 0, .n = 29 } };
        \\    return pair(&d);
        \\}
    , "start", 42);
}

test "qualified field factories forward the enclosing record argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Row = struct { n: i32, text: []const u8 };
        \\fn Outer(comptime T: type) type { return struct { item: lib.Box(T) }; }
        \\fn read(comptime T: type, x: T) usize { return x.item.value.text.len; }
        \\export fn start() usize {
        \\    return read(Outer(Row), .{ .item = .{ .value = .{ .n = 12, .text = "four" } } });
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Box(comptime T: type) type { return Pair(u8, T); }
        \\fn Pair(comptime K: type, comptime V: type) type { return struct { key: K = 3, value: V }; }
        },
    }, "start", 4);
}

test "factory captures compare imported file structs by declaration across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn Wrap(comptime T: type) type {
        \\    return struct {
        \\        field: T,
        \\        fn get(self: *@This()) u8 {
        \\            if (T == Selected) return self.field.value;
        \\            return 2;
        \\        }
        \\    };
        \\}
        \\fn wrap(x: anytype) Wrap(@TypeOf(x)) { return .{ .field = x }; }
        \\export fn start() u8 {
        \\    var a = wrap(@import("a.zig"){ .value = 40 });
        \\    var b = wrap(@import("b.zig"){ .value = 13 });
        \\    return a.get() + b.get();
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const Selected = @import(\"a.zig\");" ++ body },
        .{ .path = "a.zig", .bytes = "value: u8," },
        .{ .path = "b.zig", .bytes = "value: u8," },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = "const Selected = @import(\"b.zig\");" ++ body;
    try tests.checkFiles(&s, &files, "start", 15);
}

test "anytype nested slices preserve their child through computed optional results" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn View(comptime P: type) type {
        \\    const info = @typeInfo(P).pointer;
        \\    return @Pointer(.slice, info.attrs, info.child, null);
        \\}
        \\fn same(comptime P: type) type { return P; }
        \\fn view(x: anytype) ?same(View(@TypeOf(x))) {
        \\    if (@sizeOf(@typeInfo(@TypeOf(x)).pointer.child) != 16) return null;
        \\    return x;
        \\}
        \\fn read(x: []align(16) u8) u8 { return x[0]; }
        \\fn run(comptime T: type, bytes: T) u8 {
        \\    var rows: [1]T = .{bytes};
        \\    const table: []T = &rows;
        \\    const out = view(table) orelse return 1;
        \\    return read(out[0]);
        \\}
        \\export fn start() u8 {
        \\    var bytes: [1]u8 align(16) = .{42};
        \\    return run(
    ;
    try tests.checkSource(&s, source ++ "[]align(16) u8, &bytes); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "[]align(8) u8, &bytes); }", "start"));
}

test "a factory slice alias keeps the alignment of its slice elements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Items = []T;
        \\        items: Items,
        \\        fn init() Self { return Self{ .items = &[_]T{} }; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const b = Box([]align(16) u8).init();
        \\    return @intCast(42 + b.items.len);
        \\}
    , "start", 42);
}

test "dependent nested slice parameters feed a fallible mutable result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn copy(comptime T: type, rows: []const []const T, out: []T) error{Empty}![]T {
        \\    if (rows.len == 0) return error.Empty;
        \\    out[0] = rows[1][0];
        \\    return out;
        \\}
        \\export fn start() u8 {
        \\    var bytes: [1]u8 = .{0};
        \\    const result = copy(u8, &[_][]const u8{ "abc", "A" }, &bytes) catch return 1;
        \\    result[0] += 1;
        \\    return bytes[0];
        \\}
    , "start", 'B');
}

test "dependent nested slice parameters preserve child constness and width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn first(comptime T: type, rows: []const ";
    const tail =
        \\) T { return rows[0][1]; }
        \\export fn start() u32 {
        \\    return first(u32, &[_][]const u32{ &[_]u32{ 1, 65537 } });
        \\}
    ;
    try tests.checkSource(&s, head ++ "[]const T" ++ tail, "start", 65537);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "[]T" ++ tail, "start"));
}

test "dependent nested slice results borrow the caller's descriptors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const view = "fn view(comptime T: type, rows: [][]const T) [][]const T { return rows; }";
    try tests.checkSource(&s, view ++
        \\export fn start() u8 {
        \\    var rows = [_][]const u8{ "A", "B" };
        \\    const result = view(u8, &rows);
        \\    result[0] = result[1];
        \\    return rows[0][0];
        \\}
    , "start", 'B');
    try testing.expectError(error.UnsupportedBody, s.begin(view ++
        \\fn leak() [][]const u8 { var rows = [_][]const u8{"A"}; return view(u8, &rows); }
        \\export fn start() usize { return leak().len; }
    , "start"));
}

test "generic nested slices check child alignment on both store and load" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn read(bytes: []align(16) u8) u8 { return bytes[0]; }
        \\fn first(comptime T: type, rows: []const T) u8 {
        \\    const Child = @typeInfo(@TypeOf(rows)).pointer.child;
        \\    if (Child != T) return 1;
        \\    return read(rows[0]);
        \\}
        \\export fn start() u8 {
        \\    var bytes: [1]u8
    ;
    const tail = " u8, &.{&bytes}); }";
    const valid = head ++ " align(16) = .{42}; return first([]align(16)" ++ tail;
    try tests.checkSource(&s, valid, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " align(1) = .{42}; return first([]align(16)" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " align(16) = .{42}; return first([]align(8)" ++ tail, "start"));
    try tests.checkSource(&s, valid, "start", 42);
}

test "read-only nested slice views can weaken but not strengthen child alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn take(comptime T: type, rows: []const T) u8 { return rows[0][0]; }
        \\fn pass(comptime T: type, rows: []const T) u8 { return take(
    ;
    const tail =
        \\, rows); }
        \\export fn start() u8 {
        \\    var a: [1]u8 align(16) = .{42};
        \\    return pass([]align(8) u8, &.{&a});
        \\}
    ;
    try tests.checkSource(&s, head ++ "[]align(4) u8" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "[]align(16) u8" ++ tail, "start"));
}

test "an anytype argument resolves a borrowed record with a factory field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("table.zig");
        \\const Buf = struct { list: lib.Table(u32, u8) = .empty, n: usize };
        \\fn add(b: anytype) void { b.n += 2; }
        \\fn forward(b: *Buf) void { add(b); }
        \\export fn start() u8 { var b: Buf = .{ .n = 40 }; forward(&b); return @intCast(b.n); }
        },
        .{ .path = "table.zig", .bytes =
        \\pub fn Table(comptime T: type, comptime V: type) type {
        \\    return struct { size: T = 19, other: V = 3, pub const empty: @This() = .{}; };
        \\}
        },
    }, "start", 42);
}

test "record field uses a re-exported factory with an enum argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const items = @import("lib.zig");
        \\const Ball = items.core.Item(.round);
        \\const Box = struct { item: Ball };
        \\export fn start() u8 {
        \\    var box = Box{ .item = Ball.make(41) };
        \\    box.item.size += 1;
        \\    return box.item.size;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const core = struct { pub const Item = @import("items.zig").Item; };
        },
        .{ .path = "items.zig", .bytes =
        \\pub const Shape = enum { round, square };
        \\pub fn Item(comptime shape: Shape) type {
        \\    return struct {
        \\        size: u8,
        \\        pub fn make(size: u8) @This() { return .{ .size = if (shape == .round) size else 0 }; }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes =
        \\pub const core = struct { const Item = @import("items.zig").Item; };
    ;
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
}

test "static method reads a re-exported factory type and optional slice defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("item.zig");
        \\const B = lib.Item(12);
        \\fn Adapter(comptime T: type) type { return struct { pub const Item = T; }; }
        \\const A = Adapter(B);
        \\fn inc(x: u8) u8 { return x + 1; }
        \\fn Writer(comptime V: type, comptime step: fn (u8) u8) type {
        \\    return struct {
        \\        pub const Options = struct { suffix: ?[]const u8 = null };
        \\        pub fn put(input: []const u8, out: []u8, options: Options) !void {
        \\            const Item = V.Item;
        \\            out[0] = step(input[0]) + @as(u8, if (options.suffix == null) Item.count() else 1);
        \\        }
        \\    };
        \\}
        \\const W = Writer(A, inc);
        \\export fn start() u8 {
        \\    var out: [2]u8 = undefined;
        \\    W.put("\x1d", &out, .{}) catch return 1;
        \\    return out[0];
        \\}
        },
        .{ .path = "item.zig", .bytes =
        \\pub fn Item(tag: ?u7) type { return Inner(tag); }
        \\fn Inner(comptime tag: ?u7) type {
        \\    const n = tag orelse 9;
        \\    return struct { data: ?[4]u8, pub fn count() u8 { return n; } };
        \\}
        },
    }, "start", 42);
}

test "factory Self result lays out an optional array and a projected optional record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const line = 8 * 2;
        \\const width: usize = 7;
        \\fn Container(comptime V: type, comptime op: fn (u8) u8) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Child = V.Item;
        \\        a: [width]u8,
        \\        backup: ?[width]u8,
        \\        child: ?Child,
        \\        values: [3 * width]u8 align(line),
        \\        n: u8,
        \\        fn add(self: *Self) void {
        \\            self.child = Child.init();
        \\            self.backup = self.a;
        \\            self.a[2] = 0;
        \\        }
        \\        pub fn init(n: u8) Self {
        \\            return .{ .a = @splat(7), .backup = null, .child = null, .values = undefined, .n = op(n) };
        \\        }
        \\    };
        \\}
        \\fn Config(comptime T: type) type { return struct { const Item = T; }; }
        \\fn Node(comptime k: usize) type { return struct {
        \\    x: [k]u32,
        \\    const Self = @This();
        \\    fn init() Self { return .{ .x = undefined }; }
        \\}; }
        \\const api = @This();
        \\const Spec = Config(N);
        \\fn inc(n: u8) u8 { return n + 1; }
        \\const C = Container(Spec, inc);
        \\export fn start() u8 {
        \\    var c = C.init(41);
        \\    if (c.child != null) return 1;
        \\    if (c.backup != null) return 2;
        \\    if (c.n != 42) return 3;
        \\    c.add();
        \\    if (c.child == null) return 4;
        \\    if (c.backup == null or c.backup.?[2] != 7) return 5;
        \\    return @sizeOf(@TypeOf(c));
        \\}
        \\const N = api.Node(
    ;
    try tests.checkSource(&s, source ++ "3);", "start", 64);
    try tests.checkSource(&s, source ++ "9);", "start", 80);
}

test "a type parameter supplies both the array extent and a captured anonymous constant" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Shape(comptime w: usize, comptime h: usize) type {
        \\    return struct { const width = w; const pos = .{ .x = w, .y = h }; };
        \\}
        \\fn fill(comptime T: type, comptime N: usize, out: *[N * T.width]u8) void {
        \\    const point = T.pos;
        \\    out[out.len - 1] = 10 * point.x + point.y;
        \\}
        \\const A = Shape(4, 2);
        \\export fn start() u8 {
        \\    var b: [12]u8 = undefined;
        \\    fill(A, 3, &b);
        \\    return b[11];
        \\}
    , "start", 42);
}

test "method sizes a local array from a captured type member" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Shape = @import("shape.zig");
        \\fn Buffer(comptime T: type) type {
        \\    return struct {
        \\        fn last(x: u8) u8 {
        \\            var row: [T.width]u8 = undefined;
        \\            row[row.len - 1] = x;
        \\            return row[6];
        \\        }
        \\    };
        \\}
        \\const B = Buffer(Shape);
        \\export fn start() u8 { return B.last(42); }
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "shape.zig", .bytes = "value: u8, pub const width = 7;" },
    }, "start", 42);
}

test "factory aliases project a type from a parameter record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Params = struct { module: type, count: comptime_int, limit: comptime_int };
        \\fn Box(comptime params: Params) type {
        \\    const a = params.module;
        \\    const Row = a.Row;
        \\    return struct {
        \\        data: Row,
        \\        const count = params.count;
        \\        const limit = params.limit;
        \\    };
        \\}
        \\const B = Box(.{ .module = @import("rows.zig"), .count = 2, .limit = 0x10000000000000000000000000000000007 });
        \\export fn start() u8 {
        \\    if (B.count != 2 or B.limit != (1 << 136) + 7) return 1;
        \\    return @sizeOf(B);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "rows.zig", .bytes = "pub const Row = [3]u32;" },
    };
    try tests.checkFiles(&s, &files, "start", 12);
    files[1].bytes = "pub const Row = [5]u64;";
    try tests.checkFiles(&s, &files, "start", 40);
}

test "factory methods read wide sibling constants from their own options record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { limit: comptime_int };
        \\fn Box(comptime opts: Options) type {
        \\    return struct {
        \\        pub const limit = opts.limit;
        \\        fn read() comptime_int { return limit; }
        \\    };
        \\}
        \\const A = Box(.{ .limit = 0x1_00000000_00000000_00000000_00000007 });
        \\const B = Box(.{ .limit = 0x2_00000000_00000000_00000000_00000007 });
        \\export fn start() u8 {
        \\    if (A.read() != 0x1_00000000_00000000_00000000_00000007) return 1;
        \\    if (B.read() != 0x2_00000000_00000000_00000000_00000007) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "factory method parameter uses an integer alias sized by a parameter record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { bits: comptime_int };
        \\fn Packet(comptime opts: Options) type {
        \\    return struct {
        \\        const Word = @Int(.unsigned, opts.bits);
        \\        fn read(comptime value: Word) u8 { return @truncate(value); }
        \\    };
        \\}
        \\const P = Packet(.{ .bits = 16 });
        \\const Q = Packet(.{ .bits = 160 });
        \\export fn start() u8 {
        \\    if (Q.read(0x8000000000000000000000000000000000000007) != 7) return 1;
        \\    return P.read(298);
        \\}
    , "start", 42);
}

test "factory methods call a namespace captured from a parameter record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Params = struct { module: type };
        \\fn Box(comptime params: Params) type {
        \\    const a = params.module;
        \\    return struct {
        \\        fn get(x: u8) u8 { return a.transform(x); }
        \\    };
        \\}
        \\const B = Box(.{ .module = @import("ops.zig") });
        \\export fn start() u8 { return B.get(7); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "ops.zig", .bytes = "pub fn transform(x: u8) u8 { return x * 6; }" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub fn transform(x: u8) u8 { return x + 6; }";
    try tests.checkFiles(&s, &files, "start", 13);
}

test "generic vector matrix pointers retain both dimensions and access mode" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn put(comptime N: usize, out: *[3][2]@Vector(N, u64)) void { out[2][1] = @splat(42); }
        \\fn get(comptime N: usize, in: *const [3][2]@Vector(N, u64)) u8 { return @intCast(in[2][1][1]); }
        \\export fn start() u8 {
        \\    var b: [3][2]@Vector(2, u64) = undefined;
        \\    put(2, &b);
        \\    return get(2, &b);
        \\}
    , "start", 42);
}

test "a pointer to a record can index a fixed array of read-only slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const View = struct {
        \\    slices: [2][]const u8,
        \\    fn at(self: *const View, i: usize, j: usize) u8 { return self.slices[i][j]; }
        \\};
        \\export fn start() u8 {
        \\    const v: View = .{ .slices = .{ "a", "bc" } };
        \\    return v.at(1, 1);
        \\}
    , "start", 'c');
}

test "nested factory method returns a slice of aliased rows" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = [3]u8;
        \\fn Catalog(comptime T: type) type {
        \\    return struct {
        \\        const Table = struct {
        \\            rows: [4]Row,
        \\            fn prefix(self: *Table, n: usize) []const Row {
        \\                return self.rows[0..n];
        \\            }
        \\        };
        \\        fn read(n: T) u8 {
        \\            var t: Table = undefined;
        \\            t.rows[1][2] = 40;
        \\            const view = t.prefix(n);
        \\            return view[1][2] + @as(u8, @intCast(view.len));
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Catalog(usize).read(2); }
    , "start", 42);
}

test "factory method parameter captures a local record alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Entry(comptime T: type) type { return struct { value: T }; }
        \\fn Catalog(comptime T: anytype) type {
        \\    const Item = Entry(T);
        \\    return struct {
        \\        fn read(item: Item) u8 { return @intCast(item.value); }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const item: Entry(u16) = .{ .value = 42 };
        \\    return Catalog(u16).read(item);
        \\}
    , "start", 42);
}

test "factory scalar initializer selects on a sibling constant" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime wide: bool) type {
        \\    return struct {
        \\        const enabled = wide;
        \\        const width: usize = if (enabled) 7 else 3;
        \\        fn next(i: usize) usize { return i + width; }
        \\    };
        \\}
        \\export fn start() u8 { return @intCast(Table(true).next(1) * 4 + Table(false).next(2)); }
    , "start", 37);
}

test "factory field defaults to a sibling union with a nested record payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Queue(comptime T: type) type {
        \\    return struct {
        \\        const State = union(enum) {
        \\            ready,
        \\            reading: Cursor,
        \\            const Cursor = struct { text: []const u8, index: usize };
        \\        };
        \\        state: State = .ready,
        \\        value: T,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const a = Queue(u8){ .value = 7 };
        \\    const b = Queue(u8){ .state = .{ .reading = .{ .text = "#A", .index = 0 } }, .value = 2 };
        \\    return switch (a.state) { .ready => a.value + b.state.reading.text[0], .reading => 1 };
        \\}
    , "start", 42);
}

test "factory fields reference imported generated records and string defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        rows: []const lib.Entry(T),
        \\        current: ?*const lib.Entry(T) = null,
        \\        info: ?*lib.Info = null,
        \\        prefix: []const u8 = lib.prefix,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const items = [_]lib.Entry(u8){ .{ .value = 7 } };
        \\    const t = Table(u8){ .rows = &items };
        \\    if (t.current != null or t.info != null) return 1;
        \\    return t.rows[0].value + t.prefix[0];
        \\}
        },
        .{ .path = "lib.zig", .bytes = undefined },
    };
    const lib =
        \\pub fn Entry(comptime T: type) type { return struct { value: T }; }
        \\pub const Info = struct { count: u8 };
        \\pub const prefix =
    ;
    files[1].bytes = lib ++ "\"#@\";";
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = lib ++ "\"A@\";";
    try tests.checkFiles(&s, &files, "start", 72);
}

test "factory method returns an optional generated record with an inline enum and inferred errors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Item(comptime T: type) type {
        \\    return struct { value: T, kind: enum { short, long } };
        \\}
        \\fn Reader(comptime T: type) type {
        \\    return struct {
        \\        fn next(v: T) !?Item(T) {
        \\            if (v == 0) return null;
        \\            return Item(T){ .value = v, .kind = .long };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (Reader(u8).next(0) catch return 2) |_| return 1;
        \\    const info = (Reader(u8).next(43) catch return 3).?;
        \\    return if (info.kind == .long) info.value else 4;
        \\}
    , "start", 43);
}
