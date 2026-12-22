const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const Io = std.Io;
const testing = std.testing;

const ir = @import("ir");
const memory = @import("memory");

const mapLeaf = @import("numeric_tests.zig").mapLeaf;
const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "a mutable vector initialized through typeof accumulates runtime lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn mul(x: anytype, n: usize) @TypeOf(x) {
        \\    var z: @TypeOf(x) = @splat(0);
        \\    for (0..n) |_| z += x;
        \\    return z;
        \\}
        \\export fn start() u8 { return mul(@Vector(4, u8){ 1, 2, 14, 4 }, 3)[2]; }
    , "start", 42);
}

test "a returned array bitcast takes its byte count from the result type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn bytes(v: [2]u32) [8]u8 { return @bitCast(v); }
        \\export fn start() u8 {
        \\    const b = bytes(.{ 0x05000100, 0x2500 });
        \\    return b[3] + b[5];
        \\}
    , "start", 42);
}

test "a vector cast takes its lane type from the argument field" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = struct { v: @Vector(4, u16) };
        \\fn get(arg: V) u16 { return arg.v[2]; }
        \\fn read(a: @Vector(4, u8)) u16 { return get(.{ .v = @intCast(a) }); }
        \\export fn start() u16 { return read(.{ 1, 3, 42, 7 }); }
    , "start", 42);
}

test "float array field divides by a vector splat" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct {
        \\    data: [3]f32,
        \\    fn scale(self: @This(), d: f32) @This() {
        \\        const result = self.data / @as(@Vector(3, f32), @splat(d));
        \\        return .{ .data = result };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const row = Row{ .data = .{ 3, 4, 80 } };
        \\    const r = row.scale(2);
        \\    return @intFromFloat(r.data[1] + r.data[2]);
        \\}
    , "start", 42);
}

test "destructure preserves float vector lanes across discards" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(v: @Vector(4, f32)) u8 {
        \\    _, const a, _, const b = v;
        \\    return @intFromFloat(a * 10 + b);
        \\}
        \\export fn start() u8 { return read(.{ 1, 2.5, 3, 4 }); }
    , "start", 29);
}

test "generic pointer to an optional vector pointer preserves both children" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn inspect(T: type) u8 {
        \\    if (T != *const ?*@Vector(7, u16)) return 3;
        \\    if (T == *const ?*const @Vector(7, u16)) return 4;
        \\    const outer = @typeInfo(T).pointer;
        \\    const inner = @typeInfo(@typeInfo(outer.child).optional.child).pointer;
        \\    if (!outer.attrs.@"const" or inner.attrs.@"const") return 1;
        \\    if (inner.child != @Vector(7, u16)) return 2;
        \\    return @typeInfo(inner.child).vector.len;
        \\}
        \\export fn start() u8 { return inspect(*const ?*@Vector(7, u16)); }
    , "start", 7);
}

test "fallible generic pointer slots accept static and local addresses" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const head =
        \\var saved: usize = 0;
        \\fn get(T: type, fail: bool) error{Missing}!T {
        \\    var result: T = undefined;
        \\    try fill(T, &result, fail);
        \\    return result;
        \\}
        \\fn fill(T: type, out: *T, fail: bool) error{Missing}!void {
        \\    if (fail) return error.Missing;
    ;
    const tail =
        \\}}
        \\export fn start() u8 {{
        \\    const p = get(*const ?*const {s}, false) catch return 1;
        \\    if (@intFromPtr(p) != @intFromPtr(&saved)) return 2;
        \\    if (p.* != null) return 5;
        \\    _ = get(*const ?*const {s}, true) catch |err| {{
        \\        if (err == error.Missing) return 42;
        \\        return 3;
        \\    }};
        \\    return 4;
        \\}}
    ;
    inline for (.{ "@Vector(5, u16)", "struct { a: u8 }", "struct { u8 }", "[3]u8", "[]u8", "[]const u8" }) |leaf| {
        const body = std.fmt.comptimePrint(tail, .{ leaf, leaf });
        try tests.checkSource(&s, head ++ " out.* = @ptrFromInt(@intFromPtr(&saved));" ++ body, "start", 42);
        const edited = head ++ " var local: usize = 0; out.* = @ptrFromInt(@intFromPtr(&local));" ++ body;
        const image = try s.compile(edited, "start");
        defer testing.allocator.free(image);
        try tests.compareFresh(testing.allocator, edited, "start", image);
    }
}

test "vector peers use the explicit cast type without evaluating the other arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = @Vector(4, u32);
        \\fn pick(n: u32) u32 {
        \\    const v: V = .{ 1, 2, 12, 4 };
        \\    const result = if (n == 0) v else @as(V, @splat(60 / n));
        \\    return result[2];
        \\}
        \\export fn start() u32 { return pick(0) + pick(2); }
    , "start", 42);
}

test "vector parameters borrow mutable and const vectors through pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const V = @Vector(4, u64);
        \\export fn start() u64 {
        \\    var a: V = .{ 1, 3, 7, 9 };
        \\    var b: V = .{ 2, 5, 11, 13 };
        \\    update(&a, &b);
        \\    return a[2] + b[3];
        \\}
        \\
    ;
    try tests.checkSource(&s, source ++ "fn update(a: *V, b: *const V) void { a.* = a.* + b.*; }", "start", 31);
    try tests.checkSource(&s, source ++ "fn update(a: *@Vector(4, u64), b: *const V) void { a.* = b.*; }", "start", 24);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn update(a: *V, b: *const V) void { b.* = a.*; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn update(_: *@Vector(2, u64), _: *V) void {}", "start"));
    try tests.checkSource(&s, source ++
        \\fn update(a: *V, b: *const V) void { a.* = copy(b); }
        \\fn copy(x: *const V) V { return x.*; }
    , "start", 24);
    try tests.checkSource(&s, source ++
        \\fn update(a: *V, b: *const V) void { a.* = add(a.*, b.*); }
        \\fn add(x: V, y: V) V { return x + y; }
    , "start", 31);
}

test "vector parameters borrow const locals without granting writes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const V = @Vector(4, u32);
        \\export fn start() u32 {
        \\    const x: V = .{ 3, 5, 7, 11 };
        \\    return read(&x);
        \\}
        \\
    ;
    try tests.checkSource(&s, source ++ "fn read(x: *const V) u32 { return x.*[2]; }", "start", 7);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn read(x: *V) u32 { return x.*[2]; }", "start"));
}

test "vector parameters borrow inferred storage across generic vector returns" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = @Vector(4, u32);
        \\fn scale(x: V, comptime n: comptime_int) V { return x << @splat(n); }
        \\fn update(a: *V) void { a.* = scale(a.*, 1); }
        \\export fn start() u32 {
        \\    const x: V = .{ 3, 5, 7, 11 };
        \\    var y = @shuffle(u32, x, undefined, [_]i32{ 2, 3, 0, 1 });
        \\    update(&y);
        \\    return y[1];
        \\}
    , "start", 22);
}

test "a named vector coerces to a by-value array argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn run(x: u8) u8 {
        \\    const V = @Vector(4, u8);
        \\    const a: V = .{ x, 2, 7, 17 };
        \\    const b: V = .{ 1, 3, 4, 2 };
        \\    const result = a ^ b;
        \\    return score(result);
        \\}
        \\export fn start() u8 { return run(22); }
        \\
    ;
    try tests.checkSource(&s, source ++ "fn score(a: [4]u8) u8 { return a[0] + a[3]; }", "start", 42);
    inline for (.{ "[5]u8", "[4]i8" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(source ++ "fn score(a: " ++ ty ++ ") u8 { _ = a; return 0; }", "start"));
    }
}

test "a folded array or vector result can select a block with a local array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(comptime T: type, n: anytype) T {
        \\    return switch (@typeInfo(T)) {
        \\        inline .array, .vector => |a| arr: {
        \\            var values: [a.len]a.child = undefined;
        \\            for (&values) |*v| v.* = n;
        \\            break :arr values;
        \\        },
        \\        else => unreachable,
        \\    };
        \\}
        \\export fn start() u32 {
        \\    if (make([3]u32, @as(u32, 65537))[2] != 65537) return 1;
        \\    if (make([4]u8, @as(u8, 19))[3] != 19) return 2;
        \\    if (make(@Vector(4, u8), @as(u8, 31))[3] != 31) return 3;
        \\    return make(@Vector(3, u32), @as(u32, 42))[2];
        \\}
    , "start", 42);

    const mismatch =
        \\fn make(comptime T: type, n: u32) T {
        \\    return switch (@typeInfo(T)) {
        \\        inline .array, .vector => arr: {
        \\            var values: [3]u32 = undefined;
        \\            for (&values) |*v| v.* = n;
        \\            break :arr values;
        \\        },
        \\        else => unreachable,
        \\    };
        \\}
        \\export fn start() u8 { _ = make(
    ;
    inline for (.{ "[4]u32", "[3]i32", "@Vector(4, u32)", "@Vector(3, i32)" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(mismatch ++ ty ++ ", 1); return 0; }", "start"));
    }
}

test "bitwise vector results replace an entire array field of matching length" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Set = struct { ints: [6]usize };
        \\fn add(set: *Set, other: Set) void {
        \\    set.ints =
    ;
    const suffix =
        \\}
        \\export fn start() u8 {
        \\    var set = Set{ .ints = .{ 0x100000000, 6, 128, 15, 0, 1024 } };
        \\    add(&set, .{ .ints = .{ 3, 10, 65, 12, 97, 257 } });
        \\    if (set.ints[0] != 0x100000003 or set.ints[1] != 14) return 1;
        \\    if (set.ints[2] != 193 or set.ints[3] != 15) return 2;
        \\    if (set.ints[4] != 97 or set.ints[5] != 1281) return 3;
        \\    return 47;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ " @as(@Vector(6, usize), set.ints) | @as(@Vector(6, usize), other.ints);" ++ suffix, "start", 47);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ " @Vector(2, usize){ 1, 2 } | @Vector(2, usize){ other.ints[0], other.ints[1] };" ++ suffix, "start"));
}

test "computed vector array result uses the argument lane and length" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn width(comptime T: type) comptime_int { return @typeInfo(T).vector.len; }
        \\fn Lane(comptime T: type) type { return @typeInfo(T).vector.child; }
        \\fn split(comptime n: usize, v: anytype) [n]@Vector(width(@TypeOf(v)) / n, Lane(@TypeOf(v))) {
        \\    const V = @Vector(2, u8);
        \\    return [2]V{ V{v[0],v[2]}, V{v[1],v[3]} };
        \\}
        \\export fn start() u8 {
        \\    const rows = split(2, @Vector(4, u8){1, 7, 17, 23});
        \\    return rows[0][1] + rows[1][0];
        \\}
    , "start", 24);
}

test "computed vector callback result selects the plain type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = @Vector(2, u8);
        \\fn sum(a: V, b: V) V { return a + b; }
        \\fn apply(x: anytype, comptime E: type, comptime op: fn (@TypeOf(x), @TypeOf(x)) if (E == void) @TypeOf(x) else E!@TypeOf(x)) if (E == void) @TypeOf(x) else E!@TypeOf(x) {
        \\    return op(x, x);
        \\}
        \\export fn start() u8 { return apply(V{7, 13}, void, sum)[1]; }
    , "start", 26);
}

test "vector dimensions add calls on independent parameter types" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn width(comptime T: type) comptime_int { return @typeInfo(T).vector.len; }
        \\fn combine(a: anytype, b: anytype) @Vector(width(@TypeOf(a)) + width(@TypeOf(b)), u8) {
        \\    const order = @Vector(3, i32){ 1, 0, 2 };
        \\    return @shuffle(u8, a, b, @as([1]i32, @Vector(1, i32){0}) ++ @as([3]i32, ~order));
        \\}
        \\export fn start() u8 {
        \\    const v = combine(@Vector(1, u8){9}, @Vector(3, u8){2, 3, 7});
        \\    if (v[1] != 3 or v[2] != 2) return 0;
        \\    return v[0] + v[3];
        \\}
    , "start", 16);
}

test "vector peers in a computed parameter type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Lane(comptime T: type) type { return @typeInfo(T).vector.child; }
        \\fn combine(a: anytype, b: anytype, comptime n: Lane(@TypeOf(a, b))) @TypeOf(a, b) {
        \\    return a + b + @as(@TypeOf(a), @splat(n));
        \\}
        \\export fn start() u8 {
        \\    const V = @Vector(2, u8);
        \\    return combine(V{1, 5}, V{3, 7}, 9)[1];
        \\}
    , "start", 21);
}

test "vector tuple coerces to an array with padded rows" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn first(rows: anytype) u8 { return rows[0][0]; }
        \\fn read(rows: anytype) u8 {
        \\    const Row = @TypeOf(rows[0]);
        \\    const matrix = @as([rows.len]Row, rows);
        \\    const tail = @as(*const [1]Row, @ptrCast(matrix[1..])).*;
        \\    return matrix[0][2] + first(tail);
        \\}
        \\export fn start() u8 {
        \\    const V = @Vector(3, u8);
        \\    return read(.{ V{1, 3, 7}, V{19, 23, 29} });
        \\}
    , "start", 26);
}

test "generic tuple preserves empty and pointer vectors" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn lane(comptime A: type, a: *const A) u8 {
        \\    if (@typeInfo(A).array.child != ?*const u8) unreachable;
        \\    return if (a[2] == null) a[1].?.* else 0;
        \\}
        \\fn read(t: anytype) u8 {
        \\    if (@TypeOf(t[0]) != @Vector(0, bool)) unreachable;
        \\    const v = @typeInfo(@TypeOf(t[1])).vector;
        \\    const a: [v.len]v.child = t[1];
        \\    return lane(@TypeOf(a), &a);
        \\}
        \\export fn start() u8 { return read(.{ @Vector(0, bool){}, @Vector(3, ?*const u8){ &4, &73, null } }); }
    , "start", 73);
    try tests.checkSource(&s,
        \\fn read(args: anytype) u8 {
        \\    const v = args[0];
        \\    if (v[1] != null) return 1;
        \\    return v[0].?.* * 10 + v[2].?.*;
        \\}
        \\export fn start() u8 {
        \\    const bytes = [_]u8{ 2, 4 };
        \\    const v: @Vector(3, ?*const u8) = [_]?*const u8{ &bytes[1], null, &bytes[0] };
        \\    return read(.{v});
        \\}
    , "start", 42);
}

test "nested record uses its enclosing vector alias and lane defaults" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Sizes = struct { const large = 73; };
        \\const Box = struct {
        \\    const Pair = @Vector(2, u32);
        \\    const Row = struct { sizes: Pair = .{ 9, Sizes.large } };
        \\    row: Row,
        \\};
        \\fn read(comptime T: type) u8 {
        \\    const box = T{ .row = .{} };
        \\    return @intCast(box.row.sizes[1] - box.row.sizes[0]);
        \\}
        \\export fn start() u8 { const T = Box; return read(T); }
    , "start", 64);
}

test "vector switch binds lane metadata before a runtime break or return" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Count(comptime T: type) type {
        \\    const bits = @typeInfo(T).int.bits;
        \\    const width = 16 - @clz(bits - 1);
        \\    return @Int(.unsigned, width);
        \\}
        \\fn shift(comptime T: type, x: T, n: u16, left: bool) T {
        \\    const amount = pick: switch (@typeInfo(T)) {
        \\        .vector => |v| {
        \\            const Child = v.child;
        \\            const info = @typeInfo(Child).int;
        \\            if (n < info.bits) break :pick @as(@Vector(v.len, Count(Child)), @splat(@as(Count(Child), @intCast(n))));
        \\            return @splat(0);
        \\        },
        \\        else => unreachable,
        \\    };
        \\    return if (left) x << amount else x >> amount;
        \\}
        \\export fn start() u8 {
        \\    const V = @Vector(2, u7);
        \\    if (!@reduce(.And, shift(V, .{ 99, 22 }, 2, false) == V{ 24, 5 })) return 1;
        \\    if (!@reduce(.And, shift(V, .{ 99, 22 }, 2, true) == V{ 12, 88 })) return 2;
        \\    return shift(V, .{ 99, 22 }, 7, true)[1];
        \\}
    , "start", 0);
}

test "generic vector arguments retain nonempty zero-bit lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn id(comptime T: type, x: T) T { return x; }
        \\export fn start() u8 {
        \\    const V = @Vector(3, u0);
        \\    return @intFromBool(@reduce(.And, id(V, .{ 0, 0, 0 }) == V{ 0, 0, 0 }));
        \\}
    , "start", 1);
}

test "comptime array writes feed an extended float vector" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn values(comptime F: type, comptime n: usize) @Vector(n, F) {
        \\    comptime {
        \\        var a: [n]F = undefined;
        \\        for (&a, 2..) |*v, i| {
        \\            v.* = switch (@typeInfo(F)) {
        \\                .float => @as(F, @floatFromInt(i)),
        \\                else => unreachable,
        \\            };
        \\        }
        \\        return @as(@Vector(n, F), a);
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const v = values(f80, 3);
        \\    const w = values(f128, 2);
        \\    if (v[0] != 2 or v[2] != 4 or w[1] != 3) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "dependent vector parameter supplies the return type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn twice(comptime n: comptime_int, x: @Vector(n, f64)) @TypeOf(x) { return x + x; }
        \\export fn start() u8 {
        \\    const x: @Vector(7, f64) = .{1,2,3,4,5,6,7};
        \\    return @intFromFloat(twice(7, x)[6]);
        \\}
    , "start", 14);
}

test "vector diagnostics identify the offending type or operand" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{
        .{ "comptime { _ = @mulAdd(@Vector(2, i16), .{1,2}, .{3,4}, .{5,6}); }", 16, "expected vector of floats or float type, found '@Vector(2, i16)'" },
        .{ "export fn f() void { _ = @Vector(3, @Vector(2, i16)); }", 37, "expected integer, float, bool, or pointer for the vector element type; found '@Vector(2, i16)'" },
        .{ "export fn f() void { _ = @as(i16, @splat(1)); }", 35, "expected array or vector type, found 'i16'" },
        .{ "export fn f() void { _ = @as(i16, @intCast(@Vector(2, u8){1,2})); }", 58, "expected type 'i16', found '@Vector(2, u8)'" },
    }) |case| {
        _ = try s.request("tmp.zig", null);
        try testing.expectError(error.TypeMismatch, s.supply(case[0]));
        const d = s.diagnostic.?;
        try testing.expectEqual(case[1], d.location.column);
        try testing.expectEqualStrings(case[2], d.reason.lowering);
    }
    _ = try s.request("tmp.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply("export fn f(n:u8) void { _ = @as(i16, @intCast(@Vector(2, u8){1,n})); }"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("mixed scalar and vector operands: 'i16' and '@Vector(2, u8)'", d.reason.lowering);
    try testing.expectEqual(2, d.notes.len);
    try testing.expectEqual(39, d.notes[0].location.column);
    try testing.expectEqual(62, d.notes[1].location.column);
}

test "vector diagnostics suggest the second input only for a reachable shuffle index" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "1", "2", "-3" }, 0..) |index, n| {
        _ = try s.request("tmp.zig", null);
        try testing.expectError(error.IndexOutOfBounds, s.supply("export fn f() void { _ = @shuffle(u8, [1]u8{1}, [2]u8{2,3}, [2]i32{0," ++ index ++ "}); }"));
        const d = s.diagnostic.?;
        try testing.expectEqual(67, d.location.column);
        try testing.expectEqualStrings("mask element at index '1' selects out-of-bounds index", d.reason.lowering);
        try testing.expectEqual(if (n == 0) 2 else 1, d.notes.len);
        try testing.expectEqual(if (n == 2) 54 else 44, d.notes[0].location.column);
        if (n == 0) try testing.expectEqualStrings("use '~@as(u32, 1)' to index into second vector given here", d.notes[1].message);
        if (n == 2) try testing.expectEqualStrings("index '2' exceeds bounds of '@Vector(2, u8)' given here", d.notes[0].message);
    }
}

test "vector diagnostics allow float mulAdd, vector casts and both shuffle boundaries" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("tmp.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\export fn f() void {
        \\    const V = @Vector(2, f32);
        \\    const a: V = @splat(1);
        \\    _ = @mulAdd(V,a,a,a);
        \\    const b: @Vector(2, u8) = @splat(1);
        \\    _ = @as(@Vector(2, i16), @intCast(b));
        \\    _ = @shuffle(u8, [1]u8{1}, [2]u8{2,3}, [2]i32{0,-2});
        \\}
    ));
}

test "a vector store through an array pointer preserves adjacent elements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn write(out: []u16, items: []const u16) void {
        \\    const v: @Vector(8, u16) = items[0..8].*;
        \\    out[1..9].* = v;
        \\}
        \\export fn start() u16 {
        \\    var out = [_]u16{3,0,0,0,0,0,0,0,0,7};
        \\    write(&out, &.{1,2,3,4,5,6,7,513});
        \\    return out[0] + out[1] + out[8] + out[9];
        \\}
    , "start", 524);
}

test "a generic word vector parameter preserves high bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn hold(comptime T: type, v: T) T { return v; }
        \\fn read(items: []const u16) u16 {
        \\    const V = @Vector(8, u16);
        \\    const v: V = items[0..8].*;
        \\    const result = hold(V, v);
        \\    return result[7];
        \\}
        \\export fn start() u16 { return read(&.{1,2,3,4,5,6,7,513}); }
    , "start", 513);
}

test "a vector snapshots a dereferenced slice of multi-byte elements" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(items: []u16) u16 {
        \\    const v: @Vector(2, u16) = items[1..3].*;
        \\    items[2] = 0;
        \\    return v[1] - v[0];
        \\}
        \\export fn start() u16 {
        \\    var items = [_]u16{ 1, 258, 812 };
        \\    return read(&items);
        \\}
    , "start", 554);
}

test "try on a vector array element forwards the selected error" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const V = @Vector(8, i32);
        \\    const S = struct {
        \\        const values: [3]anyerror!V = .{ error.Z, @splat(42), error.A };
        \\        fn check(i: usize) !u8 {
        \\            const v = try values[i];
        \\            return @intCast(v[7]);
        \\        }
        \\    };
        \\    if ((S.check(0) catch 1) != 1) return 0;
        \\    return S.check(1) catch 0;
        \\}
    , "start", 42);
}

test "local container splat in tagged unions and nested records" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const V = @Vector(8, i32);
        \\    const S = struct {
        \\        const variants: [2]union(enum) { a: V, b: @Vector(2, i32) } = .{
        \\            .{ .b = @splat(9) }, .{ .a = @splat(3) },
        \\        };
        \\        const nested: [2]struct { b: bool, s: struct { v: V, b: bool } } = .{
        \\            .{ .b = true, .s = .{ .v = @splat(6), .b = false } },
        \\            .{ .b = false, .s = .{ .v = @splat(5), .b = true } },
        \\        };
        \\        const arrays: [2]struct { a: [2]V, b: bool } = .{
        \\            .{ .a = .{ @splat(1), @splat(2) }, .b = false },
        \\            .{ .a = .{ @splat(3), @splat(4) }, .b = true },
        \\        };
        \\        fn check(i: usize) bool {
        \\            if (!arrays[i].b or arrays[i].a[1][7] != 4) return false;
        \\            if (nested[i].b or !nested[i].s.b or nested[i].s.v[6] != 5) return false;
        \\            return variants[i].a[7] == 3 and variants[0].b[1] == 9;
        \\        }
        \\    };
        \\    return if (S.check(1) and comptime S.check(1)) 42 else 0;
        \\}
    , "start", 42);
}

test "local container splat uses the captured vector type" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const V = @Vector(8, i32);
        \\    const S = struct {
        \\        const three: V = @splat(3);
        \\        const rows: [2]struct { v: V, b: bool } = .{
        \\            .{ .v = @splat(7), .b = false },
        \\            .{ .v = @splat(3), .b = true },
        \\        };
        \\        const pairs: [2]struct { bool, V } = .{ .{ true, @splat(3) }, .{ false, @splat(7) } };
        \\        const opts: [2]?V = .{ null, @splat(3) };
        \\        fn check() bool {
        \\            var i: usize = 1;
        \\            _ = &i;
        \\            if (opts[0] != null or !@reduce(.And, opts[i].? == three)) return false;
        \\            if (pairs[i][0] or !@reduce(.And, pairs[i][1] == rows[0].v)) return false;
        \\            return @reduce(.And, rows[i].v == three) and rows[i].b and rows[0].v[7] == 7;
        \\        }
        \\    };
        \\    return if (S.check() and comptime S.check()) 42 else 0;
        \\}
    , "start", 42);
}

test "computed shuffle mask reads signed indices in a comptime loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const seed: []const i32 = &.{ -5, 3, -1 };
        \\    const mask = comptime blk: {
        \\        var indices: [3]i32 = undefined;
        \\        for (&indices, 0..) |*elem, i| {
        \\            const n = seed[i];
        \\            if (n >= 0) { elem.* = @mod(n, 2); } else { elem.* = @mod(n, -3); }
        \\        }
        \\        break :blk indices;
        \\    };
        \\    const x = @shuffle(u8, @Vector(2, u8){ 7, 9 }, @Vector(3, u8){ 4, 2, 8 }, mask);
        \\    return if (x[0] == 2 and x[1] == 9 and x[2] == 4) 42 else 0;
        \\}
    , "start", 42);
}

test "boolean vector result and parameter preserve lane order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn flags(a: bool, b: bool) @Vector(4, bool) { return .{ a, b, b, a }; }
        \\fn all(v: @Vector(4, bool)) bool { return @reduce(.And, v); }
        \\export fn start() u8 {
        \\    const v = flags(false, true);
        \\    return if (all(flags(true, true)) and !all(v) and !v[0] and v[2]) 42 else 0;
        \\}
    , "start", 42);
}

test "arrays of reflected wide lanes copy all words independently" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn probe(comptime init: anytype) u8 {
        \\    const V = @TypeOf(init);
        \\    const Elem = @typeInfo(V).vector.child;
        \\    const src: [2]Elem = .{ init[1], init[0] };
        \\    var dst: [2]Elem = undefined;
        \\    dst = src;
        \\    var v: V = undefined;
        \\    v = init;
        \\    inline for (0..@typeInfo(V).vector.len) |i| {
        \\        const p = &v[i];
        \\        v[i] = dst[i];
        \\        dst[i] = 0;
        \\        if (p.* == init[i] or p.* != src[i]) return 1;
        \\    }
        \\    return 42;
        \\}
        \\export fn start() u8 { return probe(
    ;
    try tests.checkSource(&s, prefix ++ "@Vector(2, u128){ 0x80000000000000000000000000000005, 5 }); }", "start", 42);
    try tests.checkSource(&s, prefix ++ "@Vector(2, u256){ 0x8000000000000000000000000000000000000000000000000000000000000005, 5 }); }", "start", 42);
}

test "signed vector narrowing selects full masks at runtime and comptime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn scalar(comptime T: type) type { return @typeInfo(T).vector.child; }
        \\inline fn fill(comptime T: type, n: scalar(T)) T { return @splat(n); }
        \\inline fn narrow(comptime R: type, comptime T: type, v: T, comptime init: T) R {
        \\    return @intCast(switch (@typeInfo(T)) {
        \\        .vector => v | @select(scalar(T), init < fill(T, 0), fill(T, -128), fill(T, 0)) &
        \\            ~@select(scalar(T), init >= fill(T, 0), fill(T, -128), fill(T, 0)),
        \\        else => unreachable,
        \\    });
        \\}
        \\fn probe(comptime init: anytype) u8 {
        \\    const T = @TypeOf(init);
        \\    var v: T = undefined;
        \\    v = init;
        \\    const a = narrow(@Vector(3, i8), T, v, init);
        \\    const b = comptime narrow(@Vector(3, i8), T, init, init);
        \\    return if (a[0] == -1 and a[1] == 0 and a[2] == 42 and b[0] == -1 and b[1] == 0 and b[2] == 42) 21 else 0;
        \\}
        \\export fn start() u8 { return probe(@Vector(3, i65){ -257, 0, 298 }) + probe(@Vector(3, i257){ -257, 0, 298 }); }
    , "start");
    var cells: [4096]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "start", &mem);
    var frames: [8]ir.Frame = undefined;
    var scratch: [4096]u64 = undefined;
    try testing.expectEqual(42, try graph.execute(&.{}, &frames, &scratch, .{ .blocks = 128 }, &mem));
}

test "vector array results preserve lane order and padding across comptime copies" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn rows(x: u16) [2]@Vector(3, u16) {
        \\    return .{ .{ x, 3, 5 }, .{ 7, 11, x + 1 } };
        \\}
        \\fn copy(x: [2]@Vector(3, u16)) [2]@Vector(3, u16) { return x; }
        \\export fn start() u8 {
        \\    var r = rows(13);
        \\    const a = copy(r);
        \\    r[0] = .{ 29, 31, 37 };
        \\    const b = comptime copy(rows(17));
        \\    if (@intFromPtr(a[0..]) % 16 != 0 or @intFromPtr(b[0..]) % 16 != 0) return 1;
        \\    if (@intFromPtr(a[1..]) - @intFromPtr(a[0..]) != 16) return 2;
        \\    if (a[0][0] != 13 or a[0][1] != 3 or a[0][2] != 5) return 3;
        \\    if (a[1][0] != 7 or a[1][1] != 11 or a[1][2] != 14) return 4;
        \\    return @intCast(b[0][0] + b[1][2] * 2 + r[0][2]);
        \\}
    , "start", 90);
}

test "vector array results specialize both dimensions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn repeat(comptime n: usize, comptime m: usize, x: u32) [n]@Vector(m, u32) {
        \\    return @splat(@splat(x));
        \\}
        \\export fn start() u8 {
        \\    const a = repeat(3, 5, 17);
        \\    const b = comptime repeat(2, 3, 11);
        \\    return @intCast(a[2][4] + b[1][2] + a.len * 10 + b.len);
        \\}
    , "start", 60);
}

test "editing a vector array result alias resizes the caller's slot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const V = @Vector(3, u16);
        \\fn rows() Rows { return @splat(@splat(5)); }
        \\export fn start() u8 { const r = rows(); return @intCast(r[1][1] + r.len); }
    ;
    try tests.checkSource(&s, "const Rows = [2]V;\n" ++ body, "start", 7);
    try tests.checkSource(&s, "const Rows = [4]V;\n" ++ body, "start", 9);
}

test "a local uses sibling array and vector aliases from its factory" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime n: comptime_int) type {
        \\    return struct {
        \\        const Lane = @Vector(2 * n, u16);
        \\        const Rows = [2]Lane;
        \\        fn read(x: u16) u8 {
        \\            var rows: Rows = undefined;
        \\            rows[1] = @splat(x);
        \\            return @intCast(rows[1][3]);
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Table(2).read(37); }
    , "start", 37);
}

test "fixed array pointers preserve named vector stride and constness" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const Vec = @Vector(3, u32);
        \\export fn start() u32 {
        \\    var rows: [3]Vec = .{ .{ 2, 3, 5 }, .{ 7, 11, 13 }, .{ 17, 19, 23 } };
        \\    write(&rows, 1, rows[2]);
        \\    return rows[0][2] + read(&rows) + rows[2][0];
        \\}
        \\fn write(out: *[3]Vec, i: usize, v: Vec) void { out[i] = v + out[0]; }
        \\fn read(in: *const [3]Vec) u32 {
        \\    if (@intFromPtr(in[1..]) - @intFromPtr(in) != 16) return 0;
    ;
    try tests.checkSource(&s, source ++ "return in[1][2]; }", "start", 50);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "in[1] = in[0]; return 0; }", "start"));
}

test "fixed array pointers preserve generic vector outputs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn write(comptime Vec: type, out: *[16]Vec, v: Vec) void { out[15] = v; }
        \\fn read(comptime Vec: type, src: *const [16]Vec) u32 { return src[15][1]; }
        \\export fn start() u32 {
        \\    const V = @Vector(4, u32);
        \\    var rows: [16]V = undefined;
        \\    write(V, &rows, .{ 1, 42, 3, 4 });
        \\    return read(V, &rows);
        \\}
    , "start", 42);
}

test "factory array parameters preserve vector rows, constness and alignment" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Table(comptime n: comptime_int) type {
        \\    return struct {
        \\        const Lane = @Vector(2 * n, u16);
        \\        const Rows = [2]Lane;
        \\        fn write(comptime k: usize, dst: *Rows, src: Rows) void { dst[k] = src[0]; }
        \\        fn read(src: *align(1) const Rows) u8 {
    ;
    const suffix =
        \\        }
        \\        fn run() u8 {
        \\            var out: Rows = undefined;
        \\            const rows: Rows = .{ .{ 3, 5, 11, 17 }, .{ 19, 23, 29, 31 } };
        \\            write(1, out[0..], rows);
        \\            return read(&out);
        \\        }
        \\    };
        \\}
        \\export fn start() u8 { return Table(2).run(); }
    ;
    try tests.checkSource(&s, prefix ++ "return @intCast(src[1][2]);" ++ suffix, "start", 11);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "src[0] = src[1]; return 0;" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "return natural(src); } fn natural(src: *const Rows) u8 { return @intCast(src[1][2]);" ++ suffix, "start"));
}

test "compound assignment evaluates vector row and lane destinations once" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn index(count: *u8) usize { count.* += 1; return 1; }
        \\export fn start() u8 {
        \\    const V = @Vector(4, u8);
        \\    var rows: [2]V = .{ .{ 2, 3, 5, 7 }, .{ 11, 13, 251, 19 } };
        \\    var count: u8 = 0;
        \\    rows[index(&count)][2] +%= 8;
        \\    rows[index(&count)] +%= rows[0];
        \\    rows[1] ^= .{ 1, 2, 3, 4 };
        \\    return count * 32 + rows[1][2] + rows[1][0];
        \\}
    , "start", 87);
}

test "wide vector lane borrows stay live while loaded words are snapshots" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn probe(comptime init: anytype) bool {
        \\    var v: @TypeOf(init) = undefined;
        \\    v = init;
        \\    const p = &v[1];
        \\    if (p != &v[0] or p.* != init[1]) return false;
        \\    const old = p.*;
        \\    v[1] = init[0];
        \\    if (p.* == old or p.* != init[0] or old != init[1]) return false;
        \\    p.* = 13;
        \\    return v[0] == init[0] and v[1] == 13 and old != v[1];
        \\}
        \\export fn start() u8 { return if (probe(
    ;
    const suffix = ")) 42 else 0; }";
    // Equal low words make truncation visible only after the first store.
    try tests.checkSource(&s, prefix ++ "@Vector(2, u128){ 0x80000000000000000000000000000005, 0x123456789abcdef00000000000000005 }" ++ suffix, "start", 42);
    try tests.checkSource(&s, prefix ++ "@Vector(2, u256){ 0x8000000000000000000000000000000080000000000000000000000000000005, 0x23456789765432105555555555555555123456789abcdef00000000000000005 }" ++ suffix, "start", 42);
    try testing.expectError(error.IndexOutOfBounds, s.begin(
        \\export fn start() u8 {
        \\    var v: @Vector(2, u128) = undefined;
        \\    const p = &v[2];
        \\    p.* = 1;
        \\    return 0;
        \\}
    , "start"));
}

test "comptime vector inputs retain independent mutable storage and checked lane aliases" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(comptime init: anytype) bool {
        \\    const V = @TypeOf(init);
        \\    const Elem = @typeInfo(V).vector.child;
        \\    const ct: [2]Elem = switch (Elem) {
        \\        bool => .{ false, true },
        \\        else => unreachable,
        \\    };
        \\    var rt: [2]Elem = undefined;
        \\    rt = ct;
        \\    var v: V = undefined;
        \\    v = init;
        \\    const p = &v[1];
        \\    if (p.* or &v[0] != p) return false;
        \\    v[1] = rt[1];
        \\    if (!p.* or init[1]) return false;
        \\    rt[1] = false;
        \\    if (!ct[1] or !p.*) return false;
        \\    p.* = rt[1];
        \\    return v[0] and !v[1] and v[2];
        \\}
        \\export fn start() u8 {
        \\    return if (probe(@Vector(3, bool){ true, false, true })) 42 else 0;
        \\}
    , "start", 42);
    const prefix =
        \\fn probe(comptime init: anytype, i: usize) u8 {
        \\    var v = init;
        \\    const p = &v[2];
        \\    v[2] = 31;
        \\    return p.* + init[i];
        \\}
        \\export fn start() u8 { return probe(@Vector(3, u8){ 5, 29, 11 },
    ;
    try tests.checkSource(&s, prefix ++ "2); }", "start", 42);
    try tests.checkSource(&s, prefix ++ "3); }", "start", error.OutOfBounds);
    try testing.expectError(error.IndexOutOfBounds, s.begin(
        \\fn probe(comptime init: anytype) u8 {
        \\    var v = init;
        \\    return (&v[3]).*;
        \\}
        \\export fn start() u8 { return probe(@Vector(3, u8){ 5, 29, 11 }); }
    , "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\fn probe(comptime init: anytype) u8 { return init[0]; }
        \\fn runtime(x: u8) u8 { return probe(@Vector(3, u8){ 5, 29, x }); }
        \\export fn start() u8 { return runtime(11); }
    , "start"));
}

test "packed lane pointers compare vector addresses and dereference live slots" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var x: @Vector(2, u15) = .{ 0x4567, 0x1234 };
        \\    var y: @Vector(2, u15) = .{ 0x4567, 0x1234 };
        \\    const p = &x[1];
        \\    if (&x[0] != p or &y[1] == p) return 3;
        \\    if ((&x[0]).* != 0x4567 or p.* != 0x1234) return 1;
        \\    x[1] = 42;
        \\    if ((&x[0]).* != 0x4567 or p.* != 42) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "vector pointer indexing preserves lane permissions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const x: @Vector(2, u32) = .{ 31, 7 };
        \\    var y: @Vector(2, u32) = .{ 11, 19 };
        \\    if (!@typeInfo(@TypeOf(&(&x)[1])).pointer.attrs.@"const") return 1;
        \\    if (@typeInfo(@TypeOf(&(&y)[0])).pointer.attrs.@"const") return 2;
        \\    (&y)[1] = (&x)[0];
        \\    if (y[1] != 31 or (&y)[0] != 11) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "compound vector field assignment and bitcast stores through record pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = @Vector(3, u64);
        \\const Block = extern struct {
        \\    raw: [24]u8,
        \\    inline fn store(ptr: *Block, val: V) void { ptr.raw = @bitCast(val); }
        \\};
        \\const State = struct {
        \\    lanes: V,
        \\    fn mix(self: *State, val: V) void { self.lanes ^= val; }
        \\};
        \\export fn start() u8 {
        \\    var s: State = .{ .lanes = .{ 0x1234, 2, 0xabcd } };
        \\    s.mix(.{ 0x5600, 8, 0xef });
        \\    var a: Block = undefined;
        \\    a.store(s.lanes);
        \\    if (a.raw[1] != 0x44 or a.raw[16] != 0x22) return 1;
        \\    var buf: [24]u8 = undefined;
        \\    const blocks: []Block = @ptrCast(&buf);
        \\    for (blocks) |*block| block.store(s.lanes);
        \\    if (buf[0] != 0x34 or buf[8] != 10 or buf[17] != 0xab) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "bitcast argument splits a captured vector in lane order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Half = @Vector(8, u8);
        \\    const Full = @Vector(16, u8);
        \\    const S = struct {
        \\        fn read(parts: [2]Half) u8 { return parts[0][7] - parts[1][0]; }
        \\        fn split(v: Full) u8 { return read(@bitCast(v)); }
        \\    };
        \\    var v: Full = @splat(1);
        \\    v[7] = 55;
        \\    v[8] = 13;
        \\    return S.split(v);
        \\}
    , "start", 42);
}

test "optional vector peers select the presence and snapshot every lane in either order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(t: bool) u8 {
        \\    var a: ?@Vector(3, u8) = .{ 0, 7, 11 };
        \\    var b: @Vector(3, u8) = .{ 29, 3, 5 };
        \\    if (@TypeOf(a, b) != ?@Vector(3, u8) or @TypeOf(b, a) != ?@Vector(3, u8)) return 1;
        \\    const x = if (t) a else b;
        \\    const y = if (t) b else a;
        \\    a = null;
        \\    const z = if (t) b else a;
        \\    b[0] = 99;
        \\    if ((z != null) != t) return 2;
        \\    return x.?[0] + y.?[1] + x.?[2];
        \\}
        \\export fn start() u8 {
        \\    if (choose(true) != 14 or choose(false) != 41) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "empty vector arithmetic resolves lanes without reading a lane" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const a = @Vector(0, i8){};
        \\    const b = @Vector(0, i16){};
        \\    const sum = a + b;
        \\    const diff = b - a;
        \\    if (@TypeOf(sum) != @Vector(0, i16) or @TypeOf(diff) != @Vector(0, i16)) return 1;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    _ = @Vector(0, bool){} + @Vector(0, bool){};
        \\    return 0;
        \\}
    , "start"));
}

test "pointer slice parameters preserve lane addresses and pointee permissions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn matches(comptime T: type, xs: []const T, p: T) bool { return xs[0] != p and xs[1] == p; }
        \\fn check(xs: []const [*]u8, p: [*]u8) bool { return matches([*]u8, xs, p); }
        \\export fn start() u8 {
        \\    var bytes: [2]u8 = .{ 1, 2 };
        \\    const xs: [2][*]u8 = .{ &bytes, bytes[1..].ptr };
        \\    return @intFromBool(check(&xs, bytes[1..].ptr));
        \\}
    , "start", 1);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn take(comptime T: type, _: []const T) void {}
        \\export fn start() u8 {
        \\    const xs = [_][*]const u8{ @ptrFromInt(17), @ptrFromInt(42) };
        \\    take([*]u8, &xs);
        \\    return 0;
        \\}
    , "start"));
    try tests.checkSource(&s,
        \\fn take(a: []const *u8) void { if (a.len != 0) a[1].* = 42; }
        \\fn read(a: []const *const u8) u8 { return a[1].*; }
        \\export fn start() u32 {
        \\    var x: u8 = 1;
        \\    var y: u8 = 2;
        \\    take(&.{});
        \\    const a = [_]*u8{ &x, &y };
        \\    take(&a);
        \\    return x + read(&a);
        \\}
    , "start", 43);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn take(a: []const *u8) void { _ = a; }
        \\export fn start() u32 {
        \\    const x: u8 = 1;
        \\    take(&[_]*const u8{ &x });
        \\    return 0;
        \\}
    , "start"));
    try tests.checkSource(&s,
        \\fn take(comptime T: type, a: []const T) u32 {
        \\    if (a.len == 0) return 7;
        \\    return @intCast(@intFromPtr(a[1]));
        \\}
        \\fn forward(v: anytype) u32 {
        \\    const info = @typeInfo(@TypeOf(v)).vector;
        \\    const a: [info.len]info.child = v;
        \\    return take(info.child, &a);
        \\}
        \\export fn start() u32 {
        \\    const v = @Vector(3, *anyopaque){ @ptrFromInt(4096), @ptrFromInt(8192), @ptrFromInt(12288) };
        \\    return forward(v) + forward(@Vector(0, *const u8){});
        \\}
    , "start", 8199);
    try tests.checkSource(&s,
        \\fn View(comptime T: type) type { return struct { items: []const T }; }
        \\fn same(a: anytype, b: @TypeOf(a)) bool {
        \\    if (@typeInfo(@TypeOf(a)).pointer.size != .one) unreachable;
        \\    return a == b;
        \\}
        \\fn check(comptime T: type, a: []const T) u8 {
        \\    const v = View(T){ .items = a };
        \\    if (same(v.items[0], a[1])) return 1;
        \\    if (!same(v.items[1], a[1])) return 2;
        \\    return 0;
        \\}
        \\fn probe() u8 {
        \\    var bits: @Vector(2, usize) = .{ 42, 56 };
        \\    _ = &bits;
        \\    const v: @Vector(2, *anyopaque) = @ptrFromInt(bits);
        \\    const a: [2]*anyopaque = v;
        \\    return check(*anyopaque, &a);
        \\}
        \\export fn start() u8 { return probe() + comptime probe(); }
    , "start", 0);
}

test "anytype borrows the selected vector lane at runtime and comptime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn load(p: anytype) i32 { return p.*; }
        \\fn store(p: anytype, x: i32) void { p.* = x; }
        \\fn probe() i32 {
        \\    var v = @Vector(4, i32){ 1, 5, -3, undefined };
        \\    store(&v[0], load(&v[2]));
        \\    store(&v[2], 40);
        \\    return v[0] + v[1] + v[2];
        \\}
        \\export fn start() i32 { return probe() + comptime probe(); }
    , "start", 84);
}

test "vector lane pointer diagnostics point at the runtime index" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ .{ "return read(&v[i]);", 20 }, .{ "write(&v[i]); return 0;", 14 } }) |case| {
        _ = try s.request("tmp.zig", null);
        try testing.expectError(error.RuntimeArgument, s.supply(
            \\export fn f(i: u16) u16 {
            \\    var v = @Vector(4, u16){ 1, 2, 3, i };
            \\
        ++ "    " ++ case[0] ++ "\n" ++
            \\}
            \\fn read(p: anytype) u16 { return p.*; }
            \\fn write(p: anytype) void { p.* = 42; }
        ));
        const d = s.diagnostic.?;
        try testing.expectEqual(3, d.location.line);
        try testing.expectEqual(case[1], d.location.column);
        try testing.expectEqualStrings("vector index not comptime known", d.reason.lowering);
    }
}

test "vector lane pointer diagnostics keep the lane and host size for C arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("tmp.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(
        \\export fn f(i: u16) u16 {
        \\    var v = @Vector(4, u16){ 1, 2, 3, i };
        \\    sink(&v[2]); return i;
        \\}
        \\extern fn sink([*c]u16) void;
    ));
    const d = s.diagnostic.?;
    try testing.expectEqual(10, d.location.column);
    try testing.expectEqualStrings("expected type '[*c]u16', found '*align(2:0:4:2) u16'", d.reason.lowering);
    try testing.expectEqual(2, d.notes.len);
    try testing.expectEqualStrings("pointer host size '4' cannot cast into pointer host size '0'", d.notes[0].message);
    try testing.expectEqualStrings("parameter type declared here", d.notes[1].message);
    try testing.expectEqual(5, d.notes[1].location.line);
    try testing.expectEqual(16, d.notes[1].location.column);
}

test "vector stores and lane borrows require a comptime index" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 { return write(1); }
        \\fn write(i: usize) u8 {
        \\    var v = @Vector(3, u8){ 3, 5, 7 };
    ;
    const suffix = " return v[1] + @as(u8, @intCast(i)); }";
    inline for (.{ "v[i] = 9;", "(&v)[i] = 9;", "v[i] += 1;", "const p = &v[i]; p.* = 9;" }) |write| {
        try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ write ++ suffix, "start"));
    }
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "v[3] = 9;" ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ "v[1] = 9;" ++ suffix, "start", 10);
    try tests.checkSource(&s, prefix ++ "var a = [3]u8{ 1, 2, 3 }; a[i] = 9; v[1] = a[1];" ++ suffix, "start", 10);
}

test "lane borrows require a comptime index and cannot become plain pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn plain(p: *i32) i32 { return p.*; }
        \\fn load(p: anytype) i32 { return p.*; }
        \\export fn start() i32 { return probe(1); }
        \\fn probe(i: usize) i32 {
        \\    var v = @Vector(2, i32){ 1, @intCast(i) };
        \\    return
    ;
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ " plain(&v[0]); }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ " load(&v[i]); }", "start"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ " load(&v[2]); }", "start"));
    try testing.expectEqualStrings("index 2 outside vector of length 2", s.diagnostic.?.reason.lowering);
}

test "comptime vector remainder assignment checks every divisor" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn start() u32 {
        \\    return comptime blk: {
        \\        var v = @Vector(2, u32){ 0, 17 };
        \\        v %= @Vector(2, u32){ 1,
    ;
    const suffix = " }; break :blk v[1]; }; }";
    try tests.checkSource(&s, prefix ++ "5" ++ suffix, "start", 2);
    try testing.expectError(error.DivisionByZero, s.begin(prefix ++ "0" ++ suffix, "start"));
}

test "runtime vector division checks even an unused quotient" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn probe(d: u32) u32 {
        \\    const v = @divExact(@Vector(2, u32){ 12, 15 }, @Vector(2, u32){ 3, d });
        \\    return v[0];
        \\}
        \\export fn start() u32 { return probe(
    ;
    try tests.checkSource(&s, prefix ++ "5); }", "start", 4);
    try tests.checkSource(&s, prefix ++ "0); }", "start", error.DivisionByZero);
    try tests.checkSource(&s, prefix ++ "2); }", "start", error.UnexpectedRemainder);
}

test "comptime division retains dependent float vector lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(comptime T: type, x: @Vector(2, T), y: @Vector(2, T)) bool {
        \\    const v = @divFloor(x, y);
        \\    return v[0] == 2 and v[1] == -3;
        \\}
        \\export fn start() u8 { return @intFromBool(comptime probe(f16, [2]f16{ 5, -5 }, [2]f16{ 2, 2 })); }
    , "start", 1);
}

test "select preserves each float's bits for every two-lane mask" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn probe(bits: u8, yes: u64, no: u64) u64 {
        \\    const mask = @Vector(2, bool){ bits & 1 != 0, bits & 2 != 0 };
        \\    const a: @Vector(2, f32) = @bitCast(yes);
        \\    const b: @Vector(2, f32) = @bitCast(no);
        \\    return @bitCast(@select(f32, mask, a, b));
        \\}
        \\export fn main() u64 { return probe(0, 1, 2); }
    , "main");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:probe")) continue;
        const replay = try job.input.prepareReplay();
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        const yes = 0x7fc12345_80000000;
        const no = 0xff800000_00000001;
        for ([_]u64{ no, 0xff800000_80000000, 0x7fc12345_00000001, yes }, 0..) |expected, bits| {
            try testing.expectEqual(expected, try replay.execute(&.{ bits, yes, no }, &.{}, scratch, 16));
        }
        return;
    }
    return error.MissingProbe;
}

test "select chooses each lane after coercing both arms" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var mask = [3]bool{ false, true, false };
        \\    _ = &mask;
        \\    const a = @Vector(3, i8){ 1, -7, 3 };
        \\    const b = [3]i16{ 300, 400, 500 };
        \\    const v = @select(i16, mask, a, b);
        \\    if (v[0] != 300 or v[1] != -7 or v[2] != 500) return 1;
        \\    const x = @Vector(2, f64){ 1, -2 };
        \\    const y = @Vector(2, f64){ -3, 4 };
        \\    if (@select(f64, x < y, x, y)[1] != -2) return 2;
        \\    const zeros = @select(u0, mask, undefined, undefined);
        \\    comptime if (zeros[2] != 0) unreachable;
        \\    var empty = @Vector(0, i32){};
        \\    _ = &empty;
        \\    const none = @select(i32, empty, empty, undefined);
        \\    comptime if (@as(u0, @bitCast(none)) != 0) unreachable;
        \\    return 0;
        \\}
    , "start", 0);
    const prefix = "export fn start() u8 { const a = @Vector(2, u8){ 1, 2 }; return @select(u8, ";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "a, a, a)[0]; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@Vector(2, bool){ true, true }, a, [1]u8{ 0 })[0]; }", "start"));
}

test "pointer vector casts preserve each address and snapshot mutable lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check() u8 {
        \\    var a: @Vector(3, usize) = .{ 1, 0x8000000000000000, 0xffffffffffffffff };
        \\    _ = &a;
        \\    const p: @Vector(3, *anyopaque) = @ptrFromInt(a);
        \\    const expected = @Vector(3, *anyopaque){ @ptrFromInt(1), @ptrFromInt(0x8000000000000000), @ptrFromInt(0xffffffffffffffff) };
        \\    if (p[0] == expected[1] or p[2] != expected[2]) return 4;
        \\    if (@intFromPtr(p[0]) != 1 or @intFromPtr(p[1]) != 0x8000000000000000 or @intFromPtr(p[2]) != 0xffffffffffffffff) return 1;
        \\    var q: @Vector(3, *u16) = .{ @ptrFromInt(2), @ptrFromInt(4), @ptrFromInt(8) };
        \\    const before: @Vector(3, usize) = @intFromPtr(q);
        \\    q[1] = @ptrFromInt(10);
        \\    const after = @intFromPtr(q);
        \\    if (before[0] != 2 or before[1] != 4 or before[2] != 8 or after[1] != 10) return 2;
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    if (comptime check() != 0) return 3;
        \\    return check();
        \\}
    , "start", 0);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var l: u32 = 13;
        \\    var r: u32 = 29;
        \\    const p: @Vector(2, *u32) = .{ &l, &r };
        \\    const n = @intFromPtr(p);
        \\    if (n[0] != @intFromPtr(&l) or n[1] != @intFromPtr(&r)) return 1;
        \\    const q: @Vector(2, *u32) = @ptrFromInt(n);
        \\    if (q[0].* != 13 or q[1].* != 29) return 2;
        \\    return 0;
        \\}
    , "start", 0);
}

test "pointer vector casts widen and check every lane" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn check(n: u16) u8 {
        \\    const a: @Vector(4, u16) = .{ 4, 8, 65532, n };
        \\    const p: @Vector(4, *u32) = @ptrFromInt(a);
        \\    const b = @intFromPtr(p);
        \\    if (b[0] != 4 or b[1] != 8 or b[2] != 65532 or b[3] != n) return 1;
        \\    return 0;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { return check(12); }", "start", 0);
    try tests.checkSource(&s, source ++ "export fn start() u8 { return check(0); }", "start", error.ReachedUnreachable);
    try tests.checkSource(&s, source ++ "export fn start() u8 { return check(14); }", "start", error.ReachedUnreachable);
    inline for (.{ "*allowzero u32", "?*u32", "[*c]u32" }) |ptr| {
        try tests.checkSource(&s, "export fn start() u8 { const a: @Vector(2, usize) = .{ 4, 0 }; const p: @Vector(2, " ++ ptr ++ ") = @ptrFromInt(a); const b = @intFromPtr(p); return @intFromBool(b[0] != 4 or b[1] != 0); }", "start", 0);
    }
    const prefix = "export fn start() u8 { const a: @Vector(3, usize) = .{ 4, 8, 10 }; ";
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "const p: @Vector(3, *u32) = @ptrFromInt(a); _ = p; return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const p: @Vector(2, *u8) = @ptrFromInt(a); _ = p; return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "_ = @intFromPtr(a); return 0; }", "start"));
}

test "a vector result follows the inferred operand rather than the mask" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn lane(comptime V: type) type { return @typeInfo(V).vector.child; }
        \\fn pick(mask: anytype, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
        \\    return switch (@typeInfo(@TypeOf(mask))) {
        \\        .vector => @select(lane(@TypeOf(a)), mask, a, b),
        \\        else => unreachable,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const a: @Vector(3, f32) = .{ 0, -3, 7 };
        \\    const b: @Vector(3, f32) = .{ 2, 4, 6 };
        \\    const folded = comptime pick(a != @as(@Vector(3, f32), @splat(0)), a, b);
        \\    const actual = pick(a != @as(@Vector(3, f32), @splat(0)), a, b);
        \\    if (folded[0] != 2 or folded[1] != -3 or folded[2] != 7) return 1;
        \\    if (@reduce(.Or, actual != folded)) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "record vector fields preserve alignment, snapshots and neighboring bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { guard: u8, data: @Vector(4, f32), other: @Vector(3, u32) };
        \\export fn start() u8 {
        \\    var r = R{ .guard = 97, .data = [_]f32{ 1, 2, 3, 4 }, .other = .{ 11, 21, 31 } };
        \\    if (@alignOf(R) != 16 or @sizeOf(R) != 48 or @offsetOf(R, "other") != 16) return 1;
        \\    if (@intFromPtr(&r.other) % 16 != 0) return 2;
        \\    const saved = r.data;
        \\    r.data = .{ 5, 6, 7, 8 };
        \\    r.other[1] = 40;
        \\    r.other += .{ 0, 2, 0 };
        \\    if (saved[3] != 4 or r.data[3] != 8) return 3;
        \\    if (r.other[0] != 11 or r.other[1] != 42 or r.other[2] != 31) return 4;
        \\    if (r.guard != 97) return 5;
        \\    return 0;
        \\}
    , "start", 0);
}

test "record vector fields own their lanes across copies and pointer stores" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const V = @Vector(3, u16);
        \\    const R = struct { data: V };
        \\    var r: R = .{ .data = .{ 1, 258, 700 } };
        \\    const copy = r;
        \\    const ptr = &r.data;
        \\    if (@intFromPtr(ptr) == @intFromPtr(&copy.data)) return 3;
        \\    ptr.* = .{ 5, 30, 300 };
        \\    const sum = copy.data + ptr.*;
        \\    if (sum[0] != 6 or sum[1] != 288 or sum[2] != 1000) return 1;
        \\    ptr.* = @splat(11);
        \\    if (r.data[2] != 11 or copy.data[2] != 700) return 2;
        \\    return 0;
        \\}
    , "start", 0);
}

test "undefined vector locals use the lanes of the comptime type" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fill(comptime T: type, x: T) T {
        \\    var res: T = undefined;
        \\    inline for (0..@typeInfo(T).vector.len) |i| res[i] = x[i];
        \\    return res;
        \\}
        \\export fn start() u8 {
        \\    const v = fill(@Vector(3, f32), .{ 1.5, -2.0, 7.25 });
        \\    if (v[0] != 1.5 or v[1] != -2.0 or v[2] != 7.25) return 1;
        \\    return 0;
        \\}
    , "start", 0);
}

test "vector saturation clamps each exact result to the logical lane range" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (.{ i4, u4, i8, u8, i12, u12, i32, u32, i64, u64 }) |T| {
        const lo: i256 = std.math.minInt(T);
        const hi: i256 = std.math.maxInt(T);
        const inputs = [2][3]i256{ .{ hi, if (lo < 0) -2 else 1, 0 }, .{ 2, hi, lo } };
        const operands = [2][3]i256{ .{ 1, lo, 1 }, .{ 2, lo, 1 } };
        const shifts = [2][3]u16{ .{ @bitSizeOf(T), 256, 255 }, .{ 1, 0, 1 } };
        for (inputs, operands, shifts) |a, b, counts| {
            var buf: [2048]u8 = undefined;
            var w = Io.Writer.fixed(&buf);
            try w.print(
                \\export fn start() u8 {{
                \\    var v: @Vector(3, {0s}) = .{1any};
                \\    var counts: @Vector(3, u16) = .{2any};
                \\    _ = &counts;
                \\    const shifted: @Vector(3, {0s}) = v <<| counts;
                \\    if ((v <<| counts)[0] != shifted[0]) return 4;
                \\    var diff = v;
                \\    diff -|= .{3any};
                \\    v +|= .{3any};
                \\
            , .{ @typeName(T), a, counts, b });
            for (a, b, counts, 0..) |x, y, count, i| {
                const scaled = x * (@as(i256, 1) << @min(count, @bitSizeOf(T)));
                try w.print("if (v[{0d}] != {1d} or diff[{0d}] != {2d} or shifted[{0d}] != {3d}) return {4d};\n", .{
                    i, std.math.clamp(x + y, lo, hi), std.math.clamp(x - y, lo, hi), std.math.clamp(scaled, lo, hi), i + 1,
                });
            }
            try w.writeAll("return 0; }\x00");
            const source = buf[0 .. w.end - 1 :0];
            errdefer print("{s}\n", .{source});
            try tests.checkSource(&s, source, "start", 0);
        }
    }
}

test "vector bitcasts concatenate logical bits without scalar slot padding" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(x: i5) u8 {
        \\    const v: @Vector(4, i5) = .{ x, 6, -2, 11 };
        \\    const n: u20 = @bitCast(v);
        \\    if (n != 0x5f8d3) return 1;
        \\    const a: [5]u4 = @bitCast(v);
        \\    if (a[0] != 3 or a[1] != 13 or a[2] != 8 or a[3] != 15 or a[4] != 5) return 2;
        \\    const back: @Vector(4, i5) = @bitCast(a);
        \\    if (back[0] != -13 or back[2] != -2) return 3;
        \\    return 0;
        \\}
        \\export fn main() u8 { return probe(-13); }
    , "main", 0);
    try tests.checkSource(&s,
        \\fn probe(bits: u32) u8 {
        \\    const bytes: @Vector(4, u8) = @bitCast(bits);
        \\    if (bytes[0] != 0x45 or bytes[1] != 0x23 or bytes[2] != 0xc1 or bytes[3] != 0xff) return 4;
        \\    const f: f32 = @bitCast(bytes);
        \\    const words: @Vector(2, u16) = @bitCast(f);
        \\    if (words[0] != 0x2345 or words[1] != 0xffc1) return 5;
        \\    return 0;
        \\}
        \\export fn main() u8 { return probe(0xffc12345); }
    , "main", 0);
    // Little-endian bytes 1b 4f 88 2c d9 70 3a 5e b6 95. The last lane
    // starts in the low word and ends in the high word.
    try tests.checkSource(&s,
        \\fn probe(top: u20) u8 {
        \\    const v: @Vector(4, u20) = .{ 0x84f1b, 0xd92c8, 0xe3a70, top };
        \\    const bits: u80 = @bitCast(v);
        \\    if (bits != 0x95b65e3a70d92c884f1b) return 1;
        \\    const back: @Vector(4, u20) = @bitCast(bits);
        \\    if (back[3] != 0x95b65 or back[2] != 0xe3a70) return 2;
        \\    return 0;
        \\}
        \\export fn main() u8 { return probe(0x95b65); }
    , "main", 0);
    try testing.expectError(error.InvalidBitCast, s.begin("export fn main() u16 { const v: @Vector(3, u5) = @splat(1); return @bitCast(v); }", "main"));
}

test "vector bitcasts match a bit-at-a-time oracle" {
    try checkCastBits(i15, i20, "v");
    // Both the fourth input and the third output straddle bit 64.
    try checkCastBits(i21, i28, "@as(i84, @bitCast(v))");
    try checkCastBits(f16, f32, "v");
    try checkCastBits(f32, f64, "v");
    try checkCastBits(i16, f32, "v");
}

fn castLaneOracle(comptime To: type, comptime in: usize, inputs: []const u64, lane: usize) u64 {
    const out = @bitSizeOf(To);
    const Bits = @Int(.unsigned, out);
    var raw: Bits = 0;
    for (0..out) |bit| {
        const pos = lane * out + bit;
        const one: u1 = @truncate(inputs[pos / in] >> @intCast(pos % in));
        raw |= @as(Bits, one) << @intCast(bit);
    }
    if (@typeInfo(To) == .float) return raw;
    const signed: To = @bitCast(raw);
    return @bitCast(@as(i64, signed));
}

fn checkCastBits(comptime From: type, comptime To: type, comptime input: []const u8) !void {
    const in = @bitSizeOf(From);
    const out = @bitSizeOf(To);
    const count = 4 * in / out;
    const U = @Int(.unsigned, in);
    const pick = if (count == 3) "if (i == 1) w[1] else w[2]" else "w[1]";
    const result = if (@typeInfo(To) == .float) std.fmt.comptimePrint("@as(u{d}, @bitCast(x))", .{out}) else "@bitCast(@as(i64, x))";
    const source = std.fmt.comptimePrint(
        \\fn probe(a: u{0d}, b: u{0d}, c: u{0d}, d: u{0d}, i: u8) u64 {{
        \\    const v: @Vector(4, {1s}) = .{{ @bitCast(a), @bitCast(b), @bitCast(c), @bitCast(d) }};
        \\    const w: @Vector({2d}, {3s}) = @bitCast({4s});
        \\    const x = if (i == 0) w[0] else {5s};
        \\    return {6s};
        \\}}
        \\export fn main() u64 {{ return probe(0, 1, 2, 3, 0); }}
    , .{ in, @typeName(From), count, @typeName(To), input, pick, result });
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(source, "main");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:probe")) continue;
        const replay = try job.input.prepareReplay();
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        var rng = std.Random.DefaultPrng.init(0xca57);
        for (0..64) |sample| {
            var args: [5]u64 = undefined;
            for (args[0..4]) |*x| x.* = rng.random().int(U);
            if (From == f32 and sample == 0) args = .{ 0x7fc12345, 0x80000000, 1, 0xfff80000, 0 };
            for (0..count) |lane| {
                args[4] = lane;
                const expected = castLaneOracle(To, in, args[0..4], lane);
                errdefer print("{s} to {s}, sample {d}, lane {d}, inputs {any}\n", .{ @typeName(From), @typeName(To), sample, lane, args[0..4].* });
                try testing.expectEqual(expected, try replay.execute(&args, &.{}, scratch, 16));
            }
        }
        return;
    }
    return error.MissingProbe;
}

test "indexing vector arithmetic evaluates both operands once without creating a writable lane" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn next(p: *u32) u32 {
        \\    p.* += 1;
        \\    return p.*;
        \\}
        \\export fn main() u8 {
        \\    var left: u32 = 0;
        \\    var right: u32 = 1;
        \\    const x = (@Vector(3, u32){ 9, next(&left), 4 } + @Vector(3, u32){ 7, next(&right), 6 })[1];
        \\    if (left != 1 or right != 2 or x != 3) return 1;
        \\    const a: @Vector(3, f32) = .{ 2, 9, -7 };
        \\    const b: @Vector(3, f32) = .{ 3, 4, 2 };
        \\    if (@divTrunc(a, b)[2] != -3 or @divFloor(a, b)[2] != -4) return 2;
        \\    return @intFromFloat((a * b)[1]);
        \\}
    , "main", 36);

    const start = "export fn main() u32 { const v: @Vector(2, u32) = .{ 1, 2 }; ";
    try testing.expectError(error.IndexOutOfBounds, s.compile(start ++ "return (v + v)[2]; }", "main"));
    try testing.expectError(error.TypeMismatch, s.compile(start ++ "(v + v)[0] = 3; return 0; }", "main"));
    try testing.expectError(error.RuntimeArgument, s.begin("fn pick(i: usize) u32 { const v: @Vector(2, u32) = .{ @intCast(i), 2 }; return (v + v)[i]; } export fn main() u32 { return pick(1); }", "main"));

    const pick = "fn pick(i: usize) u32 { const v: @Vector(2, u32) = .{ 1, 2 }; return (v + v)[i]; }";
    try tests.checkSource(&s, pick ++ "export fn main() u32 { return pick(1); }", "main", 4);
    const image = try s.compile(pick ++ "export fn main() u32 { return pick(2); }", "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .signal = .ILL });
}

test "a moved vector keeps its reflected shape and uses the scalar float peer for each lane" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\noinline fn inspect(v: anytype, f: anytype) u8 {
        \\    const T = @TypeOf(v, f);
        \\    switch (@typeInfo(T)) {
        \\        .vector => |info| {
        \\            if (info.child != @TypeOf(f[1], v[1])) return 1;
        \\            var values: [2]T = undefined;
        \\            @memset(&values, v);
        \\            const lanes: [info.len]info.child = values[1];
        \\            values[1] = f;
        \\            if (values[1][1] != 0.5 or lanes[0] != 13 or lanes[2] != 16777215) return 2;
        \\            return @intFromFloat(lanes[1]);
        \\        },
        \\        else => unreachable,
        \\    }
        \\}
        \\fn run(x: u24) u8 {
        \\    var a = [_]@Vector(3, u24){ .{ 13, x, 16777215 }, .{ 4, 5, 6 }, .{ 7, 8, 9 } };
        \\    @memmove(a[1..], a[0..2]);
        \\    return inspect(a[1], @Vector(3, f32){ 1, 0.5, 3 });
        \\}
        \\export fn main() u8 { return run(42); }
    , "main", 42);

    const prefix =
        \\fn run(x: u25) void {
        \\    const a = [_]@Vector(3, u25){ .{ 13, x, 23 } };
        \\    var b = [_]@Vector(3, f32){ .{ 1, 2, 3 } };
    ;
    const suffix = "} export fn main() u8 { run(42); return 0; }";
    inline for (.{ "@memset(&b, a[0]);", "@memcpy(&b, &a);", "b[0] = @as(@TypeOf(b[0], a[0]), a[0]);" }) |stmt| {
        try testing.expectError(error.TypeMismatch, s.compile(prefix ++ stmt ++ suffix, "main"));
    }
}

test "array bitcasts skip vector tail padding and narrow lane padding" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\export fn main() u8 {
        \\    const Src = [2][2]@Vector(4, u5);
        \\    const a: Src = .{
        \\        .{ .{ 3, 19, 7, 31 }, .{ 2, 30, 10, 17 } },
        \\        .{ .{ 4, 21, 26, 12 }, .{ 6, 27, 1, 23 } },
        \\    };
    ;
    try tests.checkSource(&s, prefix ++
        \\    const Dest = [5]@Vector(2, u8);
        \\    const expected: Dest = .{ .{ 0x63, 0x9e }, .{ 0x2f, 0xbc }, .{ 0x8a, 0xa4 }, .{ 0x6a, 0x66 }, .{ 0x76, 0xb8 } };
        \\    const S = struct {
        \\        fn check(src: Src) bool {
        \\            const b: Dest = @bitCast(src);
        \\            for (b, expected) |got, want| {
        \\                if (got[0] != want[0] or got[1] != want[1]) return false;
        \\            }
        \\            return true;
        \\        }
        \\    };
        \\    if (!comptime S.check(a)) return 0;
        \\    return @intFromBool(S.check(a));
        \\}
    , "main", 1);
    try testing.expectError(error.InvalidBitCast, s.begin(prefix ++
        \\    const b: [4]@Vector(2, u8) = @bitCast(a);
        \\    return b[0][0];
        \\}
    , "main"));
}

test "vector slice stores preserve neighbors and previously loaded lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(i: usize) u8 {
        \\    var a = [_]@Vector(3, u8){ .{ 1, 2, 3 }, .{ 4, 5, 6 }, .{ 7, 8, 9 } };
        \\    const view: []@Vector(3, u8) = &a;
        \\    const old = view[i];
        \\    view[i] = view[2];
        \\    view[i][1] = 13;
        \\    if (a[1][0] != 7 or a[1][1] != 13 or a[1][2] != 9) return 1;
        \\    if (a[0][2] != 3 or a[2][0] != 7 or a[2][1] != 8) return 2;
        \\    return old[1];
        \\}
        \\export fn main() u8 { return probe(1); }
    , "main", 5);
}

test "vector fill snapshots narrow lanes and leaves array copies alone" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var a = [_]@Vector(2, i9){ .{ 1, 2 }, .{ -201, 173 }, .{ 7, 8 } };
        \\    const copy = a;
        \\    var saved: [3]@Vector(2, i9) = undefined;
        \\    saved = a;
        \\    @memset(&a, a[1]);
        \\    if (a[0][0] != -201 or a[2][1] != 173) return 1;
        \\    if (copy[0][1] != 2 or copy[2][0] != 7) return 2;
        \\    if (saved[0][1] != 2 or saved[2][0] != 7) return 3;
        \\    return 0;
        \\}
    , "main", 0);
}

const bool_bits =
    \\fn bits(comptime T: type, a: []const T) u8 {
    \\    var result: u8 = 0;
    \\    for (a) |b| result = result * 2 + @as(u8, @intFromBool(b));
    \\    return result;
    \\}
    \\
;

test "integer comparisons produce independent bool arrays in lane order" {
    inline for (.{ "<", "<=", "==", "!=", ">=", ">" }, .{ 9, 13, 4, 11, 6, 2 }) |op, expected| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try tests.checkSource(&s, bool_bits ++ std.fmt.comptimePrint(
            \\fn probe(x: i32) u8 {{
            \\    var a: @Vector(4, i32) = .{{ x, -1, 0, 42 }};
            \\    const b: @Vector(4, i32) = .{{ 0, -1, -1, 43 }};
            \\    const result: [4]bool = a {s} b;
            \\    a[0] = 0;
            \\    return bits(bool, &result);
            \\}}
            \\export fn main() u8 {{ return probe(-2147483648); }}
        , .{op}), "main", expected);
    }
}

test "by-value array prefixes compare with comptime vector lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const probe =
        \\fn probe(a: [19]u16) u4 {
        \\    const V = @Vector(4, u16);
        \\    const weights: V = comptime blk: {
        \\        var w: [4]u16 = undefined;
        \\        for (0..4) |i| w[i] = 3 - i;
        \\        break :blk w;
        \\    };
        \\    const mask = a[0..4].* != @as(@Vector(4, u8), @splat(0));
        \\    return @intCast(@reduce(.Max, @intFromBool(mask) * weights));
        \\}
    ;
    try tests.checkSource(&s, probe ++
        \\export fn main() u8 {
        \\    var a: [19]u16 = @splat(0);
        \\    a[4] = 5;
        \\    if (probe(a) != 0) return 1;
        \\    a[2] = 256;
        \\    const before = probe(a);
        \\    a[0] = 3;
        \\    return @as(u8, before) * 16 + probe(a);
        \\}
    , "main", 19);
    try testing.expectError(error.TypeMismatch, s.begin(probe ++ "export fn main() u8 { const a: [18]u16 = @splat(0); return probe(a); }", "main"));
}

test "comptime wide and byte vector comparisons keep individual bool lanes" {
    // Wide lanes: < = > <. Byte lanes 0, 2, 5, 7: > = < >.
    inline for (.{ "<", "<=", "==", "!=", ">=", ">" }, .{ 0x92, 0xd6, 0x44, 0xbb, 0x6d, 0x29 }) |op, expected| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try tests.checkSource(&s, bool_bits ++ std.fmt.comptimePrint(
            \\fn Mask(comptime T: type) type {{ return @Vector(@typeInfo(T).vector.len, bool); }}
            \\inline fn cmp(comptime T: type, a: T, b: T) Mask(T) {{ return a {s} b; }}
            \\export fn main() u8 {{
            \\    const mask = comptime cmp(@Vector(4, i193),
            \\        .{{ -1, 7, 0x100000000000000000000000000000001, -0x100000000000000000000000000000000 }},
            \\        .{{ 0, 7, 1, -1 }});
            \\    const bytes = comptime cmp(@Vector(8, u8), .{{ 255, 1, 4, 5, 6, 0, 0, 128 }}, .{{ 0, 2, 4, 3, 9, 1, 0, 127 }});
            \\    const result = [8]bool{{ mask[0], mask[1], mask[2], mask[3], bytes[0], bytes[2], bytes[5], bytes[7] }};
            \\    return bits(bool, &result);
            \\}}
        , .{op}), "main", expected);
    }
}

test "mixed vector comparisons use the lane type range in computed results" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    const mask = @Vector(2, f32){ 0, 1 } < @Vector(2, i32){ 1, 0 };
        \\    return @intFromBool(mask[0]);
        \\}
    , "start"));
    try tests.checkSource(&s,
        \\fn Mask(T: type) type { return @Vector(@typeInfo(T).vector.len, bool); }
        \\inline fn below(x: anytype) Mask(@TypeOf(x)) {
        \\    return @Vector(3, i8){ 0, -1, 1 } < x;
        \\}
        \\fn check() u8 {
        \\    const v = below(@Vector(3, f32){ -0.0, -0.5, -1.0 });
        \\    if (v[0] or !v[1] or v[2]) return 1;
        \\    return 21;
        \\}
        \\export fn start() u8 { return check() + comptime check(); }
    , "start", 42);
}

test "comptime float vector comparisons preserve operand order and unordered lanes" {
    // In lane order: less, equal (signed zeros), greater, unordered.
    inline for (.{ "<", "<=", "==", "!=", ">=", ">" }, .{ 8, 12, 4, 11, 6, 2 }) |op, expected| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try tests.checkSource(&s, bool_bits ++ std.fmt.comptimePrint(
            \\fn Mask(comptime T: type) type {{ return @Vector(@typeInfo(T).vector.len, bool); }}
            \\inline fn cmp(comptime T: type, a: T, b: T) Mask(T) {{ return a {s} b; }}
            \\export fn main() u8 {{
            \\    const nan: f32 = @bitCast(@as(u32, 0x7fc00000));
            \\    const mask = comptime cmp(@Vector(4, f32), .{{ -2, -0.0, 1, nan }}, .{{ 1, 0.0, -2, 0 }});
            \\    const result = [4]bool{{ mask[0], mask[1], mask[2], mask[3] }};
            \\    return bits(bool, &result);
            \\}}
        , .{op}), "main", expected);
    }
}

test "boolean operators compose with comparison results across all four input pairs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, bool_bits ++
        \\fn probe(x: i32) u8 {
        \\    const a: @Vector(4, i32) = .{ x, -1, 0, 42 };
        \\    const b: @Vector(4, i32) = .{ 0, -1, -1, 43 };
        \\    const lt: @Vector(4, bool) = a < b;
        \\    var p: @Vector(4, bool) = [4]bool{false, false, true, true};
        \\    const q: @Vector(4, bool) = .{true, false, true, false};
        \\    const both: [4]bool = p & q;
        \\    const either: [4]bool = p | q;
        \\    const diff = p ^ q;
        \\    p[0] = true;
        \\    if (bits(bool, &both) != 2 or bits(bool, &either) != 11) return 6;
        \\    if (!@reduce(.And, diff == lt)) return 7;
        \\    if (bits(bool, &@as([4]bool, ~diff)) != 6) return 8;
        \\    return 0;
        \\}
        \\export fn main() u8 { return probe(-2147483648); }
    , "main", 0);
}

test "generic boolean vector parameters compose with computed lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn either(comptime T: type, x: T, y: T) T { return x | y; }
        \\fn probe(comptime T: type, x: T, y: T) u8 {
        \\    const a = x & y;
        \\    const b = either(T, x, y);
        \\    const c = (x ^ a) | (a ^ y);
        \\    if (a[0] or a[1] or a[2] or !a[3]) return 1;
        \\    if (b[0] or !b[1] or !b[2] or !b[3]) return 2;
        \\    if (c[0] or !c[1] or !c[2] or c[3]) return 3;
        \\    return 42;
        \\}
        \\fn pass(comptime T: type, comptime x: T, comptime y: T) u8 { return probe(T, x, y); }
        \\export fn start() u8 {
        \\    return pass(@Vector(4, bool), .{ false, true, false, true }, .{ false, false, true, true });
        \\}
    , "start", 42);
}

test "comptime byte vector AND keeps constant lanes at packed widths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn both(comptime T: type, x: T, y: T) T { return x & y; }
        \\export fn start() u8 {
        \\    const v = comptime both(@Vector(8, u8), .{ 0xab, 2, 3, 4, 5, 6, 7, 0x7e }, .{ 0x3c, 1, 2, 3, 4, 5, 6, 0x99 });
        \\    return if (v[0] == 0x28 and v[7] == 0x18) 42 else 1;
        \\}
    , "start", 42);
}

test "boolean vector operators reject different lengths and integer lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const start = "export fn main() u8 { const a = @Vector(2, bool){true, false}; const b = a ";
    const end = "; return @intFromBool(b[0]); }";
    try testing.expectError(error.TypeMismatch, s.begin(start ++ "^ @Vector(2, u1){1, 0}" ++ end, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(start ++ "== @Vector(3, bool){true, false, true}" ++ end, "main"));
}

test "dependent bool vectors preserve lane order through both negations and conversion to u1" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(comptime T: type, x: @Vector(3, T)) u8 {
        \\    const a: @Vector(3, u1) = @intFromBool(x);
        \\    const b = @intFromBool(!x);
        \\    const c: [3]bool = ~x;
        \\    if (a[0] != 1 or a[1] != 1 or a[2] != 0) return 1;
        \\    if (b[0] != 0 or b[1] != 0 or b[2] != 1) return 2;
        \\    if (c[0] or c[1] or !c[2]) return 3;
        \\    return 0;
        \\}
        \\export fn main() u8 {
        \\    if (comptime probe(bool, [3]bool{ true, true, false }) != 0) return 4;
        \\    return probe(bool, [3]bool{ true, true, false });
        \\}
    , "main", 0);
}

test "indirect signed vector counts exclude padding and return narrow lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(comptime T: type, x: T) u8 {
        \\    const l: @Vector(3, u8) = @clz(x);
        \\    const r = @ctz(x);
        \\    const p = @popCount(x);
        \\    if (l[0] != 129 or l[1] != 0 or l[2] != 62) return 1;
        \\    if (r[0] != 129 or r[1] != 1 or r[2] != 65) return 2;
        \\    if (p[0] != 0 or p[1] != 128 or p[2] != 2) return 3;
        \\    return 0;
        \\}
        \\fn check(comptime T: type, comptime a: T) u8 {
        \\    if (comptime probe(T, a) != 0) return 4;
        \\    return probe(T, a);
        \\}
        \\export fn main() u8 { return check(@Vector(3, i129), .{ 0, -2, 6 << 64 }); }
    , "main", 0);
}

test "byte swap widens signed scalars and unsigned lanes to a computed byte width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn alignBits(bits: u16) u16 { return (bits + 7) & ~@as(u16, 7); }
        \\fn scalar(comptime T: type) type { return switch (@typeInfo(T)) { .vector => |v| v.child, else => T }; }
        \\fn replace(comptime T: type, comptime S: type) type { return switch (@typeInfo(T)) { .vector => |v| @Vector(v.len, S), else => S }; }
        \\fn rounded(comptime T: type) type {
        \\    return replace(T, switch (@typeInfo(scalar(T))) {
        \\        .int => |i| @Int(i.signedness, alignBits(i.bits)),
        \\        else => unreachable,
        \\    });
        \\}
        \\inline fn swap(comptime T: type, x: T) rounded(T) { return @byteSwap(@as(rounded(T), x)); }
        \\fn probe(x: i9, y: @Vector(2, u17)) u8 {
        \\    if (swap(i9, x) != -257) return 1;
        \\    const z = swap(@Vector(2, u17), y);
        \\    if (z[0] != 0x452301 or z[1] != 256) return 2;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    if (comptime swap(i9, -2) != -257) return 3;
        \\    const z = comptime swap(@Vector(2, u17), .{ 0x12345, 256 });
        \\    if (z[0] != 0x452301 or z[1] != 256) return 4;
        \\    return probe(-2, .{ 0x12345, 256 });
        \\}
    , "start", 42);
}

test "multiword vector byte swaps cross word boundaries without moving lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn swap(comptime T: type, x: T) T { return @byteSwap(x); }
        \\fn probe(comptime T: type, x: T) u8 {
        \\    const a = swap(T, x);
        \\    if (a[0] != 0x23 << 128 or a[1] != 1) return 1;
        \\    return 0;
        \\}
        \\fn check(comptime T: type, comptime x: T) u8 {
        \\    const a = comptime swap(T, x);
        \\    if (a[0] != 0x23 << 128 or a[1] != 1) return 2;
        \\    return probe(T, x);
        \\}
        \\export fn main() u8 { return check(@Vector(2, u136), .{ 0x23, 1 << 128 }); }
    , "main", 0);
}

test "integer vector bits use logical widths and preserve lane order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(x: i5) u8 {
        \\    const V = @Vector(4, i5);
        \\    const a: V = .{ 0, x, 4, -1 };
        \\    const b: V = .{ -1, 3, 6, 8 };
        \\    const l: @Vector(4, u3) = @clz(a);
        \\    const r = @ctz(a);
        \\    const p = @popCount(a);
        \\    const nested = @clz(p);
        \\    if (l[0] != 5 or l[1] != 0 or l[2] != 2) return 1;
        \\    if (r[0] != 5 or r[1] != 4 or r[2] != 2) return 2;
        \\    if (p[1] != 1 or p[3] != 5 or nested[1] != 2) return 3;
        \\    const inv = ~a;
        \\    const both = a & b;
        \\    const either = a | b;
        \\    const diff = a ^ b;
        \\    if (inv[1] != 15 or inv[2] != -5 or both[2] != 4) return 4;
        \\    if (either[1] != -13 or diff[2] != 2 or diff[3] != -9) return 5;
        \\    return 0;
        \\}
        \\export fn main() u8 { return probe(-16); }
    , "main", 0);
}

test "dependent vector parameters preserve both words and widen count lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime T: type, comptime n: u32, x: @Vector(n, T), expected: @Vector(n, u32)) u8 {
        \\    const l = @clz(x);
        \\    const r = @ctz(x);
        \\    const p = @popCount(x);
        \\    if (l[0] != expected[0] or l[1] != expected[1] or l[2] != expected[2]) return 1;
        \\    if (r[0] != 65 or r[1] != 64 or r[2] != 1) return 2;
        \\    if (p[0] != 0 or p[1] != 1 or p[2] != 64) return 3;
        \\    const rev = @bitReverse(x);
        \\    const inv = ~x;
        \\    if (rev[1] != 1 or inv[2] != 1) return 4;
        \\    return 0;
        \\}
        \\export fn main() u8 {
        \\    const x = @Vector(3, i65){ 0, -18446744073709551616, -2 };
        \\    const e = @Vector(3, u7){ 65, 0, 0 };
        \\    if (comptime check(i65, 3, x, e) != 0) return 5;
        \\    return check(i65, 3, x, e);
        \\}
    , "main", 0);
}

test "vector bit operations exclude padding and handle zero-width lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(x: i24) u8 {
        \\    const v = @Vector(2, i24){ x, 0x123456 };
        \\    const swapped = @byteSwap(v);
        \\    const reversed = @bitReverse(v);
        \\    if (swapped[0] != -65537 or swapped[1] != 0x563412) return 1;
        \\    if (reversed[0] != 0x7fffff or reversed[1] != 0x6a2c48) return 2;
        \\    const z: @Vector(3, u0) = @splat(0);
        \\    const counts = @clz(@ctz(@popCount(z)));
        \\    if (counts[2] != 0) return 3;
        \\    const w = @as(@Vector(64, u128), @splat(0x10000000000000000));
        \\    const leading = @clz(w);
        \\    if (leading[63] != 63) return 4;
        \\    return 0;
        \\}
        \\export fn main() u8 { return probe(-2); }
    , "main", 0);
}

test "vector and snapshots bytes before a mutating right splat and widens once" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn change(a: []u8) u9 { a[0] += 1; return 271; }
        \\fn probe(a: []u8) u8 {
        \\    const b = @as(@Vector(8, u8), a[0..8].*) & @as(@Vector(8, u9), @splat(change(a)));
        \\    if (b[0] != 13 or b[7] != 7 or a[0] != 30) return 1;
        \\    return 0;
        \\}
        \\export fn main() u8 {
        \\    var a = [_]u8{ 29, 1, 2, 3, 4, 5, 6, 7 };
        \\    return probe(&a);
        \\}
    , "main", 0);
}

test "runtime array vector conversions require the entire lane range in both directions" {
    const lanes = .{ u3, i3, i4, u8, i8, i16 };
    inline for (lanes) |From| {
        inline for (lanes) |To| {
            const fits = std.math.minInt(From) >= std.math.minInt(To) and std.math.maxInt(From) <= std.math.maxInt(To);
            inline for (.{ true, false }) |to_vector| {
                const src = if (to_vector) [2]From else @Vector(2, From);
                const dst = if (to_vector) @Vector(2, To) else [2]To;
                const program = std.fmt.comptimePrint(
                    \\export fn main() u8 {{
                    \\    var a: {s} = .{{ 0, 1 }};
                    \\    _ = &a;
                    \\    const b: {s} = a;
                    \\    return @intFromBool(b[1] == 1);
                    \\}}
                , .{ @typeName(src), @typeName(dst) });
                var s = Session.init(testing.allocator);
                defer s.deinit();
                if (fits) try s.begin(program, "main") else try testing.expectError(error.TypeMismatch, s.begin(program, "main"));
            }
        }
    }
}

test "array conversions read edited file vector lanes at runtime and comptime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const b: [3]f64 = floats;
        \\fn get(i: usize) u8 {
        \\    const a: [3]i32 = ints;
        \\    return @intCast(a[i] + @as(i32, @intFromFloat(b[i])));
        \\}
        \\export fn start() u8 { return get(1) + comptime get(2); }
    ;
    const ints = "const ints: @Vector(3, i16) = .{ 5, -2, 40 };\n";
    const floats = "const floats = @Vector(3, f32){ 0.5, 7.5, -3.25 };\n";
    try tests.checkSource(&s, ints ++ floats ++ body, "start", 42);
    try tests.checkSource(&s, "const ints: @Vector(3, i16) = .{ 5, -4, 47 };\n" ++ floats ++ body, "start", 47);
    try tests.checkSource(&s, ints ++ floats ++ body, "start", 42);
    try tests.checkSource(&s, ints ++ "const floats = @Vector(3, f32){ 0.5, 7.5, -6.25 };\n" ++ body, "start", 39);
    try testing.expectError(error.ArrayLengthMismatch, s.begin(ints ++ "export fn start() i16 { const a: [2]i16 = ints; return a[0]; }", "start"));
}

test "array vector conversions check length and distinguish bool from u1" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const start = "export fn main() u8 { var a = [2]bool{true, false}; _ = &a; const v: ";
    const end = " = a; return @intFromBool(v[0]); }";
    try testing.expectError(error.TypeMismatch, s.begin(start ++ "@Vector(3, bool)" ++ end, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(start ++ "@Vector(2, u1)" ++ end, "main"));
    const vector = "export fn main() u8 { const v = @Vector(2, u1){1, 0}; const a: ";
    try testing.expectError(error.TypeMismatch, s.begin(vector ++ "[2]bool = v; return @intFromBool(a[0]); }", "main"));
    try testing.expectError(error.ArrayLengthMismatch, s.begin(vector ++ "[3]u1 = v; return a[0]; }", "main"));
}

test "packed comparison masks expand to one bool per array element" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var a = [16]u8{ 1, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 0, 1 };
        \\    const v: @Vector(16, u8) = a;
        \\    a[15] = 0;
        \\    const mask = v == @as(@Vector(16, u8), @splat(1));
        \\    const b: [16]bool = mask;
        \\    if (!b[0] or b[1] or !b[7] or b[8] or !b[9] or !b[15]) return 1;
        \\    return 42;
        \\}
    , "main", 42);
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    const a = [16]u8{ 1, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 0, 1 };
        \\    const v: @Vector(16, u8) = a;
        \\    const mask = v == @as(@Vector(16, u8), @splat(1));
        \\    const inverse = @intFromBool(!mask);
        \\    if (inverse[0] != 0 or inverse[8] != 1 or inverse[9] != 0 or inverse[14] != 1) return 2;
        \\    return 42;
        \\}
    , "main", 42);
}

test "array vector conversions coerce each constant and append only the destination sentinel" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    const v: @Vector(2, u8) = [2:99]i16{ 255, 42 };
        \\    const b: [2:7]i16 = v;
        \\    if (b[2] != 7 or b[0] != 255) return 1;
        \\    return @intCast(b[1]);
        \\}
    , "main", 42);
}

test "an inferred mutable float vector copies even a single half lane" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(v: @Vector(1, f16)) u8 {
        \\    var copy = v;
        \\    if (copy[0] != -1.5) return 1;
        \\    copy[0] = 0.25;
        \\    if (copy[0] != 0.25 or v[0] != -1.5) return 2;
        \\    return 0;
        \\}
        \\export fn main() u8 { return probe(.{-1.5}); }
    , "main", 0);
}

test "pointer and string arrays keep logical lane order at runtime and comptime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const a: u16 = 17;
        \\const b: u16 = 29;
        \\const c: u16 = 43;
        \\fn check() u8 {
        \\    var ptrs: [3]*const u16 = .{ &c, &a, &b };
        \\    const v: @Vector(3, *const u16) = ptrs;
        \\    ptrs[1] = &b;
        \\    if (v[0] != &c or &a != v[1] or v[2] != &b) return 1;
        \\    const bytes: @Vector(5, u8) = "Z\x00q!7".*;
        \\    if (bytes[0] != 90 or bytes[1] != 0 or bytes[2] != 113 or bytes[3] != 33 or bytes[4] != 55) return 2;
        \\    const name: @Vector(3, u8) = @typeName(u16).*;
        \\    const delta: @Vector(3, u8) = "AcB".*;
        \\    const sum = name + delta;
        \\    if (sum[0] != 182 or sum[1] != 148 or sum[2] != 120) return 3;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, source ++ "\nexport fn start() u8 { return check(); }", "start", 42);
    try tests.checkSource(&s, source ++ "\nexport fn start() u8 { return comptime check(); }", "start", 42);
}

test "extended float vectors peer with tuples in either order and retain their slice stride" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn Window(comptime T: type) type { return struct { values: []const T }; }
        \\fn same(comptime V: type, a: V, b: V) bool {
        \\    const T = @typeInfo(V).vector.child;
        \\    const window = Window(T){ .values = &@as([3]T, a) };
        \\    return equal(T, window.values, &@as([3]T, b));
        \\}
        \\fn equal(comptime T: type, a: []const T, b: []const T) bool {
        \\    for (a, b) |x, y| if (x != y) return false;
        \\    return true;
        \\}
        \\inline fn eq(a: anytype, b: anytype) bool { return same(@TypeOf(a, b), a, b); }
        \\fn probe(comptime T: type) u8 {
        \\    var a: @Vector(3, T) = .{ -3, 5, 8 };
        \\    _ = &a;
        \\    const v = @abs(a);
        \\    if (!eq(v, .{ 3, 5, 8 })) return 1;
        \\    if (eq(.{ 3, 5, 9 }, v)) return 2;
        \\    return 42;
        \\}
        \\fn check() u8 { return if (probe(f80) == 42) probe(f128) else 0; }
    ;
    try tests.checkSource(&s, source ++ "\nexport fn start() u8 { return check(); }", "start", 42);
    try tests.checkSource(&s, source ++ "\nexport fn start() u8 { return comptime check(); }", "start", 42);
}

test "extended float vectors snapshot mutable arrays at runtime and comptime" {
    inline for (.{ "f80", "f128" }) |ty| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        const source = std.fmt.comptimePrint(
            \\fn check() u8 {{
            \\    var a: [2]{s} = .{{ 1.5, -2.5 }};
            \\    const v: @Vector(2, {s}) = a;
            \\    a[0] = 0;
            \\    if (v[0] != 1.5 or v[1] != -2.5) return 1;
            \\    return 42;
            \\}}
        , .{ ty, ty });
        try tests.checkSource(&s, source ++ "\nexport fn start() u8 { return check(); }", "start", 42);
        try tests.checkSource(&s, source ++ "\nexport fn start() u8 { return comptime check(); }", "start", 42);
    }
}

test "extended float vectors snapshot only arrays with compatible shape" {
    inline for (.{ "@Vector(3, f128)", "@Vector(2, u128)" }) |dest| {
        inline for (.{ "", "comptime " }) |mode| {
            var s = Session.init(testing.allocator);
            defer s.deinit();
            try testing.expectError(error.TypeMismatch, s.begin(
                "fn check() u8 { var a: [2]f128 = .{ 1.5, -2.5 }; const v: " ++ dest ++
                    " = a; a[0] = 0; _ = v; return 42; }\nexport fn start() u8 { return " ++ mode ++ "check(); }",
                "start",
            ));
        }
    }
}

test "compound vector assignment coerces array elements and tuple arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check() u8 {
        \\    const V = @Vector(3, i32);
        \\    var v: V = .{ 1, 0, 0 };
        \\    for ([_]V{ .{ 0, 2, 0 }, .{ 0, 0, 3 } }) |it| v += it;
        \\    const tuple = .{ 4, 5, 6 };
        \\    v += tuple;
        \\    return @intCast(v[0] + 2 * v[1] + 3 * v[2]);
        \\}
        \\export fn start() u8 { return check() + comptime check(); }
    , "start", 92);
}

test "array vector conversions widen floats without sharing mutable storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var a = [3]f16{ -1.5, 0.25, 42.5 };
        \\    var v: @Vector(3, f32) = a;
        \\    a[0] = 0;
        \\    const b: [3]f64 = v;
        \\    v[2] = 0;
        \\    if (b[0] != -1.5 or b[1] != 0.25 or b[2] != 42.5) return 1;
        \\    return 42;
        \\}
    , "main", 42);
}

test "array vector conversions widen logical lanes before storing independent snapshots" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(x: u8) u8 {
        \\    var a = [3]u8{ x, 0, 128 };
        \\    var v: @Vector(3, i16) = a;
        \\    a[0] = 0;
        \\    v[1] = -32768;
        \\    const b: [3]i32 = v;
        \\    v[2] = -1;
        \\    if (b[0] != 255 or b[1] != -32768 or b[2] != 128) return 1;
        \\    v = a;
        \\    if (v[0] != 0 or v[2] != 128) return 2;
        \\    var c: [3]i32 = undefined;
        \\    c = v;
        \\    return @intCast(c[2] - 86);
        \\}
        \\export fn main() u8 { return probe(255); }
    , "main", 42);
}

test "bool vector fields pack partial bytes and preserve snapshots and adjacent fields" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { guard: u8, flags: @Vector(9, bool), tail: u8, small: @Vector(2, bool) };
        \\export fn start() u32 {
        \\    if (@sizeOf(@Vector(2, bool)) != 1 or @alignOf(@Vector(2, bool)) != 1) return 1;
        \\    if (@sizeOf(@Vector(9, bool)) != 2 or @alignOf(@Vector(9, bool)) != 2) return 2;
        \\    if (@sizeOf(S) != 6 or @alignOf(S) != 2) return 3;
        \\    if (@offsetOf(S, "guard") != 2 or @offsetOf(S, "flags") != 0 or @offsetOf(S, "tail") != 3 or @offsetOf(S, "small") != 4) return 4;
        \\    var a = S{ .guard = 17, .flags = .{ true, false, false, true, false, false, false, false, true }, .tail = 25, .small = @splat(false) };
        \\    const copy = a;
        \\    a.flags = @splat(false);
        \\    a.small = .{ false, true };
        \\    a.flags[8] = true;
        \\    a.flags[1] = true;
        \\    a.flags[3] = true;
        \\    a.flags[1] = false;
        \\    if (!copy.flags[8] or copy.flags[7] or !copy.flags[3] or !copy.flags[0]) return 5;
        \\    if (!a.flags[8] or !a.flags[3] or a.flags[1] or a.flags[0] or a.small[0] or !a.small[1]) return 6;
        \\    return @as(u32, a.guard) + a.tail;
        \\}
    , "start", 42);
}

test "bool vector fields use Zig bit order and round three bytes to four" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { before: u8, flags: @Vector(17, bool), after: u8 };
        \\export fn start() u8 {
        \\    if (@sizeOf(@Vector(17, bool)) != 4 or @alignOf(@Vector(17, bool)) != 4) return 1;
        \\    if (@sizeOf(R) != 8 or @alignOf(R) != 4) return 2;
        \\    if (@offsetOf(R, "before") != 4 or @offsetOf(R, "flags") != 0 or @offsetOf(R, "after") != 5) return 3;
        \\    var r = R{ .before = 17, .flags = @splat(true), .after = 25 };
        \\    r.flags[7] = false;
        \\    r.flags[8] = false;
        \\    const bytes: *const [8]u8 = @ptrCast(&r);
        \\    if (bytes[0] != 127 or bytes[1] != 254 or bytes[2] & 1 != 1) return 4;
        \\    if (!r.flags[16] or r.flags[7] or r.flags[8] or !r.flags[9]) return 5;
        \\    return r.before + r.after;
        \\}
    , "start", 42);
}

test "bool array vector conversions preserve the ninth lane and copy both ways" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var a = [9]bool{ false, true, true, false, false, false, true, false, true };
        \\    var v: @Vector(9, bool) = a;
        \\    a[8] = false;
        \\    const b = @as([9]bool, v);
        \\    v[1] = false;
        \\    if (b[0] or !b[1] or b[7] or !b[8] or v[1]) return 1;
        \\    var w: @Vector(3, bool) = undefined;
        \\    w = .{ true, false, true };
        \\    const c: [3]bool = w;
        \\    if (!c[0] or c[1] or !c[2]) return 2;
        \\    return 42;
        \\}
    , "main", 42);
}

test "array vector conversions respect non-byte lane widths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var a = [3]u24{ 0x010203, 0x040506, 0xff0000 };
        \\    const v: @Vector(3, u24) = a;
        \\    a[2] = 0;
        \\    const b: [3]i32 = v;
        \\    if (b[0] != 0x010203 or b[1] != 0x040506 or b[2] != 0xff0000) return 1;
        \\    const small: @Vector(3, i4) = [3]u3{ 7, 0, 5 };
        \\    if (small[0] != 7 or small[2] != 5) return 2;
        \\    return 42;
        \\}
    , "main", 42);
}

test "a private vector argument snapshots both halves before a later call writes the source" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn change(buf: []u8) u8 { buf[15] = 0; return 2; }
        \\noinline fn read(v: @Vector(16, u8), x: u8) u8 { return v[0] + v[15] + x; }
        \\fn run(buf: []u8) u8 { return read(@as(@Vector(16, u8), buf[0..16].*), change(buf)); }
        \\export fn main() u8 { var buf: [16]u8 = @splat(9); buf[15] = 31; return run(&buf); }
    , "main", 42);
}

test "private vector spill follows eight SSE inputs including discarded operands" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\noinline fn read(_: u64, _: u64, _: u64, _: u64, _: u64, _: u64, _: u64, _: u64,
        \\    a: V, _: V, _: V, _: V, _: V, _: V, _: V, h: V, i: V, j: V) u8 {
        \\    return a[1] + h[9] + i[15] - j[2];
        \\}
        \\fn run(x: u8) u8 {
        \\    return read(1,2,3,4,5,6,7,8, @splat(x), undefined, undefined, undefined, undefined, undefined, undefined, @splat(2), @splat(13), @splat(3));
        \\}
        \\export fn main() u8 { return run(30); }
    ;
    const source = "const V = @Vector(16, u8);" ++ body;
    const image = try s.compile(source, "main");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    const wide = try s.compile("const V = @Vector(32, u8);" ++ body, "main");
    defer testing.allocator.free(wide);
    if (tests.native) try tests.execute(wide, .{ .exited = 42 });
    try testing.expectError(error.UnsupportedSignature, s.begin("const V = @Vector(257, u8);" ++ body, "main"));
}

test "inferred vectors forward through a peer type and keep native and private slots distinct" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\noinline fn pair(comptime T: type, a: T, comptime n: u32, middle: @Vector(n, i32), b: T, tail: u8) u8 {
        \\    if (middle[0] != -17 or middle[3] != 52) return 1;
        \\    if (a[0] != 9 or a[1] != 401 or b[0] != 21 or b[1] != 3) return 2;
        \\    return tail;
        \\}
        \\noinline fn forward(a: anytype, b: anytype) u8 {
        \\    return pair(@TypeOf(a, b), a, 4, .{ -17, 7, 18, 52 }, b, 42);
        \\}
        \\fn run(x: u7) u8 {
        \\    const a = @Vector(2, u32){ 9, 401 };
        \\    const b = @Vector(2, u7){ x, 3 };
        \\    if (forward(a, b) != 42) return 3;
        \\    return forward(@Vector(2, f32){ 9, 401 }, @Vector(2, f32){ 21, 3 });
        \\}
        \\export fn main() u8 { return run(21); }
    ;
    const image = try s.compile(source, "main");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "a vector parameter inferred from another argument checks count and runtime lane range" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const start =
        \\noinline fn pick(a: anytype, b: @TypeOf(a)) u8 { return @intCast(b[1]); }
        \\fn run(x: i32) u8 { return pick(@Vector(2, u32){ 9, 401 },
    ;
    const end = "); } export fn main() u8 { return run(42); }";
    try testing.expectError(error.TypeMismatch, s.begin(start ++ "@Vector(3, u32){ 1, @intCast(x), 3 }" ++ end, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(start ++ "@Vector(2, i32){ 1, x }" ++ end, "main"));
}

test "reflected length and child form the destination array of a vector parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\noinline fn check(v: anytype) u8 {
        \\    switch (@typeInfo(@TypeOf(v))) {
        \\        .vector => |info| {
        \\            const a: [info.len]info.child = v;
        \\            if (a.len != 3 or a[0] != -15 or a[2] != 402) return 1;
        \\            return @intCast(a[1]);
        \\        },
        \\        else => unreachable,
        \\    }
        \\}
        \\export fn main() u8 { return check(@Vector(3, i16){ -15, 42, 402 }); }
    , "main", 42);
}

test "generic native vectors follow erased and two-word inputs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\noinline fn read(comptime T: type, bytes: []const u8, a: T, b: @Vector(4, f32), c: @Vector(2, i64)) u8 {
        \\    if (b[3] != 2.5 or c[1] != -5) return 1;
        \\    return @intCast(a[7] + bytes.len);
        \\}
        \\fn run(x: u16) u8 {
        \\    const a: @Vector(8, u16) = @splat(x);
        \\    return read(@Vector(8, u16), "ok", a, @splat(2.5), .{ 6, -5 });
        \\}
        \\export fn main() u8 { return run(40); }
    , "main", 42);
}

test "shuffle reads an array literal selected by a comptime switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn permute(comptime width: usize, x: @Vector(4, u32)) u8 {
        \\    const order = switch (width) {
        \\        4 => [_]i32{ 2, 0, 3, 1 },
        \\        else => @compileError("bad width"),
        \\    };
        \\    const y = @shuffle(u32, x, undefined, order);
        \\    if (y[0] != 19 or y[1] != 5 or y[2] != 71 or y[3] != 42) return 1;
        \\    return @intCast(y[3]);
        \\}
        \\export fn main() u8 { return permute(4, .{ 5, 42, 19, 71 }); }
    , "main", 42);
}

test "shuffle uses each operand's own bounds and preserves undefined mask positions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(x: u32) u8 {
        \\    const mask = [5]i32{ -1, 0, 1, 2, 3 };
        \\    var a = [5]u32{ 3, x, 7, 9, 0 };
        \\    _ = &a;
        \\    const b = @shuffle(u32, a, @as(@Vector(5, u24), @splat(0)), mask);
        \\    if (b[0] != 0 or b[1] != 3 or b[2] != 5 or b[3] != 7 or b[4] != 9) return 1;
        \\    const c = @shuffle(u32, @Vector(2, u32){ 42, undefined }, b, [4]i32{ ~@as(i32, 4), undefined, 0, -2 });
        \\    if (c[0] != 9 or c[2] != 42 or c[3] != 3) return 2;
        \\    const reverse = comptime blk: {
        \\        var m: [2]i32 = undefined;
        \\        for (&m, 0..) |*elem, i| elem.* = @as(i32, @intCast(i)) - 2;
        \\        break :blk m;
        \\    };
        \\    const d = @shuffle(bool, undefined, [2]bool{ false, true }, reverse);
        \\    if (!d[0] or d[1]) return 3;
        \\    const z = @Vector(2, u0){ 0, 0 };
        \\    const e = @shuffle(u0, z, undefined, @Vector(2, i32){ undefined, 1 });
        \\    if (e[0] != 0 or e[1] != 0) return 4;
        \\    return 0;
        \\}
        \\export fn main() u8 { return probe(5); }
    , "main", 0);
    inline for (.{ "1", "-3", "-2147483648", "-1431655766" }) |index| {
        try testing.expectError(error.IndexOutOfBounds, s.begin("export fn main() u8 { const x = @shuffle(u8, [1]u8{1}, [2]u8{2,3}, [1]i32{" ++ index ++ "}); return x[0]; }", "main"));
    }
    try testing.expectError(error.IndexOutOfBounds, s.begin("export fn main() u8 { const x = @shuffle(u0, [1]u0{0}, undefined, [1]i32{-1}); return x[0]; }", "main"));
}

test "shuffle snapshots array bytes and signed widening owns its lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(x: i8) u8 {
        \\    var buf = [_]i8{ x, 1, -128 };
        \\    const samples: @Vector(3, i8) = buf;
        \\    buf[0] = 0;
        \\    const fill: @Vector(8, i8) = @splat(-17);
        \\    const routed = @shuffle(i8, samples, fill, @Vector(3, i32){ 2, -8, 0 });
        \\    var wide: @Vector(3, i16) = routed;
        \\    wide[1] = 42;
        \\    if (wide[0] != -128 or wide[2] != -31 or routed[1] != -17) return 1;
        \\    return @intCast(wide[1]);
        \\}
        \\export fn main() u8 { return probe(-31); }
    , "main", 42);
}

test "mutable byte masks stay packed across a live store" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn probe(x: u8) u8 {
        \\    var v: @Vector(8, u8) = @splat(x);
        \\    v[7] = 0;
        \\    const masked = v & @as(@Vector(8, u8), @splat(15));
        \\    v[7] = x;
        \\    return @bitCast(masked == @as(@Vector(8, u8), @splat(15)));
        \\}
        \\export fn main() u8 { return probe(255); }
    ;
    var run = Session.init(testing.allocator);
    defer run.deinit();
    try tests.checkSource(&run, source, "main", 127);
    try s.begin(source, "main");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:probe")) continue;
        var snapshots: usize = 0;
        for (job.input.values) |v| switch (v.kind) {
            .snapshot_bytes => snapshots += 1,
            .load => return error.ScalarizedVector,
            else => {},
        };
        return testing.expectEqual(1, snapshots);
    }
    return error.MissingProbe;
}

test "integer vector literals preserve lane order and signed widening" {
    inline for (0..8) |i| try checkLane(i);
}

test "wide vector truncation preserves the destination sign bit in every lane" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn low(comptime R: type, comptime T: type, x: T) R { return @truncate(x); }
        \\fn probe(comptime init: anytype) u8 {
        \\    const T = @TypeOf(init);
        \\    var v: T = undefined;
        \\    v = init;
        \\    const a: @Vector(3, i65) = @truncate(v);
        \\    const b = comptime low(@Vector(3, i129), T, init);
        \\    const c = comptime low(@Vector(3, i8), T, init);
        \\    if (a[0] != -18446744073709551611 or a[1] != -3 or a[2] != 41) return 1;
        \\    if (b[0] != 18446744073709551621 or b[1] != -3 or b[2] != 41) return 2;
        \\    return if (c[0] == 5 and c[1] == -3 and c[2] == 41) 42 else 3;
        \\}
        \\export fn start() u8 { return probe(@Vector(3, i257){ (1 << 200) + 18446744073709551621, -3, 41 }); }
    , "start", 42);
}

test "wide integer vector casts check unobserved lanes against both bounds" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn narrow(comptime init: anytype) u8 {
        \\    var v: @TypeOf(init) = undefined;
        \\    v = init;
        \\    const a: @Vector(3, u65) = @intCast(v);
        \\    return if (a[0] == 42 and a[1] == 36893488147419103231) 42 else 0;
        \\}
        \\export fn start() u8 { return narrow(@Vector(3, i257){ 42, 36893488147419103231,
    ;
    const suffix = " }); }";
    try tests.checkSource(&s, prefix ++ "0" ++ suffix, "start", 42);
    try tests.checkSource(&s, prefix ++ "-1" ++ suffix, "start", error.OutOfRange);
    try tests.checkSource(&s, prefix ++ "36893488147419103232" ++ suffix, "start", error.OutOfRange);
    const widen =
        \\fn up(x: i8) u8 {
        \\    const a: @Vector(3, u65) = @intCast(@Vector(3, i8){ 1, x, 127 });
        \\    return if (a[0] == 1 and a[1] == 106 and a[2] == 127) 42 else 1;
        \\}
    ;
    try tests.checkSource(&s, widen ++ "export fn start() u8 { return up(106); }", "start", 42);
    try tests.checkSource(&s, widen ++ "export fn start() u8 { return up(-1); }", "start", error.OutOfRange);
}

test "integer vector casts check even unobserved lanes and truncate independently" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const probe =
        \\noinline fn probe(x: i16, y: i16) u8 {
        \\    var v = @Vector(3, i16){ x, -257, y };
        \\    const low: @Vector(3, i8) = @truncate(@as(*volatile @Vector(3, i16), &v).*);
        \\    if (low[1] != -1) return 1;
        \\    const checked: @Vector(3, u8) = @intCast(@Vector(3, i16){ x, 0, y });
        \\    return checked[0];
        \\}
    ;
    inline for ([_][2]i16{ .{ 255, 0 }, .{ 128, 255 }, .{ 256, 0 }, .{ 42, -1 }, .{ 42, 256 } }) |lanes| {
        const source = probe ++ std.fmt.comptimePrint("export fn main() u8 {{ return probe({d}, {d}); }}", .{ lanes[0], lanes[1] });
        const expected: tests.Outcome = if (std.math.cast(u8, lanes[1]) == null) error.OutOfRange else std.math.cast(u8, lanes[0]) orelse error.OutOfRange;
        const image = try s.compile(source, "main");
        defer testing.allocator.free(image);
        try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", expected, image);
        if (tests.native) try tests.execute(image, if (expected) |n| .{ .exited = @intCast(n) } else |_| .{ .signal = .ILL });
    }
}

fn checkLane(comptime i: usize) !void {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn probe(x: i16) i64 {
        \\    const V = @Vector(8, i16);
        \\    var v: V = .{ -32768, 3, x, -257, 256, -1, 32767, 19 };
        \\    _ = &v;
    ++ std.fmt.comptimePrint("return v[{d}]; }}", .{i}) ++
        \\export fn main() i64 { return probe(42); }
    , "main");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:probe")) continue;
        const f = job.input;
        const scratch = try arena.allocator().alloc(u64, f.values.len);
        const replay = try f.prepareReplay();
        const page = if (tests.native) try mapLeaf(job) else undefined;
        defer if (tests.native) std.posix.munmap(page);
        for ([_]i16{ -32768, -2, 0, 42, 32767 }) |x| {
            const lanes = [_]i64{ -32768, 3, x, -257, 256, -1, 32767, 19 };
            var cells: [16]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const actual = try replay.executeMemory(&.{@as(u16, @bitCast(x))}, &.{}, scratch, 16, &mem, &.{});
            try testing.expectEqual(lanes[i], @as(i64, @bitCast(actual)));
            if (tests.native) {
                const run: *const fn (i16) callconv(.c) i64 = @ptrCast(page.ptr);
                try testing.expectEqual(lanes[i], run(x));
            }
        }
        return;
    }
    return error.MissingProbe;
}

test "runtime vectors require a constant index; literals check every operand" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn main() u8 { const v = @Vector(2, u8)";
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "{1, 2}; return v[2]; }", "main"));
    try testing.expectError(error.ArrayLengthMismatch, s.begin(prefix ++ "{1}; return v[0]; }", "main"));
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "{1, 256}; return v[0]; }", "main"));
    try tests.checkSource(&s, "fn pick(i: usize) u8 { const v = @Vector(2, u8){1, 2}; return v[i]; } export fn main() u8 { return pick(1); }", "main", 2);
    try testing.expectError(error.RuntimeArgument, s.begin("fn pick(i: usize) u8 { const v = @Vector(2, u8){@intCast(i), 2}; return v[i]; } export fn main() u8 { return pick(1); }", "main"));
    try testing.expectError(error.UnsupportedVectorValue, s.begin("export fn main() u64 { const v: @Vector(257, u64) = @splat(1); return v[0]; }", "main"));
    try testing.expectError(error.UnsupportedVectorValue, s.begin("export fn main() u8 { var a = [_]u8{1, 2, 3}; const v: @Vector(3, u8) = &a; return v[0]; }", "main"));
}

test "raising the branch quota cannot raise the vector scratch limit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn gen(comptime len: usize) @Vector(len, u8) {
        \\    comptime {
        \\        @setEvalBranchQuota(4096);
        \\        var a: [4096]u8 = undefined;
        \\        _ = &a;
        \\        return @as(@Vector(len, u8), a);
        \\    }
        \\}
        \\export fn main() u8 { const v = comptime gen(3); return v[2]; }
    , "main"));
}

test "vector constants check array elements before widening and every lane before folding" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn main() u32 { const a: @Vector(2, u32) = [2]u8{ 1, ";
    const suffix = " }; const b = @Vector(2, u32){ 6, 4294967295 }; const v = a ";
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "256" ++ suffix ++ "+% b; return v[1]; }", "main"));
    try testing.expectError(error.Overflow, s.begin(prefix ++ "43" ++ suffix ++ "+ b; return v[0]; }", "main"));
    try tests.checkSource(&s, prefix ++ "43" ++ suffix ++ "+% b; return v[1]; }", "main", 42);
}

test "packed float operators preserve operand order, signs and partial chunks" {
    inline for (.{ f16, f32, f64 }) |T| {
        const U = @Int(.unsigned, @bitSizeOf(T));
        const source = std.fmt.comptimePrint(
            \\export fn probe(bits: {0s}, i: u8) {0s} {{
            \\    const a: @Vector(5, {1s}) = .{{ -3, 4, -5, 6, @bitCast(bits) }};
            \\    const b: @Vector(5, {1s}) = .{{ 2, -1, 3, -2, 4 }};
            \\    const r = (a - b) * b + a;
            \\    if (i == 0) return @bitCast(r[0]);
            \\    if (i == 1) return @bitCast(r[1]);
            \\    if (i == 2) return @bitCast(r[2]);
            \\    if (i == 3) return @bitCast(r[3]);
            \\    if (i == 4) return @bitCast(r[4]);
            \\    if (i == 5) return @bitCast(@abs(a)[4]);
            \\    if (i == 6) return @bitCast((-a)[4]);
            \\    return @bitCast((b - a)[4]);
            \\}}
        , .{ @typeName(U), @typeName(T) });
        var s = Session.init(testing.allocator);
        defer s.deinit();
        _ = try s.request("root.zig", null);
        try testing.expectEqual(null, try s.supply(source));
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const job = (try s.next(arena.allocator())).?;
        const page = try mapLeaf(job);
        defer std.posix.munmap(page);
        const prefix = if (T == f64) "\x66\x0f" else "\x0f";
        inline for (.{ "\x58", "\x5c", "\x59" }) |op| try testing.expect(std.mem.find(u8, page, prefix ++ op ++ "\xc1") != null);
        const run: *const fn (U, u8) callconv(.c) U = @ptrCast(page.ptr);
        const replay = try job.input.prepareReplay();
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        for ([_]T{ -13, -1, -29, -10, 24 }, 0..) |expected, i| {
            const x: U = @bitCast(@as(T, 8));
            try testing.expectEqual(@as(U, @bitCast(expected)), run(x, @intCast(i)));
            try testing.expectEqual(@as(U, @bitCast(expected)), try replay.execute(&.{ x, i }, &.{}, scratch, 32));
        }
        const sign = @as(U, 1) << (@bitSizeOf(T) - 1);
        for ([_]U{ 0, sign, sign | 1, @bitCast(std.math.snan(T)), @bitCast(-std.math.inf(T)) }) |bits| {
            try testing.expectEqual(bits & ~sign, run(bits, 5));
            try testing.expectEqual(bits ^ sign, run(bits, 6));
        }
        if (T == f16) {
            // Zig's vector subtraction quiets the right NaN without flipping its sign.
            try testing.expectEqual(0x7f23, run(0x7d23, 7));
            try testing.expectEqual(0x7f23, try replay.execute(&.{ 0x7d23, 7 }, &.{}, scratch, 32));
        }
    }
}

test "packed unsigned conversions round once and preserve upper-half lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\export fn probe(x: u32, a: f32, b: f32, c: f32, i: u8) u32 {
        \\    const f: @Vector(3, f32) = @floatFromInt(@Vector(3, u32){ 1, x, 3 });
        \\    const wide: @Vector(3, f64) = f;
        \\    const narrow: @Vector(3, f32) = @floatCast(wide);
        \\    const u: @Vector(3, u32) = @intFromFloat(@Vector(3, f32){ a, b, c });
        \\    if (i == 0) return @bitCast(narrow[1]);
        \\    if (i == 1) return u[0];
        \\    if (i == 2) return u[1];
        \\    return u[2];
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const page = try mapLeaf((try s.next(arena.allocator())).?);
    defer std.posix.munmap(page);
    inline for (.{ "\x0f\x5b\xc9", "\x0f\x5a\xc0", "\x66\x0f\x5a\xc0", "\xf3\x0f\x5b\xc0" }) |opcode|
        try testing.expect(std.mem.find(u8, page, opcode) != null);
    const run: *const fn (u32, f32, f32, f32, u8) callconv(.c) u32 = @ptrCast(page.ptr);
    var rng = std.Random.DefaultPrng.init(0x32f);
    for (0..1024) |_| {
        const x = rng.random().int(u32);
        const f: f32 = @floatFromInt(x);
        try testing.expectEqual(@as(u32, @bitCast(f)), run(x, -0.75, 0x1p31, 4294967040, 0));
        if (f < 0x1p32) try testing.expectEqual(@as(u32, @intFromFloat(f)), run(x, -0.75, f, 4294967040, 2));
    }
    try testing.expectEqual(0, run(0, -0.75, 0x1p31, 4294967040, 1));
    try testing.expectEqual(4294967040, run(0, -0.75, 0x1p31, 4294967040, 3));
    try testing.expectEqual(0xffffffff, run(0, 0, std.math.nan(f32), 0, 2));
}

test "packed float to integer checks even an unused tail lane" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ .{ "i32", "-2147483904.0" }, .{ "i32", "0x1p31" }, .{ "u32", "-1.0" }, .{ "u32", "0x1p32" } }) |case| {
        const source = "fn probe(x: f32) u8 { const v: @Vector(5, " ++ case[0] ++ ") = @intFromFloat(@Vector(5, f32){ 42.25, 1, 2, 3, x }); return @intCast(v[0]); } export fn main() u8 { return probe(" ++ case[1] ++ "); }";
        const image = try s.compile(source, "main");
        defer testing.allocator.free(image);
        try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", error.OutOfRange, image);
        if (tests.native) try tests.execute(image, .{ .signal = .ILL });
    }
}

test "packed products preserve even and odd lanes and live XMM arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\export fn probe(a: f32, b: f32, c: f32, d: f32, e: f32, x: i32, y: i32, i: u8) i32 {
        \\    const l = @Vector(4, i32){ x, y, -7, 13 };
        \\    const r = @Vector(4, i32){ y, 23, x, -19 };
        \\    const p = l * r;
        \\    if (a + b + c + d + e != 31) return 999;
        \\    if (i == 0) return p[0];
        \\    if (i == 1) return p[1];
        \\    if (i == 2) return p[2];
        \\    return p[3];
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const page = try mapLeaf((try s.next(arena.allocator())).?);
    defer std.posix.munmap(page);
    // Two PMULUDQ instructions, one per pair of lanes on baseline SSE2.
    try testing.expectEqual(2, std.mem.count(u8, page, "\x66\x0f\xf4"));
    const run: *const fn (f32, f32, f32, f32, f32, i32, i32, u8) callconv(.c) i32 = @ptrCast(page.ptr);
    var rng = std.Random.DefaultPrng.init(0x32da);
    for (0..1024) |_| {
        const x: i32 = rng.random().int(i16);
        const y: i32 = rng.random().int(i16);
        for ([_]i32{ x * y, y * 23, -7 * x, -247 }, 0..) |want, i| {
            try testing.expectEqual(want, run(1, 2, 4, 8, 16, x, y, @intCast(i)));
        }
    }
}

test "packed dword arithmetic checks every lane across operator edits" {
    const prefix =
        \\fn probe(x: i32) u8 {
        \\    var a: @Vector(5, i32) = [5]i32{ 7, 2, -3, -4, x };
        \\    var b: @Vector(5, i32) = [5]i32{ 6, 3, -7, 5, -1 };
        \\    _ = .{ &a, &b };
        \\    var v: @Vector(5, i32) =
    ;
    const suffix =
        \\;
        \\    _ = &v;
        \\    return @intCast(@abs(v[0]));
        \\}
        \\export fn main() u8 { return probe(-2147483648); }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const edits = [_]struct { [:0]const u8, tests.Outcome }{
        .{ prefix ++ "a *% b" ++ suffix, 42 },
        .{ prefix ++ "a * b" ++ suffix, error.Overflow },
        .{ prefix ++ "a - b" ++ suffix, 1 },
        .{ prefix ++ "a + b" ++ suffix, error.Overflow },
        .{ prefix ++ "a +% b" ++ suffix, 13 },
        .{ prefix ++ "-a" ++ suffix, error.Overflow },
        .{ prefix ++ "-%a" ++ suffix, 7 },
    };
    for (edits, 0..) |edit, i| {
        const source, const expected = edit;
        try s.begin(source, "main");
        try testing.expectEqual(@as(usize, @intFromBool(i != 0)), s.state.building.reused);
        try s.generate();
        const image = try s.finish();
        defer testing.allocator.free(image);
        try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", expected, image);
        if (tests.native) try tests.execute(image, if (expected) |n| .{ .exited = @intCast(n) } else |_| .{ .signal = .ILL });
    }
}

test "unsigned dword carry, borrow and full product differ from signed overflow" {
    const prefix =
        \\fn probe(x: u32) u32 {
        \\    const a = @Vector(4, u32){ 10, x, 9, 8 };
        \\    const b = @Vector(4, u32){ 2, 2, 1, 4 };
        \\    const v =
    ;
    const suffix = "; return v[1]; } export fn main() u32 { return probe(4294967295); }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "a + b", "b - a", "a * b" }) |expr| {
        const source = prefix ++ expr ++ suffix;
        const image = try s.compile(source, "main");
        defer testing.allocator.free(image);
        try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", error.Overflow, image);
        if (tests.native) try tests.execute(image, .{ .signal = .ILL });
    }
    try tests.checkSource(&s, prefix ++ "a - b" ++ suffix, "main", 4294967293);
    try tests.checkSource(&s, prefix ++ "a +% b" ++ suffix, "main", 1);
    try tests.checkSource(&s, prefix ++ "b -% a" ++ suffix, "main", 3);
    try tests.checkSource(&s, prefix ++ "a *% b" ++ suffix, "main", 4294967294);
}

test "vector abs agrees with exact negation for folded and runtime boundary lanes" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    inline for (.{ i1, i7, i9, i17, i33, i63, i65, i127, i128, i129, u129, i191 }) |T| {
        const source = comptime blk: {
            const U = @Int(.unsigned, @bitSizeOf(T));
            const high = 1 << (@bitSizeOf(T) - 1);
            var inputs: []const u8 = "";
            var checks: []const u8 = "";
            for ([_]U{ high, high - 1, high | (high >> 1) }, 0..) |raw, i| {
                const x: comptime_int = @as(T, @bitCast(raw));
                inputs = inputs ++ std.fmt.comptimePrint("{d},", .{x});
                checks = checks ++ std.fmt.comptimePrint("    if (y[{d}] != {d}) return {d};\n", .{ i, if (x < 0) -x else x, i + 1 });
            }
            break :blk std.fmt.comptimePrint(
                \\fn probe(comptime V: type, x: V) u8 {{
                \\    const y = @abs(x);
                \\    if (@TypeOf(y) != @Vector(3, {s})) return 4;
                \\{s}    return 0;
                \\}}
                \\fn check(comptime V: type, comptime x: V) u8 {{
                \\    if (comptime probe(V, x) != 0) return 5;
                \\    return probe(V, x);
                \\}}
                \\export fn main() u8 {{ return check(@Vector(3, {s}), .{{{s}}}); }}
            , .{ @typeName(U), checks, @typeName(T), inputs });
        };
        errdefer print("{s}\n", .{source});
        try tests.checkSource(&s, source, "main", 0);
    }
}

test "packed integer abs preserves lane order, minima and partial chunks" {
    inline for (.{ i8, i16, i32, i64 }) |T| try checkAbs(T);
}

fn checkAbs(comptime T: type) !void {
    const U = @Int(.unsigned, @bitSizeOf(T));
    const source = std.fmt.comptimePrint(
        \\fn probe(x: {0s}, y: {0s}, z: {0s}, i: u8) u64 {{
        \\    var a: @Vector(3, {0s}) = .{{ x, y, z }};
        \\    _ = &a;
        \\    const b = @abs(a);
        \\    if (@TypeOf(b) != @Vector(3, {1s})) return 99;
        \\    if (i == 0) return b[0];
        \\    if (i == 1) return b[1];
        \\    return b[2];
        \\}}
        \\export fn main() u64 {{ return probe(-1, 2, -3, 0); }}
    , .{ @typeName(T), @typeName(U) });
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(source, "main");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:probe")) continue;
        const f = job.input;
        var chunks: usize = 0;
        for (f.values) |v| if (v.kind == .abs_vector) {
            chunks += 1;
        };
        try testing.expectEqual(if (T == i64) 2 else 1, chunks);
        const scratch = try arena.allocator().alloc(u64, f.values.len);
        const replay = try f.prepareReplay();
        const page = if (tests.native) try mapLeaf(job) else undefined;
        defer if (tests.native) std.posix.munmap(page);
        var rng = std.Random.DefaultPrng.init(0xab52);
        for (0..1024) |n| {
            const x: T = switch (n) {
                0 => std.math.minInt(T),
                1 => std.math.maxInt(T),
                2 => 0,
                else => if (T == i8) @bitCast(@as(u8, @truncate(n))) else rng.random().int(T),
            };
            const y = rng.random().int(T);
            const z = rng.random().int(T);
            for ([_]T{ x, y, z }, 0..) |lane, i| {
                const wide: i128 = lane;
                const expected: u64 = @intCast(if (wide < 0) -wide else wide);
                var cells: [64]memory.Cell = undefined;
                var mem = memory.Memory.init(&cells);
                const args = [_]u64{ @as(U, @bitCast(x)), @as(U, @bitCast(y)), @as(U, @bitCast(z)), i };
                try testing.expectEqual(expected, try replay.executeMemory(&args, &.{}, scratch, 16, &mem, &.{}));
                if (tests.native) {
                    const run: *const fn (T, T, T, u8) callconv(.c) u64 = @ptrCast(page.ptr);
                    try testing.expectEqual(expected, run(x, y, z, @intCast(i)));
                }
            }
        }
        return;
    }
    return error.MissingProbe;
}

test "a folded shuffle resolves the result lane from its anytype argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Lane(comptime T: type) type { return @typeInfo(T).vector.child; }
        \\fn pick(comptime n: usize, v: anytype) @Vector(n, Lane(@TypeOf(v))) {
        \\    const T = Lane(@TypeOf(v));
        \\    return @shuffle(T, v, @Vector(2, i16){ 51, 42 }, @Vector(3, i32){ 1, -2, 0 });
        \\}
        \\export fn main() u8 {
        \\    const x = comptime pick(3, @Vector(2, i16){ -32768, 412 });
        \\    if (x[0] != 412 or x[2] != -32768) return 1;
        \\    return @intCast(x[1]);
        \\}
    , "main", 42);
}

test "computed vector results preserve reflected counts and logical lane widths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Replace(comptime T: type, comptime U: type) type {
        \\    return switch (@typeInfo(T)) {
        \\        .vector => |v| @Vector(v.len, U),
        \\        else => U,
        \\    };
        \\}
        \\fn make(comptime T: type) Replace(T, i9) { return @Vector(3, i9){ -256, 1, 255 }; }
        \\inline fn widen(comptime T: type, x: T) Replace(T, i9) { return x; }
        \\fn check(x: @Vector(3, i8)) i9 { return widen(@Vector(3, i8), x)[1]; }
        \\fn flags(comptime T: type, a: T, b: T) Replace(T, bool) { return a < b; }
        \\fn floats(comptime T: type) Replace(T, f32) { return @Vector(2, f32){ 0.5, -3 }; }
        \\fn inferred(x: anytype) Replace(@TypeOf(x), u10) { return x; }
    ;
    try tests.checkSource(&s, prefix ++
        \\export fn main() u8 {
        \\    if (Replace(u8, i9) != i9) return 1;
        \\    if (Replace(@Vector(7, u8), u129) != @Vector(7, u129)) return 2;
        \\    const x = comptime make(@Vector(3, u8));
        \\    if (x[0] != -256 or x[2] != 255) return 3;
        \\    const y = comptime widen(@Vector(2, u8), .{ 255, 0 });
        \\    if (y[0] != 255 or y[1] != 0) return 4;
        \\    if (check(.{ 1, -128, 127 }) != -128) return 5;
        \\    const mask = comptime flags(@Vector(2, i8), .{ -1, 7 }, .{ 0, 2 });
        \\    if (!mask[0] or mask[1]) return 6;
        \\    const f = comptime floats(@Vector(2, u8));
        \\    if (f[0] != 0.5 or f[1] != -3) return 7;
        \\    const z = comptime inferred(@Vector(2, u9){ 1, 511 });
        \\    if (z[1] != 511) return 8;
        \\    return 42;
        \\}
    , "main", 42);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++
        \\export fn main() u8 { const x = comptime make(@Vector(2, u8)); return @intCast(x[1]); }
    , "main"));
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++
        \\fn bad(x: @Vector(2, u9)) i9 { return widen(@Vector(2, u9), x)[1]; }
        \\export fn main() u8 { return @intCast(bad(.{ 0, 1 })); }
    , "main"));
}

test "a comptime vector result can use a scalar runtime parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(comptime n: usize, v: anytype, x: u8) @Vector(n, u8) {
        \\    return @Vector(2, u8){ v[1], x };
        \\}
        \\export fn main() u8 {
        \\    const v = comptime pick(2, @Vector(2, u8){ 3, 31 }, 11);
        \\    return v[0] + v[1];
        \\}
    , "main", 42);
}

test "folded extended float vectors capture immediate lanes but reject a runtime input" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn Shape(comptime T: type, comptime U: type) type {
        \\    return switch (@typeInfo(T)) { .vector => |v| @Vector(v.len, U), else => U };
        \\}
        \\inline fn second(comptime T: type, _: T, y: T) Shape(T, f80) { return y; }
        \\fn outer(comptime T: type, comptime a: T, comptime b: T) u8 { return probe(T, a, b); }
        \\export fn start() u8 { return outer(@Vector(2, f80), .{ 3.5, 7.25 }, .{ -2.5, 11.25 }); }
    ;
    const body =
        \\    const y = comptime second(T, a, b);
        \\    if (y[0] != -2.5 or y[1] != 11.25) return 1;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "noinline fn probe(comptime T: type, comptime a: T, comptime b: T) u8 {" ++ body, "start", 42);
    try testing.expectError(error.RuntimeArgument, s.compile(prefix ++ "noinline fn probe(comptime T: type, comptime a: T, b: T) u8 {" ++ body, "start"));
}

test "mutable indirect vectors own their lanes and forward snapshots" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\noinline fn read(comptime T: type, original: T, saved: T, current: T) u8 {
        \\    if (original[1] != -7 or saved[1] != 31 or current[1] != 11) return 1;
        \\    if (saved[0] != -(1 << 64) or current[0] != -(1 << 64)) return 2;
        \\    return 42;
        \\}
        \\noinline fn edit(comptime T: type, input: T) u8 {
        \\    var v = input;
        \\    v[1] = 31;
        \\    const saved = v;
        \\    v[1] = 11;
        \\    return read(T, input, saved, v);
        \\}
        \\fn known(comptime T: type, comptime input: T) u8 { return edit(T, input); }
        \\export fn start() u8 { return known(@Vector(2, i65), .{ -(1 << 64), -7 }); }
    , "start", 42);
}

test "indirect vector reassignment preserves a saved multiword lane" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\noinline fn edit(comptime T: type, a: T, b: T) u8 {
        \\    var v = a;
        \\    const saved = v[1];
        \\    v = b;
        \\    v[0] = saved;
        \\    if (v[0] != (1 << 128) + 5 or v[1] != 42) return 1;
        \\    if (a[0] != 3 or b[0] != 7) return 2;
        \\    return 42;
        \\}
        \\fn known(comptime T: type, comptime a: T, comptime b: T) u8 { return edit(T, a, b); }
        \\export fn start() u8 { return known(@Vector(2, u129), .{ 3, (1 << 128) + 5 }, .{ 7, 42 }); }
    , "start", 42);
}

test "indirect extended float vectors preserve signed zero and the last significand bit across calls" {
    inline for (.{ f80, f128 }, .{ "0x1.0000000000000002p0", "0x1.0000000000000000000000000001p0" }) |F, next| {
        const U = @Int(.unsigned, @bitSizeOf(F));
        const zero: U = @bitCast(@as(F, -0.0));
        const expected: U = @bitCast(@as(F, 1.0 + std.math.floatEps(F)));
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try tests.checkSource(&s, std.fmt.comptimePrint(
            \\noinline fn read(comptime T: type, v: T) u8 {{
            \\    const a: {1s} = @bitCast(v[0]);
            \\    const b: {1s} = @bitCast(v[2]);
            \\    if (a != 0x{2x}) return 1;
            \\    if (b != 0x{4x}) return 2;
            \\    return 42;
            \\}}
            \\fn forward(comptime T: type, v: T) u8 {{ return read(T, v); }}
            \\inline fn identity(comptime T: type, x: T) T {{ return x; }}
            \\fn known(comptime T: type, comptime x: T) u8 {{
            \\    const y = comptime identity(T, x);
            \\    return forward(T, y);
            \\}}
            \\export fn start() u8 {{ return known(@Vector(3, {0s}), .{{ -0.0, 2.0, {3s} }}); }}
        , .{ @typeName(F), @typeName(U), zero, next, expected }), "start", 42);
    }
}

test "bitcasting extended float vectors to signed lanes preserves negative zero" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn splat(comptime T: type, x: @typeInfo(T).vector.child) T { return @splat(x); }
        \\fn signs(x: anytype) @Vector(3, bool) {
        \\    const F = @typeInfo(@TypeOf(x)).vector.child;
        \\    const I = @Vector(3, @Int(.signed, @typeInfo(F).float.bits));
        \\    return @as(I, @bitCast(x)) < splat(I, 0);
        \\}
        \\fn check(comptime T: type, comptime a: T) bool {
        \\    const m = signs(a);
        \\    return m[0] and m[1] and !m[2];
        \\}
        \\export fn start() u8 {
        \\    if (!check(@Vector(3, f80), .{ -0.0, -1.5, 0.0 })) return 1;
        \\    if (!check(@Vector(3, f128), .{ -0.0, -1.5, 0.0 })) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "extended vector predicates preserve unordered lanes, signed zeros and adjacent values" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ f80, f128 }, .{ "0x1.0000000000000002p0", "0x1.0000000000000000000000000001p0" }) |F, literal| {
        const U = @Int(.unsigned, @bitSizeOf(F));
        const next = 1 + std.math.floatEps(F);
        const nan = std.math.nan(F);
        const left = [_]F{ nan, -0.0, 1, next, -next, 2 };
        const right = [_]F{ 1, 0.0, next, 1, -1, -nan };
        inline for (.{ "==", "!=", "<", "<=", ">", ">=" }, .{ .eq, .neq, .lt, .lte, .gt, .gte }) |symbol, op| {
            var expected: u8 = 0;
            for (left, right, 0..) |a, b, i| {
                if (std.math.compare(a, op, b)) expected |= @as(u8, 1) << @intCast(i);
            }
            const source = std.fmt.comptimePrint(
                \\fn flags(comptime T: type, comptime x: T, comptime y: T, a: T, b: T) u8 {{
                \\    var copy = a;
                \\    _ = &copy;
                \\    const m = copy {0s} b;
                \\    if (@reduce(.Or, m != (x {0s} y))) return 128;
                \\    if (@reduce(.Or, m != (a {0s} y))) return 129;
                \\    if (@reduce(.Or, m != (x {0s} b))) return 130;
                \\    var result: u8 = 0;
                \\    if (m[0]) result |= 1;
                \\    if (m[1]) result |= 2;
                \\    if (m[2]) result |= 4;
                \\    if (m[3]) result |= 8;
                \\    if (m[4]) result |= 16;
                \\    if (m[5]) result |= 32;
                \\    return result;
                \\}}
                \\fn run(comptime T: type, comptime a: T, comptime b: T) u8 {{ return flags(T, a, b, a, b); }}
                \\export fn main() u8 {{
                \\    return run(@Vector(6, {1s}),
                \\        .{{ @as({1s}, @bitCast(@as(u{3d}, 0x{4x}))), -0.0, 1, {2s}, -{2s}, 2 }},
                \\        .{{ 1, 0.0, {2s}, 1, -1, @as({1s}, @bitCast(@as(u{3d}, 0x{5x}))) }});
                \\}}
            , .{ symbol, @typeName(F), literal, @bitSizeOf(F), @as(U, @bitCast(nan)), @as(U, @bitCast(-nan)) });
            const image = try s.compile(source, "main");
            defer testing.allocator.free(image);
            if (tests.native) try tests.execute(image, .{ .exited = expected });
        }
    }
}

test "folded vector arithmetic wraps and saturates at the signed lane width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn add(comptime T: type, a: T, b: T) T { return a +% b; }
        \\inline fn sub(comptime T: type, a: T, b: T) T { return a -| b; }
        \\inline fn mul(comptime T: type, a: T, b: T) T { return a *| b; }
        \\fn check(comptime T: type, comptime a: T, comptime b: T) u8 {
        \\    const sum = comptime add(T, a, b);
        \\    const diff = comptime sub(T, a, b);
        \\    const product = comptime mul(T, a, b);
        \\    if (sum[0] != -(1 << 256) + 1 or sum[1] != -(1 << 256) + 2 or sum[2] != -8) return 1;
        \\    if (diff[0] != (1 << 256) - 3 or diff[1] != -(1 << 256) or diff[2] != -2) return 2;
        \\    if (product[0] != (1 << 256) - 1 or product[1] != -(1 << 256) or product[2] != 15) return 3;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(@Vector(3, i257), .{ (1 << 256) - 1, -(1 << 256), -5 }, .{ 2, 2, -3 }); }
    , "start", 42);
    try testing.expectError(error.Overflow, s.begin(
        \\inline fn add(comptime T: type, a: T, b: T) T { return a + b; }
        \\fn check(comptime T: type, comptime a: T, comptime b: T) u8 {
        \\    const sum = comptime add(T, a, b);
        \\    return @intCast(sum[0]);
        \\}
        \\export fn start() u8 { return check(@Vector(2, u257), .{ 3, 1 << 256 }, .{ 4, 1 << 256 }); }
    , "start"));
}

test "runtime vector multiplication observes writes before saturation and preserves a wrapped snapshot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\inline fn product(comptime T: type, a: T, b: T) T {
        \\    var input = a;
        \\    input[2] = 7;
        \\    return input *| b;
        \\}
        \\noinline fn run(comptime T: type, a: T, b: T) u8 {
        \\    const wrapped = a *% b;
        \\    const saturated = product(T, a, b);
        \\    if (saturated[0] != (1 << 128) - 1 or saturated[1] != -(1 << 128) or saturated[2] != -21) return 1;
        \\    if (wrapped[0] != -2 or wrapped[1] != 0 or wrapped[2] != 15 or a[2] != -5) return 2;
        \\    return 42;
        \\}
        \\fn known(comptime T: type, comptime a: T, comptime b: T) u8 { return run(T, a, b); }
        \\export fn start() u8 { return known(@Vector(3, i129), .{ (1 << 128) - 1, -(1 << 128), -5 }, .{ 2, 2, -3 }); }
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "folded and runtime vector extrema widen before subtraction in a return arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn Replace(comptime T: type, comptime U: type) type {
        \\    return switch (@typeInfo(T)) { .vector => |v| @Vector(v.len, U), else => U };
        \\}
        \\inline fn distance(comptime T: type, a: T, b: T) Replace(T, u258) {
        \\    return switch (@typeInfo(T)) {
        \\        .vector => @as(Replace(T, u258), @max(a, b)) - @min(a, b),
        \\        else => unreachable,
        \\    };
        \\}
        \\noinline fn same(expected: anytype, actual: @TypeOf(expected)) bool {
        \\    const different = expected != actual;
        \\    if (switch (@typeInfo(@TypeOf(expected))) { .vector => @reduce(.Or, different), else => different }) return false;
        \\    return true;
        \\}
        \\fn check(comptime T: type, comptime a: T, comptime b: T) u8 {
        \\    const v = comptime distance(T, a, b);
        \\    if (v[0] != (1 << 256) - 5 or v[1] != 7) return 1;
        \\    if (!same(v, distance(T, a, b))) return 2;
        \\    if (same(v, distance(T, b, b))) return 3;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(@Vector(2, u257), .{ 1 << 256, 2 }, .{ 5, 9 }); }
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "folded and mutable float vectors reach an inferred parameter through a computed result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Same(comptime T: type) type {
        \\    return switch (@typeInfo(T)) { .vector => |v| @Vector(v.len, v.child), else => T };
        \\}
        \\inline fn diff(comptime T: type, a: T, b: T) Same(T) { return a - b; }
        \\noinline fn same(x: anytype, y: @TypeOf(x)) bool { return @reduce(.And, x == y); }
        \\fn check(comptime T: type, comptime a: T, comptime b: T, x: T) u8 {
        \\    const v = comptime diff(T, a, b);
        \\    var w = x;
        \\    _ = &w;
        \\    if (!same(v, diff(T, w, b))) return 1;
        \\    if (same(v, diff(T, b, w))) return 2;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(@Vector(2, f32), .{ 3, -1 }, .{ 3, 4 }, .{ 3, -1 }); }
    , "start", 42);
}

test "extended vector bitcasts consume logical bits across padded slots" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check() u8 {
        \\    var x: u160 = undefined;
        \\    x = 0xc123_fedcba9876543210_3ffe_8123456789abcdef;
        \\    const a: @Vector(2, f80) = @bitCast(x);
        \\    if (@as(u80, @bitCast(a[0])) != 0x3ffe_8123456789abcdef) return 1;
        \\    if (@as(u80, @bitCast(a[1])) != 0xc123_fedcba9876543210) return 2;
        \\    var words: @Vector(4, u64) = .{ 0x123, 0x3fff000000000000, 0xabc, 0xc000400000000000 };
        \\    _ = &words;
        \\    const b: @Vector(2, f128) = @bitCast(words);
        \\    if (@as(u128, @bitCast(b[0])) != 0x3fff000000000000_0000000000000123) return 3;
        \\    if (@as(u128, @bitCast(b[1])) != 0xc000400000000000_0000000000000abc) return 4;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    if (comptime check() != 42) return 5;
        \\    return check();
        \\}
    , "start", 42);
}

test "elementwise bitcast preserves a float vector built through comptime captures" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn make(comptime T: type) @Vector(3, T) {
        \\    comptime {
        \\        var a: [3]T = undefined;
        \\        for (&a, 0..) |*x, i| x.* = switch (@typeInfo(T)) {
        \\            .float => @as(T, @floatFromInt(i)),
        \\            else => unreachable,
        \\        };
        \\        return @as(@Vector(3, T), a);
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var a: @Vector(3, f32) = make(f32);
        \\    _ = &a;
        \\    const bits: @Vector(3, u32) = @bitCast(a);
        \\    if (bits[0] != 0 or bits[1] != 0x3f800000 or bits[2] != 0x40000000) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "rounding a generated extended float vector reads each initialized lane" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn down(comptime T: type, x: T) T {
        \\    var res: T = undefined;
        \\    res[1] = x[0];
        \\    res[0] = x[1];
        \\    return @floor(res);
        \\}
        \\export fn start() u8 {
        \\    const V = @Vector(2, f128);
        \\    const v = down(V, V{ -1.5, 3.75 });
        \\    if (v[0] != 3 or v[1] != -2) return 1;
        \\    return 0;
        \\}
    , "start", 0);
}

test "extended vector signs and splats compare each magnitude with a runtime bound" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Scalar(comptime T: type) type { return @typeInfo(T).vector.child; }
        \\fn fill(comptime T: type, x: Scalar(T)) T { return @splat(x); }
        \\fn check(comptime T: type, x: T, y: f80) u8 {
        \\    const v = -@max(@abs(x), fill(T, y));
        \\    const bits: u80 = @bitCast(v[0]);
        \\    return if (bits == @as(u80, @bitCast(@as(f80, -3)))) 42 else 0;
        \\}
        \\export fn start() u8 {
        \\    const V = @Vector(1, f80);
        \\    if (check(V, V{-3}, 2) != 42) return 1;
        \\    return check(V, V{1}, 3);
        \\}
    , "start", 42);
}

test "vector floor division rounds signed dwords and multiword lanes independently" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn divide(comptime T: type, a: T, b: T) T { return @divFloor(a, b); }
        \\fn check(comptime T: type, comptime a: T, comptime b: T) bool {
        \\    const q = comptime divide(T, a, b);
        \\    const r = divide(T, a, b);
        \\    return q[0] == -3 and q[1] == 2 and r[0] == -3 and r[1] == 2;
        \\}
        \\export fn start() u8 {
        \\    if (!check(@Vector(2, i32), .{ -7, 7 }, .{ 3, 3 })) return 1;
        \\    if (!check(@Vector(2, i160), .{ -7 << 140, 7 }, .{ 3 << 140, 3 })) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "folded extended float vector arguments keep their lanes through a computed result" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Same(comptime T: type) type {
        \\    return switch (@typeInfo(T)) { .vector => |v| @Vector(v.len, v.child), else => T };
        \\}
        \\inline fn product(comptime T: type, a: T, b: T) Same(T) { return @as(Same(T), a) * b; }
        \\fn check(comptime T: type, comptime a: T, comptime b: T) u8 {
        \\    const v = comptime product(T, a, b);
        \\    if (v[0] != -3.75 or v[1] != 0.125) return 1;
        \\    const w = product(T, a, b);
        \\    if (w[0] != -3.75 or w[1] != 0.125) return 2;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(@Vector(2, f128), .{ -1.5, 0.25 }, .{ 2.5, 0.5 }); }
    , "start", 42);
}

test "mutable indirect vector copies preserve the parameter and earlier loads" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(x: anytype, y: @TypeOf(x)) u8 {
        \\    var v = x;
        \\    const saved = v;
        \\    v = y;
        \\    if (saved[1] != 17 or x[1] != 17) return 1;
        \\    if (v[0] != 11 or v[1] != 9) return 2;
        \\    return 42;
        \\}
        \\fn forward(comptime T: type, comptime x: T, comptime y: T) u8 { return read(x, y); }
        \\export fn start() u8 { return forward(@Vector(2, u257), .{ 5, 17 }, .{ 11, 9 }); }
    , "start", 42);
}

test "folded vector bitwise results preserve signed spill limbs and unsigned width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn combine(comptime T: type, a: T, b: T) T { return a ^ b; }
        \\inline fn invert(comptime T: type, a: T) T { return ~a; }
        \\fn check(comptime T: type, comptime a: T, comptime b: T) u8 {
        \\    const v = comptime combine(T, a, b);
        \\    if (v[0] != -1 or v[1] != 6 or v[2] != -0x10000000000000000000000000000000000000000000000000000000000000001) return 1;
        \\    return 42;
        \\}
        \\fn unsigned(comptime T: type, comptime a: T) u8 {
        \\    const v = comptime invert(T, a);
        \\    if (v[0] != (1 << 1024) - 1) return 2;
        \\    return check(@Vector(3, i1025), .{ -1, 3, -1 }, .{ 0, 5, 0x10000000000000000000000000000000000000000000000000000000000000000 });
        \\}
        \\export fn main() u8 { return unsigned(@Vector(1, u1025), .{ 1 << 1024 }); }
    , "main", 42);
}

test "folded vector arithmetic checks, wraps or saturates each lane at its declared width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "inline fn add(comptime T: type, a: T, b: T) T { return a ";
    const rest = " b; }\n" ++
        \\inline fn sub(comptime T: type, a: T, b: T) T { return a -% b; }
        \\inline fn mul(comptime T: type, a: T, b: T) T { return a *| b; }
        \\fn check(comptime T: type, comptime a: T, comptime b: T) u8 {
        \\    const x = comptime add(T, a, b);
        \\    const y = comptime sub(T, a, b);
        \\    const z = comptime mul(T, a, b);
        \\    if (x[0] != 1 - (1 << 128) or x[1] != 2 - (1 << 128)) return 1;
        \\    if (y[0] != (1 << 128) - 3 or y[1] != (1 << 128) - 2) return 2;
        \\    return if (z[0] == (1 << 128) - 1 and z[1] == -(1 << 128)) 42 else 3;
        \\}
        \\export fn main() u8 { return check(@Vector(2, i129), .{ (1 << 128) - 1, -(1 << 128) }, .{ 2, 2 }); }
    ;
    try tests.checkSource(&s, prefix ++ "+%" ++ rest, "main", 42);
    try testing.expectError(error.Overflow, s.begin(prefix ++ "+" ++ rest, "main"));
}

test "folded unsigned vector operations retain the top bit across calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn both(comptime T: type, a: T, b: T) T { return a & b; }
        \\inline fn either(comptime T: type, a: T, b: T) T { return a | b; }
        \\fn check(comptime T: type, comptime a: T, comptime b: T) u8 {
        \\    const x = comptime both(T, a, b);
        \\    const y = comptime either(T, a, b);
        \\    if (x[0] != 2 or x[1] != 0 or x[2] != 1 << 1024) return 1;
        \\    return if (y[0] == 7 and y[1] == 9 and y[2] == 1 << 1024) 42 else 2;
        \\}
        \\export fn main() u8 { return check(@Vector(3, u1025), .{ 3, 1, 1 << 1024 }, .{ 6, 8, 1 << 1024 }); }
    , "main", 42);
}

test "folded bool bitwise vectors include lane 128" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix: [128][7]u8 = @splat("false, ".*);
    try tests.checkSource(&s,
        \\inline fn invert(comptime T: type, a: T) T { return ~(a & a); }
        \\inline fn negate(comptime T: type, a: T) T { return !a; }
        \\fn pick(comptime T: type, comptime a: T) u8 {
        \\    const v = comptime invert(T, a);
        \\    const w = comptime negate(T, v);
        \\    return if (v[127] and !v[128] and !w[127] and w[128]) 42 else 1;
        \\}
        \\export fn main() u8 { return pick(@Vector(129, bool), .{
    ++ std.mem.asBytes(&prefix) ++ "true }); }", "main", 42);
}

test "folded vector bitwise calls reject mismatched lengths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\inline fn both(comptime T: type, a: T, b: T) T { return a & b; }
        \\fn pick(comptime T: type, comptime a: T, comptime U: type, comptime b: U) u8 {
        \\    const v = comptime both(T, a, b);
        \\    return if (v[0] == 1) 42 else 1;
        \\}
        \\export fn main() u8 { return pick(@Vector(1, u1025), .{ 1 }, @Vector(3, u1025), .{ 1, 2, 3 }); }
    , "main"));
}

test "folded bitwise calls cannot read a runtime vector parameter" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\inline fn invert(comptime T: type, a: T) T { return ~a; }
        \\fn pick(comptime T: type, a: T) u8 {
        \\    const v = comptime invert(T, a);
        \\    return if (v[0] == 0) 42 else 1;
        \\}
        \\fn pass(comptime T: type, comptime a: T) u8 { return pick(T, a); }
        \\export fn main() u8 { return pass(@Vector(1, u1025), .{ 1 }); }
    , "main"));
}

test "comptime splat returns a full vector of padded integer and float lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn splat(comptime T: type, rhs: T) T { return @splat(rhs[0]); }
        \\fn check(comptime T: type, comptime x: T) bool {
        \\    const v = comptime splat(T, x);
        \\    return v[0] == x[0] and v[1] == x[0] and v[2] == x[0];
        \\}
        \\export fn start() u8 {
        \\    if (!check(@Vector(3, i65), .{ -(1 << 64), 3, 9 })) return 1;
        \\    if (!check(@Vector(3, u129), .{ (1 << 128) + 5, 6, 8 })) return 2;
        \\    if (!check(@Vector(3, f128), .{ -0x1.0000000000000000000000000001p0, 0.5, 2.0 })) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "comptime vector returns freeze edited lanes before the next call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn identity(comptime T: type, x: T) T { return x; }
        \\fn edit(comptime T: type, input: T) T {
        \\    var v = input;
        \\    v[1] = -11;
        \\    return identity(T, v);
        \\}
        \\fn check(comptime T: type, comptime x: T, comptime y: T) u8 {
        \\    const a = comptime edit(T, x);
        \\    const b = comptime edit(T, y);
        \\    if (a[0] != -7 or a[1] != -11 or a[2] != 1 << 256) return 1;
        \\    if (b[0] != 42 or b[1] != -11 or b[2] != -1) return 2;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    return check(@Vector(3, i258), .{ -7, 8, 1 << 256 }, .{ 42, 5, -1 });
        \\}
    , "start", 42);
}

test "nested comptime calls preserve vector arguments and their spill limbs" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime T: type, comptime v: T) u8 {
        \\    return if (v[2] == 0x1000000000000000000000000000000000000000000000000000000000000002a) 42 else 7;
        \\}
        \\fn pick(comptime T: type, comptime v: T) u8 {
        \\    return comptime check(T, v);
        \\}
        \\export fn main() u8 {
        \\    return pick(@Vector(3, u1025), .{ 42, 8, 0x1000000000000000000000000000000000000000000000000000000000000002a });
        \\}
    , "main", 42);
}

test "nested comptime indexing reads a captured bool beyond the first 128 lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix: [128][7]u8 = @splat("false, ".*);
    try tests.checkSource(&s,
        \\fn check(x: bool) u8 { return if (x) 42 else 7; }
        \\fn pick(comptime T: type, comptime v: T) u8 { return comptime check(v[128]); }
        \\export fn main() u8 { return pick(@Vector(129, bool), .{
    ++ std.mem.asBytes(&prefix) ++ "true }); }", "main", 42);
}

test "nested comptime indexing rejects a runtime vector even with a literal caller" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\fn check(v: u8) u8 { return v; }
        \\fn pick(comptime T: type, v: T) u8 { return comptime check(v[2]); }
        \\export fn main() u8 { return pick(@Vector(16, u8), .{ 42, 8, 43, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }); }
    , "main"));
}

test "ordinary anytype vector lanes remain runtime arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.ComptimeError, s.begin(
        \\fn pick(v: anytype) u8 {
        \\    if (v[0] == 42) return 42;
        \\    @compileError("runtime argument");
        \\}
        \\export fn main() u8 { return pick(@Vector(2, u8){ 42, 7 }); }
    , "main"));
}

test "mutable splats and unsigned abs preserve the last lane across chunks" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(x: i64) u8 {
        \\    var a: @Vector(17, i64) = @splat(x);
        \\    _ = &a;
        \\    const b = @abs(a);
        \\    if (@abs(b)[16] != 9223372036854775808) return 1;
        \\    var c: @Vector(8, i8) = @splat(-128);
        \\    _ = &c;
        \\    if (@abs(c)[7] != 128) return 2;
        \\    return 42;
        \\}
        \\export fn main() u8 { return probe(-9223372036854775808); }
    , "main", 42);
}

test "array coercions own their lanes across vector stores" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(x: i32) u8 {
        \\    var a: @Vector(3, i32) = .{ x, 0, 2147483647 };
        \\    var before: [3]i32 = a;
        \\    before[1] = 9;
        \\    const mags = @as([3]u32, @abs(a));
        \\    a[0] = -42;
        \\    if (a[0] != -42 or before[0] != -2147483648) return 1;
        \\    if (a[1] != 0 or before[1] != 9) return 4;
        \\    if (mags[0] != 2147483648 or mags[1] != 0 or mags[2] != 2147483647) return 2;
        \\    var b: @Vector(17, u64) = @splat(18446744073709551615);
        \\    const saved = @as([17]u64, @abs(b));
        \\    b = @splat(42);
        \\    if (saved[16] != 18446744073709551615) return 3;
        \\    return @intCast(b[16]);
        \\}
        \\export fn main() u8 { return probe(-2147483648); }
    , "main", 42);
}

test "vector shifts infer splat counts from the left lane width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(x: @Vector(4, u32), n: u5) u8 {
        \\    const a = x << @splat(n);
        \\    const b = x >> @splat(1 +% n);
        \\    if (a[0] != 0x80000000 or a[1] != 0 or a[2] != 0x80000000 or a[3] != 0) return 1;
        \\    if (b[0] != 1 or b[1] != 8 or b[2] != 37 or b[3] != 42) return 2;
        \\    return @intCast(b[3]);
        \\}
        \\export fn main() u8 { return probe(.{ 1, 8, 37, 42 }, 31); }
    , "main", 42);
}

test "integer vectors preserve type and width across splats, aliases and snapshots" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = @Vector(2, u64);
        \\fn probe(x: i32, bytes: []const u8) u8 {
        \\    const a = V{ 0xffffffffffffffff, 42 };
        \\    const b: @Vector(4, i32) = @splat(x);
        \\    const c: @Vector(8, i8) = @splat(-128);
        \\    const d = @as(@Vector(8, u8), bytes[0..8].*);
        \\    if (@TypeOf(a) != V or @TypeOf(b) != @Vector(4, i32)) return 1;
        \\    if (a[0] != 0xffffffffffffffff or b[3] != -2147483648) return 2;
        \\    if (c[7] != -128 or d[5] != 'f') return 3;
        \\    return @intCast(a[1]);
        \\}
        \\export fn main() u8 { return probe(-2147483648, "abcdefgh"); }
    , "main", 42);
}

test "explicit and contextual integer literals feed one packed byte comparison" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn probe(x: i8) u8 {
        \\    var a = @Vector(8, i8){ x, -128, 0, -1, 127, 4, 2, 1 };
        \\    _ = &a;
        \\    const b: @Vector(8, i8) = .{ -3, 0, 0, -1, 1, 4, 3, 1 };
        \\    return @bitCast(a == b);
        \\}
        \\export fn main() u8 { return probe(-3); }
    ;
    const image = try s.compile(source, "main");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", 0xad, image);
    // pcmpeqb xmm0, xmm1; pmovmskb eax, xmm0
    try testing.expectEqual(1, std.mem.count(u8, image, "\x66\x0f\x74\xc1\x66\x0f\xd7\xc0"));
    if (tests.native) try tests.execute(image, .{ .exited = 0xad });
}

test "anytype masks preserve endpoints and counts for every 16-lane comparison" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn Index(comptime T: type) type {
        \\    return Lane(@typeInfo(T).vector.len);
        \\}
        \\fn Lane(comptime len: comptime_int) type {
        \\    if (len == 16) return u4;
        \\    return u3;
        \\}
        \\fn Count(comptime T: type) type {
        \\    if (@typeInfo(T).vector.len == 16) return u5;
        \\    return u4;
        \\}
        \\fn tally(mask: anytype) Count(@TypeOf(mask)) {
        \\    const T = Count(@TypeOf(mask));
        \\    const ones: @Vector(16, T) = @splat(1);
        \\    const zeros: @Vector(16, T) = @splat(0);
        \\    return @reduce(.Add, @select(T, mask, ones, zeros));
        \\}
        \\fn first(mask: anytype) ?Index(@TypeOf(mask)) {
        \\    if (!@reduce(.Or, mask)) return null;
        \\    const lanes = @Vector(16, u4){ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 };
        \\    const missing: @Vector(16, u4) = @splat(15);
        \\    return @reduce(.Min, @select(u4, mask, lanes, missing));
        \\}
        \\fn last(mask: anytype) ?Index(@TypeOf(mask)) {
        \\    if (!@reduce(.Or, mask)) return null;
        \\    const lanes = @Vector(16, u4){ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 };
        \\    const missing: @Vector(16, u4) = @splat(0);
        \\    return @reduce(.Max, @select(u4, mask, lanes, missing));
        \\}
        \\fn probe(a: []const u8) u16 {
        \\    const V = @Vector(16, u8);
        \\    const matches = @as(V, a[0..16].*) == @as(V, @splat('x'));
        \\    const lo: u16 = first(matches) orelse 16;
        \\    const hi: u16 = last(matches) orelse 16;
        \\    const count: u16 = tally(matches);
        \\    return count * 1024 + lo * 32 + hi;
        \\}
        \\export fn main() u16 { return probe("..x..........x.."); }
    , "main");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:probe")) continue;
        const f = job.input;
        const scratch = try arena.allocator().alloc(u64, f.values.len);
        const replay = try f.prepareReplay();
        const page = if (tests.native) try mapLeaf(job) else undefined;
        defer if (tests.native) std.posix.munmap(page);
        for (0..65536) |bits| {
            var bytes: [16]u8 = undefined;
            var first: u16 = 16;
            var last: u16 = 16;
            var count: u16 = 0;
            for (&bytes, 0..) |*b, lane| {
                b.* = if (bits & (@as(usize, 1) << @intCast(lane)) == 0) '.' else 'x';
                if (b.* != 'x') continue;
                count += 1;
                if (first == 16) first = @intCast(lane);
                last = @intCast(lane);
            }
            const expected = count * 1024 + first * 32 + last;
            var cells: [48]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const ptr = try mem.input(&bytes, 1);
            try testing.expectEqual(expected, try replay.executeMemory(&.{ ptr, 16 }, &.{}, scratch, 32, &mem, &.{}));
            if (tests.native) {
                const run: *const fn ([*]const u8, usize) callconv(.c) u16 = @ptrCast(page.ptr);
                try testing.expectEqual(expected, run(&bytes, 16));
            }
        }
        return;
    }
    return error.MissingSearch;
}

test "minimum of selected u4 indices distinguishes a final match from no match" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn find(a: []const u8, needle: u8) u8 {
        \\    const V = @Vector(16, u8);
        \\    const mask: @Vector(16, bool) = @as(V, a[0..16].*) == @as(V, @splat(needle));
        \\    if (!@reduce(.Or, mask)) return 16;
        \\    const lanes = @Vector(16, u4){ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 };
        \\    const max: @Vector(16, u4) = @splat(~@as(u4, 0));
        \\    const selected = @select(u4, mask, lanes, max);
        \\    return @reduce(.Min, selected);
        \\}
        \\export fn main() u8 {
        \\    const a = "abcdefghejklemnp";
        \\    if (find(a, 'a') != 0) return 1;
        \\    if (find(a, 'p') != 15) return 2;
        \\    if (find(a, 'x') != 16) return 3;
        \\    return find(a, 'e');
        \\}
    ;
    const image = try s.compile(source, "main");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", 4, image);
    if (tests.native) try tests.execute(image, .{ .exited = 4 });
}

test "selected byte indices preserve the missing value and choose the first match" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn probe(a: []const u8) u8 {
        \\    const V = @Vector(16, u8);
        \\    const matches = @as(V, a[0..16].*) == @as(V, @splat(1));
        \\    const lanes = @Vector(16, u8){ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 };
        \\    const missing: V = @splat(255);
        \\    return @reduce(.Min, @select(u8, matches, lanes, missing));
        \\}
        \\export fn main() u8 { return probe("abcdefghijklmnop"); }
    , "main");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:probe")) continue;
        const f = job.input;
        const scratch = try arena.allocator().alloc(u64, f.values.len);
        const replay = try f.prepareReplay();
        const page = if (tests.native) try mapLeaf(job) else undefined;
        defer if (tests.native) std.posix.munmap(page);
        for ([_]u16{ 0, 1, 0x8000, 0x8100, 0x8080, 0xaaaa, 0xffff }) |bits| {
            const mask: @Vector(16, bool) = @bitCast(bits);
            var bytes: [16]u8 = undefined;
            for (&bytes, 0..) |*b, lane| b.* = @intCast((bits >> @intCast(lane)) & 1);
            const missing: @Vector(16, u8) = @splat(255);
            const expected = @reduce(.Min, @select(u8, mask, std.simd.iota(u8, 16), missing));
            var cells: [48]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const ptr = try mem.input(&bytes, 1);
            try testing.expectEqual(expected, try replay.executeMemory(&.{ ptr, 16 }, &.{}, scratch, 16, &mem, &.{}));
            if (tests.native) {
                const run: *const fn ([*]const u8, usize) callconv(.c) u8 = @ptrCast(page.ptr);
                try testing.expectEqual(expected, run(&bytes, 16));
            }
        }
        return;
    }
    return error.MissingSearch;
}

test "comptime vector stores check each lane and invalidate a previous mask scan" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn lanes(comptime T: type, comptime len: usize) @Vector(len, T) {
        \\    comptime {
        \\        var a: [len]T = undefined;
        \\        for (&a, 0..) |*v, i| v.* = @as(T, @intCast(
    ;
    const suffix =
        \\        ));
        \\        return @as(@Vector(len, T), a);
        \\    }
        \\}
        \\export fn main() u8 {
        \\    const v: @Vector(8, u8) = @splat(42);
        \\    const empty: @Vector(8, u3) = @splat(7);
        \\    return @reduce(.Min, @select(u3, v == v, lanes(u3, 8), empty));
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "i" ++ suffix, "main", 0);
    try tests.checkSource(&s, prefix ++ "7 - i" ++ suffix, "main", 0);
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "i + 1" ++ suffix, "main"));
}

test "select falls back to lane values for reordered indices and competing broadcasts" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn probe(bytes: []const u8) u8 {
        \\    const V = @Vector(8, u8);
        \\    const mask = @as(V, bytes[0..8].*) == @as(V, @splat('x'));
        \\    const lanes = V{ 0, 1, 2, 3, 4, 5,
    ;
    const suffix = "} export fn main() u8 { return probe(\".......x\"); }";
    const min = "); return @reduce(.Min, @select(u8, mask, lanes, missing)); " ++ suffix;
    try tests.checkSource(&s, prefix ++ "7, 6 }; const missing: V = @splat(255" ++ min, "main", 6);
    try tests.checkSource(&s, prefix ++ "6, 7 }; const missing: V = @splat(6" ++ min, "main", 6);
    try tests.checkSource(&s, prefix ++
        \\6, 7 };
        \\    const high: V = @splat(255);
        \\    const selected = @select(u8, mask, lanes, high);
        \\    if (selected[6] != 255 or selected[7] != 7) return 1;
        \\    return @reduce(.Max, selected);
    ++ suffix, "main", 255);
}

test "inline local methods compare byte snapshots and splats in lane order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn width() ?comptime_int { return 8; }
        \\export fn main() u8 {
        \\    const Block = if (width()) |n| struct {
        \\        pub const size = n;
        \\        pub const Bytes = @Vector(size, u8);
        \\        pub inline fn differences(a: Bytes, b: Bytes) u8 {
        \\            return @bitCast(a != b);
        \\        }
        \\    } else struct {};
        \\    const data = "aabaaaabaz";
        \\    const left: Block.Bytes = @bitCast(data[0..8].*);
        \\    const right: Block.Bytes = @bitCast(data[1..9].*);
        \\    const fill: Block.Bytes = @splat('a');
        \\    if (Block.differences(left, right) != 0b11000110) return 1;
        \\    if (Block.differences(fill, left) != 0b10000100) return 2;
    ;
    try tests.checkSource(&s, prefix ++ "return Block.differences(right, right); }", "main", 0);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const wide: @Vector(16, u8) = @splat(0); return Block.differences(left, wide); }", "main"));
}

test "widened lanes keep unsigned snapshots across a generic call and an aliasing write" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn hold(comptime T: type, x: T) T { return x; }
        \\fn widen(comptime start: usize, dst: []u16, src: []u8) void {
        \\    const bytes: @Vector(8, u8) = src[0..8].*;
        \\    const words = hold(@Vector(8, u16), bytes);
        \\    src[1] = 0;
        \\    dst[start..][0..8].* = words;
        \\}
        \\export fn main() u8 {
        \\    var src = [_]u8{ 0, 255, 2, 3, 4, 5, 6, 128 };
        \\    var dst: [10]u16 = undefined;
        \\    dst[0] = 11;
        \\    dst[9] = 13;
        \\    widen(1, &dst, &src);
        \\    if (dst[2] != 255 or dst[8] != 128) return 1;
        \\    return @intCast(dst[0] + dst[9] + dst[7]);
        \\}
    ;
    const image = try s.compile(source, "main");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", 30, image);
    if (tests.native) try tests.execute(image, .{ .exited = 30 });
}

test "a comptime generic call widens a byte snapshot before storing words" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn hold(comptime T: type, x: T) T { return x; }
        \\fn read(src: []const u8) u16 {
        \\    const bytes: @Vector(8, u8) = src[0..8].*;
        \\    const words = hold(@Vector(8, u16), bytes);
        \\    var dst: [8]u16 = undefined;
        \\    dst[0..8].* = words;
        \\    return dst[1] + dst[7];
        \\}
        \\export fn start() u16 { return comptime read("a\xffbcdef\x80"); }
    , "start", 383);
}

test "byte vector and preserves separate snapshots and both ends of the mask" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn probe(a: []const u8, mask: u8) u8 {
        \\    const V = @Vector(8, u8);
        \\    const left: V = a[0..8].*;
        \\    const right: V = a[8..16].*;
        \\    const keep: V = @splat(mask);
        \\    const both = left & right;
        \\    const matches = keep & both == keep;
        \\    return @bitCast(matches);
        \\}
        \\export fn main() u8 { return probe("CAACCDBGGGCCAAAC", 3); }
    ;
    const image = try s.compile(source, "main");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", 0x89, image);
    if (tests.native) try tests.execute(image, .{ .exited = 0x89 });
}

test "vector loads snapshot before aliasing calls and subsequent writes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const V = @Vector(16, u8);
        \\fn mutate(a: []u8) usize { a[1] = 0; return 1; }
        \\fn check(a: []u8) u8 {
        \\    const S = struct { pub const Chunk = @Vector(16, u8); };
        \\    const saved = a[1..17].*;
        \\    const chunk: S.Chunk = @bitCast(a[1..17].*);
        \\    const before: V = a[1..17].*;
        \\    const after = @as(V, a[mutate(a)..][0..16].*);
        \\    const copy: @Vector(16, u8) = @bitCast(saved);
        \\    if (!@reduce(.And, chunk == before)) return 6;
        \\    if (!@reduce(.And, copy == before)) return 7;
        \\    if (@reduce(.And, before == after)) return 1;
        \\    if (!@reduce(.Or, before == after)) return 2;
        \\    @memset(a, 0);
        \\    const zero: @Vector(16, u8) = a[0..16].*;
        \\    if (@reduce(.Or, before == zero)) return 3;
        \\    if (!@reduce(.Or, after == zero)) return 4;
        \\    const same = @reduce(.And, zero == @as(V, a[1..17].*));
        \\    if (!same) return 5;
        \\    return 42;
        \\}
        \\export fn main() u8 {
        \\    var a = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 255 };
        \\    return check(&a);
        \\}
    ;
    const image = try s.compile(source, "main");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "a runtime byte search keeps one mask across an aliasing call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const V = @Vector(16, u8);
        \\fn wipe(a: []u8) void { @memset(a, 0); }
        \\fn search(a: []u8, needle: u8) u8 {
        \\    const chunk: V = a[1..17].*;
        \\    const wanted: V = @splat(needle);
        \\    const matches: @Vector(16, bool) = chunk == wanted;
        \\    wipe(a);
        \\    if (!@reduce(.Or, matches)) return 1;
        \\    if (@reduce(.And, matches)) return 2;
        \\    const bits: u16 = @bitCast(matches);
        \\    if (bits != 0x8024) return 3;
        \\    if (@reduce(.Or, @as(V, @splat(needle)) == @as(V, a[1..17].*))) return 4;
        \\    return 42;
        \\}
        \\export fn main() u8 {
        \\    var a = [_]u8{ 255, 1, 2, 255, 4, 5, 255, 7, 8, 9, 10, 11, 12, 13, 14, 15, 255 };
        \\    return search(&a, 255);
        \\}
    ;
    const image = try s.compile(source, "main");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "bounded search returns the first matching lane or scans the remaining bytes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn find(a: []const u8, needle: u8) usize {
        \\    const V = @Vector(16, u8);
        \\    const wanted: V = @splat(needle);
        \\    var i: usize = 0;
        \\    while (i + 16 <= a.len) : (i += 16) {
        \\        const matches = @as(V, a[i..][0..16].*) == wanted;
        \\        if (@reduce(.Or, matches)) {
        \\            const bits: u16 = @bitCast(matches);
        \\            return i + @ctz(bits);
        \\        }
        \\    }
        \\    while (i < a.len) : (i += 1) {
        \\        if (a[i] == needle) return i;
        \\    }
        \\    return a.len;
        \\}
        \\export fn main() u8 {
        \\    const a = "abcdefghijklmnopqrstuuvwxabcdefgxyz";
        \\    if (find("", 'x') != 0) return 1;
        \\    if (find(a, 'a') != 0) return 2;
        \\    if (find(a, 'p') != 15) return 3;
        \\    if (find(a, 'u') != 20) return 4;
        \\    if (find(a, 'z') != 34) return 5;
        \\    if (find("hi", '!') != 2) return 6;
        \\    return 42;
        \\}
    ;
    const image = try s.compile(source, "main");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "main", 42, image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "a scoped mask exit reads the updated padded accumulator before the back edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn scan(a: []const u8, needle: u8) u21 {
        \\    const V = @Vector(16, u8);
        \\    const wanted: V = @splat(needle);
        \\    var i: usize = 0;
        \\    var x: u21 = 0x100001;
        \\    while (i + 16 <= a.len) : (i += 16) {
        \\        const matches = @as(V, a[i..][0..16].*) == wanted;
        \\        x <<= 1;
        \\        if (@reduce(.Or, matches)) {
        \\            const bits: u16 = @bitCast(matches);
        \\            const lane = @ctz(bits);
        \\            return x + lane;
        \\        }
        \\        x += 16;
        \\    }
        \\    return x;
        \\}
        \\export fn main() u8 {
        \\    const a = "abcdefghijklmnop0123456789abcdef";
        \\    if (scan(a, 'p') != 17) return 1;
        \\    if (scan(a, 0) != 52) return 2;
        \\    return @intCast(scan(a, '6'));
        \\}
    , "main", 42);
}

test "a generic reduction returns the reflected lane at comptime and runtime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn combine(comptime V: type, x: V) @typeInfo(V).vector.child {
        \\    return @reduce(.Xor, x);
        \\}
        \\fn check(comptime V: type, comptime input: V, expected: @typeInfo(V).vector.child) bool {
        \\    const folded = comptime combine(V, input);
        \\    return folded == expected and combine(V, input) == expected;
        \\}
        \\export fn main() u8 {
        \\    if (!check(@Vector(3, bool), .{ false, true, false }, true)) return 1;
        \\    if (!check(@Vector(3, bool), .{ true, false, true }, false)) return 2;
        \\    if (!check(@Vector(3, i8), .{ -8, 5, 2 }, -1)) return 3;
        \\    return 42;
        \\}
    , "main", 42);
}

test "wide reductions order the sign bit and wrap at the lane width for constants and parameters" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime V: type, comptime x: V, y: V, comptime W: type, comptime a: W, b: W) u8 {
        \\    if (@reduce(.Min, x) != -3 or @reduce(.Min, y) != -3) return 1;
        \\    if (@reduce(.Add, x) != -0xfffffffffffffffe or @reduce(.Add, y) != -0xfffffffffffffffe) return 2;
        \\    const high = 0x100000000000000000000000000000001;
        \\    if (@reduce(.Max, a) != high or @reduce(.Max, b) != high) return 3;
        \\    if (@reduce(.Mul, a) != 6 or @reduce(.Mul, b) != 6) return 4;
        \\    return 42;
        \\}
        \\fn run(comptime V: type, comptime x: V, comptime W: type, comptime a: W) u8 {
        \\    return check(V, x, x, W, a, a);
        \\}
        \\export fn main() u8 {
        \\    return run(@Vector(3, i65), .{ -3, 0xffffffffffffffff, 6 },
        \\        @Vector(3, u129), .{ 2, 0x100000000000000000000000000000001, 3 });
        \\}
    , "main", 42);
}

test "signed reductions agree with Zig for every leading byte, including wraparound" {
    inline for (comptime std.meta.tags(std.lang.ReduceOp)) |op| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try s.begin("fn probe(x: i8) i8 { return @reduce(." ++ @tagName(op) ++ ", @Vector(3, i8){ x, -7, 13 }); }" ++
            "export fn main() i8 { return probe(1); }", "main");
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const job = while (try s.next(arena.allocator())) |candidate| {
            if (std.mem.eql(u8, s.state.building.units.keys()[candidate.ticket.index], "root.zig:probe")) break candidate;
        } else return error.MissingProbe;
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        const replay = try job.input.prepareReplay();
        const page = if (tests.native) try mapLeaf(job) else undefined;
        defer if (tests.native) std.posix.munmap(page);
        for (0..256) |bits| {
            const x: i8 = @bitCast(@as(u8, @intCast(bits)));
            const expected = @reduce(op, @Vector(3, i8){ x, -7, 13 });
            const actual = try replay.execute(&.{bits}, &.{}, scratch, 16);
            try testing.expectEqual(@as(u8, @bitCast(expected)), @as(u8, @truncate(actual)));
            if (tests.native) {
                const run: *const fn (i8) callconv(.c) i8 = @ptrCast(page.ptr);
                try testing.expectEqual(expected, run(x));
            }
        }
    }
}

test "comptime extended reductions return a scalar at lane precision" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn sum(comptime T: type, v: T) @typeInfo(T).vector.child {
        \\    @setFloatMode(.optimized);
        \\    return @reduce(.Add, v);
        \\}
        \\inline fn minimum(comptime T: type, v: T) @typeInfo(T).vector.child {
        \\    return @reduce(.Min, v);
        \\}
        \\export fn main() u8 {
        \\    const a = comptime sum(@Vector(3, f80), .{ 0x1p64, 1, -0x1p64 });
        \\    const b = comptime minimum(@Vector(3, f128), .{ 2, 0x1.0000000000000001p0, 3 });
        \\    if (@TypeOf(a) != f80 or a != 0) return 1;
        \\    if (@TypeOf(b) != f128 or b != 0x1.0000000000000001p0) return 2;
        \\    return 0;
        \\}
    , "main", 0);
}

test "comptime lane writes preserve snapshots and strict reduction order at runtime" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    // The second lane rounds away before cancellation. Pairwise addition
    // would lose the last lane as well and produce zero.
    try tests.checkSource(&s,
        \\inline fn runtime(comptime T: type, comptime x: T) T {
        \\    if (@inComptime()) return x;
        \\    return struct { var data: T = x; }.data;
        \\}
        \\inline fn sum(comptime T: type, comptime bits: comptime_int, _: T) @typeInfo(T).vector.child {
        \\    comptime var v: T = @splat(1);
        \\    v[0] = @exp2(bits);
        \\    const old = v;
        \\    v[2] = -v[0];
        \\    v[3] = @exp2(-bits);
        \\    if (old[2] != 1) return 9;
        \\    return @reduce(.Add, runtime(T, v));
        \\}
        \\fn check(comptime T: type, comptime bits: comptime_int, comptime x: T, comptime want: comptime_float) bool {
        \\    const expected = comptime sum(T, bits, x);
        \\    if (expected != want) return false;
        \\    return sum(T, bits, x) == expected;
        \\}
        \\export fn start() u8 {
        \\    if (!check(@Vector(4, f16), 11, undefined, 0x1p-11)) return 1;
        \\    if (!check(@Vector(4, f128), 113, undefined, 0x1p-113)) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "float reductions keep the last constant zero and ignore a leading extended NaN" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn maximum(a: anytype) f128 {
        \\    const N = @typeInfo(@TypeOf(a)).array.len;
        \\    const T = @typeInfo(@TypeOf(a)).array.child;
        \\    return @reduce(.Max, @as(@Vector(N, T), a));
        \\}
        \\export fn main() u8 {
        \\    const bits: u32 = @bitCast(@reduce(.Min, @Vector(2, f32){ 0.0, -0.0 }));
        \\    if (bits != 0x80000000) return 1;
        \\    const nan: f128 = @bitCast(@as(u128, 0x7fff8000000000000000000000000000));
        \\    if (maximum([2]f128{ nan, -3.0 }) != -3.0) return 2;
        \\    return 0;
        \\}
    , "main", 0);
}

test "a comparison mask and its reduction retain their types across a comptime capture" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    const v = @Vector(3, i32){ 3, -1, 4 };
        \\    const mask = v > @as(@Vector(3, i32), @splat(0));
        \\    comptime { if (@TypeOf(mask) != @Vector(3, bool)) @compileError("mask"); }
        \\    const parity = @reduce(.Xor, mask);
        \\    comptime { if (@TypeOf(parity) != bool) @compileError("parity"); }
        \\    return @intFromBool(parity);
        \\}
    , "main", 0);
}

test "byte search packs lane zero first and shares one comparison for all three uses" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn probe(a: []const u8, needle: u8) u32 {
        \\    const V = @Vector(16, u8);
        \\    const matches = @as(V, a[0..16].*) == @as(V, @splat(needle));
        \\    const bits: u16 = @bitCast(matches);
        \\    var result: u32 = bits;
        \\    if (@reduce(.Or, matches)) result += 65536;
        \\    if (@reduce(.And, matches)) result += 131072;
        \\    return result;
        \\}
        \\export fn main() u32 { return probe("abcdefghijklmnop", 0); }
    , "main");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:probe")) continue;
        const f = job.input;
        var comparisons: usize = 0;
        for (f.values) |v| switch (v.kind) {
            .eq_bytes => comparisons += 1,
            .load => return error.ScalarizedVector,
            else => {},
        };
        try testing.expectEqual(1, comparisons);
        const scratch = try arena.allocator().alloc(u64, f.values.len);
        const replay = try f.prepareReplay();
        for (0..256) |n| {
            const needle: u8 = @intCast(n);
            for (0..18) |lane| {
                var bytes: [16]u8 = @splat(if (lane == 17) needle else needle ^ 1);
                if (lane < 16) bytes[lane] = needle;
                var cells: [48]memory.Cell = undefined;
                var mem = memory.Memory.init(&cells);
                const ptr = try mem.input(&bytes, 1);
                const expected: u32 = switch (lane) {
                    16 => 0,
                    17 => 0x3ffff,
                    else => 0x10000 | (@as(u32, 1) << @intCast(lane)),
                };
                try testing.expectEqual(expected, try replay.executeMemory(&.{ ptr, 16, needle }, &.{}, scratch, 16, &mem, &.{}));
            }
        }
        return;
    }
    return error.MissingSearch;
}

test "eight-byte snapshots preserve every lane mask across writes at a page boundary" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn probe(a: []u8, needle: u8) u32 {
        \\    const V = @Vector(8, u8);
        \\    const before: V = a[0..8].*;
        \\    a[0] = needle;
        \\    const matches: @Vector(8, bool) = before == @as(V, @splat(needle));
        \\    const bits: u8 = @bitCast(matches);
        \\    const lanes = @Vector(8, u3){ 0, 1, 2, 3, 4, 5, 6, 7 };
        \\    const max: @Vector(8, u3) = @splat(7);
        \\    const first: u32 = @reduce(.Min, @select(u3, matches, lanes, max));
        \\    const ones: @Vector(8, u4) = @splat(1);
        \\    const zeros: @Vector(8, u4) = @splat(0);
        \\    const count: u32 = @reduce(.Add, @select(u4, matches, ones, zeros));
        \\    var result: u32 = count * 8192 + first * 1024 + bits;
        \\    if (@reduce(.Or, matches)) result += 256;
        \\    if (@reduce(.And, matches)) result += 512;
        \\    return result;
        \\}
        \\export fn main() u32 {
        \\    var a = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7 };
        \\    return probe(&a, 0);
        \\}
    , "main");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:probe")) continue;
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        const page_size = std.heap.pageSize();
        const pages = if (tests.native) try std.posix.mmap(null, 2 * page_size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0) else undefined;
        defer if (tests.native) std.posix.munmap(pages);
        if (tests.native) try std.process.protectMemory(@alignCast(pages[page_size..]), .{});
        const code = if (tests.native) try mapLeaf(job) else undefined;
        defer if (tests.native) std.posix.munmap(code);
        const replay = try job.input.prepareReplay();
        for (0..256) |mask| {
            const needle: u8 = @intCast(255 - mask);
            const flags: u32 = if (mask == 0) 0 else if (mask == 255) 0x3ff else @intCast(256 + mask);
            const first: u32 = @min(7, @ctz(mask));
            var count: u32 = 0;
            var cells: [32]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const ptr = try mem.alloc(8, 8);
            for (0..8) |lane| {
                const byte = if (mask & (@as(usize, 1) << @intCast(lane)) != 0) needle else needle ^ 1;
                if (byte == needle) count += 1;
                try mem.store(ptr + lane, 1, byte);
                if (tests.native) pages[page_size - 8 + lane] = byte;
            }
            const expected = count * 8192 + first * 1024 + flags;
            try testing.expectEqual(expected, try replay.executeMemory(&.{ ptr, 8, needle }, &.{}, scratch, 16, &mem, &.{}));
            try testing.expectEqual(needle, try mem.load(ptr, 1));
            if (tests.native) {
                const run: *const fn ([*]u8, usize, u8) callconv(.c) u32 = @ptrCast(code.ptr);
                try testing.expectEqual(expected, run(pages.ptr + page_size - 8, 8, needle));
                try testing.expectEqual(needle, pages[page_size - 8]);
            }
        }
        return;
    }
    return error.MissingSearch;
}

test "reductions check each unaligned range before evaluating the next operand" {
    const bytes = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 15, 255 };
    const starts = [_]u64{ 0, 1, 2, 3, 18, 19, std.math.maxInt(u64) };
    inline for (.{ ir.Reduce.And, ir.Reduce.Or }) |op| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try s.begin(
            \\extern fn offset(id: u8) usize;
            \\export fn main() u8 {
            \\    const V = @Vector(16, u8);
            \\    const a = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 15, 255 };
        ++ "return @intFromBool(@reduce(." ++ @tagName(op) ++ ", @as(V, a[offset(1)..][0..16].*) == @as(V, a[offset(2)..][0..16].*))); }", "main");
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const f = (try s.next(arena.allocator())).?.input;
        const scratch = try arena.allocator().alloc(u64, f.values.len);
        var reductions: usize = 0;
        var snapshots: usize = 0;
        for (f.values) |v| switch (v.kind) {
            .reduce_mask => reductions += 1,
            .snapshot_bytes => snapshots += 1,
            .load => return error.ScalarizedVector,
            else => {},
        };
        try testing.expectEqual(1, reductions);
        try testing.expectEqual(2, snapshots);
        for (starts) |a| for (starts) |b| {
            var cells: [96]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const data = s.state.building.data.values()[0];
            const address = try mem.input(data.bytes, data.alignment);
            const calls = [_]ir.Call{
                .{ .arguments = &.{1}, .result = a },
                .{ .arguments = &.{2}, .result = b },
            };
            const result = f.executeMemory(&.{}, if (a > 2) calls[0..1] else &calls, scratch, 16, &mem, &.{address});
            if (a > 2 or b > 2) {
                const bad = if (a > 2) a else b;
                try testing.expectError(if (bad == std.math.maxInt(u64)) error.Overflow else error.OutOfBounds, result);
                continue;
            }
            var matches: usize = 0;
            for (0..16) |lane| matches += @intFromBool(bytes[a + lane] == bytes[b + lane]);
            try testing.expectEqual(@intFromBool(if (op == .And) matches == 16 else matches != 0), try result);
        };
    }
}

test "generic fixed array borrows feed vector comparisons at runtime offsets" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn equal(comptime n: usize, p: *const [n]u8, q: *const [n]u8) bool {
        \\    const V = @Vector(16, u8);
        \\    return @reduce(.And, @as(V, p.*) == @as(V, q.*));
        \\}
        \\fn probe(a: []const u8, i: usize) u8 {
        \\    const view = a[i..][0..16];
        \\    if (!equal(16, view, a[2..18])) return 1;
        \\    if (equal(16, view, a[1..17])) return 2;
        \\    return 42;
        \\}
        \\export fn main() u8 { return probe("xxabcdefghijklmnop", 2); }
    , "main", 42);
}

test "a vector reduction cannot read adjacent storage or reinterpret other lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn main() u8 { const a = \"abcdefghijklmnop\"; const v: ";
    const suffix = "; return @intFromBool(@reduce(.Or, v == v)); }";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@Vector(16, u8) = a[0..15].*" ++ suffix, "main"));
    try testing.expectError(error.InvalidBitCast, s.begin(prefix ++ "@Vector(16, u8) = @bitCast(a[0..15].*)" ++ suffix, "main"));
    try testing.expectError(error.InvalidBitCast, s.begin(prefix ++ "@Vector(8, u8) = @bitCast(a[0..16].*)" ++ suffix, "main"));
    try tests.checkSource(&s, prefix ++ "@Vector(16, i8) = a[0..16].*; return @intCast(v[15]); }", "main", 'p');
    try testing.expectError(error.TypeMismatch, s.begin("fn read(a: []const u8) u8 { const v: @Vector(16, i8) = a[0..16].*" ++ suffix ++
        "export fn main() u8 { return read(\"abcdefghijklmnop\"); }", "main"));
    const mask = "export fn main() u8 { const v: @Vector(16, u8) = @splat(1); const matches = v == v; ";
    try testing.expectError(error.InvalidBitCast, s.begin(mask ++ "return @bitCast(matches); }", "main"));
    try testing.expectError(error.UnsupportedCondition, s.begin(mask ++ "if (matches) return 1; return 0; }", "main"));
    try tests.checkSource(&s, "export fn main() u8 { const v: @Vector(4, u8) = @splat(1)" ++ suffix, "main", 1);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@Vector(8, u8) = a[0..7].*" ++ suffix, "main"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn main() u8 { const v: @Vector(8, u8) = @splat(1); return @intFromBool(@reduce(.Or, v == @as(@Vector(16, u8), @splat(1)))); }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(mask ++ "return @bitCast(@as(@Vector(8, bool), matches)); }", "main"));
}

test "a runtime parameter takes the vector computed from an earlier argument" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const V = @Vector(4, u8);
        \\fn Width(comptime T: type) type { return if (@typeInfo(T) == .vector) V else u8; }
        \\fn run(a: anytype, b: Width(@TypeOf(a))) u8 { return (a + b)[2]; }
        \\export fn start() u8 { return run(V{ 1, 2, 3, 4 }, @as(V, @splat(39))); }
    , "start", 42);
}

test "a type helper selects a vector mask from peer arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const len = 4;
        \\fn Mask(comptime T: type) type {
        \\    return if (@typeInfo(T) == .vector) @Vector(len, bool) else bool;
        \\}
        \\fn lt(a: anytype, b: anytype) Mask(@TypeOf(a, b)) { return a < b; }
        \\export fn start() u8 {
        \\    const a: @Vector(4, u8) = .{ 1, 2, 3, 4 };
        \\    const b: @Vector(4, u8) = @splat(3);
        \\    return @select(u8, lt(a, b), @as(@Vector(4, u8), @splat(42)), a)[1];
        \\}
    , "start", 42);
}

test "a vector result reflects its length and lane from different arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn gather(slice: anytype, index: anytype) @Vector(@typeInfo(@TypeOf(index)).vector.len, @typeInfo(@TypeOf(slice)).pointer.child) {
        \\    const n = @typeInfo(@TypeOf(index)).vector.len;
        \\    const E = @typeInfo(@TypeOf(slice)).pointer.child;
        \\    var out: [n]E = undefined;
        \\    comptime var i = 0;
        \\    inline while (i < n) : (i += 1) out[i] = slice[index[i]];
        \\    return out;
        \\}
        \\const values = [_]u16{ 11, 42, 7 };
        \\export fn start() u16 {
        \\    const idx: @Vector(2, u16) = .{ 2, 1 };
        \\    return gather(@as([]const u16, &values), idx)[1];
        \\}
    , "start", 42);
}

test "a vector cast through a field result pointer uses the destination lanes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Out = struct { x: @Vector(4, u16) };
        \\fn run(v: @Vector(4, f32)) u16 {
        \\    const out: Out = .{ .x = @intFromFloat(@round(v)) };
        \\    return out.x[2];
        \\}
        \\export fn start() u16 { return run(.{ 1, 2, 41.8, 3 }); }
    , "start", 42);
}

test "a vector parameter and expanded vector result use their named dimension" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const n: usize = 4;
        \\fn twice(xs: @Vector(n, f32)) @Vector(n, f32) { return xs + xs; }
        \\fn read(xs: @Vector(n, f32)) u8 { return @intFromFloat(twice(xs)[2]); }
        \\export fn start() u8 { return read(.{ 0, 0, 21, 0 }); }
    , "start", 42);
}

test "a selected vector block copies into its own zero-filled array" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(comptime limit: bool, src: []const u8) u8 {
        \\    const v: @Vector(4, u8) = if (limit) blk: {
        \\        var result: [4]u8 = @splat(0);
        \\        const n = src.len;
        \\        @memcpy(result[0..n], src);
        \\        break :blk result;
        \\    } else src[0..4].*;
        \\    return v[0] + v[1] + v[3];
        \\}
        \\export fn start() u8 { return run(true, &.{40, 2}); }
    , "start", 42);
}

test "a shuffle evaluates its mask call without taking the missing field trap" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = packed struct { a: u8, b: u8 };
        \\fn mask(T: type, field: []const u8) [2]i32 {
        \\    inline for (@typeInfo(T).@"struct".field_names, 0..) |name, i| {
        \\        if (name[0] == field[0]) return .{ i, i + 2 };
        \\    }
        \\    @compileError("missing " ++ field);
        \\}
        \\export fn start() u8 {
        \\    const v: @Vector(4, u8) = .{ 1, 40, 3, 2 };
        \\    const r = @shuffle(u8, v, undefined, mask(Pair, "b"));
        \\    return r[0] + r[1];
        \\}
    , "start", 42);
}

test "a file constant preserves an inferred vector returned by a generic call" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fill(comptime T: type, value: T) @Vector(4, T) { return @splat(value); }
        \\const values = fill(u16, 21);
        \\export fn start() u8 {
        \\    const doubled = values + values;
        \\    return @intCast(doubled[2]);
        \\}
    , "start", 42);
}
