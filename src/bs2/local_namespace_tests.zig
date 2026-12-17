const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

fn build(s: *Session, source: [:0]const u8, filters: []const []const u8) ![]u8 {
    _ = try s.requestTests("root.zig", filters);
    try testing.expectEqual(null, try s.supply(source));
    try s.generate();
    return s.finish();
}

test "file comptime reaches named tests once and replay follows edits and filters" {
    const prefix =
        \\fn same() void {}
        \\test "same" {}
        \\test same {}
        \\const Cold = struct { test "same" { @compileError("cold"); } };
        \\const Box = struct { test "same" {
    ;
    const base = prefix ++ " return error.SkipZigTest; } };";
    const check = "\ncomptime { _ = Box; _ = Box; }";
    const reached = base ++ check;
    const shifted = "const pad = 1;\n" ++ reached;
    const names = [_][]const u8{ "root.test.same", "root.decltest.same", "root.Box.test.same" };
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, []const []const u8, []const []const u8, usize }{
        .{ reached, &.{}, &names, 0 },
        .{ prefix ++ "} };" ++ check, &.{}, &names, 2 },
        .{ reached, &.{}, &names, 2 },
        .{ shifted, &.{"Box"}, names[2..], 1 },
        .{ base, &.{"Box"}, &.{}, 0 },
        .{ reached, &.{"same"}, &names, 0 },
    }) |case| {
        const image = try build(&s, case[0], case[1]);
        defer gpa.free(image);
        const selected = s.committed.?.tests.?;
        try testing.expectEqual(case[2].len, selected.len);
        for (case[2], selected) |name, t| try testing.expectEqualStrings(name, t.name);
        try testing.expectEqual(case[3], s.committed.?.reused);
        var clean = Session.init(gpa);
        defer clean.deinit();
        const fresh = try build(&clean, case[0], case[1]);
        defer gpa.free(fresh);
        try testing.expectEqualSlices(u8, fresh, image);
    }
}

test "local helpers follow test demand, not filtered slots or absolute ZIR indices" {
    const source =
        \\test "first" {
        \\    const S = struct { fn run() !void {} fn cold() void { @compileError("unused"); } };
        \\    const Alias = S;
        \\    try Alias.run();
        \\    try S.run();
        \\}
        \\test "second" {
        \\    {
        \\        const S = struct { fn run() !void { return error.SkipZigTest; } };
        \\        try S.run();
        \\    }
        \\}
    ;
    const shifted = "fn pad() u8 { return 42; }\n" ++ source;
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, []const []const u8, []const u8, usize }{
        .{ source, &.{}, "\x00\x02", 0 },
        .{ source, &.{"second"}, "\x02", 2 },
        .{ shifted, &.{"second"}, "\x02", 2 },
        .{ shifted, &.{}, "\x00\x02", 2 },
    }) |case| {
        const image = try build(&s, case[0], case[1]);
        defer gpa.free(image);
        try testing.expectEqual(case[2].len * 2, s.committed.?.units.count());
        try testing.expectEqual(case[3], s.committed.?.reused);
        var clean = Session.init(gpa);
        defer clean.deinit();
        const fresh = try build(&clean, case[0], case[1]);
        defer gpa.free(fresh);
        try testing.expectEqualSlices(u8, fresh, image);
        if (tests.native) try tests.executeOutput(image, .{ .exited = 0 }, case[2]);
    }
}

test "trivial captures invalidate local helpers, aliases share only their owner" {
    const prefix = "export fn start() u8 { const n = ";
    const body =
        \\; const S = struct { fn run() u8 { return n; } };
        \\const T = struct { fn run() u8 { return 7; } };
        \\const Alias =
    ;
    const end = "; return S.run() + T.run() + Alias.run(); }";
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { [:0]const u8, u8 }{
        .{ prefix ++ "0" ++ body ++ " S" ++ end, 7 },
        .{ prefix ++ "1" ++ body ++ " S" ++ end, 9 },
        .{ prefix ++ "1" ++ body ++ " T" ++ end, 15 },
    }) |case| {
        const image = try s.compile(case[0], "start");
        defer gpa.free(image);
        try testing.expectEqual(3, s.committed.?.units.count());
        var clean = Session.init(gpa);
        defer clean.deinit();
        const fresh = try clean.compile(case[0], "start");
        defer gpa.free(fresh);
        try testing.expectEqualSlices(u8, fresh, image);
        if (tests.native) try tests.execute(image, .{ .exited = case[1] });
    }
}

test "unsupported closure slots and ambiguous helper references never bind globals" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.UnsupportedCapture, build(&s,
        \\test { const n = 42; const S = struct { fn run() u8 { return n; } }; _ = S.run(); }
    , &.{}));
    const caller =
        \\test { const S = struct { fn run() void { other(); } }; S.run(); }
    ;
    const global = "fn run() void { @compileError(\"wrong run\"); } fn other() void {}\n";
    gpa.free(try build(&s, global ++ caller, &.{}));
    try testing.expectError(error.TypeMismatch, build(&s, "fn other() !void {}\n" ++ caller, &.{}));
    gpa.free(try build(&s, global ++ caller, &.{}));
    try testing.expectEqual(3, s.committed.?.reused);
    try testing.expectError(error.Lowering, build(&s, global ++
        \\test { const S = struct { fn other() void {} fn run() void { other(); } }; S.run(); }
    , &.{}));
    try testing.expectEqualStrings("ambiguous reference", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.UnknownFunction, build(&s, global ++
        \\test { const S = struct { fn other() void {} }; S.run(); }
    , &.{}));
}
