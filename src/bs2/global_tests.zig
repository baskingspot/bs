const testing = @import("std").testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "comptime arguments and transitive callees cannot access runtime globals" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var n: u8 = 7;
        \\fn id(x: u8) u8 { return x; }
        \\fn read() u8 { return n; }
        \\fn write() void { n = 9; }
        \\fn nested() void { write(); }
        \\export fn start() u8 {
    ;
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "return comptime id(n); }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "return comptime read(); }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "comptime nested(); return n; }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "comptime { n += 1; } return n; }", "start"));
}

test "global edits relink initial bytes and recompile only users of a changed type" {
    const gpa = testing.allocator;
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn bump() void { count += 3; }
        \\fn read() usize { return count; }
        \\export fn main() usize {
        \\    const before = read();
        \\    bump();
        \\    bump();
        \\    return before + read();
        \\}
    ;
    for ([_]struct { [:0]const u8, usize, []const u8 }{
        .{ "var count: u8 = 0;" ++ body, 0, "" },
        .{ "var count: u8 = 17;" ++ body, 3, "\x11" },
        .{ "var count: u16 = 510;" ++ body, 1, "\xfe\x01" },
    }) |case| {
        const image = try s.compile(case[0], "main");
        defer gpa.free(image);
        try testing.expectEqual(case[1], s.committed.?.reused);
        const data = s.committed.?.data.values();
        try testing.expectEqual(1, data.len);
        if (case[2].len == 0) {
            try testing.expectEqual(.bss, data[0].kind);
            try testing.expectEqual(1, data[0].bss_size);
            if (tests.native) try tests.execute(image, .{ .exited = 6 });
        } else try testing.expectEqual(.data, data[0].kind);
        try testing.expectEqualSlices(u8, case[2], data[0].bytes);
        try tests.compareFresh(gpa, case[0], "main", image);
    }
    try testing.expectError(error.OutOfRange, s.compile("var count: u16 = 65536;" ++ body, "main"));
    try testing.expectError(error.NarrowingReturn, s.compile("var count: i16 = 510;" ++ body, "main"));
    gpa.free(try s.compile("var count: u16 = 3;" ++ body, "main"));
    try testing.expectEqual(3, s.committed.?.reused);
}

test "signed global stores in a loop and a callee share storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\var n: i16 = -12;
        \\fn inc() void { n = n + 1; }
        \\export fn main() u8 {
        \\    var i: u8 = 0;
        \\    while (i < 3) : (i += 1) { n += 3; }
        \\    inc();
        \\    if (n == -2) return 42;
        \\    return 0;
        \\}
    , "main");
    defer testing.allocator.free(image);
    try testing.expectEqualSlices(u8, "\xf4\xff", s.committed.?.data.values()[0].bytes);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}
