const std = @import("std");
const testing = std.testing;

const mapLeaf = @import("numeric_tests.zig").mapLeaf;
const Session = @import("Session.zig");
const tests = @import("tests.zig");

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
    try testing.expectError(error.UnsupportedExpression, s.compile("fn f(x:u8) u16 { return @max(x,256); } export fn start() u16 { return f(1); }", "start"));
    try testing.expectError(error.UnsupportedExpression, s.compile("fn f(x:u8) i8 { return @min(x,-1); } export fn start() i8 { return f(1); }", "start"));
    try testing.expectError(error.UnsupportedExpression, s.compile("fn f(x:i16,y:u8) u16 { return @max(x,y); } export fn start() u16 { return f(1,2); }", "start"));
    try testing.expectError(error.UnsupportedExpression, s.compile("fn f(x:i8,y:u64) u64 { return @max(x,y); } export fn start() u64 { return f(1,2); }", "start"));
}
