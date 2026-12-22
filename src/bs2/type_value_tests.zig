const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const gpa = testing.allocator;

const ir = @import("ir");
const memory = @import("memory");
const Int = @import("types").Int;

const Program = @import("Program.zig");
const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "function results name union fields read from undefined" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn lift(c: api.Canon) ?@TypeOf(@as(api.Canon, undefined).lift) { return switch (c) { .lift => |v| v, else => null }; }
        \\fn flag(c: api.Canon) ?@TypeOf(@as(api.Canon, undefined).flag) { return switch (c) { .flag => |v| v, else => null }; }
        \\fn wide(c: api.Canon) ?@TypeOf(@as(api.Canon, undefined).wide) { return switch (c) { .wide => |v| v, else => null }; }
        \\fn sig(c: api.Canon) ?@TypeOf(@as(api.Canon, undefined).sig) { return switch (c) { .sig => |v| v, else => null }; }
        \\fn plain(c: api.Canon) @TypeOf(@as(api.Canon, undefined).sig) { return switch (c) { .sig => |v| v, else => -1 }; }
        \\export fn start() u8 {
        \\    if (lift(.{ .flag = true }) != null) return 1;
        \\    const v = lift(.{ .lift = .{ .n = 40, .name = "ab" } }) orelse return 2;
        \\    if (flag(.{ .wide = 1 }) != null) return 3;
        \\    if (flag(.{ .flag = false }) orelse return 4) return 5;
        \\    if ((wide(.{ .wide = 1 << 40 }) orelse 0) != 1 << 40) return 6;
        \\    if ((sig(.{ .sig = -300 }) orelse 0) != -300) return 7;
        \\    if (plain(.{ .sig = -300 }) != -300 or plain(.{ .flag = true }) != -1) return 8;
        \\    return @intCast(v.n + v.name.len);
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\pub const Mode = enum(u8) { a, b };
        \\pub const Inner = union(enum) { x: u8, y: void };
        \\pub const Canon = union(enum) { lift: struct { n: u32, name: []const u8 }, mode: Mode, flag: bool, deep: Inner, wide: u64, sig: i16 };
        },
    }, "start", 42);
}

test "returned callbacks check the nominal record and mutability of slice parameters" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const R = struct { a: ?u64, b: ?u64 };
        \\const S = struct { a: ?u64, b: ?u64 };
        \\fn setter(comptime field: []const u8) fn (
    ;
    const tail =
        \\, u32, u32, i64) error{Bad}!u32 {
        \\    return struct {
        \\        fn set(items: []R, i: u32, disc: u32, val: i64) error{Bad}!u32 {
        \\            @field(items[i], field) = if (disc != 0) @bitCast(val) else null;
        \\            return 0;
        \\        }
        \\    }.set;
        \\}
        \\export fn start() u8 {
        \\    var items = [_]R{ .{ .a = 17, .b = null }, .{ .a = null, .b = 1 } };
        \\    _ = setter("b")(&items, 1, 1, 25) catch return 2;
        \\    return @intCast(items[0].a.? + items[1].b.?);
        \\}
    ;
    try tests.checkSource(&s, head ++ "[]R" ++ tail, "start", 42);
    inline for (.{ "[]const R", "[]S" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(head ++ ty ++ tail, "start"));
    }
}

test "an imported union literal resolves narrow payload widths in the declaring file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const mod = @import("code.zig");
        \\fn run(n: u32) u32 {
        \\    const x = mod.Code{ .stopped = @intCast(n) };
        \\    return x.encode() + (mod.Code{ .done = @intCast(n) }).encode();
        \\}
        \\export fn start() u8 { return @intCast(run(1)); }
        },
        .{ .path = "code.zig", .bytes =
        \\pub const Code = union(enum) {
        \\    idle, done: u28, stopped: u28,
        \\    pub fn encode(self: Code) u32 {
        \\        return switch (self) { .idle => 0, .done => |n| @as(u32, n) << 4, .stopped => |n| (@as(u32, n) << 4) | 10 };
        \\    }
        \\};
        },
    }, "start", 42);
}

test "a conditional field name is selected in each factory specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Pick(comptime T: type) type {
        \\    return struct {
        \\        const name: []const u8 = if (@hasField(T, "other")) "other" else "custom";
        \\        pub fn get(v: T) u8 { return @field(v, name); }
        \\    };
        \\}
        \\const A = struct { other: u8, custom: u8 };
        \\const B = struct { custom: u8 };
        \\export fn start() u8 { return Pick(A).get(.{ .other = 40, .custom = 3 }) + Pick(B).get(.{ .custom = 2 }); }
    , "start", 42);
}

test "conditional tag constants use the factory's captured union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Tag(comptime T: type) type { return @typeInfo(T).@"union".tag_type.?; }
        \\fn Parser(comptime T: type) type {
        \\    return struct {
        \\        const special: Tag(T) = if (@hasField(T, "other")) T.other else T.custom;
        \\        pub fn testTag(v: T) u8 {
        \\            const tag: Tag(T) = v;
        \\            return if (tag == special) 40 else 2;
        \\        }
        \\    };
        \\}
        \\const B = union(enum) { custom: []const u8, first };
        \\const A = union(enum) { first, other: []const u8 };
        \\export fn start() u8 { return Parser(A).testTag(.{ .other = "x" }) + Parser(B).testTag(.first); }
    , "start", 42);
}

test "callbacks read and write slices of imported extern unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const v = @import("value.zig");
        \\const Ctx = struct { n: u32 };
        \\const Fn = *const fn (*Ctx, []const v.Val, []v.Val) anyerror!void;
        \\fn run(c: *Ctx, a: []const v.Val, b: []v.Val) anyerror!void {
        \\    b[1].n = a[1].n + c.n;
        \\}
        \\fn apply(cb: Fn) u8 {
        \\    var c: Ctx = .{ .n = 40 };
        \\    var a: [2]v.Val = undefined;
        \\    a[1].n = 2;
        \\    var b: [2]v.Val = undefined;
        \\    b[0].n = 9;
        \\    cb(&c, &a, &b) catch return 1;
        \\    if (b[0].n != 9) return 5;
        \\    return @intCast(b[1].n);
        \\}
        \\export fn start() u8 { return apply(run); }
        },
        .{ .path = "value.zig", .bytes = "pub const Val = extern union { n: u32, wide: u64 };" },
    }, "start", 42);
}

test "nested comptime branches bind constant arrays in the selected block" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Val = union(enum) { n, other: u32 };
        \\fn count(comptime T: type) usize {
        \\    const results = comptime if (T == void) blk: {
        \\        const empty: [0]Val = .{};
        \\        break :blk empty;
        \\    } else switch (@typeInfo(T)) {
        \\        else => blk: {
        \\            const r: [1]Val = .{.n};
        \\            break :blk r;
        \\        },
        \\    };
        \\    return results.len;
        \\}
        \\export fn start() u8 { return @intCast(40 + comptime count(u32) * 2 + count(void)); }
    , "start", 42);
}

test "comptime record results preserve distinct union slices and empty arrays" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn pair(comptime Sig: type) struct { left: []const api.Val, right: []const api.Val } {
        \\    const info = @typeInfo(Sig).@"fn";
        \\    const a: [1]api.Val = .{.b};
        \\    const b = comptime if (info.return_type.? == void) blk: {
        \\        const empty: [0]api.Val = .{};
        \\        break :blk empty;
        \\    } else blk: {
        \\        const one: [1]api.Val = .{.a};
        \\        break :blk one;
        \\    };
        \\    return .{ .left = &a, .right = &b };
        \\}
        \\export fn start() u8 {
        \\    const x = comptime pair(fn () u32);
        \\    const y = comptime pair(fn () void);
        \\    if (x.left[0] != .b or x.right[0] != .a) return 1;
        \\    return @intCast(41 + y.left.len + y.right.len);
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub const Val = union(enum) { a, b, other: u32 };" },
    }, "start", 42);
}

test "a comptime array of imported tagged unions stores payloads and bare tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn count(comptime Sig: type) usize {
        \\    const info = @typeInfo(Sig).@"fn";
        \\    comptime var params: [info.param_types.len]api.Val = undefined;
        \\    params[0] = .{ .other = 2 };
        \\    params[1] = .n;
        \\    return if (params[1] == .n) params[0].other else 1;
        \\}
        \\export fn start() u8 { return @intCast(40 + comptime count(fn (u32, u32) void)); }
        },
        .{ .path = "api.zig", .bytes = "pub const Val = union(enum) { n, other: u32 };" },
    }, "start", 42);
}

test "a const slice parameter preserves imported union record payloads when forwarded" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Box = struct { a: []const api.Val };
        \\fn use(b: Box) u8 { return @intCast(41 + b.a.len); }
        \\fn forward(a: []const api.Val) u8 { return use(.{ .a = a }); }
        \\export fn start() u8 {
        \\    const a: [1]api.Val = .{.n};
        \\    return forward(&a);
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\pub const Val = union(enum) { n, other: Payload };
        \\const Payload = struct { x: u32 };
        },
    }, "start", 42);
}

test "a generic result record contains a const slice of an imported union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn pair(comptime T: type, a: []const api.Val) struct { params: []const api.Val, count: T } {
        \\    return .{ .params = a, .count = 42 };
        \\}
        \\export fn start() u8 {
        \\    const v = pair(u8, &.{});
        \\    return v.count + @as(u8, @intCast(v.params.len));
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub const Val = union(enum) { n, other: u32 };" },
    }, "start", 42);
}

test "reflection distinguishes an empty string list default from no default" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const C = struct { names: []const []const u8 = &.{} };
        \\export fn start() u8 {
        \\    const info = @typeInfo(C).@"struct";
        \\    if (info.field_attrs[0].defaultValue(info.field_types[0])) |names| {
        \\        if (names.len == 0) return 42;
        \\    }
        \\    return 1;
        \\}
    , "start", 42);
}

test "copy a record containing an extern union slice out of a slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = extern union { n: u32, word: usize };
        \\const Val = union(enum) { empty, n: u32 };
        \\const Table = struct { refs: []Value, val: Val, max: ?u64 = null };
        \\const Runtime = struct { tables: []Table };
        \\fn read(t: Table) u8 { return @intCast(t.refs.len + 40); }
        \\fn get(rt: *Runtime, i: usize) u8 { return read(rt.tables[i]); }
        \\export fn start() u8 {
        \\    var refs: [2]Value = undefined;
        \\    var arr = [_]Table{.{ .refs = &refs, .val = .empty }};
        \\    var rt: Runtime = .{ .tables = &arr };
        \\    return get(&rt, 0);
        \\}
    , "start", 42);
}

test "an array of named extern unions has no safety tag between elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Value = @import("value.zig").Value;
        \\const Runtime = struct { buf: [3]Value, n: u32 };
        \\fn get(rt: *Runtime) u8 { return @intCast(rt.n); }
        \\export fn start() u8 {
        \\    var rt: Runtime = undefined;
        \\    rt.n = 42;
        \\    if (@intFromPtr(&rt.n) - @intFromPtr(&rt) != 48) return 1;
        \\    return get(&rt);
        \\}
        },
        .{ .path = "value.zig", .bytes =
        \\pub const Value = extern union { n: u32, word: u128, bytes: [16]u8 };
        },
    }, "start", 42);
}

test "loop assignment carries a nested union field and preserves the zero-trip tag" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Val = union(enum) { zero, num: u32 };
        \\const Export = union(enum) { other, global: struct { val: Val, mutable: bool } };
        \\fn run(items: []const Export) u8 {
        \\    var result: Val = .zero;
        \\    for (items) |et| {
        \\        result = et.global.val;
        \\    }
        \\    return switch (result) { .zero => 2, .num => |n| @intCast(n) };
        \\}
        \\export fn start() u8 {
        \\    const items = [_]Export{
        \\        .{ .global = .{ .val = .{ .num = 3 }, .mutable = false } },
        \\        .{ .global = .{ .val = .{ .num = 42 }, .mutable = false } },
        \\    };
        \\    if (run(items[0..0]) != 2) return 1;
        \\    return run(&items);
        \\}
    , "start", 42);
}

test "a sibling alias forwards a captured union to another generic" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Data = union(enum) { a: u8, b };
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        request: Request,
        \\        const Request = struct { params: Params, const Params = T; };
        \\        fn size() u8 { return count(Request.Params); }
        \\    };
        \\}
        \\fn count(comptime U: type) u8 { return @typeInfo(U).@"union".field_names.len + 40; }
        \\const M = Message(Data);
        \\export fn start() u8 { return M.size(); }
    , "start", 42);
}

test "a conditional comptime record default reads omitted boolean fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Config = struct { enabled: bool = false, other: bool = true };
        \\const Root = struct {};
        \\const S = struct {
        \\    comptime config: Config = if (@hasDecl(Root, "config")) Root.config else .{},
        \\    n: *const u8,
        \\};
        \\fn read(s: *const S) u8 { return if (!s.config.enabled and s.config.other) s.n.* else 1; }
        \\export fn start() u8 {
        \\    const n: u8 = 40;
        \\    var s: S = .{ .n = &n };
        \\    return read(&s) + 2;
        \\}
    , "start", 42);
}

test "nested extern union reads a nullable opaque pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Val = extern struct { of: extern union { num: u64, ptr: ?*anyopaque } };
        \\fn check(v: Val) u8 { return if (v.of.ptr == null) 42 else 0; }
        \\export fn start() u8 {
        \\    if (check(.{ .of = .{ .num = 1 } }) != 0) return 1;
        \\    return check(.{ .of = .{ .ptr = null } });
        \\}
    , "start", 42);
}

test "a factory layout loop reads a sibling type info payload per specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Layout(comptime T: type) type {
        \\    return struct {
        \\        const info = @typeInfo(T).@"struct";
        \\        const native = layout: {
        \\            var offset: usize = 0;
        \\            for (info.field_names, info.field_types) |name, Field| {
        \\                if (@offsetOf(T, name) != offset) break :layout false;
        \\                offset += @sizeOf(Field);
        \\            }
        \\            break :layout offset == @sizeOf(T);
        \\        };
        \\        pub fn check() bool { return native; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (!Layout(extern struct { x: u16, y: u16 }).check()) return 1;
        \\    if (Layout(extern struct { x: u8, y: u32 }).check()) return 2;
        \\    if (Layout(extern struct { x: u32, y: u8 }).check()) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "type queries on optional enum slices preserve the element declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum { one, two };
        \\const Other = enum { one, two };
        \\const R = struct { items: ?[]const E = null };
        \\fn reflect(v: anytype) u8 {
        \\    const T = @TypeOf(v);
        \\    const Child = @typeInfo(@typeInfo(T).optional.child).pointer.child;
        \\    if (Child == Other) return 1;
        \\    return if (Child == E) 42 else 2;
        \\}
        \\fn read(v: R) u8 { return reflect(v.items); }
        \\export fn start() u8 { return read(.{}); }
    , "start", 42);
}

test "indexed type members follow a projected factory method" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Parser(comptime T: type) type {
        \\    return struct {
        \\        pub fn write(v: T, stream: anytype) @TypeOf(stream.*).Error!void { try stream.write(v); }
        \\    };
        \\}
        \\const R = union(enum) { n: u8, no, pub const write = Parser(@This()).write; };
        \\fn check(comptime T: type, comptime name: []const u8) bool {
        \\    return @typeInfo(@TypeOf(@field(T, name))) == .@"fn";
        \\}
        \\export fn start() u8 { return if (check(R, "write")) 42 else 1; }
    , "start", 42);
}

test "a comptime predicate chooses the write to each borrowed tuple row" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(i: usize) bool { return i == 0; }
        \\export fn start() u8 {
        \\    return comptime blk: {
        \\        var rows: [2]struct { u8, u8 } = undefined;
        \\        for (&rows, 0..) |*row, i| {
        \\            if (choose(i)) { row.* = .{ 12, 1 }; } else { row.* = .{ 2, 30 }; }
        \\        }
        \\        break :blk rows[0][0] + rows[1][1];
        \\    };
        \\}
    , "start", 42);
}

test "reflected slice elements resolve in the enclosing namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Scope = struct {
        \\    pub const Row = struct { items: []const Item };
        \\    pub const Item = union(enum) { x: u8, y };
        \\};
        \\fn inspect(comptime T: type) u8 {
        \\    inline for (@typeInfo(T).@"struct".field_types) |F| {
        \\        return if (@typeInfo(F).pointer.child == Scope.Item) 42 else 2;
        \\    }
        \\    return 1;
        \\}
        \\export fn start() u8 { return inspect(Scope.Row); }
    , "start", 42);
}

test "optional inline union methods use distinct field namespaces" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct {
        \\    a: ?union(enum) { yes, no, pub fn score() u8 { return 11; } } = null,
        \\    b: ?union(enum) { yes, no, pub fn score() u8 { return 31; } } = null,
        \\};
        \\fn read(comptime T: type) u8 {
        \\    var sum: u8 = 0;
        \\    inline for (@typeInfo(T).@"struct".field_types) |F| {
        \\        const U = @typeInfo(F).optional.child;
        \\        if (@typeInfo(@TypeOf(@field(U, "score"))) == .@"fn") sum += U.score();
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 { return read(R); }
    , "start", 42);
}

test "reflection resolves a qualified union payload in its declaring namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Scope = struct { pub const Nested = struct { pub const Item = struct { x: u8 }; }; };
        \\const Row = union(enum) { x: Scope.Nested.Item, none };
        \\fn inspect(comptime T: type) u8 {
        \\    inline for (@typeInfo(T).@"union".field_types) |F| {
        \\        return if (F == Scope.Nested.Item) 42 else 2;
        \\    }
        \\    return 1;
        \\}
        \\export fn start() u8 { return inspect(Row); }
    , "start", 42);
}

test "a reflected slice of a sibling union keeps its byte view layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Data = struct {
        \\    values: []const Format,
        \\    const Format = union(enum) { relative, unknown_value: []const u8 };
        \\};
        \\fn make(comptime T: type) error{Bad}!T { return &.{}; }
        \\fn read(comptime T: type) !u8 {
        \\    var v: T = undefined;
        \\    inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |name, F| {
        \\        @field(v, name) = try make(F);
        \\    }
        \\    return if (v.values.len == 0) 42 else 1;
        \\}
        \\export fn start() u8 { return read(Data) catch 2; }
    , "start", 42);
}

test "a sibling byte slice selects a union field per specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = union(enum) { off, custom: []const u8 };
        \\const B = union(enum) { off, unknown: []const u8 };
        \\fn Impl(comptime T: type) type { return struct {
        \\    const name: []const u8 = if (@hasField(T, "custom")) "custom" else "unknown";
        \\    fn make(a: []const u8) T { return @unionInit(T, name, a); }
        \\}; }
        \\export fn start() u8 { return Impl(A).make("a").custom[0] - Impl(B).make("7").unknown[0]; }
    , "start", 42);
}

test "an inferred union value stores through a slice element" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { off, on, unknown: []const u8 };
        \\fn set(a: []U, value: anytype) void { a[1] = value; }
        \\export fn start() u8 {
        \\    return comptime blk: {
        \\        const V = U;
        \\        const KV = struct { []const u8, V };
        \\        var rows: [1]KV = undefined;
        \\        rows[0] = .{ "on", .on };
        \\        var a: [2]U = undefined;
        \\        set(&a, rows[0][1]);
        \\        break :blk if (a[1] == .on) 42 else 1;
        \\    };
        \\}
    , "start", 42);
}

test "a nested comptime call captures immutable tuple rows with union tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return struct {
        \\    val: u8,
        \\    fn read(rows: anytype) u8 { return if (rows[0][1] == .on and rows[1][1] == .off) 42 else 1; }
        \\    inline fn init(comptime rows: anytype) @This() {
        \\        comptime { return .{ .val = read(rows) }; }
        \\    }
        \\    fn get(self: @This()) u8 { _ = T; return self.val; }
        \\}; }
        \\fn Impl(comptime T: type) type { return struct {
        \\    const rows = blk: {
        \\        const KV = struct { []const u8, T };
        \\        var a: [2]KV = undefined;
        \\        a[0] = .{ "on", .on }; a[1] = .{ "off", .off };
        \\        break :blk a;
        \\    };
        \\    const box: Box(T) = .init(rows);
        \\    fn get() u8 { return box.get(); }
        \\}; }
        \\const U = union(enum) { off, on, unknown: []const u8 };
        \\export fn start() u8 { return Impl(U).get(); }
    , "start", 42);
}

test "comptime tuple array entries keep distinct union snapshots" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { off, on, unknown: []const u8 };
        \\export fn start() u8 {
        \\    return comptime blk: {
        \\        const V = U;
        \\        const KV = struct { []const u8, V };
        \\        var rows: [2]KV = undefined;
        \\        rows[0] = .{ "off", .off };
        \\        rows[1] = .{ "on", .on };
        \\        break :blk if (rows[1][1] == .on and rows[0][1] == .off) 42 else 1;
        \\    };
        \\}
    , "start", 42);
}

test "field on a captured union type returns its tag" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { off, on, unknown: []const u8 };
        \\fn Impl(comptime T: type) type { return struct {
        \\    fn get() u8 {
        \\        const names = @typeInfo(T).@"union".field_names;
        \\        inline for (names) |name| {
        \\            if (@field(T, name) == .on) return 42;
        \\        }
        \\        return 2;
        \\    }
        \\}; }
        \\export fn start() u8 { return Impl(U).get(); }
    , "start", 42);
}

test "tuple literals coerce tags to the captured union field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { off, on, unknown: []const u8 };
        \\fn Impl(comptime T: type) type { return struct {
        \\    fn get() u8 {
        \\        const KV = struct { []const u8, T };
        \\        const kv: KV = .{ "on", .on };
        \\        const other: KV = .{ "off", T.off };
        \\        return if (kv[1] == .on and other[1] == .off) 42 else 2;
        \\    }
        \\}; }
        \\export fn start() u8 { return Impl(U).get(); }
    , "start", 42);
}

test "a sibling block builds an array argument in the captured specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return struct {
        \\    val: T,
        \\    fn init(comptime a: anytype) @This() { return .{ .val = a[0] + a[1] }; }
        \\    fn get(self: @This()) T { return self.val; }
        \\}; }
        \\fn Impl(comptime T: type) type { return struct {
        \\    const values = blk: { var a: [2]T = undefined; a[0] = 12; a[1] = 30; break :blk a; };
        \\    const box: Box(T) = .init(values);
        \\    fn get() T { return box.get(); }
        \\}; }
        \\export fn start() u8 { return Impl(u8).get(); }
    , "start", 42);
}

test "nested field access uses the active record in a mutable factory union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Types = struct { pub const Reader = struct { pos: u8, limit: ?u8 }; };
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        x: T, none,
        \\        const State = union(enum) { item: T, params: Types.Reader, unknown };
        \\        fn read(n: u8) u8 {
        \\            var state: State = .unknown;
        \\            const initial: Types.Reader = .{ .pos = 1, .limit = n };
        \\            state = .{ .params = initial };
        \\            if (state.params.limit.? != 40) return 1;
        \\            state.params.limit = null;
        \\            if (state.params.limit != null) return 1;
        \\            return initial.limit.? + 2;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Message(u8).read(40); }
    , "start", 42);
}

test "a factory union snapshots a qualified record with an indirect field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Types = struct { pub const Reader = struct { pos: u8, limit: *const u8 }; };
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        x: T, none,
        \\        const State = union(enum) { item: T, params: Types.Reader, unknown };
        \\        fn read(n: u8) u8 {
        \\            var state: State = .unknown;
        \\            const initial: Types.Reader = .{ .pos = 1, .limit = &n };
        \\            state = .{ .params = initial };
        \\            var reader = state.params;
        \\            reader.pos += 1;
        \\            const saved = state.params;
        \\            if (saved.pos != 1) return 1;
        \\            return reader.pos + reader.limit.*;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Message(u8).read(40); }
    , "start", 42);
}

test "factory field accepts a block reified record argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Row = blk: {
        \\    const T = u32;
        \\    break :blk @Struct(.auto, null, &.{"value"}, &.{T}, &@splat(.{}));
        \\};
        \\const Table = struct { entries: lib.Pair(u32, Row) };
        \\export fn start() u8 { return @sizeOf(Table) + 34; }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Pair(comptime K: type, comptime V: type) type {
        \\    return struct { key: K, value: V };
        \\}
        },
    }, "start", 42);
}

test "optional reflection keeps the identity of a tagged union child" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Id = union(enum) { text: []const u8, number: u32 };
        \\const Other = union(enum) { text: []const u8, number: u32 };
        \\fn child(comptime T: type) u8 {
        \\    switch (@typeInfo(T)) {
        \\        .optional => |opt| return if (opt.child == Id) 42 else 2,
        \\        else => return 3,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    if (child(?Other) != 2) return 1;
        \\    return child(?Id);
        \\}
    , "start", 42);
}

test "optional field access preserves a sibling anonymous union's specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Identifier = union(enum) { number: i64, string: []const u8 };
        \\const Rpc = union(enum) { request: ID, other, pub const ID = Identifier; };
        \\fn Box(comptime T: type) type {
        \\    return struct { id: ?Rpc.ID, value: union(enum) { result: T, bad: u8 } };
        \\}
        \\fn check(id: ?Rpc.ID) u8 {
        \\    const b: Box(void) = .{ .id = id, .value = .{ .bad = 2 } };
        \\    const x = b.id orelse return 0;
        \\    return @intCast(x.number + b.value.bad);
        \\}
        \\export fn start() u8 {
        \\    if (check(null) != 0) return 1;
        \\    return check(.{ .number = 40 });
        \\}
    , "start", 42);
}

test "factory fields preserve qualified optional union payloads and offsets" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Identifier = union(enum) { number: i64, string: []const u8 };
        \\const Rpc = union(enum) { request: ID, other, pub const ID = Identifier; };
        \\fn Box(comptime T: type) type { return struct { id: ?Rpc.ID, value: T }; }
        \\export fn start() u8 {
        \\    if (@sizeOf(Box(u32)) != 40) return 1;
        \\    const b: Box(u32) = .{ .id = .{ .number = 40 }, .value = 2 };
        \\    const id = b.id orelse return 0;
        \\    return @intCast(id.number + b.value);
        \\}
    , "start", 42);
}

test "try assigns an optional tagged type argument without reading absent payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Identifier = union(enum) { number: u8, string: []const u8 };
        \\const Rpc = union(enum) { request: ID, other, pub const ID = Identifier; };
        \\fn parse(comptime T: type, x: u8) error{Bad}!T {
        \\    if (x == 0) return null;
        \\    if (x == 1) return error.Bad;
        \\    return .{ .number = x };
        \\}
        \\fn get(x: u8) error{Bad}!u8 {
        \\    var id: ?Rpc.ID = null;
        \\    id = try parse(?Rpc.ID, x);
        \\    const value = id orelse return 0;
        \\    return value.number;
        \\}
        \\export fn start() u8 {
        \\    if ((get(0) catch return 2) != 0) return 3;
        \\    if (get(1)) |_| return 4 else |err| if (err != error.Bad) return 5;
        \\    return get(42) catch return 6;
        \\}
    , "start", 42);
}

test "a captured tagged local keeps its old payload through replacement and loop back edges" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const IO = struct { pub const Buffer = struct { bytes: []u8 }; };
        \\fn Machine(comptime T: type) type {
        \\    return struct {
        \\        const State = union(enum) { idle, value: T, buffer: IO.Buffer };
        \\        pub fn run(n: u8) u8 {
        \\            var state: State = .idle;
        \\            var i: u8 = 0;
        \\            while (i < n) : (i += 1) {
        \\                if (state == .idle) {
        \\                    state = .{ .value = 40 };
        \\                } else {
        \\                    state = .{ .value = state.value + 1 };
        \\                }
        \\            }
        \\            if (state == .idle) return 0;
        \\            const old = state;
        \\            state = .idle;
        \\            if (state != .idle) return 1;
        \\            return old.value;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (Machine(u8).run(0) != 0) return 2;
        \\    return Machine(u8).run(3);
        \\}
    , "start", 42);
}

test "a sibling union sizes a projected alias in each factory specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        request: Request,
        \\        none,
        \\        pub const Request = struct { n: Params, pub const Params = T; };
        \\        const State = union(enum) { request: Request.Params, other };
        \\        pub fn size() u8 { return @sizeOf(State); }
        \\    };
        \\}
        \\fn make(comptime T: type) type {
        \\    var fields: [2]type = undefined;
        \\    fields[0] = T;
        \\    fields[1] = void;
        \\    return @Union(.auto, enum(u8) { num = 9, other = 2 }, &.{"num", "other"}, &fields, &@splat(.{}));
        \\}
        \\export fn start() u8 {
        \\    const small = Message(make(u8)).size();
        \\    const big = Message(make(u64)).size();
        \\    return small * 10 + big;
        \\}
    , "start", 54);
}

test "an imported union factory alias is a by-value parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Message = lib.Message(u8, u32, .{});
        \\fn read(msg: Message) u8 { return msg.request.n; }
        \\export fn start() u8 { return read(Message.get() catch return 0); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Options = struct {};
        \\pub fn Message(comptime T: type, comptime U: type, opts: Options) type {
        \\    _ = opts;
        \\    return union(enum) {
        \\        request: Request,
        \\        response: Response,
        \\        pub const Request = struct { n: T };
        \\        pub const Response = struct { n: U };
        \\        pub fn get() error{Bad}!@This() { return .{ .request = .{ .n = 42 } }; }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes =
        \\const lib = @import("lib.zig");
        \\const Message = lib.Message(u8, u32, .{});
        \\const Other = lib.Message(i8, u32, .{});
        \\fn read(msg: Message) u8 { return msg.request.n; }
        \\export fn start() u8 { return read(Other.get() catch return 0); }
    ;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a mutable optional resolves a qualified union alias before its first assignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Identifier = union(enum) { number: i64, string: []const u8 };
        \\const Rpc = union(enum) {
        \\    request: ID,
        \\    other,
        \\    pub const ID = Identifier;
        \\};
        \\export fn start() u8 {
        \\    var id: ?Rpc.ID = null;
        \\    if (id != null) return 1;
        \\    id = .{ .number = 42 };
        \\    const first = id orelse return 2;
        \\    id = null;
        \\    if (id != null) return 3;
        \\    return @intCast(first.number);
        \\}
    , "start", 42);
}

test "a record variant wraps an existing tagged value in an optional" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Data = union(enum) { number: u64, text: []const u8 };
        \\const Response = struct { result: union(enum) { yes: ?Data, no: u8 }, id: u16 };
        \\fn get(x: u8) error{Bad}!Response {
        \\    const data: Data = .{ .number = x };
        \\    return .{ .result = .{ .yes = data }, .id = 9 };
        \\}
        \\export fn start() u8 {
        \\    const r = get(42) catch return 1;
        \\    return @intCast(r.result.yes.?.number);
        \\}
    , "start", 42);
}

test "a factory return reserves the optional union in an inactive qualified variant" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Data = union(enum) { number: u64, text: []const u8 };
        \\const Rpc = union(enum) {
        \\    response: Response,
        \\    pub const Response = struct {
        \\        result: union(enum) { yes: ?Data, no: u8 },
        \\        id: u16,
        \\    };
        \\};
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        request: T,
        \\        response: Rpc.Response,
        \\        pub fn get(x: T) error{Bad}!@This() { return .{ .request = x }; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const m = Message(u8).get(42) catch return 1;
        \\    if (m.request != 42) return 2;
        \\    return @sizeOf(Rpc.Response);
        \\}
    , "start", 48);
}

test "a qualified variant with an optional union reserves no space for fixed bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Rpc = union(enum) {
        \\    response: Response,
        \\    pub const ID = union(enum) { number: i32, text: []const u8 };
        \\    pub const Response = struct {
        \\        comptime version: []const u8 = "2.0",
        \\        id: ?ID,
        \\        result: union(enum) { yes: u8, no },
        \\    };
        \\};
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        request: T,
        \\        response: Rpc.Response,
        \\        pub fn get(x: T) error{Bad}!@This() { return .{ .request = x }; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (@sizeOf(Rpc.Response) != 40) return 2;
        \\    const m = Message(u8).get(42) catch return 1;
        \\    return m.request;
        \\}
    , "start", 42);
}

test "a factory result carries a declared union with an inactive record arm" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { name: []const u8 };
        \\const Params = union(enum) { row: Row, empty };
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        request: Request,
        \\        none,
        \\        pub const Request = struct { params: T, id: u8 };
        \\        pub fn get() error{Bad}!@This() {
        \\            return .{ .request = .{ .params = .empty, .id = 42 } };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const msg = Message(Params).get() catch return 1;
        \\    return msg.request.id;
        \\}
    , "start", 42);
}

test "a factory result initializes a sibling record whose nested pointer arm is inactive" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { name: []const u8, ptr: *u8 };
        \\const Params = union(enum) { row: Row, empty };
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        request: Request,
        \\        none,
        \\        pub const Request = struct { params: T, id: u8 };
        \\        pub fn get() error{Bad}!@This() {
        \\            return .{ .request = .{ .params = .empty, .id = 42 } };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const msg = Message(Params).get() catch return 1;
        \\    return msg.request.id;
        \\}
    , "start", 42);
}

test "a factory result reserves inactive storage for a nested pointer record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { name: []const u8, ptr: *u8 };
        \\const Params = union(enum) { row: Row, empty };
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        request: Request,
        \\        count: u8,
        \\        pub const Request = struct { params: T };
        \\        pub fn get() error{Bad}!@This() { return .{ .count = 42 }; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const msg = Message(Params).get() catch return 1;
        \\    return msg.count;
        \\}
    , "start", 42);
}

test "a reified payload can carry an immutable slice through a fallible return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct {
        \\    value: []const u8,
        \\    language: Language,
        \\    pub const Language = union(enum) { zig, other: []const u8 };
        \\};
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        request: Request,
        \\        none,
        \\        pub const Request = struct { n: T };
        \\        pub fn get() error{Bad}!@This() {
        \\            return .{ .request = .{ .n = .{ .row = .{ .value = "*", .language = .zig } } } };
        \\        }
        \\    };
        \\}
        \\fn make() type {
        \\    var fields: [2]type = undefined;
        \\    fields[0] = Row;
        \\    fields[1] = void;
        \\    return @Union(.auto, enum { row, other }, &.{"row", "other"}, &fields, &@splat(.{}));
        \\}
        \\export fn start() u8 {
        \\    const msg = Message(make()).get() catch return 1;
        \\    return msg.request.n.row.value[0];
        \\}
    , "start", 42);
}

test "a reified payload lays out optional file and sibling slice aliases" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Uri = []const u8;
        \\const Row = struct {
        \\    uri: ?Uri = null,
        \\    source: Uri,
        \\    engine: EngineKind,
        \\    pub const EngineKind = []const u8;
        \\};
        \\fn make() type {
        \\    var fields: [2]type = undefined;
        \\    fields[0] = Row;
        \\    fields[1] = void;
        \\    return @Union(.auto, enum { row, other }, &.{"row", "other"}, &fields, &@splat(.{}));
        \\}
        \\export fn start() u8 { return @sizeOf(make()); }
    , "start", 56);
}

test "a reified factory field reads its payload from the declaring file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        request: Request,
        \\        none,
        \\        pub const Request = struct { n: T };
        \\        pub fn get(n: u8) error{Bad}!@This() {
        \\            return .{ .request = .{ .n = .{ .num = .{ .value = n } } } };
        \\        }
        \\    };
        \\}
        \\fn make() type {
        \\    var fields: [2]type = undefined;
        \\    fields[0] = @import("row.zig").Row;
        \\    fields[1] = void;
        \\    return @Union(.auto, enum { num, other }, &.{"num", "other"}, &fields, &@splat(.{}));
        \\}
        \\export fn start() u8 {
        \\    const msg = Message(make()).get(42) catch return 1;
        \\    return msg.request.n.num.value;
        \\}
        },
        .{ .path = "row.zig", .bytes = "pub const Row = struct { value: u8 };" },
    }, "start", 42);
}

test "a mutable factory union forwards a reified record containing a byte view" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { text: []const u8 };
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        request: Request, none,
        \\        pub const Request = struct { n: Params, pub const Params = T; };
        \\        const State = union(enum) { request: Request.Params, unknown };
        \\        pub fn get() error{Bad}!@This() {
        \\            var state: State = .unknown;
        \\            state = .{ .request = .{ .num = .{ .text = "*" } } };
        \\            switch (state) {
        \\                .request => |params| return .{ .request = .{ .n = params } },
        \\                .unknown => return error.Bad,
        \\            }
        \\        }
        \\    };
        \\}
        \\fn schema() type {
        \\    var fields: [2]type = undefined; fields[0] = Row; fields[1] = void;
        \\    return @Union(.auto, enum(u8) { num = 9, other = 2 }, &.{"num", "other"}, &fields, &@splat(.{}));
        \\}
        \\export fn start() u8 {
        \\    const msg = Message(schema()).get() catch return 1;
        \\    if (msg.request.n != .num) return 2;
        \\    return msg.request.n.num.text[0];
        \\}
    , "start", 42);
}

test "a nested comptime assertion sees the captured union identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Box = struct { pub fn Identity(comptime U: type) type { return U; } };
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        request: Request, none,
        \\        pub const Request = struct { n: Params, pub const Params = T; };
        \\        fn choose(comptime U: type) type {
        \\            comptime check(U == Request.Params);
        \\            return u8;
        \\        }
        \\        inline fn helper(comptime U: type) Box.Identity(choose(U)) { return 42; }
        \\        pub fn get() u8 { return helper(Request.Params); }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const U = @Union(.auto, enum(u8) { num = 9, other = 2 }, &.{"num", "other"}, &.{u32, void}, &@splat(.{}));
        \\    return Message(U).get();
        \\}
    , "start", 42);
}

test "a sibling alias passes its captured union to a generic function" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        request: Request, none,
        \\        pub const Request = struct { n: Params, pub const Params = T; };
        \\        fn helper(comptime U: type) u8 { return if (@hasField(U, "num")) 42 else 1; }
        \\        pub fn get() u8 { return helper(Request.Params); }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const U = @Union(.auto, enum(u8) { num = 9, other = 2 }, &.{"num", "other"}, &.{u32, void}, &@splat(.{}));
        \\    return Message(U).get();
        \\}
    , "start", 42);
}

test "a switch forwards a reified sibling payload from a factory union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        request: Request, none,
        \\        pub const Request = struct { n: Params, pub const Params = T; };
        \\        const State = union(enum) { request: Request.Params, unknown };
        \\        pub fn get(n: u8) error{Bad}!@This() {
        \\            var state: State = .unknown;
        \\            state = .{ .request = .{ .num = n } };
        \\            switch (state) {
        \\                .request => |params| return .{ .request = .{ .n = params } },
        \\                .unknown => return error.Bad,
        \\            }
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const U = @Union(.auto, enum(u8) { num = 9, other = 2 }, &.{"num", "other"}, &.{u32, void}, &@splat(.{}));
        \\    const msg = Message(U).get(42) catch return 1;
        \\    if (msg.request.n != .num) return 2;
        \\    return @intCast(msg.request.n.num);
        \\}
    , "start", 42);
}

test "a reified union field retains its tag values through a factory result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        request: Request,
        \\        none,
        \\        pub const Request = struct { n: Params, pub const Params = T; };
        \\        pub fn get(n: u8) error{Bad}!@This() {
        \\            return .{ .request = .{ .n = .{ .num = n } } };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const U = @Union(.auto, enum(u8) { num = 9, other = 2 }, &.{"num", "other"}, &.{u32, void}, &@splat(.{}));
        \\    const msg = Message(U).get(42) catch return 1;
        \\    if (msg.request.n != .num) return 2;
        \\    return @intCast(msg.request.n.num);
        \\}
    , "start", 42);
}

test "a captured union alias preserves the byte view in a sibling tagged field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Rpc = struct { pub const ID = union(enum) { number: i64, text: []const u8 }; };
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        request: Request,
        \\        none,
        \\        pub const Request = struct {
        \\            id: Rpc.ID,
        \\            n: Params,
        \\            pub const Params = Inner;
        \\            const Inner = T;
        \\        };
        \\        pub fn get(n: T) error{Bad}!@This() {
        \\            return .{ .request = .{ .id = .{ .text = "abc" }, .n = n } };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const msg = Message(union(enum) { num: u8, other }).get(.{ .num = 42 }) catch return 1;
        \\    if (msg.request.id.text[1] != 'b') return 2;
        \\    return msg.request.n.num;
        \\}
    , "start", 42);
}

test "a factory union payload resolves qualified fields through a file alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Rpc = struct { pub const ID = @import("ids.zig").ID; pub const Code = u8; };
        \\fn Message(comptime T: type) type {
        \\    return union(enum) {
        \\        request: Request,
        \\        none,
        \\        pub const Request = struct { id: Rpc.ID, code: Rpc.Code, n: T };
        \\        pub fn get(n: T) error{Bad}!@This() {
        \\            return .{ .request = .{ .id = .{ .number = 1234 }, .code = 2, .n = n } };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const msg = Message(u8).get(40) catch return 1;
        \\    if (msg.request.id.number != 1234) return 2;
        \\    return msg.request.code + msg.request.n;
        \\}
        },
        .{ .path = "ids.zig", .bytes = "pub const ID = union(enum) { number: i64, text: []const u8 };" },
    }, "start", 42);
}

test "a comptime byte slice in a factory payload has no descriptor in storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Result(comptime T: type) type {
        \\    return union(enum) {
        \\        item: Item,
        \\        none,
        \\        pub const Item = struct { comptime version: []const u8 = "2.0", n: T };
        \\        pub fn get(x: T) error{Bad}!@This() {
        \\            return .{ .item = .{ .n = x } };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const R = Result(u8);
        \\    const v = R.get(39) catch return 1;
        \\    if (@sizeOf(R.Item) != 1 or @TypeOf(v.item.version) != []const u8) return 2;
        \\    if (v.item.version[0] != '2') return 3;
        \\    return v.item.n + @as(u8, @intCast(v.item.version.len));
        \\}
    , "start", 42);
    const head =
        \\const R = struct { comptime version: []const u8 = "2.0", n: u8 };
        \\export fn start() u8 {
        \\    const v = R{ .n = 42, .version =
    ;
    const tail = " }; return v.n; }";
    try tests.checkSource(&s, head ++ "\"2.0\"" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "\"3.0\"" ++ tail, "start"));
    try testing.expectEqualStrings("value stored in comptime field does not match the default value of the field", s.diagnostic.?.reason.lowering);
}

test "a factory method distinguishes reified payloads at one constructor site" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\fn Make(comptime T: type) type {
        \\    const Tag = @Enum(u1, .exhaustive, &.{"a", "b"}, &.{0, 1});
        \\    var types: [2]type = undefined;
        \\    types[0] = T;
        \\    types[1] = void;
        \\    return @Union(.auto, Tag, &.{"a", "b"}, &types, &@splat(.{}));
        \\}
        \\fn Box(comptime U: type) type {
        \\    return struct {
        \\        pub fn size() u8 { return @sizeOf(@FieldType(U, "a")); }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const A = Box(Make(@import("small.zig").Row));
        \\    const B = Box(Make(@import("large.zig").Row));
        \\    return A.size() * 10 + B.size() * 4;
        \\}
        },
        .{ .path = "small.zig", .bytes = "pub const Row = struct { x: u8 };" },
        .{ .path = "large.zig", .bytes = "pub const Row = struct { x: u64 };" },
    }, "start", 42);
}

test "two factory captures preserve a reified union and its tag identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Pair(comptime U: type, comptime V: type) type {
        \\    return struct {
        \\        item: U,
        \\        pub fn check() u8 {
        \\            const A = @typeInfo(U).@"union".tag_type.?;
        \\            const B = @typeInfo(V).@"union".tag_type.?;
        \\            return if (A == B and U == V) 42 else 1;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const Tag = @Enum(u1, .exhaustive, &.{"a", "b"}, &.{0, 1});
        \\    const U = @Union(.auto, Tag, &.{"a", "b"}, &.{u8,void}, &@splat(.{}));
        \\    const P = Pair(U, U);
        \\    if (@FieldType(P, "item") != U) return 2;
        \\    return P.check();
        \\}
    , "start", 42);
}

test "declared union field iteration resolves imported and sibling types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Ast = @import("ast.zig");
        \\const U = union(enum) {
        \\    node: Ast.Node.Index,
        \\    token: Ast.TokenIndex,
        \\    param: Param,
        \\    const Param = struct { index: u16, node: Ast.Node.Index };
        \\    comptime {
        \\        for (@typeInfo(U).@"union".field_types) |T| {
        \\            if (@sizeOf(T) > 8) @compileError("bad size");
        \\        }
        \\    }
        \\};
        \\export fn start() u8 { return @sizeOf(U) + 30; }
        },
        .{ .path = "ast.zig", .bytes =
        \\pub const Node = struct { pub const Index = enum(u32) { _ }; };
        \\pub const TokenIndex = u32;
        },
    }, "start", 42);
}

test "reified union fields retain distinct records with the same file-local index" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const A = @import("small.zig");
        \\const B = @import("large.zig");
        \\fn Selected() type {
        \\    var types: [2]type = undefined;
        \\    types[0] = A.Row;
        \\    types[1] = B.Row;
        \\    const Tag = @Enum(u1, .exhaustive, &.{"a", "b"}, &.{0, 1});
        \\    var result: type = undefined;
        \\    const ptr = &result;
        \\    ptr.* = @Union(.auto, Tag, &.{"a", "b"}, &types, &@splat(.{}));
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    const U = Selected();
        \\    if (@typeInfo(U).@"union".field_types[1] != B.Row) return 3;
        \\    if (@FieldType(U, "a") != A.Row or @FieldType(U, "b") != B.Row) return 1;
        \\    if (@sizeOf(U) != 16 or @alignOf(U) != 8) return 2;
        \\    const a = U{ .a = .{ .x = 2 } };
        \\    const b = U{ .b = .{ .x = 296 } };
        \\    return a.a.x + @as(u8, @truncate(b.b.x));
        \\}
        },
        .{ .path = "small.zig", .bytes = "pub const Row = struct { x: u8 };" },
        .{ .path = "large.zig", .bytes = "pub const Row = struct { x: u64 };" },
    }, "start", 42);
}

test "an optional slice and type survive a tuple capture in a nested comptime block" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { name: ?[]const u8, T: ?type };
        \\inline fn score(comptime rows: anytype) u8 {
        \\    comptime {
        \\        if (rows[0].T == null or rows[1].T != null) return 0;
        \\        return (rows[0].name orelse "").len + (rows[1].name orelse "x").len;
        \\    }
        \\}
        \\export fn start() u8 { return 38 + score(.{Item{.name="abc",.T=u16},Item{.name=null,.T=null}}); }
    , "start", 42);
}

test "a factory's empty many pointer preserves a comptime record child" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Container(comptime T: type) type {
        \\    return struct {
        \\        const Row = struct { data: [*]const T, n: u8 };
        \\        const empty = [0]T{};
        \\        const row = Row{ .data = &empty, .n = 42 };
        \\        ref: *const Row = &row,
        \\        fn read() u8 { const self = @This(){}; return self.ref.n; }
        \\    };
        \\}
        \\const Item = struct { n: type };
        \\const C = Container(Item);
        \\export fn start() u8 { return comptime C.read(); }
    , "start", 42);
}

test "a sibling method mutates a slice of captured comptime records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { T: type, n: u8 };
        \\fn Container(comptime V: type) type {
        \\    return struct {
        \\        fn fill(rows: anytype, values: []V) void { values[0] = rows[1]; values[1] = rows[0]; }
        \\        inline fn read(comptime rows: anytype) u8 {
        \\            comptime {
        \\                var values: [rows.len]V = undefined;
        \\                fill(rows, &values);
        \\                return @sizeOf(values[0].T) + values[1].n;
        \\            }
        \\        }
        \\    };
        \\}
        \\const C = Container(Item);
        \\export fn start() u8 { return C.read(.{Item{.T=u8,.n=40},Item{.T=u16,.n=17}}); }
    , "start", 42);
}

test "a metadata tuple retains a union and the slice of its imported alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Item = @import("lib.zig").Value;
        \\const Meta = struct { T: type };
        \\fn check(comptime rows: anytype) bool {
        \\    return rows[0].T == Item and rows[1].T == []const Item;
        \\}
        \\export fn start() u8 {
        \\    return if (comptime check(&.{ Meta{ .T = Item }, Meta{ .T = []const Item } })) 42 else 0;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Value = union(enum) { a: u8, b: bool };
        },
    }, "start", 42);
}

test "a projected optional record type includes the presence flag in its size" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ns = struct { const Result = struct { n: u8 }; };
        \\const Meta = struct { T: type };
        \\fn read(comptime m: Meta) usize { return @sizeOf(m.T); }
        \\export fn start() u8 { return comptime 40 + read(Meta{ .T = ?Ns.Result }); }
    , "start", 42);
}

test "a pointer parameter resolves a block-reified struct in its declaring file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = blk: {
        \\    break :blk @Struct(.auto, null, &.{"x"}, &.{u8}, &.{.{}});
        \\};
        \\fn read(p: *const S) u8 { return p.x; }
        \\export fn start() u8 {
        \\    const s: S = .{ .x = 42 };
        \\    return read(&s);
        \\}
    , "start", 42);
}

test "a generic type argument resolves an imported reified block in its declaring file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn read(comptime T: type, n: u8) u8 {
        \\    return n + @as(u8, @intCast(@typeInfo(T).@"struct".field_names.len));
        \\}
        \\export fn start() u8 { return read(lib.Config, 40); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Config = blk: {
        \\    const info = @typeInfo(struct { a: u8, b: bool }).@"struct";
        \\    var types = info.field_types[0..].*;
        \\    for (&types) |*T| T.* = ?T.*;
        \\    break :blk @Struct(.auto, null, info.field_names, &types, &@splat(.{}));
        \\};
        },
    }, "start", 42);
}

test "optionalizing reflected enum and slice fields preserves tags and null defaults" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const std = @import("std");
        \\const Row = struct { choice: enum { one, two }, label: []const u8, enabled: bool };
        \\const Partial = blk: {
        \\    const info = @typeInfo(Row).@"struct";
        \\    var types = info.field_types[0..].*;
        \\    var attrs: [types.len]std.lang.Type.Struct.FieldAttributes = undefined;
        \\    for (&types, &attrs) |*T, *attr| {
        \\        T.* = ?T.*;
        \\        attr.* = .{ .default_value_ptr = &@as(T.*, null) };
        \\    }
        \\    break :blk @Struct(.auto, null, info.field_names, &types, &attrs);
        \\};
        \\export fn start() u8 {
        \\    const empty: Partial = .{};
        \\    const row: Partial = .{ .choice = .two };
        \\    if (empty.choice != null or row.label != null) return 1;
        \\    const info = @typeInfo(Partial).@"struct";
        \\    inline for (info.field_types, info.field_attrs) |T, attr| {
        \\        if (attr.defaultValue(T)) |value| {
        \\            if (value != null) return 3;
        \\        } else return 4;
        \\    }
        \\    return if (row.choice.? == .two) 42 else 2;
        \\}
        },
        .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes = "pub const Type = union(enum) { @\"struct\": Struct, pub const Struct = struct { pub const FieldAttributes = struct { default_value_ptr: ?*const anyopaque = null }; }; };" },
    }, "start", 42);
}

test "reflection reads the current type of each pointer capture" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose() type {
        \\    var types: [2]type = undefined;
        \\    types[0] = u8;
        \\    types[1] = ?u16;
        \\    for (&types) |*T| {
        \\        T.* = if (@typeInfo(T.*) != .optional) ?T.* else T.*;
        \\    }
        \\    const first = types[0];
        \\    const second = types[1];
        \\    return if (first == ?u8 and second == ?u16) u16 else u64;
        \\}
        \\export fn start() u8 { return 40 + @sizeOf(choose()); }
    , "start", 42);
}

test "a bounded copy of reflected field types has independent writable cells" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { a: u32, b: u8, c: u16 };
        \\fn choose() type {
        \\    const info = @typeInfo(R).@"struct";
        \\    var types = info.field_types[1..3].*;
        \\    types[0] = types[1];
        \\    const original = info.field_types[1];
        \\    const result = types[0];
        \\    return if (original == u8) result else u64;
        \\}
        \\export fn start() u8 { return 40 + @sizeOf(choose()); }
    , "start", 42);
}

test "an explicit language Struct annotation preserves reflected fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const std = @import("std");
        \\const R = struct { alpha: u8, beta: u16 };
        \\export fn start() u8 {
        \\    const info: std.lang.Type.Struct = @typeInfo(R).@"struct";
        \\    return @intCast(40 + info.field_names.len);
        \\}
        },
        .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes = "pub const Type = union(enum) { @\"struct\": Struct, pub const Struct = struct { field_names: []const []const u8 }; };" },
    }, "start", 42);
}

test "parallel comptime iteration pairs functions with writable type cells" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn first(n: u8) bool { return n == 1; }
        \\fn second(n: u8) bool { return n == 2; }
        \\fn choose(comptime n: u8) type {
        \\    var A: type = undefined;
        \\    var B: type = undefined;
        \\    for (&.{ first, second }, &.{ &A, &B }) |pred, P| {
        \\        P.* = if (pred(n)) u8 else u16;
        \\    }
        \\    return if (A == u8 and B == u16) u16 else u8;
        \\}
        \\export fn start() u8 {
        \\    const T = choose(1);
        \\    return 40 + @sizeOf(T);
        \\}
    , "start", 42);
}

test "a file constant uses the method scope of its direct factory annotation" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        value: T,
        \\        fn has(self: @This(), n: T) bool { return self.value == n; }
        \\    };
        \\}
        \\const box: Box(u8) = .{ .value = 21 };
        \\export fn start() u8 { return if (comptime box.has(21) and !box.has(1)) 42 else 0; }
    , "start", 42);
}

test "an inferred tuple pointer keeps nested values through a comptime anytype call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(comptime rows: anytype) u8 { return rows[0][1] + rows[1][0]; }
        \\export fn start() u8 { return comptime get(&.{ .{1, 12}, .{30, 9} }); }
    , "start", 42);
}

test "comptime metadata retains optional bytes and nested type fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: u16 };
        \\const Child = struct { T: type };
        \\const Meta = struct { name: ?[]const u8, child: Child, T: type };
        \\fn size(comptime m: Meta) usize {
        \\    if (m.T != ?U) return 0;
        \\    const name = m.name orelse return @sizeOf(m.child.T);
        \\    return name.len + @sizeOf(m.child.T);
        \\}
        \\export fn start() u8 {
        \\    return comptime 36 + size(Meta{ .name = "abc", .child = .{ .T = u16 }, .T = ?U }) +
        \\        size(Meta{ .name = null, .child = .{ .T = u8 }, .T = ?U });
        \\}
    , "start", 42);
}

test "a tuple union payload coerces to an enum array on the selected edge" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u8) { a = 3, b = 39 };
        \\const Data = union(enum) { pair: struct { Index, Index }, none };
        \\fn run(is_range: bool, data: Data, value: Index) u8 {
        \\    const range: [2]Index = if (is_range) data.pair else undefined;
        \\    const nodes: []const Index = if (is_range) &range else &.{value};
        \\    var sum: u8 = 0;
        \\    for (nodes) |item| sum += @intFromEnum(item);
        \\    return sum;
        \\}
        \\export fn start() u8 { return run(true, .{ .pair = .{ .a, .b } }, .a) + run(false, .none, .a); }
    , "start", 45);
}

test "a nested union tag resolves the enclosing packed type's qualified enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct {
        \\    const Info = packed struct(u8) {
        \\        kind: Info.Kind,
        \\        data: u7,
        \\        const Kind = enum(u1) { number, none };
        \\        const Input = union(Info.Kind) { number: u8, none };
        \\        fn wrap(input: Info.Input) Info {
        \\            const n: u8 = switch (input) { .number => |v| v, .none => 0 };
        \\            return .{ .kind = input, .data = @intCast(n) };
        \\        }
        \\    };
        \\};
        \\export fn start() u8 {
        \\    const item: Outer.Info = .wrap(.{ .number = 42 });
        \\    return if (item.kind == .number) item.data else 0;
        \\}
    , "start", 42);
}

test "a generic slice and its element pointer agree on a capture-free local record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ast = struct { const Index = u32; };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        data: []T,
        \\        const Result = struct { ptr: *T };
        \\        fn first(self: @This()) Result { return .{ .ptr = &self.data[0] }; }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    const Node = struct { x: Ast.Index, next: ?*@This() };
        \\    var data = [_]Node{.{ .x = 42, .next = null }};
        \\    const b: Box(Node) = .{ .data = &data };
        \\    return b.first().ptr.x;
        \\}
    , "start", 42);
}

test "an inline payload points to a local value of its enclosing union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = struct {
        \\    ty: []const u8,
        \\    payload: Payload,
        \\    const Payload = union(enum) {
        \\        tag: []const u8,
        \\        variant: struct { name: []const u8, value: *const Payload },
        \\    };
        \\};
        \\export fn start() u8 {
        \\    const tag: Value.Payload = .{ .tag = "green" };
        \\    const v: Value = .{ .ty = "pkg.Item", .payload = .{ .variant = .{ .name = "color", .value = &tag } } };
        \\    return v.payload.variant.value.tag[0];
        \\}
    , "start", 'g');
}

test "FieldType preserves an anonymous tagged union parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Path = struct {
        \\    start: union(enum) { decl: []const u8, file: []const u8 },
        \\    fn init(value: @FieldType(Path, "start")) Path { return .{ .start = value }; }
        \\};
        \\export fn start() usize { const p = Path.init(.{ .decl = "abc" }); return p.start.decl.len; }
    , "start", 3);
}

test "a named tuple result uses the declaring file's tuple layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { u32, u32 };
        \\fn pair(n: u32) Pair { return .{ n, 2 }; }
        \\export fn start() u32 { const p = pair(40); return p[0] + p[1]; }
    , "start", 42);
}

test "local method parameter selects a nested record from a captured factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Lib(comptime T: type) type {
        \\    return struct { pub const Item = struct { x: T }; };
        \\}
        \\export fn start() u8 {
        \\    const Alias = Lib(u16);
        \\    const R = struct {
        \\        pub fn read(k: Alias.Item) u8 { return @intCast(k.x - 256); }
        \\    };
        \\    return R.read(.{ .x = 298 });
        \\}
    , "start", 42);
}

test "a conditional record default sees its factory's flag" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Child = struct { x: u8, pub const yes: @This() = .{ .x = 42 }; };
        \\fn Table(comptime flag: bool) type { return struct { child: Child = if (flag) .yes else .{ .x = 1 } }; }
        \\fn init() Table(true) { return .{}; }
        \\export fn start() u8 { return init().child.x; }
    , "start", 42);
}

test "a captured enum selects the nested record default" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { a, b };
        \\const Child = struct { x: u8 = 42 };
        \\fn Table(comptime kind: Kind) type { return struct { child: Child = if (kind == .a) .{} else .{ .x = 1 } }; }
        \\fn init() Table(.a) { return .{}; }
        \\export fn start() u8 { return init().child.x; }
    , "start", 42);
}

test "an undefined array default needs only the imported element layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Node = @import("Node.zig");
        \\const config = struct { const n = 12; };
        \\const Table = struct { items: [config.n]Node = undefined, count: u8 = 42 };
        \\export fn start() u8 { const t = Table{}; return t.count; }
        },
        .{ .path = "Node.zig", .bytes = "x: u16 = 0, y: u8 = 1," },
    }, "start", 42);
}

test "a factory defaults an optional imported record to null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Node = @import("Node.zig");
        \\fn Table(comptime T: type) type { return struct { item: ?Node = null, count: T }; }
        \\fn init() Table(u8) { return .{ .count = 42 }; }
        \\export fn start() u8 { const t = init(); if (t.item != null) return 1; return t.count; }
        },
        .{ .path = "Node.zig", .bytes = "x: u16 = 0, y: u8 = 1," },
    }, "start", 42);
}

test "a factory defaults mutable record and byte slices to undefined" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { x: u16, y: u16 };
        \\fn Table(comptime n: usize) type { return struct { items: []Node = undefined, bytes: []u8 = undefined, count: usize = n }; }
        \\fn init() Table(42) { return .{}; }
        \\export fn start() u8 { return @intCast(init().count); }
    , "start", 42);
}

test "a factory stores a mutable slice of named records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { x: u16, y: u16 };
        \\fn Table(comptime T: type) type { return struct { items: []Node, count: T }; }
        \\fn init(items: []Node) Table(u8) { return .{ .items = items, .count = 1 }; }
        \\export fn start() u8 {
        \\    var nodes = [_]Node{.{ .x = 3, .y = 41 }};
        \\    const t = init(&nodes);
        \\    return @intCast(t.items[0].y + t.count);
        \\}
    , "start", 42);
}

test "an imported field alias computes a factory argument in its own file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Holder = struct { b: lib.B };
        \\export fn start() u8 { return @sizeOf(Holder); }
        },
        .{ .path = "lib.zig", .bytes =
        \\const constants = struct { pub const n = 42; };
        \\pub const B = Buf(constants.n);
        \\fn Buf(comptime n: usize) type { return struct { bytes: [n]u8 = undefined }; }
        },
    }, "start", 42);
}

test "a tagged union can carry an imported factory's nested record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Enabled = struct { pub const active = if (true) lib.f.Lib else {}; };
        \\const U = union(enum) { a: lib.f.Lib.Options, b: Enabled.active.Options };
        \\fn get(u: U) u8 { return u.b.x; }
        \\export fn start() u8 { return get(.{ .b = .{ .x = 42 } }); }
        },
        .{ .path = "lib.zig", .bytes = "pub const f = @import(\"f.zig\");" },
        .{ .path = "f.zig", .bytes =
        \\pub const Lib = Make(u8);
        \\fn Make(comptime T: type) type { return struct { pub const Options = struct { x: u8 }; y: T }; }
        },
    }, "start", 42);
}

test "a projected union sizes a qualified factory and checks its forwarded member types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Row = struct { code: u16 };
        \\const U = union(enum) { off, on: lib.Box(?Row) };
        \\const State = struct { u: U, n: u8 };
        \\fn init(n: u8) State { return .{ .u = .off, .n = n }; }
        \\export fn start() u8 {
        \\    const s = init(42);
        \\    switch (s.u) { .on => return 0, .off => {} }
        \\    return s.n;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Box(comptime T: type) type { return Table([]const u8, T, 3); }
        \\fn Table(comptime K: type, comptime V: type, comptime n: usize) type {
        \\    return struct {
        \\        const Pair = struct { key: K, value: V };
        \\        comptime { _ = @as(Pair, undefined); }
        \\        data: [n]u64,
        \\    };
        \\}
        },
    }, "start", 42);
}

test "a qualified pointer factory binds an earlier type argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Lib = struct { fn Box(comptime T: type) type { return struct { value: T }; } };
        \\fn get(comptime T: type, p: *Lib.Box(T)) T { return p.value; }
        \\export fn start() u8 { var p = Lib.Box(
    ;
    const tail = "){ .value = 43 }; return get(u8, &p); }";
    try tests.checkSource(&s, head ++ "u8" ++ tail, "start", 43);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "u16" ++ tail, "start"));
    try tests.checkSource(&s,
        \\const Lib = struct { fn Box(comptime T: type) type { return struct { value: T }; } };
        \\fn get(comptime T: type, p: *Lib.Box(?*T)) T { return p.value.?.*; }
        \\export fn start() u8 {
        \\    var x: u8 = 43;
        \\    var p = Lib.Box(?*u8){ .value = &x };
        \\    return get(u8, &p);
        \\}
    , "start", 43);
}

test "a pointer factory distinguishes optional pointers to same-layout declarations" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const Lib = struct { fn List(comptime T: type) type { return struct { const E = T; x: u8 }; } };
        \\fn get(comptime T: type, p: *Lib.List(?*T)) u8 { return p.x; }
        \\export fn start() u8 { var p: Lib.List(?*Item) = .{ .x = 43 }; return get(
    ;
    inline for (.{ "struct { x: u8 }", "union(enum) { x: u8, y }" }) |ty| {
        const source = "const Item = " ++ ty ++ "; const Other = " ++ ty ++ ";" ++ body;
        try tests.checkSource(&s, source ++ "Item, &p); }", "start", 43);
        try testing.expectError(error.TypeMismatch, s.begin(source ++ "Other, &p); }", "start"));
    }
}

test "a factory method accepts a captured slice of records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { x: u8 };
        \\fn Wrap(comptime T: type) type {
        \\    return struct { fn get(n: T) u8 { return n[0].x; } };
        \\}
        \\export fn start() u8 {
        \\    const n = Node{ .x = 43 };
        \\    return Wrap([]const Node).get(&.{n});
        \\}
    , "start", 43);
}

test "a file-level tagged union method recurses with a by-value receiver" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) {
        \\    n: u8, empty,
        \\    fn add(self: U, out: *u8, count: u8) void {
        \\        if (count == 0) return;
        \\        switch (self) { .n => |v| out.* += v, .empty => return }
        \\        self.add(out, count - 1);
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const u = U{ .n = 7 };
        \\    var out: u8 = 0;
        \\    u.add(&out, 6);
        \\    (@as(U, .empty)).add(&out, 1);
        \\    return out;
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\fn Pair(comptime T: type) type { return struct { a: T, b: T }; }
        \\const P = Pair(u8);
        \\const Tag = enum { pair, empty };
        \\const U = union(Tag) {
        \\    pair: P, empty: void,
        \\    fn add(self: U, out: *u8) void { switch (self) { .pair => |v| out.* += v.a + v.b, .empty => {} } }
        \\};
        \\export fn start() u8 { const u = U{ .pair = .{ .a = 7, .b = 35 } }; var out: u8 = 0; u.add(&out); return out; }
    , "start", 42);
}

test "an imported factory alias retains its identity in a slice field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Row = struct { data: []lib.P };
        \\fn use(data: []lib.P) u8 { const r = Row{ .data = data }; return r.data[0].y; }
        \\export fn start() u8 { var a = [_]u8{ 1, 42 }; return use(@ptrCast(a[0..])); }
        },
        .{ .path = "lib.zig", .bytes =
        \\fn Pair(comptime T: type) type { return extern struct { x: T, y: T }; }
        \\pub const P = Pair(u8);
        },
    }, "start", 42);
}

test "a tagged payload can name an imported record factory alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const U = union(enum) { empty, pair: lib.P };
        \\export fn start() u8 { const u = U{ .pair = .{ .x = 1, .y = 42 } }; return @intCast(u.pair.y); }
        },
        .{ .path = "lib.zig", .bytes =
        \\fn Pair(comptime T: type) type { return extern struct { x: T align(1), y: T align(1) }; }
        \\pub const P = Pair(u16);
        },
    }, "start", 42);
}

test "an optional mutable slice result preserves factory elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Pair(comptime T: type) type { return extern struct { x: T, y: T }; }
        \\const P = Pair(u8);
        \\fn get(data: []P, yes: bool) ?[]P { return if (yes) data else null; }
        \\export fn start() u8 {
        \\    var a = [_]P{.{ .x = 1, .y = 42 }};
        \\    if (get(&a, false) != null) return 1;
        \\    const b = get(&a, true) orelse return 2;
        \\    return b[0].y;
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\fn Methods(comptime Owner: type, comptime Elem: type) type {
        \\    const Word = [2]Elem;
        \\    return packed struct(u0) {
        \\        pub fn size() usize { return @sizeOf(Owner) + @sizeOf(Word); }
        \\    };
        \\}
        \\fn Pair(comptime T: type) type { return extern struct { methods: Methods(@This(), T) = .{}, x: T, y: T }; }
        \\const P = Pair(u8);
        \\fn get() ?[]P { return null; }
        \\fn sum(data: []P) u8 {
        \\    var total: u8 = 0;
        \\    for (data) |v| total += v.x + v.y;
        \\    return total;
        \\}
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 4, 8, 10, 20 };
        \\    return if (get() == null) sum(@ptrCast(bytes[0..])) else 1;
        \\}
    , "start", 42);
}

test "a method borrows an imported union pointer through a layout-only field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const io = @import("stream.zig");
        \\const Meta = struct { first: usize, second: usize };
        \\const Data = struct { stream: *io.Stream, length: u32, meta: Meta = undefined };
        \\fn process(data: *Data) void { data.stream.skip(data.length + 4); }
        \\export fn start() u8 {
        \\    var stream = io.Stream{ .pos = 7 };
        \\    var d = Data{ .stream = &stream, .length = 31 };
        \\    process(&d);
        \\    return @intCast(stream.pos);
        \\}
        },
        .{ .path = "stream.zig", .bytes =
        \\pub const Stream = union(enum) {
        \\    pos: u32, empty,
        \\    pub fn skip(self: *Stream, n: u32) void { self.pos += n; }
        \\};
        },
    }, "start", 42);
}

test "factory field defaults compare a captured type info tag" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Pair(comptime T: type) type {
        \\    return extern struct { value: T, alpha: T = if (@typeInfo(T) == .int) 41 else 1.0 };
        \\}
        \\const P = Pair(u8);
        \\export fn start() u8 { const p: P = .{ .value = 1 }; return p.value + p.alpha; }
    , "start", 42);
}

test "a selected default calls a helper in the factory file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 { return lib.read(); }
        },
        .{ .path = "lib.zig", .bytes =
        \\fn limit(comptime T: type) T { return @as(T, 41); }
        \\fn Pair(comptime T: type) type {
        \\    return extern struct { value: T, alpha: T = if (@typeInfo(T) == .int) limit(T) else 1.0 };
        \\}
        \\const P = Pair(u8);
        \\pub fn read() u8 { const p: P = .{ .value = 1 }; return p.value + p.alpha; }
        },
    }, "start", 42);
}

test "a computed optional result sees the reflected slice parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = extern struct { x: u8, y: u8 };
        \\fn Elem(comptime T: type) type { return @typeInfo(T).pointer.child; }
        \\inline fn none(comptime T: type) ?Elem(T) { return null; }
        \\export fn start() u8 { return if (none([]P) == null) 42 else 1; }
    , "start", 42);
}

test "local method captures a type info switch payload per specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fields(comptime T: type) u8 {
        \\    switch (@typeInfo(T)) {
        \\        .@"struct" => |info| {
        \\            const S = struct {
        \\                fn count() u8 { return info.field_names.len; }
        \\            };
        \\            return S.count();
        \\        },
        \\        else => return 0,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const A = struct { x: u8, y: bool };
        \\    const B = struct { z: u8 };
        \\    return fields(A) + fields(B) * 40 + fields(u8);
        \\}
    , "start", 42);
}

test "a comptime call reuses a conditional type derived from a runtime argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { a: u32 };
        \\fn size(comptime T: type) usize { return @sizeOf(T); }
        \\fn inspect(root: anytype) usize {
        \\    const Root = if (comptime @typeInfo(@TypeOf(root)) == .pointer) @typeInfo(@TypeOf(root)).pointer.child else @TypeOf(root);
        \\    const n = comptime size(Root);
        \\    return n;
        \\}
        \\export fn start() usize { var row: Row = .{ .a = 42 }; return inspect(&row); }
    , "start", 4);
}

test "frozen record retains a literal array pointer and its sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Chunk = struct {
        \\    name: *const [4:0]u8,
        \\    id: u8,
        \\    fn init(name: *const [4:0]u8) Chunk { return .{ .name = name, .id = name[2] }; }
        \\};
        \\const Types = struct { const first = Chunk.init("IHDR"); };
        \\fn read(c: Chunk) u8 { return c.name[3] + c.name[4]; }
        \\export fn start() u8 {
        \\    return switch (@as(u8, 68)) {
        \\        Types.first.id => Types.first.id + read(Types.first),
        \\        else => 0,
        \\    };
        \\}
    , "start", 150);
}

test "typeOf a generic record result parameter is type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { id: u32 };
        \\fn check(comptime T: type, value: T) T {
        \\    switch (comptime @typeInfo(@TypeOf(T))) {
        \\        .type => return value,
        \\        else => unreachable,
        \\    }
        \\}
        \\export fn start() u32 { return check(Row, .{ .id = 42 }).id; }
    , "start", 42);
}

test "nested slices retain record identity through direct and generic row types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { value: []const u8 };
        \\const Other = struct { value: []const u8 };
        \\fn Rows(comptime R: type) type { return []R; }
        \\fn inspect(comptime T: type) u8 {
        \\    const row = @typeInfo(T).pointer.child;
        \\    return if (@typeInfo(row).pointer.child == Entry) 21 else 1;
        \\}
        \\export fn start() u8 {
        \\    if (inspect([]const []const Other) != 1) return 2;
        \\    return inspect([]const []const Entry) + inspect(Rows([]const Entry));
        \\}
    , "start", 42);
}

test "comptime pointer child reflects a named slice field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn width(comptime E: type) usize { return @sizeOf(E); }
        \\fn size(comptime T: type) usize {
        \\    const Elem = comptime @typeInfo(@FieldType(T, "items")).pointer.child;
        \\    return width(Elem);
        \\}
        \\const Pair = struct { items: []u32 };
        \\export fn start() usize { return size(Pair); }
    , "start", 4);
}

test "explicit comptime field type uses each inline name capture" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { x: u16, y: u32 };
        \\fn size(comptime T: type) usize {
        \\    var out: usize = 0;
        \\    inline for (@typeInfo(T).@"struct".field_names) |name| {
        \\        const F = comptime @FieldType(T, name);
        \\        out += @sizeOf(F);
        \\    }
        \\    return out;
        \\}
        \\export fn start() usize { return size(Pair); }
    , "start", 6);
}

test "reflected optional fields retain the identity of an enum with methods" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(i32) { a = -3, b = 7, pub fn noop() void {} };
        \\const Other = enum(i32) { a = -3, b = 7 };
        \\const R = struct { field: ?E = null };
        \\fn read(v: anytype) u8 {
        \\    const T = @typeInfo(@TypeOf(v)).@"struct".field_types[0];
        \\    if (T == void) return 1;
        \\    if (T == R or R == T) return 4;
        \\    if (T != ?E or T == ?Other) return 3;
        \\    return if (@typeInfo(T).optional.child == E) 42 else 2;
        \\}
        \\export fn start() u8 { return read(R{}); }
    , "start", 42);
}

test "a contextual constructor returns a record with an imported field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const R = struct {
        \\    data: @import("data.zig").Data,
        \\    fn init(n: u8) error{Bad}!R { return .{ .data = .{ .n = n } }; }
        \\};
        \\fn read() !u8 { const r: R = try .init(42); return r.data.n; }
        \\export fn start() u8 { return read() catch 0; }
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "data.zig", .bytes = "pub const Data = struct { n: u8 };" },
    }, "start", 42);
}

test "a generic reflects nested anonymous string constants on a local type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn inspect(comptime T: type) u8 {
        \\    const Meta = @TypeOf(T.meta);
        \\    if (!@hasField(Meta, "docs") or @hasField(Meta, "flag")) return 0;
        \\    return T.meta.docs.flag[1] + T.meta.name.len;
        \\}
        \\export fn start() u8 {
        \\    const Options = struct {
        \\        pub const meta = .{ .name = "tool", .docs = .{ .flag = "a!" } };
        \\    };
        \\    return inspect(Options);
        \\}
    , "start", 37);
}

test "live union factory payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return Storage(T, u8); }
        \\fn Storage(comptime T: type, comptime N: type) type {
        \\    return struct { bytes: [*]const N, pub const Element = T; };
        \\}
        \\const Byte = Box(U);
        \\const U = union(enum) { data: Byte, none };
        \\export fn start() u8 {
        \\    var a = [_]u8{ 11, 21 };
        \\    const u = U{ .data = .{ .bytes = &a } };
        \\    a[1] = 42;
        \\    return u.data.bytes[1];
        \\}
    , "start", 42);
}

test "an inline conditional union propagates failure before reading a nested slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { paths: []const []const u8, n: u8 };
        \\fn get(fail: bool, paths: []const []const u8) error{Bad}![]const []const u8 {
        \\    if (fail) return error.Bad;
        \\    return paths;
        \\}
        \\inline fn read(choice: bool, fail: bool, paths: []const []const u8) error{Bad}!u8 {
        \\    const mode: U = if (choice) .{ .n = 7 } else .{ .paths = try get(fail, paths) };
        \\    return switch (mode) { .n => |n| n, .paths => |items| items[1][0] };
        \\}
        \\fn run(choice: bool, fail: bool) u8 {
        \\    const paths = [_][]const u8{ "a", "!" };
        \\    return read(choice, fail, &paths) catch 2;
        \\}
        \\export fn start() u8 { return run(false, false) + run(true, true) + run(false, true); }
    , "start", 42);
}

test "assigning a slice of qualified unions preserves its element type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const N = struct { pub const U = union(enum) { n: u8, flag: bool }; };
        \\const Obj = struct { items: []const N.U };
        \\export fn start() u8 {
        \\    var o: Obj = undefined;
        \\    const vals = [_]N.U{.{ .n = 42 }};
        \\    o.items = &vals;
        \\    return o.items[0].n;
        \\}
    , "start", 42);
}

test "live union slice payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { data: []const u8, none };
        \\export fn start() u8 {
        \\    var a = [_]u8{11};
        \\    const u = U{ .data = &a };
        \\    a[0] = 42;
        \\    return u.data[0];
        \\}
    , "start", 42);
}

test "live union optional pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { data: ?*@This(), n: u8 };
        \\export fn start() u8 {
        \\    var a = U{ .n = 11 };
        \\    const u = U{ .data = &a };
        \\    a.n = 42;
        \\    return u.data.?.n;
        \\}
    , "start", 42);
}

test "live union tuple slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\const U = union(enum) { data: *R, none };
        \\fn touch(p: *U) void { _ = p; }
        \\fn Tuple() type {
        \\    var types: [2]type = undefined;
        \\    types[0] = U;
        \\    types[1] = u8;
        \\    return @Tuple(&types);
        \\}
        \\export fn start() u8 {
        \\    var a = R{ .n = 11 };
        \\    var u = U{ .data = &a };
        \\    touch(&u);
        \\    const T = Tuple();
        \\    var t = T{ u, 1 };
        \\    t[1] = 2;
        \\    u = .none;
        \\    a.n = 40;
        \\    return t[0].data.n + t[1];
        \\}
    , "start", 42);
}

test "live union generic return snapshots the tag and retains the pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\const U = union(enum) { data: *R, none };
        \\fn touch(p: *U) void { _ = p; }
        \\fn id(comptime T: type, v: T) T { return v; }
        \\export fn start() u8 {
        \\    var a = R{ .n = 11 };
        \\    var u = U{ .data = &a };
        \\    touch(&u);
        \\    const t = id(U, u);
        \\    u = .none;
        \\    a.n = 42;
        \\    return t.data.n;
        \\}
    , "start", 42);
}

test "live union optional slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\const U = union(enum) { data: *R, none };
        \\const T = struct { value: ?U };
        \\fn touch(p: *U) void { _ = p; }
        \\export fn start() u8 {
        \\    var a = R{ .n = 11 };
        \\    var u = U{ .data = &a };
        \\    touch(&u);
        \\    const t = T{ .value = u };
        \\    u = .none;
        \\    a.n = 42;
        \\    return t.value.?.data.n;
        \\}
    , "start", 42);
}

test "a sibling factory reflects a record from a borrowed enum specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Tag = enum(u8) { a, b };
        \\fn Map(comptime K: type) type {
        \\    return struct {
        \\        const Hash = u32;
        \\        const Data = struct { hash: Hash, key: K };
        \\        const List = lib.List(Data);
        \\        fn read() usize { return List.size(); }
        \\    };
        \\}
        \\export fn start() usize { return Map(Tag).read(); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn List(comptime T: type) type {
        \\    return struct {
        \\        pub fn size() usize { return @sizeOf(@typeInfo(T).@"struct".field_types[0]); }
        \\    };
        \\}
        },
    }, "start", 4);
    try testing.expectEqual(1, s.committed.?.units.count());
}

test "array pointer type names preserve constness and sentinels" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn matches(value: anytype, expected: []const u8) bool {
        \\    const name = @typeName(value);
        \\    if (name.len != expected.len) return false;
        \\    for (name, expected) |x, y| if (x != y) return false;
        \\    return true;
        \\}
        \\export fn start() u8 {
        \\    if (!matches(@TypeOf("hello"), "*const [5:0]u8")) return 1;
        \\    if (!matches(*[3]u16, "*[3]u16")) return 2;
        \\    return 0;
        \\}
    , "start", 0);
}

test "a nested factory forwards a captured row with fixed arguments" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Row = struct { n: u32 };
        \\const Schema = struct { items: lib.Wrap(Row) };
        \\export fn start() u8 {
        \\    var schema: Schema = .{ .items = .{} };
        \\    schema.items.map.len += 2;
        \\    return schema.items.map.len;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\const tables = @import("tables.zig");
        \\pub fn Wrap(comptime T: type) type { return struct { map: tables.Map(T) = .empty }; }
        },
        .{ .path = "tables.zig", .bytes =
        \\pub fn Map(comptime V: type) type { return Custom([]const u8, V, true); }
        \\fn Custom(comptime K: type, comptime V: type, comptime store: bool) type {
        \\    return struct {
        \\        pub const Entry = struct { key: K, value: V };
        \\        len: u8,
        \\        pub const empty: @This() = .{ .len = if (store) 40 else 0 };
        \\    };
        \\}
        },
    }, "start", 42);
}

test "a forwarded factory scopes a sibling list over its captured entry" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const R = struct {
        \\    const Item = struct { n: u8 };
        \\    entries: lib.Map(Item) = .empty,
        \\};
        \\export fn start() u8 {
        \\    var batch: R = .{};
        \\    batch.entries.items.len = 24;
        \\    return @intCast(batch.entries.items.len);
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Map(comptime V: type) type { return Custom([]const u8, V, true); }
        \\fn Custom(comptime K: type, comptime V: type, comptime store: bool) type {
        \\    return struct {
        \\        const Entry = struct { key: K, value: V };
        \\        const Entries = @import("list.zig").List(Entry);
        \\        items: Entries = .{},
        \\        pub const empty: @This() = .{};
        \\        pub const flag = store;
        \\    };
        \\}
        },
        .{ .path = "list.zig", .bytes =
        \\pub fn List(comptime E: type) type {
        \\    return struct { len: usize = 0, pub const Element = E; };
        \\}
        },
    }, "start", 24);
}

test "a forwarded factory field preserves a declared packed key alongside an enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Tag = enum(u32) { _ };
        \\const Key = packed struct(u32) { x: u3, y: u29 };
        \\const Scope = struct { captures: lib.Auto(Key, Tag) };
        \\export fn start() usize { return @sizeOf(Scope); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Auto(comptime K: type, comptime V: type) type { return Custom(K, V, true); }
        \\fn Custom(comptime K: type, comptime V: type, comptime active: bool) type {
        \\    return struct { key: K, value: V, const enabled = active; };
        \\}
        },
    }, "start", 8);
}

test "an empty slice of qualified packed elements initializes a record field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Code = struct { const Entry = packed struct(u32) { kind: u3, data: u29 }; };
        \\fn read(args: struct { entries: []const Code.Entry }) usize {
        \\    return args.entries.len;
        \\}
        \\export fn start() usize { return read(.{ .entries = &.{} }); }
    , "start", 0);
}

test "an anonymous parameter resolves a qualified enum field in its declaring file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() u32 { return api.read(.{ .index = @fromBackingInt(40), .n = 2 }); }
        },
        .{ .path = "api.zig", .bytes =
        \\const Ast = struct { const Index = enum(u32) { _ }; };
        \\pub fn read(args: struct { index: Ast.Index, n: u32 }) u32 {
        \\    return @backingInt(args.index) + args.n;
        \\}
        },
    }, "start", 42);
}

test "a union with a slice alternative can publish an enum snapshot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u32) { _ };
        \\const Node = union(enum) { id: []const u8, jump: Index };
        \\fn List(T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        fn put(self: *@This(), item: T) void {
        \\            const dest = &self.items[0];
        \\            dest.* = item;
        \\        }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    var nodes: [1]Node = undefined;
        \\    var list: List(Node) = .{ .items = &nodes };
        \\    list.put(.{ .jump = @fromBackingInt(42) });
        \\    return @backingInt(list.items[0].jump);
        \\}
    , "start", 42);
}

test "a nested union resolves its payload alias and runs its comptime check" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Inst = struct {
        \\    const Data = union {
        \\        x: Word,
        \\        y: u64,
        \\        comptime { if (@sizeOf(Word) != 4) @compileError("bad word"); }
        \\        const Word =
    ;
    const tail =
        \\    };
        \\};
        \\export fn start() usize { return @sizeOf(Inst.Data); }
    ;
    try tests.checkSource(&s, head ++ " u32;" ++ tail, "start", 16);
    try testing.expectError(error.ComptimeError, s.compile(head ++ " u16;" ++ tail, "start"));
}

test "a conditional method result can carry static or local storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Input = struct { n: u8 };
        \\const View = struct { bytes: []const u8 };
        \\const Builder = struct {
        \\    ptr: *const Input,
        \\    bytes: []const u8,
        \\    fn view(self: *const Builder) View { return .{ .bytes = self.bytes }; }
        \\};
        \\const State = struct { data: View };
        \\fn make(flag: bool) error{Oops}!State {
        \\    const input: Input = .{ .n = 4 };
        \\    const other: View = .{ .bytes = "" };
    ;
    const tail =
        \\    return .{ .data = if (flag) other else builder.view() };
        \\}
        \\export fn start() u8 {
        \\    const a = make(true) catch return 1;
        \\    const b = make(false) catch return 2;
        \\    return @intCast(a.data.bytes.len + b.data.bytes[0]);
        \\}
    ;
    try tests.checkSource(&s, head ++
        \\    const builder: Builder = .{ .ptr = &input, .bytes = "*" };
    ++ tail, "start", 42);
    // The second call returns a slice whose backing array has expired.
    gpa.free(try s.compile(head ++
        \\    var buf = [1]u8{42};
        \\    const builder: Builder = .{ .ptr = &input, .bytes = &buf };
    ++ tail, "start"));
}

test "conditional field literal resolves in the imported nested factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Item = struct { x: u8 };
        \\const State = struct { list: lib.List(Item).Slice };
        \\fn make(flag: bool, other: State) State {
        \\    return .{ .list = if (flag) .empty else other.list };
        \\}
        \\export fn start() usize {
        \\    const other: State = .{ .list = .{ .len = 42 } };
        \\    return 2 * make(true, other).list.len + make(false, other).list.len;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn List(comptime T: type) type {
        \\    return struct {
        \\        pub const Slice = struct {
        \\            len: usize,
        \\            const Child = T;
        \\            pub const empty: Slice = .{ .len = 0 };
        \\        };
        \\    };
        \\}
        },
    }, "start", 42);
}

test "a factory pointer field writes through to the borrowed slice descriptor" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = enum { byte, word };
        \\fn List(comptime T: type) type { return Aligned(T, null); }
        \\fn Aligned(comptime T: type, comptime a: ?A) type {
        \\    if (a) |_| unreachable;
        \\    return struct {
        \\        items: Slice,
        \\        const Slice = []T;
        \\        const empty: @This() = .{ .items = &.{} };
        \\    };
        \\}
        \\const Code = struct { const Index = enum(u32) { _ }; };
        \\const S = struct {
        \\    list: *List(Code.Index),
        \\    fn trim(self: *S) void { self.list.items.len = 2; }
        \\};
        \\export fn start() usize {
        \\    var bytes: [3]Code.Index = undefined;
        \\    var list: List(Code.Index) = .empty;
        \\    list.items = &bytes;
        \\    var s: S = .{ .list = &list };
        \\    s.trim();
        \\    return list.items.len + 40;
        \\}
    , "start", 42);
}

test "a pointer field preserves a forwarded factory's enum argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = enum { byte, word };
        \\fn List(comptime T: type) type { return Aligned(T, null); }
        \\fn Aligned(comptime T: type, comptime a: ?A) type {
        \\    if (a) |_| unreachable;
        \\    return struct {
        \\        items: []T,
        \\        const empty: @This() = .{ .items = &.{} };
        \\    };
        \\}
        \\const Code = struct { const Index = enum(u32) { _ }; };
        \\const State = struct { list: *List(Code.Index), count: usize };
        \\fn read(st: *const State) usize { return st.count + st.list.items.len; }
        \\fn count(st: *const State) usize {
        \\    const next: State = .{ .list = st.list, .count = st.count + st.list.items.len };
        \\    return read(&next);
        \\}
        \\export fn start() usize {
        \\    var list: List(Code.Index) = .empty;
        \\    const st: State = .{ .list = &list, .count = 42 };
        \\    return count(&st);
        \\}
    , "start", 42);
}

test "undefined enum and tagged union defaults leave explicit fields intact" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u32) { _ };
        \\const State = struct {
        \\    index: Index = undefined,
        \\    target: union(enum) { none, jump: Index } = undefined,
        \\    n: u32,
        \\};
        \\export fn start() u32 {
        \\    const a: State = .{ .n = 2 };
        \\    const b: State = .{ .n = 1, .index = @fromBackingInt(10), .target = .{ .jump = @fromBackingInt(29) } };
        \\    return a.n + b.n + @backingInt(b.index) + @backingInt(b.target.jump);
        \\}
    , "start", 42);
}

test "anonymous union member record passes to anytype without a named path" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = struct {
        \\    target: union(enum) {
        \\        none, jump: u8,
        \\        const Tag = @This();
        \\        const Item = struct { n: Tag };
        \\        pub fn get(tag: Tag) Item {
        \\            return .{ .n = tag };
        \\        }
        \\    },
        \\};
        \\fn read(x: anytype) u8 { return x.n.jump; }
        \\export fn start() u8 {
        \\    const st: State = .{ .target = .{ .jump = 42 } };
        \\    return read(st.target.get());
        \\}
    , "start", 42);
}

test "anonymous union method returns a sibling record through a self alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = struct {
        \\    target: union(enum) {
        \\        none, jump: u8,
        \\        const Tag = @This();
        \\        pub fn fmt(tag: Tag, src: []const u8) Tag.Formatter {
        \\            return .{ .tag = tag, .src = src };
        \\        }
        \\        const Formatter = struct { tag: Tag, src: []const u8 };
        \\    },
        \\};
        \\export fn start() u8 {
        \\    const st: State = .{ .target = .{ .jump = 40 } };
        \\    const out = st.target.fmt("ab");
        \\    return out.tag.jump + @as(u8, @intCast(out.src.len));
        \\}
    , "start", 42);
}

test "anonymous union field carries an inline enum with explicit tag values" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = struct {
        \\    n: u8,
        \\    target: union(enum) { none, jump: enum(u8) { low = 3, high = 40 } },
        \\};
        \\export fn start() u8 {
        \\    const st: State = .{ .n = 2, .target = .{ .jump = .high } };
        \\    return st.n + @backingInt(st.target.jump);
        \\}
    , "start", 42);
}

test "anonymous union field carries a qualified enum payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Code = struct { const Op = struct { const Index = enum(u32) { _ }; }; };
        \\const State = struct {
        \\    n: u8,
        \\    target: union(enum) { none, jump: Code.Op.Index } = .none,
        \\};
        \\export fn start() u8 {
        \\    const st: State = .{ .n = 2, .target = .{ .jump = @fromBackingInt(40) } };
        \\    return st.n + @as(u8, @intCast(@backingInt(st.target.jump)));
        \\}
    , "start", 42);
}

test "nested loop replaces a local record before continuing the outer loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = struct { idx: u32, fn make(i: u32) T { return .{ .idx = i }; } };
        \\const R = struct { t: T, x: u32 };
        \\fn run(x: u32) ?R {
        \\    var t: T = .make(1);
        \\    outer: while (true) {
        \\        var i = x;
        \\        while (i > 0) : (i -= 1) {
        \\            if (t.idx == 42) return .{ .t = t, .x = i };
        \\            t = .{ .idx = x };
        \\            continue :outer;
        \\        }
        \\        return null;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const r = run(42) orelse return 1;
        \\    return @intCast(r.t.idx);
        \\}
    , "start", 42);
}

test "loop constant joins labeled record breaks from both arms" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Span = struct { start: u8, end: u8 };
        \\fn other(n: u8) Span { return .{ .start = n, .end = n + 1 }; }
        \\fn sum(ns: []const u8) u8 {
        \\    var total: u8 = 0;
        \\    for (ns) |n| {
        \\        const s: Span = span: {
        \\            if (n > 10) {
        \\                break :span .{ .start = n, .end = 20 };
        \\            } else {
        \\                break :span other(n);
        \\            }
        \\        };
        \\        total += s.start + s.end;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return sum(&.{5,11}); }
    , "start", 42);
}

test "generic returns use the record layout selected by each inline iteration" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn fill(comptime T: type) T {
        \\    var value: T = undefined;
        \\    const info = @typeInfo(T).@"struct";
        \\    inline for (info.field_names, info.field_types, info.field_attrs) |name, F, attr| {
        \\        if (!attr.@"comptime") @field(value, name) = @as(F, @sizeOf(F));
        \\    }
        \\    return value;
        \\}
        \\export fn start() u8 {
        \\    const Input = struct { R: type };
        \\    const inputs = [_]Input{
        \\        .{ .R = struct { a: u8, b: u16 } },
        \\        .{ .R = struct { a: u32, b: u8 } },
        \\    };
        \\    var sum: u8 = 0;
        \\    inline for (inputs) |input| {
        \\        const r = fill(input.R);
        \\        sum += @intCast(r.a * 10 + r.b);
        \\    }
        \\    return sum;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 53);
    const before, const after = comptime std.mem.cut(u8, source, "return value;").?;
    try testing.expectError(error.TypeMismatch, s.compile(before ++ "return 42;" ++ after, "start"));
}

test "fallible generic optional array output separates present, null and error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(T: type, mode: u8) error{Missing}!T {
        \\    var result: T = undefined;
        \\    try fill(T, &result, mode);
        \\    return result;
        \\}
        \\fn fill(T: type, out: *T, mode: u8) error{Missing}!void {
        \\    if (mode == 2) return error.Missing;
        \\    if (mode == 1) { out.* = null; return; }
        \\    const a: [3]u8 = .{ 4, 7, 31 };
        \\    out.* = a;
        \\}
        \\export fn start() u8 {
        \\    const v = get(?[3]u8, 0) catch return 1;
        \\    const a = v orelse return 2;
        \\    if (a[1] != 7) return 3;
        \\    const n = get(?[3]u8, 1) catch return 4;
        \\    if (n != null) return 5;
        \\    _ = get(?[3]u8, 2) catch |e| { if (e == error.Missing) return a[0] + a[1] + a[2]; return 6; };
        \\    return 7;
        \\}
    , "start", 42);
}

test "inline for reads a local table of type and slice fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const Row = struct { label: []const u8, T: type };
        \\    const rows = [_]Row{
        \\        .{ .label = "ab", .T = struct { n: u16 } },
        \\        .{ .T = struct { n: u64 }, .label = "xyz" },
        \\    };
        \\    var total: usize = 0;
        \\    inline for (rows) |row| total += row.label.len * @sizeOf(row.T);
        \\    return total;
        \\}
    , "start", 28);
}

test "index a local table of type and integer fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const Row = struct { T: type, n: u8 };
        \\    const rows = [_]Row{ .{ .T = u32, .n = 7 }, .{ .T = u8, .n = 2 } };
        \\    return @sizeOf(rows[0].T) + rows[1].n;
        \\}
    , "start", 6);
}

test "nested record names itself in an imported factory argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Tree = struct {
        \\    const Node = struct { children: lib.List(Node), value: u64 };
        \\};
        \\export fn start() u8 { return @sizeOf(Tree.Node); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn List(comptime T: type) type { return struct { items: []T }; }
        },
    }, "start", 24);
}

test "a nested field calls an imported factory through a sibling alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const App = struct {
        \\    const Row = struct { item: Box(width), const width = 2; };
        \\    fn read(v: u8) error{Bad}!u8 {
        \\        const row = try lib.make(Row, v);
        \\        return row.item.data[0] + row.item.data[1];
        \\    }
        \\    const Box =
    ;
    const tail = "; }; export fn start() u8 { return App.read(39) catch 1; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ " lib.Box" ++ tail },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Box(comptime n: usize) type { return struct { data: [n]u8 }; }
        \\pub fn make(comptime T: type, v: u8) error{Bad}!T { return .{ .item = .{ .data = .{v, 3} } }; }
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ " 7" ++ tail;
    try testing.expectError(error.ExpectedFunction, s.compileFiles(&files, "start"));
}

test "type array preserves namespace aliases to an imported struct and its file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const rows = struct {
        \\    pub const Small = @import("rows.zig").Row;
        \\    pub const Large = @import("rows.zig");
        \\};
        \\export fn start() u8 {
        \\    const kinds = [_]type{ rows.Small, rows.Large };
        \\    var total: u8 = 0;
        \\    inline for (kinds) |T| total += T.width;
        \\    return total;
        \\}
        },
        .{ .path = "rows.zig", .bytes =
        \\pub const width = 35;
        \\pub const Row = struct { pub const width = 7; x: u8 };
        },
    }, "start", 42);
}

test "record type parameters expose nested types and re-exported factory instances" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Box = struct {
        \\    value: u8,
        \\    pub const Header = struct { pub const size = 2; };
        \\    pub const Item = @import("item.zig").Item;
        \\    pub const data = @import("item.zig");
        \\};
        \\fn read(comptime T: type) u8 {
        \\    const H = T.Header;
        \\    const I = T.Item;
        \\    const size = T.data.size;
        \\    if (size != I.size) return 0;
        \\    return H.size + I.size;
        \\}
        \\export fn start() u8 { return read(Box); }
    ;
    const make =
        \\fn Make(comptime n: u8) type {
        \\    return struct { value: u8, pub const size = n; };
        \\}
        \\pub const size = Item.size;
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "item.zig", .bytes = make ++ "pub const Item = Make(40);" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = make ++ "pub const Item = Make(15);";
    try tests.checkFiles(&s, &files, "start", 17);
    files[1].bytes = make ++ "const Item = Make(15);";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
}

test "pointer parameter preserves an imported factory's array and enum arguments" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const rows = @import("rows.zig");
        \\const count = 3;
        \\const Row = rows.Row([count]u8, .two);
        \\fn run(r: *Row) u8 { return Row.score(r.a, r.b); }
        \\export fn start() u8 {
        \\    var r = Row.init(12, 14);
        \\    return run(&r);
        \\}
        },
        .{ .path = "rows.zig", .bytes =
        \\pub const Kind = enum { one, two };
        \\pub fn Row(comptime T: type, comptime kind: ?Kind) type {
        \\    return struct {
        \\        a: u8, b: u8,
        \\        pub fn init(a: u8, b: u8) @This() { return .{ .a = a, .b = b }; }
        \\        pub fn score(a: u8, b: u8) u8 { return 2 * a + b + @sizeOf(T) + @intFromEnum(kind.?); }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "record fields and nested options share factory capture names across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn Cell(comptime base: u8) type {
        \\    return struct {
        \\        n: u8,
        \\        pub const Options = struct { offset: u8 = base };
        \\        pub fn init(o: Options) @This() { return .{ .n = base + o.offset }; }
        \\    };
        \\}
        \\fn Pair(comptime A: type, comptime B: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        A: A, B: B,
        \\        pub const Options = struct { A: A.Options = .{}, B: B.Options = .{} };
        \\        pub fn init(options: Options) Self {
        \\            return Self{ .A = A.init(options.A), .B = B.init(options.
    ;
    const body =
        \\) };
        \\        }
        \\    };
        \\}
        \\const P = Pair(
    ;
    const tail =
        \\);
        \\export fn start() u8 {
        \\    const p = P.init(.{ .B = .{ .offset = 3 } });
        \\    return 10 * p.A.n + p.B.n;
        \\}
    ;
    const valid = head ++ "B" ++ body;
    try tests.checkSource(&s, valid ++ "Cell(2), Cell(2)" ++ tail, "start", 45);
    try tests.checkSource(&s, valid ++ "Cell(2), Cell(5)" ++ tail, "start", 48);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "A" ++ body ++ "Cell(2), Cell(5)" ++ tail, "start"));
    try tests.checkSource(&s, valid ++ "Cell(5), Cell(2)" ++ tail, "start", 105);
}

test "nested union field addresses retain the enclosing factory's array length" {
    var s = Session.init(gpa);
    defer s.deinit();
    const boxes =
        \\fn Options(comptime n: comptime_int) type {
        \\    return struct { pub const size = n; };
        \\}
        \\fn Box(comptime n: comptime_int) type {
        \\    return struct {
        \\        pub const Config = Options(n);
        \\        prefix: u32,
        \\        choice: union {
        \\            small: struct { x: [n]u8 },
        \\            large: struct { y: [n]u8 },
        \\        },
        \\    };
        \\}
    ;
    const root =
        \\const Item = @import("boxes.zig").Item;
        \\export fn start() u8 {
        \\    var item: Item = undefined;
        \\    @memset(@as(*[@sizeOf(Item)]u8, @ptrCast(&item)), 0);
        \\    switch (item) {
        \\        inline else => |*p| {
        \\            p.choice = .{ .small = .{ .x = undefined } };
        \\            const ptr = &p.choice.small;
        \\            const C = @TypeOf(p.*).Config;
        \\            if (ptr.x.len != C.size) return 0;
        \\            ptr.x[1] = 40;
        \\            return @intCast(ptr.x[1] + ptr.x.len);
        \\        },
        \\    }
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "boxes.zig", .bytes = boxes ++ "pub const Item = union(enum) { a: Box(2), b: Box(4) };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = boxes ++ "pub const Item = union(enum) { a: Box(4), b: Box(2) };";
    try tests.checkFiles(&s, &files, "start", 44);
    files[1].bytes = boxes ++ "pub const Item = union(enum) { a: Box(4), b: Box(1) };";
    try testing.expectError(error.IndexOutOfBounds, s.beginFiles(&files, "start"));
}

test "nested union initialization preserves the projected record declaration and arguments" {
    var s = Session.init(gpa);
    defer s.deinit();
    const boxes =
        \\fn Parts(comptime T: type) type {
        \\    return union {
        \\        a: Part, b: Other,
        \\        pub const width = T.width;
        \\        pub const Part = extern struct { bytes: [width]u8 };
        \\        pub const Other = extern struct { bytes: [width]u8 };
        \\    };
        \\}
        \\fn Box(comptime T: type, comptime U: type) type {
        \\    return struct {
        \\        pub const A = Parts(T);
        \\        pub const B = Parts(U);
        \\        choice: union {
        \\            small: struct { part: A.Part },
        \\            large: struct { bytes: [A.width]u8 },
        \\        },
        \\    };
        \\}
        \\fn Key(comptime n: comptime_int) type {
        \\    return struct { pub const width = 2; bytes: [n]u8 };
        \\}
        \\const X = Key(1);
        \\const Y = Key(3);
        \\pub const Item = union(enum) { a: Box(X, Y), b: Box(Y, X) };
    ;
    const head =
        \\const Item = @import("boxes.zig").Item;
        \\fn make(comptime T: type) T { return .{ .bytes = .{ 17, 42 } }; }
        \\export fn start() u8 {
        \\    var item: Item = undefined;
        \\    @memset(@as(*[@sizeOf(Item)]u8, @ptrCast(&item)), 0);
        \\    switch (item) {
        \\        inline else => |*p| {
        \\            const P = @TypeOf(p.*).
    ;
    const tail =
        \\) } };
        \\            const ptr = &p.choice.small;
        \\            return ptr.part.bytes[1];
        \\        },
        \\    }
        \\}
    ;
    const init = "; p.choice = .{ .small = .{ .part = make(P.";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "A" ++ init ++ "Part" ++ tail },
        .{ .path = "boxes.zig", .bytes = boxes },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "A" ++ init ++ "Other" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ "B" ++ init ++ "Part" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a tagged payload copies an undefined factory union before replacement" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        n: u8,
        \\        state: union { small: struct { bytes: [T.width]u8 }, large: struct { word:
    ;
    const tail =
        \\ } },
        \\    };
        \\}
        \\const Key = struct { pub const width = 2; n: u8 };
        \\const Item = union(enum) { data: Box(Key), none };
        \\export fn start() u8 {
        \\    var item = @unionInit(Item, "data", .{ .n = 7, .state = undefined });
        \\    switch (item) {
        \\        .data => |*p| {
        \\            p.state = .{ .small = .{ .bytes = .{ 11, 35 } } };
        \\            const ptr = &p.state.small;
        \\            return p.n + ptr.bytes[1];
        \\        },
        \\        .none => return 1,
        \\    }
        \\}
    ;
    try tests.checkSource(&s, head ++ " struct { a: u64 }" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedSignature, s.compile(head ++ " struct { a: *u8 }" ++ tail, "start"));
}

test "tagged union payloads preserve captured records through nested factory aliases" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("pair.zig");
        \\export fn start() usize {
        \\    var x: lib.Small = undefined;
        \\    var y: lib.Large = undefined;
        \\    _ = &x;
        \\    _ = &y;
        \\    const a: [9]u8 = @splat(0);
        \\    const b: [19]u8 = @splat(0);
        \\    const c: [@sizeOf(lib.Small)]u8 = a;
        \\    const d: [@sizeOf(lib.Large)]u8 = b;
        \\    return c.len + d.len;
        \\}
    ;
    const pair =
        \\const steps = @import("steps.zig");
        \\fn Inner(comptime T: type) type {
        \\    return union {
        \\        item: T, other: Part,
        \\        pub const Item = T;
        \\        pub const First = steps.Step(Item);
        \\        pub const Second = steps.Step(First);
        \\        pub const count = Item.width;
        \\        pub const Part = extern struct { bytes: [count]u8 };
        \\    };
        \\}
        \\fn Outer(comptime T: type) type {
        \\    return struct {
        \\        const A = Inner(T);
        \\        value: A.Item,
        \\        state: union {
        \\            short: struct { part: A.Part, bytes: [A.count]u8 },
        \\            long: struct { x: [A.Second.width]u8, y: [A.Item.width]u8 },
        \\        },
        \\    };
        \\}
        \\const Byte = struct { pub const width = 2; n: u8 };
        \\fn Box(comptime size: comptime_int) type { return struct { pub const width = size; n: [size]u8 }; }
        \\const Word = Box(5);
        \\pub const Small = union(enum) { data: Outer(Byte), none };
        \\pub const Large = union(enum) { data: Outer(Word), none };
    ;
    const step = "pub fn Step(comptime T: type) type { return struct { pub const width = T.width + ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "pair.zig", .bytes = pair },
        .{ .path = "steps.zig", .bytes = step ++ "1; }; }" },
    };
    const image = try s.compileFiles(&files, "start");
    defer gpa.free(image);
    files[2].bytes = step ++ "2; }; }";
    try testing.expectError(error.ArrayLengthMismatch, s.compileFiles(&files, "start"));
}

test "tagged union payloads pass each outer specialization to a sibling factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("pair.zig");
        \\export fn start() usize {
        \\    var x: lib.Small = undefined;
        \\    var y: lib.Large = undefined;
        \\    _ = &x;
        \\    _ = &y;
        \\    const a: [2]u8 = @splat(0);
        \\    const b: [8]u8 = @splat(0);
        \\    const c: [@sizeOf(lib.Small)]u8 = a;
        \\    const d: [@sizeOf(lib.Large)]u8 = b;
        \\    return c.len + d.len;
        \\}
    ;
    const pair =
        \\fn Outer(comptime T: type) type {
        \\    return struct { const A = Inner(T); value: A.Item };
        \\}
        \\pub const Small = union(enum) { data: Outer(u8), none };
        \\pub const Large = union(enum) { data: Outer(u32), none };
    ;
    inline for (.{
        "fn Inner(comptime T: type) type { return struct { pub const Item = T; }; }",
        "fn Inner(comptime T: type) type { return union { item: T, other: u16, pub const Item = T; }; }",
    }) |inner| {
        const image = try s.compileFiles(&.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "pair.zig", .bytes = inner ++ "\n" ++ pair },
        }, "start");
        defer gpa.free(image);
    }
}

test "a captured type supplies the tag name for a union field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const F = enum { a, b };
        \\const P = struct { pub const format: F = .a; x: u8 };
        \\const U = union(F) { a: P, b: u8 };
        \\fn Reader(comptime T: type) type {
        \\    return struct {
        \\        pub fn get(other: U) u8 {
        \\            if (other == T.format) {
        \\                const o = @field(other, @tagName(T.format));
        \\                return o.x;
        \\            }
        \\            return 0;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Reader(P).get(.{ .a = .{ .x = 42 } }); }
    , "start", 42);
}

test "a generic record argument retains an imported union's tuple payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const types = @import("types.zig");
        \\fn read(comptime T: type, n: u32) u8 {
        \\    const v: T = .{ .label = .{ .pair = .{ n, 25 } } };
        \\    return @intCast(v.label.pair[0] + v.label.pair[1]);
        \\}
        \\export fn start() u8 { return read(types.Help.Sig.Param, 17); }
        },
        .{ .path = "types.zig", .bytes =
        \\pub const Help = struct {
        \\    pub const Sig = struct {
        \\        pub const Param = struct {
        \\            label: Label,
        \\            pub const Label = union(enum) { string: []const u8, pair: struct { u32, u32 } };
        \\        };
        \\    };
        \\};
        },
    }, "start", 42);
}

test "imported tagged union resolves a nested enum payload in its own file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const U = @import("choice.zig").U;
        \\fn read(u: U) u8 { return switch (u) { .x => |x| if (x == .b) 42 else 0, .y => 1 }; }
        \\fn unwrap(args: U.Args) u8 { return switch (args) { .item => |u| read(u), .none => 0 }; }
        \\export fn start() u8 { return unwrap(.{ .item = .{ .x = .b } }); }
        },
        .{ .path = "choice.zig", .bytes =
        \\pub const U = union(enum) {
        \\    pub const Mode = enum { a, b };
        \\    pub const Args = union(enum) { item: U, none };
        \\    x: Mode, y: void,
        \\};
        },
    }, "start", 42);
}

test "an optional array accepts undefined followed by a whole payload store" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var value: ?[3]u8 = null;
        \\    value = undefined;
        \\    value.? = @splat(42);
        \\    return value.?[2];
        \\}
    , "start", 42);
}

test "repeated reads of a packed alias reuse its comptime layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\const Size = enum { small, big };
        \\fn Byte(comptime size: Size) type {
        \\    return packed struct {
        \\        const bits: usize = switch (size) { .small => 4, .big => 8 };
        \\        pub const Int = @Int(.unsigned, bits);
        \\        x: Int,
        \\    };
        \\}
        \\const A = Byte(.big);
        \\const B = Byte(.small);
        \\const U = union(enum) { a: A, b: B, c: A };
        \\inline fn get(u: U) u8 { return switch (u) { .a => |v| v.x, .b => |v| v.x, .c => |v| v.x }; }
        \\noinline fn make() U { return .{ .a = .{ .x = 2 } }; }
        \\fn read(u: U) u16 {
        \\    var total: u16 = 0;
        \\    inline for (0..350) |_| {
        \\        total += get(u);
        \\    }
        \\    return total;
        \\}
        \\export fn start() u16 { return read(make()); }
    , "start");
}

test "a static method on a packed payload type sees the factory arguments" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Byte(comptime n: u8) type {
        \\    return packed struct {
        \\        x: u8,
        \\        pub fn add(x: u8) u8 { return x + n; }
        \\    };
        \\}
        \\const A = Byte(2);
        \\const U = union(enum) { a: A, b: u8 };
        \\fn read(u: U) u8 {
        \\    return switch (u) {
        \\        .a => |a| @TypeOf(a).add(a.x),
        \\        .b => |b| b,
        \\    };
        \\}
        \\export fn start() u8 { return read(.{ .a = .{ .x = 40 } }); }
    , "start", 42);
}

test "a bitcast uses the selected imported packed layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn read(comptime first: bool, n: u16) u8 {
        \\    const c: if (first) lib.A else lib.B = @bitCast(n);
        \\    return c.r;
        \\}
        \\export fn start() u8 { return read(true, 0x1505) + read(false, 0x2510); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const A = packed struct { r: u8, g: u8 };
        \\pub const B = packed struct { g: u8, r: u8 };
        },
    }, "start", 42);
}

test "a vector field uses the imported length in its declaring file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const v = @import("color.zig");
        \\export fn start() u16 {
        \\    var c: v.Color = undefined;
        \\    c.r[2] = 42;
        \\    return c.r[2];
        \\}
        },
        .{ .path = "color.zig", .bytes =
        \\const n = @import("length.zig").n;
        \\pub const Color = struct { r: @Vector(n, u16), g: @Vector(n, u16) };
        },
        .{ .path = "length.zig", .bytes = "pub const n: usize = 16;" },
    }, "start", 42);
}

test "a terminal switch breaks to the inner value block inside a loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { x: u8, y: u8, z: u8 };
        \\const R = struct { u: U };
        \\fn read(r: *const R, len: usize) usize {
        \\    const u = r.u;
        \\    var count: usize = 1;
        \\    for (0..len) |j| {
        \\        count += done: {
        \\            const k = len - j;
        \\            if (k == 1) break :done 0;
        \\            switch (u) {
        \\                inline .x, .y => |n, t| {
        \\                    const delta: usize = if (t == .x) 2 else 3;
        \\                    break :done n + delta;
        \\                },
        \\                .z => |n| break :done n,
        \\            }
        \\        };
        \\    }
        \\    return count;
        \\}
        \\export fn start() usize { return read(&.{ .u = .{ .y = 38 } }, 2); }
    , "start", 42);
}

test "a switch expression follows a captured type through a field call to the result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = struct { pub fn get(x: u8) u8 { return x + 1; } };
        \\const U = union(enum) { x: struct { pub const T = A; n: u8 }, none };
        \\const R = struct { u: U };
        \\fn read(r: *const R) u8 {
        \\    return switch (r.u) {
        \\        .x => |s| @TypeOf(s).T.get(s.n),
        \\        .none => 0,
        \\    };
        \\}
        \\export fn start() u8 { return read(&.{ .u = .{ .x = .{ .n = 41 } } }); }
    , "start", 42);
}

test "a captured payload type alias supplies a method and integer type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Alpha(comptime I: type) type {
        \\    return packed struct {
        \\        a: I,
        \\        pub const IntType = I;
        \\        pub fn get(x: u8) @This() { return .{ .a = @truncate(x) }; }
        \\    };
        \\}
        \\const A = Alpha(u4);
        \\const U = union(enum) { x: struct { pub const T = A; n: u8 }, none };
        \\const R = struct { u: U };
        \\fn read(r: *const R) u8 {
        \\    switch (r.u) {
        \\        .x => |s| return @as(u8, @TypeOf(s).T.get(s.n).a) + 8 * @bitSizeOf(@TypeOf(s).T.IntType),
        \\        .none => return 0,
        \\    }
        \\}
        \\export fn start() u8 { return read(&.{ .u = .{ .x = .{ .n = 26 } } }); }
    , "start", 42);
}

test "a qualified packed local accepts a field call returning that type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const rgb: lib.RGB = lib.make(42);
        \\    return rgb.r;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const RGB = packed struct(u16) { r: u8, g: u8 };
        \\pub fn make(x: u8) RGB { return .{ .r = x, .g = 7 }; }
        },
    }, "start", 42);
}

test "generic array results resolve named dimensions like parameters" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const n: usize = 3;
        \\fn map(a: [n]u8, comptime yes: bool) [n]u8 {
        \\    if (yes) return a;
        \\    return @splat(0);
        \\}
        \\export fn start() u8 {
        \\    const result = map(.{ 11, 19, 42 }, true);
        \\    return result[2];
        \\}
    , "start", 42);
}

test "a generic function takes an optional qualified enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("profile.zig");
        \\fn read(p: ?lib.Profile, comptime k: bool) u8 {
        \\    if (!k) return 0;
        \\    return if ((p orelse .a) == .b) 42 else 1;
        \\}
        \\export fn start() u8 { return read(.b, true); }
        },
        .{ .path = "profile.zig", .bytes = "pub const Profile = enum { a, b };" },
    }, "start", 42);
}

test "a guarded block joins tagged switch breaks after the inline prong statements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { x: u8, y: u8 };
        \\const R = struct { u: U };
        \\fn read(r: *const R, skip: bool) u8 {
        \\    const u = r.u;
        \\    const total: u8 = done: {
        \\        const k = skip;
        \\        if (k) break :done 0;
        \\        switch (u) {
        \\            inline .x, .y => |n, t| {
        \\                const delta: u8 = if (t == .x) 2 else 3;
        \\                break :done n + delta;
        \\            },
        \\        }
        \\    };
        \\    return 1 + total;
        \\}
        \\export fn start() u8 {
        \\    return read(&.{ .u = .{ .y = 37 } }, false) + read(&.{ .u = .{ .x = 5 } }, true);
        \\}
    , "start", 42);
}

test "an imported record constant aliases a sibling in its declaring namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u16 { return lib.read(lib.Options.default); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Options = struct {
        \\    a: u16, b: u16,
        \\    pub const standard: Options = .{ .a = 6, .b = 7 };
        \\    pub const default = standard;
        \\};
        \\pub fn read(o: Options) u16 { return o.a * o.b; }
        },
    }, "start", 42);
}

test "a pointer argument gives an anonymous union literal its storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { x: u8, y: u32 };
        \\fn read(u: *const U) u32 { return u.y; }
        \\export fn start() u32 { return read(&.{ .y = 42 }); }
    , "start", 42);
}

test "a runtime union parameter snapshots its packed payload into a record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct { lo: u8, hi: u8 };
        \\const U = union(enum) { x: P, y: u8 };
        \\const R = struct { item: U };
        \\fn set(r: *R, u: U) void { r.* = .{ .item = u }; }
        \\export fn start() u8 {
        \\    var r: R = undefined;
        \\    set(&r, .{ .x = .{ .lo = 7, .hi = 42 } });
        \\    return r.item.x.hi;
        \\}
    , "start", 42);
}

test "a local method calls through a captured file import" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\export fn start() u32 {
        \\    const Context = @import("context.zig");
        \\    const Runner = struct { fn run() u32 { return Context.init(42); } };
        \\    return Runner.run();
        \\}
        },
        .{ .path = "context.zig", .bytes = "pub fn init(n: u32) u32 { return n; }" },
    }, "start", 42);
}

test "local optional payload permits a nonborrowing union beside a slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const File = struct { data: []const u8, num: union(enum) { single, many: u32 } };
        \\const C = struct { f: ?struct { file: File, index: u32 } };
        \\export fn start() u32 {
        \\    var c = C{ .f = .{ .file = .{ .data = "x", .num = .single }, .index = 42 } };
        \\    _ = &c;
        \\    return c.f.?.index;
        \\}
    , "start", 42);
}

test "switch prongs call methods returning the imported factory result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const In = struct { u: union(enum) { n: u32, p: void } };
        \\fn get(b: In) u32 {
        \\    const r: lib.R = switch (b.u) { .p => lib.R.make(2), .n => |v| lib.R.make(v) };
        \\    return r.n;
        \\}
        \\export fn start() u32 { return get(.{ .u = .p }) + get(.{ .u = .{ .n = 40 } }); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const R = Make(u32);
        \\fn Make(comptime T: type) type {
        \\    return struct { n: T, pub fn make(x: T) @This() { return .{ .n = x }; } };
        \\}
        },
    }, "start", 42);
}

test "a switch initializes a tagged field borrowing a local on one edge" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u32 };
        \\const U = union(enum) { n: u32, p: *R };
        \\const Box = struct { u: U };
        \\const In = struct { u: union(enum) { n: u32, p: void } };
        \\fn get(b: In) u32 {
        \\    var r = R{ .n = 40 };
        \\    const box: Box = .{ .u = switch (b.u) { .p => .{ .p = &r }, .n => |v| .{ .n = v } } };
        \\    return switch (box.u) { .p => |p| p.n, .n => |n| n };
        \\}
        \\export fn start() u32 { return get(.{ .u = .p }) + get(.{ .u = .{ .n = 2 } }); }
    , "start", 42);
}

test "an inline tagged union in an array record resolves named union payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = union(enum) { n: u8, empty };
        \\export fn start() u8 {
        \\    const cases = [_]struct { source: union(enum) { item: P, empty: void }, x: u4 }{
        \\        .{ .source = .{ .item = .{ .n = 40 } }, .x = 2 },
        \\    };
        \\    for (cases) |c| return c.source.item.n + c.x;
        \\    return 0;
        \\}
    , "start", 42);
}

test "a typed break supplies a record call after a fallible binding" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u32 };
        \\fn make(x: u32) R { return .{ .n = x }; }
        \\fn read() !u32 { return 42; }
        \\fn get() !u32 {
        \\    const r: R = blk: {
        \\        const x = try read();
        \\        break :blk make(x);
        \\    };
        \\    return r.n;
        \\}
        \\export fn start() u32 { return get() catch 0; }
    , "start", 42);
}

test "a tagged field switch runs a guard before breaking with a scalar" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const F = struct { kind: union(enum) { one, many: u32 } };
        \\fn get(f: *const F, i: u32) !u32 {
        \\    const n: u32 = switch (f.kind) {
        \\        .one => single: {
        \\            if (i != 0) { return error.Range; }
        \\            break :single 0;
        \\        },
        \\        .many => |len| multi: {
        \\            if (i >= len) { return error.Range; }
        \\            break :multi i + 1;
        \\        },
        \\    };
        \\    return n;
        \\}
        \\export fn start() u32 {
        \\    const a = get(&.{ .kind = .one }, 1) catch 10;
        \\    const b = get(&.{ .kind = .{ .many = 32 } }, 31) catch 0;
        \\    return a + b;
        \\}
    , "start", 42);
}

test "a labeled prong breaks with a nested switch initializing the return slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { a, b, c };
        \\const R = union(enum) { a: u8, b: u8, c: u8 };
        \\fn make(m: Mode, x: u8) !R {
        \\    return switch (m) {
        \\        .a => .{ .a = x },
        \\        .b, .c => blk: {
        \\            const y = x + 1;
        \\            break :blk switch (m) { .b => .{ .b = y }, .c => .{ .c = y + 1 }, else => unreachable };
        \\        },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const b = make(.b, 19) catch return 0;
        \\    const c = make(.c, 20) catch return 0;
        \\    return b.b + c.c;
        \\}
    , "start", 42);
}

test "a union payload can unwrap a record containing a caller's slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { data: []u8 };
        \\const U = union(enum) { item: Item, empty };
        \\fn make(v: ?Item) U { return .{ .item = v.? }; }
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 2, 40 };
        \\    const u = make(.{ .data = &buf });
        \\    return u.item.data[0] + u.item.data[1];
        \\}
    , "start", 42);
}

test "a switch returning through the result pointer runs errdefer only on failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: usize };
        \\fn run(k: u8, n: *u8) error{Bad}!U {
        \\    defer n.* += 1;
        \\    errdefer n.* += 2;
        \\    return switch (k) { 0 => .{ .a = 38 }, 1 => .{ .b = 2 }, else => error.Bad };
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    const u = run(0, &n) catch return 0;
        \\    _ = run(2, &n) catch return u.a + n;
        \\    return 0;
        \\}
    , "start", 42);
}

test "a mutable optional snapshots nested records while keeping their slice writable" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Inner = struct { data: []u8 };
        \\const State = struct { inner: Inner, n: ?struct { x: u8 } = null };
        \\fn get(ok: bool, bytes: []u8) u8 {
        \\    var s: ?State = if (ok) blk: {
        \\        const v: State = .{ .inner = .{ .data = bytes } };
        \\        break :blk v;
        \\    } else null;
        \\    if (s) |*p| { p.inner.data[0] += 2; return p.inner.data[0]; }
        \\    return 0;
        \\}
        \\export fn start() u8 { var bytes = [_]u8{40}; return get(false, &bytes) + get(true, &bytes); }
    , "start", 42);
}

test "a projected union pointer calls methods in its declaring file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const U = @import("union.zig").U;
        \\const State = struct {
        \\    n: @import("union.zig").Other, u: *U,
        \\    fn init(u: *U) !State { return .{ .n = .{ .x = 0 }, .u = u }; }
        \\    fn run(self: *State) void { self.u.set(); }
        \\};
        \\export fn start() u8 {
        \\    var u: U = .{ .b = 0 };
        \\    var s: State = State.init(&u) catch return 0;
        \\    s.run();
        \\    return u.a;
        \\}
        },
        .{ .path = "union.zig", .bytes =
        \\pub const U = union(enum) { a: u8, b: usize, pub fn set(self: *U) void { self.* = .{ .a = 42 }; } };
        \\pub const Other = struct { x: u8 };
        },
    }, "start", 42);
}

test "a tagged default initializes a record containing a second union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pixel = packed struct { a: u8, b: u8 };
        \\const Color = union(enum) { rgb: Pixel, none };
        \\const Opaque = struct { color: Color };
        \\const Pattern = union(enum) { none, solid: Opaque };
        \\const State = struct { pat: Pattern = .{ .solid = .{ .color = .{ .rgb = .{ .a = 40, .b = 2 } } } }, n: u8 };
        \\fn make() State { return .{ .n = 1 }; }
        \\export fn start() u8 { const s = make(); return s.pat.solid.color.rgb.a + s.pat.solid.color.rgb.b; }
    , "start", 42);
}

test "a by-value optional field read snapshots nested borrowed records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Inner = struct { bytes: []const u8 };
        \\const State = struct { item: ?struct { inner: Inner, n: u8 } };
        \\fn read(s: *State) u8 {
        \\    const v = s.item orelse return 0;
        \\    return v.inner.bytes[0] + v.n;
        \\}
        \\export fn start() u8 {
        \\    var s: State = .{ .item = .{ .inner = .{ .bytes = "(" }, .n = 2 } };
        \\    var empty: State = .{ .item = null };
        \\    return read(&s) + read(&empty);
        \\}
    , "start", 42);
}

test "assigning a fallible union through a pointer leaves it intact on error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: usize };
        \\fn make(ok: bool) error{Bad}!U { if (!ok) return error.Bad; return .{ .a = 42 }; }
        \\fn set(p: *U, ok: bool) error{Bad}!void { p.* = try make(ok); }
        \\export fn start() u8 {
        \\    var u: U = .{ .b = 0 };
        \\    set(&u, true) catch return 0;
        \\    set(&u, false) catch return u.a;
        \\    return 0;
        \\}
    , "start", 42);
}

test "aligned byte storage casts to a generic union pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const K = enum { a, b };
        \\const U = union(K) { a: u8, b: usize };
        \\fn view(comptime T: type, bytes: [*]u8) error{Bad}!*align(@alignOf(T)) T {
        \\    const ptr: *align(@alignOf(T)) T = @ptrCast(@alignCast(bytes));
        \\    return ptr;
        \\}
        \\export fn start() u8 {
        \\    var storage: [32]u8 align(8) = undefined;
        \\    const ptr = view(U, &storage) catch return 0;
        \\    ptr.* = .{ .a = 42 };
        \\    return ptr.a;
        \\}
    , "start", 42);
}

test "aligned bytes cast to a union child reflected from a pointer field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u8, next: *U };
        \\fn read(comptime T: type, bytes: [*]align(8) u8) u8 {
        \\    const item: *align(@alignOf(T)) T = @ptrCast(bytes);
        \\    item.* = .{ .n = 42 };
        \\    return item.n;
        \\}
        \\const Row = struct { p: *U };
        \\fn run(comptime T: type) u8 {
        \\    var bytes: [32]u8 align(8) = undefined;
        \\    inline for (@typeInfo(T).@"struct".field_types) |F| return read(@typeInfo(F).pointer.child, &bytes);
        \\    return 0;
        \\}
        \\export fn start() u8 { return run(Row); }
    , "start", 42);
}

test "an explicit pointer child annotation accepts the matching reflected result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u8, next: *U };
        \\const Row = struct { p: *U };
        \\fn make(comptime T: type, bytes: [*]align(8) u8) error{Bad}!*T {
        \\    const item: *align(@alignOf(T)) T = @ptrCast(bytes);
        \\    return item;
        \\}
        \\fn read(comptime P: type, bytes: [*]align(8) u8) !u8 {
        \\    const info = @typeInfo(P).pointer;
        \\    const x: *info.child = try make(info.child, bytes);
        \\    x.* = .{ .n = 42 };
        \\    return x.n;
        \\}
        \\fn run(comptime T: type) u8 {
        \\    var bytes: [32]u8 align(8) = undefined;
        \\    inline for (@typeInfo(T).@"struct".field_types) |F| return read(F, &bytes) catch 1;
        \\    return 0;
        \\}
        \\export fn start() u8 { return run(Row); }
    , "start", 42);
}

test "generic pointer result evaluates alignment with the union argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const K = enum { a, b };
        \\const U = union(K) { a: u8, b: usize };
        \\fn fail(comptime T: type) error{Missing}!*align(@alignOf(T)) T { return error.Missing; }
        \\export fn start() u8 { _ = fail(U) catch return 42; return 0; }
    , "start", 42);
}

test "an inline union field uses the enclosing record's tag enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = struct {
        \\    const Kind = enum { empty, count };
        \\    item: union(Kind) { empty: void, count: u32 },
        \\    n: u8,
        \\};
        \\fn get(s: State) u8 { return s.n; }
        \\export fn start() u8 { return get(.{ .item = .empty, .n = 42 }); }
    , "start", 42);
}

test "a record's tagged field accepts a payload nested in an imported union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const U = @import("choice.zig").U;
        \\const Source = union(enum) { value: U.Args, empty };
        \\const State = struct { src: Source, n: u8 };
        \\fn get(s: State) u8 { return s.n; }
        \\export fn start() u8 { return get(.{ .src = .empty, .n = 42 }); }
        },
        .{ .path = "choice.zig", .bytes =
        \\pub const U = union(enum) {
        \\    pub const Args = union(enum) { x: u32, none };
        \\    y: u8, z: void,
        \\};
        },
    }, "start", 42);
}

test "a nested record copies a known union with a packed payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct { a: u8, b: u8 };
        \\const U = union(enum) { p: P, b: u8 };
        \\const R = struct { pixel: U };
        \\const Outer = union(enum) { r: R, n: u8 };
        \\export fn start() u8 {
        \\    const px: U = .{ .p = .{ .a = 40, .b = 2 } };
        \\    const pt: Outer = .{ .r = .{ .pixel = px } };
        \\    return pt.r.pixel.p.a + pt.r.pixel.p.b;
        \\}
    , "start", 42);
}

test "packed switch result accepts a capture, call or literal" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const K = enum { a, b, c, d };
        \\const P = packed struct { x: u8 };
        \\const U = union(K) { a: P, b: u8, c: u8, d: u8 };
        \\fn make(x: u8) P { return .{ .x = x }; }
        \\fn get(u: U) P { return switch (u) { .a => |p| p, .b => |x| make(x), inline .c, .d => .{ .x = 3 } }; }
        \\fn input() U { return .{ .b = 42 }; }
        \\export fn start() u8 { return get(input()).x; }
    , "start", 42);
}

test "return switch forwards a void method on a mutable union capture" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = struct { x: u8, fn set(self: *P, v: u8) void { self.x = v; } };
        \\const U = union(enum) {
        \\    a: P, b: P,
        \\    fn put(self: *U, v: u8) void { return switch (self.*) { inline else => |*p| p.set(v) }; }
        \\};
        \\export fn start() u8 { var u: U = .{ .b = .{ .x = 0 } }; u.put(42); return u.b.x; }
    , "start", 42);
}

test "union payload method borrows a factory slice of packed elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum { a, b };
        \\const P = packed struct { x: u8 };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        data: []T,
        \\        fn read(self: *const Box(T)) u8 { return self.data[0].x; }
        \\    };
        \\}
        \\const U = union(Tag) {
        \\    a: Box(P), b: Box(P),
        \\    fn get(u: U) u8 { return switch (u) { inline else => |v| v.read() }; }
        \\};
        \\export fn start() u8 {
        \\    var a = [_]P{.{ .x = 42 }};
        \\    var u: U = .{ .b = .{ .data = &a } };
        \\    _ = &u;
        \\    return u.get();
        \\}
    , "start", 42);
}

test "a factory projects a typed enum constant from its type argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const K = enum { a, b };
        \\const P = packed struct { x: u8, pub const kind: K = .b; };
        \\fn Box(comptime T: type) type { return struct { pub const kind: K = T.kind; x: u8 }; }
        \\const U = union(K) {
        \\    a: Box(P), b: Box(P),
        \\    fn get(u: U) K { return switch (u) { inline else => |v| @TypeOf(v).kind }; }
        \\};
        \\export fn start() u8 {
        \\    var u: U = .{ .a = .{ .x = 42 } };
        \\    _ = &u;
        \\    return if (u.get() == .b) 42 else 1;
        \\}
    , "start", 42);
}

test "a union switch returns an enum member of each captured payload type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum { a, b };
        \\const K = enum { a, b };
        \\fn Box(comptime k: K) type { return struct { pub const kind: K = k; x: u8 }; }
        \\const U = union(Tag) {
        \\    a: Box(.a), b: Box(.b),
        \\    fn get(u: U) K { return switch (u) { inline else => |x| @TypeOf(x).kind }; }
        \\};
        \\export fn start() u8 {
        \\    var u: U = .{ .b = .{ .x = 42 } };
        \\    _ = &u;
        \\    return if (u.get() == .b) 42 else 1;
        \\}
    , "start", 42);
}

test "a union returned by a method keeps the receiver's borrowed slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct { data: []T, fn wrap(self: Box(T)) U { return .{ .a = self }; } };
        \\}
        \\const K = enum { a, b };
        \\const U = union(K) { a: Box(u8), b: u8 };
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 2, 40 };
        \\    const box: Box(u8) = .{ .data = &bytes };
        \\    const u = box.wrap();
        \\    return u.a.data[0] + u.a.data[1];
        \\}
    , "start", 42);
}

test "a mutable union result keeps a slice inside a factory payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return struct { data: []T }; }
        \\const K = enum { a, b };
        \\const U = union(K) { a: Box(u8), b: u8 };
        \\fn make(data: []u8) error{Bad}!U { return .{ .a = .{ .data = data } }; }
        \\fn clear(u: *U) void { u.* = undefined; }
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 2, 40 };
        \\    var u = make(&bytes) catch return 0;
        \\    defer clear(&u);
        \\    return u.a.data[0] + u.a.data[1];
        \\}
    , "start", 42);
}

test "tagged union payload runs the factory's comptime guard" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    comptime if (@bitSizeOf(T) > 8) @compileError("too wide");
        \\    return struct { x: T };
        \\}
        \\const K = enum { a, b };
        \\const U = union(K) { a: Box(u8), b: u8 };
        \\fn make() error{Bad}!U { return .{ .a = .{ .x = 42 } }; }
        \\export fn start() u8 { const u = make() catch return 0; return u.a.x; }
    , "start", 42);
}

test "imported tagged union sizes record factory payloads in the declaring file" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("choice.zig");
        \\export fn start() usize {
        \\    var x: lib.Choice = undefined;
        \\    _ = &x;
        \\    const a: [8]u8 = @splat(0);
        \\    const b: [@sizeOf(lib.Choice)]u8 = a;
        \\    return b.len;
        \\}
    ;
    const choice =
        \\fn Payload(comptime n: comptime_int) type { return struct { bytes: [n]u8 }; }
        \\pub const Choice = union(enum) { small: Payload(2), large: Payload(count) };
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "choice.zig", .bytes = choice ++ "\nconst count = 7;" },
    };
    const image = try s.compileFiles(&files, "start");
    defer gpa.free(image);
    files[1].bytes = choice ++ "\nconst count = 8;";
    try testing.expectError(error.ArrayLengthMismatch, s.compileFiles(&files, "start"));
}

test "field types retain the specialized record returned by a field factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Block(comptime n: usize) type {
        \\    return struct { bytes: [n]u8 };
        \\}
        \\fn make(comptime T: type) error{Bad}!T {
        \\    const info = @typeInfo(T).@"struct";
        \\    inline for (info.field_types, 0..) |F, i| {
        \\        if (@sizeOf(F) != i + 2) return error.Bad;
        \\    }
        \\    return .{ .a = .{ .bytes = .{ 1, 2 } }, .b = .{ .bytes = .{ 3, 4, 40 } } };
        \\}
        \\export fn start() u8 {
        \\    const out = make(struct { a: Block(2), b: Block(3) }) catch return 1;
        \\    return out.a.bytes[1] + out.b.bytes[2];
        \\}
    , "start", 42);
}

test "type switch extracts the child of an optional field or keeps its type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn width(comptime T: type) u8 {
        \\    var out: T = undefined;
        \\    const Value = switch (@typeInfo(@TypeOf(out.value))) {
        \\        .optional => |opt| opt.child,
        \\        else => @TypeOf(out.value),
        \\    };
        \\    out.value = @as(Value, 1);
        \\    return @bitSizeOf(Value);
        \\}
        \\export fn start() u8 {
        \\    return width(struct { value: ?u8 }) + width(struct { value: u16 }) + 18;
        \\}
    , "start", 42);
}

test "tagged parameter carries a slice of records" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Entry = extern struct { base: [*]u8, len: usize };
        \\const Input = union(enum) { bytes: []u8, entries: []const Entry };
        \\fn read(input: Input) usize {
        \\    return switch (input) { .bytes => |b| b.len, .entries => |e| e[1].len + e.len };
        \\}
        \\export fn start() usize {
        \\    var data: [13]u8 = @splat(3);
        \\    var items = [_]
    ;
    const tail =
        \\{ .{ .base = &data, .len = 4 }, .{ .base = &data, .len = 9 } };
        \\    return read(.{ .entries = items[0..] });
        \\}
    ;
    try tests.checkSource(&s, source ++ "Entry" ++ tail, "start", 11);
    const other = "const Other = extern struct { base: [*]u8, len: usize };";
    try testing.expectError(error.TypeMismatch, s.begin(other ++ source ++ "Other" ++ tail, "start"));
}

test "generic return fields preserve signed comptime integers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn change(comptime T: type, comptime a: T, comptime b: T) struct { delta: T, total: T } {
        \\    var n = a;
        \\    n -= b;
        \\    return .{ .total = a + b, .delta = n };
        \\}
        \\fn sample(comptime T: type, comptime n: T) struct { count: T, limit: comptime_int } {
        \\    return .{ .count = n, .limit = 1 << 80 };
        \\}
        \\export fn start() u8 {
        \\    const down = change(comptime_int, 3, 10);
        \\    const up = change(comptime_int, 19, 4);
        \\    const mixed = sample(i16, -23);
        \\    const fixed = change(i32, 6, 8);
        \\    if (down.delta != -7 or down.total != 13) return 1;
        \\    if (up.delta != 15 or up.total != 23) return 2;
        \\    if (mixed.count != -23 or mixed.limit != 1208925819614629174706176) return 3;
        \\    if (fixed.delta != -2 or fixed.total != 14) return 4;
        \\    return 0;
        \\}
    , "start", 0);
}

test "captured nominal type selects inferred arithmetic after a sibling edit" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Layout(comptime T: anytype) type {
        \\    comptime if (T.count == 0) @compileError("empty");
        \\    return struct { pub const size = T.count; };
        \\}
        \\const Result = Layout(Ns.Page);
        \\export fn start() usize { const R = Result; return R.size; }
        \\const Ns = struct {
        \\    pub const Page = struct {
        \\        pub const count = (width - 9) / 4;
        \\        const width: usize =
    ;
    try tests.checkSource(&s, source ++ "37; }; };", "start", 7);
    try tests.checkSource(&s, source ++ "81; }; };", "start", 18);
}

test "captured record field uses a sibling alias to an imported specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Page = struct {
        \\    const Item = @import("row.zig").Item;
        \\    row: Item,
        \\    count: u8,
        \\};
        \\fn Wrap(comptime T: type) type {
        \\    return struct {
        \\        pub fn fill(v: u16) !T {
        \\            if (v == 0) return error.Empty;
        \\            return .{ .row = .{ .value = v }, .count = 4 };
        \\        }
        \\    };
        \\}
        \\const A = Wrap(Page);
        \\export fn start() u16 { const a = A.fill(300) catch return 1; return a.row.value + a.count; }
        },
        .{ .path = "row.zig", .bytes =
        \\fn Row(comptime U: type) type { return struct { value: U }; }
        \\pub const Item = Row(u16);
        },
    }, "start", 304);
}

test "nested error union uses the enclosing specialization's array length" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Page(comptime n: usize) type {
        \\    return struct {
        \\        const width = n + 1;
        \\        pub const Writer = struct {
        \\            pub fn fill(v: u8) ![width]u8 {
        \\                if (v == 0) return error.Empty;
        \\                return @splat(v);
        \\            }
        \\        };
        \\    };
        \\}
        \\const A = Page(2);
        \\const B = Page(4);
        \\export fn start() usize {
        \\    const a = A.Writer.fill(7) catch return 1;
        \\    const b = B.Writer.fill(8) catch return 2;
        \\    return a.len * 10 + b.len + a[2] + b[4];
        \\}
    , "start", 50);
}

test "inline tuple supplies the element type of a comptime block array" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u16 {
        \\    var sum: u16 = 0;
        \\    inline for (.{ u8, u16 }) |T| {
        \\        const cases = comptime blk: {
        \\            break :blk [_]T{ 1, @bitSizeOf(T) };
        \\        };
        \\        for (cases) |value| sum += value;
        \\    }
        \\    return sum;
        \\}
    , "start", 26);
}

test "inline tuple follows reexported struct namespaces" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    var sum: u8 = 0;
        \\    inline for (.{ lib.Small, lib.Large }) |T| sum += T.value;
        \\    return sum;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\const impl = if (@bitSizeOf(usize) >= 64) @import("impl.zig") else @compileError("narrow");
        \\pub const Small = impl.A;
        \\pub const Large = impl.B;
        },
        .{ .path = "impl.zig", .bytes =
        \\pub const A = struct { pub const value: u8 = 11; };
        \\pub const B = struct { pub const value: u8 = 31; };
        },
    }, "start", 42);
}

test "factory error union carries a record from another specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Row(comptime U: type) type { return struct { value: U }; }
        \\const Item = Row(u8);
        \\fn Page(comptime T: type) type {
        \\    return struct {
        \\        pub fn fill(v: u8) !T {
        \\            if (v == 0) return error.Empty;
        \\            return .{ .value = v };
        \\        }
        \\    };
        \\}
        \\const A = Page(Item);
        \\export fn start() u8 { const a = A.fill(7) catch return 1; return a.value; }
    , "start", 7);
}

test "factory error union returns an array sized by a sibling constant" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Page(comptime n: usize) type {
        \\    return struct {
        \\        const width = n + 1;
        \\        pub fn fill(v: u8) ![width]u8 {
        \\            if (v == 0) return error.Empty;
        \\            return @splat(v);
        \\        }
        \\    };
        \\}
        \\const A = Page(2);
        \\export fn start() usize {
        \\    const a = A.fill(7) catch return 1;
        \\    _ = A.fill(0) catch return a.len + a[2];
        \\    return 2;
        \\}
    , "start", 10);
}

test "array parameter length calls a sibling with a comptime argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Page = struct {
        \\    fn width(n: u8) usize { return @as(usize, n) + 1; }
        \\    fn last(comptime n: u8, data: *const [width(n)]u8) u8 { return data[data.len - 1]; }
        \\};
        \\export fn start() u8 { return Page.last(2, &.{ 1, 2, 7 }) + Page.last(1, &.{ 4, 9 }); }
    , "start", 16);
}

test "nested method returns an array sized by a parent factory constant" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { size: usize };
        \\fn Page(comptime opts: Options) type {
        \\    return struct {
        \\        const width = opts.size + 1;
        \\        pub const Writer = struct {
        \\            pub fn fill(value: u8) [width]u8 { return @splat(value); }
        \\        };
        \\    };
        \\}
        \\const A = Page(.{ .size = 2 });
        \\const B = Page(.{ .size = 4 });
        \\export fn start() usize {
        \\    const a = A.Writer.fill(7);
        \\    const b = B.Writer.fill(9);
        \\    return a.len * 10 + b.len + a[2] + b[4];
        \\}
    , "start", 51);
}

test "factory method indexes a captured integer array" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Shelf(comptime n: u8) type {
        \\    const labels = [_]u5{ 3, 2, 1, 4 };
        \\    return struct {
        \\        pub const length = n;
        \\        pub fn label(index: usize) u5 { return labels[index]; }
        \\    };
        \\}
        \\const A = Shelf(12);
        \\export fn start() u8 { return A.length + A.label(3); }
    , "start", 16);
}

test "factory record field captures a locally specialized type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Buffer(comptime n: usize) type { return struct { data: [n]u8 }; }
        \\fn Page(comptime width: usize) type {
        \\    const Storage = Buffer(width * 2);
        \\    return struct {
        \\        const Self = @This();
        \\        buf: Storage,
        \\        pub fn init() Self { return .{ .buf = .{ .data = @splat(5) } }; }
        \\    };
        \\}
        \\const A = Page(3);
        \\export fn start() usize { const a = A.init(); return a.buf.data.len + a.buf.data[5]; }
    , "start", 11);
}

test "switch arms coerce factory aliases and nested declarations to type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Sized(comptime n: usize) type { return struct { data: [n]u8 }; }
        \\const Small = Sized(3);
        \\const Lib = struct { const Large = struct { value: u64 }; };
        \\fn Select(comptime flag: bool) type {
        \\    return switch (flag) { true => Small, false => Lib.Large };
        \\}
        \\export fn start() u8 { return @sizeOf(Select(true)) * 10 + @sizeOf(Select(false)); }
    , "start", 38);
}

test "a generic local uses its selected declaration for a dot initializer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Lib = struct {
        \\    const Counter = struct {
        \\        const Options = struct {};
        \\        value: u8,
        \\        pub fn init(_: Options) Counter { return .{ .value = 41 }; }
        \\    };
        \\};
        \\fn read(comptime T: type) u8 {
        \\    var counter: T = .init(.{});
        \\    counter.value += 1;
        \\    return counter.value;
        \\}
        \\fn Select(comptime flag: bool) type { return switch (flag) { true => Lib.Counter, false => u8 }; }
        \\export fn start() u8 { const T = Select(true); return read(T); }
    , "start", 42);
}

test "a conditional local selects an imported file's dot initializer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Foo = @import("foo.zig");
        \\fn run(comptime skip: bool, x: u8) u8 {
        \\    var f: if (skip) void else Foo = if (skip) {} else .init(x);
        \\    if (!skip) f.n += 2;
        \\    return if (skip) 3 else f.n;
        \\}
        \\export fn start() u8 { return run(false, 37) + run(true, 9); }
        },
        .{ .path = "foo.zig", .bytes =
        \\n: u8,
        \\pub fn init(n: u8) @This() { return .{ .n = n }; }
        },
    }, "start", 42);
}

test "a slice field defaults to a namespace's anonymous string table" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Config = union(enum) { pub const keys = &.{ "ab", "cdef" }; };
        \\const Options = struct { keys: []const []const u8 = Config.keys };
        \\noinline fn check(o: Options) u8 {
        \\    return if (o.keys.len == 2 and o.keys[0][1] == 'b' and o.keys[1][2] == 'e') 42 else 0;
        \\}
        \\export fn start() u8 { return check(.{}); }
    , "start", 42);
    const prefix =
        \\pub const Options = struct { keys: []const []const u8 };
        \\pub noinline fn check(o: Options) u8 { return o.keys[1][0]; }
        \\pub const Config = union(enum) { pub const keys = &.{ "abc",
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() u8 { return api.check(.{ .keys = api.Config.keys }); }
        },
        .{ .path = "api.zig", .bytes = prefix ++ "\"*\" }; };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = prefix ++ "\"!\" }; };";
    try tests.checkFiles(&s, &files, "start", 33);
}

test "method parameter alias resolves a nested record outside the method namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Data = struct {
        \\    const Entry = struct { const Range = struct { start: u8, end: u8 }; };
        \\};
        \\const View = struct {
        \\    const Range = Data.Entry.Range;
        \\    bytes: []const u8,
        \\    fn get(v: View, r: Range) []const u8 { return v.bytes[r.start..r.end]; }
        \\};
        \\export fn start() u8 {
        \\    const v = View{ .bytes = "a*b" };
        \\    return v.get(.{ .start = 1, .end = 2 })[0];
        \\}
    , "start", 42);
}

test "addressed type switches distinguish selected declarations and accept runtime elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    const types =
        \\const Lib = struct {
        \\    const A = struct { x: u8 };
        \\    const B = struct { x: u8 };
        \\};
        \\fn Select(comptime flag: bool) type { return switch (flag) { true => Lib.A, false => Lib.B }; }
    ;
    try tests.checkSource(&s, types ++
        \\fn bytes(comptime T: type) []const u8 {
        \\    const b: []const u8 = &switch (T) { Lib.A => .{ 2, 15 }, Lib.B => .{ 3, 6, 27 }, else => unreachable };
        \\    return b;
        \\}
        \\export fn start() u8 {
        \\    const A = Select(true);
        \\    const B = Select(false);
        \\    const a = bytes(A);
        \\    const b = bytes(B);
        \\    return a[1] + b[2];
        \\}
    , "start", 42);
    s.gpa.free(try s.compile(types ++
        \\fn bytes(comptime T: type, x: u8) []const u8 {
        \\    const b: []const u8 = &switch (T) { Lib.A => .{ 2, x }, else => unreachable };
        \\    return b;
        \\}
        \\export fn start() u8 { const A = Select(true); return bytes(A, 42)[1]; }
    , "start"));
}

test "local array length reads a constant from a file factory alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { size: usize };
        \\fn Page(comptime opts: Options) type {
        \\    return struct { pub const width = opts.size + 1; };
        \\}
        \\const A = Page(.{ .size = 2 });
        \\export fn start() usize {
        \\    var buf: [A.width]u8 = undefined;
        \\    @memset(&buf, 4);
        \\    return buf.len + buf[2];
        \\}
    , "start", 7);
}

test "nested method returns a sibling record specialized by its parent" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Page(comptime n: u8) type {
        \\    return struct {
        \\        pub const Row = struct { bytes: [n]u8 };
        \\        pub const Reader = struct {
        \\            pub fn read() Row { return .{ .bytes = @splat(9) }; }
        \\        };
        \\    };
        \\}
        \\const A = Page(3);
        \\export fn start() u8 { const a = A.Reader.read(); return a.bytes[2]; }
    , "start", 9);
}

test "factory method copies a sibling record constant across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Page(comptime n: u8) type {
        \\    return struct {
        \\        fn read() Row {
        \\            var row: Row = Row.initial;
        \\            row.bytes[1] = n;
        \\            return row;
        \\        }
        \\    };
        \\}
        \\const A = Page(3);
        \\export fn start() u8 { const r = A.read(); return r.bytes[0] + r.bytes[1]; }
        \\const width = 4;
        \\const Row = struct {
        \\    bytes: [width]u8,
        \\    const initial: Row = .{ .bytes = @splat(
    ;
    try tests.checkSource(&s, source ++ "7) }; };", "start", 10);
    try tests.checkSource(&s, source ++ "16) }; };", "start", 19);
}

test "nested method reads and calls through a sibling factory alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Cell(comptime n: u8) type { return struct {
        \\    pub const width = n;
        \\    pub fn read() u8 { return n + 1; }
        \\}; }
        \\const Options = struct { size: u8 };
        \\fn Page(comptime opts: Options) type {
        \\    return struct {
        \\        const Entry = Cell(opts.size);
        \\        pub const Reader = struct {
        \\            pub fn read() u8 { return Entry.width + Entry.read(); }
        \\        };
        \\    };
        \\}
        \\const A = Page(.{ .size = 3 });
        \\export fn start() u8 { return A.Reader.read(); }
    , "start", 7);
}

test "nested factory method calls a sibling of the factory across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Text = Outer.Buffer(2);
        \\export fn start() u8 { return Text.measure("hello"); }
        \\const Outer = struct {
        \\    fn Buffer(comptime extra: u8) type {
        \\        return struct {
        \\            fn measure(input: []const u8) u8 {
        \\                return Codec.size(input.len) + extra;
        \\            }
        \\        };
        \\    }
        \\    const Codec = struct {
        \\        fn size(n: usize) u8 { return @as(u8, @intCast(n)) *
    ;
    try tests.checkSource(&s, source ++ " 2; } }; };", "start", 12);
    try tests.checkSource(&s, source ++ " 3; } }; };", "start", 17);
    try testing.expect(s.committed.?.reused != 0);
}

test "nested factory method uses its own record and a sibling namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Page(comptime n: u8) type {
        \\    return struct {
        \\        const Cell = struct {
        \\            pub fn read() u8 { return n; }
        \\        };
        \\        pub const Reader = struct {
        \\            value: u8,
        \\            pub fn read() u8 {
        \\                var r: Reader = undefined;
        \\                r.value = Cell.read();
        \\                return r.value;
        \\            }
        \\        };
        \\    };
        \\}
        \\const A = Page(13);
        \\export fn start() u8 { return A.Reader.read(); }
    , "start", 13);
}

test "nested method array parameter captures a parent factory constant" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { size: usize };
        \\fn Page(comptime opts: Options) type {
        \\    return struct {
        \\        const width = opts.size + 1;
        \\        pub const Reader = struct {
        \\            pub fn read(data: *const [width]u8) u8 { return data[data.len - 1]; }
        \\        };
        \\    };
        \\}
        \\const A = Page(.{ .size = 2 });
        \\const B = Page(.{ .size = 1 });
        \\export fn start() u8 { return A.Reader.read(&.{1,2,3}) + B.Reader.read(&.{4,5}); }
    , "start", 8);
}

test "factory result dimensions follow declared and specialized type options" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { Schema: type };
        \\const Rows = struct { pub const width = 3; };
        \\fn Grid(comptime n: usize) type { return struct { pub const width = n; }; }
        \\const Wide = Grid(5);
        \\fn Page(comptime opts: Options) type {
        \\    return struct {
        \\        pub fn read() !struct { bytes: [opts.Schema.width]u8 } {
        \\            return .{ .bytes = @splat(9) };
        \\        }
        \\    };
        \\}
        \\const A = Page(.{ .Schema = Rows });
        \\const B = Page(.{ .Schema = Wide });
        \\export fn start() usize {
        \\    const a = A.read() catch unreachable;
        \\    const b = B.read() catch unreachable;
        \\    return a.bytes.len * 10 + b.bytes.len;
        \\}
    , "start", 35);
}

test "factory array field calls another factory for its element type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Tile(comptime n: u8) type { return struct { bytes: [n]u8 }; }
        \\fn Sheet(comptime n: u8) type {
        \\    return struct { tiles: [n]Tile(n) };
        \\}
        \\const Small = Sheet(2);
        \\const Big = Sheet(3);
        \\export fn start() usize { return @sizeOf(Small) * 10 + @sizeOf(Big); }
    , "start", 49);
}

test "nested factory field uses a sibling factory call with captured arguments" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Cell(comptime width: usize) type { return struct { ns: [width]u8 }; }
        \\const Options = struct { size: usize };
        \\fn Page(comptime opts: Options) type {
        \\    return struct {
        \\        const Entry = Cell(opts.size);
        \\        pub const Reader = struct {
        \\            cell: Entry,
        \\            pub fn init() !Reader { return .{ .cell = .{ .ns = @splat(7) } }; }
        \\        };
        \\    };
        \\}
        \\const A = Page(.{ .size = 3 });
        \\export fn start() u8 { const a = A.Reader.init() catch unreachable; return a.cell.ns[2]; }
    , "start", 7);
}

test "anonymous factory result selects a nested record through a type option" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct { pub const Row = struct { n: T }; };
        \\}
        \\const Options = struct { Schema: type };
        \\fn Page(comptime opts: Options) type {
        \\    return struct {
        \\        pub fn read() !struct { row: opts.Schema.Row } {
        \\            return .{ .row = .{ .n = 6 } };
        \\        }
        \\    };
        \\}
        \\const Rows = Table(u8);
        \\const A = Page(.{ .Schema = Rows });
        \\export fn start() u8 { const a = A.read() catch unreachable; return a.row.n; }
    , "start", 6);
}

test "anonymous method result captures the factory array size" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { size: usize };
        \\fn Page(comptime opts: Options) type {
        \\    return struct {
        \\        pub fn read(data: [opts.size]u8) !struct { bytes: [opts.size]u8 } {
        \\            return .{ .bytes = data };
        \\        }
        \\    };
        \\}
        \\const A = Page(.{ .size = 3 });
        \\const B = Page(.{ .size = 2 });
        \\export fn start() u8 {
        \\    const a = A.read(.{1,2,3}) catch unreachable;
        \\    const b = B.read(.{4,5}) catch unreachable;
        \\    return a.bytes[2] + b.bytes[1];
        \\}
    , "start", 8);
}

test "nested factory method array sizes follow captured options" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { size: usize };
        \\fn Page(comptime opts: Options) type {
        \\    return struct {
        \\        pub const Reader = struct {
        \\            pub fn read(data: [opts.size]u8) u8 { return data[data.len - 1]; }
        \\        };
        \\    };
        \\}
        \\const A = Page(.{ .size = 3 });
        \\const B = Page(.{ .size = 2 });
        \\export fn start() u8 { return A.Reader.read(.{1,2,3}) + B.Reader.read(.{4,5}); }
    , "start", 8);
}

test "nested factory record holds a sibling struct with methods" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { base: u8 };
        \\fn Page(comptime opts: Options) type {
        \\    return struct {
        \\        pub const Cell = struct {
        \\            n: u8,
        \\            pub fn read(self: Cell) u8 { return self.n; }
        \\        };
        \\        pub const Reader = struct {
        \\            cell: Cell,
        \\            pub fn init(data: u8) !Reader { return .{ .cell = .{ .n = data + opts.base } }; }
        \\        };
        \\    };
        \\}
        \\const A = Page(.{ .base = 3 });
        \\export fn start() u8 {
        \\    const a = A.Reader.init(2) catch unreachable;
        \\    return a.cell.n;
        \\}
    , "start", 5);
}

test "nested factory methods return a captured record in an inferred error union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { base: u8 };
        \\fn Page(comptime opts: Options) type {
        \\    return struct {
        \\        pub const Reader = struct {
        \\            n: u8,
        \\            pub fn init(data: u8) !Reader { return .{ .n = data + opts.base }; }
        \\        };
        \\    };
        \\}
        \\const A = Page(.{ .base = 3 });
        \\const B = Page(.{ .base = 2 });
        \\export fn start() u8 {
        \\    const a = A.Reader.init(2) catch unreachable;
        \\    const b = B.Reader.init(7) catch unreachable;
        \\    return a.n * 10 + b.n;
        \\}
    , "start", 59);
}

test "a returned receiver resolves a factory alias in its fallible sibling record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { count: usize };
        \\fn Cells(comptime count: usize) type { return struct { values: [count]u8 }; }
        \\fn Page(comptime opts: Options) type {
        \\    return struct {
        \\        const Data = Cells(opts.count);
        \\        pub const Row = struct { data: Data };
        \\        pub const Reader = struct {
        \\            n: u8,
        \\            pub fn init(n: u8) Reader { return .{ .n = n }; }
        \\            pub fn read(self: Reader) !Row {
        \\                if (self.n == 0) return error.Empty;
        \\                return .{ .data = .{ .values = .{ self.n, 9 } } };
        \\            }
        \\        };
        \\    };
        \\}
        \\const P = Page(.{ .count = 2 });
        \\export fn start() u8 {
        \\    const r = P.Reader.init(7);
        \\    const row = r.read() catch return 1;
        \\    const empty = P.Reader.init(0);
        \\    _ = empty.read() catch return row.data.values[0] + row.data.values[1];
        \\    return 2;
        \\}
    , "start", 16);
}

test "a sibling record field follows a captured namespace alias to a public record" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Source = struct { pub const items = @import("items.zig"); };
        \\fn Store(comptime S: type) type {
        \\    return struct {
        \\        const Catalog = S;
        \\        const Row = struct {
        \\            n: u8,
        \\            fn open(self: Row) error{Empty}!Check {
        \\                return .{ .item = .{ .n = self.n } };
        \\            }
        \\        };
        \\        const Check = struct { item: Catalog.items.Item };
        \\    };
        \\}
        \\const Small = Store(Source);
        \\export fn start() u8 {
        \\    const row = Small.Row{ .n = 42 };
        \\    const check = row.open() catch return 0;
        \\    return check.item.n;
        \\}
    ;
    const item = "const Item = struct { n: u8, pub const limit = 50; };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "items.zig", .bytes = "pub " ++ item },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = item;
    try testing.expectError(error.PrivateFunction, s.compileFiles(&files, "start"));
}

test "a fallible record embeds a unary factory forwarding its captured type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Wrapper = @import("wrap.zig").Wrapper;
        \\const State = struct {
        \\    box: Wrapper(u16),
        \\    fn init(n: u16) !State { return .{ .box = .{ .item = .{ .value = n } } }; }
        \\};
        \\export fn start() u16 {
        \\    const state = State.init(513) catch return 1;
        \\    return state.box.item.value;
        \\}
        },
        .{ .path = "wrap.zig", .bytes =
        \\fn Item(comptime T: type) type { return struct { value: T }; }
        \\pub fn Wrapper(comptime T: type) type { return struct { item: Item(T) }; }
        },
    }, "start", 513);
}

test "a fallible sibling record uses an imported factory alias as a field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const rows = @import("rows.zig");
        \\fn Page(comptime base: u8) type {
        \\    return struct {
        \\        pub const Row = struct { data: rows.Pair };
        \\        pub const Reader = struct {
        \\            n: u8,
        \\            pub fn init(n: u8) Reader { return .{ .n = n }; }
        \\            pub fn read(self: *const Reader) !Row {
        \\                return .{ .data = .{ .values = .{ self.n, base } } };
        \\            }
        \\        };
        \\    };
        \\}
        \\const P = Page(13);
        \\export fn start() u8 {
        \\    const r = P.Reader.init(7);
        \\    const row = r.read() catch return 1;
        \\    return row.data.values[0] + row.data.values[1];
        \\}
        },
        .{ .path = "rows.zig", .bytes =
        \\fn Cells(comptime n: usize) type { return struct { values: [n]u8 }; }
        \\fn Row(comptime n: usize) type { return Cells(n); }
        \\pub const Pair = Row(2);
        },
    }, "start", 20);
}

test "a fallible record result follows a file alias to an imported specialization across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("records.zig");
        \\const Box = lib.Box;
        \\const Store = struct {
        \\    const Reader = struct {
        \\        box: Box,
        \\        const OpenError = error{Missing};
        \\    };
        \\    const Item = struct {
        \\        n: u8,
        \\        fn open(item: Item) Reader.OpenError!Reader {
        \\            if (item.n == 0) return error.Missing;
        \\            return .{ .box = .{ .value = item.n } };
        \\        }
        \\    };
        \\};
        \\export fn start() u8 {
        \\    const item: Store.Item = .{ .n = 42 };
        \\    const reader = item.open() catch return 11;
        \\    return reader.box.value + @sizeOf(Box);
        \\}
    ;
    const factory =
        \\fn Make(comptime a: usize, comptime b: usize) type {
        \\    return struct { value: u8, extra: [a + b]u8 = undefined };
        \\}
        \\pub const Box = Make(
    ;
    inline for (.{ .{ "2", 46 }, .{ "7", 51 } }) |edit| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "records.zig", .bytes = factory ++ edit[0] ++ ", 1);" },
        }, "start", edit[1]);
    }
}

test "nested factory constants select sibling types in the parent specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Config = struct { count: u8 };
        \\fn Table(comptime opts: Config) type {
        \\    return struct {
        \\        const Row = Cells(opts.count);
        \\        pub const View = struct { pub const size = Storage.size; };
        \\        const Storage = struct { const size = Row.size + 5; };
        \\    };
        \\}
        \\fn Cells(comptime count: u8) type { return struct { const size = count * 3; }; }
        \\const Small = Table(.{ .count = 2 });
        \\const Large = Table(.{ .count = 7 });
        \\export fn start() u8 {
        \\    const A = Small;
        \\    const B = Large;
        \\    return A.View.size * 10 + B.View.size;
        \\}
    , "start", 136);
}

test "factory methods distinguish type fields in captured comptime records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const rows = @import("rows.zig");
        \\const Plain = struct { pub const size: u16 = 9; };
        \\const Options = struct { Item: type = rows.Large, Other: type, offset: u16, name: []const u8 };
        \\fn Wrap(comptime opts: Options) type {
        \\    return struct {
        \\        pub fn read() u16 { return opts.Item.size + opts.Other.size + opts.offset + opts.name.len; }
        \\    };
        \\}
        \\const A = Wrap(.{ .Other = Plain, .offset = 4, .name = "abc" });
        \\const B = Wrap(.{ .Item = rows.Small, .Other = Plain, .offset = 4, .name = "abc" });
        \\export fn start() u16 { return A.read() + B.read(); }
        },
        .{ .path = "rows.zig", .bytes =
        \\fn Row(comptime n: u16) type { return struct { pub const size = n; }; }
        \\pub const Large = Row(256);
        \\pub const Small = Row(15);
        },
    }, "start", 303);
}

test "nested factory methods retain the file alias specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const rows = @import("rows.zig");
        \\const Options = struct { Item: type, offset: u16 };
        \\fn Wrap(comptime opts: Options) type {
        \\    return struct {
        \\        pub const Reader = struct {
        \\            pub fn read() u16 { return opts.Item.size + opts.offset; }
        \\        };
        \\    };
        \\}
        \\const A = Wrap(.{ .Item = rows.Large, .offset = 4 });
        \\const B = Wrap(.{ .Item = rows.Small, .offset = 4 });
        \\export fn start() u16 { return A.Reader.read() + B.Reader.read(); }
        },
        .{ .path = "rows.zig", .bytes =
        \\fn Row(comptime n: u16) type { return struct { pub const size = n; }; }
        \\pub const Large = Row(256);
        \\pub const Small = Row(15);
        },
    }, "start", 279);
}

test "an imported factory alias forwards a narrow integer across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const rows =
        \\fn Grid(comptime width: u11, comptime base: u8) type {
        \\    return struct { pub const size = width; pub const extra = base; };
        \\}
        \\fn Rows(comptime width: u11) type { return Grid(width, 31); }
        \\pub const Large = Rows(
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const rows = @import("rows.zig");
        \\export fn start() u16 {
        \\    const A = rows.Large;
        \\    return A.size + A.extra;
        \\}
        },
        .{ .path = "rows.zig", .bytes = rows ++ "256);" },
    };
    try tests.checkFiles(&s, &files, "start", 287);
    files[1].bytes = rows ++ "127);";
    try tests.checkFiles(&s, &files, "start", 158);
}

test "anonymous factory arguments select explicit and default namespace types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Config = struct { name: []const u8, enabled: bool = false, size: u8 };
        \\fn Make(comptime c: Config) type {
        \\    return struct { pub const size = c.size; };
        \\}
        \\const Catalog = struct {
        \\    pub const Small = Make(.{ .name = "small", .enabled = true, .size = 7 });
        \\    pub const Big = Make(.{ .size = 35, .name = "big" });
        \\};
        \\const Options = struct { Item: type = Catalog.Big, offset: u8 };
        \\fn Wrap(comptime opts: Options) type { return opts.Item; }
        \\export fn start() u8 {
        \\    const A = Wrap(.{ .Item = Catalog.Small, .offset = 1 });
        \\    const B = Wrap(.{ .offset = 2 });
        \\    return A.size * 10 + B.size;
        \\}
    , "start", 105);
}

test "a specialized type serves as a factory namespace argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn State(comptime n: u8) type { return struct { const size = n; }; }
        \\fn Config(comptime S: type) type { return struct { const size = S.size; }; }
        \\fn next(x: u8) u8 { return x + 1; }
        \\fn Make(comptime T: type, comptime f: fn (u8) u8) type {
        \\    return struct { fn get() u8 { return f(T.size); } };
        \\}
        \\const api = @This();
        \\const Six = api.State(6);
        \\const Small = Config(Six);
        \\const Box = Make(Small, next);
        \\export fn start() u8 { return Box.get(); }
    , "start", 7);
}

test "integer type width from a fallible comptime call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(comptime T: type, n: T) T { return n + 1; }
        \\fn chunks(comptime T: type, n: T, d: T) !T {
        \\    if (d == 0) return error.Zero;
        \\    return @divCeil(n, d);
        \\}
        \\export fn start() u8 {
        \\    const Word = @Int(.unsigned, @min(chunks(comptime_int, size(usize, 32), 8) catch unreachable, 7) * 8);
        \\    return @bitSizeOf(Word);
        \\}
    , "start", 40);
}

test "an imported function alias supplies a generic callback pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const inc = api.inc;
        \\fn apply(comptime Sig: type, cb: *const Sig) u8 {
        \\    var c: api.Caller = .{ .n = 40 };
        \\    return @intCast(cb(&c, 2) catch return 1);
        \\}
        \\export fn start() u8 { return apply(fn (*api.Caller, u32) api.Err!u32, inc); }
        },
        .{ .path = "api.zig", .bytes =
        \\pub const Caller = struct { n: u8 };
        \\pub const Err = error{Bad};
        \\pub fn inc(c: *Caller, n: u32) Err!u32 { return c.n + n; }
        },
    }, "start", 42);
}

test "a callback field alias preserves its record result" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const F = *const fn ([]const u8) Out;
        \\const Box = struct { f: F, const Out = @This(); };
        \\const box = Box{ .f = get };
        \\const Out = struct { x: u8 };
        \\const Other = struct { x: u8 };
        \\fn read(b: Box) u8 { return b.f("*").x; }
        \\export fn start() u8 { return read(box); }
        \\fn get(v: []const u8)
    ;
    const body = " { return .{ .x = v[0] }; }";
    try tests.checkSource(&s, source ++ " Out" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ " Other" ++ body, "start"));
}

test "undefined peers preserve the array type through a generic call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn compare(a: anytype, b: anytype) u8 {
        \\    const T = @TypeOf(a, b);
        \\    if (@TypeOf(b, undefined, b) != T) return 1;
        \\    return read(a, b);
        \\}
        \\fn read(a: [0]u8, b: [0]u8) u8 { return 42 + a.len + b.len; }
        \\export fn start() u8 { return compare(undefined, [0]u8{}); }
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { _ = @TypeOf(undefined, [0]u8{}, [1]u8{1}); return 0; }", "start"));
}

test "a captured enum slice keeps its identity and length without payload bits" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime T: type, r: T) u8 {
        \\    if (@typeInfo(T).@"struct".field_types[0] != @TypeOf(r.items)) return 1;
        \\    return @intCast(40 + r.items.len);
        \\}
        \\export fn start() u8 {
        \\    const E = enum { a };
        \\    const R = struct { items: []const E, tag: E };
        \\    const r: R = .{ .items = &.{ .a, .a }, .tag = .a };
        \\    return read(R, r);
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    const E = enum { a };
        \\    const F = enum { a };
        \\    const R = struct { items: []const E, tag: E };
        \\    const data = [_]F{ .a, .a };
        \\    const r: R = .{ .items = &data, .tag = .a };
        \\    return @intCast(r.items.len);
        \\}
    , "start"));
}

test "a reified tuple lays out optional, record, tuple and union fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const U = union(enum) { a: u8, b: f64, c: []const u8 };
        \\    const T = @Tuple(&.{ ?bool, struct { n: i32, str: []const u8 }, @Tuple(&.{u8, []const u8}), U });
        \\    return @sizeOf(T);
        \\}
    , "start", 80);
    try tests.checkSource(&s,
        \\fn make(comptime T: type) error{Bad}!T {
        \\    var t: T = undefined;
        \\    t[0].n = 2;
        \\    t[1][0] = 40;
        \\    t[1][1] = 9;
        \\    return t;
        \\}
        \\fn Box(comptime T: type) type { return struct { value: T }; }
        \\fn run(comptime T: type) error{Bad}!u8 {
        \\    var box: Box(T) = undefined;
        \\    box.value = try make(T);
        \\    return box.value[0].n + box.value[1][0];
        \\}
        \\export fn start() u8 {
        \\    const T = @Tuple(&.{ struct { n: u8 }, @Tuple(&.{u8, u8}) });
        \\    return run(T) catch 0;
        \\}
    , "start", 42);
}

test "a reflected nested tuple supplies the type of each indexed store" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime T: type) error{Bad}!T {
        \\    if (T == u8) return 21;
        \\    var t: T = undefined;
        \\    inline for (@typeInfo(T).@"struct".field_types, 0..) |F, i| {
        \\        t[i] = try make(F);
        \\    }
        \\    return t;
        \\}
        \\export fn start() u8 {
        \\    const T = @Tuple(&.{ u8, @Tuple(&.{u8, u8}) });
        \\    const t = make(T) catch return 0;
        \\    return t[0] + t[1][1];
        \\}
    , "start", 42);
}

test "comptime dispatch relocates each callback in an anonymous table" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Table = struct { first: *const fn (u8) u8, second: *const fn (u8) u8 };
        \\const Handle = struct { table: *const Table };
        \\fn inc(n: u8) u8 { return n + 1; }
        \\fn twice(n: u8) u8 { return n * 2; }
        \\fn get() Handle { return .{ .table = &.{ .first = inc, .second = twice } }; }
        \\fn run() u8 { const h = get(); return h.table.second(h.table.first(20)); }
        \\export fn start() u8 { return comptime run(); }
    , "start", 42);
}

test "a factory iterator retains its captured union element type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { number: u8, list: Store };
        \\fn Box(comptime T: type) type { return Storage(T, u8); }
        \\fn Storage(comptime T: type, comptime N: type) type {
        \\    return struct {
        \\        items: []T,
        \\        n: N,
        \\        const Iterator = struct { values: [*]T, len: usize };
        \\        fn iterator(self: @This()) Iterator { return .{ .values = self.items.ptr, .len = self.items.len }; }
        \\    };
        \\}
        \\const Store = Box(Value);
        \\export fn start() u8 {
        \\    var data = [_]Value{ .{ .number = 1 }, .{ .number = 42 } };
        \\    const items: []Value = &data;
        \\    return read(items);
        \\}
        \\fn read(items: anytype) u8 {
        \\    const store = Value{ .list = .{ .items = items, .n = 2 } };
        \\    const it = store.list.iterator();
        \\    return it.values[it.len - 1].number;
        \\}
    , "start", 42);
}

test "a recursive union dispatches nested values to a generic writer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) {
        \\    digit: u8, digits: u8,
        \\    fn emit(v: @This(), writer: anytype) !void {
        \\        switch (v) {
        \\            .digit => |n| writer.code = writer.code * 10 + n,
        \\            .digits => |n| {
        \\                if (n >= 10) try writer.write(Value{ .digits = n / 10 });
        \\                try writer.write(Value{ .digit = n % 10 });
        \\            },
        \\        }
        \\    }
        \\};
        \\const Writer = struct {
        \\    code: u8,
        \\    fn write(w: *@This(), v: anytype) error{Failed}!void { return v.emit(w); }
        \\};
        \\export fn start() u8 {
        \\    var w = Writer{ .code = 0 };
        \\    w.write(Value{ .digits = 142 }) catch return 0;
        \\    return w.code;
        \\}
    , "start", 142);
}

test "recursive consumers pass dependent and inferred union arguments in runtime frames" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const visit = @import("visit.zig").visit;
        \\inline fn check(a: anytype, b: anytype) error{Different}!void {
        \\    const T = @TypeOf(a, b);
        \\    return compare(T, a, b);
        \\}
        \\fn compare(comptime T: type, a: T, b: T) error{Different}!void {
        \\    switch (a) {
        \\        .leaf => if (b != .leaf) return error.Different,
        \\        .next => |n| try check(n.ptr.*, b.next.ptr.*),
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const Tree = struct {
        \\        const Node = union(enum) { leaf: Leaf, next: Link };
        \\        const Leaf = struct {};
        \\        const Link = struct { ptr: *const Node };
        \\    };
        \\    const x = Tree.Node{ .leaf = .{} };
        \\    const a = Tree.Node{ .next = .{ .ptr = &x } };
        \\    check(a, a) catch return 1;
        \\    visit(a, 1) catch return 2;
        \\    check(x, a) catch {
        \\        visit(a, 2) catch return 42;
        \\        return 3;
        \\    };
        \\    return 4;
        \\}
        },
        .{ .path = "visit.zig", .bytes =
        \\pub fn visit(v: anytype, depth: u8) error{Bad}!void {
        \\    switch (v) {
        \\        .leaf => if (depth != 0) return error.Bad,
        \\        .next => |n| try visit(n.ptr.*, depth - 1),
        \\    }
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "reflected pointer alignment survives optional child projection" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const alignment = @import("reflect.zig").alignment;
        \\export fn start() u8 {
        \\    if (alignment(?*align(64) const fn () void) != 64) return 1;
        \\    if (alignment(?*align(16) const fn (u8) u32) != 16) return 2;
        \\    if (alignment(?*const fn () void) != @alignOf(fn () void)) return 3;
        \\    return alignment(?*u32);
        \\}
        },
        .{ .path = "reflect.zig", .bytes =
        \\pub fn alignment(comptime T: type) comptime_int {
        \\    return switch (@typeInfo(T)) {
        \\        .optional => |o| alignment(o.child),
        \\        .pointer => |p| p.attrs.@"align" orelse @alignOf(p.child),
        \\        else => @alignOf(T),
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 4);
}

test "generic reader borrows a local slice of tagged unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = union(enum) { empty, number: u8 };
        \\export fn start() u8 {
        \\    var values = [_]Item{ .{ .number = 19 }, .empty, .{ .number = 23 } };
        \\    const items: []Item = &values;
        \\    return read(items);
        \\}
    ;
    try tests.checkSource(&s, head ++
        \\fn read(items: anytype) u8 {
        \\    var sum: u8 = 0;
        \\    for (items) |item| switch (item) {
        \\        .empty => {},
        \\        .number => |n| sum += n,
        \\    };
        \\    return sum;
        \\}
    , "start", 42);
    try tests.checkSource(&s, head ++
        \\var saved: usize = 0;
        \\fn read(items: anytype) u8 { saved = @intFromPtr(items.ptr); return @intFromBool(saved == @intFromPtr(&items[0])); }
    , "start", 1);
}

test "reflected method prototype retains the declaring union receiver" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) {
        \\    empty, number: u8,
        \\    pub fn emit(_: @This(), _: anytype) !void {}
        \\};
        \\inline fn hasFn(comptime T: type, comptime name: []const u8) bool {
        \\    if (!@hasDecl(T, name)) return false;
        \\    return @typeInfo(@TypeOf(@field(T, name))) == .@"fn";
        \\}
        \\export fn start() u8 {
        \\    if (!hasFn(Item, "emit")) return 1;
        \\    const info = @typeInfo(@TypeOf(Item.emit)).@"fn";
        \\    if (info.param_types[0].? != Item) return 2;
        \\    if (info.param_types[1] != null) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "reflected dispatch finds a generic method on an anonymous declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\fn write(v: anytype) u8 {
        \\    if (@import("check.zig").hasFn(@TypeOf(v), "count")) return v.count(@as(u8, 7));
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    return write(struct {
        \\        n: u8,
        \\        pub fn count(self: @This(), x: anytype) u8 { return self.n + x; }
        \\    }{ .n = 35 });
        \\}
        },
        .{ .path = "check.zig", .bytes =
        \\pub inline fn hasFn(comptime T: type, comptime name: []const u8) bool {
        \\    if (!@hasDecl(T, name)) return false;
        \\    return @typeInfo(@TypeOf(@field(T, name))) == .@"fn";
        \\}
        },
    }, "start", 42);
}

test "nested write follows a pointer in a shallow record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Writer = struct { bytes: []u8, end: usize };
        \\const Storage = union { x: u32, y: u32 };
        \\const Stream = struct { pad: []Storage, writer: *Writer };
        \\const Raw = struct { pad: []u32, writer: *Writer };
        \\fn reset(w: *Stream) void { w.writer.end = 42; }
        \\fn edit(raw: *anyopaque) void {
        \\    const stream: *Stream = @ptrCast(@alignCast(raw));
        \\    reset(stream);
        \\}
        \\export fn start() usize {
        \\    var bytes: [3]u8 = undefined;
        \\    var writer: Writer = .{ .bytes = &bytes, .end = 9 };
        \\    var pad = [_]u32{1};
        \\    var stream: Raw = .{ .pad = &pad, .writer = &writer };
        \\    edit(&stream);
        \\    return writer.end;
        \\}
    , "start", 42);
}

test "field reflection preserves a packed struct captured by a factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = packed struct(u16) { value: u16 };
        \\fn Row(comptime T: type) type { return struct { item: T }; }
        \\export fn start() u8 {
        \\    const Field = @FieldType(Row(Item), "item");
        \\    return 40 + @sizeOf(Field);
        \\}
    , "start", 42);
}

test "nested field queries retain a factory slice child" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Item = struct { id: u16 };
        \\const Row = struct { list: lib.List(u32), records: lib.List(Item) };
        \\fn element(comptime T: type) type {
        \\    return @typeInfo(@FieldType(T, "items")).pointer.child;
        \\}
        \\export fn start() usize {
        \\    const Field = @FieldType(Row, "list");
        \\    const Child = @typeInfo(@FieldType(Field, "items")).pointer.child;
        \\    const E = element(@FieldType(Row, "records"));
        \\    return if (E == Item) @sizeOf(Child) else 0;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\const Mode = enum { special };
        \\pub fn List(comptime T: type) type { return Make(T, null); }
        \\fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        items: Slice,
        \\    };
        \\}
        },
    }, "start", 4);
}

test "reflected field types retain factory arguments across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const lib =
        \\pub const Size = struct {
        \\    n: u8,
        \\    pub fn make(n: u8) Size { return .{ .n = n }; }
        \\};
        \\pub fn Box(comptime size: Size) type {
        \\    return struct { bytes: []const u8, pub fn len(_: @This()) u8 { return size.n; } };
        \\}
    ;
    const head =
        \\const lib = @import("lib.zig");
        \\const Size = lib.Size;
        \\const Row = struct { first: lib.Box(Size.make(3)), second: lib.Box(Size.make(
    ;
    const tail =
        \\)) };
        \\export fn start() u8 {
        \\    const info = @typeInfo(Row).@"struct";
        \\    const A = info.field_types[0];
        \\    const B = info.field_types[1];
        \\    const ByName = @FieldType(Row, "second");
        \\    if (ByName != B) return 2;
        \\    if (A == B) return 0;
        \\    if (info.field_attrs[1].defaultValue(B)) |_| return 1;
        \\    const b = B{ .bytes = "cat" };
        \\    return b.len();
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "8" ++ tail },
        .{ .path = "lib.zig", .bytes = lib },
    };
    try tests.checkFiles(&s, &files, "start", 8);
    files[0].bytes = head ++ "false" ++ tail;
    try testing.expectError(error.UnsupportedExpression, s.beginFiles(&files, "start"));
    try testing.expectEqual(78, s.diagnostic.?.location.column);
    files[0].bytes = head ++ "3" ++ tail;
    try tests.checkFiles(&s, &files, "start", 0);
}

test "reflected optional fields preserve a nested record's identity across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const R = struct {\n    g: ?";
    const tail =
        \\,
        \\    const Other = struct { inner: Inner, const Inner = struct { a: u8 }; };
        \\    const Nested = struct { inner: Inner, const Inner = struct { a: u8 }; };
        \\};
        \\export fn start() u8 {
        \\    const F = @typeInfo(R).@"struct".field_types[0];
        \\    const Child = @typeInfo(F).optional.child;
        \\    return if (Child == R.Nested) 41 else 0;
        \\}
    ;
    try tests.checkSource(&s, head ++ "Nested" ++ tail, "start", 41);
    try testing.expectError(error.Lowering, s.begin(head ++ "Missing" ++ tail, "start"));
    try testing.expectEqual(9, s.diagnostic.?.location.column);
    try tests.checkSource(&s, head ++ "Other" ++ tail, "start", 0);
}

test "reflected dispatch receives optional and defaulted slice fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(v: anytype) usize {
        \\    const info = @typeInfo(@TypeOf(v)).@"struct";
        \\    if (info.field_types[0] != ?[]const u8) return 1;
        \\    if (v.prefix) |prefix| return prefix.len;
        \\    return v.text.len;
        \\}
        \\export fn start() usize {
        \\    const T = struct { prefix: ?[]const u8 = null, text: []const u8 = "abc" };
        \\    return size(T{}) + size(T{ .prefix = "0123456789" }) * 4;
        \\}
    , "start", 43);
}

test "reflected dispatch breaks past a braced exhaustion return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u8) { a = 8, long = 10, _ };
        \\fn size(v: E) u8 {
        \\    inline for (@typeInfo(E).@"enum".field_names) |name| {
        \\        if (v == @field(E, name)) break;
        \\    } else {
        \\        return @backingInt(v);
        \\    }
        \\    return @intCast(@tagName(v).len);
        \\}
        \\export fn start() u8 { return size(.a) + size(.long) + size(@fromBackingInt(37)); }
    , "start", 42);
}

test "bit casts into packed factory fields use the full carrier and field offset" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Bits(comptime n: u16) type {
        \\    return packed struct(Mask) { const Mask = @Int(.unsigned, n); mask: Mask };
        \\}
        \\const Row = struct { a: Bits(32), b: Bits(128), c: u32 };
        \\fn read(x: u128, y: u32) u8 {
        \\    var r: Row = undefined;
        \\    r.c = 2;
        \\    r.a = @bitCast(y);
        \\    r.b = @bitCast(x);
        \\    if (r.b.mask != 0x12345678abcdef000000000000000027) return 4;
        \\    return @intCast(r.a.mask + r.c + @as(u8, @truncate(r.b.mask)));
        \\}
        \\export fn start() u8 { return read(0x12345678abcdef000000000000000027, 1); }
    , "start", 42);
}

test "an inline type switch assigns a reflected field through a labeled break" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Span = struct { start: u32, len: u32 };
        \\const Row = struct { a: u32, b: Span, c: u32 };
        \\fn decode(comptime T: type, items: []const u32) T {
        \\    var result: T = undefined;
        \\    var i: u32 = 0;
        \\    const info = @typeInfo(T).@"struct";
        \\    inline for (info.field_names, info.field_types) |name, Field| {
        \\        const item = items[i];
        \\        i += 1;
        \\        @field(result, name) = switch (Field) {
        \\            u32, i32 => @bitCast(item),
        \\            Span => blk: {
        \\                defer i += 1;
        \\                break :blk .{ .start = item, .len = items[i] };
        \\            },
        \\            else => @compileError("unexpected"),
        \\        };
        \\    }
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    const p = decode(Row, &.{ 17, 4, 10, 42 });
        \\    if (p.a != 17 or p.b.start != 4 or p.b.len != 10) return 1;
        \\    return @intCast(p.c);
        \\}
    , "start", 42);
}

test "reflected dispatch on a forwarded tuple with a slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(v: anytype) usize {
        \\    const info = @typeInfo(@TypeOf(v)).@"struct";
        \\    var sum: usize = 0;
        \\    inline for (info.field_names, info.field_types) |name, T| {
        \\        if (T == usize) sum += @field(v, name) else sum += @field(v, name).len;
        \\    }
        \\    return sum;
        \\}
        \\fn pass(v: anytype) usize { return size(v); }
        \\export fn start() usize {
        \\    const T = struct { []const u8, usize };
        \\    return pass(T{ "abc", 39 });
        \\}
    , "start", 42);
}

test "reflected undefined array and scalar defaults through aligned field pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { buf: [4]u8 = undefined, n: u8 = 3, required: u8 };
        \\fn read(comptime T: type, x: u8) u8 {
        \\    const info = @typeInfo(T).@"struct";
        \\    if (info.field_attrs[2].default_value_ptr != null) return 1;
        \\    if (info.field_attrs[0].default_value_ptr) |ptr| {
        \\        const A = info.field_types[0];
        \\        var buf = @as(*align(1) const A, @ptrCast(ptr)).*;
        \\        buf[2] = x;
        \\        if (info.field_attrs[1].default_value_ptr) |scalar| {
        \\            const N = info.field_types[1];
        \\            return buf[2] + @as(*align(1) const N, @ptrCast(scalar)).*;
        \\        }
        \\    }
        \\    return 2;
        \\}
        \\export fn start() u8 { return read(R, 39); }
    , "start", 42);
}

test "reflected nested record default follows field names rather than initializer order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { pair: struct { a: u8, b: u16 } = .{ .b = 513, .a = 3 } };
        \\export fn start() u16 {
        \\    const info = @typeInfo(S).@"struct";
        \\    if (info.field_attrs[0].default_value_ptr) |ptr| {
        \\        const default: *const info.field_types[0] = @ptrCast(@alignCast(ptr));
        \\        return default.*.b - default.*.a;
        \\    }
        \\    return 1;
        \\}
    , "start", 510);
}

test "reflected nested tuple field retains its schema and default" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { pair: struct { u8, u16 } = .{ 3, 513 } };
        \\export fn start() u16 {
        \\    const info = @typeInfo(S).@"struct";
        \\    const Pair = info.field_types[0];
        \\    const fields = @typeInfo(Pair).@"struct";
        \\    if (!fields.is_tuple or fields.field_types[1] != u16) return 0;
        \\    if (info.field_attrs[0].default_value_ptr) |ptr| {
        \\        const default: *const Pair = @ptrCast(@alignCast(ptr));
        \\        return default.*[1] + default.*[0];
        \\    }
        \\    return 1;
        \\}
    , "start", 516);
}

test "reflected string slice default keeps its length when the field is overridden" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(val: anytype) usize {
        \\    const info = @typeInfo(@TypeOf(val)).@"struct";
        \\    if (info.field_attrs[0].default_value_ptr) |ptr| {
        \\        const default: *const info.field_types[0] = @ptrCast(@alignCast(ptr));
        \\        return default.*.len * 10 + val.text.len;
        \\    }
        \\    return 0;
        \\}
        \\export fn start() usize {
        \\    const S = struct { text: []const u8 = "abc" };
        \\    return read(S{ .text = "hello" }) + read(S{});
        \\}
    , "start", 68);
}

test "optional type names retain wide integer widths and signedness" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn matches(comptime T: type, expected: []const u8) bool {
        \\    const name = @typeName(?T);
        \\    if (name.len != expected.len) return false;
        \\    for (name, expected) |a, b| if (a != b) return false;
        \\    return true;
        \\}
        \\export fn start() u8 {
        \\    if (!matches(u65, "?u65")) return 1;
        \\    if (!matches(i66, "?i66")) return 2;
        \\    if (!matches(u128, "?u128")) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

const id = "fn id(comptime T: type, x: T) T { return x; }\n";

test "optional type casts preserve presence and child identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(comptime T: type, comptime include: bool) usize {
        \\    const item: ?type = if (include) T else null;
        \\    if (item == u8) return 3;
        \\    if (item == null) return 7;
        \\    return @bitSizeOf(item.?);
        \\}
        \\export fn start() usize { return size(u8, true) + size(u32, true) + size(u8, false); }
    , "start", 42);
}

test "named comptime arrays specialize factory methods by contents and integer" {
    const source =
        \\const Pair = [2]u64;
        \\const a = Pair{ 10, 0x100000003 };
        \\const A = Make(a, 2);
        \\const B = Make(b, 2);
        \\const C = Make(a, 5);
        \\const copy = Pair{ 10, 0x100000003 };
        \\const D = Make(copy, 2);
        \\fn Make(comptime pair: Pair, offset: comptime_int) type {
        \\    return struct {
        \\        pub fn read() u64 { return pair[1] + offset; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (A.read() != 0x100000005 or C.read() != 0x100000008) return 1;
        \\    if (A != D or A == B or A == C) return 2;
        \\    if (D.read() != A.read()) return 3;
        \\    return @intCast(B.read());
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    const first = source ++ "const b = Pair{ 10, 3 };";
    const second = source ++ "const b = Pair{ 10, 7 };";
    try tests.checkSource(&s, first, "start", 5);
    // Equal arrays share one method, even under different declaration names.
    try testing.expectEqual(4, s.committed.?.units.count());
    try tests.checkSource(&s, first, "start", 5);
    try testing.expectEqual(4, s.committed.?.reused);
    // The caller compares B's type, so only A.read and C.read survive the edit.
    try tests.checkSource(&s, second, "start", 9);
    try testing.expectEqual(2, s.committed.?.reused);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "const Other = [2]u32; const b = Other{ 10, 7 };", "start"));
    try tests.checkSource(&s, source ++ "const b = Pair{ 10, 0x100000003 };", "start", 2);
    try tests.checkSource(&s, first, "start", 5);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "integer constructor takes the bit width of an inferred parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn matches(x: anytype, comptime Expected: type) bool {
        \\    const T = @Int(.signed, @bitSizeOf(@TypeOf(x)));
        \\    return T == Expected;
        \\}
        \\export fn start() u8 {
        \\    if (!matches(@as(u13, 1), i13)) return 1;
        \\    if (!matches(@as(u32, 1), i32)) return 2;
        \\    return 0;
        \\}
    , "start", 0);
}

test "integer constructor takes a declared limb width for signed packed fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Limb = usize;
        \\fn extend(comptime T: type, x: Limb, pad: u6) T {
        \\    return (@as(T, @bitCast(x)) << pad) >> pad;
        \\}
        \\export fn start() u8 {
        \\    const Signed = @Int(.signed, @bitSizeOf(Limb));
        \\    if (extend(Signed, 1, 63) != -1) return 1;
        \\    if (extend(Signed, 0xf2, 59) != -14) return 2;
        \\    if (extend(Signed, 0xe2, 59) != 2) return 3;
        \\    if (extend(Signed, 0x8000000000000000, 0) != -9223372036854775808) return 4;
        \\    return 0;
        \\}
    , "start", 0);
}

test "integer constructor takes a conditional sign and bounded conditional width" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn width(x: anytype) @TypeOf(x) {
        \\    const T = @Int(if (x < 0) .signed else .unsigned, @max(16, if (x == 0) 0 else x));
        \\    return @bitSizeOf(T);
        \\}
        \\export fn start() u8 { return width(23) + width(0); }
    , "start", 39);
}

test "integer constructor infers the width cast in an inline range" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var result: u8 = 0;
        \\    inline for (2..6) |bits| {
        \\        const T = @Int(.unsigned, @intCast(bits));
        \\        result += @bitSizeOf(T);
        \\    }
        \\    return result;
        \\}
    , "start", 14);
}

test "union tuple fields retain packed record layout and type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u32) { first = 5 };
        \\const Flags = packed struct(u32) { count: u31, present: bool };
        \\const Data = union { pair: struct { Index, Flags }, other: u32 };
        \\fn read(n: u32, present: bool) u32 {
        \\    const data = Data{ .pair = .{ .first, .{ .count = @intCast(n), .present = present } } };
        \\    const flags = data.pair[1];
        \\    if (!flags.present) return 0;
        \\    return @backingInt(data.pair[0]) + flags.count;
        \\}
        \\export fn start() u32 { return read(37, true) + read(8, false); }
    , "start", 42);
}

test "reflected fields resolve sibling types in the declaring namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct {
        \\    const Index = enum(u32) { a = 7, b = 31 };
        \\    const Data = struct { n: Index, m: u32 };
        \\};
        \\fn sum(extra: anytype) u32 {
        \\    const info = @typeInfo(@TypeOf(extra)).@"struct";
        \\    var result: u32 = 0;
        \\    inline for (info.field_names, info.field_types) |name, T| {
        \\        const data: u32 = switch (T) {
        \\            Node.Index => @backingInt(@field(extra, name)),
        \\            u32 => @field(extra, name),
        \\            else => @compileError("unexpected"),
        \\        };
        \\        result += data;
        \\    }
        \\    return result;
        \\}
        \\export fn start() u8 { return @intCast(sum(Node.Data{ .n = .b, .m = 11 })); }
    , "start", 42);
}

test "conditional union field initializer binds the optional payload only when present" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = union(enum) { unchanged, new: u8 };
        \\const Opt = struct { field: V };
        \\fn read(o: Opt) u8 { return switch (o.field) { .unchanged => 2, .new => |n| n }; }
        \\fn check(x: ?u8) u8 { return read(.{ .field = if (x) |n| .{ .new = n } else .unchanged }); }
        \\export fn start() u8 { return check(40) + check(null); }
    , "start", 42);
}

test "type-of error union parameters preserve the payload and error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn get(fail: bool) !u8 { if (fail) return error.Bad; return 21; }
        \\fn add(a: anytype, b: @TypeOf(a)) u8 {
        \\    return (a catch 1) + (b catch 0);
        \\}
        \\export fn start() u8 {
        \\    if (add(get(true), get(false)) != 22) return 1;
        \\    return add(get(false),
    ;
    try tests.checkSource(&s, source ++ "get(false)); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "error.Other); }", "start"));
}

test "type-of record pointer parameters retain address and access" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const S = struct { n: u32 };
        \\fn same(a: anytype, b: @TypeOf(a)) bool { return a == b; }
        \\export fn start() u8 {
        \\    const a = S{ .n = 12 };
        \\    var b = S{ .n = 12 };
    ;
    try tests.checkSource(&s, prefix ++
        \\    if (!same(&a, &a) or same(&a, &b)) return 1;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "return @intFromBool(same(&b, &a)); }", "start"));
}

test "type-of union parameters enforce the original tag type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const U = union(enum) { a, b: u8 };
        \\const Other = union(enum) { a, b: u8 };
        \\fn same(a: anytype, b: @TypeOf(a)) bool {
        \\    const T = @typeInfo(@TypeOf(a)).@"union".tag_type.?;
        \\    const x: T = a;
        \\    const y: T = b;
        \\    return x == y;
        \\}
        \\export fn start() u8 {
        \\    const a = U{ .a = {} };
        \\    if (!same(a, .a)) return 1;
        \\    const b =
    ;
    const tail = "{ .b = 1 }; return if (same(a, b)) 2 else 42; }";
    try tests.checkSource(&s, source ++ "U" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "Other" ++ tail, "start"));
}

test "tagged union scalar optionals distinguish zero from null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { f: ?f32, n: ?u16 };
        \\export fn start() u8 {
        \\    const x = U{ .f = 24 };
        \\    const y = U{ .f = null };
        \\    const z = U{ .n = 0 };
        \\    if (x.f.? != 24 or y.f != null or z.n == null) return 1;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(
        \\const U = union(enum) { f: ?f32, n: ?u16 };
        \\export fn start() u8 {
        \\    const x = U{ .f = true };
        \\    return @intFromBool(x.f != null);
        \\}
    , "start"));
}

test "comptime returns capture reflected pointer types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(T: type) bool { comptime return isConst(T); }
        \\fn isConst(T: type) bool { return @typeInfo(T).pointer.attrs.@"const"; }
        \\export fn start() u8 {
        \\    if (!comptime check(*const ?[*c]u8)) return 1;
        \\    if (comptime check(*?[*c]u8)) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "tuple field types preserve explicit error sets" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn matches(T: type, E: type) bool {
        \\    for (@typeInfo(T).@"struct".field_types) |F| return F == E;
        \\    return false;
        \\}
        \\export fn start() u8 {
        \\    if (!comptime matches(struct { error{A, B} }, error{B, A})) return 1;
        \\    if (comptime matches(struct { error{A} }, error{B})) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "record field types preserve pointer identity for captured, many and C pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn matches(T: type, P: type) bool {
        \\    for (@typeInfo(T).@"struct".field_types) |F| return F == P;
        \\    return false;
        \\}
        \\export fn start() u8 {
        \\    if (!comptime matches(struct { f: [*]u8 }, [*]u8)) return 1;
        \\    if (!comptime matches(struct { f: [*c]const u16 }, [*c]const u16)) return 2;
        \\    if (comptime matches(struct { f: [*]u8 }, [*]const u8)) return 3;
        \\    const A = struct { x: f32 };
        \\    const B = struct { x: f32 };
        \\    const T = struct { f: *const A };
        \\    if (!comptime matches(T, *const A)) return 4;
        \\    if (comptime matches(T, *A)) return 5;
        \\    if (comptime matches(T, *const B)) return 6;
        \\    return 42;
        \\}
    , "start", 42);
}

test "implicit comptime type slices accept literals and preserve order when extended" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(T: type, visited: []const type) bool {
        \\    for (visited) |V| if (T == V) return false;
        \\    const more = visited ++ .{T};
        \\    return verify(more);
        \\}
        \\fn verify(xs: []const type) bool {
        \\    return xs.len == 2 and xs[0] == u16 and xs[1] == u8;
        \\}
        \\export fn start() u8 {
        \\    if (comptime check(u8, &.{})) return 1;
        \\    if (comptime check(u16, &.{u8})) return 2;
        \\    if (!comptime check(u8, &.{u16})) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "empty literals resolve @This aliases in their declaring structs" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const A = struct {
        \\    const Kind = @This();
        \\    n: u8 = 8,
        \\    fn get() u8 { const a = Kind{}; return a.n; }
        \\};
        \\const B = struct {
        \\    const Kind =
    ;
    const tail =
        \\;
        \\    m: u8 = 37,
        \\    fn get() u8 { const b = Kind{}; return b.m; }
        \\};
        \\export fn run() u8 { return B.get() - A.get(); }
    ;
    try tests.checkSource(&s, head ++ "@This()" ++ tail, "run", 29);
    try tests.checkSource(&s, head ++ "struct { m: u8 = 51, }" ++ tail, "run", 43);
}

fn expectUnionDiagnostic(source: [:0]const u8, expected: []const u8) !void {
    var session = Session.init(gpa);
    defer session.deinit();
    _ = try session.requestLibrary("root.zig");
    _ = session.supply(source) catch |err| {
        const diagnostic = session.diagnostic orelse return err;
        var buf: [512]u8 = undefined;
        var writer = std.Io.Writer.fixed(&buf);
        try diagnostic.write(&writer);
        return testing.expectEqualStrings(expected, writer.buffered());
    };
    return error.ExpectedDiagnostic;
}

test "field count checks defaults without forcing unused declarations or recursive pointees" {
    try expectUnionDiagnostic(
        \\const S = struct { x: u8 = false };
        \\export fn start() usize { return @typeInfo(S).@"struct".field_names.len; }
    , "root.zig:1:28: error: expected type 'u8', found 'bool'\n");

    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Unused = struct { x: u8 = false };
        \\const Node = struct { next: ?*Node = null, flag: bool = false };
        \\export fn start() u8 { return @typeInfo(Node).@"struct".field_names.len; }
    , "start", 2);
}

test "type query reports only the conflicting runtime peers" {
    try expectUnionDiagnostic(
        \\export fn a(x: f32, y: u32, z:u8) void { _ = @TypeOf(z, x, y); }
    , "root.zig:1:46: error: incompatible types: 'f32' and 'u32'\n" ++
        "root.zig:1:57: note: type 'f32' here\n" ++
        "root.zig:1:60: note: type 'u32' here\n");
}

test "array and vector error payloads retain their type despite identical storage" {
    const vector = try Program.Result.errorVector(.{ .len = 3, .lane = .{ .ref = .u16_type } }, null);
    const array: Program.Result = .{ .error_array = .{ .payload = vector.arrayPayload().?, .wrapper = .plain, .errors = null } };
    try testing.expect(vector.sameSequencePayload(vector));
    try testing.expect(array.sameSequencePayload(array));
    try testing.expect(!vector.sameSequencePayload(array));
    try testing.expect(!array.sameSequencePayload(vector));
    try expectUnionDiagnostic(
        \\export fn entry() void { _ = foo() catch {}; }
        \\fn foo() anyerror!@Vector(3, u16) { return bar(); }
        \\fn bar() anyerror![3]u16 { return .{ 1, 2, 3 }; }
    , "root.zig:2:47: error: expected type 'anyerror!@Vector(3, u16)', found 'anyerror![3]u16'\n" ++
        "root.zig:2:47: note: error union payload '[3]u16' cannot cast into error union payload '@Vector(3, u16)'\n" ++
        "root.zig:2:18: note: function return type declared here\n");
}

test "type query accepts a late wider float and standalone array vector conversions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var n: u32 = 42;
        \\    _ = &n;
        \\    if (@TypeOf(@as(f32, 1), n, @as(f64, 2)) != f64) return 1;
        \\    if (@TypeOf(@as(u32, 42), @as(f32, 1)) != f32) return 2;
        \\    const a: [3]u32 = .{ 13, n, 7 };
        \\    const v: @Vector(3, u32) = a;
        \\    const b: [3]u32 = v;
        \\    if (b[0] != 13 or b[2] != 7) return 3;
        \\    return @intCast(b[1]);
        \\}
    , "start", 42);
}

test "non-type initializer names retain the declared scalar type" {
    try expectUnionDiagnostic(
        \\const n: u16 = 1;
        \\const xs = n{2};
        \\export fn size() usize { return @sizeOf(@TypeOf(xs)); }
    , "root.zig:2:12: error: expected type 'type', found 'u16'\n");
}

test "non-type field names distinguish functions from their results" {
    try expectUnionDiagnostic(
        \\fn Item() type { return u16; }
        \\item: Item,
        \\comptime { _ = @sizeOf(@This()); }
    , "root.zig:2:7: error: expected type 'type', found 'fn () type'\n");
}

test "non-type field errors point inside the demanded record" {
    try expectUnionDiagnostic(
        \\const S = struct { x: u8, y: undefined };
        \\export fn use() void { const v: S = undefined; _ = v; }
    , "root.zig:1:30: error: use of undefined value here causes illegal behavior\n");
}

test "non-type result expressions blame the signature" {
    try expectUnionDiagnostic(
        \\inline fn bad() null { return null; }
        \\export fn use() void { _ = bad(); }
    , "root.zig:1:17: error: expected type 'type', found '@TypeOf(null)'\n");
}

test "non-type field casts diagnose their operand before the outer type" {
    try expectUnionDiagnostic(
        \\const S = struct {
        \\    x: @as(u16, u32),
        \\    fn make() S { return undefined; }
        \\};
        \\export fn use() void { _ = S.make(); }
    , "root.zig:2:17: error: expected type 'u16', found 'type'\n");
}

test "non-type argument identifies the record and the parameter" {
    try expectUnionDiagnostic(
        \\const Box = struct { n: u8 };
        \\fn size(comptime T: type) usize { return @sizeOf(T); }
        \\export const n = size(Box{ .n = 4 });
    , "root.zig:3:26: error: expected type 'type', found 'root.Box'\nroot.zig:1:13: note: struct declared here\nroot.zig:2:21: note: parameter type declared here\n");
}

test "runtime pointers to comptime-only values fail at the load" {
    try expectUnionDiagnostic(
        \\export fn read(raw: *anyopaque) void {
        \\    const p: *type = @ptrCast(raw);
        \\    _ = p.*;
        \\}
    , "root.zig:3:10: error: cannot load comptime-only type 'type'\nroot.zig:3:9: note: pointer of type '*type' is runtime-known\n");
    try expectUnionDiagnostic(
        \\export fn read(raw: *const u8) void {
        \\    const number: *const comptime_int = @ptrCast(raw);
        \\    _ = number.*;
        \\}
    , "root.zig:3:15: error: cannot load comptime-only type 'comptime_int'\nroot.zig:3:9: note: pointer of type '*const comptime_int' is runtime-known\n");
}

test "runtime pointers to comptime-only values preserve their address" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn address(raw: *anyopaque) usize {
        \\    const p: *type = @ptrCast(raw);
        \\    return @intFromPtr(p);
        \\}
        \\export fn start() usize { return address(@ptrFromInt(37)); }
    , "start", 37);
}

test "runtime field loads distinguish optional functions from function pointers" {
    try expectUnionDiagnostic(
        \\const Hooks = struct { run: ?fn (u8) void };
        \\export fn start(n: usize) bool {
        \\    const h: *const Hooks = @ptrFromInt(n);
        \\    return h.run != null;
        \\}
    , "root.zig:4:13: error: cannot load comptime-only type '?fn (u8) void'\nroot.zig:4:14: note: pointer of type '*const ?fn (u8) void' is runtime-known\n");
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestLibrary("root.zig");
    try testing.expect(try s.supply(
        \\const Hooks = struct { run: ?*const fn (c_int) callconv(.c) void };
        \\export fn start(arg: ?*anyopaque) bool {
        \\    const h: ?*Hooks = @ptrFromInt(@intFromPtr(arg));
        \\    return h.?.run != null;
        \\}
    ) == null);
}

test "dependent callback slots use the argument type, not the type argument" {
    try expectUnionDiagnostic(
        \\fn take(x: anytype, f: *const fn (u16, @TypeOf(x)) void) void { _ = f; }
        \\fn sink(_: u16, _: u8) void {}
        \\export fn start() void { take(u8, sink); }
    , "root.zig:3:35: error: expected type '*const fn (u16, type) void', found '*const fn (u16, u8) void'\n" ++
        "root.zig:3:35: note: pointer type child 'fn (u16, u8) void' cannot cast into pointer type child 'fn (u16, type) void'\n" ++
        "root.zig:3:35: note: non-generic function cannot cast into a generic function\n");
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn take(x: anytype, f: *const fn (@TypeOf(x)) u8) u8 { return f(x); }
        \\fn identity(x: u8) u8 { return x; }
        \\export fn start() u8 { return take(@as(u8, 42), identity); }
    , "start", 42);
}

test "a type parameter can drop comptime but a runtime generic pointer cannot be called" {
    const head = "fn take(x: anytype, f: *const fn (@TypeOf(x)) u8) u8 { ";
    const tail =
        \\ }
        \\fn size(comptime T: type) u8 { return @sizeOf(T); }
        \\export fn start() u8 { return take(u32, size); }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "_ = f; return 42;" ++ tail, "start", 42);
    try expectUnionDiagnostic(head ++ "return f(x);" ++ tail, "root.zig:1:63: error: unable to resolve comptime value\nroot.zig:1:63: note: generic function being called must be comptime-known\n");
}

test "optional callbacks check the parameter even when the source holds null" {
    const body =
        \\const B = ?*const fn (u8) void;
        \\export fn start() u8 {
        \\    var x: A = undefined;
        \\    var y: B = null;
        \\    x = y;
        \\    _ = &y;
        \\    return @intFromBool(x == null);
        \\}
    ;
    try expectUnionDiagnostic("const A = ?*const fn (u16) void;\n" ++ body, "root.zig:6:9: error: expected type '?*const fn (u16) void', found '?*const fn (u8) void'\n" ++
        "root.zig:6:9: note: pointer type child 'fn (u8) void' cannot cast into pointer type child 'fn (u16) void'\n" ++
        "root.zig:6:9: note: parameter 0 'u8' cannot cast into 'u16'\n" ++
        "root.zig:6:9: note: unsigned 8-bit int cannot represent all possible unsigned 16-bit values\n");
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, "const A = ?*const fn (u8) void;\n" ++ body, "start", 1);
}

test "non-type generic function retains its inferred error set" {
    try expectUnionDiagnostic(
        \\fn make(comptime T: type) !T { return undefined; }
        \\export fn use() void { _ = make{u16} catch {}; }
    , "root.zig:2:28: error: expected type 'type', found 'fn (comptime type) @typeInfo(@typeInfo(@TypeOf(root.make)).@\"fn\".return_type.?).error_union.error_set!anytype'\n");
}

test "error set typing distinguishes identity from resolution" {
    const head =
        \\const E = error{A};
        \\fn read(_: anytype) !void { return error.A; }
        \\export fn run() void {
        \\    const R = @typeInfo(@TypeOf(read)).@"fn".return_type.?;
        \\    const S = @typeInfo(R).error_union.error_set;
    ;
    inline for (.{ "S || E", "E || S", "@typeInfo(S)", "@typeInfo(S).error_set" }) |expr| {
        try expectUnionDiagnostic(head ++ "\n    _ = " ++ expr ++ ";\n}", "root.zig:2:1: error: cannot resolve inferred error set of generic function type 'fn (anytype) @typeInfo(@typeInfo(@TypeOf(root.read)).@\"fn\".return_type.?).error_union.error_set!void'\n");
    }
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(_: anytype) !void { return error.A; }
        \\fn fixed(_: u8) !void { return error.B; }
        \\export fn start() u8 {
        \\    const S = @typeInfo(@typeInfo(@TypeOf(read)).@"fn".return_type.?).error_union.error_set;
        \\    const T = @typeInfo(@typeInfo(@TypeOf(fixed)).@"fn".return_type.?).error_union.error_set;
        \\    if (S == T) return 1;
        \\    const merged = T || error{A};
        \\    if (merged != error{A,B}) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "error set typing rejects ranges at the operand and arithmetic at the operator" {
    try expectUnionDiagnostic(
        \\fn read(n: u8) !void { if (n == 1) return error.Z; return error.A; }
        \\export fn run(n: u8) void {
        \\    read(n) catch |e| switch (e) {
        \\        error.Z...error.A => {},
        \\        else => {},
        \\    };
        \\}
    , "root.zig:3:31: error: ranges not allowed when switching on type '@typeInfo(@typeInfo(@TypeOf(root.read)).@\"fn\".return_type.?).error_union.error_set'\nroot.zig:4:16: note: range here\n");
    try expectUnionDiagnostic(
        \\export fn run() void {
        \\    var x: error{Bad}!u8 = 1;
        \\    _ = &x;
        \\    _ = x catch |e| switch (e + 1) { else => 2 };
        \\}
    , "root.zig:4:31: error: invalid operands to binary expression: 'error_set' and 'comptime_int'\n");
}

const union_head = "const U = union(enum) { a: u8, b: u8 };\nconst S = struct { a: u8 };\nexport fn start() void {\n    ";
const union_note = "root.zig:1:11: note: union declared here\n";

test "enum diagnostics distinguish the member, tag integer and undefined source" {
    const head = "const E = enum(u8) { red = 9, green = 41 };\n";
    const note = "root.zig:1:11: note: enum declared here\n";
    try expectUnionDiagnostic(head ++ "var state: E = .green;\nexport fn a() void { switch (state) { .red, .blue => {}, else => {} } }", "root.zig:3:46: error: enum 'root.E' has no member named 'blue'\n" ++ note);
    try expectUnionDiagnostic(head ++ "export fn d() void { var i: u8 = E.green; _ = &i; }", "root.zig:2:35: error: expected type 'u8', found 'root.E'\n" ++ note);
    try expectUnionDiagnostic(head ++ "export fn c() void { const e: E = @enumFromInt(@as(u8, undefined)); _ = e; }", "root.zig:2:48: error: use of undefined value here causes illegal behavior\n");
    try expectUnionDiagnostic("const Empty = enum {};\nexport fn b() void { const e: Empty = undefined; _ = e; }", "root.zig:2:39: error: expected type 'root.Empty', found '@TypeOf(undefined)'\nroot.zig:2:39: note: cannot coerce to uninstantiable type 'root.Empty'\nroot.zig:1:15: note: enum declared here\n");
}

test "union diagnostics distinguish an impossible field from a runtime tag" {
    const head = "const U = union(enum) { n: u8, stop: noreturn };\n";
    try expectUnionDiagnostic(head ++ "export fn e1() void { var u = U{ .stop = undefined }; _ = &u; }", "root.zig:2:32: error: cannot initialize union field with uninstantiable type 'noreturn'\nroot.zig:1:32: note: field 'stop' declared here\n" ++ union_note);
    try expectUnionDiagnostic(head ++ "export fn h() void { var t = @typeInfo(U).@\"union\".tag_type.?.stop; var u: U = undefined; u = (&t).*; }", "root.zig:2:99: error: runtime coercion from enum '@typeInfo(root.U).@\"union\".tag_type.?' to union 'root.U' which has non-void fields\nroot.zig:1:25: note: field 'n' has type 'u8'\nroot.zig:1:32: note: field 'stop' has uninstantiable type 'noreturn'\n" ++ union_note);
}

test "union diagnostics distinguish undefined switch operands from type labels" {
    const head = "const V = union(enum) { n: u8, flag: bool };\n";
    try expectUnionDiagnostic(head ++ "export fn f() void { switch (@as(V, undefined)) { .n, .flag => {} } }", "root.zig:2:22: error: use of undefined value here causes illegal behavior\n");
    try expectUnionDiagnostic(head ++ "const Wrong = struct {};\nexport fn g() void { var v: V = undefined; switch ((&v).*) { Wrong => |x| return x, else => {} } }", "root.zig:3:62: error: expected type '@typeInfo(root.V).@\"union\".tag_type.?', found 'type'\nroot.zig:1:11: note: enum declared here\n");
}

test "enum diagnostics allow explicit conversions and live union fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u8) { red = 9, green = 41 };
        \\var state: E = .green;
        \\const U = union(enum) { n: u8, stop: noreturn };
        \\export fn start() u8 {
        \\    const old = @intFromEnum(state);
        \\    state = .red;
        \\    const e: E = @enumFromInt(9);
        \\    const v = U{ .n = old };
        \\    const tag = @typeInfo(U).@"union".tag_type.?.n;
        \\    if (tag != .n or e != state) return 0;
        \\    return switch (state) { .red => v.n + 1, .green => 0 };
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\const V = union(enum) { n: u8, flag: bool };
        \\export fn start() u8 {
        \\    var v: V = .{ .n = 37 };
        \\    switch ((&v).*) { .n => |n| return n, .flag => return 0 }
        \\}
    , "start", 37);
}

test "backing conversions require explicit packed storage in both directions" {
    const head = "const Bits = packed union { byte: u8 };\n";
    const notes = "root.zig:1:21: note: backing integer type of union is inferred\nroot.zig:1:21: note: consider explicitly specifying the backing integer type\n";
    try expectUnionDiagnostic(head ++ "export fn read() u8 { return @backingInt(Bits{ .byte = 7 }); }", "root.zig:2:46: error: @backingInt is ambiguous for type 'root.Bits'\n" ++ notes);
    try expectUnionDiagnostic(head ++ "export fn make() void { const b: Bits = @fromBackingInt(7); _ = b; }", "root.zig:2:41: error: @fromBackingInt is ambiguous for type 'root.Bits'\n" ++ notes);
}

test "backing conversions check signedness even at equal widths" {
    try expectUnionDiagnostic(
        \\const Mode = enum(i8) { a, b };
        \\export fn narrow(n: u8) Mode { return @fromBackingInt(n); }
    , "root.zig:2:55: error: expected type 'i8', found 'u8'\nroot.zig:2:55: note: signed 8-bit int cannot represent all possible unsigned 8-bit values\n");
}

test "backing conversions cannot implicitly turn a switch label into an integer" {
    try expectUnionDiagnostic(
        \\const Mode = enum(i8) { a, b };
        \\export fn pick(n: i8) void { switch (n) { Mode.b => {}, else => {} } }
    , "root.zig:2:47: error: expected type 'i8', found 'root.Mode'\nroot.zig:1:14: note: enum declared here\n");
}

test "backing conversions reject a runtime integer for an empty enum" {
    try expectUnionDiagnostic(
        \\const Never = enum(noreturn) {};
        \\export fn impossible(n: u8) void { _ = @as(Never, @fromBackingInt(n)); }
    , "root.zig:2:67: error: expected type 'noreturn', found 'u8'\nroot.zig:2:67: note: cannot coerce to uninstantiable type 'noreturn'\n");
}

test "backing conversions preserve undefined packed bits but require a defined tag" {
    try expectUnionDiagnostic(
        \\const Bits = packed struct(u16) { raw: u16 };
        \\const E = enum(u16) { a, b };
        \\export fn read() void {
        \\    const bits: Bits = @fromBackingInt(@as(u16, undefined));
        \\    @compileLog(bits);
        \\    _ = @as(E, @fromBackingInt(@as(u16, undefined)));
        \\}
    , "root.zig:6:32: error: use of undefined value here causes illegal behavior\n\nCompile Log Output:\n@as(root.Bits, undefined)\n");
}

test "backing conversions widen before checking sparse enum tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum(i16) { low = -7, high = 97 };
        \\const Bits = packed struct(i16) { raw: u16 };
        \\fn read(n: i8) u16 {
        \\    const tag: Tag = @fromBackingInt(n);
        \\    const bits: Bits = @fromBackingInt(@backingInt(tag));
        \\    return bits.raw;
        \\}
        \\export fn start() u16 { return read(-7); }
    , "start", 65529);
}

test "backing conversions infer the payload of an optional enum field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum(u16) { one = 1, _ };
        \\const Item = struct { mode: ?Mode = null };
        \\fn convert(n: u32) u16 {
        \\    var item = Item{};
        \\    item.mode = @fromBackingInt(@intCast(n));
        \\    return @backingInt(item.mode.?);
        \\}
        \\export fn start() u16 { return convert(513); }
    , "start", 513);
}

test "backing conversions leave undefined packed storage writable" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Bits = packed struct(u16) { raw: u16 };
        \\export fn start() u16 {
        \\    var bits: Bits = @fromBackingInt(undefined);
        \\    bits.raw = 45;
        \\    return @backingInt(bits);
        \\}
    , "start", 45);
}

test "union tag operations reject safety tags on either side of a comparison and in builtins" {
    const head = "const U = union { a: u8, b: u16 };\nexport fn run() void {\n    const x = U{ .b = 4 };\n    _ = ";
    const comparison = "error: comparison of union and enum literal is only valid for tagged union types\nroot.zig:1:11: note: union 'root.U' is not a tagged union\n";
    try expectUnionDiagnostic(head ++ "x == .b; }", "root.zig:4:9: " ++ comparison);
    try expectUnionDiagnostic(head ++ ".a != x; }", "root.zig:4:15: " ++ comparison);
    try expectUnionDiagnostic(head ++ "@tagName(x); }", "root.zig:4:9: error: union 'root.U' is untagged\n" ++ union_note);
    try expectUnionDiagnostic(head ++ "@intFromEnum(x); }", "root.zig:4:22: error: untagged union 'root.U' cannot be converted to integer\n" ++ union_note);
    try expectUnionDiagnostic("const U = union { a: void };\ncomptime { @intFromEnum(@as(U, undefined)); }", "root.zig:2:25: error: untagged union 'root.U' cannot be converted to integer\n" ++ union_note);
}

test "union tag checks distinguish a missing tag from an impossible value" {
    try expectUnionDiagnostic("const U = union { a: u8, b: u16 };\nexport fn run() void {\n    const x = U{ .b = 4 };\n    switch (x) { .a => {}, else => {} }\n}", "root.zig:4:13: error: switch on union with no attached enum\nroot.zig:1:11: note: consider 'union(enum)' here\n");
    try expectUnionDiagnostic("const U = union(enum) {};\nexport fn run() void {\n    _ = @as(U, undefined);\n}", "root.zig:3:16: error: expected type 'root.U', found '@TypeOf(undefined)'\nroot.zig:3:16: note: cannot coerce to uninstantiable type 'root.U'\n" ++ union_note);
}

test "union tag coverage excludes unnamed values without closing the enum" {
    const head =
        \\const E = enum(u8) { a = 3, b = 17, _ };
        \\const U = union(E) { a: u8, b: u8 };
        \\
    ;
    try expectUnionDiagnostic(
        \\const E = enum(u8) { a, b, _ };
        \\const U = union(E) { a: u8, b: u8 };
        \\fn get() U { return undefined; }
        \\export fn run() void {
        \\    const x = get();
        \\    switch (x) { .a => {} }
        \\}
    , "root.zig:6:5: error: switch must handle all possibilities\nroot.zig:1:25: note: unhandled enumeration value: 'b'\nroot.zig:1:11: note: enum 'root.E' declared here\n");
    try expectUnionDiagnostic(head ++
        \\export fn run() void {
        \\    var x = U{ .b = 4 };
        \\    _ = &x;
        \\    switch (x) { .a => {}, .b => {}, else => {} }
        \\}
    , "root.zig:6:43: error: unreachable else prong; all cases already handled\n");
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++
        \\export fn run() u8 {
        \\    var x = U{ .b = 11 };
        \\    _ = &x;
        \\    const n: u8 = switch (x) { .a => 1, .b => 5 };
        \\    const e: E = x;
        \\    const m: u8 = switch (e) { .a => 2, .b => 7, _ => 9 };
        \\    if (x != .b) return 0;
        \\    return n + m + @intFromEnum(x);
        \\}
    , "run", 29);
}

test "enum-to-union coercion checks only the selected field for a known sparse tag" {
    try expectUnionDiagnostic(
        \\const Tag = enum(u8) { idle = 9, count = 3, flag = 7 };
        \\const Item = union(Tag) { idle, count: u16, flag: bool };
        \\export fn start() void { var x: Item = Tag.count; _ = &x; }
    , "root.zig:3:43: error: coercion from enum 'root.Tag' to union 'root.Item' must initialize 'u16' field 'count'\n" ++
        "root.zig:2:33: note: field 'count' declared here\nroot.zig:2:14: note: union declared here\n");
}

test "enum-to-union coercion lists every required runtime payload in field order" {
    try expectUnionDiagnostic(
        \\const Tag = enum(u8) { idle = 9, count = 3, flag = 7 };
        \\const Item = union(Tag) { idle, count: u16, flag: bool };
        \\export fn start() void { read(Tag.idle); }
        \\fn read(t: Tag) void { const x: Item = t; _ = x; }
    , "root.zig:4:40: error: runtime coercion from enum 'root.Tag' to union 'root.Item' which has non-void fields\n" ++
        "root.zig:2:33: note: field 'count' has type 'u16'\nroot.zig:2:45: note: field 'flag' has type 'bool'\nroot.zig:2:14: note: union declared here\n");
}

test "enum-to-union coercion rejects runtime non-exhaustive tags even with a named initializer" {
    try expectUnionDiagnostic(
        \\const E = enum(i8) { a = -4, b = 5, _ };
        \\const U = union(E) { a, b };
        \\export fn start() void {
        \\    var t: E = E.a;
        \\    var x: U = t;
        \\    _ = .{ &t, &x };
        \\}
    , "root.zig:5:16: error: runtime coercion to union 'root.U' from non-exhaustive enum\nroot.zig:1:11: note: enum declared here\n");
    try expectUnionDiagnostic(
        \\const E = enum(i8) { a = -4, b = 5, _ };
        \\const U = union(E) { a, b };
        \\export fn start() void {
        \\    var t: E = E.a;
        \\    t = E.b;
        \\    var x: U = undefined;
        \\    x = t;
        \\    _ = &x;
        \\}
    , "root.zig:7:9: error: runtime coercion to union 'root.U' from non-exhaustive enum\nroot.zig:1:11: note: enum declared here\n");
}

test "enum-to-union coercion diagnoses an unnamed signed tag at its use" {
    try expectUnionDiagnostic(
        \\const E = enum(i8) { a = -4, b = 5, _ };
        \\const U = union(E) { a, b };
        \\export fn start() void {
        \\    const t: E = @enumFromInt(-2);
        \\    var x: U = t;
        \\    _ = &x;
        \\}
    , "root.zig:5:16: error: union 'root.U' has no tag with value '@fromBackingInt(-2)'\nroot.zig:2:11: note: union declared here\n");
}

test "enum-to-union coercion preserves known singleton and runtime exhaustive tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u8) { a = 3, b = 17 };
        \\const U = union(E) { a, b };
        \\const Open = enum(u8) { a = 3, b = 17, _ };
        \\const V = union(Open) { a: u32, b };
        \\fn read(t: E) u8 { const x: U = t; return @backingInt(x); }
        \\export fn start() u8 {
        \\    const tag: Open = @fromBackingInt(17);
        \\    const v: V = tag;
        \\    return read(E.a) + @backingInt(v);
        \\}
    , "start", 20);
}

test "union initializer diagnostics distinguish values from result locations" {
    try expectUnionDiagnostic(union_head ++ "const v: U = .{}; _ = v; }", "root.zig:4:19: error: union initializer must initialize one field\n");
    try expectUnionDiagnostic(union_head ++ "_ = U{ .a = 1, .b = 2 }; }", "root.zig:4:10: error: union initialization expects exactly one field\n");
    try expectUnionDiagnostic("const U = union { a: u8, b: u8, c: u8 };\nexport fn start() void {\n    const v: U = .{ .a = 1, .b = 2, .c = 3 }; _ = v; }", "root.zig:3:19: error: cannot initialize multiple union fields at once; unions can only have one active field\n" ++
        "root.zig:3:30: note: additional initializer here\nroot.zig:3:38: note: additional initializer here\n" ++ union_note);
}

test "unionInit diagnoses its type argument" {
    try expectUnionDiagnostic(union_head ++ "_ = @unionInit(0, \"a\", 1); }", "root.zig:4:20: error: expected type 'type', found 'comptime_int'\n");
    try expectUnionDiagnostic(union_head ++ "_ = @unionInit(u32, \"a\", 1); }", "root.zig:4:20: error: expected struct or union; found 'u32'\n");
    try expectUnionDiagnostic(union_head ++ "_ = @unionInit(S, \"a\", 1); }", "root.zig:4:20: error: expected union type, found 'root.S'\nroot.zig:2:11: note: struct declared here\n");
}

test "missing union fields point to the name" {
    const message = ": error: no field named 'bad' in union 'root.U'\n" ++ union_note;
    try expectUnionDiagnostic(union_head ++ "_ = U{ .bad = 1 }; }", "root.zig:4:13" ++ message);
    try expectUnionDiagnostic(union_head ++ "_ = @unionInit(U, \"bad\", 1); }", "root.zig:4:23" ++ message);
    try expectUnionDiagnostic(union_head ++ "const v = U{ .a = 1 }; _ = v.bad; }", "root.zig:4:34" ++ message);
}

test "inactive union reads, calls and addresses point to the field access" {
    const head = union_head ++ "const v = U{ .a = 1 }; _ = ";
    const message = ": error: access of union field 'b' while field 'a' is active\n" ++ union_note;
    try expectUnionDiagnostic(head ++ "v.b; }", "root.zig:4:33" ++ message);
    try expectUnionDiagnostic(head ++ "v.b(); }", "root.zig:4:33" ++ message);
    try expectUnionDiagnostic(head ++ "&v.b; }", "root.zig:4:34" ++ message);
}

test "a loop returns a record alongside a union with an optional byte slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: usize };
        \\const U = union(enum) { text: ?[]const u8, none };
        \\fn size(input: ?[]const u8) usize {
        \\    var x: U = undefined;
        \\    x = .{ .text = input };
        \\    const y = while (true) {
        \\        const r = R{ .n = 21 };
        \\        if (r.n > 0) break r;
        \\    };
        \\    switch (x) {
        \\        .text => |opt| return if (opt) |bytes| bytes.len + y.n else 18,
        \\        .none => return 0,
        \\    }
        \\}
        \\export fn start() usize { return size("abc") + size(null); }
    , "start", 42);
}

test "discarded union addresses check the active field without loading a slice" {
    try expectUnionDiagnostic(
        \\const U = union(enum) { a: []const u8, b: []const u8 };
        \\export fn start() void {
        \\    const v = U{ .a = "hello" };
        \\    _ = &v.a;
        \\    _ = &v.b;
        \\}
    , "root.zig:5:11: error: access of union field 'b' while field 'a' is active\n" ++ union_note);
}

test "comptime payload pointers check the owner at each dereference" {
    try expectUnionDiagnostic(
        \\comptime {
        \\    var n: ?u16 = 11;
        \\    const ptr = &n.?;
        \\    const alias = ptr;
        \\    n = null;
        \\    const copy = alias.*;
        \\    _ = copy;
        \\}
    , "root.zig:6:23: error: attempt to use null value\n");
    inline for (.{ "anyerror", "error{Two,One}" }) |set| {
        try expectUnionDiagnostic("comptime {\n    var n: " ++ set ++ "!u16 = 23;\n" ++
            \\    const p = &(n catch unreachable);
            \\    n = error.One;
            \\    n = error.Two;
            \\    _ = p.* + 1;
            \\}
        , "root.zig:6:10: error: attempt to unwrap error: Two\n");
    }
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\comptime {
        \\    var n: ?u16 = 11;
        \\    const ptr = &n.?;
        \\    n = null;
        \\    n = 22;
        \\    if (ptr.* != 22) @compileError("old optional payload");
        \\}
        \\comptime {
        \\    var n: anyerror!u16 = 23;
        \\    const p = &(n catch unreachable);
        \\    n = error.One;
        \\    n = 46;
        \\    if (p.* != 46) @compileError("old error payload");
        \\}
        \\comptime {
        \\    var x: u8 = 1;
        \\    var addr: ?*const u8 = &x;
        \\    const ptr = &addr.?;
        \\    addr = null;
        \\    _ = ptr.*.*;
        \\}
        \\export fn entry() u8 { return 1; }
    , "entry", 1);
}

test "comptime payload writes distinguish undefined, inactive and initialized union fields" {
    const head =
        \\const Choice = union(enum) { first: type, second: type };
        \\const Pair = struct { x: Choice, y: Choice };
        \\export fn f() usize {
        \\    comptime var pair: Pair = undefined;
        \\    pair.x = .{ .first = u8 };
        \\
    ;
    try expectUnionDiagnostic(head ++ "    pair.y.second = u16; return 0; }", "root.zig:6:11: error: use of undefined value here causes illegal behavior\n");
    try expectUnionDiagnostic(head ++ "    pair.x.second = u16; return 0; }", "root.zig:6:11: error: access of union field 'second' while field 'first' is active\nroot.zig:1:16: note: union declared here\n");
    try expectUnionDiagnostic(head ++ "    pair.x.first = Choice{ .second = u8 }; return 0; }", "root.zig:6:26: error: expected type 'type', found 'root.Choice'\nroot.zig:1:16: note: union declared here\n");
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "    pair.x.first = u16; return @sizeOf(pair.x.first); }", "f", 2);
    try tests.checkSource(&s, head ++
        \\    const before = pair.x;
        \\    pair.x = .{ .second = u29 };
        \\    const A = switch (before) { inline .first, .second => |v| v };
        \\    const B = switch (pair.x) { inline .first, .second => |v| v };
        \\    return @bitSizeOf(A) * 2 + @bitSizeOf(B);
        \\}
    , "f", 45);
}

test "inline switch reads the active type from mutable comptime storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const U = union(enum) { a: type, b: type };
        \\    const T = comptime blk: {
        \\        var u: U = .{ .a = u13 };
        \\
    ;
    const tail =
        \\        break :blk switch (u) { inline .a, .b => |v| v };
        \\    };
        \\    return @bitSizeOf(T);
        \\}
    ;
    try tests.checkSource(&s, head ++ "_ = &u;\n" ++ tail, "start", 13);
    try tests.checkSource(&s, head ++ "u = .{ .b = u29 };\n" ++ tail, "start", 29);
}

test "comptime union diagnostics use the tag at the failing read" {
    try expectUnionDiagnostic(
        \\const U = union { a: u8, b: u8 };
        \\comptime {
        \\    var u: U = .{ .b = 7 };
        \\    u = .{ .a = 1 };
        \\    const v = u.b;
        \\    _ = &u;
        \\    _ = v;
        \\}
    , "root.zig:5:16: error: access of union field 'b' while field 'a' is active\n" ++ union_note);
    try expectUnionDiagnostic(
        \\const U = union(enum(i8)) { a: u8 = 42, b: u8 = -7 };
        \\fn run() u8 { var u: U = .{ .a = 3 }; u = .{ .b = 7 }; return u.a; }
        \\export fn entry() u8 { return comptime run(); }
    , "root.zig:2:64: error: access of union field 'a' while field 'b' is active\n" ++ union_note ++ "root.zig:3:43: note: called at comptime here\n");
    const head =
        \\const U = union(enum(i8)) { a: u8 = 42, b: u8 = -7 };
        \\fn run() u8 { var u: U = .{ .a = 3 }; const p = &u; u = .{ .b = 7 }; return p.
    ;
    const tail = "; }\nexport fn entry() u8 { return comptime run(); }";
    try expectUnionDiagnostic(head ++ "a" ++ tail, "root.zig:2:78: error: access of union field 'a' while field 'b' is active\n" ++ union_note ++ "root.zig:3:43: note: called at comptime here\n");
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "b" ++ tail, "entry", 7);
}

test "reflected field declarations retain their type in a generic call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum(u8) { a, b };
        \\const Packet = extern struct {
        \\    tag: Tag,
        \\    flags: packed struct(u16) { bits: u16 },
        \\    header: extern struct { x: u8, bits: u16 align(1) },
        \\};
        \\inline fn width(T: type) u8 {
        \\    return switch (@typeInfo(T)) {
        \\        .@"enum" => |e| @bitSizeOf(e.tag_type),
        \\        .@"struct" => |st| if (st.layout == .@"packed") @bitSizeOf(T) else @sizeOf(T) * 8,
        \\        else => @compileError("unexpected type"),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    inline for (@typeInfo(Packet).@"struct".field_types) |F| n += width(F) + @sizeOf(F);
        \\    return n;
        \\}
    , "start", 54);
}

test "opaque returns point to the result type and retain distinct specializations" {
    var s = Session.init(gpa);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("tmp.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\const FooType = opaque {};
        \\export fn bar() FooType { return error.InvalidValue; }
        \\fn generic(comptime T: type) T { return undefined; }
        \\const MyOpaque = opaque {};
        \\export fn named() void { _ = generic(MyOpaque); }
        \\export fn builtin() void { _ = generic(anyopaque); }
    ));
    var buf: [512]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    var i: usize = 0;
    while (s.diagnosticAt(i)) |d| : (i += 1) try d.write(&w);
    try testing.expectEqualStrings(
        \\tmp.zig:2:17: error: opaque return type 'tmp.FooType' not allowed
        \\tmp.zig:1:17: note: opaque declared here
        \\tmp.zig:3:30: error: opaque return type 'tmp.MyOpaque' not allowed
        \\tmp.zig:4:18: note: opaque declared here
        \\tmp.zig:3:30: error: opaque return type 'anyopaque' not allowed
        \\
    , w.buffered());

    _ = try s.request("tmp.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\const O = opaque {};
        \\export fn identity(p: *O) *O { return p; }
    ));
    try testing.expect(s.diagnosticAt(0) == null);
}

test "a discarded function value still requires a non-opaque return type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn probe() u8 { const a: fn () anyopaque = undefined; _ = a; return 42; }
    , "probe"));
}

test "function types and referenced declarations reject uninhabitable parameters" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const O = opaque {};\n";
    inline for (.{ "O", "anyopaque", "noreturn" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(head ++ "export fn probe() u8 { const a: fn (" ++ ty ++ ") void = undefined; _ = a; return 42; }", "probe"));
        try testing.expectError(error.TypeMismatch, s.begin(head ++ "fn bad(x: " ++ ty ++ ") void { _ = x; }\nexport fn probe() u8 { _ = bad; return 42; }", "probe"));
        try testing.expectEqual(2, s.diagnostic.?.location.line);
        try testing.expectEqual(8, s.diagnostic.?.location.column);
        if (ty.len == 1) {
            try testing.expectEqual(1, s.diagnostic.?.notes.len);
            try testing.expectEqual(11, s.diagnostic.?.notes[0].location.column);
        } else try testing.expectEqual(0, s.diagnostic.?.notes.len);
    }
    try tests.checkSource(&s, head ++
        \\fn take(_: *O, _: *anyopaque) noreturn { @compileError("unused body"); }
        \\export fn probe() u8 { _ = take; return 42; }
    , "probe", 42);
}

test "explicit error unions reject opaque and error set payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const O = opaque {}; const E = error{A}; comptime { _ = anyerror!";
    inline for (.{ "anyopaque", "anyerror", "E", "O" }) |payload| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ payload ++ "; } export fn probe() u8 { return 42; }", "probe"));
    }
}

test "referencing a function checks its inferred error union without calling it" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn fail() !anyerror { return error.A; }
        \\comptime { _ = fail; }
        \\export fn probe() u8 { return 42; }
    , "probe"));
}

test "discarding an imported function rechecks its prototype across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const valid = "pub fn read() !u8 { @compileError(\"unused body\"); }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "export fn probe() u8 { _ = @import(\"lib.zig\").read; return 42; }" },
        .{ .path = "lib.zig", .bytes = valid },
    };
    try tests.checkFiles(&s, &files, "probe", 42);
    files[1].bytes = "pub fn read() !anyerror { return error.A; }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "probe"));
    try testing.expectEqualStrings("lib.zig", s.diagnostic.?.file);
    files[1].bytes = valid;
    try tests.checkFiles(&s, &files, "probe", 42);
}

test "opaque pointers and unused invalid types do not require a by-value return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Bad = anyerror!anyopaque;
        \\fn unused() !anyerror { return error.A; }
        \\fn lazy() !*anyopaque { @compileError("unused body"); }
        \\const O = opaque {};
        \\comptime { _ = lazy; _ = anyerror!*anyopaque; _ = anyerror!*O; _ = fn () anyerror; _ = anyerror!*anyerror; }
        \\export fn probe() u8 { const a: fn () *anyopaque = undefined; _ = a; return 42; }
    , "probe", 42);
}

test "reflected enum fields expose their tag type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u32) { first = 1, _ };
        \\const Header = extern struct { kind: Kind, size: u64 };
        \\export fn start() u8 {
        \\    inline for (@typeInfo(Header).@"struct".field_types) |T| {
        \\        switch (@typeInfo(T)) {
        \\            .@"enum" => |e| return @bitSizeOf(e.tag_type),
        \\            else => {},
        \\        }
        \\    }
        \\    return 0;
        \\}
    , "start", 32);
}

test "type queries distinguish selected panic and void without executing either" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    if (@TypeOf(if (true) @panic("stop") else {}) != noreturn) return 1;
        \\    if (@TypeOf(if (false) @panic("stop") else {}) != void) return 2;
        \\    if (@TypeOf(@breakpoint()) != void) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "explicit coercion to a generic void peer preserves equality" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn same(a: anytype, b: anytype) bool {
        \\    const T = @TypeOf(a, b);
        \\    return @as(T, a) == @as(T, b);
        \\}
        \\export fn start() u8 {
        \\    return if (same({}, {})) 0 else 1;
        \\}
    , "start", 0);
}

test "void arguments perform stores once outside type queries" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn consume(_: void) void {}
        \\export fn start() u8 {
        \\    var x: u8 = 5;
        \\    if (@TypeOf(@atomicStore(u8, &x, 9, .unordered)) != void) return 1;
        \\    if (@TypeOf(consume(@atomicStore(u8, &x, 17, .unordered))) != void) return 2;
        \\    consume(@atomicStore(u8, &x, x + 7, .unordered));
        \\    return x;
        \\}
    , "start", 12);
}

test "void arguments perform memory operations in argument order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn consume(_: void, _: void, _: void) void {}
        \\export fn start() u8 {
        \\    var a = [4]u8{ 1, 2, 3, 4 };
        \\    var b = [4]u8{ 10, 20, 30, 40 };
        \\    consume(@memset(a[1..3], 7), @memcpy(&b, &a), @memmove(b[1..4], b[0..3]));
        \\    return b[0] + 2 * b[1] + 3 * b[2] + 4 * b[3];
        \\}
    , "start", 52);
}

test "tagName reads the active type info field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const info = @typeInfo([3]u8);
        \\    return @tagName(info).len * 10 + @tagName(@typeInfo(u8)).len;
        \\}
    , "start", 53);
}

test "a reified result checks its zero-bit field's type before copying runtime fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn Box(comptime m: anytype) type {
        \\            return @Struct(.auto, null, &.{ "types", "n" }, &.{ @TypeOf(m.a), u8 }, &@splat(.{}));
        \\        }
        \\        fn make(comptime m: anytype) Box(m) {
        \\            var b: Box(m) = undefined;
        \\            b.types = m.
    ;
    const suffix =
        \\;
        \\            b.n = 42;
        \\            return b;
        \\        }
        \\    };
        \\    const box = S.make(.{ .a = .{ .T = struct {} }, .b = .{ .T = struct {} } });
        \\    const types = box.types;
        \\    if (types.T == u8) return 0;
        \\    return box.n;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "a" ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "b" ++ suffix, "start"));
}

test "generic calls retain the reflected layout enum declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const std = @import("std");
        \\fn layout(x: anytype) u8 {
        \\    if (@TypeOf(x) != std.lang.Type.ContainerLayout) return 1;
        \\    return if (x == .@"extern") 42 else 2;
        \\}
        \\fn layoutOf(comptime T: type) std.lang.Type.ContainerLayout { return @typeInfo(T).@"struct".layout; }
        \\export fn start() u8 {
        \\    const S = @Struct(.@"extern", null, &.{"n"}, &.{u8}, &.{.{}});
        \\    if (layoutOf(S) != .@"extern") return 3;
        \\    return layout(@typeInfo(S).@"struct".layout);
        \\}
        },
        .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes = "pub const Type = struct { pub const ContainerLayout = enum(u2) { auto, @\"extern\", @\"packed\" }; };" },
    }, "start", 42);
}

test "null forwarded by an inline generic coerces to its optional pointer peer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn check(a: anytype, b: anytype) u8 { return inner(@TypeOf(a, b), a, b); }
        \\fn inner(comptime T: type, a: T, b: T) u8 {
        \\    if (a != null or b != null) return 1;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(@as(?*const anyopaque, null), null); }
    , "start", 42);
}

test "reflected default pointers retain their opaque payload through generic comparison" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn equal(comptime T: type, a: T, b: T) bool {
        \\    if (@typeInfo(@typeInfo(T).pointer.child) != .@"opaque") return false;
        \\    return a == b;
        \\}
        \\fn pair(a: ?*const anyopaque, b: ?*const anyopaque) bool {
        \\    if (a) |x| {
        \\        if (b) |y| return equal(@TypeOf(x, y), x, y);
        \\        return false;
        \\    }
        \\    return b == null;
        \\}
        \\export fn start() u8 {
        \\    const A = @Struct(.auto, null, &.{"x"}, &.{u8}, &@splat(.{}));
        \\    const info = @typeInfo(A).@"struct";
        \\    if (!pair(null, info.field_attrs[0].default_value_ptr)) return 1;
        \\    if (@TypeOf(info.field_attrs[0].default_value_ptr) != ?*const anyopaque) return 3;
        \\    const attrs = @typeInfo(struct { comptime u32 = 1, u8 }).@"struct".field_attrs;
        \\    if (@TypeOf(attrs[0].default_value_ptr) != ?*const anyopaque) return 4;
        \\    if (@TypeOf(attrs[1].default_value_ptr) != ?*const anyopaque) return 5;
        \\    if (attrs[0].default_value_ptr == null or attrs[1].default_value_ptr != null) return 6;
        \\    var a: u8 = 1;
        \\    var b: u8 = 2;
        \\    if (!pair(&a, &a) or pair(&a, &b) or pair(null, &a)) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "reflected declarations pass as a slice of sentinel names" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(names: []const [:0]const u8) u8 {
        \\    if (names.len != 2) return 1;
        \\    return names[1][0] + 48 - names[0][0];
        \\}
        \\export fn start() u8 {
        \\    const O = opaque { pub const hello = 1; const hidden = 2; pub const bye = 3; };
        \\    return check(@typeInfo(O).@"opaque".decl_names);
        \\}
    , "start", 42);
}

test "dependent parameters use the inferred slice's pointer and length" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(a: anytype, b: @TypeOf(a)) u8 { return b[1] + a[0]; }
        \\fn values(a: [:0]const u8, b: [:0]const u8) u8 { return check(a, b); }
        \\export fn start() u8 { return values("!x", "y\x09"); }
    , "start", 42);
}

test "computed field names assign union constants to nested fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Table = union(enum) {
        \\    rows: []const Row,
        \\    single: u8,
        \\    const Row = struct { value: u8 };
        \\    const init_left: Table = .{ .rows = &[2]Table.Row{ .{ .value = 3 }, .{ .value = 17 } } };
        \\    const init_right: Table = .{ .rows = &[1]Table.Row{.{ .value = 25 }} };
        \\};
        \\const State = struct { table: Table };
        \\const Pair = struct { left: State, right: State };
        \\fn set(pair: *Pair, comptime side: enum { left, right }) void {
        \\    const name = @tagName(side);
        \\    @field(pair, name).table = @field(Table, "init_" ++ name);
        \\}
        \\export fn start() u8 {
        \\    var pair: Pair = undefined;
        \\    set(&pair, .left);
        \\    set(&pair, .right);
        \\    return pair.left.table.rows[1].value + pair.right.table.rows[0].value;
        \\}
    , "start", 42);
}

test "computed field names select storage, declarations and union tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { value: u8, const answer = 42; };
        \\const U = union(enum) { first: void, second: u8 };
        \\export fn start() u8 {
        \\    var s = S{ .value = 9 };
        \\    if (@field(s, "va" ++ "l" ++ "ue") != 9) return 0;
        \\    if (@field(U, "sec" ++ "ond") != U.second) return 1;
        \\    @field(s, "val" ++ "ue") = @field(S, "an" ++ "swer");
        \\    return s.value;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(
        \\const U = union(enum) { first: void, second: u8 };
        \\const V = union(enum) { first: void, second: u8 };
        \\export fn start() u8 { return @intFromBool(@field(U, "sec" ++ "ond") == V.second); }
    , "start"));
}

test "a namespace constant retains its declared type when undefined" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct { const T: type = undefined; };
        \\    return if (@TypeOf(S.T) == type and @TypeOf(undefined) != type) 42 else 0;
        \\}
    , "start", 42);
}

test "an undefined nested self local uses the constructor result layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Part = struct {
        \\    pub const Name = struct {
        \\        bytes: [4]u8,
        \\        pub fn fromSlice(text: []const u8) Name {
        \\            var result: Name = undefined;
        \\            @memcpy(result.bytes[0..text.len], text);
        \\            return result;
        \\        }
        \\    };
        \\};
        \\export fn start() u8 {
        \\    const a = Part.Name.fromSlice("abc*");
        \\    return a.bytes[3];
        \\}
    , "start", 42);
}

test "a qualified annotation supplies the nested type for a fallible constructor" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Part = struct {
        \\    n: u8,
        \\    pub const Name = struct {
        \\        index: u8,
        \\        pub fn fromSlice(text: []const u8) error{Empty}!Name {
        \\            if (text.len == 0) return error.Empty;
        \\            return .{ .index = text[0] };
        \\        }
        \\    };
        \\};
        \\fn resolve(text: []const u8) error{Empty}!u8 {
        \\    const name: Part.Name = try .fromSlice(text);
        \\    return name.index;
        \\}
        \\export fn start() u8 {
        \\    const a = resolve("*") catch return 1;
        \\    _ = resolve("") catch return a;
        \\    return 0;
        \\}
    , "start", 42);
}

test "anonymous array records retain a qualified reflected union tag" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api =
        \\pub const Address = union(enum) {
        \\    v4: u8, v6: u16,
        \\    pub const Family = @typeInfo(Address).@"union".tag_type.?;
        \\};
        \\pub const Kind = enum(u8) { a = 1, b =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Address = api.Address;
        \\export fn start() u8 {
        \\    const rows: [2]struct { af: Address.Family, k: api.Kind } = .{
        \\        .{ .af = .v6, .k = .a }, .{ .af = .v4, .k = .b },
        \\    };
        \\    var sum: u8 = 0;
        \\    for (rows) |row| {
        \\        if (row.af == .v4) sum += @intFromEnum(row.k);
        \\    }
        \\    return sum;
        \\}
        },
        .{ .path = "api.zig", .bytes = api ++ "28 };" },
    };
    try tests.checkFiles(&s, &files, "start", 28);
    files[1].bytes = api ++ "42 };";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "the C calling convention coerces to its target's union tag" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const std = @import("std");
        \\fn read(tag: std.lang.CallingConvention.Tag) u8 { return @backingInt(tag); }
        \\export fn start() u8 { return read(std.lang.CallingConvention.c); }
        },
        .{ .path = "std:std.zig", .bytes = lang_import },
        .{ .path = "std:lang.zig", .bytes =
        \\const builtin = @import("builtin");
        \\pub const CallingConvention = union(enum(u8)) {
        \\    auto, aarch64_aapcs, x86_64_sysv,
        \\    pub const Tag = @typeInfo(CallingConvention).@"union".tag_type.?;
        \\    pub const c = builtin.target.cCallingConvention().?;
        \\};
        },
    }, "start", 2);
}

test "a borrowed builtin target selects the architecture in the callee" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const std = @import("std");
        \\const builtin = @import("builtin");
        \\fn matches(t: *const std.Target) bool {
        \\    return switch (t.cpu.arch) {
    ;
    const suffix =
        \\        => true, else => false,
        \\    };
        \\}
        \\export fn start() u8 { return if (matches(&builtin.target)) 42 else 17; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = prefix ++ ".x86_64" ++ suffix },
        .{ .path = "std:std.zig", .bytes = "pub const Target = @import(\"Target.zig\");" },
        .{ .path = "std:Target.zig", .bytes = "cpu: Cpu, pub const Cpu = struct { arch: enum { x86_64, aarch64 } };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = prefix ++ ".aarch64" ++ suffix;
    try tests.checkFiles(&s, &files, "start", 17);
    files[0].bytes = prefix ++ ".x86_64, .invalid" ++ suffix;
    try testing.expectError(error.UnsupportedExpression, s.beginFiles(&files, "start"));
    inline for (.{ "*std.Target", "*const Other" }) |ty| {
        files[0].bytes =
            \\const std = @import("std");
            \\const builtin = @import("builtin");
            \\const Other = struct { cpu: std.Target.Cpu };
            \\fn matches(t:
        ++ ty ++ ") bool { return switch (t.cpu.arch) { .x86_64" ++ suffix;
        try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    }
}

test "target searches check every selected element and skip dead lists across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const std = @import("std");
        \\const b = @import("builtin");
        \\const found: bool = search: {
        \\    const allowed: []const std.Target.Cpu.Arch = switch (b.target.os.tag) {
        \\        .windows => &.{ .invalid },
        \\        .linux => &.{
    ;
    const suffix =
        \\        },
        \\        else => @compileError("inactive"),
        \\    };
        \\    for (allowed) |a| {
        \\        if (a == b.target.cpu.arch) break :search true;
        \\    }
        \\    break :search false;
        \\};
        \\export fn start() u8 { return if (found) 42 else 17; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = prefix ++ ".arm, .x86_64" ++ suffix },
        .{ .path = "std:std.zig", .bytes = "" },
    };
    const hit = try s.compileFiles(&files, "start");
    defer gpa.free(hit);
    if (tests.native) try tests.execute(hit, .{ .exited = 42 });
    files[0].bytes = prefix ++ ".x86_64, .invalid" ++ suffix;
    try testing.expectError(error.InvalidBackendMember, s.compileFiles(&files, "start"));
    files[0].bytes = prefix ++ ".arm, .aarch64" ++ suffix;
    const miss = try s.compileFiles(&files, "start");
    defer gpa.free(miss);
    if (tests.native) try tests.execute(miss, .{ .exited = 17 });
    var fresh = Session.init(gpa);
    defer fresh.deinit();
    const clean = try fresh.compileFiles(&files, "start");
    defer gpa.free(clean);
    try testing.expectEqualSlices(u8, clean, miss);
}

test "target type functions select the nominal pointee across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const std = @import("std");
        \\const b = @import("builtin");
        \\const os = b.os.tag;
        \\const arch = b.cpu.arch;
        \\const Selected = choose(os, arch);
        \\fn read(p: *const Selected) u8 { return p.n; }
        \\export fn start() u8 { const x: Selected = .{}; return read(&x); }
        \\fn choose(system: std.Target.Os.Tag, cpu: std.Target.Cpu.Arch) type {
        \\    return switch (std.Target.ObjectFormat.default(system, cpu)) {
        \\        .elf => switch (system) { .windows => void, else =>
    ;
    const suffix = " }, else => void }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = prefix ++ "@import(\"a.zig\")" ++ suffix },
        .{ .path = "std:std.zig", .bytes = "" },
        .{ .path = "a.zig", .bytes = "n: u8 = 42," },
        .{ .path = "b.zig", .bytes = "n: u8 = 17," },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = prefix ++ "@import(\"b.zig\")" ++ suffix;
    try tests.checkFiles(&s, &files, "start", 17);
}

test "an imported file struct folds only the selected return stores into comptime fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const Self = @This();
        \\pub fn from(comptime T: type) Self {
        \\    return switch (T) {
        \\        f32 => .{ .bits = 23, .min = -10 },
        \\        f64 => .{ .min = -22, .bits = 52 },
        \\        else => @compileError("unexpected type"),
        \\    };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Info = @import("Info.zig");
        \\fn add(x: u8, comptime n: u8) u8 { return x + n; }
        \\export fn start() u8 {
        \\    const a = Info.from(f32);
        \\    const b = Info.from(f64);
        \\    if (a.min != -10 or b.min != -22) return 0;
        \\    return add(4, a.bits + 3) + add(7, b.bits + 3);
        \\}
        },
        .{ .path = "Info.zig", .bytes = "bits: comptime_int, min: comptime_int,\n" ++ body },
    };
    try tests.checkFiles(&s, &files, "start", 92);
    files[1].bytes = "bits: comptime_int, min: type,\n" ++ body;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "grouped type info prongs guard a declaration lookup" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Item = @import("item.zig");
        \\pub const Score = struct {
        \\    n: u8,
        \\    pub fn init(n: u8) Score { return .{ .n = n }; }
        \\};
        \\fn score(comptime T: type) Score {
        \\    switch (@typeInfo(T)) {
        \\        .@"struct", .@"enum", .@"union" => {
        \\            if (@hasDecl(T, "score")) return T.score;
        \\        },
        \\        else => {},
        \\    }
        \\    return Score.init(1);
        \\}
        \\fn scoreValue(value: anytype) u8 { return score(@TypeOf(value)).n; }
        \\export fn start() u8 {
        \\    const Row = struct { item: Item };
        \\    const T = @typeInfo(Row).@"struct".field_types[0];
        \\    if (scoreValue(Item{ .bytes = "abc" }) != 40) return 0;
        \\    return score(T).n + score(Score).n + score(u8).n;
        \\}
        },
        .{ .path = "item.zig", .bytes =
        \\bytes: []const u8,
        \\const root = @import("root.zig");
        \\pub const score = root.Score.init(40);
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "type info switches reflect the bound record's declaring file across layout edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("types.zig").R;
        \\fn score(comptime T: type) u8 {
        \\    switch (@typeInfo(T)) {
        \\        .@"struct" => |info| return if (info.layout == .@"extern") 40 else 10,
        \\        else => return 2,
        \\    }
        \\}
        \\export fn start() u8 { return score(R) + score(u8); }
        },
        .{ .path = "types.zig", .bytes = "pub const R = extern struct { n: u8 };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const R = struct { n: u8 };";
    try tests.checkFiles(&s, &files, "start", 12);
    try testing.expect(s.committed.?.reused != 0);
}

test "constant exits select a local type before returning it" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn choose(comptime T: type) type {
        \\            const Result = blk: {
        \\                if (@sizeOf(T) <= @sizeOf(u16)) break :blk void;
        \\                break :blk T;
        \\            };
        \\            return Result;
        \\        }
        \\    };
        \\    const A = S.choose(u16);
        \\    if (A != void) return 1;
        \\    if (S.choose(u32) != u32) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "constant exits skip unrelated switch types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const key = 7;
        \\        fn choose(comptime T: type) type {
        \\            return switch (key) {
        \\                6 => struct { field: T.missing },
        \\                7 => T,
        \\                else => unreachable,
        \\            };
        \\        }
        \\    };
        \\    if (S.choose(u16) != u16) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "constant exits in member initializers respect both paths" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const a = blk: {
        \\            if (true) { break :blk @as(u8, 35); }
        \\            break :blk @as(u8, 1);
        \\        };
        \\        const b = blk: {
        \\            if (false) break :blk @as(u8, 2);
        \\            break :blk @as(u8, 7);
        \\        };
        \\    };
        \\    return S.a + S.b;
        \\}
    , "start", 42);
}

test "implicit comptime integer arguments specialize a runtime result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn sub(x: comptime_int, y: comptime_int) u8 { return x - y; }
        \\export fn start() u8 { return comptime sub(51, 9); }
    , "start", 42);
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\fn idInt(x: comptime_int) u8 { return x; }
        \\export fn start() u8 { var x: u8 = 42; _ = &x; return idInt(x); }
    , "start"));
}

test "inline type result preserves runtime writes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn set(x: *u8, y: *const u8) type { x.* = y.*; return f32; }
        \\export fn start() u8 {
        \\    var a: u8 = 1;
        \\    const b: u8 = 42;
        \\    const T = set(&a, &b);
        \\    return if (T == f32) a else 0;
        \\}
    , "start", 42);
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\fn select(x: u8) type { return if (x == 1) u8 else i8; }
        \\export fn start() u8 { var x: u8 = 1; _ = &x; const T = select(x); return @sizeOf(T); }
    , "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\inline fn select(x: u8) type { return if (x == 1) u8 else i8; }
        \\export fn start() u8 { var x: u8 = 1; _ = &x; const T = select(x); return @sizeOf(T); }
    , "start"));
}

test "singleton results keep their declared types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn nil(x: @TypeOf(null)) @TypeOf(null) { return x; }
        \\fn undef(comptime x: @TypeOf(undefined)) @TypeOf(undefined) { return x; }
        \\fn zero(x: u0) u8 { return @as(u8, 42) + x; }
        \\export fn start() u8 {
        \\    if (@TypeOf(nil(null)) != @TypeOf(null)) return 1;
        \\    const v = comptime undef(undefined);
        \\    if (@TypeOf(v) != @TypeOf(undefined)) return 2;
        \\    return zero(v);
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn bad(comptime x: @TypeOf(null)) @TypeOf(undefined) { return x; }
        \\export fn start() u8 { _ = bad(null); return 0; }
    , "start"));
}

test "comptime-only record receiver reads a constant snapshot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        a: u8,
        \\        fn b(comptime self: @This()) u8 { return self.a; }
        \\    };
        \\    const x = S{ .a = 42 };
        \\    return x.b();
        \\}
    , "start", 42);
}

test "comptime-only record returns preserve type and integer fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Wrapper = struct { T: type, n: comptime_int };
        \\fn wrap(comptime T: type) Wrapper { return Wrapper{ .n = 35, .T = T }; }
        \\export fn start() u8 {
        \\    const w = wrap(i32);
        \\    if (w.T != i32 or wrap(u8).T != u8) return 1;
        \\    return w.n + 7;
        \\}
    , "start", 42);
}

test "comptime-only record tuple result coerces fixed fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn getTuple() struct { comptime_int } {
        \\            return struct { comptime comptime_int = 42 }{42};
        \\        }
        \\    };
        \\    const x = S.getTuple();
        \\    return x.@"0";
        \\}
    , "start", 42);
}

test "address of runtime field in comptime-only record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Mixed = struct { T: type, n: u8 };
        \\    const m: Mixed = .{ .T = i17, .n = 42 };
        \\    var p: *const u8 = undefined;
        \\    p = &m.n;
        \\    return p.*;
        \\}
    , "start", 42);
}

test "a fixed record flag skips the dead tail of a destructure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = struct { stop: bool };
        \\const S = struct { comptime flags: Flags = .{ .stop = true }, n: u8 };
        \\fn bad() u8 { @compileError("unreachable fallback"); }
        \\fn run(s: *S, a: ?u8) u8 {
        \\    fallback: {
        \\        const n: u8, const owned: bool = val: {
        \\            if (a) |x| break :val .{ x, false };
        \\            if (s.flags.stop) break :fallback;
        \\            break :val .{ bad(), true };
        \\        };
        \\        return if (owned) 1 else n;
        \\    }
        \\    return s.n;
        \\}
        \\export fn start() u8 { var s: S = .{ .n = 23 }; return run(&s,19)+run(&s,null); }
    , "start", 42);
}

test "a guarded outer break skips the consumer of a destructured slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(a: ?[]const u8, b: bool) u8 {
        \\    fallback: {
        \\        const n: []const u8, var owned: bool = val: {
        \\            if (a) |x| break :val .{ x, false };
        \\            if (b) break :fallback;
        \\            break :val .{ "\x0a", true };
        \\        };
        \\        if (owned) { owned = false; return n[0]+1; }
        \\        return n[0];
        \\    }
        \\    return 12;
        \\}
        \\export fn start() u8 { return run("\x13",true)+run(null,true)+run(null,false); }
    , "start", 42);
}

test "a comptime record field selects a named configuration and fills omitted flags" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const root = @import("root");
        \\const Config = struct { yes: bool = false, other: bool = false };
        \\const S = struct { comptime cfg: Config = if (@hasDecl(root, "config")) root.config else .{}, n: u8 };
        \\fn get(s: *S) u8 { return if (s.cfg.yes and !s.cfg.other) s.n else 1; }
        \\export fn start() u8 { var s: S = .{ .n = 42 }; return get(&s); }
    ;
    try tests.checkSource(&s, source ++ "pub const config: Config = .{ .yes = true };", "start", 42);
    try tests.checkSource(&s, source, "start", 1);
}

test "equal stores preserve inferred defaults across global, local and captured tuples" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const base: u8 = 9;
        \\var t = .{ base, base };
        \\var r = .{ .k = base };
        \\export fn start() u8 {
        \\    t[1] = 9;
        \\    r.k = base;
        \\    comptime var z = .{ 3, 8 };
        \\    z = .{ 3, 8 };
        \\    var x: u8 = 12;
        \\    _ = &x;
        \\    const T = @TypeOf(.{ @as(u8, 30), x });
        \\    const S = struct { fn sum(v: T) u8 { return v[0] + v[1]; } };
    ;
    try tests.checkSource(&s, head ++ "return S.sum(.{ 30, x }); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "return S.sum(.{ 31, x }); }", "start"));
    try testing.expectEqualStrings("value stored in comptime field does not match the default value of the field", s.diagnostic.?.reason.lowering);
}

test "a mutable function pointer carries an address but cannot store a function at runtime" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const p: *align(1) fn () void = @ptrFromInt(37);
    ;
    try tests.checkSource(&s, head ++ "return @intCast(@intFromPtr(p)); }", "start", 37);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "p.* = undefined; return 0; }", "start"));
    try testing.expectEqualStrings("cannot store comptime-only type 'fn () void' at runtime", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("operation is runtime due to this pointer", s.diagnostic.?.notes[0].message);
}

test "object errors include fixed fields checked in a later specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\export fn first() void {
        \\    const p: *comptime_int = @ptrFromInt(16);
        \\    p.* = undefined;
        \\}
        \\export fn second() void {
        \\    const S = struct {
        \\        comptime k: bool = true,
        \\        fn make(comptime k: bool) @This() { return @This(){ .k = k }; }
        \\    };
        \\    _ = S.make(false);
        \\}
    ));
    try testing.expectEqualStrings("cannot store comptime-only type 'comptime_int' at runtime", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("operation is runtime due to this pointer", s.diagnostic.?.notes[0].message);
    const d = s.diagnosticAt(1) orelse return error.ExpectedDiagnostic;
    try testing.expectEqual(8, d.location.line);
    try testing.expectEqual(7, d.notes[0].location.line);
    try testing.expectEqualStrings("default value set here", d.notes[0].message);
}

test "an inactive comptime-only union field requires a known payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\const U = union { n: u8, T: type };
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    _ = &n;
        \\    const u = U{ .n = n };
        \\    _ = u;
        \\    return 0;
        \\}
    , "start"));
    const d = s.diagnostic.?;
    try testing.expectEqual(3, d.notes.len);
    try testing.expectEqualStrings("unable to resolve comptime value", d.reason.lowering);
    try testing.expectEqualStrings("initializer of comptime-only union 'root.U' must be comptime-known", d.notes[0].message);
    try testing.expectEqualStrings("types are not available at runtime", d.notes[2].message);
}

test "unionInit requires a known payload for comptime-only tagged unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\const U = union(enum) { big: comptime_int, n: u8 };
        \\export fn start() u8 {
        \\    var n: u8 = 17;
        \\    _ = &n;
        \\    const u = @unionInit(U, "n", n);
        \\    return u.n;
        \\}
    , "start"));
}

test "comptime-only union checks the elements of an array payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const U = union { pair: [2]u8, T: type }; export fn start() u8 { ";
    const body = "const u = U{ .pair = .{ 3, x } }; return u.pair[1]; }";
    try testing.expectError(error.RuntimeArgument, s.begin(head ++ "var x: u8 = 19; _ = &x; " ++ body, "start"));
    try tests.checkSource(&s, head ++ "const x: u8 = 19; " ++ body, "start", 19);
}

test "comptime-only union accepts constants and ordinary union accepts runtime payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Meta = union { n: u8, T: type };
        \\const U = union { n: u8, other: u16 };
        \\export fn start() u8 {
        \\    const n: u8 = 23;
        \\    const a = Meta{ .n = n };
        \\    var x: u8 = 19;
        \\    _ = &x;
        \\    const b = U{ .n = x };
        \\    return a.n + b.n;
        \\}
    , "start", 42);
}

test "comptime-only record rejects runtime fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\export fn start() u8 {
        \\    const Mixed = struct { T: type, n: u8 };
        \\    var n: u8 = 42;
        \\    _ = &n;
        \\    const m: Mixed = .{ .T = i17, .n = n };
        \\    return m.n;
        \\}
    , "start"));
    try testing.expectEqual(3, s.diagnostic.?.notes.len);
    try testing.expectEqualStrings("struct requires comptime because of this field", s.diagnostic.?.notes[1].message);
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\const Wrapper = struct { T: type, n: comptime_int };
        \\export fn start() u8 {
        \\    var n: u8 = 42;
        \\    _ = &n;
        \\    const w = Wrapper{ .T = u8, .n = n };
        \\    return w.n;
        \\}
    , "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\export fn start() u8 {
        \\    const S = struct {
        \\        a: u8,
        \\        fn b(comptime self: @This()) u8 { return self.a; }
        \\    };
        \\    var x = S{ .a = 42 };
        \\    x.a = 13;
        \\    return x.b();
        \\}
    , "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\const Wrapper = struct { T: type };
        \\fn wrap(n: u8) Wrapper { return .{ .T = if (n == 42) i32 else u8 }; }
        \\export fn start() u8 {
        \\    var n: u8 = 42;
        \\    _ = &n;
        \\    return @intFromBool(wrap(n).T == i32);
        \\}
    , "start"));
}

test "dependent parameters preserve the inferred slice sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(a: anytype, b: @TypeOf(a)) u8 {
        \\    return a[0] + b[1] + b[b.len];
        \\}
        \\export fn start() u8 {
        \\    const a: [:0]const u8 = "A";
        \\    return read(a, "xy");
        \\}
    , "start", 186);
}

test "reflected declaration names pass as slices of sentinel strings" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime T: type, names: []const T) u8 {
        \\    if (names.len == 0) return 1;
        \\    return names[1][1];
        \\}
        \\export fn start() u8 {
        \\    const O = opaque { pub const x = 1; pub const aZ = 2; };
        \\    const E = opaque {};
        \\    return read([:0]const u8, @typeInfo(O).@"opaque".decl_names) + read([:0]const u8, @typeInfo(E).@"opaque".decl_names);
        \\}
    , "start", 91);
}

test "reflected container layouts retain their enum type through anytype" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Type = @import("std").builtin.Type;
        \\fn equal(a: anytype, b: anytype) bool {
        \\    if (@TypeOf(a) != @TypeOf(b)) return false;
        \\    return a == b;
        \\}
        \\export fn start() u8 {
        \\    const A = @Struct(.auto, null, &.{}, &.{}, &.{});
        \\    const layout = @typeInfo(A).@"struct".layout;
        \\    if (!equal(Type.ContainerLayout.auto, layout)) return 1;
        \\    if (equal(Type.ContainerLayout.@"packed", layout)) return 2;
        \\    return 42;
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "std:std.zig", .bytes = "pub const builtin = lang; pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes = "pub const Type = union(enum) { pub const ContainerLayout = enum(u2) { auto, @\"extern\", @\"packed\" }; };" },
    }, "start", 42);
}

test "@Struct optional defaults retain the captured value and allow overrides" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Row(comptime T: type, comptime initial: ?T) type {
        \\    const ptr: ?*const anyopaque = if (initial) |v| @ptrCast(&v) else null;
        \\    return @Struct(.auto, null, &.{ "first", "last" }, &@splat(T), &@splat(.{ .default_value_ptr = ptr }));
        \\}
        \\export fn start() u8 {
        \\    const a: Row(?u32, @as(?u32, null)) = .{ .last = 5 };
        \\    const b: Row(?u32, 37) = .{};
        \\    if (a.first != null) return 1;
        \\    return @intCast(a.last.? + b.first.?);
        \\}
    , "start", 42);
}

test "@Struct uses the erased optional slice default in inline attributes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Row(comptime T: type, comptime initial: ?T) type {
        \\    const ptr: ?*const anyopaque = if (initial) |v| @ptrCast(&v) else null;
        \\    return @Struct(.auto, null, &.{ "first", "last" }, &@splat(T), &@splat(.{ .default_value_ptr = ptr }));
        \\}
        \\export fn start() u8 {
        \\    const a: Row(?[]const u8, @as(?[]const u8, null)) = .{ .last = "*" };
        \\    if (a.first != null) return 1;
        \\    if (@field(a, "first")) |*v| return @intCast(v.len);
        \\    if (@field(a, "last")) |*v| { const text = v.*; return text[0]; }
        \\    return 2;
        \\}
    , "start", 42);
}

test "extern record padding from a type function shares offsets with the next field when empty" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Endian = enum { big, little };
        \\fn Pad(endian: Endian) type {
        \\    return if (@sizeOf(usize) == 8 and endian == .little) u32 else u0;
        \\}
        \\const Header = extern struct {
        \\    name: usize, namelen: u32, iov: usize,
        \\    pad0: Pad(.big) = 0, iovlen: u32, pad1: Pad(.little) = 0,
        \\    control: usize,
        \\    pad2: Pad(.big) = 0, controllen: u32, pad3: Pad(.little) = 0,
        \\    flags: u32,
        \\};
        \\export fn start() u8 {
        \\    var h: Header = .{ .name = 0, .namelen = 0, .iov = 0, .iovlen = 17,
        \\        .control = 0, .controllen = 25, .flags = 0 };
        \\    if (@sizeOf(Header) != 56 or @alignOf(Header) != 8) return 1;
        \\    if (@offsetOf(Header, "pad0") != 24 or @offsetOf(Header, "iovlen") != 24 or @offsetOf(Header, "pad1") != 28) return 2;
        \\    if (@offsetOf(Header, "pad2") != 40 or @offsetOf(Header, "controllen") != 40 or @offsetOf(Header, "pad3") != 44) return 3;
        \\    if (@offsetOf(Header, "flags") != 48 or h.pad1 != 0 or h.pad3 != 0) return 4;
        \\    h.iovlen += h.controllen;
        \\    return @intCast(h.iovlen);
        \\}
    , "start", 42);
}

test "@Struct keeps declaration order separate from storage order and type identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const A = @Struct(.auto, null, &.{ "x", "y" }, &.{ u8, u32 }, &@splat(.{}));
        \\    const B = @Struct(.auto, null, &.{ "x", "y" }, &.{ u8, u32 }, &@splat(.{}));
        \\    if (A == B) return 1;
        \\    if (@offsetOf(A, "x") != 4 or @offsetOf(A, "y") != 0) return 2;
        \\    var a = A{ .x = 2, .y = 5 };
        \\    a.y += 1;
        \\    if (@TypeOf(a) != A or a.y != 6) return 3;
        \\    const C = @Struct(.@"extern", null, &.{ "x", "y" }, &.{ u8, u32 },
        \\        &.{ .{}, .{ .@"align" = @alignOf(u64), .default_value_ptr = &@as(u32, 37) } });
        \\    const info = @typeInfo(C).@"struct";
        \\    if (@offsetOf(C, "y") != 8 or @sizeOf(C) != 16 or @alignOf(C) != 8) return 4;
        \\    if (info.field_attrs[1].@"align".? != 8 or info.field_attrs[0].@"align" != null) return 5;
        \\    if (info.field_types[0] != u8 or info.field_names[1][0] != 'y') return 6;
        \\    const c = C{ .x = 5 };
        \\    if (c.y != 37) return 7;
        \\    const E = @Struct(.auto, null, &.{}, &.{}, &.{});
        \\    if (@sizeOf(E) != 0 or @typeInfo(E).@"struct".is_tuple) return 8;
        \\    return 42;
        \\}
    , "start", 42);
}

test "@Struct boolean defaults preserve true and false under overrides" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = @Struct(.auto, null, &.{ "x", "y", "z" }, &@splat(bool), &.{
        \\    .{ .default_value_ptr = &false }, .{ .default_value_ptr = &true }, .{ .default_value_ptr = &true },
        \\});
        \\export fn start() u8 {
        \\    const flags: Flags = .{ .y = false };
        \\    return if (!flags.x and !flags.y and flags.z) 42 else 1;
        \\}
    , "start", 42);
}

test "reified packed flags survive default initialization and record returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { x: u8, y: u16, z: usize };
        \\const Flags = @Struct(.@"packed", null, @typeInfo(Options).@"struct".field_names,
        \\    &@splat(bool), &@splat(.{ .default_value_ptr = &false }));
        \\const Result = struct { flags: Flags, value: u8 };
        \\noinline fn make(b: bool) Result {
        \\    if (!b) return .{ .flags = .{}, .value = 2 };
        \\    var flags: Flags = .{};
        \\    flags.y = b;
        \\    return .{ .flags = flags, .value = 40 };
        \\}
        \\export fn start() u8 {
        \\    const a = make(false);
        \\    const b = make(true);
        \\    if (a.flags.y or !b.flags.y or b.flags.x or b.flags.z) return 1;
        \\    return a.value + b.value;
        \\}
    , "start", 42);
}

test "@Struct reflects packed defaults and the exact slice of a field name" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const T = @Struct(.@"packed", null, &.{ "Ax!"[1..2], "y" }, &.{ u8, u32 },
        \\        &.{ .{ .default_value_ptr = &@as(u8, 3) }, .{ .default_value_ptr = &@as(u32, 5) } });
        \\    const info = @typeInfo(T).@"struct";
        \\    if (info.layout != .@"packed" or @bitSizeOf(T) != 40) return 1;
        \\    if (info.field_attrs[0].defaultValue(info.field_types[0]).? != 3) return 2;
        \\    if (info.field_attrs[1].defaultValue(info.field_types[1]).? != 5) return 3;
        \\    if (info.field_names[0].len != 1 or info.field_names[0][0] != 'x') return 4;
        \\    return 42;
        \\}
    , "start", 42);
}

test "@Struct snapshots comptime slice captures across iterator edits" {
    const body =
        \\fn Names(comptime T: type) type {
        \\    return struct {
        \\        text: []const T,
        \\        index: usize,
        \\        fn take(self: *@This()) ?[]const T {
        \\            if (self.index == self.text.len) return null;
        \\            const begin = self.index;
        \\            while (self.text[self.index] != ':') self.index += 1;
        \\            self.index += 1;
        \\            return self.text[begin..self.index - 1];
        \\        }
        \\    };
        \\}
        \\fn names(comptime T: type) Names(T) { return .{ .text = text, .index = 1 }; }
        \\fn answer() u8 { return 42; }
        \\export fn start() u8 {
        \\    comptime {
        \\        var it = names(u8);
        \\        var labels: []const []const u8 = &.{};
        \\        while (it.take()) |name| {
        \\            labels = labels ++ @as([]const []const u8, &.{name});
        \\        }
        \\        if (it.index != text.len) unreachable;
        \\        const T = @Struct(.auto, null, labels, &@splat(usize), &@splat(.{}));
        \\        const fields = @typeInfo(T).@"struct".field_names;
        \\        if (fields.len != 3 or fields[0].len != 1 or fields[1].len != 3 or fields[2].len != 2) unreachable;
        \\        if (fields[0][0] != 'a' or fields[1][0] != 'b' or fields[1][1] != 'c' or fields[1][2] != 'd') unreachable;
        \\        if (fields[2][0] != 'e' or fields[2][1] != 'f') unreachable;
        \\    }
        \\    return answer();
        \\}
    ;
    const good = "const text = \"!a:bcd:ef:\";\n" ++ body;
    const bad = "const text = \"!a:bXd:ef:\";\n" ++ body;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, good, "start", 42);
    try testing.expectError(error.ReachedUnreachable, s.compile(bad, "start"));
    try testing.expectError(error.ReachedUnreachable, s.compile("const text = \"!ab:cd:ef:\";\n" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.compile("const text = \"!a:bcd:a:\";\n" ++ body, "start"));
    try tests.checkSource(&s, "const text = \"?a:bcd:ef:\";\n" ++ body, "start", 42);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "returned types compare by declaration and captures across alias edits" {
    const body =
        \\const A = struct { x: u8 };
        \\const B = struct { x: u8 };
        \\fn Box(comptime T: type) type { return struct { value: T }; }
        \\fn Other(comptime T: type) type { return struct { value: T }; }
        \\fn Width(comptime T: type) type {
        \\    const bits = @typeInfo(T).int.bits;
        \\    return struct { x: @Int(.unsigned, bits) };
        \\}
        \\fn isBox(comptime T: type) bool { return T == Box(u8); }
        \\export fn start() u8 {
        \\    const X = Box(A);
        \\    const Alias = X;
        \\    if (Alias != Box(A) or X == Other(A)) return 1;
        \\    if (Box(u64) == Box(c_ulong)) return 2;
        \\    if (Width(i8) != Width(u8) or Width(i8) == Width(i16)) return 3;
        \\    if (!isBox(Box(u8)) or isBox(Other(u8))) return 4;
        \\    return if (Box(Selected) == X) 42 else 17;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, "const Selected = A;\n" ++ body, "start", 42);
    try tests.checkSource(&s, "const Selected = B;\n" ++ body, "start", 17);
    try tests.checkSource(&s, "const Selected = A;\n" ++ body, "start", 42);
}

test "instantiated records compare by captured values across width edits" {
    const body =
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn Wrap(comptime I: type) type {
        \\            const bits = @typeInfo(I).int.bits;
        \\            return struct { x: @Int(.unsigned, bits) };
        \\        }
        \\        fn Tagged(comptime tag: u8) type {
        \\            return struct { x: u8, const id = tag; };
        \\        }
        \\    };
        \\    const a: S.Wrap(u8) = .{ .x = 10 };
        \\    const b: S.Wrap(Selected) = .{ .x = 10 };
        \\    comptime { if (@TypeOf(a) != S.Wrap(i8)) @compileError("wrong wrapper"); }
        \\    if (S.Wrap(u8) == S.Wrap(u16) or a.x != b.x) return 1;
        \\    if (S.Tagged(1) == S.Tagged(2)) return 2;
        \\    return if (@TypeOf(a) == @TypeOf(b)) 42 else 17;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, "const Selected = i8;\n" ++ body, "start", 42);
    try tests.checkSource(&s, "const Selected = i16;\n" ++ body, "start", 17);
    try tests.checkSource(&s, "const Selected = i8;\n" ++ body, "start", 42);
}

test "anonymous struct identity includes the site and comptime values across edits" {
    const body =
        \\fn Anon(comptime x: anytype) type {
        \\    const val = .{ .a = "hello", .b = x };
        \\    return @TypeOf(val);
        \\}
        \\export fn start() u8 {
        \\    const A = Anon(123);
        \\    if (A == Anon(456) or A == Anon(@as(u8, 123))) return 1;
        \\    if (A == @TypeOf(.{ .a = "hello", .b = 123 })) return 2;
        \\    return if (A == Anon(selected)) 42 else 17;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, "const selected = 123;\n" ++ body, "start", 42);
    try tests.checkSource(&s, "const selected = 456;\n" ++ body, "start", 17);
    try tests.checkSource(&s, "const selected = 123;\n" ++ body, "start", 42);
}

test "identical factory files own distinct declarations" {
    const factory = "pub fn Box(comptime T: type) type { return struct { value: T }; }";
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const a = @import("a.zig");
        \\const b = @import("b.zig");
        \\export fn start() u8 { return if (a.Box(u8) == b.Box(u8)) 1 else 42; }
        },
        .{ .path = "a.zig", .bytes = factory },
        .{ .path = "b.zig", .bytes = factory },
    }, "start", 42);
}

test "visited types distinguish a union from a record and a different union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: void };
        \\const V = union(enum) { a: u8, b: void };
        \\const R = struct { u: U };
        \\fn seen(comptime T: type, comptime visited: []const type) bool {
        \\    for (visited) |Prev| if (T == Prev) return true;
        \\    return false;
        \\}
        \\export fn start() u8 {
        \\    return if (comptime !seen(U, &.{R, V}) and seen(U, &.{R, U})) 42 else 0;
        \\}
    , "start", 42);
}

test "record array children compare unequal to primitive types in either order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Named = struct { n: u8 };
        \\fn choose(comptime T: type) u8 {
        \\    const size: u8 = if (T == u8) 1 else 20;
        \\    return if (u8 != T) size else size + 1;
        \\}
        \\inline fn child(a: anytype) u8 {
        \\    const T = @TypeOf(a);
        \\    return choose(@typeInfo(T).array.child);
        \\}
        \\export fn start() u8 {
        \\    const A = struct { n: u8 };
        \\    return child([1]A{.{ .n = 1 }}) + choose(Named) + choose(u8);
        \\}
    , "start", 42);
}

test "a typed namespace function alias checks the imported result across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Config = struct { pub const run: fn () api.Mode = api.read; };
        \\export fn start() u8 { return @backingInt(Config.run()); }
        },
        .{ .path = "api.zig", .bytes = undefined },
    };
    const modes = "pub const Mode = enum(u8) { on = 37 }; pub const Other = enum(u8) { on = 37 };";
    files[1].bytes = modes ++ "pub fn read() Mode { return .on; }";
    try tests.checkFiles(&s, &files, "start", 37);
    files[1].bytes = modes ++ "pub fn read() Other { return .on; }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = "pub const Mode = enum(u8) { on = 12 }; pub fn read() Mode { return .on; }";
    try tests.checkFiles(&s, &files, "start", 12);
}

test "widening a bare function error set preserves nominal inputs and payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const Key = union(enum) { first, second };
        \\const Other = union(enum) { first, second };
        \\const Node = struct { x: u8 };
        \\const F = fn (Key, *Node) anyerror!Node;
        \\fn apply(f: F, k: Key, n: *Node) !u8 { const r = try f(k, n); return r.x; }
        \\export fn start() u8 {
        \\    var n = Node{ .x = 43 };
        \\    if ((apply(get, .second, &n) catch 44) != 44) return 1;
        \\    return apply(get, .first, &n) catch 2;
        \\}
        \\fn get(k:
    ;
    const tail = ", n: *Node) !Node { if (k == .second) return error.Bad; return n.*; }";
    try tests.checkSource(&s, body ++ "Key" ++ tail, "start", 43);
    try testing.expectError(error.TypeMismatch, s.begin(body ++ "Other" ++ tail, "start"));
}

test "a bare function type alias makes its parameter implicitly comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const F = fn (u8) anyerror!u8;
        \\fn apply(f: F, n: u8) !u8 { return try f(n); }
        \\export fn start() u8 { return apply(add, 42) catch 1; }
    ;
    try tests.checkSource(&s, "fn add(n: u8) anyerror!u8 { return n + 1; }\n" ++ body, "start", 43);
    try testing.expectError(error.TypeMismatch, s.begin("fn add(n: u16) anyerror!u8 { return @intCast(n + 1); }\n" ++ body, "start"));
}

test "a typed function alias checks the prototype and calls the original declaration" {
    const body =
        \\export fn start() u8 {
        \\    const F = fn (comptime type) u8;
        \\    const f: F = choose;
        \\    return f(u8) + f(u16);
        \\}
    ;
    const good = "fn choose(comptime T: type) u8 { return if (T == u8) 40 else 2; }\n" ++ body;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, good, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin("fn choose(comptime _: type) u16 { return 3; }\n" ++ body, "start"));
    try tests.checkSource(&s, good, "start", 42);
    try testing.expect(s.committed.?.reused != 0);
}

test "global block record replays by name and observes the captured array" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const List = blk: { const T = ";
    const body =
        \\; break :blk struct { array: T }; };
        \\export fn probe() usize {
        \\    var l: List = undefined;
        \\    l.array[1] = 11;
        \\    const ptr = @as([*]u8, @ptrCast(&l.array));
        \\    return l.array.len + ptr[1];
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "[10]u8" ++ body, "probe", 21);
    try tests.checkSource(&s, "const unused = 42;" ++ prefix ++ "[10]u8" ++ body, "probe", 21);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, prefix ++ "[3]u8" ++ body, "probe", 14);
    try testing.expectEqual(0, s.committed.?.reused);
    try testing.expectError(error.UnsupportedExpression, s.begin(
        "fn fail() void { @compileError(\"bad\"); } const List = blk: { fail(); const T = [3]u8" ++ body,
        "probe",
    ));
}

test "global block records with equal layouts have distinct identities" {
    var s = Session.init(gpa);
    defer s.deinit();
    const block = " = blk: { const T = [4]u8; break :blk struct { a: T }; };";
    const probe =
        \\export fn probe() u8 {
        \\    if (A != A) return 2;
        \\    if (A == B) return 1;
        \\    return 0;
        \\}
    ;
    try tests.checkSource(&s, "const A" ++ block ++ "const B" ++ block ++ probe, "probe", 0);
    try tests.checkSource(&s, "const A" ++ block ++ "const B = A;" ++ probe, "probe", 1);
}

test "reified functions compare by prototype including nominal pointees and attributes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = @Fn(&.{?[*]u8}, &@splat(.{}), *const anyopaque, .{ .varargs = true, .@"callconv" = .c });
        \\export fn start() u8 {
        \\    const A = opaque {};
        \\    const B = opaque {};
        \\    const F = @Fn(&.{ *A, *A }, &.{ .{}, .{ .@"noalias" = true } }, u8, .{});
        \\    if (F != fn (*A, noalias *A) u8) return 1;
        \\    if (F == fn (noalias *A, *A) u8) return 2;
        \\    if (F == fn (*A, noalias *B) u8) return 3;
        \\    if (F == fn (*const A, noalias *A) u8) return 4;
        \\    if (F == fn (*A, noalias *A) u16) return 5;
        \\    if (F == fn (*A, noalias *A) callconv(.c) u8) return 6;
        \\    if (V != fn (?[*]u8, ...) callconv(.c) *const anyopaque) return 7;
        \\    if (V == fn (?[*]u8) callconv(.c) *const anyopaque) return 8;
        \\    if (V == fn (?[*]const u8, ...) callconv(.c) *const anyopaque) return 9;
        \\    if (@Fn(&.{}, &.{}, void, .{}) != fn () void) return 10;
        \\    return 42;
        \\}
    , "start", 42);
}

test "reified functions reject mismatched or invalid attributes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn start() u8 { const F = @Fn(&.{u32}, ";
    const suffix = "); return @intFromBool(F == fn (u32) u8); }";
    try testing.expectError(error.UnsupportedCallConv, s.begin(prefix ++ "&.{.{}}, u8, .{ .varargs = true }" ++ suffix, "start"));
    try testing.expectError(error.UnsupportedCallConv, s.begin(
        \\const F = @Fn(&.{}, &.{}, void, .{ .varargs = true });
        \\export fn start() u8 { _ = F; return 0; }
    , "start"));
    try testing.expectEqual(1, s.diagnostic.?.location.line);
    try testing.expectEqual(34, s.diagnostic.?.location.column);
    try testing.expectEqual(1, s.diagnostic.?.notes.len);
    try testing.expectEqual(s.diagnostic.?.location, s.diagnostic.?.notes[0].location);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "&.{}, u8, .{}" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "&.{.{ .@\"noalias\" = true }}, u8, .{}" ++ suffix, "start"));
}

test "array addresses survive casts to constant and variable callback pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var bytes: [4]u8 = undefined;
        \\export fn probe() u8 {
        \\    const f = @as(*align(1) const fn () callconv(.c) void, @ptrCast(&bytes));
        \\    var g = @as(*align(1) const fn () callconv(.c) void, @ptrCast(&bytes));
        \\    _ = &g;
        \\    if (@intFromPtr(f) != @intFromPtr(&bytes)) return 1;
        \\    if (@intFromPtr(g) != @intFromPtr(&bytes)) return 2;
        \\    return 42;
        \\}
    , "probe", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\var bytes: [4]u8 = undefined;
        \\export fn probe() usize {
        \\    const f: *align(4) const fn () void = @ptrCast(&bytes);
        \\    return @intFromPtr(f);
        \\}
    , "probe"));
}

test "function bodies peer with matching callback pointers in either order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn f() u32 { return 0; }
        \\export fn probe() u8 {
        \\    const T = fn () u32;
        \\    const a: T = undefined;
        \\    const b: *const T = undefined;
        \\    if (@TypeOf(a, b) != *const fn () u32) return 1;
        \\    if (@TypeOf(b, a) != *const fn () u32) return 2;
        \\    if (@TypeOf(f, &f) != *const fn () u32) return 3;
        \\    return 42;
        \\}
    , "probe", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn probe() u8 {
        \\    const a: fn () u32 = undefined;
        \\    const b: *const fn () u16 = undefined;
        \\    return @intFromBool(@TypeOf(a, b) == *const fn () u16);
        \\}
    , "probe"));
}

test "C callback types retain convention and alignment across erased addresses and generic calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn add(x: u32) align(32) callconv(.c) u32 { return x + 3; }
        \\fn sub(x: u32) callconv(.c) u32 { return x - 3; }
        \\fn same(comptime T: type, a: T, b: T) bool { return a == b; }
        \\fn equal(a: anytype, b: anytype) bool { return same(@TypeOf(a, b), a, b); }
        \\export fn probe() u32 {
        \\    if (@typeInfo(@TypeOf(&add)).pointer.attrs.@"align".? != 32) return 1;
        \\    if (@typeInfo(@TypeOf(&sub)).pointer.attrs.@"align" != null) return 2;
        \\    if (@TypeOf(&sub) == *const fn (u32) u32) return 3;
        \\    const bytes: *align(32) const u8 = @ptrCast(&add);
        \\    const f: *const fn (u32) callconv(.c) u32 = @ptrCast(bytes);
        \\    const g: *const fn (u32) callconv(.c) u32 = @ptrFromInt(@intFromPtr(f));
        \\    const h: *const fn (u32) callconv(.c) u32 = &sub;
        \\    if (!equal(f, g) or equal(g, h)) return 4;
        \\    return g(39);
        \\}
    , "probe", 42);
    const head = "fn f() callconv(.c) void {} export fn probe() u8 { ";
    try testing.expectError(error.TypeMismatch, s.begin("fn take(comptime op: fn () void) u8 { op(); return 0; }" ++ head ++ "return take(f); }", "probe"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const p: *const fn () void = &f; p(); return 0; }", "probe"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const p: *align(2) const u8 = @ptrCast(&f); return p.*; }", "probe"));
    try testing.expectError(error.OutOfRange, s.begin(head ++ "const p: *align(16) const fn () callconv(.c) void = @ptrFromInt(24); p(); return 0; }", "probe"));
}

test "a C callback field keeps its reflected prototype and alignment across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const Ops = struct { call: *align(16) const fn (u32) callconv(.c) u32 };
        \\extern fn external(_: u32) align(16) callconv(.c) u32;
        \\export fn probe() u32 {
        \\    const ops = Ops{ .call = add };
        \\    const saved = ops.call;
        \\    const ptr = @typeInfo(@TypeOf(saved)).pointer;
        \\    if (ptr.attrs.@"align".? != 16 or ptr.child != @TypeOf(add)) return 1;
        \\    if (@TypeOf(saved) != @TypeOf(&external)) return 2;
        \\    if (@TypeOf(saved) == @TypeOf(&add)) return 3;
        \\    return saved(39);
        \\}
    ;
    const good = "fn add(x: u32) align(32) callconv(.c) u32 { return x + 3; }" ++ body;
    try tests.checkSource(&s, good, "probe", 42);
    try testing.expectError(error.TypeMismatch, s.begin("fn add(x: u32) align(8) callconv(.c) u32 { return x + 3; }" ++ body, "probe"));
    try testing.expectError(error.TypeMismatch, s.begin("fn add(x: u32) align(32) u32 { return x + 3; }" ++ body, "probe"));
    try tests.checkSource(&s, good, "probe", 42);
}

test "reflected callback names preserve opaque pointers, slices, named enums and optional many pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Future = opaque {};
        \\const Group = struct { state: u32 };
        \\const Mode = enum { read, write };
        \\const Ops = struct { call: *const fn (*anyopaque, []const u8, *Future, Mode, *const Group) ?[*]u8 };
        \\fn check(ops: Ops) u8 {
        \\    const ptr = @typeInfo(@TypeOf(ops.call)).pointer;
        \\    const params = @typeInfo(ptr.child).@"fn".param_types;
        \\    if (params[2].? != *Future) return 3;
        \\    if (params[3].? != Mode) return 4;
        \\    if (params[4].? != *const Group) return 5;
        \\    const name = @typeName(ptr.child);
        \\    const expected = "fn (*anyopaque, []const u8, *root.Future, root.Mode, *const root.Group) ?[*]u8";
        \\    if (name.len != expected.len) return 1;
        \\    inline for (expected, 0..) |c, i| if (name[i] != c) return 2;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(undefined); }
    , "start", 42);
}

test "reflected callback names include nested functions and named pointees" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Context = opaque {};
        \\const Ops = struct { call: *const fn (*const fn (?*const Context) bool) void };
        \\fn check(ops: Ops) u8 {
        \\    const ptr = @typeInfo(@TypeOf(ops.call)).pointer;
        \\    const name = @typeName(ptr.child);
        \\    const expected = "fn (*const fn (?*const root.Context) bool) void";
        \\    if (name.len != expected.len) return 1;
        \\    inline for (expected, 0..) |c, i| if (name[i] != c) return 2;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(undefined); }
    , "start", 42);
}

test "callback reflection names source types rather than ABI carriers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Mode = enum(u1) { a, b };
        \\const Empty = void;
        \\const Handle = i32;
        \\const Timeout = union(enum) { none, time: u64 };
        \\const Entry = struct { x: u32 };
        \\const Flags = packed struct { on: bool };
        \\const Fail = error{Busy};
        \\const Ops = struct { call: *const fn
    ;
    inline for (.{
        .{ "(Handle, Empty, Mode) Mode", "(i32, void, root.Mode) root.Mode" },
        .{ "(Flags, ?Handle) Fail!Mode", "(root.Flags, ?i32) error{Busy}!root.Mode" },
        .{ "(Entry, []const Entry, []const []u8) Fail!Entry", "(root.Entry, []const root.Entry, []const []u8) error{Busy}!root.Entry" },
        .{ "(?Timeout) Fail!?Entry", "(?root.Timeout) error{Busy}!?root.Entry" },
        .{ "(Entry) Fail![2]Entry", "(root.Entry) error{Busy}![2]root.Entry" },
        .{ "(Timeout) Fail", "(root.Timeout) error{Busy}" },
    }) |case| {
        try tests.checkSource(&s, prefix ++ " " ++ case[0] ++ " };\nconst expected = \"fn " ++ case[1] ++ "\";\n" ++
            \\fn check(ops: Ops) u8 {
            \\    const ptr = @typeInfo(@TypeOf(ops.call)).pointer;
            \\    const name = @typeName(ptr.child);
            \\    if (name.len != expected.len) return 1;
            \\    inline for (expected, 0..) |c, i| if (name[i] != c) return 2;
            \\    return 42;
            \\}
            \\export fn start() u8 { return check(undefined); }
        , "start", 42);
    }
}

test "callback reflection compares record slices and fallible record results by declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { x: u32 };
        \\const Other = struct { x: u32 };
        \\const Fail = error{Busy};
        \\const Ops = struct { call: *const fn ([]const Entry) Fail!Entry };
        \\fn check(ops: Ops) u8 {
        \\    const ptr = @typeInfo(@TypeOf(ops.call)).pointer;
        \\    const f = @typeInfo(ptr.child).@"fn";
        \\    if (f.param_types[0].? != []const Entry) return 1;
        \\    if (f.param_types[0].? == []const Other) return 2;
        \\    if (f.return_type.? != Fail!Entry) return 3;
        \\    if (f.return_type.? == Fail!Other) return 4;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(undefined); }
    , "start", 42);
}

test "callback parameters distinguish equal-sized union specializations" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn Message(comptime T: type) type { return union(enum) { a: T, b: u32 }; }
        \\const Msg = Message(u8);
        \\fn callback(_: Other) void {}
        \\fn Wrapper(comptime T: type, comptime cb: fn(T) void) type {
        \\    return struct { data: u8, const func = cb; };
        \\}
        \\fn wrap(m: Msg) Wrapper(Msg, callback) { _ = m; return .{ .data = 42 }; }
        \\export fn start() u8 { return wrap(.{ .a = 42 }).data; }
    ;
    try tests.checkSource(&s, "const Other = Message(u8);" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin("const Other = Message(i8);" ++ body, "start"));
}

test "a generic record field retains a union factory specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Message(comptime T: type) type { return union(enum) { a: T, b: u32 }; }
        \\const Msg = Message(u8);
        \\fn Wrapper(comptime T: type) type { return struct { data: T }; }
        \\fn wrap(m: Msg) Wrapper(Msg) { return .{ .data = m }; }
        \\export fn start() u8 { return wrap(.{ .a = 42 }).data.a; }
    , "start", 42);
}

test "callback reflection preserves a computed tagged union result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Input = union(enum) {
        \\    a: u16, b: u64,
        \\    const Kind = @typeInfo(Input).@"union".tag_type.?;
        \\    pub const Output = make: {
        \\        const info = @typeInfo(Input).@"union";
        \\        break :make @Union(.auto, Kind, info.field_names, info.field_types, &@splat(.{}));
        \\    };
        \\};
        \\const Fail = error{Busy};
        \\const Ops = struct { call: *const fn (Input) Fail!Input.Output };
        \\fn check(ops: Ops) u8 {
        \\    const ptr = @typeInfo(@TypeOf(ops.call)).pointer;
        \\    const f = @typeInfo(ptr.child).@"fn";
        \\    if (f.param_types[0].? != Input) return 1;
        \\    const u = @typeInfo(f.return_type.?).error_union;
        \\    if (u.error_set != Fail) return 2;
        \\    if (@typeInfo(u.payload).@"union".field_names.len != 2) return 3;
        \\    const name = @typeName(ptr.child);
        \\    const prefix = "fn (root.Input) error{Busy}!root.Input.Output__union_";
        \\    inline for (prefix, 0..) |c, i| if (name[i] != c) return 4;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(undefined); }
    , "start", 42);
}

test "callback reflection preserves error sets with pointer and void payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Future = opaque {};
        \\const Other = opaque {};
        \\const Fail = error{Busy};
        \\const Ops = struct { call: *const fn () Fail!*Future, finish: *const fn (*Future) Fail!void };
        \\fn check(ops: Ops) u8 {
        \\    const ptr = @typeInfo(@TypeOf(ops.call)).pointer;
        \\    const result = @typeInfo(ptr.child).@"fn".return_type.?;
        \\    const info = @typeInfo(result).error_union;
        \\    if (info.error_set != Fail) return 1;
        \\    if (info.payload != *Future) return 2;
        \\    if (*const Future == info.payload or info.payload == *Other) return 3;
        \\    const name = @typeName(ptr.child);
        \\    const expected = "fn () error{Busy}!*root.Future";
        \\    if (name.len != expected.len) return 4;
        \\    inline for (expected, 0..) |c, i| if (name[i] != c) return 5;
        \\    const finish = @typeInfo(@TypeOf(ops.finish)).pointer;
        \\    const done = @typeInfo(finish.child).@"fn".return_type.?;
        \\    const status = @typeInfo(done).error_union;
        \\    if (status.error_set != Fail) return 6;
        \\    if (status.payload != void) return 7;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(undefined); }
    , "start", 42);
}

test "callback reflection preserves optional pointers and nested callbacks" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ops = struct { call: *const fn (?*anyopaque, ?*const u16, *const fn (u8) bool) void };
        \\fn check(ops: Ops) u8 {
        \\    const ptr = @typeInfo(@TypeOf(ops.call)).pointer;
        \\    const params = @typeInfo(ptr.child).@"fn".param_types;
        \\    if (params[0].? != ?*anyopaque) return 1;
        \\    if (params[1].? != ?*const u16) return 2;
        \\    if (params[2].? != *const fn (u8) bool) return 3;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(undefined); }
    , "start", 42);
}

test "function reflection reads prototypes without analyzing bodies" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn a(_: bool, _: u16) i32 { @compileError("unused"); }
        \\fn b(_: bool, _: u16) i32 { unreachable; }
        \\fn c(_: u16, _: bool) i32 { unreachable; }
        \\fn g(comptime T: type, _: T, _: u8) T { @compileError("unused"); }
        \\fn h(comptime U: type, _: U, _: u8) U { unreachable; }
        \\fn fallible(comptime U: type, _: U, _: u8) !U { unreachable; }
        \\export fn probe() u32 {
        \\    if (@TypeOf(a) != @TypeOf(b) or @TypeOf(a) == @TypeOf(c)) return 1;
        \\    if (@TypeOf(a) != fn (bool, u16) i32) return 5;
        \\    if (@TypeOf(g) != @TypeOf(h) or @TypeOf(g) == @TypeOf(fallible)) return 6;
        \\    const f = @typeInfo(@TypeOf(a)).@"fn";
        \\    if (f.param_types[0].? != bool or f.return_type.? != i32) return 2;
        \\    const info = @typeInfo(@TypeOf(g)).@"fn";
        \\    if (info.param_types[1] != null or info.param_types[2] != u8) return 7;
        \\    if (!info.is_generic or f.is_generic or f.attrs.varargs) return 8;
        \\    if (info.return_type != null) return 4;
        \\    const v = @typeInfo(fn (u32, noalias *u8, ...) callconv(.c) void).@"fn";
        \\    if (!v.attrs.varargs or v.param_types.len != 2) return 9;
        \\    if (!v.param_attrs[1].@"noalias" or v.param_types[1].? != *u8) return 10;
        \\    return info.param_attrs.len;
        \\}
    , "probe", 3);
}

test "function reflection preserves optional pointer qualifiers and pointee identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = extern struct { x: u32 };
        \\const B = extern struct { x: u32 };
        \\fn read(_: ?*A) void { @compileError("unused"); }
        \\export fn probe() u32 {
        \\    if (@TypeOf(read) == void) return 1;
        \\    if (@TypeOf(read) != fn (?*A) void) return 2;
        \\    if (@TypeOf(read) == fn (?*B) void) return 3;
        \\    if (@TypeOf(read) == fn (?*const A) void) return 4;
        \\    if (@TypeOf(read) == fn (*A) void) return 5;
        \\    return 0;
        \\}
    , "probe", 0);
}

test "a reflected union method returns its enclosing union through @This" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) {
        \\    item: u8, empty,
        \\    pub fn make() !@This() { @compileError("unused"); }
        \\};
        \\export fn start() u8 {
        \\    const R = @typeInfo(@TypeOf(Value.make)).@"fn".return_type.?;
        \\    return if (@typeInfo(R).error_union.payload == Value) 42 else 1;
        \\}
    , "start", 42);
}

test "a type factory reflects a parameter method result across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn ItemOf(comptime T: type) type { return struct { value: T }; }
        \\fn Box(comptime T: type) type {
        \\    const Item = @typeInfo(@TypeOf(T.init)).@"fn".return_type.?;
        \\    return struct { item: Item };
        \\}
        \\export fn probe() usize { return @sizeOf(Box(Source)); }
    ;
    try tests.checkSource(&s, "const Source = struct { pub fn init() ItemOf(u8) { unreachable; } };" ++ body, "probe", 1);
    try tests.checkSource(&s, "const Source = struct { pub fn init() ItemOf(u32) { unreachable; } };" ++ body, "probe", 4);
}

test "function type queries follow prototype edits and defer inferred error sets" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn probe() usize {
        \\    const S = struct { fn empty() !void {} };
        \\    const R = @typeInfo(@TypeOf(S.empty)).@"fn".return_type.?;
        \\    if (@typeInfo(@typeInfo(R).error_union.error_set).error_set.error_names.?.len != 0) return 1;
        \\    if (@alignOf(@TypeOf(f)) != 1) return 2;
        \\    const info = @typeInfo(@TypeOf(f)).@"fn";
        \\    if (info.return_type == u8) return 8;
        \\    return 16;
        \\}
    ;
    try tests.checkSource(&s, "fn f() callconv(.c) u8 { unreachable; }" ++ body, "probe", 8);
    try tests.checkSource(&s, "fn f() callconv(.c) u16 { unreachable; }" ++ body, "probe", 16);
}

test "extern reflection observes signature and address edits without a definition" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn probe() usize {
        \\    const f = @typeInfo(@TypeOf(target)).@"fn";
        \\    const ptr = @typeInfo(@TypeOf(&target)).pointer;
        \\    if (ptr.child != @TypeOf(target) or !ptr.attrs.@"const") return 1;
        \\    if (!f.attrs.@"callconv".eql(.c) or f.is_generic) return 11;
        \\    if (f.param_types[0].? != u16 or f.return_type.? != u32) return 3;
        \\    if (f.attrs.varargs) return ptr.attrs.@"align".?;
        \\    return f.param_types.len;
        \\}
    ;
    try tests.checkSource(&s, "extern fn target(_: u16, ...) align(8) callconv(.c) u32;" ++ body, "probe", 8);
    try tests.checkSource(&s, "extern fn target(_: u16, ...) align(16) callconv(.c) u32;" ++ body, "probe", 16);
    try tests.checkSource(&s, "extern fn target(_: u16, _: bool) align(16) callconv(.c) u32;" ++ body, "probe", 2);
}

test "closed local exports are analyzed even when only their namespace is reached" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "extern fn value() u8; export fn probe() u8 { const Impl = struct { export fn value() u8 { return ";
    const suffix = "; } }; _ = Impl; return value(); }";
    try tests.checkSource(&s, prefix ++ "19" ++ suffix, "probe", 19);
    try tests.checkSource(&s, prefix ++ "37" ++ suffix, "probe", 37);
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "256; } }; _ = Impl; return 1; }", "probe"));
}

test "type name follows the defining file and invalidates a retargeted alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Alias = @import("dir/lib.zig").Alias;
        \\fn read(name: [:0]const u8) u8 {
        \\    if (name.len != 9 or name[0] != 'd' or name[7] != '.' or name[9] != 0) return 1;
        \\    return name[8];
        \\}
        \\export fn start() u8 { return read(@typeName(Alias)); }
    };
    for ([_][:0]const u8{
        "const A = struct {}; pub const Alias = A;",
        "const A = struct { n: u8 }; pub const Alias = A;",
        "const B = struct { n: u8 }; pub const Alias = B;",
    }, 0..) |dep, i| {
        try tests.checkFiles(&s, &.{ root, .{ .path = "dir/lib.zig", .bytes = dep } }, "start", if (i == 2) 'B' else 'A');
        try testing.expectEqual(([_]usize{ 0, 2, 1 })[i], s.committed.?.reused);
    }
}

test "type names follow retargeted method and factory arguments after an edit" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Alpha = struct { fn run() !void {} };
        \\const Bravo = struct { fn run() !void {} };
        \\const A = union { n: u8 };
        \\const B = enum { n };
        \\fn Wrap(comptime T: type) type { return struct { comptime { _ = T; } }; }
        \\fn read(method: []const u8, wrapper: []const u8) u8 {
        \\    if (method.len != 98 or wrapper.len != 17) return 1;
        \\    if (method[39] != wrapper[15]) return 2;
        \\    return method[39];
        \\}
        \\export fn start() u8 { return read(@typeName(@TypeOf(Owner.run)), @typeName(Wrap(Item))); }
        \\
    ;
    try tests.checkSource(&s, prefix ++ "const Owner = Alpha; const Item = A;", "start", 'A');
    try tests.checkSource(&s, prefix ++ "const Owner = Bravo; const Item = B;", "start", 'B');
    try testing.expectEqual(1, s.committed.?.reused);
}

test "type names use the declaring method and each factory argument's own file" {
    var s = Session.init(gpa);
    defer s.deinit();
    const same =
        \\fn same(a: []const u8, b: []const u8) bool {
        \\    if (a.len != b.len) return false;
        \\    for (a, b) |x, y| if (x != y) return false;
        \\    return true;
        \\}
        \\
    ;
    const root: Session.Source = .{ .path = "root.zig", .bytes = same ++
        \\const model = @import("sub/model.zig");
        \\const Alias = model.Outer;
        \\fn starts(name: []const u8, prefix: []const u8) bool {
        \\    if (name.len <= prefix.len) return false;
        \\    for (prefix, 0..) |c, i| if (name[i] != c) return false;
        \\    return true;
        \\}
        \\export fn start() u8 {
        \\    const Local = struct {};
        \\    if (!same(@typeName(@This()), "root")) return 1;
        \\    if (!same(@typeName(model.Wrap(Local)), "sub.model.Wrap(root.start.Local)")) return 2;
        \\    if (!same(@typeName(model.Wrap(Alias)), "sub.model.Wrap(sub.model.Outer)")) return 3;
        \\    const types = .{ .item = union { x: u8 } };
        \\    if (!starts(@typeName(types.item), "root.start__union_")) return 8;
        \\    if (!starts(@typeName(model.Wrap(enum { x })), "sub.model.Wrap(root.start__enum_")) return 9;
        \\    if (!same(@typeName(@TypeOf(model.Wrap)), "fn (comptime type) type")) return 10;
        \\    return Alias.check();
        \\}
    };
    const dep: Session.Source = .{ .path = "sub/model.zig", .bytes = same ++
        \\pub fn Wrap(comptime T: type) type {
        \\    return struct { comptime { _ = T; } };
        \\}
        \\pub const Outer = struct {
        \\    const Kind = enum { a, b };
        \\    const Self = @This();
        \\    pub fn check() u8 {
        \\        const Local = union { a: u8 };
        \\        if (!same(@typeName(@This()), "sub.model.Outer")) return 4;
        \\        if (!same(@typeName(Self), "sub.model.Outer")) return 5;
        \\        if (!same(@typeName(Kind), "sub.model.Outer.Kind")) return 6;
        \\        if (!same(@typeName(Local), "sub.model.Outer.check.Local")) return 7;
        \\        return 0;
        \\    }
        \\};
    };
    try s.beginFiles(&.{ root, dep }, "start");
    var frames: [3]ir.Frame = undefined;
    var scratch: [256]u64 = undefined;
    var cells: [4096]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "start", &mem);
    try testing.expectEqual(0, try graph.execute(&.{}, &frames, &scratch, .{ .blocks = 2048 }, &mem));
}

test "a generic in another file names a pointer child from a test-local namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqualStrings("format.zig", (try s.supply(
        \\test "local type" {
        \\    const Scope = struct {
        \\        const Item = struct {
        \\            ptr: *Item = &Item.instance,
        \\            var instance: Item = undefined;
        \\        };
        \\        fn check() !void {
        \\            const item: Item = .{};
        \\            try @import("format.zig").check(item.ptr);
        \\        }
        \\    };
        \\    try Scope.check();
        \\}
    )).?);
    try testing.expectEqual(null, try s.supply(
        \\pub fn check(ptr: anytype) !void {
        \\    switch (@typeInfo(@TypeOf(ptr))) {
        \\        .pointer => |info| {
        \\            const actual = @typeName(info.child) ++ "@";
        \\            const expected = "root.test.local type.Scope.Item@";
        \\            if (actual.len != expected.len) return error.Length;
        \\            for (expected, 0..) |b, i| if (actual[i] != b) return error.Name;
        \\        },
        \\        else => @compileError("expected pointer"),
        \\    }
        \\}
    ));
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 0 }, "\x00");
}

test "type name of a reflected pointer child preserves nested declarations across files" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Group = struct { const Entry = struct { id: u8 }; };
        \\const Alias = Group.Entry;
        \\export fn start() u8 {
        \\    const item: Alias = .{ .id = 7 };
        \\    return @import("format.zig").inspect(&item);
        \\}
        },
        .{ .path = "format.zig", .bytes =
        \\pub fn inspect(ptr: anytype) u8 {
        \\    switch (@typeInfo(@TypeOf(ptr))) {
        \\        .pointer => |info| {
        \\            const actual = @typeName(info.child) ++ "@";
        \\            const expected = "root.Group.Entry@";
        \\            if (actual.len != expected.len) return 1;
        \\            for (expected, 0..) |b, i| if (actual[i] != b) return 2;
        \\            return 0;
        \\        },
        \\        else => unreachable,
        \\    }
        \\}
        },
    }, "start", 0);
}

test "type name of a reflected factory member includes the callback and the member" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime Key: type, comptime cmp: anytype) type {
        \\    return struct {
        \\        const Node = struct { key: Key };
        \\        fn matches(key: Key) bool { return cmp(key); }
        \\    };
        \\}
        \\fn compare(x: anytype) bool { return x == 0; }
        \\const B = Box(u8, compare);
        \\const Item = B.Node;
        \\fn check(actual: []const u8) u8 {
        \\    const expected = "root.Box(u8,(function 'compare')).Node@";
        \\    if (actual.len != expected.len) return 1;
        \\    for (expected, 0..) |b, i| if (actual[i] != b) return 2;
        \\    return 0;
        \\}
        \\fn inspect(ptr: anytype) u8 {
        \\    switch (@typeInfo(@TypeOf(ptr))) {
        \\        .pointer => |info| return check(@typeName(info.child) ++ "@"),
        \\        else => unreachable,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var nodes: [1]Item = undefined;
        \\    return inspect(&nodes[0]);
        \\}
    , "start", 0);
}

test "type name spells array children across generic argument edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn check(ptr: anytype, expected: []const u8) u8 {
        \\    switch (@typeInfo(@TypeOf(ptr))) {
        \\        .pointer => |info| {
        \\            const actual = @typeName(info.child) ++ "@";
        \\            if (expected.len != actual.len) return 1;
        \\            for (expected, 0..) |b, i| if (actual[i] != b) return 2;
        \\            return 0;
        \\        },
        \\        else => unreachable,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const value:
    ;
    inline for (.{ "[3]u8", "[12]i16", "[4:0]u8", "[3]u8" }) |name| {
        const program = source ++ " " ++ name ++ " = undefined; return check(&value, \"" ++ name ++ "@\"); }";
        try tests.checkSource(&s, program, "start", 0);
    }
}

test "type name borrows immutable scalar, pointer and prototype spellings" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn first(text: []const u8) u8 { return text[0]; }
        \\export fn start() u8 {
        \\    var s: [:0]const u8 = "a";
        \\    if (first(@typeName(@TypeOf(&s[0]))) != '*') return 1;
        \\    const name = @typeName(fn (u32, ...) callconv(.c) void);
        \\    if (name.len != 31 or name[4] != 'u' or name[name.len] != 0) return 2;
        \\    return first(@typeName(i64));
        \\}
    , "start", 'i');
    try testing.expectError(error.TypeMismatch, s.begin("fn bad() []u8 { return @typeName(u8); } export fn start() u8 { return bad()[0]; }", "start"));
}

test "reflected fields distinguish records with identical layouts" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = struct { x: u8 };
        \\const B = struct { x: u8 };
        \\const C = struct { tiny: u8, large: u64, b: B, a: A };
        \\export fn probe() u32 {
        \\    const info = @typeInfo(C).@"struct";
        \\    if (info.field_types[2] == A or info.field_types[3] != A) return 1;
        \\    if (info.field_types[2] != B or info.field_types[3] == B) return 2;
        \\    return info.field_names[0][0];
        \\}
    , "probe", 't');
}

test "record reflection follows public source order without evaluating members across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const R = struct { tiny: u8, large: u64, ";
    const z = "pub const zebra = @compileError(\"unused\");";
    const hidden = "const private = 42;";
    const a = "pub fn alpha() void { @compileError(\"unused\"); }";
    const suffix =
        \\};
        \\export fn start() u8 {
        \\    const info = @typeInfo(R).@"struct";
        \\    const d = info.decl_names;
        \\    if (d.len != 2 or info.field_names.len != 2) return 0;
        \\    if (info.field_types[0] != u8 or info.field_types[1] != u64) return 1;
        \\    return d[0][0];
        \\}
    ;
    try tests.checkSource(&s, prefix ++ z ++ hidden ++ a ++ suffix, "start", 'z');
    try tests.checkSource(&s, prefix ++ a ++ hidden ++ z ++ suffix, "start", 'a');
}

test "record reflection preserves declared alignment independently of field pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const probe =
        \\export fn start() usize {
        \\    const info = @typeInfo(R).@"struct";
        \\    var r: R align(1) = .{ .a = 3, .b = 513 };
        \\    if (@TypeOf(&r.b) != *align(1) u16 or r.b != 513) return 0;
        \\    if (info.field_attrs[0].@"align" != null) return 0;
        \\    return info.field_attrs[1].@"align".?;
        \\}
    ;
    try tests.checkSource(&s, "const R = extern struct { a: u8, b: u16 align(1) };\n" ++ probe, "start", 1);
    try tests.checkSource(&s, "const R = extern struct { a: u8, b: u16 align(@alignOf(u64)) };\n" ++ probe, "start", 8);
    try tests.checkSource(&s, "const R = struct { a: u8, b: u16 align(2) };\n" ++ probe, "start", 2);
}

test "reflected child records keep their declaring file and distinct defaults" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Left = extern struct { n: u32 = 11 };
        \\const Outer = extern struct { a: Left, b: Right };
        \\export fn start() u8 {
        \\    const s = @import("seed.zig").init(Outer);
        \\    return @intCast(s.a.n * 2 + s.b.n);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "\nconst Right = extern struct { n: u32 = 19 };" },
        .{ .path = "seed.zig", .bytes =
        \\fn seed(comptime T: type) T { return .{}; }
        \\pub fn init(comptime T: type) T {
        \\    var value: T = undefined;
        \\    const info = @typeInfo(T).@"struct";
        \\    inline for (info.field_names, info.field_types, info.field_attrs) |name, F, attr| {
        \\        if (attr.defaultValue(F)) |v| {
        \\            @field(value, name) = v;
        \\        } else switch (@typeInfo(F)) {
        \\            .@"struct" => { @field(value, name) = seed(F); },
        \\            else => unreachable,
        \\        }
        \\    }
        \\    return value;
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 41);
    files[0].bytes = root ++ "\nconst Right = extern struct { n: u32 = 31 };";
    try tests.checkFiles(&s, &files, "start", 53);
}

test "an anytype tuple preserves an enum slice field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn inspect(args: anytype) usize {
        \\    if (args[0][1] != .b) return 0;
        \\    return args[0].len;
        \\}
        \\export fn start() usize {
        \\    const Tag = enum { a, b };
        \\    const R = struct { items: []const Tag };
        \\    const r: R = .{ .items = &.{ .a, .b } };
        \\    return inspect(.{r.items});
        \\}
    , "start", 2);
}

test "a store through an enum pointer call evaluates the receiver once" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn List(T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        used: usize = 0,
        \\        fn next(self: *@This()) *T {
        \\            self.used += 1;
        \\            return &self.items[self.used - 1];
        \\        }
        \\        fn put(self: *@This(), item: T) void { self.next().* = item; }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const Tag = enum { a, b };
        \\    var tags: [2]Tag = undefined;
        \\    tags[1] = .a;
        \\    var list: List(Tag) = .{ .items = &tags };
        \\    list.put(.b);
        \\    if (tags[0] != .b or tags[1] != .a) return 0;
        \\    return list.used;
        \\}
    , "start", 1);
}

test "a factory initializes an empty slice of its captured enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn List(T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        fn init() @This() { return .{ .items = &[_]T{} }; }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const Tag = enum { only };
        \\    const list = List(Tag).init();
        \\    return list.items.len + @sizeOf(@TypeOf(list.items[0]));
        \\}
    , "start", 0);
}

test "a computed slice element retains the outer factory's tuple fields across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        n: usize,
        \\        fn Child(comptime field: []const u8) type { return @FieldType(T, field); }
        \\        fn items(self: @This(), comptime field: []const u8) []Child(field) {
        \\            const F = Child(field);
        \\            if (self.n == @sizeOf(F)) return &[_]F{};
        \\            unreachable;
        \\        }
        \\    };
        \\}
        \\fn Map(comptime K: type) type {
        \\    return struct {
        \\        const Data = struct { key: K, value: u32 };
        \\        list: Table(Data),
        \\        fn read(self: @This()) usize { return self.list.items("key").len; }
        \\    };
        \\}
        \\const Key = struct { []const u8,
    ;
    const tail =
        \\};
        \\export fn start() usize {
        \\    const m: Map(Key) = .{ .list = .{ .n = 32 } };
        \\    return m.read();
        \\}
    ;
    try tests.checkSource(&s, head ++ "[]const u8" ++ tail, "start", 0);
    try tests.checkSource(&s, head ++ "[]const u8, []const u8" ++ tail, "start", error.ReachedUnreachable);
}

test "reflected fields retain a recursive struct captured by the outer factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Layout(comptime T: type) type {
        \\    return struct {
        \\        n: u8,
        \\        fn total(self: @This()) u8 {
        \\            const info = @typeInfo(T).@"struct";
        \\            var sum: u8 = self.n;
        \\            inline for (info.field_types, info.field_attrs, 0..) |F, attr, i| {
        \\                sum += @sizeOf(F) + (attr.@"align" orelse @alignOf(F)) * i;
        \\            }
        \\            return sum;
        \\        }
        \\    };
        \\}
        \\fn Map(comptime V: type) type {
        \\    return struct {
        \\        const Data = struct { key: u32, value: V };
        \\        list: Layout(Data),
        \\        fn read(self: @This()) u8 { return self.list.total(); }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const Node = struct { tok: u32, next: ?*@This() };
        \\    const m: Map(Node) = .{ .list = .{ .n = 14 } };
        \\    return m.read();
        \\}
    , "start", 42);
}

test "reflected slices of captured enums have typed absent defaults" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn check(T: type) usize {
        \\    const info = @typeInfo(T).@"struct";
        \\    inline for (info.field_types, info.field_attrs) |F, attr| {
        \\        if (attr.defaultValue(F)) |v| return v.len;
        \\    }
        \\    return 42;
        \\}
        \\export fn start() usize {
        \\    const Tag = enum { only };
        \\    const Other = enum { a, b };
        \\    return check(struct { first: []const Tag, second: []Other });
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "reflected record arrays keep their extent and snapshot across generic returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Entry = extern struct { code: u8, value: u32 };
        \\pub const Table = extern struct { rows: [
    ;
    const tail = "]Entry };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Table = @import("table.zig").Table;
        \\fn fill(comptime T: type) T { return @splat(.{ .code = 5, .value = 37 }); }
        \\export fn start() u32 {
        \\    const info = @typeInfo(Table).@"struct";
        \\    const F = info.field_types[0];
        \\    if (info.field_attrs[0].defaultValue(F)) |_| return 1;
        \\    var t: Table = undefined;
        \\    t.rows = fill(F);
        \\    const before = t.rows;
        \\    t.rows[2].value = 6;
        \\    const other = fill(@TypeOf(t.rows));
        \\    return before[2].value + other[0].code + @sizeOf(F);
        \\}
        },
        .{ .path = "table.zig", .bytes = head ++ "3" ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 66);
    files[1].bytes = head ++ "5" ++ tail;
    try tests.checkFiles(&s, &files, "start", 82);
}

test "reflected enum fields without defaults return null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Code = enum(u8) { a, b, _ };
        \\const Entry = extern struct { op: Code };
        \\export fn start() u8 {
        \\    const info = @typeInfo(Entry).@"struct";
        \\    if (info.field_attrs[0].defaultValue(info.field_types[0])) |_| return 1;
        \\    return 17;
        \\}
    , "start", 17);
}

test "reflected defaults and sibling values have distinct const byte views" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { a, b };
        \\const R = struct { kind: Kind, x: u16 = 0x1234 };
        \\fn highByte(p: anytype) u8 {
        \\    const bytes: *align(2) const [2]u8 = @ptrCast(p);
        \\    return bytes[1];
        \\}
        \\fn compare(val: R) u8 {
        \\    const info = @typeInfo(R).@"struct";
        \\    inline for (info.field_names, info.field_types, info.field_attrs) |name, F, attr| {
        \\        const field_val = @field(val, name);
        \\        if (attr.defaultValue(F)) |default_val| {
        \\            return highByte(&default_val) + highByte(&field_val);
        \\        }
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u8 { return compare(.{ .kind = .b, .x = 0x1834 }); }
    , "start", 42);
}

test "reflected optional fields distinguish missing defaults from null and false" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime T: type, init: anytype) T {
        \\    var out: T = undefined;
        \\    const info = @typeInfo(T).@"struct";
        \\    inline for (info.field_names, info.field_types, info.field_attrs) |name, F, attr| {
        \\        if (@hasField(@TypeOf(init), name)) {
        \\            @field(out, name) = @field(init, name);
        \\        } else if (attr.defaultValue(F)) |v| {
        \\            @field(out, name) = v;
        \\        } else {
        \\            @field(out, name) = true;
        \\        }
        \\    }
        \\    return out;
        \\}
        \\export fn start() u32 {
        \\    const S = struct { a: u32, missing: ?bool, empty: ?bool = null, flag: ?bool = false };
        \\    const x = make(S, .{ .a = 42 });
        \\    if (x.missing != true or x.empty != null or x.flag != false) return 0;
        \\    const y = S{ .a = 1, .missing = null };
        \\    if (y.flag != false or y.empty != null) return 1;
        \\    return x.a;
        \\}
    , "start", 42);
}

test "reflected sentinel slice fields retain termination through defaults and overrides" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime T: type, init: anytype) T {
        \\    var out: T = undefined;
        \\    const info = @typeInfo(T).@"struct";
        \\    inline for (info.field_names, info.field_types, info.field_attrs) |name, F, attr| {
        \\        if (@hasField(@TypeOf(init), name)) {
        \\            @field(out, name) = @field(init, name);
        \\        } else if (attr.defaultValue(F)) |v| {
        \\            @field(out, name) = v;
        \\        }
        \\    }
        \\    return out;
        \\}
        \\export fn start() u32 {
        \\    const S = struct { text: [:0]const u8 = "abc" };
        \\    const x = make(S, .{});
        \\    if (x.text[0] != 'a' or x.text[x.text.len] != 0) return 1;
        \\    const y = make(S, .{ .text = "xyz" });
        \\    if (y.text[1] != 'y') return 2;
        \\    const z = S{};
        \\    return z.text[2];
        \\}
    , "start", 99);
}

test "a generic result keeps a local record's comptime fields out of runtime stores" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn seed(comptime T: type) T {
        \\    var x: T = undefined;
        \\    const info = @typeInfo(T).@"struct";
        \\    inline for (info.field_names, info.field_attrs) |name, attr| {
        \\        if (attr.@"comptime") continue;
        \\        @field(x, name) = 37;
        \\    }
        \\    return x;
        \\}
        \\export fn start() u32 {
        \\    const S = struct { comptime n: u32 = 5, val: u32 };
        \\    const x = seed(S);
        \\    return x.n + x.val;
        \\}
    , "start", 42);
}

test "a reflected vector field without a default returns a typed null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Params = struct { lanes: @Vector(4, i32), scale: u8 = 7 };
        \\export fn start() u8 {
        \\    const info = @typeInfo(Params).@"struct";
        \\    inline for (info.field_types, info.field_attrs) |T, attr| {
        \\        if (attr.defaultValue(T)) |val| return val;
        \\    }
        \\    return 0;
        \\}
    , "start", 7);
}

test "reflected defaults skip explicit fields and distinguish absent arrays from scalar defaults" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Params = extern struct { reserved: [3]u32, missing: u32, preset: u32 = 23, flags: u32 = 7 };
        \\fn score(init: anytype) u32 {
        \\    const info = @typeInfo(Params).@"struct";
        \\    var n: u32 = 0;
        \\    inline for (info.field_names, info.field_types, info.field_attrs) |name, T, attr| {
        \\        if (@hasField(@TypeOf(init), name)) {
        \\            n += @field(init, name);
        \\        } else if (attr.defaultValue(T)) |val| {
        \\            n += val;
        \\        } else {
        \\            n += 1;
        \\        }
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return @intCast(score(.{ .flags = @as(u32, 17) })); }
    , "start", 42);
}

test "a tuple slice field has no default" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const T = struct { comptime u8 = 17, []const u8 };
        \\    const info = @typeInfo(T).@"struct";
        \\    if (info.field_attrs[1].defaultValue(info.field_types[1]) != null) return 1;
        \\    return info.field_attrs[0].defaultValue(u8).?;
        \\}
    , "start", 17);
}

test "tuple string fields can be indexed in a comptime call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(args: anytype) u8 { return args.@"1"[1]; }
        \\export fn start() u8 { return comptime read(.{ true, "hi" }); }
    , "start", 'i');
}

test "nested tuple references coerce to byte slices in a comptime call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn select(comptime pairs: anytype) u8 {
        \\    var keys: [pairs.len][]const u8 = undefined;
        \\    inline for (pairs, 0..) |pair, i| keys[i] = pair[0];
        \\    if (pairs[0][0].len != 3 or keys[0][1] != 0 or keys[0][2] != 255) return 1;
        \\    return keys[1][0] - 'o' + pairs[0][1];
        \\}
        \\export fn start() u8 { return comptime select(.{ .{ &.{ 'c', 0, 255 }, 42 }, .{ "ox", 7 } }); }
    , "start", 42);
}

test "an anonymous namespace in a local method names its own type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn get() []const u8 { return struct { const name = @typeName(@This()); }.name; }
        \\    };
        \\    const name = S.get();
        \\    const prefix = "root.start.S.get__struct_";
        \\    if (name.len <= prefix.len) return 1;
        \\    for (prefix, 0..) |c, i| if (name[i] != c) return 2;
        \\    for (name[prefix.len..]) |c| if (c < '0' or c > '9') return 3;
        \\    return 0;
        \\}
    , "start", 0);
}

test "tuple concatenation with a record array preserves its element identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const R = struct { n: f32 = 42 };
        \\    const Other = struct { n: f32 = 42 };
        \\    const a = .{R{ .n = 7 }} ++ @as([2]R, @splat(.{}));
        \\    if (@TypeOf(a) != [3]R or @TypeOf(a) == [2]R or @TypeOf(a) == [3]Other) return 1;
        \\    return if (a[0].n == 7 and a[2].n == 42) 0 else 2;
        \\}
    , "start", 0);
}

test "record reflection distinguishes missing slices and sentinel string defaults across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\export fn start() u8 {
        \\    const info = @typeInfo(R).@"struct";
        \\    if (info.field_attrs[1].defaultValue(info.field_types[1]) != null) return 1;
        \\    const text = info.field_attrs[0].defaultValue(info.field_types[0]).?;
        \\    if (text[text.len] != 0) return 2;
        \\    return text[1];
        \\}
    ;
    try tests.checkSource(&s, "const R = struct { text: [:0]const u8 = \"zig\", missing: []const u8 };" ++ source, "start", 'i');
    try tests.checkSource(&s, "const R = struct { text: [:0]const u8 = \"bar\", missing: []const u8 };" ++ source, "start", 'a');
}

test "record byte slice default follows a named constant across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn read(comptime R: type) u8 {
        \\    const r = R{};
        \\    const info = @typeInfo(R).@"struct";
        \\    const text = info.field_attrs[0].defaultValue(info.field_types[0]).?;
        \\    if (r.text.len != text.len or r.text[1] != text[1]) return 1;
        \\    return text[1];
        \\}
        \\export fn start() u8 {
        \\    const R = struct { text: []const u8 = label };
        \\    return read(R);
        \\}
    ;
    try tests.checkSource(&s, "const label: []const u8 = \"abc\";" ++ source, "start", 'b');
    try tests.checkSource(&s, "const label: []const u8 = \"xy\";" ++ source, "start", 'y');
}

test "record address default retains global identity across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const R = struct { p: *const usize = &amount };
        \\fn reset(r: *R) void {
        \\    const info = @typeInfo(R).@"struct";
        \\    if (info.field_attrs[0].defaultValue(info.field_types[0])) |p| r.p = p;
        \\}
        \\export fn start() usize {
        \\    const info = @typeInfo(R).@"struct";
        \\    const p = info.field_attrs[0].defaultValue(info.field_types[0]) orelse return 1;
        \\    const r = R{};
        \\    if (r.p != p or p != &amount) return 2;
        \\    var dest: R = undefined;
        \\    reset(&dest);
        \\    return dest.p.*;
        \\}
    ;
    try tests.checkSource(&s, "const amount: usize = 123;" ++ source, "start", 123);
    try tests.checkSource(&s, "const amount: usize = 567;" ++ source, "start", 567);
}

test "aligned pointer defaults use the alias declaration's scope and alignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const alias: *align(1) const usize = &amount;
        \\const R = struct { p: *allowzero align(1) const usize = alias };
        \\export fn start() usize {
        \\    const info = @typeInfo(R).@"struct";
        \\    const p = info.field_attrs[0].defaultValue(info.field_types[0]) orelse return 1;
        \\    const r = R{};
        \\    if (r.p != p or p != &amount) return 2;
        \\    return r.p.*;
        \\}
    ;
    try tests.checkSource(&s, "const amount: usize = 123;" ++ source, "start", 123);
    try tests.checkSource(&s, "const amount: usize = 567;" ++ source, "start", 567);
}

test "nested slice defaults follow edits to the named string array" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const R = struct { rows: []const []const u8 = &entries };
        \\fn address(p: anytype) usize {
        \\    const info = @typeInfo(@TypeOf(p)).pointer;
        \\    if (info.size != .many or info.child != []const u8) return 0;
        \\    return @intFromPtr(p);
        \\}
        \\export fn start() u8 {
        \\    const info = @typeInfo(R).@"struct";
        \\    const rows = info.field_attrs[0].defaultValue(info.field_types[0]) orelse return 1;
        \\    const r = R{};
        \\    if (r.rows.len != rows.len or rows.len != 2) return 2;
        \\    if (r.rows[0][1] != 'b') return 3;
        \\    var dest: R = undefined;
        \\    dest.rows = rows;
        \\    if (address(rows.ptr) != @intFromPtr(r.rows.ptr)) return 4;
        \\    return dest.rows[1][0];
        \\}
    ;
    try tests.checkSource(&s, "const entries: [2][]const u8 = [_][]const u8{ \"abc\", \"xyz\" };" ++ source, "start", 'x');
    try tests.checkSource(&s, "const entries: [2][]const u8 = [_][]const u8{ \"ab\", \"qw\" };" ++ source, "start", 'q');
}

test "record default pointers reflect edits to the default expression's dependency" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const R = struct { n: u16 = amount, missing: u16 };
        \\export fn start() u16 {
        \\    const info = @typeInfo(R).@"struct";
        \\    if (info.field_attrs[1].default_value_ptr != null) return 1;
        \\    const ptr: *const u16 = @ptrCast(@alignCast(info.field_attrs[0].default_value_ptr.?));
        \\    return ptr.*;
        \\}
    ;
    try tests.checkSource(&s, "const amount = 393;" ++ source, "start", 393);
    try tests.checkSource(&s, "const amount = 0;" ++ source, "start", 0);
}

test "record reflection reads typed defaults in field order across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const R = struct { n: u16 = amount, text: *const [3:0]u8 = "zig", absent: u8, comptime fixed: u8 = 2 };
        \\export fn start() u16 {
        \\    const info = @typeInfo(R).@"struct";
        \\    if (info.is_tuple or info.backing_integer != null) return 0;
        \\    if (info.field_attrs[0].@"align" != null or !info.field_attrs[3].@"comptime") return 1;
        \\    if (info.field_attrs[2].defaultValue(u8) != null) return 2;
        \\    const T = info.field_types[1];
        \\    const text = info.field_attrs[1].defaultValue(T).?;
        \\    if (text[2] != 'g') return 3;
        \\    return info.field_attrs[0].defaultValue(u16).?;
        \\}
    ;
    try tests.checkSource(&s, "const amount = 347;" ++ source, "start", 347);
    try tests.checkSource(&s, "const amount = 589;" ++ source, "start", 589);
}

test "metadata projections preserve layout, field order and literal defaults" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct(i16) { x: u7, y: u9 = 325 };
        \\const U = extern union { n: u32, p: *anyopaque };
        \\export fn start() u8 {
        \\    const p = @typeInfo(P).@"struct";
        \\    if (p.layout != .@"packed" or p.backing_integer != i16) return 1;
        \\    if (p.field_attrs[1].defaultValue(p.field_types[1]).? != 325) return 2;
        \\    const u = @typeInfo(U).@"union";
        \\    if (u.layout != .@"extern" or u.field_types[1] != *anyopaque) return 3;
        \\    if (u.field_types[0] != u32 or u.field_attrs[1].@"align" != null) return 4;
        \\    const t = @typeInfo(@TypeOf(.{"zig", @as(u16, 511)})).@"struct";
        \\    const text = t.field_attrs[0].defaultValue(t.field_types[0]).?;
        \\    if (text[1] != 'i') return 5;
        \\    if (t.field_attrs[1].defaultValue(t.field_types[1]).? != 511) return 6;
        \\    const f = @typeInfo(fn (u8, u32) void).@"fn";
        \\    if (f.param_types[1].? != u.field_types[0]) return 7;
        \\    const a = @typeInfo(@TypeOf(.{ .n = @as(u8, 43) })).@"struct";
        \\    return @as(*const u8, @ptrCast(a.field_attrs[0].default_value_ptr)).*;
        \\}
    , "start", 43);
}

test "typed comptime integer accumulates reflected field sizes in a file block" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const types = @typeInfo(Elem).@"struct".field_types;
        \\const count: comptime_int = blk: {
        \\    var largest: comptime_int = 1;
        \\    for (types) |T| largest = @max(largest, @sizeOf(T));
        \\    break :blk @max(1, 64 / largest);
        \\};
        \\export fn start() u8 { return count; }
    ;
    try tests.checkSource(&s, "const Elem = struct { a: u8, b: u64, c: u16 };\n" ++ body, "start", 8);
    try tests.checkSource(&s, "const Elem = struct { a: u8, b: u32, c: u16 };\n" ++ body, "start", 16);
}

test "file block projections freeze arrays again after a layout edit" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const result = blk: {
        \\    const info = @typeInfo(Elem).@"struct";
        \\    var sizes: [2]usize = undefined;
        \\    var aligns: [2]usize = undefined;
        \\    for (info.field_types, info.field_attrs, 0..) |T, attrs, i| {
        \\        sizes[i] = @sizeOf(T);
        \\        aligns[i] = attrs.@"align" orelse @alignOf(T);
        \\    }
        \\    if (aligns[1] == 8) @compileError("bad alignment");
        \\    break :blk .{ .sizes = sizes, .aligns = aligns };
        \\};
        \\export fn start() u8 {
        \\    return @intCast(result.sizes[0] * 10 + result.aligns[1] + result.sizes[1]);
        \\}
    ;
    try tests.checkSource(&s, "const Elem = struct { a: u32, b: u16 align(4) };\n" ++ body, "start", 46);
    try testing.expectError(error.ComptimeError, s.compile("const Elem = struct { a: u32, b: u16 align(8) };\n" ++ body, "start"));
    try tests.checkSource(&s, "const Elem = struct { a: u32, b: u16 align(16) };\n" ++ body, "start", 58);
}

test "a tuple argument preserves a forwarded comptime record type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const H = struct {};
        \\fn use(args: anytype) u8 { return if (args[0] == H) 42 else 1; }
        \\fn check(comptime T: type) u8 { return use(.{T}); }
        \\export fn start() u8 { return check(H); }
    , "start", 42);
}

test "optional type arguments retain their type and spelling through an anytype tuple" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const H = struct { n: u8 };
        \\fn probe(a: anytype, comptime expected: type) bool {
        \\    if (@TypeOf(a) != type or a != expected) return false;
        \\    const name = @typeName(a);
        \\    return name[0] == '?' and name[name.len - 1] == 'H';
        \\}
        \\fn use(args: anytype) u8 {
        \\    if (!probe(args[0], ?H)) return 1;
        \\    if (!probe(args[1], ?[]const H)) return 2;
        \\    return 42;
        \\}
        \\fn check(comptime T: type) u8 { return use(.{ ?T, ?[]const T }); }
        \\export fn start() u8 { return check(H); }
    , "start", 42);
}

test "a sibling receiver resolves its annotation in the enclosing specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        val: T,
        \\        fn init(n: T) @This() { return .{ .val = n }; }
        \\        fn get(self: @This()) T { return self.val; }
        \\    };
        \\}
        \\fn Impl(comptime T: type) type {
        \\    return struct {
        \\        const box: Box(T) = .init(21);
        \\        fn get() T { return box.get(); }
        \\    };
        \\}
        \\export fn start() u8 { return @intCast(Impl(u8).get() + Impl(u16).get()); }
    , "start", 42);
}

test "a reflected union method alias captures its declaring type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Impl(comptime T: type, comptime fail: bool) type {
        \\    return struct {
        \\        pub fn parse(n: anytype) error{Bad}!T {
        \\            if (fail) return error.Bad;
        \\            return .{ .n = n };
        \\        }
        \\    };
        \\}
        \\const U = union(enum) { n: u8, empty, pub const parse = Impl(@This(), false).parse; };
        \\fn read(comptime T: type, n: u8) error{Bad}!T {
        \\    if (@typeInfo(@TypeOf(@field(T, "parse"))) != .@"fn") return error.Bad;
        \\    return T.parse(n);
        \\}
        \\export fn start() u8 { const u = read(U, 42) catch return 1; return u.n; }
    , "start", 42);
}

test "reflected optional slices preserve a qualified record element" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Namespace = struct { pub const Row = struct { name: []const u8 }; };
        \\const Obj = struct { rows: ?[]const Namespace.Row = null };
        \\export fn start() u8 {
        \\    inline for (@typeInfo(Obj).@"struct".field_types) |F| {
        \\        if (@typeInfo(@typeInfo(F).optional.child).pointer.child == Namespace.Row) return 42;
        \\    }
        \\    return 1;
        \\}
    , "start", 42);
}

test "reflected optional enum defaults distinguish absent, null and tag" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u32) { a = 1, b = 40, _, pub const count = 2; };
        \\const Obj = struct { missing: ?Kind, empty: ?Kind = null, set: ?Kind = .b };
        \\export fn start() u8 {
        \\    const info = @typeInfo(Obj).@"struct";
        \\    var n: u8 = 0;
        \\    inline for (info.field_types, info.field_attrs) |T, attrs| {
        \\        if (attrs.defaultValue(T)) |v| {
        \\            if (v) |tag| n += @intCast(@intFromEnum(tag)) else n += 2;
        \\        }
        \\    }
        \\    return n;
        \\}
    , "start", 42);
}

test "reflected optional fields look up siblings in the enclosing namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Namespace = struct {
        \\    pub const Options = struct { n: u8 };
        \\    pub const Obj = struct { tag: ?Options = null };
        \\};
        \\fn check(comptime T: type) u8 {
        \\    inline for (@typeInfo(T).@"struct".field_types) |F| {
        \\        if (@typeInfo(F).optional.child == Namespace.Options) return 42;
        \\    }
        \\    return 1;
        \\}
        \\export fn start() u8 { return check(Namespace.Obj); }
    , "start", 42);
}

test "reflected slices keep an enum with declarations across a field store" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u32) { a = 2, b = 40, _, pub const count = 2; };
        \\const Obj = struct { kinds: ?[]const Kind = null };
        \\const Input = struct { items: []const Kind };
        \\fn set(obj: *Obj, values: []const Kind) void { obj.kinds = values; }
        \\export fn start() u8 {
        \\    const Slice = @typeInfo(@FieldType(Obj, "kinds")).optional.child;
        \\    const E = @typeInfo(Slice).pointer.child;
        \\    if (E != @typeInfo(@FieldType(Input, "items")).pointer.child) return 1;
        \\    var o: Obj = .{};
        \\    set(&o, &.{ .a, .b });
        \\    const v = o.kinds orelse return 2;
        \\    if (v.len != E.count) return 3;
        \\    return @intCast(@backingInt(v[0]) + @backingInt(v[1]));
        \\}
    , "start", 42);
}

test "reflected optional slice follows the field's element view alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const R = struct { uri: ?Uri = null };
        \\export fn start() u8 {
        \\    inline for (@typeInfo(R).@"struct".field_types) |F| {
        \\        if (@typeInfo(F).optional.child == []const u8) return 42;
        \\    }
        \\    return 1;
        \\}
    ;
    try tests.checkSource(&s, "const Uri = []const u8;\n" ++ body, "start", 42);
    try tests.checkSource(&s, "const Uri = []u8;\n" ++ body, "start", 1);
}

test "reflected optional slice keeps its anonymous record child" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { items: ?[]const struct { code: u16 } = null };
        \\fn check(comptime T: type) u8 {
        \\    const A = @typeInfo(T).@"struct".field_types[0];
        \\    const S = @typeInfo(A).optional.child;
        \\    const P = @typeInfo(S).pointer;
        \\    if (!P.attrs.@"const" or P.size != .slice) return 1;
        \\    if (@typeInfo(P.child).@"struct".field_types[0] != u16) return 2;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(R); }
    , "start", 42);
}

test "paired field reflection preserves an optional slice's slice element" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn valid(T: type) bool {
        \\    return switch (@typeInfo(T)) {
        \\        .@"struct" => |info| {
        \\            for (info.field_types, info.field_attrs) |F, a| {
        \\                if (!a.@"comptime" and !valid(F)) return false;
        \\            }
        \\            return true;
        \\        },
        \\        .optional => |o| valid(o.child),
        \\        .pointer => |p| p.size == .slice and p.child == []u16,
        \\        else => false,
        \\    };
        \\}
        \\export fn start() u8 { return @intFromBool(comptime valid(S)); }
    ;
    try tests.checkSource(&s, "const S = struct { comptime skip: u8 = 3, rows: ?[]const []u16 };\n" ++ body, "start", 1);
    try tests.checkSource(&s, "const S = struct { comptime skip: u8 = 3, rows: ?[]const []const u16 };\n" ++ body, "start", 0);
}

test "ordinary comptime for pairs reflected types with edited field alignments" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const Scale = enum(i8) {
        \\    small = -3, large = 7,
        \\    fn units(self: Scale) usize { return if (self == .small) 8 else 16; }
        \\};
        \\export fn start() u8 {
        \\    const result = comptime blk: {
        \\        const info = @typeInfo(Elem).@"struct";
        \\        const Entry = struct { size: usize, index: usize, alignment: usize };
        \\        var data: [info.field_names.len]Entry = undefined;
        \\        var largest: usize = 1;
        \\        for (info.field_types, info.field_attrs, 0..) |T, attrs, i| {
        \\            data[i] = .{ .size = @sizeOf(T), .index = i, .alignment = attrs.@"align" orelse @alignOf(T) };
        \\            largest = @max(largest, data[i].alignment);
        \\        }
        \\        for (1..data.len) |i| {
        \\            const item = data[i];
        \\            var j: usize = i;
        \\            while (j > 0 and data[j - 1].alignment < item.alignment) : (j -= 1) {
        \\                data[j] = data[j - 1];
        \\            }
        \\            data[j] = item;
        \\        }
        \\        var bytes: [data.len]usize = undefined;
        \\        var fields: [data.len]usize = undefined;
        \\        for (data, 0..) |item, i| {
        \\            bytes[i] = item.size;
        \\            fields[i] = item.index;
        \\        }
        \\        const scale: Scale = if (largest == 8) .small else .large;
        \\        break :blk .{ .bytes = bytes, .fields = fields, .scale = scale };
        \\    };
        \\    if (@TypeOf(result.scale) != Scale) return 6;
        \\    if (result.fields[3] != 0 or result.bytes[3] != 1) return 1;
        \\    if (@intFromEnum(result.scale) == -3) {
        \\        if (result.fields[1] != 1 or result.fields[2] != 2) return 2;
        \\        if (result.bytes[0] != 8 or result.bytes[2] != 2) return 3;
        \\    } else {
        \\        if (@intFromEnum(result.scale) != 7) return 7;
        \\        if (result.fields[1] != 3 or result.fields[2] != 1) return 4;
        \\        if (result.bytes[0] != 2 or result.bytes[2] != 4) return 5;
        \\    }
        \\    return @intCast(result.fields[0] * 10 + result.bytes[1] + result.scale.units());
        \\}
    ;
    try tests.checkSource(&s, "const Elem = struct { a: u8, b: u32, c: u16 align(4), d: u64 };\n" ++ body, "start", 42);
    try tests.checkSource(&s, "const Elem = struct { a: u8, b: u32, c: u16 align(16), d: u64 };\n" ++ body, "start", 44);
}

test "reified union fields retain layout and source order during reflection" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const U = @Union(.@"extern", null, &.{"z", "a"}, &.{u16, u64}, &@splat(.{}));
        \\    const info = @typeInfo(U).@"union";
        \\    if (info.layout != .@"extern" or info.decl_names.len != 0) return 1;
        \\    if (info.field_types[1] != u64) return 2;
        \\    var n: u8 = 0;
        \\    inline for (info.field_names, info.field_types, info.field_attrs) |name, T, attrs| {
        \\        if (attrs.@"align" != null) return 3;
        \\        if (name[0] == 'z' and T != u16) return 4;
        \\        n = n * 10 + @sizeOf(T);
        \\    }
        \\    return n;
        \\}
    , "start", 28);
}

test "@Union preserves explicit field alignment through reflection and layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const U = @Union(.auto, null, &.{"a", "b"}, &.{u16, u8}, &.{.{}, .{ .@"align" = 8 }});
        \\    const info = @typeInfo(U).@"union";
        \\    if (info.field_attrs[0].@"align" != null) return 1;
        \\    if (info.field_attrs[1].@"align" != 8) return 2;
        \\    const V = @Union(.auto, null, info.field_names, info.field_types, info.field_attrs);
        \\    return @alignOf(V);
        \\}
    , "start", 8);
}

test "@Union accepts reflected lists and keeps the source tag identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const Input = union(enum) { z: u16, a: u64 };
        \\    const info = @typeInfo(Input).@"union";
        \\    const names = info.field_names;
        \\    const U = @Union(.auto, info.tag_type.?, names,
    ;
    const suffix =
        \\    const out = @typeInfo(U).@"union";
        \\    if (out.tag_type.? != info.tag_type.?) return 1;
        \\    if (out.field_types[0] != u16 or out.field_types[1] != u64) return 2;
        \\    if (out.field_names[1][0] != 'a') return 3;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "info.field_types, info.field_attrs);" ++ suffix, "start", 42);
    try testing.expectError(error.ArrayLengthMismatch, s.compile(prefix ++ "&.{u8}, info.field_attrs);" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "info.field_attrs, info.field_types);" ++ suffix, "start"));
}

test "@Union resolves a sibling tag in an imported union initializer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Other = union(enum) { a: u16, b: u64 };
        \\pub const Input = union(enum) {
        \\    a: u16, b: u64,
    ;
    const suffix =
        \\    pub const Output = make: {
        \\        const info = @typeInfo(Input).@"union";
        \\        break :make @Union(.auto, Kind, info.field_names, info.field_types, &@splat(.{}));
        \\    };
        \\};
    ;
    const api = prefix ++ "const Kind = @typeInfo(Input).@\"union\".tag_type.?;" ++ suffix;
    const root =
        \\const api = @import("api.zig");
        \\const Kind = enum { x, y };
        \\export fn start() u8 {
        \\    const info = @typeInfo(api.Input.Output).@"union";
        \\    if (info.tag_type.? != @typeInfo(api.Input).@"union".tag_type.?) return 1;
        \\    return 42;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = api },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = prefix ++ "const Kind = @typeInfo(Other).@\"union\".tag_type.?;" ++ suffix;
    try tests.checkFiles(&s, &files, "start", 1);
    files[1].bytes = "const Kind = enum { a, b };" ++ api;
    try testing.expectError(error.Lowering, s.beginFiles(&files, "start"));
    try testing.expectEqualStrings("ambiguous reference", s.diagnostic.?.reason.lowering);
    files[1].bytes = api;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "@Union snapshots names and types written through parallel for captures" {
    var s = Session.init(gpa);
    defer s.deinit();
    const input = "const Input = union(enum) { a: u16, b: u64 };\n";
    const prefix =
        \\    const info = @typeInfo(T).@"union";
        \\    const count = info.field_names.len;
        \\    var labels: [count][]const u8 = undefined;
        \\    var types: [count]type = undefined;
        \\    for (info.field_names, info.field_types, &labels, &types) |name, F, *label, *ty| {
        \\        label.* = name;
    ;
    const construct = "@Union(.auto, info.tag_type.?, &labels, &types, &@splat(.{}));";
    const suffix =
        \\    const info = @typeInfo(Out).@"union";
        \\    if (info.field_types[0] != u32 or info.field_types[1] != u8) return 1;
        \\    if (info.field_names[0][0] != 'a' or info.field_names[1][0] != 'b') return 2;
        \\    return 42;
        \\}
    ;
    inline for (.{ false, true }) |declaration| {
        const before = input ++ (if (declaration) "const Out = map: { const T = Input;" else "fn mapped(comptime T: type) type {") ++ prefix;
        const after = if (declaration)
            "} break :map " ++ construct ++ "};\nexport fn start() u8 {" ++ suffix
        else
            "} return " ++ construct ++ "}\nexport fn start() u8 { const Out = mapped(Input);" ++ suffix;
        try tests.checkSource(&s, before ++ "ty.* = if (F == u16) u32 else u8;" ++ after, "start", 42);
        try tests.checkSource(&s, before ++ "ty.* = if (F == u16) u32 else u64;" ++ after, "start", 1);
        try testing.expectError(error.Uninitialized, s.compile(before ++ "if (F == u16) ty.* = u32;" ++ after, "start"));
    }
}

test "@Union snapshots projected member types in their declaring scope" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Input = union(enum) {
        \\    a: A, b: B, c: noreturn,
        \\    const A = struct { const E = error{First}; pub const Output = E!usize; };
        \\    const B = struct { const E = error{Second}; pub const Output =
    ;
    const suffix =
        \\    ; };
        \\};
        \\const Out = map: {
        \\    const info = @typeInfo(Input).@"union";
        \\    var types: [info.field_names.len]type = undefined;
        \\    for (info.field_types, &types) |F, *ty| {
        \\        ty.* = if (F == noreturn) noreturn else F.Output;
        \\    }
        \\    break :map @Union(.auto, info.tag_type.?, info.field_names, &types, &@splat(.{}));
        \\};
        \\export fn start() u8 {
        \\    const info = @typeInfo(Out).@"union";
        \\    if (info.field_types[0] != error{First}!usize) return 1;
        \\    if (info.field_types[1] != error{Second}!u32) return 2;
        \\    if (info.field_types[2] != noreturn) return 3;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "E!u32" ++ suffix, "start", 42);
    try tests.checkSource(&s, prefix ++ "E!u64" ++ suffix, "start", 2);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "false" ++ suffix, "start"));
}

test "@Union snapshots imported member types only when visible and portable" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Input = @import("types.zig").Input;
        \\const Out = map: {
        \\    const info = @typeInfo(Input).@"union";
        \\    var types: [info.field_names.len]type = undefined;
        \\    for (info.field_types, &types) |F, *ty| {
        \\        ty.* = F.Output;
        \\    }
        \\    break :map @Union(.auto, info.tag_type.?, info.field_names, &types, &@splat(.{}));
        \\};
        \\export fn start() u8 {
        \\    const info = @typeInfo(Out).@"union";
        \\    if (info.field_types[0] != u32) return 1;
        \\    return 42;
        \\}
    ;
    const prefix = "pub const Input = union(enum) { a: A, b: A, const A = struct { ";
    const suffix = "; }; };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "types.zig", .bytes = prefix ++ "pub const Output = u32" ++ suffix },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = prefix ++ "pub const Output = u64" ++ suffix;
    try tests.checkFiles(&s, &files, "start", 1);
    files[1].bytes = prefix ++ "const Output = u32" ++ suffix;
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
    files[1].bytes = prefix ++ "pub const Output = error{Aaa}!u32" ++ suffix;
    try testing.expectError(error.UnsupportedUnionType, s.beginFiles(&files, "start"));
}

test "field queries use declared names and types, independent of layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct { n: i32, next: *const @This(), pub const other = 1; };
        \\    const U = union(enum) { empty, n: u32, next: *@This() };
        \\    const E = enum { n, next };
        \\    if (!@hasField(S, "n") or @hasField(S, "other")) return 1;
        \\    if (!@hasField(E, "next") or @hasField(E, "empty")) return 2;
        \\    if (!@hasField(U, "empty") or @FieldType(U, "empty") != void) return 3;
        \\    if (@FieldType(S, "next") != *const S or @FieldType(S, "next") == *S) return 14;
        \\    const Next = *const S;
        \\    if (@TypeOf(Next) != type or Next != @FieldType(S, "next")) return 15;
        \\    if (@FieldType(U, "next") != *U or @FieldType(U, "next") == *S) return 5;
        \\    const T = @FieldType(S, "n");
        \\    if (T == c_int or T != i32 or T == @FieldType(U, "n")) return 6;
        \\    const A = @TypeOf(.{ .@"0" = 1, .flag = false });
        \\    if (!@hasField(A, "flag") or @hasField(A, "1")) return 7;
        \\    const B = @TypeOf(.{ 1, false });
        \\    if (!@hasField(B, "1") or @hasField(B, "01") or @hasField(B, "1_0")) return 8;
        \\    if (!@hasField([5]u8, "len") or @hasField([5]u8, "ptr")) return 9;
        \\    if (!@hasField([]u8, "ptr") or !@hasField([]const u8, "len")) return 10;
        \\    return @sizeOf(T);
        \\}
    , "start", 4);
    try testing.expectError(error.MissingMember, s.begin("const S = struct { pub const x = 1; }; export fn start() u8 { return @sizeOf(@FieldType(S, \"x\")); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin("const E = enum { x }; export fn start() u8 { return @sizeOf(@FieldType(E, \"x\")); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { return @intFromBool(@hasField(u32, \"x\")); }", "start"));
}

test "field type aliases resolve in the declaring container" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct {
        \\    payload: Payload,
        \\    pub const Payload = struct { count: Count, const Count = u16; };
        \\};
        \\const N = @FieldType(Outer.Payload, "count");
        \\const Bytes = []const u8;
        \\const Buffer = [3]u8;
        \\const Item = struct { count: u16 };
        \\fn hasCount(comptime T: type) bool {
        \\    return @hasField(T, "count") and @FieldType(T, "count") == N;
        \\}
        \\export fn start() u8 {
        \\    if (@hasField(Outer, "Payload") or !@hasField(Outer.Payload, "count")) return 1;
        \\    if (@FieldType(Outer, "payload") != Outer.Payload) return 2;
        \\    if (!@hasField(Bytes, "ptr") or @hasField(Buffer, "ptr")) return 3;
        \\    if (!hasCount(Item)) return 4;
        \\    const n: N = 42;
        \\    return @intCast(n);
        \\}
    , "start", 42);
}

test "field type aliases in signatures follow imported field edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\const Count = @FieldType(api.Header, "count");
        \\fn bump(n: *Count, step: Count) Count {
        \\    n.* +%= step;
        \\    return n.*;
        \\}
        \\export fn start() u8 {
        \\    var n: Count = 255;
        \\    return if (bump(&n, 1) == 0) 11 else 22;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = "pub const Header = extern struct { count: u8 };" },
    };
    try tests.checkFiles(&s, &files, "start", 11);
    files[1].bytes = "pub const Header = extern struct { other: u32, count: u8 };";
    try tests.checkFiles(&s, &files, "start", 11);
    try testing.expectEqual(2, s.committed.?.reused);
    files[1].bytes = "pub const Header = extern struct { count: u16 };";
    try tests.checkFiles(&s, &files, "start", 22);
    try testing.expectEqual(0, s.committed.?.reused);
    files[1].bytes = "pub const Header = extern struct { other: u16 };";
    try testing.expectError(error.MissingMember, s.beginFiles(&files, "start"));
}

test "field queries rebind imported containers and field aliases across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const S = @import("api.zig").Item;
        \\const present = @hasField(S, "n");
        \\export fn start() u8 {
        \\    if (!present) return 11;
        \\    return if (@FieldType(S, "n") == i32) 22 else 33;
        \\}
    ;
    const item = "pub const Item = struct { n: @import(\"leaf.zig\").Value };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = item },
        .{ .path = "leaf.zig", .bytes = "pub const Value = i32;" },
    };
    try tests.checkFiles(&s, &files, "start", 22);
    files[1].bytes = "pub const Item = struct { unused: bool, n: @import(\"leaf.zig\").Value };";
    try tests.checkFiles(&s, &files, "start", 22);
    try testing.expectEqual(1, s.committed.?.reused);
    files[2].bytes = "pub const Value = c_int;";
    try tests.checkFiles(&s, &files, "start", 33);
    try testing.expectEqual(0, s.committed.?.reused);
    files[1].bytes = "pub const Item = struct { m: i32 };";
    try tests.checkFiles(&s, &files, "start", 11);
    files[1].bytes = item;
    files[2].bytes = "const Value = i32;";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
    try testing.expectEqualStrings("api.zig", s.diagnostic.?.file);
    try testing.expectEqualStrings("Value", s.diagnostic.?.reason.lookup.name);
    files[2].bytes = "pub const Value = i32;";
    try tests.checkFiles(&s, &files, "start", 22);
}

test "tuple field queries follow logical indices in declarations and values" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const Has = @hasField(Pair, "!1"[1..]);
        \\export fn start() u8 {
        \\    const Local = struct { void, u16 };
        \\    if (@hasDecl(Local, "1") or @hasField(Pair, "01")) return 1;
        \\    if (!Has) return 2;
        \\    return if (@FieldType(Pair, "1") == @FieldType(Local, "1")) 3 else 4;
        \\}
    ;
    try tests.checkSource(&s, "const Pair = struct { void, u16 };" ++ body, "start", 3);
    try tests.checkSource(&s, "const Pair = struct { u64, u16 };" ++ body, "start", 3);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, "const Pair = struct { u64, i16 };" ++ body, "start", 4);
    try testing.expectEqual(0, s.committed.?.reused);
    try tests.checkSource(&s, "const Pair = struct { u64 };" ++ body, "start", 2);
}

test "iterator field types preserve captured elements and pointer qualifiers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime K: type, comptime V: type) type {
        \\    return struct { const Iterator = struct { keys: [*]const K, values: []V }; };
        \\}
        \\export fn start() u8 {
        \\    const A = Table(u16, i32);
        \\    const Keys = @FieldType(A.Iterator, "keys");
        \\    if (Keys != [*]const u16 or Keys == [*]u16) return 1;
        \\    return if (@FieldType(A.Iterator, "values") == []i32) 42 else 2;
        \\}
    , "start", 42);
}

test "nested entry pointer fields follow the parent specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    const map =
        \\fn Map(comptime V: type) type {
        \\    return struct { const Entry = struct { value_ptr: *V }; };
        \\}
    ;
    try tests.checkSource(&s, map ++
        \\export fn start() u8 {
        \\    const A = Map(u32);
        \\    const B = Map(i32);
        \\    if (@FieldType(A.Entry, "value_ptr") != *u32) return 1;
        \\    if (@FieldType(B.Entry, "value_ptr") == *u32) return 2;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.MissingMember, s.begin(map ++
        \\export fn start() u8 {
        \\    const A = Map(u32);
        \\    return @sizeOf(@FieldType(A.Entry, "missing"));
        \\}
    , "start"));
}

test "field identity belongs to its declaring file, not to the layout or instruction index" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const A = @import("a.zig");
        \\const B = @import("b.zig");
        \\export fn start() u8 {
        \\    const Child = @FieldType(A, "child");
        \\    if (Child == B.Node or A.Node != Child) return 1;
        \\    if (@FieldType(Child, "next") == *B.Node) return 2;
        \\    if (@TypeOf(Child) != type or @FieldType(Child, "next") != *Child) return 4;
        \\    return if (@FieldType(Child, "next") == *A.Node) 42 else 3;
        \\}
    ;
    const module = "child: Node, pub const Node = struct { next: *Self, const Self = @This(); };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "a.zig", .bytes = module },
        .{ .path = "b.zig", .bytes = module },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "child: @import(\"b.zig\").Node, pub const Node = struct { next: *@This() };";
    try tests.checkFiles(&s, &files, "start", 1);
    files[1].bytes = module;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a local field type follows edits to an outer alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body = "export fn start() u8 { const S = struct { x: T }; return if (@FieldType(S, \"x\") == i32) 11 else 22; }";
    try tests.checkSource(&s, "const T = i32; " ++ body, "start", 11);
    try tests.checkSource(&s, "const T = c_int; " ++ body, "start", 22);
}

test "local array types preserve element, length and sentinel through queries and literals" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const TwoBytes = [2]u8;
        \\    const a = TwoBytes{ 3, 39 };
        \\    const B = @TypeOf(a);
        \\    if (B != TwoBytes or B == [2]i8 or B == [3]u8) return 1;
        \\    if (@TypeOf(B) != type or @sizeOf(B) != 2) return 2;
        \\    const info = @typeInfo(B).array;
        \\    if (info.len != 2 or info.child != u8) return 3;
        \\    var b: B = a;
        \\    b[0] = 7;
        \\    const c = B{ b[0], a[1] };
        \\    return a[0] + c[1];
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const A: type = [2:7]u8;
        \\    const a: A = .{ 5, 35 };
        \\    if (@TypeOf(a) != A or A == [2:0]u8 or A == [2]u8) return 1;
        \\    if (@sizeOf(A) != 3) return 2;
        \\    const b: A = @splat(9);
        \\    const c: [2]u8 = b;
        \\    if (@TypeOf(c) == A or c[0] != 9) return 3;
        \\    return a[1] + b[2];
        \\}
    , "start", 42);
    const prefix = "export fn start() u8 { const A = [2]u8; const a = ";
    const suffix = "; return a[0]; }";
    try testing.expectError(error.ArrayLengthMismatch, s.compile(prefix ++ "A{1}" ++ suffix, "start"));
    try testing.expectError(error.OutOfRange, s.compile(prefix ++ "A{1,256}" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "@as(A, [2]i8{1,2})" ++ suffix, "start"));
}

test "typed undefined keeps its type across aliases and coercions without supplying bits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn start() u8 { const x: u16 = undefined; ";
    try tests.checkSource(&s, prefix ++
        \\const alias = x;
        \\const narrow: u8 = alias;
        \\var copy = narrow;
        \\copy = 37;
        \\return copy + @sizeOf(@TypeOf(alias)) + @sizeOf(@TypeOf(narrow)) + @sizeOf(@TypeOf(@as(u16, undefined)));
        \\}
    , "start", 42);
    try tests.checkSource(&s, prefix ++ "return @sizeOf(@TypeOf(x, @as(u32, 1))); }", "start", 4);
    try tests.checkSource(&s, prefix ++ "var y: u8 = x; y = 42; return y; }", "start", 42);
    try tests.checkSource(&s, prefix ++ "var y: f32 = x; y = @floatFromInt(x); y = 42.0; return @intFromBool(y == 42.0); }", "start", 1);
    try tests.checkSource(&s, prefix ++ "const y: u8 = @intCast(x); return @sizeOf(@TypeOf(y)); }", "start", 1);
    try tests.checkSource(&s, prefix ++ "var y: u32 = x; const T = @TypeOf(y); y = 42; return @sizeOf(T); }", "start", 4);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const y: bool = x; _ = y; return 0; }", "start"));
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "comptime { if (x == 0) unreachable; } return 0; }", "start"));
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "const y: u8 = x; return y + 1; }", "start"));
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "var y: u8 = 42; y = x; return y; }", "start"));
    try testing.expectError(error.Uninitialized, s.begin("export fn start() u8 { const b: bool = undefined; return if (b) 1 else 2; }", "start"));
    try testing.expectError(error.Uninitialized, s.begin("export fn start() u8 { return @as(u8, undefined) + 1; }", "start"));
    try testing.expectError(error.ComptimeError, s.begin("export fn start() u8 { const b: bool = undefined; @setRuntimeSafety(b); return 0; }", "start"));
    try tests.checkSource(&s, "export fn start() u8 { const bytes: [37]u8 = undefined; const view: []const u8 = &bytes; return @intCast(view.len); }", "start", 37);
}

test "interned undefined values and extrema retain their types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const flag: bool = undefined;
        \\    const bit: u1 = undefined;
        \\    const n: usize = undefined;
        \\    if (@TypeOf(flag) != bool) return 1;
        \\    if (@TypeOf(bit) != u1) return 2;
        \\    if (@TypeOf(n) != usize) return 3;
        \\    const x: u16 = undefined;
        \\    var y: u32 = 1000000;
        \\    _ = &y;
        \\    const lo = @min(x, y);
        \\    const hi = @max(y, x);
        \\    return @sizeOf(@TypeOf(lo)) * 10 + @sizeOf(@TypeOf(hi));
        \\}
    , "start", 24);
    try testing.expectError(error.Uninitialized, s.begin("export fn start() u8 { const x: u8 = undefined; return @min(x, 42); }", "start"));
    try testing.expectError(error.Uninitialized, s.begin("export fn start() u8 { const x: u8 = undefined; const y = @max(42, x, 100); return y; }", "start"));
}

test "undefined float peers keep precision without producing a value" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn start() u8 { const x: f64 = undefined; ";
    try tests.checkSource(&s, prefix ++
        \\const half: f16 = @floatCast(x);
        \\if (@TypeOf(half) != f16) return 1;
        \\if (@TypeOf(@min(half, 1.0)) != f16) return 2;
        \\if (@TypeOf(@max(half, @as(f32, 1), x)) != f64) return 3;
        \\if (@TypeOf(half, @as(f32, 1)) != f32) return 4;
        \\if (@TypeOf(@min(@as(u16, undefined), @as(f32, 2))) != f32) return 5;
        \\return 42; }
    , "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "const y = @max(x, 1.0); return @intFromBool(y == 1.0); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const y: u8 = x; return y; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { var n: u32 = 1; _ = &n; const x: f32 = undefined; const y = @min(x, n); return @sizeOf(@TypeOf(y)); }", "start"));
}

test "void guards follow re-exported namespaces through edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\export fn start() u8 {
        \\    if (api.Mode == void) return 11;
        \\    if (void != api.Mode) return 42;
        \\    return 0;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = "pub const Mode = @import(\"leaf.zig\").Mode;" },
        .{ .path = "leaf.zig", .bytes = "pub const Mode = struct { pub const active = 42; };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "pub const Mode = void;";
    try tests.checkFiles(&s, &files, "start", 11);
}

test "noreturn guards follow imported nominal types through edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\export fn start() u8 {
        \\    if (api.Native == noreturn) return 11;
        \\    if (noreturn != api.Native) return 42;
        \\    return 0;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = "pub const Native = if (true) R else noreturn; const R = struct { pub const active = true; };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Native = noreturn;";
    try tests.checkFiles(&s, &files, "start", 11);
}

test "type comparisons follow imported aliases through edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Api = @import("api.zig");
        \\const distinct = i32 != Api.Item;
        \\export fn start() u8 {
        \\    if (Api.Item == void) return 11;
        \\    return if (distinct) 22 else 33;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = "pub const Item = @import(\"leaf.zig\").Value;" },
        .{ .path = "leaf.zig", .bytes = "pub const Value = i32;" },
    };
    try tests.checkFiles(&s, &files, "start", 33);
    files[2].bytes = "pub const Value = c_int;";
    try tests.checkFiles(&s, &files, "start", 22);
    files[2].bytes = "pub const Value = void;";
    try tests.checkFiles(&s, &files, "start", 11);
    files[2].bytes = "pub const Value = 0;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[2].bytes = "const Value = void;";
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "start"));
    files[2].bytes = "pub const Value = i32;";
    try tests.checkFiles(&s, &files, "start", 33);
}

test "void comparisons follow a namespace alias without evaluating its declarations" {
    var s = Session.init(gpa);
    defer s.deinit();
    const present =
        \\pub const Feature = struct {
        \\    pub const version = 23;
        \\    const unused = @compileError("unused");
        \\};
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Feature = api.Feature;
        \\export fn start() u8 {
        \\    if (Feature != void) return Feature.version;
        \\    if (void == Feature) return 41;
        \\    return 0;
        \\}
        },
        .{ .path = "api.zig", .bytes = present },
    };
    try tests.checkFiles(&s, &files, "start", 23);
    files[1].bytes = "pub const Feature = void;";
    try tests.checkFiles(&s, &files, "start", 41);
    files[1].bytes = present;
    try tests.checkFiles(&s, &files, "start", 23);
}

const lang_import = "pub const lang = @import(\"lang.zig\");";
const lang_source =
    \\pub const Type = union(enum) {
    \\    pointer: Pointer,
    \\    pub const Pointer = struct {
    \\        child: type,
    \\        sentinel_ptr: ?*const anyopaque,
    \\        pub inline fn sentinel(comptime self: Pointer) ?self.child {
    \\            const value: *const self.child = @ptrCast(@alignCast(self.sentinel_ptr orelse return null));
    \\            return value.*;
    \\        }
    \\        pub inline fn other(comptime self: Pointer) ?self.child { return 513; }
    \\    };
    \\};
;

fn reflectionFiles(root: [:0]const u8) [3]Session.Source {
    return .{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "std:std.zig", .bytes = lang_import },
        .{ .path = "std:lang.zig", .bytes = lang_source },
    };
}

test "comptime reflection arguments carry the prototype rather than a runtime value" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const Info = @import("std").lang.Type;
        \\fn Result(comptime info: Info) type { return info.@"fn".return_type.?; }
        \\fn First(comptime info: @import("std").lang.Type) type { return info.@"fn".param_types[0].?; }
        \\export fn probe() usize {
        \\    comptime var info = @typeInfo(@TypeOf(target));
        \\    _ = &info;
        \\    if (!info.@"fn".is_generic or info.@"fn".attrs.@"callconv".eql(.c)) return 1;
        \\    const copy = @typeInfo(@TypeOf(target));
        \\    if (First(copy) != f32) return 2;
        \\    return @sizeOf(Result(copy));
        \\}
    ;
    var files = reflectionFiles("fn target(comptime _: f32) u32 { @compileError(\"unused\"); }" ++ body);
    try tests.checkFiles(&s, &files, "probe", 4);
    files[0].bytes = "fn target(comptime _: f32) u64 { @compileError(\"unused\"); }" ++ body;
    try tests.checkFiles(&s, &files, "probe", 8);
    files[0].bytes =
        \\const Info = union(enum) { int: void };
        \\fn accept(comptime _: Info) type { return void; }
        \\export fn probe() u8 { _ = accept(@typeInfo(u8)); return 0; }
    ;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "probe"));
}

test "tuple default retains literal bytes across comptime frame and equal length edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn probe() u8 { const t = @typeInfo(@TypeOf(.{true, \"";
    const suffix =
        \\"})).@"struct";
        \\    const attrs = t.field_attrs[1];
        \\    const text = attrs.defaultValue(t.field_types[1]).?;
        \\    return comptime text[2];
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "abcd" ++ suffix, "probe", 'c');
    try tests.checkSource(&s, prefix ++ "abXd" ++ suffix, "probe", 'X');
}

test "typed reflection retains the active payload through aliases" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn width(comptime T: type) u8 {
        \\    const info: Info = @typeInfo(T);
        \\    if (info != .int) return 0;
        \\    if (info.int.signedness != .unsigned) return 1;
        \\    return @intCast(info.int.bits);
        \\}
        \\export fn start() u8 { return width(u32) + width(i16) + width(bool); }
    ;
    var files = reflectionFiles("const Info = @import(\"std\").lang.Type;\n" ++ body);
    try tests.checkFiles(&s, &files, "start", 33);
    files[0].bytes = "const Info = u32;\n" ++ body;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = "const Info = @import(\"std\").lang.Type;\n" ++ body;
    try tests.checkFiles(&s, &files, "start", 33);
}

test "layout follows the selected factory and each specialization's captured members" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Store = @import("store.zig").Store;
        \\export fn start() u8 {
        \\    return @sizeOf(Store(9)) + @sizeOf(Store(17)) * 2 + @sizeOf(Store(33)) * 10;
        \\}
    ;
    const store =
        \\fn fits(n: u16) bool { return n <= 16; }
        \\pub fn Store(comptime n: u16) type {
        \\    if (fits(n)) return packed struct(Word) {
        \\        const Word = @Int(.unsigned, n);
        \\        word: Word,
        \\    };
        \\    return extern struct {
        \\        const count = (n + 15) / 16;
        \\        words: [count]u16,
        \\    };
        \\}
    ;
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "store.zig", .bytes = store },
    };
    try tests.checkFiles(&s, &files, "start", 70);
}

test "explicit and implicit container names agree for ordinary and comptime operands" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn width(comptime T: type) u8 { return @sizeOf(T); }
        \\fn add(comptime value: u8) u8 { return value + 1; }
        \\fn Box(comptime W: type, comptime b: u8) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Word = W;
        \\        const bias: u8 = b;
        \\        const offset = @This().bias + 2;
        \\        comptime {}
        \\        fn read() u8 {
        \\            const Here = @This();
        \\            return width(Self.Word) + @sizeOf(Here.Word) + add(@This().bias) + Self.offset;
        \\        }
        \\    };
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "export fn start() u8 { return Box(u32, 37).read() + Box(u16, 7).read(); }", "start", 106);
    const use = "fn read() u8 { return @This().val; } }; export fn start() u8 { return Box.read(); }";
    try tests.checkSource(&s, "const Box = struct { const val = 20; " ++ use, "start", 20);
    // Moving the declaration to file scope leaves the method source unchanged.
    try testing.expectError(error.MissingMember, s.compile("const val = 20; const Box = struct { " ++ use, "start"));
}

test "qualified factory constants use the selected captures even inside another specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn score(comptime T: type, comptime n: u8) u8 { return n + @sizeOf(T); }
        \\fn Make(comptime W: type, comptime b: u8) type {
        \\    return struct {
        \\        const Word = W;
        \\        const bias: u8 = b;
        \\        fn read() u8 {
        \\            return Make(u32, 37).bias + @sizeOf(Make(u32, 37).Word)
        \\                + 2 * score(Make(u16, 5).Word, Make(u16, 5).bias);
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Make(u8, 1).read(); }
    , "start", 55);
}

test "packed factory fields can have zero, one or two words" {
    var s = Session.init(gpa);
    defer s.deinit();
    const factory =
        \\fn Box(comptime n: u16) type {
        \\    return packed struct(Word) {
        \\        const Word = @Int(.unsigned, n);
        \\        word: Word,
        \\    };
        \\}
        \\fn size(comptime T: type) u8 { return @sizeOf(T); }
    ;
    try tests.checkSource(&s, factory ++
        \\export fn start() u8 { return 10 * size(Box(0)) + size(Box(5)); }
    , "start", 1);
    try tests.checkSource(&s, factory ++
        \\export fn start() u8 { return size(Box(64)) + size(Box(65)) + size(Box(127)) + size(Box(128)); }
    , "start", 56);
}

test "packed factory constants complement a sibling integer at its captured width" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime n: u16) type {
        \\    return packed struct(Word) {
        \\        const Self = @This();
        \\        const Word = @Int(.unsigned, n);
        \\        word: Word,
        \\        pub const initial: Self = .{ .word = ~@as(Word, 0) };
        \\    };
        \\}
        \\fn count(comptime T: type) u8 { const a = T.initial; return @popCount(a.word); }
        \\export fn start() u8 { return count(Box(0)) + count(Box(5)) + count(Box(127)); }
    , "start", 132);
}

test "packed factory methods follow edits to the captured width and initial value" {
    var s = Session.init(gpa);
    defer s.deinit();
    const factory =
        \\fn identity(comptime T: type) type { return T; }
        \\pub fn Flags(comptime width: u16) type {
        \\    return packed struct(Bits) {
        \\        const Self = @This();
        \\        const Bits = @Int(.unsigned, width);
        \\        const Mask = identity(Bits);
        \\        comptime { if (width == 7) @compileError("too narrow"); }
        \\        data: Bits,
        \\        fn bit(i: u3) Bits { return @as(Mask, 1) << i; }
        \\        pub fn flip(self: *Self, i: u3) void { self.data ^= bit(i); }
        \\        pub fn count(self: Self) u8 { return @popCount(self.data); }
        \\        pub const initial: Self = .{ .data =
    ;
    const root =
        \\const Flags = @import("flags.zig").Flags;
        \\export fn start() u8 {
        \\    var flags: Flags(
    ;
    const prefix, const suffix = comptime std.mem.cut(u8, factory, "(Bits)").?;
    inline for (.{ .{ 8, 128 }, .{ 9, 256 }, .{ 9, 259 }, .{ 63, 259 }, .{ 8, 128 } }) |edit| {
        var present: [64]bool = @splat(false);
        for (0..edit[0]) |i| present[i] = (@as(u64, edit[1]) >> @intCast(i)) & 1 != 0;
        for ([_]usize{ 7, 1, 0 }) |i| present[i] = !present[i];
        const init_value = std.fmt.comptimePrint("{d}", .{edit[1]}) ++ " }; }; }";
        var files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root ++ std.fmt.comptimePrint("{d}", .{edit[0]}) ++ ") = .initial; flags.flip(7); flags.flip(1); flags.flip(0); return flags.count(); }" },
            .{ .path = "flags.zig", .bytes = factory ++ init_value },
        };
        try tests.checkFiles(&s, &files, "start", std.mem.countScalar(bool, &present, true));
        if (edit[0] == 63) {
            // The same byte size is not sufficient for the backing integer.
            files[1].bytes = prefix ++ "(u64)" ++ suffix ++ init_value;
            try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
        }
    }
}

test "dependent comptime arguments recheck the helper and the byte at the asserted end" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn window(p: anytype, comptime bias: Width(@TypeOf(p)), n: usize) u8 {
        \\    const result = p[1..n :0];
        \\    return result[0] + result[result.len] + bias;
        \\}
        \\export fn start() u8 {
        \\    const bytes: [:0]const u8 = "xR3";
        \\    return window(bytes.ptr, 7, 3);
        \\}
    ;
    const width = "fn Width(comptime P: type) type { return @typeInfo(P).pointer.child; }";
    try tests.checkSource(&s, source ++ width, "start", 'R' + 7);
    try testing.expectError(error.ArgumentOutOfRange, s.compile(source ++ "fn Width(comptime _: type) type { return u1; }", "start"));
    const before, const after = comptime std.mem.cut(u8, source, "7, 3").?;
    try tests.checkSource(&s, before ++ "7, 2" ++ after ++ width, "start", error.ReachedUnreachable);
}

test "a generic sentinel view borrows the many pointer's storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const view =
        \\fn View(comptime P: type, comptime end: u8) type {
        \\    return @Pointer(.slice, @typeInfo(P).pointer.attrs, u8, end);
        \\}
        \\fn view(p: anytype, comptime end: u8, n: usize) View(@TypeOf(p), end) {
        \\    return p[0..n :end];
        \\}
    ;
    try tests.checkSource(&s, view ++
        \\export fn start() u8 {
        \\    const bytes: []const u8 = "*";
        \\    return view(bytes.ptr, 0, 1)[0];
        \\}
    , "start", 42);
    s.gpa.free(try s.compile(view ++
        \\fn borrow() [:0]const u8 {
        \\    const a = [_]u8{42, 0};
        \\    const bytes: []const u8 = &a;
        \\    return view(bytes.ptr, 0, 1);
        \\}
        \\export fn start() u8 { return borrow()[0]; }
    , "start"));
}

test "integer slice and many pointer peers retain only a common sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = reflectionFiles(
        \\fn end(x: anytype) u16 {
        \\    return @typeInfo(@TypeOf(x)).pointer.sentinel().?;
        \\}
        \\export fn start() u16 {
        \\    const a: [:999]const u16 = &.{1};
        \\    const b: [:743]const u16 = &.{2};
        \\    const last = blk: {
        \\        switch (@typeInfo(@TypeOf(a))) {
        \\            .pointer => { break :blk a[a.len]; },
        \\            else => {},
        \\        }
        \\    };
        \\    if (last != 999) return 7;
        \\    if (@TypeOf(a) != [:999]const u16) return 1;
        \\    if (@TypeOf(a) == @TypeOf(b)) return 2;
        \\    if (@TypeOf(a, a) != [:999]const u16) return 3;
        \\    if (@TypeOf(a, b) != []const u16) return 4;
        \\    if (@TypeOf(a.ptr, a.ptr) != [*:999]const u16) return 5;
        \\    if (@TypeOf(b.ptr, a.ptr) != [*]const u16) return 6;
        \\    var view = a;
        \\    view = &.{3, 4};
        \\    return end(a) + end(b) + end(view.ptr);
        \\}
    );
    try tests.checkFiles(&s, &files, "start", 2741);
}

test "computed single pointer results preserve alignment and alias the argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = reflectionFiles(
        \\fn View(comptime T: type, comptime B: type) type {
        \\    var attrs = @typeInfo(B).pointer.attrs;
        \\    attrs.@"align" = 1;
        \\    return @Pointer(.one, attrs, T, null);
        \\}
        \\fn view(comptime T: type, bytes: anytype) View(T, @TypeOf(bytes)) {
        \\    return @ptrCast(bytes);
        \\}
        \\export fn start() u8 {
        \\    var data = [_]u8{ 1, 2 };
        \\    const p = view(u16, &data);
        \\    if (@TypeOf(p) != *align(1) u16) return 0;
        \\    p.* = view(u16, "AB").*;
        \\    return data[1];
        \\}
    );
    try tests.checkFiles(&s, &files, "start", 'B');
}

test "computed single pointer results load every word of an unaligned wide integer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = reflectionFiles(
        \\fn View(comptime T: type, comptime B: type) type {
        \\    var attrs = @typeInfo(B).pointer.attrs;
        \\    attrs.@"align" = 1;
        \\    return @Pointer(.one, attrs, T, null);
        \\}
        \\fn view(comptime T: type, bytes: anytype) View(T, @TypeOf(bytes)) {
        \\    return @ptrCast(bytes);
        \\}
        \\export fn start() u8 {
        \\    var bytes: [32]u8 = @splat(0);
        \\    bytes[0] = 42;
        \\    bytes[31] = 1;
        \\    const n = view(u256, &bytes).*;
        \\    return if (n == (1 << 248) + 42) 42 else 0;
        \\}
    );
    try tests.checkFiles(&s, &files, "start", 42);
}

test "computed packed pointer results retain the field layout and alias bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = reflectionFiles(
        \\fn View(comptime T: type, comptime B: type) type {
        \\    var attrs = @typeInfo(B).pointer.attrs;
        \\    attrs.@"align" = 1;
        \\    return @Pointer(.one, attrs, T, null);
        \\}
        \\fn view(comptime T: type, bytes: anytype) View(T, @TypeOf(bytes)) {
        \\    return @ptrCast(bytes);
        \\}
        \\export fn start() u8 {
        \\    const Pair = packed struct { lo: u4, hi: u4, tag: u8 };
        \\    var data = [_]u8{ 0x21, 2 };
        \\    const p = view(Pair, &data);
        \\    p.hi = view(Pair, "AB").hi;
        \\    return data[0];
        \\}
    );
    try tests.checkFiles(&s, &files, "start", 0x41);
}

test "optional C pointer type exposes its child in generic reflection" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = reflectionFiles(
        \\fn Child(comptime T: type) type { return @typeInfo(T).optional.child; }
        \\export fn start() u8 {
        \\    if (Child(?[*c]const u16) != [*c]const u16) return 1;
        \\    return 42;
        \\}
    );
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a reflected optional child supplies a generic slice sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = reflectionFiles(
        \\fn View(comptime T: type) type {
        \\    const info = @typeInfo(T).pointer;
        \\    const end: ?info.child = switch (info.size) {
        \\        .many => info.sentinel() orelse @compileError("missing sentinel"),
        \\        else => null,
        \\    };
        \\    return @Pointer(.slice, info.attrs, info.child, end);
        \\}
        \\export fn start() u8 {
        \\    if (View([*:0]const u8) != [:0]const u8) return 1;
        \\    if (View([]u16) != []u16) return 2;
        \\    if (View([]const usize) != []const usize) return 3;
        \\    return 42;
        \\}
    );
    try tests.checkFiles(&s, &files, "start", 42);
}

test "reflected child identities and pointer copies survive same-width edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn start() u8 {
        \\    comptime {
        \\        const original = @typeInfo([]const u32);
        \\        var copy = original;
        \\        copy.pointer.size = .many;
        \\        if (copy.pointer.size != .many) @compileError("lost write");
        \\        if (original.pointer.size != .slice) @compileError("aliased copy");
        \\    }
        \\    if (@typeInfo(?void).optional.child != void) return 1;
        \\    if (@typeInfo(*anyopaque).pointer.sentinel_ptr != null) return 2;
        \\    const p = @typeInfo([*]volatile T).pointer;
        \\    if (!p.attrs.@"volatile" or p.attrs.@"const") return 3;
        \\    if (p.child != @typeInfo(?T).optional.child) return 4;
        \\    if (p.child != @typeInfo([2]T).array.child) return 5;
        \\    return if (p.child == usize) 42 else 17;
        \\}
    ;
    try tests.checkSource(&s, "const T = usize;\n" ++ body, "start", 42);
    try tests.checkSource(&s, "const T = u64;\n" ++ body, "start", 17);
}

test "metadata methods load the selected scalar sentinel and track the receiver declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = reflectionFiles(
        \\export fn start() u16 {
        \\    if (@typeInfo([*]const volatile f64).pointer.sentinel() != null) return 1;
        \\    const a = @typeInfo([3:19]u16).array;
        \\    const b = @typeInfo([*:23]align(8) u16).pointer;
        \\    if (b.attrs.@"align" != 8) return 2;
        \\    return a.sentinel().? + b.sentinel().?;
        \\}
    );
    const prefix, const suffix = comptime std.mem.cut(u8, lang_source, "pub const Pointer").?;
    const header = prefix ++
        \\array: Array,
        \\pub const Array = struct {
        \\    child: type,
        \\    sentinel_ptr: ?*const anyopaque,
        \\    pub inline fn sentinel(comptime self: Array) ?self.child {
    ;
    const end = "} }; pub const Pointer" ++ suffix;
    files[2].bytes = header ++
        \\        const value: *const self.child = @ptrCast(@alignCast(self.sentinel_ptr orelse return null));
        \\        return value.*;
    ++ end;
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = header ++ "return 7;" ++ end;
    try tests.checkFiles(&s, &files, "start", 30);
}

test "pointer metadata method returns null for a pointer to a sentinel array" {
    var session = Session.init(gpa);
    defer session.deinit();
    const files = reflectionFiles(
        \\export fn start() u8 {
        \\    const ptr = @typeInfo(*const [3:9]u8).pointer;
        \\    return @intFromBool(ptr.sentinel() == null);
        \\}
    );
    try tests.checkFiles(&session, &files, "start", 1);
}

test "a nested slice sentinel passes as a comptime optional slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = reflectionFiles(
        \\fn Result(T: type, comptime end: ?T) type { return if (end == null) u8 else u16; }
        \\fn check(T: type, comptime end: ?T) Result(T, end) { return 42; }
        \\export fn start() u8 {
        \\    const p = @typeInfo([]const []const u8).pointer;
        \\    return check(p.child, p.sentinel());
        \\}
    );
    try tests.checkFiles(&s, &files, "start", 42);
}

test "pointer metadata method returns null for a reflected slice of unions" {
    var session = Session.init(gpa);
    defer session.deinit();
    const files = reflectionFiles(
        \\const U = union(enum) { number: usize, children: []const U };
        \\export fn start() u8 {
        \\    inline for (@typeInfo(U).@"union".field_types, 0..) |T, i| {
        \\        if (i == 1) {
        \\            const ptr = @typeInfo(T).pointer;
        \\            if (ptr.sentinel()) |_| return 1;
        \\        }
        \\    }
        \\    return 42;
        \\}
    );
    try tests.checkFiles(&session, &files, "start", 42);
}

test "pointer metadata methods follow edits to the selected return" {
    var session = Session.init(gpa);
    defer session.deinit();
    const root =
        \\export fn start() u16 {
        \\    return @typeInfo([]const u16).pointer.sentinel() orelse 42;
        \\}
    ;
    var files = reflectionFiles(root);
    try tests.checkFiles(&session, &files, "start", 42);
    const before, const after = comptime std.mem.cut(u8, lang_source, "return null").?;
    files[2].bytes = before ++ "return 37" ++ after;
    try tests.checkFiles(&session, &files, "start", 37);
    files[0].bytes = "export fn start() u16 { return @typeInfo([:0]u16).pointer.sentinel() orelse 1; }";
    try tests.checkFiles(&session, &files, "start", 0);
    files[0].bytes = "export fn start() u16 { return @typeInfo([]u16).pointer.other() orelse 1; }";
    try tests.checkFiles(&session, &files, "start", 513);
    const left, const right = comptime std.mem.cut(u8, lang_source, "pub inline fn other").?;
    files[2].bytes = left ++ "inline fn other" ++ right;
    try testing.expectError(error.PrivateFunction, session.beginFiles(&files, "start"));
    files[2].bytes = left ++ "pub inline fn renamed" ++ right;
    try testing.expectError(error.UnknownFunction, session.beginFiles(&files, "start"));
}

test "a dependent byte width covers an unaligned field in either byte order" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var session = Session.init(heap.allocator());
    defer session.deinit();
    const prefix =
        \\fn field(comptime T: type, bytes: []const u8, shift: u3, big: bool) T {
        \\    const len = @divCeil(@as(usize, @bitSizeOf(T)) + 7, 8);
        \\    const Word = @Int(.unsigned, len * 8);
        \\    const base = if (big) bytes.len - len else 0;
        \\    const raw: Word = @bitCast(bytes[base..][0..len].*);
        \\    const word = if (big) @byteSwap(raw) else raw;
        \\    return @truncate(word >> shift);
        \\}
        \\export fn start() u32 {
        \\    const bytes = [_]u8{ 0xb6, 0x19, 0xa3, 0x52 };
        \\    return field(
    ;
    const bytes = [_]u8{ 0xb6, 0x19, 0xa3, 0x52 };
    inline for (.{ u5, u12, u17 }, .{ 7, 5, 2 }) |T, offset| {
        inline for (.{ .little, .big }) |order| {
            const args = std.fmt.comptimePrint("{s}, &bytes, {d}, {}); }}", .{ @typeName(T), offset, order == .big });
            try tests.checkSource(&session, prefix ++ args, "start", std.mem.readPackedInt(T, &bytes, offset, order));
        }
    }
}

test "wrapping a zero-bit shift count still checks its operands" {
    var session = Session.init(gpa);
    defer session.deinit();
    const prefix =
        \\fn shift(x: u1, n: u8) u1 { return x << (@as(u0, 0) -% @as(u0, @intCast(n))); }
        \\export fn start() u8 { return shift(1,
    ;
    try tests.checkSource(&session, prefix ++ "0); }", "start", 1);
    try tests.checkSource(&session, prefix ++ "1); }", "start", error.OutOfRange);
}

test "computed slice results evaluate type helpers" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var session = Session.init(heap.allocator());
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn Bytes(comptime S: type) type { return @Pointer(.slice, @typeInfo(S).pointer.attrs, u8, null); }
        \\fn bytes(x: anytype) Bytes(@TypeOf(x)) { return @ptrCast(x); }
        \\export fn start() u8 {
        \\    const a = [_]u16{0x2a01};
        \\    const x: []const u16 = &a;
        \\    return bytes(x)[1];
        \\}
    , "start", 42);
}

test "an imported result helper removes the sentinel without copying the slice" {
    var session = Session.init(gpa);
    defer session.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const View = @import("types.zig").Plain;
        \\fn view(s: anytype) View(@TypeOf(s)) {
        \\    if (@typeInfo(@TypeOf(s)).pointer.sentinel_ptr == null) return s;
        \\    return s.ptr[0 .. s.len + 1];
        \\}
        \\export fn start() u8 {
        \\    var buf = [_:0]u16{1, 2};
        \\    const a: [:0]u16 = &buf;
        \\    const b: []const u16 = &buf;
        \\    const x = view(a);
        \\    const y = view(b);
        \\    if (@TypeOf(x) != []u16 or @TypeOf(y) != []const u16) return 1;
        \\    if (x.len != 3 or y.len != 2 or x[2] != 0) return 2;
        \\    x[1] = 42;
        \\    return @intCast(y[1]);
        \\}
        },
        .{ .path = "types.zig", .bytes =
        \\pub fn Plain(comptime P: type) type {
        \\    const info = @typeInfo(P).pointer;
        \\    return @Pointer(.slice, info.attrs, info.child, null);
        \\}
        },
    };
    try tests.checkFiles(&session, &files, "start", 42);
}

test "computed array pointer results preserve the scalar borrow and alignment" {
    var session = Session.init(gpa);
    defer session.deinit();
    const files = reflectionFiles(
        \\fn View(comptime P: type) type {
        \\    const p = @typeInfo(P).pointer;
        \\    var attrs = p.attrs;
        \\    if (attrs.@"align" == null) attrs.@"align" = @alignOf(p.child);
        \\    return @Pointer(.one, attrs, [@sizeOf(p.child)]u8, null);
        \\}
        \\fn view(x: anytype) View(@TypeOf(x)) { return @ptrCast(@alignCast(x)); }
        \\export fn start() u8 {
        \\    var x: u64 = 1;
        \\    const b = view(&x);
        \\    if (@TypeOf(b) != *align(8) [8]u8) return 1;
        \\    b[1] = 42;
        \\    if (x != 0x2a01) return 2;
        \\    var z: u64 align(16) = 0;
        \\    const a = view(&z);
        \\    if (@TypeOf(a) != *align(16) [8]u8) return 4;
        \\    const y: u64 = 0x2a00;
        \\    const c = view(&y);
        \\    if (@TypeOf(c) != *align(8) const [8]u8) return 3;
        \\    return c[1];
        \\}
    );
    try tests.checkFiles(&session, &files, "start", 42);
}

test "a reified packed slice uses ABI stride and preserves adjacent bytes" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var session = Session.init(heap.allocator());
    defer session.deinit();
    const root =
        \\const Part = packed struct { field: u24, pad: u8 };
        \\const P = packed struct { head: u16, a: Part, b: Part, tail: u16 };
        \\export fn start() u8 {
        \\    var bytes: [34]u8 = @splat(0xa5);
        \\    const p = &@import("std").mem.view(P, bytes[1..33])[1];
        \\    p.a.field = 0x123456;
        \\    p.b.field = 0x789abc;
        \\    if (p.a.field != 0x123456 or p.b.field != 0x789abc) return 1;
        \\    if (bytes[18] != 0xa5 or bytes[19] != 0x56 or bytes[22] != 0xa5) return 2;
        \\    if (bytes[23] != 0xbc or bytes[24] != 0x9a or bytes[26] != 0xa5) return 3;
        \\    if (bytes[33] != 0xa5) return 4;
        \\    return bytes[25];
        \\}
    ;
    const helper =
        \\const std = @import("std.zig");
        \\fn Copy(comptime S: type, comptime size: std.builtin.Type.Pointer.Size, comptime T: type) type {
        \\    var attrs = @typeInfo(S).pointer.attrs;
        \\    attrs.@"align" = 1;
        \\    return @Pointer(size, attrs, T, null);
        \\}
        \\fn View(comptime T: type, comptime S: type) type { return Copy(S, .slice, T); }
        \\pub fn view(comptime T: type, bytes: anytype) View(T, @TypeOf(bytes)) {
        \\    const M = Copy(@TypeOf(bytes), .many, T);
        \\    return @as(M, @ptrCast(bytes))[0..@divExact(bytes.len, @sizeOf(T))];
        \\}
    ;
    try tests.checkFiles(&session, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "std:std.zig", .bytes = lang_import ++ "pub const mem = @import(\"mem.zig\");" },
        .{ .path = "std:mem.zig", .bytes = helper },
        .{ .path = "std:lang.zig", .bytes = lang_source },
    }, "start", 0x78);
}

test "reified slice retains a record type parameter as its child" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Row = extern struct { cells: [5]u8 };
        \\fn measure(comptime T: type) u8 {
        \\    const P = @Pointer(.slice, @typeInfo([]const u8).pointer.attrs, T, null);
        \\    return @sizeOf(@typeInfo(P).pointer.child);
        \\}
        \\export fn start() u8 { return measure(Row); }
    , "start", 5);
}

test "computed slice result takes its record child from a type argument" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Row = extern struct { x: u8 };
        \\fn View(comptime T: type) type {
        \\    return @Pointer(.slice, @typeInfo([]const u8).pointer.attrs, T, null);
        \\}
        \\fn rows(comptime T: type, data: []const u8) View(T) { return @ptrCast(data); }
        \\export fn start() u8 { return rows(Row, "Hi")[1].x; }
    , "start", 'i');
}

test "reified many pointer casts bytes with record stride" {
    var session = Session.init(gpa);
    defer session.deinit();
    const body =
        \\fn rows(comptime T: type, data: []const u8) []const T {
        \\    const P = @Pointer(.many, @typeInfo([]const u8).pointer.attrs, T, null);
        \\    return @as(P, @ptrCast(data))[0..@divExact(data.len, @sizeOf(T))];
        \\}
        \\fn read() u8 { return rows(Row, "abcd")[1].a; }
    ;
    inline for (.{ "", "comptime " }) |mode| {
        try tests.checkSource(&session, "const Row = extern struct { a: u8, b: u8 };" ++ body ++ "export fn start() u8 { return " ++ mode ++ "read(); }", "start", 'c');
    }
    try tests.checkSource(&session,
        \\fn Pair(comptime T: type) type { return extern struct { a: T, b: T }; }
        \\const Row = Pair(u8);
    ++ body ++ "export fn start() u8 { return read(); }", "start", 'c');
}

test "computed slice results preserve row pointer attributes and caller borrows" {
    var session = Session.init(gpa);
    defer session.deinit();
    const helper =
        \\fn Bytes(comptime T: type) type {
        \\    return @Pointer(.slice, @typeInfo(T).pointer.attrs, u8, null);
        \\}
        \\fn bytes(p: anytype) Bytes(@TypeOf(p)) {
        \\    const M = @Pointer(.many, @typeInfo(@TypeOf(p)).pointer.attrs, u8, null);
        \\    return @as(M, @ptrCast(p))[0..p.len * @sizeOf(@TypeOf(p[0]))];
        \\}
    ;
    const head = helper ++
        \\export fn start() u8 {
        \\    var rows: [3][5]u8 = undefined;
        \\    const view = bytes(&rows);
        \\    const read: *const [3][5]u8 = &rows;
        \\    const other = bytes(read);
        \\    if (view.len != 15 or @TypeOf(other) != []const u8) return 1;
    ;
    const tail = "[13] = 42; return rows[2][3]; }";
    try tests.checkSource(&session, head ++ "view" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, session.begin(head ++ "other" ++ tail, "start"));
    try testing.expectEqualStrings("cannot assign to constant", session.diagnostic.?.reason.lowering);
    session.gpa.free(try session.compile(helper ++
        \\fn escape() []u8 {
        \\    var rows: [3][5]u8 = undefined;
        \\    return bytes(&rows);
        \\}
        \\export fn start() u8 { return escape()[0]; }
    , "start"));
}

test "forwarded slice attributes follow helper edits for caller and local arrays" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var session = Session.init(heap.allocator());
    defer session.deinit();
    const helper =
        \\const std = @import("std.zig");
        \\fn Bytes(comptime S: type) type { return Copy(S, .slice, u8); }
        \\pub fn bytes(x: anytype) Bytes(@TypeOf(x)) {
        \\    const S = @TypeOf(x);
        \\    if (@sizeOf(std.meta.Elem(S)) == 0) return &[0]u8{};
        \\    if (x.len == 0 and std.meta.sentinel(S) == null) return &[0]u8{};
        \\    const M = Copy(S, .many, u8);
        \\    return @as(M, @ptrCast(x))[0..x.len * @sizeOf(std.meta.Elem(S))];
        \\}
        \\fn Copy(comptime S: type, comptime size: std.builtin.Type.Pointer.Size, comptime child: type) type {
        \\    const ptr = @typeInfo(S).pointer;
        \\    var attrs = ptr.attrs;
        \\    if (attrs.@"align" == null) {
        \\        const want = @alignOf(ptr.child);
        \\        if (@alignOf(child) != want) { attrs.@"align" =
    ;
    const end = "; } } return @Pointer(size, attrs, child, null); }";
    const root =
        \\const mem = @import("std").mem;
        \\export fn start() usize {
        \\    var a = [_]u32{0x2a01};
        \\    const x: []u32 = &a;
        \\    const y: []const u32 = x;
        \\    const b = mem.bytes(x);
        \\    const c = mem.bytes(y);
        \\    const z: []u32 = x[1..];
        \\    if (mem.bytes(z).len != 0 or mem.bytes(y[1..]).len != 0) return 1;
        \\    if (b.len != 4 or c.len != 4 or !@typeInfo(@TypeOf(c)).pointer.attrs.@"const") return 2;
        \\    if (@TypeOf(b) != []align(4) u8 and @TypeOf(b) != []align(2) u8) return 3;
        \\    b[1] = 3;
        \\    const again = mem.bytes(c);
        \\    return @typeInfo(@TypeOf(again)).pointer.attrs.@"align".? * 10 + again[1];
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "std:std.zig", .bytes = lang_import ++ "pub const mem = @import(\"mem.zig\"); pub const meta = @import(\"meta.zig\");" },
        .{ .path = "std:mem.zig", .bytes = helper ++ "want" ++ end },
        .{ .path = "std:meta.zig", .bytes =
        \\pub fn Elem(comptime T: type) type {
        \\    switch (@typeInfo(T)) {
        \\        .pointer => |p| switch (p.size) { .many, .slice => return p.child, else => {} },
        \\        else => {},
        \\    }
        \\    @compileError("expected a slice");
        \\}
        \\pub inline fn sentinel(comptime T: type) ?Elem(T) { return @typeInfo(T).pointer.sentinel(); }
        },
        .{ .path = "std:lang.zig", .bytes = lang_source },
    };
    try tests.checkFiles(&session, &files, "start", 43);
    const before, const after = comptime std.mem.cut(u8, helper, "x.len * @sizeOf(std.meta.Elem(S))").?;
    files[2].bytes = before ++ "x.len" ++ after ++ "want" ++ end;
    try tests.checkFiles(&session, &files, "start", 2);
    files[2].bytes = helper ++ "2" ++ end;
    try tests.checkFiles(&session, &files, "start", 23);
    files[2].bytes = helper ++ "8" ++ end;
    try testing.expectError(error.TypeMismatch, session.beginFiles(&files, "start"));
    files[2].bytes = helper ++ "want" ++ end;
    files[0].bytes =
        \\fn escape() []const u8 {
        \\    const a = [_]u32{42};
        \\    const x: []const u32 = &a;
        \\    return @import("std").mem.bytes(x);
        \\}
        \\export fn start() u8 { return escape()[0]; }
    ;
    session.gpa.free(try session.compileFiles(&files, "start"));
}

test "slice reflection keeps the child, sentinel and mutability through specialization and replay" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var session = Session.init(heap.allocator());
    defer session.deinit();
    const source =
        \\fn Child(comptime T: type) type {
        \\    switch (@typeInfo(T)) {
        \\        .pointer => |p| switch (p.size) {
        \\            .many, .slice => return p.child,
        \\            else => {},
        \\        },
        \\        else => {},
        \\    }
        \\    @compileError("expected a slice");
        \\}
        \\inline fn end(comptime T: type) ?Child(T) {
        \\    switch (@typeInfo(T)) {
        \\        .pointer => |p| {
        \\            switch (p.size) {
        \\                .slice => return p.sentinel(),
        \\                else => {},
        \\            }
        \\        },
        \\        else => {},
        \\    }
        \\    @compileError("expected a slice");
        \\}
        \\fn score(xs: anytype) u8 {
        \\    const T = @TypeOf(xs);
        \\    const E = comptime Child(T);
        \\    if (E != i16 or @sizeOf(Child(T)) != 2) return 0;
        \\    const z = comptime end(T);
        \\    if (z == null) return if (T == []const i16) 8 else 4;
        \\    if (z.? != 0 or @TypeOf(z.?) != i16) return 0;
        \\    return if (T == [:0]const i16) 20 else 10;
        \\}
        \\export fn start() u8 {
        \\    var a = [_:0]i16{3};
        \\    const m: [:0]i16 = &a;
        \\    const c: [:0]const i16 = m;
        \\    const b: []i16 = m;
        \\    const d: []const i16 = c;
        \\    return score(m) + score(c) + score(b) + score(d);
        \\}
    ;
    try tests.checkFiles(&session, &reflectionFiles(source), "start", 42);
    const before, const after = comptime std.mem.cut(u8, source, "return p.sentinel()").?;
    const changed = before ++ "return null" ++ after;
    try tests.checkFiles(&session, &reflectionFiles(changed), "start", 20);
    try testing.expectEqual(1, session.committed.?.reused);
    try tests.checkFiles(&session, &reflectionFiles(source), "start", 42);
}

test "a reflected slice child keeps the enum's factory scope across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const P = @import("pool.zig").Pool(.{});
        \\const Index = P.Index;
        \\fn get(raw: []const u32) []const Index { return @ptrCast(raw); }
        \\fn Child(comptime T: type) type { return @typeInfo(T).pointer.child; }
        \\fn first(slice: anytype) Child(@TypeOf(slice)) { return slice[0]; }
        \\export fn start() u8 {
        \\    const a = [_]u32{ 17, 25 };
        \\    const x: []const u32 = &a;
        \\    const i = first(get(x));
        \\    return if (i == .special) 42 else 1;
        \\}
    ;
    const factory =
        \\pub fn Pool(comptime cfg: Config) type {
        \\    return struct { pub const Index = enum(u32) { special = cfg.n, _, }; value: u32 = cfg.n };
        \\}
    ;
    var files = reflectionFiles(root) ++ [_]Session.Source{.{ .path = "pool.zig", .bytes = "pub const Config = struct { n: u32 = 17 };\n" ++ factory }};
    try tests.checkFiles(&s, &files, "start", 42);
    files[3].bytes = "pub const Config = struct { n: u32 = 25 };\n" ++ factory;
    try tests.checkFiles(&s, &files, "start", 1);
}

test "slice reflection checks the active payload and computed optional type" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var session = Session.init(heap.allocator());
    defer session.deinit();
    const prefix =
        \\fn Child(comptime T: type) type { return @typeInfo(T).pointer.child; }
        \\fn end(comptime T: type) ?Child(T) { return @typeInfo(T).pointer.sentinel(); }
        \\export fn start() u8 {
    ;
    try tests.checkFiles(&session, &reflectionFiles(
        \\const Code = enum(u16) { answer = 42, other = 1000 };
        \\fn choose(comptime T: type, b: bool) Child(T) { return if (b) .answer else .other; }
    ++ "\n" ++ prefix ++
        \\    if (end([]const Code) != null) return 1;
        \\    if (choose([]Code, false) != Code.other) return 2;
        \\    return @intCast(@backingInt(choose([]Code, true)));
        \\}
    ), "start", 42);
    try tests.checkFiles(&session, &reflectionFiles(prefix ++
        \\    const Pair = extern struct { x: u8, y: u8 };
        \\    if (end([]Pair) != null) return 4;
        \\    const Bits = packed struct { x: u3, y: u5 };
        \\    if (end([]Bits) != null) return 5;
        \\    const a = [_:0]u64{ 7 };
        \\    const x: [:0]const u64 = &a;
        \\    const z = comptime end(@TypeOf(x));
        \\    if (z != 0 or @TypeOf(z.?) != u64) return 1;
        \\    if (Child(@TypeOf(x)) == i64 or end([]u64) != null) return 2;
        \\    const n = comptime end([:0]i16).?;
        \\    if (n != 0 or @TypeOf(n) != i16) return 3;
        \\    return 42;
        \\}
    ), "start", 42);
    try testing.expectError(error.ComptimeError, session.beginFiles(&reflectionFiles(prefix ++ "const n = comptime end([]u8).?; return n; }"), "start"));
    try testing.expectError(error.TypeMismatch, session.begin(prefix ++ "return if (Child(u16) == u16) 42 else 0; }", "start"));
    try testing.expectError(error.TypeMismatch, session.beginFiles(&reflectionFiles(prefix ++ "const z: ?u8 = end([:0]u16); return z.?; }"), "start"));
}

test "reified integer aliases in signatures observe their defining width" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const ErrInt = @Int(.unsigned, @sizeOf(anyerror) * 8);
        \\const Word = @Int(.signed, @import("width.zig").bits);
        \\fn read() !ErrInt { return 513; }
        \\fn negate(x: Word) Word { return -x; }
        \\export fn start() u32 {
        \\    const n = read() catch return 1;
        \\    if (n != 513 or @sizeOf(ErrInt) != 2 or @bitSizeOf(ErrInt) != 16) return 2;
        \\    if (negate(3) != -3) return 3;
        \\    return @bitSizeOf(Word) + @sizeOf(Word) * 100;
        \\}
    ;
    const widths = [_][:0]const u8{
        "pub const bits = 13;",
        "pub const bits = 14;",
        "pub const bits = 24;",
        "pub const bits = 64;",
        "pub const bits = 32 * 2;",
    };
    // Only read survives a width change, even within one storage size.
    for (widths, [_]u32{ 213, 214, 424, 864, 864 }, [_]usize{ 0, 1, 1, 1, 3 }) |width, expected, reused| {
        try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "width.zig", .bytes = width } }, "start", expected);
        try testing.expectEqual(reused, s.committed.?.reused);
    }
}

test "reified integer aliases preserve zero and wide layouts" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Zero = @Int(.unsigned, 0);
        \\const Wide = @Int(.unsigned, 73);
        \\const Long = @Int(.unsigned, 129);
        \\const Huge = @Int(.signed, 65535);
        \\fn echo(x: Wide) !Wide { return x; }
        \\fn copy(x: Long) Long { return x; }
        \\fn zero() Zero { return 0; }
        \\export fn start() u32 {
        \\    if (zero() != 0 or @sizeOf(Zero) != 0) return 1;
        \\    if (@bitSizeOf(Huge) != 65535 or @sizeOf(Huge) != 8192) return 2;
        \\    const x = echo(0x10000000000000002) catch return 3;
        \\    if (x != 0x10000000000000002 or @sizeOf(Wide) != 16) return 4;
        \\    if (copy(1 << 128) != 1 << 128 or @sizeOf(Long) != 32) return 5;
        \\    return 42;
        \\}
    , "start", 42);
}

test "reified integer aliases reject invalid signatures" {
    var s = Session.init(gpa);
    defer s.deinit();
    const tail = "); fn read() T { return 0; } export fn start() u8 { return read(); }";
    try testing.expectError(error.OutOfRange, s.begin("const T = @Int(.unsigned, -1" ++ tail, "start"));
    try testing.expectError(error.OutOfRange, s.begin("const T = @Int(.unsigned, 65536" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("const T = @Int(.unsigned, true" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("const T = @Int(.wrong, 8" ++ tail, "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin("const T = @Int(.signed, 0" ++ tail, "start"));
}

test "a type argument selected by a switch preserves signedness and width" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const image = try s.compile(
        \\fn identity(comptime T: type) type { return T; }
        \\fn Wide(comptime T: type) type {
        \\    return identity(switch (@typeInfo(T)) {
        \\        .int => |i| @Int(i.signedness, 1 + i.bits),
        \\        .float => T,
        \\        else => @compileError("not numeric"),
        \\    });
        \\}
        \\fn gap(comptime T: type, a: T, b: T) Wide(T) {
        \\    return switch (@typeInfo(T)) {
        \\        .int => |i| switch (i.signedness) {
        \\            .signed => @as(Wide(T), a) - b,
        \\            .unsigned => @as(Wide(T), @max(a, b)) - @min(a, b),
        \\        },
        \\        else => unreachable,
        \\    };
        \\}
        \\fn widen(comptime T: type, a: T) Wide(T) { return a; }
        \\fn sum(comptime T: type, a: T, b: T) Wide(T) { return @as(Wide(T), a) + b; }
        \\fn twice(comptime T: type, x: T) @Int(.unsigned, @bitSizeOf(T) * 2) { return x; }
        \\fn high(x: u2050) Wide(u2049) { return x + 17; }
        \\export fn start() u8 {
        \\    if (gap(i8, -128, 127) != -255) return 1;
        \\    if (gap(u8, 1, 254) != 253) return 2;
        \\    if (Wide(f32) != f32 or Wide(u1025) != u1026) return 3;
        \\    if (widen(i64, -7) != -7) return 4;
        \\    if (gap(u128, 13, 1 << 127) != (1 << 127) - 13) return 5;
        \\    if (sum(u1024, (1 << 1024) - 3, 11) != (1 << 1024) + 8) return 6;
        \\    if (gap(u1025, 9, 1 << 1024) != (1 << 1024) - 9) return 7;
        \\    if (gap(i1025, -(1 << 1024), 11) != -(1 << 1024) - 11) return 8;
        \\    if (high(1 << 2049) != (1 << 2049) + 17) return 9;
        \\    if (twice(u1025, (1 << 1024) + 7) != (1 << 1024) + 7) return 10;
        \\    return 42;
        \\}
    , "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "checked multiword arithmetic traps at the logical sign and carry bits" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn add(x: u130) u130 { return x + 1; }
        \\export fn start() u8 { return @truncate(add((1 << 130) - 1)); }
    , "start", error.Overflow);
    try tests.checkSource(&s,
        \\fn sub(x: i191) i191 { return x - 1; }
        \\export fn start() u8 { return if (sub(-(1 << 190)) == 0) 1 else 2; }
    , "start", error.Overflow);
}

test "computed integer results preserve the extra bit across a call" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var session = Session.init(heap.allocator());
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn round(comptime T: type, x: T) @Int(@typeInfo(T).int.signedness, @typeInfo(T).int.bits + 1) {
        \\    const U = @Int(@typeInfo(T).int.signedness, @typeInfo(T).int.bits + 1);
        \\    return @as(U, 1) << @intCast(@typeInfo(T).int.bits - @clz(x - 1));
        \\}
        \\fn fits(comptime T: type, x: T) bool {
        \\    const info = @typeInfo(T).int;
        \\    const U = @Int(info.signedness, info.bits + 1);
        \\    return round(T, x) & (@as(U, 1) << info.bits) == 0;
        \\}
        \\fn widen(comptime T: type, x: T) @Int(.signed, @bitSizeOf(T) + 8) { return x; }
        \\fn twice(comptime T: type, x: T) @Int(.unsigned, @bitSizeOf(T) * 2) { return x; }
        \\export fn start() u8 {
        \\    if (round(u8, 1) != 1 or round(u8, 129) != 256) return 1;
        \\    if (!fits(u16, 32768) or fits(u16, 32769)) return 2;
        \\    if (round(u32, 0xffffffff) != 0x100000000) return 3;
        \\    if (widen(i8, -128) != -128) return 4;
        \\    if (@bitSizeOf(@TypeOf(twice(u12, 1))) != 24) return 5;
        \\    return 42;
        \\}
    , "start", 42);
}

test "padded shifts discard high bits and check counts against the logical width" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var session = Session.init(heap.allocator());
    defer session.deinit();
    const prefix =
        \\fn shift(x: u9, n: u4) u16 { return x << n; }
        \\export fn start() u16 { return shift(3,
    ;
    try tests.checkSource(&session, prefix ++ "8); }", "start", 256);
    try tests.checkSource(&session, prefix ++ "9); }", "start", error.OutOfBounds);
    try tests.checkSource(&session, "export fn start() u16 { return @as(u9, 3) << 8; }", "start", 256);
    try testing.expectError(error.OutOfRange, session.compile("export fn start() u16 { return @as(u9, 1) << 9; }", "start"));
}

test "generic byte views preserve extern record identity, constness and alignment" {
    var session = Session.init(gpa);
    defer session.deinit();
    const helper =
        \\const R = extern struct { x: u32 };
        \\fn View(comptime T: type, comptime B: type) type {
        \\    const ptr = @typeInfo(B).pointer;
        \\    var attrs = ptr.attrs;
        \\    if (attrs.@"align" == null) {
        \\        const want = @alignOf(ptr.child);
        \\        if (@alignOf(T) != want) attrs.@"align" = want;
        \\    }
        \\    return @Pointer(.one, attrs, T, null);
        \\}
        \\fn view(comptime T: type, b: anytype) View(T, @TypeOf(b)) { return @ptrCast(b); }
    ;
    try tests.checkSource(&session, helper ++
        \\export fn start() u8 {
        \\    const a = [4]u8{ 17, 0, 0, 0 };
        \\    var b align(16) = [4]u8{ 0, 0, 0, 0 };
        \\    const p = view(R, &a);
        \\    const q = view(R, &b);
        \\    if (@TypeOf(p) != *align(1) const R) return 1;
        \\    if (@TypeOf(q) != *align(16) R) return 2;
        \\    q.x = p.x + 25;
        \\    return b[0];
        \\}
    , "start", 42);
    try tests.checkSource(&session, helper ++
        \\fn Family(comptime n: usize) type {
        \\    return struct { const Item = extern struct { prefix: [n]u8, value: u8 }; };
        \\}
        \\export fn start() u8 {
        \\    const a = [4]u8{ 1, 17, 3, 25 };
        \\    const p = view(Family(1).Item, &a);
        \\    const q = view(Family(3).Item, &a);
        \\    return p.value + q.value;
        \\}
    , "start", 42);
    try tests.checkSource(&session, helper ++
        \\export fn start() u8 {
        \\    const a = [4]u8{ 17, 0, 0, 0 };
        \\    var b align(16) = [4]u8{ 0, 0, 0, 0 };
        \\    const p: *align(1) const R = view(R, &a);
        \\    const q: *align(16) R = view(R, &b);
        \\    const weak: *align(1) const R = view(R, &b);
        \\    if (@TypeOf(weak) != *align(1) const R) return 3;
        \\    q.x = p.x + 25;
        \\    return @intCast(weak.x);
        \\}
    , "start", 42);
    session.gpa.free(try session.compile(helper ++
        \\fn leak() *const R {
        \\    var a align(16) = [4]u8{ 17, 0, 0, 0 };
        \\    const p: *align(16) const R = view(R, &a);
        \\    return p;
        \\}
        \\export fn start() u32 { return leak().x; }
    , "start"));
    inline for (.{ "*const R", "*align(1) R" }) |dest| {
        try testing.expectError(error.TypeMismatch, session.begin(helper ++
            \\export fn start() u8 {
            \\    const a = [4]u8{ 17, 0, 0, 0 };
            \\    const p:
        ++ dest ++ " = view(R, &a); return @intCast(p.x); }", "start"));
        try testing.expectError(error.TypeMismatch, session.begin(helper ++ "fn take(r: " ++ dest ++
            \\) u8 { return @intCast(r.x); }
            \\export fn start() u8 {
            \\    const a = [4]u8{ 17, 0, 0, 0 };
            \\    return take(view(R, &a));
            \\}
        , "start"));
    }
}

test "pointer attributes in a type result retain alignment only when the child needs it" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var session = Session.init(heap.allocator());
    defer session.deinit();
    const source =
        \\fn view(comptime source: type, comptime child: type) type {
        \\    const ptr = @typeInfo(source).pointer;
        \\    var attrs = ptr.attrs;
        \\    if (attrs.@"align" == null) {
        \\        const want = @alignOf(ptr.child);
        \\        if (@alignOf(child) != want) {
        \\            attrs.@"align" = want;
        \\        }
        \\    }
        \\    return @Pointer(.slice, attrs, child, null);
        \\}
        \\export fn start() usize {
        \\    const B = view([]const u32, u8);
        \\    const A = @typeInfo(B).pointer.attrs;
        \\    if (!A.@"const") return 1;
        \\    const C = view(B, u16);
        \\    const D = view([]i16, u16);
        \\    if (D != []u16) return 2;
        \\    const a = [_]u32{ 42, 17 };
        \\    const x: []const u32 = &a;
        \\    const b = @as(B, @ptrCast(x));
        \\    if (@TypeOf(b) != B or b.len != 8) return 3;
        \\    const M = @Pointer(.many, A, u8, null);
        \\    const m = @as(M, @ptrCast(x));
        \\    if (@TypeOf(m) != M or m[4] != 17) return 4;
        \\    const part = b[2..];
        \\    const ptr = @typeInfo(@TypeOf(part.ptr)).pointer;
        \\    if (ptr.size != .many or ptr.attrs.@"align".? != 2) return 5;
        \\    return @typeInfo(C).pointer.attrs.@"align".?;
        \\}
    ;
    try tests.checkSource(&session, source, "start", 4);
}

test "reified byte slices preserve offsets, writes and empty lengths" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var session = Session.init(heap.allocator());
    defer session.deinit();
    const source =
        \\noinline fn inspect(x: anytype) usize {
        \\    const p = @typeInfo(@TypeOf(x)).pointer;
        \\    const attrs = p.attrs;
        \\    const B = @Pointer(.slice, attrs, u8, null);
        \\    const bytes = @as(B, @ptrCast(x));
        \\    if (bytes.len == 0) return 0;
        \\    if (!attrs.@"const") { bytes[1] = 1; }
        \\    return bytes.len * 10 + bytes[0];
        \\}
        \\export fn start() usize {
        \\    var a = [_]u16{ 9, 0x0403, 5 };
        \\    const x: []u16 = a[1..];
        \\    const y: []const u16 = x;
        \\    const z: []const u16 = x[2..];
        \\    return inspect(x) + inspect(y) + inspect(z) + a[1];
        \\}
    ;
    try tests.checkSource(&session, source, "start", 345);
    try testing.expectError(error.TypeMismatch, session.compile(
        \\fn bad(x: []const u16) usize { const b = @as([]u8, @ptrCast(x)); return b.len; }
        \\export fn start() usize { const a = [_]u16{ 3 }; return bad(&a); }
    , "start"));
}

test "slice type queries distinguish access and child across replay" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var session = Session.init(heap.allocator());
    defer session.deinit();
    const source =
        \\noinline fn describe(comptime S: type) usize {
        \\    const p = @typeInfo(S).pointer;
        \\    if (p.size != .slice or p.attrs.@"align" != null) return 99;
        \\    const attrs = p.attrs;
        \\    const M = @Pointer(.many, attrs, u8, null);
        \\    if (attrs.@"const" != (M == [*]const u8)) return 98;
        \\    return switch (@typeInfo(S)) {
        \\        .pointer => |info| switch (info.size) {
        \\            .slice, .many => @sizeOf(info.child) + @as(usize, @intFromBool(attrs.@"const")),
        \\            else => 97,
        \\        },
        \\        else => 96,
        \\    };
        \\}
        \\export fn start() usize {
        \\    var a = [_]u16{ 1, 2 };
        \\    const x: []u16 = &a;
    ;
    const tail =
        \\    return describe(@TypeOf(x)) * 10 + describe(@TypeOf(y));
        \\}
    ;
    const first = source ++ "const y: []const u16 = x;" ++ tail;
    try tests.checkSource(&session, first, "start", 23);
    try tests.checkSource(&session, first, "start", 23);
    try testing.expectEqual(3, session.committed.?.reused);
    try tests.checkSource(&session, source ++ "const b = [_]u32{9}; const y: []const u32 = &b;" ++ tail, "start", 25);
    try testing.expectEqual(1, session.committed.?.reused);
}

test "reified integers keep signedness and identity as vector lanes" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() u8 {
        \\    const S = @Int(.signed, 1);
        \\    if (S != i1 or S == u1) return 1;
        \\    if (@Vector(3, S) != @Vector(3, i1)) return 2;
        \\    if (@Vector(3, S) == @Vector(3, u1)) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "vector info and tagged union switches bind separate payloads" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn probe(n: i32) i32 {
        \\    const U = union(enum) { none, count: i32 };
        \\    const V = @Vector(5, u16);
        \\    if (@typeInfo(U) != .@"union") return 1;
        \\    const x = U{ .count = n };
        \\    const scale: i32 = switch (@typeInfo(V)) { .vector => |v| v.len * @sizeOf(v.child), else => 0 };
        \\    return switch (x) { .none => 2, .count => |c| c * scale };
        \\}
        \\export fn start() i32 { return probe(7); }
    , "start", 70);
}

test "@This() binds the declaring record and union even with identical layouts" {
    var session = Session.init(gpa);
    defer session.deinit();
    const source =
        \\export fn start() u64 {
        \\    const R = struct {
        \\        x: u32,
        \\        fn make(n: u32) @This() { return .{ .x = n }; }
        \\    };
        \\    const U = union(enum) {
        \\        a: u32, b: u64,
        \\        fn read(u: @This()) u64 { switch (u) { .a, .b => |x| return x } }
        \\    };
        \\    const r = R.make(17);
        \\
    ;
    try tests.checkSource(&session, source ++ "return U.read(.{ .a = r.x }) + U.read(U{ .b = 28 }); }", "start", 45);
    try testing.expectError(error.TypeMismatch, session.compile(source ++ "const V = union(enum) { a: u32, b: u64 }; return U.read(V{ .a = r.x }); }", "start"));
}

test "@This() preserves the active payload and widens before evaluating a shared prong" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const U = union(enum) {
        \\    a: u8, b: u16, empty,
        \\    fn read(u: @This(), n: u16) u16 {
        \\        return switch (u) { .a, .b => |x| (x + 1) - n, .empty => n };
        \\    }
        \\};
        \\export fn start() u16 { return U.read(.{ .a = 255 }, 230) + U.read(.empty, 7); }
    , "start", 33);
}

test "union captures keep their field after early and default traps leave the join" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() u16 {
        \\    const U = union(enum) { first, small: u8, large: u16, last };
        \\    var u: U = undefined;
        \\    u = .{ .small = 17 };
        \\    const a = switch (u) { .first, .last => unreachable, .small, .large => |x| x };
        \\    u = .{ .large = 513 };
        \\    const b = switch (u) { .first, .last => unreachable, .small, .large => |x| x };
        \\    return a + b;
        \\}
    , "start", 530);
}

test "local enum and packed struct signatures use the enclosing declaration" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() u8 {
        \\    const E = enum(u8) { a, b, fn id(e: @This()) @This() { return e; } };
        \\    const P = packed struct { x: u8, fn read(p: @This()) u8 { return p.x; } };
        \\    if (E.id(.b) != .b) return 1;
        \\    return P.read(.{ .x = 43 });
        \\}
    , "start", 43);
}

test "@Union retains the explicit tag and its sparse values across edits" {
    var session = Session.init(gpa);
    defer session.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const E = @Enum(u8, .exhaustive, &.{"a", "b"}, &.{7, 42});
    ;
    const suffix =
        \\    const info = @typeInfo(U).@"union";
        \\    if (info.tag_type.? != E) return 1;
        \\    if (@sizeOf(U) != 8 or @alignOf(U) != 4) return 2;
        \\    const tagged = U{ .b = 10 };
        \\    return @backingInt(@as(E, tagged));
        \\}
    ;
    const valid = prefix ++ "const U = @Union(.auto, E, &.{\"a\", \"b\"}, &.{u16, u32}, &.{.{}, .{}});" ++ suffix;
    try tests.checkSource(&session, valid, "start", 42);
    try tests.checkSource(&session, prefix ++ "const U = @Union(.auto, E, &.{\"a\", \"b\"}, &@splat(u32), &@splat(.{}));" ++ suffix, "start", 42);
    inline for (.{
        .{ ".auto, E, &.{\"b\", \"a\"}, &.{u16, u32}, &.{.{}, .{}}", error.TypeMismatch },
        .{ ".auto, E, &.{\"a\", \"a\"}, &.{u16, u32}, &.{.{}, .{}}", error.DuplicateName },
        .{ ".auto, E, &.{\"a\", \"b\"}, &.{u16}, &.{.{}, .{}}", error.ArrayLengthMismatch },
        .{ ".auto, E, &.{\"a\", \"b\"}, &.{u16, false}, &.{.{}, .{}}", error.UnsupportedUnionType },
        .{ ".auto, E, &.{\"a\", \"b\"}, &.{u16, u32}, &.{.{}}", error.ArrayLengthMismatch },
        .{ ".auto, E, &.{\"a\", \"b\"}, &.{u16, u32}, &.{.{}, undefined}", error.TypeMismatch },
        .{ ".auto, E, &.{\"a\", \"b\"}, &.{u16, u32}, &@splat(undefined)", error.TypeMismatch },
        .{ ".auto, E, &.{\"a\", \"b\"}, &.{u16, u32}, &[2]u8{0, 0}", error.TypeMismatch },
        .{ ".@\"extern\", E, &.{\"a\", \"b\"}, &.{u16, u32}, &.{.{}, .{}}", error.UnsupportedUnionTag },
    }) |case| {
        try testing.expectError(case[1], session.compile(prefix ++ "const U = @Union(" ++ case[0] ++ ");" ++ suffix, "start"));
    }
    try tests.checkSource(&session, valid, "start", 42);
}

test "@Union uses extern storage and packed overlays" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() u8 {
        \\    const U = @Union(.@"extern", null, &.{"int", "float"}, &.{i32, f32}, &.{.{}, .{}});
        \\    var u = U{ .int = 1 };
        \\    u.float = 2.0;
        \\    u.int = 3;
        \\    if (u.int != 3 or @sizeOf(U) != 4) return 1;
        \\    const P = @Union(.@"packed", null, &.{"signed", "unsigned"}, &.{i8, u8}, &.{.{}, .{}});
        \\    var p: P = .{ .signed = -2 };
        \\    _ = &p;
        \\    return p.unsigned;
        \\}
    , "start", 254);
}

test "@Union accepts anonymous struct arguments and distinguishes empty tags from u0" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn make(comptime T: type) type {
        \\            return @Union(.auto, null, &.{"field"}, &.{T}, &.{.{}});
        \\        }
        \\    };
        \\    const X = S.make(struct {});
        \\    if (@sizeOf(X) != 0) return 4;
        \\    const E = @Enum(noreturn, .exhaustive, &.{}, &.{});
        \\    const U = @Union(.auto, E, &.{}, &.{}, &.{});
        \\    const info = @typeInfo(U).@"union";
        \\    if (info.field_names.len != 0 or info.tag_type.? != E) return 1;
        \\    if (@typeInfo(info.tag_type.?).@"enum".tag_type != noreturn) return 2;
        \\    const One = enum { only };
        \\    const V = @Union(.auto, One, &.{"only"}, &.{u32}, &.{.{}});
        \\    const v = @typeInfo(V).@"union";
        \\    if (@typeInfo(v.tag_type.?).@"enum".tag_type != u0) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "enum literal peers with a tagged union in either arm" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() u8 {
        \\    const U = union(enum) {
        \\        number: u8, empty,
        \\        fn read(c: bool, n: u8) u8 {
        \\            const x = if (c) .empty else @This(){ .number = n };
        \\            return if (x == .empty) 5 else x.number;
        \\        }
        \\    };
        \\    return U.read(true, 9) + U.read(false, 37);
        \\}
    , "start", 42);
    try tests.checkSource(&session,
        \\fn read(c: bool) u8 {
        \\    const U = union(enum) { a, b: u0, n: u8 };
        \\    var x: U = .a;
        \\    _ = &x;
        \\    const y = if (c) x else .b;
        \\    return switch (y) { .a => 4, else => 2 };
        \\}
        \\export fn start() u8 { return read(true) * 10 + read(false); }
    , "start", 42);
}

test "enum literal peer must initialize the selected union payload" {
    var session = Session.init(gpa);
    defer session.deinit();
    try testing.expectError(error.TypeMismatch, session.compile(
        \\fn read(c: bool) bool {
        \\    const U = union(enum) { empty, n: u8 };
        \\    const x = if (c) U{ .n = 1 } else .n;
        \\    return x == .empty;
        \\}
        \\export fn start() u8 { return @intFromBool(read(true)); }
    , "start"));
}

test "local tagged union layout includes error union payloads" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Io = struct { pub const Cancelable = error{Canceled}; };
        \\export fn start() u8 {
        \\    const U = union(enum) { foo: bool, bar: Io.Cancelable!void, baz: error{Ignored}!u8 };
        \\    const V = union(enum) { sleeper: Io.Cancelable!void };
        \\    return @sizeOf([4]U) + @sizeOf(V) + @alignOf(U);
        \\}
    , "start", 28);
}

test "local tagged union argument reaches a nested factory field" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn Queue(T: type) type { return struct { n: u8, pub const Item = T; }; }
        \\fn Select(U: type) type {
        \\    return struct {
        \\        queue: Queue(U),
        \\        pub fn init(buffer: []U) @This() {
        \\            return .{ .queue = .{ .n = if (buffer.len == 0) 42 else 1 } };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const U = union(enum) { foo: bool, baz: error{Ignored}!u8 };
        \\    var buffer: [4]U = undefined;
        \\    const empty: Select(U) = .init(&.{});
        \\    const full: Select(U) = .init(&buffer);
        \\    return empty.queue.n - full.queue.n;
        \\}
    , "start", 41);
}

test "a reflected union pointer keeps its alignment and payload layout through anytype" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(T: type) error{Missing}!*align(@alignOf(T)) T {
        \\    return @ptrFromInt(256);
        \\}
        \\fn inspect(p: anytype) usize {
        \\    return @sizeOf(@TypeOf(p.*)) + @intFromPtr(p);
        \\}
        \\fn check(T: type) u16 {
        \\    const opt = @typeInfo(T).pointer.child;
        \\    const U = @typeInfo(@typeInfo(opt).optional.child).pointer.child;
        \\    const p = make(U) catch return 1;
        \\    return @intCast(inspect(p));
        \\}
        \\export fn start() u16 { return check(*const ?*const union { x: u32, y: u8 }); }
    , "start", 264);
}

test "a queued union slice supplies its address to local and global entries" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Buffer = union(enum) { bytes: []u8, empty };
        \\const Entry = struct { addr: usize, len: usize };
        \\const Queue = struct {
        \\    entries: []Entry,
        \\    fn next(q: *Queue, i: usize) !*Entry {
        \\        if (i >= q.entries.len) return error.Full;
        \\        return
    ;
    const tail =
        \\;
        \\    }
        \\    fn read(q: *Queue, b: Buffer) !*Entry {
        \\        const e = try q.next(1);
        \\        switch (b) { .bytes => |bytes| prepare(e, bytes), .empty => return error.Empty }
        \\        return e;
        \\    }
        \\};
        \\var saved: Entry = undefined;
        \\export fn start() u8 {
        \\    var entries: [2]Entry = undefined;
        \\    var queue = Queue{ .entries = &entries };
        \\    var bytes = [_]u8{ 1, 40, 3 };
        \\    const e = queue.read(.{ .bytes = bytes[1..] }) catch return 1;
        \\    if (e.addr != @intFromPtr(&bytes[1])) return 2;
        \\    return bytes[1] + @as(u8, @intCast(e.len));
        \\}
        \\fn prepare(e: *Entry, bytes: []u8) void {
        \\    e.* = .{ .addr = @intFromPtr(bytes.ptr), .len = bytes.len };
    ;
    const local = source ++ " &q.entries[i]" ++ tail;
    try tests.checkSource(&s, local ++ "}", "start", 42);
    try tests.checkSource(&s, source ++ " &saved" ++ tail ++ "}", "start", 42);
    try tests.checkSource(&s, local ++ "saved = e.*; }", "start", 42);
    try tests.checkSource(&s, local ++ "}", "start", 42);
}

test "a factory initializes an optional field from a second factory" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn Future(T: type) type { return struct { id: usize, result: T }; }
        \\fn Loop(T: type) type {
        \\    return struct { event: T, thread: ?Future(void) = null };
        \\}
        \\export fn start() usize {
        \\    const loop: Loop(u8) = .{ .event = 18 };
        \\    return @sizeOf(@TypeOf(loop)) + loop.event;
        \\}
    , "start", 42);
}

test "a queue captures both the union element and its buffer length" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Event = union(enum) { key: u32, ready };
        \\fn Queue(comptime T: type, comptime n: usize) type {
        \\    return struct { buf: [n]T = undefined, closed: ?anyerror = null };
        \\}
        \\export fn start() usize {
        \\    const q: Queue(Event, 3) = .{};
        \\    return if (q.closed == null) @sizeOf(@TypeOf(q)) else 0;
        \\}
    , "start", 28);
}

test "a queue method returns the byte count of its captured union slice" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn count(bytes: []u8) usize { return bytes.len; }
        \\fn Queue(Elem: type) type {
        \\    return struct {
        \\        fn size(buffer: []Elem) usize { return count(@ptrCast(buffer)); }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const U = union(enum) { other: u32, ready: void };
        \\    var buffer: [3]U = undefined;
        \\    return @intCast(Queue(U).size(&buffer));
        \\}
    , "start", 24);
}

test "a captured local union with error payloads returns through an optional method" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Io = struct { pub const Cancelable = error{Canceled}; };
        \\fn Select(U: type) type {
        \\    return struct {
        \\        closed: bool,
        \\        fn cancel(s: *@This()) ?U {
        \\            if (s.closed) return null;
        \\            return .{ .foo = true };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const U = union(enum) { foo: bool, bar: Io.Cancelable!void, baz: error{Ignored}!u8 };
        \\    var s: Select(U) = .{ .closed = false };
        \\    defer _ = s.cancel();
        \\    const item = s.cancel() orelse return 1;
        \\    s.closed = true;
        \\    if (s.cancel() != null) return 2;
        \\    return if (item.foo) 42 else 0;
        \\}
    , "start", 42);
}

test "a fallible queue read preserves a single variant without a tag byte" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Closed = error{Closed};
        \\const Cancelable = error{Canceled};
        \\fn Queue(Elem: type) type {
        \\    return struct {
        \\        fn getOne(closed: bool) (Closed || Cancelable)!Elem {
        \\            var buf: [1]Elem = undefined;
        \\            if (closed) return error.Closed;
        \\            buf[0] = .{ .sleeper = {} };
        \\            return buf[0];
        \\        }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const U = union(enum) { sleeper: error{Canceled}!void };
        \\    const item = Queue(U).getOne(false) catch return 1;
        \\    if (item != .sleeper) return 9;
        \\    _ = Queue(U).getOne(true) catch |err| switch (err) {
        \\        error.Closed => return @sizeOf(@TypeOf(item)),
        \\        error.Canceled => return 3,
        \\    };
        \\    return 4;
        \\}
    , "start", 2);
}

test "a queue method returns a captured local tagged union or a named error" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const ClosedError = error{Closed};
        \\fn Queue(Elem: type) type {
        \\    return struct {
        \\        closed: bool,
        \\        fn get(q: *@This()) ClosedError!Elem {
        \\            if (q.closed) return error.Closed;
        \\            return .ready;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const U = union(enum) { other: void, ready: void };
        \\    var q: Queue(U) = .{ .closed = false };
        \\    const item = q.get() catch return 0;
        \\    if (item != .ready) return 1;
        \\    q.closed = true;
        \\    _ = q.get() catch |err| switch (err) { error.Closed => return 42 };
        \\    return 2;
        \\}
    , "start", 42);
}

test "local tagged union switch selects the active scalar payload" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() i32 {
        \\    const X = union(enum) { a, b: i32 };
        \\    var x: X = X{ .b = 10 };
        \\    _ = &x;
        \\    const y: i32 = switch (x) { .a => unreachable, .b => |b| b + 1 };
        \\    return y;
        \\}
    , "start", 11);
    try tests.checkSource(&session,
        \\fn read(n: i32) i32 {
        \\    const X = union(enum) { b: i32, a };
        \\    var x = X{ .b = n };
        \\    _ = &x;
        \\    switch (x) { .a => unreachable, .b => |b| return 50 + b }
        \\}
        \\export fn start() i32 { return read(-8); }
    , "start", 42);
    try tests.checkSource(&session,
        \\export fn start() i32 {
        \\    const X = union(enum) { a, b: i32 };
        \\    const x = X{ .a = {} };
        \\    return switch (x) { .b => |b| b, .a => 17 };
        \\}
    , "start", 17);
    try tests.checkSource(&session,
        \\export fn start() i32 {
        \\    const X = union(enum) { a, b: i32 };
        \\    var x: X = .{ .b = -2 };
        \\    _ = &x;
        \\    const first: i32 = switch (x) { .b => |v| 3 - v, else => 0 };
        \\    return first - switch (x) { .a => 0, .b => |v| v };
        \\}
    , "start", 7);
}

test "local union captures a computed type and borrows only the selected payload" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn add(p: *c_int) void { p.* += 5; }
        \\fn read(n: i32) i32 {
        \\    const Tag = enum(i8) { a = 27, b = -3, c = 11 };
        \\    const T = @Int(.signed, 32);
        \\    const U = union(Tag) { a: c_int, b: T, c: T };
        \\    var u = U{ .b = n };
        \\    const old = u;
        \\    const ptr = switch (u) { .c => unreachable, .a, .b => |*p| p };
        \\    add(ptr);
        \\    switch (u) {
        \\        .b => |*p| { p.* += 1; },
        \\        else => return 1,
        \\    }
        \\    if (@backingInt(u) != -3 or old.b != n or ptr.* != n + 6) return 2;
        \\    return switch (u) { .a, .b => |v| v, .c => unreachable };
        \\}
        \\export fn start() i32 { return read(36); }
    , "start", 42);
}

test "an explicit union address preserves the local's constness at a call" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head = "const U = union(enum) { n: u8, empty }; fn get(p: *";
    const body = "U) u8 { return p.n; } export fn start() u8 { ";
    const tail = " u = U{ .n = 42 }; return get(&u); }";
    try tests.checkSource(&session, head ++ "const " ++ body ++ "const" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, session.begin(head ++ body ++ "const" ++ tail, "start"));
    try tests.checkSource(&session, head ++ body ++ "var" ++ tail, "start", 42);
}

test "union pointer capture preserves constness and rejects widening" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head = "export fn start() u8 { const U = union(enum) { a: u8, b: u16 }; ";
    const read = head ++ "const u: U = .{ .a = 42 }; switch (u) { .a => |*p| ";
    try tests.checkSource(&session, read ++ "return p.*, .b => unreachable } }", "start", 42);
    try testing.expectError(error.TypeMismatch, session.compile(read ++ "{ p.* = 1; }, .b => unreachable } return u.a; }", "start"));
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "var u: U = .{ .a = 42 }; switch (u) { .a, .b => |*p| return p.* } }", "start"));
    session.gpa.free(try session.compile(
        \\fn leak() *u8 {
        \\    const U = union(enum) { a: u8, b };
        \\    var u: U = .{ .a = 42 };
        \\    switch (u) { .a => |*p| return p, .b => unreachable }
        \\}
        \\export fn start() u8 { return leak().*; }
    , "start"));
}

test "a union field distinguishes a void variant from a namespace constant across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Mode = union(enum) {
        \\    off, level: u8,
        \\    pub const normal: Mode = .{ .level =
    ;
    const body =
        \\    };
        \\    pub const wrong: u8 = 5;
        \\};
        \\const Lamp = struct { mode: Mode };
        \\fn read(lamp: *const Lamp) u8 {
        \\    return switch (lamp.mode) { .off => 1, .level => |n| n };
        \\}
        \\export fn start() u8 {
        \\    const a = Lamp{ .mode = .off };
        \\    const b = Lamp{ .mode =
    ;
    const tail = " }; return read(&a) + read(&b); }";
    try tests.checkSource(&s, head ++ "41" ++ body ++ ".normal" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "16" ++ body ++ ".normal" ++ tail, "start", 17);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "16" ++ body ++ ".wrong" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "16" ++ body ++ ".level" ++ tail, "start"));
}

test "tagged union construction leaves namespace members cold until lookup" {
    var session = Session.init(gpa);
    defer session.deinit();
    const start = "export fn start() u8 { ";
    const decl = "const U = union(enum) { a: u8, pub const n = 3; }; ";
    const init = "const v = U{ .a = 7 }; _ = v; ";
    try tests.checkSource(&session, start ++ decl ++ init ++ "return 7; }", "start", 7);
    const head = "const U = union(enum) { a: u8, const cold = @compileError(\"cold\"); pub const n = ";
    const local = start ++ head ++ "3; }; " ++ init;
    try tests.checkSource(&session, local ++ "return U.n; }", "start", 3);
    try testing.expectError(error.MissingMember, session.compile(local ++ "return U.missing; }", "start"));
    try testing.expectError(error.ComptimeError, session.compile(local ++ "return U.cold; }", "start"));
    try testing.expectError(error.OutOfRange, session.compile(start ++ decl ++ "const v = U{ .a = 256 }; _ = v; return 7; }", "start"));
}

test "a const pointer argument borrows a tagged union returned through try" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const Item = union(enum) {
        \\    n: u8, empty,
        \\    fn eql(a: *const Item, b: *const Item) bool { return a.n == b.n; }
        \\};
        \\const Other = union(enum) { n: u8, empty };
        \\fn make(n: u8) error{Bad}!
    ;
    const tail =
        \\ { return .{ .n = n }; }
        \\fn check(n: u8, m: u8) !bool {
        \\    const first = try make(n);
        \\    const second = try make(m);
        \\    const item = Item{ .n = 42 };
        \\    return item.eql(&first) or item.eql(&second);
        \\}
        \\export fn start() u8 {
        \\    if (!(check(42, 41) catch return 1)) return 2;
        \\    if (!(check(41, 42) catch return 3)) return 4;
        \\    if (check(41, 43) catch return 5) return 6;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&session, head ++ "Item" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, session.begin(head ++ "Other" ++ tail, "start"));
}

test "union receivers snapshot values before later arguments and borrow pointers in place" {
    var session = Session.init(gpa);
    defer session.deinit();
    const mode =
        \\const Mode = union(enum) {
        \\    off, on: u8,
        \\    fn score(m: Mode, n: u8) u8 { return m.on + n; }
        \\    fn read(m: *const Mode) u8 { return m.on; }
        \\    fn set(m: *Mode) u8 { m.on = 7; return m.on; }
        \\    fn aligned(m: *align(8) const Mode) u8 { return m.on; }
        \\};
    ;
    try tests.checkSource(&session, mode ++
        \\export fn start() u8 {
        \\    var m: Mode = undefined;
        \\    m = Mode{ .on = 35 };
        \\    const n = m.score(m.set());
        \\    if (m.read() != 7) return 1;
        \\    return n;
        \\}
    , "start", 42);
    const head = mode ++ "export fn start() u8 { const m = Mode{ .on = 35 }; return m.";
    try tests.checkSource(&session, head ++ "read(); }", "start", 35);
    try testing.expectError(error.TypeMismatch, session.begin(head ++ "set(); }", "start"));
    try testing.expectError(error.TypeMismatch, session.begin(head ++ "aligned(); }", "start"));
}

test "a method on a tagged record payload updates its owner, not a snapshot" {
    const head =
        \\const Counter = struct {
        \\    n: u8,
        \\    fn add(c: *Counter, n: u8) void { c.n += n; }
        \\};
        \\const Value = union(enum) { counter: Counter, empty };
        \\const Holder = struct { prefix: u64, value: Value };
        \\export fn start() u8 {
    ;
    const tail =
        \\ h = Holder{ .prefix = 5, .value = .{ .counter = .{ .n = 35 } } };
        \\    const old = h.value.counter;
        \\    h.value.counter.add(7);
        \\    if (h.prefix != 5 or old.n != 35) return 1;
        \\    return h.value.counter.n;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "var" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const" ++ tail, "start"));
}

test "an imported forwarded union factory keeps its namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Box = @import("box.zig").Box;
        \\export fn start() u8 {
        \\    const B = Box;
        \\    return if (B.active) 42 else 1;
        \\}
        },
        .{ .path = "box.zig", .bytes =
        \\const Value = union(enum) { item: u8, empty };
        \\pub const Box = Wrap(Value);
        \\fn Wrap(comptime T: type) type { return Storage(T, true); }
        \\fn Storage(comptime T: type, comptime enabled: bool) type {
        \\    return struct {
        \\        pub const Element = T;
        \\        pub const active = enabled;
        \\    };
        \\}
        },
    }, "start", 42);
}

test "a checked union factory keeps its scalar argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { item: u8, empty };
        \\fn Box(comptime T: type) type { return Storage(T, true); }
        \\fn Storage(comptime T: type, comptime enabled: bool) type {
        \\    return struct {
        \\        pub const Element = T;
        \\        pub const active = enabled;
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (Storage(Value, false).active) return 1;
        \\    return if (Box(Value).active) 42 else 2;
        \\}
    , "start", 42);
}

test "a union factory initializer follows an imported wrapper" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Map = @import("lib.zig").Map;
        \\export fn start() u8 {
        \\    var x: Map = .empty;
        \\    x.n += 1;
        \\    return x.n;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\const Value = union(enum) { table: Map, empty };
        \\pub const Map = Box(Value);
        \\fn Box(comptime T: type) type { return Table(T, true); }
        \\fn Table(comptime T: type, comptime enabled: bool) type {
        \\    return struct {
        \\        pub const Element = T;
        \\        pub const active = enabled;
        \\        n: u8,
        \\        pub const empty: @This() = .{ .n = 41 };
        \\    };
        \\}
        },
    }, "start", 42);
}

test "a union factory stores through a method result without a local binding" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { empty, value: u8 };
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        fn slot(self: *@This()) *T { return &self.items[0]; }
        \\        fn set(self: *@This(), item: T) void { self.slot().* = item; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var data = [_]Item{.empty};
        \\    var list = List(Item){ .items = &data };
        \\    list.set(.{ .value = 42 });
        \\    return data[0].value;
        \\}
    , "start", 42);
}

test "a union factory iterator indexes its captured many pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { number: u8, empty };
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        items: []const T,
        \\        const Iter = struct { values: [*]const T };
        \\        fn iterator(self: @This()) Iter { return .{ .values = self.items.ptr }; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const items = [_]Value{ .empty, .{ .number = 42 } };
        \\    const table = Table(Value){ .items = &items };
        \\    return table.iterator().values[1].number;
        \\}
    , "start", 42);
}

test "a union factory payload read snapshots the active record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return Storage(T, u8); }
        \\fn Storage(comptime T: type, comptime N: type) type {
        \\    return struct {
        \\        n: N,
        \\        pub const Element = T;
        \\        fn read(self: @This()) N { return self.n; }
        \\    };
        \\}
        \\const Byte = Box(Value);
        \\const Value = union(enum) { item: Byte, empty };
        \\export fn start() u8 {
        \\    var v = Value{ .item = .{ .n = 42 } };
        \\    const x = v.item;
        \\    v = .empty;
        \\    return x.read();
        \\}
    , "start", 42);
}

test "a union element lends its factory payload to a method" {
    var s = Session.init(gpa);
    defer s.deinit();
    const types =
        \\fn Box(comptime T: type) type { return Storage(T, u8); }
        \\fn Storage(comptime T: type, comptime N: type) type {
        \\    return struct {
        \\        n: N,
        \\        pub const Element = T;
        \\        fn add(self: *@This(), inc: N) void { self.n += inc; }
        \\        fn read(self: *const @This()) N { return self.n; }
        \\    };
        \\}
        \\const Byte = Box(Value);
        \\const Value = union(enum) { item: Byte, empty };
    ;
    try tests.checkSource(&s, types ++
        \\export fn start() u8 {
        \\    var v = Value{ .item = .{ .n = 22 } };
        \\    v.item.add(20);
        \\    return v.item.read();
        \\}
    , "start", 42);
    const source = types ++
        \\export fn start() u8 {
        \\    const v = Value{ .item = .{ .n = 42 } };
        \\    return read(&v);
        \\}
    ;
    try tests.checkSource(&s, source ++ "fn read(v: *const Value) u8 { return v.item.read(); }", "start", 42);
    try tests.checkSource(&s, source ++
        \\fn read(v: *const Value) u8 {
        \\    switch (v.*) {
        \\        .empty => return 0,
        \\        .item => |item| return item.read(),
        \\    }
        \\}
    , "start", 42);
}

test "a tagged field borrows its offset for a const method receiver" {
    const prefix = "const Address = union(enum) { one: u8, two: u16, fn read(a: *";
    const suffix =
        \\Address) u16 {
        \\    return switch (a.*) { .one => |x| x, .two => |x| x };
        \\} };
        \\const Message = struct { header: u64, from: Address };
        \\fn read(m: *const Message) u16 { return m.from.read(); }
        \\export fn start() u16 {
        \\    const m = Message{ .header = 0, .from = .{ .two = 513 } };
        \\    return read(&m);
        \\}
    ;
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session, prefix ++ "const " ++ suffix, "start", 513);
    try testing.expectError(error.TypeMismatch, session.begin(prefix ++ suffix, "start"));
}

test "a union value resolves its method in the declaring file" {
    var session = Session.init(gpa);
    defer session.deinit();
    inline for (.{ "Mode", "@This()" }) |receiver| try tests.checkFiles(&session, &.{
        .{ .path = "root.zig", .bytes =
        \\const Mode = @import("mode.zig").Mode;
        \\fn run(m: Mode) u8 { return m.score(7); }
        \\export fn start() u8 { return run(.{ .on = 35 }); }
        },
        .{ .path = "mode.zig", .bytes =
        \\pub const Mode = union(enum) {
        \\    off, on: u8,
        \\    pub fn score(m:
        ++ " " ++ receiver ++
            \\, n: u8) u8 {
            \\        return switch (m) { .off => n, .on => |x| x + n };
            \\    }
            \\};
        },
    }, "start", 42);
}

test "union layout, construction and methods follow namespace edits" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head = "const U = union(enum) { a: u16, b, const cold = @compileError(\"cold\"); pub const n = ";
    const tail =
        \\; pub fn get() u8 { return n; } };
        \\export fn start() u8 { return read(); }
        \\fn read() u8 {
        \\    const v = U{ .a = 7 };
        \\    _ = v;
        \\    return U.get() + U.n + @sizeOf(U) + @alignOf(U);
        \\}
    ;
    try tests.checkSource(&session, head ++ "4" ++ tail, "start", 14);
    try tests.checkSource(&session, head ++ "9" ++ tail, "start", 24);
    try testing.expectEqual(1, session.committed.?.reused);
    try testing.expectError(error.ComptimeError, session.compile(head ++ "cold" ++ tail, "start"));
    try tests.checkSource(&session, head ++ "9" ++ tail, "start", 24);
    try testing.expectEqual(3, session.committed.?.reused);
}

test "local union method captures survive replay after ZIR relocation" {
    var session = Session.init(gpa);
    defer session.deinit();
    const source =
        \\export fn start() u8 {
        \\    const x = 5;
        \\    const U = union(enum) { a: u8, fn get() u8 { return x; } };
        \\    const v = U{ .a = 7 };
        \\    _ = v;
        \\    return U.get();
        \\}
    ;
    try tests.checkSource(&session, source, "start", 5);
    try tests.checkSource(&session, "const pad = 42;" ++ source, "start", 5);
    try testing.expectEqual(2, session.committed.?.reused);
}

test "a pointer payload follows a word-sized union tag" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Entry = struct { n: u8 };
        \\var entry: Entry = .{ .n = 97 };
        \\const Choice = union(enum(u64)) { small: *Entry, large: u64 };
        \\export fn start() u8 {
        \\    var v: Choice = undefined;
        \\    v = .{ .small = &entry };
        \\    const p = v.small;
        \\    p.n += 2;
        \\    return entry.n;
        \\}
    , "start", 99);
}

test "ordinary union optional pointers preserve null and nominal identity across calls" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const Node = struct { n: usize };
        \\const Other = struct { n: usize };
        \\const Root = struct {
        \\    const Outer = struct { const U = union { node: ?*Node, id: usize }; };
        \\    fn read(u: Outer.U) usize { return @intFromPtr(u.node); }
        \\};
        \\var node: Node = undefined;
        \\fn addr(p: ?*Node) usize { return Root.read(.{ .node = p }); }
        \\export fn start() usize {
    ;
    try tests.checkSource(&session, head ++
        \\    if (addr(&node) != @intFromPtr(&node)) return 1;
        \\    return addr(null);
        \\}
    , "start", 0);
    try testing.expectError(error.TypeMismatch, session.begin(head ++ "var o: Other = undefined; return Root.read(.{ .node = &o }); }", "start"));
    try testing.expectError(error.UnsupportedUnionType, session.begin(head ++ "var n: Node = undefined; return Root.read(.{ .node = &n }); }", "start"));
}

test "union literals borrow the declared record pointer across calls and edits" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const Entry = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\var entry: Entry = .{ .n = 97 };
        \\var other: Other = .{ .n = 11 };
        \\const Root = struct {
        \\    const Nested = struct { const Choice = union { small:
    ;
    const body =
        \\ Entry, large: u64 }; };
        \\    fn bump(value: Nested.Choice) void {
        \\        const p = value.small;
        \\        p.n += 2;
        \\    }
        \\};
        \\export fn start() u8 {
    ;
    const use = "Root.bump(.{ .small = &entry }); return entry.n; }";
    const valid = head ++ "*" ++ body;
    try tests.checkSource(&session, valid ++ use, "start", 99);
    try testing.expectError(error.TypeMismatch, session.begin(head ++ "*const" ++ body ++ use, "start"));
    try testing.expectError(error.TypeMismatch, session.begin(valid ++ "Root.bump(.{ .small = &other }); return other.n; }", "start"));
    try tests.checkSource(&session, valid ++ "var e: Entry = .{ .n = 23 }; Root.bump(.{ .small = &e }); return e.n; }", "start", 25);
    try tests.checkSource(&session, valid ++ use, "start", 99);
}

test "a qualified union parameter resolves in the method's enclosing record" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const Other = union { small: u8, large: u64 };
        \\const Root = struct {
        \\    const Nested = struct {
        \\        const Choice = union { small: u8, large: u64 };
        \\    };
        \\    fn read(value: Nested.Choice) u8 { return value.small; }
        \\};
        \\export fn start() u8 { return Root.read(
    ;
    const tail = "{ .small = 97 }); }";
    try tests.checkSource(&session, head ++ "." ++ tail, "start", 97);
    try testing.expectError(error.TypeMismatch, session.begin(head ++ "Other" ++ tail, "start"));
    try tests.checkSource(&session, head ++ "." ++ tail, "start", 97);
}

test "an ordinary union default selects its void member and checks overridden defaults" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head = "const Msg = struct { extra: union { offset: usize, none: void } = .{ .";
    const tail =
        \\ = {} } };
        \\fn read(m: Msg) usize { return m.extra.offset; }
        \\export fn start() usize { return read(.{ .extra = .{ .offset = 47 } }); }
    ;
    try tests.checkSource(&session, head ++ "none" ++ tail, "start", 47);
    try testing.expectError(error.TypeMismatch, session.begin(head ++ "offset" ++ tail, "start"));
    try tests.checkSource(&session, head ++
        \\none = {} } };
        \\fn read(m: Msg) usize { _ = m.extra.none; return 31; }
        \\export fn start() usize { return read(.{}); }
    , "start", 31);
}

test "a nested union initializer takes its type from the parameter field" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Token = struct { const Tag = enum { a, b }; };
        \\const Msg = struct { extra: union { none: void, expected: Token.Tag, offset: usize } };
        \\fn read(m: Msg) bool { return m.extra.expected == .b; }
        \\fn check(t: Token.Tag) bool { return read(.{ .extra = .{ .expected = t } }); }
        \\export fn start() u8 { return if (check(.b) and !check(.a)) 97 else 0; }
    , "start", 97);
}

test "a tuple in an ordinary union keeps its nested enum methods across layout edits" {
    var session = Session.init(gpa);
    defer session.deinit();
    inline for (.{ "u16", "u32" }) |word| {
        try tests.checkSource(&session, "const Node = struct { const Index = enum(" ++ word ++
            \\) {
            \\    root = 0, other = 315, _,
            \\    fn number(v: @This()) u32 { return @backingInt(v); }
            \\};
            \\    const Data = union { pair: struct { Index, Index }, token: u32 };
            \\};
            \\export fn start() u32 {
            \\    var buf: [1]Node.Data = undefined;
            \\    buf[0] = .{ .pair = .{ .root, .other } };
            \\    return buf[0].pair[1].number();
            \\}
        , "start", 315);
    }
}

test "union element assignment checks the enum payload declaration" {
    const head =
        \\const Index = enum(u16) { root = 0, other = 315, _ };
        \\const Other = enum(u16) { root = 0, other = 315, _ };
        \\const Data = union { node: Index, token: u32 };
        \\fn set(a: []Data, value:
    ;
    const tail =
        \\) void { a[1] = .{ .node = value }; }
        \\export fn start() u8 {
        \\    var a: [2]Data = undefined;
        \\    set(&a, .other);
        \\    return if (a[1].node == .other) 42 else 0;
        \\}
    ;
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session, head ++ " Index" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, session.begin(head ++ " Other" ++ tail, "start"));
}

test "an undefined ordinary union in a record leaves its siblings readable" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const Data = union { a: u8, b: u64 };
        \\const Node = struct { tag: u8, data: Data, index: u32 };
        \\fn read(n: Node) u32 { return n.tag + n.index; }
        \\export fn start() u32 { return read(.{ .tag = 7, .index = 35, .data =
    ;
    try tests.checkSource(&session, head ++ " Data{ .a = 12 } }); }", "start", 42);
    try tests.checkSource(&session, head ++ " undefined }); }", "start", 42);
}

test "assignment to an ordinary union field replaces its safety tag and payload" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Data = union { n: u32, wide: u64 };
        \\const Inst = struct { data: Data };
        \\export fn start() u32 {
        \\    var result: Inst = undefined;
        \\    const wide = Data{ .wide = 17 };
        \\    result.data = wide;
        \\    const first = result.data.wide;
        \\    const small = Data{ .n = 25 };
        \\    result.data = small;
        \\    return @as(u32, @intCast(first)) + result.data.n;
        \\}
    , "start", 42);
}

test "ordinary union assignment replaces the active field and preserves earlier reads" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const U = union { x: i32, y: f64 };
        \\export fn start() i32 {
        \\    var u = U{ .x = 39 };
        \\    const first = u.x;
        \\    u = U{ .y = 12.5 };
        \\    if (u.y != 12.5) return 1;
        \\    u = U{ .x = 3 };
        \\    return first + u.x;
        \\}
    , "start", 42);
}

test "switch on a dereferenced union uses the pointee's nominal tag" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const U = @import("root.zig").U;
        \\const Other = enum { a, b };
        \\pub fn read(u: *const U) u8 {
        \\    return switch (u.*) {
    ;
    const tail = ".a => 13, .b => 29 }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\pub const U = union(enum) { a: u32, b: u64 };
        \\const api = @import("api.zig");
        \\export fn start() u8 {
        \\    var u: U = .{ .a = 1 };
        \\    const first = api.read(&u);
        \\    u = U{ .b = 0 };
        \\    return first * 2 + api.read(&u);
        \\}
        },
        .{ .path = "api.zig", .bytes = head ++ tail },
    };
    try tests.checkFiles(&session, &files, "start", 55);
    files[1].bytes = head ++ "Other" ++ tail;
    try testing.expectError(error.TypeMismatch, session.beginFiles(&files, "start"));
}

test "a loop carries a slice variant and keeps the initial tag for zero trips" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Choice = union(enum) { left, right, other: []u8 };
        \\fn read(n: u8) u8 {
        \\    var bytes = [_]u8{25};
        \\    var v: Choice = .left;
        \\    for (0..n) |_| v = .{ .other = &bytes };
        \\    return switch (v) { .left => 17, .right => 1, .other => |s| s[0] };
        \\}
        \\export fn start() u8 { return read(0) + read(2); }
    , "start", 42);
}

test "a tagged union can leave its empty state on a loop back edge" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const State = union(enum) { none, end: u32 };
        \\fn read(n: u32) u32 {
        \\    var state: State = .none;
        \\    var i: u32 = 0;
        \\    while (i < n) : (i += 1) { state = .{ .end = i }; }
        \\    return switch (state) { .none => 99, .end => |v| v };
        \\}
        \\export fn start() u32 { return read(0) + read(4); }
    , "start", 102);
}

test "tagged union replacement agrees through the pointer and caller but not a snapshot" {
    const head =
        \\const State = struct { n: u32 };
        \\const U = union(enum) {
        \\    old: u8, state: State,
        \\    fn replace(p: *U, n: u32) u32 {
        \\        p.* = .{ .state = .{ .n = n } };
        \\        switch (p.*) {
        \\            .old => return 1,
        \\            .state => |v| return v.n,
        \\        }
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var u = U{ .old = 7 };
        \\    const saved = u;
    ;
    const tail =
        \\    if (u != .state) return 2;
        \\    return observed + u.state.n + saved.old;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "const observed = u.replace(17);" ++ tail, "start", 41);
    try tests.checkSource(&s, head ++ "const observed = U.replace(&u, 29);" ++ tail, "start", 65);
    try tests.checkSource(&s, head ++ "_ = u.replace(17); return saved.old + u.old; }", "start", error.ReachedUnreachable);
    try tests.checkSource(&s, head ++
        \\    for (0..2) |_| {
        \\        if (u == .state) return u.state.n + saved.old;
        \\        if (u.replace(31) != 31) return 1;
        \\    }
        \\    return 2;
        \\}
    , "start", 38);
    s.gpa.free(try s.compile(
        \\const State = struct { bytes: []const u8 };
        \\const U = union(enum) {
        \\    old: u8, state: State,
        \\    fn replace(p: *U, n: u8) void {
        \\        var data = [_]u8{n};
        \\        p.* = .{ .state = .{ .bytes = &data } };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var u = U{ .old = 7 };
        \\    u.replace(17);
        \\    return u.state.bytes[0];
        \\}
    , "start"));
}

test "ordinary union snapshots keep the old tag and pointer replacement changes the live one" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const U = union { a: u8, b: u8 };
        \\fn replace(u: *U, n: u8) void { u.* = U{ .b = n }; }
        \\fn update(u: *U) void { u.b = 35; }
        \\fn stale(u: *U) void { u.a = 23; }
        \\fn read(u: *const U) u8 { return u.b; }
        \\export fn start() u8 {
        \\    var u: U = .{ .a = 7 };
        \\    const old = u;
        \\    replace(&u, 11);
        \\    update(&u);
    ;
    const good = head ++ "return old.a + read(&u); }";
    try tests.checkSource(&session, good, "start", 42);
    inline for (.{ "return old.a + u.a; }", "u.a = 23; return old.a; }", "stale(&u); return old.a; }", "return old.b; }" }) |tail| {
        try tests.checkSource(&session, head ++ tail, "start", error.ReachedUnreachable);
    }
    if (tests.native) {
        const image = try session.compile(good, "start");
        defer gpa.free(image);
        try tests.execute(image, .{ .exited = 42 });
        const trap = try session.compile(head ++ "return old.a + u.a; }", "start");
        defer gpa.free(trap);
        try tests.execute(trap, .{ .signal = .ILL });
    }
}

test "extern union field stores leave the rest of the shared bytes intact" {
    var session = Session.init(gpa);
    defer session.deinit();
    const body =
        \\export fn start() u32 {
        \\    const first = U{ .word = 0x12345678 };
        \\    var u = first;
        \\    u.low = 0x42;
        \\    if (first.low != 0x78) return 0;
        \\    return u.word;
        \\}
    ;
    try tests.checkSource(&session, "const U = extern union { word: u32, low: u8 };" ++ body, "start", 0x12345642);
    try testing.expectError(error.InactiveUnionField, session.compile("const U = union { word: u32, low: u8 };" ++ body, "start"));
    try tests.checkSource(&session,
        \\const U = extern union { n: u32, text: extern struct { ptr: [*:0]const u8 } };
        \\export fn start() u8 {
        \\    var u = U{ .n = 5 };
        \\    u.text.ptr = "abc";
        \\    if (u.text.ptr[3] != 0) return 0;
        \\    return u.text.ptr[1];
        \\}
    , "start", 'b');
}

test "qualified extern union literals follow imported member edits" {
    var session = Session.init(gpa);
    defer session.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() u32 {
        \\    const u = api.U{ .word = 0x12345678 };
        \\    return u.low;
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub const U = extern union { word: u32, low: u8 };" },
    };
    try tests.checkFiles(&session, &files, "start", 0x78);
    files[1].bytes = "pub const U = extern union { word: u32, low: u16 };";
    try tests.checkFiles(&session, &files, "start", 0x5678);
}

test "a call initializes an imported pointer beside a record slice in a union payload" {
    var session = Session.init(gpa);
    defer session.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("target.zig");
        \\const api = @import("table.zig");
        \\fn run(a: []const api.Instr) u8 {
        \\    return lib.read(.{ .body = .{ .table = api.table(), .values = a } });
        \\}
        \\export fn start() u8 {
        \\    var a: [1]api.Instr = undefined;
        \\    return run(&a);
        \\}
        },
        .{ .path = "table.zig", .bytes =
        \\pub const Instr = struct { n: u32 };
        \\pub const Table = struct { n: u8 };
        \\var data: Table = undefined;
        \\pub fn table() *const Table { data.n = 42; return &data; }
        },
        .{ .path = "target.zig", .bytes =
        \\const api = @import("table.zig");
        \\pub const Target = union(enum) { body: struct { table: *const api.Table, values: []const api.Instr }, skip };
        \\pub inline fn read(t: Target) u8 { return switch (t) { .body => |b| b.table.n, .skip => 0 }; }
        },
    };
    try tests.checkFiles(&session, &files, "start", 42);
}

test "typed extern union constants follow imported initializer edits" {
    var session = Session.init(gpa);
    defer session.deinit();
    const prefix = "pub const Raw = extern union { bits: u128, word: u64, pub const initial: Raw = .{ .bits = ";
    const suffix = " }; };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Raw = @import("raw.zig").Raw;
        \\fn fill(items: []Raw) void {
        \\    items[0] = Raw.initial;
        \\}
        \\export fn start() u8 {
        \\    var items: [1]Raw = undefined;
        \\    fill(&items);
        \\    if (items[0].bits >> 64 != 1) return 2;
        \\    return @truncate(items[0].word);
        \\}
        },
        .{ .path = "raw.zig", .bytes = prefix ++ "0x1000000000000002a" ++ suffix },
    };
    try tests.checkFiles(&session, &files, "start", 42);
    files[1].bytes = prefix ++ "0" ++ suffix;
    try tests.checkFiles(&session, &files, "start", 2);
}

test "extern union integer bits expose nullable record addresses at comptime" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const R = extern struct { n: usize };
        \\const U = extern union { ptr: ?*const R, bits: usize };
        \\comptime {
        \\    const u = U{ .bits =
    ;
    const tail =
        \\    };
        \\    if (@intFromPtr(u.ptr) != 0xaabbcc) @compileError("address changed");
        \\}
        \\export fn start() u8 { return 42; }
    ;
    try tests.checkSource(&session, head ++ "0xaabbcc" ++ tail, "start", 42);
    try testing.expectError(error.ComptimeError, session.compile(head ++ "0" ++ tail, "start"));
}

test "imported extern union arguments carry nullable record pointers and integer bits" {
    var session = Session.init(gpa);
    defer session.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() usize {
        \\    const r = api.R{ .n = 42 };
        \\    if (api.addr(.{ .ptr = &r }) != @intFromPtr(&r)) return 1;
        \\    if (api.addr(.{ .ptr = null }) != 0) return 2;
        \\    return api.addr(.{ .bits = 0x1238 });
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\pub const R = extern struct { n: usize };
        \\pub const U = extern union { ptr: ?*const R, bits: usize };
        \\pub const Other = extern union { ptr: ?*const R, bits: usize };
        \\pub fn addr(u: U) usize { return @intFromPtr(u.ptr); }
        },
    };
    try tests.checkFiles(&session, &files, "start", 0x1238);
    files[0].bytes = "const api = @import(\"api.zig\"); export fn start() usize { return api.addr(api.Other{ .bits = 8 }); }";
    try testing.expectError(error.TypeMismatch, session.compileFiles(&files, "start"));
}

test "extern union checks all payloads even when the initializer selects an ABI field" {
    var session = Session.init(gpa);
    defer session.deinit();
    inline for (.{ "u7", "[]const u8", "struct { n: u8 }" }) |payload| {
        const source = "const U = extern union { a: u8, b: " ++ payload ++ " }; export fn start() u8 { const u = U{ .a = 3 }; return u.a; }";
        try testing.expectError(error.UnsupportedUnionType, session.compile(source, "start"));
    }
}

test "untagged unions reject language tags and preserve declaration identity" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head = "const U = union { a: u8, b: void }; export fn start() u8 { ";
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "const u: U = .b; _ = u; return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "const u = U{ .a = 1 }; if (u == .a) return 2; return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "const V = union { a: u8, b: void }; var u = U{ .a = 1 }; u = V{ .a = 2 }; return u.a; }", "start"));
}

test "union tags preserve nominal identity and sparse values across edits" {
    var session = Session.init(gpa);
    defer session.deinit();
    const body =
        \\const U = union(E) { a: u8, b };
        \\export fn start() u8 {
        \\    var x: U = E.b;
        \\    _ = &x;
        \\    if (x != .b or E.b != x or @as(E, x) != U.b) return 0;
        \\    return @backingInt(x);
        \\}
    ;
    try tests.checkSource(&session, "const E = enum(u8) { a = 7, b = 42 };" ++ body, "start", 42);
    try tests.checkSource(&session, "const E = enum(u8) { a = 7, b = 99 };" ++ body, "start", 99);
    try testing.expectError(error.TypeMismatch, session.compile("const E = enum(u8) { b, a };" ++ body, "start"));
    const head = "const E = enum { a, b }; const F = enum { a, b }; const U = union(E) { a: u8, b }; export fn start() u8 { ";
    try tests.checkSource(&session, head ++ "const x = @as(U, E.b); return @backingInt(x); }", "start", 1);
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "var x: U = E.b; return @backingInt(&x); }", "start"));
    inline for (.{ "E.a", "F.b" }) |bad| {
        try testing.expectError(error.TypeMismatch, session.compile(head ++ "var x: U = " ++ bad ++ "; _ = &x; return 0; }", "start"));
    }
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "const x = U{ .a = 2 }; if (x == F.a) return 1; return 0; }", "start"));
}

test "union function fields keep the checked body across comptime writes" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\export fn start() u8 {
        \\    const U = union {
        \\        f: fn () u8,
        \\        fn a() u8 { return 12; }
        \\        fn b() u8 { return 30; }
        \\        fn bad(_: u8) u8 { return 1; }
        \\    };
        \\    comptime var x: U = .{ .f = U.a };
        \\    const first = x.f();
    ;
    try tests.checkSource(&session, head ++ "x.f = U.b; if (x.f == U.a) return 0; return first + x.f(); }", "start", 42);
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "x.f = U.bad; return first; }", "start"));
}

test "local union methods return a different union and forward its slice" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn run() !u8 {
        \\    const Label = struct { text: []const u8 };
        \\    const Result = union(enum) {
        \\        none, bytes: []const u8,
        \\        fn forward(self: @This()) @This() { return self; }
        \\    };
        \\    const Input = union(enum) {
        \\        label: Label, empty,
        \\        fn read(self: @This()) !Result {
        \\            switch (self) {
        \\                .label => |v| return .{ .bytes = v.text },
        \\                .empty => return error.Empty,
        \\            }
        \\        }
        \\    };
        \\    const Box = struct { input: Input };
        \\    var box: Box = .{ .input = .{ .label = .{ .text = "a*" } } };
        \\    _ = &box;
        \\    const result = try box.input.read();
        \\    const copy = result.forward();
        \\    switch (copy) { .bytes => |bytes| return bytes[1], else => return 0 }
        \\}
        \\export fn start() u8 { return run() catch 1; }
    , "start", 42);
}

test "a union keeps the nominal types captured by its aliases" {
    var session = Session.init(gpa);
    defer session.deinit();
    const source =
        \\const Left = struct { value: u8 };
        \\const Right = struct { value: u8 };
        \\fn Choice(comptime T: type, comptime U: type) type {
        \\    return union {
        \\        pub const First = T;
        \\        pub const Second = U;
        \\        a: u8,
        \\        b: u8,
        \\    };
        \\}
        \\fn take(x: Right) u8 { return x.value; }
        \\export fn start() u8 {
        \\    const A = Choice(Left, Right);
        \\    if (A != Choice(Left, Right)) return 1;
        \\    if (A == Choice(Left, Left) or A == Choice(Right, Right)) return 2;
        \\    if (A.First != Left or A.Second != Right) return 3;
        \\    const v = A.
    ;
    const tail = "{ .value = 42 }; return take(v); }";
    try tests.checkSource(&session, source ++ "Second" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, session.begin(source ++ "First" ++ tail, "start"));
}

test "constructed unions and their generated tags share identity by capture" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn Bits(comptime T: type) type {
        \\            const width = @typeInfo(T).int.bits;
        \\            return union { n: @Int(.unsigned, width) };
        \\        }
        \\        fn Tagged(n: u8) type { return union(enum(u8)) { a: u8 = n, b }; }
        \\    };
        \\    const x: S.Bits(i8) = .{ .n = 40 };
        \\    if (@TypeOf(x) != S.Bits(u8) or S.Bits(u16) == S.Bits(u8)) return 1;
        \\    if (@typeInfo(S.Tagged(2)).@"union".tag_type.? == @typeInfo(S.Tagged(3)).@"union".tag_type.?) return 2;
        \\    const y: S.Tagged(2) = .{ .a = 9 };
        \\    return x.n + @backingInt(@as(@typeInfo(S.Tagged(2)).@"union".tag_type.?, y));
        \\}
    , "start", 42);
}

test "generated union tags continue after explicit values and check the backing range" {
    var session = Session.init(gpa);
    defer session.deinit();
    const body = "export fn start() u8 { const x = U{ .b = undefined }; return @backingInt(x); }";
    try tests.checkSource(&session, "const U = union(enum(u8)) { a = 41, b: u8 };" ++ body, "start", 42);
    try testing.expectError(error.OutOfRange, session.compile("const U = union(enum(u8)) { a = 255, b: u8 };" ++ body, "start"));
    try testing.expectError(error.DuplicateEnumTag, session.compile("const U = union(enum(u8)) { a = 2, b: u8 = 2 };" ++ body, "start"));
}

const reflect_tag =
    \\fn Tag(comptime T: type) type {
    \\    return switch (@typeInfo(T)) {
    \\        .@"union" => |info| info.tag_type orelse unreachable,
    \\        .@"enum" => |info| info.tag_type,
    \\        else => unreachable,
    \\    };
    \\}
;

test "union result peers keep the payload and coerce to the declared tag" {
    var session = Session.init(gpa);
    defer session.deinit();
    const source =
        \\const E = enum(u8) { off = 9, on = 41 };
        \\const U = union(E) { off, on: u8 };
        \\fn read(c: bool) u8 {
        \\    const x = if (c) .off else U{ .on = 7 };
        \\    var tag: E = x;
        \\    _ = &tag;
        \\    if (tag == .off) return @backingInt(tag);
        \\    return @backingInt(tag) + x.on;
        \\}
        \\export fn start() u8 { return read(true) * 2 + read(false); }
    ;
    try tests.checkSource(&session, source, "start", 66);
}

test "union call results coerce only to their own generated tag" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head = reflect_tag ++
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const U = union(enum(u8)) { off = 9, on: u8 = 33 };
        \\        const Other = union(enum(u8)) { off = 9, on: u8 = 33 };
        \\        fn off() U { return .off; }
        \\        fn on() U { return .{ .on = 7 }; }
        \\        const E = Tag(
    ;
    const tail =
        \\        );
        \\        fn read() u8 {
        \\            var x: E = off();
        \\            _ = &x;
        \\            var y: E = on();
        \\            _ = &y;
        \\            return @backingInt(x) + @backingInt(y);
        \\        }
        \\    };
        \\    return S.read();
        \\}
    ;
    try tests.checkSource(&session, head ++ "U" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "Other" ++ tail, "start"));
}

test "explicit union parameter preserves its tag through a checked call" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const E = enum(u8) { a = 71, b = 9 };
        \\const U = union(E) { a: u8, b: u16 };
        \\fn check(ok: bool) !void { if (!ok) return error.Bad; }
        \\fn read(u: U) error{Bad}!u8 {
        \\    try check(@as(E, u) == E.a);
        \\    return switch (u) { U.a => |v| return v, U.b => 0 };
        \\}
        \\export fn start() u8 { return read(U{ .a = 42 }) catch 0; }
    , "start", 42);
}

test "a non-exhaustive enum still gives its union a closed set of payloads" {
    var session = Session.init(gpa);
    defer session.deinit();
    const body =
        \\const U = union(E) { a: u8, b: u8 };
        \\export fn start() u8 {
        \\    var u = U{ .b = 5 };
        \\    _ = &u;
        \\    switch (u) { .a => return 0, .b => |v| return @backingInt(u) + v }
        \\}
    ;
    try tests.checkSource(&session, "const E = enum(u8) { a = 90, b = 37, _ };" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, session.compile("const E = enum(u8) { a, c, _ };" ++ body, "start"));
}

test "recursive inline call takes a captured backing type" {
    var session = Session.init(gpa);
    defer session.deinit();
    const source =
        \\const Row = extern struct {
        \\    x: u8,
        \\    pub inline fn make(n: u8) Row { return .{ .x = n }; }
        \\};
        \\inline fn rows(T: type) []const Row {
        \\    return comptime switch (@typeInfo(T)) {
        \\        .int => list: { break :list &.{ .make(3), .make(@bitSizeOf(T)) }; },
        \\        .@"struct" => |s| if (s.backing_integer) |B| rows(B) else &.{.make(42)},
        \\        else => unreachable,
        \\    };
        \\}
        \\export fn start() u8 { const xs = rows(
    ;
    const tail = "); return xs[xs.len - 1].x; }";
    try tests.checkSource(&session, source ++ "packed struct(u7) { x: u7 }" ++ tail, "start", 7);
    try tests.checkSource(&session, source ++ "struct { x: u7 }" ++ tail, "start", 42);
}

test "switch captures preserve reflected backing types across edits" {
    var session = Session.init(gpa);
    defer session.deinit();
    const prefix =
        \\fn storage(comptime T: type) type {
        \\    switch (@typeInfo(T)) {
        \\        .@"struct" => |s| if (s.backing_integer) |I| return I,
        \\        .@"union" => |u| switch (u.layout) {
        \\            .@"packed" => return u.backing_integer.?,
        \\            .auto => if (u.tag_type) |E| return @typeInfo(E).@"enum".tag_type,
        \\            else => {},
        \\        },
        \\        else => {},
        \\    }
        \\    return void;
        \\}
        \\export fn start() u8 {
        \\    const S =
    ;
    const suffix = "; return if (storage(S) == i16) 42 else if (storage(S) == u16) 7 else 0; }";
    try tests.checkSource(&session, prefix ++ " packed struct(i16) { x: u16 }" ++ suffix, "start", 42);
    try tests.checkSource(&session, prefix ++ " packed union(u16) { x: i16, y: u16 }" ++ suffix, "start", 7);
    try tests.checkSource(&session, prefix ++ " union(enum(i16)) { a, b }" ++ suffix, "start", 42);
}

test "generic reflection on a local declaration follows edits" {
    var session = Session.init(gpa);
    defer session.deinit();
    const prefix =
        \\inline fn check(comptime T: type, comptime name: []const u8) bool {
        \\    return @typeInfo(@TypeOf(@field(T, name))) == .@"fn";
        \\}
        \\export fn start() u8 {
        \\    const S = struct {
    ;
    const suffix = " }; return if (check(S, \"read\")) 42 else 7; }";
    try tests.checkSource(&session, prefix ++ "pub fn read() void {}" ++ suffix, "start", 42);
    try tests.checkSource(&session, prefix ++ "pub const read: u8 = 3;" ++ suffix, "start", 7);
}

test "recursive reflection follows anonymous fields, arrays and union self pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn recursive(T: type, seen: []const type) bool {
        \\    for (seen) |V| if (V == T) return true;
        \\    const next = seen ++ .{T};
        \\    return switch (@typeInfo(T)) {
        \\        .pointer => |p| recursive(p.child, next),
        \\        .optional => |o| recursive(o.child, next),
        \\        .array => |a| recursive(a.child, next),
        \\        .@"union" => |u| inline for (u.field_types) |F| {
        \\            if (recursive(F, next)) break true;
        \\        } else false,
        \\        .@"struct" => |s| for (s.field_types) |F| {
        \\            if (recursive(F, next)) break true;
        \\        } else false,
        \\        else => false,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (comptime recursive(struct { a: *struct { x: ?u8 } }, &.{})) return 1;
        \\    if (!comptime recursive(struct { a: [3]*@This() }, &.{})) return 2;
        \\    if (!comptime recursive(struct { a: union { a: i32, b: *@This() } }, &.{})) return 3;
        \\    return if (comptime recursive(struct { a: struct {
        \\        const A = @This();
        \\        b: struct { c: *struct { a: ?A } },
        \\    } }, &.{})) 42 else 0;
        \\}
    , "start", 42);
    try testing.expectError(error.UnsupportedSignature, s.begin(
        \\fn count(T: type) usize { return @typeInfo(T).@"struct".field_types.len; }
        \\export fn start() usize { return count(struct { a: struct { b: @This() } }); }
    , "start"));
}

test "a generic slice differs from its reflected record element in a visited type list" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { name: []const u8 };
        \\fn seen(comptime T: type, comptime visited: []const type) bool {
        \\    for (visited) |V| if (V == T) return true;
        \\    return false;
        \\}
        \\fn check(items: anytype) u8 {
        \\    const S = @TypeOf(items);
        \\    const T = @typeInfo(S).pointer.child;
        \\    if (comptime S == T) return 1;
        \\    if (comptime seen(T, &.{S})) return 2;
        \\    return if (comptime seen(S, &.{ T, S })) 42 else 3;
        \\}
        \\fn call(items: []const Item) u8 { return check(items); }
        \\export fn start() u8 { return call(&.{}); }
    , "start", 42);
}

test "recursive reflection preserves optionals through pointers and the declaring self type" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn walk(T: type, seen: []const type, optional: bool) bool {
        \\    return switch (@typeInfo(T)) {
        \\        .pointer => |p| walk(p.child, seen, optional),
        \\        .optional => |o| if (optional) false else walk(o.child, seen, true),
        \\        .@"struct" => |s| {
        \\            for (seen) |V| if (V == T) return true;
        \\            for (s.field_types) |F| if (!walk(F, seen ++ .{T}, false)) return false;
        \\            return true;
        \\        },
        \\        else => T == u8,
        \\    };
        \\}
        \\fn same(T: type, U: type) bool { return T == U; }
        \\export fn start() u8 {
        \\    const Node = struct { next: ?*@This(), data: *?*u8 };
        \\    if (!comptime walk(Node, &.{}, false)) return 1;
        \\    if (comptime walk(*?*?*u8, &.{}, false)) return 2;
        \\    if (!comptime same(??u8, ??u8)) return 3;
        \\    if (comptime same(??u8, ??u16)) return 4;
        \\    const Tree = struct { children: []const @This(), data: u8 };
        \\    if (!comptime walk(Tree, &.{}, false)) return 5;
        \\    return 42;
        \\}
    , "start", 42);
}

test "forward a reflected pointer child to a generic namespace query" {
    var session = Session.init(gpa);
    defer session.deinit();
    const prefix =
        \\inline fn check(comptime T: type) bool {
        \\    switch (@typeInfo(T)) {
        \\        .@"struct", .@"union" => return @hasDecl(T, "read"),
        \\        else => return false,
        \\    }
        \\}
        \\inline fn child(comptime T: type) bool {
        \\    return switch (@typeInfo(T)) {
        \\        .pointer => |p| check(p.child),
        \\        else => false,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const S = struct { pub fn read() void {} };
    ;
    try tests.checkSource(&session, prefix ++ "return if (child(*S)) 42 else 7; }", "start", 42);
    try tests.checkSource(&session, prefix ++ "return if (child(*[2]S)) 42 else 7; }", "start", 7);
    try tests.checkSource(&session, prefix ++ "return if (child([]S)) 42 else 7; }", "start", 42);
}

test "method reflection resolves a file record's Self pointer" {
    var session: Session = .init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Canvas = struct {
        \\    const Self = @This();
        \\    width: usize,
        \\    pub fn draw(_: *const Self, _: u32) void {}
        \\};
        \\inline fn check(comptime T: type, comptime name: []const u8) bool {
        \\    return @typeInfo(@TypeOf(@field(T, name))) == .@"fn";
        \\}
        \\export fn start() u8 { return if (check(Canvas, "draw")) 42 else 1; }
    , "start", 42);
}

test "factory record arguments retain fields and callable declarations" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn Box(comptime T: type) type {
        \\    return struct { value: T, pub fn get() T { return 42; } };
        \\}
        \\inline fn check(comptime T: type, comptime name: []const u8) bool {
        \\    if (!@hasDecl(T, name)) return false;
        \\    return @hasField(T, "value") and @typeInfo(@TypeOf(@field(T, name))) == .@"fn";
        \\}
        \\fn read(comptime T: type) u8 {
        \\    if (!check(T, "get") or check(T, "value")) return 0;
        \\    return T.get();
        \\}
        \\export fn start() u8 { return read(Box(u8)); }
    , "start", 42);
}

test "captured union tags keep declaration queries and distinct type kinds" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Other = struct { field: u32 };
        \\fn read(v: anytype) u8 {
        \\    const T = @TypeOf(v);
        \\    if (T == Other) return 1;
        \\    if (Other == T) return 2;
        \\    if (@hasDecl(T, "missing")) return 3;
        \\    if (!@hasDecl(T, "k")) return 4;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    const Tag = enum { none };
        \\    const U = union(Tag) { none: struct {}, pub const k = 1; };
        \\    return read(U{ .none = .{} });
        \\}
    , "start", 42);
}

test "generic union arguments retain declarations and fields" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const U = union(enum) { a: u8, b, pub fn read() void {} };
        \\inline fn check(comptime T: type, comptime name: []const u8) bool {
        \\    if (!@hasDecl(T, name)) return false;
        \\    if (@typeInfo(@TypeOf(@field(T, name))) != .@"fn") return false;
        \\    return @hasField(T, "a") and !@hasField(T, name);
        \\}
        \\export fn start() u8 {
        \\    if (check(U, "a")) return 1;
        \\    return if (check(U, "read")) 42 else 2;
        \\}
    , "start", 42);
}

test "generated union tags have their own namespace" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session, reflect_tag ++
        \\const U = union(enum) { a: u8, pub const foo = 1; };
        \\const E = enum { a, pub const bar = 2; };
        \\const V = union(E) { a: u8 };
        \\export fn start() u8 {
        \\    if (!@hasDecl(U, "foo") or @hasDecl(Tag(U), "foo")) return 1;
        \\    if (!@hasDecl(Tag(V), "bar")) return 3;
        \\    return if (@hasField(Tag(U), "a")) 42 else 2;
        \\}
    , "start", 42);
}

test "captured reflected tag type is a cast target" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const U = union(enum) { blank, filled: u8 };
        \\fn first(value: anytype) u8 {
        \\    switch (@typeInfo(@TypeOf(value))) {
        \\        .@"union" => |info| {
        \\            if (info.tag_type) |Tag| return @tagName(@as(Tag, value))[0];
        \\        },
        \\        else => unreachable,
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u8 { return first(U{ .filled = 7 }); }
    , "start", 'f');
}

test "computed result preserves the tag enum of an inferred union" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkFiles(&session, &.{
        .{ .path = "root.zig", .bytes =
        \\const U = @import("item.zig").U;
        \\const Box = struct { value: U };
        \\fn read(x: U) u8 { return @backingInt(@import("tag.zig").active(x)); }
        \\export fn start() u8 {
        \\    const box = Box{ .value = .{ .b = 7 } };
        \\    return read(box.value) + read(.a);
        \\}
        },
        .{ .path = "item.zig", .bytes = "pub const U = union(enum) { a, b: u8 };" },
        .{ .path = "tag.zig", .bytes = reflect_tag ++
            \\pub fn active(u: anytype) Tag(@TypeOf(u)) {
            \\    const T = @TypeOf(u);
            \\    return @as(Tag(T), u);
            \\}
        },
    }, "start", 1);
}

test "generic tag queries preserve a union argument's identity during expansion" {
    var session = Session.init(gpa);
    defer session.deinit();
    const source =
        \\const Tag = @import("tag.zig").Tag;
        \\const U = union(enum(u8)) { a, b: u8 = 42 };
        \\fn read(x: U) !void {
        \\    if (@backingInt(@as(Tag(U), x)) != 42) return error.Bad;
        \\}
        \\fn probe() !u8 {
        \\    try read(U{ .b = 1 });
        \\    try comptime read(U{ .b = 7 });
        \\    return 42;
        \\}
        \\export fn start() u8 { return probe() catch 0; }
    ;
    try tests.checkFiles(&session, &.{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "tag.zig", .bytes = "pub " ++ reflect_tag },
    }, "start", 42);
}

test "singleton storage omits the tag without losing its type or value" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session, reflect_tag ++
        \\const E = enum(u32) { only = 33 };
        \\const U = union(E) { only: u8 };
        \\const V = union(enum) { only: u8 };
        \\export fn start() u8 {
        \\    if (Tag(U) != E or Tag(Tag(U)) != u32 or Tag(Tag(V)) != u0) return 1;
        \\    if (@sizeOf(U) != 1 or @sizeOf(E) != 4) return 2;
        \\    var u: U = undefined;
        \\    u = U{ .only = 9 };
        \\    const t: E = u;
        \\    if (@backingInt(t) != 33 or @backingInt(u) != 33 or u != .only) return 3;
        \\    return switch (u) { .only => |v| v };
        \\}
    , "start", 9);
}

test "generated union tags validate values independently of field indices" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head = reflect_tag ++
        \\const U = union(enum(u8)) { a = 19, b: u8, c = 2 };
        \\fn check(x: u8) u8 {
        \\    const E = Tag(U);
        \\    const tag: E = @fromBackingInt(x);
        \\    return @backingInt(tag);
        \\}
        \\export fn start() u8 { return check(
    ;
    try tests.checkSource(&session, head ++ "20); }", "start", 20);
    try tests.checkSource(&session, head ++ "1); }", "start", error.ReachedUnreachable);
}

test "a mutable record selected from a const binding has its own storage" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const R = struct { n: u8 };
        \\export fn start() u8 {
        \\    const original = R{ .n = 17 };
        \\    var copy = if (true) original else R{ .n = 30 };
        \\    copy.n += 3;
        \\    return original.n + copy.n;
        \\}
    , "start", 37);
}

test "a sibling parameter borrows a slice in an imported variant record" {
    var session = Session.init(gpa);
    defer session.deinit();
    const root =
        \\const Item = @import("item.zig");
        \\const Owner = struct {
        \\    const Choice = union(enum) { empty, item: Item };
        \\    const Options = struct { choice: Choice };
        \\    fn read(opts: Options) u8 { return opts.choice.item.bytes[1]; }
        \\};
        \\export fn start() u8 { return Owner.read(.{ .choice = .{ .item = .{ .bytes = "a*" } } }); }
    ;
    try tests.checkFiles(&session, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "item.zig", .bytes = "bytes: []const u8," },
    }, "start", 42);
}

test "a tagged union payload names an imported root record" {
    var session = Session.init(gpa);
    defer session.deinit();
    const root =
        \\const Item = @import("item.zig");
        \\const Choice = union(enum) { empty, item: Item };
        \\fn read(c: Choice) u8 { return c.item.code; }
        \\export fn start() u8 { return read(.{ .item = .{ .code = 42 } }); }
    ;
    try tests.checkFiles(&session, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "item.zig", .bytes = "code: u8," },
    }, "start", 42);
}

test "conditional union literals follow a local alias to an imported declaration" {
    var session = Session.init(gpa);
    defer session.deinit();
    const root =
        \\const Event = @import("tags.zig").Event;
        \\fn parse(release: bool, code: u8) u8 {
        \\    const event: Event = if (release) .{ .release = code } else .{ .press = code };
        \\    switch (event) {
        \\        .press => |k| return k,
        \\        .release => |k| return k + 1,
        \\        else => return 0,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    if (parse(false, 12) != 12) return 1;
        \\    return parse(true, 41);
        \\}
    ;
    try tests.checkFiles(&session, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "tags.zig", .bytes = "pub const Event = union(enum) { press: u8, release: u8, idle };" },
    }, "start", 42);
}

test "imported union fields preserve sibling slices in a selected record initializer" {
    var session = Session.init(gpa);
    defer session.deinit();
    const root =
        \\const Device = @import("device.zig");
        \\const R = struct { input: []const u8, output: []u8, mode: Device.Mode };
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 4, 9 };
        \\    var r = if (true) R{ .input = "AZ", .output = &buf, .mode = .{ .on = 13 } } else @compileError("dead");
        \\    _ = &r;
        \\    r.output[1] = r.input[0];
        \\    return buf[1] + r.mode.on;
        \\}
    ;
    try tests.checkFiles(&session, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "device.zig", .bytes = "pub const Mode = union(enum) { off, on: u8 };" },
    }, "start", 78);
}

test "method receivers and explicit arguments use the imported union layout" {
    var session = Session.init(gpa);
    defer session.deinit();
    const root =
        \\const Device = @import("device.zig");
        \\const R = struct {
        \\    input: []const u8,
        \\    mode: Device.Mode,
        \\    fn score(self: R, other: R) u8 {
        \\        return self.input[1] + other.mode.on;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var r = R{ .input = "AZ", .mode = .off };
        \\    _ = &r;
        \\    const other = R{ .input = "ob", .mode = .{ .on = 13 } };
        \\    return r.score(other);
        \\}
    ;
    for ([_][:0]const u8{
        "pub const Mode = union(enum) { off, on: u8 };",
        "pub const Mode = union(enum) { on: u8, large: u64, off };",
    }) |device| try tests.checkFiles(&session, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "device.zig", .bytes = device },
    }, "start", 103);
}

test "record arguments snapshot ordinary unions with qualified record payloads" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Item = struct { n: u8, text: ?[]const u8 };
        \\const Data = struct { const Payload = struct { item: Item }; };
        \\const U = union { num: u8, data: Data.Payload };
        \\const R = struct { state: U };
        \\fn read(r: R, ptr: *R) u8 {
        \\    ptr.* = .{ .state = U{ .num = 19 } };
        \\    return r.state.data.item.n + r.state.data.item.text.?[0];
        \\}
        \\export fn start() u8 {
        \\    var r: R = .{ .state = U{ .data = .{ .item = .{ .n = 57, .text = "A" } } } };
        \\    return read(r, &r);
        \\}
    , "start", 122);
}

test "record union projections snapshot mutable storage and guard inactive reads" {
    var session = Session.init(gpa);
    defer session.deinit();
    const source =
        \\const U = union(enum) { off, on: u8 };
        \\const R = struct { state: U };
        \\fn read(u: U) u8 { return u.on; }
        \\export fn start() u8 {
        \\    var r: R = .{ .state = .{ .on = 73 } };
        \\    const saved = r.state;
        \\    r = .{ .state = .off };
        \\    if (r.state != .off) return 0;
    ;
    try tests.checkSource(&session, source ++ "return read(saved); }", "start", 73);
    try tests.checkSource(&session, source ++ "_ = saved; return read(r.state); }", "start", error.ReachedUnreachable);
}

test "extern factory lays out a packed field specialized on self and element" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("marker.zig");
        \\export fn start() u8 {
        \\    const r = lib.read() catch return 1;
        \\    return if (r.u == .empty) @sizeOf(lib.R) else 2;
        \\}
        },
        .{ .path = "marker.zig", .bytes =
        \\fn make(comptime T: type) fn (anytype) T {
        \\    switch (@typeInfo(T)) {
        \\        .int => return (struct { fn apply(v: anytype) T { return v; } }).apply,
        \\        else => @compileError("not integer"),
        \\    }
        \\}
        \\fn Methods(comptime Owner: type, comptime Elem: type) type {
        \\    const cb = make(Elem);
        \\    const Word = [2]Elem;
        \\    return packed struct(u0) {
        \\        pub fn run() Elem { return cb(1); }
        \\        const Self = @This();
        \\        comptime {
        \\            if (@FieldType(Owner, "methods") != Self) @compileError("bad field");
        \\            if (@FieldType(Owner, "a") != Elem) @compileError("bad element");
        \\            if (@bitOffsetOf(Owner, "b") != 16) @compileError("bad offset");
        \\        }
        \\        pub fn size() usize { return @sizeOf(Owner) + @sizeOf(Word); }
        \\    };
        \\}
        \\fn Pair(comptime T: type) type {
        \\    return extern struct { methods: Methods(@This(), T) = .{}, a: T align(1), b: T align(1) };
        \\}
        \\const Wide = Pair(u16);
        \\const U = union(enum) { empty, data: Wide };
        \\pub const R = struct { u: U };
        \\pub fn read() error{Bad}!R { return .{ .u = .empty }; }
        },
    }, "start", 5);
}

test "extern factory fields keep explicit alignment on captured integers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("ext.zig");
        \\export fn start() u8 {
        \\    const r = lib.read() catch return 1;
        \\    return if (r.u == .empty) @sizeOf(lib.R) else 2;
        \\}
        },
        .{ .path = "ext.zig", .bytes =
        \\fn Pair(comptime T: type) type {
        \\    return extern struct { a: T align(1), b: T align(1) };
        \\}
        \\const Wide = Pair(u16);
        \\const U = union(enum) { empty, data: Wide };
        \\pub const R = struct { u: U };
        \\pub fn read() error{Bad}!R { return .{ .u = .empty }; }
        },
    }, "start", 5);
}

test "qualified union payload resolves a private factory in the alias file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("qualified.zig");
        \\export fn start() u8 {
        \\    const r = lib.read() catch return 1;
        \\    return if (r.u == .empty) @sizeOf(lib.R) else 2;
        \\}
        },
        .{ .path = "qualified.zig", .bytes =
        \\const pair = @import("pair.zig");
        \\const U = union(enum) { empty, data: pair.Wide };
        \\pub const R = struct { u: U };
        \\pub fn read() error{Bad}!R { return .{ .u = .empty }; }
        },
        .{ .path = "pair.zig", .bytes =
        \\fn Pair(comptime T: type) type { return struct { a: T, b: T }; }
        \\pub const Wide = Pair(u64);
        },
    }, "start", 24);
}

test "imported union layout resolves an alias to a scalar type factory" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkFiles(&session, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("factory.zig");
        \\export fn start() u8 {
        \\    const r = lib.read() catch return 1;
        \\    return if (r.u == .empty) 42 else 2;
        \\}
        },
        .{ .path = "factory.zig", .bytes =
        \\fn Buffer(comptime T: type) type { return struct { indices: []T }; }
        \\const Data = Buffer(u1);
        \\const Other = Buffer(u2);
        \\const U = union(enum) { empty, data: Data, other: Other, list: []Data };
        \\pub const R = struct { u: U };
        \\pub fn read() error{Bad}!R { return .{ .u = .empty }; }
        },
    }, "start", 42);
}

test "a method on an explicitly tagged union resolves a factory payload alias" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkFiles(&session, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("factory.zig");
        \\export fn start() u8 {
        \\    const r = lib.read() catch return 1;
        \\    return if (r.u.check()) 42 else 2;
        \\}
        },
        .{ .path = "factory.zig", .bytes =
        \\fn Buffer(comptime T: type) type { return struct { indices: []T }; }
        \\const Data = Buffer(u1);
        \\const E = enum(u16) { empty = 3, data = 258 };
        \\const U = union(E) {
        \\    empty: void, data: Data,
        \\    pub fn check(self: U) bool { return self == .empty; }
        \\};
        \\pub const R = struct { u: U };
        \\pub fn read() error{Bad}!R { return .{ .u = .empty }; }
        },
    }, "start", 42);
}

test "imported error record switches on a sparse wide union tag" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkFiles(&session, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("wide.zig");
        \\export fn start() u8 {
        \\    const r = lib.read(42) catch return 1;
        \\    if (r.u != .b) return 2;
        \\    if (@intFromEnum(r.u) != 769) return 3;
        \\    return switch (r.u) { .a => 1, .b => |v| v };
        \\}
        },
        .{ .path = "wide.zig", .bytes =
        \\const K = enum(u32) { a = 1, b = 769 };
        \\const U = union(K) { a: u8, b: u8 };
        \\pub const R = struct { u: U };
        \\pub fn read(x: u8) error{Bad}!R { return .{ .u = .{ .b = x } }; }
        },
    }, "start", 42);
}

test "mutable imported union result retains its record's slice" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkFiles(&session, &.{
        .{ .path = "root.zig", .bytes =
        \\const U = @import("stream.zig").U;
        \\export fn start() u8 {
        \\    var u = U.init("abc");
        \\    _ = &u;
        \\    return u.mem.data[1];
        \\}
        },
        .{ .path = "stream.zig", .bytes =
        \\pub const R = struct { data: []const u8 };
        \\pub const U = union(enum) {
        \\    mem: R, file: u8,
        \\    pub fn init(data: []const u8) U { return .{ .mem = .{ .data = data } }; }
        \\};
        },
    }, "start", 'b');
}

test "local table initializes a tagged record payload from a slice constructor" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Row = struct { bytes: []const u8 };
        \\const U = union(enum) { row: Row, none };
        \\const Case = struct { expected: U };
        \\fn make(b: []const u8) Row { return .{ .bytes = b }; }
        \\export fn start() u8 {
        \\    const cases = [_]Case{.{ .expected = .{ .row = make("*") } }};
        \\    return cases[0].expected.row.bytes[0];
        \\}
    , "start", 42);
}

test "copying a projected union keeps the payload's local slice borrow" {
    var session = Session.init(gpa);
    defer session.deinit();
    const source =
        \\const U = union(enum) { none, text: []const u8 };
        \\const R = struct { state: U };
        \\fn read(u: U) u8 { return u.text[0]; }
        \\export fn start() u8 {
        \\    var a = [_]u8{ 11, 21 };
        \\    const r: R = .{ .state = .{ .text = &a } };
        \\    const copy: R = .{ .state = r.state };
        \\    a[0] = 43;
        \\    return read(copy.state);
        \\}
    ;
    try tests.checkSource(&session, source, "start", 43);
    session.gpa.free(try session.compile(source ++
        \\fn escape() R {
        \\    var a = [_]u8{ 11, 21 };
        \\    a[0] = 43;
        \\    const r: R = .{ .state = .{ .text = &a } };
        \\    return .{ .state = r.state };
        \\}
        \\export fn bad() u8 { const r = escape(); return read(r.state); }
    , "bad"));
}

test "a generic union method takes its value receiver through a pointer" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Value = union(enum) {
        \\    number: u64,
        \\    other: u8,
        \\    fn get(v: Value, comptime U: type) !U {
        \\        return switch (v) {
        \\            .number => |n| @intCast(n),
        \\            else => error.Bad,
        \\        };
        \\    }
        \\};
        \\fn read(v: *const Value) !usize { return try v.get(usize); }
        \\export fn start() usize {
        \\    var x: Value = undefined;
        \\    x = .{ .number = 91 };
        \\    return read(&x) catch 1;
        \\}
    , "start", 91);
}

test "a union receiver copied into a nested record keeps its tag and payload" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const U = union(enum) {
        \\    off, on: u32,
        \\    fn save(self: @This()) Box {
        \\        return .{ .data = .{ .state = self } };
        \\    }
        \\};
        \\const Data = struct { state: U };
        \\const Box = struct { data: Data };
        \\export fn start() u32 {
        \\    var u: U = undefined;
        \\    u = .{ .on = 703 };
        \\    const saved = u.save();
        \\    u = .off;
        \\    const next = u.save();
        \\    if (next.data.state != .off) return 0;
        \\    return saved.data.state.on;
        \\}
    , "start", 703);
}

test "a union method snapshots its value receiver before evaluating later arguments" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const Other = union(enum) { a: u32, b: u32 };
        \\const U = union(enum) {
        \\    a: u32, b: u32,
        \\    fn read(self:
    ;
    const tail =
        \\, add: u32) u32 { return self.a + add; }
        \\};
        \\export fn start() u32 {
        \\    var u: U = undefined;
        \\    u = U{ .a = 32 };
        \\    const y = u.read(blk: { u = U{ .b = 7 }; break :blk 3; });
        \\    return y + u.b;
        \\}
    ;
    try tests.checkSource(&session, head ++ " U" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, session.compile(head ++ " Other" ++ tail, "start"));
}

test "runtime record union arguments preserve the defining declaration and active payload" {
    var session = Session.init(gpa);
    defer session.deinit();
    const mode = "pub const Mode = union(enum) { off, on: u16, impossible: noreturn };";
    const root =
        \\const api = @import("api.zig");
        \\fn read(comptime T: type, m: @import("a.zig").Mode) T {
        \\    if (m != .on) return 0;
        \\    return m.on + @as(u16, @backingInt(m));
        \\}
        \\export fn start() u16 {
        \\    const r = api.get() catch return 9;
        \\    return read(u16, r.mode);
        \\}
    ;
    const api =
        \\pub const R = struct { prefix: u64, mode: Device.Mode };
        \\pub fn get() error{Denied}!R { return .{ .prefix = 99, .mode = .{ .on = 41 } }; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = api ++ "const Device = @import(\"a.zig\");" },
        .{ .path = "a.zig", .bytes = mode },
        .{ .path = "b.zig", .bytes = mode },
    };
    try tests.checkFiles(&session, &files, "start", 42);
    files[1].bytes = api ++ "const Device = @import(\"b.zig\");";
    try testing.expectError(error.TypeMismatch, session.beginFiles(&files, "start"));
}

test "a nested method returns its sibling union with an enclosing record payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Outer = struct {
        \\    const Item = struct {
        \\        n: u8,
        \\        const Result = union(enum) { empty, item: Item };
        \\        fn get(n: u8) Result {
        \\            if (n == 0) return .
    ;
    const tail =
        \\;
        \\            return .{ .item = .{ .n = n } };
        \\        }
        \\    };
        \\    fn read(n: u8) u8 {
        \\        switch (Item.get(n)) {
        \\            .item => |v| return v.n,
        \\            .empty => return 3,
        \\        }
        \\    }
        \\};
        \\export fn start() u8 { return Outer.read(39) + Outer.read(0); }
    ;
    try tests.checkSource(&s, head ++ "empty" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "item" ++ tail, "start"));
}

test "a returned union snapshots a sibling record with a nested enum default and borrowed bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Reader = struct {
        \\    bytes: []const u8,
        \\    index: usize,
        \\    const Token = union(enum) { tag: Tag, content: []const u8 };
        \\    const Tag = struct {
        \\        kind: Kind = .unknown,
        \\        name: []const u8 = "",
        \\        const Kind = enum { start, unknown, end };
        \\    };
        \\    fn next(self: *@This()) !?Token {
        \\        var tag = Tag{};
        \\        if (self.index == 0) return error.Bad;
        \\        if (self.index == 1) tag.kind = .end;
    ;
    const tail =
        \\        return Token{ .tag = tag };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var r = Reader{ .bytes = "xyz", .index = 2 };
        \\    const t = (r.next() catch return 3) orelse return 4;
        \\    return if (t.tag.kind == .unknown and t.tag.name[1] == 'y') 42 else 1;
        \\}
    ;
    try tests.checkSource(&s, head ++ "tag.name = self.bytes[0..self.index];" ++ tail, "start", 42);
    gpa.free(try s.compile(head ++ "var buf: [3]u8 = .{1, 2, 3}; tag.name = &buf;" ++ tail, "start"));
}

test "a sibling union's record accepts slices of input and local bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Outer = struct {
        \\    const Item = struct {
        \\        text: ?[]const u8,
        \\        const Result = union(enum) { item: Item, empty };
        \\        fn get(text: []const u8) Result {
        \\            if (text.len == 0) return .empty;
    ;
    const tail =
        \\        }
        \\    };
        \\    fn read(text: []const u8) u8 {
        \\        switch (Item.get(text)) {
        \\            .item => |v| return v.text.?[0],
        \\            .empty => return 0,
        \\        }
        \\    }
        \\};
        \\export fn start() u8 { return Outer.read("*"); }
    ;
    try tests.checkSource(&s, head ++ "return .{ .item = .{ .text = text } };" ++ tail, "start", 42);
    s.gpa.free(try s.compile(head ++
        \\var buf: [1]u8 = .{text[0]};
        \\return .{ .item = .{ .text = &buf } };
    ++ tail, "start"));
}

test "a union record store into a caller accepts static and local slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const State = union(enum) {
        \\    empty, active: Active,
        \\    const Active = struct { bytes: []const u8 };
        \\};
        \\const Box = struct { state: State };
        \\fn set(box: *Box) void {
    ;
    const tail =
        \\    box.state = .{ .active = .{ .bytes = bytes } };
        \\}
        \\export fn start() u8 {
        \\    var box: Box = .{ .state = .empty };
        \\    set(&box);
        \\    return box.state.active.bytes[0];
        \\}
    ;
    try tests.checkSource(&s, head ++ "const bytes: []const u8 = \"*\";" ++ tail, "start", 42);
    s.gpa.free(try s.compile(head ++ "var buf = [_]u8{42}; const bytes: []const u8 = &buf;" ++ tail, "start"));
}

test "a tagged result initializes a borrowed record in place" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api: Session.Source = .{ .path = "payload.zig", .bytes =
        \\pub const Payload = struct { words: []const u32, valid: bool };
    };
    const head =
        \\const api = @import("payload.zig");
        \\const U = union(enum) { data: api.Payload, empty };
        \\fn wrap(words: []const u32) U {
        \\    return .{ .data = .{ .words = words, .valid = true } };
        \\}
        \\fn read(u: U) u32 {
        \\    switch (u) { .data => |v| return if (v.valid) v.words[1] else 0, .empty => return 1 }
        \\}
    ;
    const local = "var buf = [_]u32{11, 731}; ";
    const ok = head ++ "export fn start() u32 { " ++ local ++ "return read(wrap(&buf)); }";
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = ok }, api }, "start", 731);
    inline for (.{ "wrap(&buf)", ".{ .data = .{ .words = &buf, .valid = true } }" }) |result| {
        const escape = head ++ "fn escape() U { " ++ local ++ "return " ++ result ++ "; } export fn start() u32 { return read(escape()); }";
        s.gpa.free(try s.compileFiles(&.{ .{ .path = "root.zig", .bytes = escape }, api }, "start"));
    }
}

test "a tagged result forwards nested slices through calls, captures and stores" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api: Session.Source = .{ .path = "payload.zig", .bytes =
        \\pub const Inner = struct { bytes: []const u8 };
        \\pub const Payload = struct { inner: Inner };
        \\pub fn make(text: []const u8) Payload { return .{ .inner = .{ .bytes = text } }; }
    };
    const head =
        \\const api = @import("payload.zig");
        \\const U = union(enum) { data: api.Payload, empty };
        \\fn wrap(text: []const u8) U { return .{ .data = api.make(text) }; }
        \\fn read(u: U) u8 { switch (u) { .data => |v| return v.inner.bytes[0], .empty => return 0 } }
    ;
    const tail = "export fn start() u8 { return read(send()); }";
    const local = "var buf = [_]u8{42}; ";
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = head ++ "fn send() U { return wrap(\"*\"); }" ++ tail }, api }, "start", 42);
    inline for (.{
        "fn send() U { " ++ local ++ "return .{ .data = api.make(&buf) }; }",
        "fn send() U { " ++ local ++ "return wrap(&buf); }",
        "fn send() U { " ++ local ++ "const u = wrap(&buf); return u; }",
    }) |body| s.gpa.free(try s.compileFiles(&.{ .{ .path = "root.zig", .bytes = head ++ body ++ tail }, api }, "start"));
    // Both captures forward the static string, so the slice survives the call.
    inline for (.{ "v", "*v" }) |capture| {
        const prefix = head ++ "fn escape(u: U) []const u8 { switch (u) { .data => |" ++ capture ++ "| return pass(v.inner.bytes), .empty => return \"\" } }";
        const result = "fn pass(text: []const u8) []const u8 { return text; } export fn start() u8 { return escape(wrap(\"*\"))[0]; }";
        try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = prefix ++ result }, api }, "start", 42);
        const store = head ++ "fn save(u: U, out: *api.Payload) void { switch (u) { .data => |" ++ capture ++ "| out.* = api.make(v.inner.bytes), .empty => {} } }" ++
            "export fn start() u8 { var out = api.make(\"a\"); save(wrap(\"*\"), &out); return out.inner.bytes[0]; }";
        try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = store }, api }, "start", 42);
    }
}

test "a sibling union's anonymous payload keeps the declared error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Failure = error{NoData, Bad};
        \\const Cursor = struct {
        \\    const Result = union(enum) { frame: usize, end, failure: struct { address: usize, err: Failure } };
        \\    fn next(x: usize) Result {
        \\        if (x == 0) return .end;
        \\        return .{ .failure = .{ .address = x, .err =
    ;
    const tail =
        \\        } };
        \\    }
        \\};
        \\fn check(x: usize) usize {
        \\    switch (Cursor.next(x)) {
        \\        .frame => |n| return n,
        \\        .end => return 0,
        \\        .failure => |v| return switch (v.err) { error.NoData => 1, error.Bad => v.address },
        \\    }
        \\}
        \\export fn start() usize { return check(42) + check(0); }
    ;
    try tests.checkSource(&s, head ++ "error.Bad" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "error.NoData" ++ tail, "start", 1);
    inline for (.{ "null", "error.Other" }) |invalid| {
        try testing.expectError(error.TypeMismatch, s.compile(head ++ invalid ++ tail, "start"));
    }
}

test "a local tagged array snapshots recursive records and checks the slice element declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api: Session.Source = .{ .path = "api.zig", .bytes =
        \\const list = @import("list.zig");
        \\pub const Value = union(enum) { number: u8, list: List, empty };
        \\pub const List = list.Box(Value);
        \\pub const Other = union(enum) { number: u8, list: List, empty };
    };
    const list: Session.Source = .{ .path = "list.zig", .bytes =
        \\const Mode = enum { a, b };
        \\pub fn Box(comptime T: type) type { return Storage(T, null); }
        \\fn Storage(comptime T: type, comptime N: ?Mode) type {
        \\    return struct {
        \\        pub const Size = N;
        \\        items: []T,
        \\        pub fn make(items: []T) @This() { return .{ .items = items }; }
        \\    };
        \\}
    };
    const head =
        \\const Value = @import("api.zig").Value;
        \\const List = @import("api.zig").List;
        \\export fn start() u8 {
        \\    var items = [_]
    ;
    const tail =
        \\{ .empty, .{ .number = 21 } };
        \\    var list = List.make(&items);
        \\    const a = [_]Value{ .empty, .{ .list = List.make(&items) }, .{ .list = list } };
        \\    var other = [_]Value{ .empty, .{ .number = 1 } };
        \\    list = List.make(&other);
        \\    return a[1].list.items[1].number + a[2].list.items[1].number;
        \\}
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = head ++ "Value" ++ tail }, api, list }, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ .{ .path = "root.zig", .bytes = head ++ "@import(\"api.zig\").Other" ++ tail }, api, list }, "start"));
}

test "a local tagged array keeps a constructor's slice borrow in its frame" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api: Session.Source = .{ .path = "api.zig", .bytes =
        \\pub const Inner = struct { bytes: []const u8 };
        \\pub const Payload = struct { inner: Inner };
        \\pub fn make(text: []const u8) Payload { return .{ .inner = .{ .bytes = text } }; }
        \\pub const U = union(enum) { data: Payload, other: *const u8, empty };
    };
    const head = "const api = @import(\"api.zig\"); const U = api.U; ";
    const body =
        \\    var buf = [_]u8{17};
        \\    const a = [_]U{ .empty, .{ .data = api.make(&buf) } };
        \\    buf[0] = 42;
        \\    return a[1].data.inner.bytes
    ;
    const local = head ++ "export fn start() u8 {" ++ body ++ "[0]; }";
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = local }, api }, "start", 42);
    const escape = head ++ "fn escape() []const u8 {" ++ body ++ "; } export fn start() u8 { return escape()[0]; }";
    s.gpa.free(try s.compileFiles(&.{ .{ .path = "root.zig", .bytes = escape }, api }, "start"));
}

test "an inline tagged constructor can forward static or local bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api =
        \\pub const Inner = struct { bytes: []const u8 };
        \\pub const Payload = struct { inner: Inner };
        \\pub fn make(text: []const u8) Payload {
    ;
    const head =
        \\const api = @import("payload.zig");
        \\const U = union(enum) {
        \\    data: api.Payload, other: *const u8, empty,
        \\    inline fn send(x: u8) U {
        \\        var buf = [_]u8{x};
        \\        return .{ .data = api.make(&buf) };
        \\    }
        \\};
    ;
    const local = "var u: U = .send(42); _ = &u; ";
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = head ++ "export fn start() u8 { " ++ local ++ "return u.data.inner.bytes[0]; }" },
        .{ .path = "payload.zig", .bytes = api ++
            \\    if (text[0] == 42) return .{ .inner = .{ .bytes = "*" } };
            \\    return .{ .inner = .{ .bytes = "?" } };
            \\}
        },
    }, "start", 42);
    const borrowed: Session.Source = .{ .path = "payload.zig", .bytes = api ++ "return .{ .inner = .{ .bytes = text } }; }" };
    inline for (.{ "return U.send(42);", "const u = U.send(42); return u;" }) |body| {
        const src = head ++ "fn escape() U { " ++ body ++ " } export fn start() u8 { return escape().data.inner.bytes[0]; }";
        s.gpa.free(try s.compileFiles(&.{ .{ .path = "root.zig", .bytes = src }, borrowed }, "start"));
    }
    const src = head ++ "fn escape() []const u8 { " ++ local ++ "switch (u) { .data => |v| return v.inner.bytes, else => return \"\" } } export fn start() u8 { return escape()[0]; }";
    s.gpa.free(try s.compileFiles(&.{ .{ .path = "root.zig", .bytes = src }, borrowed }, "start"));
}

test "a tagged result preserves the selected pointer's pointee and ABI" {
    var session = Session.init(gpa);
    defer session.deinit();
    const source =
        \\const Types = struct { const Item = struct { value: u32 }; };
        \\const Ptr = if (Types.Item == noreturn) noreturn else *const Types.Item;
        \\const U = union(enum) { empty, item: Ptr };
        \\fn wrap(x: *const Types.Item) U { return .{ .item = x }; }
        \\export fn start() u32 {
        \\    const x = Types.Item{ .value = 42 };
        \\    const u = wrap(&x);
        \\    if (@sizeOf(U) != 16 or @alignOf(U) != 8) return 1;
        \\    return switch (u) { .item => |p| p.value, .empty => 0 };
        \\}
    ;
    try tests.checkSource(&session, source, "start", 42);
}

test "a fallible tagged result borrows the exact const array" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head = "const Form = union(enum) { data: *const [";
    const body =
        \\]u8, other: u64 };
        \\fn take(p: *[16]u8) error{Bad}!*[16]u8 {
        \\    if (p[0] == 0) return error.Bad;
        \\    return p;
        \\}
        \\fn parse(p: *[16]u8) error{Bad}!Form {
        \\    return .{ .data = try take(p) };
        \\}
        \\export fn start() u8 {
        \\    var a: [16]u8 = @splat(7);
        \\    const form = parse(&a) catch return 0;
    ;
    const read = "a[15] = 35; return form.data[0] + form.data[15]; }";
    try tests.checkSource(&session, head ++ "16" ++ body ++ read, "start", 42);
    try testing.expectError(error.TypeMismatch, session.begin(head ++ "17" ++ body ++ read, "start"));
    try testing.expectError(error.UnsupportedBody, session.begin(head ++ "16" ++ body ++ "form.data[0] = 2; return a[0]; }", "start"));
}

test "a union method returns a view of the reader's backing bytes" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const Form = union(enum) {
        \\    num: u64, str: [:0]const u8, ptr: *const [16]u8,
        \\    fn text(v: Form) ![:0]const u8 {
        \\        switch (v) { .str => |s| return s, else => return error.Bad }
        \\    }
        \\};
        \\const Reader = struct { data: []const u8 };
        \\fn make(r: *Reader) !Form { return .{ .str = r.data[0..2 :0] }; }
        \\fn read() ![:0]const u8 {
    ;
    const tail =
        \\    const v = try make(&r);
        \\    return try v.text();
        \\}
        \\export fn start() u8 {
        \\    const s = read() catch return 202;
        \\    return s[1];
        \\}
    ;
    try tests.checkSource(&session, head ++ "var r = Reader{ .data = \"aZ\\x00\" };" ++ tail, "start", 90);
    session.gpa.free(try session.compile(head ++ "var buf = [_]u8{ 1, 2, 0 }; var r = Reader{ .data = &buf };" ++ tail, "start"));
}

test "a tagged byte slice requires and preserves its zero sentinel" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const Form = union(enum) { string: [:0]const u8, other: u64 };
        \\fn take(bytes: []u8, comptime end: u8) error{Short}![:end]u8 {
        \\    if (bytes.len == 0) return error.Short;
        \\    return bytes[0 .. bytes.len - 1 :end];
        \\}
        \\fn parse(bytes: []u8) error{Short}!Form {
        \\    return .{ .string =
    ;
    const tail =
        \\    };
        \\}
        \\fn read(p: [:0]const u8) u8 { return p[0] + p[1] + p[p.len]; }
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 4, 7, 0 };
        \\    const form = parse(&bytes) catch return 0;
        \\    bytes[0] = 35;
        \\    return read(form.string);
        \\}
    ;
    try tests.checkSource(&session, head ++ "try take(bytes, 0)" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, session.begin(head ++ "try take(bytes, 1)" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, session.begin(head ++ "bytes" ++ tail, "start"));
}

test "tagged pointer payloads preserve access through a returned union" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head = "const U = union(enum) { ptr: *u32, empty };";
    const wrap = "fn wrap(x: *u32) U { return .{ .ptr = x }; }";
    const body =
        \\export fn start() u32 {
        \\    var x: u32 = 39;
        \\    const u = wrap(&x);
        \\    const p = u.ptr;
        \\    p.* += 3;
        \\    return x;
        \\}
    ;
    try tests.checkSource(&session, head ++ wrap ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, session.begin("const U = union(enum) { ptr: *const u32, empty };" ++ wrap ++ body, "start"));
    inline for (.{ "const", "volatile", "allowzero", "align(1)" }) |qualifier| {
        try testing.expectError(error.TypeMismatch, session.begin(head ++ "fn wrap(x: *" ++ qualifier ++ " u32) U { return .{ .ptr = x }; }" ++ body, "start"));
    }
    const leak =
        \\fn leak() U { var x: u32 = 39; return wrap(&x); }
        \\export fn start() u32 { const u = leak(); return u.ptr.*; }
    ;
    session.gpa.free(try session.compile(head ++ wrap ++ leak, "start"));
}

test "noreturn keeps its tag without payload storage in a fallible union result" {
    var session = Session.init(gpa);
    defer session.deinit();
    const body =
        \\const R = struct { prefix: u64, mode: Mode };
        \\fn get() error{Denied}!Mode { return .on; }
        \\fn read(comptime T: type, m: Mode) T {
        \\    if (m != .on) return 0;
        \\    return 40 + @as(u8, @backingInt(m));
        \\}
        \\export fn start() u8 {
        \\    const mode = get() catch return 9;
        \\    const r = R{ .prefix = 99, .mode = mode };
        \\    return read(u8, r.mode);
        \\}
    ;
    const small = "const Mode = union(enum) { off, impossible: noreturn, on };\n" ++ body;
    const wide = "const Mode = union(enum) { on, impossible: u64, off };\n" ++ body;
    try tests.checkSource(&session, small, "start", 42);
    try tests.checkSource(&session, wide, "start", 40);
    try testing.expectEqual(0, session.committed.?.reused);
    try tests.checkSource(&session, wide, "start", 40);
    try testing.expectEqual(2, session.committed.?.reused);
}

test "nested union parameters resolve qualified record aliases in the declaring file" {
    var session = Session.init(gpa);
    defer session.deinit();
    const root =
        \\const api = @import("api.zig");
        \\fn read(choice: api.Options.Choice) u8 {
        \\    return switch (choice) { .none => 7, .item => |item| item.n };
        \\}
        \\export fn start() u8 {
        \\    return read(.none) + read(api.Options.Choice{ .item = .{ .n = 35 } });
        \\}
    ;
    const api =
        \\const types = @import("types.zig");
        \\const Item = types.Data.Item;
        \\pub const Options = struct {
        \\    choice: Choice = .none,
        \\    pub const Choice = union(enum) { none, item: Item };
        \\};
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = api },
        .{ .path = "other.zig", .bytes = api },
        .{ .path = "types.zig", .bytes = "pub const Data = struct { pub const Item = struct { n: u8 }; };" },
    };
    try tests.checkFiles(&session, &files, "start", 42);
    files[0].bytes =
        \\const api = @import("api.zig");
        \\fn read(choice: api.Options.Choice) u8 {
        \\    return switch (choice) { .none => 7, .item => |item| item.n };
        \\}
        \\export fn start() u8 {
        \\    var options: api.Options = .{};
        \\    const a = read(options.choice);
        \\    options.choice = .{ .item = .{ .n = 35 } };
        \\    const saved = options.choice;
        \\    options.choice = .none;
        \\    return a + read(saved);
        \\}
    ;
    try tests.checkFiles(&session, &files, "start", 42);
    files[0].bytes =
        \\const api = @import("api.zig");
        \\fn read(choice: api.Options.Choice, first: bool) u8 {
        \\    again: switch (choice) {
        \\        .none => continue :again if (first) .{ .item = .{ .n = 34 } } else .{ .item = .{ .n = 1 } },
        \\        .item => |item| {
        \\            if (item.n == 8) continue :again .{ .item = .{ .n = 7 } };
        \\            const n = item.n;
        \\            return n;
        \\        },
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var options: api.Options = .{};
        \\    const a = read(options.choice, true);
        \\    const b = read(options.choice, false);
        \\    options.choice = .{ .item = .{ .n = 8 } };
        \\    return a + b + read(options.choice, true);
        \\}
    ;
    try tests.checkFiles(&session, &files, "start", 42);
    files[0].bytes =
        \\const api = @import("api.zig");
        \\const other = @import("other.zig");
        \\fn read(choice: api.Options.Choice) u8 { return choice.item.n; }
        \\export fn start() u8 { return read(other.Options.Choice{ .item = .{ .n = 35 } }); }
    ;
    try testing.expectError(error.TypeMismatch, session.beginFiles(&files, "start"));
}

test "imported union literal with an explicit tag type" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkFiles(&session, &.{
        .{ .path = "root.zig", .bytes =
        \\const Item = @import("item.zig").Item;
        \\export fn start() u8 {
        \\    const item = Item{ .b = 42 };
        \\    return item.b;
        \\}
        },
        .{ .path = "item.zig", .bytes =
        \\pub const Tag = enum { a, b };
        \\pub const Item = union(Tag) { a: u32, b: u8 };
        },
    }, "start", 42);
}

test "imported union argument accepts a contextual empty record payload" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkFiles(&session, &.{
        .{ .path = "root.zig", .bytes =
        \\const Node = @import("node.zig").Node;
        \\fn check(n: Node) u8 { return switch (n) { .a => 0, .b => 42 }; }
        \\export fn start() u8 { return check(.{ .b = .{} }); }
        },
        .{ .path = "node.zig", .bytes =
        \\pub const Empty = struct {};
        \\pub const Tag = enum { a, b };
        \\pub const Node = union(Tag) { a: u32, b: Empty };
        },
    }, "start", 42);
}

test "imported union storage resolves record payloads outside the caller's ZIR" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkFiles(&session, &.{
        .{ .path = "root.zig", .bytes =
        \\const U = @import("api.zig").U;
        \\export fn start() u32 {
        \\    var u = U{ .item = .{ .n = 42 } };
        \\    _ = &u;
        \\    return u.item.n;
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\pub const U = union(enum) { other: Other, item: Item };
        \\const Other = struct { bytes: [16]u8 = .{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 } };
        \\const Item = struct { n: u32 };
        },
    }, "start", 42);
}

test "pointer reflection retains captured optional child identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn alignment(T: type) u8 { return @alignOf(T); }
        \\fn matches(P: type, Expected: type) bool {
        \\    const T = @typeInfo(@typeInfo(P).optional.child).pointer.child;
        \\    if (alignment(T) != 8) return false;
        \\    for (@typeInfo(T).@"struct".field_types) |Field| {
        \\        const Opt = @typeInfo(Field).pointer.child;
        \\        if (@typeInfo(@typeInfo(Opt).optional.child).pointer.child != Expected) return false;
        \\    }
        \\    return true;
        \\}
        \\export fn start() u8 {
        \\    const A = struct { n: u8 };
        \\    const B = struct { n: u8 };
        \\    const Box = struct { ptr: *const ?*const A };
        \\    if (comptime matches(?*Box, B)) return 1;
        \\    return if (comptime matches(?*Box, A)) 42 else 2;
        \\}
    , "start", 42);
}

test "missing defaults check the captured optional pointer type, not its layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    // Reflect both the declaration and the materialized record.
    inline for (.{
        .{ "fn check(P: type) u8 { const T = @typeInfo(@typeInfo(P).optional.child).pointer.child;", "return check(?*Box); }" },
        .{ "fn check(b: anytype) u8 { const T = @TypeOf(b);", "const b: Box = undefined; return check(b); }" },
    }) |path| {
        const prefix = path[0] ++
            \\    const info = @typeInfo(T).@"struct";
            \\    const F = info.field_types[0];
            \\    if (F != info.field_types[1]) return 1;
            \\    if (F == info.field_types[2]) return 2;
            \\    if (F == info.field_types[3]) return 3;
            \\    if (info.field_attrs[0].defaultValue(info.field_types[
        ;
        const suffix =
            \\])) |_| return 4;
            \\    if (info.field_attrs[3].defaultValue(info.field_types[3])) |_| return 5;
            \\    return 42;
            \\}
            \\export fn start() u8 {
            \\    const A = struct { n: u8 };
            \\    const B = struct { n: u8 };
            \\    const Box = struct { a: *const ?*const A, b: *const ?*const A, c: *const ?*const B, d: *const ?*const []const u8 };
        ++ path[1];
        try tests.checkSource(&s, prefix ++ "1" ++ suffix, "start", 42);
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "2" ++ suffix, "start"));
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "3" ++ suffix, "start"));
    }
}

test "nested tagged union layout follows imported payload edits" {
    var session = Session.init(gpa);
    defer session.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Choice = @import("api.zig").Choice;
        \\fn width(T: type) u8 { return @sizeOf(T); }
        \\export fn start() u8 { return width(Choice); }
        },
        .{ .path = "api.zig", .bytes =
        \\const data = @import("data.zig");
        \\pub const Choice = union(enum) { empty, inner: union(enum) { none, item: data.Item } };
        },
        .{ .path = "data.zig", .bytes = "pub const Item = struct { n: u32, pub fn get() u8 { return 1; } };" },
    };
    try tests.checkFiles(&session, &files, "start", 12);
    files[2].bytes = "pub const Item = struct { n: u64, pub fn get() u8 { return 1; } };";
    try tests.checkFiles(&session, &files, "start", 24);
}

test "imported union type arguments use the declaring file for payload layouts" {
    var session = Session.init(gpa);
    defer session.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn width(comptime T: type) u8 { return @sizeOf(T); }
        \\export fn start() u8 { return width(api.Choice); }
        },
        .{ .path = "api.zig", .bytes =
        \\const Self = @This();
        \\const Item = @import("data.zig").Item;
        \\n: u8,
        \\pub const Choice = union(enum) { item: Item, self: Self };
        },
        .{ .path = "data.zig", .bytes = "pub const Item = struct { n: u32 };" },
    };
    try tests.checkFiles(&session, &files, "start", 8);
    files[2].bytes = "pub const Item = struct { n: u64 };";
    try tests.checkFiles(&session, &files, "start", 16);
}

test "a qualified union payload keeps its nominal identity across imports" {
    var session = Session.init(gpa);
    defer session.deinit();
    const inner =
        \\pub const Inner = union(enum) { small: u8, big: u32 };
        \\pub fn make(x: u8) Inner { return .{ .small = x }; }
    ;
    const root =
        \\const api = @import("outer.zig");
        \\fn read(choice: api.Choice) u8 { return switch (choice) { .item => |i| i.small, .self => |s| s.n }; }
        \\export fn start() u8 {
        \\    const v = inner.make(35);
        \\    return read(.{ .item = v }) + read(.{ .self = .{ .n = 7 } });
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = "const inner = @import(\"inner.zig\");\n" ++ root },
        .{ .path = "outer.zig", .bytes =
        \\const Self = @This();
        \\const Item = @import("inner.zig").Inner;
        \\n: u8,
        \\pub const Choice = union(enum) { item: Item, self: Self };
        },
        .{ .path = "inner.zig", .bytes = inner },
        .{ .path = "other.zig", .bytes = inner },
    };
    try tests.checkFiles(&session, &files, "start", 42);
    files[0].bytes = "const inner = @import(\"other.zig\");\n" ++ root;
    try testing.expectError(error.TypeMismatch, session.beginFiles(&files, "start"));
    files[0].bytes =
        \\const api = @import("outer.zig");
        \\const inner = @import("inner.zig");
        \\export fn start() u8 {
        \\    var results: [3]api.Choice = undefined;
        \\    const v = inner.make(35);
        \\    results[1] = .{ .item = v };
        \\    results[2] = .{ .self = .{ .n = 7 } };
        \\    return results[1].item.small + results[2].self.n;
        \\}
    ;
    try tests.checkFiles(&session, &files, "start", 42);
    files[0].bytes =
        \\const Inner = @import("inner.zig").Inner;
        \\export fn start() u8 {
        \\    var results: [3]Inner = undefined;
        \\    results[1] = .{ .small = 42 };
        \\    return results[1].small;
        \\}
    ;
    try tests.checkFiles(&session, &files, "start", 42);
    files[0].bytes =
        \\const Inner = @import("inner.zig").Inner;
        \\export fn start() u8 {
        \\    const value: Inner = .{ .small = 42 };
        \\    return value.small;
        \\}
    ;
    try tests.checkFiles(&session, &files, "start", 42);
}

test "an imported union method borrows only its declared receiver" {
    var session = Session.init(gpa);
    defer session.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Choice = @import("choice.zig").Choice;
        \\export fn start() u8 {
        \\    const v: Choice = .{ .small = 39 };
        \\    return v.read(3);
        \\}
        },
        .{ .path = "choice.zig", .bytes =
        \\pub const Choice = union(enum) {
        \\    small: u8,
        \\    big: u32,
        \\    pub fn read(self: *const Choice, extra: u8) u8 {
        \\        return self.small + extra;
        \\    }
        \\};
        },
    };
    try tests.checkFiles(&session, &files, "start", 42);
    files[1].bytes =
        \\const Other = union(enum) { small: u8, big: u32 };
        \\pub const Choice = union(enum) {
        \\    small: u8,
        \\    big: u32,
        \\    pub fn read(self: *const Other, extra: u8) u8 {
        \\        return self.small + extra;
        \\    }
        \\};
    ;
    try testing.expectError(error.TypeMismatch, session.beginFiles(&files, "start"));
}

test "a method result resolves sibling error sets in its imported container" {
    var session = Session.init(gpa);
    defer session.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Choice = @import("choice.zig").Choice;
        \\export fn start() u8 {
        \\    const v: Choice = .{ .small = 39 };
        \\    const n = v.read(false) catch return 0;
        \\    return v.read(true) catch |err| switch (err) {
        \\        error.Empty => n + 3,
        \\        error.Other => 1,
        \\    };
        \\}
        },
        .{ .path = "choice.zig", .bytes =
        \\pub const Choice = union(enum) {
        \\    small: u8,
        \\    big: u32,
        \\    const More = error{Other};
        \\    const Failure = error{Empty} || More;
        \\    pub fn read(self: *const Choice, fail: bool) Failure!u8 {
        \\        if (fail) return error.Empty;
        \\        return self.small;
        \\    }
        \\};
        },
    };
    try tests.checkFiles(&session, &files, "start", 42);
}

test "a qualified layout demand preserves a sibling's fallible record result" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Cache = struct {
        \\    const Entry = struct { line: u32, col: u32 };
        \\    fn find(n: u32) !Entry { return .{ .line = 5, .col = n }; }
        \\};
        \\export fn start() u32 {
        \\    const x: Cache.Entry = .{ .line = 9, .col = 33 };
        \\    const y = Cache.find(x.col) catch return 0;
        \\    return y.col + x.line;
        \\}
    , "start", 42);
}

test "a fallible method returns a record qualified by a sibling union" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Parser = struct {
        \\    const Node = union(enum) {
        \\        end,
        \\        const Slice = struct { len: u8 };
        \\    };
        \\    fn add(n: u8) !Node.Slice { return .{ .len = n }; }
        \\};
        \\export fn start() u8 {
        \\    const s = Parser.add(23) catch return 0;
        \\    return s.len;
        \\}
    , "start", 23);
}

test "nested method qualifies its own parameter through the parent namespace" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Diagnostics = struct {
        \\    const Note = struct {
        \\        value: u8,
        \\        const Options = struct { offset: u8 };
        \\        fn init(options: Note.Options) @This() {
        \\            return .{ .value = options.offset };
        \\        }
        \\    };
        \\};
        \\export fn start() u8 {
        \\    const note = Diagnostics.Note.init(.{ .offset = 42 });
        \\    return note.value;
        \\}
    , "start", 42);
}

test "a method parameter resolves a sibling record in its imported container" {
    var session = Session.init(gpa);
    defer session.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Choice = @import("choice.zig").Choice;
        \\export fn start() u8 {
        \\    const v: Choice = .{ .small = 39 };
        \\    return v.read(.{ .extra = 3 }) catch 0;
        \\}
        },
        .{ .path = "choice.zig", .bytes =
        \\pub const Choice = union(enum) {
        \\    small: u8,
        \\    big: u32,
        \\    pub const Options = struct { extra: u8 };
        \\    const Failure = error{Empty};
        \\    pub fn read(self: *const Choice, options: Options) Failure!u8 {
        \\        if (options.extra == 0) return error.Empty;
        \\        return self.small + options.extra;
        \\    }
        \\};
        },
    };
    try tests.checkFiles(&session, &files, "start", 42);
}

test "a sibling parameter layout resolves qualified and optional enum fields" {
    var session = Session.init(gpa);
    defer session.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Choice = @import("choice.zig").Choice;
        \\export fn start() u8 {
        \\    const v: Choice = .{ .small = 39 };
        \\    return v.read(.{ .only = false, .mode = .dgram }) catch 0;
        \\}
        },
        .{ .path = "choice.zig", .bytes =
        \\const Socket = struct { pub const Mode = enum { stream, dgram }; };
        \\const Protocol = enum { udp, tcp };
        \\pub const Choice = union(enum) {
        \\    small: u8,
        \\    big: u32,
        \\    pub const Options = struct {
        \\        only: ?bool = null,
        \\        allow: bool = false,
        \\        mode: Socket.Mode,
        \\        protocol: ?Protocol = null,
        \\    };
        \\    const Failure = error{Empty};
        \\    pub fn read(self: *const Choice, options: Options) Failure!u8 {
        \\        if (options.mode != .dgram) return error.Empty;
        \\        return self.small + 3;
        \\    }
        \\};
        },
    };
    try tests.checkFiles(&session, &files, "start", 42);
}

test "generic method takes a nested settings record with a captured default" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\fn Page(comptime width: usize) type {
        \\    return struct {
        \\        pub const Settings = struct { label: ?[]const u8 = null, size: usize = width,
    ;
    const tail =
        \\        };
        \\        pub fn read(settings: Settings) usize {
        \\            if (settings.label) |label| return label.len;
        \\            return settings.size;
        \\        }
        \\    };
        \\}
        \\const Small = Page(17);
        \\export fn start() usize { return Small.read(
    ;
    try tests.checkSource(&session, head ++ "border: ?[8]u8 = null," ++ tail ++ ".{}); }", "start", 17);
    try tests.checkSource(&session, head ++ "border: ?[1]u16 = null," ++ tail ++ ".{ .label = \"abc\" }); }", "start", 3);
    try testing.expectError(error.UnsupportedSignature, session.begin(head ++ "border: ?[8]u8 = 42," ++ tail ++ ".{}); }", "start"));
}

test "a sibling options parameter accepts a read-only slice of qualified records" {
    var session = Session.init(gpa);
    defer session.deinit();
    const source =
        \\const Wire = struct {
        \\    const Header = struct { name: []const u8, value: []const u8 };
        \\    const Status = enum(u10) { ok = 200, _ };
        \\};
        \\const Request = struct {
        \\    const Options = struct {
        \\        status: Wire.Status = .ok,
        \\        headers: []const Wire.Header = &.{},
        \\    };
        \\    fn count(options: Options) usize {
        \\        if (options.status != .ok) return 99;
        \\        return options.headers.len;
        \\    }
        \\};
        \\export fn start() usize {
    ;
    try tests.checkSource(&session, source ++ "return Request.count(.{}); }", "start", 0);
    const tail = "{ .{ .name = \"a\", .value = \"b\" } } }); }";
    try tests.checkSource(&session, source ++ "return Request.count(.{ .headers = &." ++ tail, "start", 1);
    try testing.expectError(error.TypeMismatch, session.begin(source ++
        "const Other = struct { name: []const u8, value: []const u8 }; return Request.count(.{ .headers = &[_]Other" ++ tail, "start"));
}

test "a sibling result copies an imported context and tagged address alongside a slice" {
    var session = Session.init(gpa);
    defer session.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Info = @import("info.zig").Info;
        \\const Stream = struct {
        \\    const Output = struct {
        \\        info: Info,
        \\        data: []u8,
        \\        err: ?Error = null,
        \\        const Error = error{Failed};
        \\    };
        \\    fn make(info: Info, data: []u8) Output {
        \\        return .{ .info = info, .data = data };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 5, 9 };
        \\    const result = Stream.make(.{ .context = null, .address = .{ .port = 33 } }, &bytes);
        \\    if (result.info.context != null or result.err != null) return 1;
        \\    return result.data[1] + result.info.address.port;
        \\}
        },
        .{ .path = "info.zig", .bytes =
        \\const Endpoint = struct { bytes: [4]u8, port: u16 };
        \\const Address = union(enum) { port: u8, endpoint: Endpoint };
        \\pub const Info = struct { context: ?*anyopaque, address: Address };
        },
    };
    try tests.checkFiles(&session, &files, "start", 42);
}

test "a fallible sibling result copies a partially filled array of imported records" {
    var session = Session.init(gpa);
    defer session.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Items = @import("items.zig");
        \\const Module = struct {
        \\    const Batch = struct { buf: [2]Items.Item, len: usize };
        \\    fn load(n: usize) error{Empty}!Batch {
        \\        if (n == 0) return error.Empty;
        \\        var batch: Batch = .{ .buf = undefined, .len = n };
        \\        batch.buf[0] = .{ .x = 41 };
        \\        return batch;
        \\    }
        \\    fn read(n: usize) usize {
        \\        const b = load(n) catch return 7;
        \\        return b.buf[0].x + b.len;
        \\    }
        \\};
        \\export fn start() usize { return Module.read(1) + Module.read(0); }
        },
        .{ .path = "items.zig", .bytes = "pub const Item = struct { x: usize };" },
    };
    try tests.checkFiles(&session, &files, "start", 49);
    files[1].bytes = "pub const Item = struct { x: usize, bytes: []const u8 = undefined };";
    try tests.checkFiles(&session, &files, "start", 49);
    files[1].bytes = "pub const Item = struct { x: usize, bytes: []const u8 };";
    try testing.expectError(error.MissingMember, session.beginFiles(&files, "start"));
}

test "a fallible record return preserves inline union storage and undefined elements" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const Item = @import("item.zig").Item;
        \\const Table = struct { rows: [3]Item, n: usize, buf: [19]u8 };
        \\fn make() !Table {
    ;
    const tail =
        \\    t.buf[18] = 13;
        \\    return t;
        \\}
        \\fn read() usize {
        \\    const t = make() catch unreachable;
    ;
    const empty = head ++ "var t: Table = .{ .rows = undefined, .buf = undefined, .n = 2 };" ++ tail;
    const filled = head ++ "var t = Table{ .rows = .{ .{ .n = 4 }, .{ .n = 71 }, .{ .n = 6 } }, .buf = undefined, .n = 2 };" ++ tail;
    const run = "export fn start() usize { return read(); }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = empty ++ "return t.buf[18] + t.n; }" ++ run },
        .{ .path = "item.zig", .bytes = "pub const Item = union(enum) { n: u32, big: u64 };" },
    };
    try tests.checkFiles(&session, &files, "start", 15);
    files[0].bytes = empty ++ "return t.rows[1].n + t.n; } export fn start() usize { return comptime read(); }";
    try testing.expectError(error.Uninitialized, session.beginFiles(&files, "start"));
    files[0].bytes = filled ++ "return t.rows[1].n + t.buf[18] + t.n; }" ++ run;
    try tests.checkFiles(&session, &files, "start", 86);
}

test "a fallible inferred constructor writes the selected union element only on success" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const Item = @import("item.zig").Item;
        \\const Table = struct { rows: [3]Item, n: usize };
        \\fn put(t: *
    ;
    const body =
        \\Table, n: u32) !void { t.rows[t.n] = try .resolve(n); }
        \\export fn start() u32 {
        \\    var t: Table = .{ .rows = undefined, .n = 0 };
        \\    put(&t, 8) catch return 1;
        \\    put(&t, 0) catch {};
        \\    t.n =
    ;
    const tail =
        \\    put(&t, 34) catch return 2;
        \\    return t.rows[0].n + t.rows[2].n;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ body ++ "2;" ++ tail },
        .{ .path = "item.zig", .bytes =
        \\pub const Item = union(enum) {
        \\    n: u32, big: u64,
        \\    pub fn resolve(n: u32) !Item {
        \\        if (n == 0) return error.Bad;
        \\        return .{ .n = n };
        \\    }
        \\};
        },
    };
    try tests.checkFiles(&session, &files, "start", 42);
    files[0].bytes = head ++ body ++ "3;" ++ tail;
    try tests.checkFiles(&session, &files, "start", error.OutOfBounds);
    files[0].bytes = head ++ "const " ++ body ++ "2;" ++ tail;
    try testing.expectError(error.TypeMismatch, session.beginFiles(&files, "start"));
}

test "a returned slice of inline union elements borrows the table" {
    var session = Session.init(gpa);
    defer session.deinit();
    const table =
        \\const Inner = @import("inner.zig").Inner;
        \\const Table = struct {
        \\    rows: [3]Inner,
        \\    n: usize,
        \\    fn items(t: *const Table) []const Inner { return t.rows[0..t.n]; }
        \\};
        \\
    ;
    const init = "const t = Table{ .rows = .{ .{ .small = 5 }, .{ .small = 37 }, .{ .small = 6 } }, .n = 2 };";
    const read =
        \\fn read(t: *const Table) u8 {
        \\    var sum: u8 = 0;
        \\    for (t.items()) |*item| {
        \\        const v = item.*;
        \\        sum += v.small;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 {
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = table ++ read ++ init ++ "return read(&t); }" },
        .{ .path = "inner.zig", .bytes = "pub const Inner = union(enum) { small: u8, big: u32 };" },
    };
    try tests.checkFiles(&session, &files, "start", 42);
    const select = table ++
        \\fn get(p: *const Inner) u8 { const v = p.*; return v.small; }
        \\fn change(p: *Inner) u8 { const v = p.*; return v.small; }
        \\fn pick(t: *const Table, ids: []const u8) u8 {
        \\    var sum: u8 = 0;
        \\    for (ids) |id| {
        \\        const selected = for (t.items()) |*item| {
        \\            if (get(item) == id) break item;
        \\        } else { continue; };
        \\        sum +=
    ;
    const tail = "(selected); } return sum; } export fn start() u8 {" ++ init ++ "return pick(&t, \"\\x25\\x25\\x06\"); }";
    files[0].bytes = select ++ "get" ++ tail;
    try tests.checkFiles(&session, &files, "start", 74);
    files[0].bytes = select ++ "change" ++ tail;
    try testing.expectError(error.TypeMismatch, session.beginFiles(&files, "start"));
    files[0].bytes = table ++ "fn escape() []const Inner {" ++ init ++ "return t.items(); } export fn start() usize { return escape().len; }";
    session.gpa.free(try session.compileFiles(&files, "start"));
    const local =
        \\    var rows: [3]Inner = undefined;
        \\    rows[1] = .{ .small = 11 };
        \\    const local = rows[1..n];
        \\
    ;
    const join =
        \\    const chosen = if (first) local else t.items();
        \\    var sum: u8 = 0;
        \\    for (chosen) |*item| {
        \\        const v = item.*;
        \\        sum += v.small;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 {
    ;
    files[0].bytes = table ++ "fn read(t: *const Table, first: bool, n: usize) u8 {" ++ local ++ join ++ init ++ "return read(&t, true, 2) + read(&t, false, 2); }";
    try tests.checkFiles(&session, &files, "start", 53);
    files[0].bytes = table ++ "fn escape(t: *const Table, first: bool, n: usize) []const Inner {" ++ local ++
        "const chosen = if (first) t.items() else local; return chosen; } export fn start() usize {" ++ init ++ "return escape(&t, false, 2).len; }";
    session.gpa.free(try session.compileFiles(&files, "start"));
}

test "a captured union parameter and a slice of that union share the same declared payloads" {
    var session = Session.init(gpa);
    defer session.deinit();
    const outer =
        \\const Self = @This();
        \\const Item = @import("inner.zig").Inner;
        \\n: u8,
        \\pub const Choice = union(enum) { item: Item, self: Self };
    ;
    const head =
        \\const api = @import("outer.zig");
        \\const inner = @import("inner.zig");
        \\fn Queue(T: type) type {
        \\    return struct {
        \\        n: u8,
        \\        fn putOne(q: *@This(), item: T) void { q.put(&.{item}); }
        \\        fn put(q: *@This(), items: []const T) void { q.n = items[0].item.small; }
        \\    };
        \\}
        \\fn lookup(q: *Queue(api.Choice)) void {
        \\    const v = inner.make(35);
        \\    q.putOne(.{ .item = v });
        \\    var results: [3]
    ;
    const tail =
        \\.Choice = undefined;
        \\    results[1] = .{ .item = v };
        \\    q.put(results[1..2]);
        \\}
        \\const Table = struct { cb: *const fn (*Queue(api.Choice)) void };
        \\export fn start() u8 { const table = Table{ .cb = lookup }; _ = table; return 37; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "api" ++ tail },
        .{ .path = "outer.zig", .bytes = outer },
        .{ .path = "other.zig", .bytes = outer },
        .{ .path = "inner.zig", .bytes =
        \\pub const Inner = union(enum) { small: u8, big: u32 };
        \\pub fn make(x: u8) Inner { return .{ .small = x }; }
        },
    };
    try tests.checkFiles(&session, &files, "start", 37);
    files[0].bytes = head ++ "@import(\"other.zig\")" ++ tail;
    try testing.expectError(error.TypeMismatch, session.beginFiles(&files, "start"));
}

test "imported union parameters carry fixed byte arrays" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkFiles(&session, &.{
        .{ .path = "root.zig", .bytes =
        \\const Item = @import("item.zig").Item;
        \\fn read(item: Item) u8 {
        \\    return switch (item) { .pair => |p| p[1], else => 0 };
        \\}
        \\export fn start() u8 { return read(Item{ .pair = "A*".* }); }
        },
        .{ .path = "item.zig", .bytes = "pub const Item = union(enum) { empty, pair: [2]u8, text: []const u8 };" },
    }, "start", 42);
}

test "qualified tagged union parameters follow the defining file across redirects" {
    var session = Session.init(gpa);
    defer session.deinit();
    const source = "const enabled = false; pub const Mode = union(enum) { off, on, other: Extra, const Extra = if (!enabled) noreturn else u8; };";
    const alias = "pub const Device = @import(\"a.zig\");";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn read(comptime T: type, m: lib.Device.Mode) T { return @import("api.zig").get(m); }
        \\export fn start() u8 { return read(u8, .on); }
        },
        .{ .path = "api.zig", .bytes =
        \\const Device = @import("a.zig");
        \\pub fn get(m: Device.Mode) u8 { return @backingInt(m); }
        },
        .{ .path = "lib.zig", .bytes = alias },
        .{ .path = "a.zig", .bytes = source },
        .{ .path = "b.zig", .bytes = source },
    };
    try tests.checkFiles(&session, &files, "start", 1);
    files[2].bytes = "pub const Device = @import(\"b.zig\");";
    try testing.expectError(error.TypeMismatch, session.beginFiles(&files, "start"));
    files[2].bytes = alias;
    files[3].bytes = "pub const Mode = union(enum) { on, off };";
    try tests.checkFiles(&session, &files, "start", 0);
}

test "qualified union switch labels use the declared enum in expanded calls" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head = reflect_tag ++
        \\const U = union(enum(i8)) { a = 1, b: u8 = -7 };
        \\const Other = enum(i8) { a = 1, b = -7 };
        \\fn read(u: U) u8 {
        \\    if (@backingInt(@as(Tag(U), u)) != -7) return 0;
        \\    return switch (u) {
    ;
    const tail =
        \\.a => 0, U.b => |v| v };
        \\}
        \\export fn start() u8 { return read(U{ .b = 23 }); }
    ;
    try tests.checkSource(&session, head ++ "U" ++ tail, "start", 23);
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "Other" ++ tail, "start"));
    try tests.checkSource(&session,
        \\const E = enum(u128) { a = 0xffffffffffffffffffffffffffffffff, b = 0xffffffffffffffff };
        \\const U = union(E) { a: u8, b: u8 };
        \\export fn start() u8 {
        \\    const u = U{ .a = 42 };
        \\    if (@backingInt(u) != @backingInt(E.a)) return 0;
        \\    return switch (u) { E.a => |v| v, E.b => 1 };
        \\}
    , "start", 42);
}

test "unionInit through an alias replaces both payload and tag" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\export fn start() u8 {
        \\    const U = union(enum) { small: u8, big: u16 };
    ;
    const tail =
        \\    const p = &u;
        \\    p.* = @unionInit(U, "big", 513);
        \\    if (u != .big or u.big != 513) return 1;
        \\    p.* = @unionInit(U, "small", 37);
        \\    if (u != .small) return 2;
        \\    return u.small;
        \\}
    ;
    try tests.checkSource(&session, head ++ "var u: U = undefined;" ++ tail, "start", 37);
    try tests.checkSource(&session, head ++ "var u = U{ .small = 9 };" ++ tail, "start", 37);
}

test "ordinary union method mutates the receiver slot" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() u8 {
        \\    const U = union {
        \\        x: u8, y: u16,
        \\        fn set(self: *@This()) void { self.* = @unionInit(@This(), "x", 53); }
        \\    };
        \\    var u = U{ .y = 259 };
        \\    u.set();
        \\    return u.x;
        \\}
    , "start", 53);
}

test "qualified ordinary union result snapshots the safety tag and payload" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const Node = struct { const Data = union { small: u8, wide: u64 }; };
        \\fn get(x: u8) Node.Data {
        \\    var data: [2]Node.Data = undefined;
        \\    data[1] = .{ .small = x };
        \\    return data[1];
        \\}
        \\export fn start() u8 {
        \\    const a = get(43);
        \\    const b = get(9);
        \\    if (b.small != 9) return 0;
    ;
    try tests.checkSource(&session, head ++ "return a.small; }", "start", 43);
    try tests.checkSource(&session, head ++ "return @intCast(a.wide); }", "start", error.ReachedUnreachable);
}

test "local sibling ordinary union return uses its declared field type" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const U = union { x: u8, y: f64 };
        \\        fn make() U { return .{ .y = 8.75 }; }
        \\        fn check() bool { const v = make(); return v.y == 8.75; }
        \\    };
        \\    return if (S.check() and comptime S.check()) 71 else 3;
        \\}
    , "start", 71);
}

test "temporary union method receives the selected tag and runtime payload" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() u8 {
        \\    const U = union(enum) {
        \\        a: u8, b: u8,
        \\        fn get(self: @This()) u8 { return if (self == .b) self.b else 7; }
        \\    };
        \\    var x: u8 = 32;
        \\    _ = &x;
        \\    return (U{ .a = x }).get() + (U{ .b = x }).get();
        \\}
    , "start", 39);
}

test "unionInit in a nested callback keeps the captured tag and fallible result together" {
    var session = Session.init(gpa);
    defer session.deinit();
    const source =
        \\fn Select(U: type) type {
        \\    return struct {
        \\        const Field = enum { number, done };
        \\        fn run(comptime field: Field, f: anytype, n: u8) u8 {
        \\            const Context = struct {
        \\                fn start(x: u8) u8 {
        \\                    const result = f(x);
        \\                    const elem = @unionInit(U, @tagName(field), result);
        \\                    if (elem == .done) { const done = elem.done; done catch return 2; return 3; }
        \\                    const number = elem.number;
        \\                    return number catch 4;
        \\                }
        \\            };
        \\            return Context.start(n);
        \\        }
        \\    };
        \\}
        \\fn finish(n: u8) error{Closed}!void { if (n == 0) return error.Closed; }
        \\fn count(n: u8) error{Bad}!u8 { if (n == 0) return error.Bad; return n; }
        \\fn other(n: u8) error{Other}!u8 { if (n == 0) return error.Other; return n; }
        \\export fn start() u8 {
        \\    const U = union(enum) { done: error{Closed}!void, number: error{Bad}!u8 };
        \\    const S = Select(U);
    ;
    try tests.checkSource(&session, source ++ "return S.run(.done, finish, 0) + S.run(.done, finish, 1) + S.run(.number, count, 33) + S.run(.number, count, 0); }", "start", 42);
    try testing.expectError(error.TypeMismatch, session.begin(source ++ "return S.run(.number, finish, 1); }", "start"));
    try testing.expectError(error.TypeMismatch, session.begin(source ++ "return S.run(.number, other, 1); }", "start"));
}

test "unionInit gives a struct literal the selected payload type" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const U = union(enum) { none, bad: Detail };
        \\const Detail = struct { index: usize, bytes: []const u8 };
        \\fn make(comptime id: anytype, index: usize, bytes: []const u8) U {
        \\    return @unionInit(U, @tagName(id), .{ .index = index, .bytes = bytes });
        \\}
        \\export fn start() u8 {
        \\    const u = make(.bad, 513, "az");
        \\    if (u.bad.index != 513) return 1;
        \\    const v = @unionInit(U, "bad", .{ .bytes = u.bad.bytes, .index = 1 });
        \\    return v.bad.bytes[v.bad.index];
        \\}
    , "start", 'z');
}

test "unionInit returns a record containing a writable subslice" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const View = union(enum) { range: struct { buf: []u8, n: usize }, empty };
        \\fn view(b: []
    ;
    const tail =
        \\u8) View { return @unionInit(View, "range", .{ .buf = b[1..], .n = b.len - 1 }); }
        \\export fn start() u8 {
        \\    var b = [_]u8{ 3, 40, 1 };
        \\    const v = view(&b);
        \\    v.range.buf[0] += 2;
        \\    return b[1];
        \\}
    ;
    try tests.checkSource(&session, head ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, session.begin(head ++ "const " ++ tail, "start"));
}

test "unionInit resolves slice payloads across runtime and comptime calls" {
    var session = Session.init(gpa);
    defer session.deinit();
    const source =
        \\const E = enum(u8) { a = 42, b = 19 };
        \\const U = union(E) {
        \\    a: []const u16, b: u8,
        \\    const sample = .{ .val = @unionInit(U, @tagName(E.a), &.{ 1, 513, 3 }) };
        \\};
        \\fn read(u: U) u8 {
        \\    if (u.a.len != 3 or u.a[1] != 513) return 0;
        \\    return @backingInt(u);
        \\}
    ;
    try tests.checkSource(&session, source ++ "export fn start() u8 { return read(U.sample.val); }", "start", 42);
    try tests.checkSource(&session, source ++ "export fn start() u8 { return comptime read(U.sample.val); }", "start", 42);
}

test "unionInit resolves a tag projected from an anonymous constant" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const E = enum(i20) { x, y, z = -5, const expected = .{ .val = @as(E, .z), .int = @as(i20, -5) }; };
        \\const U = union(E) { x, y: i32, z, const expected = .{ .val = @unionInit(U, @tagName(E.expected.val), {}), .int = E.expected.int }; };
        \\fn check(u: U) bool { return @backingInt(u) == E.expected.int; }
        \\export fn start() u8 { return if (check(U.expected.val)) 42 else 0; }
    , "start", 42);
}

test "unionInit resolves a comptime tag name independently of its backing integer" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const E = enum(i8) { a = 47, b = -9 };
        \\const U = union(E) { a: u8, b: u8 };
        \\fn check(u: U) bool { return @backingInt(u) == -9 and u.b == 23; }
        \\export fn start() u8 {
        \\    const u = @unionInit(U, @tagName(E.b), 23);
        \\    if (!check(u)) return 1;
        \\    if (@backingInt(@unionInit(U, @tagName(E.a), 11)) != 47) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "unionInit and field share the payload selected by a method on an inline enum capture" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const Kind = enum { left, right };
        \\const E = enum(u8) { a = 19, b = 3, _,
        \\    fn side(x: E) Kind { return switch (x) { .a => .right, .b => .left, else => unreachable }; }
        \\};
        \\const U = union(Kind) { left: struct { n: u8 }, right: struct { n: u16 } };
        \\fn pick(x: E) u16 {
        \\    var u: U = undefined;
        \\    switch (x) {
        \\        inline .a, .b => |tag| {
        \\            u = @unionInit(U, @tagName(tag.side()), .{ .n = @backingInt(tag) });
        \\            const p = &@field(u, @tagName(
    ;
    const tail =
        \\.side()));
        \\            if (tag == .a) {
        \\                if (p != &u.right) return 0;
        \\                p.n += 300;
        \\            } else {
        \\                if (p != &u.left) return 0;
        \\                p.n += 7;
        \\            }
        \\        },
        \\        else => return 0,
        \\    }
        \\    return switch (u) { .left => |p| p.n, .right => |p| p.n + 20 };
        \\}
        \\export fn answer() u8 {
        \\    if (pick(.a) != 339 or pick(.b) != 10 or pick(@enumFromInt(8)) != 0) return 1;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&session, head ++ "tag" ++ tail, "answer", 42);
    try testing.expectError(error.RuntimeArgument, session.compile(head ++ "x" ++ tail, "answer"));
}

test "typed union payloads require the declared type and preserve field order" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const P = struct { x: u8, y: u8 };
        \\const Q = struct { x: u8, y: u8 };
        \\const U = union(enum(u32)) { none = 50, data: P, done = 7 };
        \\export fn start() u8 { const u = U{ .data =
    ;
    const tail =
        \\{ .x = 6, .y = 11 } };
        \\    if (@typeInfo(U).@"union".field_names.len != 3 or @backingInt(u) != 51) return 1;
        \\    return u.data.y;
        \\}
    ;
    try tests.checkSource(&session, head ++ "P" ++ tail, "start", 11);
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "Q" ++ tail, "start"));
}

test "tagged union constructs and projects only the active payload" {
    var session = Session.init(gpa);
    defer session.deinit();
    const prefix =
        \\export fn start() u8 { return read(37); }
        \\fn read(x: u8) u8 {
        \\    const U = union(enum) { dead: noreturn, data: u8, bytes: [17]u8, empty, const n = 5; };
        \\    const v = U{ .data = x };
    ;
    try tests.checkSource(&session, prefix ++ "return v.data + U.n; }", "start", 42);
    try tests.checkSource(&session, prefix ++ "return switch (v) { .data => |n| n, else => 0 }; }", "start", 37);
    try testing.expectError(error.InactiveUnionField, session.compile(prefix ++ "return v.bytes[0]; }", "start"));
    try testing.expectError(error.MissingMember, session.compile(prefix ++ "return v.other; }", "start"));
}

test "typed union member constant projects a slice of nested records" {
    var session = Session.init(gpa);
    defer session.deinit();
    const prefix =
        \\const Catalog = union(enum) {
        \\    items: []const Item,
        \\    other: []const Item,
        \\    const Item = struct { id: u8 };
        \\    const sample: Catalog = .{ .items = &[2]Catalog.Item{ .{ .id = 7 }, .{ .id =
    ;
    const suffix =
        \\    } } };
        \\};
        \\fn second(items: []const Catalog.Item) u8 { return items[1].id; }
        \\export fn start() u8 { return second(Catalog.sample.
    ;
    try tests.checkSource(&session, prefix ++ "31" ++ suffix ++ "items); }", "start", 31);
    try tests.checkSource(&session, prefix ++ "46" ++ suffix ++ "items); }", "start", 46);
    try testing.expectError(error.InactiveUnionField, session.compile(prefix ++ "46" ++ suffix ++ "other); }", "start"));
}

test "constant union projections check every initializer and keep the selected variant" {
    var session = Session.init(gpa);
    defer session.deinit();
    const types =
        \\const U = union(enum) { n: u64, bytes: [9]u8 };
        \\const V = union(enum) { n: u64, bytes: [9]u8 };
        \\const Pair = struct { first: U, second: U };
        \\const x = U{ .n = 73 };
        \\const y = U{ .bytes = @splat(5) };
        \\const z = V{ .n = 44 };
    ;
    const array = "const data = [_]U{ x, y };";
    const result = "const result = @as(anyerror!Pair, Pair{ .second = x, .first = y });";
    const body =
        \\noinline fn read(i: usize) u64 {
        \\    switch (data[i]) {
        \\        U.n => |n| return n,
        \\        U.bytes => |a| return a[8],
        \\    }
        \\}
        \\export fn start() u64 {
        \\    var amount: u64 = 0;
        \\    switch (data[1]) {
        \\        U.bytes => |bytes| amount += bytes[8],
        \\        else => unreachable,
        \\    }
        \\    switch ((result catch unreachable).second) {
        \\        U.n => |n| amount += n,
        \\        else => unreachable,
        \\    }
        \\    return amount + read(0) + read(1);
        \\}
    ;
    try tests.checkSource(&session, types ++ array ++ result ++ body, "start", 156);
    try testing.expectError(error.TypeMismatch, session.compile(types ++ "const data = [_]U{ z, y };" ++ result ++ body, "start"));
    try testing.expectError(error.TypeMismatch, session.compile(types ++ array ++ "const result = @as(anyerror!Pair, Pair{ .second = x, .first = z });" ++ body, "start"));
    const prefix = types ++ array ++ result ++ "export fn start() u64 { return ";
    try testing.expectError(error.InactiveUnionField, session.compile(prefix ++ "data[1].n; }", "start"));
    try testing.expectError(error.InactiveUnionField, session.compile(prefix ++ "(result catch unreachable).first.n; }", "start"));
}

test "typeof a selected field resolves the member in its factory scope" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct {
        \\    left: Cell(5),
        \\    right: Cell(9),
        \\    fn Cell(comptime width: comptime_int) type {
        \\        return struct {
        \\            value: @This().Word,
        \\            const Word = @Int(.unsigned, width);
        \\        };
        \\    }
        \\    fn bits(self: *Pair, comptime side: enum { left, right }) u8 {
        \\        const T = @TypeOf(@field(self, @tagName(side))).Word;
        \\        return @bitSizeOf(T);
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var pair: Pair = undefined;
        \\    return pair.bits(.left) * 10 + pair.bits(.right);
        \\}
    , "start", 59);
}

test "a nested union switch captures a slice of its own records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Table = union(enum) {
        \\    rows: []const Row,
        \\    single: u8,
        \\    const Row = struct { value: u8 };
        \\};
        \\const State = struct { table: Table, index: u8 };
        \\const Pair = struct { left: State, right: State };
        \\fn read(pair: *Pair, comptime side: enum { left, right }) u8 {
        \\    return switch (@field(pair, @tagName(side)).table) {
        \\        .single => |value| value,
        \\        .rows => |rows| rows[@field(pair, @tagName(side)).index].value,
        \\    };
        \\}
        \\fn step(pair: *Pair, comptime side: enum { left, right }) void {
        \\    switch (@field(pair, @tagName(side)).table) {
        \\        .single => {},
        \\        .rows => |rows| {
        \\            const row = rows[@field(pair, @tagName(side)).index];
        \\            @field(pair, @tagName(side)).index = row.value;
        \\        },
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const rows = [_]Table.Row{ .{ .value = 9 }, .{ .value = 35 } };
        \\    var pair = Pair{
        \\        .left = .{ .table = .{ .single = 2 }, .index = 7 },
        \\        .right = .{ .table = .{ .rows = &rows }, .index = 1 },
        \\    };
        \\    if (read(&pair, .left) != 2 or read(&pair, .right) != 35) return 1;
        \\    step(&pair, .left);
        \\    step(&pair, .right);
        \\    return pair.left.index + pair.right.index;
        \\}
    , "start", 42);
}

test "a union pointee switch reads a pointer and borrows the active record in place" {
    const head =
        \\const Payload = struct {
        \\    n: usize,
        \\    fn bump(p: *Payload) void { p.n += 3; }
        \\};
        \\const U = union(enum) {
        \\    ref: *const Payload,
        \\    state: if (true) Payload else noreturn,
        \\    empty,
        \\    fn step(u: *
    ;
    const body =
        \\U) usize {
        \\        switch (u.*) {
        \\            .ref => |p| return p.n,
        \\            .state => |*p| { p.bump(); return p.n; },
        \\            .empty => return 0,
        \\        }
        \\    }
        \\};
        \\export fn start() usize {
        \\    var item = Payload{ .n = 13 };
        \\    var a = U{ .ref = &item };
        \\    var b = U{ .state = .{ .n = 23 } };
        \\    return a.step() + b.step() + b.state.n;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ body, "start", 65);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ body, "start"));
}

test "union element pointer captures preserve constness and allow returning the pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const U = union(enum) { n: u32, other: u64 };
        \\const x = U{ .n = 13 };
        \\const y = U{ .n = 29 };
        \\const data = [_]U{ x, y };
    ;
    try tests.checkSource(&s, head ++
        \\noinline fn read(i: usize) u32 {
        \\    switch (data[i]) { .n => |*p| return p.*, else => unreachable }
        \\}
        \\export fn start() u32 {
        \\    switch (data[0]) { .n => |*p| return p.* + read(1), else => unreachable }
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\export fn start() u32 {
        \\    switch (data[0]) { .n => |*p| p.* += 1, else => unreachable }
        \\    return data[0].n;
        \\}
    , "start"));
    const body =
        \\    var items: [2]U = undefined;
        \\    items[i] = U{ .n = 39 };
        \\    switch (items[i]) { .n => |*p| { p.* += 3;
    ;
    try tests.checkSource(&s, head ++ "fn pick(i: usize) u32 {" ++ body ++ "}, else => unreachable } return items[i].n; } export fn start() u32 { return pick(1); }", "start", 42);
    s.gpa.free(try s.compile(head ++ "fn pick(i: usize) *u32 {" ++ body ++ "return p; }, else => unreachable } } export fn start() u32 { return pick(1).*; }", "start"));
}

test "union element captures snapshot nested payloads before replacement" {
    var s = Session.init(gpa);
    defer s.deinit();
    const types =
        \\const B = union(enum) { big: u16, small: u8 };
        \\const A = union(enum) { other: u8, inner: B };
    ;
    try tests.checkSource(&s, types ++
        \\const x = A{ .inner = B{ .small = 17 } };
        \\const y = A{ .inner = B{ .big = 300 } };
        \\const data = [_]A{ x, y };
        \\noinline fn read(i: usize) u16 {
        \\    switch (data[i]) { .inner => |b| return b.big, else => unreachable }
        \\}
        \\export fn start() u16 {
        \\    switch (data[0]) { .inner => |b| return read(1) - b.small, else => unreachable }
        \\}
    , "start", 283);
    try tests.checkSource(&s, types ++
        \\noinline fn pick(i: usize) u8 {
        \\    var items = [_]A{ .{ .other = 11 }, A{ .inner = B{ .small = 29 } } };
        \\    switch (items[i]) {
        \\        .inner => |b| {
        \\            items[i] = A{ .other = 2 };
        \\            return b.small + items[i].other;
        \\        },
        \\        .other => |n| return n,
        \\    }
        \\}
        \\export fn start() u8 { return pick(0) + pick(1); }
    , "start", 42);
}

test "typed union locals resolve shorthand calls and own their mutable results" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head = "const V = union(enum) { n: u8, other: u16 }; const U = union(enum) { n: u8, other: u16, ";
    const body = "fn init(x: u8) U { return .{ .n = x }; } }; export fn start() u8 { ";
    const wrong = "fn init(x: u8) V { return .{ .n = x }; } }; export fn start() u8 { ";
    const immutable = "const x: U = .init(42); return x.n; }";
    const mutable = "var x: U = .init(42); x.n += 1; return x.n; }";
    inline for (.{ "", "inline " }) |prefix| {
        try tests.checkSource(&session, head ++ prefix ++ body ++ immutable, "start", 42);
        try tests.checkSource(&session, head ++ prefix ++ body ++ mutable, "start", 43);
    }
    try tests.checkSource(&session, head ++ body ++ "const old = U.init(42); var x: U = old; x.n += 1; return old.n; }", "start", 42);
    try testing.expectError(error.TypeMismatch, session.begin(head ++ wrong ++ immutable, "start"));
    try testing.expectError(error.TypeMismatch, session.begin(head ++ wrong ++ mutable, "start"));
}

test "immutable and mutable tagged call results preserve pointer payloads across edits" {
    var session = Session.init(gpa);
    defer session.deinit();
    const fields = "const U = union(enum) { n: u8, other: *const ";
    const init = ", inline fn init(x: ?*const ";
    const body =
        \\) U {
        \\        if (x) |ptr| return .{ .other = ptr };
        \\        return .{ .n = 42 };
        \\    }
        \\};
        \\export fn start() u8 {
    ;
    const head = fields ++ "u8" ++ init ++ "u8" ++ body;
    const wide = fields ++ "u16" ++ init ++ "u16" ++ body;
    try tests.checkSource(&session, head ++ "const x: U = .init(null); return x.n; }", "start", 42);
    try tests.checkSource(&session, head ++ "var x: U = .init(null); x.n += 1; return x.n; }", "start", 43);
    inline for (.{ "const x: U = .init(&a); ", "var x: U = .init(&a); _ = &x; " }) |binding| {
        try tests.checkSource(&session, head ++ "const a: u8 = 12; " ++ binding ++ "return x.other.*; }", "start", 12);
        try tests.checkSource(&session, wide ++ "const a: u16 = 513; " ++ binding ++ "return @intCast(x.other.* >> 8); }", "start", 2);
        try testing.expectError(error.TypeMismatch, session.begin(head ++ "const a: u8 = 12; " ++ binding ++ "const p = x.other; p.* = 17; return p.*; }", "start"));
    }
    try tests.checkSource(&session, head ++ "var x: U = .init(null); _ = &x; return x.other.*; }", "start", error.ReachedUnreachable);
    try tests.checkSource(&session, head ++ "const a: u8 = 37; var x: U = .init(&a); const old = x; x = .{ .n = 5 }; return old.other.* + x.n; }", "start", 42);
}

test "whole tagged union assignment replaces both tag and payload" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() u8 {
        \\    const Tag = enum(u1) { signed, unsigned };
        \\    const U = union(Tag) { signed: i32, unsigned: u32 };
        \\    var v = U{ .signed = -1 };
        \\    if (@as(Tag, v) != Tag.signed or v.signed != -1) return 1;
        \\    v = .{ .unsigned = 37 };
        \\    if (@as(Tag, v) != Tag.unsigned or v.unsigned != 37) return 2;
        \\    const old = v;
        \\    v = U{ .signed = -5 };
        \\    if (@as(Tag, v) != Tag.signed or v.signed != -5) return 3;
        \\    v = old;
        \\    if (@as(Tag, v) != Tag.unsigned or v.unsigned != 37) return 4;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, session.compile(
        \\export fn start() u8 {
        \\    const Tag = enum { a, b };
        \\    const U = union(Tag) { a: u8, b: u8 };
        \\    const V = union(Tag) { a: u8, b: u8 };
        \\    var v: U = .{ .a = 1 };
        \\    v = V{ .b = 42 };
        \\    return v.b;
        \\}
    , "start"));
}

test "a re-exported tagged union keeps its defining identity as a type argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source = "pub const U = union(enum) { none, data: u32 };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Alias = @import("api.zig").U;
        \\fn check(comptime T: type) bool { return T == @import("u.zig").U; }
        \\export fn start() u8 { return if (check(Alias)) 42 else 1; }
        },
        .{ .path = "api.zig", .bytes = "pub const U = @import(\"u.zig\").U;" },
        .{ .path = "u.zig", .bytes = source },
        .{ .path = "v.zig", .bytes = source },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const U = @import(\"v.zig\").U;";
    try tests.checkFiles(&s, &files, "start", 1);
}

test "union payload aliases follow file edits without forcing unrelated storage" {
    var session = Session.init(gpa);
    defer session.deinit();
    const body =
        \\const U = union(enum) { data: Word, end, const Word = Width; };
        \\export fn start() u16 { return read(); }
        \\fn read() u16 {
        \\    const v = U{ .data = 300 };
        \\    return v.data;
        \\}
    ;
    try tests.checkSource(&session, "const Width = u16;" ++ body, "start", 300);
    try testing.expectError(error.OutOfRange, session.compile("const Width = u8;" ++ body, "start"));
    try testing.expectError(error.UnsupportedUnionType, session.compile("const Width = 42;" ++ body, "start"));
    try tests.checkSource(&session, "const Width = u16;" ++ body, "start", 300);
    try testing.expectEqual(2, session.committed.?.reused);
}

test "selected union pointer alias preserves the active field and nominal tag" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const C = struct { const Native = u8; };
        \\const Ptr = if (C.Native == noreturn) noreturn else *const C.Native;
        \\const Tag = enum(u8) { first = 7, fp = 23 };
        \\const Other = enum(u8) { first = 7, fp = 23 };
        \\const U = union(Tag) { first: Ptr, fp: u8 };
        \\export fn start() u8 {
        \\    const v = U{ .fp = 19 };
    ;
    const good = head ++ "return v.fp + @backingInt(@as(Tag, v)); }";
    const before = try session.compile(good, "start");
    defer gpa.free(before);
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "return @backingInt(@as(Other, v)); }", "start"));
    try testing.expectError(error.InactiveUnionField, session.compile(head ++ "_ = v.first; return 42; }", "start"));
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "switch (v) { .fp => |*x| { x.* = 3; }, .first => unreachable } return v.fp; }", "start"));
    const after = try session.compile(good, "start");
    defer gpa.free(after);
    try testing.expectEqualSlices(u8, before, after);
    if (tests.native) try tests.execute(after, .{ .exited = 42 });
}

test "conditional union payload selects only the live type after predicate edits" {
    var session = Session.init(gpa);
    defer session.deinit();
    const body =
        \\const U = union(enum) {
        \\    data: if (enabled) Word else @compileError("dead field"),
        \\    other: u8,
        \\    const Word = u16;
        \\};
        \\export fn start() u8 {
        \\    const x = U{ .data = 38 };
        \\    return @intCast(x.data + @sizeOf(U));
        \\}
    ;
    const good = "const enabled = true;" ++ body;
    const before = try session.compile(good, "start");
    defer gpa.free(before);
    try testing.expectError(error.ComptimeError, session.compile("const enabled = false;" ++ body, "start"));
    try testing.expectEqualStrings("dead field", session.diagnostic.?.reason.lowering);
    const after = try session.compile(good, "start");
    defer gpa.free(after);
    try testing.expectEqualSlices(u8, before, after);
    if (tests.native) try tests.execute(after, .{ .exited = 42 });
}

test "a method observes computed constants inside sibling namespaces across edits" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const Header = struct {
        \\    const Data = packed struct(u13) {
        \\        n: Len,
        \\        const Len = enum(u13) {
        \\            _,
        \\            const
    ;
    const tail =
        \\: u13 = limit() - 29;
        \\        };
        \\    };
        \\    fn offset(n: u13) u13 { return Data.Len.start_at + n; }
        \\};
        \\export fn start() u16 { return Header.offset(11); }
    ;
    const valid = head ++ " start_at" ++ tail;
    const limit = "fn limit() u13 { return 231; }\n";
    try tests.checkSource(&session, limit ++ valid, "start", 213);
    try tests.checkSource(&session, "fn limit() u13 { return 93; }\n" ++ valid, "start", 75);
    try testing.expectError(error.MissingMember, session.begin(limit ++ head ++ " elsewhere" ++ tail, "start"));
    try tests.checkSource(&session, limit ++ valid, "start", 213);
}

test "target-selected enum predicates use the declaration's sibling type across edits" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const builtin = @import("builtin");
        \\const U = union(enum) {
        \\    data: if (S.mode != .ideal) u16 else u8,
        \\    other: u8,
        \\    const Mode = enum { unrelated };
        \\};
        \\const S = struct {
        \\    const Mode = enum { ideal, unsafe };
        \\    const mode: Mode = switch (builtin.target.cpu.arch) {
        \\        .x86_64 => .
    ;
    const tail =
        \\, else => @compileError("dead"),
        \\    };
        \\};
        \\export fn start() u8 {
        \\    const x = U{ .data = 38 };
        \\    return @intCast(x.data + @sizeOf(U));
        \\}
    ;
    inline for (.{ "unsafe", "ideal", "unsafe" }, .{ 42, 40, 42 }) |tag, expected| {
        const source = head ++ tag ++ tail;
        const image = try session.compile(source, "start");
        defer gpa.free(image);
        var clean = Session.init(gpa);
        defer clean.deinit();
        const fresh = try clean.compile(source, "start");
        defer gpa.free(fresh);
        try testing.expectEqualSlices(u8, fresh, image);
        if (tests.native) try tests.execute(image, .{ .exited = expected });
    }
    try testing.expectError(error.MissingMember, session.compile(head ++ "missing" ++ tail, "start"));
}

test "a typed union initializer call copies the declared result before mutation" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const Other = union(enum) { data: u8, other: u16 };
        \\const U = union(enum) {
        \\    data: if (enabled) u8 else u16,
        \\    other: u16,
        \\    const enabled = true;
        \\    inline fn init(n: u8)
    ;
    const tail =
        \\ { return .{ .data = n }; }
        \\};
        \\export fn start() u8 {
        \\    var x: U = .init(38);
        \\    const copy = x;
        \\    x.data += 2;
        \\    return x.data + (x.data - copy.data);
        \\}
    ;
    const image = try session.compile(head ++ " U" ++ tail, "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    try testing.expectError(error.TypeMismatch, session.compile(head ++ " Other" ++ tail, "start"));
}

test "a returned union reserves storage for the selected pointer alias" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const C = struct { const Native = u8; };
        \\const Ptr = if (C.Native == noreturn) *const C.Missing else *const C.
    ;
    const tail =
        \\;
        \\const U = union(enum) {
        \\    data: if (enabled) u8 else u16,
        \\    other: Ptr,
        \\    const enabled = true;
        \\    inline fn init(n: u8) U { return .{ .data = n }; }
        \\};
        \\export fn start() u8 {
        \\    var x: U = .init(38);
        \\    x.data += 4;
        \\    return x.data + @sizeOf(U);
        \\}
    ;
    try tests.checkSource(&session, head ++ "Native" ++ tail, "start", 58);
    try testing.expectError(error.MissingMember, session.compile(head ++ "Missing" ++ tail, "start"));
    try tests.checkSource(&session, head ++ "Native" ++ tail, "start", 58);
}

test "a sibling enum selected by the target controls a union payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const builtin = @import("builtin");
        \\const U = union(enum) {
        \\    value: if (mode != .ideal) Word else u8,
        \\    end,
        \\    const Word = u16;
        \\    const Mode = enum(u8) { ideal = 7, unsafe = 20 };
        \\    const mode: Mode = switch (builtin.target.cpu.arch) {
    ;
    const tail =
        \\        else => .unsafe,
        \\    };
        \\};
        \\export fn start() u16 {
        \\    const u: U = .{ .value = 300 };
        \\    return u.value;
        \\}
    ;
    try tests.checkSource(&s, head ++ ".aarch64 => .ideal," ++ tail, "start", 300);
    try testing.expectError(error.OutOfRange, s.begin(head ++ ".x86_64 => .ideal," ++ tail, "start"));
    try testing.expectError(error.MissingMember, s.begin(head ++ ".x86_64 => .missing," ++ tail, "start"));
}

test "a mutable union adopts a fresh initializer result of its own type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Other = union(enum) { n: u8, end };
        \\const U = union(enum) {
        \\    n: u8,
        \\    end,
        \\    inline fn init(n: u8)
    ;
    const tail =
        \\ { return .{ .n = n }; }
        \\};
        \\export fn start() u8 {
        \\    var u: U = .init(37);
        \\    u.n += 5;
        \\    return u.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ " U" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " Other" ++ tail, "start"));
}

test "bare tags initialize single-valued union payloads" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head = "export fn start() u8 { const U = union(enum) { empty, data: u8, zero: u0, other: Other, const Other = enum { a, b }; }; const v: U = .";
    const tail = "; return switch (v) { .empty => 7, .zero => |z| @as(u8, 11) + z, else => 2 }; }";
    try tests.checkSource(&session, head ++ "empty" ++ tail, "start", 7);
    try tests.checkSource(&session, head ++ "zero" ++ tail, "start", 11);
    try tests.checkSource(&session, head ++ "{ .zero = undefined }" ++ tail, "start", 11);
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "data" ++ tail, "start"));
    try testing.expectError(error.OutOfRange, session.compile(head ++ "{ .zero = 1 }" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "{ .empty = 0 }" ++ tail, "start"));
    try tests.checkSource(&session, reflect_tag ++
        \\const U = union(enum) { a, b: struct {}, c: u0 };
        \\export fn start() u8 {
        \\    const v: U = U.b;
        \\    return switch (v) { Tag(U).a => 3, Tag(U).b => 5, Tag(U).c => 7 };
        \\}
    , "start", 5);
}

test "zero-sized union payloads evaluate calls and blocks once" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn bump(n: *u8) void { n.* += 3; }
        \\fn zero(n: *u8) u0 { n.* *= 5; return 0; }
        \\export fn start() u8 {
        \\    const U = union(enum) { byte: u8, done, number: u0 };
        \\    var n: u8 = 2;
        \\    const a = U{ .done = bump(&n) };
        \\    const b = U{ .number = zero(&n) };
        \\    const c = U{ .done = { bump(&n); } };
        \\    if (a != .done or b != .number or c != .done) return 0;
        \\    return n;
        \\}
    , "start", 28);
}

test "a mutable tag-only union stores the backing value and checks zero-bit reads" {
    var session = Session.init(gpa);
    defer session.deinit();
    const source =
        \\export fn start() u16 {
        \\    const U = union(enum(u16)) { first: void = 529, second: u0 = 273 };
        \\    var v = U{ .first = {} };
    ;
    try tests.checkSource(&session, source ++
        \\    const saved = v;
        \\    v = U{ .second = 0 };
        \\    if (saved != .first or v.second != 0) return 0;
        \\    return @backingInt(v);
        \\}
    , "start", 273);
    try tests.checkSource(&session, source ++ "_ = &v; return v.second; }", "start", error.ReachedUnreachable);
    try tests.checkSource(&session,
        \\const E = enum(u16) { a = 298, b = 42 };
        \\const U = union(E) { a: u0, b };
        \\fn select(e: E) u16 {
        \\    var v: U = undefined;
        \\    v = e;
        \\    return @backingInt(v);
        \\}
        \\export fn start() u16 { return select(.a) - select(.b); }
    , "start", 256);
}

test "union payload reads snapshot records and arrays before element stores" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() u32 {
        \\    const U = union(enum) { r: struct { x: u8, y: u32 }, a: [3]u32 };
        \\    var v = U{ .r = .{ .x = 3, .y = 19 } };
        \\    const old = v.r;
        \\    v.r.y = 7;
        \\    var w = U{ .a = undefined };
        \\    w.a[1] = 11;
        \\    const a = w.a;
        \\    w.a[1] = 5;
        \\    if (v.r.y != 7 or w.a[1] != 5 or old.x != 3) return 0;
        \\    return old.y + a[1];
        \\}
    , "start", 30);
}

test "union layout is available to inline record defaults before initialization" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() u32 {
        \\    const N = struct {
        \\        const U = union { a: struct { x: u32 = @alignOf(U) + 1 }, b: struct { y: u16 = @sizeOf(U) + 2 } };
        \\    };
        \\    const a: N.U = .{ .a = .{} };
        \\    const b: N.U = .{ .b = .{} };
        \\    return a.a.x * 100 + b.b.y;
        \\}
    , "start", 510);
}

test "union payload alignment and extent come from different variants" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn check(n: u8) u8 {
        \\    const U = union(enum) {
        \\        x: u128, y: [17]u8,
        \\        fn read(v: @This()) !void { if (v.x != 7) return error.Bad; }
        \\    };
        \\    U.read(.{ .x = n }) catch return 2;
        \\    const u = U{ .x = 18446744073709551619 };
        \\    if (u.x != 18446744073709551619) return 0;
        \\    if (@alignOf(U) != 16) return 1;
        \\    return @sizeOf(U);
        \\}
        \\export fn start() u8 { return check(7); }
    , "start", 32);
}

test "switch assignment selects the previous union tag in both directions" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() u8 {
        \\    const U = union(enum) { a, b: u8 };
        \\    var v: U = .a;
        \\    v = switch (v) { .a => .{ .b = 7 }, .b => .a };
        \\    const n = v.b;
        \\    v = switch (v) { .a => .{ .b = 7 }, .b => .a };
        \\    if (v != .a) return 0;
        \\    return n;
        \\}
    , "start", 7);
}

test "slice value capture snapshots ordinary union storage" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const Token = struct { const Tag = enum { one, two }; };
        \\const R = struct { number: u32, extra: union { none: void, offset: usize, other:
    ;
    const tail =
        \\ } = .{ .none = {} } };
        \\fn read(items: []R) usize {
        \\    for (items) |item| {
        \\        items[0].number = 0;
        \\        return item.number;
        \\    }
        \\    return 0;
        \\}
        \\export fn start() usize {
        \\    var items: [1]R = undefined;
        \\    items[0].number = 42;
        \\    return read(&items);
        \\}
    ;
    try testing.expectError(error.UnsupportedSignature, session.compile(head ++ "*u8" ++ tail, "start"));
    try tests.checkSource(&session, head ++ "Token.Tag" ++ tail, "start", 42);
}

test "a named tagged union default is checked even when overridden" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const Other = union(enum) { raw: []const u8, decoded: []const u8 };
        \\const Piece = union(enum) {
        \\    raw: []const u8,
        \\    decoded: []const u8,
        \\    pub const fallback:
    ;
    const tail =
        \\};
        \\const Item = struct { part: Piece = Piece.fallback };
        \\export fn start() u8 {
    ;
    const override =
        \\    const it: Item = .{ .part = .{ .raw = "abc" } };
        \\    return it.part.raw[1];
        \\}
    ;
    const omitted =
        \\    const it: Item = .{};
        \\    return it.part.decoded[1];
        \\}
    ;
    const valid = head ++ "Piece = .{ .decoded = \"xyz\" };" ++ tail;
    try tests.checkSource(&session, valid ++ override, "start", 'b');
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "Piece = .{ .decoded = 42 };" ++ tail ++ override, "start"));
    try testing.expectError(error.TypeMismatch, session.compile(head ++ "Other = .{ .decoded = \"xyz\" };" ++ tail ++ override, "start"));
    try tests.checkSource(&session, valid ++ omitted, "start", 'y');
    try tests.checkSource(&session, head ++ "Piece = .{ .decoded = \"123\" };" ++ tail ++ omitted, "start", '2');
}

test "inline union field keeps its tag beside a defaulted record field" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() u8 {
        \\    const Value = struct {
        \\        ref: u32 = 2,
        \\        kind: union(enum) { None: usize, Bool: bool },
        \\    };
        \\    var v = Value{ .kind = .{ .Bool = true } };
        \\    _ = &v;
        \\    if (v.ref != 2 or !v.kind.Bool) return 1;
        \\    return @sizeOf(Value);
        \\}
    , "start", 24);
}

test "inline union field copies an underaligned payload at runtime and comptime" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn read() u8 {
        \\    const T = struct { a: u8, b: union { c: u16 align(1) } };
        \\    const init: T = .{ .a = 7, .b = .{ .c = 0x1234 } };
        \\    var t: T = init;
        \\    _ = &t;
        \\    if (t.a != 7 or t.b.c != 0x1234) return 0;
        \\    return @sizeOf(T);
        \\}
        \\export fn start() u8 { return read() + comptime read(); }
    , "start", 6);
}

test "a nested union field supplies the namespace for a runtime switch constructor" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head =
        \\const Box = struct {
        \\    const Tag = enum {
        \\        small, large,
        \\        fn get(tag: Tag, n: u8) Box {
        \\            return .{ .tag = tag, .item = .make(tag, n) };
        \\        }
        \\    };
        \\    const Row = struct { n: u8, tag: Tag = .small };
        \\    const Item = union {
        \\        row: Row, wide: u32,
        \\        fn make(tag: Tag, n: u8) Item {
        \\            return switch (tag) {
        \\                .small => .{ .row = .{ .n = n } },
        \\                .large => .{ .
    ;
    const tail =
        \\ = n },
        \\            };
        \\        }
        \\    };
        \\    tag: Tag, item: Item,
        \\};
        \\export fn start() u8 {
        \\    const a = Box.Tag.get(.small, 17);
        \\    const b = Box.Tag.get(.large, 25);
        \\    if (a.item.row.tag != .small or b.tag != .large) return 0;
        \\    return @intCast(a.item.row.n + b.item.wide);
        \\}
    ;
    try tests.checkSource(&session, head ++ "wide" ++ tail, "start", 42);
    try testing.expectError(error.MissingMember, session.begin(head ++ "other" ++ tail, "start"));
}

test "local union results and record replacements keep the nested tag" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const Blank = struct {};
        \\        const Mode = union(enum) { off, idle: Blank, ready };
        \\        const Row = struct { mode: Mode };
        \\        const State = union(enum) { count: u32, waiting };
        \\        const Box = union(enum) { state: State };
        \\        fn make() Box { return Box{ .state = State{ .waiting = {} } }; }
        \\        fn read() u8 {
        \\            if (make().state != State.waiting) return 1;
        \\            var r = Row{ .mode = Mode{ .idle = Blank{} } };
        \\            if (r.mode != .idle) return 3;
        \\            r = Row{ .mode = Mode.ready };
        \\            return @backingInt(r.mode);
        \\        }
        \\    };
        \\    return S.read();
        \\}
    , "start", 2);
}

test "nested tagged unions project through result locations and type fields" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\export fn start() u8 {
        \\    const U = union(enum) { a: u32, b: union(enum) { c: u8, d: u16 } };
        \\    const v = U{ .b = .{ .c = 41 } };
        \\    const T = union(enum) { word: type, empty };
        \\    const t = T{ .word = u8 };
        \\    if (t.word != u8) return 0;
        \\    return v.b.c;
        \\}
    , "start", 41);
}

test "tagged union builtin checks the selected payload and field" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head = "const U = union(enum) { none, value: u8, other: u16 }; export fn start() u8 { const v = @unionInit(U, ";
    const tail = "); return v.value; }";
    try tests.checkSource(&session, head ++ "\"value\", 42" ++ tail, "start", 42);
    try testing.expectError(error.InactiveUnionField, session.compile(head ++ "\"other\", 42" ++ tail, "start"));
    try testing.expectError(error.MissingMember, session.compile(head ++ "\"missing\", 42" ++ tail, "start"));
    try testing.expectError(error.OutOfRange, session.compile(head ++ "\"value\", 256" ++ tail, "start"));
}

test "local tagged unions check payload bounds and inactive labels" {
    var session = Session.init(gpa);
    defer session.deinit();
    const head = "export fn start() i32 { const X = union(enum) { a, b: i32 }; const x = X{ .b = ";
    const tail = " }; return switch (x) { .b => |b| b, ";
    try testing.expectError(error.OutOfRange, session.compile(head ++ "2147483648" ++ tail ++ ".a => 0 }; }", "start"));
    try testing.expectError(error.MissingSwitchCase, session.compile(head ++ "42" ++ tail ++ " }; }", "start"));
    try testing.expectError(error.UnreachableElse, session.compile(head ++ "42" ++ tail ++ ".a => 0, else => 1 }; }", "start"));
    inline for (.{ ".other => 0", ".b => 0, .a => 1" }) |labels| {
        try testing.expectError(error.UnsupportedExpression, session.compile(head ++ "42" ++ tail ++ labels ++ " }; }", "start"));
    }
}

test "type info distinguishes named, local and inline tagged unions and observes root edits" {
    var session = Session.init(gpa);
    defer session.deinit();
    const body =
        \\const Alias = Root;
        \\export fn start() u8 {
        \\    const U = union(enum) { A, B: i32 };
        \\    if (@typeInfo(U) != .@"union") return 1;
        \\    if (@typeInfo(union(enum) { a: void, b: bool }) != .@"union") return 2;
        \\    return switch (@typeInfo(Alias)) { .@"union" => 42, else => 3 };
        \\}
    ;
    const good = "const Root = union(enum) { a, b: u8 };";
    try tests.checkSource(&session, "const Root = union { a: u8 };" ++ body, "start", 42);
    try tests.checkSource(&session, "const Root = extern union { a: u8 };" ++ body, "start", 42);
    try tests.checkSource(&session, "const Root = union(enum(u8)) { a = 1 };" ++ body, "start", 42);
    try tests.checkSource(&session, good ++ body, "start", 42);
    try testing.expectError(error.UnsupportedUnionType, session.compile("const Root = union(enum) { a: @compileError(\"bad\") };" ++ body, "start"));
    try tests.checkSource(&session, good ++ body, "start", 42);
    try testing.expectEqual(1, session.committed.?.reused);
    try tests.checkSource(&session, good ++
        \\export fn start() usize {
        \\    return switch (@typeInfo(Root)) { .@"union" => |u| u.field_names.len, else => 0 };
        \\}
    , "start", 2);
}

test "a qualified field type call uses the declaring namespace across width edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Entry = @import("entry.zig").Entry;
        \\export fn start() usize { return @sizeOf(Entry); }
    };
    const head =
        \\const math = @import("math.zig");
        \\pub const Entry = struct {
        \\    index: Set.Index,
        \\    pub const Set = struct {
        \\        pub fn number(i: Index) u8 { return @truncate(i); }
        \\        const Index = math.Count(@Int(.unsigned, count * @bitSizeOf(usize)));
        \\        const count =
    ;
    const math: Session.Source = .{ .path = "math.zig", .bytes =
        \\pub fn Count(comptime T: type) type {
        \\    const bits: u16 = @typeInfo(T).int.bits;
        \\    const width = 16 - @clz(bits - 1);
        \\    return @Int(.unsigned, width);
        \\}
    };
    inline for (.{ "4", "5", "4" }, .{ 1, 2, 1 }) |count, size| {
        const entry: Session.Source = .{ .path = "entry.zig", .bytes = head ++ count ++ "; }; };" };
        try tests.checkFiles(&s, &.{ root, entry, math }, "start", size);
    }
    const bad: Session.Source = .{ .path = "entry.zig", .bytes = head ++ "4; comptime { @compileError(\"bad set\"); } }; };" };
    try testing.expectError(error.ComptimeError, s.compileFiles(&.{ root, bad, math }, "start"));
    const caller: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Entry = @import("entry.zig").Entry;
        \\export fn start() u8 { return Entry.Set.number(298); }
    };
    const wide: Session.Source = .{ .path = "entry.zig", .bytes = head ++ "5; }; };" };
    const narrow: Session.Source = .{ .path = "entry.zig", .bytes = head ++ "4; }; };" };
    try tests.checkFiles(&s, &.{ caller, wide, math }, "start", 42);
    try testing.expectError(error.ArgumentOutOfRange, s.compileFiles(&.{ caller, narrow, math }, "start"));
    try tests.checkFiles(&s, &.{ caller, wide, math }, "start", 42);
}

test "a computed shift type wraps the complementary count at its own width" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn Count(comptime T: type) type {
        \\    if (T == comptime_int) return comptime_int;
        \\    const bits = @typeInfo(T).int.bits;
        \\    const width = 16 - @clz(bits - 1);
        \\    return @Int(.unsigned, width);
        \\}
        \\fn turn(word: u32, distance: u16) u32 {
        \\    const n: Count(u32) = @intCast(@mod(distance, 32));
        \\    return word << n | word >> 1 +% ~n;
        \\}
        \\export fn start() u8 {
        \\    if (Count(comptime_int) != comptime_int) return 1;
        \\    if (Count(u1) != u0 or Count(u17) != u5 or Count(u64) != u6) return 2;
        \\    if (turn(0xa1234567, 4) != 0x1234567a) return 3;
        \\    if (turn(0x1abcdef0, 36) != 0xabcdef01) return 4;
        \\    if (turn(0xf0000003, 0) != 0xf0000003) return 5;
        \\    return 42;
        \\}
    , "start", 42);
}

test "type arrays preserve factory arguments and file namespaces in inline calls" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn Bits(T: type) type {
        \\    return packed struct(u3) {
        \\        lo: T, hi: u1,
        \\        pub fn fromInt(x: u3) @This() { return @bitCast(x); }
        \\        pub fn read(x: @This()) u8 { return x.lo; }
        \\    };
        \\}
        \\const A = Bits(u2);
        \\const B = packed struct(u3) {
        \\    value: A,
        \\    const table = blk: {
        \\        var items: [4]A = undefined;
        \\        for (0.., &items) |i, *item| item.* = .fromInt(i + 1);
        \\        break :blk items;
        \\    };
        \\    pub fn fromInt(x: u3) B { return .{ .value = table[x] }; }
        \\    pub fn read(x: B) u8 { return x.value.lo; }
        \\};
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    inline for ([_]type{ A, B }) |T| n = n * 8 + T.read(.fromInt(2));
        \\    return n;
        \\}
    , "start", 0o23);
}

test "type arrays preserve declaration identity, slice bounds and inline capture order" {
    var session = Session.init(gpa);
    defer session.deinit();
    const lengths = comptime blk: {
        var n: u8 = 0;
        for ([_]type{ [2]u8, [2]u8, [1]u8 }) |T| n = n * 4 + @sizeOf(T);
        break :blk n;
    };
    try tests.checkSource(&session,
        \\const A = struct { x: u8 };
        \\const B = struct { x: u8 };
        \\fn check(comptime xs: []const type) bool {
        \\    return xs.len == 3 and xs[0] == A and xs[1] != A and xs[1] == B and xs[2] == A;
        \\}
        \\export fn start() u8 {
        \\    const Alias = A;
        \\    const items = [_]type{ void, A, B, Alias, bool };
        \\    if (!check(items[1..4])) return 1;
        \\    const X = struct { x: u8 };
        \\    const Y = struct { x: u8 };
        \\    const local = [_]type{ X, Y, X, u64, c_ulong };
        \\    if (local[0] == local[1] or local[0] != local[2] or local[3] == local[4]) return 2;
        \\    const list: []const type = &local;
        \\    if (list[5..].len != 0 or list[1] != Y) return 3;
        \\    var n: usize = 0;
        \\    inline for ([_]type{ [2]u8, [2]u8, [1]u8 }) |T| {
        \\        var a: T = undefined;
        \\        _ = &a;
        \\        n = n * 4 + a.len;
        \\    }
        \\    return @intCast(n);
        \\}
    , "start", lengths);
    const prefix = "export fn start() u8 { const a = [_]type{ u8, u16 }; ";
    try testing.expectError(error.IndexOutOfBounds, session.begin(prefix ++ "_ = a[2]; return 0; }", "start"));
    try testing.expectError(error.IndexOutOfBounds, session.begin(prefix ++ "_ = a[2..1]; return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, session.begin("export fn start() u8 { const a = [_]type{ u8, 7 }; _ = a; return 0; }", "start"));
    try testing.expectError(error.RuntimeArgument, session.begin(
        \\fn pick(i: usize) u8 {
        \\    const a = [_]type{ u8, u16 };
        \\    return @intFromBool(a[i] == u8);
        \\}
        \\export fn start() u8 { return pick(1); }
    , "start"));
}

test "file comptime searches borrowed type slices by identity across generic calls" {
    const prefix =
        \\export fn start() u8 { return 42; }
        \\comptime {
        \\    const Search = struct {
        \\        fn find(comptime T: type, xs: []const T, needle: T) ?usize {
        \\            return from(T, xs, 0, needle);
        \\        }
        \\        fn from(comptime T: type, xs: []const T, start_at: usize, needle: T) ?usize {
        \\            var i: usize = start_at;
        \\            while (i < xs.len) : (i += 1) {
        \\                if (xs[i] == needle) return i;
        \\            }
        \\            return null;
        \\        }
        \\    };
        \\    const Alias = c_ulong;
        \\    const items = [_]type{ u64, c_ulonglong, Alias, u3, bool, type, u64 };
        \\    const list: []const type = &items;
        \\
    ;
    const checks = comptime blk: {
        const types = [_]type{ u64, c_ulonglong, c_ulong, u3, bool, type, u64 };
        var source: []const u8 = "";
        for (.{ u64, c_ulonglong, c_ulong, u3, bool, type, usize }) |needle| {
            for (.{ 0, 1, types.len }) |offset| {
                const call = if (offset == 0)
                    std.fmt.comptimePrint("Search.find(type, list, {s})", .{@typeName(needle)})
                else
                    std.fmt.comptimePrint("Search.from(type, list, {d}, {s})", .{ offset, @typeName(needle) });
                const check = if (std.mem.findScalarPos(type, &types, offset, needle)) |pos|
                    std.fmt.comptimePrint(".? != {d}", .{pos})
                else
                    " != null";
                source = source ++ "if (" ++ call ++ check ++ ") @compileError(\"wrong result\");\n";
            }
        }
        break :blk source;
    };
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session, prefix ++ checks ++
        \\    if (Search.find(type, list[1..], type).? != 4) @compileError("wrong offset");
        \\    const empty = [_]type{};
        \\    if (Search.find(type, &empty, bool) != null) @compileError("empty");
        \\}
    , "start", 42);
    try testing.expectError(error.ComptimeError, session.begin(prefix ++ "if (Search.find(type, list, Alias).? != 1) @compileError(\"wrong\"); }", "start"));
    try testing.expectError(error.ReachedUnreachable, session.begin(prefix ++ "_ = Search.find(type, list, usize).?; }", "start"));
    try testing.expectError(error.TypeMismatch, session.begin(prefix ++ "_ = Search.find(u64, list, 7); }", "start"));
    try testing.expectError(error.TypeMismatch, session.begin("export fn start() u8 { return 42; } comptime { const bad = [_]type{ u8, 7 }; _ = bad; }", "start"));
}

test "type equality selects generic arithmetic before checking the other branch" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn add(comptime T: type, a: T, b: T) error{Overflow}!T {
        \\    if (T == comptime_int) return a + b;
        \\    const pair = @addWithOverflow(a, b);
        \\    if (pair[1] != 0) return error.Overflow;
        \\    return pair[0];
        \\}
        \\export fn start() u8 {
        \\    if (comptime_int != @TypeOf(1)) return 1;
        \\    if (c_uint == u32 or usize == u64) return 2;
        \\    if (@TypeOf(@as(u8, 0)) != u8) return 3;
        \\    const x = add(u8, 255, 1) catch 20;
        \\    return x + (add(u8, 19, 3) catch 0);
        \\}
    , "start", 42);
}

test "C integer type refs round trip independently of LP64 storage" {
    inline for (.{
        .{ .c_char_type, i8, .u8_type },
        .{ .c_short_type, i16, .c_ushort_type },
        .{ .c_ushort_type, u16, .c_ushort_type },
        .{ .c_int_type, i32, .c_uint_type },
        .{ .c_uint_type, u32, .c_uint_type },
        .{ .c_long_type, i64, .c_ulong_type },
        .{ .c_ulong_type, u64, .c_ulong_type },
        .{ .c_longlong_type, i64, .c_ulonglong_type },
        .{ .c_ulonglong_type, u64, .c_ulonglong_type },
    }) |case| {
        const ty = try Program.intType(case[0]);
        const fixed = try Int.init(@typeInfo(case[1]).int.signedness, @bitSizeOf(case[1]));
        try testing.expect(ty != fixed and ty.canCoerceTo(fixed) and fixed.canCoerceTo(ty));
        try testing.expectEqual(case[0], try Program.intRef(ty));
        try testing.expectEqual(case[2], try Program.intRef(ty.magnitude()));
    }
}

test "equal-width peers retain the first type and abs selects its unsigned counterpart" {
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(
        \\fn take(x: anytype) c_uint { return x; }
        \\fn run(a: c_int, b: i32) c_uint {
        \\    const x = if (a < 0) a else b;
        \\    const y = switch (a) { 0 => a, else => b };
        \\    return take(@abs(x)) + take(@abs(y)) + take(@abs(a + b)) + take(@as(c_uint, 2));
        \\}
        \\export fn start() c_uint { return run(-8, -12); }
    , "start");
    defer gpa.free(image);
    try testing.expectEqual(3, session.committed.?.units.count());
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "integer metadata folds across imports and rechecks a transitive helper edit" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const wide = lib.upper(u64);
        \\    if (wide != 18446744073709551615 or lib.lower(i64) != -9223372036854775808) return 0;
        \\    return lib.lower(i8) + lib.upper(u8) + lib.lower(u32) + lib.upper(i8);
        \\}
    };
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\pub fn lower(comptime T: type) comptime_int {
        \\    const fields = @typeInfo(T).int;
        \\    return switch (fields.signedness) {
        \\        .signed => -(1 << (fields.bits - 1)),
        \\        .unsigned => adjust(T),
        \\    };
        \\}
        \\fn adjust(comptime T: type) comptime_int { return @import("dep.zig").adjust(T); }
        \\pub fn upper(comptime T: type) comptime_int {
        \\    const fields = @typeInfo(T).int;
        \\    return (1 << (fields.bits - @intFromBool(fields.signedness == .signed))) - 1;
        \\}
    };
    var session: Session = .init(gpa);
    defer session.deinit();
    inline for (.{ .{ "0", 254 }, .{ "1", 255 } }) |case| {
        const dep: Session.Source = .{ .path = "dep.zig", .bytes = "pub fn adjust(comptime _: type) comptime_int { return " ++ case[0] ++ "; }" };
        const sources = [_]Session.Source{ root, lib, dep };
        const image = try session.compileFiles(&sources, "start");
        defer gpa.free(image);
        var fresh: Session = .init(gpa);
        defer fresh.deinit();
        try fresh.beginFiles(&sources, "start");
        try tests.checkScalarRevision(&fresh, image, case[1], null);
    }
}

test "comptime integer results keep their precision and reject runtime work" {
    var session: Session = .init(gpa);
    defer session.deinit();
    const shift = "fn power(comptime n: u8) comptime_int { return 1 << n; }\n";
    try testing.expectError(error.OutOfRange, session.begin(shift ++ "export fn start() u64 { return comptime power(64); }", "start"));
    try testing.expectError(error.OutOfRange, session.begin(shift ++ "export fn start() u8 { return power(127); }", "start"));
    try testing.expectError(error.OutOfRange, session.begin(shift ++ "export fn start() u8 { return power(129); }", "start"));
    try testing.expectError(error.RuntimeArgument, session.begin(
        \\extern fn read() u8;
        \\fn value(comptime _: type) comptime_int { return read(); }
        \\export fn start() u8 { return value(u8); }
    , "start"));
}

test "comptime type queries still demand the queried generic body after an edit" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn start() u16 { return comptime @import("lib.zig").outer(@as(u8, 255)); }
    };
    const lib =
        \\pub inline fn outer(x: anytype) u8 { return @as(@TypeOf(probe(x)), 42); }
        \\fn probe(x: anytype) @TypeOf(x) { return x +
    ;
    var session: Session = .init(gpa);
    defer session.deinit();
    for ([_][:0]const u8{ lib ++ " 1; }", lib ++ " 2; }" }) |valid| {
        // Executing probe(255) would overflow, but its body must type check.
        gpa.free(try session.compileFiles(&.{ root, .{ .path = "lib.zig", .bytes = valid } }, "start"));
        try testing.expectEqual(0, session.committed.?.units.get("start").?.relocations.len);
        try testing.expectError(error.OutOfRange, session.beginFiles(&.{ root, .{ .path = "lib.zig", .bytes = lib ++ " 300; }" } }, "start"));
    }
}

test "comptime aggregate peers inspect mutable bindings without capturing their values" {
    var s: Session = .init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    var a: [2:0]u8 = .{ 1, 2 };
        \\    var b: [2]u8 = .{ 3, 4 };
        \\    var v: @Vector(2, u64) = .{ 5, 6 };
        \\    _ = .{ &a, &b, &v };
        \\    const t = .{ 7, 8 };
        \\    comptime {
        \\        if (@TypeOf(a) != [2:0]u8 or @TypeOf(v) != @Vector(2, u64)) @compileError("binding");
        \\        if (@TypeOf(a, a) != [2:0]u8 or @TypeOf(a, b) != [2]u8) @compileError("sentinel");
        \\        if (@TypeOf(b, v) != @Vector(2, u64) or @TypeOf(v, b) != @Vector(2, u64)) @compileError("lane");
        \\        if (@TypeOf(t, b) != [2]u8 or @TypeOf(v, t) != @Vector(2, u64)) @compileError("tuple");
        \\        if (@TypeOf(t, b, v) != @Vector(2, u64) or @TypeOf(v, t, b) != @Vector(2, u64)) @compileError("three");
        \\
    ;
    const suffix = "} return b[1]; }";
    try tests.checkSource(&s, prefix ++ suffix, "start", 4);
    inline for (.{ "b", "v" }) |name| {
        try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "const copy = " ++ name ++ "; _ = copy;" ++ suffix, "start"));
    }
}

test "array joins snapshot both choices and keep only shared sentinels" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(t: bool) u8 {
        \\    var a: [2:7]u8 = .{ 2, 3 };
        \\    var b: [2:7]u8 = .{ 4, 5 };
        \\    var c: [2]u8 = .{ 6, 8 };
        \\    const tup = .{ 9, 10 };
        \\    const x = if (t) a else b;
        \\    const y = if (t) c else a;
        \\    const z = if (t) tup else c;
        \\    a[0] = 99;
        \\    b[0] = 99;
        \\    c[1] = 99;
        \\    if (@TypeOf(x) != [2:7]u8 or @TypeOf(y) != [2]u8 or @TypeOf(z) != [2]u8) return 0;
        \\    return x[0] + x[2] + y[1] + z[1];
        \\}
        \\export fn start() u8 { return choose(true) + choose(false); }
    , "start", 49);
}

test "array joins check both lengths but execute only the selected initializer" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(i: u8) u8 {
        \\    const a = [2]u8{ 10, 32 };
        \\    const r = if (i < 2) [2]u8{ a[i], 0 } else [2]u8{ a[i - 2], 1 };
        \\    const q = switch (i) { 1 => [2]u8{ a[i], 0 }, else => r };
        \\    return q[0];
        \\}
        \\export fn start() u8 { return choose(1) + choose(2); }
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn choose(t: bool) u8 {
        \\    const r = if (t) [2]u8{ 1, 2 } else [3]u8{ 3, 4, 5 };
        \\    return r[0];
        \\}
        \\export fn start() u8 { return choose(true); }
    , "start"));
}

test "tuple peers resolve each field and select both runtime arms" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(t: bool) u32 {
        \\    const a = .{ 1, 2, 7 };
        \\    const b = .{ @as(u32, 3), @as(i16, -4), @as(u8, 7) };
        \\    const T = @TypeOf(a, b);
        \\    const first = @typeInfo(T);
        \\    const second = @typeInfo(@TypeOf(b, a));
        \\    inline for (.{first, second}) |info| {
        \\        const fields = info.@"struct".field_types;
        \\        if (fields[0] != u32 or fields[1] != i16 or fields[2] != u8) return 1;
        \\        if (!info.@"struct".field_attrs[2].@"comptime") return 4;
        \\    }
        \\    if (T != @TypeOf(b, a) or @sizeOf(T) != 8) return 2;
        \\    const x = if (t) a else b;
        \\    const y = if (t) b else a;
        \\    if (x[1] != (if (t) @as(i16, 2) else -4)) return 3;
        \\    return x[0] * 10 + y[0] + x[2];
        \\}
        \\export fn start() u32 { return choose(true) * 100 + choose(false); }
    , "start", 2038);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 { return @sizeOf(@TypeOf(.{true}, .{@as(u8, 1)})); }
    , "start"));
}

test "later array and vector peers select the shape without evaluating tuple arms" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(x: u8) u8 {
        \\    const a = [2]u8{ 10, 20 };
        \\    const v: @Vector(2, u8) = .{ 30, 40 };
        \\    const t = .{ 1, 2 };
        \\    const u = .{ @as(u8, 3), @as(u8, 4) };
        \\    comptime if (@TypeOf(t, u, a) != [2]u8) @compileError("peer");
        \\    const r = if (x == 2) a else .{ a[x], a[0] };
        \\    const q = switch (x) { 0 => a, 1 => .{ 6, 7 }, else => v };
        \\    if (@TypeOf(r) != [2]u8 or @TypeOf(q) != @Vector(2, u8)) return 0;
        \\    return r[0] + q[1];
        \\}
        \\export fn start() u8 {
        \\    if (choose(0) != 30 or choose(1) != 27 or choose(2) != 50) return 0;
        \\    return 42;
        \\}
    , "start", 42);
    inline for (.{ ".{ 1 }", ".{ x, 1 }" }) |tuple| {
        try testing.expectError(error.TypeMismatch, s.begin(
            \\fn choose(x: u8) u8 {
            \\    const a = [2]u8{ 10, 20 };
            \\    const r = if (x == 2) a else
        ++ tuple ++ "; return r[0]; } export fn start() u8 { return choose(2); }", "start"));
    }
}

test "vector joins widen array lanes and select each switch prong" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(x: u8) u64 {
        \\    var a: [2]u8 = .{ 250, 3 };
        \\    var v: @Vector(2, u64) = .{ 300, 5 };
        \\    const tup = .{ 7, 11 };
        \\    const r = switch (x) { 0 => tup, 1 => a, else => v };
        \\    const q = if (x == 1) a else v;
        \\    a[0] = 1;
        \\    v[1] = 2;
        \\    if (@TypeOf(r) != @Vector(2, u64) or @TypeOf(q) != @Vector(2, u64)) return 0;
        \\    return r[0] + q[1];
        \\}
        \\export fn start() u8 {
        \\    if (choose(0) != 12 or choose(1) != 253 or choose(2) != 305) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "aggregate peers keep only shared sentinels and fixed fields" {
    const Peer = Program.AggregatePeer;
    const array: Peer = .{ .array = .{ .ty = .{ .len = 2, .elem = .boolean }, .sentinel = 1 } };
    const plain: Peer = .{ .array = .{ .ty = .{ .len = 2, .elem = .boolean }, .sentinel = null } };
    const yes: Program.TupleField = .{ .ty = .{ .ref = .bool_type }, .fixed = .{ .bits = 1 } };
    const no: Program.TupleField = .{ .ty = .{ .ref = .bool_type }, .fixed = .{ .bits = 0 } };
    const runtime: Program.TupleField = .{ .ty = .{ .ref = .bool_type } };
    const tuple: Peer = .{ .tuple = &.{ yes, no } };
    const short: Peer = .{ .tuple = &.{yes} };
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const scratch = arena.allocator();
    try testing.expectEqual(array.array, (try Peer.resolve(&.{ array, array }, scratch)).array);
    const mixed: Peer = .{ .tuple = &.{ yes, .{ .ty = .{ .ref = .u8_type } } } };
    try testing.expectError(error.TypeMismatch, Peer.resolve(&.{ mixed, plain }, scratch));
    try testing.expectError(error.TypeMismatch, Peer.resolve(&.{ .{ .vector = plain.array.ty }, mixed }, scratch));
    for ([_]Peer{ plain, tuple }) |other| {
        try testing.expectEqual(plain.array, (try Peer.resolve(&.{ array, other }, scratch)).array);
        try testing.expectEqual(plain.array, (try Peer.resolve(&.{ other, array }, scratch)).array);
        try testing.expectError(error.TypeMismatch, Peer.resolve(&.{ other, short }, scratch));
        try testing.expectError(error.TypeMismatch, Peer.resolve(&.{ short, other }, scratch));
    }
    const other: Peer = .{ .tuple = &.{ yes, yes } };
    const merged: []const Program.TupleField = &.{ yes, runtime };
    // Compare nominal types by identity, without walking the declaring file.
    try testing.expectEqualSlices(Program.TupleField, merged, (try Peer.resolve(&.{ tuple, other }, scratch)).tuple);
    try testing.expectEqualSlices(Program.TupleField, merged, (try Peer.resolve(&.{ other, tuple }, scratch)).tuple);
}

test "a later vector lane can reconcile earlier signed and unsigned peers" {
    const Peer = Program.AggregatePeer;
    const signed: Peer = .{ .vector = .{ .len = 2, .elem = .{ .integer = try .init(.signed, 8) } } };
    const unsigned: Peer = .{ .vector = .{ .len = 2, .elem = .{ .integer = try .init(.unsigned, 8) } } };
    const wider: Peer = .{ .vector = .{ .len = 2, .elem = .{ .integer = try .init(.signed, 16) } } };
    const short: Peer = .{ .array = .{ .ty = .{ .len = 1, .elem = signed.vector.elem }, .sentinel = null } };
    try testing.expectError(error.TypeMismatch, Peer.resolve(&.{ short, signed }, gpa));
    try testing.expectError(error.UnsupportedMixedSign, Peer.resolve(&.{ signed, unsigned }, gpa));
    try testing.expectEqual(wider.vector, (try Peer.resolve(&.{ signed, unsigned, wider }, gpa)).vector);
}

test "inline peer queries preserve array, record and tuple identity" {
    var s: Session = .init(gpa);
    defer s.deinit();
    const source =
        \\const A = struct { a: u8 };
        \\const B = struct { a: u8 };
        \\const Pair = struct { u8, bool };
        \\inline fn array(a: anytype, b: anytype) bool { return @TypeOf(a, b) == [2]u8; }
        \\inline fn record(a: anytype, b: anytype) bool {
        \\    comptime { if (@TypeOf(a, b) != A) @compileError("wrong record"); }
        \\    return a.a == 1 and b.a == 2;
        \\}
        \\inline fn tuple(a: anytype, b: anytype) bool { return @TypeOf(a, b) == Pair; }
        \\
    ;
    try tests.checkSource(&s, source ++
        \\export fn start() u8 {
        \\    if (!array([2:7]u8{1, 2}, [2:8]u8{3, 4})) return 1;
        \\    if (!array(.{1, 2}, [2]u8{3, 4})) return 2;
        \\    if (!array([2]u8{3, 4}, .{1, 2})) return 3;
        \\    if (!record(A{.a = 1}, A{.a = 2})) return 4;
        \\    if (!tuple(Pair{1, true}, Pair{2, false})) return 5;
        \\    if (!tuple(.{@as(u8, 1), true}, .{@as(u8, 2), false})) return 6;
        \\    return 42;
        \\}
    , "start", 42);
    inline for (.{
        "record(A{.a = 1}, B{.a = 1})",
        "record(B{.a = 1}, A{.a = 1})",
        "array([2]u8{1, 2}, [2]u16{1, 2})",
        "array([2]u8{1, 2}, [1]u8{1})",
        "tuple(.{1, true}, .{1})",
    }) |call| {
        try testing.expectError(error.TypeMismatch, s.compile(source ++ "export fn start() u8 { return @intFromBool(" ++ call ++ "); }", "start"));
    }
}

test "inline peer forwards a tuple to an array parameter" {
    var s: Session = .init(gpa);
    defer s.deinit();
    const source =
        \\inline fn forward(a: anytype, b: anytype) i16 {
        \\    const T = @TypeOf(a, b);
        \\    return inner(T, a, b);
        \\}
        \\fn inner(comptime T: type, a: T, b: T) i16 { return a[0] + b[1]; }
        \\export fn start() i16 { return forward([2]i16{-471, 0}, .{7,
    ;
    try tests.checkSource(&s, source ++ "513}); }", "start", 42);
    try testing.expectError(error.OutOfRange, s.compile(source ++ "32768}); }", "start"));
}

test "a projected factory alias retains its integer capture in a constant" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Cells(comptime n: comptime_int) type {
        \\    return struct { pub const count = n + 1; };
        \\}
        \\fn Line(comptime n: comptime_int) type {
        \\    return struct { const Items = Cells(n); };
        \\}
        \\fn Page(comptime n: comptime_int) type {
        \\    return struct {
        \\        const Row = Line(n);
        \\        const Items = Row.Items;
        \\        const width = Items.count + 2;
        \\        pub fn size() usize {
        \\            var buf: [width]u8 = undefined;
        \\            return (&buf).len;
        \\        }
        \\    };
        \\}
        \\export fn start() usize { return Page(4).size() + Page(9).size(); }
    , "start", 19);
}

test "a fallible array result retains the specialized length" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn row(comptime n: usize, fail: bool) error{Empty}![n]u8 {
        \\    if (fail) return error.Empty;
        \\    return @splat(42);
        \\}
        \\export fn start() u8 {
        \\    const bytes = row(5, false) catch return 1;
        \\    _ = row(3, true) catch return bytes[4];
        \\    return 2;
        \\}
    , "start", 42);
}

test "inline equality forwards a multiword error union peer type" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(
        \\fn sample(fail: bool) error{Absent}!u193 {
        \\    if (fail) return error.Absent;
        \\    return 0x1000000000000000000000000000000000000000000000007;
        \\}
        \\inline fn equal(a: anytype, b: anytype) !void {
        \\    const T = @TypeOf(a, b);
        \\    return inner(T, a, b);
        \\}
        \\fn inner(comptime T: type, a: T, b: T) !void {
        \\    if (try a != try b) return error.Mismatch;
        \\}
        \\test "same" { try equal(sample(false), 0x1000000000000000000000000000000000000000000000007); }
        \\test "high bit differs" { try equal(sample(false), 7); }
        \\test "failure" { try equal(sample(true), 7); }
    ));
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 1 }, "\x00\x01\x01");
}

test "inline equality forwards peer types to a type info switch" {
    var session: Session = .init(gpa);
    defer session.deinit();
    _ = try session.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try session.supply(
        \\pub inline fn equal(expected: anytype, actual: anytype) !void {
        \\    const T = @TypeOf(expected, actual);
        \\    return inner(T, expected, actual);
        \\}
        \\fn inner(comptime T: type, expected: T, actual: T) !void {
        \\    switch (@typeInfo(@TypeOf(actual))) {
        \\        .pointer => |p| @compileError(@tagName(p.size)),
        \\        .bool, .int, .comptime_int => {
        \\            if (actual != expected) return error.Mismatch;
        \\        },
        \\        else => @compileError("unexpected"),
        \\    }
        \\}
        \\fn value() u16 { return 300; }
        \\test "literal first" { try equal(300, value()); }
        \\test "literal last" { try equal(value(), 301); return error.SkipZigTest; }
        \\test "bool" { try equal(false, true); }
        \\test "two literals" { try equal(-1, -1); try equal(-1, 1); }
    ));
    try session.generate();
    const image = try session.finish();
    defer gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 1 }, "\x00\x01\x01\x01");
}

test "a namespace type query checks inline arguments without executing the call" {
    const prefix =
        \\export fn start() u8 {
        \\    const N = struct {
        \\        var calls: u8 = 0;
        \\        inline fn measure(n: u16) u32 { calls += 1; return n; }
        \\        const Result = @TypeOf(measure(
    ;
    const suffix =
        \\));
        \\    };
        \\    if (N.Result != u32) return 99;
        \\    return N.calls;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, prefix ++ "7" ++ suffix, "start", 0);
    try testing.expectError(error.ArgumentCount, s.begin(prefix ++ "7, 8" ++ suffix, "start"));
}

test "nested inline queries track imported edits without emitting the queried call" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn arg() u8 { return 20; }
        \\export fn start() u16 { return lib.outer(arg()) + comptime lib.outer(20); }
    };
    const helpers =
        \\pub inline fn outer(x: anytype) u16 { return nested(x); }
        \\inline fn nested(x: anytype) u16 {
        \\    const dep = @import("dep.zig");
        \\    const T = @TypeOf(dep.trap());
        \\    return dep.add(T, x) + delta;
        \\}
    ;
    const dep = "pub fn add(comptime T: type, x: T) T { return x + 1; }\n";
    var session: Session = .init(gpa);
    defer session.deinit();
    inline for (.{
        .{ .delta = "0", .ty = "u8", .answer = 42 },
        .{ .delta = "1", .ty = "u8", .answer = 44 },
        .{ .delta = "1", .ty = "u16", .answer = 44 },
    }) |case| {
        const sources = [_]Session.Source{
            root,
            .{ .path = "lib.zig", .bytes = helpers ++ "\nconst delta = " ++ case.delta ++ ";" },
            .{ .path = "dep.zig", .bytes = dep ++ "pub fn trap() " ++ case.ty ++ " { unreachable; }" },
        };
        const image = try session.compileFiles(&sources, "start");
        defer gpa.free(image);
        const calls = session.committed.?.units.get("start").?.relocations;
        try testing.expectEqual(2, calls.len);
        try testing.expectEqualStrings("root.zig:arg", calls[0].target);
        var clean: Session = .init(gpa);
        defer clean.deinit();
        const fresh = try clean.compileFiles(&sources, "start");
        defer gpa.free(fresh);
        try testing.expectEqualSlices(u8, fresh, image);
        if (tests.native) try tests.execute(image, .{ .exited = case.answer });
    }
}

test "comptime queries inspect runtime types without capturing their values" {
    var session: Session = .init(gpa);
    defer session.deinit();
    const source = id ++
        \\fn trap(x: u8) u8 { return x + 1; }
        \\fn f(x: u8) u8 {
        \\    const n = @as(u8, 42);
        \\    return comptime id(@TypeOf(trap(x), n), n);
        \\}
        \\export fn start() u8 { return f(255); }
    ;
    const image = try session.compile(source, "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    try testing.expectError(error.RuntimeArgument, session.compile(id ++
        \\fn f(x: u8) u8 { return comptime id(@TypeOf(x), x); }
        \\export fn start() u8 { return f(42); }
    , "start"));
}

test "query replay rechecks imported types after a signature edit" {
    const root: Session.Source = .{ .path = "root.zig", .bytes = id ++
        \\export fn start() u16 {
        \\    const T = @TypeOf(@import("dep.zig").trap());
        \\    return id(T, 300);
        \\}
    };
    var session: Session = .init(gpa);
    defer session.deinit();
    for (0..2) |_| {
        const image = try session.compileFiles(&.{ root, .{ .path = "dep.zig", .bytes = "pub fn trap() u16 { unreachable; }" } }, "start");
        defer gpa.free(image);
        try testing.expectEqual(1, session.committed.?.units.get("start").?.relocations.len);
    }
    try testing.expectError(error.ArgumentOutOfRange, session.compileFiles(&.{ root, .{ .path = "dep.zig", .bytes = "pub fn trap() u8 { unreachable; }" } }, "start"));
}

test "forward peer type through an error union wrapper" {
    var session = Session.init(gpa);
    defer session.deinit();
    _ = try session.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try session.supply(
        \\pub fn equal(expected: anytype, actual: anytype) !void {
        \\    const T = @TypeOf(expected, actual);
        \\    return inner(T, expected, actual);
        \\}
        \\fn inner(comptime T: type, expected: T, actual: T) !void {
        \\    if (expected != actual) return error.Mismatch;
        \\}
        \\test "pass" { try equal(@as(u8, 200), @as(u16, 200)); }
        \\test "fail" { try equal(true, false); }
    ));
    try session.generate();
    const image = try session.finish();
    defer gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 1 }, "\x00\x01");
}

test "peer type forwards scalar arguments and shares the explicit instance" {
    const source = id ++
        \\fn inner(comptime T: type, a: T, b: T) bool { return a == b; }
        \\fn equal(expected: anytype, actual: anytype) bool {
        \\    const T = @TypeOf(expected, actual);
        \\    return inner(T, expected, actual);
        \\}
        \\export fn start() i16 {
        \\    const a = @as(u8, 255);
        \\    const b = @as(i16, 255);
        \\    const T = @TypeOf(a, b);
        \\    const U: type = T;
        \\    const B = @TypeOf(true);
        \\    if (!equal(a, b)) return 1;
        \\    if (!equal(b, a)) return 2;
        \\    if (!equal(@as(B, true), true)) return 3;
        \\    return id(U, @as(U, -258)) + id(i16, 300);
        \\}
    ;
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(source, "start");
    defer gpa.free(image);
    try testing.expectEqual(7, session.committed.?.units.count());
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "type queries check calls without running them and replay signature changes" {
    const body = id ++
        \\export fn start() u16 {
        \\    const T = @TypeOf(trap(255) + 1);
        \\    return id(T, 42);
        \\}
    ;
    var session = Session.init(gpa);
    defer session.deinit();
    inline for (.{
        .{ "fn trap(x: u8) u8 { return x + 1; }\n", 0 },
        .{ "fn trap(x: u8) u8 { return x + 2; }\n", 2 },
        .{ "fn trap(x: u8) u16 { return x + 2; }\n", 0 },
        .{ "const pad = true; fn trap(x: u8) u16 { return x + 2; }\n", 3 },
    }) |case| {
        const image = try session.compile(case[0] ++ body, "start");
        defer gpa.free(image);
        try testing.expectEqual(case[1], session.committed.?.reused);
        try testing.expectEqual(1, session.committed.?.units.get("start").?.relocations.len);
        var clean = Session.init(gpa);
        defer clean.deinit();
        const fresh = try clean.compile(case[0] ++ body, "start");
        defer gpa.free(fresh);
        try testing.expectEqualSlices(u8, fresh, image);
        if (tests.native) try tests.execute(image, .{ .exited = 42 });
    }
    try testing.expectError(error.ArgumentOutOfRange, session.compile("fn trap(x: i8) i16 { return x; }\n" ++ body, "start"));
}

test "array pointer peers retain only shared bounds, mutability and sentinels" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var a: [4:99]i32 = undefined;
        \\    const b: [5]i32 = undefined;
        \\    var p: [*]i32 = undefined;
        \\    _ = &p;
        \\    if (@TypeOf(&a, p) != [*]i32 or @TypeOf(p, &a) != [*]i32) return 1;
        \\    if (@TypeOf(&a, &b) != []const i32 or @TypeOf(&b, &a) != []const i32) return 2;
        \\    if (@TypeOf(&b, p) != [*]const i32 or @TypeOf(p, &b) != [*]const i32) return 3;
        \\    if (@TypeOf(&a, &b, p) != [*]const i32 or @TypeOf(p, &b, &a) != [*]const i32) return 4;
        \\    return 42;
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var a: [4:0]u8 = undefined;
        \\    const b: [4]u8 = undefined;
        \\    var p: [*:0]u8 = undefined;
        \\    _ = &p;
        \\    const q: [*]const u8 = "ok";
        \\    const c: [*c]u8 = &a;
        \\    comptime {
        \\        if (@TypeOf(&a, p) != [*:0]u8 or @TypeOf(p, &a) != [*:0]u8) unreachable;
        \\        if (@TypeOf(&a, &b) != *const [4]u8 or @TypeOf(&b, &a) != *const [4]u8) unreachable;
        \\        if (@TypeOf(p, q) != [*]const u8 or @TypeOf(q, p) != [*]const u8) unreachable;
        \\        if (@TypeOf(c, q) != [*c]const u8 or @TypeOf(q, c) != [*c]const u8) unreachable;
        \\    }
        \\    return 42;
        \\}
    , "start", 42);
}

test "many pointer peers select the address from the taken arm" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(t: bool, p: [*]const u8) u8 {
        \\    var a: [2]u8 = undefined;
        \\    a[1] = 7;
        \\    const x = if (t) &a else p;
        \\    const y = if (t) p else &a;
        \\    if (@TypeOf(x) != [*]const u8 or @TypeOf(y) != [*]const u8) return 0;
        \\    return x[1] * 2 + y[1];
        \\}
        \\export fn start() u8 {
        \\    return if (pick(true, "ab") == 112 and pick(false, "aa") == 201) 42 else 0;
        \\}
    , "start", 42);
}

test "C peers combine qualifiers before choosing a pointer representation" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn pick(t: bool) u8 {
        \\    var buf = "a".*;
        \\    const c: [*c]u8 = &buf;
        \\    const many: [*:0]allowzero const u8 = "b";
        \\    const one: *volatile u8 = &buf[0];
        \\    const raw: [*]volatile u8 = &buf;
        \\    comptime {
        \\        if (@TypeOf(many, one, c) != [*c]const volatile u8) unreachable;
        \\        if (@TypeOf(c, one, many) != @TypeOf(one, c, many)) unreachable;
        \\        if (@TypeOf(many, raw) != [*]allowzero const volatile u8) unreachable;
        \\    }
        \\    const r = if (t) c else many;
        \\    const q = switch (r[0]) { 'a' => one, 'b' => many, else => c };
        \\    if (@TypeOf(r) != [*c]const u8 or @TypeOf(q) != [*c]const volatile u8) return 0;
    ;
    const suffix =
        \\    return @volatileCast(q)[0];
        \\}
        \\export fn start() u8 {
        \\    return if (pick(true) == 'a' and pick(false) == 'b') 42 else 0;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "_ = @TypeOf(one, many);" ++ suffix, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "r[0] = 0;" ++ suffix, "start"));
}

test "indexed pointer peers select one address and keep only common guarantees" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn pick(i: u8) u8 {
        \\    var buf align(4) = "ab".*;
        \\    const p: [*:0]align(4) u8 = &buf;
        \\    var values = .{ p, @as(*const [2]u8, "cd"), @as([*:0]const u8, "ef") };
        \\    _ = &values;
        \\    comptime {
        \\        if (@TypeOf(values[2], values[0]) != [*:0]align(1) const u8) unreachable;
        \\        if (@TypeOf(values[1], values[0], values[2]) != [*]align(1) const u8) unreachable;
        \\    }
        \\    const r = switch (i) { 0 => values[0], 1 => values[1], else => values[2] };
        \\    if (@TypeOf(r) != [*]align(1) const u8) return 0;
    ;
    const suffix =
        \\    return r[1];
        \\}
        \\export fn start() u8 {
        \\    return if (pick(0) == 'b' and pick(1) == 'd' and pick(2) == 'f') 42 else 0;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ suffix, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "r[0] = 0;" ++ suffix, "start"));
}

test "volatile array peers require explicit qualifier removal and retain alignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn pick(i: u8) u8 {
        \\    var x align(4) = "ax".*;
        \\    var y align(4) = "by".*;
        \\    var z align(4) = "cz".*;
        \\    const a: [*:0]align(4) const u8 = &x;
        \\    const b: *align(2) volatile [2:0]u8 = &y;
        \\    const c: [*:0]allowzero align(4) u8 = &z;
        \\    const r = switch (i) { 0 => b, 1 => c, else => a };
        \\    comptime {
        \\        if (@TypeOf(a, b, c) != [*:0]allowzero align(2) const volatile u8) unreachable;
        \\        if (@TypeOf(r) != @TypeOf(c, b, a)) unreachable;
        \\    }
    ;
    const reify =
        \\    const T = comptime blk: {
        \\        const p = @typeInfo(@TypeOf(r)).pointer;
        \\        break :blk @Pointer(p.size, .{
        \\            .@"const" = p.attrs.@"const",
        \\            .@"volatile" = p.attrs.@"volatile",
        \\            .@"align" = p.attrs.@"align",
        \\            .@"addrspace" = p.attrs.@"addrspace",
        \\        }, p.child, p.sentinel());
        \\    };
    ;
    const suffix =
        \\    const q = @volatileCast(@as(T, @ptrCast(r)));
        \\    if (@TypeOf(q) != [*:0]align(2) const u8) return 0;
        \\    return q[1];
        \\}
        \\export fn start() u8 {
        \\    return if (pick(0) == 'y' and pick(1) == 'z' and pick(2) == 'x') 42 else 0;
        \\}
    ;
    const files = reflectionFiles(prefix ++ reify ++ suffix);
    try tests.checkFiles(&s, &files, "start", 42);
    inline for (.{ "align(2) const", "align(4) const volatile", "align(2) volatile" }) |attrs| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const T = [*:0]" ++ attrs ++ " u8;" ++ suffix, "start"));
    }
    s.gpa.free(try s.compile(
        \\fn leak(i: u8) [*:0]const u8 {
        \\    var y align(2) = "by".*;
        \\    const b: *align(2) volatile [2:0]u8 = &y;
        \\    const a: [*:0]const u8 = "ax";
        \\    const r = switch (i) { 0 => b, else => a };
        \\    return @volatileCast(r);
        \\}
        \\export fn start() u8 { return leak(0)[0]; }
    , "start"));
}

test "a read-only peer prevents writes in either arm order" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    var t = true;
        \\    _ = &t;
        \\    var a: [2]u8 = "ab".*;
    ;
    inline for (.{ " &a else b", " b else &a" }) |arms| {
        const tail = "; const p = if (t)" ++ arms ++ "; p[0] = 1; return a[0]; }";
        try tests.checkSource(&s, prefix ++ "const b: [*]u8 = &a" ++ tail, "start", 1);
        try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "const b: [*]const u8 = &a" ++ tail, "start"));
    }
}

test "many pointers cannot absorb a slice or change element type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    var a: [2]u8 = undefined;
        \\    const s: []u8 = &a;
        \\    const p: [*]u8 = &a;
        \\    const c: [*c]u8 = &a;
        \\    var q: [*]i8 = undefined;
        \\    _ = &q;
        \\    _ = .{ s, p, c };
        \\    return @sizeOf(@TypeOf(
    ;
    inline for (.{ "s, p", "p, s", "&a, q", "q, &a", "p, q", "q, p", "&a, p, c", "c, p, &a" }) |args| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ args ++ ")); }", "start"));
    }
}

test "peer types use all operands and reject incompatible runtime types" {
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(id ++
        \\fn choose(x: i8, y: u8) i16 {
        \\    const T = @TypeOf(x, y, @as(i16, 0));
        \\    return id(T, x) + @as(@TypeOf(y), 50);
        \\}
        \\export fn start() i16 { return choose(-8, 0); }
    , "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    try testing.expectError(error.UnsupportedMixedSign, session.compile(
        \\fn choose(x: i8, y: u8) i16 { return @as(@TypeOf(x, y), 0); }
        \\export fn start() i16 { return choose(-8, 0); }
    , "start"));
    try testing.expectError(error.TypeMismatch, session.compile("export fn start() u8 { const T = @TypeOf(true, 1); return @as(T, 1); }", "start"));
    try testing.expectError(error.ArgumentOutOfRange, session.compile(id ++ "export fn start() u16 { return id(@TypeOf(@as(u8, 1), 300), 256); }", "start"));
}

test "known integer peers keep the first widest type and literals stay comptime" {
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(
        \\export fn start() i16 {
        \\    const I = @TypeOf(@as(i8, 1), @as(u8, 2));
        \\    const U = @TypeOf(@as(u8, 1), @as(i8, 2));
        \\    const N = @TypeOf(42);
        \\    return @as(i16, @as(I, -100)) + @as(U, 200) - @as(N, 58);
        \\}
    , "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    try testing.expectError(error.TypeMismatch, session.compile("export fn start() u8 { const T: type = 1; return @as(T, 42); }", "start"));
}

test "aliases keep usize distinct from u64 across revisions" {
    const body = id ++
        \\fn forward(x: anytype) u64 { const T = @TypeOf(x); return id(T, x); }
        \\export fn start() u64 {
        \\    const U = Alias;
        \\    return forward(@as(U, 20)) + forward(@as(u64, 22));
        \\}
    ;
    var session = Session.init(gpa);
    defer session.deinit();
    inline for (.{ .{ "const Alias = usize;\n", 5 }, .{ "const Alias = u64;\n", 3 } }) |case| {
        const image = try session.compile(case[0] ++ body, "start");
        defer gpa.free(image);
        try testing.expectEqual(case[1], session.committed.?.units.count());
        if (tests.native) try tests.execute(image, .{ .exited = 42 });
    }
}

test "imported tagged results retain nested payload layouts and borrows" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Code = enum(u32) { ok, bad };
        \\pub const Node = union(enum) {
        \\    empty, code: Code, real: f128,
        \\    number: union(enum) { small: i32, bytes: []const u8 },
        \\    count:
    ;
    const tail =
        \\, };
        \\pub fn get(n: u8) Node {
        \\    if (n == 0) return .{ .code = .ok };
        \\    return .{ .count = 42 };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() u8 {
        \\    if (api.get(0).code != .ok) return 1;
        \\    return @intCast(api.get(1).count);
        \\}
        },
        .{ .path = "api.zig", .bytes = head ++ "u21" ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = head ++ "u5" ++ tail;
    try testing.expectError(error.OutOfRange, s.beginFiles(&files, "start"));
    files[1].bytes = head ++
        \\u21, };
        \\pub fn get(n: u8) Node {
        \\    const local = [_]u8{n};
        \\    return .{ .number = .{ .bytes = &local } };
        \\}
    ;
    s.gpa.free(try s.compileFiles(&files, "start"));
}

test "ordinary union arguments carry extended floats at runtime" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { empty, real: f128 };
        \\fn read(v: Value) u8 {
        \\    return if (v.real == 1.5) 17 else if (v.real == -2.5) 25 else 1;
        \\}
        \\export fn start() u8 {
        \\    return read(.{ .real = 1.5 }) + read(.{ .real = -2.5 });
        \\}
    , "start", 42);
}

test "switch captures both words of extended floats in union storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Key = union(enum) { small: u8, big: f80, bigger: f128 };
        \\fn read(k: *const Key) u8 {
        \\    switch (k.*) {
        \\        .small => |x| return x,
        \\        .big => |x| return if (@as(u80, @bitCast(x)) == 0x3fff8000000000000001) 17 else 1,
        \\        .bigger => |x| return if (@as(u128, @bitCast(x)) == 0x40000000000000000000000000000003) 25 else 2,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    return read(&.{ .big = 0x1.0000000000000002p0 }) + read(&.{ .bigger = 0x1.0000000000000000000000000003p1 });
        \\}
    , "start", 42);
}

test "imported union literals carry extended floats through mutable storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Value = @import("api.zig").Value;
        \\fn check(n: f32) u8 {
        \\    var v = Value{ .real = 1.5 };
        \\    if (v.real != 1.5) return 1;
        \\    v = Value{ .real = n };
        \\    return if (v.real == -2.5) 42 else 2;
        \\}
        \\export fn start() u8 { return check(-2.5); }
        },
        .{ .path = "api.zig", .bytes = "pub const Value = union(enum) { empty, real: f128 };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "extended float union results widen values and preserve array bits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Value = union(enum) { empty, real: f128 };
        \\fn make(n: f32) Value { return .{ .real = n }; }
        \\fn decode(words: []const u32) Value { return .{ .real = @bitCast(words[0..
    ;
    const tail =
        \\].*) }; }
        \\export fn start() u8 {
        \\    const value = make(-2.5);
        \\    if (value.real != -2.5) return 1;
        \\    const words = [_]u32{ 1, 2, 3, 0x3fff0000 };
        \\    const bits: u128 = @bitCast(decode(&words).real);
        \\    return if (bits == 0x3fff0000000000030000000200000001) 42 else 0;
        \\}
    ;
    try tests.checkSource(&s, head ++ "4" ++ tail, "start", 42);
    try testing.expectError(error.InvalidBitCast, s.begin(head ++ "3" ++ tail, "start"));
}

test "tagged payloads borrow a non-exhaustive enum view of backing integers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Key = enum(u32) { _ };
        \\const Value = union(enum) { empty, data: struct { keys: []const Key, bias: u32 } };
        \\fn make(words: []const u32) Value {
    ;
    const tail =
        \\}
        \\export fn start() u8 {
        \\    const data = make(&.{ 7, 39 }).data;
        \\    if (data.keys.len != 2) return 1;
        \\    return @intCast(@backingInt(data.keys[1]) + data.bias);
        \\}
    ;
    var files = [_]Session.Source{.{ .path = "root.zig", .bytes = head ++ "return .{ .data = .{ .keys = @ptrCast(words), .bias = 3 } };" ++ tail }};
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "return .{ .data = .{ .keys = words, .bias = 3 } };" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ "const local = [_]u32{words[0]}; return .{ .data = .{ .keys = @ptrCast(local[0..]), .bias = 3 } };" ++ tail;
    s.gpa.free(try s.compileFiles(&files, "start"));
}

test "undefined qualified tagged union local receives a payload through its address" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Api = struct { const Errors = error{Bad} || error{Other}; };
        \\const Report = struct {
        \\    const File = struct { const Offset = enum(u32) { _ }; };
        \\    const Result = union(enum) {
        \\        fail: Api.Errors, detail: Detail, number: u32,
        \\        const Detail = struct { offset: File.Offset, err: anyerror };
        \\    };
        \\};
        \\fn fill(out: *Report.Result, n: u32) void { out.* = .{ .number = n }; }
        \\export fn start() u32 {
        \\    var result: Report.Result = undefined;
        \\    fill(&result, 42);
        \\    return result.number;
        \\}
    , "start", 42);
}

test "sibling extern layout honors field alignment through imports" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const data = @import("data.zig");
        \\const Table = struct {
        \\    const Entry = extern struct {
        \\        value: data.Word align(1), tag: u8,
        \\        const Offset = enum(u8) {
        \\            _,
        \\            fn end() u8 { return @offsetOf(Entry, "tag") + @sizeOf(Entry); }
        \\        };
        \\    };
        \\    fn score(n: u8) u8 { return n * @alignOf(Entry) + Entry.Offset.end(); }
        \\};
        \\export fn start() u8 { return Table.score(33); }
        },
        .{ .path = "data.zig", .bytes =
        \\pub const Word = u32;
        },
    }, "start", 42);
}

test "enum backed index selects a global enum field slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const limit = 254;
        \\const Node = struct {
        \\    const Index = enum(u8) { _ };
        \\    const Link = enum(u8) { none = limit + 1, _ };
        \\    fn at(i: Node.Index) *Node.Link { return &table.slots[@backingInt(i)]; }
        \\};
        \\const Table = struct { slots: [3]Node.Link };
        \\var table: Table = .{ .slots = undefined };
        \\export fn start() u8 {
        \\    @atomicStore(Node.Link, Node.at(@fromBackingInt(2)), @fromBackingInt(42), .monotonic);
        \\    @atomicStore(Node.Link, Node.at(@fromBackingInt(0)), .none, .monotonic);
        \\    return @backingInt(@atomicLoad(Node.Link, Node.at(@fromBackingInt(2)), .monotonic));
        \\}
    , "start", 42);
}

test "qualified enum pointer result keeps the addressed slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Node = struct {
        \\    const Parent = enum(u8) { none = 255, _ };
        \\    fn parent(i: usize) *Node.Parent { return &table.slots[i]; }
        \\};
        \\const Table = struct { slots: [2]Node.Parent };
        \\var table: Table = .{ .slots = undefined };
        \\export fn start() u8 {
        \\    const slot = Node.parent(1);
        \\    @atomicStore(Node.Parent, Node.parent(1), @fromBackingInt(42), .monotonic);
        \\    return @backingInt(@atomicLoad(Node.Parent, slot, .monotonic));
        \\}
        },
    }, "start", 42);
}

test "optional qualified packed result preserves the payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Ipc = struct {
        \\    const Index = packed struct(u32) { slot: u8, generation: u24 };
        \\};
        \\fn get(n: u32) ?Ipc.Index {
        \\    return if (n != 0) @bitCast(n) else null;
        \\}
        \\export fn start() u8 {
        \\    if (get(0) != null) return 1;
        \\    const i = get(0x12342a) orelse return 2;
        \\    return i.slot;
        \\}
        },
    }, "start", 42);
}

test "atomic packed array element keeps its declared type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Cell = packed struct(u32) { low: u8, high: u24 };
        \\const Table = struct { cells: [2]Cell, last: Cell };
        \\var table: Table = .{ .cells = undefined, .last = undefined };
        \\fn swap(i: usize) u8 {
        \\    @atomicStore(Cell, &table.cells[i], .{ .low = 37, .high = 1 }, .monotonic);
        \\    const old = @atomicRmw(Cell, &table.cells[i], .And, .{ .low = 15, .high = 0 }, .release);
        \\    const last = &table.last;
        \\    @atomicStore(Cell, last, old, .monotonic);
        \\    return @atomicLoad(Cell, last, .monotonic).low + @atomicLoad(Cell, &table.cells[i], .monotonic).low;
        \\}
        \\export fn start() u8 {
        \\    return swap(1);
        \\}
        },
    }, "start", 42);
}

test "nested enum method returns a qualified sibling enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct {
        \\    const Declaration = struct {
        \\        const Info = struct { const Kind = enum { a, b }; };
        \\        const Flags = struct {
        \\            const Id = enum { one, two,
        \\                fn kind(id: Id) Declaration.Info.Kind { return if (id == .one) .a else .b; }
        \\            };
        \\        };
        \\    };
        \\};
        \\export fn start() u8 {
        \\    const id: Outer.Declaration.Flags.Id = .two;
        \\    return if (id.kind() == .b) 42 else 0;
        \\}
    , "start", 42);
}

test "nested enum method returns a pointer to its enclosing record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Table = @import("api.zig").Table;
        \\export fn start() u8 {
        \\    var data = [_]u8{ 13, 42 };
        \\    const off: Table.Entry.Offset = @fromBackingInt(1);
        \\    return off.get(&data).value;
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\pub const Table = struct {
        \\    pub const Entry = extern struct {
        \\        value: u8,
        \\        pub const Offset = enum(u32) {
        \\            _,
        \\            pub fn get(off: Offset, data: []u8) *Entry {
        \\                return @constCast(getConst(off, data));
        \\            }
        \\            fn getConst(off: Offset, data: []const u8) *const Entry {
        \\                return @ptrCast(@alignCast(data[@backingInt(off)..][0..@sizeOf(Entry)]));
        \\            }
        \\        };
        \\    };
        \\};
        },
    }, "start", 42);
}

test "imported options carry a nullable record in a tagged payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Table = @import("api.zig").Table;
        \\export fn start() u32 {
        \\    const missing = comptime Table.read(.{});
        \\    return missing + Table.read(.{}) + Table.read(.{ .handle = .{ .entry = .{ .n = 28 } } });
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\const Data = @import("data.zig");
        \\pub const Table = struct {
        \\    const Handle = union(enum) { empty, entry: ?Data.Entry };
        \\    const Detail = struct { entry: Data.Entry };
        \\    const Options = struct { handle: Handle = .{ .entry = null }, detail: ?Detail = null };
        \\    pub fn read(opts: Options) u32 {
        \\        const entry = opts.handle.entry orelse return 7;
        \\        return entry.n;
        \\    }
        \\};
        },
        .{ .path = "data.zig", .bytes =
        \\pub const Entry = struct { n: u32 };
        },
    }, "start", 42);
}

test "imported fallible result uses a sibling enum in a tagged payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Table = @import("api.zig").Table;
        \\export fn start() u32 {
        \\    var diag: Table.Diagnostic = undefined;
        \\    const result = Table.read(&diag, 40) catch return 0;
        \\    return @backingInt(result.found) + diag.extra;
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\pub const Table = struct {
        \\    const Entry = struct { pub const Offset = enum(u32) { _ }; };
        \\    pub const Result = union(enum) { empty, found: Entry.Offset };
        \\    pub const Diagnostic = union(enum) { empty, extra: u32 };
        \\    pub fn read(diag: *Diagnostic, n: u32) error{Bad}!Result {
        \\        diag.* = .{ .extra = 2 };
        \\        return .{ .found = @fromBackingInt(n) };
        \\    }
        \\};
        },
    }, "start", 42);
}

test "imported fallible result uses a sibling enum directly" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Table = @import("api.zig").Table;
        \\export fn start() u32 {
        \\    const index = Table.read(42) catch return 0;
        \\    return @backingInt(index);
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\pub const Table = struct {
        \\    const Entry = struct { pub const Index = enum(u32) { _ }; };
        \\    pub fn read(n: u32) error{Bad}!Entry.Index { return @fromBackingInt(n); }
        \\};
        },
    }, "start", 42);
}

test "qualified union annotations check the producer's declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const api = @import("api.zig");
        \\export fn start() u8 {
        \\    const result: api.
    ;
    const tail =
        \\ = api.read(42);
        \\    return result.number;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "Value" ++ tail },
        .{ .path = "api.zig", .bytes =
        \\pub const Value = union(enum) { empty, number: u8 };
        \\pub const Other = union(enum) { empty, number: u8 };
        \\pub fn read(n: u8) Value { return .{ .number = n }; }
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "Other" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "comptime tuple arrays store reflected names and nominal enum values" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Pair = enum(u8) { small = 3, large = 37 };
        \\export fn start() u8 { return read(Pair); }
        \\inline fn score(comptime rows: anytype) u8 {
        \\    comptime {
        \\        return @backingInt(rows[1][1]) + @as(u8, @intCast(rows[0][0].len));
        \\    }
        \\}
        \\fn read(T: type) u8 {
        \\    const info = @typeInfo(T).@"enum";
        \\    comptime var rows: [info.field_names.len]struct { []const u8, T } = undefined;
    ;
    const tail =
        \\    return score(rows);
        \\}
    ;
    try tests.checkSource(&s, head ++
        \\    inline for (info.field_names, info.field_values, 0..) |name, value, i| {
        \\        rows[i] = .{ name, @fromBackingInt(@intCast(value)) };
        \\    }
    ++ tail, "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(head ++ "rows[0] = .{ \"small\", .small };" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "rows[1] = .{ \"large\", 37 };" ++ tail, "start"));
}

test "type function selects a for else return only on exhaustion" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Dense(comptime E: type) type {
        \\    for (@typeInfo(E).@"enum".field_values, 0..) |v, i| {
        \\        if (v != i) break;
        \\    } else {
        \\        return E;
        \\    }
        \\    return u8;
        \\}
        \\export fn start() u8 {
        \\    const E = enum { a, b };
        \\    if (Dense(E) != E) return 1;
        \\    if (Dense(enum(u8) { a, b = 3 }) != u8) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a reflected pointer sentinel remains constant in a slice bound" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime T: type) u8 {
        \\    const info = @typeInfo(T).pointer;
        \\    if (info.sentinel_ptr) |ptr| {
        \\        const end = @as(*align(1) const info.child, @ptrCast(ptr)).*;
        \\        var buf = [_]u8{ 40, 40 };
        \\        const view = buf[0..1 :end];
        \\        return view[view.len];
        \\    }
        \\    return 2;
        \\}
        \\export fn start() u8 { return read([:40]const u8) + read([]const u8); }
    , "start", 42);
}

test "reflected array sentinel survives optional pointer cast and slice reification" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn View(comptime P: type) type {
        \\    const p = @typeInfo(P).pointer;
        \\    const a = @typeInfo(p.child).array;
        \\    const end: ?*const a.child = @ptrCast(@alignCast(a.sentinel_ptr));
        \\    return @Pointer(.slice, p.attrs, a.child, if (end) |v| v.* else null);
        \\}
        \\export fn start() u8 {
        \\    if (View(*[7]i32) != []i32) return 1;
        \\    if (View(*const [2:37]u16) != [:37]const u16) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "reflected function child alignment resolves through a field load" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn alignOf(comptime T: type) comptime_int {
        \\    const p = @typeInfo(T).pointer;
        \\    return p.attrs.@"align" orelse @alignOf(p.child);
        \\}
        \\export fn start() u8 { return alignOf(*const fn() void); }
    , "start", 1);
}

test "reflected enum slices cannot load comptime integers at runtime" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.RuntimeArgument, s.compile(
        \\fn read(a: anytype) u8 { return a[1]; }
        \\export fn start() u8 { return read(@typeInfo(enum(u8) { a,b = 7 }).@"enum".field_values); }
    , "start"));
}

test "reflected enum slices distinguish runtime pointers from interned constants" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn same(a: anytype, b: anytype) bool {
        \\    return equal(@TypeOf(a, b), a, b);
        \\}
        \\fn equal(comptime T: type, a: T, b: T) bool {
        \\    return @typeInfo(@TypeOf(a)).pointer.size == .slice and a.ptr == b.ptr and a.len == b.len;
        \\}
        \\inline fn ptrEqual(a: anytype, b: anytype) bool { return a.ptr == b.ptr; }
        \\fn forward(a: anytype, b: anytype) bool { return ptrEqual(a, b); }
        \\fn known(comptime a: anytype, comptime b: anytype) bool { return a.ptr == b.ptr; }
        \\export fn start() u8 {
        \\    const x = @typeInfo(enum(u8) { a, b = 7 }).@"enum";
        \\    const y = @typeInfo(enum(u8) { a, c = 7 }).@"enum";
        \\    const z = @typeInfo(enum(u8) { a, b = 9 }).@"enum";
        \\    if (!same(x.field_names, z.field_names)) return 1;
        \\    if (same(x.field_names, y.field_names)) return 2;
        \\    if (!same(x.field_values, y.field_values)) return 3;
        \\    if (comptime same(x.field_values, z.field_values)) return 4;
        \\    if (!same(x.field_values, z.field_values)) return 5;
        \\    if (ptrEqual(x.field_values, z.field_values)) return 6;
        \\    if (known(x.field_values, z.field_values)) return 7;
        \\    const one = @typeInfo(enum { only }).@"enum".field_values;
        \\    if (!forward(x.field_values, one)) return 8;
        \\    if (same(x.field_values, one)) return 9;
        \\    return 42;
        \\}
    , "start", 42);
}

test "slice reflection preserves the specialized record child" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return struct { x: T }; }
        \\fn inspect(memory: anytype) u8 {
        \\    const info = @typeInfo(@TypeOf(memory)).pointer;
        \\    if (info.size != .slice or info.child != Box(u32)) return 1;
        \\    if (info.child == Box(i32)) return 2;
        \\    return @alignOf(info.child);
        \\}
        \\export fn start() u8 {
        \\    var data: [2]Box(u32) = undefined;
        \\    const slice: []Box(u32) = &data;
        \\    return inspect(slice);
        \\}
    , "start", 4);
}

test "a computed factory field uses the reified record layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Row(comptime T: type) type {
        \\    return @Struct(.auto, null, &.{"x"}, &.{T}, &@splat(.{}));
        \\}
        \\fn Box(comptime T: type) type {
        \\    return struct { tag: u8, row: Row(T) };
        \\}
        \\export fn start() u8 { return @sizeOf(Box(u32)) + @sizeOf(Box(u8)); }
    , "start", 10);
}

test "a computed tuple field holds a slice of slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Items(comptime T: type) type {
        \\    var types: [1]type = undefined;
        \\    types[0] = []const T;
        \\    return @Tuple(&types);
        \\}
        \\fn Box(comptime T: type) type {
        \\    return struct { tag: u8, items: Items(T) };
        \\}
        \\export fn start() u8 { return @sizeOf(Box([]const u8)); }
    , "start", 24);
}

test "a comptime parameter's nested method selects a field on each iteration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Id = struct {
        \\    val: []const u8,
        \\    pub fn value(id: Id) []const u8 { return id.val; }
        \\};
        \\fn Box(comptime T: type) type { return struct { id: T }; }
        \\fn Payload(comptime T: type, comptime box: Box(T)) type {
        \\    const options = .{ .a = @as(u8, 7), .bc = @as(u8, 13) };
        \\    const item = @field(options, box.id.value());
        \\    return if (item == 13) u32 else u8;
        \\}
        \\fn Select(comptime T: type) type {
        \\    const boxes = [_]Box(T){ .{ .id = .{ .val = "a" } }, .{ .id = .{ .val = "bc" } } };
        \\    var count: usize = 0;
        \\    for (boxes) |_| count += 1;
        \\    var types: [count]type = undefined;
        \\    var n: usize = 0;
        \\    for (boxes) |box| {
        \\        const V = Payload(Id, box);
        \\        types[n] = V;
        \\        if (V == u32) return [n + 3]u8;
        \\        n += 1;
        \\    }
        \\    return [n]u8;
        \\}
        \\export fn start() u8 { return @sizeOf(Select(Id)); }
    , "start", 4);
}

test "a computed comptime parameter binds a factory record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct { value: T, name: ?[]const u8 = null };
        \\}
        \\fn Payload(comptime T: type, comptime box: Box(T)) type {
        \\    return if (box.value == 7) u32 else u8;
        \\}
        \\fn Select(comptime T: type) type {
        \\    const boxes = [_]Box(T){ .{ .value = 1 }, .{ .value = 0 }, .{ .value = 7, .name = "ok" } };
        \\    var count: usize = 0;
        \\    for (boxes) |box| {
        \\        if (box.value == 0) continue;
        \\        count += 1;
        \\    }
        \\    var types: [count]type = undefined;
        \\    var n: usize = 0;
        \\    for (boxes) |box| {
        \\        if (box.value == 0) continue;
        \\        const V = Payload(u8, box);
        \\        types[n] = V;
        \\        if (V == u32) return [n + 3]u8;
        \\        n += 1;
        \\    }
        \\    return [n]u8;
        \\}
        \\export fn start() u8 {
        \\    return @sizeOf(Select(u8));
        \\}
    , "start", 4);
}

test "a type factory counts filtered elements for an array dimension" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Width(comptime items: []const u8) type {
        \\    var n: usize = 0;
        \\    for (items) |item| {
        \\        if (item == 0) continue;
        \\        n += 1;
        \\    }
        \\    return [n]u8;
        \\}
        \\fn Box(comptime items: []const u8) type {
        \\    return struct { bytes: Width(items) };
        \\}
        \\fn size(x: u8) u8 {
        \\    return x + @sizeOf(Box(&.{ 1, 0, 2 }));
        \\}
        \\export fn start() u8 { return size(40); }
    , "start", 42);
}

test "a computed return type counts tuple fields inside a runtime caller" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Items(comptime items: []const u8) type {
        \\    var n: usize = 0;
        \\    for (items) |_| n += 1;
        \\    var types: [n]type = undefined;
        \\    types[0] = u8;
        \\    types[1] = u8;
        \\    types[2] = u8;
        \\    return @Tuple(&types);
        \\}
        \\fn make(comptime items: []const u8) Items(items) { return .{ 1, 2, 3 }; }
        \\fn size(x: u8) u8 { return x + make("abc")[2]; }
        \\export fn start() u8 { return size(39); }
    , "start", 42);
}

test "a local tuple type counts fields independently of its runtime argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Items(comptime items: []const u8) type {
        \\    var n: usize = 0;
        \\    for (items) |_| n += 1;
        \\    var types: [n]type = undefined;
        \\    types[0] = u8;
        \\    return @Tuple(&types);
        \\}
        \\fn make(comptime items: []const u8, x: u8) Items(items) {
        \\    var res: Items(items) = undefined;
        \\    res[0] = x;
        \\    return res;
        \\}
        \\export fn start() u8 { return make("a", 42)[0]; }
    , "start", 42);
}

test "a tuple return type counts frozen file records independently of runtime inputs" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Slot(comptime T: type) type { return struct { n: T, label: []const u8 }; }
        \\fn make(comptime s: []const u8) [s.len]Slot(u8) {
        \\    return .{ .{ .n = 7, .label = "first" }, .{ .n = 40, .label = "last" } };
        \\}
        \\const slots = make("ab");
        \\fn Items(comptime T: type, comptime rows: []const Slot(T)) type {
        \\    var n: usize = 0;
        \\    for (rows) |_| n += 1;
        \\    var types: [n]type = undefined;
        \\    types[0] = u8;
        \\    types[1] = u8;
        \\    return @Tuple(&types);
        \\}
        \\fn read(comptime T: type, comptime rows: []const Slot(T)) Items(T, rows) { return .{rows[1].n, rows[0].n}; }
        \\fn add(x: u8) u8 { return x + read(u8, &slots)[0]; }
        \\export fn start() u8 { return add(2); }
    , "start", 42);
}

test "inline iteration captures distinct frozen record copies at comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn Slot(comptime T: type) type { return struct { n: T, label: []const u8 }; }
        \\fn make(comptime s: []const u8) [s.len]Slot(u8) {
        \\    return .{ .{ .n = 7, .label = "first" }, .{ .n = 35, .label = "last" } };
        \\}
        \\const slots = make("ab");
        \\fn number(n: u8) u8 { return n; }
        \\fn Field(comptime T: type, comptime row: Slot(T)) type {
        \\    return if (row.n == 7) u8 else u16;
        \\}
        \\fn read(comptime T: type, comptime rows: []const Slot(T)) u8 {
        \\    var sum: u8 = 0;
        \\    inline for (rows) |row| {
    ;
    const tail =
        \\        sum += n;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 { return read(u8, &slots); }
    ;
    try tests.checkSource(&s, head ++ "const n = comptime number(row.n);" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "const n = @sizeOf(Field(T, row));" ++ tail, "start", 3);
    try testing.expectError(error.RuntimeArgument, s.compile(head ++
        \\var copy = row;
        \\copy.n += sum;
        \\const n = @sizeOf(Field(T, copy));
    ++ tail, "start"));
    try testing.expectError(error.RuntimeArgument, s.compile(head ++
        \\var copy = row;
        \\copy.n += sum;
        \\const n = comptime number(copy.n);
    ++ tail, "start"));
}

test "comptime type arrays preserve optional enum identity in a tuple" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Command = enum(u16) { help = 1, math = 42 };
        \\const Other = enum(u16) { help = 1, math = 42 };
        \\fn Items(comptime T: type) type {
        \\    var types: [1]type = undefined;
        \\    types[0] = ?T;
        \\    return @Tuple(&types);
        \\}
        \\fn clear(items: anytype) void {
        \\    inline for (items) |*item| {
        \\        switch (@typeInfo(@TypeOf(item.*))) {
        \\            .optional => item.* = null,
        \\            else => unreachable,
        \\        }
        \\    }
        \\}
        \\export fn start() u16 {
        \\    var items: Items(Command) = undefined;
        \\    items[0] = Command.help;
        \\    clear(&items);
        \\    if (items[0] != null) return 1;
        \\    var numbers: Items(isize) = undefined;
        \\    numbers[0] = 17;
        \\    clear(&numbers);
        \\    if (numbers[0] != null) return 2;
        \\    const slot = &items[0];
        \\    slot.* =
    ;
    const tail = ".math; return @intFromEnum(items[0] orelse return 0); }";
    try tests.checkSource(&s, source ++ " Command" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ " Other" ++ tail, "start"));
}

test "comptime type arrays retain each factory specialization in a tuple" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return struct { x: T }; }
        \\fn Pair() type {
        \\    var types: [2]type = undefined;
        \\    types[0] = Box(u8);
        \\    const v = Box(u32){ .x = 123 };
        \\    types[1] = @TypeOf(v);
        \\    return @Tuple(&types);
        \\}
        \\export fn start() u8 { return @sizeOf(Pair()); }
    , "start", 8);
}

test "inline pointer captures update distinct reified tuple fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return struct { x: T }; }
        \\fn Pair(comptime T: type) type {
        \\    var types: [2]type = undefined;
        \\    types[0] = Box(T);
        \\    types[1] = Box(T);
        \\    return @Tuple(&types);
        \\}
        \\fn Result(comptime T: type) type { return struct { pair: Pair(T) }; }
        \\fn fill(p: anytype) void { inline for (p, 0..) |*v, i| v.x = 20 + i; }
        \\export fn start() u8 {
        \\    var p: Pair(u8) = undefined;
        \\    fill(&p);
        \\    const r = Result(u8){ .pair = p };
        \\    const copy = Result(u8){ .pair = r.pair };
        \\    return p[0].x + copy.pair[p.len - 1].x;
        \\}
    , "start", 41);
}

test "reified tuples keep optional slices beside optional integers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Fields(comptime T: type) type {
        \\    var fields: [3]type = undefined;
        \\    fields[0] = ?u8;
        \\    fields[1] = ?u8;
        \\    fields[2] = ?T;
        \\    return @Tuple(&fields);
        \\}
        \\export fn start() u8 {
        \\    var row: Fields([]const u8) = undefined;
        \\    row[0] = 2;
        \\    row[1] = null;
        \\    row[2] = null;
        \\    const slot = &row[2];
        \\    if (slot.* != null) return 1;
        \\    slot.* = "(";
        \\    if (row[1] != null) return 3;
        \\    return row[0].? + row[2].?[0];
        \\}
    , "start", 42);
}

test "inline pointer captures write nested slices into a local tuple" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Slices() type {
        \\    var types: [2]type = undefined;
        \\    types[0] = [][]const u8;
        \\    types[1] = [][]const u8;
        \\    return @Tuple(&types);
        \\}
        \\fn empty() [][]const u8 { return &.{}; }
        \\export fn start() u8 {
        \\    var q: Slices() = undefined;
        \\    inline for (&q) |*slot| slot.* = empty();
        \\    return @intCast(42 + q[0].len + q[1].len);
        \\}
    , "start", 42);
}

test "comptime type arrays preserve reified struct identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Row(comptime T: type) type {
        \\    return @Struct(.auto, null, &.{"v"}, &.{T}, &@splat(.{}));
        \\}
        \\fn check() bool {
        \\    var types = [_]type{ u8, i8 };
        \\    for (0..2) |i| {
        \\        const T = Row(u8);
        \\        types[i] = T;
        \\    }
        \\    return types[0] == Row(u8) and types[1] != Row(i8);
        \\}
        \\export fn start() u8 { return if (comptime check()) 42 else 0; }
    , "start", 42);
}

test "a nested record default resolves its tag annotation in the enclosing type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Scope = struct {
        \\    const Tag = enum(u8) { namespace = 42, other = 1 };
        \\    const Wrong = enum(u8) { namespace = 42, other = 1 };
        \\    tag: Tag,
        \\    const Namespace = struct {
        \\        const base_tag:
    ;
    const tail =
        \\ = .namespace;
        \\        base: Scope = Scope{ .tag = base_tag },
        \\    };
        \\};
        \\export fn start() u8 {
        \\    const ns: Scope.Namespace = .{};
        \\    return @intFromEnum(ns.base.tag);
        \\}
    ;
    try tests.checkSource(&s, head ++ "Tag" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Wrong" ++ tail, "start"));
}

test "a nested method initializes a sibling record by its local name" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Box = struct {
        \\    const Inner = struct {
        \\        const Pair = struct { a: u8, b: u8 };
        \\        fn read(n: u8) u8 {
        \\            const p: Pair = .{ .a = n, .b = 2 };
        \\            return p.a + p.b;
        \\        }
        \\    };
        \\};
        \\export fn start() u8 { return Box.Inner.read(40); }
    , "start", 42);
}

test "a qualified record local receives the success of a terminating catch" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Box = @This();
        \\const Item = struct {
        \\    n: u8,
        \\    fn init(n: u8) error{Negative}!Item {
        \\        if (n == 0) return error.Negative;
        \\        return .{ .n = n };
        \\    }
        \\};
        \\fn read(n: u8) u8 {
        \\    var x: Box.Item = Box.Item.init(n) catch |err| {
        \\        _ = @errorName(err);
        \\        return 2;
        \\    };
        \\    x.n += 1;
        \\    return x.n;
        \\}
        \\export fn start() u8 { return read(0) + read(39); }
    , "start", 42);
}

test "destructuring a labeled block projects its array after the loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const a, const b = label: {
        \\        var r: [2]u8 = undefined;
        \\        for (0..2) |i| r[i] = @intCast(13 + i);
        \\        break :label r;
        \\    };
        \\    return a + b * 2 + 1;
        \\}
    , "start", 42);
}

test "a reified union payload keeps pointers inside its tagged field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { none, number: u8, next: *const u8 };
        \\const Config = struct { settings: Value };
        \\const Open = struct { name: []const u8 };
        \\const Tag = enum { config, open, exit };
        \\fn Pick(comptime i: usize) type { return switch (i) { 0 => Config, 1 => Open, else => void }; }
        \\fn Make() type {
        \\    const names: []const []const u8 = &.{ "config", "open", "exit" };
        \\    var types: [names.len]type = undefined;
        \\    for (&types, 0..) |*ty, i| ty.* = Pick(i);
        \\    return @Union(.auto, Tag, names, &types, &@splat(.{}));
        \\}
        \\const Params = Make();
        \\fn Message(comptime P: type) type {
        \\    return union(enum) {
        \\        notice: Notice,
        \\        id: u8,
        \\        const Msg = @This();
        \\        const Notice = struct { params: P };
        \\        fn parse(kind: u8, text: []const u8) error{Bad}!Msg {
        \\            return switch (kind) {
        \\                0 => error.Bad,
        \\                1 => .{ .notice = .{ .params = .{ .config = .{ .settings = .{ .number = 31 } } } } },
        \\                2 => .{ .notice = .{ .params = .{ .open = .{ .name = text } } } },
        \\                3 => .{ .notice = .{ .params = .{ .config = .{ .settings = .{ .next = &three } } } } },
        \\                else => .{ .id = 0 },
        \\            };
        \\        }
        \\    };
        \\}
        \\const three: u8 = 3;
        \\const Packet = Message(Params);
        \\fn score(kind: u8) u8 {
        \\    const msg = Packet.parse(kind, "open!!!") catch return 1;
        \\    return switch (msg) {
        \\        .id => |v| v,
        \\        .notice => |n| switch (n.params) {
        \\            .exit => 0,
        \\            .open => |o| @intCast(o.name.len),
        \\            .config => |c| switch (c.settings) { .number => |v| v, .next => |v| v.*, .none => 0 },
        \\        },
        \\    };
        \\}
        \\export fn start() u8 { return score(0) + score(1) + score(2) + score(3) + score(4); }
    , "start", 42);
}

test "defaultValue distinguishes empty record slices from missing defaults" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: u8 };
        \\const S = struct { rows: []const Row = &.{}, required: []const Row };
        \\export fn start() u8 {
        \\    const info = @typeInfo(S).@"struct";
        \\    if (info.field_attrs[1].defaultValue(info.field_types[1]) != null) return 1;
        \\    const rows = info.field_attrs[0].defaultValue(info.field_types[0]) orelse return 2;
        \\    return if (rows.len == 0) 42 else 3;
        \\}
    , "start", 42);
}

test "a reflected empty initializer applies the nested record's defaults" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct {
        \\    path: Path = .{},
        \\    const Path = struct { rows: []const []const u8 = &.{}, n: u8 = 42 };
        \\};
        \\export fn start() u8 {
        \\    const info = @typeInfo(S).@"struct";
        \\    const path: *const info.field_types[0] = @ptrCast(@alignCast(info.field_attrs[0].default_value_ptr.?));
        \\    const value = info.field_attrs[0].defaultValue(info.field_types[0]) orelse return 2;
        \\    if (value.n != 42 or path.*.rows.len != 0) return 1;
        \\    return path.*.n;
        \\}
    , "start", 42);
}

test "a reflected record child accepts its absent sentinel as a comptime optional" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = reflectionFiles(
        \\const Row = struct { n: u8 };
        \\fn check(comptime T: type, comptime v: ?T) u8 { return if (v == null) 42 else 1; }
        \\export fn start() u8 {
        \\    const ptr = @typeInfo([]const Row).pointer;
        \\    return check(ptr.child, ptr.sentinel());
        \\}
    );
    try tests.checkFiles(&s, &files, "start", 42);
}

test "an aligned slice type retains a reflected record parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: u8 };
        \\fn Slice(comptime T: type) type { return []align(@alignOf(T)) T; }
        \\export fn start() u8 {
        \\    const ptr = @typeInfo([]const Row).pointer;
        \\    const S = Slice(ptr.child);
        \\    return if (@typeInfo(S).pointer.child == Row) 42 else 1;
        \\}
    , "start", 42);
}

test "reflected slice defaults distinguish a null optional from an empty record slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: u8 };
        \\const S = struct { bytes: ?[]const u8 = null, rows: []const Row = &.{} };
        \\fn matches(a: anytype, b: @TypeOf(a)) bool {
        \\    return (a == null) == (b == null);
        \\}
        \\export fn start() u8 {
        \\    const info = @typeInfo(S).@"struct";
        \\    const bytes: *const info.field_types[0] = @ptrCast(@alignCast(info.field_attrs[0].default_value_ptr.?));
        \\    const rows: *const info.field_types[1] = @ptrCast(@alignCast(info.field_attrs[1].default_value_ptr.?));
        \\    const some: ?[]const u8 = "x";
        \\    if (matches(some, bytes.*) or !matches(bytes.*, null)) return 1;
        \\    return if (rows.*.len == 0) 42 else 2;
        \\}
    , "start", 42);
}

test "switch arms mix constructor calls and literals in an extern union result slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Input = union(enum) { n: u32, bits: u128 };
        \\const Output = extern union {
        \\    n: u32, bits: u128,
        \\    fn from(n: u32) Output { return .{ .n = n + 1 }; }
        \\};
        \\fn convert(v: Input) Output {
        \\    return switch (v) {
        \\        .n => |n| Output.from(n),
        \\        .bits => |bits| .{ .bits = bits },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var data: [2]Input = undefined;
        \\    data[0] = .{ .n = 30 };
        \\    data[1] = .{ .bits = 11 };
        \\    return @intCast(convert(data[0]).n + convert(data[1]).n);
        \\}
    , "start", 42);
}

test "indexed writes through a receiver use the imported extern union array stride" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Item = @import("item.zig").Item;
        \\const Stack = struct {
        \\    data: [4]Item,
        \\    len: u32,
        \\    fn push(self: *Stack, v: Item) error{Full}!void {
        \\        if (self.len == 4) return error.Full;
        \\        self.data[self.len] = v;
        \\        self.len += 1;
        \\    }
        \\    fn last(self: *const Stack) Item { return self.data[self.len - 1]; }
        \\};
        \\export fn start() u8 {
        \\    var stack: Stack = undefined;
        \\    stack.len = 1;
        \\    stack.push(.{ .n = 42 }) catch return 1;
        \\    if (stack.data[1].n != 42) return 2;
        \\    return @intCast(stack.last().n);
        \\}
        },
        .{ .path = "item.zig", .bytes = "pub const Item = extern union { n: u32, bits: u128 };" },
    }, "start", 42);
}

test "factory methods pass and return a captured opaque pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        item: T,
        \\        pub fn set(self: *@This(), x: T) T {
        \\            self.item = x;
        \\            return self.item;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 42;
        \\    var other: u8 = 3;
        \\    var box = Box(*anyopaque){ .item = &other };
        \\    const p: *u8 = @ptrCast(box.set(&n));
        \\    return p.*;
        \\}
    , "start", 42);
}

test "a comptime inline loop guard evaluates calls with reflected field names" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn skip(name: []const u8) bool { return name.len == 4; }
        \\const Pair = struct { foo: u8, omit: u8, bar: u8 };
        \\export fn start() u8 {
        \\    const p = Pair{ .foo = 40, .omit = 1, .bar = 2 };
        \\    var n: u8 = 0;
        \\    inline for (@typeInfo(Pair).@"struct".field_names) |name| {
        \\        comptime {
        \\            if (skip(name)) continue;
        \\        }
        \\        n += @field(p, name);
        \\    }
        \\    return n;
        \\}
    , "start", 42);
}

test "inline loop skips iterations through a braced comptime guard" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    inline for (0..4) |i| {
        \\        comptime {
        \\            if (i == 1 or i == 3) {
        \\                continue;
        \\            }
        \\        }
        \\        n += 20 + i;
        \\    }
        \\    return n;
        \\}
    , "start", 42);
}

test "a labeled break initializes a mutable nested record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Box = struct {
        \\    const Pair = struct {
        \\        a: u8, b: u8,
        \\        fn init() error{Bad}!Pair {
        \\            var result: Pair = label: {
        \\                var r: Pair = undefined;
        \\                inline for (@typeInfo(Pair).@"struct".field_names) |name| {
        \\                    @field(r, name) = 1;
        \\                }
        \\                break :label r;
        \\            };
        \\            result.a += 40;
        \\            return result;
        \\        }
        \\    };
        \\};
        \\export fn start() u8 { const p = Box.Pair.init() catch return 0; return p.a + p.b; }
    , "start", 42);
}

test "a local record method forwards @This() to the same reflected generic" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime T: type, skip: bool) T {
        \\    const has = comptime @typeInfo(@TypeOf(@field(T, "make"))) == .@"fn";
        \\    if (has and !skip) return T.make();
        \\    return .{ .value = 41 };
        \\}
        \\export fn start() u8 {
        \\    const Local = struct {
        \\        value: u8,
        \\        pub fn make() @This() {
        \\            var v = read(@This(), true);
        \\            v.value += 1;
        \\            return v;
        \\        }
        \\    };
        \\    return read(Local, false).value;
        \\}
    , "start", 42);
}

test "a mutable slice uses an imported factory alias as its element" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const pair = @import("pair.zig");
        \\export fn start() u8 {
        \\    var items: []pair.Wide = &[_]pair.Wide{};
        \\    items = items[0..];
        \\    return @intCast(items.len + 42);
        \\}
        },
        .{ .path = "pair.zig", .bytes =
        \\fn Pair(comptime T: type) type { return struct { a: T, b: T }; }
        \\pub const Wide = Pair(u64);
        },
    }, "start", 42);
}

test "an imported extern slice keeps the alignment of captured fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const pair = @import("pair.zig");
        \\fn count(a: []pair.Wide) u8 { return @intCast(a.len + 42); }
        \\fn size(comptime T: type) u8 { return @sizeOf(T) + @alignOf(T); }
        \\fn Bytes(comptime T: type) type { return @Pointer(.slice, @typeInfo(T).pointer.attrs, u8, null); }
        \\fn empty(a: anytype) Bytes(@TypeOf(a)) { return &[_]u8{}; }
        \\export fn start() u8 {
        \\    var items: []pair.Wide = &[_]pair.Wide{};
        \\    items = items[0..];
        \\    if (empty(items).len != 0) return 0;
        \\    return count(items) + size(pair.Wide) + size(pair.Float);
        \\}
        },
        .{ .path = "pair.zig", .bytes =
        \\fn Methods(comptime Owner: type, comptime Elem: type) type {
        \\    const Word = [2]Elem;
        \\    return packed struct(u0) {
        \\        pub fn size() usize { return @sizeOf(Owner) + @sizeOf(Word); }
        \\    };
        \\}
        \\fn Pair(comptime T: type) type {
        \\    return extern struct { methods: Methods(@This(), T) = .{}, a: T align(1), b: T align(1) };
        \\}
        \\pub const Wide = Pair(u16);
        \\pub const Float = Pair(f32);
        },
    }, "start", 56);
}

test "an enum factory method can keep a frame with a nested enum context" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Key = enum(u8) { a = 11, b = 31 };
        \\fn Context(comptime K: type) type {
        \\    return struct { const T = K; };
        \\}
        \\fn Table(comptime K: type, comptime C: type) type {
        \\    return struct {
        \\        v: u8,
        \\        noinline fn get(self: *const @This(), key: K) u8 {
        \\            const k: C.T = key;
        \\            return self.v + @intFromEnum(k);
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const x: Table(Key, Context(Key)) = .{ .v = 4 };
        \\    const y: Table(Key, Context(Key)) = .{ .v = 6 };
        \\    return x.get(.a) + y.get(.b);
        \\}
    , "start", 52);
}

test "a frozen enum receiver projects a sibling constant for its field layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Index(comptime E: type) type {
        \\    return struct { const count = @typeInfo(E).@"enum".field_names.len; };
        \\}
        \\fn Bits(comptime n: usize) type {
        \\    return struct { x: [n]u8 };
        \\}
        \\fn Table(comptime E: type) type {
        \\    return struct {
        \\        const I = Index(E);
        \\        const B = Bits(I.count);
        \\        bits: B,
        \\        fn get(self: *const @This()) u8 { return self.bits.x[1]; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const E = enum { a, b };
        \\    const t: Table(E) = .{ .bits = .{ .x = .{ 3, 42 } } };
        \\    return t.get();
        \\}
    , "start", 42);
}

test "an undefined by-value record can be passed but not read at comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const Item = struct { a: u32, b: u8 };\n";
    try tests.checkSource(&s, head ++
        \\fn take(_: Item, n: u8) u8 { return n; }
        \\export fn start() u8 { return take(undefined, 42); }
    , "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(head ++
        \\fn read(item: Item) u8 { return item.b + 1; }
        \\export fn start() u8 { return comptime read(undefined); }
    , "start"));
}

test "local field queries a parameter pointing to a specialized buffer" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Point = struct { x: u32 };
        \\fn Box(comptime T: type, comptime N: usize) type {
        \\    return struct { items: [N]T = undefined, x: u32 };
        \\}
        \\fn draw(point: *Box(Point, 3)) void {
        \\    const Helper = struct { ptr: @TypeOf(point) };
        \\    const h = Helper{ .ptr = point };
        \\    h.ptr.x += 2;
        \\}
        \\export fn start() u32 {
        \\    var p = Box(Point, 3){ .x = 40 };
        \\    draw(&p);
        \\    return p.x;
        \\}
    , "start", 42);
}

test "computed slice results preserve the tagged union child" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = reflectionFiles(
        \\const Node = union(enum) { value: u32, empty };
        \\fn View(comptime T: type) type {
        \\    return @Pointer(.slice, @typeInfo([]u8).pointer.attrs, T, null);
        \\}
        \\fn view(comptime T: type, nodes: []T) View(T) { return nodes; }
        \\fn read(nodes: []Node) u32 {
        \\    return switch (nodes[1]) { .value => |n| n, .empty => 1 };
        \\}
        \\export fn start() u32 {
        \\    var nodes = [_]Node{ .empty, .{ .value = 42 } };
        \\    return read(view(Node, &nodes));
        \\}
    );
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a forwarded builtin target remains a method receiver" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const std = @import("std");
        \\const builtin = @import("builtin");
        \\fn read(t: *const std.Target) u8 { return t.value(); }
        \\fn pass(t: *const std.Target) u8 { return read(t); }
        \\export fn start() u8 { return comptime pass(&builtin.target); }
        },
        .{ .path = "std:std.zig", .bytes = "pub const Target = @import(\"Target.zig\");" },
        .{ .path = "std:Target.zig", .bytes =
        \\cpu: Cpu,
        \\pub const Cpu = struct { arch: enum { x86_64, aarch64 } };
        \\pub fn value(t: *const @This()) u8 {
        \\    return switch (t.cpu.arch) { .x86_64 => 42, else => 17 };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "computed slice results match empty arrays of nested explicitly tagged unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = reflectionFiles(
        \\const Path = struct {
        \\    const Tag = enum { value, empty };
        \\    pub const Node = union(Tag) { value: u32, empty };
        \\};
        \\fn View(comptime T: type) type {
        \\    return @Pointer(.slice, @typeInfo([]u8).pointer.attrs, T, null);
        \\}
        \\fn view(comptime T: type) View(T) { return &[0]T{}; }
        \\export fn start() u32 {
        \\    const ns = view(Path.Node);
        \\    return @intCast(42 + ns.len);
        \\}
    );
    try tests.checkFiles(&s, &files, "start", 42);
}

test "computed slice results use the tagged union stride through a reflected many pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = reflectionFiles(
        \\const Node = union(enum) { value: u32, empty };
        \\fn Ptr(comptime B: type, comptime T: type) type { return @Pointer(.many, @typeInfo(B).pointer.attrs, T, null); }
        \\fn view(bytes: []align(4) u8) []const Node {
        \\    const P = Ptr(@TypeOf(bytes), Node);
        \\    return @as(P, @ptrCast(bytes))[0..@divExact(bytes.len, @sizeOf(Node))];
        \\}
        \\export fn start() u32 {
        \\    var bytes: [16]u8 align(4) = undefined;
        \\    const nodes = view(&bytes);
        \\    return 40 + @as(u32, @intCast(nodes.len));
        \\}
    );
    try tests.checkFiles(&s, &files, "start", 42);
}

test "destructuring a frozen tuple keeps its tagged payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Data = struct {
        \\    rows: []const struct { []const u8, Item },
        \\    const Item = union(enum) { skip, use: []const u8 };
        \\};
        \\const input: Data = @import("data.zon");
        \\export fn start() u8 {
        \\    for (input.rows) |row| {
        \\        const name, const action = row;
        \\        switch (action) {
        \\            .skip => {},
        \\            .use => |text| return @intCast(name.len + text[1]),
        \\        }
        \\    }
        \\    return 1;
        \\}
        },
        .{ .path = "data.zon", .bytes =
        \\.{ .rows = .{ .{ "ab", .skip }, .{ "def", .{ .use = "x!" } } } }
        },
    };
    try tests.checkFiles(&s, &files, "start", 36);
}

test "an optional sibling pointer need not copy its tagged record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Payload = struct { text: []const u8 };
        \\const U = union(enum) { row: Payload, skip };
        \\const Tree = struct {
        \\    const Node = struct { symbol: U, n: u8 };
        \\    fn read(n: *Node) u8 {
        \\        var current: ?*Node = null;
        \\        current = n;
        \\        return current.?.n;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var n = Tree.Node{ .symbol = .skip, .n = 42 };
        \\    return Tree.read(&n);
        \\}
    , "start", 42);
}

test "a pointed record lends a factory field to a record initializer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return struct { value: T }; }
        \\const Node = struct { box: Box(u8) };
        \\const Row = struct { child: Box(u8) };
        \\fn read(n: *const Node) u8 {
        \\    const row = Row{ .child = n.box };
        \\    return row.child.value;
        \\}
        \\export fn start() u8 {
        \\    const n = Node{ .box = .{ .value = 42 } };
        \\    return read(&n);
        \\}
    , "start", 42);
}

test "reading an imported factory field preserves the type argument's namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("factory.zig");
        \\const Item = struct { n: u8 };
        \\const Node = struct { box: lib.Box(Item) };
        \\const Row = struct { child: lib.Box(Item) };
        \\fn read(n: *const Node) u8 {
        \\    const row = Row{ .child = n.box };
        \\    return row.child.value.n;
        \\}
        \\export fn start() u8 {
        \\    const n = Node{ .box = .{ .value = .{ .n = 42 } } };
        \\    return read(&n);
        \\}
        },
        .{ .path = "factory.zig", .bytes = "pub fn Box(comptime T: type) type { return struct { value: T }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "reflected slices retain their sibling element declaration and constness" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\    const Row = struct { value: u8 };
        \\};
        \\fn check(comptime T: type) u8 {
        \\    inline for (@typeInfo(T).@"struct".field_types) |Field| {
        \\        if (Field == []Model.Row) return 42;
        \\        if (Field == []const Model.Row) return 17;
        \\    }
        \\    return 1;
        \\}
        \\export fn start() u8 { return check(Model); }
    ;
    try tests.checkSource(&s, "const Model = struct { rows: []Row," ++ body, "start", 42);
    try tests.checkSource(&s, "const Model = struct { rows: []const Row," ++ body, "start", 17);
}

test "an optional field reflects its named union child" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Model = struct {
        \\    item: ?Item,
        \\    const Item = union(enum) { value: u8, none };
        \\};
        \\fn check(comptime T: type) u8 {
        \\    inline for (@typeInfo(T).@"struct".field_types) |Field| {
        \\        if (@typeInfo(Field).optional.child == Model.Item) return 42;
        \\    }
        \\    return 1;
        \\}
        \\export fn start() u8 { return check(Model); }
    , "start", 42);
}

test "reflected slices and optional slices retain their tagged union child and constness" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const Item = union(enum) { n: u8, skip };
        \\fn width(comptime T: type) u8 {
        \\    inline for (@typeInfo(T).@"struct".field_types) |Field| {
        \\        const Slice = if (@typeInfo(Field) == .optional) @typeInfo(Field).optional.child else Field;
        \\        const ptr = @typeInfo(Slice).pointer;
        \\        if (ptr.child != Item) return 1;
        \\        return if (ptr.attrs.@"const") 17 else 42;
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u8 { return width(Row); }
    ;
    try tests.checkSource(&s, "const Row = struct { items: ?[]Item };\n" ++ body, "start", 42);
    try tests.checkSource(&s, "const Row = struct { items: ?[]const Item };\n" ++ body, "start", 17);
    try tests.checkSource(&s, "const Row = struct { items: []Item };\n" ++ body, "start", 42);
    try tests.checkSource(&s, "const Row = struct { items: []const Item };\n" ++ body, "start", 17);
}

test "a method passes a slice of a sibling tagged union as a type argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { value: u8, skip };
        \\const Params = union(enum) {
        \\    one: Item,
        \\    many: []Item,
        \\    fn check() u8 { return checkSlice([]Item); }
        \\};
        \\fn checkSlice(comptime T: type) u8 {
        \\    if (@typeInfo(T).pointer.child != Item) return 1;
        \\    return 42;
        \\}
        \\export fn start() u8 { return Params.check(); }
    , "start", 42);
}

test "a function type switch captures the signature by value" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn add(n: u16) u8 { return @intCast(n + 2); }
        \\export fn start() u8 {
        \\    const sig = switch (@typeInfo(@TypeOf(add))) {
        \\        .@"fn" => |info| info,
        \\        else => unreachable,
        \\    };
        \\    if (sig.param_types[0].? != u16 or sig.return_type.? != u8) return 1;
        \\    return add(40);
        \\}
    , "start", 42);
}

test "a type switch returns a new or existing error union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Result(comptime T: type) type {
        \\    return switch (@typeInfo(T)) {
        \\        .error_union => T,
        \\        else => error{}!T,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (@typeInfo(Result(u16)).error_union.payload != u16) return 1;
        \\    if (@typeInfo(Result(error{Bad}!u8)).error_union.payload != u8) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a computed error union result preserves the record and error paths" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { a: u8, b: u16 };
        \\fn Result(comptime T: type) type { return error{Bad}!T; }
        \\fn load(comptime T: type, bad: bool) Result(T) {
        \\    if (bad) return error.Bad;
        \\    return .{ .a = 2, .b = 40 };
        \\}
        \\export fn start() u8 {
        \\    if (load(Row, true)) |_| return 1 else |err| if (err != error.Bad) return 2;
        \\    const row = load(Row, false) catch return 3;
        \\    return @intCast(row.a + row.b);
        \\}
    , "start", 42);
}

test "an optional alias of a union slice occupies two words" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Filter = union(enum) { pattern: []const u8, id: u32 };
        \\const Filters = []const Filter;
        \\const Row = struct { filters: ?Filters, enabled: bool };
        \\fn read(p: *const Row) bool { return p.enabled; }
        \\export fn start() u8 {
        \\    var bytes: [24]u8 align(8) = @splat(0);
        \\    bytes[16] = 1;
        \\    return if (read(@ptrCast(&bytes))) 42 else 0;
        \\}
    , "start", 42);
}

test "an anonymous union resolves a qualified record in its enclosing namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct {
        \\    const Options = struct { const Delta = struct { count: u64 }; };
        \\    const Entry = struct { opt: ?union(enum) { off, delta: Options.Delta }, n: u8 };
        \\};
        \\fn read(p: *const Outer.Entry) u8 { return p.n; }
        \\export fn start() u8 {
        \\    var bytes: [32]u8 align(8) = @splat(0);
        \\    bytes[24] = 42;
        \\    return read(@ptrCast(&bytes));
        \\}
    , "start", 42);
}

test "a reflected parameter switch distinguishes value and receiver pointer types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const H = struct { n: u8, fn add(_: *H, _: *const H, _: H) void {} };
        \\export fn start() u8 {
        \\    const Handler = H;
        \\    const info = @typeInfo(@TypeOf(H.add)).@"fn";
        \\    switch (info.param_types[0].?) { *Handler => {}, else => return 1 }
        \\    switch (info.param_types[1].?) { *const Handler => {}, else => return 2 }
        \\    return switch (info.param_types[2].?) {
        \\        Handler => 42, *Handler, *const Handler => 3, else => 4,
        \\    };
        \\}
    , "start", 42);
}

test "a fallible slice result uses the reflected named record layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { name: []const u8 };
        \\const Row = struct { items: []Item };
        \\fn view(comptime T: type, bytes: [*]align(8) u8) error{Failed}![]T {
        \\    const p: [*]T = @ptrCast(bytes);
        \\    return p[0..2];
        \\}
        \\fn count(comptime T: type, data: [*]align(8) u8) u8 {
        \\    inline for (@typeInfo(T).@"struct".field_types) |Field| {
        \\        const xs = view(@typeInfo(Field).pointer.child, data) catch return 1;
        \\        return @intCast(xs.len + 40);
        \\    }
        \\    return 2;
        \\}
        \\export fn start() u8 {
        \\    var data: [32]u8 align(8) = undefined;
        \\    return count(Row, &data);
        \\}
    , "start", 42);
}

test "inline union slice fields can be initialized and read by name" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { items: []const union(enum) { x: u8, no } };
        \\fn read(v: Row) u8 {
        \\    const items = @field(v, "items");
        \\    return @intCast(items.len + 42);
        \\}
        \\export fn start() u8 { return read(.{ .items = &.{} }); }
    , "start", 42);
}

test "reflection looks through optional slice wrappers for an enclosing union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Scope = struct {
        \\    const U = union(enum) { x: u8, no, pub fn read() u8 { return 42; } };
        \\    const Row = struct { items: ?[]const U };
        \\};
        \\fn run(comptime T: type) u8 {
        \\    inline for (@typeInfo(T).@"struct".field_types) |F| {
        \\        const E = @typeInfo(@typeInfo(F).optional.child).pointer.child;
        \\        return E.read();
        \\    }
        \\    return 1;
        \\}
        \\export fn start() u8 { return run(Scope.Row); }
    , "start", 42);
}

test "optional slice alias reflects the declared union element" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { x: u8, no, pub fn read() u8 { return 42; } };
        \\const List = []const U;
        \\const Row = struct { items: ?List };
        \\fn run(comptime T: type) u8 {
        \\    inline for (@typeInfo(T).@"struct".field_types) |F| {
        \\        const E = @typeInfo(@typeInfo(F).optional.child).pointer.child;
        \\        return E.read();
        \\    }
        \\    return 1;
        \\}
        \\export fn start() u8 { return run(Row); }
    , "start", 42);
}

test "reflected slice of an inline union retains its methods" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { items: []const union(enum) { x: u8, no, pub fn read() u8 { return 42; } } };
        \\fn run(comptime T: type) u8 {
        \\    inline for (@typeInfo(T).@"struct".field_types) |F| {
        \\        const E = @typeInfo(F).pointer.child;
        \\        return E.read();
        \\    }
        \\    return 1;
        \\}
        \\export fn start() u8 { return run(Row); }
    , "start", 42);
}

test "a successful fallible optional tagged capture retains its nominal type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { number: u8, other };
        \\const V = union(enum) { number: u8, other };
        \\fn get(n: u8) error{Bad}!?U { return .{ .number = n }; }
        \\export fn start() u8 {
        \\    if (get(42)) |item| {
        \\        if (@TypeOf(item) != ?U or @TypeOf(item) == ?V) @compileError("wrong payload");
        \\        return item.?.number;
        \\    } else |_| return 5;
        \\}
    , "start", 42);
}

test "a generic union slice preserves a nonstandard integer payload width" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { n: u8, char: u21 };
        \\fn view(comptime T: type, bytes: [*]align(8) u8) error{Failed}![]T {
        \\    const p: [*]T = @ptrCast(bytes);
        \\    return p[0..2];
        \\}
        \\export fn start() u8 {
        \\    var data: [32]u8 align(8) = undefined;
        \\    const items = view(Item, &data) catch return 1;
        \\    items[0] = .{ .char = 0x10001 };
        \\    items[1] = .{ .n = 42 };
        \\    if (items[0].char != 0x10001) return 2;
        \\    return items[1].n;
        \\}
    , "start", 42);
}

test "returned thunks retain distinct captured function types after expansion" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime Sig: type) type {
        \\    return struct { f: *const Sig, n: u16 };
        \\}
        \\fn thunk(comptime Sig: type) *const fn (*anyopaque) anyerror!void {
        \\    return struct {
        \\        fn run(ctx: *anyopaque) anyerror!void {
        \\            const b: *Box(Sig) = @ptrCast(@alignCast(ctx));
        \\            b.n = b.f(@intCast(b.n));
        \\        }
        \\    }.run;
        \\}
        \\fn inc(n: u8) u8 { return n + 1; }
        \\fn half(n: u16) u16 { return n / 2; }
        \\export fn start() u8 {
        \\    var b = Box(@TypeOf(inc)){ .f = inc, .n = 1 };
        \\    const first = thunk(@TypeOf(inc));
        \\    first(&b) catch return 1;
        \\    var c = Box(@TypeOf(half)){ .f = half, .n = 592 };
        \\    const second = thunk(@TypeOf(half));
        \\    second(&c) catch return 2;
        \\    return @intCast(b.n + c.n - 256);
        \\}
    , "start", 42);
}

test "indexed stores populate reflected pointer arguments for a call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var fields: [params.len]type = undefined;
        \\    inline for (params, 0..) |arg, i| fields[i] = arg.?;
        \\    return @Tuple(&fields);
        \\}
        \\const Caller = struct { n: u8 };
        \\fn add(p: *Caller, delta: *const u8) void { p.n += delta.*; }
        \\export fn start() u8 {
        \\    var args: Args(@TypeOf(add)) = undefined;
        \\    const delta: u8 = 7;
        \\    args[1] = &delta;
        \\    var caller = Caller{ .n = 35 };
        \\    args[0] = &caller;
        \\    @call(.auto, add, args);
        \\    return caller.n;
        \\}
    , "start", 42);
}

test "a captured callback signature supplies nominal pointers to a reflected tuple" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Args(comptime F: type) type {
        \\    const params = @typeInfo(F).@"fn".param_types;
        \\    var fields: [params.len]type = undefined;
        \\    inline for (params, 0..) |arg, i| fields[i] = arg.?;
        \\    return @Tuple(&fields);
        \\}
        \\const Caller = struct { n: u8 };
        \\fn Box(comptime Sig: type) type {
        \\    return struct { f: *const Sig, n: u8 };
        \\}
        \\fn thunk(comptime Sig: type) *const fn (*anyopaque) anyerror!void {
        \\    return struct {
        \\        fn run(ctx: *anyopaque) anyerror!void {
        \\            const b: *Box(Sig) = @ptrCast(@alignCast(ctx));
        \\            var args: Args(Sig) = undefined;
        \\            var caller: Caller = .{ .n = b.n };
        \\            args[0] = &caller;
        \\            b.n = @call(.auto, b.f, args);
        \\        }
        \\    }.run;
        \\}
        \\fn inc(p: *Caller) u8 { return p.n + 1; }
        \\export fn start() u8 {
        \\    var b = Box(@TypeOf(inc)){ .f = inc, .n = 41 };
        \\    const call = thunk(@TypeOf(inc));
        \\    call(&b) catch return 1;
        \\    return b.n;
        \\}
    , "start", 42);
}

test "an error union type differs from void and its payload in either operand order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime R: type) u8 {
        \\    if (R == void or void == R) return 1;
        \\    if (u8 != R and R != u8) return 42;
        \\    return 2;
        \\}
        \\export fn start() u8 { return check(error{Bad}!u8); }
    , "start", 42);
}

test "generic functions return extern unions through a type switch" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = extern union { byte: u8, word: u32, wide: u128 };
        \\fn pack(comptime T: type, v: T) Value {
        \\    return switch (T) {
        \\        u8 => .{ .byte = v },
        \\        u32 => .{ .word = v },
        \\        else => @compileError("bad type"),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const a = pack(u8, 17);
        \\    const b = pack(u32, 25);
        \\    return @intCast(a.byte + b.word);
        \\}
    , "start", 42);
}

test "a qualified extern union can be filled after an undefined declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Lib = struct { pub const Cell = extern union { small: u8, word: u32 }; };
        \\export fn start() u8 {
        \\    var v: Lib.Cell = undefined;
        \\    v.small = 42;
        \\    return v.small;
        \\}
    , "start", 42);
}

test "anonymous constant rows retain tags computed by an imported function" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const meta = @import("meta.zig");
        \\const Choice = union(enum) {
        \\    left, right, other: []u8,
        \\    pub const entries = [_]struct { name: []const u8, tag: meta.Tag(Choice) }{
        \\        .{ .name = "a", .tag = .left },
        \\        .{ .name = "books", .tag = .right },
        \\    };
        \\};
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    inline for (Choice.entries) |entry| {
        \\        n += @intCast(entry.name.len + @tagName(entry.tag).len * 4);
        \\    }
        \\    return n;
        \\}
        },
        .{ .path = "meta.zig", .bytes =
        \\pub fn Tag(comptime T: type) type { return @typeInfo(T).@"union".tag_type.?; }
        },
    }, "start", 42);
}

test "inline iterations retain replacement union tags across nested loops" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Choice = union(enum) { left, right, other: []u8 };
        \\export fn start() u8 {
        \\    var v: Choice = .left;
        \\    var seen: u8 = 0;
        \\    inline for (0..3) |_| {
        \\        if (v == .right) seen += 1;
        \\        inline for (0..1) |_| v = .right;
        \\    }
        \\    return if (v == .right) seen + 40 else 0;
        \\}
    , "start", 42);
}

test "a union switch evaluates its fallible pointer once and propagates failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const U = union(enum) { item: Item, empty };
        \\fn fetch(p: *U, count: *u8, fail: bool) error{Bad}!*U {
        \\    count.* += 1;
        \\    if (fail) return error.Bad;
        \\    return p;
        \\}
        \\fn update(p: *U, count: *u8, fail: bool) error{Bad}!void {
        \\    switch ((try fetch(p, count, fail)).*) {
        \\        .item => |*it| it.n += 10,
        \\        else => {},
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var u = U{ .item = .{ .n = 30 } };
        \\    var count: u8 = 0;
        \\    update(&u, &count, false) catch return 1;
        \\    update(&u, &count, true) catch return u.item.n + count;
        \\    return 2;
        \\}
    , "start", 42);
}

test "compound field assignment evaluates a fallible pointer once before writing" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn fetch(p: *Item, count: *u8, fail: bool) error{Bad}!*Item {
        \\    count.* += 1;
        \\    if (fail) return error.Bad;
        \\    return p;
        \\}
        \\fn update(p: *Item, count: *u8, fail: bool) error{Bad}!void {
        \\    (try fetch(p, count, fail)).n += 10;
        \\}
        \\export fn start() u8 {
        \\    var item = Item{ .n = 30 };
        \\    var count: u8 = 0;
        \\    update(&item, &count, false) catch return 1;
        \\    update(&item, &count, true) catch return item.n + count;
        \\    return 2;
        \\}
    , "start", 42);
}

test "an imported union slice parameter accepts an explicit integer payload width" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const m = @import("item.zig");
        \\export fn start() u8 {
        \\    const items = [_]m.Item{ .{ .char = 0x10001 }, .{ .n = 42 } };
        \\    return m.read(&items);
        \\}
    };
    const item: Session.Source = .{ .path = "item.zig", .bytes =
        \\pub const Item = union(enum) { n: u8, char: u21 };
        \\pub fn read(items: []const Item) u8 {
        \\    return if (items[0].char == 0x10001) items[1].n else 1;
        \\}
    };
    try tests.checkFiles(&s, &.{ root, item }, "start", 42);
}

test "a return switch initializes imported wide and optional union payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    const item: Session.Source = .{ .path = "item.zig", .bytes =
        \\pub const Item = union(enum) { bits: u128, other: ?u64 };
    };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Item = @import("item.zig").Item;
        \\const Tag = union(enum) { wide, small };
        \\fn make(t: Tag, n: u64) Item {
        \\    return switch (t) {
        \\        .wide => .{ .bits = (@as(u128, n) << 64) | 3 },
        \\        .small => .{ .other = if (n == 0) null else n },
        \\    };
        \\}
        \\fn fill(tags: []const Tag, out: []Item) void {
        \\    for (tags, 0..) |t, i| out[i] = make(t, i * 10);
        \\}
        \\export fn start() u8 {
        \\    var tags: [3]Tag = undefined;
        \\    tags[0] = .small;
        \\    tags[1] = .wide;
        \\    tags[2] = .small;
        \\    var out: [3]Item = undefined;
        \\    fill(&tags, &out);
        \\    if (out[0].other != null or out[1].bits != 0xa0000000000000003) return 1;
        \\    return @intCast(out[2].other.? + 22);
        \\}
    };
    try tests.checkFiles(&s, &.{ root, item }, "start", 42);
}

test "a return switch writes a tagged union or null to the same result location" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = union(enum) { number, skip, ref: u32 };
        \\const Value = union(enum) { num: u32, other: u64 };
        \\fn make(k: Kind, bits: u64) ?Value {
        \\    return switch (k) {
        \\        .number => .{ .num = @truncate(bits) },
        \\        .skip => null,
        \\        .ref => null,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var data: [2]Kind = undefined;
        \\    data[0] = .number;
        \\    data[1] = .skip;
        \\    if (make(data[1], 8) != null) return 1;
        \\    const value = make(data[0], 42) orelse return 2;
        \\    return @intCast(value.num);
        \\}
    , "start", 42);
}

test "generic slice stride includes an optional recursive union pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { n: u8, next: ?*const Item };
        \\fn view(comptime T: type, bytes: [*]align(8) u8) error{Failed}![]T {
        \\    const p: [*]T = @ptrCast(bytes);
        \\    return p[0..2];
        \\}
        \\export fn start() u8 {
        \\    var data: [32]u8 align(8) = undefined;
        \\    const items = view(Item, &data) catch return 1;
        \\    const stride = @intFromPtr(&items[1]) - @intFromPtr(&items[0]);
        \\    return @intCast(stride);
        \\}
    , "start", 16);
}

test "generic slice results retain imported extern union storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const item: Session.Source = .{ .path = "item.zig", .bytes =
        \\pub const Item = extern union { n: u8, bits: u128, bytes: [16]u8 };
    };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Item = @import("item.zig").Item;
        \\fn view(comptime T: type, bytes: [*]align(16) u8) error{Failed}![]T {
        \\    const p: [*]T = @ptrCast(bytes);
        \\    return p[0..2];
        \\}
        \\export fn start() u8 {
        \\    var data: [32]u8 align(16) = undefined;
        \\    const items = view(Item, &data) catch return 1;
        \\    items[1] = .{ .n = 42 };
        \\    return items[1].n;
        \\}
    };
    try tests.checkFiles(&s, &.{ root, item }, "start", 42);
}

test "an imported extern union array mixes a literal and a returned value" {
    var s = Session.init(gpa);
    defer s.deinit();
    const raw: Session.Source = .{ .path = "raw.zig", .bytes =
        \\pub const Raw = extern union { wide: u128, n: u64 };
        \\pub fn make(n: u64) Raw { return .{ .n = n }; }
    };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("raw.zig");
        \\fn read(s: []const lib.Raw) u8 { return @intCast(s[1].n + s[0].n); }
        \\fn wrap(n: u64, len: usize) u8 {
        \\    const values = [_]lib.Raw{ .{ .n = 8 }, lib.make(n) };
        \\    return read(values[0..len]);
        \\}
        \\export fn start() u8 { return wrap(34, 2); }
    };
    try tests.checkFiles(&s, &.{ root, raw }, "start", 42);
}

test "fallible slice reads return imported extern unions without a discriminant" {
    var s = Session.init(gpa);
    defer s.deinit();
    const raw: Session.Source = .{ .path = "raw.zig", .bytes =
        \\pub const Value = extern union { wide: u128, bits64: u64, bytes: [16]u8 };
    };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Raw = @import("raw.zig").Value;
        \\fn take(s: []const Raw, i: *usize) error{Past}!Raw {
        \\    if (i.* >= s.len) return error.Past;
        \\    const v = s[i.*];
        \\    i.* += 1;
        \\    return v;
        \\}
        \\export fn start() u8 {
        \\    var a: [1]Raw = undefined;
        \\    a[0] = .{ .bits64 = 35 };
        \\    var i: usize = 0;
        \\    const v = take(&a, &i) catch return 1;
        \\    _ = take(&a, &i) catch return @intCast(v.bits64 + 7);
        \\    return 2;
        \\}
    };
    try tests.checkFiles(&s, &.{ root, raw }, "start", 42);
}

test "factory pointers and inferred slices retain extern union elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    const item: Session.Source = .{ .path = "item.zig", .bytes =
        \\pub const Item = extern union { n: u8, bits: u128, bytes: [16]u8 };
    };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Item = @import("item.zig").Item;
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        fn set(self: *@This(), value: T) void {
        \\            const p = &self.items[1];
        \\            p.* = value;
        \\        }
        \\    };
        \\}
        \\fn fill(list: *List(Item)) void { list.set(.{ .n = 42 }); }
        \\fn read(items: anytype) u8 {
        \\    const T = @typeInfo(@TypeOf(items)).pointer.child;
        \\    const slice: []T = items;
        \\    return slice[1].n;
        \\}
        \\export fn start() u8 {
        \\    var data: [2]Item = undefined;
        \\    var list: List(Item) = .{ .items = &data };
        \\    fill(&list);
        \\    return read(list.items);
        \\}
    };
    try tests.checkFiles(&s, &.{ root, item }, "start", 42);
}

test "extern union early returns join literals, calls and forwarded values" {
    var s = Session.init(gpa);
    defer s.deinit();
    const raw: Session.Source = .{ .path = "raw.zig", .bytes =
        \\pub const Raw = extern union {
        \\    wide: u128, n: u64,
        \\    pub fn make(n: u64) Raw { return .{ .n = n }; }
        \\};
    };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Raw = @import("raw.zig").Raw;
        \\const Kind = enum { a, b, c };
        \\fn pick(v: Raw, from: Kind, to: Kind) Raw {
        \\    if (from == to) return v;
        \\    return switch (to) { .a => Raw{ .n = 5 }, .b => v, .c => Raw.make(3) };
        \\}
        \\fn run(a: []const Raw, from: Kind, to: Kind) u8 {
        \\    return @intCast(pick(a[0], from, to).n);
        \\}
        \\export fn start() u8 {
        \\    var a: [1]Raw = undefined;
        \\    a[0] = .{ .n = 17 };
        \\    return run(&a, .a, .a) + run(&a, .b, .a) + run(&a, .a, .b) + run(&a, .a, .c);
        \\}
    };
    try tests.checkFiles(&s, &.{ root, raw }, "start", 42);
}

test "an imported extern union returns through constructors and switch arms" {
    var s = Session.init(gpa);
    defer s.deinit();
    const item: Session.Source = .{ .path = "item.zig", .bytes =
        \\pub const Item = extern union {
        \\    n: u8, bits: u128,
        \\    pub fn make(n: u8) Item { return .{ .n = n }; }
        \\};
    };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Item = @import("item.zig").Item;
        \\const Kind = enum { a, b };
        \\fn choose(n: u8, k: Kind) Item {
        \\    return switch (k) {
        \\        .a => Item.make(n),
        \\        .b => Item{ .n = 12 },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const a = choose(30, .a);
        \\    const b = choose(0, .b);
        \\    return a.n + b.n;
        \\}
    };
    try tests.checkFiles(&s, &.{ root, item }, "start", 42);
}

test "recursive integer results use a call frame for tagged union arguments" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) {
        \\    n: u8, record: []const Field,
        \\    pub const Field = struct { ty: Item };
        \\};
        \\fn largest(t: Item) usize {
        \\    return switch (t) {
        \\        .n => |v| v,
        \\        .record => |fields| blk: {
        \\            var a: usize = 1;
        \\            for (fields) |f| a = @max(a, largest(f.ty));
        \\            break :blk a;
        \\        },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var fields: [2]Item.Field = undefined;
        \\    fields[0] = .{ .ty = .{ .n = 42 } };
        \\    fields[1] = .{ .ty = .{ .n = 12 } };
        \\    return @intCast(largest(.{ .record = &fields }));
        \\}
    , "start", 42);
}

test "a union argument can borrow a slice of its own elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { n: u8, group: []const Item };
        \\fn read(out: *u8, x: Item) error{Bad}!void {
        \\    switch (x) {
        \\        .group => |g| out.* = g[1].n,
        \\        .n => return error.Bad,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var data: [2]Item = undefined;
        \\    data[0] = .{ .n = 12 };
        \\    data[1] = .{ .n = 42 };
        \\    var out: u8 = 0;
        \\    read(&out, .{ .group = &data }) catch return 1;
        \\    return out;
        \\}
    , "start", 42);
}

test "imported union slices keep optional primitive payloads in the defining file" {
    var s = Session.init(gpa);
    defer s.deinit();
    const item: Session.Source = .{ .path = "item.zig", .bytes =
        \\pub const Item = union(enum) { n: u8, bits: u128, other: ?u64 };
    };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("item.zig");
        \\const S = struct {
        \\    fn invoke(_: *S, args: []const lib.Item, results: []lib.Item) error{Bad}!void {
        \\        results[0] = .{ .n = args[0].n };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var s = S{};
        \\    var data: [1]lib.Item = undefined;
        \\    data[0] = .{ .n = 42 };
        \\    var out: [1]lib.Item = undefined;
        \\    s.invoke(&data, &out) catch return 1;
        \\    return out[0].n;
        \\}
    };
    try tests.checkFiles(&s, &.{ root, item }, "start", 42);
}

test "forwarded factory fields accept opaque pointer elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = enum { byte, word };
        \\fn List(comptime T: type) type { return Aligned(T, null); }
        \\fn Aligned(comptime T: type, comptime a: ?A) type {
        \\    if (a) |_| unreachable;
        \\    return struct { items: []T };
        \\}
        \\const Store = struct { list: List(*anyopaque), depth: u32 };
        \\export fn start() u8 {
        \\    var store: Store = undefined;
        \\    store.depth = 42;
        \\    return @intCast(store.depth);
        \\}
    , "start", 42);
}

test "nested factory records capture an opaque pointer field during comptime checks" {
    var s = Session.init(gpa);
    defer s.deinit();
    const helper: Session.Source = .{ .path = "helper.zig", .bytes =
        \\const Ctx = struct {};
        \\const limit = 80;
        \\pub fn Map(comptime V: type) type { return Table([]const u8, V, Ctx, limit); }
        \\fn Table(comptime K: type, comptime V: type, comptime C: type, comptime n: u64) type {
        \\    _ = C;
        \\    _ = n;
        \\    return struct {
        \\        count: usize,
        \\        const Entry = struct { key: K, value: V };
        \\        comptime { _ = @as(Entry, undefined); }
        \\    };
        \\}
    };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Store = struct { map: @import("helper.zig").Map(*anyopaque), depth: u32 };
        \\export fn start() u8 {
        \\    var store: Store = undefined;
        \\    store.depth = 42;
        \\    return @intCast(store.depth);
        \\}
    };
    try tests.checkFiles(&s, &.{ root, helper }, "start", 42);
}

test "union arguments and captures preserve the presence byte of optional words" {
    var s = Session.init(gpa);
    defer s.deinit();
    const item: Session.Source = .{ .path = "item.zig", .bytes =
        \\pub const Item = union(enum) { n: u8, bits: u128, other: ?u64 };
    };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Item = @import("item.zig").Item;
        \\fn bits(v: Item) u64 {
        \\    return switch (v) {
        \\        .n => |n| n,
        \\        .bits => |b| @truncate(b),
        \\        .other => |r| r orelse 12,
        \\    };
        \\}
        \\fn sum(items: []const Item) u64 {
        \\    var total: u64 = 0;
        \\    for (items) |item| total += bits(item);
        \\    return total;
        \\}
        \\export fn start() u8 {
        \\    var data: [2]Item = undefined;
        \\    data[0] = .{ .other = 7 };
        \\    data[1] = .{ .bits = 6 };
        \\    return @intCast(sum(&data) + bits(data[0]) + bits(.{ .other = 10 }) + bits(.{ .other = null }));
        \\}
    };
    try tests.checkFiles(&s, &.{ root, item }, "start", 42);
}

test "a reflected union child accepts its absent sentinel as a comptime optional" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = reflectionFiles(
        \\const U = union(enum) { n: u8, empty };
        \\fn check(comptime T: type, comptime v: ?T) u8 { return if (v == null) 42 else 1; }
        \\export fn start() u8 {
        \\    const ptr = @typeInfo([]const U).pointer;
        \\    return check(ptr.child, ptr.sentinel());
        \\}
    );
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a sentinel slice initializes a union payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = union(enum) { text: [:0]const u8, uri };
        \\fn f(s: S) usize { return switch (s) { .text => |t| t.len + t[t.len], .uri => 5 }; }
        \\fn g(s: S) ?[:0]const u8 { switch (s) { .text => |t| return t, .uri => return null } }
        \\export fn start() u8 {
        \\    var n: usize = 0; _ = &n;
        \\    const a = "hello";
        \\    const w: [:0]const u8 = a[n..];
        \\    if (g(.uri) != null) return 1;
        \\    return @intCast(f(.{ .text = w }) + f(.{ .text = "abc" }) + f(.uri) + g(.{ .text = w }).?.len + 24);
        \\}
    , "start", 42);
}

test "a file's reified union equals itself through a type parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    // V and W have equal schemas but separate declarations.
    try tests.checkSource(&s,
        \\const Tag = enum { a, b };
        \\const V = @Union(.auto, Tag, &.{ "a", "b" }, &.{ u32, bool }, &@splat(.{}));
        \\const W = @Union(.auto, Tag, &.{ "a", "b" }, &.{ u32, bool }, &@splat(.{}));
        \\fn is(comptime T: type) u8 {
        \\    return @as(u8, if (T == V) 1 else 0) + @as(u8, if (T != W) 0 else 2) + @as(u8, if (T == ?V) 4 else 0) + @as(u8, if (T == ?W) 8 else 0);
        \\}
        \\fn read(comptime T: type) u8 { return switch (T) { W => 2, V => 1, else => 0 }; }
        \\export fn start() u8 {
        \\    if (is(V) != 1 or is(W) != 2 or is(?V) != 4 or is(?W) != 8 or is(bool) != 0) return 1;
        \\    return read(V) * 100 + read(W) * 10 + read(bool);
        \\}
    , "start", 120);
}

test "one reified union call site yields a type for each set of arguments" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = enum { a, b };
        \\const B = enum { a, b };
        \\const R = struct { n: u8 };
        \\const S = struct { n: u8 };
        \\fn Make(comptime T: type, comptime P: type, comptime n: usize) type {
        \\    return @Union(.auto, T, &.{ "a", "b" }, &.{ u32, P }, &.{ .{ .@"align" = n }, .{} });
        \\}
        \\fn same(comptime L: type, comptime Other: type) u8 { return if (L == Other) 1 else 0; }
        \\export fn start() u8 {
        \\    if (same(Make(A, u8, 8), Make(A, u8, 8)) != 1) return 1;
        \\    if (same(Make(A, u8, 8), Make(A, i8, 8)) != 0) return 2;
        \\    if (same(Make(A, u8, 8), Make(B, u8, 8)) != 0) return 3;
        \\    if (same(Make(A, u8, 8), Make(A, u8, 16)) != 0) return 4;
        \\    if (same(Make(A, R, 8), Make(A, R, 8)) != 1) return 5;
        \\    if (same(Make(A, R, 8), Make(A, S, 8)) != 0) return 6;
        \\    if (same(Make(A, R, 8), Make(A, u8, 8)) != 0) return 7;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a captured local union equals itself in a recursive call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime Outer: type, comptime T: type, comptime Next: type) u8 {
        \\    const U = union(enum) { a: T, b: bool };
        \\    const V = union(enum) { a: T, b: bool };
        \\    if (Outer == void) return read(U, Next, Next);
        \\    if ((Outer != U) == (Outer == U) or (?Outer == ?U) != (Outer == U) or Outer == V) return 9;
        \\    const chosen: u8 = switch (Outer) { V => 9, U => 1, else => 2 };
        \\    return if (Outer == U) chosen else chosen + 1;
        \\}
        \\export fn start() u8 { return read(void, u8, u8) * 10 + read(void, u8, u16); }
    , "start", 13);
}

test "captures distinguish instances of a local union with equal fields" {
    // The fields never mention the capture, so only its value can tell.
    const cases = [_]struct { ty: [:0]const u8, first: [:0]const u8, second: [:0]const u8 }{
        .{ .ty = "u8", .first = "3", .second = "4" },
        .{ .ty = "comptime_int", .first = "-300", .second = "300" },
        .{ .ty = "bool", .first = "true", .second = "false" },
        .{ .ty = "E", .first = ".x", .second = ".y" },
        .{ .ty = "type", .first = "[]const u8", .second = "[]u8" },
        .{ .ty = "type", .first = "R", .second = "S" },
        .{ .ty = "type", .first = "Make(u8)", .second = "Make(u16)" },
    };
    inline for (cases) |case| {
        var s = Session.init(gpa);
        defer s.deinit();
        try tests.checkSource(&s, "fn read(comptime Outer: type, comptime n: " ++ case.ty ++ ", comptime next: " ++ case.ty ++
            \\) u8 {
            \\    const Inner = union(enum) { x: u8, y, const k = n; };
            \\    const U = union(enum) { a: Inner, b: bool };
            \\    if (Outer == void) return read(U, next, next);
            \\    return if (Outer == U) 1 else 2;
            \\}
            \\const E = enum { x, y };
            \\const R = struct { n: u8 };
            \\const S = struct { n: u8 };
            \\fn Make(comptime P: type) type { return @Union(.auto, null, &.{ "a", "b" }, &.{ u32, P }, &@splat(.{})); }
            \\
        ++ "export fn start() u8 { return read(void, " ++ case.first ++ ", " ++ case.first ++ ") * 10 + read(void, " ++ case.first ++ ", " ++ case.second ++ "); }", "start", 12);
    }
}

test "a captured local struct equals itself in a recursive call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime Outer: type, comptime T: type, comptime Next: type) u8 {
        \\    const U = struct { a: T, b: bool };
        \\    const V = struct { a: T, b: bool };
        \\    if (Outer == void) return read(U, Next, Next);
        \\    if ((Outer != U) == (Outer == U) or (?Outer == ?U) != (Outer == U) or same(Outer, U) != (Outer == U) or Outer == V) return 9;
        \\    return if (Outer == U) 1 else 2;
        \\}
        \\fn same(comptime A: type, comptime B: type) bool { return A == B; }
        \\export fn start() u8 { return read(void, u8, u8) * 10 + read(void, u8, u16); }
    , "start", 12);
}

test "captures distinguish instances of a local struct or union with equal fields" {
    // The fields never mention the capture, so only its value can tell.
    const cases = [_]struct { ty: [:0]const u8, first: [:0]const u8, second: [:0]const u8 }{
        .{ .ty = "u8", .first = "3", .second = "4" },
        .{ .ty = "comptime_int", .first = "-300", .second = "300" },
        .{ .ty = "f32", .first = "0.0", .second = "-0.0" },
        .{ .ty = "bool", .first = "true", .second = "false" },
        .{ .ty = "E", .first = ".x", .second = ".y" },
        .{ .ty = "type", .first = "[]const u8", .second = "[]u8" },
        .{ .ty = "type", .first = "R", .second = "S" },
        .{ .ty = "type", .first = "Make(u8)", .second = "Make(u16)" },
    };
    inline for (cases) |case| inline for (.{ "struct", "union(enum)" }) |kind| {
        // A union cannot freeze a float yet.
        if (comptime std.mem.eql(u8, case.ty, "f32") and kind[0] == 'u') continue;
        var s = Session.init(gpa);
        defer s.deinit();
        try tests.checkSource(&s, "fn read(comptime Outer: type, comptime n: " ++ case.ty ++ ", comptime next: " ++ case.ty ++ ") u8 {\n" ++
            "    const Inner = struct { x: u8, const k = n; };\n    const U = " ++ kind ++ " { a: Inner, b: bool, const k = n; };" ++
            \\
            \\    if (Outer == void) return read(U, next, next);
            \\    return if (Outer == U) 1 else 2;
            \\}
            \\const E = enum { x, y };
            \\const R = struct { n: u8 };
            \\const S = struct { n: u8 };
            \\fn Make(comptime P: type) type { return struct { p: P }; }
            \\
        ++ "export fn start() u8 { return read(void, " ++ case.first ++ ", " ++ case.first ++ ") * 10 + read(void, " ++ case.first ++ ", " ++ case.second ++ "); }", "start", 12);
    };
}

test "a method's local struct captures its factory's argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Holder(comptime Z: type) type {
        \\    return struct {
        \\        const K = Z;
        \\        fn read(comptime Outer: type, comptime Next: type) u8 {
        \\            const U = struct { a: u8, const k = K; };
        \\            if (Outer == void) return Holder(Next).read(U, Next);
        \\            return if (Outer == U) 1 else 2;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Holder(u8).read(void, u8) * 10 + Holder(u8).read(void, u16); }
    , "start", 12);
}

test "a constant captured from a factory belongs to one instance of it" {
    // Every constant has the same value, and Tag still separates the types.
    inline for (.{ "T", "@sizeOf(T) + 1", "[@sizeOf(T)]u8" }) |constant| inline for (.{ "struct", "union(enum)" }) |kind| {
        var s = Session.init(gpa);
        defer s.deinit();
        try tests.checkSource(&s, "fn Holder(comptime T: type, comptime Tag: type) type { return struct {\n" ++
            "    const tag = Tag;\n    const K = " ++ constant ++ ";\n    fn read(comptime Outer: type, comptime Next: type) u8 {\n" ++
            "        const U = " ++ kind ++ " { a: u8, b: bool, const k = K; };\n" ++
            \\        if (Outer == void) return Holder(T, Next).read(U, Next);
            \\        return if (Outer == U) 1 else 2;
            \\    }
            \\}; }
            \\export fn start() u8 { return Holder(u8, u8).read(void, u8) * 10 + Holder(u8, u8).read(void, u16); }
        , "start", 12);
    };
}

test "a captured value keeps the type an earlier argument gave it" {
    inline for (.{ "struct", "union(enum)" }) |kind| {
        var s = Session.init(gpa);
        defer s.deinit();
        try tests.checkSource(&s, "fn read(comptime Outer: type, comptime Q: type, comptime n: Q, comptime R: type, comptime next: R) u8 {\n" ++
            "    const U = " ++ kind ++ " { a: u8, b: bool, const k = n; };\n" ++
            \\    if (Outer == void) return read(U, R, next, R, next);
            \\    return if (Outer == U) 1 else 0;
            \\}
            \\const E = enum { x, y };
            \\const F = enum { x, y };
            \\const Alias = E;
            \\export fn start() u8 {
            \\    if (read(void, E, .x, F, .x) + read(void, E, .x, E, .y) + read(void, comptime_int, 3, u8, 3) + read(void, type, u8, type, u16) != 0) return 9;
            \\    return read(void, E, .x, Alias, .x) + read(void, comptime_int, 3, comptime_int, 3) + read(void, type, u8, type, u8);
            \\}
        , "start", 3);
    }
}

test "a type switch selects a captured local struct by its captures" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime Outer: type, comptime T: type, comptime Next: type) u8 {
        \\    const P = struct { x: T };
        \\    const U = struct { a: P, b: bool };
        \\    const V = struct { a: P, b: bool };
        \\    if (Outer == void) return read(U, Next, Next) * 5 + read(V, Next, Next);
        \\    return switch (Outer) { u8, P => 4, V => 1, U => 2, else => 3 };
        \\}
        \\export fn start() u8 { return read(void, u8, u8) * 10 + read(void, u8, u16); }
    , "start", 128);
}

test "a wrapped local type keeps its captures in equality and a type switch" {
    // One switch holds every wrapper of U and of its lookalike V, so losing
    // the wrapper, the captures or the declaration picks another prong.
    inline for (.{ "struct", "union(enum)" }) |kind| inline for (.{ "U", "?U", "*U", "*const U", "?*U", "?*const U" }, 1..) |wrapped, prong| {
        var s = Session.init(gpa);
        defer s.deinit();
        try tests.checkSource(&s, "fn read(comptime Outer: type, comptime T: type, comptime Next: type) u8 {\n" ++
            "    const U = " ++ kind ++ " { a: T, b: bool };\n    const V = " ++ kind ++ " { a: T, b: bool };\n" ++
            "    if (Outer == void) return read(" ++ wrapped ++ ", Next, Next);\n    const equal = Outer == " ++ wrapped ++ ";\n" ++
            \\    const prong = switch (Outer) {
            \\        V, ?V, *V, *const V, ?*V, ?*const V => 9,
            \\        U => 1, ?U => 2, *U => 3, *const U => 4, ?*U => 5, ?*const U => 6,
            \\        else => 7,
            \\    };
            \\    return prong + if (equal) 10 else 0;
            \\}
            \\export fn start() u8 { return read(void, u8, u8) * 10 + read(void, u8, u16); }
        , "start", 10 * (10 + prong) + 7);
    };
}

test "a function that declares neither type compares wrapped captured types" {
    // Make and Other have the same shape. `whole` wraps inside the factory.
    inline for (.{ "struct", "union(enum)" }) |kind| inline for (.{ "?", "*", "*const ", "?*", "?*const " }) |wrapper| inline for (.{ false, true }) |whole| {
        const decl = "(comptime T: type) type { const U = " ++ kind ++ " { a: T, b: bool }; return " ++ (if (whole) wrapper else "") ++ "U; }\n";
        const outer = if (whole) "" else wrapper;
        var s = Session.init(gpa);
        defer s.deinit();
        try tests.checkSource(&s, "fn Make" ++ decl ++ "fn Other" ++ decl ++
            "fn same(comptime A: type, comptime B: type) u8 {\n    const equal = " ++ outer ++ "A == " ++ outer ++ "B;\n" ++
            "    return switch (" ++ outer ++ "A) { " ++ outer ++ "B => if (equal) 1 else 8, else => if (equal) 9 else 2 };\n}\n" ++
            "export fn start() u8 { return same(Make(u8), Make(u8)) * 100 + same(Make(u8), Make(u16)) * 10 + same(Make(u8), Other(u8)); }", "start", 122);
    };
}

const pointer_value_fields = [_][:0]const u8{ "a: T, b: bool", "a: u8, b: bool, const tag = T;" };

fn checkPointerValues(comptime fields: []const u8, comptime wrapper: []const u8, comptime init: []const u8, comptime second: []const u8, expected: u8) !void {
    var s = Session.init(gpa);
    defer s.deinit();
    const decl = "(comptime T: type) type { const U = struct { " ++ fields ++ " }; return U; }\n";
    try tests.checkSource(&s, "fn Make" ++ decl ++ "fn Other" ++ decl ++
        \\fn same(x: anytype, y: anytype) u8 {
        \\    const equal = @TypeOf(x) == @TypeOf(y);
        \\    return switch (@TypeOf(x)) { @TypeOf(y) => if (equal) 1 else 8, else => if (equal) 9 else 2 };
        \\}
        \\
    ++ "export fn start() u8 {\n    var a: Make(u8) = undefined;\n    var b: " ++ second ++ " = undefined;\n" ++
        "    var p: " ++ wrapper ++ "Make(u8) = " ++ (if (init.len == 0) "&a" else init) ++ ";\n    var q: " ++ wrapper ++ second ++ " = " ++ (if (init.len == 0) "&b" else init) ++ ";\n" ++
        \\    _ = .{ &a, &b, &p, &q };
        \\    return same(p, q);
        \\}
    , "start", expected);
}

test "optional pointers to two instances of one shape have different types" {
    // i8 and u8 give U one layout, and with `tag` even the same fields.
    inline for (pointer_value_fields) |fields| inline for (.{ "?*", "?*const " }) |wrapper| inline for (.{ "null", "" }) |init| {
        try checkPointerValues(fields, wrapper, init, "Make(i8)", 2);
        try checkPointerValues(fields, wrapper, init, "Other(u8)", 2);
    };
}

test "optional pointers to one instance have the same type" {
    inline for (pointer_value_fields) |fields| inline for (.{ "?*", "?*const " }) |wrapper| inline for (.{ "null", "" }) |init|
        try checkPointerValues(fields, wrapper, init, "Make(u8)", 1);
}

test "an optional pointer value has the type its frame names" {
    inline for (.{ "?*", "?*const " }) |wrapper| inline for (.{ "null", "&x" }) |init| inline for (.{ "var", "const" }) |storage| {
        var s = Session.init(gpa);
        defer s.deinit();
        try tests.checkSource(&s,
            \\fn read(comptime Outer: type, comptime T: type, comptime Next: type) u8 {
            \\    const U = struct { a: T, b: bool };
            \\    const V = struct { a: T, b: bool };
            \\    var x: U = .{ .a = 7, .b = true };
            \\
        ++ "    " ++ storage ++ " p: " ++ wrapper ++ "U = " ++ init ++ ";\n    _ = .{ &x, &p };\n" ++
            "    if (@TypeOf(p) != " ++ wrapper ++ "U or @TypeOf(p) == " ++ wrapper ++ "V) return 100;\n    if (p) |q| if (q.a != 7) return 101;\n" ++
            \\    if (Outer == void) return read(@TypeOf(p), Next, Next);
            \\    return switch (Outer) { *U, ?*V => 3, @TypeOf(p) => 1, else => 2 };
            \\}
            \\export fn start() u8 { return read(void, u8, u8) * 10 + read(void, u8, u16); }
        , "start", 12);
    };
}

test "optional pointers to two union instances of one shape have different types" {
    inline for (pointer_value_fields) |fields| inline for (.{ "?*", "?*const " }) |wrapper| inline for (.{ .{ "Make(u8)", 1 }, .{ "Make(i8)", 2 }, .{ "Other(u8)", 2 } }) |second| {
        var s = Session.init(gpa);
        defer s.deinit();
        const decl = "(comptime T: type) type { const U = union(enum) { " ++ fields ++ " }; return U; }\n";
        try tests.checkSource(&s, "fn Make" ++ decl ++ "fn Other" ++ decl ++
            \\fn same(x: anytype, y: anytype) u8 {
            \\    const equal = @TypeOf(x) == @TypeOf(y);
            \\    return switch (@TypeOf(x)) { @TypeOf(y) => if (equal) 1 else 8, else => if (equal) 9 else 2 };
            \\}
            \\
        ++ "export fn start() u8 {\n    var p: " ++ wrapper ++ "Make(u8) = null;\n    var q: " ++ wrapper ++ second[0] ++ " = null;\n" ++
            \\    _ = .{ &p, &q };
            \\    return same(p, q);
            \\}
        , "start", second[1]);
    };
}

test "an optional pointer to a captured union keeps its type and address" {
    inline for (.{ "?*", "?*const " }) |wrapper| inline for (.{ "var", "const" }) |storage| {
        var s = Session.init(gpa);
        defer s.deinit();
        try tests.checkSource(&s,
            \\fn read(outer: anytype, comptime Next: type, comptime T: type) u8 {
            \\    const U = union(enum) { a: T, b: bool };
            \\    const V = union(enum) { a: T, b: bool };
            \\    var x: U = .{ .a = 7 };
            \\
        ++ "    " ++ storage ++ " p: " ++ wrapper ++ "U = &x;\n    _ = .{ &x, &p };\n    x = .{ .a = 9 };\n" ++
            "    if (@TypeOf(p) != " ++ wrapper ++ "U or @TypeOf(p) == " ++ wrapper ++ "V or @TypeOf(p.?) != " ++ wrapper[1..] ++ "U) return 100;\n    if (p.?.a != 9) return 101;\n" ++
            \\    if (@TypeOf(outer) == void) return read(p, Next, Next);
            \\    if (outer.?.a != 9) return 102;
            \\    return switch (@TypeOf(outer)) { *U, ?*V => 3, @TypeOf(p) => 1, else => 2 };
            \\}
            \\export fn start() u8 { return read({}, u8, u8) * 10 + read({}, i8, u8); }
        , "start", 12);
    };
}

test "an optional union pointer takes no address from another instance" {
    // The second frame's U has the same declaration and layout.
    inline for (.{ .{ "u8", true }, .{ "i8", false } }) |inner| {
        var s = Session.init(gpa);
        defer s.deinit();
        const result = tests.checkSource(&s, "fn read(outer: anytype, comptime T: type) u8 {\n" ++
            \\    const U = union(enum) { a: u8, b: bool, const tag = T; };
            \\    var x: U = .{ .a = 7 };
            \\    var p: ?*U = &x;
            \\    _ = .{ &x, &p };
            \\
        ++ "    if (@TypeOf(outer) == void) return read(p, " ++ inner[0] ++ ");\n" ++
            \\    const q: ?*U = outer;
            \\    return q.?.a;
            \\}
            \\export fn start() u8 { return read({}, u8); }
        , "start", 7);
        if (inner[1]) try result else try testing.expectError(error.TypeMismatch, result);
    }
}

test "a pointer to a factory's own specialization matches from inside and outside" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn is(comptime O: type) u8 { return switch (O) { *Make(u8) => 1, *Make(u16) => 2, *const Make(u8) => 3, else => 4 }; }
        \\fn Make(comptime T: type) type {
        \\    return struct {
        \\        a: T,
        \\        const Self = @This();
        \\        fn inside(comptime O: type) u8 { return switch (O) { *Self => 1, ?*Self => 2, else => 3 }; }
        \\        fn outside() u8 { return is(*Self) * 10 + is(*const Self); }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const A = Make(u8);
        \\    if (A.outside() != 13 or Make(u16).outside() != 24) return 0;
        \\    return A.inside(*A) * 100 + A.inside(?*A) * 10 + A.inside(*Make(u16));
        \\}
    , "start", 123);
}

test "the child of a reflected pointer keeps its captures" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime Outer: type, comptime T: type, comptime Next: type) u8 {
        \\    const U = struct { a: T, b: bool };
        \\    if (Outer == void) return read(*U, Next, Next);
        \\    return if (@typeInfo(Outer).pointer.child == U) 1 else 2;
        \\}
        \\export fn start() u8 { return read(void, u8, u8) * 10 + read(void, u8, u16); }
    , "start", 12);
}

test "equality rejects a wrapped type whose captures it lost" {
    // Zig returns 2 for each. The pointer to an enum or opaque type carries
    // the declaration alone, which would silently compare equal.
    inline for (.{ "enum(T) { x, y }", "opaque { const k = T; }" }) |decl| inline for (.{ "*U", "?*U" }) |wrapped| {
        var s = Session.init(gpa);
        defer s.deinit();
        try testing.expectError(error.UnsupportedExpression, s.compile("fn read(comptime Outer: type, comptime T: type, comptime Next: type) u8 {\n    const U = " ++ decl ++ ";\n" ++
            "    if (Outer == void) return read(" ++ wrapped ++ ", Next, Next);\n    return if (Outer == " ++ wrapped ++ ") 1 else 2;\n}\n" ++
            "export fn start() u8 { return read(void, u8, u16); }", "start"));
    };
}

test "equality rejects a captured struct it cannot tell from another instance" {
    // Zig returns 1 for each. The caller froze no value for the string or
    // the slice's child, so a guess would silently pick a branch.
    for ([_][:0]const u8{
        \\fn read(comptime Outer: type, comptime text: []const u8) u8 {
        \\    const U = struct { a: u8, b: bool, const k = text; };
        \\    if (Outer == void) return read(U, text);
        \\    return if (Outer == U) 1 else 2;
        \\}
        \\export fn start() u8 { return read(void, "a"); }
        ,
        \\fn read(comptime Outer: type, comptime T: type) u8 {
        \\    const U = struct { a: T, b: bool };
        \\    if (Outer == void) return read(U, T);
        \\    return if ([]const Outer == []const U) 1 else 2;
        \\}
        \\export fn start() u8 { return read(void, u8); }
        ,
    }) |source| {
        var s = Session.init(gpa);
        defer s.deinit();
        try testing.expectError(error.UnsupportedExpression, s.compile(source, "start"));
    }
}

test "equality rejects a captured union it cannot tell from another instance" {
    // Zig returns 1. The string's address belongs to one frame, so a guess
    // would silently call the types different.
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.UnsupportedExpression, s.compile(
        \\fn read(comptime Outer: type, comptime text: []const u8) u8 {
        \\    const U = union(enum) { a: u8, b: bool, const k = text; };
        \\    if (Outer == void) return read(U, text);
        \\    return if (Outer == U) 1 else 2;
        \\}
        \\export fn start() u8 { return read(void, "a"); }
    , "start"));
}

test "a pointer to a literal of a returned union reads the call's payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn G(comptime T: type) type { return union(enum) { a: T, b }; }
        \\export fn start() u8 {
        \\    const p: *const G(u8) = &.{ .a = 4 };
        \\    const q: *const G(u16) = &.{ .a = 700 };
        \\    const r: *const G(u8) = &.b;
        \\    const x = switch (p.*) { .a => |n| n, .b => 1 };
        \\    const y: u8 = switch (q.*) { .a => |n| @intCast(n / 100), .b => 1 };
        \\    return x * 25 + y * 5 + switch (r.*) { .a => |n| n, .b => 1 };
        \\}
    , "start", 136);
}

test "a pointer to a literal takes a plain union's type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const F = union(enum) { a: u8, b };
        \\export fn start() u8 {
        \\    const U = union(enum) { a: u8, b };
        \\    const p: *const U = &.{ .a = 4 };
        \\    const q: *const F = &.b;
        \\    return switch (p.*) { .a => |n| n * 10, .b => 1 } + switch (q.*) { .a => |n| n, .b => 2 };
        \\}
    , "start", 42);
}

test "a returned union crosses calls by value, by pointer and as a literal" {
    inline for (.{ "G(u8)", "A", "N.G(u8)" }) |ty| {
        var s = Session.init(gpa);
        defer s.deinit();
        try tests.checkSource(&s, "fn G(comptime T: type) type { return union(enum) { a: T, b }; }\n" ++
            "const N = struct { fn G(comptime T: type) type { return union(enum) { a: T, b }; } };\nconst A = G(u8);\n" ++
            "fn value(x: " ++ ty ++ ") u8 { return switch (x) { .a => |n| n, .b => 1 }; }\n" ++
            "fn view(p: *const " ++ ty ++ ") u8 { return switch (p.*) { .a => |n| n, .b => 1 }; }\n" ++
            "fn put(p: *" ++ ty ++ ", n: u8) void { p.* = .{ .a = n }; }\n" ++
            "export fn start() u8 {\n    var x: " ++ ty ++ " = .b;\n    const p = &x;\n    const before = view(p);\n    put(p, 3);\n" ++
            "    p.a += 1;\n    return before * 100 + value(x) * 10 + view(&x) + value(.b) + view(&.{ .a = 6 }) + view(&.b);\n}\n", "start", 152);
    }
}

test "a generic function takes the union its type argument selects" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn G(comptime T: type) type { return union(enum) { a: T, b }; }
        \\fn value(comptime T: type, x: G(T)) T { return switch (x) { .a => |n| n, .b => 1 }; }
        \\fn view(comptime T: type, p: *const G(T)) T { return switch (p.*) { .a => |n| n, .b => 1 }; }
        \\export fn start() u8 {
        \\    const n = value(u16, .{ .a = 300 }) + view(u16, &.{ .a = 400 });
        \\    return @as(u8, @intCast(n / 100)) * 10 + value(u8, .{ .a = 4 }) + view(u8, &.b);
        \\}
    , "start", 75);
}

test "methods of a returned union keep the call's captures" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn G(comptime T: type) type {
        \\    return union(enum) {
        \\        a: T,
        \\        b,
        \\        const Self = @This();
        \\        fn init(n: T) Self { return .{ .a = n }; }
        \\        fn get(u: Self) T { return switch (u) { .a => |n| n, .b => 1 }; }
        \\        fn peek(u: *const Self) T { return switch (u.*) { .a => |n| n, .b => 1 }; }
        \\        fn set(u: *Self, n: T) void { u.* = .{ .a = n }; }
        \\        fn next(u: Self) Self { return .{ .a = u.get() + 1 }; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var x: G(u8) = .init(2);
        \\    const first = x.peek();
        \\    x.set(3);
        \\    var y = G(u16).init(400);
        \\    y.a += 100;
        \\    return first * 100 + x.next().get() * 10 + @as(u8, @intCast(y.peek() / 100)) + @sizeOf(G(u16));
        \\}
    , "start", 249);
}

test "a function returns a union that a type function made" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn G(comptime T: type) type { return union(enum) { a: T, b }; }
        \\fn plain(n: u16) G(u16) { return .{ .a = n }; }
        \\fn optional(n: u8) ?G(u8) { return if (n == 0) null else .{ .a = n }; }
        \\fn fallible(n: u8) error{Zero}!G(u8) { return if (n == 0) error.Zero else .{ .a = n }; }
        \\export fn start() u8 {
        \\    var x = plain(500);
        \\    const p: *G(u16) = &x;
        \\    p.a += 100;
        \\    const y: G(u8) = optional(4) orelse .b;
        \\    const z: G(u8) = fallible(3) catch .b;
        \\    const none: u8 = if (optional(0) == null) 1 else 0;
        \\    const tag = G(u8).b;
        \\    const failed: u8 = if (fallible(0)) |_| 0 else |_| 1;
        \\    return @as(u8, @intCast(x.a / 100)) * 20 + y.a * 10 + z.a + none + failed + @intFromBool(tag == .b);
        \\}
    , "start", 166);
}

test "a union from another call or function never stands in" {
    // The unused capture leaves equal storage behind distinct types.
    const prelude =
        \\fn G(comptime T: type) type { return union(enum) { a: u8, b, const t = T; }; }
        \\fn H(comptime T: type) type { return union(enum) { a: u8, b, const t = T; }; }
        \\const A = G(u8);
        \\var n: u8 = 1;
        \\fn value(x: G(u8)) u8 { return x.a; }
        \\fn view(p: *const G(u8)) u8 { return p.a; }
        \\fn alias(p: *const A) u8 { return p.a; }
        \\fn generic(comptime T: type, p: *const G(T)) u8 { return p.a; }
        \\
    ;
    inline for (.{ "G(u16)", "H(u8)" }) |other| inline for (.{
        "const p: *G(u8) = &y; return p.a;",
        "const p: *const G(u8) = &y; return p.a;",
        "const p: ?*const G(u8) = &y; return p.?.a;",
        "const x: G(u8) = y; return x.a;",
        "var x: G(u8) = .b; x = y; return x.a;",
        "return value(y);",
        "return view(&y);",
        "return alias(&y);",
        "return generic(u8, &y);",
        "const x: G(u8) = make(); return x.a;",
        "return value(make());",
        "return wrong().a;",
    }) |body| {
        var s = Session.init(gpa);
        defer s.deinit();
        if (s.compile(prelude ++ "fn make() " ++ other ++ " { return .{ .a = n }; }\nfn wrong() G(u8) { var y: " ++ other ++ " = .{ .a = n }; _ = &y; return y; }\n" ++
            "export fn start() u8 { var y: " ++ other ++ " = .{ .a = n }; _ = &y; " ++ body ++ " }", "start")) |_|
        {
            std.debug.print("accepted {s}: {s}\n", .{ other, body });
            return error.TestUnexpectedResult;
        } else |err| try testing.expectEqual(error.TypeMismatch, err);
    };
}

test "a pointer to a union literal checks the literal and its constness" {
    inline for (.{ "G(u8)", "U" }) |ty| inline for (.{
        .{ "const p: *T = &.{ .a = 4 };", error.TypeMismatch },
        .{ "const x: T = .b; const p: *T = &x;", error.TypeMismatch },
        .{ "const p: *const T = &.{ .z = 4 };", error.MissingMember },
        .{ "const p: *const T = &.{ .a = 4, .b = {} };", error.TypeMismatch },
        .{ "const p: *const T = &.{ .a = 400 };", error.OutOfRange },
        .{ "const p: *const T = &.a;", error.TypeMismatch },
        .{ "const p: *const T = &.z;", error.MissingMember },
    }) |case| {
        var s = Session.init(gpa);
        defer s.deinit();
        try testing.expectError(case[1], s.compile("fn G(comptime V: type) type { return union(enum) { a: V, b }; }\nconst U = union(enum) { a: u8, b };\n" ++
            "export fn start() u8 { const T = " ++ ty ++ "; " ++ case[0] ++ " return switch (p.*) { .a => |n| n, .b => 1 }; }", "start"));
    };
}

test "a reflected struct field points optionally at its own type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const W = struct {
        \\    n: u32 = 0,
        \\    fn write(w: *W, v: anytype) error{Full}!void {
        \\        const T = @TypeOf(v);
        \\        switch (@typeInfo(T)) {
        \\            .int => w.n = w.n * 3 + v,
        \\            .bool => w.n += @intFromBool(v),
        \\            .@"union" => |u| {
        \\                const Tag = u.tag_type.?;
        \\                inline for (u.field_names) |name| if (v == @field(Tag, name)) try w.write(@field(v, name));
        \\            },
        \\            .@"struct" => |s| {
        \\                if (@hasDecl(T, "stringify")) return v.stringify(w);
        \\                inline for (s.field_names, s.field_types) |name, field_type| {
        \\                    var emit = true;
        \\                    if (@typeInfo(field_type) == .optional) {
        \\                        if (@field(v, name) == null) emit = false;
        \\                    }
        \\                    if (emit) try w.write(@field(v, name));
        \\                }
        \\            },
        \\            .optional => if (v) |x| {
        \\                try w.write(x);
        \\            },
        \\            .pointer => |p| switch (p.size) {
        \\                .one => return w.write(v.*),
        \\                else => for (v) |x| {
        \\                    try w.write(x);
        \\                },
        \\            },
        \\            else => unreachable,
        \\        }
        \\    }
        \\};
        \\const Range = struct { a: u32, b: u32 };
        \\const Sel = struct { range: Range, parent: ?*const Sel = null };
        \\fn run() error{Full}!u32 {
        \\    const outer: Sel = .{ .range = .{ .a = 1, .b = 2 } };
        \\    const s: Sel = .{ .range = .{ .a = 3, .b = 0 }, .parent = &outer };
        \\    var w: W = .{};
        \\    try w.write(s);
        \\    return @intCast(w.n - 44);
        \\}
        \\export fn start() u8 {
        \\    return @intCast(run() catch 1);
        \\}
    , "start", 42);
}

test "a reflected slice names an element beside the enclosing struct" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const W = struct {
        \\    n: u32 = 0,
        \\    fn write(w: *W, v: anytype) error{Full}!void {
        \\        const T = @TypeOf(v);
        \\        switch (@typeInfo(T)) {
        \\            .int => w.n = w.n * 3 + v,
        \\            .bool => w.n += @intFromBool(v),
        \\            .@"union" => |u| {
        \\                const Tag = u.tag_type.?;
        \\                inline for (u.field_names) |name| if (v == @field(Tag, name)) try w.write(@field(v, name));
        \\            },
        \\            .@"struct" => |s| {
        \\                if (@hasDecl(T, "stringify")) return v.stringify(w);
        \\                inline for (s.field_names, s.field_types) |name, field_type| {
        \\                    var emit = true;
        \\                    if (@typeInfo(field_type) == .optional) {
        \\                        if (@field(v, name) == null) emit = false;
        \\                    }
        \\                    if (emit) try w.write(@field(v, name));
        \\                }
        \\            },
        \\            .optional => if (v) |x| {
        \\                try w.write(x);
        \\            },
        \\            .pointer => |p| switch (p.size) {
        \\                .one => return w.write(v.*),
        \\                else => for (v) |x| {
        \\                    try w.write(x);
        \\                },
        \\            },
        \\            else => unreachable,
        \\        }
        \\    }
        \\};
        \\const mod = struct { const Partial = struct { a: u32, b: ?u32 = null }; const Whole = struct { a: u32 }; };
        \\const Doc = struct {
        \\    const Event = union(enum) { partial: mod.Partial, whole: mod.Whole };
        \\    const Change = struct { n: u32, events: []const Event };
        \\};
        \\fn run() error{Full}!u32 {
        \\    var es = [_]Doc.Event{ .{ .partial = .{ .a = 1, .b = 2 } }, .{ .whole = .{ .a = 4 } } };
        \\    var w: W = .{};
        \\    try w.write(Doc.Change{ .n = 1, .events = &es });
        \\    return @intCast(w.n - 4);
        \\}
        \\export fn start() u8 {
        \\    return @intCast(run() catch 1);
        \\}
    , "start", 42);
}

test "a reflected optional field holds a type function result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const W = struct {
        \\    n: u32 = 0,
        \\    fn write(w: *W, v: anytype) error{Full}!void {
        \\        const T = @TypeOf(v);
        \\        switch (@typeInfo(T)) {
        \\            .int => w.n = w.n * 3 + v,
        \\            .bool => w.n += @intFromBool(v),
        \\            .@"union" => |u| {
        \\                const Tag = u.tag_type.?;
        \\                inline for (u.field_names) |name| if (v == @field(Tag, name)) try w.write(@field(v, name));
        \\            },
        \\            .@"struct" => |s| {
        \\                if (@hasDecl(T, "stringify")) return v.stringify(w);
        \\                inline for (s.field_names, s.field_types) |name, field_type| {
        \\                    var emit = true;
        \\                    if (@typeInfo(field_type) == .optional) {
        \\                        if (@field(v, name) == null) emit = false;
        \\                    }
        \\                    if (emit) try w.write(@field(v, name));
        \\                }
        \\            },
        \\            .optional => if (v) |x| {
        \\                try w.write(x);
        \\            },
        \\            .pointer => |p| switch (p.size) {
        \\                .one => return w.write(v.*),
        \\                else => for (v) |x| {
        \\                    try w.write(x);
        \\                },
        \\            },
        \\            else => unreachable,
        \\        }
        \\    }
        \\};
        \\fn Map(comptime V: type) type {
        \\    return struct { items: []const V,
        \\        pub fn stringify(m: @This(), w: *W) error{Full}!void { for (m.items) |i| try w.write(i); } };
        \\}
        \\const Edit = struct { a: u32, b: u32 };
        \\const Work = struct { changes: ?Map([]const Edit) = null, n: ?u32 = null };
        \\fn run() error{Full}!u32 {
        \\    var es = [_]Edit{ .{ .a = 1, .b = 2 } };
        \\    var ms = [_][]const Edit{&es};
        \\    var w: W = .{};
        \\    try w.write(Work{ .changes = .{ .items = &ms }, .n = 7 });
        \\    return @intCast(w.n + 20);
        \\}
        \\export fn start() u8 {
        \\    return @intCast(run() catch 1);
        \\}
    , "start", 42);
}

test "struct fields declare their optional and slice unions inline" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const W = struct {
        \\    n: u32 = 0,
        \\    fn write(w: *W, v: anytype) error{Full}!void {
        \\        const T = @TypeOf(v);
        \\        switch (@typeInfo(T)) {
        \\            .int => w.n = w.n * 3 + v,
        \\            .bool => w.n += @intFromBool(v),
        \\            .@"union" => |u| {
        \\                const Tag = u.tag_type.?;
        \\                inline for (u.field_names) |name| if (v == @field(Tag, name)) try w.write(@field(v, name));
        \\            },
        \\            .@"struct" => |s| {
        \\                if (@hasDecl(T, "stringify")) return v.stringify(w);
        \\                inline for (s.field_names, s.field_types) |name, field_type| {
        \\                    var emit = true;
        \\                    if (@typeInfo(field_type) == .optional) {
        \\                        if (@field(v, name) == null) emit = false;
        \\                    }
        \\                    if (emit) try w.write(@field(v, name));
        \\                }
        \\            },
        \\            .optional => if (v) |x| {
        \\                try w.write(x);
        \\            },
        \\            .pointer => |p| switch (p.size) {
        \\                .one => return w.write(v.*),
        \\                else => for (v) |x| {
        \\                    try w.write(x);
        \\                },
        \\            },
        \\            else => unreachable,
        \\        }
        \\    }
        \\};
        \\fn Writer(comptime T: type) type {
        \\    return struct {
        \\        pub fn stringify(v: T, w: *W) error{Full}!void {
        \\            switch (v) {
        \\                inline else => |x| try w.write(x),
        \\            }
        \\            w.n += 1;
        \\        }
        \\    };
        \\}
        \\const Sync = struct {
        \\    one: ?union(enum) { f: A, n: u32, pub const stringify = Writer(@This()).stringify; } = null,
        \\    many: ?[]const union(enum) { b: bool, a: A, pub const stringify = Writer(@This()).stringify; } = null,
        \\    const A = struct { x: u32 };
        \\};
        \\fn run() error{Full}!u32 {
        \\    var w: W = .{};
        \\    try w.write(Sync{ .one = .{ .f = .{ .x = 2 } }, .many = &.{ .{ .b = true }, .{ .a = .{ .x = 5 } } } });
        \\    try w.write(Sync{});
        \\    return @intCast(w.n + 28);
        \\}
        \\export fn start() u8 {
        \\    return @intCast(run() catch 1);
        \\}
    , "start", 42);
}

test "an inline struct field stores a parsed slice of byte unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct {
        \\    const Tag = union(enum) { empty, custom: []const u8 };
        \\};
        \\fn parse(comptime T: type, tags: []const Item.Tag) error{Bad}!T {
        \\    switch (@typeInfo(T)) {
        \\        .optional => |o| return try parse(o.child, tags),
        \\        .@"struct" => |s| {
        \\            var r: T = undefined;
        \\            inline for (s.field_names, s.field_types) |name, F| @field(r, name) = try parse(F, tags);
        \\            return r;
        \\        },
        \\        .pointer => return tags,
        \\        else => unreachable,
        \\    }
        \\}
        \\const Client = struct { tags: ?struct { valueSet: []const Item.Tag } = null };
        \\export fn start() u8 {
        \\    const tags = [_]Item.Tag{ .empty, .{ .custom = "abc" } };
        \\    const c = parse(Client, &tags) catch return 1;
        \\    const set = c.tags.?.valueSet;
        \\    if (set[0] != .empty) return 2;
        \\    return @intCast(set.len * 20 + set[1].custom.len - 1);
        \\}
    , "start", 42);
}

test "a parser fills a recursive optional pointer through reflection" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Range = struct { a: u32, b: u32 };
        \\const Sel = struct { range: Range, parent: ?*const Sel = null };
        \\var pool: [4]Sel = undefined;
        \\fn parse(comptime T: type, n: *u32) error{Bad}!T {
        \\    switch (@typeInfo(T)) {
        \\        .int => {
        \\            n.* += 1;
        \\            return n.*;
        \\        },
        \\        .optional => |o| {
        \\            if (n.* > 3) return null;
        \\            return try parse(o.child, n);
        \\        },
        \\        .@"struct" => |s| {
        \\            var r: T = undefined;
        \\            inline for (s.field_names, s.field_types) |name, F| @field(r, name) = try parse(F, n);
        \\            return r;
        \\        },
        \\        .pointer => |p| {
        \\            const r: *p.child = &pool[n.*];
        \\            r.* = try parse(p.child, n);
        \\            return r;
        \\        },
        \\        else => unreachable,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var n: u32 = 0;
        \\    const s = parse(Sel, &n) catch return 1;
        \\    const p = s.parent orelse return 2;
        \\    if (p.parent != null) return 3;
        \\    return @intCast(s.range.b * 10 + p.range.a * 6 + p.range.b);
        \\}
    , "start", 42);
}
test "an inline prong rebuilds a variant inside a record result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Type = struct { data: Data, is_type_val: bool,
        \\    const Data = union(enum) {
        \\        pointer: struct { size: u8, is_const: bool, elem_ty: *const Type },
        \\        array: struct { count: ?u64, elem_ty: *const Type },
        \\        other: u32,
        \\    };
        \\};
        \\fn swap(ty: Type, new: *const Type) ?Type {
        \\    switch (ty.data) {
        \\        inline .pointer, .array => |info, tag| {
        \\            var new_info = info;
        \\            new_info.elem_ty = new;
        \\            const data = @unionInit(Type.Data, @tagName(tag), new_info);
        \\            return .{ .data = data, .is_type_val = ty.is_type_val };
        \\        },
        \\        .other => return null,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const a: Type = .{ .data = .{ .other = 40 }, .is_type_val = true };
        \\    const b: Type = .{ .data = .{ .other = 1 }, .is_type_val = true };
        \\    const p = swap(.{ .data = .{ .pointer = .{ .size = 7, .is_const = true, .elem_ty = &a } }, .is_type_val = false }, &b).?;
        \\    const q = swap(.{ .data = .{ .array = .{ .count = 6, .elem_ty = &a } }, .is_type_val = true }, &a).?;
        \\    if (swap(a, &b) != null or p.is_type_val or !q.is_type_val or !p.data.pointer.is_const) return 1;
        \\    return @intCast(p.data.pointer.elem_ty.data.other + q.data.array.elem_ty.data.other + q.data.array.count.? + p.data.pointer.size - 12);
        \\}
    , "start", 42);
}

test "a union value keeps its payload after the source record changes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Type = struct { data: Data, is_type_val: bool,
        \\    const Data = union(enum) { pointer: P, other: u32 };
        \\    const P = struct { size: u32, elem: *const u32 };
        \\};
        \\fn mk(info: Type.P, x: *const u32, name: enum { a, b }) [2]u32 {
        \\    var new_info = info;
        \\    new_info.elem = x;
        \\    const data = @unionInit(Type.Data, "pointer", new_info);
        \\    new_info.size = 99;
        \\    const t: Type = .{ .data = data, .is_type_val = name == .a };
        \\    new_info.size += 1;
        \\    const u: Type = .{ .data = data, .is_type_val = name == .a };
        \\    return .{ t.data.pointer.size + t.data.pointer.elem.*, u.data.pointer.size + new_info.size };
        \\}
        \\export fn start() u8 {
        \\    const v: u32 = 7;
        \\    const w: u32 = 9;
        \\    const r = mk(.{ .size = 12, .elem = &v }, &w, .a);
        \\    return @intCast(r[0] + r[1] - 91);
        \\}
    , "start", 42);
}

test "optional slice fields of reflected unions keep every dependency" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const t = struct {
        \\    const Item = struct { n: u32 };
        \\    const Items = []const Item;
        \\    const R0 = struct { items: ?Items = null };
        \\    const R1 = struct { items: ?Items = null };
        \\    const R2 = struct { items: ?Items = null };
        \\    const R3 = struct { items: ?Items = null };
        \\};
        \\const U0 = union(enum) { r: t.R0 };
        \\const U1 = union(enum) { r: t.R1 };
        \\const U2 = union(enum) { r: t.R2 };
        \\const U3 = union(enum) { r: t.R3 };
        \\const All = struct { u0: ?U0 = null, u1: ?U1 = null, u2: ?U2 = null, u3: ?U3 = null };
        \\var sum: u32 = 0;
        \\fn add(v: anytype) void {
        \\    switch (@typeInfo(@TypeOf(v))) {
        \\        .int => sum += v,
        \\        .optional => if (v) |p| add(p),
        \\        .pointer => for (v) |x| add(x),
        \\        .@"union" => switch (v) {
        \\            inline else => |p| add(p),
        \\        },
        \\        .@"struct" => |info| inline for (info.field_names) |name| add(@field(v, name)),
        \\        else => {},
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const items = [_]t.Item{ .{ .n = 5 }, .{ .n = 37 } };
        \\    add(All{ .u1 = .{ .r = .{ .items = &items } } });
        \\    return @intCast(sum);
        \\}
    , "start", 42);
}
