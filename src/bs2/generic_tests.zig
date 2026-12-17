const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "generic instances follow demand, signatures and body edits" {
    const id = "fn id(comptime T: type, x: T) T { return x; }\n";
    const inc = "fn id(comptime T: type, x: T) T { return x + 1; }\n";
    const wide = "fn id(comptime T: type, x: T) u32 { return x + 1; }\n";
    const both = "export fn start() u32 { return id(u8, 3) + id(u16, 530) - 500 + id(u8, 9); }";
    const one = "export fn start() u32 { return id(u16, 530) - 500; }";
    const pad = "fn cold(comptime T: type) T { @compileError(\"cold\"); }\n";
    var session = Session.init(gpa);
    defer session.deinit();
    for ([_]struct { [:0]const u8, u8, usize, usize }{
        .{ id ++ both, 42, 3, 0 },
        .{ pad ++ id ++ both, 42, 3, 3 },
        .{ inc ++ both, 45, 3, 1 },
        .{ wide ++ both, 45, 3, 0 },
        .{ wide ++ one, 31, 2, 1 },
        .{ wide ++ both, 45, 3, 1 },
    }) |case| {
        const image = try session.compile(case[0], "start");
        defer gpa.free(image);
        try testing.expectEqual(case[2], session.committed.?.units.count());
        try testing.expectEqual(case[3], session.committed.?.reused);
        var clean = Session.init(gpa);
        defer clean.deinit();
        const fresh = try clean.compile(case[0], "start");
        defer gpa.free(fresh);
        try testing.expectEqualSlices(u8, fresh, image);
        if (tests.native) try tests.execute(image, .{ .exited = case[1] });
    }
}

test "typed anytype emits each nested call once in argument order" {
    const source =
        \\fn first() i16 { return -11; }
        \\fn second() i16 { return 4; }
        \\fn sub(x: anytype, y: @TypeOf(x)) @TypeOf(y) { return y - x; }
        \\export fn start() i16 { return sub(first(), second()); }
    ;
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(source, "start");
    defer gpa.free(image);
    const calls = session.committed.?.units.get("start").?.relocations;
    try testing.expectEqual(3, calls.len);
    try testing.expectEqualStrings("root.zig:first", calls[0].target);
    try testing.expectEqualStrings("root.zig:second", calls[1].target);
    if (tests.native) try tests.execute(image, .{ .exited = 15 });
}

test "generic helpers preserve void calls and propagate the first error" {
    var session = Session.init(gpa);
    defer session.deinit();
    _ = try session.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try session.supply(
        \\fn require(comptime T: type, x: T, y: T) !void {
        \\    if (x != y) return error.Mismatch;
        \\}
        \\fn consume(x: anytype) void { _ = x; }
        \\test "pass" { consume(@as(u16, 300)); try require(u16, 300, 300); }
        \\test "fail" { try require(bool, true, false); return error.SkipZigTest; }
    ));
    try session.generate();
    const image = try session.finish();
    defer gpa.free(image);
    try testing.expectEqual(5, session.committed.?.units.count());
    if (tests.native) try tests.executeOutput(image, .{ .exited = 1 }, "\x00\x01");
}

test "forwarded type arguments and unsupported generic work" {
    const id = "fn id(comptime T: type, x: T) T { return x; }\n";
    const wrap = "fn wrap(comptime T: type, x: T) T { return id(T, x) + @as(T, 2); }\n";
    const caller = "export fn start() u16 { return wrap(u16, 530) - 500; }";
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(id ++ wrap ++ caller, "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 32 });
    try testing.expectError(error.UnsupportedSignature, session.compile("fn id(comptime _: type, x: anytype) @TypeOf(x + 1) { return x; }\n" ++ wrap ++ caller, "start"));
    try testing.expectError(error.UnsupportedSignature, session.compile(id ++
        "export fn start() u8 { return id(blk: { @compileLog(\"stop\"); break :blk u8; }, 1); }", "start"));
    try testing.expectError(error.UnsupportedSignature, session.compile("fn f(x: anytype) @TypeOf(x) { return x; } export fn start() u8 { return f(3); }", "start"));
    try testing.expectError(error.ArgumentOutOfRange, session.compile(id ++
        "export fn start() u8 { return id(u8, 256); }", "start"));
}
