const std = @import("std");
const Io = std.Io;
const testing = std.testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "comparing undefined with a comptime integer yields an undefined bool" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var a = undefined == 23;
        \\    var b = 17 < undefined;
        \\    a = true;
        \\    b = false;
        \\    return if (a and !b) 42 else 0;
        \\}
    , "start", 42);
    try testing.expectError(error.Uninitialized, s.begin("export fn start() u8 { const x = undefined == 1; return if (x) 1 else 2; }", "start"));
}

test "short circuit chains reach panic only after both operands" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\var trace: u8 = 0;
        \\fn mark(n: u8, x: bool) bool { trace = trace * 10 + n; return x; }
        \\fn either(x: u8) bool { return mark(1, x == 5) or mark(2, x == 2) or @panic("or"); }
        \\fn both(x: u8) bool { return mark(3, x != 5) and mark(4, x != 2) and @panic("and"); }
        \\export fn answer() u8 { return if (
    ;
    try tests.checkSource(&s, source ++ "either(5)) trace else 0; }", "answer", 1);
    try tests.checkSource(&s, source ++ "either(2)) trace else 0; }", "answer", 12);
    try tests.checkSource(&s, source ++ "both(5)) 0 else trace; }", "answer", 3);
    try tests.checkSource(&s, source ++ "both(2)) 0 else trace; }", "answer", 34);
    try tests.checkSource(&s, source ++ "either(7)) trace else 0; }", "answer", error.ReachedUnreachable);
    try tests.checkSource(&s, source ++ "both(7)) 0 else trace; }", "answer", error.ReachedUnreachable);
}

test "known short circuit results retain conditional calls and local writes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var calls: u8 = 0;
        \\fn tick(x: bool) bool { calls += 1; return x; }
        \\fn run(x: bool, stop: bool) u8 {
        \\    var n: u8 = 1;
        \\    if (tick(x) and a: {
        \\        if (stop) return 9;
        \\        _ = tick(false);
        \\        n += 2;
        \\        break :a false;
        \\    } and tick(true)) @compileError("and");
        \\    if (!(tick(x) or b: {
        \\        n += 4;
        \\        break :b true;
        \\    } or tick(false))) @compileError("or");
        \\    return n;
        \\}
        \\export fn answer() u8 {
        \\    if (run(true, false) != 3 or calls != 3) return 0;
        \\    if (run(false, true) != 5) return 0;
        \\    if (run(true, true) != 9) return 0;
        \\    return calls;
        \\}
    , "answer", 6);
}

test "unsigned lower bound preserves calls and distinguishes equality" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var calls: u8 = 0;
        \\fn tick(x: u32) u32 { calls += 1; return x; }
        \\fn run(x: u32, y: i8) u8 {
        \\    if (!(0 <= tick(x))) @compileError("lower bound");
        \\    if (0 > tick(x)) @compileError("strict");
        \\    if (!(tick(x) >= 0)) @compileError("reversed");
        \\    if (tick(x) < 0) @compileError("negative");
        \\    if (y < -128 or 127 < y) @compileError("signed bounds");
        \\    var n: u8 = 0;
        \\    while (tick(x) < 0) : (n += 1) {} else n += 2;
        \\    if (n != 2) return 0;
        \\    if (x <= 0 and y < 0) return 1;
        \\    return if (0 < x and y >= 0) 2 else 0;
        \\}
        \\export fn answer() u8 {
        \\    if (run(0, -1) != 1 or run(1, 0) != 2) return 0;
        \\    return calls;
        \\}
    , "answer", 10);
}

test "a guarded while with a false condition evaluates the condition once and returns else" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var calls: u8 = 0;
        \\fn tick(i: usize) usize { calls += 1; return i; }
        \\fn run(a: [0]u8) u8 {
        \\    var i: usize = 0;
        \\    return while (tick(i) < a.len) : (i += 1) {
        \\        if (a[i] != 0) break 3;
        \\    } else 17;
        \\}
        \\export fn start() u8 { const n = run(.{}); return n + calls; }
    , "start", 18);
}

test "known function identity and runtime callback comparisons follow edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn a() u8 { return 7; }
        \\fn b() u8 { return 9; }
        \\fn flag(same: bool) u8 { return if (same) 10 else 20; }
        \\fn check(p: *const fn () u8) u8 {
        \\    var q = &a;
        \\    _ = &q;
        \\    var copy: *const fn () u8 = q;
        \\    copy = p;
        \\    if (copy != p or &a != q) return 0;
        \\    if (p == q and a == p) return 1;
        \\    return if (q != p and p != &a) 2 else 0;
        \\}
        \\export fn answer() u8 {
        \\    const alias =
    ;
    const suffix =
        \\;
        \\    const addr = comptime &a == &alias;
        \\    const same = flag(comptime x: { break :x a == alias; });
        \\    if (addr != (same == 10)) return 0;
        \\    return check(alias) + same;
        \\}
    ;
    inline for (.{ .{ "a", 11 }, .{ "b", 22 } }) |case| {
        try tests.checkSource(&s, prefix ++ case[0] ++ suffix, "answer", case[1]);
    }
}

test "function comparisons reject incompatible signatures even when both names are known" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn a() u8 { return 7; }
        \\fn b() i8 { return 7; }
        \\export fn answer() u8 {
    ;
    inline for (.{ "const x = comptime a == b;", "var p = &a; _ = &p; const x = p != &b;", "var p = &a; _ = &p; const x = b == p;" }) |expr| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ expr ++ "return if (x) 1 else 0; }", "answer"));
    }
}

test "callback arrays check every address against the element prototype" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "fn a() u8 { return 7; } fn b";
    const suffix =
        \\export fn answer() u8 {
        \\    const items = [_]*const @TypeOf(a){ &a, &b };
        \\    var sum: u8 = 0;
        \\    for (items) |f| sum += f();
        \\    return sum;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "() u8 { return 9; }" ++ suffix, "answer", 16);
    inline for (.{ "() u16 { return 8; }", "(_: u8) u8 { return 9; }" }) |bad| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ bad ++ suffix, "answer"));
    }
    try tests.checkSource(&s, prefix ++ "() u8 { return 13; }" ++ suffix, "answer", 20);
}

test "invalid conditions point to the use and recover on the next edit" {
    const prefix =
        \\fn get() i8 { return 3; }
        \\fn run(x: u16) u8 {
        \\    const n: u32 = x;
    ++ "\n    ";
    const suffix = "\n}\nexport fn answer() u8 { return run(4); }";
    const good = prefix ++ "return if (x != 0) @intCast(n) else 0;" ++ suffix;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const initial = try s.compile(good, "answer");
    defer testing.allocator.free(initial);
    inline for (.{
        .{ "return if (\n        x\n    ) @intCast(n) else 0;", "x", "5:9", "u16" },
        .{ "return if (\n        get()\n    ) @intCast(n) else 0;", "get()", "5:12", "i8" },
        .{ "if (n) return 1; return 0;", "n", "4:9", "u32" },
        .{ "const b: u8 = if (42) 1 else 0; return b + @as(u8, @intCast(n));", "42", "4:23", "comptime_int" },
        .{ "return if (x != 0 or get()) @intCast(n) else 0;", "get()", "4:29", "i8" },
        .{ "var i = n; while (i) { i -= 1; } return @intCast(i);", "i", "4:23", "u32" },
    }) |case| {
        const source = prefix ++ case[0] ++ suffix;
        try testing.expectError(error.UnsupportedCondition, s.begin(source, "answer"));
        const d = s.diagnostic orelse return error.ExpectedDiagnostic;
        try testing.expectEqualStrings(case[1], source[d.span.start..d.span.end]);
        var buf: [128]u8 = undefined;
        var w = Io.Writer.fixed(&buf);
        try d.write(&w);
        try testing.expectEqualStrings("root.zig:" ++ case[2] ++ ": error: expected type 'bool', found '" ++ case[3] ++ "'\n", w.buffered());
    }
    const restored = try s.compile(good, "answer");
    defer testing.allocator.free(restored);
    try testing.expectEqual(null, s.diagnostic);
    try testing.expectEqualSlices(u8, initial, restored);
}

test "boolean equality and inequality encode all four truth table rows" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn id(x: bool) bool { return x; }
        \\fn row(a: bool, b: bool) u8 {
        \\    const x = id(a);
        \\    const alias = x;
        \\    const y = if (b) true else false;
        \\    const same = alias == y;
        \\    const different = (if (a) id(true) else false) != (b and id(b));
        \\    if (same != (a == b)) return 0;
        \\    if (different == (!a != b)) return 0;
        \\    const low: u8 = if (same) 1 else 0;
        \\    const high: u8 = if (different) 2 else 0;
        \\    return low + high;
        \\}
        \\export fn answer() u8 {
        \\    if (true == false or false != false) return 0;
        \\    return row(false, false) + 4 * row(false, true) + 16 * row(true, false) + 64 * row(true, true);
        \\}
    , "answer");
    defer testing.allocator.free(image);
    // Two bits per row, high to low: TT, TF, FT, FF. Bit 0 is ==, bit 1 is !=.
    if (tests.native) try tests.execute(image, .{ .exited = 0b01_10_10_01 });
}

test "comparison calls bind once in evaluation order and replay after edits" {
    const body =
        \\fn take(x: bool) bool { return x; }
        \\fn first() bool { return true; }
        \\export fn answer() u8 {
        \\    const x = first();
        \\    const alias = x;
        \\    return if (take(alias == flag) != last(take(true))) 7 else 3;
        \\}
    ;
    const on = "const flag = true;";
    const off = "const flag = false;";
    const yes = "fn last(b: bool) bool { return b; }";
    const no = "fn last(b: bool) bool { return !b; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ body ++ on ++ yes, 3, 0 },
        .{ body ++ on ++ no, 7, 3 },
        .{ body ++ off ++ no, 3, 3 },
    }) |step| {
        const image = try s.compile(step[0], "answer");
        defer testing.allocator.free(image);
        try testing.expectEqual(step[2], s.committed.?.reused);
        const unit = s.committed.?.units.get("answer").?;
        try testing.expectEqual(1, unit.scalars.len);
        try testing.expectEqualStrings("flag", unit.scalars[0].target.start.decl);
        try testing.expectEqual(2, unit.scalars[0].order);
        try testing.expectEqual(4, unit.bindings().len);
        for (unit.bindings(), [_][]const u8{ "first", "take", "take", "last" }, [_]u32{ 0, 1, 4, 3 }) |binding, name, order| {
            try testing.expectEqualStrings(name, binding.target.?.start.decl);
            try testing.expectEqual(order, binding.order);
        }
        if (tests.native) try tests.execute(image, .{ .exited = step[1] });
    }
    try testing.expectError(error.TypeMismatch, s.compile(body ++ off ++ "fn last(b: bool) u8 { return if (b) 1 else 0; }", "answer"));
}

test "boolean compound assignment accepts a short-circuit expression" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn inside(n: u64) bool {
        \\    var found = false;
        \\    found |= 3 <= n and n <= 7;
        \\    return found;
        \\}
        \\export fn start() u8 {
        \\    return if (!inside(2) and inside(3) and inside(7) and !inside(8)) 42 else 0;
        \\}
    , "start", 42);
}

test "boolean bitwise operators evaluate both sides in order at comptime and runtime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn mark(log: *u8, digit: u8, value: bool) bool {
        \\    log.* = log.* * 10 + digit;
        \\    return value;
        \\}
        \\fn row(a: bool, b: bool, both: bool, either: bool, different: bool) bool {
        \\    var log: u8 = 0;
        \\    if (~mark(&log, 1, a) == a or log != 1) return false;
        \\    log = 0;
        \\    const x: bool = mark(&log, 1, a) & mark(&log, 2, b);
        \\    if (x != both or log != 12) return false;
        \\    log = 0;
        \\    const y = mark(&log, 1, a) | mark(&log, 2, b);
        \\    if (y != either or log != 12) return false;
        \\    log = 0;
        \\    if ((mark(&log, 1, a) ^ mark(&log, 2, b)) != different or log != 12) return false;
        \\    log = 0;
        \\    const m = mark(&log, 1, a) and mark(&log, 2, b);
        \\    if (m != both or log != (if (a) @as(u8, 12) else 1)) return false;
        \\    log = 0;
        \\    const n = mark(&log, 1, a) or mark(&log, 2, b);
        \\    return n == either and log == (if (a) @as(u8, 1) else 12);
        \\}
        \\const flag = (true & false) | (false ^ ~false);
        \\fn check() bool {
        \\    if (!row(false, false, false, false, false)) return false;
        \\    if (!row(false, true, false, true, true)) return false;
        \\    if (!row(true, false, false, true, true)) return false;
        \\    return row(true, true, true, true, false);
        \\}
        \\export fn answer() u8 {
        \\    if (!(comptime check())) return 1;
        \\    if (flag & check()) return 42;
        \\    return 2;
        \\}
    , "answer");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "boolean operators reject integer peers, arithmetic and ordering" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "true == 1", "@as(u8, 0) != false", "false < true", "true & 1", "@as(u1, 0) | false", "true ^ @as(u8, 1)", "(true + false) == true" }) |condition| {
        try testing.expectError(error.TypeMismatch, s.compile("export fn answer() u8 { return if (" ++ condition ++ ") 1 else 0; }", "answer"));
    }
}
