const testing = @import("std").testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "production replay resumes float conversions after private calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn input(x: i32) i32 { return x; }
        \\fn number(x: i32) f64 { return @floatFromInt(input(x)); }
        \\fn narrow(x: i32) f32 { return @floatCast(number(x) + 0.875); }
        \\fn calc(x: i32) u8 { return @intFromFloat(narrow(x)); }
    ;
    try tests.checkSource(&s, source ++ "export fn main() u8 { return calc(73); }", "main", 73);
    try tests.checkSource(&s, source ++ "export fn main() u8 { return calc(-2); }", "main", error.OutOfRange);
}

test "private float words stay out of root scalar reads and generic tuples" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.UnsupportedSignature, s.begin("const n: f32 = 1; export fn main() u8 { return @intFromFloat(n); }", "main"));
    try testing.expectError(error.UnsupportedExpression, s.begin("fn first(x: anytype) u8 { return @intFromFloat(x[0]); } export fn main() u8 { return first(.{@as(f32, 1)}); }", "main"));
}

test "private calls carry float words through replay and native registers and stack" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn narrow(x: f64) f32 { return @floatCast(x); }
        \\fn widen(x: f32) f64 { return x; }
        \\fn number(x: i32) f64 { return @floatFromInt(x); }
        \\fn bits(x: u64) f64 { return @bitCast(x); }
        \\fn pick(a: f32, b: f64, c: i32, d: f32, e: f64, f: u8, g: f32, h: f64) f64 {
        \\    if (@as(u32, @bitCast(a)) != 0x80000000) return 1;
        \\    if (@as(u64, @bitCast(b)) != 0x8000000000000000) return 2;
        \\    if (number(c) + d != e or f != 7) return 3;
        \\    if (@as(u32, @bitCast(g)) != 0x7fc01234 or g == g) return 4;
        \\    return h;
        \\}
        \\fn check(x: f64) u8 {
        \\    const y = narrow(x);
        \\    if (y != 1.0) return 5;
        \\    const z = pick(@as(f64, -0.0), widen(-0.0), -3, 1.5, if (x > y) -1.5 else y, 7, @bitCast(@as(u32, 0x7fc01234)), bits(0xfff8000000001234));
        \\    if (z == z or @as(u64, @bitCast(z)) != 0xfff8000000001234) return 6;
        \\    return 0;
        \\}
        \\export fn answer() u8 {
        \\    const replay = comptime check(0x1.000001p0);
        \\    if (replay != 0) return replay;
        \\    const zero: f32 = -0.0;
        \\    const n = comptime narrow(zero);
        \\    if (@as(u32, @bitCast(n)) != 0x80000000) return 7;
        \\    return check(0x1.000001p0);
        \\}
    , "answer");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 0 });
}

test "same-width private parameter and result edits invalidate imported callers independently" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\export fn answer() u8 { return @intFromBool(lib.one(1) == 1); }
    ;
    for ([_][:0]const u8{
        "pub fn one(x: u32) u32 { return x; }",
        "pub fn one(x: f32) u32 { return @bitCast(x); }",
        "pub fn one(x: f32) f32 { return x; }",
        "pub fn one(x: f32) f32 { return x + 1; }",
    }, [_]u8{ 1, 0, 1, 0 }, [_]usize{ 0, 0, 0, 1 }) |lib, expected, reused| {
        const files = [_]Session.Source{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = lib } };
        const image = try s.compileFiles(&files, "answer");
        defer testing.allocator.free(image);
        try testing.expectEqual(reused, s.committed.?.reused);
        var fresh = Session.init(testing.allocator);
        defer fresh.deinit();
        const clean = try fresh.compileFiles(&files, "answer");
        defer testing.allocator.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
        if (tests.native) try tests.execute(image, .{ .exited = expected });
    }
}

test "intFromFloat truncates before checking the integer range in replay and native code" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn check(x: u32, y: u64) u8 {
        \\    const a: f32 = @bitCast(x);
        \\    const b: f64 = @bitCast(y);
        \\    if (@as(i8, @intFromFloat(a)) != -128) return 1;
        \\    if (@as(u8, @intFromFloat(a / 256.0)) != 0) return 2;
        \\    if (@as(u64, @intFromFloat(b + 0.0)) != 0xfffffffffffff800) return 3;
        \\    if (@as(i64, @intFromFloat(-0x1p63)) != -0x8000000000000000) return 4;
        \\    return 0;
        \\}
        \\fn unordered(z: u64) u8 {
        \\    const nan: f64 = @bitCast(z);
        \\    if (@as(i32, @intFromFloat(nan)) != -2147483648) return 5;
        \\    if (@as(u32, @intFromFloat(nan)) != 0) return 6;
        \\    return 0;
        \\}
        \\export fn answer() u8 {
        \\    const replay = comptime check(0xc300c000, 0x43efffffffffffff);
        \\    if (replay != 0) return replay;
        \\    if (unordered(0x7ff8000000000000) != 0) return 7;
        \\    return check(0xc300c000, 0x43efffffffffffff);
        \\}
    , "answer");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 0 });

    const prefix = "fn f(x: u32) u8 { return @intFromFloat(@as(f32, @bitCast(x)) + 0.0); } export fn answer() u8 { return ";
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "comptime f(0xbf800000); }", "answer"));
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "comptime f(0x7fc00000); }", "answer"));
    try testing.expectError(error.OutOfRange, s.begin("export fn answer() u64 { return @intFromFloat(0x1p64); }", "answer"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn answer() u8 { return @intFromFloat(1); }", "answer"));
    const trap = try s.compile(prefix ++ "f(0x43800000); }", "answer");
    defer testing.allocator.free(trap);
    if (tests.native) try tests.execute(trap, .{ .signal = .ILL });
}

test "floatFromInt rounds once on both sides of unsigned midpoints in replay and native code" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn check(x: u64, y: i64, n: i8, u: u32) u8 {
        \\    const a: f32 = @floatFromInt(x);
        \\    if (@as(u32, @bitCast(a)) != 0x5f000000) return 1;
        \\    const b: f32 = @floatFromInt(x + 1);
        \\    if (@as(u32, @bitCast(b)) != 0x5f000001) return 2;
        \\    const c: f64 = @floatFromInt(x + 1024);
        \\    if (@as(u64, @bitCast(c)) != 0x43e0000010000000) return 3;
        \\    const d: f64 = @floatFromInt(x + 1025);
        \\    if (@as(u64, @bitCast(d)) != 0x43e0000010000001) return 4;
        \\    if (@as(f32, @floatFromInt(y)) != -0x1p63) return 5;
        \\    if (@as(f64, @floatFromInt(n)) != -127.0) return 6;
        \\    if (@as(f64, @floatFromInt(u)) != 4294967295.0) return 7;
        \\    if (@as(f32, @floatFromInt(-16777219)) != -16777220.0) return 8;
        \\    return 0;
        \\}
        \\export fn answer() u8 {
        \\    const replay = comptime check(0x8000008000000000, -0x8000000000000000, -127, 0xffffffff);
        \\    if (replay != 0) return replay;
        \\    return check(0x8000008000000000, -0x8000000000000000, -127, 0xffffffff);
        \\}
    , "answer");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 0 });
}

test "float and checked narrow locals flow into distinct optional payloads" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\export fn answer() u8 {
        \\    var f: f32 = 1.25;
        \\    f += 0.25;
        \\    var y: u8 = 29;
        \\    var n: u5 = @intCast(y);
        \\    const pair = @addWithOverflow(n, 1);
        \\    if (pair[1] != 0) return 3;
        \\    n = pair[0];
        \\    var flag: bool = true;
        \\    flag = f != 1.5;
        \\    var b: ?bool = null;
        \\    b = flag;
        \\    var x: ?u8 = null;
        \\    x = n;
        \\    y = 12;
        \\    const payload = x orelse return 1;
        \\    y += payload;
        \\    if (b != false) return 2;
        \\    return y;
        \\}
    , "answer");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "explicit floatCast rounds f64 to f32 at precision and range boundaries" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\export fn answer() u8 {
        \\    var x: f64 = 0x1.000001p0;
        \\    const even = @as(f32, @floatCast(x));
        \\    if (@as(u32, @bitCast(even)) != 0x3f800000) return 1;
        \\    x = 0x1.000003p0;
        \\    var y: f32 = @floatCast(x);
        \\    if (@as(u32, @bitCast(y)) != 0x3f800002) return 2;
        \\    x = -0x1p-150;
        \\    y = @floatCast(x);
        \\    if (@as(u32, @bitCast(y)) != 0x80000000) return 3;
        \\    x = 0x1.0000000000001p-150;
        \\    y = @floatCast(x);
        \\    if (@as(u32, @bitCast(y)) != 1) return 4;
        \\    x = 0x1.ffffffp127;
        \\    y = @floatCast(x);
        \\    if (@as(u32, @bitCast(y)) != 0x7f800000) return 5;
        \\    const rounded: f32 = @floatCast(16777217);
        \\    if (rounded != 16777216.0) return 6;
        \\    const above: f32 = @floatCast(0x1000001000000000 * 0x1000000000000000 + 1);
        \\    if (@as(u32, @bitCast(above)) != 0x7b800001) return 7;
        \\    return 0;
        \\}
    , "answer");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 0 });
}

test "float locals preserve bits and compare unordered results before branch inversion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\export fn main() u8 {
        \\    var a: f32 = -0.0;
        \\    const neg: u32 = @bitCast(a);
        \\    a += 1.5;
        \\    const b: f64 = a;
        \\    var c: f64 = 4.0;
        \\    c = (c - b) * 3.0 / 2.0;
        \\    const bits: u64 = @bitCast(c);
        \\    const back: f64 = @bitCast(bits);
        \\    if (neg != 0x80000000) return 1;
        \\    if (bits != 0x400e000000000000) return 2;
        \\    if (back <= a) return 3;
        \\    const nan = a * 0.0 / 0.0;
        \\    if (nan == nan) return 4;
        \\    if (nan < a) return 5;
        \\    if (!(nan >= a)) return 0;
        \\    return 6;
        \\}
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 0 });
}

test "float literals round once and unary minus flips only the sign" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\export fn answer() u8 {
        \\    const above = 0x1.0000010000000001p0;
        \\    var x: f32 = above;
        \\    if (@as(u32, @bitCast(x)) != 0x3f800001) return 1;
        \\    const wide = x + @as(f64, 0x1p-30);
        \\    if (wide <= x or wide - x != 0x1p-30) return 5;
        \\    x = @bitCast(@as(u32, 0x7fc01234));
        \\    if (@as(u32, @bitCast(-x)) != 0xffc01234) return 2;
        \\    const y: f64 = x;
        \\    if (!(y != x)) return 3;
        \\    if (0.0 <= y or y > 0.0) return 4;
        \\    return 0;
        \\}
    , "answer");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 0 });
}

test "bit casts preserve signed float bits and require the logical width of overflow fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn check(n: i8, u: u8, bits: i32) u8 {
        \\    const product = @mulWithOverflow(n, -1);
        \\    if (product[0] != -128 or product[1] != 1) return 1;
        \\    var x: u3 = @truncate(u);
        \\    x = @bitCast(@as(u3, x));
        \\    const sum = @addWithOverflow(x, product[1]);
        \\    if (sum[0] != 0 or sum[1] != 1) return 2;
        \\    const f: f32 = @bitCast(bits);
        \\    if (@as(i32, @bitCast(f)) != bits) return 3;
        \\    const y: f64 = f;
        \\    if (y * -2.0 != 3.0) return 4;
        \\    const exact: f32 = -16777218;
        \\    if (@as(u32, @bitCast(exact)) != 0xcb800001) return 5;
        \\    return 42;
        \\}
        \\export fn main() u8 { return check(-128, 255, -1077936128); }
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    inline for (.{ "0", "1" }) |field| {
        try testing.expectError(error.InvalidBitCast, s.begin("export fn start() u8 { return @bitCast(@addWithOverflow(@as(u3, 7), 1)[" ++ field ++ "]); }", "start"));
    }
}

test "local float carriers do not enable an integer ABI or implicit reinterpretation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const start = "export fn start() u8 { return 0; }";
    try testing.expectError(error.UnsupportedSignature, s.begin("export fn f(x: f32) u32 { return @bitCast(x); }" ++ start, "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin("export fn f() f64 { return 1.0; }" ++ start, "start"));
    const prefix = "export fn start() u8 { const x: f32 = ";
    const suffix = "; return @intFromBool(x == 0); }";
    try testing.expectError(error.InvalidBitCast, s.begin(prefix ++ "@bitCast(@as(u64, 0))" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@floatFromInt(1.0)" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@floatFromInt(true)" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@floatCast(@as(u32, 1))" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@as(u32, 1)" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "16777217" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "-16777217" ++ suffix, "start"));
    try testing.expectError(error.DivisionByZero, s.begin(prefix ++ "0.0 / 0.0" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { var d: f64 = 1.0; d += 1; const y: f32 = d; return @intFromBool(y == 0); }", "start"));
}
