const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const mapLeaf = @import("numeric_tests.zig").mapLeaf;
const Session = @import("Session.zig");
const tests = @import("tests.zig");

const Operation = enum { add, sub, mul };

test "both overflow fields agree with wide arithmetic and native Zig Debug" {
    inline for (.{ u1, u2, u3, u4, u5, u6, u7, u8, i1, i3, i8, u9, i12, u16, i16, i21, u24, u32, i32, u33, i33, u63, i63, u64, i64 }) |T| {
        inline for (std.enums.values(Operation)) |op| try checkPairs(T, op);
    }
}

fn checkPairs(comptime T: type, comptime op: Operation) !void {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const Abi = @Int(@typeInfo(T).int.signedness, @sizeOf(T) * 8);
    const Raw = @Int(.unsigned, @bitSizeOf(Abi));
    try s.begin(comptime std.fmt.comptimePrint(
        \\export fn f(a: {0s}, b: {0s}, flag: u8) {0s} {{
        \\    const x: {2s} = @intCast(a);
        \\    const y: {2s} = @intCast(b);
        \\    const p = @{1s}WithOverflow(x, y);
        \\    if (flag != 0) return p[1];
        \\    return p[0];
        \\}}
        \\export fn start() {0s} {{ return f(0,0,0); }}
    , .{ @typeName(Abi), @tagName(op), @typeName(T) }), "start");
    var arena = std.heap.ArenaAllocator.init(heap.allocator());
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    const replay = try job.input.prepareReplay();
    const page = if (tests.native) try mapLeaf(job) else null;
    defer if (tests.native) std.posix.munmap(page);
    const U = @Int(.unsigned, @bitSizeOf(T));
    const max = std.math.maxInt(U);
    const edges = switch (U) {
        u1 => [_]U{ 0, 1 },
        u2 => [_]U{ 0, 1, 2, 3 },
        else => [_]U{ 0, 1, 2, 3, max / 2 - 1, max / 2, max / 2 + 1, max / 2 + 2, max - 1, max },
    };
    for (edges) |a| for (edges) |b| {
        const x: T = @bitCast(a);
        const y: T = @bitCast(b);
        const exact: i129 = switch (op) {
            .add => @as(i129, x) + y,
            .sub => @as(i129, x) - y,
            .mul => @as(i129, x) * y,
        };
        const native = switch (op) {
            .add => @addWithOverflow(x, y),
            .sub => @subWithOverflow(x, y),
            .mul => @mulWithOverflow(x, y),
        };
        const low: U = @truncate(@as(u129, @bitCast(exact)));
        const flag: U = @intFromBool(exact < std.math.minInt(T) or exact > std.math.maxInt(T));
        try testing.expectEqual(low, @as(U, @bitCast(native[0])));
        try testing.expectEqual(flag, native[1]);
        const wrapped: T = @bitCast(low);
        for ([_]Raw{ @bitCast(@as(Abi, wrapped)), flag }, 0..) |expected, field| {
            const left: Raw = @bitCast(@as(Abi, x));
            const right: Raw = @bitCast(@as(Abi, y));
            try testing.expectEqual(expected, try replay.execute(&.{ left, right, field }, &.{}, scratch, 6));
            if (tests.native) {
                const run: *const fn (Abi, Abi, u8) callconv(.c) Abi = @ptrCast(page.ptr);
                const actual: Raw = @bitCast(run(x, y, @intCast(field)));
                try testing.expectEqual(expected, actual);
            }
        }
    };
}

test "overflow observations share a single ordered pair of calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn id(x: u8) u8 { return x; }
        \\export fn start() u8 {
        \\    const pair = @subWithOverflow(id(1), id(2));
        \\    const extra = @mulWithOverflow(@as(u3, @intCast(id(3))), @as(u3, @intCast(id(4))));
        \\    const alias = pair;
        \\    const borrow: u1 = alias[1];
        \\    return pair[0] +% extra[0] +% borrow +% pair[1] +% extra[1];
        \\}
    , "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    var scratch: [32]u64 = undefined;
    try testing.expectEqual(6, try job.input.execute(&.{}, &.{
        .{ .arguments = &.{1}, .result = 1 },
        .{ .arguments = &.{2}, .result = 2 },
        .{ .arguments = &.{3}, .result = 3 },
        .{ .arguments = &.{4}, .result = 4 },
    }, &scratch, 3));
    try testing.expect(try s.accept(try job.run()));
    try s.generate();
    const image = try s.finish();
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 6 });
}

test "mutable overflow fields retain independent wrapped and flag values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn mask(x: u8) u8 {
        \\    var pair = @addWithOverflow(x, 15);
        \\    if (pair[1] != 0) pair[0] &= 0xf8;
        \\    pair[1] ^= 1;
        \\    return pair[0] + pair[1];
        \\}
        \\export fn start() u8 { return mask(252) + mask(18); }
    , "start", 42);
}

test "destructured addition returns the largest usize and errors one past it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn checked(a: usize, b: usize) error{Full}!usize {
        \\    const n, const carry = @addWithOverflow(a, b);
        \\    if (carry != 0) return error.Full;
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    const n = checked(18446744073709551608, 7) catch return 1;
        \\    if (n != 18446744073709551615) return 2;
        \\    _ = checked(n, 1) catch return 42;
        \\    return 3;
        \\}
    , "start", 42);
}

test "direct overflow projections, coercions, folded results and invalid indices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn check(x: i16, y: u8) u8 {
        \\    if (@addWithOverflow(x, y)[0] != -32768) return 0;
        \\    if (@addWithOverflow(x, 1)[1] != 1) return 2;
        \\    if (@subWithOverflow(y, 2)[1] == 0) return 3;
        \\    if (@mulWithOverflow(-1, x)[1] != 0) return 4;
        \\    const a = @mulWithOverflow(@as(i64, -9223372036854775808), -1);
        \\    if (a[0] != -9223372036854775808 or a[1] != 1) return 5;
        \\    const b = @addWithOverflow(@as(u1, 1), 1);
        \\    if (b[0] != 0 or b[1] != 1) return 6;
        \\    const c = @mulWithOverflow(@as(u7, 64), 4);
        \\    if (@clz(c[0]) != 7 or c[1] != 1) return 7;
        \\    return @addWithOverflow(@as(u64, 18446744073709551615), 1)[1];
        \\}
        \\export fn start() u8 { return check(32767, 1) + 41; }
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    try testing.expectError(error.IndexOutOfBounds, s.compile("export fn start() u8 { return @addWithOverflow(@as(u8, 1), 2)[2]; }", "start"));
    try testing.expectError(error.TypeMismatch, s.compile("export fn start() u8 { return @subWithOverflow(1, 2)[0]; }", "start"));
    try testing.expectError(error.UnsupportedExpression, s.compile("export fn start() u8 { return @shlWithOverflow(@as(u8, 128), 1)[1]; }", "start"));
    try testing.expectError(error.UnsupportedExpression, s.compile("fn f(i: usize) u8 { return @mulWithOverflow(@as(u8, 2), 3)[i]; } export fn start() u8 { return f(1); }", "start"));
}
