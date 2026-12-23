const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const gpa = testing.allocator;

const ir = @import("ir");
const memory = @import("memory");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "mutations of enum arrays in struct fields leave their copies alone across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const Kind = lib.Kind;
        \\const State = lib.State;
        \\const Pair = struct { items: [2]State, tail: u16 };
        \\var global: State = .{ .k = .{ .a, .b, .c } };
        \\fn hash(s: *const State) u32 {
        \\    var n: u32 = s.n;
        \\    for (s.k) |e| n = n *% 7 +% @backingInt(e);
        \\    for (s.rows) |row| {
        \\        for (row) |e| n = n *% 7 +% @backingInt(e);
        \\    }
        \\    for (s.flags) |f| n = n *% 2 +% @intFromBool(f);
        \\    return n;
        \\}
        \\fn list(ks: []const Kind) u32 {
        \\    var n: u32 = 0;
        \\    for (ks) |e| n = n *% 7 +% @backingInt(e);
        \\    return n;
        \\}
        \\fn size(comptime e: Kind) u32 {
        \\    return @sizeOf([@backingInt(e)]u16);
        \\}
        \\fn reset(s: *State, x: Kind) void {
        \\    s.k = .{ x, .a, x };
        \\}
        \\fn local(x: Kind, i: usize) u32 {
        \\    var s = lib.start;
        \\    const held = s.k;
        \\    const view = &s.k;
        \\    s.k[i] = x;
        \\    const mid = list(&held) *% 31 +% list(view);
        \\    s.k = .{ .b, x, .b };
        \\    s.rows[1] = s.rows[0];
        \\    s.flags[i] = false;
        \\    return mid *% 31 +% hash(&s) *% 31 +% list(&held);
        \\}
        \\fn shared(x: Kind, i: usize) u32 {
        \\    const before = global.k;
        \\    global.k = lib.start.k;
        \\    global.k[i] = x;
        \\    const copy = global;
        \\    reset(&global, x);
        \\    global.rows[0][i] = x;
        \\    return list(&before) *% 31 +% hash(&copy) *% 31 +% hash(&global);
        \\}
        \\fn nested(x: Kind, i: usize) u32 {
        \\    var p: Pair = .{ .items = .{ lib.start, .{ .k = @splat(x) } }, .tail = 5 };
        \\    const old = p.items[0].k;
        \\    p.items[i].k = p.items[1 - i].k;
        \\    p.items[1 - i].k = .{ x, x, .a };
        \\    const w = &p.items[i].k;
        \\    w[2] = .b;
        \\    return hash(&p.items[0]) *% 31 +% hash(&p.items[1]) *% 31 +% list(&old) +% p.tail;
        \\}
        \\fn fixed(from: u32) u32 {
        \\    var n = from;
        \\    inline for (lib.start.k) |e| n = n *% 7 +% size(e);
        \\    return n *% 7 +% size(lib.start.k[1]) +% list(lib.start.k[1..]) +% @as(u32, lib.start.k.len);
        \\}
        \\export fn locals() u32 {
        \\    var x: Kind = .c;
        \\    var i: usize = 1;
        \\    _ = .{ &x, &i };
        \\    return local(x, i) *% 31 +% fixed(1);
        \\}
        \\export fn globals() u32 {
        \\    var x: Kind = .c;
        \\    var i: usize = 1;
        \\    _ = .{ &x, &i };
        \\    return shared(x, i);
        \\}
        \\export fn items() u32 {
        \\    var x: Kind = .c;
        \\    var i: usize = 1;
        \\    _ = .{ &x, &i };
        \\    return nested(x, i);
        \\}
    ;
    const revisions = [_]struct { [:0]const u8, [3]u32 }{
        .{
            \\pub const Kind = enum(u8) { a = 1, b = 2, c = 5 };
            \\pub const State = struct {
            \\    n: u8 = 3,
            \\    k: [3]Kind,
            \\    rows: [2][2]Kind = .{ .{ .a, .b }, .{ .c, .c } },
            \\    flags: [2]bool = .{ true, true },
            \\};
            \\pub const start: State = .{ .k = .{ .c, .a, .b } };
            ,
            .{ 2162721707, 402731268, 772118065 },
        },
        .{
            \\pub const Kind = enum(u8) { a = 1, b = 2, c = 5 };
            \\pub const State = struct {
            \\    n: u8 = 3,
            \\    k: [3]Kind,
            \\    rows: [2][2]Kind = .{ .{ .a, .b }, .{ .c, .c } },
            \\    flags: [2]bool = .{ true, true },
            \\};
            \\pub const start: State = .{ .k = .{ .c, .b, .b } };
            ,
            .{ 2162930568, 402731268, 774202140 },
        },
        .{
            \\pub const Kind = enum(u8) { a = 1, b = 2, c = 5 };
            \\pub const State = struct {
            \\    n: u8 = 3,
            \\    k: [3]Kind,
            \\    rows: [2][2]Kind = .{ .{ .a, .b }, .{ .c, .a } },
            \\    flags: [2]bool = .{ true, true },
            \\};
            \\pub const start: State = .{ .k = .{ .c, .b, .b } };
            ,
            .{ 2162930568, 402730756, 774201148 },
        },
        .{
            \\pub const Kind = enum(u8) { a = 1, b = 3, c = 5 };
            \\pub const State = struct {
            \\    n: u8 = 3,
            \\    k: [3]Kind,
            \\    rows: [2][2]Kind = .{ .{ .a, .b }, .{ .c, .a } },
            \\    flags: [2]bool = .{ true, true },
            \\};
            \\pub const start: State = .{ .k = .{ .c, .b, .b } };
            ,
            .{ 2624834627, 403034773, 776595100 },
        },
    };
    for (revisions) |revision| {
        const source, const expected = revision;
        for ([_][]const u8{ "locals", "globals", "items" }, expected) |entry, value| {
            try tests.checkFiles(&s, &.{
                .{ .path = "root.zig", .bytes = root },
                .{ .path = "lib.zig", .bytes = source },
            }, entry, value);
        }
    }
}

test "fixed rows of enums, integers and bools specialize calls across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const ops = @import("ops.zig");
        \\const Kind = ops.Kind;
        \\fn cost(comptime k: Kind) i32 {
        \\    const Pad = [if (k == .b) 3 else 5]u8;
        \\    return @as(i32, @backingInt(k)) + @sizeOf(Pad);
        \\}
        \\fn size(comptime w: u16) i32 {
        \\    return @sizeOf([w]u16);
        \\}
        \\fn pairs(from: i32, skip: Kind) i32 {
        \\    var n = from;
        \\    inline for (ops.pairs) |row| {
        \\        inline for (row) |k| if (k != skip) {
        \\            n = n * 2 + cost(k);
        \\        };
        \\    }
        \\    return n + cost(ops.pairs[1][0]);
        \\}
        \\fn cube(from: i32) i32 {
        \\    var n = from;
        \\    inline for (&ops.Group.cube) |*plane| {
        \\        for (plane) |row| {
        \\            for (row) |k| n = n * 2 + @backingInt(k);
        \\        }
        \\    }
        \\    return n;
        \\}
        \\fn widths(from: i32) i32 {
        \\    const local = [_][2]u16{ ops.widths[0], .{ 4, 1 }, @splat(2) };
        \\    var n = from;
        \\    for (local) |row| {
        \\        for (row) |w| if (w != 4) {
        \\            n = n * 2 + size(w);
        \\        };
        \\    }
        \\    return n;
        \\}
        \\fn table(rows: *const [3][2]Kind, tail: []const [2]Kind, flags: *const [2][3]bool, i: usize) i32 {
        \\    return @backingInt(rows[i][1]) + @as(i32, @backingInt(tail[i][0])) * 10 + @as(i32, @intFromBool(flags[i][2])) * 100;
        \\}
        \\const folded = widths(1);
        \\export fn start() i32 {
        \\    var one: i32 = 1;
        \\    var i: usize = 1;
        \\    var skip: Kind = .b;
        \\    _ = .{ &one, &i, &skip };
        \\    return pairs(one, skip) + cube(one) * 3 + folded * 5 + table(&ops.pairs, ops.pairs[1..], &ops.flags, i) * 7;
        \\}
    ;
    const revisions = [_]struct { [:0]const u8, i32 }{
        .{
            \\pub const Kind = enum(i8) { a = -3, b = 0, c = 7 };
            \\const first = [2]Kind{ .c, .a };
            \\pub const pairs = [_][2]Kind{ first, .{ .b, .c }, @splat(.a) };
            \\pub const Group = struct {
            \\    const mid: Kind = .c;
            \\    pub const cube: [2][2][2]Kind = .{ .{ .{ .a, mid }, .{ .b, .b } }, .{ .{ .c, .a }, @splat(mid) } };
            \\};
            \\pub const widths = [_][2]u16{ .{ 3, 4 }, .{ 1, 1 } };
            \\pub const flags = [_][3]bool{ .{ true, false, false }, .{ false, false, true } };
            ,
            2411,
        },
        .{
            \\pub const Kind = enum(i8) { a = -3, b = 0, c = 7 };
            \\const first = [2]Kind{ .b, .a };
            \\pub const pairs = [_][2]Kind{ first, .{ .b, .c }, @splat(.a) };
            \\pub const Group = struct {
            \\    const mid: Kind = .c;
            \\    pub const cube: [2][2][2]Kind = .{ .{ .{ .a, mid }, .{ .b, .b } }, .{ .{ .c, .a }, @splat(mid) } };
            \\};
            \\pub const widths = [_][2]u16{ .{ 3, 4 }, .{ 1, 1 } };
            \\pub const flags = [_][3]bool{ .{ true, false, false }, .{ false, false, true } };
            ,
            2203,
        },
        .{
            \\pub const Kind = enum(i8) { a = -3, b = 2, c = 7 };
            \\const first = [2]Kind{ .b, .a };
            \\pub const pairs = [_][2]Kind{ first, .{ .b, .c }, @splat(.a) };
            \\pub const Group = struct {
            \\    const mid: Kind = .c;
            \\    pub const cube: [2][2][2]Kind = .{ .{ .{ .a, mid }, .{ .b, .b } }, .{ .{ .c, .a }, @splat(mid) } };
            \\};
            \\pub const widths = [_][2]u16{ .{ 3, 4 }, .{ 1, 1 } };
            \\pub const flags = [_][3]bool{ .{ true, false, false }, .{ false, false, true } };
            ,
            2493,
        },
        .{
            \\pub const Kind = enum(i8) { a = -3, b = 2, c = 7 };
            \\const first = [2]Kind{ .b, .a };
            \\pub const pairs = [_][2]Kind{ first, .{ .b, .c }, @splat(.a) };
            \\pub const Group = struct {
            \\    const mid: Kind = .a;
            \\    pub const cube: [2][2][2]Kind = .{ .{ .{ .a, mid }, .{ .b, .b } }, .{ .{ .c, .a }, @splat(mid) } };
            \\};
            \\pub const widths = [_][2]u16{ .{ 5, 4 }, .{ 1, 1 } };
            \\pub const flags = [_][3]bool{ .{ true, false, false }, .{ false, true, false } };
            ,
            -57,
        },
        .{
            \\pub const Kind = enum(i8) { a = -3, b = 2, c = 7 };
            \\const first = [2]Kind{ .b, .a };
            \\pub const pairs = [_][2]Kind{ first, .{ .b, .c }, .{ .a, .b } };
            \\pub const Group = struct {
            \\    const mid: Kind = .a;
            \\    pub const cube: [2][2][2]Kind = .{ .{ .{ .a, mid }, .{ .b, .b } }, .{ .{ .c, .a }, @splat(mid) } };
            \\};
            \\pub const widths = [_][2]u16{ .{ 4, 5 }, .{ 1, 1 } };
            \\pub const flags = [_][3]bool{ .{ true, false, false }, .{ false, true, false } };
            ,
            -101,
        },
    };
    for (revisions) |revision| {
        const source, const expected = revision;
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "ops.zig", .bytes = source },
        }, "start", @as(u32, @bitCast(expected)));
    }
}

test "a loop over an array of rows sees none of its body's writes" {
    const writes = [_][]const u8{ "t[1] = .{ x, x };", "t[1][0] = x;", "t[1] = w;", "t = .{ .{ x, x }, .{ x, x } };" };
    inline for (writes) |write| {
        var s = Session.init(gpa);
        defer s.deinit();
        try tests.checkSource(&s,
            \\fn sum(x: u16, w: [2]u16) u16 {
            \\    var t: [2][2]u16 = .{ .{ 1, 2 }, .{ 2, 3 } };
            \\    var n: u16 = 1;
            \\    for (t) |row| {
            \\        n = n * 4 + row[0];
            \\
        ++ write ++
            \\
            \\    }
            \\    return n + t[1][0] * 5 - (w[0] + x) / 2;
            \\}
            \\export fn start() u16 { return sum(5, .{ 5, 5 }); }
        , "start", 42);
    }
}

test "calls specialized below a condition follow edits to the declared table" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const ops = @import("ops.zig");
        \\fn cost(comptime k: ops.Kind, comptime w: u8) i32 {
        \\    const Pad = [w]u8;
        \\    return @as(i32, @backingInt(k)) * 3 + @as(i32, @sizeOf(Pad));
        \\}
        \\fn flat(from: i32, skip: u8) i32 {
        \\    var n = from;
        \\    inline for (ops.widths) |w| if (w != skip) {
        \\        n = n * 2 + cost(.b, w);
        \\    };
        \\    return n;
        \\}
        \\fn plain(from: i32, skip: u8) i32 {
        \\    var n = from;
        \\    inline for (ops.widths) |w| if (w != skip) {
        \\        n = n * 2 + w;
        \\    };
        \\    return n;
        \\}
        \\fn rows(from: i32, skip: ops.Kind) i32 {
        \\    var n = from;
        \\    inline for (ops.list) |row| {
        \\        inline for (row, 1..) |k, i| {
        \\            if (k != skip) n = n * 2 + cost(k, i);
        \\        }
        \\    }
        \\    return n;
        \\}
        \\fn folded(from: i32, skip: ops.Kind) i32 {
        \\    var n = from;
        \\    for (ops.list) |row| {
        \\        for (row, 1..) |k, i| {
        \\            if (k != skip) n = n * 2 + cost(k, i);
        \\        }
        \\    }
        \\    return n;
        \\}
        \\const total = folded(1, .b) - folded(0, .c);
        \\export fn start() i32 {
        \\    var one: i32 = 1;
        \\    var width: u8 = 3;
        \\    var kind: ops.Kind = .b;
        \\    _ = .{ &one, &width, &kind };
        \\    return flat(one, width) * 1000 + plain(one, width) * 100 + rows(one, kind) * 10 + total;
        \\}
    ;
    const revisions = [_]struct { [:0]const u8, i32 }{
        .{
            \\pub const Kind = enum(i8) { a = -3, b = 0, c = 7 };
            \\pub const widths = [_]u8{ 2, 3, 5 };
            \\pub const list = [_][]const Kind{ &.{ .c, .a }, &.{}, &.{ .b, .b, .c } };
            ,
            15490,
        },
        .{
            \\pub const Kind = enum(i8) { a = -3, b = 0, c = 7 };
            \\pub const widths = [_]u8{ 2, 4, 5 };
            \\pub const list = [_][]const Kind{ &.{ .c, .a }, &.{}, &.{ .b, .b, .c } };
            ,
            33090,
        },
        .{
            \\pub const Kind = enum(i8) { a = -3, b = 4, c = 7 };
            \\pub const widths = [_]u8{ 2, 4, 5 };
            \\pub const list = [_][]const Kind{ &.{ .c, .a }, &.{}, &.{ .b, .b, .c } };
            ,
            117054,
        },
        .{
            \\pub const Kind = enum(i8) { a = -3, b = 4, c = 7 };
            \\pub const widths = [_]u8{ 2, 4, 5 };
            \\pub const list = [_][]const Kind{ &.{ .c, .c }, &.{}, &.{ .b, .a, .c } };
            ,
            119115,
        },
        .{
            \\pub const Kind = enum(i8) { a = -3, b = 4, c = 7 };
            \\pub const widths = [_]u8{ 2, 4, 5 };
            \\pub const list = [_][]const Kind{ &.{ .c, .c, .b }, &.{ .a, .c } };
            ,
            119079,
        },
    };
    for (revisions) |revision| {
        const source, const expected = revision;
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "ops.zig", .bytes = source },
        }, "start", @as(u32, @bitCast(expected)));
    }
}

test "an evaluated call specializes on immutable storage only" {
    const cases = [_]struct { ?anyerror, [:0]const u8 }{
        // Arguments and earlier iterations supply the rows.
        .{
            null,
            \\fn sq(comptime k: u16) u16 { return k * k; }
            \\fn sum(x: u16) u16 {
            \\    var n = x;
            \\    for (1..3) |i| {
            \\        const list = [_]u16{ x, @intCast(i), 4 };
            \\        for (list) |k| { if (k != 4) n += sq(k); }
            \\    }
            \\    return n;
            \\}
            \\const total = sum(3) + 8 * sum(1) - 48;
            \\export fn start() u8 { return total; }
        },
        // An array read through a pointer is not the array's own binding.
        .{
            null,
            \\const Box = struct { rows: [2][2]u16, tail: [2]u16 };
            \\fn sum(x: u16) u16 {
            \\    var box: Box = .{ .rows = .{ .{ 1, 2 }, .{ 3, 4 } }, .tail = .{ 1, 2 } };
            \\    const p = &box;
            \\    const rows: []const [2]u16 = &box.rows;
            \\    box.rows[1][0] = x;
            \\    box.tail[0] = x;
            \\    var n: u16 = 0;
            \\    inline for (0..2) |i| {
            \\        inline for (0..2) |j| n += p.rows[i][j] + rows[i][j];
            \\        n += p.tail[i];
            \\    }
            \\    return n;
            \\}
            \\export fn start() u16 { return sum(8) + 2; }
        },
        // A row keeps the values its source held when the table was built.
        .{
            null,
            \\fn sum(x: u16) u16 {
            \\    var row = [_]u16{ 1, 2 };
            \\    row[0] = x;
            \\    const list = [_][2]u16{ row, .{ 3, 4 } };
            \\    row[1] = 9;
            \\    var n: u16 = 0;
            \\    inline for (list) |r| {
            \\        inline for (r) |k| n = n * 2 + k;
            \\    }
            \\    return n + row[1];
            \\}
            \\export fn start() u16 { return sum(2) - 1; }
        },
        .{
            error.RuntimeArgument,
            \\fn sq(comptime k: u16) u16 { return k * k; }
            \\fn sum(x: u16) u16 {
            \\    const list = [_][2]u16{ .{ 1, x }, .{ 3, 4 } };
            \\    return sq(list[0][1]);
            \\}
            \\export fn start() u16 { return sum(2); }
        },
        .{
            error.RuntimeArgument,
            \\fn sq(comptime k: u16) u16 { return k * k; }
            \\export fn start() u16 {
            \\    var list = [_][2]u16{ .{ 1, 2 }, .{ 3, 4 } };
            \\    list[0][0] = 3;
            \\    return sq(list[0][1]);
            \\}
        },
        // A const view still sees writes to the variable behind it.
        .{
            null,
            \\fn sq(comptime k: u16) u16 { return k * k; }
            \\fn sum() u16 {
            \\    var list = [_]u16{ 1, 2, 3 };
            \\    const view: []const u16 = &list;
            \\    var n: u16 = 0;
            \\    for (0..3) |i| {
            \\        n += sq(view[0]) + sq(view[i]);
            \\        list[0] += 1;
            \\    }
            \\    return n;
            \\}
            \\const total = sum() + 14;
            \\export fn start() u8 { return total; }
        },
        .{
            error.RuntimeArgument,
            \\fn sq(comptime k: u16) u16 { return k * k; }
            \\export fn start() u16 {
            \\    var x: u16 = 3;
            \\    _ = &x;
            \\    const list = [_]u16{ x, 2 };
            \\    var n: u16 = 0;
            \\    inline for (list) |k| { if (k != x) n += sq(k); }
            \\    return n;
            \\}
        },
        .{
            error.RuntimeArgument,
            \\fn sq(comptime k: u16) u16 { return k * k; }
            \\export fn start() u16 {
            \\    var list = [_]u16{ 3, 2 };
            \\    list[0] = 1;
            \\    const copy = list;
            \\    var n: u16 = 0;
            \\    inline for (copy) |k| { if (k != 2) n += sq(k); }
            \\    return n;
            \\}
        },
        .{
            error.RuntimeArgument,
            \\var list = [_]u16{ 3, 2 };
            \\fn sq(comptime k: u16) u16 { return k * k; }
            \\export fn start() u16 {
            \\    var n: u16 = 0;
            \\    inline for (&list) |k| { if (k != 2) n += sq(k); }
            \\    return n;
            \\}
        },
        .{
            error.RuntimeArgument,
            \\const list = [_]u16{ 3, 2 };
            \\fn sq(comptime k: u16) u16 { return k * k; }
            \\export fn start() u16 {
            \\    var i: usize = 1;
            \\    _ = &i;
            \\    return sq(list[i]);
            \\}
        },
    };
    for (cases) |case| {
        const failure, const source = case;
        var s = Session.init(gpa);
        defer s.deinit();
        if (failure) |err| try testing.expectError(err, s.compile(source, "start")) else try tests.checkSource(&s, source, "start", 42);
    }
}

test "loops that specialize calls log each compile log once" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.ComptimeError, s.compile(
        \\fn sq(comptime k: u16) u16 { return k * k; }
        \\fn total() u16 {
        \\    var n: u16 = 0;
        \\    @compileLog("first");
        \\    for ([_]u16{ 1, 2, 3 }) |k| n += sq(k);
        \\    @compileLog("second");
        \\    for ([_]u16{ 1, 2, 3 }) |k| n += sq(k);
        \\    for ([_]u16{ 1, 2, 3 }) |k| n += sq(k);
        \\    @compileLog("third");
        \\    return n;
        \\}
        \\const got = total();
        \\export fn start() u8 { return @intCast(got); }
    , "start"));
    try testing.expectEqualStrings(
        \\@as(*const [5:0]u8, "first")
        \\@as(*const [6:0]u8, "second")
        \\@as(*const [5:0]u8, "third")
        \\
    , s.diagnostic.?.compile_log);
}

test "a trial for expandable loops leaves no partial sums" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\// The pass that looks for loops to expand runs one iteration of each. Its
        \\// partial sums reach these checks and must not reach the result.
        \\fn sq(comptime k: u16) u16 {
        \\    return k * k;
        \\}
        \\const list = [_]u16{ 1, 2, 3 };
        \\fn sum(from: u16) u16 {
        \\    var n = from;
        \\    for ([_]u16{ 1, 2, 3 }) |k| n += sq(k);
        \\    return n;
        \\}
        \\fn total() u16 {
        \\    var table: [3]u16 = undefined;
        \\    for (list, 0..) |k, i| table[i] = sq(k + 1); // 4, 9, 16
        \\    var n: u16 = 0;
        \\    for (table) |x| n += x;
        \\    if (n != 29) unreachable;
        \\    for (list) |k| n += sq(k - 1); // 5
        \\    for (list) |a| {
        \\        for (list) |b| n += sq(a + b); // 29, 50, 77
        \\    }
        \\    if (n != 190) unreachable;
        \\    return n + sum(0) - sum(6);
        \\}
        \\fn unchecked() u16 {
        \\    var n: u16 = 0;
        \\    for (list) |k| n += sq(k); // 14
        \\    for (list) |k| n += sq(k + 1); // 29
        \\    for (list) |k| n += sq(k - 1); // 5
        \\    return n;
        \\}
        \\const got = total();
        \\const again = unchecked();
        \\export fn start() u8 {
        \\    return @intCast(got + again - 190);
        \\}
        },
    }, "start", 42);
}

test "tables of enum slices reject other element types and runtime rows" {
    const prefix =
        \\const E = enum(u4) { a = 1, b = 5, c = 12 };
        \\const F = enum(u4) { a = 1, b = 5, c = 12 };
        \\fn w(comptime t: []const []const E) u8 { return @as(u8, @backingInt(t[1][0])) + 30; }
        \\
    ;
    const cases = [_]struct { ?anyerror, []const u8 }{
        .{ null, "const list = [_][]const E{ &.{.a}, &.{.c} };\nexport fn start() u8 { return w(&list); }" },
        .{ null, "export fn start() u8 { const list = [_][]const E{ &.{.a}, &.{.c} }; return w(&list); }" },
        .{ error.TypeMismatch, "const list = [_][]const F{ &.{.a}, &.{.c} };\nexport fn start() u8 { return w(&list); }" },
        .{ error.MissingMember, "const list = [_][]const E{ &.{.a}, &.{.d} };\nexport fn start() u8 { return w(&list); }" },
        .{ error.TypeMismatch, "const list = [_][]const E{&.{.a}};\nexport fn start() u8 { const t: []const []E = &list; return @intCast(t.len); }" },
        .{ error.RuntimeArgument, "export fn start() u8 { var e: E = .c; _ = &e; const list = [_][]const E{ &.{.a}, &.{e} }; return w(&list); }" },
    };
    for (cases) |case| {
        const failure, const body = case;
        var s = Session.init(gpa);
        defer s.deinit();
        const source = try std.mem.concatWithSentinel(gpa, u8, &.{ prefix, body }, 0);
        defer gpa.free(source);
        if (failure) |err| try testing.expectError(err, s.compile(source, "start")) else try tests.checkSource(&s, source, "start", 42);
    }
}

test "tables of enum slices reach runtime and comptime readers across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const ops = @import("ops.zig");
        \\const local = [_][]const ops.Kind{ &.{.b}, ops.list[2], &.{} };
        \\const Set = struct { bias: i32, rows: []const []const ops.Kind };
        \\fn w(x: []const ops.Kind) i32 {
        \\    var n: i32 = @intCast(x.len);
        \\    for (x) |v| n = n * 3 + @backingInt(v);
        \\    return n;
        \\}
        \\fn at(t: []const []const ops.Kind, i: usize) i32 {
        \\    return w(t[i]);
        \\}
        \\fn sum(s: Set) i32 {
        \\    var n = s.bias;
        \\    for (s.rows, 1..) |row, k| n += w(row) * @as(i32, @intCast(k));
        \\    return n;
        \\}
        \\fn typed(comptime t: []const []const ops.Kind) i32 {
        \\    var n: i32 = 0;
        \\    for (t) |row| n = n * 2 + w(row);
        \\    return n;
        \\}
        \\fn each(comptime t: anytype) i32 {
        \\    var n: i32 = 0;
        \\    inline for (t) |row| n = n * 2 + comptime w(row);
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    var i: usize = 2;
        \\    _ = &i;
        \\    const joined = ops.list ++ local;
        \\    if (at(&ops.list, i) != 88) return 1;
        \\    if (sum(.{ .bias = -7, .rows = &ops.list }) != 293) return 2;
        \\    if (comptime typed(&joined) != 2044) return 3;
        \\    if (each(local) != 188) return 4;
        \\    return 42;
        \\}
        },
        .{ .path = "ops.zig", .bytes =
        \\pub const Kind = enum(i8) { a = -3, b = 0, c = 7 };
        \\pub const list = [_][]const Kind{ &.{ .c, .a }, &.{  }, &.{ .b, .b, .c } };
        },
    }, "start", 42);
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const ops = @import("ops.zig");
        \\const local = [_][]const ops.Kind{ &.{.b}, ops.list[2], &.{} };
        \\const Set = struct { bias: i32, rows: []const []const ops.Kind };
        \\fn w(x: []const ops.Kind) i32 {
        \\    var n: i32 = @intCast(x.len);
        \\    for (x) |v| n = n * 3 + @backingInt(v);
        \\    return n;
        \\}
        \\fn at(t: []const []const ops.Kind, i: usize) i32 {
        \\    return w(t[i]);
        \\}
        \\fn sum(s: Set) i32 {
        \\    var n = s.bias;
        \\    for (s.rows, 1..) |row, k| n += w(row) * @as(i32, @intCast(k));
        \\    return n;
        \\}
        \\fn typed(comptime t: []const []const ops.Kind) i32 {
        \\    var n: i32 = 0;
        \\    for (t) |row| n = n * 2 + w(row);
        \\    return n;
        \\}
        \\fn each(comptime t: anytype) i32 {
        \\    var n: i32 = 0;
        \\    inline for (t) |row| n = n * 2 + comptime w(row);
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    var i: usize = 2;
        \\    _ = &i;
        \\    const joined = ops.list ++ local;
        \\    if (at(&ops.list, i) != 148) return 1;
        \\    if (sum(.{ .bias = -7, .rows = &ops.list }) != 473) return 2;
        \\    if (comptime typed(&joined) != 2664) return 3;
        \\    if (each(local) != 328) return 4;
        \\    return 42;
        \\}
        },
        .{ .path = "ops.zig", .bytes =
        \\pub const Kind = enum(i8) { a = -3, b = 5, c = 7 };
        \\pub const list = [_][]const Kind{ &.{ .c, .a }, &.{  }, &.{ .b, .b, .c } };
        },
    }, "start", 42);
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const ops = @import("ops.zig");
        \\const local = [_][]const ops.Kind{ &.{.b}, ops.list[2], &.{} };
        \\const Set = struct { bias: i32, rows: []const []const ops.Kind };
        \\fn w(x: []const ops.Kind) i32 {
        \\    var n: i32 = @intCast(x.len);
        \\    for (x) |v| n = n * 3 + @backingInt(v);
        \\    return n;
        \\}
        \\fn at(t: []const []const ops.Kind, i: usize) i32 {
        \\    return w(t[i]);
        \\}
        \\fn sum(s: Set) i32 {
        \\    var n = s.bias;
        \\    for (s.rows, 1..) |row, k| n += w(row) * @as(i32, @intCast(k));
        \\    return n;
        \\}
        \\fn typed(comptime t: []const []const ops.Kind) i32 {
        \\    var n: i32 = 0;
        \\    for (t) |row| n = n * 2 + w(row);
        \\    return n;
        \\}
        \\fn each(comptime t: anytype) i32 {
        \\    var n: i32 = 0;
        \\    inline for (t) |row| n = n * 2 + comptime w(row);
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    var i: usize = 2;
        \\    _ = &i;
        \\    const joined = ops.list ++ local;
        \\    if (at(&ops.list, i) != 8) return 1;
        \\    if (sum(.{ .bias = -7, .rows = &ops.list }) != 55) return 2;
        \\    if (comptime typed(&joined) != 656) return 3;
        \\    if (each(local) != 48) return 4;
        \\    return 42;
        \\}
        },
        .{ .path = "ops.zig", .bytes =
        \\pub const Kind = enum(i8) { a = -3, b = 5, c = 7 };
        \\pub const list = [_][]const Kind{ &.{ .c }, &.{ .a, .b }, &.{ .b } };
        },
    }, "start", 42);
}

test "a dead call in a loop resolves no declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const dead = @import("dead.zig");
        \\const live = @import("live.zig");
        \\const enabled = false;
        \\const list = [_]u16{ 4, 1, 3 };
        \\fn total() u16 {
        \\    var n: u16 = 0;
        \\    for (list) |k| {
        \\        if (enabled) n += dead.sq(k);
        \\        n += live.add(k, 2);
        \\    }
        \\    for (list) |k| {
        \\        if (enabled) n += dead.cube(k);
        \\        n += k;
        \\    }
        \\    return n;
        \\}
        \\const got = total();
        \\export fn start() u8 { return @intCast(got + 20); }
        },
        .{ .path = "dead.zig", .bytes =
        \\pub const sq = @compileError("sq is dead");
        \\pub const cube = @compileError("cube is dead");
        },
        .{ .path = "live.zig", .bytes =
        \\pub fn add(comptime k: u16, comptime by: u16) u16 { return k + by; }
        },
    }, "start", 42);
}

test "comptime anytype arrays of flags, records and returned arrays reach a runtime function" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const S = struct { x: u8, y: i16 };
        \\const flags = [_]bool{ true, false, true };
        \\const items = [_]S{ .{ .x = 7, .y = -2 }, .{ .x = 1, .y = 3 } };
        \\fn make() [3]u16 { return .{ 4, 5, 6 }; }
        \\fn flag(x: bool) u32 { return @intFromBool(x); }
        \\fn item(x: S) u32 { return @intCast(x.x + x.y); }
        \\fn int(x: u16) u32 { return x; }
        \\fn fold(comptime table: anytype, comptime weigh: anytype, k: u32) u32 {
        \\    var n: u32 = k;
        \\    for (table) |x| n += weigh(x);
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    var k: u32 = 0;
        \\    _ = &k;
        \\    if (fold(flags, flag, k) != 2 or fold([_]bool{}, flag, k) != 0) return 4;
        \\    if (fold(items, item, k) != 9 or fold([_]S{.{ .x = 1, .y = 1 }}, item, k) != 2) return 5;
        \\    return @intCast(fold(make(), int, k) + fold(make() ++ make(), int, k) - 3);
        \\}
        },
    }, "start", 42);
}

test "comptime anytype arrays of rows, wide integers and strings reach a runtime function" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const rows = [_][2]u16{ .{ 1, 2 }, .{ 3, 4 } };
        \\const wide = [_]u128{ 1180591620717411303424, 5 };
        \\const names = [_][]const u8{ "ab", "", "c" };
        \\fn row(x: [2]u16) u32 { return x[0] * 2 + x[1]; }
        \\fn big(x: u128) u32 { return @intCast(x % 1000); }
        \\fn text(x: []const u8) u32 { return @intCast(x.len); }
        \\fn fold(comptime table: anytype, comptime weigh: anytype, k: u32) u32 {
        \\    var n: u32 = k;
        \\    for (table) |x| n += weigh(x);
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    var k: u32 = 0;
        \\    _ = &k;
        \\    if (fold(rows ++ rows, row, k) != 28) return 1;
        \\    if (fold(wide ++ wide, big, k) != 858) return 2;
        \\    if (fold(names, text, k) != 3 or fold(&names, text, k) != 3) return 3;
        \\    return @intCast(fold(@as([]const [2]u16, &rows), row, k) + 28);
        \\}
        },
    }, "start", 42);
}

test "nested loop captures specialize a call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\// The inner loop's capture is not in the argument; the outer one's is.
        \\fn sq(comptime k: u16) u16 { return k * k; }
        \\const list = [_]u16{ 1, 3 };
        \\fn total() u16 {
        \\    var n: u16 = 0;
        \\    for (list) |k| {
        \\        for ([_]u8{ 0, 1 }) |on| {
        \\            if (on == 1) n += sq(k);
        \\        }
        \\    }
        \\    for (list) |k| {
        \\        for (list) |k2| n += sq(k * 2 + k2); // 9, 25, 49, 81
        \\    }
        \\    return n;
        \\}
        \\const got = total();
        \\export fn start() u8 { return @intCast(got - 132); }
        },
    }, "start", 42);
}

test "escaped loop captures specialize a call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\fn sq(comptime k: u16) u16 { return k * k; }
        \\const list = [_]u16{ 4, 1, 3 };
        \\fn total() u16 {
        \\    var n: u16 = 0;
        \\    for (list) |@"k"| n += sq(k); // 26
        \\    for (list) |@"for"| n += sq(@"for" - 1); // 13
        \\    return n;
        \\}
        \\const got = total();
        \\export fn start() u8 { return @intCast(got + 3); }
        },
    }, "start", 42);
}

test "loop captures behind aliases specialize a call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Row = struct { set: []const u16 = &.{}, by: u16 };
        \\const rows = [_]Row{ .{ .set = &.{ 1, 2 }, .by = 3 }, .{ .set = &.{}, .by = 7 }, .{ .set = &.{5}, .by = 2 } };
        \\fn sum(comptime set: []const u16, comptime by: u16) u16 {
        \\    var n: u16 = 0;
        \\    for (set) |x| n += x * by;
        \\    return n;
        \\}
        \\fn total() u16 {
        \\    var n: u16 = 0;
        \\    for (rows, 0..) |row, i| {
        \\        const same = row;
        \\        const set: []const u16 = same.set;
        \\        var by = same.by;
        \\        if (i == 2) by += 1;
        \\        n += sum(set, by); // 9, 0, 15
        \\    }
        \\    return n;
        \\}
        \\const got = total();
        \\export fn start() u8 { return @intCast(got + 18); }
        },
    }, "start", 42);
}

test "a nested loop specializes only when its live call needs it" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const ops = @import("ops.zig");
        \\const Kind = ops.Kind;
        \\const Row = struct { set: []const Kind, lim: u8 };
        \\const rows = [_]Row{ .{ .set = &.{ .c, .a }, .lim = 1 }, .{ .set = &.{}, .lim = 2 }, .{ .set = &.{ .b, .c, .c }, .lim = 3 } };
        \\fn table() [3]u16 {
        \\    var t: [3]u16 = @splat(0);
        \\    for (rows, 0..) |row, i| {
        \\        if (row.lim == 2) continue;
        \\        for (0..2) |k| {
        \\            if (k == 1) t[i] += ops.weigh(row.set) + ops.scale(i, 100);
        \\        }
        \\    }
        \\    return t;
        \\}
        \\const got = table();
        \\export fn start() u8 {
        \\    if (got[1] != 0) return 1;
        \\    // rows: 5 + 0 and 8 + 200
        \\    return if (got[0] == 5 and got[2] == 208) 42 else 2;
        \\}
        },
        .{ .path = "ops.zig", .bytes =
        \\pub const Kind = enum(u8) { a = 1, b = 0, c = 4 };
        \\pub fn weigh(comptime set: []const Kind) u16 {
        \\    var n: u16 = 0;
        \\    for (set) |k| n += @backingInt(k);
        \\    return n;
        \\}
        \\pub fn scale(comptime i: usize, comptime by: u16) u16 {
        \\    return @as(u16, i) * by;
        \\}
        },
    }, "start", 42);
}

test "comptime anytype parameters fold rows of slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const rows = [_][]const u16{ &.{ 1, 2 }, &.{}, &.{3} };
        \\fn sum(comptime table: anytype) u16 {
        \\    comptime {
        \\        var n: u16 = 0;
        \\        for (table) |row| {
        \\            for (row) |x| n += x;
        \\        }
        \\        return n;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    return @intCast(comptime sum(rows) + 36);
        \\}
        },
    }, "start", 42);
}

test "comptime anytype parameters keep each array type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const E = enum { a, b };
        \\const list = [_]u16{ 1, 2, 3 };
        \\const rows = [_][]const u16{ &.{ 1, 2 }, &.{3} };
        \\const tags = [_]E{ .b, .a };
        \\fn kind(comptime t: anytype) u8 {
        \\    const T = @TypeOf(t);
        \\    if (T == [3]u16) return 1;
        \\    if (T == *const [3]u16) return 2;
        \\    if (T == []const u16) return 3;
        \\    if (T == [2][]const u16) return 4;
        \\    if (T == [2]E) return 5;
        \\    return 100;
        \\}
        \\export fn start() u8 {
        \\    const s: []const u16 = &list;
        \\    return comptime (kind(list) + kind(&list) * 2 + kind(s) * 3 + kind(rows) * 4 + kind(tags) + kind([_]u16{ 7, 8, 9 }) + kind(tags) + 1);
        \\}
        },
    }, "start", 42);
}

test "comptime parameters borrow named integer arrays" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\
        \\fn count(comptime regs: []const u16) usize {
        \\    comptime {
        \\        var n: usize = 0;
        \\        for (regs) |r| {
        \\            if (r == 4 or r == 3) n += 1;
        \\        }
        \\        return n;
        \\    }
        \\}
        \\const list = [_]u16{ 4, 1, 3 };
        \\export fn start() u8 {
        \\    const n = comptime (count(&.{ 4, 3, 1 }) * 10 + count(&list) * 10 + count(&.{}) + count(list[0..1]) + 1);
        \\    return @intCast(n);
        \\}
        },
    }, "start", 42);
}

test "scalar loop captures specialize a call on each iteration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\fn sq(comptime k: u16) u16 { return k * k; }
        \\fn both(comptime a: bool, comptime k: u16) u16 { return if (a) k else 0; }
        \\const list = [_]u16{ 4, 1, 3 };
        \\fn total() u16 {
        \\    var n: u16 = 0;
        \\    for (list) |k| n += sq(k);
        \\    for (list, 0..) |k, i| n += both(i == 1, k + 15);
        \\    return n;
        \\}
        \\const t = total();
        \\export fn start() u8 { return @intCast(t); }
        },
    }, "start", 42);
}

test "loop captures specialize a call on each iteration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const ops = @import("ops.zig");
        \\const Kind = ops.Kind;
        \\const Row = struct { set: []const Kind, lim: u8 };
        \\const rows = [_]Row{ .{ .set = &.{ .c, .a }, .lim = 1 }, .{ .set = &.{}, .lim = 2 }, .{ .set = &.{ .b, .c, .c }, .lim = 3 } };
        \\fn table() [3]u16 {
        \\    var t: [3]u16 = @splat(0);
        \\    for (rows, 0..) |row, i| {
        \\        if (row.lim == 2) continue;
        \\        t[i] += ops.weigh(row.set) + ops.scale(i, 100);
        \\    }
        \\    return t;
        \\}
        \\const got = table();
        \\export fn start() u8 {
        \\    if (got[1] != 0) return 1;
        \\    // rows: 5 + 0 and 8 + 200
        \\    return if (got[0] == 5 and got[2] == 208) 42 else 2;
        \\}
        },
        .{ .path = "ops.zig", .bytes =
        \\pub const Kind = enum(u8) { a = 1, b = 0, c = 4 };
        \\pub fn weigh(comptime set: []const Kind) u16 {
        \\    var n: u16 = 0;
        \\    for (set) |k| n += @backingInt(k);
        \\    return n;
        \\}
        \\pub fn scale(comptime i: usize, comptime by: u16) u16 {
        \\    return @as(u16, i) * by;
        \\}
        },
    }, "start", 42);
}

test "comptime arguments read slices from constant rows" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const R = enum(u4) { rax, rsi, rdi, r8, r9 };
        \\fn count(comptime regs: []const R) usize {
        \\    comptime {
        \\        var n: usize = 0;
        \\        for (regs) |r| {
        \\            if (r == .r8 or r == .rdi) n += 1;
        \\        }
        \\        return n;
        \\    }
        \\}
        \\const Row = struct { a: []const R = &.{}, b: []const R = &.{} };
        \\const rows = [_]Row{ .{ .a = &.{ .r8, .rdi, .rax } }, .{ .b = &.{.rdi} }, .{} };
        \\fn table(comptime field: []const u8) [3]usize {
        \\    var t: [3]usize = undefined;
        \\    for (rows, 0..) |e, i| t[i] = count(@field(e, field));
        \\    return t;
        \\}
        \\const as = table("a");
        \\export fn start() u8 {
        \\    return @intCast(as[0] * 20 + as[1] + as[2] + 2);
        \\}
        },
    }, "start", 42);
}

test "a comptime block branches on slice elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\fn pick(comptime regs: []const u16) u16 {
        \\    comptime {
        \\        var best: u16 = 0;
        \\        var seen: u16 = 0;
        \\        for (regs) |r| {
        \\            if (r > best) {
        \\                best = r;
        \\                seen += 1;
        \\            } else seen += 100;
        \\        }
        \\        return best * 10 + seen;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    if (comptime pick(&.{ 3, 9, 4, 12 }) != 223) return 2;
        \\    return @intCast(comptime pick(&.{4}) + 1);
        \\}
        },
    }, "start", 42);
}

test "a comptime block returns a snapshot, not later writes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\fn slots(comptime n: u16) []const u16 {
        \\    comptime {
        \\        var ids: [3]u16 = .{ n, 1, 7 };
        \\        const out = ids[0..2].*;
        \\        ids[1] = 4;
        \\        ids[0] = 9;
        \\        return &out;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const a = comptime slots(41);
        \\    const b = comptime slots(5);
        \\    if (b[0] != 5) return 1;
        \\    return @intCast(a[0] + a[1]);
        \\}
        },
    }, "start", 42);
}

test "a comptime block returns a slice it computed" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const R = enum(u4) { rax, rsi, rdi, r8, r9 };
        \\const pool = [_]R{ .rdi, .r8, .rsi };
        \\fn slots(comptime regs: []const R) []const u16 {
        \\    comptime {
        \\        var ids: [regs.len]u16 = undefined;
        \\        var n: usize = 0;
        \\        for (regs) |r| {
        \\            for (pool, 0..) |p, i| {
        \\                if (p == r) {
        \\                    ids[n] = i;
        \\                    n += 1;
        \\                }
        \\            }
        \\        }
        \\        const out = ids[0..n].*;
        \\        return &out;
        \\    }
        \\}
        \\
        \\export fn start() u8 {
        \\    const a = comptime slots(&.{ .rsi, .r9, .rdi });
        \\    const b = comptime slots(&.{});
        \\    const c = comptime slots(&.{.r8});
        \\    if (a.len != 2 or b.len != 0 or c.len != 1) return 1;
        \\    return @intCast(a[0] * 20 + a[1] + c[0] + 1);
        \\}
        },
    }, "start", 42);
}

test "comptime parameters take slices of enum tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const R = enum(u4) { rax, rsi, rdi, r8, r9 };
        \\fn count(comptime regs: []const R) usize {
        \\    comptime {
        \\        var n: usize = 0;
        \\        for (regs) |r| {
        \\            if (r == .r8 or r == .rdi) n += 1;
        \\        }
        \\        return n;
        \\    }
        \\}
        \\const list = [_]R{ .r8, .rax, .rdi };
        \\export fn start() u8 {
        \\    const n = comptime (count(&.{ .r8, .rdi, .rax }) * 10 + count(&list) * 10 + count(&.{}) + count(list[0..1]) + 1);
        \\    return @intCast(n);
        \\}
        },
    }, "start", 42);
}

test "optional rows from a module keep their element" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const o = @import("opt.zig");
        \\const E = enum { a, b, c };
        \\const e: E = .a;
        \\export fn start() u8 {
        \\    var n: u8 = @backingInt(@TypeOf(o.wasm_level).v3_0); // 2
        \\    const local: E = .b;
        \\    n += @backingInt(@TypeOf(local).c); // 4
        \\    n += @backingInt(@TypeOf(e).b); // 5
        \\    if (o.wasm_level == @TypeOf(o.wasm_level).v3_0) n += 37;
        \\    return n;
        \\}
        },
        .{ .path = "opt.zig", .bytes =
        \\pub const @"build.WasmLevel" = enum (u2) {
        \\    v1_0 = 0,
        \\    v2_0 = 1,
        \\    v3_0 = 2,
        \\};
        \\pub const wasm_level: @"build.WasmLevel" = .v3_0;
        },
        .{ .path = "ops.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\pub const run = @import("lib.zig").run;
        \\pub const again = lib.run;
        },
        .{ .path = "lib.zig", .bytes =
        \\const k: u8 = 3;
        \\pub fn run(n: u8) u8 { return n + k; }
        },
    }, "start", 42);
}

test "optional slices of fixed arrays cross calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const F = struct { pool: ?[]const [4]u8 = null };
        \\noinline fn pick(pool: ?[]const [4]u8, i: u32) ?u32 {
        \\    const consts = pool orelse return null;
        \\    if (i >= consts.len) return null;
        \\    const mask = consts[i];
        \\    var out: [4]u8 = undefined;
        \\    for (mask, 0..) |m, k| out[k] = if (m < 4) m else 0x80;
        \\    return @as(u32, out[0]) + out[3];
        \\}
        \\noinline fn find(f: *const F, i: u32) ?[]const [4]u8 {
        \\    if (i == 9) return null;
        \\    return f.pool;
        \\}
        \\export fn start() u8 {
        \\    const rows = [_][4]u8{ @splat(3), .{ 1, 2, 3, 20 } };
        \\    const f: F = .{ .pool = &rows };
        \\    if (pick(null, 0) != null) return 1;
        \\    if (pick(f.pool, 2) != null) return 2;
        \\    if (find(&f, 9) != null) return 3;
        \\    const a = pick(f.pool, 1).?; // 129
        \\    const b = pick(find(&f, 0), 0).?; // 6
        \\    const c = pick((F{}).pool, 0);
        \\    if (c != null) return 4;
        \\    return @intCast(a - b - 81);
        \\}
        },
    }, "start", 42);
}

test "a method returns a slice of imported unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const z = @import("z.zig");
        \\const Ctx = struct {
        \\    ids: []const u32 = &.{},
        \\    types: []const z.Fun,
        \\    pub fn params(self: *const Ctx, i: u32) []const z.Val {
        \\        if (i >= self.ids.len) return &.{};
        \\        const t = self.ids[i];
        \\        if (t >= self.types.len) return &.{};
        \\        return self.types[t].params;
        \\    }
        \\};
        \\fn direct(f: *const z.Fun) []const z.Val { return f.results; }
        \\fn weigh(v: z.Val) u32 {
        \\    return switch (v) { .i32 => 1, .i64 => 2, .ref => |r| r.n + @intFromBool(r.nullable) };
        \\}
        \\export fn start() u8 {
        \\    const f = [_]z.Fun{ .{ .params = &.{}, .results = &.{.i64} }, .{ .params = &.{ .i32, .{ .ref = .{ .nullable = true, .n = 30 } } }, .results = &.{} } };
        \\    const c: Ctx = .{ .ids = &.{ 1, 7 }, .types = &f };
        \\    var n: u32 = 0;
        \\    for (c.params(0)) |v| n += weigh(v); // 32
        \\    n += @intCast(c.params(1).len + c.params(5).len + c.params(0).len); // 34
        \\    for (direct(&f[0])) |v| n += weigh(v); // 36
        \\    return @intCast(n + 6);
        \\}
        },
        .{ .path = "z.zig", .bytes =
        \\pub const Ref = struct { nullable: bool, n: u32 };
        \\pub const Val = union(enum) { i32, i64, ref: Ref };
        \\pub const Fun = struct { params: []const Val, results: []const Val };
        },
    }, "start", 42);
}

test "calls reach a function re-exported by a module" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const ops = @import("ops.zig");
        \\const S = struct { const run = @import("lib.zig").run; const again = run; };
        \\fn call(comptime T: type, n: u8) u8 {
        \\    return T.run(n) + T.again(1);
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    inline for (.{ ops, S }) |m| n += m.run(5); // 16
        \\    return n + call(ops, 6) + call(S, 6); // 13 + 13
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\const k: u8 = 3;
        \\pub fn run(n: u8) u8 { return n + k; }
        },
        .{ .path = "ops.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\pub const run = @import("lib.zig").run;
        \\pub const again = lib.run;
        },
    }, "start", 42);
}

test "a type query names another declaration's type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const collector = @import("col.zig");
        \\const WasmLevel = collector.WasmLevel;
        \\const a: ?WasmLevel = .v2_0;
        \\export fn start() u8 {
        \\    return if (a) |l| @as(u8, @backingInt(l)) + 41 else 1;
        \\}
        },
        .{ .path = "col.zig", .bytes =
        \\const build_options = @import("opt.zig");
        \\pub const WasmLevel = @TypeOf(build_options.wasm_level);
        },
        .{ .path = "opt.zig", .bytes =
        \\pub const @"build.WasmLevel" = enum (u2) {
        \\    v1_0 = 0,
        \\    v2_0 = 1,
        \\    v3_0 = 2,
        \\};
        \\pub const wasm_level: @"build.WasmLevel" = .v3_0;
        },
    }, "start", 42);
}

test "a label joins breaks from a loop that can return an error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const T = enum { a, b, c };
        \\fn put(x: u32) !void {
        \\    if (x == 99) return error.Full;
        \\}
        \\fn go(flag: bool, ts: []const T) !u32 {
        \\    const n: u32 = @intCast(ts.len);
        \\    var total: u32 = 0;
        \\    marshal: {
        \\        var i: u32 = 0;
        \\        if (flag) {
        \\            while (i < n) : (i += 1) {
        \\                const t = ts[i];
        \\                if (t == .c) return error.Bad;
        \\                try put(i);
        \\                switch (t) {
        \\                    .a => try put(1),
        \\                    .b => try put(2),
        \\                    .c => unreachable,
        \\                }
        \\                total += 1;
        \\            }
        \\            break :marshal;
        \\        }
        \\        var k: usize = if (n > 2) 2 else 1;
        \\        while (i < n) : (i += 1) {
        \\            if (ts[i] == .c) try put(99);
        \\            total += @intCast(10 * k);
        \\            k += 1;
        \\        }
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 {
        \\    const ts = [_]T{ .a, .b };
        \\    const x = go(true, &ts) catch return 1; // 2
        \\    const y = go(false, &ts) catch return 2; // 10+20 = 30
        \\    if (go(true, &.{.c})) |_| return 3 else |e| if (e != error.Bad) return 4;
        \\    if (go(false, &.{.c})) |_| return 3 else |e| if (e != error.Full) return 4;
        \\    return @intCast(x + y + 10);
        \\}
        },
    }, "start", 42);
}

test "constant enum arrays join with named arrays at comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const abi = @import("abi.zig");
        \\export fn start() u8 {
        \\    const g = abi.slot(1) orelse return 1;
        \\    return if (g == .rcx and abi.slot(2) == null) 42 else 2;
        \\}
        },
        .{ .path = "abi.zig", .bytes =
        \\const reg = @import("reg.zig");
        \\pub const Gpr = reg.Gpr;
        \\pub const stack_pointer: Gpr = .rsp;
        \\pub const frame_pointer: Gpr = .rbp;
        \\pub const save: Gpr = .r15;
        \\pub const reserved = [_]Gpr{save};
        \\pub const stage = [_]Gpr{.rdx};
        \\pub const pool = [_]Gpr{ .rbx } ++ [_]Gpr{.rcx};
        \\comptime {
        \\    const fixed = [_]Gpr{ .rax, .rdx, stack_pointer, frame_pointer } ++ reserved ++ stage;
        \\    for (pool) |a| {
        \\        for (fixed) |f| {
        \\            if (a == f) @compileError("pool holds " ++ @tagName(a) ++ ", which has a fixed role");
        \\        }
        \\    }
        \\}
        \\pub fn slot(id: u8) ?Gpr {
        \\    if (id >= pool.len) return null;
        \\    return pool[id];
        \\}
        },
        .{ .path = "reg.zig", .bytes =
        \\pub const Gpr = enum(u4) { rax = 0, rcx, rdx, rbx, rsp, rbp, r15 = 15 };
        },
    }, "start", 42);
}

test "a comptime table row borrows literal and named enum arrays" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Row = struct { a: []const E = &.{}, b: []const E = &.{} };
        \\const E = enum(u4) { z, y, x, w };
        \\const list = [_]E{ .x, .w };
        \\const rows: [4]Row = blk: {
        \\    var t: [4]Row = @splat(.{});
        \\    t[1] = .{ .a = &.{ .x, .y, .z } };
        \\    for ([_]usize{ 2, 3 }) |i| {
        \\        t[i] = .{ .a = &.{.y}, .b = &list };
        \\    }
        \\    break :blk t;
        \\};
        \\export fn start() u8 {
        \\    var i: usize = 1;
        \\    _ = &i;
        \\    const r = rows[i];
        \\    if (r.a.len != 3 or r.a[2] != .z or r.b.len != 0) return 1;
        \\    if (rows[i + 2].b[1] != .w or rows[i + 1].a[0] != .y) return 2;
        \\    if (rows[i - 1].a.len != 0) return 3;
        \\    return 42;
        \\}
        },
    }, "start", 42);
}

test "comptime tables of records keep slices of plain elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Row = struct { a: []const u16 = &.{}, b: []const u16 = &.{} };
        \\const list = [_]u16{ 7, 9 };
        \\const rows: [4]Row = blk: {
        \\    var t: [4]Row = @splat(.{});
        \\    t[1] = .{ .a = &.{ 3, 4, 5 } };
        \\    for ([_]usize{ 2, 3 }) |i| {
        \\        t[i] = .{ .a = &.{8}, .b = &list };
        \\    }
        \\    break :blk t;
        \\};
        \\export fn start() u8 {
        \\    var i: usize = 1;
        \\    _ = &i;
        \\    const r = rows[i];
        \\    if (r.a.len != 3 or r.a[2] != 5 or r.b.len != 0) return 1;
        \\    if (rows[i + 2].b[1] != 9 or rows[i + 1].a[0] != 8) return 2;
        \\    if (rows[i - 1].a.len != 0) return 3;
        \\    return 42;
        \\}
        },
    }, "start", 42);
}

test "an operation dispatches over a tuple of modules" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const col = @import("col.zig");
        \\const c = @import("ctx.zig");
        \\noinline fn run(ops: []const c.Ins) c.Error!u32 {
        \\    var ctx: c.Ctx = .{ .n = 1 };
        \\    for (ops) |ins| {
        \\        if (try col.dispatch(.arm, ins.op, .{ &ctx, &ins })) continue;
        \\        if (try col.dispatch(.x86, ins.op, .{ &ctx, &ins })) return error.Bad;
        \\        if (try col.dispatchCtx(ins.op, &ctx, &ins)) return error.Bad;
        \\        ctx.n += 1;
        \\    }
        \\    return ctx.n;
        \\}
        \\export fn start() u8 {
        \\    // 1*3+4=7, *5+5=40, mul is v2: 41, nop: 42
        \\    const n = run(&.{ .{ .op = .add, .arg = 4 }, .{ .op = .sub, .arg = 5 }, .{ .op = .mul, .arg = 6 }, .{ .op = .nop, .arg = 0 } }) catch return 1;
        \\    if (run(&.{.{ .op = .add, .arg = 99 }})) |_| return 2 else |e| if (e != error.Bad) return 3;
        \\    return @intCast(n);
        \\}
        },
        .{ .path = "col.zig", .bytes =
        \\const meta = @import("meta.zig");
        \\const reg = @import("reg.zig");
        \\pub const none = reg.none;
        \\pub const some = reg.some;
        \\pub const Axis = enum { arm, x86 };
        \\pub fn enabled(comptime mod: type) bool {
        \\    const l = mod.wasm_level orelse return true;
        \\    return @backingInt(l) <= @backingInt(meta.Level.v1);
        \\}
        \\pub fn dispatch(comptime axis: Axis, op: meta.Op, args: anytype) !bool {
        \\    const ops = comptime switch (axis) {
        \\        .arm => some,
        \\        .x86 => none,
        \\    };
        \\    inline for (ops) |op_mod| {
        \\        if (comptime !enabled(op_mod)) continue;
        \\        if (op == op_mod.op_tag) {
        \\            try @call(.auto, op_mod.emit, args);
        \\            return true;
        \\        }
        \\    }
        \\    return false;
        \\}
        \\pub fn dispatchCtx(op: meta.Op, ctx: anytype, ins: anytype) !bool {
        \\    @setEvalBranchQuota(20_000);
        \\    inline for (some) |op_mod| {
        \\        if (comptime !enabled(op_mod)) continue;
        \\        if (op == op_mod.op_tag) {
        \\            try op_mod.emit(ctx, ins);
        \\            return true;
        \\        }
        \\    }
        \\    return false;
        \\}
        },
        .{ .path = "ctx.zig", .bytes =
        \\const meta = @import("meta.zig");
        \\pub const Error = error{ Bad, OutOfMemory };
        \\pub const Ins = struct { op: meta.Op, arg: u32 };
        \\pub const Ctx = struct { n: u32 };
        },
        .{ .path = "reg.zig", .bytes =
        \\const a = @import("add.zig");
        \\const s = @import("sub.zig");
        \\const m = @import("mul.zig");
        \\pub const none = .{
        \\    // empty
        \\};
        \\pub const some = .{ a, s, m };
        },
        .{ .path = "meta.zig", .bytes =
        \\pub const Op = enum(u16) { add, sub, mul, div, nop };
        \\pub const Level = enum { v1, v2 };
        },
        .{ .path = "add.zig", .bytes =
        \\const m = @import("m_add.zig");
        \\const c = @import("ctx.zig");
        \\pub const op_tag = m.op_tag;
        \\pub const wasm_level = m.wasm_level;
        \\pub fn emit(ctx: *c.Ctx, ins: *const c.Ins) c.Error!void {
        \\    if (ins.arg == 99) return error.Bad;
        \\    ctx.n = ctx.n * 3 + ins.arg;
        \\}
        },
        .{ .path = "sub.zig", .bytes =
        \\const m = @import("m_sub.zig");
        \\const c = @import("ctx.zig");
        \\pub const op_tag = m.op_tag;
        \\pub const wasm_level = m.wasm_level;
        \\pub fn emit(ctx: *c.Ctx, ins: *const c.Ins) c.Error!void {
        \\    if (ins.arg == 99) return error.Bad;
        \\    ctx.n = ctx.n * 5 + ins.arg;
        \\}
        },
        .{ .path = "mul.zig", .bytes =
        \\const m = @import("m_mul.zig");
        \\const c = @import("ctx.zig");
        \\pub const op_tag = m.op_tag;
        \\pub const wasm_level = m.wasm_level;
        \\pub fn emit(ctx: *c.Ctx, ins: *const c.Ins) c.Error!void {
        \\    if (ins.arg == 99) return error.Bad;
        \\    ctx.n = ctx.n * 7 + ins.arg;
        \\}
        },
        .{ .path = "m_add.zig", .bytes =
        \\const meta = @import("meta.zig");
        \\pub const op_tag: meta.Op = .add;
        \\pub const wasm_level: ?meta.Level = .v1;
        },
        .{ .path = "m_sub.zig", .bytes =
        \\const meta = @import("meta.zig");
        \\pub const op_tag: meta.Op = .sub;
        \\pub const wasm_level: ?meta.Level = .v1;
        },
        .{ .path = "m_mul.zig", .bytes =
        \\const meta = @import("meta.zig");
        \\pub const op_tag: meta.Op = .mul;
        \\pub const wasm_level: ?meta.Level = .v2;
        },
    }, "start", 42);
}

test "an aliased tuple of modules follows edits to its registry" {
    const revisions = [_]struct { [:0]const u8, u64 }{
        .{ "const a = @import(\"a.zig\"); const b = @import(\"b.zig\"); pub const ops = .{ a, b };", 235 },
        .{ "const a = @import(\"a.zig\"); const b = @import(\"b.zig\"); pub const ops = .{ b, a };", 253 },
        .{ "const b = @import(\"b.zig\"); pub const ops = .{ b, b, b };", 3555 },
        .{ "pub const ops = .{};", 0 },
        .{ "const a = @import(\"a.zig\"); const b = @import(\"b.zig\"); const real = .{ a, b }; pub const ops = real;", 235 },
    };
    var s = Session.init(gpa);
    defer s.deinit();
    for (revisions) |revision| try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const c = @import("c.zig");
        \\export fn start() u64 {
        \\    var n: u64 = c.ops.len;
        \\    inline for (c.ops) |op| n = op.next(n);
        \\    return n;
        \\}
        },
        .{ .path = "c.zig", .bytes = "const reg = @import(\"reg.zig\"); pub const ops = reg.ops;" },
        .{ .path = "reg.zig", .bytes = revision[0] },
        .{ .path = "a.zig", .bytes = "pub fn next(n: u64) u64 { return n * 10 + 3; }" },
        .{ .path = "b.zig", .bytes = "pub fn next(n: u64) u64 { return n * 10 + 5; }" },
    }, "start", revision[1]);
}

test "an optional enum constant follows edits to its tag and type" {
    const revisions = [_]struct { [:0]const u8, u64 }{
        .{ "pub const Level = enum { a, b, c }; pub const level: ?Level = .b;", 11 },
        .{ "pub const Level = enum { a, b, c }; pub const level: ?Level = .c;", 12 },
        .{ "pub const Level = enum { c, a, b }; pub const level: ?Level = .c;", 10 },
        .{ "pub const Level = enum { c, a, b }; pub const level: ?Level = null;", 99 },
    };
    var s = Session.init(gpa);
    defer s.deinit();
    for (revisions) |revision| try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const m = @import("m.zig");
        \\const alias = m.level;
        \\export fn start() u64 {
        \\    const level = alias orelse return 99;
        \\    return @as(u64, @backingInt(level)) + 10;
        \\}
        },
        .{ .path = "m.zig", .bytes = revision[0] },
    }, "start", revision[1]);
}

test "a pointer field names a factory over an array" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const l = @import("list.zig");
        \\const Args = struct { a: *l.List([4]u32), b: ?*l.List([3]u8) = null, n: u32 };
        \\noinline fn run(args: *const Args) error{Full}!u32 {
        \\    try args.a.append(.{ 1, 2, 3, 4 });
        \\    try args.a.append(.{ 5, 6, 7, 8 });
        \\    if (args.b) |b| try b.append(.{ 9, 10, 11 });
        \\    return args.a.items[1][2] + args.n; // 7
        \\}
        \\export fn start() u8 {
        \\    var wide: [2][4]u32 = undefined;
        \\    var narrow: [1][3]u8 = undefined;
        \\    var a: l.List([4]u32) = .{ .items = wide[0..0], .cap = 2 };
        \\    var b: l.List([3]u8) = .{ .items = narrow[0..0], .cap = 1 };
        \\    const n = run(&.{ .a = &a, .b = &b, .n = 20 }) catch return 1; // 27
        \\    if (run(&.{ .a = &a, .n = 0 })) |_| return 2 else |_| {}
        \\    return @intCast(n + wide[0][3] + narrow[0][2]); // 27 + 4 + 11
        \\}
        },
        .{ .path = "list.zig", .bytes =
        \\pub fn List(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        items: []T,
        \\        cap: usize,
        \\        pub fn addOne(list: *Self) error{Full}!*T {
        \\            if (list.items.len == list.cap) return error.Full;
        \\            list.items.len += 1;
        \\            return &list.items[list.items.len - 1];
        \\        }
        \\        pub fn append(list: *Self, value: T) error{Full}!void {
        \\            const slot = try list.addOne();
        \\            slot.* = value;
        \\        }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "a namespace's array length follows edits to its members" {
    const revisions = [_]struct { [:0]const u8, u64 }{
        .{ "pub const N = struct { pub const tab = [_]E{ .a, .b, .c }; }; pub const E = enum { a, b, c };", 31 },
        .{ "pub const N = struct { pub const tab = [_]E{ .c, .c }; }; pub const E = enum { a, b, c };", 22 },
        .{ "pub const N = struct { pub const tab = [_]E{ .a, .c } ++ [_]E{ .b, .a }; }; pub const E = enum { a, b, c };", 42 },
        .{ "pub const N = struct { pub const tab = [_]E{ .a, .b, .c }; }; pub const E = enum { b, a, c };", 30 },
    };
    var s = Session.init(gpa);
    defer s.deinit();
    for (revisions) |revision| {
        const source, const want = revision;
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes =
            \\const m = @import("m.zig");
            \\export fn start() u64 {
            \\    var i: usize = 1;
            \\    _ = &i;
            \\    return m.N.tab.len * 10 + @backingInt(m.N.tab[i]);
            \\}
            },
            .{ .path = "m.zig", .bytes = source },
        }, "start", want);
    }
}

test "qualified arrays, strings and joins expose their lengths" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const m = @import("more.zig");
        \\const Own = struct {
        \\    const tab = [_]u16{ 5, 6, 7, 8 };
        \\};
        \\export fn start() u8 {
        \\    var n: usize = 0;
        \\    n += m.N.all.len; // 5
        \\    n += m.N.ptr.len; // 8
        \\    n += m.N.recs.len; // 10
        \\    n += m.N.typed.len; // 13
        \\    n += m.N.str.len; // 18
        \\    n += m.N.none.len;
        \\    n += m.N.In.deep.len; // 20
        \\    n += Own.tab.len; // 24
        \\    var i: usize = 1;
        \\    _ = &i;
        \\    return @intCast(n + m.N.recs[i].x + m.N.all[i] + 13);
        \\}
        },
        .{ .path = "more.zig", .bytes =
        \\pub const R = enum { a, b, c };
        \\pub const P = struct { x: u32, y: u8 };
        \\pub const N = struct {
        \\    const base = [_]u8{ 1, 2 };
        \\    pub const all = base ++ [_]u8{ 3, 4, 5 };
        \\    pub const ptr = &[_]u32{ 7, 8, 9 };
        \\    pub const recs = [_]P{ .{ .x = 1, .y = 2 }, .{ .x = 3, .y = 4 } };
        \\    pub const typed: [3]u16 = .{ 1, 2, 3 };
        \\    pub const str = "hello";
        \\    pub const none = [_]u8{};
        \\    pub const In = struct {
        \\        pub const deep = [_]R{ .a, .c };
        \\    };
        \\};
        },
    }, "start", 42);
}

test "a namespace picked by a constant enum exposes its arrays" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const abi = @import("abi.zig");
        \\noinline fn at(i: usize) u32 {
        \\    if (abi.current_cc == .win64 and i >= abi.current.args.len) return 77;
        \\    return if (i >= abi.current.args.len) 9 else @backingInt(abi.current.args[i]);
        \\}
        \\export fn start() u8 {
        \\    // 3 2 1 9
        \\    var n: u32 = at(0) * 10 + at(1) + at(2) + at(3); // 42
        \\    n += abi.current.shadow;
        \\    n += @backingInt(abi.current.ret) + 1 - @backingInt(abi.first());
        \\    return @intCast(n);
        \\}
        },
        .{ .path = "abi.zig", .bytes =
        \\const builtin = @import("builtin");
        \\pub const R = enum(u4) { a, b, c, d };
        \\pub const Cc = enum { sysv, win64 };
        \\pub const sysv = struct {
        \\    pub const args = [_]R{ .d, .c, .b };
        \\    pub const ret: R = .c;
        \\    pub const shadow: u32 = 0;
        \\};
        \\pub const win64 = struct {
        \\    pub const args = [_]R{ .a, .b };
        \\    pub const ret: R = .a;
        \\    pub const shadow: u32 = 32;
        \\};
        \\pub const current_cc: Cc = switch (builtin.target.os.tag) {
        \\    .windows => .win64,
        \\    else => .sysv,
        \\};
        \\pub const current = switch (current_cc) {
        \\    .sysv => sysv,
        \\    .win64 => win64,
        \\};
        \\pub fn first() R {
        \\    return current.args[0];
        \\}
        },
    }, "start", 42);
}

test "a callback constant can be called, unwrapped and passed" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const z = @import("z.zig");
        \\const r = @import("r.zig");
        \\const abi = @import("abi.zig");
        \\const some: ?r.Fn = &abi.fence;
        \\const none: ?r.Fn = null;
        \\const plain: r.Fn = &own;
        \\fn own(op: z.Op) r.Res {
        \\    return .{ .scratch = if (op == .add) &.{ 1, 2 } else &.{} };
        \\}
        \\noinline fn call(f: r.Fn, op: z.Op) usize {
        \\    return f(op).scratch.len;
        \\}
        \\export fn start() u8 {
        \\    var n: usize = 0;
        \\    if (some) |f| n += f(.add).scratch.len; // 3
        \\    if (none) |f| n += f(.add).scratch.len;
        \\    const g = none orelse plain;
        \\    n += g(.add).scratch.len; // 5
        \\    n += plain(.add).scratch.len; // 7
        \\    n += call(plain, .add) + call(some.?, .add); // 12
        \\    return @intCast(n + 30);
        \\}
        },
        .{ .path = "z.zig", .bytes =
        \\pub const Op = enum(u16) { add, sub, call };
        },
        .{ .path = "r.zig", .bytes =
        \\const z = @import("z.zig");
        \\pub const Res = struct { scratch: []const u16 = &.{}, operand: []const u16 = &.{} };
        \\pub const Fn = *const fn (op: z.Op) Res;
        },
        .{ .path = "abi.zig", .bytes =
        \\const z = @import("z.zig");
        \\const r = @import("r.zig");
        \\const s1 = [_]u16{ 1, 2, 3 };
        \\pub fn fence(op: z.Op) r.Res {
        \\    return switch (op) {
        \\        .add => .{ .scratch = &s1 },
        \\        .sub => .{ .scratch = s1[0..1], .operand = s1[1..] },
        \\        else => .{},
        \\    };
        \\}
        },
    }, "start", 42);
}

test "an optional callback constant selects its function by target" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const z = @import("z.zig");
        \\const r = @import("r.zig");
        \\const builtin = @import("builtin");
        \\const fence: ?r.Fn = switch (builtin.target.cpu.arch) {
        \\    .aarch64 => &@import("none.zig").fence,
        \\    .x86_64 => &@import("abi.zig").fence,
        \\    else => null,
        \\};
        \\const none: ?r.Fn = null;
        \\noinline fn run(op: z.Op, f: ?r.Fn) usize {
        \\    const g = f orelse return 7;
        \\    const x = g(op);
        \\    return x.scratch.len * 10 + x.operand.len;
        \\}
        \\export fn start() u8 {
        \\    return @intCast(run(.sub, fence) + run(.add, none) + run(.call, fence) + run(.sub, fence) + 11);
        \\}
        },
        .{ .path = "z.zig", .bytes =
        \\pub const Op = enum(u16) { add, sub, call };
        },
        .{ .path = "r.zig", .bytes =
        \\const z = @import("z.zig");
        \\pub const Res = struct { scratch: []const u16 = &.{}, operand: []const u16 = &.{} };
        \\pub const Fn = *const fn (op: z.Op) Res;
        },
        .{ .path = "abi.zig", .bytes =
        \\const z = @import("z.zig");
        \\const r = @import("r.zig");
        \\const s1 = [_]u16{ 1, 2, 3 };
        \\pub fn fence(op: z.Op) r.Res {
        \\    return switch (op) {
        \\        .add => .{ .scratch = &s1 },
        \\        .sub => .{ .scratch = s1[0..1], .operand = s1[1..] },
        \\        else => .{},
        \\    };
        \\}
        },
        .{ .path = "none.zig", .bytes =
        \\const z = @import("z.zig");
        \\const r = @import("r.zig");
        \\const s1 = [_]u16{ 9, 9 };
        \\pub fn fence(op: z.Op) r.Res {
        \\    return switch (op) {
        \\        .add => .{ .scratch = &s1 },
        \\        .sub => .{ .scratch = s1[0..1], .operand = s1[1..] },
        \\        else => .{},
        \\    };
        \\}
        },
    }, "start", 42);
}

test "an optional callback parameter follows a file's prototype alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const z = @import("z.zig");
        \\const r = @import("r.zig");
        \\const abi = @import("abi.zig");
        \\const Fn = r.Fn;
        \\noinline fn run(op: z.Op, f: ?Fn) usize {
        \\    const g = f orelse return 7;
        \\    const x = g(op);
        \\    return x.scratch.len * 10 + x.operand.len;
        \\}
        \\export fn start() u8 {
        \\    return @intCast(run(.sub, &abi.fence) + run(.add, null) + run(.call, &abi.fence) + run(.sub, &abi.fence) + 11);
        \\}
        },
        .{ .path = "z.zig", .bytes =
        \\pub const Op = enum(u16) { add, sub, call };
        },
        .{ .path = "r.zig", .bytes =
        \\const z = @import("z.zig");
        \\pub const Res = struct { scratch: []const u16 = &.{}, operand: []const u16 = &.{} };
        \\pub const Fn = *const fn (op: z.Op) Res;
        },
        .{ .path = "abi.zig", .bytes =
        \\const z = @import("z.zig");
        \\const r = @import("r.zig");
        \\const s1 = [_]u16{ 1, 2, 3 };
        \\pub fn fence(op: z.Op) r.Res {
        \\    return switch (op) {
        \\        .add => .{ .scratch = &s1 },
        \\        .sub => .{ .scratch = s1[0..1], .operand = s1[1..] },
        \\        else => .{},
        \\    };
        \\}
        },
    }, "start", 42);
}

test "imported enum arrays follow edits to their members" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const abi = @import("abi.zig");
        \\noinline fn at(i: usize) u32 { return @backingInt(abi.pool[i]); }
        \\export fn start() u32 { return at(2) * 10 + @as(u32, @intCast(abi.pool.len)); }
    ;
    const revisions = [_]struct { [:0]const u8, u64 }{
        .{ "pub const R = enum(u4) { a, b, c }; const x = [_]R{ .a, .b }; pub const pool = x ++ [_]R{.c};", 23 },
        .{ "pub const R = enum(u4) { a, c, b }; const x = [_]R{ .a, .b }; pub const pool = x ++ [_]R{.c};", 13 },
        .{ "pub const R = enum(u4) { a, c, b }; const x = [_]R{ .a, .b }; pub const pool = x ++ [_]R{ .b, .c };", 24 },
        .{ "pub const R = enum(u4) { a, c, b }; const x = [_]R{ .a, .b, .a }; pub const pool = x ++ [_]R{.c};", 4 },
    };
    for (revisions) |revision| try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "abi.zig", .bytes = revision[0] },
    }, "start", revision[1]);
}

test "joined arrays of an enum's members keep their declared type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const X = enum(u4) { a, b, c, const first: X = .b; };
        \\const pick: X = .c;
        \\const xs = [_]X{ .b, X.c, pick, .first };
        \\const ys = xs ++ [_]X{ .a, .c };
        \\const zs: [3]X = .{ .c, .a, .b };
        \\const all = zs ++ ys ++ zs;
        \\noinline fn at(i: usize) ?X {
        \\    return if (i < all.len) all[i] else null;
        \\}
        \\fn find(want: X) usize {
        \\    for (all, 0..) |x, i| if (x == want) return i;
        \\    return 99;
        \\}
        \\fn slice(s: []const X) usize {
        \\    var n: usize = 0;
        \\    for (s) |x| n += @backingInt(x);
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    // all = c a b | b c c b a c | c a b
        \\    var n: usize = all.len; // 12
        \\    n += @backingInt(at(4).?); // 2 -> 14
        \\    n += @intFromBool(at(12) == null); // 15
        \\    n += find(.a) + find(.b); // 1 + 2 -> 18
        \\    n += slice(&all) + slice(xs[1..3]); // 2+0+1+1+2+2+1+0+2+2+0+1=14, 4 -> 36
        \\    n += slice(zs[0..]); // 39
        \\    n += ys.len / 2; // 42
        \\    return @intCast(n);
        \\}
        },
    }, "start", 42);
}

test "a switch arm reads a field from a tried call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const E = error{Bad};
        \\const Sig = struct { params: []const u8, results: []const u8 };
        \\const K = enum { a, b, c };
        \\const sigs = [_]Sig{ .{ .params = "abcdefghij", .results = "" }, .{ .params = "xyz", .results = "q" } };
        \\fn sigOf(i: u32) E!Sig {
        \\    if (i >= sigs.len) return E.Bad;
        \\    return sigs[i];
        \\}
        \\noinline fn count(k: K, i: u32) E!usize {
        \\    const params: []const u8 = switch (k) {
        \\        .a, .b => (try sigOf(i)).params,
        \\        .c => &.{},
        \\    };
        \\    return params.len;
        \\}
        \\noinline fn next(k: K, i: u32) E!usize {
        \\    const n: usize = switch (k) {
        \\        .a => (try sigOf(i)).params.len + 1,
        \\        else => 0,
        \\    };
        \\    return n;
        \\}
        \\noinline fn rest(k: K, i: u32) E![]const u8 {
        \\    return switch (k) {
        \\        .a => (try sigOf(i)).params[2..],
        \\        else => "",
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var n: usize = count(.a, 0) catch return 1; // 10
        \\    n += count(.b, 1) catch return 2; // 13
        \\    n += count(.c, 9) catch return 3;
        \\    n += count(.a, 9) catch 17; // 30
        \\    n += next(.a, 1) catch return 4; // 34
        \\    n += (rest(.a, 0) catch return 5).len; // 42
        \\    if (next(.a, 2)) |_| return 6 else |_| {}
        \\    return @intCast(n);
        \\}
        },
    }, "start", 42);
}

test "a captured catch returns through errdefer from a stored record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const E = error{ A, B };
        \\const R = struct { bytes: []const u8, n: u32 };
        \\var log: u32 = 0;
        \\var undo: u32 = 0;
        \\noinline fn note(n: usize) void {
        \\    log += @intCast(n);
        \\}
        \\noinline fn one(i: u32) E!R {
        \\    if (i == 7) return E.B;
        \\    return .{ .bytes = "abc", .n = i };
        \\}
        \\noinline fn all(out: []R, base: u32) E!void {
        \\    errdefer undo += 10;
        \\    for (out, 0..) |*slot, i| {
        \\        _ = slot;
        \\        out[i] = one(base + @as(u32, @intCast(i))) catch |err| {
        \\            note(i);
        \\            return err;
        \\        };
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var rs: [3]R = undefined;
        \\    all(&rs, 1) catch return 1;
        \\    var n: u32 = rs[0].n + rs[1].n + rs[2].n + @as(u32, @intCast(rs[2].bytes.len)); // 9
        \\    if (all(&rs, 5)) |_| return 2 else |e| if (e == E.B) {
        \\        n += 20;
        \\    }
        \\    return @intCast(n + undo + log + 1); // 9+20+10+2+1
        \\}
        },
    }, "start", 42);
}

test "a label joins a null break with an optional record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const S = struct { id: u32, body: []const u8 };
        \\const M = struct {
        \\    items: []const S,
        \\    fn find(m: *const M, id: u32) ?S {
        \\        for (m.items) |s| if (s.id == id) return s;
        \\        return null;
        \\    }
        \\};
        \\fn pick(m: *const M, id: u32) u32 {
        \\    const opt = blk: {
        \\        const opt = m.find(id);
        \\        if (opt) |s| {
        \\            if (s.body.len == 1 and s.body[0] == 0) break :blk null;
        \\        }
        \\        break :blk opt;
        \\    };
        \\    if (opt == null) return 1;
        \\    return opt.?.id + @as(u32, @intCast(opt.?.body.len));
        \\}
        \\export fn start() u8 {
        \\    const items = [_]S{ .{ .id = 3, .body = "\x00" }, .{ .id = 7, .body = "abc" }, .{ .id = 25, .body = "abcde" } };
        \\    const m: M = .{ .items = &items };
        \\    return @intCast(pick(&m, 3) + pick(&m, 4) + pick(&m, 7) + pick(&m, 25));
        \\}
        },
    }, "start", 42);
}

test "a nested null break takes its type from the label's other breaks" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\// null under a nested guard joins each optional shape
        \\fn word(id: u32, s: ?u16) ?u16 {
        \\    const opt = blk: {
        \\        if (s) |n| {
        \\            if (n == id) break :blk null;
        \\        }
        \\        break :blk s;
        \\    };
        \\    return opt;
        \\}
        \\fn slice(id: u32, s: []const u8) usize {
        \\    const opt = blk: {
        \\        if (id > 2) {
        \\            if (s.len == id) break :blk null;
        \\        }
        \\        break :blk s;
        \\    };
        \\    return if (opt) |v| v.len else 1;
        \\}
        \\const R = struct { a: u32, b: []const u8 };
        \\fn rec(id: u32, r: R) u32 {
        \\    const opt = blk: {
        \\        if (id > 2) {
        \\            if (r.a == id) break :blk null;
        \\        }
        \\        break :blk r;
        \\    };
        \\    return if (opt) |v| v.a + @as(u32, @intCast(v.b.len)) else 1;
        \\}
        \\const K = enum(u8) { a = 7, b };
        \\fn en(id: u32, k: ?K) u32 {
        \\    const opt = blk: {
        \\        if (id > 2) {
        \\            if (k == .b) break :blk null;
        \\        }
        \\        break :blk k;
        \\    };
        \\    return if (opt) |v| @backingInt(v) else 1;
        \\}
        \\export fn start() u8 {
        \\    var n: u32 = word(4, 4) orelse 1; // 1
        \\    n += word(4, 5) orelse 100; // 6
        \\    n += word(4, null) orelse 1; // 7
        \\    n += @intCast(slice(3, "abc")); // 8
        \\    n += @intCast(slice(2, "ab")); // 10
        \\    n += @intCast(slice(3, "ab")); // 12
        \\    n += rec(5, .{ .a = 5, .b = "x" }); // 13
        \\    n += rec(5, .{ .a = 9, .b = "xyz" }); // 25
        \\    n += en(5, .b) + en(5, .a) + en(1, .b) + en(5, null); // 1+7+8+1 = 42
        \\    return @intCast(n);
        \\}
        },
    }, "start", 42);
}

test "a label joins null with a union on either side" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const U = union(enum) { a: u32, b: u8, c };
        \\fn early(id: u32, u: U) u32 {
        \\    const opt = blk: {
        \\        if (id > 2) {
        \\            if (id == 4) break :blk null;
        \\        }
        \\        break :blk u;
        \\    };
        \\    if (opt) |v| return num(v);
        \\    return 5;
        \\}
        \\fn late(id: u32, u: U) u32 {
        \\    const opt = blk: {
        \\        if (id > 2) {
        \\            if (id == 4) break :blk u;
        \\        }
        \\        break :blk null;
        \\    };
        \\    if (opt) |v| return num(v);
        \\    return 5;
        \\}
        \\fn num(u: U) u32 {
        \\    return switch (u) {
        \\        .a => |n| n,
        \\        .b => |n| n,
        \\        .c => 9,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (early(4, .{ .b = 11 }) != 5 or late(4, .{ .b = 11 }) != 11) return 1;
        \\    return @intCast(early(3, .{ .b = 11 }) + early(1, .{ .a = 17 }) + late(3, .{ .b = 11 }) + late(4, .c));
        \\}
        },
    }, "start", 42);
}

test "an expanded call's arm breaks to its label and then returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const t = @import("t.zig");
        \\const E = error{Bad};
        \\fn pick(imps: ?t.L, defs: []const t.Val, i: u32, n: u32) E!u32 {
        \\    const r: u32 = blk: {
        \\        if (i < n) {
        \\            const l = imps orelse return E.Bad;
        \\            const imp = l.items[1];
        \\            if (imp.id == i) break :blk num(imp.payload.table.elem);
        \\            return E.Bad;
        \\        } else {
        \\            const di = i - n;
        \\            break :blk num(defs[di]);
        \\        }
        \\    };
        \\    return r;
        \\}
        \\fn num(v: t.Val) u32 {
        \\    return switch (v) {
        \\        .i32 => 1,
        \\        .ref => |r| r.n + @intFromBool(r.nullable),
        \\        else => 90,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const imps = [_]t.Imp{ .{ .id = 5, .payload = .none }, .{ .id = 1, .payload = .{ .table = .{ .elem = .{ .ref = .{ .nullable = true, .n = 20 } }, .min = 1 } } } };
        \\    const defs = [_]t.Val{ .i32, .{ .ref = .{ .nullable = false, .n = 18 } } };
        \\    const l: t.L = .{ .items = &imps };
        \\    const a = pick(l, &defs, 1, 2) catch return 1;
        \\    const b = pick(l, &defs, 3, 2) catch return 2;
        \\    const c = pick(null, &defs, 2, 2) catch return 3;
        \\    if (pick(l, &defs, 0, 2)) |_| return 4 else |_| {}
        \\    return @intCast(a + b + c + 2);
        \\}
        },
        .{ .path = "t.zig", .bytes =
        \\pub const Ref = struct { nullable: bool, n: u32 };
        \\pub const Val = union(enum) { i32, i64, ref: Ref };
        \\pub const Table = struct { elem: Val, min: u32 };
        \\pub const Imp = struct { id: u32, payload: union(enum) { none, table: Table } };
        \\pub const L = struct { items: []const Imp };
        },
    }, "start", 42);
}

test "a label joins union breaks with returns from the same arm" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const t = @import("t.zig");
        \\const E = error{Bad};
        \\fn pick(imps: ?t.L, defs: []const t.Val, i: u32, n: u32) E!t.Val {
        \\    const r: t.Val = blk: {
        \\        if (i < n) {
        \\            const l = imps orelse return E.Bad;
        \\            for (l.items) |imp| {
        \\                if (imp.id == i) break :blk imp.payload.table.elem;
        \\            }
        \\            return E.Bad;
        \\        } else {
        \\            const di = i - n;
        \\            break :blk defs[di];
        \\        }
        \\    };
        \\    return r;
        \\}
        \\fn num(v: t.Val) u32 {
        \\    return switch (v) {
        \\        .i32 => 1,
        \\        .ref => |r| r.n + @intFromBool(r.nullable),
        \\        else => 90,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const imps = [_]t.Imp{ .{ .id = 5, .payload = .none }, .{ .id = 1, .payload = .{ .table = .{ .elem = .{ .ref = .{ .nullable = true, .n = 20 } }, .min = 1 } } } };
        \\    const defs = [_]t.Val{ .i32, .{ .ref = .{ .nullable = false, .n = 18 } } };
        \\    const l: t.L = .{ .items = &imps };
        \\    const a = pick(l, &defs, 1, 2) catch return 1;
        \\    const b = pick(l, &defs, 3, 2) catch return 2;
        \\    const c = pick(null, &defs, 2, 2) catch return 3;
        \\    if (pick(l, &defs, 0, 2)) |_| return 4 else |_| {}
        \\    return @intCast(num(a) + num(b) + num(c) + 2);
        \\}
        },
        .{ .path = "t.zig", .bytes =
        \\pub const Ref = struct { nullable: bool, n: u32 };
        \\pub const Val = union(enum) { i32, i64, ref: Ref };
        \\pub const Table = struct { elem: Val, min: u32 };
        \\pub const Imp = struct { id: u32, payload: union(enum) { none, table: Table } };
        \\pub const L = struct { items: []const Imp };
        },
    }, "start", 42);
}

test "labels keep values from loops that otherwise return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const E = error{ Missing, Bad };
        \\fn arm(xs: []const u32, t: u32, n: u32) E!u32 {
        \\    const r: u32 = blk: {
        \\        if (t < n) {
        \\            for (xs) |x| if (x > t) break :blk x;
        \\            return E.Bad;
        \\        } else {
        \\            break :blk xs[t - n];
        \\        }
        \\    };
        \\    return r + 1;
        \\}
        \\fn tail(xs: []const u32, t: u32) E!u32 {
        \\    const r: u32 = blk: {
        \\        if (t > 90) break :blk t;
        \\        for (xs) |x| {
        \\            if (x == t) break :blk x * 2;
        \\        }
        \\        return E.Missing;
        \\    };
        \\    return r + 1;
        \\}
        \\export fn start() u8 {
        \\    const xs = [_]u32{ 5, 11 };
        \\    const a = arm(&xs, 6, 9) catch return 1;
        \\    const b = arm(&xs, 9, 9) catch return 2;
        \\    if (arm(&xs, 12, 20)) |_| return 3 else |e| if (e != E.Bad) return 4;
        \\    const c = tail(&xs, 11) catch return 5;
        \\    if (tail(&xs, 4)) |_| return 6 else |e| if (e != E.Missing) return 7;
        \\    return @intCast(a + b + c + 1);
        \\}
        },
    }, "start", 42);
}

test "optional loops leave labels with values" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\fn pick(n: ?[]const u8, m: u8, hits: *u8) u8 {
        \\    const r = blk: {
        \\        if (n) |s| {
        \\            for (s) |c| {
        \\                if (c == 7) break :blk c * 2;
        \\                hits.* += 1;
        \\            }
        \\            hits.* += 5;
        \\        }
        \\        break :blk m;
        \\    };
        \\    return r + 1;
        \\}
        \\export fn start() u8 {
        \\    var h: u8 = 0;
        \\    const a = pick(&.{ 1, 7, 7 }, 3, &h);
        \\    const b = pick(&.{4}, 9, &h);
        \\    const c = pick(null, 1, &h);
        \\    if (h != 7) return h;
        \\    return a + b + c + 15;
        \\}
        },
    }, "start", 42);
}

test "union stores switch on unwrapped optional tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const t = @import("t.zig");
        \\fn kind(v: t.Val) ?t.Kind {
        \\    return switch (v) { .i32 => .i32, .i64 => .i64, else => null };
        \\}
        \\fn put(res: *t.Res, v: t.Val, r: []const u64, i: usize) t.Error!void {
        \\    const n = r[i]; res.* = switch (kind(v) orelse return t.Error.Bad) { .i32 => .{ .i32 = @truncate(n) }, .i64 => .{ .i64 = n }, .f32 => .{ .f32 = @truncate(n) } };
        \\}
        \\export fn start() u8 {
        \\    var o: [2]t.Res = undefined;
        \\    const r = [_]u64{ (1 << 32) + 11, 31 };
        \\    put(&o[0], .i32, &r, 0) catch return 1;
        \\    put(&o[1], .i64, &r, 1) catch return 2;
        \\    return @intCast(o[0].i32 + o[1].i64);
        \\}
        },
        .{ .path = "t.zig", .bytes =
        \\pub const Kind = enum { i32, i64, f32 };
        \\pub const Res = union(enum) { i32: u32, i64: u64, f32: u32 };
        \\pub const Val = union(enum) { i32, i64, f32, v128, ref: u32 };
        \\pub const Error = error{Bad};
        },
    }, "start", 42);
}

test "generic methods return imported function pointer types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const m = @import("m.zig");
        \\const Fn = m.Fn;
        \\const l = @import("l.zig");
        \\fn add(rt: *m.Rt, results: [*]u64, args: [*]const u64) callconv(.c) u32 {
        \\    results[0] = args[0] + args[1] + rt.k;
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    const mod: l.Module = .{ .base = @ptrFromInt(@intFromPtr(&add)), .offs = &.{0} };
        \\    const f = mod.entry(0, Fn);
        \\    var rt: m.Rt = .{ .k = 2 };
        \\    var args = [_]u64{ 17, 23 };
        \\    var res = [_]u64{0};
        \\    m.call(&rt, f, &args, &res) catch return 1;
        \\    return @intCast(res[0]);
        \\}
        },
        .{ .path = "m.zig", .bytes =
        \\pub const Rt = extern struct { k: u32, trap: u32 = 0 };
        \\pub const Err = u32;
        \\pub const Fn = *const fn (
        \\    rt: *Rt,
        \\    results: [*]u64,
        \\    args: [*]const u64,
        \\) callconv(.c) Err;
        \\pub const Small = *const fn (u32) callconv(.c) u32;
        \\pub fn call(rt: *Rt, f: Fn, args: [*]const u64, results: [*]u64) error{Trap}!void {
        \\    const code = @call(.never_inline, tramp, .{ f, rt, results, args });
        \\    if (code != 0 or rt.trap != 0) return error.Trap;
        \\}
        \\fn tramp(f: Fn, rt: *Rt, results: [*]u64, args: [*]const u64) Err {
        \\    return f(rt, results, args);
        \\}
        },
        .{ .path = "l.zig", .bytes =
        \\pub const Module = struct {
        \\    base: [*]const u8,
        \\    offs: ?[]const u32,
        \\    pub fn entry(self: Module, idx: u32, comptime F: type) F {
        \\        const offs = self.offs orelse @panic("none");
        \\        if (idx >= offs.len) @panic("range");
        \\        return @ptrCast(@alignCast(self.base + offs[idx]));
        \\    }
        \\};
        },
    }, "start", 42);
}

test "record copies retain undefined external record pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const abi = @import("abi.zig");
        \\const Owned = struct {
        \\    rt: abi.Rt,
        \\    xs: []usize,
        \\    fn deinit(self: *Owned) void {
        \\        self.xs.len = 0;
        \\    }
        \\};
        \\var bytes = [_]u8{ 3, 4 };
        \\var words = [_]usize{ 5, 6 };
        \\fn setup(n: u32) error{Bad}!Owned {
        \\    if (n == 0) return error.Bad;
        \\    return .{ .rt = .{ .base = &bytes, .k = n }, .xs = &words };
        \\}
        \\fn run(n: u32) error{Bad}!u32 {
        \\    var o = try setup(n);
        \\    defer o.deinit();
        \\    o.rt.k += 1;
        \\
        \\    return o.rt.k + o.rt.base[1] + @as(u32, @intCast(o.xs[1]));
        \\}
        \\export fn start() u8 {
        \\    return @intCast(run(31) catch 1);
        \\}
        },
        .{ .path = "abi.zig", .bytes =
        \\pub const Entry = extern struct { pc: u32, h: u32 };
        \\pub const Seg = extern struct { p: [*]const u8, n: u32 };
        \\
        \\pub const Rt = extern struct {
        \\    base: [*]u8,
        \\    s: [*]const Seg = undefined,
        \\    k: u32 = 0,
        \\};
        },
    }, "start", 42);
}

test "external views stride over nested borrowed records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Buf = struct { p: []const u8, opt: ?*const u32 = null, n: u32 };
        \\const Lst = struct { items: [][]const u8, cap: usize };
        \\const T = struct { a: Buf, b: Lst, k: u32 };
        \\var store: [512]u8 align(16) = undefined;
        \\fn mk(comptime E: type, n: usize) []E {
        \\    const p: [*]align(@alignOf(E)) E = @ptrCast(@alignCast(raw()));
        \\    return p[0..n];
        \\}
        \\fn raw() [*]u8 {
        \\    return &store;
        \\}
        \\export fn start() u8 {
        \\    var names = [_][]const u8{ "ab", "cde" };
        \\    const v: u32 = 9;
        \\    const s = mk(T, 2);
        \\    for (s, 0..) |*x, i| x.* = .{ .a = .{ .p = "xyz", .opt = &v, .n = @intCast(i) }, .b = .{ .items = names[i..], .cap = 4 }, .k = 7 };
        \\    const r = s[1];
        \\    return @intCast(r.a.p.len + r.a.opt.?.* + r.a.n + r.b.items[0].len + r.b.items.len + s[0].b.items.len + s[0].k + r.k + r.b.cap + 5);
        \\}
        },
    }, "start", 42);
}

test "external allocations hold mutable record slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Fix = struct { at: u32, len: u16 };
        \\var store: [64]u8 align(8) = undefined;
        \\fn mk(comptime T: type, n: usize) []T {
        \\    const p: [*]align(@alignOf(T)) T = @ptrCast(@alignCast(raw()));
        \\    return p[0..n];
        \\}
        \\fn raw() [*]u8 {
        \\    return &store;
        \\}
        \\fn size(memory: anytype) usize {
        \\    const Child = @typeInfo(@TypeOf(memory)).pointer.child;
        \\    const bytes: []u8 = @ptrCast(memory);
        \\    return bytes.len / memory.len + @sizeOf(Child);
        \\}
        \\export fn start() u8 {
        \\    var st = [_]Fix{ .{ .at = 1, .len = 2 }, .{ .at = 2, .len = 3 } };
        \\    const fx = mk([]Fix, 2);
        \\    fx[0] = st[0..1];
        \\    fx[1] = st[0..];
        \\    fx[1][0].at += 1;
        \\    return @intCast(fx[0][0].at + fx[1][1].len + fx[1].len + fx[0].len * 3 + size(fx));
        \\}
        },
    }, "start", 42);
}

test "slice fields use computed element aliases" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const r = @import("r.zig");
        \\fn Child(comptime T: type) type {
        \\    return switch (@typeInfo(T)) {
        \\        .pointer => |p| p.child,
        \\        else => @compileError("pointer"),
        \\    };
        \\}
        \\const F = Child(@FieldType(r.Body, "fixups"));
        \\const L = struct { n: u32, x: []F };
        \\export fn start() u8 {
        \\    var st = [_]r.Fix{ .{ .at = 20 }, .{ .at = 21 } };
        \\    const l: L = .{ .n = 1, .x = &st };
        \\    return @intCast(l.x[0].at + l.x[1].at + l.n);
        \\}
        },
        .{ .path = "r.zig", .bytes =
        \\pub const Fix = struct { at: u32 };
        \\pub const Meta = struct { off: u32, size: u32 };
        \\pub const Body = struct { bytes: []const u8, fixups: []const Fix, frame: u32 = 0, stub: u32 = 0 };
        \\pub fn parse(b: []const u8) error{Bad}!Body2 {
        \\    if (b.len < 4) return error.Bad;
        \\    return .{ .frame = @as(u32, b[0]) - '0' + 2, .n = 1 };
        \\}
        \\pub const Body2 = struct { frame: u32, n: u32 };
        },
    }, "start", 42);
}

test "slice fields of every element kind initialize a heap element" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const K = enum(u8) { a = 3, b = 5 };
        \\const P = struct { x: u16, s: []const u8 };
        \\const B = struct { bytes: []const u8, ks: []const K, ps: []P, ss: []const []const u8, n: u32 = 0 };
        \\fn L(comptime T: type) type {
        \\    return struct { items: []const T, own: []T, n: u32 = 0 };
        \\}
        \\noinline fn fill(o: []B, ks: []const K, ps: []P, ss: []const []const u8) void {
        \\    for (o, 0..) |_, i| o[i] = .{ .bytes = ss[i], .ks = ks[i..], .ps = ps[0..i], .ss = ss[i..] };
        \\}
        \\noinline fn list(o: []L(P), ps: []P) void {
        \\    for (o, 0..) |_, i| o[i] = .{ .items = ps[i..], .own = ps[0..i] };
        \\}
        \\export fn start() u8 {
        \\    var ps = [_]P{.{ .x = 4, .s = "abc" }};
        \\    var o: [2]B = undefined;
        \\    fill(&o, &.{ .a, .b }, &ps, &.{ "x", "yz" });
        \\    o[1].ps[0].x += 1;
        \\    var l: [2]L(P) = undefined;
        \\    list(&l, &ps);
        \\    l[1].own[0].x += 1; // 6
        \\    var t: usize = l[1].own.len; // 1
        \\    for (o) |b| {
        \\        t += b.bytes.len + b.ss.len + b.n; // 3 + 3
        \\        for (b.ks) |k| t += @backingInt(k); // 13
        \\        for (b.ps) |x| t += x.x; // 6
        \\    }
        \\    for (l) |b| for (b.items) |x| {
        \\        t += x.x + x.s.len; // 9
        \\    };
        \\    return @intCast(t + 7);
        \\}
        },
    }, "start", 42);
}

test "a generic function returns a slice of qualified records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const r = @import("r.zig");
        \\const E = error{Bad};
        \\fn get(m: anytype, xs: []const r.X, n: u32) E![]const r.X {
        \\    const k = m.find(3) orelse return &.{};
        \\    if (k > 5) return E.Bad;
        \\    return xs[0..n];
        \\}
        \\fn plain(m: anytype, xs: []const r.X) []const r.X {
        \\    return xs[0..m.n];
        \\}
        \\fn mut(m: anytype, xs: []r.X) []r.X {
        \\    return xs[0..m.n];
        \\}
        \\export fn start() u8 {
        \\    var xs = [_]r.X{ .{ .idx = 20, .name = "ab" }, .{ .idx = 18, .name = "xy" } };
        \\    const m: r.M = .{ .n = 4 };
        \\    const z: r.M = .{ .n = 1 };
        \\    const w: r.M = .{ .n = 6 };
        \\    if (get(&w, &xs, 1)) |_| return 1 else |_| {}
        \\    if ((get(&z, &xs, 1) catch return 2).len != 0) return 3;
        \\    mut(&z, &xs)[0].idx += 1;
        \\    if (plain(&z, &xs)[0].idx != 21) return 4;
        \\    var t: u32 = 0;
        \\    for (get(&m, &xs, 2) catch return 5) |x| t += x.idx + @as(u32, @intCast(x.name.len));
        \\    return @intCast(t - 1);
        \\}
        },
        .{ .path = "r.zig", .bytes =
        \\pub const X = struct { idx: u32, name: []const u8 };
        \\pub const U = union(enum) { a: u32, b };
        \\pub const M = struct {
        \\    n: u32,
        \\    pub fn find(m: *const M, k: u32) ?u32 {
        \\        return if (m.n > k) m.n else null;
        \\    }
        \\};
        \\pub var xs = [_]X{ .{ .idx = 20, .name = "ab" }, .{ .idx = 18, .name = "xy" } };
        },
    }, "start", 42);
}

test "a labeled block returns a named error past its errdefer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const E = error{Bad};
        \\var n: u32 = 0;
        \\fn put() void {
        \\    n += 1;
        \\}
        \\fn f(b: []u32, ids: []const u32) E![]const u32 {
        \\    const c: []const u32 = blk: {
        \\        if (ids.len == 0) break :blk &.{};
        \\        errdefer put();
        \\        for (ids, 0..) |id, i| {
        \\            if (id >= 30) return E.Bad;
        \\            b[i] = id;
        \\        }
        \\        break :blk b[0..ids.len];
        \\    };
        \\    return c;
        \\}
        \\export fn start() u8 {
        \\    var b: [4]u32 = undefined;
        \\    if (f(&b, &.{31})) |_| return 1 else |_| {}
        \\    if ((f(&b, &.{}) catch return 2).len != 0) return 3;
        \\    const c = f(&b, &.{ 20, 21 }) catch return 4;
        \\    return @intCast(c[0] + c[1] + n);
        \\}
        },
    }, "start", 42);
}

test "a labeled block runs its cleanups after an early break" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\var log: [8]u8 = @splat(0);
        \\var n: usize = 0;
        \\fn put(c: u8) void {
        \\    log[n] = c;
        \\    n += 1;
        \\}
        \\fn f(ids: []const u32) error{Bad}!u32 {
        \\    const c: u32 = blk: {
        \\        if (ids.len == 0) break :blk 5;
        \\        var k: u32 = 0;
        \\        defer {
        \\            put('d');
        \\            k = 100;
        \\        }
        \\        errdefer put('e');
        \\        for (ids) |id| {
        \\            if (id >= 30) return error.Bad;
        \\            k += id;
        \\        }
        \\        break :blk k;
        \\    };
        \\    put('x');
        \\    return c;
        \\}
        \\export fn start() u8 {
        \\    if (f(&.{31})) |_| return 1 else |_| {}
        \\    if (n != 2 or log[0] != 'e' or log[1] != 'd') return 2;
        \\    n = 0;
        \\    if ((f(&.{}) catch return 3) != 5) return 4;
        \\    if (n != 1 or log[0] != 'x') return 5;
        \\    n = 0;
        \\    const r = f(&.{ 20, 22 }) catch return 6;
        \\    if (n != 2 or log[0] != 'd' or log[1] != 'x') return 7;
        \\    return @intCast(r);
        \\}
        },
    }, "start", 42);
}

test "a literal union address follows edits to its tag order and constant" {
    var s = Session.init(gpa);
    defer s.deinit();
    const rest =
        \\};
        \\fn read(k: *const Kind) u8 { return switch (k.*) { .num => |n| @intCast(n), .c => 30 }; }
        \\fn tag() *const Kind { return &.c; }
        \\export fn start() u8 { return read(tag()) + read(&.eight) + read(&.{ .num = 4 }); }
    ;
    const tail = "const eight: @This() = .{ .num = 8 };\n" ++ rest;
    const change = "const eight: @This() = .{ .num = 9 };\n" ++ rest;
    try tests.checkSource(&s, "const Kind = union(enum) { num: u32, c,\n" ++ tail, "start", 42);
    try tests.checkSource(&s, "const Kind = union(enum) { c, num: u32,\n" ++ tail, "start", 42);
    try tests.checkSource(&s, "const Kind = union(enum) { c, num: u32,\n" ++ change, "start", 43);
}

test "stored union pointers follow edits to their initializers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Kind = union(enum) { num: u32, c };
        \\fn read(k: *const Kind) u8 { return switch (k.*) { .num => |n| @intCast(n), .c => 30 }; }
        \\
    ;
    const tail =
        \\const Holder = struct { k: *const Kind };
        \\var holder: Holder = .{ .k = &named };
        \\fn set() void { global = constant; }
        \\export fn start() u8 {
        \\    const before = read(global);
        \\    set();
        \\    if (global != constant) return 1;
        \\    return before + read(global) + read(holder.k);
        \\}
    ;
    const steps = [_]struct { [:0]const u8, u8 }{
        .{ "const named: Kind = .{ .num = 5 };\nvar global: *const Kind = &.{ .num = 4 };\nconst constant: *const Kind = &.{ .num = 6 };\n", 15 },
        // Change each initializer alone, then point it at other storage.
        .{ "const named: Kind = .{ .num = 5 };\nvar global: *const Kind = &.{ .num = 7 };\nconst constant: *const Kind = &.{ .num = 6 };\n", 18 },
        .{ "const named: Kind = .{ .num = 5 };\nvar global: *const Kind = &.{ .num = 7 };\nconst constant: *const Kind = &.c;\n", 42 },
        .{ "const named: Kind = .{ .num = 9 };\nvar global: *const Kind = &.{ .num = 7 };\nconst constant: *const Kind = &.c;\n", 46 },
        .{ "const named: Kind = .{ .num = 9 };\nvar global: *const Kind = &named;\nconst constant: *const Kind = &.c;\n", 48 },
        .{ "const named: Kind = .{ .num = 9 };\nvar global: *const Kind = &named;\nconst constant: *const Kind = &named;\n", 27 },
        .{ "var named: Kind = .{ .num = 8 };\nvar global: *const Kind = &named;\nconst constant: *const Kind = &named;\n", 24 },
    };
    inline for (steps) |step| try tests.checkSource(&s, head ++ step[0] ++ tail, "start", step[1]);
}

test "an edit to an overridden union pointer default is checked again" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\var h: lib.Holder = .{ .k = &.{ .num = 9 } };
        \\export fn start() u8 { return h.k.num; }
    ;
    const head = "pub const Kind = union(enum) { num: u8, c };\npub const Holder = struct { k: *const Kind = ";
    const valid = [_]Session.Source{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = head ++ "&.{ .num = 4 } };" } };
    const invalid = [_]Session.Source{ valid[0], .{ .path = "lib.zig", .bytes = head ++ "&.{ .other = 4 } };" } };
    try tests.checkFiles(&s, &valid, "start", 9);
    try testing.expectError(error.MissingMember, s.beginFiles(&invalid, "start"));
    try tests.checkFiles(&s, &valid, "start", 9);
}

test "a union pointer follows edits through an alias, a default and an aggregate payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const h: lib.Holder = .{ .n = 2 };
        \\const alias = lib.base;
        \\var saved: *const lib.Kind = h.k;
        \\fn read(k: *const lib.Kind) u8 { return switch (k.*) { .num => |n| n, .pair => |p| p.a + p.b }; }
        \\export fn start() u8 { return read(saved) + read(h.k) + read(alias) + alias.pair.b; }
    ;
    const head = "pub const Pair = struct { a: u8, b: u8 };\npub const Kind = union(enum) { num: u8, pair: Pair };\n";
    const steps = [_]struct { [:0]const u8, [:0]const u8, u8 }{
        .{ "&.{ .num = 4 }", "&.{ .pair = .{ .a = 1, .b = 2 } }", 13 },
        .{ "&.{ .num = 5 }", "&.{ .pair = .{ .a = 1, .b = 2 } }", 15 },
        .{ "&.{ .num = 5 }", "&.{ .pair = .{ .a = 1, .b = 7 } }", 25 },
        .{ "&.{ .pair = .{ .a = 6, .b = 4 } }", "&.{ .pair = .{ .a = 1, .b = 7 } }", 35 },
    };
    inline for (steps) |step| {
        const lib = head ++ "pub const Holder = struct { k: *const Kind = " ++ step[0] ++ ", n: u8 = 1 };\npub const base: *const Kind = " ++ step[1] ++ ";\n";
        try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = lib } }, "start", step[2]);
    }
}

test "a union pointer default edit leaves no stale reader" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Kind = union(enum) { num: u8, c, const eight: @This() = .{ .num = 8 }; };
        \\fn read(k: ?*const Kind) u8 { return if (k) |p| switch (p.*) { .num => |n| n, .c => 30 } else 50; }
        \\const typed: Holder = .{ .n = 3 };
        \\const inferred = Holder{ .n = 5 };
        \\var cell = Holder{ .n = 7 };
        \\fn byTyped() u8 { return read(typed.k); }
        \\fn byInferred() u8 { return read(inferred.k); }
        \\fn byCell() u8 { return read(cell.k); }
        \\fn byCopy() u8 { const copy = inferred; return if (copy.k == typed.k) 1 else 0; }
        \\fn plain() u8 { return 1; }
        \\export fn start() u8 { return byTyped() + byInferred() + byCell() + byCopy() + plain(); }
        \\const Holder = struct { n: u8 = 1, k: ?*const Kind =
        \\
    ;
    const steps = [_]struct { [:0]const u8, u8 }{
        .{ "&.{ .num = 4 } };", 14 },
        .{ "&.{ .num = 6 } };", 20 },
        .{ "&.eight };", 26 },
        .{ "null };", 152 },
        .{ "&base };\nconst base: Kind = .{ .num = 2 };", 8 },
        .{ "&base };\nconst base: Kind = .{ .num = 3 };", 11 },
        .{ "&base };\nvar base: Kind = .{ .num = 3 };", 11 },
        .{ "&base };\nvar base: Kind = .{ .num = 5 };", 17 },
        .{ "&.{ .num = 4 } };", 14 },
    };
    inline for (steps, 0..) |step, i| {
        try tests.checkSource(&s, head ++ step[0], "start", step[1]);
        // Functions that use a union are always analyzed again, so only
        // start and plain can be reused.
        try testing.expectEqual(if (i == 0) 0 else 2, s.committed.?.reused);
    }
}

test "a scalar read of an inferred record follows its union pointer field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const h = lib.Holder{ .n = 5 };
        \\const e = lib.Holder{};
        \\fn plain() u8 { return 1; }
        \\fn number() u8 { return h.n; }
        \\export fn start() u8 { return number() + e.n + plain(); }
    ;
    const head = "pub const Kind = union(enum) { num: u8, c };\npub const Holder = struct { n: u8 = 2, k: ";
    const steps = [_]struct { [:0]const u8, anyerror!u64 }{
        .{ "u8 = 9 };", 8 },
        .{ "?*const Kind = &.c };", 8 },
        .{ "?*const Kind = &.{ .num = 300 } };", error.OutOfRange },
        .{ "?*const Kind = &.{ .num = 30 } };", 8 },
        .{ "?*const Kind = 9 };", error.TypeMismatch },
        .{ "?*const Kind = null };", 8 },
    };
    inline for (steps) |step| {
        const files = [_]Session.Source{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = head ++ step[0] } };
        if (step[1]) |value| {
            try tests.checkFiles(&s, &files, "start", value);
        } else |err| try testing.expectError(err, s.beginFiles(&files, "start"));
    }
}

test "a stored union pointer resolves its literal in the declaring namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const Kind = enum { other };
        \\fn read(k: *const lib.Kind) u8 { return switch (k.*) { .num => |n| n, .c => 30 }; }
        \\export fn start() u8 {
        \\    const local: *const lib.Kind = &.eight;
        \\    const h: lib.Holder = .{};
        \\    lib.Table.current = local;
        \\    if (lib.Table.first != lib.Table.first) return 1;
        \\    return read(lib.Table.first) + read(h.k) + read(lib.Table.current);
        \\}
    ;
    const lib =
        \\pub const Kind = union(enum) { num: u8, c, pub const eight: Kind = .{ .num = 8 }; };
        \\const base: Kind = .{ .num = 3 };
        \\pub const Holder = struct { k: *const Kind = &.c };
        \\pub const Table = struct {
        \\    const own: Kind = .{ .num = 1 };
        \\    pub const first: *const Kind = &own;
        \\    pub var current: *const Kind = &base;
        \\};
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = lib } }, "start", 39);
}

test "a declaration literal argument names a union constant" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const V = union(enum) {
        \\    n: u8,
        \\    s: []const u8,
        \\    e,
        \\    pub const ten: V = .{ .n = 10 };
        \\    pub const hi: V = .{ .s = "hi" };
        \\    pub const none: V = .e;
        \\    fn get(v: V) u8 {
        \\        return switch (v) {
        \\            .n => |n| n,
        \\            .s => |s| @intCast(s.len),
        \\            .e => 30,
        \\        };
        \\    }
        \\};
        \\fn two(a: V, b: V) u8 {
        \\    return a.get() + b.get();
        \\}
        \\fn same(v: V) V {
        \\    return v;
        \\}
        \\export fn start() u8 {
        \\    if (same(.ten).get() != 10) return 1;
        \\    return two(.ten, .hi) + V.get(.none);
        \\}
        },
    }, "start", 42);
}

test "a declared union constant is a record field default" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const z = @import("z.zig");
        \\const Seg = struct { n: u32, ty: z.Val = .funcref, k: z.Val = .i32 };
        \\export fn start() u8 {
        \\    const a: Seg = .{ .n = 21 };
        \\    var s = [_]Seg{ a, .{ .n = 21, .ty = .i32 } };
        \\    s[0].n += 0;
        \\    if (s[1].ty != .i32 or s[0].k != .i32) return 3;
        \\    const r = switch (s[0].ty) {
        \\        .ref => |r| r,
        \\        .i32 => return 2,
        \\    };
        \\    if (!r.nullable or r.heap.abstract != .func) return 1;
        \\    return @intCast(s[0].n + s[1].n);
        \\}
        },
        .{ .path = "z.zig", .bytes =
        \\pub const Heap = enum(u8) { func, ext };
        \\pub const Ref = struct {
        \\    nullable: bool,
        \\    heap: union(enum) { abstract: Heap, concrete: u32 },
        \\    pub const funcref: Ref = .{ .nullable = true, .heap = .{ .abstract = .func } };
        \\    pub fn abs(h: Heap, nullable: bool) Ref {
        \\        return .{ .nullable = nullable, .heap = .{ .abstract = h } };
        \\    }
        \\};
        \\pub const Val = union(enum) {
        \\    i32,
        \\    ref: Ref,
        \\    pub const funcref: Val = .{ .ref = Ref.abs(.func, true) };
        \\};
        },
    }, "start", 42);
}

test "a constant tagged union with a record payload initializes a field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const z = @import("z.zig");
        \\const Val = z.Val;
        \\const NN: Val = .{ .ref = z.Ref.abs(.func, false) };
        \\const Seg = struct { n: u32, off: []const u8 = &.{}, ty: Val = .funcref };
        \\fn fill(s: []Seg) void {
        \\    for (s) |*e| e.* = .{ .n = 21, .ty = NN };
        \\}
        \\export fn start() u8 {
        \\    var s: [2]Seg = undefined;
        \\    fill(&s);
        \\    const r = s[1].ty.ref;
        \\    if (r.nullable or r.heap.abstract != .func) return 1;
        \\    return @intCast(s[0].n + s[1].n);
        \\}
        },
        .{ .path = "z.zig", .bytes =
        \\pub const Heap = enum(u8) { func, ext };
        \\pub const Ref = struct {
        \\    nullable: bool,
        \\    heap: union(enum) { abstract: Heap, concrete: u32 },
        \\    pub const funcref: Ref = .{ .nullable = true, .heap = .{ .abstract = .func } };
        \\    pub fn abs(h: Heap, nullable: bool) Ref {
        \\        return .{ .nullable = nullable, .heap = .{ .abstract = h } };
        \\    }
        \\};
        \\pub const Val = union(enum) {
        \\    i32,
        \\    ref: Ref,
        \\    pub const funcref: Val = .{ .ref = Ref.abs(.func, true) };
        \\};
        },
    }, "start", 42);
}

test "a record points to a list of optional records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const t = @import("t.zig");
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        len: usize,
        \\        fn append(l: *@This(), v: T) void {
        \\            l.items[l.len] = v;
        \\            l.len += 1;
        \\        }
        \\    };
        \\}
        \\const Acc = struct { n: u32, items: *List(?t.D) };
        \\fn put(acc: Acc, v: ?t.D) void {
        \\    acc.items.append(v);
        \\}
        \\export fn start() u8 {
        \\    var buf = [_]?t.D{ null, null, null };
        \\    var items: List(?t.D) = .{ .items = &buf, .len = 0 };
        \\    const acc: Acc = .{ .n = 34, .items = &items };
        \\    put(acc, .{ .a = 6 });
        \\    put(acc, null);
        \\    if (items.items[1] != null) return 1;
        \\    const d = items.items[0] orelse return 2;
        \\    return @intCast(acc.n + d.a + items.len);
        \\}
        },
        .{ .path = "t.zig", .bytes =
        \\pub const D = struct { a: u32, b: []const u8 = &.{} };
        },
    }, "start", 42);
}

test "a record stores mutable slices of 128-bit integers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const s = @import("s.zig");
        \\export fn start() u8 {
        \\    var a = [_]u128{ (5 << 100) | 4, 30 };
        \\    var m: s.M = .{ .n = 1, .m = &a };
        \\    m.m[1] += m.n;
        \\    const p = &m;
        \\    p.m[1] += 11;
        \\    if (p.m[0] >> 100 != 5) return 1;
        \\    return @intCast(a[1]);
        \\}
        },
        .{ .path = "s.zig", .bytes =
        \\pub const In = struct { n: u32, globals: []const u128 = &.{} };
        \\pub const B = struct { n: u32, b: []const []const u8 };
        \\pub const M = struct { n: u32, m: []u128 };
        },
    }, "start", 42);
}

test "slices of 128-bit integers cross calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\fn mk(g: []i128, n: usize) []i128 {
        \\    return g[0..n];
        \\}
        \\fn opt(g: []i128, n: usize) ?[]i128 {
        \\    return if (n > g.len) null else g[0..n];
        \\}
        \\fn many(g: []const u128) u128 {
        \\    return g[1];
        \\}
        \\export fn start() u8 {
        \\    var g = [_]i128{ -1, 7, 36 };
        \\    const s = mk(&g, 3);
        \\    s[0] *= -1;
        \\    if (opt(&g, 4) != null) return 1;
        \\    const o = opt(&g, 2) orelse return 2;
        \\    var u = [_]u128{ 0, 5 };
        \\    o[1] = @intCast(many(&u));
        \\    return @intCast(s[2] + s[0] + g[1]);
        \\}
        },
    }, "start", 42);
}

test "an optional slice of rows survives record copies" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const S = struct { n: u32, c: ?[]const [2]u8 = null };
        \\fn get(s: *const S) u8 {
        \\    return if (s.c) |c| c[c.len - 1][1] else 0;
        \\}
        \\fn cnt(s: S) usize {
        \\    return (s.c orelse return 1).len;
        \\}
        \\export fn start() u8 {
        \\    var a = [_][2]u8{ .{ 1, 2 }, .{ 3, 37 } };
        \\    var s: S = .{ .n = 1 };
        \\    if (get(&s) != 0 or cnt(s) != 1) return 1;
        \\    const p = &s;
        \\    p.c = &a;
        \\    a[1][1] += 1;
        \\    if (cnt(s) != 2) return 2;
        \\    const t = get(&s);
        \\    var all = [_]S{ s, .{ .n = 5 } };
        \\    all[1].c = all[0].c;
        \\    var k: u8 = 0;
        \\    for (all) |x| {
        \\        const c = x.c orelse continue;
        \\        k += @intCast(c.len);
        \\    }
        \\    p.c = null;
        \\    return t + k + get(&s);
        \\}
        },
    }, "start", 42);
}

test "a captured element type gives a factory method its slice layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const h = @import("h.zig");
        \\var store: [32]u8 align(8) = undefined;
        \\fn pool(comptime T: type, mem: []align(8) u8, n: usize) []T {
        \\    const p: [*]T = @ptrCast(@alignCast(mem.ptr));
        \\    return p[0..n];
        \\}
        \\fn Ops(comptime E: type, comptime V: type) type {
        \\    return struct {
        \\        fn new(out: ?*V, size: usize, src: ?[*]const ?*E) void {
        \\            const o = out orelse return;
        \\            if (size == 0 or src == null) {
        \\                o.* = .{ .size = 0, .data = null };
        \\                return;
        \\            }
        \\            const buf = pool(?*E, &store, size);
        \\            @memcpy(buf, src.?[0..size]);
        \\            o.* = .{ .size = size, .data = buf.ptr };
        \\        }
        \\    };
        \\}
        \\const O = Ops(h.El, h.Vec);
        \\export fn start() u8 {
        \\    var a: h.El = .{ .n = 41 };
        \\    const arr = [_]?*h.El{ null, &a };
        \\    var v: h.Vec = undefined;
        \\    O.new(&v, 2, null);
        \\    if (v.data != null or v.size != 0) return 1;
        \\    O.new(&v, 2, &arr);
        \\    O.new(null, 2, &arr);
        \\    var r: u32 = 0;
        \\    for (v.data.?[0..v.size]) |o| r += if (o) |e| e.n else 1;
        \\    return @intCast(r);
        \\}
        },
        .{ .path = "h.zig", .bytes =
        \\const h = @This();
        \\pub const El = extern struct { n: u32, live: bool = true };
        \\pub const Vec = extern struct { size: usize, data: ?[*]?*El };
        },
    }, "start", 42);
}

test "a loop's element pointer selects a wide imported union payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const v = @import("v.zig");
        \\fn clear(s: []v.V) void { for (s) |*l| l.* = .{ .bits128 = 0 }; }
        \\fn set(s: []v.V, x: u128) void { s[1] = .{ .bits128 = x }; }
        \\export fn start() u8 {
        \\    var a: [3]v.V = undefined;
        \\    for (&a) |*x| x.* = .{ .u64 = 0xffff_ffff_ffff_ffff };
        \\    clear(&a);
        \\    if (a[2].u64 != 0) return 1;
        \\    set(&a, (@as(u128, 7) << 64) | 41);
        \\    if (a[0].bits128 != 0 or a[2].bits128 != 0) return 2;
        \\    if (a[1].bits128 >> 64 != 7) return 3;
        \\    a[2] = .{ .i32 = 1 };
        \\    return @intCast(a[1].u64 + @as(u32, @bitCast(a[2].i32)));
        \\}
        },
        .{ .path = "v.zig", .bytes =
        \\pub const V = extern union { i32: i32, u64: u64, bits128: u128, ref: ?*anyopaque };
        },
    }, "start", 42);
}

test "a nullable many-pointer parameter passes nullable imported records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const h = @import("h.zig");
        \\export fn sum(src: ?[*]const ?*h.El, n: usize) callconv(.c) u32 {
        \\    const p = src orelse return 7;
        \\    var r: u32 = 0;
        \\    for (p[0..n]) |o| r += if (o) |e| e.n else 1;
        \\    return r;
        \\}
        \\export fn start() u8 {
        \\    var a: h.El = .{ .n = 34 };
        \\    const arr = [_]?*h.El{ null, &a };
        \\    return @intCast(sum(&arr, 2) + sum(null, 0));
        \\}
        },
        .{ .path = "h.zig", .bytes =
        \\const h = @This();
        \\pub const El = extern struct { n: u32, live: bool = true };
        \\pub const Vec = extern struct { size: usize, data: ?[*]?*El };
        },
    }, "start", 42);
}

test "a loop exit from a value switch runs the arm's cleanup first" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\fn run(items: []const u32) u32 {
        \\    var n: u32 = 0;
        \\    var cleaned: u32 = 0;
        \\    for (items) |x| {
        \\        const t = switch (x) {
        \\            0...9 => x * 2,
        \\            10 => {
        \\                cleaned += 1;
        \\                continue;
        \\            },
        \\            else => {
        \\                cleaned += 10;
        \\                break;
        \\            },
        \\        };
        \\        n += t;
        \\    }
        \\    return n + cleaned;
        \\}
        \\export fn start() u8 {
        \\    return @intCast(run(&.{ 6, 10, 9, 10, 77, 5 }));
        \\}
        },
    }, "start", 42);
}

test "casting away const stores an unwrapped pointer in a nullable record field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const h = @import("h.zig");
        \\const K = enum { a, b };
        \\const Ext = struct { kind: K, inst: ?*h.Inst, n: u32 = 0 };
        \\fn fill(i: ?*const h.Inst, out: *Ext) void {
        \\    const inst = i orelse return;
        \\    out.* = .{ .kind = .b, .inst = @constCast(inst) };
        \\}
        \\export fn start() u8 {
        \\    var i: h.Inst = .{ .n = 40 };
        \\    var e: Ext = .{ .kind = .a, .inst = null };
        \\    fill(null, &e);
        \\    if (e.inst != null) return 1;
        \\    fill(&i, &e);
        \\    const p = e.inst orelse return 2;
        \\    p.n += 2;
        \\    if (e.kind != .b) return 3;
        \\    return @intCast(i.n);
        \\}
        },
        .{ .path = "h.zig", .bytes =
        \\pub const Inst = struct { n: u32, items: []const u8 = "" };
        },
    }, "start", 42);
}

test "a slice of nullable record pointers keeps its element type through a generic allocation" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const h = @import("h.zig");
        \\fn view(comptime T: type, mem: []align(8) u8) []T {
        \\    const p: [*]T = @ptrCast(@alignCast(mem.ptr));
        \\    return p[0 .. mem.len / @sizeOf(T)];
        \\}
        \\fn size(memory: anytype) usize {
        \\    return memory.len * @sizeOf(@typeInfo(@TypeOf(memory)).pointer.child);
        \\}
        \\fn use(mem: []align(8) u8, x: *h.Ref) u32 {
        \\    const s = view(?*h.Ref, mem);
        \\    @memset(s, x);
        \\    s[0] = null;
        \\    for (s, 0..) |*p, i| if (i == 1) {
        \\        p.* = null;
        \\    };
        \\    var n: u32 = 0;
        \\    for (s) |p| n += if (p) |r| r.n else 1;
        \\    @memset(s, null);
        \\    if (s[2] != null) return 100;
        \\    return n + @as(u32, @intCast(size(s)));
        \\}
        \\var storage: [24]u8 align(8) = undefined;
        \\export fn start() u8 {
        \\    var a: h.Ref = .{ .n = 16 };
        \\    return @intCast(use(&storage, &a));
        \\}
        },
        .{ .path = "h.zig", .bytes =
        \\pub const Ref = extern struct { n: u32, next: ?*Ref = null };
        },
    }, "start", 42);
}

test "a pointer writes nullable addresses inside its nested records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const h = @import("h.zig");
        \\fn twice(x: u32) callconv(.c) u32 { return x * 2; }
        \\fn put(i: *h.Inst, w: []const u32) void {
        \\    i.owned.rt.cb = twice;
        \\    i.owned.rt.words = w.ptr;
        \\}
        \\fn clear(i: *h.Inst) void {
        \\    i.owned.rt.cb = null;
        \\    i.owned.rt.words = null;
        \\}
        \\export fn start() u8 {
        \\    var i: h.Inst = .{ .owned = .{ .rt = .{} }, .own_flag = .init(12) };
        \\    const w = [_]u32{ 1, 40 };
        \\    put(&i, &w);
        \\    const r = i.owned.rt.cb.?(1) + i.owned.rt.words.?[1];
        \\    clear(&i);
        \\    if (i.owned.rt.cb != null or i.owned.rt.words != null) return 1;
        \\    return @intCast(r);
        \\}
        },
        .{ .path = "h.zig", .bytes =
        \\pub fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        pub fn init(v: T) @This() { return .{ .raw = v }; }
        \\        pub fn get(c: *const @This()) T { return c.raw; }
        \\    };
        \\}
        \\pub const Rt = extern struct {
        \\    n: u32 = 1,
        \\    flag: ?*const Cell(u32) = null,
        \\    cb: ?*const fn (u32) callconv(.c) u32 = null,
        \\    words: ?[*]const u32 = null,
        \\};
        \\pub const Owned = struct { rt: Rt, k: u32 = 0 };
        \\pub const Inst = struct {
        \\    owned: Owned,
        \\    own_flag: Cell(u32),
        \\    pub fn set(self: *Inst, flag: ?*const Cell(u32)) void {
        \\        self.owned.rt.flag = flag;
        \\    }
        \\    pub fn arm(self: *Inst) void {
        \\        self.owned.rt.flag = &self.own_flag;
        \\    }
        \\};
        },
    }, "start", 42);
}

test "assigning a nullable callback field through a pointer replaces or clears the function" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const h = @import("t.zig");
        \\fn add(p: ?*anyopaque) callconv(.c) void {
        \\    const n: *u32 = @ptrCast(@alignCast(p orelse return));
        \\    n.* += 20;
        \\}
        \\fn set(t: ?*h.Trap, f: ?*const fn (?*anyopaque) callconv(.c) void) void {
        \\    const handle = t orelse return;
        \\    handle.fin = f;
        \\}
        \\fn drop(t: ?*h.Trap) void {
        \\    const handle = t orelse return;
        \\    if (handle.fin) |fin| fin(handle.info);
        \\    handle.fin = null;
        \\}
        \\export fn start() u8 {
        \\    var n: u32 = 2;
        \\    var t: h.Trap = .{ .n = 0, .info = &n };
        \\    drop(&t);
        \\    set(&t, add);
        \\    drop(&t);
        \\    drop(&t);
        \\    set(&t, &add);
        \\    drop(&t);
        \\    set(&t, add);
        \\    set(&t, null);
        \\    drop(&t);
        \\    return @intCast(n);
        \\}
        },
        .{ .path = "t.zig", .bytes =
        \\pub const Finalizer = ?*const fn (?*anyopaque) callconv(.c) void;
        \\pub const Trap = extern struct {
        \\    n: u32,
        \\    info: ?*anyopaque = null,
        \\    fin: ?*const fn (?*anyopaque) callconv(.c) void = null,
        \\};
        \\pub const Named = extern struct { info: ?*anyopaque = null, fin: Finalizer = null };
        },
    }, "start", 42);
}

test "a nullable many-pointer field to imported records loads through its owner's pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const f = @import("f.zig");
        \\const T = extern struct { trace: ?[*]f.Frame = null, len: usize = 0 };
        \\fn sum(t: ?*T) u32 {
        \\    const h = t orelse return 1;
        \\    var n: u32 = 0;
        \\    if (h.trace) |p| for (p[0..h.len]) |*x| {
        \\        n += x.f + x.pc;
        \\        x.f = 0;
        \\    };
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    var arr = [_]f.Frame{ .{ .f = 1, .pc = 2 }, .{ .f = 10, .pc = 28 } };
        \\    var a: T = .{ .trace = &arr, .len = 2 };
        \\    var b: T = .{};
        \\    if (sum(&b) != 0) return 3;
        \\    const r = sum(&a) + sum(null);
        \\    return @intCast(r + arr[1].f);
        \\}
        },
        .{ .path = "f.zig", .bytes =
        \\pub const Frame = extern struct { f: u32, pc: u32 };
        },
    }, "start", 42);
}

test "optional pointer elements survive a foreign array cast into a nullable record field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const h = @import("h.zig");
        \\const Vec = extern struct { size: usize, data: ?[*]?*h.Ref };
        \\const Build = struct { items: ?[]const ?*const h.Ref };
        \\fn sum(b: Build) u32 {
        \\    const s = b.items orelse return 100;
        \\    var n: u32 = 0;
        \\    for (s) |r| n += if (r) |x| x.n else 1;
        \\    return n;
        \\}
        \\fn run(p: ?*const anyopaque) u32 {
        \\    const arr: ?[]const ?*const h.Ref = if (p) |q| blk: {
        \\        const v: *const Vec = @ptrCast(@alignCast(q));
        \\        const d = v.data orelse break :blk null;
        \\        const a: [*]const ?*const h.Ref = @ptrCast(d);
        \\        break :blk a[0..v.size];
        \\    } else null;
        \\    return sum(.{ .items = arr });
        \\}
        \\export fn start() u8 {
        \\    var a: h.Ref = .{ .n = 20 };
        \\    var b: h.Ref = .{ .n = 21 };
        \\    var arr = [3]?*h.Ref{ &a, null, &b };
        \\    var v: Vec = .{ .size = 3, .data = &arr };
        \\    if (run(null) != 100) return 1;
        \\    const r = run(&v);
        \\    v.size = 2;
        \\    if (run(&v) != 21) return 2;
        \\    v.data = null;
        \\    if (run(&v) != 100) return 3;
        \\    return @intCast(r);
        \\}
        },
        .{ .path = "h.zig", .bytes =
        \\pub const Ref = extern struct { n: u32, next: ?*Ref = null };
        },
    }, "start", 42);
}

test "an imported optional pointer defaults to null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const h = @import("h.zig");
        \\const Module = extern struct {
        \\    store: ?*u32,
        \\    len: usize,
        \\    info: ?*anyopaque = null,
        \\    fin: ?*const fn (?*anyopaque) callconv(.c) void = null,
        \\    view: ?*h.Ref = null,
        \\    borrow: u32 = 0,
        \\    jit: ?*const anyopaque = null,
        \\};
        \\fn set(m: *Module, s: *u32, j: ?*const u32) void {
        \\    m.* = .{ .store = s, .len = 20, .jit = if (j) |c| @ptrCast(c) else null };
        \\}
        \\fn put(m: *Module, r: ?*h.Ref) void { m.view = r; }
        \\fn peek(m: *const Module) u32 { return if (m.view) |v| v.n else 0; }
        \\fn lazy(m: ?*Module) ?*h.Ref { const o = m orelse return null; if (o.view) |v| return v; return null; }
        \\export fn start() u8 {
        \\    var n: u32 = 22;
        \\    var r: h.Ref = .{ .n = 1 };
        \\    var m: Module = undefined;
        \\    set(&m, &n, &n);
        \\    if (peek(&m) != 0 or lazy(&m) != null or m.jit == null) return 1;
        \\    put(&m, &r);
        \\    if (peek(&m) != 1 or lazy(&m) != &r) return 2;
        \\    set(&m, &n, null);
        \\    if (peek(&m) != 0 or m.jit != null or m.fin != null or m.borrow != 0) return 3;
        \\    return @intCast(m.len + m.store.?.*);
        \\}
        },
        .{ .path = "h.zig", .bytes =
        \\pub const Ref = extern struct { n: u32, next: ?*Ref = null };
        },
    }, "start", 42);
}

test "a captured pointer converts to an optional opaque field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Store = struct { n: u32 = 0, host: ?*anyopaque = null, ro: ?*const anyopaque = null };
        \\const Host = struct { n: u32 };
        \\var calls: u32 = 0;
        \\var g: ?*Host = null;
        \\noinline fn next(h: ?*Host) ?*Host { calls += 1; return h; }
        \\fn set(st: *Store, h: ?*Host) void { st.host = if (next(h)) |hp| @ptrCast(hp) else null; }
        \\fn global(st: *Store) void { st.host = if (g) |hp| @as(*anyopaque, @ptrCast(hp)) else null; }
        \\fn keep(st: *Store, h: ?*Host) void { st.host = if (h) |hp| hp else st.host; }
        \\fn both(st: *Store, h: ?*Host, d: *Host) void { st.ro = if (h) |hp| @as(*const anyopaque, @ptrCast(hp)) else @ptrCast(d); }
        \\fn read(p: ?*const anyopaque) u32 { const h: *const Host = @ptrCast(@alignCast(p orelse return 0)); return h.n; }
        \\export fn start() u8 {
        \\    var s: Store = .{};
        \\    var a: Host = .{ .n = 10 };
        \\    var b: Host = .{ .n = 21 };
        \\    set(&s, &a);
        \\    if (calls != 1 or read(s.host) != 10) return 1;
        \\    keep(&s, null);
        \\    if (read(s.host) != 10) return 2;
        \\    keep(&s, &b);
        \\    if (read(s.host) != 21) return 3;
        \\    global(&s);
        \\    if (s.host != null) return 4;
        \\    g = &b;
        \\    global(&s);
        \\    both(&s, null, &a);
        \\    const x = read(s.ro);
        \\    both(&s, &b, &a);
        \\    set(&s, null);
        \\    if (s.host != null or calls != 2) return 5;
        \\    return @intCast(x + read(s.ro) + 11);
        \\}
    , "start", 42);
}

test "a pointer stores an optional record that borrows memory" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const v = @import("v.zig");
        \\var cell: u32 = 30;
        \\fn get(p: ?*anyopaque) u32 { const q: *u32 = @ptrCast(@alignCast(p.?)); return q.*; }
        \\const vt: v.Io.VTable = .{ .get = get };
        \\fn make(p: *u32) v.Io { return .{ .userdata = p, .vtable = &vt }; }
        \\fn set(h: ?*v.Host, p: ?*u32) void {
        \\    if (h) |hp| {
        \\        if (p) |q| {
        \\            if (hp.io == null) hp.io = make(q);
        \\        }
        \\    }
        \\}
        \\fn drop(h: *v.Host) void { h.io = null; }
        \\export fn start() u8 {
        \\    var h: v.Host = .{};
        \\    set(&h, null);
        \\    if (h.io != null) return 1;
        \\    set(&h, &cell);
        \\    var other: u32 = 5;
        \\    set(&h, &other);
        \\    const io = h.io orelse return 2;
        \\    const r = io.vtable.get(io.userdata);
        \\    drop(&h);
        \\    if (h.io != null) return 3;
        \\    set(&h, &other);
        \\    const j = h.io.?;
        \\    return @intCast(r + j.vtable.get(j.userdata) + h.n + 5);
        \\}
        },
        .{ .path = "v.zig", .bytes =
        \\pub const Io = struct { userdata: ?*anyopaque, vtable: *const VTable, pub const VTable = struct { get: *const fn (?*anyopaque) u32 }; };
        \\pub const Host = struct { n: u32 = 2, io: ?Io = null, exit: ?u32 = null };
        },
    }, "start", 42);
}

test "a generic argument takes an imported extern union slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const v = @import("v.zig");
        \\fn len(x: anytype) usize { return x.len + @sizeOf(@typeInfo(@TypeOf(x)).pointer.child); }
        \\fn second(x: anytype) u64 { return x[1].u64; }
        \\fn go(p: *anyopaque) u64 {
        \\    const t: *v.Table = @ptrCast(@alignCast(p));
        \\    return len(t.refs) + second(t.refs);
        \\}
        \\export fn start() u8 {
        \\    var m: [2]v.Value = .{ .{ .u64 = 1 }, .{ .u64 = 24 } };
        \\    var t: v.Table = .{ .refs = &m };
        \\    return @intCast(go(&t));
        \\}
        },
        .{ .path = "v.zig", .bytes =
        \\pub const Value = extern union { i32: i32, u64: u64, u128: u128 };
        \\pub const Table = struct { refs: []Value, max: ?u32 = null };
        },
    }, "start", 42);
}

test "factory slice fields resolve captured optional records through a member alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        const Slice = []T;
        \\        items: Slice,
        \\        view: []const T,
        \\        pub const empty: @This() = .{ .items = &.{}, .view = &.{} };
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const list: List(?R) = .empty;
        \\    return @intCast(42 + list.items.len + list.view.len);
        \\}
    , "start", 42);
}

test "a loop replaces a nested optional snapshot and preserves its pointer field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = struct { n: u8 };
        \\const Holder = struct { state: *State, saved: State };
        \\fn make(p: *State) Holder { return .{ .state = p, .saved = p.* }; }
        \\export fn start() u8 {
        \\    var state = State{ .n = 19 };
        \\    var holder: ?Holder = null;
        \\    while (state.n < 22) : (state.n += 1) {
        \\        if (holder) |h| {
        \\            if (h.saved.n + 1 != h.state.n) return 0;
        \\            holder = null;
        \\        }
        \\        holder = make(&state);
        \\    }
        \\    return holder.?.saved.n * 2;
        \\}
    , "start", 42);
}

test "a loop replaces an optional record containing a wide integer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = struct { n: i96 };
        \\fn now(n: u8) T { return .{ .n = n }; }
        \\export fn start() u8 {
        \\    var t: ?T = now(1);
        \\    var i: u8 = 40;
        \\    while (i < 43) : (i += 1) {
        \\        t = now(i);
        \\    }
        \\    return @intCast(t.?.n);
        \\}
    , "start", 42);
}

test "checked unwrap through a nested pointer borrows the embedded record in place" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const V = struct { major: u8 };
        \\const M = struct { pad: [3]i96, exe: ?struct { path: []const u8, version: V } };
        \\const S = struct { pad: [3]i96, m: *M };
        \\noinline fn check(v: V) u8 { return v.major; }
        \\noinline fn run(s: *S) u8 {
        \\    const v = &s.m.exe.?.version;
        \\    v.major += 2;
        \\    return check(s.m.exe.?.version);
        \\}
        \\export fn start() u8 {
        \\    var m = M{ .pad = undefined, .exe =
    ;
    const tail =
        \\    };
        \\    var s = S{ .pad = undefined, .m = &m };
        \\    return run(&s);
        \\}
    ;
    try tests.checkSource(&s, source ++ ".{ .path = \"x\", .version = .{ .major = 40 } }" ++ tail, "start", 42);
    try tests.checkSource(&s, source ++ "null" ++ tail, "start", error.ReachedUnreachable);
}

test "a factory capturing an optional bool distinguishes false from null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return struct { value: T }; }
        \\fn wrap(v: anytype) Box(@TypeOf(v)) { return .{ .value = v }; }
        \\noinline fn get(v: ?bool) u8 {
        \\    const b = wrap(v);
        \\    const flag = b.value orelse return 3;
        \\    return if (flag) 37 else 2;
        \\}
        \\export fn start() u8 { return get(null) + get(false) + get(true); }
    , "start", 42);
}

test "a factory capturing an optional slice preserves a present empty value" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return struct { value: T }; }
        \\fn wrap(v: anytype) Box(@TypeOf(v)) { return .{ .value = v }; }
        \\noinline fn get(v: ?[]const u8) u8 {
        \\    const b = wrap(v);
        \\    const str = b.value orelse return 3;
        \\    return if (str.len == 0) 2 else str[0];
        \\}
        \\export fn start() u8 { return get(null) + get("") + get("%"); }
    , "start", 42);
}

test "loop exits destructure a nullable index and a captured slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Change = union(enum) { full: struct { text: []const u8 }, partial };
        \\fn find(changes: []const Change, text: []const u8) u8 {
        \\    const idx, const last = blk: {
        \\        var i: usize = changes.len;
        \\        while (i != 0) {
        \\            i -= 1;
        \\            switch (changes[i]) {
        \\                .full => |c| break :blk .{ i, c.text },
        \\                .partial => continue,
        \\            }
        \\        }
        \\        break :blk .{ null, text };
        \\    };
        \\    return @intCast((idx orelse 10) + last[0]);
        \\}
        \\export fn start() u8 {
        \\    const a = [_]Change{ .{ .full = .{ .text = "A" } }, .{ .full = .{ .text = "B" } }, .partial };
        \\    return find(&a, "C") + find(a[2..], "C");
        \\}
    , "start", 144);
}

test "inline record breaks close the continuation's fallible exits before the label" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: u8 };
        \\const E = error{Bad};
        \\noinline fn get(n: u8) E!Row {
        \\    if (n == 1) return error.Bad;
        \\    return .{ .n = n };
        \\}
        \\noinline fn opt(n: u8) E!?u8 {
        \\    if (n == 0) return null;
        \\    if (n == 4) return error.Bad;
        \\    if (n == 5) return 1;
        \\    return n + 1;
        \\}
        \\inline fn choose(a: bool, n: u8) E!?Row {
        \\    const response = blk: {
        \\        if (a and n != 0) { break :blk try get(n); }
        \\        const next = (try opt(n)) orelse return null;
        \\        break :blk try get(next);
        \\    };
        \\    return response;
        \\}
        \\noinline fn run(a: bool, n: u8) u8 {
        \\    const row = (choose(a, n) catch return 1) orelse return 2;
        \\    return row.n;
        \\}
        \\export fn start() u8 {
        \\    return run(false, 0) + run(true, 1) + run(false, 2) + run(true, 34) + run(false, 4) + run(false, 5);
        \\}
    , "start", 42);
}

test "a nested break snapshots a record and the final null leaves it absent" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: *const u8 };
        \\const E = error{Bad};
        \\noinline fn get(n: u8, items: []const Row) E!?[]const Row {
        \\    if (n == 0) return null;
        \\    if (n == 1) return error.Bad;
        \\    return items;
        \\}
        \\fn choose(n: u8, items: []const Row) E!?Row {
        \\    const response = blk: {
        \\        const a = try get(n, items);
        \\        if (a) |b| {
        \\            if (b.len != 0) break :blk b[0];
        \\        }
        \\        break :blk null;
        \\    };
        \\    return response;
        \\}
        \\noinline fn run(n: u8, items: []const Row) u8 {
        \\    const row = (choose(n, items) catch return 1) orelse return 2;
        \\    return row.n.*;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 30;
        \\    const items = [_]Row{.{ .n = &n }};
        \\    n += 7;
        \\    return run(0, &items) + run(1, &items) + run(2, &items) + run(2, &.{});
        \\}
    , "start", 42);
}

test "a destructured optional tuple can break null from a switch prong" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Key = union(enum) { a: u8, b: u8, none };
        \\const Row = struct { n: u8 };
        \\const E = error{Bad};
        \\noinline fn get(n: u8) E!?struct { Row, u8 } {
        \\    if (n == 0) return null;
        \\    if (n == 1) return error.Bad;
        \\    return .{ .{ .n = n }, 1 };
        \\}
        \\fn parse(n: u8) Key {
        \\    if (n == 4) return .none;
        \\    if (n == 2) return .{ .b = n };
        \\    return .{ .a = n };
        \\}
        \\noinline fn direct(n: u8) E!?Row { return .{ .n = n + 1 }; }
        \\fn choose(n: u8) E!?Row {
        \\    const response = switch (parse(n)) {
        \\        .b => |x| try direct(x),
        \\        .a => |x| blk: {
        \\            const row, const extra = try get(x) orelse break :blk null;
        \\            const next = row.n + extra;
        \\            break :blk Row{ .n = next };
        \\        },
        \\        else => null,
        \\    } orelse return null;
        \\    return response;
        \\}
        \\noinline fn run(n: u8) u8 {
        \\    const row = (choose(n) catch return 1) orelse return 2;
        \\    return row.n;
        \\}
        \\export fn start() u8 { return run(0) + run(1) + run(33) + run(2) + run(4); }
    , "start", 42);
}

test "an inline guard carries slice breaks, early returns and live assignments in split order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn pick(a: bool, n: u8) ?u8 {
        \\    var extra: u8 = 2;
        \\    const text = blk: {
        \\        if (a) {
        \\            if (n == 0) return null;
        \\            extra = 4;
        \\            if (n == 1) { break :blk "abc"; }
        \\            if (n == 2) return 0;
        \\            extra = 6;
        \\        }
        \\        if (n == 4) return null;
        \\        break :blk "hello";
        \\    };
        \\    return @as(u8, @intCast(text.len)) + extra;
        \\}
        \\noinline fn run(a: bool, n: u8) u8 { return pick(a, n) orelse 9; }
        \\export fn start() u8 {
        \\    return run(true, 0) + run(true, 1) + run(false, 1) + run(true, 2) + run(false, 4) + run(true, 3) - 1;
        \\}
    , "start", 42);
}

test "a guarded slice in a union initializer keeps the enclosing field type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { data: union(enum) { yes: struct { bytes: []const u8 }, no } };
        \\noinline fn get(n: u8) error{Bad}!?[]const u8 {
        \\    if (n == 0) return error.Bad;
        \\    if (n == 1) return null;
        \\    return "abc";
        \\}
        \\noinline fn choose(n: u8) error{Bad}!?Row {
        \\    return .{ .data = .{ .yes = .{ .bytes = (try get(n)) orelse return null } } };
        \\}
        \\fn read(n: u8) u8 {
        \\    const row = (choose(n) catch return 10) orelse return 29;
        \\    return @intCast(row.data.yes.bytes.len);
        \\}
        \\export fn start() u8 { return read(0) + read(1) + read(2); }
    , "start", 42);
}

test "an optional tuple result resolves a qualified index and a named record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ast = struct { const TokenIndex = u32; };
        \\const Loc = struct { start: usize, end: usize };
        \\noinline fn get(n: u32) ?struct { Ast.TokenIndex, Loc } {
        \\    if (n == 0) return null;
        \\    return .{ n, .{ .start = n, .end = 41 } };
        \\}
        \\noinline fn span(loc: Loc) usize { return loc.end - loc.start; }
        \\fn read(n: u32) u8 {
        \\    const token, const loc = get(n) orelse return 1;
        \\    return @intCast(span(loc) + token);
        \\}
        \\export fn start() u8 { return read(0) + read(7); }
    , "start", 42);
}

test "an inline cast addresses an imported union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const v = @import("v.zig");
        \\const Back = struct { ptr: *anyopaque, kind: enum { a, b } };
        \\fn read(p: *v.Value) u64 { return p.u64; }
        \\fn peek(p: *const v.Tag) u32 { return switch (p.*) { .n => |n| n, .none => 0 }; }
        \\fn go(b: Back) u64 {
        \\    return switch (b.kind) {
        \\        .a => blk: {
        \\            const q: *v.Value = @ptrCast(@alignCast(b.ptr));
        \\            q.* = .{ .u64 = q.u64 + 1 };
        \\            q.u64 += 1;
        \\            break :blk read(@as(*v.Value, @ptrCast(@alignCast(b.ptr))));
        \\        },
        \\        .b => peek(@as(*const v.Tag, @ptrCast(@alignCast(b.ptr)))),
        \\    };
        \\}
        \\fn slot(p: *anyopaque, k: u8) u64 { return go(.{ .ptr = p, .kind = if (k == 0) .a else .b }); }
        \\export fn start() u8 {
        \\    var x: v.Value = .{ .u64 = 30 };
        \\    var t: v.Tag = .{ .n = 10 };
        \\    return @intCast(slot(&x, 0) + slot(&t, 1));
        \\}
        },
        .{ .path = "v.zig", .bytes =
        \\pub const Value = extern union { i32: i32, u64: u64, u128: u128 };
        \\pub const Rec = extern struct { n: u32 };
        \\pub const Tag = union(enum) { n: u32, none };
        },
    }, "start", 42);
}

test "copying a record preserves fields around a captured pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { n: u32 };
        \\fn Value(comptime V: type) type { return extern struct { raw: V }; }
        \\const T = struct { a: u32, head: Value(?*Node), b: u32 };
        \\fn copy(p: *T, q: *const T) void { p.* = q.*; }
        \\export fn start() u8 {
        \\    var t: T = undefined;
        \\    var u: T = undefined;
        \\    t.a = 20;
        \\    t.b = 22;
        \\    copy(&u, &t);
        \\    t.a = 0;
        \\    return @intCast(u.a + u.b);
        \\}
    , "start", 42);
}

test "a slice field stores optional records through its owner" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Task = struct { cb: u32, set: u32 = 0, result: ?u32 = null };
        \\const Holder = struct { items: []?Task };
        \\const Outer = struct {
        \\    slots: Holder,
        \\    fn put(self: *Outer, i: usize, t: Task) void { self.slots.items[i] = t; }
        \\    fn clear(self: *Outer, i: usize) void { self.slots.items[i] = null; }
        \\    fn copy(self: *Outer, a: usize, b: usize) void { self.slots.items[a] = self.slots.items[b]; }
        \\};
        \\export fn start() u8 {
        \\    var mem: [3]?Task = .{ null, null, null };
        \\    var o: Outer = .{ .slots = .{ .items = &mem } };
        \\    o.put(1, .{ .cb = 20, .result = 5 });
        \\    o.put(2, .{ .cb = 9 });
        \\    o.copy(0, 1);
        \\    o.clear(1);
        \\    o.slots.items[2] = .{ .cb = 8, .set = 9 };
        \\    if (mem[1] != null) return 1;
        \\    const a = mem[0] orelse return 2;
        \\    const b = mem[2] orelse return 3;
        \\    if (b.result != null) return 4;
        \\    return @intCast(a.cb + (a.result orelse 0) + b.cb + b.set);
        \\}
    , "start", 42);
}

test "slice parameters store optional records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Task = struct { cb: u32, set: u32 = 0, result: ?u32 = null };
        \\fn put(s: []?Task, i: usize, t: Task) void { s[i] = t; }
        \\fn clear(s: []?Task, i: usize) void { s[i] = null; }
        \\fn sum(s: []const ?Task) u32 { var n: u32 = 0; for (s) |t| { if (t) |x| n += x.cb + x.set + (x.result orelse 0) else n += 1; } return n; }
        \\export fn start() u8 {
        \\    var a: [3]?Task = .{ null, null, null };
        \\    if (sum(&a) != 3) return 1;
        \\    put(&a, 1, .{ .cb = 20, .result = 5 });
        \\    put(&a, 2, .{ .cb = 9, .set = 7 });
        \\    if (sum(&a) != 42) return 2;
        \\    clear(&a, 2);
        \\    if (sum(&a) != 27) return 3;
        \\    put(&a, 0, .{ .cb = 16 });
        \\    return @intCast(sum(&a));
        \\}
    , "start", 42);
}

test "a list of optional records returns element addresses" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Task = struct { cb: u32, set: u32 = 0, result: ?u32 = null };
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        const Self = @This();
        \\        fn one(self: *Self) *T { self.items.len += 1; return &self.items[self.items.len - 1]; }
        \\        fn append(self: *Self, item: T) void { const p = self.one(); p.* = item; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var mem: [3]?Task = .{ null, null, null };
        \\    const m: []?Task = &mem;
        \\    var l: List(?Task) = .{ .items = m[0..0] };
        \\    l.append(null);
        \\    l.append(.{ .cb = 20, .result = 5 });
        \\    const t: Task = .{ .cb = 17 };
        \\    l.append(t);
        \\    if (l.items.len != 3 or l.items[0] != null) return 1;
        \\    return @intCast(l.items[1].?.cb + l.items[1].?.result.? + l.items[2].?.cb);
        \\}
    , "start", 42);
}

test "a store through an unwrapped pointer evaluates it once, first" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Store = struct { gen: u64, n: u8 };
        \\const H = struct { store: ?*Store };
        \\var count: u8 = 0;
        \\var picks: u8 = 0;
        \\fn next() u8 { count += 1; return 30 + count; }
        \\fn pick(h: *H) ?*Store { picks += 1; return h.store; }
        \\fn set(h: *H) void { (h.store orelse return).n = next(); }
        \\fn set2(h: *H) void { (pick(h) orelse return).n += next(); }
        \\export fn start() u8 {
        \\    var h: H = .{ .store = null };
        \\    set(&h);
        \\    if (count != 0) return 1;
        \\    var a: Store = .{ .gen = 1, .n = 0 };
        \\    h.store = &a;
        \\    set(&h);
        \\    if (a.n != 31 or count != 1) return 2;
        \\    a.n = 8;
        \\    set2(&h);
        \\    if (picks != 1 or count != 2) return 3;
        \\    return a.n + 2;
        \\}
    , "start", 42);
}

test "a member of an unwrapped pointer field follows the pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { gen: u64, n: u8, fn read(s: *const S) u8 { return s.n; } };
        \\const H = struct { s: ?*S, list: ?[]u8 };
        \\fn read(h: *H) u8 { return (h.s orelse return 1).read(); }
        \\fn at(h: *H) *u8 { return &(h.s orelse unreachable).n; }
        \\fn item(h: *H) u8 { return (h.list orelse return 3)[1]; }
        \\export fn start() u8 {
        \\    var l: [2]u8 = .{ 1, 2 };
        \\    var a: S = .{ .gen = 1, .n = 5 };
        \\    var h: H = .{ .s = null, .list = null };
        \\    if (read(&h) != 1 or item(&h) != 3) return 9;
        \\    h = .{ .s = &a, .list = &l };
        \\    at(&h).* += 35;
        \\    return read(&h) + item(&h);
        \\}
    , "start", 42);
}

test "nested member access unwraps each pointer once" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Store = struct { gen: u64, next: ?*Store, n: u8 };
        \\const Handle = struct { store: ?*Store };
        \\fn get(h: *Handle) u8 { return (h.store orelse return 1).n; }
        \\fn deep(h: *Handle) ?u8 { return ((h.store orelse return null).next orelse return 9).n; }
        \\fn set(h: *Handle, v: u8) void { (h.store orelse return).n += v - 5; }
        \\export fn start() u8 {
        \\    var h: Handle = .{ .store = null };
        \\    if (get(&h) != 1 or deep(&h) != null) return 2;
        \\    var b: Store = .{ .gen = 1, .next = null, .n = 20 };
        \\    var a: Store = .{ .gen = 1, .next = &b, .n = 5 };
        \\    h.store = &a;
        \\    set(&h, 22);
        \\    return get(&h) + (deep(&h) orelse 0);
        \\}
    , "start", 42);
}

test "the address of an unwrapped pointer is not the pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.UnsupportedCondition, s.beginFiles(&.{.{ .path = "root.zig", .bytes =
        \\const Store = struct { gen: u64, n: u8 };
        \\fn get(s: ?*Store) u8 { const q: *Store = &(s orelse return 1); return q.n; }
        \\export fn start() u8 { var a: Store = .{ .gen = 1, .n = 42 }; return get(&a); }
    }}, "start"));
}

test "a callee replaces an optional slice of records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u32, m: u64 };
        \\fn set(p: *?[]R, v: []R) void { p.* = v; }
        \\export fn start() u8 { var a: [2]R = .{ .{ .n = 20, .m = 1 }, .{ .n = 22, .m = 2 } }; var o: ?[]R = null; set(&o, &a); const s = o orelse return 1; return @intCast(s[0].n + s[1].n); }
    , "start", 42);
}

test "a callee replaces an optional slice of extern unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = extern union { n: u32, m: u64 };
        \\fn set(p: *?[]Value, v: []Value) void { p.* = v; }
        \\fn sum(p: *const ?[]Value) u32 { var t: u32 = 0; if (p.*) |s| for (s) |v| { t += v.n; }; return t; }
        \\export fn start() u8 {
        \\    var a: [2]Value = .{ .{ .n = 20 }, .{ .n = 22 } };
        \\    var o: ?[]Value = null;
        \\    if (sum(&o) != 0) return 1;
        \\    set(&o, &a);
        \\    return @intCast(sum(&o));
        \\}
    , "start", 42);
}

test "a callee replaces an optional slice of tagged unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { n: u32, m: u64 };
        \\fn set(p: *?[]Value, v: []Value) void { p.* = v; }
        \\export fn start() u8 {
        \\    var a: [2]Value = .{ .{ .n = 20 }, .{ .m = 22 } };
        \\    var o: ?[]Value = null;
        \\    set(&o, &a);
        \\    const s = o orelse return 1;
        \\    return @intCast(s[0].n + s[1].m);
        \\}
    , "start", 42);
}

test "an extern struct lays out an array of function pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = extern struct {
        \\    n: u32,
        \\    fns: [2]*const fn (r: *R, x: u64) callconv(.c) u64,
        \\    tail: u32,
        \\};
        \\const O = struct { r: R, count: u32, name: []const u8 };
        \\fn get(p: *anyopaque) ?*O { return @ptrCast(@alignCast(p)); }
        \\export fn start() u8 {
        \\    if (@offsetOf(R, "tail") != 24 or @sizeOf(R) != 32) return 2;
        \\    var o: O = undefined;
        \\    o.count = 40;
        \\    o.r.tail = 2;
        \\    const p = get(&o) orelse return 1;
        \\    return @intCast(p.count + p.r.tail);
        \\}
    , "start", 42);
}

test "an extern struct lays out pointers to generic types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(T: type) type { return extern struct { v: T }; }
        \\const R = extern struct { n: u32, one: *const Box(u32), two: ?*Box(u8) = null, tail: u32 };
        \\const O = struct { r: R, count: u32, name: []const u8 };
        \\fn get(p: *anyopaque) ?*O { return @ptrCast(@alignCast(p)); }
        \\export fn start() u8 {
        \\    if (@offsetOf(R, "tail") != 24 or @sizeOf(R) != 32) return 3;
        \\    var o: O = undefined;
        \\    o.count = 42;
        \\    return @intCast(get(&o).?.count);
        \\}
    , "start", 42);
}

test "a file constant takes an offset past a function pointer array" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = extern struct { a: u64, fns: [2]*const fn (r: *R, x: u64) callconv(.c) u64, n: u32 };
        \\const n_off: u12 = @offsetOf(R, "n");
        \\export fn start() u8 { return n_off + 18; }
    , "start", 42);
}

test "an aligned opaque pointer returns as an optional record pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const J = struct { x: u32, next: ?*J, list: []const u8 };
        \\const H = struct { jit: ?*anyopaque };
        \\const S = struct { handle: *H,
        \\    fn get(self: *S) ?*J { const jp = self.handle.jit orelse return null; return @ptrCast(@alignCast(jp)); }
        \\};
        \\export fn start() u8 {
        \\    var j: J = .{ .x = 42, .next = null, .list = "" };
        \\    var h: H = .{ .jit = null };
        \\    var s: S = .{ .handle = &h };
        \\    if (s.get() != null) return 1;
        \\    h.jit = &j;
        \\    const p = s.get() orelse return 2;
        \\    if (p != &j) return 3;
        \\    return @intCast(p.x);
        \\}
    , "start", 42);
}

test "opaque pointers cast to optional pointers of both qualifiers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const J = struct { x: u32, next: ?*J, list: []const u8 };
        \\fn get(p: *anyopaque) ?*J { return @ptrCast(@alignCast(p)); }
        \\fn getc(p: *const anyopaque) ?*const J { return @ptrCast(@alignCast(p)); }
        \\export fn start() u8 {
        \\    var j: J = .{ .x = 20, .next = null, .list = "ab" };
        \\    const p = get(&j) orelse return 1;
        \\    p.x += 20;
        \\    const q = getc(&j) orelse return 2;
        \\    return @intCast(q.x + q.list.len);
        \\}
    , "start", 42);
}

test "a capturing switch initializes a record holding a pointer to its union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = union(enum) { n: u8, variant: Variant, option: ?*const V, result: Res, other: void,
        \\    const Variant = struct { case: u32, payload: ?*const V };
        \\    const Res = struct { is_ok: bool, payload: ?*const V };
        \\};
        \\fn get(v: V) error{Bad}!u32 {
        \\    const cv: V.Variant = switch (v) {
        \\        .variant => |vv| vv,
        \\        .option => |opt| .{ .case = if (opt == null) 0 else 1, .payload = opt },
        \\        .result => |r| .{ .case = if (r.is_ok) 0 else 1, .payload = r.payload },
        \\        else => return error.Bad,
        \\    };
        \\    const p = cv.payload orelse return cv.case;
        \\    return cv.case * 10 + p.n;
        \\}
        \\fn check(v: V, want: u32) bool { return (get(v) catch 99) == want; }
        \\export fn start() u8 {
        \\    var n: V = .{ .n = 12 };
        \\    if (!check(n, 99)) return 4;
        \\    var v: V = .{ .option = &n };
        \\    _ = &v;
        \\    _ = &n;
        \\    if (!check(v, 22)) return 1;
        \\    v = .{ .option = null };
        \\    if (!check(v, 0)) return 2;
        \\    v = .{ .result = .{ .is_ok = false, .payload = null } };
        \\    if (!check(v, 1)) return 3;
        \\    v = .{ .variant = .{ .case = 3, .payload = &n } };
        \\    return @intCast(get(v) catch 5);
        \\}
    , "start", 42);
}

test "a known switch into a record returns from its else prong" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = union(enum) { n: u8, variant: Variant, option: ?*const V, result: Res, other: void,
        \\    const Variant = struct { case: u32, payload: ?*const V };
        \\    const Res = struct { is_ok: bool, payload: ?*const V };
        \\};
        \\fn get(v: V) error{Bad}!u32 {
        \\    const cv: V.Variant = switch (v) {
        \\        .variant => |vv| vv,
        \\        .option => |opt| .{ .case = if (opt == null) 0 else 1, .payload = opt },
        \\        .result => |r| .{ .case = if (r.is_ok) 0 else 1, .payload = r.payload },
        \\        else => return error.Bad,
        \\    };
        \\    const p = cv.payload orelse return cv.case;
        \\    return cv.case * 10 + p.n;
        \\}
        \\export fn start() u8 {
        \\    const n: V = .{ .n = 12 };
        \\    if ((get(.{ .option = null }) catch 99) != 0) return 1;
        \\    if ((get(.{ .option = &n }) catch 99) != 22) return 2;
        \\    if ((get(.{ .result = .{ .is_ok = true, .payload = &n } }) catch 99) != 12) return 3;
        \\    if ((get(.{ .result = .{ .is_ok = false, .payload = null } }) catch 99) != 1) return 4;
        \\    if (get(.other)) |_| return 5 else |_| {}
        \\    return @intCast(get(.{ .variant = .{ .case = 3, .payload = &n } }) catch 6);
        \\}
    , "start", 42);
}

test "a captured optional pointer loads the enclosing union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = union(enum) { n: u8, option: ?*V, other: void };
        \\fn conv(v: V) u32 {
        \\    return switch (v) { .n => |n| n, .other => 3, .option => |opt| if (opt) |p| 10 + conv(p.*) else 1 };
        \\}
        \\export fn start() u8 { var n: V = .{ .n = 32 }; if (conv(.{ .option = null }) != 1) return 1; return @intCast(conv(.{ .option = &n })); }
    , "start", 42);
}

test "a fallible union conversion joins null in an optional field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = struct { a: u32, b: u32 };
        \\const U = union(enum) { n: u8, pair: P, other: void };
        \\const Row = struct { a: u8, payload: ?U, z: u8 };
        \\fn convert(n: u8) error{Bad}!U { if (n == 0) return error.Bad; if (n == 1) return .{ .pair = .{ .a = 3, .b = 4 } }; return .{ .n = n }; }
        \\inline fn build(c: ?u8) error{Bad}!Row { return .{ .a = 1, .payload = if (c) |p| try convert(p) else null, .z = 9 }; }
        \\fn check(c: ?u8) u8 {
        \\    const row = build(c) catch return 100;
        \\    if (row.a != 1 or row.z != 9) return 200;
        \\    const u = row.payload orelse return 50;
        \\    return switch (u) { .n => |v| v, .pair => |p| @intCast(p.a + p.b), .other => 0 };
        \\}
        \\export fn start() u8 {
        \\    if (check(null) != 50) return 1;
        \\    if (check(0) != 100) return 2;
        \\    if (check(1) != 7) return 3;
        \\    return check(42);
        \\}
    , "start", 42);
}

test "slice elements store an optional union borrowing caller memory" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = union(enum) { n: u8, variant: []const Case, other: void };
        \\const Case = struct { name: []const u8, payload: ?T };
        \\fn conv(n: u8) error{Bad}!T { if (n == 0) return error.Bad; return .{ .n = n }; }
        \\fn build(cases: []Case, n: u8) error{Bad}!T {
        \\    cases[0] = .{ .name = "none", .payload = null };
        \\    cases[1] = .{ .name = "some", .payload = try conv(n) };
        \\    return .{ .variant = cases };
        \\}
        \\export fn start() u8 {
        \\    var cases: [2]Case = undefined;
        \\    const t = build(&cases, 34) catch return 1;
        \\    if (cases[0].payload != null) return 3;
        \\    const got = cases[1].payload orelse return 4;
        \\    if (build(&cases, 0)) |_| return 2 else |_| {}
        \\    return switch (t) { .variant => |v| got.n + @as(u8, @intCast(v[0].name.len + v[1].name.len)), else => 5 };
        \\}
    , "start", 42);
}

test "store an unwrapped record with a caller-owned slice through a pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn first(items: []const api.Info.Ref) ?api.Info.Ref {
        \\    if (items.len == 0) return null;
        \\    return items[0];
        \\}
        \\const Binding = struct {
        \\    ref: ?api.Info.Ref = null,
        \\    fn set(self: *Binding, items: []const api.Info.Ref) void {
        \\        const ref = first(items) orelse return;
        \\        self.ref = ref;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var b = Binding{};
        \\    b.set(&.{.{ .n = 40, .name = "ab" }});
        \\    const ref = b.ref orelse return 1;
        \\    return @intCast(ref.n + ref.name.len);
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub const Info = struct { pub const Ref = struct { n: u32, name: []const u8 }; };" },
    }, "start", 42);
}

test "a local method reads an optional slice of imported unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn run(items: []const api.Item) u8 {
        \\    const View = struct {
        \\        slice: ?[]const api.Item,
        \\        fn read(s: *@This()) u8 { return if (s.slice) |v| @intCast(v.len) else 40; }
        \\    };
        \\    var view: View = .{ .slice = if (items.len == 0) null else items };
        \\    return view.read();
        \\}
        \\export fn start() u8 { return run(&.{}) + run(&.{ .other, .other }); }
        },
        .{ .path = "api.zig", .bytes = "pub const Item = union(enum) { n: u8, other: void };" },
    }, "start", 42);
}

test "slice parameters accept optional records from another file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const m = @import("def.zig");
        \\fn count(a: []const ?m.Def) u8 { return @intCast(a.len + 42); }
        \\export fn start() u8 { return count(&.{}); }
        },
        .{ .path = "def.zig", .bytes = "pub const Def = struct { fields: []const u8 };" },
    }, "start", 42);
}

test "optional slice layouts follow a nested union payload across files" {
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_][:0]const u8{ "pub const Payload = enum { small, big };", "pub const Payload = enum(u64) { small, big };", "pub const Payload = u64;" }) |source| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes =
            \\const m = @import("def.zig");
            \\fn count(a: []const ?m.Def) u8 { return @intCast(a.len + 42); }
            \\export fn start() u8 { return count(&.{}); }
            },
            .{ .path = "def.zig", .bytes =
            \\const Storage = union(enum) { val: @import("payload.zig").Payload, small: u8 };
            \\const Field = struct { storage: Storage, mutable: bool };
            \\pub const Def = struct { element: Field };
            },
            .{ .path = "payload.zig", .bytes = source },
        }, "start", 42);
    }
}

test "guarded breaks assign null or a fallible slice to an optional field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { bytes: ?[]const u8 };
        \\fn get(n: u8) ![]const u8 { if (n == 2) return error.Bad; return "!x"; }
        \\fn pick(n: u8) !u8 {
        \\    var r: R = .{ .bytes = null };
        \\    r.bytes = blk: {
        \\        if (n == 0) break :blk null;
        \\        const x = n;
        \\        break :blk try get(x);
        \\    };
        \\    const b = r.bytes orelse return 3;
        \\    return b[0] + @as(u8, @intCast(b.len));
        \\}
        \\export fn start() u8 { return (pick(0) catch 0) + (pick(1) catch 0) + (pick(2) catch 4); }
    , "start", 42);
}

test "optional many-pointer casts preserve null and alias opaque storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn unwrap(p: ?*anyopaque) ?[*]u8 {
        \\    const q = p orelse return null;
        \\    return @ptrCast(q);
        \\}
        \\fn convert(p: ?*anyopaque) ?[*]u8 { return @ptrCast(p); }
        \\export fn start() u8 {
        \\    var n: u8 = 39;
        \\    const p = unwrap(&n) orelse return 1;
        \\    const q = convert(&n) orelse return 2;
        \\    if (convert(null) != null) return 3;
        \\    p[0] += 2;
        \\    return q[0];
        \\}
    , "start", 41);
}

test "a nullable factory pointer loaded through a receiver retains its methods" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        fn get(self: *const @This()) T { return self.raw; }
        \\    };
        \\}
        \\const Holder = struct {
        \\    cell: ?*Cell(u32) = null,
        \\    fn read(self: *Holder) u32 {
        \\        if (self.cell) |cell| return cell.get();
        \\        return 1;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var cell: Cell(u32) = .{ .raw = 41 };
        \\    var full = Holder{ .cell = &cell };
        \\    var empty = Holder{};
        \\    return @intCast(full.read() + empty.read());
        \\}
    , "start", 42);
}

test "capture an optional record through an intermediate pointer field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Sub = struct { n: u32 };
        \\const Item = struct { sub: Sub, buf: []u8 = &.{} };
        \\const Holder = struct { item: ?Item = null };
        \\const Root = struct { handle: *Holder };
        \\fn read(root: *Root) u32 {
        \\    const maybe: ?*const Item = if (root.handle.item) |*t| t else null;
        \\    const v = maybe orelse return 2;
        \\    return v.sub.n;
        \\}
        \\export fn start() u8 {
        \\    var holder: Holder = .{};
        \\    var root: Root = .{ .handle = &holder };
        \\    if (read(&root) != 2) return 1;
        \\    holder.item = .{ .sub = .{ .n = 42 } };
        \\    return @intCast(read(&root));
        \\}
    , "start", 42);
}

test "aligned generic slice of optional tagged unions keeps its stride through a record field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { a: *u32, b: []const u32 };
        \\const Table = struct { slots: []?Item };
        \\fn alignment(memory: anytype) usize {
        \\    return @alignOf(@typeInfo(@TypeOf(memory)).pointer.child);
        \\}
        \\fn view(comptime T: type, bytes: [*]align(8) u8, n: usize) error{Bad}![]align(@alignOf(T)) T {
        \\    if (n == 0) return error.Bad;
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(bytes);
        \\    return ptr[0..n];
        \\}
        \\export fn start() u8 {
        \\    var data: [96]u8 align(8) = undefined;
        \\    data[24] = 1;
        \\    data[88] = 1;
        \\    const slots = view(?Item, &data, 3) catch return 1;
        \\    const t: Table = .{ .slots = slots };
        \\    if (alignment(t.slots) != 8) return 3;
        \\    @memset(t.slots, null);
        \\    if (t.slots[0] != null or t.slots[2] != null) return 2;
        \\    return @intCast(t.slots.len + 39);
        \\}
    , "start", 42);
}

test "labeled switch arms initialize optional union elements through a slice field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Choice = union(enum) { a: u8, b: u8 };
        \\const Item = union(enum) { x: u32, y: u32 };
        \\const Table = struct { slots: []?Item };
        \\fn view(comptime T: type, bytes: [*]align(8) u8, n: usize) error{Bad}![]align(@alignOf(T)) T {
        \\    if (n == 0) return error.Bad;
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(bytes);
        \\    return ptr[0..n];
        \\}
        \\fn fill(choices: []const Choice) u8 {
        \\    var data: [36]u8 align(8) = undefined;
        \\    const slots = view(?Item, &data, 3) catch return 1;
        \\    const t: Table = .{ .slots = slots };
        \\    @memset(t.slots, null);
        \\    for (choices, 0..) |ci, i| {
        \\        t.slots[i] = switch (ci) {
        \\            .a => |n| blk: { const k = n + 2; break :blk .{ .x = k }; },
        \\            .b => |n| blk: { const k = n - 2; break :blk .{ .y = k }; },
        \\        };
        \\    }
        \\    if (t.slots[2] != null) return 2;
        \\    return @intCast(t.slots[0].?.x + t.slots[1].?.y);
        \\}
        \\export fn start() u8 {
        \\    const choices = [_]Choice{ .{ .a = 11 }, .{ .b = 31 } };
        \\    return fill(&choices);
        \\}
    , "start", 42);
}

test "assign a record field from a loop over optional tagged values" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Loc = struct { x: u32 };
        \\const Token = union(enum) { skip, tag: Loc };
        \\const It = struct {
        \\    n: u32 = 0, name: Loc = undefined,
        \\    fn next(it: *It) ?Token {
        \\        it.n += 1;
        \\        if (it.n == 1) return .skip;
        \\        if (it.n == 2) return .{ .tag = .{ .x = 42 } };
        \\        return null;
        \\    }
        \\};
        \\fn make() It {
        \\    var it: It = .{};
        \\    it.name = while (it.next()) |tok| {
        \\        if (tok == .tag) break tok.tag;
        \\    } else unreachable;
        \\    return it;
        \\}
        \\export fn start() u32 { return make().name.x; }
    , "start", 42);
}

test "an optional tuple snapshots its imported record and integer on assignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Loc = @import("loc.zig").Loc;
        \\fn read(n: usize) usize {
        \\    var min: ?struct { Loc, usize } = null;
        \\    var i: usize = 0;
        \\    while (i < n) : (i += 1) {
        \\        const loc: Loc = .{ .start = i, .end = i + 38 };
        \\        min = .{ loc, n };
        \\    }
        \\    if (min) |m| return m[0].end + m[1];
        \\    return 1;
        \\}
        \\export fn start() usize { return read(0) + read(2); }
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "loc.zig", .bytes = "pub const Loc = struct { start: usize, end: usize };" },
    }, "start", 42);
}

test "enum breaks after an orelse join before the absent edge" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Value = struct { n: u32 };
        \\const Attr = struct { value: ?Value };
        \\fn select(input: ?Attr) u32 {
        \\    var attrs: [2]?Attr = @splat(null);
        \\    attrs[1] = input;
        \\    const kind: enum { js, module, mime } = if (attrs[1]) |attr| blk: {
        \\        const v = attr.value orelse break :blk .js;
        \\        const n = v.n;
        \\        if (n == 1) { break :blk .module; }
        \\        if (n == 2) { break :blk .mime; }
        \\        if (n == 5) return 2;
        \\        break :blk .mime;
        \\    } else .js;
        \\    return switch (kind) { .js => 1, .module => 10, .mime => 30 };
        \\}
        \\export fn missing() u32 { return select(null) + select(.{ .value = null }); }
        \\export fn present() u32 {
        \\    return select(.{ .value = .{ .n = 5 } }) + select(.{ .value = .{ .n = 1 } }) + select(.{ .value = .{ .n = 3 } });
        \\}
    ;
    try tests.checkSource(&s, source, "missing", 2);
    try tests.checkSource(&s, source, "present", 42);
}

test "an orelse break runs its try instead of the trailing switch" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { a, b };
        \\const Match = union(enum) { none, list: u8, other };
        \\const Attr = struct { value: ?u8 };
        \\fn get(i: u8) ?Attr {
        \\    if (i == 0) return null;
        \\    return .{ .value = if (i == 1 or i == 5) null else i };
        \\}
        \\fn match(i: u8) !Match {
        \\    if (i == 3) return .none;
        \\    return .{ .list = 1 };
        \\}
        \\fn warn(i: u8) !void { if (i == 5 or i == 2) return error.Oops; }
        \\fn read(i: u8) !u8 {
        \\    const kind: Kind = if (get(i)) |attr| blk: {
        \\        const v = attr.value orelse { try warn(i); break :blk .a; };
        \\        const m = try match(v);
        \\        switch (m) {
        \\            .none => return 9,
        \\            .list => |n| break :blk @fromBackingInt(@intCast(n)),
        \\            else => unreachable,
        \\        }
        \\    } else .a;
        \\    return if (kind == .a) 1 else 42;
        \\}
        \\export fn start() u32 {
        \\    if ((read(5) catch 17) != 17 or (read(1) catch 0) != 1 or (read(3) catch 0) != 9) return 0;
        \\    return read(2) catch 0;
        \\}
    , "start", 42);
}

test "nested while captures can break a slice out past returning else arms" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(i: u8) ?[]const u8 {
        \\    if (i == 0) return null;
        \\    return "a*";
        \\}
        \\fn read(i: u8) ?u8 {
        \\    const cls = blk: {
        \\        while (get(i)) |a| {
        \\            if (a.len > 0) {
        \\                while (get(i - 1)) |b| {
        \\                    if (i == 3) return null;
        \\                    if (i == 2) break :blk b;
        \\                } else return null;
        \\            }
        \\        } else return null;
        \\    };
        \\    return cls[1];
        \\}
        \\export fn start() u32 {
        \\    if (read(0) != null or read(1) != null or read(3) != null) return 1;
        \\    return read(2).?;
        \\}
    , "start", 42);
}

test "returning an optional record field copies only a present payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: u32 };
        \\const Cursor = struct { cur: ?Row };
        \\fn get(c: *Cursor) ?Row { return c.cur; }
        \\export fn start() u32 {
        \\    var c: Cursor = .{ .cur = null };
        \\    if (get(&c) != null) return 1;
        \\    c.cur = .{ .n = 42 };
        \\    const x = get(&c).?;
        \\    c.cur.?.n = 1;
        \\    return x.n;
        \\}
    , "start", 42);
}

test "a labeled null fallback runs only on optional record loop exhaustion" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { v: u8 };
        \\fn get(i: u8) ?Row { if (i == 0) return null; return .{ .v = i }; }
        \\fn read(i: u8, out: *u8) ?Row {
        \\    return while (get(i)) |r| {
        \\        out.* = 10;
        \\        break r;
        \\    } else blk: {
        \\        out.* = 20;
        \\        break :blk null;
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    const row = read(42, &n).?;
        \\    if (n != 10 or read(0, &n) != null or n != 20) return 1;
        \\    return row.v;
        \\}
    , "start", 42);
}

test "a pointer to an optional record shares the caller's presence and payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Loc = struct { start: u32, end: u32 };
        \\fn update(p: *?Loc, x: Loc) u32 {
        \\    if (p.*) |fd| return fd.end;
        \\    p.* = x;
        \\    return 0;
        \\}
        \\export fn start() u32 {
        \\    var first: ?Loc = null;
        \\    if (update(&first, .{.start=2,.end=42}) != 0) return 1;
        \\    return update(&first, .{.start=3,.end=7});
        \\}
    , "start", 42);
}

test "local optional record arrays clear all slots and store an imported payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Loc = @import("loc.zig").Loc;
        \\export fn start() u32 {
        \\    var buf: [3]?Loc = undefined;
        \\    @memset(&buf, null);
        \\    buf[1] = .{ .start = 4, .end = 42 };
        \\    if (buf[2] != null) return 0;
        \\    return buf[1].?.end;
        \\}
        },
        .{ .path = "loc.zig", .bytes = "pub const Loc = struct { start: u32, end: u32 };" },
    }, "start", 42);
}

test "an optional field copies the nested slice in a successful try result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const List = struct { items: []const u8 };
        \\const Tree = struct { list: List };
        \\const Doc = struct { tree: ?Tree = null };
        \\fn make(v: []const u8) error{Bad}!Tree {
        \\    if (v.len == 0) return error.Bad;
        \\    return .{ .list = .{ .items = v } };
        \\}
        \\fn read(v: []const u8) !u8 {
        \\    var d: Doc = .{};
        \\    const tree = try make(v);
        \\    d.tree = tree;
        \\    if (d.tree) |t| return t.list.items[0];
        \\    return 0;
        \\}
        \\export fn start() u8 { return read("*") catch 1; }
    , "start", 42);
}

test "optional factory fields capture the payload by value before a later store" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Payload = struct { n: u8 };
        \\const Box = struct { item: ?lib.Wrap(Payload) };
        \\fn take(b: *Box) u8 {
        \\    if (b.item) |v| {
        \\        b.item = lib.Wrap(Payload){ .data = .{ .n = 5 } };
        \\        return v.read();
        \\    }
        \\    return 1;
        \\}
        \\export fn start() u8 {
        \\    var b: Box = undefined;
        \\    b.item = lib.Wrap(Payload){ .data = .{ .n = 41 } };
        \\    const n = take(&b);
        \\    b.item = null;
        \\    return n + take(&b);
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\pub fn Wrap(comptime T: type) type {
        \\    return struct { data: T, pub fn read(self: @This()) u8 { return self.data.n; } };
        \\}
        },
    }, "start", 42);
}

test "an imported union result initializes an optional payload field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("rpc.zig");
        \\fn pick(id: lib.ID) lib.ID { return id; }
        \\fn send(id: lib.ID) u8 {
        \\    const r: lib.Rpc = .{ .response = .{ .id = pick(id), .n = 3 } };
        \\    if (r.response.id) |v| return @intCast(v.int);
        \\    return 1;
        \\}
        \\export fn start() u8 { return send(.{ .int = 42 }); }
        },
        .{ .path = "rpc.zig", .bytes =
        \\pub const ID = @import("id.zig").ID;
        \\pub const Rpc = union(enum) { response: Response, none, pub const Response = struct { id: ?ID, n: u8 }; };
        },
        .{ .path = "id.zig", .bytes = "pub const ID = union(enum) { int: i64, string: []const u8 };" },
    }, "start", 42);
}

test "a fallible optional slice retains a nonzero sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\    if (!v) return null;
        \\    const bytes = "*\n";
        \\    return bytes[0..1 :'\n'];
        \\}
        \\export fn start() u8 {
        \\    if ((get(false) catch return 1) != null) return 2;
        \\    const line = (get(true) catch return 3) orelse return 4;
        \\    if (line[line.len] != '\n') return 5;
        \\    return line[0];
        \\}
    ;
    try tests.checkSource(&s, "fn get(v: bool) error{Bad}!?[:'\\n']const u8 {\n" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile("fn get(v: bool) error{Bad}!?[:7]const u8 {\n" ++ body, "start"));
}

test "an anonymous union payload lends an optional record containing a slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { bytes: []const u8, n: u8 };
        \\const K = union(enum) { a: struct { value: ?R }, b };
        \\fn touch(k: *K) u8 {
        \\    switch (k.*) {
        \\        .a => |*a| if (a.value) |*r| {
        \\            r.n += 1;
        \\            return r.n + r.bytes[0];
        \\        },
        \\        .b => {},
        \\    }
        \\    return 2;
        \\}
        \\export fn start() u8 {
        \\    var k: K = .{ .a = .{ .value = .{ .bytes = "!", .n = 6 } } };
        \\    var z: K = .{ .a = .{ .value = null } };
        \\    if (touch(&k) != 40) return 1;
        \\    return touch(&k) + touch(&z) - 1;
        \\}
    , "start", 42);
}

test "optional capture initializes a contextual optional record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { name: []const u8, args: ?[]const u8 };
        \\fn run(input: ?[]const u8, args: ?[]const u8) u8 {
        \\    const pair: ?Pair = if (input) |name| .{ .name = name, .args = args } else null;
        \\    const item = pair orelse return 0;
        \\    return item.name[0];
        \\}
        \\export fn start() u8 { if (run(null, null) != 0) return 1; return run("*", null); }
    , "start", 42);
}

test "conditional union initializer supplies the optional pointer type to ptrFromInt" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Val = extern struct { of: extern union { num: u64, ptr: ?*anyopaque } };
        \\fn make(n: usize) Val { return .{ .of = .{ .ptr = if (n == 0) null else @ptrFromInt(n) } }; }
        \\export fn start() u8 {
        \\    if (make(0).of.ptr != null) return 1;
        \\    return @intCast(make(42).of.num);
        \\}
    , "start", 42);
}

test "a forwarded optional mutable slice uses the tagged union stride" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { small, large };
        \\const Result = union(Kind) { small: u32, large: u64 };
        \\fn write(out: ?[]Result) usize {
        \\    if (out) |items| {
        \\        items[1] = .{ .small = 40 };
        \\        return items.len;
        \\    }
        \\    return 0;
        \\}
        \\fn forward(dst: ?[]Result) usize { return write(dst); }
        \\export fn start() u8 {
        \\    var x: [2]Result = undefined;
        \\    if (forward(null) != 0) return 1;
        \\    const n = forward(&x);
        \\    return @intCast(x[1].small + n);
        \\}
    , "start", 42);
}

test "nullable output pointer writes an optional tagged union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Result = union(enum) { x: u32, y: u64 };
        \\fn make(n: u32) Result { return .{ .x = n }; }
        \\fn set(out: ?*?Result, n: u32) bool {
        \\    if (out) |p| {
        \\        if (n == 0) p.* = null else p.* = make(n);
        \\        return true;
        \\    }
        \\    return false;
        \\}
        \\fn forward(out: ?*?Result, n: u32) bool { return set(out, n); }
        \\export fn start() u8 {
        \\    var x: ?Result = null;
        \\    if (forward(null, 23)) return 1;
        \\    if (!forward(&x, 42)) return 2;
        \\    const before = x orelse return 3;
        \\    if (!forward(&x, 7) or x.?.x != 7) return 4;
        \\    if (!forward(&x, 0) or x != null) return 5;
        \\    return @intCast(before.x);
        \\}
    , "start", 42);
}

test "a mutable optional factory instance starts absent" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = opaque {};
        \\fn Slot(T: type) type { return struct { state: ?*State, value: T }; }
        \\export fn start() u8 {
        \\    var slot: ?Slot(void) = null;
        \\    if (slot) |*v| { _ = v; return 1; }
        \\    return 42;
        \\}
    , "start", 42);
}

test "assign a captured pointer to an optional factory pointer field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn List(comptime T: type) type { return struct { item: T }; }
        \\const Box = struct { buf: ?*List(u8) = null };
        \\fn run(buf: ?*List(u8)) u8 {
        \\    var box: Box = .{};
        \\    if (buf) |b| box.buf = b;
        \\    if (box.buf == null) return 1;
        \\    return if (box.buf) |b| b.item else 2;
        \\}
        \\export fn start() u8 {
        \\    var list: List(u8) = .{ .item = 41 };
        \\    return run(&list) + run(null);
        \\}
    , "start", 42);
}

test "assign an optional record containing a nullable opaque pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { ptr: ?*anyopaque, n: usize };
        \\const Holder = struct { item: ?Item = null };
        \\fn read(item: Item) usize {
        \\    var h: Holder = .{};
        \\    h.item = item;
        \\    const v = h.item orelse return 2;
        \\    if (v.ptr != item.ptr) return 1;
        \\    return v.n;
        \\}
        \\export fn start() usize {
        \\    var x: u8 = 1;
        \\    return read(.{ .ptr = &x, .n = 42 });
        \\}
    , "start", 42);
}

test "an optional pointer field can refer to an imported file struct" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Lexer = @import("lexer.zig");
        \\const Parser = struct { lexer: ?*Lexer = null };
        \\fn read(p: *Parser) u8 {
        \\    if (p.lexer == null) return 1;
        \\    return p.lexer.?.n;
        \\}
        \\export fn start() u8 {
        \\    var l: Lexer = .{ .n = 42 };
        \\    var p: Parser = .{ .lexer = &l };
        \\    var q: Parser = .{};
        \\    return read(&p) + read(&q);
        \\}
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lexer.zig", .bytes = "n: u8," } }, "start", 43);
}

test "an optional output pointer can fill an optional imported record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const m = @import("report.zig");
        \\fn fill(p: ?*?m.Report) void {
        \\    if (p) |out| out.* = .{ .n = 43 };
        \\}
        \\export fn start() u8 {
        \\    var value: ?m.Report = null;
        \\    fill(null);
        \\    fill(&value);
        \\    return value.?.n;
        \\}
        },
        .{ .path = "report.zig", .bytes = "pub const Report = struct { n: u8 };" },
    }, "start", 43);
}

test "runtime optional record selection joins a labeled break and null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\noinline fn run(v: ?u8) u8 {
        \\    const item: ?Item = if (v) |n| blk: {
        \\        if (n == 0) break :blk null;
        \\        break :blk .{ .n = n };
        \\    } else null;
        \\    return if (item) |i| i.n else 1;
        \\}
        \\export fn start() u8 { return run(40) + run(0) + run(null); }
    , "start", 42);
}

test "optional slice alias passes a typed value to a generic consumer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = union(enum) { n: u32, no };
        \\const List = []const Entry;
        \\const Row = struct { extra: ?List = null };
        \\fn count(xs: anytype) u8 {
        \\    if (xs) |items| return @intCast(items.len);
        \\    return 42;
        \\}
        \\fn visit(rows: []const Row) u8 {
        \\    for (rows) |r| return count(r.extra);
        \\    return 2;
        \\}
        \\export fn start() u8 { return visit(&.{.{}}); }
    , "start", 42);
}

test "generic consumer resolves an optional union slice from a row" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = union(enum) { n: u32, no };
        \\const Row = struct { extra: ?[]const Entry = null };
        \\fn count(row: anytype) u8 {
        \\    if (row.extra) |xs| return @intCast(xs.len);
        \\    return 42;
        \\}
        \\fn visit(rows: []const Row) u8 {
        \\    for (rows) |r| return count(r);
        \\    return 2;
        \\}
        \\export fn start() u8 { return visit(&.{.{}}); }
    , "start", 42);
}

test "generic consumer indexes an optional record slice from a row" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { n: u32 };
        \\const Row = struct { extra: ?[]const Entry = null };
        \\fn count(row: anytype) u8 {
        \\    if (row.extra) |xs| return @intCast(xs[0].n);
        \\    return 3;
        \\}
        \\fn visit(rows: []const Row) u8 {
        \\    for (rows) |r| return count(r);
        \\    return 2;
        \\}
        \\export fn start() u8 { return visit(&.{.{ .extra = &.{.{ .n = 42 }} }}); }
    , "start", 42);
}

test "captured optional record parameters accept null and a payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { value: u32 };
        \\fn Table(comptime V: type) type {
        \\    return struct {
        \\        fn read(v: V) u8 { return if (v) |r| @intCast(r.value) else 2; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const T = Table(?R);
        \\    return T.read(null) + T.read(.{ .value = 40 });
        \\}
    , "start", 42);
}

test "layout queries include the presence byte of captured optional records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { value: u32 };
        \\fn Table(comptime V: type) type {
        \\    return struct {
        \\        fn size() u8 { return @sizeOf(V) * 5 + @alignOf(V) / 2; }
        \\    };
        \\}
        \\export fn start() u8 { return Table(?R).size(); }
    , "start", 42);
}

test "many pointers to captured optional records include presence in the stride" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { value: u32 };
        \\fn Table(comptime V: type) type {
        \\    return struct {
        \\        fn values(p: [*]align(8) u8) [*]V { return @ptrCast(p); }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var data: [16]u8 align(8) = undefined;
        \\    const p = Table(?R).values(&data);
        \\    p[1] = .{ .value = 42 };
        \\    const slot = &p[0];
        \\    slot.* = undefined;
        \\    p[0] = null;
        \\    if (p[0] != null) return 1;
        \\    return @intCast(p[1].?.value);
        \\}
    , "start", 42);
}

test "optional slice alias of tagged unions defaults to null in a returned record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { x: u8, y: bool };
        \\const Items = []const Item;
        \\const R = struct { n: u8, items: ?Items = null };
        \\fn make(x: u8) R { return .{ .n = x }; }
        \\export fn start() u8 {
        \\    const r = make(42);
        \\    if (r.items != null) return 1;
        \\    return r.n;
        \\}
    , "start", 42);
}

test "factory variant captures an optional slice of tagged unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { a: u8, b: u16 };
        \\const Table = struct { Result: type };
        \\fn Result() type { const meta = Table{ .Result = ?[]const Item }; return meta.Result; }
        \\fn Response(comptime T: type) type {
        \\    return struct { id: u8, data: union(enum) { result: T, err: u8 } };
        \\}
        \\export fn start() u8 {
        \\    const T = Result();
        \\    const x = Response(T){ .id = 42, .data = .{ .result = null } };
        \\    const y = Response(T){ .id = 1, .data = .{ .result = &.{} } };
        \\    return if (x.data.result == null and y.data.result != null) x.id else 0;
        \\}
    , "start", 42);
}

test "explicit error set wraps a computed optional slice of tagged unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { id: u8, name: []const u8 };
        \\const Table = struct { Result: type };
        \\fn Result() type { const meta = Table{ .Result = ?[]const Item }; return meta.Result; }
        \\fn fetch(b: bool) error{Bad}!Result() {
        \\    if (b) return error.Bad;
        \\    return null;
        \\}
        \\export fn start() u8 {
        \\    if (fetch(true)) |_| return 1 else |e| if (e != error.Bad) return 2;
        \\    const r = fetch(false) catch return 3;
        \\    if (@TypeOf(r) != Result()) @compileError("wrong slice type");
        \\    return if (r == null) 42 else 4;
        \\}
    , "start", 42);
}

test "optional record loop returns a captured payload, a null break or exhaustion" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { value: u8 };
        \\const T = union(enum) { name: R, tag: void, skip: void };
        \\fn next(n: *u8) ?T {
        \\    if (n.* == 0) return null;
        \\    n.* -= 1;
        \\    if (n.* == 1) return .{ .name = .{ .value = 42 } };
        \\    if (n.* == 0) return .{ .tag = {} };
        \\    return .{ .skip = {} };
        \\}
        \\fn name(n: *u8) ?R {
        \\    return while (next(n)) |t| {
        \\        switch (t) {
        \\            .name => |v| break v,
        \\            .tag => break null,
        \\            else => continue,
        \\        }
        \\    } else null;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 3;
        \\    const a = name(&n) orelse return 1;
        \\    if (name(&n) != null or n != 0) return 2;
        \\    if (name(&n) != null) return 3;
        \\    return a.value;
        \\}
    , "start", 42);
}

test "capture an optional union from an anonymous record result into a field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = union(enum) { x: u8, y: void };
        \\fn get(v: u8) ?struct { token: T, deferred: ?T = null } {
        \\    if (v == 0) return null;
        \\    return .{ .token = .{ .y = {} }, .deferred = .{ .x = v } };
        \\}
        \\const State = struct {
        \\    item: ?T = null,
        \\    fn put(self: *State, x: u8) void {
        \\        const r = get(x) orelse return;
        \\        if (r.deferred) |t| { self.item = t; }
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var s = State{};
        \\    s.put(42);
        \\    return s.item.?.x;
        \\}
    , "start", 42);
}

test "pointer receiver replaces and clears an optional tagged union field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = union(enum) { x: u8, y: void };
        \\const State = struct {
        \\    item: ?T = null,
        \\    fn pop(self: *State) ?T {
        \\        if (self.item) |t| {
        \\            self.item = null;
        \\            return t;
        \\        }
        \\        return null;
        \\    }
        \\    fn put(self: *State, t: T) void { self.item = t; }
        \\};
        \\export fn start() u8 {
        \\    var s = State{};
        \\    s.put(.{ .x = 42 });
        \\    const item = s.pop() orelse return 1;
        \\    if (s.pop() != null) return 2;
        \\    return item.x;
        \\}
    , "start", 42);
}

test "successive discarded orelse breaks join the enclosing block" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn both(a: ?u8, b: ?u8) bool {
        \\    const ok = blk: {
        \\        _ = a orelse break :blk false;
        \\        _ = b orelse break :blk false;
        \\        break :blk true;
        \\    };
        \\    return ok;
        \\}
        \\export fn start() u8 {
        \\    if (both(null, 1) or both(1, null)) return 1;
        \\    return if (both(1, 2)) 42 else 2;
        \\}
    , "start", 42);
}

test "optional union initialization preserves a boolean payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flag = union(enum) { flag: bool, n: u32 };
        \\const Row = struct { opt: ?Flag = null };
        \\fn check(v: bool) bool {
        \\    const row: Row = .{ .opt = .{ .flag = v } };
        \\    return row.opt.?.flag;
        \\}
        \\export fn start() u8 { return if (check(true) and !check(false)) 42 else 1; }
    , "start", 42);
}

test "a factory wraps a nullable record pointer in a distinct outer optional" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = struct { x: u8 };
        \\fn Box(comptime T: type) type { return struct {
        \\    fn get(v: T, yes: bool) ?T { if (!yes) return null; return v; }
        \\}; }
        \\export fn start() u8 {
        \\    const B = Box(?*Item);
    ;
    const tail =
        \\ n = Item{ .x = 43 };
        \\    if (B.get(&n, false) != null) return 1;
        \\    const empty = B.get(null, true) orelse return 2;
        \\    if (empty != null) return 3;
        \\    const some = B.get(&n, true) orelse return 4;
        \\    return some.?.x;
        \\}
    ;
    try tests.checkSource(&s, head ++ "var" ++ tail, "start", 43);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const" ++ tail, "start"));
}

test "an optional slice of node pointers distinguishes empty from absent" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { items: []*Node = &.{} };
        \\fn get(node: *Node, present: bool) ?[]*Node {
        \\    if (present) return node.items;
        \\    return null;
        \\}
        \\export fn start() u8 {
        \\    var node: Node = .{};
        \\    if (get(&node, false) != null) return 1;
        \\    const items: []const *const Node = get(&node, true) orelse &.{&node};
        \\    return if (items.len == 0) 43 else 3;
        \\}
    , "start", 43);
}

test "a returned error switch constructs an optional record or returns null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { a, b };
        \\const Info = struct { kind: Kind, msg: []const u8 };
        \\fn info(err: anyerror) ?Info {
        \\    return switch (err) {
        \\        error.Bad => .{ .kind = .a, .msg = "bad" },
        \\        error.Other => .{ .kind = .b, .msg = "other" },
        \\        else => null,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (info(error.Unknown) != null) return 1;
        \\    const i = info(error.Bad) orelse return 2;
        \\    return @intCast(40 + i.msg.len);
        \\}
    , "start", 43);
}

test "switch arm coerces null into an optional record field during initialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const State = struct {
        \\    item: switch (@import("builtin").os.tag) { .wasi => void, else => ?Item },
        \\    x: u8,
        \\};
        \\fn init() State {
        \\    return .{ .item = switch (@import("builtin").os.tag) {
        \\        .wasi => unreachable,
        \\        else => null,
        \\    }, .x = 42 };
        \\}
        \\export fn start() u8 {
        \\    const state = init();
        \\    return if (state.item == null) state.x else 1;
        \\}
    , "start", 42);
}

test "an optional anonymous options field carries a const slice argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct {
        \\    indent: usize = 4,
        \\    trailing: ?struct { name: ?[]const u8 = null } = .{},
        \\};
        \\fn render(opts: Options) u8 {
        \\    const trailing = opts.trailing orelse return 0;
        \\    const name = trailing.name orelse return 1;
        \\    return name[0];
        \\}
        \\fn run(path: []const u8) u8 { return render(.{ .trailing = .{ .name = path } }); }
        \\export fn start() u8 {
        \\    if (render(.{}) != 1) return 2;
        \\    return run("*");
        \\}
    , "start", 42);
}

test "optional union conditional distinguishes a null tag from absence" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { null, number: u32 };
        \\fn read(force: bool, value: Value) u8 {
        \\    const result: ?Value = if (force) .null else if (value != .null) value else null;
        \\    const present = result orelse return 1;
        \\    if (present == .null) return 2;
        \\    return @intCast(present.number);
        \\}
        \\export fn start() u8 {
        \\    if (read(false, .null) != 1) return 3;
        \\    if (read(true, .{ .number = 7 }) != 2) return 4;
        \\    return read(false, .{ .number = 42 });
        \\}
    , "start", 42);
}

test "an orelse guard joins the original slice with a trimmed switch result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn trim(s: []const u8, prefix: ?[]const u8) u8 {
        \\    const value = switch (s.len == 2) {
        \\        false => s,
        \\        true => out: {
        \\            const original = s[0..];
        \\            const p = prefix orelse break :out original;
        \\            if (s[0] == p[0]) break :out original[p.len..];
        \\            break :out original;
        \\        },
        \\    };
        \\    return @intCast(value.len + value[0]);
        \\}
        \\export fn start() u8 {
        \\    if (trim("ab", null) != 99 or trim("cd", "x") != 101) return 0;
        \\    return trim("a*", "a");
        \\}
    , "start", 43);
}

test "a null-filled array accepts anonymous records with optional slice fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(name: []const u8, note: ?[]const u8) u8 {
        \\    var slots: [3]?struct { name: []const u8, note: ?[]const u8 } = @splat(null);
        \\    slots[1] = .{ .name = name, .note = note };
        \\    var n: u8 = 0;
        \\    for (slots) |item| {
        \\        if (item) |it| {
        \\            n += it.name[0];
        \\            if (it.note) |x| n += x[0];
        \\        }
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return run("\x10", "\x02") + run("\x18", null); }
    , "start", 42);
}

test "a runtime window of optional records honors both bounds and empty ranges" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { n: u8 };
        \\fn run(lo: usize, hi: usize) u8 {
        \\    var entries: [5]?Entry = @splat(null);
        \\    entries[0] = .{ .n = 1 };
        \\    entries[2] = .{ .n = 42 };
        \\    entries[4] = .{ .n = 8 };
        \\    var sum: u8 = 0;
        \\    for (entries[lo..hi]) |entry| {
        \\        if (entry) |e| sum += e.n;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 { return run(1, 4) + run(2, 2); }
    , "start", 42);
}

test "for writes an optional record on break and null on exhaustion" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Item(comptime T: type) type { return struct { value: T, index: usize }; }
        \\fn Search(comptime T: type) type {
        \\    return struct {
        \\        const Match = Item(T);
        \\        fn find(bytes: []const T) u8 {
        \\            const result: ?Match = for (bytes, 0..) |b, i| {
        \\                if (b > 10) break .{ .value = b, .index = i };
        \\            } else null;
        \\            if (result) |m| return m.value + @as(u8, @intCast(m.index));
        \\            return 3;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Search(u8).find("\x00\x26\x33") + Search(u8).find("\x01"); }
    , "start", 42);
}

test "an indirect call returns a present or absent optional usize" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Match = *const fn ([]const u8) ?usize;
        \\fn count(s: []const u8) ?usize { return if (s.len == 0) null else s.len; }
        \\fn run(f: Match, s: []const u8) usize { return f(s) orelse 39; }
        \\export fn start() u8 { return @intCast(run(count, "abc") + run(count, "")); }
    , "start", 42);
}

test "optional loop pointer distinguishes exhaustion from a record break" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn find(items: []Item, n: u8) u8 {
        \\    const found = out: {
        \\        for (items) |*item| {
        \\            if (item.n == n) break :out item;
        \\        }
        \\        break :out null;
        \\    };
        \\    if (found) |item| return item.n;
        \\    return 2;
        \\}
        \\export fn start() u8 {
        \\    var items = [_]Item{ .{ .n = 3 }, .{ .n = 40 } };
        \\    return find(&items, 40) + find(&items, 9);
        \\}
    , "start", 42);
}

test "optional capture selects a union break or a function return" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: u8 };
        \\fn read(x: ?u8) !u8 {
        \\    const u: U = out: {
        \\        if (x) |n| {
        \\            if (n > 5) { break :out .{ .a = n }; } else { break :out .{ .b = n }; }
        \\        } else { return error.Empty; }
        \\    };
        \\    return switch (u) { .a => |a| a, .b => |b| b + 1 };
        \\}
        \\export fn start() u8 {
        \\    const a = read(35) catch return 0;
        \\    const b = read(4) catch return 0;
        \\    const c = read(null) catch 2;
        \\    return a + b + c;
        \\}
    , "start", 42);
}

test "optional guard skips both a record break and a slice break" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\const U = union(enum) { none, row: R, name: []const u8 };
        \\fn read(x: ?[]const u8) u8 {
        \\    const v: U = out: {
        \\        const text = x orelse break :out .none;
        \\        if (text.len == 1) {
        \\            const r = R{ .n = text[0] };
        \\            break :out .{ .row = r };
        \\        }
        \\        break :out .{ .name = text };
        \\    };
        \\    return switch (v) { .none => 2, .row => |r| r.n, .name => |n| @intCast(n.len) };
        \\}
        \\export fn start() u8 { return read(null) + read("&") + read("ab"); }
    , "start", 42);
}

test "optional break joins a guarded fallible record in an expanded call" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: u8 };
        \\fn make(n: u8) !Row {
        \\    if (n == 1) return error.Bad;
        \\    return .{ .n = n };
        \\}
        \\inline fn read(x: ?u8) !u8 {
        \\    const row = out: {
        \\        const n = x orelse break :out null;
        \\        if (n == 0) return error.Invalid;
        \\        break :out try make(n);
        \\    };
        \\    if (row) |r| return r.n;
        \\    return 2;
        \\}
        \\fn run(x: ?u8) u8 { return read(x) catch 1; }
        \\export fn start() u8 { return run(38) + run(null) + run(0) + run(1); }
    , "start", 42);
}

test "an optional field accepts a record literal borrowing a caller slice" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Text = struct { bytes: []const u8, n: u8 = 39 };
        \\const Box = struct { value: ?Text = null };
        \\fn set(box: *Box, bytes: []const u8) void {
        \\    box.value = Text{ .bytes = bytes };
        \\}
        \\export fn start() u8 {
        \\    var box: Box = .{};
        \\    set(&box, "abc");
        \\    const v = box.value orelse return 1;
        \\    return @intCast(v.n + v.bytes.len);
        \\}
    , "start", 42);
}

test "an anytype argument keeps both the presence and high word of an optional integer" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn unwrap(value: anytype) u8 {
        \\    if (value) |n| return @intCast(n >> 128);
        \\    return 41;
        \\}
        \\const R = struct { n: ?i130 };
        \\fn run(p: *const R) u8 { const r = p.*; return unwrap(r.n); }
        \\export fn start() u8 {
        \\    var r: R = undefined;
        \\    const bytes: *[@sizeOf(R)]u8 = @ptrCast(&r);
        \\    @memset(bytes, 0);
        \\    const a = run(&r);
        \\    bytes[16] = 1;
        \\    bytes[@sizeOf(i130)] = 1;
        \\    return a + run(&r);
        \\}
    , "start", 42);
}

test "orelse block can return or update a local before breaking to the label" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\fn read(v: ?R, stop: bool) u8 {
        \\    var x: u8 = 1;
        \\    outer: {
        \\        const r: R = v orelse {
        \\            if (stop) return 2;
        \\            x = 3;
        \\            break :outer;
        \\        };
        \\        x = r.n;
        \\    }
        \\    return x;
        \\}
        \\export fn start() u8 { return read(null, true) + read(null, false) + read(.{ .n = 37 }, true); }
    , "start", 42);
}

test "assign a nested optional record with defaults in an owned return value" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Scope = struct {
        \\    label: ?Label = null,
        \\    const Label = struct { token: u32, used: bool = false };
        \\};
        \\fn init() Scope { return .{}; }
        \\fn pick(x: ?u32) u8 {
        \\    var scope = init();
        \\    if (x) |token| scope.label = .{ .token = token };
        \\    const l = scope.label orelse return 2;
        \\    return if (l.used) 0 else @intCast(l.token);
        \\}
        \\export fn start() u8 { return pick(40) + pick(null); }
    , "start", 42);
}

test "optional self link in a record with a qualified field type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ast = struct { const Token = u32; };
        \\const Node = struct { tok: Ast.Token, next: ?*@This() };
        \\fn last(first: *Node) u8 {
        \\    const Box = struct { value: *Node };
        \\    const box = Box{ .value = first };
        \\    var e = box.value;
        \\    while (e.next) |n| e = n;
        \\    e.next = box.value;
        \\    return @intCast(e.tok);
        \\}
        \\export fn start() u8 {
        \\    var tail = Node{ .tok = 42, .next = null };
        \\    var head = Node{ .tok = 1, .next = &tail };
        \\    const result = last(&head);
        \\    if (tail.next != &head) return 0;
        \\    return result;
        \\}
    , "start", 42);
}

test "a shallow record layout resolves an optional pointer to This" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ast = struct { const Index = u32; };
        \\const Node = struct { x: Ast.Index, next: ?*@This() };
        \\fn read(e: *Node) u32 {
        \\    if (e.next) |n| return n.x;
        \\    return e.x;
        \\}
        \\export fn start() u32 {
        \\    var b: Node = .{ .x = 42, .next = null };
        \\    var a: Node = .{ .x = 9, .next = null };
        \\    a.next = &b;
        \\    return read(&a);
        \\}
    , "start", 42);
}

test "a slice cast in a conditional block takes an optional result type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(xs: []const u32, ok: bool) u32 {
        \\    const ys: ?[]const u32 = if (ok) b: {
        \\        const t = xs[1..];
        \\        break :b @ptrCast(t);
        \\    } else null;
        \\    return (ys orelse return 3)[0];
        \\}
        \\export fn start() u32 { return read(&.{7, 39}, true) + read(&.{8, 9}, false); }
    , "start", 42);
}

test "a direct optional array result distinguishes null from a returned pair" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pair(yes: bool) ?[2]c_int {
        \\    const fds: [2]c_int = .{ 10, 33 };
        \\    if (!yes) return null;
        \\    return fds;
        \\}
        \\export fn start() u8 {
        \\    if (pair(false) != null) return 1;
        \\    if (pair(true)) |fds| return @intCast(fds[1] - fds[0]);
        \\    return 2;
        \\}
    , "start", 23);
}

test "forward a captured optional array result through a factory method" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime V: type) type {
        \\    return struct {
        \\        data: V,
        \\        fn get(self: @This(), ok: bool) ?V {
        \\            if (ok) return self.data;
        \\            return null;
        \\        }
        \\        fn forward(self: @This(), ok: bool) ?V { return self.get(ok); }
        \\    };
        \\}
        \\fn read(ok: bool) u8 {
        \\    const b = Box([2]u8){ .data = .{ 6, 41 } };
        \\    var n: u8 = 0;
        \\    const a = b.forward(ok) orelse blk: {
        \\        const other = [2]u8{ 5, 1 };
        \\        n += 1;
        \\        n += 2;
        \\        break :blk other;
        \\    };
        \\    return a[1] + n;
        \\}
        \\export fn start() u8 { return read(false) + read(true); }
    , "start", 45);
}

test "pointer capture of an optional record call evaluates it once" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var calls: u8 = 0;
        \\const V = struct { n: u8 };
        \\fn make(x: u8) ?V {
        \\    calls += 1;
        \\    if (x == 0) return null;
        \\    return .{ .n = x };
        \\}
        \\fn read(x: u8) u8 {
        \\    if (make(x)) |*ptr| {
        \\        var v = ptr.*;
        \\        v.n += 1;
        \\        return v.n;
        \\    }
        \\    return 17;
        \\}
        \\export fn start() u8 {
        \\    const n = read(0) + read(24);
        \\    return if (calls == 2) n else 1;
        \\}
    , "start", 42);
}

test "optional callback parameter stores a checked function or null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var saved: ?*const fn () u8 = null;
        \\fn set(f: ?*const fn () u8) void { saved = f; }
        \\fn answer() u8 { return 42; }
        \\export fn start() u8 {
        \\    set(answer);
        \\    const n = saved.?();
        \\    set(null);
        \\    return if (saved == null) n else 1;
        \\}
    , "start", 42);
}

test "optional callback accepts a boolean slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Hooks = struct { check: ?*const fn ([]const bool) bool = null };
        \\fn second(bits: []const bool) bool { return bits[1]; }
        \\fn read(h: Hooks) u8 {
        \\    if (h.check) |f| return if (f(&.{false, true})) 25 else 1;
        \\    return 17;
        \\}
        \\export fn start() u8 { return read(.{}) + read(.{ .check = second }); }
    , "start", 42);
}

test "compound assignment updates an unwrapped optional integer field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Iter = struct {
        \\    index: ?usize = 37,
        \\    fn next(self: *Iter) void { self.index.? += 4; }
        \\};
        \\export fn start() usize { var it: Iter = .{}; it.next(); return it.index.?; }
    , "start", 41);
}

test "factory method returns an optional captured scalar or a dynamic failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        closed: ?anyerror,
        \\        fn pop(self: *@This(), empty: bool) !?T {
        \\            if (empty) return if (self.closed) |err| err else null;
        \\            return 42;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var q = Box(u8){ .closed = null };
        \\    if ((q.pop(true) catch return 1) != null) return 2;
        \\    const n = (q.pop(false) catch return 3).?;
        \\    q.closed = error.Closed;
        \\    _ = q.pop(true) catch |err| return if (err == error.Closed) n else 4;
        \\    return 5;
        \\}
    , "start", 42);
}

test "slice literal copies checked optional record payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const Pair = struct { a: ?Item, b: ?Item };
        \\fn read(items: []const Item) u8 { return items[0].n * 2 + items[1].n; }
        \\fn sum(pair: Pair) u8 { return read(&.{ pair.a.?, pair.b.? }); }
        \\export fn start() u8 { return sum(.{ .a = .{ .n = 16 }, .b = .{ .n = 10 } }); }
    , "start", 42);
}

test "pointer capture of an optional record field through a receiver" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Child(comptime T: type) type { return struct { n: T }; }
        \\const Parent = struct {
        \\    pad: usize,
        \\    child: ?Child(u8) = null,
        \\    fn put(self: *Parent, n: u8) void { self.child = Child(u8){ .n = n }; }
        \\    fn bump(self: *Parent) u8 {
        \\        if (self.child) |*c| { c.n += 2; return c.n; }
        \\        return 0;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var p = Parent{ .pad = 5 };
        \\    if (p.bump() != 0) return 1;
        \\    p.put(38);
        \\    if (p.bump() != 40) return 2;
        \\    return p.bump();
        \\}
    , "start", 42);
}

test "an active optional record with a slice survives a containing union copy" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) {
        \\    const Item = struct { n: u8, name: ?[]const u8 = null };
        \\    a: ?Item,
        \\    other,
        \\};
        \\const Box = struct { value: U };
        \\fn read(box: Box) u8 {
        \\    switch (box.value) {
        \\        .a => |opt| if (opt) |p| return p.n,
        \\        .other => return 0,
        \\    }
        \\    return 11;
        \\}
        \\export fn start() u8 {
        \\    const a: Box = .{ .value = .{ .a = .{ .n = 31 } } };
        \\    const b: Box = .{ .value = .{ .a = null } };
        \\    return read(a) + read(b);
        \\}
    , "start", 42);
}

test "an inactive optional record with a slice contributes to imported union storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\export fn start() u8 { return @import("data.zig").make(.{ .code = 42 }).reason.code; }
        },
        .{ .path = "data.zig", .bytes =
        \\const Info = struct { name: []const u8 };
        \\const Reason = union(enum) { note: ?Info, code: u8 };
        \\const D = struct { reason: Reason };
        \\pub fn make(reason: Reason) D { return .{ .reason = reason }; }
        },
    }, "start", 42);
}

test "optional parameter resolves an imported float alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "precision.zig", .bytes = "pub const Float = f64;" },
        .{ .path = "root.zig", .bytes =
        \\const Float = @import("precision.zig").Float;
        \\fn read(x: ?Float) f64 { return if (x) |v| v else 2; }
        \\export fn start() u8 { return @intFromFloat(read(40) + read(null)); }
        },
    }, "start", 42);
}

test "an optional record pointer field borrows the unwrapped payload or null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "pen.zig", .bytes = "n: u8," },
        .{ .path = "root.zig", .bytes =
        \\const Pen = @import("pen.zig");
        \\const View = struct { pen: ?*const Pen };
        \\const State = struct { pen: ?Pen, view: View };
        \\fn set(s: *State) void {
        \\    s.view = .{ .pen = if (s.pen == null) null else &s.pen.? };
        \\}
        \\export fn start() u8 {
        \\    var s: State = .{ .pen = .{ .n = 11 }, .view = .{ .pen = null } };
        \\    set(&s);
        \\    s.pen.?.n = 42;
        \\    const n = s.view.pen.?.n;
        \\    s.pen = null;
        \\    set(&s);
        \\    return if (s.view.pen == null) n else 0;
        \\}
        },
    }, "start", 42);
}

test "wide optional arm joins outer assignments alongside the presence byte" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(flag: bool) usize {
        \\    var consumed: usize = 2;
        \\    const len: ?usize = if (flag) b: {
        \\        consumed += 3;
        \\        if (consumed > 9) return 0;
        \\        break :b @as(usize, 7);
        \\    } else null;
        \\    return consumed + (len orelse 1);
        \\}
        \\export fn start() usize { return read(true) * 10 + read(false); }
    , "start", 123);
}

test "conditional optional scalar field preserves null and widens the payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(opts: struct { group: ?u32 = null }) u32 { return opts.group orelse 7; }
        \\fn choose(comptime enabled: bool, n: u29) u32 {
        \\    return read(.{ .group = if (comptime enabled) n else null });
        \\}
        \\export fn start() u32 { return choose(false, 5) + choose(true, 9); }
    , "start", 16);
}

test "a null callback field default preserves an explicit override" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Hooks = struct { run: ?*const fn (u8) u8 = null, n: u8 = 17 };
        \\fn plus(n: u8) u8 { return n + 6; }
        \\fn read(input: Hooks) u8 {
        \\    var h = input;
        \\    h.n += 1;
        \\    return if (h.run) |f| f(h.n) else h.n;
        \\}
        \\export fn start() u8 { return read(.{}) + read(.{ .run = plus }); }
    , "start", 42);
}

test "an extern callback keeps its ABI slot and null default" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Hooks = extern struct { kind: u32, run: ?*const fn (u8) callconv(.c) u8 = null };
        \\fn plus(n: u8) callconv(.c) u8 { return n + 10; }
        \\export fn start() u8 {
        \\    const a = Hooks{ .kind = 9 };
        \\    const b = Hooks{ .kind = 4, .run = plus };
        \\    if (a.run != null or @offsetOf(Hooks, "run") != 8) return 1;
        \\    return b.run.?(16) + @sizeOf(Hooks);
        \\}
    , "start", 42);
}

test "a tuple snapshots an optional sentinel slice beside a pointer to its owner" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Opt = struct { value: ?[:0]const u8 = null };
        \\fn inspect(pair: anytype) u8 {
        \\    const ptr = pair[1];
        \\    ptr.value = "x";
        \\    if (pair[0].value) |old| return @intCast(old.len);
        \\    return 39;
        \\}
        \\export fn start() u8 {
        \\    var a = Opt{ .value = "abc" };
        \\    var b = Opt{};
        \\    const n = inspect(.{ a, &a });
        \\    if (a.value.?.len != 1) return 2;
        \\    return n + inspect(.{ b, &b });
        \\}
    , "start", 42);
}

test "optional field snapshots mix a pointer with a slice array" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Arena = struct { count: *u8 };
        \\const Preview = struct { arena: Arena, shell: []const u8, parts: [2][]const u8 };
        \\const State = struct { preview: ?Preview = null };
        \\fn init(p: Preview, yes: bool) State {
        \\    const preview = if (yes) p else null;
        \\    return .{ .preview = preview };
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 3;
        \\    var p = Preview{ .arena = .{ .count = &n }, .shell = "a", .parts = .{ "x", "!" } };
        \\    const state = init(p, true);
        \\    p.shell = "changed";
        \\    if (init(p, false).preview != null) return 1;
        \\    const saved = state.preview orelse return 2;
        \\    saved.arena.count.* += 5;
        \\    return n + saved.parts[1][0] + @as(u8, @intCast(saved.shell.len));
        \\}
    , "start", 42);
}

test "mutable optional records snapshot nested options across loop iterations" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { entries: []const Entry = &.{}, n: u8 = 17 };
        \\const Entry = struct { name: []const u8, options: Options = .{} };
        \\fn read(o: Options) u8 {
        \\    var first: ?Entry = null;
        \\    var last: ?Entry = null;
        \\    for (o.entries) |entry| {
        \\        if (first == null) first = entry;
        \\        last = entry;
        \\    }
        \\    const saved = first orelse return 0;
        \\    first = last;
        \\    if (first.?.options.n != 25) return 2;
        \\    first = null;
        \\    if (first != null) return 1;
        \\    return saved.options.n + last.?.options.n;
        \\}
        \\export fn start() u8 {
        \\    return read(.{}) + read(.{ .entries = &.{
        \\        .{ .name = "a" },
        \\        .{ .name = "b", .options = .{ .n = 25 } },
        \\    } });
        \\}
    , "start", 42);
}

test "optional records retain nested payloads from different loop iterations" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Loc = struct { n: u32 };
        \\const Row = struct { loc: Loc, value: ?Loc };
        \\export fn start() u32 {
        \\    var first: ?Row = null;
        \\    var last: ?Row = null;
        \\    var i: u32 = 1;
        \\    while (i <= 3) : (i += 1) {
        \\        const row = Row{ .loc = .{ .n = i * 10 }, .value = if (i == 1) Loc{ .n = 12 } else null };
        \\        if (first == null) first = row;
        \\        last = row;
        \\    }
        \\    const a = first orelse return 0;
        \\    if (last.?.value != null) return 1;
        \\    return a.value.?.n + last.?.loc.n;
        \\}
    , "start", 42);
}

test "optional records outside a loop retain different iterations of the same source" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { first, other };
        \\const Point = struct { x: u8, y: u8, kind: Kind };
        \\export fn start() u8 {
        \\    var first: ?Point = null;
        \\    var last: ?Point = null;
        \\    var i: u8 = 1;
        \\    while (i <= 3) : (i += 1) {
        \\        const p = Point{ .x = i * 12, .y = i * 10, .kind = if (i == 1) .first else .other };
        \\        if (first == null) first = p;
        \\        last = p;
        \\    }
        \\    const a = first orelse return 1;
        \\    const b = last orelse return 2;
        \\    if (a.kind != .first or b.kind != .other) return 3;
        \\    return a.x + b.y;
        \\}
    , "start", 42);
}

test "an optional payload alias survives its factory method and updates the original field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Payload = @import("child.zig");
        \\const Handle = struct {
        \\    box: Lazy(Payload, Context),
        \\    fn Lazy(comptime T: type, comptime C: type) type {
        \\        return struct {
        \\            left: usize,
        \\            value: ?T,
        \\            right: usize,
        \\            fn clear(lazy: *@This()) void { lazy.value = undefined; }
        \\            pub noinline fn change(lazy: *@This()) ?*Payload {
        \\                const value: *T = if (lazy.value) |*v| v else return null;
        \\                C.change(value);
        \\                return value;
        \\            }
        \\        };
        \\    }
        \\    const Context = struct { fn change(v: *Payload) void { v.count += v.inner.bytes[0]; } };
        \\    fn change(self: *Handle) ?*Payload { return self.box.change(); }
        \\};
        \\export fn start() u8 {
        \\    var h = Handle{ .box = .{ .left = 17, .right = 25, .value = .{ .inner = .{ .bytes = "!" }, .count = 8 } } };
        \\    const ptr = h.change() orelse return 1;
        \\    ptr.count += 1;
        \\    if (h.box.value.?.count != 42) return 2;
        \\    h.box.clear();
        \\    return @intCast(h.box.left + h.box.right);
        \\}
        },
        .{ .path = "child.zig", .bytes = "const Inner = struct { bytes: []const u8 }; inner: Inner, count: u8," },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a local optional capture preserves a record slice and nested handle" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: u8 };
        \\const Methods = struct { delta: u8 };
        \\const Handle = struct { ptr: *anyopaque, methods: *const Methods };
        \\const Table = struct { rows: []Row, handle: Handle };
        \\const Result = struct { table: ?Table };
        \\fn write(rows: []Row, handle: Handle, present: bool) u8 {
        \\    var result = Result{ .table = if (present) .{ .rows = rows, .handle = handle } else null };
        \\    if (result.table) |*t| {
        \\        if (@intFromPtr(t.handle.ptr) != @intFromPtr(handle.ptr)) return 3;
        \\        t.rows[0].n += t.handle.methods.delta;
        \\        return t.rows[0].n;
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    var rows = [_]Row{.{ .n = 40 }};
        \\    const methods = Methods{ .delta = 2 };
        \\    var ctx: u8 = 0;
        \\    const h = Handle{ .ptr = &ctx, .methods = &methods };
        \\    if (write(&rows, h, false) != 0) return 1;
        \\    if (write(&rows, h, true) != 42) return 2;
        \\    return rows[0].n;
        \\}
    , "start", 42);
}

test "a local optional field pointer capture updates the nested slice owner in place" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const List = struct { items: []u8, capacity: usize };
        \\const Pen = struct { list: List };
        \\const Options = struct { pen: ?Pen };
        \\fn read(p: Pen, yes: bool) u8 {
        \\    var opts = Options{ .pen = if (yes) p else null };
        \\    if (opts.pen) |*pen| pen.list.capacity += 40;
        \\    const result = opts.pen orelse return 0;
        \\    return @intCast(result.list.capacity);
        \\}
        \\export fn start() u8 {
        \\    var data = [_]u8{ 3, 35 };
        \\    const p = Pen{ .list = .{ .items = &data, .capacity = 2 } };
        \\    return read(p, true) + read(p, false);
        \\}
    , "start", 42);
}

test "optional field snapshots preserve nested writable slices and record identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const List = struct { items: []u8, capacity: usize };
        \\const Pen = struct { list: List };
        \\const Other = struct { list: List };
        \\const Options = struct { pen: ?Pen };
        \\fn read(p:
    ;
    const tail =
        \\, yes: bool) u8 {
        \\    const opts = Options{ .pen = if (yes) p else null };
        \\    const pen = opts.pen orelse return 5;
        \\    pen.list.items[1] += 2;
        \\    return pen.list.items[1];
        \\}
        \\export fn start() u8 {
        \\    var data = [_]u8{ 3, 35 };
        \\    return read(.{ .list = .{ .items = &data, .capacity = 2 } }, true) +
        \\        read(.{ .list = .{ .items = &data, .capacity = 2 } }, false);
        \\}
    ;
    try tests.checkSource(&s, head ++ "Pen" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
}

test "options snapshot a caller handle in an optional record field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const types =
        \\const Table = struct { n: u8 };
        \\const Handle = struct { ptr: *anyopaque, table: *const Table };
        \\const Options = struct { handle: ?Handle = null };
        \\fn read(opts: Options) u8 {
        \\    const h = opts.handle orelse return 5;
        \\    const p: *u8 = @ptrCast(h.ptr);
        \\    return p.* + h.table.n;
        \\}
    ;
    try tests.checkSource(&s, types ++
        \\fn use(h: Handle) u8 { return read(.{ .handle = h }) + read(.{ .handle = null }); }
        \\export fn start() u8 {
        \\    var n: u8 = 30;
        \\    return use(.{ .ptr = &n, .table = &.{ .n = 7 } });
        \\}
    , "start", 42);
    gpa.free(try s.compile(types ++
        \\fn escape() Options {
        \\    var n: u8 = 30;
        \\    const h = Handle{ .ptr = &n, .table = &.{ .n = 7 } };
        \\    return .{ .handle = h };
        \\}
        \\export fn start() u8 { return read(escape()); }
    , "start"));
    try tests.checkSource(&s, types ++
        \\fn replace(opts: *Options, h: Handle) void { opts.handle = h; }
        \\export fn start() u8 {
        \\    var opts = Options{};
        \\    var n: u8 = 30;
        \\    replace(&opts, .{ .ptr = &n, .table = &.{ .n = 7 } });
        \\    return read(opts);
        \\}
    , "start", 37);
}

test "nested conditional destructures union snapshots and optional peers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const U = union(enum) { a: []const u8, b: []const u8 };
        \\const R = struct { prefix: []const u8 = "hello", x: U, y: ?U = null };
        \\fn change(b: []const u8) U { return .{ .a = b }; }
        \\fn checked(b: []const u8) error{Bad}!U { if (b.len == 0) return error.Bad; return change(b); }
        \\fn pick(n: u8, a: R, b: R) error{Bad}!R {
    ;
    const tail =
        \\    const x, const y = if (n == 0) .{ a.x, b.y orelse a.y } else if (n == 1) .{ change(b.x.b), b.y } else .{ try checked(bytes), b.y };
        \\    return .{ .x = x, .y = y };
        \\}
        \\export fn start() u8 {
        \\    const a = R{ .x = .{ .a = "*" }, .y = .{ .a = "Y" } };
        \\    const b = R{ .x = .{ .b = "B" } };
        \\    const p = pick(0, a, b) catch return 1;
        \\    if (p.x.a[0] != '*' or p.y.?.a[0] != 'Y') return 2;
        \\    const q = pick(1, a, b) catch return 3;
        \\    if (q.x.a[0] != 'B' or q.y != null) return 4;
        \\    const r = pick(2, a, b) catch return 5;
        \\    _ = pick(2, .{ .x = .{ .a = "" } }, b) catch return r.x.a[0];
        \\    return 6;
        \\}
    ;
    try tests.checkSource(&s, head ++ "const bytes = a.x.a;" ++ tail, "start", 42);
    gpa.free(try s.compile(head ++ "var buf: [1]u8 = .{42}; buf[0] = n; const bytes: []const u8 = &buf;" ++ tail, "start"));
}

test "record return copies an optional union alongside a union call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: []const u8, b: []const u8 };
        \\const R = struct { x: ?U, y: U };
        \\fn make(bytes: []const u8) U { return .{ .b = bytes }; }
        \\fn copy(r: R) error{Oops}!R { return .{ .x = r.x, .y = make(r.y.a) }; }
        \\export fn start() u8 {
        \\    const none = copy(.{ .x = null, .y = .{ .a = "-" } }) catch return 3;
        \\    if (none.x != null) return 4;
        \\    const r = copy(.{ .x = .{ .a = "Y" }, .y = .{ .a = "*" } }) catch return 1;
        \\    if (r.x.?.a[0] != 'Y') return 2;
        \\    return r.y.b[0];
        \\}
    , "start", 42);
}

test "optional tagged call passes both null and present variants to a typed parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = union(enum) { on, off, other: u8 };
        \\fn mode(n: u8) ?Mode {
        \\    return switch (n) { 0 => null, 1 => .on, else => .off };
        \\}
        \\fn read(m: ?Mode) u8 {
        \\    const v = m orelse return 2;
        \\    return switch (v) { .on => 10, .off => 30, .other => 0 };
        \\}
        \\export fn start() u8 { return read(mode(0)) + read(mode(1)) + read(mode(2)); }
    , "start", 42);
}

test "orelse block ending in a noreturn call preserves a fallible optional enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u32) { _ };
        \\fn stop() noreturn { unreachable; }
        \\fn parse() !?Index { return @fromBackingInt(23); }
        \\export fn start() u32 {
        \\    const root = (parse() catch return 0) orelse { stop(); };
        \\    return @backingInt(root);
        \\}
    , "start", 23);
}

test "casts to a reflected optional slice distinguish null from a present payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Arg = struct { value: ?[]const u8 = null };
        \\fn read(arg: Arg, input: ?[]const u8) u8 {
        \\    const none = @as(@TypeOf(arg.value), null);
        \\    if (none != null) return 1;
        \\    const value = @as(@TypeOf(arg.value), input) orelse return 2;
        \\    return value[0];
        \\}
        \\export fn start() u8 { return read(.{}, "*"); }
    , "start", 42);
}

test "a method returns an optional tagged union declared inside its container" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Items = struct {
        \\    n: u8,
        \\    const Token = union(enum) { number: u8, other: u16 };
        \\    fn next(self: *Items) ?Token {
        \\        if (self.n == 0) return null;
        \\        return .{ .number = self.n };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var items: Items = .{ .n = 42 };
        \\    const token = items.next() orelse return 0;
        \\    return token.number;
        \\}
    , "start", 42);
}

test "iterator slice assignment leaves the field intact on orelse return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Items = struct {
        \\    calls: u8,
        \\    bytes: []const u8,
        \\    fn next(self: *Items) ?[]const u8 {
        \\        self.calls += 1;
        \\        if (self.calls == 1) return "(ab";
        \\        return null;
        \\    }
        \\};
        \\fn advance(it: *Items) error{End}!void {
        \\    it.bytes = it.next() orelse return error.End;
        \\}
        \\export fn start() u8 {
        \\    var it = Items{ .calls = 0, .bytes = "" };
        \\    advance(&it) catch return 1;
        \\    if (it.calls != 1 or it.bytes.len != 3) return 2;
        \\    if (advance(&it)) return 3 else |err| if (err != error.End) return 4;
        \\    if (it.bytes.len != 3) return 5;
        \\    return it.bytes[0] + it.calls;
        \\}
    , "start", 42);
}

test "iterator length condition unwraps an optional slice exactly once" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Items = struct {
        \\    calls: u8,
        \\    fn next(self: *Items) ?[]const u8 {
        \\        self.calls += 1;
        \\        if (self.calls == 1) return "";
        \\        if (self.calls == 2) return "abc";
        \\        return null;
        \\    }
        \\};
        \\fn check(it: *Items) error{End,NonEmpty}!u8 {
        \\    if ((it.next() orelse return error.End).len != 0) return error.NonEmpty;
        \\    return 39;
        \\}
        \\export fn start() u8 {
        \\    var it = Items{ .calls = 0 };
        \\    const n = check(&it) catch return 1;
        \\    if (it.calls != 1) return 2;
        \\    if (check(&it)) |_| return 3 else |err| if (err != error.NonEmpty) return 4;
        \\    if (it.calls != 2) return 5;
        \\    if (check(&it)) |_| return 6 else |err| if (err != error.End) return 7;
        \\    return n + it.calls;
        \\}
    , "start", 42);
}

test "optional union fallback keeps the declared tag and type across edits" {
    const head =
        \\pub const Label = union(enum) {
        \\    plain: []const u8, quoted: []const u8,
        \\    pub const default: Label = .{
    ;
    const tail =
        \\    };
        \\};
        \\pub const Card = struct { title: ?Label };
    ;
    const root =
        \\const api = @import("api.zig");
        \\fn score(c: api.Card) usize {
        \\    const v: api.Label = c.title orelse .default;
        \\    return switch (v) { .plain => |x| x.len, .quoted => |x| x[0] };
        \\}
        \\export fn start() usize {
        \\    if (score(.{ .title = .{ .plain = "hello" } }) != 5) return 99;
        \\    return score(.{ .title = null });
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = head ++ ".quoted = \"abc\"" ++ tail },
    };
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 'a');
    files[1].bytes = head ++ ".quoted = \"xyz\"" ++ tail;
    try tests.checkFiles(&s, &files, "start", 'x');
    files[1].bytes = head ++ ".plain = \"xyz\"" ++ tail;
    try tests.checkFiles(&s, &files, "start", 3);
    files[1].bytes = head ++ ".plain = \"\"" ++ tail;
    try tests.checkFiles(&s, &files, "start", 0);
    files[1].bytes = head ++ ".plain = \"\" }; }; pub const Card = struct { title: ?Other }; const Other = union(enum) { plain: []const u8, quoted: []const u8 };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "orelse return guards borrowed record pointers in initializer order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const Pair = struct { second: *Item, first: *Item };
        \\fn pair(a: ?*Item, b: ?*Item) error{First, Second}!Pair {
        \\    return .{
        \\        .first = a orelse return error.First,
        \\        .second = b orelse return error.Second,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var a = Item{ .n = 6 };
        \\    var b = Item{ .n = 30 };
        \\    if (pair(null, null)) |_| return 1 else |err| if (err != error.First) return 2;
        \\    if (pair(null, &b)) |_| return 3 else |err| if (err != error.First) return 4;
        \\    if (pair(&a, null)) |_| return 5 else |err| if (err != error.Second) return 6;
        \\    const p = pair(&a, &b) catch return 7;
        \\    return p.first.n * 2 + p.second.n;
        \\}
    , "start", 42);
}

test "orelse return initializes sentinel and qualified many pointer fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ns = struct { pub const Row = struct { n: u8 }; };
        \\const View = struct { bytes: [*:0]u8, rows: [*]Ns.Row };
        \\fn view(bytes: ?[*:0]u8, rows: ?[*]Ns.Row) error{Bytes, Rows}!View {
        \\    return .{
        \\        .bytes = bytes orelse return error.Bytes,
        \\        .rows = rows orelse return error.Rows,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var bytes = [1:0]u8{7};
        \\    var rows: [2]Ns.Row = undefined;
        \\    rows[1].n = 35;
        \\    if (view(null, null)) |_| return 1 else |err| if (err != error.Bytes) return 2;
        \\    if (view(&bytes, null)) |_| return 3 else |err| if (err != error.Rows) return 4;
        \\    const v = view(&bytes, &rows) catch return 5;
        \\    return v.bytes[0] + v.rows[1].n;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const View = struct { bytes: [*:0]u8 };
        \\fn view(bytes: ?[*]u8) error{Bytes}!View {
        \\    return .{ .bytes = bytes orelse return error.Bytes };
        \\}
        \\export fn start() u8 {
        \\    var bytes = [1]u8{7};
        \\    const v = view(&bytes) catch return 1;
        \\    return v.bytes[0];
        \\}
    , "start"));
}

test "optional array capture peers a call with a declared fallback" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Options = struct { data: ?[3]u8 = null };
        \\fn pair(data: [3]u8) [2]u32 { return .{ data[2], data[0] }; }
        \\fn read(options: Options) u32 {
        \\    const words = if (options.data) |data| pair(data) else fallback;
        \\    return words[0] * 10 + words[1];
        \\}
        \\export fn start() u32 {
        \\    if (read(.{ .data = .{ 1, 2, 3 } }) != 31) return 0;
        \\    return read(.{});
        \\}
    ;
    try tests.checkSource(&s, source ++ "const fallback = [2]u32{ 4, 2 };", "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "const fallback = [3]u32{ 4, 2, 7 };", "start"));
}

test "optional array capture returns a record with fixed rows" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const depth = 1;
        \\const Page = struct {
        \\    const width = 3;
        \\    const Options = struct { line: ?[width]u8 = null };
        \\    rows: [depth + 1][width]u8,
        \\    value: u8,
        \\    fn make(options: Options) Page {
        \\        if (options.line) |line| return .{ .rows = undefined, .value = line[2] };
        \\        return .{ .rows = undefined, .value = 5 };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    if (Page.make(.{}).rows.len != 2) return 0;
        \\    return Page.make(.{}).value + Page.make(.{ .line =
    ;
    try tests.checkSource(&s, source ++ ".{ 1, 2, 37 } }).value; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ ".{ 1, 37 } }).value; }", "start"));
}

test "optional array initializer dereferences a constant record field across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Page = struct {
        \\    const width = 3;
        \\    const Options = struct { line: ?[width]u8 = null };
        \\    fn read(title: []const u8, options: Options) u8 {
        \\        if (title.len != 4) return 0;
        \\        if (options.line) |line| return line[2];
        \\        return 0;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    return Page.read(card.name, .{ .line = card.text.* });
        \\}
        \\const Card = struct { name: []const u8, text: *const [Page.width]u8 };
        \\const card = Card{ .name = "card", .text =
    ;
    try tests.checkSource(&s, source ++ "\"ab*\" };", "start", 42);
    try tests.checkSource(&s, source ++ "\"ab!\" };", "start", 33);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "\"ab\" };", "start"));
}

test "optional pointer parameter borrows a factory record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return struct { value: T }; }
        \\fn add(n: usize, box: ?*Box(usize)) void {
        \\    if (box) |b| b.value += n;
        \\}
        \\export fn start() usize {
        \\    var box = Box(usize){ .value = 37 };
        \\    add(11, null);
        \\    add(5, &box);
        \\    return box.value;
        \\}
    , "start", 42);
}

test "generic function takes an optional pointer to a factory result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return struct { value: T }; }
        \\fn read(comptime T: type, box: ?*Box(u8)) T {
        \\    if (box) |b| return b.value;
        \\    return 5;
        \\}
        \\export fn start() u8 {
        \\    var box: Box(u8) = .{ .value = 37 };
        \\    return read(u8, null) + read(u8, &box);
        \\}
    , "start", 42);
}

test "optional factory parameter carries null and array payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Row(comptime n: usize) type { return struct { data: [n]u8 }; }
        \\fn read(row: ?Row(3)) u8 {
        \\    if (row) |r| return r.data[2];
        \\    return 5;
        \\}
        \\fn forward(comptime n: usize, row: ?Row(n)) u8 { return read(row); }
        \\export fn start() u8 {
        \\    return forward(3, null) + forward(3, .{ .data = .{ 1, 2, 37 } });
        \\}
    , "start", 42);
}

test "indirect optional fields preserve the selected slot and its const child" {
    var s = Session.init(gpa);
    defer s.deinit();
    const helpers =
        \\fn copy(dst: anytype, src: anytype) void { dst.* = src.*; }
        \\fn bind(dst: anytype, src: anytype) void { dst.* = src; }
        \\fn clear(dst: anytype) void { dst.* = null; }
    ;
    const init =
        \\    const Item = struct { n: u32 };
        \\    const Box = struct { a: *const ?*const Item, b: *const ?*const Item };
        \\    var box = Box{ .a = &&.{ .n = 42 }, .b = &null };
    ;
    const head = helpers ++ "export fn start() u32 {" ++ init;
    const slot =
        \\    var h = box.b.*;
        \\    bind(&box.b, &h);
    ;
    try tests.checkSource(&s, head ++
        \\    const empty = Box{ .a = &null, .b = &null };
        \\    copy(&@field(box, "b"), &box.a);
        \\    copy(&box.a, &empty.b);
        \\    if (box.a.* != null) return 1;
        \\    return box.b.*.?.n;
        \\}
    , "start", 42);
    try tests.checkSource(&s, head ++ slot ++
        \\    const saved = box.b;
        \\    if (saved.* != null) return 1;
        \\    h = box.a.*;
        \\    return saved.*.?.n;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "copy(&box.b, &box.a); clear(box.a); return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "const frozen = box; copy(&frozen.a, &box.b); return 0; }", "start"));

    const save = helpers ++ "fn save(addr: usize) u32 {" ++ init;
    const publish =
        \\    const out: *Box = @ptrFromInt(addr);
        \\    copy(&out.a, &box.b);
        \\    return 42;
        \\}
        \\export fn start() u32 {
        \\    var words: [2]usize = undefined;
        \\    return save(@intFromPtr(&words));
        \\}
    ;
    try tests.checkSource(&s, save ++ publish, "start", 42);
    try tests.checkSource(&s, save ++ slot ++ publish, "start", 42);
}

test "optional result carries an aligned pointer through an outer import alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Outer = struct {
        \\    const H = @import("data.zig").Header;
        \\    const Inner = struct {
        \\        const Message = struct { header: *align(4) H };
        \\        fn get(h: *align(4) H, present: bool) ?Message {
        \\            if (!present) return null;
        \\            return .{ .header = h };
        \\        }
        \\    };
        \\};
        \\export fn start() u32 {
        \\    var h = @import("data.zig").Header{ .n = 23, .x = 5 };
        \\    if (Outer.Inner.get(&h, false) != null) return 1;
        \\    const msg = Outer.Inner.get(&h, true) orelse return 2;
        \\    return msg.header.n;
        \\}
    };
    var data: Session.Source = .{ .path = "data.zig", .bytes = "pub const Header = extern struct { n: u32, x: u8 };" };
    try tests.checkFiles(&s, &.{ root, data }, "start", 23);
    data.bytes = "pub const Header = extern struct { x: u32, n: u32 };";
    try tests.checkFiles(&s, &.{ root, data }, "start", 23);
}

test "a reflected pointer field keeps its anonymous child and writable slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn bump(out: anytype) void {
        \\    switch (@typeInfo(@TypeOf(out.*))) {
        \\        .pointer => {
        \\            const p = out.*;
        \\            bump(p);
        \\            out.* = p;
        \\        },
        \\        .@"struct" => |info| inline for (info.field_names) |name| bump(&@field(out, name)),
        \\        .int => out.* += 1,
        \\        else => unreachable,
        \\    }
        \\}
        \\export fn start() u32 {
        \\    const S = struct { foo: *struct { a: u32 = 37, b: u32 } };
        \\    var p: @typeInfo(@FieldType(S, "foo")).pointer.child = .{ .b = 3 };
        \\    var x: S = .{ .foo = &p };
        \\    bump(&x);
        \\    return p.a + p.b;
        \\}
    , "start", 42);
}

test "an optional pointer field accepts a literal of its anonymous child" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u32 {
        \\    const S = struct { foo: ?*const struct { a: u32 = 39, b: u32 } };
        \\    var x: S = .{ .foo = null };
        \\    x.foo = &.{ .b = 3 };
        \\    return x.foo.?.a + x.foo.?.b;
        \\}
    , "start", 42);
}

test "a generic update initializes and then borrows an optional record field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fill(out: anytype, n: u32) void {
        \\    if (@TypeOf(out.*) == u32) {
        \\        out.* = n;
        \\        return;
        \\    }
        \\    switch (@typeInfo(@TypeOf(out.*))) {
        \\        .optional => |o| if (out.* != null) fill(&out.*.?, n) else {
        \\            var tmp: o.child = undefined;
        \\            fill(&tmp, n);
        \\            out.* = tmp;
        \\        },
        \\        .@"struct" => {
        \\            out.* = .{ .b = 0 };
        \\            fill(&out.b, n);
        \\        },
        \\        else => unreachable,
        \\    }
        \\}
        \\export fn start() u32 {
        \\    const S = struct { foo: ?struct { a: u32 = 34, b: u32 } };
        \\    var x: S = .{ .foo = null };
        \\    fill(&x.foo, 3);
        \\    const first = x.foo.?.b;
        \\    fill(&x.foo, 5);
        \\    return first + x.foo.?.a + x.foo.?.b;
        \\}
    , "start", 42);
}

test "a generic update of an optional local preserves earlier snapshots" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { x: u32, y: u32 };
        \\fn update(out: anytype, n: u32) void {
        \\    if (@TypeOf(out.*) != ?Item) unreachable;
        \\    if (out.* != null) {
        \\        out.*.?.y = n;
        \\    } else {
        \\        out.* = .{ .x = 30, .y = n };
        \\    }
        \\}
        \\export fn start() u32 {
        \\    var item: ?Item = null;
        \\    update(&item, 5);
        \\    const before = item;
        \\    update(&item, 7);
        \\    return before.?.y + item.?.x + item.?.y;
        \\}
    , "start", 42);
}

test "pointers to distinct null optional locals retain their identity in fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const Item = struct { x: u32 };
        \\        const Box = struct { ptr: *?Item };
        \\    };
        \\    var a: ?S.Item = null;
        \\    var b: ?S.Item = null;
        \\    const box: S.Box = .{ .ptr = &a };
        \\    return @intFromBool(box.ptr == &a and box.ptr != &b);
        \\}
    , "start", 1);
}

test "intCast takes the payload type of an optional variable" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn pick(n: usize) u16 {
        \\    var result: ?u16 = null;
        \\    if (n != 0) result = @intCast(
    ;
    const tail =
        \\);
        \\    return result orelse 7;
        \\}
        \\export fn start() u16 {
        \\    return pick(0) + pick(512);
        \\}
    ;
    try tests.checkSource(&s, head ++ "n" ++ tail, "start", 519);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "n == 1" ++ tail, "start"));
}

test "truncate takes the payload type of an optional field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Context = struct { address: ?usize = null, low: ?u8 = null };
        \\export fn start() u8 {
        \\    var ctx = Context{};
        \\    ctx.address = @truncate(0xccddccdd_ccddcc2a);
        \\    if (ctx.address.? != 0xccddccdd_ccddcc2a) return 1;
        \\    ctx.low = @truncate(ctx.address.?);
        \\    return ctx.low.?;
        \\}
    , "start", 42);
}

test "optional record copies the tail of an array field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Input = struct { bytes: [6]u8, port: u16 };
        \\const Output = struct { bytes: [4]u8, port: u16 };
        \\fn tail(x: Input) ?Output {
        \\    return if (x.bytes[0] == 7) .{ .bytes = x.bytes[2..].*, .port = x.port } else null;
        \\}
        \\fn read(n: u8) u16 {
        \\    const y = tail(.{ .bytes = .{ n, 6, 5, 4, 3, 2 }, .port = 300 }) orelse return 1;
        \\    return y.port + y.bytes[0] + y.bytes[3];
        \\}
        \\export fn start() u16 {
        \\    return read(7) + read(0) + (comptime read(7));
        \\}
    , "start", 615);
}

test "nested entry in a fallible iterator" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = packed struct(u16) { ready: bool, _: u15 };
        \\const Iter = struct {
        \\    n: u8,
        \\    fn next(self: *Iter) !?Entry {
        \\        if (self.n == 0) return null;
        \\        self.n -= 1;
        \\        const flags: Flags = @bitCast(@as(u16, 1));
        \\        return .{ .value = self.n, .flags = flags };
        \\    }
        \\    const Entry = struct { value: u8, flags: Flags };
        \\};
        \\fn run() !u8 {
        \\    var it = Iter{ .n = 43 };
        \\    while (try it.next()) |entry| if (entry.flags.ready) return entry.value;
        \\    return 2;
        \\}
        \\export fn start() u8 { return run() catch 1; }
    , "start", 42);
}

test "chained optional navigation tests the final link" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { key: u8, next: ?*Node };
        \\const List = struct { first: ?*Node };
        \\fn endsHere(list: List) bool {
        \\    return list.first.?.next.?.next == null;
        \\}
        \\export fn start() u8 {
        \\    var tail = Node{ .key = 42, .next = null };
        \\    var middle = Node{ .key = 23, .next = &tail };
        \\    var head = Node{ .key = 7, .next = &middle };
        \\    const list = List{ .first = &head };
        \\    if (endsHere(list)) return 1;
        \\    const key = list.first.?.next.?.next.?.key;
        \\    middle.next = null;
        \\    if (!endsHere(list)) return 2;
        \\    return key;
        \\}
    , "start", 42);
}

test "chained orelse on methods skips later calls and preserves enum identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = enum {
        \\    empty, first, second, forbidden,
        \\    fn get(self: Item) ?Item {
        \\        if (self == .forbidden) unreachable;
        \\        return if (self == .empty) null else self;
        \\    }
        \\    fn fallback(a: Item, b: Item) Item {
        \\        if (a != .empty or b != .empty) unreachable;
        \\        return .empty;
        \\    }
        \\};
    ;
    try tests.checkSource(&s, head ++
        \\fn choose(a: Item, b: Item) Item {
        \\    return a.get() orelse b.get() orelse .fallback(a, b);
        \\}
        \\export fn start() u8 {
        \\    if (choose(.first, .forbidden) != .first) return 1;
        \\    if (choose(.empty, .second) != .second) return 2;
        \\    if (choose(.empty, .empty) != .empty) return 3;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++
        \\const Other = enum { empty, first, second, forbidden };
        \\fn other() ?Other { return .second; }
        \\fn choose(a: Item) Item { return a.get() orelse other() orelse Item.empty; }
        \\export fn start() u8 { return @backingInt(choose(.empty)); }
    , "start"));
}

test "generic optional result wraps an optional integer argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(comptime T: type, value: T, present: bool) ?T {
        \\    if (!present) return null;
        \\    return value;
        \\}
        \\export fn start() u8 {
        \\    if (pick(?u32, null, false) != null) return 1;
        \\    if (pick(?u32, null, true).? != null) return 2;
        \\    if (pick(?u32, 0, true).?.? != 0) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "generic slice pop distinguishes empty from a null element and zero" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn List(comptime T: type) type { return Make(T, null); }
        \\const Mode = enum { special };
        \\fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        items: Slice,
        \\        fn init() @This() { return .{ .items = &[_]T{} }; }
        \\        fn pop(self: *@This()) ?T {
        \\            if (self.items.len == 0) return null;
        \\            const value = self.items[self.items.len - 1];
        \\            self.items[self.items.len - 1] = undefined;
        \\            self.items.len -= 1;
        \\            return value;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var data = [_]?u32{ null, 0, 0xffffffff };
        \\    var list = List(?u32).init();
        \\    list.items = &data;
        \\    if (list.pop().? != @as(u32, 0xffffffff)) return 1;
        \\    if (list.pop().? != @as(u32, 0)) return 2;
        \\    if (list.pop().? != null) return 3;
        \\    if (list.pop() != null) return 4;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a statement switch captures payloads from an optional union field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { a: usize, b: usize };
        \\const Kind = enum(u32) { first, second };
        \\const Value = union(enum) { none, pair: Pair, kind: Kind };
        \\const Box = struct { item: ?Value };
        \\fn read(box: Box) u8 {
        \\    var n: u8 = 1;
        \\    if (box.item) |item| {
        \\        switch (item) {
        \\            .none => {},
        \\            .pair => |p| { n = @intCast(p.b); },
        \\            .kind => |k| { n = if (k == .second) 9 else 3; },
        \\        }
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    return read(.{ .item = .{ .pair = .{ .a = 7, .b = 32 } } }) +
        \\        read(.{ .item = .{ .kind = .second } }) + read(.{ .item = null });
        \\}
    , "start", 42);
}

test "generic optional returns preserve all five words through signed negation" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn maybe(comptime T: type, present: bool) ?T {
        \\    if (!present) return null;
        \\    return @as(T, (1 << 256) + 3);
        \\}
        \\export fn start() u8 {
        \\    if (maybe(i258, false) != null) return 1;
        \\    const n = maybe(i258, true) orelse return 2;
        \\    if (-n != -(1 << 256) - 3) return 3;
        \\    return 0;
        \\}
    , "start", 0);
}

test "an immediate tuple borrows an optional capture with recursive record links" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn Box(comptime Key: type) type {
        \\    return struct {
        \\        const Item = struct { key: Key, parent: ?*Item, links: [2]?*Item };
        \\        fn pick(item: *Item, present: bool) ?*Item {
        \\            if (present) return item;
        \\            return null;
        \\        }
        \\    };
        \\}
        \\const B = Box(u8);
        \\const ItemType = B.Item;
        \\inline fn compare(a: anytype, b: anytype) u8 {
        \\    if (a) |left| {
        \\        if (b != null) return 0;
        \\        return consume(.{left});
        \\    } else if (b) |right| return consume(.{right});
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    var items: [2]ItemType = undefined;
        \\    items[0].key = 12;
        \\    items[1].key = 30;
        \\    const empty = B.pick(&items[0], false);
        \\    return compare(B.pick(&items[0], true), empty) + compare(empty, B.pick(&items[1], true));
        \\}
        \\fn consume(args: anytype) u8 {
    ;
    try tests.checkSource(&s, head ++ "return args[0].key; }", "start", 42);
    try tests.checkSource(&s, head ++ "saved = @intFromPtr(args[0]); return 0; } var saved: usize = 0;", "start", 0);
}

test "generic peers forward optional factory pointers, pointers and null" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn Box(comptime Key: type) type {
        \\    return struct {
        \\        const Item = struct { key: Key };
        \\        fn pick(item: *Item, present: bool) ?*Item {
        \\            if (present) return item;
        \\            return null;
        \\        }
        \\        fn view(item: *Item) ?*const Item { return item; }
        \\    };
        \\}
        \\const B = Box(u8);
        \\const ItemType = B.Item;
        \\inline fn equal(a: anytype, b: anytype) bool {
        \\    const T = @TypeOf(a, b);
        \\    return same(T, a, b);
        \\}
        \\fn same(comptime T: type, a: T, b: T) bool { return a == b; }
        \\inline fn readOnly(a: anytype, b: anytype) bool {
        \\    const Child = @typeInfo(@TypeOf(a, b)).optional.child;
        \\    return @typeInfo(Child).pointer.attrs.@"const";
        \\}
    ;
    try tests.checkSource(&s, head ++
        \\export fn start() u8 {
        \\    var items: [2]ItemType = undefined;
        \\    const a = B.pick(&items[0], true);
        \\    const b = B.pick(&items[1], false);
        \\    if (!equal(null, b) or equal(a, null)) return 1;
        \\    if (!equal(a, &items[0]) or equal(&items[1], a)) return 2;
        \\    if (equal(a, b) or !equal(a, a)) return 3;
        \\    const c = B.view(&items[0]);
        \\    if (readOnly(a, null) or !readOnly(c, a) or !readOnly(a, c)) return 4;
        \\    if (!equal(a, c)) return 5;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++
        \\const Other = Box(i8);
        \\const OtherItem = Other.Item;
        \\export fn start() u8 {
        \\    var left: [1]ItemType = undefined;
        \\    var right: [1]OtherItem = undefined;
        \\    return @intFromBool(equal(B.pick(&left[0], true), Other.pick(&right[0], true)));
        \\}
    , "start"));
}

test "optional pointer results preserve a factory's captured element type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const lib = @import("lib.zig");
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        items: []const lib.Item(T),
        \\        cached: ?*const lib.Item(T) = null,
        \\        fn get(self: *@This()) ?*const lib.Item(
    ;
    const tail =
        \\) {
        \\            if (self.cached) |item| return item;
        \\            for (self.items) |*item| {
        \\                self.cached = item;
        \\                return item;
        \\            }
        \\            return null;
        \\        }
        \\    };
        \\}
        \\export fn start() u16 {
        \\    const items = [_]lib.Item(u8){.{ .value = 42 }};
        \\    var box = Box(u8){ .items = &items };
        \\    _ = box.get();
        \\    return box.get().?.value;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "T" ++ tail },
        .{ .path = "lib.zig", .bytes = "pub fn Item(comptime T: type) type { return struct { value: T }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = head ++ "u16" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a nested record method calls its factory's helper returning an optional self pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime Key: type) type {
        \\    return struct {
        \\        const Item = struct {
        \\            key: Key,
        \\            fn pick(self: *Item) ?*Item { return select(self, 0); }
        \\        };
        \\        fn select(item: *Item, side: u1) ?*Item {
        \\            if (side != 0) return null;
        \\            return item;
        \\        }
        \\    };
        \\}
        \\const B = Box(u8);
        \\const ItemType = B.Item;
        \\export fn start() u8 {
        \\    var items: [1]ItemType = undefined;
        \\    items[0].key = 42;
        \\    const item = &items[0];
        \\    return item.pick().?.key;
        \\}
    , "start", 42);
}

test "a factory method assigns an optional link to its own record type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn List(comptime Key: type) type {
        \\    return struct {
        \\        const Node = struct { key: Key, next: ?*Node, children: [2]?*Node };
        \\        fn link(node: *Node, next: ?*Node) void {
        \\            node.next = next;
        \\            node.children = [_]?*Node{ null, null };
        \\        }
        \\    };
        \\}
        \\const L = List(u8);
        \\const Item = L.Node;
        \\export fn start() u8 {
        \\    var items: [2]Item = undefined;
        \\    items[1].key = 42;
        \\    L.link(&items[0], &items[1]);
        \\    const key = items[0].next.?.key;
        \\    if (items[0].children[0] != null or items[0].children[1] != null) return 2;
        \\    var other: Item = undefined;
        \\    other.key = 17;
        \\    L.link(&items[0], &other);
        \\    if (items[0].next.?.key != 17) return 3;
        \\    L.link(&items[0], null);
        \\    if (items[0].next != null) return 1;
        \\    return key;
        \\}
    , "start", 42);
}

test "a factory method borrows an optional pointer array slot or a field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Tree(comptime Key: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Node = struct { key: Key, links: [2]?*Node };
        \\        root: ?*Node,
        \\        fn put(self: *Self, parent: ?*Node, node: *Node) void {
        \\            const link = if (parent) |p| &p.links[@intFromBool(node.key > p.key)] else &self.root;
        \\            if (link.* != null) return;
        \\            link.* = node;
        \\        }
        \\    };
        \\}
        \\const T = Tree(u8);
        \\const Item = T.Node;
        \\export fn start() u8 {
        \\    var tree: T = .{ .root = null };
        \\    var items: [2]Item = undefined;
        \\    items[0].key = 10;
        \\    items[0].links[0] = null;
        \\    items[0].links[1] = null;
        \\    items[1].key = 42;
        \\    tree.put(null, &items[0]);
        \\    if (tree.root == null) return 2;
        \\    tree.put(&items[0], &items[1]);
        \\    if (items[0].links[0] != null) return 1;
        \\    return items[0].links[1].?.key;
        \\}
    ;
    const image = try s.compile(source, "start");
    defer gpa.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "start", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    for ([_][2][]const u8{ .{ "self: *Self", "self: *const Self" }, .{ "parent: ?*Node", "parent: ?*const Node" } }) |edit| {
        const readonly = try std.mem.replaceOwned(u8, gpa, source ++ "\x00", edit[0], edit[1]);
        defer gpa.free(readonly);
        try testing.expectError(error.TypeMismatch, s.begin(readonly[0 .. readonly.len - 1 :0], "start"));
    }
}

test "a slice iterator returns optional pointers to linked records" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Iterator(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        items: []T,
        \\        index: usize,
        \\        fn init(items: []T) Self {
        \\            return Self{
        \\                .items = items,
        \\                .index = last: {
        \\                    if (items.len == 0) break :last 0;
        \\                    var pair = [_]usize{ 0, items.len };
        \\                    while (pair[1] > 1) {
        \\                        const old = pair;
        \\                        pair = [_]usize{ old[1] - 1, old[0] };
        \\                    }
        \\                    break :last pair[0];
        \\                },
        \\            };
        \\        }
        \\        fn next(self: *Self) ?*T {
        \\            if (self.index >= self.items.len) return null;
        \\            defer self.index += 1;
        \\            return &self.items[self.index];
        \\        }
        \\    };
        \\}
        \\const Node = struct { key: u8, parent: ?*Node };
        \\const It = Iterator(Node);
        \\export fn start() u8 {
        \\    var items: [2]Node = undefined;
        \\    var it = It.init(&items);
        \\    const child = it.next().?;
        \\    child.key = 42;
        \\    if (it.next() != null) return 1;
        \\    return items[1].key;
        \\}
    ;
    const image = try s.compile(source, "start");
    defer gpa.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "start", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "an optional pointer fallback in a loop rechecks both links" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Tree(comptime Key: type) type {
        \\    return struct {
        \\        const Node = struct { key: Key, links: [2]?*Node };
        \\        fn drain(node: *Node) u8 {
        \\            var result: u8 = 0;
        \\            while (node.links[0] orelse node.links[1]) |child| {
        \\                result = result * 10 + child.key;
        \\                node.links[@intFromBool(node.links[0] == null)] = null;
        \\            }
        \\            return result;
        \\        }
        \\    };
        \\}
        \\const T = Tree(u8);
        \\const Item = T.Node;
        \\export fn start() u8 {
        \\    var items: [3]Item = undefined;
        \\    items[1].key = 4;
        \\    items[2].key = 2;
        \\    items[0].links[0] = &items[1];
        \\    items[0].links[1] = &items[2];
        \\    return T.drain(&items[0]);
        \\}
    ;
    const image = try s.compile(source, "start");
    defer gpa.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "start", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "a labeled argument can exit through consecutive orelse bindings" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(right: bool) u8 { return if (right) 10 else 1; }
        \\fn pick(a: ?u8, b: ?u8) u8 {
        \\    return choose(side: {
        \\        const left = a orelse break :side true;
        \\        const right = b orelse break :side false;
        \\        break :side left < right;
        \\    });
        \\}
        \\export fn start() u8 {
        \\    return pick(null, null) * 3 + pick(4, null) + pick(2, 4) + pick(4, 2);
        \\}
    , "start", 42);
}

test "copying an incoming array of optional record links snapshots the slots" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Tree(comptime Key: type) type {
        \\    return struct {
        \\        const Node = struct { key: Key, links: [2]?*Node };
        \\        fn copy(dst: *Node, src: *Node) void {
        \\            dst.links = src.links;
        \\            src.links[1] = null;
        \\        }
        \\    };
        \\}
        \\const T = Tree(u8);
        \\const Item = T.Node;
        \\export fn start() u8 {
        \\    var items: [3]Item = undefined;
        \\    items[0].links[0] = null;
        \\    items[0].links[1] = &items[2];
        \\    T.copy(&items[1], &items[0]);
        \\    items[2].key = 42;
        \\    if (items[1].links[0] != null or items[0].links[1] != null) return 1;
        \\    return items[1].links[1].?.key;
        \\}
    ;
    const image = try s.compile(source, "start");
    defer gpa.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "start", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "factory method writes an optional record pointer through a reference" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime Key: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Item = struct { key: Key };
        \\        fn find(_: *Self, root: ?*Item, out: *?*Item) ?*Item {
        \\            out.* = null;
        \\            if (root) |item| out.* = item;
        \\            return root;
        \\        }
        \\        fn run(self: *Self, root: *Item) u8 {
        \\            var out: ?*Item = undefined;
        \\            const found = self.find(root, &out);
        \\            if (found != out) return 1;
        \\            const key = out.?.key;
        \\            _ = self.find(null, &out);
        \\            if (out != null) return 2;
        \\            return key;
        \\        }
        \\    };
        \\}
        \\const T = Table(u8);
        \\const ItemType = T.Item;
        \\export fn start() u8 {
        \\    var items: [1]ItemType = undefined;
        \\    items[0].key = 42;
        \\    var table = T{};
        \\    return table.run(&items[0]);
        \\}
    , "start", 42);
}

test "reverse through an optional record pointer field address" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { key: u8, next: ?*Node };
        \\const List = struct { count: usize, first: ?*Node };
        \\fn reverse(indirect: *?*Node) void {
        \\    if (indirect.* == null) return;
        \\    var current: *Node = indirect.*.?;
        \\    while (current.next) |next| {
        \\        current.next = next.next;
        \\        next.next = indirect.*;
        \\        indirect.* = next;
        \\    }
        \\}
        \\fn remove(list: *List, node: *const Node) void {
        \\    var cur = list.first.?;
        \\    while (cur.next != node) cur = cur.next.?;
        \\    cur.next = node.next;
        \\}
        \\export fn start() u8 {
        \\    var tail = Node{ .key = 42, .next = null };
        \\    var head = Node{ .key = 7, .next = &tail };
        \\    var list = List{ .count = 2, .first = &head };
        \\    reverse(&list.first);
        \\    if (list.count != 2 or list.first.?.next.?.key != 7 or head.next != null) return 1;
        \\    remove(&list, &head);
        \\    if (tail.next != null) return 2;
        \\    return list.first.?.key;
        \\}
    , "start", 42);
}

test "optional record pointer references preserve slot constness and payload type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const Node = struct { n: u8 }; ";
    const tail = "export fn start() u8 { var slot: ?*Node = null; set(&slot); return 42; }";
    const field = head ++ "const Other = struct { n: u8 }; const Box = struct { slot: ?*Node }; ";
    const call = "export fn start() u8 { var box = Box{ .slot = null }; set(&box.slot); return 42; }";
    inline for (.{ "*?*const Node", "*?*Other", "**Node" }) |ptr| {
        try testing.expectError(error.TypeMismatch, s.compile(field ++ "fn set(_: " ++ ptr ++ ") void {}" ++ call, "start"));
    }
    try testing.expectError(error.TypeMismatch, s.compile(field ++
        "fn set(p: *?*Node) void { p.* = null; }" ++
        "export fn start() u8 { const box = Box{ .slot = null }; set(&box.slot); return 42; }", "start"));
    try tests.checkSource(&s, head ++
        "fn read(p: *const ?*Node) ?*Node { return p.*; }" ++
        "fn set(p: *?*Node) void { p.* = read(p); }" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++
        "fn set(p: *const ?*Node) void { p.* = null; }" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(head ++
        "fn clear(p: *?*Node) void { p.* = null; }" ++
        "fn set(p: *const ?*Node) void { clear(p); }" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(head ++
        "fn set(p: *?*const Node) void { p.* = null; }" ++ tail, "start"));
    const save = head ++ "fn save(p: *?*Node, node: *Node) void { p.* = node; }";
    const forward = "fn set(p: *?*Node) void { var node: Node = undefined; save(p, &node); }" ++ tail;
    try tests.checkSource(&s, head ++ "fn save(p: *?*Node, _: *Node) void { p.* = null; }" ++ forward, "start", 42);
    try tests.checkSource(&s, save ++ forward, "start", 42);
}

test "a factory entry forwards its optional sibling pointer to the parent method" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime Key: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Item = struct { key: Key };
        \\        const Entry = struct {
        \\            table: *Self,
        \\            item: ?*Item,
        \\            fn replace(self: *Entry, next: ?*Item) void {
        \\                if (self.item) |old| {
        \\                    if (next) |new| self.table.copy(old, new);
        \\                }
        \\            }
        \\        };
        \\        fn copy(_: *Self, old: *Item, new: *Item) void { new.key = old.key; }
        \\        fn entry(self: *Self, item: ?*Item) Entry { return .{ .table = self, .item = item }; }
        \\    };
        \\}
        \\const T = Table(u8);
        \\const ItemType = T.Item;
        \\export fn start() u8 {
        \\    var table = T{};
        \\    var items: [2]ItemType = undefined;
        \\    items[0].key = 42;
        \\    items[1].key = 9;
        \\    var empty = table.entry(null);
        \\    empty.replace(&items[1]);
        \\    if (items[1].key != 9) return 1;
        \\    var entry = table.entry(&items[0]);
        \\    entry.replace(&items[1]);
        \\    return items[1].key;
        \\}
    , "start", 42);
}

test "optional pointer diagnostics distinguish typed payloads, null addresses and cast operands" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    var dst: ?*const anyopaque = null;
        \\    dst = @as(?u32, 42);
        \\    return 0;
        \\}
    , "start"));
    try testing.expectEqual(11, s.diagnostic.?.location.column);
    try testing.expectEqualStrings("expected type '?*const anyopaque', found '?u32'", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("optional type child 'u32' cannot cast into optional type child '*const anyopaque'", s.diagnostic.?.notes[0].message);

    try testing.expectError(error.TypeMismatch, s.begin(
        \\const bad: *const u32 = null;
        \\export fn start() usize { return @sizeOf(@TypeOf(bad)); }
    , "start"));
    try testing.expectEqual(1, s.diagnostic.?.location.line);
    try testing.expectEqual(25, s.diagnostic.?.location.column);
    try testing.expectEqualStrings("expected type '*const u32', found '@TypeOf(null)'", s.diagnostic.?.reason.lowering);

    const prefix = "const p: ?*const u16 = null;\nexport fn start() u8 {\n    ";
    const suffix = " return 0; }";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "_ = @as(*const u64, @alignCast(@ptrCast(p)));" ++ suffix, "start"));
    try testing.expectEqual(45, s.diagnostic.?.location.column);
    try testing.expectEqualStrings("null pointer casted to type '*const u64'", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "_ = @volatileCast(@constCast(true));" ++ suffix, "start"));
    try testing.expectEqual(34, s.diagnostic.?.location.column);
    try testing.expectEqualStrings("expected pointer type, found 'bool'", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const q: ?*u64 = @constCast(@ptrCast(p)); _ = q;" ++ suffix, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("@ptrCast increases pointer alignment", d.reason.lowering);
    try testing.expectEqual(22, d.location.column);
    try testing.expectEqual(42, d.notes[0].location.column);
    try testing.expectEqualStrings("'?*const u16' has alignment '2'", d.notes[0].message);
    try testing.expectEqualStrings("'?*u64' has alignment '8'", d.notes[1].message);
    try testing.expectEqualStrings("use @alignCast to assert pointer alignment", d.notes[2].message);

    try tests.checkSource(&s,
        \\const p: ?*const u8 = null;
        \\export fn start() u8 {
        \\    var erased: ?*const anyopaque = undefined;
        \\    erased = p;
        \\    const aligned: ?*f32 = @ptrCast(@alignCast(@addrSpaceCast(@constCast(@volatileCast(p)))));
        \\    if (aligned != null or erased != null) return 1;
        \\    var n: u8 = 42;
        \\    const v: *const volatile u8 = &n;
        \\    return @constCast(@volatileCast(v)).*;
        \\}
    , "start", 42);
}

test "optional tuple peers retain their type through generic arguments" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn split(comptime T: type, ok: bool, text: []const T) ?struct { []const T, []const T } {
        \\    if (!ok) return null;
        \\    return .{ text[0..1], text[1..] };
        \\}
        \\fn read(pair: struct { []const u8, []const u8 }, left: bool) u8 {
        \\    const first = pair[0];
        \\    const second = pair[1];
    ;
    const tail =
        \\    return if (left) first[0] else second[0];
        \\}
        \\fn score(comptime T: type, a: T, b: T) u8 {
        \\    if (a) |x| return read(x, true);
        \\    if (b) |x| return read(x, false);
        \\    return 3;
        \\}
        \\inline fn compare(a: anytype, b: anytype) u8 {
        \\    const T = @TypeOf(a, b);
        \\    return score(T, a, b);
        \\}
        \\export fn start() u8 {
        \\    const present = split(u8, true, "AB");
        \\    return compare(null, split(u8, false, "abc")) + compare(null, present) + compare(present, null);
        \\}
    ;
    try tests.checkSource(&s, source ++ tail, "start", 134);
    try testing.expectError(error.UnsupportedBody, s.compile(source ++ "second[0] = 0;" ++ tail, "start"));
}

test "tuple arguments publish both static and local slice addresses" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\var saved: usize = 0;
        \\fn publish(pair: struct { []const u8, []const u8 }) u8 {
        \\    const second = pair[1];
        \\    saved = @intFromPtr(second.ptr);
        \\    return second[0];
        \\}
        \\export fn start() u8 {
        \\    var unrelated = [_]u8{10};
        \\    saved = @intFromPtr(&unrelated);
    ;
    try tests.checkSource(&s, prefix ++ "return publish(.{ \"abc\", \"*\" }); }", "start", 42);
    try tests.checkSource(&s, prefix ++ "var bytes = [_]u8{17}; return publish(.{ \"abc\", &bytes }); }", "start", 17);
}

test "orelse with a final conditional exit has no void peer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { x: usize, y: usize };
        \\fn read(item: ?Item, flag: bool) usize {
        \\    const entry = item orelse {
        \\        if (flag) { return 7; } else { return 5; }
        \\    };
        \\    return entry.y;
        \\}
        \\export fn start() usize {
        \\    return read(.{ .x = 2, .y = 30 }, false) + read(null, true) + read(null, false);
        \\}
    , "start", 42);
}

test "word-sized optional array elements keep a separate presence byte" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(a: [32]?usize, i: usize) usize { return a[i] orelse 1; }
        \\fn check(i: usize) u8 {
        \\    if (@sizeOf(?usize) != 16 or @alignOf(?usize) != 8) return 2;
        \\    if (@sizeOf([32]?usize) != 512 or @alignOf([32]?usize) != 8) return 3;
        \\    var a: [32]?usize = @splat(null);
        \\    a[i] = 0xffffffffffffffff;
        \\    a[i + 1] = 0;
        \\    const bytes: *const [512]u8 = @ptrCast(&a);
        \\    if (bytes[472] != 0 or bytes[488] != 1 or bytes[504] != 1) return 4;
        \\    if (a[i - 1] != null or a[i + 1].? != 0) return 5;
        \\    if (a[i]) |*v| {
        \\        if (v.* != 0xffffffffffffffff) return 6;
        \\        v.* = 42;
        \\    } else return 7;
        \\    a[i + 1] = null;
        \\    if (read(a, i + 1) != 1 or bytes[480] != 42) return 8;
        \\    return @intCast(read(a, i));
        \\}
        \\export fn start() u8 { return check(30); }
    , "start", 42);
}

test "indexed writes preserve presence in an array of optional qualified scalars" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tokens = struct { const Index = u32; };
        \\fn lookup(i: usize) u32 {
        \\    var opts: [3]?Tokens.Index = @splat(null);
        \\    opts[i] = 42;
        \\    return opts[0] orelse opts[2].?;
        \\}
        \\export fn start() u32 { return lookup(2); }
    , "start", 42);
}

test "while guard starts with an inlined iterator loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn next(n: *usize) ?usize {
        \\    while (n.* > 0) {
        \\        n.* -= 1;
        \\        if (n.* % 2 == 1) return n.*;
        \\    }
        \\    return null;
        \\}
        \\export fn start() usize {
        \\    var n: usize = 6;
        \\    var sum: usize = 0;
        \\    while (next(&n)) |i| sum += i;
        \\    return sum;
        \\}
    , "start", 9);
}

test "typed null retains the optional union argument's identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Part = union(enum) { a: []const u8, b: []const u8 };
        \\fn check(x: ?Part) u8 { return if (x == null) 42 else 1; }
    ;
    try tests.checkSource(&s, prefix ++
        \\export fn start() u8 {
        \\    if (check(.{ .a = "" }) != 1) return 2;
        \\    return check(@as(?Part, null));
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++
        \\const Other = union(enum) { a: []const u8, b: []const u8 };
        \\export fn start() u8 { return check(@as(?Other, null)); }
    , "start"));
}

test "generic optional union peers preserve absence and payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Part = union(enum) { a: []const u8, b: []const u8 };
        \\const Item = struct { part: ?Part };
        \\fn inner(comptime T: type, a: T, b: T) u8 {
        \\    switch (@typeInfo(@TypeOf(b))) {
        \\        .optional => {
        \\            if (a) |x| return x.a[0];
        \\            if (b) |y| return y.b[1];
        \\            return 3;
        \\        },
        \\        else => return 1,
        \\    }
        \\}
        \\inline fn pair(a: anytype, b: anytype) u8 {
        \\    const T = @TypeOf(a, b);
        \\    return inner(T, a, b);
        \\}
    ;
    try tests.checkSource(&s, prefix ++
        \\fn read(item: Item) u8 { return pair(@as(?Part, null), item.part); }
        \\export fn start() u8 {
        \\    if (read(.{ .part = null }) != 3) return 2;
        \\    var r: Item = .{ .part = null };
        \\    r.part = .{ .b = "ab" };
        \\    return read(r);
        \\}
    , "start", 'b');
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++
        \\const Other = union(enum) { a: []const u8, b: []const u8 };
        \\export fn start() u8 { return pair(@as(?Other, null), @as(?Part, null)); }
    , "start"));
}

test "wrapped results require an explicit unwrap in aggregate fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "struct", "union" }) |kind| {
        const prefix = "const Box = " ++ kind ++ " { n: u16 }; fn read() ?u16 { return 42; } export fn start() u16 { const b = Box{ .n = ";
        const suffix = " }; return b.n; }";
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "read()" ++ suffix, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqual(prefix.len - 2, d.span.main);
        try testing.expectEqualStrings("expected type 'u16', found '?u16'", d.reason.lowering);
        try testing.expectEqual(2, d.notes.len);
        try testing.expectEqualStrings("cannot convert optional to payload type", d.notes[0].message);
        try testing.expectEqualStrings("consider using '.?', 'orelse', or 'if'", d.notes[1].message);
        try tests.checkSource(&s, prefix ++ "read() orelse 0" ++ suffix, "start", 42);
    }
}

test "wrapped results do not expose payload fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ .{ "?", "optional", "'.?', 'orelse'" }, .{ "anyerror!", "error union", "'try', 'catch'" } }) |case| {
        inline for (.{ .{ "r", ".n += 1; }" }, .{ "_ = r", ".n; _ = &r; }" } }) |access| {
            const prefix = "const R = struct { n: u8 }; export fn start() void { var r: " ++ case[0] ++ "R = undefined; " ++ access[0];
            _ = try s.request("tmp.zig", null);
            try testing.expectError(error.TypeMismatch, s.supply(prefix ++ access[1]));
            const d = s.diagnostic.?;
            try testing.expectEqual(prefix.len, d.span.main);
            try testing.expectEqualStrings(case[1] ++ " type '" ++ case[0] ++ "tmp.R' does not support field access", d.reason.lowering);
            try testing.expectEqual(1, d.notes.len);
            try testing.expectEqualStrings("consider using " ++ case[2] ++ ", or 'if'", d.notes[0].message);
        }
    }
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\export fn start() u8 {
        \\    var r: ?R = undefined;
        \\    var e: anyerror!R = undefined;
        \\    r = R{ .n = 12 };
        \\    e = R{ .n = 30 };
        \\    const payload = e catch unreachable;
        \\    return r.?.n + payload.n;
        \\}
    , "start", 42);
}

test "wrapped results cannot coerce through comptime_int" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "?", "anyerror!" }) |wrapper| {
        inline for (.{ .{ "u16", "comptime_int" }, .{ "comptime_int", "u16" } }) |types| {
            const prefix = "comptime { const a: " ++ wrapper ++ types[0] ++ " = 7; const b: " ++ types[1] ++ " = ";
            _ = try s.request("tmp.zig", null);
            try testing.expectError(error.TypeMismatch, s.supply(prefix ++ "a; _ = b; }"));
            const d = s.diagnostic.?;
            try testing.expectEqual(prefix.len, d.span.main);
            try testing.expect(d.reason == .lowering);
            try testing.expectEqualStrings("expected type '" ++ types[1] ++ "', found '" ++ wrapper ++ types[0] ++ "'", d.reason.lowering);
            try testing.expectEqual(0, d.notes.len);
            const unwrap = if (wrapper[0] == '?') "a.?" else "a catch unreachable";
            try tests.checkSource(&s, prefix ++ unwrap ++ "; if (b != 7) @compileError(\"bad payload\"); } export fn start() u8 { return 0; }", "start", 0);
        }
    }
}

test "mutable orelse break bypasses the payload loop on null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn f(input: ?usize, limit: usize) usize {
        \\    const result = out: {
        \\        var n = input orelse break :out limit;
        \\        while (n < limit) n += 2;
        \\        break :out n + 3;
        \\    };
        \\    return result;
        \\}
        \\export fn start() usize {
        \\    if (f(null, 5) != 5 or f(2, 5) != 9) return 1;
        \\    return f(7, 5);
        \\}
    , "start", 10);
}

test "orelse in a union initializer preserves record pointer identity and constness" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Model = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\const Kind = union(enum) { empty, explicit:
    ;
    const tail =
        \\};
        \\const Box = struct { kind: Kind = .empty };
        \\fn choose(p: ?*const Model) u8 {
        \\    var b: Box = .{};
        \\    b.kind = .{ .explicit = p orelse return 2 };
        \\    return b.kind.explicit.n;
        \\}
        \\export fn answer() u8 { const m: Model = .{ .n = 40 }; return choose(&m) + choose(null); }
    ;
    try tests.checkSource(&s, head ++ "*const Model" ++ tail, "answer", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*Model" ++ tail, "answer"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*const Other" ++ tail, "answer"));
}

test "whole optional record stores preserve nested slices beside optional scalars" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Client = struct { names: []const []const u8, live: ?bool = null };
        \\const R = struct { client: ?Client = null };
        \\export fn start() u8 {
        \\    var r: R = .{};
        \\    r.client = Client{ .names = &.{"*"}, .live = false };
        \\    const c = r.client orelse return 1;
        \\    if (c.live orelse true) return 2;
        \\    return c.names[0][0];
        \\}
    , "start", 42);
}

test "optional record field stores a caught payload or a view of local bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = struct { n: usize, pre: ?[]const u8 = null };
        \\const Box = struct { item: ?Item = null };
        \\fn make(ok: bool) error{Bad}!Item { if (!ok) return error.Bad; return .{ .n = 40 }; }
        \\fn read(ok: bool) u8 {
        \\    var b: Box = .{};
    ;
    const tail =
        \\    const item = b.item orelse return 1;
        \\    return @intCast(item.n);
        \\}
        \\export fn answer() u8 { return read(true) + read(false); }
    ;
    try tests.checkSource(&s, head ++ "b.item = make(ok) catch |err| switch (err) { error.Bad => return 2 };" ++ tail, "answer", 42);
    const local =
        \\    var bytes: [1]u8 = .{40};
        \\    bytes[0] += @intFromBool(ok);
        \\    const value = Item{ .n = 40, .pre = &bytes };
        \\    b.item = value;
    ;
    try tests.checkSource(&s, head ++ local ++ tail, "answer", 80);
}

test "optional record field supplies the namespace for a conditional initializer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Other = struct { n: u8 };
        \\const Link = struct {
        \\    n: u8,
        \\    fn init(n: u8)
    ;
    const body =
        \\    { return .{ .n = n }; }
        \\};
        \\const Result = struct { link: ?Link = null };
        \\fn parse(input: ?u8) u8 {
        \\    const result: Result = .{ .link = if (input) |n| .init(n) else null };
        \\    if (result.link) |l| return l.n;
        \\    return 1;
        \\}
        \\export fn start() u8 { return parse(41) + parse(null); }
    ;
    try tests.checkSource(&s, head ++ " Link" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " Other" ++ body, "start"));
}

test "orelse joins a cached record pointer with a fallible labeled fallback" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { x: u8 };
        \\const Opt = struct { cached: ?*Item = null };
        \\fn get(p: *Item, fail: bool) error{Bad}!*Item {
        \\    if (fail) return error.Bad;
        \\    return p;
        \\}
        \\fn pick(o: Opt, p: *Item, fail: bool) error{Bad}!u8 {
        \\    const selected = o.cached orelse b: {
        \\        const bad = fail;
        \\        break :b try get(p, bad);
        \\    };
        \\    return selected.x;
        \\}
        \\export fn start() u8 {
        \\    var a = Item{ .x = 13 };
        \\    var b = Item{ .x = 29 };
        \\    const x = pick(.{ .cached = &a }, &b, true) catch return 1;
        \\    const y = pick(.{}, &b, false) catch return 2;
        \\    if (pick(.{}, &b, true)) |_| return 3 else |_| {}
        \\    return x + y;
        \\}
    , "start", 42);
}

test "optional nested record pointer joins a local fallback by declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Options = struct {
        \\    arch: []const u8 = "native",
        \\    diagnostics: ?*Diagnostics = null,
        \\    const Diagnostics = struct { n: u8 = 0 };
        \\};
        \\const Other = struct { n: u8 = 0 };
        \\fn parse(args: Options) u8 {
        \\    var dummy:
    ;
    const body =
        \\ = undefined;
        \\    const d = args.diagnostics orelse &dummy;
        \\    d.n = 42;
        \\    return d.n;
        \\}
        \\export fn start() u8 {
        \\    var d: Options.Diagnostics = undefined;
        \\    _ = parse(.{ .arch = "arm", .diagnostics = &d });
        \\    return d.n + parse(.{ .arch = "arm" });
        \\}
    ;
    try tests.checkSource(&s, head ++ " Options.Diagnostics" ++ body, "start", 84);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " Other" ++ body, "start"));
}

test "inline for distinguishes a null break from an empty fallback slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(n: u8, fallback: []const u8) ?[]const u8 {
        \\    return inline for (0..2) |i| {
        \\        if (n == i) break null;
        \\    } else fallback;
        \\}
        \\export fn start() u8 {
        \\    if (choose(1, "x") != null) return 1;
        \\    const some = choose(2, "") orelse return 2;
        \\    if (some.len != 0) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "comptime integer range errors distinguish the wrapper from its payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn start() u8 { const x: ";
    const suffix = "; _ = x; return 0; }";
    inline for (.{
        .{ "?u8", "256", "u8", "256" },
        .{ "anyerror!u8", "256", "u8", "256" },
        .{ "?i5", "-17", "i5", "-17" },
        .{ "error{Bad}!u3", "0x8", "u3", "8" },
        .{ "?usize", "-1", "usize", "-1" },
        .{ "?u8", "0x10000000000000000000000000000000000", "u8", "87112285931760246646623899502532662132736" },
    }) |case| {
        const before = prefix ++ case[0] ++ " = ";
        try testing.expectError(error.OutOfRange, s.compile(before ++ case[1] ++ suffix, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqual(before.len, d.span.main);
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings("expected type '" ++ case[0] ++ "', found 'comptime_int'", d.reason.lowering);
        try testing.expectEqual(1, d.notes.len);
        try testing.expectEqual(d.span, d.notes[0].span);
        try testing.expectEqualStrings("type '" ++ case[2] ++ "' cannot represent value '" ++ case[3] ++ "'", d.notes[0].message);
    }
    inline for (.{ "u8 = 256", "?u8 = @as(u8, 256)", "anyerror!u8 = @as(u8, 256)" }) |init| {
        const source = prefix ++ init ++ suffix;
        try testing.expectError(error.OutOfRange, s.compile(source, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqual(std.mem.find(u8, source, "256").?, d.span.main);
        try testing.expectEqual(256, d.reason.out_of_range.value);
        try testing.expectEqual(0, d.notes.len);
    }

    const shifted = prefix ++ "anyerror!u8 = 1 << 135" ++ suffix;
    try testing.expectError(error.OutOfRange, s.compile(shifted, "start"));
    try testing.expectEqual(std.mem.find(u8, shifted, "<<").?, s.diagnostic.?.span.main);
    try testing.expectEqualStrings("type 'u8' cannot represent value '43556142965880123323311949751266331066368'", s.diagnostic.?.notes[0].message);
    try testing.expectError(error.OutOfRange, s.compile(prefix ++ "u8 = 1 << 135" ++ suffix, "start"));
    try testing.expectEqualStrings("type 'u8' cannot represent integer value '43556142965880123323311949751266331066368'", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(0, s.diagnostic.?.notes.len);

    const nested = "export fn start() u8 { const x = @as(anyerror!?u8, 256); return (x catch null) orelse 0; }";
    try testing.expectError(error.OutOfRange, s.compile(nested, "start"));
    try testing.expectEqual(std.mem.find(u8, nested, "256").?, s.diagnostic.?.span.main);
    try testing.expectEqualStrings("expected type 'anyerror!?u8', found 'comptime_int'", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(0, s.diagnostic.?.notes.len);

    inline for (.{
        .{ "fn f() ?i5 { return -17; } export fn start() i8 { return f() orelse 0; }", "-17", "?i5", "function return type declared here" },
        .{ "fn f(x: anyerror!u8) u8 { return x catch 0; } export fn start() u8 { return f(256); }", "256", "!u8", "parameter type declared here" },
    }) |case| {
        try testing.expectError(error.OutOfRange, s.compile(case[0], "start"));
        const d = s.diagnostic.?;
        try testing.expectEqual(std.mem.find(u8, case[0], case[1]).?, d.span.main);
        try testing.expectEqual(2, d.notes.len);
        try testing.expectEqual(std.mem.find(u8, case[0], case[2]).?, d.notes[1].span.main);
        try testing.expectEqualStrings(case[3], d.notes[1].message);
    }
}

test "payload checks locate the operator, capture condition or try operand" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn start() u8 { ";
    inline for (.{
        .{ "return true orelse 0;", "orelse", "optional", "bool" },
        .{ "return false catch 0;", "catch", "error union", "bool" },
        .{ "if (@as(usize, 5)) |_| {} return 0;", "@as", "optional", "usize" },
        .{ "if (true) |_| {} else |_| {} return 0;", "true", "error union", "bool" },
        .{ "while (true) |_| {} else |_| {} return 0;", "true", "error union", "bool" },
        .{ "if (error.Foo) |_| {} else |_| {} return 0;", "error.Foo", "error union", "error{Foo}" },
        .{ "try false; return 0;", "false", "error union", "bool" },
    }) |case| {
        const source = prefix ++ case[0] ++ " }";
        try testing.expectError(error.TypeMismatch, s.compile(source, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqual(std.mem.find(u8, source, case[1]).?, d.span.main);
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings("expected " ++ case[2] ++ " type, found '" ++ case[3] ++ "'", d.reason.lowering);
        if (std.mem.startsWith(u8, case[0], "try")) try testing.expectEqualStrings("consider omitting 'try'", d.notes[0].message);
    }
    try tests.checkSource(&s, prefix ++ "if (null) |_| {} if (false) { try false; } return null orelse 42; }", "start", 42);
}

test "uncaptured conditions require bool even for a bool payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "if", "while" }) |keyword| {
        inline for (.{ "?bool", "anyerror!bool" }) |ty| {
            const source = "fn read() " ++ ty ++ " { return false; }\nexport fn start() u8 {\n" ++ keyword ++ " (read()) {} return 42; }";
            try testing.expectError(error.UnsupportedCondition, s.begin(source, "start"));
            const d = s.diagnostic.?;
            try testing.expectEqualStrings("expected type 'bool', found '" ++ ty ++ "'", d.reason.lowering);
            try testing.expectEqual(3, d.location.line);
            try testing.expectEqual(keyword.len + 7, d.location.column);
        }
    }
    try tests.checkSource(&s, "fn read() bool { return false; } export fn start() u8 { while (read()) {} return 42; }", "start", 42);
}

test "try checks the uncoerced operand before storing a typed initializer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn read() anyerror!u16 { return 42; } fn f() !u16 { const x: u16 = try ";
    const suffix = "; return x; } export fn start() u16 { return f() catch 0; }";
    inline for (.{ .{ "42", "comptime_int" }, .{ "try read()", "u16" } }) |case| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ case[0] ++ suffix, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings("expected error union type, found '" ++ case[1] ++ "'", d.reason.lowering);
        try testing.expectEqualStrings("consider omitting 'try'", d.notes[0].message);
        try testing.expectEqual(prefix.len, d.span.main);
    }
    try tests.checkSource(&s, prefix ++ "read()" ++ suffix, "start", 42);
}

test "a comptime try diagnostic survives the callee arena" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.compile(
        \\comptime { check(); }
        \\fn check() void { try read(); }
        \\fn read() u8 { return 0; }
        \\export fn start() u8 { return 0; }
    , "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("expected error union type, found 'u8'", d.reason.lowering);
    try testing.expectEqual(2, d.notes.len);
    try testing.expectEqualStrings("consider omitting 'try'", d.notes[0].message);
    try testing.expectEqualStrings("called at comptime here", d.notes[1].message);
    try testing.expectEqual(1, d.notes[1].location.line);
}

test "a named tagged union result distinguishes a record payload from absence" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { id: u32 };
        \\const Value = union(enum) { item: Item, other: u8 };
        \\fn lookup(id: u32) ?Value {
        \\    return find(id);
        \\}
        \\fn find(id: u32) ?Value {
        \\    if (id != 0) return .{ .item = .{ .id = id } };
        \\    return null;
        \\}
        \\export fn start() u32 {
        \\    const v = lookup(39) orelse return 1;
        \\    if (lookup(0) != null) return 2;
        \\    return v.item.id;
        \\}
    , "start", 39);
}

test "a generic method returns an optional captured union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { id: u32, other: u8 };
        \\fn Map(comptime V: type) type {
        \\    return struct {
        \\        fn get(key: anytype) ?V {
        \\            if (key == 0) return null;
        \\            return .{ .id = key };
        \\        }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    const m = Map(Value);
        \\    const v = m.get(@as(u32, 37)) orelse return 1;
        \\    if (m.get(@as(u32, 0)) != null) return 2;
        \\    return v.id;
        \\}
    , "start", 37);
}

test "a fallible tagged result initializes a clearable optional without losing the snapshot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Token = union(enum) { str: []const u8, end };
        \\fn next(b: bool) error{Bad}!Token {
        \\    if (b) return .{ .str = "abc" };
        \\    return error.Bad;
        \\}
        \\fn read(b: bool, clear: bool) error{Bad}!usize {
        \\    var tok: ?Token = try next(b);
        \\    const old = tok.?;
        \\    if (clear) tok = null;
        \\    if (tok == null) return old.str.len;
        \\    return tok.?.str.len + 10;
        \\}
        \\export fn start() usize {
        \\    if ((read(true, true) catch return 1) != 3) return 2;
        \\    if ((read(false, false) catch 42) != 42) return 3;
        \\    return read(true, false) catch 4;
        \\}
    , "start", 13);
}

test "optional union snapshots survive reassignment and loop continuation" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { none, n: usize, bytes: []const u8 };
        \\fn number() ?Value { return .{ .n = 42 }; }
        \\fn next(i: anytype, input: Value) error{Bad}!?Value {
        \\    if (i < 3) return null;
        \\    var v = input;
        \\    if (i == 3) v = number().?;
        \\    return v;
        \\}
        \\fn parse() error{Bad}!Value {
        \\    var i: usize = 0;
        \\    while (i < 5) : (i += 1) {
        \\        return try next(i, Value{ .bytes = "abc" }) orelse continue;
        \\    }
        \\    return .none;
        \\}
        \\export fn start() usize {
        \\    const value = parse() catch return 0;
        \\    return value.n;
        \\}
    , "start", 42);
}

test "optional union returns preserve the tag of a pointer into local storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Value = union(enum) { none, ptr: *usize };
        \\const State = struct { n: usize };
        \\fn get(s: *State) error{Bad}!?Value { s.n += 1; return
    ;
    const tail =
        \\; }
        \\fn parse() error{Bad}!Value {
        \\    var state = State{ .n = 9 };
        \\    return try get(&state) orelse unreachable;
        \\}
        \\export fn start() usize {
        \\    const value = parse() catch return 0;
        \\    return if (value == .none) 42 else 0;
        \\}
    ;
    try tests.checkSource(&s, head ++ " .none" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ " .{ .ptr = &s.n }" ++ tail, "start", 0);
}

test "a nested else-if can leave only the payload arm live" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(x: ?u8) u8 {
        \\    var n: u8 = 1;
        \\    if (x) |v| {
        \\        n += v;
        \\    } else if (false) {
        \\        n = 9;
        \\    } else unreachable;
        \\    return n + 2;
        \\}
        \\export fn start() u8 { return read(39); }
    , "start", 42);
}

test "scalar optional pointer capture returns caller storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { pad: u32, item: ?u8 };
        \\fn get(row: *const Row, fallback: *const u8) *const u8 {
        \\    if (row.item) |*v| return v;
        \\    return fallback;
        \\}
        \\export fn start() u8 {
        \\    var row = Row{ .pad = 1, .item = 5 };
        \\    const fallback: u8 = 2;
        \\    const p = get(&row, &fallback);
        \\    if (row.item) |*v| v.* = 40;
        \\    const n = p.*;
        \\    row.item = null;
        \\    return n + get(&row, &fallback).*;
        \\}
    , "start", 42);
}

test "scalar optional pointer capture rejects writes through const" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.compile(
        \\const Row = struct { item: ?u16 };
        \\fn set(row: *const Row) void {
        \\    if (row.item) |*v| v.* = 40;
        \\}
        \\export fn start() u8 { set(&.{ .item = 1 }); return 0; }
    , "start"));
}

test "returning a pointer captured from a local optional field compiles" {
    var s = Session.init(gpa);
    defer s.deinit();
    gpa.free(try s.compile(
        \\const Row = struct { item: ?u8 };
        \\fn bad(n: u8) *const u8 {
        \\    const row = Row{ .item = n };
        \\    if (row.item) |*v| return v;
        \\    unreachable;
        \\}
        \\export fn start() u8 { return bad(5).*; }
    , "start"));
}

test "pointer capture borrows each optional field selected by an inline loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { a: ?u32, b: ?u32, c: ?u32 };
        \\fn sum(row: Row) u32 {
        \\    var total: u32 = 0;
        \\    inline for (@typeInfo(Row).@"struct".field_names) |name| {
        \\        if (@field(row, name)) |*v| total += v.*;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u32 { return sum(.{ .a = 37, .b = null, .c = 5 }); }
    , "start", 42);
}

test "replacing a captured union payload preserves the optional field's presence" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Choice = union(enum) { left, right, other: []u8 };
        \\const R = struct { scheme: ?Choice };
        \\fn reset(r: *R) void {
        \\    if (r.scheme) |*old| old.* = .left;
        \\    if (r.scheme) |*old| old.* = .{ .right = {} };
        \\}
        \\export fn start() u8 {
        \\    var a = R{ .scheme = .left };
        \\    var b = R{ .scheme = null };
        \\    reset(&a);
        \\    reset(&b);
        \\    return if (a.scheme.? == .right and b.scheme == null) 42 else 1;
        \\}
    , "start", 42);
}

test "a fallible pointer result lends its optional slice field to a setter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { bytes: ?[]u8 };
        \\fn clear(slot: *?[]u8) void { slot.* = null; }
        \\fn fetch(r: *R) error{Bad}!*R { return r; }
        \\fn update(r: *R) error{Bad}!void {
        \\    const ptr = try fetch(r);
        \\    clear(&ptr.bytes);
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 17, 25 };
        \\    var r = R{ .bytes = &a };
        \\    update(&r) catch return 2;
        \\    return if (r.bytes == null) 42 else 1;
        \\}
    , "start", 42);
}

test "pointer capture advances an optional slice field in place" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Input = struct { bytes: ?[]const u8 };
        \\noinline fn fallback() u8 { return 3; }
        \\fn take(s: *Input) u8 {
        \\    return if (s.bytes) |*bytes| next: {
        \\        if (bytes.len < 2) {
        \\            bytes.* = &.{};
        \\            break :next fallback();
        \\        }
        \\        const n = bytes.*[0];
        \\        bytes.* = bytes.*[1..];
        \\        break :next n;
        \\    } else 7;
        \\}
        \\export fn start() u8 {
        \\    var a = Input{ .bytes = "ABC" };
        \\    var b = Input{ .bytes = null };
        \\    const total = take(&a) + take(&a) + take(&a) + take(&b);
        \\    return if (a.bytes.?.len == 0) total else 0;
        \\}
    , "start", 141);
}

test "optional sentinel slice fields distinguish the null default from an empty string" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Paths = struct { path: ?[:0]const u8 = null };
        \\fn read(paths: Paths) u8 {
        \\    if (paths.path) |path| return @intCast(path.len);
        \\    return 37;
        \\}
        \\export fn start() u8 { return read(.{}) + read(.{ .path = "hello" }) + read(.{ .path = "" }); }
    , "start", 42);
}

test "anonymous type arguments retain optional sentinel slice defaults" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime T: type, value: [:0]const u8) u8 {
        \\    var opts = T{};
        \\    if (opts.output != null) return 1;
        \\    opts.output = value;
        \\    const text = opts.output orelse return 2;
        \\    return @intCast(text.len + text[0]);
        \\}
        \\export fn start() u8 { return read(struct { output: ?[:0]const u8 = null }, "(x"); }
    , "start", 42);
}

test "a return guard in a labeled optional arm runs its statements only on the returning edge" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(x: ?u8, mark: *u8) u8 {
        \\    const y: u8 = if (x) |n| blk: {
        \\        if (n >= 5) {
        \\            mark.* += 1;
        \\            return n;
        \\        }
        \\        break :blk n + 2;
        \\    } else 20;
        \\    return y + 1;
        \\}
        \\export fn start() u8 {
        \\    var mark: u8 = 0;
        \\    const a = choose(5, &mark);
        \\    const b = choose(4, &mark);
        \\    const c = choose(null, &mark);
        \\    return a + b + c + 9 * mark;
        \\}
    , "start", 42);
}

test "optional enum fields preserve full-width tags across orelse and error capture" {
    var s = Session.init(gpa);
    defer s.deinit();
    const limits =
        \\pub const Limit = enum(usize) {
        \\    nothing = 0, unlimited = 0xffffffffffffffff, _,
        \\    pub fn limited(n: usize) Limit { return @fromBackingInt(n); }
        \\};
    ;
    const root =
        \\const io = @import("limits.zig");
        \\const Options = struct { limit: ?io.Limit = null };
        \\const Result = struct { limit: io.Limit };
        \\fn count(ok: bool) error{Missing}!usize {
        \\    if (!ok) return error.Missing;
        \\    return 38;
        \\}
        \\fn compute(options: Options, ok: bool) usize {
        \\    const n = count(ok);
        \\    const result: Result = .{ .limit = options.limit orelse if (n) |v| .limited(v - 1) else |_| .nothing };
        \\    return @backingInt(result.limit);
        \\}
        \\export fn start() u8 {
        \\    if (compute(.{}, false) != 0) return 1;
        \\    if (compute(.{ .limit = .unlimited }, true) != 0xffffffffffffffff) return 2;
        \\    if (compute(.{ .limit = .nothing }, true) != 0) return 3;
        \\    return @intCast(compute(.{}, true));
        \\}
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "limits.zig", .bytes = limits } }, "start", 37);
}

test "switch prongs initialize sibling optional records and their nested flags" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Mode = union(enum) { pipe, ignore, extra: u8 };
        \\const Options = struct { mode: Mode };
        \\const Flags = struct { set: bool };
        \\const Item = struct { n: u8, flags: Flags };
        \\const Pair = struct { a: ?Item, b: ?Item };
        \\fn make(opts: Options, n: u8) Pair {
        \\    return .{
        \\        .a = switch (opts.mode) { .pipe => .{ .n = n, .flags = .{ .set = true } }, else => null },
        \\        .b = switch (opts.mode) { .ignore => .{ .n = n +
    ;
    const tail =
        \\, .flags = .{ .set = false } }, else => null },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const x = make(.{ .mode = .pipe }, 11);
        \\    const y = make(.{ .mode = .ignore }, 20);
        \\    if (x.b != null or y.a != null) return 1;
        \\    if (!x.a.?.flags.set or y.b.?.flags.set) return 2;
        \\    return x.a.?.n + y.b.?.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ " 4" ++ tail, "start", 35);
    try tests.checkSource(&s, head ++ " 9" ++ tail, "start", 40);
}

test "a pointer initializes a borrowed optional payload in place" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { row: ?struct { offset: u8, bytes: []const u8 } };
        \\fn fill(p: *Entry) void {
        \\    p.row = .{ .offset = 2, .bytes = "(" };
        \\}
        \\fn read(p: *Entry) u8 {
        \\    const row = p.row orelse return 1;
        \\    return row.bytes[0] + row.offset;
        \\}
        \\export fn start() u8 {
        \\    var e: Entry = .{ .row = null };
        \\    fill(&e);
        \\    return read(&e);
        \\}
    , "start", 42);
}

test "an optional sibling record resolves imported packed fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    const lib: Session.Source = .{ .path = "lib.zig", .bytes = "pub const Flags = packed struct(u8) { n: u7, set: bool };" };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Outer = struct {
        \\    item: ?Entry,
        \\    const Entry = struct { flags: lib.Flags, data: []const u8 };
        \\    fn make(n: u8) !Outer {
        \\        const flags: lib.Flags = @bitCast(n);
        \\        const entry: ?Entry = blk: {
        \\            if (n == 0) break :blk null;
        \\            break :blk .{ .flags = flags, .data = "abc" };
        \\        };
        \\        return .{ .item = entry };
        \\    }
        \\};
        \\fn read(n: u8) u8 {
        \\    const outer = Outer.make(n) catch return 0;
        \\    const e = outer.item orelse return 7;
        \\    return e.flags.n + e.data[0];
        \\}
        \\export fn start() u8 { return read(130) + read(0); }
    };
    try tests.checkFiles(&s, &.{ root, lib }, "start", 106);
}

test "guarded null breaks skip the fallible optional record initializer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { x: u8, y: u8 };
        \\fn get(n: u8) !u8 { if (n < 3) return error.Bad; return n; }
        \\fn read(n: u8) !u8 {
        \\    const pair: ?Pair = blk: {
        \\        if (n == 0) break :blk null;
        \\        if (n == 1) break :blk null;
        \\        const x = try get(n);
        \\        break :blk .{ .x = x, .y = n + 3 };
        \\    };
        \\    const p = pair orelse return 7;
        \\    return p.x + p.y;
        \\}
        \\fn checked(n: u8) u8 {
        \\    return read(n) catch |err| {
        \\        if (err != error.Bad) return 100;
        \\        return 11;
        \\    };
        \\}
        \\export fn start() u8 {
        \\    return checked(0) + checked(1) + checked(2) + checked(4);
        \\}
    , "start", 36);
}

test "a nested field takes an anonymous record fallback from its optional peer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Name = struct { bytes: []const u8 };
        \\const Result = struct { canonical_name: Name };
        \\fn read(result: Result) u8 {
        \\    return result.canonical_name.bytes[0];
        \\}
        \\fn get(present: bool, bytes: []const u8) u8 {
        \\    var name: ?Name = null;
        \\    if (present) name = Name{ .bytes = "\n" };
        \\    return read(.{ .canonical_name = name orelse .{ .bytes =
    ;
    const suffix =
        \\ } });
        \\}
        \\export fn start() u8 {
        \\    return get(false, " ") + get(true, "!");
        \\}
    ;
    try tests.checkSource(&s, prefix ++ " bytes" ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ " bytes.len" ++ suffix, "start"));
}

test "an inferred mutable record owns a copy of the unwrapped optional" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { value: u32 };
        \\fn get(n: u32) ?Item {
        \\    if (n == 0) return null;
        \\    return .{ .value = n };
        \\}
        \\export fn start() u32 {
        \\    const saved = get(17);
        \\    var item = saved.?;
        \\    item.value += 8;
        \\    return item.value + saved.?.value;
        \\}
    , "start", 42);
}

test "catch return preserves an optional field across failed nested record loads" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Inner = struct { text: []const u8 };
        \\const Item = struct { inner: Inner };
        \\const State = struct { item: ?Item = null };
        \\fn load(ok: bool) error{Bad}!Item {
        \\    if (!ok) return error.Bad;
        \\    return .{ .inner = .{ .text = "*" } };
        \\}
        \\fn set(s: *State, ok: bool) void { s.item = load(ok) catch return; }
        \\export fn start() u8 {
        \\    var s: State = .{};
        \\    set(&s, false);
        \\    if (s.item != null) return 1;
        \\    set(&s, true);
        \\    set(&s, false);
        \\    return s.item.?.inner.text[0];
        \\}
    , "start", 42);
}

test "try replaces an optional record through a pointer only on success" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Cache = struct { bytes: []const u8, version: u16 };
        \\const Unit = struct { cache: ?Cache };
        \\fn make(fail: bool) !Cache {
        \\    if (fail) return error.Bad;
        \\    return .{ .bytes = "(", .version = 2 };
        \\}
        \\fn fill(u: *Unit, fail: bool) !void { u.cache = try make(fail); }
        \\export fn start() u16 {
        \\    var u: Unit = .{ .cache = null };
        \\    fill(&u, false) catch return 1;
        \\    fill(&u, true) catch {
        \\        const c = u.cache orelse return 3;
        \\        return c.version + c.bytes[0];
        \\    };
        \\    return 2;
        \\}
    , "start", 42);
}

test "a returned for expression selects an element address or null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { code: u64, value: u8 };
        \\const Table = struct {
        \\    items: []Item,
        \\    fn get(t: *const Table, code: u64) ?*const Item {
        \\        return for (t.items) |*it| {
        \\            if (it.code == code) break it;
        \\        } else null;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var items = [_]Item{ .{ .code = 3, .value = 7 }, .{ .code = 5, .value = 42 } };
        \\    const t = Table{ .items = &items };
        \\    if (t.get(6) != null) return 1;
        \\    const found = t.get(5) orelse return 2;
        \\    return found.value;
        \\}
    , "start", 42);
}

test "recursive slice of optional records leaves the next field intact" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const Node = struct {
        \\            children: []?Node,
        \\            data: ?u8,
        \\            fn new() Node { return Node{ .children = undefined, .data = null }; }
        \\        };
        \\    };
        \\    const n = S.Node.new();
        \\    return if (n.data == null) 42 else 0;
        \\}
    , "start", 42);
}

test "recursive aligned slices retain their element declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Node = struct { payload: i32, children: []align(1) Node };
        \\const Peer = struct { payload: i32, children: []align(1) Peer };
        \\export fn start() u8 {
        \\    var nodes = [_]
    ;
    const suffix =
        \\{ .{ .payload = 42, .children = undefined } };
        \\    const root = Node{ .payload = 0, .children = nodes[0..] };
        \\    return @intCast(root.children[0].payload);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "Node" ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "Peer" ++ suffix, "start"));
}

test "optional field through a type function keeps its recursive sibling" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        fn Identity(comptime T: type) type { return T; }
        \\        const A = struct { b: Identity(?*B) };
        \\        const B = struct { a: ?*A };
        \\    };
        \\    var a: S.A = .{ .b = null };
        \\    var b: S.B = .{ .a = &a };
        \\    a.b = &b;
        \\    return if (a.b == &b and b.a == &a) 42 else 0;
        \\}
    , "start", 42);
}

test "optional field defaults to a generic function in its namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn bits(comptime T: type) u8 { return @bitSizeOf(T); }
        \\export fn start() u8 {
        \\    const Options = struct {
        \\        size: ?fn (comptime type) u8 = measure,
        \\        fn measure(comptime T: type) u8 { return @sizeOf(T); }
        \\    };
        \\    if ((Options{ .size = null }).size != null) return 0;
        \\    return (Options{}).size.?(u32) + (Options{ .size = bits }).size.?(u16);
        \\}
    , "start", 20);
}

test "optional field of a successful error union retains comptime integers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read() anyerror!u8 {
        \\    const C = struct { x: comptime_int };
        \\    const c: anyerror!?C = .{ .x = 37 };
        \\    const x = (try c).?.x;
        \\    return x;
        \\}
        \\export fn start() u8 { return read() catch 0; }
    , "start", 37);
}

test "optional indirect record arguments preserve depth, identity and null" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const R = struct { x: u8 };
        \\const Other = struct { x: u8 };
        \\fn read(p: ?*const *const *const R) u8 {
        \\    if (p == null) return 7;
        \\    return p.?.*.*.x;
        \\}
        \\fn pass(p: *const *const *const R) u8 { return read(p); }
        \\export fn start() u8 { const r =
    ;
    const tail = "{ .x = 35 }; const p = &r; const q = &p; return read(null) + ";
    try tests.checkSource(&s, prefix ++ " R" ++ tail ++ "pass(&q); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ " R" ++ tail ++ "read(q); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ " Other" ++ tail ++ "read(&q); }", "start"));
}

test "C exports return nullable handles without exposing the record layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(
        \\const Handle = struct { value: u8 };
        \\var h = Handle{ .value = 42 };
        \\export fn handle(n: u8) callconv(.c) ?*Handle {
        \\    if (n == 0) return null;
        \\    return &h;
        \\}
        \\export fn start() u8 {
        \\    if (handle(0) != null) return 1;
        \\    const ptr = handle(1) orelse return 2;
        \\    return ptr.value;
        \\}
    , "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "nullable extern pointers share a symbol but not the declared record identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const header = "const A = extern struct { field: c_int };";
    const caller = header ++
        \\extern fn read(?*A, u32) u32;
        \\export fn probe() u32 {
        \\    _ = @import("other.zig");
        \\    return read(null, 73);
        \\}
    ;
    const other = header ++
        \\export fn read(p: ?*A, tail: u32) u32 { return if (p == null) tail else 0; }
    ;
    const image = try s.compileFiles(&.{ .{ .path = "root.zig", .bytes = caller }, .{ .path = "other.zig", .bytes = other } }, "probe");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 73 });
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(header ++
        \\const B = extern struct { field: c_int };
        \\extern fn take(?*A) void;
        \\export fn probe(p: ?*B) void { take(p); }
    ));
}

test "recursive callback parameter accepts null and present self" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const S = struct { const Self = @This(); f: *const fn (?Self) u8 };\n";
    try tests.checkSource(&s, head ++
        \\fn read(x: ?S) u8 { return if (x == null) 13 else 29; }
        \\export fn start() u8 { var x: S = undefined; x.f = read; return x.f(null) + x.f(x); }
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\fn read(_: S) u8 { return 0; }
        \\export fn start() u8 { var x: S = undefined; x.f = read; return x.f(null); }
    , "start"));
}

test "optional pointers to comptime types preserve null and type identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const S = struct { const absent: ?*type = null; const present: ?*const type = &u16; };
        \\    comptime {
    ;
    const tail = "} return 42; }";
    try tests.checkSource(&s, head ++ "if (S.absent != null or S.present.?.* != u16 or S.present.?.* == u8) unreachable;" ++ tail, "start", 42);
    try testing.expectError(error.ComptimeError, s.begin(head ++ "_ = S.absent.?.*;" ++ tail, "start"));
}

test "optional union array elements retain tags and enum payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const E = enum { a, b };
        \\const U = union(enum) { e: E, n: u32 };
        \\fn read(i: usize) u8 {
        \\    const xs = [_]?U{ U{ .e = .b }, null, U{ .n = 29 } };
    ;
    try tests.checkSource(&s, head ++
        \\    if (xs[i] == null) return 3;
        \\    if (i == 2) return @intCast(xs[i].?.n);
        \\    return if (xs[i].?.e == E.b) 10 else 1;
        \\}
        \\export fn start() u8 { return read(0) + read(1) + read(2); }
    , "start", 42);
    try tests.checkSource(&s, head ++ "return @intCast(xs[i].?.n); } export fn start() u8 { return read(1); }", "start", error.ReachedUnreachable);
}

test "capturing an optional aligned slice field retains alignment and constness" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Data = struct { bytes: ?[]align(8) const u8 };
        \\fn read(d: *Data) u8 {
        \\    if (d.bytes) |m| return byte(m);
        \\    return 1;
        \\}
        \\export fn start() u8 {
        \\    var a align(8) = [_]u8{ 1, 41 };
        \\    var d = Data{ .bytes = &a };
        \\    var e = Data{ .bytes = null };
        \\    return read(&d) + read(&e);
        \\}
        \\fn byte(bytes: []align(
    ;
    const end = "u8) u8 { return bytes[1]; }";
    try tests.checkSource(&s, source ++ "8) const " ++ end, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "16) const " ++ end, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "8) " ++ end, "start"));
}

test "an imported optional payload initializes its record array before setting presence" {
    var s = Session.init(gpa);
    defer s.deinit();
    const data: Session.Source = .{ .path = "data.zig", .bytes =
        \\pub const Item = struct { bytes: []const u8 };
        \\pub const Items = [3]?Item;
        \\items: Items = @splat(null),
        \\marker: u8,
    };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Data = @import("data.zig");
        \\const Result = struct { data: ?Data, after: u8 };
        \\fn make(set: bool, bytes: []const u8) Result {
        \\    return .{ .data = blk: {
        \\        if (!set) break :blk null;
        \\        var items: Data.Items = @splat(null);
        \\        items[1] = .{ .bytes = bytes };
        \\        break :blk .{ .items = items, .marker = bytes[1] };
        \\    }, .after = 2 };
        \\}
        \\fn read(r: *const Result) u8 {
        \\    const data = &(r.data orelse return r.after);
        \\    return data.marker;
        \\}
        \\export fn start() u8 {
        \\    const empty = make(false, "ab");
        \\    const full = make(true, "a(");
        \\    return read(&empty) + read(&full);
        \\}
    };
    try tests.checkFiles(&s, &.{ root, data }, "start", 42);
    const defaults: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Data = @import("data.zig");
        \\export fn start() u8 {
        \\    const empty = Data{ .marker = 7 };
        \\    if (empty.items[0] != null or empty.items[2] != null) return 1;
        \\    var items: Data.Items = @splat(null);
        \\    items[2] = .{ .bytes = "a#" };
        \\    const full = Data{ .items = items, .marker = 3 };
        \\    const item = full.items[2] orelse return 2;
        \\    return item.bytes[1] + empty.marker;
        \\}
    };
    try tests.checkFiles(&s, &.{ defaults, data }, "start", 42);
}

test "a qualified optional record array resolves its bound and snapshots indexed writes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\const count = 3;
        \\pub const Item = struct {
        \\    data: []const u8, flag: bool,
        \\    pub const Id = enum { a, b, c };
        \\};
        \\pub const Items = [count]?Item;
    };
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const count = 1;
        \\const Other = struct { const Id = enum { c, a, b }; };
        \\fn read(bytes: []const u8, i: usize) u8 {
        \\    var items: lib.Items = @splat(null);
        \\    const info = @typeInfo(lib.Item.Id).@"enum";
        \\    inline for (info.field_names, info.field_values) |name, value| {
        \\        if (@intFromEnum(@field(Other.Id, name)) == i) {
        \\            items[value] = .{ .data = bytes, .flag = true };
        \\        }
        \\    }
        \\    if (items[0] != null or items[1] != null) return 1;
        \\    const old = items;
        \\    items[2] = null;
        \\    if (items[2] != null) return 2;
        \\    const item = old[2] orelse return 3;
        \\    if (!item.flag) return 4;
        \\    return item.data[1];
        \\}
        \\export fn start() u8 { return read("a*", 0); }
    };
    try tests.checkFiles(&s, &.{ root, lib }, "start", 42);
}

test "a local optional record array copies into a field before a runtime overwrite" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { data: []const u8, flag: bool };
        \\const Items = [3]?Item;
        \\const Data = struct { items: Items };
        \\fn read(i: usize) u8 {
        \\    var items: [3]?Item = @splat(null);
        \\    items[i] = .{ .data = "a*", .flag = true };
        \\    const d = Data{ .items = items };
        \\    items[i] = .{ .data = "bc", .flag = false };
        \\    if (items[i].?.flag) return 1;
        \\    const item = d.items[i] orelse return 2;
        \\    return item.data[1];
        \\}
        \\export fn start() u8 { return read(1); }
    , "start", 42);
}

test "conditional optional record array writes accept caller and local slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = struct { data: []const u8, flag: bool };
        \\const Items = [3]?Item;
        \\const Data = struct { items: Items };
        \\fn make(i: usize, bytes: []const u8) Data {
        \\    var items: Items = @splat(null);
    ;
    const tail =
        \\    if (i != 0) items[i] = .{ .data = source, .flag = true };
        \\    return .{ .items = items };
        \\}
        \\export fn start() u8 {
        \\    const d = make(1, "a*");
        \\    const item = d.items[1] orelse return 0;
        \\    return item.data[1];
        \\}
    ;
    try tests.checkSource(&s, head ++ "const source = bytes;" ++ tail, "start", 42);
    gpa.free(try s.compile(head ++ "var buf: [2]u8 = undefined; buf[1] = bytes[1]; const source = &buf;" ++ tail, "start"));
}

test "for snapshots an optional record array before the body overwrites its owner" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { data: []const u8, flag: bool };
        \\const Items = [3]?Item;
        \\const Data = struct { items: Items };
        \\fn read(d: *Data) u8 {
        \\    var n: u8 = 0;
        \\    for (d.items) |opt| {
        \\        d.* = undefined;
        \\        if (opt) |item| if (item.flag) {
        \\            n += item.data[1];
        \\        };
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    var d = Data{ .items = .{ null, Item{ .data = "a*", .flag = true }, Item{ .data = "bb", .flag = false } } };
        \\    return read(&d);
        \\}
    , "start", 42);
}

test "a value receiver snapshots an array of optional records with slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { data: []const u8, flag: bool };
        \\const Items = [2]?Item;
        \\const Data = struct {
        \\    items: Items,
        \\    fn get(d: Data, i: usize) ?[]const u8 {
        \\        return if (d.items[i]) |item| item.data else null;
        \\    }
        \\};
        \\fn read(d: *Data, i: usize) ?[]const u8 { return d.get(i); }
        \\export fn start() u8 {
        \\    var d = Data{ .items = .{ null, Item{ .data = "a*", .flag = true } } };
        \\    if (read(&d, 0) != null) return 1;
        \\    return read(&d, 1).?[1];
        \\}
    , "start", 42);
}

test "an optional sibling record includes its presence byte and tail padding" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Unit = struct {
        \\    cache: ?Cache,
        \\    version: u16,
        \\    const Cache = struct { line: u32, col: u8 };
        \\};
        \\fn offset(bytes: []u8) usize {
        \\    const p: *Unit = @ptrCast(@alignCast(bytes));
        \\    return @intFromPtr(&p.version) - @intFromPtr(p);
        \\}
        \\export fn start() usize {
        \\    var buf: [64]u8 align(8) = undefined;
        \\    return offset(&buf);
        \\}
    , "start", 12);
}

test "optional descriptor snapshots copy the table but borrow the caller's bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Paths = struct {
        \\    pair: ?[2][]const u8,
        \\    fn init(last: []const u8) Paths { return .{ .pair = .{ "a", last } }; }
        \\};
        \\fn read(p: *const Paths) []const u8 {
        \\    if (p.pair) |parts| return parts[1];
        \\    return "!";
        \\}
        \\export fn start() u8 {
        \\    const empty = Paths{ .pair = null };
        \\    const paths = Paths.init("*");
        \\    if (read(&empty)[0] != '!') return 0;
        \\    return read(&paths)[0];
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "temporary records lay out optional arrays of slices beside a slice table" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Paths = struct {
        \\    pair: ?[2][]const u8,
        \\    dirs: []const []const u8,
        \\    guard: u8,
        \\    fn init(have: bool, first: []const u8) Paths {
        \\        const dirs: []const []const u8 = &.{ "abcdef", "x" };
        \\        if (have) return .{ .pair = .{ first, "xy" }, .dirs = dirs, .guard = 39 };
        \\        return .{ .pair = null, .dirs = dirs, .guard = 39 };
        \\    }
        \\};
        \\fn read(p: *const Paths) u8 {
        \\    if (p.pair) |v| {
        \\        if (v[0].len != 1 or v[1][1] != 'y') return 0;
        \\        return p.guard + @as(u8, @intCast(v[0].len + v[1].len));
        \\    }
        \\    if (p.dirs[0][5] != 'f') return 0;
        \\    return p.guard + @as(u8, @intCast(p.dirs[1].len));
        \\}
        \\export fn start() u8 {
        \\    if (read(&.init(false, "")) != 40) return 0;
        \\    return read(&.init(true, "a"));
        \\}
    , "start", 42);
}

test "orelse borrows an imported optional payload in its enclosing field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Module = struct { file: @import("File.zig") };
        \\fn bump(p: *
    ;
    const body =
        \\Module) u32 {
        \\    const d = &(p.file.data orelse return 7);
        \\    d.n += 2;
        \\    return d.n;
        \\}
        \\export fn start() u8 {
        \\    var a: Module = .{ .file = .{ .data = .{ .n = 40 } } };
        \\    var b: Module = .{ .file = .{ .data = null } };
        \\    if (bump(&a) != 42 or bump(&b) != 7 or bump(&a) != 44) return 1;
        \\    return 42;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = prefix ++ body },
        .{ .path = "File.zig", .bytes = "data: ?@import(\"Data.zig\")," },
        .{ .path = "Data.zig", .bytes = "n: u32," },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = prefix ++ "const " ++ body;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "an optional record loaded through a pointer snapshots the slice and scalar" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const File = @import("File.zig");
        \\fn read(p: *File) usize {
        \\    const a = p.sym orelse return 7;
        \\    const d = &(p.sym orelse return 8);
        \\    d.size += 1;
        \\    return a.bytes[0] + a.size;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source ++
            \\export fn start() u8 {
            \\    var full: File = .{ .sym = .{ .size = 2, .bytes = "(" } };
            \\    var empty: File = .{ .sym = null };
            \\    if (read(&full) != 42 or read(&full) != 43 or read(&empty) != 7) return 1;
            \\    return 42;
            \\}
        },
        .{ .path = "File.zig", .bytes = "const Section = struct { size: usize, bytes: []const u8 }; sym: ?Section," },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = source ++
        \\fn leak() File {
        \\    var bytes = [_]u8{ 41 };
        \\    return .{ .sym = .{ .size = 2, .bytes = &bytes } };
        \\}
        \\export fn start() usize { var f = leak(); return read(&f); }
    ;
    gpa.free(try s.compileFiles(&files, "start"));
}

test "caching a record copies its fields and preserves the slice's backing storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Row = struct { offset: u64, bytes: []const u8 };
        \\const Vm = struct { cached: ?Row, current: Row };
        \\const Raw = extern struct { words: [8]u64 };
        \\export fn start() u64 {
        \\    var bytes = [_]u8{ 2, 11 };
        \\    var raw = Raw{ .words = .{ 0, 0, 0, 0, 30, @intFromPtr(&bytes), 2, 0 } };
    ;
    try tests.checkSource(&s, head ++
        \\    return save(@ptrCast(&raw));
        \\}
        \\fn save(vm: *Vm) u64 {
        \\    vm.cached = vm.current;
        \\    vm.current.offset = 9;
        \\    return vm.cached.?.offset + vm.cached.?.bytes[1];
        \\}
    , "start", 41);
    try tests.checkSource(&s, head ++
        \\    const other = raw;
        \\    raw.words[4] = 1;
        \\    return save(@ptrCast(&raw), @ptrCast(&other));
        \\}
        \\fn save(vm: *Vm, src: *const Vm) u64 {
        \\    vm.cached = src.current;
        \\    vm.current.offset = 9;
        \\    return vm.cached.?.offset + vm.cached.?.bytes[1];
        \\}
    , "start", 41);
    try tests.checkSource(&s, head ++
        \\    return save(@ptrCast(&raw));
        \\}
        \\fn save(vm: *Vm) u64 {
        \\    var local = [_]u8{ 3, 4 };
        \\    const row = Row{ .offset = 1, .bytes = &local };
        \\    vm.cached = row;
        \\    local[1] = 41;
        \\    const n = vm.cached.?.offset + vm.cached.?.bytes[1];
        \\    vm.cached = null;
        \\    return n;
        \\}
    , "start", 42);
}

test "reset through a pointer restores nested defaults and clears a cached record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Rule = union(enum) { reg: u8, none, expression: []const u8 };
        \\const Range = struct { start: usize, len: u8 };
        \\const Row = struct {
        \\    offset: u64 = 17,
        \\    rule: Rule = .none,
        \\    columns: Range = .{ .start = undefined, .len = 25 },
        \\};
        \\const Vm = struct { current: Row, cached: ?Row };
        \\fn reset(vm: *Vm) void {
        \\    vm.current = .{};
        \\    vm.cached = null;
        \\}
        \\fn run(vm: *Vm) u8 {
        \\    vm.cached = vm.current;
        \\    if (vm.cached == null) return 1;
        \\    reset(vm);
        \\    if (vm.cached != null) return 2;
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    var vm: Vm = undefined;
        \\    vm.current.offset = 91;
        \\    vm.current.columns.start = 12;
        \\    vm.current.columns.len = 3;
        \\    vm.current.rule = .{ .reg = 8 };
        \\    if (run(&vm) != 0) return 3;
        \\    if (vm.current.rule != .none) return 4;
        \\    return @as(u8, @intCast(vm.current.offset)) + vm.current.columns.len;
        \\}
    , "start", 42);
}

test "optional record parameters forward both static and local slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const View = struct { bytes: []const u8 };
        \\fn read(comptime absent: u8, v: ?View) u8 { const view = v orelse return absent; return view.bytes[1]; }
        \\fn forward(v: ?View) u8 { return read(5, v); }
    ;
    try tests.checkSource(&s, head ++
        \\export fn entry() u8 {
        \\    const view = View{ .bytes = "a%" };
        \\    return forward(view) + forward(null);
        \\}
    , "entry", 42);
    try tests.checkSource(&s, head ++
        \\fn local(n: u8) u8 {
        \\    const a = [_]u8{ 0, n };
        \\    return forward(.{ .bytes = &a });
        \\}
        \\export fn entry() u8 { return local(4); }
    , "entry", 4);
}

test "a copied optional parameter forwards caller and replacement slices through an output pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { text: []const u8 };
        \\fn fill(r: *?R) void { if (r.* == null) r.* = .{ .text = "+" }; }
        \\fn forward(input: ?R, out: *?R) void {
        \\    var temp = input;
        \\    fill(&temp);
        \\    out.* = temp;
        \\}
        \\export fn entry() u8 {
        \\    var out: ?R = null;
        \\    forward(null, &out);
        \\    const first = out.?.text[0];
        \\    forward(.{ .text = "A" }, &out);
        \\    return first + out.?.text[0];
        \\}
    , "entry", 108);
}

test "optional record peers retain their payload through a generic call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime T: type, x: T, y: T) usize {
        \\    if (x != null) return 1;
        \\    return if (y) |row| row.name.len else 17;
        \\}
        \\inline fn pair(x: anytype, y: anytype) usize {
        \\    const T = @TypeOf(x, y);
        \\    return read(T, x, y);
        \\}
        \\export fn start() usize {
        \\    const Row = struct { name: []const u8, id: u32 };
        \\    const row = Row{ .name = "abc", .id = 8 };
        \\    return pair(@as(?Row, null), @as(?Row, null)) + pair(@as(?Row, null), row);
        \\}
    , "start", 20);
}

test "null peers lift a record on either side without erasing its declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Row = struct { id: u8 };
        \\fn read(comptime T: type, x: T, y: T) u8 {
        \\    if (x) |row| return row.id + 1;
        \\    return if (y) |row| row.id else 7;
        \\}
        \\inline fn pair(x: anytype, y: anytype) u8 {
        \\    return read(@TypeOf(x, y), x, y);
        \\}
        \\export fn start() u8 {
        \\    const row = Row{ .id =
    ;
    const tail =
        \\    };
        \\    const opt: ?Row = row;
        \\    return pair(null, opt) + pair(opt, null) + pair(row, null) + pair(null, row) + pair(null, @as(?Row, null));
        \\}
    ;
    try tests.checkSource(&s, head ++ " 9" ++ tail, "start", 45);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const Row = struct { id: u8 };
        \\const Other = struct { id: u8 };
        \\export fn start() u8 {
        \\    const T = @TypeOf(null, @as(?Row, null), Other{ .id = 9 });
        \\    return @sizeOf(T);
        \\}
    , "start"));
    try tests.checkSource(&s, head ++ " 14" ++ tail, "start", 65);
}

test "testing an optional anonymous record for null does not read its slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = struct { last: ?struct { n: u64, items: []u8 }, after: u8 };
        \\fn read(s: *const State) u8 {
        \\    if (s.last == null) return s.after;
        \\    return @intCast(s.last.?.n);
        \\}
        \\const Raw = extern struct { words: [4]u64, byte: u8 };
        \\export fn start() u8 {
        \\    const data = Raw{ .words = .{ 0, 0, 0, 0 }, .byte = 17 };
        \\    const full = Raw{ .words = .{ 23, 1, 0, 1 }, .byte = 11 };
        \\    return read(@ptrCast(&data)) + read(@ptrCast(&full));
        \\}
    , "start", 40);
}

test "a borrowed slice element exposes its optional record in place" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = struct { last: ?struct { n: u64, items: []const u8 }, after: u8 };
        \\fn read(bytes: [*]u8, len: usize) u8 {
        \\    const rows: [*]State = @ptrCast(@alignCast(bytes));
        \\    var n: u8 = 0;
        \\    for (rows[0..len]) |*s| {
        \\        if (s.last) |*lr| { n += @intCast(lr.n); } else { n += s.after; }
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    var data = [_]u64{ 0, 0, 0, 0, 17, 23, 1, 0, 1, 11 };
        \\    return read(@ptrCast(&data), 2);
        \\}
    , "start", 40);
}

test "a returned optional union pointer keeps its access in a record field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Value = union(enum) { number: u64, other: u8 };
        \\fn get(v: *const Value) ?*const Value { return v; }
        \\fn read(v: *const Value) usize {
        \\    const u = Unit{ .base = get(v) };
        \\    return if (u.base != null) 38 else 1;
        \\}
        \\export fn start() usize {
        \\    var x: Value = undefined;
        \\    x = .{ .number = 91 };
        \\    return read(&x);
        \\}
        \\const Unit = struct { base: ?*
    ;
    try tests.checkSource(&s, source ++ "const Value };", "start", 38);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "Value };", "start"));
}

test "a pointer to an imported record can unwrap an optional tagged union pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "model.zig", .bytes =
        \\const Value = union(enum) { number: u64, bytes: []const u8, data: *const [16]u8, string: [:0]const u8 };
        \\pub const Unit = struct { base: ?*const Value };
        },
        .{ .path = "root.zig", .bytes =
        \\const Unit = @import("model.zig").Unit;
        \\fn read(u: *const Unit) u64 {
        \\    if (u.base == null) return 7;
        \\    switch (u.base.?.*) {
        \\        .number => return 91,
        \\        else => return 1,
        \\    }
        \\}
        \\export fn start() u64 {
        \\    const empty = Unit{ .base = null };
        \\    return read(&empty);
        \\}
        },
    }, "start", 7);
}

test "a method on an unwrapped pointer field receives the pointee address" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\var saved: usize = 0;
        \\const Pool = extern struct {
        \\    next: ?*Pool,
        \\    comptime { if (@sizeOf(Pool) != 8) @compileError("bad size"); }
        \\    fn addr(p: *Pool) usize {
    ;
    const methods =
        \\        return @intFromPtr(p); }
        \\};
        \\const Thread = struct { first: ?*Pool, _: void align(8) = {} };
        \\fn get(t: *Thread) usize { return t.first.?.addr(); }
        \\fn next(p: *Pool) ?*Pool {
    ;
    const caller =
        \\    return p.next; }
        \\export fn start() u8 {
        \\    var data = Pool{ .next = null };
        \\    var address: usize = @intFromPtr(&data);
        \\    const t: *Thread = @ptrFromInt(@intFromPtr(&address));
        \\    if (get(t) != @intFromPtr(&data)) return 1;
        \\    if (next(t.first.?) != null) return 2;
        \\    return 42;
        \\}
    ;
    const tail = methods ++ caller;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "saved = @intFromPtr(p);" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "p.next = p;" ++ tail, "start", 2);
    try tests.checkSource(&s, head ++ methods ++ "saved = @intFromPtr(p);" ++ caller, "start", 42);
    try tests.checkSource(&s, head ++ tail, "start", 42);
}

test "a packed receiver strips low tag bits and maps zero to null" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Pool = struct {
        \\    const Entry = packed struct(usize) {
        \\        flags: u2, high: u62,
        \\        fn next(self: Entry) ?*Entry {
        \\            return @ptrFromInt(@as(usize, self.high) <<
    ;
    const body =
        \\        ); }
        \\    };
        \\};
        \\const Thread = struct { free: ?*Pool.Entry, _: void align(8) = {} };
        \\fn pop(t: *Thread) ?*Pool.Entry {
        \\    if (t.free) |ent| {
        \\        t.free = ent.next();
        \\        return ent;
        \\    }
        \\    return null;
        \\}
        \\export fn start() u8 {
    ;
    const tail =
        \\    var end: usize = 0;
        \\    var data: usize = @intFromPtr(&end) | 3;
        \\    var address: usize = @intFromPtr(&data);
        \\    const t: *Thread = @ptrFromInt(@intFromPtr(&address));
        \\    if (@intFromPtr(pop(t)) != @intFromPtr(&data)) return 1;
        \\    if (@intFromPtr(pop(t)) != @intFromPtr(&end)) return 2;
        \\    if (pop(t) != null) return 3;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, head ++ " 2" ++ body ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ " 2" ++ body ++
        \\    const item: Pool.Entry = .{ .flags = 0, .high = 0 };
        \\    if (item.next() != null) return 4;
    ++ tail, "start", 42);
    // Shifting by three no longer reconstructs the original address.
    gpa.free(try s.compile(head ++ " 3" ++ body ++ tail, "start"));
}

test "an enum receiver recovers the high bits of a borrowed atomic word across edits" {
    const head =
        \\const Cell = struct {
        \\    value: usize,
        \\    const Index = enum(u62) {
        \\        empty = 0, _,
        \\        fn get(self: Index) ?*Cell {
        \\            return @ptrFromInt(@as(usize, @intFromEnum(self)) <<
    ;
    const body =
        \\        ); }
        \\    };
        \\};
        \\const Slot = packed struct(usize) { flags: u2, index: Cell.Index };
        \\fn read(ptr: *Slot) usize {
    ;
    const take = " prev = @atomicRmw(Slot, ptr, .Or, .{ .flags = 2, .index = .empty }, .acq_rel);";
    const tail =
        \\    const cell = prev.index.get() orelse return 0;
        \\    return cell.value;
        \\}
        \\export fn start() usize {
        \\    var cell = Cell{ .value = 42 };
        \\    var slot: Slot = @bitCast(@intFromPtr(&cell) | 1);
        \\    var empty: Slot = .{ .flags = 1, .index = .empty };
        \\    return read(&slot) + read(&empty);
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    const valid = head ++ " 2" ++ body ++ "const" ++ take ++ tail;
    try tests.checkSource(&s, valid, "start", 42);
    gpa.free(try s.compile(head ++ " 3" ++ body ++ "const" ++ take ++ tail, "start"));
    try tests.checkSource(&s, head ++ " 2" ++ body ++ "var" ++ take ++ "prev.index = .empty;" ++ tail, "start", 0);
    try tests.checkSource(&s, valid, "start", 42);
}

test "orelse with a fallible optional fallback keeps errors separate from null" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "u32", "u64" }) |ty| {
        try tests.checkSource(&s, "const T = " ++ ty ++ ";" ++
            \\fn find(n: T, count: *u32) !?T {
            \\    count.* += 1;
            \\    if (n == 1) return error.Failed;
            \\    if (n == 0) return null;
            \\    return n;
            \\}
            \\fn run(x: ?T, n: T, count: *u32) !T {
            \\    const value = x orelse try find(n, count) orelse return error.Missing;
            \\    return value;
            \\}
            \\export fn answer() u64 {
            \\    var count: u32 = 0;
            \\    const a = run(7, 1, &count) catch return 1;
            \\    const b = run(null, 9, &count) catch return 2;
            \\    const c = run(null, 0, &count) catch |err| switch (err) { error.Missing => @as(u32, 13), else => return 3 };
            \\    const d = run(null, 1, &count) catch |err| switch (err) { error.Failed => @as(u32, 17), else => return 4 };
            \\    return a + b + c + d + count;
            \\}
        , "answer", 49);
    }
}

test "a pointer publishes an optional union with a writable record slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u32 };
        \\const State = struct { lookup: ?union(enum) { small: u32, items: []Item } };
        \\const Raw = extern struct { addr: usize, len: usize, tag: usize, present: usize };
        \\fn fill(p: *State, items: []Item) void {
        \\    p.lookup = .{ .items = items };
        \\}
        \\export fn start() usize {
        \\    var raw = Raw{ .addr = 0, .len = 0, .tag = 0, .present = 0 };
        \\    var items: [40]Item = undefined;
        \\    fill(@ptrCast(&raw), &items);
        \\    if (raw.addr != @intFromPtr(&items)) return 0;
        \\    if (raw.tag & 255 != 1 or raw.present & 255 != 1) return 1;
        \\    return raw.len + 2;
        \\}
    , "start", 42);
}

test "a conditional optional union initializer copies the captured table only when present" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Table = struct { count: usize, entries: []const u8 };
        \\const Header = struct { table: ?Table };
        \\const State = struct {
        \\    lookup: ?union(enum) { other: u32, direct: struct { base: usize, table: Table } },
        \\};
        \\fn init(header: Header, base: usize) State {
        \\    return .{ .lookup = if (header.table) |t| .{ .direct = .{ .base = base, .table = t } } else null };
        \\}
        \\fn read(s: *const State) usize {
        \\    const u = s.lookup orelse return 7;
        \\    return switch (u) { .other => 0, .direct => |d| d.base + d.table.count + d.table.entries[0] };
        \\}
        \\export fn start() u8 {
        \\    const a = init(.{ .table = null }, 9);
        \\    const b = init(.{ .table = .{ .count = 5, .entries = "!" } }, 4);
        \\    if (read(&a) != 7 or read(&b) != 42) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "direct slice projection through an optional union field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Piece = union(enum) { raw: []const u8, decoded: []const u8 };
        \\const Item = struct { part: ?Piece = null };
        \\fn make(input: []const u8) Item {
        \\    var it: Item = .{};
        \\    if (input.len != 0) it.part = .{ .decoded = input };
        \\    return it;
        \\}
        \\fn last(text: []const u8) u8 { return text[text.len - 1]; }
        \\export fn start() u8 {
    ;
    try tests.checkSource(&s, head ++ "const item = make(\"abc\"); return last(item.part.?.decoded); }", "start", 'c');
    try tests.checkSource(&s, head ++ "const item = make(\"abc\"); return last(item.part.?.raw); }", "start", error.ReachedUnreachable);
    try tests.checkSource(&s, head ++ "const item = make(\"\"); return last(item.part.?.decoded); }", "start", error.ReachedUnreachable);
    try tests.checkSource(&s, head ++
        \\    const item = make("xyz");
        \\    if (item.part) |*piece| return last(piece.decoded);
        \\    return 0;
        \\}
    , "start", 'z');
}

test "nested try propagates errors before unwrapping an optional union field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Piece = union(enum) { raw: []const u8, decoded: []const u8 };
        \\const Item = struct { part: ?Piece = null };
        \\fn make(input: []const u8) !Item {
        \\    if (input.len == 1) return error.Empty;
        \\    var it: Item = .{};
        \\    it.part = .{ .decoded = input };
        \\    return it;
        \\}
        \\fn last(text: []const u8) u8 { return text[text.len - 1]; }
        \\fn sum(comptime names: anytype) !u8 {
        \\    var n: u8 = 0;
        \\    inline for (names) |name| n += last((try make(":" ++ name)).part.?.decoded);
        \\    return n;
        \\}
        \\export fn start() u8 { return sum(
    ;
    try tests.checkSource(&s, head ++ ".{ \"A\", \"BC\" }) catch 9; }", "start", 'A' + 'C');
    try tests.checkSource(&s, head ++ ".{ \"A\", \"\" }) catch 9; }", "start", 9);
}

test "a record literal initializes an optional union tag and slice before publishing presence" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Piece = union(enum) { raw: []const u8, decoded: []const u8 };
        \\const Item = struct { count: usize, part: ?Piece };
        \\fn make(input: []const u8) Item {
        \\    return .{ .count = 1, .part = .{ .decoded = input } };
        \\}
        \\export fn start() u8 {
        \\    const item = make("abc");
        \\    const text = item.part.?.
    ;
    try tests.checkSource(&s, head ++ "decoded; return text[item.count]; }", "start", 'b');
    try tests.checkSource(&s, head ++ "raw; return text[item.count]; }", "start", error.ReachedUnreachable);
    try tests.checkSource(&s,
        \\const Piece = union(enum) { raw: []const u8, decoded: []const u8 };
        \\const Item = struct { part: ?Piece };
        \\fn read(item: Item) u8 { const text = item.part.?.raw; return text[0]; }
        \\export fn start() u8 {
        \\    const input = "abcd";
        \\    return read(Item{ .part = .{ .raw = input[2..4] } });
        \\}
    , "start", 'c');
}

test "an optional union field snapshots the active payload and checks presence before unwrap" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Raw = extern struct { n: u32, tag: u32, present: u32 };
        \\const State = struct { lookup: ?union(enum) { a: u32, b: u32 } };
        \\fn read(s: *const State, words: *Raw) u32 {
    ;
    const tail =
        \\    const saved = s.lookup.?;
        \\    words.n = 91;
        \\    return switch (saved) { .a => |x| x, .b => |x| x + 7 };
        \\}
        \\export fn start() u32 {
        \\    var data = Raw{ .n = 11, .tag = 0, .present = 1 };
        \\    const a = read(@ptrCast(&data), &data);
        \\    data.n = 21;
        \\    data.tag = 1;
        \\    const b = read(@ptrCast(&data), &data);
        \\    data.present = 0;
        \\    return a + b + read(@ptrCast(&data), &data);
        \\}
    ;
    try tests.checkSource(&s, head ++ "if (s.lookup == null) return 3;" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ tail, "start", error.ReachedUnreachable);
}

test "a loop can return external and stack addresses through integers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Entry = extern struct { tag: u8 };
        \\const Iter = struct { current: ?*Entry };
        \\var item: Entry = .{ .tag = 42 };
        \\fn address() usize { return @intFromPtr(&item); }
        \\fn init() Iter {
    ;
    const tail =
        \\    const found = search: {
        \\        var i: usize = 0;
        \\        while (i < 3) : (i += 1) {
        \\            const ptr = @as(?*Entry, @ptrFromInt(addr));
        \\            if (i == 1) break :search ptr;
        \\        }
        \\        return .{ .current = null };
        \\    };
        \\    return .{ .current = found };
        \\}
        \\export fn start() u8 {
        \\    const iter = init();
        \\    const entry = iter.current orelse return 7;
        \\    return entry.tag;
        \\}
    ;
    try tests.checkSource(&s, head ++ "const addr = address();" ++ tail, "start", 42);
    gpa.free(try s.compile(head ++ "var local: Entry = .{ .tag = 7 }; const addr = @intFromPtr(&local);" ++ tail, "start"));
}

test "a returned record keeps a loop's optional pointer result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = extern struct { tag: u8 };
        \\const Iter = struct { current: ?*Entry };
        \\var item: Entry = .{ .tag = 35 };
        \\fn init(n: usize, ptr: ?*Entry) Iter {
        \\    const found = search: {
        \\        var i: usize = 0;
        \\        while (i < n) : (i += 1) {
        \\            if (i == 1) break :search ptr;
        \\        }
        \\        return .{ .current = null };
        \\    };
        \\    return .{ .current = found };
        \\}
        \\fn read(n: usize) u8 {
        \\    const iter = init(n, &item);
        \\    const entry = iter.current orelse return 7;
        \\    return entry.tag;
        \\}
        \\export fn start() u8 { return read(1) + read(2); }
    , "start", 42);
}

test "a null break from a switch inside a while bypasses the label's return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = extern struct { tag: u8 };
        \\fn find(n: usize, first: ?*Entry, second: ?*Entry) u8 {
        \\    const found = search: {
        \\        var i: usize = 0;
        \\        while (i < n) : (i += 1) {
        \\            switch (i) {
        \\                1 => {
        \\                    if (first) |item| {
        \\                        if (item.tag == 0) return 59;
        \\                        break :search second;
        \\                    }
        \\                },
        \\                2 => { if (second) |_| break :search first; },
        \\                else => {},
        \\            }
        \\        }
        \\        return 3;
        \\    };
        \\    const entry = found orelse return 7;
        \\    return entry.tag;
        \\}
        \\export fn start() u8 {
        \\    var a: Entry = .{ .tag = 11 };
        \\    var b: Entry = .{ .tag = 25 };
        \\    return find(0, &a, &b) + find(2, &a, &b) + find(3, null, &b) + find(3, &a, null);
        \\}
    , "start", 42);
}

test "a statement switch captures a record slice only on the present active arm" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Entry = struct { a: u64, b: u64 };
        \\const Raw = extern struct { addr: usize, len: usize, tag: usize, present: usize };
        \\const State = struct { lookup: ?union(enum) { idle: u32, sorted: []Entry } };
        \\fn consume(entries: []Entry, total: *usize) void {
        \\    total.* += entries.len + entries[1].b;
        \\}
        \\fn read(s: *const State, total: *usize) void {
        \\    if (s.lookup) |lookup| switch (lookup) {
        \\        .idle => {},
        \\        .sorted => |entries| consume(
    ;
    const tail =
        \\, total),
        \\    };
        \\    total.* += 1;
        \\}
        \\export fn start() usize {
        \\    var entries = [_]Entry{ .{ .a = 2, .b = 7 }, .{ .a = 5, .b = 37 } };
        \\    var raw = Raw{ .addr = @intFromPtr(&entries), .len = 2, .tag = 1, .present = 1 };
        \\    var total: usize = 0;
        \\    read(@ptrCast(&raw), &total);
        \\    raw.tag = 0;
        \\    read(@ptrCast(&raw), &total);
        \\    raw.present = 0;
        \\    raw.tag = 1;
        \\    read(@ptrCast(&raw), &total);
        \\    return total;
        \\}
    ;
    try tests.checkSource(&s, head ++ "entries" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "entries.len" ++ tail, "start"));
}

test "an optional address cast resolves its local record for alignment and projection" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Header = extern struct { skip: usize, tag: u8 };
        \\fn read(addr: usize) u8 {
        \\    const ptr = @as(?*Header, @ptrFromInt(addr));
        \\    if (ptr) |header| return header.tag;
        \\    return 7;
        \\}
        \\export fn start() u8 {
        \\    var item: Header = .{ .skip = 82, .tag = 35 };
        \\    return read(@intFromPtr(&item)) + read(0);
        \\}
    , "start", 42);
}

test "a borrowed extern record keeps its many pointer field's sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = extern struct { pad: usize, name: [*:0]const u8 };
        \\fn read(maybe: ?*const Entry) u8 {
        \\    const entry = maybe orelse return 1;
        \\    const name: ?[*:0]const u8 = entry.name;
        \\    return name.?[1];
        \\}
        \\export fn start() u8 {
        \\    const entry: Entry = .{ .pad = 17, .name = "A*" };
        \\    return read(&entry);
        \\}
    , "start", 42);
}

test "extern optional pointers retain a qualified pointee beside a scalar" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ns = struct { pub const Entry = extern struct { tag: u8 }; };
        \\const Info = extern struct { child: ?*Ns.Entry, other: u8 };
        \\fn read(info: *const Info) u8 {
        \\    const child = info.child orelse return info.other;
        \\    return child.tag;
        \\}
        \\var item: Ns.Entry = .{ .tag = 35 };
        \\export fn start() u8 {
        \\    const a: Info = .{ .child = &item, .other = 99 };
        \\    const b: Info = .{ .child = null, .other = 7 };
        \\    return read(&a) + read(&b);
        \\}
    , "start", 42);
}

test "a record constant distinguishes a null byte slice from an empty one beside an optional payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ ".unknown", ".{ .location = null, .name = \"\" }" }, .{ 37, 81 }) |arg, expected| {
        try tests.checkSource(&s,
            \\const Location = struct { file: []const u8 };
            \\const Symbol = struct {
            \\    name: ?[]const u8,
            \\    location: ?Location,
            \\    const unknown: Symbol = .{ .location = null, .name = null };
            \\};
            \\fn inspect(symbol: Symbol) u8 {
            \\    if (symbol.name) |text| return if (text.len == 0) 81 else 2;
            \\    return 37;
            \\}
            \\export fn start() u8 { return inspect(
        ++ arg ++ "); }", "start", expected);
    }
}

test "return while captures an iterator result and breaks with an optional record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Range = struct { start: usize, end: usize };
        \\const Point = struct { is_break: bool };
        \\const Iterator = struct {
        \\    i: usize,
        \\    limit: usize,
        \\    stop: usize,
        \\    fn nextCodePoint(self: *Iterator) ?Point {
        \\        if (self.i == self.limit) return null;
        \\        self.i += 1;
        \\        return .{ .is_break = self.i == self.stop };
        \\    }
        \\    fn next(self: *Iterator) ?Range {
        \\        const start = self.i;
        \\        return while (self.nextCodePoint()) |result| {
        \\            if (result.is_break) break .{ .start = start, .end = self.i };
        \\        } else null;
        \\    }
        \\};
        \\export fn run() u8 {
        \\    var it = Iterator{ .i = 2, .limit = 2, .stop = 3 };
        \\    if (it.next() != null or it.i != 2) return 1;
        \\    it.limit = 8;
        \\    const a = it.next() orelse return 2;
        \\    if (a.start != 2 or a.end != 3 or it.i != 3) return 3;
        \\    it.stop = 6;
        \\    const b = it.next() orelse return 4;
        \\    if (b.start != 3 or b.end != 6 or it.i != 6) return 5;
        \\    if (it.next() != null or it.i != 8) return 6;
        \\    return 0;
        \\}
    , "run", 0);
}

test "while else breaks from a labeled block with an optional anonymous record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn find(n: u64) u64 {
        \\    const result: ?struct { offset: u64, size: u64 } = search: {
        \\        var i: u64 = 0;
        \\        while (i < n) : (i += 1) {
        \\            if (i == 2) break :search .{ .offset = i, .size = n };
        \\        } else break :search null;
        \\    };
        \\    if (result) |r| return r.offset * 10 + r.size;
        \\    return 1;
        \\}
        \\export fn start() u64 { return find(5) + find(2); }
    , "start", 26);
}

test "expanded loop polls a fallible tagged union until null or error" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { n: u32, end };
        \\fn next(n: *u32) error{Bad}!?Item {
        \\    n.* += 1;
        \\    if (n.* == 3) return null;
        \\    if (n.* > 3) return error.Bad;
        \\    return .{ .n = n.* * 10 };
        \\}
        \\inline fn sum(start_at: u32) error{Bad}!u32 {
        \\    var n = start_at;
        \\    var total: u32 = 0;
        \\    while (try next(&n)) |item| total += item.n;
        \\    return total;
        \\}
        \\export fn start() u32 { return (sum(0) catch 99) + (sum(3) catch 12); }
    , "start", 42);
}

test "while else breaks from a fallible iterator with an optional record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { a: u32, b: u32 };
        \\fn next(n: *u32) !?Pair {
        \\    n.* += 1;
        \\    if (n.* == 3) return null;
        \\    if (n.* > 3) return error.TooFar;
        \\    return .{ .a = n.*, .b = 20 };
        \\}
        \\fn find(target: u32) !u32 {
        \\    const result: ?struct { offset: u64, size: u64 } = search: {
        \\        var n: u32 = if (target == 5) 3 else 0;
        \\        while (try next(&n)) |pair| {
        \\            if (pair.a == target) break :search .{ .offset = pair.a, .size = pair.b };
        \\        } else break :search null;
        \\    };
        \\    if (result) |r| return @intCast(r.offset * 10 + r.size);
        \\    return 1;
        \\}
        \\export fn start() u32 { return (find(2) catch 99) + (find(4) catch 99) + (find(5) catch 7); }
    , "start", 48);
}

test "assign a labeled record or null to an optional field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Range = struct { start: u64, end: u64 };
        \\const Header = struct { range: ?Range, label: []const u8 };
        \\fn read(n: u64) u64 {
        \\    var h = Header{ .range = null, .label = "abc" };
        \\    h.range = x: {
        \\        if (n > 1) {
        \\            break :x Range{ .start = n, .end = n + 7 };
        \\        } else break :x null;
        \\    };
        \\    return if (h.range) |r| r.end else 2;
        \\}
        \\export fn start() u64 { return read(8) + read(0); }
    , "start", 17);
}

test "optional location in a value parameter supports pointer and value captures" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Location = struct { column: u64, file: []const u8 };
        \\const Symbol = struct { location: ?Location };
        \\fn make(skip: bool) Symbol {
        \\    return .{ .location = if (skip) null else .{ .column = 19, .file = "ab" } };
        \\}
        \\export fn start() u8 { return inspect(make(true)) + inspect(make(false)); }
        \\fn inspect(symbol: Symbol) u8 {
        \\    if (symbol.location) |*sl| {
    ;
    try tests.checkSource(&s, source ++
        \\        if (sl.column != 19) return 1;
        \\    } else return 7;
        \\    if (symbol.location) |sl| return sl.file[1];
        \\    return 2;
        \\}
    , "start", 105);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "sl.column = 3; } return 0; }", "start"));
    try tests.checkSource(&s, source ++
        \\        var bytes = [_]u8{ 1, 2 };
        \\        const other = Symbol{ .location = .{ .column = sl.column, .file = &bytes } };
        \\        return other.location.?.file[0];
        \\    }
        \\    return 0;
        \\}
    , "start", 1);
}

test "optional location literals in array elements snapshot the tag and the borrowed slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Location = struct { column: u64, file: []const u8 };
        \\const Other = struct { column: u64, file: []const u8 };
        \\const Symbol = struct { location: ?Location };
        \\export fn start() u8 {
        \\    var buf: [2]Symbol = undefined;
        \\    buf[0] = Symbol{ .location = null };
        \\    buf[1] = Symbol{ .location =
    ;
    const tail =
        \\{ .column = 319, .file = "abc" } };
        \\    if (buf[0].location != null) return 1;
        \\    const loc = buf[1].location orelse return 2;
        \\    buf[1] = Symbol{ .location = null };
        \\    if (buf[1].location != null or loc.column != 319) return 3;
        \\    return loc.file[1];
        \\}
    ;
    try tests.checkSource(&s, head ++ "." ++ tail, "start", 'b');
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
}

test "optional slice payloads pass through an erased output pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const types =
        \\const Location = struct { file: []const u8 };
        \\const Symbol = struct { location: ?Location };
        \\const Output = struct { file: []const u8, n: u8 };
        \\fn make(bytes: []const u8) Symbol {
        \\    return .{ .location = if (bytes.len == 0) null else .{ .file = bytes } };
        \\}
    ;
    const forward = types ++
        \\export fn start() u8 {
        \\    var out = Output{ .file = "z", .n = 0 };
        \\    lend(&out);
        \\    return out.n;
        \\}
        \\fn lend(out: *Output) void {
        \\    var bytes = [_]u8{ 3, 42 };
        \\    relay(out, make(&bytes));
        \\}
        \\fn relay(out: *Output, symbol: Symbol) void {
        \\    bridge(out, symbol);
        \\}
        \\fn bridge(out: *anyopaque, symbol: Symbol) void {
        \\    if (symbol.location) |sl| consume(out, sl);
        \\}
        \\fn consume(out: *anyopaque, sl: Location) void {
        \\    const dest: *Output = @ptrCast(@alignCast(out));
    ;
    try tests.checkSource(&s, forward ++ "dest.n = sl.file[1]; }", "start", 42);
    try tests.checkSource(&s, forward ++ "dest.file = sl.file; }", "start", 0);
    try tests.checkSource(&s, forward ++ "dest.n = sl.file[0]; }", "start", 3);
}

test "nested captures break with optional records or return an error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Range = struct { start: u64, end: u64 };
        \\const Header = struct { range: ?Range, label: []const u8 };
        \\const Value = union(enum) { addr: u64, offset: u64, bad: u8 };
        \\fn bad() error{Bad} { return error.Bad; }
        \\fn low(n: u64) error{Missing, Bad}!u64 {
        \\    if (n == 0) return error.Missing;
        \\    if (n == 1) return error.Bad;
        \\    return n;
        \\}
        \\fn high(v: *const Value, n: u64) ?*const Value {
        \\    if (n == 2) return null;
        \\    return v;
        \\}
        \\fn read(v: *const Value, n: u64) !u64 {
        \\    var h = Header{ .range = null, .label = "abc" };
        \\    h.range = x: {
        \\        if (low(n)) |a| {
        \\            if (high(v, n)) |b| {
        \\                const end = switch (b.*) {
        \\                    .addr => |e| e,
        \\                    .offset => |off| a + off,
        \\                    else => return bad(),
        \\                };
        \\                break :x Range{ .start = a, .end = end };
        \\            } else break :x null;
        \\        } else |err| {
        \\            if (err != error.Missing) return err;
        \\            break :x null;
        \\        }
        \\    };
        \\    return if (h.range) |r| r.end else 2;
        \\}
        \\export fn start() u64 {
        \\    var v: Value = undefined;
        \\    v = .{ .offset = 7 };
        \\    const sum = (read(&v, 8) catch 100) + (read(&v, 0) catch 101) + (read(&v, 1) catch 4) + (read(&v, 2) catch 102);
        \\    v = .{ .bad = 0 };
        \\    return sum + (read(&v, 9) catch 8);
        \\}
    , "start", 31);
}

test "record pointer cursors can return a link or a local" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Node = struct { next: ?*Node = null, value: u8 };
        \\var last = Node{ .value = 21 };
        \\var middle = Node{ .value = 7, .next = &last };
        \\var first = Node{ .value = 2, .next = &middle };
        \\fn find(node: *Node) ?*Node {
        \\    var cur = node;
        \\    while (true) {
        \\        if (cur.next) |next| {
        \\            if (next.value == 21) return next;
        \\            cur = next;
        \\        } else return null;
        \\    }
        \\}
        \\fn end(node: *Node) *Node {
        \\    var cur = node;
        \\    while (cur.next) |next| cur = next;
        \\
    ;
    const tail =
        \\    return cur;
        \\}
        \\export fn start() u8 { return find(&first).?.value + end(&first).value; }
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    gpa.free(try s.compile(head ++ "var local = Node{ .value = 9 }; cur = &local;" ++ tail, "start"));
}

test "optional while returns the last pointer or continues the outer loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Node = struct { next: ?*Node = null, value: u8 };
        \\var last = Node{ .value = 7 };
        \\var first = Node{ .value = 2, .next = &last };
        \\fn sum(head: ?*Node) u8 {
        \\    var total: u8 = 0;
        \\    for ([_]?*Node{ head, null, head }, 0..) |start_node, i| {
        \\        var it = start_node;
        \\        const end: *End = while (it) |node| {
        \\            it = node.next;
        \\            if (it == null) break node;
        \\        } else { continue; };
        \\        total += end.value + @as(u8, @intCast(i));
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return sum(&first); }
        \\
    ;
    try tests.checkSource(&s, source ++ "const End = Node;", "start", 16);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "const End = struct { value: u8 };", "start"));
}

test "optional record pointer in options borrows a writable local for the call" {
    var s = Session.init(gpa);
    defer s.deinit();
    const types =
        \\const State = struct { n: u8 };
        \\const Options = struct { state: ?*State = null };
    ;
    try tests.checkSource(&s, types ++
        \\fn update(options: Options) void {
        \\    if (options.state) |state| state.n += 2;
        \\}
        \\export fn start() u8 {
        \\    var state = State{ .n = 40 };
        \\    update(.{});
        \\    update(.{ .state = &state });
        \\    return state.n;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(types ++
        \\const Other = struct { n: u8 };
        \\fn read(options: Options) u8 { return options.state.?.n; }
        \\export fn start() u8 {
        \\    var state = Other{ .n = 40 };
        \\    return read(.{ .state = &state });
        \\}
    , "start"));
    gpa.free(try s.compile(types ++
        \\fn leak() Options {
        \\    var state = State{ .n = 40 };
        \\    return .{ .state = &state };
        \\}
        \\export fn start() u8 { return leak().state.?.n; }
    , "start"));
}

test "optional pointer field slots update the parent through writable pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Node = struct { value: u8 };
        \\const Heads = struct { left: ?*Node, right: ?*Node };
        \\const Box = struct { state: Heads };
        \\var a = Node{ .value = 3 };
        \\var b = Node{ .value = 7 };
        \\export fn start() u8 {
        \\    var box = Box{ .state = .{ .left = &a, .right = &b } };
        \\    const total = edit(&box);
        \\    if (box.state.left != null) return 1;
        \\    if (box.state.right) |right| return total + right.value;
        \\    return 2;
        \\}
        \\fn edit(box: *Box) u8 {
        \\    var total: u8 = 0;
        \\    const first = box.state.left;
        \\    for ([_]*?*Node{ &box.state.left, &box.state.right }, 0..) |slot, i| {
        \\        const current = slot.*;
        \\        if (current) |node| total += node.value;
        \\        if (i == 0) { slot.* = null; continue; }
        \\
    ;
    try tests.checkSource(&s, source ++ "slot.* = first; } return total; }", "start", 13);
    gpa.free(try s.compile(source ++ "_ = first; var local = Node{ .value = 9 }; slot.* = &local; } return total; }", "start"));

    const check =
        \\const Node = struct { value: u8 };
        \\const Heads = struct { ptr: ?*Node };
        \\export fn start() u8 {
        \\    var heads = Heads{ .ptr = null };
        \\    clear(&heads);
        \\    return 0;
        \\}
        \\
    ;
    const clear = "Heads) void { for ([_]*?*Node{ &h.ptr }) |slot| slot.* = null; }";
    try tests.checkSource(&s, check ++ "fn clear(h: *" ++ clear, "start", 0);
    try testing.expectError(error.TypeMismatch, s.begin(check ++ "fn clear(h: *const " ++ clear, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(check ++ "const Other = struct { value: u8 }; fn clear(h: *Heads) void { for ([_]*?*Other{ &h.ptr }) |slot| slot.* = null; }", "start"));
}

test "coercing a captured record pointer checks access and identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Node = struct { next: ?*Node = null, n: u8 };
        \\const Other = struct { next: ?*Other = null, n: u8 };
        \\var a = Node{ .n = 13 };
        \\export fn start() u8 { return read(&a); }
        \\
    ;
    const body = " { if (head) |p| { const v = @as(*Node, p); v.n += 2; return v.n; } return 0; }";
    try tests.checkSource(&s, source ++ "fn read(head: ?*Node) u8" ++ body, "start", 15);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn read(head: ?*const Node) u8" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn read(head: ?*Node) u8 { if (head) |p| return @as(*Other, p).n; return 0; }", "start"));
}

test "projected links publish global and local pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Node = struct { next: ?*Node = null, value: u8 };
        \\var a = Node{ .value = 5 };
        \\var b = Node{ .value = 17 };
        \\fn link(head: *Node, tail: ?*Node) void {
        \\    const first: *Node, const next: ?*Node = pair: { break :pair .{ head, tail }; };
        \\    first.next = next;
        \\}
        \\
    ;
    try tests.checkSource(&s, source ++
        \\export fn start() u8 {
        \\    link(&a, &b);
        \\    const n = a.next.?.value;
        \\    link(&a, null);
        \\    return if (a.next == null) n else 0;
        \\}
    , "start", 17);
    try tests.checkSource(&s, source ++
        \\fn move(head: ?*Node, other: *Node) void {
        \\    const saved = other.next;
        \\    other.next = null;
        \\    if (head) |p| p.next = saved;
        \\}
        \\export fn start() u8 {
        \\    link(&a, &b);
        \\    move(&a, &a);
        \\    return a.next.?.value;
        \\}
    , "start", 17);
    try tests.checkSource(&s, source ++
        \\export fn start() u8 {
        \\    var tmp = Node{ .value = 3 };
        \\    link(&a, &tmp);
        \\    return a.next.?.value;
        \\}
    , "start", 3);
}

test "deferred clears through optional captures update the original link" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Node = struct { next: ?*Node = null, value: u8 };
        \\var tail = Node{ .value = 13 };
        \\var node = Node{ .next = &tail, .value = 17 };
        \\export fn start() u8 { return clear(&node) + clear(&node); }
        \\
    ;
    try tests.checkSource(&s, source ++
        \\fn clear(head: ?*Node) u8 {
        \\    defer if (head) |p| { p.next = null; };
        \\    const p = head orelse return 0;
        \\    const next = p.next orelse return 1;
        \\    return next.value;
        \\}
    , "start", 14);
    try testing.expectError(error.TypeMismatch, s.begin(source ++
        \\fn clear(head: ?*const Node) u8 {
        \\    if (head) |p| { p.next = null; }
        \\    return 0;
        \\}
    , "start"));
}

test "atomic load of an embedded optional link preserves the pointee type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Node = struct { next: ?*Node = null, value: u8 };
        \\const Box = struct { pad: usize, state: State };
        \\var node = Node{ .value = 43 };
        \\fn first(b: *const Box) ?*Node { return @atomicLoad(?*Node, &b.state.head, .acquire); }
        \\export fn start() u8 {
        \\    const b = Box{ .pad = 0, .state = .{ .spare = null, .head = &node } };
        \\    const p = first(&b) orelse return 1;
        \\    return p.value;
        \\}
        \\
    ;
    try tests.checkSource(&s, source ++ "const State = struct { spare: ?*Node, head: ?*Node };", "start", 43);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "const State = struct { spare: ?*Node, head: ?*const Node };", "start"));
}

test "optional record pointer arrays preserve links and pointee access" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Node = struct { next: ?*Node = null, value: u8 };
        \\var a = Node{ .value = 3 };
        \\var b = Node{ .value = 7 };
        \\fn sum(heads: Heads) u8 {
        \\    var total: u8 = 0;
        \\    for ([_]?*Node{ heads.left, null, heads.right }) |first| {
        \\        var it = first;
        \\        while (it) |node| {
        \\            it = node.next;
        \\            total += node.value;
        \\        }
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return sum(.{ .left = &a, .right = &b }); }
        \\
    ;
    try tests.checkSource(&s, source ++ "const Heads = struct { left: ?*Node, right: ?*Node };", "start", 10);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "const Heads = struct { left: ?*Node, right: ?*const Node };", "start"));
}

test "optional pointers to named arrays compare the element and computed bound" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Word = c_ulong;
        \\const N = 65;
        \\const Mask = [(N - 1 + 7) / @bitSizeOf(Word)]Word;
        \\fn read(p: ?*const Mask) u8 { return @intFromBool(p == null); }
        \\fn pass(p: ?*Other) u8 { return read(p); }
        \\export fn start() u8 { return pass(null); }
        \\
    ;
    try tests.checkSource(&s, source ++ "const Other = [1]c_ulong;", "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "const Other = [2]c_ulong;", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "const Other = [1]c_long;", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "const Other = struct { w: c_ulong };", "start"));
}

test "named array addresses keep their bound through ordinary and optional parameters" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mask = [2]u8;
        \\fn set(p: *Mask) void { p[1] = 40; }
        \\fn read(p: ?*const Mask) u8 { return if (p) |m| m[1] + m[0] else 0; }
        \\export fn start() u8 {
        \\    var mask = [2]u8{ 2, 3 };
        \\    set(&mask);
        \\    return read(&mask);
        \\}
    , "start", 42);
}

test "optional record pointer contextualizes a literal address" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Info = extern struct { data: [*]u8, flags: i32, size: usize };
        \\fn read(p: ?*const Info) usize {
        \\    const info = p orelse return 3;
        \\    return info.size;
        \\}
        \\fn mutate(p: ?*Info) usize { return (p orelse return 0).size; }
        \\const Other = extern struct { data: [*]u8, flags: i32, size: usize };
        \\var buf: [39]u8 = undefined;
        \\export fn start() usize {
    ;
    const fields = "{ .data = &buf, .flags = 0, .size = 39 }";
    try tests.checkSource(&s, head ++ "return read(&." ++ fields ++ ") + read(null); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "return mutate(&." ++ fields ++ "); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "return read(&Other" ++ fields ++ "); }", "start"));
}

test "optional file records snapshot borrowed slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    const net: Session.Source = .{ .path = "net.zig", .bytes = "pub const Name = @import(\"Name.zig\");" };
    const name: Session.Source = .{ .path = "Name.zig", .bytes = "bytes: []const u8," };
    const prefix = "const Name = @import(\"net.zig\").Name;\n";
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = prefix ++
            \\fn pick(bytes: []const u8) u8 {
            \\    var name: ?Name = null;
            \\    if (name == null) {
            \\        name = .{ .bytes = bytes };
            \\    }
            \\    const old = name;
            \\    name = null;
            \\    if (name != null) unreachable;
            \\    if (old) |n| return n.bytes[1] + @as(u8, @intCast(n.bytes.len));
            \\    return 0;
            \\}
            \\export fn start() u8 { return pick("a(b"); }
        },
        net,
        name,
    }, "start", 43);
}

test "a loop-local optional record resets presence on every iteration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Handle = struct { ctx: *anyopaque };
        \\var total: u32 = 0;
        \\const R = struct {
        \\    id: u32,
        \\    fn add(self: R, h: Handle) void {
        \\        const n: *u32 = @ptrCast(@alignCast(h.ctx));
        \\        n.* += self.id;
        \\    }
        \\};
        \\export fn start() u32 { return run(.{ .ctx = &total }); }
        \\fn run(h: Handle) u32 {
        \\    var i: u32 = 0;
        \\    while (i < 3) : (i += 1) {
        \\        var saved: ?R = null;
        \\        defer if (saved) |*v| v.add(h);
        \\        const r = R{ .id = i + 10 };
        \\        if (i != 1) saved = r;
        \\    }
        \\    return total;
        \\}
    , "start", 22);
}

test "optional file records keep distinct descriptors across loop iterations" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const View = struct { bytes: []const u8 };
        \\fn read(bytes: []const u8) u8 {
        \\    var current: ?View = null;
        \\    var saved: ?View = null;
        \\    var i: usize = 0;
        \\    while (i < bytes.len) : (i += 1) {
        \\        saved = current;
        \\        current = .{ .bytes = bytes[i..] };
        \\    }
        \\    return saved.?.bytes[0] - current.?.bytes[0];
        \\}
        \\export fn start() u8 { return read("aza"); }
    , "start", 25);
}

test "optional file records accept local slices and check alignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    gpa.free(try s.compile(
        \\const View = struct { bytes: []const u8 };
        \\fn leak() []const u8 {
        \\    var bytes = [_]u8{ 4, 5 };
        \\    var v: ?View = null;
        \\    v = .{ .bytes = &bytes };
        \\    return v.?.bytes;
        \\}
        \\export fn start() u8 { return leak()[0]; }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const View = struct { bytes: []align(8) const u8 };
        \\fn read(bytes: []const u8) u8 {
        \\    var v: ?View = null;
        \\    v = .{ .bytes = bytes };
        \\    return v.?.bytes[0];
        \\}
        \\export fn start() u8 { return read("abc"); }
    , "start"));
}

test "switch null peers distinguish present false in either order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn score(c: u8) u8 {
        \\    const a = switch (c) { 0 => false, 1 => true, else => null };
        \\    const b = switch (c) { 0 => null, else => false };
        \\    if (a) |v| return if (v) 10 else if (b == null) 2 else 0;
        \\    return if (b orelse true) 0 else 30;
        \\}
        \\export fn start() u8 { return score(0) + score(1) + score(2); }
    , "start", 42);
}

test "comptime optional payload addresses alias the pointer slot, not its pointee" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    comptime {
        \\        var a: u16 = 301;
        \\        var b: u16 = 509;
        \\        const fixed: ?*u16 = &a;
        \\        const read = &fixed.?;
        \\        const target = read.*;
        \\        target.* = 702;
        \\        if (a != 702) unreachable;
        \\        var choice: ?*const u16 = &a;
        \\        const first = &choice.?;
        \\        const second = &choice.?;
        \\        if (first != second) unreachable;
        \\        const old = first.*;
        \\        second.* = &b;
        \\        if (first.*.* != 509) unreachable;
        \\        if (choice.?.* != 509) unreachable;
        \\        if (old.* != 702) unreachable;
        \\        choice.? = &@as(u16, 811);
        \\        if (second.*.* != 811) unreachable;
        \\        choice = null;
        \\        if (choice != null) unreachable;
        \\    }
        \\    return 42;
        \\}
    , "start", 42);
    const head = "export fn start() u8 { comptime { var a: u16 = 23; ";
    const tail = " } return 42; }";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const fixed: ?*u16 = &a; const p = &fixed.?; p.* = &a;" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "var opt: ?*const u16 = &a; const p = &opt.?; const q = p.*; q.* = 7;" ++ tail, "start"));
    try testing.expectError(error.ReachedUnreachable, s.begin(head ++ "var opt: ?*u16 = &a; opt = null; const p = &opt.?; _ = p;" ++ tail, "start"));
}

test "indexed stores through an optional many pointer follow its current payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u16 {
        \\    var first = [2]u16{ 1, 2 };
        \\    var second = [2]u16{ 3, 4 };
        \\    var p: ?[*]u16 = &first;
        \\    p.?[1] = 30;
        \\    p = &second;
        \\    p.?[0] = 7;
        \\    if (first[0] != 1 or second[1] != 4) return 0;
        \\    return first[0] + first[1] + second[0] + second[1];
        \\}
    , "start", 42);
}

test "anytype keeps a full word optional's presence separate from its payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn get(n: usize) ?usize { return if (n == 1) null else n; }
        \\fn read(value: anytype) usize { return value orelse 17; }
        \\export fn start() usize {
        \\    if (read(get(0)) != 0 or read(get(1)) != 17) return 99;
        \\    return read(get(0x800000000000002a)) >>
    ;
    try tests.checkSource(&s, source ++ " 63; }", "start", 1);
    try tests.checkSource(&s, source ++ " 1; }", "start", 0x4000000000000015);
}

test "anytype preserves nullable opaque fields through reflection and payload forwarding" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Box = struct { ctx: ?*anyopaque };
        \\fn inspect(p: anytype) u8 {
        \\    switch (@typeInfo(@TypeOf(p))) {
        \\        .optional => return if (p) |v| inspect(v) else 2,
        \\        .pointer => |info| return switch (@typeInfo(info.child)) {
        \\            .@"opaque" => if (@TypeOf(p) == *anyopaque) 40 else 0,
        \\            else => 0,
        \\        },
        \\        else => return 1,
        \\    }
        \\}
        \\fn forward(box: Box) u8 { return inspect(@field(box, "ctx")); }
        \\export fn start() u8 {
        \\    var n: u8 = 9;
        \\    return forward(.{ .ctx = null }) + forward(.{ .ctx = &n });
        \\}
    , "start", 42);
}

test "forwarding an optional pointer through anytype retains its type and borrow" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(bytes: [*:0]const u8) u8 { return bytes[1]; }
        \\fn inspect(p: anytype) u8 {
        \\    if (@TypeOf(p) == ?*u8) {
        \\        const x = p orelse return 1;
        \\        x.* += 2;
        \\        return x.*;
        \\    }
        \\    if (@typeInfo(@TypeOf(p)) != .optional) unreachable;
        \\    const bytes = p orelse return 3;
        \\    return read(bytes);
        \\}
        \\fn forward(args: anytype) u8 {
        \\    return inspect(@field(args, "0"));
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 4;
        \\    var a: ?*u8 = &n;
        \\    var b: ?[*:0]const u8 = "a ";
        \\    const x = forward(.{a});
        \\    const y = forward(.{b});
        \\    a = null;
        \\    b = null;
        \\    if (n != 6) return 0;
        \\    return x + y + forward(.{a}) + forward(.{b});
        \\}
    , "start", 42);
}

test "a labeled fallback joins nested breaks but forwards inline returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(n: u8) ?u8 { return if (n < 3) null else n; }
        \\inline fn pick(a: u8, b: u8) u8 {
        \\    const x = get(a) orelse blk: {
        \\        if (a == 0) {
        \\            if (get(b)) |n| break :blk n;
        \\            return 20;
        \\        }
        \\        if (b == 0) return 40 else return 50;
        \\    };
        \\    return x + 1;
        \\}
        \\fn run(a: u8, b: u8) u8 { return pick(a, b); }
        \\export fn start() u8 {
        \\    if (run(0, 5) != 6 or run(3, 5) != 4) return 1;
        \\    if (run(0, 0) != 20 or run(2, 0) != 40) return 2;
        \\    return run(1, 3);
        \\}
    , "start", 50);
}

test "orelse break joins an absent record with the final wide payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Stamp = struct { n: u64 };
        \\fn get(n: u64) ?Stamp {
        \\    if (n == 0) return null;
        \\    return .{ .n = n };
        \\}
        \\fn read(n: u64) u64 {
        \\    const x: ?u64 = ns: {
        \\        const d = get(n) orelse break :ns null;
        \\        break :ns d.n - 1;
        \\    };
        \\    return x orelse 7;
        \\}
        \\export fn start() u32 {
        \\    if (read(0) != 7) return 1;
        \\    if (read(1) != 0) return 2;
        \\    if (read(0x800000000000002b) != 0x800000000000002a) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a null break skips writes and joins both words of an aligned slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = struct { const alignment = 1; };
        \\fn run(n: u8, xs: ?[]const u8) u8 {
        \\    var x: u8 = 10;
        \\    const value: ?[]align(A.alignment) const u8 = outer: {
        \\        if (n == 0) { break :outer null; }
        \\        inner: {
        \\            const bytes = xs orelse break :inner;
        \\            if (bytes.len < 3) break :inner;
        \\            x += 7;
        \\        }
        \\        break :outer "abc";
        \\    };
        \\    if (value) |v| {
        \\        if (v.len != 3 or v[1] != 'b') return 0;
        \\        return x + 2;
        \\    }
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    if (run(0, "hello") != 10) return 0;
        \\    if (run(1, null) != 12 or run(1, "aa") != 12) return 0;
        \\    return run(1, "abc");
        \\}
    , "start", 19);
}

test "a final loop joins a fallible slice break with null and exhaustion" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct {
        \\    bytes: []const u8,
        \\    remaining: u8,
        \\    fn find(row: *const Row, id: u8) ?*const u8 {
        \\        if (row.remaining == id) return &row.remaining;
        \\        return null;
        \\    }
        \\    fn read(row: *const Row) error{Bad}![]const u8 {
        \\        if (row.bytes.len == 0) return error.Bad;
        \\        return row.bytes[1..];
        \\    }
        \\};
        \\fn pick(input: Row, limit: usize) error{Bad}!u8 {
        \\    const name = found: {
        \\        var row = input;
        \\        for (0..limit) |_| {
        \\            if (row.find(0)) |_| {
        \\                break :found try row.read();
        \\            } else if (row.find(1)) |_| {
        \\                row.remaining -= 1;
        \\            } else {
        \\                break :found null;
        \\            }
        \\        }
        \\        break :found null;
        \\    };
        \\    if (name) |bytes| {
        \\        if (bytes.len == 0) return 7;
        \\        return bytes[0];
        \\    }
        \\    return 3;
        \\}
        \\export fn start() u8 {
        \\    if ((pick(.{ .bytes = "", .remaining = 0 }, 0) catch 8) != 3) return 1;
        \\    if ((pick(.{ .bytes = "", .remaining = 1 }, 1) catch 8) != 3) return 2;
        \\    if ((pick(.{ .bytes = "", .remaining = 2 }, 3) catch 8) != 3) return 4;
        \\    if ((pick(.{ .bytes = "", .remaining = 0 }, 1) catch 8) != 8) return 5;
        \\    if ((pick(.{ .bytes = "!", .remaining = 0 }, 1) catch 8) != 7) return 6;
        \\    return pick(.{ .bytes = "!*", .remaining = 1 }, 2) catch 9;
        \\}
    , "start", 42);
}

test "an optional slice break crosses a void label from a loop or nested guard" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(x: u8, bytes: []const u8) ?[]const u8 {
        \\    if (x == 0) return null;
        \\    return bytes[1..];
        \\}
        \\fn run(n: u8, xs: ?[]const u8) u8 {
        \\    var count: u8 = 0;
        \\    const value: ?[]const u8 = outer: {
        \\        if (n == 0) { break :outer null; }
        \\        inner: {
        \\            const bytes = xs orelse break :inner;
        \\            if (bytes.len < 2) break :inner;
        \\            for (bytes) |x| {
        \\                count += 1;
        \\                if (x == 1) continue;
        \\                if (pick(x, bytes)) |view| break :outer view;
        \\            }
        \\            if (xs) |again| {
        \\                if (pick(n - 1, again)) |view| break :outer view;
        \\            }
        \\            count += 10;
        \\        }
        \\        count += 20;
        \\        break :outer null;
        \\    };
        \\    if (value) |v| return count + @as(u8, @intCast(v.len)) + v[0];
        \\    return count;
        \\}
        \\export fn start() u8 {
        \\    if (run(0, "abc") != 0) return 1;
        \\    if (run(1, null) != 20 or run(1, "a") != 20) return 2;
        \\    if (run(1, "\x01\x00") != 32) return 3;
        \\    if (run(2, "\x01\x00") != 3) return 4;
        \\    return run(1, "\x00\x26\x04");
        \\}
    , "start", 42);
}

test "guarded breaks skip optional initializers and their dependent calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Stamp = struct {
        \\    n: i64,
        \\    fn elapsed(d: Stamp, calls: *u8) i64 {
        \\        calls.* += 1;
        \\        return d.n;
        \\    }
        \\};
        \\fn stamp(n: i64) ?Stamp {
        \\    if (n == 0) return null;
        \\    return .{ .n = n };
        \\}
        \\fn wait(ready: bool, n: i64, calls: *u8) i32 {
        \\    const deadline = stamp(n);
        \\    while (calls.* < 10) {
        \\        const ms: i32 = t: {
        \\            if (ready) { break :t 0; }
        \\            const d = deadline orelse break :t -1;
        \\            const duration = d.elapsed(calls);
        \\            break :t @min(@max(0, duration), 2147483647);
        \\        };
        \\        return ms;
        \\    }
        \\    return -2;
        \\}
        \\export fn start() u8 {
        \\    var calls: u8 = 0;
        \\    if (wait(true, 0, &calls) != 0 or wait(true, 9, &calls) != 0) return 1;
        \\    if (wait(false, 0, &calls) != -1 or calls != 0) return 2;
        \\    return 42;
        \\}
        \\export fn bounds() u8 {
        \\    var calls: u8 = 0;
        \\    if (wait(false, -3, &calls) != 0 or wait(false, 11, &calls) != 11) return 3;
        \\    if (wait(false, 2147483648, &calls) != 2147483647 or calls != 3) return 4;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    try tests.checkSource(&s, source, "bounds", 42);
}

test "guarded breaks select a wide optional field in source order" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Options = struct { first: ?usize, context: ?*const u8 };
        \\fn read(o: Options) usize { return o.first orelse 11; }
        \\fn select(o: Options, fallback: usize) usize {
        \\    return read(.{
        \\        .first = a: {
        \\            if (o.first) |a| break :a a;
        \\            if (o.context != null) break :a
    ;
    const suffix =
        \\;
        \\            break :a fallback;
        \\        },
        \\        .context = o.context,
        \\    });
        \\}
        \\export fn start() u8 {
        \\    const b: u8 = 9;
        \\    if (select(.{ .first = 0, .context = &b }, 17) != 0) return 1;
        \\    if (select(.{ .first = null, .context = &b }, 17) != 11) return 2;
        \\    if (select(.{ .first = null, .context = null }, 17) != 17) return 3;
        \\    if (select(.{ .first = 0x100000001, .context = null }, 17) != 0x100000001) return 4;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ " null" ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ " true" ++ suffix, "start"));
}

test "optional pointer captures resolve fields of a same-file record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Action = extern struct { pad: usize, flags: u32 };
        \\fn inspect(noalias act: ?*const Action) u32 {
        \\    if (act) |new| return new.flags;
        \\    return 2;
        \\}
        \\export fn start() u32 {
        \\    const a = Action{ .pad = 82, .flags = 5 };
        \\    const b = Action{ .pad = 39, .flags = 8 };
        \\    return inspect(&a) + inspect(&b) + inspect(null);
        \\}
    , "start", 15);
}

test "passing an unwrapped optional record checks presence before the call" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Pair = struct { a: u8, b: u8 };
        \\fn pair(n: u8) ?Pair {
        \\    if (n == 0) return null;
        \\    return .{ .a = n, .b = 5 };
        \\}
        \\fn sum(p: Pair) u8 { return p.a + p.b; }
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { return sum(pair(37).?); }", "start", 42);
    try tests.checkSource(&s, source ++ "export fn start() u8 { return sum(pair(0).?); }", "start", error.ReachedUnreachable);
}

test "unwrapped record pointer arguments retain identity and write access" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const R = struct { x: u8 };
        \\const Other = struct { x: u8 };
        \\fn write(p: *R) void { p.x += 5; }
    ;
    const suffix =
        \\) void { write(p.?); }
        \\export fn start() u8 { var r = R{ .x = 37 }; forward(&r); return r.x; }
    ;
    try tests.checkSource(&s, prefix ++ "fn forward(p: ?*R" ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "fn forward(p: ?*const R" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "fn forward(p: ?*Other) void { write(p.?); } export fn start() u8 { forward(null); return 0; }", "start"));
}

test "captured optional pointers update only the mutable pointee on the present edge" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const R = struct { guard: u16, count: u8 };
        \\fn bump(maybe: ?*
    ;
    const suffix =
        \\R) void { if (maybe) |r| r.count += 7; }
        \\export fn start() u8 {
        \\    var r = R{ .guard = 751, .count = 14 };
        \\    bump(null);
        \\    if (r.count != 14) return 1;
        \\    bump(&r);
        \\    if (r.guard != 751) return 2;
        \\    return r.count;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ suffix, "start", 21);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const " ++ suffix, "start"));
}

test "loop assignment coerces an integer address to the optional record pointer target" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Row = extern struct { n: u32 };
        \\const Other = extern struct { n: u32 };
        \\fn read(addr: usize, tag: u8) u32 {
        \\    var row: ?*Row = null;
        \\    var i: usize = 0;
        \\    while (i < 2) : (i += 1) {
        \\        switch (tag) {
        \\            1 => row =
    ;
    const suffix =
        \\            ,
        \\            else => {},
        \\        }
        \\    }
        \\    const r = row orelse return 0;
        \\    return r.n;
        \\}
        \\export fn start() u32 {
        \\    var item = Row{ .n = 42 };
        \\    if (read(0, 1) != 0) return 1;
        \\    if (read(@intFromPtr(&item), 0) != 0) return 2;
        \\    return read(@intFromPtr(&item), 1);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "@ptrFromInt(addr)" ++ suffix, "start", 42);
    try tests.checkSource(&s, prefix ++ "@as(?*Row, @ptrFromInt(addr))" ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@as(?*Other, @ptrFromInt(addr))" ++ suffix, "start"));
}

test "optional pointers accept a new integer address on a loop back edge" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\var bytes = [_]u8{ 17, 42 };
        \\fn base() usize { return @intFromPtr(&bytes); }
        \\fn find() ?[*]u8 {
        \\    var result: ?[*]u8 = null;
        \\    var i: usize = 0;
    ;
    const suffix =
        \\    }
        \\    return result;
        \\}
        \\export fn start() u8 { return find().?[0]; }
    ;
    const loop =
        \\    var addr = base();
        \\    while (i < 2) : (i += 1) {
        \\        result = @ptrFromInt(addr);
    ;
    try tests.checkSource(&s, prefix ++ loop ++ "addr +%= 1;" ++ suffix, "start", 42);
    // The first store is external. Only the repeat brings the local address
    // back to the cast, after the compiler has already lowered that store.
    gpa.free(try s.compile(prefix ++ "var a: u8 = 53;" ++ loop ++ "addr = @intFromPtr(&a);" ++ suffix, "start"));
}

test "context argument borrows a projected field and defaults opaque and slice fields to null" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Owner = struct { pad: u64, item: api.Item };
        \\fn read(ctx: api.Context, expected: usize) bool {
        \\    if (ctx.address != null or ctx.bytes != null) return false;
        \\    return @intFromPtr(ctx.item) == expected;
        \\}
        \\fn project(owner: *Owner) bool {
        \\    return read(.{ .item = &owner.item }, @intFromPtr(&owner.item));
        \\}
        \\export fn start() u8 {
        \\    var owner: Owner = undefined;
        \\    return @intFromBool(project(&owner));
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\pub const Item = struct { n: u32 };
        \\pub const Context = struct { item: ?*Item = null, address: ?*const anyopaque = null, bytes: ?[]const u8 = null };
        },
    };
    try tests.checkFiles(&s, &files, "start", 1);
}

test "qualified optional pointer field snapshots the address and borrows the pointee" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\const data = @import("data.zig");
        \\fn read(options: api.Options) u8 {
        \\    if (options.item) |item| return item.n;
        \\    return 7;
        \\}
        \\fn run(item: *data.Item) u8 {
        \\    var options: api.Options = .{};
        \\    const a = read(options);
        \\    options.item = item;
        \\    const b = read(options);
        \\    const saved = options.item;
        \\    options.item = null;
        \\    item.n = 25;
        \\    if (saved) |ptr| return a + b + ptr.n + read(options);
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    var item: data.Item = .{ .n = 3 };
        \\    return run(&item);
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes =
        \\const data = @import("data.zig");
        \\pub const Options = struct { item: ?*const data.Item = null };
        },
        .{ .path = "data.zig", .bytes = "pub const Item = struct { n: u8 };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    const image = try s.compileFiles(&files, "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    files[0].bytes =
        \\const api = @import("api.zig");
        \\const data = @import("data.zig");
        \\fn forward(item: *data.Item) ?*const data.Item {
        \\    var options: api.Options = .{};
        \\    options.item = item;
        \\    return options.item;
        \\}
        \\export fn start() u8 {
        \\    var item: data.Item = .{ .n = 3 };
        \\    return @intFromBool(forward(&item) == null);
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 0);
}

test "forwarding an optional record call preserves null and the caller's result slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { a: u8, b: u8 };
        \\fn make(n: u8, calls: *u8) ?Pair {
        \\    calls.* += 1;
        \\    if (n == 0) return null;
        \\    return .{ .a = n, .b = n + 2 };
        \\}
        \\fn forward(n: u8, calls: *u8) ?Pair { return make(n, calls); }
        \\fn check(n: u8, calls: *u8) u8 {
        \\    const p = forward(n, calls) orelse return 7;
        \\    return p.a * 10 + p.b;
        \\}
        \\export fn start() u8 {
        \\    var calls: u8 = 0;
        \\    if (check(3, &calls) != 35 or check(0, &calls) != 7 or calls != 2) return 1;
        \\    return check(5, &calls);
        \\}
    , "start", 57);
}

test "optional many pointers require and retain the zero sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: [*:0]const u8) u8 { return p[0] + p[1]; }
        \\export fn path(p: ?[*:0]const u8) u8 {
        \\    const bytes = p orelse return if (@intFromPtr(p) == 0) 3 else 9;
        \\    return read(bytes);
        \\}
        \\fn forward(p: ?[*:0]const u8) u8 { return path(p); }
        \\fn fromSlice(p: [:0]u8) u8 { return forward(p); }
        \\export fn start() u8 {
        \\    var buf = [1:0]u8{ 6 };
        \\    return fromSlice(&buf) + forward("!") + forward(null);
        \\}
    , "start", 42);
    const prefix = "fn path(p: ?[*:0]const u8) u8 { return if (p == null) 0 else 1; }";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++
        \\fn forward(p: []const u8) u8 { return path(p); }
        \\export fn start() u8 { return forward("!"); }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++
        \\fn forward(p: [*]const u8) u8 { return path(p); }
        \\export fn start() u8 { return forward("!"); }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++
        \\fn forward(p: ?[*]const u8) u8 { return path(p); }
        \\export fn start() u8 { return forward(null); }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++
        \\export fn start() u8 { const buf = [1:7]u8{ 6 }; return path(&buf); }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn write(p: ?[*:0]u8) u8 { const bytes = p orelse return 0; bytes[0] = 1; return bytes[0]; }
        \\fn forward(p: ?[*:0]const u8) u8 { return write(p); }
        \\export fn start() u8 { return forward("!"); }
    , "start"));
}

test "extern calls preserve the record and bound of nullable array pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Stamp = extern struct { sec: isize, nsec: isize };
        \\const Other = extern struct { sec: isize, nsec: isize };
        \\extern fn update(c_int, ?*const [2]Stamp, u32) c_int;
        \\export fn start(skip: bool) c_int {
        \\    if (skip) return update(3, null, 1);
        \\    var buf:
    ;
    const suffix = " = undefined; return update(3, &buf, 2); }";
    inline for (.{ "[3]Stamp", "[2]Other" }) |ty| {
        _ = try s.request("root.zig", null);
        try testing.expectError(error.TypeMismatch, s.supply(prefix ++ ty ++ suffix));
    }
    _ = try s.request("root.zig", null);
    _ = try s.supply(prefix ++ "[2]Stamp" ++ suffix);
}

test "optional array parameters forward a nullable address with its record type and bound" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Stamp = extern struct { sec: u8, sub: u8 };
        \\fn read(times: ?*const [2]Stamp) u8 {
        \\    if (@intFromPtr(times) == 0) return 3;
        \\    const pair = times orelse return 8;
        \\    return pair[1].sec + pair[0].sub;
        \\}
        \\inline fn forward(times: ?*const [2]Stamp) u8 { return read(times); }
        \\fn pick(skip: bool, n: u8) u8 {
        \\    var buf = [2]Stamp{ .{ .sec = 1, .sub = 5 }, .{ .sec = n, .sub = 7 } };
        \\    const times = if (skip) null else &buf;
        \\    return forward(times);
        \\}
        \\export fn start() u8 { return pick(false, 31) + pick(true, 9) + read(null); }
    , "start", 42);
    const source =
        \\const Stamp = extern struct { sec: u8 };
        \\const Other = extern struct { sec: u8 };
        \\fn read(times: ?*const [2]Stamp) u8 { return if (times == null) 0 else 1; }
        \\export fn start() u8 {
    ;
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "var buf: [3]Stamp = undefined; return read(&buf); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "var buf: [2]Other = undefined; return read(&buf); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn write(p: ?*[2]u8) u8 { const a = p orelse return 0; a[0] = 7; return a[1]; }
        \\export fn start() u8 { const a = [2]u8{ 1, 2 }; return write(&a); }
    , "start"));
    gpa.free(try s.compile(
        \\fn unwrap(p: ?*[2]u8, fallback: *[2]u8) *[2]u8 { return p orelse fallback; }
        \\fn escape(fallback: *[2]u8) *[2]u8 {
        \\    var buf = [2]u8{ 1, 2 };
        \\    return unwrap(&buf, fallback);
        \\}
        \\export fn start() u8 { var buf: [2]u8 = undefined; return escape(&buf)[0]; }
    , "start"));
}

test "guarded field breaks preserve zero, full-width payloads and null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { addr: ?usize, context: ?*u8 };
        \\fn read(o: Options) u8 {
        \\    const n = o.addr orelse return 7;
        \\    return if (n == 0) 11 else if (n == 0x8000000000000001) 13 else 17;
        \\}
        \\fn pick(o: Options) u8 {
        \\    return read(.{
        \\        .addr = a: {
        \\            if (o.addr) |a| break :a a;
        \\            if (o.context != null) break :a null;
        \\            break :a @returnAddress();
        \\        },
        \\        .context = o.context,
        \\    });
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    if (pick(.{ .addr = 0, .context = &n }) != 11) return 1;
        \\    if (pick(.{ .addr = 0x8000000000000001, .context = null }) != 13) return 2;
        \\    return pick(.{ .addr = null, .context = &n });
        \\}
    , "start", 7);
}

test "folded guards skip dead operands and leave null to join with the capture" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn dead() u8 { @compileError("unselected break"); }
        \\fn pick(x: ?u8) u8 {
        \\    const result = b: {
        \\        if (x) |v| break :b v;
        \\        if (false) break :b dead();
        \\        if (true) break :b null;
        \\        break :b dead();
        \\    };
        \\    return result orelse 5;
        \\}
        \\export fn start() u8 { return pick(37) + pick(null); }
    , "start", 42);
}

test "guarded breaks poll once and unwind only the block before resuming" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn mark(p: *u32, digit: u32) void { p.* = p.* * 10 + digit; }
        \\fn poll(p: *u32, x: ?u8) ?u8 { mark(p, 1); return x; }
        \\fn testNext(p: *u32, stop: bool) bool { mark(p, 2); return stop; }
        \\fn fallback(p: *u32) u8 { mark(p, 3); return 19; }
        \\fn pick(p: *u32, x: ?u8, stop: bool) u8 {
        \\    defer mark(p, 7);
        \\    const got = b: {
        \\        defer mark(p, 5);
        \\        defer mark(p, 4);
        \\        if (poll(p, x)) |v| break :b v;
        \\        if (testNext(p, stop)) break :b null;
        \\        break :b fallback(p);
        \\    };
        \\    mark(p, 6);
        \\    return got orelse 23;
        \\}
        \\export fn start() u8 {
        \\    var n: u32 = 0;
        \\    if (pick(&n, 0, true) != 0) return 1;
        \\    if (n != 14567) return 2;
        \\    n = 0;
        \\    if (pick(&n, null, true) != 23) return 3;
        \\    if (n != 124567) return 4;
        \\    n = 0;
        \\    if (pick(&n, null, false) != 19) return 5;
        \\    if (n != 1234567) return 6;
        \\    return 42;
        \\}
    , "start", 42);
}

test "generic calls preserve optional scalar tags and full word payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(addr: ?usize, comptime fallback: u8, flag: ?bool) u8 {
        \\    const n = addr orelse return fallback;
        \\    if (flag orelse return 5) return 6;
        \\    return if (n == 0x8000000000000001) 37 else 7;
        \\}
        \\export fn start() u8 {
        \\    if (pick(null, 9, true) != 9) return 1;
        \\    if (pick(0, 9, true) != 6) return 2;
        \\    return pick(0, 9, null) + pick(0x8000000000000001, 9, false);
        \\}
    , "start", 42);
}

test "one possible payload in optional" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { x: u0 };
        \\fn tick(n: *u8) u0 { n.* += 1; return 0; }
        \\export fn start() u8 {
        \\    const a: ?S = .{ .x = 0 };
        \\    comptime { if (a.?.x != 0) unreachable; }
        \\    comptime { var c: ?S = .{ .x = 0 }; _ = &c; if (c.?.x != 0) unreachable; }
        \\    var n: u8 = 41;
        \\    var b: ?S = .{ .x = tick(&n) };
        \\    if ((b orelse return 1).x != 0) unreachable;
        \\    b = null;
        \\    if (b != null) unreachable;
        \\    return n;
        \\}
    , "start", 42);
}

test "one possible payload in error union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { x: u0 };
        \\export fn start() u8 {
        \\    const a: anyerror!S = .{ .x = 0 };
        \\    comptime { if ((a catch unreachable).x != 0) unreachable; }
        \\    comptime { var c: anyerror!S = .{ .x = 0 }; _ = &c; if ((c catch unreachable).x != 0) unreachable; }
        \\    var b: anyerror!S = .{ .x = 0 };
        \\    if ((b catch return 1).x != 0) unreachable;
        \\    b = error.Bad;
        \\    _ = b catch return 42;
        \\    return 2;
        \\}
    , "start", 42);
}

test "orelse record argument uses the edited default only for null" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const Loc = struct { start: i32 = ";
    const body =
        \\ };
        \\fn read(a: Loc) i32 { return a.start; }
        \\fn get(a: ?Loc) i32 { return read(a orelse .{}); }
        \\export fn start() i32 {
        \\    if (get(Loc{ .start = 23 }) != 23) return 0;
        \\    return -get(null);
        \\}
    ;
    try tests.checkSource(&s, head ++ "-1" ++ body, "start", 1);
    try tests.checkSource(&s, head ++ "-7" ++ body, "start", 7);
    try testing.expectError(error.TypeMismatch, s.compile(
        \\const Loc = struct { start: i32 = -1 };
        \\const Other = struct { start: i32 = -1 };
        \\fn read(a: Other) i32 { return a.start; }
        \\fn get(a: ?Loc) i32 { return read(a orelse .{}); }
        \\export fn start() i32 { return get(null); }
    , "start"));
}

test "orelse returns a contextual record before later cleanups" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { ptr: ?*u8 };
        \\fn get(input: ?*u8, trace: *u8) error{Empty}!R {
        \\    defer trace.* += 1;
        \\    errdefer trace.* += 100;
        \\    const ptr = input orelse return .{ .ptr = null };
        \\    defer trace.* += 10;
        \\    if (ptr.* == 0) return error.Empty;
        \\    return .{ .ptr = ptr };
        \\}
        \\export fn start() u8 {
        \\    var trace: u8 = 0;
        \\    var x: u8 = 42;
        \\    const a = get(null, &trace) catch return 1;
        \\    if (a.ptr != null or trace != 1) return 2;
        \\    const b = get(&x, &trace) catch return 3;
        \\    if (b.ptr != &x or trace != 12) return 4;
        \\    x = 0;
        \\    _ = get(&x, &trace) catch return trace;
        \\    return 5;
        \\}
    , "start", 123);
}

test "one possible payload returned through try" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct {
        \\    foo: void,
        \\    fn init() !@This() { return .{ .foo = {} }; }
        \\};
        \\fn check() !void {
        \\    var z: S = undefined;
        \\    (&z).* = try S.init();
        \\}
        \\export fn start() u8 { check() catch return 1; return 42; }
    , "start", 42);
}

test "one possible payload evaluates tuple fields once in order and copies only presence" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn tick(n: *u8, digit: u8) void { n.* = n.* * 10 + digit; }
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    var pair: ?struct { void, void } = null;
        \\    if (pair != null) unreachable;
        \\    pair = .{ tick(&n, 4), tick(&n, 2) };
        \\    const old = pair;
        \\    pair = null;
        \\    if (old == null or pair != null) unreachable;
        \\    return n;
        \\}
    , "start", 42);
}

test "one possible payload in optional tuple" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime T: type, comptime v: T) u8 {
        \\    const With = struct { value: T, n: u1 };
        \\    var w: With = undefined;
        \\    w = .{ .value = v, .n = 0 };
        \\    const S = struct { x: ?T };
        \\    var s: S = .{ .x = null };
        \\    if (s.x == w.value) unreachable;
        \\    s.x = w.value;
        \\    if (s.x != v) unreachable;
        \\    var two: ?struct { T, T } = undefined;
        \\    two = .{ w.value, w.value };
        \\    if (two == null or two.?[0] != v or two.?[1] != w.value) unreachable;
        \\    two = null;
        \\    if (two != null) unreachable;
        \\    return 21;
        \\}
        \\export fn start() u8 {
        \\    const E = enum { only };
        \\    if (comptime check(void, {}) + check(E, .only) != 42) unreachable;
        \\    return check(void, {}) + check(E, .only);
        \\}
    , "start", 42);
}

test "comptime optional comparison distinguishes singleton enum declarations" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const Other = enum { only };
        \\fn check(comptime T: type, comptime v: T) bool {
        \\    const S = struct { x: ?T };
        \\    const s: S = .{ .x = v };
        \\    return s.x == Other.only;
        \\}
        \\export fn start() u8 {
        \\    if (comptime check(enum { only }, .only)) return 1;
        \\    return 2;
        \\}
    , "start"));
    try testing.expectEqualStrings("incompatible enum types from distinct declarations", s.diagnostic.?.reason.lowering);
}

test "optional qualified integer parameters through callbacks" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ids = struct { const User = u32; const Group = User; };
        \\const Table = struct { call: *const fn (?Ids.User, ?Ids.Group) u8 };
        \\fn read(a: ?Ids.Group, b: ?Ids.User) u8 {
        \\    if (a == null) return if (b.? == 0) 17 else 1;
        \\    return if (a.? == 4294967295 and b == null) 42 else 2;
        \\}
        \\export fn start() u8 {
        \\    const table = Table{ .call = read };
        \\    return table.call(null, 0) + table.call(4294967295, null);
        \\}
    , "start", 59);
    try tests.checkSource(&s,
        \\const Ids = struct { const Wide = u64; };
        \\const Table = struct { call: *const fn (?u64, u8) u8 };
        \\fn read(n: ?Ids.Wide, tail: u8) u8 {
        \\    if (n == null) return tail;
        \\    return if (n.? == 18446744073709551615) tail else 0;
        \\}
        \\export fn start() u8 {
        \\    const table = Table{ .call = read };
        \\    return table.call(null, 9) + table.call(18446744073709551615, 76);
        \\}
    , "start", 85);
}

test "optional qualified union parameters through callbacks" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ui = struct { const Mode = union(enum) { off, on, count: u32 }; };
        \\const Table = struct { call: *const fn (?Ui.Mode) u8 };
        \\fn read(m: ?Ui.Mode) u8 {
        \\    if (m == null) return 17;
        \\    if (m.? == .off) return 4;
        \\    return @intCast(m.?.count);
        \\}
        \\fn forward(m: ?Ui.Mode) u8 { return read(m); }
        \\export fn start() u8 {
        \\    const table = Table{ .call = forward };
        \\    return table.call(null) + table.call(.off) + table.call(.{ .count = 42 });
        \\}
    , "start", 63);
}

test "optional qualified callback parameters retain nominal and optional identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Ui = struct {
        \\    const Mode = union(enum) { off, on };
        \\    const Other = union(enum) { off, on };
        \\};
        \\const Table = struct { call: *const fn (?Ui.Mode) u8 };
        \\export fn start() u8 {
        \\    const table = Table{ .call = read };
        \\    return table.call(null);
        \\}
    ;
    try tests.checkSource(&s, source ++ "fn read(m: ?Ui.Mode) u8 { _ = m; return 1; }", "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn read(m: ?Ui.Other) u8 { _ = m; return 1; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn read(m: Ui.Mode) u8 { _ = m; return 1; }", "start"));
}

test "optional pointer fields coerce call results and snapshot addresses" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const Foo = struct { field: ?*const i32 };
        \\        const glob: i32 = 999;
        \\        fn optionalPtr() *const i32 { return &glob; }
        \\        fn entry() u8 {
        \\            const x = Foo{ .field = optionalPtr() };
        \\            return @intFromBool(x.field.?.* == 999);
        \\        }
        \\    };
        \\    if (comptime S.entry() != 1) unreachable;
        \\    return S.entry();
        \\}
    , "start", 1);
    try tests.checkSource(&s,
        \\const R = struct { p: ?*i32 = null };
        \\export fn start() u8 {
        \\    var n: i32 = 7;
        \\    var r = R{ .p = null };
        \\    if (r.p != null) unreachable;
        \\    r.p = &n;
        \\    const old = r;
        \\    r.p = null;
        \\    old.p.?.* += 35;
        \\    if (r.p != null) unreachable;
        \\    return @intCast(n);
        \\}
    , "start", 42);
    const source =
        \\const R = struct { empty: ?*const u8 = null, p: ?*const u8 };
        \\fn pack(p: *const u8) R { return R{ .p = p }; }
        \\export fn start() u8 {
        \\    const r = comptime pack(&n);
        \\    if (r.empty != null or r.p != &n) unreachable;
        \\    return r.p.?.*;
        \\}
    ;
    try tests.checkSource(&s, "const n: u8 = 11;" ++ source, "start", 11);
    try tests.checkSource(&s, "const n: u8 = 73;" ++ source, "start", 73);
}

test "optional pointer fields check null, child type and const across copies" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const R = struct { p: ?*u8 = null }; const n: u8 = 11; ";
    try tests.checkSource(&s, head ++ "export fn start() u8 { const r = R{}; return r.p.?.*; }", "start", error.ReachedUnreachable);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "export fn start() u8 { const r = R{ .p = &n }; return r.p.?.*; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "export fn start() u8 { var x: i8 = 3; var r = R{}; r.p = &x; return r.p.?.*; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const R = struct { p: ?*const u8 };
        \\export fn start() u8 {
        \\    var x: u8 = 11;
        \\    const r = R{ .p = &x };
        \\    r.p.?.* = 0;
        \\    return x;
        \\}
    , "start"));
    inline for (.{ "const r = R{ .p = &x };", "var r = R{}; r.p = &x;", "var r = R{}; set(&r, &x);", "const r = pack(&x);" }) |init| {
        gpa.free(try s.compile(head ++
            \\fn set(r: *R, p: ?*u8) void { r.p = p; }
            \\fn pack(p: *u8) R { return R{ .p = p }; }
            \\fn leak() ?*u8 {
            \\    var x: u8 = 7;
        ++ init ++
            \\    const copy = r;
            \\    return copy.p;
            \\}
            \\export fn start() u8 { return leak().?.*; }
        , "start"));
    }
}

test "loop element assignments initialize conditional optional union fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Content = struct { value: []const u8 };
        \\const Doc = union(enum) { text: []const u8, markup: Content };
        \\const Item = struct { label: []const u8, doc: ?Doc };
        \\fn fill(items: []Item, labels: []const []const u8) void {
        \\    for (items, labels) |*it, c| {
        \\        it.* = .{ .label = c, .doc = if (c.len == 0) null else .{ .markup = .{ .value = c } } };
        \\    }
        \\}
        \\export fn start() usize {
        \\    var out: [2]Item = undefined;
        \\    fill(&out, &.{ "", "hi" });
        \\    const x = out[0];
        \\    const y = out[1];
        \\    if (x.doc != null) return 0;
        \\    if (y.doc) |d| return d.markup.value.len;
        \\    return 1;
        \\}
    , "start", 2);
}

test "conditional optional field initializes only the selected record payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Child = struct { n: u8 };
        \\const Parent = struct { before: u8, item: ?Child, after: u8 };
        \\var calls: u8 = 0;
        \\fn tick() u8 { calls += 1; return calls; }
        \\fn decide(skip: bool) bool { if (tick() != 2) unreachable; return skip; }
        \\fn make(skip: bool) Parent {
        \\    return .{ .before = tick(), .item = if (decide(skip)) null else .{ .n = tick() }, .after = tick() };
        \\}
        \\export fn start() u8 {
        \\    const p = make(
    ;
    const tail =
        \\    );
        \\    const middle: u8 = if (p.item) |v| v.n else 0;
        \\    return p.before * 100 + middle * 10 + p.after;
        \\}
    ;
    try tests.checkSource(&s, source ++ "true" ++ tail, "start", 103);
    try tests.checkSource(&s, source ++ "false" ++ tail, "start", 134);
}

test "optional field captures a record from one call and forwards its slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Input = struct { n: u8, bytes: []const u8 };
        \\const Item = struct { value: u8, text: []const u8 };
        \\const Out = struct { item: ?Item, after: u8 };
        \\var calls: u8 = 0;
        \\fn get(have: bool) ?Input {
        \\    calls += 1;
        \\    if (have) return .{ .n = 38, .bytes = "xy" };
        \\    return null;
        \\}
        \\fn make(have: bool) Out {
        \\    return .{ .item = if (get(have)) |v| .{ .value = v.n, .text = v.bytes } else null, .after = calls };
        \\}
        \\export fn start() u8 {
        \\    const a = make(false);
        \\    if (a.item != null or a.after != 1) return 1;
        \\    const b = make(true);
        \\    if (b.after != 2 or b.item.?.text[1] != 'y') return 2;
        \\    return b.item.?.value + b.after + @as(u8, @intCast(b.item.?.text.len));
        \\}
    , "start", 42);
}

test "nested field casts use the wide destination and check its bounds" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Stamp = struct { n: i96 };
        \\const R = struct { item: ?Stamp, other: Stamp };
        \\fn make(skip: bool, n: i128) R {
        \\    return .{ .item = if (skip) null else .{ .n = @intCast(n) }, .other = .{ .n = @intCast(n - 1) } };
        \\}
        \\export fn start() u8 { const r = make(
    ;
    try tests.checkSource(&s, source ++ "false, -0x10000000000000001); if (r.item.?.n != -0x10000000000000001) return 1; if (r.other.n != -0x10000000000000002) return 2; return 42; }", "start", 42);
    try tests.checkSource(&s, source ++ "true, 0x800000000000000000000000); if (r.item != null) return 1; return 37; }", "start", 37);
    try tests.checkSource(&s, source ++ "false, 0x800000000000000000000000); _ = r; return 0; }", "start", error.OutOfRange);
}

test "conditional optional field resolves the payload in the declaring file" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Parent = @import("parent.zig").Parent;
        \\var calls: u8 = 0;
        \\fn tick() u8 { calls += 1; return calls; }
        \\fn make(set: bool) Parent {
        \\    return .{ .item = if (set) .{ .n = tick() } else null, .after = tick() };
        \\}
        \\export fn start() u8 { const p = make(
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source ++ "true); return p.after; }" },
        .{ .path = "parent.zig", .bytes = "pub const Parent = struct { item: ?@import(\"child.zig\").Child, after: u8 };" },
        .{ .path = "child.zig", .bytes = "pub const Child = struct { n: u8 };" },
    };
    try tests.checkFiles(&s, &files, "start", 2);
    files[0].bytes = source ++ "false); return p.after; }";
    try tests.checkFiles(&s, &files, "start", 1);
}

test "return initializer forwards imported optional record fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Result = @import("result.zig");
        \\const File = @import("file.zig");
        \\const Pipes = struct { input: ?File, output: ?File };
        \\fn make(set: bool) Pipes {
        \\    return .{ .input = if (set) .{ .handle = 42 } else null, .output = null };
        \\}
        \\fn forward(set: bool) Result {
        \\    const pipes = make(set);
        \\    return .{ .first = pipes.output, .second = pipes.input };
        \\}
        \\export fn start() u8 {
        \\    const r = forward(true);
        \\    if (r.first != null or forward(false).second != null) return 1;
        \\    if (r.second) |file| return file.handle;
        \\    return 2;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "result.zig", .bytes = "const File = @import(\"file.zig\"); first: ?File, second: ?File," },
        .{ .path = "file.zig", .bytes = "handle: u8," },
        .{ .path = "other.zig", .bytes = "handle: u8," },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "const File = @import(\"other.zig\"); first: ?File, second: ?File,";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "an imported optional field of a mutable record supports value and pointer receivers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Item = @import("item.zig");
        \\const Pair = struct { first: ?Item, second: ?Item };
        \\fn read(value: ?Item) u8 {
        \\    var pair = Pair{ .first = .{ .n = 9 }, .second = value };
        \\    const old = pair.second.?.get();
        \\    pair.second.?.set(13);
        \\    return old + pair.first.?.get() + pair.second.?.get();
        \\}
        \\export fn start() u8 { return read(
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source ++ ".{ .n = 20 }); }" },
        .{ .path = "item.zig", .bytes =
        \\n: u8,
        \\pub fn get(item: @This()) u8 { return item.n; }
        \\pub fn set(item: *@This(), n: u8) void { item.n = n; }
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = source ++ "null); }";
    try tests.checkFiles(&s, &files, "start", error.ReachedUnreachable);
}

test "incomplete pointer stores null and false in an optional boolean field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Storage = union { i: u32, j: u32 };
        \\const Node = struct { pad: []Storage, flag: ?bool, guard: u8 };
        \\const Raw = struct { pad: []u32, flag: ?bool, guard: u8 };
        \\fn update(raw: *anyopaque, clear: bool) void {
        \\    const n: *Node = @ptrCast(@alignCast(raw));
        \\    change(n, clear);
        \\}
        \\fn change(n: *Node, clear: bool) void {
        \\    if (clear) n.flag = null else n.flag = false;
        \\}
        \\export fn start() u8 {
        \\    var buf = [_]u32{1};
        \\    var n: Raw = .{ .pad = &buf, .flag = true, .guard = 42 };
        \\    update(&n, true);
        \\    if (n.flag != null) return 1;
        \\    update(&n, false);
        \\    if (n.flag orelse true) return 2;
        \\    return n.guard;
        \\}
    , "start", 42);
}

test "incomplete pointer captures an optional record before clearing it" {
    const source =
        \\const Child = @import("child.zig");
        \\fn take(child: *Child) i32 {
        \\    if (child.input) |file| {
        \\        child.input = null;
        \\        return file.handle;
        \\    }
        \\    return 7;
        \\}
        \\const Ops = struct { f: *const fn (*Child) i32 };
        \\export fn start() u8 { const o = Ops{ .f = take }; _ = o; return 0; }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{
        struct { handle: i32, flags: struct { nonblocking: bool } },
        struct { handle: i32, data: []const u8 },
    }, .{
        "handle: i32, flags: Flags, const Flags = struct { nonblocking: bool };",
        "handle: i32, data: []const u8,",
    }) |File, decl| {
        try s.beginFiles(&.{
            .{ .path = "root.zig", .bytes = source },
            .{ .path = "child.zig", .bytes = "const File = @import(\"file.zig\"); pad: i96, input: ?File," },
            .{ .path = "file.zig", .bytes = decl },
        }, "start");
        defer s.cancel();
        const Child = struct { pad: i96, input: ?File };
        var cells: [128]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const graph = try tests.prepareGraph(&s, "root.zig:take", &mem);
        const ptr = try mem.alloc(@sizeOf(Child), @alignOf(Child));
        const input = ptr + @offsetOf(Child, "input");
        var frames: [4]ir.Frame = undefined;
        var scratch: [64]u64 = undefined;
        try mem.store(input + @sizeOf(File), 1, 0);
        try testing.expectEqual(7, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 32 }, &mem));
        try mem.store(input + @offsetOf(File, "handle"), 4, 1234);
        if (@hasField(File, "flags")) {
            try mem.store(input + @offsetOf(File, "flags"), 1, 1);
        } else {
            try mem.store(input + @offsetOf(File, "data"), 8, ptr);
            try mem.store(input + @offsetOf(File, "data") + 8, 8, 0);
        }
        try mem.store(input + @sizeOf(File), 1, 1);
        try testing.expectEqual(1234, try graph.execute(&.{ptr}, &frames, &scratch, .{ .blocks = 32 }, &mem));
        try testing.expectEqual(0, try mem.load(input + @sizeOf(File), 1));
    }
}

test "a by-value argument snapshots an unwrapped pointer before the callee writes through an alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const State = @import("state.zig");
        \\fn read(value: State, ptr: *State) u8 {
        \\    ptr.first = 77;
        \\    return value.first;
        \\}
        \\fn run(opt: ?*State) u8 {
        \\    const p = opt orelse return 0;
        \\    return read(p.*, p);
        \\}
        \\export fn start() u8 {
        \\    var state: State = .{ .first = 9, .last = 34 };
        \\    const old = run(&state);
        \\    return old + state.first;
        \\}
        },
        .{ .path = "state.zig", .bytes = "first: u8, last: u32," },
    }, "start", 86);
}

test "nested optional storage snapshots a dereferenced record through an incomplete pointer" {
    const source =
        \\const Child = @import("child.zig");
        \\const Usage = @import("usage.zig");
        \\fn save(child: *Child, p: *Usage) void {
        \\    child.stats.usage = p.*;
        \\}
        \\const Ops = struct { f: *const fn (*Child, *Usage) void };
        \\export fn start() u8 { const o = Ops{ .f = save }; _ = o; return 0; }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "child.zig", .bytes =
        \\const Usage = @import("usage.zig");
        \\pad: i96, stats: Stats,
        \\const Stats = struct {
        \\    guard: u64, usage: @TypeOf(initial) = initial,
        \\    const initial = @as(?Usage, null);
        \\};
        },
        .{ .path = "usage.zig", .bytes = "first: u64, last: u32," },
    };
    try s.beginFiles(&files, "start");
    const Usage = struct { first: u64, last: u32 };
    const Stats = struct { guard: u64, usage: ?Usage };
    const Child = struct { pad: i96, stats: Stats };
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:save", &mem);
    const ptr = try mem.alloc(@sizeOf(Child), @alignOf(Child));
    const stats = ptr + @offsetOf(Child, "stats");
    const dest = stats + @offsetOf(Stats, "usage");
    const src = try mem.alloc(@sizeOf(Usage), @alignOf(Usage));
    try mem.store(stats + @offsetOf(Stats, "guard"), 8, 91);
    try mem.store(dest + @sizeOf(Usage), 1, 0);
    try mem.store(src + @offsetOf(Usage, "first"), 8, 123);
    try mem.store(src + @offsetOf(Usage, "last"), 4, 456);
    var frames: [4]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    _ = try graph.execute(&.{ ptr, src }, &frames, &scratch, .{ .blocks = 32 }, &mem);
    try mem.store(src + @offsetOf(Usage, "first"), 8, 789);
    try testing.expectEqual(91, try mem.load(stats + @offsetOf(Stats, "guard"), 8));
    try testing.expectEqual(1, try mem.load(dest + @sizeOf(Usage), 1));
    try testing.expectEqual(123, try mem.load(dest + @offsetOf(Usage, "first"), 8));
    try testing.expectEqual(456, try mem.load(dest + @offsetOf(Usage, "last"), 4));
    s.cancel();

    files[2].bytes = "data: []const u8,";
    const View = struct { data: []const u8 };
    const WithView = struct { pad: i96, stats: struct { guard: u64, usage: ?View } };
    const field = @offsetOf(WithView, "stats") + @offsetOf(@FieldType(WithView, "stats"), "usage");
    try s.beginFiles(&files, "start");
    mem = memory.Memory.init(&cells);
    const copy = try tests.prepareGraph(&s, "root.zig:save", &mem);
    const out = try mem.alloc(@sizeOf(WithView), @alignOf(WithView));
    const view = try mem.alloc(@sizeOf(View), @alignOf(View));
    const data = try mem.alloc(3, 1);
    try mem.store(view, 8, data);
    try mem.store(view + 8, 8, 3);
    _ = try copy.execute(&.{ out, view }, &frames, &scratch, .{ .blocks = 32 }, &mem);
    try mem.store(view + 8, 8, 0);
    try testing.expectEqual(data, try mem.load(out + field, 8));
    try testing.expectEqual(3, try mem.load(out + field + 8, 8));
    try testing.expectEqual(1, try mem.load(out + field + @sizeOf(View), 1));
    s.cancel();
}

test "null initializer lays out a sibling record payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Header = struct {
        \\    cache: ?Cache,
        \\    version: u8,
        \\    const Cache = struct { data: []const u8 };
        \\};
        \\export fn start() usize {
        \\    const h = Header{ .cache = null, .version = 3 };
        \\    return h.version;
        \\}
    , "start", 3);
}

test "a pointer stores a record parameter in a nested optional field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Position = struct { n: u8 };
        \\const Item = struct { name: []const u8, pos: Position };
        \\const Unit = struct { first: ?Item };
        \\fn write(unit: *Unit, site: Item) void {
        \\    if (unit.first == null) unit.first = site;
        \\}
        \\export fn start() u8 {
        \\    var u: Unit = .{ .first = null };
        \\    write(&u, .{ .name = "!", .pos = .{ .n = 9 } });
        \\    write(&u, .{ .name = "?", .pos = .{ .n = 1 } });
        \\    const first = u.first.?;
        \\    return first.name[0] + first.pos.n;
        \\}
    , "start", 42);
}

test "an optional field read through a pointer snapshots nested records and slice descriptors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Position = struct { n: u8 };
        \\const Item = struct { name: []const u8, pos: Position };
        \\const Unit = struct { first: ?Item };
        \\fn read(unit: *const Unit) u8 {
        \\    var d = unit.first.?;
        \\    d.pos.n += 1;
        \\    return d.pos.n + d.name[0];
        \\}
        \\export fn start() u8 {
        \\    const u: Unit = .{ .first = .{ .name = "!", .pos = .{ .n = 8 } } };
        \\    const result = read(&u);
        \\    return if (read(&u) == result) result else 0;
        \\}
    , "start", 42);
}

test "nested optional record field owns its payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Child = struct { y: u8 };
        \\    const Parent = struct { x: ?Child };
        \\    var p = Parent{ .x = Child{ .y = 127 } };
        \\    _ = &p;
        \\    return p.x.?.y;
        \\}
    , "start", 127);
}

test "optional record copies preserve independent tags and payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Child = struct { n: u16 };
        \\const Parent = struct { left: ?Child = null, right: ?Child, guard: u8 };
    ;
    try tests.checkSource(&s, source ++
        \\fn check() u8 {
        \\    var c = Child{ .n = 513 };
        \\    var p = Parent{ .right = c, .guard = 93 };
        \\    c.n = 77;
        \\    if (p.left != null or p.right.?.n != 513) unreachable;
        \\    const old = p.right;
        \\    const prev = p;
        \\    p.left = p.right;
        \\    if (p.right) |*v| v.n = 19;
        \\    if (p.right.?.n != 19 or p.left.?.n != 513) unreachable;
        \\    p.right = null;
        \\    if (p.right != null or old.?.n != 513) unreachable;
        \\    if (prev.left != null or prev.right.?.n != 513) unreachable;
        \\    p.left = p.right;
        \\    if (p.left != null) unreachable;
        \\    p.right = .{ .n = 0 };
        \\    if (p.right.?.n != 0) unreachable;
        \\    return p.guard;
        \\}
        \\export fn start() u8 {
        \\    if (@sizeOf(Parent) != 10 or @alignOf(Parent) != 2) unreachable;
        \\    if (comptime check() != 93) unreachable;
        \\    return check();
        \\}
    , "start", 93);
    try tests.checkSource(&s, source ++
        \\export fn start() u8 {
        \\    var p = Parent{ .right = .{ .n = 73 }, .guard = 19 };
        \\    p.right = null;
        \\    return @intCast(p.right.?.n);
        \\}
    , "start", error.ReachedUnreachable);
}

test "checked nested optional addresses only modify payload bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Leaf = struct { n: u8 };
        \\const Inner = struct { x: ?Leaf };
        \\const Outer = struct { a: ?Inner };
        \\export fn start() u8 {
        \\    var t = Outer{ .a = .{ .x = .{ .n = 11 } } };
        \\    const old = t;
        \\    const addr = &t.a.?.x.?;
        \\    t.a.?.x.?.n = 8;
        \\    if (addr.n != 8) unreachable;
        \\    t.a.?.x = null;
        \\    addr.n = 77;
        \\    if (t.a == null or t.a.?.x != null) unreachable;
        \\    return old.a.?.x.?.n;
        \\}
    , "start", 11);
}

test "wrapped method receivers snapshot values and borrow pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        x: u8,
        \\        fn read(v: ?@This()) u8 { return v.?.x; }
        \\        fn bump(v: ?*@This()) void { const ptr = v.?; ptr.x += 3; }
        \\        fn checked(v: anyerror!@This(), alias: *@This()) !u8 {
        \\            alias.x = 41;
        \\            return (try v).x;
        \\        }
        \\    };
        \\    var s = S{ .x = 5 };
        \\    const p = &s;
        \\    s.bump();
        \\    p.bump();
        \\    const before = s.checked(p) catch unreachable;
        \\    return before + s.read();
        \\}
    , "start", 52);
}

test "wrapped method receivers require matching identity, depth and access" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "?Other", "?*const Other", "anyerror!Other", "??*const @This()", "?*@This()" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(
            \\const Other = struct { x: u8 };
            \\const S = struct {
            \\    x: u8,
            \\    fn read(_:
        ++ " " ++ ty ++
            \\) u8 { return 3; }
            \\};
            \\export fn start() u8 { const s = S{ .x = 7 }; return s.read(); }
        , "start"));
    }
}

test "optional empty record capture follows the presence byte" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(clear: bool) u8 {
        \\    const Empty = struct {
        \\        fn read(_: *@This()) u8 { return 7; }
        \\    };
        \\    const Holder = struct { payload: ?Empty = .{} };
        \\    var h: Holder = .{};
        \\    if (h.payload == null) unreachable;
        \\    if (clear) h.payload = null;
        \\    if ((h.payload == null) != clear) unreachable;
        \\    if (h.payload) |*p| return p.read();
        \\    return 3;
        \\}
        \\export fn start() u8 { return check(true) * 10 + check(false); }
    , "start", 37);
}

test "empty error union pointer capture follows the field status" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(fail: bool) u8 {
        \\    const B = struct {
        \\        fn read(_: *@This()) u8 { return 7; }
        \\    };
        \\    const A = struct { n: u32 = 1234, b: anyerror!B = .{}, other: ?B = .{} };
        \\    var a: A = .{};
        \\    const ptr = &a;
        \\    if (fail) ptr.b = error.Bad;
        \\    if (ptr.n != 1234 or ptr.other == null) unreachable;
        \\    if (ptr.b) |*p| return p.read() else |_| return 3;
        \\}
        \\export fn start() u8 { return check(true) * 10 + check(false); }
    , "start", 37);
}

test "optional pointer preserves the identity of an empty record" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Empty = struct {};
        \\const Other = struct {};
        \\export fn start() u8 {
        \\    var e = Empty{};
        \\    const absent: ?*Empty = null;
        \\    if (absent != null) unreachable;
    ;
    try tests.checkSource(&s, source ++
        \\    const present: ?*Empty = &e;
        \\    if (present == null) unreachable;
        \\    return 7;
        \\}
    , "start", 7);
    try testing.expectError(error.TypeMismatch, s.begin(source ++
        \\    const wrong: ?*Other = &e;
        \\    return @intFromBool(wrong != null);
        \\}
    , "start"));
}

test "nested return casts use the innermost field width" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Result = struct { handle: u16, file: struct { handle: u8 } };
        \\fn open(n: u32) error{Bad}!Result {
        \\    if (n == 0) return error.Bad;
        \\    return .{ .handle = @intCast(n + 1), .file = .{ .handle = @intCast(n) } };
        \\}
        \\export fn start() u16 {
        \\    const r = open(
    ;
    const tail = ") catch return 0; return r.handle + r.file.handle; }";
    try tests.checkSource(&s, source ++ "255" ++ tail, "start", 511);
    try tests.checkSource(&s, source ++ "256" ++ tail, "start", error.OutOfRange);
    try tests.checkSource(&s, source ++ "0" ++ tail, "start", 0);
}

test "cast result locations preserve the payload type through optional and error returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn check(n: u16) !u8 {
        \\    const S = struct {
        \\        const Tag = enum(u8) { _ };
        \\        const E = error{Missing};
        \\        fn a(x: u16) ?Tag { return @fromBackingInt(@intCast(x)); }
        \\        fn b(x: f32) E!u8 { return @intFromFloat(x); }
        \\        fn c(x: u16) E!?Tag { return @fromBackingInt(@intCast(x)); }
        \\    };
        \\    const a = S.a(n) orelse return error.Missing;
        \\    const b = try S.b(17.75);
        \\    const c = try S.c(n + 1) orelse return error.Missing;
        \\    return @backingInt(a) + b + @backingInt(c);
        \\}
        \\fn run(n: u16) u8 { return check(n) catch unreachable; }
    ;
    try tests.checkSource(&s, source ++
        \\export fn start() u8 {
        \\    const folded = comptime run(3);
        \\    return folded + run(11);
        \\}
    , "start", 64);
    try tests.checkSource(&s, source ++ "export fn start() u8 { return run(255); }", "start", error.OutOfRange);
}

test "projected optional contexts use the pointer word for presence" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("state.zig");
        \\const Ops = struct { probe: *const fn (*R) usize };
        \\fn ops() Ops { return .{ .probe = probe }; }
        \\export fn start() u8 { const o = ops(); _ = o; return 37; }
        \\fn probe(r: *R) usize {
        \\    if (r.ctx) |p| {
        \\        r.ctx = null;
        \\        return @intFromPtr(p);
        \\    }
        \\    return 3;
        \\}
        },
        .{ .path = "state.zig", .bytes =
        \\guard: u64,
        \\ctx: ?*anyopaque align(@max(@alignOf(?*anyopaque), 4)),
        \\id: ?@import("types.zig").Id,
        },
        .{ .path = "types.zig", .bytes = "pub const Id = i16;" },
    };
    try s.beginFiles(&files, "start");
    const replay = try s.state.building.units.get("root.zig:probe").?.state.ready.prepareReplay();
    const R = struct { guard: u64, ctx: ?*anyopaque, id: ?i16 };
    var cells: [@sizeOf(R) + 8]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const ptr = try mem.alloc(@sizeOf(R), @alignOf(R));
    try mem.store(ptr + @offsetOf(R, "guard"), 8, 17);
    try mem.store(ptr + @offsetOf(R, "ctx"), 8, 0x1234567800000000);
    var scratch: [64]u64 = undefined;
    for ([_]u64{ 0x1234567800000000, 3 }) |expected| {
        try testing.expectEqual(expected, try replay.executeMemory(&.{ptr}, &.{}, &scratch, 16, &mem, &.{}));
    }
    try testing.expectEqual(17, try mem.load(ptr + @offsetOf(R, "guard"), 8));
    try s.generate();
    gpa.free(try s.finish());
}

test "projected optional aliases follow payload layout across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("state.zig");
        \\const Ops = struct { probe: *const fn (*R) u8 };
        \\fn ops() Ops { return .{ .probe = probe }; }
        \\export fn start() u8 { const o = ops(); _ = o; return 37; }
        \\fn probe(r: *R) u8 {
        \\    _ = r.section orelse return 3;
        \\    const id = r.id orelse return 5;
        \\    return if (id == -7) 11 else 13;
        \\}
        },
        .{ .path = "state.zig", .bytes =
        \\const Section = if (@import("builtin").os.tag == .windows) u32 else void;
        \\const Id = @import("types.zig").Id;
        \\ctx: ?*anyopaque,
        \\section: ?Section,
        \\id: ?Id,
        },
        .{ .path = "types.zig", .bytes = "" },
    };
    inline for (.{ i32, i16 }) |Id| {
        files[2].bytes = "pub const Id = " ++ @typeName(Id) ++ ";";
        try s.beginFiles(&files, "start");
        const unit = s.state.building.units.get("root.zig:probe").?;
        const replay = try unit.state.ready.prepareReplay();
        const R = struct { ctx: ?*anyopaque, section: ?void, id: ?Id };
        for ([_]?Id{ null, null, -7, 0 }, [_]u8{ 3, 5, 11, 13 }, 0..) |id, expected, i| {
            var cells: [@sizeOf(R) + 8]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const ptr = try mem.alloc(@sizeOf(R), @alignOf(R));
            try mem.store(ptr + @offsetOf(R, "section"), 1, @intFromBool(i != 0));
            const addr = ptr + @offsetOf(R, "id");
            try mem.store(addr + @sizeOf(Id), 1, @intFromBool(id != null));
            if (id) |n| try mem.store(addr, @sizeOf(Id), @bitCast(@as(i64, n)));
            var scratch: [64]u64 = undefined;
            try testing.expectEqual(expected, try replay.executeMemory(&.{ptr}, &.{}, &scratch, 16, &mem, &.{}));
        }
        try s.generate();
        gpa.free(try s.finish());
    }
}

test "zero-bit optional fields have independent presence bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { a: ?u0, b: ?void, c: ?noreturn };
        \\fn check(live: bool) u8 {
        \\    var s = S{ .a = null, .b = {}, .c = null };
        \\    if (live) s.a = 0;
        \\    if (s.b != {} or s.c != null) unreachable;
        \\    s.b = null;
        \\    if (s.a == null) return 3;
        \\    if (s.a.? != 0 or s.b != null) unreachable;
        \\    return 7;
        \\}
        \\export fn start() u8 {
        \\    if (@sizeOf(S) != 2) unreachable;
        \\    const a = comptime check(true);
        \\    const b = comptime check(false);
        \\    if (a != 7 or b != 3) unreachable;
        \\    return check(true) * 10 + check(false);
        \\}
    , "start", 73);
    try tests.checkSource(&s,
        \\fn unwrap(x: ?u0) u8 {
        \\    _ = x.?;
        \\    return 1;
        \\}
        \\export fn start() u8 { return unwrap(null); }
    , "start", error.ReachedUnreachable);
}

test "generic void field wraps a live value even when read from runtime storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime T: type, comptime v: T) u8 {
        \\    const With = struct { value: T, n: u8 };
        \\    var w: With = undefined;
        \\    w = .{ .value = v, .n = 4 };
        \\    const S = struct { x: ?T };
        \\    var s: S = .{ .x = null };
        \\    if (s.x == v) unreachable;
        \\    s.x = w.value;
        \\    if (s.x == null or s.x != v) unreachable;
        \\    _ = s.x.?;
        \\    return w.n;
        \\}
        \\export fn start() u8 {
        \\    const n = comptime check(void, {});
        \\    return n + check(void, {});
        \\}
    , "start", 8);
}

test "optional noreturn runs the call once and only the null path continues" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn nothing(p: *u8) ?noreturn {
        \\    p.* += 1;
        \\    return null;
        \\}
        \\fn check() u8 {
        \\    var n: u8 = 1;
        \\    if (nothing(&n)) |_| @compileError("live");
        \\    nothing(&n) orelse return n;
        \\    @compileError("continued");
        \\}
        \\export fn start() u8 {
        \\    if (@sizeOf(?noreturn) != 0) unreachable;
        \\    if (comptime check() != 3) unreachable;
        \\    return check();
        \\}
    , "start", 3);
}

test "nullable record fields default to null and follow the named pointee across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const list =
        \\const List = struct { first: ?*const Node = null };
        \\var head = Node{ .value = 42 };
        \\export fn start() u8 {
        \\    const empty = List{};
        \\    if (empty.first != null) return 1;
        \\    const list = List{ .first = &head };
        \\    if (list.first.?.next != null) return 2;
        \\    return list.first.?.value;
        \\}
    ;
    try tests.checkSource(&s, list ++ "const Node = struct { next: ?*Node = null, value: u8 };", "start", 42);
    try tests.checkSource(&s, list ++ "const Node = struct { next: ?*Node = null, pad: u64 = 9, value: u8 };", "start", 42);
    try testing.expectError(error.NarrowingReturn, s.begin(list ++ "const Node = struct { next: ?*Node = null, value: u16 };", "start"));
}

test "a file singleton initializes an imported list without laying out its nodes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Self = @This();
        \\const List = @import("list.zig");
        \\queue: List = .{},
        \\count: u8 = 13,
        \\var state: Self = .{};
        \\export fn start() u8 {
        \\    if (state.queue.first != null) return 1;
        \\    return state.count;
        \\}
    ;
    const list = "const Self = @This(); first: ?*Node = null, const Node = struct { parent: Self, next: ?*Node = null };";
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "list.zig", .bytes = list } }, "start", 13);
}

test "optional array fields capture a record payload by value" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { id: usize, scores: ?[3]u16 = null };
        \\fn pick(item: Item) usize {
        \\    if (item.scores) |v| return item.id + v[0] + v[2];
        \\    return item.id * 2;
        \\}
        \\export fn start() usize {
        \\    return pick(.{ .id = 5 }) + pick(.{ .id = 3, .scores = .{ 12, 8, 17 } });
        \\}
    , "start", 42);
    const source =
        \\const Sample = struct { levels: ?[2]f32 };
        \\fn check(p: *const Sample, i: usize) u8 {
        \\    if (p.levels) |v| return if (v[i] == 2.5) 9 else 1;
        \\    return 3;
        \\}
        \\export fn start() u8 {
        \\    if (check(&.{ .levels = null }, 2) != 3) return 0;
        \\    return check(&.{ .levels = .{ 1.0, 2.5 } },
    ;
    try tests.checkSource(&s, source ++ "1); }", "start", 9);
    try tests.checkSource(&s, source ++ "2); }", "start", error.OutOfBounds);
}

test "optional array fields capture in a specialized nested record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Page(comptime width: usize) type {
        \\    return struct {
        \\        const Settings = struct { border: ?[8]u8 = null, size: usize = width };
        \\        pub fn read(settings: Settings) usize {
        \\            if (settings.border) |b| return b[5];
        \\            return settings.size;
        \\        }
        \\    };
        \\}
        \\const Small = Page(17);
        \\export fn start() usize { return Small.read(.{}); }
    , "start", 17);
}

test "nested methods forward optional fixed byte arrays by value" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Page(comptime size: usize) type {
        \\    return struct {
        \\        const width = size;
        \\        pub const Row = struct {
        \\            base: u8,
        \\            pub fn make() Row { return .{ .base = 5 }; }
        \\            fn read(comptime n: usize, data: ?[n]u8) u8 {
        \\                if (data) |bytes| return bytes[2];
        \\                return 12;
        \\            }
        \\            pub fn forward(self: Row, data: ?[width]u8) u8 {
        \\                return self.base + read(width, data);
        \\            }
        \\        };
        \\    };
        \\}
        \\const Small = Page(3);
        \\export fn start() u8 {
        \\    const row = Small.Row.make();
        \\    return row.forward(null) + row.forward(.{ 1, 2, 20 });
        \\}
    , "start", 42);
}

test "returned array field types the splat fallback of an optional parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const Row = struct { bytes: ";
    const tail =
        \\    fn make(opt: ?[3]u8) Row { return Row{ .bytes = opt orelse @splat(5) }; }
        \\};
        \\export fn start() u8 {
        \\    const a = Row.make(null);
        \\    const b = Row.make(.{ 1, 2, 39 });
        \\    if (a.bytes[0] != 5 or a.bytes[1] != 5 or a.bytes[2] != 5) return 0;
        \\    return b.bytes[0] + b.bytes[1] + b.bytes[2];
        \\}
    ;
    try tests.checkSource(&s, head ++ "[3]u8," ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "[4]u8," ++ tail, "start"));
}

test "optional arrays snapshot the payload and keep writes on the taken path" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(take: bool) u8 {
        \\    var a: ?[3]f32 = @splat(2.5);
        \\    const saved = a.?;
        \\    a.?[0] = 15.0;
        \\    var b: ?[3]f32 = null;
        \\    if (take) b = a;
        \\    a.?[0] = 9.0;
        \\    if (saved[0] != 2.5) unreachable;
        \\    if (b == null) return 4;
        \\    if (b.?[0] != 15.0 or b.?[2] != 2.5) unreachable;
        \\    return 7;
        \\}
        \\export fn start() u8 {
        \\    return pick(true) * 10 + pick(false);
        \\}
    , "start", 74);
    try tests.checkSource(&s,
        \\fn bump(p: *u8) u8 {
        \\    p.* += 1;
        \\    return p.*;
        \\}
        \\fn run(take: bool) u8 {
        \\    var n: u8 = 3;
        \\    var a: ?[3]u8 = null;
        \\    if (take) a = @splat(bump(&n));
        \\    const b = a;
        \\    a = .{ 2, 6, 9 };
        \\    if (b == null) return n;
        \\    return b.?[2] + n + a.?[1];
        \\}
        \\export fn start() u8 {
        \\    return run(true) * 10 + run(false);
        \\}
    , "start", 143);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var a: ?[2]u8 = null;
        \\    a.?[1] = 3;
        \\    return 0;
        \\}
    , "start", error.ReachedUnreachable);
}

test "optional payload addresses alias static records across replacement" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const Foo = struct { a: i32 };
        \\        var global: ?Foo = null;
        \\        pub fn get() anyerror!*Foo { return &global.?; }
        \\    };
        \\    S.global = S.Foo{ .a = 13 };
        \\    const p = S.get() catch unreachable;
        \\    const old = S.global;
        \\    if (p.a != 13) unreachable;
        \\    S.global = S.Foo{ .a = 29 };
        \\    const q = S.get() catch unreachable;
        \\    p.a += 7;
        \\    if (old.?.a != 13) unreachable;
        \\    return @intCast(q.a);
        \\}
    , "start", 36);
    try tests.checkSource(&s,
        \\const Foo = struct { a: i32 };
        \\var global: ?Foo = null;
        \\export fn start() u8 {
        \\    const p = &global.?;
        \\    _ = p;
        \\    return 0;
        \\}
    , "start", error.ReachedUnreachable);
}

test "optional payload addresses retain the caller's storage and pointer alignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn update(p: *align(1) ?u32) void {
        \\    comptime if (@TypeOf(&p.*.?) != *align(1) u32) @compileError("alignment");
        \\    const q = &p.*.?;
        \\    q.* = p.*.? + 17;
        \\}
        \\fn read(p: *align(2) const ?u32) u32 {
        \\    comptime if (@TypeOf(&p.*.?) != *align(2) const u32) @compileError("const alignment");
        \\    return p.*.?;
        \\}
        \\export fn start() u8 {
        \\    var x: ?u32 = 10;
        \\    update(&x);
        \\    return @intCast(read(&x));
        \\}
    , "start", 27);
}

test "optional locals keep presence separate from payload writes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(take: bool) u8 {
        \\    var x: ?u8 = null;
        \\    if (take) x = 12;
        \\    if (take) x.? += 3;
        \\    return x orelse 8;
        \\}
        \\export fn start() u8 {
        \\    var x: ?bool = false;
        \\    const p = &x.?;
        \\    x = null;
        \\    p.* = true;
        \\    if (x != null) unreachable;
        \\    return pick(true) * 10 + pick(false);
        \\}
    , "start", 158);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var x: ?bool = null;
        \\    x.? = true;
        \\    return 0;
        \\}
    , "start", error.ReachedUnreachable);
}

test "comptime assignment makes an optional integer payload writable" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    comptime {
        \\        var x: ?i32 = null;
        \\        x = 2;
        \\        x.? *= 10;
        \\        if (x.? != 20) @compileError("wrong payload");
        \\    }
        \\    return 0;
        \\}
    , "start", 0);
}

test "inline iterations share the comptime optional but snapshot each load" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    comptime var pos: ?comptime_int = null;
        \\    inline for ("ab") |b| {
        \\        pos = b;
        \\        const saved = pos;
        \\        pos.? = 9;
        \\        if (saved == pos or pos != 9) @compileError("bad store");
        \\    }
        \\    return pos.?;
        \\}
    , "start", 9);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    comptime var pos: ?comptime_int = 1 << 192;
        \\    inline for ("ab", 0..) |b, i| {
        \\        const saved = pos;
        \\        pos.? = (1 << 192) + @as(comptime_int, b);
        \\        if (saved == pos or pos != (1 << 192) + 97 + @as(comptime_int, i)) @compileError("bad spill");
        \\    }
        \\    return pos.? - (1 << 192);
        \\}
    , "start", 98);
}

test "optional type peers resolve in either order without reordering comparisons" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(comptime T: type, n: T, take: bool) u8 {
        \\    var x: ?T = null;
        \\    if (take) x = n;
        \\    if (@TypeOf(x, 2) != ?T or @TypeOf(2, x) != ?T) unreachable;
        \\    if (@TypeOf(null, n) != ?T) unreachable;
        \\    const y = if (take) 2 else x;
        \\    return y orelse 7;
        \\}
        \\export fn start() u8 {
        \\    var state: u8 = 0;
        \\    _ = left: {
        \\        state += 1;
        \\        break :left @as(u8, 0);
        \\    } != right: {
        \\        if (state != 1) unreachable;
        \\        state += 2;
        \\        break :right @as(?u8, 0);
        \\    };
        \\    return state + pick(u8, 9, true) * 10 + pick(u8, 9, false);
        \\}
    , "start", 30);
}

test "optional record parameters preserve presence even without payload bits" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Empty = struct {};
        \\fn echo(x: ?Empty) ?Empty {
        \\    if (x) |_| return Empty{};
        \\    return null;
        \\}
        \\export fn start() u8 {
        \\    if (echo(null) != null) unreachable;
        \\    if (echo(Empty{}) == null) unreachable;
        \\    return 42;
        \\}
    , "start", 42);
}

test "optional records snapshot mutable sources and keep nominal identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct {
        \\    n: u8,
        \\    fn read(x: ?@This()) u8 {
        \\        var y: ?@This() = null;
        \\        y = .{ .n = 7 };
        \\        if (x) |v| return v.n;
        \\        return y.?.n;
        \\    }
        \\};
        \\fn identity(x: ?Item) ?Item { return x; }
        \\export fn start() u8 {
        \\    var item = Item{ .n = 3 };
        \\    var x: ?Item = item;
        \\    const saved = x;
        \\    const payload = x.?;
        \\    item.n = 9;
        \\    x.?.n = 5;
        \\    if (payload.n != 3 or x.?.n != 5 or item.n != 9) unreachable;
        \\    x = null;
        \\    return Item.read(identity(saved)) * 10 + Item.read(identity(x));
        \\}
    , "start", 37);
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\export fn start() u8 {
        \\    var x: ?Item = null;
        \\    x.?.n = 1;
        \\    return 0;
        \\}
    , "start", error.ReachedUnreachable);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const A = struct { n: u8 };
        \\const B = struct { n: u8 };
        \\fn read(x: ?A) u8 { return x.?.n; }
        \\export fn start() u8 { return read(B{ .n = 4 }); }
    , "start"));
}

test "typed optional records retain the old value across a guarded replacement" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn pick(take: bool) u8 {
        \\    var x: ?Item = if (take) Item{ .n = 4 } else null;
        \\    const old = x;
        \\    if (!take) x = Item{ .n = 8 };
        \\    if ((old != null) != take) unreachable;
        \\    return x.?.n;
        \\}
        \\export fn start() u8 { return pick(true) * 10 + pick(false); }
    , "start", 48);
}

test "an undefined void payload is present in a generic optional result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Factory(comptime T: type) type {
        \\    return struct {
        \\        fn empty() ?T { return null; }
        \\        fn full() ?T { return @as(T, undefined); }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (Factory(void).empty() != null) unreachable;
        \\    return if (Factory(void).full() != null) 42 else 0;
        \\}
    , "start", 42);
}

test "optional record joins keep nested nulls and snapshot mutable payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(a: bool, b: bool) u8 {
        \\    const Item = struct { n: u8 };
        \\    var item = Item{ .n = 3 };
        \\    const x = if (a) item else if (b) Item{ .n = 7 } else null;
        \\    item.n = 9;
        \\    if (@TypeOf(x) != ?Item) unreachable;
        \\    return if (x) |v| v.n else 1;
        \\}
        \\export fn start() u8 { return pick(true, false) * 10 + pick(false, true) + pick(false, false); }
    , "start", 38);
}

test "optional field supplies the type for a conditional integer literal" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { index: ?usize, next: usize };
        \\fn make(n: usize) Item {
        \\    return .{ .index = if (n > 0) 0 else null, .next = n };
        \\}
        \\fn advance(item: *Item, limit: usize) void {
        \\    item.index = if (item.next < limit) item.next else null;
        \\}
        \\export fn start() u8 {
        \\    var a = make(5);
        \\    const b = make(0);
        \\    if (a.index != 0 or b.index != null) return 1;
        \\    advance(&a, 6);
        \\    const n = a.index orelse return 2;
        \\    advance(&a, 5);
        \\    if (a.index != null) return 3;
        \\    return @intCast(n);
        \\}
    , "start", 5);
}

test "wide optional assignments join null and payload without losing high bits" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(a: bool, n: u64) u8 {
        \\    var x: ?u64 = if (a) n else null;
        \\    const y = if (a) x else n;
        \\    if (!a) x = if (n == 0) null else n;
        \\    if (y != n) unreachable;
        \\    if (x) |v| return if (v == n) 1 else unreachable;
        \\    return 3;
        \\}
        \\export fn start() u8 { return pick(true, 0) + pick(false, 0) + pick(false, 0xffffffffffffffff); }
    , "start", 5);
}

test "conditional values exclude loop exits on either side and skip dead peers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < 6) : (i += 1) {
        \\        const x = if (i == 1) continue else i;
        \\        const y = if (x < 4) x else break;
        \\        const z = if (true) y else @compileError("dead peer");
        \\        n += if (z == 0) @as(u8, 7) else z;
        \\    }
        \\    return n;
        \\}
    , "start", 12);
}

test "orelse continue in a slice argument skips the call on null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(i: u8) ?[]const u8 {
        \\    if (i == 1) return null;
        \\    return "x";
        \\}
        \\fn score(bytes: []const u8) u8 { return @intCast(bytes.len); }
        \\export fn start() u8 {
        \\    var i: u8 = 0;
        \\    var n: u8 = 0;
        \\    while (i < 3) : (i += 1) {
        \\        const v = score(pick(i) orelse continue);
        \\        n += v;
        \\    }
        \\    return n;
        \\}
    , "start", 2);
}

test "nested pointer optionals preserve all three states across stores and calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn wrap(p: ?[*]u8) ??[*]u8 { return p; }
        \\fn copy(p: ??[*]u8) ??[*]const u8 { return p; }
        \\fn state(p: ??[*]const u8) u8 {
        \\    if (p == null) return 1;
        \\    if (p.? == null) return 2;
        \\    return p.?.?[1];
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 17, 42 };
        \\    var p: ??[*]u8 = null;
        \\    if (state(copy(p)) != 1) return 3;
        \\    p = wrap(null);
        \\    if (state(copy(p)) != 2) return 4;
        \\    p = wrap(&a);
        \\    const saved = copy(p);
        \\    p = null;
        \\    if (state(p) != 1) return 5;
        \\    return state(saved);
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn drop(p: ??*u8) ?*u8 { return p; }
        \\export fn start() u8 { return drop(null).?.*; }
    , "start"));
}

test "C null is absent in ?*T but a present payload in ?[*c]T" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn wrap(p: [*c]u8) ?[*c]u8 { return p; }
        \\fn pass(p: ?[*c]u8) ?[*c]const u8 { return p; }
        \\fn optional(p: [*c]u8) ?*u8 { return p; }
        \\fn raw(p: ?*u8) [*c]u8 { return p; }
        \\export fn start() u8 {
        \\    var outer: ?[*c]u8 = null;
        \\    if (pass(outer) != null) return 1;
        \\    outer = wrap(null);
        \\    if (pass(outer) == null or outer.? != null) return 2;
        \\    var p: ?*u8 = optional(null);
        \\    if (p != null or raw(p) != null) return 3;
        \\    var n: u8 = 42;
        \\    p = &n;
        \\    const c = raw(p);
        \\    if (p != c or c != p or optional(c).?.* != 42) return 4;
        \\    outer = c;
        \\    const copy = pass(outer);
        \\    outer = null;
        \\    if (outer != null) return 5;
        \\    return copy.?.*;
        \\}
    , "start", 42);
    gpa.free(try s.compile(
        \\fn wrap(p: [*c]u8) ?[*c]u8 { return p; }
        \\fn leak() ?[*c]u8 { var n: u8 = 1; return wrap(&n); }
        \\export fn start() u8 { return leak().?.*; }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin("fn bad(p: [*c]const u8) ?*u8 { return p; } export fn start() u8 { return bad(null).?.*; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin("fn bad(p: ?*u16) [*c]u8 { return p; } export fn start() u8 { return bad(null).*; }", "start"));
}

test "optional pointers snapshot the address and preserve the pointee across calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(p: *i32, keep: bool) ?*i32 { return if (keep) p else null; }
        \\fn forward(p: ?*i32) ?*const i32 { return p; }
        \\fn bump(p: ?*anyopaque) void { @as(*u8, @ptrCast(p.?)).* += 1; }
        \\export fn start() u8 {
        \\    var x: ?*anyopaque = null;
        \\    _ = &x;
        \\    const aligned: ?*anyopaque = @alignCast(x);
        \\    if (aligned != null) return 1;
        \\    var n: i32 = -9;
        \\    var a: ?*i32 = choose(&n, true);
        \\    const b = a;
        \\    a = choose(&n, false);
        \\    if (a == b or b != &n or forward(a) != null) return 2;
        \\    if (b) |ptr| { ptr.* = -42; }
        \\    if (forward(b).?.* != -42) return 3;
        \\    var byte: u8 = 41;
        \\    bump(&byte);
        \\    return byte;
        \\}
    , "start", 42);
    try tests.checkSource(&s, "export fn start() u8 { var p: ?*u8 = null; _ = &p; return p.?.*; }", "start", error.ReachedUnreachable);
}

test "optional casts preserve the address and distinguish typed null from literal null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(p: ?*const u32) bool {
        \\    const q: ?*allowzero const u32 = p;
        \\    const r = @constCast(p);
        \\    const f: ?*f32 = @ptrCast(r);
        \\    if (p == null) return q != null and @intFromPtr(q.?) == 0 and r == null and f == null;
        \\    return @intFromPtr(q.?) == @intFromPtr(p.?) and @intFromPtr(f.?) == @intFromPtr(p.?);
        \\}
        \\export fn start() u8 {
        \\    var p: ?*u32 = undefined;
        \\    var q: ?*allowzero u32 = undefined;
        \\    p = @as(*u32, @ptrFromInt(4));
        \\    q = p;
        \\    if (@intFromPtr(q.?) != 4 or !check(p) or !check(null)) return 1;
        \\    q = null;
        \\    if (q != null) return 2;
        \\    const a: ?*i32 = undefined;
        \\    const b: ?*f32 = @as(?*f32, @ptrCast(a));
        \\    _ = b;
        \\    return 42;
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const Pixel = struct { a: u8, b: u8 };
        \\        fn empty(p: ?[]const Pixel) bool {
        \\            const bytes: [*]allowzero const u8 = @ptrCast(p);
        \\            return @intFromPtr(bytes) == 0;
        \\        }
        \\    };
        \\    return @intFromBool(S.empty(null));
        \\}
    , "start", 1);
}

test "an iterator pointer capture borrows an optional field containing a slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct {
        \\    data: []const u8,
        \\    n: u8,
        \\    fn bump(self: *Item) u8 { self.n += 2; return self.n; }
        \\};
        \\const Box = struct { item: ?Item };
        \\fn Iter(comptime T: type) type {
        \\    return struct {
        \\        ptr: *T,
        \\        fn next(self: *@This()) ?*T { return self.ptr; }
        \\    };
        \\}
        \\fn check(box: *Box) u8 {
        \\    var it: Iter(Box) = .{ .ptr = box };
        \\    while (it.next()) |b| {
        \\        if (b.item) |*item| return item.bump();
        \\        return 1;
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    var empty: Box = .{ .item = null };
        \\    if (check(&empty) != 1) return 4;
        \\    var box: Box = .{ .item = .{ .data = "abc", .n = 38 } };
        \\    if (check(&box) != 40) return 3;
        \\    return check(&box);
        \\}
    , "start", 42);
}

test "an optional record pointer borrows the projected field at its original address" {
    var s = Session.init(gpa);
    defer s.deinit();
    const types =
        \\const R = extern struct { n: u32 };
        \\const U = extern union { r: R, word: u32 };
    ;
    const address = "fn addr(p: ?*R) usize { return @intFromPtr(p); }";
    const start =
        \\export fn start() u8 {
        \\    var u: U = undefined;
        \\    u.word = 42;
        \\    return @intFromBool(addr(&u.r) == @intFromPtr(&u));
        \\}
    ;
    try tests.checkSource(&s, types ++ address ++ start, "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin(types ++ address ++
        \\export fn start() usize { const u: U = .{ .word = 42 }; return addr(&u.r); }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(types ++
        \\const S = extern struct { n: u32 };
        \\fn addr(p: ?*S) usize { return @intFromPtr(p); }
    ++ start, "start"));
}

test "a record address joined with null keeps its pointee type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\fn present(p: ?*R) bool { return p != null; }
        \\fn check(on: bool) u8 {
        \\    var r = R{ .n = 2 };
        \\    const p = if (on) &r else null;
        \\    if (present(p) != on) return 0;
        \\    r.n = 41;
        \\    if (p) |ptr| return ptr.n;
        \\    return 2;
        \\}
        \\export fn start() u8 { return check(true) + check(false); }
    , "start", 43);

    const head =
        \\const R = struct { n: u32 };
        \\fn read(p: ?*R) u8 { return @intFromBool(p != null); }
    ;
    const start = "export fn start() u8 { var r: R = undefined; return check(true, &r); }";
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\fn check(on: bool, r: *const R) u8 { const p = if (on) r else null; return read(p); }
    ++ start, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\fn check(on: bool, r: *align(1) R) u8 { const p = if (on) r else null; return read(p); }
    ++ start, "start"));
    gpa.free(try s.compile(head ++
        \\fn leak(on: bool) ?*R { var r: R = undefined; const p = if (on) &r else null; return p; }
        \\export fn start() u8 { return read(leak(true)); }
    , "start"));
}

test "optional opaque argument borrows an explicitly erased record" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn start() u8 {
        \\    const R = extern struct { n: u32 };
        \\    var r = R{ .n = 42 };
        \\    const p: *const anyopaque = @ptrCast(&r);
        \\    if (read(p) != @intFromPtr(&r)) return 0;
        \\    return @intFromBool(read(@as(*const anyopaque, @ptrCast(&r))) == @intFromPtr(&r));
        \\}
    ;
    try tests.checkSource(&s, "fn read(p: ?*const anyopaque) usize { return @intFromPtr(p); }\n" ++ body, "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin("fn read(p: ?*anyopaque) usize { return @intFromPtr(p); }\n" ++ body, "start"));
}

test "optional pointer coercion rejects incompatible children and lost const" {
    var s = Session.init(gpa);
    defer s.deinit();
    const cast = "const q: ?*f32 = @ptrCast(p); return @intFromBool(q == null); }";
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { const p: ?*const u32 = null; " ++ cast, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { const p: ?*u8 = undefined; " ++ cast, "start"));
    gpa.free(try s.compile(
        \\fn leak() ?*f32 { var n: u32 = 0; const p: ?*u32 = &n; return @ptrCast(p); }
        \\export fn start() u8 { return @intFromBool(leak() == null); }
    , "start"));
    const head = "fn read(p: ?*u32) u8 { return @intFromBool(p == null); } export fn start() u8 { ";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "var p: ?*i32 = null; _ = &p; return read(p); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "var p: ?*const u32 = null; _ = &p; return read(p); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "var p: ?*allowzero u32 = null; _ = &p; return read(p); }", "start"));
    gpa.free(try s.compile(
        \\fn pass(p: ?*u8) ?*u8 { return p; }
        \\fn leak() ?*u8 { var n: u8 = 1; return pass(&n); }
        \\export fn start() u8 { return leak().?.*; }
    , "start"));
    gpa.free(try s.compile(
        \\const R = struct { n: u8 };
        \\fn pass(p: *anyopaque) ?*anyopaque { return p; }
        \\fn leak() ?*anyopaque { var r = R{ .n = 2 }; return pass(&r); }
        \\export fn start() u8 { return @intFromBool(leak() != null); }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const A = struct { next: ?*A };
        \\const B = struct { next: ?*B };
        \\export fn start() u8 {
        \\    var a: ?*A = null;
        \\    var b: ?*B = null;
        \\    _ = &a;
        \\    _ = &b;
        \\    return @intFromBool(a == b);
        \\}
    , "start"));
}

test "optional slice parameters distinguish zero addresses and preserve array qualifiers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(x: ?[]allowzero const u8, bias: usize) usize {
        \\    if (@sizeOf(@TypeOf(x)) != @sizeOf(?[]allowzero const u8)) unreachable;
        \\    if (x == null) return 9;
        \\    return x.?.len + bias;
        \\}
        \\fn forward(x: ?[]allowzero const u8) usize {
        \\    var bias: usize = 3;
        \\    while (x) |part| {
        \\        bias += 1 + part.len;
        \\        break;
        \\    }
        \\    return size(x, bias);
        \\}
        \\fn check() u8 {
        \\    var a = "abc";
        \\    _ = &a;
        \\    const b: ?[:0]const u8 = a;
        \\    return b.?[2];
        \\}
        \\export fn start() u8 {
        \\    const p: [*]allowzero const u8 = @ptrFromInt(0);
        \\    if (forward(p[0..0]) != 4 or forward(null) != 9 or size("ab", 3) != 5) unreachable;
        \\    if (comptime check() != 99) unreachable;
        \\    return check();
        \\}
    , "start", 99);
    const call = "export fn start() u8 { return read(\"abc\"); }";
    try testing.expectError(error.TypeMismatch, s.begin("fn read(x: ?[]allowzero u8) u8 { return x.?[0]; }" ++ call, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("fn read(x: ?[:0]const u8) u8 { return x.?[0]; } export fn start() u8 { const x: []const u8 = \"abc\"; return read(x); }", "start"));
}

test "comptime optional slice casts retain the descriptor in a nested evaluation" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn second(s: []const u8) u8 { return s[1]; }
        \\export fn start() u8 {
        \\    const result: ?[]const u8 = comptime blk: {
        \\        const slice: []const u8 = "abc";
        \\        break :blk @ptrCast(slice);
        \\    };
        \\    const b = comptime second(result.?);
        \\    if (b != 98 or result.?.len != 3) unreachable;
        \\    return result.?[0];
        \\}
    , "start", 97);
}

test "local method resolves the same receiver as a reflected fallible result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime T: type) error{Bad}!T {
        \\    var r: T = undefined;
        \\    r.items = null;
        \\    r.other = null;
        \\    r.x = 42;
        \\    return r;
        \\}
        \\export fn start() u8 {
        \\    const R = struct {
        \\        items: ?[]const struct { code: u16 } = null,
        \\        other: ?struct { ok: bool = true } = null,
        \\        x: u8,
        \\        fn read(self: *const @This()) u8 {
        \\            return if (self.items == null) self.x else 1;
        \\        }
        \\    };
        \\    const r = make(R) catch return 3;
        \\    return r.read();
        \\}
    , "start", 42);
}

test "try stores a reflected optional array field only when present" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { items: ?[3]u8 = null };
        \\fn get(comptime T: type, absent: bool) error{Bad}!T {
        \\    return switch (absent) { true => null, false => try bytes() };
        \\}
        \\fn bytes() error{Bad}![3]u8 {
        \\    return [3]u8{ 7, 9, 40 };
        \\}
        \\fn run(absent: bool) error{Bad}!u8 {
        \\    var r: R = undefined;
        \\    const A = @typeInfo(R).@"struct".field_types[0];
        \\    r.items = try get(A, absent);
        \\    return if (r.items) |a| a[2] else 2;
        \\}
        \\export fn start() u8 { return (run(false) catch 0) + (run(true) catch 0); }
    , "start", 42);
}

test "fallible factory slice return resolves the reflected record declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { items: ?[]const struct { code: u16 } = null };
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        fn take(self: *@This()) error{Bad}![]T { return self.items; }
        \\    };
        \\}
        \\fn get(comptime S: type) error{Bad}!S {
        \\    const Child = @typeInfo(S).pointer.child;
        \\    var list: List(Child) = .{ .items = &.{} };
        \\    return list.take();
        \\}
        \\export fn start() u8 {
        \\    const A = @typeInfo(R).@"struct".field_types[0];
        \\    const S = @typeInfo(A).optional.child;
        \\    const list = get(S) catch return 1;
        \\    return if (list.len == 0) 42 else 2;
        \\}
    , "start", 42);
}

test "fallible factory slice return resolves the caller's named record declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { code: u16 };
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        fn take(self: *@This()) error{Bad}![]T { return self.items; }
        \\    };
        \\}
        \\fn get() ![]R {
        \\    var list: List(R) = .{ .items = &.{} };
        \\    return list.take();
        \\}
        \\export fn start() u8 {
        \\    const list = get() catch return 1;
        \\    return if (list.len == 0) 42 else 2;
        \\}
    , "start", 42);
}

test "try assigns an optional slice of anonymous records and propagates errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { items: ?[]const struct { code: u16 } = null };
        \\fn get(comptime T: type, fail: bool) error{Bad}!T {
        \\    if (fail) return error.Bad;
        \\    return null;
        \\}
        \\fn run(fail: bool) error{Bad}!u8 {
        \\    var r: R = undefined;
        \\    const A = @typeInfo(R).@"struct".field_types[0];
        \\    r.items = try get(A, fail);
        \\    return if (r.items == null) 40 else 1;
        \\}
        \\export fn start() u8 { return (run(false) catch 0) + (run(true) catch 2); }
    , "start", 42);
}

test "a generic fallible optional slice resolves qualified alignment beside tuple arguments" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { const alignment = 1; };
        \\fn read(n: u8, comptime fmt: []const u8, args: anytype) error{Bad}!?[]align(Options.alignment) const u8 {
        \\    _ = fmt;
        \\    if (n == 0) return error.Bad;
        \\    if (n == 1) return null;
        \\    return args[0];
        \\}
        \\fn run(n: u8, x: []const u8) error{Bad}!u8 {
        \\    if (try read(n, "{s}", .{x})) |v| return v[1];
        \\    return 9;
        \\}
        \\export fn start() u8 {
        \\    if ((run(0, "az") catch 5) != 5) return 0;
        \\    if ((run(1, "az") catch 0) != 9) return 0;
        \\    return run(2, "az") catch 0;
        \\}
    , "start", 'z');
}

test "generic arguments retain the status and payload of fallible optional slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn inner(x: ?[]u8, fail: bool) !?[]u8 {
        \\    if (fail) return error.Bad;
        \\    return x;
        \\}
        \\fn outer(x: ?[]u8, fail: bool) !?[]const u8 { return inner(x, fail); }
        \\fn payload(args: anytype) u8 {
        \\    if (args[0] == null) return 3;
        \\    return args[0].?[0];
        \\}
        \\fn read(v: anytype) u8 {
        \\    if (v) |x| {
        \\        return payload(.{x});
        \\    } else |err| {
        \\        if (err != error.Bad) unreachable;
        \\        return 7;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var buf = [_]u8{41};
        \\    return read(outer(&buf, false)) + read(outer(null, false)) + read(outer(null, true));
        \\}
    , "start", 51);
}

test "writes through optional slice arguments update the caller's descriptor" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn baz() ![]const u8 { return "ok"; }
        \\fn bar(out: *?[]const u8) !void { out.* = try baz(); }
        \\fn empty(out: *?[]const u8) void { out.* = ""; }
        \\fn clear(out: *?[]const u8) void { out.* = null; }
        \\fn read(p: *const ?[]const u8) usize {
        \\    const view = p.* orelse return 99;
        \\    return view.len;
        \\}
        \\export fn start() u8 {
        \\    var x: ?[]const u8 = null;
        \\    const alias = &x;
        \\    if (read(alias) != 99) return 6;
        \\    bar(&x) catch return 1;
        \\    const saved = alias.* orelse return 2;
        \\    if (saved.len != 2 or saved[0] != 'o') return 3;
        \\    empty(alias);
        \\    if (x == null or read(&x) != 0) return 4;
        \\    clear(&x);
        \\    if (x != null) return 5;
        \\    return saved[1];
        \\}
    , "start", 'k');
}

test "writes through optional slice arguments preserve qualifiers across setter edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const main =
        \\export fn start() u8 {
        \\    var x: ?[]const u8 = null;
        \\    put(&x);
        \\    return 0;
        \\}
    ;
    inline for (.{ "*?[]u8", "*?[:0]const u8" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(main ++ "fn put(_: " ++ ty ++ ") void {}", "start"));
    }
    try testing.expectError(error.UnsupportedBody, s.begin(main ++ "fn put(p: *const ?[]const u8) void { p.* = null; }", "start"));
    const forward = main ++
        \\fn put(p: *?[]const u8) void {
        \\    var buf = [_]u8{ 1, 2 };
        \\    set(p, &buf);
        \\}
    ;
    try tests.checkSource(&s, forward ++ "fn set(p: *?[]const u8, _: []const u8) void { p.* = null; }", "start", 0);
    try tests.checkSource(&s, forward ++ "fn set(p: *?[]const u8, bytes: []const u8) void { p.* = bytes; }", "start", 0);
}

test "optional slice slots pass empty and null as distinct values" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(xs: ?[]const u8) usize {
        \\    if (@sizeOf(@TypeOf(xs)) != @sizeOf([]const u8)) unreachable;
        \\    if (xs) |s| return s.len;
        \\    return 99;
        \\}
        \\export fn start() usize {
        \\    var x: ?[]const u8 = null;
        \\    if (size(x) != 99) return 1;
        \\    x = &.{};
        \\    if (size(x) != 0) return 2;
        \\    x = "abc";
        \\    return size(x);
        \\}
    , "start", 3);
}

test "embedded optional integers copy Zig payloads without reading nulls or padding" {
    inline for (.{ u1, u8, u16, u29, u32, u64 }) |T| {
        const source = "const R = struct { cached: ?" ++ @typeName(T) ++ " };" ++
            \\const Box = struct { inner: R };
            \\fn read(r: R) u64 {
            \\    const box = Box{ .inner = r };
            \\    return box.inner.cached orelse 1;
            \\}
            \\export fn start() u64 { return read(.{ .cached = 0 }); }
        ;
        var s = Session.init(gpa);
        defer s.deinit();
        try s.begin(source, "start");
        const unit = s.state.building.units.get("root.zig:read").?;
        var scratch: [128]u64 = undefined;
        for ([_]?T{ null, 0, std.math.maxInt(T) }) |value| {
            var cells: [64]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const ptr = try mem.alloc(@sizeOf(?T), @alignOf(?T));
            try mem.store(ptr + @sizeOf(T), 1, @intFromBool(value != null));
            // Set spare bits in the payload but leave trailing padding undefined.
            if (value) |n| try mem.store(ptr, @sizeOf(T), n | ~@as(u64, std.math.maxInt(T)));
            try testing.expectEqual(value orelse 1, try unit.state.ready.executeMemory(&.{ptr}, &.{}, &scratch, 32, &mem, &.{}));
        }
    }
}

test "generic optional arguments distinguish absence, zero and full-width payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn echo(comptime T: type, comptime x: T) T { return x; }
        \\fn absent(comptime T: type) bool { return echo(?T, null) == null; }
        \\export fn start() u8 {
        \\    if (!absent(i1) or !absent(u64) or !absent(f32)) unreachable;
        \\    if (echo(?u8, null) == echo(?u8, 0)) unreachable;
        \\    if (echo(?u64, 0x8000000000000000).? != 0x8000000000000000) unreachable;
        \\    return 42;
        \\}
    , "start", 42);
}

test "wide numeric optional casts keep the payload for unwrapping" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn present(comptime T: type, x: T) bool { return @as(?T, x) != null; }
        \\noinline fn same(x: f80, y: f80) bool { return x == @as(?f80, y); }
        \\export fn start() u8 {
        \\    if (!present(i65, 0) or !present(u129, 1 << 128) or !present(f80, -0.0)) unreachable;
        \\    if (@as(?u65, null) != null or @as(?u65, 1 << 64).? != 1 << 64) unreachable;
        \\    if (@as(?u65, null) == @as(?u65, 0)) unreachable;
        \\    if (@as(?u65, 0) == @as(?u65, 1 << 64)) unreachable;
        \\    if (!same(-0.0, 0.0) or same(1.0, 2.0)) unreachable;
        \\    return 42;
        \\}
    , "start", 42);
}

test "optional float fields distinguish null and zero across factory method returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Data(comptime T: type) type {
        \\    return struct {
        \\        width: ?f32 = null,
        \\        data: T,
        \\        fn init(width: ?f32, data: T) @This() {
        \\            return .{ .width = width, .data = data };
        \\        }
        \\    };
        \\}
        \\fn read(d: Data(u32)) u32 {
        \\    return d.data + @as(u32, @intFromFloat(d.width orelse 7));
        \\}
        \\export fn start() u32 {
        \\    return read(Data(u32).init(null, 2)) + read(Data(u32).init(0, 4)) + read(Data(u32).init(25, 4));
        \\}
    , "start", 42);
}

test "optional floats preserve every payload bit and distinguish zero from null" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{
        .{ "f16", "u16", "0x8000", "0xfe45", "0x7c00", "0xfc00", "0xfa57" },
        .{ "f32", "u32", "0x80000000", "0xffc12345", "0x7f800000", "0xff800000", "0xfe123457" },
        .{ "f64", "u64", "0x8000000000000000", "0xfff8123456789abc", "0x7ff0000000000000", "0xfff0000000000000", "0xfe123456789abcdf" },
    }) |case| {
        const float, const uint, const negative_zero, const nan, const inf, const negative_inf, const finite = case;
        const head =
            \\fn get(comptime T: type, x: T, present: bool) ?T {
            \\    if (!present) return null;
            \\    return x;
            \\}
        ++ "fn relay(bits: " ++ uint ++ ", present: bool) ?" ++ float ++ " {" ++
            "return get(" ++ float ++ ", @as(" ++ float ++ ", @bitCast(bits)), present); }" ++
            "fn same(bits: " ++ uint ++ ") bool {" ++
            \\    const x = relay(bits, true) orelse return false;
        ++ "return @as(" ++ uint ++ ", @bitCast(x)) == bits; }" ++
            \\export fn start() u8 {
        ;
        inline for (.{
            "if (relay(0, false) != null) return 1;" ++
                "if (!same(0) or !same(" ++ negative_zero ++ ") or !same(" ++ nan ++ ")) return 2;" ++
                "if (relay(0, true) != relay(" ++ negative_zero ++ ", true)) return 3;",
            "if (!same(" ++ inf ++ ") or !same(" ++ negative_inf ++ ") or !same(" ++ finite ++ ")) return 4;" ++
                "if (relay(" ++ nan ++ ", true) == relay(" ++ nan ++ ", true)) return 5;",
        }) |body| {
            const source = head ++ body ++ "return 42; }";
            const image = try s.compile(source, "start");
            defer gpa.free(image);
            try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "start", 42, image);
            if (tests.native) try tests.execute(image, .{ .exited = 42 });
        }
    }
}

test "optional factory results resolve field helpers and methods in the defining file" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Item = @import("types.zig").Item;
        \\fn get(comptime T: type, x: u16) ?Item(T) {
        \\    if (x == 0) return null;
        \\    return .{ .value = x, .marked = true };
        \\}
        \\fn read(x: u16) u16 {
        \\    const item = get(f32, x) orelse return 7;
        \\    if (!item.marked) return 1;
        \\    return item.read();
        \\}
        \\export fn start() u16 { return read(513) + read(0); }
    ;
    const types =
        \\pub fn Item(comptime T: type) type {
        \\    return struct {
        \\        value: Storage(T),
        \\        marked: bool,
        \\        pub fn read(self: @This()) u16 { return @intCast(self.value); }
        \\    };
        \\}
        \\fn Storage(comptime T: type) type { return switch (T) { f32, f64 =>
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "types.zig", .bytes = types ++ " u64, else => unreachable }; }" },
    };
    try tests.checkFiles(&s, &files, "start", 520);
    files[1].bytes = types ++ " u32, else => unreachable }; }";
    try tests.checkFiles(&s, &files, "start", 520);
}

test "optional byte pointers return the address or null through typed callbacks" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "", "const " }) |qual| {
        const slice = "[]" ++ qual ++ "u8";
        const result = "?[*]" ++ qual ++ "u8";
        const source = "fn alloc(buf: " ++ slice ++ ", offset: usize) " ++ result ++
            \\ {
            \\    if (offset > buf.len) return null;
            \\    return buf.ptr + offset;
            \\}
        ++ "fn remap(cb: *const fn (" ++ slice ++ ", usize) " ++ result ++ ", buf: " ++ slice ++ ", n: usize) " ++ result ++
            \\ { return cb(buf, n); }
            \\export fn start() u8 {
            \\    var buf = [_]u8{ 3, 19, 37 };
            \\    buf[2] = 42;
            \\    if (remap(alloc, &buf, 4) != null) return 1;
            \\    if (remap(alloc, &.{}, 0) == null) return 5;
            \\    const end = remap(alloc, buf[3..], 0) orelse return 2;
            \\    const p = remap(alloc, &buf, 1) orelse return 3;
            \\    if (p + 2 != end) return 4;
            \\    return p[1];
            \\}
        ;
        try tests.checkSource(&s, source, "start", 42);
    }
}

test "slicing an orelse call evaluates the optional many pointer once" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(xs: []u8, n: usize) ?[*]u8 {
        \\    xs[0] += 1;
        \\    if (n > xs.len) return null;
        \\    return xs.ptr;
        \\}
        \\fn fill(xs: []u8, n: usize) error{Short}!void {
        \\    const buf = (get(xs, n) orelse return error.Short)[0..n];
        \\    buf[buf.len - 1] = 40;
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 0, 1, 2 };
        \\    fill(&a, 2) catch return 1;
        \\    fill(&a, 4) catch return a[0] + a[1];
        \\    return 3;
        \\}
    , "start", 42);
}

test "optional many pointer peers preserve the selected slice address" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(b: []u8, present: bool, first: bool) u8 {
        \\    const maybe = if (present) b.ptr else null;
        \\    const p = if (first) maybe else if (present) b.ptr else null;
        \\    const bytes = p orelse return 7;
        \\    bytes[0] += 1;
        \\    return bytes[0];
        \\}
        \\export fn start() u8 {
        \\    var b = [_]u8{16};
        \\    return read(&b, true, false) + read(&b, true, true) + read(&b, false, false);
        \\}
    , "start", 42);
    gpa.free(try s.compile(
        \\fn leak(present: bool) ?[*]u8 {
        \\    var buf = [_]u8{42};
        \\    const b: []u8 = &buf;
        \\    const p = if (present) b.ptr else null;
        \\    return p;
        \\}
        \\export fn start() u8 { const p = leak(true) orelse return 1; return p[0]; }
    , "start"));
}

test "optional byte pointers preserve writability and null on direct returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    const main =
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 2, 3 };
        \\    const p = get(&buf) orelse return 7;
        \\    p[1] = 42;
        \\    return buf[1];
        \\}
    ;
    try tests.checkSource(&s, main ++ "fn get(xs: []u8) ?[*]u8 { return if (xs.len == 0) null else xs.ptr; }", "start", 42);
    try tests.checkSource(&s, main ++ "fn get(_: []u8) ?[*]u8 { return null; }", "start", 7);
    try tests.checkSource(&s, "fn get() ?[*]const u8 { return null; } export fn start() u8 { return get().?[0]; }", "start", error.ReachedUnreachable);
    try testing.expectError(error.UnsupportedBody, s.begin(main ++ "fn get(xs: []u8) ?[*]const u8 { return xs.ptr; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(main ++ "fn get(xs: []const u8) ?[*]u8 { return xs.ptr; }", "start"));
}

test "optional pointer captures fall through only on success and retain writability" {
    var s = Session.init(gpa);
    defer s.deinit();
    const main =
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 2, 3 };
        \\    if (get(&buf)) |p| {
        \\        if (p[0] != 2) return 1;
        \\        p[1] = 42;
        \\    } else return 7;
        \\    return buf[1];
        \\}
    ;
    try tests.checkSource(&s, main ++ "fn get(xs: []u8) ?[*]u8 { return xs.ptr; }", "start", 42);
    try tests.checkSource(&s, main ++ "fn get(_: []u8) ?[*]u8 { return null; }", "start", 7);
    try testing.expectError(error.UnsupportedBody, s.begin(main ++ "fn get(xs: []u8) ?[*]const u8 { return xs.ptr; }", "start"));
}

test "optional byte pointers can refer to local slices but cannot discard callback const" {
    var s = Session.init(gpa);
    defer s.deinit();
    const id = "fn id(xs: []u8) ?[*]u8 { return xs.ptr; }";
    try tests.checkSource(&s, id ++
        \\fn read(cb: *const fn ([]u8) ?[*]const u8) u8 {
        \\    var buf = [_]u8{ 3, 17 };
        \\    return cb(&buf).?[1];
        \\}
        \\export fn start() u8 { return read(id); }
    , "start", 17);
    const main = "export fn start() u8 { return leak(id).?[0]; }";
    const leak = "fn leak(cb: *const fn ([]u8) ?[*]u8) ?[*]u8 { var a = [_]u8{ 1, 2 }; ";
    const capture = "if (cb(xs)) |p| return p + 1; return null;";
    try tests.checkSource(&s, id ++
        \\export fn start() u8 { var a = [_]u8{ 1, 2 }; return forward(id, &a).?[0]; }
        \\fn forward(cb: *const fn ([]u8) ?[*]u8, xs: []u8) ?[*]u8 {
    ++ capture ++ " }", "start", 2);
    inline for (.{ "return cb(&a);", "const p = cb(&a) orelse return null; return p + 1;", "const xs: []u8 = &a; " ++ capture }) |body| {
        gpa.free(try s.compile(main ++ id ++ leak ++ body ++ " }", "start"));
    }
    try testing.expectError(error.TypeMismatch, s.begin(main ++ "fn id(xs: []u8) ?[*]const u8 { return xs.ptr; }" ++ leak ++ "return cb(&a); }", "start"));
    gpa.free(try s.compile(id ++
        \\fn get() ?[*]const u8 { var a = [_]u8{ 1, 2 }; return id(&a); }
        \\export fn start() u8 { return get().?[0]; }
    , "start"));
}

test "selected optional record slice accepts a null initializer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { n: u32 };
        \\const State = struct {
        \\    items: if (enabled) ?[]Entry else ?noreturn,
        \\    n: usize,
        \\    const enabled = true;
        \\    const init: State = .{ .items = null, .n = 42 };
        \\};
        \\export fn start() usize {
        \\    const state: State = .init;
        \\    if (state.items != null) return 1;
        \\    return state.n;
        \\}
    , "start", 42);
}

test "optional record slices snapshot both words across writes and layout edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const fields = "pre: ?[]const u8 = null, build: ?[]const u8 = null,";
    const main =
        \\fn parse(input: []const u8) Version {
        \\    var v = Version{};
        \\    if (v.pre != null) return v;
        \\    v.pre = input[1..];
        \\    v.build = input[input.len..];
        \\    return v;
        \\}
        \\export fn start() usize {
        \\    var v = parse("-rc");
        \\    const copy = v;
        \\    v.pre = null;
        \\    if (v.pre != null) return 1;
        \\    const empty = copy.build orelse return 2;
        \\    const pre = copy.pre orelse return 3;
        \\    return pre[0] + pre.len + empty.len;
        \\}
    ;
    try tests.checkSource(&s, "const Version = struct {" ++ fields ++ "};" ++ main, "start", 116);
    try tests.checkSource(&s, "const Version = struct { major: usize = 1," ++ fields ++ "};" ++ main, "start", 116);
    try testing.expectEqual(0, s.committed.?.reused);
}

test "empty array addresses stay present in returned optional fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    const main =
        \\fn empty() View { return .{ .path = &.{} }; }
        \\export fn start() usize {
        \\    const v = empty();
        \\    const path = v.path orelse return 9;
        \\    return path.len;
        \\}
    ;
    try tests.checkSource(&s, "const View = struct { path: ?[]const u8 };" ++ main, "start", 0);
    try testing.expectError(error.TypeMismatch, s.begin("const View = struct { path: []const u8 };" ++ main, "start"));
}

test "optional slice fields retain local borrows through setters and copies" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const View = struct {
        \\    path: ?[]u8 = null,
        \\    fn set(v: *@This(), x: []u8) void { v.path = x[1..]; }
        \\};
        \\fn get(v: View) ?[]u8 { return v.path; }
    ;
    try tests.checkSource(&s, prefix ++
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 5, 8, 9 };
        \\    var v = View{};
        \\    v.set(&buf);
        \\    var copy = v;
        \\    v.path = null;
        \\    const saved = View{ .path = copy.path };
        \\    copy.path = null;
        \\    const path = get(saved) orelse return 7;
        \\    path[0] = 42;
        \\    return buf[1];
        \\}
    , "start", 42);
    inline for (.{ "v.set(&buf);", "v.path = &buf;", "if (buf[0] != 0) { v.path = &buf; buf[0] = 2; }" }) |write| {
        gpa.free(try s.compile(prefix ++
            \\fn leak() ?[]u8 {
            \\    var buf = [_]u8{ 5, 8, 9 };
            \\    var v = View{};
        ++ write ++
            \\    const copy = v;
            \\    return get(copy);
            \\}
            \\export fn start() u8 { return leak().?[0]; }
        , "start"));
    }
}

test "a later argument can change the slice borrowed through an earlier pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const View = struct {
        \\    path: ?[]u8 = null,
        \\    fn set(v: *@This(), x: []u8) u8 { v.path = x[1..]; return 1; }
        \\    fn get(v: *const @This(), _: u8) ?[]u8 { return v.path; }
        \\};
        \\export fn start() u8 { var buf = [_]u8{ 5, 8, 9 }; return read(&buf).?[0]; }
    ;
    const safe = prefix ++ "fn read(x: []u8) ?[]u8 { var v = View{}; const p = &v; return p.get(v.set(x)); }";
    try tests.checkSource(&s, safe, "start", 8);
    inline for (.{ "const p = &v; return p.get(v.set(&a));", "return View.get(&v, v.set(&a));" }) |body| {
        const source = prefix ++ "fn read(_: []u8) ?[]u8 { var a = [_]u8{ 2, 3 }; var v = View{}; " ++ body ++ " }";
        const image = try s.compile(source, "start");
        defer gpa.free(image);
        try tests.compareFresh(gpa, source, "start", image);
    }
    try tests.checkSource(&s, safe, "start", 8);
    try testing.expectEqual(3, s.committed.?.reused);
    try tests.checkSource(&s, safe, "start", 8);
    try testing.expectEqual(4, s.committed.?.reused);
}

test "recovered contexts follow the owner rather than the cast binding" {
    const prefix =
        \\const View = struct {
        \\    path: ?[]u8 = null,
        \\    fn set(v: *@This(), x: []u8) u8 { v.path = x[1..]; return 1; }
        \\    fn get(v: *const @This(), _: u8) ?[]u8 { return v.path; }
        \\};
        \\export fn start() u8 { var buf = [_]u8{ 5, 8, 9 }; return read(&buf).?[0]; }
        \\fn read(x: []u8) ?[]u8 {
        \\    var v = View{};
        \\    const ctx: *anyopaque = &v;
        \\    const p: *const View = @ptrCast(@alignCast(ctx));
        \\    const q: *View = @ptrCast(@alignCast(ctx));
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "_ = q; return p.get(v.set(", "return p.get(q.set(" }) |call| {
        try tests.checkSource(&s, prefix ++ call ++ "x)); }", "start", 8);
        gpa.free(try s.compile(prefix ++ "var a = [_]u8{ 2, 3 }; _ = x; " ++ call ++ "&a)); }", "start"));
    }
}

test "a nested pointer receiver observes a later setter through another alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Box = struct {
        \\    state: State,
        \\    const State = struct {
        \\        path: ?[]const u8 = null,
        \\        fn create() State { return .{}; }
        \\        fn set(s: *State, x: []const u8) u8 { s.path = x; return 1; }
        \\        fn get(s: *const State, _: u8) ?[]const u8 { return s.path; }
        \\        fn snapshot(s: State, _: u8) ?[]const u8 { return s.path; }
        \\    };
        \\};
        \\export fn start() u8 { return read().?[0]; }
        \\fn read() ?[]const u8 {
        \\    var b = Box{ .state = .create() };
        \\    if (b.state.set("K") == 0) return null;
        \\    var a = [_]u8{5}; a[0] = 4;
        \\    const p = &b;
    ;
    const safe = prefix ++ "return p.state.snapshot(b.state.set(&a)); }";
    try tests.checkSource(&s, safe, "start", 'K');
    gpa.free(try s.compile(prefix ++ "return p.state.get(b.state.set(&a)); }", "start"));
    try tests.checkSource(&s, safe, "start", 'K');
}

test "optional nested records keep both slices and discard only the payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn View(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Pair = struct { head: []const T, tail: []const T };
        \\        bytes: []const T,
        \\        pos: usize,
        \\        fn init(bytes: []const T) Self { return .{ .bytes = bytes, .pos = 0 }; }
        \\        fn take(self: *Self) ?Pair {
        \\            if (self.pos == self.bytes.len) return null;
        \\            self.pos += 1;
        \\            return .{ .head = self.bytes[0..self.pos], .tail = self.bytes[self.pos..] };
        \\        }
        \\    };
        \\}
        \\fn read(bytes: []const u8) u8 {
        \\    var v: View(u8) = .init(bytes);
        \\    _ = v.take() orelse return 3;
        \\    var pair = v.take() orelse return 7;
        \\    pair = v.take() orelse return 11;
        \\    return pair.tail[0] - pair.head[2];
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "export fn start() u8 { return read(\"\") + read(\"a\") + read(\"ab\") + read(\"abcz\"); }", "start", 44);
    gpa.free(try s.compile(prefix ++
        \\fn leak() ?[]const u8 {
        \\    const bytes = [_]u8{ 2, 8 };
        \\    var v: View(u8) = .init(&bytes);
        \\    const pair = v.take() orelse return null;
        \\    return pair.tail;
        \\}
        \\export fn start() u8 { return leak().?[0]; }
    , "start"));
}

test "optional byte slices preserve both words and distinguish empty from absent" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn part(path: []const u8) ?[]const u8 {
        \\    if (path.len == 0) return null;
        \\    return path[1..];
        \\}
        \\fn forward(path: []const u8) ?[]const u8 { return part(path); }
        \\fn probe(path: []const u8, expected: []const u8) usize {
        \\    if (forward(path)) |p| {
        \\        if (p.ptr != expected.ptr) return 17;
        \\        return p.len;
        \\    }
        \\    return 99;
        \\}
        \\export fn start() usize { return probe("abc", "abc"[1..]); }
    , "start");
    var frames: [3]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:probe", &mem);
    for ([_]u64{ 0, 1, 3, 0x100000000, 0x100000007 }) |len| {
        mem.reset();
        const actual = try graph.execute(&.{ 0x1ffffffff, len, 0x200000000, 0 }, &frames, &scratch, .{ .blocks = 32 }, &mem);
        try testing.expectEqual(if (len == 0) 99 else len - 1, actual);
    }
}

test "optional slice edits reuse callers only while their borrow stays valid" {
    var s = Session.init(gpa);
    defer s.deinit();
    const main =
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 3, 4 };
        \\    const opt: ?[]u8 = tail(&buf);
        \\    if (opt == null) return 7;
        \\    const bytes = opt.?;
        \\    bytes[0] = 42;
        \\    return buf[1];
        \\}
    ;
    const tail = "fn tail(xs: []u8) ?[]u8 { return if (xs.len == 0) null else xs[1..]; }";
    try tests.checkSource(&s, main ++ tail, "start", 42);
    try tests.checkSource(&s, main ++ "fn tail(_: []u8) ?[]u8 { return null; }", "start", 7);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.TypeMismatch, s.begin(main ++ "fn tail(xs: []u8) ?[]const u8 { return xs; }", "start"));
    try tests.checkSource(&s, main ++ tail, "start", 42);
}

test "optional slices accept local addresses and preserve sentinel requirements" {
    var s = Session.init(gpa);
    defer s.deinit();
    const main = "export fn start() u8 { const x = get().?; return x[x.len]; }";
    try tests.checkSource(&s, "fn get() ?[:0]const u8 { return \"ab\"; }" ++ main, "start", 0);
    try tests.checkSource(&s, "fn get() ?[]const u8 { return \"ab\"; }" ++ main, "start", error.OutOfBounds);
    try tests.checkSource(&s, "fn get() ?[]const u8 { return null; }" ++ main, "start", error.ReachedUnreachable);
    const id = "fn id(xs: []const u8) ?[]const u8 { return xs; }";
    try testing.expectError(error.TypeMismatch, s.begin(id ++ "fn get() ?[:0]const u8 { return id(\"ab\"); }" ++ main, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(id ++ "fn get() ?[]u8 { return id(\"ab\"); }" ++ main, "start"));
    gpa.free(try s.compile(id ++ "fn get() ?[]const u8 { const a = [_]u8{1,2}; return id(&a); }" ++ main, "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin("export fn get() ?[]const u8 { return null; }" ++ main, "start"));
}

test "optional slice results specialize the element and distinguish empty from absent" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn tail(comptime T: type, x: []const T) ?[]const T {
        \\    return if (x.len > 0) x[1..] else null;
        \\}
        \\export fn start() u16 {
        \\    if (tail(u8, "") != null) return 1;
        \\    if (tail(u8, "x").?.len != 0) return 2;
        \\    return tail(u16, &.{ 9, 513 }).?[0];
        \\}
    , "start", 513);
}

test "generic optional slices distinguish a zero sentinel from null and plain slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    const get = "fn get(comptime which: []const u8, present: bool) ?";
    const body =
        \\    if (!present) return null;
        \\    return if (which.len == 1) "abc" else "";
        \\}
        \\export fn start() u8 {
        \\    const x = get("a", true) orelse return 1;
        \\    const y = get("", true) orelse return 2;
        \\    if (get("a", false) != null) return 3;
        \\    return x[1] + x[x.len] + y[y.len];
        \\}
    ;
    try tests.checkSource(&s, get ++ "[:0]const u8 {" ++ body, "start", 'b');
    try tests.checkSource(&s, get ++ "[]const u8 {" ++ body, "start", error.OutOfBounds);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn get(comptime _: bool, xs: []const u8) ?[:0]const u8 { return xs; }
        \\export fn start() u8 { return get(true, "abc").?[0]; }
    , "start"));
}

test "expanded returns and breaks stop polling an optional slice" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try s.begin(
        \\var polls: u8 = 0;
        \\fn next(xs: []const u8) ?[]const u8 {
        \\    const i = polls;
        \\    polls += 1;
        \\    if (i == xs.len) return null;
        \\    return xs[i..];
        \\}
        \\fn scan(xs: []const u8, enabled: bool) !u8 {
        \\    if (enabled) {
        \\        while (next(xs)) |part| {
        \\            if (part[0] == 'x') return error.Invalid;
        \\            if (part[0] == 'y') return error.Other;
        \\            if (part[0] == '0') return 0;
        \\            if (part.len == 2) break;
        \\        }
        \\    }
        \\    return 7;
        \\}
        \\fn check(xs: []const u8, enabled: bool) u8 {
        \\    polls = 0;
        \\    const v = scan(xs, enabled) catch |e| {
        \\        if (e == error.Invalid) return 20 + polls;
        \\        return 40 + polls;
        \\    };
        \\    return v * 10 + polls;
        \\}
        \\export fn start() u8 {
        \\    if (check("axbc", true) != 22) return 1;
        \\    if (check("yabc", true) != 41) return 2;
        \\    if (check("a0bc", true) != 2) return 3;
        \\    if (check("abcd", true) != 73) return 4;
        \\    if (check("a", true) != 72) return 5;
        \\    if (check("", true) != 71) return 6;
        \\    if (check("x", false) != 70) return 7;
        \\    return 0;
        \\}
    , "start");
    var frames: [3]ir.Frame = undefined;
    var scratch: [256]u64 = undefined;
    var cells: [256]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "start", &mem);
    try testing.expectEqual(0, try graph.execute(&.{}, &frames, &scratch, .{ .blocks = 512 }, &mem));
}

test "anytype preserves a fallible aggregate's optional payload after try" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "union(enum) { num: u8, miss }", "struct { num: u8 }" }) |item| {
        try tests.checkSource(&s, "const Item = " ++ item ++ ";\n" ++
            \\fn maybe(x: u8) error{Bad}!?Item {
            \\    if (x == 0) return null;
            \\    if (x == 1) return error.Bad;
            \\    return .{ .num = x };
            \\}
            \\const Tag = enum { a, b };
            \\fn dispatch(comptime method: []const u8, x: u8) error{Bad}!?Item {
            \\    return switch (@field(Tag, method)) { .a => try maybe(x), .b => return null };
            \\}
            \\fn consume(x: anytype) u8 { const y = x orelse return 2; return y.num; }
            \\fn run(n: u8) error{Bad}!u8 { const x = try dispatch("a", n); return consume(x); }
            \\export fn start() u8 {
            \\    return (run(0) catch return 1) + (run(38) catch return 1) + (run(1) catch 2);
            \\}
        , "start", 42);
    }
}

test "an optional tagged union call peers with null through anytype" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { number: u8, stop };
        \\fn get(present: bool) ?Item {
        \\    if (present) return .{ .number = 40 };
        \\    return null;
        \\}
        \\inline fn read(expected: anytype, actual: anytype) u8 {
        \\    const T = @TypeOf(expected, actual);
        \\    return value(T, expected, actual);
        \\}
        \\fn value(T: type, expected: T, item: T) u8 {
        \\    if (expected != null) return 0;
        \\    if (item) |v| return v.number;
        \\    return 2;
        \\}
        \\export fn start() u8 { return read(null, get(false)) + read(null, get(true)); }
    , "start", 42);
}

test "a loop replaces a nullable tagged union with a nested slice literal" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = union(enum) { stdin, paths: []const []const u8 };
        \\fn parse(args: []const []const u8) Mode {
        \\    var mode: ?Mode = null;
        \\    var i: usize = 0;
        \\    while (i < args.len) : (i += 1) {
        \\        mode = .{ .paths = args[i..] };
        \\    }
        \\    const result = mode orelse unreachable;
        \\    return result;
        \\}
        \\export fn start() u8 { return parse(&.{ "x", "*" }).paths[0][0]; }
    , "start", 42);
}

test "breaking an optional tagged union loop skips the next poll" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { number: u8, stop };
        \\var calls: u8 = 0;
        \\fn next() ?Item {
        \\    calls += 1;
        \\    if (calls == 1) return .{ .number = 40 };
        \\    if (calls == 2) return .stop;
        \\    return null;
        \\}
        \\export fn start() u8 {
        \\    var sum: u8 = 0;
        \\    while (next()) |item| {
        \\        switch (item) {
        \\            .number => |n| sum += n,
        \\            .stop => break,
        \\        }
        \\    }
        \\    return sum + calls;
        \\}
    , "start", 42);
}

test "a saved fallible optional record keeps failure separate from absence" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { x: u8 };
        \\fn get(x: u8) !?R {
        \\    if (x == 0) return error.Bad;
        \\    if (x == 1) return null;
        \\    return .{ .x = x };
        \\}
        \\fn read(x: u8) !u8 {
        \\    const r = get(x);
        \\    const value = r catch |e| return e;
        \\    if (value) |v| return v.x;
        \\    return 2;
        \\}
        \\export fn start() u8 {
        \\    return (read(38) catch 0) + (read(1) catch 0) + (read(0) catch 3);
        \\}
    , "start", 43);
}

test "breaking an optional while preserves the original parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(x: ?u8) u8 {
        \\    while (x) |v| {
        \\        if (v != 42) return 8;
        \\        break;
        \\    }
        \\    return x orelse 9;
        \\}
        \\export fn start() u8 { return read(42); }
    , "start", 42);
}

test "nested optional while steps on continue and stops polling on break" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try s.begin(
        \\var calls: u8 = 0;
        \\fn next(limit: u8) ?u8 {
        \\    const i = calls;
        \\    calls += 1;
        \\    if (i == limit) return null;
        \\    return i;
        \\}
        \\export fn probe(limit: u8, stop: u8) u16 {
        \\    var sum: u16 = 0;
        \\    var row: u8 = 0;
        \\    while (row < 3) : (row += 1) {
        \\        calls = 0;
        \\        while (next(limit)) |v| : (sum += 10) {
        \\            if (v == stop) break;
        \\            if (v == row) continue;
        \\            sum += v;
        \\        }
        \\        sum += calls;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 { return @truncate(probe(4, 2)); }
    , "start");
    var frames: [2]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [32]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    for (0..7) |limit| for (0..8) |stop| {
        const steps = @min(limit, stop);
        var expected = 3 * (steps * 10 + steps + 1);
        for (0..steps) |i| expected += i * @as(usize, if (i < 3) 2 else 3);
        try testing.expectEqual(expected, try graph.execute(&.{ limit, stop }, &frames, &scratch, .{ .blocks = 512 }, &mem));
    };
}

test "optional while joins wide break values with the exhaustion result" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try s.begin(
        \\var calls: usize = 0;
        \\fn next(limit: usize, base: usize) ?usize {
        \\    const i = calls;
        \\    calls += 1;
        \\    if (i == limit) return null;
        \\    return base + i;
        \\}
        \\export fn probe(limit: usize, stop: usize, base: usize) usize {
        \\    calls = 0;
        \\    const found = while (next(limit, base)) |v| {
        \\        if (v < stop) continue;
        \\        break v;
        \\    } else @as(usize, 99);
        \\    return found +% calls * 100;
        \\}
        \\export fn start() u8 { return @truncate(probe(4, 2, 0)); }
    , "start");
    var frames: [2]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [32]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    for ([_]u64{ 0, 1 << 63, std.math.maxInt(u64) - 4 }) |base| {
        for (0..5) |limit| for (0..5) |offset| {
            // Reuse the wide return slot's storage after each invocation.
            var invocation = mem;
            const found = if (offset < limit) base + offset else 99;
            const expected = found +% (100 * (@min(limit, offset) + 1));
            try testing.expectEqual(expected, try graph.execute(&.{ limit, base + offset, base }, &frames, &scratch, .{ .blocks = 128 }, &invocation));
        };
    }
}

test "inline optional assignment survives a noreturn fallback" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn stop() noreturn { unreachable; }
        \\inline fn choose(x: u8) u8 {
        \\    var n: ?u8 = null;
        \\    if (x == 0) { n = 10; } else if (x == 1) { n = 32; } else { stop(); }
        \\    return n orelse 1;
        \\}
        \\fn run(x: u8) u8 { return choose(x); }
        \\export fn start() u8 { return run(0) + run(1); }
    , "start", 42);
}

test "optional while copies the payload before the body clears its source" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var tmp: ?u8 = 42;
        \\    var sum: u8 = 0;
        \\    while (tmp) |v| {
        \\        tmp = null;
        \\        sum += v;
        \\    }
        \\    return sum;
        \\}
    , "start", 42);
}

test "conditional stores carry both the winning value and its index across iterations" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn nearest(xs: []const i16, target: i16) ?usize {
        \\    if (xs.len == 0) return null;
        \\    var best = xs[0];
        \\    var index: usize = 0;
        \\    for (xs[1..], 0..) |x, i| {
        \\        if (@abs(x - target) < @abs(best - target)) {
        \\            best = x;
        \\            index = i + 1;
        \\        }
        \\    }
        \\    return index;
        \\}
        \\export fn start() u8 {
        \\    var xs = [_]i16{ 9, -5, -3, 2 };
        \\    const n = nearest(&xs, -4) orelse unreachable;
        \\    if (n != 1) return 1;
        \\    if (nearest(&xs, 1) != 3) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "wide optional arguments cross the register boundary and survive edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const body =
        \\fn forward(a: u8, b: u8, c: u8, d: u8, e: u8, x: ?usize, tail: u8) ?usize {
        \\    if (a + b + c + d + e != tail) unreachable;
        \\    return x;
        \\}
        \\fn take(x: ?usize, fallback: usize) usize { return x orelse fallback; }
        \\export fn start() usize { return take(forward(1, 2, 3, 4, 5, input(), 15), 93); }
    ;
    inline for ([_]?usize{ null, 0, 1, 1 << 63, std.math.maxInt(usize), null }, 0..) |x, i| {
        const value = if (x) |n| std.fmt.comptimePrint("{d}", .{n}) else "null";
        try tests.checkSource(&s, body ++ "fn input() ?usize { return " ++ value ++ "; }", "start", x orelse 93);
        try testing.expectEqual(if (i == 0) 0 else 3, s.committed.?.reused);
    }
}

test "wide optional comparisons distinguish absence from every payload limb" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const body =
        \\inline fn read(comptime T: type, comptime x: T) T {{
        \\    if (@inComptime()) return x;
        \\    return struct {{ var cell: T = x; }}.cell;
        \\}}
        \\export fn start() u8 {{
        \\    const a = read(?u128, {?d});
        \\    const b = read(?u128, {?d});
        \\    var bits: u8 = 0;
        \\    if (a == null) bits += 1;
        \\    if (null != b) bits += 2;
        \\    if (a == b) bits += 4;
        \\    if (b != a) bits += 8;
        \\    if (a == @as(u128, 0)) bits += 16;
        \\    if (b) |n| {{ if (n == @as(u128, 1 << 127)) bits += 32; }}
        \\    return bits;
        \\}}
    ;
    const states = [_]?u128{ null, 0, 1, 1 << 127, (1 << 127) + 1 };
    for (states) |a| {
        for (states) |b| {
            var buf: [1024]u8 = undefined;
            const source = try std.mem.printSentinel(&buf, body, .{ a, b }, 0);
            var expected: u8 = if (a == b) 4 else 8;
            if (a == null) expected += 1;
            if (b != null) expected += 2;
            if (a == 0) expected += 16;
            if (b == 1 << 127) expected += 32;
            try tests.checkSource(&s, source, "start", expected);
        }
    }
}

test "wide optional parameters coerce bare values and null at comptime and runtime" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn unwrap(x: ?i64, fallback: i64) i64 { return x orelse fallback; }
        \\fn take(x: ?i64) i64 { return unwrap(x, 42); }
        \\export fn start() u8 {
        \\    const absent = comptime take(null);
        \\    const zero = comptime take(0);
        \\    if (absent != 42 or zero != 0) return 1;
        \\    if (take(null) != absent or take(0) != zero) return 2;
        \\    if (take(-9223372036854775808) != -9223372036854775808) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "wide optional accumulator survives loop exits and checks payload writes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(xs: []const u8) ?usize {
        \\    var acc: ?usize = null;
        \\    for (xs) |c| {
        \\        switch (c) {
        \\            '0'...'9' => {
        \\                if (acc == null) acc = 0;
        \\                acc.? *= 10;
        \\                acc.? += c - '0';
        \\            },
        \\            '_' => {},
        \\            else => break,
        \\        }
        \\    }
        \\    return acc;
        \\}
        \\export fn start() u8 {
        \\    const absent = comptime read(":1");
        \\    if (absent != null) return 1;
        \\    if (read("0_7/4") != 7) return 2;
        \\    const high = comptime read("18446744073709551615");
        \\    if (high != 0xffffffffffffffff) return 3;
        \\    return 42;
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\export fn start() i64 {
        \\    var n = @as(?i64, -2);
        \\    n = null;
        \\    n.? += 3;
        \\    return 1;
        \\}
    , "start", error.ReachedUnreachable);
}

test "wide optional equality distinguishes absence, zero and high payload bits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const prefix =
        \\fn get(x: usize) ?usize { if (x == 1) return null; return x; }
        \\export fn start() u8 {
    ;
    try tests.checkSource(&s, prefix ++
        \\    if (get(1) == 0) return 1;
        \\    if (0 != get(0)) return 2;
        \\    if (get(1) != get(1)) return 3;
        \\    if (get(0) == get(1)) return 4;
        \\    if (get(0) == get(0x8000000000000000)) return 5;
        \\    if ((get(1) orelse 42) != 42) return 6;
        \\    return 42;
        \\}
    , "start", 42);
    try tests.checkSource(&s, prefix ++ "const n = get(1) orelse unreachable; if (n == 0) return 1; return 2; }", "start", error.ReachedUnreachable);
}

test "optional comptime integers preserve absence, sign and precision across calls" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(comptime T: type, comptime x: T) ?T { return if (x == 1) null else x; }
        \\fn forward(comptime x: comptime_int) ?comptime_int { return pick(comptime_int, x); }
        \\fn signed(x: i8) ?comptime_int { const n = x + 1; if (n == 1) return null; return n; }
        \\fn empty(comptime T: type) T { return null; }
        \\export fn start() u8 {
        \\    const zero: ?comptime_int = comptime forward(0);
        \\    if (zero == null) return 1;
        \\    if (forward(1) != null) return 2;
        \\    if (signed(-18).? != -17) return 3;
        \\    const big = comptime forward(0x100000000 * 0x100000000 + 9);
        \\    if (big.? - 0xffffffffffffffff != 10) return 4;
        \\    if (forward(-17) != -17) return 5;
        \\    if (signed(0) == zero) return 6;
        \\    if (@TypeOf(big) != ?comptime_int or @TypeOf(big.?) != comptime_int) return 7;
        \\    if (empty(@TypeOf(big)) != null) return 8;
        \\    const unwrapped = comptime forward(-5).?;
        \\    if (unwrapped != -5) return 9;
        \\    return (if (zero) |n| n else 99) + (forward(1) orelse 42);
        \\}
    , "start", 42);
}

test "replay observes imported optional comptime results without emitting a callee" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn get() ?comptime_int { return @import("lib.zig").value(u8); }
        \\const fallback = get() orelse 23;
        \\export fn start() u8 {
        \\    const explicit = comptime get();
        \\    if (fallback != (get() orelse 23)) return 1;
        \\    return (explicit orelse 19) + fallback;
        \\}
    };
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (.{ .{ "null", 42 }, .{ "0", 0 }, .{ "37", 74 }, .{ "null", 42 } }) |edit| {
        const lib: Session.Source = .{ .path = "lib.zig", .bytes = "pub fn value(comptime _: type) ?comptime_int { return " ++ edit[0] ++ "; }" };
        const files = [_]Session.Source{ root, lib };
        const image = try s.compileFiles(&files, "start");
        defer s.gpa.free(image);
        var fresh = Session.init(s.gpa);
        defer fresh.deinit();
        try fresh.beginFiles(&files, "start");
        try tests.checkScalarRevision(&fresh, image, edit[1], null);
    }
}

test "folded block exits observe edits to a nested fallible call" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn pick(comptime T: type) ?comptime_int {
        \\    const bits = @import("lib.zig").size(@bitSizeOf(T)) catch 0;
        \\    const width: u16 = chosen: {
        \\        if (bits > 0) {
        \\            if (bits == 8) break :chosen 80;
        \\            break :chosen 96;
        \\        }
        \\        return null;
        \\    };
        \\    return @divExact(width, bits);
        \\}
        \\export fn start() u8 { return pick(u8) orelse 42; }
    };
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (.{ .{ "n", 10 }, .{ "n * 2", 6 }, .{ "if (n == 8) error.Bad else n", 42 }, .{ "n", 10 } }) |edit| {
        const lib: Session.Source = .{ .path = "lib.zig", .bytes = "pub fn size(n: u16) error{Bad}!u16 { return " ++ edit[0] ++ "; }" };
        const files = [_]Session.Source{ root, lib };
        const image = try s.compileFiles(&files, "start");
        defer s.gpa.free(image);
        var fresh = Session.init(s.gpa);
        defer fresh.deinit();
        try fresh.beginFiles(&files, "start");
        try tests.checkScalarRevision(&fresh, image, edit[1], null);
    }
    try testing.expectError(error.UnexpectedRemainder, s.begin("export fn start() u8 { return @divExact(9, 2); }", "start"));
}

test "optional comptime results reject null unwrap, narrowing and runtime inputs" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const get = "fn get(x: u16) ?comptime_int { return if (x == 0) null else x; }";
    try testing.expectError(error.ComptimeError, s.begin(get ++ "export fn start() u8 { return comptime get(0).?; }", "start"));
    try testing.expectEqualStrings("unable to unwrap null", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.TypeMismatch, s.begin(get ++ "export fn start() u8 { return if (get(1) == @as(u8, 1)) 1 else 0; }", "start"));
    try testing.expectError(error.OutOfRange, s.begin(get ++ "export fn start() u8 { return get(256).?; }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(get ++ "extern fn read() u16; export fn start() u8 { return get(read()) orelse 0; }", "start"));
}

test "optional call guards evaluate once and run cleanup on both exits" {
    const source =
        \\var calls: u8 = 0;
        \\var exits: u8 = 0;
        \\fn input() ?i32 {
        \\    calls += 1;
        \\    if (calls == 1) return -7;
        \\    if (calls == 3) return 0;
        \\    return null;
        \\}
        \\fn close() void { exits += 1; }
        \\fn bound() u8 {
        \\    defer close();
        \\    const fd = input() orelse return 2;
        \\    return @intCast(fd + 10);
        \\}
        \\fn cast() u8 {
        \\    defer close();
        \\    return @intCast(input() orelse return 2);
        \\}
        \\export fn start() u8 {
        \\    if (bound() != 3 or bound() != 2) return 90;
        \\    if (cast() != 0 or cast() != 2) return 91;
        \\    if (calls != 4 or exits != 4) return 92;
        \\    return 42;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "a loop's optional guard can return from the inline callee without returning from its caller" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try s.begin(
        \\var calls: u8 = 0;
        \\var exits: u8 = 0;
        \\fn close() void { exits += 1; }
        \\fn next(i: u8, last: u8) ?u8 {
        \\    calls += 1;
        \\    if (i == last) return null;
        \\    return i + 1;
        \\}
        \\inline fn count(last: u8) u8 {
        \\    var sum: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < 4) : (i += 1) {
        \\        defer _ = close();
        \\        const value = next(i, last) orelse return sum;
        \\        const alias = value;
        \\        sum += alias;
        \\    }
        \\    return sum;
        \\}
        \\export fn probe(last: u8) u16 {
        \\    calls = 0;
        \\    exits = 0;
        \\    const n = count(last);
        \\    return @as(u16, n) * 100 + calls * 10 + exits;
        \\}
        \\export fn start() u8 { return @truncate(probe(0)); }
    , "start");
    var frames: [2]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [32]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    for ([_]u64{ 11, 122, 333, 644, 1044, 1044 }, 0..) |expected, last| {
        try testing.expectEqual(expected, try graph.execute(&.{last}, &frames, &scratch, .{ .blocks = 64 }, &mem));
    }
}

test "a guarded assignment calls once per taken arm and cleans up on early return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var calls: u8 = 0;
        \\var exits: u8 = 0;
        \\fn next(x: u8) ?u8 {
        \\    calls += 1;
        \\    if (x == 'x') return null;
        \\    return 7;
        \\}
        \\fn finish() void { exits += 1; }
        \\inline fn fold(bytes: []const u8) u8 {
        \\    defer finish();
        \\    var sum: u8 = 0;
        \\    for (bytes) |x| {
        \\        if (x == '_') { sum += 1; } else { sum += next(x) orelse return sum; }
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 {
        \\    const n = fold("a_bxc");
        \\    return n + calls * 10 + exits;
        \\}
    , "start", 46);
}

test "optional call guards keep wide payloads and evaluate fallback only on null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var misses: u8 = 0;
        \\fn missing() u8 { misses += 1; return 2; }
        \\fn input(ok: bool) ?u64 {
        \\    if (ok) return 0x10000002a;
        \\    return null;
        \\}
        \\fn bound(ok: bool) u8 {
        \\    const n = input(ok) orelse return missing();
        \\    return @intCast(n >> 32);
        \\}
        \\fn cast(ok: bool) u64 { return @intCast(input(ok) orelse return missing()); }
        \\export fn start() u8 {
        \\    if (bound(true) != 1 or cast(true) != 0x10000002a) return 90;
        \\    if (misses != 0) return 91;
        \\    if (bound(false) != 2 or cast(false) != 2) return 92;
        \\    return misses;
        \\}
    , "start", 2);
}

test "optional call guards check the cast of a present signed byte" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body = "export fn start() u8 { return @intCast(input() orelse return 2); }";
    try tests.checkSource(&s, "fn input() ?i8 { return null; }" ++ body, "start", 2);
    try tests.checkSource(&s, "fn input() ?i8 { return -1; }" ++ body, "start", error.OutOfRange);
}

test "mutable optional booleans and bytes preserve false and zero through a conditional" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn row(keep: bool, flag: bool, byte: u8) u8 {
        \\    var b: ?bool = flag;
        \\    var n = @as(?u8, byte);
        \\    b = if (keep) b else null;
        \\    n = if (keep) n else null;
        \\    const reversed = if (keep) null else flag;
        \\    const selected = if (keep) false else reversed;
        \\    if (selected != (if (keep) false else flag)) unreachable;
        \\    const other = if (!keep) null else n;
        \\    if (other != n) unreachable;
        \\    var mask: u8 = 0;
        \\    if (b == false) mask += 1;
        \\    if (true == b) mask += 2;
        \\    if (b != @as(?bool, flag)) mask += 4;
        \\    if (n == 0) mask += 8;
        \\    if (byte != n) mask += 16;
        \\    return mask;
        \\}
        \\export fn start() u8 { return row(true, false, 0); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const input = (try s.next(arena.allocator())).?.input;
    const run = try input.prepareReplay();
    const scratch = try arena.allocator().alloc(u64, input.values.len);
    for (0..2) |keep| for (0..2) |flag| for (0..256) |byte| {
        const expected: u64 = if (keep == 0) 20 else 1 + flag + 8 * @as(u64, @intFromBool(byte == 0));
        try testing.expectEqual(expected, try run.execute(&.{ keep, flag, byte }, &.{}, scratch, 64));
    };
}

test "optional bindings, conditional arms and equality distinguish bool from u8" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn choose(flag: bool, b: ?bool, n: ?u8) bool { ";
    const suffix = " } export fn start() u8 { return if (choose(true, false, 0)) 1 else 0; }";
    inline for (.{
        "var x: ?bool = n; x = b; return x == flag;",
        "var x = n; x = b; return x == 0 and flag;",
        "const x = if (flag) b else n; return x == null;",
        "const x = if (flag) n else b; return x == null;",
        "return flag and b == n;",
        "return flag or n != b;",
    }) |body| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ body ++ suffix, "start"));
    }
}

// Zig 0.17.1 test/behavior/null.zig: optional type, maybe return and null with default unwrap.
test "optional booleans keep false distinct from null through returns, captures and unwraps" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn foo(x: ?i32) ?bool {
        \\    const value = x orelse return null;
        \\    return value > 1234;
        \\}
        \\fn classify(x: ?bool) u8 {
        \\    if (x) |y| return if (y) 7 else 3;
        \\    return 9;
        \\}
        \\fn fallback(x: ?bool) bool { return x orelse true; }
        \\fn check() bool {
        \\    const x: ?bool = true;
        \\    const n: i32 = null orelse 1;
        \\    if (foo(null) != null or !foo(1235).? or foo(1234).?) return false;
        \\    if (fallback(false) or !fallback(null)) return false;
        \\    return n == 1 and classify(x) == 7 and classify(false) == 3 and classify(null) == 9;
        \\}
        \\export fn start() u8 {
        \\    const ok = comptime check();
        \\    if (!ok) @compileError("wrong optional");
        \\    return if (check()) 1 else 0;
        \\}
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var checked: usize = 0;
    while (try s.next(a)) |job| {
        const name = s.state.building.units.keys()[job.ticket.index];
        const scratch = try a.alloc(u64, job.input.values.len);
        // The private word keeps the status in the low byte.
        if (std.mem.eql(u8, name, "root.zig:foo")) {
            try testing.expectEqual(1, try job.input.execute(&.{1}, &.{}, scratch, 8));
            try testing.expectEqual(0, try job.input.execute(&.{1234 << 8}, &.{}, scratch, 8));
            try testing.expectEqual(256, try job.input.execute(&.{1235 << 8}, &.{}, scratch, 8));
        } else if (std.mem.eql(u8, name, "root.zig:classify")) {
            try testing.expectEqual(9, try job.input.execute(&.{1}, &.{}, scratch, 8));
            try testing.expectEqual(3, try job.input.execute(&.{0}, &.{}, scratch, 8));
            try testing.expectEqual(7, try job.input.execute(&.{256}, &.{}, scratch, 8));
        } else continue;
        checked += 1;
    }
    try testing.expectEqual(2, checked);
}

test "a guarded return can itself trap before the enclosing join" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn pick(outer: bool, inner: bool, x: ?u8) u8 {
        \\    if (outer) {
        \\        if (inner) return x.?;
        \\    }
        \\    return 17;
        \\}
        \\export fn start() u8 { return pick(true, true, 42); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    _ = try s.next(a); // start
    const pick = (try s.next(a)).?.input;
    const run = try pick.prepareReplay();
    const scratch = try a.alloc(u64, pick.values.len);
    for (0..2) |outer| for (0..2) |inner| {
        const taken = outer == 1 and inner == 1;
        const absent = run.execute(&.{ outer, inner, 1 }, &.{}, scratch, 16);
        if (taken) try testing.expectError(error.ReachedUnreachable, absent) else try testing.expectEqual(17, try absent);
        for (0..256) |x| {
            try testing.expectEqual(if (taken) x else 17, try run.execute(&.{ outer, inner, x << 8 }, &.{}, scratch, 16));
        }
    };
}

test "short circuit guards a checked boolean unwrap" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn check(skip: bool, x: ?bool) bool { return skip or x.?; }
        \\export fn start() u8 { return if (check(true, null)) 1 else 0; }
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    _ = try s.next(a); // start
    const check = (try s.next(a)).?.input;
    const scratch = try a.alloc(u64, check.values.len);
    try testing.expectEqual(1, try check.execute(&.{ 1, 1 }, &.{}, scratch, 6));
    try testing.expectError(error.ReachedUnreachable, check.execute(&.{ 0, 1 }, &.{}, scratch, 6));
    try testing.expectEqual(0, try check.execute(&.{ 0, 0 }, &.{}, scratch, 6));
    try testing.expectEqual(1, try check.execute(&.{ 0, 256 }, &.{}, scratch, 6));
}

test "mutable optional comparisons agree with Zig across null and signed boundaries" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn row(a: i32, b: i32, keep: bool, set: bool) u8 {
        \\    var x: ?i32 = a;
        \\    x = if (keep) x else null;
        \\    var y = @as(?i32, null);
        \\    if (set) y = b;
        \\    var mask: u8 = 0;
        \\    if (x == y) mask += 1;
        \\    if (y != x) mask += 2;
        \\    if (x == b) mask += 4;
        \\    if (b != x) mask += 8;
        \\    if (a == y) mask += 16;
        \\    if (y != a) mask += 32;
        \\    if (x == -2147483648) mask += 64;
        \\    if (0 != y) mask += 128;
        \\    return mask;
        \\}
        \\export fn start() u8 { return row(0, 0, true, false); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const input = (try s.next(arena.allocator())).?.input;
    const run = try input.prepareReplay();
    const scratch = try arena.allocator().alloc(u64, input.values.len);
    const numbers = [_]i32{ std.math.minInt(i32), -1, 0, 1, std.math.maxInt(i32) };
    for (numbers) |a| for (numbers) |b| for (0..4) |flags| {
        const x: ?i32 = if (flags & 1 != 0) a else null;
        const y: ?i32 = if (flags & 2 != 0) b else null;
        var expected: u8 = if (x == y) 1 else 2;
        expected += if (x == b) @as(u8, 4) else 8;
        expected += if (a == y) @as(u8, 16) else 32;
        if (x == std.math.minInt(i32)) expected += 64;
        if (y != 0) expected += 128;
        const args = [_]u64{ @as(u32, @bitCast(a)), @as(u32, @bitCast(b)), flags & 1, flags >> 1 };
        try testing.expectEqual(expected, try run.execute(&args, &.{}, scratch, 64));
    };
}

test "optional comparison calls run once in source order across body and type edits" {
    const body =
        \\var calls: u8 = 0;
        \\fn tick(n: u8) void { calls += 1; if (calls != n) unreachable; }
        \\fn opt(n: u8) ?i8 { tick(n); return -128; }
        \\export fn start() u8 {
        \\    var x: ?i8 = undefined;
        \\    x = opt(1);
        \\    if (x != -128) unreachable;
        \\    const a = opt(2) == other(3);
        \\    const b = other(4) != opt(5);
        \\    if (a == b or calls != 5) unreachable;
        \\    return if (a) 7 else 13;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ body ++ "fn other(n: u8) i8 { tick(n); return -128; }", 7, 0 },
        .{ body ++ "fn other(n: u8) i8 { tick(n); return 127; }", 13, 3 },
        .{ body ++ "fn other(n: u8) ?i8 { tick(n); return null; }", 13, 2 },
    }) |edit| {
        const image = try s.compile(edit[0], "start");
        defer gpa.free(image);
        try testing.expectEqual(edit[2], s.committed.?.reused);
        try tests.compareFresh(gpa, edit[0], "start", image);
        if (tests.native) try tests.execute(image, .{ .exited = edit[1] });
    }
    try testing.expectError(error.TypeMismatch, s.begin(body ++ "fn other(n: u8) ?u8 { tick(n); return null; }", "start"));
}

test "optional comparisons reject incompatible peers and ordering" {
    const prefix = "export fn start() u8 { var x: ?i32 = null; x = 0; return if (";
    const suffix = ") 1 else 0; }";
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "false != x", "x == @as(?u32, 0)", "@as(?i16, 0) != x", "x < x" }) |expr| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ expr ++ suffix, "start"));
    }
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "x == 2147483648" ++ suffix, "start"));
}

test "catch over orelse skips the fallible slice lookup when present" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn lookup(n: u8) error{Missing}![]const u8 {
        \\    if (n == 0) unreachable;
        \\    if (n == 1) return "ab";
        \\    return error.Missing;
        \\}
        \\fn fallback(n: u8) []const u8 { if (n != 2) unreachable; return "xyz"; }
        \\fn choose(name: ?[]const u8, n: u8) u8 {
        \\    const text = name orelse lookup(n) catch fallback(n);
        \\    if (text[n] != "tbz"[n]) unreachable;
        \\    return @intCast(text.len);
        \\}
        \\export fn start() u8 { return 100 * choose("t", 0) + 10 * choose(null, 1) + choose(null, 2); }
    ;
    try tests.checkSource(&s, source, "start", 123);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn lookup() error{Missing}![]const u8 { return error.Missing; }
        \\fn choose(name: ?[]const u16) u8 {
        \\    const text = name orelse lookup() catch "?";
        \\    return @intCast(text.len);
        \\}
        \\export fn start() u8 { return choose(null); }
    , "start"));
}

test "nested orelse and catch stay lazy across payload and error edits" {
    const callers =
        \\export fn main() u8 { return @intCast(choose(0) + choose(1) + choose(2)); }
        \\fn choose(x: u8) u16 {
        \\    const n = pick(x) orelse (read(x) catch fallback(x));
        \\    return n + 1;
        \\}
        \\fn fallback(x: u8) u8 { if (x != 2) unreachable; return 37; }
    ;
    const pick = "fn pick(x: u8) ?u8 { return if (x == 0) 0 else null; }";
    const wide = "fn pick(x: u8) ?u16 { return if (x == 0) 11 else null; }";
    const read = "fn read(x: u8) !u8 { if (x == 0) unreachable; if (x == 2) return error.Bad; return 9; }";
    var s = Session.init(gpa);
    defer s.deinit();
    const edits = [_]struct { [:0]const u8, u8, usize }{
        .{ callers ++ pick ++ read, 49, 0 },
        .{ callers ++ wide ++ read, 60, 3 },
        .{ callers ++ wide ++ "fn read(x: u8) !u8 { if (x == 0) unreachable; return 9; }", 32, 4 },
        .{ callers ++ wide ++ "fn read(x: u8) !u16 { if (x == 0) unreachable; return 17; }", 48, 3 },
    };
    for (edits) |edit| {
        try tests.checkSource(&s, edit[0], "main", edit[1]);
        try testing.expectEqual(edit[2], s.committed.?.reused);
    }
    try testing.expectError(error.TypeMismatch, s.begin(callers ++ wide ++ "fn read(x: u8) u8 { return x; }", "main"));
}

// Zig 0.17.1 test/behavior/optional.zig: passing an optional integer as a parameter.
test "optional integer parameters preserve the payload at runtime and comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn entry() bool {
        \\    const x: i32 = 1234;
        \\    return foo(x);
        \\}
        \\fn foo(x: ?i32) bool { return x.? == 1234; }
        \\export fn start() u8 {
        \\    const ok = comptime entry();
        \\    if (!ok) @compileError("missing payload");
        \\    return if (entry()) 1 else 0;
        \\}
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    while (try s.next(a)) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:foo")) continue;
        const scratch = try a.alloc(u64, job.input.values.len);
        try testing.expectEqual(1, try job.input.execute(&.{1234 << 8}, &.{}, scratch, 6));
        try testing.expectEqual(0, try job.input.execute(&.{0}, &.{}, scratch, 6));
        try testing.expectError(error.ReachedUnreachable, job.input.execute(&.{1}, &.{}, scratch, 3));
        return;
    }
    return error.MissingFunction;
}

test "orelse only continues with the payload when the fallback call never returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "", "inline " }) |modifier| {
        const source = modifier ++
            \\fn stop() noreturn { unreachable; }
            \\fn read(value: ?usize) usize {
            \\    const n = value orelse stop();
            \\    return n + 1;
            \\}
            \\export fn start() usize { return read(
        ;
        try tests.checkSource(&s, source ++ "41); }", "start", 42);
        try tests.checkSource(&s, source ++ "null); }", "start", error.ReachedUnreachable);
    }
}

test "orelse evaluates its input once and calls the fallback only for null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn run(ok: bool, x: u8) u8 { return pick(ok, x) orelse fallback(); }
        \\export fn start() u8 { return run(true, 0); }
        \\fn pick(ok: bool, x: u8) ?u8 { return if (ok) x else null; }
        \\fn fallback() u8 { return 93; }
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const caller = (try s.next(a)).?.input;
    _ = try s.next(a); // start
    const pick = (try s.next(a)).?.input;
    const scratch = try a.alloc(u64, @max(caller.values.len, pick.values.len));
    const run = try caller.prepareReplay();
    const make = try pick.prepareReplay();
    for (0..256) |x| {
        const present = try make.execute(&.{ 1, x }, &.{}, scratch, 4);
        try testing.expectEqual(x, try run.execute(&.{ 1, x }, &.{.{ .arguments = &.{ 1, x }, .result = present }}, scratch, 4));
        const absent = try make.execute(&.{ 0, x }, &.{}, scratch, 4);
        try testing.expectEqual(93, try run.execute(&.{ 0, x }, &.{
            .{ .arguments = &.{ 0, x }, .result = absent },
            .{ .arguments = &.{}, .result = 93 },
        }, scratch, 4));
    }
}

test "comptime optional arguments distinguish null from zero and reject a reached null unwrap" {
    const helpers =
        \\fn unwrap(x: ?u8) u8 { return x.?; }
        \\fn get(x: ?u8) u8 { return x orelse @compileError("absent"); }
        \\fn check(x: ?u8) bool { return x == null; }
        \\fn defaultValue() !u8 { return 42; }
        \\fn nested(x: ?u8) u8 { return x orelse (defaultValue() catch unreachable); }
        \\fn signed() i32 {
        \\    const n: ?i32 = -2147483648;
        \\    return n orelse unreachable;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    gpa.free(try s.compile(helpers ++
        \\export fn start() u8 {
        \\    const a = comptime check(null);
        \\    const b = comptime check(0);
        \\    const n = comptime signed();
        \\    const c = comptime nested(null);
        \\    if (!a or b or n != -2147483648 or c != 42) @compileError("bad tag");
        \\    return comptime get(255);
        \\}
    , "start"));
    try testing.expectError(error.ComptimeError, s.begin(helpers ++ "export fn start() u8 { return comptime get(null); }", "start"));
    try testing.expectEqualStrings("absent", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.ComptimeError, s.begin(helpers ++ "export fn start() u8 { return comptime unwrap(null); }", "start"));
    try testing.expectEqualStrings("unable to unwrap null", s.diagnostic.?.reason.lowering);
}

test "optional captures evaluate the input once and run only the selected arm" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(
        \\var calls: u8 = 0;
        \\fn pick(ok: bool) ?u8 { calls += 1; return if (ok) 7 else null; }
        \\fn miss() u8 { calls += 10; return 31; }
        \\fn hit(v: u8) u8 { calls += 20; return v + v; }
        \\fn choose(ok: bool) u8 {
        \\    if (pick(ok)) |v| { return hit(v); } else { const v = miss(); return v; }
        \\}
        \\fn select(ok: bool) u8 { return if (pick(ok)) |v| hit(v) else miss(); }
        \\export fn start() u8 {
        \\    if (choose(true) != 14 or calls != 21) unreachable;
        \\    if (choose(false) != 31 or calls != 32) unreachable;
        \\    if (select(false) != 31 or calls != 43) unreachable;
        \\    if (select(true) != 14) unreachable;
        \\    return calls;
        \\}
    , "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 64 });
}

test "comptime optional captures prune the other arm and respect outer bindings" {
    var s = Session.init(gpa);
    defer s.deinit();
    gpa.free(try s.compile(
        \\fn keep(x: ?u8) u8 { if (x) |v| return v else @compileError("absent"); }
        \\fn miss(x: ?u8) u8 { if (x) |v| { _ = v; @compileError("present"); } else return 19; }
        \\export fn start() u8 {
        \\    const a = comptime keep(0);
        \\    const b = comptime miss(null);
        \\    if (a != 0 or b != 19) @compileError("wrong arm");
        \\    return b;
        \\}
    , "start"));
    try testing.expectError(error.Lowering, s.begin(
        \\fn bad(v: ?u8) u8 { if (v) |v| return v else return 9; }
        \\export fn start() u8 { return bad(null); }
    , "start"));
    try testing.expectEqualStrings("capture 'v' shadows function parameter from outer scope", s.diagnostic.?.reason.lowering);
}

test "optional wide integer peers supply the type of a generic parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime T: type, n: T) u8 { return if (n == null) 42 else 0; }
        \\const R = struct { n: ?i130 };
        \\fn run(p: *const R) u8 {
        \\    const r = p.*;
        \\    return read(@TypeOf(r.n, r.n), r.n);
        \\}
        \\export fn start() u8 {
        \\    var r: R = undefined;
        \\    const bytes: *[@sizeOf(R)]u8 = @ptrCast(&r);
        \\    @memset(bytes, 0);
        \\    return run(&r);
        \\}
    , "start", 42);
}

test "a named tuple of imported records is cached through an optional field and returned" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const types = @import("types.zig");
        \\const Mode = enum { a, b };
        \\const Result = struct { types.Range, types.Range, Mode };
        \\const Builder = struct { n: u8, cached: ?Result = null };
        \\noinline fn prepare(b: *Builder) Result {
        \\    if (b.cached) |r| return r;
        \\    const x: types.Range = .{ .start = b.n, .end = 3 };
        \\    const y: types.Range = .{ .start = 5, .end = b.n * 2 };
        \\    var mode: Mode = .a;
        \\    if (b.n == 4) mode = .b;
        \\    b.cached = .{ x, y, mode };
        \\    return b.cached.?;
        \\}
        \\noinline fn swap(b: *Builder) void {
        \\    b.cached = .{ b.cached.?[1], b.cached.?[0], .a };
        \\}
        \\export fn start() u8 {
        \\    var b: Builder = .{ .n = 4 };
        \\    const x, const y, const mode = prepare(&b);
        \\    if (x.start != 4 or x.end != 3 or y.start != 5 or y.end != 8 or mode != .b) return 1;
        \\    b.n = 9;
        \\    swap(&b);
        \\    // Zig writes the literal into the field element by element.
        \\    const p, const q, const next = prepare(&b);
        \\    if (p.start != 5 or q.start != 5 or q.end != 8 or next != .a) return 2;
        \\    return 42;
        \\}
        },
        .{ .path = "types.zig", .bytes = "pub const Range = struct { start: usize, end: usize };" },
    }, "start", 42);
}

test "a failing field initializer leaves its optional destination present" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tuple = struct { u32, u32 };
        \\const Pair = struct { a: u32, b: u32 };
        \\const Owner = struct { n: u32, tuple: ?Tuple = null, pair: ?Pair = null };
        \\noinline fn next(o: *Owner) error{Full}!u32 {
        \\    o.n += 1;
        \\    return if (o.n > 100) error.Full else o.n;
        \\}
        \\noinline fn setTuple(o: *Owner) !void { o.tuple = .{ 77, try next(o) }; }
        \\noinline fn setPair(o: *Owner) !void { o.pair = .{ .a = 77, .b = try next(o) }; }
        \\export fn start() u8 {
        \\    var o: Owner = .{ .n = 100 };
        \\    setTuple(&o) catch { o.n = 100; };
        \\    if (o.tuple == null or o.tuple.?[0] != 77) return 1;
        \\    setPair(&o) catch { o.n = 0; };
        \\    if (o.pair == null or o.pair.?.a != 77) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a pointer field of an imported map constant projects its row count" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const data = @import("data.zig");
        \\noinline fn reserve(n: usize) error{Full}!usize { return if (n > 3) error.Full else n + 39; }
        \\fn run() !u8 { return @intCast(try reserve(data.map.kvs.len)); }
        \\export fn start() u8 { return run() catch 1; }
        },
        .{ .path = "data.zig", .bytes =
        \\fn Map(comptime V: type) type {
        \\    return struct {
        \\        kvs: *const KVs = &empty,
        \\        max: u32 = 0,
        \\        const Self = @This();
        \\        const KVs = struct { values: [*]const V, len: u32 };
        \\        const none = [0]V{};
        \\        const empty = KVs{ .values = &none, .len = 0 };
        \\        pub inline fn init(comptime rows: anytype) Self {
        \\            comptime {
        \\                var self = Self{};
        \\                var values: [rows.len]V = undefined;
        \\                for (rows, 0..) |row, i| values[i] = row;
        \\                const final = values;
        \\                self.kvs = &.{ .values = &final, .len = @intCast(rows.len) };
        \\                self.max = 3;
        \\                return self;
        \\            }
        \\        }
        \\    };
        \\}
        \\pub const map: Map(u8) = .init(.{ 1, 2, 3 });
        },
    }, "start", 42);
}

test "a projected factory field preserves the nominal identity of an optional argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn List(comptime T: type) type {
        \\    return struct { items: []T, pub const empty: @This() = .{ .items = &.{} }; };
        \\}
        \\const R = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\const Table = struct { slots: List(?R) };
        \\fn init() !Table {
        \\    const slots: List(?
    ;
    const tail =
        \\) = .empty;
        \\    return .{ .slots = slots };
        \\}
        \\export fn start() u8 {
        \\    const t = init() catch return 1;
        \\    return if (t.slots.items.len == 0) 42 else 2;
        \\}
    ;
    try tests.checkSource(&s, head ++ "R" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "R" ++ tail, "start", 42);
}

test "a fallible factory method returns the address of optional record storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        item: T,
        \\        pub fn get(self: *@This(), i: usize) error{Bounds}!*T {
        \\            if (i != 1) return error.Bounds;
        \\            return &self.item;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var b = Box(?R){ .item = null };
        \\    const p = b.get(1) catch return 2;
        \\    p.* = .{ .n = 42 };
        \\    const x = b.item orelse return 1;
        \\    return x.n;
        \\}
    , "start", 42);
}

test "factory method accepts both states of a captured optional record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        value: T,
        \\        pub fn put(self: *@This(), x: T) void {
        \\            self.value = x;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var b = Box(?R){ .value = null };
        \\    b.put(.{ .n = 42 });
        \\    const x = b.value orelse return 1;
        \\    b.put(null);
        \\    return if (b.value == null) x.n else 2;
        \\}
    , "start", 42);
}

test "an argument tuple preserves a nullable wide integer in expansion" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(args: anytype) u8 { return if (args[1] == null) 42 else 0; }
        \\const R = struct { n: ?i130 };
        \\fn run(p: *const R) u8 {
        \\    const r = p.*;
        \\    return read(.{ "n", r.n, r.n });
        \\}
        \\export fn start() u8 {
        \\    var r: R = undefined;
        \\    const bytes: *[@sizeOf(R)]u8 = @ptrCast(&r);
        \\    @memset(bytes, 0);
        \\    return run(&r);
        \\}
    , "start", 42);
}

test "orelse return assigns only the present slice to an inferred variable" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn parent(path: []const u8) ?[]const u8 {
        \\    if (path.len < 2) return null;
        \\    return path[1..];
        \\}
        \\fn run(path: []const u8) !u8 {
        \\    var dir = path;
        \\    dir = parent(dir) orelse return error.Missing;
        \\    return dir[0];
        \\}
        \\export fn start() u8 { return (run("x!") catch 0) + (run("") catch 9); }
    , "start", 42);
}

test "a boolean field supplies the type of the orelse fallback" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Cmd = struct { flag: bool };
        \\fn run(enabled: bool) u8 {
        \\    var flag: ?bool = null;
        \\    if (enabled) flag = true;
        \\    const cmd: Cmd = .{ .flag = flag orelse false };
        \\    return if (cmd.flag) 40 else 2;
        \\}
        \\export fn start() u8 { return run(true) + run(false); }
    , "start", 42);
}

test "a tagged union field takes the present payload or initializes its fallback" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = union(enum) { given: u8, search: u8 };
        \\const Cmd = struct { mode: Mode, flag: bool };
        \\fn run(enabled: bool) u8 {
        \\    var mode: ?Mode = null;
        \\    if (enabled) mode = .{ .given = 40 };
        \\    const cmd: Cmd = .{ .mode = mode orelse .{ .search = 2 }, .flag = enabled };
        \\    return if (cmd.flag) cmd.mode.given else cmd.mode.search;
        \\}
        \\export fn start() u8 { return run(true) + run(false); }
    , "start", 42);
}

test "a conditional field initializer uses the optional child's declaring namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Command = struct {
        \\    child: ?Child,
        \\    const Child = struct { path: []const u8, src: [:0]const u8 = undefined };
        \\    fn init(name: ?[]const u8) Command {
        \\        return .{ .child = if (name) |path| .{ .path = path } else null };
        \\    }
        \\};
        \\fn read(name: ?[]const u8) u8 {
        \\    const c = Command.init(name);
        \\    return if (c.child != null) 40 else 2;
        \\}
        \\export fn start() u8 { return read("a") + read(null); }
    , "start", 42);
}

test "optional enum locals resolve a sibling declaration in the method namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Command = struct {
        \\    const Lang = enum { first, second };
        \\    fn parse(n: u8) u8 {
        \\        var choice: ?Lang = null;
        \\        if (n != 0) choice = .second;
        \\        const v = choice orelse return 2;
        \\        return if (v == .second) 40 else 0;
        \\    }
        \\};
        \\export fn start() u8 { return Command.parse(1) + Command.parse(0); }
    , "start", 42);
}

test "optional enum assignment skips a terminating orelse block on success" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum { a, b };
        \\fn stop() noreturn { unreachable; }
        \\fn detect(n: u8) ?E { return if (n == 1) .b else null; }
        \\fn run(n: u8) u8 {
        \\    var t: ?E = null;
        \\    t = detect(n) orelse { stop(); };
        \\    return if (t.? == .b) 42 else 0;
        \\}
        \\export fn start() u8 { return run(1); }
    , "start", 42);
}

test "a typed enum initializer only calls its orelse fallback on null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum { a, b };
        \\fn stop() noreturn { unreachable; }
        \\fn detect(n: u8) ?E { return if (n == 1) .b else null; }
        \\fn run(n: u8) u8 {
        \\    const t: E = switch (n) { 0 => .a, else => detect(n) orelse stop() };
        \\    return if (t == .b) 42 else 0;
        \\}
        \\export fn start() u8 { return run(1); }
    , "start", 42);
}

test "assigning a record literal to an owned optional field initializes defaults and presence" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Scope = struct {
        \\    label: ?Label = null,
        \\    const Label = struct { token: u8, used: bool = false };
        \\};
        \\fn make() Scope { return .{}; }
        \\fn run(n: ?u8) u8 {
        \\    var scope = make();
        \\    if (n) |token| scope.label = .{ .token = token };
        \\    const label = scope.label orelse return 7;
        \\    return if (label.used) 0 else label.token;
        \\}
        \\export fn start() u8 { return run(null) + run(42); }
    , "start", 49);
}

test "optional slice array elements distinguish an empty slice from null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const items = [_]?[]const u8{ null, "", "ok" };
        \\    var total: usize = 0;
        \\    for (items) |item| if (item) |value| {
        \\        total += 20 + value.len;
        \\    };
        \\    return total;
        \\}
    , "start", 42);
}

test "typed null breaks preserve the guarded tail and its defer" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(input: ?[]const u8) error{Bad}!?[]const u8 { return input; }
        \\fn read(input: ?[]const u8, n: *u8) error{Bad}!void {
        \\    const text: ?[]const u8 = blk: {
        \\        const message = try get(input) orelse break :blk null;
        \\        defer n.* += 2;
        \\        n.* += message[0];
        \\        break :blk null;
        \\    };
        \\    if (text != null) return error.Bad;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    read(null, &n) catch return 1;
        \\    read("(", &n) catch return 2;
        \\    return n;
        \\}
    , "start", 42);
}

test "a null guard skips the nested optional union switch and its effects" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var seen: u8 = 0;
        \\const U = union(enum) { y: u16, z, x: u8 };
        \\fn choose(b: u8) u8 {
        \\    const u: U = if (b == 0) .{ .x = 40 } else .{ .y = 5 };
        \\    const result: U = outer: {
        \\        if (b == 2) { seen += 1; break :outer null; }
        \\        break :outer switch (u) {
        \\            .y => |n| blk: { seen += @intCast(n); break :blk null; },
        \\            else => u,
        \\        };
        \\    } orelse return 1;
        \\    return result.x;
        \\}
        \\export fn start() u8 { return choose(0) + choose(1) + choose(2) + seen; }
    , "start", 48);
}

test "a leading null switch block runs its captured payload effect only on that edge" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var seen: u8 = 0;
        \\const U = union(enum) { y: u16, z, x: u8 };
        \\fn choose(b: u8) u8 {
        \\    const u: U = if (b == 0) .{ .x = 40 } else .{ .y = 5 };
        \\    const result: U = switch (u) {
        \\        .y => |n| blk: { seen += @intCast(n); break :blk null; },
        \\        else => u,
        \\    } orelse return 1;
        \\    return result.x;
        \\}
        \\export fn start() u8 { return choose(0) + choose(1) + choose(2) + seen; }
    , "start", 52);
}

test "nested switches join a tagged union with null in either arm order" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { x: u8, y: u16, z };
        \\fn choose(b: u8) u8 {
        \\    const u: U = if (b == 0) .{ .x = 40 } else .{ .y = 5 };
        \\    const result: U = switch (b) {
        \\        2 => null,
        \\        else => switch (u) {
        \\            .x => u,
        \\            .z => null,
        \\            else => null,
        \\        },
        \\    } orelse return 1;
        \\    return result.x;
        \\}
        \\export fn start() u8 { return choose(0) + choose(1) + choose(2); }
    , "start", 42);
}

test "optional slice of an anonymous tagged union defaults to null" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Edit = struct { changes: ?[]const union(enum) { a: u8, b: u16 } = null, x: u8 };
        \\export fn run() u8 {
        \\    const e: Edit = .{ .x = 42 };
        \\    return if (e.changes == null) e.x else 1;
        \\}
    , "run", 42);
}

test "a guarded optional slice break runs the fallible arm only when selected" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn consume(n: *u8) error{Empty}!void {
        \\    if (n.* == 0) return error.Empty;
        \\    n.* -= 1;
        \\}
        \\const Item = struct { text: []const u8 };
        \\fn peek(input: ?[]const u8) error{Empty}!?Item {
        \\    const text = input orelse return null;
        \\    return .{ .text = text };
        \\}
        \\fn read(input: ?[]const u8, n: *u8) error{Empty}!u8 {
        \\    const out = blk: {
        \\        const item = (try peek(input)) orelse break :blk null;
        \\        if (item.text.len != 0) {
        \\            try consume(n);
        \\            break :blk item.text;
        \\        } else {
        \\            break :blk null;
        \\        }
        \\    };
        \\    return if (out) |v| v[0] else 1;
        \\}
        \\export fn run() u8 {
        \\    var n: u8 = 1;
        \\    if ((read(null, &n) catch 0) != 1 or (read("", &n) catch 0) != 1) return 0;
        \\    const v = read("*", &n) catch return 0;
        \\    if (read("!", &n) != error.Empty) return 0;
        \\    return v;
        \\}
    , "run", 42);
}

test "forward a fallible optional tagged capture as a generic argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { number: u8, other };
        \\fn get(n: u8) error{Bad}!?U { if (n == 0) return null; return .{ .number = n }; }
        \\fn send(comptime T: type, value: T) u8 {
        \\    return if (value) |r| r.number else 2;
        \\}
        \\fn run(n: u8) u8 {
        \\    if (get(n)) |item| return send(?U, item) else |_| return 5;
        \\}
        \\export fn start() u8 { return run(0) + run(40); }
    , "start", 42);
}

test "fallible optional const record slice preserves null, error and view" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { number: u8 };
        \\fn view(rows: []const Row) !?[]const Row {
        \\    if (rows.len == 0) return null;
        \\    if (rows.len > 1) return error.Many;
        \\    return rows;
        \\}
        \\export fn start() u8 {
        \\    const rows = [_]Row{.{.number=42}, .{.number=13}};
        \\    if ((view(rows[0..0]) catch return 1) != null) return 2;
        \\    if (view(&rows)) |_| return 3 else |e| if (e != error.Many) return 4;
        \\    const item = view(rows[0..1]) catch return 5;
        \\    return item.?[0].number;
        \\}
    , "start", 42);
}

test "a reflected optional slice return forwards the inferred error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { number: u8 };
        \\const rows = [_]Row{.{.number=42}};
        \\fn get(n: u8) !?[]const Row {
        \\    if (n == 0) return null;
        \\    if (n == 1) return error.Bad;
        \\    if (n == 2) return error.Other;
        \\    return &rows;
        \\}
        \\fn Result(comptime f: anytype) type { return @typeInfo(@TypeOf(f)).@"fn".return_type.?; }
        \\fn invoke(comptime f: anytype, n: u8) Result(f) { return f(n); }
        \\export fn start() u8 {
        \\    if ((invoke(get, 0) catch return 1) != null) return 2;
        \\    if (invoke(get, 1)) |_| return 3 else |e| if (e != error.Bad) return 4;
        \\    if (invoke(get, 2)) |_| return 6 else |e| if (e != error.Other) return 7;
        \\    const item = invoke(get, 42) catch return 5;
        \\    return item.?[0].number;
        \\}
    , "start", 42);
}

test "typeOf preserves the record child of an optional slice success capture" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { number: u8 };
        \\const Other = struct { number: u8 };
        \\fn get(rows: []const Row) !?[]const Row {
        \\    if (rows.len == 0) return error.Empty;
        \\    return rows;
        \\}
        \\export fn start() u8 {
        \\    const rows = [_]Row{.{.number=42}};
        \\    if (get(&rows)) |result| {
        \\        if (@TypeOf(result) != ?[]const Row) return 1;
        \\        if (@TypeOf(result) == ?[]const Other) return 2;
        \\        if (@TypeOf(result) == ?[]Row) return 4;
        \\        return result.?[0].number;
        \\    } else |_| return 3;
        \\}
    , "start", 42);
}

test "a fallible optional slice result keeps the qualified union element" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct { const Item = union(enum) { num: u8, miss }; };
        \\fn read(n: u8, items: []const Outer.Item) error{Bad}!?[]const Outer.Item {
        \\    if (n == 0) return null;
        \\    if (n == 1) return error.Bad;
        \\    return items;
        \\}
        \\fn run(n: u8) u8 {
        \\    const items = [_]Outer.Item{ .miss, .{ .num = 39 } };
        \\    const slice = (read(n, &items) catch return 1) orelse return 2;
        \\    return slice[1].num;
        \\}
        \\export fn start() u8 { return run(0) + run(1) + run(2); }
    , "start", 42);
}

test "an imported union literal slice survives return through an optional field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const types = @import("types.zig");
        \\pub const items: []const types.Action.Kind =
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const types = @import("types.zig");
        \\const Options = struct { kinds: ?[]const types.Action.Kind };
        \\noinline fn get() Options { return .{ .kinds = lib.items }; }
        \\export fn start() u8 {
        \\    const options = get();
        \\    const items = options.kinds orelse return 1;
        \\    if (items.len != 3 or items[0] != .second or items[2] != .second) return 2;
        \\    return if (items[1] == .first) 42 else 9;
        \\}
        },
        .{ .path = "lib.zig", .bytes = prefix ++ " &.{ .second, .first, .second };" },
        .{ .path = "types.zig", .bytes = "pub const Action = struct { pub const Kind = union(enum) { first, second, custom: []const u8 }; };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = prefix ++ " &.{ .second, .second, .second };";
    try tests.checkFiles(&s, &files, "start", 9);
}

test "an optional tuple field preserves imported record positions and null defaults" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const types = @import("types.zig");
        \\const Mode = enum { a, b };
        \\const Result = struct { types.Range, types.Range, Mode };
        \\const Builder = struct { n: u8, cached: ?Result = null };
        \\noinline fn read(b: *Builder) u8 {
        \\    if (b.cached) |t| return @intCast(t[1].end);
        \\    return b.n;
        \\}
        \\export fn start() u8 {
        \\    var a: Builder = .{ .n = 2 };
        \\    var b: Builder = .{ .n = 1, .cached = .{ .{ .start = 5, .end = 7 }, .{ .start = 9, .end = 40 }, .b } };
        \\    return read(&a) + read(&b);
        \\}
        },
        .{ .path = "types.zig", .bytes = "pub const Range = struct { start: usize, end: usize };" },
    }, "start", 42);
}

test "a record argument joins a captured union payload with a null arm" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Doc = union(enum) { text: []const u8, content: Content };
        \\const Content = struct { value: []const u8 };
        \\const Out = struct { doc: ?Doc = null };
        \\noinline fn use(out: Out) u8 {
        \\    const d = out.doc orelse return 2;
        \\    return d.content.value[0];
        \\}
        \\fn read(src: ?[]const u8) u8 {
        \\    return use(.{ .doc = if (src) |doc| .{ .content = .{ .value = doc } } else null });
        \\}
        \\export fn start() u8 { return read("(") + read(null); }
    , "start", 42);
}

test "a loop assigns a conditional optional union field in each destination row" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const In = struct { label: []const u8, doc: ?[]const u8 };
        \\const Out = struct { label: Label, doc: ?Doc = null };
        \\const Label = union(enum) { string: []const u8, pair: struct { u32, u32 } };
        \\const Doc = union(enum) { text: []const u8, content: Content };
        \\const Content = struct { value: []const u8 };
        \\fn fill(dst: []Out, src: []const In) void {
        \\    for (dst, src) |*d, item| {
        \\        d.* = .{
        \\            .label = .{ .string = item.label },
        \\            .doc = if (item.doc) |doc| .{ .content = .{ .value = doc } } else null,
        \\        };
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var dst: [2]Out = undefined;
        \\    fill(&dst, &.{ .{ .label = "x", .doc = "*" }, .{ .label = "a", .doc = null } });
        \\    if (dst[1].doc != null) return 1;
        \\    const entry = dst[0];
        \\    const doc = entry.doc orelse return 2;
        \\    return doc.content.value[0];
        \\}
    , "start", 42);
}

test "typed loop exits preserve full width optional indices and null exhaustion" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn search(source: []const u8) u8 {
        \\    const prev: ?usize = blk: {
        \\        var index: usize = source.len;
        \\        break :blk while (index > 0) : (index -= 1) {
        \\            if (source[index - 1] == '/') break (index - 1) << 40;
        \\        } else null;
        \\    };
        \\    return @intCast((prev orelse (20 << 40)) >> 40);
        \\}
        \\export fn start() u8 {
        \\    return search("ab/c") + search("abc") + search("") + search("/");
        \\}
    , "start", 42);
}

test "returning an optional tuple preserves the snapshot before the element is poisoned" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = struct { u16, u8 };
        \\fn take(a: []T) ?T {
        \\    if (a.len == 0) return null;
        \\    const val = a[0];
        \\    a[0] = undefined;
        \\    return val;
        \\}
        \\export fn start() u8 {
        \\    var a = [_]T{.{ 31, 11 }};
        \\    const v = take(&a) orelse return 1;
        \\    return @intCast(v[0] + v[1]);
        \\}
    , "start", 42);
}

test "typed pointers to optional slice fields alias their descriptor" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Values = struct { text: ?[]const u8 };
        \\export fn start() u8 {
        \\    var values: Values = .{ .text = "!" };
        \\    const field: *?[]const u8 = &values.text;
        \\    const first = field.*.?[0];
        \\    field.* = "\x09";
        \\    return first + values.text.?[0];
        \\}
    , "start", 42);
}

test "const slices of optional tagged unions preserve presence and payload stride" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { n: u32, other: u64 };
        \\fn read(items: []const ?Item) u8 {
        \\    if (items[0] != null) return 2;
        \\    const v = items[1] orelse return 1;
        \\    return @intCast(v.n);
        \\}
        \\export fn start() u8 {
        \\    var items: [2]?Item = undefined;
        \\    items[0] = null;
        \\    items[1] = .{ .n = 42 };
        \\    return read(&items);
        \\}
    , "start", 42);
}

test "fallible mutable optional union returns distinguish null, error and payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u8, empty };
        \\fn get(n: u8) error{Bad}!U {
        \\    if (n == 1) return error.Bad;
        \\    return .{ .n = n };
        \\}
        \\fn read(n: u8) error{Bad}!?U {
        \\    var out: ?U = null;
        \\    if (n != 0) out = try get(n);
        \\    return out;
        \\}
        \\fn value(n: u8) u8 {
        \\    const v = read(n) catch return 2;
        \\    const u = v orelse return 5;
        \\    return u.n;
        \\}
        \\export fn start() u8 {
        \\    if (value(0) != 5 or value(1) != 2) return 1;
        \\    return value(42);
        \\}
    , "start", 42);
}

test "a pointer to an unwrapped optional slice element updates the original record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u32 };
        \\const Table = struct { slots: []?Item };
        \\fn increment(item: *Item) void { item.n += 1; }
        \\fn run(t: *Table) void {
        \\    for (t.slots, 0..) |slot, i| {
        \\        if (slot == null) continue;
        \\        const item = &t.slots[i].?;
        \\        increment(item);
        \\    }
        \\}
        \\fn view(comptime T: type, bytes: [*]align(8) u8, n: usize) error{Bad}![]align(@alignOf(T)) T {
        \\    if (n == 0) return error.Bad;
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(bytes);
        \\    return ptr[0..n];
        \\}
        \\export fn start() u8 {
        \\    var data: [16]u8 align(8) = @splat(0);
        \\    data[8] = 41;
        \\    data[12] = 1;
        \\    const items = view(?Item, &data, 2) catch return 1;
        \\    var table = Table{ .slots = items };
        \\    run(&table);
        \\    return data[8];
        \\}
    , "start", 42);
}

test "write an optional scalar through nested record pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Host = struct { code: ?u32 = null };
        \\const Context = struct { host: *Host, value: ?u32 = null };
        \\const Top = struct { ctx: *Context };
        \\fn apply(t: *Top) void {
        \\    if (t.ctx.value) |n| {
        \\        if (n != 0 and t.ctx.host.code == null) t.ctx.host.code = 42;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var h = Host{};
        \\    var c = Context{ .host = &h, .value = 1 };
        \\    var t = Top{ .ctx = &c };
        \\    apply(&t);
        \\    return @intCast(h.code orelse 1);
        \\}
    , "start", 42);
}

test "an optional record stored through a pointer can refer to incoming and live local values" {
    var s = Session.init(gpa);
    defer s.deinit();
    const header =
        \\const V = struct { n: u8 };
        \\const View = struct { ctx: ?*anyopaque, v: *const V };
        \\const Host = struct { view: ?View = null };
    ;
    try tests.checkSource(&s, header ++
        \\fn set(h: *Host, view: View) void { h.view = view; }
        \\const v = V{ .n = 42 };
        \\export fn start() u8 {
        \\    var h = Host{};
        \\    set(&h, .{ .ctx = null, .v = &v });
        \\    const view = h.view orelse return 1;
        \\    return view.v.n;
        \\}
    , "start", 42);
    try tests.checkSource(&s, header ++
        \\fn set(h: *Host) u8 {
        \\    var v = V{ .n = 37 };
        \\    h.view = View{ .ctx = null, .v = &v };
        \\    v.n += 5;
        \\    const n = h.view.?.v.n;
        \\    h.view = null;
        \\    return n;
        \\}
        \\export fn start() u8 { var h = Host{}; return set(&h); }
    , "start", 42);
}

test "store and clear an optional factory pointer through a borrowed record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(T: type) type { return struct { n: T }; }
        \\const Host = struct { buf: ?*Box(u8) = null };
        \\fn set(h: *Host, src: ?*Box(u8)) void {
        \\    if (src) |b| h.buf = b else h.buf = null;
        \\}
        \\export fn start() u8 {
        \\    var h = Host{};
        \\    var b = Box(u8){ .n = 42 };
        \\    set(&h, &b);
        \\    const p = h.buf orelse return 1;
        \\    set(&h, null);
        \\    if (h.buf != null) return 2;
        \\    return p.n;
        \\}
    , "start", 42);
}

test "forward a nullable output slot and replace its optional pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn put(out: ?*?*Item, src: ?*Item) void { if (out) |p| p.* = src; }
        \\fn forward(out: ?*?*Item, src: ?*Item) void { put(out, src); }
        \\export fn start() u8 {
        \\    var t = Item{ .n = 42 };
        \\    var v: ?*Item = null;
        \\    forward(null, &t);
        \\    forward(&v, &t);
        \\    const r = v orelse return 1;
        \\    forward(&v, null);
        \\    if (v != null) return 2;
        \\    return r.n;
        \\}
    , "start", 42);
}

test "a generic call can fill and clear a nullable pointer output slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn put(n: anytype, out: ?*?*Item, src: ?*Item) u8 {
        \\    if (out) |p| p.* = src;
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    var t = Item{ .n = 40 };
        \\    var v: ?*Item = null;
        \\    const a = put(@as(u8, 2), null, &t);
        \\    _ = put(a, &v, &t);
        \\    const r = v orelse return 1;
        \\    _ = put(a, &v, null);
        \\    if (v != null) return 3;
        \\    return r.n + a;
        \\}
    , "start", 42);
}

test "lend a local factory value to a borrowed record for the duration of a call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(T: type) type { return struct { n: T }; }
        \\const Host = struct { buf: ?*Box(u8) = null };
        \\fn read(h: *Host) u8 {
        \\    var b = Box(u8){ .n = 42 };
        \\    h.buf = &b;
        \\    defer h.buf = null;
        \\    const p = h.buf orelse return 1;
        \\    return p.n;
        \\}
        \\export fn start() u8 {
        \\    var h = Host{};
        \\    const n = read(&h);
        \\    if (h.buf != null) return 2;
        \\    return n;
        \\}
    , "start", 42);
}

test "index an optional many pointer to nullable records in an extern field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = extern struct { n: u8 };
        \\const Vec = extern struct { size: usize, data: ?[*]?*Item };
        \\fn get(v: Vec, i: usize) u8 {
        \\    const x = v.data.?[i] orelse return 1;
        \\    return x.n;
        \\}
        \\fn borrowed(v: *const Vec, i: usize) u8 {
        \\    const data = v.data orelse return 2;
        \\    const x = data[i] orelse return 1;
        \\    return x.n;
        \\}
        \\export fn start() u8 {
        \\    var x = Item{ .n = 41 };
        \\    var a = [2]?*Item{ null, &x };
        \\    const v = Vec{ .size = 2, .data = &a };
        \\    if (borrowed(&v, 0) != 1 or borrowed(&v, 1) != 41) return 3;
        \\    return get(v, 0) + get(v, 1);
        \\}
    , "start", 42);
}

test "choose between a record slice pointer and null for an extern field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = extern struct { n: u8 };
        \\const Vec = extern struct { size: usize, data: ?[*]Item };
        \\fn get(a: []Item) u8 {
        \\    const v = Vec{ .size = a.len, .data = if (a.len > 0) a.ptr else null };
        \\    const arr = v.data orelse return 1;
        \\    return arr[1].n;
        \\}
        \\export fn start() u8 {
        \\    var a = [2]Item{ .{ .n = 7 }, .{ .n = 41 } };
        \\    return get(&a) + get(&.{});
        \\}
    , "start", 42);
}

test "an optional capture with nested imported plain fields can be copied" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Attr = @import("token.zig").Attr;
        \\const Node = @import("node.zig").Node;
        \\fn get(i: u32) ?Attr {
        \\    if (i == 0) return null;
        \\    return .{ .name = .{ .start = 1, .end = 2 }, .value = .{ .quote = .single, .loc = .{ .start = 3, .end = i } } };
        \\}
        \\fn read(i: u32) u32 {
        \\    var n: Node = .{};
        \\    while (get(i)) |a| {
        \\        const v = a.value orelse return 9;
        \\        var attrs: [3]?Attr = @splat(null);
        \\        var active: [attrs.len]bool = @splat(false);
        \\        active[1] = true;
        \\        if (!active[1] or active[2]) return 2;
        \\        attrs[1] = a;
        \\        if (attrs[0] != null or attrs[2] != null) return 1;
        \\        n.attr = attrs[1].?;
        \\        return v.loc.start + n.attr.?.value.?.loc.end;
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u32 { return read(0) + read(39); }
    ;
    const token =
        \\const Loc = @import("loc.zig").Loc;
        \\pub const Attr = struct {
        \\    name: Loc, value: ?Value,
        \\    const Value = struct { quote: enum { none, single, double }, loc: Loc };
        \\};
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "node.zig", .bytes = "pub const Node = struct { attr: ?@import(\"token.zig\").Attr = null };" },
        .{ .path = "token.zig", .bytes = token },
        .{ .path = "loc.zig", .bytes = "pub const Loc = struct { start: u32, end: u32 };" },
    }, "start", 42);
}

test "an optional array result unwraps through an alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = [3]u8;
        \\const It = struct {
        \\    s: []const u8,
        \\    i: usize,
        \\    b: T,
        \\    n: u2,
        \\    fn init(s: []const u8) It {
        \\        return .{ .s = s, .i = 0, .b = @splat(0), .n = 0 };
        \\    }
        \\    pub fn next(t: *It) ?T {
        \\        while (t.i < t.s.len) {
        \\            defer t.i += 1;
        \\            const c = t.s[t.i];
        \\            if (c == '_') continue;
        \\            if (t.n < 3) {
        \\                t.b[t.n] = c;
        \\                t.n += 1;
        \\                continue;
        \\            }
        \\            defer {
        \\                @memmove(t.b[0..2], t.b[1..3]);
        \\                t.b[2] = c;
        \\            }
        \\            return t.b;
        \\        } else if (t.n > 0) {
        \\            t.n = 0;
        \\            return t.b;
        \\        } else {
        \\            return null;
        \\        }
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var it: It = .init("ab_cd");
        \\    var n: u8 = 0;
        \\    while (it.next()) |g| : (n += 1) {
        \\        if (g[0] != "abc"[n] or g[2] != "cd"[n]) return n + 1;
        \\    }
        \\    return if (n == 2) 42 else 12;
        \\}
    , "start", 42);
}

test "a factory field wraps an optional payload again" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn R(comptime P: type) type {
        \\    return struct {
        \\        id: u8,
        \\        p: ?P,
        \\        fn go(r: @This()) u8 {
        \\            if (r.p) |x| {
        \\                switch (@TypeOf(x)) {
        \\                    void, ?void => return r.id,
        \\                    else => return @intCast(x),
        \\                }
        \\            }
        \\            return 1;
        \\        }
        \\    };
        \\}
        \\fn w(comptime P: type, p: P) u8 {
        \\    const r: R(P) = .{ .id = 40, .p = p };
        \\    return r.go();
        \\}
        \\export fn start() u8 {
        \\    if (w(void, {}) != 40) return 2;
        \\    if (w(u16, 9) != 9) return 3;
        \\    return w(?void, null) + 2;
        \\}
    , "start", 42);
}

test "a factory field distinguishes the two nulls from a present integer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Row(comptime T: type) type {
        \\    return struct { value: ?T, id: u8 };
        \\}
        \\const R = Row(?u16);
        \\fn read(r: R) u16 {
        \\    if (r.id != 7) return 3;
        \\    const inner = r.value orelse return 1;
        \\    return inner orelse 2;
        \\}
        \\fn wrap(p: ?u16) u16 { return read(.{ .id = 7, .value = p }); }
        \\export fn start() u8 {
        \\    if (read(.{ .id = 7, .value = null }) != 1) return 4;
        \\    if (wrap(null) != 2 or wrap(0) != 0 or wrap(0x8123) != 0x8123) return 5;
        \\    return 42;
        \\}
    , "start", 42);
}

test "an optional parameter names a callback alias and checks its record argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Pool = struct { bias: u8 };
        \\const Drop = *const fn (Pool, u8) u8;
        \\const Waiter = struct { id: u8, drop: ?Drop = null };
        \\fn put(w: *Waiter, id: u8, drop: ?Drop) void {
        \\    w.* = .{ .id = id, .drop = drop };
        \\}
        \\
    ;
    const tail =
        \\
        \\    return p.bias + n;
        \\}
        \\fn run(w: *const Waiter) u8 {
        \\    return if (w.drop) |f| f(.{ .bias = 30 }, w.id) else w.id;
        \\}
        \\export fn start() u8 {
        \\    var w: Waiter = undefined;
        \\    put(&w, 5, null);
        \\    if (w.drop != null) return 1;
        \\    const plain = run(&w);
        \\    put(&w, 7, add);
        \\    return plain + run(&w);
        \\}
    ;
    try tests.checkSource(&s, head ++ "fn add(p: Pool, n: u8) u8 {" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "fn add(p: struct { bias: u8 }, n: u8) u8 {" ++ tail, "start"));
}

test "an optional callback parameter with a record argument initializes a matching field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pool = struct { bias: u8 };
        \\const Waiter = struct { id: u8, drop: ?*const fn (Pool, u8) u8 = null };
        \\fn make(id: u8, drop: ?*const fn (Pool, u8) u8) Waiter {
        \\    return .{ .id = id, .drop = drop };
        \\}
        \\fn add(p: Pool, n: u8) u8 {
        \\    return p.bias + n;
        \\}
        \\export fn start() u8 {
        \\    const a = make(5, null);
        \\    const b = make(12, add);
        \\    if (a.drop != null) return 1;
        \\    return b.drop.?(.{ .bias = 30 }, b.id);
        \\}
    , "start", 42);
}

test "labeled breaks at any depth supply one optional slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = union(enum) { num: u32, ident: []const u8, other };
        \\const Node = struct { kind: Kind };
        \\const Entry = struct { doc: ?[]const u8 };
        \\const Checker = struct {
        \\    entry: Entry,
        \\    fn lookup(c: *const Checker, name: []const u8) ?Entry {
        \\        return if (name.len == 3) c.entry else null;
        \\    }
        \\    fn docOf(c: *const Checker, given: ?[]const u8, value: ?*const Node) usize {
        \\        const doc: ?[]const u8 = given orelse blk: {
        \\            if (value) |v| {
        \\                if (v.kind == .ident) {
        \\                    if (c.lookup(v.kind.ident)) |src| break :blk src.doc;
        \\                } else if (v.kind == .num) {
        \\                    const n = v.kind.num;
        \\                    if (n > 5) break :blk "number";
        \\                    break :blk "no";
        \\                }
        \\            }
        \\            break :blk null;
        \\        };
        \\        return if (doc) |d| d.len else 1;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const c: Checker = .{ .entry = .{ .doc = "docs1" } };
        \\    const abc: Node = .{ .kind = .{ .ident = "abc" } };
        \\    const ab: Node = .{ .kind = .{ .ident = "ab" } };
        \\    const seven: Node = .{ .kind = .{ .num = 7 } };
        \\    const two: Node = .{ .kind = .{ .num = 2 } };
        \\    const other: Node = .{ .kind = .other };
        \\    var n = c.docOf("0123456789012345678901234", null) + c.docOf(null, null);
        \\    n += c.docOf(null, &abc) + c.docOf(null, &ab) + c.docOf(null, &seven) + c.docOf(null, &two) + c.docOf(null, &other);
        \\    return @intCast(n + 2);
        \\}
    , "start", 43);
    try tests.checkSource(&s,
        \\fn mut(buf: []u8, n: usize) ?[]u8 {
        \\    var used: usize = 0;
        \\    const r: ?[]u8 = blk: {
        \\        if (n > 2) { used += 1; if (n > 4) { used += 2; break :blk buf[1..n]; } } else if (n == 1) break :blk null;
        \\        used += 4;
        \\        break :blk buf;
        \\    };
        \\    if (r) |x| x[0] = @intCast(used);
        \\    return r;
        \\}
        \\export fn start() u8 {
        \\ var h: usize = 0;
        \\ var buf: [6]u8 = @splat(9);
        \\    for (0..7) |n| { const r = mut(&buf, n); h = h *% 5 +% (if (r) |x| x.len * 10 + x[0] else 3); }
        \\    return @intCast(h % 251);
        \\}
    , "start", 173);
    try testing.expectError(error.TypeMismatch, s.compile(
        \\fn run(a: u32, _: []const u32) ?[]const u8 {
        \\    const r: ?[]u8 = blk: {
        \\        if (a > 1) {
        \\            if (a > 2) break :blk "ab";
        \\        } else if (a == 1) {
        \\            if (a > 0) break :blk "z";
        \\        }
        \\        break :blk null;
        \\    };
        \\    return r;
        \\}
        \\export fn start() u8 { return if (run(3, &.{})) |s| @intCast(s.len) else 1; }
    , "start"));
}

test "a typed const copies an unwrapped record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const full = struct {
        \\    const Case = struct { inl: ?u32, ast: Comp, const Comp = struct { values: []const u32, arrow: u32, target: u32 }; };
        \\};
        \\const T = struct {
        \\    d: []const u32,
        \\    fn one(t: T, n: u32, buf: *[1]u32) full.Case { buf[0] = t.d[n]; return .{ .inl = null, .ast = .{ .values = buf, .arrow = n, .target = 1 } }; }
        \\    fn case(t: *const T, n: u32) ?full.Case {
        \\        return switch (t.d[n]) {
        \\            0 => null,
        \\            1 => .{ .inl = 3, .ast = .{ .values = t.d, .arrow = n, .target = 2 } },
        \\            else => .{ .inl = null, .ast = .{ .values = t.d[0..n], .arrow = n, .target = 5 } },
        \\        };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const t: T = .{ .d = &.{ 1, 7, 9 } };
        \\    return @intCast(go(&t, &.{ 0, 1, 2 }) + 42 - 17 - 3 - 2 - 1 - 5 - 1 - 8 - 5 - 2);
        \\}
        \\fn go(t: *const T, cs: []const u32) u32 {
        \\    const sc: full.Case = t.case(cs[0]).?;
        \\    return sc.ast.target + sc.inl.? + 40 - 1 + hold(t);
        \\}
        \\fn hold(t: *const T) u32 {
        \\    var o = t.case(2);
        \\    const c: full.Case = o.?;
        \\    o.?.ast.target = 90;
        \\    return if (c.ast.target == 5) 0 else 7;
        \\}
    , "start", 42);
}

test "a loop binds a typed record from an unwrapped call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const full = struct {
        \\    const Case = struct { inl: ?u32, ast: Comp, const Comp = struct { values: []const u32, arrow: u32, target: u32 }; };
        \\};
        \\const T = struct {
        \\    d: []const u32,
        \\    fn one(t: T, n: u32, buf: *[1]u32) full.Case { buf[0] = t.d[n]; return .{ .inl = null, .ast = .{ .values = buf, .arrow = n, .target = 1 } }; }
        \\    fn case(t: *const T, n: u32) ?full.Case {
        \\        return switch (t.d[n]) {
        \\            0 => null,
        \\            1 => .{ .inl = 3, .ast = .{ .values = t.d, .arrow = n, .target = 2 } },
        \\            else => .{ .inl = null, .ast = .{ .values = t.d[0..n], .arrow = n, .target = 5 } },
        \\        };
        \\    }
        \\};
        \\fn go(t: *const T, cs: []const u32) u32 {
        \\    var sum: u32 = 0;
        \\    for (cs, 0..) |c, i| {
        \\        const sc: full.Case = t.case(c).?;
        \\        for (sc.ast.values) |v| sum += v;
        \\        if (sc.inl) |x| sum += x;
        \\        sum += sc.ast.target + @as(u32, @intCast(i));
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 {
        \\    const t: T = .{ .d = &.{ 1, 7, 9 } };
        \\    return @intCast(go(&t, &.{ 0, 1, 2 }) + 42 - 17 - 3 - 2 - 1 - 5 - 1 - 8 - 5 - 2);
        \\}
    , "start", 42);
}

test "a labeled block joins null with an optional call and an integer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var gate: u32 = 0;
        \\fn opt(n: u32) ?u32 { return if (n == 3) null else n; }
        \\fn u(n: u32) ?u32 {
        \\    return pick: {
        \\        const v: ?u32 = blk: { if (n == 0) break :blk null; if (n == 1) { gate += 1; break :blk n + 6; } gate += 2; break :blk opt(n); };
        \\        gate += 1;
        \\        break :pick v;
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var bad: u32 = 0;
        \\    if (u(0) != null) bad += 1;
        \\    if (u(1).? != 7) bad += 1;
        \\    if (u(3) != null) bad += 1;
        \\    if (u(4).? != 4) bad += 1;
        \\    if (gate != 9) return @intCast(100 + gate);
        \\    return @intCast(42 + bad);
        \\}
    , "start", 42);
}

test "a labeled block joins null with wide integer and bool breaks" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var gate: u32 = 0;
        \\fn wide(n: u32) ?u64 {
        \\    const v = blk: { if (n == 0) { gate += 1; break :blk null; } if (n == 1) { gate += 1; break :blk @as(u64, n) << 40; } break :blk @as(?u64, if (n == 2) null else n); };
        \\    return v;
        \\}
        \\fn b(n: u32) ?bool {
        \\    const v = blk: { if (n == 0) { gate += 1; break :blk null; } gate += 1; break :blk n == 1; };
        \\    return v;
        \\}
        \\export fn start() u8 {
        \\    var bad: u32 = 0;
        \\    if (wide(0) != null or wide(2) != null) bad += 1;
        \\    if (wide(1).? != 1 << 40 or wide(5).? != 5) bad += 1;
        \\    if (b(0) != null or !b(1).? or b(2).?) bad += 1;
        \\    if (gate != 5) return @intCast(100 + gate);
        \\    return @intCast(42 + bad);
        \\}
    , "start", 42);
}

test "a labeled block joins null with enum breaks" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum { a, b, c };
        \\var gate: u32 = 0;
        \\fn e(n: u32) ?E {
        \\    const v = blk: { if (n == 0) { gate += 1; break :blk null; } if (n == 1) { gate += 1; break :blk E.b; } break :blk @as(?E, if (n == 2) null else .c); };
        \\    return v;
        \\}
        \\export fn start() u8 {
        \\    var bad: u32 = 0;
        \\    if (e(0) != null or e(2) != null) bad += 1;
        \\    if (e(1).? != .b or e(3).? != .c) bad += 1;
        \\    if (gate != 2) return @intCast(100 + gate);
        \\    return @intCast(42 + bad);
        \\}
    , "start", 42);
}

test "a labeled block joins null with pointer and slice breaks" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { x: u32, y: u64 };
        \\var gate: u32 = 0;
        \\fn ptr(n: u32, r: *const R) ?*const R {
        \\    const v = blk: { if (n == 0) { gate += 1; break :blk null; } if (n == 1) { gate += 1; break :blk r; } gate += 1; break :blk @as(?*const R, if (n == 2) null else r); };
        \\    return v;
        \\}
        \\fn sl(n: u32, s: []const u8) ?[]const u8 {
        \\    const v = blk: { if (n == 0) { gate += 1; break :blk null; } if (n == 1) { gate += 1; break :blk s; } gate += 1; break :blk @as(?[]const u8, if (n == 2) null else s[1..]); };
        \\    return v;
        \\}
        \\export fn start() u8 {
        \\    var bad: u32 = 0;
        \\    const r: R = .{ .x = 4, .y = 9 };
        \\    if (ptr(0, &r) != null or ptr(2, &r) != null) bad += 1;
        \\    if (ptr(1, &r).?.y != 9 or ptr(3, &r).?.x != 4) bad += 1;
        \\    if (sl(0, "abc") != null or sl(2, "abc") != null) bad += 1;
        \\    if (sl(1, "abc").?.len != 3 or sl(3, "abc").?.len != 2 or sl(1, "").?.len != 0) bad += 1;
        \\    if (gate != 9) return @intCast(100 + gate);
        \\    return @intCast(42 + bad);
        \\}
    , "start", 42);
}

test "an optional union initializer selects null or a variant at run time" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Doc = union(enum) { string: []const u8, markup: struct { kind: enum { md, plain }, value: []const u8 } };
        \\const Item = struct { label: []const u8, doc: ?Doc };
        \\fn mk(s: []const u8, md: bool) Item {
        \\    const documentation: ?Doc = if (s.len > 0) .{ .markup = .{ .kind = if (md) .md else .plain, .value = s } } else null;
        \\    const l: []const u8 = blk: { if (!md and s.len < 3) break :blk "z"; break :blk s; };
        \\    return .{ .label = l, .doc = documentation };
        \\}
        \\export fn start() u8 {
        \\    const a = mk("abcd", true); const b = mk("", false); const c = mk("abcde", false);
        \\    if (b.doc != null or b.label.len != 1 or a.doc.?.markup.kind != .md or c.doc.?.markup.kind != .plain) return 1;
        \\    return @intCast(a.doc.?.markup.value.len * 8 + c.doc.?.markup.value.len * 2);
        \\}
    , "start", 42);
}
