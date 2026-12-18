const std = @import("std");
const print = std.debug.print;
const testing = std.testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "field defaults query the layout of each factory instance" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const Box = @import("box.zig").Box;
        \\export fn start() u8 {
        \\    const a: Box(u8) = .seed;
        \\    const b: Box(u32) = .seed;
        \\    return a.stride * 10 + b.stride + b.alignment;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "box.zig", .bytes =
        \\pub fn Box(comptime T: type) type {
        \\    return struct {
        \\        payload: T,
        \\        stride: u8 = @sizeOf(@This()),
        \\        alignment: u8 = @alignOf(@This()),
        \\        pub const seed: @This() = .{ .payload = 0 };
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "nested defaults replay sibling constants and check overridden layout expressions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const Header = extern struct {
        \\    const start_offset = @offsetOf(@This(), "value");
        \\    size: u8 = @sizeOf(@This()) + bias,
        \\    pos: u8 = start_offset + extra,
        \\    value: u32,
        \\};
        \\const Packet = struct { header: Header, tail: u64 };
        \\export fn start() u8 {
        \\    const p = Packet{ .header = .{ .value = 0, .pos = 3 }, .tail = 0 };
        \\    return p.header.size + p.header.pos;
        \\}
    ;
    try tests.checkSource(&s, "const bias = 1; const extra = 0;" ++ body, "start", 12);
    try tests.checkSource(&s, "const bias = 1; const extra = 251;" ++ body, "start", 12);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.OutOfRange, s.compile("const bias = 1; const extra = 252;" ++ body, "start"));
    try tests.checkSource(&s, "const bias = 2; const extra = 0;" ++ body, "start", 13);
}

fn check(s: *Session, source: [:0]const u8, expected: u64) !void {
    errdefer print("{s}\n", .{source});
    try s.begin(source, "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())) orelse return error.StaleLayout;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    try testing.expectEqual(expected, try job.input.execute(&.{}, &.{}, scratch, 1));
    try testing.expect(try s.accept(try job.run()));
    while (try s.next(arena.allocator())) |dep| try testing.expect(try s.accept(try dep.run()));
    testing.allocator.free(try s.finish());
}

test "layout queries distinguish logical bits from ABI storage and fold before coercion" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ bool, u0, void, u1, u5, i8, u16, i32, usize, [0]u64, [7]bool, [3][5]u3, [9]i64 }) |T| {
        const source = comptime std.fmt.comptimePrint(
            \\export fn start() u64 {{
            \\    const bytes: u8 = @sizeOf({0s});
            \\    return @as(u64, bytes) * 100000 + @alignOf({0s}) * 1000 + @bitSizeOf({0s});
            \\}}
        , .{@typeName(T)});
        try check(&s, source, @sizeOf(T) * 100000 + @alignOf(T) * 1000 + @bitSizeOf(T));
    }
}

test "union layout separates payload size, alignment and packed width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\export fn start() usize {
        \\    const Bits = packed union { a: i13, b: u13 };
        \\    return @sizeOf([2]U) * 10000 + @alignOf(U) * 1000 + @sizeOf(Bits) * 100 + @bitSizeOf(Bits);
        \\}
    ;
    try check(&s, "const U = extern union { a: [9]u8, b: u32 };" ++ body, 24 * 10000 + 4000 + 213);
    try check(&s, "const U = extern union { a: [9]u8, b: *u8 };" ++ body, 32 * 10000 + 8000 + 213);
    try check(&s, "const U = union { a: u32, b: u16 };" ++ body, 16 * 10000 + 4000 + 213);
    try check(&s, "const U = union { a: void };" ++ body, 1000 + 213);
    try testing.expectError(error.TypeMismatch, s.begin("const U = packed union(u16) { a: i13, b: u13 };" ++ body, "start"));
}

test "vector aliases keep lane identity and layout through scalar replay and specialization" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const V = @Vector(n, Lane);
        \\const stride = @sizeOf([2]V);
        \\inline fn bits(comptime T: type) usize { return @bitSizeOf(T); }
        \\export fn start() usize {
        \\    const Local = @Vector(n, Lane);
        \\    if (Local != V) return 0;
        \\    return stride * 1000000 + @alignOf(Local) * 10000 + bits(V);
        \\}
    ;
    // These are baseline x86_64-linux strides and alignments, even on AVX hosts.
    inline for (.{ bool, u1, i13, f32, u128 }, .{ 25, 25, 9, 3, 0 }, .{ 8, 64, 64, 32, 0 }, .{ 4, 16, 16, 16, 1 }) |Lane, n, stride, alignment| {
        const V = @Vector(n, Lane);
        const prefix = comptime std.fmt.comptimePrint("const Lane = {s}; const n = {d};\n", .{ @typeName(Lane), n });
        try check(&s, prefix ++ body, stride * 1000000 + alignment * 10000 + @bitSizeOf(V));
    }
}

test "wrapped vector types reflect the actual child and never lower as arrays" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try check(&s,
        \\export fn start() usize {
        \\    const info = @typeInfo(@Vector(3, i32));
        \\    if (info != .vector or info.vector.child != i32) return 0;
        \\    if (@Vector(3, i32) == @Vector(3, u32)) return 0;
        \\    return @sizeOf([3]@Vector(5, f32)) + @alignOf(@Vector(2, u1)) + info.vector.len;
        \\}
    , 3 * 32 + 16 + 3);
    try check(&s,
        \\const builtin = @import("builtin");
        \\export fn start() usize {
        \\    const V = @Vector(17, u8);
        \\    if (@alignOf(V) != switch (builtin.zig_backend) { .stage2_x86_64 => 16, else => 32 }) return 0;
        \\    return switch (@typeInfo(V)) { .vector => |v| v.len + @sizeOf(v.child), else => 0 };
        \\}
    , 18);
    try check(&s, "export fn start() u8 { const v = @Vector(2, u8){1, 2}; return v[0]; }", 1);
    try testing.expectError(error.UnsupportedSignature, s.compile("export fn start() usize { return @sizeOf(@Vector(2, void)); }", "start"));
    try testing.expectError(error.Overflow, s.compile("export fn start() usize { return @sizeOf(@Vector(4294967296, bool)); }", "start"));
}

test "record queries invalidate unchanged bodies even when only offsets change" {
    const A = struct { a: u8, b: u32, c: u16 };
    const B = extern struct { a: u8, b: u32, c: u16 };
    const C = extern struct { c: u16, b: u32, a: u8 };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ A, B, C }, .{ "struct { a:u8, b:u32, c:u16 }", "extern struct { a:u8, b:u32, c:u16 }", "extern struct { c:u16, b:u32, a:u8 }" }) |T, decl| {
        const source = "const R = " ++ decl ++ ";\n" ++
            \\const stride = @sizeOf(R);
            \\export fn start() u64 {
            \\    const size = @sizeOf([3]R);
            \\    return size * 1000000 + stride * 10000 + @alignOf(R) * 100 + @offsetOf(R, "a");
            \\}
        ;
        try check(&s, source, @sizeOf([3]T) * 1000000 + @sizeOf(T) * 10000 + @alignOf(T) * 100 + @offsetOf(T, "a"));
    }
    try testing.expectError(error.NoBitSize, s.compile("const R = struct { a:u8 }; export fn start() u64 { return @bitSizeOf(R); }", "start"));
    try testing.expectError(error.MissingMember, s.compile("const R = struct { a:u8 }; export fn start() u64 { return @offsetOf(R, \"b\"); }", "start"));
}

test "record slice layout stops at the descriptor across child edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\export fn start() usize { return @sizeOf(D) * 100 + @alignOf(D) * 10 + @offsetOf(D, "errors"); }
    ;
    const outer = "const D = struct { errors: []const E };" ++ body;
    try check(&s, outer ++ "const E = struct { n: u8 };", 1680);
    testing.allocator.free(try s.compile(outer ++ "const E = struct { parent: D, n: u64 };", "start"));
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.UnsupportedSignature, s.begin(outer ++ "const E = 5;", "start"));
    const nested = "const D = struct { n: u8, errors: []E, const E = struct { x: @compileError(\"lazy\") }; };";
    try check(&s, nested ++ body, 2480);
    try testing.expectError(error.UnsupportedExpression, s.begin(nested ++
        \\fn read(d: *const D) u8 { return d.errors[0].x; }
        \\export fn start() u8 { var d: D = undefined; return read(&d); }
    , "start"));
    try check(&s, "const D = struct { errors: []@This() };" ++ body, 1680);
    try testing.expectError(error.UnsupportedSignature, s.begin("const D = struct { errors: D };" ++ body, "start"));
}

test "scalar replay reevaluates record queries without a direct layout read" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\const bytes = @sizeOf([2]R);
        \\const offset = @offsetOf(R, "last");
        \\export fn start() u64 { return bytes * 100 + offset; }
    ;
    inline for (.{ u16, u64 }, .{ "u16", "u64" }) |T, name| {
        const R = extern struct { first: T, last: u8 };
        try check(&s, "const R = extern struct { first: " ++ name ++ ", last: u8 };\n" ++ body, @sizeOf([2]R) * 100 + @offsetOf(R, "last"));
    }
}

test "file checks and replay follow nested extern layouts without runtime records" {
    const body =
        \\const Outer = extern struct { tag: u8, flags: Flags, pairs: [2]Pair, tail: [1]u32 };
        \\const Flags = packed struct(u32) { active: bool = false, pad: u31 = 0 };
        \\const Id = u32;
        \\fn assert(ok: bool) void { if (!ok) unreachable; }
        \\export fn start() u64 { return @sizeOf(Outer); }
        \\
    ;
    const small = body ++ "const Pair = extern struct { id: Id, value: u16 };\n";
    const large = body ++ "const Pair = extern struct { id: Id, value: u64 };\n";
    const guard = "comptime { assert(@sizeOf(Outer) == 28); }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try check(&s, small ++ guard, 28);
    try testing.expectError(error.ReachedUnreachable, s.begin(large ++ guard, "start"));
    try check(&s, large ++ "comptime { assert(@sizeOf(Outer) == 48); }", 48);
    testing.allocator.free(try s.compile(large, "start"));
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.ExpressionTooDeep, s.begin(body ++ "const Pair = extern struct { parent: Outer };", "start"));
}

test "scalar replay checks packed field widths and nested array stride" {
    const body =
        \\const Packet = extern struct { flags: Flags, data: [3]u8 };
        \\const bytes = @sizeOf([2]Packet);
        \\export fn start() u64 { return bytes; }
        \\
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try check(&s, body ++ "const Flags = packed struct(u16) { n: u16 };", 12);
    try check(&s, body ++ "const Flags = packed struct(u64) { n: u64 };", 32);
    try testing.expectError(error.TypeMismatch, s.begin(body ++ "const Flags = packed struct(u64) { n: u16 };", "start"));
}

test "layout queries bind generic types, aliases and unevaluated expressions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\inline fn shape(comptime T: type, x: T) usize {
        \\    const U = @TypeOf(x);
        \\    return @sizeOf([2][3]T) * 10000 + @alignOf(U) * 100 + @bitSizeOf(@TypeOf(x));
        \\}
        \\const stride = @sizeOf(Alias);
        \\export fn start() usize { return shape(bool, true) + shape(Alias, 1) + stride + @sizeOf(@TypeOf(other())); }
    ;
    inline for (.{ u16, u32 }, .{ "u16", "u32" }) |T, name| {
        const source = "const Alias = " ++ name ++ "; fn other() u64 { unreachable; }\n" ++ body;
        const expected = 60101 + @sizeOf([2][3]T) * 10000 + @alignOf(T) * 100 + @bitSizeOf(T) + @sizeOf(T) + 8;
        try check(&s, source, expected);
    }
}
