const std = @import("std");
const print = std.debug.print;
const testing = std.testing;

const Session = @import("Session.zig");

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
