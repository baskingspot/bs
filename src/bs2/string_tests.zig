const std = @import("std");
const Io = std.Io;
const testing = std.testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "string bytes match every hex escape, embedded zero and UTF-8 before codegen" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var buf: [1200]u8 = undefined;
    var out = Io.Writer.fixed(&buf);
    try out.writeAll("export fn main() usize { return \"");
    var expected: [256]u8 = undefined;
    for (&expected, 0..) |*byte, i| {
        byte.* = @intCast(i);
        try out.print("\\x{x:0>2}", .{i});
    }
    try out.writeAll("\\n\\u{1f600}\\x00\".len; }\x00");
    try s.begin(buf[0 .. out.end - 1 :0], "main");
    const data = s.state.building.data.values();
    try testing.expectEqual(1, data.len);
    try testing.expectEqualSlices(u8, &expected, data[0].bytes[0..256]);
    try testing.expectEqualSlices(u8, "\n😀\x00\x00", data[0].bytes[256..]);
}

test "string bindings replay across new files and recheck named lengths" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\fn sum(xs: []const u8) usize {
        \\    var total: usize = xs.len;
        \\    for (xs) |x| total += x;
        \\    return total;
        \\}
        \\export fn main() usize {
        \\    const local = "\x01\x00\n";
        \\    const alias = word;
        \\    var n: usize = local.len;
        \\    for (local) |c| n += c;
        \\    return n + sum(alias) + sum("A") + sum("") + local[1..][2] + ""[0];
        \\}
    ;
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ "const word = \"B\";" ++ body, 147, 0 },
        .{ "const word = \"\\x43\";" ++ body, 148, 2 },
        .{ "const word = \"D\";" ++ body, 149, 2 },
        .{ "const word = \"DE\";" ++ body, 219, 1 },
    }) |case| {
        const image = try s.compile(case[0], "main");
        defer testing.allocator.free(image);
        try testing.expectEqual(case[2], s.committed.?.reused);
        if (tests.native) try tests.execute(image, .{ .exited = case[1] });
    }
}

test "string iteration omits the sentinel and explicit bounds can include it" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\const text = "abc";
        \\fn pick(xs: []const u8) u8 { return xs[1]; }
        \\export fn main() usize {
        \\    var n: usize = text.len;
        \\    for ("\x01\x00\x02") |c| n += c + 1;
        \\    return n + pick(text) + text[2..4].len + text[2..4][1] + text[1..3][2] + "!"[0];
        \\}
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 142 });
}

test "string sentinel is accessible only until coercion to a plain slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.IndexOutOfBounds, s.compile("export fn main() u8 { return \"x\"[2]; }", "main"));
    try testing.expectError(error.IndexOutOfBounds, s.compile("export fn main() u8 { return \"xy\"[0..1][1]; }", "main"));
    try testing.expectError(error.TypeMismatch, s.compile("fn f(x: []const u16) usize { return x.len; } export fn main() usize { return f(\"x\"); }", "main"));
    const image = try s.compile(
        \\fn at(xs: []const u8, i: usize) u8 { return xs[i]; }
        \\export fn main() u8 { return at("x", 1); }
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .signal = .ILL });
}
