const std = @import("std");
const testing = std.testing;

const ir = @import("ir");
const memory = @import("memory");

const Session = @import("Session.zig");
const checkSource = @import("tests.zig").checkSource;
const execute = @import("tests.zig").execute;
const native = @import("tests.zig").native;
const prepareGraph = @import("tests.zig").prepareGraph;

test "imported masks follow enum shift counts through edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const masks =
        \\pub const mask = 1 << @backingInt(Bit.link);
        \\pub const high = @as(u8, 128) >> @backingInt(Bit.link);
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const flags = @import("flags.zig");
        \\export fn main() u8 { return flags.mask | flags.high; }
        },
        .{ .path = "flags.zig", .bytes = "pub const Bit = enum(u8) { a, b, link, _ };\n" ++ masks },
    };
    const checkFiles = @import("tests.zig").checkFiles;
    try checkFiles(&s, &files, "main", 36);
    files[1].bytes = "pub const Bit = enum(u8) { link = 7, _ };\n" ++ masks;
    try checkFiles(&s, &files, "main", 129);
    files[1].bytes = "pub const Bit = enum(u8) { link = 8, _ };\n" ++ masks;
    try testing.expectError(error.OutOfRange, s.compileFiles(&files, "main"));
    try testing.expectEqual(3, s.diagnostic.?.reason.out_of_range.bits);
    files[1].bytes = "pub const Bit = enum(i8) { link = -1, _ };\n" ++ masks;
    try testing.expectError(error.OutOfRange, s.compileFiles(&files, "main"));
    try testing.expectEqualStrings("-1", s.diagnostic.?.reason.negative_shift);
    files[1].bytes = "pub const Bit = enum(u8) { link = 3, _ };\n" ++ masks;
    try checkFiles(&s, &files, "main", 24);
}

test "invalid shift amounts point at the count before folding" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const limit = "this implementation only supports comptime shift amounts of up to 2^64 - 1 bits";
    for ([_]struct { [:0]const u8, []const u8, []const u8 }{
        .{ "1 >> -3", "-3", "shift by negative amount '-3'" },
        .{ "@as(u8, 1) <<| -2", "-2", "shift by negative amount '-2'" },
        .{ "comptime 0 <<| (1 << @bitSizeOf(usize))", "(1", limit },
        .{ "1 >> (1 << 150)", "(1", limit },
        .{ "@shlExact(@as(i13, 1), 13)", "13)", "shift amount '13' is too large for operand type 'i13'" },
        .{ "@as(u24, 1) >> 31", "31", "shift amount '31' is too large for operand type 'u24'" },
        .{ "@as(u24, 1) >> 32", "32", "type 'u5' cannot represent integer value '32'" },
    }) |case| {
        const source = try testing.allocator.printSentinel("export fn start() u8 {{ _ = {s}; return 0; }}", .{case[0]}, 0);
        defer testing.allocator.free(source);
        try testing.expectError(error.OutOfRange, s.begin(source, "start"));
        const d = s.diagnostic.?;
        var text: std.Io.Writer.Allocating = .init(testing.allocator);
        defer text.deinit();
        try d.writeMessage(&text.writer);
        try testing.expectEqualStrings(case[2], std.mem.trimEnd(u8, text.written(), "\n"));
        try testing.expectEqual(std.mem.find(u8, source, case[1]).?, d.span.main);
    }
    try checkSource(&s, "export fn start() u8 { return (comptime 21 <<| 1) + (1 >> 18446744073709551615); }", "start", 42);
}

test "shift validation survives file constants, vector lanes and edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const tail = "; export fn start() u8 { return answer; }";
    try testing.expectError(error.OutOfRange, s.begin("const answer = @as(u8, 1) << 8" ++ tail, "start"));
    try testing.expectEqual(3, s.diagnostic.?.reason.out_of_range.bits);
    try testing.expectError(error.OutOfRange, s.begin("const answer = 0 <<| (1 << 150)" ++ tail, "start"));
    try testing.expect(s.diagnostic.?.reason == .unsupported_shift);
    try testing.expectError(error.OutOfRange, s.begin(
        \\export fn start() u8 {
        \\    _ = @Vector(2, i16){ 1, 2 } <<| @Vector(2, i8){ 0, -4 };
        \\    return 0;
        \\}
    , "start"));
    try testing.expectEqualStrings("-4", s.diagnostic.?.reason.negative_shift);
    try testing.expectEqualStrings("when computing vector element at index '1'", s.diagnostic.?.notes[0].message);
    try checkSource(&s, "const answer = (@as(u8, 1) <<| (1 << 150)) - 213" ++ tail, "start", 42);
}

test "conditional vector shift counts reduce each lane before checking the count" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn probe(x: @Vector(2, i5), n: @Vector(2, u3)) u8 {
        \\    const left = x << if (comptime @as(?u3, 5)) |b| n % @as(@Vector(2, u3), @splat(b)) else n;
        \\    const right = x >> if (comptime @as(?u3, 5)) |b| n % @as(@Vector(2, u3), @splat(b)) else n;
        \\    return if (left[0] == -16 and left[1] == 4 and right[0] == -1 and right[1] == 0) 42 else 1;
        \\}
        \\export fn start() u8 { return probe(.{ -3, 1 }, .{ 4, 7 }); }
    , "start", 42);
}

test "inferred wide conditional evaluates the shift only in its selected arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\fn probe(m: u128, bits: u7, explicit: bool) u8 {
        \\    if (m != if (explicit) @as(u128, 1) << (bits - 1) else 0) return 1;
        \\    const v = if (explicit) 0 else m;
        \\    return if (v == 0) 42 else 2;
        \\}
        \\export fn start() u8 { return probe(
    ;
    try checkSource(&s, head ++ "0, 0, false); }", "start", 42);
    try checkSource(&s, head ++ "0, 0, true); }", "start", error.Overflow);
    try checkSource(&s, head ++ "0x40000000000000000000000000000000, 127, true); }", "start", 42);
    try checkSource(&s, head ++ "0x40000000000000000000000000000001, 127, true); }", "start", 1);
}

test "enum selects which exact vector shift checks lost bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn probe(x: @Vector(2, i24), n: @Vector(2, u5), dir: enum { Left, Right }) u8 {
        \\    const v = if (dir == .Left) @shlExact(x, n) else @shrExact(x, n);
        \\    return if (v[0] == -6 and v[1] == 12) 42 else 1;
        \\}
        \\export fn start() u8 { return probe(
    ;
    try checkSource(&s, prefix ++ ".{ -3, 3 }, .{ 1, 2 }, .Left); }", "start", 42);
    try checkSource(&s, prefix ++ ".{ -12, 12 << 19 }, .{ 1, 19 }, .Right); }", "start", 42);
    try checkSource(&s, prefix ++ ".{ -3, 1 << 21 }, .{ 1, 2 }, .Left); }", "start", error.Overflow);
    try checkSource(&s, prefix ++ ".{ -12, 49 }, .{ 1, 2 }, .Right); }", "start", error.Overflow);
}

test "vector shifts check the count and lost bits in every lane" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Scalar(comptime T: type) type {
        \\    return switch (@typeInfo(T)) { .vector => |v| v.child, else => T };
        \\}
        \\fn broadcast(comptime T: type, x: Scalar(T)) T {
        \\    return switch (@typeInfo(T)) { .vector => @splat(x), else => x };
        \\}
        \\fn probe(x: @Vector(2, i5), n: @Vector(2, u3)) u8 {
        \\    const v = @shlExact(x, n);
        \\    const result = v >> broadcast(@Vector(2, u3), 1);
        \\    if (result[0] != -3 or result[1] != 6) return 1;
        \\    return 42;
        \\}
        \\export fn start() u8 { return probe(.{ -3, 3 }, .{ 1,
    ;
    try checkSource(&s, prefix ++ "2 }); }", "start", 42);
    try checkSource(&s, prefix ++ "3 }); }", "start", error.Overflow);
    try checkSource(&s, prefix ++ "5 }); }", "start", error.OutOfBounds);
}

test "wide signed lanes shift across words with independently truncated counts" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\inline fn shift(comptime T: type, a: T, b: T) T {
        \\    const raw: @Vector(2, u137) = @bitCast(b);
        \\    const n: @Vector(2, u8) = @truncate(raw);
        \\    return @shlExact(a, n);
        \\}
        \\fn check(comptime T: type, comptime a: T, comptime b: T, x: T, y: T) u8 {
        \\    const folded = comptime shift(T, a, b);
        \\    if (folded[0] != -3 << 129 or folded[1] != 5 << 64) return 1;
        \\    const v = shift(T, x, y);
        \\    if (v[0] != -3 << 129 or v[1] != 5 << 64) return 2;
        \\    return 42;
        \\}
        \\fn known(comptime T: type, comptime a: T, comptime b: T) u8 { return check(T, a, b, a, b); }
        \\export fn start() u8 { return known(@Vector(2, i137), .{ -3, 5 }, .{ -127, 320 }); }
    , "start");
    defer s.gpa.free(image);
    if (native) try execute(image, .{ .exited = 42 });
}

test "saturating vector shifts preserve high count words and the original sign per lane" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn probe(comptime T: type, x: T, n: T) u8 {
        \\    const v = x <<| @abs(n);
        \\    if (v[0] != -3 << 64 or v[1] != (1 << 136) - 1) return 1;
        \\    if (v[2] != -1 << 136 or v[3] != 0) return 2;
        \\    return 42;
        \\}
        \\fn known(comptime T: type, comptime x: T, comptime n: T) u8 {
        \\    if (comptime probe(T, x, n) != 42) return 3;
        \\    return probe(T, x, n);
        \\}
        \\export fn start() u8 { return known(@Vector(4, i137), .{ -3, 1, -1, 0 }, .{ -64, 136, -1 << 128, -1 << 136 }); }
    , "start");
    defer s.gpa.free(image);
    if (native) try execute(image, .{ .exited = 42 });
}

test "indirect saturating products and shifts clamp exact results at the declared width" {
    inline for (.{ u129, i129, u140, i140, u192, i192, u200, i200, u256, i256 }) |T| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try s.begin(comptime std.fmt.comptimePrint(
            \\fn probe(comptime T: type, x: T, y: T, n: u64, product: T, shifted: T) u8 {{
            \\    var a = x;
            \\    a *|= y;
            \\    if (a != product) return 1;
            \\    if (x <<| n != shifted) return 2;
            \\    return 0;
            \\}}
            \\export fn start() u8 {{ return probe({s}, 0, 0, 0, 0, 0); }}
        , .{@typeName(T)}), "start");
        var cells: [1024]memory.Cell = undefined;
        var constants = memory.Memory.init(&cells);
        const graph = try prepareGraph(&s, s.state.building.units.keys()[1], &constants);
        var frames: [2]ir.Frame = undefined;
        var scratch: [1024]u64 = undefined;
        const bits = @bitSizeOf(T);
        const U = @Int(.unsigned, bits);
        const min = std.math.minInt(T);
        const max = std.math.maxInt(T);
        const inputs = [_]T{ min, min + 1, min >> 1, 0, 1, 2, @bitCast(~@as(U, 0)), 1 << 64, max >> 1, (max >> 1) + 1, max };
        const counts = [_]u64{ 0, 1, 63, 64, 65, 128, bits - 2, bits - 1, bits, bits + 1, std.math.maxInt(u64) };
        for (inputs) |x| for (inputs, counts) |y, n| {
            // One extra bit beyond a full double-width unsigned product.
            const product = @as(i513, x) * y;
            const shifted = @as(i513, x) << @intCast(@min(n, bits));
            var mem = constants;
            var args: [5]u64 = .{ undefined, undefined, n, undefined, undefined };
            for ([_]T{ x, y, @intCast(std.math.clamp(product, min, max)), @intCast(std.math.clamp(shifted, min, max)) }, [_]usize{ 0, 1, 3, 4 }) |v, i| {
                var bytes: [@divCeil(bits, 64) * 8]u8 = @splat(0);
                std.mem.writePackedInt(U, &bytes, 0, @bitCast(v), .little);
                args[i] = try mem.input(&bytes, 8);
            }
            try testing.expectEqual(@as(u64, 0), try graph.execute(&args, &frames, &scratch, .{ .blocks = 32 }, &mem));
        };
    }
}

test "saturating shifts keep high count words and fold full-width shifts" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try checkSource(&s,
        \\fn assert(ok: bool) void { if (!ok) unreachable; }
        \\fn check(x: i192, n: u200) bool { return x <<| n == -1 << 191; }
        \\export fn start() u8 {
        \\    comptime assert(@as(i192, -1) <<| 192 == -1 << 191);
        \\    comptime assert(@as(u140, 1) <<| 140 == (1 << 140) - 1);
        \\    comptime assert(@as(i140, -3) <<| 65 == -3 << 65);
        \\    var n: u200 = undefined;
        \\    n = 1 << 160;
        \\    if (!check(-1, n)) return 1;
        \\    if (@as(u8, 1) <<| n != 255) return 2;
        \\    return 0;
        \\}
    , "start", 0);
}

test "indirect shifts match Zig at every legal count and clear sign padding" {
    inline for (.{ u129, i129, u140, i140, u256, i256, i301 }) |T| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        const source = comptime std.fmt.comptimePrint(
            \\fn probe(comptime T: type, x: T, n: {s}, l: T, r: T) u8 {{
            \\    const p = @shlWithOverflow(x, n);
            \\    if (x << n != l or x >> n != r or p[0] != l) return 2;
            \\    return p[1];
            \\}}
            \\export fn start() u8 {{ return probe({s}, 0, 0, 0, 0); }}
        , .{ @typeName(std.math.Log2Int(T)), @typeName(T) });
        try s.begin(source, "start");
        const units = s.state.building.units.keys();
        try testing.expectEqual(2, units.len);
        var cells: [1024]memory.Cell = undefined;
        var constants = memory.Memory.init(&cells);
        const graph = try prepareGraph(&s, units[1], &constants);
        var frames: [2]ir.Frame = undefined;
        var scratch: [1024]u64 = undefined;
        const U = @Int(.unsigned, @bitSizeOf(T));
        const Storage = @Int(.unsigned, std.mem.alignForward(usize, @bitSizeOf(T), 64));
        const high: U = 1 << (@bitSizeOf(T) - 1);
        if (!std.math.isPowerOfTwo(@bitSizeOf(T))) {
            var mem = constants;
            try testing.expectError(error.OutOfBounds, graph.execute(&.{ 0, @bitSizeOf(T), 0, 0 }, &frames, &scratch, .{ .blocks = 16 }, &mem));
        }
        for ([_]U{ 0, 1, high, high - 1, ~@as(U, 4), high | (1 << 77) | 0xfedcba9876543210 }) |raw| {
            const x: T = @bitCast(raw);
            for (0..@bitSizeOf(T)) |count| {
                const n: std.math.Log2Int(T) = @intCast(count);
                var mem = constants;
                var args: [4]u64 = .{ undefined, count, undefined, undefined };
                for ([_]T{ x, x << n, x >> n }, [_]usize{ 0, 2, 3 }) |v, i| {
                    var bytes: [@bitSizeOf(Storage) / 8]u8 = undefined;
                    std.mem.writeInt(Storage, &bytes, @as(U, @bitCast(v)), .little);
                    args[i] = try mem.input(&bytes, 8);
                }
                const min: T = std.math.minInt(T);
                const max: T = std.math.maxInt(T);
                const overflow = x < min >> n or x > max >> n;
                try testing.expectEqual(@as(u64, @intFromBool(overflow)), try graph.execute(&args, &frames, &scratch, .{ .blocks = 16 }, &mem));
            }
        }
    }
}

test "exact shifts keep the declared width and reject discarded bits" {
    const check = @import("tests.zig").checkSource;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn pair(x: i97, n: u7, expected: i97) bool {
        \\    return @shrExact(x, n) == expected and @shlExact(expected, n) == x;
        \\}
        \\fn f(x: i140, n: u8) u8 {
        \\    const p = @shlWithOverflow(x, n);
        \\    if (p[1] != 0 or p[0] != -3 << 131) return 1;
        \\    if (@shrExact(@shlExact(x, n), n) != x) return 2;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    if (@shlExact(1, 1) != 2 or @shrExact(-12, 2) != -3) return 3;
        \\    if (!pair(-5 << 67, 67, -5) or !pair(7 << 62, 62, 7)) return 4;
        \\    if (@shrExact(@as(i140, -3 << 131), 131) != -3) return 5;
        \\    if (@shlExact(@as(u0, 0), 0) != 0) return 6;
        \\    return f(-3, 131);
        \\}
    , "start");
    defer s.gpa.free(image);
    if (native) try execute(image, .{ .exited = 42 });
    try testing.expectError(error.Overflow, s.begin("export fn start() u8 { return @intFromBool(@shrExact(-3, 1) == -2); }", "start"));
    try testing.expectError(error.Overflow, s.begin("export fn start() u8 { return @intFromBool(@shlExact(@as(i140, 1), 139) == 0); }", "start"));
    inline for (.{ "u5", "i97", "i140" }, .{ "u3", "u7", "u8" }, .{ "4", "96", "139" }) |ty, count, n| {
        const prefix = "fn f(x: " ++ ty ++ ", n: " ++ count ++ ") u8 { return @intFromBool(";
        const call = "(x, n) == 0); } export fn start() u8 { return f(3, " ++ n ++ "); }";
        try check(&s, prefix ++ "@shlExact" ++ call, "start", error.Overflow);
        try check(&s, prefix ++ "@shrExact" ++ call, "start", error.Overflow);
    }
}

test "root constants complement and shift at the declared integer width" {
    const check = @import("tests.zig").checkSource;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try check(&s,
        \\const pad: usize = 63;
        \\const last = ~@as(u64, 0) >> pad;
        \\const narrow = ~@as(u5, 4) >> 1;
        \\const signed = ~@as(i5, 4) >> 1;
        \\const zero = ~@as(u0, 0) >> 0;
        \\export fn main() u32 {
        \\    if (last != 1) return 1;
        \\    if (narrow != 13) return 2;
        \\    if (signed != -3) return 3;
        \\    if (zero != 0) return 4;
        \\    return 0;
        \\}
    , "main", 0);
    try testing.expectError(error.OutOfRange, s.compile("const x = @as(u5, 1) >> 5; export fn main() u32 { return x; }", "main"));
}

test "a labeled switch binds the shift count only on the break path" {
    const check = @import("tests.zig").checkSource;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try check(&s,
        \\fn shift(x: u5, n: usize, left: bool) u5 {
        \\    const count = valid: switch (@typeInfo(u5)) {
        \\        .int => |info| {
        \\            if (n < info.bits) break :valid @as(u3, @intCast(n));
        \\            if (info.signedness == .unsigned) return 0;
        \\            return x >> (info.bits - 1);
        \\        },
        \\        else => unreachable,
        \\    };
        \\    return if (left) x << count else x >> count;
        \\}
        \\fn rotate(x: u5, n: usize) u5 {
        \\    const r = @mod(n, 5);
        \\    return shift(x, r, true) | shift(x, 5 - r, false);
        \\}
        \\export fn start() u8 {
        \\    if (rotate(19, 4294967297) != 14 or rotate(19, 0) != 19) return 1;
        \\    if (shift(19, 256, true) != 0) return 2;
        \\    if (comptime rotate(19, 5) != 19) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "wide shifts carry across words, discard padding and check before narrowing" {
    const check = @import("tests.zig").checkSource;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn f(n: u7) u64 {
        \\    const x = @as(u65, 3) << n;
        \\    return @truncate(x >> 64);
        \\}
        \\export fn start() u64 { return f(
    ;
    try check(&s, source ++ "63); }", "start", 1);
    try check(&s, source ++ "64); }", "start", 1);
    try check(&s, source ++ "65); }", "start", error.OutOfBounds);
    try check(&s,
        \\fn high(x: u64) u128 { return @as(u128, x) << 64; }
        \\fn masked(comptime T: type, comptime mask: T, x: u64) u64 {
        \\    return @truncate((high(x) & mask) >> 64);
        \\}
        \\export fn start() u64 { return masked(u128, 42 << 64, 63); }
    , "start", 42);
    try check(&s, "fn f(n: u7) u64 { return @intCast(@as(u65, 1) << n); } export fn start() u64 { return f(64); }", "start", error.OutOfRange);
    try testing.expectError(error.OutOfRange, s.begin("export fn start() u64 { return @truncate(@as(u65, 1) << 65); }", "start"));
    try check(&s, "export fn start() i64 { return @truncate((@as(i65, 1) << 64) >> 64); }", "start", std.math.maxInt(u64));
    try check(&s,
        \\export fn start() u8 {
        \\    if (@as(i129, 1) << 128 != -(1 << 128)) return 1;
        \\    if (@as(u140, 1 << 139) << 1 != 0) return 2;
        \\    if (@as(i256, -(1 << 200) - 1) >> 200 != -2) return 3;
        \\    if ((-1 << 139) >> 1 != -1 << 138) return 4;
        \\    return 0;
        \\}
    , "start", 0);
    try testing.expectError(error.OutOfRange, s.begin("export fn start() u8 { return @intFromBool(@as(i140, -1) >> 140 == -1); }", "start"));
}

test "signed shifts check logical counts and preserve sign padding in folded and runtime values" {
    const check = @import("tests.zig").checkSource;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn check(x: i12, n: u4, big: u64) u8 {
        \\    if (x << n != -2048 or @as(i12, 1) << 11 != -2048) return 1;
        \\    if (-x >> n != -1 or @as(i12, -2048) >> 11 != -1) return 2;
        \\    if (@shlExact(-x, n) != -2048 or @shrExact(x << n, n) != -1) return 3;
        \\    if (x <<| big != 2047 or -x <<| big != -2048) return 4;
        \\    if (@as(i12, -1) <<| 15 != -2048 or @as(i12, 1) <<| 12 != 2047) return 5;
        \\    return switch (x) { -2048...15 => 42, else => 6 };
        \\}
        \\export fn start() u8 { return check(1, 11, 4294967296); }
    ;
    try check(&s, source, "start", 42);
    const image = try s.compile(source, "start");
    defer s.gpa.free(image);
    if (native) try execute(image, .{ .exited = 42 });
    const prefix = "fn f(x: i12, n: u4) i64 { return ";
    const call = "; } export fn start() i64 { return f(1, ";
    try check(&s, prefix ++ "x >> n" ++ call ++ "12); }", "start", error.OutOfBounds);
    try check(&s, prefix ++ "@shlExact(x,n)" ++ call ++ "11); }", "start", error.Overflow);
    try check(&s, prefix ++ "@shrExact(x,n)" ++ call ++ "1); }", "start", error.Overflow);
    try testing.expectError(error.OutOfRange, s.begin("export fn start() i64 { return @as(i12, 1) << 12; }", "start"));
}

test "exact shifts preserve signed values and saturating shifts inspect the entire count" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn check(x: i8, y: u64, n: u3, big: u64) u8 {
        \\    if (@shlExact(x, n) != -128) return 1;
        \\    if (@shrExact(@shlExact(x, 7), n) != -1) return 2;
        \\    if (@shrExact(y, 63) != 1) return 3;
        \\    if (y <<| n != 18446744073709551615) return 4;
        \\    if (x <<| big != -128) return 5;
        \\    if (-x <<| 256 != 127) return 6;
        \\    var a = x;
        \\    a <<|= 2;
        \\    if (a != @as(i8, -1) <<| 2) return 7;
        \\    return if (@as(u64, 0) <<| big == 0) 42 else 8;
        \\}
        \\export fn start() u8 { return check(-1, 9223372036854775808, 7, 4294967296); }
    ;
    const image = try s.compile(source, "start");
    defer testing.allocator.free(image);
    if (native) try execute(image, .{ .exited = 42 });
}

test "exact shifts reject lost bits at folding and trap at runtime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "@shlExact", "@shrExact" }, .{ "64", "-3" }) |op, x| {
        try testing.expectError(error.Overflow, s.compile("export fn start() i8 { return " ++ op ++ "(@as(i8, " ++ x ++ "), 1); }", "start"));
        try testing.expectError(error.OutOfRange, s.compile("export fn start() i8 { return " ++ op ++ "(@as(i8, 0), 8); }", "start"));
        const source = "fn f(x: i8, n: u3) i8 { return " ++ op ++ "(x, n); } export fn start() i8 { return f(" ++ x ++ ", 1); }";
        const image = try s.compile(source, "start");
        defer testing.allocator.free(image);
        if (native) try execute(image, .{ .signal = .ILL });
    }
    try testing.expectError(error.OutOfRange, s.compile("export fn start() i8 { return @as(i8, 1) <<| -1; }", "start"));
    try testing.expectError(error.TypeMismatch, s.compile("fn f(n: i8) i8 { return @as(i8, 1) <<| n; } export fn start() i8 { return f(1); }", "start"));
}

test "checked signed counts and unsigned shifts preserve the left operand's range" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn mix(x: u8, n: i8) u8 {
        \\    return (x << @intCast(n)) | (x >> @intCast(7 - n));
        \\}
        \\export fn start() u8 { return mix(129,
    ;
    try s.begin(prefix ++ " 2); }", "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    const replay = try job.input.prepareReplay();
    for (0..256) |x| for (0..256) |n| {
        const result = replay.execute(&.{ x, n }, &.{}, scratch, 1);
        if (n < 8) {
            const expected = ((x << @intCast(n)) & 255) | (x >> @intCast(7 - n));
            try testing.expectEqual(expected, try result);
        } else try testing.expectError(error.OutOfRange, result);
    };
    try testing.expect(try s.accept(try job.run()));
    try s.generate();
    const image = try s.finish();
    defer testing.allocator.free(image);
    if (native) try execute(image, .{ .exited = 4 });
    inline for (.{ "-1", "8" }) |n| {
        const bad = try s.compile(prefix ++ n ++ "); }", "start");
        defer testing.allocator.free(bad);
        if (native) try execute(bad, .{ .signal = .ILL });
    }
}

test "signed fields survive slicing, indexed iteration and conditional updates" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Row = struct { delta: i8, bits: u8 };
        \\fn sum(rows: []const Row, first: usize) i16 {
        \\    const part = rows[first..];
        \\    var total: i16 = part[0].delta;
        \\    var mask: u8 = 1;
        \\    for (part, 0..) |row, i| {
        \\        if (row.delta < 0) total += row.delta;
        \\        if (i != 0) mask <<= 1;
        \\        total += row.bits >> @intCast(i);
        \\    }
        \\    return total + mask;
        \\}
        \\export fn start() u8 {
        \\    const rows = [_]Row{ .{ .delta = 9, .bits = 0 }, .{ .delta = -70, .bits = 1 }, .{ .delta = 3, .bits = 128 }, .{ .delta = -4, .bits = 12 } };
        \\    return if (sum(&rows, 1) == -72) 42 else 1;
        \\}
    ;
    const image = try s.compile(source, "start");
    defer testing.allocator.free(image);
    if (native) try execute(image, .{ .exited = 42 });
}

test "indices and counts need an explicit checked conversion from signed runtime values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "fn f(n: isize) u8 { const a = [_]i8{ -2, 3 }; return ";
    const suffix = "; } export fn start() u8 { return f(1); }";
    try testing.expectError(error.NarrowingReturn, s.compile(prefix ++ "@intCast(a[n])" ++ suffix, "start"));
    try testing.expectError(error.NarrowingReturn, s.compile(prefix ++ "@as(u8, @intCast(a[1])) << n" ++ suffix, "start"));
    try testing.expect(s.diagnostic.?.reason.narrowing.from.signed);
    try testing.expectEqual(3, s.diagnostic.?.reason.narrowing.to.bits);
    try testing.expectError(error.OutOfRange, s.compile("export fn start() u8 { return @as(u8, 1) >> -1; }", "start"));
    try testing.expectEqual(-1, s.diagnostic.?.reason.out_of_range.value);
    const image = try s.compile(prefix ++ "@as(u8, @intCast(a[@intCast(n)])) << @intCast(n)" ++ suffix, "start");
    defer testing.allocator.free(image);
    if (native) try execute(image, .{ .exited = 6 });
}

test "unsigned shifts use the left width for the count, truncation and result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ u8, u16, u32, u64 }, .{ u3, u4, u5, u6 }) |T, Count| {
        const bits = @bitSizeOf(T);
        const max = std.math.maxInt(T);
        const high = max / 2 + 1;
        const source = comptime std.fmt.comptimePrint(
            \\fn check(x: {0s}, n: {1s}) u8 {{
            \\    if (@as(u64, x << n) != {2d}) return 1;
            \\    if (x >> n != 1) return 2;
            \\    if ((x << 1) >> 1 != {3d}) return 3;
            \\    if (x >> {4d} != 1) return 4;
            \\    if (x << 0 != x) return 5;
            \\    if (@as({0s}, {5d}) << {4d} != {2d}) return 6;
            \\    var y = x;
            \\    y <<= n;
            \\    y >>= n;
            \\    return if (y == 1) 42 else 7;
            \\}}
            \\export fn start() u8 {{ return check({5d}, {4d}); }}
        , .{ @typeName(T), @typeName(Count), high, max / 2, bits - 1, max });
        const image = try s.compile(source, "start");
        defer testing.allocator.free(image);
        if (native) try execute(image, .{ .exited = 42 });
        const bad = comptime std.fmt.comptimePrint("export fn start() {s} {{ return @as({s}, 0) >> {d}; }}", .{ @typeName(T), @typeName(T), bits });
        try testing.expectError(error.OutOfRange, s.compile(bad, "start"));
        try testing.expectEqual(@bitSizeOf(Count), s.diagnostic.?.reason.out_of_range.bits);
    }
}

test "counts widen only when all runtime values fit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn small(x: u8, n: u3) u8 { return x << n; }
        \\fn pass(x: u8, n: u2) u8 { return small(x, n) >> n; }
        \\export fn start() u8 { const n: u4 = 2; return pass(234, n); }
    ;
    const image = try s.compile(source, "start");
    defer testing.allocator.free(image);
    if (native) try execute(image, .{ .exited = 42 });
    try testing.expectError(error.NarrowingReturn, s.compile("fn f(x: u8, n: u8) u8 { return x << n; } export fn start() u8 { return f(1, 1); }", "start"));
    try testing.expectError(error.NarrowingReturn, s.compile("export fn start() u8 { var n: u8 = 1; n += 1; return @as(u8, 9) >> n; }", "start"));
    try testing.expectError(error.NarrowingReturn, s.compile("fn f(x: u8, n: u4) u8 { return x >> n; } export fn start() u8 { return f(1, 1); }", "start"));
    try testing.expectError(error.UnsupportedSignature, s.compile("export fn start(x: u8, n: u3) u8 { return x >> n; }", "start"));
    try testing.expectError(error.UnsupportedExpression, s.compile("fn f(n: u3) u8 { return 1 << n; } export fn start() u8 { return f(1); }", "start"));
}

test "checked counts trap before hardware masking; explicit truncation keeps low bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "fn f(x: u32, n: u64) u32 { return (x << @intCast(n)) >> @truncate(n + 32); } export fn start() u32 { return f(3, ";
    for ([_][]const u8{ "31", "32", "256", "4294967296" }, 0..) |count, i| {
        const source = try testing.allocator.printSentinel("{s}{s}); }}", .{ prefix, count }, 0);
        defer testing.allocator.free(source);
        const image = try s.compile(source, "start");
        defer testing.allocator.free(image);
        if (native) try execute(image, if (i == 0) .{ .exited = 1 } else .{ .signal = .ILL });
    }
}
