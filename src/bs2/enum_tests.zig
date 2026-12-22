const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const gpa = testing.allocator;

const ir = @import("ir");
const memory = @import("memory");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "optional enum fallback keeps the label across else if arms" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Format = enum(u8) { a = 1, b = 2, c = 4, d = 8 };
        \\fn pick(opt: ?Format, n: u8) u8 {
        \\    const fallback = .d;
        \\    const f: Format = opt orelse blk: {
        \\        if (n == 0) { break :blk .a; } else if (n == 1) { break :blk .b; }
        \\        else if (n == 2) { break :blk .c; } else { break :blk fallback; }
        \\    };
        \\    return @backingInt(f);
        \\}
        \\export fn start() u8 { return pick(null,0) + pick(null,1)*2 + pick(null,2)*3 + pick(null,3)*4 + pick(.b,0); }
    , "start", 51);
}

test "optional enum field unwrap as a method receiver" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u8) {
        \\    a, b,
        \\    fn number(k: Kind) u8 { return 41 + @backingInt(k); }
        \\};
        \\const Info = struct { kind: ?Kind = null };
        \\export fn start() u8 {
        \\    var info: Info = .{};
        \\    info.kind = .b;
        \\    return info.kind.?.number();
        \\}
    , "start", 42);
}

test "a union payload factory accepts an enum with an inferred tag width" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Kind = enum { a, b, c, d, e, f, g, h, i, j };
        \\const Err = @import("diag.zig").Diagnostic(Kind);
        \\const Result = union(enum) { ok: u8, err: Err };
        \\fn get(x: u8) !Result { return .{ .ok = x }; }
        \\export fn start() u8 {
        \\    const r = get(43) catch return 1;
        \\    return switch (r) { .ok => |v| v, .err => 2 };
        \\}
        },
        .{ .path = "diag.zig", .bytes =
        \\const Report = struct { message: []const u8, id: ?u32 = null };
        \\pub fn Diagnostic(comptime K: type) type { return struct { kind: K, report: Report }; }
        },
    }, "start", 43);
}

test "file enum computes its backing array length outside the runtime caller" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const data = [_][]const u8{ "left", "right" };
        \\fn keys() []const []const u8 { return &data; }
        \\const E = blk: {
        \\    const labels = keys();
        \\    var names: [labels.len][]const u8 = undefined;
        \\    var values: [labels.len]u8 = undefined;
        \\    for (labels, &names, &values, 0..) |label, *name, *value, i| {
        \\        name.* = @ptrCast(label);
        \\        value.* = 1 + 40 * i;
        \\    }
        \\    break :blk @Enum(u8, .exhaustive, &names, &values);
        \\};
        \\fn read(b: bool) u8 {
        \\    const e: E = if (b) .left else .right;
        \\    return @intFromEnum(e);
        \\}
        \\export fn start() u8 { return read(true) + read(false); }
    , "start", 42);
}

test "enum reflection recognizes a method projected from a factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Level = @import("level.zig").Level;
        \\fn hasFn(comptime T: type, comptime name: []const u8) bool {
        \\    return @typeInfo(@TypeOf(@field(T, name))) == .@"fn";
        \\}
        \\fn run(level: Level) u8 { return if (hasFn(Level, "read")) level.read(@as(u8, 2)) else 1; }
        \\export fn start() u8 { return run(.high); }
        },
        .{ .path = "level.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\pub const Level = enum(u8) { high = 40, pub const read = lib.Methods(@This()).read; };
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Methods(comptime T: type) type {
        \\    return struct { pub fn read(self: T, x: anytype) u8 { return @intFromEnum(self) + x; } };
        \\}
        },
    }, "start", 42);
}

test "guarded enum breaks share one initializer before a fallback return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u8) { a = 3, b = 7 };
        \\fn bump(n: *u8) u8 {
        \\    n.* += 1;
        \\    return n.*;
        \\}
        \\fn pick(n: *u8) u8 {
        \\    const k: Kind = blk: {
        \\        const x = bump(n);
        \\        if (x == 1) { break :blk .a; }
        \\        if (x == 2) { break :blk .b; }
        \\        return 29;
        \\    };
        \\    return @backingInt(k);
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    if (pick(&n) != 3 or pick(&n) != 7) return 1;
        \\    const z = pick(&n);
        \\    return z + n + 10;
        \\}
    , "start", 42);
}

test "anonymous namespace member preserves enum literal names" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Settings = struct { pub const keys = .{ .apple = .a, .pear = .p }; };
        \\fn get(comptime T: type) u8 { return @tagName(T.keys.pear)[0]; }
        \\export fn start() u8 { return get(Settings); }
    , "start", 'p');
}

test "tag initializer resolves an integer through an alias of its own enum" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u32) {
        \\    const Base = 41;
        \\    const This = @This();
        \\    first, middle = This.Base, last,
        \\};
        \\export fn start() u8 { return @intCast(@backingInt(Kind.last)); }
    , "start", 42);
}

test "a method returns a directly declared anonymous enum" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Batch = struct {
        \\    n: u8,
        \\    fn decide(batch: *const Batch) enum { empty, full } {
        \\        if (batch.n == 0) return .empty;
        \\        return .full;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const batch: Batch = .{ .n = 1 };
        \\    return if (batch.decide() == .full) 42 else 0;
        \\}
    , "start", 42);
}

test "an undefined enum argument can be forwarded on an unused path" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u8) { a = 3, b = 39 };
        \\fn pick(use: bool, e: E) u8 {
        \\    if (use) return @intFromEnum(e);
        \\    return 3;
        \\}
        \\export fn start() u8 { return pick(false, undefined) + pick(true, .b); }
    , "start", 42);
}

test "a guarded enum payload is initialized only for its own iteration" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = enum(u32) { empty, item, _ };
        \\fn pick(xs: []const u8) u8 {
        \\    var total: u8 = 0;
        \\    for (xs) |x| {
        \\        var tag: E = .empty;
        \\        var payload: E = undefined;
        \\        if (x != 0) {
        \\            tag = .item;
        \\            payload = if (x == 3) @enumFromInt(3) else @enumFromInt(39);
        \\        }
        \\        if (tag != .empty or x == bad) total += @intCast(@intFromEnum(payload));
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return pick(&.{ 3, 0, 39 }); }
    ;
    try tests.checkSource(&s, source ++ "const bad = 1;", "start", 42);
    try tests.checkSource(&s, source ++ "const bad = 0;", "start", error.ReachedUnreachable);
}

test "a nested union resolves its qualified tag in the enclosing container" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct {
        \\    const Item = packed struct(u8) {
        \\        kind: Item.Kind, bits: u7,
        \\        const Kind = enum(u1) { a, b };
        \\        const U = union(Item.Kind) { a: u8, b };
        \\        fn get(u: Item.U) u8 { return switch (u) { .a => |n| n, .b => 2 }; }
        \\    };
        \\};
        \\export fn start() u8 { return Outer.Item.get(.{ .a = 40 }) + Outer.Item.get(.b); }
    , "start", 42);
}

test "a conditional enum array lends the selected range or singleton" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u32) { low = 3, high = 39, _ };
        \\const Pair = struct { E, E };
        \\fn read(pair: Pair, fallback: E, flag: bool) u8 {
        \\    const range: [2]E = if (flag) pair else undefined;
        \\    const nodes: []const E = if (flag) &range else &.{fallback};
        \\    var total: u8 = 0;
        \\    for (nodes) |item| total += @intCast(@intFromEnum(item));
        \\    return total;
        \\}
        \\export fn start() u8 {
        \\    if (read(.{ .low, .high }, .low, false) != 3) return 0;
        \\    return read(.{ .low, .high }, .low, true);
        \\}
    , "start", 42);
}

test "a nested method resolves a qualified enum result from an enclosing scope" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Inst = struct {
        \\    const Declaration = struct {
        \\        const Unwrapped = struct { const Linkage = enum { normal, other }; };
        \\        const Flags = struct {
        \\            const Id = enum {
        \\                a, b,
        \\                fn linkage(id: Id) Declaration.Unwrapped.Linkage { return switch (id) { .a => .normal, .b => .other }; }
        \\            };
        \\        };
        \\    };
        \\};
        \\export fn start() u8 { return if (Inst.Declaration.Flags.Id.b.linkage() == .other) 42 else 0; }
    , "start", 42);
}

test "an enum member constant counts the declared names of @This()" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u8) {
        \\    a, b = 41, none = 255, _,
        \\    const count = @typeInfo(@This()).@"enum".field_names.len - 1;
        \\    fn add(n: usize) usize { return n + count; }
        \\};
        \\export fn start() usize { return E.add(40); }
    , "start", 42);
}

test "an inferred tuple argument retains both states of an optional enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u32) { one = 41, _ };
        \\fn read(args: anytype) u32 { return @backingInt(args[0] orelse return 1); }
        \\fn call(index: ?Index) u32 { return read(.{index}); }
        \\export fn start() u32 { return call(.one) + call(null); }
    , "start", 42);
}

test "a nonexhaustive enum counts its own declared fields in a constant" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ref = enum(u32) {
        \\    a, b, c, none = 99, _,
        \\    const count = @typeInfo(@This()).@"enum".field_names.len - 1;
        \\    fn index(r: Ref) usize { return @backingInt(r) - count; }
        \\};
        \\export fn start() usize {
        \\    const r: Ref = @fromBackingInt(45);
        \\    return r.index();
        \\}
    , "start", 42);
}

test "a factory method accepts a sibling enum parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return struct {
        \\    x: T,
        \\    const Mode = enum { a, b };
        \\    const Self = @This();
        \\    fn get(self: *Self, mode: Mode) !u8 { return if (mode == .a) self.x else 1; }
        \\    pub fn read(self: *Self) !u8 { return self.get(.a); }
        \\}; }
        \\export fn start() u8 { var b = Box(u8){ .x = 42 }; return b.read() catch 0; }
    , "start", 42);
}

test "an imported tagged union retains a sibling enum payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn get(u: lib.Choice) u8 { return @intFromEnum(u.specified); }
        \\export fn start() u8 { return get(.{ .specified = .yes }); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Tag = enum { ignore, specified };
        \\pub const Mode = enum(u8) { yes = 42 };
        \\pub const Choice = union(Tag) { ignore, specified: Mode };
        },
    }, "start", 42);
}

test "an explicit union tag can be reified by a file initializer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Items = struct { pub const a = 9; const skip = 10; pub const b = 41; };
        \\const Tag = make(Items);
        \\const U = union(Tag) { a: void, b: u8 };
        \\fn make(comptime T: type) type { return @Enum(u1, .exhaustive, @typeInfo(T).@"struct".decl_names, &.{0, 1}); }
        \\fn get(u: U) u8 { return u.b + @intFromEnum(u); }
        \\export fn start() u8 { return get(.{ .b = 41 }); }
    , "start", 42);
}

test "returned record contains a union with a conditional enum payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\const Term = union(enum) { exited: u8, signal: api.Signal };
        \\const Result = struct { term: Term, code: u8 };
        \\fn run() !Result { return .{ .term = .{ .exited = 42 }, .code = 5 }; }
        \\export fn start() u8 {
        \\    const r = run() catch return 1;
        \\    return r.term.exited;
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = "pub const Signal = if (true) enum(u32) { stop, go } else enum(u8) { stop, go };" },
    }, "start", 42);
}

test "factory switch selects an enum for computed field access" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Grid(comptime n: usize) type {
        \\    return struct {
        \\        const Field = switch (n) { 2 => enum { x, y }, 3 => enum { y, x, z }, else => unreachable };
        \\        fn idx(comptime name: []const u8) u8 { return @backingInt(@field(Field, &.{name[0]})); }
        \\    };
        \\}
        \\export fn start() u8 { return 41 + Grid(2).idx("y") - Grid(3).idx("y"); }
    , "start", 42);
}

test "enum field selected by a comptime byte array in a switch arm" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Field = enum { x, y };
        \\fn get(a: [2]u8, comptime name: []const u8) u8 {
        \\    return switch (name[0]) {
        \\        '0' => 0,
        \\        else => a[@backingInt(@field(Field, &.{name[0]}))],
        \\    };
        \\}
        \\export fn start() u8 { return get(.{ 1, 42 }, "y"); }
    , "start", 42);
}

test "a packed container constant counts reflected enum values, not tag range" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = packed struct {
        \\    base: Base,
        \\    const Base = enum(u3) { a, b, c = 7 };
        \\    const count = @typeInfo(Base).@"enum".field_values.len * 2 - 1;
        \\};
        \\export fn start() u8 { return State.count; }
    , "start", 5);
}

test "a comptime parameter resolves a named enum built in a declaration block" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = blk: {
        \\    const Tag = u8;
        \\    break :blk @Enum(Tag, .exhaustive, &.{ "first", "second" }, &.{ 5, 42 });
        \\};
        \\fn number(comptime e: E) u8 { return @backingInt(e); }
        \\export fn start() u8 { return number(.second); }
    , "start", 42);
}

test "loop input coerces a tuple to an enum array by length and nominal element type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Color = enum(u16) { red = 2, blue = 300 };
        \\const Other = enum(u16) { blue = 300 };
        \\fn total(comptime T: type, items: anytype) u16 {
        \\    var sum: u16 = 0;
        \\    for (0.., @as([
    ;
    const body =
        \\]T, items)) |index, item| sum += @as(u16, @intCast(index + 1)) * @backingInt(item);
        \\    return sum;
        \\}
        \\export fn start() u8 { return if (total(Color, .{ .red,
    ;
    const tail = ", .blue }) == 1502) 42 else 1; }";
    const inferred = head ++ "items.len" ++ body;
    try tests.checkSource(&s, inferred ++ "Color.blue" ++ tail, "start", 42);
    try testing.expectError(error.ArrayLengthMismatch, s.compile(head ++ "2" ++ body ++ ".blue" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(inferred ++ "true" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(inferred ++ "Other.blue" ++ tail, "start"));
}

test "a reflected enum tag type supplies a function result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct {
        \\    const Item = struct { const Code = enum(i13) { low = -300, _ }; };
        \\};
        \\fn code() @typeInfo(Outer.Item.Code).@"enum".tag_type { return -300; }
        \\export fn start() u8 { return if (@TypeOf(code()) == i13 and code() == -300) 42 else 1; }
    , "start", 42);
}

test "factory methods compare an inferred enum field alias across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const config = @import("config.zig");
        \\const mode = config.options.mode;
        \\const enabled = mode != .off;
        \\fn View(comptime T: type) type {
        \\    return struct {
        \\        pub fn read() u8 { return if (enabled) T.value else 7; }
        \\    };
        \\}
        \\const Table = struct {
        \\    pub const value: u8 = 42;
        \\    pub fn read() u8 { return View(Table).read(); }
        \\};
        \\export fn start() u8 { return Table.read(); }
    ;
    const config =
        \\const Mode = enum(u8) { off = 5, on = 2 };
        \\const Options = struct { mode: Mode = .on };
        \\pub const options: Options =
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "config.zig", .bytes = config ++ ".{};" } }, "start", 42);
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "config.zig", .bytes = config ++ ".{ .mode = .off };" } }, "start", 7);
}

test "pointer parameters resolve sibling enums in their declaring namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Reader = struct {
        \\    const State = enum(u8) { empty, ready = 42 };
        \\    fn update(ptr: *State) void {
        \\        if (ptr.* == .empty) ptr.* = .ready;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var state: Reader.State = .empty;
        \\    Reader.update(&state);
        \\    return @backingInt(state);
        \\}
    , "start", 42);
}

test "nested enum method returns a cousin enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Table = struct {
        \\    const Entry = struct {
        \\        const Index = enum(u32) {
        \\            _,
        \\            fn convert(i: @This(), table: *const Table) File.Offset {
        \\                return @fromBackingInt(@backingInt(i) + table.base);
        \\            }
        \\        };
        \\    };
        \\    const File = extern struct { const Offset = enum(u32) { _ }; };
        \\    base: u32,
        \\};
        \\export fn start() u8 {
        \\    const i: Table.Entry.Index = @fromBackingInt(11);
        \\    const table = Table{ .base = 31 };
        \\    return @intCast(@backingInt(i.convert(&table)));
        \\}
    , "start", 42);
}

test "repeated enum projections reuse the body within one factory specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Index(comptime E: type) type {
        \\    const base = @backingInt(E.x);
        \\    return struct {
        \\        pub fn offset(e: E) usize { return @as(usize, @intCast(@backingInt(e) - base)); }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const A = enum(u8) { x = 3, y = 8 };
        \\    const B = enum(u8) { x = 6, y = 8 };
        \\    const I = Index(A);
        \\    const J = Index(B);
        \\    var n: usize = 0;
        \\
    ;
    const step = "n += I.offset(.y) + I.offset(.x);\n";
    const end =
        \\    return @intCast(n + J.offset(.y));
        \\}
    ;
    try tests.checkSource(&s, source ++ tests.repeat(step, 8) ++ end, "start", 42);
    s.gpa.free(try s.compile(source ++ tests.repeat(step, 513) ++ "n -= 2525;\n" ++ end, "start"));
}

test "factory aliases preserve the enum in a slice parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Index(comptime E: type) type { return struct { pub const Key = E; }; }
        \\fn Set(comptime E: type) type {
        \\    return struct {
        \\        const I = Index(E);
        \\        const Key = I.Key;
        \\        pub fn sum(keys: []const Key) u8 {
        \\            var n: u8 = 0;
        \\            for (keys) |k| n += @backingInt(k);
        \\            return n;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const A = enum(u8) { x = 13, y = 29 };
        \\    const B = enum(u8) { x = 13, y = 29 };
        \\    if (A == B) return 0;
    ;
    try tests.checkSource(&s, source ++ "return Set(A).sum(&[_]A{ .x, .y }); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "return Set(A).sum(&[_]B{ .x, .y }); }", "start"));
}

test "factory aliases type optional comptime integers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Value = T;
        \\        pub fn get(comptime x: ?Value) u8 { return x orelse 5; }
        \\    };
        \\}
        \\export fn start() u8 { return Box(u8).get(37) + Box(u8).get(null); }
    , "start", 42);
}

test "computed parameter forwards a comptime optional slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Width(comptime T: type, comptime x: ?T) type {
        \\    return if (x != null) u8 else u16;
        \\}
        \\fn read(comptime T: type, comptime x: ?T, n: Width(T, x)) u8 { return @intCast(@sizeOf(@TypeOf(n)) * n); }
        \\export fn start() u8 { return read([]const u8, "", 12) + read([]const u8, null, 15); }
    , "start", 42);
}

test "factory aliases retain pointer result mutability" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Slots(comptime T: type) type {
        \\    return struct {
        \\        const Value = T;
        \\        const Self = @This();
        \\        items: [2]Value,
        \\        fn at(self: *Self, i: usize) *Value { return &self.items[i]; }
        \\        fn view(self: *const Self, i: usize) *const Value { return &self.items[i]; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var s: Slots(u8) = .{ .items = .{ 12, 7 } };
        \\    s.at(1).* = 30;
        \\    return s.view(0).* + s.view(1).*;
        \\}
    , "start", 42);
}

test "factory aliases project a nested result from a type call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct { pub const Entry = struct { n: T }; };
        \\}
        \\fn Map(comptime T: type) type {
        \\    return struct {
        \\        const Entry = Table(T).Entry;
        \\        pub fn get(n: T) Entry { return .{ .n = n }; }
        \\    };
        \\}
        \\export fn start() u8 { return Map(u8).get(42).n; }
    , "start", 42);
}

test "a nested pointer writes the declared enum without changing its neighbor" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Tag = enum(u6) { small = 1, large = 37, _ };
        \\const Other = enum(u6) { large = 37, _ };
        \\const Item = struct { prefix: u8, tag: Tag };
        \\const Entry = struct { item: *Item };
        \\fn set(entry: Entry, tag:
    ;
    const tail =
        \\) void { entry.item.tag = tag; }
        \\export fn start() u8 {
        \\    var item = Item{ .prefix = 5, .tag = .small };
        \\    set(.{ .item = &item }, .large);
        \\    return item.prefix + @backingInt(item.tag);
        \\}
    ;
    try tests.checkSource(&s, head ++ " Tag" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " Other" ++ tail, "start"));
}

test "assignment through a mutable pointer supplies the enum to both branches" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { state: enum { idle, more, done } };
        \\fn set(dest: *S, final: bool) void {
        \\    var p: *S = dest;
        \\    p.state = if (!final) .more else .done;
        \\}
        \\export fn start() u8 {
        \\    var s = S{ .state = .idle };
        \\    set(&s, false);
        \\    if (s.state != .more) return 1;
        \\    set(&s, true);
        \\    return if (s.state == .done) 42 else 2;
        \\}
    , "start", 42);
}

test "a union method resolves a sibling enum's self-qualified tag alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct {
        \\    const Version = enum(u32) {
        \\        first = 17, last = 42, _,
        \\        const latest = Version.last;
        \\    };
        \\    const Item = union {
        \\        version: Version, empty: void,
        \\        fn get() u8 { return @intCast(@backingInt(Version.latest)); }
        \\    };
        \\};
        \\export fn start() u8 { return Outer.Item.get(); }
    , "start", 42);
}

test "for over an enum array preserves explicit tags in element order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u8) { big = 7, little = 3 };
        \\export fn start() u8 {
        \\    const values = [_]E{ .little, .big };
        \\    var n: u8 = 0;
        \\    for (values) |e| n = n * 10 + @backingInt(e);
        \\    return n;
        \\}
    , "start", 37);
}

test "tuple argument coercion retains enum fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum { a, b };
        \\fn take(x: struct { f32, E }) bool { return x[0] == 2 and x[1] == .b; }
        \\export fn start() u8 {
        \\    const pair = .{ @as(f32, 2), E.b };
        \\    return @intFromBool(take(pair));
        \\}
    , "start", 1);
}

test "enum methods use sibling namespace constants as switch bounds" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct {
        \\    const Code = enum(u16) {
        \\        other = 0, _,
        \\        fn matches(c: Code) bool {
        \\            return switch (@backingInt(c)) {
        \\                @backingInt(Range.first)...@backingInt(Range.last) => true,
        \\                else => false,
        \\            };
        \\        }
        \\    };
        \\    const Range = struct {
        \\        const first: Code = @fromBackingInt(@intCast(300));
        \\        const last: Code = @fromBackingInt(@intCast(304));
        \\    };
        \\};
        \\export fn start() u8 {
        \\    if (!Outer.Code.matches(@fromBackingInt(300))) return 1;
        \\    if (!Outer.Code.matches(@fromBackingInt(304))) return 2;
        \\    if (Outer.Code.matches(@fromBackingInt(305))) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "an imported enum namespaces a union tagged by the enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    var v: lib.Kind.Value = .init(.data);
        \\    v.update(2);
        \\    return v.data;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Kind = enum {
        \\    empty, data,
        \\    pub const Value = union(Kind) {
        \\        empty: void, data: u8,
        \\        pub fn init(k: Kind) Value {
        \\            return switch (k) { .empty => .empty, .data => .{ .data = 37 } };
        \\        }
        \\        pub fn update(v: *Value, n: u8) void { v.data += n; }
        \\    };
        \\};
        },
    };
    try tests.checkFiles(&s, &files, "start", 39);
}

test "a union method mutates a field through a record pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) {
        \\    empty: void, data: u8,
        \\    fn update(v: *@This()) void { v.data += 2; }
        \\};
        \\const Holder = struct { v: Value };
        \\fn change(h: *Holder) void { h.v.update(); }
        \\export fn start() u8 {
        \\    var h: Holder = .{ .v = .{ .data = 7 } };
        \\    change(&h);
        \\    return h.v.data;
        \\}
    , "start", 9);
}

test "a tagged payload lays out a re-exported factory record" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Tag = enum { empty, data };
        \\const Value = union(Tag) { empty: void, data: struct { item: api.Word } };
        \\fn make() Value { return .empty; }
        \\export fn start() u8 {
        \\    var v = make();
        \\    switch (v) { .empty => {}, .data => |*d| d.item.value += 1 }
        \\    return @sizeOf(@TypeOf(v));
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub const Word = @import(\"box.zig\").Word;" },
        .{ .path = "box.zig", .bytes =
        \\fn Box(comptime T: type) type { return struct { value: T }; }
        \\pub const Word = Box(u32);
        },
    };
    try tests.checkFiles(&s, &files, "start", 8);
}

test "a nested method resolves qualified enum and error types through its parent namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct {
        \\    const Inner = struct {
        \\        const Mode = enum(u2) { a, b, c, d };
        \\        const Failure = error{BadMode};
        \\        fn decode(n: u8) Inner.Failure!u8 {
        \\            const mode: Inner.Mode = @fromBackingInt(@intCast(n >> 6));
        \\            if (mode != .c) return error.BadMode;
        \\            return 42;
        \\        }
        \\    };
        \\};
        \\export fn start() u8 {
        \\    const result = Outer.Inner.decode(129) catch return 1;
        \\    _ = Outer.Inner.decode(64) catch return result;
        \\    return 2;
        \\}
    , "start", 42);
}

test "nested method calls a sibling enum method with the factory's captured width" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    const bits = if (T == u8) 4 else 8;
        \\    return struct {
        \\        const Delta = @Int(.signed, bits);
        \\        const Code = enum(@Int(.unsigned, bits)) {
        \\            mid = (1 << (bits - 1)) - 1,
        \\            high = (1 << bits) - 2,
        \\            _,
        \\            fn number(self: Code) Delta {
        \\                return @bitCast(@backingInt(self) -% @backingInt(Code.mid));
        \\            }
        \\        };
        \\        const Entry = struct {
        \\            offset: i32,
        \\            fn limit(self: Entry) i32 { return self.offset + comptime Code.high.number(); }
        \\        };
        \\    };
        \\}
        \\fn limit(comptime T: type) i32 {
        \\    const R = Table(T);
        \\    const e: R.Entry = .{ .offset = 2 };
        \\    return e.limit();
        \\}
        \\export fn start() i32 { return limit(u8) + limit(u16); }
    , "start", 138);
}

test "an inferred tuple forwards a constant enum pointer through anytype" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn load(p: anytype) u8 {
        \\    const T = @TypeOf(p);
        \\    if (!@typeInfo(T).pointer.attrs.@"const") return 1;
        \\    if (@typeInfo(@typeInfo(T).pointer.child) != .@"enum") return 2;
        \\    return @backingInt(p.*);
        \\}
        \\fn read(args: anytype) u8 { return load(args[0]); }
        \\export fn start() u8 {
        \\    const E = enum(u8) { first, second = 42 };
        \\    const value = E.second;
        \\    return read(.{&value});
        \\}
    , "start", 42);
}

test "factory method accepts an explicitly typed enum alias through a nested factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Inner(comptime E: type) type {
        \\    return struct { pub const Value: type = E; };
        \\}
        \\fn Outer(comptime E: type) type {
        \\    return struct {
        \\        const I = Inner(E);
        \\        const Key = I.Value;
        \\        pub fn get(k: Key) u8 { return @backingInt(k); }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const E = enum(u8) { a = 42, _ };
        \\    const X = Outer(E);
        \\    return X.get(.a);
        \\}
    , "start", 42);
}

test "nested optional result uses the parent's projected enum alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn Inner(comptime E: type) type {
        \\    return struct { pub const Value: type = E; };
        \\}
        \\fn Outer(comptime E: type) type {
        \\    return struct {
        \\        const I = Inner(E);
        \\        const Key = I.Value;
        \\        pub const Cursor = struct {
        \\            n: u8,
        \\            pub fn get(self: *Cursor) ?Key { return if (self.n == 1) .a else null; }
        \\        };
        \\        pub fn cursor(n: u8) Cursor { return .{ .n = n }; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const E = enum(u8) { a = 42, b = 7 };
        \\    var it = Outer(E).cursor(1);
    ;
    try tests.checkSource(&s, head ++
        \\    return @backingInt(it.get() orelse return 1);
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\    const Other = enum(u8) { a = 42, b = 7 };
        \\    const other: Other = it.get() orelse return 1;
        \\    return @backingInt(other);
        \\}
    , "start"));
}

test "factory Self constant initialized by a contextual constructor call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        n: T,
        \\        pub const first: Self = .make(42);
        \\        pub fn make(comptime n: T) Self { return .{ .n = n }; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const box = Box(u8).first;
        \\    return box.n;
        \\}
    , "start", 42);
}

test "factory Self constant with a field computed by a sibling factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Cell(comptime T: type) type {
        \\    return struct { n: T };
        \\}
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        value: Cell(T),
        \\        pub const first: Self = .{ .value = .{ .n = 42 } };
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const box = Box(u8).first;
        \\    return box.value.n;
        \\}
    , "start", 42);
}

test "enum label loop supplies a tuple field to the result dimension" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn count(args: anytype) usize { return args[0] + 1; }
        \\inline fn name(args: anytype) *const [count(args):0]u8 {
        \\    comptime {
        \\        var buf: [count(args):0]u8 = @splat('x');
        \\        buf[0] = 'y';
        \\        const final = buf;
        \\        return &final;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const E = @Enum(u8, .exhaustive, labels: {
        \\        var names: [2][]const u8 = undefined;
        \\        for (&names, 0..) |*item, i| item.* = name(.{i});
        \\        break :labels &names;
        \\    }, &.{ 5, 37 });
        \\    return @backingInt(E.y) + @backingInt(E.yx);
        \\}
    , "start", 42);
}

test "fallible consumers of a reified enum borrow the caller's type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime T: type, a: T, b: T) !void {
        \\    if (a != b) return error.Different;
        \\}
        \\export fn start() u8 {
        \\    const E = @Enum(u8, .exhaustive, &.{ "a", "b" }, &.{ 5, 42 });
        \\    check(E, E.a, E.a) catch return 1;
        \\    check(E, E.a, E.b) catch return 42;
        \\    return 2;
        \\}
    , "start", 42);
}

test "reified enum consumes arrays populated in labeled argument blocks" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const E = @Enum(u8, .exhaustive, names: {
        \\        var names: [2][]const u8 = undefined;
        \\        names[0] = "a";
        \\        names[1] = "bb";
        \\        break :names &names;
        \\    }, vals: {
        \\        var vals: [2]u8 = undefined;
        \\        for (&vals, 0..) |*val, i| val.* = 43 - i;
        \\        break :vals &vals;
        \\    });
        \\    return @backingInt(E.bb);
        \\}
    , "start", 42);
}

test "integer widths allow subtraction in inline type lists" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const types = [_]type{ @Int(.signed, @bitSizeOf(i32) - 1), @Int(.unsigned, @bitSizeOf(u16) - 5) };
        \\    var bits: u8 = 0;
        \\    inline for (types) |T| bits += @bitSizeOf(T);
        \\    return bits;
        \\}
    , "start", 42);
}

test "factory constant calls use the local enum specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn width(comptime T: type) comptime_int { return @bitSizeOf(T); }
        \\fn Index(comptime E: type) type {
        \\    return struct {
        \\        const Tag = @typeInfo(E).@"enum".tag_type;
        \\        pub const bits: comptime_int = width(Tag) + 1;
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const A = enum(u8) { a, _ };
        \\    const B = enum(u32) { b, _ };
        \\    const X = Index(A);
        \\    const Y = Index(B);
        \\    return X.bits + Y.bits;
        \\}
    , "start", 42);
}

const builder =
    \\fn Fields(comptime E: type, comptime T: type, comptime fallback: ?T) type {
    \\    const ptr: ?*const anyopaque = if (fallback) |v| @ptrCast(&v) else null;
    \\    const labels = @typeInfo(E).@"enum".field_names;
    \\    return @Struct(.auto, null, labels, &@splat(T), &@splat(.{ .default_value_ptr = ptr }));
    \\}
    \\fn size(comptime E: type, comptime holes: comptime_int) comptime_int {
    \\    var last: comptime_int = -1;
    \\    const info = @typeInfo(E).@"enum";
    \\    for (info.field_names, info.field_values) |_, value| {
    \\        if (value > last) last = value;
    \\    }
    \\    if (last + 1 - info.field_names.len > holes) @compileError("too sparse");
    \\    return last + 1;
    \\}
    \\pub fn build(comptime E: type, comptime T: type, comptime fallback: ?T, comptime holes: comptime_int, items: Fields(E, T, fallback)) [size(E, holes)]T {
    \\    const n = comptime size(E, holes);
    \\    var out: [n]T = @splat(fallback orelse undefined);
    \\    inline for (@typeInfo(@TypeOf(items)).@"struct".field_names) |name| {
    \\        const key = @field(E, name);
    \\        const i = @as(usize, @intCast(@backingInt(key)));
    \\        out[i] = @field(items, name);
    \\    }
    \\    return out;
    \\}
    \\
;

test "direct enum array keeps slice defaults distinct from explicit runtime fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, builder ++
        \\fn same(a: anytype, b: anytype) bool { return @TypeOf(a, b) == type and a == b; }
        \\export fn start() u8 {
        \\    const Key = enum(i4) { a = 4, b = 6, c = 2 };
        \\    var b = "xy";
        \\    _ = &b;
        \\    const items = build(Key, []const u8, "*abc", 4, .{ .a = "a", .b = b });
        \\    if (!same([7][]const u8, @TypeOf(items)) or same([6][]const u8, @TypeOf(items))) return 2;
        \\    if (items[4].len != 1 or items[6][1] != 'y' or items[0].len != 4) return 1;
        \\    return items[2][0];
        \\}
    , "start", 42);
}

test "direct enum array uses tag values, fills gaps and checks its extent" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = builder ++
        \\const Key = enum(i4) { a = 4, b = 6, c = 2 };
        \\const Data = i8;
        \\const table = build(Key, Data, -1,
    ;
    const tail =
        \\, .{ .b = 43, .a = 9 });
        \\fn get(i: usize) i32 { return table[i]; }
        \\export fn start() i32 {
        \\    if (get(4) != 9 or get(2) != -1 or get(0) != -1) return 1;
        \\    return get(5) + get(
    ;
    try tests.checkSource(&s, head ++ "4" ++ tail ++ "6); }", "start", 42);
    try tests.checkSource(&s, head ++ "4" ++ tail ++ "7); }", "start", error.OutOfBounds);
    try testing.expectError(error.ComptimeError, s.begin(head ++ "3" ++ tail ++ "6); }", "start"));
}

test "direct enum array keeps sparse record holes and padding undefined" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, builder ++
        \\const Key = enum(u8) { a = 1, b = 3 };
        \\const Row = struct { code: u32, flag: u8 };
        \\const rows = build(Key, Row, null, 2, .{
        \\    .a = .{ .code = 40, .flag = 7 },
        \\    .b = .{ .code = 13, .flag = 2 },
        \\});
        \\export fn start() u32 { return rows[1].code + rows[3].flag; }
    , "start", 42);
}

test "direct enum array with runtime boolean override" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, builder ++
        \\export fn start() i32 {
        \\    const E = enum(i4) { a = 4, b = 6, c = 2 };
        \\    var value: bool = false;
        \\    _ = &value;
        \\    const array = build(E, bool, true, 4, .{ .a = true, .b = value });
        \\    return if (array[4] and !array[6] and array[2] and array[0]) 42 else 1;
        \\}
    , "start", 42);
    try tests.checkSource(&s, builder ++
        \\fn required(comptime E: type, comptime T: type, comptime holes: comptime_int, items: Fields(E, T, null)) [size(E, holes)]T {
        \\    return build(E, T, null, holes, items);
        \\}
        \\export fn start() i32 {
        \\    const E = enum(i4) { a = 4, b = 6, c = 2 };
        \\    var value: bool = false;
        \\    _ = &value;
        \\    const array = required(E, bool, 4, .{ .a = true, .b = value, .c = true });
        \\    return if (array[4] and !array[6] and array[2]) 42 else 1;
        \\}
    , "start", 42);
}

test "direct enum array record defaults and overrides follow edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const lib = @import("lib.zig");
        \\const Key = enum { a, b, c };
        \\const Tag = enum { root, add };
        \\const Info = struct { prec: i8, tag: Tag, assoc: enum { left, none } = .left };
        \\const table = lib.build(Key, Info, .{ .prec = -1, .tag = .root }, 0, .{
        \\    .b = .{ .prec = 43, .tag = .add,
    ;
    const tail =
        \\    },
        \\});
        \\fn read(key: Key) i32 {
        \\    const info = table[@as(usize, @intCast(@backingInt(key)))];
        \\    if (info.tag == .root) return info.prec;
        \\    if (info.assoc == .none) return 10;
        \\    return info.prec;
        \\}
        \\export fn start() i32 { return read(.a) + read(.b); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ tail },
        .{ .path = "lib.zig", .bytes = builder },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ ".assoc = .none" ++ tail;
    try tests.checkFiles(&s, &files, "start", 9);
    const end = comptime std.mem.find(u8, builder, "return out;").?;
    files[1].bytes = builder[0..end] ++ "out[0] = out[1]; return out; }";
    try tests.checkFiles(&s, &files, "start", 20);
    files[1].bytes = builder;
    try tests.checkFiles(&s, &files, "start", 9);
}

test "a qualified type call in a parameter keeps the union tag's identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const A = union(enum) { first: u32, second: u8 };
        \\const B = union(enum) { first: u32, second: u8 };
        \\const Meta = struct {
        \\    fn Tag(comptime T: type) type { return @typeInfo(T).@"union".tag_type.?; }
        \\};
        \\fn read(tag: Meta.Tag(A)) u8 { return switch (tag) { .first => 17, .second => 42 }; }
        \\export fn start() u8 { return read(
    ;
    try tests.checkSource(&s, head ++ ".second); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "Meta.Tag(B).second); }", "start"));
    try tests.checkSource(&s, head ++ "Meta.Tag(A).first); }", "start", 17);
}

test "a reflected union tag result follows the enclosing declaration across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\    const Tag = enum { a, b,
        \\        fn which(t: Tag) @typeInfo(U).@"union".tag_type.? {
        \\            return switch (t) { .a => .one, .b => .two };
        \\        }
        \\    };
        \\};
        \\export fn start() u8 { return @intFromEnum(Outer.Tag.b.which()); }
    ;
    const prefix = "const Outer = struct { const U = union";
    try tests.checkSource(&s, prefix ++ "(enum) { one: u8, two: void };" ++ body, "start", 1);
    try tests.checkSource(&s, prefix ++ "(enum) { two: void, one: u8 };" ++ body, "start", 0);
    try testing.expectError(error.UnsupportedUnionTag, s.compile(prefix ++ " { one: u8, two: void };" ++ body, "start"));
}

test "optional enum stores and loads through pointers check the declaring type after edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Tag = enum { a, b };
        \\const Other = enum { a, b };
        \\const Item = struct { tag: ?Tag = null };
        \\export fn start() u8 {
        \\    var item: Item = .{};
        \\    set(&item);
        \\    return get(&item);
        \\}
        \\fn get(item: *const Item) u8 {
        \\    const tag = item.tag orelse return 7;
        \\    return if (tag == .b) 42 else 0;
        \\}
        \\fn set(item: *Item) void { item.tag =
    ;
    try tests.checkSource(&s, source ++ " Tag.b; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ " Other.b; }", "start"));
    try tests.checkSource(&s, source ++ " null; }", "start", 7);
}

test "reflected sibling enum fields select qualified type labels by declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct {
        \\    const Index = enum(u32) { _ };
        \\    const Other = enum(u32) { _ };
        \\    const Extra = struct { item: Index, next: Other };
        \\};
        \\fn read(comptime T: type, i: u32) T {
        \\    const info = @typeInfo(T).@"struct";
        \\    var result: T = undefined;
        \\    inline for (info.field_names, info.field_types) |name, ty| {
        \\        @field(result, name) = switch (ty) {
        \\            Node.Index => @fromBackingInt(i),
        \\            Node.Other => @fromBackingInt(7),
        \\            else => unreachable,
        \\        };
        \\    }
        \\    return result;
        \\}
        \\export fn start() u32 {
        \\    const extra = read(Node.Extra, 49);
        \\    return @intFromEnum(extra.item) - @intFromEnum(extra.next);
        \\}
    , "start", 42);
}

test "a forwarded slice switches between the output buffer and an enum array parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Node = struct { const Index = enum(u32) { a = 9, b = 42, _ }; };
        \\fn view(comptime n: usize, buffer: *[n]Node.Index, src: [n]Node.Index) []const Node.Index {
        \\    buffer[0] = src[0];
    ;
    const suffix =
        \\}
        \\const Result = struct { data: []const Node.Index };
        \\fn wrap(r: Result) Result { return r; }
        \\fn run(buf: *[1]Node.Index) Result {
        \\    const a = view(1, buf, .{.b});
        \\    return wrap(.{ .data = a });
        \\}
        \\export fn start() u32 {
        \\    var buf: [1]Node.Index = undefined;
        \\    return @intFromEnum(run(&buf).data[0]);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "return buffer[0..];" ++ suffix, "start", 42);
    // Zig accepts the parameter slice, but its backing storage may expire on return.
    const edited = prefix ++ "return src[0..];" ++ suffix;
    const image = try s.compile(edited, "start");
    defer gpa.free(image);
    try tests.compareFresh(gpa, edited, "start", image);
    try tests.checkSource(&s, prefix ++ "return buffer[0..];" ++ suffix, "start", 42);
}

test "borrowed loop tuple preserves non-byte enum tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u16) { a = 17, b = 300 };
        \\const Row = struct { []const u8, E };
        \\export fn start() u8 {
        \\    const rows = [_]Row{ .{ "x", .b }, .{ "ab", .a } };
        \\    var total: u16 = 0;
        \\    for (rows) |row| {
        \\        if (row.@"0".len > 0) total += @intFromEnum(row.@"1");
        \\    }
        \\    return @intFromBool(total == 317);
        \\}
    , "start", 1);
}

test "an enum passes @This() to an imported factory across caller edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const lib =
        \\pub fn Table(comptime Key: type) type {
        \\    return struct {
        \\        pub fn init(n: u8) u8 { return @intCast(n + @typeInfo(Key).@"enum".field_names.len); }
        \\    };
        \\}
    ;
    const root =
        \\const keys = @import("keys.zig");
        \\export fn start() u8 { return keys.Key.count; }
    ;
    const head = "const lib = @import(\"lib.zig\");\npub const Key = enum {\n    ";
    const call = "\n    pub const count = lib.Table(@This()).init(";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib },
        .{ .path = "keys.zig", .bytes = head ++ "first, last," ++ call ++ "7); };" },
    };
    try tests.checkFiles(&s, &files, "start", 9);
    // Keep the factory, initializer and its byte offset unchanged.
    files[2].bytes = head ++ "one, two, x," ++ call ++ "7); };";
    try tests.checkFiles(&s, &files, "start", 10);
    files[2].bytes = head ++ "one, two, x," ++ call ++ "false); };";
    try testing.expectError(error.UnsupportedExpression, s.beginFiles(&files, "start"));
    try testing.expectEqual(47, s.diagnostic.?.location.column);
    files[2].bytes = head ++ "one, two, x," ++ call ++ "4); };";
    try tests.checkFiles(&s, &files, "start", 7);
}

test "nested enum index count specializes a sibling field factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Index(comptime E: type) type {
        \\    const n = @typeInfo(E).@"enum".field_names.len;
        \\    return struct { pub const count: comptime_int = n; };
        \\}
        \\fn Storage(comptime n: usize) type { return struct { bytes: [n]u8 }; }
        \\fn Map(comptime E: type) type {
        \\    return struct {
        \\        const Indexer = Index(E);
        \\        const Bits = Storage(Indexer.count);
        \\        bits: Bits,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const A = enum { x, y };
        \\    const B = enum { a, b, c, d };
        \\    return @sizeOf(Map(B)) * 10 + @sizeOf(Map(A));
        \\}
    , "start", 42);
}

test "a factory literal resolves a nested field's declaration literal" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Storage(comptime T: type) type {
        \\    return struct {
        \\        value: T,
        \\        pub const empty: @This() = .{ .value = 42 };
        \\    };
        \\}
        \\fn Map(comptime T: type) type {
        \\    return struct {
        \\        const Bits = Storage(T);
        \\        bits: Bits,
        \\        pub const empty: @This() = .{ .bits = .empty };
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const map: Map(u8) = .empty;
        \\    return map.bits.value;
        \\}
    , "start", 42);
}

test "a factory captures a frozen enum slice for runtime lookup" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn make(comptime E: type) []const E {
        \\    comptime {
        \\        var a: [2]E = undefined;
        \\        for (&a, @typeInfo(E).@"enum".field_values) |*e, n| e.* = @fromBackingInt(@intCast(n));
        \\        const final = a;
        \\        return &final;
        \\    }
        \\}
        \\fn Index(comptime E: type) type {
        \\    const keys = make(E);
        \\    return struct {
        \\        fn indexOf(e: E) usize {
        \\            for (keys, 0..) |k, i| if (e == k) return i;
        \\            unreachable;
        \\        }
        \\        fn key(i: usize) E { return keys[i]; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const E = enum(i16) { a = -513, b = 42 };
        \\    const I = Index(E);
        \\    if (I.indexOf(.b) != 1 or I.key(0) != E.a) return 1;
        \\    return @intCast(@backingInt(I.key(1)));
        \\}
    , "start", 42);
}

test "generic enum slice preserves its stride through a call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn tail(comptime E: type, tags: []const E) []const E { return tags[1..]; }
        \\export fn start() u8 {
        \\    const E = enum(u16) { a = 511, b = 42 };
        \\    const tags = tail(E, &.{ .a, .b });
        \\    return if (tags.len == 1 and tags[0] == E.b) 42 else 1;
        \\}
    , "start", 42);
}

test "generic enum slice from reflected tag values" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn make(comptime E: type, comptime nums: []const comptime_int) []const E {
        \\    comptime {
        \\        var a: [nums.len]E = undefined;
        \\        for (&a, nums) |*e, n| e.* = @fromBackingInt(@intCast(n));
        \\        const final = a;
        \\        return &final;
        \\    }
        \\}
        \\inline fn tags(comptime E: type) []const E {
        \\    return comptime make(E, @typeInfo(E).@"enum".field_values);
        \\}
        \\fn dense(comptime T: type) type {
        \\    for (tags(T), 0..) |value, i| {
        \\        if (@backingInt(value) != i) break;
        \\    } else {
        \\        return T;
        \\    }
        \\    return void;
        \\}
        \\export fn start() u8 {
        \\    const E = enum(i16) { a = -511, b = 42 };
        \\    const items = tags(E);
        \\    const One = enum { only };
        \\    const singleton = tags(One);
        \\    if (singleton.len != 1 or singleton[0] != One.only) return 2;
        \\    const U = union(enum) { x: u8, y: void, z: bool };
        \\    const Tag = @typeInfo(U).@"union".tag_type.?;
        \\    const generated = tags(Tag);
        \\    if (generated.len != 3 or generated[2] != Tag.z) return 3;
        \\    if (dense(Tag) != Tag) return 4;
        \\    return if (items.len == 2 and items[0] == E.a and items[1] == E.b) 42 else 1;
        \\}
    , "start", 42);
}

test "enum field labels define the fields of an indexed table" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Fields(comptime E: type) type {
        \\    const labels = @typeInfo(E).@"enum".field_names;
        \\    return @Struct(.auto, null, labels, &@splat(u8), &@splat(.{}));
        \\}
        \\fn lookup(comptime E: type, row: Fields(E)) u8 {
        \\    return row.first - row.second;
        \\}
        \\export fn start() u8 {
        \\    const E = enum { first, second };
        \\    const row: Fields(E) = .{ .second = 7, .first = 35 };
        \\    if (lookup(E, .{ .first = 45, .second = 3 }) != 42) return 1;
        \\    return row.first + row.second;
        \\}
    , "start", 42);
}

test "an index method returns its captured enum with a signed offset" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Index(comptime E: type) type {
        \\    return struct {
        \\        pub fn key(i: usize) E {
        \\            const n = @as(isize, @bitCast(i)) - 3;
        \\            return @as(E, @fromBackingInt(@intCast(@as(@typeInfo(E).@"enum".tag_type, @intCast(n)))));
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const E = enum(i4) { b = -2, a = -3 };
        \\    const I = Index(E);
        \\    return if (I.key(1) == E.b and I.key(0) == E.a) 42 else 0;
        \\}
    , "start", 42);
}

test "enum index factory selects an empty namespace before accessing tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Index(comptime E: type) type {
        \\    const len = @typeInfo(E).@"enum".field_names.len;
        \\    @setEvalBranchQuota(10 + len);
        \\    if (@typeInfo(E).@"enum".mode == .nonexhaustive) return struct { pub const Key = E; pub const count = 13; };
        \\    if (len == 0) return struct { pub const Key = E; pub const count = 29; };
        \\    @compileError("unexpected enum");
        \\}
        \\export fn start() usize {
        \\    const A = enum {};
        \\    const B = enum(u4) { a, _ };
        \\    const Empty = Index(A);
        \\    const Open = Index(B);
        \\    if (Empty.Key != A or Open.Key != B) return 1;
        \\    return Empty.count + Open.count;
        \\}
    , "start", 42);
}

test "fallible generic enum results preserve the tag and error" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn read(comptime E: type, ok: bool) error{Empty}!E {
        \\    if (!ok) return error.Empty;
        \\    return .good;
        \\}
        \\export fn start() u8 {
        \\    const Tag = enum(u16) { first, good = 298 };
        \\    const value = read(Tag, true) catch return 1;
        \\    if (value != .good) return 2;
        \\    _ = read(Tag, false) catch |err| {
        \\        if (err != error.Empty) return 3;
        \\        return @truncate(@backingInt(value));
        \\    };
        \\    return 4;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "generic fallible aligned slices keep enum identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u16) { first = 7, last = 513 };
        \\fn view(comptime T: type, bytes: []align(2) u8) error{Empty}![]align(@alignOf(T)) T {
        \\    if (bytes.len == 0) return error.Empty;
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(bytes.ptr);
        \\    return ptr[0..bytes.len / @sizeOf(T)];
        \\}
        \\export fn start() u8 {
        \\    var bytes: [6]u8 align(2) = undefined;
        \\    const items = view(E, &bytes) catch return 1;
        \\    items[0] = .first;
        \\    items[1] = .last;
        \\    @memcpy(items[2..], items[0..1]);
        \\    if (items[2] != .first) return 2;
        \\    @memmove(items[1..], items[0..2]);
        \\    return bytes[4] * 10 + bytes[5];
        \\}
    , "start", 12);
}

test "byte slices cast to enum slices preserve stride and tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Packet = struct { const Tag = enum(u16) { a = 7, b = 513 }; };
        \\fn view(bytes: []const u8) []const Packet.Tag {
        \\    return @ptrCast(@alignCast(bytes));
        \\}
        \\export fn start() u16 {
        \\    const bytes: [4]u8 align(2) = .{ 7, 0, 1, 2 };
        \\    const items = view(&bytes);
        \\    return @backingInt(items[items.len - 1]);
        \\}
    , "start", 513);
}

test "fallible factory methods return pointers to captured enums" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u16) { a = 7, b = 42 };
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        items: []const T,
        \\        fn at(self: *const @This(), i: usize) error{Bounds}!*const T {
        \\            if (i >= self.items.len) return error.Bounds;
        \\            return &self.items[i];
        \\        }
        \\    };
        \\}
        \\export fn start() u16 {
        \\    const list: List(E) = .{ .items = &.{ .a, .b } };
        \\    const p = list.at(1) catch return 1;
        \\    return @backingInt(p.*);
        \\}
    , "start", 42);
}

test "mutable locals use the imported switch-selected enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const api = @import(\"api.zig\"); export fn start() u8 { var e: api.E = api.get(); e = .";
    const tail = "; return @backingInt(e); }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "second" ++ tail },
        .{ .path = "api.zig", .bytes =
        \\const arch = @import("builtin").cpu.arch;
        \\pub const E = switch (arch) {
        \\    .aarch64 => enum(u8) { other },
        \\    else => enum(u8) { first, second = 17 },
        \\};
        \\pub fn get() E { return .first; }
        },
    };
    try tests.checkFiles(&s, &files, "start", 17);
    files[0].bytes = head ++ "other" ++ tail;
    try testing.expectError(error.MissingMember, s.compileFiles(&files, "start"));
}

test "generic fallible enum preserves explicit tags and errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u8) { a = 9, b = 42 };
        \\fn read(T: type, fail: bool) error{Bad}!T {
        \\    if (fail) return error.Bad;
        \\    return .b;
        \\}
        \\export fn start() u8 {
        \\    const v = read(E, false) catch return 1;
        \\    if (v != E.b) return 2;
        \\    _ = read(E, true) catch return @intFromEnum(v);
        \\    return 3;
        \\}
    , "start", 42);
}

test "enum method on a union payload in a record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Token = @import("token.zig");
        \\const Extra = union { none: void, expected: Token.Tag, offset: usize };
        \\const ParseError = struct { extra: Extra };
        \\fn read(e: ParseError) u8 { return e.extra.expected.symbol()[0]; }
        \\export fn start() u8 {
        \\    if (read(.{ .extra = Extra{ .expected = .a } }) != 'A') return 1;
        \\    return read(.{ .extra = Extra{ .expected = .b } });
        \\}
        },
        .{ .path = "token.zig", .bytes =
        \\pub const Tag = enum(u8) {
        \\    a = 7, b = 29,
        \\    pub fn symbol(tag: Tag) []const u8 { return if (tag == .a) "A" else "B"; }
        \\};
        },
    }, "start", 'B');
}

test "a tuple forwards a runtime union tag beside a slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Token = union(enum) { a: u8, longer: u32 };
        \\fn first(args: anytype) u8 {
        \\    return @tagName(args[0])[0] + args[1][0];
        \\}
        \\fn read(flag: bool, bytes: []const u8) u8 {
        \\    const tokens = [_]Token{ .{ .a = 5 }, .{ .longer = 15 } };
        \\    const token = tokens[@intFromBool(flag)];
        \\    return first(.{ token, bytes });
        \\}
        \\export fn start() u8 {
        \\    if (read(false, "!") != 'a' + '!') return 1;
        \\    if (read(true, "!") != 'l' + '!') return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "optional enum fields track the declaring container across tag edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Query = struct { arch: ?Cpu.Arch = null };
        \\fn get() Query { return .{ .arch = .x86 }; }
        \\export fn start() u8 {
        \\    const q = get();
        \\    return @backingInt(q.arch.?);
        \\}
    ;
    try tests.checkSource(&s, "const Cpu = struct { const Arch = enum(u8) { arm, x86 = 42 }; };" ++ source, "start", 42);
    try tests.checkSource(&s, "const Cpu = struct { const Arch = enum(u8) { x86, arm = 42 }; };" ++ source, "start", 0);
}

test "anonymous enum defaults and overrides beside an optional enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { hot, cold };
        \\const Config = struct {
        \\    policy: enum { first, middle, last } = .middle,
        \\    mode: ?Mode = null,
        \\};
        \\fn read(c: Config) u8 {
        \\    if (c.mode != null) return 9;
        \\    return @backingInt(c.policy);
        \\}
        \\export fn start() u8 {
        \\    return read(.{ .policy = .last }) * 10 + read(.{});
        \\}
    , "start", 21);
}

test "an initially undefined enum field can be assigned later" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Packet = struct { guard: u32, tag: Tag, const Tag = enum { empty, full }; };
        \\export fn start() u8 {
        \\    var packet: Packet = .{ .guard = 42, .tag = undefined };
        \\    packet.tag = .full;
        \\    return @intFromBool(packet.tag != .full or packet.guard != 42);
        \\}
    , "start", 0);
}

test "generic slice parameters keep the enum identity and stride" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const E = enum(u16) { a = 513, b = 9 };
        \\const Other = enum(u16) { a = 513, b = 9 };
        \\fn same(comptime T: type, a: []const T, b: []const T) bool {
        \\    return a[1] == b[0] and a[0] != b[0];
        \\}
        \\export fn start() u8 {
        \\    const items = [_]E{ .a, .b };
        \\    return @intFromBool(same(
    ;
    const tail = ", &items, &.{.b})); }";
    try tests.checkSource(&s, head ++ "E" ++ tail, "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
}

test "qualified enum slices preserve tag values during iteration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Packet = struct { const Tag = enum(u16) { first = 513, last = 7 }; };
        \\fn sum(tags: []const Packet.Tag) u16 {
        \\    var result: u16 = 0;
        \\    for (tags) |tag| result += @intFromEnum(tag);
        \\    return result;
        \\}
        \\export fn start() u8 { return @intFromBool(sum(&.{ .first, .last }) != 520); }
    , "start", 0);
}

test "qualified enum slices retain their stride through nested fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Packet = struct { const Tag = enum(u16) { first = 513, last = 7, _ }; };
        \\const Frame = struct {
        \\    header: Header,
        \\    const Header = struct { tags: []const Packet.Tag };
        \\};
        \\fn score(tags: []const Packet.Tag) usize {
        \\    const frame: Frame = .{ .header = .{ .tags = tags } };
        \\    var result: usize = 0;
        \\    for (frame.header.tags, 0..) |tag, i| {
        \\        const weight: usize = if (i == frame.header.tags.len - 1) 2 else 1;
        \\        result += @backingInt(tag) * weight;
        \\    }
        \\    return result;
        \\}
        \\export fn start() u8 { return @intFromBool(score(&.{ .first, .last }) != 527); }
    , "start", 0);
}

test "pointers to enum arrays preserve tag identity across a mutable and a const loan" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { const Index = enum(u32) { first = 13, second = 42, _ }; };
        \\fn score(a: *const [2]Node.Index) u8 { return @intCast(@backingInt(a[1])); }
        \\fn fill(buf: *[2]Node.Index) u8 {
        \\    buf[0] = .first;
        \\    buf[1] = .second;
        \\    return score(buf);
        \\}
        \\export fn start() u8 {
        \\    var buffer: [2]Node.Index = undefined;
        \\    return fill(&buffer);
        \\}
    , "start", 42);
}

test "qualified enum slice results retain their stride and tag identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { const Index = enum(u32) { first = 13, second = 42, _ }; };
        \\fn tail(a: []const Node.Index) []const Node.Index { return a[1..]; }
        \\export fn start() u8 {
        \\    const a = tail(&.{ .first, .second });
        \\    if (a.len != 1) return 2;
        \\    return @intCast(@intFromEnum(a[0]));
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\const Node = struct { const Index = enum(u32) { first = 13, second = 42, _ }; };
        \\fn tail(a: []const Node.Index, yes: bool) ?[]const Node.Index {
        \\    if (!yes) return null;
        \\    return a[1..];
        \\}
        \\export fn start() u8 {
        \\    if (tail(&.{ .first, .second }, false) != null) return 1;
        \\    const a = tail(&.{ .first, .second }, true).?;
        \\    if (a.len != 1) return 2;
        \\    return @intCast(@backingInt(a[0]));
        \\}
    , "start", 42);
}

test "a generic function returns a mutable slice of a qualified enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { const Index = enum(u32) { a = 9, b = 42, _ }; };
        \\fn view(comptime n: usize, buffer: *[n]Node.Index) []Node.Index { return buffer[0..]; }
        \\fn read(comptime n: usize, buffer: [n]Node.Index) u32 { return @intFromEnum(buffer[1]); }
        \\export fn start() u32 {
        \\    var buf: [2]Node.Index = undefined;
        \\    buf[0] = .a;
        \\    buf[1] = .a;
        \\    const idx = view(2, &buf);
        \\    idx[1] = .b;
        \\    return read(2, buf);
        \\}
    , "start", 42);
}

test "a generic enum slice can view a subslice of its backing integers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u32) { a = 9, b = 42, _ };
        \\fn cast(words: []const u32, comptime T: type) []const T { return @ptrCast(words[1..]); }
        \\export fn start() u32 {
        \\    const words = [_]u32{ 111, 9, 42 };
        \\    const indices = cast(&words, Index);
        \\    if (indices.len != 2) return 0;
        \\    return @intFromEnum(indices[1]);
        \\}
    , "start", 42);
}

test "a mutable qualified enum slice writes through its byte view" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { const Index = enum(u8) { first = 13, second = 42, _ }; };
        \\fn view(bytes: []u8) []Node.Index { return @ptrCast(bytes); }
        \\export fn start() u8 {
        \\    var data = [_]u8{ 13, 7, 19 };
        \\    const indices = view(data[0..2]);
        \\    indices[1] = .second;
        \\    if (indices[0] != .first or indices.len != 2 or data[2] != 19) return 0;
        \\    return data[1];
        \\}
    , "start", 42);
}

test "a type switch returning an enum keeps the selected capture" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(T: type) T {
        \\    return switch (@typeInfo(T)) {
        \\        .@"enum" => |e| if (e.mode == .exhaustive) .yes else .no,
        \\        else => @compileError("expected enum"),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const E = enum(u8) { no = 2, yes = 41 };
        \\    return @intFromEnum(choose(E));
        \\}
    , "start", 41);
}

test "noinline specializations preserve anonymous enum identity across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Reader = struct {
        \\    flag: bool,
        \\    noinline fn read(r: *Reader, T: type) T {
        \\        return if (r.flag) .yes else .no;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var r = Reader{ .flag = true };
        \\    const a = r.read(enum { no, yes });
        \\    const b = r.read(
    ;
    const suffix =
        \\    );
        \\    if (a != .yes) return 1;
        \\    return @intFromEnum(b);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "enum { yes, no }" ++ suffix, "start", 0);
    try tests.checkSource(&s, prefix ++ "enum { no, yes }" ++ suffix, "start", 1);
}

test "noinline specializations keep reflected union tags distinct across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const A = union(enum) { off, on: usize };
        \\const B = union(enum) {
    ;
    const suffix =
        \\};
        \\noinline fn choose(T: type, flag: bool) T { return if (flag) .on else .off; }
        \\export fn start() u8 {
        \\    const a = choose(@typeInfo(A).@"union".tag_type.?, true);
        \\    const b = choose(@typeInfo(B).@"union".tag_type.?, true);
        \\    if (@TypeOf(a) == @TypeOf(b)) return 2;
        \\    if (@intFromEnum(a) != 1) return 3;
        \\    return @intFromEnum(b);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "on: usize, off" ++ suffix, "start", 0);
    try tests.checkSource(&s, prefix ++ "off, on: usize" ++ suffix, "start", 1);
}

test "inline for specializes calls with typed enum array captures" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u8) { a = 1, b = 40, _ };
        \\fn read(comptime k: Kind) u8 { return @backingInt(k); }
        \\export fn start() u8 {
        \\    var sum: u8 = 0;
        \\    inline for ([_]Kind{ .a, .b, .a }) |k| {
        \\        sum += read(k);
        \\    }
        \\    return sum;
        \\}
    , "start", 42);
}

test "inline for joins runtime slice breaks with null on exhaustion" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const E = enum(u8) { short = 9, x = 3, _ };
        \\fn lookup(n: u8) ?[:0]const u8 {
        \\    const info = @typeInfo(E).@"enum";
        \\    return inline for (info.field_names, info.field_values) |name, value| {
        \\        if (n == value) break name;
        \\    } else null;
        \\}
        \\export fn start() u8 {
        \\    const name = lookup(
    ;
    const suffix =
        \\    ) orelse return 42;
        \\    return name[0] + @as(u8, @intCast(name.len));
        \\}
    ;
    inline for (.{ "9", "3", "1", "9" }, .{ 120, 121, 42, 120 }) |input, expected| {
        try tests.checkSource(&s, prefix ++ input ++ suffix, "start", expected);
    }
}

test "inline for keeps array literal names known beside runtime inputs" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { x: u8, pub const longer = 3; };
        \\fn run(a: u8) u8 {
        \\    var n: u8 = 0;
        \\    inline for ([_][]const u8{ "x", "longer", "no" }, [_]u8{ a, 2, 9 }) |name, b| {
        \\        if (@TypeOf(name) != []const u8) return 1;
        \\        if (@hasDecl(R, name) or @hasField(R, name)) n += b;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return run(40); }
    , "start", 42);
}

test "inline for preserves field names in a constant slice of strings" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Section = struct { const Id = enum(u8) { a = 2, longer = 4 }; };
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    inline for (@as([]const []const u8, &.{ "longer", "a" })) |name| {
        \\        const id = @field(Section.Id, name);
        \\        n = n * 10 + @intFromEnum(id);
        \\    }
        \\    return n;
        \\}
    , "start", 42);
}

test "the first matching enum break skips later guards and the error return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { none, pair, letter };
        \\inline fn parse(bytes: []const u8) error{Invalid}!u8 {
        \\    const kind: Kind = aug: {
        \\        if (bytes.len == 0) break :aug .none;
        \\        if (bytes[0] == 'z') break :aug .letter;
        \\        if (bytes.len == 2) break :aug .pair;
        \\        return error.Invalid;
        \\    };
        \\    return switch (kind) { .none => 1, .letter => 3, .pair => 8 };
        \\}
        \\fn probe(bytes: []const u8) u8 { return (parse(bytes) catch 20) + 1; }
        \\export fn start() u8 { return probe("") + probe("zz") + probe("eh") + probe("X"); }
    , "start", 36);
}

test "guarded enum breaks skip the fallible calls before a return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u8) { a = 3, b = 7 };
        \\fn matches(x: u8, n: u8) bool { return x == n; }
        \\fn miss(x: u8, count: *u8) error{Bad}!void {
        \\    count.* += 1;
        \\    if (x == 4) return error.Bad;
        \\}
        \\fn parse(x: u8, count: *u8) error{Bad}!u8 {
        \\    const kind: Kind = pick: {
        \\        if (matches(x, 1)) break :pick .a;
        \\        if (matches(x, 2)) break :pick .b;
        \\        try miss(x, count);
        \\        return 11;
        \\    };
        \\    return @backingInt(kind);
        \\}
        \\export fn start() u8 {
        \\    var count: u8 = 0;
        \\    if ((parse(1, &count) catch 0) != 3 or (parse(2, &count) catch 0) != 7) return 1;
        \\    if ((parse(3, &count) catch 0) != 11 or (parse(4, &count) catch 0) != 0) return 2;
        \\    return count + 40;
        \\}
    , "start", 42);
}

test "a comptime callback must return the declared enum, not just its carrier" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Order = enum(u8) { lt, gt };
        \\const Other = enum(u8) { lt, gt };
        \\fn apply(comptime T: type, a: T, comptime f: fn (T) Order) bool {
        \\    return f(a) == .gt;
        \\}
        \\export fn start() u8 { return if (apply(u32, 5, compare)) 42 else 0; }
        \\fn compare(x: u32)
    ;
    const body = " { return if (x > 4) .gt else .lt; }";
    try tests.checkSource(&s, prefix ++ " Order" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ " Other" ++ body, "start"));
}

test "extern union defaults reinterpret captured bytes at the field offset" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const bytes = [_]u8{ 9, 23, 42, 77 };
        \\    const U = extern union { word: u32, byte: u8 };
        \\    const S = extern struct { prefix: u32, u: U = @as(*align(1) const U, @ptrCast(&bytes)).* };
        \\    const x: S = .{ .prefix = 5 };
        \\    if (x.u.word != 0x4d2a1709 or x.prefix != 5) return 1;
        \\    return x.u.byte;
        \\}
    , "start", 9);
}

test "a local union namespace global changes tag and payload together" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const U = union(enum) { a: u16, b: u32, var state: @This() = undefined; };
        \\    U.state = .{ .a = 321 };
        \\    if (U.state != .a or U.state.a != 321) return 1;
        \\    U.state = .{ .b = 123456 };
        \\    if (U.state == .a or U.state.b != 123456) return 2;
        \\    return 43;
        \\}
    , "start", 43);
}

test "a nested untagged union exposes its empty payload at comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Inner = union { some: u8, none: void };
        \\    const Wrapper = struct { prefix: u32, inner: Inner };
        \\    const val: Wrapper = .{ .prefix = 1, .inner = .{ .none = {} } };
        \\    comptime if (val.inner.none != {}) @compileError("expected void");
        \\    const full: Wrapper = .{ .prefix = 4, .inner = .{ .some = 37 } };
        \\    comptime if (full.inner.some != 37) @compileError("expected payload");
        \\    return 39;
        \\}
    , "start", 39);
}

test "extern fields retain a captured singleton enum's storage and identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Other = enum(u16) { only = 0x1234 };
        \\export fn start() u16 {
        \\    const E = enum(u16) { only = 0x1234 };
        \\    const S = extern struct { e: E, tail: u8 };
        \\    if (@sizeOf(S) != 4 or @offsetOf(S, "tail") != 2) return 0;
        \\    var v: S = undefined;
        \\    v.tail = 1;
        \\    v.e =
    ;
    const suffix =
        \\;
        \\    const ptr: *u16 = @ptrCast(&v);
        \\    return ptr.*;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ ".only" ++ suffix, "start", 0x1234);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "Other.only" ++ suffix, "start"));
}

test "a pointer store uses an anonymous enum beside an imported record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const State = struct { state: enum { first, invalid, missing, ok }, guard: u32, file: @import("Data.zig") };
        \\fn set(s: *State) bool {
        \\    s.state = .missing;
        \\    return s.state == .missing;
        \\}
        \\export fn start() u8 {
        \\    var s: State = undefined;
        \\    s.guard = 123;
        \\    if (!set(&s) or s.guard != 123) return 1;
        \\    return 42;
        \\}
        },
        .{ .path = "Data.zig", .bytes = "n: u32," },
    }, "start", 42);
}

test "an atomic exchange in a nested enum resolves its own name in the parent" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Footer = struct {
        \\    const Modify = enum(u16) {
        \\        none = 5, _,
        \\        fn encode(m: Modify, ptr: *Modify) Modify {
        \\            const low: u16 = @truncate(@intFromPtr(ptr));
        \\            return @fromBackingInt(@backingInt(m) ^ low);
        \\        }
        \\        fn reset(m: *Modify) void {
        \\            _ = @atomicRmw(Modify, m, .Xchg, .encode(.none, m), .monotonic);
        \\        }
        \\    };
        \\    fn read() u16 {
        \\        var m: Modify = .none;
        \\        m.reset();
        \\        return @backingInt(m.encode(&m));
        \\    }
        \\};
        \\export fn start() u16 { return Footer.read(); }
    , "start", 5);
}

test "a backing integer cast in a local enum uses the method's container" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const E = enum(u33) {
        \\        a = 1, b = 42,
        \\        fn copy(e: @This()) u8 {
        \\            const again: @This() = @fromBackingInt(@backingInt(e));
        \\            return @intCast(@backingInt(again));
        \\        }
        \\    };
        \\    return E.copy(.b);
        \\}
    , "start", 42);
}

test "a switch arm converts the backing integer in the enum field's context" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Count = enum(usize) { unknown = 99, _ };
        \\const Trace = struct { skipped: Count };
        \\fn build(n: usize) Trace {
        \\    return .{ .skipped = switch (n) {
        \\        else => @fromBackingInt(@intCast(n -| 1)),
        \\        0, 100 => .unknown,
        \\    } };
        \\}
        \\export fn start() usize {
        \\    return @backingInt(build(3).skipped) + @backingInt(build(0).skipped);
        \\}
    , "start", 101);
}

test "enum methods receive the old exchange value and the current atomic load" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Cell = struct {
        \\    state: State,
        \\    const State = enum(u16) {
        \\        a = 33, b = 89, _,
        \\        fn identity(m: State, _: *State) State { return m; }
        \\    };
        \\    fn change(c: *Cell) State {
        \\        return @atomicRmw(State, &c.state, .Xchg, .b, .monotonic).identity(&c.state);
        \\    }
        \\};
        \\var cell: Cell = .{ .state = .a };
        \\fn read(initial: ?*Cell) Cell.State {
        \\    var c = initial.?;
        \\    _ = &c;
        \\    return @atomicLoad(
    ;
    const tail =
        \\    ).identity(&c.state);
        \\}
        \\export fn start() u8 {
        \\    if (cell.change() != .a) return 1;
        \\    if (read(&cell) != .b) return 2;
        \\    return 3;
        \\}
    ;
    try tests.checkSource(&s, head ++ "Cell.State, &c.state, .unordered" ++ tail, "start", 3);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Cell.State, &c.state, .release" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "u16, &c.state, .unordered" ++ tail, "start"));
}

test "imported backing constants track private sibling tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const Kind = enum(u4) { a = 1, b = 5, _, ";
    const suffix =
        \\    pub const extra: Kind = @fromBackingInt(@intCast(@backingInt(base) + 3));
        \\};
        \\pub const bit = @backingInt(Kind.b);
        \\pub const extra = @backingInt(Kind.extra);
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 { return (@as(u8, 1) << @intCast(lib.bit)) + lib.extra; }
        },
        .{ .path = "lib.zig", .bytes = prefix ++ "const base: Kind = @fromBackingInt(@intCast(7));" ++ suffix },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = prefix ++ "const base: Kind = .a;" ++ suffix;
    try tests.checkFiles(&s, &files, "start", 36);
    files[1].bytes = prefix ++ "const base: u4 = 7;" ++ suffix;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "qualified enum pointer parameters exchange tags without losing identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const io = @import("io.zig");
        \\fn set(event: *io.Event) u32 {
        \\    return @intFromEnum(@atomicRmw(io.Event, event, .Xchg, .is_set, .release));
        \\}
        \\export fn start() u32 {
        \\    var event: io.
    ;
    const tail =
        \\ = .waiting;
        \\    const old = set(&event);
        \\    return old * 10 + @intFromEnum(event);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "Event" ++ tail },
        .{ .path = "io.zig", .bytes = "pub const Event = enum(u32) { unset, waiting, is_set }; pub const Other = enum(u32) { unset, waiting, is_set };" },
    };
    try tests.checkFiles(&s, &files, "start", 12);
    files[0].bytes = head ++ "Other" ++ tail;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "imported enum pointer aliases track tag edits, identity and constness" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const io = @import("io.zig");
        \\const ops = @import("ops.zig");
        \\export fn start() usize {
    ;
    const tail =
        \\ n: io.Limit = .low;
        \\    ops.set(&n);
        \\    return ops.read(&n);
        \\}
    ;
    const ops =
        \\pub fn set(n: *Limit) void { n.* = .high; }
        \\pub fn read(n: *const Limit) usize { return @backingInt(n.*); }
    ;
    const alias = "const Limit = @import(\"io.zig\").Limit;";
    const io = "pub const Other = enum(usize) { low, high = 17, _ }; pub const Limit = enum(usize) { low, high = ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "var" ++ tail },
        .{ .path = "ops.zig", .bytes = alias ++ ops },
        .{ .path = "io.zig", .bytes = io ++ "11, _ };" },
    };
    try tests.checkFiles(&s, &files, "start", 11);
    files[2].bytes = io ++ "17, _ };";
    try tests.checkFiles(&s, &files, "start", 17);
    files[1].bytes = "const Limit = @import(\"io.zig\").Other;" ++ ops;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = alias ++ ops;
    files[0].bytes = head ++ "const" ++ tail;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "an enum field lends its own storage and keeps the receiver's constness" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const io = @import("io.zig");
        \\const Group = struct { state: usize, event: io.Event };
        \\fn set(event: *io.Event) u32 {
        \\    return @intFromEnum(@atomicRmw(io.Event, event, .Xchg, .is_set, .release));
        \\}
        \\fn finish(wg: *
    ;
    const body =
        \\Group) u32 { return set(&wg.event); }
        \\export fn start() u32 {
        \\    var group = Group{ .state = 3, .event = .waiting };
        \\    const old = finish(&group);
        \\    return old * 10 + @intFromEnum(group.event);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = prefix ++ body },
        .{ .path = "io.zig", .bytes = "pub const Event = enum(u32) { unset, waiting, is_set };" },
    };
    try tests.checkFiles(&s, &files, "start", 12);
    files[0].bytes = prefix ++ "const " ++ body;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "qualified enum constants keep their declared types across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const E = @import("flags.zig").Selected;
        \\fn take(n: u32) u8 { return @intCast(n); }
        \\export fn start() u8 { return
    ;
    const flags =
        \\const Word = u8;
        \\pub const Selected = if (false) void else enum(u8) {
        \\    one = 1, two = 2, _,
        \\    pub const code = seed + 3;
        \\    pub const other: Word = 7;
        \\    pub const alias: Selected = .two;
        \\    const seed =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = prefix ++ " take(E.code) + E.other + @backingInt(E.alias); }" },
        .{ .path = "flags.zig", .bytes = flags ++ "9; };" },
    };
    try tests.checkFiles(&s, &files, "start", 21);
    files[1].bytes = flags ++ "30; };";
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = prefix ++ " E.seed; }";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
    files[0].bytes = prefix ++ " @backingInt(E.code); }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "optional enum parameters preserve imported identity, null and all tag bits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const lib = @import("lib.zig");
        \\fn read(e: ?lib.E) u8 {
        \\    if (e) |v| return if (@backingInt(v) == 0xffffffff) 40 else 2;
        \\    return 0;
        \\}
        \\inline fn forward(e: ?lib.E) u8 { return read(e); }
        \\fn fromOptions(o: lib.Options) u8 { return forward(o.e); }
    ;
    const valid = prefix ++
        \\export fn start() u8 {
        \\    if (read(null) != 0 or forward(.zero) != 2 or read(lib.E.last) != 40) return 1;
        \\    return fromOptions(.{}) + fromOptions(.{ .e = .zero }) + fromOptions(.{ .e = .last });
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = valid },
        .{ .path = "lib.zig", .bytes = "pub const E = enum(u32) { zero, last = 0xffffffff, _ }; pub const Options = struct { e: ?E = null };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = prefix ++ "const Other = enum(u32) { zero, last = 0xffffffff, _ }; export fn start() u8 { return read(@as(?Other, .zero)); }";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[0].bytes = prefix ++
        \\fn known(comptime e: ?lib.E) u8 { return read(e); }
        \\fn runtime(e: ?lib.E) u8 { return known(e); }
        \\export fn start() u8 { return runtime(.zero); }
    ;
    try testing.expectError(error.RuntimeArgument, s.compileFiles(&files, "start"));
    files[0].bytes = valid;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "file constants pass record and scalar payloads through the same union" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const Point = struct { x: i32, y: i32 };
        \\const U = union(enum) { empty, small: u8, pair: Point };
        \\const small = U{ .small = 13 };
        \\fn read(u: U) u8 {
        \\    return switch (u) {
        \\        U.pair => |pt| @intCast(pt.x - pt.y),
        \\        U.small => |n| n,
        \\        else => unreachable,
        \\    };
        \\}
        \\export fn start() u8 { return read(pair) + read(small); }
    ;
    try tests.checkSource(&s, "const pair = U{ .pair = Point{ .x = 32, .y = 3 } };" ++ body, "start", 42);
    try tests.checkSource(&s, "const pair = U{ .pair = Point{ .x = 32, .y = 7 } };" ++ body, "start", 38);
}

test "array literals preserve sparse enum tags and declaration identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\export fn start() u8 {
        \\    const Items = enum(u8) { one = 5, two = 37 };
        \\    const array = [_]Items{ .one, .two };
        \\    if (array[0] != .one or array[1] != .two) return 1;
        \\    return @backingInt(array[0]) + @backingInt(array[1]);
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(
        \\export fn start() u8 {
        \\    const Items = enum(u8) { one = 5, two = 37 };
        \\    const Other = enum(u8) { one = 5, two = 37 };
        \\    const array = [_]Items{ .one, Other.two };
        \\    return @backingInt(array[1]);
        \\}
    , "start"));
    try tests.checkSource(&s, source, "start", 42);
}

test "each function pays for a shared computed enum tag" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn value() comptime_int { return 21; }
        \\const E = enum(u8) { a = value(), b };
        \\export fn start() u16 { return @backingInt(E.a) + again(); }
        \\fn count(n: u16) u16 {
        \\    var i: u16 = 0;
        \\    while (i < n) : (i += 1) {}
        \\    return i;
        \\}
        \\fn again() u16 {
        \\    const a = @backingInt(E.a);
        \\    const b = comptime count(
    ;
    const suffix = "); return a + b; }";
    // The tag and count each cost a call, leaving 998 loop iterations.
    try tests.checkSource(&s, prefix ++ "998" ++ suffix, "start", 1040);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ "999" ++ suffix, "start"));
    try testing.expectEqual(11, s.diagnostic.?.location.line);
}

test "computed enum tags reach namespace checks again after edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const E = enum(@Int(.unsigned, @bitSizeOf(usize) - 3)) {
        \\    comptime { if (!valid) @compileError("invalid"); }
        \\    a = 42, _,
        \\};
        \\export fn start() u8 { const n: Alias = E.a; return @intCast(@backingInt(n)); }
    ;
    const valid = "const valid = true; const Alias = E; " ++ body;
    try tests.checkSource(&s, valid, "start", 42);
    try testing.expectError(error.ComptimeError, s.compile("const valid = false; const Alias = E; " ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.compile("const valid = true; const Alias = enum(u61) { a = 42, _ }; " ++ body, "start"));
    try tests.checkSource(&s, valid, "start", 42);
}

test "local enum array stores backing values and preserves declaration identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\export fn start() u8 {
        \\    const Items = enum(i16) { one = -513, two = 1025 };
        \\    const array = [_]Items{ .one, .two, .one };
    ;
    try tests.checkSource(&s, source ++
        \\    var index: usize = 1;
        \\    _ = &index;
        \\    if (@sizeOf([3]Items) != 6) return 1;
        \\    if (@backingInt(array[index]) != 1025) return 2;
        \\    if (@backingInt(array[2]) != -513) return 3;
        \\    var sum: i16 = 0;
        \\    for (array) |item| sum += @backingInt(item);
        \\    if (sum != -1) return 5;
        \\    return if (array[0] == Items.one) 42 else 4;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++
        \\    const Other = enum(i16) { one = -513, two = 1025 };
        \\    return if (array[0] == Other.one) 42 else 1;
        \\}
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++
        \\    const Other = enum(i16) { one = -513, two = 1025 };
        \\    const wrong = [_]Other{ array[0] };
        \\    return if (wrong[0] == .one) 42 else 1;
        \\}
    , "start"));
}

test "local enum field supplies the result type through a conditional call argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\export fn start() u8 {
        \\    const E = enum { a, b };
        \\    const S = struct { e: E };
        \\    const N = struct {
        \\        fn read(s: S) u8 { return if (s.e == .b) 40 else 2; }
        \\    };
        \\    var runtime = true;
        \\    _ = &runtime;
    ;
    try tests.checkSource(&s, source ++
        \\    if (N.read(.{ .e = if (!runtime) .a else .b }) != 40) return 1;
        \\    if (N.read(.{ .e = if (runtime) .a else .b }) != 2) return 2;
        \\    return N.read(.{ .e = if (runtime) .b else unreachable }) + 2;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++
        \\    const Other = enum { a, b };
        \\    return N.read(.{ .e = if (runtime) .a else Other.b });
        \\}
    , "start"));
}

test "enum namespace constants preserve the signed bits of unnamed tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(i32) {
        \\    _,
        \\    const neg: E = @bitCast(@as(u32, 0xffffffff));
        \\    const pair = .{ .val = @as(E, .neg), .int = @as(@typeInfo(E).@"enum".tag_type, -1) };
        \\};
        \\export fn start() u8 { return if (@backingInt(E.pair.val) == E.pair.int) 42 else 1; }
    , "start", 42);
}

test "large enum parameters expose signed backing values, not field indices" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(i200) { other = 7, min = -(1 << 199) };
        \\fn read(e: E) u8 {
        \\    const n = @backingInt(e);
        \\    if (@TypeOf(n) != i200) return 1;
        \\    return if (n == -(1 << 199)) 42 else 2;
        \\}
        \\export fn start() u8 { return read(.min); }
    , "start", 42);
}

test "large reflected enum tags check the full integer before selecting a field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = enum(i200) { zero = 0, min = -(1 << 199) };
        \\fn decode(n: @typeInfo(E).@"enum".tag_type) u8 {
        \\    const e: E = @fromBackingInt(n);
        \\    return if (e == .min) 42 else 1;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { return decode(-(1 << 199)); }", "start", 42);
    try tests.checkSource(&s, source ++ "export fn start() u8 { return decode(1 << 198); }", "start", error.ReachedUnreachable);
    try testing.expectError(error.InvalidEnumTag, s.begin(source ++ "export fn start() u8 { const e: E = @fromBackingInt(1); return if (e == .min) 42 else 1; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "const Other = enum(i200){zero = 0, min = -(1 << 199)}; export fn start() u8 { const e: Other = @fromBackingInt(0); return if (e == E.zero) 42 else 1; }", "start"));
}

test "qualified members and returns use the enum selected by an imported optional type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const M = @import("mode.zig");
        \\const Alias = M.Mode;
        \\fn pick(flag: bool) M.Mode { return if (flag) .low else .alias; }
        \\fn other() Alias { return .high; }
        \\export fn start() u16 {
        \\    if (!M.Mode.enabled or pick(false) != other()) return 0;
        \\    return @backingInt(pick(true)) + @backingInt(pick(false));
        \\}
        },
        .{ .path = "mode.zig", .bytes =
        \\const config = @import("config.zig");
        \\pub const Mode = config.override orelse enum(u16) {
        \\    low = 3, high = 39, _,
        \\    pub const enabled = true;
        \\    pub const alias: @This() = .high;
        \\};
        },
        .{ .path = "config.zig", .bytes = "pub const override: ?type = null;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "callback and implementation share the enum selected by a null optional type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const caller =
        \\const File = @import("file.zig");
        \\const Ops = struct { check: *const fn (@import("dir.zig").Mode) u8 };
        \\fn choose() File.Mode { return if (File.Mode.enabled) .dir else unreachable; }
        \\fn check(mode: File.Mode) u8 {
        \\    if (@sizeOf(File.Mode) == 0) return 0;
        \\    return if (mode.bits() == 511) @sizeOf(@import("dir.zig").Mode) else 1;
        \\}
        \\export fn start() u8 { const ops: Ops = .{ .check = check }; return ops.check(choose()); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = caller },
        .{ .path = "dir.zig", .bytes = "pub const Mode = @import(\"file.zig\").Mode;" },
        .{ .path = "file.zig", .bytes =
        \\const Options = @import("options.zig");
        \\pub const Mode = Options.Mode orelse if (Options.Bits != u0) enum(Options.Bits) {
        \\    dir = 511, _,
        \\    pub const enabled = true;
        \\    pub fn bits(self: @This()) Options.Bits { return @backingInt(self); }
        \\} else enum(u16) {
        \\    dir = 7, _,
        \\    pub const enabled = true;
        \\    pub fn bits(self: @This()) u16 { return @backingInt(self); }
        \\};
        },
        .{ .path = "options.zig", .bytes =
        \\const root = @import("root");
        \\pub const Mode: ?type = if (@hasDecl(root, "override")) root.override else null;
        \\pub const Bits = if (@import("builtin").abi == .gnu) u16 else u32;
        },
    };
    try tests.checkFiles(&s, &files, "start", 4);
    s.abi = .gnu;
    try tests.checkFiles(&s, &files, "start", 2);
    files[3].bytes = "pub const Mode: ?type = null; pub const Bits = u0;";
    try tests.checkFiles(&s, &files, "start", 1);
    files[3].bytes = "pub const Mode: ?type = u64; pub const Bits = u0;";
    try testing.expectError(error.UnsupportedExpression, s.beginFiles(&files, "start"));
}

test "by-value callback records follow selected enum layout and scalar defaults across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("record.zig").R;
        \\const Ops = struct { check: *const fn (R) u8 };
        \\fn check(r: R) u8 {
        \\    if (!r.enabled) return 1;
        \\    return @as(u8, @intCast(@backingInt(r.mode))) + @sizeOf(R) + @offsetOf(R, "enabled");
        \\}
        \\export fn start() u8 { const ops: Ops = .{ .check = check }; return ops.check(.{}); }
        },
        .{ .path = "record.zig", .bytes =
        \\const Mode = @import("mode.zig").Mode;
        \\pub const R = struct { enabled: bool = true, mode: Mode = .on };
        },
        .{ .path = "mode.zig", .bytes =
        \\const Config = @import("config.zig");
        \\pub const Mode = Config.Mode orelse enum(Config.Bits) { on = 30, _ };
        },
        .{ .path = "config.zig", .bytes = "pub const Mode: ?type = null; pub const Bits = u32;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[3].bytes = "pub const Mode: ?type = null; pub const Bits = u16;";
    try tests.checkFiles(&s, &files, "start", 36);
    files[1].bytes = "pub const R = struct { enabled: bool = false, mode: @import(\"mode.zig\").Mode = .on };";
    try tests.checkFiles(&s, &files, "start", 1);
}

test "optional fields retain the selected enum across backing type edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Options = struct { mode: ?@import("mode.zig").Mode = null };
        \\fn read(o: Options) u8 {
        \\    if (o.mode) |m| return @intCast(@backingInt(m));
        \\    return @sizeOf(@import("mode.zig").Mode);
        \\}
        \\export fn start() u8 { return read(.{}) + read(.{ .mode = .on }); }
        },
        .{ .path = "mode.zig", .bytes =
        \\const Config = @import("config.zig");
        \\pub const Mode = Config.Mode orelse enum(Config.Bits) { on = 38, _ };
        },
        .{ .path = "config.zig", .bytes = "pub const Mode: ?type = null; pub const Bits = u32;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "pub const Mode: ?type = null; pub const Bits = u16;";
    try tests.checkFiles(&s, &files, "start", 40);
    files[2].bytes = "pub const Mode: ?type = u16; pub const Bits = u16;";
    try testing.expectError(error.UnsupportedExpression, s.beginFiles(&files, "start"));
}

test "nested options preserve qualified modes and optional protocols across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const net = @import("net.zig");
        \\fn open(o: net.Address.Bind) u8 {
        \\    if (o.only != null or o.broadcast) return 1;
        \\    const mode = @backingInt(o.mode);
        \\    if (o.protocol) |p| return mode + @as(u8, @intCast(@backingInt(p)));
        \\    return mode;
        \\}
        \\fn forward(o: net.Address.Connect) u8 {
        \\    return open(.{ .mode = o.mode, .protocol = o.protocol });
        \\}
        \\export fn start() u8 {
        \\    return open(.{ .mode = .stream }) + forward(.{ .protocol = .tcp });
        \\}
    ;
    const options =
        \\pub const Protocol = enum(u32) { tcp = 30, _ };
        \\pub const Other = enum(u32) { tcp = 30, _ };
        \\pub const Address = struct {
        \\    pub const Bind = struct { only: ?bool = null, broadcast: bool = false, mode: Socket.Mode, protocol: ?Protocol = null };
        \\    pub const Connect = struct { mode: Socket.Mode = .dgram, protocol: ?Selected = null };
        \\};
    ;
    const socket = "pub const Socket = struct { pub const Mode = enum(u8) { stream = 5, dgram = ";
    const selected = " }; }; const Selected = Protocol;";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "net.zig", .bytes = options ++ socket ++ "7" ++ selected },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = options ++ socket ++ "9" ++ selected;
    try tests.checkFiles(&s, &files, "start", 44);
    files[1].bytes = options ++ socket ++ "9 }; }; const Selected = Other;";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "anonymous enum parameters keep their declaration identity across calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn openDataFile(mode: enum { read, write }) u8 {
        \\    return switch (mode) { .read => 2, .write => 40 };
        \\}
        \\export fn start() u8 { return openDataFile(.read) + openDataFile(.write); }
    , "start", 42);
    try tests.checkSource(&s,
        \\fn read(mode: enum(u8) { a = 42, b = 91 }, other: @TypeOf(mode)) u8 {
        \\    if (mode == other) return 0;
        \\    return @backingInt(mode);
        \\}
        \\export fn start() u8 { return read(.a, .b); }
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(
        \\fn first(mode: enum { read, write }) u8 { return second(mode); }
        \\fn second(mode: enum { read, write }) u8 { return @backingInt(mode); }
        \\export fn start() u8 { return first(.write); }
    , "start"));
}

test "an anonymous parameter and its @TypeOf result share identity across tag edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn identity(mode: enum(u8) { read = 7, write = ";
    const suffix =
        \\}) @TypeOf(mode) { return mode; }
        \\export fn start() u8 { return @backingInt(identity(identity(.write))); }
    ;
    try tests.checkSource(&s, prefix ++ "42" ++ suffix, "start", 42);
    try tests.checkSource(&s, prefix ++ "91" ++ suffix, "start", 91);
}

test "an anonymous enum parameter resolves a computed tag in its backing type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(mode: enum(u8) {
        \\    a = @bitCast(packed struct(u8) { a: u8 }{ .a = @alignOf(struct {}) }),
        \\}) u8 { return @backingInt(mode); }
        \\export fn start() u8 { return read(.a); }
    , "start", 1);
}

test "anytype preserves dot literals until an ordinary or reified enum supplies the peer type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn check(a: anytype, b: anytype) u8 {
        \\    const T = @TypeOf(a, b);
        \\    if (@typeInfo(@TypeOf(a)) != .enum_literal) return 1;
        \\    if (@TypeOf(a, .absent) != @EnumLiteral()) return 2;
        \\    if (T != @TypeOf(b) or T != @TypeOf(b, .absent)) return 3;
        \\    return compare(T, a, b);
        \\}
        \\fn compare(comptime T: type, a: T, b: T) u8 { return if (a == b) 42 else 4; }
        \\export fn start() u8 {
    ;
    inline for (.{ "enum { foo }", "@Enum(u0, .exhaustive, &.{\"foo\"}, &.{0})" }) |site| {
        const source = prefix ++ "const E = " ++ site ++ "; const s: struct { E } = .{.foo};";
        try tests.checkSource(&s, source ++ "return check(.foo, s[0]); }", "start", 42);
        try testing.expectError(error.MissingMember, s.compile(source ++ "return check(.absent, s[0]); }", "start"));
        try testing.expectError(error.TypeMismatch, s.compile(source ++ "const F = " ++ site ++ "; return if (@TypeOf(.foo, s[0], F.foo) == E) 1 else 2; }", "start"));
    }
}

test "peer calls preserve optional enum tags and distinguish zero from null" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const E = enum(u8) { red = 0, blue = 23 };
        \\inline fn pair(a: anytype, b: anytype) u8 { return inner(@TypeOf(a, b), a, b); }
        \\fn inner(comptime T: type, a: T, b: T) u8 {
        \\    switch (@typeInfo(@TypeOf(a))) { .optional => {}, else => return 1, }
        \\    const first: u8 = if (a) |e| @backingInt(e) else 7;
        \\    const second: u8 = if (b) |e| @backingInt(e) else 11;
        \\    return first + second;
        \\}
        \\export fn start() u8 {
    ;
    try tests.checkSource(&s, prefix ++
        \\    return pair(@as(?E, .red), @as(?E, null)) + pair(null, @as(?E, .blue)) + pair(E.blue, null);
        \\}
    , "start", 75);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "const F = enum(u8) { red = 0 }; return pair(@as(?E, .red), F.red); }", "start"));
}

test "a peer error union keeps the enum declaration through success and failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Err = error{Oops, Lost};
        \\const E = enum(u8) { red = 0, blue = 23 };
        \\inline fn pair(a: anytype, b: anytype) u8 { return inner(@TypeOf(a, b), a, b); }
        \\fn inner(comptime T: type, a: T, b: T) u8 {
        \\    const first: u8 = if (a) |e| @backingInt(e) else |_| 7;
        \\    const second: u8 = if (b) |e| @backingInt(e) else |_| 11;
        \\    return first + second;
        \\}
        \\export fn start() u8 { return pair(@as(Err!E, E.blue), @as(Err!E, error.Oops)); }
    , "start", 34);
}

test "a tuple tag initializes the success payload of a fallible union return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { first, second, bytes: []const u8 };
        \\fn pick(n: u8) !U {
        \\    const table = .{ .{ 3, U.first }, .{ 7, U.second } };
        \\    inline for (table) |entry| {
        \\        if (n == entry[0]) return entry[1];
        \\    }
        \\    return error.Missing;
        \\}
        \\export fn start() u8 {
        \\    const value = pick(7) catch return 1;
        \\    return if (value == .second) 42 else 2;
        \\}
    , "start", 42);
}

test "an imported union tag peers with a returned union in either order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const U = @import("lib.zig").U;
        \\inline fn eq(a: anytype, b: anytype) bool {
        \\    const T = @TypeOf(a, b);
        \\    return @as(T, a) == .a and @as(T, b) == .a;
        \\}
        \\fn val() U { return .a; }
        \\export fn start() u8 { return if (eq(U.a, val()) and eq(val(), U.a)) 42 else 0; }
        },
        .{ .path = "lib.zig", .bytes = "pub const U = union(enum) { a, b: []const u8 };" },
    }, "start", 42);
}

test "inline switch uses the inferred tag of a union nested in a factory result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Response(comptime T: type) type {
        \\    return struct {
        \\        result: union(enum) { ok: T, bad: u8 },
        \\        fn read(r: @This()) u8 {
        \\            switch (r.result) {
        \\                inline else => |value, tag| {
        \\                    if (@tagName(tag).len == 2) return @intCast(value);
        \\                    return 1;
        \\                },
        \\            }
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const r = Response(u16){ .result = .{ .ok = 42 } };
        \\    return r.read();
        \\}
    , "start", 42);
}

test "an imported peer call reads both tagged union enum payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const E = enum(u8) { red = 3, blue = 23 };
        \\const U = union(enum) { color: E, empty };
        \\export fn start() u8 { return @import("lib.zig").pair(U{ .color = .red }, U{ .color = .blue }); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub inline fn pair(a: anytype, b: anytype) u8 { return inner(@TypeOf(a, b), a, b); }
        \\fn inner(comptime T: type, a: T, b: T) u8 {
        \\    switch (a) {
        \\        inline else => |payload, tag| {
        \\            if (comptime tag == .empty) return 0;
        \\            if (@backingInt(payload) != 3) return 1;
        \\            return @backingInt(@field(b, @tagName(tag)));
        \\        },
        \\    }
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 23);
}

test "@Enum consumes reflected names and computed tags in a sibling comptime parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    const lib =
        \\inline fn tags() @Vector(2, u16) { return @as(@Vector(2, u16), .{9, 2}); }
        \\pub fn make(comptime T: type) type {
        \\    const names = @typeInfo(T).@"struct".field_names;
        \\    return @Enum(u8, .exhaustive, names, &tags());
        \\}
    ;
    const prefix =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const E = lib.make(struct { z: bool, a: bool });
        \\        fn get(comptime tag: E, n: u8) u8 { return @backingInt(tag) + n; }
        \\    };
        \\    const A = S.E;
        \\    const B = @Enum(u8, .exhaustive, &.{"z", "a"}, &.{9, 2});
        \\    if (A == B or @backingInt(A.z) != 9) return 1;
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = prefix ++ "return S.get(@as(S.E, @fromBackingInt(2)), 40); }" },
        .{ .path = "lib.zig", .bytes = lib },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = prefix ++ "return S.get(B.a, 40); }";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "@Enum accepts a computed singleton vector with zero-bit lanes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn tags(comptime T: type) @Vector(1, T) {
        \\    comptime {
        \\        var out: [1]T = undefined;
        \\        for (&out, 0..) |*element, i| element.* = @as(T, @intCast(i));
        \\        return @as(@Vector(1, T), out);
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const E = @Enum(u0, .exhaustive, &.{"one"}, &tags(u0));
        \\    return @backingInt(E.one);
        \\}
    , "start", 0);
}

test "reflected enum payloads share a type but retain their own fields through anytype" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn inner(comptime T: type, a: T, b: T) u32 {
        \\    const A = @field(a, "tag_type");
        \\    const B = @field(b, "tag_type");
        \\    return 10 * @bitSizeOf(A) + @bitSizeOf(B);
        \\}
        \\fn pair(a: anytype, b: anytype) u32 { return inner(@TypeOf(a, b), a, b); }
        \\export fn start() u32 {
        \\    return pair(@typeInfo(enum(u4) { a, b }).@"enum", @typeInfo(enum(u2) { c }).@"enum");
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes = "pub const Type = union(enum) { @\"enum\": Enum, pub const Enum = struct { tag_type: type }; };" },
    }, "start", 42);
}

test "reflected enum modes retain the language enum type through anytype" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const std = @import("std");
        \\fn equal(a: anytype, b: anytype) bool {
        \\    if (@TypeOf(a) != @TypeOf(b)) return false;
        \\    return a == b;
        \\}
        \\export fn start() u8 {
        \\    const E = @Enum(u8, .exhaustive, &.{"a"}, &.{2});
        \\    if (!equal(std.builtin.Type.Enum.Mode.exhaustive, @typeInfo(E).@"enum".mode)) return 1;
        \\    if (equal(std.builtin.Type.Enum.Mode.nonexhaustive, @typeInfo(E).@"enum".mode)) return 2;
        \\    return 42;
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes = "pub const Type = union(enum) { pub const Enum = struct { pub const Mode = enum { exhaustive, nonexhaustive }; }; };" },
    }, "start", 42);
}

test "@Enum factory identity depends on the evaluated backing and tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\fn E(comptime T: type, comptime n: u8) type {
        \\    return @Enum(T, .exhaustive, &.{"a", "b"}, &.{1, n});
        \\}
        \\export fn start() u8 {
        \\    const A = E(u8, 5);
        \\    const B = E(u8, 42);
        \\    comptime check(A == E(u8, 5));
        \\    if (A == B or A != E(u8, 5) or A == E(u16, 5)) return 1;
        \\    if (@backingInt(A.b) != 5) return 2;
        \\    return @backingInt(B.b);
        \\}
    , "start", 42);
}

test "@Enum reads only initialized ranges of mutable comptime arrays" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn make(comptime end: usize) type {
        \\    var names: [3][]const u8 = undefined;
        \\    var values: [3]i8 = undefined;
        \\    var n = 1;
        \\    names[n] = "low";
        \\    values[n] = -7;
        \\    n += 1;
        \\    return @Enum(i8, .exhaustive, names[1..n], values[1..end]);
        \\}
        \\export fn start() u8 {
        \\    const E = make(limit);
        \\    return @intFromBool(@backingInt(E.low) == -7);
        \\}
    ;
    try tests.checkSource(&s, source ++ "const limit = 2;", "start", 1);
    try testing.expectError(error.Uninitialized, s.compile(source ++ "const limit = 3;", "start"));
    try testing.expectError(error.IndexOutOfBounds, s.compile(source ++ "const limit = 4;", "start"));
}

test "@Enum preserves site identity and reads only the selected const elements across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const A = @Enum(u8, .exhaustive, &.{"a", "b"}, &.{1, 5});
        \\    const Alias = A;
        \\    const names: [3][]const u8 = .{"a", "b", undefined};
    ;
    const suffix =
        \\    const B = @Enum(u8, .exhaustive, names[0..2], values[1..3]);
        \\    if (Alias != A or A == B) return 0;
        \\    if (@backingInt(A.b) != 5 or @backingInt(B.a) != 1) return 2;
        \\    return @backingInt(B.b);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "const values: [3]u8 = .{undefined, 1, 5};" ++ suffix, "start", 5);
    try testing.expectError(error.DuplicateEnumTag, s.compile(prefix ++ "const values: [3]u8 = .{undefined, 1, 1};" ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ "const values: [3]u8 = .{undefined, 1, 42};" ++ suffix, "start", 42);
}

test "@Enum consumes computed lengths and whole mutable tag arrays" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { a: u8, b: u8, c: u8, d: u8 };
        \\fn Backing(comptime max: comptime_int) type { return if (max == 3) u2 else u8; }
        \\const Tag = blk: {
        \\    var count: usize = 0;
        \\    for (@typeInfo(S).@"struct".field_types) |T| { count += @sizeOf(T); }
        \\    const Int = Backing(count - 1);
        \\    var names: [count][]const u8 = undefined;
        \\    var values: [count]Int = undefined;
        \\    var i: usize = 0;
        \\    for (@typeInfo(S).@"struct".field_names) |name| {
        \\        names[i] = name;
        \\        values[i] = count - 1 - i;
        \\        i += 1;
        \\    }
        \\    break :blk @Enum(Int, .exhaustive, &names, &values);
        \\};
        \\fn read(comptime tag: Tag) u8 { return @intFromEnum(tag); }
        \\export fn start() u8 { return read(.b); }
    , "start", 2);
}

test "@Enum reflects mode, empty namespace and signed tags and admits nonexhaustive holes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const std = @import("std");
        \\export fn start() u8 {
        \\    const E = @Enum(i8, .nonexhaustive, &.{"low", "high"}, &.{-3, 5});
        \\    const info = @typeInfo(E).@"enum";
        \\    if (info.mode != std.builtin.Type.Enum.Mode.nonexhaustive) return 1;
        \\    if (info.decl_names.len != 0 or @backingInt(E.low) != -3) return 2;
        \\    const One = @Enum(u0, .exhaustive, &.{"only"}, &.{0});
        \\    if (@backingInt(One.only) != 0) return 3;
        \\    return @intCast(@backingInt(@as(E, @fromBackingInt(@intCast(42)))));
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "version-selected defaults distinguish false from null and follow imported guards" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Self = @This();
        \\const E = @import("api.zig").Choice;
        \\choice: E = .default,
        \\marker: u8 = 42,
        \\var state: Self = .{};
        \\export fn start() u8 { return if (state.choice == .disabled) 7 else state.marker; }
    ;
    const api =
        \\const b = @import("builtin");
        \\const policy = @import("policy.zig");
        \\const available = b.os.isAtLeast(.linux, .{ .minor = minor, .patch = 0, .major = major }) orelse fallback;
        \\const enabled = available and (b.abi.isAndroid() or policy.allow(.{ .major = 2, .minor = 32, .patch = 0 }));
        \\pub const Choice = if (enabled) enum {
        \\    enabled, disabled,
        \\    pub const default: Choice = .enabled;
        \\} else enum {
        \\    disabled,
        \\    pub const default: Choice = .disabled;
        \\};
    ;
    const policy =
        \\pub inline fn allow(comptime version: @import("std").SemanticVersion) bool {
        \\    return comptime blk: {
        \\        if (!@import("builtin").link_libc) break :blk answer;
        \\        break :blk version.major > 1;
        \\    };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = undefined },
        .{ .path = "policy.zig", .bytes = "const answer = true;" ++ policy },
    };
    // Zig 0.17.1's x86_64-linux range is 5.10.0 through 7.2.0.
    inline for (.{ "5", "6", "8", "6" }, .{ "10", "6", "0", "6" }, .{ "false", "false", "true", "true" }, .{ 42, 7, 7, 42 }) |major, minor, fallback, expected| {
        files[1].bytes = "const major = " ++ major ++ "; const minor = " ++ minor ++ "; const fallback = " ++ fallback ++ ";" ++ api;
        try tests.checkFiles(&s, &files, "start", expected);
    }
    files[2].bytes = "const answer = false;" ++ policy;
    try tests.checkFiles(&s, &files, "start", 7);
    files[2].bytes = "const answer = true;" ++ policy;
    try tests.checkFiles(&s, &files, "start", 42);
    // Change only the target: 6.6 now lies above its maximum.
    s.linux_range.max = .{ .major = 6, .minor = 5, .patch = 99 };
    try tests.checkFiles(&s, &files, "start", 7);
    // At the inclusive maximum the query becomes null, so use the fallback.
    s.linux_range.max = .{ .major = 6, .minor = 6, .patch = 0 };
    try tests.checkFiles(&s, &files, "start", 42);

    // A guard can ignore the version, but the selected argument must still
    // be valid. The incomplete literal on the dead edge is never demanded.
    const select =
        \\const b = @import("builtin");
        \\const policy = @import("policy.zig");
        \\const enabled = policy.allow(if (b.abi.isAndroid()) .{ .major = 34 } else
    ;
    const tail =
        \\);
        \\const api = if (enabled) @import("api.zig") else @compileError("dead");
        \\export fn start() u8 { return api.read(); }
    ;
    files[1].bytes = "pub fn read() u8 { return 42; }";
    files[0].bytes = select ++ ".{ .major = 2, .minor = 27, .patch = 0 }" ++ tail;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = select ++ ".{ .major = 2, .minor = 27 }" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));

    // Read the predicate as a scalar rather than selecting a namespace.
    files[0].bytes =
        \\const b = @import("builtin");
        \\const policy = @import("policy.zig");
        \\const flags = b.os.tag != .linux or
        \\    (!b.abi.isAndroid() and policy.allow(.{ .major = 2, .minor = 32, .patch = 0 }));
        \\export fn start() u8 { return if (flags) 42 else 7; }
    ;
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "const answer = false;" ++ policy;
    try tests.checkFiles(&s, &files, "start", 7);
}

test "file singleton keeps the signed tag of a target-selected enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const os = @import("builtin").os.tag;
        \\const Self = @This();
        \\const Pid = if (os == .linux) enum(i32) { unknown = -7, _ } else @compileError("dead");
        \\const Id = Pid;
        \\const initial: Id = .unknown;
        \\pid: Id = initial,
        \\var state: Self = .{};
        \\export fn start() u8 {
        \\    return if (state.pid == Pid.unknown and @backingInt(state.pid) == -7) 42 else 1;
        \\}
    , "start", 42);
}

test "imported conditional enum type arguments follow guard edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const choice =
        \\pub const Code = if (false) @compileError("unused") else if (small)
        \\    enum(u8) { ok = 17, _ }
        \\else
        \\    enum(u32) { ok = 42, _ };
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn code(comptime E: type) u32 { return @backingInt(E.ok); }
        \\export fn start() u32 { return code(api.Code); }
        },
        .{ .path = "api.zig", .bytes = "const small = false;" ++ choice },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "const small = true;" ++ choice;
    try tests.checkFiles(&s, &files, "start", 17);
}

test "conditional enum fields follow the selected declaration through aliases and edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Self = @This();
        \\const api = @import("api.zig");
        \\const Alias = api.Selected;
        \\x: Alias = .default,
        \\y: Alias,
        \\marker: u8 = 42,
        \\var state: Self = .{ .y = api.Selected.disabled };
        \\export fn start() u8 {
        \\    if (state.y != Alias.disabled) return 1;
        \\    if (state.x == .disabled) return state.marker;
        \\    return @backingInt(state.x);
        \\}
    ;
    const choice =
        \\const choose = if (@import("builtin").link_libc) false else flag;
        \\pub const Selected = E;
        \\const E = if (choose) enum(u8) {
        \\    disabled, enabled = 17,
        \\    pub const default: Selected = .enabled;
        \\} else enum {
        \\    disabled,
        \\    pub const default: E = .disabled;
        \\};
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = undefined },
    };
    inline for (.{ "true", "false", "true" }, .{ 17, 42, 17 }) |flag, expected| {
        files[1].bytes = "const flag = " ++ flag ++ ";" ++ choice;
        try tests.checkFiles(&s, &files, "start", expected);
    }
    files[1].bytes =
        \\pub const Selected = if (true) enum(u8) {
        \\    disabled, enabled = 17,
        \\    pub const default: Other = .enabled;
        \\} else @compileError("dead");
        \\const Other = enum(u8) { disabled, enabled = 17 };
    ;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "file singleton tags follow imported enum defaults, backing and identity across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Self = @This();
        \\const Io = @import("io.zig");
        \\first: Io.Limit,
        \\second: Io.Limit = .high,
        \\var state: Self = .{ .first = Io.Limit.low };
        \\export fn start() usize {
        \\    if (state.first != Io.Limit.low) return 0;
        \\    return @backingInt(state.second);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "io.zig", .bytes = undefined },
    };
    files[1].bytes = "pub const Limit = enum(u8) { low = 2, high = 17, _ };";
    try tests.checkFiles(&s, &files, "start", 17);
    files[1].bytes = "pub const Limit = enum(u8) { low = 3, high = 42, _ };";
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Limit = enum(usize) { low = 3, high = 999, _ };";
    try tests.checkFiles(&s, &files, "start", 999);
    files[1].bytes = "pub const Limit = enum(usize) { low = 3, other = 999, _ };";
    try testing.expectError(error.MissingMember, s.beginFiles(&files, "start"));
}

test "imported record defaults keep the defining enum through a re-export" {
    var s = Session.init(gpa);
    defer s.deinit();
    const limits = "pub const Limit = enum(u16) { low = 5, high = 321 };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("state.zig");
        \\const A = @import("a.zig");
        \\export fn start() usize {
        \\    const r = R{};
        \\    if (r.limit != A.Limit.high) return 0;
        \\    return @backingInt(r.limit);
        \\}
        },
        .{ .path = "state.zig", .bytes = "const Io = @import(\"io.zig\"); limit: Io.Limit = .high," },
        .{ .path = "io.zig", .bytes = "pub const Limit = @import(\"a.zig\").Limit;" },
        .{ .path = "a.zig", .bytes = limits },
        .{ .path = "b.zig", .bytes = limits },
    };
    try tests.checkFiles(&s, &files, "start", 321);
    files[2].bytes = "pub const Limit = @import(\"b.zig\").Limit;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "inferred enums retain declaration identity and backing type across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const B = enum(i16) { same = -3, other = 8 };
        \\fn pick(x: anytype, y: @TypeOf(x)) @TypeOf(x) {
        \\    return choose(@TypeOf(x, y), x, y);
        \\}
        \\fn choose(comptime T: type, x: T, y: T) T {
        \\    if (T == B) return x;
        \\    return y;
        \\}
        \\export fn start() u8 {
        \\    if (@backingInt(pick(B.same, .other)) != -3) return 1;
        \\    return @intCast(@backingInt(pick(A.same, .other)));
        \\}
    ;
    try tests.checkSource(&s, "const A = enum(i16) { same = -3, other = 8 };" ++ source, "start", 8);
    try tests.checkSource(&s, "const A = enum(u8) { same = 3, other = 42 };" ++ source, "start", 42);
    const bad =
        \\const A = enum(u8) { same, other };
        \\const B = enum(u8) { same, other };
        \\fn check(x: anytype, y: @TypeOf(x)) u8 { return @backingInt(y); }
        \\export fn start() u8 { return check(A.same, B.same); }
    ;
    try testing.expectError(error.TypeMismatch, s.compile(bad, "start"));
}

test "inferred enum arguments survive tuple forwarding" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = enum(i16) { low = -12, high = 30 };
        \\fn distance(a: anytype, b: @TypeOf(a)) u8 {
        \\    return @intCast(@backingInt(b) - @backingInt(a));
        \\}
        \\fn forward(args: anytype) u8 { return @call(.auto, distance, args); }
        \\export fn start() u8 { return forward(.{ E.low, E.high }); }
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "enum rules: type parameters retain the nominal enum across reflection and edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Tag(comptime T: type) type {
        \\    return switch (@typeInfo(T)) {
        \\        .@"enum" => |info| info.tag_type,
        \\        else => @compileError("expected enum"),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const One = enum { x };
        \\    if (@TypeOf(One) != type) return 3;
        \\    if (Tag(One) != u0) return 1;
        \\    const Huge = enum(u257) { x };
        \\    if (Tag(Huge) != u257 or @sizeOf(Huge) != @sizeOf(u257)) return 4;
        \\    if (Tag(E) != i33) return 2;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, "const E = enum(i33) { x };" ++ source, "start", 42);
    try tests.checkSource(&s, "const E = enum(u33) { x };" ++ source, "start", 2);
}

test "enum rules: a singleton parameter selects a break before an invalid statement" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn check(e: E) void {
        \\    while (true) {
        \\        if (e == E.x) { break; }
        \\        @compileError("unreachable");
        \\    }
        \\}
        \\export fn start() u8 { check(.x); return 42; }
    ;
    try tests.checkSource(&s, "const E = enum { x };" ++ body, "start", 42);
    try testing.expectError(error.ComptimeError, s.begin("const E = enum(i33) { x = -9 };" ++ body, "start"));
}

test "enum factories reuse the same declaration and captured integer type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn start() u8 { return read(); }
        \\fn read() u8 {
        \\    const S = struct {
        \\        fn make(comptime I: type) type {
        \\            const Tag = @Int(.unsigned, @typeInfo(I).int.bits);
        \\            return enum(Tag) { _ };
        \\        }
        \\        fn other(comptime Tag: type) type { return enum(Tag) { _ }; }
        \\    };
        \\    const A = S.make(u8);
        \\    if (A != S.make(i8)) return 1;
        \\    if (A == S.make(u16)) return 2;
        \\    if (A == S.other(u8)) return 3;
        \\    if (S.other(u8) == S.other(i8)) return 4;
        \\    if (A != S.make(u8)) return 5;
        \\    const a: A = @fromBackingInt(@intCast(34));
        \\    const b: S.make(i8) = a;
        \\    return @backingInt(b) + @bitSizeOf(S.make(Input));
        \\}
    ;
    const original = "const Input = i8;" ++ body;
    const edited = "const Input = i16;" ++ body;
    inline for (.{ original, edited, original }, .{ 42, 50, 42 }, .{ 0, 1, 1 }) |source, expected, reused| {
        try tests.checkSource(&s, source, "start", expected);
        try testing.expectEqual(reused, s.committed.?.reused);
    }
}

test "enum rules: a captured backing type distinguishes instantiations" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn width(comptime T: type) u8 {
        \\    const E = enum(T) { a, b };
        \\    if (@typeInfo(E).@"enum".tag_type != T) return 0;
        \\    return @bitSizeOf(E);
        \\}
        \\export fn start() u8 { return width(i33) + width(u95); }
    , "start", 128);
}

test "enum rules: wide tags compare both words and preserve signedness" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const E = enum(u128) { a = 1, b = 0x80000000000000000000000000000001, c = 0xffffffffffffffffffffffffffffffff };
        \\    var e: E = .a;
        \\    if (e == .b) return 1;
        \\    var n: u128 = undefined;
        \\    n = @backingInt(E.b);
        \\    e = @fromBackingInt(@intCast(n));
        \\    if (@tagName(e)[0] != 'b') return 4;
        \\    e = .c;
        \\    if (@backingInt(e) != 0xffffffffffffffffffffffffffffffff) return 2;
        \\    const S = enum(i95) { a = -19807040628566084398385987584, b };
        \\    if (@backingInt(S.b) != -19807040628566084398385987583) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "generic arguments and results keep wide enum identity and both words" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime T: type, tag: u128) T {
        \\    return @fromBackingInt(tag);
        \\}
        \\fn same(a: anytype, b: anytype) bool {
        \\    return compare(@TypeOf(a, b), a, b);
        \\}
        \\fn compare(comptime T: type, a: T, b: T) bool {
        \\    if (@typeInfo(T) != .@"enum") return false;
        \\    return pairEqual(.{ a, b });
        \\}
        \\fn pairEqual(pair: anytype) bool {
        \\    return pair[0] == pair[1];
        \\}
        \\export fn start() u8 {
        \\    const E = enum(u128) { a, b, _ };
        \\    var x = make(E, 0x80000000000000000000000000000001);
        \\    if (same(x, E.b)) return 1;
        \\    const y = x;
        \\    if (!same(x, y)) return 2;
        \\    x = @fromBackingInt(0x80000000000000000000000000000000);
        \\    return if (same(x, y)) 3 else 42;
        \\}
    , "start", 42);
}

test "enum rules: field indices never escape as 257-bit tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    const high = "0x10000000000000000000000000000000000000000000000000000000000000000";
    const source = "const E = enum(u257) { low = 0, high = " ++ high ++ ", next, _ };";
    try tests.checkSource(&s, source ++
        \\export fn start() u8 {
        \\    var e: E = .low;
        \\    if (e == .high) return 1;
        \\    e = .high;
        \\    if (@tagName(e)[0] != 'h') return 2;
        \\    if (@backingInt(E.high) != 1 << 256) return 3;
        \\    if (@typeInfo(E).@"enum".field_values[2] != (1 << 256) + 1) return 4;
        \\    return 42;
        \\}
    , "start", 42);
    const query = "export fn start() u8 { return @sizeOf(E); }";
    try testing.expectError(error.DuplicateEnumTag, s.begin("const E = enum(u257) { a = " ++ high ++ ", b = 1 << 256 };" ++ query, "start"));
    try testing.expectError(error.OutOfRange, s.begin("const E = enum(i257) { a = " ++ high ++ " };" ++ query, "start"));
}

test "@tagName of a literal or a known tag points to a sentinel array" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(i16) { first = 501, @"two words" = -9 };
        \\export fn start() u8 {
        \\    const a = @tagName(.@"a b");
        \\    const b = @tagName(E.@"two words");
        \\    if (@TypeOf(a) != *const [3:0]u8) return 1;
        \\    if (@TypeOf(b) != *const [9:0]u8) return 2;
        \\    return a[1] + b[3] + a[3] + b[9];
        \\}
    , "start", 64);
}

test "@tagName traps on holes among more sparse fields than the expression depth" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    const alloc = heap.allocator();
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(alloc);
    try source.appendSlice(alloc, "const E = enum(u64) { ");
    for (0..64) |i| try source.print(alloc, "n{d} = {d}, ", .{ i, i * 2 });
    try source.appendSlice(alloc,
        \\top = 18446744073709551615, _ };
        \\export fn probe(x: u64) u8 {
        \\    const e: E = @fromBackingInt(x);
        \\    const name = @tagName(e);
        \\    if (name.len == 0) return 0;
        \\    return name[name.len - 1];
        \\}
        \\export fn start() u8 { return probe(0); }
    );
    const text = try source.toOwnedSliceSentinel(alloc, 0);
    defer alloc.free(text);
    var s = Session.init(alloc);
    defer s.deinit();
    try s.begin(text, "start");
    var stack: [1]ir.Frame = undefined;
    var scratch: [1024]u64 = undefined;
    var cells: [512]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    for (0..128) |x| {
        const result = graph.execute(&.{x}, &stack, &scratch, .{ .blocks = 256 }, &mem);
        if (x % 2 == 0) try testing.expectEqual('0' + x / 2 % 10, try result) else try testing.expectError(error.ReachedUnreachable, result);
    }
    const max = std.math.maxInt(u64);
    try testing.expectEqual('p', try graph.execute(&.{max}, &stack, &scratch, .{ .blocks = 256 }, &mem));
    try testing.expectError(error.ReachedUnreachable, graph.execute(&.{max - 1}, &stack, &scratch, .{ .blocks = 256 }, &mem));
}

test "@tagName selects a terminated slice by signed tag across edits and replay" {
    var s = Session.init(gpa);
    defer s.deinit();
    const original = "const E = enum(i16) { x = 501, bravo = -9, end = 0 };";
    const edited = "const E = enum(i16) { x = 501, charlie = -9, end = 0 };";
    const body =
        \\fn name(tag: i16) [:0]const u8 {
        \\    const e: E = @fromBackingInt(tag);
        \\    return @tagName(e);
        \\}
        \\export fn start() u8 {
        \\    const n = name(-9);
        \\    if (name(501).len != 1 or name(0)[2] != 'd') return 1;
        \\    if (n[n.len] != 0) return 2;
        \\    return n[0] + @as(u8, @intCast(n.len));
        \\}
    ;
    const moved = "const unused = 5;" ++ edited;
    inline for (.{ original, edited, moved, edited, original }, .{ 103, 106, 106, 106, 103 }, .{ 0, 1, 2, 2, 1 }) |source, expected, reused| {
        try tests.checkSource(&s, source ++ body, "start", expected);
        try testing.expectEqual(reused, s.committed.?.reused);
    }
}

test "unnamed enum tags specialize separately through optional comptime parameters" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u8) {
        \\    named = 2, _,
        \\    fn make(n: u8) Kind { return @fromBackingInt(n); }
        \\};
        \\fn read(comptime k: Kind) u8 { return @backingInt(k); }
        \\fn forward(comptime k: ?Kind) u8 {
        \\    const tag = k orelse return 3;
        \\    return read(tag);
        \\}
        \\export fn start() u8 {
        \\    return forward(.make(11)) + forward(.make(26)) + forward(.named) + forward(null);
        \\}
    , "start", 42);
}

test "pointer alignment passes through an optional enum constructor to a comptime parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u8) {
        \\    eight = 0, other,
        \\    fn make(n: usize) Kind { return if (n == 8) .eight else .other; }
        \\    fn maybe(n: ?usize) ?Kind { return if (n) |x| .make(x) else null; }
        \\};
        \\fn read(comptime k: ?Kind) u8 {
        \\    const v = k orelse return 4;
        \\    return 2 + @backingInt(v);
        \\}
        \\fn identity(comptime k: ?Kind) ?Kind { return k; }
        \\fn forward(comptime k: ?Kind) u8 { return read(identity(k)); }
        \\fn check(comptime T: type) u8 {
        \\    const info = @typeInfo(T).pointer;
        \\    return forward(.maybe(info.attrs.@"align"));
        \\}
        \\export fn start() u8 { return check([]u8) * 10 + check([]align(8) u8); }
    , "start", 42);
}

test "optional results preserve imported nested enum identity through a static call" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\fn pick(n: ?u8) ?lib.Box.Kind {
        \\    return if (n) |x| .make(x) else null;
        \\}
        \\export fn start() u8 {
        \\    if (pick(null) != null) return 1;
        \\    const k = pick(0) orelse return 2;
        \\    return @backingInt(k);
        \\}
    ;
    const lib = "pub const Box = struct { pub const Kind = enum(u8) { first = ";
    const rest =
        \\, second,
        \\    pub fn make(n: u8) Box.Kind { return if (n == 0) .first else .second; }
        \\}; };
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib ++ "0" ++ rest },
    };
    try tests.checkFiles(&s, &files, "start", 0);
    files[1].bytes = lib ++ "42" ++ rest;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "by-value records with imported fields preserve sibling enum defaults and tag edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("options.zig");
        \\fn read(o: lib.Options) u8 {
        \\    return if (o.enabled) @backingInt(o.mode) else 0;
        \\}
        \\export fn start() u8 {
        \\    return read(.{}) + read(.{ .mode = .write });
        \\}
    ;
    const options =
        \\const extra = @import("extra.zig");
        \\pub const Options = struct {
        \\    mode: Mode = .read,
        \\    lock: extra.Lock = .none,
        \\    enabled: bool = true,
        \\    pub const Mode = enum(u8) { read = 7, write =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "options.zig", .bytes = options ++ "35 }; };" },
        .{ .path = "extra.zig", .bytes = "pub const Lock = enum { none, shared, exclusive };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = options ++ "19 }; };";
    try tests.checkFiles(&s, &files, "start", 26);
}

test "foreign pointer fields resolve computed sibling tags in the declaring namespace across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api =
        \\const limit = @import("config.zig").limit;
        \\pub const Operation = struct {
        \\    pub const Index = enum(u8) { none = limit + 1, _ };
        \\    pub const Other = enum(u8) { none = limit + 1, _ };
        \\    pub const List = struct { head:
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const List = @import("api.zig").Operation.List;
        \\const Index = @import("api.zig").Operation.Index;
        \\const limit = 99;
        \\const Raw = struct { n: u8 };
        \\fn read(raw: *anyopaque) u8 {
        \\    const list: *List = @ptrCast(@alignCast(raw));
        \\    const index = list.head;
        \\    return if (index == Index.none) 42 else 1;
        \\}
        \\export fn start() u8 { var raw = Raw{ .n = 13 }; return read(&raw); }
        },
        .{ .path = "api.zig", .bytes = api ++ " Index }; };" },
        .{ .path = "config.zig", .bytes = "pub const limit = 12;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "pub const limit = 11;";
    try tests.checkFiles(&s, &files, "start", 1);
    files[1].bytes = api ++ " Other }; };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "nested enum method casts use the lexical enum and check the backing width" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Op = struct {
        \\    const Index = enum(u8) {
        \\        none = 255, _,
        \\        fn from(i: usize) Index {
        \\            const oi: Index = @fromBackingInt(@intCast(i));
        \\            return oi;
        \\        }
        \\    };
        \\};
        \\export fn start() u8 { return @backingInt(Op.Index.from(
    ;
    const tail = ")); }";
    try tests.checkSource(&s, head ++ "42" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "256" ++ tail, "start", error.OutOfRange);
    try tests.checkSource(&s, head ++ "255" ++ tail, "start", 255);
}

test "a selected nested enum resolves the parameter of its own method after an edit" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Lock = @import("lock.zig").Lock;
        \\export fn start() u8 {
        \\    const lock = Lock{ .state = @fromBackingInt(42) };
        \\    return lock.read();
        \\}
        },
        .{ .path = "lock.zig", .bytes =
        \\pub const Lock = struct {
        \\    const State = if (@import("options.zig").enabled) enum(u8) {
        \\        off = 0, _,
        \\        fn number(x: State) u8 { return @backingInt(x); }
        \\    } else enum(u8) {
        \\        off = 0, _,
        \\        fn number(x: State) u8 { return @backingInt(x) - 1; }
        \\    };
        \\    state: State,
        \\    pub fn read(lock: Lock) u8 { return lock.state.number(); }
        \\};
        },
        .{ .path = "options.zig", .bytes = undefined },
    };
    inline for (.{ "true", "false", "true" }, .{ 42, 41, 42 }) |flag, expected| {
        files[2].bytes = "pub const enabled = " ++ flag ++ ";";
        try tests.checkFiles(&s, &files, "start", expected);
    }
}

test "nested enum method signatures follow the declaring namespace across alias edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api =
        \\pub const Group = struct {
        \\    pub const Index = enum(u8) {
        \\        none = 255, _,
        \\        pub fn number(i: Index) u8 { return @backingInt(i); }
        \\        pub fn via(i: Alias) u8 { return @backingInt(i); }
        \\    };
        \\    const Other = enum(u8) { none = 255, _ };
        \\    pub fn number(i: Index) u8 { return @backingInt(i); }
        \\    const Alias =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Index = enum(u8) { none = 255, _ };
        \\const Alias = Index;
        \\const Actual = @import("api.zig").Group.Index;
        \\export fn start() u8 {
        \\    const i: Actual = @fromBackingInt(21);
        \\    if (@import("api.zig").Group.number(i) != 21) return 0;
        \\    return i.number() + i.via();
        \\}
        },
        .{ .path = "api.zig", .bytes = api ++ " Index; };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = api ++ " Other; };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = api ++ " Index; };";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "mutable optional enums preserve nominal identity and present zero" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const A = enum(u8) { zero, answer = 42 };
        \\const B = enum(u8) { answer = 42 };
        \\export fn start() u8 {
        \\    var x: ?A = undefined;
        \\    x = .zero;
        \\    if (x.? != A.zero) return 1;
        \\    x = null;
        \\    if (x != null) return 2;
        \\    x =
    ;
    const end = "; return @backingInt(x.?); }";
    try tests.checkSource(&s, source ++ ".answer" ++ end, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "B.answer" ++ end, "start"));
    try testing.expectError(error.MissingMember, s.begin(source ++ ".missing" ++ end, "start"));
}

test "generic optional enum returns distinguish two-word tags from null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u128) { zero, high = (1 << 80) + 7 };
        \\inline fn tags(comptime T: type, comptime nums: []const comptime_int) []const T {
        \\    comptime {
        \\        var a: [nums.len]T = undefined;
        \\        for (&a, nums) |*e, n| e.* = @fromBackingInt(@intCast(n));
        \\        const final = a;
        \\        return &final;
        \\    }
        \\}
        \\fn lookup(comptime T: type, n: anytype) ?T {
        \\    const items = comptime tags(T, @typeInfo(T).@"enum".field_values);
        \\    for (items) |t| {
        \\        if (@backingInt(t) == n) return t;
        \\    }
        \\    return null;
        \\}
        \\export fn start() u8 {
        \\    if (lookup(E, @as(u128, 7)) != null) return 1;
        \\    if ((lookup(E, @as(u128, 0)) orelse E.high) != .zero) return 2;
        \\    if ((lookup(E, @as(u128, (1 << 80) + 7)) orelse E.zero) != .high) return 3;
        \\    if ((lookup(E, @as(u128, 7)) orelse E.high) != .high) return 4;
        \\    return 42;
        \\}
    , "start", 42);
}

test "wide optional enum returns preserve all tag bits and nominal identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const A = enum(usize) { zero, max = 0xffffffffffffffff, _ };
        \\const B = enum(usize) { zero, max = 0xffffffffffffffff, _ };
        \\fn pick(n: usize) ?A {
        \\    if (n == 1) return .max;
        \\    if (n > 1) return null;
        \\    return @fromBackingInt(n);
        \\}
        \\export fn start() u8 {
        \\    if (forward(2) != null) return 1;
        \\    if (forward(1).? != .max) return 2;
        \\    if (forward(0).? != .zero) return 3;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, source ++ "fn forward(n: usize) ?A { return pick(n); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn forward(n: usize) ?B { return pick(n); }", "start"));
}

test "optional enum returns reject another declaration with the same tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const A = enum(u8) { ok = 42 };
        \\const B = enum(u8) { ok = 42 };
        \\fn pick() ?A { return .ok; }
        \\export fn start() u8 { return @backingInt(forward().?); }
    ;
    try tests.checkSource(&s, source ++ "fn forward() ?A { return pick(); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn forward() ?B { return pick(); }", "start"));
    const fallible =
        \\const A = enum(u8) { ok = 42 };
        \\const B = enum(u8) { ok = 42 };
        \\fn pick() !?A { return .ok; }
        \\export fn start() u8 { const x = forward() catch return 1; return @backingInt(x.?); }
    ;
    try tests.checkSource(&s, fallible ++ "fn forward() !?A { return pick(); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(fallible ++ "fn forward() !?B { return pick(); }", "start"));
}

test "borrowed enum factories read their sibling pointer defaults across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        data: [*]const u32 = &ids,
        \\        fn read() u8 {
        \\            const x: @This() = .{};
        \\            return @intCast(x.data[@backingInt(T.ok)]);
        \\        }
        \\        const ids = [2]u32{ 42,
    ;
    const suffix =
        \\        };
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const A = @Enum(u8, .exhaustive, &.{"ok"}, &.{0});
        \\    const B = @Enum(u8, .exhaustive, &.{"ok"}, &.{1});
        \\    if (Box(A).read() != 42) return 1;
        \\    return Box(B).read();
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "79" ++ suffix, "start", 79);
    try tests.checkSource(&s, prefix ++ "15" ++ suffix, "start", 15);
}

test "a method on a comptime result returns its factory's optional enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        n: u8,
        \\        inline fn make() @This() {
        \\            comptime { return .{ .n = 3 }; }
        \\        }
        \\        fn get(self: @This()) ?T {
        \\            if (self.n == 3) return .ok;
        \\            return null;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const E = @Enum(u8, .exhaustive, &.{"ok"}, &.{
    ;
    const tail = " = Box(E).make().get().?; return @backingInt(x); }";
    try tests.checkSource(&s, head ++ "4}); const x: E" ++ tail, "start", 4);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "4}); const B = @Enum(u8, .exhaustive, &.{\"ok\"}, &.{4}); const x: B" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "9}); const x: E" ++ tail, "start", 9);
}

test "a generic helper compares a factory method result with its declared enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const E = enum { first, second };
        \\const Other = enum { first, second };
        \\fn Box(comptime V: type) type {
        \\    return struct {
        \\        item: V,
        \\        fn get(self: @This()) ?V { return self.item; }
        \\    };
        \\}
        \\fn same(a: anytype, b: anytype) bool {
        \\    const T = @TypeOf(a, b);
        \\    return @as(T, a) == @as(T, b);
        \\}
        \\fn check(box: anytype) bool { return same(E.second, box.get().?); }
        \\export fn start() u8 {
        \\    const box = Box(
    ;
    const tail = " }; return if (check(box)) 42 else 1; }";
    try tests.checkSource(&s, head ++ "E){ .item = .second" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other){ .item = .second" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "E){ .item = .first" ++ tail, "start", 1);
}

test "returned structs borrow enum identities through a forwarding factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn plus(x: u8) u8 { return x + 1; }
        \\fn Box(comptime T: type, comptime f: fn (u8) u8) type {
        \\    return struct {
        \\        fn value() u8 { return f(@backingInt(T.ok)); }
        \\    };
        \\}
        \\fn wrap(comptime T: type) type { return Box(T, plus); }
        \\export fn start() u8 {
        \\    const A = @Enum(u8, .exhaustive, &.{"ok"}, &.{41});
        \\    const B = @Enum(u8, .exhaustive, &.{"ok"}, &.{41});
        \\    if (wrap(A) == wrap(B)) return 1;
        \\    if (wrap(A) != wrap(A)) return 2;
        \\    return wrap(A).value();
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "generic optional enum returns keep the reification site" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn pick(comptime T: type, present: bool) ?T {
        \\    if (present) return .ok;
        \\    return null;
        \\}
        \\export fn start() u8 {
        \\    const A = @Enum(u8, .exhaustive, &.{"ok"}, &.{42});
        \\    const B = @Enum(u8, .exhaustive, &.{"ok"}, &.{42});
        \\    if (pick(A, false) != null) return 1;
        \\    if (pick(B, false) != null) return 2;
        \\    const value:
    ;
    const end = " = pick(A, true).?; return @backingInt(value); }";
    try tests.checkSource(&s, source ++ "A" ++ end, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "B" ++ end, "start"));
}

test "methods on enum fields borrow the returned pointer's slot and access" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = struct {
        \\    id: usize,
        \\    op: Op,
        \\    const Op = enum(u16) {
        \\        clear = 3, set = 17, _,
        \\        fn reset(self: *Op) void {
        \\            if (@intFromPtr(self) != @intFromPtr(&cell) + 8) unreachable;
        \\            self.* = .clear;
        \\        }
        \\    };
        \\    fn get() *Item { return &cell; }
        \\};
        \\var cell: Item = undefined;
        \\export fn start() u16 {
        \\    const p:
    ;
    const tail =
        \\ = .get();
        \\    p.op.reset();
        \\    return @intFromEnum(cell.op);
        \\}
    ;
    try tests.checkSource(&s, head ++ " *Item" ++ tail, "start", 3);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " *const Item" ++ tail, "start"));
    try tests.checkSource(&s, head ++ " *Item" ++ tail, "start", 3);
}

test "nested enum methods borrow the caller's tag at runtime and comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const Mode = enum(u16) {
        \\            cold = 11, hot = 513,
        \\            fn heat(self: *Mode) void { self.* = Mode.hot; }
        \\            fn reset(self: *Mode, T: anytype) bool {
        \\                if (self.* != .hot or T != bool) return false;
        \\                self.* = .cold;
        \\                return true;
        \\            }
        \\            fn hotNow(self: *const @This()) bool { return self.* == .hot; }
        \\        };
        \\        fn run() u8 {
        \\            var m = Mode.cold;
        \\            const snapshot = m;
        \\            m.heat();
        \\            if (!m.hotNow() or snapshot != .cold) return 1;
        \\            if (m.reset(u8) or !m.reset(bool)) return 2;
        \\            if (m != .cold) return 3;
        \\            return 42;
        \\        }
        \\    };
        \\    if (comptime S.run() != 42) return 4;
        \\    return S.run();
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    try tests.checkSource(&s, "const unrelated = 1;" ++ source, "start", 42);
}

test "nested enum borrows require the declared type and writable storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const Mode = enum { cold, hot,
        \\            fn heat(self: *
    ;
    const middle =
        \\Mode) void { self.* = .hot; }
        \\        };
        \\        fn run() u8 {
    ;
    const suffix =
        \\            return 42;
        \\        }
        \\    };
        \\    return S.run();
        \\}
    ;
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ middle ++ "const m = Mode.cold; m.heat();" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "const " ++ middle ++ "var m = Mode.cold; m.heat();" ++ suffix, "start"));
    const other = "const Other = enum { cold, hot }; var m = Other.cold; Mode.heat(&m);";
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ middle ++ other ++ suffix, "start"));
}

test "an enum method reads the record field before replacing it" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\    fn next(m: @This()) @This() {
        \\        return switch (m) { .cold => .hot, .hot => .cold };
        \\    }
        \\};
        \\const State = struct { pad: u32, mode: Mode };
        \\fn edit(p: *State) void { p.mode = p.mode.next(); }
        \\export fn start() u8 {
        \\    var state = State{ .pad = 7, .mode = .cold };
        \\    edit(&state);
        \\    return @backingInt(state.mode);
        \\}
    ;
    try tests.checkSource(&s, "const Mode = enum(u8) { cold, hot = 42," ++ body, "start", 42);
    try tests.checkSource(&s, "const Mode = enum(u8) { cold, hot = 19," ++ body, "start", 19);
}

test "an enum method borrows a field only as writable as its parent" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Mode = enum(u8) { cold, hot = 42, fn heat(m: *@This()) void { m.* = .hot; } };
        \\const State = struct { pad: u32, mode: Mode };
        \\fn edit(p: *
    ;
    const suffix =
        \\State) void { p.mode.heat(); }
        \\export fn start() u8 {
        \\    var state = State{ .pad = 7, .mode = .cold };
        \\    edit(&state);
        \\    return @backingInt(state.mode);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const " ++ suffix, "start"));
}

test "a record field selects its imported enum method before lexical lookup" {
    var s = Session.init(gpa);
    defer s.deinit();
    const mode =
        \\pub const Mode = enum(u16) {
        \\    read = 0o640, write = 0o620, _,
        \\    pub fn bits(self: @This()) u16 { return @backingInt(self)
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Options = struct { mode: @import("mode.zig").Mode };
        \\fn bits(_: u16) u16 { return 0; }
        \\fn read(options: Options) u16 { return options.mode.bits(); }
        \\export fn start() u16 { return read(.{ .mode = .write }); }
        },
        .{ .path = "mode.zig", .bytes = mode ++ "; } };" },
    };
    try tests.checkFiles(&s, &files, "start", 0o620);
    files[1].bytes = mode ++ " + 3; } };";
    try tests.checkFiles(&s, &files, "start", 0o623);
}

test "generic enum method takes an @This() receiver and returns an optional integer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum {
        \\    never, always,
        \\    fn select(self: @This(), val: anytype) ?u21 {
        \\        return switch (self) { .never => null, .always => val };
        \\    }
        \\};
        \\const Options = struct { mode: Mode };
        \\fn use(o: Options, value: u16) u32 {
        \\    if (o.mode.select(value)) |c| return c;
        \\    return 3;
        \\}
        \\export fn start() u32 { return use(.{ .mode = .never }, 9) + use(.{ .mode = .always }, 71); }
    , "start", 74);
}

test "enum method @This() follows the declaring enum across same-width tag edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\    pub fn next(m: @This(), fallback: @This()) @This() {
        \\        return switch (m) {
        \\            .first, .second => .last,
        \\            .last => fallback,
        \\        };
        \\    }
        \\};
    ;
    const original = "pub const Mode = enum(u8) { first, second, last = 42," ++ body;
    const edited = "pub const Mode = enum(u8) { second, first, last = 19," ++ body;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Mode = @import("lib.zig").Mode;
        \\fn use(m: Mode) u8 { return @backingInt(m.next(.second)); }
        \\export fn start() u8 { return use(.first); }
        },
        .{ .path = "lib.zig", .bytes = original },
    };
    inline for (.{ original, edited, "const unused = 5;" ++ edited, original }, .{ 42, 19, 19, 42 }, .{ 0, 0, 1, 0 }) |source, expected, reused| {
        files[1].bytes = source;
        try tests.checkFiles(&s, &files, "start", expected);
        try testing.expectEqual(reused, s.committed.?.reused);
    }
    files[0].bytes =
        \\const Mode = @import("lib.zig").Mode;
        \\const Other = enum(u8) { first, second, last = 42 };
        \\fn use(m: Mode, other: Other) u8 { return @backingInt(m.next(other)); }
        \\export fn start() u8 { return use(.first, .second); }
    ;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "root constant queries the bit size of an imported enum with methods" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Alignment = @import("mem.zig").Alignment;
        \\const remaining = 48 - @bitSizeOf(Alignment);
        \\export fn start() u8 { return remaining; }
    ;
    const mem =
        \\pub const Alignment = enum(Tag) {
        \\    small, _,
        \\    pub fn bits(a: Alignment) Tag { return @backingInt(a); }
        \\};
        \\const Tag =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "mem.zig", .bytes = mem ++ "u6;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = mem ++ "u5;";
    try tests.checkFiles(&s, &files, "start", 43);
}

test "computed enum backing types follow imported aliases through runtime methods" {
    var s = Session.init(gpa);
    defer s.deinit();
    const alias = "pub const Selected = @import(\"kind.zig\").Kind; pub const Bits = ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const K = @import("config.zig").Selected;
        \\fn run(n: u8) u8 {
        \\    const k: K = .make(n);
        \\    if (@TypeOf(k) != @import("kind.zig").Kind) return 0;
        \\    return k.add(2);
        \\}
        \\export fn start() u8 { return run(40); }
        },
        .{ .path = "kind.zig", .bytes =
        \\const config = @import("config.zig");
        \\fn Tag(comptime T: type) type { return T; }
        \\pub const Kind = enum(Tag(config.Bits)) {
        \\    first, _,
        \\    pub fn make(n: u8) Kind { return @fromBackingInt(@intCast(n)); }
        \\    pub fn add(k: Kind, n: u8) u8 { return @backingInt(k) + n; }
        \\};
        },
        .{ .path = "config.zig", .bytes = alias ++ "u6;" },
    };
    const original = files[2].bytes;
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = alias ++ "u5;";
    try tests.checkFiles(&s, &files, "start", error.OutOfRange);
    files[2].bytes =
        \\pub const Bits = u6;
        \\pub const Selected = enum(u6) {
        \\    first, _,
        \\    pub fn make(n: u8) Selected { return @fromBackingInt(@intCast(n)); }
        \\    pub fn add(k: Selected, n: u8) u8 { return @backingInt(k) + n; }
        \\};
    ;
    try tests.checkFiles(&s, &files, "start", 0);
    files[2].bytes = original;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "an explicit comptime call sees the same qualified tag as a runtime call" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const E = enum(u8) { ok = 21, _ };
        \\const Other = enum(u8) { ok = 21, _ };
        \\fn read(e: E) u8 { return @backingInt(e); }
        \\export fn start() u8 { const x = read(E.ok); return x + comptime read(
    ;
    try tests.checkSource(&s, prefix ++ "E.ok); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "Other.ok); }", "start"));
}

test "reflected enum backing types follow the defining namespace across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Outer = struct {
        \\    const Inner = struct {
        \\        const Kind = enum(@Int(.unsigned, bits)) { end = (1 << bits) - 1, _ };
        \\        const bits =
    ;
    const suffix =
        \\    };
        \\};
        \\const Other = enum(u12) { end = 4095, _ };
        \\fn read() @typeInfo(Outer.Inner.Kind).@"enum".tag_type {
        \\    const T = @typeInfo(Outer.Inner.Kind).@"enum".tag_type;
        \\    return @as(T, @bitSizeOf(T));
        \\}
        \\export fn start() u16 {
        \\    if (Outer.Inner.Kind == Other) return 0;
        \\    return read();
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "12;" ++ suffix, "start", 12);
    try tests.checkSource(&s, prefix ++ "13;" ++ suffix, "start", 13);
}

test "nested aliases share computed tags and method scope with the defining enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Alias = Item.Kind;
        \\fn read(x: Alias) u8 { return @backingInt(x); }
        \\export fn start() u8 {
        \\    const v = Item{ .kind = .next };
        \\    const k = Item.Kind.base;
        \\    if (k.number() != Item.Kind.base.number()) return 0;
        \\    return read(v.kind) + k.number() + read(.make(3));
        \\}
        \\pub const Item = struct {
        \\    kind: Kind,
        \\    pub const Kind = Code;
        \\    const Code = enum(u8) {
        \\        base = @import("config.zig").value, next, _,
        \\        pub fn number(comptime self: Alias) u8 { return @backingInt(self); }
        \\        pub fn make(n: u8) Alias { return @fromBackingInt(n); }
        \\    };
        \\};
        },
        .{ .path = "config.zig", .bytes = "pub const value = 19;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const value = 21;";
    try tests.checkFiles(&s, &files, "start", 46);
}

test "a returned record borrows its input and uses its own enum tags across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn parse(input: []const u8) Piece {
        \\    return Piece{ .kind = Piece.Kind.word, .text = input[1..3] };
        \\}
        \\export fn start() u8 {
        \\    const part = parse("abcd");
        \\    if (part.text.len != 2) return 0;
        \\    return part.text[0] + @intFromEnum(part.kind);
        \\}
        \\const Piece = struct { kind: Kind, text: []const u8, pub const Kind = enum {
    ;
    try tests.checkSource(&s, body ++ "blank, word, end }; };", "start", 99);
    try tests.checkSource(&s, body ++ "blank, end, word }; };", "start", 100);
}

test "a nested field alias can change enum owner without changing width" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Outer = enum { first, second };
        \\const Root = Outer;
        \\export fn start() u8 {
        \\    const v = Item{ .kind = .first };
        \\    return @intFromEnum(v.kind);
        \\}
        \\const Item = struct {
        \\    kind: Kind,
        \\    const Inner = enum { second, first };
        \\    const Kind =
    ;
    try tests.checkSource(&s, source ++ " Root; };", "start", 0);
    try tests.checkSource(&s, source ++ " Inner; };", "start", 1);
    try tests.checkSource(&s, source ++ " Root; };", "start", 0);
}

test "direct and bound enum tags select methods inside a type switch with an early return" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Mode = enum {
        \\    add, sub,
        \\    inline fn apply(comptime mode: Mode, x: u8) u8 {
        \\        return switch (mode) { .add => x + 3, .sub => x - 2 };
        \\    }
        \\};
        \\fn adjust(comptime T: type, n: T) u8 {
        \\    const result: u8 = switch (T) {
        \\        u8 => blk: {
        \\            const mode = Mode.sub;
        \\            if (n < 2) return 30;
        \\            break :blk mode.apply(n);
        \\        },
        \\        else => @compileError("unused"),
        \\    };
        \\    return Mode.add.apply(result);
        \\}
        \\export fn start() u8 { return adjust(u8, 11) + adjust(u8, 1); }
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "a switch with a local label returns an enum into a mutable binding" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { off, on, other };
        \\fn choose(x: u8) Mode {
        \\    @branchHint(.cold);
        \\    const max = 7;
        \\    return switch (x) { 0 => .off, max => .on, else => .other };
        \\}
        \\export fn start() u8 {
        \\    var mode = choose(7);
        \\    if (mode != .on) return 1;
        \\    mode = .off;
        \\    if (mode != .off) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "typed enum constants resolve contextual calls and check result identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const E = enum(u8) {
        \\    low = 5, high = 42,
        \\    fn choose(n: usize) E { return if (n > 4) .high else .low; }
        \\};
        \\const Other = enum(u8) { low = 5, high = 42 };
        \\const selected:
    ;
    const tail = "export fn start() u8 { return @backingInt(selected); }";
    try tests.checkSource(&s, head ++ " E = .choose(9);" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " Other = E.choose(9);" ++ tail, "start"));
    try tests.checkSource(&s, head ++ " E = .choose(4);" ++ tail, "start", 5);
}

test "typed enum variables retain declaration identity across edits and stores" {
    var s = Session.init(gpa);
    defer s.deinit();
    const types =
        \\const A = enum(u8) { first = 7, last = 35 };
        \\const B = enum(u8) { first = 7, last = 35 };
        \\const Alias = A;
    ;
    const body =
        \\export fn start() u8 {
        \\    var item: Alias = .first;
        \\    const before = @backingInt(item);
        \\    item = .last;
        \\    return before + @backingInt(item);
        \\}
    ;
    try tests.checkSource(&s, types ++ body, "start", 42);
    try tests.checkSource(&s, "const A = enum(u8) { first = 2, last = 17 }; const Alias = A;" ++ body, "start", 19);
    const start = types ++ "export fn start() u8 { var item: Alias = ";
    const end = "; return @backingInt(item); }";
    try testing.expectError(error.TypeMismatch, s.compile(start ++ "B.first; item = .last" ++ end, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(start ++ "A.first; item = B.last" ++ end, "start"));
    try tests.checkSource(&s, start ++ "undefined; item = A.last" ++ end, "start", 35);
    try tests.checkSource(&s, start ++ "@fromBackingInt(35); item = undefined; item = @fromBackingInt(7)" ++ end, "start", 7);
}

test "integer switch rechecks translated enumerators used only as labels" {
    var s = Session.init(gpa);
    defer s.deinit();
    const caller: Session.Source = .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn code(status: c_int) u8 {
        \\    return switch (status) { api.failed => 1, api.first...api.last => 10, else => 0 };
        \\}
        \\export fn main() u8 { return code(-7) + code(900); }
    };
    const api = "pub const first: c_int = 42; pub const failed: c_int = -7;";
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ api ++ "pub const last: c_int = 900;", 11, 0 },
        .{ api ++ "pub const last: c_int = 899;", 1, 1 },
        .{ api ++ "pub const last: c_int = 899; pub const alias: c_int = 899;", 1, 2 },
    }) |edit| {
        try tests.checkFiles(&s, &.{ caller, .{ .path = "api.zig", .bytes = edit[0] } }, "main", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
    try testing.expectError(error.DuplicateSwitchValue, s.compileFiles(&.{
        caller,
        .{ .path = "api.zig", .bytes =
        \\pub const failed: c_int = 42; pub const first: c_int = 42; pub const last: c_int = 900;
        },
    }, "main"));
}

test "inferred endian members resolve in their defining file across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const target_info = @import(\"builtin\"); pub const Endian = enum { big, little, pub const host = ";
    const query = "target_info.target.cpu.arch.endian(); };";
    const root =
        \\fn read(comptime order: Order) u8 { return if (order == .little) 42 else 7; }
        \\export fn start() u8 { return read(.host); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "const Order = @import(\"std\").lang.Endian;" },
        .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes = prefix ++ query },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ "const Order = enum { big, little, const host = @import(\"builtin\").cpu.arch.endian(); };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[0].bytes = root ++ "const Order = @import(\"std\").lang.Endian;";
    files[2].bytes = prefix ++ "17; };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[2].bytes = prefix ++ "Endian.big; };";
    try tests.checkFiles(&s, &files, "start", 7);
    files[2].bytes = prefix ++ "Other.big; }; const Other = enum { big, little };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[2].bytes = prefix ++ ".big; };";
    try tests.checkFiles(&s, &files, "start", 7);
    files[2].bytes = prefix ++ query;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "target stack growth follows builtin aliases in comparisons and switches" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const direction = platform.target.stackGrowth();
        \\export fn start() u8 {
        \\    if (direction == .up) return 1;
        \\    if (switch (comptime platform.target.stackGrowth()) { .up => true, .down => false }) return 3;
        \\    return switch (direction) { .up => 2, .down => 42 };
        \\}
    ;
    const builtin = "const platform = @import(\"builtin\");";
    try tests.checkSource(&s, builtin ++ body, "start", 42);
    const other = "const platform = struct { const target = struct {}; };";
    try testing.expectError(error.UnknownFunction, s.begin(other ++ body, "start"));
    try tests.checkSource(&s, builtin ++ body, "start", 42);
}

test "target architecture arguments retain std.Target.Cpu.Arch identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const platform = @import("builtin");
        \\const sp = reg(platform.target.cpu.arch);
        \\fn reg(arch: Arch) u16 { return switch (arch) { .x86_64 => 7, else => 31 }; }
        \\export fn start() u16 { return sp; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = body ++ "const Arch = @import(\"std\").Target.Cpu.Arch;" },
        .{ .path = "std:std.zig", .bytes = "pub const Target = @import(\"Target.zig\");" },
        .{ .path = "std:Target.zig", .bytes = "pub const Cpu = struct { pub const Arch = enum { aarch64, x86_64 }; };" },
    };
    try tests.checkFiles(&s, &files, "start", 7);
    files[0].bytes = body ++ "const Arch = enum { aarch64, x86_64 };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "root unwrap of an architecture switch tracks edits to the selected prong" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "pub fn reg(arch: @import(\"std\").Target.Cpu.Arch) ?u16 { return switch (arch) { .x86_64 => ";
    const tail = ", else => null }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const builtin = @import("builtin");
        \\const regs = @import("regs.zig");
        \\const ip = regs.reg(builtin.target.cpu.arch).?;
        \\export fn start() u16 { return ip; }
        },
        .{ .path = "regs.zig", .bytes = head ++ "16" ++ tail },
        .{ .path = "std:std.zig", .bytes = "pub const Target = @import(\"Target.zig\");" },
        .{ .path = "std:Target.zig", .bytes = "pub const Cpu = struct { pub const Arch = enum { aarch64, x86_64 }; };" },
    };
    try tests.checkFiles(&s, &files, "start", 16);
    files[1].bytes = head ++ "0" ++ tail;
    try tests.checkFiles(&s, &files, "start", 0);
    files[1].bytes = head ++ "null" ++ tail;
    try testing.expectError(error.ReachedUnreachable, s.compileFiles(&files, "start"));
}

test "the builtin architecture family retains its nested enum identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn read(f: Family) u8 { return if (f == .x86) 42 else 1; }
        \\export fn start() u8 {
        \\    const family = @import("builtin").target.cpu.arch.family();
        \\    return read(family);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = body ++ "const Family = @import(\"std\").Target.Cpu.Arch.Family;" },
        .{ .path = "std:std.zig", .bytes = "pub const Target = @import(\"Target.zig\");" },
        .{ .path = "std:Target.zig", .bytes = "pub const Cpu = struct { pub const Arch = enum { x86_64, pub const Family = enum { arm, x86 }; }; };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = body ++ "const Family = enum { arm, x86 };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "target byte order arguments retain std.lang.Endian identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const platform = @import("builtin");
        \\const native = platform.cpu.arch.endian();
        \\fn read(order: Order) u8 { return if (order == .little) 42 else 7; }
        \\export fn start() u8 { return read(native); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = body ++ "const Order = @import(\"std\").lang.Endian;" },
        .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes = "pub const Endian = enum { big, little };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = body ++ "const Order = enum { big, little };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    const defaults =
        \\const arch = @import("builtin").cpu.arch;
        \\const native = arch.endian();
        \\const Options = struct { order: Order = native };
        \\fn Machine(comptime options: Options) type {
        \\    return struct {
        \\        n: u8 = 42,
        \\        fn read(self: @This()) u8 { return if (options.order == native) self.n else 7; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const options = Options{};
        \\    const machine = Machine(options){};
        \\    const other = Options{ .order = .big };
        \\    const swapped = Machine(other){};
        \\    if (swapped.read() != 7) return 1;
        \\    return machine.read();
        \\}
    ;
    files[0].bytes = defaults ++ "const Order = @import(\"std\").lang.Endian;";
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = defaults ++ "const Order = enum { big, little };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    const comparison =
        \\const native = @import("builtin").target.cpu.arch.endian();
        \\const Header = struct { order: Order };
        \\fn same(h: *const Header) bool { return h.order == native and native == h.order; }
        \\export fn start() u8 {
        \\    const a: Header = .{ .order = .little };
        \\    const b: Header = .{ .order = .big };
        \\    if (!same(&a) or same(&b)) return 1;
        \\    return 42;
        \\}
    ;
    files[0].bytes = comparison ++ "const Order = @import(\"std\").lang.Endian;";
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = comparison ++ "const Order = enum { big, little };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[0].bytes =
        \\const File = struct { endian: @import("std").lang.Endian };
        \\fn swap(e: *File) bool { return e.endian != @import("builtin").cpu.arch.endian(); }
        \\export fn start() u8 {
        \\    const native = comptime @import("builtin").cpu.arch.endian();
        \\    var a: File = .{ .endian = .little };
        \\    var b: File = .{ .endian = .big };
        \\    if (native != a.endian) return 2;
        \\    if (swap(&a) or !swap(&b)) return 1;
        \\    return 42;
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "integer type queries follow enum aliases and capture comptime integer switch operands" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\fn Width(comptime from: comptime_int, comptime to: comptime_int) type {
        \\    const sign: api.Kind = if (from < 0) .signed else .unsigned;
        \\    return @Int(sign, @as(u16, @intFromBool(sign == .signed)) + switch (if (from < 0) 7 else to) {
        \\        0 => 0,
        \\        1...3 => |n| n + 1,
        \\        else => |n| n,
        \\    });
        \\}
        \\export fn widths() u8 {
        \\    return @as(u8, @bitSizeOf(Width(-1, 4))) * 10 + @bitSizeOf(Width(0, 2)) + @bitSizeOf(Width(0, 0));
        \\}
    ;
    const alias = "pub const Kind = @import(\"std\").lang.Signedness;";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes = "pub const Signedness = enum(u1) { signed, unsigned };" },
        .{ .path = "api.zig", .bytes = alias },
    };
    try tests.checkFiles(&s, &files, "widths", 83);
    files[3].bytes = "pub const Kind = enum(u1) { signed, unsigned };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "widths"));
    files[3].bytes = alias;
    try tests.checkFiles(&s, &files, "widths", 83);
}

test "reflected signedness passes only to its nominal enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn code(sign: Sign) u8 { return if (sign == .signed) 3 else 7; }
        \\export fn start() u8 {
        \\    return 10 * code(@typeInfo(i16).int.signedness) + code(@typeInfo(u16).int.signedness);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const Sign = @import(\"std\").lang.Signedness;\n" ++ body },
        .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes = "pub const Signedness = enum(u1) { signed, unsigned };" },
    };
    try tests.checkFiles(&s, &files, "start", 37);
    files[0].bytes = "const Sign = enum(u1) { signed, unsigned };\n" ++ body;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "type parameter reads a packed type's enum constant" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Format = enum { rgb, rgba };
        \\const Pixel = packed struct(u8) { r: u8, pub const format: Format =
    ;
    const tail =
        \\; };
        \\fn check(comptime T: type) u8 { return switch (T.format) { .rgba => 42, else => 1 }; }
        \\export fn start() u8 { return check(Pixel); }
    ;
    try tests.checkSource(&s, head ++ ".rgba" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ ".rgb" ++ tail, "start", 1);
}

test "methods replay selected sibling enum constants in their declaring scope" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const Config = struct { const Mode = enum(u8) { ";
    const select = " }; const mode: Mode = switch (@import(\"builtin\").target.cpu.arch) { .x86_64 => ";
    const tail =
        \\, else => @compileError("inactive") };
        \\    fn read() u8 { return @backingInt(mode); }
        \\};
        \\export fn start() u8 { return Config.read(); }
    ;
    try tests.checkSource(&s, head ++ "cold, warm, hot" ++ select ++ ".hot" ++ tail, "start", 2);
    try tests.checkSource(&s, head ++ "cold, warm, hot" ++ select ++ ".warm" ++ tail, "start", 1);
    try tests.checkSource(&s, head ++ "warm, hot, cold" ++ select ++ ".warm" ++ tail, "start", 0);
}

test "imported enum constants replay both the selected member and its definition" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const cfg = @import("config.zig");
        \\export fn start() u8 { return @backingInt(cfg.mode); }
    };
    const first = "const Mode = enum(u8) { cold, warm, hot }; ";
    const reordered = "const Mode = enum(u8) { hot, cold, warm }; ";
    const cold = "pub const mode: Mode = .cold;";
    const hot = "pub const mode: Mode = .hot;";
    const selected = "pub const mode: Mode = switch (@import(\"builtin\").cpu.arch) { .x86, .x86_64 => ";
    const inactive = ", else => @compileError(\"inactive\") };";
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ first ++ hot, 2, 0 },
        .{ "const unused = 1; " ++ first ++ hot, 2, 1 },
        .{ first ++ selected ++ ".hot" ++ inactive, 2, 1 },
        .{ first ++ selected ++ ".warm" ++ inactive, 1, 0 },
        .{ reordered ++ hot, 0, 0 },
        .{ reordered ++ cold, 1, 0 },
        .{ reordered ++ cold, 1, 1 },
        .{ "pub const mode: @import(\"a.zig\").Mode = .cold;", 0, 0 },
        .{ "const Mode = @import(\"a.zig\").Mode; " ++ cold, 0, 1 },
        .{ "const Mode = @import(\"b.zig\").Mode; " ++ cold, 0, 0 },
    }) |edit| {
        try tests.checkFiles(&s, &.{
            root,
            .{ .path = "config.zig", .bytes = edit[0] },
            .{ .path = "a.zig", .bytes = "pub " ++ first },
            .{ .path = "b.zig", .bytes = "pub " ++ first },
        }, "start", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
    try testing.expectError(error.MissingMember, s.begin(first ++ selected ++ ".missing" ++ inactive ++
        "export fn start() u8 { return @backingInt(mode); }", "start"));
}

test "private calls resolve aliases in the declaring file and recheck imported enum tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    const linux =
        \\const arch = @import("linux/x86.zig");
        \\const syscalls = @import("linux/syscalls.zig");
        \\pub const fd_t = i32;
        \\pub fn write(fd: fd_t, count: usize) usize {
        \\    return arch.syscall3(.write, @as(u32, @bitCast(fd)), 12, count);
        \\}
    ;
    const arch =
        \\const std = @import("../../std.zig");
        \\const SYS = std.os.linux.SYS;
        \\pub const syscall_arg_t = u64;
        \\pub fn syscall3(number: SYS, a: syscall_arg_t, b: syscall_arg_t, c: syscall_arg_t) u64 {
        \\    return @backingInt(number) + a + b + c;
        \\}
    ;
    const tags = "pub const X64 = enum(usize){ read=0, write=1 }; pub const Other = enum(usize){write=7};";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const fd_t = u8; export fn start() u8 { return @intCast(@import(\"os/linux.zig\").write(9, 20)); }" },
        .{ .path = "std.zig", .bytes = "pub const os = @import(\"os.zig\");" },
        .{ .path = "os.zig", .bytes = "pub const linux = @import(\"os/linux.zig\");" },
        .{ .path = "os/linux.zig", .bytes = linux ++ "\npub const SYS = syscalls.X64;" },
        .{ .path = "os/linux/x86.zig", .bytes = arch },
        .{ .path = "os/linux/syscalls.zig", .bytes = tags },
    };
    const image = try s.compileFiles(&files, "start");
    defer gpa.free(image);
    try tests.checkImage(&files, "start", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    files[5].bytes = "pub const X64 = enum(usize){ write=4 };";
    try tests.checkFiles(&s, &files, "start", 45);
    try testing.expectEqual(1, s.committed.?.reused);
    files[5].bytes = "pub const X64 = enum(usize){ renamed=4 };";
    try testing.expectError(error.MissingMember, s.compileFiles(&files, "start"));
    files[5].bytes = tags;
    files[3].bytes = linux ++ "\npub const SYS = syscalls.Other;";
    try tests.checkFiles(&s, &files, "start", 48);
    files[0].bytes = "const arch = @import(\"os/linux/x86.zig\"); const SYS = @import(\"os/linux/syscalls.zig\").Other; export fn start() u8 { return @intCast(arch.syscall3(SYS.write, 1, 2, 3)); }";
    try tests.checkFiles(&s, &files, "start", 13);
    files[3].bytes = linux ++ "\npub const SYS = syscalls.X64;";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "runtime enum arguments follow the parameter and constant aliases independently" {
    var s = Session.init(gpa);
    defer s.deinit();
    const limit = "pub const Limit = enum(usize) { nothing = 0, unlimited = 18446744073709551615, _ };";
    const alias = "const Limit = @import(\"io.zig\").Limit; ";
    const other = "const Limit = @import(\"other.zig\").Limit; ";
    const read = "pub fn read(limit: Limit) usize { return @backingInt(limit); }";
    const cap = "pub const cap: Limit = .unlimited;";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const reader = @import("reader.zig");
        \\const config = @import("config.zig");
        \\fn count(n: u8) usize { return reader.read(@fromBackingInt(@intCast(n))); }
        \\export fn start() usize { return reader.read(config.cap) -% count(7); }
        },
        .{ .path = "reader.zig", .bytes = alias ++ read },
        .{ .path = "config.zig", .bytes = alias ++ cap },
        .{ .path = "io.zig", .bytes = limit },
        .{ .path = "other.zig", .bytes = limit },
    };
    try tests.checkFiles(&s, &files, "start", std.math.maxInt(usize) - 7);
    files[2].bytes = other ++ cap;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = other ++ read;
    try tests.checkFiles(&s, &files, "start", std.math.maxInt(usize) - 7);
    files[4].bytes = "pub const Limit = enum(usize) { nothing = 0, unlimited = 49, _ };";
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = alias ++ read;
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "private parameters distinguish enums from peers and their backing integers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const A = enum(u8){write=42}; const B = enum(u8){write=42}; fn take(x:A) u8 { return @backingInt(x); } ";
    const body = "export fn start() u8 { return take(A.write); }";
    try tests.checkSource(&s, prefix ++ body, "start", 42);
    inline for (.{ "B.write", "42", "@as(u8, 42)" }) |arg| {
        try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "export fn start() u8 { return take(" ++ arg ++ "); }", "start"));
    }
    const call = "fn take(x:Fd) i32 { return x; } export fn start() u8 { return @intCast(-take(-42)); }";
    try tests.checkSource(&s, "const Fd = i32; " ++ call, "start", 42);
    try tests.checkSource(&s, "const Fd = i32; const unused = 0; " ++ call, "start", 42);
    try testing.expectEqual(2, s.committed.?.reused);
    try testing.expectError(error.ArgumentOutOfRange, s.compile("const Fd = u32; " ++ call, "start"));
    try testing.expectError(error.TypeMismatch, s.compile("const Fd = enum(i32){ fd = -42 }; " ++ call, "start"));
    try tests.checkSource(&s, prefix ++ "inline fn pass(x:A) u8 { return take(x); } export fn start() u8 { return pass(.write); }", "start", 42);
}

test "local namespace rebinds a captured enum and its inferred type after edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn start() u8 {
        \\    const T = Mode;
        \\    const S = struct {
        \\        fn pick(x: u8) u8 {
        \\            const key: T = @fromBackingInt(x);
        \\            const Alias = @TypeOf(key);
        \\            if (Alias != Mode) return 1;
        \\            switch (key) { Alias.a => return 42, .b => return 11 }
        \\        }
        \\    };
        \\    return S.pick(17);
        \\}
    ;
    for ([_][:0]const u8{ "const Mode = enum(u8){a=17,b=2};\n" ++ body, "const Mode = enum(u8){a=2,b=17};\n" ++ body }, [_]u8{ 42, 11 }) |source, expected| {
        try tests.checkSource(&s, source, "start", expected);
    }
}

test "enum switch replays tag permutations, rejects invalid edits and preserves nominal identity" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const first = "const E = enum(u8){ a=17,b=3,c=200 }; ";
    const second = "const E = enum(u8){ a=3,b=17,c=200 }; ";
    const alias = "const Alias = E; ";
    const prefix = "const B = enum(u8){a=17,b=3,c=200}; fn pick(x:u8) u8 { const key: E = @fromBackingInt(x); return switch (key) { ";
    const suffix = " }; } export fn start() u8 { return pick(3); }";
    const valid = prefix ++ ".a => 11, Alias.b, .c => 42" ++ suffix;
    inline for (.{ first, second, first }, .{ 42, 11, 42 }, 0..) |decl, expected, revision| {
        const source = decl ++ alias ++ valid;
        try tests.checkSource(&s, source, "start", expected);
        try testing.expectEqual(@as(usize, @intFromBool(revision != 0)), s.committed.?.reused);
        // Only declarations change. The switch source is byte-identical.
        try testing.expectError(error.TypeMismatch, s.compile(decl ++ "const Alias = B; " ++ valid, "start"));
        try testing.expectError(error.MissingSwitchCase, s.compile("const E = enum(u8){a=17,b=3,c=200,d}; " ++ alias ++ valid, "start"));
        s.gpa.free(try s.compile(source, "start"));
        try testing.expectEqual(2, s.committed.?.reused);
        inline for (.{
            .{ ".a => 11, Alias.a, .c => 42", error.DuplicateSwitchValue },
            .{ ".a => 11, .c => 42", error.MissingSwitchCase },
            .{ ".a => 11, .b, .c => 42, else => 5", error.UnreachableElse },
            .{ ".a => 11, .missing, .c => 42", error.MissingMember },
        }) |bad| try testing.expectError(bad[1], s.compile(decl ++ alias ++ prefix ++ bad[0] ++ suffix, "start"));
    }
}

test "enum switch matches signed tags and prunes unselected constant arms" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(
        \\fn pick(x: i8) u8 {
        \\    const E = enum(i8) { low = -128, mid = 12, high = 127 };
        \\    const key: E = @fromBackingInt(x);
        \\    return switch (key) { .high, .mid => 10, E.low => 20 };
        \\}
        \\export fn start() u8 {
        \\    const E = enum { one, two };
        \\    return switch (E.two) { .one => @compileError("cold"), .two => pick(-128) + pick(127) + pick(12) + 2 };
        \\}
    , "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "signed sub-byte tags already occupy a byte at joins and checked casts" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn pick(x: u8) u8 {
        \\    const E = enum(i3) { low = -4, high = 3 };
        \\    const key = if (x == 0) E.low else E.high;
        \\    const a = switch (key) { .low => @backingInt(key), .high => @as(i8, 3) };
        \\    const b = if (x == 0) @backingInt(key) else @as(i8, 3);
        \\    if (a != -4 or b != -4) return 1;
        \\    return 20;
        \\}
        \\fn cast(x: u8) u8 {
        \\    const E = enum(i3) { low = -4, high = 3 };
        \\    const U = enum(u8) { high = 3, wrapped = 252 };
        \\    const key = if (x == 0) E.low else E.high;
        \\    const v: U = @fromBackingInt(@intCast(@backingInt(key)));
        \\    return switch (v) { .high => 22, .wrapped => 2 };
        \\}
    ;
    inline for (.{ "1", "0" }, 0..) |input, i| {
        const image = try s.compile(body ++ "export fn start() u8 { return pick(0) + cast(" ++ input ++ "); }", "start");
        defer gpa.free(image);
        if (tests.native) try tests.execute(image, if (i == 0) .{ .exited = 42 } else .{ .signal = .ILL });
    }
}

test "local enum edits match native Zig tags and rebuild only the declaring function" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (0..16) |i| {
        const high = 254 - i * 7;
        const low = 5 + i * 3;
        const E = enum(u8) { a = high, b, c = low, d };
        const source = std.fmt.comptimePrint(
            \\fn pick(x: u8) u8 {{
            \\    const E = enum(u8) {{ a = {d}, b, c = {d}, d }};
            \\    const Alias = E;
            \\    const n: Alias = if (x == 0) .b else .d;
            \\    if (.a == n) return 0;
            \\    if (n != @as(E, .b)) return @intFromEnum(n);
            \\    return @backingInt(E.b);
            \\}}
            \\export fn start() u8 {{ return pick(0) -% (pick(1) *% 2); }}
        , .{ high, low });
        try tests.checkSource(&s, source, "start", @backingInt(E.b) -% (@backingInt(E.d) *% 2));
        try testing.expectEqual(@as(usize, @intFromBool(i != 0)), s.committed.?.reused);
    }
}

test "local enum tags retain signedness, inferred width and explicit singleton values" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Signed = enum(i2) { a = -1, b, c };
        \\    const E = enum { a, b, c };
        \\    const One = enum(u2) { a = 2 };
        \\    const Zero = enum { x };
        \\    const n: Signed = Signed.a;
        \\    if (@backingInt(n) != -1) return 1;
        \\    if (@backingInt(Signed.b) != 0) return 5;
        \\    if (@clz(@backingInt(E.a)) != 2) return 3;
        \\    if (@clz(@backingInt(Zero.x)) != 0) return 4;
        \\    return @backingInt(One.a);
        \\}
    , "start", 2);
}

test "generic results keep the selected enum and unnamed backing values across edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix =
        \\const arch = @import("builtin").cpu.arch;
        \\const Code = switch (arch) {
        \\    .arm => @compileError("unused"),
        \\    else => enum(u16) { ok = 0, again =
    ;
    const body =
        \\, _ },
        \\};
        \\fn decode(n: anytype) Code {
        \\    const x: @Int(.signed, @typeInfo(@TypeOf(n)).int.bits) = @bitCast(n);
        \\    return @fromBackingInt(@intCast(if (x > -4096 and x < 0) -x else 0));
        \\}
        \\export fn start() u8 {
        \\    if (decode(@as(i32, -4096)) != .ok) return 1;
        \\    if (decode(@as(i32, -260)) != .again) return 2;
        \\    if (decode(@as(i32, -4)) == Code.again) return 3;
        \\    return @intCast(@backingInt(decode(@as(i32, -42))));
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "260" ++ body, "start", 42);
    try tests.checkSource(&s, prefix ++ "4" ++ body, "start", 2);
    const other = "const Other = enum(u16){ok=0,again=4,_}; export fn bad() u8 { return if (decode(@as(i32,-4)) == Other.again) 1 else 0; }";
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "4" ++ body ++ other, "bad"));
}

test "generic TypeOf keeps enum identity in parameters and results" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const E = enum(u8) { a = 1, b = 42, _ };
        \\fn choose(comptime left: bool, x: E, y: @TypeOf(x)) @TypeOf(x, y) {
        \\    return if (left) x else y;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "export fn start() u8 { return @backingInt(choose(false, .a, .b)); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "export fn start() u8 { return @backingInt(choose(false, .a, 4)); }", "start"));
    const bad = prefix ++ "fn get(comptime T:type, x:E) @TypeOf(x) { _=T; return 4; } export fn start() u8 { return @backingInt(get(u8, .a)); }";
    try testing.expectError(error.TypeMismatch, s.compile(bad, "start"));
}

test "qualified result and member track the same imported enum across redirects" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn decode(n:anytype) lib.E { return @fromBackingInt(n); }
        \\export fn start() u8 { return if (decode(@as(u8, 42)) == lib.E.ok) 1 else 2; }
        },
        .{ .path = "lib.zig", .bytes = "pub const E = @import(\"a.zig\").Code;" },
        .{ .path = "a.zig", .bytes = "pub const Code = enum(u8){ok=42,_};" },
        .{ .path = "b.zig", .bytes = "pub const Code = enum(u8){ok=1,_};" },
    };
    try tests.checkFiles(&s, &files, "start", 1);
    files[1].bytes = "pub const E = @import(\"b.zig\").Code;";
    try tests.checkFiles(&s, &files, "start", 2);
}

test "enum returns coerce literals but reject a different enum at the return expression" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const A = enum(u8){a=42,_}; const B = enum(u8){a=42,_}; ";
    try tests.checkSource(&s, prefix ++ "inline fn get() A { return .a; } export fn start() u8 { return @backingInt(get()); }", "start", 42);
    const bad = prefix ++ "fn convert(n:B) A { return n; } export fn start() u8 { return @backingInt(convert(.a)); }";
    try testing.expectError(error.TypeMismatch, s.compile(bad, "start"));
    const span = s.diagnostic.?.span;
    try testing.expectEqualStrings("n", bad[span.start..span.end]);
}

test "all named members do not cover non-exhaustive enum holes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn start() u8 { const E = enum(u8){a=1,_}; const n:E = @fromBackingInt(42); return switch(n){ .a => 1";
    try tests.checkSource(&s, prefix ++ ", else => @backingInt(n) }; }", "start", 42);
    try testing.expectError(error.MissingSwitchCase, s.compile(prefix ++ " }; }", "start"));
}

test "enum field calls preserve comptime integers above maxInt(i64)" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(usize) {
        \\    high = top(usize), _,
        \\    fn top(comptime T: type) comptime_int { return (1 << @typeInfo(T).int.bits) - 1; }
        \\};
        \\fn read(e: E) usize { return @backingInt(e); }
        \\export fn start() usize { return read(.high); }
    , "start", 18446744073709551615);
}

test "computed enum tags follow edits in their declaring file's imports" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Alias = @import("api.zig").Code;
        \\fn read(c: Alias) u8 { return @backingInt(c); }
        \\export fn start() u8 { return read(.next) + read(.make(7)); }
        },
        .{ .path = "api.zig", .bytes =
        \\const config = @import("config.zig");
        \\pub const Code = enum(u8) {
        \\    zero = 0, base = config.number(2), next, _,
        \\    pub fn make(n: u8) Code { return @fromBackingInt(n); }
        \\};
        },
        .{ .path = "config.zig", .bytes = undefined },
    };
    const prefix = "pub fn number(n: u16) u16 { return n * ";
    files[2].bytes = prefix ++ "17; }";
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = prefix ++ "21; }";
    try tests.checkFiles(&s, &files, "start", 50);
    files[2].bytes = prefix ++ "128; }";
    try testing.expectError(error.OutOfRange, s.compileFiles(&files, "start"));
    files[2].bytes = prefix ++ "0; }";
    try testing.expectError(error.DuplicateEnumTag, s.compileFiles(&files, "start"));
    files[2].bytes = prefix ++ "17; }";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "inferred enum calls use the destination field and run in field order" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\var calls: u8 = 0;
        \\fn tick() u8 { calls += 1; return calls; }
        \\const Other = enum(u8) { zero = 0, _ };
        \\const Mode = enum(u8) {
        \\    zero = 0, _,
        \\    pub fn fromMode(n: u8)
    ;
    const tail =
        \\    { return @fromBackingInt(n * 10 + tick()); }
        \\};
        \\const Result = struct { before: u8, mode: Mode, after: u8 };
        \\fn make() Result {
        \\    return .{ .before = tick(), .mode = .fromMode(tick()), .after = tick() };
        \\}
        \\export fn start() u8 {
        \\    const r = make();
        \\    if (r.before != 1 or r.after != 4) return 0;
        \\    return @backingInt(r.mode);
        \\}
    ;
    try tests.checkSource(&s, head ++ " @This()" ++ tail, "start", 23);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ " Other" ++ tail, "start"));
}

test "contextual enum calls check the result declaration even for identical computed tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.compile(
        \\const A = enum(u8) { a = 1 + 2, _, pub fn make(n: u8) B { return @fromBackingInt(n); } };
        \\const B = enum(u8) { a = 1 + 2, _ };
        \\fn read(value: A) u8 { return @backingInt(value); }
        \\export fn start() u8 { return read(.make(3)); }
    , "start"));
    try testing.expectEqualStrings("incompatible enum types from distinct declarations", s.diagnostic.?.reason.lowering);
}

test "enum identity, invalid tags and unsupported declarations" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{
        .{ "enum(u8){a=255,b}", error.OutOfRange },
        .{ "enum(i2){a=-3}", error.OutOfRange },
        .{ "enum(u8){a,b=0}", error.DuplicateEnumTag },
        .{ "enum(u8){a,a}", error.Lowering },
        .{ "enum{a=1}", error.Lowering },
        .{ "enum(u1){a,b,_}", error.InvalidEnumTag },
        .{ "enum(u8){a=254+2}", error.OutOfRange },
        .{ "enum{b}", error.MissingMember },
    }) |case| try testing.expectError(case[1], s.compile("export fn start() u8 { const E = " ++ case[0] ++ "; return @backingInt(E.a); }", "start"));
    const prefix = "export fn start() u8 { const A = enum{a}; const B = enum{a}; ";
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "return if (A.a == B.a) 1 else 0; }", "start"));
    try testing.expectEqualStrings("incompatible enum types from distinct declarations", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "const n: B = A.a; return @backingInt(n); }", "start"));
    try testing.expectError(error.UnsupportedCondition, s.compile("export fn start() u8 { const E = enum { a, b }; return if (E.a < E.b) 1 else 0; }", "start"));
}

test "enum edits validate explicit tags first and recover through alias cycles" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body = "const Alias = E; export fn start() u8 { return @backingInt(Alias.a); }";
    const good = "const E = enum(u8){a=42}; " ++ body;
    const first = try s.compile(good, "start");
    defer gpa.free(first);
    try testing.expectError(error.Lowering, s.compile("const E = enum(u8){a,@\"\\x61\"=3}; " ++ body, "start"));
    try testing.expectEqualStrings("duplicate enum member name 'a'", s.diagnostic.?.reason.lowering);
    inline for (.{ "a,b=0,c=256", "a=255,b,c=256" }) |fields| {
        const bad = "const E = enum(u8){" ++ fields ++ "}; " ++ body;
        try testing.expectError(error.OutOfRange, s.compile(bad, "start"));
        const span = s.diagnostic.?.span;
        try testing.expectEqualStrings("256", bad[span.start..span.end]);
    }
    const overflow = "const E = enum(u64){a=18446744073709551615,b}; " ++ body;
    try testing.expectError(error.OutOfRange, s.compile(overflow, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("b", overflow[d.span.start..d.span.end]);
    try testing.expectEqualStrings("enum tag value '18446744073709551616' too large for type 'u64'", d.reason.lowering);
    inline for (.{ "const E = E; ", "const E = Alias; " }) |decls| {
        try testing.expectError(error.ExpressionTooDeep, s.compile(decls ++ body, "start"));
        try testing.expect(s.diagnostic.?.reason == .constant_depth);
    }
    const restored = try s.compile(good, "start");
    defer gpa.free(restored);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectEqualSlices(u8, first, restored);
    const edited = "const E = enum(u8){a=17}; " ++ body;
    try tests.checkSource(&s, edited, "start", 17);
}

test "acyclic file enum aliases can exceed the name lookup depth" {
    var s = Session.init(gpa);
    defer s.deinit();
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(gpa);
    for (0..66) |i| try source.print(gpa, "const E{d} = E{d};\n", .{ i, i + 1 });
    try source.appendSlice(gpa, "const E66 = enum(u8){a=42}; export fn start() u8 { return @backingInt(E0.a); }");
    const text = try source.toOwnedSliceSentinel(gpa, 0);
    defer gpa.free(text);
    try tests.checkSource(&s, text, "start", 42);
}

test "enum declaration diagnostics point at the offending field after rollback" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body = "\nexport fn start() u8 { return @backingInt(E.a); }";
    const dup = "const E = enum(u8) { a,\n b = 0 };" ++ body;
    try testing.expectError(error.DuplicateEnumTag, s.compile(dup, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("0", dup[d.span.start..d.span.end]);
    try testing.expectEqualStrings("enum tag value '0' for field 'b' already taken", d.reason.lowering);
    try testing.expectEqual(1, d.notes.len);
    try testing.expectEqualStrings("previous occurrence in field 'a'", d.notes[0].message);
    try testing.expectEqualStrings("a", dup[d.notes[0].span.start..d.notes[0].span.end]);
    try testing.expectError(error.OutOfRange, s.compile("const E = enum(i2) { a = -3 };" ++ body, "start"));
    const range = s.diagnostic.?.reason.out_of_range;
    try testing.expect(range.signed and range.bits == 2 and range.value == -3);
    const missing = "const E = enum { b };" ++ body;
    try testing.expectError(error.MissingMember, s.compile(missing, "start"));
    try testing.expectEqualStrings("a", missing[s.diagnostic.?.span.start..s.diagnostic.?.span.end]);
    try testing.expectEqualStrings("enum 'root.E' has no member named 'a'", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("enum declared here", s.diagnostic.?.notes[0].message);
}

test "union tag diagnostics distinguish the field name from its explicit value" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body = "export fn start() usize { return @sizeOf(U); }";
    const missing = "const E = enum(u8) { a, b = 9 }; const U = union(E) { a: u8 };" ++ body;
    try testing.expectError(error.TypeMismatch, s.begin(missing, "start"));
    try testing.expectEqualStrings("enum field 'b' missing from union", s.diagnostic.?.reason.lowering);
    const note = s.diagnostic.?.notes[0];
    try testing.expectEqualStrings("b", missing[note.span.start..note.span.end]);
    const overflow = "const U = union(enum(c_char)) { a: u8 = 127, b: u8 };" ++ body;
    try testing.expectError(error.OutOfRange, s.begin(overflow, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("b", overflow[d.span.start..d.span.end]);
    try testing.expectEqualStrings("enum tag value '128' too large for type 'c_char'", d.reason.lowering);
}

test "reified union checks the tag declaration before using a payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const tag = "const E = @Enum(u8, .exhaustive, &.{\"a\"}, &.{7});\n";
    const use = "export fn start() u8 { return @intFromBool(@sizeOf(U) != 0); }";
    const extra = tag ++ "const U = @Union(.auto, E, &.{\"b\"}, &.{u8}, &@splat(.{}));" ++ use;
    try testing.expectError(error.TypeMismatch, s.begin(extra, "start"));
    try testing.expectEqualStrings("no field named 'b' in enum 'root.E'", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("enum declared here", s.diagnostic.?.notes[0].message);
    const missing = tag ++ "const U = @Union(.auto, E, &.{}, &.{}, &.{});" ++ use;
    try testing.expectError(error.TypeMismatch, s.begin(missing, "start"));
    const note = s.diagnostic.?.notes[0];
    try testing.expectEqualStrings("&.{\"a\"}", missing[note.span.start..note.span.end]);
    const external = tag ++ "const U = @Union(.@\"extern\", E, &.{\"a\"}, &.{u8}, &@splat(.{}));" ++ use;
    try testing.expectError(error.UnsupportedUnionTag, s.begin(external, "start"));
    try testing.expectEqualStrings("E", external[s.diagnostic.?.span.start..s.diagnostic.?.span.end]);
    try tests.checkSource(&s, tag ++ "const U = @Union(.auto, E, &.{\"a\"}, &.{u8}, &@splat(.{}));" ++ use, "start", 1);
}

test "reified union needs the size of an opaque payload but not its pointee" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const O = opaque {}; const U = @Union(.auto, null, &.{\"x\"}, &.{";
    const suffix = "O}, &@splat(.{})); export fn start() usize { return @sizeOf(U); }";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ suffix, "start"));
    try testing.expectEqualStrings("opaque types have unknown size", s.diagnostic.?.notes[0].message);
    try testing.expectEqualStrings("opaque declared here", s.diagnostic.?.notes[1].message);
    try tests.checkSource(&s, prefix ++ "*" ++ suffix, "start", 8);
}

test "enum backing types distinguish empty exhaustive and open enums" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body = "export fn start() u8 { return @sizeOf(E); }";
    try testing.expectError(error.UnsupportedEnum, s.begin("const E = enum(comptime_int){ a };" ++ body, "start"));
    try testing.expectEqualStrings("expected integer tag type, found 'comptime_int'", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.UnsupportedEnum, s.begin("const E = enum(u8){};" ++ body, "start"));
    try testing.expectEqualStrings("empty exhaustive enums must be backed by 'noreturn'", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.UnsupportedEnum, s.begin("const E = enum(noreturn){ a };" ++ body, "start"));
    try testing.expectEqualStrings("non-empty enums cannot be backed by 'noreturn'", s.diagnostic.?.reason.lowering);
    const empty = "const E = enum(noreturn){};";
    try tests.checkSource(&s, empty ++ "export fn start() u8 { return @intFromBool(@typeInfo(E).@\"enum\".tag_type == noreturn); }", "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin(empty ++ body, "start"));
    try testing.expectEqualStrings("no size available for uninstantiable type 'root.E'", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, "const E = enum(u8){ _ };" ++ body, "start", 1);
}

test "enumFromInt uses tag values rather than field indices" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body = "export fn start() u8 { const x: E = @enumFromInt(1); return @backingInt(x); }";
    try testing.expectError(error.InvalidEnumTag, s.begin("const E = enum(u8){ a = 2, b = 3 };" ++ body, "start"));
    try testing.expectEqualStrings("enum 'root.E' has no tag with value '1'", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, "const E = enum(u8){ a = 1, b = 3 };" ++ body, "start", 1);
    try tests.checkSource(&s, "const E = enum(u8){ a = 2, b = 3, _ };" ++ body, "start", 1);
    const lookup = "export fn start() u8 { const x: E = @enumFromInt(5); return @tagName(x).len; }";
    try testing.expectError(error.InvalidEnumTag, s.begin("const E = enum(u8){ a, _ };" ++ lookup, "start"));
    try testing.expectEqualStrings("no field with value '@fromBackingInt(5)' in enum 'root.E'", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, "const E = enum(u8){ ok = 5, _ };" ++ lookup, "start", 2);
}

test "runtime enumFromInt checks every discarded bit before sparse membership" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (.{
        .{ "enum(u5) { a = 2, b = 17 }", "usize", "2", 42 },
        .{ "enum(u5) { a = 2, b = 17 }", "usize", "3", error.ReachedUnreachable },
        .{ "enum(u5) { a = 2, b = 17 }", "usize", "34", error.OutOfRange },
        .{ "enum(u5) { a = 2, _ }", "i32", "-30", error.OutOfRange },
        .{ "enum(i5) { a = -3, b = 9 }", "i128", "-3", 42 },
        .{ "enum(i5) { a = -3, b = 9 }", "u32", "29", error.OutOfRange },
        .{ "enum(u32) { a = 2, _ }", "u128", "18446744073709551618", error.OutOfRange },
        .{ "enum(u32) { a = 2, _ }", "u257", "(1 << 192) + 2", error.OutOfRange },
        .{ "enum(u95) { a = 2, b = 18446744073709551618 }", "u128", "2", 42 },
        .{ "enum(u95) { a = 2, b = 18446744073709551618 }", "u128", "36893488147419103234", error.ReachedUnreachable },
    }) |case| {
        const source = "const E = " ++ case[0] ++ "; fn check(i: " ++ case[1] ++ ") u8 { const e: E = @enumFromInt(i); return if (e == .a) 42 else 1; } export fn start() u8 { return check(" ++ case[2] ++ "); }";
        try tests.checkSource(&s, source, "start", case[3]);
    }
    const body = "export fn start() u8 { const v: E = @enumFromInt(@as(u257, 1 << 192)); return @backingInt(v); }";
    try testing.expectError(error.OutOfRange, s.begin("const E = enum(u8) { a, _ };" ++ body, "start"));
    try testing.expectError(error.InvalidEnumTag, s.begin("const E = enum(u8) { a };" ++ body, "start"));
}

test "tagName reads builtin platform enum values" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const b = @import("builtin");
        \\export fn start() u8 {
        \\    const backend = @tagName(b.zig_backend);
        \\    if (backend.len != 13 or backend[7] != 'x') return 1;
        \\    return @tagName(b.target.os.tag)[0];
        \\}
    , "start", 108);
}

test "user enum members do not shadow builtin and signedness comparison paths" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum { signed, unsigned, zig_backend };
        \\export fn start() u8 {
        \\    const tag = .signed;
        \\    if (.signed != @typeInfo(i8).int.signedness) return 1;
        \\    if (@typeInfo(u8).int.signedness != .unsigned) return 2;
        \\    if (@import("builtin").zig_backend != .stage2_x86_64) return 3;
        \\    if (E.zig_backend != .zig_backend or tag != E.signed) return 4;
        \\    if (.two != .two or .hi == .ok) return 5;
        \\    return 42;
        \\}
    , "start", 42);
}

test "record layout follows sibling enums and aliases through edits in their declaring files" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api =
        \\pub const Options = struct {
        \\    mode: Mode = .read,
        \\    handle: Handle,
        \\    const Handle = Descriptor;
        \\    const Descriptor = @import("os.zig").Fd;
        \\    const Mode =
    ;
    const root =
        \\const api = @import("api.zig");
        \\fn scale(n: u8) u8 { return n * 10; }
        \\export fn start() u8 { return scale(@sizeOf(api.Options)) + @offsetOf(api.Options, "mode"); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = api ++ "enum { read, write }; };" },
        .{ .path = "os.zig", .bytes = "pub const Fd = i32;" },
    };
    try tests.checkFiles(&s, &files, "start", 84);
    files[2].bytes = "pub const Fd = u8;";
    try tests.checkFiles(&s, &files, "start", 20);
    try testing.expectEqual(1, s.committed.?.reused);
    files[1].bytes = api ++ "enum(u16) { read, write }; };";
    try tests.checkFiles(&s, &files, "start", 40);
    try testing.expectEqual(1, s.committed.?.reused);
    files[1].bytes = api ++ "enum(u8) { read = 1, write = 1 }; };";
    try testing.expectError(error.DuplicateEnumTag, s.compileFiles(&files, "start"));
    files[1].bytes = api ++ "enum { read, write }; };";
    files[2].bytes = "pub const Fd = 7;";
    try testing.expectError(error.ExpectedNamespace, s.compileFiles(&files, "start"));
}

test "record layout includes a sibling scalar alias and a tagged union of records" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const Address = union(enum) { short: u16, long: Long };
        \\const Socket = struct { handle: Handle, address: Address, const Handle = i32; };
        \\export fn start() u8 { return @sizeOf(Socket) + @offsetOf(Socket, "address"); }
    ;
    try tests.checkSource(&s, "const Long = struct { bytes: [16]u8, port: u32 };" ++ body, "start", 32);
    try tests.checkSource(&s, "const Long = struct { bytes: [4]u8, port: u32 };" ++ body, "start", 20);
}

test "record copies preserve a returned union with an opaque record alternative" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const Address = union(enum) { long: Long, short: u16 };
        \\const Socket = struct { handle: Handle, address: Address, const Handle = u32; };
        \\fn address(n: u16) Address { return .{ .short = n }; }
        \\fn make(n: u16) Socket { return .{ .handle = 7, .address = address(n) }; }
        \\export fn start() u32 {
        \\    const item = make(513);
        \\    var copy = item;
        \\    copy.handle = 11;
        \\    return item.handle + copy.address.short + @sizeOf(Socket);
        \\}
    ;
    try tests.checkSource(&s, "const Long = struct { bytes: [16]u8, port: u32 };" ++ body, "start", 548);
    try tests.checkSource(&s, "const Long = struct { bytes: [4]u8, port: u32 };" ++ body, "start", 536);
}

test "a forwarded union materializes its nested record with the imported field's identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const types =
        \\const File = @import("file.zig");
        \\const Op = union(enum) {
        \\    read: Read, stop,
        \\    pub const Read = struct { file: File };
        \\};
        \\const Box = struct { op: Op };
    ;
    const active = "export fn start() u8 { return pass(.{ .op = .{ .read = .{ .file = .{ .handle = 37 } } } }); }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = types ++
            \\fn read(op: Op) u8 {
            \\    switch (op) {
            \\        .read => |o| return o.file.handle,
            \\        .stop => return 2,
            \\    }
            \\}
            \\fn pass(b: Box) u8 { return read(b.op); }
        ++ active },
        .{ .path = "file.zig", .bytes = "handle: u8," },
        .{ .path = "other.zig", .bytes = "handle: u8," },
    };
    try tests.checkFiles(&s, &files, "start", 37);
    files[0].bytes = types ++
        \\fn pass(b: Box) u8 { return b.op.read.file.handle; }
        \\export fn start() u8 { return pass(.{ .op = .stop }); }
    ;
    try tests.checkFiles(&s, &files, "start", error.ReachedUnreachable);
    files[0].bytes = types ++
        \\const Other = @import("other.zig");
        \\fn get(file: Other) u8 { return file.handle; }
        \\fn pass(b: Box) u8 { return get(b.op.read.file); }
    ++ active;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a copied slice keeps its explicit header instead of the default" {
    var s = Session.init(gpa);
    defer s.deinit();
    const types =
        \\const File = @import("file.zig");
        \\const Read = struct { file: File, header: []const u8 = &.{} };
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = types ++
            \\fn read(r: Read) u8 { const copy = r; return copy.file.handle + copy.header[0]; }
            \\export fn start() u8 { return read(.{ .file = .{ .handle = 35 }, .header = "A" }); }
        },
        .{ .path = "file.zig", .bytes = "handle: u8," },
    };
    try tests.checkFiles(&s, &files, "start", 100);
    files[0].bytes = types ++
        \\fn read(r: Read) []const u8 { const copy = r; return copy.header; }
        \\fn leak() []const u8 {
        \\    var local = [_]u8{65};
        \\    _ = &local;
        \\    return read(.{ .file = .{ .handle = 35 }, .header = &local });
        \\}
        \\export fn start() u8 { return leak()[0]; }
    ;
    s.gpa.free(try s.compileFiles(&files, "start"));
}

test "sibling union storage follows imported fields of an inline record payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Dir = @import("dir.zig");
        \\const Options = struct {
        \\    exe: Exe = .detect,
        \\    flag: bool,
        \\    const Exe = union(enum) {
        \\        detect,
        \\        explicit: struct { dir: Dir, path: []const u8 },
        \\    };
        \\};
        \\fn identity(n: u8) u8 { return n; }
        \\export fn start() u8 { return identity(@sizeOf(Options)) + @offsetOf(Options, "flag"); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "dir.zig", .bytes = "handle: i32," },
    };
    try tests.checkFiles(&s, &files, "start", 72);
    files[1].bytes = "handle: [3]u64,";
    try tests.checkFiles(&s, &files, "start", 104);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkFiles(&s, &files, "start", 104);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "pointer fields require the captured union declaration even after alias edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Inner = @import("inner.zig").Inner;
        \\const Message = struct { address: *const Target, n: u8 };
        \\fn read(n: usize) u8 {
        \\    var rows: [2]Inner = undefined;
        \\    rows[0] = .{ .small = 11 };
        \\    rows[1] = .{ .small = 7 };
        \\    var sum: u8 = 0;
        \\    for (rows[0..n]) |*item| {
        \\        const v = item.*;
        \\        const m: Message = .{ .address = item, .n = v.small };
        \\        sum += m.n;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 { return read(2); }
        \\
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "const Target = Inner;" },
        .{ .path = "inner.zig", .bytes = "pub const Inner = union(enum) { small: u8, big: u32 };" },
    };
    try tests.checkFiles(&s, &files, "start", 18);
    files[0].bytes = root ++ "const Target = union(enum) { small: u8, big: u32 };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "imported sibling union layout accepts record aliases and slice variants" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Target = @import("api.zig").Options.Target;
        \\export fn start() u8 { return @sizeOf(Target) + @alignOf(Target); }
    ;
    const api =
        \\const Dir = @import("os.zig").Dir;
        \\pub const Options = struct {
        \\    pub const Target = union(enum) { inherit, dir: Dir, path: []const u8 };
        \\};
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = api },
        .{ .path = "os.zig", .bytes = "pub const Dir = struct { fd: i32 };" },
    };
    try tests.checkFiles(&s, &files, "start", 32);
    files[2].bytes = "pub const Dir = struct { handles: [3]u64 };";
    try tests.checkFiles(&s, &files, "start", 40);
}

test "layout-only enum reads follow alias retargeting and tag width changes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const A = enum { a }; const B = enum(u9) { a }; ";
    const body = "export fn start() u8 { return @sizeOf(T) * 10 + @bitSizeOf(T); }";
    inline for (.{ prefix ++ "const T = A;", prefix ++ "const T = B;", "const B = enum(u16){ a }; const T = B;" }, .{ 0, 29, 36 }) |decls, expected| {
        try tests.checkSource(&s, decls ++ body, "start", expected);
    }
}

test "file enum edits track aliases, nominal identity and every field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn pick() u8 {
        \\    const Local = Alias;
        \\    const n: Local = E.b;
        \\    return if (n == Alias.b) @backingInt(n) else 0;
        \\}
        \\export fn start() u8 { return pick(); }
    ;
    const alias = "const Alias = E; ";
    const first = "const E = enum(u8){ a=7,b,c=30 }; ";
    const second = "const E = enum(u8){ a=9,b,c=30 }; ";
    inline for (.{ first ++ alias, second ++ alias, "const Other = 3; " ++ second ++ alias }, .{ 8, 10, 10 }, 0..) |decls, expected, reused| {
        try tests.checkSource(&s, decls ++ body, "start", expected);
        try testing.expectEqual(reused, s.committed.?.reused);
    }
    try testing.expectError(error.TypeMismatch, s.compile(second ++ "const Alias = enum(u8){ a=9,b,c=30 }; " ++ body, "start"));
    try testing.expectError(error.DuplicateEnumTag, s.compile("const E = enum(u8){ a=9,b,c=10 }; " ++ alias ++ body, "start"));
}

test "inferred enum checks both tag width and membership, aliases retain identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const A = enum { first, mid, last };
        \\const B = enum { first, mid, last };
        \\const Alias = A;
        \\fn pick(x: u8) u8 {
        \\    if (Alias != A or A == B) return 23;
        \\    const a: A = @fromBackingInt(@intCast(x));
        \\    return @backingInt(a) + @as(u8, 40);
        \\}
    ;
    inline for (.{ "2", "3", "6" }, 0..) |input, index| {
        const image = try s.compile(source ++ "export fn start() u8 { return pick(" ++ input ++ "); }", "start");
        defer gpa.free(image);
        if (tests.native) try tests.execute(image, if (index == 0) .{ .exited = 42 } else .{ .signal = .ILL });
    }
}

test "reflected enum tags preserve signed ranks and unnamed values through calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(i20) { a = -5, b, c = 1 << 17, _ };
        \\fn check(n: @typeInfo(E).@"enum".tag_type) u8 {
        \\    const e: E = @fromBackingInt(n);
        \\    if (@TypeOf(@backingInt(e)) != i20) return 1;
        \\    if (@backingInt(e) != -524287) return 2;
        \\    return switch (e) { .a, .b, .c => 3, _ => 42 };
        \\}
        \\export fn start() u8 {
        \\    const info = @typeInfo(E).@"enum";
        \\    if (info.mode != .nonexhaustive or info.field_names.len != 3) return 4;
        \\    if (info.field_values[1] != -4 or @backingInt(E.c) != 131072) return 5;
        \\    return check(-524287);
        \\}
    , "start", 42);
}

test "fromBackingInt validates sparse holes and signed interval endpoints in Debug" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const sparse = "const E = enum(u8) { a = 2, b = 17, c = 255 }; ";
    const fold = "export fn start() u8 { const v: E = @fromBackingInt(3); return @backingInt(v); }";
    try testing.expectError(error.InvalidEnumTag, s.compile(sparse ++ fold, "start"));
    try testing.expectEqualStrings("enum 'root.E' has no tag with value '3'", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("enum declared here", s.diagnostic.?.notes[0].message);
    try tests.checkSource(&s, "const E = enum(u8) { a = 3 }; " ++ fold, "start", 3);
    try testing.expectError(error.InvalidEnumTag, s.compile(sparse ++ fold, "start"));
    inline for (.{
        .{ sparse, "u8", "2", true },
        .{ sparse, "u8", "17", true },
        .{ sparse, "u8", "255", true },
        .{ sparse, "u8", "3", false },
        .{ "const E = enum(u8) { a = 2, b = 3, c = 255 }; ", "u8", "3", true },
        .{ sparse, "u8", "3", false },
        .{ "const E = enum(i8) { a = -2, b, c }; ", "i8", "-2", true },
        .{ "const E = enum(i8) { a = -2, b, c }; ", "i8", "0", true },
        .{ "const E = enum(i8) { a = -2, b, c }; ", "i8", "1", false },
        .{ "const E = enum(i8) { a = -2, b, c }; ", "i8", "-3", false },
        .{ "const E = enum(i20) { a = -524288, b = 17 }; ", "i20", "-524288", true },
        .{ "const E = enum(i20) { a = -524288, b = 17 }; ", "i20", "0", false },
        .{ "const E = enum(u33) { _ }; ", "u33", "8589934591", true },
        .{ "const E = enum(u95) { a = 1, b = 18446744073709551617 }; ", "u95", "18446744073709551617", true },
        .{ "const E = enum(u95) { a = 1, b = 18446744073709551617 }; ", "u95", "36893488147419103233", false },
    }) |case| {
        const source = case[0] ++ "fn check(x: " ++ case[1] ++ ") u8 { const v: E = @fromBackingInt(x); return if (@backingInt(v) == x) 42 else 1; } export fn start() u8 { return check(" ++ case[2] ++ "); }";
        try tests.checkSource(&s, source, "start", if (case[3]) 42 else error.ReachedUnreachable);
    }
}

test "a comptime-selected undefined fallback needs no runtime enum operand" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u32) { item = 39, _ };
        \\inline fn pick(comptime enabled: bool, node: E) u8 {
        \\    const saved = if (enabled) node else undefined;
        \\    if (enabled) return @intCast(@intFromEnum(saved));
        \\    return 3;
        \\}
        \\export fn start() u8 { return pick(false, .item) + pick(true, .item); }
    , "start", 42);
}

test "a selected union arm can leave its anonymous enum result undefined" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = union(enum) { off, on: u8 };
        \\inline fn pick(m: Mode) u8 {
        \\    const e: enum { no, yes } = switch (m) {
        \\        .off => undefined,
        \\        .on => .yes,
        \\    };
        \\    if (m == .on) return if (e == .yes) 39 else 0;
        \\    return 3;
        \\}
        \\export fn start() u8 { return pick(.off) + pick(.{ .on = 1 }); }
    , "start", 42);
}

test "an undefined enum default takes its storage from the tag type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u32) { a = 12, b = 30, _ };
        \\const R = struct { tag: E = undefined };
        \\fn run(e: E) u32 {
        \\    var r: R = undefined;
        \\    r = .{};
        \\    r.tag = e;
        \\    return @intFromEnum(r.tag);
        \\}
        \\export fn start() u8 { return @intCast(run(.a) + run(.b)); }
    , "start", 42);
}

test "an enum method takes a sibling alias for a multiword integer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const I = enum(u8) {
        \\    byte,
        \\    pub const Literal = i130;
        \\    pub fn fits(t: I, value: Literal) bool {
        \\        return t == .byte and value >= 0 and value < 256;
        \\    }
        \\};
        \\export fn start() u8 { return if (I.byte.fits(42)) 42 else 0; }
    , "start", 42);
}

test "an explicitly dereferenced enum pointer supplies a method receiver" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u8) {
        \\    a, b,
        \\    fn number(self: E) u8 { return if (self == .b) 42 else 0; }
        \\};
        \\fn read(ptr: *E) u8 { return ptr.*.number(); }
        \\export fn start() u8 {
        \\    var v: E = .b;
        \\    return read(&v);
        \\}
    , "start", 42);
}

test "reflected default pointer preserves the declared enum tag" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u8) { first, last = 42 };
        \\const A = struct { kind: Kind = .last };
        \\fn get(comptime T: type) u8 {
        \\    const info = @typeInfo(T).@"struct";
        \\    inline for (info.field_types, info.field_attrs) |Field, attr| {
        \\        if (attr.default_value_ptr) |v| {
        \\            const ptr: *align(1) const Field = @ptrCast(v);
        \\            return @backingInt(ptr.*);
        \\        }
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u8 { return get(A); }
    , "start", 42);
}

test "runtime storage of a reflected enum default contains its backing byte" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u8) { first, last = 42 };
        \\const A = struct { x: E = .last };
        \\fn check(p: ?*const anyopaque) u8 {
        \\    return @as(*const u8, @ptrCast(p.?)).*;
        \\}
        \\export fn start() u8 {
        \\    inline for (@typeInfo(A).@"struct".field_attrs) |a| return check(a.default_value_ptr);
        \\    return 0;
        \\}
    , "start", 42);
}

test "a generic cast recovers an enum pointer from erased runtime storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u8) { first, last = 42 };
        \\const A = struct { x: E = .last };
        \\fn check(comptime T: type, p: ?*const anyopaque) u8 {
        \\    if (p == null) return 1;
        \\    return @backingInt(@as(*align(1) const T, @ptrCast(p.?)).*);
        \\}
        \\export fn start() u8 {
        \\    inline for (@typeInfo(A).@"struct".field_attrs) |a| return check(E, a.default_value_ptr);
        \\    return 0;
        \\}
    , "start", 42);
}

test "rows of an enum array pass through slices and pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const F = struct {
        \\    pub const Fp = enum(u8) { none = 255, _ };
        \\    pub const Bucket = [4]Fp;
        \\    fn go(b: []Bucket, i: usize) Fp {
        \\        comptime if (@typeInfo(Bucket).array.len != 4 or @typeInfo(Bucket).array.child != Fp or @typeInfo(Bucket) != .array) unreachable;
        \\        return b[i][@typeInfo(Bucket).array.len - 1];
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var b: [2]F.Bucket = undefined;
        \\    @memset(&b, @splat(.none));
        \\    b[1][3] = @fromBackingInt(42);
        \\    if (F.go(&b, 0) != .none) return 1;
        \\    return @backingInt(F.go(&b, 1));
        \\}
    , "start", 42);
}

test "a function returns an anonymous enum chosen from its argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn parity(n: anytype) enum(u1) { even, odd } { return @fromBackingInt(@intCast(n & 1)); }
        \\fn step(i: i64, h: i64) i64 {
        \\    return switch (parity(i)) { .even => i + h, .odd => i - h };
        \\}
        \\export fn start() u8 {
        \\    const x: u32 = @intCast(step(4, 41));
        \\    if (parity(x) == parity(@as(i64, 4))) return 1;
        \\    if (parity(x) != .odd) return 2;
        \\    return @intCast(step(45, 3));
        \\}
    , "start", 42);
}

test "an enum array splats, defaults and reflects its element" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ast = struct {
        \\    const Index = enum(u32) { root = 0, _,
        \\        fn toOptional(i: Index) OptionalIndex { return @fromBackingInt(@backingInt(i)); }
        \\    };
        \\    const OptionalIndex = enum(u32) { root = 0, none = 0xffff_ffff, _ };
        \\};
        \\const It = union(enum) {
        \\    array: [3]Ast.OptionalIndex,
        \\    one: struct { node: Ast.Index, i: u32 },
        \\    fn initArray(tuple: anytype) It {
        \\        var array: @FieldType(It, "array") = @splat(.none);
        \\        comptime if (tuple.len > array.len) unreachable;
        \\        var i: usize = 0;
        \\        inline for (tuple) |item| {
        \\            if (item == .root) unreachable;
        \\            switch (@TypeOf(item)) {
        \\                Ast.OptionalIndex => {
        \\                    if (item != .none) {
        \\                        array[i] = item;
        \\                        i += 1;
        \\                    }
        \\                },
        \\                Ast.Index => {
        \\                    array[i] = item.toOptional();
        \\                    i += 1;
        \\                },
        \\                else => comptime unreachable,
        \\            }
        \\        }
        \\        return .{ .array = array };
        \\    }
        \\};
        \\fn pick(k: u8, a: Ast.Index, b: Ast.OptionalIndex, c: Ast.OptionalIndex) It {
        \\    switch (k) {
        \\        0 => return .initArray(.{ a, b, c }),
        \\        1 => return .{ .one = .{ .node = a, .i = 4 } },
        \\        else => return .initArray(.{ b, a }),
        \\    }
        \\}
        \\fn at(it: *const It, i: usize) u32 {
        \\    return switch (it.*) { .array => |a| @backingInt(a[i]), .one => |o| o.i };
        \\}
        \\export fn start() u8 {
        \\    const a: Ast.Index = @fromBackingInt(5);
        \\    const c: Ast.OptionalIndex = @fromBackingInt(9);
        \\    const x = pick(0, a, .none, c);
        \\    if (at(&x, 0) != 5 or at(&x, 1) != 9 or at(&x, 2) != 0xffff_ffff) return 1;
        \\    const z = pick(1, a, .none, c);
        \\    if (at(&z, 0) != 4) return 2;
        \\    const y = pick(2, a, c, .none);
        \\    if (at(&y, 0) != 9 or at(&y, 1) != 5) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "an enum element takes a contextual break from a nested block" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(
        \\const T = enum(u8) { void, boolean, f64, ptr };
        \\const V = struct {
        \\    n: u32,
        \\    fn isNum(v: V) bool { return v.n < 10; }
        \\    fn atom(v: V) ?u32 { return if (v.n >= 20 and v.n < 30) v.n - 20 else null; }
        \\    fn isStr(v: V) bool { return v.n == 40; }
        \\};
        \\fn mark(xs: []const V, out: *[4]T) !u32 {
        \\    var types: [4]T = out.*;
        \\    for (xs, 0..) |a, i| {
        \\        types[i] = if (a.isNum())
        \\            .f64
        \\        else if (a.atom()) |id| blk: {
        \\            if (id == 1 or
        \\                id == 2) break :blk .boolean;
        \\            if (id == 3) break :blk .ptr;
        \\            return error.Atom;
        \\        } else if (a.isStr() or a.n == 41)
        \\            .ptr
        \\        else
        \\            return error.Other;
        \\    }
        \\    out.* = types;
        \\    return @intCast(xs.len);
        \\}
        \\export fn start() u8 {
        \\    var t: [4]T = .{ .void, .void, .void, .void };
        \\    var sum: u32 = mark(&.{ .{ .n = 1 }, .{ .n = 21 }, .{ .n = 23 }, .{ .n = 41 } }, &t) catch return 1;
        \\    if (t[0] != .f64 or t[1] != .boolean or t[2] != .ptr or t[3] != .ptr) return 2;
        \\    if (mark(&.{.{ .n = 29 }}, &t)) |_| return 3 else |e| if (e != error.Atom) return 4;
        \\    if (mark(&.{ .{ .n = 1 }, .{ .n = 50 } }, &t)) |_| return 5 else |e| if (e != error.Other) return 6;
        \\    if (t[0] != .f64) return 7;
        \\    sum += 39;
        \\    return @intCast(sum);
        \\}
    , "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 43 });
    try testing.expectError(error.TypeMismatch, s.compile(
        \\const T = enum { a, b };
        \\const U = enum { a, b };
        \\fn copy(out: *[2]T, in: [2]U) void { out.* = in; }
        \\export fn start() u8 { var t: [2]T = undefined; copy(&t, .{ .a, .b }); return @backingInt(t[1]); }
    , "start"));
}

test "a mutable slice parameter names a nested enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = struct { const Index = enum(u32) { _ }; };
        \\fn merge(a: []const T.Index, b: []const T.Index, out: []T.Index) u32 {
        \\    var o: u32 = 0; var i: usize = 0; var j: usize = 0;
        \\    while (i < a.len and j < b.len) {
        \\        const x = a[i]; const y = b[j];
        \\        if (@backingInt(x) < @backingInt(y)) { i += 1; } else if (@backingInt(x) > @backingInt(y)) { j += 1; } else { out[o] = x; o += 1; i += 1; j += 1; }
        \\    }
        \\    return o;
        \\}
        \\export fn start() u8 {
        \\    var out: [4]T.Index = undefined;
        \\    const n = merge(&.{ @fromBackingInt(1), @fromBackingInt(12), @fromBackingInt(20), @fromBackingInt(28) }, &.{ @fromBackingInt(2), @fromBackingInt(12), @fromBackingInt(28), @fromBackingInt(40) }, &out);
        \\    return @intCast(@backingInt(out[0]) + @backingInt(out[1]) + n);
        \\}
    , "start", 42);
}
