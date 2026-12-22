const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const testing = std.testing;

const mapLeaf = @import("numeric_tests.zig").mapLeaf;
const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "labeled breaks snapshot the union unwrapped from either a call or a field" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { port: u16 };
        \\const U = union(enum) { a: Item, b: Item };
        \\const Sock = struct { remote: ?U };
        \\fn read(n: u16) error{Bad}!?U { return .{ .a = .{ .port = n } }; }
        \\fn run(sock: *Sock, flag: bool) error{Bad}!u16 {
        \\    const dest: U = blk: {
        \\        if (flag) {
        \\            const a = (try read(17)) orelse return 1;
        \\            break :blk a;
        \\        }
        \\        break :blk sock.remote orelse return 2;
        \\    };
        \\    sock.remote = null;
        \\    return switch (dest) { .a => |a| a.port, .b => |b| b.port };
        \\}
        \\export fn start() u8 {
        \\    var sock = Sock{ .remote = .{ .b = .{ .port = 25 } } };
        \\    const b = run(&sock, false) catch return 3;
        \\    return @intCast(b + (run(&sock, true) catch return 4));
        \\}
    , "start", 42);
}

test "an optional slice catch can leave a tuple initializer by break or error return" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn pick(n: u8) E!u8 {
        \\    fallback: {
        \\        if (n == 5) break :fallback;
        \\        const x: []const u8, const owned: bool = pair: {
        \\            if (n == 4) break :pair .{ "#", false };
        \\            const v = lookup(n) catch |err| switch (err) {
        \\                error.Bad => |e| return e,
        \\                else => break :fallback,
        \\            } orelse break :fallback;
        \\            break :pair .{ v, true };
        \\        };
        \\        if (!owned) return x[0] - 34;
        \\        return x[0];
        \\    }
        \\    return 3;
        \\}
        \\const E = error{Bad, Skip};
        \\fn lookup(n: u8) E!?[]const u8 {
        \\    if (n == 0) return error.Skip;
        \\    if (n == 1) return error.Bad;
        \\    if (n == 2) return null;
        \\    return "!";
        \\}
        \\fn run(n: u8) u8 { return pick(n) catch 2; }
        \\export fn start() u8 { return run(0) + run(1) + run(2) + run(3) + run(4) + run(5) - 3; }
    ;
    try tests.checkSource(&s, source, "start", 42);
    try tests.checkSource(&s, "inline " ++ source, "start", 42);
}

test "an outer break skips tuple publication after a guarded destructure" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(v: ?u8, cancel: bool) u8 {
        \\    fallback: {
        \\        const n: u8, var owned: bool = pair: {
        \\            if (v) |x| break :pair .{ x, false };
        \\            if (cancel) break :fallback;
        \\            break :pair .{ 17, true };
        \\        };
        \\        if (owned) { owned = false; return n + 1; }
        \\        return n;
        \\    }
        \\    return 3;
        \\}
        \\export fn start() u8 { return choose(21, true) + choose(null, true) + choose(null, false); }
    , "start", 42);
}

test "loop breaks widen to later integer peers and signed fallbacks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(x: u32, n: usize) usize {
        \\    const a = while (true) { if (x != 0) break x; break n; };
        \\    return a;
        \\}
        \\fn choose(x: i8, n: i32) i32 {
        \\    const a = while (x != 0) { break x; } else n;
        \\    return a;
        \\}
        \\export fn start() u8 {
        \\    const n: usize = 0x100000000;
        \\    if (size(0, n) != n or size(0xffffffff, n) != 0xffffffff) return 0;
        \\    return if (choose(-100, 1234) == -100 and choose(0, 1234) == 1234) 42 else 0;
        \\}
    , "start", 42);
}

test "a switch in an optional capture breaks past the fallback inside a loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: u32 };
        \\fn read(n: u32) u32 {
        \\    var sum: u32 = 0;
        \\    var i: u32 = 0;
        \\    while (i < n) : (i += 1) {
        \\        const row = blk: {
        \\            const idx: ?u32 = if (i < 3) i else null;
        \\            if (idx) |x| {
        \\                switch (x) {
        \\                    0, 1 => { sum += 2; continue; },
        \\                    else => break :blk Row{ .n = 3 },
        \\                }
        \\            }
        \\            const other: ?Row = if (i == 3) .{ .n = 35 } else null;
        \\            break :blk other orelse continue;
        \\        };
        \\        sum += row.n;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u32 { return read(5); }
    , "start", 42);
}

test "packed literal arms use the parameter type without re-entering the call" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = packed struct { a: bool = false, b: bool = false, const none: Flags = .{}; };
        \\fn get(f: Flags) u8 { return if (f.a) 30 else 12; }
        \\fn read(b: bool) u8 { return get(if (b) .{ .a = true } else .none); }
        \\export fn start() u8 { return read(true) + read(false); }
    , "start", 42);
}

test "a conditional record literal uses the enclosing call's parameter type" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: u8 };
        \\fn get(r: Row) u8 { return r.n; }
        \\fn read(b: bool, r: Row) u8 { return get(if (b) r else .{ .n = 12 }); }
        \\export fn start() u8 {
        \\    const r: Row = .{ .n = 30 };
        \\    return read(true, r) + read(false, r);
        \\}
    , "start", 42);
}

test "orelse breaks to a boolean label before the remaining statements" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { a, b };
        \\fn get(i: u8) ?Kind { return if (i == 0) null else .a; }
        \\fn check(i: u8) bool {
        \\    const ok = blk: {
        \\        const k = get(i) orelse break :blk false;
        \\        if (k == .b) unreachable;
        \\        break :blk k == .a and i == 1;
        \\    };
        \\    return ok;
        \\}
        \\export fn start() u8 { return if (check(0) or !check(1) or check(2)) 1 else 42; }
    , "start", 42);
}

test "undefined peers with the record payload of try" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Model = struct { a: u32, b: u32 };
        \\fn make(n: u32) error{Bad}!Model {
        \\    if (n == 0) return error.Bad;
        \\    return .{ .a = n, .b = n + 2 };
        \\}
        \\fn read(skip: bool, n: u32) error{Bad}!u32 {
        \\    const m = if (skip) undefined else try make(n);
        \\    if (skip) return 9;
        \\    return m.b;
        \\}
        \\export fn start() u32 {
        \\    if ((read(true, 0) catch unreachable) != 9) return 1;
        \\    if (read(false, 0)) |_| return 2 else |_| {}
        \\    return read(false, 40) catch unreachable;
        \\}
    , "start", 42);
}

test "guarded tuple breaks select a slice-bearing row or continue the loop" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Model = struct { name: []const u8 };
        \\const Row = struct { model: Model };
        \\fn index(x: u32, y: u32) ?u32 { return if (x == y) 0 else null; }
        \\fn sum(rows: []const Row) usize {
        \\    var i: u32 = 0;
        \\    var total: usize = 0;
        \\    while (i < 3) : (i += 1) {
        \\        const model, const idx = blk: {
        \\            if (index(i, 0)) |j| {
        \\                const a = rows[j];
        \\                break :blk .{ a.model, rows.len + j };
        \\            }
        \\            if (index(i, 2)) |j| {
        \\                const b = rows[j + 1];
        \\                break :blk .{ b.model, j };
        \\            }
        \\            continue;
        \\        };
        \\        total += model.name.len + idx;
        \\    }
        \\    return total;
        \\}
        \\export fn start() usize { return sum(&.{ .{ .model = .{ .name = "red" } }, .{ .model = .{ .name = "green" } } }); }
    , "start", 10);
}

test "a tuple break from a while snapshots the record before the loop step" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Loc = struct { n: u8 };
        \\const It = struct { loc: Loc };
        \\fn get(x: u8) u8 {
        \\    const loc, const found = blk: {
        \\        var it = It{ .loc = .{ .n = 19 } };
        \\        while (it.loc.n < 22) : (it.loc.n += 1) {
        \\            if (x != 0) {
        \\                if (it.loc.n == x) { break :blk .{ it.loc, true }; }
        \\            }
        \\        }
        \\        break :blk .{ it.loc, false };
        \\    };
        \\    if (found) return loc.n;
        \\    return loc.n - 1;
        \\}
        \\export fn start() u8 { return get(20) + get(0) + 1; }
    , "start", 42);
}

test "a single tuple exit mixes an inferred slice with a typed integer" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(raw: []const u8) u32 {
        \\    const value, const spaces: u32 = blk: {
        \\        const left = raw[1..];
        \\        break :blk .{ left, @intCast(raw.len - left.len) };
        \\    };
        \\    return value[0] + spaces;
        \\}
        \\export fn start() u32 { return get("x)"); }
    , "start", 42);
}

test "a value loop runs its exhaustion statements before continuing the outer loop" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn sum(input: []const u8, tags: []const u8) usize {
        \\    var total: usize = 0;
        \\    for (input) |item| {
        \\        const index = for (tags, 0..) |tag, i| {
        \\            if (tag == item) break i;
        \\        } else {
        \\            total += 20;
        \\            continue;
        \\        };
        \\        total += index;
        \\    }
        \\    return total;
        \\}
        \\export fn start() usize { return sum("xcy", "abc"); }
    , "start", 42);
}

test "a record field pointer joined with null still aliases the original field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\const Box = struct { pad: u64, child: R };
        \\var saved: ?*R = null;
        \\fn use(off: bool) u8 {
        \\    var box: Box = .{ .pad = 5, .child = .{ .n = 2 } };
        \\    const p: *R = &box.child;
        \\    saved = if (off) null else p;
        \\    defer saved = null;
        \\    if (saved) |q| q.n = 40;
        \\    return box.child.n;
        \\}
        \\export fn start() u8 { return use(false) + use(true); }
    , "start", 42);
}

test "an unreachable tuple arm contributes no fields to the inner label join" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn pick(n: u8, hits: *u8) u8 {
        \\    const a: u8, const b: u8 = pair: {
        \\        inner: {
        \\            if (n == 1) break :inner;
        \\            if (n > 2) {
        \\                if (n == 3) {
        \\                    break :pair .{ n, 5 };
        \\                } else unreachable;
        \\            }
        \\            hits.* += 9;
        \\        }
        \\        hits.* += 1;
        \\        break :pair .{ n, 7 };
        \\    };
        \\    return a * 10 + b;
        \\}
    ;
    try tests.checkSource(&s, source ++
        \\export fn start() u8 {
        \\    var hits: u8 = 0;
        \\    if (pick(3, &hits) != 35 or hits != 0) return 1;
        \\    if (pick(1, &hits) != 17 or hits != 1) return 2;
        \\    if (pick(2, &hits) != 27) return 3;
        \\    return hits;
        \\}
    , "start", 11);
    try tests.checkSource(&s, source ++ "export fn start() u8 { var hits: u8 = 0; return pick(4, &hits); }", "start", error.ReachedUnreachable);
}

test "a destructured break initializes a union inside a record after scalar stores" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: struct { n: u8, m: u8 }, b: u8 };
        \\const R = struct { u: U, k: u8 = 1 };
        \\fn read(x: u8) u8 {
        \\    const val: u8, const flag: bool, const r: R = if (x != 0) choice: {
        \\        const y = x + 1;
        \\        break :choice .{ y, false, .{ .u = .{ .a = .{ .n = x, .m = y } } } };
        \\    } else choice: {
        \\        const y = x + 2;
        \\        break :choice .{ y, true, .{ .u = .{ .b = y } } };
        \\    };
        \\    return val + r.k + switch (r.u) { .a => |a| a.m, .b => |b| if (flag) b else unreachable };
        \\}
        \\export fn start() u8 { return read(17) + read(0); }
    , "start", 42);
}

test "an undefined fallback keeps the incoming cursor at the join" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn end(flag: bool, base: usize) usize {
        \\    var cursor = base;
        \\    const saved = if (flag) blk: {
        \\        const old = cursor;
        \\        cursor += 5;
        \\        break :blk old;
        \\    } else undefined;
        \\    cursor += 1;
        \\    if (flag) return cursor + saved;
        \\    return cursor;
        \\}
        \\export fn start() u8 { return @intCast(end(true, 10) + end(false, 15)); }
    , "start", 42);
}

test "a switch initializes the union field of a conditional record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u8, none };
        \\const R = struct { u: U, b: u8 };
        \\fn read(cond: bool, r: R) u8 {
        \\    const v: R = if (cond) r else .{
        \\        .u = switch (r.u) { .none => .{ .n = 2 }, else => r.u },
        \\        .b = r.b,
        \\    };
        \\    return v.u.n;
        \\}
        \\export fn start() u8 {
        \\    return read(false, .{ .u = .{ .n = 40 }, .b = 0 }) + read(false, .{ .u = .none, .b = 3 });
        \\}
    , "start", 42);
}

test "conditional record arguments use the parameter type in both arms" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\noinline fn read(r: R) u8 { return r.n; }
        \\noinline fn pick(flag: bool) u8 { return read(if (flag) .{ .n = 13 } else .{ .n = 29 }); }
        \\export fn start() u8 { return pick(true) + pick(false); }
    , "start", 42);
}

test "a conditional record initializer can select a by-value parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8, b: u8 };
        \\fn read(cond: bool, r: R) u8 {
        \\    const v: R = if (cond) r else .{ .n = 2, .b = 1 };
        \\    return v.n;
        \\}
        \\export fn start() u8 {
        \\    const r = R{ .n = 40, .b = 3 };
        \\    return read(true, r) + read(false, r);
        \\}
    , "start", 42);
}

test "a labeled break initializes a union in an optional capture arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u8, none };
        \\fn read(x: ?u8) u8 {
        \\    const v: U = if (x) |n| blk: {
        \\        break :blk .{ .n = n };
        \\    } else .none;
        \\    return switch (v) { .n => |n| n, .none => 2 };
        \\}
        \\export fn start() u8 { return read(40) + read(null); }
    , "start", 42);
}

test "an integer break preserves the value before the arm's final store" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn choose(flag: bool, out: *u8) u8 {{
        \\    const v{s} = if (flag) {s} else blk: {{
        \\        out.* = 4;
        \\        const n = out.* + 2;
        \\        out.* = 34;
        \\        break :blk n;
        \\    }};
        \\    return v{s};
        \\}}
        \\export fn start() u8 {{
        \\    var n: u8 = 1;
        \\    const x = choose(true, &n) + n;
        \\    const y = choose(false, &n);
        \\    return x + y + n;
        \\}}
    ;
    try tests.checkSource(&s, comptime std.fmt.comptimePrint(source, .{ "", "1", "" }), "start", 42);
    try tests.checkSource(&s, comptime std.fmt.comptimePrint(source, .{ ": ?u8", "null", " orelse 1" }), "start", 42);
}

test "catch continue initializes a mutable record on success" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Stats = struct { n: u8 };
        \\fn get(n: u8) error{Bad}!Stats {
        \\    if (n == 0) return error.Bad;
        \\    return .{ .n = n };
        \\}
        \\fn pick(ns: []const u8) u8 {
        \\    for (ns) |n| {
        \\        var stats: Stats = get(n) catch |err| {
        \\            if (err != error.Bad) return 1;
        \\            continue;
        \\        };
        \\        stats.n += 2;
        \\        return stats.n;
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u8 { return pick(&.{ 0, 40 }); }
    , "start", 42);
}

test "an inline return bypasses the guarded label's fallthrough value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn choose(n: u8) u8 {
        \\    const value = pick: {
        \\        if (n == 1) {
        \\            const a = n + 4;
        \\            break :pick a;
        \\        }
        \\        if (n == 2) return 0;
        \\        break :pick n + 14;
        \\    };
        \\    return value + 10;
        \\}
        \\fn run(n: u8) u8 { return choose(n); }
        \\export fn start() u8 { return run(1) + run(2) + run(3); }
    , "start", 42);
}

test "guarded labeled breaks carry slice descriptors past fallible calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(bytes: []const u8, fail: bool) ![]const u8 {
        \\    if (fail) return error.Bad;
        \\    return bytes;
        \\}
        \\fn choose(first: bool, fail: bool) !u8 {
        \\    const bytes = pick: {
        \\        if (first) {
        \\            const part = try read("a1", fail);
        \\            break :pick part;
        \\        }
        \\        const part = try read("bb2", fail);
        \\        break :pick part;
        \\    };
        \\    return bytes[bytes.len - 1];
        \\}
        \\export fn start() u8 {
        \\    if ((choose(true, true) catch 7) != 7 or (choose(false, true) catch 9) != 9) return 0;
        \\    return (choose(true, false) catch 0) + (choose(false, false) catch 0);
        \\}
    , "start", 99);
}

test "guarded labeled breaks carry record snapshots past fallible calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { a: u8, b: u8 };
        \\fn check(fail: bool) !void { if (fail) return error.Bad; }
        \\inline fn choose(first: bool, fail: bool) !u8 {
        \\    const pair = pick: {
        \\        if (first) {
        \\            try check(fail);
        \\            break :pick Pair{ .a = 13, .b = 1 };
        \\        }
        \\        try check(fail);
        \\        break :pick Pair{ .a = 21, .b = 7 };
        \\    };
        \\    return pair.a + pair.b;
        \\}
        \\fn run(first: bool, fail: bool) u8 { return choose(first, fail) catch 0; }
        \\export fn start() u8 {
        \\    if (run(true, true) != 0 or run(false, true) != 0) return 0;
        \\    return run(true, false) + run(false, false);
        \\}
    , "start", 42);
}

test "guarded labeled breaks copy record values from either arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Pair = @import("lib.zig").Pair;
        \\fn lookup(first: bool) ?Pair {
        \\    if (!first) return null;
        \\    return .{ .a = 12, .b = 5 };
        \\}
        \\fn choose(first: bool) u8 {
        \\    var value: Pair = pick: {
        \\        if (lookup(first)) |a| break :pick a;
        \\        var b: Pair = .{ .a = 6, .b = 18 };
        \\        b.b += 1;
        \\        break :pick b;
        \\    };
        \\    value.a += value.b;
        \\    return value.a;
        \\}
        \\export fn start() u8 { return choose(true) + choose(false); }
        },
        .{ .path = "lib.zig", .bytes = "pub const Pair = struct { a: u8, b: u8 };" },
    }, "start", 42);
}

test "a labeled union initializer uses the optional capture after try" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u32) { _, };
        \\const U = union(enum) { none, some: E };
        \\fn get(n: u32) !?E {
        \\    if (n == 0) return null;
        \\    return @fromBackingInt(n);
        \\}
        \\fn run(n: u32) !u32 {
        \\    const u: U = if (try get(n)) |e| blk: {
        \\        break :blk .{ .some = e };
        \\    } else .none;
        \\    return switch (u) { .none => 7, .some => |v| @backingInt(v) };
        \\}
        \\export fn start() u32 { return (run(35) catch 0) + (run(0) catch 0); }
    , "start", 42);
}

test "labeled break initializes a tagged union or returns an error" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pick = union(enum) { a: u32, b: u32 };
        \\fn choose(n: u32) error{Missing}!u8 {
        \\    const pick: Pick = label: {
        \\        const x = n + 1;
        \\        break :label if (n == 1) .{ .a = x } else if (n == 2) .{ .b = x } else return error.Missing;
        \\    };
        \\    return switch (pick) { .a => |a| @intCast(a), .b => |b| @intCast(b * 10) };
        \\}
        \\export fn start() u8 { return (choose(1) catch 0) + (choose(2) catch 0) + (choose(0) catch 10); }
    , "start", 42);
}

test "a loop fills a labeled union before exiting or returns on exhaustion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { name: struct { str: []const u8 }, none };
        \\fn run(xs: []const u8) !u8 {
        \\    var n: u8 = 0;
        \\    const u: U = blk: {
        \\        for (xs) |x| {
        \\            if (x == 1) { break :blk .{ .name = .{ .str = " " } }; }
        \\            if (x == 2) {
        \\                n = 1;
        \\                break :blk .{ .name = .{ .str = "\t" } };
        \\            }
        \\        }
        \\        return error.None;
        \\    };
        \\    return u.name.str[0] + n;
        \\}
        \\export fn start() u8 {
        \\    if (run("") catch 3 != 3) return 1;
        \\    return (run("\x01\x02") catch 0) + (run("\x00\x02") catch 0);
        \\}
    , "start", 42);
}

test "a labeled block joins else-if breaks with a computed tail" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn count(t: f64, r: f64) i32 {
        \\    const n: i32 = verts: {
        \\        const major = r * 2;
        \\        if (t >= major * 4) {
        \\            break :verts 1;
        \\        } else if (t >= major) {
        \\            break :verts 4;
        \\        }
        \\        const m: i32 = @intFromFloat(@ceil(major / t));
        \\        if (@rem(m, 2) != 0) break :verts m + 1;
        \\        break :verts m;
        \\    };
        \\    return n;
        \\}
        \\export fn start() i32 { return count(8, 1) + count(2, 1) + count(1, 18.5); }
    , "start", 43);
}

test "addressed float locals keep one slot across nested first stores" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn shift(x: *f64, y: *f64) void { x.* = x.* + 5; y.* = y.* + 7; }
        \\fn run(a: bool, b: bool) u8 {
        \\    var x: f64 = undefined;
        \\    var y: f64 = undefined;
        \\    if (a) {
        \\        if (b) { x = 1; y = 2; } else { x = 3; y = 4; }
        \\        shift(&x, &y);
        \\    } else { x = 5; y = 3; }
        \\    return @intFromFloat(x + y);
        \\}
        \\export fn start() u8 { return run(true, true) + run(true, false) + run(false, false); }
    , "start", 42);
}

test "nested record initializer skips the join on early return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Edge = struct { a: u8, b: u8 };
        \\fn run(x: u8, y: u8) u8 {
        \\    const e: Edge = if (x < y) .{ .a = x, .b = 10 } else if (x > y) .{ .a = y, .b = 20 } else {
        \\        return 5;
        \\    };
        \\    return e.a + e.b;
        \\}
        \\export fn start() u8 { return run(3, 7) + run(9, 4) + run(6, 6); }
    , "start", 42);
}

test "a guarded label break skips an inline early return and its fallthrough writes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Result = struct { n: u8 };
        \\inline fn parse(c: u8) Result {
        \\    var n: u8 = 4;
        \\    if (c < 5) report: {
        \\        n = 7;
        \\        if (c == 0 or c == 1) break :report;
        \\        const data = [_]u8{ 2, 9 };
        \\        for (data) |b| if (b == c) break :report;
        \\        if (c <= 3) return .{ .n = 0 };
        \\        n = 9;
        \\    }
        \\    return .{ .n = n };
        \\}
        \\fn run(c: u8) u8 { return parse(c).n + 1; }
        \\export fn start() u8 {
        \\    if (run(0) != 8) return 1;
        \\    if (run(1) != 8) return 2;
        \\    if (run(2) != 8) return 3;
        \\    if (run(3) != 1) return 4;
        \\    if (run(4) != 10) return 5;
        \\    if (run(5) != 5) return 6;
        \\    return 42;
        \\}
    , "start", 42);
}

test "nested switch destructures labeled breaks under inline pointer captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { a: u8, b: u8 };
        \\const Box = struct { item: Item, mode: u8 };
        \\const Kind = enum(u8) { small = 2, large = 5 };
        \\fn pick(box: *Box) u8 {
        \\    const n, const k: Kind = out: switch (box.item) {
        \\        inline else => |*p| switch (box.mode) {
        \\            0 => {
        \\                p.* += 1;
        \\                break :out .{ p.*, .small };
        \\            },
        \\            1 => {
        \\                const v = p.* + 3;
        \\                break :out .{ v, .large };
        \\            },
        \\            else => unreachable,
        \\        },
        \\    };
        \\    return n + @backingInt(k);
        \\}
        \\export fn start() u8 {
        \\    var x: Box = .{ .item = .{ .a = 7 }, .mode = 0 };
        \\    var y: Box = .{ .item = .{ .b = 24 }, .mode = 1 };
        \\    if (pick(&x) != 10 or x.item.a != 8) return 1;
        \\    if (pick(&y) != 32 or y.item.b != 24) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "conditional record array selects a constant or a labeled local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct {
        \\    n: u32,
        \\    fn make(n: u32) [2]Item { return .{ .{ .n = 7 }, .{ .n = n } }; }
        \\    const table = init: { break :init make(35); };
        \\    fn check(item: Item) error{Zero}!void { if (item.n == 0) return error.Zero; }
        \\    fn pick(use_table: bool, n: u32) error{Invalid}!u32 {
        \\        const selected = if (use_table) table else build: {
        \\            const local = make(n);
        \\            local[1].check() catch return error.Invalid;
        \\            break :build local;
        \\        };
        \\        return sum(&selected);
        \\    }
        \\};
        \\fn sum(a: *const [2]Item) u32 { return a[0].n + a[1].n; }
        \\export fn start() u32 {
        \\    if ((Item.pick(true, 0) catch return 4) != 42) return 2;
        \\    if ((Item.pick(false, 9) catch return 5) != 16) return 3;
        \\    return Item.pick(false, 0) catch 1;
        \\}
    , "start", 1);
}

test "conditional record array pointer selects a prefix or an assigned local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Item = struct { n: u32 };
        \\const table = [3]Item{ .{ .n = 7 }, .{ .n = 35 }, .{ .n = 111 } };
        \\fn make(n: u32) [2]Item { return .{ .{ .n = 7 }, .{ .n = n } }; }
        \\fn sum(a: *const [2]Item) u32 { return a[0].n + a[1].n; }
        \\fn pick(use_table: bool, n: u32)
    ;
    const body =
        \\{
        \\    var local: [2]Item = undefined;
        \\    const selected = if (use_table) table[0..2] else build: {
        \\        local = make(n);
        \\        break :build &local;
        \\    };
    ;
    try tests.checkSource(&s, source ++ " u32 " ++ body ++
        \\    return sum(selected);
        \\}
        \\export fn start() u32 { return pick(true, 1) - pick(false, 9); }
    , "start", 26);
    testing.allocator.free(try s.compile(source ++ " *const [2]Item " ++ body ++
        \\    return selected;
        \\}
        \\export fn start() u32 { return sum(pick(false, 9)); }
    , "start"));
}

test "conditional record arrays require matching declarations and lengths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const A = struct { n: u8 };
        \\const B = struct { n: u8 };
        \\fn left() [1]A { return .{.{ .n = 42 }}; }
        \\fn pick(flag: bool) u8 {
        \\    const a = if (flag) left() else right();
        \\    return a[0].n;
        \\}
        \\export fn start() u8 { return pick(true); }
    ;
    try tests.checkSource(&s, head ++ "fn right() [1]A { return .{.{ .n = 3 }}; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "fn right() [1]B { return .{.{ .n = 3 }}; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "fn right() [2]A { return .{ .{ .n = 3 }, .{ .n = 4 } }; }", "start"));
}

test "conditional array initializer snapshots the selected value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn flip(a: [2]u8) [2]u8 {
        \\    return .{ a[1], a[0] };
        \\}
        \\fn pick(direct: bool) u32 {
        \\    var src: [2]u8 = .{ 2, 7 };
        \\    const saved = if (direct) src else flip(src);
        \\    src[0] = 9;
        \\    return saved[0] * 10 + saved[1];
        \\}
        \\export fn start() u32 {
        \\    if (pick(true) != 27) return 1;
        \\    if (pick(false) != 72) return 2;
        \\    return 0;
        \\}
    , "start", 0);
}

test "conditional fixed array return selects a local or a call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Order = enum { forward, reverse };
        \\fn swap(a: [3]u8) [3]u8 {
        \\    return .{ a[2], a[1], a[0] };
        \\}
        \\fn pick(order: Order, x: u8) [3]u8 {
        \\    var a: [3]u8 = undefined;
        \\    a[0] = x;
        \\    a[1] = 5;
        \\    a[2] = 9;
        \\    return if (order == .forward) a else swap(a);
        \\}
        \\export fn start() u32 {
        \\    const a = pick(.forward, 2);
        \\    const b = pick(.reverse, 4);
        \\    if (a[0] != 2 or a[1] != 5 or a[2] != 9) return 1;
        \\    if (b[0] != 9 or b[1] != 5 or b[2] != 4) return 2;
        \\    return 0;
        \\}
    , "start", 0);
}

test "loop transfers skip mutable destinations of a labeled switch destructure" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\export fn start() u32 {
        \\    var total: u32 = 0;
        \\    var i: u32 = 0;
        \\    outer: while (true) {
        \\        i += 1;
    ;
    const tail =
        \\, const delta = pick: switch (i) {
        \\            1 => .{ i, @as(u32, 3) },
        \\            2 => continue :outer,
        \\            4 => break :outer,
        \\            else => break :pick .{ total, i },
        \\        };
        \\        value += delta;
        \\        total += value;
        \\    }
        \\    return total;
        \\}
    ;
    inline for (.{ "var value", "var value: u32" }) |binding| {
        const image = try s.compile(head ++ "\n" ++ binding ++ tail, "start");
        defer testing.allocator.free(image);
    }
}

test "loop transfer skips labeled switch destructure and its tail" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u32 {
        \\    var total: u32 = 0;
        \\    var i: u32 = 0;
        \\    while (i < 3) : (i += 1) {
        \\        const a: []const u8, const b: ?[]const u8 = pick: switch (i) {
        \\            0 => {
        \\                const first: []const u8 = "ab";
        \\                break :pick .{ first, null };
        \\            },
        \\            1 => {
        \\                total += 7;
        \\                continue;
        \\            },
        \\            else => break :pick .{ "abcd", "12345" },
        \\        };
        \\        total += @intCast(10 * a.len + if (b) |old| old.len else 3);
        \\    }
        \\    return total;
        \\}
    , "start", 75);
}

test "labeled if chain joins two literal breaks with a runtime byte" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(c: u8) u8 {
        \\    const value = blk: {
        \\        if (c == 1) { break :blk '\n'; }
        \\        else if (c == 2) { break :blk 0; }
        \\        else { break :blk c; }
        \\    };
        \\    return value;
        \\}
        \\export fn start() u8 {
        \\    if (pick(1) != 10) return 1;
        \\    if (pick(2) != 0) return 2;
        \\    return pick(42);
        \\}
    , "start", 42);
}

test "a labeled block conditionally writes before breaking with a bound enum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Offset = enum(u32) { _ };
        \\fn pick(found: bool, p: *const Offset, count: *u8) u32 {
        \\    const fresh: Offset = @fromBackingInt(17);
        \\    const result = if (found) h: {
        \\        count.* += 1;
        \\        const old = p.*;
        \\        if (count.* == 1) count.* += 2;
        \\        break :h old;
        \\    } else fresh;
        \\    return @backingInt(result);
        \\}
        \\export fn start() u32 {
        \\    const old: Offset = @fromBackingInt(22);
        \\    var count: u8 = 0;
        \\    if (pick(false, &old, &count) != 17 or count != 0) return 1;
        \\    if (pick(true, &old, &count) != 22 or count != 3) return 2;
        \\    return pick(true, &old, &count) + count;
        \\}
    , "start", 26);
}

test "a conditional loop store can leave a returned integer field undefined" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn find(skip: bool, limit: u16) struct { value: u16, count: u16 } {
        \\    var value: u16 = undefined;
        \\    var count: u16 = 0;
        \\    search: {
        \\        if (skip) break :search;
        \\        while (true) {
        \\            if (count < limit) {
        \\                value = count + 37;
        \\                count += 1;
        \\            }
        \\            if (count >= limit) break;
        \\        }
        \\    }
    ;
    const source = head ++
        \\    return .{ .value = value, .count = count };
        \\}
        \\export fn start() u16 { return
    ;
    try tests.checkSource(&s, source ++ " find(false, 6).value; }", "start", 42);
    try tests.checkSource(&s, source ++ " find(true, 6).count + find(false, 0).count; }", "start", 0);
    try tests.checkSource(&s, source ++ " find(true, 6).value; }", "start", error.Uninitialized);
    try tests.checkSource(&s, source ++ " find(false, 0).value; }", "start", error.Uninitialized);
    try testing.expectError(error.Uninitialized, s.begin(head ++ "return .{ .value = value + 1, .count = count }; } export fn start() u16 { return find(true, 1).count; }", "start"));
}

test "a flag written under an error capture guards later iterations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn token(x: u8) error{Bad}!u8 { if (x == 0) return error.Bad; return x; }
        \\fn count(xs: []const u8) u8 {
        \\    var reported = false;
        \\    var n: u8 = 0;
        \\    for (xs, 0..) |x, i| {
        \\        if (token(x)) |y| {
        \\            if (y == 2 and !reported) {
        \\                reported = true;
        \\                n += @intCast(i);
        \\            }
        \\        } else |err| switch (err) { error.Bad => {}, }
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return count(&.{ 1, 0, 2, 2 }); }
    , "start", 2);
}

test "a labeled arm joins a guarded break and its fallback after shared statements" {
    const source =
        \\fn choose(a: u8, b: u8) u8 {
        \\    var n: u8 = 1;
        \\    const result = if (a >= 7) yes: {
        \\        n += 8;
        \\        if (b > 0) {
        \\            n += 3;
        \\            break :yes b == 2;
        \\        } else { n += 6; }
        \\        break :yes false;
        \\    } else no: {
        \\        n += 18;
        \\        break :no false;
        \\    };
        \\    return if (result) n + 20 else n;
        \\}
        \\export fn start() u8 {
        \\    if (choose(7, 2) != 32 or choose(7, 1) != 12) return 1;
        \\    if (choose(7, 0) != 15 or choose(6, 2) != 19) return 2;
        \\    return 42;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
    const bad = try std.mem.replaceOwned(u8, testing.allocator, source ++ "\x00", "break :yes false", "break :yes @as(u8, 3)");
    defer testing.allocator.free(bad);
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(bad[0 .. bad.len - 1 :0]));
}

test "a conditional slice arm runs stores and calls before the break" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn bump(p: *u8) void { p.* += 2; }
        \\fn run(full: bool) u8 {
        \\    var buf = [1]u8{1};
        \\    const data: []const u8 = if (full) "A" else block: {
        \\        buf[0] = 7;
        \\        bump(&buf[0]);
        \\        break :block &buf;
        \\    };
        \\    return data[0] + buf[0];
        \\}
        \\export fn start() u8 { return run(false) + run(true); }
    , "start", 84);
}

test "a deferred scalar write reaches the loop step and the next iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(limit: u32) u32 {
        \\    var i: u32 = 0;
        \\    var n: u32 = 1;
        \\    var sum: u32 = 0;
        \\    while (i < limit) : (i += 1) {
        \\        defer n += 2;
        \\        if (i == 1) continue;
        \\        if (i == 3) break;
        \\        sum += n;
        \\    }
        \\    return sum * 10 + n;
        \\}
        \\export fn start() u32 { return run(5); }
    , "start", 69);
}

test "conditional defer block updates a field on each loop exit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = struct { log: u32 = 0 };
        \\fn run(state: *State, fail: bool) error{Bad}!u32 {
        \\    var i: u32 = 0;
        \\    while (i < 4) : (i += 1) {
        \\        if (i == 0) continue;
        \\        defer {
        \\            if (i == 0 or i == 2) {
        \\                state.log = state.log * 10 + 7;
        \\            } else {
        \\                state.log = state.log * 10 + i;
        \\            }
        \\        }
        \\        if (i == 1) continue;
        \\        if (i == 3) {
        \\            if (fail) return error.Bad;
        \\            return state.log;
        \\        }
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u32 {
        \\    var a = State{};
        \\    var b = State{};
        \\    const value = run(&a, false) catch return 1;
        \\    if (value != 17 or a.log != 173) return 2;
        \\    _ = run(&b, true) catch return b.log;
        \\    return 3;
        \\}
    , "start", 173);
}

test "optional scalar arms scope bindings before a fallible break" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(n: u8) error{Bad}!u32 {
        \\    if (n == 2) return error.Bad;
        \\    return n * 10;
        \\}
        \\fn decode(flag: u8) error{Bad}!u32 {
        \\    const value: ?u32 = if (flag > 0) b: {
        \\        const size = flag + 1;
        \\        break :b try read(size);
        \\    } else null;
        \\    return value orelse 2;
        \\}
        \\export fn start() u32 {
        \\    const a = decode(0) catch return 1;
        \\    const b = decode(3) catch return 3;
        \\    _ = decode(1) catch return a + b;
        \\    return 4;
        \\}
    , "start", 42);
}

test "both record arms of an indexed assignment use the element result location" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { value: u16, tag: u8 };
        \\fn put(rows: []Row, i: usize, n: u16) void {
        \\    rows[i] = if (n < 10) Row{ .value = n + 7, .tag = 1 } else Row{ .value = n - 10, .tag = 2 };
        \\}
        \\export fn start() u16 {
        \\    var rows: [2]Row = undefined;
        \\    put(&rows, 1, 5);
        \\    put(&rows, 0, 40);
        \\    if (rows[1].tag != 1 or rows[0].tag != 2) return 1;
        \\    return rows[0].value + rows[1].value;
        \\}
    , "start", 42);
}

test "an integer block arm keeps loop-carried definitions live through exhaustion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn sum(limit: u16) u16 {
        \\    var total: u16 = 0;
        \\    var i: u16 = 0;
        \\    while (i < limit) {
        \\        const n = if (i < 2) i else more: {
        \\            const extra = i * 4;
        \\            break :more extra + 1;
        \\        };
        \\        total += n;
        \\        i += 1;
        \\    }
        \\    return total + i;
        \\}
        \\export fn start() u16 {
        \\    if (sum(0) != 0) return 1;
        \\    return sum(4);
        \\}
    , "start", 27);
}

test "integer block arms join writes alongside a widened signed result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(take: bool, x: i8, y: i16) i16 {
        \\    var n: i16 = 10;
        \\    const extra = if (take) a: {
        \\        n += 3;
        \\        const small = x;
        \\        break :a small;
        \\    } else b: {
        \\        n += 6;
        \\        const large = y;
        \\        break :b large;
        \\    };
        \\    return n + extra;
        \\}
        \\export fn start() u8 {
        \\    if (run(true, -5, 300) != 8) return 1;
        \\    if (run(false, -5, 300) != 316) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a loop local can be undefined and written again without touching the back edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(bytes: []const u8) u32 {
        \\    var n: u32 = 0;
        \\    for (bytes) |c| {
        \\        var local: u32 = c;
        \\        n += local;
        \\        local = undefined;
        \\        local = 4;
        \\        n += local;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u32 { return run("12"); }
    , "start", 107);
}

test "a loop store followed by a conditional discard invalidates the cached value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn run(stop: u32) u32 {
        \\    var left: u32 = 3;
        \\    var total: u32 = 0;
        \\    while (true) {
        \\        total += left;
        \\        left -= 1;
        \\        if (left == 0) {
        \\            left = undefined;
        \\        } else {
        \\            total += 1;
        \\        }
        \\        if (total == stop) break;
        \\    }
        \\    return total;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u32 { return run(8); }", "start", 8);
    try tests.checkSource(&s, source ++ "export fn start() u32 { return run(9); }", "start", error.ReachedUnreachable);
}

test "a carried integer can be discarded before a separate loop exit test" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn run(count: u32) u32 {
        \\    var left = count;
        \\    var total: u32 = 0;
        \\    while (true) {
        \\        total += left + 1;
        \\        if (left != 0) {
        \\            left -= 1;
        \\        } else {
        \\            left = undefined;
        \\            total += 1;
        \\        }
        \\        if (total == 11) break;
        \\    }
        \\    return total;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u32 { return run(3); }", "start", 11);
    // With only two left, the discard leaves total at 7 and the next iteration reads it.
    const invalid = source ++ "export fn start() u32 { return run(2); }";
    try tests.checkSource(&s, invalid, "start", error.ReachedUnreachable);
    const image = try s.compile(invalid, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .signal = .ILL });
}

test "a slice peer block preserves the loop's incoming bindings" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(bytes: []const u8) usize {
        \\    var n: usize = 0;
        \\    var total: usize = 0;
        \\    var buf: [1]u8 = undefined;
        \\    while (n < bytes.len) {
        \\        const part: []const u8 = if (n == 0) bytes else blk: {
        \\            buf[0] = bytes[n];
        \\            break :blk &buf;
        \\        };
        \\        total += part.len;
        \\        n += 1;
        \\    }
        \\    return total;
        \\}
        \\export fn start() usize { return run("abc"); }
    , "start", 5);
}

test "breaks supply the value and writes while a trailing continue advances the loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(input: []const u8) u32 {
        \\    var n: u32 = 0;
        \\    for (input) |c| {
        \\        const flag = found: {
        \\            if (c == 'a') break :found false;
        \\            if (c == 'b') {
        \\                n += 3;
        \\                break :found true;
        \\            }
        \\            n += 5;
        \\            continue;
        \\        };
        \\        n += if (flag) @as(u32, 20) else 10;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u32 { return run("acbb"); }
    , "start", 61);
}

test "guarded reads after a labeled loop see the last conditional store" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn pick(bytes: []const u8, read: bool) u8 {
        \\    var result: u8 = 9;
        \\    out: {
        \\        var last: u8 = undefined;
        \\        var i: usize = 0;
        \\        while (i < bytes.len) : (i += 1) {
        \\            switch (bytes[i]) {
        \\                0 => continue,
        \\                1 => break :out,
        \\                else => last = bytes[i],
        \\            }
        \\        }
        \\        if (read) { result = last; }
        \\    }
        \\    return result;
        \\}
    ;
    try tests.checkSource(&s, source ++
        \\export fn start() u8 {
        \\    return pick(&.{}, false) + pick(&.{ 4, 7, 0 }, true) + pick(&.{ 5, 1 }, true);
        \\}
    , "start", 25);
    const image = try s.compile(source ++ "export fn start() u8 { return pick(&.{0}, true); }", "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .signal = .ILL });
}

test "a comptime-selected trap in a typed initializer terminates only the path reaching it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn choose(comptime invalid: bool, ok: bool) u8 {
        \\    if (ok) return 42;
        \\    var x: u8 = if (invalid) unreachable else 3;
        \\    x += 1;
        \\    return x;
        \\}
        \\export fn start() u8 { return choose(
    ;
    try tests.checkSource(&s, head ++ "true, true); }", "start", 42);
    try tests.checkSource(&s, head ++ "true, false); }", "start", error.ReachedUnreachable);
    try tests.checkSource(&s, head ++ "false, false); }", "start", 4);
}

test "a conditional copy joins the updated offset with its record view" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const View = struct { bytes: []const u8 };
        \\fn pick(dest: []u8, src: View, copy: bool) usize {
        \\    var used: usize = 1;
        \\    const v = if (copy) blk: {
        \\        const start = used;
        \\        @memcpy(dest[used..][0..src.bytes.len], src.bytes);
        \\        used += src.bytes.len;
        \\        break :blk View{ .bytes = dest[start..used] };
        \\    } else src;
        \\    dest[1] = 10;
        \\    return used + v.bytes[0];
        \\}
        \\export fn entry() usize {
        \\    var buf: [3]u8 = undefined;
        \\    const view = View{ .bytes = "ab" };
        \\    return pick(&buf, view, false) + pick(&buf, view, true);
        \\}
    , "entry", 111);
}

test "a folded trap closes a loop with an inline return without running its step" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\inline fn scan(n: u8) u8 {
        \\    var i: u8 = 0;
        \\    while (i < n) : (i += 1) {
        \\        if (n == 1) return 35;
        \\        if (true) unreachable;
        \\    }
        \\    return 7;
        \\}
        \\fn run(n: u8) u8 { return scan(n); }
        \\export fn start() u8 { return run(0) + run(
    ;
    try tests.checkSource(&s, source ++ "1); }", "start", 42);
    try tests.checkSource(&s, source ++ "2); }", "start", error.ReachedUnreachable);
}

test "an inline return can skip the first store without defining the continuing edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\inline fn calc(x: u8) u8 {
        \\    var n: u8 = undefined;
        \\    if (x > 1) {
        \\        if (x == 2) return 7;
        \\        n = 10;
        \\    } else {
    ;
    const tail =
        \\        n = 22;
        \\    }
        \\    return n + x;
        \\}
        \\fn go(x: u8) u8 { return calc(x); }
        \\export fn start() u8 { return go(2) + go(3) + go(0); }
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "if (x == 1)" ++ tail, "start"));
}

test "a local orelse break runs the tail that a labeled loop exit skips" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn next(i: u8, stop: u8) ?u8 { return if (i == stop) null else i; }
        \\fn run(n: u8, stop: u8) u8 {
        \\    var i: u8 = 0;
        \\    finish: {
        \\        if (n == 0) break :finish;
        \\        while (i < n) {
        \\            i += 1;
        \\            const v = next(i, stop) orelse break;
        \\            if (v == 4) break :finish;
        \\        }
        \\        var j: u8 = 9;
        \\        j += 1;
        \\        i += j;
        \\    }
        \\    return i;
        \\}
        \\export fn start() u8 {
        \\    if (run(7, 3) != 13) return 1;
        \\    if (run(7, 6) != 4) return 2;
        \\    if (run(2, 6) != 12) return 3;
        \\    if (run(0, 6) != 0) return 4;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a merged integer guards a partial float definition" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fill(n: u8) u8 {
        \\    var k: i32 = 3;
        \\    var x: f64 = undefined;
        \\    if (n < 4) {
        \\        if (n == 2) { k = 0; x = 11; }
        \\    }
        \\    if (k != 0) { k = 0; x = 17; }
        \\    return @intFromFloat(x);
        \\}
        \\fn skip(n: i32) u8 {
        \\    var k: i32 = undefined;
        \\    var x: f32 = undefined;
        \\    if (n < 3) { k = n; x = 23; } else { k = 0; }
        \\    if (k == 0) return 5;
        \\    return @intFromFloat(x);
        \\}
        \\fn single(n: i32) u8 {
        \\    var k: i32 = 0;
        \\    var x: f32 = undefined;
        \\    if (n > 0) { k = n; x = 13; }
        \\    if (0 == k) x = 19;
        \\    return @intFromFloat(x);
        \\}
        \\export fn probe() u8 {
        \\    return fill(1) + fill(2) + fill(4) + skip(-1) + skip(0) + skip(3) + single(1) + single(0);
        \\}
    , "probe", 110);
    const prefix =
        \\export fn probe(n: i32) u8 {
        \\    var k: i32 = 0;
        \\    var x: f32 = undefined;
        \\    if (n > 0) { k = n; x = 23; }
    ;
    inline for (.{
        "if (k != 0) return 5;",
        "if (k == 1) return 5;",
        "k = n; if (k == 0) return 5;",
        "x = undefined; if (k == 0) return 5;",
        "if (k == 0) x += 2;",
    }) |guard| {
        _ = try s.request("root.zig", null);
        try testing.expectError(error.Uninitialized, s.supply(prefix ++ guard ++ "return @intFromFloat(x); }"));
    }
}

test "nested value breaks after writes skip the rest of each arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(a: bool, b: bool) u32 {
        \\    var n: u32 = 1;
        \\    var v: u32 = out: {
        \\        if (a) {
        \\            n += 2;
        \\            if (b) {
        \\                n += 4;
        \\                break :out undefined;
        \\            }
        \\            n += 8;
        \\            break :out n;
        \\        }
        \\        if (b) {
        \\            n += 16;
        \\            break :out undefined;
        \\        }
        \\        break :out @as(u16, 23);
        \\    };
        \\    if (b) v = 0;
        \\    return n + v;
        \\}
        \\export fn start() u32 {
        \\    if (pick(true, true) != 7 or pick(true, false) != 22) return 1;
        \\    if (pick(false, true) != 17) return 2;
        \\    return pick(false, false);
        \\}
    , "start", 24);
}

test "guarded block writes join with an inferred integer break" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn pick(n: u16) u16 {
        \\    var extra: u16 = 3;
        \\    const count = b: {
        \\        if (n < 4) {
        \\            @branchHint(.unlikely);
        \\            extra = 17;
        \\            break :b 0;
        \\        }
        \\        const len = n - 4;
        \\        extra += 2;
        \\        break :b len;
        \\    };
        \\    return count + extra;
        \\}
        \\export fn start() u16 { return pick(3) * 2 + pick(305); }
    ;
    try tests.checkSource(&s, source, "start", 340);
}

test "conditional union initializer selects a literal or copies a field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Part = union(enum) { raw: []const u8, encoded: []const u8 };
        \\const Item = struct { path: Part };
        \\fn read(item: Item, replace: bool) usize {
        \\    const path: Part = if (replace) .{ .encoded = "/" } else item.path;
        \\    return switch (path) { .raw => |v| v.len, .encoded => |v| v.len + 10 };
        \\}
        \\export fn start() usize {
        \\    const item: Item = .{ .path = .{ .raw = "abc" } };
        \\    return read(item, false) * 10 + read(item, true);
        \\}
    , "start", 41);
}

test "conditional union initializer resolves a namespace-qualified type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Box = struct {
        \\    pub const Choice = union(enum) { first: u8, second: u8 };
        \\};
        \\fn choose(n: ?u8) u8 {
        \\    const choice: Box.Choice = if (n) |x| .{ .first = x } else .{ .second = 6 };
        \\    return switch (choice) { .first => |x| x, .second => |y| y * 5 };
        \\}
        \\export fn start() u8 {
        \\    return choose(12) + choose(null);
        \\}
    , "start", 42);
}

test "conditional union initializer selects a declared constant or a tag in a switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { fast, slow };
        \\const State = union(enum) {
        \\    none, size: u64, count: usize,
        \\    pub const initial: State = .{ .count = 7 };
        \\};
        \\fn run(mode: ?Mode, size: ?u64) u8 {
        \\    const state: State = if (mode) |m| switch (m) {
        \\        .fast => .initial,
        \\        .slow => .none,
        \\    } else if (size) |n| .{ .size = n } else .initial;
        \\    return switch (state) { .none => 1, .size => |n| @intCast(n), .count => |n| @intCast(n) };
        \\}
        \\export fn start() u8 {
        \\    if (run(.fast, 3) != 7 or run(.slow, null) != 1) return 0;
        \\    return run(null, 5) * 10 + run(null, null);
        \\}
    , "start", 57);
}

test "conditional union initializer forwards the result pointer into a captured switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { automatic, fixed, off };
        \\const State = union(enum) {
        \\    none, count: u8,
        \\    pub const initial: State = .{ .count = 7 };
        \\};
        \\fn pick(mode: ?Mode, n: u8) u8 {
        \\    const state: State = if (mode) |m| switch (m) {
        \\        .automatic => .initial,
        \\        .fixed => .{ .count = n },
        \\        .off => .none,
        \\    } else .{ .count = n + 1 };
        \\    return switch (state) { .none => 3, .count => |v| v };
        \\}
        \\export fn start() u8 {
        \\    if (pick(.automatic, 9) != 7 or pick(.off, 13) != 3) return 1;
        \\    return pick(.fixed, 30) + pick(null, 11);
        \\}
    , "start", 42);
}

test "nested conditional union initializer captures pointers or returns an error" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = extern struct { value: u32 };
        \\const Box = struct {
        \\    const Choice = union(enum) { item: *Item, list: [*]u32 };
        \\    fn choose(a: ?*Item, b: ?[*]u32) error{Missing}!u32 {
        \\        const choice: Choice = if (a) |x| .{ .item = x } else if (b) |y| .{ .list = y } else return error.Missing;
        \\        return switch (choice) { .item => |p| p.value, .list => |p| p[1] };
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var item = Item{ .value = 17 };
        \\    var items = [_]u32{ 9, 25 };
        \\    const first = Box.choose(&item, &items) catch return 0;
        \\    const second = Box.choose(null, &items) catch return 0;
        \\    _ = Box.choose(null, null) catch return first + second;
        \\    return 0;
        \\}
    , "start", 42);
}

test "conditional union captures round trip integer addresses from locals" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const pick =
        \\const Entry = extern struct { n: u32 };
        \\const Choice = union(enum) { entry: *Entry, words: [*]u32 };
        \\fn pick(tag: usize, addr: usize) error{Missing}!usize {
        \\    var ptr: ?*Entry = null;
        \\    var words: ?[*]u32 = null;
        \\    switch (tag) {
        \\        3 => ptr = @ptrFromInt(addr),
        \\        4 => words = @ptrFromInt(addr),
        \\        else => {},
        \\    }
        \\    const choice: Choice = if (ptr) |p| .{ .entry = p } else if (words) |w| .{ .words = w } else return error.Missing;
        \\    return switch (choice) { .entry => |p| @intFromPtr(p), .words => |w| @intFromPtr(w) + 1 };
        \\}
        \\export fn start() usize {
        \\    if ((pick(3, 64) catch return 1) != 64) return 2;
    ;
    try tests.checkSource(&s, pick ++ "return pick(4, 64) catch 3; }", "start", 65);
    try tests.checkSource(&s, pick ++ "var n: u32 = 5; return (pick(4, @intFromPtr(&n)) catch 3) - @intFromPtr(&n); }", "start", 1);
    try tests.checkSource(&s, pick ++ "var item = Entry{ .n = 5 }; return (pick(3, @intFromPtr(&item)) catch 3) - @intFromPtr(&item); }", "start", 0);
}

test "conditional union captures pass local pointers across callee edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const reader = @import("reader.zig");
        \\const Choice = union(enum) { words: [*]u32, empty };
        \\export fn start() usize {
        \\    var item: u32 = 41;
        \\    var ptr: ?[*]u32 = null;
        \\    ptr = @ptrFromInt(@intFromPtr(&item));
        \\    const choice: Choice = if (ptr) |p| .{ .words = p } else return 0;
        \\    return switch (choice) { .words => |p| reader.read(p), .empty => 0 };
        \\}
    ;
    const head = "var saved: ?[*]u32 = null; pub fn read(p: [*]u32) usize { ";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "reader.zig", .bytes = head ++ "return p[0]; }" },
    };
    try tests.checkFiles(&s, &files, "start", 41);
    files[1].bytes = head ++ "return p[0] + 1; }";
    try tests.checkFiles(&s, &files, "start", 42);
    try testing.expectEqual(1, s.committed.?.reused);
    files[1].bytes = head ++ "saved = p; return p[0]; }";
    try tests.checkFiles(&s, &files, "start", 41);
    try testing.expectEqual(1, s.committed.?.reused);
    files[1].bytes = head ++ "return @intFromPtr(p); }";
    testing.allocator.free(try s.compileFiles(&files, "start"));
    try testing.expectEqual(1, s.committed.?.reused);
}

test "conditional assignment to a tagged field mixes a bare tag and a payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const State = union(enum) { ready, remaining: u64 };
        \\const Item = struct { state: State };
        \\fn update(item: *Item, len: u64) void {
        \\    item.state = if (len == 0) .
    ;
    const tail =
        \\ else .{ .remaining = len };
        \\}
        \\fn run(n: u64) u64 {
        \\    var item: Item = .{ .state = .{ .remaining = 91 } };
        \\    update(&item, n);
        \\    return switch (item.state) { .ready => 5, .remaining => |v| v };
        \\}
        \\export fn start() u64 { return run(0) + run(37); }
    ;
    try tests.checkSource(&s, head ++ "ready" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "remaining" ++ tail, "start"));
}

test "conditional tags assigned to a union field require single-value payloads" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const State = union(enum) { more, count: u16, done };
        \\const Item = struct { state: State, last: bool };
        \\fn update(item: *Item) void {
        \\    item.state = if (item.last) .done else .
    ;
    const suffix =
        \\;
        \\}
        \\fn run(last: bool) u8 {
        \\    var item: Item = .{ .state = .{ .count = 9 }, .last = last };
        \\    update(&item);
        \\    return switch (item.state) { .more => 4, .done => 2, .count => 0 };
        \\}
        \\export fn start() u8 { return run(false) * 10 + run(true); }
    ;
    try tests.checkSource(&s, prefix ++ "more" ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "count" ++ suffix, "start"));
}

test "an optional break guards enum choices and a switch adjusts a labeled argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { fd: ?i32 };
        \\fn lookup(p: *u8, found: bool) bool {
        \\    p.* += 1;
        \\    return found;
        \\}
        \\fn size(n: usize) u8 { return @intCast(n); }
        \\fn choose(options: Options, found: bool, p: *u8) u8 {
        \\    const Action = enum { nothing, edit, delete, add };
        \\    const action: Action = a: {
        \\        const fd = options.fd orelse break :a .nothing;
        \\        const exists = lookup(p, found);
        \\        if (fd >= 0) {
        \\            break :a if (exists) .edit else .add;
        \\        } else {
        \\            if (exists) break :a .delete;
        \\        }
        \\        break :a .nothing;
        \\    };
        \\    const count = size(b: {
        \\        var len: usize = 10;
        \\        switch (action) {
        \\            .add => len += 1,
        \\            .delete => len -= 1,
        \\            .nothing, .edit => {},
        \\        }
        \\        break :b len;
        \\    });
        \\    return if (action == .edit) count + 20 else count;
        \\}
        \\export fn start() u8 {
        \\    var calls: u8 = 0;
        \\    if (choose(.{ .fd = null }, true, &calls) != 10 or calls != 0) return 1;
        \\    if (choose(.{ .fd = 0 }, true, &calls) != 30) return 2;
        \\    if (choose(.{ .fd = -1 }, true, &calls) != 9) return 3;
        \\    if (choose(.{ .fd = 2 }, false, &calls) != 11) return 4;
        \\    if (choose(.{ .fd = -2 }, false, &calls) != 10) return 5;
        \\    return calls + 38;
        \\}
    , "start", 42);
}

test "an optional capture runs fallible statements before joining its labeled value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{ Missing, Bad };
        \\fn low(n: u8) E!u8 {
        \\    if (n == 0) return error.Missing;
        \\    if (n == 1) return error.Bad;
        \\    return n;
        \\}
        \\fn high(n: u8) ?u8 { return if (n == 2) null else n + 2; }
        \\fn add(lo: u8, hi: u8) E!u8 {
        \\    if (lo == 3) return error.Bad;
        \\    return lo + hi;
        \\}
        \\fn range(n: u8) E!u8 {
        \\    var out: u8 = 7;
        \\    const added = if (low(n)) |lo| yes: {
        \\        if (high(n)) |hi| {
        \\            out = try add(lo, hi);
        \\            break :yes true;
        \\        }
        \\        out += 4;
        \\        break :yes false;
        \\    } else |err| no: {
        \\        if (err != error.Missing) return err;
        \\        break :no false;
        \\    };
        \\    return if (added) out else out + 1;
        \\}
        \\export fn start() u8 {
        \\    if ((range(0) catch 100) != 8) return 1;
        \\    if ((range(1) catch 101) != 101) return 2;
        \\    if ((range(2) catch 102) != 12) return 3;
        \\    if ((range(3) catch 103) != 103) return 4;
        \\    return range(20) catch 104;
        \\}
    , "start", 42);
}

test "a discarded optional can break with an enum after a loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u32) { none = 1, found = 10 };
        \\fn finish(count: *u32) Index { count.* += 10; return .found; }
        \\fn run(first: ?u32, second: ?u32, count: *u32) u32 {
        \\    const index: Index = if (first) |_| pick: {
        \\        var n: u32 = 0;
        \\        while (n < 2) : (n += 1) count.* += 1;
        \\        _ = second orelse break :pick .none;
        \\        break :pick finish(count);
        \\    } else .none;
        \\    return @backingInt(index);
        \\}
        \\export fn start() u32 {
        \\    var count: u32 = 0;
        \\    const sum = run(null, 3, &count) + run(1, null, &count) + run(1, 2, &count);
        \\    return count + sum;
        \\}
    , "start", 26);
}

test "a record field guard skips later bindings on null and propagates errors on success" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Part = struct {
        \\    n: u8,
        \\    pub const none: Part = .{ .n = 19 };
        \\};
        \\const Result = struct { first: u8, part: Part };
        \\fn get(text: []const u8) error{Empty}!Part {
        \\    if (text.len == 0) return error.Empty;
        \\    return .{ .n = text[0] };
        \\}
        \\fn resolve(input: ?[]const u8) error{Empty}!Result {
        \\    return .{ .first = 5, .part = b: {
        \\        const text = input orelse break :b .none;
        \\        const sub = text[1..];
        \\        break :b try get(sub);
        \\    } };
        \\}
        \\export fn start() u8 {
        \\    const a = resolve(null) catch return 1;
        \\    const b = resolve("a!") catch return 2;
        \\    _ = resolve("x") catch return a.part.n + b.part.n + b.first;
        \\    return 0;
        \\}
    , "start", 57);
}

test "a returning initializer runs the selected stores and defers without binding a value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(take: bool, p: *u8) u8 {
        \\    defer p.* += 1;
        \\    var a = if (take) {
        \\        p.* += 2;
        \\        return 7;
        \\    } else true;
        \\    _ = &a;
        \\    return if (a) 11 else 1;
        \\}
        \\fn fixed(p: *u8) u8 {
        \\    defer p.* += 1;
        \\    var a = if (2 < 1) false else {
        \\        p.* += 4;
        \\        return 13;
        \\    };
        \\    _ = &a;
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    var x: u8 = 0;
        \\    const a = run(true, &x);
        \\    const b = run(false, &x);
        \\    const c = fixed(&x);
        \\    return a + b + c + x;
        \\}
    , "start", 40);
}

test "a mutable catch binding can skip a labeled loop body or propagate the error" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Iter = struct { n: u8 };
        \\fn read(path: u8) error{Missing,Bad}!Iter {
        \\    if (path == 1) return error.Missing;
        \\    if (path == 2) return error.Bad;
        \\    return .{ .n = 5 };
        \\}
        \\fn run(path: u8) error{Missing,Bad}!u8 {
        \\    var total: u8 = 1;
        \\    var i: u8 = 0;
        \\    while (i < 2) : (i += 1) {
        \\        done: {
        \\            var iter = read(path) catch |err| {
        \\                if (err != error.Missing) return err;
        \\                break :done;
        \\            };
        \\            iter.n += i;
        \\            total += iter.n;
        \\        }
        \\        total += 1;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 {
        \\    if ((run(0) catch 0) != 14) return 1;
        \\    if ((run(1) catch 0) != 3) return 2;
        \\    if (run(2)) |_| return 3 else |err| if (err != error.Bad) return 4;
        \\    return 0;
        \\}
    , "start", 0);
}

test "catch break leaves a selected branch and runs the label's defer once" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(fail: bool) error{Failed}!void {
        \\    if (fail) return error.Failed;
        \\}
        \\fn run(n: u8) u8 {
        \\    var x: u8 = 1;
        \\    done: {
        \\        defer x += 1;
        \\        if (true) { check(n == 1) catch break :done; }
        \\        x += 10;
        \\        check(n == 2) catch break :done;
        \\        x += 20;
        \\    }
        \\    return x;
        \\}
        \\export fn start() u8 { return run(1) * 4 + run(2) * 2 + run(3); }
    , "start", 64);
}

test "catch switch breaks carry assignments through both cleanups and skip the tail" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(n: u8) error{Stop, Retry}!void {
        \\    if (n == 1) return error.Stop;
        \\    if (n == 2) return error.Retry;
        \\}
        \\fn run(input: ?u8) u8 {
        \\    var x: u8 = 1;
        \\    done: {
        \\        defer x += 1;
        \\        if (input) |n| if (n > 0) {
        \\            defer x *= 2;
        \\            x += n;
        \\            check(n) catch |err| switch (err) {
        \\                error.Stop => { x += 3; break :done; },
        \\                error.Retry => x += 5,
        \\            };
        \\            x += 10;
        \\        };
        \\        x += 8;
        \\    }
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    if (run(1) != 11 or run(2) != 45) return 1;
        \\    if (run(3) != 37 or run(null) != 10) return 2;
        \\    return 0;
        \\}
    , "start", 0);
}

test "catch switch default break excludes success and the returning error" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(n: u8) error{Stop, Retry}!void {
        \\    if (n == 1) return error.Stop;
        \\    if (n == 2) return error.Retry;
        \\}
        \\fn run(input: ?u8, enabled: bool) u8 {
        \\    var x: u8 = 3;
        \\    done: {
        \\        defer x *= 2;
        \\        if (enabled) {
        \\            if (input) |n| {
        \\                x += n;
        \\                check(n) catch |err| switch (err) {
        \\                    error.Retry => return 41,
        \\                    else => break :done,
        \\                };
        \\                return 50;
        \\            }
        \\        }
        \\    }
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    if (run(1, true) != 8 or run(2, true) != 41 or run(3, true) != 50) return 1;
        \\    if (run(1, false) != 6 or run(null, true) != 6) return 2;
        \\    return 0;
        \\}
    , "start", 0);
}

test "nested catch breaks carry payload writes and skip both tails after cleanup" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(fail: bool) error{Failed}!void {
        \\    if (fail) return error.Failed;
        \\}
        \\fn run(input: ?u8) u8 {
        \\    var x: u8 = 1;
        \\    done: {
        \\        defer x += 1;
        \\        if (input) |n| if (n > 0) {
        \\            defer x *= 2;
        \\            x += n;
        \\            check(n == 1) catch break :done;
        \\            x += 4;
        \\            check(n == 2) catch break :done;
        \\            x += 8;
        \\        };
        \\        x += 16;
        \\    }
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    if (run(null) != 18 or run(0) != 18) return 1;
        \\    if (run(1) != 5 or run(2) != 15) return 2;
        \\    return run(3);
        \\}
    , "start", 49);
}

test "selected conditional block unwinds returns and breaks at different scopes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum { ok, fail, other };
        \\fn mark(log: *u32, n: u32) void { log.* = log.* * 10 + n; }
        \\fn pick(log: *u32, code: E) error{Busy}!u8 {
        \\    defer mark(log, 5);
        \\    errdefer mark(log, 4);
        \\    const result: E = if (false) @compileError("unused") else blk: {
        \\        defer mark(log, 2);
        \\        errdefer mark(log, 1);
        \\        const err = code;
        \\        if (err == .ok) return 7;
        \\        if (err == .fail) return error.Busy;
        \\        break :blk err;
        \\    };
        \\    mark(log, 3);
        \\    return if (result == .other) 8 else 0;
        \\}
        \\export fn start() u8 {
        \\    var log: u32 = 0;
        \\    const a = pick(&log, .ok) catch return 1;
        \\    if (a != 7 or log != 25) return 2;
        \\    log = 0;
        \\    const b = pick(&log, .fail) catch 9;
        \\    if (b != 9 or log != 1245) return 3;
        \\    log = 0;
        \\    const c = pick(&log, .other) catch return 4;
        \\    if (c != 8 or log != 235) return 5;
        \\    return 42;
        \\}
    , "start", 42);
}

test "conditional value break propagates only the selected call before label cleanup" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Item = struct { n: u8 };
        \\fn mark(log: *u32, digit: u32) void { log.* = log.* * 10 + digit; }
        \\fn make(log: *u32, n: u8, fail: bool) error{Busy}!Item {
        \\    mark(log, n);
        \\    if (fail) return error.Busy;
        \\    return .{ .n = n };
        \\}
        \\fn pick(log: *u32, first: ?u8, fail: bool) error{Busy}!u8 {
        \\    defer mark(log, 6);
        \\    errdefer mark(log, 5);
        \\    const item = selected: {
        \\        defer mark(log, 3);
        \\        errdefer mark(log, 4);
        \\        if (first) |n| break :selected try make(log, n, fail);
        \\        break :selected try make(log, 2, fail);
        \\    };
        \\    mark(log, 7);
        \\    return item.n;
        \\}
        \\export fn start() u8 {
        \\    var log: u32 = 0;
        \\    const a = pick(&log, 1, false) catch return 1;
        \\    if (a != 1 or log != 1376) return 2;
        \\    log = 0;
        \\    const b = pick(&log, null, false) catch return 3;
        \\    if (b != 2 or log != 2376) return 4;
        \\    log = 0;
        \\    const c = pick(&log, 1, true) catch 9;
        \\    if (c != 9 or log != 14356) return 5;
        \\    log = 0;
        \\    const d = pick(&log, null, true) catch 9;
        \\    if (d != 9 or log != 24356) return 6;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    const image = try s.compile(source, "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "runtime record initializer selects a literal or propagates a fallible constructor" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct {
        \\    n: u8,
        \\    fn make(count: *u8, fail: bool) error{Busy}!Item {
        \\        count.* += 1;
        \\        if (fail) return error.Busy;
        \\        return .{ .n = 23 };
        \\    }
        \\};
        \\fn pick(skip: bool, fail: bool, count: *u8) error{Busy}!u8 {
        \\    const item: Item = if (skip) .{ .n = 7 } else try .make(count, fail);
        \\    count.* += 4;
        \\    return item.n;
        \\}
        \\export fn start() u8 {
        \\    var count: u8 = 0;
        \\    const a = pick(true, true, &count) catch return 0;
        \\    const b = pick(false, false, &count) catch return 1;
        \\    const c = pick(false, true, &count) catch 2;
        \\    return a + b + c + count;
        \\}
    , "start", 42);
}

test "optional imported record pointer keeps the selected local address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\fn pick(n: ?u32) u32 {
        \\    var buf: api.Item = undefined;
        \\    const ptr: ?*api.Item = if (n) |v| fill: {
        \\        buf = .{ .n = v };
        \\        break :fill &buf;
        \\    } else null;
        \\    if (ptr == null) return 7;
        \\    if (@intFromPtr(ptr) != @intFromPtr(&buf)) return 0;
        \\    return buf.n;
        \\}
        \\export fn start() u32 { return pick(35) + pick(null); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = "pub const Item = extern struct { n: u32 }; pub const Other = extern struct { n: u32 };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes =
        \\const api = @import("api.zig");
        \\fn pick(flag: bool) ?*api.Item {
        \\    var buf: api.Item = undefined;
        \\    const ptr: ?*api.Item = if (flag) null else &buf;
        \\    return ptr;
        \\}
        \\export fn start() u8 { return @intFromBool(pick(false) == null); }
    ;
    testing.allocator.free(try s.compileFiles(&files, "start"));
    files[0].bytes =
        \\const api = @import("api.zig");
        \\fn pick(flag: bool) bool {
        \\    var buf: api.Other = undefined;
        \\    const ptr: ?*api.Item = if (flag) &buf else null;
        \\    return ptr == null;
        \\}
        \\export fn start() u8 { return @intFromBool(pick(true)); }
    ;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a labeled assignment runs only the selected calls in order around a local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn push(p: *u8, x: u8) void { p.* = p.* * 10 + x; }
        \\fn read(p: *u8) u8 { return p.*; }
        \\fn run(b: bool, enabled: bool) u8 {
        \\    var n: u8 = 0;
        \\    var x: u8 = 9;
        \\    if (enabled) {
        \\        x = out: {
        \\            if (b) {
        \\                push(&n, 3);
        \\                break :out read(&n);
        \\            } else {
        \\                push(&n, 1);
        \\                const marker = read(&n);
        \\                push(&n, 7);
        \\                break :out read(&n) - marker;
        \\            }
        \\        };
        \\        x += 2;
        \\    }
        \\    return n + x;
        \\}
        \\export fn start() u8 {
        \\    if (run(true, true) != 8 or run(false, false) != 9) return 1;
        \\    return run(false, true);
        \\}
    , "start", 35);
}

test "both arms break to the same label and evaluate their locals once" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var calls: u8 = 0;
        \\fn mark(n: u8) u8 {
        \\    calls += 1;
        \\    return n + 2;
        \\}
        \\fn pick(first: bool, input: u8) u8 {
        \\    const x = blk: {
        \\        if (first) {
        \\            break :blk switch (input) { 0, 1 => @as(u8, 3), else => 4 };
        \\        } else {
        \\            const n = mark(input);
        \\            break :blk n + n;
        \\        }
        \\    };
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    const a = pick(true, 1);
        \\    const b = pick(false, 17);
        \\    return a + b + calls;
        \\}
    , "start", 42);
}

test "a labeled arm assigns the array before yielding its address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(skip: bool, n: u8) u8 {
        \\    var buf: [2]u8 = .{ 3, 4 };
        \\    const data = if (skip) &buf else fill: {
        \\        buf = .{ n, 9 };
        \\        break :fill &buf;
        \\    };
        \\    return data[0] + data[1];
        \\}
        \\export fn start() u8 { return pick(true, 7) + pick(false, 26); }
    , "start", 42);
}

test "null preserves an array pointer's bound and constness" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(skip: bool, n: u8) u8 {
        \\    var buf: [2]u8 = undefined;
        \\    var maybe = if (skip) null else fill: {
        \\        buf = .{ n, 9 };
        \\        break :fill &buf;
        \\    };
        \\    const data = maybe orelse return 3;
        \\    maybe = null;
        \\    if (maybe != null) return 4;
        \\    data[1] += data[0];
        \\    return buf[1];
        \\}
        \\fn read(take: bool, buf: *const [2]u8) u8 {
        \\    const maybe = if (take) buf else null;
        \\    if (@TypeOf(maybe) != @TypeOf(null, buf)) return 6;
        \\    const data = maybe orelse return 1;
        \\    if (@TypeOf(data) != *const [2]u8) return 8;
        \\    return data[1];
        \\}
        \\export fn start() u8 {
        \\    const buf = [2]u8{ 4, 7 };
        \\    return pick(true, 5) + pick(false, 22) + read(true, &buf) + read(false, &buf);
        \\}
    , "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn write(take: bool, buf: *const [2]u8) u8 {
        \\    const maybe = if (take) buf else null;
        \\    const data = maybe orelse return 0;
        \\    data[0] = 7;
        \\    return data[0];
        \\}
        \\export fn start() u8 { const buf = [2]u8{ 1, 2 }; return write(true, &buf); }
    , "start"));
    testing.allocator.free(try s.compile(
        \\fn escape(take: bool, fallback: *[2]u8) *[2]u8 {
        \\    var buf = [2]u8{ 1, 2 };
        \\    const maybe = if (take) &buf else null;
        \\    const data = maybe orelse return fallback;
        \\    return data;
        \\}
        \\export fn start() u8 { var buf: [2]u8 = undefined; return escape(true, &buf)[0]; }
    , "start"));
}

test "a labeled break initializes a returned aggregate field after its effects" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { x: u32, y: u32 };
        \\const Output = struct { pair: Pair };
        \\var calls: u32 = 0;
        \\fn make(n: u32) error{Stopped}!Output {
        \\    return .{ .pair = pair: {
        \\        if (n == 0) return error.Stopped;
        \\        calls += 1;
        \\        break :pair .{ .x = n, .y = calls };
        \\    } };
        \\}
        \\export fn start() u32 {
        \\    const out = make(41) catch return 1;
        \\    _ = make(0) catch return out.pair.x + out.pair.y * calls;
        \\    return 2;
        \\}
    , "start", 42);
}

test "later return fields run once after either break from the first field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { x: u8, y: u8 };
        \\const Out = struct { pair: Pair, after: u8 };
        \\var calls: u8 = 0;
        \\fn mark(n: u8) u8 {
        \\    calls += n;
        \\    return calls;
        \\}
        \\fn make(n: ?u8) Out {
        \\    return .{ .pair = pair: {
        \\        if (n) |v| break :pair .{ .x = v, .y = mark(3) };
        \\        break :pair .{ .x = 9, .y = mark(5) };
        \\    }, .after = mark(1) };
        \\}
        \\export fn start() u8 {
        \\    const a = make(7);
        \\    if (a.pair.x != 7 or a.pair.y != 3 or a.after != 4) return 1;
        \\    const b = make(null);
        \\    if (b.pair.x != 9 or b.pair.y != 9 or b.after != 10) return 2;
        \\    return calls;
        \\}
    , "start", 10);
}

test "a labeled return field snapshots earlier reads before either break" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Source = struct { x: u8, flag: bool };
        \\const Pair = struct { x: u8, y: u8 };
        \\const Out = struct { before: u8, flag: bool, pair: ?Pair, after: u8 };
        \\fn make(p: *Source, skip: bool) Out {
        \\    return .{ .before = p.x, .flag = p.flag, .pair = pair: {
        \\        p.x += 3;
        \\        p.flag = false;
        \\        if (skip) break :pair null;
        \\        p.x += 2;
        \\        break :pair .{ .x = p.x, .y = 5 };
        \\    }, .after = p.x };
        \\}
        \\export fn start() u8 {
        \\    var p: Source = .{ .x = 34, .flag = true };
        \\    const a = make(&p, true);
        \\    if (a.before != 34 or !a.flag or a.pair != null or a.after != 37) return 1;
        \\    const b = make(&p, false);
        \\    if (b.before != 37 or b.flag or b.after != 42) return 2;
        \\    return b.pair.?.x;
        \\}
    , "start", 42);
}

test "branch hints leave short circuit and fallback effects on the selected edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var trace: u8 = 0;
        \\fn mark(n: u8) u8 {
        \\    @branchHint(.none);
        \\    trace = trace * 10 + n;
        \\    return n;
        \\}
        \\fn run(t: bool, x: ?u32) u32 {
        \\    switch (t) {
        \\        true => { @branchHint(.unlikely); _ = mark(1); },
        \\        false => { @branchHint(.likely); _ = mark(9); },
        \\    }
        \\    if (t or b: { @branchHint(.unlikely); break :b mark(8) == 8; }) {
        \\        if (t and b: { @branchHint(.unpredictable); break :b mark(2) == 2; }) {
        \\            const val = x orelse v: { @branchHint(.cold); break :v mark(3); };
        \\            return val;
        \\        }
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u32 { return run(true, null) + trace; }
    , "start", 126);
}

test "hinted catch reads the assigned payload or evaluates the fallback" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(ok: bool) u32 {
        \\    var x: error{Bad}!u32 = undefined;
        \\    if (ok) { x = 123; } else { x = error.Bad; }
        \\    const val = x catch v: { @branchHint(.cold); break :v 456; };
        \\    return val;
        \\}
        \\export fn start() u32 { return choose(true) * 2 + choose(false); }
    , "start", 702);
}

test "loop entry hints preserve continue and break targets" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(x: u8) u8 {
        \\    var n = x;
        \\    while (n > 0) {
        \\        @branchHint(.unlikely);
        \\        n -= 1;
        \\        if (n == 2) continue;
        \\        if (n <= 2) break;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return run(4) + run(0); }
    , "start", 1);
    try testing.expectError(error.MissingMember, s.begin("export fn start() u8 { while (true) { @branchHint(.hot); break; } return 0; }", "start"));
}

test "a hint belongs to one branch entry and needs a BranchHint member" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_][:0]const u8{
        "export fn start() void { @branchHint(.cold); @branchHint(.likely); }",
        "export fn start() void { { @branchHint(.cold); } }",
        "export fn start() void { _ = 1; @branchHint(.cold); }",
        "export fn start() void { while (true) { _ = 1; @branchHint(.cold); break; } }",
        "export fn start() void { while (true) : ({ @branchHint(.likely); }) {} }",
        "export fn start() bool { return (b: { @branchHint(.cold); break :b false; }) or true; }",
    }) |src| try testing.expectError(error.Lowering, s.begin(src, "start"));
    try testing.expectError(error.MissingMember, s.begin("export fn start() u8 { @branchHint(.hot); return 1; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { @branchHint(true); return 1; }", "start"));
    const rhs = " or b: { @branchHint(.hot); break :b false; }) return 7; return 0; }";
    try testing.expectError(error.MissingMember, s.begin("export fn start() u8 { var t: bool = undefined; t = true; if (t" ++ rhs, "start"));
    try tests.checkSource(&s, "export fn start() u8 { if (true" ++ rhs, "start", 7);
}

test "a guarded scalar initializer exits its label, not the switch arm's loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn wait(n: u8, ready: bool) i32 {
        \\    var total: i32 = 1;
        \\    switch (n) {
        \\        0 => return 3,
        \\        1 => {},
        \\        else => while (true) {
        \\            const timeout: i32 = t: {
        \\                if (ready) { break :t 0; }
        \\                break :t 17;
        \\            };
        \\            total += timeout + 4;
        \\            break;
        \\        },
        \\    }
        \\    return total;
        \\}
        \\export fn start() i32 { return wait(0, false) + wait(1, true) + wait(2, true) + wait(3, false); }
    ;
    try tests.checkSource(&s, source, "start", 31);
}

test "guarded breaks join in the declared enum type on both sides of the boundary" {
    const source =
        \\export fn pick(n: u8) u16 {
        \\    const E = enum { low, high };
        \\    const tag: E = b: {
        \\        if (n < 93) { break :b .low; }
        \\        break :b .high;
        \\    };
        \\    if (tag == .low) return 11;
        \\    return 317;
        \\}
    ;
    var expected: [256]usize = @splat(317);
    @memset(expected[0..93], 11);
    try checkPick(source, &expected, 8);
}

test "local literal edits select a break before evaluating its folded switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "ab", "ac", "zb" }, .{ 17, 29, 41 }) |bytes, expected| {
        try tests.checkSource(&s,
            \\export fn start() u8 {
            \\    const S = struct {
            \\        const text =
        ++ "\"" ++ bytes ++ "\";" ++
            \\        inline fn choose(x: anytype) @TypeOf(x) {
            \\            return switch (x) { 3 => 17, 4 => 29, else => unreachable };
            \\        }
            \\        fn read() u8 {
            \\            const n = b: {
            \\                if (text[0] == 'a' and text[1] == 'b') break :b choose(3);
            \\                if (text[0] == 'a') break :b choose(4);
            \\                return 41;
            \\            };
            \\            return n;
            \\        }
            \\    };
            \\    return S.read();
            \\}
        , "start", expected);
    }
}

test "grouping a labeled initializer preserves its write and break value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var x: u8 = 7;
        \\    const y = ((val: {
        \\        x += 5;
        \\        break :val x + 1;
        \\    }));
        \\    return x + y;
        \\}
    , "start", 25);
}

test "a labeled arm stores before its break and only on the selected edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { x: u8, y: u8 };
        \\fn pick(left: bool) u8 {
        \\    var pair = Pair{ .x = 1, .y = 2 };
        \\    const value = if (left) blk: {
        \\        pair.x = 7;
        \\        break :blk pair.x;
        \\    } else blk: {
        \\        pair.y = 13;
        \\        break :blk pair.y;
        \\    };
        \\    return value + pair.x + pair.y;
        \\}
        \\export fn start() u8 {
        \\    return pick(true) + pick(false);
        \\}
    , "start", 43);
}

test "mutable booleans infer the same type as explicit bool" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn flip(input: bool) bool {
        \\    var b = false;
        \\    b = b != input;
        \\    var result: bool = b;
        \\    result = !result;
        \\    return result;
        \\}
        \\export fn main() u8 {
        \\    var flag = flip(false);
        \\    flag = flag and !flip(true);
        \\    return if (flag) 42 else 0;
        \\}
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "comptime blocks infer and update mutable booleans" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\comptime {
        \\    var b = true;
        \\    b = !b;
        \\    var other: bool = false;
        \\    other = !b;
        \\    if (!other) @compileError("wrong boolean");
        \\}
        \\export fn main() u8 { return 0; }
    , "main");
    defer testing.allocator.free(image);
}

test "first assignment uses the destination type without reading the destination" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn pick(n: u16) u8 {
        \\    var f: bool = undefined;
        \\    f = false;
        \\    var lhs: u8 = undefined;
        \\    lhs = 1;
        \\    var x: u8 = undefined;
        \\    { f = if (n < 256) true else false; }
        \\    x = if (f) @intCast(n) else 7;
        \\    x += lhs;
        \\    return x;
        \\}
    ;
    const image = try s.compile(source ++ "export fn main() u8 { return pick(34) + pick(300); }", "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 43 });
    const overflow = try s.compile(source ++ "export fn main() u8 { return pick(255); }", "main");
    defer testing.allocator.free(overflow);
    if (tests.native) try tests.execute(overflow, .{ .signal = .ILL });
    const narrow = try s.compile("fn f(n: u16) u8 { var x: u8 = undefined; x = @intCast(n); return x; } export fn main() u8 { return f(256); }", "main");
    defer testing.allocator.free(narrow);
    if (tests.native) try tests.execute(narrow, .{ .signal = .ILL });
}

test "each branch reads only its incoming value" {
    // Run each concrete path independently. A read on either path before
    // the first write rules out compiling the whole function.
    const Action = enum {
        small,
        large,
        update,
        copy,

        const Self = @This();

        fn run(action: Self, input: ?u8) ?u8 {
            return switch (action) {
                .small => 3,
                .large => 11,
                .update => (input orelse return null) + 2,
                .copy => input,
            };
        }
    };
    const statements = std.EnumArray(Action, []const u8).init(.{
        .small = "x = 3;",
        .large = "x = 11;",
        .update = "x += 2;",
        .copy = "x = x;",
    });
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for ([_]?u8{ null, 6 }) |input| {
        for (std.enums.values(Action)) |left| for (std.enums.values(Action)) |right| {
            var buf: [512]u8 = undefined;
            const source = try std.mem.printSentinel(&buf,
                \\export fn pick(b: bool) u8 {{
                \\    var x: u8 = undefined; {s}
                \\    if (b) {{ {s} }} else {{ {s} }}
                \\    return x;
                \\}}
            , .{ if (input == null) "" else "x = 6;", statements.get(left), statements.get(right) }, 0);
            errdefer print("{s}\n", .{source});
            const yes = left.run(input);
            const no = right.run(input);
            _ = try s.request("root.zig", null);
            if (yes == null or no == null) {
                try testing.expectError(error.Uninitialized, s.supply(source));
                continue;
            }
            try testing.expectEqual(null, try s.supply(source));
            defer s.cancel();
            var worker = std.heap.ArenaAllocator.init(testing.allocator);
            defer worker.deinit();
            const job = (try s.next(worker.allocator())).?;
            const scratch = try worker.allocator().alloc(u64, job.input.values.len);
            try testing.expectEqual(yes.?, try job.input.execute(&.{1}, &.{}, scratch, 3));
            try testing.expectEqual(no.?, try job.input.execute(&.{0}, &.{}, scratch, 3));
        };
    }
}

test "fallthrough arms read earlier writes and join only outer variables" {
    const source =
        \\export fn pick(n: u8) u16 {
        \\    var a: u8 = n;
        \\    var b: u16 = 300;
        \\    if (n != 0) {
        \\        a +%= 3;
        \\        b += a;
        \\        a *%= 7;
        \\    }
        \\    if (n < 128) {
        \\        const saved = a;
        \\        a ^= 9;
        \\        b += saved;
        \\    } else {
        \\        var saved = b;
        \\        saved += a;
        \\        b = saved;
        \\    }
        \\    return b * 10 + a;
        \\}
    ;
    var expected: [256]usize = undefined;
    for (&expected, 0..) |*value, i| {
        const added = if (i == 0) 0 else (i + 3) % 256;
        const scaled = (added * 7) % 256;
        value.* = (300 + added + scaled) * 10 + (if (i < 128) scaled ^ 9 else scaled);
    }
    try checkPick(source, &expected, 5);
}

test "fallthrough loops start from the split and join their final outer values" {
    const source =
        \\export fn pick(n: u8) u16 {
        \\    var a: u8 = n;
        \\    var b: u16 = 300;
        \\    if (n < 128) {
        \\        var i: u8 = 0;
        \\        while (i < n) : (i += 1) {
        \\            a += 1;
        \\            b += a;
        \\        }
        \\        b += i;
        \\    } else for (128..n) |_| {
        \\        b += a;
        \\        a -= 1;
        \\    }
        \\    return b + a;
        \\}
    ;
    var expected: [256]usize = undefined;
    for (&expected, 0..) |*value, n| {
        // Sum n+1 through 2n, plus i and a, or sum 128 through n.
        value.* = 300 + if (n < 128) n * (3 * n + 1) / 2 + 3 * n else (n - 127) * (n + 128) / 2;
    }
    try checkPick(source, &expected, 260);
}

fn checkPick(source: [:0]const u8, expected: *const [256]usize, fuel: usize) !void {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(source));
    defer s.cancel();
    var worker = std.heap.ArenaAllocator.init(testing.allocator);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    const scratch = try worker.allocator().alloc(u64, job.input.values.len);
    const replay = try job.input.prepareReplay();
    const page = if (tests.native) try mapLeaf(job) else null;
    defer if (tests.native) std.posix.munmap(page);
    for (expected, 0..) |value, n| {
        try testing.expectEqual(value, try replay.execute(&.{n}, &.{}, scratch, fuel));
        if (tests.native) {
            const pick: *const fn (u8) callconv(.c) u16 = @ptrCast(page.ptr);
            try testing.expectEqual(value, pick(@intCast(n)));
        }
    }
}

test "moving a multi-value join does not reorder the generated transfers" {
    const source =
        \\fn sum(n: u8) u32 {
        \\    var a = n;
        \\    var b: u16 = 11;
        \\    var c: u32 = 1000;
        \\    if (n != 0) {
        \\        a += 1;
        \\        b += a;
        \\        c += b;
        \\    }
        \\    return c + b + a;
        \\}
        \\export fn answer() u32 { return sum(1); }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source, "answer", 1028);
    try tests.checkSource(&s, "const unused = 123;\n" ++ source, "answer", 1028);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "a branch can initialize loop scratch and run an inner loop before breaking" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var scratch: u8 = undefined;
        \\    var n: u8 = 0;
        \\    var sum: u8 = 0;
        \\    while (true) {
        \\        n += 1;
        \\        if (n > 1) {
        \\            scratch = n;
        \\            while (scratch < 5) : (scratch += 1) sum += scratch;
        \\            if (n == 3) {
        \\                while (sum < 40) sum += 2;
        \\                break;
        \\            }
        \\        } else {
        \\            sum += 2;
        \\        }
        \\    }
        \\    return sum + n;
        \\}
    , "main", 43);
}

test "a void loop break skips the rest of a switch value prong" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn sum(k: u8, stop: usize) u8 {
        \\    var total: u8 = 0;
        \\    outer: for (0..3) |i| {
        \\        const val: u8 = switch (k) {
        \\            2 => 7,
        \\            9 => blk: {
        \\                if (i == stop) break :outer;
        \\                break :blk k + 1;
        \\            },
        \\            else => unreachable,
        \\        };
        \\        total += val;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return sum(9, 2) + sum(2, 1) + sum(9, 0); }
    , "start", 41);
}

test "a conditional float loop output is checked only when read" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn width(n: usize, force: bool) f64 {
        \\    var first: ?f64 = null;
        \\    var last: f64 = undefined;
        \\    for (0..n) |i| {
        \\        if (i > 0) {
        \\            if (first == null) first = 1;
        \\            last = 43;
        \\        }
        \\    }
        \\    if (force) return last;
        \\    return if (first) |v| last - v else 0;
        \\}
        \\export fn start() u8 {
        \\    if (width(0, false) != 0) return 1;
        \\    return @intFromFloat(width(
    ;
    try tests.checkSource(&s, source ++ "2, false)); }", "start", 42);
    try tests.checkSource(&s, source ++ "1, true)); }", "start", error.ReachedUnreachable);
}

test "loop scratch checks enum initialization on the path that reads it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Phase = enum { init, wait, ready };
        \\const Version = enum(u8) { old = 41, new = 42 };
        \\fn run(skip: bool, value: Version) u8 {
        \\    var phase: Phase = if (skip) .ready else .init;
        \\    var version: Version = undefined;
        \\    while (true) {
        \\        switch (phase) {
        \\            .init => {
        \\                version = value;
        \\                phase = .wait;
        \\            },
        \\            .wait => phase = .ready,
        \\            .ready => return if (version == .new) 42 else 41,
        \\        }
        \\    }
        \\}
        \\export fn start() u8 {
        \\    if (run(false, .old) != 41) return 0;
        \\    return run(
    ;
    try tests.checkSource(&s, source ++ "false, .new); }", "start", 42);
    const invalid = source ++ "true, .new); }";
    try tests.checkSource(&s, invalid, "start", error.ReachedUnreachable);
    const image = try s.compile(invalid, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .signal = .ILL });
}

test "conditional loop checks scratch after break and exhaustion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn find(n: u8) u8 {
        \\    var left: u8 = 0;
        \\    var mid: u8 = undefined;
        \\    while (left < n) {
        \\        mid = left + (n - left) / 2;
        \\        if (mid == 5) break;
        \\        left = mid + 1;
        \\    }
        \\    return mid;
        \\}
        \\export fn start() u8 { return find(
    ;
    try tests.checkSource(&s, source ++ "11); }", "start", 5);
    try tests.checkSource(&s, source ++ "3); }", "start", 2);
    try tests.checkSource(&s, source ++ "0); }", "start", error.ReachedUnreachable);
}

test "an unconditional loop checks integer scratch on the iteration that reads it" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn run(skip: bool) u32 {
        \\    var depth: u32 = undefined;
        \\    var ready = skip;
        \\    while (true) {
        \\        if (ready) {
        \\            depth -= 1;
        \\            if (depth == 42) break;
        \\        } else {
        \\            depth = 44;
        \\            ready = true;
        \\        }
        \\    }
        \\    return depth;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u32 { return run(false); }", "start", 42);
    try tests.checkSource(&s, source ++ "export fn start() u32 { return run(true); }", "start", error.ReachedUnreachable);
}

test "loop scratch survives only when every break defines it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\export fn main() u32 {
        \\    var x: u32 = undefined;
        \\    var n: u32 = 0;
        \\    while (true) {
        \\        n += 1;
        \\        if (n ==
    ;
    const tail =
        \\) { x = 100 + n; break; }
        \\        x = 10 * n;
        \\        if (n == 3) break;
        \\    }
        \\    return x;
        \\}
    ;
    try tests.checkSource(&s, source ++ " 2" ++ tail, "main", 102);
    try tests.checkSource(&s, source ++ " 4" ++ tail, "main", 30);
    try testing.expectError(error.Uninitialized, s.compile(source ++ " 2) break; x = n; if (n == 3) break; } return x; }", "main"));
}

test "a skipped store or zero-trip loop cannot define a local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const start = "export fn main() u8 { var x: u8 = undefined; ";
    try testing.expectError(error.Uninitialized, s.compile(start ++ "if (false) x = 3; return x; }", "main"));
    try testing.expectError(error.Uninitialized, s.compile(start ++ "const y = x; x = 1; return y; }", "main"));
    try testing.expectError(error.Uninitialized, s.compile(start ++ "var i: u8 = 0; while (i < 1) : (i += 1) { x = i; } return x; }", "main"));
    try testing.expectError(error.UnsupportedBody, s.compile("fn f(b: bool) u8 { var x: u8 = undefined; if (b) x = 1; return x; } export fn main() u8 { return f(true); }", "main"));
    try testing.expectError(error.Uninitialized, s.compile("export fn main() u8 { var b: bool = undefined; b = !b; return if (b) 1 else 0; }", "main"));
}

test "indexed for carries only conditional updates through skipped iterations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn sum(xs: []const u8) usize {
        \\    var total: usize = 0;
        \\    for (xs, 0..) |x, i| {
        \\        if (x != 0) total += i + 1;
        \\    }
        \\    return total;
        \\}
        \\export fn main() u8 {
        \\    const a = [_]u8{ 0, 7, 0, 2, 0 };
        \\    return @intCast(sum(&a));
        \\}
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 6 });
}

test "nested switch transfers step only the named loop and distinguish exhaustion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn score(stop: u8) u8 {
        \\    var count: u8 = 0;
        \\    var i: u8 = 0;
        \\    send: while (i < 3) : (i += 1) {
        \\        var j: u8 = 0;
        \\        while (j < 2) : (j += 1) {
        \\            for (0..2) |k| {
        \\                count += 1;
        \\                switch (k) {
        \\                    0 => if (i == stop) break :send,
        \\                    1 => continue :send,
        \\                    else => continue,
        \\                }
        \\            }
        \\        }
        \\    } else count += 10;
        \\    return count + i;
        \\}
        \\export fn start() u8 { return score(1) + score(4); }
    ;
    const image = try s.compile(source, "start");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "start", 23, image);
    if (tests.native) try tests.execute(image, .{ .exited = 23 });
}

test "guarded outer continue and break unwind all three iterations in reverse order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn mark(log: *u32, n: u32) void { log.* = log.* * 10 + n; }
        \\fn score(stop: u8) u32 {
        \\    var log: u32 = 0;
        \\    var i: u8 = 0;
        \\    send: while (i < 3) : (i += 1) {
        \\        defer mark(&log, 1);
        \\        var j: u8 = 0;
        \\        while (j < 2) : (j += 1) {
        \\            defer mark(&log, 2);
        \\            for (0..2) |k| {
        \\                defer mark(&log, 3);
        \\                if (i == stop) break :send;
        \\                if (k == 0) continue :send;
        \\                mark(&log, 9);
        \\            }
        \\        }
        \\    } else mark(&log, 4);
        \\    return log + i;
        \\}
        \\export fn start() u32 { return score(1); }
    , "start", 321322);
}

test "a loop initializes nested fields directly in a qualified union payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Clock = enum {
        \\    real, awake,
        \\    const Stamp = struct { raw: Raw, clock: Clock };
        \\};
        \\const Raw = struct { n: u8 };
        \\const Timeout = union(enum) { none, deadline: Clock.Stamp };
        \\fn score(limit: u8) u8 {
        \\    var i: u8 = 0;
        \\    var total: u8 = 0;
        \\    while (i < limit) : (i += 1) {
        \\        const timeout: Timeout = .{ .deadline = .{ .raw = .{ .n = i + 3 }, .clock = .awake } };
        \\        total += timeout.deadline.raw.n;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return score(4); }
    , "start", 18);
}

test "destructuring chained optional captures joins a sentinel slice and enum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { single, double };
        \\const Item = struct { data: [:0]u8, kind: Kind };
        \\fn read(a: ?*Item, b: ?*Item) u8 {
        \\    const bytes: [:0]u8, const kind = if (a) |first| .{
        \\        first.data, first.kind,
        \\    } else if (b) |second| .{
        \\        second.data, .double,
        \\    } else return 3;
        \\    bytes[0] += 1;
        \\    return if (kind == .single) bytes[0] else bytes[0] * 2;
        \\}
        \\export fn start() u8 {
        \\    var x = [_:0]u8{8};
        \\    var y = [_:0]u8{14};
        \\    var a: Item = .{ .data = &x, .kind = .single };
        \\    var b: Item = .{ .data = &y, .kind = .single };
        \\    return read(&a, &b) + read(null, &b) + read(null, null);
        \\}
    , "start", 42);
}

test "destructuring an error union if joins the payload expression and fallback flag" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(n: u64) error{Unknown}!u64 {
        \\    if (n == 0) return error.Unknown;
        \\    return n;
        \\}
        \\fn read(n: u64, pos: u64) u64 {
        \\    const extra, const exact = if (size(n)) |len|
        \\        .{ len - pos, true }
        \\    else |_|
        \\        .{ 5, false };
        \\    if (exact) return extra;
        \\    return extra * 2;
        \\}
        \\export fn start() u64 { return read(51, 19) + read(0, 1); }
    , "start", 42);
}

test "error union destructuring uses the wider integer peer for wrapping arithmetic" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(n: u8) error{Unknown}!u8 {
        \\    if (n == 0) return error.Unknown;
        \\    return n;
        \\}
        \\fn read(n: u8) u16 {
        \\    const extra, const exact = if (size(n)) |len|
        \\        .{ len, true }
        \\    else |_|
        \\        .{ @as(u16, 4), false };
        \\    if (exact) return (extra +% 255) / 10;
        \\    return extra;
        \\}
        \\export fn start() u16 { return read(3) + read(0); }
    , "start", 29);
}

test "error union destructuring widens floats and takes an integer peer from the fallback" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(n: u8) error{Unknown}!u8 {
        \\    if (n == 0) return error.Unknown;
        \\    return n;
        \\}
        \\fn read(n: u8) u8 {
        \\    const x, const y = if (size(n)) |v|
        \\        .{ @as(f32, @floatFromInt(v)), 7 }
        \\    else |_|
        \\        .{ @as(f64, 4), n };
        \\    if (@sizeOf(@TypeOf(x)) != 8) return 0;
        \\    return @as(u8, @intFromFloat(x)) + y;
        \\}
        \\export fn start() u8 { return read(3) + read(0); }
    , "start", 14);
}

test "returning an error capture leaves only the success tuple live" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn size(n: u8) error{A, B}!u8 {
        \\    if (n == 0) return error.A;
        \\    if (n == 1) return error.B;
        \\    return n;
        \\}
        \\fn read(n: u8) u8 {
        \\    const a, const b = if (size(n)) |v| .{ v, true } else |err| return if (err == error.A) 11 else 17;
        \\    return if (b) a else 1;
        \\}
        \\export fn start() u8 { return read(0) + read(1) + read(3); }
    , "start", 31);
}

test "reflected anonymous defaults preserve nested tuple values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const info = @typeInfo(@TypeOf(.{ .x = .{ 5, 7, 13 } })).@"struct";
        \\    var sum: usize = 0;
        \\    inline for (info.field_types, info.field_attrs) |T, attr| {
        \\        if (attr.default_value_ptr) |ptr| {
        \\            const default: *const T = @ptrCast(@alignCast(ptr));
        \\            inline for (default.*) |n| sum += n;
        \\        }
        \\    }
        \\    return sum;
        \\}
    , "start", 25);
}

test "reflected anonymous defaults preserve string length and sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const info = @typeInfo(@TypeOf(.{ .x = "abc" })).@"struct";
        \\    inline for (info.field_types, info.field_attrs) |T, attr| {
        \\        if (attr.default_value_ptr) |ptr| {
        \\            const default: *const T = @ptrCast(@alignCast(ptr));
        \\            const str = default.*;
        \\            return str.len + str[1] + str[str.len];
        \\        }
        \\    }
        \\    return 0;
        \\}
    , "start", 101);
}

test "reflected anonymous defaults keep comptime values through a pointer cast" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const info = @typeInfo(@TypeOf(.{ .x = -500, .y = 513 })).@"struct";
        \\    var sum: i16 = 0;
        \\    inline for (info.field_types, info.field_attrs) |T, attr| {
        \\        if (attr.default_value_ptr) |ptr| {
        \\            const default: *const T = @ptrCast(@alignCast(ptr));
        \\            sum += default.*;
        \\        }
        \\    }
        \\    return @intCast(sum);
        \\}
    , "start", 13);
}

test "conditional destructure joins reflected fields with defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { a: u8, b: u16 = 37, c: u8 };
        \\fn read(all: bool) usize {
        \\    const info = @typeInfo(S).@"struct";
        \\    const count, const flags: [info.field_names.len]bool = if (all) b: {
        \\        break :b .{ info.field_names.len, @splat(false) };
        \\    } else b: {
        \\        var n = info.field_names.len;
        \\        var mask: [info.field_names.len]bool = @splat(false);
        \\        inline for (info.field_types, info.field_attrs, &mask) |T, attr, *flag| {
        \\            if (attr.default_value_ptr) |ptr| {
        \\                const default: *const T = @ptrCast(@alignCast(ptr));
        \\                flag.* = default.* == 37;
        \\                n -= 1;
        \\            }
        \\        }
        \\        break :b .{ n, mask };
        \\    };
        \\    return count * 3 + @as(usize, @intFromBool(flags[1]));
        \\}
        \\export fn start() usize { return read(true) * 10 + read(false); }
    , "start", 97);
}

test "destructure peer queries discard try payloads and inline exits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\noinline fn text(s: []const u8) error{Empty}![]const u8 {
        \\    if (s.len == 0) return error.Empty;
        \\    return s;
        \\}
        \\inline fn run(flag: bool, maybe: ?[]const u8) error{Empty}!u8 {
        \\    const name, const url = if (flag) blk: {
        \\        const x = try text("a");
        \\        const y = if (maybe) |m| try text(m) else "";
        \\        break :blk .{ x, y };
        \\    } else .{ "bb", "x" };
        \\    return @intCast(10 * name.len + url.len);
        \\}
        \\noinline fn check(flag: bool, maybe: ?[]const u8) u8 { return run(flag, maybe) catch 5; }
        \\export fn start() u8 {
        \\    return check(true, "xy") + check(false, "") + check(true, null) + check(true, "");
        \\}
    , "start", 48);
}

test "conditional destructure peers slices with array pointers in field order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const wide = [_]u16{ 300, 400 };
        \\const small = [_]u4{ 7, 8 };
        \\fn step(n: *usize) usize { n.* += 1; return n.*; }
        \\fn change(values: []u16) void { values[0] = 1; }
        \\fn read(dynamic: bool) usize {
        \\    var a = [_]u16{ 500, 600, 700 };
        \\    var b = [_]u4{ 2, 3, 4 };
        \\    var n: usize = 0;
        \\    const x, const y = if (dynamic) pick: {
        \\        break :pick .{ a[0..step(&n)], b[0..step(&n)] };
        \\    } else pick: {
        \\        n += 3;
        \\        break :pick .{ &wide, &small };
        \\    };
    ;
    const tail =
        \\    return x[0] + y[y.len - 1] + x.len * 10 + n;
        \\}
        \\export fn start() usize { return read(true) + read(false); }
    ;
    try tests.checkSource(&s, head ++ tail, "start", 515 + 331);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "change(x);" ++ tail, "start"));
}

test "conditional destructure joins an inferred count and a fixed array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(all: bool) usize {
        \\    const names = @typeInfo(struct { a: u8, b: u8, c: u8 }).@"struct".field_names;
        \\    const count, const flags: [names.len]bool = if (all) b: {
        \\        break :b .{ names.len, @splat(false) };
        \\    } else b: {
        \\        var n = names.len;
        \\        var mask: [names.len]bool = @splat(false);
        \\        mask[2] = true;
        \\        n -= 1;
        \\        break :b .{ n, mask };
        \\    };
        \\    const len = comptime flags.len;
        \\    return count * len + @as(usize, @intFromBool(flags[2]));
        \\}
        \\export fn start() usize { return read(true) * 10 + read(false); }
    , "start", 97);
}

test "typed if destructure joins both fields and propagates errors only from the selected arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn take(n: u8) !u8 {
        \\    if (n == 0) return error.Empty;
        \\    return n;
        \\}
        \\fn read(version: u8, n: u8) !u8 {
        \\    const a: u8, const b: u8 = if (version >= 5) .{ try take(n), try take(n - 1) } else .{ version, 0 };
        \\    return a * 3 + b;
        \\}
        \\export fn start() u8 {
        \\    const x = read(4, 0) catch return 1;
        \\    const y = read(5, 8) catch return 2;
        \\    _ = read(5, 1) catch return x + y;
        \\    return 3;
        \\}
    , "start", 43);
}

test "labeled conditional joins a float literal with a runtime call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn half(x: f32) f32 { return x / 2; }
        \\fn pick(x: f32) f32 {
        \\    const y = blk: {
        \\        if (x < 1 and x > -1) { break :blk 0.0; } else { break :blk half(@abs(x)); }
        \\    };
        \\    return y;
        \\}
        \\export fn start() u8 { return @intFromFloat(pick(0.5) + pick(-8)); }
    , "start", 4);
}

test "nested conditional breaks destructure a float and optional index" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "f32", "f80", "f128" }) |ty| try tests.checkSource(&s, "fn pick(x: " ++ ty ++ ") u8 {" ++
        \\    const y, const i: ?usize = pair: {
        \\        if (x < 4) {
        \\            if (x < 1) return 31;
        \\            break :pair .{x, null};
        \\        } else {
        \\            const z = x + 2;
        \\            if (z < 8) {
        \\                break :pair .{z, 0};
        \\            } else {
        \\                break :pair .{z * 2, 3};
        \\            }
        \\        }
        \\    };
        \\    const n: u8 = @intFromFloat(y);
        \\    if (i) |idx| return n + @as(u8, @intCast(idx));
        \\    return n + 10;
        \\}
        \\export fn start() u8 { return pick(0) + pick(2) + pick(4) + pick(6); }
    , "start", 68);
}

test "conditional tuple break assigns an existing variable and infers a binding" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(n: u8) u8 {
        \\    var x: u8 = 0;
        \\    x, const y = pair: {
        \\        const a = n + 1;
        \\        const b = n + 3;
        \\        break :pair if (n == 1) .{ a, b } else .{ b, a };
        \\    };
        \\    return x * 10 + y;
        \\}
        \\export fn start() u8 { return pick(1) * 2 + pick(2); }
    , "start", 101);
}

test "conditional tuple break copies records before cleanup" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { value: u8 };
        \\fn pick(n: u8) u8 {
        \\    var x = Item{ .value = 0 };
        \\    x, const y = pair: {
        \\        var a = Item{ .value = n };
        \\        defer a.value = 9;
        \\        const b = Item{ .value = n + 4 };
        \\        break :pair if (a.value == 1) .{ a, b } else .{ b, a };
        \\    };
        \\    return x.value * 10 + y.value;
        \\}
        \\export fn start() u8 { return pick(1) * 2 + pick(2); }
    , "start", 92);
}

test "inferred block destructure snapshots distinct types before cleanup" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(n: u8) u8 {
        \\    var x: u8 = n;
        \\    const a, const b = pair: {
        \\        defer x += 3;
        \\        const y = x + 1;
        \\        break :pair .{ y, x > 7 };
        \\    };
        \\    if (b) return a + x;
        \\    return a;
        \\}
        \\export fn start() u8 { return choose(7) + choose(11); }
    , "start", 34);
}

test "destructure keeps block locals through the stores and cleanup" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var saved: u8 = 0;
        \\fn save(x: u8) void { saved = x; }
        \\fn choose(n: u8) u8 {
        \\    var total: u8 = 1;
        \\    const a: u8, const b: u8 = pair: {
        \\        var best: u8 = n;
        \\        defer save(best);
        \\        if (best < 10) best += 3;
        \\        total += 4;
        \\        break :pair .{ best, total };
        \\    };
        \\    return a + b + total + saved;
        \\}
        \\export fn start() u8 { return choose(6); }
    , "start", 28);
}

test "nested optional pointer and slice breaks preserve the local borrow across continue" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const types =
        \\const Names = struct { short: ?u8, long: ?[]const u8 };
        \\const Param = struct { names: Names };
    ;
    const loop =
        \\    for (params) |p| {
        \\        const text = blk: {
        \\            if (p.names.short) |*s| break :blk @as(*const [1]u8, s);
        \\            if (p.names.long) |l| break :blk l;
        \\            continue;
        \\        };
    ;
    const call =
        \\export fn start() u8 {
        \\    return pick(&.{
        \\        .{ .names = .{ .short = null, .long = null } },
        \\        .{ .names = .{ .short = 9, .long = null } },
        \\        .{ .names = .{ .short = null, .long = "x!" } },
        \\    })
    ;
    try tests.checkSource(&s, types ++ "fn pick(params: []const Param) u8 { var sum: u8 = 0;" ++ loop ++
        "sum += text[text.len - 1]; } return sum; }" ++ call ++ "; }", "start", 42);
    testing.allocator.free(try s.compile(types ++ "fn pick(params: []const Param) []const u8 {" ++ loop ++
        "return text; } unreachable; }" ++ call ++ "[0]; }", "start"));
}

test "optional capture breaks to a pointer before a mutating fallback" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { next: ?*Node = null, n: u8 };
        \\var a = Node{ .n = 3 };
        \\var b = Node{ .n = 17 };
        \\fn choose(head: ?*Node, other: ?*Node) u8 {
        \\    var n: u8 = 1;
        \\    const selected: *Node = get: {
        \\        if (head) |p| { break :get p; } else { @branchHint(.cold); }
        \\        n += 5;
        \\        break :get other.?;
        \\    };
        \\    selected.n += n;
        \\    return selected.n;
        \\}
        \\export fn start() u8 { return choose(&a, &b) + choose(null, &b); }
    , "start", 27);
}

test "only label breaks reach the continuation after a terminating switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(x: ?u8) u8 {
        \\    var n: u8 = 1;
        \\    while (n < 10) {
        \\        done: {
        \\            const v = x orelse break :done;
        \\            n += 3;
        \\            switch (v) {
        \\                0 => return n,
        \\                else => continue,
        \\            }
        \\        }
        \\        return n + 20;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return run(null) + run(0) + run(1); }
    , "start", 35);
}

test "nested else break carries writes and skips both tails after cleanup" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(outer: bool, ok: bool) u8 {
        \\    var n: u8 = 1;
        \\    done: {
        \\        defer n += 2;
        \\        if (outer) {
        \\            if (ok) n += 4 else {
        \\                defer n += 8;
        \\                n += 16;
        \\                break :done;
        \\            }
        \\            n += 32;
        \\        }
        \\        n += 64;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return choose(false, true) + choose(true, false) + choose(true, true); }
    , "start", 197);
}

test "typed pointer destructures preserve selected aliases and access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Node = struct { next: ?*Node = null, value: u8 };
        \\var a = Node{ .value = 5 };
        \\var b = Node{ .value = 11 };
        \\fn bump(p: *Node) void { p.value += 1; }
        \\fn choose(head: ?*Node, other: *Node, swap: bool) u8 {
        \\    const first: *Node, const last: *const Node = pair: {
        \\        if (swap) break :pair .{ other, head.? };
        \\        break :pair .{ head.?, other };
        \\    };
    ;
    const end = "} export fn start() u8 { return choose(&a, &b, true) + choose(&a, &b, false); }";
    try tests.checkSource(&s, source ++ "first.value += 1; return last.value;" ++ end, "start", 17);
    try tests.checkSource(&s, source ++ "bump(first); return last.value;" ++ end, "start", 17);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "bump(last); return first.value;" ++ end, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "last.value += 1; return first.value;" ++ end, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "first = other; return last.value;" ++ end, "start"));
}

test "guarded continue leaves the labeled scope and runs its cleanup before the step" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var calls: u8 = 0;
        \\fn cleanup() void { calls += 1; }
        \\fn sum(a: ?u8) u8 {
        \\    var total: u8 = 0;
        \\    var i: u8 = 0;
        \\    retry: while (i < 3) : (i += 1) {
        \\        add: {
        \\            const x = a orelse break :add;
        \\            defer cleanup();
        \\            if (i == 1) continue :retry;
        \\            total += x;
        \\        }
        \\        total += 1;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return sum(7) + sum(null) + calls; }
    , "start", 22);
}

test "optional fallback exits only the labeled scope and preserves earlier writes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn sum(a: ?u8, b: ?u8) u8 {
        \\    var total: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < 2) : (i += 1) {
        \\        add: {
        \\            const x = a orelse break :add;
        \\            total += x;
        \\            const y = b orelse break :add;
        \\            total += y;
        \\        }
        \\        total += 1;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return sum(null, 20) + sum(3, null) + sum(5, 11); }
    , "start", 44);
}

test "loop destructures join optional fallback and guarded break but not a return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { next: ?*Node = null, value: u8 };
        \\var node = Node{ .value = 13 };
        \\fn choose(head: ?*Node, n: u8) u8 {
        \\    var cur = head;
        \\    var total: u8 = 0;
        \\    while (true) {
        \\        const ptr: ?*Node, const count: u8 = pair: {
        \\            const p = cur orelse break :pair .{ null, 3 };
        \\            const limit = p.value;
        \\            if (limit > n) break :pair .{ p, limit };
        \\            return n;
        \\        };
        \\        total += count;
        \\        const found = ptr orelse return total;
        \\        cur = found.next;
        \\    }
        \\}
        \\export fn start() u8 { return choose(&node, 1) + choose(&node, 31); }
    , "start", 47);
}

test "a loop joins a slice break with a string literal on exhaustion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Part = union(enum) { warn: []const u8, other };
        \\fn get(parts: []const Part) usize {
        \\    const msg = for (parts) |part| {
        \\        if (part == .warn) break part.warn;
        \\    } else "";
        \\    return msg.len;
        \\}
        \\export fn start() u8 {
        \\    const parts = [_]Part{ .other, .{ .warn = "abc" } };
        \\    return @intCast(40 + get(&parts) + 10 * get(parts[0..1]));
        \\}
    , "start", 43);
}

test "a loop initializer breaks with a slice from a fresh mutable iterator" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const It = struct {
        \\    bytes: []const u8,
        \\    fn first(it: *It) []const u8 {
        \\        const old = it.bytes;
        \\        it.bytes = old[1..];
        \\        return old;
        \\    }
        \\};
        \\fn count(input: []const u8) usize {
        \\    var n: usize = 0;
        \\    var i: usize = 0;
        \\    while (i < 2) : (i += 1) {
        \\        const line = line: {
        \\            var split = It{ .bytes = input[i..] };
        \\            break :line split.first();
        \\        };
        \\        n += line.len;
        \\    }
        \\    return n;
        \\}
        \\export fn start() usize { return count("abcd"); }
    , "start", 7);
}

test "a labeled call argument reads its accumulator after the loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { attrs: []const u8 };
        \\fn size(n: usize) u8 { return @intCast(n); }
        \\fn run(items: []const Item) u8 {
        \\    return size(max: {
        \\        var n: usize = 0;
        \\        for (items) |item| { n = @max(n, item.attrs.len); }
        \\        break :max n;
        \\    });
        \\}
        \\export fn start() u8 {
        \\    const items = [_]Item{ .{ .attrs = "a" }, .{ .attrs = "abcdefg" }, .{ .attrs = "bc" } };
        \\    return run(&items) + run(items[0..0]);
        \\}
    , "start", 7);
}

test "slice loop exits an enclosing labeled branch without running its tail" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn count(data: []const u8, enabled: bool) u8 {
        \\    var n: u8 = 1;
        \\    if (enabled) done: {
        \\        n += 2;
        \\        if (data.len > 1) {
        \\            for (data[0 .. data.len - 1]) |v| {
        \\                if (v != 0) { break :done; }
        \\            }
        \\            n += 5;
        \\        }
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    return 10 * count(&.{0, 1, 0}, true) + count(&.{0, 0, 1}, true) + count(&.{1, 0}, false);
        \\}
    , "start", 39);
}

test "a labeled block break rejoins the loop body before its step" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn sum(limit: u8) u8 {
        \\    var total: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < limit) : (i += 1) {
        \\        skip: {
        \\            if (i == 1) break :skip;
        \\            total += 10;
        \\        }
        \\        total += 1;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return sum(3); }
    , "start", 23);
}

test "typed destructuring keeps an enum beside a widened integer on both exits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u32) { small = 3, large = 300, _ };
        \\fn read(wide: bool) u8 {
        \\    const kind: Kind, const size: u64 = if (wide) a: {
        \\        const n: u64 = 0x100000001;
        \\        break :a .{ Kind.large, n };
        \\    } else b: {
        \\        const n: u32 = 19;
        \\        break :b .{ Kind.small, n };
        \\    };
        \\    if (kind == .large and size == 0x100000001) return 35;
        \\    if (kind == .small and size == 19) return 7;
        \\    return 0;
        \\}
        \\export fn start() u8 { return read(false) + read(true); }
    , "start", 42);
}

test "loop destructures join typed block exits before the next iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn sum(limit: u8) u8 {
        \\    var total: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < limit) : (i += 1) {
        \\        const a: u8, const b: u8 = pair: {
        \\            if (i == 1) break :pair .{ 7, 8 };
        \\            break :pair .{ i, 2 };
        \\        };
        \\        total += a + b;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return sum(3); }
    , "start", 21);
}

test "loop destructures mix typed and inferred constants at labeled block exits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn sum(limit: u8) u8 {
        \\    var total: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < limit) : (i += 1) {
        \\        const a: u8, const b = pair: {
        \\            if (i == 1) break :pair .{ 7, i };
        \\            break :pair .{ i, @as(u8, 2) };
        \\        };
        \\        total += a + b;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return sum(3); }
    , "start", 14);
}

test "guarded tuple break precedes an exhaustive conditional in a loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var calls: u8 = 0;
        \\fn read(i: u8) struct { u8, u8 } {
        \\    calls += 1;
        \\    return .{ 7, i };
        \\}
        \\fn sum(limit: u8) u8 {
        \\    var total: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < limit) : (i += 1) {
        \\        const a: u8, const b = pair: {
        \\            if (i == 1) break :pair read(i);
        \\            if (i == 0) {
        \\                break :pair .{ 2, i };
        \\            } else {
        \\                break :pair .{ 5, i };
        \\            }
        \\        };
        \\        total += a + b;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 {
        \\    const result = sum(3);
        \\    return if (calls == 1) result else 0;
        \\}
    , "start", 17);
}

test "tuple break forwards a catch switch that exits the loop or returns an error" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(i: u8) error{End,Bad}!struct { u8, u8 } {
        \\    if (i == 2) return error.End;
        \\    if (i == 3) return error.Bad;
        \\    return .{ i + 2, 1 };
        \\}
        \\fn run(start_at: u8, limit: ?u8) error{End,Bad}!u8 {
        \\    var i = start_at;
        \\    var total: u8 = 0;
        \\    outer: while (true) {
        \\        const a: u8, const n = pair: {
        \\            if (i == 0) break :pair try read(i);
        \\            if (limit) |end| {
        \\                if (i < end) break :pair try read(i) else break :outer;
        \\            } else {
        \\                break :pair read(i) catch |e| switch (e) {
        \\                    error.End => break :outer,
        \\                    else => return e,
        \\                };
        \\            }
        \\        };
        \\        total += a;
        \\        i += n;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 {
        \\    return (run(0, null) catch 0) + (run(0, 1) catch 0) + (run(3, null) catch 10);
        \\}
    , "start", 17);
}

test "loop destructures update existing variables across iterations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pair(a: u8, b: u8) struct { u8, u8 } { return .{ b, a + b }; }
        \\export fn start() u8 {
        \\    var a, var b = pair(1, 2);
        \\    var i: u8 = 0;
        \\    while (i < 3) : (i += 1) {
        \\        a, b = pair(a, b);
        \\    }
        \\    return a * 10 + b;
        \\}
    , "start", 93);
}

test "loop destructures bind call results and skip discarded projections" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pair(i: u8) struct { u8, u8 } { return .{ i, i + 3 }; }
        \\fn sum(limit: u8) u8 {
        \\    var total: u8 = 0;
        \\    var i: u8 = 1;
        \\    while (i <= limit) : (i += 1) {
        \\        const a, const b = pair(i);
        \\        const c, _ = pair(b);
        \\        total += a + b + c;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return sum(4); }
    , "start", 54);
}

test "a typed struct constant is initialized on each loop iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Point = struct { x: u8, y: u8 };
        \\fn sum(limit: u8) u8 {
        \\    var total: u8 = 0;
        \\    var i: u8 = 1;
        \\    while (i <= limit) : (i += 1) {
        \\        const point: Point = .{ .x = i, .y = i + 1 };
        \\        total += point.x + point.y;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return sum(4); }
    , "start", 24);
}

test "while joins feed subsequent assignments and return guards without evaluating skipped divisions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn score(n: u8) u8 {
        \\    var total: u8 = 1;
        \\    if (n > 0) total = 5;
        \\    var i: u8 = 0;
        \\    while (i < n) : (i += 1) {
        \\        if (i != 0) total += 12 / i;
        \\        if (total == 17) { total = 20; }
        \\        if (i == 2) return total;
        \\    }
        \\    return total;
        \\}
        \\export fn main() u8 { return score(0) + score(2) + score(5); }
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 47 });
}

test "an inline return skips a boolean assignment only on the exiting path" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\inline fn pick(n: u8) u8 {
        \\    var b: bool = undefined;
        \\    if (n == 1) {
        \\        b = true;
        \\    } else if (n == 2) {
    ;
    const tail =
        \\    } else return 7;
        \\    return if (b) 12 else 23;
        \\}
        \\fn run(n: u8) u8 { return pick(n); }
        \\export fn start() u8 {
        \\    if (run(1) != 12 or run(2) != 23) return 1;
        \\    return run(3) + 35;
        \\}
    ;
    try tests.checkSource(&s, head ++ "b = false;" ++ tail, "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(head ++ tail, "start"));
}

test "a conditional record address writes the selected original while a value keeps its snapshot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\fn pick(flag: bool) u8 {
        \\    var a = R{ .n = 5 };
        \\    var b = R{ .n = 12 };
        \\    const copy = if (flag) a else b;
        \\    const ptr = if (flag) &a else &b;
        \\    a.n = 22;
        \\    b.n = 44;
        \\    ptr.n += copy.n;
        \\    return a.n * 2 + b.n;
        \\}
        \\export fn start() u8 {
        \\    if (pick(true) != 98) return 1;
        \\    return pick(false);
        \\}
    , "start", 100);
}

test "try in an inline conditional record initializer exits only the failing arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\fn make(fail: bool) error{Bad}!R { if (fail) return error.Bad; return .{ .n = 40 }; }
        \\inline fn read(cond: bool, fail: bool) error{Bad}!u8 {
        \\    const v: R = if (cond) .{ .n = 2 } else try make(fail);
        \\    return v.n;
        \\}
        \\fn check(cond: bool, fail: bool) u8 { return read(cond, fail) catch 1; }
        \\export fn start() u8 {
        \\    if (check(false, true) != 1) return 0;
        \\    return check(true, true) + check(false, false);
        \\}
    , "start", 42);
}

test "an integer arm joins an outer flag assigned before its labeled break" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(x: u8) u8 {
        \\    var seen = false;
        \\    const value = if (x == 20) blk: {
        \\        seen = true;
        \\        break :blk x + 1;
        \\    } else x;
        \\    return if (seen) value + 1 else value;
        \\}
        \\export fn start() u8 { if (pick(20) != 22) return 1; return pick(19) + 23; }
    , "start", 42);
}

test "guarded breaks select a union field tag in source order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u32, a, b, c };
        \\const R = struct { u: U };
        \\fn pick(x: u8) u8 {
        \\    const r: R = .{ .u = loc: {
        \\        if (x < 2) break :loc .a;
        \\        if (x < 4) break :loc .b;
        \\        break :loc .c;
        \\    } };
        \\    return switch (r.u) { .a => 10, .b => 12, .c => 20, .n => unreachable };
        \\}
        \\export fn start() u8 {
        \\    if (pick(1) != 10 or pick(2) != 12) return 1;
        \\    return pick(4) + 22;
        \\}
    , "start", 42);
}

test "borrow an inferred tuple constant after joining labeled breaks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(x: *const u8) u8 { return x.*; }
        \\fn pick(x: u8) u8 {
        \\    const value, const flag = pair: {
        \\        if (x == 1) break :pair .{ x, false };
        \\        break :pair .{ x + 1, true };
        \\    };
        \\    return if (flag) read(&value) else value;
        \\}
        \\export fn start() u8 { return pick(1) + pick(40); }
    , "start", 42);
}

test "a later enum supplies the type of an earlier undefined tuple field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\const E = enum(u32) { low = 3, high = 39, _ };
        \\fn make() error{Bad}!E { return .high; }
    ;
    const body =
        \\fn pick(x: u8, e: E) error{Bad}!u8 {
        \\    const value, const flag = pair: {
        \\        if (x == 0) break :pair .{ undefined, false };
        \\        if (x == 1) break :pair .{ e, false };
        \\        break :pair .{ try make(), true };
        \\    };
        \\    if (x == 0) return 0;
        \\    if (flag != (x == 2)) return 1;
        \\    return @intCast(@intFromEnum(value));
        \\}
        \\fn run(x: u8) u8 { return pick(x, .low) catch 1; }
        \\export fn start() u8 { return run(0) + run(1) + run(2); }
    ;
    inline for (.{ "", "inline " }) |prefix| {
        try tests.checkSource(&s, head ++ "\n" ++ prefix ++ body, "start", 42);
    }
}

test "a switch arm infers a tuple field after a local labeled exit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(x: u8) u8 {
        \\    var obj = struct { n: u8 }{ .n = 3 };
        \\    const p = &obj;
        \\    const a, const b: u32 = switch (x) {
        \\        1, 2 => pair: {
        \\            inner: {
        \\                if (x == 1) break :inner;
        \\                p.n = 15;
        \\                if (x == 2) break :inner;
        \\            }
        \\            const m: usize = 4;
        \\            break :pair .{ p.n, @intCast(m) };
        \\        },
        \\        else => .{ @as(u8, 7), 9 },
        \\    };
        \\    return a + @as(u8, @intCast(b));
        \\}
        \\export fn start() u8 { return read(0) + read(1) + read(2); }
    , "start", 42);
}

test "a nested label distinguishes local exits from outer tuple breaks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u32) { none = 1, a = 3, b = 5, c = 9 };
        \\fn read(x: u8) u8 {
        \\    const a: E, const b: E = pair: {
        \\        if (x == 0) break :pair .{ .none, .none };
        \\        inner: {
        \\            if (x == 1) break :inner;
        \\            if (x != 2) {
        \\                if (x == 3) {
        \\                    break :pair .{ .a, .c };
        \\                } else {
        \\                    break :pair .{ .b, .c };
        \\                }
        \\            }
        \\        }
        \\        if (x > 2) unreachable;
        \\        break :pair .{ .a, .b };
        \\    };
        \\    return @intCast(@intFromEnum(a) + @intFromEnum(b));
        \\}
        \\export fn start() u8 { return read(0) + read(1) + read(2) + read(3) + read(4); }
    , "start", 44);
}

test "a guarded tuple break joins its preceding assignment with the fallthrough" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(x: u8) u8 {
        \\    var used = false;
        \\    const value, const flag = pair: {
        \\        if (x == 0) break :pair .{ undefined, false };
        \\        if (x == 1) {
        \\            used = true;
        \\            break :pair .{ x, false };
        \\        }
        \\        break :pair .{ x + 1, true };
        \\    };
        \\    if (x == 0) return 0;
        \\    if (used == flag) return 0;
        \\    return value;
        \\}
        \\export fn start() u8 { return pick(0) + pick(1) + pick(40); }
    , "start", 42);
}

test "a known tuple branch binds only its selected inferred constants" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u32) { low = 3, high = 39, _ };
        \\fn pick(comptime flag: bool, x: E) u8 {
        \\    const value, const other = if (flag) .{ E.high, x } else .{ x, undefined };
        \\    return @intCast(@intFromEnum(if (flag) other else value));
        \\}
        \\export fn start() u8 { return pick(false, .low) + pick(true, .high); }
    , "start", 42);
}

test "a nested branch initializes an iteration-local record before lending it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\fn read(values: []const u8) u8 {
        \\    var total: u8 = 0;
        \\    for (values) |v| {
        \\        var tmp: R = undefined;
        \\        const ptr: *const R = if (v != 0) blk: {
        \\            tmp = .{ .n = v };
        \\            break :blk &tmp;
        \\        } else continue;
        \\        total += ptr.n;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return read(&.{ 3, 0, 39 }); }
    , "start", 42);
}

test "orelse break skips assignments before the final record pointer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\fn pick(x: ?u8, a: *const R, b: *const R) u8 {
        \\    var n: u8 = 1;
        \\    const ptr: *const R = blk: {
        \\        const v = x orelse break :blk a;
        \\        n = v + 1;
        \\        break :blk b;
        \\    };
        \\    return ptr.n + n;
        \\}
        \\export fn start() u8 {
        \\    const a = R{ .n = 3 };
        \\    const b = R{ .n = 10 };
        \\    return pick(null, &a, &b) + pick(27, &a, &b);
        \\}
    , "start", 42);
}

test "a nested return and pointer break bypass the conditional binding" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\fn pick(x: ?u8, a: *const R, b: *const R) u8 {
        \\    var n: u8 = 1;
        \\    const ptr: *const R = blk: {
        \\        const v = x orelse break :blk a;
        \\        const tag = if (v > 1) t: {
        \\            break :t v + 1;
        \\        } else if (v == 0) {
        \\            return 5;
        \\        } else break :blk b;
        \\        n = tag;
        \\        break :blk b;
        \\    };
        \\    return ptr.n + n;
        \\}
        \\export fn start() u8 {
        \\    const a = R{ .n = 3 };
        \\    const b = R{ .n = 10 };
        \\    return pick(null, &a, &b) + pick(0, &a, &b) + pick(1, &a, &b) + pick(11, &a, &b);
        \\}
    , "start", 42);
}

test "only the fallback pointer reaches the label when the tail returns" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\fn pick(x: ?u8, a: *const R, b: *const R, comptime stop: bool) u8 {
        \\    const ptr: *const R = blk: {
        \\        const v = x orelse break :blk a;
        \\        if (stop) return v;
        \\        break :blk b;
        \\    };
        \\    return ptr.n;
        \\}
        \\export fn start() u8 {
        \\    const a = R{ .n = 3 };
        \\    const b = R{ .n = 10 };
        \\    return pick(null, &a, &b, true) + pick(29, &a, &b, true) + pick(1, &a, &b, false);
        \\}
    , "start", 42);
}

test "a loop block retains its selected record pointer after assignments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\fn pick(xs: []const u8, a: *const R, b: *const R) u8 {
        \\    var sum: u8 = 0;
        \\    for (xs) |x| {
        \\        var n: u8 = 1;
        \\        const ptr: *const R = blk: {
        \\            n = x;
        \\            n += 1;
        \\            break :blk if (n == 1) a else b;
        \\        };
        \\        sum += ptr.n + n;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 {
        \\    const a = R{ .n = 3 };
        \\    const b = R{ .n = 10 };
        \\    return pick(&.{ 0, 27 }, &a, &b);
        \\}
    , "start", 42);
}

test "an indexed loop checks a scratch integer only on the path that reads it" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn pick(xs: []const u8, read: bool) u8 {
        \\    var pos: u8 = undefined;
        \\    for (xs) |x| {
        \\        if (x != 0) {
        \\            pos = x;
        \\            pos += 1;
        \\        }
        \\    }
        \\    if (read) return pos;
        \\    return 3;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { return pick(&.{}, false) + pick(&.{ 38, 0 }, true); }", "start", 42);
    try tests.checkSource(&s, source ++ "export fn start() u8 { return pick(&.{}, true); }", "start", error.ReachedUnreachable);
}

test "a nested guard after a capture prefix joins borrowed record pointers" {
    var s: Session = .init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn pick(x: ?u8, a: *const R, b: *const R) u8 {
        \\    var n: u8 = 1;
        \\    const ptr: *const R = blk: {
        \\        if (x) |v| {
        \\            const k = v + 1;
        \\            if (k < 3) {
        \\                if (v == 0) return 5;
        \\                break :blk a;
        \\            }
        \\            n = k;
        \\            break :blk b;
        \\        } else {
        \\            break :blk a;
        \\        }
        \\    };
        \\    return ptr.n + n;
        \\}
        \\fn run(x: ?u8) u8 {
        \\    const a = R{ .n = 3 };
        \\    const b = R{ .n = 10 };
        \\    return pick(x, &a, &b);
        \\}
        \\export fn start() u8 { return run(null) + run(0) + run(1) + run(18); }
    ;
    const head = "const R = struct { n: u8 }; ";
    try tests.checkSource(&s, head ++ source, "start", 42);
    try tests.checkSource(&s, head ++ "inline " ++ source, "start", 42);
}

test "a fallible optional capture initializes a union field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { value: u8, none };
        \\const R = struct { u: U };
        \\fn opt(n: u8) error{Bad}!?u8 {
        \\    if (n == 1) return error.Bad;
        \\    return if (n == 0) null else n;
        \\}
        \\fn read(n: u8) error{Bad}!u8 {
        \\    const r: R = .{ .u = if (try opt(n)) |v| .{ .value = v } else .none };
        \\    return if (r.u == .none) 2 else r.u.value;
        \\}
        \\export fn start() u8 { return (read(0) catch 0) + (read(1) catch 3) + (read(37) catch 0); }
    , "start", 42);
}

test "a switch initializes a union field on every loop iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { direct: u8, indirect: u8, discard };
        \\const R = struct { u: U };
        \\fn read(xs: []const U) u8 {
        \\    var n: u8 = 0;
        \\    for (xs) |x| {
        \\        const r: R = .{ .u = switch (x) {
        \\            .direct => |v| .{ .direct = v },
        \\            .indirect => |v| .{ .direct = v + 1 },
        \\            .discard => .discard,
        \\        } };
        \\        if (r.u != .discard) n += r.u.direct;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return read(&.{ .{ .direct = 40 }, .discard, .{ .indirect = 1 } }); }
    , "start", 42);
}

test "a slice arm can fill and borrow an array after a side effect" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn use(x: *u32) void { x.* += 1; }
        \\fn pick(flag: bool, x: u32) u32 {
        \\    var buf: [2]u32 = undefined;
        \\    var n = x;
        \\    const items: []const u32 = if (flag) data: {
        \\        use(&n);
        \\        buf = .{ n, x };
        \\        break :data &buf;
        \\    } else &.{};
        \\    if (items.len == 0) return n;
        \\    return items[0] + items[1];
        \\}
        \\export fn start() u8 { return @intCast(pick(true, 19) + pick(false, 3)); }
    , "start", 42);
}

test "a record declared inside a loop can receive a later conditional literal" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Scope = struct { n: u8 };
        \\fn run(items: []const u8) u8 {
        \\    var sum: u8 = 0;
        \\    for (items) |v| {
        \\        var local: Scope = undefined;
        \\        if (v != 0) {
        \\            local = .{ .n = v + 1 };
        \\            sum += local.n;
        \\        }
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 { return run(&.{ 1, 0, 39 }); }
    , "start", 42);
}

test "guarded tuple exits carry enum receivers and run only the selected prefix" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u8) {
        \\    _,
        \\    fn number(i: Index) u8 { return @intFromEnum(i); }
        \\};
        \\fn run(has: bool, busy: bool, i: Index) u8 {
        \\    var occupied = busy;
        \\    const index, const placeholder = inst: {
        \\        if (!has) break :inst .{ undefined, false };
        \\        if (!occupied) {
        \\            occupied = true;
        \\            break :inst .{ i, false };
        \\        }
        \\        break :inst .{ @as(Index, @enumFromInt(42)), true };
        \\    };
        \\    if (!has) return @intFromBool(occupied);
        \\    return index.number() + @as(u8, @intFromBool(placeholder)) + @as(u8, @intFromBool(occupied));
        \\}
        \\export fn start() u8 {
        \\    const i: Index = @enumFromInt(9);
        \\    return run(false, false, i) + run(true, false, i) + run(true, true, i);
        \\}
    , "start", 54);
}

test "known tuple selection binds an unused undefined element without a runtime peer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ref = enum(u8) { first = 1, last = 42 };
        \\fn run(comptime use: bool, raw: Ref) u8 {
        \\    const a, const b = if (use) .{ Ref.first, raw } else .{ raw, undefined };
        \\    if (use) return @intFromEnum(b) + @intFromEnum(a);
        \\    return @intFromEnum(a);
        \\}
        \\export fn start() u8 { return run(false, .last) + run(true, .last); }
    , "start", 85);
}

test "a conditional record joins a copied parameter with a fallible union field switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Loc = union(enum) { ptr: u32, ty: u32, none };
        \\const Info = struct { rl: Loc, ctx: u32 };
        \\fn plus(n: u32) !u32 { if (n == 0) return error.Zero; return n + 1; }
        \\inline fn run(ri: Info, keep: bool) !u32 {
        \\    const result: Info = if (keep) ri else .{
        \\        .rl = switch (ri.rl) {
        \\            .ptr => |n| .{ .ty = try plus(n) },
        \\            .none => .none,
        \\            else => ri.rl,
        \\        },
        \\        .ctx = ri.ctx,
        \\    };
        \\    return result.ctx + switch (result.rl) { .ty => |n| n, else => 0 };
        \\}
        \\fn read(n: u32, keep: bool) u32 {
        \\    const ri: Info = .{ .rl = .{ .ptr = n }, .ctx = 2 };
        \\    return run(ri, keep) catch 7;
        \\}
        \\export fn start() u32 {
        \\    if (read(0, true) != 2 or read(0, false) != 7) return 0;
        \\    return read(39, false);
        \\}
    , "start", 42);
}

test "an optional break value survives an assignment and deferred write" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(n: ?u8, p: *u8) u8 {
        \\    const x: ?u8 = if (n) |v| blk: {
        \\        p.* = 1;
        \\        defer p.* = 2;
        \\        p.* = 3;
        \\        break :blk v;
        \\    } else null;
        \\    return (x orelse 0) + p.*;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    return run(40, &n);
        \\}
    , "start", 42);
}

test "local breaks skip the outer result in a labeled capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const E = enum(u32) { a = 2, b = 10 };
        \\fn pick(x: ?u8) error{Bad}!u8 {
        \\    const value = outer: {
        \\        if (x) |v| inner: {
        \\            if (v == 1) break :inner;
    ;
    const suffix =
        \\            break :outer try get(n);
        \\        }
        \\        break :outer try get(0);
        \\    };
        \\    return @intCast(@intFromEnum(value));
        \\}
        \\fn get(x: u8) error{Bad}!E { if (x == 5) return error.Bad; if (x == 0) return .b; return .a; }
        \\export fn start() u8 {
        \\    return (pick(null) catch 0) + (pick(1) catch 0) + (pick(2) catch 0) + (pick(3) catch 0) + (pick(4) catch 10);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "const n = v + 1; if (n == 3) break :inner;" ++ suffix, "start", 42);
    try tests.checkSource(&s, prefix ++ "const n = if (v != 2) token: { break :token v + 1; } else break :inner;" ++ suffix, "start", 42);
    try tests.checkSource(&s, prefix ++ "const n = if (v == 2) break :inner else v + 1;" ++ suffix, "start", 42);
    try tests.checkSource(&s, prefix ++ "const opt: ?u8 = if (v == 2) null else v + 1; const n = opt orelse break :inner;" ++ suffix, "start", 42);
}

test "else-if captures initialize the same labeled record" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { a: u8, b: u8 };
        \\fn pick(x: ?u8, y: ?u8) u8 {
        \\    const v: R = c: {
        \\        if (x) |n| {
        \\            break :c .{ .a = n, .b = 2 };
        \\        } else if (y) |n| {
        \\            break :c .{ .a = 3, .b = n };
        \\        } else {
        \\            break :c .{ .a = 5, .b = 6 };
        \\        }
        \\    };
        \\    return v.a + v.b;
        \\}
        \\export fn start() u8 { return pick(10, 0) + pick(null, 16) + pick(null, null); }
    , "start", 42);
}

test "a typed initializer ignores the synthetic void break after two returns" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum { a, b };
        \\fn read(x: ?E, y: ?u8) u8 {
        \\    const v: E = if (x) |n| n else {
        \\        if (y) |k| {
        \\            return k;
        \\        } else {
        \\            return 12;
        \\        }
        \\    };
        \\    return if (v == .a) 20 else 2;
        \\}
        \\export fn start() u8 { return read(.a, null) + read(.b, 3) + read(null, 8) + read(null, null); }
    , "start", 42);
}

test "both branches of a switch prong can break to the switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(x: u8, b: bool) u8 {
        \\    var sum: u8 = 0;
        \\    const item: u8 = blk: switch (x) {
        \\        0 => { const v = x + 1; break :blk v; },
        \\        1 => { const v = x + 2; break :blk v; },
        \\        else => if (b) { break :blk x + 5; } else {
        \\            sum += 2;
        \\            break :blk x + 38;
        \\        },
        \\    };
        \\    return item + sum;
        \\}
        \\export fn start() u8 { return pick(0, false) + pick(2, true) + pick(2, false); }
    , "start", 50);
}

test "a labeled pointer fallback skips the binding and the remaining stores" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Scope = struct { n: u8 };
        \\fn pick(v: ?u8, root: *Scope, comptime stop: bool) u8 {
        \\    var inner: Scope = undefined;
        \\    const ptr: *Scope = scope: {
        \\        const n = v orelse break :scope root;
        \\        if (stop) return n;
        \\        inner = .{ .n = n + 1 };
        \\        root.n += 1;
        \\        break :scope &inner;
        \\    };
        \\    return ptr.n;
        \\}
        \\export fn start() u8 {
        \\    var root: Scope = .{ .n = 7 };
        \\    if (pick(null, &root, true) != 7 or pick(41, &root, true) != 41) return 1;
        \\    if (pick(null, &root, false) != 7 or pick(41, &root, false) != 42) return 2;
        \\    return root.n;
        \\}
    , "start", 8);
}

test "a nested return exits the function while the other fallback exits the label" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Scope = struct { n: u8 };
        \\fn pick(has: bool, invalid: bool, root: *Scope) u8 {
        \\    var inner: Scope = undefined;
        \\    const ptr: *Scope = scope: {
        \\        const token = if (has) blk: {
        \\            break :blk root.n + 1;
        \\        } else if (invalid) { return 13; } else break :scope root;
        \\        inner = .{ .n = token };
        \\        root.n += 2;
        \\        break :scope &inner;
        \\    };
        \\    return ptr.n;
        \\}
        \\export fn start() u8 {
        \\    var root: Scope = .{ .n = 41 };
        \\    if (pick(false, false, &root) != 41 or pick(false, true, &root) != 13) return 1;
        \\    if (pick(true, true, &root) != 42) return 2;
        \\    return root.n;
        \\}
    , "start", 43);
}

test "a scoped pointer still borrows the record after multiple effects in a loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Scope = struct { n: u8, parent: ?*Scope = null };
        \\fn sum(root: *Scope, items: []const u8) u8 {
        \\    var total: u8 = 0;
        \\    for (items) |v| {
        \\        const ptr: *Scope = scope: {
        \\            root.n += v;
        \\            root.n += 1;
        \\            break :scope root;
        \\        };
        \\        total += ptr.n;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 {
        \\    var root: Scope = .{ .n = 2 };
        \\    return sum(&root, &.{1, 33});
        \\}
    , "start", 42);
}

test "a loop-local enum loses the previous iteration's initialized bit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Name = enum(u8) { empty, item };
        \\const Value = enum(u8) { first = 13, second = 29 };
        \\fn sum(items: []const u8, force: bool) u8 {
        \\    var total: u8 = 0;
        \\    for (items) |n| {
        \\        var name: Name = .empty;
        \\        var value: Value = undefined;
        \\        if (n != 0) {
        \\            name = .item;
        \\            value = if (n == 1) .first else .second;
        \\        }
        \\        if (name != .empty or force) total += @backingInt(value);
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 { return sum(&.{1, 0, 2},
    ;
    try tests.checkSource(&s, source ++ "false); }", "start", 42);
    try tests.checkSource(&s, source ++ "true); }", "start", error.ReachedUnreachable);
}

test "nested switches infer enum literals from either side of the join" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u8) { none = 13, item = 29 };
        \\fn pick(n: u8, e: E) u8 {
        \\    const a = switch (n) {
        \\        0 => return 7,
        \\        1 => .none,
        \\        else => switch (n) { 2 => e, else => .none },
        \\    };
        \\    return @backingInt(a);
        \\}
        \\export fn start() u8 {
        \\    if (pick(0, .item) != 7 or pick(1, .item) != 13 or pick(3, .item) != 13) return 1;
        \\    return pick(2, .item);
        \\}
    , "start", 29);
}

test "a loop condition's block stores to a variable read by the next test and after the loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn f(n: u32) u32 {
        \\    var j: u32 = 0;
        \\    var s: u32 = 0;
        \\    while (b: {
        \\        j += 3;
        \\        break :b j < n;
        \\    }) {
        \\        s += j;
        \\    }
        \\    return s * 100 + j;
        \\}
        \\export fn start() u8 {
        \\    if (f(0) != 3) return 1;
        \\    if (f(4) != 306) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a short-circuited condition block keeps its stores across break and nested tests" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn f(n: u32, stop: u32) u32 {
        \\    var j: u32 = 0;
        \\    var s: u32 = 0;
        \\    while (j < n and b: {
        \\        j += 3;
        \\        break :b j != 30;
        \\    }) {
        \\        if (j == stop) break;
        \\        s += 1;
        \\    }
        \\    return s * 100 + j;
        \\}
        \\fn g(n: u32) u32 {
        \\    var j: u32 = 0;
        \\    var t: u32 = 0;
        \\    for (0..n) |_| {
        \\        if (t < 10 and b: {
        \\            j += 1;
        \\            break :b j % 2 == 0;
        \\        }) t += 5;
        \\        while (b: {
        \\            j += 1;
        \\            break :b j % 3 != 0;
        \\        }) t += 1;
        \\    }
        \\    return t * 100 + j;
        \\}
        \\export fn start() u8 {
        \\    if (f(0, 1) != 0) return 1;
        \\    if (f(20, 9) != 209) return 2;
        \\    return @intCast(g(1) - 61);
        \\}
    , "start", 42);
}

test "a condition block breaks out of the expression it stores" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn next(from: usize) ?usize {
        \\    return switch (from) {
        \\        0 => 2,
        \\        3 => 1,
        \\        else => null,
        \\    };
        \\}
        \\fn count(len: usize) isize {
        \\    var j: isize = -1;
        \\    var sum: isize = 0;
        \\    while (j < len and b: {
        \\        j = @as(isize, @intCast(next(@intCast(j + 1)) orelse break :b false)) + j + 1;
        \\        break :b true;
        \\    }) {
        \\        sum += j + 1;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 {
        \\    if (count(0) != 3) return 1;
        \\    return @intCast(count(5) * 5 + 2);
        \\}
    , "start", 42);
}

test "a skipped store in a value block joins the variable with the label's value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn find(n: u32) ?u32 {
        \\    return if (n > 7) null else n + 2;
        \\}
        \\fn f(n: u32) u32 {
        \\    var j: u32 = n;
        \\    if (n != 3 and b: {
        \\        j = (find(j) orelse break :b false) + 1;
        \\        break :b true;
        \\    }) return j;
        \\    return j + 100;
        \\}
        \\export fn start() u8 {
        \\    if (f(9) != 109) return 1;
        \\    if (f(3) != 103) return 1;
        \\    if (f(4) != 7) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a fallback break initializes the record its label returns" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = struct { a: u32, b: u32 };
        \\fn find(n: u32) ?u32 {
        \\    return if (n == 1) null else n;
        \\}
        \\fn check(n: u32) error{Bad}!u32 {
        \\    return if (n == 2) error.Bad else n;
        \\}
        \\fn f(n: u32) u32 {
        \\    const v: P = o: {
        \\        const x = find(n) orelse break :o .{ .a = 7, .b = n + 4 };
        \\        const y = check(x) catch break :o .{ .a = 8, .b = x };
        \\        break :o .{ .a = y, .b = 6 };
        \\    };
        \\    return v.a * 10 + v.b;
        \\}
        \\export fn start() u8 {
        \\    if (f(1) != 75) return 1;
        \\    if (f(2) != 82) return 2;
        \\    if (f(3) != 36) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a final break's operand leaves through its own fallback" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn find(n: u32) ?usize {
        \\    return if (n > 7) null else n + 2;
        \\}
        \\fn f(from: u32, n: u32, t: []const u8) isize {
        \\    var end: isize = -1;
        \\    const base: isize = 3;
        \\    var k: u32 = from;
        \\    while (k < n) : (k += 1) {
        \\        end = b: {
        \\            break :b @as(isize, @intCast(find(k) orelse
        \\                break :b @intCast(t.len - 1))) + base;
        \\        };
        \\    }
        \\    return end;
        \\}
        \\export fn start() u8 {
        \\    if (f(0, 0, "ab") != -1) return 1;
        \\    if (f(7, 8, "ab") != 12) return 2;
        \\    if (f(7, 9, "abcdef") != 5) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a reassigned pointer stores a whole record field at the selected element" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Loc = struct { start: u32, end: u32 };
        \\const Node = struct { n: u32, close: Loc };
        \\fn put(nodes: []Node, i: usize, loc: Loc) void {
        \\    var current: *Node = &nodes[0];
        \\    if (i != 0) current = &nodes[i];
        \\    current.close = loc;
        \\}
        \\export fn start() u32 {
        \\    var nodes = [_]Node{ .{ .n = 5, .close = .{ .start = 1, .end = 2 } }, .{ .n = 5, .close = .{ .start = 1, .end = 2 } } };
        \\    put(&nodes, 1, .{ .start = 42, .end = 17 });
        \\    if (nodes[1].close.end != 17 or nodes[0].close.start != 1 or nodes[1].n != 5) return 0;
        \\    return nodes[1].close.start;
        \\}
    , "start", 42);
}

test "a catch in a loop can skip the enclosing label tail independently of a local break" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(i: u8) error{Bad}!u8 { if (i == 2) return error.Bad; return i; }
        \\fn read(n: u8) u8 {
        \\    var x: u8 = 0;
        \\    blk: {
        \\        var i: u8 = 0;
        \\        while (i < n) : (i += 1) {
        \\            if (i == 1 and n == 4) break;
        \\            const a = get(i) catch { x += 10; break :blk; };
        \\            x += a;
        \\        }
        \\        x += 20;
        \\    }
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    if (read(4) != 20 or read(2) != 21) return 0;
        \\    return read(3);
        \\}
    , "start", 11);
}

test "an inferred pointer variable follows indexed record links" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { parent: usize, n: u32 };
        \\fn get(nodes: []Node, i: usize) u32 {
        \\    var current: *Node = &nodes[0];
        \\    if (i != 0) current = &nodes[i];
        \\    const original = current;
        \\    var cur = original;
        \\    while (cur.parent != 0) cur = &nodes[cur.parent];
        \\    return cur.n;
        \\}
        \\export fn start() u32 {
        \\    var nodes = [_]Node{ .{ .parent = 0, .n = 17 }, .{ .parent = 0, .n = 42 }, .{ .parent = 1, .n = 5 } };
        \\    if (get(&nodes, 0) != 17) return 0;
        \\    return get(&nodes, 2);
        \\}
    , "start", 42);
}

test "guarded string breaks keep a trailing unreachable on the unmatched edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Row = struct { msg: []const u8 };
        \\fn read(i: u8) u8 {
        \\    const r: Row = .{ .msg = blk: {
        \\        if (i == 1) break :blk "A";
        \\        if (i == 2) break :blk "xyz";
        \\        unreachable;
        \\    } };
        \\    return r.msg[0];
        \\}
        \\export fn start() u8 { if (read(1) != 'A') return 0; return read(
    ;
    try tests.checkSource(&s, source ++ "2); }", "start", 'x');
    try tests.checkSource(&s, source ++ "3); }", "start", error.ReachedUnreachable);
}

test "a loop can replace a nested field of its own inferred record copy" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Flags = packed struct { a: bool = false, b: bool = false };
        \\const Entry = struct { meta: struct { flags: Flags } };
        \\const entry: Entry = .{ .meta = .{ .flags = .{ .a = true } } };
        \\fn read(n: u8) u8 {
        \\    var i: u8 = 0;
        \\    var count: u8 = 0;
        \\    while (i < n) : (i += 1) {
        \\        var e = entry;
        \\        if (!e.meta.flags.a) return 0;
        \\        e.meta.flags = .{ .b = true };
        \\        if (e.meta.flags.b) count += 1;
        \\    }
        \\    return count;
        \\}
        \\export fn start() u8 { return read(3); }
    , "start", 3);
}

test "a state flag guards an integer written on an earlier while iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn read(n: u32) u32 {
        \\    var i = n;
        \\    var seen = false;
        \\    var last: u32 = undefined;
        \\    while (i != 0) : (i -= 1) {
        \\        if (i > 1) {
        \\            seen = true;
        \\            last = i;
        \\        }
        \\    }
        \\    return if (seen) last else 7;
        \\}
        \\export fn start() u32 { return read(0) + read(1) + read(4); }
    ;
    try tests.checkSource(&s, source, "start", 16);
}

test "a nested while assigns its break value to the outer loop cursor" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn walk(nodes: []const u8) u8 {
        \\    var i: u8 = 0;
        \\    while (i < nodes.len) {
        \\        var next = nodes[i];
        \\        i = while (true) {
        \\            if (next > i) break next;
        \\            if (next == 0) return i;
        \\            next = nodes[next];
        \\        };
        \\    }
        \\    return 99;
        \\}
        \\export fn start() u8 { return walk(&.{ 2, 4, 1, 0, 0 }); }
    , "start", 4);
}

test "a value switch in a loop condition joins guards, catches and a search" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\const Node = struct { kind: union(enum) { ident, num: u32, paren: ?*const Node, typed: u32 } };
        \\const Matcher = union(enum) { wildcard, expr: *const Node };
        \\fn unwrap(n: *const Node) ?*const Node {
        \\    var cur = n;
        \\    while (cur.kind == .paren) {
        \\        if (cur.kind.paren) |inner| cur = inner else return null;
        \\    }
        \\    return cur;
        \\}
        \\fn evalType(n: u32) !u32 {
        \\    if (n > 50) return error.Unknown;
        \\    return n * 2;
        \\}
        \\fn lit(n: *const Node) ?u32 {
        \\    return if (n.kind == .num) n.kind.num else null;
        \\}
        \\fn covers(n: u32, all: []const u32) bool {
        \\    for (all) |c| if (c == n) return true;
        \\    return false;
        \\}
        \\fn subsumes(a: *const Node, b: *const Node) bool {
        \\    const x = lit(a) orelse return false;
        \\    const y = lit(b) orelse return false;
        \\    return x == y;
        \\}
        \\fn dead(ms: []const Matcher, prior: []const Matcher, covered: []const u32) bool {
        \\    var all = ms.len > 0;
        \\    for (ms) |m| {
        \\        if (!switch (m) {
        \\            .wildcard => covers(0, covered),
        \\            .expr => |e| sub: {
        \\                const eu = unwrap(e) orelse break :sub false;
        \\                if (eu.kind == .ident)
        \\                    break :sub covers(1, covered);
        \\                for (prior) |p| {
        \\                    const hit = switch (p) {
        \\                        .wildcard => true,
        \\                        .expr => |pe| subsumes(pe, e),
        \\                    };
        \\                    if (hit) break :sub true;
        \\                }
        \\                if (eu.kind == .typed) {
        \\                    const t = evalType(eu.kind.typed) catch break :sub false;
        \\                    break :sub covers(t, covered);
        \\                }
        \\                if (lit(e)) |n| break :sub covers(n, covered);
        \\                break :sub false;
        \\            },
        \\        }) {
        \\            all = false;
        \\            break;
        \\        }
        \\    }
        \\    return all;
        \\}
        \\export fn start() u8 {
        \\    const ident: Node = .{ .kind = .ident };
        \\    const five: Node = .{ .kind = .{ .num = 5 } };
        \\    const six: Node = .{ .kind = .{ .num = 6 } };
        \\    const typed: Node = .{ .kind = .{ .typed = 4 } };
        \\    const wrong: Node = .{ .kind = .{ .typed = 60 } };
        \\    const once: Node = .{ .kind = .{ .paren = &five } };
        \\    const twice: Node = .{ .kind = .{ .paren = null } };
        \\    const covered: []const u32 = &.{ 1, 5, 8 };
        \\    var sum: u8 = 0;
        \\    if (dead(&.{.{ .expr = &ident }}, &.{}, covered)) sum += 1;
        \\    if (dead(&.{ .{ .expr = &five }, .{ .expr = &ident } }, &.{}, covered)) sum += 2;
        \\    if (dead(&.{.{ .expr = &six }}, &.{}, covered)) sum += 100;
        \\    if (dead(&.{.{ .expr = &six }}, &.{ .{ .expr = &five }, .{ .expr = &six } }, covered)) sum += 4;
        \\    if (dead(&.{.{ .expr = &typed }}, &.{}, covered)) sum += 8;
        \\    if (dead(&.{.{ .expr = &wrong }}, &.{}, covered)) sum += 100;
        \\    if (dead(&.{.{ .expr = &twice }}, &.{}, covered)) sum += 100;
        \\    if (dead(&.{.{ .expr = &once }}, &.{.wildcard}, covered)) sum += 16;
        \\    if (!dead(&.{.wildcard}, &.{}, covered) and !dead(&.{}, &.{}, covered)) sum += 12;
        \\    return sum;
        \\}
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 43 });
}

test "an else-if chain initializes a record only in its live arms" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    {
        const image = try s.compile(
            \\const Info = struct { tag: union(enum) { any, num: u32, string }, doc: ?[]const u8 = null };
            \\fn pick(n: u32, x: Info) Info {
            \\    const t: Info = if (n > 5) .{ .tag = .{ .num = n } } else if (x.tag == .string) .{ .tag = .string, .doc = "abc" } else .{ .tag = .any };
            \\    return t;
            \\}
            \\fn deep(n: u32) Info {
            \\    var t: Info = if (n == 0) .{ .tag = .any } else if (n == 1) .{ .tag = .string } else if (n == 2) .{ .tag = .{ .num = 7 } } else .{ .tag = .{ .num = 9 }, .doc = "z" };
            \\    if (t.tag == .any) t.doc = "xy";
            \\    return t;
            \\}
            \\fn known(comptime k: u32, n: u32) !Info {
            \\    if (n > 90) return error.Big;
            \\    const t: Info = if (n > 5) .{ .tag = .string } else if (k == 1) .{ .tag = .{ .num = n } } else if (n == 2) return error.Two else .{ .tag = .any };
            \\    return t;
            \\}
            \\export fn start() u8 {
            \\    const a = pick(20, .{ .tag = .any });
            \\    const b = pick(1, .{ .tag = .string });
            \\    const c = pick(2, .{ .tag = .any });
            \\    if (a.tag != .num or b.tag != .string or c.tag != .any or a.doc != null or c.doc != null) return 1;
            \\    if ((known(1, 3) catch return 2).tag.num != 3 or (known(0, 3) catch return 3).tag != .any or (known(0, 9) catch return 3).tag != .string) return 4;
            \\    if (known(0, 2)) |_| return 5 else |e| if (e != error.Two) return 6;
            \\    var sum: usize = a.tag.num + b.doc.?.len;
            \\    for (0..5) |i| {
            \\        const t = deep(@intCast(i));
            \\        switch (t.tag) { .any => sum += 1, .num => |n| sum += n, .string => sum -= 9 }
            \\        if (t.doc) |d| sum += d.len;
            \\    }
            \\    return @intCast(sum - 1);
            \\}
        , "start");
        defer testing.allocator.free(image);
        if (tests.native) try tests.execute(image, .{ .exited = 43 });
    }
    {
        const image = try s.compile(
            \\const Pos = struct { a: u32, b: ?[]const u8 = null };
            \\var n: u32 = 0;
            \\fn t(v: bool) bool { n += 1; return v; }
            \\fn mk(k: u32) !Pos {
            \\    const p: Pos = if (t(k == 0)) .{ .a = 1 } else if (t(k == 1)) .{ .a = 2, .b = "x" } else if (t(k == 2)) return error.Two else .{ .a = k, .b = "long" };
            \\    return .{ .a = p.a * 10 + n, .b = p.b };
            \\}
            \\export fn start() u8 {
            \\    var h: u32 = 0;
            \\    for (0..5) |k| { if (mk(@intCast(k))) |p| { h = h *% 13 +% p.a +% @as(u32, if (p.b) |b| @intCast(b.len) else 77); } else |_| h = h *% 13 +% n; }
            \\    return @intCast(h % 251);
            \\}
        , "start");
        defer testing.allocator.free(image);
        if (tests.native) try tests.execute(image, .{ .exited = 246 });
    }
}

test "a fallback inside a conditional arm keeps the arm's stores" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn half(n: u32) ?u32 { return if (n % 2 == 0) n / 2 else null; }
        \\fn f(p: ?u32, dd: bool, r: u32) u32 {
        \\    var did = dd;
        \\    const v = if (p) |c| c else blk: {
        \\        did = true;
        \\        break :blk half(r);
        \\    } orelse return if (did) 90 else 80;
        \\    return v + @as(u32, if (did) 10 else 0);
        \\}
        \\fn g(p: ?u32, r: u32) u32 {
        \\    var n: u32 = 0;
        \\    const v = if (p) |c| c else (blk: {
        \\        n += 5;
        \\        break :blk half(r);
        \\    }) orelse 3;
        \\    return v * 100 + n;
        \\}
        \\export fn start() u8 {
        \\    if (f(3, false, 1) != 3) return 1;
        \\    if (f(3, true, 1) != 13) return 2;
        \\    if (f(null, false, 8) != 14) return 3;
        \\    if (f(null, false, 7) != 90) return 4;
        \\    if (g(2, 1) != 200) return 5;
        \\    if (g(null, 8) != 405) return 6;
        \\    if (g(null, 7) != 305) return 7;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a nested conditional arm keeps its stores" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn f(a: bool, b: bool, x: u32) u32 {
        \\    var n: u32 = 0;
        \\    const v = if (a) x else if (b) blk: {
        \\        n += 5;
        \\        break :blk x + 1;
        \\    } else 7;
        \\    return v * 100 + n;
        \\}
        \\export fn start() u8 {
        \\    if (f(true, true, 3) != 300) return 1;
        \\    if (f(false, true, 3) != 405) return 2;
        \\    if (f(false, false, 3) != 700) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a conditional joins a slice with a labeled block that stores and breaks null" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const It = struct { n: u32, fn root(_: *It) ?[]const u8 { return "root"; } };
        \\fn f(p: ?[]const u8, dd: bool) ?usize {
        \\    var did = dd;
        \\    var it: It = .{ .n = 1 };
        \\    const dir = if (p) |c| c else blk: {
        \\        if (did) break :blk null;
        \\        did = true;
        \\        break :blk it.root();
        \\    } orelse return if (did) 7 else 8;
        \\    return dir.len + @as(usize, if (did) 10 else 0);
        \\}
        \\export fn start() u8 {
        \\    if (f("ab", false).? != 2) return 1;
        \\    if (f("ab", true).? != 12) return 2;
        \\    if (f(null, false).? != 14) return 3;
        \\    if (f(null, true).? != 7) return 4;
        \\    return 42;
        \\}
    , "start", 42);
}
test "a store in a breaking fallback's operand reaches the next iteration" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn half(n: u32) ?u32 { return if (n % 2 == 0) n / 2 else null; }
        \\fn go(k: u32) u32 {
        \\    var n: u32 = 0;
        \\    var did = false;
        \\    while (n < 6) {
        \\        n += 1;
        \\        const v = blk: {
        \\            if (did) break :blk null;
        \\            did = true;
        \\            break :blk half(k);
        \\        } orelse break;
        \\        n += v;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return @intCast(go(4) + 38); }
    , "start", 42);
}

test "a loop replaces an optional record that holds pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Decl = struct { kind: union(enum) { node: u32, other: u32 }, handle: *const u32 };
        \\const Opt = struct { nh: struct { node: u32, handle: *const u32 }, extra: ?u32 };
        \\fn look(n: u32, h: *const u32) error{E}!?Decl {
        \\    if (n == 99) return error.E;
        \\    if (n > 20) return null;
        \\    if (n == 7) return .{ .kind = .{ .other = 7 }, .handle = h };
        \\    return .{ .kind = .{ .node = n + 1 }, .handle = h };
        \\}
        \\fn seen(n: u32) error{E}!struct { found: bool } { return .{ .found = n == 15 }; }
        \\fn follow(first: u32, h: *const u32) error{E}!?Decl {
        \\    var current: Opt = .{ .nh = .{ .node = first, .handle = h }, .extra = null };
        \\    var result: ?Decl = null;
        \\    while (true) {
        \\        const node = current.nh.node;
        \\        const handle = current.nh.handle;
        \\        const resolved: Decl = switch (node % 5) {
        \\            0 => blk: {
        \\                const t = if (node == 10) null else node;
        \\                const n = t orelse break :blk null;
        \\                if (current.extra) |e| {
        \\                    break :blk try look(e, handle);
        \\                }
        \\                break :blk try look(n, handle);
        \\            },
        \\            1 => blk: {
        \\                const r = (try look(node, handle)) orelse break :blk null;
        \\                if (r.kind == .other) break :blk null;
        \\                break :blk try look(r.kind.node, handle);
        \\            },
        \\            2 => {
        \\                if (node == 12) return result;
        \\                const g = try seen(node);
        \\                if (g.found) return null;
        \\                current.nh.node = node + 1;
        \\                continue;
        \\            },
        \\            else => null,
        \\        } orelse return result;
        \\        const rn = switch (resolved.kind) {
        \\            .node => |rn| rn,
        \\            else => return resolved,
        \\        };
        \\        const g = try seen(rn);
        \\        if (g.found) return null;
        \\        current = .{ .nh = .{ .node = rn, .handle = resolved.handle }, .extra = null };
        \\        result = resolved;
        \\    }
        \\}
        \\fn num(n: u32, h: *const u32) u32 {
        \\    const d = (follow(n, h) catch return 1000) orelse return 0;
        \\    return switch (d.kind) { .node => |x| x, .other => |x| x * 10 };
        \\}
        \\export fn start() u8 {
        \\    const h: u32 = 1;
        \\    if (num(12, &h) != 0) return 4;
        \\    if (num(20, &h) != 21) return 5;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a captured slice peers with a labeled block that can end the loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Comp = struct { path: []const u8, name: []const u8 };
        \\const It = struct { n: u32, fn prev(i: *It) ?Comp { if (i.n == 0) return null; i.n -= 1; return .{ .path = "abc"[0..i.n], .name = "x" }; }
        \\    fn root(_: *It) ?[]const u8 { return "root"; } };
        \\fn ok(s: []const u8) error{E}!bool { return s.len != 1; }
        \\fn go() error{E}!usize {
        \\    var it: It = .{ .n = 3 };
        \\    var did = false;
        \\    var total: usize = 0;
        \\    while (true) {
        \\        const dir = if (it.prev()) |comp| comp.path else blk: {
        \\            if (did) break :blk null;
        \\            did = true;
        \\            break :blk it.root();
        \\        } orelse break;
        \\        if (!try ok(dir)) continue;
        \\        total = total * 10 + dir.len;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 {
        \\    return if ((go() catch return 1) == 204) 42 else 2;
        \\}
    , "start", 42);
}

test "a value block breaks a slice out of its loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn find(s: []const u8) []const u8 {
        \\    const rest = found: {
        \\        const line = s[1..];
        \\        for (line, 0..) |c, i| {
        \\            if (c != ' ') break :found line[0..i];
        \\        }
        \\        break :found line;
        \\    };
        \\    return rest;
        \\}
        \\export fn start() u8 {
        \\    return @intCast(find("x   ab").len * 10 + find("x      ").len * 2);
        \\}
    , "start", 42);
}

test "a switch prong breaks a value past its own defer" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var open: u32 = 0;
        \\var trail: u32 = 0;
        \\fn load(n: u32) error{Bad}!u64 {
        \\    trail = trail * 10 + open;
        \\    return if (n == 1) error.Bad else n + open;
        \\}
        \\fn go(k: enum { file, stop, other }, n: u32) error{ Bad, Stop }!u64 {
        \\    const conf = conf: {
        \\        switch (k) {
        \\            .file => {
        \\                open += 1;
        \\                defer open -= 1;
        \\                break :conf try load(n);
        \\            },
        \\            .stop => return error.Stop,
        \\            .other => {},
        \\        }
        \\        break :conf try load(7);
        \\    };
        \\    return conf + open;
        \\}
        \\export fn start() u8 {
        \\    if (go(.file, 1)) |_| return 1 else |_| {}
        \\    if (go(.stop, 5)) |_| return 2 else |_| {}
        \\    const a = go(.file, 9) catch return 3;
        \\    const b = go(.other, 9) catch return 4;
        \\    if (trail != 110 or open != 0) return 5;
        \\    return @intCast(a + b + 25);
        \\}
    , "start", 42);
}

test "a returned block breaks a typed optional after a store" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var gate: u32 = 0;
        \\fn opt(n: u32) ?u32 {
        \\    gate = gate * 2 + 1;
        \\    return if (n == 3) null else n;
        \\}
        \\fn big(n: u32) ?u64 {
        \\    return if (n == 3) null else @as(u64, n) << 33;
        \\}
        \\fn pick(n: u32) ?u32 {
        \\    return out: {
        \\        const v: ?u32 = opt(n);
        \\        gate += 4;
        \\        break :out v;
        \\    };
        \\}
        \\fn wide(n: u32) ?u64 {
        \\    return out: {
        \\        const v: ?u64 = big(n);
        \\        gate += 1;
        \\        break :out v;
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const a = pick(4) orelse return 1;
        \\    if (pick(3) != null or wide(3) != null) return 2;
        \\    const b = wide(5) orelse return 3;
        \\    if (b != 5 << 33) return 4;
        \\    return @intCast(a * 7 + gate - 3);
        \\}
    , "start", 42);
}
