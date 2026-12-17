const testing = @import("std").testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "indexed for carries only conditional updates through skipped iterations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn sum(xs: []const u8) usize {
        \\    var total: usize = 0;
        \\    for (xs, 0..) |x, i| {
        \\        if (x != 0) total += i + 1;
        \\    }
        \\    return total;
        \\}
        \\export fn main() u8 {
        \\    const a = [_]u8{ 0, 7, 0, 2, 0 };
        \\    return @intCast(sum(&a));
        \\}
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 6 });
}

test "while joins feed subsequent assignments and return guards without evaluating skipped divisions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn score(n: u8) u8 {
        \\    var total: u8 = 1;
        \\    if (n > 0) total = 5;
        \\    var i: u8 = 0;
        \\    while (i < n) : (i += 1) {
        \\        if (i != 0) total += 12 / i;
        \\        if (total == 17) { total = 20; }
        \\        if (i == 2) return total;
        \\    }
        \\    return total;
        \\}
        \\export fn main() u8 { return score(0) + score(2) + score(5); }
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 47 });
}
