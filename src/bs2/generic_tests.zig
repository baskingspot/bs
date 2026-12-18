const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "forward slices and a wide literal through inline tuple expansion across format edits" {
    const body =
        \\export fn start() u8 { return read(u8, fmt, "*9", 3); }
        \\fn read(comptime T: type, comptime pattern: []const u8, xs: []const T, n: T) T {
        \\    return pick(T, pattern, xs, .{ n, wide(18446744073709551615) }, n);
        \\}
        \\fn wide(x: anytype) @TypeOf(x) { return x; }
        \\fn first(comptime pattern: []const u8) comptime_int { return pattern[0]; }
        \\inline fn pick(comptime T: type, comptime pattern: []const u8, xs: []const T, args: anytype, bias: T) T {
        \\    if (args[1] != 18446744073709551615) return 0;
        \\    const key = first(pattern);
        \\    if (key == 'L') return xs[0] + args[0];
        \\    if (key == 'R') return xs[1] - bias;
        \\    @compileError("invalid pattern");
        \\}
    ;
    var session = Session.init(gpa);
    defer session.deinit();
    const left = "const fmt = \"L\";\n" ++ body;
    const right = "const fmt = \"R\";\n" ++ body;
    for ([_]struct { [:0]const u8, u8 }{ .{ left, 45 }, .{ right, 54 } }) |case| {
        const image = try session.compile(case[0], "start");
        defer gpa.free(image);
        try testing.expectEqual(2, session.committed.?.units.count());
        if (tests.native) try tests.execute(image, .{ .exited = case[1] });
    }
    try testing.expectError(error.ComptimeError, session.compile("const fmt = \"X\";\n" ++ body, "start"));
    const recovered = try session.compile(right, "start");
    defer gpa.free(recovered);
    if (tests.native) try tests.execute(recovered, .{ .exited = 54 });
}

test "comptime byte slices specialize by content across named edits and replay" {
    const body =
        \\fn read(comptime fmt: []const u8) usize { return if (fmt[0] == 0) fmt.len + fmt[1] else @compileError("bad prefix"); }
        \\fn wrap(comptime fmt: []const u8) usize { return read(fmt); }
        \\export fn start() usize { return wrap("\x00A") + wrap(word); }
    ;
    var session = Session.init(gpa);
    defer session.deinit();
    for ([_]struct { [:0]const u8, usize, usize }{
        .{ "const word = \"\\x00B\";\n" ++ body, 5, 0 },
        .{ "const word = \"\\x00A\";\n" ++ body, 3, 2 },
        .{ "const word = \"\\x00\\x41\";\n" ++ body, 3, 3 },
        .{ "const word = \"\\x00C\";\n" ++ body, 5, 2 },
    }) |case| {
        const image = try session.compile(case[0], "start");
        defer gpa.free(image);
        try testing.expectEqual(case[1], session.committed.?.units.count());
        try testing.expectEqual(case[2], session.committed.?.reused);
        var clean = Session.init(gpa);
        defer clean.deinit();
        const fresh = try clean.compile(case[0], "start");
        defer gpa.free(fresh);
        try testing.expectEqualSlices(u8, fresh, image);
    }
}

test "inline tuples evaluate all elements once in argument order" {
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(
        \\fn first() u8 { return 2; }
        \\fn unused() u8 { return 9; }
        \\fn last() u8 { return 4; }
        \\fn after() u8 { return 1; }
        \\inline fn read(xs: anytype, n: u8) u8 {
        \\    if (xs.len != 4) return 99;
        \\    if (xs[1]) return xs[3] * 10 + xs[0] + xs[0] + n;
        \\    return 88;
        \\}
        \\export fn start() u8 { return read(.{ first(), true, unused(), last() }, after()); }
    , "start");
    defer gpa.free(image);
    const calls = session.committed.?.units.get("start").?.relocations;
    try testing.expectEqual(4, calls.len);
    for (calls, [_][]const u8{ "root.zig:first", "root.zig:unused", "root.zig:last", "root.zig:after" }) |call, expected| {
        try testing.expectEqualStrings(expected, call.target);
    }
    if (tests.native) try tests.execute(image, .{ .exited = 45 });
}

test "inline tuples preserve scalar types and static indices across forwarding" {
    var session = Session.init(gpa);
    defer session.deinit();
    _ = try session.request("root.zig", null);
    try testing.expectEqual(null, try session.supply(
        \\inline fn equal(xs: anytype) bool { return xs[0] == xs[xs.len - 1]; }
        \\inline fn check(expected: anytype, actual: anytype) u8 {
        \\    const pair = .{ expected, actual };
        \\    return if (equal(pair)) 42 else 8;
        \\}
        \\export fn start(x: u16) u8 { return check(300, x); }
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try session.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    try testing.expectEqual(42, try job.input.execute(&.{300}, &.{}, scratch, 16));
    try testing.expectEqual(8, try job.input.execute(&.{44}, &.{}, scratch, 16));
}

test "private tuples forward runtime slots and specialize by shape, type and literal" {
    const body =
        \\fn pick(a: i32, xs: anytype, b: i32) i32 {
        \\    if (xs.len == 3) return a - b + xs[0] + xs[1] + 3;
        \\    return a - b + xs[0] + xs[1] + 2;
        \\}
        \\fn pass(xs: anytype) i32 { return pick(20, xs, 3); }
        \\export fn start() i32 { return pass(.{
    ;
    const a = body ++ "@as(i16, -4), 6 }); }";
    const b = body ++ "@as(i16, -2), 6 }); }";
    try checkRevisions(&.{
        .{ a, 21, 3, 0 },
        .{ b, 23, 3, 2 },
        .{ b, 23, 3, 3 },
        .{ body ++ "@as(i16, -2), 9 }); }", 26, 3, 0 },
        .{ body ++ "@as(i32, -2), 9 }); }", 26, 3, 0 },
        .{ body ++ "@as(i32, -2), 9, true }); }", 27, 3, 0 },
    });
}

test "comptime forwarding binds tuple words after all parameters" {
    try checkRevisions(&.{.{
        \\fn pick(xs: anytype, n: u8) u8 {
        \\    if (xs[0]) return xs[1] + xs[2] + n;
        \\    @compileError("bad flag");
        \\}
        \\fn pass(xs: anytype) u8 { return pick(xs, 3); }
        \\export fn start() u8 { return comptime pass(.{ true, 4, @as(u8, 35) }); }
        ,
        42,
        1,
        0,
    }});
}

test "tuple boundaries distinguish instances with identical flattened fields" {
    const body = "fn count(x: anytype, y: anytype) usize { return 10 * x.len + y.len; }\n";
    try checkRevisions(&.{
        .{ body ++ "export fn start() usize { return count(.{}, .{ 4, 5 }); }", 2, 2, 0 },
        .{ body ++ "export fn start() usize { return count(.{4}, .{5}); }", 11, 2, 0 },
        .{ body ++ "export fn start() usize { return count(.{ 4, 5 }, .{}); }", 20, 2, 0 },
    });
}

test "private tuple slots include adjacent parameters and evaluate unused fields once" {
    const prefix =
        \\fn first() u8 { return 2; }
        \\fn unused() u8 { return 9; }
        \\fn last() u8 { return 4; }
        \\fn after() u8 { return 1; }
        \\fn read(xs: anytype, n: u8) u8 { return xs[15] * 10 + xs[0] + xs[0] + n; }
        \\fn run(x: u8) u8 { return read(.{ first(), 3, unused(), x, x, x, x, x, x, x, x, x, x, x, x, last(),
    ;
    const suffix = " }, after()); } export fn start() u8 { return run(7); }";
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(prefix ++ suffix, "start");
    defer gpa.free(image);
    const calls = session.committed.?.units.get("root.zig:run").?.relocations;
    try testing.expectEqual(5, calls.len);
    for (calls[0..4], [_][]const u8{ "root.zig:first", "root.zig:unused", "root.zig:last", "root.zig:after" }) |call, expected| {
        try testing.expectEqualStrings(expected, call.target);
    }
    if (tests.native) try tests.execute(image, .{ .exited = 45 });
    try testing.expectError(error.UnsupportedSignature, session.compile(prefix ++ "x" ++ suffix, "start"));
    try testing.expectError(error.UnsupportedSignature, session.compile(prefix ++ "x, x" ++ suffix, "start"));
}

test "tuple reads require static in-range indices" {
    var session = Session.init(gpa);
    defer session.deinit();
    const body = "fn pick(xs: anytype, i: usize) u8 { return xs[i]; }";
    const call = "fn index() usize { return 1; } export fn start() u8 { return pick(.{ 7, 9 }, index()); }";
    try testing.expectError(error.RuntimeArgument, session.compile("inline " ++ body ++ call, "start"));
    try testing.expectError(error.RuntimeArgument, session.compile(body ++ call, "start"));
    try testing.expectError(error.IndexOutOfBounds, session.compile("inline " ++ body ++ "export fn start() u8 { return pick(.{ 7, 9 }, 2); }", "start"));
}

test "inline calls rejoin the caller and follow body and convention edits" {
    const body = "fn f(x: u8) u8 { if (x == 0) return 7; return if (x == 1) 8 else x; }\n";
    const calls = "fn run(x: u8) u8 { return f(x) + f(x + 1); } export fn start() u8 { return run(0) + run(1); }";
    try checkRevisions(&.{
        .{ body ++ calls, 25, 3, 0 },
        .{ "inline " ++ body ++ calls, 25, 2, 1 },
        .{ "inline fn f(x: u8) u8 { return x + 3; }\n" ++ calls, 16, 2, 1 },
        .{ body ++ calls, 25, 3, 1 },
    });
}

test "inline returns in a guarded block rejoin before the outer false edge" {
    var session = Session.init(gpa);
    defer session.deinit();
    _ = try session.request("root.zig", null);
    try testing.expectEqual(null, try session.supply(
        \\inline fn examine(x: u8) u8 {
        \\    if (x == 7) return 1;
        \\    if (x < 12) {
        \\        if (x < 5) return 3;
        \\        if (x == 9) return 8;
        \\        return 11;
        \\    }
        \\    return 17;
        \\}
        \\export fn twice(x: u8) u8 { return examine(x) * 2; }
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try session.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    for (0..256) |x| {
        const expected: u8 = switch (x) {
            0...4 => 6,
            7 => 2,
            9 => 16,
            5, 6, 8, 10, 11 => 22,
            else => 34,
        };
        try testing.expectEqual(expected, try job.input.execute(&.{x}, &.{}, scratch, 16));
    }
}

test "imported inline bodies bind arguments once and resolve helpers in their own file" {
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compileFiles(&.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn source() u8 { return 17; }
        \\fn add(x: u8) u8 { return x + 1; }
        \\export fn start() u8 { return add(lib.twice(u8, source(), 7)); }
        },
        .{ .path = "lib.zig", .bytes =
        \\fn add(x: u8, y: u8) u8 { return x + y; }
        \\pub inline fn twice(comptime T: type, x: T, comptime n: T) T { return add(x + x, n); }
        },
    }, "start");
    defer gpa.free(image);
    const calls = session.committed.?.units.get("start").?.relocations;
    try testing.expectEqual(3, calls.len);
    try testing.expectEqualStrings("root.zig:source", calls[0].target);
    try testing.expectEqualStrings("lib.zig:add", calls[1].target);
    try testing.expectEqualStrings("root.zig:add", calls[2].target);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "inline parameters retain call-site constants" {
    try checkRevisions(&.{.{
        \\inline fn choose(x: anytype) @TypeOf(x) { return if (x == 3) x else @compileError("cold"); }
        \\export fn start() u8 { return choose(@as(u8, 3)) + 1; }
        ,
        4,
        1,
        0,
    }});
}

test "inline recursion stops at the expansion limit" {
    var session = Session.init(gpa);
    defer session.deinit();
    try testing.expectError(error.DepthExceeded, session.compile(
        \\inline fn again(x: u8) u8 { return again(x); }
        \\export fn start() u8 { return again(1); }
    , "start"));
}

test "generic inline wrappers propagate errors" {
    var session = Session.init(gpa);
    defer session.deinit();
    _ = try session.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try session.supply(
        \\fn actual() u16 { return 300; }
        \\fn inner(comptime T: type, a: T, b: T) !void { if (a != b) return error.Bad; }
        \\pub inline fn check(a: anytype, b: anytype) !void { return inner(u16, a, b); }
        \\inline fn outer(x: u16) !void { try check(x, x); if (x == 301) return error.Bad; }
        \\test "pass" { try outer(actual()); }
        \\test "fail" { try check(actual(), @as(u16, 301)); return error.SkipZigTest; }
    ));
    try session.generate();
    const image = try session.finish();
    defer gpa.free(image);
    try testing.expectEqual(4, session.committed.?.units.count());
    if (tests.native) try tests.executeOutput(image, .{ .exited = 1 }, "\x00\x01");
}

test "comptime values follow constant edits and parameter type changes" {
    const narrow = "fn adjust(x: i16, comptime n: i8, comptime plus: bool, y: i16) i16 { return if (plus) x + n + y else x - n + y; }\n";
    const wide = "fn adjust(x: i16, comptime n: i16, comptime plus: bool, y: i16) i16 { return if (plus) x + n + y else x - n + y; }\n";
    const calls = "export fn start() i16 { return adjust(8, k, true, 2) + adjust(9, 3, false, 1) + adjust(7, 5, true, 3) + adjust(6, 1 + 2, true, 4); }";
    try checkRevisions(&.{
        .{ narrow ++ "const k = 3;\n" ++ calls, 48, 4, 0 },
        .{ "const cold = false;\n" ++ narrow ++ "const k = 3;\n" ++ calls, 48, 4, 4 },
        .{ narrow ++ "const k = 4;\n" ++ calls, 49, 5, 3 },
        .{ wide ++ "const k = 4;\n" ++ calls, 49, 5, 0 },
        .{ wide ++ "const k = 5;\n" ++ calls, 50, 4, 3 },
    });
}

test "forward typed constants but reject runtime values" {
    const helpers =
        \\fn take(comptime T: type, comptime n: T, x: @TypeOf(n), comptime add: bool) T { return if (add) x + n else x - n; }
        \\fn wrap(comptime n: i8, comptime add: bool, x: i8) i8 { return take(i8, n, x, !add); }
        \\fn choose(comptime T: type, comptime a: T, comptime b: bool, x: T) T { return if (b) a else x; }
        \\
    ;
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(helpers ++ "export fn start() i8 { return if (choose(bool, true, true, false)) wrap(-12, true, 30) else 0; }", "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    try testing.expectError(error.ArgumentOutOfRange, session.compile(helpers ++ "export fn start() i8 { return wrap(128, true, 0); }", "start"));
    inline for (.{
        "fn run(x: i8) i8 { return wrap(x, false, 1); }",
        "fn run(x: i8) i8 { return wrap(1, x == 0, 1); }",
    }) |run| {
        try testing.expectError(error.RuntimeArgument, session.compile(helpers ++ run ++ "export fn start() i8 { return run(1); }", "start"));
    }
}

test "generic instances follow demand, signatures and body edits" {
    const id = "fn id(comptime T: type, x: T) T { return x; }\n";
    const inc = "fn id(comptime T: type, x: T) T { return x + 1; }\n";
    const wide = "fn id(comptime T: type, x: T) u32 { return x + 1; }\n";
    const both = "export fn start() u32 { return id(u8, 3) + id(u16, 530) - 500 + id(u8, 9); }";
    const one = "export fn start() u32 { return id(u16, 530) - 500; }";
    const pad = "fn cold(comptime T: type) T { @compileError(\"cold\"); }\n";
    try checkRevisions(&.{
        .{ id ++ both, 42, 3, 0 },
        .{ pad ++ id ++ both, 42, 3, 3 },
        .{ inc ++ both, 45, 3, 1 },
        .{ wide ++ both, 45, 3, 0 },
        .{ wide ++ one, 31, 2, 1 },
        .{ wide ++ both, 45, 3, 1 },
    });
}

test "generic slices share an instance per element type across edits" {
    const params = "fn pick(comptime T: type, a: []const T, b: []const T) ";
    const guard = "{ if (a.len != b.len) return a[1]; ";
    const pick = params ++ "T " ++ guard ++ "return b[0]; }\n";
    const calls =
        \\export fn start() u16 {
        \\    const xs = [_]u16{ 9, 530, 33 };
        \\    return pick(u16, xs[0..], xs[1..]) - 500 + pick(u8, "xy", "\x05z") + pick(u8, "x\x07", "");
        \\}
    ;
    try checkRevisions(&.{
        .{ pick ++ calls, 42, 3, 0 },
        .{ "const pad = 0;\n" ++ pick ++ calls, 42, 3, 3 },
        .{ params ++ "T " ++ guard ++ "return b[1]; }\n" ++ calls, 159, 3, 1 },
        .{ params ++ "u16 " ++ guard ++ "return b[1]; }\n" ++ calls, 159, 3, 0 },
    });
}

test "generic slices require matching integer elements and runtime storage" {
    var session = Session.init(gpa);
    defer session.deinit();
    const size = "fn size(comptime T: type, xs: []const T) usize { return xs.len; }\n";
    const call = "export fn start() usize { return size(u8, \"abc\"); }";
    const image = try session.compile(size ++ call, "start");
    defer gpa.free(image);
    try testing.expectError(error.TypeMismatch, session.compile(size ++ "export fn start() usize { return size(i8, \"abc\"); }", "start"));
    try testing.expectError(error.UnsupportedSignature, session.compile("fn size(comptime T: type, xs: []T) usize { return xs.len; }\n" ++ call, "start"));
    try testing.expectError(error.UnsupportedSignature, session.compile("fn size(comptime T: type, comptime xs: []const T) usize { return xs.len; }\n" ++ call, "start"));
    try testing.expectError(error.UnsupportedSignature, session.compile("fn size(comptime T: type, xs: []const T) @TypeOf(xs) { return xs[0]; }\n" ++ call, "start"));
}

test "generic slices count two runtime slots and type arguments count none" {
    const pair = "_: []const T, _: []const T, ";
    const params = "fn last(comptime T: type, " ++ pair ++ pair ++ pair ++ "_: []const T, xs: []const T";
    const body = ") usize { return xs.len; } export fn start() usize { return last(u8, \"\", \"\", \"\", \"\", \"\", \"\", \"\", \"end\"";
    var session = Session.init(gpa);
    defer session.deinit();
    const image = try session.compile(params ++ body ++ "); }", "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 3 });
    const replay = try session.compile("const pad = 0;\n" ++ params ++ body ++ "); }", "start");
    defer gpa.free(replay);
    try testing.expectEqual(2, session.committed.?.reused);
    if (tests.native) try tests.execute(replay, .{ .exited = 3 });
    try testing.expectError(error.UnsupportedSignature, session.compile(params ++ ", _: u8" ++ body ++ ", 0); }", "start"));
    try testing.expectError(error.UnsupportedSignature, session.compile(params ++ ", _: []const T" ++ body ++ ", \"\"); }", "start"));
}

fn checkRevisions(cases: []const struct { [:0]const u8, u8, usize, usize }) !void {
    var session = Session.init(gpa);
    defer session.deinit();
    for (cases) |case| {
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

test "same-width C alias edits keep distinct anytype and explicit type instances" {
    const body =
        \\fn id(comptime T: type, x: T) T { return x; }
        \\fn forward(x: anytype) i64 { return id(@TypeOf(x), x); }
        \\export fn start() i64 {
        \\    const T = Alias;
        \\    return forward(@as(T, -2)) + forward(@as(c_long, 20)) + forward(@as(i64, 24));
        \\}
    ;
    try checkRevisions(&.{
        .{ "const Alias = c_long;\n" ++ body, 42, 5, 0 },
        .{ "const Alias = c_longlong;\n" ++ body, 42, 7, 4 },
        .{ "const Alias = i64;\n" ++ body, 42, 5, 4 },
    });
}

test "private anytype specializes literals by value and runtime arguments by type across imports" {
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\export fn start() u8 { return @import("lib.zig").run(2, 4); }
    };
    const run = "pub fn run(a: u8, b: u8) u8 { return add(-7) + add(5) + add(-7) + add(a) + add(b); }\n";
    var session = Session.init(gpa);
    defer session.deinit();
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ run ++ "fn add(x: anytype) u8 { return x + 10; }", 47, 0 },
        .{ run ++ "fn add(x: anytype) u8 { return x + 11; }", 52, 2 },
    }) |case| {
        const sources = [_]Session.Source{ root, .{ .path = "lib.zig", .bytes = case[0] } };
        const image = try session.compileFiles(&sources, "start");
        defer gpa.free(image);
        try testing.expectEqual(5, session.committed.?.units.count());
        try testing.expectEqual(case[2], session.committed.?.reused);
        var clean = Session.init(gpa);
        defer clean.deinit();
        const fresh = try clean.compileFiles(&sources, "start");
        defer gpa.free(fresh);
        try testing.expectEqualSlices(u8, fresh, image);
        if (tests.native) try tests.execute(image, .{ .exited = case[1] });
    }
}

test "anytype preserves comptime integer arithmetic and runtime parameter positions" {
    try checkRevisions(&.{.{
        \\fn diff(a: u8, x: anytype, b: u8) u8 { return a - b + (x + 42 - 0xffffffffffffffff); }
        \\export fn start() u8 { return diff(8, 0xffffffffffffffff, 3); }
        ,
        47,
        2,
        0,
    }});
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
    try checkRevisions(&.{.{ "fn f(x: anytype) @TypeOf(x) { return x; } export fn start() u8 { return f(3); }", 3, 1, 0 }});
    try testing.expectError(error.ArgumentOutOfRange, session.compile(id ++
        "export fn start() u8 { return id(u8, 256); }", "start"));
}
