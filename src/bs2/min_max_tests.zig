const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const mapLeaf = @import("numeric_tests.zig").mapLeaf;
const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "vector extrema initialize an array field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct {
        \\    data: [3]f32,
        \\    fn maximum(x: @This(), y: @This()) @This() {
        \\        const a: @Vector(3, f32) = x.data;
        \\        const b: @Vector(3, f32) = y.data;
        \\        return .{ .data = @max(a, b) };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const row = Row{ .data = .{ 3, 4, 40 } };
        \\    const r = row.maximum(.{ .data = .{ 2, 5, 42 } });
        \\    return @intFromFloat(r.data[2]);
        \\}
    , "start", 42);
}

test "extended float extrema fold constants before comparing runtime peers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn clamp(x: f80) f80 { return @min(2.0, x, 1.5); }
        \\export fn start() u8 {
        \\    inline for ([_]type{ f80, f128 }) |T| {
        \\        const x: comptime_float = @max(1e-6, @as(T, 0.5));
        \\        if (x != 0.5) return 1;
        \\        const y = @min(@as(T, 3.0), -0.25);
        \\        if (@TypeOf(y) != T or y != -0.25) return 2;
        \\    }
        \\    if (clamp(3.0) != 1.5 or clamp(-1.0) != -1.0) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "field defaults read extrema of calls in sibling constants" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn offset(x: u8) u8 { return x + 1; }
        \\const R = struct {
        \\    const high = @max(offset(10), 8);
        \\    const low = @min(offset(3), 9, 6);
        \\    n: u8 = high + low,
        \\};
        \\export fn start() u8 { return (R{}).n; }
    , "start", 15);
}

test "typed comptime integer locals refine variadic bounds across a power of two" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime T: type) u8 {
        \\    var cap: T = 31;
        \\    const a = @min(@as(u16, 256), cap, 65535);
        \\    cap = 32;
        \\    const b = @min(65535, @as(u16, 256), cap);
        \\    if (@TypeOf(a) != u5 or @TypeOf(b) != u6) return 1;
        \\    if (a != 31 or b != 32) return 2;
        \\    return 42;
        \\}
        \\export fn start() u8 { return comptime check(comptime_int); }
    , "start", 42);
}

test "generic comptime float locals keep precision and snapshot extrema before a store" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime T: type) u8 {
        \\    var x: T = 0x1.0000000000000001p0;
        \\    const before = @max(1.0, x, -1.0);
        \\    x = -2.5;
        \\    if (@TypeOf(before) != comptime_float or before <= 1.0) return 1;
        \\    if (@min(x, before) != -2.5) return 2;
        \\    return 42;
        \\}
        \\export fn start() u8 { return comptime check(comptime_float); }
    , "start", 42);
}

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
        \\    if (@max(@as(f32, 2), stored) != 2) return 5;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(32000, 255, 0x7d23, -1); }
    , "start", 42);
}

test "half extrema match Debug Zig bit for bit in replay and native code" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\export fn f(a: u16, b: u16) u32 {
        \\    const x: f16 = @bitCast(a);
        \\    const y: f16 = @bitCast(b);
        \\    const lo: u16 = @bitCast(@min(x, y));
        \\    const hi: u16 = @bitCast(@max(x, y));
        \\    return (@as(u32, hi) << 16) | lo;
        \\}
        \\export fn start() u32 { return f(0, 0); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    const page = try mapLeaf(job);
    defer std.posix.munmap(page);
    const run: *const fn (u16, u16) callconv(.c) u32 = @ptrCast(page.ptr);
    const replay = try job.input.prepareReplay();
    const edges = [_]u16{ 0, 0x8000, 1, 0x8001, 0x3ff, 0x400, 0x7bff, 0xfbff, 0x7c00, 0xfc00, 0x7c03, 0xfe21 };
    for (edges) |a| for (edges) |b| {
        const x: f16 = @bitCast(a);
        const y: f16 = @bitCast(b);
        const lo: u16 = @bitCast(@min(x, y));
        const hi: u16 = @bitCast(@max(x, y));
        const expected = (@as(u32, hi) << 16) | lo;
        try testing.expectEqual(expected, try replay.execute(&.{ a, b }, &.{}, scratch, 32));
        try testing.expectEqual(expected, run(a, b));
    };
}

test "float vector extrema select independently and fold whole constant vectors first" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(n: f32, z: f32, x: f32) u8 {
        \\    const V = @Vector(4, f32);
        \\    const a = V{ n, z, x, -x };
        \\    const b = V{ x, -z, n, x };
        \\    const lo = @min(a, b);
        \\    const hi = @max(a, b);
        \\    if (lo[0] != x or lo[2] != x or lo[3] != -x or hi[3] != x) return 1;
        \\    if (@as(u32, @bitCast(hi[1])) != 0x80000000) return 2;
        \\    const cap = @min(a, b, V{ 1, 0, 3, 4 });
        \\    if (cap[0] != 1 or @as(u32, @bitCast(cap[1])) != 0) return 3;
        \\    const h: f16 = @floatCast(x);
        \\    const left = @Vector(2, f16){ -0.0, h };
        \\    const right = @Vector(2, f16){ 0.0, -h };
        \\    const pair = @min(left, right);
        \\    if (@as(u16, @bitCast(pair[0])) != 0x8000 or pair[1] != -h) return 4;
        \\    const wide = @max(pair, @Vector(2, f64){ n, x });
        \\    if (@as(u64, @bitCast(wide[0])) != 0x8000000000000000 or wide[1] != x) return 5;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(@bitCast(@as(u32, 0x7fc00001)), -0.0, 2); }
    , "start", 42);
}

test "extended float vectors compare absolute differences against per-lane tolerances" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Scalar(comptime T: type) type {
        \\    return switch (@typeInfo(T)) { .vector => |v| v.child, else => T };
        \\}
        \\fn splat(comptime T: type, scalar: Scalar(T)) T {
        \\    return switch (@typeInfo(T)) { .vector => @splat(scalar), else => scalar };
        \\}
        \\fn check(comptime V: type, comptime expected: V, actual: V) bool {
        \\    const different = @abs(expected - actual) > @max(
        \\        @abs(expected) * splat(V, 0.25), splat(V, 1));
        \\    const low = @min(expected, actual, -expected);
        \\    if (low[0] != -8 or low[2] != -2) return false;
        \\    return !different[0] and different[1] and !different[2] and different[3];
        \\}
        \\fn run(comptime V: type) bool {
        \\    return check(V, .{ -8, -8, 2, 2 }, V{ -6, -5, 1, 0 });
        \\}
        \\export fn start() u8 {
        \\    if (!run(@Vector(4, f80))) return 1;
        \\    if (!run(@Vector(4, f128))) return 2;
        \\    return 42;
        \\}
    ;
    const image = try s.compile(source, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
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

test "signed pair extrema compare both words before narrowing the winning range" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn clamp(n: i96) u64 {
        \\    if (@TypeOf(@max(0, n)) != u95) unreachable;
        \\    return @intCast(@max(0, n));
        \\}
        \\fn limit(n: i65) u64 { return @max(n, 0); }
        \\fn check(a: i128, b: i128) bool {
        \\    return @min(a, b) == a and @max(b, a) == b and @min(b, 0, a) == a and @max(0, a, b) == b;
        \\}
        \\fn ordered(a: i128, b: i128) bool {
        \\    return @min(a, b) == a and @max(a, b) == b;
        \\}
        \\export fn start() u8 {
        \\    if (clamp(-39614081257132168796771975168) != 0 or clamp(-1) != 0 or clamp(42) != 42) return 1;
        \\    if (!check(-170141183460469231731687303715884105728, 170141183460469231731687303715884105727)) return 2;
        \\    if (!check(-18446744073709551615, 18446744073709551616)) return 3;
        \\    // 7 > 1 in the low word, but 7 < 2^64 + 1. Equal high words need unsigned low comparison.
        \\    if (!ordered(7, 18446744073709551617) or !ordered(-18446744073709551609, -1)) return 4;
        \\    if (limit(-18446744073709551616) != 0 or limit(18446744073709551615) != 18446744073709551615) return 5;
        \\    return 42;
        \\}
    , "start", 42);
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
}

test "extrema project only losing inputs when the common range needs more than a word" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\export fn check(x: i64, y: u64, low: i64, high: u64) u8 {
        \\    if (@TypeOf(@min(x,y)) != i64 or @TypeOf(@max(y,x)) != u64) return 1;
        \\    if (@min(x,y) != low or @max(x,y) != high) return 2;
        \\    if (@min(1 << 100,y,x) != low or @max(y,x,-(1 << 100)) != high) return 3;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(0,0,0,0); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const page = try mapLeaf(job);
    defer std.posix.munmap(page);
    const run: *const fn (i64, u64, i64, u64) callconv(.c) u8 = @ptrCast(page.ptr);
    const replay = try job.input.prepareReplay();
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    for ([_]i64{ std.math.minInt(i64), -1, 0, 1, 127, std.math.maxInt(i64) }) |x| {
        for ([_]u64{ 0, 1, 126, std.math.maxInt(i64), 1 << 63, std.math.maxInt(u64) }) |y| {
            const lo = @min(x, y);
            const hi = @max(x, y);
            try testing.expectEqual(42, run(x, y, lo, hi));
            try testing.expectEqual(42, try replay.execute(&.{ @bitCast(x), y, @bitCast(lo), hi }, &.{}, scratch, 64));
        }
    }
}

test "extrema keep spilled comptime integers and type arguments distinct" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn id(n: i8) i8 { return n; }
        \\fn equal(a: anytype, b: anytype) bool {
        \\    const T = @TypeOf(a,b);
        \\    if (@typeInfo(T) != .type) return false;
        \\    return a == b;
        \\}
        \\export fn start() u8 {
        \\    const big = 1 << 200;
        \\    const lo = @min(big, -1, -big, -big - 1);
        \\    const hi = @max(big + 1, 0, big, -big);
        \\    if (!equal(comptime_int, @TypeOf(lo)) or equal(u32, @TypeOf(hi))) return 1;
        \\    if (lo != -big - 1 or hi != big + 1) return 2;
        \\    const cap = @min(@as(u32, 7), big);
        \\    if (!equal(u3, @TypeOf(cap)) or cap != 7) return 3;
        \\    const typed = @max(big, @as(u8, 1));
        \\    if (@TypeOf(typed) != u201 or typed != big) return 4;
        \\    const wide = @min(@as(u128, 1 << 100), @as(i128, -(1 << 99)));
        \\    if (@TypeOf(wide) != i100 or wide != -(1 << 99)) return 5;
        \\    const folded = comptime @max(id(1), 0);
        \\    if (@TypeOf(folded) != u1 or @TypeOf(@max(id(1), 0)) != u7) return 6;
        \\    return 42;
        \\}
    , "start", 42);
}

test "integer vectors share one extrema type but select separate winners" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var x: @Vector(2, u16) = .{140, 40};
        \\    const y: @Vector(2, u64) = .{5, 100};
        \\    var z: @Vector(2, u32) = .{10, 300};
        \\    _ = .{ &x, &z };
        \\    const lo = @min(x,y,z);
        \\    const hi = @max(x,y,z);
        \\    if (@TypeOf(lo) != @Vector(2, u7) or @TypeOf(hi) != @Vector(2, u32)) return 1;
        \\    if (@TypeOf(lo, hi) != @Vector(2, u32)) return 2;
        \\    if (lo[0] != 5 or lo[1] != 40 or hi[0] != 140 or hi[1] != 300) return 3;
        \\    const a = @Vector(2, i32){ -1, 2147483647 };
        \\    const b = @Vector(2, u32){ 4294967295, 0 };
        \\    const left = @min(a, b);
        \\    const right = @max(b, a);
        \\    if (left[0] != -1 or left[1] != 0 or right[0] != 4294967295 or right[1] != 2147483647) return 4;
        \\    const mixed = @min(@Vector(2, u32){ z[0], 1 }, @Vector(2, u16){ 3, 7 });
        \\    const lane = @max(mixed[1], 0);
        \\    if (@TypeOf(mixed) != @Vector(2, u3) or @TypeOf(lane) != u3) return 5;
        \\    if (mixed[0] != 3 or lane != 1) return 6;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { const v = @min(@Vector(2,u8){1,2}, @Vector(3,u8){2,3,4}); return v[0]; }", "start"));
    try testing.expectError(error.UnsupportedMixedSign, s.begin("export fn start() u8 { const T = @TypeOf(@Vector(2,u8){1,2}, @Vector(2,i8){2,3}); return @sizeOf(T); }", "start"));
}

test "integer extrema keep runtime bounds across vector calls" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn low(a: @Vector(2, i32), b: @Vector(2, u32)) @Vector(2, i32) {
        \\    const lo = @min(a, b);
        \\    if (@inComptime()) {
        \\        if (@TypeOf(lo) != @Vector(2, i10)) @compileError("wrong constant bounds");
        \\    } else if (@TypeOf(lo) != @Vector(2, i32)) @compileError("wrong runtime bounds");
        \\    return lo;
        \\}
        \\fn high(a: @Vector(2, i32), b: @Vector(2, u32)) @Vector(2, u32) {
        \\    const hi = @max(b, a);
        \\    if (@TypeOf(hi) != @Vector(2, u32)) @compileError("wrong maximum");
        \\    return hi;
        \\}
        \\fn pair(n: u32) @Vector(2, u32) {
        \\    return @Vector(2, u32){ n, 3 };
        \\}
        \\export fn start() u8 {
        \\    const a = @Vector(2, i32){ -7, 300 };
        \\    const b = @Vector(2, u32){ 4294967295, 1 };
        \\    const lo = low(a, b);
        \\    const hi = high(a, b);
        \\    if (lo[0] != -7 or lo[1] != 1) return 1;
        \\    if (hi[0] != 4294967295 or hi[1] != 300) return 2;
        \\    const cap = @min(hi[0], hi[1], 30);
        \\    if (@TypeOf(cap) != u5 or cap != 30) return 3;
        \\    const p = pair(1);
        \\    const largest = @max(p[1], 5);
        \\    if (@TypeOf(largest) != u32 or largest != 5) return 4;
        \\    const folded = comptime low(a, b);
        \\    if (folded[0] != -7 or folded[1] != 1) return 5;
        \\    return 42;
        \\}
    , "start", 42);
}
