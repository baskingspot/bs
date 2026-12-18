const std = @import("std");
const Io = std.Io;
const testing = std.testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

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
