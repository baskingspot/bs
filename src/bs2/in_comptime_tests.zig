const std = @import("std");
const testing = std.testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "a decisive right operand skips dead inline loops but still charges the left call" {
    const prefix =
        \\fn gate() bool { return false; }
        \\fn check() u8 {
        \\    if (gate() and !@inComptime()) {
        \\        inline for (0..1001) |_| {}
        \\    }
        \\    if (gate() or @inComptime()) return 42 else {
        \\        inline for (0..1001) |_| {}
        \\        return 0;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const n = comptime check();
        \\    inline for (0..
    ;
    const suffix = ") |_| {} return n; }";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, prefix ++ "997" ++ suffix, "start", 42);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ "998" ++ suffix, "start"));
}

test "known statement arms keep writes and calls only on the selected path" {
    const source =
        \\fn cold() void { @compileError("unused"); }
        \\fn check(n: u8) void { if (n != 12) unreachable; }
        \\fn score() u8 {
        \\    var n: u8 = 2;
        \\    if (@inComptime()) {
        \\        n += 3;
        \\        n *= 4;
        \\    } else if (false) cold() else if (true) {
        \\        n += 10;
        \\        if (true) check(n) else cold();
        \\    }
        \\    return n;
        \\}
        \\test {
        \\    comptime {
        \\        var n: u8 = 7;
        \\        if (false) cold() else if (true) {
        \\            n += 2;
        \\            n *= 3;
        \\        }
        \\        if (n != 27) @compileError("lost writes");
        \\    }
        \\    if (@inComptime()) { cold(); } else {
        \\        const folded = comptime score();
        \\        if (folded == 20) {} else @compileError("wrong score");
        \\        if (score() != 12) return error.Bad;
        \\    }
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(source));
    try s.generate();
    const image = try s.finish();
    defer testing.allocator.free(image);
    try testing.expectEqual(3, s.committed.?.units.count());
    if (tests.native) try tests.executeOutput(image, .{ .exited = 0 }, "\x00");
}

test "@inComptime distinguishes a transitive call from the same runtime function" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn mode() bool { return @inComptime(); }
        \\fn nested() bool { return mode(); }
        \\fn only() u8 {
        \\    if (!@inComptime()) unreachable;
        \\    if (!@inComptime()) @compileError("runtime only");
        \\    return if (@inComptime() or @compileError("dead")) 40 else unreachable;
        \\}
        \\export fn answer() u8 {
        \\    const flag = @inComptime();
        \\    const folded = comptime nested();
        \\    if (flag != @inComptime() or !folded) return 0;
        \\    if (@inComptime() and @compileError("dead")) unreachable;
        \\    const n = comptime only();
        \\    if (@inComptime()) @compileError("comptime only");
        \\    return if (mode()) 1 else n + 2;
        \\}
    , "answer");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var scratch: [32]u64 = undefined;
    const first = (try s.next(arena.allocator())).?;
    const second = (try s.next(arena.allocator())).?;
    const answer, const mode = if (first.ticket.index == 0) .{ first, second } else .{ second, first };
    const flag = try mode.input.execute(&.{}, &.{}, &scratch, 1);
    try testing.expectEqual(0, flag);
    try testing.expectEqual(42, try answer.input.execute(&.{}, &.{.{ .arguments = &.{}, .result = flag }}, &scratch, 2));
    try testing.expectEqual(2, s.state.building.units.count());
}

test "@inComptime selects unreachable only in the executing arm" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.ReachedUnreachable, s.begin(
        \\fn fail() u8 { return if (@inComptime()) unreachable else 7; }
        \\export fn answer() u8 { return comptime fail(); }
    , "answer"));
    try testing.expectError(error.Lowering, s.begin(
        \\export fn answer() bool { return comptime @inComptime(); }
    , "answer"));

    try s.begin(
        \\export fn answer(x: u8) u8 {
        \\    return if (@inComptime() or x == 0) 7 else unreachable;
        \\}
        \\export fn start() u8 { return answer(0); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    var scratch: [8]u64 = undefined;
    try testing.expectEqual(7, try job.input.execute(&.{0}, &.{}, &scratch, 2));
    try testing.expectError(error.ReachedUnreachable, job.input.execute(&.{1}, &.{}, &scratch, 2));
}
