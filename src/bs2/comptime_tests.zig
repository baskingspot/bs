const std = @import("std");
const Io = std.Io;
const testing = std.testing;
const gpa = testing.allocator;

const Diagnostic = @import("diagnostic").Diagnostic;

const Comptime = @import("Comptime.zig");
const Files = @import("Files.zig");
const Sema = @import("Sema.zig");
const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "a comptime return wrapper can continue its own loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn get() u8 {
        \\    comptime {
        \\        var n: u8 = 0;
        \\        for (0..7) |i| {
        \\            if (i == 3) continue;
        \\            n += 7;
        \\        }
        \\        return n;
        \\    }
        \\}
        \\export fn start() u8 { return get(); }
    , "start", 42);
}

test "a loop local method captures each iteration's name, type and union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = union(enum) { inc: u8, dec: u8 };
        \\const Q = union(enum) { dec: u8, inc: u8 };
        \\inline fn table(comptime T: type) usize { comptime {
        \\    const info = @typeInfo(T).@"union";
        \\    var n: usize = 0;
        \\    for (info.field_names, info.field_types, 0..) |name, F, i| {
        \\        const f = struct { fn parse(x: u8) T { return @unionInit(T, name, @as(F, x) + 1); } }.parse;
        \\        const v = f(10);
        \\        n = n * 2 + @as(usize, if (v == .inc) 5 else 7) + i;
        \\    }
        \\    return n;
        \\} }
        \\export fn start() usize { return table(P) * 100 + table(Q); }
    , "start", 1820);
}

test "a callback table checks an inferred error set against its declared set" {
    const head =
        \\const P = union(enum) { inc: u8, other };
        \\fn op(comptime T: type) type {
        \\    const Error = error{Bad};
        \\    return *const fn (u8) Error!T;
        \\}
        \\fn get(comptime T: type) u8 {
        \\    const r: struct { u8, op(T) } = .{ 1, parse };
        \\    return (r[1](41) catch return 0).inc + r[0];
        \\}
        \\export fn start() u8 { return get(P); }
        \\
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "fn parse(x: u8) !P { if (x == 0) return error.Bad; return .{ .inc = x }; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "fn parse(x: u8) !P { if (x == 0) return error.Worse; return .{ .inc = x }; }", "start"));
}

test "an inferred error set returns the codes of its function pointer type" {
    // Beta and Zed both fail with status 1 in the bare functions.
    const head =
        \\const E = error{ Alpha, Beta, Zed };
        \\const P = union(enum) { a: u8, b: u32 };
        \\const R = struct { v: u32, w: u64 = 1 };
        \\fn tagged(x: u8) !P { if (x == 1) return error.Zed; if (x == 2) return error.Beta; return .{ .b = x }; }
        \\fn record(x: u8) !R { if (x == 1) return error.Zed; if (x == 2) return error.Beta; return .{ .v = x }; }
        \\fn empty(x: u8) !void { if (x == 1) return error.Zed; if (x == 2) return error.Beta; }
        \\fn one(x: u8) !void { if (x == 1) return error.Zed; }
        \\fn code(e: E) u8 { return switch (e) { error.Alpha => 1, error.Beta => 2, error.Zed => 3 }; }
        \\fn go(x: u8, p: *const fn (u8) E!P, r: *const fn (u8) E!R, v: *const fn (u8) E!void, o: *const fn (u8) E!void) u8 {
        \\    const a = if (p(x)) |ok| ok.b * 10 else |e| code(e);
        \\    const b = if (r(x)) |ok| ok.v * 10 else |e| code(e);
        \\    const c = if (v(x)) |_| 4 else |e| code(e);
        \\    const d = if (o(x)) |_| 5 else |e| code(e);
        \\    return @intCast(a + b + c * 3 + d);
        \\}
        \\export fn start() u8 { return go(X, tagged, record, empty, one); }
        \\
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "const X = 1;", "start", 18);
    try tests.checkSource(&s, head ++ "const X = 2;", "start", 15);
    try tests.checkSource(&s, head ++ "const X = 3;", "start", 77);
}

test "loop methods return the captured computed union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = @Union(.auto, enum(u8) { inc, dec }, &.{ "inc", "dec" }, &.{ u8, u16 }, &@splat(.{}));
        \\const Q = @Union(.auto, enum(u8) { inc, dec }, &.{ "inc", "dec" }, &.{ u8, u32 }, &@splat(.{}));
        \\inline fn table(comptime T: type) usize { comptime {
        \\    const info = @typeInfo(T).@"union";
        \\    var n: usize = 0;
        \\    for (info.field_names, info.field_types) |name, F| {
        \\        const f = struct { fn parse(x: u8) T { return @unionInit(T, name, @as(F, x) + 1); } }.parse;
        \\        const v = f(20);
        \\        n += if (v == .inc) v.inc else v.dec;
        \\    }
        \\    return n;
        \\} }
        \\inline fn sum(comptime T: type, x: u8) !u32 {
        \\    var out: u32 = 0;
        \\    const info = @typeInfo(T).@"union";
        \\    inline for (info.field_names, info.field_types) |name, F| {
        \\        const f = struct { fn parse(v: u8) !T { if (v == 9) return error.Nine; return @unionInit(T, name, @as(F, v) + 1); } }.parse;
        \\        switch (try f(x)) { .inc => |n| out += n, .dec => |n| out += n * 2 }
        \\    }
        \\    return out;
        \\}
        \\export fn start() u32 {
        \\    if (sum(P, 9)) |_| return 0 else |e| if (e != error.Nine) return 1;
        \\    return @intCast(table(P) * 1000 + (sum(P, 20) catch return 2) + (sum(Q, 30) catch return 3));
        \\}
    , "start", 42156);
}

test "function pointers move through slices and pointers of a type parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn op(comptime T: type) type { return *const fn (T) u8; }
        \\fn inc(x: u8) u8 { return x + 1; }
        \\fn dec(x: u8) u8 { return x - 1; }
        \\fn set(comptime V: type, p: []V) void { p[0] = dec; p[1] = inc; }
        \\fn swap(comptime V: type, a: *V, b: *V) void { const t = a.*; a.* = b.*; b.* = t; }
        \\fn Box(comptime V: type) type { return struct {
        \\    vals: []V,
        \\    fn swap(s: @This(), a: usize, b: usize) void { const t = s.vals[a]; s.vals[a] = s.vals[b]; s.vals[b] = t; }
        \\    fn at(s: @This(), i: usize) *V { return &s.vals[i]; }
        \\    fn items(s: @This()) []V { return s.vals; }
        \\}; }
        \\export fn start() u8 {
        \\    var t: [2]op(u8) = undefined;
        \\    set(op(u8), &t);
        \\    if (t[0](10) != 9 or t[1](10) != 11) return 0;
        \\    swap(op(u8), &t[0], &t[1]);
        \\    if (t[0](10) != 11 or t[1](10) != 9) return 1;
        \\    const b: Box(op(u8)) = .{ .vals = &t };
        \\    b.swap(0, 1);
        \\    const old = t;
        \\    const last = b.at(1);
        \\    last.* = dec;
        \\    if (last.*(10) != 9 or old[1](10) != 11) return 2;
        \\    b.items()[1] = inc;
        \\    return t[0](10) * 3 + t[1](10) + 4;
        \\}
    , "start", 42);
}

test "a static map keeps comptime callbacks that capture their types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = union(enum) { inc: u8, dec: u16, small: u12, other };
        \\fn op(comptime T: type) type { const Error = error{ Bad, Worse }; return *const fn (u8) Error!T; }
        \\fn Map(comptime V: type) type { return struct {
        \\    kvs: *const KVs = &empty,
        \\    const Self = @This();
        \\    const KVs = struct { values: [*]const V, len: u32 };
        \\    const vals = [0]V{};
        \\    const empty = KVs{ .values = &vals, .len = 0 };
        \\    inline fn init(comptime list: anytype) Self { comptime {
        \\        var s: Self = .{};
        \\        var v: [list.len]V = undefined;
        \\        for (list, 0..) |x, i| v[i] = x[1];
        \\        const f = v;
        \\        s.kvs = &.{ .values = &f, .len = @intCast(list.len) };
        \\        return s;
        \\    } }
        \\    fn get(s: Self, i: u32) ?V { if (i >= s.kvs.len) return null; return s.kvs.values[i]; }
        \\}; }
        \\inline fn map(comptime T: type) Map(op(T)) { comptime {
        \\    const info = @typeInfo(T).@"union";
        \\    var rows: [info.field_names.len - 1]struct { []const u8, op(T) } = undefined;
        \\    var i: usize = 0;
        \\    for (info.field_names, info.field_types) |name, F| {
        \\        if (F == void) continue;
        \\        rows[i] = .{ name, struct { fn parse(x: u8) !T {
        \\            if (x == 0) return error.Bad;
        \\            if (x == 1) return error.Worse;
        \\            return @unionInit(T, name, @as(F, x) * 2);
        \\        } }.parse };
        \\        i += 1;
        \\    }
        \\    return .init(rows);
        \\} }
        \\export fn start() u8 {
        \\    const f = map(P).get(0) orelse return 0;
        \\    const g = map(P).get(1) orelse return 1;
        \\    const h = map(P).get(2) orelse return 2;
        \\    if (map(P).get(3) != null) return 2;
        \\    if ((h(20) catch return 9).small != 40) return 9;
        \\    if (f(1)) |_| return 3 else |e| if (e != error.Worse) return 4;
        \\    if (g(0)) |_| return 5 else |e| if (e != error.Bad) return 6;
        \\    const a = f(10) catch return 7;
        \\    const b = g(11) catch return 8;
        \\    return a.inc + @as(u8, @intCast(b.dec));
        \\}
    , "start", 42);
}

test "a static map keeps callbacks that return a named reified union" {
    const schema = "@Union(.auto, enum(u8) { inc, dec, small, other }, &.{ \"inc\", \"dec\", \"small\", \"other\" }, &.{ u8, u16, u32, void }, &@splat(.{}));\n";
    const body =
        \\fn op(comptime T: type) type { const Error = error{ Bad, Worse }; return *const fn (u8) Error!T; }
        \\fn Map(comptime V: type) type { return struct {
        \\    kvs: *const KVs = &empty,
        \\    const Self = @This();
        \\    const KVs = struct { values: [*]const V, len: u32 };
        \\    const vals = [0]V{};
        \\    const empty = KVs{ .values = &vals, .len = 0 };
        \\    inline fn init(comptime list: anytype) Self { comptime {
        \\        var s: Self = .{};
        \\        var v: [list.len]V = undefined;
        \\        for (list, 0..) |x, i| v[i] = x[1];
        \\        const f = v;
        \\        s.kvs = &.{ .values = &f, .len = @intCast(list.len) };
        \\        return s;
        \\    } }
        \\    fn get(s: Self, i: u32) ?V { if (i >= s.kvs.len) return null; return s.kvs.values[i]; }
        \\}; }
        \\inline fn map(comptime T: type) Map(op(PAYLOAD)) { comptime {
        \\    const info = @typeInfo(T).@"union";
        \\    var rows: [info.field_names.len - 1]struct { []const u8, op(PAYLOAD) } = undefined;
        \\    var i: usize = 0;
        \\    for (info.field_names, info.field_types) |name, F| {
        \\        if (F == void) continue;
        \\        rows[i] = .{ name, struct { fn parse(x: u8) !T {
        \\            if (x == 0) return error.Bad;
        \\            if (x == 1) return error.Worse;
        \\            return @unionInit(T, name, @as(F, x) * 2);
        \\        } }.parse };
        \\        i += 1;
        \\    }
        \\    return .init(rows);
        \\} }
        \\export fn start() u8 {
        \\    const f = map(P).get(0) orelse return 0;
        \\    const g = map(P).get(1) orelse return 1;
        \\    const h = map(P).get(2) orelse return 2;
        \\    if (map(P).get(3) != null) return 2;
        \\    if ((h(20) catch return 9).small != 40) return 9;
        \\    if (f(1)) |_| return 3 else |e| if (e != error.Worse) return 4;
        \\    if (g(0)) |_| return 5 else |e| if (e != error.Bad) return 6;
        \\    const a = f(10) catch return 7;
        \\    const b = g(11) catch return 8;
        \\    return a.inc + @as(u8, @intCast(b.dec));
        \\}
    ;
    inline for (.{ .{ "P", true }, .{ "Alias", true }, .{ "Twin", false }, .{ "other.P", false } }) |case| {
        var s = Session.init(gpa);
        defer s.deinit();
        const text = try std.mem.replaceOwned(u8, gpa, "const other = @import(\"other.zig\");\nconst P = " ++ schema ++
            "const Alias = P;\nconst Twin = " ++ schema ++ body, "PAYLOAD", case[0]);
        defer gpa.free(text);
        const root = try gpa.dupeSentinel(u8, text, 0);
        defer gpa.free(root);
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "other.zig", .bytes = "pub const P = " ++ schema },
        };
        if (case[1]) try tests.checkFiles(&s, &files, "start", 42) else try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    }
}

test "a union variant takes a fallible computed union by value" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Msg(comptime RP: type) type { return struct {
        \\    const Request = struct { const Params = RP; };
        \\    const State = union(enum) { request: Request.Params, note: u32, unknown };
        \\    fn get(x: u8) error{Nine}!State {
        \\        if (x == 0) return .{ .note = 3 };
        \\        return .{ .request = try parse(x) };
        \\    }
        \\}; }
        \\const P = @Union(.auto, enum(u8) { inc, dec, other }, &.{ "inc", "dec", "other" }, &.{ u8, u32, void }, &@splat(.{}));
        \\fn parse(x: u8) error{Nine}!P { if (x == 9) return error.Nine; if (x < 5) return .{ .inc = x }; if (x == 7) return .other; return .{ .dec = x }; }
        \\fn value(x: u8) u32 {
        \\    const M = Msg(P);
        \\    const s = M.get(x) catch return 100;
        \\    return switch (s) {
        \\        .request => |p| switch (p) { .inc => |i| @as(u32, i) + 2, .dec => |d| d * 10 + 1, .other => 77 },
        \\        .note => |n| n,
        \\        .unknown => 0,
        \\    };
        \\}
        \\export fn start() u32 { if (value(0) != 3 or value(3) != 5 or value(6) != 61 or value(7) != 77 or value(9) != 100) return 0; return 42; }
    , "start", 42);
}

test "a labeled prong runs its statements before joining a union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tok = enum { null, begin, bad };
        \\const Value = union(enum) { null, integer: u32, text: []const u8 };
        \\const Src = struct { at: u8,
        \\    fn peek(s: *Src) error{Eof}!Tok { return switch (s.at) { 0 => .null, 1, 2 => .begin, 3 => .bad, else => error.Eof }; }
        \\    fn next(s: *Src) error{Eof}!Tok { const t = try s.peek(); s.at += 10; return t; }
        \\};
        \\const Out = struct { method: u8, params: ?Value };
        \\const E = error{ Eof, Unexpected };
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\fn load(s: *Src) E!Value { if (s.at == 2) return .{ .text = "abc" }; return .{ .integer = s.at }; }
        \\fn read(s: *Src) E!Out {
        \\    const params = switch (try s.peek()) {
        \\        .null => blk: {
        \\            check(try s.next() == .null);
        \\            break :blk .null;
        \\        },
        \\        .begin => try load(s),
        \\        else => return error.Unexpected,
        \\    };
        \\    return .{ .method = 7, .params = params };
        \\}
        \\fn code(at: u8) u32 {
        \\    var s: Src = .{ .at = at };
        \\    const r = read(&s) catch |e| return if (e == error.Eof) 100 else 200;
        \\    return s.at + switch (r.params.?) { .null => @as(u32, 1), .integer => |n| n + 5, .text => |t| @as(u32, @intCast(t.len)) + 7 };
        \\}
        \\fn plain(at: u8) error{ Eof, Unexpected }!u32 {
        \\    var s: Src = .{ .at = at };
        \\    const n = switch (try s.peek()) {
        \\        .null => blk: { check(try s.next() == .null); break :blk s.at; },
        \\        .begin => @as(u32, at),
        \\        else => return error.Unexpected,
        \\    };
        \\    return n + 1;
        \\}
        \\export fn start() u32 { if (code(0) != 11 or code(2) != 12 or code(3) != 200 or (plain(0) catch 0) != 11) return 0; return 42; }
    , "start", 42);
}

test "a guarded switch joins a tag with a call that cannot fail" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { null, integer: u32 };
        \\const Out = struct { params: ?Value };
        \\fn load(x: u8) Value { return .{ .integer = x }; }
        \\fn literal(x: u8) error{Bad}!Out {
        \\    const params = switch (x) { 0 => .null, 1 => load(x), else => return error.Bad };
        \\    return .{ .params = params };
        \\}
        \\fn named(x: u8) error{Bad}!Out {
        \\    const params = switch (x) { 0 => Value.null, 1 => load(x), else => return error.Bad };
        \\    return .{ .params = params };
        \\}
        \\fn number(out: Out) u32 { return switch (out.params.?) { .null => 5, .integer => |n| n }; }
        \\export fn start() u32 {
        \\    const a = literal(0) catch return 1;
        \\    const b = literal(1) catch return 2;
        \\    const c = named(0) catch return 3;
        \\    const d = named(1) catch return 4;
        \\    if (literal(2)) |_| return 5 else |_| {}
        \\    return if (number(a) == 5 and number(b) == 1 and number(c) == 5 and number(d) == 1) 42 else 0;
        \\}
    , "start", 42);
}

test "a field takes a fallible optional record with nested borrows" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Doc = struct { on: ?bool = null, tag: []const u8 = "q" };
        \\const Info = struct { name: []const u8, doc: ?Doc = null, all: ?[]const []const u8 = null };
        \\const P = struct { id: ?i32 = null, info: ?Info = null };
        \\fn doc(n: u32) ?Doc { return if (n > 2) .{ .on = true, .tag = "xy" } else null; }
        \\fn load(n: u32) error{Bad}!?Info { if (n == 9) return error.Bad; if (n == 0) return null; return .{ .name = "abcdef"[0..n], .doc = doc(n) }; }
        \\fn fill(p: *P, n: u32) !void { p.id = 3; p.info = try load(n); }
        \\fn read(n: u32) !P { var p: P = undefined; p.id = 3; p.info = try load(n); return p; }
        \\fn sum(p: P) u32 {
        \\    const info = p.info orelse return 500;
        \\    return @as(u32, @intCast(p.id.?)) + @as(u32, @intCast(info.name.len)) * 10 + (if (info.doc) |v| @as(u32, @intCast(v.tag.len)) * 100 + @intFromBool(v.on.?) else 0);
        \\}
        \\fn both(n: u32) !u32 { var p: P = undefined; try fill(&p, n); const q = try read(n); if (sum(p) != sum(q)) return 77; return sum(p); }
        \\export fn start() u32 { if ((both(3) catch 0) != 234 or (both(9) catch 7) != 7) return 0; return 42; }
    , "start", 42);
}

test "reflected optional slices keep aliased and nominal elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Uri = []const u8;
        \\const Kind = enum(u32) { File = 1, Module = 2, Big = 300, _ };
        \\const Loc = struct { a: u32, s: []const u8 = "zz" };
        \\const P = struct { uri: ?Uri = null, kinds: ?[]const Kind = null, locs: ?[]const Loc = null };
        \\fn get(comptime T: type, n: u32) error{Bad}!T {
        \\    switch (@typeInfo(T)) {
        \\        .optional => |o| { if (n == 0) return null; return try get(o.child, n); },
        \\        .pointer => |p| {
        \\            if (n == 9) return error.Bad;
        \\            if (p.child == u8) return "abcdef"[0..n];
        \\            return if (p.child == Kind) &.{ .Big, .File } else &.{ .{ .a = 5 }, .{ .a = 6 } };
        \\        },
        \\        else => comptime unreachable,
        \\    }
        \\}
        \\fn fill(comptime T: type, n: u32) error{Bad}!T {
        \\    var r: T = undefined;
        \\    inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |name, F| @field(r, name) = try get(F, n);
        \\    return r;
        \\}
        \\export fn start() u32 {
        \\    const p = fill(P, 3) catch return 1;
        \\    const kinds = p.kinds.?;
        \\    const locs = p.locs.?;
        \\    if (p.uri.?.len != 3 or kinds.len != 2 or kinds[0] != .Big or kinds[1] != .File) return 2;
        \\    if (locs.len != 2 or locs[1].s.len != 2) return 3;
        \\    return 31 + locs[0].a + locs[1].a;
        \\}
    , "start", 42);
}

test "a reflected default fills an optional field with nested records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pos = struct { s: []const u8 = "k", n: u32 = 2 };
        \\const Info = struct { name: []const u8, pos: Pos = .{} };
        \\const P = struct { id: ?i32 = null, info: ?Info = null, need: u32 };
        \\fn fill(comptime T: type, r: *T, seen: *const [@typeInfo(T).@"struct".field_names.len]bool) error{Missing}!void {
        \\    inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types, @typeInfo(T).@"struct".field_attrs, 0..) |name, F, attrs, i| {
        \\        if (!seen[i]) {
        \\            if (attrs.defaultValue(F)) |default| {
        \\                @field(r, name) = default;
        \\            } else return error.Missing;
        \\        }
        \\    }
        \\}
        \\fn run(last: bool) u32 {
        \\    var p: P = undefined;
        \\    p.need = 7;
        \\    fill(P, &p, &.{ false, false, last }) catch return 100;
        \\    if (p.id != null or p.info != null) return 1;
        \\    return p.need + 35;
        \\}
        \\export fn start() u32 { return if (run(false) == 100) run(true) else 0; }
    , "start", 42);
}

test "reflected optional fields name declarations of enclosing records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Caps = struct {
        \\    const Doc = struct {
        \\        const Completion = struct {
        \\            item: ?Item = null,
        \\            const Item = struct { opts: ?Options = null, kind: ?Kind = null, kinds: ?[]const Kind = null };
        \\            const Options = struct { value: []const Kind = &.{} };
        \\        };
        \\        const Kind = enum { a, b, c };
        \\    };
        \\};
        \\fn get(comptime T: type, n: u32) error{Bad}!T {
        \\    switch (@typeInfo(T)) {
        \\        .optional => |o| { if (n == 0) return null; return try get(o.child, n - 1); },
        \\        .@"enum" => return if (n == 1) .c else error.Bad,
        \\        .pointer => return &.{ .b, .c, .a },
        \\        .@"struct" => |s| {
        \\            var r: T = undefined;
        \\            inline for (s.field_names, s.field_types) |name, F| @field(r, name) = try get(F, n);
        \\            return r;
        \\        },
        \\        else => comptime unreachable,
        \\    }
        \\}
        \\fn check(n: u32) u32 {
        \\    const comp = get(Caps.Doc.Completion, n) catch return 7;
        \\    const item = comp.item orelse return 2;
        \\    if (item.kind.? != .c or item.kinds.?[0] != .b) return 0;
        \\    return 28 + (if (item.opts) |o| @as(u32, @intCast(o.value.len)) else 0);
        \\}
        \\export fn start() u32 { return if (check(0) == 2 and check(3) == 31 and check(5) == 7) 42 else 0; }
    , "start", 42);
}

test "a fallible reflective parser compiles one function per named type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Src = struct {
        \\    at: u32,
        \\    const Error = error{ Eof, Bad };
        \\    fn next(s: *Src) Error!u32 { if (s.at == 0) return error.Eof; s.at -= 1; if (s.at == 5) return error.Bad; return s.at; }
        \\};
        \\fn ParseError(comptime S: type) type { return error{ Missing, Deep } || S.Error; }
        \\const L18 = struct { next: L17 };
        \\const L17 = struct { next: L16 };
        \\const L16 = struct { next: L15 };
        \\const L15 = struct { next: L14 };
        \\const L14 = struct { next: L13 };
        \\const L13 = struct { next: L12 };
        \\const L12 = struct { next: L11 };
        \\const L11 = struct { next: L10 };
        \\const L10 = struct { next: L9 };
        \\const L9 = struct { next: L8 };
        \\const L8 = struct { next: L7 };
        \\const L7 = struct { next: L6 };
        \\const L6 = struct { next: L5 };
        \\const L5 = struct { next: L4 };
        \\const L4 = struct { next: L3 };
        \\const L3 = struct { next: L2 };
        \\const L2 = struct { next: L1 };
        \\const L1 = struct { next: u32 };
        \\fn parse(comptime T: type, s: anytype) ParseError(@TypeOf(s.*))!T {
        \\    const n = try s.next();
        \\    switch (@typeInfo(T)) {
        \\        .int => return n,
        \\        .@"struct" => |info| {
        \\            if (n == 99) return error.Missing;
        \\            var r: T = undefined;
        \\            inline for (info.field_names, info.field_types) |name, F| @field(r, name) = try parse(F, s);
        \\            return r;
        \\        },
        \\        else => comptime unreachable,
        \\    }
        \\}
        \\fn code(at: u32) u32 {
        \\    var s: Src = .{ .at = at };
        \\    _ = parse(L18, &s) catch |e| return switch (e) { error.Eof => 1, error.Bad => 2, error.Missing => 3, error.Deep => 4 };
        \\    return s.at;
        \\}
        \\export fn start() u32 { return if (code(1) == 1 and code(6) == 2 and code(100) == 3) 42 else 0; }
    , "start", 42);
}

test "a union reads a method from a type factory given itself" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn hasFn(comptime T: type, comptime name: []const u8) bool { if (!@hasDecl(T, name)) return false; return @typeInfo(@TypeOf(@field(T, name))) == .@"fn"; }
        \\fn Parser(comptime T: type) type { return struct {
        \\    pub fn parse(n: u32) error{Bad}!T { if (n == 9) return error.Bad; return if (n > 4) .{ .str = "abc"[0..n - 4] } else .{ .int = n }; }
        \\}; }
        \\const Tok = union(enum) { int: u32, str: []const u8, pub const parse = Parser(@This()).parse; };
        \\fn go(comptime T: type, n: u32) error{Bad}!T { if (hasFn(T, "parse")) return T.parse(n); comptime unreachable; }
        \\export fn start() u32 {
        \\    if (go(Tok, 9)) |_| return 0 else |_| {}
        \\    const a = go(Tok, 3) catch return 1;
        \\    const b = go(Tok, 6) catch return 1;
        \\    return a.int + @as(u32, @intCast(b.str.len)) + 37;
        \\}
    , "start", 42);
}

test "a type factory method returns its captured union with a computed error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Other = error{ Other };
        \\fn ErrorOf(comptime S: type) type { return error{Bad} || S.Error; }
        \\fn Parser(comptime T: type) type { return struct {
        \\    pub fn parse(n: u32, source: anytype) ErrorOf(@TypeOf(source.*))!T { if (n == 9) return error.Bad; source.pos += 1; return if (n > 4) .{ .str = "abc"[0..n - 4] } else .{ .int = n }; }
        \\}; }
        \\const Tok = union(enum) { int: u32, str: []const u8, pub const parse = Parser(@This()).parse; };
        \\const Source = struct { pos: u32, pub const Error = Other; };
        \\export fn start() u32 {
        \\    var src: Source = .{ .pos = 0 };
        \\    if (Tok.parse(9, &src)) |_| return 0 else |_| {}
        \\    const a = Tok.parse(3, &src) catch return 1;
        \\    const b = Tok.parse(6, &src) catch return 1;
        \\    return a.int + @as(u32, @intCast(b.str.len)) + 35 + src.pos;
        \\}
    , "start", 42);
}

test "a type factory computes a tag constant and field name from its union argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn hasField(comptime T: type, comptime name: []const u8) bool { return @hasField(T, name); }
        \\fn Custom(comptime T: type) type { return struct {
        \\    const special: @typeInfo(T).@"union".tag_type.? = if (@hasField(T, "custom")) T.custom else T.unknown;
        \\    const field_name: []const u8 = if (@hasField(T, "custom")) "custom" else "unknown";
        \\    pub fn isCustom(a: T) bool { return @as(@typeInfo(T).@"union".tag_type.?, a) == special; }
        \\    pub fn len(a: T) usize { return @field(a, field_name).len; }
        \\}; }
        \\const E = union(enum) { foo, bar, unknown: []const u8, pub const isCustom = Custom(@This()).isCustom; pub const len = Custom(@This()).len; };
        \\export fn start() u32 {
        \\    const a: E = .foo;
        \\    const b: E = .{ .unknown = "zoo" };
        \\    if (a.isCustom() or !b.isCustom()) return 0;
        \\    return @as(u32, @intCast(b.len())) + 39;
        \\}
    , "start", 42);
}

test "a file constant selects a string literal by a comptime condition" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const big = @sizeOf(usize) == 8;
        \\const field_name: []const u8 = if (big) "custom" else "unknown";
        \\export fn start() u32 { return @intCast(field_name.len + 36); }
    , "start", 42);
}

test "a reflective fill sets a present null enum default" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum(u32) { fast = 1, slow = 7 };
        \\const S = struct { a: ?Mode = null, b: ?Mode = .slow, c: ?Mode };
        \\fn fill(comptime T: type, r: *T) u32 {
        \\    const info = @typeInfo(T).@"struct"; var missing: u32 = 0;
        \\    inline for (info.field_names, info.field_types, info.field_attrs) |name, F, attrs| {
        \\        if (attrs.defaultValue(F)) |v| { @field(r, name) = v; } else missing += 1;
        \\    }
        \\    return missing;
        \\}
        \\export fn start() u32 {
        \\    var s: S = .{ .a = .fast, .b = null, .c = .fast };
        \\    if (fill(S, &s) != 1) return 1;
        \\    if (s.a != null or s.c != .fast) return 2;
        \\    return @backingInt(s.b.?) + 35;
        \\}
    , "start", 42);
}

test "a comptime loop builds rows of names and union tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = union(enum) { a, bcd, custom: []const u8 };
        \\const kvs = blk: {
        \\    const KV = struct { []const u8, E };
        \\    const names = @typeInfo(E).@"union".field_names;
        \\    var a: [names.len - 1]KV = undefined;
        \\    for (names[0..names.len - 1], &a) |n, *kv| kv.* = .{ n, @field(E, n) };
        \\    break :blk a;
        \\};
        \\export fn start() u32 { return @as(u32, @intCast(kvs[1].@"0".len)) + @as(u32, if (kvs[1].@"1" == .bcd) 39 else 0); }
    , "start", 42);
}

test "a union reflects named payload and element types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = struct { x: u8 };
        \\const Q = struct { y: u16, z: u8 = 1 };
        \\const U = union(enum) { p: P, q: Q, r: u32, s: []const u8, t: []const P, u: ?u32 };
        \\fn total(comptime T: type) u32 {
        \\    var n: u32 = 0;
        \\    const info = @typeInfo(T).@"union";
        \\    inline for (info.field_names, info.field_types) |name, F| n += @as(u32, name.len) + @sizeOf(F);
        \\    return n;
        \\}
        \\export fn start() u32 { return total(U) - 13; }
    , "start", 42);
}

test "a union reflects payloads named through nested containers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct { const Rng = struct { a: u32, b: u32 };
        \\const ns = struct { const inner = struct {
        \\    const P = struct { r: Rng, l: ?u32 = null, text: []const u8 };
        \\    const Q = struct { text: []const u8 };
        \\}; };
        \\const Doc = struct { const U = union(enum) { p: ns.inner.P, q: ns.inner.Q }; };
        \\};
        \\fn total(comptime T: type) u32 {
        \\    var n: u32 = 0;
        \\    const info = @typeInfo(T).@"union";
        \\    inline for (info.field_names, info.field_types) |name, F| n += @as(u32, name.len) + @typeInfo(F).@"struct".field_names.len;
        \\    return n;
        \\}
        \\export fn start() u32 { return total(Outer.Doc.U) + 36; }
    , "start", 42);
}

test "a fallible reflective fill stores a qualified union slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const ns = struct { const T = struct { const Kind = union(enum) { empty, quick, custom: []const u8 }; }; };
        \\const S = struct { set: []const ns.T.Kind };
        \\const N = struct { const Inner = struct { set: []const ns.T.Kind }; set: ?Inner = null, };
        \\fn make(comptime T: type, kinds: T, fail: bool) error{Bad}!T { if (fail) return error.Bad; return kinds; }
        \\fn fill(comptime T: type, r: *T, src: T, fail: bool) !void {
        \\    inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |n, F| @field(r, n) = try make(F, @field(src, n), fail);
        \\}
        \\export fn start() u32 {
        \\    const ks = [_]ns.T.Kind{ .quick, .{ .custom = "ab" } };
        \\    var s: S = undefined;
        \\    fill(S, &s, .{ .set = &ks }, false) catch return 1;
        \\    fill(S, &s, .{ .set = &.{} }, true) catch return @as(u32, @intCast(s.set.len)) * 20 + @as(u32, @intCast(s.set[1].custom.len));
        \\    return 3;
        \\}
    , "start", 42);
}

test "a type factory maps strings to union tags from computed rows" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Map(comptime V: type) type { return struct {
        \\    const Self = @This();
        \\    keys: [*]const []const u8, vals: [*]const V, len: u32,
        \\    pub inline fn init(comptime list: anytype) Self {
        \\        comptime {
        \\            var ks: [list.len][]const u8 = undefined; var vs: [list.len]V = undefined;
        \\            for (list, 0..) |kv, i| { ks[i] = kv.@"0"; vs[i] = kv.@"1"; }
        \\            const k = ks; const v = vs;
        \\            return .{ .keys = &k, .vals = &v, .len = list.len };
        \\        }
        \\    }
        \\    pub fn get(self: Self, s: []const u8) ?V {
        \\        for (0..self.len) |i| if (self.keys[i].len == s.len) return self.vals[i];
        \\        return null;
        \\    }
        \\}; }
        \\fn Custom(comptime T: type) type { return struct {
        \\    const kvs = blk: {
        \\        const KV = struct { []const u8, T };
        \\        const names = @typeInfo(T).@"union".field_names;
        \\        var a: [names.len - 1]KV = undefined;
        \\        for (names[0 .. names.len - 1], &a) |n, *kv| kv.* = .{ n, @field(T, n) };
        \\        break :blk a;
        \\    };
        \\    const map: Map(T) = .init(kvs);
        \\    pub fn parse(s: []const u8) T { return map.get(s) orelse return @unionInit(T, "custom", s); }
        \\}; }
        \\const E = union(enum) { a, bcd, custom: []const u8, pub const parse = Custom(@This()).parse; };
        \\export fn start() u32 {
        \\    const x = E.parse("xyz"); const y = E.parse("hi"); const z = E.parse("q");
        \\    return @as(u32, if (x == .bcd) 30 else 0) + @as(u32, if (z == .a) 10 else 0) + @as(u32, @intCast(y.custom.len));
        \\}
    , "start", 42);
}

test "external bytes view records with nested plain fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pos = struct { line: u32, col: u32 };
        \\const Range = struct { start: Pos, end: Pos };
        \\const Loc = struct { uri: []const u8, range: Range };
        \\const Info = struct { loc: Loc, message: []const u8 };
        \\fn grow(comptime T: type, bytes: []align(8) u8, len: usize) ?[]T {
        \\    if (bytes.len < len * @sizeOf(T)) return null;
        \\    return @ptrCast(@alignCast(bytes[0 .. len * @sizeOf(T)]));
        \\}
        \\export fn start() u32 {
        \\    var buf: [2 * @sizeOf(Info)]u8 align(8) = undefined;
        \\    if (grow(Info, &buf, 3) != null) return 1;
        \\    const rows = grow(Info, &buf, 2) orelse return 2;
        \\    rows[0] = .{ .loc = .{ .uri = "ab", .range = .{ .start = .{ .line = 1, .col = 2 }, .end = .{ .line = 3, .col = 4 } } }, .message = "xyz" };
        \\    rows[1] = rows[0];
        \\    rows[1].loc.range.end.col = 30;
        \\    return @as(u32, @intCast(rows.len * 2 + rows[1].loc.uri.len + rows[1].message.len)) + rows[1].loc.range.end.col + rows[1].loc.range.end.line;
        \\}
    , "start", 42);
}

test "a union method alias from a factory writes through a reflected error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Out = struct {
        \\    total: u32 = 0,
        \\    pub const Error = error{ Full, Closed };
        \\    fn add(o: *Out, n: u32) Error!void { if (o.total + n > 100) return error.Full; o.total += n; }
        \\};
        \\fn Dump(comptime T: type) type { return struct {
        \\    pub fn dump(self: T, stream: anytype) @TypeOf(stream.*).Error!void { switch (self) { inline else => |v| try stream.add(v) } }
        \\}; }
        \\const U = union(enum) { n: u32, b: u8, pub const dump = Dump(@This()).dump; };
        \\fn send(v: anytype, o: *Out) Out.Error!void { return v.dump(o); }
        \\export fn start() u32 {
        \\    var o: Out = .{};
        \\    send(U{ .n = 41 }, &o) catch return 1;
        \\    send(U{ .n = 90 }, &o) catch |err| return o.total + @intFromBool(err == error.Full);
        \\    return 2;
        \\}
    , "start", 42);
}

test "a union payload copies a slice of inline unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Opt = struct { sel: []const union(enum) { a: u32, b: struct { x: u32, y: []const u8 } }, save: ?bool = null };
        \\const U = union(enum) { flag: bool, opt: Opt };
        \\fn count(o: Opt) u32 {
        \\    var n: u32 = 0;
        \\    for (o.sel) |s| n += switch (s) { .a => |v| v, .b => |b| b.x + @as(u32, @intCast(b.y.len)) };
        \\    return n;
        \\}
        \\fn total(u: U) u32 { return switch (u) { .flag => |f| @intFromBool(f), .opt => |o| count(o) }; }
        \\export fn start() u32 {
        \\    return total(.{ .opt = .{ .sel = &.{ .{ .a = 30 }, .{ .b = .{ .x = 8, .y = "abc" } } } } }) + total(.{ .flag = true });
        \\}
    , "start", 42);
}

test "reflection visits slices of inline unions and records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { sel: []const union(enum) { a: u32, b: u8 }, rows: []const struct { x: u32 } };
        \\const Sum = struct {
        \\    total: u32 = 0,
        \\    fn write(self: *Sum, v: anytype) error{Bad}!void {
        \\        switch (@typeInfo(@TypeOf(v))) {
        \\            .int => { if (v == 99) return error.Bad; self.total += v; },
        \\            .pointer => for (v) |x| try self.write(x),
        \\            .@"struct" => |info| inline for (info.field_names, info.field_types) |name, F| {
        \\                if (@typeInfo(F) == .optional) continue;
        \\                try self.write(@field(v, name));
        \\            },
        \\            .@"union" => switch (v) { inline else => |p| try self.write(p) },
        \\            else => comptime unreachable,
        \\        }
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var s: Sum = .{};
        \\    s.write(S{ .sel = &.{ .{ .a = 20 }, .{ .b = 10 } }, .rows = &.{ .{ .x = 5 }, .{ .x = 7 } } }) catch return 1;
        \\    return s.total;
        \\}
    , "start", 42);
}

test "reflection visits an optional slice of enums" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum(u32) { old = 1, unused = 5 };
        \\const S = struct { tags: ?[]const Tag = null, n: u32 };
        \\const Sum = struct {
        \\    total: u32 = 0,
        \\    fn write(self: *Sum, v: anytype) error{Bad}!void {
        \\        const T = @TypeOf(v);
        \\        switch (@typeInfo(T)) {
        \\            .int => { if (v == 99) return error.Bad; self.total += v; },
        \\            .@"enum" => try self.write(@backingInt(v)),
        \\            .optional => if (v) |p| try self.write(p),
        \\            .pointer => for (v) |x| try self.write(x),
        \\            .@"struct" => |info| inline for (info.field_names) |name| try self.write(@field(v, name)),
        \\            else => comptime unreachable,
        \\        }
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var s: Sum = .{};
        \\    s.write(S{ .tags = &.{ .old, .unused }, .n = 36 }) catch return 1;
        \\    return s.total;
        \\}
    , "start", 42);
}

test "reflection visits an optional slice of inline unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { sel: ?[]const union(enum) { a: u32, b: u8 } = null, n: u32 };
        \\const Sum = struct {
        \\    total: u32 = 0,
        \\    fn write(self: *Sum, v: anytype) error{Bad}!void {
        \\        switch (@typeInfo(@TypeOf(v))) {
        \\            .int => { if (v == 99) return error.Bad; self.total += v; },
        \\            .optional => if (v) |p| try self.write(p),
        \\            .pointer => for (v) |x| try self.write(x),
        \\            .@"struct" => |info| inline for (info.field_names, info.field_types) |name, F| {
        \\                var emit = true; if (@typeInfo(F) == .optional) { if (@field(v, name) == null) emit = false; }
        \\                if (emit) try self.write(@field(v, name));
        \\            },
        \\            .@"union" => switch (v) { inline else => |p| try self.write(p) },
        \\            else => comptime unreachable,
        \\        }
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var s: Sum = .{};
        \\    s.write(S{ .sel = &.{ .{ .a = 20 }, .{ .b = 10 } }, .n = 5 }) catch return 1;
        \\    s.write(S{ .n = 7 }) catch return 2;
        \\    return s.total;
        \\}
    , "start", 42);
}

test "an optional field names a file slice alias of unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u32, b: u8 };
        \\const Sel = []const U;
        \\const S = struct { sel: ?Sel = null, n: u32 };
        \\const Sum = struct {
        \\    total: u32 = 0,
        \\    fn write(self: *Sum, v: anytype) error{Bad}!void {
        \\        switch (@typeInfo(@TypeOf(v))) {
        \\            .int => { if (v == 99) return error.Bad; self.total += v; },
        \\            .optional => if (v) |p| try self.write(p),
        \\            .pointer => for (v) |x| try self.write(x),
        \\            .@"struct" => |info| inline for (info.field_names, info.field_types) |name, F| {
        \\                var emit = true; if (@typeInfo(F) == .optional) { if (@field(v, name) == null) emit = false; }
        \\                if (emit) try self.write(@field(v, name));
        \\            },
        \\            .@"union" => switch (v) { inline else => |p| try self.write(p) },
        \\            else => comptime unreachable,
        \\        }
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var s: Sum = .{};
        \\    s.write(S{ .sel = &.{ .{ .a = 20 }, .{ .b = 10 } }, .n = 5 }) catch return 1;
        \\    s.write(S{ .n = 7 }) catch return 2;
        \\    return s.total;
        \\}
    , "start", 42);
}

test "an optional field names a file slice alias of records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = struct { a: u32, const x = 1; };
        \\const Sel = []const U;
        \\const S = struct { sel: ?Sel = null, n: u32 };
        \\const Sum = struct {
        \\    total: u32 = 0,
        \\    fn write(self: *Sum, v: anytype) error{Bad}!void {
        \\        switch (@typeInfo(@TypeOf(v))) {
        \\            .int => { if (v == 99) return error.Bad; self.total += v; },
        \\            .optional => if (v) |p| try self.write(p),
        \\            .pointer => for (v) |x| try self.write(x),
        \\            .@"struct" => |info| inline for (info.field_names, info.field_types) |name, F| {
        \\                var emit = true; if (@typeInfo(F) == .optional) { if (@field(v, name) == null) emit = false; }
        \\                if (emit) try self.write(@field(v, name));
        \\            },
        \\            .@"union" => switch (v) { inline else => |p| try self.write(p) },
        \\            else => comptime unreachable,
        \\        }
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var s: Sum = .{};
        \\    s.write(S{ .sel = &.{ .{ .a = 20 }, .{ .a = 10 } }, .n = 5 }) catch return 1;
        \\    s.write(S{ .n = 7 }) catch return 2;
        \\    return s.total;
        \\}
    , "start", 42);
}

test "type factories store slices of records and optional scalars in columns" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Edit = struct { n: u32, text: []const u8 };
        \\const Note = struct { label: []const u8, flag: ?bool = null };
        \\fn Columns(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        values: [*]u8,
        \\        len: usize = 0,
        \\        fn Field(comptime name: []const u8) type {
        \\            return @FieldType(T, name);
        \\        }
        \\        fn items(self: Self, comptime name: []const u8) []Field(name) {
        \\            const many: [*]Field(name) = @ptrCast(@alignCast(self.values));
        \\            return many[0..self.len];
        \\        }
        \\    };
        \\}
        \\fn Map(comptime V: type) type {
        \\    return struct {
        \\        const Row = struct { value: V };
        \\        columns: Columns(Row),
        \\        fn put(self: *@This(), value: V) void {
        \\            self.columns.len += 1;
        \\            self.columns.items("value")[self.columns.len - 1] = value;
        \\        }
        \\        fn last(self: *const @This()) *V {
        \\            return &self.columns.items("value")[self.columns.len - 1];
        \\        }
        \\    };
        \\}
        \\var storage: [8]u64 = undefined;
        \\fn bytes() [*]u8 {
        \\    return @ptrCast(&storage);
        \\}
        \\export fn start() u8 {
        \\    var edits: Map([]const Edit) = .{ .columns = .{ .values = bytes() } };
        \\    edits.put(&.{ .{ .n = 30, .text = "x" }, .{ .n = 5, .text = "yz" } });
        \\    var sum: usize = 0;
        \\    for (edits.last().*) |edit| sum += edit.n + edit.text.len;
        \\    if (sum != 38) unreachable;
        \\    var notes: Map(Note) = .{ .columns = .{ .values = bytes() } };
        \\    notes.put(.{ .label = "abc", .flag = true });
        \\    const note = notes.last();
        \\    return @intCast(sum + note.label.len + @intFromBool(note.flag.?));
        \\}
    , "start", 42);
}

test "type switches select a default arm for optional nested records and unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Range = struct { a: u32, b: u32 };
        \\const ns = struct {
        \\    const Ranges = struct { ranges: []const Range, word: ?[]const u8 = null };
        \\    const Choice = union(enum) { range: Range, flag: bool };
        \\};
        \\fn count(value: anytype) u32 {
        \\    switch (@TypeOf(value)) {
        \\        ?ns.Ranges => return if (value) |v| @intCast(v.ranges.len) else 0,
        \\        ?ns.Choice => return if (value) |v| switch (v) { .range => |r| r.b, .flag => 1 } else 0,
        \\        else => return 7,
        \\    }
        \\}
        \\fn Response(comptime Result: type) type {
        \\    return struct {
        \\        body: union(enum) { result: Result, failure: u32 },
        \\        fn sum(self: @This()) u32 {
        \\            var n: u32 = 0;
        \\            switch (self.body) {
        \\                inline else => |value| switch (@TypeOf(value)) {
        \\                    void, ?void => n += 100,
        \\                    else => n += count(value),
        \\                },
        \\            }
        \\            return n;
        \\        }
        \\    };
        \\}
        \\fn send(comptime Result: type, result: Result) u32 {
        \\    const r: Response(Result) = .{ .body = .{ .result = result } };
        \\    return r.sum();
        \\}
        \\export fn start() u8 {
        \\    const ranges: ?ns.Ranges = .{ .ranges = &.{.{ .a = 1, .b = 2 }} };
        \\    return @intCast(send(?ns.Ranges, ranges) + send(?ns.Choice, .{ .range = .{ .a = 1, .b = 41 } }));
        \\}
    , "start", 42);
}

test "an optional tagged union chooses both fields of a tuple destructure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Status = enum { disabled, allowed, expected };
        \\const Options = struct { resolve: ?bool = null };
        \\const Provider = union(enum) { bool: bool, options: Options };
        \\fn check(symbol: ?Provider) u32 {
        \\    const a: Status, const b: Status = if (symbol) |sym| switch (sym) {
        \\        .bool => |v| .{
        \\            if (v) .expected else .disabled,
        \\            .disabled,
        \\        },
        \\        .options => |options| .{
        \\            .expected,
        \\            if (options.resolve orelse false) .expected else .disabled,
        \\        },
        \\    } else .{ .disabled, .disabled };
        \\    return @as(u32, @backingInt(a)) * 10 + @backingInt(b);
        \\}
        \\export fn start() u8 {
        \\    if (check(null) != 0) return 1;
        \\    if (check(.{ .bool = true }) != 20) return 2;
        \\    if (check(.{ .bool = false }) != 0) return 3;
        \\    if (check(.{ .options = .{} }) != 20) return 4;
        \\    if (check(.{ .options = .{ .resolve = true } }) != 22) return 5;
        \\    return 42;
        \\}
    , "start", 42);
}

test "an inline loop keeps string literals comptime beside runtime values" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Status = enum { disabled, allowed, expected };
        \\const Handler = struct {
        \\    field: u32,
        \\    pub fn open() void {}
        \\    pub fn close() void {}
        \\};
        \\fn check(comptime H: type, first: bool) u32 {
        \\    const open: Status = if (first) .expected else .disabled;
        \\    const close: Status = if (first) .allowed else .expected;
        \\    const missing: Status = if (first) .disabled else .allowed;
        \\    var n: u32 = 0;
        \\    inline for ([_][]const u8{ "open", "close", "missing" }, [_]Status{ open, close, missing }) |name, status| {
        \\        n *= 10;
        \\        switch (status) {
        \\            .disabled => {
        \\                if (@hasDecl(H, name) or @hasField(H, name)) n += 1;
        \\            },
        \\            .allowed => n += 2,
        \\            .expected => {
        \\                if (!@hasDecl(H, name) and !@hasField(H, name)) n += 3 else n += 4;
        \\            },
        \\        }
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    if (check(Handler, true) != 420) return 1;
        \\    if (check(Handler, false) != 142) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a tuple argument carries container, optional and slice types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Rec = struct { a: u32, s: []const u8 = "" };
        \\const U = union(enum) { rec: Rec, flag: bool };
        \\const E = enum { a, b };
        \\fn describe(value: anytype) usize {
        \\    return if (@TypeOf(value) == type) @typeName(value).len else value;
        \\}
        \\fn sum(args: anytype) usize {
        \\    return describe(args[0]) * args[1];
        \\}
        \\fn show(comptime T: type, n: usize) usize {
        \\    return sum(.{ T, n });
        \\}
        \\export fn start() u8 {
        \\    inline for (.{ Rec, U, E, ?Rec, ?U, ?E, []const Rec, ?[]const Rec, ?[]const U, u32 }) |T| {
        \\        if (show(T, 2) != 2 * @typeName(T).len) return 1;
        \\    }
        \\    return 42;
        \\}
    , "start", 42);
}

test "an if inside a prong chooses both fields of a tuple destructure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Status = enum { disabled, allowed, expected };
        \\const Hint = union(enum) { bool: bool, options: struct { resolve: ?bool = null }, registration: struct { x: u32, resolve: ?bool = null } };
        \\fn hints(provider: ?Hint) u32 {
        \\    const a: Status, const b: Status = if (provider) |hint| switch (hint) {
        \\        .bool => |v| if (v) .{ .expected, .expected } else .{ .disabled, .disabled },
        \\        inline .options, .registration => |options| .{
        \\            .expected,
        \\            if (options.resolve orelse false) .expected else .disabled,
        \\        },
        \\    } else .{ .disabled, .disabled };
        \\    return @as(u32, @backingInt(a)) * 10 + @backingInt(b);
        \\}
        \\export fn start() u8 {
        \\    if (hints(.{ .bool = true }) != 22) return 1;
        \\    if (hints(.{ .registration = .{ .x = 1 } }) != 20) return 2;
        \\    return if (hints(.{ .options = .{ .resolve = true } }) == 22) 42 else 0;
        \\}
    , "start", 42);
}

test "chained and nested ifs choose every field of a tuple assignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(n: u32, nested: bool) u32 {
        \\    var a: u32 = 9;
        \\    var b: u32 = 9;
        \\    a, b = if (nested) (if (n == 0) .{ 1, 2 } else .{ 3, 4 }) else if (n == 0) .{ 5, 6 } else if (n == 1) .{ 7, 8 } else .{ 0, 1 };
        \\    return a * 10 + b;
        \\}
        \\export fn start() u32 {
        \\    if (pick(0, true) != 12 or pick(1, true) != 34) return 1;
        \\    if (pick(0, false) != 56 or pick(1, false) != 78) return 2;
        \\    return pick(2, false) + 41;
        \\}
    , "start", 42);
}

test "reflected slices keep the identity of their record element" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const ns = struct { const P = struct { a: u8 }; };
        \\const Q = struct { a: u8 };
        \\const Alias = ns.P;
        \\const U = union(enum) { q: []const Q, p: []const ns.P, alias: []const Alias, mutable: []Q };
        \\fn Row(comptime T: type) type { return struct { value: T }; }
        \\fn Value(comptime T: type) type { return @FieldType(T, "value"); }
        \\export fn start() u32 {
        \\    const types = @typeInfo(U).@"union".field_types;
        \\    if (types[0] != []const Q or types[1] != types[2]) return 1;
        \\    if (types[0] == types[1] or types[0] == types[3]) return 2;
        \\    if (Value(Row([]const Q)) != types[0] or Value(Row([]Q)) == types[0]) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "nested optional switches store variables through one tuple assignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Status = enum { disabled, allowed, expected };
        \\const Provider = union(enum) { bool: bool, delta: struct { delta: ?bool = null } };
        \\const Tokens = struct { full: ?Provider = null };
        \\fn tokens(options: Tokens) u8 {
        \\    var full: Status = .disabled;
        \\    var delta: Status = .allowed;
        \\    full, delta = if (options.full) |f| switch (f) {
        \\        .bool => |b| .{ if (b) .expected else .disabled, .disabled },
        \\        .delta => |o| .{ .expected, if (o.delta orelse false) .expected else .disabled },
        \\    } else .{ .disabled, .disabled };
        \\    return @as(u8, @backingInt(full)) * 10 + @backingInt(delta);
        \\}
        \\export fn start() u8 {
        \\    return tokens(.{ .full = .{ .delta = .{ .delta = true } } }) + tokens(.{ .full = .{ .bool = true } });
        \\}
    , "start", 42);
}

test "a comptime config member ends the analysis of an exit past a tuple label" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Config = struct { force: bool = false, mac: bool = false };
        \\const Sys = struct { comptime config: Config = .{ .force = true }, map: *const u32 };
        \\fn never(comptime S: type, s: *S) error{Bad}!u32 {
        \\    if (S == Sys) @compileError("analyzed");
        \\    return s.map.*;
        \\}
        \\fn path(comptime S: type, s: *S, k: u32) error{Bad}!u32 {
        \\    fallback: {
        \\        if (s.config.force and k != 1) break :fallback;
        \\        const env: u32, var owned: bool = opt: {
        \\            if (k == 1 and s.map.* == 8) break :opt .{ k, false };
        \\            if (s.config.force) break :fallback;
        \\            break :opt .{ try never(S, s), true };
        \\        };
        \\        if (owned) {
        \\            owned = false;
        \\            return env + 1;
        \\        }
        \\        return env;
        \\    }
        \\    return 10;
        \\}
        \\export fn start() u8 {
        \\    const e: u32 = 9;
        \\    var s: Sys = .{ .map = &e };
        \\    const a = path(Sys, &s, 1) catch return 1;
        \\    const f: u32 = 8;
        \\    s = .{ .map = &f };
        \\    const b = path(Sys, &s, 1) catch return 2;
        \\    const c = path(Sys, &s, 2) catch return 3;
        \\    return @intCast(a * 3 + b * 2 + c);
        \\}
    , "start", 42);
}

test "a comptime config member skips a whole tuple block" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Config = struct { force: bool = false };
        \\const On = struct { comptime config: Config = .{ .force = true }, n: u32 };
        \\const Off = struct { comptime config: Config = .{}, n: u32 };
        \\fn path(comptime S: type, s: *S, k: u32) u32 {
        \\    fallback: {
        \\        const env: u32, const owned: bool = opt: {
        \\            if (s.config.force) break :fallback;
        \\            break :opt .{ k, true };
        \\        };
        \\        return if (owned) env else 3;
        \\    }
        \\    return 30 + s.n;
        \\}
        \\export fn start() u8 {
        \\    var on: On = .{ .n = 2 };
        \\    var off: Off = .{ .n = 1 };
        \\    return @intCast(path(On, &on, 5) + path(Off, &off, 10));
        \\}
    , "start", 42);
}

test "a conditional default copies the selected constant record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Rec = struct { a: u32, b: u8 = 4 };
        \\const presets = struct {
        \\    const wide: Rec = .{ .a = 30 };
        \\    const narrow: Rec = .{ .a = 7, .b = 1 };
        \\};
        \\const Holder = struct {
        \\    r: Rec = if (@sizeOf(usize) == 8) presets.wide else presets.narrow,
        \\    n: u32,
        \\};
        \\var g: Holder = .{ .n = 8 };
        \\export fn start() u8 {
        \\    const h: Holder = .{ .n = 0 };
        \\    if (h.r.a != 30 or h.r.b != 4) return 1;
        \\    return @intCast(g.r.a + g.r.b + g.n);
        \\}
    , "start", 42);
}

test "breaks and returns leave a tuple initializer for an enclosing label" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var freed: u32 = 0;
        \\fn look(n: u32) error{ Canceled, Missing }!?u32 {
        \\    if (n == 1) return error.Canceled;
        \\    if (n == 2) return error.Missing;
        \\    return if (n == 3) null else n;
        \\}
        \\fn path(n: u32, user: bool) error{Canceled}!u32 {
        \\    fallback: {
        \\        const env: u32, var owned: bool = opt: {
        \\            if (n > 9) break :opt .{ n, false };
        \\            if (!user) break :fallback;
        \\            const env = look(n) catch |err| switch (err) {
        \\                error.Canceled => |e| return e,
        \\                else => break :fallback,
        \\            } orelse break :fallback;
        \\            break :opt .{ env, true };
        \\        };
        \\        defer if (owned) {
        \\            freed += 1;
        \\        };
        \\        if (env == 5) {
        \\            owned = false;
        \\            return 50;
        \\        }
        \\        return env;
        \\    }
        \\    return 100;
        \\}
        \\fn code(n: u32, user: bool) u32 {
        \\    return path(n, user) catch 7;
        \\}
        \\export fn start() u8 {
        \\    const sum = code(4, true) + code(1, true) + code(2, true);
        \\    return if (sum == 111 and freed == 1) 42 else 1;
        \\}
    , "start", 42);
}

test "a captured catch breaks out of the label around its guard" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var log: u32 = 0;
        \\fn trace(n: u32) error{ Bad, Worse }!void {
        \\    if (n == 1) return error.Bad;
        \\    if (n == 2) return error.Worse;
        \\    log = log * 10 + 7;
        \\}
        \\fn run(n: u32, v: u32) u32 {
        \\    log = 0;
        \\    blk: {
        \\        if (v != 15) {
        \\            trace(n) catch |err| {
        \\                log += if (err == error.Bad) 3 else 4;
        \\                break :blk;
        \\            };
        \\        }
        \\        log = log * 10 + 5;
        \\    }
        \\    return log * 10 + 6;
        \\}
        \\export fn start() u8 {
        \\    if (run(0, 16) != 756 or run(1, 16) != 36 or run(2, 16) != 46) return 1;
        \\    return if (run(1, 15) == 56) 42 else 2;
        \\}
    , "start", 42);
}

test "a returned record keeps the address of a constant literal" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Cfg = struct {
        \\    a: u32,
        \\    name: []const u8,
        \\    in: *const In,
        \\    add: *const fn (u32) u32,
        \\    const In = struct { k: u32 };
        \\};
        \\const Holder = struct {
        \\    c: *const Cfg,
        \\    n: u32,
        \\    fn init(n: u32) Holder {
        \\        return .{ .c = &.{ .a = 30, .name = "xyz", .in = &.{ .k = 4 }, .add = next }, .n = n };
        \\    }
        \\};
        \\fn next(n: u32) u32 {
        \\    return n + 1;
        \\}
        \\fn clobber(n: u32) u32 {
        \\    var a: [8]u32 = undefined;
        \\    for (&a) |*p| p.* = n;
        \\    return a[n];
        \\}
        \\export fn start() u8 {
        \\    const h: Holder = .init(1);
        \\    if (clobber(7) != 7) return 1;
        \\    return @intCast(h.c.a + h.c.name.len + h.c.in.k + h.c.add(3) + h.n);
        \\}
    , "start", 42);
}

test "a constructor's callback table outlives its frame" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Table = struct {
        \\    v: *const Fns,
        \\    const Fns = struct { get: *const fn (t: *Table) u32 };
        \\    const Impl = struct {
        \\        base: Table,
        \\        n: u32,
        \\        fn init(n: u32) Impl {
        \\            return .{ .base = .{ .v = &.{ .get = &Impl.get } }, .n = n };
        \\        }
        \\        fn get(t: *Table) u32 {
        \\            const s: *Impl = @fieldParentPtr("base", t);
        \\            return s.n;
        \\        }
        \\    };
        \\};
        \\fn clobber(n: u32) u32 {
        \\    var a: [8]u32 = undefined;
        \\    for (&a) |*p| p.* = n;
        \\    return a[n];
        \\}
        \\export fn start() u8 {
        \\    var s: Table.Impl = .init(42);
        \\    if (clobber(7) != 7) return 1;
        \\    return @intCast(s.base.v.get(&s.base));
        \\}
    , "start", 42);
}

test "a type inside a field's union keeps its own methods" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Err = struct {
        \\    tag: union(enum) {
        \\        token: u32,
        \\        const Tag = @This();
        \\        const View = struct {
        \\            n: u32,
        \\            fn get(v: Tag.View) u32 {
        \\                return v.n + 2;
        \\            }
        \\        };
        \\        fn view(t: Tag) Tag.View {
        \\            return .{ .n = t.token };
        \\        }
        \\    },
        \\};
        \\const View = struct {
        \\    n: u32,
        \\    fn get(v: View) u32 {
        \\        return v.n * 10;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const e: Err = .{ .tag = .{ .token = 10 } };
        \\    const v: View = .{ .n = 3 };
        \\    return @intCast(e.tag.view().get() + v.get());
        \\}
    , "start", 42);
}

test "a comptime table pairs names with factory selected callbacks" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn inc(x: u8) u8 { return x + 1; }
        \\fn twice(x: u8) u8 { return x * 2; }
        \\fn op(comptime T: type) type { return *const fn (T) u8; }
        \\inline fn sum(comptime T: type) u8 { comptime {
        \\    var rows: [2]struct { []const u8, op(T) } = undefined;
        \\    rows[0] = .{ "inc", inc };
        \\    rows[1] = .{ "twice", twice };
        \\    var n: u8 = 0;
        \\    for (rows) |r| n += r[1](10) + @as(u8, @intCast(r[0].len));
        \\    return n;
        \\} }
        \\export fn start() u8 { return sum(u8) + 3; }
    , "start", 42);
}

test "a declared tuple stores a runtime callback" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn inc(x: u8) u8 { return x + 1; }
        \\fn twice(x: u8) u8 { return x * 2; }
        \\fn run(f: *const fn (u8) u8) u8 {
        \\    const r: struct { *const fn (u8) u8, u8 } = .{ f, 20 };
        \\    return r[0](r[1]);
        \\}
        \\export fn start() u8 { return run(twice) + run(inc) - 19; }
    , "start", 42);
}

test "comptime calls agree on a nested union type's identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct {
        \\    const Params = union(enum) { ok, other };
        \\    const Other = union(enum) { ok, other };
        \\};
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\fn size(comptime T: type) usize { comptime check(T == R.Params); return @sizeOf(T); }
        \\fn differ(comptime T: type) usize { return if (T == R.Params) 1 else 2; }
        \\inline fn get(comptime T: type) usize { comptime { return size(T) + differ(R.Other); } }
        \\export fn start() usize { return get(R.Params) + 39; }
    , "start", 42);
}

test "a comptime optional record lookup reads a frozen constructor table" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: u32 };
        \\const Table = struct {
        \\    rows: []const Row,
        \\    fn init(rows: []const Row) Table { return .{ .rows = rows }; }
        \\    fn get(t: Table, i: usize) ?Row {
        \\        if (i >= t.rows.len) return null;
        \\        return t.rows[i];
        \\    }
        \\    fn number(t: Table, i: usize) ?usize {
        \\        if (i >= t.rows.len) return null;
        \\        return t.rows[i].n;
        \\    }
        \\};
        \\const a: Table = .init(&.{ .{ .n = 21 }, .{ .n = 42 } });
        \\fn select(i: usize) u32 {
        \\    switch (i) { a.number(1).? => return 42, else => return 0 }
        \\}
        \\export fn start() u32 {
        \\    const row = comptime a.get(1).?;
        \\    if ((comptime a.number(0).?) != 21) return 1;
        \\    return select(row.n);
        \\}
    , "start", 42);
}

test "a switch label expands an inline lookup on a frozen value receiver" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { label: []const u8 };
        \\const Item = struct {
        \\    rows: []const Row,
        \\    inline fn index(self: Item, name: []const u8) usize {
        \\        inline for (self.rows, 0..) |row, i| {
        \\            if (row.label.ptr == name.ptr) return i;
        \\        }
        \\        @compileError("missing");
        \\    }
        \\    fn init(rows: []const Row) Item { return .{ .rows = rows }; }
        \\};
        \\const item: Item = .init(&.{ .{ .label = "a" }, .{ .label = "b" } });
        \\fn read(i: usize) u8 {
        \\    switch (i) { item.index("b") => return 42, else => return 0 }
        \\}
        \\export fn start() u8 { return read(1); }
    , "start", 42);
}

test "a frozen table skips undefined rows and preserves optional strings" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        rows: [3]T,
        \\        pub fn get(self: @This(), i: usize) T { return self.rows[i]; }
        \\    };
        \\}
        \\const Item = struct { name: ?[]const u8 };
        \\const all = blk: {
        \\    var table: Table(Item) = undefined;
        \\    table.rows[1] = .{ .name = null };
        \\    table.rows[2] = .{ .name = "xy" };
        \\    break :blk table;
        \\};
        \\export fn start() u8 {
        \\    if (all.get(1).name != null) return 1;
        \\    return all.get(2).name.?[1];
        \\}
    , "start", 121);
}

test "a fallible slice return owns a literal record with optional text" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { label: []const u8, desc: []const u8, value: ?[]const u8 = null, kind: enum { a, b } = .a };
        \\fn get(empty: bool) error{NoSpace}![]const Item {
        \\    return if (empty) &.{} else &.{.{ .label = "a", .desc = "bc", .value = "xyz", .kind = .a }};
        \\}
        \\export fn start() u8 {
        \\    const items = get(false) catch unreachable;
        \\    return items[0].value.?[1];
        \\}
    , "start", 121);
}

test "a frozen receiver keeps enum slices from imported rows" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Item = @import("item.zig");
        \\const Table = struct {
        \\    rows: [2]Item,
        \\    pub fn init() Table { return .{ .rows = .{ .{ .desc = "ab", .content = .other }, @import("val.zig").val } }; }
        \\    pub fn get(self: Table) Item { return self.rows[1]; }
        \\};
        \\const all: Table = .init();
        \\export fn start() u8 { return @intFromEnum(all.get().content.simple.items[0]); }
        },
        .{ .path = "item.zig", .bytes =
        \\content: union(enum) { simple: Simple, other },
        \\desc: []const u8,
        \\const K = enum { a, b };
        \\const Simple = struct { items: []const K = &.{} };
        },
        .{ .path = "val.zig", .bytes =
        \\const Item = @import("item.zig");
        \\pub const val: Item = .{ .desc = "ok", .content = .{ .simple = .{ .items = &.{ .b, .a } } } };
        },
    }, "start", 1);
}

test "a frozen receiver keeps strings in its array of records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { desc: []const u8 };
        \\const Table = struct {
        \\    rows: [2]Item,
        \\    pub fn init() Table { return .{ .rows = .{ .{ .desc = "ab" }, .{ .desc = "bz" } } }; }
        \\    pub fn get(self: Table) Item { return self.rows[1]; }
        \\};
        \\const all: Table = .init();
        \\export fn start() u8 { return all.get().desc[1]; }
    , "start", 122);
}

test "a constant initializer copies record and union fields from a typed sibling" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Model = struct { n: u32, text: []const u8 };
        \\const Content = union(enum) { simple: Model, other };
        \\const Element = struct { model: Model, content: Content, desc: []const u8 };
        \\const del: Element = .{ .model = .{ .n = 42, .text = "abc" }, .content = .other, .desc = "delete" };
        \\const ins: Element = .{ .model = del.model, .content = del.content, .desc = "insert" };
        \\export fn start() u32 {
        \\    const e = ins;
        \\    if (e.content != .other) return 1;
        \\    if (e.model.text[1] != 'b') return 2;
        \\    return e.model.n;
        \\}
    , "start", 42);
}

test "a constant union payload owns an anonymous enum slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum { a, b, c };
        \\const Simple = struct { extra: []const Tag = &.{} };
        \\const Content = union(enum) { simple: Simple, other };
        \\const Element = struct { content: Content };
        \\const canvas: Element = .{ .content = .{ .simple = .{ .extra = &.{ .a, .c, .b } } } };
        \\export fn start() u8 {
        \\    const e = canvas;
        \\    if (e.content.simple.extra[1] != .c) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "comptime projects a tagged field from an unwrapped method result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct {
        \\    text: []const u8,
        \\    inline fn count(self: *const Item) usize { return comptime self.text.len; }
        \\};
        \\const Rule = union(enum) { list: Item, other: void };
        \\const Attr = struct { rule: Rule };
        \\const Table = struct {
        \\    len: u32,
        \\    fn get(t: Table, name: []const u8) ?Attr {
        \\        if (name.len != t.len) return null;
        \\        return .{.rule=.{.list=.{.text="a*z"}}};
        \\    }
        \\};
        \\const attrs = Table{.len=4};
        \\export fn start() u8 {
        \\    const rule = comptime attrs.get("kind").?.rule;
        \\    if (rule.list.count() != 3) return 1;
        \\    const model = comptime attrs.get("kind").?;
        \\    return model.rule.list.text[1];
        \\}
    , "start", 42);
}

test "a block supplies a slice-bearing union payload in a constructor argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn plus(n: u8) u8 { return n + 1; }
        \\fn twice(n: u8) u8 { return n * 2; }
        \\const Item = struct { n: u8, cb: *const fn(u8) u8 };
        \\const List = struct {
        \\    const Extra = union(enum) { none, cb: *const fn(u8) u8 };
        \\    extra: Extra,
        \\    data: []const Item,
        \\    inline fn init(extra: Extra, data: []const Item) List {
        \\        if (data.len == 0) unreachable;
        \\        for (data) |v| { if (v.n == 0) unreachable; }
        \\        return .{ .extra = extra, .data = data };
        \\    }
        \\};
        \\const Rule = union(enum) { list: List, none };
        \\const Row = struct { rule: Rule };
        \\const Set = struct {
        \\    rows: []const Row,
        \\    fn init(rows: []const Row) Set { return .{ .rows = rows }; }
        \\};
        \\const common = struct {
        \\    pub const target: Row = .{ .rule = .{ .list = .init(.{ .cb = twice }, &.{
        \\        .{ .n = 20, .cb = plus }, .{ .n = 9, .cb = twice },
        \\    }) } };
        \\};
        \\const a: Set = .init(&.{ .{ .rule = .{ .list = blk: {
        \\    const target = common.target.rule.list;
        \\    break :blk .init(target.extra, target.data[0..target.data.len-1]);
        \\} } } });
        \\export fn start() u8 {
        \\    return a.rows[0].rule.list.extra.cb(a.rows[0].rule.list.data[0].cb(a.rows[0].rule.list.data[0].n));
        \\}
    , "start", 42);
}

test "a factory array relocates named records from reified pointer fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Args(comptime K: type, comptime V: type, comptime default: ?V) type {
        \\    _ = default;
        \\    return @Struct(.auto, null, @typeInfo(K).@"enum".field_names, &@splat(V), &@splat(.{}));
        \\}
        \\const Row = struct { label: []const u8, cb: *const fn(u8) u8 };
        \\fn plus(n: u8) u8 { return n + 1; }
        \\fn twice(n: u8) u8 { return n * 2; }
        \\const Item = struct {
        \\    rows: []const Row,
        \\    inline fn index(self: Item, name: []const u8) usize {
        \\        inline for (self.rows, 0..) |row, i| {
        \\            if (row.label.ptr == name.ptr) return i;
        \\        }
        \\        @compileError("missing");
        \\    }
        \\    fn init(rows: []const Row) Item { return .{ .rows = rows }; }
        \\};
        \\const a: Item = .init(&.{ .{ .label = "a", .cb = twice }, .{ .label = "b", .cb = plus } });
        \\const b: *const Item = &.{ .rows = &.{.{ .label = "b", .cb = twice }} };
        \\fn Table(comptime K: type, comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Value = T;
        \\        values: [2]Value,
        \\        fn init(args: Args(K, Value, null)) Self {
        \\            var self: Self = undefined;
        \\            self.values[0] = args.x;
        \\            self.values[1] = args.y;
        \\            return self;
        \\        }
        \\        fn get(self: Self, i: usize) Value { return self.values[i]; }
        \\    };
        \\}
        \\const Kind = enum { x, y };
        \\const all: Table(Kind, *const Item) = .init(.{ .x = &a, .y = b });
        \\export fn start() u8 {
        \\    const item = comptime all.get(0);
        \\    const n = comptime item.index("b");
        \\    return item.rows[n].cb(39) + all.get(1).rows[0].cb(1);
        \\}
    , "start", 42);
}

test "a factory's nested many pointer and empty array share a callback element" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        entries: *const Entries = &empty,
        \\        const Entries = struct { values: [*]const T, len: u32 };
        \\        const values = [0]T{};
        \\        const empty = Entries{ .values = &values, .len = 0 };
        \\    };
        \\}
        \\fn F(comptime T: type) type { return *const fn(u8) error{Bad}!T; }
        \\inline fn fill(comptime T: type) Table(F(T)) { comptime { return Table(F(T)){}; } }
        \\export fn start() u8 { const m = fill(u8); return if (m.entries.len == 0) 42 else 1; }
    , "start", 42);
}

test "nested comptime tuple captures rebind each callback to the inner graph" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { v: u8, w: u8 };
        \\fn F(comptime T: type) type { return *const fn(u8) error{Bad}!T; }
        \\inline fn check(comptime rows: anytype) u8 {
        \\    comptime { return (rows[1][1](42) catch unreachable).w; }
        \\}
        \\inline fn fill(comptime T: type) u8 {
        \\    comptime {
        \\        const fields = @typeInfo(T).@"union".field_names;
        \\        var rows: [2]struct { []const u8, F(T) } = undefined;
        \\        for (fields, 0..) |name, i| {
        \\            const f = struct { fn parse(x: u8) !T { return @unionInit(T, name, x); } }.parse;
        \\            rows[i] = .{ name, f };
        \\        }
        \\        return check(rows);
        \\    }
        \\}
        \\export fn start() u8 { return fill(U); }
    , "start", 42);
}

test "a swapped callback array escapes comptime with function relocations" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn swap(comptime T: type, a: *T, b: *T) void {
        \\    const tmp = a.*;
        \\    a.* = b.*;
        \\    b.* = tmp;
        \\}
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        entries: [*]const T,
        \\        const Self = @This();
        \\        inline fn make() Self {
        \\            comptime {
        \\                var items: [2]T = undefined;
        \\                items[0] = other;
        \\                items[1] = read;
        \\                swap(T, &items[0], &items[1]);
        \\                const copy = items;
        \\                return .{ .entries = &copy };
        \\            }
        \\        }
        \\    };
        \\}
        \\fn F(comptime T: type) type { return *const fn(u8) error{Bad}!T; }
        \\fn read(x: u8) error{Bad}!u8 { return x; }
        \\fn other(_: u8) error{Bad}!u8 { return error.Bad; }
        \\inline fn fill(comptime T: type) Table(F(T)) { comptime { return .make(); } }
        \\export fn start() u8 { const m = fill(u8); const f = m.entries[0]; return f(42) catch 1; }
    , "start", 42);
}

test "a returned callback table retains its union capture across evaluations" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { value: u8 };
        \\fn F(comptime T: type) type { return *const fn(u8) error{Bad}!T; }
        \\fn Table(comptime V: type) type {
        \\    return struct {
        \\        entries: [*]const V,
        \\        const Self = @This();
        \\        inline fn make(comptime T: type) Self {
        \\            comptime {
        \\                var items: [1]V = undefined;
        \\                items[0] = struct { fn read(x: u8) !T { return .{ .value = x }; } }.read;
        \\                const copy = items;
        \\                return .{ .entries = &copy };
        \\            }
        \\        }
        \\        fn get(self: Self, i: usize) ?V { if (i != 0) return null; return self.entries[i]; }
        \\    };
        \\}
        \\inline fn fill(comptime T: type) Table(F(T)) { comptime { return .make(T); } }
        \\export fn start() u8 {
        \\    const m = fill(U);
        \\    if (m.get(1) != null) return 3;
        \\    const f = fill(U).get(0) orelse return 2;
        \\    return (f(42) catch return 1).value;
        \\}
    , "start", 42);
}

test "a comptime result type query does not charge the caller's runtime prefix" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn build(comptime Sig: type) struct { n: u8 } {
        \\    var n: u8 = 0;
        \\    inline for (@typeInfo(Sig).@"fn".param_types) |_| n += 1;
        \\    return .{ .n = n };
        \\}
        \\fn check(x: u8) u8 {
        \\    @setEvalBranchQuota(100000);
        \\    var y = x;
        \\    inline for (0..900) |_| {
        \\        inline for (0..45) |_| y +%= 1;
        \\    }
        \\    const s = comptime build(fn (u8, u8) void);
        \\    if (s.n != 2) @compileError("wrong parameter count");
        \\    return y +% s.n;
        \\}
        \\export fn start() u8 { return check(244); }
    , "start");
}

test "an inline receiver finds a pooled literal in frozen rows" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { name: []const u8 };
        \\const Box = struct {
        \\    list: []const Row,
        \\    fn init(items: []const Row) Box { return .{ .list = items }; }
        \\    inline fn idx(b: Box, name: []const u8) u32 {
        \\        inline for (b.list, 0..) |r, i| {
        \\            if (r.name.ptr == name.ptr) return i;
        \\        }
        \\        @compileError("missing");
        \\    }
        \\};
        \\const a: Box = .init(&.{ .{ .name = "abc" }, .{ .name = "foo" } });
        \\export fn start() u32 { return a.idx("foo") + 41; }
    , "start", 42);
}

test "a constructor freezes inline child rows with more than 64 KiB of strings" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Row = struct { label: []const u8, value: ?[]const u8 = null };
        \\const List = struct { rows: []const Row };
        \\const Item = struct { rule: union(enum) { none, list: List } };
        \\const Box = struct {
        \\    items: []const Item,
        \\    fn init(items: []const Item) Box { return .{ .items = items }; }
        \\};
        \\const a: Box = .init(&.{.{ .rule = .{ .list = .{ .rows = &.{
        \\    .{ .label = "
    ;
    const tail =
        \\" }, .{ .label = "*" },
        \\} } } }});
        \\export fn start() u8 { return a.items[0].rule.list.rows[1].label[0]; }
    ;
    try tests.checkSource(&s, head ++ "abc" ++ tail, "start", 42);
    // The large image exceeds the replay harness's fixed memory.
    const label: [65536]u8 = @splat('a');
    try tests.checkCompileOnly(&s, head ++ label ++ tail, "start");
}

test "two inline constructors retain their factory's nested pointer default" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Make(comptime T: type) type {
        \\    return struct {
        \\        data: *const Data = &empty,
        \\        const Data = struct { n: T };
        \\        const empty = Data{ .n = 21 };
        \\        inline fn init() @This() { comptime { return @This(){}; } }
        \\    };
        \\}
        \\const List = struct { map: Make(u32) };
        \\const Box = struct {
        \\    items: []const List,
        \\    fn init(items: []const List) Box { return .{ .items = items }; }
        \\};
        \\const a: Box = .init(&.{
        \\    .{ .map = blk: { break :blk .init(); } },
        \\    .{ .map = blk: { break :blk .init(); } },
        \\});
        \\export fn start() u32 { return a.items[0].map.data.n + a.items[1].map.data.n; }
    , "start", 42);
}

test "a constructor sizes and fills a tuple array before passing it by value" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { name: []const u8 };
        \\inline fn read(comptime rows: anytype) u32 {
        \\    comptime {
        \\        if (rows.len == 0) return 0;
        \\        return rows[1][0][1] + rows[1][1];
        \\    }
        \\}
        \\const Set = struct {
        \\    n: u32,
        \\    fn init(list: []const Entry) Set {
        \\        var rows: [list.len]struct { []const u8, u32 } = undefined;
        \\        for (list, &rows, 0..) |entry, *row, i| row.* = .{ entry.name, @intCast(i) };
        \\        return .{ .n = read(rows) };
        \\    }
        \\};
        \\const set: Set = .init(&.{ .{ .name = "ab" }, .{ .name = "cd" } });
        \\export fn start() u32 { return set.n; }
    , "start", 101);
}

test "a named union arm keeps both its rows and a nested constructor's sealed array" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Map = struct {
        \\    vals: [*]const u32,
        \\    inline fn init() Map {
        \\        comptime {
        \\            var a: [2]u32 = undefined;
        \\            a[0] = 12;
        \\            a[1] = 40;
        \\            const final = a;
        \\            return .{ .vals = &final };
        \\        }
        \\    }
        \\};
        \\const Row = struct { n: u8 };
        \\fn addend() u8 { return 3; }
        \\const List = struct { rows: []const Row, map: Map, callback: *const fn () u8 };
        \\const Item = struct { rule: union(enum) { plain, list: List }, desc: []const u8 };
        \\const Catalog = struct {
        \\    pub const item: Item = .{ .rule = .{ .list = .{ .callback = addend, .map = .init(), .rows = &.{.{ .n = 2 }} } }, .desc = "abc" };
        \\};
        \\const Box = struct {
        \\    items: []const Item,
        \\    fn init(items: []const Item) Box { return .{ .items = items }; }
        \\};
        \\const box: Box = .init(&.{Catalog.item});
        \\fn pick(v: Item) u32 { return v.rule.list.map.vals[1] + v.rule.list.rows[0].n; }
        \\export fn start() u32 { return pick(box.items[0]) + box.items[0].rule.list.callback(); }
    , "start", 45);
}

test "a nested comptime block captures a pointer to a typed tuple array" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn read(comptime rows: anytype) u32 {
        \\    comptime {
        \\        if (rows.len != 2) return 0;
        \\        return rows[0][0][1] + rows[1][1];
        \\    }
        \\}
        \\const result: u32 = read(&[_]struct { []const u8, u32 }{ .{ "a!", 1 }, .{ "bar", 9 } });
        \\export fn start() u32 { return result; }
    , "start", 42);
}

test "sealed values retain nested rows and both optional string states" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Arg = struct { name: []const u8, doc: ?[]const u8 };
        \\const Info = struct { args: []const Arg };
        \\fn Table(comptime V: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        values: [*]const V,
        \\        inline fn make(comptime rows: anytype) Self {
        \\            comptime {
        \\                var vals: [rows.len]V = undefined;
        \\                for (rows, 0..) |row, i| vals[i] = row.@"1";
        \\                const final = vals;
        \\                return .{ .values = &final };
        \\            }
        \\        }
        \\    };
        \\}
        \\const table: Table(Info) = .make(&[_]struct { []const u8, Info }{
        \\    .{ "a", .{ .args = &.{} } },
        \\    .{ "long", .{ .args = &.{ .{ .name = "abc", .doc = null }, .{ .name = "def", .doc = "*" } } } },
        \\});
        \\export fn start() u8 {
        \\    const args = table.values[1].args;
        \\    if (args[0].doc != null) return 1;
        \\    return (args[1].doc orelse return 2)[0];
        \\}
    , "start", 42);
}

test "a nested comptime block captures the appended tuple rows" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { label: []const u8 };
        \\inline fn read(comptime rows: anytype) u32 {
        \\    comptime {
        \\        if (rows.len == 0) return 0;
        \\        return rows[0][0][2] + rows[1][1];
        \\    }
        \\}
        \\fn make() u32 {
        \\    const items: []const Item = &.{ .{ .label = "abc" }, .{ .label = "ab" } };
        \\    var rows: []const struct { []const u8, u32 } = &.{};
        \\    for (items, 0..) |item, i| rows = rows ++ .{.{ item.label, @as(u32, @intCast(i)) }};
        \\    return read(rows);
        \\}
        \\const result: u32 = make();
        \\export fn start() u32 { return result; }
    , "start", 100);
}

test "comptime tuple concatenation retains the first slice and the last index" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Result = struct { n: u32 };
        \\const Item = struct { label: []const u8 };
        \\inline fn make(items: []const Item) Result {
        \\    var rows: []const struct { []const u8, u32 } = &.{};
        \\    for (items, 0..) |item, i| rows = rows ++ .{.{ item.label, @as(u32, @intCast(i)) }};
        \\    return .{ .n = rows[0][0][2] + rows[1][1] };
        \\}
        \\const result: Result = make(&.{ .{ .label = "abc" }, .{ .label = "ab" } });
        \\export fn start() u32 { return result.n; }
    , "start", 100);
}

test "a subscript reads a slice field of an imported constructed record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("data.zig");
        \\fn get(i: u32) u8 { return api.global.list[i].n; }
        \\export fn start() u8 { return get(1); }
        },
        .{ .path = "data.zig", .bytes =
        \\const Row = struct { n: u8 };
        \\const Box = struct {
        \\    list: []const Row,
        \\    fn init(items: []const Row) Box { return .{ .list = items }; }
        \\};
        \\pub const global: Box = .init(&.{ .{ .n = 7 }, .{ .n = 42 } });
        },
    }, "start", 42);
}

test "an imported receiver keeps the rows passed to its constructor" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Table = @import("table.zig").Table;
        \\const a: Table = .init(&.{ .{ .n = 2 }, .{ .n = 42 } });
        \\export fn start() u8 {
        \\    var buf: [a.list.len]u8 = undefined;
        \\    @memset(&buf, a.get());
        \\    return buf[1];
        \\}
    ;
    const table =
        \\const Row = struct { n: u8 };
        \\pub const Table = struct {
        \\    list: []const Row,
        \\    pub fn init(list: []const Row) Table { return .{ .list = list }; }
        \\    pub fn get(a: Table) u8 { return a.list[
    ;
    inline for (.{ "1", "0" }, .{ 42, 2 }) |index, expected| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "table.zig", .bytes = table ++ index ++ "].n; } };" },
        }, "start", expected);
    }
}

test "a named union snapshots the active callback record without reading inactive slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Item = struct {
        \\    content: union(enum) {
        \\        simple: struct { bytes: []const u8 },
        \\        custom: struct { f: *const fn () u8 },
        \\    },
        \\};
        \\fn get() u8 { return 42; }
        \\fn other() u8 { return 7; }
        \\fn pick(i: Item) u8 { return i.content.custom.f(); }
        \\export fn start() u8 { return pick(item); }
    ;
    try tests.checkSource(&s, root ++ "const item: Item = .{ .content = .{ .custom = .{ .f = get } } };", "start", 42);
    try tests.checkSource(&s, root ++ "const item: Item = .{ .content = .{ .custom = .{ .f = other } } };", "start", 7);
}

test "callbacks capture each reflected field name separately" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { v: u8, w: u8 };
        \\fn F(comptime T: type) type { const E = error{Bad}; return *const fn(u8) E!T; }
        \\inline fn fill(comptime T: type) void {
        \\    comptime {
        \\        const fields = @typeInfo(T).@"union".field_names;
        \\        var rows: [2]struct { []const u8, F(T) } = undefined;
        \\        for (fields, 0..) |name, i| {
        \\            const f = struct { fn parse(x: u8) !T { return @unionInit(T, name, x); } }.parse;
        \\            rows[i] = .{ name, f };
        \\        }
        \\        if ((rows[0][1](17) catch unreachable).v != 17) @compileError("first");
        \\        if ((rows[1][1](42) catch unreachable).w != 42) @compileError("second");
        \\    }
        \\}
        \\export fn start() u8 { fill(U); return 42; }
    , "start", 42);
}

test "a local callback returns a captured tagged union through an error union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Other = struct { k: u8 };
        \\const U = union(enum) { v: u8, other: Other };
        \\fn F(comptime T: type) type { const E = error{Bad}; return *const fn(u8) E!T; }
        \\inline fn fill(comptime T: type) void {
        \\    comptime {
        \\        var rows: [1]struct { []const u8, F(T) } = undefined;
        \\        const f = struct { fn parse(x: u8) error{Bad}!T { return .{ .v = x }; } }.parse;
        \\        rows[0] = .{ "foo", f };
        \\        if ((rows[0][1](42) catch unreachable).v != 42) @compileError("wrong payload");
        \\    }
        \\}
        \\export fn start() u8 { fill(U); return 42; }
    , "start", 42);
}

test "comptime tuple arrays retain a checked callback with a computed type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn F(comptime T: type) type { const E = error{Bad}; return *const fn(u8) E!T; }
        \\fn read(x: u8) error{Bad}!u8 { return x; }
        \\export fn start() u8 {
        \\    comptime {
        \\        var rows: [1]struct { []const u8, F(u8) } = undefined;
        \\        rows[0] = .{ "foo", read };
        \\        if ((rows[0][1](42) catch 1) != 42) @compileError("wrong callback");
        \\    }
        \\    return 42;
        \\}
    , "start", 42);
}

test "comptime loop continue and a local method's parameter stay in the wrapper" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    comptime {
        \\        var n: u8 = 0;
        \\        for (0..4) |i| {
        \\            if (i == 2) continue;
        \\            const F = struct { fn inc(x: u8) u8 { return x + 14; } };
        \\            _ = F;
        \\            n += 14;
        \\        }
        \\        if (n != 42) @compileError("wrong iteration count");
        \\    }
        \\    return 42;
        \\}
    , "start", 42);
}

test "a named comptime record preserves enum literal fields and imported defaults" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const api = @import("cfg.zig");
        \\export fn start() u8 { return api.pick(config); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "const config: api.Config = .{ .name = .foo };" },
        .{ .path = "cfg.zig", .bytes =
        \\pub const Config = struct { name: @EnumLiteral(), other: @EnumLiteral() = .bar };
        \\pub fn pick(comptime cfg: Config) u8 { return if (cfg.name == .foo and cfg.other == .bar) 42 else 5; }
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ "const config: api.Config = .{ .name = .bar };";
    try tests.checkFiles(&s, &files, "start", 5);
}

test "a comptime record slice mixes literals with rows returned by calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { name: @EnumLiteral() };
        \\fn make() Item { return .{ .name = .bar }; }
        \\const Config = struct { items: []const Item = &.{}, T: type };
        \\const config: Config = .{ .T = u8, .items = &.{ .{ .name = .foo }, make() } };
        \\fn pick(comptime cfg: Config) u8 { return if (cfg.items[1].name == .bar) 42 else 5; }
        \\export fn start() u8 { return pick(config); }
    , "start", 42);
}

test "chained comptime methods snapshot the receiver and argument returned by calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Text = struct {
        \\    s: []const u8,
        \\    fn cat(comptime a: Text, comptime b: Text) Text { return .{ .s = a.s ++ b.s }; }
        \\};
        \\fn raw(comptime s: []const u8) Text { return .{ .s = s }; }
        \\fn message(comptime T: type) Text {
        \\    const result: Text = switch (@typeInfo(T)) {
        \\        .bool => raw("z"),
        \\        else => raw("a").cat(raw("b")).cat(raw("c")),
        \\    };
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    const t = comptime message(u8);
        \\    return if (t.s.len == 3 and t.s[1] == 'b' and t.s[2] == 'c') 42 else 0;
        \\}
    , "start", 42);
}

test "concatenated comptime rows relocate nested and sibling strings" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Label = struct { s: []const u8 = "" };
        \\const Row = struct { help: []const u8, label: Label = .{} };
        \\fn rows() []const Row {
        \\    var r: []const Row = &.{};
        \\    r = r ++ [_]Row{.{ .label = .{ .s = "hi" }, .help = "xyz" }};
        \\    return r ++ [_]Row{ .{ .help = "long" }, .{ .label = .{ .s = "xy" }, .help = "uvw" } };
        \\}
        \\fn count(comptime a: []const Row) u8 {
        \\    var n: u8 = 0;
        \\    inline for (a) |row| {
        \\        if (row.label.s.len == 0) continue;
        \\        n += 21;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    const a = comptime rows() ++ [_]Row{.{ .help = "last" }};
        \\    if (a.len != 4 or a[3].help[1] != 'a') return 2;
        \\    if (a[2].label.s[0] != 'x' or a[2].help[1] != 'v') return 1;
        \\    if (a[0].label.s[1] != 'i' or a[0].help[2] != 'z') return 0;
        \\    return count(a);
        \\}
    , "start", 42);
}

test "explicit comptime tag names require a known tag in the caller" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(comptime scope: @EnumLiteral()) u8 {
        \\    const name: []const u8 = comptime @tagName(scope);
        \\    return @intCast(name.len);
        \\}
        \\export fn start() u8 { return 10 * size(.ping) + size(.io); }
    , "start", 42);
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\const E = enum { a, long };
        \\fn size(scope: E) u8 {
        \\    const name: []const u8 = comptime @tagName(scope);
        \\    return @intCast(name.len);
        \\}
        \\export fn start() u8 { return size(.a); }
    , "start"));
}

test "factory conditional field selects a void default through a named field query" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const key = "extra";
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        x: u8 = 42,
        \\        y: if (@hasField(T, key)) u64 else void = if (@hasField(T, key)) 1 else {},
        \\    };
        \\}
        \\const A = struct { other: u8 };
        \\export fn start() u8 { const b = Box(A){}; return b.x; }
    , "start", 42);
}

test "inline for reports a compile error only on exhaustion" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn count(comptime n: usize) u8 {
        \\    var x: u8 = 0;
        \\    inline for (0..3) |i| {
        \\        if (i == n) break;
        \\        x += 21;
        \\    } else { @compileError("missing index"); }
        \\    return x;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { return count(2); }", "start", 42);
    try testing.expectError(error.ComptimeError, s.begin(source ++ "export fn start() u8 { return count(3); }", "start"));
}

test "reflected default pointers distinguish absent defaults from null and enum defaults" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { one, two };
        \\const Options = struct { a: Kind = .two, b: Kind, c: ?u8 = null };
        \\fn mask(comptime T: type) u8 {
        \\    var result: u8 = 0;
        \\    inline for (@typeInfo(T).@"struct".field_attrs) |attr| {
        \\        result = result * 2 + @as(u8, @intFromBool(attr.default_value_ptr != null));
        \\    }
        \\    return result;
        \\}
        \\export fn start() u8 { return comptime mask(Options); }
    , "start", 5);
}

test "an interpreted guard can continue an inline loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn skip(i: usize) bool { return i == 1; }
        \\fn count() u8 {
        \\    var n: u8 = 0;
        \\    inline for (0..4) |i| {
        \\        if (skip(i)) { continue; }
        \\        n += @intCast(i + 1);
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return comptime count(); }
    , "start", 8);
}

test "generic array results retain slice descriptors at runtime and freeze comptime strings" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { label: []u8 };
        \\fn wrap(comptime n: usize, bytes: []u8) [n]Row { return .{ .{ .label = bytes } }; }
        \\export fn start() u8 {
        \\    var buf = [_]u8{3, 9};
        \\    const rows = wrap(1, &buf);
        \\    rows[0].label[1] = 42;
        \\    return buf[1];
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\const Row = struct { label: []const u8 };
        \\fn fill(comptime n: usize) [n]Row { return .{ .{ .label = "left" }, .{ .label = "right" } }; }
        \\fn Box(comptime n: usize) type { return struct { items: [n]Row = fill(n) }; }
        \\export fn start() u8 {
        \\    const b = Box(2){};
        \\    return b.items[1].label[1] - b.items[0].label[1];
        \\}
    , "start", 4);
}

test "a computed result length can precede a named array element" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: u8 };
        \\fn width(comptime T: type) usize { return @sizeOf(T); }
        \\fn fill(comptime T: type) [width(T)]Row { return .{ .{ .n = 13 }, .{ .n = 29 } }; }
        \\fn Box(comptime T: type) type {
        \\    return struct { items: [width(T)]Row = fill(T) };
        \\}
        \\export fn start() u8 {
        \\    const b = Box(u16){};
        \\    return b.items[0].n + b.items[1].n;
        \\}
    , "start", 42);
}

test "factory array defaults copy a checked call result into each instance" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn fill(comptime n: usize) [n]u8 { return @splat(7); }
        \\fn Box(comptime n: usize) type {
        \\    return struct { items: [n]u8 =
    ;
    try tests.checkSource(&s, head ++
        \\fill(n) }; }
        \\export fn start() u8 {
        \\    var a = Box(3){};
        \\    const b = Box(3){};
        \\    a.items[2] = 35;
        \\    return a.items[2] + b.items[2];
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\fill(n+1) }; }
        \\export fn start() u8 { return @sizeOf(Box(42)); }
    , "start"));
    try tests.checkSource(&s,
        \\const Row = struct { n: u8 };
        \\fn fill(comptime n: usize) [n]Row { return .{ .{ .n = 13 }, .{ .n = 29 } }; }
        \\fn Box(comptime n: usize) type {
        \\    return struct { items: [n]Row = fill(n) };
        \\}
        \\export fn start() u8 {
        \\    const b = Box(2){};
        \\    return b.items[0].n + b.items[1].n;
        \\}
    , "start", 42);
}

test "factory field dimension calls use the captured type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn width(comptime T: type) usize { return @sizeOf(T) + 2; }
        \\fn Box(comptime T: type) type {
        \\    return struct { items: [width(T)]u8 };
        \\}
        \\export fn start() u8 { return @sizeOf(Box(u64)) + @sizeOf(Box(u8)); }
    , "start", 13);
}

test "a comptime record argument freezes a computed optional string" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { name: ?[]const u8 = null, flag: bool = true };
        \\fn get() []const u8 { return "*xyz"; }
        \\fn parse(comptime options: Options) u8 { return options.name.?[0]; }
        \\export fn start() u8 { return parse(.{ .name = get() }); }
    , "start", 42);
}

test "a comptime optional string field forwards both present and absent values" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { name: ?[]const u8 = null, flag: bool = true };
        \\fn get() []const u8 { return "*xyz"; }
        \\fn use(comptime name: ?[]const u8) u8 { return if (name) |n| n[0] else 7; }
        \\fn parse(comptime options: Options) u8 { return use(options.name); }
        \\export fn start() u8 { return parse(.{ .name = get() }) + parse(.{}); }
    , "start", 49);
}

test "a frozen tagged array relocates only active string payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { skip, use: []const u8 };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Table = struct { slots: [*]const T };
        \\        const empty = [0]T{};
        \\        const blank = Table{ .slots = &empty };
        \\        table: *const Table = &blank,
        \\        pub inline fn init() @This() {
        \\            comptime {
        \\                var self = @This(){};
        \\                var slots: [2]T = undefined;
        \\                slots[0] = .{ .skip = {} };
        \\                slots[1] = .{ .use = "a*" };
        \\                const saved = slots;
        \\                self.table = &.{ .slots = &saved };
        \\                return self;
        \\            }
        \\        }
        \\    };
        \\}
        \\const box: Box(Item) = .init();
        \\export fn start() u8 { return box.table.slots[1].use[1]; }
    , "start", 42);
}

test "a conditional type can select a generic function or void" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn add(v: anytype) u8 { return v + 1; }
        \\fn apply(comptime enabled: bool) u8 {
        \\    const f: if (enabled) fn (anytype) u8 else void = if (enabled) add else {};
        \\    return if (enabled) f(@as(u8, 41)) else 0;
        \\}
        \\export fn start() u8 { return apply(true) + apply(false); }
    , "start", 42);
}

test "a nested namespace reads the specialized fields of @This" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 { return lib.P.from.bits() + 26; }
        },
        .{ .path = "lib.zig", .bytes =
        \\fn From(comptime Owner: type) type {
        \\    const Field: type = @FieldType(Owner, "x");
        \\    return struct { pub fn bits() u8 { return @bitSizeOf(Field); } };
        \\}
        \\fn Pair(comptime T: type) type {
        \\    return extern struct {
        \\        pub const from = From(@This());
        \\        x: T align(1), y: T align(1),
        \\    };
        \\}
        \\pub const P = Pair(u16);
        },
    }, "start", 42);
}

test "an optional callback takes the inferred record pointer type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const C = struct { n: u8 };
        \\fn read(c: *C) u8 { return c.n; }
        \\fn apply(c: anytype, comptime f: ?fn (@TypeOf(c)) u8) u8 {
        \\    return f.?(c);
        \\}
        \\export fn start() u8 { var c = C{ .n = 42 }; return apply(&c, read); }
    , "start", 42);
}

test "independent anonymous block initializers release their lowering graphs" {
    var s = Session.init(gpa);
    defer s.deinit();
    // Each block stays within its quota. The three together exceed 1024 lowerings.
    try tests.checkSource(&s,
        \\fn load(x: *const usize, _: usize) usize { return x.*; }
        \\fn run(seed: usize) usize {
        \\    var x = seed;
        \\    for (0..350) |n| x = load(&x, n);
        \\    return x;
        \\}
        \\const a = blk: { break :blk .{ .x = run(12) }; };
        \\const b = blk: { break :blk .{ .x = run(13) }; };
        \\const c = blk: { break :blk .{ .x = run(17) }; };
        \\export fn start() usize { return a.x + b.x + c.x; }
    , "start", 42);
}

test "a reflected null slice default is present across comptime expressions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { a: ?[]const u8, b: ?[]const u8 = null };
        \\fn check(comptime T: type) u8 {
        \\    const info = @typeInfo(T).@"struct";
        \\    const Field = @FieldType(T, "b");
        \\    const missing = info.field_attrs[0];
        \\    const present = info.field_attrs[1];
        \\    if (comptime missing.defaultValue(Field)) |_| return 1;
        \\    if (comptime present.defaultValue(Field)) |v| {
        \\        if (comptime v == null) return 42;
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u8 { return check(Row); }
    , "start", 42);
}

test "a comptime type field preserves an optional slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { a: u8, b: ?[]const u8 = null };
        \\const Info = struct { ty: type };
        \\fn info(comptime T: type) Info { return .{ .ty = @typeInfo(T).@"struct".field_types[1] }; }
        \\fn check(comptime T: type) u8 {
        \\    const x = comptime info(T);
        \\    return if (x.ty == ?[]const u8) 42 else 0;
        \\}
        \\export fn start() u8 { return check(Row); }
    , "start", 42);
}

test "a frozen union capture binds a typed comptime argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u8) { first = 3, last = 45 };
        \\const Inner = union(enum) { empty, kind: Kind };
        \\const Choice = union(enum) { empty, nested: Inner, T: type };
        \\const Row = struct { choice: Choice };
        \\fn make(comptime c: Choice) Row { return Row{ .choice = c }; }
        \\const Table = struct { pub const rows = .{ .x = make(.{ .nested = .{ .kind = .last } }) }; };
        \\fn tag(comptime v: Inner, n: u8) u8 {
        \\    switch (comptime v) {
        \\        .kind => |k| return @backingInt(k) - n,
        \\        else => return 1,
        \\    }
        \\}
        \\fn read(comptime T: type, comptime name: []const u8, n: u8) u8 {
        \\    const row: Row = @field(T.rows, name);
        \\    switch (comptime row.choice) {
        \\        .nested => |inner| return tag(inner, n),
        \\        else => return 0,
        \\    }
        \\}
        \\export fn start() u8 { return read(Table, "x", 3); }
    , "start", 42);
}

test "comptime complement uses the width of a runtime operand's type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn flip(x: anytype) @TypeOf(x) {
        \\    return x ^ (comptime ~@as(@TypeOf(x), 0));
        \\}
        \\export fn start() u8 {
        \\    if (flip(@as(u32, 1)) != 0xfffffffe) return 1;
        \\    if (flip(@as(u64, 3)) != 0xfffffffffffffffc) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "comptime unwrap reads the presence and payload of a frozen field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Choice = union(enum) { a: void, T: type };
        \\const Row = struct { number: ?u32, kind: Choice };
        \\fn make(comptime n: ?u32) Row { return Row{ .number = n, .kind = .a }; }
        \\const Table = struct { pub const rows = .{ .x = make(42), .y = make(0) }; };
        \\fn read(comptime T: type, comptime name: []const u8) u32 {
        \\    const row: Row = @field(T.rows, name);
        \\    const n = comptime row.number.?;
        \\    return n;
        \\}
        \\export fn start() u32 { return read(Table, "x") - read(Table, "y"); }
    , "start", 42);
}

test "typed comptime field selection keeps the imported row identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("row.zig");
        \\const T = struct { pub const rows = .{ .x = lib.make(5), .y = lib.make(37) }; };
        \\fn sum(comptime Table: type) u32 {
        \\    const rows = Table.rows;
        \\    var n: u32 = 0;
        \\    inline for (@typeInfo(@TypeOf(rows)).@"struct".field_names) |name| {
        \\        const row: lib.Row = comptime @field(rows, name);
        \\        n += row.number;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u32 { return sum(T); }
        },
        .{ .path = "row.zig", .bytes =
        \\pub const Row = struct { number: u32, kind: union(enum) { a: void, T: type } };
        \\pub fn make(comptime n: u32) Row { return Row{ .number = n, .kind = .a }; }
        },
    }, "start", 42);
}

test "imported comptime constructor preserves nested union discriminants" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\const Table = struct { pub const rows = .{
        \\    .x = lib.make(.{ .nested = .{ .kind = .low } }),
        \\    .y = lib.make(.{ .nested = .{ .kind = .high } }),
        \\    .z = lib.make(.{ .nested = .none }),
        \\}; };
        \\export fn start() u8 { return lib.read(Table, "y") - lib.read(Table, "x") + lib.read(Table, "z"); }
        },
        .{ .path = "lib.zig", .bytes =
        \\pub const Choice = union(enum) {
        \\    none: void, nested: Inner, T: type,
        \\    pub const Kind = enum(u8) { low = 3, high = 45 };
        \\    pub const Inner = union(enum) { none: void, kind: Kind };
        \\};
        \\pub const Row = struct { choice: Choice };
        \\pub fn make(comptime choice: Choice) Row { return Row{ .choice = choice }; }
        \\pub fn read(comptime T: type, comptime name: []const u8) u8 {
        \\    const row: Row = @field(T.rows, name);
        \\    switch (comptime row.choice) {
        \\        .nested => |inner| switch (comptime inner) {
        \\            .kind => |k| return @backingInt(k),
        \\            else => return 1,
        \\        },
        \\        else => return 0,
        \\    }
        \\}
        },
    }, "start", 43);
}

test "a comptime method accepts a frozen record with a tagged field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Choice = union(enum) {
        \\    other: void, n: u8, T: type,
        \\    fn get(comptime self: Choice) u8 {
        \\        switch (comptime self) {
        \\            .n => |n| return n,
        \\            else => return 0,
        \\        }
        \\    }
        \\};
        \\const Row = struct {
        \\    choice: Choice,
        \\    fn answer(comptime self: Row) u8 { return self.choice.get(); }
        \\};
        \\fn make(comptime choice: Choice) Row { return Row{ .choice = choice }; }
        \\const Table = struct { const rows = .{ .x = make(.{ .n = 42 }) }; };
        \\fn read(comptime T: type, comptime name: []const u8) u8 {
        \\    const row: Row = @field(T.rows, name);
        \\    return row.answer();
        \\}
        \\export fn start() u8 { return read(Table, "x"); }
    , "start", 42);
}

test "comptime switch captures a union from a record parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u8) { low = 3, high = 40 };
        \\const Choice = union(enum) { other: void, kind: Kind, T: type };
        \\const Row = struct { choice: Choice };
        \\fn make(comptime choice: Choice) Row { return Row{ .choice = choice }; }
        \\const Table = struct { const rows = .{ .x = make(.{ .kind = .high }) }; };
        \\fn add(comptime row: Row, n: u8) u8 {
        \\    switch (comptime row.choice) {
        \\        .kind => |k| return n + @backingInt(k),
        \\        else => @compileError("wrong arm"),
        \\    }
        \\}
        \\fn read(comptime T: type, comptime name: []const u8, n: u8) u8 {
        \\    const row: Row = @field(T.rows, name);
        \\    return add(row, n) + add(@field(T.rows, name), n + 1);
        \\}
        \\export fn start() u8 { return read(Table, "x", 2); }
    , "start", 85);
}

test "selected expression switches on the runtime operand's type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn zero(value: anytype) bool {
        \\    const result = switch (@typeInfo(@TypeOf(value))) {
        \\        .optional => value == null,
        \\        else => switch (@TypeOf(value)) {
        \\            bool => value == false,
        \\            u32, i32 => value == 0,
        \\            []const u8 => value.len == 0,
        \\            else => false,
        \\        },
        \\    };
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    const empty: []const u8 = "";
        \\    return if (zero(@as(u32, 0)) and !zero(true) and zero(empty)) 42 else 1;
        \\}
    , "start", 42);
}

test "frozen nested field passes a comptime argument at its own offset" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = struct { first: u8 = 3, enabled: bool = true };
        \\const Row = struct { n: u32, flags: Flags = .{} };
        \\fn make(comptime n: u32) Row { return Row{ .n = n }; }
        \\const Table = struct { const rows = .{ .x = make(0) }; };
        \\fn add(comptime yes: bool, n: u8) u8 { return if (yes) n + 2 else n; }
        \\fn read(comptime T: type, comptime name: []const u8, n: u8) u8 {
        \\    const row: Row = @field(T.rows, name);
        \\    return add(row.flags.enabled, n);
        \\}
        \\export fn start() u8 { return read(Table, "x", 40); }
    , "start", 42);
}

test "named member record stays constant across a runtime function binding" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: u8 };
        \\fn make(comptime n: u8) Row { return Row{ .n = n }; }
        \\const Table = struct { const rows = .{ .x = make(5), .y = make(40) }; };
        \\fn add(comptime row: Row, n: u8) u8 { return row.n + n; }
        \\fn read(comptime T: type, comptime name: []const u8, n: u8) u8 {
        \\    const row: Row = @field(T.rows, name);
        \\    return add(row, n);
        \\}
        \\export fn start() u8 { return read(Table, "y", 2); }
    , "start", 42);
}

test "reflected enum default uses its backing integer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct {
        \\    kind: Row.Kind = @fromBackingInt(42),
        \\    const Kind = enum(u8) { low = 3, high = 42 };
        \\};
        \\export fn start() u8 {
        \\    const info = @typeInfo(Row).@"struct";
        \\    if (info.field_attrs[0].defaultValue(info.field_types[0])) |v| return @backingInt(v);
        \\    return 1;
        \\}
    , "start", 42);
}

test "comptime switch projects a union directly from a named member" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { low, high };
        \\const Choice = union(enum) { other: Kind, kind: Kind, T: type };
        \\const Row = struct { choice: Choice };
        \\fn make(comptime choice: Choice) Row { return Row{ .choice = choice }; }
        \\const Table = struct { const rows = .{ .x = make(.{ .kind = .high }) }; };
        \\fn read(comptime T: type, comptime name: []const u8, n: u8) u8 {
        \\    switch (comptime @field(T.rows, name).choice) {
        \\        .kind => return n + 2,
        \\        else => @compileError("wrong arm"),
        \\    }
        \\}
        \\export fn start() u8 { return read(Table, "x", 40); }
    , "start", 42);
}

test "comptime switch selects the frozen tag of a copied member record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { low, high };
        \\const Choice = union(enum) { other: Kind, kind: Kind, T: type };
        \\const Row = struct { choice: Choice };
        \\fn make(comptime choice: Choice) Row { return Row{ .choice = choice }; }
        \\const Table = struct { const rows = .{ .x = make(.{ .kind = .high }) }; };
        \\fn read(comptime T: type, comptime name: []const u8) u8 {
        \\    comptime {
        \\        const row: Row = @field(T.rows, name);
        \\        switch (row.choice) {
        \\            .other => |v| switch (v) { .low => return 1, else => return 2 },
        \\            else => return 42,
        \\        }
        \\    }
        \\}
        \\export fn start() u8 { return comptime read(Table, "x"); }
    , "start", 42);
}

test "comptime switch keeps a locally bound type info payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn width(comptime T: type) u8 {
        \\    const info = @typeInfo(T);
        \\    switch (comptime info) {
        \\        .int => |i| return i.bits,
        \\        else => return 0,
        \\    }
        \\}
        \\export fn start() u8 { return width(u16); }
    , "start", 16);
}

test "typed record binding selects an anonymous member by comptime name" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u8) { low = 3, high = 45 };
        \\const Choice = union(enum) { kind: Kind, T: type };
        \\const Row = struct { choice: Choice };
        \\fn make(comptime choice: Choice) Row { return Row{ .choice = choice }; }
        \\const Table = struct { const rows = .{ .x = make(.{ .kind = .low }), .y = make(.{ .kind = .high }) }; };
        \\fn read(comptime T: type, comptime name: []const u8) u8 {
        \\    const row: Row = @field(T.rows, name);
        \\    return @backingInt(row.choice.kind);
        \\}
        \\export fn start() u8 { return read(Table, "y"); }
    , "start", 45);
}

test "comptime record constructor keeps a union payload beside an inactive type field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u8) { low = 3, high = 45 };
        \\const Choice = union(enum) { kind: Kind, other: void, T: type };
        \\const Row = struct { choice: Choice };
        \\fn make(comptime choice: Choice) Row { return Row{ .choice = choice }; }
        \\fn read() u8 {
        \\    const row = make(.{ .kind = .high });
        \\    return @backingInt(row.choice.kind);
        \\}
        \\export fn start() u8 { return comptime read(); }
    , "start", 45);
}

test "comptime reflection rebuilds a pointer to the same nominal child" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn read(ptr: anytype) u8 {
        \\    const T = comptime @typeInfo(@TypeOf(ptr)).pointer.child;
        \\    if (comptime @TypeOf(ptr) == *T) return ptr.n;
        \\    return 1;
        \\}
        \\export fn start() u8 {
        \\    var item = Item{ .n = 42 };
        \\    return read(&item);
        \\}
    , "start", 42);
}

test "comptime reflection obtains the child type of a runtime pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(ptr: anytype) u8 {
        \\    const T = comptime @typeInfo(@TypeOf(ptr)).pointer.child;
        \\    return @sizeOf(T);
        \\}
        \\export fn start() u8 {
        \\    const n: u16 = 1;
        \\    return read(&n);
        \\}
    , "start", 2);
}

test "comptime reflection counts empty and populated imported member literals" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const rows = @import("rows.zig");
        \\fn count(comptime T: type) u8 {
        \\    comptime {
        \\        var n: u8 = 0;
        \\        for (@typeInfo(@TypeOf(T.fields)).@"struct".field_names) |_| n += 1;
        \\        return n;
        \\    }
        \\}
        \\export fn start() u8 { return comptime count(rows.Pair) - count(rows.Empty); }
        },
        .{ .path = "rows.zig", .bytes =
        \\pub const Pair = struct { pub const fields = .{ .x = true, .y = false }; };
        \\pub const Empty = struct { pub const fields = .{}; };
        },
    }, "start", 2);
}

test "comptime block iterates a captured type slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(comptime seen: []const type) u8 {
        \\    comptime {
        \\        var total: u8 = 0;
        \\        const all = seen ++ &[_]type{u32};
        \\        for (all) |T| total += @sizeOf(T);
        \\        return total;
        \\    }
        \\}
        \\export fn start() u8 { return comptime size(&.{ u16, u64 }); }
    , "start", 14);
}

test "comptime union arguments preserve named enum payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u8) { low = 3, high = 45 };
        \\const Choice = union(enum) { kind: Kind, other: void };
        \\fn read(comptime choice: Choice) u8 { return @backingInt(choice.kind); }
        \\export fn start() u8 {
        \\    return read(.{ .kind = .high }) - read(.{ .kind = .low });
        \\}
    , "start", 42);
}

test "comptime member predicates filter inline field names" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct {
        \\    a: u8, b: u8,
        \\    pub const selected = .{ .b = true };
        \\};
        \\export fn start() u8 {
        \\    const row = Row{ .a = 3, .b = 42 };
        \\    if (comptime @hasField(Row, "selected")) return 1;
        \\    if (comptime !@hasDecl(Row, "selected")) return 2;
        \\    inline for (@typeInfo(Row).@"struct".field_names) |name| {
        \\        if (comptime !@hasField(@TypeOf(Row.selected), name)) continue;
        \\        return @field(row, name);
        \\    }
        \\    return 0;
        \\}
    , "start", 42);
}

test "comptime anonymous struct holds direct and factory functions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn twice(x: u8) u8 { return x * 2; }
        \\fn offset(comptime T: type, comptime n: T) fn (T) T {
        \\    return struct { fn add(x: T) T { return x + n; } }.add;
        \\}
        \\fn use(comptime ops: anytype) u8 { return ops.apply(ops.shift(16)); }
        \\export fn run() u8 {
        \\    const options = comptime .{ .apply = twice, .shift = offset(u8, 5) };
        \\    return use(options);
        \\}
    , "run", 42);
}

test "callback factory captures locals from the selected type info arm" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime T: type) fn (anytype) T {
        \\    switch (@typeInfo(T)) {
        \\        .int => |info| {
        \\            if (info.signedness != .unsigned) @compileError("signed");
        \\            const bits = @bitSizeOf(T);
        \\            return (struct { fn apply(v: anytype) T { return v + bits; } }).apply;
        \\        },
        \\        else => @compileError("wrong type"),
        \\    }
        \\}
        \\export fn start() u8 { const f = make(u8); return f(@as(u8, 34)); }
    , "start", 42);
}

test "a returned method has the same identity across callers only for equal captures" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Choice = enum { a, b };
        \\const Other = enum { a, b };
        \\fn make(comptime T: type) fn(u8) error{Bad}!T {
        \\    return struct { fn parse(x: u8) error{Bad}!T { return if (x == 1) .b else error.Bad; } }.parse;
        \\}
        \\fn Result(comptime ops: anytype) type {
        \\    return struct {
        \\        n: u8,
        \\        fn read(self: @This()) u8 {
        \\            const choice = ops.parse(self.n) catch return 0;
        \\            return if (choice == .b) 42 else 1;
        \\        }
        \\    };
        \\}
        \\const ops1 = .{ .parse = make(Choice) };
        \\const Alias = Result(ops1);
        \\fn read(r: Alias) u8 { return r.read(); }
        \\fn apply(comptime ops: anytype) Result(ops) { return .{ .n = 1 }; }
        \\export fn run() u8 { return read(apply(ops2)); }
        \\const ops2 = .{ .parse = make(
    ;
    try tests.checkSource(&s, source ++ "Choice) };", "run", 42);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "Other) };", "run"));
}

test "result type captures a function table specialized on a local enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime T: type) fn(u8) error{Bad}!T {
        \\    return struct { fn parse(x: u8) error{Bad}!T { return if (x == 1) .b else error.Bad; } }.parse;
        \\}
        \\fn Result(comptime ops: anytype) type {
        \\    return struct {
        \\        n: u8,
        \\        fn read(self: @This()) u8 {
        \\            const choice = ops.parse(self.n) catch return 0;
        \\            return if (choice == .b) 42 else 1;
        \\        }
        \\    };
        \\}
        \\fn apply(comptime ops: anytype) Result(ops) { return .{ .n = 1 }; }
        \\export fn run() u8 {
        \\    const Choice = enum { a, b };
        \\    const ops = comptime .{ .parse = make(Choice) };
        \\    const result = apply(ops);
        \\    return result.read();
        \\}
    , "run", 42);
}

test "inline helpers share a frozen file receiver but materialize their own address" {
    const source =
        \\const T = struct {
        \\    n: u8,
        \\    fn read(t: *const T, x: u8) u8 { return t.n + x; }
        \\};
        \\fn init() T { return .{ .n = 18 }; }
        \\const table = init();
        \\inline fn use(x: u8) u8 { return table.read(x); }
        \\export fn start() u8 { return use(2) + use(4); }
    ;
    try checkLowerings(source, 1, 2);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "comptime calls reuse a frozen table and replay its observations" {
    const source =
        \\const Table = struct {
        \\    keys: [*]const []const u8,
        \\    fn read(self: Table, i: usize) u8 { return self.keys[i][0]; }
        \\};
        \\const table: Table = blk: {
        \\    var tmp: [2][]const u8 = undefined;
        \\    tmp[0] = "!";
        \\    tmp[1] = "\t";
        \\    const keys = tmp;
        \\    break :blk .{ .keys = &keys };
        \\};
        \\fn read(i: usize) u8 { return table.read(i); }
        \\export fn start() u8 { return comptime read(0) + read(1); }
    ;
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session, source, "start", 42);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = Files.empty;
    defer files.releaseExcept(gpa, &.empty);
    const file = try analysisRoot(&files, a, source);
    const start = file.declaration(file.program.decls.getIndex("start").?);
    var evaluation = Comptime.init(gpa, a, a);
    var first = Sema.init(a, a, &files, start, &evaluation);
    _ = try first.analyze(null);
    try testing.expect(!files.observations.error_codes);
    const spent = evaluation.budget.branches.quota - evaluation.budget.branches.left;
    try testing.expect(spent > 0);
    var expected: std.ArrayList(Sema.Target) = .empty;
    try first.orderedTargets(&expected);
    const cache = &evaluation.receiver_tables;
    try testing.expectEqual(1, cache.count());
    // Mark only the saved observation to distinguish reuse from rebuilding.
    var entries = cache.valueIterator();
    entries.next().?.observations.error_codes = true;
    var second = Sema.init(a, a, &files, start, &evaluation);
    _ = try second.analyze(null);
    try testing.expect(files.observations.error_codes);
    try testing.expectEqual(2 * spent, evaluation.budget.branches.quota - evaluation.budget.branches.left);
    var actual: std.ArrayList(Sema.Target) = .empty;
    try second.orderedTargets(&actual);
    try expectVisits(expected.items, actual.items);
    evaluation.budget.branches.left = spent - 1;
    var short = Sema.init(a, a, &files, start, &evaluation);
    try testing.expectError(error.BranchQuotaExceeded, short.analyze(null));
}

test "repeated frozen receivers do not expand every array element per use" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const Table = struct { bytes: [";
    const tail =
        \\]u8,
        \\    tail: u8,
        \\    fn read(t: *const Table, i: usize) u8 { return t.bytes[i] + t.tail; }
        \\};
        \\const table = Table{ .bytes = @splat(17), .tail = 4 };
        \\export fn start() u8 {
        \\    return table.read(0) + table.read(63);
        \\}
    ;
    var work: [2]usize = undefined;
    inline for (&work, .{ "64", "1024" }) |*n, len| {
        try s.begin(head ++ len ++ tail, "start");
        n.* = s.state.building.units.get("start").?.state.ready.values.len;
        s.cancel();
    }
    try testing.expectEqual(work[0], work[1]);
    try tests.checkSource(&s, head ++ "64" ++ tail, "start", 42);
}

test "mutable local copies a comptime file record method result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Point = @import("Point.zig");
        \\export fn start() u8 {
        \\    var position = comptime Point.origin.reflect();
        \\    const other = position;
        \\    position.xy[0] += 10;
        \\    if (other.xy[0] != 13 or Point.origin.xy[0] != 19) return 1;
        \\    return @intCast(position.xy[0] + position.xy[1]);
        \\}
        },
        .{ .path = "Point.zig", .bytes =
        \\const Point = @This();
        \\xy: [2]u64,
        \\pub const origin: Point = .{ .xy = .{ 19, 13 } };
        \\pub fn reflect(p: Point) Point {
        \\    return .{ .xy = .{ p.xy[1], p.xy[0] } };
        \\}
        },
    }, "start", 42);
}

test "comptime record arrays preserve overlapping string views" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Row(comptime T: type) type { return struct { text: []const T }; }
        \\fn make(comptime input: []const u8) [2]Row(u8) {
        \\    return .{ .{ .text = input[2..4] }, .{ .text = input[1..] } };
        \\}
        \\fn read(rows: []const Row(u8)) u8 {
        \\    if (rows[0].text.ptr != rows[1].text.ptr + 1) return 1;
        \\    return rows[0].text[1];
        \\}
        \\export fn start() u8 { return read(&comptime make("abc*e")); }
    , "start", 42);
}

test "comptime slice length guards reuse code but execute writes in call order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn update(items: []u8) void {
        \\    if (items.len == 1) {
        \\        items[0] *= 2;
        \\        return;
        \\    }
        \\    items[0] += items[1];
        \\}
        \\fn compute() u8 {
        \\    var a = [2]u8{ 4, 5 };
        \\    update(a[0..1]);
        \\    update(a[1..2]);
        \\    update(&a);
        \\    update(a[0..1]);
        \\    return a[0];
        \\}
        \\export fn start() u8 { return comptime compute(); }
    , "start", 36);
}

test "comptime guard defers a locally bound diagnostic until the branch executes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn check(value: u8) u8 {
        \\    const msg = "unexpected " ++ @typeName(u8);
        \\    if (value == 0) @compileError(msg);
        \\    return value;
        \\}
        \\export fn run() u8 { return comptime check(n); }
    ;
    try tests.checkSource(&s, source ++ "\nconst n = 37;", "run", 37);
    try testing.expectError(error.ComptimeError, s.begin(source ++ "\nconst n = 0;", "run"));
}

test "nested comptime return reads a tuple slice from the enclosing interpreter frame across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn quota(count: usize) usize { return 1000 + count; }
        \\fn fill(rows: anytype, keys: [][]const u8) void {
        \\    keys[0] = rows[0][0];
        \\}
        \\const Keys = struct { ptr: [*]const []const u8 };
        \\inline fn read(comptime rows: anytype) Keys {
        \\    comptime {
        \\        @setEvalBranchQuota(quota(rows.len));
        \\        var keys: [rows.len][]const u8 = undefined;
        \\        fill(rows, &keys);
        \\        const final = keys;
        \\        const result = Keys{ .ptr = &final };
        \\        return result;
        \\    }
        \\}
        \\fn make() u8 {
        \\    const Pair = struct { []const u8, u8 };
        \\    comptime var rows: [1]Pair = undefined;
        \\    const bytes = [3]u8{ 17, n, 33 };
        \\    rows[0] = .{ &bytes, 2 };
        \\    const result = read(rows);
        \\    return result.ptr[0][1];
        \\}
        \\const Result = struct { ptr: [*]const u8 };
        \\inline fn freeze() Result {
        \\    comptime {
        \\        var work = [2]u8{ 11, 0 };
        \\        work[1] = make();
        \\        const final = work;
        \\        return .{ .ptr = &final };
        \\    }
        \\}
        \\export fn run() u8 { const result = freeze(); return result.ptr[1]; }
    ;
    try tests.checkSource(&s, source ++ "\nconst n = 42;", "run", 42);
    try tests.checkSource(&s, source ++ "\nconst n = 57;", "run", 57);
}

test "file aggregate returns a nested snapshot built from local tuples" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Data = struct { ptr: [*]const u8 };
        \\const Keys = struct { data: *const Data };
        \\fn fill(out: *Keys, src: []const u8, dst: []u8) void {
        \\    _ = out;
        \\    dst[0] = src[1];
        \\}
        \\inline fn freeze(comptime rows: anytype) Keys {
        \\    comptime {
        \\        var result: Keys = undefined;
        \\        var keys: [rows.len]u8 = undefined;
        \\        fill(&result, rows[0][0], &keys);
    ;
    const tail =
        \\        return result;
        \\    }
        \\}
        \\const Result = struct {
        \\    keys: Keys, bias: u8,
        \\    fn get(self: Result) u8 { return self.keys.data.ptr[0] + self.bias; }
        \\};
        \\fn make(comptime input: anytype) Result {
        \\    const Pair = struct { []const u8, u8 };
        \\    comptime var rows: [1]Pair = undefined;
        \\    const bytes = [2]u8{ 17, input.n };
        \\    rows[0] = .{ &bytes, 2 };
        \\    const keys = freeze(rows);
        \\    return Result{ .keys = keys, .bias = 7 };
        \\}
        \\const value = make(.{ .n = 35 });
        \\export fn run() u8 { return value.get(); }
    ;
    try tests.checkSource(&s, head ++ "const final = keys; result.data = &.{ .ptr = &final };" ++ tail, "run", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "result.data = &.{ .ptr = &keys };" ++ tail, "run"));
}

test "comptime variable initializer reads a factory capture" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Factory(comptime n: u8) type {
        \\    return struct {
        \\        fn make() u8 {
        \\            comptime var x = n + 2;
        \\            x += 1;
        \\            return x;
        \\        }
        \\    };
        \\}
        \\export fn run() u8 { return Factory(39).make(); }
    , "run", 42);
}

test "comptime variable keeps a captured constructor result mutable" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct { n: T, fn init() @This() { return .{ .n = 40 }; } };
        \\}
        \\fn Factory(comptime T: type) type {
        \\    const Item = Box(T);
        \\    return struct {
        \\        fn make() u8 {
        \\            comptime var x = Item.init();
        \\            x.n += 2;
        \\            return x.n;
        \\        }
        \\    };
        \\}
        \\fn make() u8 { return Factory(u8).make(); }
        \\export fn run() u8 { return comptime make(); }
    , "run", 42);
}

test "comptime tuple array resolves a local alias with a captured enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum { a, b };
        \\fn Factory(comptime T: type) type {
        \\    return struct {
        \\        fn make() u8 {
        \\            const Pair = struct { []const u8, T };
        \\            comptime var xs: [1]Pair = undefined;
        \\            const bytes = [3]u8{ 17, 22, 33 };
        \\            xs[0] = .{ &bytes, T.b };
        \\            return @intCast(xs[0][0][1] + @backingInt(xs[0][1]));
        \\        }
        \\    };
        \\}
        \\fn make() u8 { return Factory(E).make(); }
        \\export fn run() u8 { return comptime make(); }
    , "run", 23);
}

test "comptime for shares the enclosing evaluation's mutable storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make() u8 {
        \\    comptime var x: u8 = 0;
        \\    comptime for (0..7) |i| { x += @intCast(i); };
        \\    return x;
        \\}
        \\export fn run() u8 { return comptime make(); }
    , "run", 21);
}

test "a comptime call preserves rectangular array result strides" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn generate(invert: bool) [3][7]u32 {
        \\    var table: [3][7]u32 = undefined;
        \\    for (0..7) |i| {
        \\        table[0][i] = @intCast(if (invert) 6 - i else i);
        \\        table[1][i] = table[0][i] + 10;
        \\        table[2][i] = table[0][i] + 20;
        \\    }
        \\    return table;
        \\}
        \\const data = generate(true);
        \\export fn start() u8 { return @intCast(data[2][5] + 2 * data[1][3]); }
    , "start", 47);
}

test "an aligned array declaration retains its alignment after a comptime call" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn make(reverse: bool) [3]u8 {
        \\    var a: [3]u8 = undefined;
        \\    for (&a, 0..) |*v, i| v.* = @intCast(if (reverse) 9 - i else 7 + i);
        \\    return a;
        \\}
        \\const table align(32) = make(false);
        \\fn read(a: *align(32) const [3]u8) u8 { return a[2]; }
        \\export fn start() u8 { return read(&table); }
    ;
    try tests.checkSource(&s, source, "start", 9);
    try testing.expectEqual(32, s.committed.?.data.get("root.zig:table").?.alignment);
}

test "an inferred comptime integer accepts typed results in an initializer loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn step(n: T) T { return n * 3 + 1; }
        \\const table = blk: {
        \\    var out: [4]u8 = undefined;
        \\    var n = 1;
        \\    for (&out) |*entry| {
        \\        entry.* = n;
        \\        n = step(n);
        \\    }
        \\    break :blk out;
        \\};
        \\export fn start() u8 { return table[0] + table[1] + table[2] + table[3]; }
    ;
    try tests.checkSource(&s, "const T = u8;" ++ source, "start", 58);
    // All four entries fit in u6, but the last call still computes 40 * 3.
    try testing.expectError(error.Overflow, s.begin("const T = u6;" ++ source, "start"));
}

test "an initializer calls a sibling helper through a specialized integer pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Counter(comptime bits: usize) type {
        \\    return struct {
        \\        const Count = @Int(.unsigned, bits);
        \\        fn add(n: *Count, comptime delta: u8) void { n.* +%= delta; }
        \\        fn update(n: *Count) void { add(n, 10); }
        \\        const table = blk: {
        \\            var n: Count = 250;
        \\            update(&n);
        \\            var out: [1]u8 = undefined;
        \\            out[0] = if (n > 250) 19 else 7;
        \\            break :blk out;
        \\        };
        \\        fn read() u8 { return table[0]; }
        \\    };
        \\}
        \\const Small = Counter(8);
        \\const Large = Counter(16);
        \\export fn start() u8 { return Small.read() * 2 + Large.read(); }
    ;
    try tests.checkSource(&s, source, "start", 33);
}

test "a comptime initializer breaks past both loop tails only on a match" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const table = blk: {
        \\    var out: [2]u8 = undefined;
        \\    for (0..2) |k| {
        \\        out[k] = 0;
        \\        search: for (0..2) |i| {
        \\            for (0..2) |j| {
        \\                if (i * 2 + j == 2 + k * 2) {
        \\                    out[k] += 20;
        \\                    break :search;
        \\                }
        \\                out[k] += 1;
        \\            }
        \\            out[k] += 5;
        \\        }
        \\        out[k] += 3;
        \\    }
        \\    break :blk out;
        \\};
        \\export fn start() u8 { return if (table[0] == 30) table[1] else 0; }
    ;
    try tests.checkSource(&s, source, "start", 17);
}

test "a comptime loop resets a splatted scratch array on each trip" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const table = blk: {
        \\    var out: [3]u8 = undefined;
        \\    for (0..3) |i| {
        \\        var row: [2]u8 = @splat(7);
        \\        row[0] += @intCast(i);
        \\        out[i] = row[0] + row[1];
        \\    }
        \\    break :blk out;
        \\};
        \\export fn start() u8 { return table[0] + table[2]; }
    ;
    try tests.checkSource(&s, source, "start", 30);
}

test "inferred comptime variable keeps the integer width of a generic argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn count(comptime limit: u8, initial: u8) u8 {
        \\    comptime var remaining = limit;
        \\    remaining +%= 2;
        \\    var total = initial;
        \\    inline while (remaining > 0) : (remaining -= 1) {
        \\        total += remaining;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return count(255, 7) + count(1, 2); }
    ;
    try tests.checkSource(&s, source, "start", 16);
}

test "inline for reads nonuniform records returned into a comptime array" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Cell = struct { row: usize, col: usize };
        \\fn cell(x: usize, y: usize) Cell { return Cell{ .row = y, .col = x }; }
        \\export fn start() usize {
        \\    const cells = comptime [_]Cell{ cell(2, 5),
    ;
    const tail =
        \\        cell(3, 4) };
        \\    var n: usize = 0;
        \\    inline for (cells) |c| n = n * 2 + c.row * 3 + c.col;
        \\    return n;
        \\}
    ;
    try tests.checkSource(&s, head ++ "cell(7, 1)," ++ tail, "start", 103);
    try tests.checkSource(&s, head ++ ".{ .col = 1, .row = 7 }," ++ tail, "start", 127);
    const other = "const Other = struct { row: usize, col: usize }; fn other() Other { return .{ .row = 1, .col = 7 }; }";
    try testing.expectError(error.TypeMismatch, s.begin(other ++ head ++ "other()," ++ tail, "start"));
}

test "namespace array length uses a caught call in arithmetic" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Packet = struct {
        \\    fn count(n: u8) !u8 {
        \\        if (n == 0) return error.Empty;
        \\        return @divCeil(n, 7);
        \\    }
        \\    const len = 1 + (count(16) catch unreachable);
        \\};
        \\export fn start() usize {
        \\    const buf: [Packet.len]u8 = undefined;
        \\    return buf.len;
        \\}
    , "start", 4);
}

test "comptime record array from calls feeds an inline loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { index: usize, weight: usize };
        \\fn entry(i: usize, w: usize) Entry { return Entry{ .index = i, .weight = w }; }
        \\export fn start() usize {
        \\    const rows = comptime [_]Entry{ entry(1, 3), .{ .index = 0, .weight = 2 } };
        \\    const values = [_]usize{ 6, 10 };
        \\    var sum: usize = 0;
        \\    inline for (rows) |row| sum += values[row.index] * row.weight;
        \\    return sum;
        \\}
    , "start", 42);
}

test "comptime array resolves declaration literal calls in the element namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct {
        \\    index: usize, weight: u32,
        \\    fn make(i: usize, w: u32) Entry { return .{ .index = i, .weight = w }; }
        \\};
        \\export fn start() u32 {
        \\    const rows = comptime [_]Entry{ .make(1, 3), .make(0, 2) };
        \\    const values = [_]u32{ 6, 10 };
        \\    var sum: u32 = 0;
        \\    inline for (rows) |row| sum += values[row.index] * row.weight;
        \\    return sum;
        \\}
    , "start", 42);
}

test "array length captures a frozen union inside a tuple" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { empty, count: u16 };
        \\const Pair = struct { prefix: usize, item: U };
        \\fn make() Pair { return .{ .prefix = 3, .item = .{ .count = 17 } }; }
        \\fn size(args: anytype) usize { return args[0].count; }
        \\fn measure(args: anytype) usize {
        \\    const bytes: [size(args)]u8 = undefined;
        \\    return bytes.len;
        \\}
        \\fn run() usize {
        \\    const p = make();
        \\    if (p.prefix == 0) return 1;
        \\    return measure(.{p.item});
        \\}
        \\fn independent(n: usize) usize {
        \\    const p = comptime make();
        \\    return n + measure(.{p.item});
        \\}
        \\export fn start() usize {
        \\    const p = comptime make();
        \\    return measure(.{p.item}) + (comptime run()) + (comptime independent(2));
        \\}
    , "start", 53);
}

test "comptime scalar arithmetic evaluates a labeled block operand" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const size = comptime longest: {
        \\        var n: usize = 0;
        \\        for (0..5) |i| n = @max(n, i * 3);
        \\        break :longest n;
        \\    } + 1;
        \\    return size;
        \\}
    , "start", 13);
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\var runtime: usize = 12;
        \\export fn start() usize {
        \\    const size = comptime b: {
        \\        var n: usize = 0;
        \\        n = runtime;
        \\        break :b n;
        \\    } + 1;
        \\    return size;
        \\}
    , "start"));
}

test "mutable comptime record freezes function and array fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Table = struct { x: [3]f64, f: fn (f64) f64, scale: f64, enabled: bool };
        \\fn twice(x: f64) f64 { return 2.0 * x; }
        \\fn make(comptime r: f64, comptime f: fn (f64) f64) Table {
        \\    var t: Table = undefined;
        \\    t.f = f;
        \\    t.scale = r;
        \\    t.enabled = true;
        \\    t.x[0] = t.scale;
        \\    for (t.x[1..3], 0..) |*entry, i| entry.* = t.f(t.x[i]);
        \\    return t;
        \\}
        \\const table = blk: { break :blk make(5.25, twice); };
        \\fn read(comptime t: Table) u8 {
        \\    if (!t.enabled or t.scale != 5.25) return 1;
        \\    return @intFromFloat(t.f(t.x[2]));
        \\}
        \\export fn start() u8 { return read(table); }
    , "start", 42);
}

test "direct comptime record calls keep distinct callback identities" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Op = struct { apply: fn (u8) u8, n: u8 };
        \\fn inc(n: u8) u8 { return n + 1; }
        \\fn dec(n: u8) u8 { return n - 1; }
        \\fn make(comptime f: fn (u8) u8, comptime n: u8) Op {
        \\    var op: Op = undefined;
        \\    op.apply = inc;
        \\    op.n = n;
        \\    op.apply = f;
        \\    return op;
        \\}
        \\const a = make(inc, 3);
        \\const b = make(dec, 3);
        \\fn run(comptime op: Op) u8 { return op.apply(op.n); }
        \\export fn start() u8 { return run(a) * 10 + run(b); }
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const Op = struct { apply: fn (u8) u8 };
        \\fn wrong(n: u16) u8 { return @truncate(n); }
        \\fn make(comptime f: fn (u16) u8) Op {
        \\    var op: Op = undefined;
        \\    op.apply = f;
        \\    return op;
        \\}
        \\const a = make(wrong);
        \\fn run(comptime op: Op) u8 { return op.apply(1); }
        \\export fn start() u8 { return run(a); }
    , "start"));
}

test "comptime loop passes varying array pointers to anytype" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn last(items: anytype) u8 { return items[items.len - 1]; }
        \\fn total() u8 {
        \\    var data = [4]u8{ 2, 5, 11, 23 };
        \\    var sum: u8 = 0;
        \\    for (1..4) |n| sum += last(data[1..][0..n]);
        \\    return sum;
        \\}
        \\export fn start() u8 { return comptime total(); }
    , "start", 39);
}

test "comptime loop reflects array pointer attributes before the extent is known" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn View(comptime P: type) type {
        \\    const info = @typeInfo(P).pointer;
        \\    if (@alignOf(info.child) != 2) @compileError("wrong alignment");
        \\    return @Pointer(.slice, info.attrs, u16, null);
        \\}
        \\fn view(items: anytype) View(@TypeOf(items)) { return items; }
        \\fn total() u8 {
        \\    var data = [3]u16{ 2, 5, 11 };
        \\    var sum: u8 = 0;
        \\    for (1..4) |n| sum += @intCast(view(data[0..n]).len);
        \\    return sum;
        \\}
        \\export fn start() u8 { return comptime total(); }
    , "start", 6);
}

test "comptime block breaks with a mutable typed counter into comptime_int" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const count: comptime_int = comptime b: {
        \\        var n: usize = 0;
        \\        while (7 * n < @bitSizeOf(u32)) n += 1;
        \\        break :b n;
        \\    };
        \\    return count;
        \\}
    , "start", 5);
}

test "comptime requirements blame the use, the runtime operand and the enclosing demand" {
    var s = Session.init(gpa);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.RuntimeArgument, s.supply(
        \\export fn a(x: u8, n: u8) u8 { return switch (x) { 2, n => 4, else => 5 }; }
        \\export fn b(x: f32) void { _ = @as(comptime_int, x); }
        \\export fn c(x: u16) void { comptime var n: comptime_float = 0; n = x; }
        \\export fn d(x: i32) void { _ = @shuffle(u8, [1]u8{1}, [1]u8{2}, [1]i16{if (0 < x) 0 else -1}); }
        \\export fn e(x: bool) void { _ = @shuffle(u8, [1]u8{1}, [1]u8{2}, [1]i32{if (x) 0 else -1}); }
        \\export fn g() void { comptime { const x: u32 = 2; const p: ?*const u32 = &x; _ = @intFromPtr(p); } }
    ));
    var buf: [1024]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    var i: usize = 0;
    while (s.diagnosticAt(i)) |d| : (i += 1) try d.write(&w);
    try testing.expectEqualStrings(
        \\obj.zig:1:55: error: unable to resolve comptime value
        \\obj.zig:1:55: note: switch prong values must be comptime-known
        \\obj.zig:2:50: error: unable to resolve comptime value
        \\obj.zig:2:50: note: value casted to 'comptime_int' must be comptime-known
        \\obj.zig:3:68: error: unable to resolve comptime value
        \\obj.zig:3:68: note: value casted to 'comptime_float' must be comptime-known
        \\obj.zig:4:78: error: unable to evaluate comptime expression
        \\obj.zig:4:80: note: operation is runtime due to this operand
        \\obj.zig:4:71: note: '@shuffle' mask must be comptime-known
        \\obj.zig:5:77: error: unable to resolve comptime value
        \\obj.zig:5:72: note: '@shuffle' mask must be comptime-known
        \\obj.zig:6:82: error: unable to evaluate comptime expression
        \\obj.zig:6:94: note: operation is runtime due to this operand
        \\obj.zig:6:22: note: 'comptime' keyword forces comptime evaluation
        \\
    , w.buffered());
}

test "comptime requirements accept known numeric cells, narrow masks and null addresses" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\comptime {
        \\    const p: ?*const u8 = null;
        \\    if (@intFromPtr(p) != 0) @compileError("null address");
        \\}
        \\fn pick(x: u8) u8 {
        \\    comptime var i: comptime_int = 0.0;
        \\    i = @as(f32, 7);
        \\    const index: ?i8 = null;
        \\    const v = @shuffle(u8, [2]u8{5, 23}, [1]u8{11}, [2]i8{if (i > 4) 1 else 0, index orelse -1});
        \\    return switch (x) { i => v[0], else => v[1] };
        \\}
        \\export fn start() u8 { return pick(7) + pick(0); }
    , "start", 34);
}

test "a computed result type can select comptime_int for dependent parameters" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Count(comptime T: type) type {
        \\    if (T == comptime_int) return comptime_int;
        \\    return u8;
        \\}
        \\fn count(comptime T: type, base: T, x: T) Count(T) {
        \\    const valid = switch (@typeInfo(T)) {
        \\        .comptime_int => true,
        \\        .int => |info| info.signedness == .unsigned,
        \\        else => false,
        \\    };
        \\    if (!valid) @compileError("expected unsigned");
        \\    var exponent: Count(T) = 0;
        \\    var power: T = 1;
        \\    while (power <= x / base) {
        \\        power *= base;
        \\        exponent += 1;
        \\    }
        \\    return exponent;
        \\}
        \\export fn start() u8 { return count(comptime_int, 9, 59049); }
    , "start", 5);
}

test "a comptime integer result evaluates a typed generic call before widening" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn small(x: anytype) u4 { return @intCast(x / 10); }
        \\fn digits(x: anytype) @TypeOf(x) {
        \\    const T = @Int(.unsigned, 16);
        \\    return @as(comptime_int, small(@as(T, x)));
        \\}
        \\export fn start() u8 { return digits(123); }
    , "start", 12);
}

test "comptime range uses the final mutable bound" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn square(comptime count: comptime_int) comptime_int {
        \\    var n = count + 1;
        \\    n -= 1;
        \\    var result = 3;
        \\    for (0..n) |_| {
        \\        result *= result;
        \\    }
        \\    return result;
        \\}
        \\export fn start() u8 { return square(2) + square(0); }
    , "start", 84);
}

test "comptime block returns a sealed array pointer including its sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn count(n: usize) usize { return n; }
        \\inline fn name(comptime n: usize) *const [count(n):0]u8 {
        \\    comptime {
        \\        var buf: [count(n):0]u8 = undefined;
        \\        buf[0] = 'x';
        \\        buf[1] = 'y';
        \\        buf[buf.len] = 0;
        \\        const final = buf;
        \\        return &final;
        \\    }
        \\}
    ;
    try testing.expectError(error.ComptimeError, s.begin(source ++ "export fn start() u8 { @compileError(name(2)); }", "start"));
    try testing.expectEqualStrings("xy", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, source ++
        \\export fn start() u8 {
        \\    const p = name(2);
        \\    const q = comptime name(2);
        \\    return p[1] - p[0] + p[2] + q[1] + q[2];
        \\}
    , "start", 122);
}

test "discarded catch unreachable in a comptime block performs the call once" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn set(n: *u8, fail: bool) error{Bad}!u8 { n.* += 3; if (fail) return error.Bad; return 1; }
        \\inline fn value() u8 {
        \\    comptime {
        \\        var n: u8 = 11;
        \\        _ = set(&n, false) catch unreachable;
        \\        return n;
        \\    }
        \\}
        \\export fn start() u8 { return value(); }
    , "start", 14);
}

test "undefined comptime buffer initializes its sentinel beyond the logical length" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn value() u8 {
        \\    comptime {
        \\        var bytes: [3:47]u8 = undefined;
        \\        bytes[0] = 12;
        \\        return bytes[bytes.len] - bytes[0];
        \\    }
        \\}
        \\export fn start() u8 { return value(); }
    , "start", 35);
}

test "reflection dependencies do not spend the inline expansion budget" {
    var s = Session.init(gpa);
    defer s.deinit();
    gpa.free(try s.compile(
        \\const Box = struct { a: u8, b: u8 };
        \\inline fn size() u32 {
        \\    return @typeInfo(Box).@"struct".field_names.len + @typeInfo(Box).@"struct".field_names.len;
        \\}
        \\export fn start() u32 {
        \\    var n: u32 = 0;
        \\    inline for (0..350) |_| n += size();
        \\    return n;
        \\}
    , "start"));
}

test "constant record table constructors charge one branch per call" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Row = struct {
        \\    a: u8, b: u8,
        \\    fn make(a: u8, b: u8) Row { return .{ .a = a, .b = b }; }
        \\};
        \\const rows = [_]Row{
    ;
    const tail =
        \\Row.make(40, 2) };
        \\fn read(i: usize) u8 { return rows[i].a + rows[0].b; }
        \\export fn start() u8 { return read(999); }
    ;
    const row = "Row.make(1, 2),";
    try tests.checkSource(&s, head ++ tests.repeat(row, 999) ++ tail, "start", 42);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(head ++ tests.repeat(row, 1000) ++ tail, "start"));
}

test "constant references distinguish a static address from its contents and a thread address" {
    var s = Session.init(gpa);
    defer s.deinit();
    const storage = "var cell: u8 = 42;\n";
    const read = "const ref = &cell;\nexport fn start() u8 { return ref.*; }";
    try tests.checkSource(&s, storage ++ read, "start", 42);
    inline for (.{
        storage ++ "const copy = cell;\nexport fn start() u8 { return copy; }",
        "threadlocal " ++ storage ++ read,
        "threadlocal " ++ storage ++ "threadlocal var ref: *u8 = &cell;\nexport fn start() u8 { return ref.*; }",
    }) |source| {
        try testing.expectError(error.RuntimeArgument, s.begin(source, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings("unable to resolve comptime value", d.reason.lowering);
        try testing.expectEqual(2, d.location.line);
        try testing.expectEqual(1, d.notes.len);
        try testing.expectEqualStrings("initializer of container-level variable must be comptime-known", d.notes[0].message);
    }
    try tests.checkSource(&s, storage ++ read, "start", 42);
}

test "constant references preserve the literal child type through a global alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    const tail = " = 42; const ref = &n; fn get() *const u8 { return ref; } export fn start() u8 { return get().*; }";
    try testing.expectError(error.TypeMismatch, s.begin("const n" ++ tail, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("expected type '*const u8', found '*const comptime_int'", d.reason.lowering);
    try testing.expectEqualStrings("function return type declared here", d.notes[1].message);
    try tests.checkSource(&s, "const n: u8" ++ tail, "start", 42);
}

test "comptime store into global record fails at the first field value" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Pair = struct { x: u8, y: u8 };
        \\var pair: Pair = undefined;
        \\comptime { pair = .{ .y = 17, .x = 23 }; }
        \\export fn start() u8 { return 0; }
    ;
    try testing.expectError(error.RuntimeArgument, s.begin(source, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("17", source[d.span.start..d.span.end]);
    try testing.expectEqualStrings("operation is runtime due to this operand", d.notes[0].message);
    try testing.expectEqualStrings("'comptime' keyword forces comptime evaluation", d.notes[1].message);
}

test "comptime store follows the executed pointer and both suspended calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\var state: u8 = 9;
        \\fn write(dst: *u8) void { dst.* = 42; }
        \\fn run() void { write(&state); }
        \\
    ;
    const runtime = source ++ "export fn start() u8 { run(); return state; }";
    try tests.checkSource(&s, runtime, "start", 42);
    try testing.expectError(error.RuntimeArgument, s.begin(source ++ "export fn start() u8 { comptime run(); return state; }", "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("unable to evaluate comptime expression", d.reason.lowering);
    try testing.expectEqual(2, d.location.line);
    try testing.expectEqual(33, d.location.column);
    try testing.expectEqual(4, d.notes.len);
    try testing.expectEqualStrings("operation is runtime due to this operand", d.notes[0].message);
    try testing.expectEqual(30, d.notes[0].location.column);
    try testing.expectEqual(3, d.notes[1].location.line);
    try testing.expectEqual(36, d.notes[2].location.column);
    try testing.expectEqualStrings("'comptime' keyword forces comptime evaluation", d.notes[3].message);
    try tests.checkSource(&s, runtime, "start", 42);
}

test "comptime return diagnostics follow the reached call and runtime argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn choose(comptime T: type, x: anytype) type { _ = x; return T; }
        \\fn bad() void {
        \\    var n: u32 = 1;
        \\    _ = &n;
        \\    _ = choose(u8, n);
        \\}
        \\export fn start() u8 {
    ;
    const ok = head ++ " if (false) bad(); return 7; }";
    try tests.checkSource(&s, ok, "start", 7);
    try testing.expectError(error.RuntimeArgument, s.begin(head ++ " bad(); return 7; }", "start"));
    const d = s.diagnostic.?;
    try testing.expectEqual(5, d.location.line);
    try testing.expectEqual(20, d.location.column);
    try testing.expectEqualStrings("unable to resolve comptime value", d.reason.lowering);
    try testing.expectEqual(3, d.notes.len);
    try testing.expectEqualStrings("call to function with comptime-only return type 'type' is evaluated at comptime", d.notes[0].message);
    try testing.expectEqual(1, d.notes[1].location.line);
    try testing.expectEqualStrings("types are not available at runtime", d.notes[2].message);
    try tests.checkSource(&s, ok, "start", 7);
}

test "runtime peers need a concrete type only when both arms reach the join" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn choose(b: bool) u8 {
        \\    const n = if (b) 17 else
    ;
    const tail = "; return n; }\nexport fn start() u8 { return choose(true); }";
    try tests.checkSource(&s, head ++ " unreachable" ++ tail, "start", 17);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " 42" ++ tail, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("value with comptime-only type 'comptime_int' depends on runtime control flow", d.reason.lowering);
    try testing.expectEqual(2, d.location.line);
    try testing.expectEqual(15, d.location.column);
    try testing.expectEqual(1, d.notes.len);
    try testing.expectEqualStrings("runtime control flow here", d.notes[0].message);
    try testing.expectEqual(19, d.notes[0].location.column);
    try tests.checkSource(&s, head ++ " @as(u8, 42)" ++ tail, "start", 17);
}

test "runtime peers in a type argument distinguish evaluation from resolution" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn take(comptime T: type, _: T) void {}
        \\fn yes() bool { return true; }
        \\export fn start() u8 { take(type, if (
    ;
    const tail = ") u8 else u32); return 7; }";
    try tests.checkSource(&s, head ++ "true" ++ tail, "start", 7);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "yes()" ++ tail, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("value with comptime-only type 'type' depends on runtime control flow", d.reason.lowering);
    try testing.expectEqual(2, d.notes.len);
    try testing.expectEqualStrings("runtime control flow here", d.notes[0].message);
    try testing.expectEqualStrings("types are not available at runtime", d.notes[1].message);
    try tests.checkSource(&s,
        \\fn take(comptime T: type, comptime _: T) void {}
        \\fn yes() bool { return true; }
        \\export fn start() u8 { take(type, if (yes()) u8 else u32); return 7; }
    , "start", 7);
}

test "anytype keeps a known comptime record and blames the runtime field by name" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const S = struct { a: u8, b: type };
        \\fn read(v: anytype) u8 { return v.a; }
        \\export fn start() u8 {
        \\    var n: u8 = 3;
        \\    _ = &n;
        \\    return read(S{ .b = u8, .a =
    ;
    try tests.checkSource(&s, head ++ " 7 }); }", "start", 7);
    try testing.expectError(error.RuntimeArgument, s.begin(head ++ " n }); }", "start"));
    const d = s.diagnostic.?;
    try testing.expectEqual(6, d.location.line);
    try testing.expectEqual(30, d.location.column);
    try testing.expectEqual(3, d.notes.len);
    try testing.expectEqualStrings("struct requires comptime because of this field", d.notes[1].message);
    try testing.expectEqual(1, d.notes[1].location.line);
}

test "comptime reference follows the escaping allocation, not a load or the last variable" {
    var s = Session.init(gpa);
    defer s.deinit();
    const locals =
        \\    comptime var selected: u32 = 7;
        \\    const alias = &selected;
        \\    comptime var other: u32 = 8;
        \\    _ = &other;
        \\
    ;
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply("export fn start() *const u32 {\n" ++ locals ++ "    return alias;\n}"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("runtime value contains reference to comptime var", d.reason.lowering);
    try testing.expectEqual(6, d.location.line);
    try testing.expectEqual(12, d.location.column);
    try testing.expectEqual(2, d.notes[1].location.line);
    try tests.checkSource(&s, "export fn start() u32 {\n" ++ locals ++ "    return alias.*;\n}", "start", 7);
}

test "comptime reference checks global and captured values independently of lowering" {
    const reference = @import("comptime_reference.zig");
    const source =
        \\export const safe: *const u32 = b: { const n: u32 = 1; break :b &n; };
        \\export const escaped: [1]*const u32 = b: { var n: u32 = 1; break :b .{&n}; };
        \\comptime { const n: u32 = 1; const alias = &n; const T = struct { const p = alias; }; _ = T.p; }
        \\comptime { var n: u32 = 1; const alias = &n; const T = struct { const p = alias; }; _ = T.p; }
    ;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = Files.empty;
    defer files.releaseExcept(gpa, &.empty);
    try files.enqueue(a, Files.root);
    var diagnostic: ?Diagnostic = null;
    try files.observe(gpa, a, .{ .bytes = source }, &.empty, .{ .first = &diagnostic });
    const file = files.by_path.get(Files.root).?;
    const p = &file.program;
    try testing.expect(try reference.diagnose(a, file, p.decls.get("safe").?) == null);
    const global = (try reference.diagnose(a, file, p.decls.get("escaped").?)).?;
    try testing.expectEqualStrings("'escaped[0]' points to comptime var declared here", global.notes[0].message);
    try testing.expect(try reference.diagnose(a, file, p.zir.getDeclaration(p.checks[0])) == null);
    const capture = (try reference.diagnose(a, file, p.zir.getDeclaration(p.checks[1]))).?;
    try testing.expectEqualStrings("'alias' points to comptime var declared here", capture.notes[0].message);
    try testing.expectEqual(4, capture.notes[0].location.line);
}

test "comptime variables retain the extended float type and round on assignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    inline for ([_]type{ f80, f128 }) |T| {
        \\        comptime var x: T = undefined;
        \\        x = 0x1.0000000000000001p0;
        \\        if (@TypeOf(x) != T or (x == 1.0) != (T == f80)) return 1;
        \\        x = -3.5;
        \\        if (x != -3.5) return 2;
        \\    }
        \\    return 42;
        \\}
    , "start", 42);
}

test "bare comptime return exits a specialized function" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn wide(T: type) bool { comptime return @sizeOf(T) > 1; }
        \\export fn start() u8 {
        \\    if (!(comptime wide(u32)) or (comptime wide(u8))) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "undefined consumers blame the call, tag operand or explicit discriminant" {
    var s = Session.init(gpa);
    defer s.deinit();
    const entry = "\nexport fn start() u8 { return 7; }";
    inline for (.{
        "export fn start() u8 { @as(fn () void, undefined)",
        "comptime { const tag: @EnumLiteral() = undefined; _ = @tagName(",
        "const E = enum(u8) { a = 1, b = ",
        "const E = union(enum(u8)) { a, b: u32 = ",
    }, .{
        "(); return 7; }",
        "tag); }" ++ entry,
        "undefined }; comptime { _ = E.a; }" ++ entry,
        "undefined }; comptime { _ = E.a; }" ++ entry,
    }) |prefix, suffix| {
        try testing.expectError(error.Uninitialized, s.begin(prefix ++ suffix, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqual(prefix.len + 1, d.location.column);
        try testing.expectEqualStrings("use of undefined value here causes illegal behavior", d.reason.lowering);
    }
    try tests.checkSource(&s,
        \\const E = enum(u8) { a = 1, b = 7 };
        \\const U = union(enum(u8)) { a, b: u32 = 5 };
        \\fn ok() void {}
        \\export fn start() u8 {
        \\    ok();
        \\    const tag: @EnumLiteral() = .abc;
        \\    _ = @sizeOf(U);
        \\    const len: u8 = @tagName(tag).len;
        \\    return @backingInt(E.b) + len;
        \\}
    , "start", 10);
}

test "typed undefined slices do not coerce to floats" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn start() u8 { const x: []u8 = undefined; const y: f32 = ";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "x; _ = y; return 7; }", "start"));
    try testing.expectEqual(head.len + 1, s.diagnostic.?.location.column);
    try testing.expectEqualStrings("expected type 'f32', found '[]u8'", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, head ++ "undefined; _ = x; _ = y; return 7; }", "start", 7);
}

test "partial vector logs fold defined lanes at their declared width" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("tmp.zig", null);
    try testing.expectError(error.ComptimeError, s.supply(
        \\export fn entry() void {
        \\    const V = @Vector(2, u8);
        \\    const u: u8 = undefined;
        \\    const x: u8 = 250;
        \\    const y: u8 = 11;
        \\    @compileLog(V{x,u} +% V{y,x}, V{u,x} +| V{y,y}, V{x,u} -% V{y,y});
        \\}
    ));
    try testing.expectEqualStrings("@as(@Vector(2, u8), .{ 5, undefined }), @as(@Vector(2, u8), .{ undefined, 255 }), @as(@Vector(2, u8), .{ 239, undefined })\n", s.diagnostic.?.compile_log);
}

test "namespace checks report every block once per specialization across callers" {
    var s = Session.init(gpa);
    defer s.deinit();
    s.collect_object_errors = true;
    const check =
        \\fn check(comptime T: type) void {
        \\    _ = struct {
        \\        comptime { if (@sizeOf(T) != 0) @compileError("same"); }
        \\        comptime { @compileError(@typeName(T)); }
        \\    };
        \\}
        \\
    ;
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.ComptimeError, s.supply(check ++
        \\comptime { check(u8); check(u16); check(u8); }
        \\comptime { check(u32); check(u16); }
    ));
    const expected = [_][]const u8{ "same", "u8", "same", "u16", "same", "u32" };
    for (expected, 0..) |message, i| {
        const d = s.diagnosticAt(i) orelse return error.MissingDiagnostic;
        try testing.expectEqual(3 + i % 2, d.location.line);
        try testing.expectEqualStrings(message, d.reason.lowering);
        try testing.expectEqual(0, d.notes.len);
    }
    try testing.expect(s.diagnosticAt(expected.len) == null);
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.ComptimeError, s.supply(check ++
        \\export fn run() void { check(u8); }
    ));
    try testing.expectEqualStrings("same", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("u8", s.diagnosticAt(1).?.reason.lowering);
    try testing.expect(s.diagnosticAt(2) == null);
}

test "namespace checks publish nothing on suspension, cancellation or allocation failure" {
    const Scenario = struct {
        fn run(a: std.mem.Allocator) !void {
            var s = Session.init(a);
            defer s.deinit();
            s.collect_object_errors = true;
            const source =
                \\comptime {
                \\    _ = struct {
                \\        comptime { @compileError("first"); }
                \\        comptime { if (@embedFile("data").len == 1) @compileError("second"); }
                \\    };
                \\}
                \\export fn last() void { @compileError("last"); }
            ;
            for (0..2) |attempt| {
                _ = try s.request("obj.zig", null);
                try testing.expectEqualStrings("data", (try s.supply(source)).?);
                try testing.expect(s.diagnosticAt(0) == null and s.diagnosticAt(1) == null);
                if (attempt == 0) {
                    s.cancel();
                    continue;
                }
                _ = s.supply("x") catch |err| {
                    try testing.expect(s.state == .idle);
                    if (err == error.OutOfMemory) {
                        try testing.expect(s.diagnosticAt(0) == null and s.diagnosticAt(1) == null);
                        return err;
                    }
                    try testing.expectEqual(error.ComptimeError, err);
                    var lines = [_]u32{ 0, 0, 0 };
                    for (&lines, 0..) |*line, i| line.* = (s.diagnosticAt(i) orelse return error.MissingDiagnostic).location.line;
                    std.mem.sort(u32, &lines, {}, std.sort.asc(u32));
                    try testing.expectEqual([_]u32{ 3, 4, 7 }, lines);
                    try testing.expect(s.diagnosticAt(3) == null);
                    return;
                };
            }
            return error.ExpectedDiagnostic;
        }
    };
    var heap = tests.simulationHeap();
    defer std.debug.assert(heap.deinit() == 0);
    try testing.checkAllAllocationFailures(heap.allocator(), Scenario.run, .{});
}

test "partial vector arguments use the computed count type in a namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    const src =
        \\const std = @import("std");
        \\fn Count(comptime T: type) type {
        \\    return switch (@typeInfo(T)) {
        \\        .int => std.math.Log2Int(T),
        \\        .vector => |v| @Vector(v.len, std.math.Log2Int(v.child)),
        \\        else => unreachable,
        \\    };
        \\}
        \\fn use(comptime T: type, comptime x: T, comptime y: Count(T)) void {
        \\    _ = struct {
        \\        const a: Count(T) = y;
        \\        comptime { _ = x << a; }
        \\    };
        \\}
        \\comptime { use(@Vector(2,u500), .{ 1, undefined }, .{ undefined, 0 }); }
        \\export fn start() u8 { return 7; }
    ;
    try testing.expectError(error.Uninitialized, s.beginFiles(&.{
        .{ .path = Files.root, .bytes = src },
        .{ .path = "std:std.zig", .bytes = "pub const math = @import(\"math.zig\");" },
        .{ .path = "std:math.zig", .bytes = "pub fn Log2Int(comptime T: type) type { return if (T == u500) u9 else unreachable; }" },
    }, "start"));
    try testing.expectEqualStrings("when computing vector element at index '0'", s.diagnostic.?.notes[0].message);
}

test "partial vector arguments capture float mode" {
    var s = Session.init(gpa);
    defer s.deinit();
    const src =
        \\const std = @import("std");
        \\fn use(comptime T: type, comptime x: T, comptime y: T) void {
        \\    const Scalar = switch (@typeInfo(T)) { .float, .int => T, .vector => |v| v.child, else => unreachable };
        \\    const mode: std.builtin.FloatMode = switch (@typeInfo(Scalar)) { .float => .optimized, .int => .strict, else => unreachable };
        \\    _ = struct {
        \\        var b: T = y;
        \\        comptime { @setFloatMode(mode); _ = x / b; }
        \\    };
        \\}
        \\comptime { use(@Vector(2,f128), .{ undefined, undefined }, .{ undefined, 0 }); }
        \\export fn start() u8 { return 7; }
    ;
    try testing.expectError(error.Uninitialized, s.beginFiles(&.{
        .{ .path = Files.root, .bytes = src },
        .{ .path = "std:std.zig", .bytes = "pub const builtin = lang; pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes = "pub const FloatMode = enum { strict, optimized };" },
    }, "start"));
    try testing.expectEqual(0, s.diagnostic.?.notes.len);
}

test "partial vector arguments fold only defined float lanes across a capture" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn use(comptime T: type, comptime x: T, comptime y: T) void {
        \\    _ = struct {
        \\        const a: T = y;
        \\        comptime { const z = x * a; if (z[0] != 42) @compileError("wrong lane"); }
        \\    };
        \\}
        \\comptime { use(@Vector(2,f32), .{ 6, undefined }, .{ 7, 9 }); }
        \\export fn start() u8 { return 7; }
    , "start", 7);
}

test "partial vector arguments preserve defined lanes and captured operand order" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn use(comptime T: type, comptime x: T, comptime y: T) void {
        \\    _ = struct {
        \\        const a: T = y;
        \\        comptime { _ = x + a; }
        \\    };
        \\}
        \\comptime { use(@Vector(2,u8), .{ 170,
    ;
    const tail = " }); } export fn start() u8 { return 7; }";
    try tests.checkSource(&s, head ++ "170 }, .{ 1, 2" ++ tail, "start", 7);
    inline for (.{ "undefined, 0", "0, 0" }, .{ 28, 24 }, .{ "0", "1" }) |rhs, col, lane| {
        try testing.expectError(error.Uninitialized, s.begin(head ++ "undefined }, .{ " ++ rhs ++ tail, "start"));
        try testing.expectEqual(col, s.diagnostic.?.location.column);
        try testing.expectEqualStrings("when computing vector element at index '" ++ lane ++ "'", s.diagnostic.?.notes[0].message);
    }
    try tests.checkSource(&s,
        \\fn first(comptime T: type, comptime x: T) u8 { return x[0]; }
        \\export fn start() u8 { return first(@Vector(2,u8), .{ 170, undefined }) - first(@Vector(2,u8), .{ 128, undefined }); }
    , "start", 42);
}

test "partial vector specialization distinguishes lane positions from Debug fill bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("tmp.zig", null);
    try testing.expectError(error.ComptimeError, s.supply(
        \\fn show(comptime T: type, comptime x: T) void {
        \\    @compileLog(x[0], x[1]);
        \\}
        \\export fn entry() void {
        \\    show(@Vector(2,u8), .{ 170, undefined });
        \\    show(@Vector(2,u8), .{ undefined, 170 });
        \\    show(@Vector(2,u8), .{ 170, undefined });
        \\    show(@Vector(2,u8), .{ 128, undefined });
        \\}
    ));
    try testing.expectEqualStrings(
        \\@as(u8, 170), @as(u8, undefined)
        \\@as(u8, 128), @as(u8, undefined)
        \\@as(u8, undefined), @as(u8, 170)
        \\
    , s.diagnostic.?.compile_log);
}

test "a runtime count observes the whole undefined vector before individual lanes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "var b: @Vector(2,u9) = undefined; comptime { const x: @Vector(2,u500) = .{ ";
    const tail = ", undefined }; _ = x << b; } export fn start() u8 { return 7; }";
    try testing.expectError(error.Uninitialized, s.begin(head ++ "undefined" ++ tail, "start"));
    try testing.expectEqual(0, s.diagnostic.?.notes.len);
    try testing.expectError(error.Uninitialized, s.begin(head ++ "1" ++ tail, "start"));
    try testing.expectEqualStrings("when computing vector element at index '1'", s.diagnostic.?.notes[0].message);
}

test "undefined shift operands and checked arithmetic identify the first offending operand" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "comptime { const x: u8 = undefined; _ = ";
    const tail = "; }\nexport fn start() u8 { return 7; }";
    inline for (.{ "x << 0", "@shrExact(x, 0)", "@shlWithOverflow(x, 0)", "@as(u8, 1) >> x", "@divExact(x, 2)", "@as(u8, 1) + x" }) |expr| {
        try testing.expectError(error.Uninitialized, s.begin(head ++ expr ++ tail, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqual(head.len + std.mem.findScalarLast(u8, expr, 'x').? + 1, d.location.column);
        try testing.expectEqualStrings("use of undefined value here causes illegal behavior", d.reason.lowering);
    }
    try tests.checkSource(&s, "comptime { const x: u8 = 4; _ = @shlWithOverflow(x, 0); _ = @divExact(x, 2)" ++ tail, "start", 7);
}

test "undefined vector operands report the earliest lane and its side" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "comptime { const x: @Vector(2, u8) = .{ 1, undefined }; _ = ";
    const tail = "; }\nexport fn start() u8 { return 7; }";
    inline for (.{ "x + x", "x << @Vector(2, u3){ 0, 1 }", "x + @Vector(2, u8){ undefined, 1 }" }, .{ 0, 0, 18 }, .{ "1", "1", "0" }) |expr, offset, lane| {
        try testing.expectError(error.Uninitialized, s.begin(head ++ expr ++ tail, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqual(head.len + offset + 1, d.location.column);
        try testing.expectEqualStrings("use of undefined value here causes illegal behavior", d.reason.lowering);
        try testing.expectEqual(1, d.notes.len);
        try testing.expectEqualStrings("when computing vector element at index '" ++ lane ++ "'", d.notes[0].message);
    }
    try tests.checkSource(&s, "comptime { const x: @Vector(2, u8) = .{ 1, 0xaa }; _ = x << @Vector(2, u3){ 0, 1 }" ++ tail, "start", 7);
}

test "undefined float division depends on float mode" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "comptime { const x: f32 = undefined; @setFloatMode(.";
    const tail = "); _ = x / 2.0; }\nexport fn start() u8 { return 7; }";
    try testing.expectError(error.Uninitialized, s.begin(head ++ "optimized" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "strict" ++ tail, "start", 7);
}

test "undefined total arithmetic preserves the type and evaluates the peer" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("tmp.zig", null);
    try testing.expectError(error.ComptimeError, s.supply(
        \\comptime {
        \\    const x: u8 = undefined;
        \\    const y: f32 = undefined;
        \\    const z: u500 = undefined;
        \\    const w: f80 = undefined;
        \\    @compileLog(x *% 0, @as(u16, 9) *| x, y + 1.0, 3.0 * y, z +% 1, w - 1, x <<| 2, @as(u8, 9) *% 3);
        \\    @compileLog(~x, @bitReverse(x), @byteSwap(x), x ^ 1, x & x, x | x, @as(u1, @truncate(x)), -y, @bitReverse(@as(u8, 1)));
        \\}
    ));
    var text: Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    try s.diagnostic.?.write(&text.writer);
    try testing.expectStringEndsWith(text.written(),
        \\@as(u8, undefined), @as(u16, undefined), @as(f32, undefined), @as(f32, undefined), @as(u500, undefined), @as(f80, undefined), @as(u8, undefined), @as(u8, 27)
        \\@as(u8, undefined), @as(u8, undefined), @as(u8, undefined), @as(u8, undefined), @as(u8, undefined), @as(u8, undefined), @as(u1, undefined), @as(f32, undefined), @as(u8, 128)
        \\
    );
}

test "comptime byte views of integer temporaries survive the next evaluation" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn Bytes(comptime P: type) type {
        \\    const p = @typeInfo(P).pointer;
        \\    var attrs = p.attrs;
        \\    attrs.@"align" = @alignOf(p.child);
        \\    return @Pointer(.one, attrs, [@sizeOf(p.child)]u8, null);
        \\}
        \\fn bytes(p: anytype) Bytes(@TypeOf(p)) { return @ptrCast(@alignCast(p)); }
        \\fn number(n: u32) u32 { return n; }
        \\fn read(p: *const [4]u8) u8 { return p[2]; }
    ;
    try tests.checkSource(&s, prefix ++
        \\export fn start() u8 {
        \\    const p = comptime bytes(&number(0x12345678));
        \\    const q = comptime bytes(&number(0x789abcde));
        \\    return read(p) + q[3];
        \\}
    , "start", 0xac);
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++
        \\fn bad() *const [4]u8 {
        \\    var x = number(0x12345678);
        \\    return bytes(&x);
        \\}
        \\export fn start() u8 {
        \\    const p = comptime bad();
        \\    return read(p);
        \\}
    , "start"));
}

test "nested comptime array length iterates a captured union slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn measure(comptime xs: []const union(enum) { n: usize, text: []const u8 }) usize {
        \\    return comptime outer: {
        \\        var bytes: [size: {
        \\            var count = 0;
        \\            for (xs) |x| count += switch (x) { .n => |n| n, .text => |t| t.len };
        \\            break :size count;
        \\        }]u8 = undefined;
        \\        @memset(&bytes, 0);
        \\        break :outer bytes.len;
        \\    };
        \\}
        \\export fn start() usize { return measure(&.{ .{ .n = 5 }, .{ .text = "abc" } }); }
    , "start", 8);
}

test "comptime receiver can retain a local slice within the evaluation" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Sink = struct {
        \\    view: []const u8, byte: u8,
        \\    fn send(self: *Sink) void {
        \\        var data = [_]u8{ 9, 31 };
        \\        self.take(&data);
        \\    }
        \\    fn take(self: *Sink, data: []const u8) void {
    ;
    const suffix =
        \\    }
        \\};
        \\fn use() u8 {
        \\    var sink: Sink = .{ .view = "", .byte = 0 };
        \\    sink.send();
        \\    return sink.byte;
        \\}
        \\export fn start() u8 { return comptime use(); }
    ;
    try tests.checkSource(&s, prefix ++ "self.byte = data[1];" ++ suffix, "start", 31);
    try tests.checkSource(&s, prefix ++ "self.view = data;" ++ suffix, "start", 0);
}

test "nested record results survive a second comptime frame and an edit" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Box = struct {
        \\    const Span = extern struct {
        \\        a: u64, b: u64, c: u64,
        \\        inline fn make(x: u64) Span {
        \\            return .{ .a = x, .b = x + delta, .c = 17 };
        \\        }
        \\    };
        \\};
        \\const Item = Box.Span;
        \\inline fn spans(T: type) []const Item {
        \\    return comptime switch (@typeInfo(T)) {
        \\        .int => blk: {
        \\            var list: []const Item = &.{};
        \\            list = list ++ .{Item.make(9)};
        \\            list = list ++ .{Item.make(27)};
        \\            break :blk list;
        \\        },
        \\        else => unreachable,
        \\    };
        \\}
        \\export fn start() u64 {
        \\    const list = spans(u32);
        \\    return list[0].a + list[1].b + list[0].c;
        \\}
    ;
    try tests.checkSource(&s, source ++ "const delta = 3;", "start", 56);
    try tests.checkSource(&s, source ++ "const delta = 8;", "start", 61);
}

test "a comptime error switch returns a record with a slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const View = struct { bytes: []const u8 };
        \\fn parse(bytes: []const u8) !View {
        \\    if (bytes.len == 0) return error.Empty;
        \\    return .{ .bytes = bytes };
        \\}
        \\inline fn view(comptime bytes: []const u8) View {
        \\    return comptime if (parse(bytes)) |v| v else |err| switch (err) {
        \\        error.Empty => @compileError("empty"),
        \\    };
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { return view(\"a*\").bytes[1]; }", "start", 42);
    try testing.expectError(error.ComptimeError, s.begin(source ++ "export fn start() u8 { return view(\"\").bytes[1]; }", "start"));
}

test "a file constant rebinds its factory receiver after comptime initialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        n: T,
        \\        inline fn make() @This() {
        \\            comptime { return .{ .n = 42 }; }
        \\        }
        \\        fn get(self: @This()) T { return self.n; }
        \\    };
        \\}
        \\const box = Box(u8).make();
        \\export fn start() u8 { return box.get(); }
    , "start", 42);
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        n: u8,
        \\        inline fn make() @This() { comptime { return .{ .n = 3 }; } }
        \\        fn get(self: @This()) ?T { return if (self.n == 3) .yes else null; }
        \\    };
        \\}
        \\const E = enum(u8) { yes = 42 };
        \\const box = Box(E).make();
        \\export fn start() u8 { return @backingInt(box.get().?); }
    , "start", 42);
}

test "a frozen union arm retains its default empty enum slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { a, b };
        \\const Simple = struct { extra: []const Kind = &.{} };
        \\const Box = struct { content: union(enum) { simple: Simple, none }, desc: []const u8 };
        \\const a: Box = .{ .content = .{ .simple = .{} }, .desc = "*" };
        \\fn read(b: Box) u8 { return if (b.content.simple.extra.len == 0) b.desc[0] else 0; }
        \\export fn start() u8 { return read(a); }
    , "start", 42);
}

test "file records freeze only present optional children" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: u32 };
        \\const Box = struct { row: ?Row = null };
        \\const one: Box = .{ .row = .{ .n = 41 } };
        \\const two: Box = .{};
        \\fn read(b: Box) u32 { if (b.row) |r| return r.n; return 1; }
        \\export fn start() u32 { return read(one) + read(two); }
    , "start", 42);
}

test "a typed file receiver preserves enum and record factory arguments" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Item = struct { n: u8 };
        \\const table: @import("box.zig").Box(K, Item) = .init(.{ .n = 42 });
        \\export fn start() u8 { return table.get(.b).n; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "const K = enum { a, b };" },
        .{ .path = "box.zig", .bytes =
        \\pub fn Box(comptime E: type, comptime T: type) type {
        \\    return struct {
        \\        item: T,
        \\        pub fn init(item: T) @This() { return .{ .item = item }; }
        \\        pub fn get(self: @This(), key: E) T {
        \\            return if (@backingInt(key) == 1) self.item else .{ .n = 7 };
        \\        }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++ "const K = enum { b, a };";
    try tests.checkFiles(&s, &files, "start", 7);
}

test "a file initializer preserves a factory local result's captures" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn Box(comptime T: type) type { return struct { n: u8, const Tag = T; }; }
        \\fn Builder(comptime T: type) type {
        \\    const Payload = Box(T);
        \\    const Result = struct {
        \\        payload: Payload,
        \\        fn add(self: @This(), other: @This()) u8 { return self.payload.n + other.payload.n; }
        \\    };
        \\    return struct {
        \\        fn make(comptime n: u8) Result { return Result{ .payload = Payload{ .n = n } }; }
        \\    };
        \\}
        \\const a = Builder(u8).make(17);
    ;
    const tail = "export fn start() u8 { return a.add(b); }";
    try tests.checkSource(&s, head ++ "const b = Builder(u8).make(25);" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const b = Builder(i8).make(25);" ++ tail, "start"));
}

test "a comptime record with a borrowed slice preserves its enum tag" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u16) { short = 300, long = 500 };
        \\const View = struct { kind: Kind, name: []const u8 };
        \\const Names = struct {
        \\    short: ?u8,
        \\    fn view(self: *const Names) View {
        \\        if (self.short) |*p| return .{ .kind = .short, .name = @as(*const [1]u8, p) };
        \\        return .{ .kind = .long, .name = "long" };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const v = comptime Names.view(&.{ .short = 'h' });
        \\    if (v.kind != .short) return 1;
        \\    const copy = v.name[0..v.name.len].*;
        \\    return copy[0];
        \\}
    , "start", 'h');
}

test "a file receiver freezes nested byte views but rejects a local loan" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Inner = struct { views: [2][]const u8 };
        \\const R = struct {
        \\    inner: Inner,
        \\    table: [*]const []const u8,
        \\    fn get(self: R, i: usize) u8 {
        \\        if (self.inner.views[0].ptr != self.table[0].ptr) return 1;
        \\        return self.inner.views[i][1] + self.table[0][1];
        \\    }
        \\};
        \\fn make(comptime input: anytype) R {
        \\    var work: [2]u8 = .{ 7, input.n };
        \\    const first = work;
        \\    var rows: [1][]const u8 = undefined;
        \\    rows[0] = &first;
        \\    const table = rows;
        \\    work[1] = 17;
    ;
    const tail =
        \\    return R{ .inner = .{ .views = .{ &first, second } }, .table = &table };
        \\}
        \\const r = make(.{ .n = 35 });
        \\export fn start() u8 { return r.get(1); }
    ;
    try tests.checkSource(&s, head ++ "const copy = work; const second = &copy;" ++ tail, "start", 52);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "const second = &work;" ++ tail, "start"));
}

test "an immutable descriptor array lends the caller's slice through a factory alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Value = T;
        \\        values: [2]Value,
        \\        fn get(self: @This(), i: usize) Value { return self.values[i]; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const table = Table([]const u8){ .values = .{ "bad", "a*" } };
        \\    return table.get(1)[1];
        \\}
    , "start", 42);
}

test "a nested byte view can point at a call's array result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Inner = struct { text: []const u8 };
        \\const R = struct {
        \\    inner: Inner,
        \\    fn get(self: R) u8 { return self.inner.text[1]; }
        \\};
        \\fn bytes(n: u8) [2]u8 { return .{ 1, n }; }
        \\fn make(comptime input: anytype) R {
        \\    const text = &bytes(input.n);
        \\    return R{ .inner = .{ .text = text } };
        \\}
        \\const r = make(.{ .n = 42 });
        \\export fn start() u8 { return r.get(); }
    , "start", 42);
}

test "a file receiver forwards a nested comptime record and its array snapshots" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Inner = struct { p: [*]const u8 };
        \\const R = struct {
        \\    inner: *const Inner,
        \\    q: [*]const u8,
        \\    fn get(self: R, i: usize) u8 { return self.inner.p[i] + self.q[0]; }
        \\};
        \\inline fn make() R {
        \\    comptime {
        \\        var work: [2]u8 = .{ 1, 35 };
        \\        const first = work;
        \\        work[0] = 7;
        \\        const second = work;
        \\        return .{ .inner = &.{ .p = &first }, .q = &second };
        \\    }
        \\}
        \\const r = make();
        \\export fn start() u8 { return r.get(1); }
    , "start", 42);
}

test "comptime block selects a type info statement switch before folding returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn weight(comptime T: type) u8 {
        \\    comptime {
        \\        switch (@typeInfo(T)) {
        \\            .@"struct", .@"union" => {},
        \\            else => return 5,
        \\        }
        \\        return 37;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const a = comptime weight(struct {});
        \\    const b = comptime weight(u8);
        \\    return a - b;
        \\}
    , "start", 32);
}

test "comptime boolean switch builds a type list through the inline depth limit" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fill(comptime T: type, comptime types: []const type) bool {
        \\    if (types.len == 15) return true;
        \\    return switch (@typeInfo(T)) {
        \\        .int => fill(T, types ++ .{T}),
        \\        else => false,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    return if (comptime fill(u8, &.{})) 42 else 0;
        \\}
    , "start", 42);
}

test "comptime inline predicate selects a custom parser only when declared" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\inline fn hasFn(comptime T: type, comptime name: []const u8) bool {
        \\    if (!@hasDecl(T, name)) return false;
        \\    return @typeInfo(@TypeOf(@field(T, name))) == .@"fn";
        \\}
        \\fn parse(comptime T: type, n: u8) u8 {
        \\    if (hasFn(T, "jsonParse")) return T.jsonParse(n);
        \\    return n;
        \\}
        \\const Config = struct {
    ;
    const tail =
        \\};
        \\export fn start() u8 { return comptime parse(Config, 17); }
    ;
    try tests.checkSource(&s, head ++ tail, "start", 17);
    try tests.checkSource(&s, head ++ "pub fn jsonParse(n: u8) u8 { return n + 25; }" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ tail, "start", 17);
}

test "comptime reader can save its inline bytes through a context" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const State = struct { n: u8, saved: []u8 = undefined };
        \\const Handle = struct { ctx: *anyopaque };
        \\const Reader = struct { ctx: *anyopaque, bytes: [2]u8 };
        \\const Result = struct { value: u8 };
        \\fn read(h: Handle, r: *Reader) error{Empty}!Result {
        \\    const state: *State = @ptrCast(@alignCast(r.ctx));
        \\    const other: *State = @ptrCast(@alignCast(h.ctx));
    ;
    const tail =
        \\    return .{ .value = state.n + other.n + r.bytes[1] };
        \\}
        \\fn clear(r: *Reader) void { r.bytes[1] = 0; }
        \\fn run() u8 {
        \\    var state = State{ .n = 4 };
        \\    var other = State{ .n = 7 };
        \\    var r = Reader{ .ctx = &state, .bytes = .{ 12, 31 } };
        \\    defer clear(&r);
        \\    const result = read(.{ .ctx = &other }, &r) catch unreachable;
        \\    return result.value;
        \\}
        \\export fn start() u8 { return comptime run(); }
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "state.saved = &r.bytes;" ++ tail, "start", 42);
}

test "comptime slice pointer stores distinguish literal storage from a loan" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const State = struct { saved: []const u8 };
        \\const Sink = struct { ctx: *anyopaque };
        \\fn save(state: *State, data: []const u8) void { state.saved.ptr = data.ptr; }
        \\fn put(sink: Sink, bytes: []u8) void {
        \\    const state: *State = @ptrCast(@alignCast(sink.ctx));
        \\    bytes[0] = 17;
    ;
    const tail =
        \\}
        \\fn send(sink: Sink) void {
        \\    var scratch: [1]u8 = undefined;
        \\    put(sink, &scratch);
        \\}
        \\const Result = struct { view: ?[]const u8 };
        \\fn run() Result {
        \\    var state = State{ .saved = "!" };
        \\    send(.{ .ctx = &state });
        \\    return .{ .view = state.saved };
        \\}
        \\const saved = run();
        \\export fn start() u8 { return saved.view.?[0]; }
    ;
    try tests.checkSource(&s, head ++ "save(state, \"*\");" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "save(state, bytes);" ++ tail, "start"));
    // Only the final pointer escapes into the global.
    try tests.checkSource(&s, head ++ "save(state, \"*\"); save(state, bytes); save(state, \"A\");" ++ tail, "start", 65);
    try tests.checkSource(&s, head ++ "save(state, \"A\");" ++ tail, "start", 65);
}

test "comptime slice stores can read inner scratch after the call returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const State = struct { saved: []const u8 };
        \\const Sink = struct { ctx: *anyopaque };
        \\fn put(sink: Sink, bytes: []u8, data: []const u8) void {
        \\    const state: *State = @ptrCast(@alignCast(sink.ctx));
        \\    bytes[0] = data[0] + 1;
    ;
    const tail =
        \\}
        \\fn send(sink: Sink, data: []const u8) void {
        \\    var scratch: [1]u8 = undefined;
        \\    put(sink, &scratch, data);
        \\}
        \\fn use(data: []const u8) u8 {
        \\    var state = State{ .saved = "!" };
        \\    send(.{ .ctx = &state }, data);
        \\    return state.saved[0];
        \\}
        \\export fn start() u8 {
        \\    return comptime blk: {
        \\        var buf = [_]u8{ 3, 42 };
        \\        break :blk use(buf[1..]);
        \\    };
        \\}
    ;
    try tests.checkSource(&s, head ++ "state.saved.ptr = data.ptr;" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "state.saved.ptr = bytes.ptr;" ++ tail, "start", 43);
    try tests.checkSource(&s, head ++ "state.saved = bytes;" ++ tail, "start", 43);
    try tests.checkSource(&s, head ++ "const other = State{ .saved = data }; state.* = other;" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "const other = State{ .saved = bytes }; state.* = other;" ++ tail, "start", 43);
}

test "comptime scratch cannot back a runtime index or a global record" {
    const head =
        \\const Row = struct { text: []const u8 };
        \\fn send(state: *State) void {
        \\    var buf: [2]u8 = undefined;
        \\    buf[0] = 42;
        \\    buf[1] = 17;
        \\    save(state,
    ;
    const local =
        \\const State = struct { text: []const u8, row: Row, rows: [2]Row };
        \\fn make() State {
        \\    var state: State = .{ .text = "!", .row = .{ .text = "!" }, .rows = .{ .{ .text = "!" }, .{ .text = "!" } } };
        \\    send(&state);
        \\    return state;
        \\}
    ;
    const global =
        \\const State = struct { row: Row, items: [2][]const u8 };
        \\fn make() State {
        \\    var state: State = .{ .items = .{ "!", "!" }, .row = .{ .text = "!" } };
        \\    send(&state);
        \\    return state;
        \\}
    ;
    inline for (.{ local, global }, 0..) |source, index| {
        const paths = if (index == 0) .{ ".text", ".row.text", ".rows[1].text" } else .{ ".row.text", ".items[1]" };
        var s = Session.init(gpa);
        defer s.deinit();
        inline for (paths) |path| {
            const tail = "); } fn save(state: *State, data: []const u8) void { state" ++ path ++ " = data; }" ++ source;
            const runtime = if (index == 0)
                "fn read(i: usize) u8 { const saved = comptime make(); return saved" ++ path ++ "[i]; } export fn start() u8 { return read(0); }"
            else
                "const saved = make(); export fn start() u8 { return saved" ++ path ++ "[0]; }";
            try tests.checkSource(&s, head ++ "&buf" ++ tail ++ "export fn start() u8 { return comptime make()" ++ path ++ "[0]; }", "start", 42);
            try tests.checkSource(&s, head ++ "\"*\"" ++ tail ++ runtime, "start", 42);
            if (index == 0) {
                const bound = head ++ "&buf" ++ tail ++ "export fn start() u8 { const saved = comptime make(); return saved" ++ path;
                try tests.checkSource(&s, bound ++ "[1]; }", "start", 17);
                try testing.expectError(error.IndexOutOfBounds, s.begin(bound ++ "[2]; }", "start"));
                try tests.checkSource(&s, head ++ "&buf" ++ tail ++ "fn read(i: usize) u8 { const saved = comptime make(); return saved.rows[0].text[i]; } export fn start() u8 { return read(0); }", "start", 33);
                try testing.expectError(error.TypeMismatch, s.begin(head ++ "&buf" ++ tail ++ runtime, "start"));
                try testing.expectEqualStrings("runtime value contains reference to comptime var", s.diagnostic.?.reason.lowering);
            } else try testing.expectError(error.UnsupportedBody, s.begin(head ++ "&buf" ++ tail ++ runtime, "start"));
        }
    }
}

test "comptime callbacks may retain local bytes through an erased context" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const State = struct { n: u8, saved: []u8 = undefined };
        \\const Sink = struct {
        \\    context: *anyopaque,
        \\    write: *const fn (*anyopaque, []u8) void,
        \\    fn send(self: Sink, bytes: []u8) void { self.write(self.context, bytes); }
        \\};
        \\fn put(context: *anyopaque, bytes: []u8) void {
        \\    const state: *State = @ptrCast(@alignCast(context));
        \\    bytes[1] = state.n;
        \\    state.n += 2;
    ;
    const tail =
        \\}
        \\fn send(sink: Sink) u8 {
        \\    var bytes: [2]u8 = undefined;
        \\    sink.send(&bytes);
        \\    return bytes[1];
        \\}
        \\fn run() u8 {
        \\    var state = State{ .n = 20 };
        \\    const sink = Sink{ .context = &state, .write = put };
        \\    const written = send(sink);
        \\    return written + state.n;
        \\}
        \\export fn start() u8 { return comptime run(); }
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "state.saved = bytes;" ++ tail, "start", 42);
}

test "a non-retaining comptime call leaves the result free to own a snapshot" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const R = struct {
        \\    p: [*]const u8 = undefined,
        \\    n: u8 = 0,
        \\    fn fill(self: *R, bytes: []u8) void {
        \\        bytes[0] = 40;
        \\        self.n = 2;
        \\    }
        \\};
        \\inline fn make() R {
        \\    comptime {
        \\        var r = R{};
        \\        var work: [1]u8 = undefined;
        \\        r.fill(&work);
    ;
    const tail =
        \\        return r;
        \\    }
        \\}
        \\export fn start() u8 { const r = make(); return r.p[0] + r.n; }
    ;
    try tests.checkSource(&s, head ++ "const final = work; r.p = &final;" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "r.p = &work;" ++ tail, "start"));
}

test "nested tuple fields survive capture by a comptime block" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn read(comptime rows: anytype) u8 {
        \\    comptime {
        \\        const key = rows[1][0];
        \\        return key[1] + rows[0][1];
        \\    }
        \\}
        \\export fn start() u8 { return read(.{ .{ "ab", 9 }, .{ "c!", 1 } }); }
    , "start", 42);
}

test "scalar operations blame the undefined use even for shared references" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn start() u8 { ";
    const tail = " return 7; }";
    inline for (.{
        "const x = if (undefined) true else false; export fn start() usize { return @sizeOf(@TypeOf(x)); }",
        head ++ "const a: bool = undefined; if (a) {}" ++ tail,
        head ++ "if (2 == undefined) {}" ++ tail,
        head ++ "_ = undefined or true;" ++ tail,
        head ++ "_ = 1 + undefined;" ++ tail,
        head ++ "const a: u8 = undefined; _ = a + 1;" ++ tail,
        head ++ "const a: u8 = undefined; _ = 1 + a;" ++ tail,
        "comptime { const a: ?bool = undefined; _ = a orelse false; } " ++ head ++ tail,
    }, .{ 15, 55, 30, 28, 32, 53, 57, 46 }) |source, column| {
        try testing.expectError(error.Uninitialized, s.begin(source, "start"));
        try testing.expectEqual(column, s.diagnostic.?.location.column);
        try testing.expectEqualStrings("use of undefined value here causes illegal behavior", s.diagnostic.?.reason.lowering);
    }
    try tests.checkSource(&s,
        \\fn ignore(n: u8) void { _ = n == undefined; }
        \\comptime {
        \\    const present: ?bool = true;
        \\    _ = present orelse @compileError("dead");
        \\    const absent: ?bool = null;
        \\    _ = absent orelse false;
        \\}
        \\export fn start() u8 {
        \\    _ = false and undefined;
        \\    if (false) { _ = 1 + undefined; }
        \\    const a: u8 = undefined;
        \\    _ = a == a;
        \\    _ = a != 2;
        \\    _ = undefined == a;
        \\    _ = @as(u8, 1) +% undefined;
        \\    _ = undefined + @as(f32, 1);
        \\    ignore(2);
        \\    return if (a < 256) 7 else 0;
        \\}
    , "start", 7);
}

test "comptime traps diagnose the reached instruction and its caller" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "@trap()", "@breakpoint()", "unreachable", "asm volatile (\"nop\")", "@panic(\"stopped\")" }, .{
        "encountered @trap at comptime",
        "encountered @breakpoint at comptime",
        "reached unreachable code",
        "unable to evaluate comptime expression",
        "encountered @panic at comptime: stopped",
    }, 0..) |op, message, i| {
        const head = "fn run(ok: bool) void { if (ok) " ++ op ++ "; }\nexport fn start() u8 { comptime run(";
        const tail = "); return 7; }";
        try tests.checkSource(&s, head ++ "false" ++ tail, "start", 7);
        try testing.expectError(error.ReachedUnreachable, s.begin(head ++ "true" ++ tail, "start"));
        const d = s.diagnostic.?;
        try testing.expect(d.reason == .lowering);
        try testing.expectEqualStrings(message, d.reason.lowering);
        try testing.expectEqual(1, d.location.line);
        try testing.expectEqual(33, d.location.column);
        try testing.expectEqual(if (i == 3) 2 else 1, d.notes.len);
        try testing.expectEqual(2, d.notes[0].location.line);
        try testing.expectEqual(36, d.notes[0].location.column);
        try testing.expectEqualStrings(if (i == 3) "called at comptime from here" else "called at comptime here", d.notes[0].message);
        if (i == 3) try testing.expectEqualStrings("'comptime' keyword forces comptime evaluation", d.notes[1].message);
        _ = try s.request("root.zig", null);
        try testing.expectError(error.ReachedUnreachable, s.supply("export fn start() void { comptime " ++ op ++ "; }"));
        try testing.expectEqualStrings(message, s.diagnostic.?.reason.lowering);
        try testing.expectEqual(35, s.diagnostic.?.location.column);
        const guard = "fn flag() bool { return ";
        const body = "; } export fn start() u8 { comptime { if (flag()) " ++ op ++ "; } return 9; }";
        try tests.checkSource(&s, guard ++ "false" ++ body, "start", 9);
        try testing.expectError(error.ReachedUnreachable, s.begin(guard ++ "true" ++ body, "start"));
        try testing.expectEqualStrings(message, s.diagnostic.?.reason.lowering);
    }
}

test "comptime panic reads the selected bytes and rejects a by-value array" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const msg = \"(stopped)\"; export fn start() void { comptime @panic(";
    _ = try s.request("root.zig", null);
    try testing.expectError(error.ReachedUnreachable, s.supply(head ++ "msg[1..8]); }"));
    try testing.expectEqualStrings("encountered @panic at comptime: stopped", s.diagnostic.?.reason.lowering);
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(head ++ "msg.*); }"));
    try testing.expectEqualStrings("array literal requires address-of operator (&) to coerce to slice type '[]const u8'", s.diagnostic.?.reason.lowering);
}

test "only executing an assembly expression at comptime fails" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "fn flag() bool { return ";
    const body =
        \\; }
        \\fn get() u8 {
        \\    const x: u8 = if (flag()) asm volatile ("mov $42, %[dst]" : [dst] "=r" (-> u8)) else 7;
        \\    return x;
        \\}
        \\export fn start() u8 { return
    ;
    try tests.checkSource(&s, head ++ "false" ++ body ++ " comptime get(); }", "start", 7);
    try testing.expectError(error.ReachedUnreachable, s.begin(head ++ "true" ++ body ++ " comptime get(); }", "start"));
    try testing.expectEqual(3, s.diagnostic.?.location.line);
    try tests.checkSource(&s, head ++ "true" ++ body ++ " get(); }", "start", 42);
}

test "comptime reports the undefined operand at its use, not its storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "comptime {\n    var x: u8 = undefined;\n    _ = &x;\n    ";
    const tail = ";\n}\nexport fn start() u8 { return 7; }";
    inline for (.{ "x += 1", "_ = 9 + x", "_ = @shlExact(x, 2)" }, .{ 5, 13, 19 }) |expr, column| {
        try testing.expectError(error.Uninitialized, s.begin(head ++ expr ++ tail, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqual(4, d.location.line);
        try testing.expectEqual(column, d.location.column);
        try testing.expectEqualStrings("use of undefined value here causes illegal behavior", d.reason.lowering);
    }
    const negate = "comptime { const x: i8 = undefined; _ = -x" ++ tail;
    try testing.expectError(error.Uninitialized, s.begin(negate, "start"));
    const span = s.diagnostic.?.span;
    try testing.expectEqualStrings("x", negate[span.start..span.end]);
    try tests.checkSource(&s, head ++ "x = 2; x += 1" ++ tail, "start", 7);
}

test "a returning comptime block stores and indexes slice descriptors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn read() u8 {
        \\    comptime {
        \\        var keys: [2][]const u8 = undefined;
        \\        keys[0] = "!";
        \\        keys[1] = "ab*";
        \\        return keys[1][2];
        \\    }
        \\}
        \\export fn start() u8 { return read(); }
    , "start", 42);
}

test "an expanded helper fills a comptime descriptor table across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Row = struct { []const u8, u8 };
        \\fn fill(rows: anytype, out: [][]const u8) void {
        \\    for (rows, 0..) |row, i| out[i] = row.@"0";
        \\}
        \\inline fn select(comptime rows: anytype) u8 {
        \\    comptime {
        \\        var out: [rows.len][]const u8 = undefined;
        \\        fill(rows, &out);
        \\        return out[1][1];
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const rows = [_]Row{ .{ "red", 1 }, .{ "b
    ;
    const tail =
        \\", 2 } };
        \\    return select(rows);
        \\}
    ;
    try tests.checkSource(&s, head ++ "*" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "!" ++ tail, "start", 33);
}

test "a comptime tuple length does not capture the runtime fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(n: u8) u8 {
        \\    const rows = .{ .{ "one", n }, .{ "two", n + 1 } };
        \\    comptime {
        \\        if (rows.len != 2) unreachable;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return read(42); }
    , "start", 42);
}

test "a returning comptime block mutates an inferred record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { a: u8 = 5, b: u8 = 7 };
        \\inline fn make() Pair {
        \\    comptime {
        \\        var pair = Pair{};
        \\        pair.b += pair.a;
        \\        return pair;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const result = make();
        \\    return result.a * 6 + result.b;
        \\}
    , "start", 42);
}

test "a sibling constant method uses its constructor's lexical scope" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Map = struct {
        \\    key: u8,
        \\    fn get(self: Map, key: u8) u8 { return if (key == self.key) 42 else 0; }
        \\};
        \\const Owner = struct {
        \\    fn make() Map {
        \\        if (!@inComptime()) unreachable;
        \\        return .{ .key = 3 };
        \\    }
        \\    const map = make();
        \\    fn lookup(k: u8) u8 { return map.get(k); }
        \\};
        \\export fn start() u8 { return Owner.lookup(3) + Owner.lookup(4) * 2; }
    , "start", 42);
}

test "a comptime result loop reads each new typed local value" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn digits() comptime_int {
        \\    var n: u8 = 19;
        \\    var count: u8 = 0;
        \\    while (n != 0) : (n >>= 1) count += 1;
        \\    return count;
        \\}
        \\export fn start() u8 { return digits(); }
    , "start", 5);
    try tests.checkSource(&s,
        \\fn square(comptime n: comptime_int) comptime_int {
        \\    var result = 3;
        \\    for (0..n) |_| { result *= result; }
        \\    return result;
        \\}
        \\export fn start() u16 { return square(0) + square(3); }
    , "start", 6564);
}

test "folded loops carry wrapped pairs and count bits across the word boundary" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn distance() comptime_int {
        \\    var high: u80 = 0;
        \\    high -%= 1;
        \\    var bits = high +% 0x5_0000_0000_0000_0401;
        \\    var total: u8 = 0;
        \\    while (bits != 0) {
        \\        const zeros = @ctz(bits);
        \\        total += zeros;
        \\        bits >>= @intCast(zeros);
        \\        bits -%= 1;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return distance(); }
    , "start", 66);
}

fn checkConvention(comptime declaration: []const u8, column: u32, message: []const u8) !void {
    var s = Session.init(gpa);
    defer s.deinit();
    const source = declaration ++ "\nexport fn start() u8 { return 42; }";
    try tests.checkSource(&s, source, "start", 42);
    try testing.expectError(error.UnsupportedCallConv, s.begin(source ++ "\ncomptime { _ = foo; }", "start"));
    const d = s.diagnostic.?;
    try testing.expectEqual(1, d.location.line);
    try testing.expectEqual(column, d.location.column);
    try testing.expectEqualStrings(message, d.reason.lowering);
    if (std.mem.find(u8, declaration, "...") != null) {
        try testing.expectEqual(1, d.notes.len);
        try testing.expectEqualStrings("supported calling conventions: 'x86_64_sysv', 'x86_64_x32', 'x86_64_win'", d.notes[0].message);
    }
}

test "variadic function values require a compatible convention on demand" {
    try checkConvention("fn foo(...) void {}", 8, "variadic function does not support 'auto' calling convention");
    try checkConvention("inline fn foo(...) void {}", 15, "variadic function does not support 'inline' calling convention");
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn foo(...) callconv(.c) void {}
        \\comptime { _ = foo; }
        \\export fn start() u8 { return 42; }
    , "start", 42);
}

test "noinline function values reject the inline convention on demand" {
    try checkConvention("noinline fn foo() callconv(.@\"inline\") void {}", 29, "'noinline' function cannot have calling convention 'inline'");
}

test "calling conventions check the target architecture on demand" {
    try checkConvention("fn foo() callconv(.avr_signal) void {}", 20, "calling convention 'avr_signal' only available on architectures 'avr'");
    var s = Session.init(gpa);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("root.zig", null);
    try testing.expectError(error.UnsupportedCallConv, s.supply(
        \\export fn entry2() callconv(.{ .arm_aapcs = .{} }) void {}
        \\export fn entry3() callconv(.avr_signal) void {}
    ));
    try testing.expectEqual(30, s.diagnostic.?.location.column);
    try testing.expectEqualStrings("calling convention 'arm_aapcs' only available on architectures 'arm', 'armeb', 'thumb', 'thumbeb'", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(2, s.diagnosticAt(1).?.location.line);
    try testing.expectEqualStrings("calling convention 'avr_signal' only available on architectures 'avr'", s.diagnosticAt(1).?.reason.lowering);
    _ = try s.request("root.zig", null);
    try testing.expectError(error.UnsupportedCallConv, s.supply(
        \\const Fn = fn () callconv(.{ .x86_stdcall = .{} }) void;
        \\export fn entry() void { const a: Fn = undefined; _ = a; }
    ));
    try testing.expectEqual(1, s.diagnostic.?.location.line);
    try testing.expectEqual(28, s.diagnostic.?.location.column);
    try testing.expectEqualStrings("calling convention 'x86_stdcall' only available on architectures 'x86'", s.diagnostic.?.reason.lowering);
}

test "calling conventions validate interrupt slots before target support" {
    const cc = " callconv(.{ .x86_64_interrupt = .{} }) ";
    try checkConvention("fn foo(_: u32)" ++ cc ++ "void {}", 8, "first parameter of function with 'x86_64_interrupt' calling convention must be a pointer type");
    try checkConvention("fn foo(_: *u8, _: u32)" ++ cc ++ "void {}", 16, "second parameter of function with 'x86_64_interrupt' calling convention must be a 64-bit integer");
    try checkConvention("fn foo(_: *u8, _: u64, _: u8)" ++ cc ++ "void {}", 24, "'x86_64_interrupt' calling convention supports up to 2 parameters, found 3");
    try checkConvention("fn foo()" ++ cc ++ "u32 { return 1; }", 9 + cc.len, "function with calling convention 'x86_64_interrupt' must return 'void' or 'noreturn'");
    try checkConvention("fn foo(_: *u8, _: f64)" ++ cc ++ "void {}", 34, "calling convention 'x86_64_interrupt' not supported by compiler backend 'stage2_x86_64'");
    try checkConvention("fn foo(_: u8) callconv(.avr_signal) void {}", 8, "parameters are not allowed with 'avr_signal' calling convention");
}

test "calling conventions cannot read a runtime global" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectError(error.UnsupportedCallConv, s.supply(
        \\var mode: @import("std").builtin.CallingConvention = .c;
        \\export fn entry() callconv(mode) void {}
    ));
    const d = s.diagnostic.?;
    try testing.expectEqual(28, d.location.column);
    try testing.expectEqualStrings("unable to resolve comptime value", d.reason.lowering);
    try testing.expectEqualStrings("calling convention must be comptime-known", d.notes[0].message);
}

test "calling conventions compare the incoming stack guarantee on exported pointers" {
    try checkConvention("fn foo() callconv(.{ .x86_64_sysv = .{ .incoming_stack_alignment = 24 } }) void {}", 20, "calling convention incoming stack alignment '24' is not a power of two");
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\fn f() callconv(.{ .x86_64_sysv = .{ .incoming_stack_alignment = 64 } }) void {}
        \\const Handler = *const fn () callconv(.c) void;
        \\export var ptr: Handler = &f;
    ));
    const d = s.diagnostic.?;
    try testing.expectEqual(27, d.location.column);
    try testing.expectEqualStrings("expected type '*const fn () callconv(.c) void', found '*const fn () callconv(.{ .x86_64_sysv = .{ .incoming_stack_alignment = 64 } }) void'", d.reason.lowering);
    try testing.expectEqual(2, d.notes.len);
    try testing.expectEqualStrings("calling convention 'x86_64_sysv' cannot cast into calling convention 'x86_64_sysv'", d.notes[1].message);
}

test "a sibling table checks every comptime index against the parameter width" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Types = struct { pub fn Result(T: type) type { return T; } };
        \\const Table = struct {
        \\    fn widen(n: u2) u8 { return @as(u8, n) + 10; }
        \\    const values = blk: {
        \\        var out: [
    ;
    const suffix =
        \\]u8 = undefined;
        \\        for (0.., &out) |i, *v| v.* = widen(i);
        \\        break :blk out;
        \\    };
        \\    fn get(i: usize) Types.Result(u8) { return values[i]; }
        \\};
        \\export fn start() u8 { return Table.get(3); }
    ;
    try tests.checkSource(&s, prefix ++ "4" ++ suffix, "start", 13);
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "5" ++ suffix, "start"));
}

test "explicit comptime conditions short circuit nested boolean operands" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const enabled = true;
        \\fn dead() bool { @compileError("unreachable operand"); }
        \\export fn start() u8 {
        \\    if (comptime !enabled and dead()) return 1;
        \\    if (comptime (enabled and !enabled) or !enabled) return 2;
        \\    if (comptime enabled and (enabled or dead())) return 42;
        \\    return 3;
        \\}
    , "start", 42);
}

test "comptime calls capture terminated slice fields only from known storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const get = "fn get(x: u64) u64 { return x; }\n";
    try tests.checkSource(&s, get ++
        \\const Field = struct { name: [:0]const u8, value: comptime_int };
        \\export fn start() u64 {
        \\    const f = Field{ .name = "abc", .value = 23 };
        \\    return comptime get(f.value + f.name.len + f.name[1]);
        \\}
    , "start", 124);
    try testing.expectError(error.RuntimeArgument, s.compile(get ++
        \\fn read(name: [:0]const u8) u64 {
        \\    const f = .{ .name = name, .value = 23 };
        \\    return comptime get(f.name[1]);
        \\}
        \\export fn start() u64 { return read("abc"); }
    , "start"));
}

test "comptime arrays store records with string and arbitrary precision fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Field = struct { name: [:0]const u8, value: comptime_int };
        \\export fn start() u8 {
        \\    comptime {
        \\        var a: [2]Field = undefined;
        \\        const e = @typeInfo(enum(i8) { xyz = 11, q = -3 }).@"enum";
        \\        for (e.field_names, e.field_values, &a) |name, value, *row| {
        \\            row.* = .{ .value = value, .name = name };
        \\        }
        \\        const b = a;
        \\        a[1] = .{ .name = "ab", .value = 1 << 90 };
        \\        a[0] = .{ .value = -7, .name = "x" };
        \\        if (b[1].value != -3 or b[0].name.len != 3) @compileError("bad copy");
        \\        if (a[1].value != 1 << 90 or a[0].name.len != 1) @compileError("bad row");
        \\    }
        \\    return 42;
        \\}
    , "start", 42);
}

test "a sibling context borrows both string descriptors and comptime record slots" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Meta = struct { T: type, n: u8 };
        \\fn Map(comptime V: type) type {
        \\    return struct {
        \\        const Context = struct { keys: [][]const u8, vals: []V };
        \\        fn put(keys: [][]const u8, vals: []V, item: anytype) void {
        \\            keys[0] = "ab";
        \\            vals[0] = item;
        \\            update(Context{ .keys = keys, .vals = vals });
        \\        }
        \\        fn update(ctx: anytype) void {
        \\            if (ctx.vals[0].n != 40) @compileError("bad row");
        \\            var n = ctx.keys[0].len;
        \\            if (n > 1) {
        \\                while (n > 1) {
        \\                    n -= 1;
        \\                    for (0..n) |_| ctx.keys[1] = ctx.keys[0];
        \\                }
        \\            }
        \\        }
        \\        inline fn run(comptime item: anytype) u8 {
        \\            comptime {
        \\                var keys: [2][]const u8 = undefined;
        \\                var vals: [2]V = undefined;
        \\                put(&keys, &vals, item);
        \\                return @intCast(vals[0].n + keys[1].len);
        \\            }
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Map(Meta).run(Meta{ .T = u16, .n = 40 }); }
    , "start", 42);
}

test "a comptime switch lends records to a comparator and swaps whole rows across files" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Item = struct { name: [:0]const u8, n: comptime_int };
        \\const Other = struct { name: [:0]const u8, n: comptime_int };
        \\fn less(_: void, a: Item, b: Item) bool { return a.n < b.n; }
        \\inline fn pick(T: type) []const u8 {
        \\    return comptime switch (@typeInfo(T)) {
        \\        .int => blk: {
        \\            var a: [3]Item = undefined;
        \\            a[0] = .{ .name = "high", .n = 1 << 90 };
        \\            a[1] = .{ .name = "q", .n = -13 };
        \\            a[2] = .{ .name = "mid", .n = 8 };
        \\            const before = a;
        \\            @import("helper.zig").edit(
    ;
    const tail =
        \\, &a, {}, less);
        \\            if (a[0].n != -13 or a[1].n != 1 << 87 or a[2].n != 1 << 90) @compileError("wrong order");
        \\            if (a[0].name.len != 1 or a[1].name.len != 3 or a[2].name.len != 4) @compileError("wrong names");
        \\            if (before[1].n != -13) @compileError("aliased copy");
        \\            for (a[0..2], a[1..]) |l, r| {
        \\                if (l.n >= r.n) @compileError("bad pair");
        \\            }
        \\            break :blk "*";
        \\        },
        \\        else => @compileError("wrong arm"),
        \\    };
        \\}
        \\export fn start() u8 { return pick(u8)[0]; }
    ;
    const helper =
        \\pub fn edit(comptime T: type, a: []T, ctx: anytype, comptime cmp: fn (@TypeOf(ctx), T, T) bool) void {
        \\    write(T, a, ctx, cmp);
        \\}
        \\fn write(comptime T: type, a: []T, ctx: anytype, comptime cmp: fn (@TypeOf(ctx), T, T) bool) void {
        \\    const Context = struct {
        \\        items: []T, sub: @TypeOf(ctx),
        \\        pub fn step(self: @This(), i: usize) void {
        \\            if (cmp(self.sub, self.items[i], self.items[i - 1])) swap(T, &self.items[i], &self.items[i - 1]);
        \\        }
        \\    };
        \\    use(Context{ .items = a, .sub = ctx });
        \\    if (a[1].n != 8) @compileError("wrong middle");
        \\    a[1] = .{ .name = "mid", .n = 1 << 87 };
        \\}
        \\fn swap(comptime T: type, a: *T, b: *T) void {
        \\    const tmp = a.*;
        \\    a.* = b.*;
        \\    b.* = tmp;
        \\}
        \\fn use(c: anytype) void {
        \\    var i: usize = 1;
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "Item" ++ tail },
        .{ .path = "helper.zig", .bytes = helper ++ " while (i < 3) : (i += 1) c.step(i); }" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = helper ++ " for (0..2) |_| { c.step(i); i += 1; } }";
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = helper ++ " for (0..3) |_| { c.step(i); i += 1; } }";
    try testing.expectError(error.IndexOutOfBounds, s.beginFiles(&files, "start"));
    files[1].bytes = helper ++ " while (i < 3) : (i += 1) c.step(i); }";
    files[0].bytes = root ++ "Other" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a selected comptime arm rebinds a slice using a typed local in a nested call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn index(n: u64) usize { return @intCast(n); }
        \\inline fn pick(T: type) []const u8 {
        \\    return comptime switch (@typeInfo(T)) {
        \\        .int => blk: {
        \\            var s: []const u8 = "abc";
        \\            var i: u64 = 1;
        \\            i += 1;
        \\            s = s[index(i)..];
        \\            break :blk s;
        \\        },
        \\        else => unreachable,
        \\    };
        \\}
        \\export fn start() u8 { return pick(u8)[0]; }
    , "start", 'c');
}

test "comptime record arrays copy fields without rebasing pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const Node = struct { next: ?*
    ;
    const body =
        \\@This() = null, n: u8 = 3 };
        \\    comptime var a = [_]Node{ .{ .n = 5 }, .{} };
        \\    a[0].next = &a[1];
        \\    const b = a;
    ;
    const head = prefix ++ "const " ++ body;
    try tests.checkSource(&s, head ++
        \\    if (b[0].next.? != &a[1]) return 1;
        \\    if (b[0].next.? == &b[1]) return 2;
        \\    if (b[1].next != null) return 4;
        \\    if (b[0].n != 5) return 6;
        \\    a[1].n = 8;
        \\    a[0].next = null;
        \\    return b[0].next.?.n + b[1].n;
        \\}
    , "start", 11);
    const write =
        \\    b[0].next.?.n = 21;
        \\    return a[1].n + b[1].n;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ body ++ write, "start", 24);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ write, "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(head ++
        \\    var leaked = b;
        \\    _ = &leaked;
        \\    return leaked[1].n;
        \\}
    , "start"));
    try tests.checkSource(&s, head ++
        \\    a[0].next = null;
        \\    var safe = a;
        \\    safe[1].n = 7;
        \\    return safe[1].n + b[1].n;
        \\}
    , "start", 10);
}

test "type-producing calls lend comptime integer slices to expanded helpers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const E = enum(i8) { a = 9, b = -2, c = 3 };
        \\fn swap(
    ;
    const body =
        \\) void {
        \\    const tmp = items[0];
        \\    items[0] = items[items.len - 1];
        \\    items[items.len - 1] = tmp;
        \\}
        \\fn Select(comptime T: type) type {
        \\    var values = @typeInfo(T).@"enum".field_values[0..3].*;
        \\    const before = values;
        \\    swap(
    ;
    const end =
        \\values[1..]);
        \\    if (values[0] != 9 or values[1] != 3 or values[2] != -2) @compileError("wrong swap");
        \\    if (before[1] != -2 or before[2] != 3) @compileError("aliased copy");
        \\    return u32;
        \\}
        \\export fn start() usize { return @sizeOf(Select(E)); }
    ;
    try tests.checkSource(&s, head ++ "comptime T: type, items: []T" ++ body ++ "comptime_int, " ++ end, "start", 4);
    try tests.checkSource(&s, head ++ "items: []comptime_int" ++ body ++ end, "start", 4);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "items: []const comptime_int" ++ body ++ end, "start"));
}

test "a call guarded continue skips the rest of both unrolled loops" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn same(a: []const u8, b: []const u8) bool { return a.len == b.len; }
        \\const Row = struct { a: u8, bb: u8 };
        \\comptime {
        \\    const names = @typeInfo(Row).@"struct".field_names;
        \\    var hits: usize = 0;
        \\    outer: for (names) |a| {
        \\        for (names) |b| {
        \\            hits += 1;
        \\            if (same(a, b)) continue :outer;
        \\        }
        \\        hits += 100;
        \\    }
        \\    if (hits != 3) @compileError("wrong target");
        \\}
        \\export fn start() u8 { return 42; }
    , "start", 42);
}

test "a regular unrolled loop can continue the outer reflected loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { a: u8, bb: u8 };
        \\comptime {
        \\    const names = @typeInfo(Row).@"struct".field_names;
        \\    var hits: usize = 0;
        \\    outer: for (names) |a| {
        \\        hits += 1;
        \\        for (names) |b| {
        \\            if (a.len == b.len) continue :outer;
        \\        }
        \\        hits += 100;
        \\    }
        \\    if (hits != 2) @compileError("wrong target");
        \\}
        \\export fn start() u8 { return 42; }
    , "start", 42);
}

test "a borrowed comptime slice uses the pivot written before the comparison" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn swap(comptime T: type, a: *T, b: *T) void {
        \\    const tmp = a.*;
        \\    a.* = b.*;
        \\    b.* = tmp;
        \\}
        \\fn less(_: void, a: comptime_int, b: comptime_int) bool { return a < b; }
        \\fn move(c: anytype, pivot: *usize) void {
        \\    pivot.* = 2;
        \\    c.exchange(pivot.*);
        \\}
        \\fn sort(comptime T: type, items: []T) void {
        \\    const C = struct {
        \\        data: []T,
        \\        pub fn exchange(c: @This(), i: usize) void {
        \\            if (less({}, c.data[i], c.data[0])) swap(T, &c.data[0], &c.data[i]);
        \\        }
        \\    };
        \\    var pivot: usize = 1;
        \\    move(C{ .data = items }, &pivot);
        \\}
        \\fn Select(comptime T: type) type {
        \\    var values = @typeInfo(T).@"enum".field_values[0..3].*;
        \\    sort(comptime_int, &values);
        \\    if (values[0] != 3 or values[1] != 5 or values[2] != 9) @compileError("wrong pivot");
        \\    return u32;
        \\}
        \\export fn start() usize { return @sizeOf(Select(enum(u8) { a = 9, b = 5, c = 3 })); }
    , "start", 4);
}

test "for reads signed comptime integers through a shared slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = enum(i8) { a = -2, b = -1, c = 4 };
        \\fn change(items: []comptime_int) void {
        \\    for (items, 0..) |n, i| {
        \\        items[i] = n * 3;
        \\    }
        \\}
        \\fn Select(comptime T: type) type {
        \\    var values = @typeInfo(T).@"enum".field_values[0..3].*;
        \\    change(&values);
        \\    if (values[0] != -6 or values[1] != -3 or values[2] != 12) @compileError("bad capture");
        \\    return u32;
        \\}
        \\export fn start() usize { return @sizeOf(Select(E)); }
    ;
    try tests.checkSource(&s, source, "start", 4);
}

test "comptime enum arrays preserve sparse signed tags and element identity across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const E = enum(i16) { none, left = -513, right = ";
    const other = " }; const Other = enum(i16) { none, left = -513, right = 1025 }; fn read(x: ";
    const body =
        \\) i16 { return @backingInt(x); }
        \\export fn start() i16 {
        \\    const a = comptime blk: {
        \\        const names = @typeInfo(E).@"enum".field_names[1..];
        \\        var values: [names.len]E = undefined;
        \\        for (names, 0..) |name, i| values[i] = @field(E, name);
        \\        break :blk values;
        \\    };
        \\    return read(a[0]) + 2 * read(a[1]);
        \\}
    ;
    try tests.checkSource(&s, head ++ "1025" ++ other ++ "E" ++ body, "start", 1537);
    try tests.checkSource(&s, head ++ "1501" ++ other ++ "E" ++ body, "start", 2489);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "1025" ++ other ++ "Other" ++ body, "start"));
    try testing.expectEqualStrings("incompatible enum types from distinct declarations", s.diagnostic.?.reason.lowering);
}

test "comptime enum arrays keep the element count without storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const E = enum { only };
        \\export fn start() usize {
        \\    const a = comptime blk: {
        \\        const names = @typeInfo(E).@"enum".field_names[
    ;
    const tail =
        \\..];
        \\        var values: [names.len]E = undefined;
        \\        for (names, 0..) |name, i| values[i] = @field(E, name);
        \\        break :blk values;
        \\    };
        \\    return a.len;
        \\}
    ;
    try tests.checkSource(&s, head ++ "0" ++ tail, "start", 1);
    try tests.checkSource(&s, head ++ "1" ++ tail, "start", 0);
}

test "a returned comptime enum slice keeps its signed tags after the helper exits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const E = enum(i16) { a = -513, b = 9, c = 1025 };
        \\inline fn recover(comptime T: type, comptime tags: []const comptime_int) []const T {
        \\    comptime {
        \\        var tmp: [tags.len]T = undefined;
        \\        for (&tmp, tags) |*out, tag| {
        \\            out.* = @fromBackingInt(@intCast(tag));
        \\        }
        \\        const final = tmp;
        \\        return &final;
        \\    }
        \\}
        \\fn Select(comptime T: type) type {
        \\    var tags = @typeInfo(T).@"enum".field_values[0..3].*;
        \\    tags[1] =
    ;
    const tail =
        \\;
        \\    const keys = recover(T, &tags);
        \\    if (keys.len != 3 or keys[0] != .a or keys[1] != .c) @compileError("wrong tags");
        \\    return u32;
        \\}
        \\export fn start() usize { return @sizeOf(Select(E)); }
    ;
    try tests.checkSource(&s, head ++ "tags[2]" ++ tail, "start", 4);
    try testing.expectError(error.InvalidEnumTag, s.begin(head ++ "10" ++ tail, "start"));
}

test "tuple iterations write independent rows of a zero-initialized record array" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const std = @import("std");
        \\export fn start() u8 {
        \\    const Row = struct { cells: [4]u8 = std.mem.zeroes([4]u8) };
        \\    const Grid = struct { rows: [3]Row = std.mem.zeroes([3]Row) };
        \\    return comptime blk: {
        \\        var grid = Grid{};
        \\        for (.{ 2, 1 }) |i| grid.rows[i].cells[i + 1] = i;
        \\        break :blk grid.rows[1].cells[2] * 10 + grid.rows[2].cells[3] + grid.rows[2].cells[2] * 30 + grid.rows[0].cells[3];
        \\    };
        \\}
    , "start", 12);
}

test "comptime loop exhaustion returns while a labeled break supplies its index" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\inline fn find(a: anytype, b: @TypeOf(a)) usize {
        \\    const pos: usize = pos: {
        \\        var i: usize = 0;
        \\        while (i < a.x.len) : (i += 1) {
        \\            if (a.x[i] != b.x[i]) break :pos i;
        \\        }
        \\        break :pos if (a.x.len == b.x.len) return 17 else i;
        \\    };
        \\    return pos;
        \\}
        \\const R = struct { x: [3]u8 };
        \\export fn start() usize {
        \\    return comptime find(R{ .x = .{ 3, 4, 5 } }, R{ .x = .{ 3,
    ;
    try tests.checkSource(&s, body ++ "4,5 } }); }", "start", 17);
    try tests.checkSource(&s, body ++ "6,5 } }); }", "start", 1);
}

test "comptime loop exhaustion in a callee reads the caller's slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn find(a: []const u8, b: []const u8) usize {
        \\    const pos: usize = pos: {
        \\        var i: usize = 0;
        \\        while (i < a.len) : (i += 1) {
        \\            if (a[i] != b[i]) break :pos i;
        \\        }
        \\        break :pos if (a.len == b.len) return 17 else i;
        \\    };
        \\    return pos;
        \\}
        \\export fn start() usize { return comptime find("ab",
    ;
    try tests.checkSource(&s, body ++ "\"ab\"); }", "start", 17);
    try tests.checkSource(&s, body ++ "\"ac\"); }", "start", 1);
}

test "comptime array rows survive subsequent calls and preserve name order" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn start() u8 {
        \\    const A = enum { a, pub fn ax() void {} };
        \\    const B = enum { b, pub fn bz() void {} };
        \\    const S = struct {
        \\        fn names(comptime T: type) []const [:0]const u8 {
        \\            return @typeInfo(T).@"enum".decl_names;
        \\        }
        \\    };
        \\    const rows = comptime [_][]const [:0]const u8{
    ;
    const end = "}; return rows[0][0][1] + rows[1][0][0]; }";
    try tests.checkSource(&s, body ++ "S.names(A), S.names(B)" ++ end, "start", 'x' + 'b');
    try tests.checkSource(&s, body ++ "S.names(B), S.names(A)" ++ end, "start", 'z' + 'a');
}

test "labeled inline body keeps its break target and named field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { x: u8 };
        \\export fn start() u8 {
        \\    var r = R{ .x = 41 };
        \\    defer r.x = 0;
        \\    var i: u8 = 0;
        \\    while (i < 1) : (i += 1) {
        \\        inline for (0..2) |j| skip: {
        \\            if (j == 1) continue;
        \\            if (i == 2) break :skip;
        \\            const name = "x".*;
        \\            @field(r, &name) +|= 1;
        \\        }
        \\    }
        \\    return r.x;
        \\}
    , "start", 42);
}

test "inline for reflects imported record slice names across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const header =
        \\pub const Row = struct { name: []const u8, kind: enum { a, b }, active: bool };
        \\pub const rows: []const Row = &.{
        \\    .{ .name = "one", .kind = .a, .active = false },
        \\    .{ .name =
    ;
    const tail = ", .kind = .b, .active = true }, };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const config = @import("rows.zig");
        \\export fn start() u8 {
        \\    const Values = struct { one: u8 = 7, two: u8 = 35 };
        \\    var values: Values = .{};
        \\    var sum: u8 = 0;
        \\    inline for (config.rows) |row| {
        \\        const field = &@field(values, row.name);
        \\        sum += field.*;
        \\    }
        \\    return sum;
        \\}
        },
        .{ .path = "rows.zig", .bytes = header ++ "\"two\"" ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = header ++ "\"one\"" ++ tail;
    try tests.checkFiles(&s, &files, "start", 14);
}

test "comptime loops read a file constant slice of named records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { name: []const u8, kind: enum { a, b }, active: bool };
        \\const rows: []const Row = &.{
        \\    .{ .name = "one", .kind = .a, .active = false },
        \\    .{ .name = "two!", .kind = .b, .active = true },
        \\};
        \\comptime {
        \\    var sum: usize = 0;
        \\    for (rows) |row| sum += row.name.len;
        \\    if (sum != 7) @compileError("bad length");
        \\}
        \\export fn start() u8 { return 42; }
    , "start", 42);
}

test "inline iteration captures each frozen row for a comptime method" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Entry(comptime T: type) type {
        \\    return struct {
        \\        name: T,
        \\        fn size(r: *const @This()) u8 { return @intCast(r.name.len); }
        \\    };
        \\}
        \\fn rows(comptime n: usize) [n]Entry([]const u8) {
        \\    var a: [n]Entry([]const u8) = undefined;
        \\    a[0] = .{ .name = "x" };
        \\    a[1] = .{ .name = "abcd" };
        \\    return a;
        \\}
        \\fn sum(comptime entries: []const Entry([]const u8)) u8 {
        \\    var n: u8 = 0;
        \\    inline for (entries) |entry| n += comptime entry.size();
        \\    inline for (entries) |*entry| n += comptime entry.size();
        \\    return n;
        \\}
        \\export fn start() u8 { const entries = comptime rows(2); return sum(&entries); }
    , "start", 10);
}

test "a guarded continue bypasses a computed terminal compile error" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn ok(name: []const u8) bool { return name.len < 3; }
        \\fn message(name: []const u8) []const u8 { return name; }
        \\const Row = struct { a: u8,
    ;
    const tail =
        \\: u8 };
        \\comptime {
        \\    for (@typeInfo(Row).@"struct".field_names) |name| {
        \\        if (ok(name)) continue;
        \\        @compileError(message(name));
        \\    }
        \\}
        \\export fn start() u8 { return 42; }
    ;
    try tests.checkSource(&s, head ++ "bb" ++ tail, "start", 42);
    try testing.expectError(error.ComptimeError, s.begin(head ++ "bbb" ++ tail, "start"));
}

test "inline iteration over reflected declaration rows skips private names" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn names(comptime T: type) []const [:0]const u8 {
        \\    return switch (@typeInfo(T)) {
        \\        .@"opaque" => |o| o.decl_names,
        \\        .@"struct" => |r| r.decl_names,
        \\        else => comptime unreachable,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const A = opaque { pub fn ax() void {} };
        \\    const B = struct { fn hidden() void {} pub fn bx() void {} };
        \\    const rows = comptime [_][]const [:0]const u8{ names(A), names(B) };
        \\    inline for (rows) |row| {
        \\        if (row.len != 1 or row[0][1] != 'x') return 1;
        \\    }
        \\    return 42;
        \\}
    , "start", 42);
}

test "a comptime copy of an inferred root record owns its field stores" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const Info = struct { version: u8 };
        \\export fn start() u8 {
        \\    return comptime blk: {
        \\        var copy = original;
        \\        copy.version = 11;
        \\        break :blk original.version * 10 + copy.version;
        \\    };
        \\}
    ;
    try tests.checkSource(&s, "const original = Info{ .version = 3 };" ++ body, "start", 41);
    try tests.checkSource(&s, "const original = Info{ .version = 7 };" ++ body, "start", 81);
}

test "an imported constant retains the record returned by a qualified constructor" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const data = @import("data.zig");
        \\fn get() lib.Item { return data.item; }
        \\export fn start() u8 { return get().n; }
    ;
    const lib =
        \\pub const Item = struct {
        \\    n: u8,
        \\    pub fn make(n: u8) Item { return .{ .n = n
    ;
    const data =
        \\const lib = @import("lib.zig");
        \\pub const item = lib.Item.make(
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib ++ " }; } };" },
        .{ .path = "data.zig", .bytes = data ++ "19);" },
    };
    try tests.checkFiles(&s, &files, "start", 19);
    files[1].bytes = lib ++ " + 4 }; } };";
    try tests.checkFiles(&s, &files, "start", 23);
    files[2].bytes = data ++ "false);";
    try testing.expectError(error.UnsupportedExpression, s.beginFiles(&files, "start"));
    try testing.expectEqual(32, s.diagnostic.?.location.column);
    files[2].bytes = data ++ "3);";
    try tests.checkFiles(&s, &files, "start", 7);
    files[1].bytes = "pub const Item = extern struct { n: u8, pub extern fn make(n: u8) Item; };";
    try testing.expectError(error.ComptimeExtern, s.beginFiles(&files, "start"));
    try testing.expectEqual(31, s.diagnostic.?.location.column);
}

test "a namespace constant infers a record from a static constructor" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = struct {
        \\    size: Size,
        \\    ready: bool,
        \\    kind: Kind,
        \\    const Size = enum(u16) { small = 3, large = 19, _ };
        \\    const Kind = enum(u2) { plain, special };
        \\    fn make(size: Item.Size, ready: bool) Item {
        \\        return .{ .size = size, .ready = ready, .kind = .special };
        \\    }
        \\};
        \\const Shelf = struct {
        \\    const item = Item.make(
    ;
    const tail =
        \\);
        \\};
        \\export fn start() u8 {
        \\    const it = Shelf.item;
        \\    if (it.ready or it.kind != .special) return 0;
        \\    return @intCast(@intFromEnum(it.size));
        \\}
    ;
    try tests.checkSource(&s, head ++ ".large, false" ++ tail, "start", 19);
    try testing.expectError(error.UnsupportedCondition, s.begin(head ++ ".large, 3" ++ tail, "start"));
    try testing.expectEqual(36, s.diagnostic.?.location.column);
    try tests.checkSource(&s, head ++ ".small, false" ++ tail, "start", 3);
}

test "an imported field factory takes a constructed record" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const lib = @import("lib.zig");
        \\const Size = lib.Size;
        \\const R = struct { b: lib.Box(Size.make(
    ;
    const tail =
        \\)) };
        \\export fn start() u8 {
        \\    const r = R{ .b = .{ .bytes = "cat" } };
        \\    return r.b.bytes[1] + r.b.len();
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "3" ++ tail },
        .{ .path = "lib.zig", .bytes =
        \\pub const Size = struct {
        \\    n: u8,
        \\    pub fn make(n: u8) Size { return .{ .n = n }; }
        \\};
        \\pub fn Box(comptime size: Size) type {
        \\    return struct { bytes: []const u8, pub fn len(_: @This()) u8 { return size.n; } };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 100);
    files[0].bytes = head ++ "false" ++ tail;
    try testing.expectError(error.UnsupportedExpression, s.beginFiles(&files, "start"));
    try testing.expectEqual(41, s.diagnostic.?.location.column);
    files[0].bytes = head ++ "4" ++ tail;
    try tests.checkFiles(&s, &files, "start", 101);
}

test "a constant record needs every array element known to fold its flag" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn check(x: u8) u8 {
        \\    const S = struct { a: bool, b: [2]u8 };
        \\    const v: S = .{ .a = false, .b = .{ 4,
    ;
    const tail =
        \\    } };
        \\    if (v.a) @compileError("runtime flag");
        \\    return v.b[1] + x;
        \\}
        \\export fn start() u8 { return check(5); }
    ;
    try tests.checkSource(&s, head ++ "7" ++ tail, "start", 12);
    try testing.expectError(error.ComptimeError, s.begin(head ++ "x" ++ tail, "start"));
}

test "a comptime method reads a captured record's splat slice for an array length" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Info = struct {
        \\    values: []const usize,
        \\    flag: bool,
        \\    fn size(self: Info, n: usize) usize {
        \\        return self.values[self.values.len - 1] + n + @intFromBool(self.flag);
        \\    }
        \\};
        \\export fn start() u8 {
    ;
    const tail =
        \\    const info: Info = .{ .values = &@as([64]usize, @splat(value)), .flag = true };
        \\    const buf: [info.size(2)]u8 = undefined;
        \\    return buf.len;
        \\}
    ;
    try tests.checkSource(&s, head ++ "const value = 39;" ++ tail, "start", 42);
    try testing.expectError(error.RuntimeArgument, s.begin(head ++ "var value: usize = 39; _ = &value;" ++ tail, "start"));
}

test "a named record owns empty and nonempty literal slices of records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Storage = struct { bytes: [*]u8 = undefined, capacity: usize = 0 };
        \\const Row = struct { number: u32 };
        \\const Table = struct {
        \\    rows: []const Row,
        \\    errors: []const Row,
        \\    storage: Storage = .{},
        \\    fn read(t: Table) u8 { return @intCast(t.rows[1].number + t.errors.len + t.storage.capacity); }
        \\};
        \\const table: Table = .{ .rows = &.{ .{ .number = 13 }, .{ .number = 42 } }, .errors = &.{} };
        \\export fn start() u8 { return table.read(); }
    , "start", 42);
}

test "record constants preserve typed arrays and the backing of a splat slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u16 {
        \\    const A = struct { x: [2]u16, flag: bool };
        \\    const a: A = .{ .x = [2]u16{ 11, 13 }, .flag = false };
        \\    const b: A = comptime .{ .x = .{ 5, 7 }, .flag = true };
        \\    const S = struct { words: []const u16, flag: bool };
        \\    const s: S = .{ .words = &@as([3]u16, @splat(257)), .flag = false };
        \\    if (a.flag) @compileError("typed array");
        \\    if (!b.flag) @compileError("comptime array");
        \\    if (s.flag) @compileError("splat slice");
        \\    return a.x[0] + b.x[1] + s.words[2];
        \\}
    , "start", 275);
}

test "comptime call takes the destination type of a union field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn number() comptime_int { return 31; }
        \\export fn start() u8 {
        \\    const U = union(enum) { x: u8 };
        \\    const u: U = .{ .x = comptime number() };
        \\    if (u.x == 0) @compileError("wrong payload");
        \\    return u.x;
        \\}
    , "start", 31);
}

test "a local record lends indexed comptime elements across method calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const E = enum(i8) { a = 9, b = -2, c = 3 };
        \\fn exchange(comptime T: type, a: *T, b: *T) void {
        \\    const tmp = a.*;
        \\    a.* = b.*;
        \\    b.* = tmp;
        \\}
        \\fn pass(ctx: anytype) void {
        \\    var i: usize = 1;
        \\    while (i < 3) : (i += 1) ctx.step(i);
        \\}
        \\fn run(comptime T: type, items: []T) void {
        \\    const C = struct {
        \\        data: []
    ;
    const tail =
        \\T,
        \\        pub fn step(self: @This(), i: usize) void {
        \\            if (self.data[i] < self.data[i - 1]) exchange(T, &self.data[i], &self.data[i - 1]);
        \\        }
        \\    };
        \\    pass(C{ .data = items });
        \\}
        \\fn Select(comptime T: type) type {
        \\    var values = @typeInfo(T).@"enum".field_values[0..3].*;
        \\    run(comptime_int, &values);
        \\    if (values[0] != -2 or values[1] != 3 or values[2] != 9) @compileError("wrong order");
        \\    return u32;
        \\}
        \\export fn start() usize { return @sizeOf(Select(E)); }
    ;
    try tests.checkSource(&s, head ++ tail, "start", 4);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ tail, "start"));
}

test "array layout observes the executed field stores at the query across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const State = struct { max: u32 };
        \\inline fn size() usize {
        \\    comptime {
        \\        var state: State = undefined;
        \\        state.max = 1;
        \\        state.max =
    ;
    const tail =
        \\;
        \\        state.max = if (state.max == 3) 5 else 8;
        \\        return @sizeOf([state.max + 1]u32);
        \\    }
        \\}
        \\export fn start() usize { return size(); }
    ;
    try tests.checkSource(&s, head ++ "3" ++ tail, "start", 24);
    try tests.checkSource(&s, head ++ "4" ++ tail, "start", 36);
    try tests.checkSource(&s, head ++ "3" ++ tail, "start", 24);
}

test "sibling layout probes reuse storage even with only the wrapper arena supplied" {
    const source =
        \\const State = struct { n: u32 };
        \\inline fn size() usize {
        \\    comptime {
        \\        var state: State = undefined;
        \\        state.n = 2;
        \\        const a = @sizeOf([state.n]u16);
        \\        state.n = 7;
        \\        const b = @sizeOf([state.n]u32);
        \\        state.n = 10;
        \\        return a + b + @sizeOf([state.n]u8);
        \\    }
        \\}
        \\export fn start() usize { return size(); }
    ;
    var counts: [2]usize = undefined;
    for (&counts, 1..) |*count, n| {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var files = Files.empty;
        defer files.releaseExcept(gpa, &.empty);
        const file = try analysisRoot(&files, a, source);
        var backing = testing.FailingAllocator.init(gpa, .{});
        var pool: [2]std.heap.ArenaAllocator = @splat(.init(backing.allocator()));
        defer for (&pool) |*item| item.deinit();
        var evaluation = Comptime.init(backing.allocator(), a, a);
        evaluation.spares = pool[0..n];
        var sema = Sema.init(a, a, &files, file.declaration(file.program.decls.getIndex("start").?), &evaluation);
        _ = try sema.analyze(null);
        try testing.expectEqual(n, evaluation.spares.len);
        try testing.expect(evaluation.spares.ptr == &pool);
        count.* = backing.allocations;
    }
    try testing.expectEqual(counts[1], counts[0]);
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session, source, "start", 42);
}

test "a layout query runs calls against private storage without charging the prefix twice" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const State = struct { max: u32 };
        \\inline fn size() usize {
        \\    comptime {
        \\        var state: State = undefined;
        \\        set(&state);
        \\        return @sizeOf([state.max + 1]u32);
        \\    }
        \\}
        \\export fn start() usize { return size(); }
        \\fn set(p: *State) void {
    ;
    const loop = head ++ "var i: usize = 0; while (i < ";
    const tail = ") : (i += 1) { p.max = 3; } }";
    try tests.checkSource(&s, loop ++ "600" ++ tail, "start", 16);
    try tests.checkSource(&s, head ++ "p.max = 6; }", "start", 28);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(head ++ "set(p); }", "start"));
    try testing.expectError(error.BranchQuotaExceeded, s.begin(loop ++ "1100" ++ tail, "start"));
    try tests.checkSource(&s, loop ++ "600" ++ tail, "start", 16);
}

test "a wrapper lends its computed integer array to a slice parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const State = struct { max: u32 };
        \\inline fn read() usize {
        \\    comptime {
        \\        var state: State = undefined;
        \\        state.max = 3;
        \\        var slots: [state.max + 1]u32 = undefined;
        \\        fill(&slots);
        \\        return slots[2];
        \\    }
        \\}
        \\export fn start() usize { return read(); }
        \\fn fill(a: []u32) void {
    ;
    try tests.checkSource(&s, head ++ "a[2] = 7; }", "start", 7);
    try testing.expectError(error.OutOfBounds, s.begin(head ++ "a[4] = 7; }", "start"));
    try tests.checkSource(&s, head ++ "a[2] = 11; }", "start", 11);
}

test "a comptime loop reads the lengths returned by a nested constant's method" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime V: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Data = struct { keys: [*]const []const u8, vals: [*]const V, len: usize };
        \\        inner: *const Data,
        \\        inline fn init(comptime names: anytype) Self {
        \\            comptime {
        \\                var keys: [names.len][]const u8 = undefined;
        \\                var vals: [names.len]V = undefined;
        \\                for (names, 0..) |name, i| keys[i] = name;
        \\                const final = keys;
        \\                const values = vals;
        \\                _ = &vals;
        \\                return .{ .inner = &.{ .keys = &final, .vals = &values, .len = names.len } };
        \\            }
        \\        }
        \\        fn words(self: Self) []const []const u8 { return self.inner.keys[0..self.inner.len]; }
        \\    };
        \\}
        \\const Outer = struct { const table = Box(void).init(.{ "aa", "three", "x" }); };
        \\const other = Box(void).init(.{ "three", "seven" });
        \\comptime {
        \\    const words = Outer.table.words();
        \\    if (words.len != 3 or words[1][2] != 'r') @compileError("wrong table");
        \\    if (words[1].ptr != other.words()[0].ptr) @compileError("lost literal");
        \\    if (words[1].ptr == other.words()[1].ptr) @compileError("merged literals");
        \\}
        \\export fn start() usize {
        \\    const length = comptime blk: {
        \\        var longest = 0;
        \\        for (Outer.table.words()) |word| {
        \\            if (word.len > longest) longest = word.len;
        \\        }
        \\        break :blk longest;
        \\    };
        \\    return length;
        \\}
    , "start", 5);
}

test "a frozen slice table preserves repeated string addresses and rejects mutable backing" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Inner = struct { keys: [*]const []const u8, len: usize };
        \\const Outer = struct { inner: *const Inner };
        \\inline fn make() Outer {
        \\    comptime {
        \\        const E = @Enum(u8, .exhaustive, &.{ "red", "green" }, &.{ 3, 7 });
        \\        const names = @typeInfo(E).@"enum".field_names;
        \\        var keys: [names.len][]const u8 = names[0..names.len].*;
    ;
    const tail =
        \\        const final = keys;
        \\        return .{ .inner = &.{ .keys = &final, .len = names.len } };
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const x = make();
        \\    if (x.inner.keys[0].ptr != x.inner.keys[1].ptr) unreachable;
        \\    return x.inner.keys[0][1];
        \\}
    ;
    try tests.checkSource(&s, head ++ "keys[0] = keys[1];" ++ tail, "start", 'r');
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var work: [3]u8 = .{ 3, 7, 12 }; work[1] = 9; keys[0] = &work;" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "keys[1] = keys[0];" ++ tail, "start", 'e');
}

test "comptime record snapshots preserve aliases through relocation, edits and failed attempts" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Inner = struct { p: [*]const u8, q: [*]const u8 };
        \\const Outer = struct { inner: *const Inner, direct: [*]const u8 };
        \\inline fn make() Outer {
        \\    comptime {
        \\        var work: [3]u8 = .{ 3, 7, 12 };
        \\        work[1] =
    ;
    const middle = ";\n" ++
        \\        const final = work;
        \\        work[1] = 10;
        \\        return .{ .inner = &.{ .p = &final, .q =
    ;
    const tail =
        \\ };
        \\    }
        \\}
        \\fn same(p: [*]const u8, q: [*]const u8, r: [*]const u8) bool { return p == q and q == r; }
        \\export fn start() u8 {
        \\    const x = make();
        \\    if (!same(x.inner.p, x.inner.q, x.direct)) unreachable;
        \\    return x.inner.q[1];
        \\}
    ;
    const good = middle ++ "&final }, .direct = &final" ++ tail;
    try tests.checkSource(&s, head ++ "9" ++ good, "start", 9);
    try tests.checkSource(&s, head ++ "9" ++ good, "start", 9);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "9" ++ middle ++ "&work }, .direct = &final" ++ tail, "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "9" ++ middle ++ "&final }, .direct = &work" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "9" ++ middle ++ "&final[1] }, .direct = &final" ++ tail, "start"));
    try testing.expectError(error.Uninitialized, s.begin(head ++ "undefined" ++ good, "start"));
    try tests.checkSource(&s, head ++ "5" ++ good, "start", 5);
    try tests.checkSource(&s, head ++ "9" ++ good, "start", 9);
    try tests.checkCompileOnly(&s,
        \\const View = struct { p: [*]const u8 };
        \\fn make(n: u8) View {
        \\    var work: [3]u8 = .{ 3, 7, 12 };
        \\    work[1] = n;
        \\    const final = work;
        \\    return .{ .p = &final };
        \\}
        \\export fn start() u8 { const x = make(9); return x.p[1]; }
    , "start");
}

test "an inline comptime return initializes the caller's record slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    const pair = "const Pair = struct { a: u8, b: u8 }; ";
    const source =
        \\fn make() Pair {
        \\    comptime {
        \\        var result: Pair = undefined;
        \\        result.a = 3;
        \\        result.b = 7;
        \\        return result;
        \\    }
        \\}
        \\export fn start() u8 { const x = make(); return x.a * 10 + x.b; }
    ;
    try tests.checkSource(&s, pair ++ "inline " ++ source, "start", 37);
    try testing.expectError(error.RuntimeArgument, s.begin(pair ++ source, "start"));
}

test "only a value block's continuing path supplies the comptime result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var calls: u8 = 0;
        \\fn stop() u8 { calls += 1; return 3; }
        \\fn choose(ok: bool) u8 {
        \\    const n: comptime_int = b: {
        \\        if (ok) break :b 7;
        \\        return stop();
        \\    };
        \\    comptime if (n != 7) unreachable;
        \\    return n + 1;
        \\}
        \\export fn start() u8 {
        \\    const pair = choose(false) * 10 + choose(true);
        \\    return calls * 100 + pair;
        \\}
    , "start", 138);
}

test "selected record retains the literal slice for concatenation" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn last(bytes: []const u8) u8 { return bytes[2]; }
        \\export fn start() u8 {
        \\    const t = b: {
        \\        const S = struct { str: []const u8 };
        \\        const s = if (false) @compileError("inactive") else S{ .str = "ab" };
        \\        break :b "!" ++ s.str;
        \\    };
        \\    return comptime last(t);
        \\}
    , "start", 'b');
}

test "comptime can discard a runtime subscript but cannot use its value" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn start() u8 { const a: [2]u8 = .{ 4, 5 }; var i: usize = undefined; i = 3; comptime { ";
    try tests.checkSource(&s, head ++ "_ = a[i]; } return 7; }", "start", 7);
    try testing.expectError(error.RuntimeArgument, s.begin(head ++ "if (a[i] == 4) unreachable; } return 7; }", "start"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(head ++ "_ = a[2]; } return 7; }", "start"));
}

const type_table =
    \\fn swap(comptime T: type, a: *T, b: *T) void {
    \\    const tmp = a.*;
    \\    a.* = b.*;
    \\    b.* = tmp;
    \\}
    \\fn Table(comptime T: type) type {
    \\    return struct {
    \\        const Self = @This();
    \\        items: [*]const T,
    \\        inline fn make(comptime rows: anytype) Self {
    \\            comptime {
    \\                var items: [rows.len]T = undefined;
    \\                for (rows, 0..) |row, i| items[i] = row.@"0";
    \\                swap(T, &items[0], &items[1]);
    \\                const saved = items;
    \\                return .{ .items = &saved };
    \\            }
    \\        }
    \\        fn get(self: Self, i: usize) ?T {
    \\            if (i >= 2) return null;
    \\            return self.items[i];
    \\        }
    \\    };
    \\}
;

test "frozen metadata follows swapped rows and cannot be indexed at runtime" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = type_table ++ "const Meta = struct { name: ?[]const u8, T: type };";
    const table =
        \\const t = Table(Meta).make(.{
        \\    .{Meta{ .name = "first", .T = u8 }},
        \\    .{Meta{ .name = null, .T = u16 }},
        \\});
    ;
    try tests.checkSource(&s, head ++ "export fn start() u8 {" ++ table ++
        \\if (t.get(2) != null or t.get(0).?.name != null) return 1;
        \\return if (t.get(0).?.T == u16 and t.get(1).?.T == u8 and t.get(1).?.name.?.len == 5) 42 else 0;
        \\}
    , "start", 42);
    _ = try s.request("root.zig", null);
    try testing.expectError(error.RuntimeArgument, s.supply(head ++ "export fn start(i: usize) u8 {" ++ table ++ "return @bitSizeOf(t.get(i).?.T); }"));
}

test "frozen metadata preserves distinct optional unions and records after an edit" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const Meta = struct { Params: ?type, T: type };
        \\export fn start() u8 {
        \\    const t = Table(Meta).make(.{
        \\        .{Meta{ .Params = U, .T = ?V }},
        \\        .{Meta{ .Params = V, .T = ?U }},
        \\    });
        \\    return if (t.get(0).?.T == ?U and t.get(1).?.T == ?V and t.get(0).?.Params.? == V and t.get(0).?.T != ?V) 42 else 0;
        \\}
    ;
    inline for (.{ "union(enum)", "struct" }) |kind| {
        const fields = " { x: u8, y: bool };";
        try tests.checkSource(&s, type_table ++ "const U = " ++ kind ++ fields ++ "const V = " ++ kind ++ fields ++ body, "start", 42);
    }
}

test "frozen metadata round trips type values, pointer children and large literals" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, type_table ++
        \\const Item = struct { x: u8, y: bool };
        \\const Meta = struct { n: comptime_int, T: type };
        \\export fn start() u8 {
        \\    const t = Table(Meta).make(.{
        \\        .{Meta{ .n = 1 << 140, .T = ?[]const Item }},
        \\        .{Meta{ .n = -9, .T = u13 }},
        \\    });
        \\    if (t.get(0).?.T != u13 or t.get(1).?.T != ?[]const Item) return 1;
        \\    return if (t.get(1).?.n == 1 << 140 and t.get(0).?.n == -9) 42 else 0;
        \\}
    , "start", 42);
}

const metadata_alias = type_table ++
    \\const Meta = struct { name: ?[]const u8, T: type };
    \\const original: Table(Meta) = .make(.{
    \\    .{Meta{ .name = "first", .T = u8 }},
    \\    .{Meta{ .name = null, .T = u16 }},
    \\});
    \\const t: Table(Meta) = original;
;
const metadata_reader = metadata_alias ++ "export fn start() u8 { return if (comptime t.get(0) != null and t.get(2) == null) 42 else 0; }";

test "a typed file alias forwards frozen metadata only within comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, metadata_reader, "start", 42);
    _ = try s.request("root.zig", null);
    try testing.expectError(error.RuntimeArgument, s.supply(metadata_alias ++ "export fn start(i: usize) u8 { return @bitSizeOf(t.get(i).?.T); }"));
}

test "discovery replays frozen metadata at any row offset across scratch resets" {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = Files.empty;
    defer files.releaseExcept(gpa, &.empty);
    const file = try analysisRoot(&files, a, metadata_reader);
    files.discovery = .{ .arena = a };
    const start = file.declaration(file.program.decls.getIndex("start").?);
    const cache = &files.discovery.?.tables.entries;
    for ([_]bool{ false, false, true, true, false }, 0..) |offset, pass| {
        var scratch = std.heap.ArenaAllocator.init(gpa);
        defer scratch.deinit();
        var evaluation = Comptime.init(gpa, scratch.allocator(), a);
        // An unrelated check must not prevent reuse.
        if (pass == 1) try evaluation.checked_namespaces.put(evaluation.scratch, "prior", true);
        if (offset) {
            // An id that was not rebased would select this row instead.
            var entries = cache.valueIterator();
            try evaluation.metadata_rows.append(evaluation.scratch, entries.next().?.items[0].rows[pass - 2]);
        }
        files.observations = .{};
        var sema = Sema.init(evaluation.scratch, a, &files, start, &evaluation);
        _ = try sema.analyze(null);
        // A rebuild would return the same rows but miss the marked observation.
        try testing.expectEqual(pass != 0, files.observations.error_codes);
        var tables = evaluation.receiver_tables.valueIterator();
        while (tables.next()) |table| {
            for (table.metadata) |ids| for (0..ids.len) |i| {
                const id = std.mem.readInt(u64, table.storage.bytes[ids.offset + i * 8 ..][0..8], .little);
                try testing.expectEqual(i + @intFromBool(offset), id);
            };
            try testing.expectEqual(1, table.metadata.len);
        }
        const rows = evaluation.metadata_rows.items;
        try testing.expectEqual(@as(usize, if (offset) 3 else 2), rows.len);
        try testing.expectEqualStrings("first", rows[rows.len - 1].fields[0].optional_bytes.?);
        // The alias and the table it reads each have one copy.
        try testing.expectEqual(2, cache.count());
        var entries = cache.valueIterator();
        while (entries.next()) |list| {
            try testing.expectEqual(1, list.items.len);
            list.items[0].table.observations.error_codes = true;
        }
    }
}

test "each revision evaluates a file table once for all of its readers" {
    const readers =
        \\fn has(i: usize, x: u8) bool { return t.get(i).? == x; }
        \\fn unrolled() u8 { comptime var n: u8 = 0; inline for (.{ 0, 1 }) |i| { if (comptime has(i, lo)) n = i; } return n; }
        \\fn folded() u8 { return if (comptime has(0, hi)) 1 else 0; }
        \\fn folded2() u8 { return if (comptime has(1, lo)) 1 else 0; }
        \\fn indexed(i: usize) u8 { return t.get(i).?; }
        \\fn indexed2(i: usize) u8 { return t.get(i).? - hi; }
        \\export fn start() u8 { return 37 + folded() + folded2() + unrolled() + indexed(1) - lo + indexed2(0) + 2; }
    ;
    const table = type_table ++ "const t: Table(u8) = .make(.{ .{lo}, .{hi} });";
    // The second edit changes only a dependency of the table's initializer.
    const revisions = [_][:0]const u8{
        table ++ "const lo: u8 = 7; const hi: u8 = 9;" ++ readers,
        table ++ "const lo: u8 = 7; const hi: u8 = 11;" ++ readers,
        type_table ++ "const t: Table(u8) = .make(.{ .{hi}, .{lo}, .{lo} });const lo: u8 = 9; const hi: u8 = 9;" ++ readers,
    };
    var s = Session.init(gpa);
    defer s.deinit();
    for (revisions) |source| {
        try tests.checkSource(&s, source, "start", 42);
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var files = Files.empty;
        defer files.releaseExcept(gpa, &.empty);
        const file = try analysisRoot(&files, a, source);
        files.discovery = .{ .arena = a };
        for ([_][]const u8{ "folded", "folded2", "unrolled", "indexed", "indexed2" }, 0..) |name, i| {
            // Mark the saved observation: only a reader that reused it sees it.
            const seen = try observeFunction(&files, a, file, name);
            try testing.expectEqual(i != 0, seen.error_codes);
            const cache = &files.discovery.?.tables.entries;
            try testing.expectEqual(1, cache.count());
            var entries = cache.valueIterator();
            const list = entries.next().?.items;
            try testing.expectEqual(1, list.len);
            list[0].table.observations.error_codes = true;
        }
    }
}

const checked_table =
    \\const dep = @import("dep.zig");
    \\fn Checked(comptime T: type) type {
    \\    return struct {
    \\        comptime { if (@sizeOf(T) != dep.size) @compileError("size"); }
    \\        value: T,
    \\    };
    \\}
    \\fn Table(comptime T: type) type {
    \\    return struct {
    \\        items: [*]const T,
    \\        inline fn make(comptime rows: anytype) @This() {
    \\            comptime {
    \\                const c: Checked(u16) = .{ .value = 9 };
    \\                var items: [2]T = undefined;
    \\                items[0] = rows.@"0";
    \\                items[1] = c.value;
    \\                const saved = items;
    \\                return .{ .items = &saved };
    \\            }
    \\        }
    \\        fn get(self: @This(), i: usize) T { return self.items[i]; }
    \\    };
    \\}
    \\const t: Table(u8) = .make(.{3});
    \\fn only() u8 { const c: Checked(u16) = .{ .value = 9 }; return @intCast(c.value); }
    \\fn checks() u8 { const c: Checked(u16) = .{ .value = 9 }; return if (comptime t.get(1) == 9) @intCast(c.value) else 0; }
    \\export fn start() u8 { return if (comptime t.get(1) == 9) 42 else 0; }
    \\const Plain = struct { items: [*]const u8, fn get(self: Plain) u8 { return self.items[0]; } };
    \\const first: Plain = blk: { var a: [1]u8 = undefined; a[0] = t.get(1); const saved = a; break :blk .{ .items = &saved }; };
    \\const second: Plain = blk: { var a: [1]u8 = undefined; a[0] = t.get(1); const saved = a; break :blk .{ .items = &saved }; };
    \\fn checksFirst() u8 { const c: Checked(u16) = .{ .value = 9 }; return if (comptime first.get() == 9) @intCast(c.value) else 0; }
    \\fn checksSecond() u8 { const c: Checked(u16) = .{ .value = 9 }; return if (comptime second.get() == 9) @intCast(c.value) else 0; }
    \\fn onlySecond() u8 { return if (comptime second.get() == 9) 42 else 0; }
;

fn checkedFiles(files: *Files, a: std.mem.Allocator) !*const Files.File {
    const file = try analysisRoot(files, a, checked_table);
    try files.enqueue(a, "dep.zig");
    var diagnostic: ?Diagnostic = null;
    try files.observe(gpa, a, .{ .bytes = "pub const size = 2;" }, &.empty, .{ .first = &diagnostic });
    files.discovery = .{ .arena = a };
    return file;
}

fn visitsDependency(sema: *Sema) !bool {
    var targets: std.ArrayList(Sema.Target) = .empty;
    try sema.orderedTargets(&targets);
    const dep = sema.files.by_path.getIndex("dep.zig").?;
    for (targets.items) |target| for (target) |ns| if (ns.file == dep) return true;
    return false;
}

test "a reused table passes the checks it needs on to the table that reads it" {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = Files.empty;
    defer files.releaseExcept(gpa, &.empty);
    const file = try checkedFiles(&files, a);
    // The second reader's table reuses the first one's inner table, after
    // the check that both leave to their caller.
    for ([_][]const u8{ "checksFirst", "checksSecond", "onlySecond" }, 0..) |reader, pass| {
        files.observations = .{};
        var evaluation = Comptime.init(gpa, a, a);
        var sema = Sema.init(a, a, &files, file.declaration(file.program.decls.getIndex(reader).?), &evaluation);
        _ = try sema.analyze(null);
        try testing.expectEqual(pass == 2, files.observations.error_codes);
        try testing.expect(try visitsDependency(&sema));
        // An observation of errors would keep the second table private.
        var entries = files.discovery.?.tables.entries.valueIterator();
        if (pass == 1) while (entries.next()) |list| for (list.items) |entry| {
            entry.table.observations.error_codes = true;
        };
    }
}

test "a reused table replays the checks that its producer's caller had made" {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = Files.empty;
    defer files.releaseExcept(gpa, &.empty);
    const file = try checkedFiles(&files, a);
    for ([_][]const u8{ "checks", "start", "checks" }, 0..) |reader, pass| {
        files.observations = .{};
        var evaluation = Comptime.init(gpa, a, a);
        var sema = Sema.init(a, a, &files, file.declaration(file.program.decls.getIndex(reader).?), &evaluation);
        _ = try sema.analyze(null);
        try testing.expectEqual(pass != 0, files.observations.error_codes);
        try testing.expectEqualSlices(bool, &.{true}, evaluation.checked_namespaces.values());
        // Only the check reads dep.zig, so its visit must reach each reader.
        try testing.expect(try visitsDependency(&sema));
        const tables = &files.discovery.?.tables;
        try testing.expectEqual(1, tables.checks.count());
        var entries = tables.entries.valueIterator();
        const list = entries.next().?.items;
        try testing.expectEqual(1, list.len);
        list[0].table.observations.error_codes = true;
    }
}

test "a table built during a namespace check is not reused without that check" {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = Files.empty;
    defer files.releaseExcept(gpa, &.empty);
    const file = try checkedFiles(&files, a);
    const start = file.declaration(file.program.decls.getIndex("start").?);
    const tables = &files.discovery.?.tables;
    // Without an allowance the result stays in this evaluation.
    tables.remaining = 0;
    var probe = Comptime.init(gpa, a, a);
    var first = Sema.init(a, a, &files, start, &probe);
    _ = try first.analyze(null);
    try testing.expectEqual(0, tables.entries.count());
    try testing.expectEqual(0, tables.checks.count());
    const name = probe.checked_namespaces.keys()[0];
    tables.* = .{};
    // Another function's completed check says nothing about the running one.
    _ = try observeFunction(&files, a, file, "only");
    try testing.expect(tables.checks.contains(name));
    // Build under the running check, rebuild without it, then reuse both.
    for ([_]bool{ true, false, false, true }, 0..) |running, pass| {
        var evaluation = Comptime.init(gpa, a, a);
        if (running) try evaluation.checked_namespaces.put(a, name, false);
        files.observations = .{};
        var sema = Sema.init(a, a, &files, start, &evaluation);
        _ = try sema.analyze(null);
        try testing.expectEqual(pass >= 2, files.observations.error_codes);
        try testing.expect(evaluation.checked_namespaces.contains(name));
        var entries = tables.entries.valueIterator();
        const list = entries.next().?.items;
        try testing.expectEqual(@min(pass + 1, 2), list.len);
        if (pass == 1) for (list) |entry| {
            entry.table.observations.error_codes = true;
        };
    }
}

const nested_table =
    \\const Table = struct { items: [*]const usize, fn get(t: Table, i: usize) usize { return t.items[i]; } };
    \\fn spin(comptime i: usize) usize { return i; }
    \\fn work(comptime base: usize) usize { var n: usize = 0; inline for (0..400) |i| n += spin(base + i); return n; }
    \\
;

// Every reader must finish as it does without the tables of earlier readers.
fn expectOrderIndependent(source: [:0]const u8, readers: []const []const u8, wants: []const ?anyerror) !void {
    for (0..readers.len * readers.len) |order| {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var files = Files.empty;
        defer files.releaseExcept(gpa, &.empty);
        const file = try analysisRoot(&files, a, source);
        files.discovery = .{ .arena = a };
        for ([_]usize{ order / readers.len, order % readers.len }) |i| {
            const got: ?anyerror = if (observeFunction(&files, a, file, readers[i])) |_| null else |err| err;
            try testing.expectEqual(wants[i], got);
        }
    }
}

test "a reused table cannot hide a loop through a namespace check" {
    // Zig postpones the check and accepts every reader. Checked at first use,
    // a table that needs the check reaches itself, whatever ran earlier.
    // Reaching the check through others saves its tables at a depth that
    // serves the looping readers.
    const source = nested_table ++
        \\fn Third(comptime T: type) type { return struct { value: T, comptime { const c: Second(u16) = .{ .value = 1 }; if (c.value == 99) unreachable; } }; }
        \\fn Second(comptime T: type) type { return struct { value: T, comptime { const c: First(u16) = .{ .value = 1 }; if (c.value == 99) unreachable; } }; }
        \\fn First(comptime T: type) type { return struct { value: T, comptime { if (outer.get(0) == 99) unreachable; } }; }
        \\const inner: Table = blk: { var a: [1]usize = undefined; const c: First(u16) = .{ .value = 3 }; a[0] = c.value; const saved = a; break :blk .{ .items = &saved }; };
        \\const outer: Table = blk: { var a: [1]usize = undefined; a[0] = inner.get(0); const saved = a; break :blk .{ .items = &saved }; };
        \\fn first() usize { const c: First(u16) = .{ .value = 1 }; return c.value; }
        \\fn third() usize { const c: Third(u16) = .{ .value = 1 }; return c.value; }
        \\fn after() usize { const c: Third(u16) = .{ .value = 1 }; return c.value + comptime inner.get(0); }
        \\fn before() usize { return comptime inner.get(0); }
        \\fn nested() usize { return comptime outer.get(0); }
    ;
    const loop = error.DependencyLoop;
    try expectOrderIndependent(source, &.{ "first", "third", "after", "before", "nested" }, &.{ null, null, null, loop, loop });
}

// A table and a function that reads it.
fn workTable(comptime name: []const u8, comptime quota: []const u8, comptime value: []const u8) []const u8 {
    return "const " ++ name ++ ": Table = blk: { @setEvalBranchQuota(" ++ quota ++ "); var a: [1]usize = undefined; a[0] = " ++ value ++
        "; const saved = a; break :blk .{ .items = &saved }; };\nfn " ++ name ++ "Reader() usize { return comptime " ++ name ++ ".get(0); }\n";
}

test "a table reused inside another initializer spends that initializer's budget" {
    const source = comptime nested_table ++
        workTable("small", "1000", "work(0)") ++ workTable("other", "1000", "work(400)") ++ workTable("third", "1000", "work(800)") ++
        workTable("raised", "2000", "work(1200) + small.get(0)") ++
        // Saved at one depth, a table serves readers at that depth or less.
        workTable("p", "1000", "small.get(0)") ++ workTable("q", "1000", "other.get(0)") ++
        workTable("r", "1000", "third.get(0)") ++ workTable("s", "1000", "raised.get(0)") ++
        workTable("pair", "1000", "small.get(0) + other.get(0)") ++
        workTable("triple", "1000", "small.get(0) + other.get(0) + third.get(0)") ++
        workTable("granted", "1000", "raised.get(0) + other.get(0)") ++
        // The reader's own call is free only after the table's identical one.
        "fn named(comptime name: []const u8) usize { return work(2000) + name.len; } fn call() usize { return comptime named(\"abc\"); }\n" ++ workTable("called", "1000", "call()") ++
        workTable("u", "1000", "called.get(0)") ++ workTable("again", "1000", "called.get(0) + call() + other.get(0)") ++
        // So is a table's check after another table's.
        "fn Checked(comptime T: type) type { return struct { value: T, comptime { if (work(3000) == 0) unreachable; } }; }\n" ++
        "fn check() usize { const c: Checked(u16) = .{ .value = 1 }; return c.value; }\n" ++ workTable("early", "1000", "check()") ++
        workTable("checked", "1000", "check()") ++ workTable("v", "1000", "checked.get(0)") ++ workTable("w", "1000", "early.get(0)") ++
        workTable("late", "1000", "early.get(0) + checked.get(0) + other.get(0)");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = Files.empty;
    defer files.releaseExcept(gpa, &.empty);
    const file = try analysisRoot(&files, a, source);
    // Three tables of 400 calls exceed the default allowance of 1024, unless
    // one of them raised it.
    for ([_]bool{ false, true }) |reuse| {
        if (reuse) {
            files.discovery = .{ .arena = a };
            for ([_][]const u8{ "pReader", "qReader", "rReader", "sReader", "uReader", "vReader", "wReader" }) |name| _ = try observeFunction(&files, a, file, name);
            var entries = files.discovery.?.tables.entries.valueIterator();
            while (entries.next()) |list| for (list.items) |entry| {
                entry.table.observations.error_codes = true;
            };
        }
        for ([_][]const u8{ "pairReader", "grantedReader", "againReader", "lateReader" }) |name| {
            const seen = try observeFunction(&files, a, file, name);
            try testing.expectEqual(reuse, seen.error_codes);
        }
        try testing.expectError(error.BudgetExceeded, observeFunction(&files, a, file, "tripleReader"));
    }
}

test "a reused table counts the checks it replays against its allowance" {
    const prior = struct {
        fn reader(comptime name: []const u8, comptime check: []const u8) []const u8 {
            return "fn " ++ name ++ "Prior() usize { const c: " ++ check ++ "(u16) = .{ .value = 1 }; return c.value + comptime " ++ name ++ ".get(0); }\n";
        }
    }.reader;
    const source = comptime nested_table ++
        "fn Checked(comptime T: type) type { return struct { value: T, comptime { if (work(0) == 0) unreachable; } }; }\n" ++
        "fn check() usize { const c: Checked(u16) = .{ .value = 1 }; return c.value; }\n" ++
        workTable("small", "1000", "work(400)") ++ workTable("other", "1000", "work(800)") ++
        workTable("enough", "1000", "check() + small.get(0)") ++ prior("enough", "Checked") ++
        workTable("excess", "1000", "check() + small.get(0) + other.get(0)") ++ prior("excess", "Checked") ++
        workTable("raised", "2000", "check() + small.get(0) + other.get(0)") ++ prior("raised", "Checked") ++
        // Outside an initializer the table that this check reads pays for itself.
        "fn Reading(comptime T: type) type { return struct { value: T, comptime { if (third.get(0) == 0) unreachable; } }; }\n" ++
        "fn reading() usize { const c: Reading(u16) = .{ .value = 1 }; return c.value; }\n" ++
        workTable("third", "1000", "work(1200)") ++ workTable("indirect", "1000", "reading() + small.get(0) + other.get(0)") ++ prior("indirect", "Reading");
    // Each table is saved by a reader that made the check itself. The check
    // and two tables of 400 calls exceed 1024, but any two of them do not.
    for ([_]bool{ false, true }) |reuse| {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var files = Files.empty;
        defer files.releaseExcept(gpa, &.empty);
        const file = try analysisRoot(&files, a, source);
        if (reuse) files.discovery = .{ .arena = a };
        for ([_][]const u8{ "enoughPrior", "excessPrior", "raisedPrior", "indirectPrior" }) |name| _ = try observeFunction(&files, a, file, name);
        if (reuse) {
            var entries = files.discovery.?.tables.entries.valueIterator();
            while (entries.next()) |list| for (list.items) |entry| {
                entry.table.observations.error_codes = true;
            };
        }
        for ([_][]const u8{ "enoughReader", "raisedReader" }) |name| {
            const seen = try observeFunction(&files, a, file, name);
            try testing.expectEqual(reuse, seen.error_codes);
        }
        for ([_][]const u8{ "excessReader", "indirectReader" }) |name| {
            try testing.expectError(error.BudgetExceeded, observeFunction(&files, a, file, name));
        }
    }
}

test "storing a struct in a type array does not demand its layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Hidden = struct { field: @compileError("unexpected layout") };
        \\fn Selected() type {
        \\    var types: [2]type = undefined;
        \\    types[0] = Hidden;
        \\    types[1] = u16;
        \\    return types[1];
        \\}
        \\export fn start() u8 { return @sizeOf(Selected()) + 40; }
    , "start", 42);
}

test "a parallel loop writes a type subslice from optional metadata and preserves its neighbors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, type_table ++
        \\const Meta = struct { T: ?type };
        \\const t: Table(Meta) = .make(.{ .{Meta{ .T = null }}, .{Meta{ .T = u16 }} });
        \\fn Param(comptime name: []const u8) type {
        \\    if (t.get(name.len)) |row| return row.T orelse void;
        \\    return u32;
        \\}
        \\fn Selected() type {
        \\    var names: []const [:0]const u8 = &.{};
        \\    names = names ++ [1][:0]const u8{""};
        \\    names = names ++ [1][:0]const u8{"x"};
        \\    names = names ++ [1][:0]const u8{"xy"};
        \\    var types: [names.len + 2]type = undefined;
        \\    types[0] = u8;
        \\    for (types[1 .. types.len - 1], names) |*ty, name| ty.* = Param(name);
        \\    types[names.len + 1] = u64;
        \\    return [@sizeOf(types[0]) + 2 * @sizeOf(types[1]) + @sizeOf(types[2]) + 3 * @sizeOf(types[3]) + @sizeOf(types[4])]u8;
        \\}
        \\export fn start() u8 { return @sizeOf(Selected()) + 17; }
    , "start", 42);
}

test "computed enum names and tag arguments read the current slice length" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Tag(comptime n: comptime_int) type { return @Int(.unsigned, n); }
        \\inline fn tags(comptime T: type, comptime n: usize) @Vector(n, T) {
        \\    comptime {
        \\        var values: [n]T = undefined;
        \\        for (&values, 0..) |*v, i| v.* = @intCast(n - i - 1);
        \\        return @as(@Vector(n, T), values);
        \\    }
        \\}
        \\fn Selected() type {
        \\    var methods: []const [:0]const u8 = &.{};
        \\    methods = methods ++ [1][:0]const u8{"open"};
        \\    methods = methods ++ [1][:0]const u8{"close"};
        \\    const names: []const []const u8 = methods ++ .{"other"};
        \\    const T = Tag(methods.len);
        \\    return @Enum(T, .exhaustive, names, &tags(T, methods.len + 1));
        \\}
        \\export fn start() u8 { return @intFromEnum(Selected().open) + @as(u8, 40); }
    , "start", 42);
}

test "a type constructor appends sentinel strings and a tuple to a comptime slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Selected() type {
        \\    var methods: []const [:0]const u8 = &.{};
        \\    methods = methods ++ [1][:0]const u8{"one"};
        \\    methods = methods ++ [1][:0]const u8{"two!"};
        \\    const names: []const []const u8 = methods ++ .{"other"};
        \\    return [names[0].len + names[1].len + names[2].len]u8;
        \\}
        \\export fn start() u8 { return @sizeOf(Selected()) + 30; }
    , "start", 42);
}

test "a file initializer sizes its tuple array and captures method slices in a nested constructor" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        n: T,
        \\        fn keys(self: @This()) []const u8 { return "abc"[0..self.n]; }
        \\        fn count(self: @This()) T { return self.n; }
        \\        inline fn make(comptime rows: anytype) @This() {
        \\            comptime {
        \\                return .{ .n = rows[0].@"0".len + rows[1].@"0"[0] };
        \\            }
        \\        }
        \\    };
        \\}
        \\const src: Box(usize) = .{ .n = 2 };
        \\const dst: Box(usize) = blk: {
        \\    var rows: [src.keys().len]struct { []const u8 } = undefined;
        \\    rows[0] = .{src.keys()};
        \\    rows[1] = .{src.keys()[1..]};
        \\    break :blk .make(rows);
        \\};
        \\export fn start() u8 { return if (comptime dst.count() == 100) 42 else 0; }
    , "start", 42);
}

test "comptime type table resolves equal-layout declarations again after an edit" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = type_table ++
        \\export fn start() u8 {
        \\    const table = Table(type).make(.{ .{struct { pub const n = 7; }}, .{struct { pub const n =
    ;
    const tail =
        \\; }} });
        \\    if (table.get(2) != null) return 1;
        \\    return table.get(0).?.n - table.get(1).?.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ "49" ++ tail, "start", 42);
    try testing.expectEqual(0, s.committed.?.data.count());
    try testing.expectEqual(1, s.committed.?.units.count());
    try tests.checkSource(&s, head ++ "13" ++ tail, "start", 6);
    try tests.checkSource(&s, head ++ "49" ++ tail, "start", 42);
}

test "comptime type table distinguishes builtin and odd-width types and rejects a missing payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const table = "const t = Table(type).make(.{ .{u16}, .{u13} });";
    const head = type_table ++ "export fn start() u8 {" ++ table;
    try tests.checkSource(&s, head ++ "return @bitSizeOf(t.get(0).?) + @bitSizeOf(t.get(1).?); }", "start", 29);
    try testing.expectError(error.ComptimeError, s.begin(head ++ "return @bitSizeOf(t.get(2).?); }", "start"));
    _ = try s.request("root.zig", null);
    try testing.expectError(error.RuntimeArgument, s.supply(type_table ++ "export fn start(i: usize) u8 {" ++ table ++ "return @bitSizeOf(t.get(i).?); }"));
}

test "comptime type slices share writes and report a failing try in a loop arm" {
    const head =
        \\fn expect(ok: bool) !void { if (!ok) return error.Bad; }
        \\test {
        \\    comptime {
        \\        var a = [_]type{ i32, f64, type };
        \\        const tail = a[1..];
        \\        tail[0] = u16;
        \\        try expect(a[1] == u16);
        \\        for (a[0..], 0..) |T, i| switch (i) {
        \\            0 => try expect(T == i32),
        \\            1 => try expect(T ==
    ;
    const end =
        \\),
        \\            2 => try expect(T == type),
        \\            else => unreachable,
        \\        };
        \\    }
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectError(error.ComptimeError, s.supply(head ++ " f64" ++ end));
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(head ++ " u16" ++ end));
}

test "comptime reslicing keeps the allocation captured before pointer reassignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(
        \\fn expect(ok: bool) !void { if (!ok) return error.Bad; }
        \\test {
        \\    comptime {
        \\        var a: [5]u8 = undefined;
        \\        var b: [5]u8 = undefined;
        \\        var p = @as([*]u8, @ptrCast(&a));
        \\        const tail = p[1..4];
        \\        p = @ptrCast(&b);
        \\        p[2..3][0] = 7;
        \\        tail[1] = 42;
        \\        try expect(a[0..][0..][2] == 42);
        \\        try expect(b[2] == 7);
        \\    }
        \\}
    ));
}

test "comptime array arguments retain distinct contents across calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn last(a: [2]u16) u16 { return a[1]; }
        \\fn pair(a: [2]u16, b: [2]u16) u16 { return last(a) + last(b) * 10; }
        \\export fn start() u16 {
        \\    const a = [_]u16{ 3, 513 };
        \\    const b: [2]u16 = [2]u16{ 3, 7 };
        \\    const x = comptime pair(a, b);
        \\    const z = comptime last(a);
        \\    return x + z;
        \\}
    , "start", 1096);
}

test "comptime assertion reads a specialized type constant" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn assert(ok: bool) void { if (!ok) unreachable; }
        \\fn Sheet(comptime size: u16) type {
        \\    return struct { pub const width = size / 2; };
        \\}
        \\fn Paper(comptime size: u16, comptime margin: u16) type {
        \\    return struct { pub const width = Sheet(size).width - margin; };
        \\}
        \\fn Page(comptime size: u16, comptime margin: u16) type {
        \\    const T = Paper(size, margin * 2);
        \\    return struct { pub const width = T.width; };
        \\}
        \\fn Book(comptime size: u16, comptime margin: u16) type {
        \\    return struct {
        \\        const P = Page(size, margin);
        \\        pub fn read() u16 {
        \\            comptime assert(P.width % 8 == 0);
        \\            return P.width;
        \\        }
        \\    };
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u16 { return Book(64, 4).read(); }", "start", 24);
    try testing.expectError(error.ReachedUnreachable, s.begin(source ++ "export fn start() u16 { return Book(64, 3).read(); }", "start"));
}

test "comptime knows the array extent without knowing its storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn assert(ok: bool) void { if (!ok) unreachable; }
        \\fn first(a: [3]u8) u8 { return a[0]; }
        \\export fn start() u8 {
        \\    var a = [_]u8{ 4, 5, 6 };
        \\    const ptr = &a;
        \\    comptime assert(a.len == 3);
        \\    comptime assert(ptr.len == 3);
    ;
    try tests.checkSource(&s, head ++ " return ptr[1]; }", "start", 5);
    try testing.expectError(error.RuntimeArgument, s.begin(head ++ " const n = comptime first(a); return n; }", "start"));
}

test "comptime knows a runtime record's array field length but not its slice length" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn assert(ok: bool) void { if (!ok) unreachable; }
        \\const Buffer = struct { data: [3]u16, view: []const u8 };
        \\export fn start() usize {
        \\    var buf: Buffer = .{ .data = undefined, .view = "ab" };
        \\    buf.data[2] = 7;
        \\    comptime assert(buf.data.len == 3);
    ;
    try tests.checkSource(&s, head ++ " return buf.data[2]; }", "start", 7);
    try testing.expectError(error.RuntimeArgument, s.begin(head ++ " comptime assert(buf.view.len == 2); return 0; }", "start"));
}

test "comptime expression: integer cast keeps the destination type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn start() u16 { const x: u16 = comptime @intCast(";
    const tail = "); return x >> 8; }";
    try tests.checkSource(&s, head ++ "513" ++ tail, "start", 2);
    try testing.expectError(error.OutOfRange, s.begin(head ++ "65536" ++ tail, "start"));
}

test "comptime expression: conditional selects the initializer in each instance" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(comptime a: bool) u8 {
        \\    const x: u8 = 7;
        \\    const y: u8 = 3;
        \\    comptime var z: u8 = if (a) x else y;
        \\    _ = &z;
        \\    return z;
        \\}
        \\export fn start() u8 { return choose(true) * 10 + choose(false); }
    , "start", 73);
    try tests.checkSource(&s,
        \\const other = "abc";
        \\fn pick(comptime s: []const u8) u8 {
        \\    const x = comptime if (s.len > 0 and s[0] == 33) "!" else if (s.len == 0) other else @compileError("invalid");
        \\    return x[0];
        \\}
        \\export fn start() u8 { return pick("!") + pick(""); }
    , "start", 130);
    try testing.expectError(error.RuntimeArgument, s.compile("fn run(a: bool) u8 { const x = comptime if (a) 7 else 3; return x; } export fn start() u8 { return run(true); }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin("fn fail() void { unreachable; } export fn start() u8 { const x = comptime if (true) b: { fail(); break :b 1; } else 2; return x; }", "start"));
}

test "comptime expression: unbraced statement executes only the selected effect" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn start() u8 { comptime if (";
    const tail = ") @compileError(\"effect\"); return 11; }";
    try tests.checkSource(&s, head ++ "false" ++ tail, "start", 11);
    try testing.expectError(error.ComptimeError, s.begin(head ++ "true" ++ tail, "start"));
}

test "comptime expression: catch unreachable runs the call and traps on error" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "fn check(ok: bool) !void { if (!ok) return error.Bad; } export fn start() u8 { comptime check(";
    const tail = ") catch unreachable; return 9; }";
    try tests.checkSource(&s, head ++ "true" ++ tail, "start", 9);
    try testing.expectError(error.ReachedUnreachable, s.begin(head ++ "false" ++ tail, "start"));
    try testing.expectEqualStrings("caught unexpected error 'Bad'", s.diagnostic.?.reason.lowering);
}

test "a file initializer evaluates before freezing optional slice fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const R = struct { n: u8, tail: ?[]const u8 = null };
        \\fn parse(text: []const u8) !R {
        \\    if (text.len == 0) return error.Empty;
        \\    var result = R{ .n = text[0] };
        \\    if (text.len > 1) result.tail = text[1..];
        \\    return result;
        \\}
        \\fn read() R { return parse("
    ;
    const tail =
        \\") catch unreachable; }
        \\const value: R = read();
        \\export fn start() u8 {
        \\    const v = value;
        \\    return if (v.tail == null) v.n else v.tail.?[0];
        \\}
    ;
    try testing.expectError(error.ReachedUnreachable, s.begin(head ++ tail, "start"));
    var text: Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    try s.diagnostic.?.write(&text.writer);
    try testing.expectEqualStrings(
        \\root.zig:8:38: error: caught unexpected error 'Empty'
        \\root.zig:3:37: note: error returned here
        \\root.zig:9:22: note: called at comptime here
        \\
    , text.written());
    try tests.checkSource(&s, head ++ "x" ++ tail, "start", 'x');
    try tests.checkSource(&s, head ++ "abc" ++ tail, "start", 'b');
}

test "comptime catch lists failed returns before the still active calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestLibrary("root.zig");
    try testing.expectError(error.ReachedUnreachable, s.supply(
        \\fn read(ok: bool) !void {
        \\    if (ok) return;
        \\    return error.Empty;
        \\}
        \\fn parse() !void { try read(false); }
        \\fn load() !void { return parse(); }
        \\fn run() void { load() catch unreachable; }
        \\comptime { run(); }
    ));
    var text: Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    try s.diagnostic.?.write(&text.writer);
    try testing.expectEqualStrings(
        \\root.zig:7:30: error: caught unexpected error 'Empty'
        \\root.zig:3:18: note: error returned here
        \\root.zig:5:20: note: error returned here
        \\root.zig:6:19: note: error returned here
        \\root.zig:8:15: note: called at comptime here
        \\
    , text.written());
}

test "comptime catch names the saved failure even after a different error" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestLibrary("root.zig");
    try testing.expectError(error.ReachedUnreachable, s.supply(
        \\fn first() !void { return error.First; }
        \\fn second() !void { return error.Second; }
        \\fn run() !void {
        \\    const saved = first();
        \\    second() catch {};
        \\    return saved;
        \\}
        \\comptime { run() catch unreachable; }
    ));
    try testing.expectEqualStrings("caught unexpected error 'First'", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(3, s.diagnostic.?.notes.len);
}

test "comptime trace counts distinct value calls at the same return" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestLibrary("root.zig");
    try testing.expectError(error.ReachedUnreachable, s.supply(
        \\fn fail(x: u8) !void { _ = x; return error.Bad; }
        \\comptime {
        \\    fail(1) catch {};
        \\    fail(2) catch {};
        \\    fail(1) catch unreachable;
        \\}
    ));
    try testing.expectEqual(1, s.diagnostic.?.notes.len);
    try testing.expectEqualStrings("error returned here (2 times)", s.diagnostic.?.notes[0].message);
}

test "comptime trace counts both calls with the same mutable argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestLibrary("root.zig");
    try testing.expectError(error.ReachedUnreachable, s.supply(
        \\fn fail(x: *u8) !void { x.* += 1; return error.Bad; }
        \\comptime {
        \\    var n: u8 = 0;
        \\    fail(&n) catch {};
        \\    fail(&n) catch unreachable;
        \\}
    ));
    try testing.expectEqual(1, s.diagnostic.?.notes.len);
    try testing.expectEqualStrings("error returned here (2 times)", s.diagnostic.?.notes[0].message);
}

test "comptime trace includes the returned catch fallback" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestLibrary("root.zig");
    try testing.expectError(error.ReachedUnreachable, s.supply(
        \\fn first() !void { return error.First; }
        \\fn retry() !void { return error.Second; }
        \\fn run() !void { return first() catch retry(); }
        \\comptime { run() catch unreachable; }
    ));
    try testing.expectEqualStrings("caught unexpected error 'Second'", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(3, s.diagnostic.?.notes.len);
}

test "a comptime catch only discards a payload on success" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn read(ok: bool) !u8 { if (ok) return 3; return error.Empty; }\n";
    _ = try s.requestLibrary("root.zig");
    try testing.expectEqual(null, try s.supply(prefix ++ "comptime { read(false) catch {}; }"));
    s.cancel();
    _ = try s.requestLibrary("root.zig");
    try testing.expectError(error.ReachedUnreachable, s.supply(prefix ++ "comptime { read(true) catch {}; }"));
    try testing.expectEqualStrings("value of type 'u8' ignored", s.diagnostic.?.reason.lowering);
}

test "comptime expression: a guarded break exits only on the taken edge" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(c: bool) u8 {
        \\    var n: u8 = 2;
        \\    blk: {
        \\        if (c) { comptime break :blk; }
        \\        n = 7;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return run(true) * 10 + run(false); }
    , "start", 27);
    try testing.expectError(error.UnsupportedBody, s.begin("export fn start() u8 { blk: { if (true) { comptime break :blk 1; } } return 9; }", "start"));
}

test "labeled comptime exits preserve effects and select only the reached value" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn twice(x: u8) u8 { return x * 2; }
        \\export fn start() u8 {
        \\    const T = comptime ty: { break :ty @Int(.unsigned, 8); };
        \\    const n = comptime value: {
        \\        var x: u8 = 7;
        \\        x += 4;
        \\        break :value twice(x);
        \\    };
        \\    const v = comptime empty: { if (false) break :empty 91; };
        \\    const k = comptime early: { if (true) break :early 3; };
        \\    if (T == u8 and v == {}) return n + k;
        \\    return 0;
        \\}
    , "start", 25);
    const guarded = "export fn start() u8 { const n = comptime b: { if (";
    const tail = ") break :b 17; if (true) @compileError(\"reached\"); break :b 29; }; return n; }";
    try testing.expectError(error.ComptimeError, s.begin(guarded ++ "false" ++ tail, "start"));
    try tests.checkSource(&s, guarded ++ "true" ++ tail, "start", 17);
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\export fn start() u8 {
        \\    const n = comptime b: { defer unreachable; break :b 7; };
        \\    return n;
        \\}
    , "start"));
}

test "comptime exits freeze inferred fields in logical order before releasing the frame" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const t = comptime b: {
        \\        var x: i16 = -11;
        \\        x += 2;
        \\        break :b .{ x, 7, x < 0, {}, @as(u8, @intCast(-x)) };
        \\    };
        \\    const a = comptime b: {
        \\        var y: u8 = 20;
        \\        _ = &y;
        \\        break :b .{ .high = y, .low = y + 1 };
        \\    };
        \\    if (@sizeOf(@TypeOf(t)) != 0 or @sizeOf(@TypeOf(a)) != 0) return 1;
        \\    if (!t[2] or t[0] != -9 or @TypeOf(t[3]) != void) return 0;
        \\    return a.high + a.low + t[1] + t[4];
        \\}
    , "start", 57);
}

test "inline iteration sees computed fields on both sides of a comptime integer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn twice(n: u8) u8 { return n * 2; }
        \\export fn start() u8 {
        \\    const t = comptime b: {
        \\        var n: u8 = 4;
        \\        n += 1;
        \\        break :b .{ n, 3, twice(n) };
        \\    };
        \\    var sum: u8 = 0;
        \\    inline for (t) |v| sum = sum * 2 + v;
        \\    return sum;
        \\}
    , "start", 36);
}

test "file array initializer shifts a literal by the loop counter before narrowing" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const bits = @min(32, @bitSizeOf(usize) - 4);
        \\const table = blk: {
        \\    var a: [bits + 1]u32 = undefined;
        \\    for (a[0..bits], 0..) |*item, i| {
        \\        item.* = (1 << i) * 3 / 5;
        \\    }
        \\    a[bits] = (1 << bits) - 1;
        \\    break :blk a;
        \\};
        \\fn get(i: usize) u32 { return table[i]; }
        \\export fn start() u8 {
        \\    if (get(31) != 1288490188 or get(32) != 4294967295) return 1;
        \\    return @intCast(get(5));
        \\}
    , "start", 19);
}

test "labeled comptime array survives the interpreter frame" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime T: type) [3]T { return .{ 1, 513, 7 }; }
        \\fn get(comptime T: type, index: usize) T {
        \\    const table = comptime b: { break :b make(T); };
        \\    return table[index];
        \\}
        \\export fn start() u16 { return get(u16, 1); }
    , "start", 513);
}

test "comptime type aliases share one cell but loaded types survive writes and edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    comptime var T: type = undefined;
        \\    const p = &T;
        \\    comptime {
        \\        var U: type = i32;
        \\        const alias = &U;
        \\        if (@TypeOf(alias) != *type or @TypeOf(p.*) != type) @compileError("shape");
        \\        alias.* = f32;
        \\        if (U != f32 or *U != *f32) @compileError("store");
        \\        p.* = U;
        \\    }
        \\    return @sizeOf(T);
        \\}
    , "start", 4);
    const head =
        \\export fn start() usize {
        \\    comptime var T: type = u8;
        \\    comptime var U = u8;
        \\    const p = &T;
        \\    const q: *type = p;
        \\    const view: *const type = p;
        \\    if (@TypeOf(p) != *type or q == &U) return 1;
        \\    const Old = T;
        \\    q.* = u16;
        \\    const Middle = view.*;
        \\    T =
    ;
    const tail =
        \\;
        \\    if (*Old != *u8 or U != u8 or Middle != u16) return 2;
        \\    return @sizeOf(p.*);
        \\}
    ;
    try tests.checkSource(&s, head ++ " u32" ++ tail, "start", 4);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " 42" ++ tail, "start"));
    try tests.checkSource(&s, head ++ " u64" ++ tail, "start", 8);
}

test "a type switch passes a struct declaration address to a comptime argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Full = struct { const T = u64; };
        \\const Wide = struct { const T = u128; };
        \\fn matches(comptime tables: anytype, comptime T: type) bool {
        \\    if (@TypeOf(tables) != *const type) return false;
        \\    return tables.T == T;
        \\}
        \\fn check(comptime T: type) bool {
        \\    const tables = switch (T) {
        \\        u64 => &Full,
        \\        u128 => &Wide,
        \\        else => unreachable,
        \\    };
        \\    if (tables == &Full) return matches(tables, T) and tables.* == Full;
        \\    return matches(tables, T) and tables.* == Wide;
        \\}
        \\export fn start() u8 {
        \\    if (!check(u64) or !check(u128)) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "comptime type cells reject conditional and read-only writes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() usize { return change(true); }
        \\fn change(b: bool) usize {
        \\    comptime var T: type = u8;
    ;
    const tail = " return @sizeOf(T); }";
    try testing.expectError(error.RuntimeArgument, s.begin(head ++ "if (b) { T = u16; }" ++ tail, "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(head ++ "const p = &T; if (b) { p.* = u16; }" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "_ = b; const p: *const type = &T; p.* = u16;" ++ tail, "start"));
    try testing.expectError(error.Uninitialized, s.begin(head ++ "_ = b; T = undefined;" ++ tail, "start"));
}

test "comptime field and cast aliases share storage while loads snapshot it" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Pair = extern struct { lo: u8, hi: u8 };
        \\    comptime var pair = Pair{ .lo = 3, .hi = 7 };
        \\    const first: *u8 = @ptrCast(&pair);
        \\    const alias = &pair.lo;
        \\    const old = first.*;
        \\    alias.* = 11;
        \\    const middle = first.*;
        \\    first.* = 19;
        \\    return old + middle + alias.* + pair.hi;
        \\}
    , "start", 40);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    comptime var n: u8 = 4;
        \\    const alias = &n;
        \\    const old = alias.*;
        \\    alias.* += 9;
        \\    const middle = n;
        \\    n = 29;
        \\    return old + middle + alias.*;
        \\}
    , "start", 46);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Source = extern struct { whole: u16, tail: u8 };
        \\    const View = extern struct { a: u8, b: u8, last: u8 };
        \\    comptime var src: Source = .{ .whole = 123, .tail = 9 };
        \\    const view: *const View = @ptrCast(&src);
        \\    const old = view.last;
        \\    src.tail += 13;
        \\    return old + view.last;
        \\}
    , "start", 31);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Source = extern struct { a: u8, b: u8 };
        \\    const View = extern struct { x: u8, y: u8 };
        \\    comptime var src = Source{ .a = 3, .b = 6 };
        \\    const view: *View = @ptrCast(&src);
        \\    view.y = 18;
        \\    @as(*u8, @ptrCast(&src)).* = 5;
        \\    return src.a + src.b;
        \\}
    , "start", 23);
}

test "an extern view uses the comptime variable's declared alignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const Source = extern struct { a: u16, b: u16, c: u8 };
        \\    const View = extern struct { prefix: u32 align(2), tail: u8 };
        \\    comptime var src align(
    ;
    const tail =
        \\) = Source{ .a = 7, .b = 23, .c = 89 };
        \\    const view: *const View = @ptrCast(&src);
        \\    return view.tail;
        \\}
    ;
    try tests.checkSource(&s, head ++ "2" ++ tail, "start", 89);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "1" ++ tail, "start"));
}

test "comptime field and cast aliases cannot escape or write runtime data" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u8 { return change(1); }
        \\fn change(x: u8) u8 {
        \\    const Pair = extern struct { lo: u8, hi: u8 };
        \\    comptime var pair = Pair{ .lo = 3, .hi = 7 };
        \\    const p = &pair.lo;
    ;
    try testing.expectError(error.RuntimeArgument, s.begin(head ++ "p.* = x; return pair.lo; }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(head ++ "if (x == 0) { p.* = 6; } return pair.lo; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "return read(p) + x; } fn read(q: *u8) u8 { return q.*; }", "start"));
    const cast =
        \\export fn start() u8 {
        \\    const Source = extern struct { whole: u16, tail: u8 };
        \\    const View = extern struct { a: u8, b: u8, last: u8 };
        \\    comptime var src: Source = .{ .whole = 123, .tail = 9 };
        \\    const view: *const View = @ptrCast(&src);
    ;
    try testing.expectError(error.TypeMismatch, s.begin(cast ++ "return view.b; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(cast ++ "view.last = 1; return src.tail; }", "start"));
}

test "optional array views preserve the suffix, tags and access" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const a: ?[5]?u8 = [5]?u8{ 91, 32, 13, null, 7 };
        \\    const p = &a.?[2];
    ;
    try tests.checkSource(&s, head ++
        \\    const copy: [3]?u8 = @as(*const [3]?u8, @ptrCast(p)).*;
        \\    if (copy[1] != null) return 0;
        \\    return copy[0].? + copy[2].?;
        \\}
    , "start", 20);
    inline for (.{ "*[3]?u8", "*const [4]?u8", "*const [3]?i8" }) |ty| {
        const source = head ++ "const copy = @as(" ++ ty ++ ", @ptrCast(p)).*; _ = copy; return 1; }";
        try testing.expectError(error.TypeMismatch, s.begin(source, "start"));
    }
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var a = [5]?u8{ 91, 32, 13, null, 7 };
        \\    const p = &a[2];
        \\    const copy: [3]?u8 = @as(*[3]?u8, @ptrCast(p)).*;
        \\    p.* = 21;
        \\    return copy[0].? + a[2].?;
        \\}
    , "start", 34);
}

test "comptime byte storage aliases extern fields with declared alignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn start() u8 { comptime var bytes align(";
    const body =
        \\) = [_]u8{ 1, 2, 3, 4, 5, 6 };
        \\    const S = extern struct { x: u32 align(2), z: u8 };
        \\    comptime var p = @as(*
    ;
    const tail =
        \\S, @ptrCast(&bytes));
        \\    const q = &p.z;
        \\    const old = q.*;
        \\    q.* = 37;
        \\    return bytes[4] + old;
        \\}
    ;
    try tests.checkSource(&s, head ++ "2" ++ body ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "1" ++ body ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "2" ++ body ++ "const " ++ tail, "start"));
}

test "comptime byte pointers into extern words preserve edits and reject padding" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const S = extern struct { x: u32, z: u8 };
        \\    comptime var src = S{ .x = 0x12345678, .z = 67 };
        \\    comptime var p = @as(*[@sizeOf(S)]u8, @ptrCast(&src));
        \\    const q = &p[
    ;
    const tail =
        \\];
        \\    const b = &p[4];
        \\    b.* = 37;
        \\    return src.z + q.*;
        \\}
    ;
    try tests.checkSource(&s, head ++ "3" ++ tail, "start", 55);
    try tests.checkSource(&s, head ++ "5]; _ = q; return p[3]; }", "start", 18);
    try testing.expectError(error.Uninitialized, s.begin(head ++ "5" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "8" ++ tail, "start"));
}

test "comptime byte views initialize extern fields but not padding" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u32 {
        \\    const T = extern struct { tag: u8, data: u32 };
        \\    comptime var x: T = undefined;
        \\    const bytes: *[8]u8 = @ptrCast(&x);
    ;
    try tests.checkSource(&s, head ++ "@memset(bytes, 53); return x.data; }", "start", 0x35353535);
    try tests.checkSource(&s, head ++ "@memcpy(bytes, \"abcdefgh\"); return x.data; }", "start", 0x68676665);
    try testing.expectError(error.Uninitialized, s.begin(head ++ "@memset(bytes, 53); return bytes[1]; }", "start"));
    try testing.expectError(error.Uninitialized, s.begin(head ++ "const old = x.data; @memset(bytes, 53); return old; }", "start"));
}

test "comptime byte cursor recovers whole record elements only" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u8 { return 1; }
        \\comptime {
        \\    const T = struct { a: u16, b: u16 };
        \\    var arr: [2]T = .{ .{ .a = 1, .b = 2 }, .{ .a = 3, .b = 4 } };
        \\    const bytes: [*]align(2) u8 = @ptrCast(&arr);
        \\    const view: *T = @ptrCast(bytes +
    ++ " ";
    const tail = "); if (view.a != 3) unreachable; }";
    try tests.checkSource(&s, head ++ "4" ++ tail, "start", 1);
    try testing.expectError(error.UnsupportedExpression, s.begin(head ++ "2" ++ tail, "start"));
    try testing.expectError(error.OutOfBounds, s.begin(head ++ "8" ++ tail, "start"));
}

test "comptime empty writes stop at the endpoint" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn start() u8 { comptime var a: [3]u8 = \"abc\".*; ";
    try tests.checkSource(&s, head ++ "a[3..3].* = .{}; return a[2]; }", "start", 'c');
    try testing.expectError(error.IndexOutOfBounds, s.begin(head ++ "a[4..4].* = .{}; return a[2]; }", "start"));
    const past = "fn past(bytes: []const u8) u8 { return bytes.ptr[3]; }";
    try testing.expectError(error.OutOfBounds, s.begin(past ++ head ++ "a[3..3].* = .{}; return comptime past(&a); }", "start"));
}

test "an extern array default splats only the payload and stores a distinct sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 { return 1; }
        \\comptime {
        \\    var x: extern struct { h: u8, a: [3:7]u16 = @splat(513), t: u8 } = .{ .h = 9, .t = 27 };
        \\    x.a[1] = 33;
        \\    if (x.h != 9 or x.a[0] != 513 or x.a[1] != 33 or x.a[2] != 513 or x.a[3] != 7 or x.t != 27) unreachable;
        \\}
    , "start", 1);
}

test "comptime division distinguishes a zero divisor from an inexact operation" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "fn id(y: u8) u8 { return y; }\nfn calc(x: u8) u8 { return ";
    const call = "; }\ncomptime { _ = calc(";
    inline for (.{
        .{ "10 / x", "0", error.DivisionByZero, "10 / " },
        .{ "10 % x", "0", error.DivisionByZero, "10 % " },
        .{ "@divExact(10, x)", "0", error.DivisionByZero, "@divExact(10, " },
        .{ "@divExact(10, x)", "3", error.UnexpectedRemainder, "" },
        .{ "10 / id(x)", "0", error.DivisionByZero, "10 / id" },
        .{ "@divExact(10, id(x))", "3", error.UnexpectedRemainder, "" },
    }) |case| {
        const expr, const arg, const err, const before = case;
        _ = try s.requestLibrary("root.zig");
        try testing.expectError(err, s.supply(head ++ expr ++ call ++ arg ++ "); }"));
        const d = s.diagnostic.?;
        try testing.expectEqual(head.len + before.len, d.span.main);
        try testing.expectEqual(if (err == error.DivisionByZero) .division_by_zero else .unexpected_remainder, d.reason);
        try testing.expectEqual(1, d.notes.len);
        try testing.expectEqualStrings("called at comptime here", d.notes[0].message);
        try testing.expectEqual(3, d.notes[0].location.line);
        try testing.expectEqual(20, d.notes[0].location.column);
    }
}

test "comptime overflow after a nested call reports the logical operands' result at the operator" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "+", "*", "-" }, .{ "-66", "189", "-68" }, .{ "-3", "-3", "5" }) |op, value, rhs| {
        const source = "fn id(x: i7) i7 { return x; }\n" ++
            "fn calc() i7 {\n    return id(-63) " ++ op ++ " " ++ rhs ++ ";\n}\n" ++
            "export fn start() i8 { return comptime calc(); }";
        try testing.expectError(error.Overflow, s.begin(source, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqual(3, d.location.line);
        try testing.expectEqual(20, d.location.column);
        var text: Io.Writer.Allocating = .init(gpa);
        defer text.deinit();
        try d.writeMessage(&text.writer);
        try testing.expectEqualStrings("overflow of integer type 'i7' with value '" ++ value ++ "'\n", text.written());
    }
}

test "address type query checks the inferred initializer and identifies its comptime call" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const n = twice(";
    const tail = ");\nfn twice(x: u8) u8 { return x + x; }\nexport fn start() usize { return @sizeOf(@TypeOf(&n)); }";
    try tests.checkSource(&s, head ++ "127" ++ tail, "start", 8);
    try testing.expectError(error.Overflow, s.begin(head ++ "128" ++ tail, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqual(256, d.reason.overflow.value.?);
    try testing.expectEqual(2, d.location.line);
    try testing.expectEqual(31, d.location.column);
    try testing.expectEqual(1, d.notes.len);
    try testing.expectEqual(1, d.notes[0].location.line);
    try testing.expectEqual(head.len, d.notes[0].location.column);
    try testing.expectEqualStrings("called at comptime here", d.notes[0].message);
}

test "only a failing intCast blames the operand, not a successful inner cast" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn start() u8 { const x: u8 = ";
    const tail = "; return x; }";
    try testing.expectError(error.OutOfRange, s.begin(head ++ "@intCast(300)" ++ tail, "start"));
    try testing.expectEqual(head.len + "@intCast(".len, s.diagnostic.?.span.main);
    try testing.expectError(error.OutOfRange, s.begin(head ++ "@as(u16, 300)" ++ tail, "start"));
    try testing.expectEqual(head.len, s.diagnostic.?.span.main);
}

test "integer diagnostics preserve the mathematical result and distinguish a bad shift count" {
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, anyerror, []const u8, []const u8 }{
        .{ "@as(i7, -64) / -1", error.Overflow, "/", "overflow of integer type 'i7' with value '64'" },
        .{ "@shlExact(@as(i7, -19), 2)", error.Overflow, "@shlExact", "overflow of integer type 'i7' with value '-76'" },
        .{ "@as(u8, 3) << 9", error.OutOfRange, "9", "type 'u3' cannot represent integer value '9'" },
    }) |case| {
        const source = try gpa.printSentinel("export fn start() i16 {{\n    return {s};\n}}", .{case[0]}, 0);
        defer gpa.free(source);
        try testing.expectError(case[1], s.begin(source, "start"));
        const d = s.diagnostic.?;
        try testing.expectEqual(std.mem.find(u8, source, case[2]).?, d.span.main);
        var text: Io.Writer.Allocating = .init(gpa);
        defer text.deinit();
        try d.writeMessage(&text.writer);
        try testing.expectEqualStrings(case[3], std.mem.trimEnd(u8, text.written(), "\n"));
    }
}

test "file record calls freeze the constructor result and rebind after failed edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Pair = struct {
        \\    a: u8, b: u8,
        \\    fn init(n: u8) Pair { return .{ .a = n, .b = n + (
    ;
    const middle =
        \\) }; }
        \\    fn get(self: Pair) u8 { return self.a + self.b; }
        \\};
        \\fn make(n: u8) Pair { return Pair.init(n); }
        \\const first = Pair.init(
    ;
    const tail =
        \\);
        \\const second: Pair = make(first.get());
        \\export fn start() u8 { return second.get() + first.get(); }
    ;
    const base = head ++ "1" ++ middle;
    // Each pair sums n and n + step. The second starts at the first sum,
    // so the two method calls return 6n + 4step in total.
    inline for (.{ 3, 11, 11, 0 }, .{ 1, 1, 3, 1 }, 0..) |n, step, i| {
        const source = head ++ std.fmt.comptimePrint("{d}", .{step}) ++ middle ++ std.fmt.comptimePrint("{d}", .{n}) ++ tail;
        try tests.checkSource(&s, source, "start", 6 * n + 4 * step);
        try testing.expectEqual(@as(usize, @intFromBool(i != 0)), s.committed.?.reused);
        if (i == 0) try testing.expectError(error.DependencyLoop, s.begin(base ++ "second.get()" ++ tail, "start"));
        if (i == 2) try testing.expectError(error.Overflow, s.begin(base ++ "255" ++ tail, "start"));
    }
}

test "file receiver follows a replaced imported constructor across rollback" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const item = @import("lib.zig").make(7);
        \\fn stable() u8 { return 3; }
        \\export fn start() u8 { return stable() + item.get(); }
    };
    const types =
        \\const A = struct { n: u8, pub fn get(self: A) u8 { return self.n; } };
        \\const B = struct { pad: u8, n: u8, pub fn get(self: B) u8 { return self.n * 2; } };
    ;
    const make = "pub fn make(x: u8) A { return .{ .n = x + ";
    const a = types ++ make ++ "1 }; }";
    const changed = types ++ make ++ "5 }; }";
    const b = types ++ "pub fn make(x: u8) B { return .{ .pad = 99, .n = x }; }";
    var files = [_]Session.Source{ root, .{ .path = "lib.zig", .bytes = a } };
    try tests.checkFiles(&s, &files, "start", 11);
    try testing.expectEqual(0, s.committed.?.reused);

    var fresh = Session.init(gpa);
    defer fresh.deinit();
    files[1].bytes = types;
    for ([_]*Session{ &s, &fresh }) |session| {
        try testing.expectError(error.MissingFile, session.beginFiles(&.{root}, "start"));
        try testing.expectError(error.UnknownFunction, session.beginFiles(&files, "start"));
    }
    try testing.expectEqualDeep(fresh.diagnostic, s.diagnostic);
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("make", d.reason.lookup.name);
    try testing.expectEqual(1, d.location.line);
    try testing.expectEqual(33, d.location.column);

    // A body edit keeps both helpers. A type change keeps only stable.
    inline for (.{ changed, b, a, a }, .{ 15, 17, 11, 11 }, .{ 2, 1, 1, 3 }) |lib, expected, reused| {
        files[1].bytes = lib;
        try tests.checkFiles(&s, &files, "start", expected);
        try testing.expectEqual(@as(usize, reused), s.committed.?.reused);
    }
}

test "selected compile errors concatenate a comptime slice after tuple reflection" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn verify(comptime label: []const u8, args: anytype) void {
        \\    const info = @typeInfo(@TypeOf(args));
        \\    switch (info.@"struct".field_names.len) {
        \\        1 => {},
        \\        2 => @compileError("pair '" ++ label ++ "'"),
        \\        else => @compileError("many '" ++ label ++ "'"),
        \\    }
        \\}
        \\export fn start() u8 { verify("xy", .{
    ;
    const tail = "}); return 42; }";
    inline for (.{ "1,2", "1,2,3" }, .{ "pair 'xy'", "many 'xy'" }) |args, message| {
        try testing.expectError(error.ComptimeError, s.begin(head ++ args ++ tail, "start"));
        try testing.expectEqualStrings(message, s.diagnostic.?.reason.lowering);
    }
    try tests.checkSource(&s, head ++ "1" ++ tail, "start", 42);
}

test "deferred diagnostics concatenate optional captures and record fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Row = struct { name: []const u8 };
        \\fn check(comptime row: Row) void {
        \\    var last: ?[]const u8 = null;
        \\    if (row.name.len ==
    ;
    const tail =
        \\    ) last = "first";
        \\    if (last) |prev| @compileError("duplicate " ++ prev ++ " " ++ row.name);
        \\}
        \\export fn start() u8 { comptime check(.{ .name = "ok" }); return 42; }
    ;
    try testing.expectError(error.ComptimeError, s.begin(head ++ " 2" ++ tail, "start"));
    try testing.expectEqualStrings("duplicate first ok", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, head ++ " 0" ++ tail, "start", 42);
}

test "comptime loops concatenate diagnostics only on the failing iteration" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Kind = enum { red, blue, green };
        \\comptime {
        \\    for ([_]Kind{ .red, .blue }) |k| {
        \\        if (k == .
    ;
    const tail =
        \\) { @compileError("bad '" ++ @tagName(k) ++ "'"); }
        \\    }
        \\}
        \\export fn start() u8 { return 42; }
    ;
    try tests.checkSource(&s, head ++ "green" ++ tail, "start", 42);
    try testing.expectError(error.ComptimeError, s.begin(head ++ "blue" ++ tail, "start"));
    try testing.expectEqualStrings("bad 'blue'", s.diagnostic.?.reason.lowering);
}

test "comptime diagnostics read the caught error or byte only on the failing path" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Reader = struct {
        \\    bytes: []const u8,
        \\    fn read(self: *@This()) !u8 {
        \\        if (self.bytes.len == 0) return error.Empty;
        \\        if (self.bytes[0] == '-') return error.Invalid;
        \\        return self.bytes[0];
        \\    }
        \\};
        \\fn parse(comptime text: []const u8) u8 {
        \\    var r: Reader = .{ .bytes = text };
        \\    const b = r.read() catch |err| @compileError(@errorName(err));
        \\    if (b != '.') @compileError("bad '" ++ &[1]u8{b} ++ "'");
        \\    return b;
        \\}
        \\export fn start() u8 { const b = comptime parse(
    ;
    const tail = "); return b; }";
    inline for (.{ "", "-", "!" }, .{ "Empty", "Invalid", "bad '!'" }) |input, message| {
        try testing.expectError(error.ComptimeError, s.begin(head ++ "\"" ++ input ++ "\"" ++ tail, "start"));
        try testing.expectEqualStrings(message, s.diagnostic.?.reason.lowering);
    }
    try tests.checkSource(&s, head ++ "\".\"" ++ tail, "start", '.');
}

test "comptime calls update the receiver without changing earlier record views" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Choice = union(enum) { none, name: []const u8 };
        \\const Item = struct { choice: Choice, n: usize };
        \\const State = struct {
        \\    pos: usize = 0,
        \\    fn next(s: *@This(), comptime text: []const u8) Item {
        \\        s.pos += 1;
        \\        return .{ .choice = .{ .name = text[1..3] }, .n = s.pos };
        \\    }
        \\};
        \\export fn start() usize {
        \\    comptime var x: State = .{ .pos = 5 };
        \\    const a = comptime x.next("abcd");
        \\    const b = comptime x.next("wxyz");
        \\    if (a.n != 6 or b.n != 7 or x.pos != 7) return 1;
        \\    return a.choice.name[0] + b.choice.name[1];
        \\}
    , "start", 'b' + 'y');
}

test "comptime record call snapshots survive nested receiver updates" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Model = struct { name: []const u8 };
        \\const Data = struct { const model: Model = .{ .name = "xyz" }; };
        \\const Counter = struct {
        \\    n: u8,
        \\    fn add(c: *Counter, n: u8) void { c.n += n; }
        \\};
        \\const State = struct { model: *const Model, counter: Counter };
        \\fn init() State { return make(&Data.model); }
        \\fn make(m: *const Model) State { return .{ .model = m, .counter = .{ .n = 5 } }; }
        \\fn read(comptime x: State) u8 { return x.counter.n + @as(u8, @intCast(x.model.name.len)); }
        \\export fn start() u8 {
        \\    comptime var x = init();
        \\    const first = read(x);
        \\    comptime x.counter.add(26);
        \\    return first + read(x);
        \\}
    , "start", 42);
}

test "frozen fields specialize a call alongside runtime record arguments" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Side = enum { left, right };
        \\const Size = union(enum) { none, count: usize };
        \\const Item = struct { text: []const u8, side: Side, size: Size, fill: u8 };
        \\const Options = struct { side: Side, count: ?usize };
        \\fn make(comptime text: []const u8) Item {
        \\    return .{ .text = text, .side = .right, .size = .{ .count = 9 }, .fill = 7 };
        \\}
        \\fn read(comptime text: []const u8, comptime fill: u8, options: Options) u8 {
        \\    if (options.side != .right or options.count != 9) return 1;
        \\    if (text.len == 0) return 11;
        \\    return text[0] + fill;
        \\}
        \\fn run(comptime input: []const u8) u8 {
        \\    const item = comptime make(input);
        \\    const count = switch (item.size) { .none => null, .count => |n| n };
        \\    return read(item.text, item.fill, .{ .side = item.side, .count = count });
        \\}
        \\export fn start() u8 { return run(
    ;
    try tests.checkSource(&s, head ++ "\"a\"); }", "start", 104);
    try tests.checkSource(&s, head ++ "\"b\"); }", "start", 105);
    try tests.checkSource(&s, head ++ "\"\"); }", "start", 11);
}

test "comptime calls reborrow fixed byte views and their array copies across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn parse(comptime bytes: []const u8) u8 {
        \\    if (bytes.len == 0) return 3;
        \\    if (bytes.len != 2 or bytes[0] != 0) return 1;
        \\    return bytes[1];
        \\}
        \\fn read(comptime text: []const u8) u8 {
        \\    const view = text[1..4][1..3];
        \\    const copy = view.*;
        \\    const empty = text[2..2].*;
        \\    const a = comptime parse(&copy);
        \\    const b = comptime parse(view);
        \\    const c = comptime parse(&empty);
        \\    return a + b + c;
        \\}
        \\export fn start() u8 { return read(
    ;
    try tests.checkSource(&s, head ++ "\"xy\\x00Az\"); }", "start", 133);
    try tests.checkSource(&s, head ++ "\"xy\\x00Bz\"); }", "start", 135);
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\fn first(comptime bytes: []const u8) u8 { return bytes[0]; }
        \\fn read(text: []const u8) u8 {
        \\    const copy = text[1..3].*;
        \\    return comptime first(&copy);
        \\}
        \\export fn start() u8 { return read("abc"); }
    , "start"));
}

test "comptime array dereference snapshots a computed slice before its source changes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = struct { text: []const u8, n: usize };
        \\fn tail(bytes: []const u8) []const u8 { return bytes[1..]; }
        \\fn parse(comptime last: u8) Item {
        \\    var bytes = [_]u8{ 8, 0, 255, last };
        \\    const part = tail(&bytes);
        \\    const copy = part[0..part.len].*;
        \\    bytes[3] = 9;
        \\    return .{ .text = &copy, .n = bytes[3] };
        \\}
        \\export fn start() u8 {
        \\    const a = comptime parse(
    ;
    const tail =
        \\    );
        \\    if (a.n != 9 or a.text.len != 3) return 1;
        \\    if (a.text[0] != 0 or a.text[1] != 255) return 2;
        \\    return a.text[2];
        \\}
    ;
    try tests.checkSource(&s, head ++ "71" ++ tail, "start", 71);
    try tests.checkSource(&s, head ++ "38" ++ tail, "start", 38);
    try tests.checkSource(&s,
        \\const Item = struct { text: []const u8 };
        \\fn parse(comptime bytes: []const u8) Item {
        \\    const copy = bytes[0..bytes.len].*;
        \\    return .{ .text = &copy };
        \\}
        \\export fn start() usize { const a = comptime parse(""); return a.text.len; }
    , "start", 0);
    try tests.checkCompileOnly(&s,
        \\const Item = struct { text: []const u8 };
        \\fn parse(bytes: []const u8) Item {
        \\    const copy = bytes[0..2].*;
        \\    return .{ .text = &copy };
        \\}
        \\export fn start() u8 { const a = parse("abc"); return a.text[0]; }
    , "start");
}

test "comptime record results freeze byte views and only the active union payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Choice = union(enum) { none, count: usize, name: []const u8 };
        \\const Item = struct { first: Choice, second: Choice, last: Choice, text: []const u8 };
        \\export fn start() usize {
        \\    const item = comptime make("abcd");
        \\    if (item.second.name[2] != 'c') return 0;
        \\    if (item.text.len != 2) return 1;
        \\    if (item.last != .none or .none == item.second) return 7;
        \\    const view = item.second;
        \\    const c = comptime switch (view) { .name => |v| v[2], else => @compileError("dead") };
        \\    if (c != 'c') return 8;
        \\    switch (item.last) { .none => {}, else => return 2 }
        \\    switch (item.second) {
        \\        .name => |v| {
        \\            if (v.len != 4) return 3;
        \\            if (v[3] != 'd') return 4;
        \\        },
        \\        else => return 5,
        \\    }
        \\    const n = comptime switch (item.first) { .count => |v| v, else => 0 };
        \\    const ordinary = switch (item.first) { .count => |v| v, else => 0 };
        \\    if (n != ordinary) return 9;
        \\    if (n != item.first.count) return 6;
        \\    return n + item.text[0];
        \\}
        \\fn make(comptime bytes: []const u8) Item {
        \\    return Item{ .second = .{ .name = bytes }, .text = bytes[1..3], .last = .{ .none = {} }, .first = .{
    ;
    const tail = " } }; }";
    try tests.checkSource(&s, head ++ ".count = 513" ++ tail, "start", 611);
    try tests.checkSource(&s, head ++ ".count = 7" ++ tail, "start", 105);
    try testing.expectError(error.InactiveUnionField, s.compile(head ++ ".none = {}" ++ tail, "start"));
    try testing.expectError(error.MissingMember, s.compile(head ++ ".missing = 0" ++ tail, "start"));
    try tests.checkSource(&s, head ++ ".count = 513" ++ tail, "start", 611);
}

test "selected switch arms keep null distinct from zero through optional calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Choice = union(enum) { none, number: usize, named: []const u8 };
        \\const Item = struct { arg: Choice };
        \\fn wide(n: ?usize) usize { return n orelse 42; }
        \\fn narrow(n: ?u8) u8 { return n orelse 7; }
        \\export fn start() usize {
        \\    const item = comptime make();
        \\    const pos = comptime switch (item.arg) {
        \\        .none => null,
        \\        .number => |n| n,
        \\        .named => |text| text.len,
        \\    };
        \\    const other = switch (item.arg) { .none => null, else => 0 };
        \\    const a = comptime wide(pos);
        \\    return a + narrow(other);
        \\}
        \\fn make() Item { return .{ .arg = .{
    ;
    const tail = " } }; }";
    try tests.checkSource(&s, head ++ ".none = {}" ++ tail, "start", 49);
    try tests.checkSource(&s, head ++ ".number = 0" ++ tail, "start", 0);
    try tests.checkSource(&s, head ++ ".number = 513" ++ tail, "start", 513);
    try tests.checkSource(&s, head ++ ".named = \"xyz\"" ++ tail, "start", 3);
}

test "comptime switch captures a local union only with a known payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn read(n: u16) u16 {
        \\    const Choice = union(enum) { off, on: u16 };
        \\    const x = Choice{ .on =
    ;
    const tail =
        \\    };
        \\    if (x != .on) return 0;
        \\    const v = comptime switch (x) { .on => |value| value, else => 0 };
        \\    return n + v;
        \\}
        \\export fn start() u16 { return read(7); }
    ;
    try tests.checkSource(&s, head ++ "999" ++ tail, "start", 1006);
    try testing.expectError(error.RuntimeArgument, s.compile(head ++ "n" ++ tail, "start"));
}

test "only a matching tag literal compares with a frozen union" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const U = union(enum) { none, count: u16 };
        \\const V = union(enum) { none, count: u16 };
        \\const Tag = enum { none, count };
        \\const Pair = struct { a: U, b: V };
        \\fn make() Pair { return .{ .a = .{ .count = 257 }, .b = .{ .count = 257 } }; }
        \\export fn start() u8 { const p = comptime make(); if (
    ;
    const tail = ") return 1; return 2; }";
    try tests.checkSource(&s, head ++ ".count == p.a" ++ tail, "start", 1);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "p.a == p.b" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "p.a != Tag.count" ++ tail, "start"));
    try testing.expectError(error.MissingMember, s.compile(head ++ "p.b == .missing" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "p.b != .count" ++ tail, "start", 2);
}

test "contextual returns resolve imported union fields through the defining file" {
    var s = Session.init(gpa);
    defer s.deinit();
    const def = "pub const Item = struct { value: Choice }; const Choice = union(enum) { none, n: u16 };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn make() lib.Item { return .{ .value = .{ .n = 300 } }; }
        \\export fn start() u16 {
        \\    const item = comptime make();
        \\    return item.value.n;
        \\}
        },
        .{ .path = "lib.zig", .bytes = def },
    };
    try tests.checkFiles(&s, &files, "start", 300);
    files[1].bytes = "pub const Item = struct { value: Choice }; const Choice = union(enum) { none, n: u8 };";
    try testing.expectError(error.OutOfRange, s.compileFiles(&files, "start"));
    files[1].bytes = def;
    try tests.checkFiles(&s, &files, "start", 300);
}

test "runtime union checks track changes in tag order even at identical record layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = struct { choice: Choice };
        \\fn read(item: Item) u8 { if (item.choice != .small) return 0; return item.choice.small; }
        \\export fn start() u8 { return read(Item{ .choice = .{ .small = 41 } }); }
        \\const Choice = union(enum) {
    ;
    try tests.checkSource(&s, head ++ " small: u8, other: u8 };", "start", 41);
    try tests.checkSource(&s, head ++ " other: u8, small: u8 };", "start", 41);
    try testing.expectError(error.MissingMember, s.compile(head ++ " other: u8, new: u8 };", "start"));
    try tests.checkSource(&s, head ++ " small: u8, other: u8 };", "start", 41);
    try tests.checkSource(&s,
        \\const Item = struct { choice: Choice };
        \\const Choice = union(enum) { small: u8, other: u8 };
        \\fn read(item: Item) u8 { return item.choice.small; }
        \\export fn start() u8 { return read(Item{ .choice = .{ .other = 41 } }); }
    , "start", error.ReachedUnreachable);
}

test "comptime methods commit scalar fields once, including on null returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    comptime var x: lib.Cursor = .{ .limit = 2 };
        \\    comptime var y: lib.Cursor = .{ .limit = 1 };
        \\    const indexed = comptime x.take(1).?;
        \\    const first = comptime x.take(null) orelse @compileError("empty");
        \\    const skipped = comptime x.take(32);
        \\    const other = comptime y.take(null).?;
        \\    const second = comptime x.take(null).?;
        \\    const exhausted = comptime x.take(null);
        \\    if (indexed != 1 or first != 0 or other != 0 or second != 1) return 1;
        \\    if (skipped != null or exhausted != null) return 2;
        \\    if (x.pos != 3 or y.pos != 1) return 3;
        \\    return x.total;
        \\}
    };
    const lib =
        \\const Count = u8;
        \\pub const Cursor = struct {
        \\    pos: usize = 0, limit: usize, total: Count = 7,
        \\    pub fn take(c: *@This(), index: ?usize) ?usize {
        \\        const n = index orelse b: {
        \\            const old = c.pos;
        \\            c.pos += 1;
        \\            break :b old;
        \\        };
        \\        if (n >= c.limit) return null;
        \\        c.total += @as(u5, @intCast(n));
        \\        return n;
        \\    }
        \\};
    ;
    try tests.checkFiles(&s, &.{ root, .{ .path = "lib.zig", .bytes = lib } }, "start", 9);
    try testing.expectError(error.ComptimeError, s.begin(
        \\fn absent() ?usize { return null; }
        \\export fn start() usize {
        \\    const n = comptime absent() orelse @compileError("empty");
        \\    return n;
        \\}
    , "start"));
    try testing.expectEqualStrings("empty", s.diagnostic.?.reason.lowering);
}

test "implicit comptime loop locals retain both words" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime I: type) type {
        \\    return struct {
        \\        const data = blk: {
        \\            var values: [4]I = undefined;
        \\            for (&values, 0..) |*entry, i| {
        \\                var x: I = i;
        \\                x = (x << 73) | (x + 7);
        \\                entry.* = x;
        \\            }
        \\            break :blk values;
        \\        };
        \\        pub fn get(i: usize) I { return data[i]; }
        \\    };
        \\}
        \\const T = Table(u82);
        \\export fn start() u8 { return @truncate((T.get(3) >> 73) + T.get(1)); }
    , "start", 11);
}

test "a constant block freezes array fields with named integer elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Word = usize;
        \\const Table = struct { a: [6]Word, b: [6]u8 };
        \\const table: Table = init: {
        \\    var b: [6]u8 = @splat(0);
        \\    var a: [6]Word = @splat(0);
        \\    for (2..6) |i| {
        \\        b[i] = @intCast(i + 3);
        \\        a[i] = i * b[i];
        \\    }
        \\    break :init Table{ .a = a, .b = b };
        \\};
        \\fn pick(i: u8) usize {
        \\    const copy = table;
        \\    return table.a[i] + copy.b[i];
        \\}
        \\export fn start() usize { return pick(0) + pick(2) + pick(5); }
    , "start", 63);
}

test "factory tables follow record captures and initializer edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const start =
        \\fn Params(comptime T: type) type { return struct { poly: T, reverse: bool }; }
        \\fn Code(comptime T: type, comptime cfg: Params(T)) type {
        \\    return struct {
        \\        const Lane = if (@bitSizeOf(T) < 8) u8 else T;
        \\        fn orient(x: Lane) Lane {
        \\            if (cfg.reverse) return @bitReverse(x) else return x;
        \\        }
        \\        const words = make: {
        \\            @setEvalBranchQuota(
    ;
    const loop =
        \\);
        \\            const divisor = orient(cfg.poly);
        \\            var data: [256]Lane = undefined;
        \\            for (&data, 0..) |*ptr, byte| {
        \\                var v: Lane = byte;
        \\                if (cfg.reverse) {
        \\                    var n: usize = 0;
        \\                    while (n < 8) : (n += 1) { v = (v >> 1) ^ (divisor * (v & 1)); }
        \\                } else {
        \\                    v <<= @bitSizeOf(Lane) - 8;
        \\                    var n: usize = 0;
        \\                    while (n < 8) : (n += 1) { v = (v << 1) ^ (divisor * (v >> (@bitSizeOf(Lane) - 1))); }
        \\                }
        \\                ptr.* = v
    ;
    const prefix = start ++ "2500" ++ loop;
    const suffix =
        \\;
        \\            }
        \\            break :make data;
        \\        };
        \\        inline fn get(index: Lane) Lane { const i: u8 = @truncate(index); return words[i]; }
        \\    };
        \\}
        \\export fn main() u8 { return @truncate(C.get(393)); }
    ;
    const a = "const C = Code(u32, .{ .poly = 0x04c11db7, .reverse = true });";
    const b = "const C = Code(u32, .{ .poly = 0x1edc6f41, .reverse = true });";
    const c = "const C = Code(u32, .{ .poly = 0x1edc6f41, .reverse = false });";
    for ([_]struct { [:0]const u8, u32, bool, u32 }{
        .{ prefix ++ suffix ++ a, 0x04c11db7, true, 0 },
        .{ prefix ++ suffix ++ b, 0x1edc6f41, true, 0 },
        .{ prefix ++ suffix ++ c, 0x1edc6f41, false, 0 },
        .{ prefix ++ " ^ 73" ++ suffix ++ c, 0x1edc6f41, false, 73 },
    }) |edit| {
        const source, const poly, const reverse, const mask = edit;
        const image = try s.compile(source, "main");
        defer gpa.free(image);
        try tests.compareFresh(gpa, source, "main", image);
        const data = s.committed.?.data.values();
        try testing.expectEqual(1, data.len);
        try testing.expectEqual(1024, data[0].bytes.len);
        // Long division in 40 bits, with no truncation during reduction.
        const divisor = (@as(u64, 1) << 32) | poly;
        for (0..256) |index| {
            const byte: u8 = @intCast(index);
            var dividend = @as(u64, if (reverse) @bitReverse(byte) else byte) << 32;
            var bit: u6 = 8;
            while (bit != 0) {
                bit -= 1;
                if (dividend >> (32 + bit) != 0) dividend ^= divisor << bit;
            }
            const remainder: u32 = @intCast(dividend);
            const expected = (if (reverse) @bitReverse(remainder) else remainder) ^ mask;
            try testing.expectEqual(expected, std.mem.readInt(u32, data[0].bytes[index * 4 ..][0..4], .little));
            if (tests.native and index == 137) try tests.execute(image, .{ .exited = @truncate(expected) });
        }
    }
    try testing.expectError(error.BranchQuotaExceeded, s.compile(start ++ "2303" ++ loop ++ suffix ++ c, "main"));
    try testing.expectEqual(2303, s.diagnostic.?.reason.branch_quota);
}

test "inline switch captures factory constants with record type arguments but not runtime fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn Meta(comptime T: type, comptime n: comptime_int) type {
        \\    return struct { pub const Item = T; pub const width = n; };
        \\}
        \\fn Case(comptime T: type, comptime n: comptime_int) type {
        \\    return struct { pub const A = Meta(T, n); x: u8 };
        \\}
        \\const F = struct { a: u8 };
        \\const U = union(enum) { a: Case(F, 2), b: Case(F, 5) };
        \\fn calc(u: *U) u8 {
        \\    switch (u.*) {
        \\        inline else => |*p| {
        \\            const P = @TypeOf(p.*).A;
        \\            return p.x + comptime (
    ;
    const tail =
        \\ * P.width);
        \\        },
        \\    }
        \\}
        \\export fn main() u8 {
        \\    var a: U = .{ .a = .{ .x = 13 } };
        \\    var b: U = .{ .b = .{ .x = 19 } };
        \\    return 2 * calc(&a) + calc(&b);
        \\}
    ;
    try tests.checkSource(&s, head ++ "3" ++ tail, "main", 72);
    try testing.expectError(error.RuntimeArgument, s.compile(head ++ "p.x" ++ tail, "main"));
}

test "factory tables distinguish simultaneous scalar captures" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Make(comptime T: type, comptime seed: T, comptime flip: bool) type {
        \\    return struct {
        \\        const table = fill: {
        \\            var a: [7]T = undefined;
        \\            for (&a, 0..) |*p, i| {
        \\                var n: T = i;
        \\                if (flip) { n ^= seed; } else { n += seed; }
        \\                p.* = n;
        \\            }
        \\            break :fill a;
        \\        };
        \\        fn get(i: u8) T { return table[i]; }
        \\    };
        \\}
        \\const X = Make(u8, 7, true);
        \\const Y = Make(u8, 7, false);
        \\export fn main() u8 { return X.get(3) + Y.get(5); }
    ;
    try tests.checkSource(&s, source, "main", 16);
}

test "array initialization publishes one complete table and charges each back edge once" {
    var s = Session.init(gpa);
    defer s.deinit();
    const begin = "const lookup = blk: { @setEvalBranchQuota(";
    const loop =
        \\);
        \\    var table: [256]u32 = undefined;
        \\    for (&table, 0..) |*e, i| {
        \\        var crc: u32 = i;
        \\        var j: usize = 0;
        \\        while (j < 8) : (j += 1) {
        \\            crc = (crc >> 1) ^ ((crc & 1) * poly);
        \\        }
        \\        e.* = crc;
    ;
    const end =
        \\    }
        \\    break :blk table;
        \\};
        \\export fn main() u8 { return @truncate(lookup[137] ^ lookup[255]); }
    ;
    const first = "const poly = 0xedb88320;";
    const second = "const poly = 0x82f63b78;";
    for ([_]struct { [:0]const u8, u32 }{
        .{ first ++ begin ++ "2304" ++ loop ++ end, 0x04c11db7 },
        .{ second ++ begin ++ "2304" ++ loop ++ end, 0x1edc6f41 },
    }) |edit| {
        // Divide the reversed input polynomial MSB first, then reflect the remainder.
        var expected: [256]u32 = undefined;
        for (&expected, 0..) |*word, index| {
            var n: u32 = @bitReverse(@as(u32, @intCast(index)));
            for (0..8) |_| n = (n << 1) ^ (if (n >> 31 != 0) edit[1] else 0);
            word.* = @bitReverse(n);
        }
        const image = try s.compile(edit[0], "main");
        defer gpa.free(image);
        try tests.compareFresh(gpa, edit[0], "main", image);
        if (tests.native) try tests.execute(image, .{ .exited = @truncate(expected[137] ^ expected[255]) });

        try testing.expectError(error.ReachedUnreachable, s.compile(first ++ begin ++ "2500" ++ loop ++ "if (i == 137) unreachable;" ++ end, "main"));
        try testing.expectError(error.BranchQuotaExceeded, s.compile(first ++ begin ++ "2303" ++ loop ++ end, "main"));
        try testing.expectEqual(2303, s.diagnostic.?.reason.branch_quota);
        // Neither failed attempt may replace or mutate the last good table.
        const data = s.committed.?.data.values();
        try testing.expectEqual(1, data.len);
        try testing.expectEqual(.rodata, data[0].kind);
        try testing.expectEqual(1024, data[0].bytes.len);
        for (expected, 0..) |word, i| try testing.expectEqual(word, std.mem.readInt(u32, data[0].bytes[i * 4 ..][0..4], .little));
    }
}

test "factory array calls share a computed sibling type across argument values" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn width(n: u16) u16 {
        \\    var i: u16 = 0;
        \\    while (i <
    ;
    const tail =
        \\) i += 1;
        \\    return n;
        \\}
        \\fn Table(comptime bits: u16) type {
        \\    return struct {
        \\        const Entry = @Int(.unsigned, width(bits));
        \\        fn get(i: usize) Entry { return @intCast(i + 17); }
        \\        const items: [16]Entry = make: {
        \\            var a: [16]Entry = undefined;
        \\            for (&a, 0..) |*v, i| v.* = get(i);
        \\            break :make a;
        \\        };
        \\        fn last() u8 { return @intCast(items[15]); }
        \\    };
        \\}
        \\export fn start() u8 { return Table(9).last(); }
    ;
    try tests.checkSource(&s, head ++ " 100" ++ tail, "start", 32);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(head ++ " 1100" ++ tail, "start"));
}

test "comptime calls narrow each actual return without relaxing runtime returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    const narrow = "fn narrow(x: usize) u5 { var n: usize = 0; while (n < x) n += 1; return n; }";
    const head = narrow ++ "const items = make: { var a: [2]u5 = undefined; for (&a, 0..) |*v, i| v.* = narrow(i + ";
    const end = "); break :make a; }; export fn start() u8 { return items[1]; }";
    try tests.checkSource(&s, head ++ "30" ++ end, "start", 31);
    try testing.expectError(error.OutOfRange, s.begin(head ++ "31" ++ end, "start"));
    try testing.expectError(error.NarrowingReturn, s.begin(narrow ++ "export fn start() u8 { return narrow(30); }", "start"));
}

test "factory methods read the length and elements of a sibling array block" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn Table(comptime n: usize) type {
        \\    const Item = @Int(.unsigned, 8);
        \\    return struct {
        \\        const size = n + 1;
        \\        const items = make: {
        \\            const values = [_]u16{ 11, 22, 33,
    ;
    const body =
        \\            };
        \\            var a: [size]Item = undefined;
        \\            for (&a, values[0..size]) |*x, v| x.* = @truncate(v);
        \\            break :make a;
        \\        };
        \\        fn get() usize { return items.len + items[items.len - 1]; }
        \\    };
        \\}
        \\export fn start() usize { return Table(
    ;
    const tail = ").get(); }";
    try tests.checkSource(&s, head ++ "38" ++ body ++ "3" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "44" ++ body ++ "3" ++ tail, "start", 48);
    try tests.checkSource(&s, head ++ "44" ++ body ++ "2" ++ tail, "start", 36);
}

test "factory array block resolves the captured integer width" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\fn Table(comptime bits: u16) type {
        \\    return struct {
        \\        const Entry = @Int(.unsigned, bits);
        \\        const items: [3]Entry = make: {
        \\            var a: [3]Entry = undefined;
        \\            for (&a, 0..) |*x, i| x.* = @intCast(7 + i * 13);
        \\            break :make a;
        \\        };
        \\        fn get(i: usize) u8 { return @intCast(items[i]); }
        \\    };
        \\}
        \\export fn start() u8 { return Table(
    ;
    const end = ").get(2); }";
    try tests.checkSource(&s, root ++ "9" ++ end, "start", 33);
    try testing.expectError(error.OutOfRange, s.begin(root ++ "5" ++ end, "start"));
}

test "imported tuple block projections retain array backing and bounds" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\pub const codes = pair[0];
        \\pub const bits = pair[1];
        \\const pair = blk: {
        \\    var codes_buf: [4]u16 = undefined;
        \\    var bits_buf: [4]u4 = undefined;
        \\    for (0..4,
    ;
    const tail =
        \\) |i, v| {
        \\        codes_buf[i] = @bitReverse(@as(u9, v));
        \\        bits_buf[i] = @intCast(i + 9);
        \\    }
        \\    break :blk .{ codes_buf, bits_buf };
        \\};
    ;
    const use =
        \\const t = @import("table.zig");
        \\fn view() *const [3]u16 { return t.codes[1..4]; }
        \\export fn start() u16 { return view()[2] + t.bits[1]; }
    ;
    var files = [_]Session.Source{ .{ .path = Files.root, .bytes = use }, .{ .path = "table.zig", .bytes = head ++ "256..260" ++ tail } };
    try tests.checkFiles(&s, &files, "start", 395);
    files[0].bytes =
        \\const t = @import("table.zig");
        \\fn pick(flag: bool, n: usize) u16 {
        \\    var a = [_]u16{ 1, 2 };
        \\    var b = [_]u4{ 3, 4 };
        \\    const codes, const bits = if (flag) .{ &t.codes, b[0..n] } else .{ a[0..n], &t.bits };
        \\    return codes[codes.len - 1] + bits[bits.len - 1];
        \\}
        \\export fn start() u16 { return pick(true, 1) + pick(false, 2); }
    ;
    try tests.checkFiles(&s, &files, "start", 385 + 3 + 2 + 12);
    files[0].bytes = use;
    files[1].bytes = head ++ "508..512" ++ tail;
    try tests.checkFiles(&s, &files, "start", 521);
    files[1].bytes = head ++ "509..513" ++ tail;
    try testing.expectError(error.OutOfRange, s.beginFiles(&files, "start"));
    files[1].bytes = head ++ "256..260" ++ tail;
    files[0].bytes = "export fn start() u16 { return @import(\"table.zig\").codes[4]; }";
    try testing.expectError(error.IndexOutOfBounds, s.beginFiles(&files, "start"));
}

test "array initializer loops carry inferred indices and guarded writes after a pointer call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn move(row: *[5]u32) void {
        \\    row[4] = 7 + row[1];
        \\    row[1] = 0;
        \\}
        \\const totals: [5]u32 = init: {
        \\    var counts: [5]u32 = @splat(0);
        \\    for (0..4) |i| {
        \\        var row: [5]u32 = @splat(0);
        \\        row[i] = @intCast(i + 1);
        \\        move(&row);
        \\        var pos = i;
        \\        while (row[pos] == 0) pos += 1;
        \\        for (0..5) |j| {
        \\            if (j != i and row[j] != 0) {
        \\                counts[j] += row[j];
        \\                counts[i] += @intCast(pos);
        \\            }
        \\        }
        \\    }
        \\    break :init counts;
        \\};
        \\export fn start() u32 { return totals[1] * 100 + totals[4]; }
    , "start", 430);
}

test "typed array block checks its declared shape before indexing" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\ = make: {
        \\    var a: [3]u16 = undefined;
        \\    for (&a, 0..) |*x, i| x.* = @intCast(7 + i * 13);
        \\    break :make a;
        \\};
        \\export fn start() u8 { return @intCast(items[2]); }
    ;
    try tests.checkSource(&s, "const items: [3]u16" ++ body, "start", 33);
    try testing.expectError(error.TypeMismatch, s.begin("const items: [2]u16" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("const items: [3]i16" ++ body, "start"));
}

test "array block snapshots before cleanup and only reads require initialized bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const use = "export fn main() u16 { return items[5]; }";
    const start = "const items = make: { var a: [7]u16 = undefined; for (&a, 0..) |*x, i| { ";
    const end = "x.* = @intCast(i * i * 301 + 17); } defer a[5] = 0; break :make a; };" ++ use;
    try tests.checkSource(&s, "const items = [_]u16{ 1, 2, 3, 4, 5, 6, 7 };" ++ use, "main", 6);
    try tests.checkSource(&s, start ++ "if (i != 3) " ++ end, "main", 7542);
    try tests.checkSource(&s, start ++ end, "main", 7542);
    try testing.expectEqual(0, s.committed.?.reused);
}

test "a comptime buffer view supplies the exact array length at execution" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const View = struct { bytes: []const u8 };
        \\fn fill(text: []const u8, out: []u8) !View {
        \\    if (text.len > out.len) return error.Full;
        \\    @memcpy(out[0..text.len], text);
        \\    return .{ .bytes = out[0..text.len] };
        \\}
        \\fn make(comptime text: []const u8) [2]u8 {
        \\    comptime var buf: [4]u8 = undefined;
        \\    const view = comptime fill(text, &buf) catch unreachable;
        \\    return view.bytes[0..view.bytes.len].*;
        \\}
    ;
    const tail =
        \\export fn start() u8 {
        \\    const result = comptime make(input);
        \\    return result[1] - result[0];
        \\}
    ;
    try tests.checkSource(&s, source ++ "\nconst input = \"ab\";\n" ++ tail, "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "\nconst input = \"a\";\n" ++ tail, "start"));
    try testing.expectEqualStrings("expected type '[2]u8', found '[1]u8'", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "\nconst input = \"abc\";\n" ++ tail, "start"));
    try testing.expectEqualStrings("expected type '[2]u8', found '[3]u8'", s.diagnostic.?.reason.lowering);
}

test "comptime record array returns freeze string slices but reject local storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn Row(comptime T: type) type { return struct { text: []const T }; }
        \\fn make(comptime n: usize) [n]Row(u8) {
    ;
    const tail =
        \\    const rows = [2]Row(u8){ .{ .text = "!" }, .{ .text = text } };
        \\    return rows;
        \\}
        \\fn read(i: usize) usize {
        \\    const rows = comptime make(2);
        \\    return rows[0].text[0] + rows[i].text[1] + rows[i].text.len;
        \\}
        \\export fn start() usize { return read(1); }
    ;
    try tests.checkSource(&s, head ++ "const text = \"x\\x07\";" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "var buf = [2]u8{ 120, 7 }; const text = &buf;" ++ tail, "start"));
}

test "a sparse file initializer relocates strings on both sides of an undefined descriptor" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Table = struct { values: [3][]const u8 = undefined };
        \\fn init() Table {
        \\    var t: Table = .{};
        \\    t.values[0] = "ab";
        \\    t.values[2] = "(";
        \\    return t;
        \\}
        \\const table = init();
        \\export fn start() u8 { return table.values[2][0] + @as(u8, @intCast(table.values[0].len)); }
    , "start", 42);
}

test "an undefined comptime array receives writes through a slice before return" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn fill(n: u8, dest: []u8) void { dest[0] = n; dest[1] = 11; }
        \\fn make(comptime n: u8) [2]u8 {
        \\    comptime var buf: [2]u8 = undefined;
    ;
    const tail =
        \\    fill(n, &buf);
        \\    return buf;
        \\}
        \\const data = make(31);
        \\export fn start() u8 { return data[0] + data[1]; }
    ;
    try tests.checkSource(&s, prefix ++ tail, "start", 42);
    try tests.checkSource(&s, prefix ++ "comptime " ++ tail, "start", 42);
}

test "a typed file array checks its computed initializer across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const make =
        \\fn make(comptime n: u8) [3]u8 { return .{ n, n + 1, n + 2 }; }
    ;
    const read =
        \\export fn start() u8 {
        \\    var buf: [4]u8 = undefined;
        \\    buf[0..3].* = bytes;
        \\    return buf[2];
        \\}
    ;
    try tests.checkSource(&s, make ++ "const bytes: [3]u8 = make(40);" ++ read, "start", 42);
    try tests.checkSource(&s, make ++ "const bytes: [3]u8 = make(51);" ++ read, "start", 53);
    try testing.expectError(error.TypeMismatch, s.begin(make ++ "const bytes: [4]u8 = make(40);" ++ read, "start"));
}

test "static array calls preserve holes and comptime record writes initialize only their field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn make() [3]u16 { var a: [3]u16 = undefined; a[2] = 513; return a; }
        \\const items = make();
        \\const Pair = struct { a: u16, b: u16 };
        \\fn set(p: *Pair) void { p.b = items[2]; }
        \\export fn main() u16 {
        \\    comptime {
        \\        var p: Pair = undefined;
        \\        set(&p);
        \\        if (p.b != 513) unreachable;
    ;
    const end = " } return items[2]; }";
    try tests.checkSource(&s, source ++ end, "main", 513);
    try testing.expectError(error.Uninitialized, s.begin(source ++ "if (items[1] == 0) unreachable;" ++ end, "main"));
    try testing.expectError(error.Uninitialized, s.begin(source ++ "if (p.a == 0) unreachable;" ++ end, "main"));
}

test "undefined integer returns get Debug poison only at runtime" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source = "fn unknown() u16 { return undefined; } export fn main() u16 { ";
    try tests.checkSource(&s, source ++ "return unknown(); }", "main", 0xaaaa);
    try testing.expectError(error.Uninitialized, s.begin(source ++ "comptime { if (unknown() == 0) unreachable; } return 0; }", "main"));
}

test "comptime byte concatenation copies a method's slice from a frozen receiver" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Label = struct {
        \\    len: usize,
        \\    buf: [4]u8,
        \\    fn slice(self: *const Label) []const u8 { return self.buf[1..self.len]; }
        \\};
        \\fn make() Label { return .{ .len = 3, .buf = .{ 99, 7, 10, 98 } }; }
    ;
    const body =
        \\suffix: []const u8) u8 {
        \\    const label = comptime make();
        \\    const result = comptime label.slice() ++ suffix;
        \\    return result[0] + 2 * result[1] + result[2] + result[3];
        \\}
        \\export fn start() u8 { return join(
    ;
    const prefix = source ++ "\nfn join(";
    try tests.checkSource(&s, prefix ++ "comptime " ++ body ++ "\"\\x00\\x0f\"); }", "start", 42);
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ body ++ "\"\\x00\\x0f\"); }", "start"));
    try tests.checkSource(&s, prefix ++ "comptime " ++ body ++ "\"\\x05\\x0f\"); }", "start", 47);
}

test "comptime byte concatenation checks every initializer and retains interior zeros" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn main() u8 {
        \\    const table = comptime t: {
        \\        const a: [3]u8 = @splat(7);
        \\        const b: [2]u8 = .{ 0,
    ;
    const suffix =
        \\        };
        \\        break :t a ++ b;
        \\    };
        \\    return table[2] + table[3] + table[4];
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "11" ++ suffix, "main", 18);
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "256" ++ suffix, "main"));
    try tests.checkSource(&s, prefix ++ "31" ++ suffix, "main", 38);
}

test "inline loops evaluate comptime calls only on reached iterations with the current index" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\fn scan(comptime text: []const u8) u8 {
        \\    comptime var i = 0;
        \\    inline while (true) {
        \\        if (i >= text.len) break;
        \\        comptime check(text[i] != '!');
        \\        i += 1;
        \\    }
        \\    return i;
        \\}
        \\export fn start() u8 { return scan(
    ;
    try tests.checkSource(&s, head ++ "\"ab\"); }", "start", 2);
    try testing.expectError(error.ReachedUnreachable, s.begin(head ++ "\"a!\"); }", "start"));
    try tests.checkSource(&s, head ++ "\"\"); }", "start", 0);
}

test "comptime slices snapshot concatenated bytes across resets and same-length edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn read(bytes: []const u8) u8 {
        \\    return bytes[0] * 2 + bytes[1] * 3 + bytes[2] * 5;
        \\}
        \\export fn main() u8 {
        \\    comptime var literal: []const u8 = "";
        \\    inline for (0..3) |i| {
        \\        const start = i + 1;
        \\        const end = start + 1;
        \\        literal = literal ++ fmt[start..end];
        \\    }
        \\    const saved = literal;
        \\    literal = "";
        \\    literal = literal ++ fmt[4..5];
        \\    if (saved.len != 3 or literal.len != 1) return 99;
        \\    return read(saved) + literal[0];
        \\}
    ;
    try tests.checkSource(&s, "const fmt: []const u8 = \"x\\x03\\x00\\x07\\x0b\";" ++ body, "main", 52);
    try tests.checkSource(&s, "const fmt: []const u8 = \"x\\x07\\x00\\x03\\x0b\";" ++ body, "main", 40);
}

test "a comptime string argument can refer to a helper's returned const array" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Text = struct { s: []const u8 };
        \\fn raw(comptime s: []const u8) Text { return .{ .s = s }; }
        \\fn fill(comptime n: usize) []const u8 {
        \\    const a: [n]u8 = @splat('a');
        \\    return &a;
        \\}
        \\fn pad(comptime n: usize) Text {
        \\    const v = if (n == 0) "" else fill(n);
        \\    return raw(v);
        \\}
        \\export fn start() u8 {
        \\    const t = comptime pad(4);
        \\    return if (t.s.len == 4 and t.s[3] == 'a') 42 else 0;
        \\}
    , "start", 42);
}

test "a comptime concatenation sizes a helper call from a captured string" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fill(comptime n: usize) []const u8 { const a: [n]u8 = @splat(' '); return &a; }
        \\fn check(comptime label: []const u8) u8 {
        \\    const text = comptime label ++ fill(6 - label.len);
        \\    return if (text.len == 6 and text[2] == 'c' and text[3] == ' ') 42 else 1;
        \\}
        \\export fn start() u8 { return check("abc"); }
    , "start", 42);
}

test "a comptime scalar argument observes stores from earlier iterations" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(comptime n: usize) usize { return n; }
        \\fn sum(comptime names: []const []const u8) usize {
        \\    var width: usize = 0;
        \\    inline for (names) |name| width = @max(width, name.len);
        \\    var n: usize = 0;
        \\    inline for (names) |name| n += pick(width - name.len + 2);
        \\    return n;
        \\}
        \\export fn start() u8 { return comptime sum(&.{ "abcd", "ab" }) + 36; }
    , "start", 42);
}

test "a comptime join selects a separator from the accumulated slice length" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn join(comptime a: []const []const u8) []const u8 {
        \\    var s: []const u8 = "";
        \\    for (a) |item| s = s ++ (if (s.len > 0) " " else "") ++ item;
        \\    return s;
        \\}
        \\export fn start() u8 {
        \\    const s = comptime join(&.{ "abc", "d" });
        \\    return if (s.len == 5 and s[3] == ' ' and s[4] == 'd') 42 else 1;
        \\}
    , "start", 42);
}

test "comptime block grows and trims byte slices without changing saved views" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn main() u8 {
        \\    const result = comptime out: {
        \\        var text: []const u8 = "A";
        \\        var tail: []const u8 = "bc";
        \\        for (0..2) |_| {
        \\            text = text ++ tail ++ "!";
        \\            tail = tail ++ "d";
        \\        }
        \\        const saved = tail;
        \\        for (0..2) |_| {
        \\            tail = tail[step..];
        \\            text = text ++ tail;
        \\        }
        \\        break :out text ++ saved ++ ".";
        \\    };
        \\    return result.len + result[8] - result[13];
        \\}
    ;
    try tests.checkSource(&s, "const step = 1;" ++ body, "main", 19);
    try tests.checkSource(&s, "const step = 2;" ++ body, "main", 15);
    try testing.expectError(error.IndexOutOfBounds, s.begin("const step = 3;" ++ body, "main"));
}

test "comptime slice stores require known bytes and control flow" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "fn collect(fmt: []const u8) u8 { comptime var literal: []const u8 = \"a\"; ";
    const tail = "return literal[0]; } export fn main() u8 { return collect(\"xy\"); }";
    try testing.expectError(error.RuntimeArgument, s.begin(head ++ "literal = literal ++ fmt[1..2];" ++ tail, "main"));
    try testing.expectError(error.ComptimeStore, s.begin(head ++ "if (fmt.len != 0) literal = \"b\";" ++ tail, "main"));
    try testing.expectEqualStrings("store to comptime variable depends on runtime condition", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("runtime condition here", s.diagnostic.?.notes[0].message);
}

test "scalar declaration saves a labeled break before cleanup and binds the switch operand" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const answer = switch (out: { var n = ";
    const suffix = "; defer n = 91; break :out n; }) { else => |v| v + 10 };" ++
        "export fn start() u8 { return answer; }";
    try tests.checkSource(&s, prefix ++ "0" ++ suffix, "start", 10);
    try tests.checkSource(&s, prefix ++ "-7" ++ suffix, "start", 3);
    try testing.expectError(error.ComptimeError, s.begin(prefix ++ "-7" ++ suffix ++
        "comptime { if (answer != 4) @compileError(\"wrong result\"); }", "start"));
    try tests.checkSource(&s, prefix ++ "23" ++ suffix, "start", 33);
    try tests.checkSource(&s, "const a: u8 = b: { var x: u8 = 6; defer x = 8; x += 3; break :b x; };" ++
        "export fn start() u8 { return a; }", "start", 9);
    try tests.checkSource(&s, "fn check(n: u8) void { if (n != 7) unreachable; }" ++
        "const a: u8 = switch (b: { var n = 4; defer check(n); defer n = 7; break :b n; }) { else => |v| v };" ++
        "comptime { if (a != 4) @compileError(\"wrong result\"); } export fn start() u8 { return a; }", "start", 4);
    try testing.expectError(error.ReachedUnreachable, s.begin("fn fail() void { unreachable; }" ++
        "const a = b: { defer fail(); break :b 5; }; export fn start() u8 { return a; }", "start"));
}

test "a scalar edit introducing deferred work cannot replay the old declaration reads" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\export fn start() u8 {
        \\    const n: u8 = 11;
        \\    if (lib.scale != 1.25) unreachable;
        \\    return lib.a + n;
        \\}
    };
    const block = "pub const scale: f32 = out: { break :out 1.25; };" ++
        "pub const a: u8 = out: { var n = seed; defer n = 92; break :out n; };";
    for ([_]struct { [:0]const u8, u8 }{
        .{ "pub const scale: f32 = 1.25; pub const a: u8 = 4;", 15 },
        .{ block ++ "const seed = 4;", 15 },
        .{ block ++ "const seed = 7;", 18 },
    }) |edit| {
        try tests.checkFiles(&s, &.{ root, .{ .path = "lib.zig", .bytes = edit[0] } }, "start", edit[1]);
        try testing.expectEqual(0, s.committed.?.reused);
    }
}

test "comptime slice assignment updates only the selected elements" {
    const source =
        \\fn check(ok: bool) void { @disableInstrumentation(); if (!ok) unreachable; }
        \\comptime {
        \\    var dst: [4]u16 = .{ 77, 88, 99, 111 };
        \\    var src = [2]u16{ 321, 456 };
        \\    _ = .{ &dst, &src };
        \\    dst[1..3].* = src;
        \\    check(dst[0] == 77);
        \\    check(dst[1] == 321);
        \\    check(dst[2] == 456);
        \\    check(dst[3] == 111);
        \\    dst[2..].* = dst[1..3].*;
        \\    check(dst[2] == 321);
        \\    check(dst[3] == 456);
        \\}
        \\export fn start() u8 { return 1; }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(source, "start");
    defer gpa.free(image);
}

test "comptime tuple discards preserve effects and slice assignment checks array length" {
    const prefix =
        \\fn fail() u8 { unreachable; }
        \\fn check(ok: bool) void { @disableInstrumentation(); if (!ok) unreachable; }
        \\export fn start() u8 { return 1; }
        \\comptime {
        \\    var dst = [3]u8{ 1, 2, 3 };
        \\    var src = [2]u8{ 4, 5 };
        \\
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.ReachedUnreachable, s.begin(prefix ++ "_ = .{ &dst, fail(), &src }; }", "start"));
    try testing.expectError(error.ReachedUnreachable, s.begin(prefix ++ "_ = .{ &dst, &src }; dst[0..2].* = src; check(dst[1] == 2); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "_ = .{ &dst, &src }; dst[0..1].* = src; }", "start"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "_ = .{ &dst, &src }; dst[2..4].* = src; }", "start"));
}

test "compileError in an imported guard depends on whether the argument is comptime" {
    const lib =
        \\pub fn pick(x: u8) u8 {
        \\    if (x == 1) @compileError("bad\x21");
        \\    return 7;
        \\}
    ;
    const skipped = "export fn start() u8 { return comptime @import(\"lib.zig\").pick(0); }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = skipped },
        .{ .path = "lib.zig", .bytes = lib },
    };
    var s = Session.init(gpa);
    defer s.deinit();
    gpa.free(try s.compileFiles(&files, "start"));
    for ([_][:0]const u8{
        "export fn start() u8 { return comptime @import(\"lib.zig\").pick(1); }",
        "export fn start() u8 { return @import(\"lib.zig\").pick(0); }",
    }) |source| {
        files[0].bytes = source;
        try testing.expectError(error.ComptimeError, s.beginFiles(&files, "start"));
        const d = s.diagnostic.?;
        var buf: [100]u8 = undefined;
        var w = Io.Writer.fixed(&buf);
        try d.write(&w);
        try testing.expectEqualStrings("lib.zig:2:17: error: bad!\n", w.buffered());
        try testing.expectEqualStrings("@compileError(\"bad\\x21\")", lib[d.span.start..d.span.end]);
    }
    files[0].bytes = skipped;
    gpa.free(try s.compileFiles(&files, "start"));
    try testing.expectEqual(null, s.diagnostic);
}

test "only the interpreter knows which compileError follows a nested call" {
    const source =
        \\fn flag() u8 { return 1; }
        \\fn pick() u8 {
        \\    if (flag() == 0) @compileError("first");
        \\    const n = if (flag() < 4) 7 else @compileError("local");
        \\    if (flag() == 2 and @compileError("rhs")) unreachable;
        \\    return if (flag() == 1) n else @compileError("second");
        \\}
        \\export fn start() u8 { return comptime pick(); }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    gpa.free(try s.compile(source, "start"));
    var edited = source.*;
    for ("0423", [_][]const u8{ "first", "local", "rhs", "second" }, 3..) |value, message, line| {
        edited[std.mem.findScalar(u8, source, '1').?] = value;
        try testing.expectError(error.ComptimeError, s.compile(&edited, "start"));
        try testing.expectEqualStrings(message, s.diagnostic.?.reason.lowering);
        try testing.expectEqual(line, s.diagnostic.?.location.line);
    }
}

test "compileError is demanded in function bodies and selected expression arms" {
    var s = Session.init(gpa);
    defer s.deinit();
    const cold = "fn cold() u8 { @compileError(\"unused\"); }\n";
    gpa.free(try s.compile(cold ++ "export fn start() u8 { return if (true) 7 else @compileError(\"dead\"); }", "start"));
    gpa.free(try s.compile("export fn start() u8 { return switch (@as(u8, 0)) { 1 => @compileError(\"dead\"), else => 7 }; }", "start"));
    inline for (.{
        "@compileError(\"stop\");",
        "comptime @compileError(\"stop\");",
        "return comptime @compileError(\"stop\");",
        "return switch (@as(u8, 1)) { 1 => @compileError(\"stop\"), else => 7 };",
        "return switch (@typeInfo(u8)) { .int => @compileError(\"stop\"), else => 7 };",
        "return if (false) 7 else @compileError(\"stop\");",
        "const x = if (true) @compileError(\"stop\") else 7; return x;",
        "if (true and @compileError(\"stop\")) return 1; return 2;",
    }) |body| {
        const source = cold ++ "export fn start() u8 { " ++ body ++ " }";
        try testing.expectError(error.ComptimeError, s.compile(source, "start"));
        try testing.expectEqualStrings("stop", s.diagnostic.?.reason.lowering);
    }
}

test "file comptime follows reached namespaces through cycles and failed edits" {
    const root =
        \\const unused = @import("bad.zig");
        \\comptime {}
        \\comptime {
        \\    if (@import("lib.zig").read() != 42) @compileError("wrong answer");
        \\}
        \\export fn main() u8 { return 17; }
        \\test "root" {}
    ;
    const lib = "pub fn read() u8 { return 42; } comptime { _ = @import(\"leaf.zig\"); } test \"library\" {}";
    const leaf = "comptime { _ = @import(\"lib.zig\"); } test \"leaf\" {}";
    var sources = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib },
        .{ .path = "leaf.zig", .bytes = leaf },
        .{ .path = "bad.zig", .bytes = "comptime { @compileError(\"unreached\"); }" },
    };
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compileFiles(&sources, "main");
    defer gpa.free(image);
    try testing.expectEqual(1, s.committed.?.units.count());
    sources[1].bytes = "pub fn read() u8 { return 41; }";
    try testing.expectError(error.ComptimeError, s.beginFiles(&sources, "main"));
    try testing.expectEqualStrings("wrong answer", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(4, s.diagnostic.?.location.line);
    sources[1].bytes = lib;
    sources[2].bytes = "comptime { @compileError(\"reached\"); }";
    try testing.expectError(error.ComptimeError, s.beginFiles(&sources, "main"));
    try testing.expectEqualStrings("leaf.zig", s.diagnostic.?.file);
    try testing.expectEqualStrings("reached", s.diagnostic.?.reason.lowering);
    sources[2].bytes = leaf ++ "\n";
    const recovered = try s.compileFiles(&sources, "main");
    defer gpa.free(recovered);
    try testing.expectEqual(null, s.diagnostic);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectEqualSlices(u8, image, recovered);

    const names = [_][]const u8{ "root.test.root", "lib.test.library", "leaf.test.leaf" };
    for ([_][]const []const u8{ &.{}, &.{"leaf"} }, 0..) |filters, i| {
        var next: ?[]const u8 = try s.requestTests("root.zig", filters);
        while (next) |path| {
            for (sources) |src| {
                if (std.mem.eql(u8, src.path, path)) {
                    next = try s.supply(src.bytes);
                    break;
                }
            } else return error.UnexpectedFile;
        }
        const expected = if (i == 0) &names else names[2..];
        const selected = s.state.building.tests.?;
        try testing.expectEqual(expected.len, selected.len);
        for (expected, selected) |name, t| try testing.expectEqualStrings(name, t.name);
        s.cancel();
    }
}

test "a file comptime block can suspend for a library without registering its tests" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqualStrings("std:std.zig", (try s.supply("comptime { _ = @import(\"std\").lib; } test {}")).?);
    try testing.expectEqualStrings("std:lib.zig", (try s.supply("pub const lib = @import(\"lib.zig\");")).?);
    try testing.expectEqualStrings("std:check.zig", (try s.supply("test {} comptime { _ = @import(\"check.zig\"); }")).?);
    try testing.expectEqual(null, try s.supply("test {}"));
    try testing.expectEqual(1, s.state.building.tests.?.len);
    try testing.expectEqual(1, s.state.building.units.count());
}

test "changing a comptime argument stops demanding a broken transitive body" {
    const taken = "export fn main() u8 { const n = comptime @import(\"helper.zig\").pick(1); return n; }";
    const skipped = "export fn main() u8 { const n = comptime @import(\"helper.zig\").pick(0); return n; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = taken },
        .{ .path = "helper.zig", .bytes = "pub fn pick(x: u8) u8 { return if (x == 0) 17 else @import(\"leaf.zig\").read(); }" },
        .{ .path = "leaf.zig", .bytes = "pub fn read() u8 { return 4; }" },
    };
    var s = Session.init(gpa);
    defer s.deinit();
    gpa.free(try s.compileFiles(&files, "main"));
    files[2].bytes = "pub fn read() u8 { return @import(\"root\").missing(); }";
    try testing.expectError(error.UnknownFunction, s.beginFiles(&files, "main"));
    files[0].bytes = skipped;
    try s.beginFiles(&files, "main");
    try testing.expectEqual(null, s.diagnostic);
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    var slots: [8]u64 = undefined;
    try testing.expectEqual(17, try job.input.execute(&.{}, &.{}, &slots, 1));
    try testing.expectEqual(null, try s.next(worker.allocator()));
}

test "an extern call diagnoses the executed call and the enclosing comptime requirement" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "extern fn count() usize;\n";
    const tail = "\nexport fn start() usize { return result; }";
    try testing.expectError(error.ComptimeExtern, s.begin(head ++ "const result = count();" ++ tail, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqual(2, d.location.line);
    try testing.expectEqual(21, d.location.column);
    try testing.expect(d.reason == .lowering);
    try testing.expectEqualStrings("comptime call of extern function", d.reason.lowering);
    try testing.expectEqual(1, d.notes.len);
    try testing.expectEqual(21, d.notes[0].location.column);
    try testing.expectEqualStrings("initializer of container-level variable must be comptime-known", d.notes[0].message);
    try s.begin(head ++ "export fn start() usize { return count(); }", "start");
    try testing.expectEqual(1, s.state.building.units.get("start").?.relocations.len);
}

test "a known extern address has no body to inline or evaluate" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const outside = @extern(*const fn () callconv(.c) u8, .{ .name = "external" });
        \\export fn start() u8 { return @call(.
    ;
    const tail = ", outside, .{}); }";
    try testing.expectError(error.UnsupportedExpression, s.begin(head ++ "always_inline" ++ tail, "start"));
    try testing.expectEqualStrings("inline call of extern function", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.ComptimeExtern, s.begin(head ++ "compile_time" ++ tail, "start"));
    try testing.expectEqualStrings("comptime call of extern function", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(1, s.diagnostic.?.notes.len);
    try testing.expectEqualStrings("'.compile_time' call modifier forces comptime evaluation", s.diagnostic.?.notes[0].message);
    try s.begin(head ++ "auto" ++ tail, "start");
    try testing.expectEqual(1, s.state.building.units.get("start").?.relocations.len);
}

test "a nested extern failure keeps only the innermost comptime reason across files" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.ComptimeExtern, s.beginFiles(&.{
        .{ .path = "root.zig", .bytes = "export fn start() usize { return comptime @import(\"lib.zig\").run(); }" },
        .{ .path = "lib.zig", .bytes = "extern fn count() usize;\npub fn run() usize { return comptime count(); }" },
    }, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("lib.zig", d.file);
    try testing.expectEqual(2, d.notes.len);
    try testing.expectEqual(null, d.notes[0].file);
    try testing.expectEqual(2, d.notes[0].location.line);
    try testing.expectEqualStrings("'comptime' keyword forces comptime evaluation", d.notes[0].message);
    try testing.expectEqualStrings("root.zig", d.notes[1].file.?);
    try testing.expectEqualStrings("called at comptime here", d.notes[1].message);
}

test "an extern reached through a computed branch fails only when executed" {
    const source =
        \\extern fn outside() u8;
        \\fn calculate(x: u8) u8 { return x + 1; }
        \\fn choose(x: u8) u8 { return if (calculate(x) == 42) 17 else outside(); }
        \\
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.ComptimeExtern, s.begin(source ++ "export fn main() u8 { return comptime choose(7); }", "main"));
    const d = s.diagnostic.?;
    try testing.expectEqual(3, d.location.line);
    try testing.expectEqual(69, d.location.column);
    try testing.expectEqual(2, d.notes.len);
    try testing.expectEqual(45, d.notes[0].location.column);
    try testing.expectEqualStrings("called at comptime from here", d.notes[0].message);
    try testing.expectEqual(30, d.notes[1].location.column);
    try testing.expectEqualStrings("'comptime' keyword forces comptime evaluation", d.notes[1].message);
    try s.begin(source ++ "export fn main() u8 { return comptime choose(41); }", "main");
    try testing.expectEqual(0, s.state.building.units.get("main").?.relocations.len);
}

test "indirect comptime calls diagnose only the executed target across edits" {
    const prefix =
        \\const outside = @extern(*const fn () callconv(.c) u8, .{ .name = "external" });
        \\fn calc(x: u8) u8 { return x + 1; }
        \\fn choose(x: u8) u8 {
        \\    const fp: *align(1) fn () u8 = @ptrFromInt(17);
        \\    return if (calc(x) == 42) 19 else if (calc(x) == 7) outside() else fp();
        \\}
        \\
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    const good = prefix ++ "export fn main() u8 { return comptime choose(41); }";
    try tests.checkSource(&s, good, "main", 19);
    try testing.expectError(error.ComptimeExtern, s.begin(prefix ++ "export fn main() u8 { return comptime choose(6); }", "main"));
    const external = s.diagnostic.?;
    try testing.expectEqualStrings("comptime call of extern function", external.reason.lowering);
    try testing.expectEqual(5, external.location.line);
    try testing.expectEqual(64, external.location.column);
    try testing.expectEqual(2, external.notes.len);
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "export fn main() u8 { return comptime choose(3); }", "main"));
    const pointer = s.diagnostic.?;
    try testing.expectEqualStrings("unable to resolve comptime value", pointer.reason.lowering);
    try testing.expectEqual(5, pointer.location.line);
    try testing.expectEqual(72, pointer.location.column);
    try testing.expectEqual(2, pointer.notes.len);
    try testing.expectEqualStrings("called at comptime from here", pointer.notes[0].message);
    try testing.expectEqualStrings("'comptime' keyword forces comptime evaluation", pointer.notes[1].message);
    try tests.checkSource(&s, good, "main", 19);
}

test "file extern options and element types are checked on demand" {
    var s = Session.init(gpa);
    defer s.deinit();
    const use = "\nexport fn main() u8 { _ = p; return 0; }";
    const invalid = "const p = @extern(*fn (u8) u8, .{ .name = \"bad\" });";
    try tests.checkSource(&s, invalid ++ "\nexport fn main() u8 { if (false) _ = p; return 0; }", "main", 0);
    try testing.expectError(error.UnsupportedSignature, s.begin(invalid ++ use, "main"));
    try testing.expectEqual(19, s.diagnostic.?.location.column);
    try testing.expectEqualStrings("extern function must specify calling convention", s.diagnostic.?.notes[1].message);
    const head = "const p = @extern(*i32, .{ .name = \"data\", .is_thread_local = ";
    try testing.expectError(error.ComptimeExtern, s.begin(head ++ "true });" ++ use, "main"));
    try testing.expectEqualStrings("initializer of container-level variable must be comptime-known", s.diagnostic.?.notes[0].message);
    try s.begin(head ++ "false });" ++ use, "main");
    try testing.expectEqual(null, s.diagnostic);
}

test "comptime scalar operands prune an invalid expression without sharing the first call's values" {
    const prefix =
        \\fn guarded(x: u8, valid: bool) u8 {
        \\    return if (valid) x + 1 else @import("root").missing();
        \\}
        \\fn twice() u8 { return guarded(17, true) + guarded(23, true); }
        \\
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.UnknownFunction, s.begin(prefix ++ "export fn main() u8 { return comptime guarded(6, false); }", "main"));
    try testing.expectError(error.UnknownFunction, s.begin(prefix ++ "export fn main() u8 { return twice(); }", "main"));
    try s.begin(prefix ++ "export fn main() u8 { return comptime twice(); }", "main");
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    var slots: [8]u64 = undefined;
    try testing.expectEqual(42, try job.input.execute(&.{}, &.{}, &slots, 1));
}

test "comptime calls fold the transitive body without emitting its code" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const math = @import("math.zig");
        \\export fn start() u8 {
        \\    const n: u8 = 6;
        \\    const sum = comptime math.sum(n);
        \\    return sum + offset();
        \\}
        \\fn offset() u8 { return 20; }
    };
    const lib: Session.Source = .{ .path = "math.zig", .bytes =
        \\pub fn sum(n: u8) u8 {
        \\    return if (n == 0) @import("base.zig").first() else n + sum(n - 1);
        \\}
    };
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, u8 }{
        .{ "pub fn first() u8 { return 1; }", 42 },
        .{ "pub fn first() u8 { return 19; }", 60 },
        .{ "pub fn first() u8 { return 0; }", 41 },
    }, 0..) |case, i| {
        const sources = [_]Session.Source{ root, lib, .{ .path = "base.zig", .bytes = case[0] } };
        const image = try s.compileFiles(&sources, "start");
        defer gpa.free(image);
        try testing.expectEqual(2, s.committed.?.units.count());
        try testing.expectEqual(@as(usize, @intFromBool(i != 0)), s.committed.?.reused);
        const calls = s.committed.?.units.get("start").?.relocations;
        try testing.expectEqual(1, calls.len);
        try testing.expectEqualStrings("root.zig:offset", calls[0].target);
        var clean = Session.init(gpa);
        defer clean.deinit();
        try clean.beginFiles(&sources, "start");
        var worker = std.heap.ArenaAllocator.init(gpa);
        defer worker.deinit();
        while (try clean.next(worker.allocator())) |job| {
            if (std.mem.eql(u8, clean.state.building.units.keys()[job.ticket.index], "start")) {
                var scratch: [16]u64 = undefined;
                try testing.expectEqual(case[1], try job.input.execute(&.{}, &.{.{ .arguments = &.{}, .result = 20 }}, &scratch, 2));
            }
            try testing.expect(try clean.accept(try job.run()));
        }
        const fresh = try clean.finish();
        defer gpa.free(fresh);
        try testing.expectEqualSlices(u8, fresh, image);
        if (i == 0 and tests.native) try tests.execute(image, .{ .exited = case[1] });
    }
}

test "comptime try unwraps now and try comptime propagates from the test" {
    const helpers =
        \\fn good() !void {}
        \\fn fail() !void { return error.Failure; }
        \\fn skip() !void { return error.SkipZigTest; }
        \\fn nothing() void {}
        \\
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectError(error.ComptimeError, s.supply(helpers ++ "test { comptime try fail(); }"));
    var text: Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    try s.diagnostic.?.write(&text.writer);
    try testing.expectEqualStrings("root.zig:5:17: error: function called at runtime cannot return value at comptime\n", text.written());
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(helpers ++
        \\test "pass" {
        \\    const S = struct { fn run() !void { try good(); } };
        \\    try comptime S.run();
        \\    comptime try good();
        \\    comptime nothing();
        \\}
        \\test "fail" { try comptime fail(); }
        \\test "skip" { try comptime skip(); }
    ));
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    try testing.expectEqual(3, s.committed.?.units.count());
    if (tests.native) try tests.executeOutput(image, .{ .exited = 1 }, "\x00\x01\x02");
}

test "statement blocks run on the temporary graph in functions and tests" {
    const helpers =
        \\fn twice(x: u8) u8 { return x * 2; }
        \\fn check(x: u8) !void { if (x != 42) return error.Bad; }
        \\fn touch(x: u8) void { if (x != 40) unreachable; }
        \\
    ;
    const block =
        \\    const seed: u8 = 20;
        \\    comptime {
        \\        const x = twice(seed);
        \\        touch(x);
        \\        var y: u8 = x;
        \\        y += 2;
        \\        var z = twice(seed);
        \\        z += 2;
        \\        const ok = y == z;
        \\        if (!ok) @compileError("wrong sum");
        \\        if (x == y) unreachable;
        \\        try check(y);
        \\    }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(helpers ++ "export fn start() u8 {" ++ block ++ " return 17; }", "start");
    defer gpa.free(image);
    try testing.expectEqual(1, s.committed.?.units.count());
    try testing.expectEqual(0, s.committed.?.units.get("start").?.relocations.len);
    if (tests.native) try tests.execute(image, .{ .exited = 17 });
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(helpers ++ "test {" ++ block ++ "}"));
    try s.generate();
    const suite = try s.finish();
    defer gpa.free(suite);
    try testing.expectEqual(1, s.committed.?.units.count());
    if (tests.native) try tests.executeOutput(suite, .{ .exited = 0 }, "\x00");
}

test "nested comptime loops push independent ranges and charge both back edges" {
    const source =
        \\const Range = struct { a: usize, b: usize, leftmost: bool };
        \\fn reduce(a: usize, b: usize) usize {
        \\    var stack: [@bitSizeOf(usize)]Range = undefined;
        \\    var range = Range{ .a = a, .b = b, .leftmost = true };
        \\    var top: usize = 0;
        \\    var total: usize = 0;
        \\    while (true) {
        \\        while (true) {
        \\            const len = range.b - range.a;
        \\            if (len <= 1) {
        \\                if (range.leftmost) total += 1;
        \\                total = total *% 10 +% range.a;
        \\                break;
        \\            }
        \\            const mid = range.a + len / 2;
        \\            stack[top] = .{ .a = mid, .b = range.b, .leftmost = false };
        \\            top += 1;
        \\            range.b = mid;
        \\        }
        \\        if (top == 0) break;
        \\        top -= 1;
        \\        range = stack[top];
        \\    }
        \\    return total;
        \\}
        \\export fn start() usize {
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    // A single leading 1 followed by each leaf of [2, 7) in order.
    const check = "comptime { if (reduce(2, ";
    const end = ") != 123456) unreachable; } return 0; }";
    try s.begin(source ++ check ++ "7" ++ end, "start");
    s.cancel();
    try testing.expectError(error.ReachedUnreachable, s.begin(source ++ check ++ "6" ++ end, "start"));
    // One call, 500 pushes and 500 pops. Neither break repeats a loop.
    const large = "return comptime reduce(2, 503); }";
    try testing.expectError(error.BranchQuotaExceeded, s.begin(source ++ large, "start"));
    try testing.expectEqual(1000, s.diagnostic.?.reason.branch_quota);
    try s.begin(source ++ "@setEvalBranchQuota(1001);" ++ large, "start");
    s.cancel();
}

test "comptime record assignment reads the old fields before replacing the value" {
    const prefix =
        \\fn check(ok: bool) void {
        \\    @disableInstrumentation();
        \\    if (!ok) unreachable;
        \\}
        \\comptime {
        \\    const Pair = struct { x: comptime_int, y: comptime_int };
        \\    var pair: Pair = undefined;
        \\    pair = Pair{ .y = 17, .x = 3 };
        \\    check(pair.x == 3);
        \\    pair = Pair{ .x = pair.y, .y = pair.x };
        \\    check(pair.y == 3);
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectError(error.ReachedUnreachable, s.supply(prefix ++ "check(pair.x == 3); } test {}"));
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(prefix ++ "check(pair.x == 17); } test {}"));
    s.cancel();
}

test "only the executed failure escapes a comptime block" {
    const prefix =
        \\fn n() u8 { return 7; }
        \\fn fail() !void { return error.Bad; }
        \\test { comptime {
        \\
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectError(error.ComptimeError, s.supply(prefix ++
        \\    if (n() != 7) @compileError("first");
        \\    if (n() == 7) { @compileError("second"); }
        \\    unreachable;
        \\} }
    ));
    try testing.expectEqualStrings("second", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(5, s.diagnostic.?.location.line);
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectError(error.ComptimeError, s.supply(prefix ++ "try fail(); unreachable; } }"));
    try testing.expect(s.diagnostic.?.reason == .comptime_error);
    try testing.expectEqual(4, s.diagnostic.?.location.line);
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectError(error.ReachedUnreachable, s.supply(prefix ++ "if (n() > 6) unreachable; } }"));
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectError(error.ReachedUnreachable, s.supply("test { comptime { unreachable; } }"));
}

test "a comptime block exits its function at the first selected return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get() u8 { comptime { return 42; } }
        \\export fn start() u8 { return comptime get(); }
    , "start", 42);
    try tests.checkSource(&s,
        \\inline fn get(comptime flag: bool) u8 {
        \\    comptime {
        \\        if (flag) return 0;
        \\        if (flag) @compileError("dead");
        \\        return 7;
        \\    }
        \\}
        \\export fn start() u8 { return get(true) + get(false); }
    , "start", 7);
    try tests.checkSource(&s,
        \\fn T(comptime flag: bool) type { comptime { if (flag) return u8; return u16; } }
        \\export fn start() u8 { return @sizeOf(T(true)) + @sizeOf(T(false)); }
    , "start", 3);
    try testing.expectError(error.ComptimeError, s.begin(
        \\inline fn get() u8 { comptime { if (false) return 0; @compileError("active"); } }
        \\export fn start() u8 { return get(); }
    , "start"));
    try testing.expectEqualStrings("active", s.diagnostic.?.reason.lowering);
}

test "comptime blocks cannot replay runtime values or exit runtime functions" {
    const prefix = "fn n() u8 { return 7; } export fn start() u8 { ";
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "const x = n(); comptime { if (x != 7) unreachable; } return 1; }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "var x: u8 = 6; x += 1; comptime { if (x != 7) unreachable; } return 1; }", "start"));
    try tests.checkSource(&s, prefix ++ "comptime { if (false) return 9; } return 1; }", "start", 1);
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "comptime { if (true) return 9; } return 1; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "var x: u8 = 6; comptime { x = 1; } return x; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "comptime { if (n() == 7) { _ = n(); unreachable; } } return 1; }", "start"));
}

test "comptime refuses runtime captures and bounds recursive work" {
    const id = "fn id(n: u8) u8 { return n; }\n";
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.RuntimeArgument, s.begin(id ++
        "export fn start() u8 { const x = id(42); const y = comptime id(x); return y; }", "start"));
    try testing.expectError(error.BranchQuotaExceeded, s.begin(
        \\fn spin() u8 { return spin(); }
        \\export fn start() u8 { const n = comptime spin(); return n; }
    , "start"));
    try testing.expectError(error.BranchQuotaExceeded, s.begin(
        \\fn spin(n: u8) u8 { var i: u8 = 0; while (i < n) { i +%= 2; } return i; }
        \\export fn start() u8 { const n = comptime spin(255); return n; }
    , "start"));
    try s.begin(id ++ "export fn start() u8 { const x = comptime id(42); return x; }", "start");
    s.cancel();
    try testing.expectEqual(null, s.committed);
}

test "expanded calls charge only when reached, including repeated evaluations" {
    const prefix =
        \\fn one(x: u8) !u8 { if (x == 0) return error.Zero; return x; }
        \\fn check(n: u8) u8 {
        \\    if (n == 0) return 0;
        \\    const v = one(n) catch |err| @compileError(@errorName(err));
        \\    return v;
        \\}
        \\export fn start() u8 {
        \\    const a = comptime check(0);
        \\    const b = comptime check(2);
        \\    const c = comptime check(2);
        \\    inline for (0..
    ;
    const suffix = ") |_| {} return a + b + c; }";
    var s = Session.init(gpa);
    defer s.deinit();
    // Three calls to check, but only two to one.
    try s.begin(prefix ++ "995" ++ suffix, "start");
    s.cancel();
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ "996" ++ suffix, "start"));
}

test "comptime ranges check discarded prototypes and charge each repeat" {
    var s = Session.init(gpa);
    defer s.deinit();
    const entry = "export fn start() u8 { return 1; }";
    try s.begin(entry ++
        \\comptime {
        \\    for (0..2) |_| _ = fn (void) void;
        \\    for (2..2) |_| _ = fn (123) void;
        \\    var n: usize = 0;
        \\    for (3..8) |_| n += 1;
        \\    if (n != 5) @compileError("wrong count");
        \\    for (0..993) |_| _ = fn (u8, bool) usize;
        \\}
    , "start");
    s.cancel();
    const loop = "for (0..1001) |_| _ = fn (void) void; }";
    try testing.expectError(error.BranchQuotaExceeded, s.begin(entry ++ "comptime { " ++ loop, "start"));
    try testing.expectEqual(1000, s.diagnostic.?.reason.branch_quota);
    try s.begin(entry ++ "comptime { @setEvalBranchQuota(1001); " ++ loop, "start");
    s.cancel();
    const prefix = entry ++ "comptime { for (0..2) |_| _ = fn (void, ";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "123) void; }", "start"));
    try testing.expectEqual(prefix.len, s.diagnostic.?.span.start);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "u8) false; }", "start"));
    try testing.expectEqual(prefix.len + 4, s.diagnostic.?.span.start);
}

test "a folded return iterates reflected names in declaration order" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Box(comptime V: type) type {
        \\    return struct {
        \\        inline fn read() usize {
        \\            comptime {
        \\                const names = @typeInfo(V).@"enum".field_names;
        \\                var n: usize = 0;
        \\                for (names) |name| n = n * 10 + name.len;
        \\                return n;
        \\            }
        \\        }
        \\    };
        \\}
        \\export fn start() usize {
        \\    const E = @Enum(u8, .exhaustive, &.{"red", "green", "blue"}, &.{3, 7, 12});
        \\    return Box(E).read();
        \\}
    ;
    try tests.checkSource(&s, source, "start", 354);
}

test "quota operands fold calls inside comptime blocks but not runtime functions" {
    var s = Session.init(gpa);
    defer s.deinit();
    const entry = "fn budget(n: u32) u32 { return n + 10; } export fn start() u8 { ";
    const prefix = entry ++ "comptime { @setEvalBranchQuota(2 * budget(";
    const suffix = ")); var n: u32 = 0; while (n < 1001) : (n += 1) {} } return 17; }";
    try tests.checkSource(&s, prefix ++ "500" ++ suffix, "start", 17);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ "400" ++ suffix, "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(entry ++ "@setEvalBranchQuota(2 * budget(500)); return 17; }", "start"));
}

test "type factories evaluate quota calls before spending the budget on inline loops" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\var runtime: usize = 2;
        \\fn budget(n: usize) usize { return n * 600; }
        \\fn Factory(comptime T: type) type {
        \\    const len = @sizeOf(T);
        \\    @setEvalBranchQuota(budget(
    ;
    const tail =
        \\) + 1);
        \\    inline for (0..1001) |_| {}
        \\    return struct { pub const count = 2; };
        \\}
        \\export fn start() usize { return Factory(u16).count; }
    ;
    try tests.checkSource(&s, head ++ "len" ++ tail, "start", 2);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(head ++ "len - 1" ++ tail, "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(head ++ "len + runtime" ++ tail, "start"));
}

test "an unrolled field name loop checks its branch quota statement" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Item = struct { first: u8, second: u8 };
        \\comptime {
        \\    for (@typeInfo(Item).@"struct".field_names) |_| {
        \\        @setEvalBranchQuota(
    ;
    const suffix = "); } } export fn start() u8 { return 42; }";
    try tests.checkSource(&s, prefix ++ "2000" ++ suffix, "start", 42);
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "1 << 32" ++ suffix, "start"));
}

test "generic format calls compute the branch quota from the specialized slice" {
    const prefix =
        \\fn render(comptime fmt: []const u8, args: anytype) u8 {
        \\    const names = @typeInfo(@TypeOf(args)).@"struct".field_names;
        \\    @setEvalBranchQuota(@as(comptime_int, fmt.len) * 1000);
        \\    inline for (0..1001) |_| {}
        \\    return @field(args, names[0])[1];
        \\}
        \\export fn start() u8 { return render(
    ;
    const suffix = ", .{\"az\"}); }";
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, prefix ++ "\"{}\"" ++ suffix, "start", 'z');
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ "\"x\"" ++ suffix, "start"));
    const call = "export fn start() u8 { return run(5); }";
    try testing.expectError(error.RuntimeArgument, s.begin(call ++ "fn run(n: u32) u8 { @setEvalBranchQuota(n); return 0; }", "start"));
    try testing.expectError(error.OutOfRange, s.begin("export fn start() u8 { @setEvalBranchQuota(1 << 32); return 0; }", "start"));
}

test "namespace checks neither spend nor raise a sibling's branch quota" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn work(comptime n: usize) void {
        \\    var i: usize = 0;
        \\    while (i < n) : (i += 1) {}
        \\}
        \\comptime {
        \\    _ = struct {
        \\        comptime { work(600); }
        \\        comptime { work(600); }
        \\        comptime { @setEvalBranchQuota(4096); work(1350); }
        \\        comptime { work(
    ;
    const suffix = "); } }; } export fn start() u8 { return 7; }";
    try tests.checkSource(&s, prefix ++ "600" ++ suffix, "start", 7);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ "1350" ++ suffix, "start"));
    try testing.expectEqual(1000, s.diagnostic.?.reason.branch_quota);
}

test "expanded comptime blocks release named row constructor graphs" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { T: type, n: u8 };
        \\const Config = struct { name: @EnumLiteral(), rows: []const Row };
        \\fn make(comptime T: type) Row { return .{ .T = T, .n = 42 }; }
        \\const cfg: Config = .{ .name = .bar, .rows = &.{
        \\    make(u8), make(u8), make(u8), make(u8),
        \\    make(u8), make(u8), make(u8), make(u8),
        \\} };
        \\fn matches(comptime v: Config) bool { return v.name == .bar; }
        \\fn run(comptime arg: Row, x: u8) u8 {
        \\    inline for (0..160) |_| {
        \\        if (comptime !matches(cfg)) return 1;
        \\    }
        \\    return x + arg.n;
        \\}
        \\export fn start() u8 { return run(.{ .T = u8, .n = 2 }, 40); }
    , "start", 42);
}

test "a comptime record constant spends its own quota constructing rows" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { T: type, n: u8 };
        \\const Config = struct { name: @EnumLiteral(), rows: []const Row };
        \\fn make(comptime T: type) Row {
        \\    var i: u32 = 0;
        \\    while (i < 520) : (i += 1) {}
        \\    return .{ .T = T, .n = 42 };
        \\}
        \\const cfg: Config = .{ .name = .bar, .rows = &.{make(u8)} };
        \\export fn start() u8 {
        \\    inline for (0..520) |_| {}
        \\    const v = cfg;
        \\    if (comptime v.name == .bar) return 42;
        \\    return 1;
        \\}
    , "start", 42);
}

test "a constant receiver spends its own branches but its method charges the caller" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Table = struct {
        \\    n: usize,
        \\    fn len(self: Table) usize { return self.n; }
        \\};
        \\fn make() Table {
        \\    var n: usize = 0;
        \\    while (n < 3) n += 1;
        \\    return .{ .n = n };
        \\}
        \\const table = make();
        \\comptime {
    ;
    const tail =
        \\    if (table.len() != 3) @compileError("bad");
        \\}
        \\export fn start() u8 { return 42; }
    ;
    try tests.checkSource(&s, head ++ "for (0..999) |_| {}" ++ tail, "start", 42);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(head ++ "for (0..1000) |_| {}" ++ tail, "start"));
}

test "runtime inline bodies release explicit comptime graphs without refunding branches" {
    const source =
        \\fn leaf() u8 { return 4; }
        \\fn mid() u8 { return leaf(); }
        \\inline fn add(n: u8) u8 { const a = comptime mid(); return n + a; }
        \\export fn start() u8 { return add(38); }
    ;
    try checkLowerings(source, 1, 3);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "unrolled calls retain computed widths without retaining their signature graphs" {
    const source =
        \\const A = struct { n: u8 };
        \\fn width(n: u8) u8 { return n + 1; }
        \\fn Make(comptime n: u8) type {
        \\    const bits = width(n);
        \\    const T = @Int(.unsigned, bits);
        \\    return T;
        \\}
        \\fn read(a: anytype) Make(7) { return a.n; }
        \\export fn start() u8 {
        \\    const x: u8 = 14;
        \\    var out: u8 = 0;
        \\    inline for (0..3) |_| out +%= read(A{ .n = x });
        \\    return out;
        \\}
    ;
    try checkLowerings(source, 3, 9);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "expanded runtime specializations own their temporary expressions" {
    const source =
        \\const A = struct { T: type, n: u8 };
        \\fn bump(n: u8) u8 { return n + 1; }
        \\fn run(comptime a: A, x: u8) u8 {
        \\    var y = x;
        \\    inline for (0..3) |_| y += comptime bump(a.n);
        \\    return y;
        \\}
        \\export fn start() u8 {
        \\    var y: u8 = 33;
        \\    inline for (0..2) |i| y = run(.{ .n = i, .T = u8 }, y);
        \\    return y;
        \\}
    ;
    try checkLowerings(source, 2, 2);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "unrolled runtime calls keep each folded result and release its graph" {
    const source =
        \\fn leaf() u8 { return 7; }
        \\fn mid() u8 { return leaf(); }
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    inline for (0..6) |_| n += comptime mid();
        \\    return n;
        \\}
    ;
    try checkLowerings(source, 6, 18);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "generic result alignments reuse only matching specializations" {
    const caller =
        \\fn view(comptime T: type, items: []align(8) T, comptime a: usize) error{Empty}![]align(if (a == 0) @alignOf(T) else a) T {
        \\    return items;
        \\}
        \\export fn start() usize {
        \\    var x: [2]u32 align(8) = .{ 3, 5 };
        \\    const a = view(u32, &x, 0) catch unreachable;
        \\    const b = view(u32, &x, 0) catch unreachable;
        \\    const c = view(u32, &x, alignment) catch unreachable;
        \\    return a[0] + b[1] + @typeInfo(@TypeOf(c)).pointer.attrs.@"align".?;
        \\}
    ;
    const source = "const alignment: usize = 8;\n" ++ caller;
    try checkLowerings(source, 2, 0);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 16);
    try tests.checkSource(&s, "const alignment: usize = 2;\n" ++ caller, "start", 10);
}

test "a repeated computed result alignment reuses its graph but pays both branch charges" {
    const source =
        \\const A = enum(u6) {
        \\    word = 2, pair = 3, _,
        \\    fn bytes(a: A) usize { return @as(usize, 1) << @backingInt(a); }
        \\};
        \\fn View(comptime T: type) type {
        \\    return struct {
        \\        const layout = blk: { break :blk .{ .unit = A.word, .width = @sizeOf(T) }; };
        \\        fn get(buf: []align(4) u8) []align(layout.unit.bytes()) u8 { return buf; }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var a: [3]u8 align(4) = @splat(42);
        \\    const V = View(u32);
        \\    return V.get(&a)[0] - V.get(&a)[1] + 42;
        \\}
    ;
    try checkLowerings(source, 1, 3);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "a frozen namespace aggregate charges the caller once for its graph" {
    const source =
        \\fn add(x: u8) u8 { return x + 1; }
        \\const data = blk: {
        \\    const x = add(19);
        \\    break :blk .{ .x = x, .y = add(add(x)) };
        \\};
        \\inline fn second() u8 { return data.y; }
        \\export fn start() u8 { return data.x + second(); }
    ;
    // The inline call spends one branch, but reuses the frozen initializer.
    try checkLowerings(source, 1, 1);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "namespace aggregate initializers have their own branch quota" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const data = blk: {
        \\    var n: usize = 0;
        \\    while (n < 600) n += 1;
        \\    break :blk .{ .x = n, .y = n + 1 };
        \\};
        \\export fn start() usize {
        \\    inline for (0..600) |_| {}
        \\    return data.x + data.y;
        \\}
    , "start", 1201);
}

test "prefix literal inputs survive growth but reject in-place changes and shortened runs" {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = Files.empty;
    defer files.releaseExcept(gpa, &.empty);
    const file = try analysisRoot(&files, a, "export fn start() u8 { return 42; }");
    var evaluation = Comptime.init(gpa, a, a);
    var s = Sema.init(a, a, &files, file.declaration(file.program.decls.getIndex("start").?), &evaluation);
    var last = "old".*;
    for (0..64) |i| {
        try s.bindings.append(a, s.inlineData(.{ .string = .{ .literal = if (i == 63) &last else "a" } }));
        try s.values.append(a, .{ .width = .qword, .kind = .{ .data = @intCast(i) } });
    }
    try testing.expectEqualStrings("old\x00", try evaluation.prefixBytes(&s, 63, 4));
    const image = s.prefix_strings.?;
    try s.bindings.append(a, s.inlineData(.{ .string = .{ .literal = "extra" } }));
    try s.values.append(a, .{ .width = .qword, .kind = .{ .data = 64 } });
    try testing.expectEqualStrings("extra", try evaluation.prefixBytes(&s, 64, 5));
    try testing.expectEqual(64, image.index.count());
    last = "new".*;
    try testing.expectEqualStrings("new", try evaluation.prefixBytes(&s, 63, 3));
    s.bindings.shrinkRetainingCapacity(63);
    s.values.shrinkRetainingCapacity(63);
    try testing.expectEqualStrings("a\x00", try evaluation.prefixBytes(&s, 62, 2));
    try testing.expectError(error.OutOfBounds, evaluation.prefixBytes(&s, 62, 3));
}

fn analysisRoot(files: *Files, a: std.mem.Allocator, source: [:0]const u8) !*const Files.File {
    try files.enqueue(a, Files.root);
    var diagnostic: ?Diagnostic = null;
    try files.observe(gpa, a, .{ .bytes = source }, &.empty, .{ .first = &diagnostic });
    return files.by_path.get(Files.root).?;
}

fn expectVisits(expected_visits: []const Sema.Target, targets: []const Sema.Target) !void {
    try testing.expectEqual(expected_visits.len, targets.len);
    for (expected_visits, targets) |expected, actual| {
        try testing.expectEqual(expected.len, actual.len);
        for (expected, actual) |x, y| {
            try testing.expectEqual(x.file, y.file);
            try testing.expectEqual(x.container, y.container);
            try testing.expectEqual(x.parent, y.parent);
            try testing.expectEqualDeep(x.name, y.name);
        }
    }
}

fn observeFunction(files: *Files, a: std.mem.Allocator, file: *const Files.File, name: []const u8) !Files.Observations {
    files.observations = .{};
    const decl = file.declaration(file.program.decls.getIndex(name).?);
    var evaluation = Comptime.init(gpa, a, a);
    var sema = Sema.init(a, a, files, decl, &evaluation);
    _ = try sema.analyze(null);
    return files.observations.take();
}

test "discovery observations follow nested reads and memo hits across callers" {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = Files.empty;
    defer files.releaseExcept(gpa, &.empty);
    _ = try analysisRoot(&files, a, "pub const enabled = true; pub const width = u8;");
    try files.enqueue(a, "std:reader.zig");
    var diagnostic: ?Diagnostic = null;
    try files.observe(gpa, a, .{ .bytes =
        \\const root = @import("root");
        \\fn probe() bool { return @hasDecl(root, "missing"); }
        \\fn absent() bool { return comptime probe(); }
        \\fn clean() u8 { return 42; }
        \\fn match(x: anyerror) bool { return x == error.Sample; }
        \\fn identity() bool { return comptime match(error.Sample); }
        \\fn encode() u16 { return @intFromError(error.Sample); }
        \\fn code() u16 { return comptime encode(); }
        \\const E = enum(root.width) { a, b };
        \\fn size() usize { return @sizeOf(E); }
        \\fn leaf(n: u8) !?u8 { if (n == 0 and root.enabled) return error.Z; return n; }
        \\fn frame(n: u8) u8 {
        \\    const v = leaf(n) catch |err| switch (err) { error.Z => return 1 };
        \\    return v orelse 2;
        \\}
        \\const Selected = if (root.enabled) struct {} else struct {};
    }, &.empty, .{ .first = &diagnostic });
    try testing.expect(diagnostic == null);
    const file = files.by_path.get("std:reader.zig").?;
    files.discovery = .{ .arena = a };
    const cases = [_]struct { []const u8, Files.Observations }{
        .{ "absent", .{ .membership = &.{.{ .name = "missing", .present = false }} } },
        .{ "clean", .{} },
        .{ "identity", .{ .error_codes = true } },
        .{ "code", .{ .error_codes = true } },
        .{ "size", .{ .root = true } },
        .{ "frame", .{ .root = true } },
    };
    for (cases) |case| {
        const name, const expected = case;
        errdefer std.debug.print("reading {s}\n", .{name});
        for (0..2) |_| try testing.expectEqualDeep(expected, try observeFunction(&files, a, file, name));
    }
    try testing.expect(files.discovery.?.enum_bodies.count() != 0);
    try testing.expect(files.discovery.?.frame_errors.count() != 0);
    var reached: std.ArrayList(Files.Namespace) = .empty;
    var origin: Files.Origin = .empty;
    for (0..3) |pass| {
        // Prime with both bits set, then hit the binding and finally just the arm.
        files.observations = .{ .root = pass == 0, .error_codes = pass == 0 };
        if (pass == 2) files.discovery.?.bindings.clearRetainingCapacity();
        _ = try files.bind(.alias, a, file, .init(.{ .decl = "Selected" }, &.{}), &reached, &origin);
        try testing.expect(files.observations.root);
        try testing.expectEqual(pass == 0, files.observations.error_codes);
    }
    try testing.expect(files.discovery.?.arms.count() != 0);
}

test "every reader of a record constant shares one proof and all its observations" {
    // Start from either end. `full` needs no default, so one can read it.
    for ([_][]const []const u8{ &.{ "left", "right", "other", "plain" }, &.{ "right", "left", "plain", "other" } }) |order| {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var files = Files.empty;
        defer files.releaseExcept(gpa, &.empty);
        _ = try analysisRoot(&files, a, "pub const limit = 7;");
        try files.enqueue(a, "std:reader.zig");
        var diagnostic: ?Diagnostic = null;
        try files.observe(gpa, a, .{ .bytes =
            \\const root = @import("root");
            \\const H = struct { a: u8 = 1, b: u8 = 2, n: u8 = 5 };
            \\const L = struct { a: u8 = full.n, b: u8 = root.limit, n: u8 };
            \\const full: L = .{ .a = 1, .b = 2, .n = 5 };
            \\const first: H = .{ .a = second.n, .b = alone.n };
            \\const second: H = .{ .a = full.n };
            \\const alone: H = .{ .a = 3 };
            \\fn left() u8 { return first.n; }
            \\fn right() u8 { return second.n; }
            \\fn other() u8 { return first.a; }
            \\fn plain() u8 { return alone.n; }
        }, &.empty, .{ .first = &diagnostic });
        try testing.expect(diagnostic == null);
        const file = files.by_path.get("std:reader.zig").?;
        files.discovery = .{ .arena = a };
        const proofs = &files.discovery.?.record_proofs;
        for (0..2) |pass| for (order) |name| {
            errdefer std.debug.print("reading {s}\n", .{name});
            const before = proofs.done.count();
            const expected: Files.Observations = .{ .root = !std.mem.eql(u8, name, "plain") };
            try testing.expectEqualDeep(expected, try observeFunction(&files, a, file, name));
            if (pass == 1) try testing.expectEqual(before, proofs.done.count());
            try testing.expectEqual(0, proofs.open.count());
        };
        // Four constants and the defaults of both structs.
        try testing.expectEqual(6, proofs.done.count());
    }
}

test "root membership checks visibility and keeps other root reads broad" {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = Files.empty;
    defer files.releaseExcept(gpa, &.empty);
    _ = try analysisRoot(&files, a, "pub const Self = @This(); pub const flag = false;");
    try files.enqueue(a, "std:reader.zig");
    var diagnostic: ?Diagnostic = null;
    try files.observe(gpa, a, .{ .bytes =
        \\const root = @import("root");
        \\const alias = root;
        \\const Choice = if (@hasDecl(alias, "flag")) struct {} else struct {};
        \\const Broken = if (@hasDecl(root.Missing, "flag")) struct {} else struct {};
        \\fn absent() bool { return @hasDecl(@import("root"), "extra"); }
        \\fn indirect() bool { return @hasDecl(root.Self, "flag"); }
        \\const Shadow = struct {
        \\    const alias = root.Self;
        \\    pub const result = @hasDecl(@This().alias, "flag");
        \\};
        \\fn shadow() bool { return Shadow.result; }
        \\fn mixed() bool { return root.flag == @hasDecl(alias, "flag"); }
    }, &.empty, .{ .first = &diagnostic });
    try testing.expect(diagnostic == null);
    const file = files.by_path.get("std:reader.zig").?;
    files.discovery = .{ .arena = a };
    var reached: std.ArrayList(Files.Namespace) = .empty;
    var origin: Files.Origin = .empty;
    for (0..3) |pass| {
        if (pass == 2) files.discovery.?.bindings.clearRetainingCapacity();
        _ = try files.bind(.alias, a, file, .decl("Choice"), &reached, &origin);
        try testing.expectEqualDeep(Files.Observations{ .membership = &.{.{ .name = "flag", .present = true }} }, files.observations);
        if (pass == 0) files.observations = .{};
    }
    const positive = files.observations.take();
    for ([_][]const u8{ "indirect", "shadow", "mixed" }) |name| {
        errdefer std.debug.print("reading {s}\n", .{name});
        try testing.expect((try observeFunction(&files, a, file, name)).root);
    }
    const negative = try observeFunction(&files, a, file, "absent");
    try testing.expectEqualDeep(Files.Observations{ .membership = &.{.{ .name = "extra", .present = false }} }, negative);
    try testing.expect(!negative.validRoot(&.empty));
    files.observations = negative;
    files.mergeObservations(positive);
    const both = files.observations;
    try testing.expect(both.validRoot(&files));
    for (std.ascii.lowercase[0 .. Files.Observations.limit - 2]) |c| {
        const name = try a.dupe(u8, &.{c});
        files.mergeObservations(.{ .membership = &.{.{ .name = name, .present = false }} });
    }
    files.mergeObservations(both);
    try testing.expectEqual(Files.Observations.limit, files.observations.membership.?.len);
    try testing.expect(files.observations.validRoot(&files));
    files.mergeObservations(.{ .membership = &.{.{ .name = "overflow", .present = false }} });
    files.mergeObservations(positive);
    try testing.expect(files.observations.root);
    try testing.expectEqual(2, both.membership.?.len);
    files.observations = positive;
    try testing.expectError(error.UnknownFunction, files.bind(.alias, a, file, .decl("Broken"), &reached, &origin));
    try testing.expect(!files.observations.validRoot(&files));
    for ([_]struct { [:0]const u8, bool, bool }{
        .{ "pub const unrelated = 4; pub const flag = 42;", true, true },
        .{ "const flag = false; const extra = true;", false, true },
        .{ "pub const extra = false;", false, false },
    }) |case| {
        var fresh = Files.empty;
        defer fresh.releaseExcept(gpa, &.empty);
        _ = try analysisRoot(&fresh, a, case[0]);
        try testing.expectEqual(case[1], positive.validRoot(&fresh));
        try testing.expectEqual(case[2], negative.validRoot(&fresh));
        try testing.expectEqual(case[1] and case[2], both.validRoot(&fresh));
    }
}

fn checkLowerings(source: [:0]const u8, expected: usize, branches: u32) !void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = Files.empty;
    defer files.releaseExcept(gpa, &.empty);
    const file = try analysisRoot(&files, a, source);
    const start = file.declaration(file.program.decls.getIndex("start").?);
    var evaluation = Comptime.init(gpa, a, a);
    var sema = Sema.init(a, a, &files, start, &evaluation);
    _ = try sema.analyze(null);
    try testing.expectEqual(expected, evaluation.budget.graph.limit - evaluation.budget.graph.remaining);
    try testing.expectEqual(branches, evaluation.budget.branches.quota - evaluation.budget.branches.left);
}

test "a reified file type keeps the caller location after a factory probe" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Row(comptime T: type) type {
        \\    return @Struct(.auto, null, &.{"x"}, &.{T}, &@splat(.{}));
        \\}
        \\const R = Row(u8);
        \\export fn start() usize { return @sizeOf(R); }
    , "start", 1);
}

test "repeated scalar reads share a file call only within one analysis" {
    const head = "fn width() u8 { return ";
    const tail =
        \\; }
        \\const n: u8 = width();
        \\export fn start() u8 { return n + n; }
    ;
    const first = head ++ "21" ++ tail;
    // One wrapper and one call, with the initializer's own branch quota.
    try checkLowerings(first, 2, 0);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, first, "start", 42);
    try tests.checkSource(&s, head ++ "13" ++ tail, "start", 26);
    try tests.checkSource(&s, first, "start", 42);
}

test "repeated reads of an inferred file vector share its initializer" {
    const source =
        \\fn fill(comptime T: type, value: T) @Vector(4, T) { return @splat(value); }
        \\const values = fill(u16, 21);
        \\export fn start() u16 {
        \\    const sum = values + values;
        \\    return sum[2];
        \\}
    ;
    try checkLowerings(source, 1, 0);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "inline expansions share a file dimension but each spends a branch" {
    const source =
        \\const n: usize = size: { const x = 2; break :size x; };
        \\fn pair(x: u8) [n]u8 { return .{ x, x }; }
        \\inline fn first(x: u8) u8 { return pair(x)[0]; }
        \\export fn start() u8 { return first(40) + first(2); }
    ;
    try checkLowerings(source, 1, 2);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "nested comptime queries reuse a closed file type initializer" {
    const source =
        \\fn width() usize { return 4; }
        \\fn Row(comptime n: usize) type {
        \\    if (n != 4) @compileError("wrong width");
        \\    return @Struct(.auto, null, &.{"x"}, &.{u32}, &@splat(.{}));
        \\}
        \\const R = Row(width());
        \\fn size() usize { return @sizeOf(R); }
        \\export fn start() usize { return @sizeOf(R) + comptime size(); }
    ;
    try checkLowerings(source, 4, 1);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 8);
}

test "closed type calls replay across lowering arenas but not revisions" {
    const source =
        \\const Tag = enum(u8) { a, b };
        \\const R = Row(width());
        \\fn width() usize { return @import("width.zig").n; }
        \\fn Row(comptime n: usize) type {
        \\    const T = if (n == 4) u32 else u16;
        \\    var types: [2]type = undefined;
        \\    types[0] = T;
        \\    types[1] = Tag;
        \\    return @Struct(.auto, null, &.{"x", "tag"}, &types, &@splat(.{}));
        \\}
        \\fn first() usize { return @sizeOf(R); }
        \\fn second() usize { return @sizeOf(R); }
        \\export fn start() usize { return first() + second(); }
    ;
    const wide = "pub const n = 4;";
    const narrow = "pub const n = 2;";
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = Files.empty;
    defer files.releaseExcept(gpa, &.empty);
    const file = try analysisRoot(&files, a, source);
    try files.enqueue(a, "width.zig");
    var diagnostic: ?Diagnostic = null;
    try files.observe(gpa, a, .{ .bytes = wide }, &.empty, .{ .first = &diagnostic });
    files.discovery = .{ .arena = a };
    var expected_visits: []const Sema.Target = &.{};
    for ([_][]const u8{ "first", "second", "second" }, 0..) |name, i| {
        var scratch = std.heap.ArenaAllocator.init(gpa);
        defer scratch.deinit();
        const temp = scratch.allocator();
        const decl = file.declaration(file.program.decls.getIndex(name).?);
        var evaluation = Comptime.init(gpa, temp, temp);
        var sema = Sema.init(temp, temp, &files, decl, &evaluation);
        files.observations = .{};
        if (i == 2) {
            evaluation.budget.graph.remaining = 1;
            try testing.expectError(error.BudgetExceeded, sema.analyze(null));
            continue;
        }
        _ = try sema.analyze(null);
        try testing.expectEqual(1, files.discovery.?.type_calls.count());
        try testing.expectEqual(i == 1, files.observations.error_codes);
        try testing.expectEqual(2, evaluation.budget.graph.limit - evaluation.budget.graph.remaining);
        try testing.expectEqual(Comptime.default_quota, evaluation.budget.branches.left);
        var targets: std.ArrayList(Sema.Target) = .empty;
        try sema.orderedTargets(&targets);
        if (i == 0) {
            const visits = try a.alloc(Sema.Target, targets.items.len);
            for (visits, targets.items) |*out, target| out.* = try Files.Namespace.saveVisits(a, target);
            expected_visits = visits;
        } else {
            try expectVisits(expected_visits, targets.items);
        }
        // Mark the memo, not the producer, to distinguish a hit from a rebuild.
        var entries = files.discovery.?.type_calls.valueIterator();
        entries.next().?.observations.error_codes = true;
    }
    var session = Session.init(gpa);
    defer session.deinit();
    for ([_][:0]const u8{ wide, narrow, wide }, [_]u64{ 16, 8, 16 }) |input, expected| {
        try tests.checkFiles(&session, &.{ .{ .path = "root.zig", .bytes = source }, .{ .path = "width.zig", .bytes = input } }, "start", expected);
    }
}

test "packed layout queries lower a named enum initializer once" {
    const source =
        \\fn width() usize { return 2; }
        \\fn Kind(comptime n: usize) type {
        \\    if (n != 2) @compileError("wrong width");
        \\    return enum(u2) { a, b, c };
        \\}
        \\const Box = packed struct {
        \\    item: Item,
        \\    const Item = packed struct { tag: Item.Tag, bits: u5, const Tag = Kind(width()); };
        \\};
        \\export fn start() usize { return @bitSizeOf(Box) + @sizeOf(Box); }
    ;
    try checkLowerings(source, 2, 0);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 8);
}

test "reified labels release temporary graphs but share branch charges" {
    const source =
        \\fn size(args: anytype) usize { return 1 + @as(usize, @intFromBool(args[0] > 0)); }
        \\inline fn label(args: anytype) *const [size(args):0]u8 {
        \\    comptime {
        \\        var buf: [size(args):0]u8 = undefined;
        \\        buf[0] = 'a';
        \\        if (buf.len > 1) buf[1] = 'b';
        \\        buf[buf.len] = 0;
        \\        const final = buf;
        \\        return &final;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const E = @Enum(u8, .exhaustive, names: {
        \\        var names: [2][]const u8 = undefined;
        \\        for (&names, 0..) |*name, i| name.* = label(.{i});
        \\        break :names &names;
        \\    }, &.{9, 33});
        \\    return @backingInt(E.a) + @backingInt(E.ab);
        \\}
    ;
    // One names block plus two dimensions and two frozen byte arrays.
    try checkLowerings(source, 5, 8);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = Files.empty;
    defer files.releaseExcept(gpa, &.empty);
    const file = try analysisRoot(&files, a, source);
    const start = file.declaration(file.program.decls.getIndex("start").?);
    var cache: Sema.Initializers = .{ .arena = a };
    for ([_]bool{ false, true, true, false }, 0..) |reuse, attempt| {
        var scratch = std.heap.ArenaAllocator.init(gpa);
        defer scratch.deinit();
        var evaluation = Comptime.init(gpa, scratch.allocator(), a);
        evaluation.retry = &cache;
        if (attempt == 3) try evaluation.budget.branches.charge();
        var sema = Sema.init(scratch.allocator(), a, &files, start, &evaluation);
        _ = try sema.analyze(null);
        try testing.expectEqual(1, cache.entries.count());
        const entry = cache.entries.values()[0];
        try testing.expectEqualStrings("a", entry.value.labels.names[0]);
        try testing.expectEqualStrings("ab", entry.value.labels.names[1]);
        try testing.expectEqual(5, evaluation.budget.graph.limit - evaluation.budget.graph.remaining);
        try testing.expectEqual(@as(u32, if (attempt == 3) 9 else 8), evaluation.budget.branches.quota - evaluation.budget.branches.left);
        try testing.expectEqual(2, evaluation.memo.count());
        // Only retries with the same starting budget borrow frozen bytes.
        var it = evaluation.reified_enums.keyIterator();
        const names = it.next().?.labels;
        try testing.expectEqual(reuse, entry.value.labels.names[1].ptr == names[1].ptr);
        cache.ready = cache.entries.count();
    }
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "unrolled loops report a terminal compile error only on a live path" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Item = struct { a: u8, bb: u8 };
        \\comptime {
        \\    for (@typeInfo(Item).@"struct".field_names) |name| {
        \\        if (name.len <=
    ;
    const suffix =
        \\        ) continue;
        \\        @compileError("long name");
        \\    }
        \\}
        \\export fn start() u8 { return 42; }
    ;
    try tests.checkSource(&s, prefix ++ " 2" ++ suffix, "start", 42);
    try testing.expectError(error.ComptimeError, s.begin(prefix ++ " 1" ++ suffix, "start"));
}

test "conditional integer updates spend only the call and loop branch quota" {
    const head =
        \\fn sum() u32 {
        \\    var total: u32 = 0;
        \\    for (0..10003) |day| {
        \\        if (day & 1 != 0) total +%= 3;
        \\        if (day & 2 == 0) total +%= 7;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u32 {
        \\    @setEvalBranchQuota(
    ;
    const tail = "); return comptime sum(); }";
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "10004" ++ tail, "start", 5001 * 3 + 5002 * 7);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(head ++ "10003" ++ tail, "start"));
}

test "integer helpers share lowering without sharing values or branch charges" {
    const head =
        \\fn mix(x: u32, comptime n: u5) u32 { return (x << n) | (x >> (32 - @as(u32, n))); }
        \\fn sum() u32 {
        \\    var s: u32 = 0;
        \\    for (0..9000) |i| s +%= mix(@intCast(i), 3);
        \\    return s;
        \\}
        \\export fn start() u32 {
        \\    @setEvalBranchQuota(
    ;
    const tail = "); return comptime sum(); }";
    const source = head ++ "18001" ++ tail;
    // Wrapper, sum, first mix, probe, shared mix. No input wraps around.
    try checkLowerings(source, 5, 18001);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 9000 * 8999 * 4);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(head ++ "18000" ++ tail, "start"));
}

test "file table shares integer helper lowering but executes every output store" {
    const head = "const table = blk: { @setEvalBranchQuota(";
    const tail =
        \\); break :blk build(); };
        \\fn put(low: *u64, high: *u64, n: u64) void {
        \\    const total = @as(u128, n) * 0x1_0000_0000_0000_0003 +% 7;
        \\    low.* = @truncate(total);
        \\    high.* = @truncate(total >> 64);
        \\}
        \\fn build() [16]u64 {
        \\    var bins: [16]u64 = undefined;
        \\    for (0..9000) |i| put(&bins[i % 8], &bins[8 + i % 8], i);
        \\    return bins;
        \\}
        \\export fn start() u8 { return if (table[7] == 27004 and table[8] == 8992) 42 else 1; }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    // One build call, 9000 puts and 9000 loop repeats.
    try tests.checkSource(&s, head ++ "18001" ++ tail, "start", 42);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(head ++ "18000" ++ tail, "start"));
    try testing.expectEqual(18000, s.diagnostic.?.reason.branch_quota);
}

test "shared calls still specialize on demanded integers and enum tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Op = enum { take, invert };
        \\fn read(p: *const u8, op: Op) u8 {
        \\    const v = p.*;
        \\    return switch (op) { .take => v, .invert => v ^ 255 };
        \\}
        \\fn add(comptime n: u8) u8 { return n + 1; }
        \\fn next(x: u8) u8 { return add(x); }
        \\fn run() u8 {
        \\    const bytes = [_]u8{ 3, 8, 251 };
        \\    return next(read(&bytes[0], .take)) + next(read(&bytes[1], .take)) + next(read(&bytes[2], .invert));
        \\}
        \\export fn start() u8 { return comptime run(); }
    , "start", 18);
}

test "generic return type spends the caller's remaining branches through the base case" {
    const source =
        \\fn Pick(comptime n: usize) type {
        \\    if (n == 0) return usize;
        \\    return Pick(n - 1);
        \\}
        \\fn cast(comptime n: usize) Pick(n) { return n; }
        \\export fn start() void {
        \\    @setEvalBranchQuota(1003);
        \\    inline for (0..2) |_| {}
        \\    _ = cast(3);
        \\}
    ;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = Files.empty;
    defer files.releaseExcept(gpa, &.empty);
    const file = try analysisRoot(&files, a, source);
    const start = file.declaration(file.program.decls.getIndex("start").?);
    // Two repeats and Pick(3), Pick(2), Pick(1), Pick(0). The runtime
    // specialization itself costs no branch. Start near the default limit.
    for ([_]u32{ 996, 997, 998, 999, 1000 }) |spent| {
        var evaluation = Comptime.init(gpa, a, a);
        evaluation.budget.branches.left -= spent;
        var sema = Sema.init(a, a, &files, start, &evaluation);
        if (spent + 6 <= 1003) {
            _ = try sema.analyze(null);
            try testing.expectEqual(1003 - spent - 6, evaluation.budget.branches.left);
        } else {
            try testing.expectError(error.BranchQuotaExceeded, sema.analyze(null));
            const d = sema.diagnostic.?;
            try testing.expectEqual(1003, d.reason.branch_quota);
            try testing.expectEqual(3, d.location.line);
            const calls = 1003 - spent - 2;
            try testing.expectEqual(calls + 2, d.notes.len);
            try testing.expectEqual(5, d.notes[calls].location.line);
            try testing.expectEqualStrings("generic function instantiated here", d.notes[calls + 1].message);
            try testing.expectEqual(9, d.notes[calls + 1].location.line);
        }
    }
}

test "inline recursion follows active runtime frames and permits decreasing known arguments" {
    const source =
        \\inline fn a(x: u32) u32 { if (x == 0) return 7; return b(x - 1); }
        \\inline fn b(x: u32) u32 { return a(x); }
        \\inline fn outer(x: u32) u32 { return a(x); }
        \\export fn cycle(x: u32) u32 { return outer(x); }
        \\export fn known() u32 { return outer(3) + outer(2); }
    ;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = Files.empty;
    defer files.releaseExcept(gpa, &.empty);
    const file = try analysisRoot(&files, a, source);
    var evaluation = Comptime.init(gpa, a, a);
    var cycle = Sema.init(a, a, &files, file.declaration(file.program.decls.getIndex("cycle").?), &evaluation);
    try testing.expectError(error.RecursiveInline, cycle.analyze(null));
    const d = cycle.diagnostic.?;
    try testing.expectEqual(2, d.location.line);
    try testing.expectEqual(3, d.notes.len);
    for (d.notes, [_]u32{ 1, 3, 4 }) |note, line| {
        try testing.expectEqual(line, note.location.line);
        try testing.expectEqualStrings("called inline here", note.message);
    }
    evaluation = Comptime.init(gpa, a, a);
    var known = Sema.init(a, a, &files, file.declaration(file.program.decls.getIndex("known").?), &evaluation);
    _ = try known.analyze(null);
    // Each call enters outer and a once, then b and a for every decrement.
    try testing.expectEqual(1000 - (2 + 2 * 3) - (2 + 2 * 2), evaluation.budget.branches.left);
}

test "closed tuple calls distinguish integer slots and charge nested branches on reuse" {
    const source =
        \\fn plus(x: usize) usize { return x + 1; }
        \\fn count(comptime text: []const u8, args: anytype) usize { return plus(args[0]) + text.len; }
        \\export fn start() usize {
        \\    const a = comptime count("a", .{@as(usize, 2)});
        \\    const b = comptime count("a", .{@as(usize, 4)});
        \\    const c = comptime count("a", .{@as(usize, 2)}) + 3;
        \\    return a + b + c;
        \\}
    ;
    try checkLowerings(source, 7, 6);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 17);
}

test "closed tuple calls distinguish immutable bytes and reuse at the raised quota" {
    const source =
        \\fn plus(x: usize) usize { return x + 1; }
        \\fn read(args: anytype) usize {
        \\    @setEvalBranchQuota(2000);
        \\    return plus(args[0][1] - 'a');
        \\}
        \\export fn start() usize {
        \\    const a = comptime read(.{"ab"});
        \\    const b = comptime read(.{"ac"});
        \\    const c = comptime read(.{"ab"}) + 3;
        \\    return a + b + c;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 10);
    // Three wrappers, two read/plus pairs. All six calls still spend quota.
    try checkLowerings(source, 7, 6);
}

test "closed calls cannot reuse a local method across inline captures" {
    const head =
        \\const Item = struct { x: u8 };
        \\inline fn outer(comptime n: u8) comptime_int {
        \\    const S = struct {
        \\        fn read(comptime text: []const u8) Item {
    ;
    const tail =
        \\            return .{ .x = n + text.len };
        \\        }
        \\    };
        \\    const a = comptime S.read("a");
        \\    const b = comptime S.read("a");
        \\    return a.x + b.x;
        \\}
        \\export fn start() u8 { return outer(2) + outer(7); }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ tail, "start", 22);
    try testing.expectError(error.ComptimeError, s.begin(head ++ "if (n == 7) @compileError(\"second\");" ++ tail, "start"));
    // Four wrappers, two method bodies. Six calls plus twice 497 back edges.
    try checkLowerings(head ++ "if (n == 7) { for (0..497) |_| {} }" ++ tail, 6, 1000);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(head ++ "if (n == 7) { for (0..498) |_| {} }" ++ tail, "start"));
}

test "closed calls distinguish local declarations with the same ordinal" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn outer(comptime first: bool) comptime_int {
        \\    if (first) {
        \\        const S = struct { fn read(comptime text: []const u8) u8 { return 2 + text.len; } };
        \\        return comptime S.read("a");
        \\    } else {
        \\        const S = struct { fn read(comptime text: []const u8) u8 { return 7 + text.len; } };
        \\        return comptime S.read("a");
        \\    }
        \\}
        \\export fn start() u8 { return outer(true) + outer(false); }
    , "start", 11);
}

test "closed calls under a different branch quota run again" {
    try checkLowerings(
        \\fn count(comptime bytes: []const u8) usize {
        \\    @setEvalBranchQuota(1000);
        \\    return bytes.len;
        \\}
        \\export fn start() usize {
        \\    const a = comptime count("a");
        \\    @setEvalBranchQuota(2000);
        \\    const b = comptime count("a");
        \\    return a + b;
        \\}
    , 4, 2);
}

test "closed string calls replay branch cost and return fresh record storage" {
    const source =
        \\const Item = struct { text: []const u8 };
        \\fn parse(comptime bytes: []const u8) Item { return .{ .text = bytes }; }
        \\export fn start() usize {
        \\    const a = comptime parse("a");
        \\    const b = comptime parse("bc");
        \\    const c = comptime parse("a");
        \\    return a.text.len + 10 * b.text.len + 100 * c.text.len;
        \\}
    ;
    try checkLowerings(source, 5, 3);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 121);
}

test "inline comptime statements release graphs but keep branch charges" {
    const source =
        \\fn add(n: u8) u8 { return n + 1; }
        \\inline fn make(comptime n: u8) u8 {
        \\    comptime { return add(n); }
        \\}
        \\export fn start() u8 { return make(12) + make(28); }
    ;
    try checkLowerings(source, 2, 4);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "changing an interpreted address reuses the body but executes every store" {
    const source =
        \\fn bump(p: *u32) void { p.* += 1; }
        \\fn count() u32 {
        \\    var a: [4]u32 = @splat(0);
        \\    for (&a) |*p| bump(p);
        \\    return a[0] + a[3];
        \\}
        \\export fn start() u32 { return comptime count(); }
    ;
    try checkLowerings(source, 3, 9);
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 2);
}

test "integer vector lanes share wrapper graphs but pay for every source call" {
    const source =
        \\fn high(comptime T: type) comptime_int { return @bitSizeOf(T) * 3; }
        \\fn low(comptime T: type) comptime_int { return -@as(comptime_int, @bitSizeOf(T)); }
        \\fn take(comptime T: type, comptime v: T) void { _ = v; }
        \\export fn start() void {
        \\    take(@Vector(6, i8), .{ high(i8), high(i16), low(i8), high(i16) - 1, low(i8), high(i8) });
        \\}
    ;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = Files.empty;
    defer files.releaseExcept(gpa, &.empty);
    try files.enqueue(a, Files.root);
    var diagnostic: ?Diagnostic = null;
    try files.observe(gpa, a, .{ .bytes = source }, &.empty, .{ .first = &diagnostic });
    const file = files.by_path.get(Files.root).?;
    const start = file.declaration(file.program.decls.getIndex("start").?);
    for (2..4) |remaining| {
        var evaluation = Comptime.init(gpa, a, a);
        evaluation.budget.graph.remaining = remaining;
        var sema = Sema.init(a, a, &files, start, &evaluation);
        if (remaining == 2) {
            try testing.expectError(error.BudgetExceeded, sema.analyze(null));
        } else {
            _ = try sema.analyze(null);
            try testing.expectEqual(0, evaluation.budget.graph.remaining);
            try testing.expectEqual(evaluation.budget.branches.quota - 6, evaluation.budget.branches.left);
            const lanes = sema.bindings.items[0].decl.instance[1].vector_arg.lanes;
            for (lanes, [_]u8{ 24, 48, 0xf8, 47, 0xf8, 24 }) |lane, expected| {
                try testing.expectEqual(expected, lane.small);
            }
        }
    }
    // A larger branch quota grants only the additional lowerings, once.
    var evaluation = Comptime.init(gpa, a, a);
    evaluation.budget.graph.remaining = 0;
    evaluation.budget.branches.raise(1027);
    var raised = Sema.init(a, a, &files, start, &evaluation);
    _ = try raised.analyze(null);
    try testing.expectEqual(0, evaluation.budget.graph.remaining);
    var repeated = Sema.init(a, a, &files, start, &evaluation);
    try testing.expectError(error.BudgetExceeded, repeated.analyze(null));
    evaluation.budget.branches.raise(std.math.maxInt(u32));
    var capped = Sema.init(a, a, &files, start, &evaluation);
    _ = try capped.analyze(null);
    try testing.expectEqual(8192 - 1027 - 3, evaluation.budget.graph.remaining);
}

test "inferred integer repeats and calls spend the same quota in source order" {
    var s = Session.init(gpa);
    defer s.deinit();
    var buf: [512]u8 = undefined;
    for (999..1003) |n| for (1000..1004) |limit| for ([_]bool{ false, true }) |expand| {
        // Run the longest exact fit and one-over through Session from zero.
        // Else start after 996 repeats, including their sum and quota cost.
        const prefix: u32 = if (n == 1002 and limit == 1003) 0 else 996;
        const source = try std.mem.printSentinel(&buf,
            \\fn check(ok: bool) void {{ if (!ok) unreachable; }}
            \\{s}fn one() u8 {{ return 1; }}
            \\export fn start() u8 {{
            \\    comptime {{
            \\        var i = {d};
            \\        var sum = {d};
            \\        @setEvalBranchQuota({d});
            \\        while (i < {d}) : (i += 1) {{ sum += i; }}
            \\        check(sum == {d});
            \\    }}
            \\    return one();
            \\}}
        , .{ if (expand) "inline " else "", prefix, prefix * (prefix -| 1) / 2, limit, n, n * (n - 1) / 2 }, 0);
        // Count source events, independently of how Sema splits the work
        // with the interpreter. An ordinary runtime call costs nothing.
        const spent = n + 1 + @as(usize, @intFromBool(expand));
        if (prefix == 0) {
            if (spent > limit) {
                try testing.expectError(error.BranchQuotaExceeded, s.begin(source, "start"));
                try testing.expectEqual(limit, s.diagnostic.?.reason.branch_quota);
            } else {
                try s.begin(source, "start");
                s.cancel();
            }
            continue;
        }
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var files = Files.empty;
        defer files.releaseExcept(gpa, &.empty);
        try files.enqueue(a, Files.root);
        var diagnostic: ?Diagnostic = null;
        try files.observe(gpa, a, .{ .bytes = source }, &.empty, .{ .first = &diagnostic });
        const file = files.by_path.get(Files.root).?;
        const start = file.declaration(file.program.decls.getIndex("start").?);
        var evaluation = Comptime.init(gpa, a, a);
        evaluation.budget.branches.left -= prefix;
        var sema = Sema.init(a, a, &files, start, &evaluation);
        if (spent > limit) {
            try testing.expectError(error.BranchQuotaExceeded, sema.analyze(null));
            try testing.expectEqual(limit, (try sema.failureDiagnostic(error.BranchQuotaExceeded)).?.reason.branch_quota);
        } else {
            _ = try sema.analyze(null);
            try testing.expectEqual(limit - spent, evaluation.budget.branches.left);
        }
    };
}

test "folded value and type calls each cost one branch without an interpreter frame" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn id(comptime n: usize) comptime_int { return n; }
        \\fn Make(comptime T: type) type { return struct { n: T }; }
        \\export fn start() usize { inline for (0..1000) |_| {}
        \\
    ;
    inline for (.{ "return id(1); }", "const S = Make(u8); return @sizeOf(S); }" }) |end| {
        try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ end, "start"));
        try s.begin(prefix ++ "@setEvalBranchQuota(1001);" ++ end, "start");
        s.cancel();
    }
}

test "a runtime generic inherits the largest call-site limit with a fresh count on each edit" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn loop(comptime n: usize) void {
        \\    comptime var i = 0;
        \\    inline while (i < n) : (i += 1) {}
        \\}
        \\export fn start() u8 {
        \\    inline for (0..3) |_| {}
        \\    loop(1001);
        \\
    ;
    const raise = "@setEvalBranchQuota(1001);";
    const end = "return 7; }";
    const source = prefix ++ raise ++ "loop(1001);" ++ end;
    gpa.free(try s.compile(source, "start"));
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ raise ++ end, "start"));
    try testing.expectEqual(1000, s.diagnostic.?.reason.branch_quota);
    gpa.free(try s.compile(source, "start"));
}

test "file array initializers release their graph specializations independently" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\blk: {
        \\    var buf: [1]usize = undefined;
        \\    for (0..350) |i| buf[0] = ident(i);
        \\    break :blk buf;
        \\};
    ;
    try tests.checkSource(&s, "fn ident(n: usize) usize { return n; }" ++
        "const a = " ++ body ++ "const b = " ++ body ++ "const c = " ++ body ++
        "export fn start() usize { return a[0] + b[0] + c[0]; }", "start", 1047);
}

test "file array initializers neither share nor inherit a raised branch quota" {
    var s = Session.init(gpa);
    defer s.deinit();
    const first = "const a = blk: {";
    const body =
        \\    var buf: [1]u8 = undefined;
        \\    var n: usize = 0;
        \\    while (n < 600) : (n += 1) {}
        \\    buf[0] = 40;
        \\    break :blk buf;
        \\};
        \\const b = blk: {
        \\    var buf: [1]u8 = undefined;
        \\    var n: usize = 0;
    ;
    const end = ") : (n += 1) {} buf[0] = 2; break :blk buf; }; export fn start() u8 { return a[0] + b[0]; }";
    try tests.checkSource(&s, first ++ body ++ "while (n < 601" ++ end, "start", 42);
    const raised = first ++ "@setEvalBranchQuota(2000);" ++ body ++ "while (n < 1001" ++ end;
    try testing.expectError(error.BranchQuotaExceeded, s.begin(raised, "start"));
    try testing.expectEqual(1000, s.diagnostic.?.reason.branch_quota);
}

test "a projected factory alias owns its initializer quota but calls still count" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const F = struct {
        \\    fn Build(comptime T: type) type {
        \\        return struct { fn get(e: T) u8 { return @backingInt(e); } };
        \\    }
        \\};
        \\const E = enum(u8) { a = 21 };
        \\const pick = F.Build(E).get;
        \\const a = blk: {
        \\    var buf: [1]u8 = undefined;
        \\    var n: usize = 0;
    ;
    const tail =
        \\    buf[0] = pick(.a) + pick(.a);
        \\    break :blk buf;
        \\};
        \\export fn start() u8 { return a[0]; }
    ;
    try tests.checkSource(&s, head ++ "while (n < 998) : (n += 1) {}" ++ tail, "start", 42);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(head ++ "while (n < 999) : (n += 1) {}" ++ tail, "start"));
}

test "computed namespace types do not spend the calling function's branch quota" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Types = struct { fn Shift(comptime T: type) type { return T; } };
        \\const S = struct {
        \\    const ShiftInt = Types.Shift(u6);
        \\    fn run(n: ShiftInt) u8 {
        \\        const shift: ShiftInt = n;
        \\        return shift;
        \\    }
        \\};
        \\fn read(n: usize) u8 {
        \\    var i: usize = 0;
        \\    while (i < n) : (i += 1) {}
        \\    return S.run(42);
        \\}
    ;
    try tests.checkSource(&s, head ++ "export fn start() u8 { return comptime read(998); }", "start", 42);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(head ++ "export fn start() u8 { return comptime read(999); }", "start"));
}

test "a raised branch quota pays for repeated loop headers" {
    const source =
        \\fn count() u32 {
        \\    var i: u32 = 0;
        \\    while (i < 20000) : (i += 1) {}
        \\    return i;
        \\}
        \\export fn start() u8 {
    ;
    const tail = "return if (comptime count() == 20000) 42 else 1; }";
    var s = Session.init(gpa);
    defer s.deinit();
    // Zig charges the call once and each completed iteration once.
    try tests.checkSource(&s, source ++ "@setEvalBranchQuota(20001);" ++ tail, "start", 42);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(source ++ "@setEvalBranchQuota(20000);" ++ tail, "start"));
    try testing.expectEqual(20000, s.diagnostic.?.reason.branch_quota);
}

test "nested folds in an inline call spend quota only on the executed path" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn cost() comptime_int {
        \\    var i: usize = 0;
        \\    while (i < 600) : (i += 1) {}
        \\    return 7;
        \\}
        \\inline fn costly(comptime T: type) T { return cost(); }
        \\fn choose(comptime T: type, n: usize) T {
        \\    var i: usize = 0;
        \\    while (i < n) : (i += 1) {}
        \\    if (i ==
    ;
    const suffix =
        \\    ) return costly(T);
        \\    return 42;
        \\}
        \\export fn start() u8 { return @intFromFloat(comptime choose(Float, 600)); }
        \\const Float =
    ;
    inline for (.{ " f32;", " f128;" }) |ty| {
        try tests.checkSource(&s, prefix ++ " 0" ++ suffix ++ ty, "start", 42);
        try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ " 600" ++ suffix ++ ty, "start"));
    }
}

test "a comptime expression returns both words of a negated extended float" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn identity(x: f128) f128 { return x; }
        \\export fn start() u8 {
        \\    const n = comptime -identity(0x1.0000000000000000000000000001p0);
        \\    return @intFromBool(n == -0x1.0000000000000000000000000001p0);
        \\}
    , "start", 1);
}

test "a declaration shares the backwards branch quota and can only raise it" {
    const helpers =
        \\fn count(n: u16) u16 {
        \\    var i: u16 = 0;
        \\    while (i < n) : (i += 1) { if (i == 999) break; }
        \\    return i;
        \\}
        \\
    ;
    const prefix = helpers ++
        \\export fn start() u16 {
        \\    const a = comptime count(1001);
        \\
    ;
    const suffix = "const b = comptime count(0); return a + b; }";
    var s = Session.init(gpa);
    defer s.deinit();
    // The first call and 999 repeats exhaust the default quota. The
    // synthetic edge that implements break is not a source-level repeat.
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ suffix, "start"));
    try testing.expectEqual(1000, s.diagnostic.?.reason.branch_quota);
    try testing.expectEqual(8, s.diagnostic.?.location.line);
    try s.begin(prefix ++ "@setEvalBranchQuota(1001); @setEvalBranchQuota(1);" ++ suffix, "start");
    s.cancel();
    const entry = "fn count(n: u16) u16 {";
    try s.begin(entry ++ "@setEvalBranchQuota(1001);" ++ prefix[entry.len..] ++ suffix, "start");
    s.cancel();
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ suffix, "start"));

    const outer = "export fn start() u16 { return comptime run(); } fn run() u16 { const a = count(";
    const inner = "); @setEvalBranchQuota(1002); return a + count(0); }";
    try s.begin(helpers ++ outer ++ "998" ++ inner, "start");
    s.cancel();
    try testing.expectError(error.BranchQuotaExceeded, s.begin(helpers ++ outer ++ "999" ++ inner, "start"));
}

test "a byte field projects the same unaligned word at runtime and comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn read() u32 {
        \\    const S = struct { bytes: [6:0]u8 };
        \\    const obj = S{ .bytes = "!ABCD?".* };
        \\    return @as(
    ;
    const tail =
        \\)).*;
        \\}
        \\export fn start() u32 {
        \\    const word = comptime read();
        \\    if (word != 0x44434241) unreachable;
        \\    return read();
        \\}
    ;
    try tests.checkSource(&s, head ++ "*align(1) const u32, @ptrCast(obj.bytes[1..5]" ++ tail, "start", 0x44434241);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*const u32, @ptrCast(obj.bytes[1..5]" ++ tail, "start"));
    try testing.expectError(error.OutOfBounds, s.begin(head ++ "*align(1) const u32, @ptrCast(obj.bytes[4..6]" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 { comptime {
        \\    const S = struct { a: u8, b: u8 };
        \\    var obj = S{ .a = 5, .b = 4 };
        \\    const word = @as(*align(1) const u16, @ptrCast(&obj));
        \\    _ = word.*;
        \\} return 42; }
    , "start"));
}

test "comptime stores into an aligned byte buffer preserve neighboring bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u8 { comptime {
        \\    var buf: [8]u8 align(4) = undefined;
        \\    const word = @as(*u32, @ptrCast(&buf));
        \\    word.* = 0xa1b2c3d4;
        \\    @memcpy(buf[4..7], "xyz");
        \\    if (buf[0] != 0xd4 or buf[3] != 0xa1 or buf[4] != 'x' or buf[6] != 'z') unreachable;
    ;
    const end = " } return 42; }";
    try tests.checkSource(&s, head ++ end, "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(head ++ "_ = buf[7];" ++ end, "start"));
}

test "comptime integer pointer views alias the original cell in both directions" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "*", "[*]", "*[1]" }, .{ ".*", "[0]", "[0]" }) |shape, access| {
        const head = "export fn start() u8 { comptime { var x: u32 = 0x80000001; const p = @as(" ++ shape ++ "i32, @ptrCast(&x)); ";
        const tail = " } return 42; }";
        try tests.checkSource(&s, head ++
            "if (p" ++ access ++ " != -2147483647) unreachable; " ++
            "p" ++ access ++ " = -3; if (x != 0xfffffffd) unreachable; " ++
            "x = 37; if (p" ++ access ++ " != 37) unreachable;" ++ tail, "start", 42);
        try testing.expectError(error.ReachedUnreachable, s.begin(head ++ "p" ++ access ++ " = -4; if (x != 0xfffffffd) unreachable;" ++ tail, "start"));
    }
}

test "comptime array pointer views use logical leaves across row boundaries" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u8 {
        \\    const a: [4][2]comptime_int = .{ .{11, 12}, .{21, 22}, .{31, 32}, .{41, 42} };
        \\    const p: *const [2][3]comptime_int = @ptrCast(a[1..]);
    ;
    try tests.checkSource(&s, head ++
        \\    comptime if (p[0][2] != 31 or p[1][0] != 32) unreachable;
        \\    const q: *const [1][3]comptime_int = @ptrCast(p[1..2]);
        \\    comptime if (q.len != 1 or q[0][1] != 41) unreachable;
        \\    const flat: *const [5]comptime_int = @ptrCast(a[1..3]);
        \\    comptime if (flat[4] != 41) unreachable;
        \\    return p[1][2];
        \\}
    , "start", 42);
    try testing.expectError(error.IndexOutOfBounds, s.begin(head ++ "return p[0][3]; }", "start"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(head ++ "return p[0..1][1][0]; }", "start"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(head ++ "return p[1..3][0][0]; }", "start"));
    const tail = head ++ "const r: *const [4]comptime_int = @ptrCast(&p[1]); ";
    try tests.checkSource(&s, tail ++ "return r[2]; }", "start", 42);
    try testing.expectError(error.OutOfBounds, s.begin(tail ++ "return r[3]; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const r: *[6]comptime_int = @ptrCast(p); return r[0]; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const r: *const u8 = @ptrCast(p); return r.*; }", "start"));
}

test "comptime integer pointers preserve wide literals through scalar and array views" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const n: comptime_int = -(1 << 160);
        \\    const p: *const [1][1]comptime_int = @ptrCast(&n);
        \\    const q: *const comptime_int = @ptrCast(p);
        \\    comptime if (q.* != n) unreachable;
        \\    const a: [1]comptime_int = .{42};
        \\    const r: *const comptime_int = @ptrCast(&a);
        \\    return r.*;
        \\}
    , "start", 42);
}

test "integer pointer casts respect both the array type and the allocation" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn start() u8 { comptime { var a = [_]i16{ 11, 23, 47 }; const p = @as(";
    const tail = "u16, @ptrCast(&a[1])); ";
    const end = " } return 42; }";
    inline for (.{ "[*]", "*[1]" }, .{ error.OutOfBounds, error.IndexOutOfBounds }) |shape, failure| {
        try tests.checkSource(&s, head ++ shape ++ tail ++ "p[0] = 65534; if (a[0] != 11 or a[1] != -2 or a[2] != 47) unreachable;" ++ end, "start", 42);
        const last = head ++ shape ++ "u16, @ptrCast(&a[2])); ";
        try testing.expectError(failure, s.begin(last ++ "p[1] = 0;" ++ end, "start"));
        try testing.expectError(failure, s.begin(last ++ "_ = p[1];" ++ end, "start"));
    }
}

test "comptime record captures and a moving cursor share the array" {
    var s = Session.init(gpa);
    defer s.deinit();
    const start =
        \\export fn start() u8 {
        \\    const S = struct { x: usize, y: u8 };
        \\    comptime {
    ;
    const head = start ++
        \\        var a: [5]S = undefined;
        \\        for (&a, 0..) |*elem, i| { elem.* = .{ .x = i, .y = 19 }; }
        \\        var p: [*]S = @ptrCast(&a);
    ;
    const end = " } return 42; }";
    var model: [5]struct { x: usize, y: u8 } = undefined;
    for (&model, 0..) |*elem, i| elem.* = .{ .x = i, .y = 19 };
    var buf: [4096]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    try w.writeAll(head);
    var cursor: usize = 0;
    for ([_]usize{ 2, 1, 3, 0 }, 0..) |next, step| {
        if (next > cursor) try w.print("p += {d};\n", .{next - cursor}) else try w.print("p -= {d};\n", .{cursor - next});
        cursor = next;
        model[cursor + 1] = .{ .x = 41 + step, .y = @intCast(53 + step) };
        model[cursor].x = 97 + step;
        try w.print("p[1] = .{{ .x = {d}, .y = {d} }}; a[{d}].x = {d};\n", .{ 41 + step, 53 + step, cursor, 97 + step });
        for (model, 0..) |elem, i| {
            try w.print("if (a[{d}].x != {d} or a[{d}].y != {d}) unreachable;\n", .{ i, elem.x, i, elem.y });
            if (i >= cursor) try w.print("if (p[{d}].x != {d}) unreachable;\n", .{ i - cursor, elem.x });
        }
    }
    try w.writeAll(end);
    buf[w.end] = 0;
    try tests.checkSource(&s, buf[0..w.end :0], "start", 42);
    try testing.expectError(error.OutOfBounds, s.begin(head ++ "p += 4; _ = p[1].x;" ++ end, "start"));
    try testing.expectError(error.OutOfBounds, s.begin(head ++ "p += 4; p[1] = .{ .x = 1, .y = 2 };" ++ end, "start"));
    try testing.expectError(error.Uninitialized, s.begin(start ++
        \\var a: [3]S = undefined;
        \\for (&a, 0..) |*elem, i| elem.x = i;
        \\var p: [*]S = @ptrCast(&a);
        \\p += 1;
        \\if (p[1].y == 0) unreachable;
    ++ end, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(start ++
        \\const a = [_]S{.{ .x = 1, .y = 2 }};
        \\for (&a) |*elem| { elem.* = .{ .x = 2, .y = 3 }; }
    ++ end, "start"));
}

test "comptime pointer offsets use the cast stride and keep the original allocation" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u8 { comptime {
        \\    var a: [3]u32 = undefined;
        \\    var p: [*]u16 = @ptrCast(&a[2]);
        \\    p -= 3;
        \\    const q: *[9]u16 = p[0..9];
        \\    q[1] = 0x1234;
        \\    q[2] = 0xabcd;
    ;
    const end = " } return 42; }";
    try tests.checkSource(&s, head ++ "if (a[1] != 0xabcd1234) unreachable;" ++ end, "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(head ++ "_ = a[0];" ++ end, "start"));
    try testing.expectError(error.OutOfBounds, s.begin(head ++ "q[5] = 1;" ++ end, "start"));
    try testing.expectError(error.OutOfBounds, s.begin(head ++ "_ = (p - 2)[0];" ++ end, "start"));
}

test "a borrowed undefined scalar becomes readable after the last partial store" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn start() u8 { comptime { var x: u32 = undefined; const p = @as(*[2]u16, @ptrCast(&x)); p[0] = 0xcafe; ";
    const end = "if (x != 0xdeadcafe) unreachable; } return 42; }";
    try testing.expectError(error.Uninitialized, s.begin(head ++ end, "start"));
    try tests.checkSource(&s, head ++ "p[1] = 0xdead; " ++ end, "start", 42);
}

test "unaligned extern record and field views observe the same initialized bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn start() u8 { comptime {
        \\    const R = extern struct { x: [4]u8 };
        \\    var r: R = .{ .x = [4]u8{ 1, 2, 3, 4 } };
        \\    const word = @as(*align(1) u32, @ptrCast(&r));
        \\    const halves = @as(*align(1) [2]u16, @ptrCast(&r.x));
        \\    const old = word.*;
        \\    halves[1] = 0xabcd;
        \\    if (old != 0x04030201 or word.* != 0xabcd0201) unreachable;
        \\    word.* = 0x81924354;
        \\    if (r.x[0] != 0x54 or r.x[1] != 0x43 or r.x[2] != 0x92 or r.x[3] != 0x81) unreachable;
    ;
    const end = "if (halves[0] != 0x4354) unreachable; } return 42; }";
    try tests.checkSource(&s, head ++ end, "start", 42);
    try testing.expectError(error.ReachedUnreachable, s.begin(head ++ "r.x[1] = 0x44;" ++ end, "start"));
}

test "integer pointer views check comptime layouts and allow runtime aliases" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn start() u8 { comptime { var x: u32 = 0; const p = @as(";
    const end = ", @ptrCast(&x)); _ = p; } return 42; }";
    inline for (.{ "*i64", "*[1]i31" }) |ty|
        try testing.expectError(error.TypeMismatch, s.begin(head ++ ty ++ end, "start"));
    try tests.checkSource(&s, head ++ "*i16, @ptrCast(&x)); p.* = -2; if (x != 65534) unreachable; } return 42; }", "start", 42);
    try testing.expectError(error.OutOfBounds, s.begin(head ++ "*[2]i32, @ptrCast(&x)); p[1] = 7; } return 42; }", "start"));
    try testing.expectError(error.UnsupportedExpression, s.begin("export fn start() u8 { comptime { var x: u31 = 0; const p = @as(*i31" ++ end, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "*const i32, @ptrCast(&x)); p.* = -1; } return 42; }", "start"));
    try tests.checkSource(&s,
        \\fn leak() *i32 { var x: u32 = 0; const p = @as(*i32, @ptrCast(&x)); return p; }
        \\export fn start() u8 { _ = leak(); return 1; }
    , "start", 1);
    try tests.checkSource(&s,
        \\fn view(x: *u32) *i32 { const p = @as(*i32, @ptrCast(x)); return p; }
        \\export fn start() u32 { var x: u32 = 7; const p = view(&x); p.* = 42; return x; }
    , "start", 42);
}

test "each comptime call owns its storage and only the folded scalar survives" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\const prefix = [_]u8{ 3, 5, 7 };
        \\fn read(xs: []const u8, i: usize) u8 {
        \\    var a = [_]u8{ 2, 4 };
        \\    a[i] = a[i] + xs[i] + prefix[i];
        \\    return a[0] + a[1];
        \\}
        \\export fn main() u8 {
        \\    const a = comptime read("\x07\x09", 1);
        \\    const b = comptime read("\x0d\x03", 0);
        \\    return a + b;
        \\}
    , "main");
    try testing.expectEqual(0, s.state.building.data.count());
    var worker = std.heap.ArenaAllocator.init(gpa);
    defer worker.deinit();
    const main = (try s.next(worker.allocator())).?;
    var slots: [8]u64 = undefined;
    try testing.expectEqual(42, try main.input.execute(&.{}, &.{}, &slots, 1));
    try testing.expectEqual(null, try s.next(worker.allocator()));
}

test "comptime imports retain discovery order across a failed transitive edit" {
    const root =
        \\test "root" {
        \\    const a = comptime @import("one.zig").read();
        \\    if (@import("two.zig").read() != a) return error.Wrong;
        \\}
    ;
    const one = "pub fn read() u8 { return @import(\"leaf.zig\").read(); } test \"one\" {}";
    const two = "pub fn read() u8 { return 42; } test \"two\" {}";
    const leaf = "pub fn read() u8 { return 42; } test \"leaf\" {}";
    var s = Session.init(gpa);
    defer s.deinit();
    for (0..3) |i| {
        _ = try s.requestTests("root.zig", &.{});
        try testing.expectEqualStrings("one.zig", (try s.supply(root)).?);
        try testing.expectEqualStrings("two.zig", (try s.supply(one)).?);
        try testing.expectEqualStrings("leaf.zig", (try s.supply(two)).?);
        if (i == 1) {
            try testing.expectEqualStrings("compiler:test_runner.zig", (try s.supply("pub fn read() u8 { return @import(\"root\").missing(); }")).?);
            try testing.expectError(error.UnknownFunction, s.supply(""));
            try testing.expectEqualStrings("leaf.zig", s.diagnostic.?.file);
            try testing.expectEqualStrings("missing", s.diagnostic.?.reason.lookup.name);
            continue;
        }
        try testing.expectEqual(null, try s.supply(leaf));
        try testing.expectEqual(null, s.diagnostic);
        try s.generate();
        gpa.free(try s.finish());
        const selected = s.committed.?.tests.?;
        const names = [_][]const u8{ "root.test.root", "one.test.one", "leaf.test.leaf", "two.test.two" };
        try testing.expectEqual(names.len, selected.len);
        for (names, selected) |name, actual| try testing.expectEqualStrings(name, actual.name);
        try testing.expectEqual(@as(usize, if (i == 0) 0 else 4), s.committed.?.reused);
    }
}

test "runtime return projects a nested literal from a typed file constant" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Model = struct { x: u8, y: u8 };
        \\const Entry = struct { model: Model, name: []const u8 };
        \\const entry: Entry = .{ .model = .{ .x = 29, .y = 13 }, .name = "hi" };
        \\fn read() error{Bad}!Model { return entry.model; }
        \\export fn start() u8 {
        \\    const m = read() catch unreachable;
        \\    return m.x - m.y;
        \\}
    , "start", 16);
}

test "a by-value table owns its array but borrows the incoming row strings" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { name: []const u8 };
        \\const Table = struct {
        \\    values: [2]Row,
        \\    fn get(t: Table, i: usize) Row { return t.values[i]; }
        \\};
        \\const table: Table = .{ .values = .{ .{ .name = "ab" }, .{ .name = "bz" } } };
        \\export fn start() u8 {
        \\    const m = comptime table.get(1);
        \\    return m.name[1];
        \\}
    , "start", 'z');
}

test "an explicit comptime call returns present and null string fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { name: ?[]const u8 };
        \\fn get(i: usize) Row { return .{ .name = if (i == 0) null else "bz" }; }
        \\export fn start() u8 {
        \\    const m = comptime get(1);
        \\    const a = comptime get(0);
        \\    if (a.name != null) return 0;
        \\    return m.name.?[1];
        \\}
    , "start", 'z');
}

test "a nested file constant projects packed fields and their defaults" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = packed struct { a: bool = false, b: bool = false };
        \\const Entry = struct { meta: struct { flags: Flags, other: Flags = .{} }, desc: []const u8 };
        \\const entry: Entry = .{ .meta = .{ .flags = .{ .b = true } }, .desc = "hi" };
        \\fn read(f: Flags) u8 { return if (f.b and !f.a) 42 else 0; }
        \\export fn start() u8 {
        \\    if (read(entry.meta.other) != 0) return 1;
        \\    return read(entry.meta.flags);
        \\}
    , "start", 42);
}

test "an immutable record array accepts explicit comptime calls as elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { v: u8 };
        \\fn get(i: u8) Row { return .{ .v = i }; }
        \\fn list() []const Row { return &.{ comptime get(17), comptime get(42) }; }
        \\fn other() []const Row {
        \\    const all: [2]Row = .{ comptime get(1), comptime get(2) };
        \\    return all[1..];
        \\}
        \\export fn start() u8 {
        \\    const rows = list();
        \\    const tail = other();
        \\    if (list()[0].v != 17 or tail.len != 1 or tail[0].v != 2) return 0;
        \\    if (rows.len != 2 or rows[0].v != 17) return 0;
        \\    return rows[1].v;
        \\}
    , "start", 42);
}

test "a returned array of named method results keeps its strings across calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { v: u8, name: []const u8 };
        \\const Table = struct {
        \\    rows: [2]Row,
        \\    fn get(t: Table, i: usize) Row { return t.rows[i]; }
        \\};
        \\const table: Table = .{ .rows = .{ .{ .v = 17, .name = "ab" }, .{ .v = 42, .name = "xy" } } };
        \\const x: Row = table.get(0);
        \\const y: Row = table.get(1);
        \\fn list() []const Row { return &.{ x, y }; }
        \\fn other() []const Row { return &.{ y, x }; }
        \\export fn start() u8 {
        \\    const r = list();
        \\    if (other()[1].v != 17 or r[0].name[1] != 'b' or r[1].name[1] != 'y') return 0;
        \\    return r[1].v;
        \\}
    , "start", 42);
}

test "a factory constant builds a map from a table of tagged unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn eql(a: []const u8, b: []const u8) bool {
        \\    return a.len == b.len and (a.len == 0 or a[0] == b[0]);
        \\}
        \\fn Map(comptime V: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        keys: [*]const []const u8,
        \\        values: [*]const V,
        \\        len: usize,
        \\        inline fn init(comptime rows: anytype) Self {
        \\            comptime {
        \\                var keys: [rows.len][]const u8 = undefined;
        \\                var vals: [rows.len]V = undefined;
        \\                for (rows, 0..) |row, i| {
        \\                    keys[i] = row.@"0";
        \\                    vals[i] = row.@"1";
        \\                }
        \\                const final_keys = keys;
        \\                const final_vals = vals;
        \\                return .{ .keys = &final_keys, .values = &final_vals, .len = rows.len };
        \\            }
        \\        }
        \\        fn get(m: Self, key: []const u8) ?V {
        \\            for (m.keys[0..m.len], 0..) |k, i| if (eql(k, key)) return m.values[i];
        \\            return null;
        \\        }
        \\    };
        \\}
        \\fn Strings(comptime T: type, comptime ce: bool) type {
        \\    return struct {
        \\        const special: @typeInfo(T).@"union".tag_type.? = if (@hasField(T, "custom")) T.custom else T.unknown;
        \\        const special_name: []const u8 = if (@hasField(T, "custom")) "custom" else "unknown";
        \\        const kvs = build: {
        \\            const KV = struct { []const u8, T };
        \\            const names = @typeInfo(T).@"union".field_names;
        \\            var a: [names.len - 1]KV = undefined;
        \\            for (names[0 .. names.len - 1], &a) |n, *kv| {
        \\                if (ce and eql(n, "empty")) { kv.* = .{ "", T.empty }; } else { kv.* = .{ n, @field(T, n) }; }
        \\            }
        \\            break :build a;
        \\        };
        \\        const map: Map(T) = .init(kvs);
        \\        pub fn parse(s: []const u8) T {
        \\            return map.get(s) orelse return @unionInit(T, special_name, s);
        \\        }
        \\        pub fn str(a: T) []const u8 {
        \\            return switch (a) { inline else => |v, t| if (@TypeOf(v) == void) @tagName(t) else v };
        \\        }
        \\    };
        \\}
        \\const U = union(enum) { foo, bar, custom: []const u8, pub const parse = Strings(@This(), false).parse; pub const str = Strings(@This(), false).str; };
        \\const W = union(enum) { empty, bar, unknown: []const u8, pub const parse = Strings(@This(), true).parse; };
        \\fn gen(comptime T: type, s: []const u8) T { return T.parse(s); }
        \\noinline fn go(s: []const u8) U { return gen(U, s); }
        \\export fn start() u8 {
        \\    if (go("bar") != .bar or !eql(go("zz").custom, "zz")) return 1;
        \\    return if (gen(W, "") == .empty and eql(go("foo").str(), "foo")) 42 else 2;
        \\}
    , "start", 42);
}

test "a computed table keeps union payloads and their strings" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn eql(a: []const u8, b: []const u8) bool {
        \\    return a.len == b.len and (a.len == 0 or a[0] == b[0]);
        \\}
        \\fn Map(comptime V: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        keys: [*]const []const u8,
        \\        values: [*]const V,
        \\        len: usize,
        \\        inline fn init(comptime rows: anytype) Self {
        \\            comptime {
        \\                var keys: [rows.len][]const u8 = undefined;
        \\                var vals: [rows.len]V = undefined;
        \\                for (rows, 0..) |row, i| {
        \\                    keys[i] = row.@"0";
        \\                    vals[i] = row.@"1";
        \\                }
        \\                const final_keys = keys;
        \\                const final_vals = vals;
        \\                return .{ .keys = &final_keys, .values = &final_vals, .len = rows.len };
        \\            }
        \\        }
        \\        fn get(m: Self, key: []const u8) ?V {
        \\            for (m.keys[0..m.len], 0..) |k, i| if (eql(k, key)) return m.values[i];
        \\            return null;
        \\        }
        \\    };
        \\}
        \\const T = union(enum) { foo: u32, bar, custom: []const u8 };
        \\const kvs = build: {
        \\    const KV = struct { []const u8, T };
        \\    var a: [3]KV = undefined;
        \\    a[0] = .{ "foo", .{ .foo = 7 } };
        \\    a[1] = .{ "ba", .bar };
        \\    a[2] = .{ "c", .{ .custom = "hello" } };
        \\    break :build a;
        \\};
        \\const map: Map(T) = .init(kvs);
        \\noinline fn go(s: []const u8) T { return map.get(s) orelse return .{ .custom = s }; }
        \\export fn start() u8 {
        \\    if (go("foo").foo != 7 or go("ba") != .bar) return 1;
        \\    return if (go("c").custom[1] == 'e' and kvs[2][1].custom.len == 5) 42 else 2;
        \\}
    , "start", 42);
}

test "comptime builtin copies do not spend the branch quota" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn h(s: []const u8) u64 {
        \\    return @call(.always_inline, g, .{ s, 9 });
        \\}
        \\fn g(s: []const u8, seed: u64) u64 {
        \\    var r = seed;
        \\    const rest = s.len & 7;
        \\    if (rest > 0) {
        \\        var k: u64 = 0;
        \\        @memcpy(@as([*]u8, @ptrCast(&k))[0..rest], s[0..]);
        \\        r ^= k;
        \\        r *%= 0x9e37;
        \\    }
        \\    return r;
        \\}
        \\const t = blk: {
        \\    var x: [255]u8 = undefined;
        \\    for (&x, 0..) |*p, i| p.* = @truncate(h(&.{ i, i, i }) | 1);
        \\    break :blk x;
        \\};
        \\export fn start() u8 {
        \\    var n: u8 = 5;
        \\    _ = &n;
        \\    const a: u64 = n;
        \\    if (t[n] != @as(u8, @truncate(((9 ^ (a | a << 8 | a << 16)) *% 0x9e37) | 1))) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "an inline row names the field behind a runtime branch through edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { a: u32 = 1, b: u32 = 2 };
        \\const names = [_]struct { name: []const u8, field: []const u8 }{ .{ .name = "x", .field = "a" }, .{ .name = "yy", .field = "b" } };
        \\fn set(s: *S, n: usize, v: u32) bool {
        \\    inline for (names) |x| {
        \\        if (n == x.name.len) {
        \\            @field(s, x.field) = v;
        \\            return true;
        \\        }
        \\    }
        \\    return false;
        \\}
        \\export fn start() u8 {
        \\    var s: S = .{};
        \\    if (!set(&s, 2, 40)) return 1;
        \\    if (set(&s, 3, 9)) return 2;
        \\    return @intCast(s.a + s.b + 2);
        \\}
    , "start", 43);
    try tests.checkSource(&s,
        \\const S = struct { a: u32 = 1, b: u32 = 2 };
        \\const names = [_]struct { name: []const u8, field: []const u8 }{ .{ .name = "x", .field = "b" }, .{ .name = "yy", .field = "a" } };
        \\fn set(s: *S, n: usize, v: u32) bool {
        \\    inline for (names) |x| {
        \\        if (n == x.name.len) {
        \\            @field(s, x.field) = v;
        \\            return true;
        \\        }
        \\    }
        \\    return false;
        \\}
        \\export fn start() u8 {
        \\    var s: S = .{};
        \\    if (!set(&s, 2, 40)) return 1;
        \\    if (set(&s, 3, 9)) return 2;
        \\    return @intCast(s.a + s.b + 0);
        \\}
    , "start", 42);
}
