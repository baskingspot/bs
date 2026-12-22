const std = @import("std");
const testing = std.testing;

const Branches = @import("comptime_budget").Branches;
const ir = @import("ir");
const memory = @import("memory");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "a switch expression runs calls only on the selected returning edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn tick(p: *u8, n: u8) void { p.* += n; }
        \\fn pick(p: *u8, n: u8) error{Bad}!u8 {
        \\    return switch (n) {
        \\        0 => n,
        \\        1 => { tick(p, 3); return 9; },
        \\        else => { tick(p, 11); return error.Bad; },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var count: u8 = 0;
        \\    if ((pick(&count, 0) catch 1) != 0 or count != 0) return 1;
        \\    if ((pick(&count, 1) catch 1) != 9 or count != 3) return 2;
        \\    return pick(&count, 2) catch count;
        \\}
    , "start", 14);
}

test "switch redispatch joins a fallible slice and a shorter array pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Rule = union(enum) { again, first, last };
        \\fn get(i: u8) ![]const u8 {
        \\    if (i == 0) return error.Oops;
        \\    return "abc";
        \\}
        \\fn read(r: Rule, i: u8) !usize {
        \\    const x = loop: switch (r) {
        \\        .again => continue :loop .first,
        \\        .first => try get(i),
        \\        .last => { break :loop "abcd"[1..3]; },
        \\    };
        \\    return x.len;
        \\}
        \\export fn start() usize {
        \\    if ((read(.again, 1) catch 0) != 3 or (read(.last, 1) catch 0) != 2) return 1;
        \\    return read(.first, 0) catch 42;
        \\}
    , "start", 42);
}

test "inline switch concatenates each captured tag name into a slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum { a, banana };
        \\fn read(t: Tag) []const u8 {
        \\    return switch (t) { inline else => |tag| "prefix:" ++ @tagName(tag) ++ "!" };
        \\}
        \\export fn start() usize {
        \\    const x = read(.banana);
        \\    if (read(.a).len != 9 or x[7] != 'b' or x[13] != '!') return 1;
        \\    return x.len;
        \\}
    , "start", 14);
}

test "switch redispatch preserves the presence byte of an optional union payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(b: bool, idx: u32) u32 {
        \\    var state: union(enum) { button, rest: ?u32 } = if (b) .button else .{ .rest = null };
        \\    if (idx != 0) state = .{ .rest = idx };
        \\    return sw: switch (state) {
        \\        .button => continue :sw .{ .rest = 1 },
        \\        .rest => |opt| opt orelse 2,
        \\    };
        \\}
        \\export fn start() u32 {
        \\    if (check(true, 0) != 1 or check(false, 0) != 2) return 0;
        \\    return check(true, 42);
        \\}
    , "start", 42);
}

test "a union prong can call with its capture before breaking to the enclosing result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var seen: u8 = 0;
        \\fn note(n: u16) void { seen += @intCast(n); }
        \\const U = union(enum) { x: u8, z, y: u16 };
        \\fn choose(b: u8) u8 {
        \\    const u: U = if (b == 0) .{ .x = 40 } else .{ .y = 5 };
        \\    const result: U = outer: {
        \\        if (b == 2) { seen += 1; break :outer null; }
        \\        break :outer switch (u) {
        \\            .y => |n| { note(n); break :outer null; },
        \\            else => u,
        \\        };
        \\    } orelse return 1;
        \\    return result.x;
        \\}
        \\export fn start() u8 { return choose(0) + choose(1) + choose(2) + seen; }
    , "start", 48);
}

test "terminal switches join only breaks that reach the guarded value block" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { some: i16, none };
        \\fn parse(n: u8) Value { if (n == 0) return .none; return .{ .some = -@as(i16, n) }; }
        \\const Big = union(enum) { some: i64, none };
        \\fn parseBig(n: u8) Big { if (n == 0) return .none; return .{ .some = n }; }
        \\inline fn pick(a: bool, n: u8) ?u8 {
        \\    const v = blk: {
        \\        if (a) {
        \\            switch (parse(n)) { .some => |x| break :blk x, else => return null }
        \\        }
        \\        switch (parseBig(n)) { .some => |x| break :blk x + 10, else => return null }
        \\    };
        \\    return @intCast(@abs(v) + 1);
        \\}
        \\noinline fn run(a: bool, n: u8) u8 { return pick(a, n) orelse 1; }
        \\export fn start() u8 { return run(true, 8) + run(false, 20) + run(true, 0) + run(false, 0); }
    , "start", 42);
}

test "a slice field switch returns null before the join and runs cleanup once" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { value: []const u8 };
        \\fn tick(n: *u8) void { n.* += 1; }
        \\noinline fn join(n: u8) error{Bad}![]const u8 {
        \\    if (n == 2) return error.Bad;
        \\    return "hello";
        \\}
        \\noinline fn choose(n: u8, count: *u8) error{Bad}!?Row {
        \\    defer tick(count);
        \\    return .{ .value = switch (n) { 0 => return null, 1 => "hi", else => try join(n) } };
        \\}
        \\fn run(n: u8, count: *u8) u8 {
        \\    const row = (choose(n, count) catch return 3) orelse return 4;
        \\    return @intCast(row.value.len);
        \\}
        \\export fn start() u8 {
        \\    var count: u8 = 0;
        \\    const sum = run(0, &count) + run(1, &count) + run(2, &count) + run(3, &count);
        \\    return sum + count * 7;
        \\}
    , "start", 42);
}

test "switch joins optional union fields without reading a null payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn read(row: api.Row) u8 {
        \\    const payload: ?api.Value = switch (row.kind) {
        \\        .a => |a| a.payload,
        \\        .b => |b| b.payload,
        \\        else => return 1,
        \\    };
        \\    const p = payload orelse return 2;
        \\    return p.n;
        \\}
        \\export fn start() u8 {
        \\    return read(.{ .kind = .{ .a = .{ .payload = .{ .n = 39 } } } }) +
        \\        read(.{ .kind = .{ .b = .{ .payload = null } } }) + read(.{ .kind = .other });
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\pub const Value = union(enum) { n: u8, other: void };
        \\const A = struct { payload: ?Value };
        \\const B = struct { payload: ?Value };
        \\pub const Kind = union(enum) { a: A, b: B, other: void };
        \\pub const Row = struct { kind: Kind };
        },
    }, "start", 42);
}

test "a dereferenced union switch joins fallible pointer captures and excludes a trap" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = struct { n: u32 };
        \\const B = struct { m: u32 };
        \\const U = union(enum) { a: A, b: B, c };
        \\fn read(x: anytype) error{Bad}!u32 { return if (@TypeOf(x) == *A) x.n else x.m; }
        \\fn use(u: *U) error{Bad}!u32 {
        \\    const n = switch (u.*) {
        \\        .a => |*s| try read(s),
        \\        .b => |*f| try read(f),
        \\        .c => unreachable,
        \\    };
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    var a = U{ .a = .{ .n = 17 } };
        \\    var b = U{ .b = .{ .m = 25 } };
        \\    return @intCast((use(&a) catch return 1) + (use(&b) catch return 2));
        \\}
    , "start", 42);
}

test "indexed union assignment supplies the type of both conditional tags" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a, b, n: u32 };
        \\fn code(flag: bool, i: usize) u8 {
        \\    var a: [2]U = undefined;
        \\    a[i] = if (flag) .a else .b;
        \\    return switch (a[i]) { .a => 17, .b => 25, .n => 0 };
        \\}
        \\export fn start() u8 { return code(true, 1) + code(false, 0); }
    , "start", 42);
}

test "an imported anonymous union payload calls its own file's default" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("rule.zig");
        \\fn limit() u8 { return 7; }
        \\fn read(i: api.Item) u8 { return i.rule.get(); }
        \\export fn start() u8 { return read(.{ .rule = .{ .small = .{} } }); }
        },
        .{ .path = "rule.zig", .bytes =
        \\fn limit() u8 { return 42; }
        \\pub const Rule = union(enum) {
        \\    small: struct { max: u8 = limit() },
        \\    none,
        \\    pub fn get(r: Rule) u8 { return switch (r) { .small => |s| s.max, .none => 0 }; }
        \\};
        \\pub const Item = struct { rule: Rule };
        },
    }, "start", 42);
}

test "a nested reflected switch resolves its grouped prong in the inner switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn name(comptime T: type) [:0]const u8 {
        \\    return switch (@typeInfo(T)) {
        \\        .pointer => |p| switch (p.size) {
        \\            .slice, .many => if (p.child == u8) "string" else comptime unreachable,
        \\            else => "single",
        \\        },
        \\        else => "value",
        \\    };
        \\}
        \\export fn start() u8 { return if (name([]const u8)[1] == 't') 42 else 1; }
    , "start", 42);
}

test "a nested union copies a dereferenced record payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Loc = struct { start: u32, end: u32 };
        \\const Entry = struct { tag: union(enum) { dup: Loc, other: void } };
        \\fn read(e: Entry) u32 { return e.tag.dup.end; }
        \\fn run(p: *const Loc) u32 { return read(.{ .tag = .{ .dup = p.* } }); }
        \\export fn start() u32 { return run(&.{ .start = 4, .end = 42 }); }
    , "start", 42);
}

test "union callback resolves an outer optional record through an inline constructor" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Rule = union(enum) {
        \\    none,
        \\    pub const Reject = struct { n: u8 };
        \\    pub const List = struct {
        \\        extra: Extra,
        \\        inline fn init(extra: Extra) @This() { return .{ .extra = extra }; }
        \\        pub const Extra = union(enum) { none, custom: *const fn ([]const u8) ?Reject };
        \\    };
        \\};
        \\fn check(v: []const u8) ?Rule.Reject { return if (v.len == 0) null else .{ .n = 42 }; }
        \\fn pick(list: Rule.List) u8 {
        \\    switch (list.extra) {
        \\        .none => return 0,
        \\        .custom => |f| { const r = f("a") orelse return 0; return r.n; },
        \\    }
        \\}
        \\export fn start() u8 { return pick(.init(.{ .custom = check })) + pick(.init(.none)); }
    , "start", 42);
}

test "a tagged field captures its function pointer with the declared signature" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { content: union(enum) { simple, custom: *const fn (u8) u8 } };
        \\fn get(n: u8) u8 { return n + 1; }
        \\fn pick(i: Item) u8 {
        \\    return switch (i.content) { .simple => 0, .custom => |f| f(41) };
        \\}
        \\export fn start() u8 { return pick(.{ .content = .{ .custom = get } }); }
    , "start", 42);
}

test "labeled switch breaks carry arrays of sentinel slices across runtime branches" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const builtin = @import("builtin");
        \\fn maybe(other: [:0]const u8) ![:0]const u8 {
        \\    if (other.len == 0) return error.Empty;
        \\    return other;
        \\}
        \\inline fn run(flag: bool, other: [:0]const u8) !u8 {
        \\    var value: ?[:0]const u8 = null;
        \\    const argv = switch (builtin.os.tag) {
        \\        .linux, .macos => blk: {
        \\            if (flag) {
        \\                break :blk [_][:0]const u8{ "a", "bc" };
        \\            } else {
        \\                value = try maybe(other);
        \\                break :blk [_][:0]const u8{ "a", value.? };
        \\            }
        \\        },
        \\        else => return 1,
        \\    };
        \\    return @intCast(argv[1].len);
        \\}
        \\fn live(flag: bool, other: [:0]const u8) u8 { return run(flag, other) catch 7; }
        \\export fn start() u8 { return live(true, "x") * 15 + live(false, "hello") + live(false, ""); }
    , "start", 42);
}

test "a mutable record receives the selected labeled switch break" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { n: u8 };
        \\const Tag = enum { first, second, third };
        \\fn read(tag: Tag) u8 {
        \\    var v: S = node: switch (tag) {
        \\        .first => continue :node .second,
        \\        .third => break :node .{ .n = 10 },
        \\        .second => break :node .{ .n = 40 },
        \\    };
        \\    v.n += 2;
        \\    return v.n;
        \\}
        \\export fn start() u8 { return if (read(.third) == 12) read(.first) else 0; }
    , "start", 42);
}

test "inline prongs capture the declared tag of a stored optional union payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Make(comptime T: type) type {
        \\    const E = @Enum(u1, .exhaustive, &.{"a", "b"}, &.{0, 1});
        \\    const U = @Union(.auto, E, &.{"a", "b"}, &.{T, u8}, &.{.{}, .{}});
        \\    return struct { x: ?U };
        \\}
        \\noinline fn pick(flag: bool) u8 {
        \\    var x: @FieldType(Make(u8), "x") = null;
        \\    if (flag) x = .{ .a = 19 } else x = .{ .b = 20 };
        \\    if (x) |v| {
        \\        switch (v) {
        \\            inline else => |value, tag| { return value + (if (tag == .a) @as(u8, 1) else 2); },
        \\        }
        \\    } else return 0;
        \\}
        \\export fn start() u8 { return if (pick(true) == 20 and pick(false) == 22) 42 else 0; }
    , "start", 42);
}

test "returned switch borrows an array in a record's union field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { empty: void, data: []const u8, a: [2]u8, b: [2]u8 };
        \\const R = struct { u: U };
        \\fn bytes(r: *const R) []const u8 {
        \\    return switch (r.u) { .empty => @as([]const u8, &.{}), .data => |d| d, .a, .b => |*p| p };
        \\}
        \\export fn start() u8 {
        \\    const r = R{ .u = .{ .b = .{ 9, 42 } } };
        \\    const empty = R{ .u = .empty };
        \\    if (bytes(&empty).len != 0) return 1;
        \\    return bytes(&r)[1];
        \\}
    , "start", 42);
}

test "switch in a condition can break the loop before its tail" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn score(input: []const u8) u8 {
        \\    var n: u8 = 0;
        \\    for (input) |c| {
        \\        if (switch (c) { 0 => break, '!' => true, else => false }) n += 40;
        \\        n += 1;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return score("a!\x00!"); }
    , "start", 42);
}

test "switch breaks to an inferred slice label or returns an error" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Id = enum { close, sep, other };
        \\fn parse(id: Id, name: []const u8) ![]const u8 {
        \\    const url = blk: {
        \\        const tok = id;
        \\        switch (tok) {
        \\            .close => break :blk name,
        \\            .sep => {
        \\                const i: usize = 1;
        \\                break :blk name[i..];
        \\            },
        \\            else => return error.Invalid,
        \\        }
        \\    };
        \\    return url;
        \\}
        \\export fn start() u8 { return (parse(.sep, "a*") catch return 1)[0]; }
    , "start", 42);
}

test "return switch prong ends in two explicit conditional returns" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn parse(c: u8) ?u8 {
        \\    return switch (c) {
        \\        '0'...'7' => {
        \\            if (c <= '3') { return 10; } else { return 20; }
        \\        },
        \\        else => null,
        \\    };
        \\}
        \\export fn start() u8 { return parse('3').? + parse('4').? + (parse('8') orelse 12); }
    , "start", 42);
}

test "a switch initializer guards its values with an error return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { a, b, c };
        \\fn pick(k: Kind) !u8 {
        \\    const n: u8 = switch (k) {
        \\        .a => 5,
        \\        .b => 17,
        \\        else => return error.Unknown,
        \\    };
        \\    return n + 1;
        \\}
        \\export fn start() u8 {
        \\    const a = pick(.b) catch return 1;
        \\    const b = pick(.c) catch 23;
        \\    return a + b;
        \\}
    , "start", 41);
}

test "runtime membership predicates expand across label edits but respect noinline" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "3...7", "4...6", "4...6" }, .{ "", "", "noinline " }, .{ 6, 0, 0 }) |range, modifier, expected| {
        const source = modifier ++ "fn member(x: u8) bool { return switch (x) { " ++ range ++ " => true, else => false }; }\n" ++
            \\fn bit(x: u8) u8 { return @intFromBool(member(x)); }
            \\export fn start() u8 { return bit(2) | bit(3) << 1 | bit(7) << 2 | bit(8) << 3; }
        ;
        try tests.checkSource(&s, source, "start", expected);
        try testing.expectEqual(modifier.len != 0, s.committed.?.units.contains("root.zig:member"));
    }
}

test "unary bit transforms follow nested predicate edits and respect noinline" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "12...15", "14...16", "14...16" }, .{ "", "", "noinline " }, .{ 4, 3, 3 }) |range, modifier, expected| {
        const source = "fn flag(x: u8) bool { return switch (x) { " ++ range ++ " => true, else => false }; }\n" ++ modifier ++
            \\fn toggle(x: u8) u8 {
            \\    const mask = @as(u8, @intFromBool(flag(x))) << 7;
            \\    return x ^ mask;
            \\}
            \\export fn start() u8 {
            \\    var changed: u8 = 0;
            \\    for (11..18) |i| {
            \\        const x: u8 = @intCast(i);
            \\        const y = toggle(x);
            \\        if (y != x) {
            \\            if (y != i + 128) return 255;
            \\            changed += 1;
            \\        }
            \\    }
            \\    return changed;
            \\}
        ;
        try tests.checkSource(&s, source, "start", expected);
        try testing.expectEqual(modifier.len != 0, s.committed.?.units.contains("root.zig:toggle"));
    }
}

test "anonymous union results select payloads in the declaring method's scope" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Impl = struct {
        \\    const enabled = true;
        \\    fn choose(flag: bool) union(enum) {
        \\        raw,
        \\        yes: if (enabled) void else noreturn,
        \\        no: if (enabled) noreturn else void,
        \\    } {
        \\        if (flag) return .raw;
        \\        return if (enabled) .yes else .no;
        \\    }
        \\    fn use(flag: bool) u8 {
        \\        switch (choose(flag)) {
        \\            .raw => return 12,
        \\            .yes => return 25,
        \\            .no => @compileError("inactive"),
        \\        }
        \\    }
        \\};
        \\export fn start() u8 { return Impl.use(false) + Impl.use(true); }
    , "start", 37);
}

test "a switch initializes an optional slice field from null or a payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = union(enum) { none, bytes: []const u8 };
        \\const D = struct { v: ?[]const u8 };
        \\fn read(k: Tag) u8 {
        \\    var d: D = undefined;
        \\    d = .{ .v = switch (k) { else => null, .bytes => |v| v } };
        \\    return if (d.v) |v| v[0] else 2;
        \\}
        \\export fn start() u8 { return read(.{ .bytes = "(" }) + read(.none); }
    , "start", 42);
}

test "a slice argument switches on a large tagged field with an else capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\const Kind = union(enum) {
        \\    a0,a1,a2,a3,a4,a5,a6,a7,a8,a9, b0,b1,b2,b3,b4,b5,b6,b7,b8,b9,
        \\    c0,c1,c2,c3,c4,c5,c6,c7,c8,c9, d0,d1,d2,d3,d4,d5,d6,d7,d8,d9,
        \\    e0,e1,e2,e3,e4,e5,e6,e7,e8,e9, f0,f1,f2,f3,f4,f5,f6,f7,f8,f9,
        \\    g0,g1,g2,html,custom: []const u8,
        \\};
        \\const Doc = struct { kind: Kind };
        \\fn size(bytes: []const u8) u8 { return @intCast(bytes.len); }
        \\fn read(d: Doc) u8 {
        \\    return size(switch (d.kind) {
        \\        else => |tag| @tagName(tag),
        \\        .custom => |cv| cv,
        \\    });
        \\}
        \\export fn start() u8 { return read(.{.kind = .html}) * 10 + read(.{.kind = .{.custom = "ab"}}); }
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "type switches distinguish nested slices from flat slices and scalars" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(comptime T: type, val: T) u8 {
        \\    switch (@TypeOf(val)) {
        \\        [][]const u8 => return 1,
        \\        []const []const u8 => return 7,
        \\        []const u8 => return 11,
        \\        else => return 24,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    return pick([]const []const u8, &.{"hi"}) + pick([]const u8, "hi") + pick(bool, true);
        \\}
    , "start", 42);
}

test "a nested union payload uses a sibling alias of a declared union argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Payload = union(enum) { a: u32, b: u8 };
        \\fn Message(comptime T: type) type {
        \\    return struct {
        \\        const Request = struct { const Params = T; };
        \\        const State = union(enum) { req: Request.Params, unknown };
        \\        fn testState() u8 {
        \\            var state: State = .unknown;
        \\            state = .{ .req = .{ .b = 42 } };
        \\            return state.req.b;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Message(Payload).testState(); }
    , "start", 42);
}

test "type switch labels call a qualified factory with distinct captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Lib = struct {
        \\    pub fn Box(comptime T: type) type { return struct { value: T }; }
        \\};
        \\fn pick(comptime T: type) u8 {
        \\    return switch (T) { Lib.Box(u32) => 30, Lib.Box(u8) => 12, else => 1 };
        \\}
        \\export fn start() u8 { return pick(Lib.Box(u32)) + pick(Lib.Box(u8)); }
    , "start", 42);
}

test "returning a void union switch runs captured effects and propagates errors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { a: u8, b: u8 };
        \\const Choice = union(enum) { one: u8, two: Pair, other: Pair };
        \\fn add(n: *u8, v: u8) error{Bad}!void {
        \\    if (v == 0) return error.Bad;
        \\    n.* += v;
        \\}
        \\fn apply(n: *u8, c: Choice) error{Bad}!void {
        \\    var copy = c;
        \\    _ = &copy;
        \\    return switch (copy) {
        \\        .one => |v| try add(n, v),
        \\        .two, .other => |p| {
        \\            try add(n, p.a);
        \\            try add(n, p.b);
        \\        },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    apply(&n, .{ .one = 2 }) catch return 1;
        \\    apply(&n, .{ .two = .{ .a = 7, .b = 13 } }) catch return 2;
        \\    apply(&n, .{ .other = .{ .a = 20, .b = 0 } }) catch return n;
        \\    return 3;
        \\}
    , "start", 42);
}

test "a returned tagged switch runs a prong defer before the shared defer only on its own edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: u8 };
        \\const R = struct { x: u8 };
        \\fn carry(u: U) !U { return u; }
        \\fn get(u: U, p: *u8) !R {
        \\    errdefer p.* = 0;
        \\    defer p.* = p.* * 10 + 2;
        \\    return switch (try carry(u)) {
        \\        .a => |x| blk: { defer p.* = p.* * 10 + 1; break :blk .{ .x = x }; },
        \\        .b => |x| .{ .x = x },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    const x = get(.{ .a = 20 }, &n) catch return 1;
        \\    var m: u8 = 0;
        \\    const y = get(.{ .b = 9 }, &m) catch return 2;
        \\    return x.x + n + y.x + m;
        \\}
    , "start", 43);
}

test "an inline tagged switch joins a failed try inside its own prong" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: u8 };
        \\fn check(n: u8) !u8 { if (n == 4) return error.Bad; return n; }
        \\fn carry(u: U) !U { return u; }
        \\inline fn get(u: U) !U {
        \\    return switch (try carry(u)) {
        \\        .a => |x| blk: { break :blk .{ .a = try check(x) }; },
        \\        .b => |x| .{ .b = x },
        \\    };
        \\}
        \\fn run(u: U) u8 {
        \\    const v = get(u) catch return 11;
        \\    return switch (v) { .a => |x| x, .b => |x| x };
        \\}
        \\export fn start() u8 { return run(.{ .a = 4 }) + run(.{ .b = 20 }) + run(.{ .a = 12 }); }
    , "start", 43);
}

test "a union switch can break to the returned block and run its defer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b, c, d: u8 };
        \\var n: u8 = 0;
        \\noinline fn get() U { return .{ .d = 38 }; }
        \\noinline fn check(x: u8) anyerror!u8 { if (x > 30) return error.Bad; return x; }
        \\fn f(k: bool) u8 {
        \\    defer n += 1;
        \\    return switch (k) {
        \\        true => blk: {
        \\            const v: u8 = switch (get()) {
        \\                .a => |x| inner: {
        \\                    if (x > 30) { n += 2; break :inner 40; }
        \\                    break :inner x;
        \\                },
        \\                .b => { break :blk 43; },
        \\                .c => { break :blk 31; },
        \\                .d => |x| check(x) catch { n += 2; break :blk 37; },
        \\            };
        \\            break :blk v + 2;
        \\        },
        \\        false => 1,
        \\    };
        \\}
        \\export fn start() u8 { const x = f(true); return x + n; }
    , "start", 40);
}

test "a returned switch forwards fallible record pointers and errors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { n: u8 };
        \\const Kind = enum { a, b, c };
        \\fn get(x: *Node) anyerror!*Node { return x; }
        \\fn parse(k: Kind, x: *Node) anyerror!*Node {
        \\    return switch (k) {
        \\        .a => get(x),
        \\        .b => blk: { x.n += 1; break :blk get(x); },
        \\        .c => error.Bad,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var x = Node{ .n = 42 };
        \\    const r = parse(.b, &x) catch return 2;
        \\    _ = parse(.c, &x) catch |err| return if (err == error.Bad) r.n else 3;
        \\    return 4;
        \\}
    , "start", 43);
}

test "a type info switch only checks declarations on containers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime P: type) bool {
        \\    return switch (@typeInfo(P)) {
        \\        .@"struct", .@"enum", .@"union", .@"opaque" => @hasDecl(P, "inner_spec"),
        \\        else => false,
        \\    };
        \\}
        \\const Some = struct { pub const inner_spec = true; };
        \\const None = struct {};
        \\fn pick(comptime P: type) u8 {
        \\    if (check(P)) return P.inner_spec;
        \\    return 43;
        \\}
        \\export fn start() u8 {
        \\    if (!check(Some)) return 1;
        \\    if (check(None)) return 2;
        \\    if (check(u8)) return 3;
        \\    return comptime pick(u8);
        \\}
    , "start", 43);
}

test "computed tag labels use the union captured by each factory" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Tag(comptime T: type) type { return @typeInfo(T).@"union".tag_type.?; }
        \\fn Impl(comptime T: type) type {
        \\    return struct {
        \\        const tag: Tag(T) = if (@hasField(T, "custom")) T.custom else T.unknown;
        \\        fn read(v: T) u8 {
        \\            switch (v) { tag => |n| return n, else => return 1 }
        \\        }
        \\    };
        \\}
        \\const A = union(enum) { ok, custom: u8 };
        \\const B = union(enum) { unknown: u8, ok };
        \\export fn start() u8 {
        \\    return Impl(A).read(.{ .custom = 12 }) + Impl(B).read(.{ .unknown = 30 });
        \\}
    , "start", 42);
}

test "type switches distinguish optional unions from their payload and optional void" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = union(enum) { n: u8, no };
        \\fn read(v: ?R) u8 {
        \\    switch (@TypeOf(v)) {
        \\        void, ?void, R => return 3,
        \\        ?R => return 42,
        \\        else => return 1,
        \\    }
        \\}
        \\export fn start() u8 { return read(null); }
    , "start", 42);
}

test "a switch joins a record slice and a local written on one edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn pick(k: u8) u8 {
        \\    var count: u8 = 0;
        \\    const items: []const Item = switch (k) {
        \\        0 => &.{.{ .n = 12 }},
        \\        else => blk: {
        \\            count += 1;
        \\            break :blk &.{.{ .n = 3 }, .{ .n = k + 28 }};
        \\        },
        \\    };
        \\    return items[items.len - 1].n + count;
        \\}
        \\export fn start() u8 { return pick(0) + pick(1); }
    , "start", 42);
}

test "switch arms initialize slices of records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn pick(k: u8) u8 {
        \\    const items: []const Item = switch (k) {
        \\        0, 4 => &.{.{ .n = if (k == 0) 12 else 24 }},
        \\        1, 2 => (&[_]Item{.{ .n = 9 }, .{ .n = 30 }})[if (k == 1) 1 else 0..],
        \\        5, 6 => {
        \\            const v = k + 27;
        \\            switch (k) { 5 => return v, else => return 7 }
        \\        },
        \\        else => &.{.{ .n = 30 }, .{ .n = 9 }},
        \\    };
        \\    return items[0].n;
        \\}
        \\export fn start() u8 {
        \\    if (pick(2) != 9 or pick(3) != 30 or pick(4) != 24) return 1;
        \\    if (pick(5) != 32 or pick(6) != 7) return 2;
        \\    return pick(0) + pick(1);
        \\}
    , "start", 42);
}

test "a union field switch runs local bindings before a nested switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Choice = union(enum) { none, count: u8 };
        \\const Options = struct { choice: Choice };
        \\const Reader = struct {
        \\    pos: u8,
        \\    fn next(r: *Reader) u8 { r.pos += 1; return r.pos; }
        \\};
        \\fn value(o: Options) u8 { return switch (o.choice) { .none => 2, .count => |n| n }; }
        \\fn run(m: u8, n: u8) u8 {
        \\    return value(.{ .choice = switch (m) {
        \\        0 => .none,
        \\        else => blk: {
        \\            var r: Reader = .{ .pos = n };
        \\            const v = r.next();
        \\            break :blk switch (v) {
        \\                1 => .{ .count = 3 },
        \\                else => .{ .count = v },
        \\            };
        \\        },
        \\    } });
        \\}
        \\export fn start() u8 { return run(0, 255) + run(1, 0) + run(2, 36); }
    , "start", 42);
}

test "a trapping case contributes no value to a union field switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { invalid, skip, read };
        \\const Choice = union(enum) { none, count: u8 };
        \\const Options = struct { choice: Choice };
        \\fn value(o: Options) u8 { return switch (o.choice) { .none => 2, .count => |n| n }; }
        \\fn run(m: Mode, n: u8) u8 {
        \\    return value(.{ .choice = switch (m) {
        \\        .invalid => unreachable,
        \\        .skip => .none,
        \\        .read => .{ .count = n },
        \\    } });
        \\}
        \\export fn start() u8 { return run(.skip, 1) + run(.read, 40); }
    , "start", 42);
}

test "an optional enum field supplies the context for a tagged union switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Level = enum(u8) { info = 13, err = 29 };
        \\const Item = struct { tag: union(enum) { first, second: u8 } };
        \\const Report = struct { level: ?Level = null };
        \\fn write(out: *Report, item: Item) void {
        \\    out.* = .{ .level = switch (item.tag) { .first => .info, else => .err } };
        \\}
        \\export fn start() u8 {
        \\    var out: Report = .{};
        \\    write(&out, .{.tag=.first});
        \\    if (out.level != .info) return 1;
        \\    write(&out, .{.tag=.{.second=5}});
        \\    return if (out.level == .err) 42 else 2;
        \\}
    , "start", 42);
}

test "optional enum fallback breaks with a literal or returns from the function" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum { a, b };
        \\fn note(n: *u8) void { n.* += 1; }
        \\fn pick(v: ?E, use_default: bool, n: *u8) u8 {
        \\    const result = v orelse blk: {
        \\        if (use_default) break :blk .b;
        \\        note(n);
        \\        return 11;
        \\    };
        \\    return if (result == .a) 13 else 17;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    const sum = pick(.a, false, &n) + pick(null, true, &n) + pick(null, false, &n);
        \\    return sum + n;
        \\}
    , "start", 42);
}

test "a statement switch in an if prong can redispatch the enclosing switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = enum { enter, done };
        \\const Token = enum { field, stop };
        \\fn run(initial: State, t: Token, empty: bool) u8 {
        \\    var n: u8 = 0;
        \\    parse: switch (initial) {
        \\        .enter => if (empty) switch (t) {
        \\            .field => { n += 9; continue :parse .done; },
        \\            .stop => return 12,
        \\        } else return 21,
        \\        .done => return n,
        \\    }
        \\}
        \\export fn start() u8 { return run(.enter, .field, true) + run(.enter, .stop, true) + run(.enter, .field, false); }
    , "start", 42);
}

test "an inferred switch prong redispatches the outer switch instead of producing a value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = enum { enter, done };
        \\const Token = enum { eof, eod, field, other };
        \\fn run(t: Token, initial: State) u8 {
        \\    var n: u8 = 0;
        \\    parse: switch (initial) {
        \\        .enter => {
        \\            const field = switch (t) {
        \\                .eof, .eod => { n += 9; continue :parse .done; },
        \\                .field => true,
        \\                else => false,
        \\            };
        \\            return if (field) 12 else 21;
        \\        },
        \\        .done => return n,
        \\    }
        \\}
        \\export fn start() u8 { return run(.eof, .enter) + run(.field, .enter) + run(.other, .enter); }
    , "start", 42);
}

test "a guarded return in a redispatching switch exits the surrounding loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn go(n: u8) u8 {
        \\    var count = n;
        \\    var sum: u8 = 0;
        \\    var direction: enum { enter, leave } = .enter;
        \\    outer: while (count != 0) {
        \\        sw: switch (direction) {
        \\            .enter => { sum += 5; direction = .leave; continue :sw .leave; },
        \\            .leave => {
        \\                if (count == 1) return sum;
        \\                direction = .enter;
        \\                count -= 1;
        \\                continue :outer;
        \\            },
        \\        }
        \\    }
        \\    return 2;
        \\}
        \\export fn start() u8 { return go(0) + go(8); }
    , "start", 42);
}

test "type switches distinguish optional primitives from optional record slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: u8 };
        \\fn val(x: anytype) u8 {
        \\    switch (@TypeOf(x)) {
        \\        void, ?void => return 1,
        \\        ?u8 => return 2,
        \\        else => return 39,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    return val(@as(?[]const Row, null)) + val(@as(?void, null)) + val(@as(?u8, 0));
        \\}
    , "start", 42);
}

test "switch on a comptime enum literal selects a grouped label or else" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(comptime key: @EnumLiteral(), x: u8) u8 {
        \\    if (@import("builtin").mode == .debug) switch (key) {
        \\        .first, .@"two/three" => {},
        \\        else => return 1,
        \\    } else return 0;
        \\    return x;
        \\}
        \\export fn start() u8 { return pick(.@"two/three", 41) + pick(.other, 4); }
    , "start", 42);
}

test "nested switch prongs infer a destructured record and two flags" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\fn select(x: bool, y: bool, a: R, b: R) u8 {
        \\    const r, const p, const q = switch (x) {
        \\        false => .{ a, true, false },
        \\        true => switch (y) {
        \\            true => .{ b, false, false },
        \\            false => .{ a, true, true },
        \\        },
        \\    };
        \\    return r.n + @as(u8, @intFromBool(p)) + 2 * @as(u8, @intFromBool(q));
        \\}
        \\export fn start() u8 {
        \\    const a: R = .{ .n = 10 };
        \\    const b: R = .{ .n = 19 };
        \\    if (select(false, false, a, b) != 11 or select(true, true, a, b) != 19) return 0;
        \\    return select(true, false, a, b);
        \\}
    , "start", 13);
}

test "a by-value switch capture reads a nested tagged union from its declaring file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const types = @import("types.zig");
        \\const Entry = struct { value: types.Outer };
        \\fn read(e: Entry) u8 {
        \\    var result: u8 = 0;
        \\    switch (e.value) {
        \\        .none => {},
        \\        .inner => |it| result = it.value,
        \\    }
        \\    return result;
        \\}
        \\export fn start() u8 { return read(.{ .value = types.make(42) }); }
        },
        .{ .path = "types.zig", .bytes =
        \\pub const Outer = union(enum) { none, inner: Inner };
        \\pub const Inner = union(enum) { value: u8, other };
        \\pub fn make(n: u8) Outer { return .{ .inner = .{ .value = n } }; }
        },
    }, "start", 42);
}

test "orelse returns before replacing a local tagged union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { value: u8, none };
        \\fn get(n: u8) ?U { return if (n == 0) null else U{ .value = n }; }
        \\fn run(initial: U, n: u8) u8 {
        \\    var v = initial;
        \\    v = get(n) orelse return 2;
        \\    return v.value;
        \\}
        \\export fn start() u8 { return run(.none, 40) + run(.none, 0); }
    , "start", 42);
}

test "a loop replaces an inferred tagged union initialized by try" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { name: struct { str: []const u8 }, none };
        \\fn initial() !U { return .none; }
        \\fn run(xs: []const u8) !u8 {
        \\    var u = try initial();
        \\    for (xs) |x| {
        \\        if (x == 1) u = .{ .name = .{ .str = "*" } };
        \\    }
        \\    return if (u == .name) u.name.str[0] else 0;
        \\}
        \\export fn start() u8 {
        \\    if ((run("") catch return 1) != 0) return 2;
        \\    return run("\x00\x01\x00") catch 3;
        \\}
    , "start", 42);
}

test "a checked optional union result can replace the input field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u8, skip };
        \\const Row = struct { value: U };
        \\fn take(u: U) ?U { if (u == .skip) return null; return .{ .n = u.n + 2 }; }
        \\fn apply(o: *Row) void { o.value = take(o.value).?; }
        \\export fn start() u8 {
        \\    var o = Row{ .value = .{ .n = 40 } };
        \\    apply(&o);
        \\    return o.value.n;
        \\}
    , "start", 42);
}

test "a conditional union assignment evaluates try only on the selected arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u8, skip };
        \\const Row = struct { value: U };
        \\fn make(n: u8) error{Bad}!U { if (n == 0) return error.Bad; return .{ .n = n }; }
        \\fn apply(o: *Row, yes: bool, n: u8) error{Bad}!void {
        \\    const other: U = .{ .n = 12 };
        \\    o.value = if (yes) try make(n) else other;
        \\}
        \\export fn start() u8 {
        \\    var o = Row{ .value = .skip };
        \\    apply(&o, true, 30) catch return 1;
        \\    const n = o.value.n;
        \\    apply(&o, false, 0) catch return 2;
        \\    return n + o.value.n;
        \\}
    , "start", 42);
}

test "a local union snapshot copies its active record into a field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Payload = struct { text: []const u8 };
        \\const U = union(enum) { value: Payload, skip };
        \\const Row = struct { item: U };
        \\fn apply(o: *Row, text: []const u8) void {
        \\    const other: U = .{ .value = .{ .text = text } };
        \\    o.item = other;
        \\}
        \\export fn start() u8 {
        \\    var o = Row{ .item = .skip };
        \\    apply(&o, "a*");
        \\    return o.item.value.text[1];
        \\}
    , "start", 42);
}

test "a dereferenced union initializes a record argument field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u8, skip };
        \\const Row = struct { item: U };
        \\fn read(row: Row) u8 { return row.item.n; }
        \\fn apply(i: *const U) u8 { return read(.{ .item = i.* }); }
        \\export fn start() u8 {
        \\    const i = U{ .n = 42 };
        \\    return apply(&i);
        \\}
    , "start", 42);
}

test "a nested union pointer capture aliases the active payload and respects const" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Inner = union(enum) { n: u8, skip };
        \\const Outer = union(enum) { one: Inner, skip };
        \\fn update(i: *Inner) void { i.n += 2; }
        \\fn apply(o: *
    ;
    const tail =
        \\Outer) void {
        \\    switch (o.*) { .one => |*i| update(i), .skip => {} }
        \\}
        \\export fn start() u8 {
        \\    var o = Outer{ .one = .{ .n = 40 } };
        \\    apply(&o);
        \\    return o.one.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "const " ++ tail, "start"));
}

test "an optional union pointer capture passes the field address to a call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const U = union(enum) { n: u8, skip };
        \\const Row = struct { value: ?U };
        \\fn update(i: *U) void { i.n += 2; }
        \\fn apply(o: *
    ;
    const tail =
        \\Row) void { if (o.value) |*i| update(i); }
        \\export fn start() u8 {
        \\    var o = Row{ .value = .{ .n = 40 } };
        \\    apply(&o);
        \\    return o.value.?.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "const " ++ tail, "start"));
}

test "an optional slice of unions uses the union stride for pointer captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u8, skip };
        \\const Row = struct { items: ?[]U };
        \\fn update(i: *U) void { i.n += 2; }
        \\fn apply(o: *Row) void { if (o.items) |items| for (items) |*i| update(i); }
        \\export fn start() u8 {
        \\    var items = [_]U{ .{ .n = 7 }, .{ .n = 40 } };
        \\    var o = Row{ .items = &items };
        \\    apply(&o);
        \\    return items[1].n;
        \\}
    , "start", 42);
}

test "a generic method takes a union literal holding an imported record snapshot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const data = @import("data.zig");
        \\const U = union(enum) { row: data.Row, skip };
        \\fn Box(comptime V: type) type {
        \\    return struct {
        \\        total: u8 = 0,
        \\        fn add(self: *@This(), u: V) void { self.total += u.row.text[1]; }
        \\    };
        \\}
        \\fn sum(rows: []const data.Row) u8 {
        \\    var b: Box(U) = .{};
        \\    for (rows) |row| b.add(.{ .row = row });
        \\    return b.total;
        \\}
        \\export fn start() u8 { return sum(&.{ .{ .text = "a*" } }); }
        },
        .{ .path = "data.zig", .bytes =
        \\pub const Row = struct { text: []const u8, other: ?[]U = null };
        \\const U = union(enum) { a, b: u32 };
        },
    }, "start", 42);
}

test "returned enum switch runs labeled prong stores before nested breaks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = enum { a, b };
        \\const Count = struct { code: u8, comments: u8 };
        \\fn update(state: State, c: *Count, flag: ?bool) State {
        \\    return switch (state) {
        \\        .a => blk: {
        \\            if (flag) |yes| {
        \\                if (yes) { c.comments += 1; break :blk .b; }
        \\            }
        \\            c.code += 1;
        \\            break :blk .a;
        \\        },
        \\        .b => blk: { c.comments += 1; break :blk .a; },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var c = Count{ .code = 3, .comments = 0 };
        \\    const first = update(.a, &c, false);
        \\    const second = update(first, &c, true);
        \\    if (update(second, &c, null) != .a) return 0;
        \\    return c.code * 10 + c.comments;
        \\}
    , "start", 42);
}

test "grouped slice payloads borrow read-only bytes in either label order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const token = "const Token = union(enum) { text: []const u8, owned: []u8, end };";
    try tests.checkSource(&s, token ++
        \\fn read(t: Token) u8 {
        \\    return switch (t) {
        \\        .owned, .text => |bytes| bytes[0],
        \\        .end => 0,
        \\    };
        \\}
        \\fn reverse(t: Token) u8 {
        \\    return switch (t) {
        \\        .text, .owned => |bytes| bytes[1],
        \\        .end => 0,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 3, 5 };
        \\    const a: Token = .{ .owned = &buf };
        \\    const b: Token = .{ .text = &.{ 13, 21 } };
        \\    return read(a) + read(b) + reverse(a) + reverse(b);
        \\}
    , "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(token ++
        \\fn mutate(t: Token) u8 {
        \\    switch (t) {
        \\        .owned, .text => |bytes| bytes[0] = 42,
        \\        .end => return 1,
        \\    }
        \\    return 2;
        \\}
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 3, 5 };
        \\    return mutate(.{ .owned = &buf });
        \\}
    , "start"));
    try testing.expectEqualStrings("cannot assign to constant", s.diagnostic.?.reason.lowering);
}

test "switch breaks to the inner value or past the loop step and exhaustion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn score(items: []const u8) u8 {
        \\    var n: u8 = 0;
        \\    var i: usize = 0;
        \\    const result: u8 = outer: {
        \\        while (i < items.len) : (i += 1) {
        \\            const take = if (items[i] != 0) inner: {
        \\                switch (items[i]) {
        \\                    2 => break :outer 20,
        \\                    1 => break :inner true,
        \\                    else => break :outer 30,
        \\                }
        \\            } else false;
        \\            if (take) n += 2;
        \\            n += 1;
        \\        }
        \\        break :outer 10;
        \\    };
        \\    return result + n + @as(u8, @intCast(i));
        \\}
        \\export fn start() u8 {
        \\    if (score(&.{}) != 10) return 1;
        \\    if (score(&.{0, 1}) != 16) return 2;
        \\    if (score(&.{2, 1}) != 20) return 3;
        \\    return score(&.{1, 3, 1});
        \\}
    , "start", 34);
}

test "nested switch prongs break to the enclosing optional capture's value label" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(x: ?u8, y: u8) bool {
        \\    const b = if (x) |i| outer: {
        \\        const z = i + 1;
        \\        switch (z) {
        \\            1 => break :outer false,
        \\            2 => switch (y) {
        \\                2 => break :outer true,
        \\                else => break :outer false,
        \\            },
        \\            else => break :outer true,
        \\        }
        \\    } else false;
        \\    return b;
        \\}
        \\export fn start() u8 {
        \\    if (read(0, 2) or !read(1, 2) or read(1, 3) or !read(2, 3) or read(null, 2)) return 0;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a switch prong returns an existing union field alongside a literal" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { none, other };
        \\const U = union(enum) { a: u8, b: u8 };
        \\const S = struct {
        \\    k: Kind, u: U,
        \\    fn get(s: *const S) U { return switch (s.k) { .none => s.u, else => .{ .b = 3 } }; }
        \\};
        \\export fn probe() u8 { const s: S = .{ .k = .none, .u = .{ .a = 42 } }; return s.get().a; }
    , "probe", 42);
}

test "a type switch supplies a record return type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const declarations =
        \\const A = struct { x: u8 };
        \\const B = struct { x: u8 };
        \\fn toType(T: type) type { return switch (T) { A => B, B => A, else => @compileError("unexpected") }; }
        \\fn conv(c: anytype) toType(@TypeOf(c)) { return .{ .x = c.x }; }
    ;
    try tests.checkSource(&s, declarations ++ "export fn probe() u8 { return conv(A{ .x = 42 }).x; }", "probe", 42);
    try tests.checkSource(&s, "const Outer = struct {" ++ declarations ++ "}; export fn probe() u8 { return Outer.conv(Outer.A{ .x = 42 }).x; }", "probe", 42);
}

test "a nested record initializer feeds a switch arm's union payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: u8 };
        \\const Pair = struct { x: u8, y: *const U };
        \\const V = union(enum) { n: Pair, other: u8 };
        \\const Row = struct { dst: V };
        \\fn get(rows: []const Row) u8 { return rows[0].dst.n.x; }
        \\fn read(p: *const U) u8 {
        \\    return get(&.{.{ .dst = switch (p.*) {
        \\        .a => |x| .{ .n = .{ .x = x, .y = p } },
        \\        .b => .{ .other = 4 },
        \\    } }});
        \\}
        \\export fn probe() u8 { return read(&.{ .a = 42 }); }
    , "probe", 42);
}

test "both conditional arms initialize a union through the enclosing label" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const U = union(enum) { a: u8, b: u8 };
        \\fn read(x: u8) u8 {
        \\    const u: U = if (x != 0) choice: {
        \\        if (
    ;
    const tail =
        \\) { break :choice .{ .a = x }; } else { break :choice .{ .b = x }; }
        \\    } else choice: {
        \\        const y = x + 2;
        \\        break :choice .{ .a = y };
        \\    };
        \\    const val, const add = switch (u) { .a => |v| .{ v, false }, .b => |v| .{ v, true } };
        \\    return val + @as(u8, @intFromBool(add));
        \\}
        \\export fn start() u8 { return read(1) + read(38) + read(0); }
    ;
    try tests.checkSource(&s, head ++ "x == 1" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "true" ++ tail, "start", 41);
}

test "switching on a tagged slice element stores an enum unless the loop breaks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Input = union(enum) { a, b, other: []const u8 };
        \\const Output = enum { b, a };
        \\const State = struct { tag: Output };
        \\fn choose(s: *State, inputs: []const Input) void {
        \\    for (inputs) |input| {
        \\        s.tag = switch (input) { .a => .a, .b => .b, .other => break };
        \\        break;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var state = State{ .tag = .b };
        \\    choose(&state, &.{.a});
        \\    if (state.tag != .a) return 1;
        \\    choose(&state, &.{.{ .other = "x" }, .b});
        \\    return if (state.tag == .a) 42 else 2;
        \\}
    , "start", 42);
}

test "destructured tagged field switch keeps the enum peer across captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u32) { low = 3, high = 39, _ };
        \\const U = union(enum) { none, typed: struct { inst: E }, inferred: E };
        \\const Box = struct { u: U };
        \\fn pick(box: Box) u8 {
        \\    const value, const flag = switch (box.u) {
        \\        .none => unreachable,
        \\        .typed => |t| .{ t.inst, false },
        \\        .inferred => |v| .{ v, true },
        \\    };
        \\    if (flag and value != .high) unreachable;
        \\    return @intCast(@intFromEnum(value));
        \\}
        \\export fn start() u8 {
        \\    return pick(.{ .u = .{ .typed = .{ .inst = .low } } }) + pick(.{ .u = .{ .inferred = .high } });
        \\}
    , "start", 42);
}

test "a returned switch runs statements before the implicit void break" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn bump(n: *u8) error{Full}!void {
        \\    if (n.* == 255) return error.Full;
        \\    n.* += 1;
        \\}
        \\fn choose(n: *u8, x: u8) error{Full}!void {
        \\    return switch (x) {
        \\        0 => {
        \\            try bump(n);
        \\            if (n.* < 42) try bump(n);
        \\        },
        \\        else => bump(n),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 40;
        \\    choose(&n, 0) catch return 1;
        \\    return n;
        \\}
    , "start", 42);
}

test "a returned union switch uses its capture before the implicit void break" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { kind: union(enum) { add: u8, skip } };
        \\fn bump(n: *u8, by: u8) error{Full}!void {
        \\    if (n.* > 255 - by) return error.Full;
        \\    n.* += by;
        \\}
        \\fn choose(n: *u8, r: R) error{Full}!void {
        \\    return switch (r.kind) {
        \\        .add => |v| {
        \\            try bump(n, v);
        \\            try bump(n, 1);
        \\        },
        \\        .skip => bump(n, 0),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 40;
        \\    choose(&n, .{ .kind = .{ .add = 1 } }) catch return 1;
        \\    choose(&n, .{ .kind = .{ .add = 230 } }) catch return n;
        \\    return 2;
        \\}
    , "start", 42);
}

test "a switch joins a tag name with a literal string" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const K = enum { tiny, longer, other };
        \\fn size(k: K) u8 {
        \\    const str = switch (k) {
        \\        .tiny, .longer => @tagName(k),
        \\        .other => "ok",
        \\    };
        \\    return @intCast(str.len);
        \\}
        \\export fn start() u8 { return size(.tiny) * 10 + size(.other); }
    , "start", 42);
}

test "a switch of fallible noreturn calls preserves distinct errors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn first() !noreturn { return error.Zed; }
        \\fn second() !noreturn { return error.Alpha; }
        \\fn stop() noreturn { unreachable; }
        \\fn pick(n: u8) u8 {
        \\    _ = switch (n) {
        \\        0 => first(),
        \\        1 => second(),
        \\        else => stop(),
        \\    } catch |err| return if (err == error.Zed) 12 else 30;
        \\}
        \\export fn start() u8 {
        \\    if (pick(0) != 12) return 0;
        \\    return 12 + pick(1);
        \\}
    , "start", 42);
}

test "returned switch arms propagate try on void calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(fail: bool) error{Bad}!void {
        \\    if (fail) return error.Bad;
        \\}
        \\fn choose(n: u8) error{Bad}!void {
        \\    return switch (n) {
        \\        0 => try run(false),
        \\        1 => try run(true),
        \\        else => run(false),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    choose(0) catch return 1;
        \\    choose(2) catch return 2;
        \\    choose(1) catch return 42;
        \\    return 3;
        \\}
    , "start", 42);
}

test "try initializes a union payload inside a record argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = struct { data: []const u8 };
        \\const Kind = union(enum) { data: P, empty };
        \\const Row = struct { kind: Kind };
        \\fn make(bytes: []const u8) !P {
        \\    if (bytes.len == 0) return error.Empty;
        \\    return .{ .data = bytes };
        \\}
        \\fn read(row: Row) u8 { return row.kind.data.data[0]; }
        \\fn first(kind: Kind) u8 { return kind.data.data[0]; }
        \\fn run(bytes: []const u8) !u8 {
        \\    const a = first(.{ .data = try make(bytes) });
        \\    return a + read(.{ .kind = .{ .data = try make(bytes[1..]) } });
        \\}
        \\export fn start() u8 {
        \\    const a = run("!\x05") catch return 0;
        \\    const b = run("") catch 1;
        \\    const c = run("!") catch 3;
        \\    return a + b + c;
        \\}
    , "start", 42);
}

test "nested union return copies the capture but shares the caller's slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = struct { bytes: []u8, n: usize };
        \\const Inner = union(enum) { saved: P, empty };
        \\const Kind = union(enum) { input: P, output: Inner };
        \\const Row = struct { kind: Kind };
        \\fn convert(r: Row) !Row {
        \\    return switch (r.kind) {
        \\        .input => |p| .{ .kind = .{ .output = .{ .saved = p } } },
        \\        else => r,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 3, 39 };
        \\    var r = Row{ .kind = .{ .input = .{ .bytes = &bytes, .n = 2 } } };
        \\    const a = convert(r) catch return 0;
        \\    r.kind.input.n = 0;
        \\    const p = a.kind.output.saved;
        \\    p.bytes[1] += 1;
        \\    return @intCast(bytes[1] + p.n);
        \\}
    , "start", 42);
}

test "union switch forwards an existing record through an error union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { value: u8, none };
        \\const R = struct { u: U, n: u8 };
        \\fn convert(r: R) !R {
        \\    return switch (r.u) {
        \\        .value => |n| .{ .u = .none, .n = n },
        \\        else => r,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const a = convert(.{ .u = .{ .value = 40 }, .n = 7 }) catch return 0;
        \\    const b = convert(.{ .u = .none, .n = 2 }) catch return 0;
        \\    return a.n + b.n;
        \\}
    , "start", 42);
}

test "nested store through a record pointer checks the child union tag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const U = union(enum) { data: Data, end };
        \\const Data = struct { child: *U, n: u8 };
        \\fn update(d: *Data) void { d.child.data.n = 42; }
        \\export fn start() u8 {
        \\    var end: U = .end;
        \\    var u = U{ .data = .{ .child = &end, .n = 3 } };
        \\    var d = Data{ .child = &u, .n = 9 };
        \\    update(&d);
        \\    return u.data.n;
        \\}
        \\export fn bad() u8 {
        \\    var end: U = .end;
        \\    var d = Data{ .child = &end, .n = 9 };
        \\    update(&d);
        \\    return d.n;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    try tests.checkSource(&s, source, "bad", error.ReachedUnreachable);
}

test "destructure tagged tuple fields into a pointer and a constant" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Size = union(enum) { one, named: []const u8 };
        \\const Item = struct { size: Size, flag: bool };
        \\fn result(name: []const u8) struct { Size, bool } {
        \\    return .{ .{ .named = name }, true };
        \\}
        \\fn set(item: *Item) void {
        \\    item.size, item.flag = result("abc");
        \\}
        \\export fn start() u8 {
        \\    var item: Item = undefined;
        \\    set(&item);
        \\    const size, _ = result("abcdefghij");
        \\    if (!item.flag) return 1;
        \\    const old = item.size.named.len;
        \\    item.size = switch (size) {
        \\        .one => .one,
        \\        .named => |name| .{ .named = name },
        \\    };
        \\    return @intCast(29 + old + item.size.named.len);
        \\}
    , "start", 42);
}

test "a switch reloads the union pointer after reassignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { next, value: u8 };
        \\fn walk(first: *U, last: *U) u8 {
        \\    var p = first;
        \\    while (true) switch (p.*) {
        \\        .next => p = last,
        \\        .value => |*v| { v.* += 1; return v.*; },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var tail = U{ .value = 41 };
        \\    var head: U = .next;
        \\    return walk(&head, &tail);
        \\}
    , "start", 42);
}

test "inline switch return prongs skip first assignments on continuing paths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Token = struct { kind: Kind, const Kind = enum { a, b, c }; };
        \\inline fn token(c: u8) !?Token {
        \\    var kind: Token.Kind = undefined;
        \\    switch (c) {
        \\        '*' => kind = .a,
        \\        'a'...'z' => return null,
        \\        ',' => kind = .b,
        \\        else => return error.Bad,
        \\    }
        \\    return Token{ .kind = kind };
        \\}
        \\fn check(c: u8) u8 {
        \\    const t = token(c) catch return 1;
        \\    const v = t orelse return 3;
        \\    return if (v.kind == .b) 30 else 8;
        \\}
        \\export fn start() u8 { return check(',') + check('*') + check('a') + check('?'); }
    , "start", 42);
}

test "a guarded switch borrows the optional union field with its original mutability" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const U = union(enum) { value: u8, skip };
        \\const R = struct { item: ?U };
        \\fn update(r: *
    ;
    const tail =
        \\R) void {
        \\    if (r.item) |*item| switch (item.*) {
        \\        .value => |*v| v.* += 2,
        \\        .skip => {},
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var r = R{ .item = .{ .value = 40 } };
        \\    update(&r);
        \\    return r.item.?.value;
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ tail, "start"));
    try testing.expectEqualStrings("cannot assign to constant", s.diagnostic.?.reason.lowering);
}

test "assigning a tuple union slot to a slice preserves the tag and checks declaration identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const data: Session.Source = .{ .path = "rows.zon", .bytes =
        \\.{ .rows = .{ .{ "a", .skip }, .{ "b", .{ .use = "x!" } } } }
    };
    const source =
        \\const Data = struct {
        \\    rows: []const struct { []const u8, Item },
        \\    const Item = union(enum) { skip, use: []const u8 };
        \\};
        \\const input: Data = @import("rows.zon");
        \\fn copy(rows: anytype, dest: []Target) void {
        \\    for (rows, 0..) |row, i| dest[i] = row[1];
        \\}
        \\export fn start() u8 {
        \\    var dest: [2]Target = undefined;
        \\    copy(input.rows, &dest);
        \\    if (dest[0] == .use) return 1;
        \\    return switch (dest[1]) { .use => |text| text[1], else => 0 };
        \\}
    ;
    const good: Session.Source = .{ .path = "root.zig", .bytes = "const Target = Data.Item;\n" ++ source };
    const bad: Session.Source = .{ .path = "root.zig", .bytes = "const Target = union(enum) { other, use: []const u8 };\n" ++ source };
    try tests.checkFiles(&s, &.{ good, data }, "start", 33);
    try testing.expectError(error.TypeMismatch, s.compileFiles(&.{ bad, data }, "start"));
}

test "leading switch tag literals share storage with a payload union peer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a, b, data: u8 };
        \\fn run(x: u8) u8 {
        \\    const y = switch (x) { 0 => .a, 1 => .b, else => U{ .data = x } };
        \\    return switch (y) { .a => 1, .b => 3, .data => |v| v };
        \\}
        \\export fn start() u8 { return run(0) + run(1) + run(38); }
    , "start", 42);
}

test "a switch result can contain a nested record initializer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { a: u8, b: u8 };
        \\const Value = union(enum) { one: u8, two: Pair };
        \\fn run(x: u8) u8 {
        \\    const v = switch (x) { 0 => Value{ .one = 2 }, else => Value{ .two = Pair{ .a = x, .b = 3 } } };
        \\    return switch (v) { .one => |a| a, .two => |p| p.a + p.b };
        \\}
        \\export fn start() u8 { return run(0) + run(37); }
    , "start", 42);
}

test "a failed try exits an inline union-valued switch before reading its payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { one: u8, two: u8 };
        \\fn read(x: u8) error{Bad}!u8 { if (x == 0) return error.Bad; return x; }
        \\inline fn run(first: bool, x: u8) error{Bad}!u8 {
        \\    const v = switch (first) { true => Value{ .one = try read(x) }, false => Value{ .two = try read(x) } };
        \\    return switch (v) { .one => |a| a, .two => |b| b + 1 };
        \\}
        \\fn call(first: bool, x: u8) u8 { return run(first, x) catch 3; }
        \\export fn start() u8 { return call(true, 10) + call(false, 25) + call(true, 0) + call(false, 0); }
    , "start", 42);
}

test "returning a tagged field switch propagates try in expression and block prongs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: u8, c: u8 };
        \\fn check(n: u8) error{Bad}!void { if (n == 0) return error.Bad; }
        \\const Wrap = struct { u: U };
        \\inline fn run(w: Wrap) error{Bad}!void {
        \\    return switch (w.u) { .a => |n| try check(n), .b, .c => |n| { try check(n); try check(n); } };
        \\}
        \\fn score(u: U) u8 { run(.{ .u = u }) catch return 2; return 19; }
        \\export fn start() u8 { return score(.{ .a = 0 }) + score(.{ .a = 1 }) + score(.{ .b = 0 }) + score(.{ .b = 1 }); }
    , "start", 42);
}

test "a switch over a union snapshot initializes the return slot from a capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: u8, c: u8 };
        \\noinline fn make(x: u8) U { return .{ .a = x }; }
        \\fn Byte(comptime n: u8) type {
        \\    return packed struct {
        \\        const Self = @This();
        \\        x: u8,
        \\        pub fn read(u: U) Self {
        \\            return switch (u) {
        \\                .b => .{ .x = n },
        \\                inline else => |v| .{ .x = v },
        \\            };
        \\        }
        \\    };
        \\}
        \\const B = Byte(3);
        \\fn take(ptr: *U) u8 { return B.read(ptr.*).x; }
        \\export fn start() u8 { var u = make(42); return take(&u); }
    , "start", 42);
}

test "a packed capture passed to a factory retains its specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Size = enum { small, big };
        \\fn Byte(comptime size: Size) type {
        \\    return packed struct {
        \\        const bits: usize = switch (size) { .small => 4, .big => 16 };
        \\        pub const Int = @Int(.unsigned, bits);
        \\        x: Int,
        \\    };
        \\}
        \\pub const A = Byte(.big);
        \\pub const B = Byte(.small);
        \\const U = union(enum) { a: A, b: B };
        \\fn Box(comptime T: type) type {
        \\    return struct { fn size() u8 { return @sizeOf(T); } };
        \\}
        \\fn read(u: U) u8 {
        \\    return switch (u) { inline else => |v| Box(@TypeOf(v)).size() };
        \\}
        \\export fn start() u8 { return read(.{ .a = .{ .x = 5 } }) * 20 + read(.{ .b = .{ .x = 3 } }); }
    , "start", 41);
}

test "a union pointer calls a by-value method through implicit dereference" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) {
        \\    a: u8, b: u8,
        \\    fn read(self: U) u8 { return switch (self) { inline else => |x| x }; }
        \\};
        \\fn read(ptr: *U) u8 { return ptr.read(); }
        \\export fn start() u8 { var u: U = .{ .a = 42 }; return read(&u); }
    , "start", 42);
}

test "nested switches resolve leading and trailing enum literals from the typed arm" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u8) { none = 3, item = 36 };
        \\fn pick(x: u8, y: bool, e: E) u8 {
        \\    const op = switch (x) {
        \\        0 => return 0,
        \\        1 => .none,
        \\        else => switch (y) { true => e, false => .none },
        \\    };
        \\    return @intFromEnum(op);
        \\}
        \\export fn start() u8 {
        \\    return pick(0, true, .item) + pick(1, true, .item) + pick(2, false, .item) + pick(2, true, .item);
        \\}
    , "start", 42);
}

test "a nested ordinary union initializer overrides the default field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = struct { token: u32, extra: union { none: void, offset: usize } = .{ .none = {} } };
        \\fn read(off: u32) usize {
        \\    const e: E = .{ .token = 2, .extra = .{ .offset = off } };
        \\    return e.token + e.extra.offset;
        \\}
        \\export fn start() usize { return read(40); }
    , "start", 42);
}

test "a union switch can continue before binding a mutable payload copy" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Data = struct { x: u8 };
        \\const U = union(enum) { skip, data: Data };
        \\fn get(n: usize) U {
        \\    if (n == 1) return .skip;
        \\    return .{ .data = .{ .x = @intCast(n) } };
        \\}
        \\export fn start() u8 {
        \\    var sum: u8 = 38;
        \\    for (0..3) |i| {
        \\        var v = switch (get(i)) { .skip => continue, .data => |d| d };
        \\        v.x += 1;
        \\        sum += v.x;
        \\    }
        \\    return sum;
        \\}
    , "start", 42);
}

test "union prongs share a pointer to the same named record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = struct { n: u8 };
        \\const U = union(enum) { a: *V, b: *V, c: void };
        \\fn read(v: U) u8 { return switch (v) { .a, .b => |p| p.n, .c => 0 }; }
        \\export fn start() u8 { var x = V{ .n = 21 }; return read(.{ .a = &x }) + read(.{ .b = &x }); }
    , "start", 42);
}

test "method returns a sibling union with a nested explicit tag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct {
        \\    const Tag = enum(u8) { a = 5, b = 33 };
        \\    const U = union(Tag) { a: u8, b: u8 };
        \\    fn make(b: bool) U {
        \\        if (b) return .{ .b = 42 };
        \\        return .{ .a = 1 };
        \\    }
        \\};
        \\export fn start() u8 { return switch (S.make(true)) { .a => 0, .b => |n| n }; }
    , "start", 42);
}

test "try initializes a returned union record with a slice on success only" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { bytes: []const u8 };
        \\const U = union(enum) { data: R, empty };
        \\fn build(fail: bool) error{Bad}!R {
        \\    if (fail) return error.Bad;
        \\    return .{ .bytes = "abc" };
        \\}
        \\fn make(fail: bool) error{Bad}!U { return .{ .data = try build(fail) }; }
        \\export fn start() u8 {
        \\    if (make(true)) |_| return 1 else |_| {}
        \\    const u = make(false) catch return 2;
        \\    return @intCast(39 + u.data.bytes.len);
        \\}
    , "start", 42);
}

test "a union slice payload can have packed elements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Methods(comptime Owner: type, comptime Elem: type) type {
        \\    const Word = [2]Elem;
        \\    return packed struct(u0) {
        \\        comptime { if (@FieldType(Owner, "methods") != @This()) @compileError("wrong"); }
        \\        comptime { if (@bitOffsetOf(Owner, "y") != 3) @compileError("offset"); }
        \\        pub fn size() usize { return @sizeOf(Owner) + @sizeOf(Word); }
        \\    };
        \\}
        \\const P = packed struct { methods: Methods(@This(), u3) = .{}, x: u3, y: u5 };
        \\const U = union(enum) { data: []P, empty };
        \\fn count(a: anytype) u8 { return @intCast(a.len + @sizeOf(@typeInfo(@TypeOf(a)).pointer.child)); }
        \\fn read(u: U) u8 { return switch (u) { .data => |data| count(data), .empty => 42 }; }
        \\fn make() U { return .empty; }
        \\export fn start() u8 { return read(make()); }
    , "start", 42);
}

test "a record initializer selects an anonymous union arm through its result pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Err = struct {
        \\    token: u32,
        \\    extra: union { none: void, offset: usize } = .{ .none = {} },
        \\};
        \\fn read(n: usize) usize {
        \\    const e: Err = .{ .token = 1, .extra = .{ .offset = n } };
        \\    return e.extra.offset;
        \\}
        \\export fn start() usize { return read(42); }
    , "start", 42);
}

test "a wide integer arm determines union storage even when a slice is active" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = struct {
        \\    ty: []const u8,
        \\    payload: Payload,
        \\    const Payload = union(enum) { tag: []const u8, integer: i130 };
        \\};
        \\export fn start() u8 {
        \\    const v: Value = .{ .ty = "pkg.Item", .payload = .{ .tag = "green" } };
        \\    return v.payload.tag[0];
        \\}
    , "start", 'g');
}

test "a wide integer arm can be captured when switching on union storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { wide: i130, n: u8 };
        \\fn read(u: *const U) u8 {
        \\    switch (u.*) {
        \\        .wide => |x| return if (x == 0) 2 else 3,
        \\        .n => |n| return n,
        \\    }
        \\}
        \\export fn start() u8 { const u: U = .{ .n = 42 }; return read(&u); }
    , "start", 42);
}

test "a wide integer variant participates in union slice layout" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { wide: i130, n: u8 };
        \\fn read(xs: []const U) u8 {
        \\    for (xs) |x| switch (x) { .n => |n| return n, else => {} };
        \\    return 0;
        \\}
        \\export fn start() u8 { return read(&.{.{ .n = 42 }}); }
    , "start", 42);
}

test "union slice elements select a factory branch by bit width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Methods(comptime Owner: type, comptime Elem: type) type {
        \\    const Word = [2]Elem;
        \\    return packed struct(u0) {
        \\        comptime { if (@FieldType(Owner, "methods") != @This()) @compileError("wrong"); }
        \\        comptime { if (@bitOffsetOf(Owner, "methods") != 0) @compileError("offset"); }
        \\        pub fn size() usize { return @sizeOf(Owner) + @sizeOf(Word); }
        \\    };
        \\}
        \\fn Gray(comptime T: type) type {
        \\    if (@bitSizeOf(T) % 8 == 0) return extern struct { value: T } else return struct { methods: Methods(@This(), T) = .{}, value: T };
        \\}
        \\const Small = Gray(u1);
        \\const Big = Gray(u16);
        \\const U = union(enum) { small: []Small, big: []Big, empty };
        \\fn read(u: U) u8 { return switch (u) { .small => |data| @intCast(data.len), .big => |data| @intCast(data.len), .empty => 42 }; }
        \\fn make() U { return .empty; }
        \\export fn start() u8 { return read(make()); }
    , "start", 42);
}

test "a returned union copies a projected record borrowing the caller's slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Command = union(enum) {
        \\    data: Data, empty,
        \\    const Data = struct { bytes: []u8 };
        \\};
        \\const Header = struct { data: Command.Data };
        \\fn make(bytes: []u8) Command {
        \\    const h = Header{ .data = .{ .bytes = bytes } };
        \\    return Command{ .data = h.data };
        \\}
        \\export fn start() u8 {
        \\    var bytes = [_]u8{42};
        \\    return switch (make(&bytes)) { .data => |d| d.bytes[0], .empty => 0 };
        \\}
    , "start", 42);
}

test "an imported union payload stores the current value of a mutable pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Item = @import("tree.zig").Item;
        \\const Kind = @import("tree.zig").Kind;
        \\inline fn read(k: Kind) u8 {
        \\    var item: Item = undefined;
        \\    item = .{ .n = 0, .kind = k };
        \\    if (item.kind.link.key.n != 1) return 3;
        \\    return item.kind.link.object.n;
        \\}
        \\fn key(p: *Item) anyerror!*Item { return p; }
        \\fn make(a: *Item, b: *Item) !u8 {
        \\    var left = a;
        \\    left = b;
        \\    const k = try key(a);
        \\    return read(.{ .link = .{ .object = left, .key = k, .token = .{ .text = "ok" } } });
        \\}
        \\export fn start() u8 {
        \\    var a: Item = .{ .n = 1 };
        \\    var b: Item = .{ .n = 43 };
        \\    return make(&a, &b) catch 2;
        \\}
    ;
    const tree =
        \\const Token = @import("token.zig").Token;
        \\pub const Item = struct { n: u8, kind: Kind = .other };
        \\pub const Kind = union(enum) { link: struct { object: *Item, key: *Item, token: Token }, other };
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "tree.zig", .bytes = tree },
        .{ .path = "token.zig", .bytes = "pub const Token = struct { text: []const u8 };" },
    }, "start", 43);
}

test "an imported enum factory alias keeps its layout across fallible return and union capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Kind = enum { a, b, c };
        \\const Err = @import("lib.zig").Diagnostic(Kind);
        \\const Result = union(enum) { ok: u8, err: Err };
        \\fn failure() anyerror!Err { return .{ .kind = .b, .report = .{ .message = "abc" } }; }
        \\fn get() !Result { return .{ .err = try failure() }; }
        \\export fn start() u8 {
        \\    const r = get() catch return 1;
        \\    return switch (r) { .ok => |v| v, .err => |e| @as(u8, @intCast(e.report.message.len)) + 40 };
        \\}
    ;
    const lib =
        \\const Report = struct { message: []const u8, id: ?u32 = null };
        \\pub fn Diagnostic(comptime K: type) type { return struct { kind: K, report: Report }; }
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = lib } }, "start", 43);
}

test "a union payload factory and its qualified constructor share record type arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Point = struct { x: u32 };
        \\const Node = union(enum) {
        \\    point: Data(Point),
        \\    empty,
        \\    fn Data(comptime T: type) type {
        \\        return struct {
        \\            data: T,
        \\            fn init(p: T) @This() { return .{ .data = p }; }
        \\        };
        \\    }
        \\};
        \\fn make(n: u32) Node {
        \\    return Node{ .point = Node.Data(Point).init(.{ .x = n }) };
        \\}
        \\export fn start() u32 {
        \\    return switch (make(42)) { .point => |p| p.data.x, .empty => 1 };
        \\}
    , "start", 42);
}

test "a union payload factory declared inside an explicitly tagged union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Path = struct {
        \\    const Tag = enum { value, other };
        \\    const Node = union(Tag) {
        \\        value: Data(u32),
        \\        other: Data(u8),
        \\        fn Data(comptime T: type) type { return struct { n: T }; }
        \\    };
        \\};
        \\fn read(node: Path.Node) u8 {
        \\    return switch (node) { .value => |v| @intCast(v.n), .other => |v| v.n };
        \\}
        \\export fn start() u8 {
        \\    return read(.{ .value = .{ .n = 37 } }) + read(.{ .other = .{ .n = 5 } });
        \\}
    , "start", 42);
}

test "a union payload factory has slices of a file alias and its parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Color(comptime T: type) type { return extern struct { x: T, y: T }; }
        \\const Pixel = Color(u8);
        \\fn Storage(comptime T: type) type { return struct { palette: []Pixel, indices: []T }; }
        \\const Data = Storage(u1);
        \\const U = union(enum) { data: Data, empty };
        \\fn read(u: U) u8 { return switch (u) { .data => |data| @intCast(data.indices.len), .empty => 42 }; }
        \\fn make() U { return .empty; }
        \\export fn start() u8 { return read(make()); }
    , "start", 42);
}

test "try propagates errors before assigning a tagged union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { empty, value: u8 };
        \\fn read(fail: bool) error{Bad}!U {
        \\    if (fail) return error.Bad;
        \\    return .{ .value = 42 };
        \\}
        \\fn run(fail: bool) error{Bad}!U {
        \\    var result: U = undefined;
        \\    result = try read(fail);
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    if (run(true)) |_| return 1 else |_| {}
        \\    const r = run(false) catch return 2;
        \\    return r.value;
        \\}
    , "start", 42);
}

test "returned union switch borrows a captured record or its field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\const F = struct { r: R };
        \\const U = union(enum) {
        \\    memory: R,
        \\    file: F,
        \\    fn get(self: *U) *R {
        \\        return switch (self.*) {
        \\            .memory => |*m| m,
        \\            .file => |*f| &f.r,
        \\        };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var a = U{ .memory = .{ .n = 10 } };
        \\    var b = U{ .file = .{ .r = .{ .n = 27 } } };
        \\    a.get().n += 2;
        \\    b.get().n += 3;
        \\    return a.memory.n + b.file.r.n;
        \\}
    , "start", 42);
}

test "returned switch prong with an optional capture and explicit error return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{ Bad, Other };
        \\fn read(comptime T: type, k: u8, v: ?f64) E!T {
        \\    return switch (k) {
        \\        1 => if (v) |x| @as(T, @floatCast(x)) else return E.Bad,
        \\        else => E.Other,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (read(f32, 1, null)) |_| return 1 else |err| if (err != E.Bad) return 2;
        \\    if (read(f32, 2, 9.0)) |_| return 3 else |err| if (err != E.Other) return 4;
        \\    const v = read(f32, 1, 42.0) catch return 5;
        \\    return @intFromFloat(v);
        \\}
    , "start", 42);
}

test "comptime slice length switch dispatches single, grouped and fallback arms" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn classify(input: []const u8) u8 {
        \\    return switch (input.len) {
        \\        1 => 2,
        \\        2, 4...6 => 10,
        \\        else => 20,
        \\    };
        \\}
        \\fn run() u8 {
        \\    return classify("a") + classify("ab") + classify("abcde") + classify("abc");
        \\}
        \\export fn start() u8 { return comptime run(); }
    , "start", 42);
}

test "union case uses the factory's captured tag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const F = enum { a, b };
        \\const U = union(F) { a: u8, b: u8 };
        \\fn Reader(comptime f: F) type {
        \\    return struct {
        \\        pub fn get(other: U) u8 { return switch (other) { f => |v| v, else => 0 }; }
        \\    };
        \\}
        \\export fn start() u8 { return Reader(.b).get(.{ .b = 42 }) + Reader(.a).get(.{ .b = 1 }); }
    , "start", 42);
}

test "nested tagged union array payloads retain scalar type and element count" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Holder = struct { const Args = union(enum) { one: [2]f32, two: [3]f32 }; };
        \\fn sum(a: Holder.Args) f32 { return switch (a) { .one => |v| v[1], .two => |v| v[2] }; }
        \\export fn start() u8 {
        \\    const cases = [_]struct { args: Holder.Args }{
        \\        .{ .args = .{ .one = .{ 1, 2 } } },
        \\        .{ .args = .{ .two = .{ 3, 4, 40 } } },
        \\    };
        \\    return @intFromFloat(sum(cases[0].args) + sum(cases[1].args));
        \\}
    , "start", 42);
}

test "a guarded switch break preserves state and continues after the switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = enum { a, b };
        \\fn read(n: u8) u8 {
        \\    var state: State = .a;
        \\    var j: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < n) : (i += 1) {
        \\        sw: switch (state) {
        \\            .a => {
        \\                if (i == 1) {
        \\                    state = .b;
        \\                    break :sw;
        \\                }
        \\                j += 10;
        \\            },
        \\            .b => j += 20,
        \\        }
        \\        j += 4;
        \\    }
        \\    return j;
        \\}
        \\export fn start() u8 { return read(3); }
    , "start", 42);
}

test "a switch initializer can skip the enclosing label and its writes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Axis = enum { top, bottom, none };
        \\fn read(a: Axis, n: i16) u8 {
        \\    var out: u8 = 2;
        \\    adjust: {
        \\        var y: f64 = switch (a) {
        \\            .top => @floatFromInt(n),
        \\            .bottom => @floatFromInt(n + 2),
        \\            .none => break :adjust,
        \\        };
        \\        y *= -1.0;
        \\        out = @intFromFloat(y);
        \\    }
        \\    return out;
        \\}
        \\export fn start() u8 { return read(.top, -21) + read(.bottom, -21) + read(.none, -21); }
    , "start", 42);
}

test "returning switch prong runs its stores before leaving an enum assignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum { a, b, none };
        \\const S = struct { tag: Tag = .none };
        \\fn choose(n: i8) u8 {
        \\    var s = S{};
        \\    s.tag = switch (n) {
        \\        -1 => .a,
        \\        1 => .b,
        \\        else => { s.tag = .a; return if (s.tag == .a) 2 else 0; },
        \\    };
        \\    return if (s.tag == .b) 40 else 0;
        \\}
        \\export fn start() u8 { return choose(1) + choose(0); }
    , "start", 42);
}

test "runtime switch prongs initialize the enclosing record return pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { x: f64, y: f64 };
        \\fn slope(x: f64, y: f64) S {
        \\    if (x == 0) {
        \\        return switch (y > 0) {
        \\            true => .{ .x = 0, .y = 1 },
        \\            false => .{ .x = 0, .y = -1 },
        \\        };
        \\    }
        \\    return .{ .x = x, .y = y };
        \\}
        \\export fn start() u8 { return @intFromFloat(40 + slope(0, 7).y - slope(0, -3).y); }
    , "start", 42);
}

test "switch prong breaking to a label bypasses the enum field assignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum { a, b, none };
        \\const S = struct { tag: Tag = .none };
        \\fn choose(n: i8) u8 {
        \\    var s = S{};
        \\    label: {
        \\        s.tag = switch (n) {
        \\            -1 => .a,
        \\            1 => .b,
        \\            else => { s.tag = .a; break :label; },
        \\        };
        \\        return if (s.tag == .b) 40 else 0;
        \\    }
        \\    return if (s.tag == .a) 2 else 0;
        \\}
        \\export fn start() u8 { return choose(1) + choose(0); }
    , "start", 42);
}

test "inline switch captures a mutable slice in a tagged record field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Data = union(enum) { small: []u8, large: []u32 };
        \\const Box = struct {
        \\    data: Data,
        \\    fn set(self: *Box) void {
        \\        switch (self.data) {
        \\            inline else => |items| items[0] = 42,
        \\        }
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var buf = [1]u32{0};
        \\    var b = Box{ .data = .{ .large = &buf } };
        \\    b.set();
        \\    return @intCast(buf[0]);
        \\}
    , "start", 42);
}

test "a loop initializes a tagged field from a payload or a void variant" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Color = union(enum) { index: u8, default };
        \\const Style = struct { reverse: bool, fg: Color };
        \\fn read(s: Style) u8 { return switch(s.fg) { .index => |n| n, .default => 2 }; }
        \\fn check(x: bool) u8 {
        \\    var n: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < 2) : (i += 1) {
        \\        const style: Style = .{ .reverse = x, .fg = if (x and i == 0) .{ .index = 19 } else .default };
        \\        n += read(style);
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return check(true) + check(false); }
    , "start", 25);
}

test "runtime branches can replace a mutable union's initial void variant" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\noinline fn read(x: u8) u8 {
        \\    var value: union(enum) { found: bool, missing } = .missing;
        \\    if (x == 7) value = .{ .found = true } else if (x == 4) value = .{ .found = false };
        \\    return switch (value) { .missing => 2, .found => |b| if (b) 32 else 8 };
        \\}
        \\export fn start() u8 { return read(7) + read(4) + read(5); }
    , "start", 42);
}

test "runtime loop switches on payloads in a tagged union literal slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = union(enum) { a: u8, b: u8 };
        \\fn sum(nodes: []const Node) u8 {
        \\    var total: u8 = 0;
        \\    for (nodes) |node| switch (node) {
        \\        .a => |v| total += v,
        \\        .b => |v| total -= v,
        \\    };
        \\    return total;
        \\}
        \\export fn start() u8 {
        \\    const nodes = [_]Node{.{ .a = 45 }, .{ .b = 3 }};
        \\    return sum(&nodes);
        \\}
    , "start", 42);
}

test "type switch distinguishes optional records and both pointer qualifiers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "pen.zig", .bytes = "n: u8," },
        .{ .path = "root.zig", .bytes =
        \\const Pen = @import("pen.zig");
        \\const Owned = struct { pen: ?Pen };
        \\const Borrowed = struct { pen: ?*const Pen };
        \\const Mutable = struct { pen: ?*Pen };
        \\inline fn kind(p: anytype) u8 {
        \\    switch (@TypeOf(p.pen)) {
        \\        ?Pen => return 12,
        \\        ?*const Pen => return 20,
        \\        ?*Pen => return 10,
        \\        else => @compileError("wrong type"),
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var a: Owned = .{ .pen = null };
        \\    var b: Borrowed = .{ .pen = null };
        \\    var c: Mutable = .{ .pen = null };
        \\    if (kind(&a) != 12 or kind(&b) != 20 or kind(&c) != 10) return 1;
        \\    return 42;
        \\}
        },
    }, "start", 42);
}

test "a captured union switch selects a record inside an argument initializer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Point = struct { x: u8 };
        \\const Box = struct { point: Point };
        \\const State = struct { item: union(enum) { a: Point, b: Box } };
        \\fn read(b: Box) u8 { return b.point.x; }
        \\fn run(s: *State) u8 {
        \\    return read(.{ .point = switch (s.item) {
        \\        .a => |p| p,
        \\        .b => |box| box.point,
        \\    } });
        \\}
        \\export fn start() u8 {
        \\    var s: State = .{ .item = .{ .a = .{ .x = 12 } } };
        \\    const n = run(&s);
        \\    s.item = .{ .b = .{ .point = .{ .x = 30 } } };
        \\    return n + run(&s);
        \\}
    , "start", 42);
}

test "a platform switch initializes an array field from the selected call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mask = [2]usize;
        \\fn mask() Mask { return .{ 21, 15 }; }
        \\const S = struct { flags: usize, mask: Mask };
        \\export fn start() usize {
        \\    const a = S{ .flags = 5, .mask = switch (@import("builtin").os.tag) { .macos => 0, else => mask() } };
        \\    return a.mask[1] + a.flags;
        \\}
    , "start", 20);
}

test "a returned nested switch consumes its comptime operand" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(comptime n: u8, comptime b: u8) u8 {
        \\    return switch (n) {
        \\        1 => switch (comptime b + 1) {
        \\            3 => 42,
        \\            else => 1,
        \\        },
        \\        else => 0,
        \\    };
        \\}
        \\export fn start() u8 { return pick(1, 2); }
    , "start", 42);
}

test "factory integer switch returns short circuit comparisons" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Row(comptime n: comptime_int) type {
        \\    return struct {
        \\        data: [n]u8,
        \\        fn same(a: @This(), b: @This()) bool {
        \\            return switch (n) {
        \\                3 => a.data[0] == b.data[0] and a.data[1] == b.data[1] and a.data[2] == b.data[2],
        \\                else => unreachable,
        \\            };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const a = Row(3){ .data = .{ 2, 3, 5 } };
        \\    if (!a.same(a) or a.same(.{ .data = .{ 2, 3, 6 } })) return 0;
        \\    return 42;
        \\}
    , "start", 42);
}

test "an inline switch assignment skips the store and loop tail on continue" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { skip, take };
        \\fn fill(comptime mode: Mode) u8 {
        \\    var slot: u8 = 9;
        \\    inline for (0..1) |_| {
        \\        slot = switch (mode) {
        \\            .skip => continue,
        \\            .take => 30,
        \\        };
        \\        slot += 3;
        \\    }
        \\    return slot;
        \\}
        \\export fn start() u8 { return fill(.skip) + fill(.take); }
    , "start", 42);
    try testing.expectError(error.ComptimeControlFlow, s.compile(
        \\fn fill(mode: bool) u8 {
        \\    var slot: u8 = 9;
        \\    inline for (0..1) |_| {
        \\        slot = switch (mode) { false => continue, true => 30 };
        \\    }
        \\    return slot;
        \\}
        \\export fn start() u8 { return fill(false); }
    , "start"));
}

test "inline else switches on a recursive slice union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = extern struct { len: usize, ptr: [*]u32 };
        \\const B = extern struct { ptr: [*]A, len: usize };
        \\const U = union(enum(u8)) { a: A, b: B, c: []const u8, d: []U };
        \\fn size(u: U) usize { return switch (u) { inline else => |v| v.len }; }
        \\fn length(u: U) usize {
        \\    const Tag = @typeInfo(U).@"union".tag_type.?;
        \\    const info = @typeInfo(Tag).@"enum";
        \\    inline for (info.field_names, info.field_values) |name, value| {
        \\        if (value == @backingInt(u)) return @field(u, name).len;
        \\    }
        \\    unreachable;
        \\}
        \\export fn run() u8 {
        \\    const u = U{ .c = "abc" };
        \\    return @intCast(length(u) + size(u));
        \\}
    , "run", 6);
}

test "fallible return dispatches a switch continue before wrapping the payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Op = enum { add, end };
        \\fn eval(code: []const Op) !i32 {
        \\    var i: usize = 0;
        \\    var n: i32 = 12;
        \\    return vm: switch (code[i]) {
        \\        .add => { n += 15; i += 1; continue :vm code[i]; },
        \\        .end => n,
        \\    };
        \\}
        \\export fn run() u8 { return @intCast(eval(&.{ .add, .add, .end }) catch return 1); }
    , "run", 42);
}

test "qualified union labels mix grouped and writable captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn run() u8 {
        \\    const Point = struct { x: u8, y: u8 };
        \\    const U = union(enum) { a: u32, c: Point, d, e: u32 };
        \\    var u = U{ .c = Point{ .x = 1, .y = 2 } };
        \\    const n = switch (u) {
        \\        U.a, U.e => |v| v,
        \\        U.c => |*p| blk: { p.*.x += 1; break :blk 40; },
        \\        U.d => 8,
        \\    };
        \\    if (u.c.x != 2) return 1;
        \\    const other = U{ .e = 2 };
        \\    const m = switch (other) { .a, U.e => |v| v, else => 0 };
        \\    return @intCast(n + m);
        \\}
    , "run", 42);
}

test "inline integer switch captures index reflected field types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { a: u32, b: ?u32 };
        \\fn optional(comptime T: type, n: usize) !bool {
        \\    const fields = @typeInfo(T).@"struct".field_types;
        \\    return switch (n) {
        \\        inline 0, 1 => |i| @typeInfo(fields[i]) == .optional,
        \\        else => return error.Bounds,
        \\    };
        \\}
        \\export fn run() u8 {
        \\    if (optional(Pair, 0) catch return 1) return 2;
        \\    if (!(optional(Pair, 1) catch return 3)) return 4;
        \\    _ = optional(Pair, 2) catch return 42;
        \\    return 5;
        \\}
    , "run", 42);
}

test "record switch capture preserves input slice provenance" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const View = struct { bytes: []const u8 };
        \\const Input = struct { choice: union(enum) { view: View, text: []const u8 } };
        \\fn select(input: Input) View {
        \\    const result = switch (input.choice) {
        \\        .view => |v| v,
        \\        .text => |t| View{ .bytes = t },
        \\    };
        \\    return result;
        \\}
        \\
    ;
    try tests.checkSource(&s, source ++
        \\export fn run() u8 {
        \\    var buf = [_]u8{1};
        \\    const a = select(.{ .choice = .{ .view = .{ .bytes = &buf } } });
        \\    const b = select(.{ .choice = .{ .text = "!" } });
        \\    buf[0] = 9;
        \\    return a.bytes[0] + b.bytes[0];
        \\}
    , "run", 42);
    try tests.checkCompileOnly(&s, source ++
        \\fn escape() View {
        \\    var buf = [_]u8{42};
        \\    const v = select(.{ .choice = .{ .view = .{ .bytes = &buf } } });
        \\    return v;
        \\}
        \\export fn run() u8 { return escape().bytes[0]; }
    , "run");
}

test "inline try in a wide optional switch distinguishes failure from null" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(bad: bool) !void { if (bad) return error.Bad; }
        \\inline fn pick(k: u8, bad: bool) !u8 {
        \\    const n: ?u64 = switch (k) {
        \\        0 => null,
        \\        1 => one: { try check(bad); break :one 11; },
        \\        else => two: { try check(bad); break :two 22; },
        \\    };
        \\    return @intCast(n orelse 3);
        \\}
        \\fn call(k: u8, bad: bool) u8 { return pick(k, bad) catch 7; }
        \\export fn start() u8 {
        \\    if (call(0, true) != 3 or call(1, false) != 11 or call(2, false) != 22) return 1;
        \\    return call(1, true) + call(2, true);
        \\}
    , "start", 14);
}

test "returned switch prong computes locals between guarded record breaks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Color = struct { n: u32 };
        \\fn sample(mode: u8, x: u32) Color {
        \\    const other = Color{ .n = 0 };
        \\    return switch (mode) {
        \\        0 => blk: {
        \\            const lo = Color{ .n = 10 };
        \\            if (x <= 10) break :blk lo;
        \\            const hi = Color{ .n = 20 };
        \\            if (x >= 20) break :blk hi;
        \\            const mid = Color{ .n = x };
        \\            break :blk mid;
        \\        },
        \\        else => other,
        \\    };
        \\}
        \\export fn start() u32 { return sample(0, 1).n + sample(0, 12).n + sample(0, 25).n; }
    , "start", 42);
}

test "typed union switch joins a record literal, capture and call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Size = struct { w: u32, h: u32 };
        \\const Hint = union(enum) { inherit, exact: Size, width: u32 };
        \\fn scaled(w: u32) Size { return .{ .w = w, .h = 2 * w }; }
        \\fn area(hint: *const Hint) u32 {
        \\    const size: Size = switch (hint.*) {
        \\        .inherit => Size{ .w = 2, .h = 5 },
        \\        .exact => |s| s,
        \\        .width => |w| scaled(w),
        \\    };
        \\    return size.w * size.h;
        \\}
        \\export fn start() u32 {
        \\    var hint: Hint = .inherit;
        \\    const a = area(&hint);
        \\    hint = .{ .exact = .{ .w = 7, .h = 2 } };
        \\    const b = area(&hint);
        \\    hint = .{ .width = 3 };
        \\    return a + b + area(&hint);
        \\}
    , "start", 42);
}

test "an inline record switch propagates try from a case or the fallback" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { x: u8, y: u8 };
        \\fn read(x: u8) error{Bad}!R {
        \\    if (x == 0) return error.Bad;
        \\    return .{ .x = x, .y = 2 };
        \\}
        \\inline fn inner(k: u8, x: u8) error{Bad}!u8 {
        \\    const r = switch (k) {
        \\        0 => try read(x),
        \\        1 => R{ .x = 9, .y = 3 },
        \\        else => try read(x),
        \\    };
        \\    return r.x + r.y;
        \\}
        \\fn f(k: u8, x: u8) error{Bad}!u8 { return inner(k, x); }
        \\export fn start() u8 {
        \\    if ((f(0, 0) catch 7) != 7 or (f(2, 0) catch 9) != 9) return 1;
        \\    return (f(0, 8) catch 0) + (f(1, 0) catch 0) + (f(2, 18) catch 0);
        \\}
    , "start", 42);
}

test "a nested switch prong initializes the outer record destination" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { x: u8, y: u8 };
        \\fn f(k: u8, v: bool) u8 {
        \\    const r: R = switch (k) {
        \\        9 => .{ .x = k, .y = 2 },
        \\        else => switch (v) {
        \\            true => .{ .x = 11, .y = 3 },
        \\            false => .{ .x = 13, .y = 4 },
        \\        },
        \\    };
        \\    return r.x + r.y;
        \\}
        \\export fn start() u8 {
        \\    if (f(1, true) != 14 or f(2, false) != 17) return 1;
        \\    return f(9, false) + 31;
        \\}
    , "start", 42);
}

test "record switch initializer joins live arms and returns from terminal arms" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Key = struct { code: u8, extra: u8 = 1 };
        \\const Result = struct { n: u8 };
        \\inline fn parse(c: u8) Result {
        \\    const key: Key = switch (c) {
        \\        0 => return .{ .n = 2 },
        \\        1 => .{ .code = 10 },
        \\        2 => .{ .code = 20 },
        \\        else => { return .{ .n = 8 }; },
        \\    };
        \\    return .{ .n = key.code + key.extra };
        \\}
        \\fn run(c: u8) u8 { return parse(c).n; }
        \\export fn start() u8 {
        \\    if (run(0) != 2 or run(3) != 8) return 1;
        \\    if (run(1) != 11 or run(2) != 21) return 2;
        \\    return parse(0).n + parse(1).n + parse(2).n + parse(3).n;
        \\}
    , "start", 42);
}

test "catch switch in an argument can skip the call and break to a value label" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(n: u8) error{End,Other}!u8 {
        \\    if (n == 1) return error.End;
        \\    if (n == 2) return error.Other;
        \\    return n;
        \\}
        \\fn check(n: u8, calls: *u8) error{Invalid}!u8 {
        \\    calls.* += 1;
        \\    if (n == 3) return error.Invalid;
        \\    return n;
        \\}
        \\fn run(n: u8, calls: *u8) error{End,Other}!bool {
        \\    return done: {
        \\        _ = check(read(n) catch |err| switch (err) {
        \\            error.End => break :done false,
        \\            else => return err,
        \\        }, calls) catch break :done false;
        \\        break :done true;
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var calls: u8 = 0;
        \\    if (!(run(0, &calls) catch return 1)) return 2;
        \\    if (run(1, &calls) catch return 3) return 4;
        \\    if (run(3, &calls) catch return 5) return 6;
        \\    _ = run(2, &calls) catch return if (calls == 2) 42 else 7;
        \\    return 8;
        \\}
    , "start", 42);
}

test "inline pointer catch separates a label break from returns and fallthrough" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn peek(p: *[2]u8, n: u8) error{End,Other}!*[2]u8 {
        \\    if (n == 1) return error.End;
        \\    if (n == 2) return error.Other;
        \\    return p;
        \\}
        \\inline fn run(n: u8) u8 {
        \\    var bytes = [2]u8{ 1, 20 };
        \\    var result: u8 = 10;
        \\    done: {
        \\        const p = peek(&bytes, n) catch |err| switch (err) {
        \\            error.End => break :done,
        \\            else => return 12,
        \\        };
        \\        if (p[1] == 20 and n == 0) return 20;
        \\        result = 7;
        \\    }
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    if (run(0) != 20 or run(1) != 10) return 1;
        \\    if (run(2) != 12 or run(3) != 7) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "record assignment checks the selected switch value across a dead continue" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { x: u8 };
        \\const Pair = struct { r: R };
        \\fn make(comptime b: bool) u8 {
        \\    var a: Pair = undefined;
        \\    inline for (0..1) |_| {
        \\        a.r = switch (b) { true => R{ .x = 42 }, false => continue };
        \\    }
        \\    return a.r.x;
        \\}
        \\export fn start() u8 { return make(true); }
    , "start", 42);
}

test "switch assignment replaces a union using its previous payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = union(enum) { left: u8, right: u8, stop };
        \\const Box = struct { next: State };
        \\fn step(input: State, boxes: []const Box, b: State) u8 {
        \\    var state = input;
        \\    state = switch (state) {
        \\        .left => |n| boxes[n].next,
        \\        .right => b,
        \\        .stop => return 1,
        \\    };
        \\    return switch (state) { .left => |n| n, .right => |n| n + 10, .stop => 0 };
        \\}
        \\export fn start() u8 {
        \\    const a = State{ .right = 7 };
        \\    const b = State{ .left = 25 };
        \\    const boxes = [_]Box{ .{ .next = .stop }, .{ .next = .{ .right = 7 } } };
        \\    if (step(.stop, &boxes, b) != 1) return 0;
        \\    return step(.{ .left = 1 }, &boxes, b) + step(a, &boxes, b);
        \\}
    , "start", 42);
}

test "builtin mode compares with qualified Optimize tags and deprecated aliases" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const builtin = @import("builtin");
        \\const std = @import("std");
        \\export fn start() u8 {
        \\    if (std.lang.Optimize.fast == builtin.mode) return 1;
        \\    if (std.lang.Optimize.debug != builtin.mode) return 2;
        \\    if (builtin.mode == std.builtin.OptimizeMode.Debug) return 42;
        \\    return 3;
        \\}
    , "start", 42);
}

test "builtin mode switch resolves legacy Optimize aliases to their tags" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const builtin = @import("builtin");
        \\fn good() u8 { return 42; }
        \\fn bad() u8 { return 1; }
        \\export fn start() u8 { return pick(); }
        \\const pick = switch (builtin.mode) {
        \\    .Debug => good,
    ;
    try tests.checkSource(&s, source ++ ".ReleaseFast, .ReleaseSafe, .ReleaseSmall => bad };", "start", 42);
    try testing.expectError(error.UnsupportedExpression, s.compile(source ++ ".debug, .safe, .fast, .small => bad };", "start"));
}

test "inline pointer capture preserves ordinary union specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Choice(comptime n: comptime_int) type {
        \\    return union {
        \\        data: Data, other: struct { x: u32 },
        \\        const Data = struct { bytes: [n]u8 };
        \\    };
        \\}
        \\const Item = union(enum) { a: Choice(2), b: Choice(4) };
        \\const Box = struct { prefix: u64, item: Item };
        \\fn write(box: *Box) u8 {
        \\    switch (box.item) {
        \\        inline else => |*p| {
        \\            const d = &p.data;
        \\            const P = @TypeOf(p.*);
        \\            d.bytes[1] = 38;
        \\            return @sizeOf(P.Data);
        \\        },
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var box: Box = .{ .prefix = 0, .item = .{ .b = .{ .data = .{ .bytes = .{ 0, 0, 0, 0 } } } } };
        \\    const size = write(&box);
        \\    return size + box.item.b.data.bytes[1];
        \\}
    , "start", 42);
}

test "nested switch breaks join union values from inline pointer captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Input = union(enum) { a: u8, b: u8 };
        \\const Payload = union { n: u8, other: u32 };
        \\const Output = union(enum) { b: Payload, a: Payload };
        \\fn read(left: bool, mode: u8) u8 {
        \\    var x: Input = .{ .b = 7 };
        \\    if (left) x = .{ .a = 3 };
        \\    const y = out: switch (x) {
        \\        inline else => |*p, tag| switch (mode) {
        \\            0 => {
        \\                p.* += 1;
        \\                break :out @unionInit(Output, @tagName(tag), .{ .n = p.* });
        \\            },
        \\            1 => {
        \\                const n = p.* + 2;
        \\                break :out @unionInit(Output, @tagName(tag), .{ .n = n });
        \\            },
        \\            else => unreachable,
        \\        },
        \\    };
        \\    return switch (y) { .a => |v| v.n + 10, .b => |v| v.n };
        \\}
        \\export fn answer() u8 {
        \\    if (read(true, 0) != 14 or read(true, 1) != 15) return 1;
        \\    if (read(false, 0) != 8 or read(false, 1) != 9) return 2;
        \\    return 0;
        \\}
    , "answer", 0);
}

test "switch initializes a qualified packed result from a literal or capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Border = struct {
        \\    where: union(enum) { none, all, other: Locations } = .none,
        \\    const Locations = packed struct { top: bool = false, left: bool = false };
        \\};
        \\fn read(b: Border) u8 {
        \\    const loc: Border.Locations = switch (b.where) {
        \\        .none => return 1,
        \\        .all => .{ .top = true, .left = true },
        \\        .other => |loc| loc,
        \\    };
        \\    return if (loc.top) 40 else if (loc.left) 1 else 0;
        \\}
        \\export fn start() u8 {
        \\    return read(.{}) + read(.{ .where = .all }) + read(.{ .where = .{ .other = .{ .left = true } } });
        \\}
    , "start", 42);
}

test "switch joins arrays of slices from a declaration and a union capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Border = struct {
        \\    glyphs: union(enum) { plain, custom: [2][]const u8 } = .plain,
        \\    const plain: [2][]const u8 = .{ "AB", "C" };
        \\};
        \\fn read(b: Border) u8 {
        \\    const glyphs = switch (b.glyphs) {
        \\        .plain => Border.plain,
        \\        .custom => |custom| custom,
        \\    };
        \\    return glyphs[1][0];
        \\}
        \\export fn start() u8 {
        \\    return read(.{}) + read(.{ .glyphs = .{ .custom = .{ "d", "E" } } });
        \\}
    , "start", 'C' + 'E');
}

test "switch destructure infers a nested field after its arm initializes the record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { ast: struct { token: u32 } };
        \\fn value(flag: bool, item: Item) u8 {
        \\    const Kind = enum { decl, field };
        \\    const kind: Kind, const token = switch (flag) {
        \\        true => blk: {
        \\            var full = item;
        \\            full.ast.token += 1;
        \\            break :blk .{ .field, full.ast.token };
        \\        },
        \\        false => .{ .decl, @as(u32, 2) },
        \\    };
        \\    return if (kind == .field) @intCast(token) else @intCast(token + 1);
        \\}
        \\export fn start() u8 {
        \\    const item: Item = .{ .ast = .{ .token = 38 } };
        \\    return value(true, item) + value(false, item);
        \\}
    , "start", 42);
}

test "loop switch destructure copies a mutable record and preserves its enum peer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct {
        \\    n: u8,
        \\    fn add(r: *R, x: u8) void { r.n += x; }
        \\};
        \\const Kind = enum(u8) { a = 3, b = 4 };
        \\fn run(k: u8) u8 {
        \\    var original = R{ .n = 15 };
        \\    original.add(1);
        \\    const a: Kind = @fromBackingInt(@as(u8, 3));
        \\    while (true) {
        \\        var item, const extra = out: switch (k) {
        \\            0 => .{ original, a },
        \\            else => {
        \\                const b: Kind = @fromBackingInt(@as(u8, 4));
        \\                break :out .{ R{ .n = 19 }, b };
        \\            },
        \\        };
        \\        item.add(@intFromEnum(extra));
        \\        if (original.n == 16) return item.n;
        \\        break;
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    if (run(0) != 19) return 0;
        \\    return run(1) + 19;
        \\}
    , "start", 42);
}

test "loop switch captures the payload and tag of a grouped union slice element" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { skip, add: u8, sub: u8 };
        \\const View = struct { items: []Item };
        \\fn sum(buf: []u8) u8 {
        \\    const items: []Item = @ptrCast(buf);
        \\    items[0] = .{ .add = 47 };
        \\    items[1] = .{ .skip = {} };
        \\    items[2] = .{ .sub = 5 };
        \\    const v = View{ .items = items };
        \\    return read(&v);
        \\}
        \\fn read(v: *const View) u8 {
        \\    var total: u8 = 0;
        \\    var i: usize = 0;
        \\    while (i < v.items.len) : (i += 1) {
        \\        switch (v.items[i]) {
        \\            .skip => continue,
        \\            .add, .sub => |n, tag| {
        \\                if (tag == .add) total += n else total -= n;
        \\            },
        \\        }
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 {
        \\    var buf: [6]u8 = undefined;
        \\    return sum(&buf);
        \\}
    , "start", 42);
}

test "a union switch selects a static record pointer for a returned field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = union(enum) { idle, count: u8, done };
        \\const Table = struct { n: u8 };
        \\const Item = struct { table: *const Table };
        \\fn make(flag: bool) Item {
        \\    const state: State = if (flag) .{ .count = 12 } else .idle;
        \\    return .{ .table = switch (state) {
        \\        .idle => &.{ .n = 9 },
        \\        .count => &.{ .n = 4 },
        \\        .done => unreachable,
        \\    } };
        \\}
        \\export fn start() u8 {
        \\    const a = make(false);
        \\    const b = make(true);
        \\    return a.table.n * 10 + b.table.n;
        \\}
    , "start", 94);
}

test "a discarded catch switch can break from a guarded value block" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(n: u8) error{Failed}!usize {
        \\    if (n == 1) return error.Failed;
        \\    return n;
        \\}
        \\fn close(n: u8) bool {
        \\    return blk: {
        \\        if (n == 0) break :blk true;
        \\        _ = read(n) catch |err| switch (err) { error.Failed => break :blk true };
        \\        break :blk n == 3;
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (!close(0) or !close(1) or close(2) or !close(3)) return 0;
        \\    return 42;
        \\}
    , "start", 42);
}

test "union switch expression captures the whole union on an else return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { ok: u8, bad: u16, empty };
        \\fn other(x: U) u8 { return switch (x) { .bad => |n| @intCast(n), else => 3 }; }
        \\fn make(x: u8) U {
        \\    if (x == 0) return .empty;
        \\    if (x > 10) return .{ .bad = x };
        \\    return .{ .ok = x };
        \\}
        \\fn read(x: u8) u8 {
        \\    const n = switch (make(x)) { .ok => |v| v, else => |u| { return other(u); } };
        \\    return n + 10;
        \\}
        \\export fn start() u8 {
        \\    return read(5) + read(21) + read(0);
        \\}
    , "start", 39);
}

test "a union switch arm yields a record from a catch switch or returns its mapped error" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Handle = union(enum) { file: File, dir: File };
        \\const Stat = struct { x: u8, y: u32 };
        \\const File = struct {
        \\    n: u8,
        \\    fn stat(f: File) error{Canceled, Bad}!Stat {
        \\        if (f.n == 0) return error.Bad;
        \\        if (f.n == 1) return error.Canceled;
        \\        return .{ .x = f.n, .y = 20 };
        \\    }
        \\};
        \\fn check(h: Handle) error{Canceled, Fail}!u8 {
        \\    const v = switch (h) {
        \\        .file => |f| f.stat() catch |err| switch (err) { error.Canceled => |e| return e, else => return error.Fail },
        \\        .dir => |d| d.stat() catch |err| switch (err) { error.Canceled => |e| return e, else => return error.Fail },
        \\    };
        \\    return v.x + @as(u8, @intCast(v.y));
        \\}
        \\fn run(h: Handle) u8 {
        \\    return check(h) catch |err| switch (err) { error.Canceled => 4, error.Fail => 6 };
        \\}
        \\export fn start() u8 {
        \\    if (run(.{ .file = .{ .n = 0 } }) != 6) return 1;
        \\    if (run(.{ .dir = .{ .n = 1 } }) != 4) return 2;
        \\    return run(.{ .file = .{ .n = 22 } });
        \\}
    , "start", 42);
}

test "comptime switch continues past an uninhabited union field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn count(comptime T: type) usize {
        \\    const u = @typeInfo(T).@"union";
        \\    var n = 0;
        \\    for (u.field_names, u.field_types) |_, F| {
        \\        switch (F) {
        \\            noreturn => continue,
        \\            else => {},
        \\        }
        \\        n += 1;
        \\    }
        \\    return n;
        \\}
        \\export fn start() usize {
        \\    const U = union(enum(u2)) { a: u64, b: noreturn, c: void };
        \\    return comptime count(U);
        \\}
    , "start", 2);
}

test "switch on a reflected union tag returns immutable enum slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum(u8)) {
        \\    a: u8, b: u16,
        \\    pub const Tag = @typeInfo(U).@"union".tag_type.?;
        \\};
        \\const E = enum(u8) { first = 17, second = 25 };
        \\fn select(t: U.Tag) []const E {
        \\    return switch (t) { .a => &.{.first}, .b => &.{.second, .first} };
        \\}
        \\export fn start() u8 {
        \\    const a = select(.a);
        \\    const b = select(.b);
        \\    if (a.len != 1 or b.len != 2 or b[1] != .first) return 0;
        \\    return @backingInt(a[0]) + @backingInt(b[0]);
        \\}
    , "start", 42);
}

test "a runtime switch initializes a qualified union with an explicit tag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u8) { small = 4, large = 7, number = 3 };
        \\const Item = struct {
        \\    const Value = union(Kind) { small: void, large: void, number: u8 };
        \\};
        \\fn read(kind: Kind, n: u8) u8 {
        \\    const value: Item.Value = switch (kind) {
        \\        inline else => |tag| @unionInit(Item.Value, @tagName(tag), {}),
        \\        .number => blk: {
        \\            const sum = n + 3;
        \\            break :blk .{ .number = sum };
        \\        },
        \\    };
        \\    return switch (value) { .small => 1, .large => 6, .number => |x| x };
        \\}
        \\export fn start() u8 {
        \\    if (read(.small, 0) != 1 or read(.large, 0) != 6) return 0;
        \\    return read(.number, 39);
        \\}
    , "start", 42);
}

test "grouped captures resolve repeated qualified enum payloads" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Types = struct { const E = enum { a, b }; };
        \\const U = union(enum) { one: Types.E, two: Types.E, none };
        \\fn read(u: U) ?Types.E { return switch (u) { .one, .two => |e| e, .none => null }; }
        \\export fn start() u8 { if (read(.{ .one = .a }).? != .a or read(.{ .two = .b }).? != .b) return 1; return 42; }
    , "start", 42);
}

test "inline union initialization recovers each variant's parent pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum { a, b };
        \\const Base = struct { tag: Tag };
        \\const A = struct { base: Base, n: u8 };
        \\const B = struct { n: u8, base: Base };
        \\const U = union(Tag) { a: *A, b: *B };
        \\fn unwrap(base: *Base) U {
        \\    return switch (base.tag) {
        \\        inline else => |tag| @unionInit(U, @tagName(tag), @alignCast(@fieldParentPtr("base", base))),
        \\    };
        \\}
        \\fn read(first: *Base, last: *Base) u8 {
        \\    var saved: *A = undefined;
        \\    again: switch (unwrap(first)) {
        \\        .a => |ptr| { saved = ptr; continue :again unwrap(last); },
        \\        .b => break :again,
        \\    }
        \\    return saved.n;
        \\}
        \\export fn start() u8 {
        \\    var a = A{ .base = .{ .tag = .a }, .n = 17 };
        \\    var b = B{ .base = .{ .tag = .b }, .n = 25 };
        \\    if (read(&a.base, &b.base) != 17) unreachable;
        \\    return unwrap(&a.base).a.n + unwrap(&b.base).b.n;
        \\}
    , "start", 42);
}

test "nested inline switch joins tagged union payloads and discriminants" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum(u2)) { a: u64, b: u64, c: noreturn };
        \\const E = enum(u2) { a, b };
        \\fn make(comptime T: type, tag: E, n: u64) T {
        \\    return if (T == U) switch (tag) {
        \\        inline else => |t| @unionInit(T, @tagName(t), n),
        \\    } else unreachable;
        \\}
        \\export fn start() u64 {
        \\    const x = make(U, .b, 37);
        \\    const y = make(U, .a, 5);
        \\    return x.b + y.a;
        \\}
    , "start", 42);
}

test "switch captures an inferred optional record pointer from calls and null" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Model = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\const Data = struct {
        \\    const alpha: Model = .{ .n = 17 };
        \\    const beta: Model = .{ .n = 25 };
        \\};
        \\fn a() ?*const Model { return &Data.alpha; }
        \\fn b() ?*const Model { return &Data.beta; }
        \\fn wrong() ?*const Other { return null; }
        \\export fn start() u8 { return choose(1) + choose(2) + choose(3); }
        \\fn choose(which: u8) u8 {
        \\    if (switch (which) {
    ;
    const tail = "}) |m| return m.n; return 0; }";
    try tests.checkSource(&s, head ++ "1 => a(), 2 => b(), else => null," ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "3 => null, 1 => a(), else => b()," ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "1 => null, else => b()," ++ tail, "start", 50);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "1 => a(), 2 => wrong(), else => null," ++ tail, "start"));
}

test "returned switch checks nested conditional addresses against the optional pointer result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Model = struct { n: u8 };
        \\const Data = struct {
        \\    const alpha: Model = .{ .n = 17 };
        \\    const beta: Model = .{ .n = 25 };
        \\};
        \\fn read(k: u8, b: bool) u8 {
        \\    if (select(k, b)) |m| return m.n;
        \\    return 0;
        \\}
        \\export fn start() u8 { return read(1, true) + read(2, false) + read(3, false); }
        \\fn select(k: u8, b: bool) ?*
    ;
    const tail =
        \\Model {
        \\    return switch (k) {
        \\        1 => &Data.alpha,
        \\        2 => if (b) &Data.alpha else &Data.beta,
        \\        else => null,
        \\    };
        \\}
    ;
    try tests.checkSource(&s, head ++ "const " ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ tail, "start"));
}

test "comptime enum switch selects runtime minima" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Unit = enum { small, large };
        \\fn scale(n: u64, comptime unit: Unit) u8 {
        \\    const labels = " abcdefgh";
        \\    const value = switch (unit) {
        \\        .small => @min(n / comptime divisor(), labels.len - 1),
        \\        .large => @min(n / 10, labels.len - 1),
        \\    };
        \\    return @intCast(value);
        \\}
        \\fn divisor() comptime_int { return 9; }
        \\export fn start() u8 {
        \\    return 10 * scale(45, .small) + scale(45, .large);
        \\}
    , "start", 54);
}

test "switch joins a slice with the result of a catch switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn tail(buf: []u8) error{Short}![]u8 {
        \\    if (buf.len < 2) return error.Short;
        \\    return buf[1..];
        \\}
        \\fn pick(n: usize) u8 {
        \\    var buf = [_]u8{ 3, 7, 9 };
        \\    const s = switch (n) {
        \\        1 => buf[0..n],
        \\        else => tail(&buf) catch |err| switch (err) {
        \\            error.Short => unreachable,
        \\        },
        \\    };
        \\    return s[0] + @as(u8, @intCast(s.len));
        \\}
        \\export fn start() u8 { return 10 * pick(1) + pick(2); }
    , "start", 49);
}

test "inferred switch executes stores before continuing the enclosing loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn scan(bytes: []const u8) u8 {
        \\    var total: u8 = 0;
        \\    for (bytes) |c| {
        \\        const n = switch (c) {
        \\            '0'...'9' => |d| d - '0',
        \\            '+' => { total += 10; continue; },
        \\            '!' => return total,
        \\            else => { total += 20; continue; },
        \\        };
        \\        total += n;
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u8 { return scan("5+x7!8"); }
    , "start", 42);
}

test "a switch expression lends the surviving enum payload after an early return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Len = enum(u64) { first, second, _ };
        \\const State = union(enum) { ready, len: Len, done };
        \\const Reader = struct { state: State };
        \\fn update(r: *
    ;
    const tail =
        \\ Reader) error{End}!u8 {
        \\    const ptr = switch (r.state) {
        \\        .ready => return error.End,
        \\        .len => |*x| x,
        \\        else => unreachable,
        \\    };
        \\    ptr.* = .second;
        \\    return 40;
        \\}
        \\export fn start() u8 {
        \\    var r = Reader{ .state = .{ .len = .first } };
        \\    const n = update(&r) catch return 0;
        \\    if (r.state.len != .second) return 1;
        \\    r.state = .ready;
        \\    return update(&r) catch n + 2;
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const" ++ tail, "start"));
}

test "labeled switch arm evaluates its void break operand after continue guards" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn add(n: *u8, x: u8) error{Zero}!void {
        \\    if (x == 0) return error.Zero;
        \\    n.* += x;
        \\}
        \\fn run(limit: u8) u8 {
        \\    var n: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < limit) : (i += 1) {
        \\        switch (i) {
        \\            1 => n += 10,
        \\            else => arm: {
        \\                if (i == 0) continue;
        \\                const x = i * 2;
        \\                break :arm add(&n, x) catch unreachable;
        \\            },
        \\        }
        \\        n += 1;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return run(4); }
    , "start", 23);
}

test "type switch distinguishes same layout record parameters" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = extern struct { a: u8 };
        \\const B = extern struct { b: u8 };
        \\fn read(comptime T: type, header: T) u8 {
        \\    switch (T) {
        \\        A => return header.a,
        \\        else => return header.b,
        \\    }
        \\}
        \\export fn start() u8 { return read(A, .{ .a = 40 }) + read(B, .{ .b = 2 }); }
    , "start", 42);
}

test "typed switch destructure selects direct tuple stores" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const order = @import("builtin").target.cpu.arch.endian();
        \\fn read(bytes: []const u8) u8 { return bytes[bytes.len - 4]; }
        \\export fn start() u8 {
        \\    const x: u32 = 7;
        \\    const y: u64 = 0x2300000000;
        \\    const a: u32, const b: u64 = switch (order) {
        \\        .little => .{
    ;
    const tail =
        \\, y },
        \\        .big => .{ @byteSwap(x), @byteSwap(y) },
        \\    };
        \\    return read(@as([*]const u8, @ptrCast(&a))[0..4]) + read(@as([*]const u8, @ptrCast(&b))[0..8]);
        \\}
    ;
    try tests.checkSource(&s, head ++ " x" ++ tail, "start", 42);
    try testing.expectError(error.OutOfRange, s.compile(head ++ " 0x100000000" ++ tail, "start"));
}

test "undefined record payload selects the union arm before a field write" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Record = struct { bytes: [4]u8, port: u16 };
        \\const Address = union(enum) { other, ip: Record };
        \\export fn start() u16 {
        \\    var a: Address = .{ .ip =
    ;
    const suffix =
        \\    };
        \\    switch (a) {
        \\        .other => return 1,
        \\        .ip => a.ip.port = 1234,
        \\    }
        \\    return a.ip.port;
        \\}
    ;
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "true" ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ "undefined" ++ suffix, "start", 1234);
    try tests.checkSource(&s,
        \\const Record = struct { bytes: [4]u8, port: u16 };
        \\const Address = union(enum) { other, ip: Record };
        \\fn set(a: *Address, port: u16) void {
        \\    a.* = .{ .ip = undefined };
        \\    a.ip.port = port;
        \\}
        \\export fn start() u16 {
        \\    var a: Address = .other;
        \\    set(&a, 4321);
        \\    return a.ip.port;
        \\}
    , "start", 4321);
}

test "switch on a reflected error union payload type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn classify(comptime T: type) u8 {
        \\    switch (@typeInfo(T)) {
        \\        .error_union => |info| {
        \\            switch (info.payload) {
        \\                void, noreturn => return 7,
        \\                u32 => return 35,
        \\                else => @compileError("unexpected payload"),
        \\            }
        \\        },
        \\        else => @compileError("expected error union"),
        \\    }
        \\}
        \\export fn start() u8 { return classify(error{A}!void) + classify(error{B}!u32); }
    , "start", 42);
}

test "a switch capture supplies the start and length of an optional slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Span = struct { off: u32, len: u32 };
        \\const Range = union(enum) { none, some: Span };
        \\fn range(n: u32) Range {
        \\    return switch (n) { 0 => .none, else => .{ .some = .{ .off = n, .len = 2 } } };
        \\}
        \\fn get(n: u32, bytes: []const u8) ?[]const u8 {
        \\    return switch (range(n)) { .none => null, .some => |p| bytes[p.off..][0..p.len] };
        \\}
        \\export fn start() u8 {
        \\    if (get(0, "abc") != null) return 1;
        \\    const bytes = get(1, "a*!b") orelse return 2;
        \\    if (bytes.len != 2) return 3;
        \\    return bytes[0];
        \\}
    , "start", 42);
}

test "nested switch selects a void tag alongside a record payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct { key: struct {
        \\    a: enum(u8) { zero, _ },
        \\    b: enum(u8) { zero, one, _ },
        \\    pub const Value = union(enum) { none, ready, pair: Pair };
        \\    pub const Pair = struct { a: u8, b: u8 };
        \\    pub fn pick(k: @This()) Value {
        \\        return switch (k.a) {
        \\            .zero => switch (k.b) {
        \\                .zero => .none,
        \\                .one => .ready,
        \\                _ => unreachable,
        \\            },
        \\            _ => .{ .pair = .{ .a = @backingInt(k.a), .b = @backingInt(k.b) } },
        \\        };
        \\    }
        \\    pub fn get(k: @This()) u8 {
        \\        return switch (k.pick()) { .none => 1, .ready => 2, .pair => |p| p.a + p.b };
        \\    }
        \\} };
        \\fn pick(a: u8, b: u8) u8 {
        \\    const v: Outer = .{ .key = .{ .a = @fromBackingInt(a), .b = @fromBackingInt(b) } };
        \\    return v.key.get();
        \\}
        \\export fn start() u8 {
        \\    if (pick(0, 0) != 1 or pick(0, 1) != 2) return 0;
        \\    return pick(11, 31);
        \\}
    , "start", 42);
}

test "runtime switch selects sentinel arrays for a returned record field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Packet = extern struct {
        \\    code: [2:0]u8 = Codes.b,
        \\    pad: [1:4]u8 = @splat(6),
        \\    kind: Kind,
        \\    const Kind = enum(u8) { red, blue, green };
        \\    const Codes = struct {
        \\        const a = [_:0]u8{ 3, 7 };
        \\        const b = [_:0]u8{ 5, 9 };
        \\    };
        \\    fn make(k: Kind) Packet {
        \\        return .{ .kind = k, .code = switch (k) { .blue => Codes.a, else => Codes.b } };
        \\    }
        \\};
        \\export fn start() usize {
        \\    const x = Packet.make(.blue);
        \\    const y = Packet.make(.green);
        \\    return x.code[0] + y.code[1] + x.code[2] + x.pad[0] + y.pad[1];
        \\}
    , "start", 22);
}

test "enum block joins multiple guarded breaks before a labeled switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Status = enum { inexact, exact };
        \\const Mode = enum { keep, up, maybe };
        \\fn adjust(n: u32, mode: Mode) u32 {
        \\    var value = n;
        \\    const status: Status = blk: {
        \\        if (n < 2) {
        \\            value += 1;
        \\            break :blk .exact;
        \\        }
        \\        const rem = n % 2;
        \\        if (rem == 0) break :blk .exact;
        \\        choose: switch (mode) {
        \\            .keep => {},
        \\            .up => value += 1,
        \\            .maybe => if (n > 3) continue :choose .up,
        \\        }
        \\        break :blk .inexact;
        \\    };
        \\    return if (status == .exact) value else value + 10;
        \\}
        \\export fn start() u32 {
        \\    if (adjust(1, .up) != 2 or adjust(2, .up) != 2) return 1;
        \\    if (adjust(3, .maybe) != 13 or adjust(5, .maybe) != 16) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "factory method returns a nested record with an optional sibling pointer in a tagged union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn Box(comptime Key: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Item = struct { value: Key };
        \\        const Entry = struct {
        \\            key: Key,
        \\            owner: *Self,
        \\            state: union(enum) { found: ?*Item, removed },
        \\            fn matches(self: *Entry, item: ?*Item) bool {
        \\                return switch (self.state) { .found => |p| p == item, .removed => false };
        \\            }
        \\            fn check(self: *Entry, item: ?*Item) bool {
        \\                var current: ?*Item = undefined;
        \\                switch (self.state) { .found => |p| current = p, .removed => return false }
        \\                return current == item;
        \\            }
        \\        };
        \\        fn get(self: *Self, key: Key, item: ?*Item) Entry {
        \\            return Entry{ .key = key, .owner = self, .state = .{ .found = item } };
        \\        }
        \\    };
        \\}
        \\const B = Box(u8);
        \\const Other = Box(i8);
        \\const ItemType =
    ;
    const tail =
        \\.Item;
        \\export fn start() u8 {
        \\    var box = B{};
        \\    var items: [2]ItemType = undefined;
        \\    var entry = box.get(42, &items[0]);
        \\    if (!entry.matches(&items[0]) or entry.matches(&items[1])) return 1;
        \\    var empty = box.get(0, null);
        \\    if (!empty.matches(null)) return 2;
        \\    if (!entry.check(&items[0]) or !empty.check(null)) return 3;
        \\    entry.state = .removed;
        \\    if (entry.check(null)) return 4;
        \\    return entry.key;
        \\}
    ;
    try tests.checkSource(&s, head ++ " B" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ " Other" ++ tail, "start"));
}

test "a comptime switch takes the address of a field or a conditional record local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct {
        \\    n: u8,
        \\    fn bump(p: *Item) void { p.n += 2; }
        \\};
        \\const Box = struct { item: Item };
        \\fn make() !Item { return .{ .n = 23 }; }
        \\fn choose(comptime side: enum { left, right }) !u8 {
        \\    var box: Box = .{ .item = .{ .n = 9 } };
        \\    var item: Item = if (side == .right) try make() else undefined;
        \\    var p: *Item = switch (side) { .left => &box.item, .right => &item };
        \\    p.bump();
        \\    return if (side == .right) item.n else box.item.n;
        \\}
        \\export fn start() u8 {
        \\    return (choose(.left) catch return 1) + (choose(.right) catch return 2);
        \\}
    , "start", 36);
}

test "field stores follow a switched pointer across reassignment and respect pointee constness" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Item = struct { pad: u8, len: u8 };
        \\const Box = struct { item: Item };
        \\fn choose(comptime side: enum { left, right }) u8 {
        \\    var box: Box = .{ .item = .{ .pad = 5, .len = 9 } };
        \\    var item: Item = .{ .pad = 3, .len = 23 };
        \\    var p: *
    ;
    const tail =
        \\Item = switch (side) { .left => &box.item, .right => &item };
        \\    p.len += 2;
        \\    const before = item.len;
        \\    p = &item;
        \\    p.len = 31;
        \\    return box.item.len * 2 + before + item.len;
        \\}
        \\export fn start() u8 {
        \\    if (choose(.left) != 76) return 0;
        \\    return choose(.right);
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 74);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ tail, "start"));
    try testing.expectEqualStrings("cannot assign to constant", s.diagnostic.?.reason.lowering);
}

test "catch unreachable on a switch joins plain and fallible records only on success" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const R = struct { n: u32, m: u32 };
        \\fn make(n: u32) error{Bad}!R {
        \\    if (n == 0) return error.Bad;
        \\    return .{ .n = n, .m = 3 };
        \\}
        \\fn plain(n: u32) R { return .{ .n = n, .m = 4 }; }
        \\fn pick(n: u32, flag: bool) R {
        \\    return switch (n) {
        \\        0 => plain(11),
        \\        else => switch (n) {
        \\            1 => if (flag) make(n) else plain(5),
        \\            else => make(n - 2),
        \\        },
        \\    } catch unreachable;
        \\}
        \\export fn start() u32 { return pick(0, false).n + pick(1, true).m * 10 + pick(1, false).n + pick(9, false).n; }
        \\export fn bad() u32 { return pick(2, true).n; }
    ;
    try tests.checkSource(&s, source, "start", 53);
    try tests.checkSource(&s, source, "bad", error.ReachedUnreachable);
}

test "a runtime for expression in a switch arm yields the break or exhaustion tag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { one, two, other };
        \\fn check(n: u8, items: []const u8) u8 {
        \\    const k: Kind = switch (n) {
        \\        1 => .one,
        \\        2 => for (items) |item| {
        \\            if (item == 7) break .other;
        \\        } else .two,
        \\        else => .other,
        \\    };
        \\    return switch (k) { .one => 1, .two => 2, .other => 3 };
        \\}
        \\export fn start() u8 { return check(1, "\x07") * 100 + check(2, "a") * 10 + check(2, "a\x07"); }
    , "start", 123);
}

test "loop switch breaks initialize a labeled record and skip its tail" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u32, bytes: []const u8 };
        \\fn pick(input: []const u8, hits: *u32) u32 {
        \\    var i = input.len;
        \\    const result: R = out: {
        \\        var last: R = .{ .n = 3, .bytes = "abc" };
        \\        while (i > 0) {
        \\            i -= 1;
        \\            const item: R = .{ .n = input[i], .bytes = input[i..] };
        \\            switch (input[i]) {
        \\                0 => continue,
        \\                1 => break :out item,
        \\                2 => if (i != 0) { break :out .{ .n = 9, .bytes = item.bytes }; },
        \\                else => last = item,
        \\            }
        \\        }
        \\        hits.* += 1;
        \\        break :out last;
        \\    };
        \\    return result.n * 10 + @as(u32, @intCast(result.bytes.len));
        \\}
        \\export fn start() u32 {
        \\    var hits: u32 = 0;
        \\    const a = pick("", &hits);
        \\    const b = pick(&.{ 2, 1, 0 }, &hits);
        \\    const c = pick(&.{ 1, 2 }, &hits);
        \\    const d = pick(&.{ 4, 0 }, &hits);
        \\    return hits * 1000 + a + b + c + d;
        \\}
    , "start", 2178);
}

test "returned switch prongs keep deferred actions local to their label" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(bad: bool) error{Bad}!u8 {
        \\    if (bad) return error.Bad;
        \\    return 7;
        \\}
        \\fn mark(hits: *u32) void { hits.* += 10; }
        \\fn pick(n: u8, hits: *u32) error{Bad}!u8 {
        \\    return switch (n) {
        \\        1, 2 => blk: {
        \\            const bad = n == 2;
        \\            defer mark(hits);
        \\            break :blk try get(bad);
        \\        },
        \\        else => try get(n == 3),
        \\    };
        \\}
        \\export fn start() u32 {
        \\    var hits: u32 = 0;
        \\    const a = pick(0, &hits) catch return 1;
        \\    const b = pick(1, &hits) catch return 2;
        \\    const c = pick(2, &hits) catch 3;
        \\    const d = pick(3, &hits) catch 4;
        \\    return hits * 100 + a + b + c + d;
        \\}
    , "start", 2021);
}

test "switch joins optional records, null and a concrete fallback by nominal identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const R = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\const Mode = enum { a, b, c, d };
        \\fn maybe(flag: bool) ?R { if (flag) return .{ .n = 10 }; return null; }
        \\export fn start() u8 { return get(.a, true) + get(.b, true) + get(.c, false) + get(.d, true); }
        \\fn get(m: Mode, flag: bool) u8 {
        \\    const r = switch (m) {
        \\        .a => maybe(flag),
        \\        .b => null,
        \\        .c => if (flag) maybe(true) else null,
        \\        .d =>
    ;
    const tail = "{ .n = 20 }, } orelse R{ .n = 1 }; return r.n; }";
    try tests.checkSource(&s, source ++ " R" ++ tail, "start", 32);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ " Other" ++ tail, "start"));
}

test "switch captures a qualified enum from an optional union slot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const H = struct { const E = enum { a, b }; };
        \\const Other = enum { a, b };
        \\const U = union(enum) { none: void, val: H.E };
        \\const Q = struct { item: ?U = null };
        \\export fn start() u8 {
        \\    var q: Q = .{};
        \\    q.item = .{ .val = H.E.b };
        \\    return run(q);
        \\}
        \\fn run(opt: Q) u8 {
        \\    if (opt.item) |v| switch (v) {
        \\        .none => {},
        \\        .val => |e| return if (e ==
    ;
    const tail = ".b) 42 else 0, }; return 1; }";
    try tests.checkSource(&s, source ++ " H.E" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ " Other" ++ tail, "start"));
}

test "a parameter reflects an anonymous union payload through a re-export" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Api = @import("api.zig");
        \\noinline fn read(label: @FieldType(Api.Decl, "label")) u8 {
        \\    return label.ident + @as(u8, @intCast(label.block));
        \\}
        \\fn run(d: Api.Decl) u8 {
        \\    return switch (d) { .label => |payload| read(payload), else => 0 };
        \\}
        \\export fn start() u8 { return run(.{ .label = .{ .ident = 10, .block = 32 } }); }
        },
        .{ .path = "api.zig", .bytes =
        \\pub const Decl = @import("model.zig").Decl;
        },
        .{ .path = "model.zig", .bytes =
        \\const Ast = @import("ast.zig");
        \\pub const Decl = union(enum) { label: struct { ident: Ast.Token, block: Ast.Index }, other };
        },
        .{ .path = "ast.zig", .bytes =
        \\pub const Token = u8;
        \\pub const Index = u16;
        },
    }, "start", 42);
}

test "switch initializes an imported union field type from a capture or a literal" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Api = @import("api.zig");
        \\fn read(n: u8) error{Invalid}!u8 {
        \\    const value = Api.get(n);
        \\    const row: @FieldType(Api.Value, "row") = switch (value) {
        \\        .row => |r| r,
        \\        .empty => .{ .bytes = &.{}, .bias = 3 },
        \\        else => return error.Invalid,
        \\    };
        \\    return if (row.bytes.len == 0) row.bias else row.bytes[0] + row.bias;
        \\}
        \\export fn start() u8 {
        \\    if (read(2)) |_| return 1 else |_| {}
        \\    return (read(0) catch return 2) + (read(1) catch return 3);
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\pub const Value = union(enum) { empty, row: struct { bytes: []const u8, bias: u8 }, invalid };
        \\pub fn get(n: u8) Value {
        \\    if (n == 0) return .empty;
        \\    if (n == 1) return @unionInit(Value, "row", .{ .bytes = "!", .bias = 6 });
        \\    return .invalid;
        \\}
        },
    }, "start", 42);
}

test "switch initializes a record without losing a local borrow" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Row = struct { bytes: []const u8 };
        \\fn select(n: u8) []const u8 {
        \\    const data = [_]u8{n};
        \\    const source = Row{ .bytes = &data };
        \\    const row: Row = switch (n) {
        \\        0 => source,
        \\        else => .{ .bytes = "*" },
        \\    };
    ;
    const tail =
        \\}
        \\export fn start() u8 { return select(0)[0]; }
    ;
    try tests.checkSource(&s, head ++ "return if (row.bytes[0] == 0) \"*\" else \"!\";" ++ tail, "start", 42);
    try tests.checkCompileOnly(&s, head ++ "return row.bytes;" ++ tail, "start");
}

test "tagged union literal resolves a qualified enum in an anonymous payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Header = struct { const Kind = enum(u8) { a = 7, b = 40, _ }; };
        \\const Other = enum(u8) { b = 40 };
        \\const U = union(enum) {
        \\    empty,
        \\    found: struct { text: []const u8, kind: Header.Kind },
        \\};
        \\fn read(value: U) u8 {
        \\    return switch (value) {
        \\        .empty => 0,
        \\        .found => |v| @intCast(@backingInt(v.kind) + v.text.len),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    return read(.{ .found = .{ .text = "ab", .kind =
    ;
    try tests.checkSource(&s, source ++ "Header.Kind.b } }); }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "Other.b } }); }", "start"));
}

test "union slice elements preserve anonymous records with errors and byte slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api =
        \\const Header = struct { const Kind = enum(u8) { a = 7, b = 40, _ }; };
        \\pub const U = union(enum) {
        \\    failed: struct { text: []const u8, code: anyerror },
        \\    found: struct { text: []const u8, kind: Header.Kind },
        \\};
        \\pub const View = struct { items: []U };
    ;
    const root =
        \\const View = @import("api.zig").View;
        \\const Raw = struct { items: []u64 };
        \\fn stride(raw: *const anyopaque) usize {
        \\    const v: *const View = @ptrCast(@alignCast(raw));
        \\    return @intFromPtr(&v.items[1]) - @intFromPtr(&v.items[0]);
        \\}
        \\export fn start() usize {
        \\    var storage: [8]u64 = undefined;
        \\    const raw = Raw{ .items = storage[0..2] };
        \\    return stride(&raw);
        \\}
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "api.zig", .bytes = api } }, "start", 32);
}

test "a copied union slice keeps its anonymous payload's explicit tag layout across files" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api =
        \\pub fn step(xs: anytype) usize {
        \\    const Child = @typeInfo(@TypeOf(xs)).pointer.child;
        \\    return @intFromPtr(&xs[1]) - @intFromPtr(&xs[0]) + @alignOf(Child);
        \\}
    ;
    const root =
        \\const Outer = union(enum) {
        \\    item: union(Tag) { a: u7, b },
        \\    none,
        \\    const Tag = enum(u3) { a = 1, b = 3, _ };
        \\};
        \\const Row = struct { xs: []const Outer };
        \\const Raw = struct { xs: []const u8 };
        \\const Table = struct { rows: []const Row };
        \\const Input = struct { rows: []const Raw };
        \\const step = @import("api.zig").step;
        \\fn stride(raw: *const anyopaque) usize {
        \\    const table: *const Table = @ptrCast(@alignCast(raw));
        \\    var n: usize = 0;
        \\    for (table.rows) |r| n += step(r.xs);
        \\    return n;
        \\}
        \\export fn start() usize {
        \\    const rows = [_]Raw{.{ .xs = "abcdef" }};
        \\    const raw = Input{ .rows = &rows };
        \\    return stride(&raw);
        \\}
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "api.zig", .bytes = api } }, "start", 4);
}

test "comptime switch selects a type info payload without reading the runtime value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn count(bits: usize) usize { return @max(@divCeil(bits, 8), 1); }
        \\fn size(x: anytype) usize {
        \\    const len = comptime switch (@typeInfo(@TypeOf(x))) {
        \\        .comptime_int => count(x),
        \\        .int => |info| count(info.bits),
        \\        else => @compileError("integer required"),
        \\    };
        \\    return len;
        \\}
        \\fn run(x: u32) usize { return size(x) + size(9); }
        \\export fn start() usize { return run(1); }
    , "start", 6);
}

test "a tagged result capture preserves byte slice mutability" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const tail =
        \\fn make(bytes: []u8) error{Bad}!Token { return .{ .bytes = bytes }; }
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 1, 2, 3 };
        \\    switch (make(&buf) catch return 0) {
        \\        .bytes => |b| b[1] = 42,
        \\        .end => return 0,
        \\    }
        \\    return buf[1];
        \\}
    ;
    try tests.checkSource(&s, "const Token = union(enum) { end, bytes: []u8 };" ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.compile("const Token = union(enum) { end, bytes: []const u8 };" ++ tail, "start"));
}

test "switch aliases union tuple fields only with matching enum children" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const E = enum(u32) { a, b, c };
        \\const Other = enum(u32) { a, b, c };
        \\const Data = union { left: struct { E, E }, right: struct { u32,
    ;
    const tail =
        \\ } };
        \\fn set(p: *Data, n: u8) void {
        \\    const ptr = switch (n) {
        \\        1 => &p.left[0],
        \\        2 => &p.right[1],
        \\        else => unreachable,
        \\    };
        \\    ptr.* = .c;
        \\}
        \\export fn start() u8 {
        \\    var a = Data{ .left = .{ .a, .b } };
        \\    var b = Data{ .right = .{ 42, .a } };
        \\    set(&a, 1);
        \\    set(&b, 2);
        \\    if (a.left[1] != .b or a.left[0] != .c or b.right[1] != .c) return 1;
        \\    return @intCast(b.right[0]);
        \\}
    ;
    try tests.checkSource(&s, head ++ " E" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ " Other" ++ tail, "start"));
}

test "switch borrows tuple fields in a slice without copying the union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u32) { a, b, c };
        \\const Data = union { left: struct { E, E }, right: struct { u32, E } };
        \\fn set(p: []Data, n: u8, e: E) void {
        \\    const ptr = switch (n) {
        \\        1 => &p[0].left[0],
        \\        2 => &p[0].right[1],
        \\        else => unreachable,
        \\    };
        \\    ptr.* = e;
        \\}
        \\export fn start() u8 {
        \\    var a = [_]Data{Data{ .left = .{ .a, .b } }};
        \\    var b = [_]Data{Data{ .right = .{ 42, .a } }};
        \\    set(&a, 1, .c);
        \\    set(&b, 2, .c);
        \\    if (a[0].left[1] != .b or a[0].left[0] != .c or b[0].right[1] != .c) return 1;
        \\    return @intCast(b[0].right[0]);
        \\}
    , "start", 42);
}

test "while switch can continue before a terminal unreachable" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(n: u8) u8 {
        \\    var i = n;
        \\    outer: while (true) {
        \\        switch (i) {
        \\            0 => return 7,
        \\            else => { i -= 1; continue :outer; },
        \\        }
        \\        unreachable;
        \\    }
        \\}
        \\export fn start() u8 { return run(3); }
    , "start", 7);
}

test "returned catch switch retries or forwards the remaining error" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = union(enum) { done, data: u8 };
        \\fn read(n: u8) error{Again, Bad}!T {
        \\    if (n == 0) return error.Again;
        \\    if (n == 1) return .done;
        \\    return error.Bad;
        \\}
        \\fn run(n: u8) error{Bad}!T {
        \\    var i = n;
        \\    while (true) {
        \\        return read(i) catch |e| switch (e) {
        \\            error.Again => { i += 1; continue; },
        \\            else => |other| return other,
        \\        };
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const t = run(0) catch return 1;
        \\    if (t != .done) return 2;
        \\    _ = run(2) catch return 9;
        \\    return 3;
        \\}
    , "start", 9);
}

test "inline switch returns the selected namespace's array with its own element type and length" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Target = @This();
        \\const Feature = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\const Family = enum { alpha, beta };
        \\const alpha = struct { const all = [_]Feature{.{ .n = 40 }}; };
        \\fn features(f: Family) []const Feature {
        \\    return switch (f) {
        \\        inline else => |family| &@field(Target, @tagName(family)).all,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (features(.alpha).len != 1 or features(.beta).len != 2) return 1;
        \\    return features(.alpha)[0].n + features(.beta)[1].n;
        \\}
        \\const beta = struct { const all = [_]
    ;
    const good = head ++ "Feature{.{ .n = 7 }, .{ .n = 2 }};";
    try tests.checkSource(&s, good ++ "};", "start", 42);
    try tests.checkSource(&s, head ++ "Feature{.{ .n = 2 }, .{ .n = 7 }}; };", "start", 47);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other{.{ .n = 7 }, .{ .n = 2 }}; };", "start"));
    try testing.expectError(error.ComptimeError, s.begin(good ++ "comptime { @compileError(\"invalid table\"); } };", "start"));
}

test "comptime inline enum method spends the lowering budget only on the selected arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    // Vary the argument to request distinct graphs. A load keeps the helper
    // out of arithmetic graph sharing without needing a read-modify-write.
    const source =
        \\const Family = enum { bad, good };
        \\const Arch = enum {
        \\    first, second,
        \\    inline fn family(a: Arch) Family {
        \\        return switch (a) { .first => .good, .second => .bad };
        \\    }
        \\};
        \\fn load(x: *const usize, _: usize) usize { return x.*; }
        \\fn run(count: usize) usize {
        \\    @setEvalBranchQuota(100000);
        \\    var x: usize = 0;
        \\    for (0..count) |n| x = load(&x, n);
        \\    return x;
        \\}
        \\fn read(a: Arch) usize { return switch (a.family()) { .good => 42, .bad => comptime run(8200) }; }
        \\export fn start() usize { return comptime read(.
    ;
    try tests.checkSource(&s, source ++ "first); }", "start", 42);
    try testing.expectError(error.BudgetExceeded, s.begin(source ++ "second); }", "start"));
}

test "inline switch returns a nested constant address from a method-selected namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Root = @This();
        \\const Item = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\const Family = enum { alpha, beta };
        \\const Kind = enum {
        \\    a, b,
        \\    inline fn family(k: Kind) Family { return switch (k) { .a => .beta, .b => .alpha }; }
        \\};
        \\fn pick(k: Kind) *const Item {
        \\    return switch (k) { inline else => |v| &@field(Root, @tagName(v.family())).table.item };
        \\}
        \\export fn start() u8 { return 10 * pick(.a).n + pick(.b).n; }
        \\const alpha = struct { const table = struct { const item: Item = .{ .n = 2 }; }; };
        \\const beta = struct { const table = struct { const item:
    ;
    try tests.checkSource(&s, head ++ "Item = .{ .n = 4 }; }; };", "start", 42);
    try tests.checkSource(&s, head ++ "Item = .{ .n = 7 }; }; };", "start", 72);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other = .{ .n = 4 }; }; };", "start"));
}

test "inline switch passes a selected imported namespace as a type argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Root = @This();
        \\const left = @import("left.zig");
        \\const right = @import("right.zig");
        \\const Kind = enum { left, right };
        \\fn count(comptime T: type) usize { return @typeInfo(T).@"struct".decl_names.len; }
        \\fn selected(k: Kind) usize {
        \\    return switch (k) { inline else => |tag| comptime count(@field(Root, @tagName(tag)).items) };
        \\}
        \\export fn start() usize { return 10 * selected(.left) + selected(.right); }
    ;
    const one = "pub const items = struct { pub const a = 1; };";
    const two = "pub const items = struct { pub const a = 1; const hidden = 2; pub const b = 3; };";
    inline for (.{ one, two }, .{ 21, 22 }) |right, expected| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "left.zig", .bytes = two },
            .{ .path = "right.zig", .bytes = right },
        }, "start", expected);
    }
}

test "a returned switch checks each labeled record pointer after its writes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Item = struct { n: u8 };
        \\const Choice = enum { first, second };
        \\fn pick(which: Choice, a: *Item, b: *
    ;
    const tail =
        \\ Item) *Item {
        \\    return switch (which) {
        \\        .first => x: { a.n += 1; break :x a; },
        \\        .second => y: { a.n += 2; break :y b; },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var a = Item{ .n = 4 };
        \\    var b = Item{ .n = 30 };
        \\    pick(.first, &a, &b).n += 2;
        \\    pick(.second, &a, &b).n += 3;
        \\    return a.n + b.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const" ++ tail, "start"));
}

test "switch joins record pointers without copying or dropping const" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Set = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\const Pair = struct { a: Set, b: Set };
        \\fn run(op: u8) u8 {
        \\    var pair: Pair = .{ .a = .{ .n = 1 }, .b = .{ .n = 2 } };
        \\    const a = &pair.a;
    ;
    const tail =
        \\    const set = switch (op) { '+' => a, '-' => b, else => a };
        \\    set.n = 13;
        \\    return pair.a.n * 2 + pair.b.n;
        \\}
        \\export fn start() u8 { return run('+') + run('-') + run('='); }
    ;
    try tests.checkSource(&s, head ++ "const b = &pair.b;" ++ tail, "start", 71);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const alt: Set = .{ .n = 2 }; const b = &alt;" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "var alt: Other = .{ .n = 2 }; const b = &alt;" ++ tail, "start"));
}

test "terminal switch breaks snapshot records before block cleanup" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Pair = extern struct { x: u32, y: u32 };
        \\const Other = extern struct { x: u32, y: u32 };
        \\fn read(n: u8) u32 {
        \\    const result = out: {
        \\        var a = Pair{ .x = 5, .y = 7 };
        \\        defer a.y = 99;
        \\        switch (n) {
        \\            0 => break :out a,
        \\            else => break :out
    ;
    const tail =
        \\{ .x = 11, .y = 17 },
        \\        }
        \\    };
        \\    return result.y;
        \\}
        \\export fn start() u32 { return read(0) * 10 + read(1); }
    ;
    try tests.checkSource(&s, head ++ " Pair" ++ tail, "start", 87);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ " Other" ++ tail, "start"));
}

test "a terminal switch breaks to a returned prong's label" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(k: u8, s: []const u8) []const u8 {
        \\    return switch (k) {
        \\        0 => s,
        \\        else => one: {
        \\            const z = k - 1;
        \\            switch (z) {
        \\                0 => break :one s[1..],
        \\                else => break :one s[2..],
        \\            }
        \\        },
        \\    };
        \\}
        \\export fn start() usize { return pick(0, "abcd").len + pick(1, "abcd").len * 10 + pick(2, "abcd").len * 100; }
    , "start", 234);
}

test "a returned switch computes a slice in a labeled prong and propagates inferred errors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(k: u8, s: []const u8) ![]const u8 {
        \\    return switch (k) {
        \\        0 => error.Bad,
        \\        1 => one: { const n: usize = 1; break :one s[n..]; },
        \\        else => s,
        \\    };
        \\}
        \\fn outer(k: u8) error{Bad}![]const u8 { return try pick(k, "abcd"); }
        \\export fn start() usize {
        \\    return (outer(0) catch @as([]const u8, "a")).len +
        \\        (outer(1) catch @as([]const u8, "")).len * 10 +
        \\        (outer(2) catch @as([]const u8, "")).len * 100;
        \\}
    , "start", 431);
}

test "a boolean guard and terminal switch break to the same label" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(skip: bool, k: u8) u8 {
        \\    const ok = out: {
        \\        if (skip) break :out false;
        \\        switch (k) {
        \\            0 => break :out true,
        \\            else => break :out k == 7,
        \\        }
        \\    };
        \\    return @intFromBool(ok);
        \\}
        \\export fn start() u8 { return pick(true, 0)*8 + pick(false, 0)*4 + pick(false, 7)*2 + pick(false, 3); }
    , "start", 6);
}

test "a switch prong casts an empty generic array reference to a slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(comptime T: type, comptime n: u8) u8 {
        \\    const v = switch (n) {
        \\        0 => @as(u8, 7),
        \\        else => @as([]const T, &[_]T{}),
        \\    };
        \\    return @sizeOf(@TypeOf(v));
        \\}
        \\export fn start() u8 { return pick(u32, 0) + 2 * pick(u32, 1); }
    , "start", 33);
}

test "a comptime record loop selects an optional cast by enum tag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { flag, one };
        \\fn Box(comptime T: type) type {
        \\    return struct { value: T, kind: Kind = .flag };
        \\}
        \\fn Select(comptime T: type) type {
        \\    const boxes = [_]Box(T){ .{ .value = 1 }, .{ .value = 7, .kind = .one } };
        \\    var count: usize = 0;
        \\    for (boxes) |box| {
        \\        if (box.value == 0) continue;
        \\        count += 1;
        \\    }
        \\    var types: [count]type = undefined;
        \\    var n: usize = 0;
        \\    for (boxes) |box| {
        \\        const v = switch (box.kind) { .flag => @as(u8, 0), else => @as(?T, null) };
        \\        const V = @TypeOf(v);
        \\        types[n] = V;
        \\        if (V == ?T) return [n + 3]u8;
        \\        n += 1;
        \\    }
        \\    return [n]u8;
        \\}
        \\export fn start() u8 { return @sizeOf(Select(u8)); }
    , "start", 4);
}

test "a selected imported function reflects its error union through a type helper" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn ReturnType(comptime P: type) type { return @typeInfo(P).@"fn".return_type.?; }
        \\fn Payload(comptime P: type) type {
        \\    return @typeInfo(ReturnType(P)).error_union.payload;
        \\}
        \\fn Select(comptime n: u8) type {
        \\    const parser = switch (n) { 0 => lib.string, else => lib.number };
        \\    return Payload(@TypeOf(parser));
        \\}
        \\export fn start() u8 { return @sizeOf(Select(0)) + 2 * @sizeOf(Select(1)); }
    };
    const lib =
        \\pub fn string(in: []const u8) error{}![]const u8 { return in; }
        \\pub fn number(_: []const u8) error{}!
    ;
    try tests.checkFiles(&s, &.{ root, .{ .path = "lib.zig", .bytes = lib ++ "u32 { return 1; }" } }, "start", 24);
    try tests.checkFiles(&s, &.{ root, .{ .path = "lib.zig", .bytes = lib ++ "u16 { return 1; }" } }, "start", 20);
}

test "a type switch selects imported function aliases with different signatures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const a = @import("ops.zig").add;
        \\const b = @import("ops.zig").sub;
        \\fn apply(comptime T: type, x: T) T {
        \\    const op = switch (T) { u8 => a, u16 => b, else => @compileError("other") };
        \\    return op(x);
        \\}
        \\export fn start() u16 { return @as(u16, apply(u8, 7)) + apply(u16, 40); }
        },
        .{ .path = "ops.zig", .bytes =
        \\pub fn add(x: u8) u8 { return x + 2; }
        \\pub fn sub(x: u16) u16 { return x - 3; }
        },
    }, "start", 46);
}

test "switch slice join inside a loop keeps a prong-local offset scoped" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(data: []const u8) usize {
        \\    var total: usize = 0;
        \\    for (data) |k| {
        \\        const chosen = out: switch (k) {
        \\            0 => { const offset: usize = 1; break :out data[offset..]; },
        \\            1 => { break :out data[2..]; },
        \\            2 => data[1..],
        \\            else => data[1..],
        \\        };
        \\        total += chosen.len + chosen[0];
        \\    }
        \\    return total;
        \\}
        \\export fn start() usize { return pick(&.{ 0, 2, 1, 3, 0 }); }
    , "start", 28);
}

test "break to a switch label joins both slice words and outer writes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(k: u8, data: []const u8) usize {
        \\    var mark: usize = 1;
        \\    const chosen = out: switch (k) {
        \\        0, 1 => {
        \\            var n: usize = 2;
        \\            if (k == 1) n += 1;
        \\            mark = 7;
        \\            break :out data[1..n];
        \\        },
        \\        2 => data[2..4],
        \\        else => data,
        \\    };
        \\    return mark + chosen.len + chosen[0];
        \\}
        \\export fn start() usize {
        \\    const a = "01234";
        \\    if (pick(0, a) != 57 or pick(1, a) != 58) return 1;
        \\    if (pick(2, a) != 53) return 2;
        \\    return pick(3, a);
        \\}
    , "start", 54);
}

test "a tagged field distinguishes an inactive variant from a null optional payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = union(enum) { off, count: ?u64 };
        \\const Options = struct { v: V = .off };
        \\fn read(n: ?u64) u8 { return @intCast(n orelse 7); }
        \\fn check(o: Options) u8 { return switch (o.v) { .off => 2, .count => |v| read(v) }; }
        \\export fn start() u8 {
        \\    return check(.{}) + check(.{ .v = .{ .count = null } }) + check(.{ .v = .{ .count = 33 } });
        \\}
    , "start", 42);
}

test "loop switch peers exclude the break and keep source order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn start() u32 { var n: u32 = 0; while (true) switch (n) {\n0 => n = 1,\n1 => ";
    const suffix = ",\nelse => break,\n}; return n; }";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "42" ++ suffix, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("incompatible types: 'void' and 'comptime_int'", d.reason.lowering);
    try testing.expectEqual(2, d.notes.len);
    try testing.expectEqual(2, d.notes[0].location.line);
    try testing.expectEqual(3, d.notes[1].location.line);
    try tests.checkSource(&s, prefix ++ "n = 42" ++ suffix, "start", 42);
}

test "branch result checks precede deferred export ABI failures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        "export fn f(b: bool) u0 { const n: u16 = 257; const x: u8 = if (b) 0 else n; return x; }",
        "const E = enum(u8) { a, _ }; export fn f(e: E) u8 { const x: u8 = switch (e) { .a => 0, _ => 257 }; return x; }",
    }) |source| {
        _ = try s.request("obj.zig", null);
        try testing.expectError(error.OutOfRange, s.supply(source));
    }
    try tests.checkSource(&s,
        \\fn dead() u8 { const n: u8 = if (true) 999 else 0; return n; }
        \\export fn f() u8 {
        \\    const a: u8 = if (false) 257 else 20;
        \\    const b: u8 = switch (true) { true => 22, false => 300 };
        \\    return a + b;
        \\}
    , "f", 42);
}

test "branch result checks distinguish void exits and peer sources" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ "const x: u16 = for (0..2) |_| { break; }; _ = x;", "expected type 'u16', found 'void'", 33 },
        .{ "const x: u16 = b: { if (false) break :b 1; }; _ = x;", "expected type 'u16', found 'void'", 19 },
        .{ "g() catch 2;", "incompatible types: 'void' and 'comptime_int'", 5 },
        .{ "var x: ?@Vector(3, i32) = undefined; var y: @Vector(4, i32) = undefined; _ = .{ &x, &y };\n_ = @TypeOf(x, y);", "incompatible types: '?@Vector(3, i32)' and '@Vector(4, i32)'", 5 },
        .{ "var x = .{ @as(u16, 1), @as(u32, 2) }; var y = .{ @as(u16, 3), \"hi\" }; _ = .{ &x, &y };\n_ = @TypeOf(x, y);", "struct field '1' has conflicting types", 5 },
        .{ "const a: []const u8 = \"x\"; const b: [*]const u8 = \"y\";\n_ = @TypeOf(a,b);", "incompatible types: '[]const u8' and '[*]const u8'", 5 },
    }) |case| {
        _ = try s.request("obj.zig", null);
        try testing.expectError(error.TypeMismatch, s.supply("fn g() !void { return error.E; } export fn f() void {\n" ++ case[0] ++ "\n}"));
        const d = s.diagnostic.?;
        try testing.expectEqualStrings(case[1], d.reason.lowering);
        try testing.expectEqual(case[2], d.location.column);
    }
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\export fn f() void {
        \\    const a: *const [2]u8 = "hi";
        \\    const b: *const [3:0]u8 = "abc";
        \\    const c: []const u8 = "x";
        \\    const d: [*]const u8 = "y";
        \\    _ = @TypeOf(a, b, c, d);
        \\}
    ));
    const notes = s.diagnostic.?.notes;
    try testing.expectEqual(2, notes.len);
    try testing.expectEqual(23, notes[0].location.column);
    try testing.expectEqual(26, notes[1].location.column);
}

test "enum switch returns null, empty and nonempty string literals as optional slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum { missing, other, empty, arrow };
        \\fn text(tag: Tag) ?[]const u8 {
        \\    return switch (tag) {
        \\        .missing, .other => null,
        \\        .empty => "",
        \\        .arrow => "=>",
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (text(.other) != null) return 1;
        \\    if (text(.empty).?.len != 0) return 2;
        \\    const arrow = text(.arrow).?;
        \\    if (arrow.len != 2) return 3;
        \\    return arrow[1];
        \\}
    , "start", '>');
}

test "a statement switch follows the selected constant union across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const hint: union(enum) { limited: u8, unlimited } = .{ .limited = 37 };
        \\const mode: @TypeOf(hint) = if (enabled) hint else .unlimited;
        \\fn read(n: u8) u8 {
        \\    switch (mode) {
        \\        .limited => |limit| return limit + n,
        \\        .unlimited => return n,
        \\    }
        \\}
        \\export fn start() u8 { return read(5); }
        \\const enabled =
    ;
    try tests.checkSource(&s, prefix ++ " true;", "start", 42);
    try tests.checkSource(&s, prefix ++ " false;", "start", 5);
}

test "a terminal conditional fallback joins only the live switch arms" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(n: u8, x: u8) u8 {
        \\    var value: u8 = 0;
        \\    switch (n) {
        \\        1 => value = 3,
        \\        2 => switch (x) {
        \\            0 => return 19,
        \\            1 => value = 7,
        \\            else => value = 13,
        \\        },
        \\        else => {
        \\            if (n == 0) return 11 else return 17;
        \\        },
        \\    }
        \\    return value + 2;
        \\}
        \\export fn start() u8 {
        \\    if (choose(0, 0) != 11 or choose(1, 0) != 5) return 1;
        \\    if (choose(2, 1) != 9 or choose(3, 0) != 17) return 2;
        \\    if (choose(2, 0) != 19 or choose(2, 2) != 15) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "an else redispatch leaves only the then assignment live" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(n: u8) u8 {
        \\    var value: u8 = 0;
        \\    again: switch (@as(u8, 0)) {
        \\        0 => {
        \\            if (n == 1) {
        \\                value = 3;
        \\            } else {
        \\                continue :again 1;
        \\            }
        \\        },
        \\        else => value = 7,
        \\    }
        \\    return value;
        \\}
        \\export fn start() u8 {
        \\    return choose(1) * 7 + choose(0) * 3;
        \\}
    , "start", 42);
}

test "comptime type switch borrows only the selected slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\inline fn choose(T: type) []const u8 {
        \\    return comptime switch (@typeInfo(T)) {
        \\        .int => bytes: {
        \\            if (@bitSizeOf(T) > 8) @compileError("too large");
        \\            break :bytes "abc";
        \\        },
        \\        .bool => "DE",
        \\        else => @compileError("unexpected type"),
        \\    };
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { return choose(u4)[2] + choose(bool)[0]; }", "start", 167);
    try testing.expectError(error.ComptimeError, s.begin(source ++ "export fn start() u8 { return choose(u16)[0]; }", "start"));
}

test "comptime slice literals give constructor calls the record element type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = extern struct {
        \\    tag: u8, x: u32,
        \\    pub inline fn make(n: u32) Row { return .{ .tag = 4, .x = n }; }
        \\};
        \\inline fn rows(T: type) []const Row {
        \\    return comptime switch (@typeInfo(T)) {
        \\        .int => |info| if (info.bits == 4) list: {
        \\            @setEvalBranchQuota(2000);
        \\            const n = value: {
        \\                var x: comptime_int = 512;
        \\                x += 1;
        \\                break :value x;
        \\            };
        \\            break :list &.{.make(2), .make(n)};
        \\        } else @compileError("wrong width"),
        \\        else => @compileError("not an integer"),
        \\    };
        \\}
        \\export fn start() u32 {
        \\    const xs = rows(u4);
        \\    return xs[0].tag + xs[1].x;
        \\}
    , "start", 517);
}

test "a selected type switch returns an inline loop's break or fallback" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn containsPointer(T: type) bool {
        \\    return switch (@typeInfo(T)) {
        \\        .pointer => true,
        \\        .optional => |o| containsPointer(o.child),
        \\        .array => |a| return a.len > 0 and containsPointer(a.child),
        \\        .@"union" => |info| inline for (info.field_types) |F| {
        \\            if (containsPointer(F)) break true;
        \\        } else false,
        \\        else => false,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (containsPointer(union(enum) { a: u8, b: u16 })) return 1;
        \\    if (!containsPointer(union { a: u8, b: []const u8 })) return 2;
        \\    if (containsPointer([0][]u8) or !containsPointer([2][]u8)) return 3;
        \\    if (!containsPointer(*struct { u8, u8 }) or !containsPointer(?[]u8)) return 4;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a selected type switch prong breaks directly out of a labeled block" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn visit(comptime T: type, input: u8) u8 {
        \\    numeric: {
        \\        switch (@typeInfo(T)) {
        \\            .int, .float => {},
        \\            else => break :numeric,
        \\        }
        \\        return input;
        \\    }
        \\    return input + 3;
        \\}
        \\export fn start() u8 { return visit(Item, 4) + visit(u16, 11); }
    , "start", 18);
}

test "a nested switch consumes type info from the outer capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn width(comptime T: type) u16 {
        \\    return switch (@typeInfo(T)) {
        \\        .array => |a| switch (@typeInfo(a.child)) {
        \\            .int => |i| i.bits,
        \\            else => 3,
        \\        },
        \\        else => 5,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (width([2]u17) != 17) return 1;
        \\    if (width([2]f32) != 3) return 2;
        \\    if (width(u17) != 5) return 3;
        \\    return 0;
        \\}
    , "start", 0);
}

test "a selected type switch block can return a scalar from the function" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn size(T: type) u8 {
        \\    return switch (@typeInfo(T)) {
        \\        .@"struct" => |info| {
        \\            var n: u8 = 0;
        \\            inline for (info.field_types) |F| n += @sizeOf(F);
        \\            return n;
        \\        },
        \\        else => 17,
        \\    };
        \\}
        \\export fn start() u8 { return size(struct { a: u8, b: u32 }) + size(bool); }
    , "start", 22);
}

test "try gates a labeled switch operand in a bare error return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var visits: u8 = 0;
        \\fn check(n: u8) error{Stopped}!void {
        \\    if (n == 0) return error.Stopped;
        \\}
        \\fn pick(n: u8) error{First, Other, Stopped} {
        \\    try check(n);
        \\    switch (key: {
        \\        visits += 1;
        \\        if (n == 1) break :key n;
        \\        break :key n + 1;
        \\    }) {
        \\        1 => return error.First,
        \\        3 => return error.Other,
        \\        else => return error.Stopped,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    if (pick(0) != error.Stopped or visits != 0) return 1;
        \\    if (pick(1) != error.First or visits != 1) return 2;
        \\    if (pick(2) != error.Other or visits != 2) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a while prong carries writes through redispatch to the outer switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn run(key: u8, limit: u8) u8 {
        \\    var n: u8 = 0;
        \\    again: switch (key) {
        \\        0 => while (true) {
        \\            if (n == limit) continue :again
    ;
    const suffix =
        \\;
        \\            n += 1;
        \\        },
        \\        1 => return n * 10 + 1,
        \\        else => return 0,
        \\    }
        \\}
        \\export fn start() u8 { return run(0, 4) + run(1, 7); }
    ;
    try tests.checkSource(&s, prefix ++ " 1" ++ suffix, "start", 42);
    try testing.expectError(error.OutOfRange, s.compile(prefix ++ " 256" ++ suffix, "start"));
}

test "nested guard and captured switch break to the same value label" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Key = enum { a, b, c };
        \\var visits: u8 = 0;
        \\fn pick(x: ?Key, y: Key) error{ A, B, C } {
        \\    switch (key: {
        \\        if (x) |v| if (v == .a) {
        \\            break :key v;
        \\        };
        \\        if (comptime true) {
        \\            switch (y) {
        \\                else => |v| break :key v,
        \\                .a => {},
        \\            }
        \\        }
        \\        visits += 1;
        \\        break :key @as(Key, .c);
        \\    }) {
        \\        .a => return error.A,
        \\        .b => return error.B,
        \\        .c => return error.C,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    if (pick(.a, .b) != error.A or visits != 0) return 1;
        \\    if (pick(.c, .b) != error.B or visits != 0) return 2;
        \\    if (pick(null, .a) != error.C or visits != 1) return 3;
        \\    if (pick(null, .c) != error.C or visits != 1) return 4;
        \\    return 42;
        \\}
    , "start", 42);
}

test "switch argument loads only the selected width and returns on invalid sizes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn identity(n: anytype) ?u64 { return n; }
        \\fn load(size: u8, addr: usize) !u64 {
        \\    const bits = identity(@as(u64, switch (size) {
        \\        1 => @as(*const u8, @ptrFromInt(addr)).*,
        \\        2 => @as(*const u16, @ptrFromInt(addr)).*,
        \\        4 => @as(*const u32, @ptrFromInt(addr)).*,
        \\        8 => @as(*const u64, @ptrFromInt(addr)).*,
        \\        else => return error.BadSize,
        \\    })) orelse return error.BadSize;
        \\    return bits;
        \\}
        \\export fn start() u8 {
        \\    var x: u64 = 0xfedcba9876543210;
        \\    const addr = @intFromPtr(&x);
        \\    if ((load(1, addr) catch return 1) != 0x10) return 2;
        \\    if ((load(2, addr) catch return 3) != 0x3210) return 4;
        \\    if ((load(4, addr) catch return 5) != 0x76543210) return 6;
        \\    if ((load(8, addr) catch return 7) != x) return 8;
        \\    _ = load(3, 0) catch return 0;
        \\    return 9;
        \\}
    , "start", 0);
}

test "opcode switch reads optional union fields only on the matching edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Arg = union(enum) { count: u8, info: struct { size: u8, offset: usize } };
        \\fn read(op: u8) !?Arg {
        \\    if (op == 4) return .{ .count = 11 };
        \\    if (op == 5) return .{ .info = .{ .size = 17, .offset = 42 } };
        \\    return null;
        \\}
        \\fn size(op: u8) !u8 {
        \\    const arg = try read(op);
        \\    const n = switch (op) {
        \\        1, 2 => @sizeOf(usize),
        \\        3, 4 => arg.?.count,
        \\        5, 6 => arg.?.info.size,
        \\        else => unreachable,
        \\    };
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    if ((size(1) catch return 4) != 8) return 1;
        \\    if ((size(4) catch return 5) != 11) return 2;
        \\    if ((size(5) catch return 6) != 17) return 3;
        \\    return 0;
        \\}
    , "start", 0);
}

test "optional switch runs discard, guard and fallible break only on the selected edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pop(n: *usize) usize {
        \\    n.* -= 1;
        \\    return n.*;
        \\}
        \\fn read(n: usize) !usize {
        \\    if (n == 2) return error.Bad;
        \\    return n - 1;
        \\}
        \\fn step(op: u8, n: *usize) !usize {
        \\    const addr: ?usize = switch (op) {
        \\        7 => 0xffffffffffffffff,
        \\        1, 3, 5 => blk: {
        \\            _ = pop(n);
        \\            if (n.* == 0) return error.Empty;
        \\            break :blk try read(n.*);
        \\        },
        \\        else => null,
        \\    };
        \\    return addr orelse 99;
        \\}
        \\fn failed(op: u8, n: *usize) bool {
        \\    _ = step(op, n) catch return true;
        \\    return false;
        \\}
        \\export fn start() u8 {
        \\    var n: usize = 4;
        \\    if ((step(2, &n) catch return 1) != 99 or n != 4) return 2;
        \\    if ((step(3, &n) catch return 3) != 2 or n != 3) return 4;
        \\    if (!failed(5, &n) or n != 2) return 5;
        \\    if ((step(1, &n) catch return 6) != 0) return 7;
        \\    if (!failed(3, &n) or n != 0) return 8;
        \\    if ((step(7, &n) catch return 9) != 0xffffffffffffffff) return 10;
        \\    return 0;
        \\}
    , "start", 0);
}

test "a guarded union switch converts only the active address payload to a pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { reg: u8, generic: usize, other: usize };
        \\const State = struct { value: Value };
        \\fn read(state: State) error{Invalid}!usize {
        \\    const value = state.value;
        \\    const ptr: *const usize = switch (value) {
        \\        .generic => |addr| @ptrFromInt(addr),
        \\        else => return error.Invalid,
        \\    };
        \\    return ptr.*;
        \\}
        \\export fn entry() usize {
        \\    const x: usize = 123;
        \\    const good = read(.{ .value = .{ .generic = @intFromPtr(&x) } }) catch return 1;
        \\    const bad = read(.{ .value = .{ .reg = 0 } }) catch 7;
        \\    const other = read(.{ .value = .{ .other = 0 } }) catch 11;
        \\    return good + bad + other;
        \\}
    , "entry", 141);
}

test "nested switches compare only matching union pointee payloads" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { small: u32, large: u64 };
        \\fn eql(a: *const U, b: *const U) bool {
        \\    return switch (a.*) {
        \\        .small => |x| switch (b.*) { .small => |y| x == y, else => false },
        \\        .large => |x| switch (b.*) { .large => |y| x == y, else => false },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var a = U{ .small = 7 };
        \\    var b = U{ .small = 8 };
        \\    var c = U{ .large = 7 };
        \\    var d = U{ .large = 0x100000007 };
        \\    if (!eql(&a, &a) or eql(&a, &b)) return 1;
        \\    if (!eql(&d, &d) or eql(&c, &d)) return 2;
        \\    if (eql(&a, &c) or eql(&c, &a)) return 3;
        \\    return 0;
        \\}
    , "start", 0);
}

test "switch assigns a captured array through a field pointer only on success" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { n: usize, data: *const [16]u8, bytes: []const u8 };
        \\const Entry = struct { md5: [16]u8 = @splat(0) };
        \\fn parse(ok: bool, p: *const [16]u8) !Value {
        \\    if (ok) return .{ .data = p };
        \\    return .{ .n = 7 };
        \\}
        \\fn set(e: *Entry, ok: bool, p: *const [16]u8) !void {
        \\    const v = try parse(ok, p);
        \\    e.md5 = switch (v) { .data => |data| data.*, else => return error.Bad };
        \\}
        \\export fn start() u8 {
        \\    var e: Entry = .{};
        \\    const bytes = [16]u8{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 };
        \\    set(&e, true, &bytes) catch return 222;
        \\    set(&e, false, &bytes) catch return e.md5[0] + e.md5[7] + e.md5[15];
        \\    return 223;
        \\}
    , "start", 25);
}

test "return switch initializes a record or forwards a bare error call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Header = struct { len: u64, size: u4 };
        \\fn bad() error{Bad} { return error.Bad; }
        \\fn read(n: u32) error{Short}!u32 {
        \\    if (n == 7) return error.Short;
        \\    return n;
        \\}
        \\fn header(n: u32, m: u32) error{Short,Bad}!Header {
        \\    return switch (try read(n)) {
        \\        0...0xfffffff0 - 1 => |v| .{ .len = v, .size = 4 },
        \\        0xfffffff0...0xffffffff - 1 => bad(),
        \\        0xffffffff => .{ .len = try read(m), .size = 12 },
        \\    };
        \\}
        \\export fn run() u32 {
        \\    const a = header(0xffffffef, 7) catch return 1;
        \\    if (a.len != 0xffffffef or a.size != 4) return 2;
        \\    const b = header(0xffffffff, 23) catch return 3;
        \\    if (b.len != 23 or b.size != 12) return 4;
        \\    if (header(0xfffffff0, 7)) |_| return 5 else |e| if (e != error.Bad) return 6;
        \\    if (header(7, 23)) |_| return 7 else |e| if (e != error.Short) return 8;
        \\    if (header(0xffffffff, 7)) |_| return 9 else |e| if (e != error.Short) return 10;
        \\    return 42;
        \\}
    , "run", 42);
}

test "a separate call frame reads tagged array fields and shares mutable slice storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { stop, text: []u8, chunk: [2]u8 };
        \\var data = [_]u8{ 2, 40 };
        \\fn compare(a: []const u8, b: []const u8) !void {
        \\    if (a.len != b.len or a[1] != b[1]) return error.Bad;
        \\}
        \\noinline fn check(v: Item, w: Item) !void {
        \\    switch (v) {
        \\        .stop => return error.Bad,
        \\        .text => |text| { try compare(text, w.text); w.text[1] += text[0]; },
        \\        .chunk => |chunk| try compare(&chunk, &w.chunk),
        \\    }
        \\}
        \\fn forward(other: anytype, v: Item) !void { try check(v, other); }
        \\export fn start() u8 {
        \\    forward(Item{ .chunk = "xb".* }, .{ .chunk = "ab".* }) catch return 0;
        \\    check(.{ .text = &data }, .{ .text = &data }) catch return 2;
        \\    check(.stop, .stop) catch return data[1];
        \\    return 1;
        \\}
    , "start", 42);
}

test "a terminal tagged switch in an expanded helper propagates payload errors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { number: []const u8, array_end, other: [3]u8 };
        \\fn next(s: []const u8) !U { return .{ .number = s }; }
        \\fn expect(ok: bool) !void { if (!ok) return error.Bad; }
        \\fn check(u: U) !void {
        \\    try expect(u != .array_end);
        \\    switch (u) {
        \\        .number => |v| { try expect(v.len == 2); },
        \\        else => {},
        \\    }
        \\}
        \\fn run(s: anytype) !void { const a = try next(s); try check(a); }
        \\fn attempt(s: []const u8) u8 {
        \\    run(s) catch |err| return if (err == error.Bad) 41 else 0;
        \\    return 1;
        \\}
        \\export fn start() u8 { return attempt("ab") + attempt("x"); }
    , "start", 42);
}

test "a terminal tagged switch breaks to its enclosing value arm or returns" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { ok: u8, bad };
        \\const Entry = struct { rule: union(enum) { literal: u8, expr: u8 }, value: Value };
        \\fn compute(entry: *const Entry, count: *u8) !u8 {
        \\    const cfa = switch (entry.rule) {
        \\        .literal => |n| n,
        \\        .expr => |n| cfa: {
        \\            count.* += n;
        \\            const value = entry.value;
        \\            switch (value) {
        \\                .ok => |g| break :cfa g,
        \\                else => return error.Invalid,
        \\            }
        \\        },
        \\    };
        \\    return cfa + 2;
        \\}
        \\fn check(entry: Entry) u8 {
        \\    var count: u8 = 0;
        \\    const n = compute(&entry, &count) catch return count;
        \\    return n + count;
        \\}
        \\export fn run() u8 {
        \\    if (check(.{ .rule = .{ .literal = 7 }, .value = .bad }) != 9) return 1;
        \\    if (check(.{ .rule = .{ .expr = 3 }, .value = .{ .ok = 15 } }) != 20) return 2;
        \\    if (check(.{ .rule = .{ .expr = 5 }, .value = .bad }) != 5) return 3;
        \\    return 42;
        \\}
    , "run", 42);
}

test "a nested switch breaks to the captured union arm or returns before the join" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn bad() error{Bad} { return error.Bad; }
        \\const Form = union(enum) { direct: u64, other: u64, index: u64, invalid };
        \\const Entry = struct { form: Form };
        \\const Format = enum { small, large };
    ;
    const source =
        \\fn read(entry: *const Entry, format: Format) !u64 {
        \\    const n = switch (entry.form) {
        \\        .direct, .other => |off| off,
        \\        .index => |idx| out: {
        \\            switch (format) {
        \\                .small => {
        \\                    const pos = 4 * idx;
        \\                    if (pos > 20) return bad();
        \\                    break :out pos + 3;
        \\                },
        \\                .large => {
        \\                    const pos = 8 * idx;
        \\                    if (pos > 20) return bad();
        \\                    break :out pos + 1;
        \\                },
        \\            }
        \\        },
        \\        else => return bad(),
        \\    };
        \\    return n + 2;
        \\}
        \\fn check(f: Entry, fmt: Format) u64 {
        \\    return read(&f, fmt) catch 99;
        \\}
        \\export fn run() u8 {
        \\    if (check(.{ .form = .{ .index = 2 } }, .small) != 13) return 1;
        \\    if (check(.{ .form = .{ .index = 2 } }, .large) != 19) return 2;
        \\    if (check(.{ .form = .{ .index = 3 } }, .large) != 99) return 3;
        \\    if (check(.{ .form = .{ .index = 5 } }, .small) != 25) return 4;
        \\    if (check(.{ .form = .{ .index = 6 } }, .small) != 99) return 5;
        \\    return 42;
        \\}
        \\export fn other() u8 {
        \\    if (check(.{ .form = .{ .direct = 30 } }, .small) != 32) return 4;
        \\    if (check(.{ .form = .{ .other = 40 } }, .large) != 42) return 5;
        \\    if (check(.{ .form = .invalid }, .small) != 99) return 6;
        \\    return 42;
        \\}
    ;
    inline for (.{ "", "inline " }) |modifier| {
        const program = prefix ++ "\n" ++ modifier ++ source;
        try tests.checkSource(&s, program, "run", 42);
        try tests.checkSource(&s, program, "other", 42);
    }
}

test "a tagged switch runs a fallible binding before its labeled break" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Rule = union(enum) { none, offset: u8, literal: u8 };
        \\fn read(n: u8, count: *u8) error{Bad}!u8 {
        \\    count.* += 1;
        \\    if (n == 0) return error.Bad;
        \\    return n + 1;
        \\}
        \\const Entry = struct { rule: Rule };
        \\fn compute(entry: *const Entry, count: *u8) !u8 {
        \\    const cfa = switch (entry.rule) {
        \\        .none => return error.Bad,
        \\        .offset => |n| cfa: {
        \\            const x = try read(n, count);
        \\            break :cfa try read(x, count);
        \\        },
        \\        .literal => |n| n,
        \\    };
        \\    return cfa + 2;
        \\}
        \\fn check(entry: Entry) u8 {
        \\    var count: u8 = 0;
        \\    const n = compute(&entry, &count) catch return count;
        \\    return n + count;
        \\}
        \\export fn run() u8 {
        \\    if (check(.{ .rule = .{ .offset = 4 } }) != 10) return 1;
        \\    if (check(.{ .rule = .{ .offset = 0 } }) != 1) return 2;
        \\    if (check(.{ .rule = .{ .literal = 7 } }) != 9) return 3;
        \\    return 42;
        \\}
    , "run", 42);
}

test "a failed try in an inline union switch skips only the chosen tail" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: u8 };
        \\fn check(x: u8) error{Bad}!void { if (x == 0) return error.Bad; }
        \\inline fn choose(u: *const U) error{Bad}!u8 {
        \\    var n: u8 = 1;
        \\    const v = u.*;
        \\    switch (v) {
        \\        inline else => |x, tag| { try check(x); n += if (tag == .a) 3 else 6; },
        \\    }
        \\    return n + 1;
        \\}
        \\fn run(u: U) u8 { return choose(&u) catch 10; }
        \\export fn start() u8 {
        \\    if (run(.{ .a = 0 }) != 10 or run(.{ .b = 0 }) != 10) return 0;
        \\    return run(.{ .a = 9 }) * 10 - run(.{ .b = 2 });
        \\}
    , "start", 42);
}

test "a switch result consumes a fallible operand through bit reversal or byte swap" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn read(n: u16) error{Bad}!u16 {
        \\    if (n == 0) return error.Bad;
        \\    return n;
        \\}
        \\fn decode(n: u16, kind: u8) error{Bad}!u32 {
        \\    return switch (kind) {
        \\        0 => 9,
        \\        1 => @as(u32, @bitReverse(try read(n))) + 3,
        \\        else => @as(u32, @byteSwap(try read(n))) + 7,
        \\    };
        \\}
        \\export fn start() u32 {
        \\    if ((decode(0, 0) catch 0) != 9) return 0;
        \\    if ((decode(0, 1) catch 5) != 5) return 1;
        \\    if ((decode(0x4000, 1) catch 0) != 5) return 2;
        \\    return decode(
    ;
    try tests.checkSource(&s, head ++ "0x2300, 2) catch 0; }", "start", 42);
    try tests.checkSource(&s, head ++ "0x2300, 1) catch 0; }", "start", 199);
}

test "a failed try in a switch prong exits only the expanded function" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn take(x: u8) error{Bad}!u8 {
        \\    if (x == 0) return error.Bad;
        \\    return x;
        \\}
        \\inline fn choose(n: u8, x: u8) error{Bad, Other}!u32 {
        \\    const z = switch (n) {
        \\        1 => try take(x),
        \\        2 => @as(u32, 19),
        \\        3 => try take(x),
        \\        else => return error.Other,
        \\    };
        \\    return z + 1;
        \\}
        \\fn pick(n: u8, x: u8) u32 {
        \\    return choose(n, x) catch |e| switch (e) { error.Bad => 4, error.Other => 9 };
        \\}
        \\export fn run() u32 {
        \\    if (pick(1, 7) != 8 or pick(1, 0) != 4) return 1;
        \\    if (pick(2, 0) != 20 or pick(3, 35) != 36 or pick(3, 0) != 4) return 2;
        \\    return pick(4, 0);
        \\}
    , "run", 9);
}

test "each inline union prong evaluates its own optional call before orelse" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: u8, c: u8 };
        \\fn pick(n: u8) ?u8 { return if (n == 0) null else n; }
        \\fn read(u: *const U) error{Missing}!u8 {
        \\    return switch (u.*) {
        \\        inline .a, .b, .c => |v| pick(v) orelse error.Missing,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const a: U = .{ .a = 1 };
        \\    const b: U = .{ .b = 0 };
        \\    const c: U = .{ .c = 7 };
        \\    return (read(&a) catch 9) + (read(&b) catch 9) * 2 + (read(&c) catch 9) * 3;
        \\}
    , "start", 40);
}

test "switch expressions on caught tagged results load each active payload before joining" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const U = union(enum) { empty, small: u8, big: u32 };
        \\fn make(id: u8) !U {
        \\    return switch (id) {
        \\        2 => U{ .big = 0x123456 },
        \\        1 => U{ .small = 201 },
        \\        0 => U{ .empty = {
    ;
    const tail =
        \\        } },
        \\        else => return error.Unknown,
        \\    };
        \\}
        \\fn read(id: u8) u32 {
        \\    const n = switch (make(id) catch unreachable) {
        \\        .big, .small => |x| x,
        \\        U.empty => 7,
        \\    };
        \\    return n;
        \\}
        \\export fn answer() u32 { return read(0) + read(1) * 10 + read(2); }
    ;
    try tests.checkSource(&s, head ++ tail, "answer", 1195063);
    try testing.expectError(error.UnsupportedExpression, s.begin(head ++ "unreachable;" ++ tail, "answer"));
}

test "an inline switch joins a returning fallback before reading the record result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Pair = struct { a: u8, b: u8 };
        \\inline fn pick(n: u8) error{Bad}!u8 {
        \\    const p: Pair = switch (n) {
        \\        1 => .{ .a = 7, .b = 3 },
        \\        2 => .{ .a = 4, .b = 9 },
    ;
    const tail =
        \\    };
        \\    return p.a + p.b;
        \\}
        \\fn run(n: u8) u8 { return pick(n) catch 19; }
        \\export fn start() u8 { return run(1) + 2 * run(2) + 3 * run(3); }
    ;
    try tests.checkSource(&s, head ++ "else => .{ .a = 1, .b = 2 }," ++ tail, "start", 45);
    try tests.checkSource(&s, head ++ "else => return error.Bad," ++ tail, "start", 93);
}

test "nested switch assignment excludes early returns from the join in either order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn pick(n: u8) u8 {
        \\    var x: u8 = 0;
        \\    x = switch (x) { 0 => switch (n) {
    ;
    const tail =
        \\        else => return 23,
        \\    }, else => x };
        \\    return x + 1;
        \\}
        \\export fn start() u8 { return pick(0) + pick(1) + pick(2) + pick(3); }
    ;
    try tests.checkSource(&s, head ++ "0 => return 7, 1...1 => 11, 2 => n," ++ tail, "start", 45);
    try tests.checkSource(&s, head ++ "2 => n, 1...1 => 11, 0 => return 7," ++ tail, "start", 45);
}

test "computed union payloads retain zero and padded widths across specializations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn scalar(comptime T: type) type {
        \\    return switch (@typeInfo(T)) { .vector => |v| v.child, else => T };
        \\}
        \\fn shift(comptime T: type) type {
        \\    const bits: u16 = @typeInfo(T).int.bits;
        \\    const w = 16 - @clz(bits - 1);
        \\    return @Int(.unsigned, w);
        \\}
        \\fn mask(comptime T: type) type {
        \\    const bits: u16 = @typeInfo(T).int.bits;
        \\    const w = 16 - @clz(bits);
        \\    return @Int(.unsigned, w);
        \\}
        \\fn probe(comptime T: type, comptime n: u8) u8 {
        \\    const info = switch (@typeInfo(T)) {
        \\        .vector => |v| @typeInfo(v.child).int,
        \\        .int => |i| i,
        \\        else => unreachable,
        \\    };
        \\    return switch (@as(union(enum) { a: shift(scalar(T)), b: mask(scalar(T)) }, switch (info.signedness) {
        \\        .signed => .{ .a = n },
        \\        .unsigned => .{ .b = n },
        \\    })) {
        \\        .a => |v| @bitSizeOf(@TypeOf(v)) + @as(u8, v),
        \\        .b => |v| @bitSizeOf(@TypeOf(v)) + @as(u8, v),
        \\    };
        \\}
        \\export fn start() u8 { return
    ;
    try tests.checkSource(&s, prefix ++ " probe(i1, 0) + probe(@Vector(3, i8), 7) + probe(u8, 8); }", "start", 22);
    inline for (.{ "probe(i1, 1)", "probe(@Vector(3, i8), 8)", "probe(u8, 16)" }) |bad| {
        try testing.expectError(error.OutOfRange, s.begin(prefix ++ " " ++ bad ++ "; }", "start"));
    }
}

test "signedness switches construct and capture the selected union payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(comptime A: type, comptime B: type) u8 {
        \\    const a = @typeInfo(A).int;
        \\    const b = @typeInfo(B).int;
        \\    return switch (@as(union(enum) { shift: u8, mask: u8 }, switch (a.signedness) {
        \\        .signed => switch (b.signedness) {
        \\            .signed => .{ .shift = b.bits - a.bits },
        \\            .unsigned => .{ .mask = a.bits - @intFromBool(a.bits <= b.bits) },
        \\        },
        \\        .unsigned => .{ .mask = a.bits },
        \\    })) { .shift => |n| n, .mask => |n| n + 32 };
        \\}
        \\export fn start() u8 { return choose(i8, u16) + choose(i8, i11); }
    , "start", 42);
}

test "optional sentinel pointer field supplies the switch arm result type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Info = struct { name: ?[*:0]const u8 };
        \\fn pick(n: usize) u8 {
        \\    const info: Info = .{ .name = switch (n) {
        \\        0 => "!",
        \\        0xffffffffffffffff => null,
        \\        else => |addr| @ptrFromInt(addr),
        \\    } };
        \\    const name = info.name orelse return 2;
        \\    return name[0];
        \\}
        \\export fn start() u8 { return pick(0) + pick(0xffffffffffffffff) + pick(@intFromPtr("\x07")); }
    , "start", 42);
}

test "a field result location preserves undefined switch edges" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { tag: u64, x: i64, y: i64 };
        \\fn select(e: Entry) i64 { return if (e.tag == 7) e.x else e.y; }
        \\fn pick(tag: u64, value: i64) i64 {
        \\    return select(.{
        \\        .tag = tag,
        \\        .x = switch (tag) { 7 => value, else => undefined },
        \\        .y = switch (tag) { 7 => undefined, else => value + 2 },
        \\    });
        \\}
        \\export fn answer() i64 { return pick(7, -11) + pick(8, 19); }
    , "answer", 10);
}

test "a local union array can snapshot incoming immutable bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Rule = union(enum) { empty, bytes: []const u8 };
        \\const Box = struct { rule: Rule };
        \\const Table = struct { rows: [2]Rule };
        \\fn copy(src: *const Box) u8 {
        \\    var table = Table{ .rows = undefined };
        \\    table.rows[1] = src.rule;
        \\    return switch (table.rows[1]) { .empty => 0, .bytes => |b| b[1] };
        \\}
        \\export fn run() u8 {
        \\    const box = Box{ .rule = .{ .bytes = "abc" } };
        \\    return copy(&box);
        \\}
    , "run", 98);
}

test "a returned union borrows the bytes, not their local descriptor" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Rule = union(enum) { pair: struct { a: u8, b: u8 }, bytes: []const u8 };
        \\const Box = struct { rule: Rule };
        \\const Input = struct { text: []const u8 };
        \\fn make(src: *const Input) Box { return .{ .rule = .{ .bytes = src.text } }; }
        \\fn send() Box {
    ;
    const tail =
        \\    return make(&src);
        \\}
        \\export fn run() u8 {
        \\    return switch (send().rule) { .pair => 0, .bytes => |b| b[1] };
        \\}
    ;
    try tests.checkSource(&s, head ++ "const src = Input{ .text = \"abc\" };" ++ tail, "run", 98);
    const local = "var buf = [_]u8{1, 2}; buf[1] = 98; const src = Input{ .text = &buf };";
    try tests.checkCompileOnly(&s, head ++ local ++ tail, "run");
}

test "forwarding a partial union array keeps the payload's borrow" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Rule = union(enum) { empty, bytes: []const u8 };
        \\const Box = struct { rule: Rule };
        \\const Table = struct { rows: [2]Rule };
        \\fn make(src: *const Box) Table {
        \\    var table = Table{ .rows = undefined };
        \\    table.rows[1] = src.rule;
        \\    return table;
        \\}
        \\fn send() Table {
    ;
    const tail =
        \\    const box = Box{ .rule = .{ .bytes = text } };
        \\    return make(&box);
        \\}
        \\export fn run() u8 {
        \\    const table = send();
        \\    return switch (table.rows[1]) { .empty => 0, .bytes => |b| b[1] };
        \\}
    ;
    try tests.checkSource(&s, head ++ "const text = \"abc\";" ++ tail, "run", 98);
    const local = "var buf = [_]u8{1, 2}; buf[1] = 98; const text = &buf;";
    try tests.checkCompileOnly(&s, head ++ local ++ tail, "run");
}

test "a destructured pointer can initialize a record field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = struct { x: u32 };
        \\const B = struct { y: u32 };
        \\const Entry = struct { a: *const A, n: u32 };
        \\const global = A{ .x = 7 };
        \\fn pair(n: u32) !struct { *const A, B } {
        \\    if (n == 0) return error.Bad;
        \\    return .{ &global, .{ .y = n } };
        \\}
        \\fn sum(e: *const Entry) u32 { return e.a.x + e.n; }
        \\fn run(n: u32) !u32 {
        \\    const x, const y = try pair(n);
        \\    const e: Entry = .{ .a = x, .n = y.y };
        \\    return sum(&e);
        \\}
        \\export fn answer() u32 { return run(11) catch 1; }
    , "answer", 18);
}

test "nested switch pointer captures write through a mutable record field only" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Rule = union(enum) { empty, pair: struct { a: u32, b: u32 } };
        \\const Row = struct { rule: Rule };
        \\const State = struct { row: Row };
        \\const Op = union(enum) { skip, set: u32 };
        \\const Cmd = struct { op: Op };
        \\fn update(s: *
    ;
    const body =
        \\State, cmd: *const Cmd) void {
        \\    switch (cmd.op) {
        \\        .skip => {},
        \\        .set => |x| switch (s.row.rule) {
        \\            .empty => {},
        \\            .pair => |*pair| pair.b = x,
        \\        },
        \\    }
        \\}
        \\fn read(s: *const State) u32 {
        \\    return switch (s.row.rule) { .empty => 1, .pair => |p| p.a + p.b };
        \\}
        \\export fn run() u32 {
        \\    var state = State{ .row = .{ .rule = .{ .pair = .{ .a = 8, .b = 9 } } } };
        \\    const cmd = Cmd{ .op = .{ .set = 34 } };
        \\    update(&state, &cmd);
        \\    return read(&state);
        \\}
    ;
    try tests.checkSource(&s, head ++ body, "run", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ body, "run"));
}

test "a union switch assignment takes the first labeled break or the fallback" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { nop, num: u32 };
        \\const S = struct { value: U };
        \\fn copy(out: *S, src: *const S, list: []const S) void {
        \\    out.value = switch (src.value) {
        \\        .nop => found: {
        \\            for (list) |x| {
        \\                if (x.value == .num) break :found x.value;
        \\            }
        \\            break :found .nop;
        \\        },
        \\        .num => |x| .{ .num = x + 3 },
        \\    };
        \\}
        \\export fn answer() u32 {
        \\    var out = S{ .value = .nop };
        \\    const rows = [_]S{ .{ .value = .nop }, .{ .value = .{ .num = 7 } }, .{ .value = .{ .num = 9 } } };
        \\    copy(&out, &rows[0], &rows);
        \\    const first = out.value.num;
        \\    copy(&out, &rows[0], rows[0..1]);
        \\    if (out.value != .nop) return 1;
        \\    copy(&out, &rows[2], &rows);
        \\    return first * 2 + out.value.num;
        \\}
    , "answer", 26);
}

test "an enum switch stores the selected union payload through a borrowed pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { skip, left, right };
        \\const Item = union(enum) { a: u8, b: u8 };
        \\fn write(item: *Item, k: Kind, n: u8) void {
        \\    switch (k) {
        \\        .skip => return,
        \\        .left, .right => |kind| {
        \\            item.* = switch (kind) {
        \\                .left => .{ .a = n + 1 },
        \\                .right => .{ .b = n * 3 },
        \\                else => unreachable,
        \\            };
        \\        },
        \\    }
        \\}
        \\export fn run() u8 {
        \\    var item = Item{ .a = 0 };
        \\    write(&item, .right, 11);
        \\    write(&item, .skip, 2);
        \\    const first = item.b;
        \\    write(&item, .left, 8);
        \\    return first + item.a;
        \\}
    , "run", 42);
}

test "a loop can write a union nested in a borrowed record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Point = union(enum) { x: u32, y: u32 };
        \\const Box = struct { point: Point };
        \\const State = struct { box: Box };
        \\fn fill(s: *State, count: u32) void {
        \\    var i: u32 = 0;
        \\    while (i < count) : (i += 1) {
        \\        s.box.point = .{ .y = i * 5 };
        \\    }
        \\}
        \\export fn run() u32 {
        \\    var s = State{ .box = .{ .point = .{ .y = 2 } } };
        \\    fill(&s, 4);
        \\    return s.box.point.y;
        \\}
    , "run", 15);
}

test "nested switches share a fallible union return destination" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { nop, number: u32, other: u32 };
        \\fn read(k: u8, n: u8) error{Bad}!U {
        \\    return switch (k) {
        \\        1 => .{ .other = n },
        \\        9 => read(5, n),
        \\        else => switch (n) {
        \\            1 => .nop,
        \\            2 => .{ .number = k },
        \\            else => switch (k) { 3 => .nop, else => return error.Bad },
        \\        },
        \\    };
        \\}
        \\fn pick(k: u8, n: u8) u32 {
        \\    const u = read(k, n) catch return 9;
        \\    return switch (u) { .nop => 3, .number => |v| v, .other => |v| v + 1 };
        \\}
        \\export fn start() u32 {
        \\    return pick(1, 5) + pick(8, 2) * 2 + pick(7, 1) * 4 + pick(9, 0) * 8 + pick(3, 0) * 16 + pick(9, 2);
        \\}
    , "start", 159);
}

test "a captured record survives a fallible tuple return beside a borrowed pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = struct { x: u32 };
        \\const B = struct { y: u32 };
        \\const U = union(enum) { ok: B, missing };
        \\const global = A{ .x = 7 };
        \\fn get(n: u32) !U {
        \\    if (n == 1) return .missing;
        \\    return .{ .ok = .{ .y = n } };
        \\}
        \\fn pair(n: u32) !struct { *const A, B } {
        \\    const b = switch (try get(n)) { .ok => |v| v, .missing => return error.Bad };
        \\    return .{ &global, b };
        \\}
        \\fn sum(x: *const A, y: *const B) u32 { return x.x + y.y; }
        \\fn run(n: u32) !u32 {
        \\    const x, const y = try pair(n);
        \\    return sum(x, &y);
        \\}
        \\export fn start() u32 {
        \\    const x = run(11) catch return 1;
        \\    const y = run(1) catch 3;
        \\    return x + y;
        \\}
    , "start", 21);
}

test "an empty switch arm skips an inline try and its assignments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum(u8) { a, b, c };
        \\fn step(n: *u32, bad: bool) !void {
        \\    n.* += 1;
        \\    if (bad) return error.Stop;
        \\}
        \\inline fn run(mode: Mode, bad: bool, n: *u32) !u32 {
        \\    var x: u32 = 1;
        \\    switch (mode) {
        \\        .a, .b => {},
        \\        .c => { try step(n, bad); x += 3; },
        \\    }
        \\    n.* += 10;
        \\    return x;
        \\}
        \\fn answer(k: u8) u32 {
        \\    var n: u32 = 0;
        \\    const a = run(.a, true, &n) catch return 1;
        \\    const b = run(@fromBackingInt(k), false, &n) catch return 2;
        \\    const c = run(@fromBackingInt(k), true, &n) catch 5;
        \\    return a * 1000 + b * 100 + c * 10 + n;
        \\}
        \\export fn start() u32 { return answer(2) - answer(0); }
    , "start", 332);
}

test "switch joins concatenated arrays with an explicit result type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(n: u8) u8 {
        \\    const row: [3]u8 = switch (n) {
        \\        0 => [_]u8{1} ++ [_]u8{ 2, 3 },
        \\        else => [_]u8{ 4, 5 } ++ [_]u8{6},
        \\    };
        \\    return row[1];
        \\}
        \\export fn answer() u8 { return pick(0) + pick(1); }
    , "answer", 7);
}

test "switch joins concatenated arrays by total length" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn pick(n: u8) u8 {";
    const body =
        \\    const row = switch (n) {
        \\        0 => [_]u8{1} ++ [_]u8{ 2, 3 },
        \\        1 => [_]u8{n} ++ [_]u8{3} ++ [_]u8{4},
        \\        else => [_]u8{ 4, 5 } ++
    ;
    const tail =
        \\    };
        \\    return row[0] + 2 * row[1] + 3 * row[2];
        \\}
        \\export fn answer() u8 { return pick(0) + 2 * pick(1) + 3 * pick(2); }
    ;
    const valid = body ++ " [_]u8{6}," ++ tail;
    const known = "fn pick(comptime n: u8) u8 {";
    const different = body ++ " [_]u8{6,7}," ++ tail;
    try tests.checkSource(&s, head ++ valid, "answer", 148);
    try tests.checkSource(&s, known ++ valid, "answer", 148);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ different, "answer"));
    try tests.checkSource(&s, known ++ different, "answer", 148);
}

test "the sole continuing switch arm can return early from an expanded function" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn parse(kind: u8, more: bool, out: *u8) error{Other,More}!void {
        \\    switch (kind) {
        \\        1 => if (more) return error.More,
        \\        else => return error.Other,
        \\    }
        \\    out.* += 7;
        \\}
        \\fn probe(kind: u8, more: bool) u8 {
        \\    var out: u8 = 3;
        \\    parse(kind, more, &out) catch |err| switch (err) {
        \\        error.More => return out + 8,
        \\        error.Other => return out + 18,
        \\    };
        \\    return out;
        \\}
        \\export fn start() u8 {
        \\    if (probe(1, false) != 10) return 1;
        \\    if (probe(1, true) != 11) return 2;
        \\    return probe(2, false);
        \\}
    , "start", 21);
}

test "known union switch initializes the selected return storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Limit = union(enum) {
        \\    none, relative: u32, absolute: u32,
        \\    fn convert(t: Limit) Limit {
        \\        return switch (t) {
        \\            .none => .none,
        \\            .relative => |n| .{ .absolute = n + 2 },
        \\            .absolute => |n| .{ .absolute = n },
        \\        };
        \\    }
        \\};
        \\export fn start() u32 {
        \\    const empty = Limit.convert(.none);
        \\    if (empty != .none) return 1;
        \\    return Limit.convert(.{ .relative = 40 }).absolute;
        \\}
    , "start", 42);
}

test "scalar pointer prongs borrow the operand or a constant inline item" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(n: usize) usize {
        \\    var x = n;
        \\    switch (x) {
        \\        10 => |*p| {
        \\            if (@TypeOf(p) != *usize) return 0;
        \\            p.* = 42;
        \\        },
        \\        inline 73 => |*p| {
        \\            if (@TypeOf(p) != *const usize) return 0;
        \\            x = 3;
        \\            return p.*;
        \\        },
        \\        else => {},
        \\    }
        \\    return x;
        \\}
        \\export fn answer() usize {
        \\    if (pick(19) != 19 or pick(73) != 73) return 0;
        \\    return pick(10);
        \\}
    , "answer", 42);
}

test "inline error fallback specializes each remaining name" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn pick(n: u8) u8 {
        \\    const E = error{ Z, A, Q };
        \\    var x = E.A;
        \\    if (n == 1) x = error.Z;
        \\    if (n == 2) x = error.Q;
        \\    switch (x) {
        \\        error.A => {},
        \\        inline else => |v| comptime if (v == error.A) @compileError("excluded"),
        \\    }
        \\    switch (x) {
        \\        error.A => {},
        \\        inline else => |v| return if (v == error.Z) 73 else 19,
        \\    }
        \\    return 42;
        \\}
        \\export fn answer() u8 {
        \\    if (pick(1) != 73 or pick(2) != 19) return 0;
        \\    return pick(0);
        \\}
    ;
    try tests.checkSource(&s, source, "answer", 42);
    var bad = source.*;
    bad[std.mem.find(u8, source, "A) @compileError").?] = 'Q';
    try testing.expectError(error.ComptimeError, s.compile(&bad, "answer"));
}

test "slice destinations coerce each switch arm before joining its pointer and length" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(c: u8) []const u8 {
        \\    return switch (c) { 0 => &[_]u8{20}, else => &[_]u8{22, 99} };
        \\}
        \\fn score(c: u8) u8 {
        \\    var x: []const u8 = undefined;
        \\    x = switch (c) { 0 => &[_]u8{c}, else => ([_]u8{c, 33})[0..] };
        \\    if (x.len != c + 1 or x[0] != c) return 0;
        \\    return pick(c)[0];
        \\}
        \\export fn start() u8 { return score(0) + score(1); }
    , "start", 42);
}

test "returned slice switch joins byte arrays and an empty literal" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { none, long, short };
        \\fn pick(kind: Kind) []const u8 {
        \\    return switch (kind) {
        \\        .long => &[_]u8{ 1, 2, 19 },
        \\        .short => &[_]u8{ 23 },
        \\        .none => &.{},
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (pick(.none).len != 0) return 1;
        \\    return pick(.long)[2] + pick(.short)[0];
        \\}
    , "start", 42);
}

test "returned union switch initializes defaulted payloads and a void tag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { none, pair, single };
        \\fn Make(comptime seed: u32) type {
        \\    return struct {
        \\        const Self = @This();
        \\        value: u32,
        \\        pub fn init() Self {
        \\            const initial = seed + 2;
        \\            return .{ .value = initial };
        \\        }
        \\    };
        \\}
        \\const Word = Make(5);
        \\const U = union(Kind) {
        \\    none: void,
        \\    pair: struct { first: Word = .init(), second: u32 = 28 },
        \\    single: struct { value: u32 = 7 },
        \\    fn init(kind: Kind) U {
        \\        return switch (kind) {
        \\            .pair => .{ .pair = .{} },
        \\            .single => .{ .single = .{} },
        \\            .none => .none,
        \\        };
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var a = U.init(.pair);
        \\    const b = U.init(.single);
        \\    if (U.init(.none) != .none) return 1;
        \\    switch (a) {
        \\        .pair => |*p| { p.second += b.single.value; return p.first.value + p.second; },
        \\        else => return 2,
        \\    }
        \\}
    , "start", 42);
}

test "a ring buffer switch checks only the selected range and preserves its borrow" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\    const end = start + len;
        \\    const wrapped, const overflow = @subWithOverflow(end, buf.len);
        \\    const space = switch (overflow) {
        \\        1 => buf[end..],
        \\        0 => buf[wrapped..start],
        \\    };
        \\    return if (space.len > 0) space else null;
        \\}
        \\export fn run() u8 {
        \\    var bytes = [_]u8{ 0, 1, 2, 3, 4, 5 };
        \\    const tail = free(&bytes, 1, 3) orelse return 0;
        \\    const head = free(&bytes, 4, 3) orelse return 0;
        \\    if (tail.len != 2 or head.len != 3 or free(&bytes, 2, 6) != null) return 0;
        \\    tail[0] = 40;
        \\    head[0] = 2;
        \\    return bytes[4] + bytes[1];
        \\}
    ;
    const signature = "fn free(buf: []u8, start: usize, len: usize) ?[]u8 {";
    try tests.checkSource(&s, signature ++ body, "run", 42);
    try testing.expectError(error.TypeMismatch, s.begin("fn free(buf: []const u8, start: usize, len: usize) ?[]u8 {" ++ body, "run"));
    try tests.checkSource(&s, signature ++
        \\    var tmp: [6]u8 = undefined;
        \\    const space = switch (len) { 0 => tmp[0..start], else => buf[start..] };
        \\    return space;
        \\}
        \\export fn run() u8 {
        \\    var bytes: [6]u8 = undefined;
        \\    _ = free(&bytes, 1, 0);
        \\    return 0;
        \\}
    , "run", 0);
}

test "pointer switch compares whole addresses without loading the pointee" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\export fn start() u32 {
        \\    const S = struct {
        \\        const X = struct { field: u32 };
        \\        const a = @as(*X, @ptrFromInt(0x1340));
        \\        const b = @as(*X, @ptrFromInt(0x28c));
        \\        const other = @as(*X, @ptrFromInt(0x1_0000_1340));
        \\        fn pick(p: *X) u32 {
        \\            switch (p) {
        \\                a => return 7,
        \\                b => |v| return @intCast(@intFromPtr(v) - 0x289),
        \\                else => return 9,
        \\            }
        \\        }
        \\    };
        \\    if ((comptime S.pick(S.b)) != 3) return 0;
        \\    return S.pick(S.b) * 100 + S.pick(S.other) * 10 + S.pick(S.a);
        \\}
    , "start");
    var frames: [2]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    var mem = memory.Memory.init(&.{});
    const graph = try tests.prepareGraph(&s, "start", &mem);
    try testing.expectEqual(397, try graph.execute(&.{}, &frames, &scratch, .{ .blocks = 32 }, &mem));
}

test "platform switches in loops and nested enum results follow the defining file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Result = enum(u8) { a = 7, b = 19, c = 31 };
        \\fn pick(n: u8) Result {
        \\    return switch (n) {
        \\        0 => .c,
        \\        else => switch (native_os) { .linux => .a, else => .b },
        \\    };
        \\}
        \\fn add(sum: *u8, n: u8) void { sum.* += n; }
        \\pub fn run(bytes: []const u8) u8 {
        \\    var sum: u8 = 0;
        \\    for (bytes) |n| switch (native_os) {
        \\        .windows => add(&sum, 1),
        \\        else => add(&sum, n),
        \\    };
        \\    return sum + @backingInt(pick(sum));
        \\}
    ;
    const platform = "const target = @import(\"builtin\"); const native_os = target.os.tag;\n";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\pub const OS = enum { linux, windows };
        \\pub const native_os: OS = .windows;
        \\export fn start() u8 { return @import("api.zig").run("AB"); }
        },
        .{ .path = "api.zig", .bytes = platform ++ body },
    };
    try tests.checkFiles(&s, &files, "start", 138);
    files[1].bytes = "const OS = @import(\"root.zig\").OS; const native_os: OS = .windows;\n" ++ body;
    try tests.checkFiles(&s, &files, "start", 21);
}

test "a known switch ignores stores in an unselected value block" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(input: anytype) u8 {
        \\    var count: u8 = 3;
        \\    const value = switch (@typeInfo(@TypeOf(input)).int.bits) {
        \\        8 => input,
        \\        else => blk: {
        \\            count = 10;
        \\            break :blk count;
        \\        },
        \\    };
        \\    return value + count;
        \\}
        \\export fn start() u8 { return choose(@as(u8, 39)); }
    , "start", 42);
}

test "runtime switch value blocks join the result and only the selected stores" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { skip, plain, left, right, invalid };
        \\fn choose(mode: Mode, n: u8, hits: *u8) u8 {
        \\    var marker: u8 = 1;
        \\    const count = switch (mode) {
        \\        .skip => return 99,
        \\        .plain => 2 * n,
        \\        .left => l: {
        \\            hits.* += 1;
        \\            marker = 10;
        \\            break :l n + marker;
        \\        },
        \\        .right => r: {
        \\            hits.* += 5;
        \\            marker = 30;
        \\            break :r n;
        \\        },
        \\        .invalid => unreachable,
        \\    };
        \\    return marker + count;
        \\}
        \\export fn start() u8 {
        \\    var hits: u8 = 0;
        \\    if (choose(.skip, 7, &hits) != 99 or hits != 0) return 1;
        \\    if (choose(.plain, 7, &hits) != 15 or hits != 0) return 2;
        \\    if (choose(.left, 7, &hits) != 27 or hits != 1) return 3;
        \\    if (choose(.right, 7, &hits) != 37 or hits != 6) return 4;
        \\    return 0;
        \\}
    , "start", 0);
}

test "an optional pointer switch joins assignments only from live prongs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Mode = enum { skip, pos, stream, fail };
        \\fn choose(mode: Mode, n: u64) error{Skip,Fail}!u64 {
        \\    var len: u64 = 9;
        \\    var off: i64 = undefined;
        \\    const ptr: ?*i64 = switch (mode) {
        \\        .skip => return error.Skip,
        \\        .pos => p: {
        \\            len = @min(len, n);
        \\            off = @intCast(n);
        \\            break :p &off;
        \\        },
        \\        .stream => null,
        \\        .fail => return error.Fail,
        \\    };
        \\    if (ptr) |p| return @as(u64, @intCast(p.*)) + len;
        \\    return len;
        \\}
        \\export fn start() u32 { return @intCast(choose(.
    ;
    inline for (.{ "pos", "stream", "skip", "fail" }, .{ 14, 9, 3, 3 }) |mode, expected| {
        try tests.checkSource(&s, source ++ mode ++ ", 7) catch 3); }", "start", expected);
    }
    const head =
        \\fn run(n: u8) u32 {
        \\    var x: u32 = undefined;
        \\    const p: ?*u32 = switch (n) {
        \\        1 => blk: { x = 10; break :blk &x; },
        \\        else =>
    ;
    const tail =
        \\    };
        \\    if (p) |q| q.* += 1;
        \\    return x;
        \\}
        \\export fn start() u32 { return run(1) * 100 + run(2); }
    ;
    try testing.expectError(error.Uninitialized, s.begin(head ++ "null," ++ tail, "start"));
    try tests.checkSource(&s, head ++ "blk: { x = 23; break :blk null; }," ++ tail, "start", 1123);
}

test "returning prongs leave an argument switch before the comparison and call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\var log: u32 = 0;
        \\fn mark(n: u32) void { log = log * 10 + n; }
        \\fn check(ok: bool) void { mark(if (ok) 4 else 5); }
        \\fn run(n: u32) error{Failed}!u32 {
        \\    defer mark(9);
        \\    check(7 == switch (n) {
        \\        0 => return error.Failed,
        \\        1, 2 => |v| {
        \\            defer mark(3);
        \\            mark(v);
        \\            return 8;
        \\        },
        \\        3 => @as(u32, 6),
        \\        else => |v| v,
        \\    });
        \\    return 1;
        \\}
        \\export fn start() u32 { log = 0; const value = run(
    ;
    inline for (.{ "0", "2", "3", "7" }, .{ 96, 2398, 591, 491 }) |arg, expected| {
        try tests.checkSource(&s, source ++ arg ++ ") catch 6; return log * 10 + value; }", "start", expected);
    }
    try tests.checkSource(&s,
        \\fn pick(n: u32) u32 {
        \\    return 10 + switch (n) {
        \\        0 => return 1,
        \\        2 => @as(u32, 3),
        \\        4 => |v| v,
        \\        else => |v| return v,
        \\    };
        \\}
        \\export fn start() u32 { return pick(0)*1000000 + pick(2)*10000 + pick(4)*100 + pick(5); }
    , "start", 1131405);
}

test "a catch switch can skip a destructure after cleaning up its arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\var log: u32 = 0;
        \\fn record(n: u32) void { log = log * 10 + n; }
        \\fn size(n: u32) error{Canceled, Missing}!u32 {
        \\    if (n == 0) return error.Canceled;
        \\    if (n == 1) return error.Missing;
        \\    return n + 7;
        \\}
        \\fn run(mode: u32, n: u32) error{Canceled}!u32 {
        \\    var fallback: u32 = 5;
        \\    done: {
        \\        const a: u32, const b: u32 = switch (mode) {
        \\            0 => blk: {
        \\                defer record(2);
        \\                fallback += 2;
        \\                const len = size(n) catch |err| switch (err) {
        \\                    error.Canceled => |e| return e,
        \\                    else => break :done,
        \\                };
        \\                record(1);
        \\                break :blk .{ len, n };
        \\            },
        \\            1 => .{ 10, 3 },
        \\            else => break :done,
        \\        };
        \\        record(3);
        \\        return a + b;
        \\    }
        \\    record(4);
        \\    return fallback;
        \\}
        \\export fn start() u32 { log = 0; const value = run(
    ;
    inline for (.{ "0, 0", "0, 1", "0, 2", "1, 0", "2, 0" }, .{ "2", "24", "123", "3", "4" }, .{ 6, 7, 11, 13, 5 }) |args, events, expected| {
        try tests.checkSource(&s, source ++ args ++ ") catch 6; if (log != " ++ events ++ ") return 0; return value; }", "start", expected);
    }
}

test "destructured slice exits retain each arm's length and backing" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(key: u8, text: []const u8) usize {
        \\    const word: []const u8, const changed: bool = pick: {
        \\        if (key == 0) break :pick .{ "hi", true };
        \\        if (key == 1) break :pick .{ "hello", false };
        \\        break :pick .{ text, false };
        \\    };
        \\    if (changed) return word.len * 10;
        \\    return word.len;
        \\}
        \\export fn start() usize { return run(0, "") + run(1, "") + run(2, "abcdefghijklmnopq"); }
    , "start", 42);
}

test "switch destructuring resolves an optional scalar alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Token = u32;
        \\const Key = enum { a, b };
        \\fn run(n: Token, key: Key) Token {
        \\    const first: Token, const label: ?Token = switch (key) {
        \\        .a => .{ n + 2, n },
        \\        .b => .{ n, null },
        \\    };
        \\    return first + (label orelse 0);
        \\}
        \\export fn start() u32 { return run(12, .a) + run(16, .b); }
    , "start", 42);
}

test "loop switch infers each tuple field across live arms" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn sum(input: []const u8) u16 {
        \\    var total: u16 = 0;
        \\    var i: usize = 0;
        \\    while (true) {
        \\        const n = input[i];
        \\        const a, const b, const c = switch (n) {
        \\            0 => unreachable,
        \\            1...2 => .{ n, 0, 0 },
        \\            3...10 => .{ @as(u16, 300), n - 3, @as(u8, 2) },
        \\            else => .{ 18, n - 11, 7 },
        \\        };
        \\        total += a;
        \\        total += b;
        \\        total += c;
        \\        i += 1;
        \\        if (i == input.len) break;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u16 { return sum(&.{ 2, 10, 12, 1 }); }
    , "start", 338);
}

test "runtime switch joins tuple stores only on arms reaching the destructure" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { ptr, empty, skip, other, fail };
        \\fn run(mode: Mode, n: u32) u32 {
        \\    var fallback: u32 = 6;
        \\    done: {
        \\        if (n == 0) break :done;
        \\        fallback = 11;
        \\        var x: u32 = n;
        \\        const p: ?*u32, const count: u32 = switch (mode) {
        \\            .ptr => blk: {
        \\                x += 2;
        \\                break :blk .{ &x, n + 3 };
        \\            },
        \\            .empty => .{ null, n + 5 },
        \\            .skip, .other => break :done,
        \\            .fail => return 17,
        \\        };
        \\        if (p) |q| return q.* + count;
        \\        return count;
        \\    }
        \\    return fallback;
        \\}
        \\export fn start() u32 {
        \\    return run(.ptr, 7) + run(.empty, 4) + run(.skip, 1) + run(.other, 2) + run(.fail, 3) + run(.fail, 0);
        \\}
    , "start", 73);
}

test "a switch can select null or a pointer to a local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn choose(n: u32, external: *u32) ?*u32 {
        \\    var local = external.*;
        \\    local += 1;
        \\    const p: ?*u32, const count: u32 = switch (n) {
        \\        1 => .{
    ;
    const tail =
        \\, local },
        \\        else => .{ null, 0 },
        \\    };
        \\    if (count == 0) return null;
        \\    return p;
        \\}
        \\export fn start() u32 { var x: u32 = 42; return choose(1, &x).?.*; }
    ;
    try tests.checkSource(&s, head ++ "external" ++ tail, "start", 42);
    try tests.checkCompileOnly(&s, head ++ "&local" ++ tail, "start");
}

test "tagged return resolves named record variants in the declaring file" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const api = @import("api.zig");
        \\const Data = struct { n: u8 };
        \\fn make(n: u8)
    ;
    const tail =
        \\ { return .{ .n = n }; }
        \\fn pick(key: u16) api.Choice {
        \\    return switch (key) {
        \\        2 => .{ .a = make(7) },
        \\        else => .{ .b = make(19) },
        \\    };
        \\}
        \\export fn main() u8 {
        \\    const first = pick(2);
        \\    const second = pick(10);
        \\    return first.a.n * 3 + second.b.n;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ " api.Data" ++ tail },
        .{ .path = "api.zig", .bytes =
        \\pub const Data = struct { n: u8 };
        \\pub const Choice = union(enum) { a: Data, b: Data };
        },
    };
    try tests.checkFiles(&s, &files, "main", 40);
    files[0].bytes = head ++ " Data" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "main"));
}

test "a field initializer calls a nested union's named self constructor across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Kind = enum {
        \\    raw, wrapped,
        \\    const Metadata = union(Kind) {
        \\        raw: void,
        \\        wrapped: struct { count: u32 =
    ;
    const tail =
        \\ },
        \\        fn init(kind: Kind) Metadata {
        \\            return switch (kind) {
        \\                .wrapped => .{ .wrapped = .{} },
        \\                .raw => .raw,
        \\            };
        \\        }
        \\        fn tag(m: Metadata) Kind { return m; }
        \\    };
        \\};
        \\const Box = struct { metadata: Kind.Metadata };
        \\fn make(kind: Kind) Box { return .{ .metadata = .init(kind) }; }
        \\export fn start() u32 {
        \\    const a = make(.raw);
        \\    const b = make(.wrapped);
        \\    if (a.metadata.tag() != .raw or b.metadata.tag() != .wrapped) return 0;
        \\    return b.metadata.wrapped.count;
        \\}
    ;
    try tests.checkSource(&s, head ++ "42" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "17" ++ tail, "start", 17);
}

test "tagged return keeps the declaring scope of a defaulted record field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api =
        \\pub const Interface = struct {
        \\    index: u32,
        \\    const none: Interface = .{ .index = 17 };
        \\};
        \\pub const Address = struct { port: u16, interface: Interface = .none };
        \\pub const Choice = union(enum) { addr: Address, other: u8 };
    ;
    const head =
        \\const api = @import("api.zig");
        \\const Interface = struct { index: u32 };
        \\fn make(port: u16) api.Address {
        \\    return .{ .port = port
    ;
    const tail =
        \\ };
        \\}
        \\fn pick(key: u16) api.Choice {
        \\    return switch (key) {
        \\        2 => .{ .addr = make(31) },
        \\        else => .{ .other = 3 },
        \\    };
        \\}
        \\export fn main() u32 {
        \\    const value = pick(2);
        \\    return value.addr.interface.index;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ ", .interface = .{ .index = 42 }" ++ tail },
        .{ .path = "api.zig", .bytes = api },
    };
    try tests.checkFiles(&s, &files, "main", 42);
    files[0].bytes = head ++ tail;
    try tests.checkFiles(&s, &files, "main", 17);
    files[0].bytes = head ++ ", .interface = .none" ++ tail;
    try testing.expectError(error.PrivateFunction, s.beginFiles(&files, "main"));
    files[0].bytes = head ++ ", .interface = Interface{ .index = 42 }" ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "main"));
}

test "runtime switch initializes only the selected tagged return payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Choice = union(enum) { a: u8, b: u8 };
        \\fn mark(count: *u8, n: u8) u8 {
        \\    count.* += 1;
        \\    return n;
        \\}
        \\fn pick(key: u16, count: *u8) Choice {
        \\    return switch (key) {
        \\        2 => .{ .a = mark(count, 7) },
        \\        10 => .{ .b = mark(count, 19) },
        \\        else => .{ .a = mark(count, 31) },
        \\    };
        \\}
        \\export fn main() u8 {
        \\    var count: u8 = 0;
        \\    const first = pick(2, &count);
        \\    const second = pick(10, &count);
        \\    const other = pick(99, &count);
        \\    if (count != 3) return 0;
        \\    return first.a * 3 + second.b * 2 + other.a;
        \\}
    , "main", 90);
}

test "runtime union record captures pass only borrowed payloads to pointer parameters" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const api = @import("api.zig");
        \\fn read(p: *const api.Op.Query) u32 { return p.code; }
        \\fn edit(p: *api.Op.Query) u32 { p.code += 1; return p.code; }
        \\fn run(op: api.Op) u32 {
        \\    switch (op) {
        \\        .other => |*p| return read(p),
        \\        .query =>
    ;
    const tail =
        \\    }
        \\}
        \\export fn start() u32 {
        \\    const table = api.Table{ .call = run };
        \\    return table.call(.{ .query = .{ .code = 301 } });
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ " |*p| return read(p)," ++ tail },
        .{ .path = "api.zig", .bytes =
        \\pub const Op = union(enum) {
        \\    query: Query, other: Query,
        \\    pub const Query = struct { code: u32 };
        \\};
        \\pub const Table = struct { call: *const fn (Op) u32 };
        },
    };
    try tests.checkFiles(&s, &files, "start", 301);
    files[0].bytes = head ++ " |p| return read(&p)," ++ tail;
    try tests.checkFiles(&s, &files, "start", 301);
    files[0].bytes = head ++ " |p| return read(p)," ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[0].bytes = head ++ " |*p| return edit(p)," ++ tail;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "loop union field switches join live value and pointer captures across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const view = "pub const View = struct { items: []";
    const api =
        \\Item };
        \\const Item = struct { op: Op };
        \\const Op = union(enum) {
        \\    const Payload = struct { code: u32 };
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Raw = struct { items: []u64 };
        \\const View = @import("api.zig").View;
        \\fn run(raw: *const anyopaque) u32 {
        \\    const v: *const View = @ptrCast(@alignCast(raw));
        \\    var i: usize = 0;
        \\    var sum: u32 = 0;
        \\    while (i < 2) {
        \\        const item = &v.items[i];
        \\        switch (item.op) {
        \\            .a => |p| { sum += p.code; },
        \\            .b => |*p| { p.code += 3; sum += p.code * 2; },
        \\        }
        \\        i += 1;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u32 {
        \\    var data = [_]u64{ 10, 0x10000001d };
        \\    const raw = Raw{ .items = &data };
        \\    return run(&raw);
        \\}
        },
        .{ .path = "api.zig", .bytes = view ++ api ++ "a: Payload, b: Payload };" },
    };
    try tests.checkFiles(&s, &files, "start", 74);
    files[1].bytes = view ++ api ++ "b: Payload, a: Payload };";
    try tests.checkFiles(&s, &files, "start", 55);
    files[1].bytes = view ++ "const " ++ api ++ "b: Payload, a: Payload };";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a by-value union field snapshots its record payload before alias writes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api =
        \\pub const View = struct { items: []Item };
        \\const Item = struct { prefix: u64, op: Op };
        \\pub const Op = union(enum) {
        \\    pub const Payload = struct { code: u32 };
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Raw = struct { items: []u64 };
        \\fn code(p: *const api.Op.Payload) u32 { return p.code; }
        \\fn read(op: api.Op) u32 {
        \\    switch (op) {
        \\        .a => |p| return p.code,
        \\        .b => |*p| return code(p) + 10,
        \\    }
        \\}
        \\fn run(raw: *const anyopaque) u32 {
        \\    const v: *const api.View = @ptrCast(@alignCast(raw));
        \\    const item = &v.items[0];
        \\    const saved = item.op;
        \\    switch (item.op) {
        \\        .a => |*p| { p.code += 4; },
        \\        .b => |*p| { p.code += 6; },
        \\    }
        \\    return read(saved) + read(item.op);
        \\}
        \\export fn start() u32 {
        \\    var data = [_]u64{ 2, 19 };
        \\    const raw = Raw{ .items = &data };
        \\    return run(&raw);
        \\}
        },
        .{ .path = "api.zig", .bytes = api ++ "a: Payload, b: Payload };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = api ++ "b: Payload, a: Payload };";
    try tests.checkFiles(&s, &files, "start", 64);
}

test "expanded union captures forward the bytes behind a local descriptor" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Buf = struct { data: []const u8, tag: u64 };
        \\const Box = struct { items: []Buf };
        \\const View = struct { items: []Item };
        \\const Item = struct { op: Op };
        \\const Op = union(enum) {
        \\    const Payload = struct { data: []const u8 };
        \\    a: Payload, b: Payload,
        \\};
        \\fn run(raw: *const anyopaque) u8 {
        \\    const v: *const View = @ptrCast(@alignCast(raw));
        \\    const item = &v.items[0];
        \\    return read(item.op);
        \\}
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 19, 0 };
        \\    var data = [_]Buf{.{ .data = &bytes, .tag = 1 }};
        \\    const raw = Box{ .items = &data };
        \\    bytes[1] = 121;
        \\    return run(&raw);
        \\}
    ;
    try tests.checkSource(&s, source ++
        \\fn read(op: Op) u8 {
        \\    switch (op) { .a => |p| return p.data[0], .b => |*p| return p.data[1] }
        \\}
    , "start", 121);
    try tests.checkSource(&s, source ++
        \\fn read(op: Op) u8 { return escape(op)[1]; }
        \\fn escape(op: Op) []const u8 {
        \\    switch (op) { .a => |*p| return p.data, .b => |p| return p.data }
        \\}
    , "start", 121);
}

test "type switch initializes the returned record only in the selected arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { a: u8, b: u8 };
        \\fn mark(n: *u8, x: u8) u8 { n.* += 1; return x; }
        \\fn choose(comptime T: type, n: *u8, x: u8) Pair {
        \\    return switch (T) {
        \\        u16 => .{ .a = mark(n, x), .b = 9 },
        \\        else => .{ .a = 2, .b = mark(n, x) },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    const a = choose(u16, &n, 3);
        \\    const b = choose(u32, &n, 7);
        \\    if (n != 2 or a.b != 9 or b.a != 2) return 0;
        \\    return a.a * 10 + b.b;
        \\}
    , "start", 37);
}

test "runtime union statement switch reads the selected payload by value or pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const U = union(enum) { pair: struct { x: u32, y: u32 }, small: u8, empty };
        \\fn decode(u: U) u32 {
        \\    switch (u) {
        \\        .small => |*p| return 100 + @as(u32, p.*),
        \\        .empty => return 7,
        \\        .pair => |v| return v.x - v.y,
        \\    }
        \\}
        \\const Table = struct { call: *const fn (U) u32 };
        \\export fn start() u32 { const t = Table{ .call = decode }; return t.call(.
    ;
    try tests.checkSource(&s, head ++ "{ .pair = .{ .x = 501, .y = 23 } }); }", "start", 478);
    try tests.checkSource(&s, head ++ "{ .small = 19 }); }", "start", 119);
    try tests.checkSource(&s, head ++ "empty); }", "start", 7);
}

test "a tag-only union switch rejoins live arms before the next statement" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(take: bool) u8 {
        \\    const U = union(enum) { live, done, number: u8 };
        \\    const u = if (take) U{ .number = 19 } else .live;
        \\    var n: u8 = 1;
        \\    switch (u) {
        \\        .live => {},
        \\        .number => n = 3,
        \\        else => unreachable,
        \\    }
        \\    return n + 1;
        \\}
        \\export fn start() u8 { return read(true) * 10 + read(false); }
    , "start", 42);
}

test "a switch joins values of a distinct result enum at its tag width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Input = enum { a, b, c, d };
        \\const Output = enum(u16) { a = 513, b = 257 };
        \\fn pick(input: Input) u16 {
        \\    const out: Output = switch (input) {
        \\        .a => .a,
        \\        .b => .b,
        \\        .c, .d => unreachable,
        \\    };
        \\    return @backingInt(out);
        \\}
        \\export fn start() u16 { return pick(.a) + 2 * pick(.b); }
    , "start", 1027);
}

test "a catch switch joins a returned slice with a recovery string" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { first, second };
        \\fn read(ok: bool) error{Short}![]const u8 {
        \\    if (!ok) return error.Short;
        \\    return "good";
        \\}
        \\fn render(mode: Mode) error{Short}![]const u8 {
        \\    return switch (mode) { .first => read(true), .second => read(false) };
        \\}
        \\fn size(mode: Mode) usize {
        \\    const text = render(mode) catch |err| switch (err) { error.Short => "bad" };
        \\    return text.len + text[0];
        \\}
        \\export fn start() usize { return 2 * size(.first) + size(.second); }
    , "start", 315);
}

test "switch joins null and borrowed slices on live edges" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(n: u8, a: []const u8, b: []const u8) u8 {
        \\    const view = switch (n) {
        \\        0 => null,
        \\        1 => a,
        \\        2 => b,
        \\        else => unreachable,
        \\    };
        \\    if (view == null) return 7;
        \\    const bytes = view.?;
        \\    return bytes[bytes.len - 1];
        \\}
        \\export fn start() u8 {
        \\    return pick(0, "x", "y") + pick(1, "\x10", "z") + pick(2, "q", "t\x13");
        \\}
    , "start", 42);
}

test "enum else capture returns through success and error cleanups" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Code = enum(u8) { ok = 0, full = 3, retry = 7, bad = 19 };
        \\const E = error{Full, Bad};
        \\fn translate(code: Code) E!u8 {
        \\    if (code == .retry) return 21;
        \\    return error.Bad;
        \\}
        \\fn run(code: Code, n: *u8) E!u8 {
        \\    defer n.* += 1;
        \\    errdefer n.* += 10;
        \\    switch (code) {
        \\        .ok => {},
        \\        .full => return error.Full,
        \\        else => |err| return translate(err),
        \\    }
        \\    return 9;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    const a = run(.retry, &n) catch return 1;
        \\    if (n != 1) return 2;
        \\    _ = run(.bad, &n) catch |e| return if (e == error.Bad) a + n + 9 else 0;
        \\    return 3;
        \\}
    , "start", 42);
}

test "returned switch on an imported union pointer binds value and const pointer captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const api =
        \\const root = @import("root.zig");
        \\fn small(v: root.Small) u32 { return v.code + 7; }
        \\fn large(p: *const root.Large) u32 { return p.code + p.extra; }
        \\pub fn read(u: *const root.U) u32 {
        \\    return switch (u.*) {
        \\        .small => |v| { return small(v); },
        \\        .large => |*p| { return large(p); },
        \\    };
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\pub const Small = struct { code: u32 };
        \\pub const Large = struct { code: u32, extra: u32 };
        \\pub const U = union(enum) { small: Small, large: Large };
        \\export fn start() u32 {
        \\    var u: U = .{ .small = .{ .code = 13 } };
        \\    const a = api.read(&u);
        \\    u = U{ .large = .{ .code = 301, .extra = 17 } };
        \\    return a * 1000 + api.read(&u);
        \\}
        },
        .{ .path = "api.zig", .bytes = api },
    };
    try tests.checkFiles(&s, &files, "start", 20318);
}

test "grouped union switch captures a common slice payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn empty(u: U) bool {
        \\    return switch (u) { .raw, .encoded => |bytes| bytes.len == 0 };
        \\}
    ;
    try tests.checkSource(&s, "const U = union(enum) { raw: []const u8, encoded: []const u8 };" ++ body ++
        \\export fn start() u8 {
        \\    if (empty(.{ .raw = "a" })) return 1;
        \\    if (!empty(.{ .encoded = "" })) return 2;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin("const U = union(enum) { raw: []const u8, encoded: []const u16 };" ++ body ++
        \\export fn start() u8 { return @intFromBool(empty(.{ .raw = "a" })); }
    , "start"));
}

test "a union pointer switch preserves the captured byte slice's sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn read(u: *const U) error{Missing}![:0]const u8 {
        \\    switch (u.*) {
        \\        .text => |bytes| return bytes,
        \\        else => return error.Missing,
        \\    }
        \\}
        \\const Raw = struct { bytes: []const u8, tag: usize };
        \\export fn start() usize {
        \\    var data = Raw{ .bytes = "*X", .tag = 0 };
        \\    const bytes = read(@ptrCast(&data)) catch return 0;
        \\    return bytes[0] + bytes.len;
        \\}
    ;
    try tests.checkSource(&s, "const U = union(enum) { text: [:0]const u8, number: u64 };" ++ body, "start", 44);
    try testing.expectError(error.TypeMismatch, s.begin("const U = union(enum) { text: []const u8, number: u64 };" ++ body, "start"));
}

test "union switch returns bind the selected payload before promoting the surviving value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Inner = struct { pub const Table = struct { x: u32 }; };
        \\const State = struct { u: ?union(enum) { early: struct { table: Inner.Table, y: u32 }, live: u32, late: u32 } };
        \\fn run(s: *const State) u32 {
        \\    const n = switch (s.u.?) {
        \\        .early => |v| { const x = v.table.x + v.y; return x; },
        \\        .live => |v| v,
        \\        .late => |v| return v + 9,
        \\    };
        \\    return n * 10;
        \\}
        \\const Raw = extern struct { x: u32, y: u32, tag: u32, present: u32 };
        \\export fn answer() u32 {
        \\    var data = Raw{ .x = 11, .y = 4, .tag = 0, .present = 1 };
        \\    const a = run(@ptrCast(&data));
        \\    data.tag = 1;
        \\    const b = run(@ptrCast(&data));
        \\    data.tag = 2;
        \\    return a * 1000000 + b * 1000 + run(@ptrCast(&data));
        \\}
    , "answer", 15110020);
}

test "a captured mutable slice keeps its record element type when widened to const" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { key: u64, value: u64 };
        \\const State = struct { u: ?union(enum) { missing, items: []Item } };
        \\fn run(s: *const State) u64 {
        \\    const items: []const Item = switch (s.u.?) {
        \\        .missing => return 42,
        \\        .items => |v| v,
        \\    };
        \\    return items[items.len - 1].value;
        \\}
        \\const Raw = extern struct { ptr: usize, len: usize, tag: usize, present: usize };
        \\export fn answer() u64 {
        \\    var items = [_]Item{ .{ .key = 1, .value = 7 }, .{ .key = 2, .value = 9 } };
        \\    var data = Raw{ .ptr = @intFromPtr(&items), .len = 2, .tag = 1, .present = 1 };
        \\    return run(@ptrCast(&data));
        \\}
    , "answer", 9);
}

test "return switch on a union slot forwards captured records and null" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u32 };
        \\fn inc(r: R) R { return .{ .n = r.n + 131 }; }
        \\const U = union(enum) {
        \\    none, a: R, b: R,
        \\    fn read(self: U) ?R {
        \\        return switch (self) {
        \\            .none => null,
        \\            .a => |v| v,
        \\            .b => |v| inc(v),
        \\        };
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var u: U = undefined;
        \\    u = U{ .a = .{ .n = 13 } };
        \\    const a = u.read() orelse return 1;
        \\    u = U{ .b = .{ .n = 7 } };
        \\    const b = u.read() orelse return 2;
        \\    u = U{ .none = {} };
        \\    const c = u.read() orelse return a.n * 1000 + b.n;
        \\    return c.n;
        \\}
    , "start", 13138);
}

test "loop switch pointer captures update the payload and carry writes across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const U = union(enum) { a: u8, b: u8 };
        \\fn bump(p: *u8) void { p.* += 1; }
        \\fn read(p: *u8) u8 { return p.*; }
        \\export fn start() u8 {
        \\    var u: U = .{ .a = 2 };
        \\    var sum: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < 3) : (i += 1) {
        \\        switch (u) {
        \\            .a => |*p|
    ;
    const tail =
        \\            .b => unreachable,
        \\        }
        \\        sum += 1;
        \\    }
        \\    return sum + u.a;
        \\}
    ;
    try tests.checkSource(&s, head ++ " { p.* += 2; sum += p.*; }," ++ tail, "start", 29);
    try tests.checkSource(&s, head ++ " { p.* += 3; sum += p.*; }," ++ tail, "start", 38);
    try tests.checkSource(&s, head ++ " bump(p)," ++ tail, "start", 8);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ " read(p)," ++ tail, "start"));
}

test "integer switch arms and fallback select an imported enum" {
    const root =
        \\const File = @import("File.zig");
        \\fn classify(code: u8) u8 {
        \\    const kind: File.Kind = switch (code) {
        \\        4 => .directory,
        \\        8 => .file,
        \\        else => .unknown,
        \\    };
        \\    return @backingInt(kind);
        \\}
        \\export fn start() u8 { return classify(4) + 3 * classify(8) + 9 * classify(255); }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "File.zig", .bytes = "pub const Kind = enum { file, directory, unknown };" },
    }, "start", 19);
}

test "a switch returning an anonymous tagged union can exit without initializing the payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(n: u8) !union(enum) { a: u64, b: u64 } {
        \\    return switch (n) {
        \\        0 => .{ .a = 21 },
        \\        1 => .{ .b = 13 },
        \\        else => return error.Bad,
        \\    };
        \\}
        \\fn run(n: u8) u64 {
        \\    const value = read(n) catch return 3;
        \\    return switch (value) { .a => |v| v * 2, .b => |v| v };
        \\}
        \\export fn answer() u64 { return run(0) + run(1) + run(2); }
    , "answer", 58);
}

test "switch prongs initialize the return slot before leaving the arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { skip, read, fail };
        \\const Result = struct { value: u8 };
        \\fn bump(n: *u8) void { n.* += 11; }
        \\fn read(mode: Mode, n: *u8) error{Failed}!Result {
        \\    switch (mode) {
        \\        .skip => return .{ .value = 3 },
        \\        else => {},
        \\    }
        \\    switch (mode) {
        \\        .read => {
        \\            n.* += 5;
        \\            defer bump(n);
        \\            return .{ .value = n.* };
        \\        },
        \\        else => return error.Failed,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 7;
        \\    const a = read(.skip, &n) catch return 1;
        \\    const b = read(.read, &n) catch return 2;
        \\    _ = read(.fail, &n) catch return a.value * 2 + b.value + n;
        \\    return 0;
        \\}
    , "start", 41);
}

test "a loop switch returns a record with mutations from every retry" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Result = struct { total: u32, last: u32 };
        \\fn poll(out: *u32, left: u32) u32 {
        \\    out.* += 5;
        \\    return left;
        \\}
        \\fn read(count: u32) error{Failed}!Result {
        \\    var left = count;
        \\    var total: u32 = 7;
        \\    var out: u32 = 11;
        \\    while (true) switch (poll(&out, left)) {
        \\        0 => return .{ .total = total, .last = out },
        \\        else => {
        \\            total += left;
        \\            left -= 1;
        \\            continue;
        \\        },
        \\    };
        \\}
        \\export fn start() u32 {
        \\    const a = read(0) catch return 1;
        \\    const b = read(3) catch return 2;
        \\    return a.last * 10000 + b.last * 100 + b.total;
        \\}
    , "start", 163113);
}

test "a loop switch returns a record from a known default arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Result = struct { value: u32 };
        \\fn read(n: u32) Result {
        \\    while (true) switch (@as(u8, 1)) {
        \\        0 => continue,
        \\        else => return .{ .value = n + 3 },
        \\    };
        \\}
        \\export fn start() u32 { return read(39).value; }
    , "start", 42);
}

test "union pointer captures meet the alignments of all prong labels" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const U = union(enum) { low: u8 align(2), high: u8 align(8), plain: u8 };
        \\    const S = struct {
        \\        fn read() u8 {
        \\            const u = U{ .high = 37 };
        \\            switch (u) {
        \\                .high => |*p| if (@TypeOf(p) != *align(8) const u8) unreachable,
        \\                else => unreachable,
        \\            }
        \\            switch (u) {
        \\                .low, .high => |*p| if (@TypeOf(p) != *align(2) const u8) unreachable,
        \\                else => unreachable,
        \\            }
        \\            switch (u) {
        \\                .high, .plain => |*p| return if (@TypeOf(p) == *align(1) const u8) p.* else 0,
        \\                else => unreachable,
        \\            }
        \\        }
        \\    };
        \\    return S.read();
        \\}
    , "start", 37);
}

test "inline union pointer captures respect the incoming pointer alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const U = union(enum) {
        \\    left: u32, right: u32,
        \\    fn read(u: *align(2) const @This()) u32 {
        \\        switch (u.*) {
        \\            inline .left, .right => |*p| return
    ;
    const suffix =
        \\        }
        \\    }
        \\};
        \\export fn start() u32 {
        \\    const right = U{ .right = 71 };
        \\    return U.read(&.{ .left = 13 }) + U.read(&right);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ " if (@TypeOf(p) == *align(2) const u32) p.* else 0," ++ suffix, "start", 84);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ " @as(*const u32, p).*," ++ suffix, "start"));
}

test "signed switch arms cast to a captured type before reinterpreting bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Machine(comptime Signed: type) type { return struct {
        \\    const Value = union(enum) { num: u16, other };
        \\    fn wrap(x: anytype) Value {
        \\        const info = @typeInfo(@TypeOf(x)).int;
        \\        if (@sizeOf(@TypeOf(x)) > 2) return .{ .num = switch (info.signedness) {
        \\            .signed => @bitCast(@as(Signed, @truncate(x))),
        \\            .unsigned => @truncate(x),
        \\        } };
        \\        return .{ .num = switch (info.signedness) {
        \\            .signed => @bitCast(@as(Signed, @intCast(x))),
        \\            .unsigned => @intCast(x),
        \\        } };
        \\    }
        \\}; }
        \\export fn start() u16 {
        \\    const M = Machine(i16);
        \\    if (M.wrap(@as(i8, -2)).num != 65534) return 1;
        \\    if (M.wrap(@as(u8, 255)).num != 255) return 2;
        \\    return M.wrap(@as(i32, -65494)).num;
        \\}
    , "start", 42);
}

test "wide switch items preserve untyped comptime integers in captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(comptime x: comptime_int) comptime_int {
        \\    return switch (x) {
        \\        0 => 1,
        \\        0x1_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000 => 7,
        \\        else => |n| n >> 175,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (pick(1 << 176) != 7) return 1;
        \\    if (pick(3 << 175) != 3) return 2;
        \\    if (pick(-(1 << 176)) != -2) return 3;
        \\    return 0;
        \\}
    , "start", 0);
}

test "wide switch items call integer limit functions with the generic type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn maxInt(comptime T: type) comptime_int {
        \\    const info = @typeInfo(T).int;
        \\    return (1 << (info.bits - @intFromBool(info.signedness == .signed))) - 1;
        \\}
        \\fn minInt(comptime T: type) comptime_int {
        \\    const info = @typeInfo(T).int;
        \\    return switch (info.signedness) { .unsigned => 0, .signed => -(1 << (info.bits - 1)) };
        \\}
        \\fn pick(comptime T: type, x: T) u32 {
        \\    return switch (x) { minInt(T) => 0, 10...15 => 1, maxInt(T) => 2, else => 3 };
        \\}
        \\export fn answer() u8 {
        \\    if (pick(u64, 0) != 0 or pick(i64, -1000) != 3) return 1;
        \\    if (pick(u128, 0xffffffffffffffffffffffffffffffff) != 2) return 2;
        \\    if (pick(i128, -170141183460469231731687303715884105728) != 0) return 3;
        \\    if (pick(i128, 12) != 1) return 4;
        \\    return 42;
        \\}
    , "answer", 42);
}

test "wide switch items retain grouped ranges and captures at runtime and comptime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn pick(a: u128, b: i500) u8 {
        \\    switch (a) {
        \\        0, 3...0xffffffffffffffffffffabcd, 0xffffffffffffffffffffef00 => return 1,
        \\        0xffffffffffffffffffffffffffff0000...0xfffffffffffffffffffffffffffffff0 => |v| {
        \\            if (v != 0xffffffffffffffffffffffffffff1234) return 2;
        \\        },
        \\        else => return 3,
        \\    }
        \\    switch (b) {
        \\        0xffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff0000...0xffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff1234 => return 4,
        \\        0xffff1234, 0xffffffffffffffffffff0123...0xffffffffffffffffffff4567 => |v| {
        \\            if (v != 0xffff1234) return 5;
        \\        },
        \\        else => return 6,
        \\    }
        \\    return 42;
        \\}
        \\export fn answer() u8 {
        \\    if ((comptime pick(0xffffffffffffffffffffffffffff1234, 0xffff1234)) != 42) return 7;
        \\    return pick(0xffffffffffffffffffffffffffff1234, 0xffff1234);
        \\}
    , "answer");
    var frames: [2]ir.Frame = undefined;
    var scratch: [1024]u64 = undefined;
    var cells: [1024]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "answer", &mem);
    try testing.expectEqual(42, try graph.execute(&.{}, &frames, &scratch, .{ .blocks = 128 }, &mem));
}

test "a retry loop initializes its terminal result before unwinding" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { inner: struct { n: u8 }, m: u8 };
        \\var calls: u8 = 0;
        \\fn mark() void { calls += 1; }
        \\fn fill(buf: []u8) u8 {
        \\    buf[0] = 37;
        \\    return buf[0] + @as(u8, @intCast(buf.len));
        \\}
        \\fn pick(start: u8) error{Bad}!R {
        \\    var i = start;
        \\    while (true) {
        \\        defer mark();
        \\        var word: u64 = undefined;
        \\        const m = fill(@ptrCast(&word));
        \\        if (i == 0) { i += 1; continue; }
        \\        if (i == 2) return error.Bad;
        \\        return .{ .inner = .{ .n = calls }, .m = m };
        \\    }
        \\}
        \\export fn probe() u8 {
        \\    const r = pick(0) catch return 0;
        \\    _ = pick(2) catch return r.inner.n * 10 + r.m + calls;
        \\    return 1;
        \\}
    , "probe", 58);
}

test "wide switch items validate both endpoints even after a constant match" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn start() u8 { return switch (@as(i129, 0)) { 0 => 42, ";
    const suffix = " => 1, else => 2 }; }";
    const top = "0xffffffffffffffffffffffffffffffff";
    const bottom = "-0x100000000000000000000000000000000";
    try tests.checkSource(&s, prefix ++ "@intCast(" ++ bottom ++ ")...-1, 1..." ++ top ++ " - 1" ++ suffix, "start", 42);
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ bottom ++ " - 1...-1" ++ suffix, "start"));
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "1..." ++ top ++ " + 1" ++ suffix, "start"));
    try testing.expectError(error.DuplicateSwitchValue, s.begin(prefix ++ top ++ ", 1..." ++ top ++ suffix, "start"));
    try testing.expectError(error.UnsupportedExpression, s.begin(prefix ++ top ++ "...1" ++ suffix, "start"));
}

test "wide switch items match native integers around carries and signed limits" {
    inline for (.{ i65, u65, i127, u128, i129, u129, i192, u193, i500 }) |T| {
        const bits = @bitSizeOf(T);
        const U = @Int(.unsigned, bits);
        const min = std.math.minInt(T);
        const max = std.math.maxInt(T);
        const center = if (min < 0) 0 else 1 << 63;
        const edge = switch (T) {
            i65 => -(1 << 63),
            u65, i127, u128, i129 => 1 << 64,
            u129 => 1 << 128,
            i192 => -(1 << 128),
            u193 => 1 << 192,
            i500 => -(1 << 448),
            else => unreachable,
        };
        const source = try testing.allocator.printSentinel(
            \\fn pick(x: {s}) u8 {{
            \\    return switch (x) {{
            \\        {d}, {d}...{d} => 7,
            \\        {d}...{d} => 11,
            \\        {d} => 19,
            \\        else => 23,
            \\    }};
            \\}}
            \\export fn start() u8 {{ return pick(0); }}
        , .{ @typeName(T), min, center - 1, center + 2, edge - 2, edge + 1, max }, 0);
        defer testing.allocator.free(source);
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try s.begin(source, "start");
        var frames: [2]ir.Frame = undefined;
        var scratch: [1024]u64 = undefined;
        var cells: [1024]memory.Cell = undefined;
        var constants = memory.Memory.init(&cells);
        const graph = try tests.prepareGraph(&s, s.state.building.units.keys()[1], &constants);
        for ([_]T{ min, min + 1, center - 2, center - 1, center, center + 2, center + 3, edge - 3, edge - 2, edge - 1, edge, edge + 1, edge + 2, max - 1, max }) |x| {
            const expected: u8 = if (x == min or (x >= center - 1 and x <= center + 2)) 7 else if (x >= edge - 2 and x <= edge + 1) 11 else if (x == max) 19 else 23;
            var mem = constants;
            var args: [if (bits <= 128) 2 else 1]u64 = undefined;
            if (bits <= 128) {
                const pair: u128 = @bitCast(@as(if (min < 0) i128 else u128, x));
                args = .{ @truncate(pair), @truncate(pair >> 64) };
            } else {
                var bytes: [@divCeil(bits, 64) * 8]u8 = @splat(0);
                std.mem.writePackedInt(U, &bytes, 0, @bitCast(x), .little);
                args[0] = try mem.input(&bytes, 8);
            }
            try testing.expectEqual(expected, try graph.execute(&args, &frames, &scratch, .{ .blocks = 128 }, &mem));
        }
    }
}

test "case items on a file constant union use its tag namespace" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const U = union(enum) { a: u8, b: u8 }; const value = U{ .";
    const tail =
        \\ = 13 };
        \\export fn start() u8 { return switch (value) { U.a => |x| x, U.b => |x| x + 5 }; }
    ;
    try tests.checkSource(&s, head ++ "b" ++ tail, "start", 18);
    try tests.checkSource(&s, head ++ "a" ++ tail, "start", 13);
}

test "case items resolve declaration literals in the operand enum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const base = ";
    const tail =
        \\;
        \\const E = enum(u8) {
        \\    bar = 3, _,
        \\    const code = base + 1;
        \\    const foo: @This() = @fromBackingInt(@intCast(code));
        \\};
        \\fn pick(e: E) u8 { return switch (e) { .bar => 1, .foo => 2, else => 4 }; }
        \\export fn start() u8 { return pick(@fromBackingInt(10)) + 8 * pick(.foo); }
    ;
    try tests.checkSource(&s, head ++ "9" ++ tail, "start", 18);
    try tests.checkSource(&s, head ++ "11" ++ tail, "start", 20);
    try testing.expectError(error.DuplicateSwitchValue, s.begin(head ++ "2" ++ tail, "start"));
    try testing.expectError(error.OutOfRange, s.begin(head ++ "255" ++ tail, "start"));
}

test "case items evaluate sibling calls with comptime arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const S = struct { fn num(n: u32) u32 { return n * ";
    const tail =
        \\; }
        \\    fn typed(comptime T: type, n: T) T { return n * 5; }
        \\    fn pick(x: u32, comptime factor: u32) u8 {
        \\        return switch (x) { num(factor) => 1, typed(u32, factor) => 2, else => 4 };
        \\    }
        \\};
        \\export fn start() u8 { return S.pick(12, 4) + 8 * S.pick(15, 3); }
    ;
    try tests.checkSource(&s, head ++ "3" ++ tail, "start", 17);
    try tests.checkSource(&s, head ++ "6" ++ tail, "start", 20);
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\fn id(n: u8) u8 { return n; }
        \\fn pick(x: u8) u8 { return switch (x) { id(x) => 1, else => 2 }; }
        \\export fn start() u8 { return pick(7); }
    , "start"));
}

test "case items evaluate labeled blocks in comptime scope" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(x: u32, comptime factor: u32) u8 {
        \\    return switch (x) { blk: { var n = 7; n *= factor; break :blk n; } => 9, else => 2 };
        \\}
        \\export fn start() u8 { return pick(21, 3) + 4 * pick(21, 4); }
    , "start", 17);
}

test "selected enum arm evaluates locals before breaking to the enclosing type switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { add, sub, invalid };
        \\fn choose(x: u8, comptime mode: Mode) u8 {
        \\    const y = done: switch (@typeInfo(@TypeOf(x))) {
        \\        .int => switch (mode) {
        \\            .add, .sub => {
        \\                const n = x + 2;
        \\                break :done switch (mode) {
        \\                    .add => n + 1,
        \\                    .sub => n - 1,
        \\                    .invalid => comptime unreachable,
        \\                };
        \\            },
        \\            .invalid => unreachable,
        \\        },
        \\        else => x,
        \\    };
        \\    return y;
        \\}
        \\export fn start() u8 { return choose(20, .add) + choose(18, .sub); }
    , "start", 42);
}

test "loop switch initializes nested return fields only on success" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { inner: struct { n: u8 }, m: u8 };
        \\fn pick(start: u8) error{Bad}!R {
        \\    var i = start;
        \\    while (true) {
        \\        switch (i) {
        \\            0 => { i += 1; continue; },
        \\            1 => return .{ .inner = .{ .n = i }, .m = 41 },
        \\            else => return error.Bad,
        \\        }
        \\    }
        \\}
        \\export fn probe() u8 {
        \\    const r = pick(0) catch return 0;
        \\    _ = pick(2) catch return r.inner.n + r.m;
        \\    return 1;
        \\}
    , "probe", 42);
}

test "loop initializes a nested field through a writable parameter or local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Child = struct { inner: struct { n: u8 } };
        \\const R = struct { child: ?Child, guard: u8 };
    ;
    const body =
        \\    var i: u8 = 0;
        \\    while (i < count) : (i += 1) {
        \\        if (i == 0) {
        \\            p.guard += 1;
        \\        } else {
        \\            p.child = .{ .inner = .{ .n = i } };
        \\        }
        \\    }
    ;
    try tests.checkSource(&s, types ++ "fn fill(p: *R, count: u8) void {" ++ body ++
        \\}
        \\export fn probe() u8 {
        \\    var r = R{ .child = null, .guard = 39 };
        \\    fill(&r, 3);
        \\    return r.child.?.inner.n + r.guard;
        \\}
    , "probe", 42);
    try tests.checkSource(&s, types ++
        \\fn fill(count: u8) u8 {
        \\    var p = R{ .child = null, .guard = 39 };
    ++ body ++
        \\    return p.child.?.inner.n + p.guard;
        \\}
        \\export fn probe() u8 { return fill(3); }
    , "probe", 42);
}

test "a loop-local record can replace a nested field on one iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Token = struct { loc: struct { start: u32, end: u32 } };
        \\export fn start() u32 {
        \\    var n: u32 = 0;
        \\    var i: u32 = 0;
        \\    while (i < 4) : (i += 1) {
    ;
    const tail =
        \\{ .loc = .{ .start = i, .end = 1 } };
        \\        if (i == 2) tok.loc = .{ .start = tok.loc.start, .end = 39 };
        \\        n += tok.loc.end;
        \\    }
        \\    return n;
        \\}
    ;
    try tests.checkSource(&s, head ++ "var tok: Token = ." ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "var tok = Token" ++ tail, "start", 42);
}

test "a guarded break joins distinct active fields of a tagged union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = union(enum) { empty, value: u32 };
        \\fn get(key: u32) u32 {
        \\    const state = blk: {
        \\        const inner: State = .{ .value = 20 };
        \\        if (key == 0) break :blk inner;
        \\        const other: State = .empty;
        \\        break :blk other;
        \\    };
        \\    return if (state == .empty) 22 else state.value;
        \\}
        \\export fn start() u32 { return get(0) + get(1); }
    , "start", 42);
}

test "a union switch destination skips arms that leave the loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = union(enum) { empty, value: u32, other: u32 };
        \\var pushed: u32 = 0;
        \\fn push(n: u32) error{Full}!void { if (n > 90) return error.Full; pushed += n; }
        \\fn run(limit: u32) error{Full}!u32 {
        \\    var cur: State = .{ .value = 1 };
        \\    var total: u32 = 0;
        \\    var i: u32 = 0;
        \\    while (true) : (i += 1) {
        \\        const next: State = switch (i) {
        \\            0 => {
        \\                if (cur == .value) cur = .{ .other = 4 };
        \\                try push(i + 3);
        \\                continue;
        \\            },
        \\            1 => new: {
        \\                if (cur != .other) break :new .empty;
        \\                continue;
        \\            },
        \\            2 => {
        \\                if (limit == 2) return 100;
        \\                continue;
        \\            },
        \\            3, 4 => |tag| new: {
        \\                pushed += 1;
        \\                break :new .{ .value = tag + limit };
        \\            },
        \\            5 => switch (cur) {
        \\                .value => |v| if (v == 14) .{ .other = 20 } else .empty,
        \\                else => return 5,
        \\            },
        \\            6 => break,
        \\            else => .empty,
        \\        };
        \\        cur = next;
        \\        total += switch (cur) { .value => |v| v, .other => |v| v, .empty => 1000 };
        \\    }
        \\    return total;
        \\}
        \\export fn start() u32 {
        \\    if ((run(2) catch 0) != 100) return 1;
        \\    pushed = 0;
        \\    const n = run(10) catch return 2;
        \\    if (pushed != 5) return 3;
        \\    return if (n == 47) 42 else 4;
        \\}
    , "start", 42);
}

test "a conditional union prong continues past a nested capturing switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = union(enum) { empty, value: u32, other: u32 };
        \\export fn start() u32 {
        \\    var cur: State = .{ .value = 5 };
        \\    var total: u32 = 0;
        \\    var i: u32 = 0;
        \\    while (i < 5) : (i += 1) {
        \\        const next: State = switch (i) {
        \\            0, 1, 2 => if (i == 1)
        \\                continue
        \\            else switch (cur) {
        \\                .value => |v| .{ .other = v + 10 },
        \\                .other => |v| .{ .value = v + 7 },
        \\                else => .empty,
        \\            },
        \\            3 => .{ .other = 5 },
        \\            else => .empty,
        \\        };
        \\        cur = next;
        \\        total += switch (cur) { .value, .other => |v| v, .empty => 0 };
        \\    }
        \\    return total;
        \\}
    , "start", 42);
}

test "a skipped union prong runs loop defers before advancing" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = union(enum) { empty, value: u32 };
        \\export fn start() u32 {
        \\    var n: u32 = 0;
        \\    var total: u32 = 0;
        \\    var i: u32 = 0;
        \\    while (i < 5) : (i += 1) {
        \\        defer n += 1;
        \\        const next: State = switch (i) {
        \\            0, 1, 2 => if (i == 1) {
        \\                total += 1;
        \\                continue;
        \\            } else .{ .value = i + n + 10 },
        \\            3 => {
        \\                defer total += 5;
        \\                continue;
        \\            },
        \\            else => .empty,
        \\        };
        \\        switch (next) { .value => |v| total += v, .empty => total += 1 }
        \\    }
        \\    return total + n + 6;
        \\}
    , "start", 42);
}

test "a conditional union field pairs a stored union with a tag literal" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ctx = union(enum) { empty, err: u32, value: u32 };
        \\const Entry = struct { ctx: Ctx, scope: enum { braces, parens } };
        \\var items: [4]Entry = undefined;
        \\var len: usize = 0;
        \\fn push(e: *const Entry) void { items[len] = e.*; len += 1; }
        \\export fn start() u32 {
        \\    var cur: Entry = .{ .ctx = .{ .err = 42 }, .scope = .parens };
        \\    const p = &cur;
        \\    push(&.{ .ctx = if (p.ctx == .err) p.ctx else .empty, .scope = .braces });
        \\    p.ctx = .{ .value = 7 };
        \\    push(&.{ .ctx = if (p.ctx == .err) p.ctx else .empty, .scope = .braces });
        \\    if (items[1].ctx != .empty or items[0].scope != .braces) return 1;
        \\    return items[0].ctx.err;
        \\}
    , "start", 42);
}

test "a guarded tag literal replaces a union field through a returned element pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = struct { guard: u32 = 9, ctx: union(enum) { empty, value: u32 } };
        \\const Stack = struct {
        \\    items: []State,
        \\    n: u32 = 0,
        \\    fn peek(self: *Stack) *State { self.n += 1; return &self.items[self.n - 1]; }
        \\    fn pop(self: *Stack, ok: bool) void {
        \\        if (!ok) self.peek().ctx = .empty;
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var rows: [3]State = undefined;
        \\    for (&rows) |*r| r.* = .{ .ctx = .{ .value = 20 } };
        \\    var s: Stack = .{ .items = &rows };
        \\    s.pop(false);
        \\    s.pop(true);
        \\    s.peek().ctx = .{ .value = 21 };
        \\    if (rows[0].ctx != .empty or rows[1].ctx.value != 21 or rows[2].ctx.value != 20) return 1;
        \\    return s.n + 13 + rows[0].guard * 3;
        \\}
    , "start", 42);
}

test "a labeled switch arm reassigns a local union between two breaks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const State = union(enum) { empty, value: u32, other: u32 };
        \\fn get(key: u32) u32 {
        \\    const state: State = switch (key) {
        \\        0, 1 => blk: {
        \\            var inner: State = .{ .value = 20 };
        \\            if (key == 0) break :blk inner;
        \\            inner = .{ .other = 22 };
        \\            break :blk inner;
        \\        },
    ;
    const tail =
        \\    };
        \\    return switch (state) { .value, .other => |v| v, .empty => 90 };
        \\}
        \\export fn start() u32 { return get(0) + get(1); }
    ;
    try tests.checkSource(&s, head ++ "else => .empty," ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "else => .{ .value = 0 }," ++ tail, "start", 42);
}

test "loop replaces a union field through a pointer returned by a method" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Stack = struct {
        \\    guard: u64 = 99,
        \\    ctx: union(enum) { empty, value: u32 } = .empty,
        \\    fn peek(self: *Stack) *Stack { return self; }
        \\};
        \\export fn start() u32 {
        \\    var stack: Stack = .{};
        \\    var i: u32 = 0;
        \\    while (i < 4) : (i += 1) {
    ;
    const tail =
        \\        if (i == 2 and curr.ctx == .empty) curr.ctx = .{ .value = i + 40 };
        \\    }
        \\    if (stack.guard != 99) return 1;
        \\    return stack.ctx.value;
        \\}
    ;
    try tests.checkSource(&s, head ++ "const curr: *Stack = stack.peek();" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "const curr = stack.peek();" ++ tail, "start", 42);
}

test "loop stores a record through a reflected address or a switch capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Pair = struct { x: u8, y: u8 };
        \\const Row = struct { data: Pair, keep: u8 };
    ;
    const table = types ++
        \\const Table = struct { left: Row, right: Row };
        \\fn fill(t: *
    ;
    const body =
        \\Table, n: u8) void {
        \\    var i: u8 = 0;
        \\    while (i < n) : (i += 1) {
        \\        const p = &@field(t.*, "right");
        \\        p.data = .{ .x = i + 1, .y = i + 5 };
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var t = Table{
        \\        .left = .{ .data = .{ .x = 1, .y = 2 }, .keep = 9 },
        \\        .right = .{ .data = .{ .x = 4, .y = 6 }, .keep = 8 },
        \\    };
        \\    fill(&t, 3);
        \\    if (t.left.data.x != 1 or t.left.data.y != 2 or t.left.keep != 9) return 1;
        \\    if (t.right.keep != 8) return 2;
        \\    return t.right.data.x * 10 + t.right.data.y;
        \\}
    ;
    try tests.checkSource(&s, table ++ body, "start", 37);
    try testing.expectError(error.TypeMismatch, s.compile(table ++ "const " ++ body, "start"));
    try tests.checkSource(&s, types ++
        \\const Choice = union(enum) { a: Row, b: Row };
        \\export fn start() u8 {
        \\    var choice: Choice = .{ .b = .{ .data = .{ .x = 4, .y = 6 }, .keep = 8 } };
        \\    var i: u8 = 0;
        \\    while (i < 3) : (i += 1) {
        \\        switch (choice) {
        \\            .a => return 1,
        \\            .b => |*p| { p.data = .{ .x = i + 1, .y = i + 5 }; },
        \\        }
        \\    }
        \\    if (choice.b.keep != 8) return 2;
        \\    return choice.b.data.x * 10 + choice.b.data.y;
        \\}
    , "start", 37);
}

test "loop writes a reflected field through a nested borrow only on a match" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Pair = struct { a: u8, b: u8 };
        \\const State = struct { pair: Pair };
    ;
    const body =
        \\State, key: u8) void {
        \\    var i: u8 = 0;
        \\    while (i < 2) : (i += 1) {
        \\        inline for (@typeInfo(Pair).@"struct".field_names) |name| {
        \\            if (name[0] == key) @field(p.pair, name) = i + 6;
        \\        }
        \\    }
        \\}
        \\fn run(key: u8) u8 {
        \\    var state = State{ .pair = .{ .a = 3, .b = 5 } };
        \\    update(&state, key);
        \\    return state.pair.a * 10 + state.pair.b;
        \\}
        \\export fn probe() u8 {
        \\    if (run('x') != 35) return 0;
        \\    return run('b');
        \\}
    ;
    try tests.checkSource(&s, head ++ "fn update(p: *" ++ body, "probe", 37);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "fn update(p: *const " ++ body, "probe"));
}

test "assignment label forwards the destination to nested fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { a: u8, b: u8 };
        \\const State = struct { pair: Pair, tag: u8 };
        \\export fn probe() u8 {
        \\    var state = State{ .pair = .{ .a = 3, .b = 5 }, .tag = 8 };
        \\    state = out: { break :out .{ .pair = .{ .a = 7, .b = 2 }, .tag = 4 }; };
        \\    return state.pair.a * 10 + state.pair.b + state.tag;
        \\}
    , "probe", 76);
}

test "a switch arm initializes a fresh const record on each iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8, inner: struct { v: u8 } };
        \\fn run(count: u8) u8 {
        \\    var i: u8 = 0;
        \\    var sum: u8 = 0;
        \\    while (i < count) : (i += 1) {
        \\        switch (i) {
        \\            100 => return 0,
        \\            else => {
        \\                const r: R = .{ .n = i, .inner = .{ .v = 13 } };
        \\                sum += r.n + r.inner.v;
        \\            },
        \\        }
        \\    }
        \\    return sum;
        \\}
        \\export fn probe() u8 { return run(3); }
    , "probe", 42);
}

test "loop analysis distinguishes fresh mutable records from replacements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\export fn probe() u8 {
        \\    var sum: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < 3) : (i += 1) {
        \\        var r: R = .{ .n = 13 };
        \\        r.n += i;
        \\        sum += r.n;
        \\    }
        \\    return sum;
        \\}
    , "probe", 42);
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\export fn probe() u8 {
        \\    var r = R{ .n = 0 };
        \\    while (r.n == 0) { r = .{ .n = 42 }; }
        \\    return r.n;
        \\}
    , "probe", 42);
}

test "a captured fallback call may return or terminate beside a live loop arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\var trace: u32 = 0;
        \\fn mark(n: u32) void { trace = trace * 10 + n; }
        \\fn run(items: []const u8) void {
        \\    defer mark(9);
        \\    for (items) |n| switch (n) {
        \\        0 => {},
        \\        1 => mark(6),
        \\        else => |v| handle(v),
        \\    };
        \\    mark(7);
        \\}
        \\export fn start() u32 { run(&.{0,1,
    ;
    const stop = "}); return trace; } fn handle(_: u8) noreturn { unreachable; }";
    try tests.checkSource(&s, source ++ "0" ++ stop, "start", 679);
    try tests.checkSource(&s, source ++ "2" ++ stop, "start", error.ReachedUnreachable);
    try tests.checkSource(&s, source ++ "2}); return trace; } fn handle(n: u8) void { mark(n); }", "start", 6279);
}

test "known switch return leaves an infinite loop without taking a step" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(n: u8) u8 {
        \\    while (true) {
        \\        switch (n) { 1 => return 3, 2 => break, else => continue }
        \\    }
        \\    return 7;
        \\}
        \\export fn start() u8 { return (comptime pick(1)) * 10 + pick(2); }
    , "start", 37);
}

test "a switch in an infinite loop carries a labeled break past the loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn pick(input: u8) u8 {
        \\    var n = input;
        \\    const x: u8 = out: {
        \\        while (true) {
        \\            switch (n) {
        \\                1 => { n += 2; break :out n; },
        \\                2 => { n -= 1; continue; },
        \\                else => return 7,
        \\            }
        \\        }
        \\    };
        \\    return x + input;
        \\}
        \\export fn start() u8 { return pick(1); }
    , "start");
    var frames: [2]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:pick", &mem);
    for ([_]u64{ 4, 5, 7 }, 1..) |expected, input| {
        try testing.expectEqual(expected, try graph.execute(&.{input}, &frames, &scratch, .{ .blocks = 32 }, &mem));
    }
}

test "nested switch returns unwind once instead of stepping the retry loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\var events: u32 = 0;
        \\fn mark(id: u32) void { events = events * 10 + id; }
        \\fn finish(n: u8) error{Bad}!u8 {
        \\    mark(6);
        \\    if (n == 2) return error.Bad;
        \\    return 9;
        \\}
        \\fn work(path: u8) error{Bad}!u8 {
        \\    defer mark(5);
        \\    errdefer mark(4);
        \\    var n = path;
        \\    while (true) {
        \\        switch (n) {
        \\            0 => { mark(2); break; },
        \\            1 => { mark(1); n -= 1; continue; },
        \\            else => {
        \\                switch (n) {
        \\                    2 => { mark(7); return finish(n); },
        \\                    4 => return error.Bad,
        \\                    else => return finish(n),
        \\                }
        \\            },
        \\        }
        \\    }
        \\    mark(3);
        \\    return 7;
        \\}
        \\export fn start() u8 { const n = work(
    ;
    inline for (.{ "0", "1", "2", "3", "4" }, .{ "235", "1235", "7645", "65", "45" }, .{ 7, 7, 8, 9, 8 }) |path, trace, expected| {
        try tests.checkSource(&s, source ++ path ++ ") catch 8; if (events != " ++ trace ++ ") return 0; return n; }", "start", expected);
    }
}

test "a final loop can leave a void label from a switch arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn finish(count: *u8) void { count.* += 5; }
        \\fn poll(enabled: bool, input: u8) u8 {
        \\    var count: u8 = 1;
        \\    if (enabled) attempt: {
        \\        var n = input;
        \\        while (true) {
        \\            switch (n) {
        \\                0 => { finish(&count); break :attempt; },
        \\                1 => { count += 2; n -= 1; continue; },
        \\                else => return 17,
        \\            }
        \\        }
        \\    }
        \\    return count + 10;
        \\}
        \\export fn start() u8 {
        \\    if (poll(false, 0) != 11) return 1;
        \\    if (poll(true, 0) != 16) return 2;
        \\    if (poll(true, 1) != 18) return 3;
        \\    return poll(true, 2);
        \\}
    , "start", 17);
}

test "a switch arm runs its effects before breaking with a loop value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn finish(count: *u32) void { count.* += 5; }
        \\fn poll(input: u32) u32 {
        \\    var count: u32 = 0;
        \\    var n = input;
        \\    const value = while (true) {
        \\        const rc = n + 7;
        \\        switch (n) {
        \\            0 => { finish(&count); break rc; },
        \\            1 => { count += 2; n -= 1; continue; },
        \\            else => { finish(&count); return count; },
        \\        }
        \\    };
        \\    return count * 100 + value;
        \\}
        \\export fn start() u32 { return poll(0); }
    , "start");
    var frames: [4]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:poll", &mem);
    for ([_]u64{ 507, 707, 5 }, 0..) |expected, input| {
        try testing.expectEqual(expected, try graph.execute(&.{input}, &frames, &scratch, .{ .blocks = 32 }, &mem));
    }
}

test "a terminal switch joins labeled breaks after cleanup and returns on the other edges" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\var events: u32 = 0;
        \\fn mark(id: u32) void { events = events * 10 + id; }
        \\fn read(n: u8) u16 { mark(1); return n + 11; }
        \\fn work(path: u8) error{Bad}!u8 {
        \\    defer mark(6);
        \\    errdefer mark(5);
        \\    const x: u8 = out: {
        \\        defer mark(3);
        \\        const n = read(path);
        \\        switch (path) {
        \\            0 => break :out @intCast(n),
        \\            1 => { mark(2); break :out @intCast(n + 5); },
        \\            2 => return error.Bad,
        \\            else => |v| return v + 20,
        \\        }
        \\    };
        \\    mark(4);
        \\    return x;
        \\}
        \\export fn start() u8 { const n = work(
    ;
    inline for (.{ "0", "1", "2", "3" }, .{ "1346", "12346", "1356", "136" }, .{ 11, 17, 8, 23 }) |path, trace, expected| {
        try tests.checkSource(&s, source ++ path ++ ") catch 8; if (events != " ++ trace ++ ") return 0; return n; }", "start", expected);
    }
}

test "a switch supplying a labeled break can also break directly to that label" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(n: u8) u8 {
        \\    const x: u8 = if (n == 0) 5 else out: {
        \\        break :out switch (n) { 1 => 3, else => break :out 7 };
        \\    };
        \\    return x;
        \\}
        \\export fn start() u8 { return pick(1) * 10 + pick(2); }
    , "start", 37);
}

test "tagged switch peers omit a loop break and a function return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "end, bad", "bad, end" }) |tags| {
        try tests.checkSource(&s, "const Item = union(enum) { text: []const u8, " ++ tags ++ " };\n" ++
            \\fn get(n: u8) Item {
            \\    if (n == 1) return .end;
            \\    if (n == 2) return .bad;
            \\    return .{ .text = "\x0a" };
            \\}
            \\fn score(n: u8) u8 {
            \\    var i: u8 = 0;
            \\    var sum: u8 = 0;
            \\    while (i < 2) : (i += 1) {
            \\        sum += 1;
            \\        const item = get(n);
            \\        const bytes = switch (item) {
            \\            .text => |s| s,
            \\            .end => { break; },
            \\            .bad => return 99,
            \\        };
            \\        sum += bytes[0];
            \\    }
            \\    return i * 10 + sum;
            \\}
            \\export fn start() u8 {
            \\    if (score(1) != 1) return 1;
            \\    if (score(2) != 99) return 2;
            \\    return score(0);
            \\}
        , "start", 42);
    }
}

test "a value switch breaks the loop with current state and skips the suffix and step" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(d: u8) u8 {
        \\    var n: u8 = 0;
        \\    var effects: u8 = 3;
        \\    while (n < 2) : (n += 1) {
        \\        n += 1;
        \\        const x = blk: {
        \\            break :blk switch (d) {
        \\                5...9 => break,
        \\                0, 1 => @as(u8, 2),
        \\                else => 1,
        \\            };
        \\        };
        \\        effects += x;
        \\    }
        \\    return n * 10 + effects;
        \\}
        \\export fn start() u8 {
        \\    if (run(5) != 13 or run(9) != 13) return 1;
        \\    if (run(4) != 24 or run(10) != 24) return 2;
        \\    return run(1);
        \\}
    , "start", 25);
}

test "conditional break operands distinguish the label from the enclosing loop on either edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(left: bool, d: u8) u8 {
        \\    var n: u8 = 0;
        \\    while (n < 2) : (n += 1) {
        \\        n += 1;
        \\        const x = out: {
        \\            if (left) {
        \\                break :out switch (d) { 5...9 => break, else => @as(u8, 2) };
        \\            } else {
        \\                break :out switch (d) { 5 => @as(u8, 4), else => break :out 7 };
        \\            }
        \\        };
        \\        n += x;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    if (run(true, 5) != 1 or run(true, 4) != 4) return 0;
        \\    return run(false, 5) * 10 + run(false, 9);
        \\}
    , "start", 69);
}

test "discarded redispatch breaks to the while value and skips its suffix" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var seen: u8 = 0;
        \\    const x = while (true) {
        \\        _ = again: switch (@as(u8, 1)) {
        \\            1 => { seen += 2; continue :again 23; },
        \\            else => |n| { seen *= 3; break n; },
        \\        };
        \\        comptime unreachable;
        \\    };
        \\    return x + seen;
        \\}
    , "start", 29);
}

test "discarding a union field switch keeps the fallback's early return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Data = struct { n: u8 };
        \\const R = struct { value: union(enum) { a: Data, b: void } };
        \\fn read(r: R) error{Bad}!u8 {
        \\    _ = switch (r.value) { .a => |n| n, else => return error.Bad };
        \\    return 40;
        \\}
        \\export fn start() u8 {
        \\    return (read(.{ .value = .{ .a = .{ .n = 13 } } }) catch 1) + (read(.{ .value = .b }) catch 2);
        \\}
    , "start", 42);
}

test "discarded switch executes the selected arm on every iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var n: u8 = 1;
        \\    for (0..3) |_| _ = switch (n) {
        \\        1 => { n += 2; },
        \\        else => { n *= 2; },
        \\    };
        \\    return n;
        \\}
    , "start", 12);
}

test "scalar redispatch distinguishes return from break" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(x: u8) u8 {
        \\    var n: u8 = 3;
        \\    again: switch (x) {
        \\        0 => { n += 4; continue :again 1; },
        \\        1 => return n * 5,
        \\        else => { n += 2; },
        \\    }
        \\    return n + 2;
        \\}
        \\export fn start() u8 { return run(0) + run(9); }
    , "start", 42);
}

test "redispatch carries a borrowed optional slice in its cursor" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(text: []const u8, state: u8) usize {
        \\    var tail: ?[]const u8 = null;
        \\    again: switch (state) {
        \\        0 => { tail = text[1..]; continue :again 1; },
        \\        1 => { if (tail) |t| tail = t[1..]; },
        \\        else => {},
        \\    }
        \\    const t = tail orelse return 7;
        \\    return t.len + t[0];
        \\}
        \\export fn start() usize { return pick("ab!z", 0) + pick("abc", 1); }
    , "start", 42);
    try tests.checkSource(&s,
        \\fn leak(text: []const u8, state: u8) []const u8 {
        \\    var a = [_]u8{1};
        \\    var tail = text;
        \\    again: switch (state) {
        \\        0 => { tail = &a; continue :again 1; },
        \\        else => {},
        \\    }
        \\    return tail;
        \\}
        \\export fn start() usize { return leak("a", 0).len; }
    , "start", 1);
}

test "discarded redispatch executes its final block before resuming the loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var n: u8 = 1;
        \\    for (0..2) |_| _ = again: switch (@as(u8, 0)) {
        \\        0 => { n += 1; continue :again 1; },
        \\        else => { n *= 3; },
        \\    };
        \\    return n;
        \\}
    , "start", 21);
}

test "comptime loops repeat discarded union, enum and error switches" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    comptime {
        \\        const u: union(enum) { a, b } = .b;
        \\        for (0..2) |_| _ = switch (u) { .b => |_, tag| tag, else => unreachable };
        \\        const e: enum { a, b } = .a;
        \\        for (0..2) |_| _ = next: switch (e) { .a => continue :next .b, else => 33 };
        \\        const x: anyerror!void = error.Bad;
        \\        for (0..2) |_| _ = x catch |err| switch (err) {
        \\            error.Other => unreachable,
        \\            error.Bad => {},
        \\            else => unreachable,
        \\        };
        \\    }
        \\    return 5;
        \\}
    , "start", 5);
}

test "wide packed switch labels distinguish high bits and compare equivalent union views" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const P = packed struct {
        \\    low: u60,
        \\    part: packed union { raw: u8, signed: i8 },
        \\    hi: u4,
        \\};
        \\fn pick(p: P) u32 {
        \\    return switch (p) {
        \\        .{ .low = 3, .part = .{ .signed = -1 }, .hi = 1 } => |x| x.hi,
        \\        P{ .low = 3, .part = .{ .raw = 255 }, .hi =
    ;
    const tail =
        \\        } => |x| x.hi,
        \\        else => 4,
        \\    };
        \\}
        \\export fn answer() u32 {
        \\    const a = pick(.{ .low = 3, .part = .{ .raw = 255 }, .hi = 1 });
        \\    const b = pick(.{ .low = 3, .part = .{ .signed = -1 }, .hi = 9 });
        \\    const c = pick(.{ .low = 3, .part = .{ .raw = 15 }, .hi = 9 });
        \\    const d = pick(.{ .low = 4, .part = .{ .raw = 255 }, .hi = 9 });
        \\    return 1000 * a + 100 * b + 10 * c + d;
        \\}
    ;
    try tests.checkSource(&s, head ++ "9" ++ tail, "answer", 1944);
    try testing.expectError(error.DuplicateSwitchValue, s.begin(head ++ "1" ++ tail, "answer"));
    try testing.expectError(error.OutOfRange, s.begin(head ++ "16" ++ tail, "answer"));
}

test "packed switch labels compare all bits across signed union views" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed union { raw: u2, signed: i2 };
        \\fn pick(p: P) u8 {
        \\    return switch (p) {
        \\        .{ .signed = -2 } => |x| x.raw,
        \\        .{ .raw = 1 }, .{ .signed = -1 } => 7,
        \\        .{ .raw = 0 } => 9,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    return pick(.{ .raw = 2 }) * 10 + pick(.{ .raw = 3 });
        \\}
    , "start", 27);
}

test "packed switch checks duplicate patterns and nominal types before dispatch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const P = packed union { a: u2, b: i2 };
        \\const Q = packed union { a: u2, b: i2 };
        \\export fn start() u8 {
        \\    const p = P{ .a = 2 };
        \\    return switch (p) { .{ .a = 2 } => 1,
    ;
    const suffix = " => 2, else => 3 }; }";
    try testing.expectError(error.DuplicateSwitchValue, s.begin(prefix ++ ".{ .b = -2 }" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "Q{ .a = 1 }" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const P = packed struct { a: u8 };
        \\const Q = packed struct { a: u8 };
        \\export fn start() u8 {
        \\    again: switch (P{ .a = 1 }) {
        \\        .{ .a = 1 } => continue :again Q{ .a = 2 },
        \\        else => {},
        \\    }
        \\    return 0;
        \\}
    , "start"));
}

test "switch runs only the selected method before joining packed break values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Status = packed struct(u8) { low: u4, high: u4 };
        \\const State = struct {
        \\    n: u8,
        \\    fn bump(s: *State, by: u8) void { s.n += by; }
        \\    fn load(s: *State) Status { return @bitCast(s.n); }
        \\};
        \\fn probe(key: u8) u8 {
        \\    var s = State{ .n = 17 };
        \\    const prior = s.load();
        \\    const value = switch (key) {
        \\        0 => unreachable,
        \\        1 => a: {
        \\            const delta = prior.high;
        \\            s.bump(delta);
        \\            break :a s.load();
        \\        },
        \\        2 => b: {
        \\            s.bump(5);
        \\            break :b prior;
        \\        },
        \\        else => unreachable,
        \\    };
        \\    return s.n + value.low;
        \\}
        \\export fn start() u8 {
        \\    if (probe(1) != 20 or probe(2) != 23) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "switch peers require the same packed declaration even with identical carriers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const P = packed struct { a: u8 };
        \\const Q = packed struct { a: u8 };
        \\fn run(key: u8) u8 {
        \\    const p = P{ .a = 2 };
        \\    const q = Q{ .a = 3 };
        \\    const v = switch (key) { 1 => p, else => q };
        \\    return v.a;
        \\}
        \\export fn start() u8 { return run(1); }
    , "start"));
}

test "packed switch checks the signed field cast only on redispatch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\const P = packed union { raw: u3, signed: i3 };
        \\export fn run(n: u8) u8 {
        \\    const p = P{ .raw = @truncate(n) };
        \\    const result = again: switch (p) {
        \\        .{ .raw = 2 }, .{ .raw = 3 } => |x| continue :again .{ .signed = @intCast(x.raw + 1) },
        \\        else => |x| x.raw,
        \\    };
        \\    return result;
        \\}
        \\export fn start() u8 { return run(7); }
    , "start");
    var cells: [4]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "run", &mem);
    var frames: [1]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    for (0..8) |n| {
        const value = graph.execute(&.{n}, &frames, &scratch, .{ .blocks = 24 }, &mem);
        if (n == 2 or n == 3) try testing.expectError(error.OutOfRange, value) else try testing.expectEqual(n, try value);
    }
}

test "wide redispatch carries across limbs and captures the current key" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var x: @Int(.unsigned, @bitSizeOf(usize) + 1) = 0xffffffffffffffff;
        \\    var n: u8 = 0;
        \\    again: switch (x) {
        \\        0xffffffffffffffff...0x10000000000000001 => |v| {
        \\            x = 0;
        \\            n += 1;
        \\            continue :again v + 1;
        \\        },
        \\        0x10000000000000002 => n += 10,
        \\        2 => n += 20,
        \\        else => unreachable,
        \\    }
        \\    return n;
        \\}
    , "start", 13);
}

test "signed multiword redispatch orders negative spills and ranges across zero" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn visits(x: i193) u8 {
        \\    var n: u8 = 0;
        \\    again: switch (x) {
        \\        -0x10000000000000000000000000000000000000001...-0xffffffffffffffffffffffffffffffffffffffff,
        \\        -1...0 => |v| { n += 1; continue :again v + 1; },
        \\        else => {},
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    return visits(-0x10000000000000000000000000000000000000001) * 10 + visits(-1);
        \\}
    , "start", 32);
}

test "packed switch loop keeps the result and redispatch key distinct" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct { lo: u3, hi: u5 };
        \\fn run(p: P) u8 {
        \\    const result = again: switch (p) {
        \\        .{ .hi = 6, .lo = 3 } => |x| x,
        \\        else => |x| continue :again .{ .lo = x.lo, .hi = x.hi + 1 },
        \\    };
        \\    return @bitCast(result);
        \\}
        \\export fn start() u8 { return run(.{ .lo = 3, .hi = 4 }); }
    , "start", 51);
}

test "packed switch loop redispatches even when the key has zero bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed union { a: u0, b: void };
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\fn count(p: P) u8 {
        \\    var n: u8 = 0;
        \\    again: switch (p) {
        \\        .{ .b = {} } => |x| {
        \\            comptime check(x.a == 0);
        \\            if (n == 2) break :again;
        \\            n += 1;
        \\            continue :again .{ .a = x.a };
        \\        },
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return count(.{ .a = 0 }); }
    , "start", 2);
}

test "packed switch inline else excludes explicit labels" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = packed struct { a: u1, b: u1 };
        \\fn check(p: P) !void {
        \\    switch (p) {
        \\        .{ .a = 1, .b = 1 } => return error.Bad,
        \\        inline else => |x| {
        \\            if (x != P{ .a = 0, .b = 1 }) return error.Bad;
        \\        },
        \\    }
        \\}
        \\export fn start() u8 {
        \\    check(.{ .a = 0, .b = 1 }) catch return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a file type switch follows edits to the selector and ignores unselected errors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const result = switch (T) {
        \\    f32 => 32,
        \\    u32 => 17,
        \\    else => @compileError("unexpected type"),
        \\};
        \\export fn start() u8 { return result; }
    ;
    try tests.checkSource(&s, "const T = f32;\n" ++ source, "start", 32);
    try tests.checkSource(&s, "const T = u32;\n" ++ source, "start", 17);
}

test "initializer switches compare named type aliases by declaration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const A = struct {};
        \\const B = struct {};
        \\const Alias = B;
        \\const Impl =
    ;
    const tail =
        \\;
        \\export fn start() u8 {
        \\    const n = switch (Impl) { A => 11, Alias => 42, else => unreachable };
        \\    return n;
        \\}
    ;
    try tests.checkSource(&s, head ++ "B" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "A" ++ tail, "start", 11);
}

test "type switch labels distinguish signedness and preserve wide integer identity" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(comptime T: type) u8 {
        \\    return switch (T) {
        \\        u1, u29 => 1,
        \\        i128 => 2,
        \\        u80, u128 => 3,
        \\        else => 4,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (pick(i1) != 4 or pick(i29) != 4) return 1;
        \\    if (pick(u1) != 1 or pick(u29) != 1) return 2;
        \\    if (pick(i128) != 2 or pick(u128) != 3 or pick(u80) != 3) return 3;
        \\    return switch (i29) {
        \\        u29 => @compileError("unsigned"),
        \\        else => switch (void) { void => 42, else => @compileError("not void") },
        \\    };
        \\}
    , "start", 42);
}

test "a folded type switch evaluates only the selected return value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const small = 0.002;
        \\const other = 0.000001;
        \\inline fn eps(comptime T: type) T {
        \\    return switch (T) {
        \\        f16 => @as(f16, small),
        \\        f80, f128 => @as(T, other),
        \\        else => @compileError("unsupported type"),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (eps(f80) != @as(f80, other)) return 1;
        \\    if (eps(f128) != @as(f128, other)) return 2;
        \\    if (eps(f16) != @as(f16, small)) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "tagged switch replaces the payload on same-tag edges and changes type on exit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\const U = union(enum) { done: u32, step: u8 };
        \\export fn run(n: u8) u32 {
        \\    const initial = U{ .step = n };
        \\    var rounds: u32 = 0;
        \\    const result = again: switch (initial) {
        \\        .step => |x| {
        \\            if (x < 3) continue :again .{ .done = @as(u32, x) + 256 };
        \\            rounds += 1;
        \\            continue :again .{ .step = x - 3 };
        \\        },
        \\        .done => |x| x,
        \\    };
        \\    return result + rounds * 10;
        \\}
        \\export fn start() u32 { return run(17); }
    , "start");
    var frames: [2]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var constants = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "run", &constants);
    for (0..256) |input| {
        var mem = constants;
        var budget: Branches = .init(@intCast(input / 3 + 1));
        const actual = try graph.execute(&.{input}, &frames, &scratch, .{ .blocks = 1024, .branches = &budget }, &mem);
        try testing.expectEqual(256 + input % 3 + 10 * (input / 3), actual);
        try testing.expectEqual(0, budget.left);
    }
    var mem = constants;
    var budget: Branches = .init(5);
    try testing.expectError(error.BranchQuotaExceeded, graph.execute(&.{17}, &frames, &scratch, .{ .blocks = 1024, .branches = &budget }, &mem));
}

test "tagged switch pointer captures follow the replacement allocation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { left: u8, right: u8 };
        \\export fn start() u8 {
        \\    var first: U = .{ .left = 3 };
        \\    var second: U = .{ .right = 7 };
        \\    again: switch (first) {
        \\        .left => |*x| { x.* += 2; continue :again second; },
        \\        .right => |*x| { x.* += 1; },
        \\    }
        \\    return first.left * 10 + second.right;
        \\}
    , "start", 58);
}

test "a labeled switch reloads a record field and lends the replacement payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Count = struct { n: usize, extra: usize };
        \\const State = union(enum) { start, counting: Count, skipping: usize };
        \\const Decoder = struct { prefix: usize, state: State };
        \\fn step(d: *Decoder) void {
        \\    again: switch (d.state) {
        \\        .start => {
        \\            d.state = .{ .counting = .{ .n = 7, .extra = 3 } };
        \\            continue :again d.state;
        \\        },
        \\        .counting => |*count| { count.n += count.extra; },
        \\        .skipping => |*remaining| { remaining.* -= 2; },
        \\    }
        \\}
        \\export fn start() usize {
        \\    var d: Decoder = .{ .prefix = 40, .state = .start };
        \\    step(&d);
        \\    return d.prefix + d.state.counting.n;
        \\}
    , "start", 50);
}

test "a labeled switch passes the replacement record address to a mutating call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const State = union(enum) {
        \\    first: Count, next: Count,
        \\    const Extra = struct { delta: u32 };
        \\    const Count = struct { n: u32, extra: Extra };
        \\};
        \\const Box = struct { state: State };
    ;
    const mutation =
        \\fn bump(c: *State.Count) void { c.n += 2; }
        \\fn step(a: *Box, b: *Box) void {
        \\    again: switch (a.state) {
        \\        .first => |*c| { bump(c); continue :again b.state; },
        \\        .next => |*c| bump(c),
        \\    }
        \\}
        \\export fn start() u32 {
        \\    var a: Box = .{ .state = .{ .first = .{ .n = 1, .extra = .{ .delta = 4 } } } };
        \\    var b: Box = .{ .state = .{ .next = .{ .n = 6, .extra = .{ .delta = 5 } } } };
        \\    step(&a, &b);
        \\    return a.state.first.n * 10 + b.state.next.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ mutation, "start", 38);
    const incoming =
        \\fn bump(a: *Box, c: *State.Count) error{Bad}!u32 {
        \\    c.n += 2;
        \\    return a.state.next.n;
        \\}
        \\fn step(a: *Box) error{Bad}!u32 {
        \\    again: switch (a.state) {
        \\        .first => { a.state = .{ .next = .{ .n = 6, .extra = .{ .delta = 5 } } }; continue :again a.state; },
        \\        .next => |*c| return bump(a, c),
        \\    }
        \\}
        \\export fn start() u32 {
        \\    var a: Box = .{ .state = .{ .first = .{ .n = 1, .extra = .{ .delta = 4 } } } };
        \\    return step(&a) catch 0;
        \\}
    ;
    try tests.checkSource(&s, head ++ incoming, "start", 8);
    const escape =
        \\fn pass(c: *State.Count) *State.Count { return c; }
        \\fn leak(a: *Box) *State.Count {
        \\    var b: Box = .{ .state = .{ .next = .{ .n = 6, .extra = .{ .delta = 5 } } } };
        \\    again: switch (a.state) {
        \\        .first => continue :again b.state,
        \\        .next => |*c| return pass(c),
        \\    }
        \\}
        \\export fn start() u32 {
        \\    var a: Box = .{ .state = .{ .first = .{ .n = 1, .extra = .{ .delta = 4 } } } };
        \\    return leak(&a).n;
        \\}
    ;
    try tests.checkCompileOnly(&s, head ++ escape, "start");
}

test "a single constant break leaves every switch loop write live" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const E = enum { a, b };
        \\const U = union(E) { a: u8, b: u16 };
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\export fn start() u32 {
        \\    var visits: u32 = 0;
        \\    var sum: u32 = 0;
        \\    const ok = again: switch (U{ .a = 3 }) {
        \\        else => |u| {
        \\            const n: u32 = switch (u) { inline else => |x| x };
        \\            visits += 1;
        \\            if (false) continue :again true;
        \\            sum += n;
        \\            if (n == 400) break :again true;
    ;
    const suffix =
        \\            continue :again .{ .b = 400 };
        \\        },
        \\    };
        \\    comptime check(ok);
        \\    return visits * 1000 + sum;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ suffix, "start", 2403);
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "if (n == 7) break :again true;" ++ suffix, "start"));
}

test "a zero-bit union redispatch carries writes on both continue edges" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum { only };
        \\const U = union(E) { only: u0 };
        \\export fn start() u32 {
        \\    var n: u32 = 0;
        \\    var sum: u32 = 0;
        \\    skip: switch (E.only) { .only => if (false) continue :skip true }
        \\    again: switch (U{ .only = 0 }) {
        \\        .only => |v| {
        \\            n += 1;
        \\            sum += n;
        \\            if (n == 5) break :again;
        \\            if (n >= 3) continue :again .{ .only = v };
        \\            sum += 10;
        \\            continue :again .{ .only = 0 };
        \\        },
        \\    }
        \\    return n * 100 + sum;
        \\}
    , "start", 535);
}

test "a labeled switch at the end of a while body redispatches without repeating the loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum { a, b, c };
        \\fn run(t: Tag) u32 {
        \\    var count: u32 = 0;
        \\    while (count < 1) {
        \\        count += 1;
        \\        sw: switch (t) {
        \\            .a => continue :sw .b,
        \\            .b => { count += 3; },
        \\            .c => {},
        \\        }
        \\    }
        \\    return count;
        \\}
        \\export fn start() u32 { return run(.a) * 10 + run(.c); }
    , "start", 41);
}

test "a labeled switch in a loop's else arm rejoins the loop body after redispatch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Tag = enum { a, b, c };
        \\fn run(t: Tag) u32 {
        \\    var i: u32 = 0;
        \\    var score: u32 = 0;
        \\    while (i < 3) : (i += 1) {
        \\        if (i == 1) {
        \\            score += 10;
        \\        } else sw: switch (t) {
        \\            .a => continue :sw
    ;
    const tail =
        \\,
        \\            .b => { score += 2; },
        \\            .c => { score += 5; },
        \\        }
        \\        score += 1;
        \\    }
        \\    return score;
        \\}
        \\export fn start() u32 { return run(.a); }
    ;
    try tests.checkSource(&s, head ++ " .b" ++ tail, "start", 17);
    try tests.checkSource(&s, head ++ " .c" ++ tail, "start", 23);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ " true" ++ tail, "start"));
}

test "switch loop evaluates only taken operands and charges only redispatches" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn note(calls: *u32, n: u32) u32 { calls.* += 1; return n; }
        \\export fn run(n: u32) u32 {
        \\    var calls: u32 = 0;
        \\    var steps: u32 = 0;
        \\    dispatch: switch (note(&calls, n)) {
        \\        0 => {},
        \\        1...100 => |x| {
        \\            steps += 1;
        \\            if (x == 3) break :dispatch;
        \\            if (x > 9) continue :dispatch note(&calls, x / 2);
        \\            steps += 10;
        \\            continue :dispatch note(&calls, x - 1);
        \\        },
        \\        else => unreachable,
        \\    }
        \\    return steps * 100 + calls;
        \\}
        \\export fn start() u32 { return run(32); }
    , "start");
    var frames: [3]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var constants = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "run", &constants);
    for (0..101) |input| {
        var n = input;
        var halves: u32 = 0;
        while (n >= 10) : (n /= 2) halves += 1;
        const decrements: u32 = @intCast(if (n < 3) n else n - 3);
        const repeats = halves + decrements;
        const steps = halves + 11 * decrements + @as(u32, @intFromBool(n >= 3));
        var mem = constants;
        var budget: Branches = .init(1 + repeats * 2); // One call per operand, one back edge per continue.
        const actual = try graph.execute(&.{input}, &frames, &scratch, .{ .blocks = 128, .branches = &budget }, &mem);
        try testing.expectEqual(steps * 100 + 1 + repeats, actual);
        try testing.expectEqual(0, budget.left);
    }
    var mem = constants;
    var budget: Branches = .init(2);
    try testing.expectError(error.BranchQuotaExceeded, graph.execute(&.{10}, &frames, &scratch, .{ .blocks = 128, .branches = &budget }, &mem));
}

test "switch loop redispatches the new operand and carries only taken writes across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn run(start: u32) u32 {
        \\    var visits: u32 = 0;
        \\    const answer = dispatch: switch (start) {
        \\        0...3 => |x| x,
        \\        4, 5 => { visits += 10; break :dispatch @as(u32, 7); },
        \\        else => |x| { visits += 1; continue :dispatch x /
    ;
    const suffix =
        \\; },
        \\    };
        \\    return visits * 100 + answer;
        \\}
        \\export fn startHere() u32 { return run(32); }
    ;
    inline for (.{ 2, 3, 2 }) |divisor| {
        var n: u32 = 32;
        var visits: u32 = 0;
        while (n >= 6) : (n /= divisor) visits += 1;
        const expected = visits * 100 + if (n >= 4) @as(u32, 1007) else n;
        try tests.checkSource(&s, prefix ++ std.fmt.comptimePrint(" {d}", .{divisor}) ++ suffix, "startHere", expected);
    }
}

test "a typed error literal keeps its switch domain on continue" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn start() u32 {
        \\    const e: error{Z, A} = error.Z;
        \\    const result: u32 = again: switch (e) {
        \\        error.Z => continue :again error.
    ;
    const suffix = ", error.A => 513 }; return result; }";
    try tests.checkSource(&s, prefix ++ "A" ++ suffix, "start", 513);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "B" ++ suffix, "start"));
}

test "error redispatch maps the whole replacement domain by name" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn run(e: error{ Z, A, B }, next: Next) u32 {
        \\    const result: u32 = again: switch (e) {
        \\        error.Z => continue :again next,
        \\        error.A => 301,
        \\        error.B => 702,
        \\    };
        \\    return result;
        \\}
        \\export fn start() u32 { return run(error.Z, error.B) * 10 + run(error.Z, error.A); }
    ;
    try tests.checkSource(&s, "const Next = error{B,A};" ++ body, "start", 7321);
    try tests.checkSource(&s, "const Next = error{A,B};" ++ body, "start", 7321);
    try testing.expectError(error.TypeMismatch, s.begin("const Next = error{A,B,C};" ++ body, "start"));
    try tests.checkSource(&s, "const Next = error{B,A};" ++ body, "start", 7321);
}

test "labeled error handlers join only success and break across captured set edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn start() u32 { const E = error{";
    const body =
        \\};
        \\    const S = struct {
        \\        fn run(eu: E!u32) u32 {
        \\            const x = eu catch |err| a: switch (err) {
        \\                error.Z => continue :a error.B,
        \\                error.B => break :a 11,
        \\                error.A => break :a 22,
        \\            };
        \\            const y = if (eu) |v| v * 2 else |err| b: switch (err) {
        \\                error.Z => continue :b error.A,
        \\                error.B => break :b 3,
        \\                error.A => break :b 4,
        \\            };
        \\            return x + y;
        \\        }
        \\    };
        \\    return S.run(300) + S.run(error.Z) * 100 + S.run(error.A) * 10 + S.run(error.B);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "Z,B,A" ++ body, "start", 2674);
    try tests.checkSource(&s, prefix ++ "A,Z,B" ++ body, "start", 2674);
    try testing.expectError(error.MissingSwitchCase, s.begin(prefix ++ "A,Z,B,C" ++ body, "start"));
    try tests.checkSource(&s, prefix ++ "Z,B,A" ++ body, "start", 2674);
}

test "switch loop uses the enum tag for continue and the result type for break" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u8) { a = 8, b = 3, c = 55 };
        \\fn run(e: E) u32 {
        \\    const result: u32 = s: switch (e) {
        \\        .a => continue :s .b,
        \\        .b => continue :s .c,
        \\        .c => 321,
        \\    };
        \\    return result;
        \\}
        \\export fn start() u32 { return run(.a); }
    , "start", 321);
}

test "switch loop keeps unnamed tags with the grouped underscore across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn dispatch(e: E) u32 {
        \\    const n: u32 = loop: switch (e) {
        \\        .begin => continue :loop .next,
        \\        .end, _ => |tag| @backingInt(tag),
        \\        else => continue :loop @fromBackingInt(@intCast(45)),
        \\    };
        \\    return n;
        \\}
        \\export fn start() u32 { return dispatch(.begin) * 100 + dispatch(.end); }
    ;
    try tests.checkSource(&s, "const E = enum(u8) { begin = 3, next = 11, end = 7, _ };\n" ++ body, "start", 4507);
    try tests.checkSource(&s, "const E = enum(u8) { begin = 3, next = 11, end = 8, _ };\n" ++ body, "start", 4508);
}

test "switch loop defers run after operand evaluation and before redispatch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn bump(p: *u32) void { p.* += 1; }
        \\export fn start() u32 {
        \\    var n: u32 = 1;
        \\    const result: u32 = loop: switch (@as(u8, 0)) {
        \\        0 => { defer bump(&n); continue :loop @intCast(n); },
        \\        1 => { defer bump(&n); break :loop n; },
        \\        else => unreachable,
        \\    };
        \\    return result * 10 + n;
        \\}
    , "start", 23);
}

test "a switch statement nested in a braced prong redispatches the outer union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Kind = enum { stored, fixed, invalid };
        \\const State = union(enum) { header, stored: u16, fixed };
        \\fn run(kind: Kind, n: u16) u16 {
        \\    const init: State = .header;
        \\    sw: switch (init) {
        \\        .header => {
        \\            const len = n +
    ;
    const tail =
        \\;
        \\            switch (kind) {
        \\                .stored => {
        \\                    if (n == 0) return 3;
        \\                    continue :sw .{ .stored = len };
        \\                },
        \\                .fixed => continue :sw .fixed,
        \\                .invalid => return 5,
        \\            }
        \\        },
        \\        .stored => |len| return len,
        \\        .fixed => return 9,
        \\    }
        \\}
        \\export fn start() u16 { return run(.stored, 24) + run(.stored, 0) + run(.fixed, 0) + run(.invalid, 0); }
    ;
    try tests.checkSource(&s, head ++ " 1" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ " 7" ++ tail, "start", 48);
}

test "nested switch continues evaluate the named replacement before cleanup" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn bump(n: *u32) void { n.* += 1; }
        \\fn parse(text: []const u8) u32 {
        \\    var n: u32 = 0;
        \\    var i: u8 = 0;
        \\    const State = union(enum) { digit, end };
        \\    state: switch (State.digit) {
        \\        .digit => c: switch (text[i]) {
        \\            'A'...'F' => |ch| continue :c ch - 'A' + 'a',
        \\            'a'...'f' => {
        \\                defer bump(&n);
        \\                i += 1;
        \\                if (i == text.len) continue :state .end;
        \\                continue :c text[n + 1];
        \\            },
        \\            else => return 99,
        \\        },
        \\        .end => return n * 10 + i,
        \\    }
        \\}
        \\export fn start() u32 { return parse("Af") + parse("x"); }
    , "start", 121);
}

test "nested switch continues carry the selected backing storage with an optional suffix" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Outer = struct {
        \\    const View = struct {
        \\        tail: ?[]const u8,
        \\        const Parsed = union(enum) { ok: View, invalid };
        \\        fn parse(input: []const u8, rewrite: bool) Parsed {
        \\            var text: []const u8 = input;
        \\            var scratch = [_]u8{'%', 'x'};
        \\            if (rewrite) text = &scratch;
        \\            var tail: ?[]const u8 = null;
        \\            state: switch (@as(u8, 0)) {
        \\                0 => c: switch (text[0]) {
        \\                    '%' => { tail = text[1..]; continue :state 1; },
        \\                    '!' => continue :c '%',
        \\                    else => return .invalid,
        \\                },
        \\                else => return .{ .ok = .{ .tail = tail } },
        \\            }
        \\        }
        \\    };
        \\    fn read(rewrite: bool) u8 {
        \\        switch (View.parse("!*", rewrite)) {
        \\            .ok => |v| return v.tail.?[0],
        \\            .invalid => return 0,
        \\        }
        \\    }
        \\};
        \\export fn start() u8 { return Outer.read(
    ;
    const end = "); }";
    try tests.checkSource(&s, source ++ "false" ++ end, "start", 42);
    try tests.checkCompileOnly(&s, source ++ "true" ++ end, "start");
}

test "switch loop starts with a mutable sibling enum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u32 {
        \\    const S = struct {
        \\        const E = enum { a, b, c };
        \\        fn run() u32 {
        \\            var entry: E = undefined;
        \\            entry = .a;
        \\            const result: u32 = s: switch (entry) {
        \\                .a => continue :s .b,
        \\                .b => continue :s .c,
        \\                .c => 123,
        \\            };
        \\            return result;
        \\        }
        \\    };
        \\    return S.run();
        \\}
    , "start", 123);
}

test "a captured pointer size guards a labeled break in a type switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(comptime T: type) usize {
        \\    var n: usize = 2;
        \\    outer: {
        \\        switch (@typeInfo(T)) {
        \\            .pointer => |ptr| if (ptr.size == .slice) break :outer,
        \\            else => {},
        \\        }
        \\        n += 3;
        \\    }
        \\    return n;
        \\}
        \\export fn main() usize { return probe([]const u8) * 10 + probe([*]const u8); }
    , "main", 25);
}

test "only live switch arms join assignments and each exit runs its own cleanups" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn add(p: *u8, n: u8) void { p.* += n; }
        \\fn f(x: u8, p: *u8) u8 {
        \\    var y: u8 = 1;
        \\    defer p.* += 10;
        \\    switch (x) {
        \\        0 => { y += 2; },
        \\        1 => { defer add(p, 3); p.* += 1; return 7; },
        \\        2 => { defer add(p, 2); y += 4; },
        \\        3 => return 8,
        \\        else => { p.* += 5; return 9; },
        \\    }
        \\    p.* += y;
        \\    return y;
        \\}
        \\fn run(x: u8) u8 {
        \\    var n: u8 = 0;
        \\    const v = f(x, &n);
        \\    return v + n;
        \\}
        \\export fn start() u8 {
        \\    if (run(0) != 16) return 1;
        \\    if (run(1) != 21) return 2;
        \\    if (run(2) != 22) return 3;
        \\    if (run(3) != 18) return 4;
        \\    if (run(4) != 24) return 5;
        \\    return 0;
        \\}
    , "start", 0);
}

test "bare switch prongs lower control flow and require void on live edges" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "fn f(x: u8) u8 { switch (x) { 0 => {}, else => ";
    const suffix = ", } return 3; } export fn start() u8 { if (f(0) != 3) return 1; if (f(1) != 9) return 2; return f(2); }";
    inline for (.{
        "if (x == 1) return 9",
        "switch (x) { 1 => return 9, else => {}, }",
        "for (0..x) |i| { if (i == 0 and x == 1) return 9; }",
    }) |arm| try tests.checkSource(&s, prefix ++ arm ++ suffix, "start", 3);
    try testing.expectError(error.UnsupportedBody, s.compile(prefix ++ "if (x == 1) return 9 else x" ++ suffix, "start"));
}

test "a bare switch prong dispatches a fallible condition's errors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(x: u8) error{Skip, Stop}!u8 {
        \\    if (x == 1) return error.Skip;
        \\    if (x == 2) return error.Stop;
        \\    return x + 7;
        \\}
        \\fn run(x: u8) u8 {
        \\    switch (x) {
        \\        0 => return 1,
        \\        else => if (read(x)) |v| return v else |err| switch (err) {
        \\            error.Skip => {},
        \\            error.Stop => return 20,
        \\        },
        \\    }
        \\    return 4;
        \\}
        \\export fn start() u8 { return run(0) + run(1) + run(2) + run(3); }
    , "start", 35);
}

test "a terminating success arm joins live error handlers in an inline call" {
    const head =
        \\fn read(key: u8) error{Left, Right, Stop}!void {
        \\    if (key == 1) return error.Left;
        \\    if (key == 2) return error.Right;
        \\    if (key == 3) return error.Stop;
        \\}
        \\inline fn decode(key: u8, stop: bool) u32 {
        \\    var x: u32 = 1;
    ;
    const dispatch =
        \\    if (read(key)) |_| {
        \\        if (stop) return 0 else return 13;
        \\    } else |err| switch (err) {
        \\        error.Left => { if (stop) return 17; x += 3; },
        \\        error.Right => x += 7,
        \\        else => return 23,
        \\    }
    ;
    const tail =
        \\    return x * 2;
        \\}
        \\export fn probe(n: u8) u32 { return decode(n & 3, n >= 4) + 5; }
        \\export fn start() u32 { return probe(4); }
    ;
    try checkLoop(head ++ dispatch ++ tail, &.{ 18, 13, 21, 28, 5, 22, 21, 28 });
    try checkLoop(head ++ "for (0..2) |_| {" ++ dispatch ++ "}" ++ tail, &.{ 18, 19, 35, 28, 5, 22, 35, 28 });
}

test "conditional switch returns skip the inline tail but resume the caller" {
    try checkLoop(
        \\inline fn decode(key: u8, stop: bool) u32 {
        \\    var x: u32 = 1;
        \\    switch (key) {
        \\        0 => { if (stop) return 0; x += 3; },
        \\        1 => return 13,
        \\        2 => x += 7,
        \\        else => { x += 9; if (stop) return 257; },
        \\    }
        \\    return x * 2;
        \\}
        \\export fn probe(n: u8) u32 { return decode(n & 3, n >= 4) + 5; }
        \\export fn start() u32 { return probe(4); }
    , &.{ 13, 18, 21, 25, 5, 18, 21, 262 });
}

test "expanded runtime switch joins fallible writes with each prong's success" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\const A = enum { left, center, right };
        \\fn repeat(b: []u8, pos: *usize, ch: u8, n: usize) error{Full}!void {
        \\    for (0..n) |_| {
        \\        if (pos.* == b.len) return error.Full;
        \\        b[pos.*] = ch;
        \\        pos.* += 1;
        \\    }
        \\}
        \\inline fn emit(b: []u8, a: A, n: usize) error{Full}!void {
        \\    var pos: usize = 0;
        \\    switch (a) {
        \\        .left => { try repeat(b, &pos, 'a', 1); try repeat(b, &pos, '-', n); },
        \\        .center => {
        \\            const before = n / 2;
        \\            const after = (n + 1) / 2;
        \\            try repeat(b, &pos, '-', before);
        \\            try repeat(b, &pos, 'a', 1);
        \\            try repeat(b, &pos, '-', after);
        \\        },
        \\        .right => { try repeat(b, &pos, '-', n); try repeat(b, &pos, 'a', 1); },
        \\    }
        \\}
        \\fn probe(mode: A, n: usize, cap: usize) usize {
        \\    var b = [_]u8{ 0, 0, 0, 0, 0, 0, 0 };
        \\    emit(b[0..cap], mode, n) catch return pack(&b, 1);
        \\    return pack(&b, 0);
        \\}
        \\fn pack(b: []const u8, status: usize) usize {
        \\    return status + (@as(usize, b[0]) << 8) + (@as(usize, b[1]) << 16) +
        \\        (@as(usize, b[2]) << 24) + (@as(usize, b[3]) << 32) + (@as(usize, b[4]) << 40) +
        \\        (@as(usize, b[5]) << 48) + (@as(usize, b[6]) << 56);
        \\}
        \\export fn run(mode: u8, n: usize, cap: usize) usize {
        \\    return switch (mode) { 0 => probe(.left, n, cap), 1 => probe(.center, n, cap), else => probe(.right, n, cap) };
        \\}
        \\export fn start() usize { return run(1, 5, 6); }
    , "start");
    var frames: [4]ir.Frame = undefined;
    var scratch: [512]u64 = undefined;
    var cells: [96]memory.Cell = undefined;
    var constants = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "run", &constants);
    for (0..3) |mode| for (0..7) |padding| for (0..8) |capacity| {
        var mem = constants;
        var bytes: [8]u8 = @splat(0);
        bytes[0] = @intFromBool(capacity <= padding);
        const marker = mode * padding / 2;
        for (0..@min(capacity, padding + 1)) |i| bytes[i + 1] = if (i == marker) 'a' else '-';
        const actual = try graph.execute(&.{ mode, padding, capacity }, &frames, &scratch, .{ .blocks = 128 }, &mem);
        try testing.expectEqual(std.mem.readInt(u64, &bytes, .little), actual);
    };
}

test "nested comptime switches return or continue through the selected prong only" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const choose =
        \\fn choose(comptime key: []const u8, x: u8) u8 {
        \\    switch (key.len) {
        \\        1 => switch (key[0]) {
        \\            's' => return x,
        \\            'd' => @compileError("bad key"),
        \\            else => {},
        \\        },
        \\        else => {},
        \\    }
        \\    return 3;
        \\}
        \\
    ;
    try tests.checkSource(&s, choose ++
        \\export fn answer() u8 { return choose("s", 36) + choose("", 1) + choose("x", 2); }
    , "answer", 42);
    try testing.expectError(error.ComptimeError, s.compile(choose ++
        \\export fn answer() u8 { return choose("d", 1); }
    , "answer"));
    const prefix = "export fn answer() u8 { switch (@as(u8, 1)) { 1 => return 7, ";
    const suffix = " => {}, else => {} } return 9; }";
    try testing.expectError(error.DuplicateSwitchValue, s.compile(prefix ++ "0...1" ++ suffix, "answer"));
    try testing.expectError(error.OutOfRange, s.compile(prefix ++ "256" ++ suffix, "answer"));
}

test "an unbraced switch loop writes every digit pair before a fallible return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn emit(buf: []u8, n: usize, pair: [2]u8) error{Full}!usize {
        \\    const count = n * 2;
        \\    if (count > buf.len) return error.Full;
        \\    switch (n) {
        \\        0 => {},
        \\        else => for (0..n) |i| {
        \\            buf[i * 2 ..][0..2].* = pair;
        \\        },
        \\    }
        \\    return count;
        \\}
        \\export fn probe(n: usize, v: u8) usize {
        \\    var buf = [_]u8{ 0, 0, 0, 0 };
        \\    const pair = "070809101112"[v * 2 ..][0..2].*;
        \\    const len = emit(&buf, n, pair) catch return 255;
        \\    return len + (@as(usize, buf[0]) << 8) + (@as(usize, buf[1]) << 16) +
        \\        (@as(usize, buf[2]) << 24) + (@as(usize, buf[3]) << 32);
        \\}
        \\export fn start() usize { return probe(2, 3); }
    , "start");
    var frames: [4]ir.Frame = undefined;
    var scratch: [256]u64 = undefined;
    var cells: [96]memory.Cell = undefined;
    var constants = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &constants);
    for (7..13) |v| for (0..4) |n| {
        var mem = constants;
        var expected: u64 = if (n > 2) 255 else 2 * n;
        if (n <= 2) for (0..2 * n) |i| {
            const digit = if (i % 2 == 0) v / 10 else v % 10;
            expected |= ('0' + digit) << @intCast(8 * (i + 1));
        };
        try testing.expectEqual(expected, try graph.execute(&.{ n, v - 7 }, &frames, &scratch, .{ .blocks = 64 }, &mem));
    };
}

test "a terminating switch prong runs its loop before returning an error" {
    const sink =
        \\const Sink = @This();
        \\buf: []u8,
        \\pub fn put(s: *Sink, parts: []const []const u8) error{Full}!usize {
        \\    switch (parts.len) {
        \\        0 => return 0,
        \\        1 => { s.buf[0] = parts[0][0]; return error.Full; },
        \\        else => {
        \\            for (0..parts.len) |i| {
        \\                if (i == s.buf.len) return error.Full;
        \\                s.buf[i] = parts[i][0];
        \\            }
        \\            unreachable;
        \\        },
        \\    }
        \\}
    ;
    const root =
        \\const Sink = @import("Sink.zig");
        \\export fn start() usize {
        \\    var buf = [_]u8{ 0, 0 };
        \\    var s: Sink = undefined;
        \\    s.buf = &buf;
        \\    var parts: [3][]const u8 = undefined;
        \\    parts[0] = "A";
        \\    parts[1] = "Z";
        \\    parts[2] = "!";
        \\    const n = s.put(&parts) catch 3;
        \\    return n + buf[0] + buf[1];
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "Sink.zig", .bytes = sink },
    }, "start", 158);
}

test "switch breaks carry optional enum identity through a labeled block and record return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Kind = enum(u16) { low = 0, mid = 513, high = 65535 };
        \\const Other = enum(u16) { low = 0, mid = 513, high = 65535 };
        \\const Pair = struct { flag: u8, kind: Kind };
        \\fn read(x: u8) ?u8 { return if (x == 0) null else x; }
        \\fn pick(x: u8, y: u8) Pair {
        \\    const k: ?Kind = if (read(x)) |v| out: {
        \\        switch (v) {
        \\            1, 3, 7 => { break :out switch (read(y).?) {
        \\                2 =>
    ;
    const suffix =
        \\, 4 => .mid, else => .high,
        \\            }; },
        \\            else => break :out null,
        \\        }
        \\    } else null;
        \\    const flag: ?u8 = if (k == null) null else 1;
        \\    return .{ .flag = flag orelse 9, .kind = k orelse fallback };
        \\}
        \\export fn main() u8 { const p = pick(
    ;
    const result =
        \\);
        \\    if (p.kind == .low) return 1;
        \\    if (p.kind == .mid) return 2;
        \\    return 3;
        \\}
        \\const fallback =
    ;
    const call = prefix ++ ".low" ++ suffix;
    try tests.checkSource(&s, call ++ "0, 0); return p.flag; } const fallback = .mid;", "main", 9);
    try tests.checkSource(&s, call ++ "1, 2" ++ result ++ ".mid;", "main", 1);
    try tests.checkSource(&s, call ++ "3, 4" ++ result ++ ".mid;", "main", 2);
    try tests.checkSource(&s, call ++ "7, 5" ++ result ++ ".mid;", "main", 3);
    try tests.checkSource(&s, call ++ "2, 0" ++ result ++ ".mid;", "main", 2);
    try tests.checkSource(&s, call ++ "2, 0" ++ result ++ ".high;", "main", 3);
    const end = suffix ++ "1, 2" ++ result ++ ".mid;";
    try testing.expectError(error.MissingMember, s.compile(prefix ++ ".missing" ++ end, "main"));
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "Other.low" ++ end, "main"));
}

test "optional switch results preserve zero, null and the chosen call across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn read(x: u8) ?u8 { return x - 1; }
        \\fn pick(n: u8) u8 {
        \\    const value: ?u8 = switch (n) {
        \\        0 => null,
        \\        1, 2 => read(n),
        \\        else => 42,
        \\    };
        \\    return value orelse 9;
        \\}
        \\export fn main() u8 { return pick(
    ;
    try tests.checkSource(&s, source ++ "1); }", "main", 0);
    try tests.checkSource(&s, source ++ "0); }", "main", 9);
    try tests.checkSource(&s, source ++ "2); }", "main", 1);
    try tests.checkSource(&s, source ++ "3); }", "main", 42);
}

test "bare null takes the optional peer from either side of a switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn present() ?u16 { return 513; }
        \\fn pick(n: u8) u16 {
        \\    const a = switch (n) { 0 => null, else => present() };
        \\    const b = switch (n) { 0 => present(), else => null };
        \\    return (a orelse 1) + (b orelse 2);
        \\}
        \\export fn main() u16 { return pick(
    ;
    try tests.checkSource(&s, source ++ "0); }", "main", 514);
    try tests.checkSource(&s, source ++ "1); }", "main", 515);
}

test "selected try propagates only the chosen failure and array literals write in order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn get(x: u8) error{Bad}!u8 {
        \\    if (x == 0) return error.Bad;
        \\    return x;
        \\}
        \\fn pick(comptime which: u8, n: u8) error{Bad}!u8 {
        \\    const x = switch (which) { 0 => try get(0), else => try get(n) };
        \\    var a = [_]u8{ 1, x };
        \\    var i: usize = 0;
        \\    while (i < 2) : (i += 1) {
        \\        a[0..2].* = .{ a[1], a[0] + 1 };
        \\    }
        \\    return a[1];
        \\}
        \\export fn main() u8 { return pick(
    ;
    try tests.checkSource(&s, source ++ "1, 40) catch return 9; }", "main", 42);
    try tests.checkSource(&s, source ++ "0, 40) catch return 9; }", "main", 9);
}

test "value loop runs the selected switch arm once before breaking with its local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(n: u8) u32 {
        \\    var i = n;
        \\    var count: u32 = 0;
        \\    const result = while (true) {
        \\        switch (i) {
        \\            0 => { i += 1; continue; },
        \\            1 => {
        \\                count += 1;
        \\                const fd = count + 17;
        \\                break fd;
        \\            },
        \\            else => { count += 2; break count + 31; },
        \\        }
        \\    };
        \\    return count * 100 + result;
        \\}
        \\export fn start() u32 { return run(0) * 1000 + run(2); }
    , "start", 118233);
}

test "loop switch carries the last live prong and traps outside its cases" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn run(n: u8) u8 {
        \\    var i: u8 = 0;
        \\    while (i < n) {
        \\        switch (i) { 0 => i += 2, 2 => i += 1, else => unreachable }
        \\    }
        \\    return i;
        \\}
        \\export fn main() u8 { return run(
    ;
    try tests.checkSource(&s, source ++ "3); }", "main", 3);
    try tests.checkSource(&s, source ++ "4); }", "main", error.ReachedUnreachable);
}

fn checkLoop(source: [:0]const u8, answers: []const u64) !void {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(source, "start");
    var frames: [4]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [32]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    for (answers, 0..) |expected, n| {
        try testing.expectEqual(expected, try graph.execute(&.{n}, &frames, &scratch, .{ .blocks = 128 }, &mem));
    }
}

test "loop switch carries only the selected writes through the step and exits" {
    try checkLoop(
        \\export fn probe(n: u8) u32 {
        \\    var i: u8 = 0;
        \\    var x: u32 = 1;
        \\    while (i < n) : (i += 1) {
        \\        switch (i) {
        \\            0, 2 => { x += 5; },
        \\            1 => { x *= 3; continue; },
        \\            4 => { x += 17; break; },
        \\            else => { x *= 2; },
        \\        }
        \\        x += 1;
        \\    }
        \\    return x * 10 + i;
        \\}
        \\export fn start() u32 { return probe(6); }
    , &.{ 10, 71, 212, 273, 554, 724, 724 });
}

test "loop switch fallback skips the tail and runs a braced step in order" {
    try checkLoop(
        \\export fn probe(n: u8) u32 {
        \\    var i: u8 = 0;
        \\    var x: u32 = 0;
        \\    while (i < n) : ({ i += 1; x += i; }) {
        \\        switch (i) {
        \\            1 => { x *= 3; },
        \\            3 => return x + 100,
        \\            else => { x += 2; continue; },
        \\        }
        \\        x += 7;
        \\    }
        \\    return x;
        \\}
        \\export fn start() u32 { return probe(4); }
    , &.{ 0, 3, 18, 23, 123 });
}

test "for switch reinitializes a mutable array and closes every edge" {
    try checkLoop(
        \\fn bump(a: *[2]u8) void { a[0] += a[1]; }
        \\export fn probe(n: usize) u32 {
        \\    var x: u32 = 0;
        \\    for (0..n) |i| {
        \\        var a = [_]u8{ 2, 5 };
        \\        switch (i) {
        \\            0...2 => { bump(&a); x += a[0]; continue; },
        \\            else => { x += a[1]; break; },
        \\        }
        \\    }
        \\    return x;
        \\}
        \\export fn start() u32 { return probe(5); }
    , &.{ 0, 7, 14, 21, 26, 26 });
}

test "for switch skips the tail on continue and the else only on break" {
    try checkLoop(
        \\export fn probe(n: usize) u32 {
        \\    var x: u32 = 1;
        \\    for (0..n) |i| {
        \\        switch (i) {
        \\            0 => x += 2,
        \\            2 => { x += 7; break; },
        \\            else => continue,
        \\        }
        \\        x *= 3;
        \\    } else { x += 100; }
        \\    return x;
        \\}
        \\export fn start() u32 { return probe(4); }
    , &.{ 101, 109, 109, 16, 16 });
}

test "loop switch with a returning fallback still closes the continue edge" {
    try checkLoop(
        \\export fn probe(n: u8) u32 {
        \\    var i: u8 = 0;
        \\    while (i < n) : (i += 1) {
        \\        switch (i) { 0 => continue, else => return n + 10 }
        \\    }
        \\    return i;
        \\}
        \\export fn start() u32 { return probe(2); }
    , &.{ 0, 1, 12, 13 });
}

test "returned switches trap only on selected unreachable prongs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn f() error{Bad}!u21 { return 0x10ffff; }
        \\inline fn decode(n: u8, x: u21) error{Bad}!u21 {
        \\    return switch (n) { 1 => x, 2 => f(), else => unreachable };
        \\}
        \\fn check(n: u8) u8 {
        \\    return switch (n) { 5 => unreachable, else => n & 3 };
        \\}
        \\export fn read(n: u8) u32 { return decode(check(n), 0x12345) catch 0; }
        \\export fn start() u32 { return read(1); }
    , "start");
    var frames: [4]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    var cells: [4]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "read", &mem);
    for (0..6) |n| {
        const result = graph.execute(&.{n}, &frames, &scratch, .{ .blocks = 16 }, &mem);
        switch (n) {
            1 => try testing.expectEqual(0x12345, try result),
            2 => try testing.expectEqual(0x10ffff, try result),
            else => try testing.expectError(error.ReachedUnreachable, result),
        }
    }
}

test "a runtime union field statement switch joins only paths that did not return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = union(enum) { add: u8, absent: noreturn, stop };
        \\const Options = struct { mode: Mode };
        \\fn run(opts: Options) u8 {
        \\    var n: u8 = 3;
        \\    switch (opts.mode) {
        \\        .stop => return 7,
        \\        .add => |value| { n += value; },
        \\        .absent => unreachable,
        \\    }
        \\    return n + 1;
        \\}
        \\export fn start() u8 {
        \\    if (run(.{ .mode = .stop }) != 7) return 1;
        \\    return run(.{ .mode = .{ .add = 38 } });
        \\}
    , "start", 42);
}

test "a returned tagged switch can explicitly return a record or an error" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Parsed = union(enum) { good: u16, bad, other };
        \\fn parse(n: u16) Parsed {
        \\    if (n == 0) return .bad;
        \\    return .{ .good = n };
        \\}
        \\const R = struct { n: u16, next: u16 };
        \\fn pick(n: u16) error{Bad}!R {
        \\    return switch (parse(n)) {
        \\        .good => |v| return .{ .n = v, .next = v + 1 },
        \\        else => return error.Bad,
        \\    };
        \\}
        \\export fn start() u16 {
        \\    const r = pick(41) catch return 1;
        \\    _ = pick(0) catch return r.next;
        \\    return 2;
        \\}
    , "start", 42);
}

test "returned switches on union array values capture the selected record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Small = struct { n: u8 };
        \\const Large = struct { n: u8, extra: u32 };
        \\const Choice = union(enum) { small: Small, large: Large };
        \\fn expand(v: Small) Large { return .{ .n = v.n, .extra = 9 }; }
        \\fn pick(u: Choice) Large {
        \\    return switch (u) { .large => |v| v, .small => |v| expand(v) };
        \\}
        \\export fn start() u32 {
        \\    var values: [2]Choice = undefined;
        \\    values[0] = .{ .small = .{ .n = 7 } };
        \\    values[1] = .{ .large = .{ .n = 8, .extra = 18 } };
        \\    const a = pick(values[0]);
        \\    const b = pick(values[1]);
        \\    return a.n + a.extra + b.n + b.extra;
        \\}
    , "start", 42);
}

test "returned switches on runtime union fields capture only the selected payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Types = struct { const Value = struct { n: i96 }; };
        \\const Choice = union(enum) { low, value: Types.Value, high };
        \\const Options = struct { choice: Choice };
        \\const R = struct { n: u8 };
        \\var trace: u32 = 0;
        \\fn make(n: u8) R {
        \\    trace = trace * 10 + n;
        \\    return .{ .n = n };
        \\}
        \\fn fromWide(n: i96) R { return make(@intCast(n - 0x10000000000000000)); }
        \\fn pick(choice: Choice) R {
        \\    return switch (choice) { .high => make(9), .low => make(2), .value => |v| fromWide(v.n) };
        \\}
        \\fn run(opts: Options) u8 { return pick(opts.choice).n; }
        \\export fn start() u8 {
        \\    if (run(.{ .choice = .low }) != 2) return 1;
        \\    if (run(.{ .choice = .{ .value = .{ .n = 0x10000000000000005 } } }) != 5) return 2;
        \\    if (run(.{ .choice = .high }) != 9) return 3;
        \\    return if (trace == 259) 42 else 4;
        \\}
    , "start", 42);
}

test "returned switches coerce the selected string to the slice result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Level = enum {
        \\    short, long,
        \\    fn text(comptime level: Level) []const u8 {
        \\        return switch (level) { .short => "x", .long => "warning" };
        \\    }
        \\};
        \\fn choose(n: u8) []const u8 {
        \\    return switch (n) { 1 => "a", else => "longer" };
        \\}
        \\export fn start() u8 {
        \\    const a = Level.text(.long);
        \\    const b = choose(1);
        \\    const c = choose(2);
        \\    if (a.len != 7 or b.len != 1 or c.len != 6) return 0;
        \\    return if (a[6] == 'g' and b[0] == 'a' and c[5] == 'r') 42 else 1;
        \\}
    , "start", 42);
}

test "local union methods divide nested i96 captures after an error union call" {
    const source =
        \\fn check() u8 {
        \\    const Op = union(enum) {
        \\        empty, direct: B, offset: C,
        \\        const B = struct { inner: struct { x: i96 }, flag: bool };
        \\        const C = struct { inner: struct { x: i96 }, flag: bool };
        \\        fn read(op: @This()) i64 {
        \\            switch (op) {
        \\                .empty => { return -9223372036854775808; },
        \\                .direct => |b| {
        \\                    const x = b.inner.x;
        \\                    return @intCast(@divTrunc(x, 100));
        \\                },
        \\                .offset => |c| {
        \\                    const a = get() catch unreachable;
        \\                    const b = a.x + c.inner.x;
        \\                    return @intCast(@divTrunc(b, 100));
        \\                },
        \\            }
        \\        }
        \\        fn get() anyerror!struct { x: i96 } { return .{ .x = 999999999 }; }
        \\    };
        \\    if (Op.read(.{ .empty = {} }) != -9223372036854775808) return 1;
        \\    if (Op.read(.{ .direct = .{ .inner = .{ .x = -922337203685477580799 }, .flag = false } }) != -9223372036854775807) return 2;
        \\    if (Op.read(.{ .offset = .{ .inner = .{ .x = 123456789101112131415 }, .flag = true } }) != 1234567891021121314) return 3;
        \\    return 42;
        \\}
    ;
    inline for (.{ "", "comptime " }) |mode| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try tests.checkSource(&s, source ++ "export fn start() u8 { return " ++ mode ++ "check(); }", "start", 42);
    }
}

test "runtime switch joins both words of captured signed integers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Stamp = struct { n: i96 };
        \\const U = union(enum) { none, relative: Stamp, absolute: Stamp };
        \\fn read(u: U) u32 {
        \\    const n: i96 = switch (u) {
        \\        .none => 0x7fffffff_ffffffff_ffffffff,
        \\        .relative => |v| v.n,
        \\        .absolute => |v| v.n,
        \\    };
        \\    if (n == 0x7fffffff_ffffffff_ffffffff) return 7;
        \\    if (n == 0x12345678_00000000_00000025) return 13;
        \\    if (n == -0x23456789_00000000_00000031) return 42;
        \\    return 0;
        \\}
        \\const Table = struct { call: *const fn (U) u32 };
        \\export fn start() u32 {
        \\    const t = Table{ .call = read };
        \\    if (t.call(.none) != 7) return 1;
        \\    if (t.call(.{ .relative = .{ .n = 0x12345678_00000000_00000025 } }) != 13) return 2;
        \\    return t.call(.{ .absolute = .{ .n = -0x23456789_00000000_00000031 } });
        \\}
    , "start", 42);
}

test "a reflected union payload keeps its sentinel outside the array length" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { bytes: [2:7]u8 };
        \\const U = union(enum) { empty, item: @FieldType(R, "bytes") };
        \\noinline fn pick() U {
        \\    const a = [_:7]u8{ 1, 33 };
        \\    return .{ .item = a };
        \\}
        \\export fn start() u8 {
        \\    var sum: u8 = 0;
        \\    switch (pick()) {
        \\        .empty => return 1,
        \\        .item => |*v| sum += v[1] + v[2] + @as(u8, @intCast(v.len)),
        \\    }
        \\    return sum;
        \\}
    , "start", 42);
}

test "pointer switches share one returned array payload with the tag test" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { empty, item: [2]u8 };
        \\var calls: u8 = 0;
        \\noinline fn pick() U {
        \\    calls += 1;
        \\    if (calls == 2) return .empty;
        \\    const a = [_]u8{ 1, 40 };
        \\    return .{ .item = a };
        \\}
        \\export fn start() u8 {
        \\    var sum: u8 = switch (pick()) { .empty => 1, .item => |*v| v[1] };
        \\    switch (pick()) {
        \\        .empty => {},
        \\        .item => |*v| sum += v[1],
        \\    }
        \\    return sum + calls;
        \\}
    , "start", 42);
}

test "loop switches evaluate a tagged call once per iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { empty, item: u8 };
        \\var calls: u8 = 0;
        \\fn pick() U {
        \\    calls += 1;
        \\    if (calls == 2) return .empty;
        \\    return .{ .item = calls };
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    var sum: u8 = 0;
        \\    while (n < 3) : (n += 1) {
        \\        switch (pick()) {
        \\            .empty => continue,
        \\            .item => |v| sum += v,
        \\        }
        \\        sum += 10;
        \\    }
        \\    return sum + calls;
        \\}
    , "start", 27);
}

test "returned union distinguishes an empty arm from a null pointer payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Node = struct { next: ?*Node = null, n: u8 };
        \\const U = union(enum) { empty, item: ?*Node };
        \\var node = Node{ .n = 21 };
        \\fn read(u: U) u8 {
        \\    switch (u) {
        \\        .empty => return 3,
        \\        .item => |p| return if (p) |v| v.n else 7,
        \\    }
        \\}
        \\
    ;
    try tests.checkSource(&s, source ++
        \\fn pick(empty: bool, p: ?*Node) U {
        \\    if (empty) return .empty;
        \\    return .{ .item = p };
        \\}
        \\export fn start() u8 {
        \\    return read(pick(true, &node)) + read(pick(false, null)) * 2 + read(pick(false, &node));
        \\}
    , "start", 38);
    try tests.checkCompileOnly(&s, source ++
        \\fn bad() U {
        \\    var tmp = Node{ .n = 9 };
        \\    return .{ .item = &tmp };
        \\}
        \\export fn start() u8 { return read(bad()); }
    , "start");
}

test "returned union switches capture runtime payloads for optional records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = struct { n: u32 };
        \\const U = union(enum) { none, x: A, y: A };
        \\fn add(d: A) A { return .{ .n = d.n + 3 }; }
        \\fn pick(u: U) ?A {
        \\    return switch (u) {
        \\        .none => null,
        \\        .x => |d| d,
        \\        .y => |d| add(d),
        \\    };
        \\}
        \\fn run(u: U) u32 {
        \\    const v = pick(u) orelse return 7;
        \\    return v.n;
        \\}
        \\const Table = struct { call: *const fn (U) u32 };
        \\export fn start() u32 {
        \\    const t = Table{ .call = run };
        \\    if (t.call(.none) != 7) return 1;
        \\    if (t.call(.{ .x = .{ .n = 13 } }) != 13) return 2;
        \\    return t.call(.{ .y = .{ .n = 39 } });
        \\}
    , "start", 42);
}

test "a selected switch initializer returns an error before binding the local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const os = @import("builtin").os.tag;
        \\fn check() !void {
        \\    const err = switch (os) { .wasi => error.BadPath, else => return error.Skip };
        \\    return err;
        \\}
        \\export fn start() u8 {
        \\    check() catch |err| return if (err == error.Skip) 42 else 1;
        \\    return 0;
        \\}
    , "start", 42);
}

test "returned switches forward record slots and fallible status from the selected call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const os = @import("builtin").os.tag;
        \\const R = struct { n: u8 };
        \\fn make(n: u8) R { return .{ .n = n }; }
        \\fn pick(b: bool) R {
        \\    return switch (b) { true => make(7), false => make(13) };
        \\}
        \\fn plain(b: bool) R {
        \\    return switch (os) { .linux => pick(b), else => @compileError("unused") };
        \\}
        \\fn checked(b: bool) error{Bad}!R {
        \\    if (!b) return error.Bad;
        \\    return make(19);
        \\}
        \\fn platform(b: bool) error{Bad}!R {
        \\    return switch (os) { .windows => make(3), else => return checked(b) };
        \\}
        \\export fn start() u8 {
        \\    const a = platform(true) catch return 1;
        \\    _ = platform(false) catch return plain(true).n + 2 * plain(false).n + a.n;
        \\    return 2;
        \\}
    , "start", 52);
}

test "returned switch mixes a record value with explicit errors and a runtime enum capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u8) { ok, invalid, a = 19, b = 47 };
        \\const R = struct {
        \\    n: u8,
        \\    fn make() R { return .{ .n = 7 }; }
        \\};
        \\fn unexpected(e: E, seen: *u8) error{Unexpected} {
        \\    seen.* += @backingInt(e);
        \\    return error.Unexpected;
        \\}
        \\fn pick(e: E, seen: *u8) error{Invalid, Unexpected}!R {
        \\    return switch (e) {
        \\        .ok => .make(),
        \\        .invalid => return error.Invalid,
        \\        else => |err| return unexpected(err, seen),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var seen: u8 = 0;
        \\    const r = pick(.ok, &seen) catch return 1;
        \\    if (pick(.invalid, &seen)) |_| return 2 else |err| if (err != error.Invalid) return 3;
        \\    if (pick(.a, &seen)) |_| return 4 else |err| if (err != error.Unexpected) return 5;
        \\    if (pick(.b, &seen)) |_| return 6 else |err| if (err != error.Unexpected) return 7;
        \\    return r.n + seen;
        \\}
    , "start", 73);
}

test "comptime returned switch demands only the selected prong" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn pick(n: u8) u21 {
        \\    return switch (n) { 0 => unreachable, 1 => 9, 2 => @compileError("unused"), else => unreachable };
        \\}
        \\export fn start() u32 { return comptime pick(
    ;
    const end = "); }";
    try testing.expectError(error.ReachedUnreachable, s.begin(source ++ "0" ++ end, "start"));
    try testing.expectError(error.ReachedUnreachable, s.begin(source ++ "3" ++ end, "start"));
    try s.begin(source ++ "1" ++ end, "start");
}

test "optional capture switches join a base and cursor only on the selected path" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn pick(ok: bool, x: u8) ?u8 { return if (ok) x else null; }
        \\fn parse(buf: []const u8, ok: bool, x: u8, skip: usize) usize {
        \\    var base: u8 = 10;
        \\    var rest = buf;
        \\    if (pick(ok, x)) |c| switch (c) {
        \\        'b' => { base = 2; rest = buf[1..]; },
        \\        'x' => { base = 16; rest = buf[skip..]; },
        \\        else => {},
        \\    };
        \\    return rest.len * 10000 + @as(usize, base) * 100 + rest[0];
        \\}
        \\export fn probe(ok: bool, x: u8, skip: usize) usize {
        \\    var data = [_]u8{ 65, 66, 67 };
        \\    return parse(&data, ok, x, skip);
        \\}
        \\export fn start() usize { return probe(true, 'x', 2); }
    , "start");
    var frames: [3]ir.Frame = undefined;
    var scratch: [192]u64 = undefined;
    var cells: [96]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    for (0..2) |ok| for (0..256) |x| {
        mem.reset();
        const hex = ok != 0 and x == 'x';
        const expected: u64 = if (hex) 11667 else if (ok != 0 and x == 'b') 20266 else 31065;
        try testing.expectEqual(expected, try graph.execute(&.{ ok, x, if (hex) 2 else 4 }, &frames, &scratch, .{ .blocks = 64 }, &mem));
    };
    mem.reset();
    try testing.expectError(error.OutOfBounds, graph.execute(&.{ 1, 'x', 4 }, &frames, &scratch, .{ .blocks = 64 }, &mem));
}

test "boolean switch results preserve range endpoints and select only one value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\extern fn check(x: u8) u8;
        \\export fn classify(x: u8) bool {
        \\    const upper = switch (x) { 'A'...'Z' => true, else => false };
        \\    return switch (x) {
        \\        0, 255 => check(x) != 0,
        \\        '0'...'9' => x != '5',
        \\        else => upper,
        \\    };
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const replay = try f.prepareReplay();
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    for (0..256) |n| {
        const x: u8 = @intCast(n);
        const expected = std.ascii.isUpper(x) or (std.ascii.isDigit(x) and x != '5') or x == 255;
        const calls = [_]ir.Call{.{ .arguments = &.{x}, .result = @intFromBool(x == 255) }};
        const count: usize = @intFromBool(x == 0 or x == 255);
        try testing.expectEqual(@intFromBool(expected), try replay.execute(&.{x}, calls[0..count], scratch, 32));
    }
}

test "switch error fallback skips checked arms and the continuation" {
    const source =
        \\fn digit(c: u8, base: u8) !u8 {
        \\    const v = switch (c) {
        \\        '0'...'9' => c - '0',
        \\        'A'...'Z' => c - 'A' + 10,
        \\        'a'...'z' => c - 'a' + 10,
        \\        else => return error.InvalidCharacter,
        \\    };
        \\    if (c == 0) unreachable;
        \\    if (v >= base) return error.InvalidCharacter;
        \\    return v;
        \\}
        \\export fn read(c: u8, base: u8) u8 { return digit(c, base) catch 255; }
        \\export fn answer() u8 {
        \\    const ok = comptime read('F', 16);
        \\    const bad = comptime read(0, 16);
        \\    if (bad != 255 or read(0, 10) != 255) return 1;
        \\    return ok + read('9', 10) + read('i', 36);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(source, "answer");
    var frames: [4]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [4]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "read", &mem);
    for (0..256) |c| for ([_]u8{ 10, 16, 36 }) |base| {
        const expected = std.fmt.charToDigit(@intCast(c), base) catch 255;
        try testing.expectEqual(expected, try graph.execute(&.{ c, base }, &frames, &scratch, .{ .blocks = 32 }, &mem));
    };
    try s.generate();
    const image = try s.finish();
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "sparse enum arms read tuple elements inside a type info capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\const Mode = enum(u8) { a = 3, b = 17, c = 209 };
        \\fn score(comptime T: type, xs: anytype) u16 {
        \\    const key: Mode = @fromBackingInt(xs[0]);
        \\    return switch (@typeInfo(T)) {
        \\        .int => |info| switch (key) {
        \\            Mode.a => info.bits,
        \\            .b, .c => info.bits + xs[1],
        \\        },
        \\        else => @compileError("unused"),
        \\    };
        \\}
        \\fn check(x: u8) u16 { return score(i16, .{ x, 7 }); }
        \\export fn answer() u16 { return check(3) + check(17) + check(209); }
    , "answer");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 62 });
}

test "selected integer captures follow imported type edits and leave other arms lazy" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const T = @import("types.zig").Number;
        \\fn score(comptime U: type) u16 {
        \\    const width = switch (@typeInfo(U)) {
        \\        .int => |info| info.bits,
        \\        .bool => 3,
        \\        else => @compileError("inactive"),
        \\    };
        \\    return switch (@typeInfo(U)) {
        \\        .int => |info| switch (info.signedness) {
        \\            .signed => width + 1,
        \\            .unsigned => width,
        \\        },
        \\        .bool => width,
        \\        else => @compileError("inactive"),
        \\    };
        \\}
        \\export fn answer() u16 { return score(T); }
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ .{ "u8", 8 }, .{ "i8", 9 }, .{ "i32", 33 }, .{ "bool", 3 }, .{ "u8", 8 } }) |edit| {
        const files = [_]Session.Source{ root, .{ .path = "types.zig", .bytes = "pub const Number = " ++ edit[0] ++ ";" } };
        const image = try s.compileFiles(&files, "answer");
        defer testing.allocator.free(image);
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        const clean = try fresh.compileFiles(&files, "answer");
        defer testing.allocator.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
        if (tests.native) try tests.execute(image, .{ .exited = edit[1] });
    }
}

test "type info selects only the specialized expression or statement body" {
    const source =
        \\fn score(comptime T: type, x: u8) u8 {
        \\    return switch (@typeInfo(T)) {
        \\        .float, .int => x + 2,
        \\        .pointer => |p| @compileError(@tagName(p.size)),
        \\        else => x - 3,
        \\    };
        \\}
        \\fn same(comptime T: type, a: T, b: T) bool {
        \\    return switch (@typeInfo(T)) { .int, .bool => a == b, else => @compileError("bad") };
        \\}
        \\fn choose(comptime T: type, x: u8) u8 {
        \\    switch (@typeInfo(T)) {
        \\        .float, .bool => { if (x != 0) return x + 1; },
        \\        .int => return x - 1,
        \\        else => @compileError("bad"),
        \\    }
        \\    return 9;
        \\}
        \\export fn answer() u8 {
        \\    if (!same(i16, -2, -2)) return 1;
        \\    if (same(bool, false, true)) return 2;
        \\    if (choose(bool, 0) != 9) return 3;
        \\    if (choose(u32, 6) != 5) return 4;
        \\    return score(i8, 20) + score(bool, 12) + choose(bool, 10);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(source, "answer");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "type info leaves no runtime dispatch or calls from pruned arms" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn cold() u8 { @compileError("unreachable"); }
        \\fn pick(comptime T: type, x: u8) u8 {
        \\    const add = switch (@typeInfo(T)) { .bool => true, else => false };
        \\    switch (@typeInfo(T)) {
        \\        .int => return cold(),
        \\        else => return if (add) x + 3 else x - 1,
        \\    }
        \\}
        \\export fn answer() u8 { return pick(bool, 39); }
    , "answer");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var checked: usize = 0;
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "answer")) {
            const scratch = try arena.allocator().alloc(u64, job.input.values.len);
            try testing.expectEqual(42, try job.input.execute(&.{39}, &.{}, scratch, 1));
            checked += 1;
        }
        try testing.expect(try s.accept(try job.run()));
    }
    try testing.expectEqual(1, checked);
}

test "signed switch includes both endpoints and crosses zero without overflow" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\export fn pick(x: i8) u8 {
        \\    return switch (x) {
        \\        -128, -7...3, 90...94 => 5,
        \\        127 => 13,
        \\        -127...-90 => 19,
        \\        else => 2,
        \\    };
        \\}
        \\export fn answer() u8 { return pick(-128) + pick(-90) + pick(3) + pick(127) + pick(95); }
    , "answer");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    for (0..256) |bits| {
        const x: i8 = @bitCast(@as(u8, @intCast(bits)));
        const expected: u8 = switch (x) {
            -128, -7...3, 90...94 => 5,
            127 => 13,
            -127...-90 => 19,
            else => 2,
        };
        try testing.expectEqual(expected, try job.input.execute(&.{bits}, &.{}, scratch, 32));
    }
    try testing.expect(try s.accept(try job.run()));
    try s.generate();
    const image = try s.finish();
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 44 });
}

test "const switch evaluates the operand once before the selected call and reuses the join" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn key(x: u8) u8 { return x +% 1; }
        \\fn divide(x: u8) u8 { return 100 / x; }
        \\export fn pick(x: u8) u8 {
        \\    const y = switch (key(x)) { 1, 3 => 7, 128...255 => x, else => divide(x) };
        \\    const alias = y;
        \\    return alias +% y;
        \\}
        \\export fn answer() u8 { return pick(0) +% pick(5) +% pick(128); }
    , "answer");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    for (0..256) |bits| {
        const x: u8 = @intCast(bits);
        const key = x +% 1;
        const y: u8 = switch (key) {
            1, 3 => 7,
            128...255 => x,
            else => 100 / x,
        };
        const calls = [_]ir.Call{ .{ .arguments = &.{x}, .result = key }, .{ .arguments = &.{x}, .result = y } };
        const count: usize = if (x == 0 or x == 2 or (x >= 127 and x < 255)) 1 else 2;
        try testing.expectEqual(y +% y, try job.input.execute(&.{x}, calls[0..count], scratch, 32));
    }
    try testing.expect(try s.accept(try job.run()));
    try s.generate();
    const image = try s.finish();
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 54 });
}

test "undefined peers keep calls on their own edges and preserve signed values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn note(calls: *u8, tag: u8, x: i32) i32 { calls.* = calls.* * 10 + tag; return x; }
        \\fn run(k: u8, x: i32) u8 {
        \\    var calls: u8 = 0;
        \\    const a = if (k == 0) note(&calls, 1, x) else undefined;
        \\    const b = if (k == 0) undefined else note(&calls, 2, x + 1);
        \\    const c = switch (k) { 0 => note(&calls, 3, x + 2), else => undefined };
        \\    const d = switch (k) { 0 => undefined, else => note(&calls, 4, x + 3) };
        \\    if (k == 0) {
        \\        if (a != x or c != x + 2) return 100;
        \\    } else {
        \\        if (b != x + 1 or d != x + 3) return 101;
        \\    }
        \\    return calls;
        \\}
        \\export fn answer() u8 {
        \\    if (run(0, -1234) != 13) return 1;
        \\    return run(1, 5678);
        \\}
    ;
    const image = try s.compile(source, "answer");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "answer", 24, image);
    if (tests.native) try tests.execute(image, .{ .exited = 24 });
}

test "undefined peers take the scalar width from a later switch arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(k: u8, x: f64, ok: bool) u8 {
        \\    const a = switch (k) { 0 => undefined, 1 => x, else => undefined };
        \\    const b = switch (k) { 0 => undefined, else => x };
        \\    const c = if (k == 0) undefined else ok;
        \\    if (a != -1.25 or b != -1.25) return 1;
        \\    if (!c) return 2;
        \\    return 42;
        \\}
        \\export fn answer() u8 { return run(1, -1.25, true); }
    , "answer", 42);
}

test "undefined peers cannot turn a runtime join into a constant" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        "if (k == 0) @as(u16, 7) else undefined",
        "if (k == 0) undefined else @as(u16, 7)",
        "switch (k) { 0 => @as(u16, 7), else => undefined }",
        "switch (k) { 0 => undefined, else => @as(u16, 7) }",
    }) |expr| {
        try testing.expectError(error.NarrowingReturn, s.begin("fn run(k: u8) u8 { const v = " ++ expr ++ "; return v; } export fn answer() u8 { return run(0); }", "answer"));
    }
}

test "wide switches preserve signed peers, typed locals and constant selection" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn classify(x: i64, a: i8) i16 {
        \\    const y = switch (x) {
        \\        -9223372036854775808...1 => a,
        \\        2 => -300,
        \\        else => @as(i16, 17),
        \\    };
        \\    return y;
        \\}
        \\fn high(x: u64) u8 {
        \\    const y: u8 = switch (x) { 9223372036854775808...18446744073709551615 => 42, else => 7 };
        \\    return y;
        \\}
        \\export fn answer() u8 {
        \\    if (classify(-9223372036854775808, -7) != -7) return 1;
        \\    if (classify(1, -5) != -5) return 2;
        \\    if (classify(2, 4) != -300) return 3;
        \\    if (high(0) != 7) return 4;
        \\    return switch (@as(u8, 9)) { 9 => high(18446744073709551615), else => 1 / 0 };
        \\}
    , "answer");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "exhaustive scalar switches capture the one evaluated operand" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn next(n: *u8) u3 { n.* += 1; return @truncate(n.*); }
        \\fn invert(b: bool) bool { return switch (b) { true => false, false => |v| !v }; }
        \\fn signed(x: i3) i8 { return switch (x) { -1...1 => |v| v, -4...-2, 2...3 => |v| v +% 1 }; }
        \\fn high(x: u8) u8 {
        \\    return switch (x) {
        \\        1 => |v| if (v == 1) v else @compileError("not one"),
        \\        inline 254...255 => |v| v - 250,
        \\        else => |v| v + 1,
        \\    };
        \\}
        \\export fn answer() u8 {
        \\    var n: u8 = 0;
        \\    const x: u8 = switch (next(&n)) { 4...7 => 0, 0, 1...3 => |v| v };
        \\    if (n != 1 or x != 1) return 1;
        \\    if (!invert(false) or invert(true)) return 2;
        \\    if (signed(-4) != -3 or signed(-1) != -1 or signed(3) != -4) return 3;
        \\    if (high(254) != 4 or high(255) != 5 or high(1) != 1 or high(2) != 3) return 4;
        \\    var z: u0 = undefined;
        \\    _ = &z;
        \\    return switch (z) { 0 => 42 };
        \\}
    , "answer");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "grouped captures bind a payload and tag while else keeps the union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn answer() u8 {
        \\    const U = union(enum) { a: u8, b: u8, c: u16 };
        \\    const S = struct {
        \\        fn read(u: U) u8 {
        \\            switch (u) {
        \\                .a, .b => |v, t| return if (t == .b) v else 0,
        \\                else => |x, t| return if (t == .c) @intCast(x.c) else 0,
        \\            }
        \\        }
        \\    };
        \\    return S.read(.{ .b = 29 }) + S.read(.{ .c = 13 });
        \\}
    , "answer", 42);
}

test "grouped runtime captures widen only the active payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn answer() u8 {
        \\    const U = union(enum) { a: u32, b: u64 };
        \\    var u: U = undefined;
        \\    u = .{ .b = 0xFFFF_FFFF_0000_0000 };
        \\    var n: u32 = 42;
        \\    _ = &n;
        \\    u = .{ .a = n };
        \\    const v = switch (u) { .b, .a => |x| x };
        \\    if (@TypeOf(v) != u64) return 1;
        \\    return if (v == 42) 42 else 2;
        \\}
    , "answer", 42);
}

test "range capture indexes a mutable slice of narrow integers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn put(b: []u3, i: u3) void {
        \\    switch (i) {
        \\        0...3 => unreachable,
        \\        4...7 => |j| b[j] = i,
        \\    }
        \\}
        \\export fn answer() u8 {
        \\    var buf: [8]u3 = @splat(0);
        \\    put(&buf, 6);
        \\    return buf[6];
        \\}
    , "answer", 6);
}

test "grouped pointer captures borrow the method receiver across integer peers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn answer() u8 {
        \\    const U = union(enum) {
        \\        a: c_int, b: i32,
        \\        fn ptr(u: *@This()) *c_int {
        \\            switch (u.*) { .a, .b => |*v| return v }
        \\        }
        \\    };
        \\    var a: U = .{ .a = 100 };
        \\    var b: U = .{ .b = 200 };
        \\    a.ptr().* = 11;
        \\    b.ptr().* = 31;
        \\    return @intCast(a.a + b.b);
        \\}
    , "answer", 42);
}

test "inline else compares matching error union fields by tag and payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn equal(a: anytype, b: @TypeOf(a)) bool {
        \\    switch (@typeInfo(@TypeOf(a))) {
        \\        .@"union" => |info| {
        \\            const Tag = info.tag_type.?;
        \\            if (@as(Tag, a) != @as(Tag, b)) return false;
        \\            return switch (a) {
        \\                inline else => |v, tag| return equal(v, @field(b, @tagName(tag))),
        \\            };
        \\        },
        \\        .error_union => {
        \\            if (a) |x| {
        \\                if (b) |y| return equal(x, y) else |_| return false;
        \\            } else |e| {
        \\                if (b) |_| return false else |f| return e == f;
        \\            }
        \\        },
        \\        else => return a == b,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const U = union(enum) { ready: bool, done: error{Canceled,Closed}!void, count: error{Bad}!u8 };
        \\    return Check(U).run();
        \\}
        \\fn Check(U: type) type { return struct { fn run() u8 {
        \\    var items: [6]U = undefined;
        \\    items[0] = .{ .ready = true };
        \\    items[1] = .{ .done = {} };
        \\    items[2] = .{ .done = error.Canceled };
        \\    items[3] = .{ .done = error.Closed };
        \\    items[4] = .{ .count = 7 };
        \\    items[5] = .{ .count = 9 };
        \\    for (0..items.len - 1) |i| {
    ;
    const end = " } return 42; } }; }";
    try tests.checkSource(&s, source ++ "if (!equal(items[i], items[i])) return 1;" ++ end, "start", 42);
    try tests.checkSource(&s, source ++ "if (equal(items[i], items[i + 1])) return 2;" ++ end, "start", 42);
}

test "generic union peers snapshot writes through either grouped pointer capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\inline fn diff(a: anytype, b: anytype) i32 {
        \\    return compare(@TypeOf(a, b), a, b);
        \\}
        \\fn compare(comptime T: type, a: T, b: T) i32 {
        \\    switch (@typeInfo(T)) {
        \\        .@"union" => |u| if (u.backing_integer) |_| {
        \\            return -1;
        \\        } else switch (u.layout) {
        \\            .auto => switch (a) {
        \\                inline else => |n, tag| return n - @field(b, @tagName(tag)),
        \\            },
        \\            else => return -2,
        \\        },
        \\        else => return -3,
        \\    }
        \\}
        \\export fn answer() i32 {
        \\    const U = union(enum) {
        \\        a: c_int, b: i32,
        \\        fn ptr(u: *@This()) *c_int {
        \\            switch (u.*) { .b, .a => |*v| return v }
        \\        }
        \\    };
    ;
    try tests.checkSource(&s, prefix ++
        \\    var a: U = .{ .a = 7 };
        \\    var b: U = .{ .b = 8 };
        \\    a.ptr().* = -9;
        \\    b.ptr().* = 28;
        \\    return diff(U{ .a = 2 }, a) + diff(U{ .b = 59 }, b);
        \\}
    , "answer", 42);
    try testing.expectError(error.InactiveUnionField, s.begin(prefix ++ "return diff(U{ .a = 2 }, U{ .b = 3 }); }", "answer"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const V = union(enum) { a: c_int, b: i32 }; return diff(U{ .a = 2 }, V{ .a = 3 }); }", "answer"));
}

test "inline switch captures the tag of a record field passed to a generic function" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { raw: []const u8, encoded: []const u8 };
        \\const R = struct { x: U };
        \\fn compare(a: anytype, b: anytype) !void {
        \\    switch (a) {
        \\        inline else => |payload, tag| {
        \\            const other = @field(b, @tagName(tag));
        \\            if (payload.len != other.len) return error.Payload;
        \\        },
        \\    }
        \\}
        \\fn run(a: R, b: R) !void { try compare(a.x, b.x); }
        \\export fn start() u8 {
        \\    run(.{ .x = .{ .raw = "ab" } }, .{ .x = .{ .raw = "cd" } }) catch return 1;
        \\    run(.{ .x = .{ .encoded = "x" } }, .{ .x = .{ .encoded = "yz" } }) catch return 42;
        \\    return 2;
        \\}
    , "start", 42);
}

test "an imported tag comparison can return before the peer payload read" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const U = union(enum) { n: u8, empty };
        \\const compare = @import("compare.zig").compare;
        \\export fn start() u8 {
        \\    const a = U{ .n = 3 };
        \\    compare(a, U.empty) catch |e| {
        \\        if (e != error.Tag) return 1;
        \\        compare(U{ .empty = {} }, a) catch |r| {
        \\            if (r != error.Tag) return 2;
        \\            return 42;
        \\        };
        \\    };
        \\    return 3;
        \\}
    ;
    const lib =
        \\pub inline fn compare(a: anytype, b: anytype) !void {
        \\    return inner(@TypeOf(a, b), a, b);
        \\}
        \\fn inner(comptime T: type, a: T, b: T) !void {
        \\    const Tag = @typeInfo(T).@"union".tag_type.?;
        \\    try check(@as(Tag, a) == @as(Tag, b));
        \\    switch (a) {
        \\        inline else => |payload, tag| {
        \\            const other = @field(b, @tagName(tag));
        \\            if (payload != other) return error.Payload;
        \\        },
        \\    }
        \\}
        \\fn check(ok: bool) !void { if (!ok) return error.Tag; }
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "compare.zig", .bytes = lib } }, "start", 42);
}

test "a conditional tagged return checks only the selected switch payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Item = struct { n: u8 };
        \\const Input = union(enum) { a: Item, b: Item };
        \\const Output = union(enum) { none, left: Item, right: Item };
        \\fn choose(x: Input, skip: bool, right: bool) Output {
        \\    return if (skip) .none else switch (right) {
        \\        false => .{ .left = x.a },
        \\        true => .{ .right = x.b },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const a = Input{ .a = .{ .n = 13 } };
        \\    const b = Input{ .b = .{ .n = 29 } };
        \\    if (choose(a, true, true) != .none) return 1;
        \\    return choose(a, false, false).left.n + choose(
    ;
    try tests.checkSource(&s, prefix ++ "b, false, true).right.n; }", "start", 42);
    try tests.checkSource(&s, prefix ++ "b, false, false).left.n; }", "start", error.ReachedUnreachable);
}

test "a guarded inactive parameter read traps only when reached" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const U = union(enum) { n: u8, empty };
        \\fn wrong(x: U, skip: bool) u8 {
        \\    if (skip) return 42;
    ;
    const call = "return x.n; } export fn start() u8 { return wrong(U{ .empty = {} }, ";
    try tests.checkSource(&s, prefix ++ call ++ "true); }", "start", 42);
    try tests.checkSource(&s, prefix ++ call ++ "false); }", "start", error.ReachedUnreachable);
    try testing.expectError(error.InactiveUnionField, s.begin(prefix ++
        \\    _ = x;
        \\    const z = U{ .empty = {} };
        \\    return z.n;
        \\}
        \\export fn start() u8 { return wrong(U{ .empty = {} }, false); }
    , "start"));
}

test "short circuit guards a reflected union slice address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const U = union(enum) { text: []const u8, empty };
        \\fn read(x: U, take: bool) u8 {
        \\    const b = take and @field(x, "text").len == 0;
        \\    return if (b) 1 else 42;
        \\}
        \\export fn start() u8 { return read(
    ;
    try tests.checkSource(&s, prefix ++ ".empty, false); }", "start", 42);
    try tests.checkSource(&s, prefix ++ ".empty, true); }", "start", error.ReachedUnreachable);
    try tests.checkSource(&s, prefix ++ ".{ .text = \"\" }, true); }", "start", 1);
    const arm =
        \\const U = union(enum) { text: []const u8, empty };
        \\fn read(x: U, take: bool) u8 {
        \\    return if (take) @intCast(@field(x, "text").len) else 42;
        \\}
        \\export fn start() u8 { return read(.empty,
    ;
    try tests.checkSource(&s, arm ++ "false); }", "start", 42);
    try tests.checkSource(&s, arm ++ "true); }", "start", error.ReachedUnreachable);
}

test "a nested record retains the enum type of its union array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Node = struct { const Index = enum(u16) { a = 4, b = 42 }; };
        \\const Other = enum(u16) { a = 4, b = 42 };
        \\const It = union(enum) { list: [3]Node.Index, done };
        \\const Walker = struct {
        \\    const Stack = struct { it: It };
        \\    fn init() u8 {
        \\        const stack = Stack{ .it = .{ .list =
    ;
    const suffix =
        \\{ .a, .b, .a } } };
        \\        return @intCast(@intFromEnum(stack.it.list[1]));
        \\    }
        \\};
        \\export fn start() u8 { return Walker.init(); }
    ;
    try tests.checkSource(&s, prefix ++ "." ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "[3]Other" ++ suffix, "start"));
}

test "grouped captures widen only the active bytes after a generic union fill" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Bytes(comptime P: type) type {
        \\    const ptr = @typeInfo(P).pointer;
        \\    const size = @sizeOf(ptr.child);
        \\    return @Pointer(.one, ptr.attrs, [size]u8, null);
        \\}
        \\fn bytes(p: anytype) Bytes(@TypeOf(p)) { return @ptrCast(@alignCast(p)); }
        \\export fn answer() u64 {
        \\    const U = union(enum) { small: u16, large: u64 };
    ;
    try tests.checkSource(&s, prefix ++
        \\    var v: U = undefined;
        \\    const p = &v;
        \\    @memset(bytes(p), 0xa5);
        \\    if (bytes(&v).len != 16 or bytes(&v)[15] != 0xa5) return 0;
        \\    var n: u16 = 0x8001;
        \\    _ = &n;
        \\    v = .{ .small = n };
        \\    const a = switch (v) { .large, .small => |x| x };
        \\    v = .{ .large = 0x100000008 };
        \\    const b = switch (v) { .small, .large => |x| x };
        \\    return a + b;
        \\}
    , "answer", 0x100008009);
    const read_only = prefix ++ "const v: U = .{ .small = 1 }; ";
    try tests.checkSource(&s, read_only ++ "return bytes(&v).len; }", "answer", 16);
    try testing.expectError(error.UnsupportedBody, s.begin(read_only ++ "@memset(bytes(&v), 0); return v.small; }", "answer"));
}

test "inline union captures preserve the selected payload, tag and address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn answer() u8 {
        \\    const Tag = enum(u8) { a = 90, b = 3 };
        \\    const U = union(Tag) { a: u16, b: u8 };
        \\    const x = U{ .b = 39 };
        \\    const One = union(enum) { n: u8 };
        \\    var y: One = undefined;
        \\    switch (y) {
        \\        inline else => |*p, tag| {
        \\            if (tag != .n) return 1;
        \\            p.* = 3;
        \\        },
        \\    }
        \\    switch (x) {
        \\        inline .a, .b => |v, tag| {
        \\            if (@TypeOf(v) != u8 or @backingInt(tag) != y.n) return 2;
        \\            return v + y.n;
        \\        },
        \\    }
        \\}
    , "answer", 42);
}

test "ordinary enum captures keep the enum and only single labels specialize" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u8) { a = 90, b = 3, c = 47, d = 1 };
        \\fn pick(x: E) u8 {
        \\    switch (x) {
        \\        .a => |v| comptime if (v != .a) @compileError("wrong tag"),
        \\        else => {},
        \\    }
        \\    return switch (x) {
        \\        .b, .d => |v| @backingInt(v) + 10,
        \\        else => |v| @backingInt(v),
        \\    };
        \\}
        \\export fn answer() u8 {
        \\    if (pick(.a) != 90 or pick(.b) != 13 or pick(.c) != 47 or pick(.d) != 11) return 1;
        \\    return 42;
        \\}
    , "answer", 42);
}

test "inline named items of a nonexhaustive enum specialize independently of unnamed tags" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const E = enum(u8) { a = 19, b = 3, c = 71, _ };
        \\fn score(comptime tag: E) u8 { return @backingInt(tag) + 1; }
        \\fn pick(x: E) u8 {
        \\    var n: u8 = 0;
        \\    switch (x) {
        \\        inline .a, .b => |tag| { n = score(tag); },
        \\        else => return 9,
        \\    }
        \\    return n;
        \\}
        \\fn split(x: E) u8 {
        \\    return switch (x) { _ => 7, inline .b, .a => |tag| score(tag), else => 5 };
        \\}
        \\export fn answer() u8 {
        \\    if (pick(.a) != 20 or pick(.b) != 4 or pick(.c) != 9 or pick(@enumFromInt(8)) != 9) return 1;
        \\    if (split(.a) != 20 or split(.b) != 4 or split(.c) != 5 or split(@enumFromInt(8)) != 7) return 2;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, source, "answer", 42);
}

test "inline else captures sparse enum tags and the signed gaps at runtime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const E = enum(u8) { a = 90, b = 3, c = 47, d = 1 };
        \\fn pick(x: E) u8 {
        \\    switch (x) {
        \\        .b, .d => {},
        \\        inline else => |v| comptime if (@backingInt(v) < 47) @compileError("unexpected"),
        \\    }
        \\    return switch (x) {
        \\        inline .b, .d => |v| @backingInt(v) + 10,
        \\        inline else => |v| @backingInt(v),
        \\    };
        \\}
        \\fn gap(x: i3) i8 { return switch (x) { -3...-1, 1...2 => 7, inline else => |v| v }; }
        \\export fn answer() u8 {
        \\    if (pick(.a) != 90 or pick(.b) != 13 or pick(.c) != 47 or pick(.d) != 11) return 1;
        \\    if (gap(-4) != -4 or gap(-3) != 7 or gap(0) != 0 or gap(3) != 3) return 2;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, source, "answer", 42);
    var bad = source.*;
    bad[std.mem.find(u8, source, "< 47").? + 3] = '8';
    try testing.expectError(error.ComptimeError, s.compile(&bad, "answer"));
}

test "switch folds named and computed items and checks both range endpoints" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const yes = true;
        \\fn pick(x: usize) u8 {
        \\    const offset = 2;
        \\    return switch (x) {
        \\        @sizeOf(struct {}) => 1,
        \\        @intCast(base + offset)...2 * 4 => 2,
        \\        else => 3,
        \\    };
        \\}
        \\fn score(b: bool) u8 { return switch (b) { yes => 10, false => 20 }; }
        \\export fn start() u8 {
        \\    return score(pick(0) == 1) + pick(4) + pick(5) * 2 + pick(8) * 4 + pick(9) * 8;
        \\}
    ;
    try tests.checkSource(&s, "const base = 3;" ++ source, "start", 49);
    try tests.checkSource(&s, "const base = 4;" ++ source, "start", 51);
    const prefix = "const f = 4.0; fn pick(x: u8) u8 { return switch (x) { ";
    const suffix = " => 1, else => 0 }; } export fn start() u8 { return pick(4); }";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@intCast(f)" ++ suffix, "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "x + 1" ++ suffix, "start"));
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "1...255 + 1" ++ suffix, "start"));
}

test "integer switch labels fold enum backing values and bit casts before range checks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn pick(x: usize) u8 {
        \\    return switch (x) {
        \\        0, @as(usize, @bitCast(-@as(isize, @backingInt(E.bad)))) => 3,
        \\        else => 7,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    return pick(0) + 2 * pick(18446744073709551594) + 4 * pick(18446744073709551593) + 8 * pick(22);
        \\}
    ;
    try tests.checkSource(&s, "const E = enum(u16) { bad = 22 };" ++ source, "start", 93);
    try tests.checkSource(&s, "const E = enum(u16) { bad = 23 };" ++ source, "start", 85);
    const prefix = "const E = enum(i16) { low = -128, high = 127, below = -129, above = 128 }; fn pick(x: i8) u8 { return switch (x) { ";
    const suffix = " => 1, else => 0 }; } export fn start() u8 { return pick(-128) + 2 * pick(127) + 4 * pick(0); }";
    try tests.checkSource(&s, prefix ++ "@backingInt(E.low), @backingInt(E.high)" ++ suffix, "start", 3);
    try tests.checkSource(&s, prefix ++ "@bitCast(@as(u8, 128))" ++ suffix, "start", 1);
    try testing.expectError(error.InvalidBitCast, s.begin(prefix ++ "@bitCast(@as(u16, 128))" ++ suffix, "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "@bitCast(x)" ++ suffix, "start"));
    inline for (.{ "@backingInt(E.below)", "1...@backingInt(E.above)" }) |label| {
        try testing.expectError(error.OutOfRange, s.begin(prefix ++ label ++ suffix, "start"));
    }
    const overlap = prefix ++ "-128...-1, @backingInt(E.low)" ++ suffix;
    try testing.expectError(error.DuplicateSwitchValue, s.begin(overlap, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("duplicate switch value '-128'", d.reason.lowering);
    try testing.expectEqualStrings("-128...-1", overlap[d.span.start..d.span.end]);
    try testing.expectEqual(1, d.notes.len);
    const previous = d.notes[0].span;
    try testing.expectEqualStrings("@backingInt(E.low)", overlap[previous.start..previous.end]);
}

test "unnamed enum items match their bits without covering missing named tags" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const E = enum(u8) { a = 3, b = 7, _, const alias: @This() = .a; };
        \\fn pick(x: E) u8 { return switch (x) {
    ;
    const tail =
        \\}; }
        \\export fn start() u8 {
        \\    return pick(.a) + pick(.b) * 2 + pick(@fromBackingInt(5)) * 4 + pick(@fromBackingInt(6)) * 8;
        \\}
    ;
    try tests.checkSource(&s, head ++
        \\    .alias => 1,
        \\    inline else => |tag| @backingInt(tag) - 5,
        \\    @as(E, @fromBackingInt(@intCast(5))) => 3,
        \\    _ => 4,
    ++ tail, "start", 49);
    try tests.checkSource(&s, head ++ ".a => 1, else => |tag| @backingInt(tag)" ++ tail, "start", 83);
    try tests.checkSource(&s, head ++ ".a => 1, .b => 2, @fromBackingInt(@intCast(5)) => 3, _ => 4" ++ tail, "start", 49);
    try testing.expectError(error.MissingSwitchCase, s.begin(head ++ ".a => 1, @fromBackingInt(5) => 3, _ => 4" ++ tail, "start"));
    try testing.expectEqual(2, s.diagnostic.?.notes.len);
    try testing.expectEqualStrings("unhandled enumeration value: 'b'", s.diagnostic.?.notes[0].message);
    try testing.expectError(error.DuplicateSwitchValue, s.begin(head ++ ".a => 1, @fromBackingInt(3) => 2, else => 4" ++ tail, "start"));
    try testing.expectError(error.DuplicateSwitchValue, s.begin(head ++ ".a => 1, .alias => 2, else => 4" ++ tail, "start"));
    try testing.expectEqualStrings("duplicate switch value '.a'", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("enum declared here", s.diagnostic.?.notes[1].message);
    try testing.expectError(error.TypeMismatch, s.begin("const F = enum(u8) { a = 3, _ };" ++ head ++ "F.a => 1, else => 4" ++ tail, "start"));
}

test "type switches partition aliases by identity even after selecting a primitive" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const A = struct { field: u8 };
        \\const B = struct { field: u8 };
        \\const Alias =
    ;
    const tail =
        \\;
        \\fn pick(comptime T: type) u8 {
        \\    return switch (T) { u32 => 42, A => 1, u64, Alias => 2, else => 3 };
        \\}
        \\export fn start() u8 { return pick(u32); }
    ;
    try tests.checkSource(&s, head ++ " B" ++ tail, "start", 42);
    const duplicate = head ++ " A" ++ tail;
    try testing.expectError(error.DuplicateSwitchValue, s.begin(duplicate, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("Alias", duplicate[d.span.start..d.span.end]);
    try testing.expectEqual(2, d.notes.len);
    const previous = d.notes[0].span;
    try testing.expectEqualStrings("A", duplicate[previous.start..previous.end]);
    try testing.expectEqualStrings("struct declared here", d.notes[1].message);
}

test "switch capture diagnostics use the declared operand even before loading it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("obj.zig", null);
    const source =
        \\const Kind = enum(u8) { red, green, _ };
        \\const e: error{Closed,Busy} = error.Busy;
        \\export fn a(k: Kind) void { switch (k) { .red => |_, tag| _ = tag, else => {} } }
        \\export fn b() void { switch (e) { error.Busy => |*v| _ = v, else => {} } }
        \\export fn c() void { var k: Kind = undefined; _ = &k; switch (k) { inline else => {} } }
    ;
    try testing.expectError(error.TypeMismatch, s.supply(source));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("cannot capture tag of non-union type 'obj.Kind'", d.reason.lowering);
    try testing.expectEqualStrings("tag", source[d.span.start..d.span.end]);
    try testing.expectEqualStrings("enum declared here", d.notes[0].message);
    try testing.expectEqualStrings("error set cannot be captured by reference", s.diagnosticAt(1).?.reason.lowering);
    try testing.expectEqualStrings("cannot enumerate values of type 'obj.Kind' for 'inline else'", s.diagnosticAt(2).?.reason.lowering);
}

test "switch capture diagnostics check value peers before pointer peers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() void {
        \\    const U = union(enum) { small: u8, large: u16, address: *u8 };
        \\    var u: U = undefined;
        \\    switch ((&u).*) { .small,
    ;
    const tail = " => |*ptr| _ = ptr, else => {} } }";
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(head ++ " .address" ++ tail));
    try testing.expectEqualStrings("capture group with incompatible types", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("incompatible types: 'u8' and '*u8'", s.diagnostic.?.notes[0].message);
    try testing.expectEqual(3, s.diagnostic.?.notes.len);
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(head ++ " .large" ++ tail));
    try testing.expectEqualStrings("incompatible types: '*u8' and '*u16'", s.diagnostic.?.notes[0].message);
    try testing.expectEqualStrings("this coercion is only possible when capturing by value", s.diagnostic.?.notes[3].message);
    try tests.checkSource(&s,
        \\export fn answer() u8 {
        \\    const U = union(enum) { small: u8, large: u16 };
        \\    var u: U = .{ .small = 42 };
        \\    _ = &u;
        \\    return switch (u) { inline .small, .large => |v, tag| if (tag == .small) v else @intCast(v) };
        \\}
    , "answer", 42);
}

test "object diagnostics retain independent switch failures in demand order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.MissingSwitchCase, s.supply(
        \\comptime { const x = switch (true) { true => false }; _ = x; }
        \\comptime { const y = switch (true) { true => false, true => true, else => false }; _ = y; }
    ));
    try testing.expectEqualStrings("switch must handle all possibilities", s.diagnosticAt(0).?.reason.lowering);
    try testing.expectEqualStrings("duplicate switch value 'true'", s.diagnosticAt(1).?.reason.lowering);
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.DuplicateSwitchValue, s.supply(
        \\const E = enum { first, second };
        \\fn a(x: E) void { switch (x) { .first => {} } }
        \\fn b(x: E) void { switch (x) { .second => {}, .second => {}, else => {} } }
        \\export fn start() usize { return @sizeOf(@TypeOf(&b)) + @sizeOf(@TypeOf(&a)); }
    ));
    try testing.expectEqualStrings("duplicate switch value '.second'", s.diagnosticAt(0).?.reason.lowering);
    try testing.expectEqualStrings("unhandled enumeration value: 'second'", s.diagnosticAt(1).?.notes[0].message);
    try testing.expect(s.diagnosticAt(2) == null);
}

test "switch coverage precedes statement arm validation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const E = enum { a, b, c }; fn f(e: E) void { switch (e) { ";
    const tail = " } } export fn pick() u8 { f(.a); return 11; }";
    try testing.expectError(error.MissingSwitchCase, s.begin(head ++ "E.a => 1, E.c => 2," ++ tail, "pick"));
    try testing.expectEqualStrings("unhandled enumeration value: 'b'", s.diagnostic.?.notes[0].message);
    try testing.expectError(error.DuplicateSwitchValue, s.begin(head ++ "E.a => 1, E.a => 2, else => 3," ++ tail, "pick"));
    try testing.expectEqualStrings("duplicate switch value '.a'", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "E.a => 1, else => 3," ++ tail, "pick"));
    const invalid = head ++ "E.a => {}, .b, _ => {}," ++ tail;
    try testing.expectError(error.InvalidSwitchUnderscore, s.begin(invalid, "pick"));
    const under = s.diagnostic.?.notes[0].span;
    try testing.expectEqualStrings("_", invalid[under.start..under.end]);
    try tests.checkSource(&s, head ++ "E.a => {}, else => {}," ++ tail, "pick", 11);
    const boolean = "fn f(b: bool) void { switch (b) { ";
    const call = " } } export fn pick() u8 { f(false); return 4; }";
    try testing.expectError(error.MissingSwitchCase, s.begin(boolean ++ "false => 1," ++ call, "pick"));
    try testing.expectError(error.DuplicateSwitchValue, s.begin(boolean ++ "true, false => 1, false => 2," ++ call, "pick"));
    try testing.expectEqualStrings("duplicate switch value 'false'", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, boolean ++ "true, false => {}," ++ call, "pick", 4);
    const failure = "const E = error{A,B}; fn f(e: E!u8) void { if (e) |x| _ = x else |err| switch (err) { ";
    const invoke = " } } export fn pick() u8 { f(error.A); return 5; }";
    try testing.expectError(error.MissingSwitchCase, s.begin(failure ++ "error.A => 1," ++ invoke, "pick"));
    try testing.expectEqualStrings("unhandled error value: 'error.B'", s.diagnostic.?.notes[0].message);
    try testing.expectError(error.DuplicateSwitchValue, s.begin(failure ++ "error.A => 1, error.A => 2," ++ invoke, "pick"));
    try testing.expectEqualStrings("duplicate switch value 'error.A'", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, failure ++ "error.A => {}, error.B => {}," ++ invoke, "pick", 5);
}

test "switch notes use the imported enum's source and name" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const E = @import(\"api.zig\").E; export fn pick() u8 { return switch (E.b) { ";
    const tail = " }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ ".b => 3" ++ tail },
        .{ .path = "api.zig", .bytes = "pub const E = enum(u8) {\n a = 9,\n b = 2,\n c = 6,\n};" },
    };
    try testing.expectError(error.MissingSwitchCase, s.beginFiles(&files, "pick"));
    const notes = s.diagnostic.?.notes;
    try testing.expectEqual(3, notes.len);
    for (notes) |note| try testing.expectEqualStrings("api.zig", note.file.?);
    try testing.expectEqualStrings("unhandled enumeration value: 'a'", notes[0].message);
    try testing.expectEqualStrings("c = 6", files[1].bytes[notes[1].span.start..notes[1].span.end]);
    try testing.expectEqualStrings("enum 'api.E' declared here", notes[2].message);
    files[0].bytes = head ++ ".a, .c => 7, E.c => 2, else => 3" ++ tail;
    try testing.expectError(error.DuplicateSwitchValue, s.beginFiles(&files, "pick"));
    const duplicate = s.diagnostic.?;
    try testing.expectEqualStrings(".c", files[0].bytes[duplicate.span.start..duplicate.span.end]);
    try testing.expectEqualStrings("api.zig", duplicate.notes[1].file.?);
    files[0].bytes = head ++ ".a, .bad => 7, E.b => 2, else => 3" ++ tail;
    try testing.expectError(error.MissingMember, s.beginFiles(&files, "pick"));
    const unknown = s.diagnostic.?;
    try testing.expectEqualStrings("enum 'api.E' has no member named 'bad'", unknown.reason.lowering);
    try testing.expectEqualStrings(".bad", files[0].bytes[unknown.span.start..unknown.span.end]);
    try testing.expectEqualStrings("api.zig", unknown.notes[0].file.?);
    files[0].bytes = head ++ ".a, .c => 7, .b => 3" ++ tail;
    try tests.checkFiles(&s, &files, "pick", 3);
}

test "switch checks the full set of a known error and requires else for anyerror" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "const E = error{ A, B, C }; export fn pick() u8 { return switch (E.B) { ";
    const tail = " }; }";
    try testing.expectError(error.MissingSwitchCase, s.begin(head ++ "error.B => 1" ++ tail, "pick"));
    try testing.expectEqualStrings("unhandled error value: 'error.A'", s.diagnostic.?.notes[0].message);
    try testing.expectEqualStrings("unhandled error value: 'error.C'", s.diagnostic.?.notes[1].message);
    try testing.expectError(error.DuplicateSwitchValue, s.begin(head ++ "error.A, error.C => 9, error.A => 1, else => 0" ++ tail, "pick"));
    try testing.expectEqualStrings("duplicate switch value 'error.A'", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ ".B => 1, else => 0" ++ tail, "pick"));
    try testing.expectEqualStrings("expected type 'error{A,B,C}', found '@EnumLiteral()'", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, head ++ "error.A, error.C => 9, error.B => 1" ++ tail, "pick", 1);
    const open = "fn f(x: anyerror) u8 { return switch (x) { error.A => 2, error.C => 5, ";
    const calls = " }; } export fn pick() u8 { return f(error.A) + 2 * f(error.B) + 4 * f(error.C); }";
    try testing.expectError(error.MissingSwitchCase, s.begin(open ++ calls, "pick"));
    try testing.expectEqualStrings("else prong required when switching on type 'anyerror'", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, open ++ "else => 7" ++ calls, "pick", 36);
}

test "a tagged union literal checks every tag before selecting its active arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const E = enum { a, b };
        \\const U = union(E) { a: u8, b };
        \\export fn start() u8 { return switch (U{ .a = 2 }) { .a => 42,
    ;
    const tail = " }; }";
    try testing.expectError(error.MissingSwitchCase, s.begin(head ++ tail, "start"));
    try testing.expectEqualStrings("unhandled enumeration value: 'b'", s.diagnostic.?.notes[0].message);
    try testing.expectError(error.UnreachableElse, s.begin(head ++ ".b => 1, else => 2" ++ tail, "start"));
    try tests.checkSource(&s, head ++ ".b => 1" ++ tail, "start", 42);
}

test "switch checks every label before selecting a constant arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.MissingSwitchCase, s.compile("export fn answer() u8 { return switch (@as(u2, 0)) { 0...2 => 1 }; }", "answer"));
    try testing.expectError(error.OutOfRange, s.compile("export fn answer() u8 { return switch (@as(u2, 0)) { 0...2 => 1, 4 => 2 }; }", "answer"));
    try testing.expectError(error.ExpressionTooDeep, s.compile("export fn answer() u8 { return switch (@as(u64, 0)) { inline 0...18446744073709551615 => 1 }; }", "answer"));
    const prefix = "export fn answer() u8 { return switch (@as(i8, 1)) { 1 => 7, ";
    const suffix = " => 8, else => 9 }; }";
    inline for (.{ "1", "2, 2", "-3...1", "2...6, 6...9" }) |labels| {
        try testing.expectError(error.DuplicateSwitchValue, s.compile(prefix ++ labels ++ suffix, "answer"));
    }
    try testing.expectError(error.ReversedSwitchRange, s.compile(prefix ++ "9...2" ++ suffix, "answer"));
    try testing.expectEqualStrings("range start value is greater than the end value", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(prefix.len + 2, s.diagnostic.?.location.column);
    try testing.expectError(error.UnreachableElse, s.compile(prefix ++ "-128...0, 2...127" ++ suffix, "answer"));
    inline for (.{ "-129", "128", "2...128", "-129...-2" }) |labels| {
        try testing.expectError(error.OutOfRange, s.compile(prefix ++ labels ++ suffix, "answer"));
    }
}

test "explicit tagged union labels do not consume expression depth" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var labels: std.ArrayList(u8) = .empty;
    defer labels.deinit(testing.allocator);
    try labels.appendSlice(testing.allocator, "const U = union(enum) { x: u8, ");
    for (0..64) |n| try labels.print(testing.allocator, "v{d}, ", .{n});
    try labels.appendSlice(testing.allocator,
        \\};
        \\const R = struct { u: U };
        \\fn run(r: R) u8 {
        \\    var n: u8 = 0;
        \\    switch (r.u) {
        \\        .x => |x| n = x,
    );
    for (0..64) |n| try labels.print(testing.allocator, ".v{d}, ", .{n});
    try labels.appendSlice(testing.allocator,
        \\        => n = 1,
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return run(.{ .u = .{ .x = 41 } }) + run(.{ .u = .v63 }); }
    );
    const source = try labels.toOwnedSliceSentinel(testing.allocator, 0);
    defer testing.allocator.free(source);
    const image = try s.compile(source, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "switch label count does not consume expression depth" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var labels: std.ArrayList(u8) = .empty;
    defer labels.deinit(testing.allocator);
    try labels.appendSlice(testing.allocator, "fn pick(x: u8) u8 { return switch (x) { ");
    for (0..65) |n| try labels.print(testing.allocator, "{d}, ", .{n * 2});
    try labels.appendSlice(testing.allocator, "=> 7, else => 9 }; } export fn start() u8 { return pick(0); }");
    const source = try labels.toOwnedSliceSentinel(testing.allocator, 0);
    defer testing.allocator.free(source);
    try s.begin(source, "start");
    var mem = memory.Memory.init(&.{});
    const graph = try tests.prepareGraph(&s, s.state.building.units.keys()[1], &mem);
    var frames: [1]ir.Frame = undefined;
    var scratch: [1024]u64 = undefined;
    for ([_]u64{ 0, 124, 126, 128, 127, 130 }) |x| {
        const expected: u64 = if (x <= 128 and x % 2 == 0) 7 else 9;
        try testing.expectEqual(expected, try graph.execute(&.{x}, &frames, &scratch, .{ .blocks = 256 }, &mem));
    }
}
test "a discarded try in a selected prong runs before breaking with the capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = union(enum) { use: ?u64, skip: ?u64, read };
        \\const O = struct { v: V };
        \\fn take(n: *u8) !u64 { if (n.* == 0) return error.Empty; n.* -= 1; return 12; }
        \\fn check(o: O, n: *u8) !u8 {
        \\    const x = switch (o.v) {
        \\        .read => blk: { const a = try take(n); break :blk if (a == 0) null else a; },
        \\        .skip => |a| blk: { _ = try take(n); break :blk a; },
        \\        .use => |a| a,
        \\    };
        \\    return @intCast(x orelse 7);
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 2;
        \\    const a = check(.{ .v = .read }, &n) catch return 1;
        \\    const b = check(.{ .v = .{ .skip = null } }, &n) catch return 2;
        \\    const c = check(.{ .v = .{ .use = 23 } }, &n) catch return 3;
        \\    _ = check(.{ .v = .{ .skip = 1 } }, &n) catch return a + b + c;
        \\    return 0;
        \\}
    , "start", 42);
}

test "runtime switch initializes a local record on every live edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(x: u8) u8 {
        \\    const Pair = struct { a: u8, b: u8 };
        \\    const p: Pair = switch (x & 1) {
        \\        0 => .{ .a = 2, .b = 8 },
        \\        1 => .{ .a = 3, .b = 10 },
        \\        else => unreachable,
        \\    };
        \\    return p.a + p.b * 2;
        \\}
        \\export fn start() u8 { return run(0) + run(3) + 1; }
    , "start", 42);
}

test "a terminal switch can break its enclosing void label or return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum { first, second };
        \\fn run(x: E, skip: bool) u8 {
        \\    done: {
        \\        if (skip) break :done;
        \\        switch (x) {
        \\            .first => return 12,
        \\            .second => break :done,
        \\        }
        \\    }
        \\    return 15;
        \\}
        \\export fn start() u8 { return run(.first, false) + run(.second, false) + run(.first, true); }
    , "start", 42);
}

test "a switch break skips the enclosing arm's tail without returning" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const E = enum { live, skip, stop };
        \\fn run(x: E, enabled: bool) u8 {
        \\    var n: u8 = 5;
        \\    switch (enabled) {
        \\        true => done: {
        \\            switch (x) {
        \\                .live => {},
    ;
    const suffix =
        \\            }
        \\            n = 19;
        \\        },
        \\        false => {},
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    if (run(.live, true) != 19) return 1;
        \\    if (run(.skip, true) != 5) return 2;
        \\    if (run(.stop, true) != 13) return 3;
        \\    return run(.live, false);
        \\}
    ;
    inline for (.{ ".skip => break :done, else => return 13,", ".stop => return 13, else => break :done," }) |arms| {
        try tests.checkSource(&s, prefix ++ arms ++ suffix, "start", 5);
    }
}

test "optional field from a switch checks only the labeled prong" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Encoding = enum { chunked, none };
        \\const Options = struct { length: ?u64 };
        \\fn check(n: u64) !void { if (n != 14) return error.BadLength; }
        \\fn read(opts: Options) u8 { return @intCast(opts.length orelse 9); }
        \\fn run(enc: Encoding, n: u64) !u8 {
        \\    return read(.{ .length = switch (enc) {
        \\        .chunked => null,
        \\        .none => len: { try check(n); break :len 14; },
        \\    } });
        \\}
        \\export fn start() u8 {
        \\    if ((run(.chunked, 3) catch return 1) != 9) return 2;
        \\    if ((run(.none, 14) catch return 3) != 14) return 4;
        \\    _ = run(.none, 3) catch return 42;
        \\    return 5;
        \\}
    , "start", 42);
}

test "switch returns resolve tag literals in optional union fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Event = union(enum) { key: u32, begin, end };
        \\const Result = struct { event: ?Event, n: u8 };
        \\fn parse(x: u8) Result {
        \\    const key: u32 = switch (x) {
        \\        1 => return .{ .event = .begin, .n = x },
        \\        2 => return .{ .event = .end, .n = x },
        \\        else => x,
        \\    };
        \\    return .{ .event = .{ .key = key }, .n = x };
        \\}
        \\export fn start() u8 {
        \\    if (parse(1).event.? != .begin) return 1;
        \\    if (parse(2).event.? != .end) return 2;
        \\    return parse(39).n + parse(1).n + parse(2).n;
        \\}
    , "start", 42);
}

test "a switch initializes a tagged union field from a slice capture or a whole field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct {
        \\    name: []const u8,
        \\    kind: Kind,
        \\    const Kind = union(enum) { none, text: []const u8, other };
        \\};
        \\fn tail(v: []const u8) []const u8 { return v[1..]; }
        \\fn read(e: Entry) u8 {
        \\    const copy = Entry{ .name = e.name, .kind = switch (e.kind) {
        \\        .text => |v| Entry.Kind{ .text = tail(v) },
        \\        .none, .other => e.kind,
        \\    } };
        \\    return switch (copy.kind) { .text => |v| v[0], .none => 1, .other => 2 };
        \\}
        \\export fn start() u8 {
        \\    if (read(.{ .name = "!", .kind = .none }) != 1) return 3;
        \\    if (read(.{ .name = "!", .kind = .other }) != 2) return 4;
        \\    return read(.{ .name = "!", .kind = .{ .text = "?*" } });
        \\}
    , "start", 42);
}

test "an inline variant initializer joins failed try before leaving its switch arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct {
        \\    kind: Kind,
        \\    const Kind = union(enum) { none, text: []const u8, other };
        \\};
        \\fn tail(v: []const u8) ![]const u8 {
        \\    if (v.len < 2) return error.Short;
        \\    return v[1..];
        \\}
        \\inline fn read(e: Entry) !u8 {
        \\    const copy = Entry{ .kind = switch (e.kind) {
        \\        .text => |v| Entry.Kind{ .text = try tail(v) },
        \\        .none, .other => e.kind,
        \\    } };
        \\    return switch (copy.kind) { .text => |v| v[0], .none => 1, .other => 2 };
        \\}
        \\fn probe(e: Entry) u8 { return read(e) catch 8; }
        \\export fn start() u8 {
        \\    if (probe(.{ .kind = .none }) != 1) return 3;
        \\    if (probe(.{ .kind = .{ .text = "!" } }) != 8) return 4;
        \\    return probe(.{ .kind = .{ .text = "?*" } });
        \\}
    , "start", 42);
}

test "a switch initializes a tagged union field from tag literals" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = union(enum) { front, back, index: u8 };
        \\const Report = struct { kind: Kind, value: u8 };
        \\fn run(n: u8) u8 {
        \\    const r: Report = .{
        \\        .kind = switch (n) { 10 => .front, 11 => .back, else => unreachable },
        \\        .value = n,
        \\    };
        \\    return switch (r.kind) { .front => r.value, .back => r.value + 21, else => 0 };
        \\}
        \\export fn start() u8 {
        \\    if (run(10) != 10) return 1;
        \\    return run(11) + 10;
        \\}
    , "start", 42);
}

test "guarded breaks take void tags from the destination union field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Loc = union(enum) { ref, ref_const, none, ty: u32 };
        \\const Info = struct { rl: Loc };
        \\fn choose(n: u8) u8 {
        \\    const info: Info = .{ .rl = loc: {
        \\        if (n == 1) break :loc .ref;
        \\        if (n == 3) break :loc .ref_const;
        \\        break :loc .none;
        \\    } };
        \\    return switch (info.rl) { .ref => 1, .ref_const => 42, else => 0 };
        \\}
        \\export fn start() u8 { return choose(3) + choose(1) + choose(0); }
    , "start", 43);
}

test "conditional breaks in switch arms skip the enclosing label tail" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(x: u8, y: u8) u8 {
        \\    var sum: u8 = 1;
        \\    l: {
        \\        switch (x) {
        \\            1 => { if (y == 2) break :l; sum += 2; },
        \\            2 => if (y == 3) break :l,
        \\            else => {},
        \\        }
        \\        sum += 8;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 { return run(1,2) + run(2,3) + run(1,1) + run(3,2); }
    , "start", 22);
}

test "a union switch loop retains its back edge before a final unreachable arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { again: u8, done, invalid };
        \\fn run(u: U) u8 {
        \\    var n: u8 = 1;
        \\    scan: switch (u) {
        \\        .again => |v| { n += v; continue :scan .done; },
        \\        .done => break :scan,
        \\        .invalid => unreachable,
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return run(.{ .again = 40 }) + run(.done); }
    , "start", 42);
}

test "both branches of a conditional prong break to the switch after local bindings" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn wrap(x: u8) u8 { return x; }
        \\fn pick(x: u8) u8 {
        \\    const v: u8 = b: switch (x) {
        \\        0 => { const n = wrap(2); break :b n; },
        \\        else => if (x == 1) {
        \\            break :b wrap(10);
        \\        } else {
        \\            const n = wrap(x + 1);
        \\            break :b n;
        \\        },
        \\    };
        \\    return v;
        \\}
        \\export fn start() u8 { return pick(0) + pick(1) + pick(29); }
    , "start", 42);
}

test "a labeled switch value can return through an else if before its break" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u32) { a = 3, b = 4, c = 30 };
        \\fn pick(x: u8) error{Bad}!u8 {
        \\    const value: E = switch (x) {
        \\        0 => .a,
        \\        else => name: {
        \\            const y = x + 1;
        \\            if (y == 2) { return error.Bad; } else if (y == 3) { return 4; }
        \\            break :name E.c;
        \\        },
        \\    };
        \\    return @intCast(@intFromEnum(value));
        \\}
        \\export fn start() u8 { return (pick(0) catch 0) + (pick(1) catch 5) + (pick(2) catch 0) + (pick(3) catch 0); }
    , "start", 42);
}

test "union fields sharing an else prong evaluate try on their own edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u32) { a = 3, b = 4, c = 30, _ };
        \\const U = union(enum) { a, b: E, c, d };
        \\const R = struct { u: U };
        \\fn get(x: u8) error{Bad}!E {
        \\    if (x == 0) return error.Bad;
        \\    if (x == 3) return .a;
        \\    return .c;
        \\}
        \\inline fn inner(r: R, x: u8) error{Bad}!u8 {
        \\    const value = switch (r.u) { .b => |b| b, else => try get(x) };
        \\    return @intCast(@intFromEnum(value));
        \\}
        \\fn pick(u: U, x: u8) error{Bad}!u8 { return inner(.{ .u = u }, x); }
        \\export fn start() u8 {
        \\    return (pick(.a, 3) catch 0) + (pick(.{ .b = .b }, 0) catch 0) +
        \\        (pick(.c, 30) catch 0) + (pick(.d, 0) catch 5);
        \\}
    , "start", 42);
}

test "replacing a slice in the active variant of an embedded union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { text: []const u8, other };
        \\const R = struct { data: U };
        \\fn replace(p: *const R, text: []const u8) u8 {
        \\    var r = p.*;
        \\    r.data.text = text;
        \\    return r.data.text[0];
        \\}
        \\export fn start() u8 {
        \\    const r: R = .{ .data = .{ .text = "!" } };
        \\    return replace(&r, "*");
        \\}
    , "start", 42);
}

test "a union expression prong continues the enclosing for without reading a payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { skip, take: u8 };
        \\fn sum(items: []const U) u8 {
        \\    var total: u8 = 0;
        \\    for (items) |item| {
        \\        const n = switch (item) { .skip => continue, .take => |x| x };
        \\        total += n;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return sum(&.{ .{ .take = 40 }, .skip, .{ .take = 2 } }); }
    , "start", 42);
}

test "a negated f128 switch arm keeps both words of the peer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Sign = enum { negative, positive };
        \\fn pick(sign: Sign, x: f128) u8 {
        \\    const value = switch (sign) { .negative => -x, .positive => x };
        \\    return if (value == -2.5) 12 else if (value == 3.5) 30 else 0;
        \\}
        \\export fn start() u8 { return pick(.negative, 2.5) + pick(.positive, 3.5); }
    , "start", 42);
}

test "a void switch prong can leave the result undefined" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn add(n: *u8) void { n.* += 2; }
        \\fn pick(x: u8) u8 {
        \\    var n = x;
        \\    switch (x) { 1, 2 => add(&n), else => undefined }
        \\    return n;
        \\}
        \\export fn start() u8 { return pick(1) + pick(39); }
    , "start", 42);
}

test "a switch infers an undefined fallback from a tuple record call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { u32, u32 };
        \\fn pair(x: u32) Pair { return .{ x, x + 1 }; }
        \\fn pick(x: u32) u32 {
        \\    const cursor = switch (x) { 19, 20 => pair(x), else => undefined };
        \\    if (x == 0) return 3;
        \\    return cursor[0] + cursor[1];
        \\}
        \\export fn start() u8 { return @intCast(pick(19) + pick(0)); }
    , "start", 42);
}

test "a tagged field switch can return a new record or forward its input" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: u8, c };
        \\const R = struct {
        \\    u: U,
        \\    n: u8,
        \\    fn normalize(r: R) R {
        \\        return switch (r.u) {
        \\            .a => |x| .{ .u = .{ .b = x }, .n = r.n + 2 },
        \\            else => r,
        \\        };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const a: R = .{ .u = .{ .a = 1 }, .n = 10 };
        \\    const b: R = .{ .u = .c, .n = 30 };
        \\    const changed = a.normalize();
        \\    if (changed.u.b != 1) return 0;
        \\    return changed.n + b.normalize().n;
        \\}
    , "start", 42);
}

test "switch assignment follows try through casts into distinct record fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Color = struct { x: f32, y: f32 };
        \\fn read(n: u32) error{Bad}!u32 {
        \\    if (n == 0) return error.Bad;
        \\    return n;
        \\}
        \\fn paint(p: *Color, flag: bool, n: u32) error{Bad}!void {
        \\    p.* = switch (flag) {
        \\        true => Color{
        \\            .x = @as(f32, @floatFromInt(try read(n))) / 2.0,
        \\            .y = @as(f32, @bitCast(try read(0x40000000))),
        \\        },
        \\        false => return error.Bad,
        \\    };
        \\}
        \\export fn start() u32 {
        \\    var c = Color{ .x = 0, .y = 0 };
        \\    paint(&c, true, 80) catch return 1;
        \\    paint(&c, true, 0) catch return @intFromFloat(c.x + c.y);
        \\    return 2;
        \\}
    , "start", 42);
}

test "inlined enum switch joins each try before leaving its prong" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Unit = enum(i32) { _ };
        \\fn read(n: i8) error{Bad}!i8 {
        \\    if (n == 0) return error.Bad;
        \\    return n;
        \\}
        \\inline fn decode(flag: bool, n: i8) error{Bad}!i32 {
        \\    const unit: Unit = switch (flag) {
        \\        true => @fromBackingInt(@intCast(try read(n))),
        \\        false => @fromBackingInt(@intCast(try read(-2))),
        \\    };
        \\    return @backingInt(unit);
        \\}
        \\fn sample(flag: bool, n: i8) u32 {
        \\    const a = decode(flag, n) catch return 1;
        \\    const b = decode(!flag, 0) catch return 2;
        \\    _ = decode(flag, 0) catch return @intCast(a - b);
        \\    return 3;
        \\}
        \\export fn start() u32 { return sample(true, 40); }
    , "start", 42);
}

test "switch assignment follows try through a signed backing integer conversion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Unit = enum(i32) { _ };
        \\fn read(n: i8) error{Bad}!i8 {
        \\    if (n == 0) return error.Bad;
        \\    return n;
        \\}
        \\fn decode(flag: bool, n: i8) error{Bad}!i32 {
        \\    const unit: Unit = switch (flag) {
        \\        true => @fromBackingInt(@intCast(try read(n))),
        \\        false => @fromBackingInt(@intCast(try read(-2))),
        \\    };
        \\    return @backingInt(unit);
        \\}
        \\export fn start() u32 {
        \\    const a = decode(true, 40) catch return 1;
        \\    const b = decode(false, 0) catch return 2;
        \\    _ = decode(true, 0) catch return @intCast(a - b);
        \\    return 3;
        \\}
    , "start", 42);
}

test "grouped prongs capture the same qualified enum through distinct type instructions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = struct { const E = enum(u32) { _, }; };
        \\const Loc = union(enum) { none, first: P.E, second: P.E, other: P.E };
        \\fn read(v: Loc) !?P.E {
        \\    return switch (v) {
        \\        .none, .other => null,
        \\        .first, .second => |val| val,
        \\    };
        \\}
        \\export fn start() u32 {
        \\    const val = read(.{ .second = @fromBackingInt(42) }) catch return 0;
        \\    return @backingInt(val.?);
        \\}
    , "start", 42);
}

test "a local break bypasses switch redispatch at the end of a labeled capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(x: ?u8) u8 {
        \\    var n: u8 = 1;
        \\    again: switch (@as(u8, 0)) {
        \\        0 => {
        \\            if (x) |v| inner: {
        \\                if (v > 1) {
        \\                    if (v == 2) {
        \\                        n = 20;
        \\                        break :inner;
        \\                    }
        \\                }
        \\                continue :again 1;
        \\            } else continue :again 1;
        \\            n += 1;
        \\        },
        \\        else => n += 6,
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return pick(null) + pick(1) + pick(2) + pick(3); }
    , "start", 42);
}

test "a tagged field switch destructures into a union and an enum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a, b, c: u32 };
        \\const S = struct { u: U };
        \\const E = enum { yes, no };
        \\fn pick(s: S) u8 {
        \\    const x: U, const y: E = switch (s.u) {
        \\        .a, .b => .{ .b, .yes },
        \\        else => .{ .a, .no },
        \\    };
        \\    if (x == .b and y == .yes) return 20;
        \\    if (x == .a and y == .no) return 2;
        \\    return 0;
        \\}
        \\export fn start() u8 { return pick(.{ .u = .a }) + pick(.{ .u = .b }) + pick(.{ .u = .{ .c = 3 } }); }
    , "start", 42);
}

test "a switch on a union pointee joins a sentinel slice and record across a catch break" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const Pair = struct { src: [:0]const u8, item: Item };
        \\const Mode = union(enum) { given: Pair, other: u8 };
        \\fn read(n: u8) error{Missing, Bad}![:0]const u8 {
        \\    if (n <= 1) return error.Missing;
        \\    if (n == 100) return error.Bad;
        \\    return "\x0a";
        \\}
        \\fn get(n: u8) !Pair {
        \\    if (n == 1) return error.Absent;
        \\    return .{ .src = "\x10", .item = .{ .n = n + 4 } };
        \\}
        \\inline fn run(m: *Mode) !u8 {
        \\    const src, const item = switch (m.*) {
        \\        .given => |p| .{ p.src, p.item },
        \\        .other => |*v| blk: {
        \\            const b = read(v.*) catch |err| switch (err) {
        \\                error.Missing => {
        \\                    const p = try get(v.*);
        \\                    break :blk .{ p.src, p.item };
        \\                },
        \\                else => unreachable,
        \\            };
        \\            const a: Item = .{ .n = v.* };
        \\            break :blk .{ b, a };
        \\        },
        \\    };
        \\    return src[0] + item.n;
        \\}
        \\export fn start() u8 {
        \\    var a: Mode = .{ .other = 0 };
        \\    var b: Mode = .{ .other = 7 };
        \\    var c: Mode = .{ .given = .{ .src = "\x02", .item = .{ .n = 3 } } };
        \\    var d: Mode = .{ .other = 1 };
        \\    if ((run(&d) catch 9) != 9) return 1;
        \\    return (run(&a) catch 0) + (run(&b) catch 0) + (run(&c) catch 0);
        \\}
    , "start", 42);
}

test "a scalar switch carries an initially undefined byte across continue" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = enum { initial, finish };
        \\fn run(n: u8) u8 {
        \\    var digit: u8 = undefined;
        \\    state: switch (State.initial) {
        \\        .initial => { digit = n; continue :state .finish; },
        \\        .finish => return digit + 2,
        \\    }
        \\}
        \\export fn start() u8 { return run(40); }
    , "start", 42);
}

test "a nested switch can end on an outer continue instead of a trap" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = enum { a, b, c };
        \\fn run(t: T, start_tag: T, flag: bool) u8 {
        \\    var n: u8 = 40;
        \\    outer: switch (t) {
        \\        .a => { n += 1; },
        \\        else => {
        \\            inner: switch (start_tag) {
        \\                .a => { n += 1; continue :inner .b; },
        \\                .b => {},
        \\                else => {
        \\                    switch (flag) {
        \\                        true => continue :outer .a,
        \\                        false => unreachable,
        \\                    }
        \\                },
        \\            }
        \\            n += 1;
        \\        },
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return run(.c, .c, true) + run(.c, .a, true) - 41; }
    , "start", 42);
}

test "an early return before an inferred tuple field uses its eventual width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { first: u32, second: u32 };
        \\fn check(fail: bool) !void { if (fail) return error.Bad; }
        \\inline fn pick(p: *Pair, tag: bool, fail: bool) !u32 {
        \\    const a, const b: u32 = switch (tag) {
        \\        true => blk: {
        \\            try check(fail);
        \\            break :blk .{ p.first, p.second };
        \\        },
        \\        false => .{ p.second, p.first },
        \\    };
        \\    return a + b;
        \\}
        \\fn run(tag: bool, fail: bool) u32 {
        \\    var p: Pair = .{ .first = 10, .second = 8 };
        \\    return pick(&p, tag, fail) catch 6;
        \\}
        \\export fn start() u8 { return @intCast(run(true, true) + run(true, false) + run(false, true)); }
    , "start", 42);
}

test "try in an inline destructuring switch skips the remaining tuple stores on error" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum { a, b };
        \\fn check(fail: bool) !void { if (fail) return error.Bad; }
        \\inline fn pick(comptime T: type, tag: Tag, fail: bool) !T {
        \\    const a: u8, const b: u8 = switch (tag) {
        \\        .a => blk: {
        \\            try check(fail);
        \\            break :blk .{ @as(u8, 10), 2 };
        \\        },
        \\        .b => .{ @as(u8, 20), 3 },
        \\    };
        \\    return a + b;
        \\}
        \\fn run(tag: Tag, fail: bool) u8 { return pick(u8, tag, fail) catch 7; }
        \\export fn start() u8 { return run(.a, true) + run(.a, false) + run(.b, true); }
    , "start", 42);
}

test "a tagged union captures a slice of slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = union(enum) { none, paths: []const []const u8 };
        \\fn read(mode: Mode) u8 {
        \\    switch (mode) {
        \\        .paths => |paths| return paths[1][0],
        \\        .none => return 0,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const paths = [_][]const u8{ "a", "*" };
        \\    return read(.{ .paths = &paths });
        \\}
    , "start", 42);
}

test "a switch breaks to either its initializer or the label around the loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(x: ?u8) bool {
        \\    const found = found: {
        \\        var i: u8 = 0;
        \\        while (i < 2) : (i += 1) {
        \\            const any = if (x) |v| blk: {
        \\                switch (v) {
        \\                    1 => break :blk true,
        \\                    2 => break :found true,
        \\                    else => unreachable,
        \\                }
        \\            } else false;
        \\            if (any) return false;
        \\        }
        \\        break :found false;
        \\    };
        \\    return found;
        \\}
        \\export fn start() u8 { return if (!read(null) and !read(1) and read(2)) 42 else 0; }
    , "start", 42);
}

test "an optional initializer joins switch prong writes with the null edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(x: ?u8) u8 {
        \\    var bits: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < 2) : (i += 1) {
        \\        const any = if (x) |v| switch (v) {
        \\            1 => blk: {
        \\                bits |= 4;
        \\                break :blk false;
        \\            },
        \\            2 => true,
        \\            else => false,
        \\        } else false;
        \\        if (any) return 38;
        \\    }
        \\    return bits;
        \\}
        \\export fn start() u8 { return read(null) + read(1) + read(2) + read(3); }
    , "start", 42);
}

test "integer switch labels combine enum backing values above the low word" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u32) { a = 2, b = 3 };
        \\fn read(x: u64) u8 {
        \\    const prefix = @as(u64, @backingInt(E.a)) << 32;
        \\    return switch (x) {
        \\        prefix | @backingInt(E.b) => 40,
        \\        prefix | @backingInt(E.a) => 2,
        \\        else => 0,
        \\    };
        \\}
        \\export fn start() u8 { return read(0x200000003) + read(0x200000002) + read(3); }
    , "start", 42);
}

test "redispatch checks whether a bool was initialized on the selected path" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const State = union(enum) { init: bool, done };
        \\fn read(x: State) u8 {
        \\    var flag: bool = undefined;
        \\    again: switch (x) {
        \\        .init => |v| {
        \\            flag = v;
        \\            continue :again .done;
        \\        },
        \\        .done => break :again,
        \\    }
        \\    return if (flag) 40 else 2;
        \\}
        \\export fn start() u8 { return read(.{ .init = true }) + read(.{ .init = false }); }
        \\export fn bad() u8 { return read(.done); }
    ;
    try tests.checkSource(&s, source, "start", 42);
    try tests.checkSource(&s, source, "bad", error.ReachedUnreachable);
}

test "a union switch can break its enclosing value label without a capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = union(enum) { none, int: u8, arr: []const V };
        \\fn pick(a: []const V) u8 {
        \\    const r: V = blk: {
        \\        break :blk switch (a[0]) {
        \\            .int => a[0],
        \\            else => break :blk .none,
        \\        };
        \\    };
        \\    return switch (r) { .int => |n| n, else => 9 };
        \\}
        \\export fn start() u8 {
        \\    if (pick(&.{.none}) != 9) return 1;
        \\    return pick(&.{.{ .int = 42 }});
        \\}
    , "start", 42);
}

test "a conditional label break in a union switch skips only the matching tail" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u8, other };
        \\fn read(u: *const U) u8 {
        \\    ignore: {
        \\        switch (u.*) {
        \\            .n => |n| if (n == 5) { break :ignore; },
        \\            else => {},
        \\        }
        \\        return 1;
        \\    }
        \\    return 40;
        \\}
        \\export fn start() u8 {
        \\    var a = U{ .n = 5 };
        \\    var b = U{ .n = 6 };
        \\    var c: U = .other;
        \\    return read(&a) + read(&b) + read(&c);
        \\}
    , "start", 42);
}

test "a switch supplying a union argument preserves the payload unwrap" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const U = union(enum) { a: u8, b: u8 };
        \\fn wrap(u: U) u8 { return u.a; }
        \\fn read(x: ?u8) u8 {
        \\    return wrap(switch (@as(u8, 1)) {
        \\        1 => .{ .a = x.? },
        \\        else => .{ .b = 0 },
        \\    });
        \\}
        \\export fn start() u8 { return read(42); }
        \\export fn bad() u8 { return read(null); }
    ;
    try tests.checkSource(&s, source, "start", 42);
    try tests.checkSource(&s, source, "bad", error.ReachedUnreachable);
}

test "an optional union capture passed through else continue preserves writability" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const U = union(enum) { n: u8, skip };
        \\const Row = struct { item: ?U };
        \\fn add(u: *U) void { u.n += 2; }
        \\fn run(rows: []
    ;
    const tail =
        \\Row) void {
        \\    for (rows) |*r| add(if (r.item) |*it| it else continue);
        \\}
        \\fn read(r: *Row) u8 { return r.item.?.n; }
        \\export fn start() u8 {
        \\    var rows = [_]Row{ .{ .item = null }, .{ .item = .{ .n = 40 } } };
        \\    run(&rows);
        \\    return read(&rows[1]);
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ tail, "start"));
}

test "return switch on a pointed union binds each inline prong tag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u8, b: u8, skip };
        \\fn get(u: *const U) u8 {
        \\    return switch (u.*) {
        \\        inline .a, .b => |_, tag| { return if (tag == .a) 12 else 30; },
        \\        .skip => 0,
        \\    };
        \\}
        \\export fn start() u8 { return get(&.{ .a = 3 }) + get(&.{ .b = 4 }); }
    , "start", 42);
}

test "recursive predicates take fresh union snapshots" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) {
        \\    leaf: u8,
        \\    link: *const U,
        \\    fn eql(a: U, b: U) bool {
        \\        return switch (a) {
        \\            .leaf => a.leaf == b.leaf,
        \\            .link => eql(a.link.*, b.link.*),
        \\        };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const a = U{ .leaf = 7 };
        \\    const b = U{ .leaf = 9 };
        \\    if (U.eql(.{ .link = &a }, .{ .link = &b })) return 1;
        \\    return if (U.eql(.{ .link = &a }, .{ .link = &a })) 42 else 2;
        \\}
    , "start", 42);
}

test "a pointer capture of a union field preserves the receiver's constness" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Payload = struct { value: u8 };
        \\const Symbol = union(enum) { empty, item: Payload };
        \\const Node = struct { symbol: Symbol };
        \\fn read(node: *
    ;
    const body =
        \\Node) u8 {
        \\    switch (node.symbol) {
        \\        .empty => return 0,
        \\        .item => |*payload| {
    ;
    const tail =
        \\            return payload.value;
        \\        },
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var n = Node{ .symbol = .{ .item = .{ .value = 42 } } };
        \\    return read(&n);
        \\}
    ;
    const write = "payload.value = 4;";
    try tests.checkSource(&s, head ++ "const " ++ body ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ body ++ write ++ tail, "start", 4);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const " ++ body ++ write ++ tail, "start"));
    try testing.expectEqualStrings("cannot assign to constant", s.diagnostic.?.reason.lowering);
}

test "a fallible generic passes a fixed union snapshot to a separate frame" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Input = union(enum) { n: u8, skip };
        \\const Errors = error{Invalid};
        \\noinline fn parse(comptime T: type, offset: u8, input: Input) Errors!T {
        \\    return switch (input) { .n => |n| n + offset, .skip => error.Invalid };
        \\}
        \\export fn start() u8 {
        \\    _ = parse(u8, 1, .skip) catch return parse(u8, 2, .{ .n = 40 }) catch 3;
        \\    return 4;
        \\}
    , "start", 42);
}

test "mutual recursion passes a union snapshot and returns a fallible tagged union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Input = union(enum) { n: u8, skip };
        \\const Result = union(enum) { value: u8, empty };
        \\fn parse(input: Input, depth: u8) error{Invalid}!Result {
        \\    if (depth == 0) return switch (input) {
        \\        .n => |n| .{ .value = n },
        \\        .skip => error.Invalid,
        \\    };
        \\    return try descend(input, depth - 1);
        \\}
        \\fn descend(input: Input, depth: u8) error{Invalid}!Result {
        \\    return try parse(input, depth);
        \\}
        \\export fn start() u8 {
        \\    const r = parse(.{ .n = 37 }, 2) catch return 1;
        \\    _ = parse(.skip, 3) catch return r.value + 5;
        \\    return 2;
        \\}
    , "start", 42);
}

test "a switch initializer can return an error before the value join" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn inc(p: *u8) void { p.* += 1; }
        \\const Tag = enum { a, b, c };
        \\fn pick(t: Tag) error{Bad}!u8 {
        \\    var x: u8 = 19;
        \\    const v = switch (t) {
        \\        .a => blk: { inc(&x); break :blk x; },
        \\        .b => @as(u8, 22),
        \\        else => return error.Bad,
        \\    };
        \\    return v;
        \\}
        \\export fn start() u8 {
        \\    const a = pick(.a) catch return 1;
        \\    const b = pick(.b) catch return 2;
        \\    _ = pick(.c) catch return a + b;
        \\    return 3;
        \\}
    , "start", 42);
}

test "terminal switch breaks carry slice address and length to the enclosing label" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum { plain, quoted, bad };
        \\fn run(tag: Tag, src: []const u8) u8 {
        \\    const name = blk: {
        \\        if (src.len == 0) return 0;
        \\        switch (tag) {
        \\            .plain => break :blk src[1..],
        \\            .quoted => { const raw = src; break :blk raw[1..raw.len - 1]; },
        \\            else => unreachable,
        \\        }
        \\    };
        \\    return @intCast(name.len + name[0]);
        \\}
        \\export fn start() u8 { return run(.plain, "x\x12y") + run(.quoted, "x\x15z"); }
    , "start", 42);
}

test "a terminating final prong preserves the last live prong's inline return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum { a, b, c };
        \\inline fn change(x: E, early: bool, comptime fail: bool) u8 {
        \\    var n: u8 = 1;
        \\    switch (x) {
        \\        .a => n += 19,
        \\        .b => { if (early) return 10; n += 11; },
        \\        .c => { if (fail) @panic("unexpected"); },
        \\    }
        \\    return n;
        \\}
        \\fn run(x: E, early: bool) u8 { return change(x, early, true); }
        \\export fn start() u8 { return run(.a, false) + run(.b, false) + run(.b, true); }
    , "start", 42);
}

test "a conditional destructure forwards both destinations through a captured switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Status = enum { on, off };
        \\const U = union(enum) { flag: bool, opt: struct { x: ?bool = null } };
        \\fn run(u: ?U) u8 {
        \\    const a: Status, const b: Status = if (u) |v| switch (v) {
        \\        .flag => |f| if (f) .{ .on, .off } else .{ .off, .off },
        \\        .opt => |o| .{ .on, if (o.x orelse false) .on else .off },
        \\    } else .{ .off, .off };
        \\    return if (a == .off) 1 else if (b == .on) 39 else 2;
        \\}
        \\export fn start() u8 {
        \\    if (run(.{ .flag = false }) != 1 or run(.{ .opt = .{} }) != 2) return 3;
        \\    return run(null) + run(.{ .flag = true }) + run(.{ .opt = .{ .x = true } });
        \\}
    , "start", 42);
}

test "inline switch copies a record containing an anonymous union slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = struct { items: []const union(enum) { n: u8, b: bool }, save: ?bool = null };
        \\const B = struct { n: u32 = 7, save: ?bool = null };
        \\const U = union(enum) { a: A, b: B };
        \\const Status = enum { off, on };
        \\const C = struct { x: ?U = null };
        \\fn check(c: C) u8 {
        \\    var state: Status = .off;
        \\    if (c.x) |u| switch (u) {
        \\        inline .a, .b => |options| {
        \\            state = if (options.save orelse false) .on else .off;
        \\        },
        \\    };
        \\    return if (state == .on) 40 else 2;
        \\}
        \\export fn start() u8 { return check(.{}) + check(.{ .x = .{ .b = .{ .save = true } } }); }
    , "start", 42);
}

test "a guarded switch infers a void tag from a fallible union peer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { empty, value: u8 };
        \\const Tag = enum { a, b, c };
        \\fn get(x: u8) error{Bad}!U {
        \\    if (x == 0) return error.Bad;
        \\    return .{ .value = x };
        \\}
        \\fn pick(t: Tag, x: u8) error{Bad}!u8 {
        \\    const v = switch (t) { .a => .empty, .b => try get(x), else => return error.Bad };
        \\    return switch (v) { .empty => 20, .value => |n| n };
        \\}
        \\export fn start() u8 {
        \\    const a = pick(.a, 0) catch return 1;
        \\    const b = pick(.b, 22) catch return 2;
        \\    _ = pick(.b, 0) catch return a + b;
        \\    return 3;
        \\}
    , "start", 42);
}

test "a recursive method propagates errors across a by-value union call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { leaf: u8, link: *const U, fail };
        \\const Counter = struct {
        \\    value: u8,
        \\    fn visit(c: *Counter, u: U) error{Failed}!void {
        \\        switch (u) {
        \\            .leaf => |v| c.value += v,
        \\            .link => |child| try c.visit(child.*),
        \\            .fail => return error.Failed,
        \\        }
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var c = Counter{ .value = 2 };
        \\    const a = U{ .leaf = 40 };
        \\    const b: U = .fail;
        \\    c.visit(.{ .link = &a }) catch return 1;
        \\    c.visit(.{ .link = &b }) catch return c.value;
        \\    return 3;
        \\}
    , "start", 42);
}

test "reading a nested union from an imported type snapshots the active payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const M = @import("model.zig");
        \\fn read(o: *M.Outer) u8 {
        \\    const inner = o.one;
        \\    o.* = .skip;
        \\    return inner.n;
        \\}
        \\export fn start() u8 {
        \\    var o = M.Outer{ .one = .{ .n = 42 } };
        \\    return read(&o);
        \\}
        },
        .{ .path = "model.zig", .bytes =
        \\pub const Inner = union(enum) { n: u8, none };
        \\pub const Outer = union(enum) { one: Inner, skip };
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a switch on a pointed union returns an optional pointer from a capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const U = union(enum) { leaf: u8, link: *U, skip, bad };
        \\fn find(u: *U) ?*U {
        \\    return switch (u.*) {
        \\        .leaf => u,
    ;
    const tail =
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var leaf = U{ .leaf = 42 };
        \\    var link = U{ .link = &leaf };
        \\    var skip: U = .skip;
        \\    if (find(&skip) != null) return 1;
        \\    return find(&link).?.leaf;
        \\}
    ;
    const link = ".link => |child| find(child),";
    const missing = ".skip, .bad => null,";
    try tests.checkSource(&s, head ++ link ++ missing ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ link ++ ".skip => null, .bad => @panic(\"bad\")," ++ tail, "start", 42);
    const branch =
        \\.link => |child| {
        \\    if (child == u) { return null; } else { return find(child); }
        \\},
    ;
    try tests.checkSource(&s, head ++ branch ++ missing ++ tail, "start", 42);
}

test "an inferred union pointer can rebind without copying the pointee" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u8, child: *U };
        \\fn link(a: *U, b: *U) u8 {
        \\    var root = U{ .n = 40 };
        \\    var cursor = &root;
        \\    a.* = cursor.*;
        \\    cursor.* = .{ .child = a };
        \\    cursor = a;
        \\    b.* = cursor.*;
        \\    cursor.* = .{ .child = b };
        \\    if (root != .child or a.* != .child) return 0;
        \\    return b.n + 2;
        \\}
        \\export fn run() u8 {
        \\    var a: U = undefined;
        \\    var b: U = undefined;
        \\    return link(&a, &b);
        \\}
    , "run", 42);
}

test "a by-value switch loop snapshots wide payloads on entry and redispatch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { a: u64, b: []const u8 };
        \\const fallback = Pair{ .a = 12, .b = "!" };
        \\const Rule = union(enum) {
        \\    pair: Pair, empty,
        \\    fn read(r: Rule) u64 {
        \\        loop: switch (r) {
        \\            .empty => continue :loop .{ .pair = fallback },
        \\            .pair => |p| return p.a + p.b.len,
        \\        }
        \\    }
        \\};
        \\const Item = struct { rule: Rule };
        \\fn get(i: Item) u64 { return i.rule.read(); }
        \\export fn start() u64 {
        \\    return get(.{ .rule = .empty }) + get(.{ .rule = .{ .pair = .{ .a = 27, .b = "xx" } } });
        \\}
    , "start", 42);
}

test "a labeled switch continues with a union read through its payload pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ty = struct { data: Data, val: bool };
        \\const Data = union(enum) {
        \\    ptr: struct { elem: *const Ty, one: bool },
        \\    array: struct { elem: *const Ty, len: ?u64 },
        \\    other: u32,
        \\};
        \\fn elem(t: Ty) ?*const Ty {
        \\    const e = sw: switch (t.data) {
        \\        .ptr => |info| switch (info.one) {
        \\            true => switch (info.elem.data) {
        \\                .array => continue :sw info.elem.data,
        \\                else => return null,
        \\            },
        \\            false => break :sw info.elem,
        \\        },
        \\        .array => |info| break :sw info.elem,
        \\        .other => return null,
        \\    };
        \\    return e;
        \\}
        \\export fn start() u8 {
        \\    const base: Ty = .{ .data = .{ .other = 7 }, .val = true };
        \\    const arr: Ty = .{ .data = .{ .array = .{ .elem = &base, .len = 3 } }, .val = false };
        \\    const one: Ty = .{ .data = .{ .ptr = .{ .elem = &arr, .one = true } }, .val = false };
        \\    const many: Ty = .{ .data = .{ .ptr = .{ .elem = &arr, .one = false } }, .val = false };
        \\    const bad: Ty = .{ .data = .{ .ptr = .{ .elem = &base, .one = true } }, .val = false };
        \\    if (elem(base) != null or elem(bad) != null) return 1;
        \\    if (elem(one).? != &base) return 2;
        \\    return if (elem(many).? == &arr) 42 else 3;
        \\}
    , "start", 42);
}

test "a labeled switch copies its key before an arm writes the source" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ty = struct { data: Data, val: bool };
        \\const Data = union(enum) {
        \\    ptr: struct { elem: *const Ty, one: bool },
        \\    pair: struct { a: *const Ty, b: *const Ty, n: u32 },
        \\    other: u32,
        \\};
        \\fn read(q: *Ty, z: *const Ty) u32 {
        \\    var d: Data = .{ .ptr = .{ .elem = q, .one = true } };
        \\    return sw: switch (d) {
        \\        .ptr => |p| {
        \\            d = .{ .other = 5 };
        \\            if (!p.one) break :sw p.elem.data.other;
        \\            continue :sw p.elem.data;
        \\        },
        \\        .pair => |p| {
        \\            q.data = .{ .ptr = .{ .elem = z, .one = true } };
        \\            if (p.n == 7) continue :sw .{ .pair = .{ .a = p.b, .b = p.a, .n = p.n - 1 } };
        \\            break :sw p.a.data.other * 10 + p.b.data.other + p.n;
        \\        },
        \\        .other => |n| n,
        \\    };
        \\}
        \\export fn start() u32 {
        \\    const x: Ty = .{ .data = .{ .other = 6 }, .val = true };
        \\    const y: Ty = .{ .data = .{ .other = 3 }, .val = true };
        \\    var q: Ty = .{ .data = .{ .pair = .{ .a = &x, .b = &y, .n = 7 } }, .val = true };
        \\    const n = read(&q, &x);
        \\    return if (q.data == .ptr) n else 1;
        \\}
    , "start", 42);
}

test "a pointer captured after redispatch sees later writes to its local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ty = struct { data: Data, val: bool };
        \\const Data = union(enum) {
        \\    ptr: struct { elem: *const Ty, one: bool },
        \\    pair: struct { a: *const Ty, b: *const Ty, n: u32 },
        \\    other: u32,
        \\};
        \\fn read(q: *const Ty, w: *Ty) u32 {
        \\    const d: Data = .{ .ptr = .{ .elem = q, .one = true } };
        \\    return sw: switch (d) {
        \\        .ptr => |p| continue :sw p.elem.data,
        \\        .pair => |p| {
        \\            const before = p.a.data.other;
        \\            w.data = .{ .other = 12 };
        \\            break :sw before * 10 + p.a.data.other;
        \\        },
        \\        .other => |n| n,
        \\    };
        \\}
        \\export fn start() u32 {
        \\    var w: Ty = .{ .data = .{ .other = 3 }, .val = false };
        \\    const q: Ty = .{ .data = .{ .pair = .{ .a = &w, .b = &w, .n = 7 } }, .val = true };
        \\    return read(&q, &w);
        \\}
    , "start", 42);
}

test "a redispatched key preserves undefined payload fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ty = struct { data: Data, val: bool };
        \\const Data = union(enum) {
        \\    ptr: struct { elem: *const Ty, one: bool },
        \\    pair: struct { a: *const Ty, b: *const Ty, n: u32 },
        \\    other: u32,
        \\};
        \\fn read(q: *const Ty) u32 {
        \\    return sw: switch (q.data) {
        \\        .ptr => |p| continue :sw p.elem.data,
        \\        .pair => |p| p.n,
        \\        .other => |n| n,
        \\    };
        \\}
        \\export fn start() u32 {
        \\    var w: Ty = .{ .data = .{ .pair = .{ .a = undefined, .b = undefined, .n = 42 } }, .val = true };
        \\    _ = &w;
        \\    const q: Ty = .{ .data = .{ .ptr = .{ .elem = &w, .one = true } }, .val = true };
        \\    return read(&q);
        \\}
    , "start", 42);
}

test "a labeled switch joins optional pointers with null" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = struct { n: u32 };
        \\fn pick(k: u8, x: ?*T, y: ?*const T) ?*const T {
        \\    const e = sw: switch (k) {
        \\        0 => break :sw y,
        \\        1 => break :sw x,
        \\        9 => continue :sw 1,
        \\        else => break :sw null,
        \\    };
        \\    return e;
        \\}
        \\export fn start() u32 {
        \\    var x: T = .{ .n = 20 };
        \\    const y: T = .{ .n = 21 };
        \\    const p = pick(9, &x, &y).?;
        \\    x.n += 1;
        \\    if (pick(0, &x, null) != null or pick(2, &x, &y) != null) return 1;
        \\    return p.n + pick(0, &x, &y).?.n;
        \\}
    , "start", 42);
}

test "a labeled switch returns slices from redispatched arms" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(k: u8, x: []const u8, y: []u8) []const u8 {
        \\    return sw: switch (k) {
        \\        0 => x,
        \\        1 => y,
        \\        2 => "z",
        \\        else => continue :sw 1,
        \\    };
        \\}
        \\export fn start() u32 {
        \\    var y = [_]u8{ 7, 8, 38 };
        \\    if (pick(0, "ab", &y).len != 2 or pick(2, "ab", &y)[0] != 'z') return 1;
        \\    const s = pick(5, "ab", &y);
        \\    y[2] += 1;
        \\    return s[2] + @as(u32, @intCast(s.len));
        \\}
    , "start", 42);
}

test "a union member constructor resolves its sibling payload type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Rule = union(enum) {
        \\    pair: Pair, empty,
        \\    const Pair = struct {
        \\        a: u64, b: []const u8,
        \\        fn init(a: u64) Pair { return .{ .a = a, .b = "!" }; }
        \\    };
        \\    const fallback: Pair = .init(41);
        \\    fn read(r: Rule) u64 {
        \\        loop: switch (r) {
        \\            .empty => continue :loop .{ .pair = fallback },
        \\            .pair => |p| return p.a + p.b.len,
        \\        }
        \\    }
        \\};
        \\const Item = struct { rule: Rule };
        \\fn get(i: Item) u64 { return i.rule.read(); }
        \\export fn start() u64 { return get(.{ .rule = .empty }); }
    , "start", 42);
}

test "call a function pointer in a nested tagged union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { custom: *const fn (u8) u8, none };
        \\const Box = struct { extra: U };
        \\fn get(b: Box) u8 { return b.extra.custom(40); }
        \\fn plus(x: u8) u8 { return x + 2; }
        \\export fn start() u8 { return get(.{ .extra = .{ .custom = plus } }); }
    , "start", 42);
}

test "an empty union payload initializer retains its default slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { custom: struct { reason: []const u8 = "*" }, none };
        \\const Box = struct { extra: U };
        \\fn get(b: Box) u8 { return b.extra.custom.reason[0]; }
        \\export fn start() u8 { return get(.{ .extra = .{ .custom = .{} } }); }
    , "start", 42);
}

test "a switch loop try prong propagates failure and finishes on success" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn inc(n: *u8) error{Bad}!void {
        \\    if (n.* == 0) return error.Bad;
        \\    n.* += 2;
        \\}
        \\fn f(x: u8, n: *u8) error{Bad}!void {
        \\    loop: switch (x) { 0 => continue :loop 1, 1 => try inc(n), else => {} }
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 40;
        \\    f(0, &n) catch return 1;
        \\    var m: u8 = 0;
        \\    f(1, &m) catch return n;
        \\    return 2;
        \\}
    , "start", 42);
}

test "inline tagged field switch joins loop errors inside their prong" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { v: u8 };
        \\const E = error{Bad};
        \\const U = union(enum) { manual, loop: u8, other };
        \\const Box = struct { kind: U };
        \\fn check(n: u8) E!void { if (n == 3) return error.Bad; }
        \\inline fn read(box: *const Box) E!R {
        \\    return switch (box.kind) {
        \\        .manual => return .{ .v = 5 },
        \\        .loop => |n| blk: {
        \\            var i: u8 = 0;
        \\            while (i < n) : (i += 1) try check(n);
        \\            break :blk .{ .v = 7 };
        \\        },
        \\        .other => .{ .v = 11 },
        \\    };
        \\}
        \\fn run(u: U) E!u8 {
        \\    const box: Box = .{ .kind = u };
        \\    const r = try read(&box);
        \\    return r.v;
        \\}
        \\export fn start() u8 {
        \\    if ((run(.manual) catch 0) != 5 or (run(.other) catch 0) != 11) return 1;
        \\    if ((run(.{ .loop = 1 }) catch 0) != 7) return 2;
        \\    return run(.{ .loop = 3 }) catch 13;
        \\}
    , "start", 13);
}

test "unbraced if prong can break the switch from an error capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn parse(i: u8) error{Bad}!u8 {
        \\    if (i == 3) return error.Bad;
        \\    return i;
        \\}
        \\fn read(tag: u8, i: u8) u8 {
        \\    done: switch (tag) {
        \\        0 => if (i != 0) {
        \\            if (parse(i)) |n| {
        \\                if (n > 1) break :done;
        \\            } else |_| {}
        \\            return 1;
        \\        } else return 2,
        \\        else => return 3,
        \\    }
        \\    return 35;
        \\}
        \\export fn start() u8 { return read(0, 0) + read(0, 1) + read(0, 2) + read(0, 3) + read(1, 2); }
    , "start", 42);
}

test "an inline switch prong distinguishes return, labeled break and fallthrough" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn parse(x: u8) error{Bad}!u8 { if (x == 0) return error.Bad; return x; }
        \\inline fn check(x: u8) u8 {
        \\    success: switch (x) {
        \\        9 => return 2,
        \\        else => if (x < 8) {
        \\            if (parse(x)) |n| {
        \\                if (n == 1) return 11;
        \\                if (n == 2) break :success;
        \\            } else |_| {}
        \\            return 7;
        \\        } else return 3,
        \\    }
        \\    return 42;
        \\}
        \\fn read(n: u8) u8 { return check(n); }
        \\export fn start() u8 {
        \\    if (read(0) != 7 or read(1) != 11 or read(3) != 7 or read(8) != 3 or read(9) != 2) return 1;
        \\    return read(2);
        \\}
    , "start", 42);
}

test "guarded breaks in a switch prong leave the final return to the other path" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var g: u32 = 0;
        \\const C = struct { main: u32, en: ?u32, n: u32 };
        \\noinline fn full(k: u32) ?C { return if (k < 10) .{ .main = k, .en = if (k == 2) 7 else null, .n = k } else null; }
        \\noinline fn sig(k: u32) error{O}!u32 {
        \\    const end = switch (k) {
        \\        0, 1, 2, 3 => end_token: {
        \\            const c = full(k).?;
        \\            var token = c.main;
        \\            var offset: u32 = 0;
        \\            if (c.en) |e| { token = e; offset += 1; }
        \\            if (c.n == 0) break :end_token token + offset;
        \\            if (c.n == 1) { break :end_token 50; }
        \\            return 60;
        \\        },
        \\        else => k + 1,
        \\    };
        \\    return end;
        \\}
        \\export fn start() u8 {
        \\    if ((sig(0) catch 0) != 0) return 1;
        \\    if ((sig(1) catch 0) != 50) return 2;
        \\    if ((sig(2) catch 0) != 60) return 3;
        \\    if ((sig(7) catch 0) != 8) return 4;
        \\    return 42;
        \\}
    , "start", 42);
}

test "guarded integer and slice breaks precede a final return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\noinline fn g(k: u32) u32 { return k * 2; }
        \\var c: u32 = 0;
        \\noinline fn f(k: u32) u32 { const e = blk: { if (g(k) == 2) break :blk 50; if (k == 2) { break :blk g(k) + 7; } if (k == 4) break :blk k; c += 1; return 60; }; return e + 1; }
        \\noinline fn h(k: u32, s: []const u8) usize { const e = blk: { if (k == 1) break :blk s[1..]; if (k == 2) break :blk s; return 60; }; return e.len; }
        \\export fn start() u8 { return if (f(1) == 51 and f(2) == 12 and f(3) == 60 and f(4) == 5 and c == 1 and h(1, "abc") == 2 and h(2, "abc") == 3 and h(3, "abc") == 60) 42 else 1; }
    , "start", 42);
}

test "an inline switch converts between tagged and untagged unions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Point = struct { x: u32, y: u8 };
        \\const T = union(Tag) { point: Point, tok: u32, none };
        \\const Tag = enum { point, tok, none };
        \\const Bare = union { point: Point, tok: u32, none: void };
        \\const Row = struct { tag: Tag, data: Bare };
        \\fn split(v: T) Row {
        \\    const tag: Tag = v;
        \\    return .{ .tag = tag, .data = switch (tag) {
        \\        inline else => |t| @unionInit(Bare, @tagName(t), @field(v, @tagName(t))),
        \\    } };
        \\}
        \\fn join(row: Row) T {
        \\    return switch (row.tag) {
        \\        inline else => |t| @unionInit(T, @tagName(t), @field(row.data, @tagName(t))),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const a = split(.{ .point = .{ .x = 20, .y = 7 } });
        \\    const b = split(.{ .tok = 15 });
        \\    const c = split(.none);
        \\    if (join(c) != .none) return 1;
        \\    const p = join(a);
        \\    return @intCast(p.point.x + p.point.y + join(b).tok);
        \\}
    , "start", 42);
}

test "a switch arm unwraps, compares or tries before its value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = struct { d: union(enum) { ip: u32, any: u32 }, v: bool };
        \\fn res(n: u32) error{M}!?T { if (n == 0) return null; if (n == 99) return error.M; return .{ .d = .{ .ip = n }, .v = false }; }
        \\fn go(a: ?u32, b: ?u32) error{M}!?T {
        \\    const te = a orelse {
        \\        const at = b orelse return null;
        \\        if (at == 6) return null;
        \\        return .{ .d = .{ .any = at }, .v = true };
        \\    };
        \\    const pt = try res(te) orelse return null;
        \\    return pt;
        \\}
        \\export fn start() u8 {
        \\    var n: u32 = 6;
        \\    _ = &n;
        \\    if ((go(null, n) catch return 1) != null) return 2;
        \\    const x = (go(null, n + 1) catch return 1).?;
        \\    const y = (go(n + 29, n + 1) catch return 1).?;
        \\    return @intCast(x.d.any + y.d.ip);
        \\}
    , "start", 42);
}

test "a labeled block's inner switch supplies its value or returns" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn go(a: ?u32, b: ?u32) ?u32 {
        \\    const r = blk: {
        \\        const te = a orelse {
        \\            const at = b orelse return null;
        \\            break :blk at;
        \\        };
        \\        break :blk te + 1;
        \\    };
        \\    return r + 1;
        \\}
        \\export fn start() u8 {
        \\    var n: u32 = 6;
        \\    _ = &n;
        \\    if (go(null, null) != null) return 3;
        \\    return @intCast(go(null, n + 13).? + go(n + 14, n + 1).?);
        \\}
    , "start", 42);
}

test "a loop switch ends in an unreachable default" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = enum { a, b, c };
        \\fn f(items: []const T, vals: []const u32) ?u32 {
        \\    var i: u32 = 0;
        \\    while (i < items.len) {
        \\        defer i += 1;
        \\        switch (items[i]) {
        \\            .a => {
        \\                const v = vals[i];
        \\                if (i == 0 and vals.len > 5) continue; if (v == 0) continue;
        \\                return v;
        \\            },
        \\            .b => {
        \\                const n = i;
        \\
        \\                return n + 100;
        \\            },
        \\            else => unreachable,
        \\        }
        \\    }
        \\    return null;
        \\}
        \\export fn start() u8 {
        \\    const q: [3]u32 = .{ 0, 3, 9 };
        \\    const t: [3]T = .{ .a, .a, .b };
        \\    if ((f(&t, &q) orelse 0) != 3) return 1;
        \\    if ((f(t[2..], &q) orelse 0) != 100) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a labeled switch by reference continues through its operand" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Opt = enum(u32) { none = 0xffff_ffff, _,
        \\    fn unwrap(o: Opt) ?u32 { return if (o == .none) null else @backingInt(o); }
        \\};
        \\const It = union(enum) {
        \\    array: [3]Opt,
        \\    one: struct { n: u32, k: u32 },
        \\    fn initArray(a: Opt, b: Opt) It { return .{ .array = .{ a, b, .none } }; }
        \\    fn next(it: *It) ?u32 {
        \\        sw: switch (it.*) {
        \\            .array => |*array| {
        \\                const result = array[0].unwrap() orelse return null;
        \\                @memmove(array[0 .. array.len - 1], array[1..]);
        \\                array[array.len - 1] = .none;
        \\                return result;
        \\            },
        \\            .one => |*o| {
        \\                if (o.k > 0) {
        \\                    o.k -= 1;
        \\                    return o.n;
        \\                }
        \\                it.* = .initArray(@fromBackingInt(o.n + 1), @fromBackingInt(o.n + 2));
        \\                continue :sw it.*;
        \\            },
        \\        }
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var it: It = .{ .one = .{ .n = 5, .k = 2 } };
        \\    var s: u32 = 0;
        \\    var n: u8 = 0;
        \\    while (it.next()) |v| : (n += 1) s = s * 10 + v;
        \\    if (n != 4 or s != 5567) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a destructured switch arm holds a conditional tuple" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\noinline fn pre(s: []const u8) bool { return s.len != 0 and s[0] == '@'; }
        \\noinline fn f(k: enum { str, id, other }, raw: []const u8) usize {
        \\    const strategy: enum { raw, smart }, const name = switch (k) {
        \\        .str => .{ .raw, raw[1 .. raw.len - 1] },
        \\        .id => if (pre(raw)) .{ .raw, raw[2 .. raw.len - 1] } else .{ .smart, raw },
        \\        else => unreachable,
        \\    };
        \\    switch (strategy) { .raw => return name.len, .smart => return name.len + 100 }
        \\}
        \\export fn start() u8 {
        \\    if (f(.str, "\"abc\"") != 3) return 1;
        \\    if (f(.id, "@\"abcd\"") != 4) return 2;
        \\    if (f(.id, "abcde") != 105) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a captured loop switch can run statements before continuing" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ev = union(enum) { open: u32, close: u32 };
        \\const St = struct { items: []u32 };
        \\fn next(i: *usize, evs: []const Ev) error{Bad}!?Ev { if (i.* == evs.len) return null; if (i.* > 9) return error.Bad; i.* += 1; return evs[i.* - 1]; }
        \\fn go(evs: []const Ev, st: *St, buf: []u32) !u32 {
        \\    var i: usize = 0;
        \\    var sum: u32 = 0;
        \\    while (try next(&i, evs)) |event| {
        \\        const node = switch (event) {
        \\            .open => |node| node,
        \\            .close => {
        \\                st.items.len -= 1;
        \\                continue;
        \\            },
        \\        };
        \\        st.items = buf[0 .. st.items.len + 1];
        \\        st.items[st.items.len - 1] = node;
        \\        sum += node * @as(u32, @intCast(st.items.len));
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 {
        \\    var buf: [4]u32 = undefined;
        \\    var st: St = .{ .items = buf[0..0] };
        \\    const n = go(&.{ .{ .open = 10 }, .{ .open = 5 }, .{ .close = 5 }, .{ .open = 11 }, .{ .close = 0 }, .{ .close = 1 } }, &st, &buf) catch return 1;
        \\    if (st.items.len != 0) return 2;
        \\    return @intCast(n);
        \\}
    , "start", 42);
}

test "switch arms can run statements before leaving a loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const K = enum { a, b, c };
        \\fn go(ks: []const K, seen: *u32) u32 {
        \\    var sum: u32 = 0;
        \\    for (ks) |k| {
        \\        const n: u32 = switch (k) {
        \\            .a => 10,
        \\            .b => {
        \\                seen.* += 1;
        \\                continue;
        \\            },
        \\            .c => {
        \\                seen.* += 5;
        \\                break;
        \\            },
        \\        };
        \\        sum += n;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 {
        \\    var seen: u32 = 0;
        \\    const n = go(&.{ .a, .b, .a, .b, .a, .c, .a }, &seen);
        \\    return @intCast(n + seen + 5);
        \\}
    , "start", 42);
}

test "a const record comes from a switch that can continue" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const K = enum { v, t, f, c, o };
        \\const S = struct { n: u32, d: ?[]const u8 = null, k: enum { x, y }, loc: struct { a: usize, b: usize } };
        \\fn mark(x: u32) ?u32 { return if (x == 0) null else x; }
        \\fn go(ks: []const K, xs: []const u32, skipped: *u32) u32 {
        \\    var sum: u32 = 0;
        \\    for (ks, xs) |k, x| {
        \\        const s: S = switch (k) {
        \\            .v => blk: {
        \\                if (x == 9) continue;
        \\                const n = x + 1;
        \\                break :blk .{ .n = n, .d = null, .k = .x, .loc = .{ .a = x, .b = 1 } };
        \\            },
        \\            .t => blk: {
        \\                const n = mark(x) orelse continue;
        \\                break :blk .{ .n = n, .k = .y, .loc = .{ .a = 0, .b = n } };
        \\            },
        \\            .f => .{ .n = x, .d = "abc", .k = .y, .loc = .{ .a = 2, .b = 2 } },
        \\            .c => {
        \\                skipped.* += x;
        \\                continue;
        \\            },
        \\            else => continue,
        \\        };
        \\        sum += s.n + @as(u32, @intCast(s.loc.a + s.loc.b)) + (if (s.d) |d| @as(u32, @intCast(d.len)) else 0) + @backingInt(s.k);
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 {
        \\    var skipped: u32 = 0;
        \\    const n = go(&.{ .v, .v, .t, .t, .f, .c, .o }, &.{ 9, 2, 0, 3, 5, 6, 100 }, &skipped);
        \\    if (skipped != 6) return 1;
        \\    if (n != 6 + 7 + 13) return 2;
        \\    return @intCast(n + 16);
        \\}
    , "start", 42);
}

test "a record initializer dispatches a union parameter and a local union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum(u8) { s, int, ptr, arr };
        \\const Item = struct { tag: Tag, data: u32 };
        \\const PtrT = struct { e: u32, f: struct { c: bool = false, n: u8 = 1 } = .{} };
        \\const Key = union(enum) { s: Tag, int: struct { neg: bool, bits: u16 }, ptr: PtrT, arr: struct { len: u64, child: u32 } };
        \\const Pool = struct { extra: [8]u32 = undefined, n: u32 = 0, last: Item = undefined,
        \\    fn add(p: *Pool, v: u32) error{Oom}!u32 { if (p.n == 8) return error.Oom; p.extra[p.n] = v; p.n += 1; return p.n - 1; }
        \\    fn get(p: *Pool, key: Key) error{Oom}!u32 {
        \\        const item: Item = switch (key) {
        \\            .s => |t| .{ .tag = .s, .data = @backingInt(t) },
        \\            .int => |i| switch (i.neg) {
        \\                true => .{ .tag = .int, .data = i.bits },
        \\                false => .{ .tag = .int, .data = @as(u32, i.bits) + 1 },
        \\            },
        \\            .ptr => |x| .{ .tag = .ptr, .data = try p.add(x.e + x.f.n) },
        \\            .arr => |x| .{ .tag = .arr, .data = try p.add(@intCast(x.len)) },
        \\        };
        \\        p.last = item;
        \\        return item.data + @backingInt(item.tag);
        \\    }
        \\};
        \\fn all(p: *Pool) !u32 {
        \\    var sum: u32 = 0;
        \\    sum += try p.get(.{ .s = .arr });
        \\    sum += try p.get(.{ .int = .{ .neg = true, .bits = 8 } });
        \\    sum += try p.get(.{ .ptr = .{ .e = 4 } });
        \\    sum += try p.get(.{ .arr = .{ .len = 9, .child = 1 } });
        \\    return sum + p.extra[0] + p.extra[1];
        \\}
        \\export fn start() u8 {
        \\    var p: Pool = .{};
        \\    const n = all(&p) catch return 1;
        \\    var k: Key = .{ .int = .{ .neg = false, .bits = 5 } };
        \\    _ = &k;
        \\    const m = p.get(k) catch return 2;
        \\    if (m != 7 or p.last.tag != .int) return 3;
        \\    return @intCast(n + m + 3);
        \\}
    , "start", 42);
}

test "a record initializer dispatches a factory result union" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u32, b: []const u8, c };
        \\const R = struct { n: u32, s: []const u8 };
        \\fn mk(i: u32) U { return if (i == 0) .c else if (i < 5) .{ .a = i } else .{ .b = "abc" }; }
        \\fn f(i: u32) u32 {
        \\    const u: U = mk(i);
        \\    const r: R = switch (u) { .a => |x| .{ .n = x, .s = "q" }, .b => |y| .{ .n = 9, .s = y }, .c => return 100 };
        \\    return r.n * 2 + @as(u32, @intCast(r.s.len));
        \\}
        \\fn g(i: u32) u32 {
        \\    const H = union(enum) { a: u32, c: struct { x: u32, y: u32 } };
        \\    const u: H = if (i == 1) .{ .a = i } else .{ .c = .{ .x = i, .y = 2 } };
        \\    const r: R = switch (u) { .a => |x| .{ .n = x, .s = "q" }, .c => |c| .{ .n = c.x, .s = "zz" } };
        \\    return r.n + @as(u32, @intCast(r.s.len));
        \\}
        \\export fn start() u8 {
        \\    if (f(0) != 100 or f(3) != 7 or f(7) != 21 or g(1) != 2 or g(4) != 6) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a destructured if gives a local union and index or two nulls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const D = union(enum) { a: struct { i: u32, c: u32 }, o: struct { i: u32, c: u32 }, l: u32 };
        \\fn go(tok: ?u32, err: bool, out: *D) u32 {
        \\    const decl, const name = if (tok) |t| blk: {
        \\        const n = t + @intFromBool(t == 5);
        \\        const d: D = if (err) .{ .a = .{ .i = n, .c = 1 } } else .{ .o = .{ .i = n, .c = 2 } };
        \\        break :blk .{ d, n };
        \\    } else .{ null, null };
        \\    if (decl) |d| {
        \\        out.* = d;
        \\        return name.? + 1;
        \\    }
        \\    return if (name == null) 0 else 99;
        \\}
        \\export fn start() u8 {
        \\    var d: D = .{ .l = 3 };
        \\    if (go(null, true, &d) != 0 or d.l != 3) return 1;
        \\    if (go(5, true, &d) != 7 or d.a.i != 6 or d.a.c != 1) return 2;
        \\    if (go(8, false, &d) != 9 or d.o.i != 8 or d.o.c != 2) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "destructured nulls pair with a record, a word and a flag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { a: u32, s: []const u8 };
        \\const E = enum { x, y };
        \\fn go(tok: ?u32, hits: *u32) u32 {
        \\    var seen: u32 = 0;
        \\    const r, const wide, const p = if (tok) |t| blk: {
        \\        seen += t;
        \\        hits.* += 1;
        \\        const r: R = .{ .a = t, .s = if (t > 4) "abc" else "z" };
        \\        const w: u64 = @as(u64, t) << 33;
        \\        break :blk .{ r, w, t > 4 };
        \\    } else .{ null, null, null };
        \\    if (r) |v| return v.a + @as(u32, @intCast(v.s.len)) + @as(u32, @intCast(wide.? >> 33)) + @intFromBool(p.?) + seen;
        \\    if (wide != null or p != null or seen != 0) return 99;
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    var hits: u32 = 0;
        \\    const n = go(null, &hits) + go(3, &hits) + go(8, &hits);
        \\    if (hits != 2) return 1;
        \\    return @intCast(n + 42 - 10 - 28);
        \\}
    , "start", 42);
}

test "a switch yields a union payload pointer when other prongs return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const Server = struct { handle: u8, extra: [3]u64 = .{ 1, 2, 3 } };
        \\const Entry = union(enum) { stream: []const u8, server: Server, none };
        \\
    ;
    const tail =
        \\
        \\    return e;
        \\}
        \\fn handle(e: *Entry, seen: *u8) !u8 {
        \\    defer seen.* += 1;
        \\    const p = try get(e);
        \\    const server = switch (p.*) {
        \\        .stream => |s| {
        \\            seen.* += @intCast(s.len);
        \\            if (s.len == 3) return error.Three;
        \\            return 1;
        \\        },
        \\        .server => |*s| s,
        \\        .none => return error.Empty,
        \\    };
        \\    server.handle += 2;
        \\    return server.handle + @as(u8, @intCast(server.extra[2]));
        \\}
        \\export fn start() u8 {
        \\    var seen: u8 = 0;
        \\    var a: Entry = .{ .server = .{ .handle = 27 } };
        \\    var b: Entry = .{ .stream = "xy" };
        \\    var c: Entry = .{ .stream = "xyz" };
        \\    var d: Entry = .none;
        \\    const x = handle(&a, &seen) catch return 1;
        \\    const y = handle(&b, &seen) catch return 2;
        \\    if (handle(&c, &seen)) |_| return 3 else |err| if (err != error.Three) return 4;
        \\    if (handle(&d, &seen)) |_| return 5 else |err| if (err != error.Empty) return 6;
        \\    if (a.server.handle != 29) return 7;
        \\    return x + y + seen;
        \\}
    ;
    try tests.checkSource(&s, head ++ "fn get(e: *Entry) error{Bad}!*Entry {" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "fn get(e: *Entry) error{Bad}!*const Entry {" ++ tail, "start"));
}

test "inline switch selects a type prong for a nested tagged union payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u32, b: bool };
        \\const Body = union(enum) { result: U, failure: u32 };
        \\fn size(b: Body) u32 {
        \\    switch (b) {
        \\        inline else => |value| {
        \\            switch (@TypeOf(value)) {
        \\                void => return 1,
        \\                U => return 2,
        \\                else => return 3,
        \\            }
        \\        },
        \\    }
        \\}
        \\export fn start() u8 {
        \\    if (size(.{ .failure = 4 }) != 3) return 1;
        \\    return if (size(.{ .result = .{ .a = 5 } }) == 2) 0 else 2;
        \\}
    , "start", 0);
}

test "type switch on nested union payloads tells identical declarations apart" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u32, b: bool };
        \\const V = union(enum) { a: u32, b: bool };
        \\const Bare = union { i: u32, f: f32 };
        \\const Alias = V;
        \\const Nested = union(enum) { v: V, u: U };
        \\const Body = union(enum) { u: U, v: V, bare: Bare, nested: Nested, n: u32, none };
        \\fn read(body: Body, seen: *u32) u32 {
        \\    seen.* += 1;
        \\    switch (body) {
        \\        inline .v, .nested, .u, .bare => |value, tag| switch (@TypeOf(value)) {
        \\            U => switch (value) {
        \\                .a => |x| return x + 1,
        \\                .b => |x| return if (x) 7 else 8,
        \\            },
        \\            Nested => switch (value) {
        \\                inline else => |inner| switch (@TypeOf(inner)) {
        \\                    U => return 20,
        \\                    Alias => return 21,
        \\                    else => return 0,
        \\                },
        \\            },
        \\            Alias => return if (tag == .v) 30 else 0,
        \\            else => return 40,
        \\        },
        \\        inline else => |value| return switch (@TypeOf(value)) {
        \\            void => 50,
        \\            U, V => 0,
        \\            else => value,
        \\        },
        \\    }
        \\}
        \\export fn start() u32 {
        \\    var seen: u32 = 0;
        \\    if (read(.{ .u = .{ .a = 5 } }, &seen) != 6) return 101;
        \\    if (read(.{ .u = .{ .b = true } }, &seen) != 7) return 102;
        \\    if (read(.{ .v = .{ .a = 5 } }, &seen) != 30) return 103;
        \\    if (read(.{ .bare = .{ .i = 5 } }, &seen) != 40) return 104;
        \\    if (read(.{ .nested = .{ .u = .{ .a = 5 } } }, &seen) != 20) return 105;
        \\    if (read(.{ .nested = .{ .v = .{ .a = 5 } } }, &seen) != 21) return 106;
        \\    if (read(.none, &seen) != 50) return 107;
        \\    if (read(.{ .n = 9 }, &seen) != 9) return 108;
        \\    return seen;
        \\}
    , "start", 8);
}

test "type switch keeps imported unions with the same name and fields distinct" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const decl = "pub const U = union(enum) { a: u32, b: bool };";
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const x = @import("x.zig");
        \\const y = @import("y.zig");
        \\const Body = union(enum) { x: x.U, y: y.U, n: u32 };
        \\fn read(body: Body) u8 {
        \\    switch (body) {
        \\        inline else => |value| switch (@TypeOf(value)) {
        \\            y.U => return 2,
        \\            x.U => return 1,
        \\            else => return 3,
        \\        },
        \\    }
        \\}
        \\export fn start() u8 {
        \\    return read(.{ .x = .{ .a = 1 } }) * 100 + read(.{ .y = .{ .a = 1 } }) * 10 + read(.{ .n = 1 });
        \\}
        },
        .{ .path = "x.zig", .bytes = decl },
        .{ .path = "y.zig", .bytes = decl },
    }, "start", 123);
}

test "type switch keeps local unions that capture a type distinct" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime T: type) u8 {
        \\    const U = union(enum) { a: T, b: bool };
        \\    const V = union(enum) { a: T, b: bool };
        \\    var u: U = .{ .a = 1 };
        \\    var v: V = .{ .a = 1 };
        \\    _ = .{ &u, &v };
        \\    const x: u8 = switch (@TypeOf(v)) { U => 1, V => 2, else => 3 };
        \\    const y: u8 = switch (@TypeOf(u)) { V => 1, U => 2, else => 3 };
        \\    const z: u8 = switch (@TypeOf(u)) { V, u32 => 1, else => 3 };
        \\    return x * 100 + y * 10 + z;
        \\}
        \\export fn start() u8 { return if (read(u32) == read(u8)) read(u8) else 0; }
    , "start", 223);
}

test "type switch keeps reified unions distinct" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum { a, b };
        \\const U = @Union(.auto, Tag, &.{ "a", "b" }, &.{ u32, bool }, &@splat(.{}));
        \\const V = @Union(.auto, Tag, &.{ "a", "b" }, &.{ u32, u8 }, &@splat(.{}));
        \\export fn start() u8 {
        \\    var u: U = .{ .a = 1 };
        \\    var v: V = .{ .a = 1 };
        \\    _ = .{ &u, &v };
        \\    const x: u8 = switch (@TypeOf(u)) { V => 1, U => 2, else => 3 };
        \\    const y: u8 = switch (@TypeOf(v)) { U => 1, V => 2, else => 3 };
        \\    const z: u8 = switch (@TypeOf(v)) { U, u32 => 1, else => 3 };
        \\    return x * 100 + y * 10 + z;
        \\}
    , "start", 223);
}

test "type switch matches a union pointer by its pointee and constness" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: u32, b: bool };
        \\const V = union(enum) { a: u32, b: bool };
        \\fn mutable(p: *U) u8 {
        \\    return switch (@TypeOf(p)) { *V => 1, *const U => 4, *U => 2, else => 3 };
        \\}
        \\fn constant(p: *const U) u8 {
        \\    return switch (@TypeOf(p)) { *const V => 1, *U => 4, *const U => 2, else => 3 };
        \\}
        \\fn other(p: *const U) u8 {
        \\    return switch (@TypeOf(p)) { *const V => 1, *U => 4, *const u8 => 2, else => |T| if (T == *const U) 3 else 5 };
        \\}
        \\export fn start() u8 {
        \\    var u: U = .{ .a = 1 };
        \\    return mutable(&u) * 100 + constant(&u) * 10 + other(&u);
        \\}
    , "start", 223);
}

test "type switch takes a call as its operand" {
    inline for (.{ "return struct { a: T }", "return union(enum) { a: T }", "const U = struct { a: T }; return U" }) |body| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try tests.checkSource(&s, "fn Make(comptime T: type) type { " ++ body ++ "; }\nfn Other(comptime T: type) type { " ++ body ++ "; }\n" ++
            \\fn pick(comptime T: type) u8 { return switch (Make(T)) { Other(u8) => 3, Make(u16) => 2, Make(u8) => 1, else => 4 }; }
            \\export fn start() u8 {
            \\    const x: u8 = switch (Make(u8)) { Other(u8) => 3, Make(u16) => 2, Make(u8) => 1, else => 4 };
            \\    return x * 125 + pick(u8) * 25 + pick(u16) * 5 + pick(i8);
            \\}
        , "start", 164);
    }
}

test "type switch calls a type function through a namespace" {
    inline for (.{ "struct { a: T }", "union(enum) { a: T }" }) |body| inline for (.{ "N", "O.M", "A" }) |path| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        const members = "struct {\n    pub fn Make(comptime T: type) type { return " ++ body ++ "; }\n    pub fn Other(comptime T: type) type { return " ++ body ++ "; }\n}";
        const labels = "{ " ++ path ++ ".Other(u8) => 3, " ++ path ++ ".Make(u16) => 2, " ++ path ++ ".Make(u8) => 1, else => 4 }";
        try tests.checkSource(&s, "const N = " ++ members ++ ";\nconst O = struct { const M = " ++ members ++ "; };\nconst A = O.M;\n" ++
            "fn pick(comptime T: type) u8 { return switch (" ++ path ++ ".Make(T)) " ++ labels ++ "; }\n" ++
            "export fn start() u8 {\n    const x: u8 = switch (" ++ path ++ ".Make(u8)) " ++ labels ++ ";\n    return x * 125 + pick(u8) * 25 + pick(u16) * 5 + pick(i8);\n}\n", "start", 164);
    };
}

test "switch on a runtime call evaluates the call once" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var n: u8 = 0;
        \\fn next() u8 { n += 1; return n; }
        \\const N = struct { fn more() u8 { n += 1; return n; } };
        \\export fn start() u8 {
        \\    n = 0;
        \\    const x: u8 = switch (next()) { 1 => 5, else => 6 };
        \\    const y: u8 = switch (N.more()) { 2 => 3, else => 4 };
        \\    return x * 20 + y * 10 + n;
        \\}
    , "start", 132);
}

test "type switch matches a pointer to a captured union by its captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(comptime Outer: type, comptime T: type) u8 {
        \\    const U = union(enum) { a: T, b: bool };
        \\    var u: U = .{ .a = 1 };
        \\    if (Outer == void) return read(@TypeOf(&u), T) * 10 + read(@TypeOf(&u), u16);
        \\    return switch (Outer) { *const U => 1, *U => 2, else => 3 };
        \\}
        \\export fn start() u8 { return read(void, u8); }
    , "start", 23);
}

test "uncaptured prongs share one body after the fallible prongs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\const Info = struct { tag: union(enum) { any, num: u32 }, w: u64 = 9 };
        \\const Kind = union(enum) { a: u32, b: u32, c, d, e: u64, f: u8, g };
        \\const Node = struct { kind: Kind };
        \\fn num(n: u32) !Info {
        \\    if (n > 90) return error.Many;
        \\    return .{ .tag = .{ .num = n } };
        \\}
        \\fn load(p: *u32, n: u32) !u32 {
        \\    p.* += 1;
        \\    if (n == 77) return error.Seven;
        \\    return n;
        \\}
        \\fn pick(node: *const Node, calls: *u32) !Info {
        \\    return switch (node.kind) {
        \\        .e => |x| try num(@intCast(x)),
        \\        .c, .d => try num(try load(calls, 12)),
        \\        inline .a, .b => |x| try num(try load(calls, x)),
        \\        else => try num(try load(calls, 30)),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var calls: u32 = 0;
        \\    var sum: u32 = 0;
        \\    for ([_]Kind{ .{ .a = 1 }, .{ .b = 2 }, .c, .d, .{ .e = 5 }, .{ .f = 6 }, .g }, [_]u32{ 1, 2, 12, 12, 5, 30, 30 }) |k, want| {
        \\        const t = pick(&.{ .kind = k }, &calls) catch return 1;
        \\        if (t.tag.num != want or t.w != 9) return 2;
        \\        sum += t.tag.num;
        \\    }
        \\    if (pick(&.{ .kind = .{ .a = 77 } }, &calls)) |_| return 3 else |e| if (e != error.Seven) return 4;
        \\    if (pick(&.{ .kind = .{ .e = 91 } }, &calls)) |_| return 5 else |e| if (e != error.Many) return 6;
        \\    return @intCast(sum - 56 + calls);
        \\}
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 43 });
}

test "a union prong tries a call beside an error literal" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\const Token = struct { text: []const u8, line: u32 };
        \\const Info = struct { tag: union(enum) { any, num: u32, text: []const u8 }, doc: ?[]const u8 = null };
        \\const Node = struct {
        \\    kind: Kind,
        \\    doc_tok: ?Token = null,
        \\};
        \\const Kind = union(enum) {
        \\    num: u32,
        \\    binding: struct { kind: DeclKind, name: Token, value: *const Node },
        \\    alias: struct { segs: []const Token, value: u32 },
        \\    fn_def: struct { params: []const Token, body: *const Node },
        \\    decl: struct { pub_tok: ?Token = null, kind: DeclKind, inner: *const Node },
        \\    paren: ?*const Node,
        \\};
        \\const DeclKind = enum { const_decl, declare_decl };
        \\fn unwrap(node: *const Node) ?*const Node {
        \\    var cur = node;
        \\    while (cur.kind == .paren) {
        \\        if (cur.kind.paren) |e| cur = e else return null;
        \\    }
        \\    return cur;
        \\}
        \\fn nodeDoc(node: *const Node) ?[]const u8 {
        \\    const tok = node.doc_tok orelse return null;
        \\    return tok.text;
        \\}
        \\const Checker = struct {
        \\    count: u32 = 0,
        \\    fn annotate(c: *Checker, node: *const Node, t: Info) Info {
        \\        if (node.kind != .num) c.count += 1;
        \\        return t;
        \\    }
        \\    fn binding(c: *Checker, b: @FieldType(Kind, "binding"), doc: ?[]const u8, node: *const Node) !Info {
        \\        _ = node;
        \\        var t = try c.analyze(b.value);
        \\        t.doc = doc;
        \\        return t;
        \\    }
        \\    fn aliasNode(c: *Checker, a: @FieldType(Kind, "alias"), doc: ?[]const u8) !Info {
        \\        c.count += 1;
        \\        if (a.segs.len == 0) return error.Empty;
        \\        return .{ .tag = .{ .num = a.value }, .doc = doc };
        \\    }
        \\    fn fnDef(c: *Checker, params: []const Token, body: *const Node, doc: ?[]const u8) !Info {
        \\        const t = try c.analyze(body);
        \\        return .{ .tag = .{ .num = t.tag.num + @as(u32, @intCast(params.len)) }, .doc = doc };
        \\    }
        \\    fn decl(c: *Checker, d: @FieldType(Kind, "decl"), node: *const Node) !Info {
        \\        const doc = nodeDoc(node);
        \\        const inner = unwrap(d.inner) orelse return .{ .tag = .any };
        \\        if (d.kind == .declare_decl and inner.kind == .alias) {
        \\            const t = try c.aliasNode(inner.kind.alias, doc);
        \\            return c.annotate(inner, t);
        \\        }
        \\        return switch (inner.kind) {
        \\            .binding => |b| c.annotate(inner, try c.binding(b, doc, inner)),
        \\            .alias => |a| c.annotate(inner, try c.aliasNode(a, doc)),
        \\            .fn_def => |f| c.annotate(inner, try c.fnDef(f.params, f.body, doc)),
        \\            else => try c.analyze(d.inner),
        \\        };
        \\    }
        \\    fn analyze(c: *Checker, node: *const Node) anyerror!Info {
        \\        return switch (node.kind) {
        \\            .num => |n| .{ .tag = .{ .num = n } },
        \\            .decl => |d| try c.decl(d, node),
        \\            .binding => |b| try c.binding(b, null, node),
        \\            .alias => |a| try c.aliasNode(a, null),
        \\            else => .{ .tag = .any },
        \\        };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var c: Checker = .{};
        \\    const tok: Token = .{ .text = "doc", .line = 1 };
        \\    const two: Node = .{ .kind = .{ .num = 2 } };
        \\    const bind: Node = .{ .kind = .{ .binding = .{ .kind = .const_decl, .name = tok, .value = &two } } };
        \\    const alias: Node = .{ .kind = .{ .alias = .{ .segs = &.{tok}, .value = 7 } } };
        \\    const none: Node = .{ .kind = .{ .alias = .{ .segs = &.{}, .value = 7 } } };
        \\    const func: Node = .{ .kind = .{ .fn_def = .{ .params = &.{ tok, tok }, .body = &two } } };
        \\    var sum: u32 = 0;
        \\    for ([_]*const Node{ &bind, &alias, &func, &two }, [_]u32{ 2, 7, 4, 2 }) |inner, want| {
        \\        const d: Node = .{ .kind = .{ .decl = .{ .kind = .declare_decl, .inner = inner } }, .doc_tok = tok };
        \\        const t = c.analyze(&d) catch return 1;
        \\        if (t.tag.num != want) return 2;
        \\        if (t.doc) |s| sum += @intCast(s.len);
        \\    }
        \\    const bad: Node = .{ .kind = .{ .decl = .{ .kind = .const_decl, .inner = &none } } };
        \\    if (c.analyze(&bad)) |_| return 3 else |e| if (e != error.Empty) return 4;
        \\    return @intCast(sum + c.count * 5 + 9);
        \\}
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 43 });
}

test "a switch arm converts an integer to an enum for a nested switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u32) { a, b, c, d, none, _ };
        \\const Simple = enum(u32) { x, y, z, only };
        \\const Tag = enum { simple, ty, int, func };
        \\fn typeOf(tag: Tag, data: u32) Index {
        \\    return switch (tag) {
        \\        .simple => switch (@as(Simple, @fromBackingInt(data))) {
        \\            .x => .a,
        \\            .y => .b,
        \\            .z => .c,
        \\            .only => unreachable,
        \\        },
        \\        .ty => .d,
        \\        .int => @fromBackingInt(data),
        \\        .func => .none,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var n: u32 = 0;
        \\    n += @backingInt(typeOf(.simple, 2)) * 10;
        \\    n += @backingInt(typeOf(.simple, 1));
        \\    n += @backingInt(typeOf(.ty, 1));
        \\    n += @backingInt(typeOf(.int, 14));
        \\    n += @backingInt(typeOf(.func, 1));
        \\    return @intCast(n);
        \\}
    , "start", 42);
}
