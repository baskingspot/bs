const std = @import("std");
const testing = std.testing;

const ir = @import("ir");
const memory = @import("memory");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "vector loads snapshot before aliasing calls and subsequent writes" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\const V = @Vector(16, u8);
        \\fn mutate(a: []u8) usize { a[1] = 0; return 1; }
        \\fn check(a: []u8) u8 {
        \\    const before: V = a[1..17].*;
        \\    const after = @as(V, a[mutate(a)..][0..16].*);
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
            .reduce_eq_u8x16 => reductions += 1,
            .snapshot_u8x16 => snapshots += 1,
            .load => return error.ScalarizedVector,
            else => {},
        };
        try testing.expectEqual(1, reductions);
        try testing.expectEqual(2, snapshots);
        for (starts) |a| for (starts) |b| {
            var cells: [96]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const calls = [_]ir.Call{
                .{ .arguments = &.{1}, .result = a },
                .{ .arguments = &.{2}, .result = b },
            };
            const result = f.executeMemory(&.{}, if (a > 2) calls[0..1] else &calls, scratch, 16, &mem, &.{});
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
    try testing.expectError(error.UnsupportedVectorValue, s.begin(prefix ++ "@Vector(16, i8) = a[0..16].*" ++ suffix, "main"));
}
