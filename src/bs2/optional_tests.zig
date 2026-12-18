const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "nested orelse and catch stay lazy across payload and error edits" {
    const callers =
        \\export fn main() u8 { return @intCast(choose(0) + choose(1) + choose(2)); }
        \\fn choose(x: u8) u16 {
        \\    const n = pick(x) orelse (read(x) catch fallback(x));
        \\    return n + 1;
        \\}
        \\fn fallback(x: u8) u8 { if (x != 2) unreachable; return 37; }
    ;
    const pick = "fn pick(x: u8) ?u8 { return if (x == 0) 0 else null; }";
    const wide = "fn pick(x: u8) ?u16 { return if (x == 0) 11 else null; }";
    const read = "fn read(x: u8) !u8 { if (x == 0) unreachable; if (x == 2) return error.Bad; return 9; }";
    var s = Session.init(gpa);
    defer s.deinit();
    const edits = [_]struct { [:0]const u8, u8, usize }{
        .{ callers ++ pick ++ read, 49, 0 },
        .{ callers ++ wide ++ read, 60, 3 },
        .{ callers ++ wide ++ "fn read(x: u8) !u8 { if (x == 0) unreachable; return 9; }", 32, 4 },
        .{ callers ++ wide ++ "fn read(x: u8) !u16 { if (x == 0) unreachable; return 17; }", 48, 3 },
    };
    for (edits) |edit| {
        const image = try s.compile(edit[0], "main");
        defer gpa.free(image);
        try testing.expectEqual(edit[2], s.committed.?.reused);
        try tests.compareFresh(gpa, edit[0], "main", image);
        if (tests.native) try tests.execute(image, .{ .exited = edit[1] });
    }
    try testing.expectError(error.TypeMismatch, s.begin(callers ++ wide ++ "fn read(x: u8) u8 { return x; }", "main"));
}

// Zig 0.17.1 test/behavior/optional.zig: passing an optional integer as a parameter.
test "optional integer parameters preserve the payload at runtime and comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn entry() bool {
        \\    const x: i32 = 1234;
        \\    return foo(x);
        \\}
        \\fn foo(x: ?i32) bool { return x.? == 1234; }
        \\export fn start() u8 {
        \\    const ok = comptime entry();
        \\    if (!ok) @compileError("missing payload");
        \\    return if (entry()) 1 else 0;
        \\}
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    while (try s.next(a)) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:foo")) continue;
        const scratch = try a.alloc(u64, job.input.values.len);
        try testing.expectEqual(1, try job.input.execute(&.{1234 << 8}, &.{}, scratch, 6));
        try testing.expectEqual(0, try job.input.execute(&.{0}, &.{}, scratch, 6));
        try testing.expectError(error.ReachedUnreachable, job.input.execute(&.{1}, &.{}, scratch, 3));
        return;
    }
    return error.MissingFunction;
}

test "orelse evaluates its input once and calls the fallback only for null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn run(ok: bool, x: u8) u8 { return pick(ok, x) orelse fallback(); }
        \\export fn start() u8 { return run(true, 0); }
        \\fn pick(ok: bool, x: u8) ?u8 { return if (ok) x else null; }
        \\fn fallback() u8 { return 93; }
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const caller = (try s.next(a)).?.input;
    _ = try s.next(a); // start
    const pick = (try s.next(a)).?.input;
    const scratch = try a.alloc(u64, @max(caller.values.len, pick.values.len));
    const run = try caller.prepareReplay();
    const make = try pick.prepareReplay();
    for (0..256) |x| {
        const present = try make.execute(&.{ 1, x }, &.{}, scratch, 4);
        try testing.expectEqual(x, try run.execute(&.{ 1, x }, &.{.{ .arguments = &.{ 1, x }, .result = present }}, scratch, 4));
        const absent = try make.execute(&.{ 0, x }, &.{}, scratch, 4);
        try testing.expectEqual(93, try run.execute(&.{ 0, x }, &.{
            .{ .arguments = &.{ 0, x }, .result = absent },
            .{ .arguments = &.{}, .result = 93 },
        }, scratch, 4));
    }
}

test "comptime optional arguments distinguish null from zero and reject a reached null unwrap" {
    const helpers =
        \\fn unwrap(x: ?u8) u8 { return x.?; }
        \\fn get(x: ?u8) u8 { return x orelse @compileError("absent"); }
        \\fn check(x: ?u8) bool { return x == null; }
        \\fn defaultValue() !u8 { return 42; }
        \\fn nested(x: ?u8) u8 { return x orelse (defaultValue() catch unreachable); }
        \\fn signed() i32 {
        \\    const n: ?i32 = -2147483648;
        \\    return n orelse unreachable;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    gpa.free(try s.compile(helpers ++
        \\export fn start() u8 {
        \\    const a = comptime check(null);
        \\    const b = comptime check(0);
        \\    const n = comptime signed();
        \\    const c = comptime nested(null);
        \\    if (!a or b or n != -2147483648 or c != 42) @compileError("bad tag");
        \\    return comptime get(255);
        \\}
    , "start"));
    try testing.expectError(error.ComptimeError, s.begin(helpers ++ "export fn start() u8 { return comptime get(null); }", "start"));
    try testing.expectEqualStrings("absent", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.ComptimeError, s.begin(helpers ++ "export fn start() u8 { return comptime unwrap(null); }", "start"));
    try testing.expectEqualStrings("unable to unwrap null", s.diagnostic.?.reason.lowering);
}

test "optional captures evaluate the input once and run only the selected arm" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(
        \\var calls: u8 = 0;
        \\fn pick(ok: bool) ?u8 { calls += 1; return if (ok) 7 else null; }
        \\fn miss() u8 { calls += 10; return 31; }
        \\fn hit(v: u8) u8 { calls += 20; return v + v; }
        \\fn choose(ok: bool) u8 {
        \\    if (pick(ok)) |v| { return hit(v); } else { const v = miss(); return v; }
        \\}
        \\fn select(ok: bool) u8 { return if (pick(ok)) |v| hit(v) else miss(); }
        \\export fn start() u8 {
        \\    if (choose(true) != 14 or calls != 21) unreachable;
        \\    if (choose(false) != 31 or calls != 32) unreachable;
        \\    if (select(false) != 31 or calls != 43) unreachable;
        \\    if (select(true) != 14) unreachable;
        \\    return calls;
        \\}
    , "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 64 });
}

test "comptime optional captures prune the other arm and respect outer bindings" {
    var s = Session.init(gpa);
    defer s.deinit();
    gpa.free(try s.compile(
        \\fn keep(x: ?u8) u8 { if (x) |v| return v else @compileError("absent"); }
        \\fn miss(x: ?u8) u8 { if (x) |v| { _ = v; @compileError("present"); } else return 19; }
        \\export fn start() u8 {
        \\    const a = comptime keep(0);
        \\    const b = comptime miss(null);
        \\    if (a != 0 or b != 19) @compileError("wrong arm");
        \\    return b;
        \\}
    , "start"));
    try testing.expectError(error.Lowering, s.begin(
        \\fn bad(v: ?u8) u8 { if (v) |v| return v else return 9; }
        \\export fn start() u8 { return bad(null); }
    , "start"));
    try testing.expectEqualStrings("capture 'v' shadows function parameter from outer scope", s.diagnostic.?.reason.lowering);
}
