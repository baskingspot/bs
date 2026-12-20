const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const testing = std.testing;

const mapLeaf = @import("numeric_tests.zig").mapLeaf;
const Session = @import("Session.zig");
const tests = @import("tests.zig");

const Operation = enum { add, sub, mul };

test "inline overflow tuple keeps its computed flag type and independent fields" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn ChangeScalar(comptime T: type, comptime U: type) type {
        \\    return switch (@typeInfo(T)) {
        \\        else => U,
        \\        .vector => |v| @Vector(v.len, U),
        \\    };
        \\}
        \\inline fn add(comptime T: type, x: T, y: T) struct { T, ChangeScalar(T, u1) } {
        \\    return @addWithOverflow(x, y);
        \\}
        \\noinline fn lanes(a: anytype, b: @TypeOf(a)) u8 {
        \\    if (a[0][0] != 17 or a[0][1] != 1) return 4;
        \\    if (a[1][0] != 0 or a[1][1] != 1) return 5;
        \\    if (b[0][0] != 2 or b[0][1] != 21) return 6;
        \\    if (b[1][0] != 1 or b[1][1] != 0) return 7;
        \\    return 0;
        \\}
        \\fn check(x: u8) u8 {
        \\    const a = comptime add(u8, 250, 13);
        \\    if (a[0] != 7 or a[1] != 1) return 1;
        \\    const b = add(u8, x, 13);
        \\    if (b[0] != 7 or b[1] != 1) return 2;
        \\    const c = add(u8, x, 4);
        \\    if (c[0] != 254 or c[1] != 0) return 3;
        \\    const V = @Vector(2, u8);
        \\    const d = comptime add(V, .{ 15, 251 }, .{ 2, 6 });
        \\    return lanes(d, add(V, .{ x, 14 }, .{ 8, 7 }));
        \\}
        \\export fn start() u8 { return check(250); }
    , "start", 0);
}

test "vector overflow returns wrapped lanes and independent u1 flags" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ "add", "u8", "250, 250, 250, 250", "0, 5, 6, 10", "250, 255, 0, 4", "0, 0, 1, 1" },
        .{ "add", "i8", "-125, -125, 125, 125", "-3, -4, 2, 3", "-128, 127, 127, -128", "0, 1, 0, 1" },
        .{ "add", "u1", "0, 0, 1, 1", "0, 1, 0, 1", "0, 1, 1, 0", "0, 0, 0, 1" },
        .{ "add", "u0", "0, 0, 0, 0", "0, 0, 0, 0", "0, 0, 0, 0", "0, 0, 0, 0" },
        .{ "sub", "u8", "5, 5, 0, 255", "5, 6, 255, 1", "0, 255, 1, 254", "0, 1, 1, 0" },
        .{ "sub", "i8", "-120, -120, 120, 120", "8, 9, -7, -8", "-128, 127, 127, -128", "0, 1, 0, 1" },
        .{ "mul", "u8", "10, 10, 10, 10", "25, 26, 0, 30", "250, 4, 0, 44", "0, 1, 0, 1" },
        .{ "mul", "i8", "-128, -64, 64, 63", "-1, 2, 2, 2", "-128, -128, -128, 126", "1, 0, 1, 0" },
        .{ "shl", "u8", "0, 1, 8, 255", "7, 7, 5, 1", "0, 128, 0, 254", "0, 0, 1, 1" },
        .{ "shl", "i8", "-1, -65, 1, 63", "7, 1, 7, 0", "-128, 126, -128, 63", "0, 1, 1, 0" },
    }) |case| {
        const rhs = if (comptime std.mem.eql(u8, case[0], "shl")) "u3" else case[1];
        try tests.checkSource(&s, "export fn main() u8 {" ++
            "var a = @Vector(4, " ++ case[1] ++ "){" ++ case[2] ++ "};" ++
            "var b = @Vector(4, " ++ rhs ++ "){" ++ case[3] ++ "};" ++
            "_ = &a; _ = &b;" ++
            "const p = @" ++ case[0] ++ "WithOverflow(a, b);" ++
            "if (@reduce(.Or, p[0] != @Vector(4, " ++ case[1] ++ "){" ++ case[4] ++ "})) return 1;" ++
            "if (@reduce(.Or, p[1] != @Vector(4, u1){" ++ case[5] ++ "})) return 2;" ++
            "return 0;}", "main", 0);
    }
}

test "multiword carry, borrow and signed saturation agree with exact arithmetic" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (.{ u129, i129, u192, i192, u200, i200 }) |T| {
        const min = std.math.minInt(T);
        const max = std.math.maxInt(T);
        const boundary = 1 << 128;
        const pairs = .{
            .{ max, 1 },          .{ min, 1 },                      .{ max, max },                                   .{ min, min }, .{ 0, min },
            .{ boundary - 1, 1 }, .{ max, if (min < 0) -1 else 0 },
            // A low carry can cancel signed overflow of the upper word.
            .{ min + 1, if (min < 0) -1 else boundary - 1 },
        };
        inline for (.{ true, false }) |add| {
            const source = comptime blk: {
                var text: []const u8 = std.fmt.comptimePrint(
                    \\fn check(comptime T: type, a: T, b: T, wrapped: T, limit: T, original: T) u8 {{
                    \\    const p = @{0s}WithOverflow(a, b);
                    \\    if (p[0] != wrapped) return 2;
                    \\    var x = a;
                    \\    x {1s}|= b;
                    \\    if (x != limit) return 3;
                    \\    if (a != original) return 4;
                    \\    return p[1];
                    \\}}
                    \\export fn start() u8 {{
                , .{ if (add) "add" else "sub", if (add) "+" else "-" });
                for (pairs, 1..) |pair, index| {
                    const a, const b = pair;
                    const exact = if (add) a + b else a - b;
                    const wrapped = @mod(exact - min, max - min + 1) + min;
                    const limit = @max(min, @min(max, exact));
                    text = text ++ std.fmt.comptimePrint("\n    if (check({0s}, {1d}, {2d}, {3d}, {4d}, {1d}) != {5d}) return {6d};", .{
                        @typeName(T), a, b, wrapped, limit, @intFromBool(exact != wrapped), index,
                    });
                }
                break :blk text ++ "\n    return 0;\n}";
            };
            errdefer print("{s}\n", .{source});
            try tests.checkSource(&s, source, "start", 0);
        }
    }
}

test "multiword product pairs distinguish exact signed minima from wrapped minima" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn assert(ok: bool) void { if (!ok) unreachable; }
        \\fn check(comptime T: type, a: T, b: T, expected: T) u8 {
        \\    const p = @mulWithOverflow(a, b);
        \\    if (p[0] != expected) return 2;
        \\    return p[1];
        \\}
        \\export fn start() u8 {
        \\    const min: i140 = -1 << 139;
        \\    const p = @mulWithOverflow(min, -1);
        \\    comptime assert(p[0] == min);
        \\    comptime assert(p[1] == 1);
        \\    if (check(i140, -1 << 70, 1 << 69, min) != 0) return 1;
        \\    if (check(i140, min, -1, min) != 1) return 2;
        \\    if (check(i140, min, 2, 0) != 1) return 3;
        \\    if (check(u200, 1 << 100, 1 << 100, 0) != 1) return 4;
        \\    if (check(u200, 1 << 100, 1 << 99, 1 << 199) != 0) return 5;
        \\    if (check(i256, -1 << 128, -1 << 127, -1 << 255) != 1) return 6;
        \\    return 0;
        \\}
    , "start", 0);
}

test "overflow pairs match Zig across the word and sign boundaries" {
    inline for (.{ u4, i9, u64, i64, u65, i65, u97, i97, u128, i128 }) |T| {
        if (@bitSizeOf(T) > 64) {
            try checkOverflow(T, .add);
            try checkOverflow(T, .sub);
            try checkOverflow(T, .mul);
        }
        try checkOverflow(T, .shl);
    }
}

fn checkOverflow(comptime T: type, comptime op: enum { add, sub, mul, shl }) !void {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const B = if (op == .shl) std.math.Log2Int(T) else T;
    try s.begin(comptime std.fmt.comptimePrint(
        \\fn check(a: {0s}, b: {1s}, expected: {0s}) u8 {{
        \\    const p = @{2s}WithOverflow(a, b);
        \\    if (p[0] != expected) return 2;
        \\    return p[1];
        \\}}
        \\export fn start() u8 {{ return check(0, 0, 0); }}
    , .{ @typeName(T), @typeName(B), @tagName(op) }), "start");
    var arena = std.heap.ArenaAllocator.init(s.gpa);
    defer arena.deinit();
    const job = while (try s.next(arena.allocator())) |job| {
        if (job.input.values[0].kind == .parameter) break job;
    } else return error.MissingSpecialization;
    const replay = try job.input.prepareReplay();
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    const page = if (tests.native) try mapLeaf(job) else null;
    defer if (tests.native) std.posix.munmap(page);
    const min = std.math.minInt(T);
    const max = std.math.maxInt(T);
    const bits = @bitSizeOf(T);
    const left = [_]T{ min, min + 1, 0, 1, 2, 3, 5, 7, max - 2, max - 1, max } ++ [_]T{
        if (min < 0) -1 else max / 2,
        if (min < 0) -3 else max / 2 + 1,
        if (bits > 64) 1 << 63 else if (min < 0) -65 else 4,
    };
    const right = if (op == .shl) [_]B{ 0, 1, 2, bits - 1, @min(bits - 1, 61), @min(bits - 1, 64) } else left;
    const answers = comptime blk: {
        var table: [left.len][right.len]struct { T, u1 } = undefined;
        for (left, &table) |x, *row| for (right, row) |y, *cell| {
            const a: comptime_int = x;
            const b: comptime_int = y;
            const exact = switch (op) {
                .add => a + b,
                .sub => a - b,
                .mul => a * b,
                .shl => a << b,
            };
            cell.* = .{ @mod(exact - min, max - min + 1) + min, @intFromBool(exact < min or exact > max) };
        };
        break :blk table;
    };
    for (left, &answers) |a, *row| for (right, row) |b, expected| {
        const X = @Int(@typeInfo(T).int.signedness, @sizeOf(T) * 8);
        const Raw = @Int(.unsigned, @bitSizeOf(X));
        const x: Raw = @bitCast(@as(X, a));
        const z: Raw = @bitCast(@as(X, expected[0]));
        const args = if (bits <= 64) [_]u64{ x, b, z } else if (op == .shl)
            [_]u64{ @truncate(x), @truncate(x >> 64), b, @truncate(z), @truncate(z >> 64) }
        else
            @as([6]u64, @bitCast([_]X{ a, b, expected[0] }));
        errdefer print("{s} {s}: {d}, {d}\n", .{ @typeName(T), @tagName(op), a, b });
        try testing.expectEqual(expected[1], try replay.execute(&args, &.{}, scratch, 16));
        if (tests.native) {
            const Run = switch (args.len) {
                3 => *const fn (u64, u64, u64) callconv(.c) u8,
                5 => *const fn (u64, u64, u64, u64, u64) callconv(.c) u8,
                6 => *const fn (u64, u64, u64, u64, u64, u64) callconv(.c) u8,
                else => unreachable,
            };
            const run: Run = @ptrCast(page.ptr);
            const actual = switch (args.len) {
                3 => run(args[0], args[1], args[2]),
                5 => run(args[0], args[1], args[2], args[3], args[4]),
                6 => run(args[0], args[1], args[2], args[3], args[4], args[5]),
                else => unreachable,
            };
            try testing.expectEqual(expected[1], actual);
        }
    };
}

test "overflow tuple assignment reads the old flag before replacing both lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn next(n: u64, extra: u1) struct { u64, u1 } {
        \\    return .{ n + extra, 1 - extra };
        \\}
        \\fn check(x: u64) u8 {
        \\    var p = @subWithOverflow(x, 2);
        \\    const saved = p[0];
        \\    p = next(10, p[1]);
        \\    if (p[0] != 11 or p[1] != 0) return 1;
        \\    p = next(23, p[1]);
        \\    if (p[0] != 23 or p[1] != 1) return 2;
        \\    return if (saved == 0xffffffffffffffff) 42 else 3;
        \\}
        \\export fn start() u8 { return check(1); }
    , "start", 42);
    try testing.expectError(error.NarrowingReturn, s.compile(
        \\fn next(n: u64, extra: u1) struct { u64, u8 } {
        \\    return .{ n + extra, 1 - extra };
        \\}
        \\fn check(x: u64) u8 {
        \\    var p = @subWithOverflow(x, 2);
        \\    p = next(10, p[1]);
        \\    return p[1];
        \\}
        \\export fn start() u8 { return check(1); }
    , "start"));
}

test "wide overflow fields can be destructured and updated independently" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(x: u65) u8 {
        \\    const n, const carry = @addWithOverflow(x, 2);
        \\    if (n != 1 or carry != 1) return 1;
        \\    var p = @shlWithOverflow(x, 1);
        \\    p[0] -%= 1;
        \\    if (p[1] != 1) return 2;
        \\    p[1] ^= 1;
        \\    if (p[0] != 36893488147419103229 or p[1] != 0) return 3;
        \\    p = @addWithOverflow(p[0], 4);
        \\    if (p[0] != 1 or p[1] != 1) return 4;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(36893488147419103231); }
    , "start", 42);
}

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
    try tests.checkSource(&s, "export fn start() u8 { return @shlWithOverflow(@as(u8, 128), 1)[1]; }", "start", 1);
    try testing.expectError(error.UnsupportedExpression, s.compile("fn f(i: usize) u8 { return @mulWithOverflow(@as(u8, 2), 3)[i]; } export fn start() u8 { return f(1); }", "start"));
}
