const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "widened unsigned product peers with a known signed modulus" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn reduce(x: u8, y: u8, comptime p: i8) u8 {
        \\    return @intCast((@as(u16, x) * @as(u16, y)) % p);
        \\}
        \\export fn start() u8 { return reduce(200, 7, 13); }
    , "start", 9);
    try testing.expectError(error.OutOfRange, s.begin(
        \\fn reduce(x: u16) u16 { return x % @as(i8, -13); }
        \\export fn start() u16 { return reduce(1400); }
    , "start"));
    try testing.expectError(error.UnsupportedMixedSign, s.begin(
        \\fn reduce(x: u16, p: i8) u16 { return x % p; }
        \\export fn start() u16 { return reduce(1400, 13); }
    , "start"));
}

test "bitwise operations preserve zero-bit integers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn combine(x: u0, y: u0) u8 { return ((x & y) | x) ^ y; }
        \\export fn start() u8 { return combine(0, 0); }
    , "start", 0);
}

test "root arithmetic replays both imports and recovers the last committed reader" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const root =
        \\pub const score = @import("left.zig").base * 3 + @import("right.zig").offset;
        \\export fn main() u8 { return score; }
    ;
    const steps = [_]struct { base: [:0]const u8, offset: u8, failure: ?anyerror = null, reused: usize = 0 }{
        .{ .base = "7", .offset = 5 },
        .{ .base = "7", .offset = 9 },
        .{ .base = "9", .offset = 3, .reused = 1 },
        .{ .base = "86", .offset = 3, .failure = error.Overflow },
        .{ .base = "1 / 0", .offset = 3, .failure = error.DivisionByZero },
        .{ .base = "true + 1", .offset = 3, .failure = error.TypeMismatch },
        .{ .base = "@import(\"root.zig\").score - 1", .offset = 3, .failure = error.ExpressionTooDeep },
        .{ .base = "9", .offset = 3, .reused = 1 },
        .{ .base = "10", .offset = 3 },
    };
    for (steps) |step| {
        var left: [96]u8 = undefined;
        var right: [64]u8 = undefined;
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "left.zig", .bytes = try std.mem.printSentinel(&left, "pub const base: u8 = {s};", .{step.base}, 0) },
            .{ .path = "right.zig", .bytes = try std.mem.printSentinel(&right, "pub const offset = {d};", .{step.offset}, 0) },
        };
        var fresh = Session.init(s.gpa);
        defer fresh.deinit();
        if (step.failure) |err| {
            try testing.expectError(err, s.beginFiles(&files, "main"));
            try testing.expectError(err, fresh.beginFiles(&files, "main"));
            try testing.expectEqualDeep(fresh.diagnostic.?, s.diagnostic.?);
            continue;
        }
        const image = try s.compileFiles(&files, "main");
        defer s.gpa.free(image);
        try testing.expectEqual(step.reused, s.committed.?.reused);
        try fresh.beginFiles(&files, "main");
        const base = try std.fmt.parseInt(u8, step.base, 10);
        try tests.checkScalarRevision(&fresh, image, base * 3 + step.offset, null);
    }
}

test "root arithmetic preserves the operand width before the final coercion" {
    const source =
        \\const start: u8 = 250;
        \\const delta: i8 = -7;
        \\const wrapped = start +% (2 * 5);
        \\const clipped = start +| 10;
        \\const result: u8 = (wrapped ^ (clipped & 15)) + (start % 7);
        \\const adjustment: u8 = 10 + delta / 3;
        \\export fn main() u8 { return result + adjustment; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(source, "main");
    defer s.gpa.free(image);
    var fresh = Session.init(s.gpa);
    defer fresh.deinit();
    try fresh.begin(source, "main");
    // 250 + 10 wraps to 4 or saturates at 255. 250 leaves 5 mod 7.
    try tests.checkScalarRevision(&fresh, image, (4 ^ 15) + 5 + 8, null);
}
