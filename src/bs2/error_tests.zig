const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;

const ir = @import("ir");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

fn compile(s: *Session, source: [:0]const u8) ![]u8 {
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(source));
    try s.generate();
    return s.finish();
}

test "statement blocks share outer writes, isolate sibling locals and propagate exits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try compile(&s,
        \\fn expect(ok: bool) !void { if (!ok) return error.Bad; }
        \\fn value(early: bool) u8 {
        \\    var n: u8 = 2;
        \\    { var x: u8 = 3; _ = &x; n = n + x; }
        \\    {}
        \\    { var x: u8 = 7; _ = &x; { if (early) return n; n = n * x; } }
        \\    { return n; }
        \\}
        \\test "order" {
        \\    { var x: u8 = value(true); _ = &x; try expect(x == 5); }
        \\    { var x: u8 = value(false); _ = &x; try expect(x == 35); }
        \\}
        \\test "first error" { { { try expect(false); } } return error.SkipZigTest; }
        \\test "nested return" { { { return error.SkipZigTest; } } }
    );
    defer gpa.free(image);
    try testing.expectEqual(5, s.committed.?.units.count());
    if (tests.native) try tests.executeOutput(image, .{ .exited = 1 }, "\x00\x01\x02");
}

test "nested discarded calls run once in order up to the taken return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn run(n: u8) u8 {
        \\    { const x = read(9); { if (n == 0) return x; } }
        \\    { _ = read(4); }
        \\    return read(n);
        \\}
        \\fn read(x: u8) u8 { return x; }
        \\export fn start() u8 { return run(7); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    const calls = [_]ir.Call{
        .{ .arguments = &.{9}, .result = 21 },
        .{ .arguments = &.{4}, .result = 22 },
        .{ .arguments = &.{7}, .result = 23 },
    };
    try testing.expectEqual(21, try job.input.execute(&.{0}, calls[0..1], scratch, 2));
    try testing.expectEqual(23, try job.input.execute(&.{7}, &calls, scratch, 2));
}

test "terminating guards execute only the first matching sequence of calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(
        \\fn record(x: u8) void { _ = x; }
        \\fn check(x: u8) !void {
        \\    if (x < 80) { record(x); return error.Bad; }
        \\    record(90);
        \\    if (x != 100) { record(91); record(x); return error.SkipZigTest; }
        \\    record(92);
        \\}
        \\test "check" { try check(100); }
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:check")) continue;
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        for (0..256) |x| {
            const status: u8, const trace: []const u64 = switch (x) {
                0...79 => .{ 1, &.{x} },
                100 => .{ 0, &.{ 90, 92 } },
                else => .{ 2, &.{ 90, 91, x } },
            };
            var calls: [3]ir.Call = undefined;
            for (trace, 0..) |_, i| calls[i] = .{ .arguments = trace[i..][0..1], .result = 0 };
            try testing.expectEqual(status, try job.input.execute(&.{x}, calls[0..trace.len], scratch, 3));
        }
        return;
    }
    return error.MissingCheck;
}

test "a terminating guard keeps its writes off the fallthrough path" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn choose(x: u8) u8 {
        \\    var n: u8 = 7;
        \\    if (x < 20) { const delta = x + 1; n += delta; return n; }
        \\    return n;
        \\}
        \\export fn start() u8 { return choose(9); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    for (0..256) |x| {
        const expected = if (x < 20) x + 8 else 7;
        try testing.expectEqual(expected, try job.input.execute(&.{x}, &.{}, scratch, 2));
    }
}

test "statement blocks reject unsupported effects" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.UnsupportedBody, s.compile("export fn start() u8 { { defer unreachable; } return 1; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.compile("export fn start() u8 { done: { break :done; } return 1; }", "start"));
}

test "nested try propagates the first error and reuses callers after a body edit" {
    var s = Session.init(gpa);
    defer s.deinit();
    const callers =
        \\fn check(ok: bool) !void { try expect(ok); try empty(); }
        \\fn empty() !void {}
        \\fn early(ok: bool) !void { if (ok) return; return error.SkipZigTest; }
        \\test "success" { try check(true); try early(true); }
        \\test "guard" { try check(false); return error.SkipZigTest; }
        \\test "skip" { try early(false); try check(false); }
    ;
    const edits = [_]struct { [:0]const u8, []const u8, u8 }{
        .{ "fn expect(ok: bool) !void { if (!ok) return error.TestUnexpectedResult; }", "\x00\x01\x02", 1 },
        .{ "fn expect(ok: bool) !void { if (!ok) return error.SkipZigTest; }", "\x00\x02\x02", 0 },
    };
    for (edits, 0..) |edit, i| {
        const source = try gpa.printSentinel("{s}\n{s}", .{ edit[0], callers }, 0);
        defer gpa.free(source);
        const image = try compile(&s, source);
        defer gpa.free(image);
        if (i != 0) {
            try testing.expectEqual(6, s.committed.?.reused);
            var fresh = Session.init(gpa);
            defer fresh.deinit();
            const clean = try compile(&fresh, source);
            defer gpa.free(clean);
            try testing.expectEqualSlices(u8, clean, image);
        }
        if (tests.native) try tests.executeOutput(image, .{ .exited = edit[2] }, edit[1]);
    }
    try testing.expectError(error.TypeMismatch, compile(&s, "fn expect(ok: bool) u8 { return if (ok) 0 else 1; }" ++ callers));
}
