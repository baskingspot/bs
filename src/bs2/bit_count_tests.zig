const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const testing = std.testing;

const mapLeaf = @import("numeric_tests.zig").mapLeaf;
const Session = @import("Session.zig");
const checkSource = @import("tests.zig").checkSource;
const execute = @import("tests.zig").execute;
const native = @import("tests.zig").native;
const simulationHeap = @import("tests.zig").simulationHeap;

test "root masks track edits to the counted integer and the shifted call" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const body =
        \\const mask: usize = pattern() << @ctz(marker);
        \\const offset = @ctz(marker);
        \\const leading = @clz(offset);
        \\const ones = @popCount(@as(i9, -4));
        \\export fn start() usize {
        \\    if (ones != 7) return 1;
        \\    return mask + leading;
        \\}
    ;
    const a = "const marker: usize = 0x580;\n";
    const b = "const marker: usize = 0x28;\n";
    const first = "fn pattern() comptime_int { return 0x35; }\n";
    const second = "fn pattern() comptime_int { return 0x13; }\n";
    try checkSource(&s, a ++ first ++ body, "start", 0x1a80 + 4);
    try checkSource(&s, b ++ first ++ body, "start", 0x1a8 + 5);
    try checkSource(&s, b ++ second ++ body, "start", 0x98 + 5);
    try checkSource(&s, a ++ first ++ body, "start", 0x1a80 + 4);
}

test "multiword counts agree with scanning individual bits in constants and parameters" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (.{ u129, i140, u256, i256, u257 }) |T| {
        const bits = @bitSizeOf(T);
        const U = @Int(.unsigned, bits);
        const high: U = 1 << (bits - 1);
        for ([_]U{ 0, 1, high, high - 1, 1 << 70, high | (1 << 64) | 8, ~@as(U, 0) }) |raw| {
            var left: usize = bits;
            var right: usize = bits;
            var ones: usize = 0;
            for (0..bits) |i| {
                if (raw & (@as(U, 1) << @intCast(i)) == 0) continue;
                left = bits - 1 - i;
                right = @min(right, i);
                ones += 1;
            }
            var buf: [1024]u8 = undefined;
            const source = try std.mem.printSentinel(&buf,
                \\fn run(comptime T: type, x: T) u8 {{
                \\    if (@clz(x) != {2d} or @ctz(x) != {3d} or @popCount(x) != {4d}) return 1;
                \\    return 0;
                \\}}
                \\export fn start() u8 {{
                \\    const x: {0s} = {1d};
                \\    if (@clz(x) != {2d} or @ctz(x) != {3d} or @popCount(x) != {4d}) return 2;
                \\    return run({0s}, x);
                \\}}
            , .{ @typeName(T), @as(T, @bitCast(raw)), left, right, ones }, 0);
            errdefer print("{s}\n", .{source});
            try checkSource(&s, source, "start", 0);
        }
    }
    if (native) {
        const image = try s.compile(
            \\noinline fn check(comptime A: type, a: A, comptime B: type, b: B) bool {
            \\    return @clz(a) == 0 and @ctz(a) == 139 and @popCount(a) == 1 and
            \\        @clz(b) == 192 and @ctz(b) == 64 and @popCount(b) == 1;
            \\}
            \\export fn start() u8 { return @intFromBool(check(i140, -(1 << 139), u257, 1 << 64)); }
        , "start");
        defer s.gpa.free(image);
        try execute(image, .{ .exited = 1 });
    }
}

test "multiword abs agrees with exact negation for constants and parameters" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (.{ i129, u129, i191, i192, u192, i193, i257 }) |T| {
        const source = comptime blk: {
            const U = @Int(.unsigned, @bitSizeOf(T));
            const high = 1 << (@bitSizeOf(T) - 1);
            var text: []const u8 = std.fmt.comptimePrint(
                \\fn check(x: {0s}, expected: {1s}) bool {{
                \\    const y = @abs(x);
                \\    return @TypeOf(y) == {1s} and y == expected;
                \\}}
                \\export fn start() u8 {{
            , .{ @typeName(T), @typeName(U) });
            for ([_]U{ 0, 1, high - 1, high, high + 1, high | (1 << 64) | 7, 0 -% @as(U, 1 << 128), ~@as(U, 0) }, 1..) |raw, i| {
                const x: comptime_int = @as(T, @bitCast(raw));
                const expected = if (x < 0) -x else x;
                text = text ++ std.fmt.comptimePrint(
                    \\
                    \\    if (@abs({1d}) != {2d} or @abs(@as({0s}, {1d})) != {2d} or !check({1d}, {2d})) return {3d};
                , .{ @typeName(T), x, expected, i });
            }
            break :blk text ++ "\n    return 0;\n}";
        };
        errdefer print("{s}\n", .{source});
        try checkSource(&s, source, "start", 0);
    }
}

test "two-word unary operations respect logical sign, carry and zero limbs" {
    var heap = simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (.{ i65, u65, i93, u93, i127, u127, i128, u128 }) |T| {
        const signed = @typeInfo(T).int.signedness == .signed;
        const U = @Int(.unsigned, @bitSizeOf(T));
        const high: U = 1 << (@bitSizeOf(T) - 1);
        inline for ([_]U{ 0, high, high - 1, high | 0x104, 1 << 64, ~@as(U, 0) }) |raw| {
            const x: T = @bitCast(raw);
            const check = comptime std.fmt.comptimePrint(
                \\    if (@clz(x) != {d} or @ctz(x) != {d} or @popCount(x) != {d}) return 1;
                \\    if (~x != {d} or @abs(x) != {d} or -%x != {d}) return 2;
                \\
            , .{ @clz(x), @ctz(x), @popCount(x), ~x, @abs(x), -%x }) ++ if (signed and raw != high) std.fmt.comptimePrint("    if (-x != {d}) return 3;\n", .{-x}) else "";
            const source = comptime std.fmt.comptimePrint(
                \\fn run(x: {0s}) u8 {{
                \\{2s}    return 0;
                \\}}
                \\export fn start() u8 {{
                \\    const x: {0s} = {1d};
                \\{2s}    return run(x);
                \\}}
            , .{ @typeName(T), x, check });
            const image = try s.compile(source, "start");
            defer s.gpa.free(image);
            if (native) try execute(image, .{ .exited = 0 });
        }
    }
}

test "wide counts fold before narrowing and checked negation traps only at the minimum" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn count(comptime x: i93) u1 { return @popCount(@abs(x)); }
        \\fn nested(x: u127) u8 { return @clz(@ctz(x)); }
        \\export fn start() u8 {
        \\    const a: u1 = @clz(@as(i65, -1));
        \\    const b: u1 = @ctz(@as(u128, 0x10000000000000002));
        \\    const c: u1 = count(-18446744073709551616);
        \\    if (a != 0 or b != 1 or c != 1) return 99;
        \\    return nested(1);
        \\}
    , "start", 7);
    inline for (.{ i65, i128 }) |T| {
        const source = comptime std.fmt.comptimePrint(
            \\fn neg(x: {0s}) {0s} {{ return -x; }}
            \\export fn start() u8 {{ return @intFromBool(neg({1d}) == 0); }}
        , .{ @typeName(T), std.math.minInt(T) });
        try checkSource(&s, source, "start", error.Overflow);
        const folded = comptime std.fmt.comptimePrint("export fn start() u8 {{ return @clz(-@as({s}, {d})); }}", .{ @typeName(T), std.math.minInt(T) });
        try testing.expectError(error.Overflow, s.compile(folded, "start"));
    }
}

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
            try testing.expectEqual(@bitSizeOf(Count), s.diagnostic.?.reason.narrowing.from.bits);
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
