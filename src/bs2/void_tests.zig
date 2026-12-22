const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "catch null preserves successful void" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(ok: bool) !void {
        \\    if (!ok) return error.Bad;
        \\}
        \\export fn start() u8 {
        \\    if (check(false) catch null) |_| return 1;
        \\    if (check(true) catch null) |_| return 42;
        \\    return 2;
        \\}
    , "start", 42);
}

test "return a void field by comptime name" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Box = struct { n: u8, result: void };
        \\fn finish(b: *Box) void {
        \\    b.n += 1;
        \\    return @field(b, "
    ;
    const tail =
        \\");
        \\}
        \\export fn run() u8 {
        \\    var b: Box = .{ .n = 41, .result = {} };
        \\    finish(&b);
        \\    return b.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ "result" ++ tail, "run", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "n" ++ tail, "run"));
}

test "a pointer to a file struct forwards its void field as an argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Row = @import("Row.zig");
        \\fn take(n: u8, _: void) u8 { return n; }
        \\fn read(row: *const Row) u8 { return take(row.n, row.options); }
        \\export fn start() u8 { const row: Row = .{ .n = 42, .options = {} }; return read(&row); }
        },
        .{ .path = "Row.zig", .bytes =
        \\n: u8, options: Options,
        \\const native_os = @import("builtin").os.tag;
        \\const Options = switch (native_os) { .windows => u32, else => void };
        },
    }, "start", 42);
}

test "omitted else only contributes void on reachable paths" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "fn pick(b: bool) u8 {\n    const x";
    const tail = "; _ = x; return 7; } export fn start() u8 { return pick(true); }";
    inline for (.{
        .{ ": u16 = if (b) 9", "expected type 'u16', found 'void'", 0 },
        .{ " = if (b) @as(u16, 9)", "incompatible types: 'u16' and 'void'", 1 },
        .{ " = if (b) if (false) 2 else @as(u16, 4)", "incompatible types: 'u16' and 'void'", 1 },
        .{ " = inline for (0..3) |_| { if (b) break @as(u16, 9); }", "incompatible types: 'u16' and 'void'", 0 },
    }) |case| {
        try testing.expectError(error.TypeMismatch, s.begin(head ++ case[0] ++ tail, "start"));
        const d = s.diagnostic orelse return error.TestUnexpectedResult;
        try testing.expectEqualStrings(case[1], d.reason.lowering);
        try testing.expectEqual(case[2], d.notes.len);
        if (d.notes.len != 0) try testing.expectEqualStrings("type 'u16' here", d.notes[0].message);
    }
    try tests.checkSource(&s, head ++ " = if (b) {}" ++ tail, "start", 7);
    try tests.checkSource(&s, head ++ " = if (b) null; return if (x == null) 1 else 3; } export fn start() u8 { return pick(true) + pick(false); }", "start", 4);
    try tests.checkSource(&s, head ++ " = inline for (0..2) |_| { if (b) break @as(u8, 9); break @as(u8, 3); }; return x; } export fn start() u8 { return pick(true) + pick(false); }", "start", 12);
    try tests.checkSource(&s, "export fn start() u8 { const x: u8 = if (true) 9; return x; }", "start", 9);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    comptime var i: u8 = 0;
        \\    const x = inline while (i < 3) : (i += 1) {
        \\        if (i == 2) break @as(u8, 11);
        \\    };
        \\    return x;
        \\}
    , "start", 11);
}

test "inline iteration keeps imported runtime predicates separate from exhaustion" {
    var s = Session.init(gpa);
    defer s.deinit();
    const predicate: Session.Source = .{ .path = "match.zig", .bytes =
        \\pub fn starts(name: []const u8, key: u8) bool { return name[0] == key; }
    };
    const head =
        \\const match = @import("match.zig");
        \\const E = enum { red, green };
        \\fn pick(key: u8) u8 {
        \\    const found = inline for (@typeInfo(E).@"enum".field_names) |name| {
        \\        if (match.starts(name, key)) break name;
        \\    }
    ;
    const tail = "; return found[0]; } export fn start() u8 { return pick('g') + pick('x'); }";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&.{ .{ .path = "root.zig", .bytes = head ++ tail }, predicate }, "start"));
    const d = s.diagnostic orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings("incompatible types: '[:0]const u8' and 'void'", d.reason.lowering);
    try testing.expectEqual(0, d.notes.len);
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = head ++ " else @as([:0]const u8, \"none\")" ++ tail }, predicate }, "start", 'g' + 'n');
}

test "ignored statement results retain the expression and both discard notes across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn n() i32 { return 7; }\nexport fn start() u8 {\n    ";
    const suffix = "; return 42; }";
    inline for (.{
        .{ "n()", 6, "i32" },
        .{ "((1 + 1))", 9, "comptime_int" },
        .{ "comptime n()", 5, "i32" },
        .{ "comptime 17", 5, "comptime_int" },
        .{ "const flag = true; flag", 24, "bool" },
    }) |case| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ case[0] ++ suffix, "start"));
        const d = s.diagnostic orelse return error.TestUnexpectedResult;
        try testing.expectEqual(3, d.location.line);
        try testing.expectEqual(case[1], d.location.column);
        try testing.expectEqualStrings("value of type '" ++ case[2] ++ "' ignored", d.reason.lowering);
        try testing.expectEqual(2, d.notes.len);
        for (d.notes) |note| {
            try testing.expectEqual(d.location, note.location);
            try testing.expectEqual(d.span, note.span);
        }
        try testing.expectEqualStrings("all non-void values must be used", d.notes[0].message);
        try testing.expectEqualStrings("to discard the value, assign it to '_'", d.notes[1].message);
        try tests.checkSource(&s, prefix ++ "_ = n()" ++ suffix, "start", 42);
    }
}

test "ignored statement results distinguish unhandled errors from handled payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn read() anyerror!i32 { return 9; }\nexport fn start() u8 {\n    ";
    const suffix = "; return 42; }";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "defer read()" ++ suffix, "start"));
    const unhandled = s.diagnostic orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings("error union of type 'anyerror!i32' is ignored", unhandled.reason.lowering);
    try testing.expectEqual(1, unhandled.notes.len);
    try testing.expectEqualStrings("consider using 'try', 'catch', or 'if'", unhandled.notes[0].message);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "read() catch unreachable" ++ suffix, "start"));
    const handled = s.diagnostic orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings("value of type 'i32' ignored", handled.reason.lowering);
    try testing.expectEqual(12, handled.location.column);
    try testing.expectEqual(2, handled.notes.len);
    try tests.checkSource(&s, prefix ++ "_ = read() catch unreachable" ++ suffix, "start", 42);

    try testing.expectError(error.TypeMismatch, s.begin("fn bad() !void { return error.Bad; } export fn start() u8 { bad(); return 0; }", "start"));
    const inferred = s.diagnostic orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings("error union of type '@typeInfo(@typeInfo(@TypeOf(root.bad)).@\"fn\".return_type.?).error_union.error_set!void' is ignored", inferred.reason.lowering);
}

test "a zero-stride slice retains its bounds and writable aligned view" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const unit = {};
        \\fn clear(p: *void) void { p.* = {}; }
        \\fn part(n: usize) []align(8) void {
        \\    return @as([*]align(8) void, undefined)[3..n];
        \\}
        \\export fn start() usize {
        \\    var x = unit;
        \\    clear(&x);
        \\    const a = part(12);
        \\    clear(&a[
    ;
    const suffix = "]); return a.len + part(3).len; }";
    try tests.checkSource(&s, prefix ++ "8" ++ suffix, "start", 9);
    try tests.checkSource(&s, prefix ++ "9" ++ suffix, "start", error.OutOfBounds);
    try testing.expectError(error.Uninitialized, s.begin(
        \\export fn start() usize { return @as([*]void, undefined)[0..5].len; }
    , "start"));
}

test "a void field recovers the original parent with its access and alignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const R = struct { n: u32, b: void = {} }; export fn start() u32 { ";
    const body = " r = R{ .n = 12 }; const b = &r.b; const a: *R = ";
    const suffix = "; a.n = 31; return r.n; }";
    const cast = "@alignCast(@fieldParentPtr(\"b\", b))";
    try tests.checkSource(&s, prefix ++ "var" ++ body ++ cast ++ suffix, "start", 31);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const" ++ body ++ cast ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "var" ++ body ++ "@fieldParentPtr(\"b\", b)" ++ suffix, "start"));
}

test "forwarding nested field pointers tracks the enclosing layout across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn eq(comptime P: type, a: P, b: P) bool { return a == b; }
        \\inline fn same(a: anytype, b: anytype) bool {
        \\    const P = @TypeOf(a, b);
        \\    return eq(P, a, b);
        \\}
        \\fn run(comptime T: type) u8 {
        \\    var x = T{ .n = 17 };
        \\    var y = T{ .n = 35 };
        \\    const child: @TypeOf(&x.b) = @fieldParentPtr("z", &x.b.z);
        \\    if (!same(&x.b, child)) return 1;
        \\    const parent: *const T = @fieldParentPtr("b", child);
        \\    if (!same(&x, parent)) return 2;
        \\    if (same(&y, parent)) return 3;
        \\    return parent.n;
        \\}
        \\export fn start() u8 { return run(struct {
    ;
    const child = "b: struct { z: void = {} } = .{}";
    try tests.checkSource(&s, prefix ++ "n: u8, " ++ child ++ " }); }", "start", 17);
    try tests.checkSource(&s, prefix ++ child ++ ", n: u8 }); }", "start", 17);
}

test "an empty record slice retains its void slice field layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() usize {
        \\    const T = struct { key: []void };
        \\    const slice: []const T = &[_]T{};
        \\    return slice.len + @sizeOf(T);
        \\}
    , "start", 16);
}

test "a conditional void local retains its writable address" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn clear(p: *void) void { p.* = {}; }
        \\export fn start() u8 {
        \\    var desc: if (@sizeOf(usize) == 4) u32 else void = undefined;
        \\    clear(&desc);
        \\    desc = {};
        \\    if (desc != {}) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "empty accesses need no address, but a sentinel occupies storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn clear(comptime T: type) void {
        \\    comptime var buf: T = undefined;
        \\    const ptr: *void = @ptrCast(&buf);
        \\    ptr.* = {};
        \\}
        \\export fn start() usize {
        \\    clear(void);
        \\    clear([0]u32);
        \\    clear([4]u0);
        \\    clear(packed struct(u0) {});
        \\    const a: *void = undefined;
        \\    const b: *[0]u32 = undefined;
        \\    const c: *[4]void = undefined;
        \\    if (a.* != {}) return 9;
        \\    return b.*.len + c.*.len;
        \\}
    , "start", 4);
    try testing.expectError(error.Uninitialized, s.begin(
        \\export fn start() usize { const p: *[0:0]u8 = undefined; return p.*.len; }
    , "start"));
}

test "an undefined record keeps the length of a zero-stride field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() usize {
        \\    var r: struct { a: [2]void, i: usize } = undefined;
        \\    r = .{ .a = .{ {}, {} }, .i =
    ;
    const suffix = " }; if (r.a[r.i] != {}) return 0; return r.i; }";
    try tests.checkSource(&s, prefix ++ "1" ++ suffix, "start", 1);
    try tests.checkSource(&s, prefix ++ "2" ++ suffix, "start", error.OutOfBounds);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var r: struct { a: [1]u0, b: [2]u8 } = undefined;
        \\    r = .{ .b = .{ 17, 42 }, .a = .{0} };
        \\    return r.b[r.a.len];
        \\}
    , "start", 42);
}

test "a comptime whole store defines a packed local before its first read" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn start() u8 { comptime { var p: packed struct { a: u8, b: void } = undefined; ";
    const suffix = "if (p.a != 123) @compileError(\"wrong field\"); } return 7; }";
    try tests.checkSource(&s, prefix ++ "p = .{ .a = 123, .b = {} };" ++ suffix, "start", 7);
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "p = .{ .a = p.a, .b = {} };" ++ suffix, "start"));
}

test "runtime safety statements may repeat and nest without removing Debug checks" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn add(x: u8) u8 {
        \\    @setRuntimeSafety(false);
        \\    const enabled = !false;
        \\    @setRuntimeSafety(enabled);
        \\    { @setRuntimeSafety(true); }
        \\    @setRuntimeSafety(false);
        \\    return x + 2;
        \\}
        \\export fn start() u8 {
        \\    comptime {
        \\        @setRuntimeSafety(false);
        \\        if (add(40) != 42) @compileError("wrong sum");
        \\    }
        \\    return add(40);
        \\}
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const add = (try s.next(arena.allocator())).?.input;
    var scratch: [32]u64 = undefined;
    try testing.expectEqual(255, try add.execute(&.{253}, &.{}, &scratch, 1));
    try testing.expectError(error.Overflow, add.execute(&.{254}, &.{}, &scratch, 1));
}

test "each runtime safety statement needs its own comptime boolean" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn f(b: bool) u8 { @setRuntimeSafety(false); ";
    const suffix = " return if (b) 1 else 0; } export fn start() u8 { return f(true); }";
    inline for (.{
        .{ "b", error.RuntimeArgument },
        .{ "1", error.UnsupportedCondition },
        .{ "undefined", error.ComptimeError },
    }) |case| {
        const source = prefix ++ "@setRuntimeSafety(" ++ case[0] ++ ");" ++ suffix;
        try testing.expectError(case[1], s.begin(source, "start"));
        const span = s.diagnostic.?.span;
        try testing.expectEqualStrings(case[0], source[span.start..span.end]);
    }
    // Zig permits void expressions. Don't consume one as a standalone directive.
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "_ = @setRuntimeSafety(true);" ++ suffix, "start"));
}

test "test roots call empty and fallthrough functions and propagate only errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(
        \\/// Empty with comments.
        \\fn empty() void {}
        \\fn success() !void { return empty(); }
        \\test "empty" { empty(); try success(); }
        \\fn locals(b: u32) void {
        \\    const a: u32 = 1;
        \\    if (a + b != 3) unreachable;
        \\}
        \\fn check() !void { locals(2); return error.SkipZigTest; }
        \\fn forward() !void { return check(); }
        \\test "locals" { try forward(); }
    ));
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    try testing.expectEqual(7, s.committed.?.units.count());
    if (tests.native) try tests.executeOutput(image, .{ .exited = 0 }, "\x00\x02");
}

test "fallthrough and bare return produce present optional void" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn take(n: u8) ?void {
        \\    if (n == 0) return null;
        \\    if (n == 1) return;
        \\}
        \\export fn start() u8 {
        \\    if (take(0) != null) return 1;
        \\    if (take(1) == null) return 2;
        \\    if (take(2) == null) return 3;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn take() ?u8 {}
        \\export fn start() u8 { return take() orelse 1; }
    , "start"));
}

test "a noreturn call closes the remaining path of a scalar function" {
    var s = Session.init(gpa);
    defer s.deinit();
    const caller =
        \\fn pick(b: bool) u8 { if (b) return 42; stop();
        \\}
        \\export fn start() u8 { return pick(true); }
    ;
    const image = try s.compile(caller ++ "fn stop() noreturn { unreachable; }", "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    try testing.expectError(error.TypeMismatch, s.begin(caller ++ "fn stop() void {}", "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("function with non-void return type 'u8' implicitly returns", d.reason.lowering);
    try testing.expectEqual(18, d.location.column);
    try testing.expectEqualStrings("control flow reaches end of body here", d.notes[0].message);
    try testing.expectEqual(2, d.notes[0].location.line);
    try testing.expectEqual(1, d.notes[0].location.column);
    try testing.expectError(error.TypeMismatch, s.begin(caller ++ "fn stop() noreturn {}", "start"));
    try testing.expectEqualStrings("function declared 'noreturn' implicitly returns", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.TypeMismatch, s.begin(caller ++ "fn stop() noreturn { return 1; }", "start"));

    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supplyAndGenerate(caller ++ "extern fn stop() noreturn;"));
    gpa.free(try s.finish());
    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply(caller ++ "extern fn stop() void;"));
}

test "grouped calls and tuple discards run once in statement order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn digit(p: *u8, n: u8) void { p.* = p.* * 10 + n; }
        \\export fn start() u8 {
        \\    var x: u8 = 0;
        \\    ((digit(&x, 1)));
        \\    _ = ((.{ (digit(&x, 2)), digit(&x, 3) }));
        \\    return x;
        \\}
    , "start", 123);
}

test "discarded array elements keep their result types and effects" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn digit(p: *u8, n: u8) u16 { p.* = p.* * 10 + n; return n; }
        \\export fn start() u8 {
        \\    var x: u8 = 0;
        \\    _ = [2]u8{ @intCast(digit(&x, 1)), @intCast(digit(&x, 2)) };
        \\    return x;
        \\}
    , "start", 12);
    const trap = try s.compile("fn check(x: u16) void { _ = [1]u8{@intCast(x)}; } export fn start() u8 { check(256); return 0; }", "start");
    defer gpa.free(trap);
    if (tests.native) try tests.execute(trap, .{ .signal = .ILL });
    try testing.expectError(error.ArrayLengthMismatch, s.begin("export fn start() u8 { _ = [2]u8{1}; return 0; }", "start"));
    try testing.expectError(error.UnsupportedExpression, s.begin("export fn start() u8 { _ = [1]u8{true}; return 0; }", "start"));
}

test "aggregate blocks update later fields in initializer order" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(
        \\test "effects" {
        \\    var x: u8 = 1;
        \\    const a = [2]u8{ x, blk: { x += 2; break :blk x; } };
        \\    const S = struct { a: u8, b: u8 };
        \\    const b = S{ .b = blk: { x *= 2; break :blk x; }, .a = blk: { x += 7; break :blk x; } };
        \\    if (a[0] != 1 or a[1] != 3 or b.b != 6 or b.a != 13 or x != 13) unreachable;
        \\}
        \\fn fail(b: bool) !void { errdefer {} if (b) return error.Bad; }
        \\test "empty cleanup" {
        \\    try fail(false);
        \\    fail(true) catch return;
        \\    unreachable;
        \\}
    ));
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 0 }, "\x00\x00");
}

test "grouping control flow preserves the loop target and the live switch edge" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(n: u8) u8 {
        \\    var total: u8 = 1;
        \\    ((for (0..n) |i| {
        \\        (if (i == 1) (continue));
        \\        if (i == 4) { (break); }
        \\        (for (0..2) |_| { total += 3; });
        \\    }));
        \\    (switch (n) { 0 => (return 42), else => (if (n == 1) return 7), });
        \\    ((return total));
        \\}
        \\export fn start() u8 {
        \\    if (run(0) != 42) return 1;
        \\    if (run(1) != 7) return 2;
        \\    return run(6);
        \\}
    , "start", 19);
}

test "void calls preserve effects across early returns and signature replay" {
    var s = Session.init(gpa);
    defer s.deinit();
    const caller =
        \\export fn start() u8 { check(true); return 42; }
        \\fn fail(b: bool) void { @disableInstrumentation(); if (!b) return; unreachable; }
    ;
    const ok = try s.compile(caller ++ "fn check(b: bool) void { if (b) return; fail(true); return; }", "start");
    defer gpa.free(ok);
    if (tests.native) try tests.execute(ok, .{ .exited = 42 });
    const bad = try s.compile(caller ++ "fn check(b: bool) void { return fail(b); }", "start");
    defer gpa.free(bad);
    try testing.expectEqual(2, s.committed.?.reused);
    if (tests.native) try tests.execute(bad, .{ .signal = .ILL });
    try testing.expectError(error.TypeMismatch, s.compile(caller ++ "fn check(b: bool) !void { fail(b); }", "start"));
    try testing.expectError(error.TypeMismatch, s.compile(caller ++ "fn check(b: bool) bool { return b; }", "start"));
    try testing.expectError(error.ArgumentCount, s.compile(caller ++ "fn check() void {}", "start"));
    try testing.expectEqual(24, s.diagnostic.?.location.column);
    try testing.expectEqual(1, s.diagnostic.?.reason.argument_count.found);
}

test "a void statement reaches imported tests before its scalar argument's file" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqualStrings("outer.zig", (try s.supply(
        \\const outer = @import("outer.zig");
        \\const inner = @import("inner.zig");
        \\test { outer.check(inner.value()); }
    )).?);
    try testing.expectEqualStrings("inner.zig", (try s.supply(
        \\pub fn check(x: u8) void { if (x != 42) unreachable; }
        \\test { return error.SkipZigTest; }
    )).?);
    try testing.expectEqual(null, try s.supply("pub fn value() u8 { return 42; } test {}"));
    try s.generate();
    const image = try s.finish();
    defer gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 0 }, "\x00\x02\x00");
}

test "ordinary void cannot supply a scalar or error status or return one" {
    var s = Session.init(gpa);
    defer s.deinit();
    const caller = "export fn start() u8 { f(); return 0; }\n";
    inline for (.{ "return 1;", "return error.Bad;", "if (b()) return error.Bad;" }) |body| {
        try testing.expectError(error.TypeMismatch, s.compile(caller ++ "fn f() void { " ++ body ++ " } fn b() bool { return true; }", "start"));
    }
    try testing.expectError(error.TypeMismatch, s.compile("fn f() void {} export fn start() u8 { return f(); }", "start"));
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectError(error.TypeMismatch, s.supply("fn f() void {} test { try f(); }"));
}

test "exported void functions can call extern void functions on borrowed integers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const caller = "export fn update(p: *u16) void { scale(p, 3); p.* += 6; }";
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply("extern fn scale(*u16, u16) void;" ++ caller));
    try s.generate();
    gpa.free(try s.finish());

    _ = try s.request("root.zig", null);
    try testing.expectError(error.TypeMismatch, s.supply("extern fn scale(*u16, u16) u8;" ++ caller));
}

test "external void does not admit error unions, aggregates or void executable entries" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.UnsupportedEntry, s.begin("export fn start() void {}", "start"));
    const start = "export fn start() u8 { f(); return 0; }";
    try testing.expectError(error.UnsupportedSignature, s.begin("export fn f() !void {}" ++ start, "start"));
    inline for (.{ "anyerror!void", "[2]u8" }) |ty| {
        try testing.expectError(error.UnsupportedSignature, s.begin("extern fn f() " ++ ty ++ ";" ++ start, "start"));
        try testing.expectError(error.UnsupportedSignature, s.begin("export fn f() " ++ ty ++ " { unreachable; }" ++ start, "start"));
    }
}
