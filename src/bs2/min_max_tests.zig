const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const mapLeaf = @import("numeric_tests.zig").mapLeaf;
const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "a trailing half never narrows scalar, interpreted or native extrema" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const h: f16 = 0x1.006p0;
        \\const cap = @max(@as(f32, 256.125), h);
        \\fn id(x: f32) f32 { return x; }
        \\fn check(x: i16, y: u8, raw: u16, z: f32) u8 {
        \\    var stored: f16 = @bitCast(raw);
        \\    stored = -stored;
        \\    if (@as(u16, @bitCast(stored)) != 0xfd23 or @as(u16, @bitCast(@abs(stored))) != raw) return 1;
        \\    const floor = comptime @min(id(2), h);
        \\    const bounded = @min(@max(x, y), 300);
        \\    if (@TypeOf(cap) != f32 or @TypeOf(floor) != f32 or @TypeOf(bounded) != u9) return 2;
        \\    if (@max(z, floor, h) != 1.001953125) return 3;
        \\    if (@min(@max(z, bounded, floor, h), cap) != 256.125) return 4;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(32000, 255, 0x7d23, -1); }
    , "start", 42);
    inline for (.{ "@min(x, 1)", "@max(@as(f32, 2), x)" }) |expr| {
        try testing.expectError(error.UnsupportedExpression, s.begin("export fn f(raw: u16) f32 { const x: f16 = @bitCast(raw); return " ++ expr ++ "; } export fn start() u8 { return 0; }", "start"));
    }
}

test "mixed extrema promote known winners by value and runtime peers by type" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\const lo = @min(@as(i16, -2), 1);
        \\const high = @max(@as(f32, -1), @min(@as(i64, 16777218), 20000000));
        \\const inf: f32 = @bitCast(@as(u32, 0x7f800000));
        \\fn check(x: f32, y: f64, i: i54, n: i25, z: u8) u8 {
        \\    if (@TypeOf(lo) != i2 or lo != -2 or high != 16777218.0) return 1;
        \\    if (@min(x, i, y) != -9007199254740992.0 or @min(x, n) != -16777216.0) return 2;
        \\    if (@as(u32, @bitCast(@min(x, inf))) != 0x80000000) return 3;
        \\    if (@as(u32, @bitCast(@max(x, -inf))) != 0x80000000) return 4;
        \\    if (@as(u64, @bitCast(@max(x, y))) != 0x8000000000000000) return 5;
        \\    if (@as(u32, @bitCast(@max(x, 0))) != 0) return 6;
        \\    if (@as(u32, @bitCast(@min(x, -0.0, 0))) != 0) return 7;
        \\    if (@TypeOf(@min(z, -1)) != i1 or @TypeOf(@max(n,z)) != u24) return 8;
        \\    if (@max(x, @min(@as(i64, 16777218), 18446744073709551615)) != high) return 9;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(-0.0, 0.0, -9007199254740992, -16777216, 255); }
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn f(x: u8, y: f32) f32 { return @max(y, @min(x, -16777218)); }
        \\export fn start() u8 { return @intFromFloat(f(1, 2)); }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn f(x: f32) f32 { return @max(x, 16777217); }
        \\export fn start() u8 { return @intFromFloat(f(1)); }
    , "start"));
}

test "float extrema fold constants first, preserving operand order within each group" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\const zero = @min(@as(f32, 0), 2, -0.0);
        \\fn id(x: f32) f32 { return x; }
        \\fn check(x: f32, y: f64, i: i25, j: u53) u8 {
        \\    if (@as(u32, @bitCast(zero)) != 0x80000000) return 1;
        \\    if (@as(u32, @bitCast(@max(x, 0.0))) != 0) return 2;
        \\    const tie = comptime @max(id(0.0), -0.0);
        \\    if (@as(u32, @bitCast(tie)) != 0x80000000) return 3;
        \\    const n = comptime @min(@as(f32, @bitCast(@as(u32, 0x7fc00001))), @as(f32, @bitCast(@as(u32, 0x7f800002))));
        \\    if (@as(u32, @bitCast(n)) != 0x7f800002) return 4;
        \\    if (@max(x, 2, y, 1.5) != 2.0000000001) return 5;
        \\    if (@min(3, y) != y or @max(-2.5, x) != x) return 6;
        \\    if (@as(u32, @bitCast(@min(x, @as(f32, 0.0) + 0.0))) != 0) return 7;
        \\    if (@as(u64, @bitCast(@max(x, @as(f64, @as(f32, 0))))) != 0) return 8;
        \\    if (@min(x, i) != -16777216 or @max(y, j) != 9007199254740991) return 9;
        \\    if (@max(n, -3.0, x, 0.0) != 0 or @min(x, 16777217, -3) != -3) return 10;
        \\    if (@as(u32, @bitCast(@min(x, n))) != 0x80000000) return 11;
        \\    if (@as(u32, @bitCast(@max(-0.0, x, 0.0))) != 0) return 12;
        \\    const rounded = comptime @min(n, @floor(id(n)));
        \\    if (@as(u32, @bitCast(rounded)) != 0x7f800002) return 13;
        \\    const literal = comptime @max(-3, -2.5, -4.0);
        \\    return @intFromFloat(literal + 44.5);
        \\}
        \\export fn start() u8 { return check(-0.0, 2.0000000001, -16777216, 9007199254740991); }
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn f(x: f32, y: u25) f32 { return @min(x, y); }
        \\export fn start() u8 { return @intFromFloat(f(1, 2)); }
    , "start"));
}

test "mixed extrema agree with ordered integers and native Zig on every byte pair" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\export fn f(x: i8, y: u8) i32 {
        \\    const lo: i8 = @min(x, y);
        \\    const hi: u8 = @max(y, x);
        \\    const capped: u3 = @min(hi, @as(u32, 7), y);
        \\    return @as(i32, lo) * 65536 + @as(i32, hi) * 256 + capped;
        \\}
        \\export fn start() i32 { return f(0, 0); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    const page = try mapLeaf(job);
    defer std.posix.munmap(page);
    const run: *const fn (i8, u8) callconv(.c) i32 = @ptrCast(page.ptr);
    const replay = try job.input.prepareReplay();
    for (0..256) |a| for (0..256) |b| {
        const x: i8 = @bitCast(@as(u8, @intCast(a)));
        const y: u8 = @intCast(b);
        const lower: i32 = if (@as(i32, x) < y) x else y;
        const upper = @as(i32, x) + y - lower;
        const expected = lower * 65536 + upper * 256 + if (y < 7) y else @as(i32, 7);
        const native = @as(i32, @min(x, y)) * 65536 + @as(i32, @max(y, x)) * 256 + @min(@max(y, x), @as(u32, 7), y);
        try testing.expectEqual(expected, native);
        try testing.expectEqual(@as(u32, @bitCast(expected)), try replay.execute(&.{ a, b }, &.{}, scratch, 32));
        try testing.expectEqual(expected, run(x, y));
    };
}

test "odd extrema preserve native widths and sign extension through a wider comparison" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\export fn f(x: i16, y: u8) i32 {
        \\    const small: i5 = @truncate(x);
        \\    const lo = @min(small, y, small);
        \\    const hi = @max(x, y);
        \\    const cap = @min(hi, @as(u32, 256));
        \\    if (@TypeOf(lo) != i5 or @TypeOf(hi) != u15 or @TypeOf(cap) != u9) return -1;
        \\    const floor = @max(y, 256);
        \\    const neg = @min(y, -1);
        \\    if (@TypeOf(floor) != u9 or @TypeOf(neg) != i1) return -2;
        \\    if (floor != 256 or neg != -1) return -3;
        \\    return (@as(i32, lo) + 16) * 512 + cap;
        \\}
        \\export fn start() i32 { return f(0, 0); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const page = try mapLeaf(job);
    defer std.posix.munmap(page);
    const run: *const fn (i16, u8) callconv(.c) i32 = @ptrCast(page.ptr);
    for (0..65536) |bits| {
        const x: i16 = @bitCast(@as(u16, @intCast(bits)));
        const y: u8 = @truncate(bits >> 8);
        const small: i5 = @truncate(x);
        const lo = @min(small, y, small);
        const cap = @min(@max(x, y), @as(u32, 256));
        try testing.expectEqual((@as(i32, lo) + 16) * 512 + cap, run(x, y));
    }
}

test "extrema evaluate every call exactly once in source order even for a u0 result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn id(x: u8) u8 { return x; }
        \\export fn start() u8 { return @max(id(1), @min(id(2), 0), id(3)); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    var scratch: [32]u64 = undefined;
    try testing.expectEqual(9, try job.input.execute(&.{}, &.{
        .{ .arguments = &.{1}, .result = 4 },
        .{ .arguments = &.{2}, .result = 15 },
        .{ .arguments = &.{3}, .result = 9 },
    }, &scratch, 32));
}

test "extrema refine all operands together and keep untyped results untyped" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn f(x: i16, y: u8, z: u32) u32 { return @max(x,y,z); }
        \\fn g(x: i8) u7 { return @max(x,0); }
        \\fn small(x: u64, y: u8) u8 { return @min(x,y); }
        \\fn low(x: i64, y: i8) i64 { return @min(-1,x,y); }
        \\export fn start() u8 {
        \\    if (f(-1, 254, 4000000000) != 4000000000) return 1;
        \\    if (f(32000, 254, 0) != 32000) return 2;
        \\    if (@clz(@max(@as(u32, 1),3)) != 0) return 3;
        \\    if (small(18446744073709551615, 255) != 255) return 4;
        \\    if (low(-9223372036854775808, -128) != -9223372036854775808) return 5;
        \\    if (low(1, -128) != -128 or low(0, 7) != -1) return 6;
        \\    return g(-128) + @as(u8, @min(300, 7, -2) + 42);
        \\}
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 40 });
    try testing.expectError(error.UntypedBitCount, s.compile("export fn start() u8 { return @clz(@max(1,2)); }", "start"));
    try testing.expectError(error.NarrowingReturn, s.compile("fn f(x:u8) u2 { return @min(x,7); } export fn start() u8 { return f(1); }", "start"));
    try testing.expectError(error.NarrowingReturn, s.compile("fn f(x:u16) u8 { return @min(x,256); } export fn start() u8 { return f(1); }", "start"));
    try testing.expectError(error.UnsupportedExpression, s.compile("fn f(x:i8,y:u64) u64 { return @max(x,y); } export fn start() u64 { return f(1,2); }", "start"));
}
