const std = @import("std");
const testing = std.testing;

const mapLeaf = @import("numeric_tests.zig").mapLeaf;
const Session = @import("Session.zig");
const execute = @import("tests.zig").execute;
const native = @import("tests.zig").native;

test "bit counts include zero and the sign bit and fit exactly the Zig result type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ i8, i16, i32, i64 }) |T| {
        const Count = @TypeOf(@clz(@as(T, 0)));
        const source = comptime std.fmt.comptimePrint(
            \\export fn check(x: {0s}) u32 {{
            \\    const a: {1s} = @clz(x);
            \\    const b: {1s} = @ctz(x);
            \\    const c: {1s} = @popCount(x);
            \\    return @as(u32,a) * 10000 + @as(u32,b) * 100 + @as(u32,c);
            \\}}
            \\export fn start() u32 {{ return check(0); }}
        , .{ @typeName(T), @typeName(Count) });
        try s.begin(source, "start");
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const page = try mapLeaf((try s.next(arena.allocator())).?);
        defer std.posix.munmap(page);
        const run: *const fn (T) callconv(.c) u32 = @ptrCast(page.ptr);
        for ([_]T{ 0, -1, std.math.minInt(T), 12 }) |x| {
            try testing.expectEqual(@as(u32, @clz(x)) * 10000 + @as(u32, @ctz(x)) * 100 + @popCount(x), run(x));
        }
        s.cancel();
        inline for (.{ "clz", "ctz", "popCount" }) |name| {
            const bad = comptime std.fmt.comptimePrint("fn f(x: {s}) u8 {{ return @as(u{d}, @{s}(x)); }} export fn start() u8 {{ return f(0); }}", .{ @typeName(T), @bitSizeOf(Count) - 1, name });
            try testing.expectError(error.NarrowingReturn, s.compile(bad, "start"));
            try testing.expectEqual(@bitSizeOf(Count), s.diagnostic.?.reason.narrowing.from);
        }
    }
}

test "nested counts use logical widths and typed constants fold before narrowing" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn count(x: u64) u7 { return @popCount(x); }
        \\fn zero() u0 { return 0; }
        \\fn low(a: u5) u3 {
        \\    var x: u5 = a;
        \\    _ = &x;
        \\    return @truncate(@abs(x));
        \\}
        \\comptime {
        \\    var a: u5 = 29;
        \\    a = low(a);
        \\    if (a != 5) @compileError("wrong low bits");
        \\}
        \\export fn start() u8 {
        \\    if (@clz(low(25)) != 2) return 10;
        \\    const z: u0 = @ctz(@clz(@popCount(zero())));
        \\    if (z != 0) return 5;
        \\    if (@rem(@as(i8,-128),-1) != 0 or @mod(@as(i8,-128),-1) != 0) return 7;
        \\    if (@as(i8,-5) >> 1 != -3 or @as(i8,1) << 7 != -128) return 8;
        \\    if (@as(i8,-128) *| -1 != 127 or @as(i8,127) +| 1 != 127) return 9;
        \\    const a: u1 = @clz(@as(i16, -1));
        \\    const b: u1 = @ctz(@as(u32, 2));
        \\    const c: u1 = @popCount(@as(u64, 0));
        \\    if (a != 0) return 1;
        \\    if (b != 1) return 2;
        \\    if (c != 0) return 3;
        \\    if (@ctz(count(0)) != 7) return 4;
        \\    return @clz(count(1));
        \\}
    , "start");
    defer testing.allocator.free(image);
    if (native) try execute(image, .{ .exited = 6 });
    inline for (.{ "clz", "ctz", "popCount" }) |name| {
        try testing.expectError(error.UntypedBitCount, s.compile("export fn start() u8 { return @" ++ name ++ "(42); }", "start"));
    }
}

test "byte and sub-byte counts agree with counting individual bits" {
    inline for (1..9) |bits| try checkCounts(bits);
}

fn checkCounts(comptime bits: usize) !void {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(comptime std.fmt.comptimePrint(
        \\export fn f(input: u8, next: u8) u16 {{
        \\    var x: u{d} = @truncate(input);
        \\    const first = @abs(x);
        \\    x = @intCast(next);
        \\    if (first < x) return @as(u16, first) + 1000;
        \\    if (first != x) return @as(u16, x) + 2000;
        \\    return @as(u16, @clz(x)) * 100 + @as(u16, @ctz(x)) * 10 + @as(u16, @popCount(x));
        \\}}
        \\export fn start() u16 {{ return f(0, 0); }}
    , .{bits}), "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const page = try mapLeaf(job);
    defer std.posix.munmap(page);
    const run: *const fn (u8, u8) callconv(.c) u16 = @ptrCast(page.ptr);
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    const replay = try job.input.prepareReplay();
    const limit = 1 << bits;
    for (limit..256) |n| try testing.expectError(error.OutOfRange, replay.execute(&.{ 0, n }, &.{}, scratch, 3));
    for (0..256) |x| {
        var left: usize = bits;
        var right: usize = bits;
        var ones: usize = 0;
        for (0..bits) |i| {
            if (x & (@as(usize, 1) << @intCast(i)) == 0) continue;
            left = bits - 1 - i;
            right = @min(right, i);
            ones += 1;
        }
        const first = x % limit;
        for ([_]usize{ first, first ^ 1 }) |next| {
            const expected = if (first < next) first + 1000 else if (first > next) next + 2000 else left * 100 + right * 10 + ones;
            try testing.expectEqual(expected, try replay.execute(&.{ x, next }, &.{}, scratch, 3));
            try testing.expectEqual(expected, run(@intCast(x), @intCast(next)));
        }
    }
}
