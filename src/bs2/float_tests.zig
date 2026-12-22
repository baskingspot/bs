const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const Io = std.Io;
const testing = std.testing;

const ir = @import("ir");
const memory = @import("memory");

const numeric = @import("numeric_tests.zig");
const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "a float break after a failed inline try keeps its peer width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\noinline fn check(n: u8) anyerror!void { if (n == 33) return error.Bad; }
        \\inline fn compute(x: u8) anyerror!u8 {
        \\    const v: f64 = blk: {
        \\        if (x > 30) { try check(x); break :blk @as(f64, 40); }
        \\        break :blk @floatFromInt(x);
        \\    };
        \\    return @intFromFloat(v);
        \\}
        \\noinline fn run(x: u8) u8 { return compute(x) catch 12; }
        \\export fn start() u8 { return run(38) + run(33) + run(25); }
    , "start", 77);
}

test "optional float from a switch of bit casts" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn decode(tag: u8, v: u64) ?f64 {
        \\    return switch (tag) {
        \\        1 => @as(f64, @floatCast(@as(f16, @bitCast(@as(u16, @intCast(v)))))),
        \\        2 => @as(f64, @floatCast(@as(f32, @bitCast(@as(u32, @intCast(v)))))),
        \\        3 => @as(f64, @bitCast(v)),
        \\        else => unreachable,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (decode(1, 0x3e00).? != 1.5) return 1;
        \\    if (decode(2, 0xc0100000).? != -2.25) return 2;
        \\    if (decode(3, 0x4008000000000000).? != 3) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "mutable and const slice parameters preserve imported float aliases" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Float = @import("types.zig").Float;
        \\fn write(data: []Float) void { data[1] = 42.75; }
        \\fn read(data: []const Float) error{Empty}!Float { return data[1]; }
        \\export fn start() u8 {
        \\    var data = [_]f64{ 3, 9 };
        \\    write(&data);
        \\    return @intFromFloat(read(&data) catch return 0);
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "types.zig", .bytes = "pub const Float = f64;" },
    }, "start", 42);
}

test "slice fields resolve imported scalar aliases for empty and borrowed data" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Float = @import("types.zig").Float;
        \\const Options = struct { data: []const Float };
        \\fn read(opts: Options) u8 {
        \\    if (opts.data.len == 0) return 2;
        \\    return @intFromFloat(opts.data[1]);
        \\}
        \\export fn start() u8 {
        \\    const data = [_]f64{ 3, 40 };
        \\    return read(.{ .data = &.{} }) + read(.{ .data = &data });
        \\}
    ;
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "types.zig", .bytes = "pub const Float = f64;" },
    }, "start", 42);
}

test "inline destructuring coerces float rows before generic peer resolution" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const rows = .{ .{ -1.25, 3.5, -4.75 }, .{ 0.0, -7.75, 7.75 } };
        \\fn diff(x: anytype, y: anytype) @TypeOf(x, y) { return x - y; }
        \\export fn start() u8 {
        \\    inline for (rows) |row| {
        \\        const a: f128, const b: f128, const c: f128 = row;
        \\        if (diff(a, b) != c or diff(0.0, c) != -c) return 1;
        \\    }
        \\    return 42;
        \\}
    , "start", 42);
}

test "static float arrays evaluate generic calls in element order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Values = struct {
        \\    inline fn first(comptime T: type) T { return 1.25; }
        \\};
        \\const table = [_]f64{ Values.first(f64), 18446744073709551616, last() };
        \\fn read(x: f32) f32 {
        \\    if (x < table.len) return @floatCast(table[@as(u8, @intFromFloat(x))]);
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    if (read(0) != 1.25 or read(1) != 0x1p64 or read(3) != 0) return 0;
        \\    return @intFromFloat(read(2));
        \\}
    ;
    try tests.checkSource(&s, source ++ "\nfn last() f64 { return 42; }", "start", 42);
    try tests.checkSource(&s, source ++ "\nfn last() f64 { return 17; }", "start", 17);
}

test "intFromFloat gets the wide integer type from an optional return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn convert(comptime T: type, value: f64) ?T {
        \\    if (value == 0) return null;
        \\    return @intFromFloat(value);
        \\}
        \\export fn start() u8 {
        \\    if (convert(u65, 0) != null) return 1;
        \\    if (convert(u65, 0x1p64).? != 1 << 64) return 2;
        \\    if (convert(i66, -0x1p64).? != -(1 << 64)) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "floating compound assignment loads the selected record field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { x: f64, y: f64 };
        \\export fn start() u8 {
        \\    var pair = Pair{ .x = 3, .y = 2.25 };
        \\    pair.y *= 2;
        \\    return if (pair.x == 3 and pair.y == 4.5) 42 else 1;
        \\}
    , "start", 42);
}

test "floating compound assignment evaluates the subscript once" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn next(index: *usize) usize {
        \\    index.* += 1;
        \\    return index.*;
        \\}
        \\export fn start() u8 {
        \\    var values = [_]f64{ 3, 4.5, 7 };
        \\    var i: usize = 0;
        \\    values[next(&i)] += 1;
        \\    if (i != 1 or values[1] != 5.5 or values[2] != 7) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "for pointer captures update float and bool elements in place" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var values = [_]f32{ -1.5, 2.25 };
        \\    var signs: [2]bool = undefined;
        \\    for (&values, &signs) |*value, *positive| {
        \\        positive.* = value.* > 0;
        \\        value.* = value.* * 2;
        \\    }
        \\    if (signs[0] or !signs[1]) return 1;
        \\    return if (values[0] == -3 and values[1] == 4.5) 42 else 2;
        \\}
    , "start", 42);
}

test "generic switch results carry floating builtin operand types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn transform(x: anytype) @TypeOf(x) {
        \\    return switch (@typeInfo(@TypeOf(x))) {
        \\        .comptime_float, .float => @log2(x),
        \\        .int => @floor(42.75),
        \\        else => @compileError("unexpected input"),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (transform(@as(f32, 8)) != 3) return 1;
        \\    if (transform(@as(f128, 0.25)) != -2) return 2;
        \\    return transform(@as(u8, 0));
        \\}
    , "start", 42);
}

test "array assignment checks the call result length before copying" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head = "fn fill() [3]f32 { return @splat(42.0); }\nexport fn start() u8 { var a: [";
    const tail = "]f32 = undefined; a = fill(); return @intFromFloat(a[1]); }";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "7" ++ tail, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("expected type '[7]f32', found '[3]f32'", d.reason.lowering);
    try testing.expectEqualStrings("destination has length 7", d.notes[0].message);
    try testing.expectEqualStrings("source has length 3", d.notes[1].message);
    try tests.checkSource(&s, head ++ "3" ++ tail, "start", 42);
}

test "optional extended float results forward presence independently of both words" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn maybe(comptime T: type, ok: bool) ?T {
        \\    if (!ok) return null;
        \\    return 1.25;
        \\}
        \\fn forward(ok: bool) ?f80 {
        \\    return maybe(f80, ok);
        \\}
        \\export fn run() u8 {
        \\    if (forward(false) != null) return 1;
        \\    const x = forward(true) orelse return 2;
        \\    if (x != 1.25) return 3;
        \\    if (maybe(f128, true)) |y| return if (y == 1.25) 42 else 4;
        \\    return 5;
        \\}
    , "run", 42);
}

test "a folded extended float call supplies a fallible return payload" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn constant(T: type) T { return 1.25; }
        \\fn parse(T: type, ok: bool) error{Bad}!T {
        \\    if (!ok) return error.Bad;
        \\    return constant(T);
        \\}
        \\export fn start() u8 {
        \\    const a = parse(f128, true) catch return 1;
        \\    if (a != 1.25) return 2;
        \\    _ = parse(f128, false) catch return 42;
        \\    return 3;
        \\}
    , "start", 42);
}

test "generic extended float output pointers preserve both words and access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const set = "fn set(T: type, dst: *T, x: T) error{Bad}!void { dst.* = x; }";
    try tests.checkSource(&s, set ++
        \\fn get(T: type, src: *const T) T { return src.*; }
        \\fn parse(T: type, x: T) error{Bad}!T {
        \\    var v: T = undefined;
        \\    try set(T, &v, x);
        \\    return get(T, &v);
        \\}
        \\export fn start() u8 {
        \\    const a = parse(f80, 1.25) catch return 1;
        \\    const b = parse(f128, 0x1.0000000000000000000000000001p0) catch return 2;
        \\    if (a != 1.25 or b != 0x1.0000000000000000000000000001p0) return 3;
        \\    return 42;
        \\}
    , "start", 42);
    const tail = " = 1.5; set(f128, &v, 2.5) catch return 1; return 0; }";
    try testing.expectError(error.TypeMismatch, s.begin(set ++ "export fn start() u8 { const v: f128" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(set ++ "export fn start() u8 { var v: f80" ++ tail, "start"));
}

test "generic pointer argument reads the address of an extended float parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(ptr: anytype) u8 { return @intFromFloat(ptr.*); }
        \\fn pass(x: anytype) u8 { return read(&x); }
        \\export fn probe() u8 { return pass(@as(f80, 13)) + pass(@as(f128, 7)); }
    , "probe", 20);
}

test "cast context rounds at the inner block type before widening" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const x: f32 = @as(f16, blk: {
        \\        if (false) {
        \\            break :blk .{undefined};
        \\        }
        \\        break :blk 1.23;
        \\    });
        \\    return if (x == 1.23046875) 42 else 1;
        \\}
    , "start", 42);
}

test "cast context reaches a labeled operand through scalar builtins" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(x: i32) u8 {
        \\    const y: f64 = @floor(@floatFromInt(blk: { break :blk x; }));
        \\    const z = @as(i8, @trunc(@ceil(blk: { break :blk y + 0.25; })));
        \\    const r: f32 = @round(blk: { break :blk 0x1.ffffffp-2; });
        \\    return if (y == -2 and z == -1 and r == 1) 42 else 1;
        \\}
        \\export fn start() u8 { return probe(-2); }
    , "start", 42);
}

test "comptime vector results retain scalar calls until the interpreter runs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn rem(x: f32, y: f32) f32 { return @rem(x, y); }
        \\inline fn map(comptime T: type, lhs: T, rhs: T) T {
        \\    var result: T = undefined;
        \\    inline for (0..2) |i| result[i] = rem(lhs[i], rhs[i]);
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    const v = comptime map(@Vector(2, f32), .{ -7.5, 8.25 }, .{ 4.0, 3.0 });
        \\    return if (v[0] == -3.5 and v[1] == 2.25) 42 else 1;
        \\}
    , "start", 42);
}

test "byte views retain file constant bits across payload edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const zero: f16 = -0.0;
        \\const quad: f128 = @bitCast(@as(u128, 0x7fff8000112233445566778899aabbcc));
        \\const bits: u128 = 0x7fff8000112233445566778899aabbcc;
        \\fn low(p: anytype) *const [2]u8 { return @ptrCast(p); }
        \\fn bytes(p: anytype) *const [16]u8 { return @ptrCast(p); }
        \\export fn start() u8 {
        \\    if (low(&zero)[1] != 128) return 1;
        \\    if (bytes(&quad)[0] != 0xcc or bytes(&quad)[14] != 0xff) return 2;
        \\    if (bytes(&bits)[11] != 0x11 or bytes(&quad)[11] != 0x11) return 3;
        \\    return low(&payload)[0];
        \\}
        \\
    ;
    try tests.checkSource(&s, source ++ "const payload: f32 = @bitCast(@as(u32, 0xffc12345));", "start", 0x45);
    try tests.checkSource(&s, source ++ "const payload: f32 = @bitCast(@as(u32, 0xffc12346));", "start", 0x46);
}

test "factory captures compare float vectors by type and lane bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime v: anytype) type {
        \\    return struct { const value = v; };
        \\}
        \\export fn start() u8 {
        \\    const nan: f32 = @bitCast(@as(u32, 0x7fc00001));
        \\    const other: f32 = @bitCast(@as(u32, 0x7fc00002));
        \\    const a: @Vector(2, f32) = .{ 0.0, nan };
        \\    const b: @Vector(2, f32) = .{ 0.0, other };
        \\    const c: @Vector(2, f32) = .{ -0.0, nan };
        \\    if (Box(a) != Box(a)) return 1;
        \\    if (Box(a) == Box(b)) return 2;
        \\    if (Box(a) == Box(c)) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "float pointer views preserve backing bytes and alias compatible storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const bits: u32 = 0x81234567;
        \\const p: *const u32 = &bits;
        \\const view: *const f32 = @as(*const f32, @ptrCast(p));
        \\export fn start() u8 {
        \\    const x: f64 = 0x1.2345689abcdefp0;
        \\    const low = @as(*const u32, @ptrCast(&x));
        \\    if (low.* != 0x89abcdef) return 1;
        \\    const back = @as(*const u32, @ptrCast(view));
        \\    if (back.* != 0x81234567 or back != p) return 2;
        \\    var y: f80 = 1.25;
        \\    const alias: *c_longdouble = &y;
        \\    alias.* += 2;
        \\    const ro: *align(1) const f80 = alias;
        \\    if (y != 3.25 or ro.* != 3.25) return 3;
        \\    if (alias != &y or @intFromPtr(ro) != @intFromPtr(&y)) return 4;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    var x: f80 = 1;
        \\    const ro: *const f80 = &x;
        \\    const p: *c_longdouble = ro;
        \\    return @intFromBool(p.* == 1);
        \\}
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    var x: f128 = 1;
        \\    const p: *c_longdouble = &x;
        \\    return @intFromBool(p.* == 1);
        \\}
    , "start"));
}

test "narrowing a runtime quad rounds once at the destination precision" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(x: f128, y: f128, z: f128) u8 {
        \\    if (@as(f16, @floatCast(x)) != 0x1.004p0) return 1;
        \\    if (@as(f32, @floatCast(y)) != -0x1.000002p0) return 2;
        \\    if (@as(f64, @floatCast(z)) != 0x1.0000000000001p0) return 3;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    return check(0x1.0020000000000000000000000001p0, -0x1.0000010000000000000000000001p0, 0x1.0000000000000800000000000001p0);
        \\}
    , "start", 42);
}

test "type switch returns a runtime element of the selected array literal" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(comptime T: type, i: usize) T {
        \\    return switch (T) {
        \\        f32 => ([4]f32{ 2.5, 1e2, 7, 0 })[i & 3],
        \\        f64 => ([2]f64{ 1e22, 0.125 })[i & 1],
        \\        else => unreachable,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (pick(f32, 4) != 2.5 or pick(f32, 1) != 100 or pick(f32, 7) != 0) return 1;
        \\    if (pick(f64, 2) != 1e22 or pick(f64, 3) != 0.125) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "inline returns in either assigning arm skip the suffix without losing the other arm's float" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn convert(comptime T: type, x: u8, seen: *u8) ?T {
        \\    var value: T = 0;
        \\    if (x <= 10) {
        \\        if (x == 8) return 3;
        \\        value = @floatFromInt(x);
        \\        value *= 2;
        \\    } else {
        \\        if (x == 11) return null;
        \\        if (x == 12) return 0;
        \\        value = @floatFromInt(x + 1);
        \\    }
        \\    seen.* += 1;
        \\    return value;
        \\}
        \\fn probe(comptime T: type, x: u8, seen: *u8) T {
        \\    return convert(T, x, seen) orelse 42;
        \\}
        \\fn check(comptime T: type) u8 {
        \\    var seen: u8 = 7;
        \\    if (probe(T, 8, &seen) != 3 or probe(T, 11, &seen) != 42 or probe(T, 12, &seen) != 0 or seen != 7) return 1;
        \\    if (probe(T, 10, &seen) != 20 or probe(T, 14, &seen) != 15) return 2;
        \\    return seen;
        \\}
        \\export fn start() u8 { return check(f32) * 10 + check(f64); }
    , "start", 99);
}

test "computed extended result preserves bits beyond f64 in folded and runtime calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Float(comptime T: type) type {
        \\    return switch (@typeInfo(T)) { .float => T, else => unreachable };
        \\}
        \\inline fn diff(comptime T: type, a: T, b: T) Float(T) { return a - b; }
        \\fn check(comptime T: type, comptime a: T, x: T) u8 {
        \\    const expected = comptime diff(T, a, 1);
        \\    if (expected != 0x1p-63 or diff(T, x, 1) != expected) return 1;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(f80, 0x1.0000000000000002p0, 0x1.0000000000000002p0); }
    , "start", 42);
}

test "generic division preserves both result words and computed float parameters" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Scalar(comptime T: type) type { return T; }
        \\fn identity(comptime T: type, x: Scalar(T)) T { return x; }
        \\inline fn quotient(comptime T: type, a: T, b: T) T { return @divFloor(a, b); }
        \\fn check(comptime T: type, comptime a: T, comptime b: T, want: T) bool {
        \\    const expected = comptime quotient(T, a, b);
        \\    return @TypeOf(expected) == T and expected == identity(T, want);
        \\}
        \\export fn start() u8 {
        \\    if (!check(f80, -5, 2, -3)) return 1;
        \\    if (!check(f128, 0x1.0000000000000000000000000001p113, 2, 0x1.0000000000000000000000000001p112)) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "quarter units model signed float division without floating point division" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (.{ f16, f32, f64 }) |F| {
        const U = @Int(.unsigned, @bitSizeOf(F));
        for ([_][]const u8{ "divTrunc", "divFloor", "divCeil", "rem", "mod", "divExact" }, 0..) |op, index| {
            var arena = std.heap.ArenaAllocator.init(s.gpa);
            defer arena.deinit();
            const source = try arena.allocator().printSentinel(
                \\fn calc(x: {0s}, y: {0s}) {0s} {{ return @{1s}(x, y); }}
                \\export fn main() u8 {{ return @intFromFloat(calc(1, 1)); }}
            , .{ @typeName(F), op }, 0);
            try s.begin(source, "main");
            defer s.cancel();
            const job = while (try s.next(arena.allocator())) |job| {
                if (job.input.values[0].kind == .parameter) break job;
            } else return error.MissingFunction;
            const replay = try job.input.prepareReplay();
            const scratch = try arena.allocator().alloc(u64, job.input.values.len);
            const units = [_]i16{ -31, -12, -5, -1, 0, 1, 5, 12, 31 };
            for (units) |x| for (units) |y| {
                if (y == 0) continue;
                errdefer print("{s} @{s}({d}/4, {d}/4)\n", .{ @typeName(F), op, x, y });
                const a: F = @as(F, @floatFromInt(x)) * 0.25;
                const b: F = @as(F, @floatFromInt(y)) * 0.25;
                const result = replay.execute(&.{ @as(U, @bitCast(a)), @as(U, @bitCast(b)) }, &.{}, scratch, 1);
                const q = @divTrunc(x, y);
                const r = x - q * y;
                if (index == 5 and r != 0) {
                    try testing.expectError(error.UnexpectedRemainder, result);
                    continue;
                }
                const answers = [_]i16{ q, @divFloor(x, y), -@divFloor(-x, y), r, x - @divFloor(x, y) * y, q };
                const residual = index == 3 or index == 4;
                var expected: F = @floatFromInt(answers[index]);
                if (residual) expected *= 0.25;
                if (expected == 0 and (if (residual) x < 0 else (x < 0) != (y < 0))) expected = -0.0;
                try testing.expectEqual(@as(U, @bitCast(expected)), try result);
            };
        }
    }
}

test "scalar float division rounds at operand width and reduces before adjusting signs" {
    try checkFloatProgram(
        \\const folded = @mod(@as(f32, 5), -3);
        \\fn check(comptime T: type, x: T, y: T, z: T) u8 {
        \\    if (@divTrunc(x, y) != -2 or @divFloor(x, y) != -3 or @divCeil(x, y) != -2) return 1;
        \\    if (@divFloor(x, -y) != 2 or @divCeil(x, -y) != 3) return 2;
        \\    if (@rem(x, y) != -0.5 or @mod(x, y) != 2.5 or @mod(-x, -y) != -2.5) return 3;
        \\    const tiny = switch (T) { f16 => 0x1p-24, f32 => 0x1p-149, f64 => 0x1p-1074, else => unreachable };
        \\    if (@rem(-tiny - z, y) != -tiny or @mod(-tiny - z, y) != y) return 4;
        \\    if (@divExact(x + 0.5, y) != -2) return 10;
        \\    const n = @rem(y, z);
        \\    if (n == n or @divFloor(y, z) != y / z) return 5;
        \\    return 42;
        \\}
        \\fn large(a: f64, b: f64) f64 { return @rem(a, b); }
        \\fn bits(a: f16, b: f16) u16 { return @bitCast(@mod(a, b)); }
        \\export fn main() u8 {
        \\    if (bits(-6, 3) != 0x8000 or bits(1, 0) != 0xfe00) return 11;
        \\    if (@mod(@as(f16, -0x1p-24), 3) != 0) return 12;
        \\    if (folded != 2 or @as(f16, 7) % 3 != 1) return 6;
        \\    if (@divCeil(@as(f32, 5), 3) != 2 or @divFloor(-5.0, 3.0) != -2) return 7;
        \\    if (large(0x1p1000, 3) != 1) return 8;
        \\    if (check(f16, -6.5, 3, 0) != 42 or check(f32, -6.5, 3, 0) != 42) return 9;
        \\    return check(f64, -6.5, 3, 0);
        \\}
    );
}

test "extended division distinguishes folded modulo from runtime signs and signed zero" {
    const source =
        \\fn check(comptime T: type, x: T, y: T, z: T) bool {
        \\    const U = @Int(.unsigned, @bitSizeOf(T));
        \\    if (@mod(@as(T, 5), -3) != 2 or @mod(x, -y) != -1) return false;
        \\    if (@rem(-x, y) != -2 or @mod(-x, y) != 1) return false;
        \\    if (@divTrunc(-x, y) != -1 or @divFloor(-x, y) != -2) return false;
        \\    if (@as(U, @bitCast(@mod(@as(T, -6), 3))) != 0) return false;
        \\    if (@as(U, @bitCast(@mod(-y, y))) != @as(U, @bitCast(z))) return false;
        \\    const n = @rem(x, z);
        \\    const m = @mod(x, z);
        \\    return n != n and m != m and @divFloor(x, z) < -x and @divTrunc(x, z) < -x;
        \\}
        \\export fn main() u8 {
        \\    if (!check(f80, 5, 3, -0.0)) return 1;
        \\    if (!check(f128, 5, 3, -0.0)) return 2;
        \\    return 42;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(source, "main");
    var cells: [512]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    var frames: [4]ir.Frame = undefined;
    var scratch: [2048]u64 = undefined;
    const graph = try tests.prepareGraph(&s, "main", &mem);
    try testing.expectEqual(42, try graph.execute(&.{}, &frames, &scratch, .{ .blocks = 128 }, &mem));
}

test "linked binary128 division truncates an underflowing quotient without trapping" {
    if (!tests.native) return error.SkipZigTest;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\noinline fn divide(a: f128, b: f128) f128 { return @divTrunc(a, b); }
        \\export fn start() u8 {
        \\    const q = divide(-0x1p-16382, 0x1p200);
        \\    return if (@as(u128, @bitCast(q)) == 1 << 127) 42 else 0;
        \\}
    , "start");
    defer testing.allocator.free(image);
    try tests.execute(image, .{ .exited = 42 });
}

test "float conversion diagnostics distinguish result, operand and runtime failures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\export fn a(x: f64) void { _ = @as(f64, @intFromFloat(x)); }
        \\export fn b(x: i16) void { _ = @as(f64, @floatCast(x)); }
        \\export fn c(x: f64) void { _ = @as(comptime_float, @floatCast(x)); }
        \\export fn d(x: i16) void { _ = @as(comptime_float, @floatFromInt(x)); }
        \\export fn e(x: f64) void { _ = @as(comptime_int, @intFromFloat(x)); }
        \\export fn f(x: f64) void { _ = x *| x; }
        \\export fn g() void { _ = @max(false, 3, 4); }
        \\var source: f32 = 0.5;
        \\var destination: f16 = source;
        \\export fn h() void { _ = destination; }
        \\const Choice = enum { green };
        \\export fn j() void { _ = @min(0, Choice.green); }
        \\export fn k(x: u32) void { _ = @as(i16, @floatFromInt(x)); }
        \\export fn l() void { _ = @as(comptime_int, @floatFromInt(2)); }
        \\export fn m(x: i32) void { _ = @as(u8, @floatCast(x)); }
        \\export fn n(x: f32) void { _ = @as(i16, @intCast(x)); }
        \\export fn o(x: u32) void { _ = @as(comptime_int, @intCast(x)); }
        \\export fn p(x: i32) void { _ = @as(comptime_int, @truncate(x)); }
        \\export fn q(x: u32) i8 { return @truncate(x); }
        \\export fn r() u16 { return @truncate(@as(i32, -2)); }
        \\export fn t() void { _ = @as(u4, @truncate(@as(i32, undefined))); }
        \\export fn u(x: u32) void { _ = @as(bool, @intCast(x)); }
        \\export fn v(x: u32) void { _ = @as(bool, @floatFromInt(x)); }
    ));
    var buf: [2048]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    var i: usize = 0;
    while (s.diagnosticAt(i)) |d| : (i += 1) try d.write(&w);
    try testing.expectEqualStrings(
        \\obj.zig:1:41: error: expected integer result type, found 'f64'
        \\obj.zig:2:52: error: expected float or vector type, found 'i16'
        \\obj.zig:3:63: error: unable to cast runtime value to 'comptime_float'
        \\obj.zig:4:66: error: unable to resolve comptime value
        \\obj.zig:4:66: note: value casted to 'comptime_float' must be comptime-known
        \\obj.zig:5:64: error: unable to resolve comptime value
        \\obj.zig:5:64: note: value casted to 'comptime_int' must be comptime-known
        \\obj.zig:6:34: error: invalid operands to binary expression: 'float' and 'float'
        \\obj.zig:7:31: error: expected number, found 'bool'
        \\obj.zig:9:24: error: expected type 'f16', found 'f32'
        \\obj.zig:12:40: error: expected number, found 'obj.Choice'
        \\obj.zig:11:16: note: enum declared here
        \\obj.zig:13:41: error: expected float result type, found 'i16'
        \\obj.zig:14:44: error: expected float result type, found 'comptime_int'
        \\obj.zig:15:40: error: expected float or vector type, found 'u8'
        \\obj.zig:16:50: error: expected integer or vector, found 'f32'
        \\obj.zig:17:59: error: unable to cast runtime value to 'comptime_int'
        \\obj.zig:18:60: error: unable to resolve comptime value
        \\obj.zig:18:60: note: value casted to 'comptime_int' must be comptime-known
        \\obj.zig:19:43: error: expected signed integer type, found 'u32'
        \\obj.zig:20:38: error: expected unsigned integer type, found 'i32'
        \\obj.zig:21:44: error: expected unsigned integer type, found 'i32'
        \\obj.zig:22:42: error: expected integer or vector, found 'bool'
        \\obj.zig:23:42: error: expected float result type, found 'bool'
        \\
    , w.buffered());
}

test "float conversion diagnostics distinguish fractions, range and precision" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\export fn a() i32 { return @as(i32, 12.34); }
        \\export fn b() i8 { return @intFromFloat(@as(f32, -129.1)); }
        \\export fn c() void { const x: f64 = 16777217; const y: f32 = x; _ = y; }
    ));
    for ([_][]const u8{
        "fractional component prevents float value '12.34' from coercion to type 'i32'\n",
        "float value '-129.10000610351562' cannot be stored in integer type 'i8'\n",
        "type 'f32' cannot represent float value '16777217'\n",
    }, 0..) |message, i| {
        var buf: [160]u8 = undefined;
        var w = Io.Writer.fixed(&buf);
        try s.diagnosticAt(i).?.writeMessage(&w);
        try testing.expectEqualStrings(message, w.buffered());
    }
}

test "integer precision errors at a generic site retain distinct specializations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    s.collect_object_errors = true;
    _ = try s.request("obj.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\fn convert(F: type, T: type) void { var x: T = 0; _ = &x; _ = @as(F, x); }
        \\export fn entry() void {
        \\    convert(f16, u11); convert(f16, u12);
        \\    convert(f80, i65); convert(f80, i66);
        \\    convert(f128, u113); convert(f128, u114);
        \\}
    ));
    try testing.expect(s.diagnosticAt(2) != null and s.diagnosticAt(3) == null);
    for ([_][]const u8{
        "expected type 'f16', found 'u12'\n",
        "expected type 'f80', found 'i66'\n",
        "expected type 'f128', found 'u114'\n",
    }, 0..) |message, i| {
        var buf: [100]u8 = undefined;
        var w = Io.Writer.fixed(&buf);
        try s.diagnosticAt(i).?.writeMessage(&w);
        try testing.expectEqualStrings(message, w.buffered());
    }
}

test "mixed comptime division requires zero remainder before result coercion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.AmbiguousDivision, s.begin(
        \\export fn start() u8 {
        \\    const f: f32 = 54.0 / 5;
        \\    return @intFromFloat(f);
        \\}
    , "start"));
    try testing.expectEqual(25, s.diagnostic.?.location.column);
    var buf: [160]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    try s.diagnostic.?.writeMessage(&w);
    try testing.expectEqualStrings("ambiguous coercion of division operands 'comptime_float' and 'comptime_int'; non-zero remainder '4'\n", w.buffered());
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const a: f32 = 55.0 / 5;
        \\    const b: f32 = 55 / 5.0;
        \\    if (a != 11 or b != 11) return 1;
        \\    if (5.0 / 2.0 != 2.5 or @as(f32, 5) / 2 != 2.5) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "file constant division checks folded comptime_int over comptime_float" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const use = "; export fn start() u8 { return @intFromFloat(f); }";
    try testing.expectError(error.AmbiguousDivision, s.begin("const f: f32 = (50 + 4) / 5.0" ++ use, "start"));
    try testing.expect(!s.diagnostic.?.reason.ambiguous_division.float_first);
    // The f128 quotient rounds to an integer despite the remainder.
    try testing.expectError(error.AmbiguousDivision, s.begin("const f: f32 = 0x1p114 / 3" ++ use, "start"));
    try testing.expectEqual(1, s.diagnostic.?.reason.ambiguous_division.remainder);
    try testing.expectError(error.TypeMismatch, s.begin("const f: f32 = @as(u8, 55) / 5.0" ++ use, "start"));
    try tests.checkSource(&s, "const f: f32 = (50 + 5) / 5.0" ++ use, "start", 11);
}

test "float division rejects ambiguous percent and inexact constant quotients" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.UnexpectedRemainder, s.begin("export fn main() u8 { return @intFromFloat(@divExact(@as(f32, 5), 2)); }", "main"));
    try testing.expectError(error.DivisionByZero, s.begin("export fn main() u8 { return @intFromFloat(@divExact(@as(f32, 1), -0.0)); }", "main"));
    try testing.expectError(error.UnsupportedSignedDivision, s.begin("export fn main() u8 { return @intFromFloat(@as(f32, -5) % 3); }", "main"));
    const bad = try s.compile("fn f(a:f16,b:f16) f16 { return @divExact(a,b); } export fn main() u8 { return @intFromBool(f(65504,3) == 0); }", "main");
    defer testing.allocator.free(bad);
    if (tests.native) try tests.execute(bad, .{ .signal = .ILL });
}

const from_bits =
    \\inline fn fromBits(comptime T: type, comptime bits: comptime_int) T {
    \\    const U = @Int(.unsigned, @bitSizeOf(T));
    \\    if (@TypeOf(bits) != comptime_int) unreachable;
    \\    return @bitCast(@as(U, bits));
    \\}
;

test "float bounds keep integer precision across fractions and the u64 limit" {
    try checkFloatProgram(
        \\fn check(i: i8, u: u64) u8 {
        \\    if (!(i < -2.0) or -2.0 <= i or i == -2.5) return 1;
        \\    if (!(i >= -3.0) or i <= -4.0 or -3.25 == i) return 2;
        \\    if (u >= 0x1p64 or u <= 18446744073709551614.0) return 3;
        \\    if (18446744073709551615.0 != u or u < -0.25) return 4;
        \\    return 42;
        \\}
        \\export fn main() u8 { return check(-3, 18446744073709551615); }
    );
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin("fn f(i: i8) bool { return i < -2.5; } export fn main() u8 { return @intFromBool(f(-3)); }", "main"));
}

test "unordered float lanes, signed zeros and the smallest half subnormal" {
    const source =
        \\fn check(n: f16, tiny: f16, z: f16) u8 {
        \\    const a = @Vector(4, f16){ n, tiny, z, -tiny };
        \\    var b = @Vector(4, f16){ tiny, 0, -z, tiny };
        \\    const before = b;
        \\    b[1] = tiny;
        \\    const equal = a == before;
        \\    if (@TypeOf(equal) != @Vector(4, bool) or @TypeOf(a) != @Vector(4, f16)) return 1;
        \\    if (equal[0] or equal[1] or !equal[2] or equal[3]) return 2;
        \\    if (!@reduce(.Or, a > before) or @reduce(.Or, a > b)) return 3;
        \\    if (@reduce(.And, a <= b) or !@reduce(.Or, a != a)) return 4;
        \\    if (!@reduce(.And, @abs(b) >= b)) return 5;
        \\    const zeros: @Vector(4, f16) = @splat(z);
        \\    b = @abs(a);
        \\    if (@reduce(.Or, b < zeros) or b[3] != tiny) return 6;
        \\    return 42;
        \\}
        \\export fn main() u8 { return check(@bitCast(@as(u16, 0x7e01)), @bitCast(@as(u16, 1)), -0.0); }
    ;
    try checkFloatProgram(source);
}

test "mulAdd keeps the product residual at comptime and across runtime lane calls" {
    // (1 + d)(1 - d) - 1 = -d². Rounding the product first gives 1.
    try checkFloatProgram(
        \\const folded = @mulAdd(f32, 0x1.000002p0, 0x1.fffffcp-1, -1);
        \\fn check(a: f32, b: f32, c: f32, x: f64, y: f64, z: f64) u8 {
        \\    if (@mulAdd(f32, a, b, c) != -0x1p-46) return 1;
        \\    if (@mulAdd(f64, x, y, z) != -0x1p-104) return 2;
        \\    const V = @Vector(2, f32);
        \\    const pair = @mulAdd(V, V{ a, c }, V{ b, 3 }, V{ c, 7 });
        \\    if (pair[0] != -0x1p-46 or pair[1] != 4) return 3;
        \\    const W = @Vector(2, f64);
        \\    const other = @mulAdd(W, W{ z, x }, W{ 2, y }, W{ 7, z });
        \\    if (other[0] != 5 or other[1] != -0x1p-104) return 4;
        \\    return 42;
        \\}
        \\export fn main() u8 {
        \\    if (folded != -0x1p-46) return 5;
        \\    const f = comptime @mulAdd(f64, 0x1.0000000000001p0, 0x1.ffffffffffffep-1, -1);
        \\    if (f != -0x1p-104) return 6;
        \\    return check(0x1.000002p0, 0x1.fffffcp-1, -1, 0x1.0000000000001p0, 0x1.ffffffffffffep-1, -1);
        \\}
    );
}

test "mulAdd rounds once across half and extended lane calls" {
    // 1.5 times (1 + 3 ulps) lands 4.5 ulps above 1.5. The tiny
    // addend breaks the tie upward, even though a wider FMA loses it.
    try checkFloatProgram(
        \\fn check(h: f16, y: f128) u8 {
        \\    if (@mulAdd(f16, h, 0x1.00cp0, 0x1p-24) != 0x1.814p0) return 1;
        \\    const bits: u80 = @bitCast(@mulAdd(f80, h, 0x1.0000000000000006p0, 0x1p-120));
        \\    if (bits != 0x3fff_c000000000000005) return 2;
        \\    if (@mulAdd(f128, y, 0x1.fffffffffffffffffffffffffffep-1, -1) != -0x1p-224) return 3;
        \\    return 42;
        \\}
        \\export fn main() u8 {
        \\    if (comptime check(1.5, 0x1.0000000000000000000000000001p0) != 42) return 4;
        \\    return check(1.5, 0x1.0000000000000000000000000001p0);
        \\}
    );
}

test "vector casts round signed integers and midpoints and truncate fractions per lane" {
    try checkFloatProgram(
        \\fn check(x: i32, y: f32, z: f64) u8 {
        \\    const a: @Vector(3, f32) = @floatFromInt(@Vector(3, i32){ x, 16777217, -9 });
        \\    if (a[0] != -16777220 or a[1] != 16777216 or a[2] != -9) return 1;
        \\    const b: @Vector(3, i8) = @intFromFloat(@Vector(3, f32){ y, 0.5, 126.75 });
        \\    if (b[0] != -127 or b[1] != 0 or b[2] != 126) return 2;
        \\    const c: @Vector(2, f32) = @floatCast(@Vector(2, f64){ 0x1.000001p0, z });
        \\    const d: @Vector(2, f64) = @floatCast(c);
        \\    if (d[0] != 1 or d[1] != -0x1.000002p0) return 3;
        \\    return 42;
        \\}
        \\export fn main() u8 { return check(-16777219, -127.875, -0x1.0000010000001p0); }
    );
}

test "vector math rebinds local storage between calls across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "2", "3" }, .{ 4, 8 }) |n, expected| {
        const source = "export fn main() u8 { const S = struct { var x: u32 = " ++ n ++ "; };" ++
            \\    const a = @Vector(2, f32){ @floatFromInt(S.x), 0 };
            \\    const b = @exp2(a);
            \\    if (b[1] != 1 or @log2(b[0]) != @as(f32, @floatFromInt(S.x))) return 0;
            \\    return @intFromFloat(b[0]);
            \\}
        ;
        const image = try s.compile(source, "main");
        defer testing.allocator.free(image);
        try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", expected, image);
        if (tests.native) try tests.execute(image, .{ .exited = expected });
    }
}

test "transcendentals preserve live arguments, reduce huge inputs and handle domain edges" {
    const source =
        \\fn check(x: f64, z: f32, h: f16) u8 {
        \\    const sine = @sin(x);
        \\    if (!(@abs(sine - -0.3806377310050287) < 1e-15)) return 1;
        \\    if (@as(u32, @bitCast(@tan(z))) != 0x80000000) return 2;
        \\    if (@as(u32, @bitCast(@log(z))) != 0xff800000) return 3;
        \\    const invalid = @log2(h);
        \\    if (invalid == invalid or @exp2(h) != 0.125) return 4;
        \\    if (@cos(z) != 1 or @exp(z) != 1 or @log10(x) != 100) return 5;
        \\    return 42;
        \\}
        \\export fn main() u8 { return check(1e100, -0.0, -3); }
    ;
    try checkFloatProgram(source);
}

fn checkFloatProgram(source: [:0]const u8) !void {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(source, "main");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "switch arms accept nested unary float operations" {
    try checkFloatProgram(
        \\const Mode = enum { strict, approx, overflow };
        \\fn tolerance(comptime mode: Mode, epsilon: f16) f16 {
        \\    const value = switch (mode) {
        \\        .strict => comptime unreachable,
        \\        .approx => @sqrt(@abs(epsilon)),
        \\        .overflow => @exp2(@log2(epsilon) * 0.4),
        \\    };
        \\    return value;
        \\}
        \\fn transform(x: anytype) @TypeOf(x) {
        \\    return switch (@typeInfo(@TypeOf(x))) {
        \\        .float => @log2(x),
        \\        else => x,
        \\    };
        \\}
        \\export fn main() u8 {
        \\    if (tolerance(.approx, -0x1p-10) != 0x1p-5) return 1;
        \\    if (tolerance(.overflow, 0x1p-10) != 0x1p-4) return 2;
        \\    if (transform(@as(f64, 32)) != 5 or transform(@as(u8, 7)) != 7) return 3;
        \\    return 42;
        \\}
    );
}

test "switch arms preserve comptime operands under call argument coercions" {
    try checkFloatProgram(
        \\const Mode = enum { strict, approx, integer };
        \\fn identity(comptime T: type, x: T) T { return x; }
        \\fn pick(comptime mode: Mode, x: f32) f32 {
        \\    return identity(f32, switch (mode) {
        \\        .strict => comptime unreachable,
        \\        .approx => x,
        \\        .integer => comptime 1,
        \\    });
        \\}
        \\export fn main() u8 {
        \\    if (pick(.approx, 0.25) != 0.25) return 1;
        \\    if (pick(.integer, 0.25) != 1) return 2;
        \\    return 42;
        \\}
    );
}

test "mixed numeric arms select the float in either order" {
    try checkFloatProgram(
        \\fn check(t: bool, x: i65, f: f80) u8 {
        \\    comptime { if (@TypeOf(x, f) != f80 or @TypeOf(f, x) != f80) @compileError("wrong peer"); }
        \\    const a = if (t) x else f;
        \\    if (a != -0x1p64) return 2;
        \\    return 42;
        \\}
        \\export fn main() u8 { return check(true, -0x1p64, 1.25); }
    );
    try checkFloatProgram(
        \\fn check(t: bool) u8 {
        \\    const known: u64 = 16777218;
        \\    var y: f32 = -2.5;
        \\    _ = &y;
        \\    const c = if (t) known else y;
        \\    const d = if (t) y else known;
        \\    if (c != 16777218.0 or d != -2.5) return 3;
        \\    const v: @Vector(2, f32) = @Vector(2, i25){ -16777216, 16777215 };
        \\    const r: @Vector(2, i25) = @round(v);
        \\    if (r[0] != -16777216 or r[1] != 16777215) return 4;
        \\    return 42;
        \\}
        \\export fn main() u8 { return check(true); }
    );
}

test "switch converts the selected integer before joining float words" {
    try checkFloatProgram(
        \\fn check(n: u8, i: u24, f: f32, g: f80, want_a: f32, want_b: f80) u8 {
        \\    const a = switch (n) { 0 => i, 1 => f, else => i + 1 };
        \\    const b = switch (n) { 0 => g, else => i };
        \\    if (@TypeOf(a) != f32 or @TypeOf(b) != f80) return 1;
        \\    return @intFromBool(a != want_a or b != want_b);
        \\}
        \\export fn main() u8 { return 42 + check(0, 17, 2.5, 3.25, 17, 3.25) + check(1, 17, 2.5, 3.25, 2.5, 17); }
    );
}

test "runtime ranges constrain peers while known integers are checked at conversion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const start = "export fn main() u8 { var x: u65 = 1; _ = &x; var y: f80 = 1.25; _ = &y; ";
    inline for (.{ "@TypeOf(x, y)", "@TypeOf(y, x)", "@as(f80, x)", "@as(f80, @as(u128, 18446744073709551617))" }) |expr| {
        try testing.expectError(error.TypeMismatch, s.begin(start ++ "_ = " ++ expr ++ "; return 0; }", "main"));
    }
}

test "rounding an integer converted to f80 keeps the rounded value" {
    try checkFloatProgram(
        \\fn rounded(x: u128) u80 {
        \\    const f: f80 = @floatFromInt(x);
        \\    return @bitCast(@as(f80, @ceil(@floor(f))));
        \\}
        \\export fn main() u8 {
        \\    if (rounded(0x1_0000000000000003) != 0x403f_8000000000000002) return 1;
        \\    return 42;
        \\}
    );
}

test "runtime integer conversion preserves sticky bits, even ties and signed minima" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn ext(x: u128) u80 { return @bitCast(@as(f80, @floatFromInt(x))); }
        \\fn quad(x: i128) f128 { return @floatFromInt(x); }
        \\fn small(x: i31) f80 { return @floatFromInt(x); }
        \\export fn main() u8 {
        \\    if (small(-2) != -2.0 or small(0) != 0.0) return 1;
        \\    if (ext(0x8000000000000000_8000000000000000) != 0x407e_8000000000000000) return 2;
        \\    if (ext(0x8000000000000000_8000000000000001) != 0x407e_8000000000000001) return 3;
        \\    if (ext(0x8000000000000001_8000000000000000) != 0x407e_8000000000000002) return 4;
        \\    if (ext(0xffffffffffffffff_ffffffffffffffff) != 0x407f_8000000000000000) return 5;
        \\    if (quad(-1 << 127) != -0x1p127 or quad((1 << 127) - 1) != 0x1p127) return 6;
        \\    if (quad(-0x4000000000000000_0000000000002001) != -0x1.0000000000000000000000000001p126) return 7;
        \\    var n: u200 = (1 << 190) + (1 << 77);
        \\    _ = &n;
        \\    if (@as(f128, @floatFromInt(n)) != 0x1p190) return 8;
        \\    n = (1 << 190) + (1 << 77) + 1;
        \\    if (@as(f128, @floatFromInt(n)) != 0x1.0000000000000000000000000001p190) return 9;
        \\    var m: i200 = -1 << 199;
        \\    _ = &m;
        \\    if (@as(f80, @floatFromInt(m)) != -0x1p199) return 10;
        \\    if (@as(f64, @floatFromInt(m)) != -0x1p199) return 11;
        \\    if (@as(u32, @bitCast(@as(f32, @floatFromInt(m)))) != 0xff800000) return 12;
        \\    m = -65520;
        \\    if (@as(u16, @bitCast(@as(f16, @floatFromInt(m)))) != 0xfc00) return 13;
        \\    n = (1 << 190) + (1 << 137) + 1;
        \\    if (@as(f64, @floatFromInt(n)) != 0x1.0000000000001p190) return 14;
        \\    m = 0;
        \\    if (@as(f128, @floatFromInt(m)) != 0.0) return 15;
        \\    return 42;
        \\}
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "comptime conversions keep integer lanes when the result type changes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn convert(comptime R: type, comptime T: type, v: T) R { return @floatFromInt(v); }
        \\fn check(comptime T: type, comptime v: T) bool {
        \\    const f = comptime convert(@Vector(2, f32), T, v);
        \\    return f[0] == -16777216 and f[1] == 16777220;
        \\}
        \\export fn start() u8 {
        \\    if (!check(@Vector(2, i256), .{ -16777217, 16777219 })) return 1;
        \\    if (!check(@Vector(2, i32), .{ -16777217, 16777219 })) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "wide integer vectors round each binary128 lane independently" {
    // At 2^190 one ulp is 2^78. The first three inputs are an even tie,
    // a sticky bit above that tie and an odd tie. The fourth carries into 2^256.
    const source =
        \\noinline fn unsigned(comptime T: type, x: T) bool {
        \\    const f: @Vector(5, f128) = @floatFromInt(x);
        \\    const bits: @Vector(5, u128) = @bitCast(f);
        \\    return bits[0] == 0x40bd0000000000000000000000000000 and
        \\        bits[1] == 0x40bd0000000000000000000000000001 and
        \\        bits[2] == 0x40bd0000000000000000000000000002 and
        \\        bits[3] == 0x40ff0000000000000000000000000000 and bits[4] == 0;
        \\}
        \\noinline fn signed(comptime T: type, x: T) bool {
        \\    const f: @Vector(3, f128) = @floatFromInt(x);
        \\    const bits: @Vector(3, u128) = @bitCast(f);
        \\    return bits[0] == 0xc0fe0000000000000000000000000000 and
        \\        bits[1] == 0xc0bd0000000000000000000000000001 and bits[2] == 0x3fff0000000000000000000000000000;
        \\}
        \\fn passU(comptime T: type, comptime v: T) bool { return unsigned(T, v); }
        \\fn passS(comptime T: type, comptime v: T) bool { return signed(T, v); }
        \\export fn start() u8 {
        \\    if (!passU(@Vector(5, u256), .{ (1 << 190) + (1 << 77), (1 << 190) + (1 << 77) + 1, (1 << 190) + (3 << 77), (1 << 256) - 1, 0 })) return 1;
        \\    if (!passS(@Vector(3, i256), .{ -1 << 255, -((1 << 190) + (1 << 77) + 1), 1 })) return 2;
        \\    return 42;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(source, "start");
    var cells: [4096]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    var frames: [4]ir.Frame = undefined;
    var scratch: [4096]u64 = undefined;
    const graph = try tests.prepareGraph(&s, "start", &mem);
    try testing.expectEqual(42, try graph.execute(&.{}, &frames, &scratch, .{ .blocks = 128 }, &mem));
}

test "bitCast into a mutable wide result location preserves the last significand bit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn previous(comptime T: type, x: T) T {
        \\    const Bits = @Int(.unsigned, @bitSizeOf(T));
        \\    var bits: Bits = @bitCast(x);
        \\    bits -= 1;
        \\    return @bitCast(bits);
        \\}
        \\export fn start() u8 {
        \\    const x = comptime previous(f128, 128);
        \\    if (@as(i8, @intFromFloat(x)) != 127) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "intFromFloat takes pair and multiword widths from the return type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\inline fn cast(comptime T: type, x: f16) T { return @intFromFloat(x); }
        \\fn check(x: f16) u8 {
        \\    const a = comptime cast(i128, -42.5);
        \\    const b = comptime cast(i256, -42.5);
        \\    if (a != -42 or b != -42 or cast(i128, x) != a or cast(i256, x) != b) return 1;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(-42.5); }
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "intFromFloat truncates extended lanes before checking each destination width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\inline fn cast(comptime R: type, comptime T: type, x: T) R { return @intFromFloat(x); }
        \\fn check(comptime T: type, x: T) u8 {
        \\    const a = cast(@Vector(2, i8), T, x);
        \\    const b = cast(@Vector(2, i128), T, x);
        \\    const c = cast(@Vector(2, i256), T, x);
        \\    if (a[0] != -128 or a[1] != 127) return 1;
        \\    if (b[0] != -128 or b[1] != 127) return 2;
        \\    if (c[0] != -128 or c[1] != 127) return 3;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(@Vector(2, f128), @Vector(2, f128){ -128.75, 127.75 }); }
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "comptime float predicates discard untaken branches before lowering" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn differs(x: anytype) bool { return x != x; }
        \\fn check(x: anytype) u8 {
        \\    if (differs(x)) { comptime unreachable; }
        \\    return @intFromFloat(x);
        \\}
        \\export fn start() u8 { return comptime check(@as(f32, 19.5)) + check(@as(f128, 23.5)); }
    , "start", 42);
}

test "comptime float vector calls preserve lanes across distinct input and result parameters" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn cast(comptime R: type, comptime T: type, x: T) R { return @floatCast(x); }
        \\fn check(comptime T: type, comptime x: T) u8 {
        \\    const y = comptime cast(@Vector(1, f32), T, x);
        \\    return @intFromFloat(y[0]);
        \\}
        \\export fn start() u8 { return check(@Vector(1, f16), .{42.5}); }
    , "start", 42);
}

test "floatCast moves runtime lanes between scalar and extended vectors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn cast(comptime R: type, comptime T: type, x: T) R { return @floatCast(x); }
        \\fn run(x: f16) u8 {
        \\    const a = cast(@Vector(2, f80), @Vector(2, f16), .{x, -0.0});
        \\    const b = cast(@Vector(2, f128), @Vector(2, f80), a);
        \\    const c = cast(@Vector(2, f32), @Vector(2, f128), b);
        \\    if (@as(u32, @bitCast(c[1])) != 0x80000000) return 1;
        \\    return @intFromFloat(c[0]);
        \\}
        \\export fn start() u8 { return run(42.5); }
    , "start", 42);
}

test "bitCast splits an extended float payload into little-endian array elements" {
    try checkFloatProgram(
        \\fn check(x: f128) u8 {
        \\    const words: [4]u32 = @bitCast(x);
        \\    if (words[0] != 0x89abcdef or words[1] != 0x01234567) return 1;
        \\    if (words[2] != 0x3210fedc or words[3] != 0xffff8123) return 2;
        \\    return 42;
        \\}
        \\export fn main() u8 {
        \\    return check(@bitCast(@as(u128, 0xffff8123_3210fedc_01234567_89abcdef)));
        \\}
    );
}

test "runtime widening to f128 preserves f32 bits after rounding" {
    try checkFloatProgram(
        \\fn bits(x: f32) u128 {
        \\    const wide: f128 = x;
        \\    return @bitCast(wide);
        \\}
        \\fn rounded(x: f128) u128 {
        \\    const small: f32 = @floatCast(x);
        \\    return bits(small);
        \\}
        \\export fn main() u8 {
        \\    if (bits(-0.0) != 1 << 127) return 1;
        \\    if (bits(0x1p-149) != 0x3f6a000000000000_0000000000000000) return 2;
        \\    if (bits(@bitCast(@as(u32, 0xff800000))) != 0xffff000000000000_0000000000000000) return 3;
        \\    if (bits(@bitCast(@as(u32, 0x7fc12345))) != 0x7fff82468a000000_0000000000000000) return 4;
        \\    if (bits(@bitCast(@as(u32, 0x7f812345))) != 0x7fff02468a000000_0000000000000000) return 5;
        \\    if (rounded(0x1.000001p0) != bits(1)) return 6;
        \\    if (rounded(0x1.000003p0) != bits(0x1.000004p0)) return 7;
        \\    if (rounded(0x1.000001000000000000001p0) != bits(0x1.000002p0)) return 8;
        \\    return 42;
        \\}
    );
}

test "runtime floatCast preserves extended precision and rounds directly to the destination" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\noinline fn cast(comptime T: type, x: anytype) T { return @floatCast(x); }
        \\export fn start() u8 {
        \\    const y: f128 = 0x1.0000000000000001000000000001p0;
        \\    const x = cast(f80, cast(f128, y));
        \\    if (cast(f128, cast(f80, x)) != 0x1.0000000000000002p0) return 1;
        \\    if (@as(u80, @bitCast(cast(f80, @as(f16, -0.0)))) != 1 << 79) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "private extended float calls keep both words through comparisons and integer casts" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\noinline fn identity(comptime T: type, x: T) T { return x; }
        \\fn bits(x: f128) u128 { return @bitCast(x); }
        \\fn check(x: f80, y: f128, z: f128, nan: f128) u8 {
        \\    if (@as(u200, @intFromFloat(identity(f80, x))) != 0x8000000000000001) return 1;
        \\    if (@as(i200, @intFromFloat(y)) != -0x10000000000000000000000000001) return 2;
        \\    if (!(y < -0x1p112) or x <= 0x1p63 or z != 0.0) return 3;
        \\    if (nan == nan or nan < z or z >= nan) return 4;
        \\    if (bits(identity(f128, nan)) != 0x7fff400000000011_123456789abcdef0) return 5;
        \\    return 42;
        \\}
        \\export fn main() u8 {
        \\    return check(0x1.0000000000000002p63, -0x1.0000000000000000000000000001p112, -0.0, @bitCast(@as(u128, 0x7fff400000000011_123456789abcdef0)));
        \\}
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "extended unary calls keep Debug precision through the two-word ABI" {
    if (!tests.native) return error.SkipZigTest;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    // Zig 0.17.1 x86_64 Debug runtime bits, not comptime results:
    // @exp(2) in f80 differs by one ulp between the two.
    const image = try s.compile(
        \\noinline fn root(x: f128) f128 { return @sqrt(x); }
        \\fn check(comptime T: type, x: T, tiny: T, below: T) bool {
        \\    if (@floor(-x - tiny) != -3 or @ceil(x + tiny) != 3) return false;
        \\    if (@trunc(x - tiny) != 1 or @round(-x - 0.5) != -3) return false;
        \\    if (1 / @round(-below) >= 0 or @round(below) != 0) return false;
        \\    if (@exp2(x) != 4 or @log2(x) != 1) return false;
        \\    if (@as(i32, @round(@sqrt(x))) != 1) return false;
        \\    return @as(i32, @round(-x - 0.5)) == -3;
        \\}
        \\fn extended(x: f80) bool {
        \\    if (@as(u80, @bitCast(@exp(x))) != 0x4001ec7325c6a6ed6e62) return false;
        \\    if (@as(u80, @bitCast(@sin(x))) != 0x3ffee8c7b7568da22efd) return false;
        \\    return @as(u80, @bitCast(@log10(x))) == 0x3ffd9a209a84fbcff799;
        \\}
        \\fn quad(x: f128) bool {
        \\    if (@as(u128, @bitCast(root(x))) != 0x3fff6a09e667f3bcc908b2fb1366ea95) return false;
        \\    if (@as(u128, @bitCast(@cos(x))) != 0xbffdaa22657537204a4332f8acbb72b1) return false;
        \\    if (@as(u128, @bitCast(@tan(x))) != 0xc00017af62e0950f83b5099087aaf67a) return false;
        \\    return @as(u128, @bitCast(@log(x))) == 0x3ffe62e42fefa39ef35793c7673007e6;
        \\}
        \\export fn main() u8 {
        \\    if (!check(f80, 2, 0x1p-62, 0x1.fffffffffffffffep-2)) return 1;
        \\    if (!check(c_longdouble, 2, 0x1p-62, 0x1.fffffffffffffffep-2)) return 2;
        \\    if (!check(f128, 2, 0x1p-111, 0x1.ffffffffffffffffffffffffffffp-2)) return 3;
        \\    if (!extended(2)) return 4;
        \\    if (!quad(2)) return 5;
        \\    return 42;
        \\}
    , "main");
    defer testing.allocator.free(image);
    try tests.execute(image, .{ .exited = 42 });
}

test "extended arithmetic retains the last significand bit through calls and cancellation" {
    // For d = one ulp at 1, (1 + d)² rounds to 1 + 2d. Each halfway
    // sum rounds toward the neighbor with an even low bit.
    const source =
        \\fn negative(x: anytype) bool {
        \\    return @as(@Int(.signed, @bitSizeOf(@TypeOf(x))), @bitCast(x)) < 0;
        \\}
        \\noinline fn check(comptime T: type, x: T, d: T) bool {
        \\    const values = [_]T{ -x, x, 1 };
        \\    if (!negative(values[0]) or negative(values[1]) or values[1] <= values[2]) return false;
        \\    if (@TypeOf(x + d) != T or x <= 1 or x == 1) return false;
        \\    if (x - 1 != d or 1 + d != x or -x >= -1) return false;
        \\    if (x * x - 1 != 2 * d or x / 2 - 0.5 != d / 2) return false;
        \\    return x + d / 2 == x + d and 1 + d / 2 == 1;
        \\}
        \\export fn main() u8 {
        \\    if (!check(f80, 0x1.0000000000000002p0, 0x1p-63)) return 1;
        \\    if (!check(f128, 0x1.0000000000000000000000000001p0, 0x1p-112)) return 2;
        \\    if (!check(c_longdouble, 0x1.0000000000000002p0, 0x1p-63)) return 3;
        \\    return 42;
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(source, "main");
    var cells: [512]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    var frames: [4]ir.Frame = undefined;
    var scratch: [2048]u64 = undefined;
    const graph = try tests.prepareGraph(&s, "main", &mem);
    try testing.expectEqual(42, try graph.execute(&.{}, &frames, &scratch, .{ .blocks = 128 }, &mem));
    if (tests.native) {
        try s.generate();
        const image = try s.finish();
        defer testing.allocator.free(image);
        try tests.execute(image, .{ .exited = 42 });
    }
}

test "binary128 truncates before checking signed integer bounds" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn cast(x: f128) i8 { return @intFromFloat(x); }
        \\export fn main() u8 { return @bitCast(cast(@bitCast(@as(u128, 0x7fff0000000000000000000000000001)))); }
    ;
    try s.begin(source, "main");
    var arena = std.heap.ArenaAllocator.init(s.gpa);
    defer arena.deinit();
    const job = while (try s.next(arena.allocator())) |job| {
        if (job.input.values[0].kind == .parameter) break job;
    } else return error.MissingFunction;
    const replay = try job.input.prepareReplay();
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    var cells: [128]memory.Cell = undefined;
    for (0..521) |i| {
        const n = @as(i16, @intCast(i)) - 260;
        const input = @as(f128, @floatFromInt(n)) / 2;
        const args: [2]u64 = @bitCast(input);
        var mem = memory.Memory.init(&cells);
        const result = replay.executeMemory(&args, &.{}, scratch, 16, &mem, &.{});
        if (std.math.cast(i8, @divTrunc(n, 2))) |value| {
            try testing.expectEqual(@as(u8, @bitCast(value)), try result);
        } else try testing.expectError(error.OutOfRange, result);
    }
    for ([_]f128{ 0x1p191, std.math.inf(f128), @bitCast(@as(u128, 0x7fff0000000000000000000000000001)) }) |input| {
        const args: [2]u64 = @bitCast(input);
        var mem = memory.Memory.init(&cells);
        try testing.expectError(error.Overflow, replay.executeMemory(&args, &.{}, scratch, 16, &mem, &.{}));
    }
    s.cancel();
    if (tests.native) {
        const trap = try s.compile(source, "main");
        defer testing.allocator.free(trap);
        try tests.execute(trap, .{ .signal = .ILL });
    }
}

test "extended float locals preserve payloads and snapshot both words before assignment" {
    try checkFloatProgram(
        \\fn flip(x: u128) u128 {
        \\    var f: f128 = @bitCast(x);
        \\    const old = f;
        \\    f = -f;
        \\    if (@TypeOf(f) != f128 or @as(u128, @bitCast(old)) != x) return 1;
        \\    return @bitCast(f);
        \\}
        \\fn magnitude(x: i80) u80 {
        \\    var f = @as(f80, @bitCast(x));
        \\    if (@as(i80, @bitCast(f)) != x) return 0;
        \\    f = @abs(f);
        \\    return @bitCast(f);
        \\}
        \\export fn main() u8 {
        \\    var zero: f80 = 0.0;
        \\    zero = -zero;
        \\    if (@as(u80, @bitCast(zero)) != 0x8000_0000000000000000) return 1;
        \\    if (flip(0x7fff800000000099_1122334455667788) != 0xffff800000000099_1122334455667788) return 2;
        \\    if (flip(0x8000000000000000_0000000000000000) != 0) return 3;
        \\    if (magnitude(-1) != 0x7fff_ffffffffffffffff) return 4;
        \\    return 42;
        \\}
    );
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.InvalidBitCast, s.begin("fn f(x:u128) u80 { var y:f80 = @bitCast(x); y = -y; return @bitCast(y); } export fn main() u8 { return @truncate(f(0)); }", "main"));
    try testing.expectError(error.InvalidBitCast, s.begin("fn f(x:u80) u128 { var y:f80 = @bitCast(x); y = -y; return @bitCast(y); } export fn main() u8 { return @truncate(f(0)); }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn main() u8 { var y:f80 = 0; y = -%y; return 0; }", "main"));
}

test "binary80 rounds at each operation and preserves type and bits across specialization" {
    try checkFloatProgram(from_bits ++
        \\fn sign(comptime T: type, comptime x: T) u8 {
        \\    if (@TypeOf(x) != T or @sizeOf(T) != 16) return 99;
        \\    return @intFromBool(1 / x < 0);
        \\}
        \\fn widthOf(comptime x: anytype) u8 { return @bitSizeOf(@TypeOf(x)); }
        \\fn payload(comptime x: f80) u8 { return @truncate(@as(u80, @bitCast(x))); }
        \\fn lanes(comptime T: type, comptime v: T) bool {
        \\    return 1 / v[0] < 0 and v[1] > 1 and @TypeOf(v[0]) == f80;
        \\}
        \\export fn main() u8 {
        \\    const exact: f80 = 0x1_0000_0000_0000_0000;
        \\    const rounded: f80 = @floatFromInt(0x1_0000_0000_0000_0001);
        \\    if (@TypeOf(rounded) != f80 or rounded != exact) return 1;
        \\    if (exact + 1 != exact or (exact + 3) - exact != 4) return 2;
        \\    const zero: f80 = 0;
        \\    const nan = zero / zero;
        \\    if (nan == nan) return 3;
        \\    const small: f80 = 7.5;
        \\    if (@as(i32, @intFromFloat(-small)) != -7 or @abs(-small) != small) return 4;
        \\    if (sign(f80, -0.0) != 1 or sign(f80, 0.0) != 0 or sign(f128, -0.0) != 1) return 5;
        \\    if (widthOf(small) != 80 or widthOf(@as(f128, small)) != 128) return 6;
        \\    const midpoint: f128 = 0x1.0000000000000001000000000001p0;
        \\    const above: f80 = @floatCast(midpoint);
        \\    if (above != 0x1.0000000000000002p0 or @as(f64, @floatCast(above)) != 1) return 7;
        \\    const tiny: f80 = 0x1p-16445;
        \\    if (tiny == 0 or tiny / 2 != 0) return 8;
        \\    if (payload(fromBits(f80, 0x7fff_c000000000000001)) != 1) return 9;
        \\    if (payload(fromBits(f80, 0x7fff_c000000000000002)) != 2) return 10;
        \\    const decimal: f80 = 0.1;
        \\    if (decimal != 0.1 or decimal == @as(f128, 0.1)) return 11;
        \\    const n: u128 = 0x1_0000_0000_0000_0001;
        \\    if (rounded == n or @as(f80, @floatFromInt(n)) != exact) return 12;
        \\    if (payload(@floatFromInt(0x80000000000000008000000000000001)) != 0) return 13;
        \\    if (!lanes(@Vector(2, f80), .{ -0.0, 0x1.0000000000000002p0 })) return 14;
        \\    return 42;
        \\}
    );
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn main() u8 {
        \\    const x: f80 = 0x1_0000_0000_0000_0001;
        \\    return @intFromBool(x != 0);
        \\}
    , "main"));
}

test "binary128 constants round explicit conversions but reject lossy coercion" {
    try checkFloatProgram(
        \\export fn main() u8 {
        \\    const exact: f128 = 0x2_0000_0000_0000_0000_0000_0000_0000;
        \\    const rounded: f128 = @floatFromInt(0x2_0000_0000_0000_0000_0000_0000_0001);
        \\    if (@TypeOf(rounded) != f128 or rounded != exact) return 1;
        \\    if (exact + 1 != exact or (exact + 3) - exact != 4) return 2;
        \\    const zero: f128 = 0;
        \\    const nan = zero / zero;
        \\    if (nan == nan) return 3;
        \\    const small: f128 = 7.5;
        \\    if (@as(i32, @intFromFloat(-small)) != -7 or @abs(-small) != small) return 4;
        \\    return 42;
        \\}
    );
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn main() u8 {
        \\    const x: f128 = 0x2_0000_0000_0000_0000_0000_0000_0001;
        \\    return @intFromBool(x != 0);
        \\}
    , "main"));
}

test "binary16 widens for mixed comparisons at runtime and comptime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check() u8 {
        \\    var x: f16 = 1234.0;
        \\    _ = &x;
        \\    if (@as(f32, 1234.0) != x) return 1;
        \\    if (@as(f64, 1234.0) != x) return 2;
        \\    if (@as(f128, 1234.0) != x) return 3;
        \\    if (x >= @as(f128, 1234.0 + 0x1p-90)) return 4;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    if (comptime check() != 42) return 5;
        \\    return check();
        \\}
    , "start", 42);
}

test "binary16 keeps its identity and rounds at each operation" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn half(x: anytype) bool {
        \\    const T = @TypeOf(x);
        \\    return T == f16 and @bitSizeOf(T) == 16 and @sizeOf(T) == 2 and @typeInfo(T).float.bits == 16;
        \\}
        \\fn delta(x: f16, y: f16) f16 { return (x + y) - x; }
        \\fn check(n: u16, d: f64) u8 {
        \\    var x: f16 = @floatFromInt(n);
        \\    x += 1;
        \\    if (!half(x) or half(d)) return 1;
        \\    if (@as(u16, @intFromFloat(x)) != 2048) return 2;
        \\    if (@as(u16, @bitCast(delta(x, 1))) != 0) return 3;
        \\    if (@as(u16, @bitCast(@as(f16, @floatCast(d)))) != 0x3c01) return 4;
        \\    if (@TypeOf(x, d) != f64 or @TypeOf(@as(f32, 1), x) != f32) return 5;
        \\    return 42;
        \\}
        \\export fn answer() u8 { return check(2048, 0x1.0020000000001p0); }
    , "answer", 42);
    try testing.expectError(error.TypeMismatch, s.begin("fn bad(x: f32) f16 { return x; } export fn answer() u16 { return @bitCast(bad(1)); }", "answer"));
}

test "binary16 arithmetic distinguishes propagated and synthesized NaNs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(x: f16, y: f16, z: f16) u8 {
        \\    if (@as(u16, @bitCast(x - y)) != 0xfe01) return 1;
        \\    if (@as(u16, @bitCast(y + z)) != 0x7e01) return 2;
        \\    if (@as(u16, @bitCast(x / x)) != 0x7e00) return 3;
        \\    if (@as(u16, @bitCast(z * x)) != 0xfe22) return 4;
        \\    return 42;
        \\}
        \\export fn answer() u8 { return check(0, @bitCast(@as(u16, 0x7c01)), @bitCast(@as(u16, 0xfe22))); }
    , "answer", 42);
}

test "native binary16 narrowing rounds both neighbors of every midpoint" {
    inline for (.{ f32, f64 }, .{ u32, u64 }) |F, U| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try s.begin("export fn f(raw: " ++ @typeName(U) ++ ") u16 { const x: " ++ @typeName(F) ++ " = @bitCast(raw); return @bitCast(@as(f16, @floatCast(x))); } export fn start() u8 { return @truncate(f(0)); }", "start");
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const page = try numeric.mapLeaf((try s.next(arena.allocator())).?);
        defer std.posix.munmap(page);
        const run: *const fn (U) callconv(.c) u16 = @ptrCast(page.ptr);
        for (0..0x7c00) |i| {
            const lo: u16 = @intCast(i);
            const a: F = @as(f16, @bitCast(lo));
            const b: F = if (lo == 0x7bff) 65536 else @as(f16, @bitCast(lo + 1));
            const mid: U = @bitCast((a + b) / 2);
            for ([_]U{ mid - 1, mid, mid + 1 }) |raw| {
                const expected: u16 = @bitCast(@as(f16, @floatCast(@as(F, @bitCast(raw)))));
                try testing.expectEqual(expected, run(raw));
                try testing.expectEqual(expected | 0x8000, run(raw | (1 << (@bitSizeOf(U) - 1))));
            }
        }
    }
}

test "binary16 casts and unary operations agree in replay and machine code on every encoding" {
    inline for (.{ "@as(f32, @floatCast(x))", "@as(f64, @floatCast(x))", "@sqrt(x)", "@ceil(x)", "@floor(x)", "@trunc(x)", "@round(x)" }, 0..) |expr, i| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        const U = if (i == 0) u32 else if (i == 1) u64 else u16;
        try s.begin("export fn f(raw: u16) " ++ @typeName(U) ++ " { const x: f16 = @bitCast(raw); return @bitCast(" ++ expr ++ "); } export fn start() u8 { return @truncate(f(0)); }", "start");
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const job = (try s.next(arena.allocator())).?;
        const replay = try job.input.prepareReplay();
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        const page = try numeric.mapLeaf(job);
        defer std.posix.munmap(page);
        const run: *const fn (u16) callconv(.c) U = @ptrCast(page.ptr);
        for (0..65536) |raw| {
            const bits: u16 = @intCast(raw);
            const x: f16 = @bitCast(bits);
            // The host may have F16C, whose signaling NaN behavior differs
            // from Zig's software helpers on the x86-64-v2 target.
            const expected: U = if (std.math.isNan(x)) switch (i) {
                0 => (@as(u32, bits & 0x8000) << 16) | 0x7f800000 | (@as(u32, bits & 1023) << 13),
                1 => (@as(u64, bits & 0x8000) << 48) | 0x7ff0000000000000 | (@as(u64, bits & 1023) << 42),
                2 => 0x7e00,
                6 => bits | 0x200,
                else => bits,
            } else switch (i) {
                0 => @bitCast(@as(f32, x)),
                1 => @bitCast(@as(f64, x)),
                2 => if (x < 0) 0x7e00 else @bitCast(@sqrt(x)),
                3 => @bitCast(@ceil(x)),
                4 => @bitCast(@floor(x)),
                5 => @bitCast(@trunc(x)),
                6 => @bitCast(@round(x)),
                else => unreachable,
            };
            try testing.expectEqual(@as(u64, expected), try replay.execute(&.{bits}, &.{}, scratch, 1));
            try testing.expectEqual(expected, run(bits));
        }
    }
}

test "half type and typed value specializations stay distinct across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn width(comptime F: type) u16 {
        \\    if (@sizeOf(F) != @alignOf(F)) unreachable;
        \\    if (@bitSizeOf(F) != @sizeOf(F) * 8) unreachable;
        \\    return @typeInfo(F).float.bits;
        \\}
        \\fn identity(comptime x: anytype) u16 {
        \\    return width(@TypeOf(x));
        \\}
        \\export fn start() u16 {
        \\    if (@TypeOf(@as(f16, 0), @as(f32, 0)) != f32) unreachable;
        \\    return identity(@as(T, 0)) + identity(@as(f16, 0)) + width(f32);
        \\}
    ;
    try tests.checkSource(&s, "const T = f16;\n" ++ source, "start", 64);
    try tests.checkSource(&s, "const T = f32;\n" ++ source, "start", 80);
    try testing.expectEqual(3, s.committed.?.reused);
    try tests.checkSource(&s, "const T = f16;\n" ++ source, "start", 64);
    try testing.expectEqual(3, s.committed.?.reused);
}

test "repeated closed calls fit both expansion and graph budgets" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    // Each scalar demand expands two bodies, and each vector lane needs
    // a wrapper and its callees. Either path alone used to exhaust 1024.
    const source =
        \\inline fn make(comptime T: type) T { return inner(T); }
        \\inline fn inner(comptime T: type) T {
        \\    if (T == f80) return 0x1.0000000000000002p0;
        \\    if (T == f128) return 0x1.0000000000000000000000000003p0;
        \\    return 7;
        \\}
        \\fn low(comptime T: type, comptime x: T) u8 {
        \\    return @truncate(@as(@Int(.unsigned, @bitSizeOf(T)), @bitCast(x)));
        \\}
        \\fn score(comptime T: type, comptime v: T) u8 { return @intFromFloat(v[0]); }
        \\export fn start() u8 {
        \\    @setEvalBranchQuota(5000);
        \\    inline for (0..513) |_| {
        \\        if (make(f32) != 7) return 1;
        \\        if (score(@Vector(1, f32), .{make(f32)}) != 7) return 2;
        \\        if (low(f80, make(f80)) != 1) return 3;
        \\        if (low(f128, make(f128)) != 3) return 4;
        \\    }
        \\    return 42;
        \\}
    ;
    const image = try s.compile(source, "start");
    defer s.gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "closed calls keep imported dependencies, float bits and evaluation mode" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const value = @import("lib.zig").value;
        \\fn score(comptime T: type, comptime v: T) u8 { return @intFromFloat(v[0]); }
        \\export fn start() u8 {
        \\    const a: u32 = @bitCast(value(f32));
        \\    const b: u32 = @bitCast(value(f32));
        \\    if (a != b or value(f16) != 3) return 99;
        \\    const x = score(@Vector(1, f32), .{value(f32)});
        \\    return @as(u8, @truncate(b >> 31)) + x;
        \\}
    };
    const lib =
        \\pub inline fn value(comptime T: type) T {
        \\    if (@inComptime()) return 7;
        \\    if (T == f16) return 3;
        \\    return
    ;
    for ([_][:0]const u8{ lib ++ " -0.0; }", lib ++ " 0.0; }", lib ++ " -0.0; }" }, [_]u8{ 8, 7, 8 }) |bytes, expected| {
        try tests.checkFiles(&s, &.{ root, .{ .path = "lib.zig", .bytes = bytes } }, "start", expected);
        try testing.expect(s.committed.?.units.get("start").?.evaluated);
    }
    try testing.expectError(error.PrivateFunction, s.beginFiles(&.{ root, .{ .path = "lib.zig", .bytes = "inline fn value(comptime T: type) T { return 0; }" } }, "start"));
}

test "a constant float result cannot hide a runtime store" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var count: u8 = 0;
        \\inline fn bump(comptime T: type) T { count += 1; return 7; }
        \\export fn start() u8 {
        \\    const a = bump(f32);
        \\    const b = bump(f32);
        \\    return @as(u8, @intFromFloat(a + b)) + count;
        \\}
    , "start", 16);
}

test "closed calls preserve each inline compile log" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.ComptimeError, s.begin(
        \\inline fn make(comptime T: type) T { @compileLog(42); return 7; }
        \\export fn start() u8 {
        \\    const a = make(f32);
        \\    const b = make(f32);
        \\    return @intFromFloat(a + b);
        \\}
    , "start"));
    try testing.expectEqualStrings("@as(comptime_int, 42)\n@as(comptime_int, 42)\n", s.diagnostic.?.compile_log);
}

test "closed calls still charge each expansion's branches" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "inline fn make(comptime T: type) T { inline for (0..";
    const suffix =
        \\) |_| {} return 7; }
        \\export fn start() u8 {
        \\    const a = make(f32);
        \\    const b = make(f32);
        \\    inline for (0..1) |_| {}
        \\    return @intFromFloat(a + b);
        \\}
    ;
    // Each call costs one branch in addition to the loop it expands.
    try tests.checkSource(&s, prefix ++ "498" ++ suffix, "start", 14);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ "499" ++ suffix, "start"));
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ "500" ++ suffix, "start"));
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ "501" ++ suffix, "start"));
}

test "typed comptime float parameters force nested calls before conversion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn step(x: f16) f16 {
        \\    if (!@inComptime()) unreachable;
        \\    return x + 0.0625;
        \\}
        \\fn convert(comptime T: type, comptime x: T) i8 { return @intFromFloat(x); }
        \\export fn start() u8 {
        \\    if (convert(f16, step(step(-128))) != -127) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "inferred comptime float arguments share the caller's quota" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn count(n: u16) f32 {
        \\    if (!@inComptime()) unreachable;
        \\    var i: u16 = 0;
        \\    while (i < n) : (i += 1) {}
        \\    return @floatFromInt(i);
        \\}
        \\fn bits(comptime x: anytype) u32 { return @bitCast(x); }
        \\export fn start() u32 { return bits(comptime @max(count(998), count(
    ;
    try tests.checkSource(&s, source ++ "0))); }", "start", @as(u32, @bitCast(@as(f32, 998))));
    try testing.expectError(error.BranchQuotaExceeded, s.begin(source ++ "1))); }", "start"));
}

test "half literals and casts round once at normal and subnormal ties" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const above: f16 = 0x1.00200000000000000001p0;
        \\const sub: f16 = @floatCast(@as(f64, 0x1.0000000000001p-25));
        \\fn convert(comptime T: type, x: f64) T { return @floatCast(x); }
        \\export fn start() u8 {
        \\    if (@as(u16, @bitCast(above)) != 0x3c01) return 1;
        \\    if (@as(u16, @bitCast(sub)) != 1) return 2;
        \\    if (@as(u16, @bitCast(@as(f16, 0x1.002p0))) != 0x3c00) return 3;
        \\    if (@as(u16, @bitCast(@as(f16, 0x1.006p0))) != 0x3c02) return 4;
        \\    if (@as(u16, @bitCast(@as(f16, -0x1p-25))) != 0x8000) return 5;
        \\    if (@as(u16, @bitCast(@as(f16, 0x1.ffcp-15))) != 0x400) return 6;
        \\    if (@as(u16, @bitCast(@as(f16, @floatFromInt(65520)))) != 0x7c00) return 7;
        \\    const x: f16 = @floatCast(@as(f32, 0x1.8p-24));
        \\    if (@as(u16, @bitCast(x)) != 2 or @as(f32, x) != 0x1p-23) return 8;
        \\    if (@as(f16, 1) + 0x1p-11 != 1) return 9;
        \\    if (@round(@as(f16, -2.5)) != -3) return 10;
        \\    const nan: f16 = @bitCast(@as(u16, 0xfd23));
        \\    if (@as(u16, @bitCast(@abs(nan))) != 0x7d23) return 11;
        \\    const y = comptime convert(f16, 0x1.0020000000001p0);
        \\    if (@as(u16, @bitCast(y)) != 0x3c01) return 12;
        \\    return 42;
        \\}
    , "start", 42);
}

test "float abs clears only the sign across scalar replay, comptime and runtime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const magnitude = @abs(@as(f32, @bitCast(raw)));
        \\fn infinity() f64 { return @bitCast(@as(u64, 0xfff0000000000000)); }
        \\fn check(bits: u64) u8 {
        \\    const x: f64 = @bitCast(bits);
        \\    if (@as(u64, @bitCast(@abs(x))) != 0x7ff8000000001234) return 1;
        \\    const inf = comptime @abs(infinity());
        \\    if (@as(u64, @bitCast(inf)) != 0x7ff0000000000000) return 2;
        \\    const zero: f32 = comptime @abs(-0.0);
        \\    if (@as(u32, @bitCast(zero)) != 0) return 3;
        \\    const nan = comptime @abs(@as(f32, @bitCast(@as(u32, 0xffc01234))));
        \\    if (@as(u32, @bitCast(nan)) != 0x7fc01234) return 4;
        \\    return topByte();
        \\}
        \\fn topByte() u8 { return @truncate(@as(u32, @bitCast(magnitude)) >> 24); }
        \\export fn start() u8 { return check(0xfff8000000001234); }
    ;
    try tests.checkSource(&s, "const raw: u32 = 0xffc01234;\n" ++ source, "start", 127);
    try tests.checkSource(&s, "const raw: u32 = 0x7fc01234;\n" ++ source, "start", 127);
    try testing.expectEqual(2, s.committed.?.reused);
    try tests.checkSource(&s, "const raw: u32 = 0x80000000;\n" ++ source, "start", 0);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "factory methods specialize a captured float result independently of the sign" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const source =
        \\fn Make(comptime T: type) type {
        \\    return struct {
        \\        pub fn get(comptime sign: enum { pos, neg }) T {
        \\            const U = @Int(.unsigned, @bitSizeOf(T));
        \\            const x: T = @bitCast(@as(U, 0x7f800000));
        \\            if (sign == .neg) return -x;
        \\            return x;
        \\        }
        \\    };
        \\}
        \\const A = Make(f32);
        \\const B = Make(f64);
        \\export fn start() u8 {
        \\    if (@as(u32, @bitCast(A.get(.pos))) != 0x7f800000) return 1;
        \\    if (@as(u32, @bitCast(A.get(.neg))) != 0xff800000) return 2;
        \\    if (@as(u64, @bitCast(B.get(.neg))) != 0x800000007f800000) return 3;
        \\    if (@as(u64, @bitCast(B.get(.pos))) != 0x7f800000) return 4;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    try tests.checkSource(&s, "const moved = 0;\n" ++ source, "start", 42);
    try testing.expectEqual(5, s.committed.?.reused);
}

test "an anytype call infers the width of a float operation through a type switch" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const source =
        \\fn input(comptime T: type) T {
        \\    return switch (T) {
        \\        f16 => unreachable,
        \\        else => @as(T, raw),
        \\    };
        \\}
        \\fn matches(x: anytype, bits: u64) bool {
        \\    const T = @TypeOf(x);
        \\    const U = @Int(.unsigned, @typeInfo(T).float.bits);
        \\    return @as(U, @bitCast(x)) == bits;
        \\}
        \\export fn start() u8 {
        \\    if (!matches(@sqrt(input(f32)), 0x80000000)) return 1;
        \\    if (!matches(@sqrt(input(f64)), 0x8000000000000000)) return 2;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, "const raw = -0.0;\n" ++ source, "start", 42);
    try tests.checkSource(&s, "const raw = 0.0;\n" ++ source, "start", 1);
    try testing.expectEqual(3, s.committed.?.reused);
}

test "reified bit widths and typed comptime arguments retain float identity and payload" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s, from_bits ++
        \\fn negative(x: anytype) bool {
        \\    return switch (@typeInfo(@TypeOf(x))) {
        \\        .float => |f| @as(@Int(.signed, f.bits), @bitCast(x)),
        \\        else => unreachable,
        \\    } < 0;
        \\}
        \\export fn start() u8 {
        \\    const a = fromBits(f32, @as(u32, 0xffffffff));
        \\    const b = fromBits(f64, @as(u64, 0xffffffffffffffff));
        \\    if (@TypeOf(a) != f32 or @TypeOf(b) != f64 or @TypeOf(a, b) != f64) return 1;
        \\    if (@as(u32, @bitCast(a)) != 0xffffffff or @as(u64, @bitCast(b)) != 0xffffffffffffffff) return 2;
        \\    if (!negative(a) or negative(-b)) return 3;
        \\    return 42;
        \\}
    , "start", 42);
    const prefix = from_bits ++ "export fn start() u8 { _ = fromBits(";
    inline for (.{ "f32, -1", "f32, 1 << 32", "f64, 1 << 64" }) |args| {
        try testing.expectError(error.OutOfRange, s.begin(prefix ++ args ++ "); return 0; }", "start"));
    }
    try testing.expectError(error.RuntimeArgument, s.begin(from_bits ++
        \\fn convert(x: u32) u32 { return @bitCast(fromBits(f32, x)); }
        \\export fn start() u32 { return convert(0); }
    , "start"));
}

test "nonfinite comparisons preserve unordered results and both operand orders" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s, from_bits ++
        \\fn probe(i: u64) u8 {
        \\    const inf = comptime fromBits(f32, 0x7f800000);
        \\    const neg = comptime -fromBits(f64, 0x7ff0000000000000);
        \\    const nan = comptime fromBits(f32, 0x7f800000) * 0;
        \\    if (!(i < inf) or !(neg <= i) or i == inf) return 1;
        \\    if (nan >= i or i < nan or !(nan != i)) return 2;
        \\    if (@TypeOf(nan) != f32 or nan == nan) return 3;
        \\    return 42;
        \\}
        \\export fn start() u8 { return probe(0xffffffffffffffff); }
    , "start", 42);
}

test "nonfinite facts prune branches without dropping runtime operands" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, from_bits ++
        \\fn bump(n: *u8) f32 { n.* += 1; return 2; }
        \\fn probe(i: i32, x: f32) u8 {
        \\    const nan = fromBits(f32, 0xffc00001);
        \\    const neg = fromBits(f128, 0xffff000000000000_0000000000000000);
        \\    var count: u8 = 40;
        \\    if (bump(&count) <= nan) comptime unreachable;
        \\    if (!(nan != bump(&count))) comptime unreachable;
        \\    if (neg >= i) comptime unreachable;
        \\    if (!(i > neg)) comptime unreachable;
        \\    if (x == fromBits(f32, 0x7f800000)) return count;
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    const finite = comptime probe(1, 2);
        \\    return finite + probe(-1, fromBits(f32, 0x7f800000));
        \\}
    , "start", 42);
}

test "comptime float vector captures preserve distinct lanes and unordered results" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, from_bits ++
        \\fn check(x: f32, y: f32) void { if (x == x or y != 6) unreachable; }
        \\export fn start() u8 {
        \\    const a: @Vector(2, f32) = .{ 0, 3 };
        \\    const b: @Vector(2, f32) = .{ fromBits(f32, 0x7fc00001), 2 };
        \\    comptime check(@divFloor(a, b)[0], (a * b)[1]);
        \\    return 42;
        \\}
    , "start", 42);
}

test "scalar math coerces before rounding and preserves folded and runtime bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const tie: f32 = @round(0x1.ffffffp-2);
        \\const root: f64 = @sqrt(2.0);
        \\const snan: f32 = @bitCast(@as(u32, 0x7f800123));
        \\const folded = @floor(snan);
        \\const zero: f64 = @ceil(-0.25);
        \\fn check(x: f32, y: f64) u8 {
        \\    const down: f32 = @floor(x);
        \\    const up: f64 = @ceil(y);
        \\    const whole: f64 = @trunc(y);
        \\    const nearest: f64 = @round(y);
        \\    const r: f64 = @sqrt(-y);
        \\    if (@as(u32, @bitCast(down)) != 0x7fc00123) return 1;
        \\    if (up != -2 or whole != -2 or nearest != -3) return 2;
        \\    if (@as(u64, @bitCast(r)) != 0x3ff94c583ada5b53) return 3;
        \\    return 0;
        \\}
        \\export fn answer() u8 {
        \\    if (tie != 1 or @as(u64, @bitCast(root)) != 0x3ff6a09e667f3bcd) return 4;
        \\    if (@as(u32, @bitCast(folded)) != 0x7f800123) return 5;
        \\    if (@as(u64, @bitCast(zero)) != 0x8000000000000000) return 6;
        \\    const below = 0x1.ffffffp-2;
        \\    const rounded = comptime @round(below);
        \\    const typed: f32 = comptime @round(below);
        \\    if (rounded != 0 or typed != 1) return 7;
        \\    const nested = comptime @sqrt(@abs(@floor(@as(f64, -3.25))));
        \\    if (nested != 2) return 8;
        \\    return check(snan, -2.5);
        \\}
    , "answer", 0);
}

test "inline comptime integer helpers check the float tag before selecting a width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const lib: Session.Source = .{ .path = "lib.zig", .bytes =
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\pub inline fn exponent(comptime T: type) comptime_int {
        \\    comptime check(@typeInfo(T) == .float);
        \\    return switch (@typeInfo(T).float.bits) {
        \\        16 => 5, 32 => 8, 64 => 11, 80, 128 => 15, else => @compileError("bad width"),
        \\    };
        \\}
        \\pub inline fn mantissa(comptime T: type) comptime_int {
        \\    const fields = @typeInfo(T).float;
        \\    return switch (fields.bits) {
        \\        16 => 10, 32 => 23, 64 => 52, 80 => 64, 128 => 112, else => @compileError("bad width"),
        \\    };
        \\}
    };
    inline for (.{ f32, u32, f64, f16, f80, f128, f32 }) |T| {
        const root: Session.Source = .{ .path = "root.zig", .bytes = std.fmt.comptimePrint(
            \\const lib = @import("lib.zig");
            \\export fn answer() u16 {{ return lib.exponent({s}) * 100 + lib.mantissa({s}); }}
        , .{ @typeName(T), @typeName(T) }) };
        const files = [_]Session.Source{ root, lib };
        if (T != u32) {
            try tests.checkFiles(&s, &files, "answer", std.math.floatExponentBits(T) * 100 + std.math.floatMantissaBits(T));
        } else {
            try testing.expectError(error.ReachedUnreachable, s.beginFiles(&files, "answer"));
        }
    }
}

test "float captures expose bits but no integer signedness" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn answer() u16 {
        \\    return switch (@typeInfo(f64)) { .float => |info| info.bits, else => @compileError("bad tag") };
        \\}
    , "answer", 64);
    try testing.expectError(error.UnsupportedExpression, s.begin("export fn answer() u8 { return @intFromBool(@typeInfo(f32).float.signedness == .signed); }", "answer"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn answer() u16 { return @typeInfo(f32).int.bits; }", "answer"));
}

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

test "imported float reads replay by width and bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\const n = lib.value;
        \\export fn answer() u8 {
        \\    const bits: u32 = @bitCast(n);
        \\    if (bits == 0x80000000) return 1;
        \\    if (bits == 0x7fc01234) return 2;
        \\    if (bits == 0x7fc01235) return 3;
        \\    return 0;
        \\}
    ;
    for ([_][:0]const u8{
        "pub const value: f32 = 0.0;",
        "pub const value: f32 = -0.0;",
        "pub const value = @as(f32, -0.0);",
        "pub const value: f32 = @bitCast(@as(u32, 0x7fc01234));",
        "pub const value: f32 = @bitCast(@as(u32, 0x7fc01234)); // same",
        "pub const value: f32 = @bitCast(@as(u32, 0x7fc01235));",
    }, [_]u8{ 0, 1, 1, 2, 2, 3 }, [_]usize{ 0, 0, 1, 0, 1, 0 }) |lib, expected, reused| {
        const files = [_]Session.Source{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = lib } };
        try tests.checkFiles(&s, &files, "answer", expected);
        try testing.expectEqual(reused, s.committed.?.reused);
    }
}

test "changing only the imported float width invalidates arithmetic" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\export fn answer() u8 { return @intFromFloat(lib.n + 16777216 + 1 - 16777216); }
    ;
    for ([_][:0]const u8{ "pub const n: f32 = 0;", "pub const n: f64 = 0;" }, 0..) |lib, index| {
        const files = [_]Session.Source{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = lib } };
        try tests.checkFiles(&s, &files, "answer", @intCast(index));
        try testing.expectEqual(0, s.committed.?.reused);
    }
}

test "root floats round at the declared width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const x = 0x1.0000010000000001p0;
        \\const y: f32 = x;
        \\const z: f64 = 0x1.0000000000001p0;
        \\const a = @as(f32, 16777216) + 1.0 - 16777216;
        \\const narrowed: f32 = @floatCast(z);
        \\const exact = narrowed == 1.0 and z > narrowed;
        \\const zero: f64 = -a;
        \\const sign: i64 = @bitCast(zero);
        \\const rounded: f32 = @floatFromInt(16777217);
        \\export fn answer() u8 {
        \\    if (@as(u32, @bitCast(y)) != 0x3f800001) return 1;
        \\    if (@as(u64, @bitCast(z)) != 0x3ff0000000000001) return 2;
        \\    if (!exact or sign != -0x8000000000000000 or rounded != 16777216) return 3;
        \\    return @intFromFloat(a);
        \\}
    , "answer", 0);
}

test "root float constants reject lossy coercions and invalid operations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const use = "export fn answer() u8 { return @intFromFloat(n); }";
    try testing.expectError(error.TypeMismatch, s.begin("const n: f32 = 16777217;" ++ use, "answer"));
    try testing.expectError(error.TypeMismatch, s.begin("const n: f32 = @as(f64, 0x1.0000000000001p0);" ++ use, "answer"));
    try testing.expectError(error.InvalidBitCast, s.begin("const n: f64 = @bitCast(@as(u32, 0));" ++ use, "answer"));
    try testing.expectError(error.UnsupportedExpression, s.begin("const n = @as(f32, 1) +% 2;" ++ use, "answer"));
    try testing.expectError(error.DivisionByZero, s.begin("const n = 1.0 / -0.0;" ++ use, "answer"));
}

test "generic tuples preserve a bitcast's type and bits through private calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn first(x: anytype) u8 {
        \\    comptime { if (@TypeOf(x[0]) != f32 or @TypeOf(x[1]) != f64) @compileError("wrong field type"); }
        \\    if (@as(u64, @bitCast(x[1])) != 0x8000000000000000) return 0;
        \\    return @intFromFloat(x[0]);
        \\}
        \\export fn main() u8 {
        \\    return first(.{ @as(f32, 1), @as(f64, @as(f32, @bitCast(@as(u32, 0x80000000)))) });
        \\}
    , "main", 1);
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
        try tests.checkFiles(&s, &files, "answer", expected);
        try testing.expectEqual(reused, s.committed.?.reused);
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
    try tests.checkSource(&s, "export fn answer() u8 { return @intFromFloat(1); }", "answer", 1);
    try testing.expectError(error.TypeMismatch, s.begin("export fn answer() u8 { return @intFromFloat(@as(u8, 1)); }", "answer"));
    const trap = try s.compile(prefix ++ "f(0x43800000); }", "answer");
    defer testing.allocator.free(trap);
    if (tests.native) try tests.execute(trap, .{ .signal = .ILL });
}

test "known numbers cross the integer carrier limit without changing precision or type" {
    try checkFloatProgram(
        \\const root: comptime_float = @floatFromInt(42);
        \\const result: comptime_int = @intFromFloat(root);
        \\fn round(comptime F: type, x: F) i10 { return @round(x); }
        \\fn exact(x: i12) f16 { return x; }
        \\fn differs(comptime x: comptime_float) bool { return x != 1; }
        \\fn asFloat(comptime x: i200) comptime_float { return @floatFromInt(x); }
        \\export fn main() u8 {
        \\    const min: i200 = @intFromFloat(-0x1p199);
        \\    if (min != -1 << 199 or @as(f128, @floatFromInt(min)) != -0x1p199) return 1;
        \\    const high: u200 = (1 << 190) + (1 << 77);
        \\    if (@as(f128, @floatFromInt(high)) != 0x1p190) return 2;
        \\    if (@as(f128, @floatFromInt((1 << 190) + (3 << 77))) != 0x1.0000000000000000000000000002p190) return 3;
        \\    const x = @as(comptime_int, @intFromFloat(0x1p200));
        \\    const y: comptime_float = x;
        \\    if (@TypeOf(y) != comptime_float or y != 0x1p200) return 4;
        \\    if (round(comptime_float, -1.5) != -2 or round(comptime_float, 2.5) != 3) return 5;
        \\    if (exact(-2048) != -2048.0 or @as(i10, @intFromFloat(-512.9)) != -512) return 6;
        \\    const above = (1 << 190) + (1 << 137) + 1;
        \\    if (@as(f64, @floatFromInt(above)) != 0x1p190) return 7;
        \\    if (@as(f64, @floatCast(above)) != 0x1.0000000000001p190) return 8;
        \\    const above80 = (1 << 190) + (1 << 126) + 1;
        \\    if (@as(f80, @floatFromInt(above80)) != 0x1p190) return 9;
        \\    if (@as(f80, @floatCast(above80)) != 0x1.0000000000000002p190) return 10;
        \\    if (differs(@floatFromInt(1)) or !differs(0x1.0000000000000000000000000001p0)) return 11;
        \\    if (asFloat(min) != -0x1p199) return 12;
        \\    return result;
        \\}
    );
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn answer() u8 { const x = ";
    const suffix = "; return @intFromBool(x == 0); }";
    inline for (.{ "@as(i200, @intFromFloat(0x1p199))", "@as(u200, @intFromFloat(-1.0))", "@as(u0, @intFromFloat(1.0))", "@as(i10, @intFromFloat(-513.0))" }) |expr| {
        try testing.expectError(error.OutOfRange, s.begin(prefix ++ expr ++ suffix, "answer"));
    }
    inline for (.{ "@as(f128, (1 << 190) + 1)", "@as(comptime_float, (1 << 190) + 1)", "@as(i8, 12.25)" }) |expr| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ expr ++ suffix, "answer"));
    }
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

test "C float arguments follow their declared slots across a reordered call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\extern fn leaf(u32, f64, f32) callconv(.c) f32;
        \\export fn relay(a: f32, b: u32, c: f64) callconv(.c) f64 { return @as(f64, leaf(b, c, a)) + c; }
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    try testing.expect(f.floats.?.result);
    try testing.expectEqual(0b101, f.floats.?.args.mask);
    for (f.values) |v| if (v.kind == .call) {
        try testing.expect(v.kind.call.abi.floats.result);
        try testing.expectEqual(0b110, v.kind.call.abi.floats.args.mask);
        return;
    };
    return error.MissingCall;
}

test "stored C callbacks and computed extern addresses share float slots and reflection" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\export fn leaf(n: u32, x: f64) f64 { return x - @as(f64, @floatFromInt(n)); }
        \\fn local(n: u32, x: f64) callconv(.c) f64 { return x + @as(f64, @floatFromInt(n)); }
        \\const Ops = struct { call: *const fn (u32, f64) callconv(.c) f64 };
        \\fn Id(comptime T: type) type { return T; }
        \\export fn start() u8 {
        \\    const external = @extern(*const fn (u32, Id(f64)) callconv(.c) Id(f64), .{ .name = "leaf" });
        \\    const ops = Ops{ .call =
    ;
    const tail =
        \\    };
        \\    const saved = ops.call;
        \\    if (@TypeOf(saved) != @TypeOf(external)) return 1;
        \\    return @intFromFloat(saved(7, 35.5));
        \\}
    ;
    for ([_][:0]const u8{ body ++ "local" ++ tail, body ++ "external" ++ tail }, [_]u8{ 42, 28 }) |source, expected| {
        const image = try s.compile(source, "start");
        defer testing.allocator.free(image);
        try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "start", expected, image);
        if (tests.native) try tests.execute(image, .{ .exited = expected });
    }
}

test "@extern resolves a computed name and calls the exported C signature" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\export fn adjust(n: u32, x: f64, y: f32) f64 { return x - y + @as(f64, @floatFromInt(n)); }
        \\fn Id(comptime T: type) type { return T; }
        \\fn invoke(comptime T: type) u8 {
        \\    const f = @extern(*const fn (u32, Id(T), f32) callconv(.c) Id(T), .{
        \\        .name = switch (Id(T)) { f64 => "ad" ++ "just", else => "wrong" },
        \\        .library_name = switch (@import("builtin").object_format) { .coff => "other", else => null },
        \\    });
        \\    return @intFromFloat(f(7, 39.5, 4.5));
        \\}
        \\export fn start() u8 { return invoke(f64); }
    ;
    const image = try s.compile(source, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "extern math selects the smallest retained runtime across revisions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const address =
        \\export fn start() u8 {
        \\    const f = @extern(*const fn (f80) callconv(.c) f80, .{ .name = "__floorx" });
        \\    return @intFromBool(@intFromPtr(f) != 0);
        \\}
    ;
    const half =
        \\export fn start() u8 {
        \\    const f = @extern(*const fn (f16) callconv(.c) f16, .{ .name = "__floorh" });
        \\    return @intFromBool(f(-2.25) == -3);
        \\}
    ;
    const scalar =
        \\extern fn cos(x: f64) f64;
        \\export fn start() u8 { return @intFromBool(cos(0) == 1); }
    ;
    const unrelated =
        \\export fn __floorxy() u8 { return 1; }
        \\export fn start() u8 {
        \\    const f = @extern(*const fn () callconv(.c) u8, .{ .name = "__floorxy" });
        \\    return f();
        \\}
    ;
    inline for (.{ address, half, scalar, unrelated }, .{ .unary, .unary, .scalar, .none }) |source, expected| {
        const image = try s.compile(source, "start");
        defer testing.allocator.free(image);
        try testing.expectEqual(expected, s.committed.?.math);
        if (tests.native) try tests.execute(image, .{ .exited = 1 });
    }
}

test "@extern passes binary16 in an XMM slot and preserves the returned bits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\export fn flip(x: f16) f16 { return -x; }
        \\export fn start() u8 {
        \\    const f = @extern(*const fn (f16) callconv(.c) f16, .{ .name = "flip", .linkage = .strong });
        \\    return @intFromBool(@as(u16, @bitCast(f(1.5))) == 0xbe00);
        \\}
    ;
    const image = try s.compile(source, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 1 });
}

test "@extern keeps undefined symbols, libraries and linkage distinct" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn start() u8 { const f = @extern(*const fn () callconv(.c) u8, .{ .name = ";
    const suffix = " }); return f(); }";
    try testing.expectError(error.MissingSymbol, s.compile(prefix ++ "\"absent\"" ++ suffix, "start"));
    try testing.expectError(error.ArgumentCount, s.begin(prefix ++ "\"absent\" }); return f(1); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin("fn use(f: *const fn () u8) u8 { return f(); }" ++ prefix ++ "\"start\" }); return use(f); }", "start"));
    try testing.expectError(error.InvalidSymbol, s.begin(prefix ++ "\"a\\x00b\"" ++ suffix, "start"));
    try testing.expectError(error.UnsupportedLibrary, s.begin(prefix ++ "\"start\", .library_name = \"other\"" ++ suffix, "start"));
    try testing.expectError(error.UnsupportedLinkage, s.begin(prefix ++ "\"start\", .linkage = .weak" ++ suffix, "start"));
}

test "unsupported float signatures and implicit reinterpretation stay rejected" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const start = "export fn start() u8 { return 0; }";
    try testing.expectError(error.UnsupportedEntry, s.begin("export fn start() f64 { return 1.0; }", "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin("export fn f() callconv(.naked) f64 { return 1.0; }" ++ start, "start"));
    inline for (.{ "2049", "65536", "@as(f32, 0x1.002p0)" }) |value| {
        try testing.expectError(error.TypeMismatch, s.begin("export fn start() u16 { const x: f16 = " ++ value ++ "; return @bitCast(x); }", "start"));
    }
    try testing.expectError(error.UnsupportedSignature, s.begin("export fn f() f80 { return 1.0; }" ++ start, "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin("extern fn f(f16, ...) f64; export fn g() f64 { return f(1.0); }" ++ start, "start"));
    const prefix = "export fn start() u8 { const x: f32 = ";
    const suffix = "; return @intFromBool(x == 0); }";
    try testing.expectError(error.InvalidBitCast, s.begin(prefix ++ "@bitCast(@as(u64, 0))" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@floatFromInt(1.0)" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@floatFromInt(true)" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@floatCast(@as(u32, 1))" ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ "@as(u32, 1)" ++ suffix, "start", 0);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@as(u32, 16777217)" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "16777217" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "-16777217" ++ suffix, "start"));
    try testing.expectError(error.DivisionByZero, s.begin(prefix ++ "0.0 / 0.0" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { var d: f64 = 1.0; d += 1; const y: f32 = d; return @intFromBool(y == 0); }", "start"));
}

test "float arrays preserve row stride across return and argument passing" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn matrix(x: f32) [2][3]f32 {
        \\    return .{ .{ 1, -x, 3 }, .{ 4, 5, x } };
        \\}
        \\fn apply(m: [2][3]f32) f32 { return m[1][2] - m[0][1] + m[1][0]; }
        \\export fn start() u8 { return @intFromFloat(apply(matrix(19))); }
    , "start", 42);
}

test "float arrays shrink by a comptime parameter subtraction" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn reduce(comptime n: comptime_int, vals: [n]f32) [n - 1]f32 {
        \\    var result: [n - 1]f32 = undefined;
        \\    for (&result, 0..) |*r, i| r.* = vals[i] + vals[i + 1];
        \\    return result;
        \\}
        \\export fn start() u32 {
        \\    const a = reduce(3, .{ 2, 10, 20 });
        \\    return @intFromFloat(reduce(2, a)[0]);
        \\}
    , "start", 42);
}
