const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const gpa = testing.allocator;

const ir = @import("ir");
const memory = @import("memory");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "returning a cast to anyerror keeps a caught error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Err = error{ Full, Empty };
        \\fn push(n: u8) anyerror!void { if (n > 3) return error.Full; if (n == 0) return error.Empty; }
        \\fn run(n: u8) anyerror!void {
        \\    push(n) catch |e| { return @as(anyerror!void, e); };
        \\}
        \\fn run2(n: u8) Err!void {
        \\    push(n) catch |e| { return @as(Err!void, @errorCast(e)); };
        \\}
        \\export fn start() u8 {
        \\    run(2) catch return 1;
        \\    run(0) catch |e| { if (e != error.Empty) return 2; };
        \\    run2(9) catch |e| { if (e != error.Full) return 5; };
        \\    run(9) catch |e| { if (e == error.Full) return 42; return 3; };
        \\    return 4;
        \\}
    , "start", 42);
}

test "returning a cast to anyerror accepts literals and success" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(n: u8) anyerror!void { if (n == 0) return @as(anyerror!void, error.Bad); return @as(anyerror!void, {}); }
        \\export fn start() u8 { run(1) catch return 1; run(0) catch |e| if (e == error.Bad) return 42; return 2; }
    , "start", 42);
}

test "a catch captures the error of a labeled block's fallible result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(n: u8) error{Missing}!u8 { if (n == 1) return error.Missing; return n; }
        \\fn run(n: u8) u8 {
        \\    const v = blk: {
        \\        break :blk get(n);
        \\    } catch |e| {
        \\        return switch (e) { error.Missing => 17 };
        \\    };
        \\    return v;
        \\}
        \\export fn start() u8 { return run(1) + run(25); }
    , "start", 42);
}

test "captured error breaks share codes with packed and indirect fallible tails" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "u8", "usize" }) |payload| {
        try tests.checkSource(&s, "const T = " ++ payload ++ ";\n" ++
            \\fn guard(n: u8) error{Denied}!void { if (n == 0) return error.Denied; }
            \\fn get(n: u8) error{Missing}!T { if (n == 1) return error.Missing; return n; }
            \\fn run(n: u8) u8 {
            \\    const v = blk: {
            \\        guard(n) catch |e| break :blk e;
            \\        break :blk get(n);
            \\    } catch |e| {
            \\        return switch (e) { error.Denied => 7, error.Missing => 10 };
            \\    };
            \\    return @intCast(v);
            \\}
            \\export fn start() u8 { return run(0) * 2 + run(1) + run(18); }
        , "start", 42);
    }
}

test "conditional fallible slices select the matching status and descriptor" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Short};
        \\fn take(a: []const u8, n: usize) E![]const u8 {
        \\    if (a.len < n) return error.Short;
        \\    return a[0..n];
        \\}
        \\fn choose(a: []const u8, flag: bool) []const u8 {
        \\    return (if (flag) take(a, 2) else take(a, 3)) catch "!";
        \\}
        \\export fn start() u8 {
        \\    if (choose("abc", true).len != 2 or choose("abc", false).len != 3) return 1;
        \\    if (choose("ab", false)[0] != '!') return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a dynamic error identity survives the join of conditional scalar calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fail(x: u8) anyerror!void { if (x == 0) return error.Left; }
        \\inline fn left(cb: *const fn (u8) anyerror!void, x: u8) anyerror!u8 {
        \\    try cb(x);
        \\    return x;
        \\}
        \\inline fn right(x: u8) anyerror!u8 {
        \\    if (x == 0) return error.Right;
        \\    return x + 1;
        \\}
        \\fn check(flag: bool, x: u8) u8 {
        \\    const code = (if (flag) left(fail, x) else right(x)) catch |err| return if (err == error.Left) 3 else 4;
        \\    return code;
        \\}
        \\export fn start() u8 {
        \\    if (check(true, 0) != 3 or check(false, 0) != 4) return 1;
        \\    return check(true, 19) + check(false, 22);
        \\}
    , "start", 42);
}

test "catch after conditional scalar calls keeps both error identities and payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn left(x: u8) !u8 {
        \\    if (x == 0) return error.Left;
        \\    return x;
        \\}
        \\fn right(x: u8) !u8 {
        \\    if (x == 0) return error.Right;
        \\    return x + 1;
        \\}
        \\fn check(flag: bool, x: u8) u8 {
        \\    const code = (if (flag) left(x) else right(x)) catch |err| return if (err == error.Left) 3 else 4;
        \\    return code;
        \\}
        \\export fn start() u8 {
        \\    if (check(true, 0) != 3 or check(false, 0) != 4) return 1;
        \\    return check(true, 19) + check(false, 22);
        \\}
    , "start", 42);
}

test "a saved open void result can rethrow after a side effect" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(fail: bool) anyerror!void {
        \\    if (fail) return error.Bad;
        \\}
        \\inline fn enter(fail: bool, out: *u8) anyerror!void {
        \\    const result = run(fail);
        \\    result catch |err| {
        \\        out.* += 40;
        \\        return err;
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 2;
        \\    enter(false, &n) catch return 1;
        \\    enter(true, &n) catch return n;
        \\    return 0;
        \\}
    , "start", 42);
}

test "a typed catch recovery keeps the result record's nominal identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Info = struct { kind: u8 };
        \\const Other = struct { kind: u8 };
        \\fn read(n: u8) error{Missing,Denied}!Info {
        \\    if (n == 0) return error.Missing;
        \\    if (n == 1) return error.Denied;
        \\    return .{ .kind = n };
        \\}
        \\fn get(n: u8) !u8 {
        \\    const info: Info = read(n) catch |err| switch (err) {
        \\        error.Missing =>
    ;
    const tail =
        \\{ .kind = 42 },
        \\        else => return err,
        \\    };
        \\    return info.kind;
        \\}
        \\export fn start() u8 { return get(0) catch 1; }
    ;
    try tests.checkSource(&s, head ++ "Info" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
}

test "inline loop breaks cross local labels without returning from the expanded function" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Bad};
        \\noinline fn get(n: u8) E!u8 {
        \\    if (n == 5) return error.Bad;
        \\    return n + 1;
        \\}
        \\inline fn handle(m: ?u8, root: ?u8, out: *u8) E!void {
        \\    inline for (0..2) |_| {
        \\        out.* += 1;
        \\        if (m) |n| resolve: {
        \\            if (n == 0) break :resolve;
        \\            if (n == 1) break :resolve;
        \\            const r = root orelse break;
        \\            out.* += (try get(n)) + r;
        \\        }
        \\    }
        \\    out.* += 2;
        \\}
        \\noinline fn run(n: ?u8, r: ?u8) u8 {
        \\    var out: u8 = 0;
        \\    handle(n, r, &out) catch return 7;
        \\    return out;
        \\}
        \\export fn start() u8 {
        \\    return run(1, 1) + run(2, null) + run(5, 1) + run(10, 1);
        \\}
    , "start", 42);
}

test "a catch handler breaks to the same slice result as the successful call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var seen: u8 = 0;
        \\fn note(err: error{Bad}) void { if (err == error.Bad) seen += 3; }
        \\fn get(b: u8) error{Bad}![]const u8 { if (b == 1) return error.Bad; return "%"; }
        \\fn read(b: u8) u8 {
        \\    const result: ?[]const u8 = dir: {
        \\        if (b == 2) break :dir null;
        \\        const n = b + 0;
        \\        break :dir get(n) catch |err| {
        \\            note(err);
        \\            break :dir null;
        \\        };
        \\    };
        \\    const text = result orelse return 1;
        \\    return text[0];
        \\}
        \\export fn start() u8 { return read(0) + read(1) + read(2) + seen; }
    , "start", 42);
}

test "a reflected function prototype discovers the last imported error set in a merge" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\export fn start() u8 { return @import("std").run(); }
        },
        .{ .path = "std:std.zig", .bytes =
        \\const ctx = @import("ctx.zig");
        \\const Errors = ctx.Errors;
        \\fn inspect(comptime T: type) u8 {
        \\    const Result = @typeInfo(T).@"fn".return_type.?;
        \\    return if (@typeInfo(Result).error_union.payload == u8) 42 else 1;
        \\}
        \\pub fn run() u8 { return inspect(fn (u32) Errors!u8); }
        },
        .{ .path = "std:ctx.zig", .bytes =
        \\const more = @import("more.zig");
        \\pub const Errors = error{A} || more.Errors;
        },
        .{ .path = "std:more.zig", .bytes = "pub const Errors = error{B};" },
    }, "start", 42);
}

test "a fallible switch can return concatenated subslices of constant records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { label: []const u8 };
        \\fn get(comptime label: []const u8) R { return .{ .label = label }; }
        \\fn data(i: u8) ![]const R {
        \\    const prefix: []const R = &.{ comptime get("aaa"), comptime get("b"), comptime get("cc"), comptime get("dddd") };
        \\    return switch (i) {
        \\        0 => prefix[0..1] ++ prefix[2..3] ++ prefix[3..],
        \\        1 => prefix[1..2] ++ prefix[3..],
        \\        else => prefix[2..],
        \\    };
        \\}
        \\export fn start() usize {
        \\    const a = data(0) catch unreachable;
        \\    const b = data(1) catch unreachable;
        \\    if (a[1].label[0] != 'c' or b[0].label[0] != 'b') return 0;
        \\    return a[0].label.len * 10 + a[1].label.len + a[2].label.len + b.len + b[1].label.len;
        \\}
    , "start", 42);
}

test "a void callback checks inferred exits again after a body edit" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = struct { custom: *const fn (u8) error{Bad}!void };
        \\fn pick(i: Item, n: u8) u8 { i.custom(n) catch return 2; return n; }
        \\export fn start() u8 {
        \\    const i: Item = .{ .custom = get };
        \\    return pick(i, 40) + pick(i, 0);
        \\}
        \\fn get(n: u8) !void { if (n == 0) return error.
    ;
    try tests.checkSource(&s, head ++ "Bad; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other; }", "start"));
}

test "a record callback checks inferred exits again after a body edit" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Model = struct { n: u8 };
        \\const Item = struct { custom: *const fn (u8) error{Bad}!Model };
        \\fn pick(i: Item, n: u8) u8 {
        \\    const x = i.custom(n) catch return 2;
        \\    return x.n;
        \\}
        \\export fn start() u8 {
        \\    const i: Item = .{ .custom = get };
        \\    return pick(i, 39) + pick(i, 0);
        \\}
        \\fn get(n: u8) !Model { if (n == 0) return error.
    ;
    const tail = "; return .{ .n = n + 1 }; }";
    try tests.checkSource(&s, head ++ "Bad" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
}

test "a fallible slice callback keeps the imported element identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const api = @import("rows.zig");
        \\const S = struct { read: *const fn () error{Bad}![]const api.Row };
        \\fn run(s: S) u8 {
        \\    const rows = s.read() catch return 0;
        \\    return if (rows.len == 0) 42 else 0;
        \\}
        \\export fn start() u8 { return run(.{ .read = read }); }
    ;
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "fn read() error{Bad}![]const api.Row { return &.{}; }" },
        .{ .path = "rows.zig", .bytes = "pub const Row = struct { n: u8 };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "returning a noreturn call from a switch exits an error void function" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn fail() noreturn { unreachable; }
        \\fn work(n: u8) !void {
        \\    const name = switch (n) { 1 => "native", 2 => "other!", else => return fail() };
        \\    if (name[0] != 'n') return error.Other;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { work(1) catch return 0; work(2) catch return 42; return 1; }", "start", 42);
    try tests.checkSource(&s, source ++ "export fn start() u8 { work(3) catch return 0; return 1; }", "start", error.ReachedUnreachable);
}

test "a catch fallback does not hide a misspelled error label" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.compile(
        \\fn get(n: u8) error{A,B}!u8 { if (n == 1) return error.A; if (n == 2) return error.B; return n; }
        \\export fn start() u8 {
        \\    return get(1) catch |e| switch (e) { error.Nope => 1, else => 2 };
        \\}
    , "start"));
    try testing.expectEqualStrings("'error.Nope' not a member of destination error set", s.diagnostic.?.reason.lowering);
}

test "impossible error labels require comptime unreachable and keep their source ordinals" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn read() error{A,B}!u8 { return error.B; }
        \\export fn start() u8 {
        \\    return read() catch |e| switch (e) {
        \\        error.C => comptime unreachable,
        \\        error.A => 7,
        \\
    ;
    const tail = "\n    };\n}";
    try tests.checkSource(&s, head ++ "error.D, error.E => comptime unreachable, error.B => 42," ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "error.D => unreachable, else => 42," ++ tail, "start"));
    try testing.expectError(error.MissingSwitchCase, s.begin(head ++ tail, "start"));
    inline for (.{ "error.C => comptime unreachable,", "error.A => 8," }, .{ 4, 5 }) |arm, previous| {
        try testing.expectError(error.DuplicateSwitchValue, s.begin(head ++ arm ++ " else => 42," ++ tail, "start"));
        try testing.expectEqual(6, s.diagnostic.?.location.line);
        try testing.expectEqual(previous, s.diagnostic.?.notes[0].location.line);
    }
}

test "captured error breaks through two loops without returning from the function" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(n: u8) error{Stop,Fail}!u8 { if (n == 1) return error.Stop; if (n == 2) return error.Fail; return n; }
        \\fn run(n: u8, p: *u8) !void {
        \\    const status = outer: {
        \\        while (true) {
        \\            while (true) {
        \\                const a = get(n) catch |err| switch (err) {
        \\                    error.Stop => |e| return e,
        \\                    else => |e| { p.* += 2; break :outer e; },
        \\                };
        \\                p.* += a;
        \\                break;
        \\            }
        \\            p.* += 1;
        \\            break;
        \\        }
        \\    };
        \\    p.* += 3;
        \\    try status;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    run(1, &n) catch |e| { if (e != error.Stop) return 0; };
        \\    run(2, &n) catch |e| { if (e != error.Fail) return 0; };
        \\    run(33, &n) catch return 0;
        \\    return n;
        \\}
    , "start", 42);
}

test "a return between two error breaks skips the label continuation" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(n: u8) error{Stop,Fail}!u8 { if (n == 1) return error.Stop; if (n == 2) return error.Fail; return n; }
        \\fn run(n: u8, p: *u8) !void {
        \\    const status = outer: {
        \\        p.* += get(n) catch |err| switch (err) { error.Stop => |e| return e, else => |e| { break :outer e; }, };
        \\        if (n == 3) return error.Stop;
        \\        p.* += get(n - 2) catch |err| switch (err) { error.Stop => |e| return e, else => |e| { break :outer e; }, };
        \\        p.* += n;
        \\    };
        \\    p.* += 2;
        \\    try status;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    run(2, &n) catch |e| { if (e != error.Fail) return 0; };
        \\    run(3, &n) catch |e| { if (e != error.Stop) return 0; };
        \\    run(4, &n) catch |e| { if (e != error.Fail) return 0; };
        \\    run(10, &n) catch return 0;
        \\    return n;
        \\}
    , "start", 41);
}

test "a captured noreturn call leaves the successful record as the break value" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\fn get(n: u8) error{Oops}!R { if (n == 0) return error.Oops; return .{ .n = n }; }
        \\fn fail(e: anyerror) noreturn { _ = @errorName(e); @panic("failed"); }
        \\fn run(n: u8) u8 {
        \\    const x = inner: {
        \\        const a = n + 1;
        \\        break :inner get(a) catch |e| fail(e);
        \\    };
        \\    return x.n;
        \\}
        \\export fn start() u8 { return run(41); }
    , "start", 42);
}

test "a nested catch can break an inferred void block with an error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(n: u8) error{Stop,Fail}!u8 { if (n == 1) return error.Stop; if (n == 2) return error.Fail; return n; }
        \\fn run(n: u8, p: *u8) !void {
        \\    const status = outer: {
        \\        const x = inner: {
        \\            const a = get(n) catch |err| switch (err) {
        \\                error.Stop => |e| return e,
        \\                else => |e| { p.* += 2; break :outer e; },
        \\            };
        \\            p.* += 1;
        \\            break :inner a;
        \\        };
        \\        p.* += x;
        \\    };
        \\    p.* += 3;
        \\    try status;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    run(2, &n) catch |e| { if (e != error.Fail) return 0; };
        \\    run(33, &n) catch return 0;
        \\    return n;
        \\}
    , "start", 42);
}

test "record catch switch joins a literal recovery after forwarding other errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Info = struct { size: u64, kind: u8 };
        \\fn read(n: u8) error{ Missing, Denied }!Info {
        \\    if (n == 0) return error.Missing;
        \\    if (n == 1) return error.Denied;
        \\    return .{ .size = n, .kind = 2 };
        \\}
        \\fn get(n: u8) !u8 {
        \\    const info = read(n) catch |err| switch (err) {
        \\        error.Missing => Info{ .size = 0, .kind = 40 },
        \\        else => return err,
        \\    };
        \\    return info.kind;
        \\}
        \\export fn start() u8 {
        \\    if (get(1)) |_| return 1 else |err| if (err != error.Denied) return 2;
        \\    return (get(0) catch return 3) + (get(2) catch return 4);
        \\}
    , "start", 42);
}

test "record catch switch joins the retry result and runs its defer only on failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\fn get(x: u8) error{Skip,Retry,Stop}!R {
        \\    if (x == 1) return error.Skip;
        \\    if (x == 2) return error.Retry;
        \\    if (x == 0) return error.Stop;
        \\    return .{ .n = x };
        \\}
        \\fn run(xs: []const u8) !u8 {
        \\    var sum: u8 = 0;
        \\    for (xs) |x| {
        \\        const r: R = get(x) catch |err| switch (err) {
        \\            error.Skip => continue,
        \\            error.Retry => retry: {
        \\                const y = x + 3;
        \\                defer sum += 1;
        \\                break :retry try get(y);
        \\            },
        \\            else => |e| return e,
        \\        };
        \\        sum += r.n;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 { return run(&.{1,2,36}) catch 0; }
    , "start", 42);
}

test "discarded loop unwrap runs the fallible call and propagates failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn next(n: *u8) !?u8 { n.* += 1; if (n.* == 2) return error.Stop; return 1; }
        \\fn run(n: *u8) !void {
        \\    for (0..3) |_| { _ = (try next(n)).?; }
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    run(&n) catch return n + 40;
        \\    return 0;
        \\}
    , "start", 42);
}

test "catch on a bare error call runs the call and handler once" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fail(p: *u8) anyerror { p.* += 1; return error.Bad; }
        \\export fn start() u8 {
        \\    var n: u8 = 19;
        \\    fail(&n) catch {};
        \\    fail(&n) catch { n *= 2; };
        \\    return n;
        \\}
    , "start", 42);
}

test "a captured error occupies its two-byte slot in an erased tuple" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fail(x: u8) error{Bad,Other}!void { if (x == 0) return error.Bad; return error.Other; }
        \\fn consume(p: *const anyopaque) u8 { return @as([*]const u8, @ptrCast(p))[2]; }
        \\fn log(args: anytype) u8 { return consume(&args); }
        \\fn run(x: u8) u8 { fail(3) catch |err| return log(.{ err, x }); return 2; }
        \\export fn start() u8 { return run(42); }
    , "start", 42);
}

test "a fallible result can carry a slice of string lists" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn rows(fail: bool) ![]const []const []const u8 {
        \\    if (fail) return error.Empty;
        \\    return &.{};
        \\}
        \\export fn start() u8 {
        \\    const a = rows(false) catch return 1;
        \\    if (a.len != 0) return 2;
        \\    _ = rows(true) catch return 42;
        \\    return 3;
        \\}
    , "start", 42);
}

test "conditional calls join inferred and open void errors before catch" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { n: u8 };
        \\fn yes(p: Pair) !void { if (p.n == 7) return error.Seven; }
        \\fn no() anyerror!void { return error.Missing; }
        \\fn run(x: ?Pair) u8 {
        \\    const ran = if (x) |p| yes(p) else no();
        \\    ran catch |err| { if (err == error.Missing) return 40; return 2; };
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    if (run(null) != 40 or run(.{ .n = 7 }) != 2 or run(.{ .n = 1 }) != 0) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "catch inside orelse records the error only on failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn resolve(fail: bool) ![]const u8 { if (fail) return error.Bad; return "abc"; }
        \\fn select(arg: ?[]const u8, fail: bool) u8 {
        \\    var refusal: ?anyerror = null;
        \\    const name: ?[]const u8 = arg orelse (resolve(fail) catch |err| blk: {
        \\        refusal = err;
        \\        break :blk null;
        \\    });
        \\    if (refusal) |e| return if (e == error.Bad and name == null) 7 else 1;
        \\    return name.?[0];
        \\}
        \\export fn start() u8 { return select(null, true) + select(null, false) + select("B", true); }
    , "start", 170);
}

test "a while loop ending in an error literal only unwinds on failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var n: u8 = 0;
        \\fn parse(k: u8) anyerror!u8 {
        \\    errdefer n += 1;
        \\    while (true) {
        \\        if (k == 0) break;
        \\        return error.Bad;
        \\    }
        \\    return 39;
        \\}
        \\export fn start() u8 {
        \\    const v = parse(2) catch 3;
        \\    return (parse(0) catch return 1) + v + n;
        \\}
    , "start", 43);
}

test "a type switch builds an error union return type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Result(comptime T: type) type {
        \\    return switch (@typeInfo(T)) {
        \\        .error_union => T,
        \\        else => error{Bad}!T,
        \\    };
        \\}
        \\fn wrap(comptime T: type, x: u8) Result(T) {
        \\    if (x == 0) return error.Bad;
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    if (wrap(u8, 0)) |_| return 1 else |err| if (err != error.Bad) return 2;
        \\    return wrap(u8, 42) catch return 3;
        \\}
    , "start", 42);
}

test "a mutable optional tagged result initializes a returned record field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const ID = union(enum) { number: i64, text: []const u8 };
        \\const Response = struct { id: ?ID };
        \\fn get(n: u8) error{Bad}!?ID {
        \\    if (n == 0) return null;
        \\    return .{ .number = n };
        \\}
        \\fn message(n: u8) error{Bad}!Response {
        \\    var id: ?ID = null;
        \\    id = try get(n);
        \\    return .{ .id = id };
        \\}
        \\export fn start() u8 {
        \\    const a = message(0) catch return 1;
        \\    if (a.id != null) return 2;
        \\    const b = message(42) catch return 3;
        \\    return @intCast(b.id.?.number);
        \\}
    , "start", 42);
}

test "zipped error array captures compare by name across distinct sets" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{ Red, Blue, Green };
        \\fn find(e: error{Green, Red, Other}) u8 {
        \\    for ([_]E{error.Green, error.Red}, [_]u8{40, 2}) |candidate, n| {
        \\        if (candidate == e) return n;
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    if (find(error.Red) != 2 or find(error.Other) != 0) return 1;
        \\    return find(error.Green) + 2;
        \\}
    , "start", 42);
}

test "a reflected inferred result keeps distinct errors through a generic wrapper" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { x: u8 };
        \\fn make(x: u8) !Item {
        \\    if (x == 0) return error.Bad;
        \\    if (x == 1) return error.Other;
        \\    return .{ .x = x };
        \\}
        \\fn Result(comptime F: type) type { return @typeInfo(F).@"fn".return_type.?; }
        \\fn call(f: anytype, x: u8) Result(@TypeOf(f)) { return f(x); }
        \\export fn start() u8 {
        \\    if (call(make, 0)) |_| return 1 else |e| if (e != error.Bad) return 2;
        \\    if (call(make, 1)) |_| return 3 else |e| if (e != error.Other) return 4;
        \\    return (call(make, 42) catch return 5).x;
        \\}
    , "start", 42);
}

test "a fallible union factory method returns its specialized Self" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Result(comptime T: type) type {
        \\    return union(enum) {
        \\        item: T,
        \\        none,
        \\        const Self = @This();
        \\        pub fn get(x: T) error{Bad}!Self {
        \\            if (x == 0) return error.Bad;
        \\            return .{ .item = x };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const A = Result(u8);
        \\    const B = Result(u32);
        \\    if (A.get(0)) |_| return 1 else |err| if (err != error.Bad) return 2;
        \\    const a = A.get(2) catch return 3;
        \\    const b = B.get(296) catch return 4;
        \\    return a.item + @as(u8, @truncate(b.item));
        \\}
    , "start", 42);
}

test "try in a continue condition exits the inline loop on error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn accept(n: u8) !bool {
        \\    if (n == 0) return error.Bad;
        \\    return n > 1;
        \\}
        \\inline fn sum(xs: []const u8) !u8 {
        \\    var n: u8 = 0;
        \\    for (xs) |x| {
        \\        if (!(try accept(x))) continue;
        \\        n += x;
        \\    }
        \\    return n;
        \\}
        \\fn run(xs: []const u8) u8 { return sum(xs) catch 2; }
        \\export fn start() u8 { return run("\x01\x28") + run("\x03\x00\x04"); }
    , "start", 42);
}

test "mutually recursive methods propagate through an open error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Sink = struct { fn flush(_: Sink) !void {} };
        \\const State = struct {
        \\    n: u8,
        \\    sink: Sink = .{},
        \\    fn flush(self: *State) anyerror!void {
        \\        if (self.n == 0) return error.Empty;
        \\        try self.sink.flush();
        \\        self.n -= 1;
        \\        try self.step(self.n);
        \\    }
        \\    fn step(self: *State, n: u8) !void {
        \\        if (n == 0) return;
        \\        try self.flush();
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var s = State{ .n = 2 };
        \\    s.flush() catch return 1;
        \\    s.flush() catch return 42 - s.n;
        \\    return 2;
        \\}
    , "start", 42);
}

test "a frame query can enter a separate cycle of fallible helpers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = struct {
        \\    n: u8,
        \\    fn startWork(self: *State, work: bool) !void {
        \\        if (!work) try self.startWork(true);
        \\        try self.flush();
        \\    }
        \\    fn flush(self: *State) anyerror!void {
        \\        if (self.n == 0) return error.Empty;
        \\        self.n -= 1;
        \\        try self.step(self.n);
        \\    }
        \\    fn step(self: *State, n: u8) anyerror!void {
        \\        if (n == 0) return;
        \\        try self.flush();
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var s = State{ .n = 2 };
        \\    s.startWork(true) catch return 1;
        \\    s.flush() catch return 42 - s.n;
        \\    return 2;
        \\}
    , "start", 42);
}

test "recursive try reads union arguments from literal slices and runtime frames" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = union(enum) {
        \\    items: []const @This(),
        \\    n: u8,
        \\    end,
        \\    fn check(node: @This()) !void {
        \\        switch (node) {
        \\            .items => |items| return try check(items[0]),
        \\            .n => |n| if (n == 7) return error.Seven,
        \\            .end => return error.End,
        \\        }
        \\    }
        \\};
        \\fn pair(a: Node, n: u8, b: Node) !void {
        \\    switch (a) {
        \\        .items => |items| return try pair(b, n, items[0]),
        \\        .n => |value| if (value == n) return error.Same,
        \\        .end => return error.End,
        \\    }
        \\}
        \\fn read(n: u8) u8 {
        \\    Node.check(.{ .n = n }) catch |err| return if (err == error.Seven) 2 else 5;
        \\    return 10;
        \\}
        \\export fn start() u8 {
        \\    const tree: Node = .{ .items = &[1]Node{.{ .items = &[1]Node{.{ .end = {} }} }} };
        \\    const leaf: Node = .{ .n = 9 };
        \\    var n: u8 = 9;
        \\    _ = &n;
        \\    pair(leaf, n, tree) catch |err| if (err == error.Same) {
        \\        n = 20;
        \\    };
        \\    Node.check(tree) catch |err| return (if (err == error.End) @as(u8, 10) else 0) + n + read(7) + read(6);
        \\    return 1;
        \\}
    , "start", 42);
}

test "a mutual try cycle preserves both error ranks through an inferred helper" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn left(n: u8) anyerror!void {
        \\    if (n == 0) return error.Zebra;
        \\    try right(n - 1);
        \\}
        \\fn right(n: u8) !void {
        \\    if (n == 0) return error.Alpha;
        \\    try left(n - 1);
        \\}
        \\fn read(n: u8) u8 {
        \\    left(n) catch |err| return if (err == error.Zebra) 4 else if (err == error.Alpha) 2 else 3;
        \\    return 1;
        \\}
        \\export fn start() u8 {
        \\    return 10 * read(2) + read(3);
        \\}
    , "start", 42);
}

test "a fallthrough helper catches distinct errors on a recursive edge" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn copy(n: u8, value: *u8) anyerror!void {
        \\    if (n == 0) return error.Empty;
        \\    if (n == 1) return error.Small;
        \\    try visit(n - 2, value);
        \\}
        \\fn visit(n: u8, value: *u8) anyerror!void {
        \\    copy(n, value) catch |err| {
        \\        value.* = if (err == error.Empty) 40 else if (err == error.Small) 2 else 0;
        \\    };
        \\}
        \\fn read(n: u8) u8 {
        \\    var value: u8 = 0;
        \\    copy(n, &value) catch return 1;
        \\    return value;
        \\}
        \\export fn start() u8 {
        \\    return read(2) + read(3);
        \\}
    , "start", 42);
}

test "a returned call closes an open cycle and keeps distinct errors through edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const VM = struct { rows: []const []const u32, total: u32 = 0 };
        \\fn item(vm: *VM, data: u32) anyerror!void {
        \\    if (data < 10) {
        \\        vm.total += data;
        \\        return;
        \\    }
        \\    if (data < 20) return row(vm, data - 10);
        \\
    ;
    const tail =
        \\
        \\}
        \\fn row(vm: *VM, id: u32) anyerror!void {
        \\    if (id >= vm.rows.len) return error.Missing;
        \\    for (vm.rows[id]) |x| try item(vm, x);
        \\}
        \\fn code(id: u32) u32 {
        \\    var vm: VM = .{ .rows = &.{ &.{ 3, 11 }, &.{25}, &.{ 4, 15 } } };
        \\    row(&vm, id) catch |err| return vm.total * 10 + @as(u32, switch (err) {
        \\        error.Missing => 1,
        \\        error.Unsupported => 2,
        \\        error.SkipZigTest => 3,
        \\        else => 4,
        \\    });
        \\    return vm.total * 10;
        \\}
        \\export fn inner() u32 { return code(0); }
        \\export fn missing() u32 { return code(2); }
    ;
    try tests.checkSource(&s, head ++ "return error.Unsupported;" ++ tail, "inner", 32);
    try tests.checkSource(&s, head ++ "return error.Unsupported;" ++ tail, "missing", 41);
    try tests.checkSource(&s, head ++ "return error.SkipZigTest;" ++ tail, "inner", 33);
    // An error only the callback can name needs its identity, not a rank.
    const dynamic = head ++ "return fail(data);" ++ tail ++
        \\
        \\fn other(n: u32) anyerror!void {
        \\    return if (n == 25) error.Unsupported else error.Other;
        \\}
        \\fn fail(n: u32) anyerror!void {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    return f(n);
        \\}
    ;
    try tests.checkSource(&s, dynamic, "inner", 32);
    try tests.checkSource(&s, dynamic, "missing", 41);
    try tests.checkSource(&s, head ++ "return;" ++ tail, "inner", 30);
}

test "captures alone can close an open cycle and forward its errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn a(n: u32) anyerror!void {
        \\    if (n == 0) return error.A;
        \\    b(n - 1) catch |e| return if (e == error.B) error.X else e;
        \\}
        \\fn b(n: u32) anyerror!void {
        \\    if (n == 0) return error.B;
        \\    c(n - 1) catch |e| {
        \\        if (e == error.X) return;
        \\        return e;
        \\    };
        \\}
        \\fn c(n: u32) anyerror!void {
        \\    if (n == 0) return error.C;
        \\    a(n - 1) catch |e| return e;
        \\}
        \\fn code(n: u32) u32 {
        \\    a(n) catch |e| return switch (e) {
        \\        error.A => 1,
        \\        error.B => 2,
        \\        error.C => 3,
        \\        error.X => 4,
        \\        else => 5,
        \\    };
        \\    return 6;
        \\}
        \\export fn both() u32 { return code(1) * 10 + code(2); }
        \\export fn start() u32 { return code(3) * 10 + code(4); }
    ;
    try tests.checkSource(&s, source, "both", 43);
    try tests.checkSource(&s, source, "start", 16);
}

test "specializations and methods share the frames of an open cycle" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Sink(comptime limit: u32) type {
        \\    return struct {
        \\        total: u32 = 0,
        \\        fn put(s: *@This(), n: u32) !void {
        \\            if (n == limit) return if (limit == 5) error.Five else error.Six;
        \\            s.total += n;
        \\        }
        \\    };
        \\}
        \\const Item = struct {
        \\    n: u32,
        \\    fn write(self: Item, w: anytype) anyerror!void {
        \\        return switch (self.n) {
        \\            0 => error.Zero,
        \\            1 => try w.put(1),
        \\            else => try table(self.n, w),
        \\        };
        \\    }
        \\};
        \\fn table(n: u32, w: anytype) anyerror!void {
        \\    try w.put(n);
        \\    try (Item{ .n = n - 2 }).write(w);
        \\}
        \\fn code(n: u32, w: anytype) u32 {
        \\    table(n, w) catch |e| {
        \\        if (e == error.Zero) return 1;
        \\        if (e == error.Five) return 2;
        \\        if (e == error.Six) return 3;
        \\        return 4;
        \\    };
        \\    return 5;
        \\}
        \\export fn five() u32 {
        \\    var a: Sink(5) = .{};
        \\    return code(7, &a) * 100 + a.total;
        \\}
        \\export fn six() u32 {
        \\    var b: Sink(6) = .{};
        \\    return code(8, &b) * 100 + b.total;
        \\}
        \\export fn zero() u32 {
        \\    var b: Sink(6) = .{};
        \\    return code(4, &b) * 100 + b.total;
        \\}
        \\export fn done() u32 {
        \\    var b: Sink(6) = .{};
        \\    return code(3, &b) * 100 + b.total;
        \\}
    ;
    try tests.checkSource(&s, source, "five", 207);
    try tests.checkSource(&s, source, "six", 308);
    try tests.checkSource(&s, source, "zero", 106);
    try tests.checkSource(&s, source, "done", 504);
}

test "self calls and specializations return ranks only through an ordinary frame" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn other(n: u32) anyerror!void {
        \\    if (n == 3) return error.Hidden;
        \\}
        \\fn dynamic(f: *const fn (u32) anyerror!void, n: u32) anyerror!void {
        \\    if (n == 1) return error.Zed;
        \\    if (n % 2 == 0) try dynamic(f, n - 1);
        \\    return f(n);
        \\}
        \\fn plain(n: u32, w: *u32) anyerror!void {
        \\    if (n % 2 == 1) try generic(n - 1, w);
        \\}
        \\fn generic(n: u32, w: anytype) anyerror!void {
        \\    w.* += 1;
        \\    if (n == 0) return error.Mid;
        \\    if (n == 4) return error.Zed;
        \\    try plain(n - 1, w);
        \\}
        \\fn code(e: anyerror) u32 {
        \\    return if (e == error.Zed) 1 else if (e == error.Hidden) 2 else if (e == error.Mid) 3 else 4;
        \\}
        \\fn first(n: u32) u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    dynamic(f, n) catch |e| return code(e);
        \\    return 5;
        \\}
        \\fn second(n: u32) u32 {
        \\    var w: u32 = 0;
        \\    generic(n, &w) catch |e| return w * 10 + code(e);
        \\    return w * 10;
        \\}
        \\export fn identity() u32 { return first(2) * 10 + first(4); }
        \\export fn ranks() u32 { return second(2) * 100 + second(6); }
    ;
    try tests.checkSource(&s, source, "identity", 12);
    try tests.checkSource(&s, source, "ranks", 2321);
}

test "a catch switch matches a dynamic error by name before its fallback" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn other(n: u32) anyerror!void {
        \\    if (n == 1) return error.Mid;
        \\    if (n == 2) return error.Zed;
        \\    if (n == 3) return error.Low;
        \\}
        \\fn code(e: anyerror) u32 {
        \\    return if (e == error.Alpha) 1 else if (e == error.Zed) 2 else if (e == error.Mid) 3 else if (e == error.Low) 4 else 5;
        \\}
        \\fn forward(f: *const fn (u32) anyerror!void, n: u32, _: *u32) anyerror!void {
        \\    f(n) catch |e| switch (e) { error.Mid => return error.Alpha, else => return e };
        \\}
        \\fn branch(f: *const fn (u32) anyerror!void, n: u32, out: *u32) anyerror!void {
        \\    if (f(n)) { out.* = 9; } else |e| switch (e) { error.Mid => out.* = 7, else => out.* = 8 }
        \\}
        \\fn capture(f: *const fn (u32) anyerror!void, n: u32, out: *u32) anyerror!void {
        \\    f(n) catch |e| switch (e) { error.Mid, error.Never => |x| { out.* = code(x); }, else => |x| { out.* = code(x); return x; } };
        \\}
        \\fn labeled(f: *const fn (u32) anyerror!void, n: u32, out: *u32) anyerror!void {
        \\    outer: {
        \\        f(n) catch |e| switch (e) { error.Mid => |x| { out.* = code(x); break :outer; }, else => |x| { out.* = code(x); break :outer; } };
        \\        out.* = 6;
        \\    }
        \\}
        \\fn plain(n: u32, w: *u32) anyerror!void {
        \\    if (n % 2 == 1) try generic(n - 1, w);
        \\}
        \\fn generic(n: u32, w: anytype) anyerror!void {
        \\    if (n == 0) return error.Mid;
        \\    if (n == 4) return error.Zed;
        \\    plain(n - 1, w) catch |e| switch (e) { error.Mid => return error.Alpha, else => return e };
        \\}
        \\fn run(comptime kind: u8, first: u32, last: u32) u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    var total: u32 = 0;
        \\    for (first..last) |n| {
        \\        var out: u32 = 0;
        \\        switch (kind) {
        \\            0 => forward(f, @intCast(n), &out) catch |e| { out = code(e); },
        \\            1 => branch(f, @intCast(n), &out) catch |e| { out = code(e); },
        \\            2 => capture(f, @intCast(n), &out) catch |e| { out = out * 10 + code(e); },
        \\            else => labeled(f, @intCast(n), &out) catch |e| { out = code(e); },
        \\        }
        \\        total = total * 100 + out;
        \\    }
        \\    return total;
        \\}
        \\export fn pointer() u32 { return run(0, 0, 4); }
        \\export fn conditional() u32 { return run(1, 0, 4); }
        \\export fn captured() u32 { return run(2, 1, 3); }
        \\export fn label() u32 { return run(3, 0, 3); }
        \\fn one(n: u32) u32 {
        \\    var w: u32 = 0;
        \\    generic(n, &w) catch |e| return code(e);
        \\    return 5;
        \\}
        \\export fn recursive() u32 { return one(0) * 1000 + one(1) * 100 + one(2) * 10 + one(6); }
    ;
    try tests.checkSource(&s, source, "pointer", 10204);
    try tests.checkSource(&s, source, "conditional", 9070808);
    try tests.checkSource(&s, source, "captured", 322);
    try tests.checkSource(&s, source, "label", 60302);
    try tests.checkSource(&s, source, "recursive", 3512);
}

test "a saved anyerror union keeps a dynamic error and its payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn other(n: u32) anyerror!void {
        \\    if (n == 1) return error.Mid;
        \\    if (n == 2) return error.Zed;
        \\    if (n == 3) return error.Low;
        \\}
        \\fn code(e: anyerror) u32 {
        \\    return if (e == error.Alpha) 1 else if (e == error.Zed) 2 else if (e == error.Mid) 3 else if (e == error.Low) 4 else 5;
        \\}
        \\fn pick(f: *const fn (u32) anyerror!void, n: u32) anyerror!u32 {
        \\    try f(n);
        \\    return 70 + n;
        \\}
        \\fn returned(f: *const fn (u32) anyerror!void, n: u32) u32 {
        \\    return pick(f, n) catch |e| code(e);
        \\}
        \\fn bound(f: *const fn (u32) anyerror!void, n: u32) u32 {
        \\    const v = pick(f, n);
        \\    if (v) |x| { return x; } else |e| { return code(e); }
        \\}
        \\fn joined(f: *const fn (u32) anyerror!void, n: u32) u32 {
        \\    const v: anyerror!u32 = if (f(n)) 60 + n else |e| e;
        \\    return v catch |e| code(e);
        \\}
        \\fn stored(f: *const fn (u32) anyerror!void, n: u32) u32 {
        \\    var v: anyerror!u32 = error.Alpha;
        \\    if (n != 2) v = if (f(n)) 50 + n else |e| e;
        \\    const copy = v;
        \\    v = 9;
        \\    return copy catch |e| code(e);
        \\}
        \\fn prongs(f: *const fn (u32) anyerror!void, n: u32) u32 {
        \\    const v = pick(f, n) catch |e| switch (e) { error.Mid => |x| code(x) + 10, else => |x| code(x) + 20 };
        \\    return v;
        \\}
        \\fn compared(f: *const fn (u32) anyerror!void, n: u32) u32 {
        \\    var v: anyerror!u32 = error.Mid;
        \\    v = pick(f, n);
        \\    return if (v == error.Mid) 1 else if (error.Zed != v) 2 else 3;
        \\}
        \\export fn handler() u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    return ((returned(f, 0) * 100 + returned(f, 1)) * 100 + returned(f, 2)) * 100 + returned(f, 3);
        \\}
        \\export fn saved() u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    return ((bound(f, 0) * 100 + bound(f, 1)) * 100 + bound(f, 2)) * 100 + bound(f, 3);
        \\}
        \\export fn join() u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    return ((joined(f, 0) * 100 + joined(f, 1)) * 100 + joined(f, 2)) * 100 + joined(f, 3);
        \\}
        \\export fn store() u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    return ((stored(f, 0) * 100 + stored(f, 1)) * 100 + stored(f, 2)) * 100 + stored(f, 3);
        \\}
        \\export fn compare() u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    return ((compared(f, 0) * 100 + compared(f, 1)) * 100 + compared(f, 2)) * 100 + compared(f, 3);
        \\}
        \\export fn capture() u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    return ((prongs(f, 0) * 100 + prongs(f, 1)) * 100 + prongs(f, 2)) * 100 + prongs(f, 3);
        \\}
    ;
    try tests.checkSource(&s, source, "handler", 70030204);
    try tests.checkSource(&s, source, "saved", 70030204);
    try tests.checkSource(&s, source, "join", 60030204);
    try tests.checkSource(&s, source, "store", 50030104);
    try tests.checkSource(&s, source, "capture", 70132224);
    try tests.checkSource(&s, source, "compare", 2010302);
}

test "a saved anyerror union keeps a 64-bit payload beside its error" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn other(n: u32) anyerror!void {
        \\    if (n == 1) return error.Mid;
        \\    if (n == 2) return error.Zed;
        \\}
        \\fn show(v: anyerror!u64) u32 {
        \\    return if (v) |x| @intCast(x >> 36) else |e| if (e == error.Alpha) 1 else if (e == error.Zed) 2 else 3;
        \\}
        \\fn pick(f: *const fn (u32) anyerror!void, n: u32) anyerror!u64 {
        \\    try f(n);
        \\    return @as(u64, 50 + n) << 36;
        \\}
        \\fn joined(f: *const fn (u32) anyerror!void, n: u32) u32 {
        \\    const v: anyerror!u64 = if (f(n)) 60 << 36 else |e| e;
        \\    return show(v);
        \\}
        \\fn copied(f: *const fn (u32) anyerror!void, n: u32) u32 {
        \\    var v: anyerror!u64 = pick(f, n);
        \\    const a = v;
        \\    v = 7 << 36;
        \\    const b = v;
        \\    v = error.Alpha;
        \\    return show(a) * 100 + show(b) * 10 + show(v);
        \\}
        \\fn cast(f: *const fn (u32) anyerror!void, n: u32) u32 {
        \\    var v: anyerror!f64 = error.Alpha;
        \\    if (n != 2) v = if (f(n)) @floatFromInt(n + 40) else |e| e;
        \\    return if (v) |x| @intFromFloat(x) else |e| if (e == error.Alpha) 1 else 3;
        \\}
        \\export fn joined_0() u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    return joined(f, 0);
        \\}
        \\export fn joined_1() u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    return joined(f, 1);
        \\}
        \\export fn joined_2() u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    return joined(f, 2);
        \\}
        \\export fn copied_0() u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    return copied(f, 0);
        \\}
        \\export fn copied_1() u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    return copied(f, 1);
        \\}
        \\export fn copied_2() u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    return copied(f, 2);
        \\}
        \\export fn cast_0() u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    return cast(f, 0);
        \\}
        \\export fn cast_1() u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    return cast(f, 1);
        \\}
        \\export fn cast_2() u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    return cast(f, 2);
        \\}
    ;
    try tests.checkSource(&s, source, "joined_0", 60);
    try tests.checkSource(&s, source, "joined_1", 3);
    try tests.checkSource(&s, source, "joined_2", 2);
    try tests.checkSource(&s, source, "copied_0", 5071);
    try tests.checkSource(&s, source, "copied_1", 371);
    try tests.checkSource(&s, source, "copied_2", 271);
    try tests.checkSource(&s, source, "cast_0", 40);
    try tests.checkSource(&s, source, "cast_1", 3);
    try tests.checkSource(&s, source, "cast_2", 1);
}

test "a value catch can sit inside an expression, an argument or a condition" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Set = error{ Mid, Zed, Low };
        \\fn closed(n: u32) Set!u32 {
        \\    if (n == 1) return error.Mid;
        \\    if (n == 2) return error.Zed;
        \\    return n + 40;
        \\}
        \\fn code(e: anyerror) u32 {
        \\    return if (e == error.Mid) 1 else if (e == error.Zed) 2 else if (e == error.Low) 3 else 9;
        \\}
        \\fn other(n: u32) anyerror!void {
        \\    if (n == 1) return error.Mid;
        \\    if (n == 2) return error.Zed;
        \\}
        \\fn pick(f: *const fn (u32) anyerror!void, n: u32) anyerror!u8 {
        \\    try f(n);
        \\    return 200;
        \\}
        \\fn twice(x: u32) u32 {
        \\    return x * 2;
        \\}
        \\var caught: u32 = 0;
        \\fn valued(n: u32) u32 {
        \\    return (closed(n) catch |e| code(e)) * 10 + 1;
        \\}
        \\fn dynamic(n: u32) u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    return twice(pick(f, n) catch |e| blk: {
        \\        caught += code(e);
        \\        break :blk 300 + code(e);
        \\    }) + caught;
        \\}
        \\fn skipped(n: u32) u32 {
        \\    if (n > 1 and (closed(n) catch |e| code(e)) == 2) return 5;
        \\    return 6;
        \\}
        \\export fn valuedOk() u32 {
        \\    return valued(0);
        \\}
        \\export fn valuedError() u32 {
        \\    return valued(2);
        \\}
        \\export fn dynamicOk() u32 {
        \\    return dynamic(0);
        \\}
        \\export fn dynamicError() u32 {
        \\    return dynamic(2);
        \\}
        \\export fn skippedError() u32 {
        \\    return skipped(1);
        \\}
        \\export fn reachedError() u32 {
        \\    return skipped(2);
        \\}
    ;
    try tests.checkSource(&s, source, "valuedOk", 401);
    try tests.checkSource(&s, source, "valuedError", 21);
    try tests.checkSource(&s, source, "dynamicOk", 400);
    try tests.checkSource(&s, source, "dynamicError", 606);
    try tests.checkSource(&s, source, "skippedError", 6);
    try tests.checkSource(&s, source, "reachedError", 5);
}

test "copies and arms of a closed error union keep their own errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Set = error{ Mid, Zed, Low };
        \\fn closed(n: u32) Set!u32 {
        \\    if (n == 1) return error.Mid;
        \\    if (n == 2) return error.Zed;
        \\    return n + 40;
        \\}
        \\fn code(e: anyerror) u32 {
        \\    return if (e == error.Mid) 1 else if (e == error.Zed) 2 else if (e == error.Low) 3 else 9;
        \\}
        \\fn show(v: Set!u32) u32 {
        \\    return v catch |e| code(e);
        \\}
        \\fn copied(n: u32) u32 {
        \\    var v = closed(n);
        \\    const a = v;
        \\    v = closed(n + 1);
        \\    const b = v;
        \\    v = error.Low;
        \\    return show(a) * 10000 + show(b) * 100 + show(v);
        \\}
        \\fn selected(n: u32) u32 {
        \\    const u: Set!u32 = closed(n);
        \\    const v: Set!u32 = if (n == 1) error.Low else u;
        \\    return show(v);
        \\}
        \\export fn copiedOk() u32 {
        \\    return copied(0);
        \\}
        \\export fn copiedErrors() u32 {
        \\    return copied(1);
        \\}
        \\export fn copiedLast() u32 {
        \\    return copied(2);
        \\}
        \\export fn selectedOk() u32 {
        \\    return selected(0);
        \\}
        \\export fn selectedNew() u32 {
        \\    return selected(1);
        \\}
        \\export fn selectedSaved() u32 {
        \\    return selected(2);
        \\}
    ;
    try tests.checkSource(&s, source, "copiedOk", 400103);
    try tests.checkSource(&s, source, "copiedErrors", 10203);
    try tests.checkSource(&s, source, "copiedLast", 24303);
    try tests.checkSource(&s, source, "selectedOk", 40);
    try tests.checkSource(&s, source, "selectedNew", 3);
    try tests.checkSource(&s, source, "selectedSaved", 2);
}

test "a value catch checks its handler against the enclosing parameter" {
    const prefix =
        \\const E = error{Mid};
        \\fn make(n: u32) E!u32 {
        \\    if (n == 1) return error.Mid;
        \\    return n;
        \\}
        \\fn note(e: E) void {
        \\    if (e == error.Mid) return;
        \\}
        \\fn narrow(x: u8) u32 {
        \\    return x;
        \\}
        \\
    ;
    for ([_]struct { []const u8, anyerror }{
        .{ "export fn start() u32 { return 1 + (make(1) catch |e| note(e)); }", error.UnsupportedBody },
        .{ "export fn start() u32 { return narrow(make(1) catch |e| blk: { note(e); break :blk 3; }); }", error.NarrowingReturn },
    }) |case| {
        const body, const expected = case;
        var s = Session.init(gpa);
        defer s.deinit();
        const source = try std.mem.concatWithSentinel(gpa, u8, &.{ prefix, body }, 0);
        defer gpa.free(source);
        try testing.expectError(expected, s.begin(source, "start"));
    }
}

test "a closed 64-bit union keeps its value when it joins an if" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Set = error{ Mid, Zed, Low };
        \\fn wide(n: u32) Set!u64 {
        \\    if (n == 1) return error.Mid;
        \\    if (n == 2) return error.Zed;
        \\    return @as(u64, n + 40) << 36;
        \\}
        \\fn code(e: anyerror) u32 {
        \\    return if (e == error.Mid) 1 else if (e == error.Zed) 2 else if (e == error.Low) 3 else 9;
        \\}
        \\fn show(v: Set!u64) u32 {
        \\    const x = v catch |e| return code(e);
        \\    return @intCast(x >> 36);
        \\}
        \\fn arm(n: u32) u32 {
        \\    var u = wide(n);
        \\    const v: Set!u64 = if (n == 1) error.Low else u;
        \\    u = 7 << 36;
        \\    return show(v) * 100 + show(u);
        \\}
        \\fn first(n: u32) u32 {
        \\    var u = wide(n);
        \\    const v = if (n == 0) u else wide(n + 1);
        \\    u = 7 << 36;
        \\    return show(v) * 100 + show(u);
        \\}
        \\fn writes(n: u32) u32 {
        \\    var k: u32 = 1;
        \\    const v: Set!u64 = if (n == 1) blk: {
        \\        k += 4;
        \\        break :blk error.Low;
        \\    } else wide(n);
        \\    return show(v) * 100 + k;
        \\}
        \\export fn armOk() u32 {
        \\    return arm(0);
        \\}
        \\export fn armNew() u32 {
        \\    return arm(1);
        \\}
        \\export fn armSaved() u32 {
        \\    return arm(2);
        \\}
        \\export fn firstOk() u32 {
        \\    return first(0);
        \\}
        \\export fn firstError() u32 {
        \\    return first(1);
        \\}
        \\export fn writesNew() u32 {
        \\    return writes(1);
        \\}
        \\export fn writesSaved() u32 {
        \\    return writes(2);
        \\}
    ;
    try tests.checkSource(&s, source, "armOk", 4007);
    try tests.checkSource(&s, source, "armNew", 307);
    try tests.checkSource(&s, source, "armSaved", 207);
    try tests.checkSource(&s, source, "firstOk", 4007);
    try tests.checkSource(&s, source, "firstError", 207);
    try tests.checkSource(&s, source, "writesNew", 305);
    try tests.checkSource(&s, source, "writesSaved", 201);
}

test "a catch handler can supply a bool or an optional" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Set = error{ Mid, Zed };
        \\fn flag(n: u32) Set!bool {
        \\    if (n == 1) return error.Mid;
        \\    if (n == 2) return error.Zed;
        \\    return n == 0;
        \\}
        \\fn number(n: u32) Set!u32 {
        \\    if (n == 1) return error.Mid;
        \\    if (n == 2) return error.Zed;
        \\    return n + 40;
        \\}
        \\fn code(e: Set) u32 {
        \\    return if (e == error.Mid) 1 else 2;
        \\}
        \\fn invert(x: bool) bool {
        \\    return !x;
        \\}
        \\fn condition(n: u32) u32 {
        \\    if (flag(n) catch |e| switch (e) {
        \\        error.Mid => true,
        \\        else => |x| x == error.Mid,
        \\    }) return 5;
        \\    return 6;
        \\}
        \\fn argument(n: u32) u32 {
        \\    return if (invert(flag(n) catch |e| switch (e) {
        \\        error.Mid => false,
        \\        error.Zed => true,
        \\    })) 7 else 8;
        \\}
        \\fn optional(n: u32) u32 {
        \\    var k: u32 = 1;
        \\    const x: ?u32 = number(n) catch |e| blk: {
        \\        k += code(e);
        \\        if (e == error.Zed) break :blk null;
        \\        break :blk code(e) + 20;
        \\    };
        \\    return (x orelse 9) * 10 + k;
        \\}
        \\fn typed(n: u32) u32 {
        \\    const x: u32 = number(n) catch |e| code(e);
        \\    const y: ?u32 = number(n + 1) catch |e| code(e);
        \\    return x * 100 + (y orelse 9);
        \\}
        \\export fn conditionOk() u32 {
        \\    return condition(0);
        \\}
        \\export fn conditionTrue() u32 {
        \\    return condition(1);
        \\}
        \\export fn conditionFalse() u32 {
        \\    return condition(2);
        \\}
        \\export fn argumentFalse() u32 {
        \\    return argument(1);
        \\}
        \\export fn argumentTrue() u32 {
        \\    return argument(2);
        \\}
        \\export fn optionalOk() u32 {
        \\    return optional(0);
        \\}
        \\export fn optionalValue() u32 {
        \\    return optional(1);
        \\}
        \\export fn optionalNull() u32 {
        \\    return optional(2);
        \\}
        \\export fn typedOk() u32 {
        \\    return typed(0);
        \\}
        \\export fn typedErrors() u32 {
        \\    return typed(1);
        \\}
    ;
    try tests.checkSource(&s, source, "conditionOk", 5);
    try tests.checkSource(&s, source, "conditionTrue", 5);
    try tests.checkSource(&s, source, "conditionFalse", 6);
    try tests.checkSource(&s, source, "argumentFalse", 7);
    try tests.checkSource(&s, source, "argumentTrue", 8);
    try tests.checkSource(&s, source, "optionalOk", 401);
    try tests.checkSource(&s, source, "optionalValue", 212);
    try tests.checkSource(&s, source, "optionalNull", 93);
    try tests.checkSource(&s, source, "typedOk", 4001);
    try tests.checkSource(&s, source, "typedErrors", 102);
}

test "an if arm cannot widen a union's error set or payload" {
    const prefix =
        \\const Wide = error{ Mid, Zed, Low };
        \\const Named = error{ Mid, Zed };
        \\fn make(comptime T: type, n: u32) Wide!T {
        \\    if (n == 1) return error.Low;
        \\    return 40;
        \\}
        \\
    ;
    for ([_][]const u8{
        "fn use(n: u32) u32 { const u: Wide!u32 = make(u32, n); const v: Named!u32 = if (n == 1) error.Mid else u; return v catch 3; } export fn start() u32 { return use(1); }",
        "fn use(n: u32) u64 { const u: Wide!u64 = make(u64, n); const v: Named!u64 = if (n == 1) error.Mid else u; return v catch 3; } export fn start() u64 { return use(1); }",
        "fn use(n: u32) u32 { const u: Wide!u64 = make(u64, n); const v: Wide!u32 = if (n == 1) error.Mid else u; return v catch 3; } export fn start() u32 { return use(1); }",
    }) |body| {
        var s = Session.init(gpa);
        defer s.deinit();
        const source = try std.mem.concatWithSentinel(gpa, u8, &.{ prefix, body }, 0);
        defer gpa.free(source);
        try testing.expectError(error.TypeMismatch, s.begin(source, "start"));
    }
}

test "a catch switch joins the locals its prongs write" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Set = error{ Mid, Zed, Low };
        \\fn flag(n: u32) Set!bool {
        \\    if (n == 1) return error.Mid;
        \\    if (n == 2) return error.Zed;
        \\    if (n == 3) return error.Low;
        \\    return n == 0;
        \\}
        \\fn invert(x: bool) bool {
        \\    return !x;
        \\}
        \\fn condition(n: u32) u32 {
        \\    var k: u32 = 1;
        \\    if (flag(n) catch |e| switch (e) {
        \\        error.Mid => blk: {
        \\            k += 4;
        \\            break :blk true;
        \\        },
        \\        error.Zed => return k + 70,
        \\        else => blk: {
        \\            k += 2;
        \\            break :blk k == 1;
        \\        },
        \\    }) k *= 10;
        \\    return k;
        \\}
        \\fn argument(n: u32) u32 {
        \\    var k: u32 = 1;
        \\    const x = invert(flag(n) catch |e| switch (e) {
        \\        error.Mid => false,
        \\        error.Zed, error.Low => blk: {
        \\            k = k * 3 + n;
        \\            break :blk k > 5;
        \\        },
        \\    });
        \\    return k * 10 + @intFromBool(x);
        \\}
        \\fn loop(n: u32) u32 {
        \\    var k: u32 = 1;
        \\    var i: u32 = 0;
        \\    while (flag(n + i) catch |e| switch (e) {
        \\        error.Mid => blk: {
        \\            k += 4;
        \\            break :blk k < 9;
        \\        },
        \\        else => |x| blk: {
        \\            k += 2;
        \\            break :blk x == error.Zed;
        \\        },
        \\    }) : (i += 1) {
        \\        if (k == 7) break;
        \\        k += 1;
        \\    }
        \\    return i * 100 + k;
        \\}
        \\export fn conditionOk() u32 {
        \\    return condition(0);
        \\}
        \\export fn conditionTrue() u32 {
        \\    return condition(1);
        \\}
        \\export fn conditionReturns() u32 {
        \\    return condition(2);
        \\}
        \\export fn conditionFalse() u32 {
        \\    return condition(3);
        \\}
        \\export fn argumentOk() u32 {
        \\    return argument(0);
        \\}
        \\export fn argumentPlain() u32 {
        \\    return argument(1);
        \\}
        \\export fn argumentWrites() u32 {
        \\    return argument(3);
        \\}
        \\export fn loopFails() u32 {
        \\    return loop(0);
        \\}
        \\export fn loopFailsLate() u32 {
        \\    return loop(2);
        \\}
        \\export fn loopFailsFirst() u32 {
        \\    return loop(3);
        \\}
    ;
    try tests.checkSource(&s, source, "conditionOk", 10);
    try tests.checkSource(&s, source, "conditionTrue", 50);
    try tests.checkSource(&s, source, "conditionReturns", 71);
    try tests.checkSource(&s, source, "conditionFalse", 3);
    try tests.checkSource(&s, source, "argumentOk", 10);
    try tests.checkSource(&s, source, "argumentPlain", 11);
    try tests.checkSource(&s, source, "argumentWrites", 60);
    try tests.checkSource(&s, source, "loopFails", 312);
    try tests.checkSource(&s, source, "loopFailsLate", 106);
    try tests.checkSource(&s, source, "loopFailsFirst", 3);
}

test "a loop keeps what its failing test wrote" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn plain(n: u32) u32 {
        \\    var k: u32 = 1;
        \\    var i: u32 = 0;
        \\    while (blk: {
        \\        k += 2;
        \\        break :blk k < n;
        \\    }) i += 1;
        \\    return i * 100 + k;
        \\}
        \\fn broken(n: u32) u32 {
        \\    var k: u32 = 1;
        \\    var i: u32 = 0;
        \\    while (i < 9 and blk: {
        \\        k += 2;
        \\        break :blk k < n;
        \\    }) {
        \\        i += 1;
        \\        if (i == 3) break;
        \\    }
        \\    return i * 100 + k;
        \\}
        \\fn nested(n: u32) u32 {
        \\    var k: u32 = 1;
        \\    for (0..3) |i| {
        \\        while (switch (k % 4) {
        \\            1 => blk: {
        \\                k += n;
        \\                break :blk true;
        \\            },
        \\            2 => k < 9,
        \\            else => blk: {
        \\                k += 1;
        \\                break :blk false;
        \\            },
        \\        }) k += 1;
        \\        k += @intCast(i);
        \\    }
        \\    return k;
        \\}
        \\fn labels(n: u32) u32 {
        \\    var k: u32 = 1;
        \\    var i: u32 = 0;
        \\    for (0..5) |q| {
        \\        const hit = q < 4 and blk: {
        \\            k += 1;
        \\            break :blk q == n;
        \\        };
        \\        if (hit) i = k;
        \\    }
        \\    return i * 100 + k;
        \\}
        \\fn read(n: u32) error{Bad}!bool {
        \\    return if (n == 2) error.Bad else n < 5;
        \\}
        \\fn chosen(n: u32) u32 {
        \\    var k: u32 = 1;
        \\    var i: u32 = 0;
        \\    while (if (i + n == 3) blk: {
        \\        k += 4;
        \\        break :blk n != 3;
        \\    } else i < 2) i += 1;
        \\    return i * 100 + k;
        \\}
        \\fn caught(n: u32) u32 {
        \\    var k: u32 = 1;
        \\    var i: u32 = 0;
        \\    while (read(n + i) catch blk: {
        \\        k += 4;
        \\        break :blk n == 1;
        \\    }) i += 1;
        \\    return i * 100 + k;
        \\}
        \\fn first(n: u32) u32 {
        \\    var last: u32 = undefined;
        \\    var i: u32 = 0;
        \\    while (blk: {
        \\        last = i * 3;
        \\        break :blk last < n;
        \\    }) i += 1;
        \\    return i * 100 + last;
        \\}
        \\export fn chosenFails() u32 {
        \\    return chosen(3);
        \\}
        \\export fn chosenWrites() u32 {
        \\    return chosen(1);
        \\}
        \\export fn caughtFails() u32 {
        \\    return caught(2);
        \\}
        \\export fn caughtWrites() u32 {
        \\    return caught(1);
        \\}
        \\export fn firstWrites() u32 {
        \\    return first(7);
        \\}
        \\export fn plainFails() u32 {
        \\    return plain(8);
        \\}
        \\export fn plainFailsFirst() u32 {
        \\    return plain(2);
        \\}
        \\export fn brokenFails() u32 {
        \\    return broken(6);
        \\}
        \\export fn brokenBreaks() u32 {
        \\    return broken(50);
        \\}
        \\export fn nestedTwo() u32 {
        \\    return nested(2);
        \\}
        \\export fn nestedFive() u32 {
        \\    return nested(5);
        \\}
        \\export fn labelsHit() u32 {
        \\    return labels(3);
        \\}
    ;
    try tests.checkSource(&s, source, "chosenFails", 5);
    try tests.checkSource(&s, source, "chosenWrites", 305);
    try tests.checkSource(&s, source, "caughtFails", 5);
    try tests.checkSource(&s, source, "caughtWrites", 405);
    try tests.checkSource(&s, source, "firstWrites", 309);
    try tests.checkSource(&s, source, "plainFails", 309);
    try tests.checkSource(&s, source, "plainFailsFirst", 3);
    try tests.checkSource(&s, source, "brokenFails", 207);
    try tests.checkSource(&s, source, "brokenBreaks", 307);
    try tests.checkSource(&s, source, "nestedTwo", 12);
    try tests.checkSource(&s, source, "nestedFive", 12);
    try tests.checkSource(&s, source, "labelsHit", 505);
}

test "handlers and loop tests that write locals still check each prong" {
    const prefix =
        \\const Set = error{ Mid, Zed };
        \\fn flag(n: u32) Set!bool {
        \\    if (n == 1) return error.Mid;
        \\    if (n == 2) return error.Zed;
        \\    return n == 0;
        \\}
        \\fn number(n: u32) Set!u32 {
        \\    return if (n == 1) error.Mid else n;
        \\}
        \\export fn start() u32 {
        \\    var k: u32 = 1;
        \\
    ;
    var valid = Session.init(gpa);
    defer valid.deinit();
    try tests.checkSource(&valid, prefix ++ "if (flag(k) catch |e| switch (e) { error.Mid => blk: { k += 1; break :blk true; }, error.Zed => true }) return k + 7; return k; }", "start", 9);
    for ([_][]const u8{
        "if (flag(k) catch |e| switch (e) { error.Mid => blk: { k += 1; break :blk 3; }, error.Zed => true }) return 9;",
        "if (flag(k) catch |e| switch (e) { error.Mid => blk: { k += 1; break :blk true; } }) return 9;",
        "if (flag(k) catch |e| switch (e) { error.Mid => blk: { k += 1; break :blk true; }, error.Mid => false, else => true }) return 9;",
        "if (flag(k) catch |e| switch (e) { error.Low => blk: { k += 1; break :blk true; }, else => true }) return 9;",
        "if (number(k) catch |e| switch (e) { error.Mid => blk: { k += 1; break :blk 4; }, error.Zed => 5 }) return 9;",
        "while (blk: { k += 1; break :blk k; }) k += 1;",
        "const c: u32 = 1; while (blk: { c += 1; break :blk k < 4; }) k += 1;",
        "var w: u64 = 1; while (blk: { w += 1; k += w; break :blk k < 4; }) k += 1;",
    }) |body| {
        var s = Session.init(gpa);
        defer s.deinit();
        const source = try std.mem.concatWithSentinel(gpa, u8, &.{ prefix, body, " return k; }" }, 0);
        defer gpa.free(source);
        if (s.begin(source, "start")) |_| return error.TestExpectedError else |_| {}
    }
}

test "a return in the right operand of and or or leaves an inline function" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = error{ Mid, Zed };
        \\var cleaned: u32 = 0;
        \\inline fn optional(n: u32) ?u32 {
        \\    var k: u32 = n;
        \\    defer cleaned += k;
        \\    if (n > 1 and blk: {
        \\        k += 1;
        \\        if (k == 3) return k + 40;
        \\        if (k == 4) return null;
        \\        break :blk k > 5;
        \\    }) k += 100;
        \\    return k;
        \\}
        \\inline fn failing(n: u32) E!u32 {
        \\    var k: u32 = n;
        \\    if (n > 3 or blk: {
        \\        k += 1;
        \\        if (k == 2) return k + 40;
        \\        if (k == 3) return error.Zed;
        \\        break :blk k == 4;
        \\    }) k += 100;
        \\    return k;
        \\}
        \\inline fn nothing(n: u32, out: *u32) void {
        \\    defer out.* += 1;
        \\    const stop = n > 0 and (n > 4 or (if (n == 2) return else n == 3));
        \\    out.* += if (stop) 10 else 20;
        \\}
        \\inline fn wide(n: u32) u64 {
        \\    const hit = n > 1 and (if (n == 2) return 0x500000003 else n == 3);
        \\    return if (hit) 0x700000001 else n;
        \\}
        \\fn saved(n: u32) u32 {
        \\    return failing(n) catch |e| if (e == error.Zed) 7 else 8;
        \\}
        \\fn cleanup(n: u32) u32 {
        \\    cleaned = 0;
        \\    const got = optional(n) orelse 9;
        \\    return cleaned * 1000 + got;
        \\}
        \\fn empty(n: u32) u32 {
        \\    var k: u32 = 0;
        \\    nothing(n, &k);
        \\    return k;
        \\}
        \\fn folded(n: u32) u32 {
        \\    const got = wide(n);
        \\    return @truncate(got ^ (got >> 32));
        \\}
        \\export fn optionalSkips() u32 {
        \\    return cleanup(1);
        \\}
        \\export fn optionalReturns() u32 {
        \\    return cleanup(2);
        \\}
        \\export fn optionalNull() u32 {
        \\    return cleanup(3);
        \\}
        \\export fn optionalFalse() u32 {
        \\    return cleanup(4);
        \\}
        \\export fn optionalTrue() u32 {
        \\    return cleanup(5);
        \\}
        \\export fn failingFalse() u32 {
        \\    return saved(0) + saved(9);
        \\}
        \\export fn failingReturns() u32 {
        \\    return saved(1);
        \\}
        \\export fn failingFails() u32 {
        \\    return saved(2);
        \\}
        \\export fn failingTrue() u32 {
        \\    return saved(3);
        \\}
        \\export fn nothingReturns() u32 {
        \\    return empty(2);
        \\}
        \\export fn nothingContinues() u32 {
        \\    return empty(3) * 100 + empty(4);
        \\}
        \\export fn wideReturns() u32 {
        \\    return folded(2);
        \\}
        \\export fn wideContinues() u32 {
        \\    return folded(3) * 100 + folded(1);
        \\}
    ;
    try tests.checkSource(&s, source, "optionalSkips", 1001);
    try tests.checkSource(&s, source, "optionalReturns", 3043);
    try tests.checkSource(&s, source, "optionalNull", 4009);
    try tests.checkSource(&s, source, "optionalFalse", 5005);
    try tests.checkSource(&s, source, "optionalTrue", 106106);
    try tests.checkSource(&s, source, "failingFalse", 110);
    try tests.checkSource(&s, source, "failingReturns", 42);
    try tests.checkSource(&s, source, "failingFails", 7);
    try tests.checkSource(&s, source, "failingTrue", 104);
    try tests.checkSource(&s, source, "nothingReturns", 1);
    try tests.checkSource(&s, source, "nothingContinues", 1121);
    try tests.checkSource(&s, source, "wideReturns", 6);
    try tests.checkSource(&s, source, "wideContinues", 601);
}

test "a loop test in an inline function can try and return" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = error{ Mid, Low };
        \\fn number(n: u32) E!u32 {
        \\    if (n == 5) return error.Mid;
        \\    if (n == 9) return error.Low;
        \\    return n;
        \\}
        \\inline fn tried(n: u32) E!u32 {
        \\    var k: u32 = n;
        \\    var i: u32 = 0;
        \\    while (blk: {
        \\        k += 1;
        \\        break :blk try number(k) < 8;
        \\    }) : (i += 1) {
        \\        if (i == 2) break;
        \\    } else k += 50;
        \\    return i * 100 + k;
        \\}
        \\inline fn returned(n: u32) ?u32 {
        \\    var k: u32 = n;
        \\    var i: u32 = 0;
        \\    while (i < 3 and blk: {
        \\        k += 2;
        \\        if (k == 5) return k + i * 10;
        \\        if (k == 8) return null;
        \\        break :blk k != 7;
        \\    }) i += 1;
        \\    return i * 100 + k;
        \\}
        \\inline fn wide(n: u32) E!u64 {
        \\    var k: u64 = n;
        \\    while (blk: {
        \\        k = k * 3 + 1;
        \\        if (k == 13) return k << 32;
        \\        break :blk try number(@truncate(k)) < 40;
        \\    }) k += 1;
        \\    return k;
        \\}
        \\inline fn body(n: u32) E!u32 {
        \\    var k: u32 = n;
        \\    for (0..3) |i| {
        \\        if (k > 1 and try number(k) < 8) k += 2;
        \\        k += @intCast(i);
        \\    }
        \\    return k;
        \\}
        \\fn in_body(n: u32) u32 {
        \\    return body(n) catch |e| if (e == error.Mid) 1 else 2;
        \\}
        \\fn error_code(n: u32) u32 {
        \\    return tried(n) catch |e| if (e == error.Mid) 1 else 2;
        \\}
        \\fn folded(n: u32) u32 {
        \\    const got = wide(n) catch return 3;
        \\    return @truncate(got ^ (got >> 32));
        \\}
        \\export fn triedBreaks() u32 {
        \\    return error_code(0);
        \\}
        \\export fn triedFails() u32 {
        \\    return error_code(3);
        \\}
        \\export fn triedElse() u32 {
        \\    return error_code(7);
        \\}
        \\export fn triedFailsFirst() u32 {
        \\    return error_code(8);
        \\}
        \\export fn returnedLater() u32 {
        \\    return returned(1) orelse 9;
        \\}
        \\export fn returnedFirst() u32 {
        \\    return returned(3) orelse 9;
        \\}
        \\export fn returnedNull() u32 {
        \\    return returned(2) orelse 9;
        \\}
        \\export fn returnedEnds() u32 {
        \\    return returned(5) orelse 9;
        \\}
        \\export fn returnedRuns() u32 {
        \\    return returned(10) orelse 9;
        \\}
        \\export fn bodyRuns() u32 {
        \\    return in_body(0) * 100 + in_body(6);
        \\}
        \\export fn bodyFails() u32 {
        \\    return in_body(3);
        \\}
        \\export fn bodyFailsLater() u32 {
        \\    return in_body(4) * 100 + in_body(2);
        \\}
        \\export fn wideReturns() u32 {
        \\    return folded(4);
        \\}
        \\export fn wideLater() u32 {
        \\    return folded(1);
        \\}
        \\export fn wideEnds() u32 {
        \\    return folded(20);
        \\}
    ;
    try tests.checkSource(&s, source, "triedBreaks", 203);
    try tests.checkSource(&s, source, "triedFails", 1);
    try tests.checkSource(&s, source, "triedElse", 58);
    try tests.checkSource(&s, source, "triedFailsFirst", 2);
    try tests.checkSource(&s, source, "returnedLater", 15);
    try tests.checkSource(&s, source, "returnedFirst", 5);
    try tests.checkSource(&s, source, "returnedNull", 9);
    try tests.checkSource(&s, source, "returnedEnds", 7);
    try tests.checkSource(&s, source, "returnedRuns", 316);
    try tests.checkSource(&s, source, "bodyRuns", 302);
    try tests.checkSource(&s, source, "bodyFails", 1);
    try tests.checkSource(&s, source, "bodyFailsLater", 211);
    try tests.checkSource(&s, source, "wideReturns", 13);
    try tests.checkSource(&s, source, "wideLater", 52);
    try tests.checkSource(&s, source, "wideEnds", 61);
}

test "returns inside a test are still checked" {
    const prefix =
        \\const E = error{ Mid, Low };
        \\fn number(n: u32) E!u32 {
        \\    return if (n == 5) error.Mid else n;
        \\}
        \\inline fn plain(n: u32) u32 {
        \\    return n;
        \\}
        \\
    ;
    const main = " return k; } export fn start() u32 { return run(4) catch 42; }";
    var valid = Session.init(gpa);
    defer valid.deinit();
    try tests.checkSource(&valid, prefix ++ "inline fn run(n: u32) error{Mid}!u32 { var k: u32 = n; while (k < 9 and blk: { k += 1; if (k == 5) return error.Mid; break :blk true; }) k += 1;" ++ main, "start", 42);
    for ([_]struct { []const u8, anyerror }{
        .{ "E!u32 { var k: u32 = n; while (blk: { k += 1; if (k == 5) return true; break :blk k < 9; }) k += 1;", error.UnsupportedExpression },
        .{ "E!u32 { var k: u32 = n; while (blk: { k += 1; if (k == 5) return; break :blk k < 9; }) k += 1;", error.TypeMismatch },
        .{ "error{Mid}!u32 { var k: u32 = n; while (blk: { k += 1; if (k == 5) return error.Low; break :blk k < 9; }) k += 1;", error.TypeMismatch },
        .{ "error{Mid}!u32 { var k: u32 = n; while (blk: { k += 1; break :blk try number(k) < 9; }) k += 1;", error.TypeMismatch },
        .{ "E!u32 { var k: u32 = n; while (blk: { k += 1; break :blk try number(k); }) k += 1;", error.UnsupportedCondition },
        .{ "E!u32 { var k: u32 = n; while (blk: { k += 1; break :blk try plain(k) < 9; }) k += 1;", error.TypeMismatch },
        .{ "E!u32 { const c: u32 = n; var k: u32 = n; while (blk: { c += 1; break :blk try number(k) < 9; }) k += 1;", error.UnsupportedBody },
        .{ "E!u32 { var k: u32 = n; if (n > 1 and blk: { k += 1; if (k == 5) return true; break :blk k < 9; }) k += 1;", error.UnsupportedExpression },
        .{ "error{Mid}!u32 { var k: u32 = n; if (n > 9 or blk: { k += 1; if (k == 5) return error.Low; break :blk k < 9; }) k += 1;", error.TypeMismatch },
        .{ "E!u32 { var k: u32 = n; if (n > 1 and blk: { k += 1; if (k == 5) return k; break :blk k; }) k += 1;", error.UnsupportedCondition },
    }) |case| {
        var s = Session.init(gpa);
        defer s.deinit();
        const source = try std.mem.concatWithSentinel(gpa, u8, &.{ prefix, "inline fn run(n: u32) ", case[0], main }, 0);
        defer gpa.free(source);
        try testing.expectError(case[1], s.begin(source, "start"));
    }
}

test "a return as the right operand is still checked" {
    const prefix =
        \\const E = error{ Mid, Low };
        \\fn number(n: u32) E!u32 {
        \\    return if (n == 5) error.Mid else n;
        \\}
        \\export fn start() u32 {
        \\    return run(4) catch 42;
        \\}
        \\fn run(n: u32)
    ;
    var valid = Session.init(gpa);
    defer valid.deinit();
    try tests.checkSource(&valid, prefix ++ " error{Mid}!u32 { _ = n < 1 or return error.Mid; return n; }", "start", 42);
    for ([_]struct { []const u8, anyerror }{
        .{ "E!u32 { _ = n > 1 and return true;", error.UnsupportedExpression },
        .{ "E!u32 { _ = n < 1 or return;", error.TypeMismatch },
        .{ "E!u32 { const w: u64 = n; _ = n > 1 and return w;", error.NarrowingReturn },
        .{ "E!u32 { _ = n < 9 or return error.Other;", error.TypeMismatch },
        .{ "error{Mid}!u32 { _ = n > 1 and return number(n);", error.TypeMismatch },
        .{ "error{Mid}!u32 { _ = n < 1 or return try number(n);", error.TypeMismatch },
        .{ "E!u32 { _ = n and return n;", error.UnsupportedCondition },
        .{ "E!u32 { const t: u32 = n > 1 and return n; _ = t;", error.UnsupportedExpression },
    }) |case| {
        var s = Session.init(gpa);
        defer s.deinit();
        const source = try std.mem.concatWithSentinel(gpa, u8, &.{ prefix, " ", case[0], " return n; }" }, 0);
        defer gpa.free(source);
        try testing.expectError(case[1], s.begin(source, "start"));
    }
}

test "a union compares its dynamic error with a named one" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn other(n: u32) anyerror!void {
        \\    if (n == 1) return error.Mid;
        \\    if (n == 2) return error.Zed;
        \\}
        \\fn pick(f: *const fn (u32) anyerror!void, n: u32) anyerror!u32 {
        \\    try f(n);
        \\    return n;
        \\}
        \\fn compare(n: u32) u32 {
        \\    var f: *const fn (u32) anyerror!void = &other;
        \\    _ = &f;
        \\    var v: anyerror!u32 = error.Alpha;
        \\    v = if (f(n)) n else |e| e;
        \\    const called: u32 = if (pick(f, n) == error.Zed) 1 else 0;
        \\    const saved: u32 = if (v == error.Zed) 1 else 0;
        \\    const reversed: u32 = if (error.Mid != v) 1 else 0;
        \\    return called * 100 + saved * 10 + reversed;
        \\}
        \\export fn success() u32 {
        \\    return compare(0);
        \\}
        \\export fn different() u32 {
        \\    return compare(1);
        \\}
        \\export fn equal() u32 {
        \\    return compare(2);
        \\}
    ;
    try tests.checkSource(&s, source, "success", 1);
    try tests.checkSource(&s, source, "different", 0);
    try tests.checkSource(&s, source, "equal", 111);
}

test "an error union argument can be saved, returned and caught" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn code(e: anyerror) u32 {
        \\    return if (e == error.Zed) 2 else if (e == error.Mid) 3 else 8;
        \\}
        \\fn make(n: u32) anyerror!u64 {
        \\    if (n == 1) return error.Zed;
        \\    if (n == 2) return error.Mid;
        \\    return 60 << 36;
        \\}
        \\fn show(v: anyerror!u64) u32 {
        \\    const x = v catch |e| return code(e);
        \\    return @intCast(x >> 36);
        \\}
        \\fn forward(v: anyerror!u64) anyerror!u64 {
        \\    return v;
        \\}
        \\fn propagate(v: anyerror!u64) anyerror!u64 {
        \\    return try v + (1 << 36);
        \\}
        \\fn save(v: anyerror!u64) u32 {
        \\    var w = v;
        \\    const before = show(w);
        \\    w = error.Low;
        \\    return before * 1000 + show(v) * 10 + show(w);
        \\}
        \\fn prong(v: anyerror!u64) u64 {
        \\    return v catch |e| switch (e) {
        \\        error.Zed => |x| code(x) + 10,
        \\        else => |x| code(x) + 20,
        \\    };
        \\}
        \\fn select(v: anyerror!u64, n: u32) u32 {
        \\    const w = if (n == 1) v else make(2);
        \\    return show(w);
        \\}
        \\const Named = error{ Mid, Zed };
        \\fn closed(v: Named!u64) u32 {
        \\    const x = v catch |e| switch (e) {
        \\        error.Mid => return 11,
        \\        error.Zed => return 12,
        \\    };
        \\    return @intCast(x >> 36);
        \\}
        \\fn named(n: u32) Named!u64 {
        \\    if (n == 1) return error.Zed;
        \\    return 70 << 36;
        \\}
        \\fn empty(v: anyerror!void) u32 {
        \\    v catch |e| return code(e);
        \\    return 9;
        \\}
        \\export fn forward_ok() u32 {
        \\    return show(forward(make(0)));
        \\}
        \\export fn forward_error() u32 {
        \\    return show(forward(make(1)));
        \\}
        \\export fn propagate_ok() u32 {
        \\    return show(propagate(make(0)));
        \\}
        \\export fn propagate_error() u32 {
        \\    return show(propagate(make(2)));
        \\}
        \\export fn save_ok() u32 {
        \\    return save(make(0));
        \\}
        \\export fn save_error() u32 {
        \\    return save(make(1));
        \\}
        \\export fn prong_named() u32 {
        \\    return @intCast(prong(make(1)));
        \\}
        \\export fn prong_other() u32 {
        \\    return @intCast(prong(make(2)));
        \\}
        \\export fn select_argument() u32 {
        \\    return select(make(1), 1);
        \\}
        \\export fn select_call() u32 {
        \\    return select(make(1), 0);
        \\}
        \\export fn closed_ok() u32 {
        \\    return closed(named(0));
        \\}
        \\export fn closed_error() u32 {
        \\    return closed(named(1));
        \\}
        \\export fn empty_ok() u32 {
        \\    return empty({});
        \\}
        \\export fn empty_error() u32 {
        \\    return empty(error.Mid);
        \\}
    ;
    try tests.checkSource(&s, source, "forward_ok", 60);
    try tests.checkSource(&s, source, "forward_error", 2);
    try tests.checkSource(&s, source, "propagate_ok", 61);
    try tests.checkSource(&s, source, "propagate_error", 3);
    try tests.checkSource(&s, source, "save_ok", 60608);
    try tests.checkSource(&s, source, "save_error", 2028);
    try tests.checkSource(&s, source, "prong_named", 12);
    try tests.checkSource(&s, source, "prong_other", 23);
    try tests.checkSource(&s, source, "select_argument", 2);
    try tests.checkSource(&s, source, "select_call", 3);
    try tests.checkSource(&s, source, "closed_ok", 70);
    try tests.checkSource(&s, source, "closed_error", 12);
    try tests.checkSource(&s, source, "empty_ok", 9);
    try tests.checkSource(&s, source, "empty_error", 3);
}

test "an error union argument keeps its error set and payload type" {
    const prefix =
        \\const Named = error{ Mid, Zed };
        \\fn make(n: u32) anyerror!u64 {
        \\    if (n == 1) return error.Zed;
        \\    return 80;
        \\}
        \\
    ;
    for ([_][]const u8{
        "fn use(v: anyerror!u64) Named!u64 { return v; } export fn start() u64 { return use(make(1)) catch 0; }",
        "fn use(v: anyerror!u64) Named!u64 { return try v; } export fn start() u64 { return use(make(1)) catch 0; }",
        "fn use(v: anyerror!u64) anyerror!u32 { return v; } export fn start() u32 { return use(make(1)) catch 0; }",
        "fn use(v: Named!u64) u64 { return v catch 0; } export fn start() u64 { return use(make(1)); }",
        "fn use(v: anyerror!void) u32 { v catch return 1; return 2; } export fn start() u32 { return use(make(0)); }",
        "fn use(v: anyerror!u64, w: anyerror!u64) bool { return v == w; } export fn start() u32 { return @intFromBool(use(make(1), make(0))); }",
    }) |body| {
        var s = Session.init(gpa);
        defer s.deinit();
        const source = try std.mem.concatWithSentinel(gpa, u8, &.{ prefix, body }, 0);
        defer gpa.free(source);
        try testing.expectError(error.TypeMismatch, s.begin(source, "start"));
    }
}

test "a loop handler knows an error name that a later store adds" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn code(e: anyerror) u32 {
        \\    return switch (e) {
        \\        error.Alpha => 1,
        \\        error.Zed => 2,
        \\        error.Low => 3,
        \\        else => 8,
        \\    };
        \\}
        \\export fn name() u32 {
        \\    var v: anyerror!u32 = error.Alpha;
        \\    var r: u32 = 0;
        \\    for (0..3) |i| {
        \\        if (v) |x| { r = r * 10 + x; } else |e| { r = r * 10 + code(e); }
        \\        v = if (i == 0) error.Zed else 5;
        \\    }
        \\    return r;
        \\}
        \\export fn prong() u32 {
        \\    var v: anyerror!u64 = error.Alpha;
        \\    var r: u32 = 0;
        \\    for (0..3) |i| {
        \\        if (v) |x| { r += @intCast(x >> 36); } else |e| switch (e) {
        \\            error.Zed => r = r * 10 + 6,
        \\            else => |x| r = r * 10 + code(x),
        \\        }
        \\        if (i == 0) v = error.Low;
        \\        if (i == 1) v = error.Zed;
        \\    }
        \\    return r;
        \\}
        \\export fn nested() u32 {
        \\    var v: anyerror!u32 = error.Alpha;
        \\    var r: u32 = 0;
        \\    for (0..2) |_| {
        \\        for (0..2) |j| {
        \\            r = r * 10 + (if (v) |x| x else |e| code(e));
        \\            if (j == 0) v = error.Zed;
        \\        }
        \\        v = error.Low;
        \\    }
        \\    return r;
        \\}
        \\fn leave() anyerror!u32 {
        \\    var v: anyerror!u32 = error.Alpha;
        \\    for (0..3) |i| {
        \\        if (i == 2) return v;
        \\        v = if (i == 0) 5 else error.Zed;
        \\    }
        \\    return 7;
        \\}
        \\export fn returned() u32 {
        \\    return leave() catch |e| code(e);
        \\}
        \\export fn empty() u32 {
        \\    var v: anyerror!void = error.Alpha;
        \\    var r: u32 = 0;
        \\    for (0..2) |_| {
        \\        if (v) |_| { r = 9; } else |e| { r = r * 10 + code(e); }
        \\        v = error.Zed;
        \\    }
        \\    return r;
        \\}
    ;
    try tests.checkSource(&s, source, "name", 125);
    try tests.checkSource(&s, source, "prong", 136);
    try tests.checkSource(&s, source, "nested", 1232);
    try tests.checkSource(&s, source, "returned", 2);
    try tests.checkSource(&s, source, "empty", 12);
}

test "a value catch fallback sees the whole failure after a captured prong" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn get(n: u32) anyerror!u32 {
        \\    if (n == 1) return error.Mid;
        \\    if (n == 2) return error.Zed;
        \\    if (n == 3) return error.Low;
        \\    return 20;
        \\}
        \\fn code(e: anyerror) u32 { return if (e == error.Zed) 2 else if (e == error.Mid) 3 else 4; }
        \\fn pick(n: u32) u32 {
        \\    const v = get(n) catch |e| switch (e) {
        \\        error.Mid => |x| { return code(x); },
        \\        error.Low => 5,
        \\        else => |x| { return code(x) + 10; },
        \\    };
        \\    return v;
        \\}
        \\export fn run() u32 { return pick(0) * 1000000 + pick(1) * 10000 + pick(2) * 100 + pick(3); }
    ;
    try tests.checkSource(&s, source, "run", 20031205);
}

test "a recursive record frame takes a union with slices by value" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Json = union(enum) { null, int: i64, str: []const u8, list: []const Json };
        \\const Value = extern struct { bits: u64 };
        \\fn make(n: u64) Value { return .{ .bits = n }; }
        \\fn own(s: []const u8) !Value {
        \\    if (s.len > 3) return error.Long;
        \\    return .{ .bits = s.len };
        \\}
        \\fn from(value: Json) anyerror!Value {
        \\    return switch (value) {
        \\        .null => make(1),
        \\        .int => |n| make(@intCast(n)),
        \\        .str => |s| try own(s),
        \\        .list => |items| try list(items),
        \\    };
        \\}
        \\fn list(items: []const Json) anyerror!Value {
        \\    var n: u64 = 0;
        \\    for (items) |item| {
        \\        const v = from(item) catch |e| return if (e == error.Big) error.Nested else e;
        \\        n += v.bits;
        \\    }
        \\    if (n > 50) return error.Big;
        \\    return make(n);
        \\}
        \\fn code(items: []const Json) u64 {
        \\    const v = list(items) catch |e| return if (e == error.Long) 100 else if (e == error.Nested) 200 else 300;
        \\    return v.bits;
        \\}
        \\export fn good() u64 {
        \\    const inner = [_]Json{ .{ .str = "abc" }, .null };
        \\    const items = [_]Json{ .{ .list = &inner }, .{ .int = 38 } };
        \\    _ = list(&items) catch return 1;
        \\    return code(&items);
        \\}
        \\export fn long() u64 {
        \\    const inner = [_]Json{ .null, .{ .str = "abcd" } };
        \\    return code(&[_]Json{.{ .list = &inner }});
        \\}
        \\export fn big() u64 {
        \\    const inner = [_]Json{ .null, .{ .int = 60 } };
        \\    return code(&[_]Json{.{ .list = &inner }});
        \\}
    ;
    try tests.checkSource(&s, source, "good", 42);
    try tests.checkSource(&s, source, "long", 100);
    try tests.checkSource(&s, source, "big", 200);
}

test "a recursive anyerror stays open even when every emitted error is known" {
    var s = Session.init(gpa);
    defer s.deinit();
    const self =
        \\fn left(n: u8) anyerror!void {
        \\    if (n == 0) return error.Zebra;
        \\    if (n == 1) return error.Alpha;
        \\    try left(n - 1);
        \\}
        \\
    ;
    const mutual =
        \\fn left(n: u8) anyerror!void {
        \\    if (n == 0) return error.Zebra;
        \\    try right(n - 1);
        \\}
        \\fn right(n: u8) !void {
        \\    if (n == 0) return error.Alpha;
        \\    try left(n - 1);
        \\}
        \\
    ;
    const direct =
        \\fn left(n: u8) anyerror!void { try right(n); }
        \\fn right(n: u8) !void {
        \\    if (n == 0) return error.Zebra;
        \\    return error.Alpha;
        \\}
        \\
    ;
    for ([_][]const u8{ self, mutual, direct }) |cycle| {
        const cases = "left(3) catch |e| switch (e) { error.Zebra => return 1, error.Alpha => return 42";
        const exhaustive = try gpa.printSentinel("{s}export fn start() u8 {{ {s} }}; return 0; }}", .{ cycle, cases }, 0);
        defer gpa.free(exhaustive);
        try testing.expectError(error.MissingSwitchCase, s.compile(exhaustive, "start"));
        try testing.expectEqualStrings("else prong required when switching on type 'anyerror'", s.diagnostic.?.reason.lowering);
        const open = try gpa.printSentinel("{s}export fn start() u8 {{ {s}, else => return 2 }}; return 0; }}", .{ cycle, cases }, 0);
        defer gpa.free(open);
        try tests.checkSource(&s, open, "start", 42);
        for ([_][]const u8{ "error{Zebra}", "error{ Zebra, Alpha }" }) |set| {
            const narrow = try gpa.printSentinel("{s}fn nar(n: u8) {s}!void {{ try left(n); }}\nexport fn start() u8 {{ nar(3) catch return 1; return 0; }}", .{ cycle, set }, 0);
            defer gpa.free(narrow);
            try testing.expectError(error.TypeMismatch, s.compile(narrow, "start"));
        }
    }
}

test "queued error probe helpers spend independent declaration quotas" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn first() !void { inline for (0..520) |_| {} }
        \\fn second() !void { inline for (0..520) |_| {} }
        \\fn walk(n: u8) anyerror!void {
        \\    if (n != 0) try walk(n - 1);
        \\    try first();
        \\    try second();
        \\}
        \\export fn start() u8 {
        \\    walk(1) catch return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a captured call shares inferred void helpers through nested try sites" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn leaf(n: *u16) !void {
        \\    n.* += 1;
        \\    if (n.* == 42) return error.Stop;
        \\}
        \\fn a(n: *u16) !void { inline for (0..8) |_| try leaf(n); }
        \\fn b(n: *u16) !void { inline for (0..8) |_| try a(n); }
        \\fn c(n: *u16) !void { inline for (0..8) |_| try b(n); }
        \\fn d(n: *u16) !void { inline for (0..8) |_| try c(n); }
        \\fn walk(n: *u16) !void { try d(n); try d(n); }
        \\export fn start() u8 {
        \\    var n: u16 = 40;
        \\    walk(&n) catch |err| return if (err == error.Stop) @intCast(n) else 1;
        \\    return 2;
        \\}
    , "start", 42);
}

test "a recursive error probe visits a shared helper once without dropping runtime calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn leaf(n: *u16) anyerror!void {
        \\    n.* += 1;
        \\    if (n.* == 42) return error.Stop;
        \\}
        \\fn a(n: *u16) anyerror!void { inline for (0..8) |_| try leaf(n); }
        \\fn b(n: *u16) anyerror!void { inline for (0..8) |_| try a(n); }
        \\fn c(n: *u16) anyerror!void { inline for (0..8) |_| try b(n); }
        \\fn d(n: *u16) anyerror!void { inline for (0..8) |_| try c(n); }
        \\fn walk(n: *u16, again: bool) anyerror!void {
        \\    if (again) try walk(n, false);
        \\    try d(n);
        \\    try d(n);
        \\}
        \\export fn start() u8 {
        \\    var n: u16 = 40;
        \\    walk(&n, true) catch return @intCast(n);
        \\    return 2;
        \\}
    , "start", 42);
}

test "a saved recursive result used by a plain catch needs only the status" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn down(n: u8, depth: u8) anyerror!u8 {
        \\    if (depth == 0) {
        \\        if (n == 1) return error.Leaf;
        \\        return 30;
        \\    }
        \\    const result = down(n, depth - 1);
        \\    if (n == 2) return error.Parent;
        \\    return result catch 9;
        \\}
        \\fn run(n: u8) u8 {
        \\    const result = down(n, 3);
        \\    return result catch 7;
        \\}
        \\export fn start() u8 { return run(0) + run(1) + run(2); }
    , "start", 46);
}

test "recursive anyerror helpers preserve named failures in a different capture order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Sink = struct { fn flush(_: Sink) !void {} };
        \\const State = struct {
        \\    sink: Sink = .{},
        \\    n: u8,
        \\    fn flush(self: *State) anyerror!void {
        \\        try self.sink.flush();
        \\        if (self.n == 0) return error.Zebra;
        \\        self.n -= 1;
        \\        try self.step();
        \\    }
        \\    fn step(self: *State) anyerror!void {
        \\        if (self.n == 1) return error.Alpha;
        \\        try self.flush();
        \\    }
        \\};
        \\fn run(n: u8) u8 {
        \\    var s: State = .{ .n = n };
        \\    s.flush() catch |e| return if (e == error.Zebra) 4 else if (e == error.Alpha) 2 else 3;
        \\    return 0;
        \\}
        \\export fn start() u8 { return 10 * run(1) + run(3); }
    , "start", 42);
}

test "recursive anyerror propagation preserves distinct failures across frames" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn walk(n: usize, sum: *usize) anyerror!void {
        \\    if (n == 0) return if (sum.* > 5) error.Stop else error.Small;
        \\    sum.* += n;
        \\    try walk(n - 1, sum);
        \\}
        \\fn run(n: usize) u8 {
        \\    var sum: usize = 0;
        \\    walk(n, &sum) catch |err| return if (err == error.Small) 1 else if (err == error.Stop) 2 else 3;
        \\    return 4;
        \\}
        \\export fn start() u8 { return 10 * run(2) + run(3); }
    , "start", 12);
}

test "repeated enum comparisons reuse the fallible specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\const E = enum { one, two };
        \\fn check(comptime T: type, a: T, b: T) !void {
        \\    if (a != b) return error.Bad;
        \\}
        \\inline fn compare(a: E,b: E) !void { try check(E,a,b); return check(E,a,b); }
        \\export fn probe() u8 {
        \\    inline for (0..350) |_| { compare(.one,.one) catch return 1; }
        \\    compare(.one,.two) catch return 42;
        \\    return 0;
        \\}
    , "probe");
    s.cancel();
}

test "recursive specializations preserve the caught error beyond inline depth" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn step(comptime n: u8, x: u8) !void {
        \\    if (n == 0) { if (x != 42) return error.Bad; return; }
        \\    try relay(n - 1, x);
        \\}
        \\inline fn relay(comptime n: u8, x: u8) !void { try forward(n, x); }
        \\inline fn forward(comptime n: u8, x: u8) !void { try step(n, x); }
        \\export fn probe() u8 {
        \\    step(6, 42) catch return 1;
        \\    step(6, 41) catch |err| { if (err == error.Bad) return 42; };
        \\    return 0;
        \\}
    , "probe", 42);
}

test "sibling callback and implementation share a lexical error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Transport = struct {
        \\    vtable: *const VTable,
        \\    const ReadError = error{Missing};
        \\    const VTable = struct { read: *const fn (*Transport, u8) ReadError![]const u8 };
        \\    const Stdio = struct {
        \\        transport: Transport,
        \\        fn init() Stdio { return .{ .transport = .{ .vtable = &.{ .read = &Stdio.read } } }; }
        \\        fn read(_: *Transport, n: u8) ReadError![]const u8 {
        \\            if (n == 0) return error.Missing;
        \\            return "*";
        \\        }
        \\    };
        \\};
        \\export fn start() u8 {
        \\    var s = Transport.Stdio.init();
        \\    return (s.transport.vtable.read(&s.transport, 1) catch return 1)[0];
        \\}
    , "start", 42);
}

test "a sentinel slice catch can continue or call a noreturn handler" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn stop(_: anyerror) noreturn { unreachable; }
        \\fn read(n: u8) error{Skip, Fail}![:0]const u8 {
        \\    if (n == 0) return error.Skip;
        \\    if (n == 1) return "*";
        \\    return error.Fail;
        \\}
        \\fn run(n: u8) u8 {
        \\    var i = n;
        \\    while (true) : (i += 1) {
        \\        const src = read(i) catch |err| switch (err) {
        \\            error.Skip => continue,
        \\            else => stop(err),
        \\        };
        \\        return src[0];
        \\    }
        \\}
        \\export fn start() u8 { return run(0); }
    , "start", 42);
}

test "forwarding a factory error slice resolves the destination record" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Point = extern struct { x: u8 };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        fn get(self: @This()) error{Bad}![]T { return self.items; }
        \\    };
        \\}
        \\fn get(b: Box(Point)) error{Bad}![]Point { return b.get(); }
        \\export fn start() u8 {
        \\    var pts = [_]Point{.{ .x = 42 }};
        \\    const s = get(.{ .items = &pts }) catch return 1;
        \\    return s[0].x;
        \\}
    , "start", 42);
}

test "an embedded tagged union preserves its active anyerror identity" {
    var s: Session = .init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { code: anyerror, other };
        \\const R = struct { value: U };
        \\fn read(r: R) u8 { return if (r.value.code == error.Bad) 42 else 0; }
        \\export fn start() u8 {
        \\    const r: R = .{ .value = .{ .code = error.Bad } };
        \\    return read(r);
        \\}
    , "start", 42);
}

test "explicit error set wraps a factory result with a captured argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Invalid};
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        x: T,
        \\        pub fn make(value: T) E!Box(T) {
        \\            if (value == 0) return error.Invalid;
        \\            return .{ .x = value };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const a = Box(u8).make(42) catch return 0;
        \\    return a.x;
        \\}
    , "start", 42);
}

test "union storage round trips an anyerror and a nested optional record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { a: anyerror, other };
        \\fn read(u: *const U) u8 {
        \\    switch (u.*) {
        \\        .a => |err| return if (err == error.Bad) 1 else 2,
        \\        .other => return 0,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const u: U = .{ .a = error.Bad };
        \\    return read(&u);
        \\}
    , "start", 1);
    try tests.checkSource(&s,
        \\const U = union(enum) {
        \\    const Item = struct { n: u8 };
        \\    a: ?Item,
        \\    other,
        \\};
        \\fn read(u: *const U) u8 {
        \\    switch (u.*) {
        \\        .a => |opt| if (opt) |p| return p.n,
        \\        .other => return 0,
        \\    }
        \\    return 11;
        \\}
        \\export fn start() u8 {
        \\    const u: U = .{ .a = .{ .n = 31 } };
        \\    const v: U = .{ .a = null };
        \\    return read(&u) + read(&v);
        \\}
    , "start", 42);
}

test "a conditional value block updates the chosen arm's outer index" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{
        "const v = xs[i]; i += 1; break :a v;",
        "defer i += 1; break :a xs[i];",
    }) |body| {
        try tests.checkSource(&s,
            \\fn next(xs: []const u8, take: bool) u8 {
            \\    var i: usize = 0;
            \\    const value: u8 = if (take) a: {
        ++ body ++
            \\    } else 1;
            \\    return value + xs[i];
            \\}
            \\export fn start() u8 { return next(" !", true) - next(" !", false); }
        , "start", 32);
    }
}

test "a bare error and fallible slice retain the slice payload type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get() error{Bad}![]const u8 { return error.Bad; }
        \\export fn start() u8 {
        \\    const T = @TypeOf(error.Bad, get());
        \\    return if (@typeInfo(T).error_union.payload == []const u8) 42 else 1;
        \\}
    , "start", 42);
}

test "inline generic arguments pass both a captured error and a fallible slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(ok: bool) error{Bad}![]const u8 { if (!ok) return error.Bad; return "*"; }
        \\fn read(comptime T: type, v: T) u8 { const bytes = v catch return 2; return bytes[0]; }
        \\inline fn pair(a: anytype, b: anytype) u8 {
        \\    const T = @TypeOf(a, b);
        \\    return read(T, a) + read(T, b);
        \\}
        \\export fn start() u8 { return pair(error.Bad, get(true)); }
    , "start", 44);
}

test "a type function merges error sets in the source namespace across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Errors = error{Wrong};
        \\fn Combined(comptime Source: type) type { return Source.NextError || error{Extra}; }
        \\export fn start() u8 {
        \\    const Set = Combined(@import("api.zig"));
        \\    return if (Set == error{Missing,Bad,Extra}) 42 else 1;
        \\}
        },
        .{ .path = "api.zig", .bytes = "const Errors = error{Missing}; pub const NextError = Errors || error{Bad};" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "const Errors = error{Other}; pub const NextError = Errors || error{Bad};";
    try tests.checkFiles(&s, &files, "start", 1);
    files[1].bytes = "pub const NextError = error{Bad,Missing};";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "callback parameters recheck imported error sets after an edit" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\fn op(v: u8) error{Oops}!void { if (v == 3) return error.Oops; }
        \\fn run(f: *const fn (u8) api.Error!void, v: u8) u8 { f(v) catch return 37; return 5; }
        \\export fn start() u8 { return run(op, 3) + run(op, 4); }
        },
        .{ .path = "api.zig", .bytes = "pub const Error = error{Oops};" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Error = error{Other};";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "a callback factory specializes both sides of an error union and its input" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Source = struct { x: u8 };
        \\fn Parser(comptime T: type, comptime S: type) type {
        \\    const E = if (S == u8) error{Other} else error{Bad};
        \\    return *const fn (S) E!T;
        \\}
        \\fn parse(x: *Source) error{Bad}!Params {
        \\    if (x.x == 0) return error.Bad;
        \\    return .{ .ok = x.x + 1 };
        \\}
        \\fn run(x: *Source) u8 {
        \\    const F = Parser(Params, *Source);
        \\    const f: F = parse;
        \\    const p = f(x) catch return 0;
        \\    return p.ok;
        \\}
        \\fn widen(x: u8) error{Other}!u16 { return x; }
        \\export fn start() u16 {
        \\    var a: Source = .{ .x = 41 };
        \\    var b: Source = .{ .x = 0 };
        \\    const F = Parser(u16, u8);
        \\    const f: F = widen;
        \\    return f(run(&a) + run(&b)) catch 0;
        \\}
    ;
    try tests.checkSource(&s, "const Params = union(enum) { ok: u8, other };\n" ++ source, "start", 42);
    try tests.checkSource(&s, "const Params = @Union(.auto, enum(u8) { ok, other }, &.{ \"ok\", \"other\" }, &.{ u8, void }, &@splat(.{}));\n" ++ source, "start", 42);
}

test "a callback factory rejects a look-alike input, payload or error set" {
    const params = "@Union(.auto, enum(u8) { ok, other }, &.{ \"ok\", \"other\" }, &.{ u8, void }, &@splat(.{}));\n";
    const imported = "pub const Params = " ++ params ++ "pub const Source = struct { x: u8 };\n";
    const prefix = "const Params = " ++ params ++ "const Twin = " ++ params ++
        \\const other = @import("other.zig");
        \\const Source = struct { x: u8 };
        \\const Copy = struct { x: u8 };
        \\fn Parser(comptime T: type, comptime S: type) type {
        \\    const E = if (S == u8) error{Other} else error{Bad};
        \\    return *const fn (S) E!T;
        \\}
        \\
    ;
    const body =
        \\ { _ = x; return .{ .ok = 42 }; }
        \\export fn start() u8 {
        \\    var a: Source = .{ .x = 1 };
        \\    const f: Parser(Params, *Source) = parse;
        \\    const p = f(&a) catch return 0;
        \\    return p.ok;
        \\}
    ;
    inline for (.{
        .{ "*Source", "error{Bad}!Params", true },
        .{ "*const Source", "error{Bad}!Params", true },
        .{ "*align(8) Source", "error{Bad}!Params", false },
        .{ "*Copy", "error{Bad}!Params", false },
        .{ "*other.Source", "error{Bad}!Params", false },
        .{ "*anyopaque", "error{Bad}!Params", false },
        .{ "*Source", "error{Bad}!Twin", false },
        .{ "*Source", "error{Bad}!other.Params", false },
        .{ "*Source", "error{ Bad, Worse }!Params", false },
    }) |case| {
        var s = Session.init(gpa);
        defer s.deinit();
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = prefix ++ "fn parse(x: " ++ case[0] ++ ") " ++ case[1] ++ body },
            .{ .path = "other.zig", .bytes = imported },
        };
        if (case[2]) try tests.checkFiles(&s, &files, "start", 42) else try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    }
}

test "an anonymous reified callback payload keeps its constructor's identity" {
    inline for (.{ .{ "Make", "Source", true }, .{ "Twin", "Source", false }, .{ "Make", "Copy", false } }) |case| {
        var s = Session.init(gpa);
        defer s.deinit();
        const source =
            \\const Source = struct { x: u8 };
            \\const Copy = struct { x: u8 };
            \\fn Make() type { return @Union(.auto, enum { ok, other }, &.{ "ok", "other" }, &.{ u8, void }, &@splat(.{})); }
            \\fn Twin() type { return @Union(.auto, enum { ok, other }, &.{ "ok", "other" }, &.{ u8, void }, &@splat(.{})); }
            \\fn Parser(comptime T: type, comptime S: type) type {
            \\    const E = if (S == u8) error{Other} else error{Bad};
            \\    return *const fn (S) E!T;
            \\}
            \\inline fn check(comptime T: type, comptime U: type) usize {
            \\    comptime {
            \\        var rows: [1]struct { []const u8, Parser(T, *Source) } = undefined;
            \\        const f = struct { fn parse(x: *Input) error{Bad}!U { return .{ .ok = x.x }; } }.parse;
            \\        rows[0] = .{ "test", f };
            \\        return rows[0][0].len;
            \\    }
            \\}
            \\
        ;
        const program = source ++ "const Input = " ++ case[1] ++
            ";\nexport fn start() u8 { return if (check(Make(), " ++ case[0] ++ "()) == 4) 42 else 0; }\n";
        if (case[2]) try tests.checkSource(&s, program, "start", 42) else try testing.expectError(error.TypeMismatch, s.compile(program, "start"));
    }
}

test "a callback type factory specializes its error set per call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Handler(E: type) type { return *const fn (u8) E!void; }
        \\fn apply(E: type, h: Handler(E)) !void { try h(42); }
        \\fn check(x: u8) error{Bad}!void { if (x != 42) return error.Bad; }
        \\fn fail(_: u8) error{Other}!void { return error.Other; }
        \\export fn start() u8 {
        \\    apply(error{Bad}, check) catch return 0;
        \\    apply(error{Other}, fail) catch return 42;
        \\    return 1;
        \\}
    , "start", 42);
}

test "direct and widened callback entries share local static storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(x: u8) error{Bad}!u8 {
        \\    const State = struct { var n: u8 = 0; };
        \\    State.n += x;
        \\    if (x == 0) return error.Bad;
        \\    return State.n;
        \\}
        \\fn apply(f: *const fn(u8) error{Absent,Bad}!u8, x: u8) u8 {
        \\    return f(x) catch |e| switch (e) {error.Bad => 2, error.Absent => 90};
        \\}
        \\export fn start() u8 {
        \\    _ = read(30) catch unreachable;
        \\    return apply(read, 10) + apply(read, 0);
        \\}
    , "start", 42);
}

test "saved void failures retain identity across direct and indirect frames and edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const calls =
        \\const Callback = *const fn (u8) anyerror!void;
        \\inline fn enter(cb: Callback, n: u8) anyerror!void {
        \\    const result = cb(n);
        \\    result catch |err| return err;
        \\}
        \\fn invoke(cb: Callback, n: u8) u8 {
        \\    enter(cb, n) catch |err| {
        \\        if (err == error.Alpha) return 3;
        \\        if (err == error.Zebra) return 1;
        \\        return 0;
        \\    };
        \\    return 2;
        \\}
        \\fn direct(n: u8) u8 {
        \\    const saved = run(n);
        \\    saved catch |err| return if (err == error.Zebra) 10 else 30;
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    run(0) catch return 99;
        \\    return direct(1) + invoke(run, 2) + invoke(relay, 1) + invoke(run, 0);
        \\}
    ;
    inline for (.{ "anyerror", "" }) |set| {
        const head = "noinline fn relay(n: u8) " ++ set ++ "!void { try run(n); }\n" ++
            "noinline fn run(n: u8) " ++ set ++ "!void { ";
        try tests.checkSource(&s, head ++ "if (n == 1) return error.Zebra; if (n == 2) return error.Alpha; }\n" ++ calls, "start", 16);
        try tests.checkSource(&s, head ++ "if (n == 1) return error.Alpha; if (n == 2) return error.Zebra; }\n" ++ calls, "start", 36);
    }
}

test "one address serves several callback error sets alongside the direct call" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const A = *const fn(u8) error{Bad,Other}!u8;
        \\const B = *const fn(u8) error{Absent,Bad,Missing,Other}!u8;
        \\fn a(f: A, x: u8) u8 {
        \\    return f(x) catch |e| switch (e) {error.Bad => 2, error.Other => 3};
        \\}
        \\fn b(f: B, x: u8) u8 {
        \\    return f(x) catch |e| switch (e) {error.Bad => 4, error.Other => 5, else => 90};
        \\}
        \\fn both(f: A, g: B) u8 {
        \\    if (@intFromPtr(f) != @intFromPtr(g)) return 91;
        \\    return a(f, 0) + a(f, 1) + b(g, 0) + b(f, 1) + b(g, 20);
        \\}
        \\export fn start() u8 {
        \\    const direct = read(0) catch |e| switch(e) {error.Other => @as(u8, 8), error.Bad => 90};
        \\    return direct + both(read, read);
        \\}
    ;
    inline for (.{ "", "", "noinline " }, .{ "", "error{Other,Bad}", "" }) |prefix, set| {
        try tests.checkSource(&s, source ++ prefix ++ "fn read(x: u8) " ++ set ++
            \\!u8 {
            \\    if (x == 0) return error.Other;
            \\    if (x == 1) return error.Bad;
            \\    return x;
            \\}
        , "start", 42);
    }
}

test "an inferred tagged union callback keeps distinct error ranks across an indirect call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { v: u8, none };
        \\fn read(x: u8) !U {
        \\    if (x == 0) return error.Other;
        \\    if (x == 1) return error.Bad;
        \\    return .{ .v = x };
        \\}
        \\fn apply(f: *const fn(u8) error{Bad,Missing,Other}!U, x: u8) u8 {
        \\    const val = f(x) catch |e| switch (e) { error.Bad => return 1, error.Other => return 2, error.Missing => return 3 };
        \\    return val.v;
        \\}
        \\export fn start() u8 { return apply(read, 40) + apply(read, 0); }
    , "start", 42);
}

test "an inferred callback fits a wider set with unchanged failure status" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(x: u8) !u8 { if (x == 0) return error.Bad; return x; }
        \\fn apply(f: *const fn(u8) error{Bad,Other}!u8, x: u8) u8 {
        \\    return f(x) catch |e| switch (e) { error.Bad => 1, error.Other => 2 };
        \\}
        \\export fn start() u8 { return apply(read, 41) + apply(read, 0); }
    , "start", 42);
}

test "local callback prototypes resolve the source and fallible payload per specialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Input = struct { n: u8 };
        \\const Output = union(enum) { x: u8, y };
        \\fn Handler(comptime T: type, comptime S: type) type {
        \\    const E = error{Bad};
        \\    return *const fn (S) E!T;
        \\}
        \\fn read(x: u16) error{Bad}!u8 { return @intCast(x); }
        \\export fn start() u8 {
        \\    const A = Handler(Output, *Input);
        \\    const B = Handler(u8, u16);
        \\    const f: B = read;
        \\    return f(34 + @sizeOf(A)) catch 1;
        \\}
    , "start", 42);
}

test "try in the final break of a comptime value block" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn size(b: bool) error{Bad}!usize { if (b) return error.Bad; return 42; }
        \\fn work() !usize {
        \\    const n = comptime z: {
        \\        @setEvalBranchQuota(2000);
        \\        break :z try size(
    ;
    const tail =
        \\        );
        \\    };
        \\    return n;
        \\}
        \\export fn start() usize { return work() catch 0; }
    ;
    try tests.checkSource(&s, head ++ "false" ++ tail, "start", 42);
    try testing.expectError(error.ReachedUnreachable, s.begin(head ++ "true" ++ tail, "start"));
}

test "while catch null joins an optional record with the failed poll" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { n: u8 };
        \\fn next(n: u8) error{Bad}!?Entry {
        \\    if (n == 0) return error.Bad;
        \\    if (n == 1) return null;
        \\    return .{ .n = n };
        \\}
        \\fn get(n: u8) u8 {
        \\    while (next(n) catch null) |e| return e.n;
        \\    return 1;
        \\}
        \\export fn start() u8 { return get(0) + get(1) + get(40); }
    , "start", 42);
}

test "a generic result selects a literal error set by enum argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { small, large };
        \\fn Errors(comptime mode: Mode) type {
        \\    return switch (mode) {
        \\        .small => error{Invalid},
        \\        .large => error{Invalid, Overflow},
        \\    };
        \\}
        \\fn parse(comptime T: type, n: T) Errors(.large)!T {
        \\    if (n == 0) return error.Overflow;
        \\    return n;
        \\}
        \\const Options = struct { mode: Mode = .small };
        \\fn forward(comptime T: type, n: T, comptime mode: Mode) Errors(mode)!T {
        \\    return parse(T, n);
        \\}
        \\fn with(comptime T: type, n: T, comptime opts: Options) Errors(opts.mode)!T {
        \\    return forward(T, n, opts.mode);
        \\}
        \\export fn start() u8 {
        \\    return with(u8, 0, .{ .mode = .large }) catch |err| switch (err) {
        \\        error.Invalid => 1, error.Overflow => 42,
        \\    };
        \\}
    , "start", 42);
}

test "a method returns a member of a sibling error set alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Base = struct { pub const Errors = error{Bad} || error{Other}; };
        \\const R = union(enum) {
        \\    n: u8, empty,
        \\    const E = Base.Errors;
        \\    fn check(self: *R) E!void { switch (self.*) { .empty => return E.Bad, .n => {} } }
        \\};
        \\export fn start() u8 { var v: R = .empty; v.check() catch |err| return if (err == error.Bad) 42 else 1; return 0; }
    , "start", 42);
}

test "a conditional argument joins anyerror and a named error by identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn code(err: anyerror) u8 {
        \\    return if (err == error.Closed) 31 else if (err == error.Other) 12 else 0;
        \\}
        \\fn map(err: anyerror) u8 {
        \\    return code(if (err == error.Canceled) error.Closed else err);
        \\}
        \\export fn start() u8 { return map(error.Canceled) + map(error.Other); }
    , "start", 43);
}

test "assign a narrowed switch capture to a void error union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { err: ?error{Skip, First, Last} };
        \\fn check(item: *const Item) error{Last, First}!void {
        \\    var other: error{Last, First}!void = {};
        \\    if (item.err) |err| switch (err) {
        \\        error.Skip => {},
        \\        else => |e| other = e,
        \\    };
        \\    return other;
        \\}
        \\export fn start() u8 {
        \\    var item = Item{ .err = error.Skip };
        \\    check(&item) catch return 1;
        \\    item.err = error.Last;
        \\    check(&item) catch |err| return if (err == error.Last) 42 else 2;
        \\    return 3;
        \\}
    , "start", 42);
}

test "while discards a void success payload and stops polling on break" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn poll(n: u8) error{Done}!void { if (n == 2) return error.Done; }
        \\fn count(stop: u8) u8 {
        \\    var n: u8 = 0;
        \\    while (poll(n)) |_| {
        \\        n += 1;
        \\        if (n == stop) break;
        \\    } else |_| { n += 39; }
        \\    return n;
        \\}
        \\export fn start() u8 { return count(1) + count(3); }
    , "start", 42);
}

test "a noreturn catch fallback preserves an indirect integer payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn stop(msg: []const u8) noreturn { _ = msg; unreachable; }
        \\fn parse(x: usize) !usize { if (x == 0) return error.Invalid; return x; }
        \\fn check(x: usize) usize { const n = parse(x) catch stop("invalid"); return n + 2; }
        \\export fn start() usize { return check(40); }
    , "start", 42);
}

test "inline try and assignment survive a noreturn fallback" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn stop() noreturn { unreachable; }
        \\fn check(x: u8) !void { if (x == 2) return error.Bad; }
        \\inline fn pick(x: u8) !u8 {
        \\    var n: u8 = 7;
        \\    if (x != 0) {
        \\        n += x;
        \\        try check(x);
        \\    } else stop();
        \\    return n;
        \\}
        \\fn score(x: u8) u8 { return pick(x) catch 30; }
        \\export fn start() u8 { return score(1) + score(2); }
    , "start", 38);
}

test "a captured optional result forwards both named and dynamic errors through try" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Event = union(enum) { ready, data: usize };
        \\const Queue = struct {
        \\    closed: ?anyerror,
        \\    fail: bool = false,
        \\    fn pop(self: *Queue) !Event {
        \\        if (self.fail) return error.Early;
        \\        if (self.closed) |err| return err;
        \\        return .ready;
        \\    }
        \\    fn next(self: *Queue) !Event { return try self.pop(); }
        \\};
        \\fn read(q: *Queue) !?u8 {
        \\    const event = try q.next();
        \\    if (event == .ready) return 3;
        \\    return null;
        \\}
        \\fn check(q: *Queue) u8 {
        \\    const n = read(q) catch |err| {
        \\        if (err == error.Closed) return 20;
        \\        if (err == error.Other) return 11;
        \\        if (err == error.Early) return 7;
        \\        return 80;
        \\    };
        \\    return n orelse 5;
        \\}
        \\export fn start() u8 {
        \\    var q = Queue{ .closed = null };
        \\    if (check(&q) != 3) return 1;
        \\    q.closed = error.Closed;
        \\    if (check(&q) != 20) return 2;
        \\    q.closed = error.Other;
        \\    if (check(&q) != 11) return 3;
        \\    q.fail = true;
        \\    return check(&q);
        \\}
    , "start", 7);
}

test "forward a captured optional error from a fallible tagged union function" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Event = union(enum) { ready, data: usize };
        \\const Queue = struct {
        \\    closed: ?anyerror,
        \\    fn pop(self: *Queue) !Event {
        \\        if (self.closed) |err| return err;
        \\        return .ready;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var q = Queue{ .closed = null };
        \\    const event = q.pop() catch return 1;
        \\    if (event != .ready) return 2;
        \\    q.closed = error.Closed;
        \\    _ = q.pop() catch return 42;
        \\    return 4;
        \\}
    , "start", 42);
}

test "scoped errdefer writes through a comptime field name" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { x: u32 };
        \\fn update(p: *Row, fail: bool, comptime name: []const u8) !void {
        \\    if (fail) {
        \\        errdefer if (comptime @hasField(Row, name)) {
        \\            @field(p, name) = 42;
        \\        };
        \\        return error.Bad;
        \\    }
        \\}
        \\export fn start() u32 {
        \\    var r: Row = .{ .x = 1 };
        \\    update(&r, true, "x") catch {};
        \\    return r.x;
        \\}
    , "start", 42);
}

test "a returned switch stores a record or an error literal" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { a: u8, b: u8 };
        \\fn make(n: u8) !Pair {
        \\    return switch (n) {
        \\        1 => .{ .a = n, .b = 16 },
        \\        2 => .{ .a = n, .b = 23 },
        \\        else => error.Bad,
        \\    };
        \\}
        \\fn read(n: u8) u8 {
        \\    const p = make(n) catch |e| return if (e == error.Bad) 25 else 0;
        \\    return p.a + p.b;
        \\}
        \\export fn start() u8 { return read(1) + read(3); }
    , "start", 42);
}

test "recursive try passes a tagged union alongside a writable pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = union(enum) { initial, hit: struct { n: u8 } };
        \\fn walk(out: *u8, state: State) error{Bad}!void {
        \\    const n = switch (state) { .initial => @as(u8, 3), .hit => |h| h.n };
        \\    if (n == 0) return;
        \\    out.* += 14;
        \\    try (walk(out, .{ .hit = .{ .n = n - 1 } }));
        \\}
        \\export fn start() u8 { var n: u8 = 0; walk(&n, .initial) catch return 1; return n; }
    , "start", 42);
}

test "forward an optional anyerror pointer to a generic writer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn write(comptime clear: bool, dest: *?anyerror) void {
        \\    if (clear) dest.* = null else dest.* = error.Bad;
        \\}
        \\fn check(p: *const ?anyerror) bool { return p.* != null; }
        \\fn forward(out: *?anyerror) void { write(false, out); }
        \\export fn start() u8 {
        \\    var last: ?anyerror = null;
        \\    forward(&last);
        \\    if (!check(&last) or last.? != error.Bad) return 1;
        \\    write(true, &last);
        \\    return if (last == null) 37 else 2;
        \\}
    , "start", 37);
}

test "reflected open error union field preserves success and failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Job = struct { reason: ?anyerror };
        \\fn work(job: *Job) !void { if (job.reason) |err| return err; }
        \\fn fixed() error{Other}!void { return error.Other; }
        \\fn Slot(comptime T: type) type { return struct {
        \\    result: T,
        \\    fn get(self: *@This()) T { return self.result; }
        \\}; }
        \\export fn start() u8 {
        \\    var job = Job{ .reason = null };
        \\    var s = Slot(@typeInfo(@TypeOf(work)).@"fn".return_type.?){ .result = {} };
        \\    s.result = fixed();
        \\    if (s.get()) return 3 else |err| if (err != error.Other) return 4;
        \\    s.result = work(&job);
        \\    s.get() catch return 1;
        \\    job.reason = error.Closed;
        \\    s.result = work(&job);
        \\    s.get() catch |err| return if (err == error.Closed) 42 else 5;
        \\    return 2;
        \\}
    , "start", 42);
}

test "borrow a factory field with a reflected error union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Self = @This();
        \\fn work(ok: bool) !void { if (!ok) return error.Failed; }
        \\const E = @typeInfo(@typeInfo(@TypeOf(Self.work)).@"fn".return_type.?).error_union.error_set;
        \\fn Slot(comptime T: type) type { return struct { result: T, n: u8 }; }
        \\const S = struct { task: ?Slot(E!void) = null, code: u8 };
        \\fn check(s: *S) u8 {
        \\    if (s.task) |*slot| return slot.n;
        \\    return s.code;
        \\}
        \\export fn start() u8 {
        \\    var s = S{ .code = 42 };
        \\    return check(&s);
        \\}
    , "start", 42);
}

test "a null factory field takes its layout from a reflected error union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Self = @This();
        \\fn work(ok: bool) !void { if (!ok) return error.Failed; }
        \\const E = @typeInfo(@typeInfo(@TypeOf(Self.work)).@"fn".return_type.?).error_union.error_set;
        \\fn Slot(comptime T: type) type { return struct { result: T }; }
        \\const S = struct { task: ?Slot(E!void) = null, code: u8 };
        \\fn make(n: u8) !S { return .{ .code = n }; }
        \\export fn start() u8 {
        \\    const s = make(42) catch return 1;
        \\    if (@offsetOf(S, "code") != 4) return 2;
        \\    return s.code;
        \\}
    , "start", 42);
}

test "a generic local callback resolves an imported optional error slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "errors.zig", .bytes = "pub const Error = error{Bad};" },
        .{ .path = "root.zig", .bytes =
        \\const Errors = @import("errors.zig");
        \\const State = struct { n: u8 };
        \\fn run(T: type, state: *T) u8 {
        \\    const Table = struct {
        \\        const Self = @This();
        \\        ptr: *T,
        \\        call: *const fn (*const @This(), *?Errors.Error) void,
        \\        fn write(self: *const Self, out: *?Errors.Error) void {
        \\            self.ptr.n += 2;
        \\            out.* = error.Bad;
        \\        }
        \\        fn apply(self: *const Self) u8 {
        \\            var err: ?Errors.Error = null;
        \\            self.call(self, &err);
        \\            if (err) |_| return self.ptr.n;
        \\            return 0;
        \\        }
        \\    };
        \\    const t: Table = .{ .ptr = state, .call = Table.write };
        \\    return t.apply();
        \\}
        \\export fn start() u8 { var s: State = .{ .n = 40 }; return run(State, &s); }
        },
    }, "start", 42);
}

test "a borrowed callback table writes a qualified optional error into the caller's slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Table = @import("table.zig");
        \\fn write(ctx: *anyopaque, out: *?Table.Error, item: @import("item.zig")) void {
        \\    const p: *u8 = @ptrCast(ctx);
        \\    p.* = item.x;
        \\    out.* = error.Bad;
        \\}
        \\fn apply(t: *const Table) u8 { return t.run(); }
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    const x = apply(&.{ .ptr = &n, .call = write });
        \\    return n + x;
        \\}
    ;
    const table =
        \\const Item = @import("item.zig");
        \\ptr: *anyopaque,
        \\call: *const fn (*anyopaque, *?Error, Item) void,
        \\pub fn run(t: *const @This()) u8 {
        \\    var err: ?Error = null;
        \\    t.call(t.ptr, &err, .{ .x = 35 });
        \\    if (err) |e| return if (e == error.Bad) 7 else 1;
        \\    return 0;
        \\}
    ;
    inline for (.{ "error{ First, Bad }", "error{ First, Bad } || @import(\"item.zig\").Error" }) |set| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "table.zig", .bytes = "pub const Error = " ++ set ++ ";" ++ table },
            .{ .path = "item.zig", .bytes = "x: u8, pub const Error = error{OutOfMemory};" },
        }, "start", 42);
    }
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn write(out: *?error{Bad}) void { out.* = error.Bad; }
        \\export fn start() u8 { var err: ?error{Other} = null; write(&err); return 0; }
    , "start"));
}

test "an inline try in a record peer exits before the optional field is used" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = struct { x: u8 };
        \\const State = struct { item: ?Item };
        \\fn make(n: u8) error{Bad}!Item {
        \\    if (n == 1) return error.Bad;
        \\    return .{ .x = n };
        \\}
        \\inline fn run(n: u8) error{Bad}!Item {
        \\    const state = State{ .item =
    ;
    const tail =
        \\    };
        \\    return state.item orelse Item{ .x = 7 };
        \\}
        \\fn read(n: u8) u8 { return (run(n) catch return 9).x; }
        \\export fn start() u8 { return read(26) + read(0) + read(1); }
    ;
    try tests.checkSource(&s, head ++ "if (n != 0) try make(n) else null" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "if (n == 0) Item{ .x = 7 } else try make(n)" ++ tail, "start", 42);
}

test "fallible factory result points to a captured pointer slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var y: u8 = 42;
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Result = struct { ptr: *T };
        \\        value: T,
        \\        fn get(self: *@This()) error{Bad}!Result {
        \\            return .{ .ptr = &self.value };
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var x: u8 = 3;
        \\    var box: Box(*u8) = .{ .value = &x };
        \\    const r = box.get() catch return 1;
        \\    if (r.ptr.*.* != 3) return 2;
        \\    r.ptr.* = &y;
        \\    return r.ptr.*.*;
        \\}
    , "start", 42);
}

test "try assigns a record pointer field only on success" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const Holder = struct { ptr: *Item };
        \\var y: Item = .{ .n = 42 };
        \\fn get(b: bool) error{Bad}!*Item {
        \\    if (b) return error.Bad;
        \\    return &y;
        \\}
        \\fn put(h: *Holder, b: bool) error{Bad}!void { h.ptr = try get(b); }
        \\export fn start() u8 {
        \\    var x: Item = .{ .n = 2 };
        \\    var h: Holder = .{ .ptr = &x };
        \\    put(&h, true) catch { if (h.ptr.n != 2) return 3; };
        \\    put(&h, false) catch return 1;
        \\    return h.ptr.n;
        \\}
    , "start", 42);
}

test "an expanded switch joins try failures before using the selected slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(fail: bool, bytes: []const u8) error{Bad}![]const u8 {
        \\    if (fail) return error.Bad;
        \\    return bytes;
        \\}
        \\inline fn pick(n: u8, fail: bool) error{Bad}!u8 {
        \\    const bytes = switch (n) {
        \\        0 => try read(fail, "A"),
        \\        else => try read(fail, "BC"),
        \\    };
        \\    return bytes[bytes.len - 1];
        \\}
        \\fn run(n: u8, fail: bool) u8 { return pick(n, fail) catch 7; }
        \\export fn start() u8 {
        \\    if (run(0, false) != 'A' or run(1, false) != 'C') return 1;
        \\    if (run(0, true) != 7 or run(1, true) != 7) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "fallible record resolves an imported reified field across layout edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const Kind = @import("model.zig").Kind;
        \\const Box = struct { fields: Kind.Fields };
        \\fn make(ok: bool) !Box {
        \\    if (!ok) return error.Bad;
        \\    return .{ .fields = .{ .n = 42 } };
        \\}
        \\export fn main() u8 {
        \\    const box = make(true) catch return 1;
        \\    _ = make(false) catch |e| return if (e == error.Bad) @intCast(box.fields.n + @sizeOf(@TypeOf(box.fields.n))) else 2;
        \\    return 3;
        \\}
    };
    const block =
        \\pub const Kind = enum {
        \\    a, b,
        \\    pub const Fields = blk: {
        \\        break :blk @Struct(.auto, null, &.{"n"}, &.{u32}, &@splat(.{}));
        \\    };
        \\};
    ;
    const direct =
        \\pub const Kind = enum {
        \\    a, b,
        \\    pub const Fields = @Struct(.auto, null, &.{"n"}, &.{u16}, &@splat(.{}));
        \\};
    ;
    for ([_][:0]const u8{ block, direct, block }, [_]u8{ 46, 44, 46 }) |model, expected| {
        try tests.checkFiles(&s, &.{ root, .{ .path = "model.zig", .bytes = model } }, "main", expected);
    }
}

test "dereferencing a catch switch copies the successful array" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Empty, Failed};
        \\fn get(n: u8, bytes: *[3]u8) E!*[3]u8 {
        \\    if (n == 0) return error.Empty;
        \\    if (n == 1) return error.Failed;
        \\    return bytes;
        \\}
        \\fn select(n: u8, bytes: *[3]u8) E!u8 {
        \\    const item = (get(n, bytes) catch |err| switch (err) {
        \\        error.Empty => return 11,
        \\        error.Failed => |e| return e,
        \\    }).*;
        \\    bytes[1] = 7;
        \\    return item[1];
        \\}
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 2, 42, 9 };
        \\    if ((select(0, &buf) catch return 1) != 11) return 2;
        \\    if (select(1, &buf)) |_| return 3 else |e| if (e != error.Failed) return 4;
        \\    if ((select(2, &buf) catch return 5) != 42) return 6;
        \\    return buf[1] + 35;
        \\}
    , "start", 42);
}

test "inferred catch switch binds a slice only when the final if does not run" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Empty, Failed};
        \\fn get(n: u8, bytes: []u8) E![]u8 {
        \\    if (n == 0) return error.Empty;
        \\    if (n == 1) return error.Failed;
        \\    return bytes[1..];
        \\}
        \\fn select(n: u8, bytes: []u8, allow: bool) E!usize {
        \\    const item = get(n, bytes) catch |err| switch (err) {
        \\        error.Empty => {
        \\            if (allow) {
        \\                bytes[0] = 9;
        \\                return error.Empty;
        \\            } else {
        \\                return error.Failed;
        \\            }
        \\        },
        \\        error.Failed => |e| return e,
        \\    };
        \\    return item[0] + item.len;
        \\}
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 0, 40, 3 };
        \\    if ((select(2, &buf, true) catch return 1) != 42) return 2;
        \\    if (select(1, &buf, true)) |_| return 3 else |e| if (e != error.Failed) return 4;
        \\    if (select(0, &buf, false)) |_| return 5 else |e| if (e != error.Failed) return 6;
        \\    if (buf[0] != 0) return 7;
        \\    if (select(0, &buf, true)) |_| return 8 else |e| if (e != error.Empty) return 9;
        \\    if (buf[0] != 9) return 10;
        \\    return 42;
        \\}
    , "start", 42);
}

test "fallible sibling result keeps a size-specialized record field with undefined default" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Row(comptime n: usize) type { return struct { cells: [n]u8 }; }
        \\const Table = struct {
        \\    const Entry = struct { row: Row(3) = undefined };
        \\    fn read(n: u8) error{Empty}!Entry {
        \\        if (n == 0) return error.Empty;
        \\        return .{ .row = .{ .cells = .{ 7, 9, n } } };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const entry = Table.read(35) catch return 1;
        \\    _ = Table.read(0) catch return entry.row.cells[0] + entry.row.cells[2];
        \\    return 2;
        \\}
    , "start", 42);
}

test "fallible methods resolve file error aliases and sibling payload aliases independently" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Reader = @import("reader.zig").Reader;
        \\export fn start() u8 {
        \\    const a = Reader.read(false) catch return 1;
        \\    _ = Reader.read(true) catch return a.value + 2;
        \\    return 0;
        \\}
        },
        .{ .path = "reader.zig", .bytes =
        \\const io = @import("api.zig").io;
        \\const Failure = io.errors.Failure;
        \\pub const Reader = struct {
        \\    const Item = @import("item.zig").Item;
        \\    pub fn read(fail: bool) Failure!Item {
        \\        if (fail) return error.Empty;
        \\        return .{ .value = 40 };
        \\    }
        \\};
        },
        .{ .path = "api.zig", .bytes = "pub const io = @import(\"io.zig\");" },
        .{ .path = "io.zig", .bytes = "pub const errors = @import(\"errors.zig\");" },
        .{ .path = "item.zig", .bytes =
        \\fn Box(comptime T: type) type { return struct { value: T }; }
        \\pub const Item = Box(u8);
        },
        .{ .path = "errors.zig", .bytes = "pub const Failure = error{Empty};" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[5].bytes = "pub const Failure = error{Closed};";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    try testing.expectEqualStrings("'error.Empty' not a member of destination error set", s.diagnostic.?.reason.lowering);
    files[5].bytes = "pub const Failure = error{Closed,Empty};";
    try tests.checkFiles(&s, &files, "start", 42);
    files[4].bytes = "pub const Item = struct { value: u8 };";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "a fallible wrapper switches between caller and local slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn wrap(dst: []u8) error{Empty}![]const u8 {
        \\    if (dst.len == 0) return error.Empty;
        \\    var src = [_]u8{ 41, 1 };
        \\    return copy(dst, &src);
        \\}
        \\export fn start() u8 {
        \\    var buf = [_]u8{0};
        \\    const bytes = wrap(&buf) catch return 1;
        \\    return bytes[0] + 1;
        \\}
        \\fn copy(dst: []u8, src: []const u8) []const u8 {
        \\    dst[0] = src[0];
    ;
    const good = head ++ "return dst; }";
    try tests.checkSource(&s, good, "start", 42);
    // Zig accepts the return. Only compile variants that would read expired storage.
    gpa.free(try s.compile(head ++ "return src; }", "start"));
    try tests.checkSource(&s, good, "start", 42);
}

test "a selected return closes the loop body after a runtime break" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn first(comptime T: type, stop: bool) error{Absent}!u8 {
        \\    var n: u8 = 0;
        \\    while (true) {
        \\        n += 1;
        \\        if (stop) break;
        \\        if (@hasField(T, "value")) {
        \\            n += 10;
        \\        } else {
        \\            return error.Absent;
        \\        }
        \\        break;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    const T = struct { other: u8 };
        \\    const n = first(T, true) catch return 2;
        \\    _ = first(T, false) catch return n + 41;
        \\    return 3;
        \\}
    , "start", 42);
}

test "fallible type parameters preserve inline record identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Empty};
        \\fn Buffer(comptime n: usize) type {
        \\    return struct { data: [n]u8 = undefined, len: usize = 0 };
        \\}
        \\fn read(comptime T: type, bytes: []const u8) E!T {
        \\    if (bytes.len == 0) return error.Empty;
        \\    return .{ .bytes = bytes, .buf = .{ .len = bytes.len } };
        \\}
        \\export fn start() u8 {
        \\    const a = read(struct { bytes: []const u8, buf: Buffer(16) }, "(") catch return 1;
        \\    const b = read(struct { bytes: []const u8, buf: Buffer(16) }, "ab") catch return 2;
        \\    if (@TypeOf(a) == @TypeOf(b)) return 3;
        \\    if (b.buf.len != 2) return 4;
        \\    if (read(@TypeOf(a), "")) |_| return 5 else |err| if (err != error.Empty) return 6;
        \\    return a.bytes[0] + 2;
        \\}
    , "start", 42);
}

test "a tagged field switch initializes a fallible record through the return pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Size = union(enum) { full, limit: usize };
        \\const Options = struct { size: Size };
        \\const View = struct { bytes: []u8, count: usize };
        \\fn view(opts: *Options, bytes: []u8) error{Empty}!View {
        \\    return switch (opts.size) {
        \\        .full => .{ .bytes = bytes, .count = bytes.len },
        \\        .limit => |n| .{ .bytes = bytes, .count = n },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var data = [3]u8{ 9, 17, 25 };
        \\    var opts: Options = .{ .size = .{ .limit = 2 } };
        \\    const a = view(&opts, &data) catch return 1;
        \\    opts.size = .full;
        \\    const b = view(&opts, &data) catch return 2;
        \\    return a.bytes[a.count - 1] + b.bytes[b.count - 1];
        \\}
    , "start", 42);
}

test "a sibling constant catches a fallible record constructor before passing the payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        n: T,
        \\        pub fn make(n: T) error{Empty}!Self {
        \\            if (n == 0) return error.Empty;
        \\            return .{ .n = n };
        \\        }
        \\    };
        \\}
        \\const Store = struct {
        \\    const Item = Box(u8);
        \\    const default = Item.make(42) catch unreachable;
        \\    fn read() u8 { return get(default); }
        \\    fn get(item: Item) u8 { return item.n; }
        \\};
        \\export fn start() u8 { return Store.read(); }
    , "start", 42);
}

test "a nested caught constructor resolves the outer factory and checks the payload type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        n: T,
        \\        pub fn make(n: u256) error{Empty}!@This() {
        \\            if (n == 0) return error.Empty;
        \\            return .{ .n = @truncate(n >> 192) };
        \\        }
        \\    };
        \\}
        \\const Store = struct {
        \\    const Item = Box(u8);
        \\    const Defaults = struct {
        \\        const base = Item.make(0x
    ;
    const tail =
        \\_0000000000000000_0000000000000000_0000000000000007) catch unreachable;
        \\    };
        \\    fn read() u8 { return get(Defaults.base); }
        \\    fn get(item:
    ;
    const end = ") u8 { return item.n; } }; const Other = struct { n: u8 }; export fn start() u8 { return Store.read(); }";
    try tests.checkSource(&s, head ++ "2a" ++ tail ++ " Item" ++ end, "start", 42);
    try tests.checkSource(&s, head ++ "11" ++ tail ++ " Item" ++ end, "start", 17);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "11" ++ tail ++ " Other" ++ end, "start"));
}

test "a caught sibling constructor supplies a method receiver across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = struct {
        \\    n: u8,
        \\    fn make(n: u8) error{Empty}!Item {
        \\        if (n == 0) return error.Empty;
        \\        return .{ .n = n };
        \\    }
        \\    fn add(self: Item, other: Item) u8 { return self.n + other.n; }
        \\};
        \\const Store = struct {
        \\    const base = Item.make(
    ;
    const tail =
        \\) catch unreachable;
        \\    fn read(item: Input) u8 { return base.add(item); }
        \\};
        \\export fn start() u8 { return Store.read(.{ .n = 5 }); }
        \\const Input =
    ;
    try tests.checkSource(&s, head ++ "37" ++ tail ++ " Item;", "start", 42);
    try tests.checkSource(&s, head ++ "12" ++ tail ++ " Item;", "start", 17);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "12" ++ tail ++ " struct { n: u8 };", "start"));
}

test "a caught sibling constructor keeps an imported factory's type option" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Store = struct {
        \\    const Item = @import("item.zig").Item;
        \\    const base = Item.make(37) catch unreachable;
        \\    fn read() u8 { return base.read(); }
        \\};
        \\export fn start() u8 { return Store.read(); }
        },
        .{ .path = "item.zig", .bytes =
        \\const Options = struct { Schema: type };
        \\const Row = struct { pub const offset = 5; };
        \\pub const Item = Box(.{ .Schema = Row });
        \\fn Box(comptime opts: Options) type {
        \\    return struct {
        \\        n: u8,
        \\        pub fn make(n: u8) error{Empty}!@This() {
        \\            if (n == 0) return error.Empty;
        \\            return .{ .n = n };
        \\        }
        \\        pub fn read(self: @This()) u8 { return self.n + opts.Schema.offset; }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "error union result field factory accepts an optional enum literal" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Page = struct {
        \\    data: @import("types.zig").Box(u16, .wide),
        \\    fn init() error{Empty}!Page { return .{ .data = .{ .n = 300 } }; }
        \\};
        \\export fn start() u16 {
        \\    const page = Page.init() catch return 0;
        \\    return page.data.n - 258;
        \\}
        },
        .{ .path = "types.zig", .bytes =
        \\const Width = enum { narrow, wide };
        \\pub fn Box(comptime T: type, comptime width: ?Width) type {
        \\    if (width) |w| {
        \\        if (w == .wide) return struct { n: T };
        \\    }
        \\    return struct { n: u8 };
        \\}
        },
    }, "start", 42);
}

test "error union result field factory takes a literal and a sibling integer bound" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Page = struct {
        \\    count: @import("types.zig").Width(2, limit),
        \\    const limit =
    ;
    const tail =
        \\;
        \\    fn init() error{Empty}!Page { return .{ .count = 256 }; }
        \\};
        \\export fn start() u16 {
        \\    const page = Page.init() catch return 0;
        \\    return page.count;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "11" ++ tail },
        .{ .path = "types.zig", .bytes =
        \\pub fn Width(comptime a: comptime_int, comptime b: comptime_int) type {
        \\    return @Int(.unsigned, b - a);
        \\}
        },
    };
    gpa.free(try s.compileFiles(&files, "start"));
    files[0].bytes = head ++ "10" ++ tail;
    try testing.expectError(error.OutOfRange, s.compileFiles(&files, "start"));
}

test "error union result array length projects sibling factory options" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Options = struct { label: []const u8, width: u8, extra: u8 = 1 };
        \\fn Table(comptime options: Options) type {
        \\    return struct { pub const capacity = options.width + options.extra; };
        \\}
        \\const Catalog = struct {
        \\    pub const Small = Table(.{ .label = "small", .width = 3 });
        \\    pub const Large = Table(.{ .width = 5, .label = "large", .extra = 2 });
        \\};
        \\const Page = struct {
        \\    cells: [size]u8,
        \\    const size = Catalog.Small.capacity + Catalog.Large.capacity;
        \\    fn init() error{Empty}!Page { return .{ .cells = "
    ;
    const tail =
        \\".* }; }
        \\};
        \\export fn start() u8 {
        \\    const page = Page.init() catch return 0;
        \\    return page.cells.len;
        \\}
    ;
    gpa.free(try s.compile(head ++ "abcdefghijk" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "abcdefghij" ++ tail, "start"));
}

test "error union result contains a nested factory member with captured options" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Options = struct { label: []const u8, width: u8 };
        \\fn Table(comptime options: Options) type {
        \\    return struct {
        \\        pub const Row = struct { cells: [options.width]u8 };
        \\    };
        \\}
        \\const Catalog = struct {
        \\    pub const Small = Table(.{ .label = "small", .width = 3 });
        \\};
        \\const Page = struct {
        \\    row: Catalog.Small.Row,
        \\    fn init() error{Empty}!Page { return .{ .row = .{ .cells = .{ 1, 2, 42 } } }; }
        \\};
        \\export fn start() u8 {
        \\    const page = Page.init() catch return 1;
        \\    return page.row.cells[2];
        \\}
    ;
    gpa.free(try s.compile(source, "start"));
}

test "error union result contains a nested factory member specialized on another factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn Box(comptime T: type) type { return struct { value: T }; }
        \\const Tiny = Box(u8);
        \\fn Table(comptime T: type) type {
        \\    return struct { pub const Row = struct { cell: T }; };
        \\}
        \\const Small = Table(Tiny);
        \\const Page = struct {
        \\    row: Small.Row,
        \\    fn init() error{Empty}!Page { return .{ .row = .{ .cell = .{ .value = 42 } } }; }
        \\};
        \\export fn start() u8 {
        \\    const page = Page.init() catch return 1;
        \\    return page.row.cell.value;
        \\}
    ;
    gpa.free(try s.compile(source, "start"));
}

test "fallible type parameter returns a nullable pointer to a local record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn clear(T: type, out: *T) void { out.* = null; }
        \\fn get(T: type, fail: bool) error{Bad}!T {
        \\    var result: T = undefined;
        \\    if (fail) return error.Bad;
        \\    clear(T, &result);
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    const Item = struct { n: u32 };
        \\    const p = get(?*Item, false) catch return 1;
        \\    if (p != null) return 2;
        \\    _ = get(?*const Item, true) catch return 42;
        \\    return 3;
        \\}
    , "start", 42);
}

test "catch on a fallthrough labeled block forwards errors before a payload store" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { n: u8 };
        \\const E = error{ A, B };
        \\fn make(n: u8) E!S { if (n == 0) return error.B; return .{ .n = n }; }
        \\fn check(n: u8) E!void { if (n == 0) return error.A; }
        \\fn go(n: u8, s: *S, out: *?E) void {
        \\    (attempt: {
        \\        if (n < 2) {
        \\            s.* = make(n) catch |e| break :attempt e;
        \\        } else {
        \\            check(n - 2) catch |e| break :attempt e;
        \\        }
        \\    } catch |e| {
        \\        out.* = e;
        \\        return;
        \\    });
        \\    out.* = null;
        \\}
        \\export fn start() u8 {
        \\    var out: ?E = null;
        \\    var s = S{ .n = 40 };
        \\    go(0, &s, &out);
        \\    if (out.? != error.B or s.n != 40) return 0;
        \\    go(2, &s, &out);
        \\    if (out.? != error.A) return 1;
        \\    go(1, &s, &out);
        \\    return if (out == null) 41 + s.n else 2;
        \\}
    , "start", 42);
}

test "catch on a labeled block joins error breaks but skips a successful return" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn inner(n: u8, out: *u8) error{Failed, Invalid}!u8 {
        \\    var code: u8 = 2;
        \\    (attempt: {
        \\        try check(n -% 1);
        \\        errdefer add(out, 90);
        \\        const x = read(n) catch |err| { break :attempt err; };
        \\        defer add(out, 1);
        \\        check(x) catch |err| break :attempt err;
        \\        if (x == 1) {
        \\            code = 5;
        \\            break :attempt error.Small;
        \\        }
        \\        return x;
        \\    }) catch {
        \\        out.* += code;
        \\        return error.Failed;
        \\    };
        \\}
        \\fn read(n: u8) error{Empty}!u8 {
        \\    if (n == 0) return error.Empty;
        \\    return n;
        \\}
        \\fn check(n: u8) error{Invalid}!void {
        \\    if (n == 3) return error.Invalid;
        \\}
        \\fn add(out: *u8, n: u8) void { out.* += n; }
        \\fn run(n: u8, out: *u8) error{Failed, Invalid}!u8 {
        \\    return inner(n, out);
        \\}
        \\export fn start() u8 {
        \\    var out: u8 = 0;
        \\    const a = run(0, &out) catch out;
        \\    const b = run(1, &out) catch out;
        \\    const c = run(3, &out) catch out;
        \\    const d = run(4, &out) catch out;
        \\    const success = run(9, &out) catch return 0;
        \\    if (a != 2 or b != 8 or c != 11 or d != 11 or out != 12) return 1;
        \\    return success;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 9);
    try tests.checkSource(&s, "inline " ++ source, "start", 9);
}

test "array rotation copies a try payload into independent mutable storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\const seed: [32]u8 = @splat(1);
        \\fn transform(x: [32]u8, y: [32]u8) error{Bad}![32]u8 {
        \\    if (x[0] == 5) return error.Bad;
        \\    var out = x;
        \\    out[0] += y[0];
        \\    out[31] += 2;
        \\    return out;
        \\}
        \\fn rotate(n: u8) error{Bad}!u8 {
        \\    var a = seed;
        \\    var b = seed;
        \\    var i: u8 = 0;
        \\    while (i < n) : (i += 1) {
        \\        const result = try transform(a, b);
        \\        b = a;
        \\        a = result;
        \\    }
        \\    return a[0] * 10 + b[0] + a[31] + b[31];
        \\}
        \\export fn start() u8 {
        \\    if ((rotate(3) catch return 1) != 65) return 2;
        \\    _ = rotate(6) catch return 42;
        \\    return 3;
        \\}
    , "start");
    var frames: [4]ir.Frame = undefined;
    var scratch: [1024]u64 = undefined;
    var cells: [4096]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "start", &mem);
    try testing.expectEqual(42, try graph.execute(&.{}, &frames, &scratch, .{ .blocks = 512 }, &mem));
}

test "plain array call fills an error union success payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(v: u8) [3]u8 { return .{ v, 3, 9 }; }
        \\fn read(v: u8) ![3]u8 {
        \\    if (v == 0) return error.Empty;
        \\    return make(v);
        \\}
        \\export fn start() u8 {
        \\    const a = read(4) catch return 1;
        \\    _ = read(0) catch return a[0] + a[2];
        \\    return 2;
        \\}
    , "start", 13);
}

test "try passes the argument record type to a declaration literal call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct {
        \\    n: u8,
        \\    fn init(n: u8) error{Bad}!Item {
        \\        if (n == 0) return error.Bad;
        \\        return .{ .n = n };
        \\    }
        \\};
        \\fn read(item: Item) u8 { return item.n; }
        \\fn run(n: u8) error{Bad}!u8 { return read(try .init(n)); }
        \\export fn start() u8 {
        \\    if (run(0)) |_| return 1 else |_| {}
        \\    return run(43) catch 2;
        \\}
    , "start", 43);
}

test "try resolves a union argument's declaration literal without changing its result type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Other = union(enum) { ok: u8, bad: u16, empty };
        \\const U = union(enum) {
        \\    ok: u8, bad: u16, empty,
        \\    fn init(n: u8) error{Bad}!
    ;
    const tail =
        \\ {
        \\        if (n == 0) return error.Bad;
        \\        if (n > 10) return .{ .bad = n };
        \\        return .{ .ok = n };
        \\    }
        \\};
        \\fn read(item: U) u8 {
        \\    const n = switch (item) { .ok => |v| v, else => |u| { return other(u); } };
        \\    return n;
        \\}
        \\fn other(u: U) u8 { return switch (u) { .bad => |v| @intCast(v + 3), else => 1 }; }
        \\fn run(n: u8) error{Bad}!u8 { return read(try .init(n)); }
        \\export fn start() u8 {
        \\    if (run(0)) |_| return 1 else |_| {}
        \\    return (run(5) catch 2) + (run(34) catch 3);
        \\}
    ;
    try tests.checkSource(&s, head ++ "U" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "Other" ++ tail, "start"));
}

test "mutable catch binding can leave an outer label across a value block" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn get(n: u8) error{Missing, Bad}!Item {
        \\    if (n == 0) return error.Missing;
        \\    if (n == 1) return error.Bad;
        \\    return .{ .n = n };
        \\}
        \\fn stat(item: Item) error{Bad}!u8 {
        \\    if (item.n == 4) return error.Bad;
        \\    return item.n;
        \\}
        \\fn run(n: u8, hits: *u8) error{Bad}!u8 {
        \\    outer: {
        \\        const value = blk: {
        \\            var item = get(n) catch |err| switch (err) {
        \\                error.Missing => break :outer,
        \\                else => |e| return e,
        \\            };
        \\            defer hits.* += 1;
        \\            item.n += 2;
        \\            break :blk try stat(item);
        \\        };
        \\        return value;
        \\    }
        \\    return 17;
        \\}
        \\export fn start() u8 {
        \\    var hits: u8 = 0;
        \\    if ((run(0, &hits) catch return 1) != 17) return 2;
        \\    if (run(1, &hits)) |_| return 3 else |e| if (e != error.Bad) return 4;
        \\    if (hits != 0) return 5;
        \\    if (run(2, &hits)) |_| return 6 else |e| if (e != error.Bad) return 7;
        \\    if (hits != 1) return 8;
        \\    const value = run(40, &hits) catch return 9;
        \\    if (hits != 2) return 10;
        \\    return value;
        \\}
    , "start", 42);
}

test "a scoped deferred store records static and local addresses after edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\var saved: usize = 0;
        \\export fn start() u8 {
        \\    run();
        \\    return @intFromBool(saved != 0);
        \\}
        \\fn save(out: *usize, bytes: []const u8) void {
        \\    { defer out.* = @intFromPtr(bytes.ptr); }
        \\}
        \\fn run() void {
    ;
    const safe = head ++ "save(&saved, \"static\"); }";
    const escaped = head ++ "var buf = [_]u8{42}; save(&saved, &buf); }";
    try tests.checkSource(&s, safe, "start", 1);
    try tests.checkSource(&s, escaped, "start", 1);
    try tests.checkSource(&s, safe, "start", 1);
}

test "deferred stores follow forwarded addresses through private callers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\var saved: usize = 0;
        \\fn save(out: *usize, bytes: []const u8) void {
        \\    { defer out.* = @intFromPtr(bytes.ptr); }
        \\}
        \\fn forward(bytes: []const u8) void { save(&saved, bytes); }
        \\export fn start() u8 {
        \\    forward("first");
    ;
    const tail = "return @intFromBool(saved != 0); }";
    try tests.checkSource(&s, head ++ "forward(\"second\");" ++ tail, "start", 1);
    try tests.checkSource(&s, head ++ "var buf = [_]u8{42}; forward(&buf);" ++ tail, "start", 1);
}

test "an expanded loop errdefer saves a local address as an integer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\var saved: usize = 0;
        \\inline fn scan(bytes: []const u8, out: *usize) error{Bad}!void {
        \\    for (bytes) |c| {
        \\        errdefer out.* = @intFromPtr(bytes.ptr);
        \\        if (c == 42) return error.Bad;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    run();
        \\    return @intFromBool(saved != 0);
        \\}
        \\fn run() void {
    ;
    try tests.checkSource(&s, source ++ "scan(\"*\", &saved) catch {}; }", "start", 1);
    try tests.checkSource(&s, source ++ "var buf = [_]u8{42}; scan(&buf, &saved) catch {}; }", "start", 1);
}

test "returned catch switch allows storing a scratch slice but not writing through const" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const State = struct { bytes: []const u8 = "", n: u8 = 0 };
        \\fn read(state: *State, n: u8) !usize {
        \\    const scratch = [1]u8{n};
        \\    consume(state, &scratch);
        \\    if (n == 1) return error.Read;
        \\    if (n == 2) return error.Write;
        \\    if (n == 3) return error.Invalid;
        \\    return 17;
        \\}
        \\fn run(state: *State, n: u8) error{Read, Write}!usize {
        \\    return read(state, n) catch |err| switch (err) {
        \\        error.Read, error.Write => |e| return e,
        \\        else => return error.Read,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var state: State = .{};
        \\    if ((run(&state, 0) catch return 1) != 17) return 2;
        \\    if (run(&state, 2)) |_| return 3 else |e| if (e != error.Write) return 4;
        \\    if (run(&state, 3)) |_| return 5 else |e| if (e != error.Read) return 6;
        \\    return state.n;
        \\}
        \\fn consume(state: *State, bytes: []const u8) void {
    ;
    const read = source ++ " state.n = bytes[0] + 39; }";
    const save = source ++ "\n    state.bytes = bytes;\n}";
    try tests.checkSource(&s, read, "start", 42);
    try tests.checkSource(&s, save, "start", 0);
    const write = source ++ "\n    bytes[0] = state.n;\n}";
    try testing.expectError(error.UnsupportedBody, s.begin(write, "start"));
    try testing.expectEqual(24, s.diagnostic.?.location.line);
    const column = s.diagnostic.?.location.column;
    try tests.checkSource(&s, read, "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin("\n" ++ write, "start"));
    try testing.expectEqual(25, s.diagnostic.?.location.line);
    try testing.expectEqual(column, s.diagnostic.?.location.column);
}

test "an optional sibling union pointer forwards an error diagnostic through an options record" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Errors = struct { const E = error{ Bad, Other }; };
        \\const Owner = struct {
        \\    const Diagnostic = union(enum) { none, fail: Errors.E };
        \\    const Options = struct { out: ?*Diagnostic = null };
        \\    fn write(opt: ?*
    ;
    const body = "Diagnostic) void { if (opt) |p| p.* = .{ .fail = error.";
    const tail =
        \\ }; }
        \\    fn forward(opts: Options) void { write(opts.out); }
        \\};
        \\export fn start() u8 {
        \\    var d: Owner.Diagnostic = undefined;
        \\    Owner.forward(.{});
        \\    Owner.forward(.{ .out = &d });
        \\    return if (d.fail == error.Other) 42 else 1;
        \\}
    ;
    try tests.checkSource(&s, head ++ body ++ "Other" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "const " ++ body ++ "Other" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(head ++ body ++ "Missing" ++ tail, "start"));
}

test "an inferred error union returns an aliased narrow integer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = u6;
        \\fn read(n: u8) !Index {
        \\    if (n >= 64) return error.Overflow;
        \\    return @intCast(n);
        \\}
        \\export fn start() u8 {
        \\    const n = read(61) catch return 1;
        \\    return read(64) catch n;
        \\}
    , "start", 61);
}

test "comptime calls with declared error sets recurse in the interpreter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{ Empty, Invalid };
        \\fn count(n: u8, ok: bool) E!u8 {
        \\    if (n == 0) {
        \\        if (!ok) return error.Invalid;
        \\        return 0;
        \\    }
        \\    return 1 + try count(n - 1, ok);
        \\}
        \\fn check() u8 {
        \\    const n = count(20, true) catch unreachable;
        \\    return count(18, false) catch |err| switch (err) {
        \\        error.Invalid => n + 22,
        \\        error.Empty => 0,
        \\    };
        \\}
        \\export fn start() u8 { return comptime check(); }
    , "start", 42);
}

test "a union argument initializes a nested record with a qualified enum and error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Owner = struct {
        \\    pub const File = struct { pub const Offset = enum(u32) { _ }; };
        \\    pub const Diagnostic = union(enum) {
        \\        none, problem: Detail,
        \\        pub const Detail = struct { offset: File.Offset, err: anyerror };
        \\    };
        \\    fn check(d: Diagnostic) u8 {
        \\        if (d.problem.err != error.Busy) return 1;
        \\        return @intCast(@backingInt(d.problem.offset));
        \\    }
        \\    pub fn report(off: File.Offset) u8 {
        \\        return check(.{ .problem = .{ .offset = off, .err = error.Busy } });
        \\    }
        \\};
        \\export fn start() u8 { return Owner.report(@fromBackingInt(42)); }
    , "start", 42);
}

test "nested catch selects a narrow payload for compound addition" {
    const source =
        \\fn get(n: u8) error{Missing}!u3 {
        \\    if (n == 0) return error.Missing;
        \\    return @intCast(n);
        \\}
        \\fn add(n: u8) usize {
        \\    var sum: usize = 10;
        \\    sum += get(n) catch get(2) catch unreachable;
        \\    return sum;
        \\}
        \\export fn start() usize { return add(5) * 2 + add(0); }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "comptime catch returns a view of the filled buffer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const View = struct { bytes: []const u8 };
        \\fn fill(text: []const u8, out: []u8) error{Short}!View {
        \\    if (text.len == 0 or out.len < 2) return error.Short;
        \\    out[1] = text[0];
        \\    return .{ .bytes = out[1..2] };
        \\}
        \\fn make(comptime text: []const u8) u8 {
        \\    comptime var buf: [3]u8 = undefined;
        \\    const view = comptime fill(text, &buf) catch unreachable;
        \\    return view.bytes[0];
        \\}
    ;
    try tests.checkSource(&s, source ++ "\nexport fn start() u8 { return comptime make(\"*\"); }", "start", 42);
    try testing.expectError(error.ReachedUnreachable, s.begin(source ++ "\nexport fn start() u8 { return comptime make(\"\"); }", "start"));
}

test "comptime catch in assertion writes through a slice to a local array" {
    const source =
        \\fn fill(out: []u8) error{Empty}!u3 {
        \\    if (out.len == 0) return error.Empty;
        \\    out[0] = 42;
        \\    return 1;
        \\}
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\inline fn make() [1]u8 {
        \\    comptime var result: [1]u8 = undefined;
        \\    comptime check((fill(&result) catch |err| @compileError(@errorName(err))) == result.len);
        \\    return result;
        \\}
        \\export fn start() u8 { return make()[0]; }
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "comptime catch in assertion preserves a partial array between calls" {
    const source =
        \\fn fill(out: []u8, i: usize, n: u8) !u8 { out[i] = n; return 1; }
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\export fn start() u8 {
        \\    comptime var result: [2]u8 = undefined;
        \\    comptime check((fill(&result, 1, 12) catch unreachable) == 1);
        \\    comptime check((fill(&result, 0, 3) catch unreachable) == 1);
        \\    return result[0] * 10 + result[1];
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, source, "start", 42);
}

test "a slice assignment runs a captured rollback only on failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn copy(n: *u8) error{Full}![]const u8 {
        \\    n.* += 1;
        \\    if (n.* == 2) return error.Full;
        \\    return "new";
        \\}
        \\fn insert(n: *u8) error{Full}!u8 {
        \\    var items = [_][]const u8{ "a" };
        \\    if (n.* < 2) {
        \\        items[0] = copy(n) catch |err| {
        \\            if (items[0].len == 1 and items[0][0] == 'a') n.* += 10;
        \\            return err;
        \\        };
        \\    }
        \\    return items[0][2];
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    const last = insert(&n) catch return 1;
        \\    if (n != 1 or last != 'w') return 2;
        \\    return insert(&n) catch |err| {
        \\        if (err != error.Full or n != 12) return 3;
        \\        return 42;
        \\    };
        \\}
    , "start", 42);
}

test "a fallible receiver updates an indirect slice only after success" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Copier = struct {
        \\    ctx: *anyopaque,
        \\    fn copy(self: *const Copier, old: []const u8) ![]const u8 {
        \\        const count: *u8 = @ptrCast(self.ctx);
        \\        count.* += 1;
        \\        if (old[0] == 'x') return error.Full;
        \\        return "new";
        \\    }
        \\};
        \\const Iterator = struct {
        \\    items: [][]const u8,
        \\    i: usize = 0,
        \\    fn next(self: *Iterator) ?*[]const u8 {
        \\        if (self.i == self.items.len) return null;
        \\        const i = self.i;
        \\        self.i += 1;
        \\        return &self.items[i];
        \\    }
        \\};
        \\fn update(ctx: *anyopaque, items: [][]const u8) error{Full}!void {
        \\    const copier = Copier{ .ctx = ctx };
        \\    var it = Iterator{ .items = items };
        \\    while (it.next()) |slot| slot.* = try copier.copy(slot.*);
        \\}
        \\export fn start() u8 {
        \\    var items = [_][]const u8{ "a", "xy", "z" };
        \\    var count: u8 = 0;
        \\    const original = items[1];
        \\    update(&count, &items) catch |err| {
        \\        if (err != error.Full or count != 2) return 1;
        \\        if (items[0].len != 3 or items[0][2] != 'w') return 2;
        \\        if (items[1].ptr != original.ptr or items[1].len != original.len) return 3;
        \\        if (items[2][0] != 'z') return 4;
        \\        return 42;
        \\    };
        \\    return 5;
        \\}
    , "start", 42);
}

test "a fallible receiver forwards bytes through an indirect slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Copier = struct {
        \\    ctx: *anyopaque,
        \\    fn copy(self: *const Copier, old: []const u8) ![]const u8 {
        \\        const count: *u8 = @ptrCast(self.ctx);
        \\        count.* += 1;
        \\        if (old.len == 0) return error.Empty;
        \\        return
    ;
    const tail =
        \\;
        \\    }
        \\};
        \\const Iterator = struct {
        \\    items: [][]const u8,
        \\    fn first(self: *Iterator) ?*[]const u8 {
        \\        if (self.items.len == 0) return null;
        \\        return &self.items[0];
        \\    }
        \\};
        \\fn update(ctx: *anyopaque, items: [][]const u8) error{Empty}!void {
        \\    const copier = Copier{ .ctx = ctx };
        \\    var bytes = [_]u8{7};
        \\    var tmp = [_][]const u8{ &bytes };
        \\    var src = Iterator{ .items = &tmp };
        \\    var dst = Iterator{ .items = items };
        \\    if (dst.first()) |out| out.* = try copier.copy(src.first().?.*);
        \\}
        \\export fn start() u8 {
        \\    var items = [_][]const u8{ "a" };
        \\    var count: u8 = 0;
        \\    update(&count, &items) catch return 0;
        \\    return items[0][0];
        \\}
    ;
    try tests.checkSource(&s, head ++ " \"*\"" ++ tail, "start", 42);
    gpa.free(try s.compile(head ++ " old" ++ tail, "start"));
}

test "a tagged union retains a caught error from a qualified error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Diagnostic = union(enum) { empty, problem: api.Failure };
        \\fn fail(ptr: *Diagnostic, value: Diagnostic) error{Failed} {
        \\    ptr.* = value;
        \\    return error.Failed;
        \\}
        \\fn read(n: u8) error{Busy, Closed}!u8 {
        \\    if (n == 0) return error.Busy;
        \\    return error.Closed;
        \\}
        \\fn run(ptr: *Diagnostic, n: u8) error{Failed}!u8 {
        \\    return read(n) catch |e| return fail(ptr, .{ .problem = e });
        \\}
        \\export fn start() u8 {
        \\    var d: Diagnostic = .empty;
        \\    _ = run(&d, 0) catch 0;
        \\    if (d.problem != error.Busy) return 1;
        \\    _ = run(&d, 1) catch 0;
        \\    return if (d.problem == error.Closed) 42 else 2;
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub const Failure = error{Other, Closed} || error{Busy};" },
    }, "start", 42);
}

test "break from a labeled error union success arm falls through to the loop tail" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn width(b: u8) error{Bad}!u3 { return if (b == 0) error.Bad else 2; }
        \\fn count(val: []const u8) usize {
        \\    var i: usize = 0;
        \\    var n: usize = 0;
        \\    while (i < val.len) {
        \\        if (width(val[i])) |len| good: {
        \\            if (val[i..].len < len) break :good;
        \\            i += len;
        \\            continue;
        \\        } else |_| {}
        \\        n += 1;
        \\        i += 1;
        \\    }
        \\    return n;
        \\}
        \\export fn start() usize { return count(&.{ 1, 1, 0, 1 }); }
    , "start", 2);
}

test "conditional return with an empty success block preserves deferred cleanup" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(fail: bool, n: *u8) error{Bad}!void {
        \\    defer n.* += 1;
        \\    return if (fail) error.Bad else {};
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    check(false, &n) catch return 0;
        \\    check(true, &n) catch return n;
        \\    return 3;
        \\}
    , "start", 2);
}

test "a captured catch can continue before initializing a mutable loop local" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { x: u8 };
        \\fn get(i: u8) error{Bad}!R { if (i == 1) return error.Bad; return .{ .x = 11 }; }
        \\export fn start() u8 {
        \\    var i: u8 = 0;
        \\    var sum: u8 = 0;
        \\    while (i < 4) : (i += 1) {
        \\        var t = get(i) catch |err| {
        \\            if (err != error.Bad) return 1;
        \\            continue;
        \\        };
        \\        t.x += i;
        \\        sum += t.x;
        \\    }
        \\    return sum;
        \\}
    , "start", 38);
}

test "a nested union method returns its own name as an error payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Outer = struct {
        \\    const Item = union(enum) {
        \\        one: []const u8,
        \\        pair: [2][]const u8,
        \\        fn make(bytes: []const u8) !Item {
        \\            if (bytes.len < 2) return error.Short;
        \\            return .{ .pair = .{ bytes[0..1], bytes[1..] } };
        \\        }
        \\    };
        \\};
        \\export fn start() u8 {
        \\    const item = Outer.Item.make("a*b") catch return 1;
        \\    _ = Outer.Item.make("") catch return item.pair[1][0];
        \\    return 2;
        \\}
    , "start", 42);
}

test "a record catch keeps the residual error set as the bound value" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = struct { n: usize };
        \\fn make(n: u8) error{Short, Canceled, Dropped, Full}!Item {
        \\    if (n == 1) return error.Canceled;
        \\    if (n == 2) return error.Dropped;
        \\    if (n == 3) return error.Full;
        \\    if (n == 4) return error.Short;
        \\    return .{ .n = 0x100000007 };
        \\}
        \\fn run(n: u8) error{Canceled}!u8 {
        \\    const saved = make(n) catch |err| switch (err) {
        \\        error.Canceled => |e| return e,
        \\        else => |e| e,
        \\    };
        \\    if (saved) |item| return if (item.n == 0x100000007) 42 else 0 else |e| switch (e) {
        \\        error.Dropped => return 11,
        \\        error.Full => return 13,
        \\        error.
    ;
    const tail =
        \\ => return 17,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    if (run(1) != error.Canceled) return 1;
        \\    if ((run(2) catch unreachable) != 11) return 2;
        \\    if ((run(3) catch unreachable) != 13) return 3;
        \\    if ((run(4) catch unreachable) != 17) return 4;
        \\    return run(0) catch unreachable;
        \\}
    ;
    try tests.checkSource(&s, head ++ "Short" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Canceled" ++ tail, "start"));
}

test "mutable record catch block forwards residual errors before initialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn make(n: u8) error{Bad,Missing}!Item {
        \\    if (n == 0) return error.Bad;
        \\    if (n == 1) return error.Missing;
        \\    return .{ .n = n };
        \\}
        \\fn use(n: u8) error{Missing}!u8 {
        \\    var item = make(n) catch |err| {
        \\        switch (err) {
        \\            error.Bad => unreachable,
        \\            else => |e| return e,
        \\        }
        \\    };
        \\    item.n += 2;
        \\    return item.n;
        \\}
        \\export fn start() u8 {
        \\    if (use(1) != error.Missing) return 1;
        \\    return use(40) catch unreachable;
        \\}
    , "start", 42);
}

test "fallible optional anonymous records return fixed array views" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Buf = struct { codes: [4]u16, bits: [4]u4 };
        \\fn view(buf: *Buf, n: u8) error{Bad}!?struct { codes: *const [3]u16, bits: *const [3]u4 } {
        \\    if (n == 0) return null;
        \\    if (n == 1) return error.Bad;
        \\    return .{ .codes = buf.codes[0..3], .bits = buf.bits[0..3] };
        \\}
        \\fn run() !u16 {
        \\    var buf = Buf{ .codes = .{ 513, 33, 14, 22 }, .bits = .{ 1, 2, 9, 4 } };
        \\    if (try view(&buf, 0)) |_| return 1;
        \\    if (view(&buf, 1) != error.Bad) return 2;
        \\    if (try view(&buf, 2)) |a| return a.codes[0] + a.bits[2];
        \\    return 3;
        \\}
        \\export fn start() u16 { return run() catch 4; }
    , "start", 522);
}

test "a plain optional record call forwards presence into an error union" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Item = struct { n: u32 };
        \\const Other = struct { n: u32 };
        \\fn make(n: u32) ?Item {
        \\    if (n == 0) return null;
        \\    return .{ .n = n + 3 };
        \\}
        \\fn forward(n: u32) error{Bad}!
    ;
    const tail =
        \\ { if (n == 1) return error.Bad; return make(n); }
        \\export fn start() u32 {
        \\    if ((forward(0) catch unreachable) != null) return 1;
        \\    if (forward(1) != error.Bad) return 2;
        \\    return (forward(39) catch unreachable).?.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ "?Item" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "?Other" ++ tail, "start"));
}

test "an optional record forwards global and local pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Node = struct { id: u8 };
        \\const global = Node{ .id = 42 };
        \\const Result = struct { node: *const Node };
        \\fn choose(node: *const Node) ?Result {
        \\    if (node.id == 0) return null;
        \\    return .{ .node =
    ;
    const tail =
        \\ };
        \\}
        \\fn run(n: u8) !?Result {
        \\    const node = Node{ .id = n };
        \\    return choose(&node);
        \\}
        \\export fn start() u8 { return (run(7) catch unreachable).?.node.id; }
    ;
    try tests.checkSource(&s, head ++ "&global" ++ tail, "start", 42);
    gpa.free(try s.compile(head ++ "node" ++ tail, "start"));
}

test "forwarded fallible optional records run the presence branch" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u32 };
        \\fn make(n: u32) error{Bad}!?Item {
        \\    if (n == 0) return null;
        \\    if (n == 1) return error.Bad;
        \\    return Item{ .n = n };
        \\}
        \\fn forward(n: u32, out: *u8) !?Item {
        \\    const item = try make(n);
        \\    if (item != null) out.* = 42;
        \\    return item;
        \\}
        \\export fn start() u8 {
        \\    var out: u8 = 0;
        \\    if ((forward(0, &out) catch unreachable) != null) return 2;
        \\    if (forward(1, &out) != error.Bad) return 3;
        \\    if (out != 0) return 4;
        \\    const item = forward(5, &out) catch unreachable;
        \\    if (item.?.n != 5) return 1;
        \\    return out;
        \\}
    , "start", 42);
}

test "catch return guards a switch of plain and fallible integers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn first(n: u8) error{Bad}!u21 {
        \\    if (n == 0) return error.Bad;
        \\    return 300 + @as(u21, n);
        \\}
        \\fn second(n: u8) error{Invalid}!u21 {
        \\    if (n == 0) return error.Invalid;
        \\    return 700 + @as(u21, n);
        \\}
        \\fn read(mode: u8, n: u8, count: *u32) u32 {
        \\    defer count.* += 1;
        \\    const value = switch (mode) {
        \\        0 => n,
        \\        1 => first(n),
        \\        2 => second(n),
        \\        else => unreachable,
        \\    } catch return 10 + @as(u32, mode);
        \\    return value + 1;
        \\}
        \\export fn start() u32 {
        \\    var count: u32 = 0;
        \\    const sum = read(0, 5, &count) + read(1, 4, &count) + read(2, 7, &count) + read(1, 0, &count) + read(2, 0, &count);
        \\    return sum + count;
        \\}
    , "start", 1047);
}

test "labeled catch switch arm joins its value and its assignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(n: u32) error{Bad, Large}!u32 {
        \\    if (n > 9) return error.Large;
        \\    return n;
        \\}
        \\fn read(n: u32) u32 {
        \\    var count: u32 = 1;
        \\    const value = get(n) catch |err| switch (err) {
        \\        error.Bad => unreachable,
        \\        error.Large => fallback: {
        \\            count += 2;
        \\            break :fallback 7;
        \\        },
        \\    };
        \\    return count * 10 + value;
        \\}
        \\export fn start() u32 {
        \\    if (read(4) != 14 or read(11) != 37) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "catch switch joins both words of a recovered integer and the handler's writes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(ok: bool) error{Bad, Overflow}!u113 {
        \\    if (!ok) return error.Overflow;
        \\    return (1 << 100) + 5;
        \\}
        \\fn run(ok: bool) u8 {
        \\    var x: u8 = 2;
        \\    const n = read(ok) catch |err| switch (err) {
        \\        error.Bad => unreachable,
        \\        error.Overflow => blk: {
        \\            x += 3;
        \\            break :blk 1 << 101;
        \\        },
        \\    };
        \\    return @as(u8, @intCast(n >> 100)) + @as(u8, @truncate(n)) + x;
        \\}
        \\export fn start() u8 { return @intFromBool(run(true) == 8 and run(false) == 7); }
    , "start", 1);
}

test "a wider catch switch recovery sets the joined integer width" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(ok: bool) error{Missing}!u8 {
        \\    if (!ok) return error.Missing;
        \\    return 255;
        \\}
        \\fn read(ok: bool) u32 {
        \\    const value = get(ok) catch |err| switch (err) {
        \\        error.Missing => fallback: {
        \\            break :fallback @as(u32, 700);
        \\        },
        \\    };
        \\    return value;
        \\}
        \\export fn start() u32 { return read(false) - read(true); }
    , "start", 445);
}

test "a captured catch return leaves the destination untouched on error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { n: u32, neighbor: u8 };
        \\fn read(mode: u8) error{Denied,Unknown,Invalid}!u32 {
        \\    switch (mode) {
        \\        0 => return 23,
        \\        1 => return error.Denied,
        \\        2 => return error.Invalid,
        \\        else => return error.Unknown,
        \\    }
        \\}
        \\fn load(result: *Entry, mode: u8) error{Denied,Unknown}!void {
        \\    result.n = read(mode) catch |err| return switch (err) {
        \\        error.Denied => |e| e,
        \\        else => blk: {
        \\            result.neighbor += 1;
        \\            switch (err) {
        \\                error.Unknown => |e| break :blk e,
        \\                else => break :blk error.Denied,
        \\            }
        \\        },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var result: Entry = .{ .n = 7, .neighbor = 17 };
        \\    if (load(&result, 1)) return 1 else |err| if (err != error.Denied) return 2;
        \\    if (load(&result, 2)) return 3 else |err| if (err != error.Denied) return 4;
        \\    if (load(&result, 3)) return 5 else |err| if (err != error.Unknown) return 6;
        \\    if (result.n != 7) return 7;
        \\    load(&result, 0) catch return 8;
        \\    return @intCast(result.n + result.neighbor);
        \\}
    , "start", 42);
}

test "a captured catch return does not repeat a stored call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var calls: u8 = 0;
        \\fn read() error{Empty}!u8 {
        \\    calls += 1;
        \\    if (calls == 1) return error.Empty;
        \\    return 40;
        \\}
        \\fn load(out: *u8) error{Empty}!void {
        \\    const saved = read();
        \\    out.* = saved catch |err| return err;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 7;
        \\    if (load(&n)) return 1 else |e| if (e != error.Empty or n != 7) return 2;
        \\    load(&n) catch return 3;
        \\    return n + calls;
        \\}
    , "start", 42);
}

test "a labeled catch switch writes the fallback bytes only on failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn write(n: u8, buf: []u8) error{A,B}!u3 {
        \\    if (n == 0) return error.A;
        \\    if (n == 1) return error.B;
        \\    buf[0] = n;
        \\    return 1;
        \\}
        \\fn run(n: u8) u8 {
        \\    var buf: [4]u8 = undefined;
        \\    const len = write(n, &buf) catch |e| switch (e) {
        \\        error.A, error.B => blk: {
        \\            buf[0..3].* = "abc".*;
        \\            break :blk 3;
        \\        },
        \\    };
        \\    return buf[len - 1];
        \\}
        \\export fn start() u8 { return run(0) + run(1) + run(7); }
    , "start", 205);
}

test "generic fallible comptime numbers preserve the payload and error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn double(comptime T: type, x: T) !T {
        \\    if (x == 0) return error.Zero;
        \\    return x + x;
        \\}
        \\fn isZero(result: anytype) bool {
        \\    if (result) |_| return false else |err| return err == error.Zero;
        \\}
        \\export fn start() u8 {
        \\    if ((double(comptime_int, -123456789123456789123) catch unreachable) != -246913578246913578246) return 1;
        \\    if ((double(comptime_float, 1.25) catch unreachable) != 2.5) return 2;
        \\    if ((double(comptime_int, 0) catch 13) != 13) return 3;
        \\    if (!isZero(double(comptime_float, 0.0))) return 4;
        \\    return 0;
        \\}
    , "start", 0);
}

test "nested cleanups publish local writes in exit order on success, error and labeled break" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn step(mode: u8) error{Stop}!u8 {
        \\    if (mode == 1) return error.Stop;
        \\    return 4;
        \\}
        \\fn run(mode: u8, out: *u32) !void {
        \\    var n: u32 = 0;
        \\    defer out.* = n;
        \\    errdefer n = n * 10 + 9;
        \\    outer: while (true) {
        \\        defer n = n * 10 + 6;
        \\        errdefer n = n * 10 + 5;
        \\        const x = blk: {
        \\            defer n = n * 10 + 3;
        \\            errdefer { n = n * 10 + 2; }
        \\            defer n = n * 10 + 1;
        \\            if (mode == 2) break :outer;
        \\            const v = try step(mode);
        \\            break :blk v;
        \\        };
        \\        n = n * 10 + x;
        \\        break;
        \\    }
        \\    n = n * 10 + 7;
        \\}
        \\export fn start() u8 {
        \\    var n: u32 = 0;
        \\    run(0, &n) catch return 1;
        \\    if (n != 13467) return 2;
        \\    if (run(1, &n)) |_| return 3 else |_| {}
        \\    if (n != 123569) return 4;
        \\    run(2, &n) catch return 5;
        \\    if (n != 1367) return 6;
        \\    return 42;
        \\}
    , "start", 42);
}

test "loop return runs errdefer only on the failing iteration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn mark(p: *u32) void { p.* += 1; }
        \\fn get(bad: bool) error{Bad}!u8 { if (bad) return error.Bad; return 7; }
        \\fn run(n: u8, bad: bool, hits: *u32) error{Bad}!u8 {
        \\    var i = n;
        \\    while (i != 0) {
        \\        i -= 1;
        \\        errdefer mark(hits);
        \\        if (i != 0) continue;
        \\        return get(bad);
        \\    }
        \\    return 2;
        \\}
        \\export fn start() u32 {
        \\    var hits: u32 = 0;
        \\    const a = run(0, true, &hits) catch return 1;
        \\    const b = run(2, false, &hits) catch return 2;
        \\    const c = run(3, true, &hits) catch 9;
        \\    return hits * 100 + a + b + c;
        \\}
    , "start", 118);
}

test "comptime loop errdefer stores through a pointer only on failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn scan(text: []const u8, end: *usize) error{Bad}!void {
        \\    var i: usize = 0;
        \\    while (i != text.len) : (i += 1) {
        \\        errdefer end.* = i + 1;
        \\        if (text[i] == '!') return error.Bad;
        \\    }
        \\}
        \\fn run() usize {
        \\    var end: usize = 99;
        \\    scan("ok", &end) catch return 0;
        \\    if (end != 99) return 1;
        \\    scan("abc!d", &end) catch return end;
        \\    return 2;
        \\}
        \\export fn start() usize { return comptime run(); }
    , "start", 4);
}

test "return from a by-value array loop runs writable deferred calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn mark(out: *u8) void { out.* += 10; }
        \\fn scan(out: *u8, needle: u8) error{Found}!void {
        \\    defer mark(out);
        \\    var a = [_]u8{ 1, 2 };
        \\    a[1] = 3;
        \\    for (a) |n| {
        \\        if (n == needle) return error.Found;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var out: u8 = 1;
        \\    scan(&out, 2) catch return 0;
        \\    scan(&out, 3) catch return out;
        \\    return 2;
        \\}
    , "start", 21);
}

test "an inline return cannot invalidate the caller's by-value array loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn set(a: []u8) void { a[1] = 9; }
        \\inline fn update(a: []u8) void { defer set(a); return; }
        \\export fn start() u8 {
        \\    var a = [_]u8{ 1, 2 };
        \\    var sum: u8 = 0;
    ;
    const tail = ") |n| { sum += n; update(&a); } return sum; }";
    try tests.checkSource(&s, head ++ "for (&a" ++ tail, "start", 10);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "for (a" ++ tail, "start"));
}

test "loop errdefer stores the failing index through a pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn scan(text: []const u8, end: *usize) error{Bad}!void {
        \\    for (text, 0..) |c, i| {
        \\        errdefer end.* = i;
        \\        switch (c) {
        \\            '!' => return error.Bad,
        \\            '.' => break,
        \\            else => {},
        \\        }
        \\    } else {
        \\        defer end.* = text.len;
        \\        if (end.* == 2) return error.Bad;
        \\    }
        \\}
        \\export fn start() usize {
        \\    var end: usize = 99;
        \\    scan("ok.", &end) catch return 0;
        \\    if (end != 99) return 1;
        \\    scan("ok", &end) catch return 4;
        \\    if (end != 2) return 5;
        \\    if (scan("some", &end)) |_| return 7 else |_| {}
        \\    if (end != 4) return 6;
        \\    scan("abc!d", &end) catch return end;
        \\    return 2;
        \\}
    , "start", 3);
}

test "an expanded try in a nested slice break skips both tails on failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(data: []const u8, fail: bool) error{Bad}![]const u8 {
        \\    if (fail) return error.Bad;
        \\    return data[1..];
        \\}
        \\inline fn pick(n: u8, data: []const u8, hits: *u32) ![]const u8 {
        \\    const bytes = out: {
        \\        if (n != 0) {
        \\            if (n == 1) break :out data;
        \\            if (n < 4) break :out try read(data, n == 3);
        \\        }
        \\        hits.* += 1;
        \\        const rest = try read(data[1..], n == 4);
        \\        break :out rest;
        \\    };
        \\    hits.* += 10;
        \\    return bytes;
        \\}
        \\fn run(n: u8, hits: *u32) u32 {
        \\    const bytes = pick(n, "abcd", hits) catch return 5;
        \\    return @intCast(bytes.len);
        \\}
        \\export fn start() u32 {
        \\    var hits: u32 = 0;
        \\    const a = run(0, &hits);
        \\    const b = run(1, &hits);
        \\    const c = run(2, &hits);
        \\    const d = run(3, &hits);
        \\    if (run(4, &hits) != 5) return 0;
        \\    return hits * 10000 + a * 1000 + b * 100 + c * 10 + d;
        \\}
    , "start", 322435);
}

test "catch switch initializes a record inside an optional union through a pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const R = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\const U = union(enum) { val: R, other: void };
        \\const Q = struct { item: ?U = null };
        \\fn set(q: *Q, ok: bool) !void {
        \\    q.item = .{ .val = parse(ok) catch |err| switch (err) { error.Bad => return error.Invalid } };
        \\}
        \\fn run(ok: bool) !u8 {
        \\    var q: Q = .{};
        \\    try set(&q, ok);
        \\    return q.item.?.val.n;
        \\}
        \\export fn start() u8 {
        \\    const a = run(false) catch 5;
        \\    const b = run(true) catch 7;
        \\    return a + b;
        \\}
        \\fn parse(ok: bool) error{Bad}!
    ;
    const tail = " { if (!ok) return error.Bad; return .{ .n = 42 }; }";
    try tests.checkSource(&s, source ++ "R" ++ tail, "start", 47);
    try testing.expectError(error.TypeMismatch, s.compile(source ++ "Other" ++ tail, "start"));
}

test "stored wide error unions forward both words and remap failures" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(fail: bool) error{Bad}!u128 {
        \\    if (fail) return error.Bad;
        \\    return 0x123456789abcdef0_0123456789abcdef;
        \\}
        \\fn relay(fail: bool) error{Other, Bad}!u128 {
        \\    const stored = read(fail);
        \\    return stored;
        \\}
        \\export fn start() u8 {
        \\    if (@TypeOf(123, read(false)) != error{Bad}!u128) return 5;
        \\    if (@TypeOf(read(true), error.Other) != error{Other, Bad}!u128) return 6;
        \\    const x = relay(false) catch return 1;
        \\    if (x != 0x123456789abcdef0_0123456789abcdef) return 2;
        \\    if (relay(true)) |_| return 3 else |err| if (err != error.Bad) return 4;
        \\    return 42;
        \\}
    , "start", 42);
}

test "typed generic error unions accept wide successes and remap failures" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(fail: bool) error{Bad}!i128 {
        \\    if (fail) return error.Bad;
        \\    return -0x123456789abcdef0_0123456789abcdef;
        \\}
        \\fn check(comptime T: type, a: T, b: T, c: T) u8 {
        \\    const x = a catch return 1;
        \\    const y = b catch return 2;
        \\    if (x != y) return 3;
        \\    if (c) |_| return 4 else |err| if (err != error.Bad) return 5;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    return check(error{Absent, Bad}!i128, -0x123456789abcdef0_0123456789abcdef, read(false), read(true));
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn check(comptime T: type, x: T) u8 { return if (x) |_| 1 else |_| 2; }
        \\export fn start() u8 { return check(error{Bad}!i128, error.Other); }
    , "start"));
}

test "generic fallible extended float returns preserve both words and status" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Bad};
        \\fn read(comptime T: type, fail: bool) E!T { if (fail) return error.Bad; return 0x1.000000000000001p0; }
        \\fn relay(fail: bool) error{Other, Bad}!f128 { return read(f128, fail); }
        \\export fn start() u8 {
        \\    const x = read(f80, false) catch return 1;
        \\    const y = relay(false) catch return 2;
        \\    if (relay(true)) |_| return 3 else |err| if (err != error.Bad) return 4;
        \\    return if (x > 1.0 and y > 1.0) 42 else 5;
        \\}
    , "start", 42);
}

test "anytype preserves the status and payload of fallible extended floats" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{ Bad, Worse };
        \\fn read(comptime T: type, ok: bool) E!T {
        \\    if (!ok) return error.Worse;
        \\    return 1.25;
        \\}
        \\fn check(arg: anytype) u8 {
        \\    if (arg) |value| {
        \\        return if (value == 1.25) 40 else 0;
        \\    } else |err| {
        \\        return if (err == error.Worse) 2 else 0;
        \\    }
        \\}
        \\export fn run() u8 {
        \\    return check(read(f80, true)) + check(read(f128, false));
        \\}
    , "run", 42);
}

test "inferred optional frame reports the error at its producer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.ComptimeError, s.begin(
        \\fn bad(n: u8) !?u32 {
        \\    if (n == 1) return error.Bad;
        \\    @compileError("bad optional producer");
        \\}
        \\fn read(n: u8) error{A,Bad}!?u32 { return try bad(n); }
        \\export fn start() u32 { return (read(2) catch return 1) orelse 0; }
    , "start"));
    try testing.expectEqual(3, s.diagnostic.?.location.line);
    try testing.expectEqualStrings("bad optional producer", s.diagnostic.?.reason.lowering);
}

test "shared inferred optional calls keep distinct failures without expanding every path" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Index = enum(u32) { first = 0, last = 12 };
        \\fn leaf(n: u8) !?Index {
        \\    if (n == 0) return error.Z;
        \\    if (n == 1) return error.A;
        \\    if (n == 2) return null;
        \\    return .last;
        \\}
        \\fn a(n: u8) !?Index { return try leaf(n) orelse try leaf(n); }
        \\fn b(n: u8) !?Index { return try a(n) orelse try a(n); }
        \\fn c(n: u8) !?Index { return try b(n) orelse try b(n); }
        \\fn d(n: u8) !?Index { return try c(n) orelse try c(n); }
        \\fn e(n: u8) !?Index { return try d(n) orelse try d(n); }
        \\fn f(n: u8) !?Index { return try e(n) orelse try e(n); }
        \\fn g(n: u8) !?Index { return try f(n) orelse try f(n); }
        \\fn h(n: u8) !?Index { return try g(n) orelse try g(n); }
        \\fn i(n: u8) !?Index { return try h(n) orelse try h(n); }
        \\fn j(n: u8) !?Index { return try i(n) orelse try i(n); }
    ;
    const check =
        \\fn check(n: u8) u32 {
        \\    const v = read(n) catch |err| switch (err) {
        \\        error.A => return 7,
        \\        error.Z => return 3,
        \\    };
        \\    return @backingInt(v orelse return 17);
        \\}
        \\export fn start() u32 { return check(0) * 2 + check(1) + check(2) + check(3); }
    ;
    // The execution harness holds eight frames. Exercise the same ranks
    // on a shallow path after compiling the full diamond.
    gpa.free(try s.compile(source ++ "fn read(n: u8) error{A,Z}!?Index { return try j(n); }" ++ check, "start"));
    try tests.checkSource(&s, source ++ "fn read(n: u8) error{A,Z}!?Index { return try a(n); }" ++ check, "start", 42);
}

test "inferred optional frames distinguish identical declaration indices across files and edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\fn left(n: u8) error{A,M,Z}!?u32 { return try @import("left.zig").leaf(n); }
        \\fn right(n: u8) error{A,M,Z}!?u32 { return try @import("right.zig").leaf(n); }
        \\fn check(n: u8) u32 {
        \\    _ = left(n) catch |err| switch (err) {
        \\        error.A => return 3,
        \\        error.M => return 7,
        \\        error.Z => return 11,
        \\    };
        \\    return 0;
        \\}
        \\export fn start() u32 {
        \\    const a = check(0);
        \\    _ = right(1) catch |err| switch (err) {
        \\        error.Z => return a * 2 + 11,
        \\        else => return 0,
        \\    };
        \\    return 1;
        \\}
    ;
    const prefix = "pub fn leaf(n: u8) !?u32 { if (n == 2) return error.M; return error.";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "left.zig", .bytes = prefix ++ "A; }" },
        .{ .path = "right.zig", .bytes = prefix ++ "Z; }" },
    };
    try tests.checkFiles(&s, &files, "start", 17);
    files[1].bytes = prefix ++ "Z; }";
    try tests.checkFiles(&s, &files, "start", 33);
}

test "orelse return guards a slice field initializer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { name: []const u8 };
        \\fn get(ok: bool) ?[]const u8 {
        \\    if (ok) return "abc";
        \\    return null;
        \\}
        \\fn read(ok: bool) !Entry {
        \\    return Entry{ .name = get(ok) orelse return error.Missing };
        \\}
        \\export fn start() u8 {
        \\    const e = read(true) catch return 1;
        \\    _ = read(false) catch return @intCast(39 + e.name.len);
        \\    return 2;
        \\}
    , "start", 42);
}

test "try stores a generic fallible optional record pointer in a field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const Mode = enum { some, none, fail };
        \\fn pick(item: *Item, comptime mode: Mode) !?*Item {
        \\    if (mode == .fail) return error.Bad;
        \\    if (mode == .none) return null;
        \\    return item;
        \\}
        \\const Box = struct { ptr: ?*Item };
        \\fn read() !u8 {
        \\    var item = Item{ .n = 10 };
        \\    var box = Box{ .ptr = null };
        \\    box.ptr = try pick(&item, .some);
        \\    if (box.ptr == null) return 2;
        \\    box.ptr = try pick(&item, .none);
        \\    if (box.ptr != null) return 4;
        \\    box.ptr = try pick(&item, .fail);
        \\    return 5;
        \\}
        \\export fn start() u8 { return read() catch 42; }
    , "start", 42);
}

test "expanded optional slice poll compares try with null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn next(i: u8, fail: bool) error{Bad}!?[]const u8 {
        \\    if (i < 2) return "";
        \\    if (fail) return error.Bad;
        \\    return null;
        \\}
        \\inline fn count(fail: bool) error{Bad}!u8 {
        \\    var i: u8 = 0;
        \\    while ((try next(i, fail)) != null) i += 1;
        \\    return i;
        \\}
        \\export fn start() u8 {
        \\    const n = count(false) catch return 1;
        \\    _ = count(true) catch return 40 + n;
        \\    return 3;
        \\}
    , "start", 42);
}

test "expanded optional enum poll distinguishes exhaustion from failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u32) { first = 0, last = 42 };
        \\const Reader = struct {
        \\    fail: bool,
        \\    fn next(r: *Reader, i: Index) error{Bad}!?Index {
        \\        if (r.fail) return error.Bad;
        \\        if (i == .first) return .last;
        \\        return null;
        \\    }
        \\    fn begin(_: *Reader) error{Bad}!?Index { return .first; }
        \\    inline fn walk(r: *Reader) error{Bad}!?Index {
        \\        var res = try r.begin() orelse return null;
        \\        while (try r.next(res)) |suffix| {
        \\            res = suffix;
        \\        }
        \\        return res;
        \\    }
        \\};
        \\export fn start() u32 {
        \\    var r = Reader{ .fail = false };
        \\    const a = r.walk() catch return 1;
        \\    r.fail = true;
        \\    _ = r.walk() catch return @backingInt(a orelse .first);
        \\    return 2;
        \\}
    , "start", 42);
}

test "inferred switch joins optional enum breaks and excludes returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Index = enum(u32) { first = 0, last = 14 };
        \\fn take(n: u8) ?u8 { return if (n == 0) null else n; }
        \\fn get(n: u8) error{Bad}!Index {
        \\    if (n == 3) return error.Bad;
        \\    return .first;
        \\}
        \\inline fn inner(key: u8, n: u8) error{Bad}!u32 {
        \\    const item = switch (key) {
        \\        0 => null,
        \\        4 => blk: {
        \\            if (take(n)) |_| {
        \\                const value = try get(n);
        \\                break :blk value;
        \\            } else {
        \\                break :blk null;
        \\            }
        \\        },
        \\        1, 2 => blk: {
        \\            if (take(n)) |_| {
        \\                if (take(n / 4)) |_| {
        \\                    if (n == 4) { return 6; } else { return 1; }
        \\                } else {
        \\                    const value = try get(n);
        \\                    _ = try get(n + 1);
        \\                    break :blk value;
        \\                }
        \\            } else {
        \\                break :blk null;
        \\            }
        \\        },
        \\        else => return 7,
        \\    };
        \\    return @backingInt(item orelse Index.last);
        \\}
        \\fn read(key: u8, n: u8) error{Bad}!u32 { return inner(key, n); }
    ;
    try tests.checkSource(&s, source ++
        \\export fn start() u32 {
        \\    const a = read(0, 1) catch return 1;
        \\    const b = read(1, 0) catch return 2;
        \\    const c = read(2, 1) catch return 3;
        \\    const d = read(3, 3) catch return 4;
        \\    return a + b + c + d;
        \\}
    , "start", 35);
    try tests.checkSource(&s, source ++
        \\export fn start() u32 {
        \\    const e = read(1, 4) catch return 5;
        \\    const f = read(2, 5) catch return 6;
        \\    _ = read(2, 2) catch return e + f;
        \\    return 0;
        \\}
    , "start", 7);
    try tests.checkSource(&s, source ++
        \\export fn start() u32 {
        \\    const g = read(4, 1) catch return 7;
        \\    _ = read(4, 3) catch return g + 8;
        \\    return 0;
        \\}
    , "start", 8);
}

test "conditional tuple fields call enum methods with optional enum arguments" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u32) { x = 42 };
        \\const Opt = enum(u32) {
        \\    none = 0, _,
        \\    pub fn fromOptional(i: ?Index) Opt {
        \\        return if (i) |v| @fromBackingInt(@backingInt(v)) else .none;
        \\    }
        \\};
        \\const Data = union { pair: struct { Opt, Opt }, other: u32 };
        \\fn read(items: []const Index) u32 {
        \\    const data = Data{ .pair = .{
        \\        if (items.len >= 1) .fromOptional(items[0]) else .none,
        \\        if (items.len >= 2) .fromOptional(items[1]) else .none,
        \\    } };
        \\    return @backingInt(data.pair[0]) + @backingInt(data.pair[1]);
        \\}
        \\export fn start() u32 { return read(&.{.x}); }
    , "start", 42);
}

test "inline orelse joins a failed try before resuming the caller" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fallback(n: u8) error{Bad}!u8 {
        \\    if (n == 2) return error.Bad;
        \\    return 7;
        \\}
        \\inline fn choose(x: ?u8, n: u8) error{Bad}!?u8 {
        \\    const value = x orelse { return try fallback(n); };
        \\    return value + 1;
        \\}
        \\fn check(x: ?u8, n: u8) u8 {
        \\    const value = choose(x, n) catch return 30;
        \\    return value orelse 90;
        \\}
        \\export fn start() u8 {
        \\    return check(4, 2) + check(null, 1) + check(null, 2);
        \\}
    , "start", 42);
}

test "optional enum switch joins labeled try results and null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Index = enum(u32) { first = 0, last = 14 };
        \\fn get(n: u8) error{Bad}!Index {
        \\    if (n == 3) return error.Bad;
        \\    return .first;
        \\}
        \\inline fn choose(n: u8, p: *u8) error{Bad}!u32 {
        \\    const item: ?Index = switch (n) {
        \\        1 => blk: {
        \\            p.* += 1;
        \\            break :blk try get(n);
        \\        },
        \\        2, 3 => blk: {
        \\            p.* += 2;
        \\            break :blk try get(n);
        \\        },
        \\        else => null,
        \\    };
        \\    return @backingInt(item orelse .last);
        \\}
        \\fn read(n: u8, p: *u8) error{Bad}!u32 { return choose(n, p); }
        \\export fn start() u8 {
        \\    var p: u8 = 0;
        \\    if ((read(0, &p) catch return 1) != 14 or p != 0) return 2;
        \\    if ((read(1, &p) catch return 3) != 0 or p != 1) return 4;
        \\    if ((read(2, &p) catch return 5) != 0 or p != 3) return 6;
        \\    _ = read(3, &p) catch return 37 + p;
        \\    return 7;
        \\}
    , "start", 42);
}

test "a returned union switch runs cleanup after each result or failed try" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { one: u8, many: u32 };
        \\fn get(n: u8) error{Bad}!u32 {
        \\    if (n == 3) return error.Bad;
        \\    return n;
        \\}
        \\fn read(n: u8, p: *u8) error{Bad}!Value {
        \\    defer p.* += 10;
        \\    return switch (n) {
        \\        1 => .{ .one = p.* },
        \\        else => .{ .many = try get(n) },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 5;
        \\    const a = read(1, &n) catch return 1;
        \\    const b = read(2, &n) catch return 2;
        \\    _ = read(3, &n) catch return n + a.one + @as(u8, @intCast(b.many));
        \\    return 3;
        \\}
    , "start", 42);
}

test "inline try exits before joining an enum with null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u32) { zero, other = 9, _ };
        \\fn get(n: u8) error{Bad}!E {
        \\    if (n == 2) return error.Bad;
        \\    return .zero;
        \\}
        \\inline fn read(n: u8) error{Bad}!u8 {
        \\    const e = if (n == 0) null else try get(n);
        \\    return @intCast(@backingInt(e orelse .other));
        \\}
        \\fn check(n: u8) u8 { return read(n) catch 33; }
        \\export fn start() u8 { return check(0) + check(1) + check(2); }
    , "start", 42);
}

test "discarded catch switches can resume after a void handler outside loops" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(n: u8) error{Missing, Fatal}!u8 {
        \\    if (n == 1) return error.Missing;
        \\    if (n == 2) return error.Fatal;
        \\    return 99;
        \\}
        \\fn mark(p: *u8) error{Full}!void { if (p.* > 20) return error.Full; p.* += 10; }
        \\fn check(n: u8, p: *u8) error{Fatal, Full}!void {
        \\    _ = read(n) catch |err| switch (err) {
        \\        error.Missing => try mark(p),
        \\        else => |e| return e,
        \\    };
        \\    p.* += 1;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    check(0, &n) catch return 1;
        \\    check(1, &n) catch return 2;
        \\    check(2, &n) catch return n;
        \\    return 3;
        \\}
    , "start", 12);
}

test "labeled null recovery runs only for the selected optional enum error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u32) { ok = 19, _ };
        \\fn get(n: u8) error{Missing, Fatal}!?E {
        \\    if (n == 0) return null;
        \\    if (n == 1) return error.Missing;
        \\    if (n == 2) return error.Fatal;
        \\    return .ok;
        \\}
        \\fn recover(n: u8, count: *u8) error{Fatal}!u8 {
        \\    const item = get(n) catch |err| switch (err) {
        \\        error.Fatal => |e| return e,
        \\        error.Missing => blk: { count.* += 1; break :blk null; },
        \\    };
        \\    if (item) |v| return @intCast(@backingInt(v));
        \\    return 4;
        \\}
        \\export fn start() u8 {
        \\    var count: u8 = 0;
        \\    const a = recover(0, &count) catch return 1;
        \\    const b = recover(1, &count) catch return 2;
        \\    const c = recover(3, &count) catch return 3;
        \\    return recover(2, &count) catch return a + b + c + 15 * count;
        \\}
    , "start", 42);
}

test "returned catch block retries or returns an error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(n: u16) error{Empty}!u16 {
        \\    if (n < 10) return error.Empty;
        \\    return n;
        \\}
        \\fn recover(n: u16) error{End}!u16 {
        \\    return read(n) catch retry: {
        \\        if (n != 0) {
        \\            break :retry read(n * 4) catch return error.End;
        \\        } else {
        \\            return error.End;
        \\        }
        \\    };
        \\}
        \\export fn start() u16 {
        \\    const a = recover(26) catch return 1;
        \\    const b = recover(4) catch return 2;
        \\    if (a != 26 or b != 16) return 3;
        \\    if ((recover(0) catch 99) != 99) return 4;
        \\    return recover(1) catch 42;
        \\}
    , "start", 42);
}

test "both branches break to one value label and try bypasses its join" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn step(n: u32) !void { if (n == 99) return error.Bad; }
        \\fn pick(n: u32) !u32 {
        \\    const ident = blk: {
        \\        if (n > 10) {
        \\            try step(n);
        \\            break :blk n + 1;
        \\        } else {
        \\            break :blk n;
        \\        }
        \\    };
        \\    return ident;
        \\}
        \\export fn start() u32 {
        \\    const a = pick(38) catch return 0;
        \\    const b = pick(3) catch return 0;
        \\    const c = pick(99) catch return a + b;
        \\    return c;
        \\}
    , "start", 42);
}

test "generic indirect error arguments keep the payload and remap the status" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = error{Busy, Closed};
        \\fn get(closed: bool) error{Closed}!usize { if (closed) return error.Closed; return 4294967300; }
        \\fn read(comptime T: type, actual: T) u8 {
        \\    if (actual) |n| return if (n == 4294967300) 40 else 1 else |err| return if (err == error.Closed) 2 else 3;
        \\}
        \\export fn start() u8 { return read(E!usize, get(false)) + read(E!usize, get(true)); }
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "generic error union parameter keeps the status of a void payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Closed};
        \\fn read(comptime T: type, v: T) u8 { _ = v catch return 40; return 2; }
        \\export fn start() u8 { return read(E!void, error.Closed) + read(E!void, {}); }
    , "start", 42);
}

test "factory methods return the captured scalar in an error union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Closed};
        \\fn Queue(comptime T: type) type { return struct {
        \\    item: T,
        \\    fn get(q: *@This(), closed: bool) E!T { if (closed) return error.Closed; return q.item; }
        \\}; }
        \\export fn start() u8 {
        \\    var q: Queue(u8) = .{ .item = 42 };
        \\    if (q.get(true)) |_| return 2 else |_| {}
        \\    return q.get(false) catch return 1;
        \\}
    , "start", 42);
}

test "an inferred method catch can propagate or break past the payload use" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn load(fail: bool) error{Bad}!u8 { if (fail) return error.Bad; return 8; }
        \\const S = struct {
        \\    fn run(fail: bool, stop: bool) !u8 {
        \\        var n: u8 = 3;
        \\        exit: {
        \\            const x = load(fail) catch |err| {
        \\                if (stop) return err;
        \\                break :exit;
        \\            };
        \\            n += x;
        \\        }
        \\        return n;
        \\    }
        \\};
        \\fn outer(fail: bool, stop: bool) error{Bad}!u8 { return try S.run(fail, stop); }
        \\export fn start() u8 { return (outer(true,true) catch 21) + (outer(true,false) catch 40) + (outer(false,true) catch 60); }
    , "start", 35);
}

test "a forwarded fallible slice checks the receiver's backing storage after edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Inner = struct {
        \\    bytes: []const u8,
        \\    fn view(self: *Inner) error{Empty}![]const u8 {
        \\        if (self.bytes.len == 0) return error.Empty;
        \\        return
    ;
    const tail =
        \\;
        \\    }
        \\};
        \\const Outer = struct { inner: Inner };
        \\fn read() ![]const u8 {
        \\    var a = [_]u8{ 1, 2 };
        \\    var o: Outer = .{ .inner = .{ .bytes = &a } };
        \\    return o.inner.view();
        \\}
        \\export fn start() u8 { const v = read() catch return 1; return v[1]; }
    ;
    try tests.checkSource(&s, head ++ " \"outside\"" ++ tail, "start", 'u');
    gpa.free(try s.compile(head ++ " self.bytes" ++ tail, "start"));
    try tests.checkSource(&s, head ++ " \"safe\"" ++ tail, "start", 'a');
}

test "error diagnostics distinguish discarded values from their addresses" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn start() u8 { const v: error{Bad} = undefined;\n";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "_ = v; return 42; }", "start"));
    try testing.expectEqualStrings("error set is discarded", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(2, s.diagnostic.?.location.line);
    try testing.expectEqual(5, s.diagnostic.?.location.column);
    try testing.expectEqual(0, s.diagnostic.?.notes.len);
    try tests.checkSource(&s, head ++ "_ = &v; return 42; }", "start", 42);
    const call = "fn make() !u8 { return 42; } export fn start() u8 { ";
    try testing.expectError(error.TypeMismatch, s.begin(call ++ "_ = make(); return 42; }", "start"));
    try testing.expectEqualStrings("error union is discarded", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("consider using 'try', 'catch', or 'if'", s.diagnostic.?.notes[0].message);
    try tests.checkSource(&s, call ++ "_ = &make(); return 42; }", "start", 42);
    try tests.checkSource(&s, call ++ "return make() catch 0; }", "start", 42);
}

test "error diagnostics name the unhandled receiver before looking up methods" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const S = struct { fn make() !S { return error.No; } fn run(_: S) u8 { return 0; } }; export fn start() u8 { const v = S.make()";
    const tail = "; return v.run(); }";
    try testing.expectError(error.MissingMember, s.begin(head ++ tail, "start"));
    try testing.expectEqualStrings("no field or member function named 'run' in '@typeInfo(@typeInfo(@TypeOf(root.S.make)).@\"fn\".return_type.?).error_union.error_set!root.S'", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("consider using 'try', 'catch', or 'if'", s.diagnostic.?.notes[0].message);
    try tests.checkSource(&s, head ++ " catch return 42" ++ tail, "start", 42);
}

test "error diagnostics distinguish a union field default from a fallible type expression" {
    var s = Session.init(gpa);
    defer s.deinit();
    const init = "export fn start() u8 { const v = S{}; return v.n; }";
    try testing.expectError(error.TypeMismatch, s.begin("const S = struct { n: u8 = @as(error{}!u8, 42) };" ++ init, "start"));
    try testing.expectEqualStrings("expected type 'u8', found 'error{}!u8'", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("cannot convert error union to payload type", s.diagnostic.?.notes[0].message);
    try tests.checkSource(&s, "const S = struct { n: u8 = 42 };" ++ init, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn make() !type { return u16; }
        \\const T = make();
        \\const S = struct { n: T };
        \\export fn start() usize { return @sizeOf(S); }
    , "start"));
    try testing.expectEqualStrings("expected type 'type', found 'error{}!type'", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(3, s.diagnostic.?.location.line);
}

test "error diagnostics distinguish invalid optional children and unwrapping the only value" {
    var s = Session.init(gpa);
    defer s.deinit();
    const entry = "export fn start() u8 { return 42; }";
    try testing.expectError(error.TypeMismatch, s.begin("comptime { _ = ?@TypeOf(null); }" ++ entry, "start"));
    try testing.expectEqualStrings("type '@TypeOf(null)' cannot be optional", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.TypeMismatch, s.begin("comptime { _ = ?anyopaque; }" ++ entry, "start"));
    try testing.expectEqualStrings("opaque type 'anyopaque' cannot be optional", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, "comptime { _ = ?u16; }" ++ entry, "start", 42);
    try testing.expectError(error.ComptimeError, s.begin(
        \\var state: ?error{} = null;
        \\fn read() !void { return state.?; }
        \\export fn start() u8 { comptime read() catch |e| switch (e) {}; return 42; }
    , "start"));
    try testing.expectEqualStrings("unable to unwrap null", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("called at comptime here", s.diagnostic.?.notes[0].message);
    try testing.expectEqual(3, s.diagnostic.?.notes[0].location.line);
    try tests.checkSource(&s, "fn read() !void {} export fn start() u8 { comptime read() catch |e| switch (e) {}; return 42; }", "start", 42);
}

test "target builtins are checked only in reached bodies" {
    var s = Session.init(gpa);
    defer s.deinit();
    const helper = "fn grow() void { _ = @wasmMemoryGrow(0, 1); }\n";
    const start = "export fn start() u8 { return 42; }";
    try tests.checkSource(&s, helper ++ start, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(helper ++ "export fn start() u8 { grow(); return 42; }", "start"));
    try testing.expectEqualStrings("builtin @wasmMemoryGrow is available when targeting WebAssembly; targeted CPU architecture is x86_64", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(22, s.diagnostic.?.location.column);

    const branch = "export fn start() usize { return if (enabled) @wasmMemorySize(0) else 42; }";
    try tests.checkSource(&s, "const enabled = false;" ++ branch, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin("const enabled = true;" ++ branch, "start"));
    try testing.expectEqualStrings("builtin @wasmMemorySize is available when targeting WebAssembly; targeted CPU architecture is x86_64", s.diagnostic.?.reason.lowering);

    try testing.expectError(error.TypeMismatch, s.begin("comptime { _ = @SpirvType(.{ .runtime_array = u32 }); }\n" ++ start, "start"));
    try testing.expectEqualStrings("builtin @SpirvType is only available when targeting SPIR-V; targeted CPU architecture is x86_64", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(16, s.diagnostic.?.location.column);
}

test "subset diagnostics keep declaration order and distinguish anyerror from inferred sets" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn check(e: error{Z,A,B}) u8 {
        \\    const x: error{A} = e;
        \\    return if (x == error.A) 42 else 0;
        \\}
        \\export fn start() u8 { return check(error.A); }
    , "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("expected type 'error{A}', found 'error{A,B,Z}'", d.reason.lowering);
    try testing.expectEqual(2, d.notes.len);
    try testing.expectEqualStrings("'error.Z' not a member of destination error set", d.notes[0].message);
    try testing.expectEqualStrings("'error.B' not a member of destination error set", d.notes[1].message);
    const body = "!u8 { return 42; } export fn start() u8 { const x: error{A}!u8 = get(); return x catch 0; }";
    try testing.expectError(error.TypeMismatch, s.begin("fn get() anyerror" ++ body, "start"));
    try testing.expectEqualStrings("expected type 'error{A}!u8', found 'anyerror!u8'", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("global error set cannot cast into a smaller set", s.diagnostic.?.notes[0].message);
    try tests.checkSource(&s, "fn get() " ++ body, "start", 42);
}

test "a specialized anyerror result checks its destination before its body" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\export fn start() u8 {
        \\    var items: []u16 = undefined;
        \\    items = make(u16);
        \\    return 0;
        \\}
        \\fn make(comptime T: type) anyerror!T { unreachable; }
    ;
    try testing.expectError(error.TypeMismatch, s.begin(source, "start"));
    try testing.expectEqualStrings("expected type '[]u16', found 'anyerror!u16'", s.diagnostic.?.reason.lowering);
}

test "optional error union widening preserves null, error rank and payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn get(n: u8) ?error{Z}!u32 {
        \\    if (n == 0) return null;
        \\    if (n == 1) return error.Z;
        \\    return 42;
        \\}
        \\fn read(n: u8) E!u32 {
        \\    const x: ?E!u32 = get(n);
        \\    if (x == null) return 31;
        \\    const v = try x.?;
        \\    return v;
        \\}
        \\fn check(n: u8) u8 {
        \\    const v = read(n) catch |e| return if (e == error.Z) 17 else 9;
        \\    return @intCast(v);
        \\}
        \\export fn start() u8 { return check(
    ;
    try testing.expectError(error.TypeMismatch, s.begin("const E = error{A};" ++ source ++ "0); }", "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("expected type '?error{A}!u32', found '?error{Z}!u32'", d.reason.lowering);
    try testing.expectEqualStrings("optional type child 'error{Z}!u32' cannot cast into optional type child 'error{A}!u32'", d.notes[0].message);
    try testing.expectEqualStrings("'error.Z' not a member of destination error set", d.notes[1].message);
    inline for (.{ "0", "1", "2" }, .{ 31, 17, 42 }) |arg, expected| {
        try tests.checkSource(&s, "const E = error{A,Z};" ++ source ++ arg ++ "); }", "start", expected);
    }
}

test "error set diagnostics point to the offending operand or operator" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{
        .{ "u8 || u16", 1, "expected error set type, found 'u8'" },
        .{ "error{} || u16", 12, "expected error set type, found 'u16'" },
        .{ "i32!u8", 1, "expected error set type, found 'i32'" },
        .{ "error.Z <= error.A", 9, "operator <= not allowed for type 'error{A,Z}'" },
        .{ "error.A & error.B", 9, "invalid operands to binary bitwise expression: 'error_set' and 'error_set'" },
    }) |case| {
        try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { const E =\n" ++ case[0] ++ "; _ = E; return 0; }", "start"));
        try testing.expect(s.diagnostic.?.reason == .lowering);
        try testing.expectEqualStrings(case[2], s.diagnostic.?.reason.lowering);
        try testing.expectEqual(case[1], s.diagnostic.?.location.column);
    }
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { if (\ntrue || false) return 1; return 0; }", "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("expected error set type, found 'bool'", d.reason.lowering);
    try testing.expectEqual(1, d.location.column);
    try testing.expectEqual(6, d.notes[0].location.column);
    try testing.expectEqualStrings("'||' merges error sets; 'or' performs boolean OR", d.notes[0].message);
}

test "error set diagnostics resolve bitwise operands in a file initializer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const A = error.First;
        \\const E = A | error.Second;
        \\export fn start() u8 { const x: E = undefined; _ = x; return 0; }
    , "start"));
    try testing.expectEqualStrings("invalid operands to binary bitwise expression: 'error_set' and 'error_set'", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(2, s.diagnostic.?.location.line);
    try testing.expectEqual(13, s.diagnostic.?.location.column);
}

test "error set diagnostics distinguish missing members and invalid casts" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn start() u8 { const E = error{Z,A}; const x";
    const tail = "; _ = x; return 0; }";
    inline for (.{ "E.Bad", "@field(E, \"Bad\")" }) |field| {
        try testing.expectError(error.MissingMember, s.begin(head ++ " = " ++ field ++ tail, "start"));
        try testing.expect(s.diagnostic.?.reason == .lowering);
        try testing.expectEqualStrings("no error named 'Bad' in 'error{A,Z}'", s.diagnostic.?.reason.lowering);
    }
    inline for (.{
        .{ "E = @errorCast(error{B,A}.B)", "'error.B' not a member of error set 'error{A,Z}'" },
        .{ "E = @errorCast(error.B)", "error sets 'error{B}' and 'error{A,Z}' have no common errors" },
        .{ "E = @errorCast(1)", "expected error set or error union type, found 'comptime_int'" },
        .{ "i32 = @errorCast(E.A)", "expected error set or error union type, found 'int'" },
        .{ "E = .A", "expected type 'error{A,Z}', found '@EnumLiteral()'" },
    }) |case| {
        try testing.expectError(error.TypeMismatch, s.begin(head ++ ": " ++ case[0] ++ tail, "start"));
        try testing.expectEqualStrings(case[1], s.diagnostic.?.reason.lowering);
    }
    try tests.checkSource(&s, head ++ ": E = @errorCast(error{B,A}.A); return if (x == (E || error{B}).A) 42 else 0; }", "start", 42);
}

test "a labeled loop returns a named error only on exhaustion" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn find(want: usize) !usize {
        \\    const index = found: {
        \\        var i: usize = 0;
        \\        while (i < 3) : (i += 1) {
        \\            if (i == want) break :found i;
        \\        }
        \\        return error.Missing;
        \\    };
        \\    return index + 1;
        \\}
        \\export fn start() usize { return (find(2) catch 0) * 10 + (find(3) catch 7); }
    , "start", 37);
}

test "a returned label retries a failed record catch before publishing the payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { id: u32 };
        \\fn open(n: u8) error{Retry, Missing, Denied}!Entry {
        \\    if (n == 0) return error.Retry;
        \\    if (n == 1) return error.Missing;
        \\    if (n == 2) return error.Denied;
        \\    return .{ .id = n };
        \\}
        \\fn find(n: u8) !?Entry {
        \\    return found: {
        \\        var first = true;
        \\        again: while (true) {
        \\            if (first) {
        \\                break :found open(n) catch |err| switch (err) {
        \\                    error.Retry => { first = false; continue :again; },
        \\                    error.Missing => return null,
        \\                    error.Denied => |e| return e,
        \\                };
        \\            } else return .{ .id = 3 };
        \\        }
        \\    };
        \\}
        \\fn check(n: u8) u32 {
        \\    const entry = find(n) catch return 7;
        \\    return if (entry) |e| e.id else 5;
        \\}
        \\export fn start() u32 { return check(0)*1000 + check(1)*100 + check(2)*10 + check(9); }
    , "start", 3579);
}

test "a record catch joins null but excludes a conditional retry or return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { id: u32 };
        \\fn open(n: u8) error{Retry, Missing, Denied}!Entry {
        \\    if (n == 0) return error.Retry;
        \\    if (n == 1) return error.Missing;
        \\    if (n == 2) return error.Denied;
        \\    return .{ .id = n };
        \\}
        \\fn find(n: u8) !u32 {
        \\    var i = n;
        \\    while (true) {
        \\        const item = open(i) catch |err| switch (err) {
        \\            error.Retry, error.Missing => |e| if (e == error.Retry) {
        \\                i = 3;
        \\                continue;
        \\            } else return error.Bad,
        \\            error.Denied => none: { break :none null; },
        \\        };
        \\        if (item) |v| return v.id;
        \\        return 9;
        \\    }
        \\}
        \\export fn start() u32 {
        \\    if ((find(2) catch 7) != 9) return 2;
        \\    if ((find(1) catch 7) != 7) return 1;
        \\    return (find(0) catch 7) * 10 + (find(4) catch 7);
        \\}
    , "start", 34);
}

test "a record catch can retry the inner loop or advance the outer loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { id: u32 };
        \\fn open(n: u8) error{Retry, Missing, Denied}!Entry {
        \\    if (n == 0) return error.Retry;
        \\    if (n == 1) return error.Missing;
        \\    if (n == 2) return error.Denied;
        \\    return .{ .id = n };
        \\}
        \\fn find(n: u8) !u32 {
        \\    var i: u8 = 0;
        \\    outer: while (i < 2) : (i += 1) {
        \\        var first = true;
        \\        again: while (true) {
        \\            const item = open(if (first) n else 3) catch |err| switch (err) {
        \\                error.Retry => { first = false; continue :again; },
        \\                error.Missing => continue :outer,
        \\                error.Denied => |e| return e,
        \\            };
        \\            return item.id;
        \\        }
        \\    }
        \\    return 5;
        \\}
        \\export fn start() u32 { return (find(0) catch 7)*10 + (find(1) catch 7); }
    , "start", 35);
}

test "a captured catch breaks past a returning label tail" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(n: u8) error{Bad}!u8 { if (n == 0) return error.Bad; return n + 3; }
        \\fn run(n: u8) u8 {
        \\    var saved: u8 = 1;
        \\    done: {
        \\        const x = get(n) catch |err| {
        \\            if (err == error.Bad) saved = 9;
        \\            break :done;
        \\        };
        \\        return x + saved;
        \\    }
        \\    return saved;
        \\}
        \\export fn start() u8 { return run(0) + run(29); }
    , "start", 42);
}

test "a captured catch skips a result-location return in a labeled else" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(n: u8) error{Missing,Denied}![:0]const u8 {
        \\    if (n == 0) return error.Missing;
        \\    if (n == 1) return error.Denied;
        \\    return "*";
        \\}
        \\fn run(n: u8) error{Bad}!?struct { []const u8, u8 } {
        \\    var saved: u8 = 1;
        \\    if (n == 3) return null else blk: {
        \\        const src = read(n) catch |err| {
        \\            switch (err) { error.Missing => {}, else => saved = 2 }
        \\            break :blk;
        \\        };
        \\        return .{ src, 7 };
        \\    }
        \\    return .{ "x", saved };
        \\}
        \\fn check(n: u8) u8 {
        \\    const pair = (run(n) catch unreachable) orelse return 4;
        \\    return pair[1];
        \\}
        \\export fn start() u8 { return check(0) + check(1) * 2 + check(2) * 3 + check(3) * 4; }
    , "start", 42);
}

test "a labeled break before a catch binding skips the rest of the branch" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(n: u8) error{Bad}!u8 { if (n == 2) return error.Bad; return n + 5; }
        \\fn run(n: u8) u8 {
        \\    var saved: u8 = 1;
        \\    done: {
        \\        if (n != 0) {
        \\            if (n == 1) break :done;
        \\            saved = 4;
        \\            const x = get(n) catch break :done;
        \\            return x;
        \\        }
        \\        saved = 9;
        \\    }
        \\    return saved;
        \\}
        \\export fn start() u16 { return @as(u16, run(0)) * 1000 + run(1) * 100 + run(2) * 10 + run(3); }
    , "start", 9148);
}

test "an empty error switch returns the successful payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn value() error{}!usize { return 42; }
        \\export fn start() usize { return value() catch |err| switch (err) {}; }
    , "start", 42);
}

test "a comptime enum selects a generic result error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { checked, trusted };
        \\const Errors = error{Invalid};
        \\fn read(comptime mode: Mode) (switch (mode) {
        \\    .checked => Errors,
        \\    .trusted => error{},
        \\})!usize {
        \\    if (mode == .checked) return error.Invalid;
        \\    return 40;
        \\}
        \\export fn start() usize {
        \\    const a = read(.trusted) catch unreachable;
        \\    const b = read(.checked) catch 2;
        \\    return a + b;
        \\}
    , "start", 42);
}

test "anytype keeps a pointer payload with its error status" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: *u8, ok: bool) error{Empty,Invalid}!*u8 {
        \\    if (!ok) return error.Invalid;
        \\    return p;
        \\}
        \\fn check(result: anytype) u8 {
        \\    if (result) |p| return p.* else |err| return if (err == error.Invalid) 2 else 0;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 40;
        \\    const bad = read(&n, false);
        \\    return check(bad) + check(read(&n, true));
        \\}
    , "start", 42);
}

test "an immediate tuple lends a fallible record pointer to its consumer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const S = extern struct { a: u8, b: u16 };
        \\fn read(comptime T: type, p: *[4]u8, ok: bool) error{Empty}!*align(1) T {
        \\    if (!ok) return error.Empty;
        \\    return @ptrCast(p);
        \\}
        \\fn check(result: anytype) u8 {
        \\    if (result) |p| return consume(.{p}) else |err| return if (err == error.Empty) 2 else 0;
        \\}
        \\export fn start() u8 {
        \\    var n = [4]u8{ 9, 0, 40, 0 };
        \\    return check(read(S, &n, true)) + check(read(S, &n, false));
        \\}
        \\fn consume(args: anytype) u8 {
    ;
    try tests.checkSource(&s, head ++ "return @intCast(args[0].b); }", "start", 42);
    try tests.checkSource(&s, head ++ "saved = @intFromPtr(args[0]); return 0; } var saved: usize = 0;", "start", 2);
}

test "factory fields preserve mutable terminated byte views" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn View(comptime T: type) type { return struct { text: T }; }
        \\export fn start() u8 {
        \\    var view = View([:0]u8){ .text = undefined };
    ;
    try tests.checkSource(&s, head ++
        \\    var bytes = [2:0]u8{ 1, 41 };
        \\    view.text = &bytes;
        \\    view.text[1] += 1;
        \\    return bytes[1] + view.text[view.text.len];
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\    view.text = "no";
        \\    return view.text[1];
        \\}
    , "start"));
}

test "a catch arm passes optional record fields in an immediate tuple" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const Row = struct { item: ?Item };
        \\fn read(args: anytype) u8 {
        \\    if (args[0]) |item| return item.n;
        \\    if (args[1]) |item| return item.n + 2;
        \\    return 0;
        \\}
        \\fn check(ok: bool) error{Missing}!void { if (!ok) return error.Missing; }
        \\fn run(a: Row, b: Row) u8 {
        \\    check(a.item != null) catch return read(.{ a.item, b.item });
        \\    return 1;
        \\}
        \\export fn start() u8 {
        \\    return run(.{ .item = null }, .{ .item = .{ .n = 40 } });
        \\}
    , "start", 42);
}

test "an immediate tuple preserves a nullable record's borrowed slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const View = struct { text: []const u8 };
        \\fn read(args: anytype) u8 {
        \\    if (args[0]) |v| return v.text[1];
        \\    return 2;
        \\}
        \\fn run(text: ?[]const u8) u8 {
        \\    return read(.{if (text) |t| View{ .text = t } else null});
        \\}
        \\export fn start() u8 { return run(null) + run("x("); }
    , "start", 42);
}

test "an immediate tuple preserves a captured record's terminated byte view" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const View = struct { text: [:0]const u8 };
        \\fn get(ok: bool) error{Empty}!View {
        \\    if (!ok) return error.Empty;
        \\    return .{ .text = "ok" };
        \\}
        \\fn read(args: anytype) u8 {
        \\    const text = args[0].text;
        \\    if (text.len != 2 or text[text.len] != 0) return 0;
        \\    return text[1];
        \\}
        \\fn check(result: anytype) u8 {
        \\    if (result) |v| return read(.{v}) else |err| return if (err == error.Empty) 2 else 0;
        \\}
        \\export fn start() u8 {
        \\    return check(get(true)) + check(get(false));
        \\}
    , "start", 'k' + 2);
}

test "error checks lend a qualified many pointer payload only on unexpected success" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ns = struct { pub const Row = struct { n: u8 }; };
        \\const View = struct { rows: [*]Ns.Row };
        \\var seen: u8 = 0;
        \\fn failPrint(comptime fmt: []const u8, args: anytype) void {
        \\    if (fmt[0] == 'v') seen = args[1].rows[1].n else seen = @intCast(args[0].len * 10 + args[1].len);
        \\}
        \\fn check(expected: anyerror, result: anytype) !void {
        \\    if (result) |value| {
        \\        failPrint("value", .{ @errorName(expected), value });
        \\        return error.TestExpectedError;
        \\    } else |err| {
        \\        if (expected != err) {
        \\            failPrint("error", .{ @errorName(expected), @errorName(err) });
        \\            return error.TestUnexpectedError;
        \\        }
        \\    }
        \\}
        \\fn get(items: []Ns.Row, ok: bool) error{Empty}!View {
        \\    if (!ok) return error.Empty;
        \\    return .{ .rows = items.ptr };
        \\}
        \\export fn start() u8 {
        \\    var rows: [2]Ns.Row = undefined;
        \\    rows[1].n = 37;
        \\    check(error.Empty, get(&rows, false)) catch return 1;
        \\    if (seen != 0) return 2;
        \\    if (check(error.No, get(&rows, false))) return 3 else |err| if (err != error.TestUnexpectedError) return 4;
        \\    if (seen != 25) return 7;
        \\    if (check(error.Empty, get(&rows, true))) return 5 else |err| if (err != error.TestExpectedError) return 6;
        \\    return seen;
        \\}
    , "start", 37);
}

test "an immediate tuple lends a captured record with many and optional pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Node = struct { n: u8 };
        \\const View = struct { data: [*]u8, next: ?*Node };
        \\fn get(p: [*]u8, ok: bool) error{Empty}!View {
        \\    if (!ok) return error.Empty;
        \\    return .{ .data = p, .next = null };
        \\}
        \\fn check(result: anytype) u8 {
        \\    if (result) |v| return read(.{v}) else |err| return if (err == error.Empty) 2 else 0;
        \\}
        \\export fn start() u8 {
        \\    var bytes = [2]u8{ 1, 40 };
        \\    return check(get(&bytes, true)) + check(get(&bytes, false));
        \\}
        \\fn read(args: anytype) u8 {
    ;
    try tests.checkSource(&s, head ++ "return args[0].data[1]; }", "start", 42);
    try tests.checkSource(&s, head ++ "saved = @intFromPtr(args[0].data); return 40; } var saved: usize = 0;", "start", 42);
}

test "an immediate tuple lends a captured record with a required pointer and inline array" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Node = struct { n: u8 };
        \\const View = struct { node: *Node, data: [2]u8 };
        \\fn get(p: *Node, ok: bool) error{Empty}!View {
        \\    if (!ok) return error.Empty;
        \\    return .{ .node = p, .data = .{ 1, 7 } };
        \\}
        \\fn check(result: anytype) u8 {
        \\    if (result) |v| return read(.{v}) else |err| return if (err == error.Empty) 2 else 0;
        \\}
        \\export fn start() u8 {
        \\    var node: Node = .{ .n = 33 };
        \\    return check(get(&node, true)) + check(get(&node, false));
        \\}
        \\fn read(args: anytype) u8 {
    ;
    try tests.checkSource(&s, head ++ "return args[0].node.n + args[0].data[1]; }", "start", 42);
    try tests.checkSource(&s, head ++ "saved = @intFromPtr(args[0].node); return 0; } var saved: usize = 0;", "start", 2);
}

test "try assigns a reflected pointer field only on success" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const View = struct { data: *u8 };
        \\fn get(p: *u8, ok: bool) error{Empty}!*u8 {
        \\    if (!ok) return error.Empty;
        \\    return p;
        \\}
        \\fn read(p: *u8, ok: bool) error{Empty}!u8 {
        \\    const fields = @typeInfo(View).@"struct";
        \\    const T = fields.field_types[0];
        \\    if (fields.field_attrs[0].defaultValue(T) != null) return error.Empty;
        \\    const info = @typeInfo(T).pointer;
        \\    var view: View = undefined;
        \\    view.data = try get(p, ok);
        \\    const src: *info.child = view.data;
        \\    return src.*;
        \\}
        \\export fn start() u8 {
        \\    var b: u8 = 42;
        \\    const n = read(&b, true) catch return 1;
        \\    _ = read(&b, false) catch return n;
        \\    return 2;
        \\}
    , "start", 42);
}

test "forwarding a fallible record distinguishes a local descriptor from its backing" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Reader = struct { data: [*]u8 };
        \\const Result = struct { data: [*]u8, link: ?*Reader };
        \\fn read(r: anytype) error{Empty}!Result {
        \\    return .{ .data = r.data, .link = null };
        \\}
        \\fn parse(p: [*]u8) error{Empty}!Result {
    ;
    const tail =
        \\    return read(&r);
        \\}
        \\export fn start() u8 {
        \\    var bytes = [2]u8{ 1, 42 };
        \\    const v = parse(&bytes) catch return 0;
        \\    return v.data[1];
        \\}
    ;
    try tests.checkSource(&s, head ++ "var r: Reader = .{ .data = p };" ++ tail, "start", 42);
    gpa.free(try s.compile(head ++ "var bytes = [2]u8{ p[0], 42 }; var r: Reader = .{ .data = &bytes };" ++ tail, "start"));
}

test "a diagnostic tuple formats a captured record with optional packed metadata" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Meta = packed struct { tag: u7, used: bool };
        \\        metadata: ?[*]Meta = null,
        \\        data: [*]T,
        \\    };
        \\}
        \\const View = Table(u8);
        \\fn read(data: [*]u8, ok: bool) error{Empty}!View {
        \\    if (!ok) return error.Empty;
        \\    return .{ .data = data };
        \\}
        \\var output = [3]u8{ 0, 0, 0 };
        \\fn marker(value: anytype) u8 {
        \\    switch (@typeInfo(@TypeOf(value))) {
        \\        .optional => if (value) |p| return marker(p) else return ':',
        \\        .pointer => |ptr| {
        \\            const name = @typeName(ptr.child);
        \\            return name[name.len - 4];
        \\        },
        \\        else => @compileError("unexpected metadata type"),
        \\    }
        \\}
        \\fn report(args: anytype) void {
        \\    output[0] = args[0][0];
        \\    output[1] = marker(args[1].metadata);
        \\    output[2] = '0' + args[1].data[1];
        \\}
        \\fn check(expected: anyerror, result: anytype) !void {
        \\    if (result) |v| {
        \\        report(.{ @errorName(expected), v });
        \\        return error.Found;
        \\    } else |err| {
        \\        if (err != expected) return error.Wrong;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var data = [2]u8{ 2, 7 };
        \\    check(error.Empty, read(&data, false)) catch return 1;
        \\    if (output[0] != 0) return 2;
        \\    check(error.Empty, read(&data, true)) catch |err| {
        \\        if (err != error.Found) return 3;
        \\        if (output[0] != 'E' or output[1] != ':' or output[2] != '7') return 4;
        \\        return 42;
        \\    };
        \\    return 5;
        \\}
    , "start", 42);
}

test "an immediate tuple accepts an inactive union with either slice qualifier" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const Extra = union(enum) { raw: []";
    const body =
        \\u8, encoded: []const u8 };
        \\const Part = union(enum) { raw: []const u8, encoded: []const u8 };
        \\const View = struct { part: Part, extra: ?Extra, port: ?u16 };
        \\fn consume(args: anytype) u8 { return args[0].part.raw[1]; }
        \\fn check(view: View) u8 { return consume(.{view}); }
        \\export fn start() u8 {
        \\    return check(.{ .part = .{ .raw = "a*" }, .extra = null, .port = null });
        \\}
    ;
    try tests.checkSource(&s, head ++ "const " ++ body, "start", 42);
    try tests.checkSource(&s, head ++ body, "start", 42);
}

test "anytype keeps an indirect integer payload with its error status" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(ok: bool) error{Empty,Invalid}!usize {
        \\    if (!ok) return error.Invalid;
        \\    return 0x100000028;
        \\}
        \\fn check(result: anytype) u8 {
        \\    if (result) |n| return if (n == 0x100000028) 40 else 0 else |err| return if (err == error.Invalid) 2 else 0;
        \\}
        \\export fn start() u8 {
        \\    const bad = read(false);
        \\    return check(bad) + check(read(true));
        \\}
    , "start", 42);
}

test "a saved fallible slice keeps its status separate from the descriptor" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(ok: bool) error{Empty,Invalid}![]const u8 {
        \\    if (!ok) return error.Invalid;
        \\    return "a*";
        \\}
        \\export fn start() u8 {
        \\    const bad = read(false);
        \\    const good = read(true);
        \\    if (bad) |_| return 1 else |err| if (err != error.Invalid) return 2;
        \\    const bytes = good catch return 3;
        \\    return bytes[1];
        \\}
    , "start", 42);
}

test "comptime forwards a generic inferred error into a wider explicit set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(comptime T: type, fail: bool) !T {
        \\    if (fail) return error.Z;
        \\    return 42;
        \\}
        \\fn read(fail: bool) error{A,Z}!u8 { return get(u8, fail); }
        \\fn run() u8 { return read(false) catch unreachable; }
        \\export fn start() u8 { return comptime run(); }
    , "start", 42);
}

test "fallible generic allocation returns a writable table of sentinel slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var storage: [4]usize = undefined;
        \\fn reserve(comptime T: type, buf: [*]align(8) u8, n: usize) error{Full}![]align(@alignOf(T)) T {
        \\    if (n > 2) return error.Full;
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(buf);
        \\    return ptr[0..n];
        \\}
        \\fn fill(name: [:0]const u8, n: usize) error{Full}![]const [:0]const u8 {
        \\    const rows = try reserve([:0]const u8, @ptrCast(&storage), n);
        \\    rows[0] = "";
        \\    rows[1] = name;
        \\    return rows;
        \\}
        \\export fn start() u8 {
        \\    if (fill("bad", 3)) |_| return 3 else |_| {}
        \\    const rows = fill("x*", 2) catch return 1;
        \\    if (rows[0].len != 0 or rows[1].len != 2) return 2;
        \\    return rows[1][1];
        \\}
    , "start", 42);
}

test "a default failure stores the field's error code without reading a record payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Payload = struct { n: u64 };
        \\const State = struct { item: error{Other,Missing}!Payload = error.
    ;
    const tail =
        \\ };
        \\export fn start() u8 {
        \\    const state: State = .{};
        \\    if (state.item) |_| return 1 else |err| return if (err == error.Missing) 42 else 2;
        \\}
    ;
    try tests.checkSource(&s, head ++ "Missing" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "Other" ++ tail, "start", 2);
}

test "an inferred const keeps the status and indirect usize payload of a fallible call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn count(ok: bool) error{Missing}!usize {
        \\    if (!ok) return error.Missing;
        \\    return 0x1234567800000025;
        \\}
        \\fn read(ok: bool) u8 {
        \\    const value = count(ok);
        \\    if (value) |n| return if (n == 0x1234567800000025) 37 else 1 else |err| return if (err == error.Missing) 5 else 2;
        \\}
        \\export fn start() u8 { return read(true) + read(false); }
    , "start", 42);
}

test "joining a captured error with null remaps only the error into a wider field set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Report = struct { failure: ?error{Alpha,Missing,Other} };
        \\fn count(ok: bool) error{Missing,Other}!usize {
        \\    if (!ok) return error.Missing;
        \\    return 9;
        \\}
        \\fn read(ok: bool) u8 {
        \\    const result = count(ok);
        \\    const report: Report = .{ .failure = if (result) |_| null else |err| err };
        \\    if (report.failure) |err| return if (err == error.Missing) 37 else 1;
        \\    return 5;
        \\}
        \\export fn start() u8 { return read(false) + read(true); }
    , "start", 42);
}

test "two handles read and save a copied local view in an expanded fallible call" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Handle = struct { ctx: *anyopaque };
        \\const View = struct { bytes: []const u8 };
        \\var saved: usize = 0;
        \\export fn start() u8 {
        \\    var a: u8 = 10;
        \\    var b: u8 = 15;
        \\    return run(.{ .ctx = &a }, .{ .ctx = &b });
        \\}
        \\fn run(a: Handle, b: Handle) u8 {
        \\    var buf = [_]u8{17};
        \\    show(a, b, .{ .bytes = &buf }, "abc", 3) catch return 1;
        \\    return 42;
        \\}
        \\inline fn show(a: Handle, b: Handle, view: View, path: []const u8, n: u8) !void {
        \\    const x: *u8 = @ptrCast(a.ctx);
        \\    const y: *u8 = @ptrCast(b.ctx);
        \\    if (x.* + y.* + view.bytes[0] != 42 or path.len != n) return error.Bad;
    ;
    try tests.checkSource(&s, source ++ "}", "start", 42);
    try tests.checkSource(&s, source ++ "saved = @intFromPtr(view.bytes.ptr); }", "start", 42);
}

test "captured failures check local record pointers beside a borrowed handle" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Handle = struct { ctx: *anyopaque };
        \\const Item = struct { n: u8 };
        \\const Options = struct { item: ?*Item = null };
        \\var saved: usize = 0;
        \\export fn start() u8 {
        \\    var owner = Item{ .n = 2 };
        \\    return run(.{ .ctx = &owner });
        \\}
        \\fn run(h: Handle) u8 {
        \\    var x = Item{ .n = 40 };
        \\    take(h, .{ .item = &x }) catch |err| {
        \\        if (err == error.Done) return x.n;
        \\        return 1;
        \\    };
        \\    return 0;
        \\}
        \\fn take(h: Handle, opt: Options) !void {
        \\    add(h, opt);
        \\    return error.Done;
        \\}
        \\fn add(h: Handle, opt: Options) void {
        \\    const p: *Item = @ptrCast(@alignCast(h.ctx));
        \\    const item = opt.item.?;
        \\    item.n += p.n;
    ;
    try tests.checkSource(&s, source ++ "}", "start", 42);
    try tests.checkSource(&s, source ++ "saved = @intFromPtr(item); }", "start", 42);
}

test "empty slice and optional anyerror defaults share a parameter layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Case = struct {
        \\    items: []const u8 = &.{},
        \\    err: ?anyerror = null,
        \\};
        \\fn read(c: Case) u8 {
        \\    if (c.err) |err| return if (err == error.Bad) 40 else 1;
        \\    return @intCast(c.items.len);
        \\}
        \\export fn start() u8 {
        \\    return read(.{ .items = "ab" }) + read(.{ .err = error.Bad });
        \\}
    , "start", 42);
}

test "array of records preserves optional anyerror defaults and values" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const cases = [_]struct { text: []const u8, want: u64 = 0, err: ?anyerror = null }{
        \\        .{ .text = "ab", .want = 40 },
        \\        .{ .text = "c", .err = error.Bad },
        \\    };
        \\    var sum: u8 = 0;
        \\    for (cases) |item| {
        \\        if (item.err) |err| {
        \\            if (err != error.Bad or item.want != 0) return 1;
        \\        } else sum += @intCast(item.want + item.text.len);
        \\    }
        \\    return sum;
        \\}
    , "start", 42);
}

test "local rows preserve sentinel pointers and optional errors during iteration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const Row = struct { text: []const u8, a: *const [1:0]u8, b: *const [2:0]u8, expected: ?anyerror };
        \\    const entries = [_]Row{
        \\        Row{ .text = "ok", .a = "a", .b = "bc", .expected = null },
        \\        Row{ .text = "x", .a = "d", .b = "ef", .expected = error.Bad },
        \\    };
        \\    var sum: u8 = 0;
        \\    for (entries) |row| {
        \\        if (row.a[1] != 0 or row.b[2] != 0) return 3;
        \\        if (row.expected) |err| {
        \\            if (err != error.Bad or row.a[0] != 'd') return 1;
        \\            sum += 40;
        \\        } else {
        \\            if (row.b[1] != 'c') return 2;
        \\            sum += @intCast(row.text.len);
        \\        }
        \\    }
        \\    return sum;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(
        \\export fn start() u8 {
        \\    const Row = struct { a: *const [1:1]u8 };
        \\    const row = Row{ .a = "a" };
        \\    return row.a[0];
        \\}
    , "start"));
}

test "anyerror payload fields preserve runtime identities and reject null" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const R = struct { code: anyerror, text: []const u8 };
        \\fn check(input: anyerror) u8 {
        \\    const r = R{ .text = "ab", .code =
    ;
    const suffix =
        \\    };
        \\    if (r.code != input) return 1;
        \\    if (r.code == error.Bad) return @intCast(r.text.len);
        \\    return 40;
        \\}
        \\export fn start() u8 { return check(error.Other) + check(error.Bad); }
    ;
    try tests.checkSource(&s, prefix ++ "input" ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ "null" ++ suffix, "start"));
}

test "optional anyerror record fields round trip runtime values" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { err: ?anyerror };
        \\fn check(input: ?anyerror) u8 {
        \\    const r = R{ .err = input };
        \\    if (r.err) |e| return if (e == error.Bad) 40 else 1;
        \\    return 2;
        \\}
        \\export fn start() u8 {
        \\    if (check(error.Other) != 1) return 0;
        \\    return check(error.Bad) + check(null);
        \\}
    , "start", 42);
}

test "generic parameters preserve optional anyerror identity and absence" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(err: ?anyerror, n: anytype) u8 {
        \\    if (err) |e| return if (e == error.Bad) n else 99;
        \\    return 2;
        \\}
        \\fn forward(err: ?anyerror) u8 { return check(err, @as(u8, 40)); }
        \\export fn start() u8 { return forward(error.Bad) + forward(null); }
    , "start", 42);
}

test "tuple expansion forwards anyerror identity to an inferred parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn score(e: anytype) u8 {
        \\    if (@TypeOf(e) != anyerror) return 0;
        \\    return if (e == error.First) 4 else 2;
        \\}
        \\fn pair(args: anytype) u8 { return score(args[0]) * 10 + score(args[1]); }
        \\fn forward(a: anyerror, b: anyerror) u8 { return pair(.{ a, b }); }
        \\export fn start() u8 { return forward(error.First, error.Second); }
    , "start", 42);
}

test "record recovery can continue the loop before evaluating the enclosing call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn read(i: u8) error{Skip,Stop}!Item {
        \\    if (i == 1) return error.Skip;
        \\    if (i == 3) return error.Stop;
        \\    return .{ .n = i + 1 };
        \\}
        \\fn append(dst: *u8, item: Item) void { dst.* = dst.* * 10 + item.n; }
        \\fn collect(dst: *u8, limit: u8) error{Stop}!void {
        \\    var i: u8 = 0;
        \\    while (i < limit) : (i += 1) {
        \\        append(dst, read(i) catch |err| switch (err) {
        \\            error.Skip => continue,
        \\            else => |e| return e,
        \\        });
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    collect(&n, 5) catch return n + 29;
        \\    return 0;
        \\}
    , "start", 42);
}

test "scoped errdefer discards a checked optional call only on failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn pop(n: *u8) ?u8 {
        \\    if (n.* == 0) return null;
        \\    n.* -= 1;
        \\    return n.*;
        \\}
        \\fn run(n: *u8, fail: bool) error{Bad}!void {
        \\    if (n.* < 100) {
        \\        errdefer _ = pop(n).?;
        \\        if (fail) return error.Bad;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var n: u8 =
    ;
    const tail =
        \\;
        \\    run(&n, false) catch return 0;
        \\    run(&n, true) catch return n;
        \\    return 0;
        \\}
    ;
    try tests.checkSource(&s, source ++ "43" ++ tail, "start", 42);
    try tests.checkSource(&s, source ++ "0" ++ tail, "start", error.ReachedUnreachable);
}

test "a fallible scalar reads and saves snapshot bytes beside a writable context" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Options = struct { context: *anyopaque, source: []const u8 };
        \\const Color = enum { red, green };
        \\var saved: []const u8 = undefined;
        \\fn publish(data: []const u8) void { saved = data; }
        \\fn read(T: type, options: Options) error{Empty}!T {
    ;
    const tail =
        \\    if (options.source.len == 0) return error.Empty;
        \\    return if (options.source[0] == 42) .green else .red;
        \\}
        \\fn run() !u8 {
        \\    var n: u8 = 1;
        \\    var bytes = [_]u8{ 42, 3 };
        \\    const value = try read(Color, .{ .context = &n, .source = &bytes });
        \\    return if (value == .green) 42 else 0;
        \\}
        \\export fn start() u8 { return run() catch 0; }
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "publish(options.source);" ++ tail, "start", 42);
}

test "a fallible union borrows bytes from a snapshot with a writable context" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Options = struct { context: *anyopaque, source: []const u8 };
        \\const Value = union { text: []const u8 };
        \\fn read(T: type, options: Options) error{Empty}!T {
        \\    if (options.source.len == 0) return error.Empty;
        \\    return .{ .text = options.source };
        \\}
    ;
    const body =
        \\    var n: u8 = 1;
        \\    var bytes = [_]u8{ 3, 42 };
        \\    const value = try read(Value, .{ .context = &n, .source = &bytes });
    ;
    try tests.checkSource(&s, head ++ "fn run() !u8 {" ++ body ++
        \\    return value.text[1];
        \\}
        \\export fn start() u8 { return run() catch 0; }
    , "start", 42);
    gpa.free(try s.compile(head ++ "fn run() ![]const u8 {" ++ body ++
        \\    return value.text;
        \\}
        \\export fn start() u8 { return (run() catch return 0)[1]; }
    , "start"));
}

test "a generic fallible named union keeps errors, null and a present slice distinct" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { empty, text: []const u8 };
        \\fn read(n: anytype) !?Value {
        \\    if (n == 0) return error.Bad;
        \\    if (n == 1) return null;
        \\    return .{ .text = "a*" };
        \\}
        \\fn pick(n: u8) !u8 {
        \\    const v = try read(n) orelse return 7;
        \\    return v.text[1];
        \\}
        \\export fn start() u8 {
        \\    if ((pick(0) catch 3) != 3) return 1;
        \\    if ((pick(1) catch 3) != 7) return 2;
        \\    return pick(2) catch 3;
        \\}
    , "start", 42);
}

test "error optional tagged result preserves factory captures, presence and tag" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn Machine(T: type) type { return struct {
        \\    const Value = union(enum) { num: T, other, record: struct { addr: T, bytes: []const u8 } };
        \\    fn wrap(x: anytype) Value { return .{ .num = x }; }
        \\    fn take(n: u8) error{Bad}!u8 { return if (n == 7) error.Bad else n; }
        \\    pub fn read(n: u8) error{Bad}!?Value {
        \\        if (n == 0) return error.Bad;
        \\        if (n == 1) return null;
        \\        if (n == 2) return .other;
        \\        return switch (n) {
        \\            3, 4 => switch (n) {
        \\                3 => wrap(@as(u32, 12345)),
        \\                else => wrap(@as(u32, 42)),
        \\            },
        \\            6, 7 => blk: {
        \\                const x = try take(n);
        \\                break :blk .{ .num = x + 10 };
        \\            },
        \\            5 => .{ .num = 17 },
        \\            else => null,
        \\        };
        \\    }
        \\    pub fn forward(n: u8) error{Bad}!?Value {
    ;
    const tail =
        \\    }
        \\}; }
        \\fn pick(n: u8) error{Bad}!u32 {
        \\    const value = try Machine(u32).forward(n) orelse return 7;
        \\    switch (value) {
        \\        .num => |v| return v,
        \\        else => return 9,
        \\    }
        \\}
        \\fn check(n: u8) u32 { return pick(n) catch 3; }
        \\export fn start() u32 {
        \\    if (check(0) != 3) return 1;
        \\    if (check(1) != 7) return 2;
        \\    if (check(2) != 9) return 3;
        \\    if (check(4) != 42) return 4;
        \\    return check(3);
        \\}
        \\export fn blocks() u32 {
        \\    if (check(5) != 17 or check(7) != 3) return 1;
        \\    if (check(8) != 7) return 2;
        \\    return check(6);
        \\}
    ;
    try tests.checkSource(&s, head ++ "return read(n);" ++ tail, "start", 12345);
    try tests.checkSource(&s, head ++ "return read(n);" ++ tail, "blocks", 16);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "return Machine(i32).read(n);" ++ tail, "start"));
}

test "anonymous error payload preserves wide fields through catch" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(ok: bool) anyerror!struct { x: i96 } {
        \\    if (!ok) return error.Bad;
        \\    return .{ .x = 18446744073709551657 };
        \\}
        \\fn read(ok: bool) u8 {
        \\    const a = get(ok) catch return 1;
        \\    return @intCast(a.x - 18446744073709551616);
        \\}
        \\export fn start() u8 { return read(true) + read(false); }
    , "start", 42);
}

test "open error union parameter distinguishes false from error in while" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn read(x: anyerror!bool, stop: bool) u8 {
        \\    var result: u8 = 0;
        \\    result = while (x) |v| {
        \\        if (stop) break 2;
        \\        if (v) break 10;
        \\        break 11;
        \\    } else |err| if (err == error.Bad) 19 else 1;
        \\    return result;
        \\}
    ;
    try tests.checkSource(&s, head ++
        \\export fn start() u8 {
        \\    return read(true, true) + read(true, false) + read(false, false) + read(error.Bad, false) + read(error.Other, false);
        \\}
    , "start", 43);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "export fn start() u8 { return read(1,false); }", "start"));
}

test "try takes an underaligned payload address and propagates failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: *align(1) (anyerror!u32)) !u32 {
        \\    comptime { if (@TypeOf(&(try p.*)) != *align(1) u32) unreachable; }
        \\    const q = &(try p.*);
        \\    q.* += 1;
        \\    return try p.*;
        \\}
        \\export fn start() u8 {
        \\    var x: anyerror!u32 = 17;
        \\    var y: anyerror!u32 = error.Bad;
        \\    const failure = read(&y) catch |err| blk: {
        \\        break :blk if (err == error.Bad) @as(u32, 6) else @as(u32, 7);
        \\    };
        \\    return @intCast((read(&x) catch 1) + (x catch 2) + failure);
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn read(p: *align(1) const (anyerror!u32)) !void { const q = &(try p.*); q.* = 7; }
        \\export fn start() u8 { var x: anyerror!u32 = 3; read(&x) catch return 1; return 0; }
    , "start"));
}

test "fallible record slices preserve element identity and capture access" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Entry = struct { n: usize, mark: usize };
        \\const Other = struct { n: usize, mark: usize };
        \\fn view(xs: []Entry, fail: bool) error{Missing}![]
    ;
    const tail =
        \\ {
        \\    if (fail) return error.Missing;
        \\    return xs;
        \\}
        \\fn read(xs: []Entry, fail: bool) usize {
        \\    const list = view(xs, fail) catch return 7;
        \\    for (list) |item| if (item.mark < item.n) return 0;
        \\    for (list) |*item| item.mark += item.n;
        \\    return list.len;
        \\}
        \\export fn start() usize {
        \\    var entries = [_]Entry{ .{ .n = 3, .mark = 4 }, .{ .n = 5, .mark = 28 } };
        \\    const a = read(&entries, true);
        \\    const b = read(&entries, false);
        \\    return a + b + entries[1].mark;
        \\}
    ;
    try tests.checkSource(&s, head ++ "Entry" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const Entry" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "Entry" ++ tail, "start", 42);
}

test "an imported array alias crosses try and ordinary and generic value parameters" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Mask = @import("types.zig").Mask;
        \\fn make(fail: bool) error{Bad}!Mask {
        \\    if (fail) return error.Bad;
        \\    return .{ 1, 9, 7 };
        \\}
        \\fn at(comptime i: usize, a: Mask) u16 { return a[i]; }
        \\fn sum(a: Mask) u16 { return a[0] + at(2, a); }
        \\fn read(fail: bool) error{Bad}!u16 {
        \\    const a = try make(fail);
        \\    return sum(a);
        \\}
        \\export fn start() u8 {
        \\    if ((read(false) catch return 1) != 8) return 2;
        \\    _ = read(true) catch return 42;
        \\    return 3;
        \\}
    ;
    for ([_][:0]const u8{ "pub const Mask = [3]u16;", "pub const Mask = [3]u8;" }) |types| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = source },
            .{ .path = "types.zig", .bytes = types },
        }, "start", 42);
    }
}

test "a mutable catch-switch payload is independent of the saved error union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const E = error{ A, B };
        \\fn load(n: u8) E!Item {
        \\    if (n == 0) return error.A;
        \\    if (n == 1) return error.B;
        \\    return .{ .n = n };
        \\}
        \\fn choose(n: u8) u8 {
        \\    const result = load(n);
        \\    var item = result catch |err| switch (err) {
        \\        error.A => return 7,
        \\        error.B => return 11,
        \\    };
        \\    item.n += 1;
        \\    const original = result catch return 99;
        \\    return item.n + original.n;
        \\}
        \\export fn start() u8 { return choose(0) + choose(1) + choose(12); }
    , "start", 43);
}

test "labeled call arms run their own defers and join fallible records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const E = error{Bad};
        \\fn load(n: u8) E!Item {
        \\    if (n == 0) return error.Bad;
        \\    return .{ .n = n };
        \\}
        \\fn add(out: *u8, n: u8) void { out.* += n; }
        \\fn choose(b: bool, out: *u8, n: u8) u8 {
        \\    const result = if (b) blk: {
        \\        var x = n;
        \\        defer add(out, x);
        \\        x += 1;
        \\        break :blk load(x);
        \\    } else blk: {
        \\        const x = n;
        \\        defer add(out, 7);
        \\        break :blk load(x);
        \\    };
        \\    const item = result catch return 99;
        \\    return item.n;
        \\}
        \\export fn start() u8 {
        \\    var out: u8 = 0;
        \\    if (choose(true, &out, 4) != 5 or out != 5) return 1;
        \\    if (choose(false, &out, 2) != 2 or out != 12) return 2;
        \\    if (choose(false, &out, 0) != 99 or out != 19) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "nested optional error payloads keep slice types and anonymous enum tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Missing};
        \\const Data = struct { words: ?[]usize, bytes: ?[]align(8) const u8 };
        \\const Cache = struct {
        \\    const Item = struct { data: Data, kind: enum { first, second } };
        \\    slot: ?(E!Item) = null,
        \\    fn load() E!Item {
        \\        return .{ .data = .{ .words = null, .bytes = null }, .kind = .second };
        \\    }
        \\    fn get(c: *Cache) E!*Item {
        \\        if (c.slot == null) c.slot = load();
        \\        return if (c.slot.?) |*item| item else |err| err;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var c: Cache = .{};
        \\    const p = c.get() catch return 1;
        \\    if (p.kind != .second) return 2;
        \\    if (p.data.words != null) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "an optional field takes a returned array with slice or scalar elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Items = @import("views.zig");
        \\const E = error{Empty};
        \\const Module = struct {
        \\    slot: ?(E!Batch) = null,
        \\    const Batch = struct { buf: [2]Items.Item, len: usize };
        \\    fn load() E!Batch {
    ;
    const tail =
        \\    }
        \\    fn get(c: *Module) E!*Batch {
        \\        if (c.slot == null) c.slot = load();
        \\        return if (c.slot.?) |*b| b else |err| err;
        \\    }
        \\};
        \\export fn start() usize {
        \\    var c: Module = .{};
        \\    const b = Module.get(&c) catch return 7;
    ;
    const read_len = tail ++ "return b.len; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "return error.Empty;" ++ read_len },
        .{ .path = "views.zig", .bytes = "pub const Item = struct { x: []const u8 };" },
    };
    try tests.checkFiles(&s, &files, "start", 7);
    files[0].bytes = head ++
        \\var batch: Batch = .{ .buf = undefined, .len = 1 };
        \\var local: [1]u8 = .{41};
        \\batch.buf[0] = .{ .x = &local };
        \\return batch;
    ++ read_len;
    gpa.free(try s.compileFiles(&files, "start"));
    files[1].bytes = "pub const Item = struct { x: usize };";
    files[0].bytes = head ++
        \\var batch: Batch = .{ .buf = undefined, .len = 1 };
        \\batch.buf[0] = .{ .x = 41 };
        \\return batch;
    ++ tail ++ "return b.buf[0].x + b.len; }";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "optional error fields cache failures and lend the stored success payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const E = error{ Z, A, B };
        \\const Item = struct { n: u8 };
        \\const Cache = struct { pad: usize = 999, slot: ?(E!Item) = null };
        \\fn load(n: u8) error{ B, Z }!Item {
        \\    if (n == 1) return error.B;
        \\    if (n == 2) return error.Z;
        \\    return .{ .n = n };
        \\}
        \\fn get(c: *Cache, n: u8) E!*Item {
        \\    if (c.slot == null) c.slot = load(n);
    ;
    const tail =
        \\}
        \\fn read(c: *Cache, n: u8) u8 {
        \\    const p = get(c, n) catch |e| return if (e == error.B) 11 else if (e == error.Z) 22 else 33;
        \\    p.n += 1;
        \\    return p.n;
        \\}
        \\fn reset(c: *Cache) void { c.slot = null; }
        \\export fn start() u8 {
        \\    var c: Cache = .{};
        \\    if (read(&c, 1) != 11 or read(&c, 0) != 11) return 91;
        \\    reset(&c);
        \\    if (read(&c, 0) != 1 or read(&c, 2) != 2) return 93;
        \\    if (c.pad != 999) return 94;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, head ++ "return if (c.slot.?) |*item| item else |err| err;" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "const item = &(c.slot.? catch |err| return err); return item;" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "const item = &(c.slot.? catch |err| return if (err == error.B) error.Z else err); return item;" ++ tail, "start", 91);
}

test "optional errors from nested switch breaks skip the returned catch and run defers once" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Data = struct { n: u8 };
        \\const Module = struct { data: ?Data };
        \\const E = error{ A, B, C };
        \\fn next(x: u8) E!void {
        \\    if (x == 3) return error.A;
        \\    if (x == 4) return error.C;
        \\}
        \\fn choose(x: u8, count: *u8, m: *Module) E!void {
        \\    defer count.* += 1;
        \\    const e: ?E = label: {
        \\        const d = &(m.data orelse break :label null);
        \\        switch (x) {
        \\            5 => if (next(d.n)) {} else |err| switch (err) {
        \\                error.A => break :label error.A,
        \\                error.B => break :label error.B,
        \\                error.C => |c| return c,
        \\            },
        \\            1 => break :label error.B,
        \\            else => {},
        \\        }
        \\        return next(x) catch |err| switch (err) {
        \\            error.A, error.B => |a| break :label a,
        \\            error.C => |c| return c,
        \\        };
        \\    };
        \\    count.* += 10;
        \\    if (e) |err| return err;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    var m: Module = .{ .data = .{ .n = 3 } };
        \\
    ;
    try tests.checkSource(&s, source ++
        \\    var ok: Module = .{ .data = .{ .n = 0 } };
        \\    choose(5, &n, &ok) catch return 1;
        \\    if (choose(1, &n, &m)) |_| return 2 else |e| if (e != error.B) return 3;
        \\    if (choose(5, &n, &m)) |_| return 9 else |e| if (e != error.A) return 10;
        \\    return n;
        \\}
    , "start", 23);
    try tests.checkSource(&s, source ++
        \\    var none: Module = .{ .data = null };
        \\    if (choose(3, &n, &m)) |_| return 4 else |e| if (e != error.A) return 5;
        \\    if (choose(4, &n, &m)) |_| return 6 else |e| if (e != error.C) return 7;
        \\    choose(1, &n, &none) catch return 8;
        \\    return n;
        \\}
    , "start", 23);
}

test "a catch switch initializes a record only on continuing edges" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { a: u32, b: u32 };
        \\fn read(n: u32) error{Missing,Denied}!Pair {
        \\    if (n == 0) return error.Missing;
        \\    if (n == 1) return error.Denied;
        \\    return .{ .a = n, .b = 7 };
        \\}
        \\fn recover(n: u32, hits: *u8) !u32 {
        \\    const p: Pair = read(n) catch |err| switch (err) {
        \\        error.Missing => return error.Missing,
        \\        error.Denied => b: {
        \\            hits.* += 1;
        \\            break :b .{ .a = 11, .b = 13 };
        \\        },
        \\    };
        \\    return p.a * 2 + p.b;
        \\}
        \\fn stop() noreturn { @panic("denied"); }
        \\fn strict(n: u32) !u32 {
        \\    const p = read(n) catch |err| switch (err) {
        \\        error.Missing => return error.Missing,
        \\        error.Denied => stop(),
        \\    };
        \\    return p.a * 2 + p.b;
        \\}
        \\export fn start() u8 {
        \\    var hits: u8 = 0;
        \\    if (recover(0, &hits)) |_| return 1 else |e| if (e != error.Missing) return 2;
        \\    if ((recover(2, &hits) catch return 3) != 11 or hits != 0) return 4;
        \\    if ((recover(1, &hits) catch return 5) != 35 or hits != 1) return 6;
        \\    if (strict(0)) |_| return 7 else |e| if (e != error.Missing) return 8;
        \\    return @intCast(strict(17) catch return 9);
        \\}
    , "start", 41);
}

test "a catch switch forwards only the successful record to a call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u32 };
        \\fn make(x: u8) error{A,B}!R {
        \\    if (x == 0) return error.A;
        \\    if (x == 1) return error.B;
        \\    return .{ .n = x };
        \\}
        \\fn consume(r: R) u32 { return r.n + 10; }
        \\fn get(x: u8) error{B,C}!u32 {
        \\    return consume(make(x) catch |err| switch (err) {
        \\        error.A => return error.C,
        \\        error.B => |e| return e,
        \\    });
        \\}
        \\export fn start() u8 {
        \\    if (get(0)) |_| return 1 else |e| if (e != error.C) return 2;
        \\    if (get(1)) |_| return 3 else |e| if (e != error.B) return 4;
        \\    return @intCast(get(32) catch return 5);
        \\}
    , "start", 42);
}

test "a guarded record break shares its fallback with a recovered error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Socket = struct { n: u8 };
        \\const E = error{ Unsupported, Other };
        \\fn bind(mode: u8) E!Socket {
        \\    if (mode == 1) return error.Unsupported;
        \\    if (mode == 2) return error.Other;
        \\    return .{ .n = mode };
        \\}
        \\fn pick(first: bool, mode: u8) E!u8 {
        \\    var used = first;
        \\    const socket = result: {
        \\        if (used) attempt: {
        \\            const socket = bind(mode) catch |err| switch (err) {
        \\                error.Unsupported => break :attempt,
        \\                else => |e| return e,
        \\            };
        \\            break :result socket;
        \\        }
        \\        used = false;
        \\        const socket = try bind(7);
        \\        break :result socket;
        \\    };
        \\    return if (used) socket.n + 10 else socket.n;
        \\}
        \\export fn start() u8 {
        \\    const a = pick(true, 3) catch return 0;
        \\    const b = pick(true, 1) catch return 0;
        \\    const c = pick(false, 2) catch return 0;
        \\    const d = pick(true, 2) catch |err| return if (err == error.Other) a + b + c else 0;
        \\    return d;
        \\}
    , "start", 27);
}

test "a conditional view propagates a failed copy only on the selected arm" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const View = struct { bytes: []const u8 };
        \\fn append(dest: []u8, src: []const u8) !void {
        \\    if (dest.len < src.len) return error.Short;
        \\    @memcpy(dest[0..src.len], src);
        \\}
        \\fn pick(dest: []u8, src: View, copy: bool) !u8 {
        \\    const v = if (copy) blk: {
        \\        const start = dest.len - 1;
        \\        try append(dest[start..], src.bytes);
        \\        break :blk View{ .bytes = dest[start..] };
        \\    } else src;
        \\    return v.bytes[0];
        \\}
        \\export fn entry() u8 {
        \\    var buf = [_]u8{ 2, 3 };
        \\    if ((pick(&buf, .{ .bytes = "ab" }, false) catch return 1) != 'a' or buf[1] != 3) return 2;
        \\    if ((pick(&buf, .{ .bytes = "x" }, true) catch return 3) != 'x' or buf[1] != 'x') return 4;
        \\    _ = pick(&buf, .{ .bytes = "ab" }, true) catch return 42;
        \\    return 5;
        \\}
    , "entry", 42);
}

test "conditional try joins a labeled array block with a literal" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const os = @import("os.zig");
        \\var seen: i32 = 0;
        \\fn pair(fail: bool) error{Closed}![2]os.Fd {
        \\    if (fail) return error.Closed;
        \\    return .{ -11, 53 };
        \\}
        \\fn cleanup() void { seen += 7; }
        \\fn read(open: bool, fail: bool) error{Closed}!i32 {
        \\    errdefer if (fail) { cleanup(); };
        \\    const fds: [2]os.Fd = if (open) pipe: {
        \\        const p = try pair(fail);
        \\        seen += p[1];
        \\        break :pipe p;
        \\    } else .{ -1, -2 };
        \\    return fds[0] + fds[1];
        \\}
        \\export fn start() u8 {
        \\    if ((read(false, true) catch return 1) != -3 or seen != 0) return 2;
        \\    if ((read(true, false) catch return 3) != 42 or seen != 53) return 4;
        \\    _ = read(true, true) catch return if (seen == 60) 42 else 5;
        \\    return 6;
        \\}
    ;
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "os.zig", .bytes = "pub const Fd = i32;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
}

test "conditional try joins an array payload with undefined" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const os = @import("os.zig");
        \\fn pair(fail: bool) error{Closed}![2]os.Fd {
        \\    if (fail) return error.Closed;
        \\    return .{ -11, 53 };
        \\}
        \\var closed: i32 = 0;
        \\fn close(fds: [2]os.Fd) void { closed = fds[1] - fds[0]; }
        \\fn read(open: bool, fail: bool, abort: bool) error{Closed}!i32 {
        \\    const fds = if (open) try pair(fail) else undefined;
        \\    errdefer if (open) { close(fds); };
        \\    if (abort) return error.Closed;
        \\    if (!open) return 7;
        \\    return fds[0] + fds[1];
        \\}
        \\export fn start() u8 {
        \\    if ((read(false, true, false) catch return 1) != 7) return 2;
        \\    if ((read(true, false, false) catch return 3) != 42) return 4;
        \\    _ = read(true, true, false) catch {};
        \\    _ = read(false, false, true) catch {};
        \\    if (closed != 0) return 5;
        \\    _ = read(true, false, true) catch return if (closed == 64) 42 else 6;
        \\    return 7;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "os.zig", .bytes = "pub const Fd = i32;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Fd = i16;";
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Fd = enum(i16) { closed = -11, open = 53 };";
    try testing.expectError(error.UnsupportedSignature, s.beginFiles(&files, "start"));
}

test "try into a bare error checks the inferred exits of an inline call" {
    var s = Session.init(gpa);
    defer s.deinit();
    const read = "inline fn read(n: u8) !void { if (n == 0) return error.Lost; }\n";
    try tests.checkSource(&s, read ++
        \\fn run(n: u8) error{Abort, Lost} { try read(n); return error.Abort; }
        \\export fn start() u8 { if (run(0) != error.Lost or run(1) != error.Abort) return 1; return 42; }
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(read ++
        \\fn run(n: u8) error{Abort} { try read(n); return error.Abort; }
        \\export fn start() u8 { return @intFromBool(run(0) == error.Abort); }
    , "start"));
}

test "try into a bare error remaps failures and unwinds before returning" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\var trace: u16 = 0;
        \\fn mark(n: u16) void { trace = trace * 10 + n; }
        \\fn read(n: u8) error{Lost, Busy}![]const u8 {
        \\    if (n == 0) return error.Busy;
        \\    if (n == 1) return error.Lost;
        \\    return "4";
        \\}
    ;
    const body =
        \\{
        \\    defer mark(1);
        \\    {
        \\        errdefer mark(2);
        \\        defer mark(3);
        \\        const data = try read(n);
        \\        mark(data[0] - '0');
        \\    }
        \\    return error.Abort;
        \\}
        \\export fn start() u8 {
        \\    if (run(0) != error.Busy or trace != 321) return 1;
        \\    trace = 0;
        \\    if (run(1) != error.Lost or trace != 321) return 2;
        \\    trace = 0;
        \\    if (run(2) != error.Abort or trace != 431) return 3;
        \\    return 42;
        \\}
    ;
    const source = head ++ "fn run(n: u8) error{Lost, Abort, Busy}" ++ body;
    try tests.checkSource(&s, source, "start", 42);
    const image = try s.compile(source, "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    try testing.expectError(error.TypeMismatch, s.compile(head ++
        \\fn run(n: u8) error{Abort, Busy} {
        \\    _ = try read(n);
        \\    return error.Abort;
        \\}
        \\export fn start() u8 { return @intFromBool(run(0) == error.Busy); }
    , "start"));
}

test "inline error set merges preserve both sides of a fallible result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Left = error{First, Shared};
        \\const Other = struct { pub const Right = error{Shared, Last}; };
        \\fn read(n: u8) (Left || Other.Right)!u8 {
        \\    if (n == 0) return error.First;
        \\    if (n == 1) return error.Last;
        \\    return n;
        \\}
        \\fn value(n: u8) u8 {
        \\    return read(n) catch |err| switch (err) {
        \\        error.First => 10,
        \\        error.Last => 30,
        \\        error.Shared => 0,
        \\    };
        \\}
        \\export fn start() u8 { return value(0) + value(1) + value(2); }
    , "start", 42);
}

test "slice error locals carry both words and allow an undefined empty pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check() !u8 {
        \\    var result = @as(anyerror![]const u8, &[0]u8{});
        \\    if ((result catch unreachable).len != 0) return 1;
        \\    result = "*";
        \\    const empty = @as([*]u8, undefined)[0..0];
        \\    var other: error{Bad}![]const u8 = empty;
        \\    _ = &other;
        \\    if ((try other).len != 0) return 2;
        \\    const bytes = try result;
        \\    return bytes[0];
        \\}
        \\export fn start() u8 { return check() catch 3; }
    , "start", 42);
}

fn traceFiles(source: [:0]const u8) [3]Session.Source {
    return .{
        .{ .path = "root.zig", .bytes = source },
        .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes = "pub const StackTrace = struct { index: usize, instruction_addresses: []usize };" },
    };
}

test "a C entry owns a trace from its first Zig call and a C leaf has none" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.beginFiles(&traceFiles(
        \\export fn leaf() u8 {
        \\    if (@errorReturnTrace()) |_| return 1;
        \\    return 0;
        \\}
        \\fn inspect() u8 {
        \\    if (@errorReturnTrace()) |t| return @intCast(t.instruction_addresses.len);
        \\    return 2;
        \\}
        \\export fn start() u8 {
        \\    if (!@import("builtin").have_error_return_tracing) return 3;
        \\    if (leaf() != 0) return 4;
        \\    if (@errorReturnTrace()) |_| return 5;
        \\    const len = inspect();
        \\    const trace: ?*@import("std").lang.StackTrace = @errorReturnTrace();
        \\    if (trace) |t| {
        \\        t.index += 7;
        \\        return len + @as(u8, @intCast(t.index));
        \\    }
        \\    return 6;
        \\}
    ), "start");
    const units = &s.state.building.units;
    try testing.expectEqual(null, units.get("leaf").?.state.ready.trace);
    try testing.expectEqual(.owner, units.get("start").?.state.ready.trace);
    try testing.expectEqual(.inherited, units.get("root.zig:inspect").?.state.ready.trace);
    var frames: [4]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [1024]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "start", &mem);
    try testing.expectEqual(39, try graph.execute(&.{}, &frames, &scratch, .{ .blocks = 64 }, &mem));
}

test "a catch can defer ending a copied variadic cursor without advancing the original" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compileFiles(&traceFiles(
        \\fn fail() error{Bad}!void { return error.Bad; }
        \\fn pick(_: u64, _: u64, _: u64, _: u64, _: u64, ...) callconv(.c) u64 {
        \\    var ap = @cVaStart();
        \\    defer @cVaEnd(&ap);
        \\    fail() catch {
        \\        var copy = @cVaCopy(&ap);
        \\        defer @cVaEnd(&copy);
        \\        if (@cVaArg(&copy, u64) != 42) return 1;
        \\        if (@cVaArg(&copy, u64) != 91) return 2;
        \\        if (@errorReturnTrace().?.index != 1) return 3;
        \\    };
        \\    if (@errorReturnTrace().?.index != 0) return 4;
        \\    return @cVaArg(&ap, u64);
        \\}
        \\export fn start() u64 { return pick(1, 2, 3, 4, 5, @as(u64, 42), @as(u64, 91)); }
    ), "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "an inline failure starts a trace in a C entry at the error return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &traceFiles(
        \\inline fn has() bool { return @errorReturnTrace() != null; }
        \\inline fn fail() error{Oops}!void { return error.Oops; }
        \\export fn start() u8 {
        \\    if (has()) return 2;
        \\    fail() catch return @intCast(@errorReturnTrace().?.index);
        \\    return 3;
        \\}
    ), "start", 1);
}

test "void switch peers keep arm effects, error names and trace frames on their own paths" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.beginFiles(&traceFiles(
        \\fn fail(p: *u8) error{Z} {
        \\    p.* += 5;
        \\    return error.Z;
        \\}
        \\fn pick(x: u8, p: *u8) error{A,Z}!void {
        \\    const result = switch (x) {
        \\        0 => {
        \\            const ok: anyerror!i32 = blk: { break :blk 1; };
        \\            _ = &ok;
        \\            p.* += 3;
        \\        },
        \\        else => blk: {
        \\            const inner = switch (x) {
        \\                1 => fail(p),
        \\                2 => error.A,
        \\                else => {},
        \\            };
        \\            break :blk inner;
        \\        },
        \\    };
        \\    try result;
        \\}
        \\export fn probe(x: u8) u8 {
        \\    var n: u8 = 0;
        \\    pick(x, &n) catch |err| switch (err) {
        \\        error.A => return n + 10 + 30 * @as(u8, @intCast(@errorReturnTrace().?.index)),
        \\        error.Z => return n + 20 + 30 * @as(u8, @intCast(@errorReturnTrace().?.index)),
        \\    };
        \\    return n;
        \\}
        \\export fn start() u8 { return probe(0); }
    ), "start");
    var frames: [3]ir.Frame = undefined;
    var scratch: [256]u64 = undefined;
    var cells: [1024]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    // Z arrives first but ranks after A. Only Z traverses both fail and pick.
    for ([_]u64{ 3, 5 + 20 + 2 * 30, 10 + 30, 0 }, 0..) |expected, x| {
        mem.reset();
        try testing.expectEqual(expected, try graph.execute(&.{x}, &frames, &scratch, .{ .blocks = 64 }, &mem));
    }
}

test "zero-bit error payload keeps calls and failures" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Empty = struct { foo: void };
        \\fn make(count: *u8, fail: bool) error{Bad}!Empty {
        \\    count.* += 1;
        \\    if (fail) return error.Bad;
        \\    return .{ .foo = {} };
        \\}
        \\fn run(count: *u8, fail: bool) !void {
        \\    var value: Empty = undefined;
        \\    (&value).* = try make(count, fail);
        \\    count.* += 40;
        \\}
        \\export fn start() u8 {
        \\    var count: u8 = 0;
        \\    run(&count, false) catch return 1;
        \\    run(&count, true) catch return count;
        \\    return 2;
        \\}
    , "start", 42);
}

test "early returns in either inline arm carry assignments and run cleanups once" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn pick(x: u8, log: *u32) ?u8 {
        \\    defer mark(log, 4);
        \\    var value: u8 = 3;
        \\    if (x < 5) {
        \\        defer mark(log, 1);
        \\        if (x == 2) return 0;
        \\        value = x + 10;
        \\    } else {
        \\        defer mark(log, 2);
        \\        const n = maybe(x) catch return null;
        \\        if (n > 8) return 80;
        \\        value = n + 20;
        \\    }
        \\    mark(log, 3);
        \\    return value;
        \\}
        \\fn maybe(x: u8) error{Bad}!u8 {
        \\    if (x == 6) return error.Bad;
        \\    return x + 1;
        \\}
        \\fn mark(log: *u32, n: u32) void { log.* = log.* * 10 + n; }
        \\fn run(x: u8) u32 {
        \\    var log: u32 = 0;
        \\    const y = pick(x, &log) orelse 99;
        \\    return log * 100 + y;
        \\}
        \\export fn start() u8 {
        \\    if (run(1) != 13411 or run(2) != 1400) return 1;
        \\    if (run(5) != 23426 or run(6) != 2499 or run(8) != 2480) return 2;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, "inline " ++ body, "start", 42);
    try tests.checkSource(&s, "noinline " ++ body, "start", 42);
}

test "error slice and optional address use the callee's alignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const page = 4;
        \\export fn start() u8 {
        \\    var buf: [2]u8 align(16) = .{ 1, 41 };
        \\    const bytes = @import("map.zig").map(null, &buf) catch return 0;
        \\    if (@TypeOf(bytes) != []align(16) u8) return 1;
        \\    bytes[1] += 1;
        \\    const view = @import("map.zig").view(bytes);
        \\    if (@TypeOf(view) != []align(16) const u8) return 2;
        \\    if (view[1] != buf[1]) return 3;
        \\    return buf[1];
        \\}
    ;
    const body =
        \\const E = error{Busy};
        \\pub fn view(bytes: []align(page) const u8) []align(page) const u8 { return bytes; }
        \\pub fn map(addr: ?[*]align(page) u8, buf: []align(16) u8) E![]align(page) u8 {
        \\    if (addr != null) return error.Busy;
        \\    return buf;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "map.zig", .bytes = "const page = 16;" ++ body },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "const page = 3;" ++ body;
    try testing.expectError(error.OutOfRange, s.beginFiles(&files, "start"));
    files[1].bytes = "const page = 16;" ++ body;
    files[0].bytes =
        \\export fn start() u8 {
        \\    const buf: [2]u8 align(4) = .{ 1, 41 };
        \\    return @import("map.zig").view(&buf)[1];
        \\}
    ;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "an inferred mutable record takes the successful try payload by value" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct {
        \\    n: u8,
        \\    fn get(self: Item, fail: bool) error{Busy}!Item {
        \\        if (fail) return error.Busy;
        \\        return self;
        \\    }
        \\};
        \\fn read(item: Item, fail: bool) error{Busy}!u8 {
        \\    var copy = try item.get(fail);
        \\    copy.n += 5;
        \\    return item.n + copy.n;
        \\}
        \\export fn start() u8 {
        \\    const item = Item{ .n = 15 };
        \\    return (read(item, false) catch 1) + (read(item, true) catch 7);
        \\}
    , "start", 42);
}

test "typed try resolves the constructor of a specialized factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const A = enum { big };
        \\fn F(comptime T: type, comptime alignment: ?A) type {
        \\    if (alignment) |_| @compileError("bad");
        \\    return struct {
        \\        const Self = @This();
        \\        val: T,
        \\        fn init(n: T) error{Empty}!Self {
        \\            if (n == 0) return error.Empty;
        \\            return .{ .val = n };
        \\        }
        \\    };
        \\}
        \\fn read(n: u8) error{Empty}!u8 {
        \\    var f: F(u8, null) = try .init(n);
        \\    f.val += 1;
        \\    return f.val;
        \\}
        \\export fn start() u8 { return (read(37) catch 0) + (read(0) catch 4); }
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "typed mutable try follows edits to the constructor's imported field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Inner = @import("dep.zig").Inner;
        \\const Item = struct {
        \\    const Self = @This();
        \\    inner: Inner,
        \\    fn init(fail: bool) error{Busy}!Self {
        \\        if (fail) return error.Busy;
        \\        return .{ .inner = .{ .n = 30 } };
        \\    }
        \\};
        \\fn read(fail: bool) error{Busy}!u8 {
        \\    var item: Item = try .init(fail);
        \\    item.inner.n += @sizeOf(Inner);
        \\    return @intCast(item.inner.n);
        \\}
        \\export fn start() u8 { return (read(false) catch 1) + (read(true) catch 7); }
    ;
    for ([_][:0]const u8{ "pub const Inner = struct { n: u8 };", "pub const Inner = struct { n: u16 };" }, 38..) |dep, expected| {
        try tests.checkFiles(&s, &.{
            .{ .path = "root.zig", .bytes = source },
            .{ .path = "dep.zig", .bytes = dep },
        }, "start", @intCast(expected));
    }
}

test "try in a record literal selects a nested factory field's constructor" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Family(comptime n: usize) type {
        \\    return struct {
        \\        pub const Part = struct {
        \\            data: [n]u8,
        \\            pub fn make(data: [n]u8) error{Bad}!Part {
        \\                if (data[0] == 0) return error.Bad;
        \\                return .{ .data = data };
        \\            }
        \\        };
        \\    };
        \\}
        \\const Pair = Family(2);
        \\const Whole = struct {
        \\    part: Pair.Part,
        \\    fn make(data: *const [4]u8) error{Bad}!Whole {
        \\        return .{ .part = try .make(data[1..3].*) };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const p = Whole.make(&.{ 1, 2, 42, 4 }) catch return 0;
        \\    return p.part.data[1];
        \\}
    , "start", 42);
}

test "try in a Self literal selects the field's constructor over the enclosing one" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Inner = struct {
        \\    n: u8,
        \\    fn init(fail: bool) !Inner {
        \\        if (fail) return error.Busy;
        \\        return .{ .n = 31 };
        \\    }
        \\};
        \\const Outer = struct {
        \\    const Self = @This();
        \\    inner: Inner = .{ .n = 0 },
        \\    extra: u8,
        \\    fn init(fail: bool) !Self {
        \\        return Self{ .inner = try .init(fail), .extra = 4 };
        \\    }
        \\};
        \\fn read(fail: bool) !u8 {
        \\    const value = try Outer.init(fail);
        \\    return value.inner.n + value.extra;
        \\}
        \\export fn start() u8 { return (read(false) catch 1) + (read(true) catch 7); }
    , "start", 42);
}

test "typed try resolves a record constructor and propagates failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Token = struct {
        \\    n: u8,
        \\    fn init(fail: bool) error{Busy}!Token {
        \\        if (fail) return error.Busy;
        \\        return .{ .n = 35 };
        \\    }
        \\};
        \\fn read(fail: bool) error{Busy}!u8 {
        \\    const n = while (true) {
        \\        const token: Token = try .init(fail);
        \\        break token.n;
        \\    };
        \\    return n;
        \\}
        \\export fn start() u8 { return (read(false) catch 1) + (read(true) catch 7); }
    , "start", 42);
}

test "error fallback copies the suffix only when its labeled arm runs" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn write(fail: bool) error{Full}!void {
        \\    if (fail) return error.Full;
        \\}
        \\fn render(fail: bool, short: []const u8) u8 {
        \\    var buf = [_]u8{ 1, 2, 3, 4 };
        \\    const msg = if (write(fail)) |_| short else |_| blk: {
        \\        @memcpy(buf[2..], "xy");
        \\        break :blk &buf;
        \\    };
        \\    if (!fail) {
        \\        if (buf[2] != 3 or buf[3] != 4) return 1;
        \\        return if (msg.len == 1 and msg[0] == 's') 20 else 2;
        \\    }
        \\    if (msg.len != 4 or msg[1] != 2) return 3;
        \\    return if (msg[2] == 'x' and msg[3] == 'y') 22 else 4;
        \\}
        \\export fn start() u8 { return render(false, "s") + render(true, "s"); }
    , "start", 42);
    try testing.expectError(error.RuntimeArgument, s.begin(
        \\fn render(ok: bool, n: u8) u8 {
        \\    comptime var buf: [3]u8 = "abc".*;
        \\    const result = if (ok) n else blk: {
        \\        @memcpy(&buf, "xyz");
        \\        break :blk n + 1;
        \\    };
        \\    return result + buf[0];
        \\}
        \\export fn start() u8 { return render(false, 1); }
    , "start"));
}

test "switch arms inherit the destination tuple element type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { small, large };
        \\fn pair(mode: Mode) !struct { u8, u32 } {
        \\    return .{
        \\        switch (mode) { .small => 20, .large => 22 },
        \\        switch (mode) { .small => 513, .large => 0xffffffff },
        \\    };
        \\}
        \\fn read() !u8 {
        \\    const a, const b = try pair(.small);
        \\    const c, const d = try pair(.large);
        \\    if (b != 513 or d != 0xffffffff) return 1;
        \\    return a + c;
        \\}
        \\export fn start() u8 { return read() catch return 2; }
    , "start", 42);
}

test "catch and switch breaks infer each destructured field across a guarded return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn first(n: u8) error{Empty}!u16 {
        \\    if (n == 0) return error.Empty;
        \\    return @as(u16, n) + 300;
        \\}
        \\fn second(n: u8) error{Small,Large}!u8 {
        \\    if (n == 2) return error.Small;
        \\    if (n == 3) return error.Large;
        \\    return n;
        \\}
        \\fn read(n: u8) u8 {
        \\    const value, const flag = blk: {
        \\        const x = first(n) catch break :blk .{ 310, true };
        \\        if (n == 1) return 7;
        \\        const y = second(n) catch |err| switch (err) {
        \\            error.Small => break :blk .{ x, false },
        \\            else => break :blk .{ 320, false },
        \\        };
        \\        switch (y) {
        \\            4, 6 => break :blk .{ x, true },
        \\            else => break :blk .{ x, false },
        \\        }
        \\    };
        \\    return @intCast(value - 300 + @as(u16, @intFromBool(flag)) * 30);
        \\}
        \\export fn start() u8 {
        \\    if (read(0) != 40 or read(1) != 7) return 1;
        \\    if (read(2) != 2 or read(3) != 20) return 2;
        \\    if (read(4) != 34 or read(5) != 5) return 3;
        \\    return read(6);
        \\}
    , "start", 36);
}

test "failed tries in either inline destructuring arm skip the remaining operands and tail" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn take(n: u8) error{Bad}!u8 {
        \\    if (n == 0) return error.Bad;
        \\    return n;
        \\}
        \\inline fn pair(x: u8) error{Bad}!u8 {
        \\    const a: u8, const b: u8 = if (x < 4) .{ try take(x), try take(x - 1) } else .{ 5, try take(x - 4) };
        \\    return a * 3 + b;
        \\}
        \\fn read(x: u8) u8 { return pair(x) catch 13; }
        \\export fn start() u8 { return read(0) + read(1) + read(3) + read(4) + read(6); }
    , "start", 67);
}

test "try destructures tuple results only on success" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Error = error{EndOfStream};
        \\fn pair(n: usize) Error!struct { usize, usize } {
        \\    if (n == 0) return error.EndOfStream;
        \\    if (n == 40) return .{ n, 2 };
        \\    return .{ n, 3 };
        \\}
        \\fn mixed(n: usize) Error!struct { u8, usize, u16 } {
        \\    return .{ 7, n, 513 };
        \\}
        \\fn read(n: usize) Error!u8 {
        \\    const a, const b = try pair(n);
        \\    const x, const y, const z = try mixed(a);
        \\    if (x != 7 or y != 40 or z != 513) return 3;
        \\    return @intCast(y + b);
        \\}
        \\export fn start() u8 {
        \\    _ = read(0) catch |err| {
        \\        if (err != error.EndOfStream) return 1;
        \\        return read(40) catch return 2;
        \\    };
        \\    return 4;
        \\}
    , "start", 42);
}

test "try resolves a constructor from the returned tuple position" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Other = struct { bytes: []const u8 };
        \\const Name = struct {
        \\    bytes: []const u8,
        \\    fn init(bytes: []const u8) error{Bad}!
    ;
    const suffix =
        \\ {
        \\        if (bytes.len == 0) return error.Bad;
        \\        return .{ .bytes = bytes };
        \\    }
        \\};
        \\fn expand(bytes: []const u8) error{Bad}!struct { usize, Name } {
        \\    var n: usize = 0;
        \\    for (0..bytes.len) |_| {
        \\        if (bytes[n] == 0) {
        \\            n += 1;
        \\        } else {
        \\            return .{ n, try .init(bytes[n + 1 ..]) };
        \\        }
        \\    }
        \\    return error.Bad;
        \\}
        \\fn read(bytes: []const u8) u8 {
        \\    const n, const name = expand(bytes) catch return 7;
        \\    return name.bytes[0] + @as(u8, @intCast(n));
        \\}
        \\export fn start() u8 { return read("\x00#\"") + read("#"); }
    ;
    try tests.checkSource(&s, prefix ++ "Name" ++ suffix, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "Other" ++ suffix, "start"));
}

test "switch arms inherit the scalar type of each returned tuple element" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { first, second };
        \\fn pair(mode: Mode) error{Bad}!struct { u8, u32 } {
        \\    return .{
        \\        switch (mode) { .first => 7, .second => 11 },
        \\        switch (mode) { .first => 65537, .second => 513 },
        \\    };
        \\}
        \\fn read(mode: Mode) error{Bad}!u32 {
        \\    const a, const b = try pair(mode);
        \\    return a + b;
        \\}
        \\export fn start() u32 {
        \\    const first = read(.first) catch return 0;
        \\    return first + (read(.second) catch return 0);
        \\}
    , "start", 66068);
}

test "a dereferenced capture supplies the namespace for a fallible constructor" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct {
        \\    n: usize,
        \\    fn make(n: usize) error{Denied}!Item {
        \\        if (n == 2) return error.Denied;
        \\        return .{ .n = n + 10 };
        \\    }
        \\};
        \\fn fill(items: *[3]Item) !void {
        \\    for (items, 0..) |*t, i| t.* = try .make(i);
        \\}
        \\export fn start() usize {
        \\    var items = [3]Item{ .{ .n = 0 }, .{ .n = 0 }, .{ .n = 21 } };
        \\    fill(&items) catch return items[0].n + items[1].n + items[2].n;
        \\    return 0;
        \\}
    , "start", 42);
}

test "a record field supplies the namespace for a fallible constructor" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Other = struct { n: usize };
        \\const Handle = struct {
        \\    n: usize,
        \\    fn open(n: usize) error{Denied}!Handle {
        \\        if (n == 0) return error.Denied;
        \\        return .{ .n = n };
        \\    }
        \\};
        \\const Server = struct { guard: usize, handle: Handle };
        \\fn install(s: *Server, n: usize) error{Denied}!void {
        \\    s.handle = try .open(n);
        \\}
        \\export fn start() usize {
        \\    var server = Server{ .guard = 7, .handle = .{ .n = 3 } };
        \\    install(&server, 35) catch return 1;
        \\    install(&server, 0) catch return server.guard + server.handle.n;
        \\    return 2;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    for ([_][2][]const u8{
        .{ "!Handle", "!Other" },
        .{ "s: *Server", "s: *const Server" },
    }) |edit| {
        const bad = try std.mem.replaceOwned(u8, gpa, source ++ "\x00", edit[0], edit[1]);
        defer gpa.free(bad);
        try testing.expectError(error.TypeMismatch, s.begin(bad[0 .. bad.len - 1 :0], "start"));
    }
}

test "field result evaluates the fallible input once even when the payload is unused" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = extern struct { n: u8 };
        \\fn read(count: *u8, ok: bool) anyerror!u8 {
        \\    count.* += 1;
        \\    if (!ok) return error.Bad;
        \\    return 3;
        \\}
        \\fn run(ok: bool) u8 {
        \\    var count: u8 = 0;
        \\    const r = R{ .n = read(&count, ok) catch undefined };
        \\    if (!ok) return count;
        \\    return count * 10 + r.n;
        \\}
        \\export fn start() u8 {
        \\    if (run(true) != 13) return 99;
        \\    return run(false);
        \\}
    , "start", 1);
}

test "field result ignores undefined on catch success" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = extern struct { n: isize };
        \\fn run() u8 {
        \\    var x: anyerror!isize = 1;
        \\    _ = &x;
        \\    const r = R{ .n = x catch undefined };
        \\    return @intFromBool(r.n == 1);
        \\}
        \\export fn start() u8 { return run() + comptime run(); }
    , "start", 2);
}

test "bare merged error results agree across callback fields by name" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\const Table = struct { run: *const fn (api.Input) api.Failure };
        \\const Errors = error{Stopped} || error{Denied, Stopped};
        \\fn run(mode: api.Mode) Errors {
        \\    if (mode == .stop) return error.Stopped;
        \\    return error.Denied;
        \\}
        \\fn call(t: *const Table) u8 {
        \\    if (t.run(.stop) != error.Stopped) return 1;
        \\    if (t.run(.go) != error.Denied) return 2;
        \\    return 42;
        \\}
        \\export fn start() u8 { return call(&.{ .run = run }); }
    ;
    const mode = "pub const Mode = enum(u8) { stop, go };";
    const errors = "pub const Failure = error{Denied} || error{Stopped};";
    const alias = "pub const Input = Mode;";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = mode ++ alias ++ errors },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = mode ++ alias ++ "pub const Failure = error{Denied} || error{Other};";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = mode ++ "pub const Input = enum(u8) { stop, go };" ++ errors;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "an open callback preserves dynamic errors passed back from the callee" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fail(n: u16) anyerror!u8 { const err = @errorFromInt(n); return err; }
        \\fn use(f: *const fn(u16) anyerror!u8, x: u16) u8 {
        \\    return f(x) catch |e| {
        \\        if (e == error.Other) return 40;
        \\        if (e == error.Bad) return 2;
        \\        return 3;
        \\    };
        \\}
        \\export fn start() u8 { return use(fail, @intFromError(error.Other)) + use(fail, @intFromError(error.Bad)); }
    , "start", 42);
}

test "bare callback errors widen by name to closed and open sets" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "error{Absent,Bad,Other}", "anyerror" }) |set| {
        try tests.checkSource(&s,
            \\fn fail(x: u8) error{Bad,Other} { if (x == 0) return error.Other; return error.Bad; }
            \\fn use(f: *const fn(u8)
        ++ " " ++ set ++
            \\) u8 {
            \\    if (f(0) != error.Other) return 1;
            \\    if (f(1) != error.Bad) return 2;
            \\    return 42;
            \\}
            \\export fn start() u8 { return use(fail); }
        , "start", 42);
    }
}

test "bare merged error expressions in signatures and callback results" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Cold};
        \\fn read() (error{Hot} || E) { return error.Hot; }
        \\fn cold() error{Cold} { return error.Cold; }
        \\fn invoke(f: *const fn () (E || error{Hot})) u8 {
        \\    return if (f() == error.Hot) 40 else 2;
        \\}
        \\export fn start() u8 { return invoke(read) + invoke(cold); }
    , "start", 42);
}

test "qualified callback prototypes resolve sibling errors and preserve slice sentinels" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Mode = enum {
        \\    a, b,
        \\    const Err = error{Empty} || error{Full};
        \\    const Op = fn ([:0]const u8) Err![:0]const u8;
        \\};
        \\fn apply(f: *const Mode.Op, s: [:0]const u8) u8 {
        \\    const bytes = f(s) catch |err| return if (err == error.Empty) 9 else 1;
        \\    return bytes[0];
        \\}
        \\export fn start() u8 { return apply(echo, "!") + apply(echo, ""); }
        \\fn echo(s: [:0]const u8) Mode.Err!
    ;
    const body = "const u8 { if (s.len == 0) return error.Empty; return s; }";
    try tests.checkSource(&s, source ++ "[:0]" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "[]" ++ body, "start"));
}

test "returned local callback resolves an enclosing enum's merged error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum {
        \\    echo, tail,
        \\    const Err = error{Empty} || error{Full};
        \\    const Op = fn ([:0]const u8) Err![:0]const u8;
        \\    fn get(comptime mode: Mode) Op {
        \\        switch (mode) {
        \\            .echo => return struct {
        \\                fn run(s: [:0]const u8) Err![:0]const u8 {
        \\                    if (s.len == 0) return error.Empty;
        \\                    return s;
        \\                }
        \\            }.run,
        \\            .tail => return struct {
        \\                fn run(s: [:0]const u8) Err![:0]const u8 {
        \\                    return s[1..];
        \\                }
        \\            }.run,
        \\        }
        \\    }
        \\};
        \\fn apply(f: *const Mode.Op, s: [:0]const u8) u8 {
        \\    const bytes = f(s) catch |err| return if (err == error.Empty) 9 else 1;
        \\    return bytes[0];
        \\}
        \\export fn start() u8 {
        \\    const mode = Mode.echo;
        \\    const other = Mode.tail;
        \\    return apply(mode.get(), "!") + apply(mode.get(), "") + apply(other.get(), "AB");
        \\}
    , "start", 108);
}

test "a pointer receiver calls a qualified callback field with a fallible slice result" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Mode = enum {
        \\    echo,
        \\    const Err = error{Empty};
        \\    const Op = fn ([:0]const u8) Err![:0]const u8;
        \\};
        \\const Context = struct {
        \\    bias: u8,
        \\    op: *const Mode.Op,
        \\    fn apply(self: *Context, s: [:0]const u8) !u8 {
        \\        const bytes = try self.op(s);
        \\        return bytes[0] + self.bias;
        \\    }
        \\};
        \\fn echo(s: [:0]const u8) Mode.Err![:0]const u8 {
        \\    if (s.len == 0) return error.Empty;
        \\    return s;
        \\}
        \\export fn start() u8 {
        \\    var ctx = Context{ .bias = 9, .op = echo };
        \\    return ctx.apply(
    ;
    const tail = ") catch |err| return if (err == error.Empty) 7 else 1; }";
    try tests.checkSource(&s, source ++ "\"!\"" ++ tail, "start", 42);
    try tests.checkSource(&s, source ++ "\"\"" ++ tail, "start", 7);
}

test "generic anyerror preserves identity directly and through an inferred union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fail(x: anytype) anyerror { if (x) return error.Left; return error.Right; }
        \\fn go(x: bool) !void { return fail(x); }
        \\export fn start() u8 {
        \\    go(false) catch |e| return if (e == error.Right and fail(true) == error.Left) 42 else 0;
        \\    return 1;
        \\}
    , "start", 42);
}

test "a returned error set call compares by name in both operand orders" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fail(n: u8) anyerror {
        \\    if (n == 1) return error.Other;
        \\    return error.Failure;
        \\}
        \\fn get(n: u8) anyerror!i32 {
        \\    if (n == 0) return 0;
        \\    return fail(n);
        \\}
        \\fn matches(want: anyerror, n: u8) bool { return want == get(n); }
        \\export fn start() u8 {
        \\    if (comptime error.Failure != get(2)) return 2;
        \\    if (get(0) == error.Missing) return 3;
        \\    if (get(1) == error.Failure) return 4;
        \\    return @intFromBool(matches(error.Other, 1));
        \\}
    , "start", 1);
}

test "call restores argument frames only on success" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &traceFiles(
        \\fn fail() error{Bad}!u8 { return error.Bad; }
        \\fn consume(x: error{Bad}!u8) u8 { return x catch 21; }
        \\fn pass(x: error{Bad}!u8, bad: bool) error{Bad}!u8 {
        \\    const n = x catch 21;
        \\    if (bad) return error.Bad;
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    const a = consume(fail());
        \\    if (@errorReturnTrace().?.index != 0) return 11;
        \\    const b = pass(fail(), false) catch return 12;
        \\    if (@errorReturnTrace().?.index != 0) return 13;
        \\    _ = pass(fail(), true) catch {
        \\        if (@errorReturnTrace().?.index != 2) return 14;
        \\        _ = consume(fail());
        \\        if (@errorReturnTrace().?.index != 2) return 15;
        \\    };
        \\    if (@errorReturnTrace().?.index != 0) return 16;
        \\    return a + b;
        \\}
    ), "start", 42);
}

test "continue and break discard only the current iteration's frames" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &traceFiles(
        \\fn read(n: u8) error{Bad}!u8 {
        \\    if (n != 1) return error.Bad;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    const prior = read(0);
        \\    _ = prior catch 0;
        \\    var sum: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < 3) : (i += 1) {
        \\        if (@errorReturnTrace().?.index != 1) return 11;
        \\        const n = read(i) catch continue;
        \\        sum += n;
        \\    }
        \\    if (@errorReturnTrace().?.index != 1) return 12;
        \\    while (i < 5) : (i += 1) {
        \\        const x = read(i);
        \\        const n = x catch break;
        \\        sum += n;
        \\    }
        \\    if (@errorReturnTrace().?.index != 1) return 13;
        \\    return sum;
        \\}
    ), "start", 42);
}

test "comptime anytype keeps the status and name of each void error union" {
    var s = Session.init(gpa);
    defer s.deinit();
    const probe =
        \\fn probe(comptime x: anytype) u8 {
        \\    x catch |e| return if (e == error.Lost) 7 else 1;
        \\    return 5;
        \\}
    ;
    try tests.checkSource(&s, probe ++
        \\export fn start() u8 {
        \\    if (probe(@as(anyerror!void, {})) != 5) return 1;
        \\    if (probe(@as(anyerror!void, error.Other)) != 1) return 2;
        \\    if (probe(@as(error{Lost}!void, error.Lost)) != 7) return 3;
        \\    if (probe(@as(anyerror!void, error.Lost)) != 7) return 4;
        \\    return probe(@as(anyerror!void, {}));
        \\}
    , "start", 5);
    try testing.expectError(error.RuntimeArgument, s.begin(probe ++
        \\fn get(b: bool) error{Lost}!void { if (b) return error.Lost; }
        \\fn run(b: bool) u8 { return probe(get(b)); }
        \\export fn start() u8 { return run(true); }
    , "start"));
}

test "catch reads a mutable void error union without an errorable call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(fail: bool) u8 {
        \\    var x: error{Foo,Bar}!void = {};
        \\    if (fail) x = error.Bar;
        \\    x catch |e| return if (e == error.Bar) 4 else 0;
        \\    return 2;
        \\}
        \\export fn start() u8 { return run(true) * 10 + run(false); }
    , "start", 42);
    inline for (.{ "error.Bar", "3" }) |bad| {
        try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { var x: error{Foo}!void = " ++ bad ++ "; _ = &x; x catch {}; return 0; }", "start"));
    }
}

test "captured catch joins an early and a final break before resuming success" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(b: bool) error{Bad}!void { if (b) return error.Bad; }
        \\fn run(n: u8) u8 {
        \\    var x: u8 = 1;
        \\    done: {
        \\        defer x += 10;
        \\        check(n > 0) catch |err| {
        \\            defer x += 5;
        \\            if (err == error.Bad) x += 2;
        \\            check(n > 1) catch break :done;
        \\            x += 4;
        \\            break :done;
        \\        };
        \\        x += 8;
        \\    }
        \\    return x;
        \\}
        \\export fn start() u8 { return run(0) + run(1) * 3 + run(2) * 4; }
    , "start", 157);
}

test "a nested catch break restores the trace after the label's cleanup" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &traceFiles(
        \\fn check(b: bool) error{Bad}!void { if (b) return error.Bad; }
        \\fn run(fail: bool) u8 {
        \\    var x: u8 = 1;
        \\    done: {
        \\        defer x += @as(u8, @intCast(@errorReturnTrace().?.index)) * 3;
        \\        if (@errorReturnTrace()) |t| if (t.index == 0) {
        \\            check(fail) catch break :done;
        \\            x += 4;
        \\        };
        \\        x += 2;
        \\    }
        \\    return x + @as(u8, @intCast(@errorReturnTrace().?.index));
        \\}
        \\export fn start() u8 { return run(true) * 10 + run(false); }
    ), "start", 47);
}

test "both arms of an error capture can break past the handler's trace restore" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &traceFiles(
        \\fn check(b: bool) error{Bad}!void { if (b) return error.Bad; }
        \\fn read(n: u8) error{Absent}!u8 { if (n == 0) return error.Absent; return n; }
        \\fn run(n: u8) u8 {
        \\    var x: u8 = 1;
        \\    done: {
        \\        if (read(n)) |value| {
        \\            x += value;
        \\            check(value == 1) catch break :done;
        \\            x += 4;
        \\        } else |_| {
        \\            x += 8;
        \\            check(n == 0) catch break :done;
        \\            x += 16;
        \\        }
        \\        x += 32;
        \\    }
        \\    return x + @as(u8, @intCast(@errorReturnTrace().?.index));
        \\}
        \\export fn start() u8 { return run(0) + run(1) * 2 + run(2); }
    ), "start", 52);
}

test "nested catch restores the enclosing trace and rethrow preserves both frames" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &traceFiles(
        \\fn fail() error{Bad}!void { return error.Bad; }
        \\fn recover(propagate: bool) error{Bad}!void {
        \\    fail() catch |err| {
        \\        if (propagate) return err;
        \\        return;
        \\    };
        \\}
        \\export fn start() u8 {
        \\    fail() catch {
        \\        if (@errorReturnTrace().?.index != 1) return 1;
        \\        fail() catch {
        \\            if (@errorReturnTrace().?.index != 2) return 2;
        \\        };
        \\        if (@errorReturnTrace().?.index != 1) return 3;
        \\        recover(false) catch return 4;
        \\        if (@errorReturnTrace().?.index != 1) return 5;
        \\    };
        \\    if (@errorReturnTrace().?.index != 0) return 6;
        \\    recover(true) catch {
        \\        if (@errorReturnTrace().?.index != 2) return 7;
        \\    };
        \\    if (@errorReturnTrace().?.index != 0) return 8;
        \\    return 42;
        \\}
    ), "start", 42);
}

test "fallback values and a successful retry consume the failed call's trace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &traceFiles(
        \\fn number() error{Bad}!u8 { return error.Bad; }
        \\fn fail() error{Bad}!void { return error.Bad; }
        \\fn again() error{Bad}!void { return; }
        \\fn fallback() u8 { return number() catch 21; }
        \\export fn start() u8 {
        \\    const n = number() catch 21;
        \\    if (@errorReturnTrace().?.index != 0) return 11;
        \\    if (fail()) |_| return 12 else |_| {
        \\        if (@errorReturnTrace().?.index != 1) return 13;
        \\        const m = number() catch 22;
        \\        if (m != 22) return 14;
        \\        if (@errorReturnTrace().?.index != 1) return 15;
        \\    }
        \\    if (@errorReturnTrace().?.index != 0) return 16;
        \\    (fail() catch again()) catch return 17;
        \\    if (@errorReturnTrace().?.index != 0) return 18;
        \\    return n + fallback();
        \\}
    ), "start", 42);
}

test "a record catch falls back to a second call and returns the first error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { x: u8 };
        \\fn first(x: u8) error{First}!Item {
        \\    if (x != 1) return error.First;
        \\    return .{ .x = 11 };
        \\}
        \\fn second(x: u8) error{Second}!Item {
        \\    if (x != 2) return error.Second;
        \\    return .{ .x = 24 };
        \\}
        \\fn read(x: u8) error{First}!u8 {
        \\    const item = first(x) catch |err| (second(x) catch return err);
        \\    return item.x;
        \\}
        \\export fn start() u8 { return (read(1) catch 0) + (read(2) catch 0) + (read(3) catch 7); }
    , "start", 42);
}

test "nested catch maps the last failure without reading a record" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const R = struct { n: i32 };
        \\fn read(ok: bool) anyerror!R { if (!ok) return error.Wrong; return .{ .n = 3 }; }
        \\fn get(ok: bool) anyerror!R {
        \\    _ = read(false) catch read(ok) catch return error.Bad;
        \\    unreachable;
        \\}
        \\fn check(expected: anyerror, result: anytype) u8 {
        \\    if (result) |_| return 2 else |err| return if (err == expected) 7 else 1;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { return check(error.Bad, get(false)) * 10 + comptime check(error.Bad, get(false)); }", "start", 77);
    try tests.checkSource(&s, source ++ "export fn start() u8 { return check(error.Bad, get(true)); }", "start", error.ReachedUnreachable);
}

test "discarded nested catch only runs the next call on failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var trace: u8 = 0;
        \\fn next() u8 { trace = trace * 10 + 2; return 3; }
        \\fn read(n: u8, ok: bool) anyerror!u8 {
        \\    trace = trace * 10 + n;
        \\    if (!ok) return error.Wrong;
        \\    return 7;
        \\}
        \\fn choose(a: bool, b: bool) anyerror!u8 {
        \\    _ = read(1, a) catch read(next(), b) catch return error.Bad;
        \\    return 9;
        \\}
        \\export fn start() u8 {
        \\    const a = choose(true, false) catch return 1;
        \\    if (a != 9 or trace != 1) return 2;
        \\    trace = 0;
        \\    const b = choose(false, true) catch return 3;
        \\    if (b != 9 or trace != 123) return 4;
        \\    trace = 0;
        \\    _ = choose(false, false) catch |err| return if (err == error.Bad) trace else 5;
        \\    return 6;
        \\}
    , "start", 123);
}

test "bare and implicit returns put present void inside a successful error union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\noinline fn get(n: u8) error{Bad}!?void {
        \\    if (n == 0) return error.Bad;
        \\    if (n == 1) return null;
        \\    if (n == 2) return;
        \\}
        \\fn read(n: u8) u8 {
        \\    const value = get(n) catch return 2;
        \\    return if (value == null) 4 else 18;
        \\}
        \\export fn start() u8 { return read(0) + read(1) + read(2) + read(3); }
    , "start", 42);
}

test "optional void error union field distinguishes absence, success and failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Work = struct { const E = error{Busy, Lost}; };
        \\fn finish(fail: bool) Work.E!void { if (fail) return error.Lost; }
        \\export fn start() u8 {
        \\    const S = struct {
        \\        n: usize,
        \\        result: ?Work.E!void,
        \\        fn run(self: *@This(), fail: bool) void { self.result = finish(fail); }
        \\    };
        \\    var s: S = .{ .n = 17, .result = null };
        \\    if (s.result != null) return 1;
        \\    s.run(false);
        \\    s.result.? catch return 2;
        \\    s.result = null;
        \\    if (s.result != null) return 5;
        \\    s.run(true);
        \\    s.result.? catch |err| return if (err == error.Lost) @intCast(s.n) else 3;
        \\    return 4;
        \\}
    , "start", 17);
}

test "optional error union order distinguishes absent, failed and present zero" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn get(n: u8) anyerror!?Item {
        \\    if (n == 1) return null;
        \\    if (n == 2) return error.Bad;
        \\    return Item{ .n = n };
        \\}
        \\fn read(n: u8) !u8 {
        \\    const x: Item = (try get(n)) orelse return error.Absent;
        \\    return x.n;
        \\}
        \\fn check(result: anytype) u8 {
        \\    if (result) |n| return n else |e| return if (e == error.Bad) 2 else 1;
        \\}
        \\export fn start() u8 {
        \\    if (?(anyerror!i32) != ?(anyerror!i32)) return 99;
        \\    if (?(anyerror!i32) == anyerror!?i32) return 98;
        \\    return check(read(0)) * 100 + check(read(1)) * 10 + check(read(2));
        \\}
    , "start", 12);
}

test "fallible branch values select a void success or an error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn f(b: bool) anyerror!void { if (b) return error.Bad; }
        \\fn choose(b: bool) u8 { const x = if (f(b)) 1 else |_| @as(u8, 7); return x; }
        \\export fn start() u8 { return choose(false) * 10 + choose(true); }
    , "start", 17);
}

test "fallible switch joins transformed payload and recovery values" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn f(b: bool) anyerror!u8 { if (b) return error.Bad; return 8; }
        \\fn choose(b: bool) u8 {
        \\    const x = if (f(b)) |v| v + 1 else |e| switch (e) {
        \\        error.Other, error.Bad => 3, error.Last => @as(u8, 2), else => unreachable,
        \\    };
        \\    return x;
        \\}
        \\export fn start() u8 { return choose(false) * 10 + choose(true); }
    , "start", 93);
}

test "fallible try in a plain function needs an empty set" {
    var s = Session.init(gpa);
    defer s.deinit();
    const caller = "export fn start() u32 { return try f(); }";
    try tests.checkSource(&s, caller ++ "fn f() error{}!u32 { return 123; }", "start", 123);
    try tests.checkSource(&s, caller ++ "fn f() !u32 { return 456; }", "start", 456);
    try testing.expectError(error.TypeMismatch, s.begin(caller ++ "fn f() !u32 { return error.Bad; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { try read(); return 42; } fn read() anyerror!u16 { return 1; }", "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("expected type 'u8', found 'anyerror'", d.reason.lowering);
    try testing.expectEqual(24, d.location.column);
    try testing.expectEqualStrings("function cannot return an error", d.notes[0].message);
    try testing.expectEqual(19, d.notes[0].location.column);
}

test "fallible try through a conditional propagates the selected error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn f() !u16 { return 123; }
        \\fn choose(b: bool) !u32 { return try if (b) f() else error.Bad; }
        \\export fn start() u32 { return (choose(true) catch 1) + (choose(false) catch 7); }
    , "start", 130);
}

test "forwarding a try pointer preserves its access" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Table = struct { n: u64 };
        \\fn lookup(t: *Table) error{Bad}!*const Table { return t; }
        \\fn total(table: *Table) error{Bad}!u64 {
        \\    const t = try lookup(table);
        \\    return get(t);
        \\}
        \\export fn start() u64 {
        \\    var t = Table{ .n = 29 };
        \\    return total(&t) catch 0;
        \\}
        \\fn get(t: *
    ;
    const tail = "Table) u64 { return t.n; }";
    try tests.checkSource(&s, source ++ "const " ++ tail, "start", 29);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ tail, "start"));
}

test "fallible try pointers borrow the slot only after success" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(ok: bool) !u32 { if (ok) return 11; return error.Bad; }
        \\fn probe(ok: bool) !u32 {
        \\    var result = get(ok);
        \\    const ptr: *u32 = &(try result);
        \\    const other: *const u32 = &(try get(true));
        \\    ptr.* += other.*;
        \\    return result catch unreachable;
        \\}
        \\export fn start() u32 { return (probe(true) catch 1) + (probe(false) catch 7); }
    , "start", 29);
}

test "fallible try through nested void calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn fail() !void { return error.Bad; }
        \\fn other() !void { return error.Other; }
        \\fn ok() !void {}
        \\fn choose(n: u8) !void { try if (n == 1) other() else if (n == 2) ok() else fail(); }
        \\fn probe(result: anytype) u8 {
        \\    if (result) return 7 else |e| return if (e == error.Bad) 3 else 1;
        \\}
        \\export fn start() u8 { return probe(choose(1)) * 100 + probe(choose(2)) * 10 + probe(choose(3)); }
    , "start", 173);
}

test "prototype error identity survives equal members and empty bodies" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\export fn start() usize {
        \\    const S = struct {
        \\        fn a() !void { return error.Red; }
        \\        fn b() !void { return error.Red; }
        \\        fn c() !void {}
        \\    };
        \\    const A = @typeInfo(@typeInfo(@TypeOf(S.a)).@"fn".return_type.?).error_union.error_set;
        \\    const B = @typeInfo(@typeInfo(@TypeOf(S.b)).@"fn".return_type.?).error_union.error_set;
        \\    const C = @typeInfo(@typeInfo(@TypeOf(S.c)).@"fn".return_type.?).error_union.error_set;
        \\    if (A == B or A == error{Red} or C == error{}) return 1;
        \\    if (@typeInfo(C).error_set.error_names.?.len != 0) return 2;
        \\    const names = @typeInfo(A).error_set.error_names.?;
        \\    if (names.len != 1) return 3;
        \\    return names[0][0];
        \\}
    ;
    try tests.checkSource(&s, source, "start", 'R');
}

test "a captured catch fallback calls a noreturn handler only for residual errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\var value: u8 = 42;
        \\fn get(n: u8) error{Busy,Bad}!*u8 {
        \\    if (n == 1) return error.Busy;
        \\    if (n == 2) return error.Bad;
        \\    return &value;
        \\}
        \\fn fail(e: anytype) noreturn {
        \\    switch (e) { error.Bad => unreachable }
        \\}
        \\fn read(n: u8) u8 {
        \\    const p = get(n) catch |err| switch (err) {
    ;
    const tail =
        \\        else => |other| fail(other),
        \\    };
        \\    return p.*;
        \\}
        \\export fn start() u8 { return read(
    ;
    const source = prefix ++ "error.Busy => return 7," ++ tail;
    try tests.checkSource(&s, source ++ "0); }", "start", 42);
    try tests.checkSource(&s, source ++ "1); }", "start", 7);
    try tests.checkSource(&s, source ++ "2); }", "start", error.ReachedUnreachable);
    inline for (.{ "Unknown", "Other" }) |name| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "error." ++ name ++ " => return 7," ++ tail ++ "0); }", "start"));
        try testing.expectEqualStrings("'error." ++ name ++ "' not a member of destination error set", s.diagnostic.?.reason.lowering);
    }
    // A void call cannot initialize the pointer on the failure edge.
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++
        \\        else => |other| log(other),
        \\    };
        \\    return p.*;
        \\}
        \\fn log(e: anytype) void { switch (e) { error.Busy, error.Bad => {} } }
        \\export fn start() u8 { return read(0); }
    , "start"));
}

test "discarded catch ends only the failed path in a generic noreturn handler" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn read(ok: bool) !?i64 {
        \\    if (ok) return 9;
        \\    return error.Bad;
        \\}
        \\fn fail(e: anytype) noreturn {
        \\    switch (e) { error.Bad => {} }
        \\    unreachable;
        \\}
        \\export fn start() u8 { _ =
    ;
    const suffix = " catch |e| fail(e); return 23; }";
    try tests.checkSource(&s, prefix ++ " read(true)" ++ suffix, "start", 23);
    try tests.checkSource(&s, prefix ++ " read(false)" ++ suffix, "start", error.ReachedUnreachable);
    try tests.checkSource(&s, prefix ++ " comptime read(true)" ++ suffix, "start", 23);
    try testing.expectError(error.ReachedUnreachable, s.begin(prefix ++ " comptime read(false)" ++ suffix, "start"));
}

test "a loop errdefer diagnoses only errors after registration" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn run(n: u8) error{Bad}!u8 {
        \\    var i: u8 = 0;
        \\    while (i < n) : (i += 1) {
        \\        if (i == 50) return error.Bad;
        \\        errdefer @compileError("reachable");
    ;
    const tail =
        \\    }
        \\    return i;
        \\}
        \\export fn start() u8 { return (run(2) catch 0) + 40; }
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try testing.expectError(error.ComptimeError, s.begin(head ++ "if (i == 51) return error.Bad;" ++ tail, "start"));
}

test "try skips error cleanup only for a proven empty callee" {
    var s = Session.init(gpa);
    defer s.deinit();
    const caller =
        \\fn relay() !void { errdefer @compileError("reachable"); return try leaf(); }
        \\export fn start() u8 { relay() catch return 1; return 42; }
    ;
    try tests.checkSource(&s, caller ++ "fn leaf() !void {}", "start", 42);
    try testing.expectError(error.ComptimeError, s.begin(caller ++ "fn leaf() !void { return error.Bad; }", "start"));
    try testing.expectError(error.ComptimeError, s.begin(caller ++ "fn leaf() error{Bad}!void {}", "start"));
    try tests.checkSource(&s, caller ++ "fn leaf() error{}!void {}", "start", 42);
    // Even with no named errors, the self edge is unresolved inside walk.
    try testing.expectError(error.ComptimeError, s.begin(
        \\fn walk(n: u8) !void {
        \\    errdefer @compileError("reachable");
        \\    if (n > 0) return try walk(n - 1);
        \\}
        \\export fn start() u8 { walk(3) catch return 1; return 42; }
    , "start"));
}

test "fallible @This results resolve qualified field types in their defining file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Iter = struct {
        \\    order: @import("types.zig").Order,
        \\    n: u32,
        \\    fn init(n: u32) !@This() {
        \\        if (n == 0) return error.Zero;
        \\        return .{ .order = .little, .n = n };
        \\    }
        \\};
        \\export fn start() u32 {
        \\    const it = Iter.init(42) catch return 1;
        \\    if (it.order != .little) return 2;
        \\    return it.n;
        \\}
        },
        .{ .path = "types.zig", .bytes = "pub const Order = enum { big, little };" },
    }, "start", 42);
}

test "a mutable optional record returns through an error union without reading absent storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const KV = struct { key: u32, value: u32 };
        \\const Other = struct { key: u32, value: u32 };
        \\fn fetch(n: u8) error{Bad}!?
    ;
    const suffix =
        \\ {
        \\    if (n == 2) return error.Bad;
        \\    var result: ?KV = null;
        \\    if (n == 1) result = KV{ .key = 19, .value = 23 };
        \\    return result;
        \\}
        \\fn check(n: u8) u32 {
        \\    const entry = fetch(n) catch return 7;
        \\    return if (entry) |e| e.key + e.value else 3;
        \\}
        \\export fn start() u32 { return check(0)*1000 + check(1)*10 + check(2); }
    ;
    try tests.checkSource(&s, prefix ++ "KV" ++ suffix, "start", 3427);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "Other" ++ suffix, "start"));
}

test "narrowing try shares the scalar helper and remaps its single inferred failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(n: u8) !u8 {
        \\    if (n == 0) return error.Zero;
        \\    return n;
        \\}
        \\fn sum(n: u8) error{Other, Zero}!u8 {
        \\    const a = try read(n);
        \\    const b = try read(n - 1);
        \\    return a + b;
        \\}
        \\export fn start() u8 {
        \\    if (sum(1) != error.Zero) return 0;
        \\    return sum(22) catch 0;
        \\}
    , "start", 43);
    try testing.expect(s.committed.?.units.contains("root.zig:read"));
}

test "narrowing try shares a void helper with one inferred failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(n: u8) !void { if (n == 0) return error.Zero; }
        \\fn run(n: u8) error{Other, Zero}!void {
        \\    try check(n);
        \\    try check(n - 1);
        \\}
        \\export fn start() u8 {
        \\    if (run(1) != error.Zero) return 0;
        \\    run(2) catch return 1;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expect(s.committed.?.units.contains("root.zig:check"));
}

test "try shares a single-error void method but expands a method with distinct failures" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Counter = struct {
        \\    n: u8,
        \\    fn add(self: *Counter, x: u8) !void {
        \\        if (x == 0) return error.Zero;
        \\        self.n += x;
        \\    }
        \\    fn check(self: *Counter, first: u8) !void {
        \\        if (self.n == first) return error.One;
        \\        if (self.n == 2) return error.Two;
        \\    }
        \\};
        \\fn run(n: u8) !u8 {
        \\    var c: Counter = .{ .n = n };
        \\    try c.check(1);
        \\    try c.add(n);
        \\    try c.add(2);
        \\    return c.n;
        \\}
        \\export fn start() u8 {
        \\    if (run(0) != error.Zero) return 1;
        \\    if (run(1) != error.One) return 2;
        \\    if (run(2) != error.Two) return 3;
        \\    return run(20) catch |err| return if (err == error.One) 4 else 5;
        \\}
    , "start", 42);
    try testing.expect(s.committed.?.units.contains("root.zig:Counter:add"));
    try testing.expect(!s.committed.?.units.contains("root.zig:Counter:check"));
}

test "recursive return and try forward a record, null and distinct ranked failures" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Pair = struct { a: u32, b: u32 };
        \\fn next(n: u32) !?Pair {
        \\    if (n > 7) return next(n - 4);
        \\    if (n > 3) return try next(n - 4);
        \\    if (n == 0) return error.Empty;
        \\    if (n == 1) return null;
        \\    if (n == 3) return error.Bad;
        \\    return .{ .a = 13, .b = 29 };
        \\}
        \\fn check(n: u32) u32 {
        \\    const p = (next(n) catch |err| switch (err) {
        \\        error.Empty => return 9,
        \\        error.Bad => return 21,
        \\    }) orelse return 7;
        \\    return p.a + p.b;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u32 { return check(8); }", "start", 9);
    try tests.checkSource(&s, source ++ "export fn start() u32 { return check(9); }", "start", 7);
    try tests.checkSource(&s, source ++ "export fn start() u32 { return check(10); }", "start", 42);
    try tests.checkSource(&s, source ++ "export fn start() u32 { return check(11); }", "start", 21);
}

test "a failed while poll returns before the switch in its body" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Item = struct { n: u32, extra: u32 };
        \\fn next(n: *u32) error{Bad}!?Item {
        \\    n.* += 1;
        \\    if (n.* == 3) return null;
        \\    if (n.* > 3) return error.Bad;
        \\    return .{ .n = n.*, .extra = 20 };
        \\}
        \\fn find(n: *u32, target: u32) error{Bad}!u32 {
        \\    while (try next(n)) |item| {
        \\        switch (item.n) {
        \\            1 => return item.extra + target,
        \\            else => {},
        \\        }
        \\    }
        \\    return 9;
        \\}
        \\fn check(start: u32) u32 {
        \\    var n = start;
        \\    const result = find(&n, 2) catch 70;
        \\    return result + n;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn run() u32 { return check(0); }", "run", 23);
    try tests.checkSource(&s, source ++ "export fn run() u32 { return check(1); }", "run", 12);
    try tests.checkSource(&s, source ++ "export fn run() u32 { return check(3); }", "run", 74);
}

test "an if condition catches a failed poll before testing its optional payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Item = struct { value: u32 };
        \\fn next(n: *u32) error{Bad}!?Item {
        \\    n.* += 1;
        \\    if (n.* == 2) return null;
        \\    if (n.* > 2) return error.Bad;
        \\    return .{ .value = 41 };
        \\}
        \\fn read(n: *u32) error{Bad}!u32 {
        \\    if (next(n) catch |err| {
        \\        n.* += 10;
        \\        return err;
        \\    }) |item| return item.value;
        \\    return 20;
        \\}
        \\fn check(start: u32) u32 {
        \\    var n = start;
        \\    const value = read(&n) catch 70;
        \\    return value + n;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn run() u32 { return check(0); }", "run", 42);
    try tests.checkSource(&s, source ++ "export fn run() u32 { return check(1); }", "run", 22);
    try tests.checkSource(&s, source ++ "export fn run() u32 { return check(2); }", "run", 83);
}

test "expanded while try exits on a matching record, exhaustion or poll failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Pair = struct { a: u32, b: u32 };
        \\fn next(n: *u32) !?Pair {
        \\    n.* += 1;
        \\    if (n.* == 3) return null;
        \\    if (n.* > 3) return error.TooFar;
        \\    return .{ .a = n.*, .b = 20 };
        \\}
        \\fn find(target: u32) !u32 {
        \\    var n: u32 = if (target == 5) 3 else 0;
        \\    while (try next(&n)) |pair| {
        \\        if (pair.a == target) return pair.a + pair.b;
        \\    }
        \\    return n;
        \\}
        \\fn check(target: u32) u32 {
        \\    return find(target) catch |err| switch (err) {
        \\        error.TooFar => 77,
        \\    };
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u32 { return check(2); }", "start", 22);
    try tests.checkSource(&s, source ++ "export fn start() u32 { return check(4); }", "start", 3);
    try tests.checkSource(&s, source ++ "export fn start() u32 { return check(5); }", "start", 77);
}

test "expanded while try distinguishes empty slices, exhaustion and poll failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn next(n: *u8) error{Bad}!?[]const u8 {
        \\    n.* += 1;
        \\    if (n.* == 1) return "";
        \\    if (n.* == 2) return "ab";
        \\    if (n.* == 3) return null;
        \\    return error.Bad;
        \\}
        \\fn scan(seed: u8) !u8 {
        \\    var n = seed;
        \\    var sum: u8 = 0;
        \\    while (try next(&n)) |part| {
        \\        sum += 1;
        \\        if (part.len == 2) sum += part[1] - 'a';
    ;
    const end =
        \\    }
        \\    return sum;
        \\}
        \\fn check(seed: u8) u8 {
        \\    return scan(seed) catch |err| switch (err) { error.Bad => 39 };
        \\}
        \\export fn start() u8 { return check(0) + check(3); }
    ;
    try tests.checkSource(&s, source ++ end, "start", 42);
    try tests.checkSource(&s, source ++ "if (part.len == 0) break;" ++ end, "start", 40);
}

test "labeled record break skips the loop exhaustion error" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn next(i: *u32) !?u32 {
        \\    if (i.* == 0) return null;
        \\    if (i.* > 3) return error.BadInput;
        \\    i.* -= 1;
        \\    return i.*;
        \\}
        \\fn find(n: u32) !u32 {
        \\    const result: struct { first: u32, last: u32 } = search: {
        \\        var i = n;
        \\        while (try next(&i)) |x| {
        \\            if (x == 1) break :search .{ .first = x, .last = n };
        \\        } else return error.Missing;
        \\    };
        \\    return result.first * 10 + result.last;
        \\}
        \\fn check(n: u32) u32 {
        \\    return find(n) catch |err| switch (err) {
        \\        error.Missing => 42,
        \\        error.BadInput => 77,
        \\    };
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u32 { return check(3); }", "start", 13);
    try tests.checkSource(&s, source ++ "export fn start() u32 { return check(1); }", "start", 42);
    try tests.checkSource(&s, source ++ "export fn start() u32 { return check(4); }", "start", 77);
}

test "captured while catch recovers with null only on failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { id: u32 };
        \\fn next(n: *u32) error{Bad,Other}!?Item {
        \\    n.* += 1;
        \\    if (n.* == 2) return error.Other;
        \\    if (n.* == 3) return null;
        \\    return .{ .id = 15 };
        \\}
        \\fn run(seed: u32) u32 {
        \\    var n = seed;
        \\    var failure: ?anyerror = null;
        \\    var sum: u32 = 0;
        \\    while (next(&n) catch |err| done: {
        \\        failure = err;
        \\        break :done null;
        \\    }) |item| { sum += item.id; }
        \\    if (failure) |err| {
        \\        if (err != error.Other) return 0;
        \\        sum += 22;
        \\    }
        \\    return sum + n;
        \\}
        \\export fn start() u32 { return run(0) + run(2); }
    , "start", 42);
}

test "captured while catch exits through either handler arm" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { id: u32 };
        \\fn next(n: u32) error{Bad}!?Item {
        \\    if (n == 1) return error.Bad;
        \\    return null;
        \\}
        \\fn run(n: u32, expected: ?anyerror) !u32 {
        \\    while (next(n) catch |err| {
        \\        if (expected) |e| {
        \\            if (e != err) return 0;
        \\            return 30;
        \\        } else return err;
        \\    }) |_| {}
        \\    return 5;
        \\}
        \\export fn start() u32 {
        \\    const a = run(1, error.Bad) catch return 1;
        \\    const b = run(1, null) catch 7;
        \\    const c = run(0, null) catch return 2;
        \\    return a + b + c;
        \\}
    , "start", 42);
}

test "a catch return in the while condition exits before the body's switch" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { a: u32, b: u32 };
        \\fn next(n: *u32) error{TooFar}!?Pair {
        \\    n.* += 1;
        \\    if (n.* == 3) return null;
        \\    if (n.* > 3) return error.TooFar;
        \\    return .{ .a = n.*, .b = 20 };
        \\}
        \\fn find(seed: u32) error{Bad}!u32 {
        \\    var n = seed;
        \\    while (next(&n) catch return error.Bad) |pair| {
        \\        switch (pair.a) {
        \\            2 => return pair.a + pair.b,
        \\            else => continue,
        \\        }
        \\    }
        \\    return n;
        \\}
        \\export fn start() u32 {
        \\    const a = find(0) catch return 1;
        \\    const b = find(2) catch return 2;
        \\    const c = find(3) catch 17;
        \\    return a + b + c;
        \\}
    , "start", 42);
}

test "returned void catch switch recovers one error and forwards the rest" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(n: u8) anyerror!void {
        \\    if (n == 1) return error.A;
        \\    if (n == 2) return error.B;
        \\}
        \\fn wrapper(n: u8) anyerror!void {
        \\    return run(n) catch |err| switch (err) {
        \\        error.A => {},
        \\        else => return err,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    wrapper(0) catch return 1;
        \\    wrapper(1) catch return 2;
        \\    wrapper(2) catch |err| return if (err == error.B) 42 else 3;
        \\    return 4;
        \\}
    , "start", 42);
}

test "recursive try preserves a record result and distinct inferred errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: usize, m: usize };
        \\fn walk(n: u8) !Item {
        \\    if (n >= 3) return try walk(n - 3);
        \\    if (n == 1) return error.Z;
        \\    if (n == 2) return error.A;
        \\    return .{ .n = 20, .m = 1 };
        \\}
        \\fn read(n: u8) u8 {
        \\    const found = walk(n) catch |e| return if (e == error.Z) 1 else 2;
        \\    return @intCast(found.n + found.m);
        \\}
        \\export fn start() u8 { return read(6) + read(7) + 10 * read(8); }
    , "start", 42);
}

test "a recursive pointer catch can translate one error and rethrow another" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const Box = struct { item: *const Item };
        \\fn walk(p: *const Item, n: u8) anyerror!*const Item {
        \\    if (n == 0) return p;
        \\    if (n == 1) return error.Left;
        \\    if (n == 2) return error.Right;
        \\    const box = try step(p, n - 3);
        \\    return box.item;
        \\}
        \\fn step(p: *const Item, n: u8) anyerror!Box {
        \\    const item = walk(p, n) catch |e| {
        \\        if (e == error.Left) return error.Recovered;
        \\        return e;
        \\    };
        \\    return .{ .item = item };
        \\}
        \\fn read(p: *const Item, n: u8) u8 {
        \\    const item = walk(p, n) catch |e| return if (e == error.Recovered) 1 else if (e == error.Right) 2 else 3;
        \\    return item.n;
        \\}
        \\export fn start() u8 {
        \\    const p: Item = .{ .n = 22 };
        \\    return read(&p, 6) + read(&p, 7) + 10 * read(&p, 8);
        \\}
    , "start", 43);
}

test "recursive anyerror record frames carry the payload or the error identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { x: usize };
        \\fn walk(n: u8) anyerror!R {
        \\    if (n == 0) return .{ .x = 40 };
        \\    if (n == 1) return error.Bad;
        \\    if (n == 3) return error.Worse;
        \\    const r = try walk(n - 2);
        \\    return .{ .x = r.x + 1 };
        \\}
        \\fn run(n: u8) u8 {
        \\    const r = walk(n) catch |e| return if (e == error.Bad) 2 else if (e == error.Worse) 3 else 10;
        \\    return @intCast(r.x);
        \\}
        \\export fn start() u8 {
        \\    if (run(1) != 2 or run(7) != 3) return 1;
        \\    return run(4);
        \\}
    , "start", 42);
}

test "mutually recursive anyerror pointer frames keep both failures distinct" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn walk(p: *const Item, n: u8) anyerror!*const Item {
        \\    if (n == 0) return p;
        \\    if (n == 1) return error.Left;
        \\    return try step(p, n - 2);
        \\}
        \\fn step(p: *const Item, n: u8) anyerror!*const Item {
        \\    if (n == 0) return error.Right;
        \\    return walk(p, n - 1);
        \\}
        \\fn read(p: *const Item, n: u8) u8 {
        \\    const item = walk(p, n) catch |e| return if (e == error.Left) 1 else if (e == error.Right) 2 else 3;
        \\    return item.n;
        \\}
        \\export fn start() u8 {
        \\    const item: Item = .{ .n = 22 };
        \\    return read(&item, 3) + read(&item, 4) + 10 * read(&item, 5);
        \\}
    , "start", 43);
}

test "recursive try preserves a pointer result and distinct inferred errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn walk(p: *const Item, n: u8) !*const Item {
        \\    if (n >= 3) return try walk(p, n - 3);
        \\    if (n == 1) return error.Z;
        \\    if (n == 2) return error.A;
        \\    return p;
        \\}
        \\fn read(p: *const Item, n: u8) u8 {
        \\    const found = walk(p, n) catch |e| return if (e == error.Z) 1 else 2;
        \\    return found.n;
        \\}
        \\export fn start() u8 {
        \\    const item: Item = .{ .n = 21 };
        \\    return read(&item, 6) + read(&item, 7) + 10 * read(&item, 8);
        \\}
    , "start", 42);
}

test "recursive try propagates the base case status and error identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    for (0..6) |n| {
        var buf: [512]u8 = undefined;
        const source = try std.mem.printSentinel(&buf,
            \\fn walk(n: u8) !void {{
            \\    if (n >= 2) return try walk(n - 2);
            \\    if (n == 1) return error.Odd;
            \\}}
            \\export fn start() u8 {{
            \\    walk({d}) catch |e| return if (e == error.Odd) 1 else 2;
            \\    return 0;
            \\}}
        , .{n}, 0);
        try tests.checkSource(&s, source, "start", n % 2);
    }
}

test "catch skips only proven empty errors and follows inferred body edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const caller = "export fn start() u8 { check() catch @compileError(\"reachable\"); return read() catch @compileError(\"payload\"); }";
    const read = "fn read() error{}!u8 { return 42; }";
    try tests.checkSource(&s, caller ++ read ++ "fn check() !void {}", "start", 42);
    inline for (.{ "!void { return error.Bad; }", "error{Bad}!void {}", "anyerror!void {}" }) |result| {
        try testing.expectError(error.ComptimeError, s.begin(caller ++ read ++ "fn check() " ++ result, "start"));
    }
    try tests.checkSource(&s, caller ++ read ++ "fn check() error{}!void {}", "start", 42);
    const capture = "export fn start() u8 { check() catch |e| { _ = e; @compileError(\"reachable\"); }; return 42; }";
    try tests.checkSource(&s, capture ++ "fn check() !void {}", "start", 42);
    try tests.checkSource(&s, capture ++ "fn check() error{}!void {}", "start", 42);
}

test "a generated method calls the selected nested type across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn start() u8 {
        \\    const S = struct {
        \\        const A = struct { pub fn get() error{}!usize { return 42; } };
        \\        const B = struct { pub fn get() error{Bad}!usize { return error.Bad; } };
        \\        fn Wrap(comptime T: type) type {
        \\            return struct {
        \\                fn read() !u8 { return @intCast(try T.get()); }
        \\            };
        \\        }
        \\    };
        \\    const Reader = S.Wrap(S.
    ;
    const suffix = "); return Reader.read() catch 17; }";
    try tests.checkSource(&s, prefix ++ "A" ++ suffix, "start", 42);
    try tests.checkSource(&s, prefix ++ "B" ++ suffix, "start", 17);
}

test "an empty union keeps all usize payload bits across comptime try" {
    var s = Session.init(gpa);
    defer s.deinit();
    const caller =
        \\const E = error{};
        \\fn read() !u8 {
        \\    const n = try comptime get(0x810000000000002a);
        \\    if (n != try get(0x810000000000002a)) return 1;
        \\    return @truncate(n);
        \\}
        \\export fn start() u8 { return read() catch 2; }
    ;
    try tests.checkSource(&s, caller ++ "fn get(n: usize) E!usize { return n; }", "start", 42);
    try tests.checkSource(&s, caller ++ "fn get(n: usize) E!usize { return n + 1; }", "start", 43);
}

test "generic singleton error parameter has one possible integer code" {
    var s = Session.init(gpa);
    defer s.deinit();
    const check =
        \\fn check(e: error{A}, comptime code: u32) void {
        \\    if (@intFromError(e) != code) @compileError("wrong");
        \\}
    ;
    try tests.checkSource(&s, check ++ "export fn start() u8 { check(error.A, @intFromError(error.A)); return 42; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(check ++ "export fn start() u8 { check(error.B, @intFromError(error.A)); return 42; }", "start"));
}

test "discarded arms evaluate only the taken exits in source order" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { _ = while (true) break error.Bad else {}; return 0; }", "start"));
    try s.begin(
        \\fn mark(p: *u8, x: u8) u8 { p.* = p.* * 2 + x; return p.*; }
        \\fn maybe(ok: bool) ?u8 { if (ok) return 3; return null; }
        \\fn fail(ok: bool) error{Bad}!u8 { if (ok) return 5; return error.Bad; }
        \\fn probe(ok: bool) u8 {
        \\    var x: u8 = 1;
        \\    _ = maybe(ok) orelse mark(&x, 1);
        \\    _ = fail(ok) catch mark(&x, 0);
        \\    _ = switch (ok) { true => mark(&x, 1), false => {} };
        \\    _ = blk: {
        \\        if (maybe(ok)) |v| break :blk mark(&x, v);
        \\        break :blk mark(&x, 0);
        \\    };
        \\    _ = while (maybe(ok)) |v| break mark(&x, v) else mark(&x, 0);
        \\    _ = for ("abc") |_| break mark(&x, 1) else mark(&x, 0);
        \\    return x;
        \\}
        \\export fn start() u8 { return probe(true); }
    , "start");
    var frames: [4]ir.Frame = undefined;
    var scratch: [512]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "root.zig:probe", &mem);
    // Success: 1, 3, 9, 21, 43. Failure: 1, 3, 6, 12, 24, 49.
    try testing.expectEqual(43, try graph.execute(&.{1}, &frames, &scratch, .{ .blocks = 64 }, &mem));
    mem.reset();
    try testing.expectEqual(49, try graph.execute(&.{0}, &frames, &scratch, .{ .blocks = 64 }, &mem));
}

test "noreturn success removes only the success edge and preserves both failures" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\{ if (x) return error.Z; return error.A; }
        \\fn forward(x: bool) anyerror {
        \\    try fail(x);
        \\    @compileError("continued after try");
        \\}
        \\fn recover() anyerror {
        \\    fail(false) catch return error.Other;
        \\    @compileError("continued after catch");
        \\}
        \\export fn start() u8 {
        \\    if (fail(true)) { @compileError("success"); } else |err| {
        \\        if (err != error.Z) return 1;
        \\    }
        \\    if (forward(true) != error.Z or forward(false) != error.A) return 2;
        \\    if (recover() != error.Other) return 3;
        \\    return 42;
        \\}
    ;
    const explicit = "fn fail(x: bool) error{Z,A}!";
    try tests.checkSource(&s, explicit ++ "noreturn" ++ body, "start", 42);
    try testing.expectError(error.ComptimeError, s.begin(explicit ++ "void" ++ body, "start"));
    try tests.checkSource(&s, "fn fail(x: bool) !noreturn" ++ body, "start", 42);
}

test "stored optional payloads distinguish failure, null and present zero across assignments" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u8) { A = 0, B = 42 };
        \\fn pick(n: u8) error{B}!?E {
        \\    var x: error{B}!?E = error.B;
        \\    if (n == 0) return x;
        \\    x = null;
        \\    if (n == 1) return x;
        \\    x = .A;
        \\    return x;
        \\}
        \\fn read(n: u8) u8 {
        \\    var x: error{B}!?E = undefined;
        \\    x = pick(n);
        \\    const old = x catch return 3;
        \\    x = .B;
        \\    if (old == null) return 7;
        \\    if (old.? != E.A) return 99;
        \\    const latest = x catch return 98;
        \\    return @backingInt(latest.?);
        \\}
        \\export fn start() u8 { return read(0) + read(1) + read(2); }
    , "start", 52);
}

test "stored records forward only present fields and preserve nominal identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const R = struct { a: u8, b: u32 };
        \\const Other = struct { a: u8, b: u32 };
        \\fn make(n: u8) error{No}!?R {
        \\    var r: error{No}!?R = error.No;
        \\    if (n == 0) return r;
        \\    r = null;
        \\    if (n == 1) return r;
        \\    r = .{ .a = n, .b = 19 };
        \\    return r;
        \\}
        \\export fn start() u8 { return read(0) + read(1) + read(31); }
        \\fn read(n: u8) u8 {
    ;
    try tests.checkSource(&s, source ++
        \\    var r: error{No}!?R = undefined;
        \\    r = make(n);
        \\    const old = r catch return 4;
        \\    r = .{ .a = 99, .b = 8 };
        \\    if (old == null) return 7;
        \\    return old.?.a;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "var r: error{No}!?Other = undefined; r = make(n); return (r catch return 0).?.a; }", "start"));
    try testing.expectError(error.Uninitialized, s.begin(source ++ "var r: error{No}!?R = make(n); r = undefined; const old = r catch return 4; return old.?.a; }", "start"));
}

test "error record locals initialize once and preserve earlier payloads across stores" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct {
        \\    a: u8,
        \\    fn read(n: *u8) !u8 {
        \\        var r: anyerror!@This() = error.No;
        \\        r = .{ .a = next(n) };
        \\        const first = try r;
        \\        r = @This(){ .a = next(n) };
        \\        return first.a * 10 + (try r).a;
        \\    }
        \\};
        \\fn next(n: *u8) u8 { n.* += 1; return n.*; }
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    const v = R.read(&n) catch return 99;
        \\    return v + n;
        \\}
    , "start", 14);
}

test "error record locals preserve live pointers across assignment and forwarding" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { p: *anyopaque };
        \\inline fn wrap(p: *u8) error{Bad}!R {
        \\    const value = R{ .p = p };
        \\    var result: error{Bad}!R = error.Bad;
        \\    result = value;
        \\    return result;
        \\}
        \\fn read() error{Bad}!u8 {
        \\    var x: u8 = 12;
        \\    var y: u8 = 3;
        \\    var r: error{Bad}!R = error.Bad;
        \\    const value = R{ .p = &x };
        \\    r = value;
        \\    const first = try r;
        \\    r = wrap(&y);
        \\    const a: *u8 = @ptrCast(first.p);
        \\    const b: *u8 = @ptrCast((try r).p);
        \\    a.* += 1;
        \\    b.* += 2;
        \\    return x + 10 * y;
        \\}
        \\export fn start() u8 { return read() catch 99; }
    , "start", 63);
}

test "error record locals distinguish outer failure, null and nested success" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct {
        \\    a: u8,
        \\    fn make(x: u8) anyerror!?anyerror!@This() {
        \\        if (x == 0) return error.No;
        \\        if (x == 1) return null;
        \\        if (x == 2) return @This(){ .a = 7 };
        \\        return .{ .a = x };
        \\    }
        \\};
        \\fn bytes() ?anyerror![2]u8 { return .{ 3, 5 }; }
        \\fn read(x: u8) !u8 {
        \\    const r = try (try R.make(x)).?;
        \\    const b = try bytes().?;
        \\    return r.a + b[1];
        \\}
        \\export fn start() u8 {
        \\    const absent = R.make(1) catch return 99;
        \\    if (absent != null) return 98;
        \\    const a = read(0) catch 10;
        \\    const b = read(2) catch return 97;
        \\    const c = read(15) catch return 96;
        \\    return a + b + c;
        \\}
    , "start", 42);
}

test "error record locals unwrap the optional only after success" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { a: u8 };
        \\fn make(x: u8) error{No}!?R {
        \\    if (x == 0) return error.No;
        \\    if (x == 1) return null;
        \\    return .{ .a = x };
        \\}
        \\fn read(x: u8) u8 {
        \\    const r = make(x) catch return 10;
        \\    if (r == null) return 12;
        \\    return r.?.a;
        \\}
        \\export fn start() u8 { return read(0) + read(1) + read(20); }
    , "start", 42);
}

test "error record locals project wrapped aggregates from literals in source order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn next(n: *u8) u8 { n.* += 1; return n.*; }
        \\export fn start() u8 {
        \\    const U = union(enum) { a: u8 };
        \\    const R = struct { a: u8 };
        \\    const Opt = struct { value: ?U, other: ?R };
        \\    const Err = struct { value: anyerror!R };
        \\    var n: u8 = 0;
        \\    const a = (Opt{ .other = .{ .a = next(&n) }, .value = .{ .a = next(&n) } }).value.?.a;
        \\    const b = ((Err{ .value = .{ .a = next(&n) } }).value catch unreachable).a;
        \\    return a * 10 + b + n;
        \\}
    , "start", 26);
}

test "error record locals propagate reassigned errors without reading the payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { a: u8 };
        \\fn read(fail: bool) !u8 {
        \\    var r: anyerror!R = .{ .a = 37 };
        \\    if (fail) r = error.No;
        \\    return (try r).a;
        \\}
        \\export fn start() u8 {
        \\    const a = read(true) catch 5;
        \\    const b = read(false) catch return 99;
        \\    return a + b;
        \\}
    , "start", 42);
    const prefix = "const R = struct { a: u8 }; const S = struct { a: u8 }; export fn start() u8 { var r: anyerror!R = error.No; r = ";
    const suffix = "; return (r catch return 0).a; }";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "S{ .a = 1 }" ++ suffix, "start"));
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ ".{ .a = 256 }" ++ suffix, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "null" ++ suffix, "start"));
}

test "a file error union alias preserves enum identity and propagated errors across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = enum(u8) { a = 5, b = 31 };
        \\const Other = enum(u8) { a = 5, b = 31 };
        \\fn pick(fail: bool) R {
        \\    if (fail) return error.Lost;
        \\    return E.b;
        \\}
        \\fn forward(fail: bool) error{Oops, Lost}!E { return try pick(fail); }
        \\export fn start() u8 {
        \\    const x = forward(false) catch return 1;
        \\    _ = forward(true) catch |err| return if (err == error.Lost) @backingInt(x) else 2;
        \\    return 3;
        \\}
    ;
    try tests.checkSource(&s, source ++ "const R = error{Oops, Lost}!E;", "start", 31);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "const R = error{Oops, Lost}!Other;", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "const R = error{Oops}!E;", "start"));
    try tests.checkSource(&s, source ++ "const R = error{Lost, Oops}!E;", "start", 31);
}

test "an enum literal selects the error union payload even when the error has the same name" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = enum(u8) { A = 9, B = 42 };
        \\fn pick(fail: bool) error{B}!E {
        \\    if (fail) return error.B;
        \\    return .B;
        \\}
        \\fn check() !u8 {
        \\    var x: error{B}!E = undefined;
        \\    x = .B;
        \\    if ((try x) != E.B) return 1;
        \\    const y: error{B}!E = .A;
        \\    if ((try y) != E.A) return 2;
        \\    if ((try @as(error{B}!E, .B)) != E.B) return 3;
        \\    x = y;
        \\    var z: error{A,B}!E = undefined;
        \\    z = x;
        \\    x = error.B;
        \\    if ((try z) != E.A) return 6;
        \\    z = x;
        \\    if (z != error.B) return 7;
        \\    var open: anyerror!E = error.A;
        \\    open = .B;
        \\    if ((try open) != E.B) return 8;
        \\    return @backingInt(try pick(false));
        \\}
        \\export fn start() u8 {
        \\    _ = pick(true) catch return check() catch 4;
        \\    return 5;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "error names cannot supply missing enum tags or erase payload identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = enum(u8) { A = 9, B = 42 };
        \\const Other = enum(u8) { A = 9, B = 42 };
        \\export fn start() u8 { const x = pick() catch return 0; return @backingInt(x); }
        \\fn pick() error{Missing}!E {
    ;
    try testing.expectError(error.MissingMember, s.begin(source ++ "return .Missing; }", "start"));
    try testing.expectError(error.MissingMember, s.begin(source ++ "var x: error{Missing}!E = undefined; x = .Missing; return x; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "return @as(error{Missing}!Other, .B); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "var x: error{Missing}!E = undefined; x = @as(Other, .B); return x; }", "start"));
    try tests.checkSource(&s, source ++ "var x: error{Missing}!E = undefined; x = .B; return x; }", "start", 42);
}

test "returning a stored error union copies an indirect enum only on success" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = enum(u64) { A, B = 0xf00000000000002a };
        \\fn pick(fail: bool) error{B}!E {
        \\    var x: error{B}!E = undefined;
        \\    if (fail) { x = error.B; return x; }
        \\    x = .B;
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    const x = pick(false) catch return 1;
        \\    if (x != E.B) return 2;
        \\    _ = pick(true) catch return 42;
        \\    return 3;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "computed error identities follow captured string edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\    const S = struct {
        \\        fn read(fail: bool) !u8 {
        \\            if (fail) return @field(anyerror, name);
        \\            return 9;
        \\        }
        \\    };
        \\    return S.read(b) catch |err| return @errorName(err)[8];
        \\}
        \\export fn start() u8 { return probe(true) + probe(false); }
    ;
    inline for (.{ "New name!", "New name!", "New name?" }) |name| {
        try tests.checkSource(&s, "fn probe(b: bool) u8 { const name = \"" ++ name ++ "\";" ++ body, "start", name[8] + 9);
    }
}

test "error name views follow relocated identities and keep the terminator outside the length" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn give() anyerror { return error.Longer; }
        \\fn view(e: anyerror) [:0]const u8 { return @errorName(e); }
        \\fn initial(e: error{Longer,X}) u8 { return @errorName(e)[0]; }
        \\export fn start() u8 {
        \\    const a = view(give());
        \\    if (a.len != 6 or a[5] != 'r' or a[a.len] != 0) return 1;
        \\    if (initial(error.X) != 'X' or initial(error.Longer) != 'L') return 2;
        \\    const b = @errorName(error.X);
        \\    if (b.len != 1 or b[1] != 0) return 3;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, "const E = error{X,Longer};" ++ body, "start", 42);
    try tests.checkSource(&s, "const E = error{Other,Longer,X};" ++ body, "start", 42);
    try testing.expectEqual(4, s.committed.?.reused);
    try testing.expectError(error.TypeMismatch, s.begin("fn bad() []u8 { return @errorName(error.X); } export fn start() u8 { return bad()[0]; }", "start"));
}

test "integer error codes follow names across private calls and membership edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn encode(x: error{Z,A}) u16 { return @intFromError(x); }
        \\fn check(x: anyerror, y: error{A,Z}) u8 {
        \\    const code = @intFromError(x);
        \\    if (@TypeOf(code) != u16 or code == 0) return 1;
        \\    if (code != encode(error.Z) or code != @intFromError(y)) return 2;
        \\    if (code == @intFromError(error.A)) return 3;
        \\    if (@intFromError(anyerror.Only) == @intFromError(@field(anyerror, "Other"))) return 7;
        \\    const decoded = @errorFromInt(code);
        \\    if (@TypeOf(decoded) != anyerror or decoded != error.Z) return 4;
        \\    const narrowed: Dest = @errorCast(decoded);
        \\    if (narrowed != error.Z) return 5;
        \\    return 42;
        \\}
        \\export fn start() u8 { if (check(error.Z, error.Z) != 42) return 6; return comptime check(error.Z, error.Z); }
    ;
    const good = "const Dest = error{B,Z};" ++ body;
    try tests.checkSource(&s, good, "start", 42);
    try testing.expectError(error.ReachedUnreachable, s.begin("const Dest = error{B,A};" ++ body, "start"));
    try tests.checkSource(&s, good, "start", 42);
    if (tests.native) {
        const image = try s.compile(good, "start");
        defer gpa.free(image);
        try tests.execute(image, .{ .exited = 42 });
    }
}

test "edits recheck folded error integers and reuse both runtime conversions" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn encode(x: anyerror) u16 { return @intFromError(x); }
        \\fn decode(n: u16) bool { return @errorFromInt(n) == error.Z; }
        \\export fn start() u8 {
        \\    const folded = comptime encode(error.Z);
        \\    const runtime = encode(error.Z);
        \\    if (folded != runtime or !decode(runtime)) return 1;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, "const E = error{Z};" ++ body, "start", 42);
    try tests.checkSource(&s, "const E = error{B,Z};" ++ body, "start", 42);
    try testing.expectEqual(2, s.committed.?.reused);
    try tests.checkSource(&s, "const E = error{Z,B};" ++ body, "start", 42);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "callback relocations follow edits before and after a lazy import" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\fn early() error{First}!void { return error.First; }
        \\fn use(f: *const fn() error{Absent,First}!void) u8 {
        \\    f() catch |e| { if (e == error.First) return 2; return 1; };
        \\    return 0;
        \\}
        \\fn late() u8 { return @import("std").run(); }
        \\export fn start() u8 { return use(early) + late(); }
    ;
    const lib =
        \\fn fail() error{Later}!u8 { return error.Later; }
        \\fn invoke(f: *const fn() E!u8) u8 {
        \\    return f() catch |e| { if (e == error.Later) return 40; return 9; };
        \\}
        \\pub fn run() u8 { return invoke(fail); }
    ;
    inline for (.{ "", "const Pad = error{Extra};", "const Pad = error{Extra};", "" }, .{
        "Later,Before", "Later,Before", "Before,Later", "Another,Before,Later",
    }) |prefix, members| {
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = prefix ++ root },
            .{ .path = "std:std.zig", .bytes = "const E = error{" ++ members ++ "};" ++ lib },
        };
        try tests.checkFiles(&s, &files, "start", 42);
    }
}

test "runtime error decoders accept names from later lazy imports" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\fn decode(n: u16) bool { return @errorFromInt(n) != error.First; }
        \\fn late() u16 { return @import("std").code(); }
        \\export fn start() u8 {
        \\    if (decode(@intFromError(error.First))) return 1;
        \\    return if (decode(late())) 42 else 2;
        \\}
    };
    for ([_][:0]const u8{
        "pub fn code() u16 { return @intFromError(error.Later); }",
        "pub fn code() u16 { return @intFromError(error.Other); }",
    }) |source| {
        try tests.checkFiles(&s, &.{ root, .{ .path = "std:std.zig", .bytes = source } }, "start", 42);
    }
}

test "errorFromInt sees only errors introduced before the conversion" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const E = error{A,B}; comptime { ";
    const tail = "var x: u16 = 2; var y = @errorFromInt(x); _ = .{&x,&y}; } export fn start() u8 { return 42; }";
    try tests.checkSource(&s, head ++ "_ = E; " ++ tail, "start", 42);
    try testing.expectError(error.ReachedUnreachable, s.begin(head ++ tail, "start"));
    try testing.expectEqualStrings("integer value '2' represents no error", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(std.mem.find(u8, head ++ tail, "(x)").? + 2, s.diagnostic.?.location.column);
    try testing.expectError(error.ReachedUnreachable, s.begin(head ++ "_ = @intFromError(error.A); _ = @intFromError(error.A); " ++ tail, "start"));
    try testing.expectEqualStrings("integer value '2' represents no error", s.diagnostic.?.reason.lowering);
}

test "errorFromInt rejects zero and unassigned codes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const check = "fn check(n: u16) u8 { return @intFromBool(@errorFromInt(n) == error.A); }";
    inline for (.{ "0", "65535" }) |n| {
        const source = check ++ "export fn start() u8 { return check(" ++ n ++ "); }";
        try tests.checkSource(&s, source, "start", error.ReachedUnreachable);
        if (tests.native) {
            const image = try s.compile(source, "start");
            defer gpa.free(image);
            try tests.execute(image, .{ .signal = .ILL });
        }
        try testing.expectError(error.ReachedUnreachable, s.begin(check ++ "export fn start() u8 { return comptime check(" ++ n ++ "); }", "start"));
        try testing.expectError(error.ReachedUnreachable, s.begin("export fn start() u8 { return @intFromBool(@errorFromInt(" ++ n ++ ") == error.A); }", "start"));
    }
}

test "moving the optional inside the error union preserves null, zero and error identity across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn choose(n: u8) ?E!u32 {
        \\    if (n == 0) return null;
        \\    if (n == 1) return error.Z;
        \\    return n - 2;
        \\}
        \\fn read(n: u8) error{ Bad, Extra, Z }!?u32 {
        \\    const x = choose(n);
        \\    if (x == null) return null;
        \\    const v = try x.?;
        \\    return v;
        \\}
        \\fn identity(e: anyerror) anyerror { return e; }
        \\fn check(n: u8) u8 {
        \\    const value = read(n) catch |err| return if (identity(err) == error.Z) 17 else 9;
        \\    if (value == null) return 31;
        \\    return @intCast(value.? + 42);
        \\}
        \\export fn start() u8 { return check(
    ;
    const set = "const E = error{ Z, Bad };";
    inline for (.{ "0", "1", "2", "5", "1" }, .{ 31, 17, 42, 45, 17 }, 0..) |arg, expected, i| {
        const files = &[_]Session.Source{.{ .path = "root.zig", .bytes = set ++ source ++ arg ++ "); }" }};
        const image = try s.compileFiles(files, "start");
        defer gpa.free(image);
        try tests.checkImage(files, "start", expected, image);
        if (i != 0) try testing.expectEqual(4, s.committed.?.reused);
        if (tests.native) try tests.execute(image, .{ .exited = expected });
    }
    // Removing Bad changes Z's private status without changing the producer body.
    try tests.checkSource(&s, "const E = error{ Z };" ++ source ++ "1); }", "start", 17);
    try testing.expectEqual(3, s.committed.?.reused);
    try testing.expectError(error.TypeMismatch, s.compile("const E = error{ Bad };" ++ source ++ "1); }", "start"));
    try tests.checkSource(&s, set ++ source ++ "1); }", "start", 17);
}

test "a generic error payload preserves null, present and error states" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(T: type, value: T, fail: bool) error{Bad}!T {
        \\    if (fail) return error.Bad;
        \\    return value;
        \\}
        \\export fn start() u8 {
        \\    const none = read(?u32, null, false) catch return 1;
        \\    if (none != null) return 2;
        \\    const some = read(?u32, 0x10002, false) catch return 3;
        \\    if (some.? != 0x10002) return 4;
        \\    _ = read(?u32, 0, true) catch return 42;
        \\    return 5;
        \\}
    , "start", 42);
}

test "generic fallible results preserve zero-bit enum fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(T: type) error{Bad}!T { return .{ .tag = .only }; }
        \\fn copy(T: type) error{Bad}!T {
        \\    var value: T = undefined;
        \\    value.tag = .only;
        \\    return value;
        \\}
        \\export fn start() u32 {
        \\    const R = struct { tag: enum { only } };
        \\    const v = make(R) catch return 1;
        \\    if (v.tag != .only) return 2;
        \\    const w = copy(R) catch return 3;
        \\    if (w.tag != .only) return 4;
        \\    return 42 + @sizeOf(R);
        \\}
    , "start", 42);
}

test "generic output pointers borrow inline record storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Options = struct { ctx: *anyopaque, bytes: []u8 };
        \\fn fill(T: type, value: *T) error{Bad}!void { value.x = 17; }
        \\fn make(T: type, options: Options) error{Bad}!T {
        \\    var out: T = undefined;
        \\    try fill(T, &out);
    ;
    const tail =
        \\    out.x += options.bytes[0];
        \\    return out;
        \\}
        \\export fn start() u32 {
        \\    const Pair = struct { x: u32, comptime y: u32 = 25 };
        \\    var ctx = struct { a: u32 }{ .a = 7 };
        \\    var bytes = [_]u8{25};
        \\    const v = make(Pair, .{ .ctx = &ctx, .bytes = &bytes }) catch return 1;
        \\    return v.x;
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try tests.checkSource(&s, "var saved: []u8 = undefined;" ++ head ++ "saved = options.bytes;" ++ tail, "start", 42);
}

test "generic output pointers borrow optional slice descriptors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Options = struct { ctx: *anyopaque, xs: []u8 };
        \\fn trim(value: anytype, xs: []const u8) error{Bad}!void { value.* = xs[1..]; }
        \\fn set(value: anytype, xs: []u8) error{Bad}!void {
        \\    var temp: []const u8 = undefined;
        \\    try trim(&temp, xs);
        \\    value.* = temp;
        \\    try trim(&value.*.?, temp);
        \\}
        \\fn fill(T: type, value: *T, xs: []u8) error{Bad}!void { try set(value, xs); }
        \\fn make(T: type, opt: Options) error{Bad}!T {
        \\    var out: T = undefined;
        \\    try fill(T, &out, opt.xs);
        \\    return out;
        \\}
        \\export fn start() u8 {
        \\    var xs = [_]u8{9, 17, 42};
        \\    var ctx = struct { a: u32 }{ .a = 7 };
        \\    const v = make(?[]const u8, .{ .ctx = &ctx, .xs = &xs }) catch return 1;
        \\    return v.?[0];
        \\}
    , "start", 42);
}

test "generic output pointers borrow optional storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn set(value: anytype) error{Bad}!void { value.* = 42; }
        \\fn fill(T: type, value: *T) error{Bad}!void { try set(value); }
        \\fn make(T: type) error{Bad}!T {
        \\    var out: T = undefined;
        \\    try fill(T, &out);
        \\    return out;
        \\}
        \\export fn start() u32 {
        \\    const v = make(?u32) catch return 1;
        \\    return v orelse 2;
        \\}
    , "start", 42);
}

test "generic fallible results preserve inline record fields and pointer borrows" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(T: type, fail: bool) error{Bad}!T {
        \\    if (fail) return error.Bad;
        \\    var out: T = undefined;
        \\    out.x = 17;
        \\    return out;
        \\}
        \\fn get(T: type, x: *u32) error{Bad}!T { return x; }
        \\export fn start() u32 {
        \\    const Pair = struct { x: u32, comptime y: u32 = 25 };
        \\    const v = make(Pair, false) catch return 1;
        \\    var x: u32 = v.x;
        \\    const ptr = get(*u32, &x) catch return 2;
        \\    ptr.* += v.y;
        \\    _ = make(Pair, true) catch return x;
        \\    return 3;
        \\}
    , "start", 42);
}

test "generic fallible results distinguish optional slice storage from failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(T: type, xs: []u8, mode: u8) error{Bad}!T {
        \\    if (mode == 0) return error.Bad;
        \\    if (mode == 1) return null;
        \\    var out: T = undefined;
        \\    out = xs[1..];
        \\    return out;
        \\}
        \\export fn start() u8 {
        \\    var xs = [_]u8{9, 17};
        \\    const opt = get(?[]u8, &xs, 2) catch return 1;
        \\    opt.?[0] += 25;
        \\    const none = get(?[]u8, &xs, 1) catch return 2;
        \\    if (none != null) return 3;
        \\    _ = get(?[]u8, &xs, 0) catch return xs[1];
        \\    return 4;
        \\}
    , "start", 42);
}

test "fallible named tuple results specialize the captured element type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Pair(comptime T: type) type { return struct { T, u16 }; }
        \\const Reader = struct {
        \\    count: u16,
        \\    fn make(comptime T: type, value: anytype, n: u16) Pair(T) {
        \\        return .{ @as(T, @intCast(value)), n };
        \\    }
        \\    fn read(self: *Reader, comptime T: type, n: u16) !Pair(T) {
        \\        if (n == 0) return error.Empty;
        \\        return make(T, n, self.count);
        \\    }
        \\};
        \\fn check(r: *Reader) !u8 {
        \\    const a, const b = try r.read(u5, 19);
        \\    const c, const d = try r.read(u32, 513);
        \\    if (a != 19 or b != 301 or c != 513 or d != 301) return 1;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    var r = Reader{ .count = 301 };
        \\    _ = r.read(u5, 0) catch |err| {
        \\        if (err != error.Empty) return 2;
        \\        return check(&r) catch return 3;
        \\    };
        \\    return 4;
        \\}
    , "start", 42);
}

test "for expression breaks with an index or returns an error from else" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn find(target: usize) error{Missing}!usize {
        \\    const count = for (0..5) |i| {
        \\        if (i == target) break i + 1;
        \\    } else {
        \\        @branchHint(.cold);
        \\        return error.Missing;
        \\    };
        \\    return count;
        \\}
        \\export fn start() usize {
        \\    const a = find(3) catch return 1;
        \\    _ = find(5) catch return a + 38;
        \\    return 2;
        \\}
    , "start", 42);
}

test "fallible tuple field type calls a comptime enum method" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { small, large,
        \\    fn Type(k: @This()) type { return switch (k) { .small => u8, .large => u32 }; }
        \\};
        \\fn read(comptime kind: Kind, n: u8) error{Bad}!struct { kind.Type(), usize } {
        \\    return .{ n, 5 };
        \\}
        \\export fn start() usize {
        \\    const a, const b = read(.small, 7) catch return 1;
        \\    const c, const d = read(.large, 25) catch return 2;
        \\    return a + b + c + d;
        \\}
    , "start", 42);
}

test "generic fallible results use the bound tuple layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(T: type, fail: bool) error{Bad}!T {
        \\    if (fail) return error.Bad;
        \\    var value: T = undefined;
        \\    value = .{ 7, 35 };
        \\    return value;
        \\}
        \\export fn start() u32 {
        \\    const T = struct { u8, u32 };
        \\    const a = make(T, false) catch return 1;
        \\    const b = make(struct { u32, u8 }, false) catch return 2;
        \\    if (b[0] != 7 or b[1] != 35) return 3;
        \\    _ = make(T, true) catch return a[0] + a[1];
        \\    return 4;
        \\}
    , "start", 42);
}

test "a fallible pointer to an inferred tuple retains the argument layout" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = struct { value: u32 };
        \\fn slot(comptime T: type, mem: ?*anyopaque) error{Empty}!*T {
        \\    return @ptrCast(@alignCast(mem orelse return error.Empty));
        \\}
        \\fn valid(ptr: anytype) bool {
        \\    const info = @typeInfo(@TypeOf(ptr)).pointer;
        \\    return info.size == .one and !info.attrs.@"const" and @sizeOf(info.child) == 8 and @alignOf(info.child) == 8;
        \\}
        \\fn run(args: anytype) u8 {
        \\    const Args = @TypeOf(args);
        \\    var out: Args = undefined;
        \\    const ptr = slot(Args, &out) catch return 1;
        \\    if (!valid(ptr)) return 3;
        \\    ptr.* = args;
        \\    ptr[0].value += ptr[1];
        \\    _ = slot(Args, null) catch return @intCast(out[0].value);
        \\    return 2;
        \\}
        \\export fn start() u8 {
        \\    var state: State = .{ .value = 35 };
        \\    return run(.{ &state, @as(u8, 7) });
        \\}
    , "start", 42);
}

test "fallible tuple results preserve and check reflected comptime defaults" {
    var s = Session.init(gpa);
    defer s.deinit();
    const make =
        \\fn fill(out: anytype, x: u8) void {
        \\    const info = @typeInfo(@TypeOf(out.*)).@"struct";
        \\    out[0] = x;
        \\    if (info.field_attrs[1].defaultValue(info.field_types[1])) |default| {
        \\        @field(out.*, info.field_names[1]) = default;
        \\    }
        \\}
        \\fn make(T: type, x: u8) error{Bad}!T {
        \\    var value: T = undefined;
        \\    fill(&value, x);
        \\    return value;
        \\}
    ;
    try tests.checkSource(&s, make ++
        \\export fn start() u8 {
        \\    const a = make(struct { u8, comptime u8 = 7 }, 20) catch return 1;
        \\    const b = make(struct { u8, comptime u8 = 15 }, a[0]) catch return 2;
        \\    if (!@typeInfo(@TypeOf(b)).@"struct".field_attrs[1].@"comptime") return 3;
        \\    return a[1] + b[0] + b[1];
        \\}
    , "start", 42);
    try testing.expectError(error.NarrowingReturn, s.compile(make ++
        \\export fn start() u8 {
        \\    const a = make(struct { u4, comptime u8 = 7 }, 20) catch return 1;
        \\    return a[1];
        \\}
    , "start"));
    try testing.expectError(error.TypeMismatch, s.compile(
        \\fn set(out: anytype) void { @field(out.*, "1") = 8; }
        \\export fn start() u8 {
        \\    var a: struct { u8, comptime u8 = 7 } = undefined;
        \\    set(&a);
        \\    return a[1];
        \\}
    , "start"));
}

test "comptime selection in the second runtime arm leaves only the first arm live" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "", "inline " }) |prefix| {
        try tests.checkSource(&s, prefix ++
            \\fn choose(x: u8, comptime stop: bool) error{Bad}!u8 {
            \\    var y: u8 = 1;
            \\    if (x > 5) {
            \\        y = x + 7;
            \\    } else {
            \\        if (stop) return error.Bad;
            \\    }
            \\    return y;
            \\}
            \\fn call(x: u8) u8 { return choose(x, true) catch 3; }
            \\export fn start() u8 { return call(32) + call(4); }
        , "start", 42);
    }
}

test "a local result record captures the inline iteration's slice type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn set(out: anytype) void { out.* = "A"; }
        \\fn make(T: type) error{Bad}!T {
        \\    var r: T = undefined;
        \\    set(&@field(r, "text"));
        \\    return r;
        \\}
        \\export fn start() u8 {
        \\    inline for (.{ []const u8, [:0]const u8 }, 0..) |String, i| {
        \\        const R = struct { text: String };
        \\        const r = make(R) catch return 1;
        \\        if (@TypeOf(r.text) != String) return 2 + i;
        \\        if (r.text[0] != 'A') return 4;
        \\    }
        \\    return 42;
        \\}
    , "start", 42);
}

test "fallible generic pointers retain the pointee across a second dereference" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var n: u8 = 11;
        \\var slots: [1]*u8 = undefined;
        \\fn fill(T: type, out: *T) void { out.* = &slots[0]; }
        \\fn read(T: type, fail: bool) error{Bad}!T {
        \\    if (fail) return error.Bad;
        \\    var out: T = undefined;
        \\    fill(T, &out);
        \\    return out;
        \\}
        \\export fn start() u8 {
        \\    slots[0] = &n;
        \\    const q = read(**u8, false) catch return 1;
        \\    q.*.* = 42;
        \\    _ = read(**u8, true) catch return n;
        \\    return 2;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\var slots: [1]*u16 = undefined;
        \\fn read(T: type) error{Bad}!T { return &slots[0]; }
        \\export fn start() u8 {
        \\    const q = read(**u8) catch return 1;
        \\    return q.*.*;
        \\}
    , "start"));
    gpa.free(try s.compile(
        \\fn read(T: type) error{Bad}!T {
        \\    var local: u8 = 7;
        \\    var out: T = undefined;
        \\    out = &local;
        \\    return out;
        \\}
        \\export fn start() u8 { return (read(*u8) catch return 1).*; }
    , "start"));
}

test "fallible generic optional pointers distinguish null from an error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var n: u8 = 1;
        \\fn get(T: type, mode: u8) error{Bad}!T {
        \\    if (mode == 0) return error.Bad;
        \\    if (mode == 1) return null;
        \\    return &n;
        \\}
        \\export fn start() u8 {
        \\    const some = get(?*u8, 2) catch return 2;
        \\    some.?.* = 42;
        \\    const none = get(?*u8, 1) catch return 3;
        \\    if (none != null) return 4;
        \\    _ = get(?*u8, 0) catch return n;
        \\    return 5;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const n: u8 = 42;
        \\fn get(T: type) error{Bad}!T { return &n; }
        \\export fn start() u8 {
        \\    const p = get(?*u8) catch return 1;
        \\    return p.?.*;
        \\}
    , "start"));
    gpa.free(try s.compile(
        \\fn get(T: type) error{Bad}!T {
        \\    var n: u8 = 42;
        \\    const alias = &n;
        \\    return alias;
        \\}
        \\export fn start() u8 {
        \\    const p = get(?*u8) catch return 1;
        \\    return p.?.*;
        \\}
    , "start"));
}

test "generic output slots preserve array length and pointee access" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\var bytes = [3]u8{ 1, 2, 42 };
        \\fn write(T: type, out: *T) void { out.* = &bytes; }
        \\fn get(T: type, U: type) error{Bad}!T {
        \\    var p: T = undefined;
        \\    write(U, &p);
        \\    return p;
        \\}
        \\export fn start() u8 {
        \\    const p = get(*const [3]u8,
    ;
    const tail = ") catch return 1; return p[2]; }";
    try tests.checkSource(&s, source ++ "*const [3]u8" ++ tail, "start", 42);
    inline for (.{ "*[3]u8", "*const [4]u8", "*const [3]u16" }) |other|
        try testing.expectError(error.TypeMismatch, s.begin(source ++ other ++ tail, "start"));
}

test "fallible pointer slots keep optionality on the declared layer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var n: u8 = 42;
        \\var slots: [1]*u8 = undefined;
        \\fn get(T: type, present: bool) error{Bad}!T {
        \\    if (!present) return null;
        \\    return &slots[0];
        \\}
        \\export fn start() u8 {
        \\    slots[0] = &n;
        \\    const none = get(?**u8, false) catch return 1;
        \\    if (none != null) return 2;
        \\    const some = get(?**u8, true) catch return 3;
        \\    return some.?.*.*;
        \\}
    , "start", 42);
    gpa.free(try s.compile(
        \\fn get(T: type) error{Bad}!T {
        \\    var n: ?u8 = 42;
        \\    const alias = &n;
        \\    return alias;
        \\}
        \\export fn start() u8 {
        \\    const p = get(*?u8) catch return 1;
        \\    return p.*.?;
        \\}
    , "start"));
}

test "generic pointer slots preserve each nested qualifier" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var n: u8 = 42;
        \\var slots: [1]*u8 = undefined;
        \\fn get(T: type) u8 {
        \\    const P = @typeInfo(T).pointer;
        \\    const Q = @typeInfo(P.child).pointer;
        \\    const R = @typeInfo(Q.child).pointer;
        \\    if (P.attrs.@"const" or !Q.attrs.@"const" or R.attrs.@"const") return 1;
        \\    var slot: P.child = undefined;
        \\    slot = &slots[0];
        \\    const p = slot.*;
        \\    return p.*;
        \\}
        \\export fn start() u8 { slots[0] = &n; return get(**const *u8); }
    , "start", 42);
    inline for (.{ "***u16", "**const *u8", "***const u8", "**?*u8", "***?u8" }) |other| {
        try testing.expectError(error.TypeMismatch, s.begin(
            \\fn take(T: type, out: *T) void { _ = out; }
            \\fn check(T: type) u8 {
            \\    var slot: T = undefined;
            \\    take(***u8, &slot);
            \\    return 0;
            \\}
        ++ "export fn start() u8 { return check(" ++ other ++ "); }", "start"));
    }
    gpa.free(try s.compile(
        \\fn leak(T: type) error{Bad}!T {
        \\    var slot: @typeInfo(T).pointer.child = undefined;
        \\    const alias = &slot;
        \\    return alias;
        \\}
        \\export fn start() u8 {
        \\    const p = leak(***u8) catch return 1;
        \\    return p.*.*.*;
        \\}
    , "start"));
}

test "fallible generic tables retain their slice elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(T: type, fail: bool) error{Bad}!T {
        \\    if (fail) return error.Bad;
        \\    var out: T = undefined;
        \\    fill(T, &out);
        \\    return out;
        \\}
        \\fn fill(T: type, out: *T) void {
        \\    out[0] = "abc";
        \\    out[1] = "*";
        \\}
        \\export fn start() u8 {
        \\    const a = read([2][]const u8, false) catch return 1;
        \\    if (a[0].len != 3 or a[1].len != 1) return 2;
        \\    _ = read([2][]const u8, true) catch return a[1][0];
        \\    return 3;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn fill(T: type, out: *T) void { out[0] = "abc"; }
        \\export fn start() u8 {
        \\    var a: [2][]u8 = undefined;
        \\    fill([2][]const u8, &a);
        \\    return a[0][0];
        \\}
    , "start"));
}

test "generic fallible forwarding preserves a local union and its errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { x, y, z };
        \\fn write(dest: anytype) void { dest.* = 42; }
        \\fn fill(out: anytype, comptime i: usize) void {
        \\    if (@TypeOf(out.*) == Kind) return;
        \\    const info = @typeInfo(@TypeOf(out.*)).@"union";
        \\    out.* = @unionInit(@TypeOf(out.*), info.field_names[i], undefined);
        \\    write(&@field(out.*, info.field_names[i]));
        \\}
        \\fn inner(T: type, out: *T) void { fill(out, 1); }
        \\fn init(T: type, out: *T) void { inner(T, out); }
        \\fn make(T: type, fail: bool) error{Bad}!T {
        \\    if (fail) return error.Bad;
        \\    var value: T = undefined;
        \\    init(T, &value);
        \\    return value;
        \\}
        \\fn read(T: type, fail: bool) error{Bad, Other}!T { return make(T, fail); }
        \\export fn start() u8 {
        \\    const U = union { y: bool, x: u8, z: void };
        \\    const v = read(U, false) catch return 1;
        \\    _ = read(U, true) catch |e| return if (e == error.Bad) v.x else 2;
        \\    return 3;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn make(T: type) error{Bad}!T { return .z; }
        \\export fn start() u8 {
        \\    const U = union { x: u8, z: void };
        \\    _ = make(U) catch return 1;
        \\    return 0;
        \\}
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn write(T: type, out: *T) void { out.* = .{ .x = 42 }; }
        \\fn read(T: type, out: *const T) void { write(T, out); }
        \\export fn start() u8 {
        \\    const U = union { x: u8, y: bool };
        \\    var v: U = .{ .x = 1 };
        \\    read(U, &v);
        \\    return v.x;
        \\}
    , "start"));
}

test "fallible vectors retain empty lane types and neighboring nonempty lanes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(T: type, fail: bool) error{Bad}!T {
        \\    if (fail) return error.Bad;
        \\    if (@typeInfo(T).vector.len == 0) return T{};
        \\    if (@typeInfo(T).vector.child == bool) return .{ true, false, true };
        \\    return .{ 5, 42, 9 };
        \\}
        \\export fn start() u8 {
        \\    const e = read(@Vector(0, bool), false) catch return 1;
        \\    if (@TypeOf(e) != @Vector(0, bool)) return 2;
        \\    const b = read(@Vector(3, bool), false) catch return 3;
        \\    if (!b[0] or b[1] or !b[2]) return 4;
        \\    const a = read(@Vector(3, u8), false) catch return 5;
        \\    _ = read(@Vector(0, u8), true) catch return a[1];
        \\    return 6;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn fill(T: type, out: *T) void { out.* = T{}; }
        \\export fn start() u8 {
        \\    var a: @Vector(0, u8) = undefined;
        \\    fill(@Vector(0, bool), &a);
        \\    return 0;
        \\}
    , "start"));
}

test "fallible vectors accept pointers to parameters" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn read(T: type, n: u8) error{Bad}!T {
        \\    if (n == 0) return error.Bad;
        \\    return T{
    ;
    const tail =
        \\ };
        \\}
        \\export fn start() u8 {
        \\    const v = read(@Vector(1, *const u8), 7) catch return 1;
        \\    return v[0].*;
        \\}
    ;
    try tests.checkSource(&s, head ++ "&42" ++ tail, "start", 42);
    gpa.free(try s.compile(head ++ "&n" ++ tail, "start"));
}

test "generic fallible results use the specialized slice, array and vector layouts" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(T: type, fail: bool) error{Bad}!T {
        \\    if (fail) return error.Bad;
        \\    return .{ 1, 2, 42 };
        \\}
        \\fn text(T: type) error{Bad}!T { return "abc"; }
        \\fn get(result: anytype) u8 {
        \\    if (result) |a| return a[2] else |err| return @intFromBool(err == error.Bad);
        \\}
        \\export fn start() u8 {
        \\    const bytes = text([]const u8) catch return 1;
        \\    if (bytes.len != 3 or bytes[1] != 'b') return 2;
        \\    const good = read([3]u8, false);
        \\    const bad = read([3]u8, true);
        \\    if (get(bad) != 1 or get(good) != 42) return 7;
        \\    const a = good catch return 3;
        \\    const terminated = read([3:17]u8, false) catch return 8;
        \\    if (terminated.len != 3 or terminated[3] != 17) return 9;
        \\    if (get(read([3:17]u8, true)) != 1) return 10;
        \\    const v = read(@Vector(3, u8), false) catch return 4;
        \\    if (a[1] != 2 or v[0] != 1) return 5;
        \\    _ = bad catch return v[2];
        \\    return 6;
        \\}
    , "start", 42);
}

test "try unwraps the optional before propagating the error" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = error{ Bad, Other };
        \\fn choose(n: u8) ?E!u32 {
        \\    if (n == 0) return null;
        \\    if (n == 1) return error.Other;
        \\    return @as(E!u32, n - 2);
        \\}
        \\fn read(n: u8) error{ Bad, Other, Extra }!u32 {
        \\    const x = try choose(n).?;
        \\    return x + 42;
        \\}
        \\export fn start() u8 {
        \\    const x = read(
    ;
    const tail = ") catch |err| return if (err == error.Other) 17 else 9; return @intCast(x); }";
    try tests.checkSource(&s, source ++ "5" ++ tail, "start", 45);
    try tests.checkSource(&s, source ++ "2" ++ tail, "start", 42);
    try tests.checkSource(&s, source ++ "1" ++ tail, "start", 17);
    try tests.checkSource(&s, source ++ "0" ++ tail, "start", error.ReachedUnreachable);
}

test "local methods return optional captured error sets" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const E = error{ Z, A };
        \\    const S = struct {
        \\        fn choose(n: u8) ?E {
        \\            if (n == 2) return E.A;
        \\            return if (n == 0) null else E.Z;
        \\        }
        \\    };
        \\    if (null != S.choose(0)) return 1;
        \\    if (error.Z != S.choose(1).?) return 2;
        \\    if (error.A != S.choose(2).?) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "optional error set peers with void in a generic argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = error{ Z, A };
        \\fn score(result: anytype) u8 {
        \\    if (@TypeOf(result) != E!void) return 0;
        \\    result catch |err| return if (err == error.Z) 10 else 30;
        \\    return 2;
        \\}
        \\fn read(err: ?E) u8 { return score(err orelse {}); }
        \\export fn start() u8 {
        \\    if (read(null) != 2) return 1;
        \\    if (read(error.Z) != 10) return 2;
        \\    if (read(error.A) != 30) return 3;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    if (tests.native) {
        const image = try s.compile(source, "start");
        defer gpa.free(image);
        try tests.execute(image, .{ .exited = 42 });
    }
}

test "optional error fields preserve null and names through anytype" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Failure = error{ Busy, Closed };
        \\const Item = struct { problem: ?Failure };
        \\fn classify(value: anytype) u8 {
        \\    const T = @TypeOf(value);
        \\    switch (@typeInfo(T)) { .optional => {}, else => return 19, }
        \\    if (value) |err| return if (err == error.Busy) 3 else 8;
        \\    return 1;
        \\}
        \\fn inspect(item: Item) u8 {
        \\    return classify(@field(item, "problem"));
        \\}
        \\export fn start() u8 {
        \\    return inspect(.{ .problem = error.Busy }) * 10 + inspect(.{ .problem = error.Closed }) + inspect(.{ .problem = null });
        \\}
    , "start", 39);
}

test "optional errors preserve null and names across private calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = error{ Z, A };
        \\fn choose(n: bool) ?E { return if (n) null else E.Z; }
        \\fn widen(x: ?E) ?error{ A, B, Z } { return x; }
        \\fn identity(x: ?anyerror) ?anyerror { return x; }
        \\fn empty(x: ?error{}) ?E { return x; }
        \\fn check() u8 {
        \\    if (widen(choose(true)) != null or empty(null) != null) return 1;
        \\    if (widen(choose(false)).? != error.Z) return 2;
        \\    if (identity(null) != null or identity(error.A).? == error.Z) return 3;
        \\    if (identity(choose(false)).? != error.Z) return 4;
        \\    if (@sizeOf(?error{}) != 2 or @alignOf(?E) != 2 or @sizeOf(?anyerror) != 2) return 5;
        \\    return 42;
        \\}
        \\export fn start() u8 { if (check() != 42) return 6; return comptime check(); }
    ;
    try tests.checkSource(&s, source, "start", 42);
    if (tests.native) {
        const image = try s.compile(source, "start");
        defer gpa.free(image);
        try tests.execute(image, .{ .exited = 42 });
    }
}

test "optional error slots compare names rather than declaration order" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = error{ Z, A };
        \\fn check(x: ?E, y: ?error{A,Z}, z: ?anyerror) u8 {
        \\    var saved: ?E = x;
        \\    if (saved != null) return 1;
        \\    saved = error.Z;
        \\    if (saved != y or saved == z) return 2;
        \\    if (@TypeOf(saved) != ?error{A,Z} or ?error{} == ?anyerror) return 3;
        \\    var open: ?anyerror = null;
        \\    open = saved;
        \\    if (open.? != y.? or @sizeOf(@TypeOf(open)) != 2) return 4;
        \\    return 42;
        \\}
        \\export fn start() u8 { return check(null, error.Z, error.A); }
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "optional errors reject implicit narrowing and nonmembers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const entry = "export fn start() u8 { return @intFromBool(f(null) == null); }";
    inline for (.{ "return x;", "_ = x; return error.B;", "_ = x; return 0;" }) |body| {
        try testing.expectError(error.TypeMismatch, s.begin("fn f(x: ?error{A,B}) ?error{A} {" ++ body ++ "}" ++ entry, "start"));
    }
    try testing.expectError(error.TypeMismatch, s.begin("fn f(x: ?anyerror) ?error{} { return x; }" ++ entry, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("fn f(x: ?error{}) ?error{} { return x; } export fn start() u8 { return @intFromBool(f(error.A) == null); }", "start"));
}

test "a successful error union can hold a null optional or a record snapshot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn check(n: u8) !u8 {
        \\    const empty: anyerror!?u8 = null;
        \\    if ((try empty) != null) return 1;
        \\    const zero: anyerror!?u8 = 0;
        \\    if ((try zero).? != 0) return 2;
        \\    var item = Item{ .n = n };
        \\    const saved: anyerror!?Item = item;
        \\    item.n = 9;
        \\    return (saved catch unreachable).?.n;
        \\}
        \\export fn start() u8 { return check(37) catch unreachable; }
    , "start", 37);
}

test "typed vector results snapshot all lanes and translate failures into the local error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn make(fail: bool, n: f64) error{ Z, A }!@Vector(5, f64) {
        \\    if (fail) return error.Z;
        \\    return .{ 3, -7, 11, 19, n };
        \\}
        \\const V = @Vector(5, f64);
        \\fn forward(fail: bool, n: f64) error{ Z, A }!V {
        \\    const y: error{ Z, A }!V = make(fail, n);
        \\    return y;
        \\}
        \\export fn start() u8 {
        \\    var x: anyerror!@Vector(5, f64) = undefined;
        \\    x = error.Other;
        \\    if (x != error.Other) return 1;
        \\    x = forward(false, 37);
        \\    const v = x catch return 2;
        \\    x = forward(true, 13);
        \\    if (x != error.Z) return 3;
        \\    x = .{ 1, 2, 3, 4, 5 };
        \\    if (v[0] != 3 or v[1] != -7 or v[2] != 11 or v[3] != 19 or v[4] != 37) return 4;
        \\    const w = x catch return 5;
        \\    if (w[4] != 5) return 6;
        \\    return 42;
        \\}
    , "start", 42);
}

test "typed error union locals keep the full payload and switch by error name" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = error{ Z, A, M };
        \\fn check(n: u64) u8 {
        \\    var x: E!u64 = n;
        \\    const first: u64 = x catch |e| switch (e) { error.A => 1, else => 2 };
        \\    if (first != n) return 3;
        \\    x = error.Z;
        \\    const second: u64 = if (x) |*v| v.* else |e| switch (e) {
        \\        error.A => 4, error.M, error.Z => |err| @intFromError(@as(error{Z,M}, err)),
        \\    };
        \\    if (second != @intFromError(error.Z) or second == @intFromError(error.A)) return 5;
        \\    x = error.M;
        \\    const third: u64 = x catch |e| switch (e) {
        \\        error.A => 6, else => |err| @intFromError(@as(error{M,Z}, err)),
        \\    };
        \\    if (third != @intFromError(error.M)) return 7;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    if (check(0xfedcba9876543210) != 42) return 8;
        \\    return comptime check(0);
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "catch unreachable borrows the live scalar payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var x: anyerror!u8 = 15;
        \\    const ptr = &(x catch unreachable);
        \\    ptr.* += 27;
        \\    return x catch unreachable;
        \\}
    , "start", 42);
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var x: anyerror!u8 = error.Missing;
        \\    const ptr = &(x catch unreachable);
        \\    return ptr.*;
        \\}
    , "start", error.ReachedUnreachable);
}

test "typed error union locals use the same nonzero error number across functions and edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn number() u16 {
        \\    var x: error{ Other, Lost }!u16 = error.Lost;
        \\    _ = &x;
        \\    const n = x catch |e| switch (e) { error.Other => 0, inline else => @intFromError(e) };
        \\    return n;
        \\}
        \\export fn start() u8 {
    ;
    const tail =
        \\    const x: anyerror!u64 = error.Lost;
        \\    const n = if (x) |v| v else |e| switch (e) { else => |err| @intFromError(err) };
        \\    if (n == 0 or n != number()) return 1;
        \\    if (n == @intFromError(error.Other)) return 2;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, body ++ tail, "start", 42);
    try tests.checkSource(&s, body ++ "if (@intFromError(error.New) == 0) return 3;" ++ tail, "start", 42);
}

test "typed error locals compare names across private calls and union status changes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = error{ Z, A, SkipZigTest };
        \\fn identity(x: anyerror) anyerror { return x; }
        \\fn check(x: E) u8 {
        \\    var closed: E = x;
        \\    var open: anyerror = identity(closed);
        \\    var result: anyerror!u32 = error.A;
        \\    if (@TypeOf(closed) != E or @TypeOf(open) != anyerror) return 1;
        \\    if (open == result or result == closed) return 2;
        \\    result = error.Z;
        \\    if (result != open or closed != result) return 3;
        \\    closed = error.SkipZigTest;
        \\    open = closed;
        \\    if (open != error.SkipZigTest or closed == result) return 4;
        \\    result = 0;
        \\    if (result == open or closed == result) return 5;
        \\    return switch (closed) { error.SkipZigTest => 42, else => 6 };
        \\}
        \\export fn start() u8 { if (check(error.Z) != 42) return 7; return comptime check(error.Z); }
    ;
    try tests.checkSource(&s, source, "start", 42);
    const prefix = "export fn start() u8 { var x: error{A} = error.A; ";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "x = error.B; return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "x = error{A,B}.A; return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "x = null; return 0; }", "start"));
    try tests.checkSource(&s,
        \\fn same(x: anyerror, y: error{Z,A}!u8) bool { return x == y; }
        \\export fn start() u8 {
        \\    if (same(error.Z, 0) or same(error.Z, error.A)) return 1;
        \\    if (!same(error.Z, error.Z)) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "optional error parameters follow imported aliases across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const E = @import("errs.zig").Error;
        \\fn match(e: ?E) u8 {
        \\    if (e) |err| return if (err == error.Other) 41 else 0;
        \\    return 1;
        \\}
        \\export fn start() u8 { return match(null) + match(error.Other); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "errs.zig", .bytes = "pub const Error = error{Bad, Other};" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "pub const Error = error{Bad};";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "a bare imported error result rechecks both sides of a call across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\fn wrap() error{A,B}!u8 { return lib.fail(); }
        \\fn run(n: *u8) error{A,B}!void {
        \\    errdefer n.* += 1;
        \\    return lib.fail();
        \\}
        \\export fn main() u8 {
        \\    if (wrap()) |_| return 1 else |err| if (err != error.B) return 2;
        \\    var n: u8 = 41;
        \\    if (run(&n)) |_| return 3 else |err| if (err != error.B) return 4;
        \\    return n;
        \\}
    ;
    const lib =
        \\const api = @import("api.zig");
        \\pub fn fail() api.Errors { return error.B; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = lib },
        .{ .path = "api.zig", .bytes = "pub const Errors = error{B};" },
    };
    try tests.checkFiles(&s, &files, "main", 42);
    files[2].bytes = "pub const Errors = error{A};";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "main"));
    files[2].bytes = "pub const Errors = error{B,C};";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "main"));
    files[2].bytes = "const Errors = error{B};";
    try testing.expectError(error.PrivateFunction, s.compileFiles(&files, "main"));
    files[2].bytes = "pub const Errors = error{A} || error{B};";
    try tests.checkFiles(&s, &files, "main", 42);
}

test "a bare anyerror call becomes a failure only in its enclosing union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(first: bool) anyerror { if (first) return error.Z; return error.A; }
        \\fn wrap(first: bool, n: *u8) anyerror!u32 {
        \\    errdefer n.* += 1;
        \\    return pick(first);
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 40;
        \\    if (wrap(false, &n)) |_| return 1 else |e| if (e != error.A) return 2;
        \\    if (wrap(true, &n)) |_| return 3 else |e| if (e != error.Z) return 4;
        \\    return n;
        \\}
    , "start", 42);
    const fail = "fn fail() anyerror { return error.A; } ";
    try testing.expectError(error.TypeMismatch, s.begin(fail ++ "export fn start() u8 { _ = fail(); return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(fail ++ "fn wrap() error{A}!void { return fail(); } export fn start() u8 { wrap() catch return 1; return 0; }", "start"));
}

test "errorCast preserves packed payloads and remaps only active errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Src = error{ Z, A, B };
        \\const Dest = error{ B, Z };
        \\fn narrow(x: Src!i32) Dest!i32 { return @errorCast(x); }
        \\fn fail(x: Src) Dest!i32 { return @errorCast(x); }
        \\fn read(x: Src!i32) Dest!i32 {
        \\    const saved: Dest!i32 = @errorCast(x);
        \\    return try saved;
        \\}
        \\fn check() u8 {
        \\    if ((narrow(-123456) catch return 1) != -123456) return 2;
        \\    if ((read(0) catch return 3) != 0) return 4;
        \\    if (narrow(error.Z)) |_| return 5 else |e| if (e != error.Z) return 6;
        \\    if (fail(error.B)) |_| return 7 else |e| if (e != error.B) return 8;
        \\    if (read(error.B)) |_| return 9 else |e| if (e != error.B) return 10;
        \\    return 42;
        \\}
        \\export fn start() u8 { if (check() != 42) return 11; return comptime check(); }
    ;
    try tests.checkSource(&s, source, "start", 42);
    if (tests.native) {
        const image = try s.compile(source, "start");
        defer gpa.free(image);
        try tests.execute(image, .{ .exited = 42 });
    }
}

test "errorCast passes a checked union to anytype at runtime and comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn narrow(x: error{ A, B, Z }!u32) error{ Z, B }!u32 { return @errorCast(x); }
        \\fn observe(x: anytype) u32 {
        \\    if (x) |payload| return payload else |err| return if (err == error.B) 41 else 42;
        \\}
        \\export fn start() u32 { return observe(
    ;
    // Model the result by name, independently of both sets' packed status ranks.
    const Input = error{ A, B, Z }!u32;
    inline for (.{ "error.A", "error.B", "error.Z", "0", "0xfedcba98" }, [_]Input{ error.A, error.B, error.Z, 0, 0xfedcba98 }) |expr, input| {
        const expected: tests.Outcome = input catch |err| switch (err) {
            error.A => error.ReachedUnreachable,
            error.B => 41,
            error.Z => 42,
        };
        const call = "narrow(" ++ expr ++ ")); }";
        try tests.checkSource(&s, body ++ call, "start", expected);
        if (expected) |value| {
            try tests.checkSource(&s, body ++ "comptime " ++ call, "start", value);
        } else |err| try testing.expectError(err, s.begin(body ++ "comptime " ++ call, "start"));
    }
}

test "errorCast follows edits to the reflected inferred set without executing the query" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\export fn start() u32 {
        \\    const E = @typeInfo(@TypeOf(fail())).error_union.error_set;
        \\    const names = @typeInfo(@typeInfo(@TypeOf(fail())).error_union.error_set).error_set.error_names.?;
        \\    if (names.len != 1) return 1;
        \\    const ok: E!u32 = @errorCast(@as(error{}!u32, 123));
        \\    return (ok catch return 2) + names[0][0];
        \\}
    ;
    inline for (.{ "A", "Z" }) |name| {
        const producer = "fn fail() !void { return @errorCast(error." ++ name ++ "); }";
        try tests.checkSource(&s, producer ++ body, "start", 123 + name[0]);
    }
}

test "errorCast checks a decoded error against the imported destination" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const dep = @import("dep.zig");
        \\fn decode(code: u16) u8 {
        \\    const err: dep.Errors = @errorCast(@errorFromInt(code));
        \\    return if (err == error.Parent) 1 else 42;
        \\}
        \\export fn start() u8 { return decode(@intFromError(error.Child)); }
    ;
    const member = "pub const Errors = error{Parent} || error{Child};";
    const missing = "pub const Errors = error{Parent} || error{Other};";
    for ([_][:0]const u8{ member, missing, member }, 0..) |dep, i| {
        try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "dep.zig", .bytes = dep } }, "start", if (i == 1) error.ReachedUnreachable else 42);
    }
}

test "errorCast consumes a producer once and checks open error identities" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn get(count: *u8) error{ A, B }!u8 { count.* += 1; return error.B; }
        \\fn check(err: anyerror) u8 {
        \\    const x: error{ B, C } = @errorCast(err);
        \\    if (x != error.B) return 1;
        \\    var count: u8 = 0;
        \\    const saved = get(&count);
        \\    const cast: error{B}!u8 = @errorCast(saved);
        \\    if (cast != error.B or error.B != cast) return 2;
        \\    const n = cast catch 41;
        \\    return n + count;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { return check(error.B); }", "start", 42);
    try tests.checkSource(&s, source ++ "export fn start() u8 { return check(error.A); }", "start", error.ReachedUnreachable);
}

test "errorCast rejects mismatched payloads, disjoint bare sets and implicit narrowing" {
    var s = Session.init(gpa);
    defer s.deinit();
    const open = "export fn start() u8 { const v: anyerror!u8 = 42; const z: anyerror!";
    try testing.expectError(error.TypeMismatch, s.begin(open ++ "f32 = @errorCast(v); _ = &z; return 0; }", "start"));
    try testing.expectEqualStrings("destination payload is 'f32'", s.diagnostic.?.notes[0].message);
    try tests.checkSource(&s, open ++ "u8 = @errorCast(v); return z catch 0; }", "start", 42);
    const entry = "export fn start() u8 { return f(error.A) catch 1; }";
    try testing.expectError(error.TypeMismatch, s.begin("fn f(x: error{A}!i8) error{A}!u8 { return @errorCast(x); }" ++ entry, "start"));
    try testing.expectEqualStrings("payload types of error unions must match", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("destination payload is 'u8'", s.diagnostic.?.notes[0].message);
    try testing.expectEqualStrings("operand payload is 'i8'", s.diagnostic.?.notes[1].message);
    try testing.expectError(error.TypeMismatch, s.begin("fn f(x: error{A}) error{B}!u8 { return @errorCast(x); }" ++ entry, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("fn f(x: error{A,B}!u8) error{A}!u8 { const y: error{A}!u8 = x; return y; }" ++ entry, "start"));
}

test "errorCast guards follow edits to membership, including at comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn narrow(x: error{ A, B }!u8) Dest!u8 { return @errorCast(x); }
        \\fn check() u8 { return narrow(error.B) catch 42; }
    ;
    const run = body ++ "export fn start() u8 { return check(); }";
    const fold = body ++ "export fn start() u8 { return comptime check(); }";
    const yes = "const Dest = error{B};";
    const no = "const Dest = error{A};";
    try tests.checkSource(&s, yes ++ run, "start", 42);
    try tests.checkSource(&s, no ++ run, "start", error.ReachedUnreachable);
    try tests.checkSource(&s, yes ++ fold, "start", 42);
    try testing.expectError(error.ReachedUnreachable, s.begin(no ++ fold, "start"));
    try tests.checkSource(&s, yes ++ fold, "start", 42);
}

test "errorCast callers reuse reordered parameters but reencode changed ranks" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn narrow(x: Src!u8) error{B}!u8 { return @errorCast(x); }
        \\export fn start() u8 { return narrow(error.B) catch 42; }
    ;
    try tests.checkSource(&s, "const Src = error{B,C};" ++ body, "start", 42);
    try tests.checkSource(&s, "const Src = error{C,B};" ++ body, "start", 42);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, "const Src = error{A,B};" ++ body, "start", 42);
    try testing.expectEqual(0, s.committed.?.reused);
}

test "error set types compare by membership and fields retain the declaring set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Left = error{ A, B };
        \\const Right = error{ B, C };
        \\const All = Left || Right;
        \\export fn start() u8 {
        \\    const a = error{ B, A };
        \\    const b = a || error{ B, C };
        \\    if (a != Left or b != All) return 1;
        \\    if (b == a or a == Right) return 2;
        \\    if ((error{} || a) != a or (b || anyerror) != anyerror) return 3;
        \\    if (@TypeOf(b) != type or @TypeOf(b.A) != b) return 4;
        \\    if (b.A != Left.A or b.B == error.C) return 5;
        \\    if (@TypeOf(@field(anyerror, "B")) != error{B}) return 6;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.MissingMember, s.begin("export fn start() u8 { const E = error{A}; if (E.B == error.B) return 1; return 0; }", "start"));
}

test "error coercions check the source set, even for a known member" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{ A, B };
        \\const Alias: type = E;
        \\const Open = E || anyerror;
        \\export fn start() u8 {
        \\    const a: Alias = error.A;
        \\    const b: anyerror = a;
        \\    if (@TypeOf(a) != E or @TypeOf(b) != Open) return 1;
        \\    if (@TypeOf(error.A, error.B) != Alias) return 2;
        \\    if (@TypeOf(@field(Alias, "A")) != Alias or @typeInfo(E) != .error_set) return 3;
        \\    const x: E = undefined;
        \\    const y: error{C} = undefined;
        \\    if (@TypeOf(x, y) != error{C, B, A} or @TypeOf(y, b) != anyerror) return 4;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin("const E = error{A,B}; export fn start() u8 { const a: error{A} = E.A; if (a == error.A) return 1; return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin("const E = error{A,B}; fn f() error{A}!void { return E.A; } export fn start() u8 { f() catch return 1; return 0; }", "start"));
    try testing.expectError(error.Uninitialized, s.begin("export fn start() u8 { const x: anyerror = undefined; if (x == error.A) return 1; return 0; }", "start"));
}

test "a reflected return type switch captures the error union payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn callback() !void {}
        \\fn size(comptime F: type) u8 {
        \\    switch (@typeInfo(@typeInfo(F).@"fn".return_type.?)) {
        \\        .error_union => |info| return @sizeOf(info.payload),
        \\        else => return 9,
        \\    }
        \\}
        \\export fn start() u8 { return size(@TypeOf(callback)) + size(fn () error{Oops}!u32) + size(fn () u16); }
    , "start", 13);
}

test "a local callback reflects its inferred error union through a self pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn inspect(comptime f: anytype) u8 {
        \\    switch (@typeInfo(@typeInfo(@TypeOf(f)).@"fn".return_type.?)) {
        \\        .error_union => |info| return if (info.payload == void) 42 else 1,
        \\        else => return 2,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const Runner = struct {
        \\        const Runner = @This();
        \\        count: usize,
        \\        fn reader(run: *Runner, thread_idx: usize) !void {
        \\            if (thread_idx >= run.count) return error.Invalid;
        \\        }
        \\    };
        \\    return inspect(Runner.reader);
        \\}
    , "start", 42);
}

test "a local callback binds its self alias when invoked from another file" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\export fn start() u8 {
        \\    const Runner = struct {
        \\        const Runner = @This();
        \\        count: @import("invoke.zig").Count,
        \\        fn reader(run: *Runner, index: usize) !void {
        \\            if (index >= run.count) return error.Invalid;
        \\            run.count += index;
        \\        }
        \\    };
        \\    var run = Runner{ .count = 37 };
        \\    @import("invoke.zig").invoke(Runner.reader, &run) catch return 1;
        \\    return @intCast(run.count);
        \\}
        },
        .{ .path = "invoke.zig", .bytes =
        \\pub const Count = usize;
        \\pub fn invoke(comptime f: anytype, ptr: anytype) !void {
        \\    try f(ptr, 5);
        \\}
        },
    }, "start", 42);
}

test "error reflection preserves merge order and distinguishes empty from open" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const E = error{ ZuluWolf, AlphaTree } || error{ ZuluWolf, BetaRock };
        \\    const info = @typeInfo(E);
        \\    const names = info.error_set.error_names.?;
        \\    if (names.len != 3 or names[0][0] != 'Z' or names[1][0] != 'A' or names[2][0] != 'B') return 1;
        \\    const u = @typeInfo(E!usize);
        \\    if (u != .error_union or u.error_union.error_set != E or u.error_union.payload != usize) return 2;
        \\    if (@typeInfo(error{}).error_set.error_names.?.len != 0) return 3;
        \\    if (@typeInfo(anyerror).error_set.error_names != null) return 4;
        \\    if (@typeInfo(@TypeOf(error.One)).error_set.error_names.?[0][0] != 'O') return 5;
        \\    const a: error{ ZuluWolf, AlphaTree } = undefined;
        \\    const b: error{BetaRock} = undefined;
        \\    const peers = @typeInfo(@TypeOf(b, a)).error_set.error_names.?;
        \\    if (peers[0][0] != 'Z' or peers[2][0] != 'B') return 6;
        \\    return 42;
        \\}
    , "start", 42);
}

test "error peers combine failures independently of success types" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const a: error{A,B}!u8 = undefined;
        \\    const b: error{B,C} = undefined;
        \\    const c: u32 = undefined;
        \\    const T = error{A,B,C}!u32;
        \\    if (@TypeOf(a,b,c) != T or @TypeOf(a,c,b) != T) return 1;
        \\    if (@TypeOf(b,a,c) != T or @TypeOf(b,c,a) != T) return 2;
        \\    if (@TypeOf(c,a,b) != T or @TypeOf(c,b,a) != T) return 3;
        \\    if (@TypeOf(c,b) != error{B,C}!u32) return 4;
        \\    const d: anyerror!u32 = undefined;
        \\    if (@TypeOf(a,d) != anyerror!u32 or @TypeOf(d,a) != anyerror!u32) return 5;
        \\    const opt: ?u8 = null;
        \\    if (@TypeOf(a,opt) != error{A,B}!?u8 or @TypeOf(opt,a) != error{A,B}!?u8) return 6;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { const a: error{X}!bool = undefined; const b: error{Y}!u8 = undefined; _ = @TypeOf(a,b); return 0; }", "start"));
    try testing.expectError(error.Uninitialized, s.begin("export fn start() u8 { const a: error{X}!u8 = undefined; return a catch 0; }", "start"));
}

test "bare failures and scalar successes form a union in either order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u32 {
        \\    var t = true;
        \\    var a: error{Z,A} = error.Z;
        \\    _ = .{ &a, &t };
        \\    const b = @as(u32, 0xfedcba98);
        \\    const x = if (t) a else b;
        \\    const y = if (t) b else a;
        \\    if (@TypeOf(x) != error{Z,A}!u32 or @TypeOf(x) != @TypeOf(y)) return 1;
        \\    if (x != error.Z) return 2;
        \\    return y catch 3;
        \\}
    , "start", 0xfedcba98);
}

test "error and optional address peers preserve failure, null and a nonzero address" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn address(comptime T: type, value: T) usize {
        \\    const ptr = value catch return 1;
        \\    return @intFromPtr(ptr.?);
        \\}
        \\export fn start() usize {
        \\    const E = error{Z,A};
        \\    var a: E = error.Z;
        \\    var b: *const [5:0]u8 = @ptrFromInt(4096);
        \\    var c: ?[*:0]u8 = null;
        \\    var x: u8 = 0;
        \\    _ = .{ &a, &b, &c, &x };
        \\    const T = E!?[*:0]const u8;
        \\    if (@TypeOf(a,b,c) != T or @TypeOf(a,c,b) != T) return 1;
        \\    if (@TypeOf(b,a,c) != T or @TypeOf(b,c,a) != T) return 2;
        \\    if (@TypeOf(c,a,b) != T or @TypeOf(c,b,a) != T) return 3;
        \\    const err = switch (x) { 0 => a, 1 => b, else => c };
        \\    const ptr = switch (x) { 0 => b, 1 => c, else => a };
        \\    const nil = switch (x) { 0 => c, 1 => a, else => b };
        \\    if (@TypeOf(err) != T or err != error.Z) return 4;
        \\    const absent = nil catch return 5;
        \\    if (absent != null) return 6;
        \\    return address(@TypeOf(err, ptr), ptr);
        \\}
    , "start", 4096);
    try tests.checkSource(&s,
        \\fn check(comptime T: type, x: T, y: T) u8 {
        \\    if (x != error.X) return 2;
        \\    const ptr = y catch return 3;
        \\    if (ptr != null) return 4;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    const E = error{X};
        \\    var a: E!*u8 = error.X;
        \\    var b: ?*u8 = null;
        \\    var t = true;
        \\    _ = .{ &a, &b, &t };
        \\    if (@TypeOf(a,b) != E!?*u8 or @TypeOf(b,a) != E!?*u8) return 1;
        \\    const x = if (t) a else b;
        \\    const y = if (t) b else a;
        \\    return check(@TypeOf(x, y), x, y);
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    var a: error{X}!*u8 = error.X;
        \\    var b: ?*u16 = null;
        \\    _ = .{ &a, &b };
        \\    _ = @TypeOf(a,b);
        \\    return 0;
        \\}
    , "start"));
}

test "forward joined optional addresses after unwrapping the error union" {
    var s = Session.init(gpa);
    defer s.deinit();
    const compare =
        \\fn same(comptime T: type, a: T, b: T) bool {
        \\    return a == b;
        \\}
    ;
    try tests.checkSource(&s, compare ++
        \\fn check(a: anytype, b: anytype) bool {
        \\    const x = a catch return false;
        \\    const y = b catch return false;
        \\    return same(@TypeOf(x, y), x, y);
        \\}
        \\export fn start() u8 {
        \\    var a: error{Foo} = error.Foo;
        \\    var b: *const [5:0]u8 = @ptrFromInt(4096);
        \\    var c: ?[*:0]u8 = null;
        \\    var x: u8 = 0;
        \\    _ = .{ &a, &b, &c, &x };
        \\    const ptr = switch (x) { 0 => b, 1 => a, else => c };
        \\    const nil = switch (x) { 0 => c, 1 => a, else => b };
        \\    if (!check(ptr, ptr) or !check(nil, nil)) return 1;
        \\    if (check(nil, ptr) or check(ptr, nil)) return 2;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(compare ++
        \\export fn start() u8 {
        \\    var a: ?[*:0]const u8 = null;
        \\    var b: ?[*:0]const u16 = null;
        \\    _ = .{ &a, &b };
        \\    return @intFromBool(same(@TypeOf(a), a, b));
        \\}
    , "start"));
}

test "conditional union peers translate status without changing the payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(left: bool) u8 {
        \\    const a: error{Z}!u8 = error.Z;
        \\    const b: error{A}!u8 = 42;
        \\    const result = if (left) a else b;
        \\    return result catch |err| { if (err == error.Z) return 1; return 2; };
        \\}
        \\export fn start() u8 { if (choose(true) != 1) return 0; return choose(false); }
    , "start", 42);
}

test "switch joins preserve both error names across traps and slice lengths across returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(change: bool) bool {
        \\    const E = error{X,Y,Z};
        \\    var x = E.Y;
        \\    if (change) x = error.X;
        \\    const result = switch (x) {
        \\        error.Y => error.B,
        \\        error.X => error.A,
        \\        error.Z => unreachable,
        \\    };
        \\    return result == error.A;
        \\}
        \\fn read(n: u8) anyerror![]const u8 {
        \\    return switch (n) { 0 => "hi", 1 => "hello", else => error.Bad };
        \\}
        \\fn size(n: u8) usize { return (read(n) catch return 35).len; }
        \\export fn start() usize {
        \\    if (!choose(true) or choose(false)) return 0;
        \\    return size(0) + size(1) + size(2);
        \\}
    , "start", 42);
}

test "switch joins keep successful payloads and distinguish inferred errors from anyerror" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn open() anyerror { return error.Open; }
        \\fn read(ok: bool) !u16 { if (!ok) return error.Closed; return 1234; }
        \\fn choose(n: u8) u16 {
        \\    const result = switch (n) { 0 => read(true), 1 => read(false), else => open() };
        \\    if (result) |value| { return value; } else |err| {
        \\        if (err == error.Closed) return 7;
        \\        if (err == error.Open) return 8;
        \\        return 0;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    if (choose(0) != 1234 or choose(1) != 7 or choose(2) != 8) return 1;
        \\    return 42;
        \\}
    , "start", 42);
}

test "error name reads observe reordered imports" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root = "const E = @import(\"dep.zig\").E; export fn start() u8 { return @typeInfo(E).error_set.error_names.?[0][0]; }";
    for ([_][:0]const u8{ "pub const E = error{B,A};", "pub const E = error{ B, A };", "pub const E = error{A,B};" }, 0..) |dep, i| {
        try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "dep.zig", .bytes = dep } }, "start", if (i == 2) 'A' else 'B');
        try testing.expectEqual(@as(usize, @intFromBool(i == 1)), s.committed.?.reused);
    }
}

test "error type reads reuse reordered imports but invalidate changed membership" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root = "const E = @import(\"dep.zig\").E; export fn start() u8 { if (E == error{A,B}) return 42; return 7; }";
    for ([_][:0]const u8{ "pub const E = error{A,B};", "pub const E = error{B,A};", "pub const E = error{A,C};" }, 0..) |dep, i| {
        try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "dep.zig", .bytes = dep } }, "start", if (i == 2) 7 else 42);
        try testing.expectEqual(@as(usize, @intFromBool(i == 1)), s.committed.?.reused);
    }
}

test "error switch statements translate saved status codes before dispatch" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(n: u8) u8 {
        \\    var x: error{Z,A}!u8 = n;
        \\    if (n == 1) x = error.Z;
        \\    if (n == 2) x = error.A;
        \\    if (x) |v| return v else |e| switch (e) {
        \\        error.A => return 3,
        \\        error.Z => return 7,
        \\    }
        \\}
        \\export fn start() u8 { return probe(1) * 4 + probe(2) + probe(11); }
    , "start", 42);
}

test "error switch statements skip labels only for an empty inferred set" {
    var s = Session.init(gpa);
    defer s.deinit();
    const caller =
        \\export fn start() u8 {
        \\    if (read()) |n| return n else |err| switch (err) {
        \\        error.Missing => return 17,
        \\        else => return 1,
        \\    }
        \\}
    ;
    try tests.checkSource(&s, caller ++ "fn read() !u8 { return 42; }", "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(caller ++ "fn read() !u8 { return error.Other; }", "start"));
    try tests.checkSource(&s, caller ++ "fn read() error{Missing,Other}!u8 { return error.Missing; }", "start", 17);
}

test "record assignment skips the store when a catch switch breaks to the label" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const Box = struct { item: Item };
        \\fn read(n: u8) error{Missing, Bad}!Item {
        \\    if (n == 0) return error.Missing;
        \\    if (n == 1) return error.Bad;
        \\    return .{ .n = n };
        \\}
        \\fn check(n: u8) u8 {
        \\    var box = Box{ .item = .{ .n = 7 } };
        \\    search: {
        \\        box.item = read(n) catch |err| switch (err) {
        \\            error.Missing, error.Bad => break :search,
        \\        };
        \\        return box.item.n + 10;
        \\    }
        \\    return box.item.n;
        \\}
        \\export fn start() u8 { return check(0) + check(1) + check(3); }
    , "start", 27);
}

test "error switch binds a slice or leaves the label or function" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn read(n: u8) error{ Impossible, Missing, Denied, Bad, Fatal }!usize {
        \\    if (n == 0) return error.Missing;
        \\    if (n == 1) return error.Denied;
        \\    if (n == 2) return error.Bad;
        \\    if (n == 3) return error.Fatal;
        \\    return 2;
        \\}
        \\fn find(n: u8) error{Fatal,Bad}!u8 {
        \\    search: {
        \\        var buf = [_]u8{ 5, 11, 17 };
        \\        const bytes = if (read(n)) |len| buf[0..len] else |err| switch (err) {
        \\            error.Impossible => unreachable,
        \\            error.Missing, error.Denied => break :search,
        \\            error.Bad, error.Fatal => |e| return e,
        \\        };
        \\        return bytes[bytes.len - 1];
        \\    }
        \\    return 7;
        \\}
        \\fn check(n: u8) u8 {
        \\    return find(n) catch |err| switch (err) { error.Bad => 23, error.Fatal => 31 };
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { return check(0) + check(1); }", "start", 14);
    try tests.checkSource(&s, source ++ "export fn start() u8 { return check(2) * 2 + check(3); }", "start", 77);
    try tests.checkSource(&s, source ++ "export fn start() u8 { return check(4); }", "start", 11);
}

test "a loop rechecks the slice returned by an expanded fallible record call" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Item = struct { text: []const u8 };
        \\fn make(n: u8) !Item {
        \\    if (n == 0) return error.Skip;
        \\    if (n == 3) return error.Bad;
        \\    var buf = [_]u8{ n, 4 };
        \\    const item = read(&buf);
        \\    return item;
        \\}
        \\export fn start() u32 {
        \\    var sum: u32 = 0;
        \\    var n: u8 = 0;
        \\    while (n < 4) : (n += 1) {
        \\        if (make(n)) |item| {
        \\            sum += item.text[0];
        \\        } else |err| switch (err) {
        \\            error.Skip => continue,
        \\            else => return sum + 1,
        \\        }
        \\    }
        \\    return 99;
        \\}
        \\fn read(bytes: []const u8) Item {
    ;
    const safe = source ++ "return .{ .text = if (bytes[0] == 1) \"A\" else \"B\" }; }";
    try tests.checkSource(&s, safe, "start", 132);
    gpa.free(try s.compile(source ++ "return .{ .text = bytes }; }", "start"));
    try tests.checkSource(&s, safe, "start", 132);
}

test "error switch statements bind the call payload only on success" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { a: u32, b: u32 };
        \\fn read(n: u8) error{ Empty, Bad }!Pair {
        \\    if (n == 0) return error.Empty;
        \\    if (n == 1) return error.Bad;
        \\    return .{ .a = n, .b = 30 };
        \\}
        \\fn probe(n: u8) u32 {
        \\    if (read(n)) |pair| {
        \\        return pair.a + pair.b;
        \\    } else |err| switch (err) {
        \\        error.Empty => {},
        \\        else => return if (err == error.Bad) 7 else 99,
        \\    }
        \\    return 3;
        \\}
        \\export fn start() u32 {
        \\    if (probe(0) != 3) return 1;
        \\    if (probe(1) != 7) return 2;
        \\    return probe(12);
        \\}
    , "start", 42);
}

test "an assigned union slice payload coerces only the success of catch return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Choice = union(enum) { left, right, other: []u8 };
        \\fn get(b: []u8) error{Bad}![]u8 {
        \\    if (b.len == 0) return error.Bad;
        \\    return b;
        \\}
        \\fn read(n: u8, b: []u8) error{Failed}!u8 {
        \\    var next: Choice = undefined;
        \\    switch (n) {
        \\        0 => next = .left,
        \\        1 => next = .right,
        \\        else => next = .{ .other = get(b) catch return error.Failed },
        \\    }
        \\    return next.other[0];
        \\}
        \\export fn start() u8 {
        \\    var data = [_]u8{17};
        \\    const a = read(2, &data) catch return 1;
        \\    return a + (read(3, data[0..0]) catch 25);
        \\}
    , "start", 42);
}

test "an optional slice field joins a caught payload with null" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Item = struct { name: ?[]const u8 };
        \\fn get(n: u8) error{ Bad, Missing }![]const u8 {
        \\    if (n == 0) return error.Bad;
        \\    if (n == 1) return error.Missing;
        \\    return "Zig";
        \\}
        \\fn read(item: Item) u8 {
        \\    const text = item.name orelse return 7;
        \\    return text[1];
        \\}
        \\fn check(n: u8) u8 {
        \\    return read(.{ .name = get(n) catch |err| switch (err) {
        \\        error.Bad, error.Missing => null,
        \\    } });
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { return check(0) + check(1) + check(2); }", "start", 119);
}

test "a caught record initializes an optional field with a slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Location = struct { line: u64, file: []const u8 };
        \\const Item = struct { loc: ?Location };
        \\fn get(n: u8, file: []const u8) error{ Missing, Bad }!Location {
        \\    if (n == 0) return error.Missing;
        \\    if (n == 1) return error.Bad;
        \\    return .{ .line = 3, .file = file };
        \\}
    ;
    try tests.checkSource(&s, prefix ++
        \\fn read(item: Item) u8 {
        \\    const loc = item.loc orelse return 7;
        \\    return loc.file[1] + @as(u8, @intCast(loc.line));
        \\}
        \\fn check(n: u8) error{Bad}!u8 {
        \\    var seen: u8 = 0;
        \\    const value = read(.{ .loc = get(n, "Zig") catch |err| switch (err) {
        \\        error.Missing => missing: { seen += 5; break :missing null; },
        \\        error.Bad => return error.Bad,
        \\    } });
        \\    return value + seen;
        \\}
        \\export fn start() u8 {
        \\    const a = check(0) catch return 1;
        \\    const b = check(1) catch 19;
        \\    const c = check(2) catch return 2;
        \\    return a + b + c;
        \\}
    , "start", 139);
    try tests.checkSource(&s, prefix ++
        \\fn read(item: Item) u8 {
        \\    const loc = item.loc orelse return 7;
        \\    return loc.file[1];
        \\}
        \\fn check(n: u8) u8 {
        \\    var seen: u8 = 1;
        \\    const value = read(.{ .loc = get(n, "Zig") catch |err| switch (err) {
        \\        error.Missing => a: { seen += 3; break :a null; },
        \\        else => b: { seen += 9; break :b null; },
        \\    } });
        \\    return value + seen;
        \\}
        \\export fn start() u8 { return check(0) * 2 + check(1) + check(2); }
    , "start", 145);
    const make = prefix ++ "fn make(n: u8) error{Bad}!Item {";
    const tail =
        \\) catch |err| switch (err) {
        \\        error.Missing => null,
        \\        error.Bad => return error.Bad,
        \\    } };
        \\}
        \\export fn start() u8 { _ = make(2) catch return 1; return 0; }
    ;
    const init = "return .{ .loc = get(n, ";
    try tests.checkSource(&s, make ++ init ++ "\"Zig\"" ++ tail, "start", 0);
    gpa.free(try s.compile(make ++ "var buf = [_]u8{ 2, 3 }; buf[0] = n;" ++ init ++ "&buf" ++ tail, "start"));
    try tests.checkSource(&s, prefix ++
        \\fn read(item: Item) u8 {
        \\    const loc = item.loc orelse return 7;
        \\    return loc.file[1];
        \\}
        \\fn check(n: u8) u8 { return read(.{ .loc = get(n, "Zig") catch null }); }
        \\export fn start() u8 { return check(0) + check(2); }
    , "start", 112);
}

test "slice arguments evaluate a catch switch once and preserve access" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn peek(buf: []u8, n: u8) error{ End, Failed }![]u8 {
        \\    buf[0] += 1;
        \\    if (n == 1) return error.End;
        \\    if (n == 2) return error.Failed;
        \\    return buf[1..];
        \\}
        \\fn take(bytes: []u8) u8 {
        \\    bytes[0] += 3;
        \\    return @intCast(bytes.len);
        \\}
        \\fn read(buf: []u8, n: u8) error{Failed}!u8 {
        \\    return take(peek(buf, n) catch |err| switch (err) {
        \\        error.End => return 7,
        \\        error.Failed => |e| return e,
        \\    });
        \\}
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 0, 6, 0 };
        \\    const a = read(&buf, 0) catch return 1;
        \\    const b = read(&buf, 1) catch return 2;
        \\    const c = read(&buf, 2) catch 21;
        \\    return a + b + c + buf[0] + buf[1];
        \\}
    , "start", 42);
    inline for (.{ "[]u8", "[]align(8) const u8" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin("fn take(bytes: " ++ ty ++ ") u8 { return bytes[0]; }" ++
            \\fn peek(bytes: []const u8) error{End}![]const u8 { return bytes; }
            \\export fn start() u8 {
            \\    return take(peek("abc") catch |err| switch (err) { error.End => return 0 });
            \\}
        , "start"));
    }
}

test "loop bindings can return from a captured catch block or use the payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Bad, End};
        \\fn read(done: bool) E!u8 {
        \\    if (done) return error.End;
        \\    return 41;
        \\}
        \\fn check(done: bool, expected: ?E) E!u8 {
        \\    while (true) {
        \\        const n = read(done) catch |err| {
        \\            if (expected) |e| {
        \\                if (err == e) return 1;
        \\            }
        \\            return err;
        \\        };
        \\        if (n != 0) return n;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const a = check(false, null) catch return 2;
        \\    const b = check(true, error.End) catch return 3;
        \\    _ = check(true, error.Bad) catch |err| {
        \\        if (err == error.End) return a + b;
        \\        return 4;
        \\    };
        \\    return 5;
        \\}
    , "start", 42);
}

test "loop catch bindings transfer through nested handlers before using the payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(n: u8) error{ Long, End, Failed }![]const u8 {
        \\    if (n == 0) return error.Long;
        \\    if (n == 2) return error.End;
        \\    if (n == 3) return error.Failed;
        \\    return "abc";
        \\}
        \\fn skip(n: u8) error{ End, Failed }!u8 {
        \\    if (n == 1) return error.End;
        \\    if (n == 2) return error.Failed;
        \\    return 17;
        \\}
        \\fn count(start_at: u8, mode: u8) error{Failed}!u8 {
        \\    var n = start_at;
        \\    var score: u8 = 0;
        \\    while (true) {
        \\        const line = read(n) catch |err| switch (err) {
        \\            error.Long => {
        \\                score += 7;
        \\                _ = skip(mode) catch |e| switch (e) {
        \\                    error.End => break,
        \\                    error.Failed => |f| return f,
        \\                };
        \\                n += 1;
        \\                continue;
        \\            },
        \\            error.End => break,
        \\            error.Failed => |e| return e,
        \\        };
        \\        score += @intCast(line.len);
        \\        n += 1;
        \\    }
        \\    return score;
        \\}
        \\export fn start() u8 {
        \\    const a = count(0, 0) catch return 1;
        \\    const b = count(0, 1) catch return 2;
        \\    const c = count(0, 2) catch 20;
        \\    const d = count(3, 0) catch 40;
        \\    return a + b + c + d;
        \\}
    , "start", 77);
}

test "captured error switch arms clean up only the selected loop transfer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn add(ptr: *u32, x: u32) void { ptr.* += x; }
        \\fn read(n: u8) error{ Stop, Retry, Skip }!void {
        \\    if (n == 1) return error.Retry;
        \\    if (n == 2) return error.Stop;
        \\    if (n == 3) return error.Skip;
        \\}
        \\fn probe(input: u8) u32 {
        \\    var n = input;
        \\    var score: u32 = 0;
        \\    while (true) {
        \\        defer add(&score, 1);
        \\        if (read(n)) |_| {
        \\            score += 10;
        \\        } else |err| switch (err) {
        \\            error.Retry => |e| {
        \\                defer add(&score, 3);
        \\                if (e != error.Retry) return 99;
        \\                n = 0;
        \\                continue;
        \\            },
        \\            error.Stop => |e| {
        \\                defer add(&score, 5);
        \\                if (e != error.Stop) return 98;
        \\                break;
        \\            },
        \\            else => |e| if (e == error.Skip) { score += 20; },
        \\        }
        \\        score += 2;
        \\        break;
        \\    }
        \\    return score;
        \\}
        \\export fn start() u32 {
        \\    if (probe(0) != 13) return 1;
        \\    if (probe(1) != 17) return 2;
        \\    if (probe(2) != 6) return 3;
        \\    return probe(3);
        \\}
    , "start", 23);
}

test "inline merged error union tracks the qualified alias and both failure edges" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\fn run(n: u8) (api.Socket.Failure || error{Busy})!void {
        \\    if (n == 1) return error.Lost;
        \\    if (n == 2) return error.Busy;
        \\}
        \\fn score(n: u8) u32 {
        \\    run(n) catch |e| switch (e) {
        \\        error.Lost => return 30,
        \\        error.Busy => return 5,
        \\    };
        \\    return 2;
        \\}
        \\export fn start() u32 { return score(1) + 2 * score(2) + score(0); }
    ;
    const api = "pub const Socket = struct { pub const Failure = Base; };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = api ++ "const Base = error{Lost};" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = api ++ "const Base = error{Other};";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "merged errors preserve a generic record with a projected field type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Input = error{Empty};
        \\const Output = error{Full};
        \\const Count = usize;
        \\fn Cell(comptime T: type) type { return struct { n: T }; }
        \\fn Packet(comptime T: type) type { return struct { const Item = Cell(T); item: Item, }; }
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const P = Packet(T);
        \\        const Item = P.Item;
        \\        packet: P,
        \\        value: Item,
        \\        count: Count,
        \\        fn make(comptime U: type, x: U) (Input || Output)!Self {
        \\            if (x == 0) return error.Empty;
        \\            if (x == 1) return error.
    ;
    const tail =
        \\;
        \\            return .{ .packet = .{ .item = .{ .n = 3 } }, .value = .{ .n = x }, .count = 7 };
        \\        }
        \\    };
        \\}
        \\fn score(x: u8) usize {
        \\    const b = Box(u8).make(u8, x) catch |e| switch (e) {
        \\        error.Empty => return 20,
        \\        error.Full => return 5,
        \\    };
        \\    return b.value.n + b.packet.item.n + b.count;
        \\}
        \\export fn start() usize { return score(0) + 2 * score(1) + score(2); }
    ;
    try tests.checkSource(&s, head ++ "Full" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Unknown" ++ tail, "start"));
}

test "merged errors see a private alias in the enclosing namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Store = struct {
        \\    const Common = error{Busy};
        \\    pub const Entry = struct { pub const Fail = Common || error{Empty}; };
        \\};
        \\fn get() Store.Entry.Fail!void { return error.Busy; }
        \\export fn start() u8 { get() catch return 42; return 0; }
    , "start", 42);
}

test "merged errors follow a selected factory and its captured sibling" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        pub const Entry = struct { pub const Fail = Peer.Fail || error{Busy}; };
        \\        pub const Peer = struct { pub const Fail = error{Empty}; };
        \\        value: T,
        \\    };
        \\}
        \\const Small = Box(u8);
        \\const Mode = enum { small, large };
        \\fn Pick(comptime mode: Mode) type {
        \\    return switch (mode) { .small => Small, else => @compileError("unknown") };
        \\}
        \\const Failure = error{Closed} || Pick(.small).Entry.Fail;
        \\fn run() Failure!void { return error.Empty; }
        \\export fn start() u8 {
        \\    run() catch |e| switch (e) { error.Empty => return 42, error.Busy, error.Closed => return 1 };
        \\    return 0;
        \\}
    , "start", 42);
}

test "merged errors select both named tags of an open enum" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Types = struct {
        \\    pub const Mode = enum(u8) { a = 9, b = 2, _ };
        \\    pub const A = struct { pub const Fail = error{First}; };
        \\    pub const B = struct { pub const Fail = error{Second}; };
        \\};
        \\fn Pick(comptime mode: Types.Mode) type {
        \\    return switch (mode) { .a => Types.A, .b => Types.B, else => @compileError("unknown") };
        \\}
        \\const Failure = Pick(.a).Fail || Pick(.b).Fail;
        \\fn run() Failure!void { return error.Second; }
        \\export fn start() u8 {
        \\    run() catch |e| switch (e) { error.First => return 1, error.Second => return 42 };
        \\    return 0;
        \\}
    , "start", 42);
}

test "merged errors follow the selected type's nested declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Mode = enum { read, write, other };
        \\const Reader = struct { pub const Op = struct { pub const Fail = error{Empty}; }; };
        \\const Writer = struct { pub const Op = struct { pub const Fail = error{Full}; }; };
        \\fn Device(comptime mode: Mode) type {
        \\    return switch (mode) {
        \\        .read => Reader,
        \\        .write => Writer,
        \\        else => @compileError("unsupported mode"),
        \\    };
        \\}
        \\const Port = struct {
        \\    const Failure = error{Closed} || Device(.
    ;
    const tail =
        \\).Op.Fail;
        \\    fn send() Failure!void { return error.Full; }
        \\};
        \\export fn start() u8 {
        \\    Port.send() catch |e| switch (e) {
        \\        error.Full => return 42,
        \\        error.Closed => return 1,
        \\    };
        \\    return 0;
        \\}
    ;
    try tests.checkSource(&s, head ++ "write" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "read" ++ tail, "start"));
}

test "file container method resolves a sibling merged error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Cancelable = error{Canceled};
        \\const Timeout = union(enum) { none, pub const Error = error{
    ;
    const body =
        \\}; };
        \\const Gate = struct {
        \\    const WaitError = Cancelable || Timeout.Error;
        \\    fn waitTimed(ok: bool) WaitError!void { if (!ok) return error.Canceled; }
        \\    fn wait(ok: bool) Cancelable!void {
        \\        waitTimed(ok) catch |err| switch (err) {
        \\            error.Timeout => unreachable,
        \\            error.Canceled => |e| return e,
        \\        };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    Gate.wait(true) catch return 1;
        \\    Gate.wait(false) catch return 42;
        \\    return 2;
        \\}
    ;
    try tests.checkSource(&s, head ++ "Timeout" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ body, "start"));
}

test "a nested result alias merges error sets from its parent's namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Store = struct {
        \\    const Reader = struct {
        \\        const Open = error{Missing};
        \\        const Read = error{Empty};
        \\    };
        \\    const Item = struct {
        \\        const Failure = Reader.Open || Reader.Read;
        \\        fn read() Failure!void { return error.
    ;
    const tail =
        \\; }
        \\    };
        \\};
        \\export fn start() u8 {
        \\    Store.Item.read() catch |err| switch (err) {
        \\        error.Missing => return 11,
        \\        error.Empty => return 42,
        \\    };
        \\    return 0;
        \\}
    ;
    try tests.checkSource(&s, head ++ "Empty" ++ tail, "start", 42);
    try tests.checkSource(&s, head ++ "Missing" ++ tail, "start", 11);
}

test "merged error result selects a nested field type with a negated condition" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const disabled = false;
        \\const fallback = false;
        \\const Inner = struct { value: u8 };
        \\const Other = struct { field: u16 };
        \\const ParseError = error{Bad};
        \\const ReadError = error{Busy};
        \\const Reader = struct {
        \\    const Selected = switch (@import("builtin").os.tag) {
        \\        .linux => if (!disabled or fallback) Inner else Other,
        \\        else => Other,
        \\    };
        \\    inner: Selected,
        \\    const Error = ParseError || ReadError;
        \\    fn read(ok: bool) Error!Reader {
        \\        if (!ok) return error.Busy;
        \\        return .{ .inner = .{ .value = 40 } };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const r = Reader.read(true) catch return 0;
        \\    _ = Reader.read(false) catch |e| switch (e) {
        \\        error.Bad => return 1,
        \\        error.Busy => return r.inner.value + 2,
        \\    };
        \\    return 0;
        \\}
    , "start", 42);
}

test "void success and exhaustive failure arms of a merged error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{ A, B } || error{ B, C };
        \\fn run(ok: bool) E!void { if (!ok) return E.C; }
        \\export fn start() u8 {
        \\    if (run(true)) {} else |_| @panic("failed");
        \\    if (run(true)) {} else |e| switch (e) {
        \\        error.A, error.B, error.C => @panic("failed"),
        \\    }
        \\    if (run(false)) { @panic("succeeded"); } else |e| switch (e) {
        \\        E.A, E.B => @panic("wrong error"),
        \\        E.C => {},
        \\    }
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin("fn f() error{X}!u8 { return 1; } export fn start() u8 { if (f()) {} else |_| {} return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin("const E = error{A,B}; fn f() error{A}!void { return error.A; } export fn start() u8 { if (f()) {} else |e| switch (e) { E.A => {}, } return 0; }", "start"));
}

test "a captured error must still fit the handler's merged parameter after an import edit" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const sets = @import("sets.zig");
        \\const Both = sets.First || sets.Second;
        \\fn fail() error{Blue}!void { return error.Blue; }
        \\fn handle(e: Both) u8 { return if (e == error.Red) 1 else 42; }
        \\export fn start() u8 { fail() catch |e| return handle(e); return 2; }
    ;
    const first = "pub const First = error{Red,Other};";
    const valid = first ++ "pub const Second = error{Other,Blue};";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "sets.zig", .bytes = valid },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = first ++ "pub const Second = error{Other,Green};";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[1].bytes = valid;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "unbraced switch arms capture the error and unwind only the scopes they leave" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\var events: u32 = 0;
        \\fn mark(n: u32) void { events = events * 10 + n; }
        \\const Choice = union(enum) { skip, recover: u8, stop: u8 };
        \\const E = error{Red, Blue};
        \\fn attempt(x: u8) E!void {
        \\    mark(1);
        \\    defer mark(3);
        \\    errdefer mark(2);
        \\    if (x == 1) return error.Red;
        \\    if (x == 2) return error.Blue;
        \\}
        \\fn handle(e: E) void {
        \\    defer mark(6);
        \\    if (e == error.Red) mark(4) else mark(5);
        \\}
        \\fn work(c: Choice) E!void {
        \\    defer mark(9);
        \\    errdefer mark(8);
        \\    switch (c) {
        \\        .skip => {},
        \\        .recover => |x| attempt(x) catch |e| handle(e),
        \\        .stop => |x| attempt(x) catch |e| return e,
        \\    }
        \\    mark(7);
        \\}
        \\export fn start() u8 { work(
    ;
    inline for (.{ ".skip", ".{ .recover = 0 }", ".{ .recover = 1 }", ".{ .recover = 2 }", ".{ .stop = 0 }" }, .{ "79", "1379", "1234679", "1235679", "1379" }) |path, trace| {
        try tests.checkSource(&s, source ++ path ++ ") catch return 1; if (events != " ++ trace ++ ") return 2; return 42; }", "start", 42);
    }
    try tests.checkSource(&s, source ++ ".{ .stop = 2 }) catch |e| { if (e != error.Blue or events != 12389) return 3; return 42; }; return 4; }", "start", 42);
}

test "a catch exit runs the error cleanup only on failure and skips its continuation" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(p: *u8, fail: bool) error{Bad}!u8 {
        \\    p.* += 1;
        \\    if (fail) return error.Bad;
        \\    return 9;
        \\}
        \\fn run(p: *u8, fail: bool) error{Lost}!u8 {
        \\    errdefer p.* += 10;
        \\    const x = read(p, fail) catch {
        \\        p.* *= 3;
        \\        return error.Lost;
        \\    };
        \\    p.* += x;
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    var p: u8 = 0;
        \\    const a = run(&p, true) catch 4;
        \\    if (a != 4 or p != 13) return 1;
        \\    const b = run(&p, false) catch 5;
        \\    return b + p;
        \\}
    , "start", 32);
}

test "returning conditional arms run their stores once and leave only the live value" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(p: *u8, fail: bool) error{Bad}!u64 {
        \\    p.* += 1;
        \\    if (fail) return error.Bad;
        \\    return 33;
        \\}
        \\fn read(p: *u8, fail: bool) u8 {
        \\    const size = get(p, fail) catch {
        \\        p.* += 7;
        \\        return 11;
        \\    };
        \\    p.* += 3;
        \\    return @intCast(size + p.*);
        \\}
        \\fn choose(p: *u8, n: u8) u8 {
        \\    const a = if (n == 0) { p.* += 2; return 13; } else n;
        \\    const b = if (a == 1) a else { p.* += 5; return 17; };
        \\    p.* += 9;
        \\    return b + 20;
        \\}
        \\export fn start() u8 {
        \\    var x: u8 = 0;
        \\    if (read(&x, true) != 11 or x != 8) return 1;
        \\    if (read(&x, false) != 45 or x != 12) return 2;
        \\    if (choose(&x, 0) != 13 or x != 14) return 3;
        \\    if (choose(&x, 2) != 17 or x != 19) return 4;
        \\    if (choose(&x, 1) != 21 or x != 28) return 5;
        \\    return 42;
        \\}
    , "start", 42);
}

test "fallible word pairs preserve signed sums, high bits and failure status" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn add(x: i65, y: i65) anyerror!i65 { return x + y; }
        \\fn sum(x: u97, y: u97) error{Empty}!u97 {
        \\    if (x == 0) return error.Empty;
        \\    return x + y;
        \\}
        \\fn check() !u8 {
        \\    if (try add(1000, 234) != 1234) return 1;
        \\    if (try add(-0xffffffffffffffff, 6) != -0xfffffffffffffff9) return 2;
        \\    if (try sum(0xffffffffffffffffffffffff, 8) != 0x1000000000000000000000007) return 3;
        \\    _ = sum(0, 8) catch return 42;
        \\    return 4;
        \\}
        \\export fn start() u8 { return check() catch 5; }
    , "start", 42);
}

test "fallible indirect integer results preserve every word on success and propagate errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(comptime T: type, x: T, ok: bool) error{Bad}!T {
        \\    if (!ok) return error.Bad;
        \\    return x;
        \\}
        \\fn check(ok: bool) error{Bad}!u8 {
        \\    const n = try choose(u256, (1 << 232) + 42, ok);
        \\    if (n != (1 << 232) + 42) return 1;
        \\    return @truncate(n);
        \\}
        \\export fn start() u8 {
        \\    if ((check(false) catch 3) != 3) return 2;
        \\    return check(true) catch 4;
        \\}
    , "start", 42);
}

test "fallible wide reads preserve both words and remap errors through inline and private calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn load(comptime T: type, p: *const [16]u8) T {
        \\    const n: T = @bitCast(p.*);
        \\    return @byteSwap(n);
        \\}
        \\inline fn read(comptime T: type, b: []const u8) error{Short,Bad}!T {
        \\    if (b.len < 17) return error.Short;
        \\    if (b[0] == 0) return error.Bad;
        \\    return load(T, b[1..17]);
        \\}
        \\fn get(b: []const u8) error{Bad,Other,Short}!u128 { return read(u128, b); }
        \\inline fn relay(b: []const u8) !u128 { return try get(b); }
        \\fn code(b: []const u8) u8 {
        \\    const x = relay(b) catch |e| return if (e == error.Bad) 2 else if (e == error.Short) 3 else 4;
        \\    if (x != 0x8001020304050607890a0b0c0d0e0f10) return 5;
        \\    return 1;
        \\}
        \\export fn start() u8 {
        \\    if (code("_\x80\x01\x02\x03\x04\x05\x06\x07\x89\x0a\x0b\x0c\x0d\x0e\x0f\x10") != 1) return 11;
        \\    if (code("\x000123456789abcdef") != 2) return 12;
        \\    return code("_0123456789abcde");
        \\}
    , "start", 3);
}

test "a conditional return preserves the selected error in a void error union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(c: u8) error{Bad,Short}!void {
        \\    return if (c == 255) error.Bad else error.Short;
        \\}
        \\fn code(c: u8) u8 {
        \\    check(c) catch |err| return if (err == error.Bad) 10 else 1;
        \\    return 0;
        \\}
        \\export fn main() u8 { return code(255) * 2 + code(0); }
    , "main", 21);
}

test "loop discards the successful payload and returns on error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var x: u8 = 0;
        \\fn read() !u8 { if (x == 3) return error.Done; x += 1; return x; }
        \\fn run() void {
        \\    while (true) {
        \\        _ = read() catch return;
        \\        if (x > 7) return;
        \\    }
        \\}
        \\export fn start() u8 { run(); return x; }
    , "start", 3);
}

test "loop catch returns on the first failed call, including in an unbraced arm" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn put(n: *u8, limit: u8) error{Full}!void {
        \\    if (n.* == limit) return error.Full;
        \\    n.* += 1;
        \\}
        \\fn run(input: []const u8, limit: u8) u8 {
        \\    var n: u8 = 0;
        \\    for (input) |c| {
        \\        if (c == 'b') put(&n, limit) catch return 10 + n;
        \\        put(&n, limit) catch return 20 + n;
        \\    }
        \\    return n;
        \\}
        \\export fn main() u8 { return run("abc", 1) + run("abc", 2) + run("abc", 4); }
    , "main", 37);
}

test "a resuming catch carries its writes to the next iteration" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(c: u8) error{Bad}!void { if (c == 'b') return error.Bad; }
        \\fn count(input: []const u8) u8 {
        \\    var n: u8 = 0;
        \\    for (input) |c| {
        \\        check(c) catch { n += 1; };
        \\    }
        \\    return n;
        \\}
        \\export fn main() u8 { return count("babbc"); }
    , "main", 3);
}

test "discarded catch evaluates a coerced void call once and handles only failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var count: u32 = 0;
        \\fn tick() void { count += 1; }
        \\fn fail() error{End}!void { count += 10; return error.End; }
        \\export fn start() u32 {
        \\    _ = @as(error{End}!void, tick()) catch { count += 100; };
        \\    _ = @as(error{Other,End}!void, fail()) catch { count += 1000; };
        \\    return count;
        \\}
    , "start", 1011);
}

test "discarded catch evaluates the operand once and demands labels only on failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var count: u32 = 0;
        \\fn next(ok: bool) error{End}!u32 {
        \\    count += 1;
        \\    if (!ok) return error.End;
        \\    return 55;
        \\}
        \\fn read(ok: bool) u32 {
        \\    _ = next(ok) catch |err| switch (err) { error.End => return 7 };
        \\    return 3;
        \\}
        \\export fn start() u32 {
        \\    const x: anyerror!u32 = 1;
        \\    _ = x catch |err| switch (err) { comptime unreachable => unreachable, else => unreachable };
        \\    const a = read(true);
        \\    const b = read(false);
        \\    return count * 100 + a * 10 + b;
        \\}
    , "start", 237);
}

test "unbraced if guards a catch switch and forwards distinct errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var trace: u32 = 0;
        \\fn attempt(n: u8) error{A,B,C}!void {
        \\    trace = trace * 10 + 2;
        \\    if (n == 1) return error.A;
        \\    if (n == 2) return error.B;
        \\    if (n == 3) return error.C;
        \\}
        \\fn run(enabled: bool, n: u8) error{C,Other,A}!void {
        \\    trace = 1;
        \\    if (enabled) attempt(n) catch |err| switch (err) {
        \\        error.B => return error.Other,
        \\        else => |e| return e,
        \\    };
        \\    trace = trace * 10 + 3;
        \\}
        \\export fn start() u8 {
        \\    run(false, 1) catch return 1;
        \\    if (trace != 13) return 2;
        \\    run(true, 0) catch return 3;
        \\    if (trace != 123) return 4;
        \\    if (run(true, 1)) return 5 else |e| if (e != error.A) return 6;
        \\    if (trace != 12) return 7;
        \\    if (run(true, 2)) return 8 else |e| if (e != error.Other) return 9;
        \\    if (trace != 12) return 10;
        \\    if (run(true, 3)) return 11 else |e| if (e != error.C) return 12;
        \\    if (trace != 12) return 13;
        \\    return 42;
        \\}
    , "start", 42);
}

test "catch switch binds the selected call's record and checks only its errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const File = struct { handle: u8 };
        \\const windows = false;
        \\fn open(n: u8) error{Missing,Denied,Canceled,Other}!File {
        \\    if (n == 0) return error.Missing;
        \\    if (n == 1) return error.Denied;
        \\    if (n == 2) return error.Canceled;
        \\    if (n == 3) return error.Other;
        \\    return .{ .handle = n };
        \\}
        \\fn lookup(n: u8) error{Unknown,Canceled,Failed}!u8 {
        \\    const file = (if (windows) @compileError("wrong arm") else open(n)) catch |err| switch (err) {
        \\        error.Missing, error.
    ;
    const tail =
        \\ => return error.Unknown,
        \\        error.Canceled => |e| return e,
        \\        else => { return error.Failed; },
        \\    };
        \\    return file.handle;
        \\}
        \\fn read(n: u8) u8 {
        \\    return lookup(n) catch |err| switch (err) {
        \\        error.Unknown => 1, error.Canceled => 4, error.Failed => 8,
        \\    };
        \\}
        \\export fn start() u8 { return read(0) + read(1) + read(2) + read(3) + read(28); }
    ;
    try tests.checkSource(&s, head ++ "Denied" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "NotThere" ++ tail, "start"));
}

test "a known successful pointer binding skips catch labels but keeps the call and its alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Info = struct { value: u8 };
        \\var info: Info = .{ .value = 40 };
        \\inline fn get() !*Info {
    ;
    const tail =
        \\    info.value += 1;
        \\    return &info;
        \\}
        \\export fn start() u8 {
        \\    const di = get() catch |err| switch (err) {
        \\        error.UnsupportedTarget => return 0,
        \\    };
        \\    di.value += 1;
        \\    return info.value;
        \\}
    ;
    try tests.checkSource(&s, head ++ "if (Info == void) return error.UnsupportedTarget;" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "if (info.value == 0) return error.Other;" ++ tail, "start"));
}

test "forwarding a catch switch pointer preserves its alias, identity and mutability" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Info = struct { value: u8 };
        \\const Other = struct { value: u8 };
        \\var info: Info = .{ .value = 40 };
        \\fn get(fail: bool) error{Missing}!*
    ;
    const middle =
        \\ { if (fail) return error.Missing; return &info; }
        \\fn bump(p: *
    ;
    const tail =
        \\) void { p.value += 1; }
        \\fn run(fail: bool) void {
        \\    const ptr = get(fail) catch |err| switch (err) { error.Missing => return };
        \\    bump(ptr);
        \\}
        \\export fn start() u8 { run(false); run(true); return info.value; }
    ;
    try tests.checkSource(&s, head ++ "Info" ++ middle ++ "Info" ++ tail, "start", 41);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const Info" ++ middle ++ "Info" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Info" ++ middle ++ "Other" ++ tail, "start"));
}

test "catch switch on a selected saved result does not repeat its call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn once(n: *u8) error{Bad}!u8 {
        \\    n.* += 1;
        \\    return n.*;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 20;
        \\    const saved = once(&n);
        \\    const x = (if (true) saved else @compileError("dead")) catch |e| switch (e) { error.Bad => return 0 };
        \\    return n + x;
        \\}
    , "start", 42);
}

test "returning a void catch switch runs defers on success and both error exits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const T = struct {
        \\    code: u8,
        \\    fn attempt(t: *T) error{Bad,Retry}!void {
        \\        if (t.code == 1) return error.Bad;
        \\        if (t.code == 2) return error.Retry;
        \\    }
        \\};
        \\fn lookup(t: *T, cause: ?error{Bad,Retry}) error{Failed,Retry}!void {
        \\    defer t.code += 1;
        \\    return t.attempt() catch |e| switch (e) {
        \\        error.Bad => switch (cause.?) {
        \\            error.Retry => |r| return r,
        \\            else => return error.Failed,
        \\        },
        \\        error.Retry => |err| return err,
        \\    };
        \\}
        \\fn read(n: u8) u8 {
        \\    var t = T{ .code = n };
        \\    lookup(&t, error.Bad) catch |err| switch (err) {
        \\        error.Failed => return t.code + 8,
        \\        error.Retry => return t.code + 27,
        \\    };
        \\    return t.code + 1;
        \\}
        \\export fn start() u8 {
        \\    if (read(0) != 2) return 0;
        \\    if (read(1) != 10) return 1;
        \\    return read(2);
        \\}
    ;
    try tests.checkSource(&s, source, "start", 30);
}

test "catch switch returns only the captured errors and resumes on handled errors and success" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn get(n: u8) error{A,B,C}!void {
        \\    if (n == 1) return error.A;
        \\    if (n == 2) return error.B;
        \\    if (n == 3) return error.C;
        \\}
        \\fn narrow(n: u8) error{C,A}!void {
        \\    get(n) catch |e| switch (e) { error.B => {}, else => |x| return x };
        \\}
        \\export fn start() u8 {
        \\    narrow(0) catch return 1;
        \\    narrow(2) catch return 2;
        \\    if (narrow(1)) return 3 else |e| if (e != error.A) return 4;
        \\    if (narrow(3)) return 5 else |e| if (e != error.C) return 6;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn get() error{A,B,C}!void { return error.A; }
        \\fn narrow() error{A}!void {
        \\    get() catch |e| switch (e) { error.A, error.C => |x| return x, else => {} };
        \\}
        \\export fn start() u8 { narrow() catch return 1; return 0; }
    , "start"));
}

test "nested catch switch forwards a narrowed error or resumes after the catch" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Cause = error{Other, Canceled};
        \\fn attempt(fail: bool) error{Failed}!void {
        \\    if (fail) return error.Failed;
        \\}
        \\fn run(fail: bool, cause: ?Cause, count: *u8) error{Canceled}!void {
        \\    attempt(fail) catch |err| switch (err) {
        \\        error.Failed => switch (cause.?) {
        \\            error.Canceled => |e| return e,
        \\            else => {},
        \\        },
        \\    };
        \\    count.* += 1;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 0;
        \\    run(false, null, &n) catch return 1;
        \\    run(true, error.Other, &n) catch return 2;
        \\    run(true, error.Canceled, &n) catch return 40 + n;
        \\    return 3;
        \\}
    , "start", 42);
}

test "catch switch joins assignments from live handlers and success only" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn attempt(n: u8) error{A,B,C}!void {
        \\    if (n == 1) return error.A;
        \\    if (n == 2) return error.B;
        \\    if (n == 3) return error.C;
        \\}
        \\fn run(n: u8) u8 {
        \\    var x: u8 = 1;
        \\    attempt(n) catch |err| switch (err) {
        \\        error.A => x = 4,
        \\        error.B => x = 8,
        \\        error.C => return 13,
        \\    };
        \\    return x * 2 + 1;
        \\}
        \\export fn start() u8 {
        \\    if (run(0) != 3 or run(1) != 9 or run(2) != 17) return 1;
        \\    return 29 + run(3);
        \\}
    , "start", 42);
}

test "optional error switch calls only the matching arm and continues" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var n: u8 = 0;
        \\fn bump() void { n += 40; }
        \\fn run(cause: ?error{Other, Canceled}) void {
        \\    if (cause) |err| {
        \\        switch (err) {
        \\            error.Canceled => bump(),
        \\            else => {},
        \\        }
        \\        n += 1;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    run(null);
        \\    run(error.Other);
        \\    run(error.Canceled);
        \\    return n;
        \\}
    , "start", 42);
}

test "a residual catch stores only the unhandled errors and unwinds once in reverse order" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn read(n: u8) error{Red, Skip, Blue}!u8 {
        \\    if (n == 1) return error.Red;
        \\    if (n == 2) return error.Skip;
        \\    if (n == 3) return error.Blue;
        \\    return 9;
        \\}
        \\fn write(w: *W, n: u8) error{Failed, Skip}!u8 {
        \\    defer w.count += 10;
        \\    const v = read(n) catch |err| switch (err) {
        \\        error.Skip => |e|
    ;
    const tail =
        \\        else => |e| {
        \\            errdefer w.count *= 2;
        \\            defer w.count += 2;
        \\            w.count += 1;
        \\            w.saved = e;
        \\            return error.Failed;
        \\        },
        \\    };
        \\    return v;
        \\}
        \\fn run(w: *W, n: u8) u8 {
        \\    return write(w, n) catch |e| switch (e) { error.Skip => 4, error.Failed => 5 };
        \\}
        \\export fn start() u8 {
        \\    var w: W = .{};
        \\    if (run(&w, 0) != 9 or w.count != 10 or w.saved != null) return 1;
        \\    if (run(&w, 1) != 5 or w.count != 36 or w.saved.? != error.Red) return 2;
        \\    if (run(&w, 2) != 4 or w.count != 46 or w.saved.? != error.Red) return 3;
        \\    if (run(&w, 3) != 5 or w.count != 108 or w.saved.? != error.Blue) return 4;
        \\    return 42;
        \\}
    ;
    const state = "const W = struct { saved: ?error{Blue, Red} = null, count: u8 = 0 };";
    try tests.checkSource(&s, state ++ head ++ " return e," ++ tail, "start", 42);
    try tests.checkSource(&s, state ++ head ++ " if (e == error.Skip) @as(u8, 4) else 31," ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin("const W = struct { saved: ?error{Red} = null, count: u8 = 0 };" ++ head ++ " return e," ++ tail, "start"));
}

test "catch switch runs stores before a bare return only on failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Full};
        \\fn attempt(n: u8) E!void { if (n == 0) return error.Full; }
        \\fn update(p: *u8, n: u8) void {
        \\    attempt(n) catch |e| switch (e) {
        \\        error.Full => { p.* = 4; return; },
        \\    };
        \\    p.* = 2;
        \\}
        \\export fn start() u8 {
        \\    var x: u8 = 0;
        \\    update(&x, 0);
        \\    const first = x;
        \\    update(&x, 1);
        \\    return first * 10 + x;
        \\}
    , "start", 42);
}

test "returned void catch unreachable traps only on failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn attempt(p: *u8, fail: bool) error{Busy}!void {
        \\    p.* += 2;
        \\    if (fail) return error.Busy;
        \\}
        \\fn wait(p: *u8, fail: bool) void {
        \\    defer p.* *= 3;
        \\    return attempt(p, fail) catch unreachable;
        \\}
        \\fn run(fail: bool) u8 {
        \\    var n: u8 = 5;
        \\    wait(&n, fail);
        \\    return n;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { return run(false); }", "start", 21);
    try tests.checkSource(&s, source ++ "export fn start() u8 { return run(true); }", "start", error.ReachedUnreachable);
}

test "catch switch runs a guarded return before the prong's final value return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(n: u8) error{Empty, Bad}!u8 {
        \\    if (n < 2) return error.Empty;
        \\    if (n == 2) return error.Bad;
        \\    return n;
        \\}
        \\fn parse(n: u8) error{Bad}!u8 {
        \\    const x = read(n) catch |err| switch (err) {
        \\        error.Empty => {
        \\            const remaining = n + 1;
        \\            if (remaining == 1) return 10;
        \\            return remaining;
        \\        },
        \\        else => |e| return e,
        \\    };
        \\    return x + 1;
        \\}
        \\fn probe(n: u8) u8 { return parse(n) catch return 26; }
        \\export fn start() u8 { return probe(0) + probe(1) + probe(2) + probe(3); }
    , "start", 42);
}

test "returning a caught void call runs the handler before the outer defers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn attempt(p: *u8, fail: bool) error{Busy}!void {
        \\    p.* += 1;
        \\    if (fail) return error.Busy;
        \\    p.* += 1;
        \\}
        \\fn ignore(p: *u8, fail: bool) void {
        \\    defer p.* += 3;
        \\    defer p.* *= 10;
        \\    return attempt(p, fail) catch {};
        \\}
        \\fn finish(p: *u8) void { p.* += 2; }
        \\fn recover(p: *u8, fail: bool) error{Other}!void {
        \\    errdefer p.* = 99;
        \\    defer p.* *= 10;
        \\    return attempt(p, fail) catch { defer finish(p); p.* *= 3; };
        \\}
        \\export fn start() u8 {
        \\    var a: u8 = 0;
        \\    var b: u8 = 0;
        \\    var c: u8 = 0;
        \\    var d: u8 = 0;
        \\    ignore(&a, false);
        \\    ignore(&b, true);
        \\    recover(&c, false) catch return 1;
        \\    recover(&d, true) catch return 2;
        \\    if (a != 23 or b != 13 or c != 20) return 0;
        \\    return d;
        \\}
    , "start", 50);
}

test "a nested catch leaves the enclosing return cleanup for its own exit" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(n: u8) error{Empty}!u8 {
        \\    if (n == 0) return error.Empty;
        \\    return n;
        \\}
        \\fn log(e: error{Empty}) error{Bad}!void {
        \\    if (e == error.Empty) return error.Bad;
        \\}
        \\fn parse(n: u8, p: *u8) error{Empty}!u8 {
        \\    defer p.* += 10;
        \\    return read(n) catch |err| {
        \\        log(err) catch |e| { if (e == error.Bad) p.* += 1; };
        \\        return 3;
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var x: u8 = 0;
        \\    const a = parse(0, &x) catch return 1;
        \\    const b = parse(18, &x) catch return 2;
        \\    return a + b + x;
        \\}
    , "start", 42);
}

test "explicit catch exits and the success payload each run the outer defer once" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(n: u8) error{Empty}!u8 {
        \\    if (n == 0) return error.Empty;
        \\    return n;
        \\}
        \\fn parse(n: u8, p: *u8) error{Empty}!u8 {
        \\    defer p.* += 10;
        \\    return read(n) catch |err| switch (err) {
        \\        error.Empty => { p.* += 1; return 3; },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var x: u8 = 0;
        \\    const a = parse(0, &x) catch return 1;
        \\    const b = parse(18, &x) catch return 2;
        \\    return a + b + x;
        \\}
    , "start", 42);
}

test "a labeled orelse returns on success and joins the captured error with the cached one" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { saved: ?error{Busy, Lost} = null, calls: u8 = 0 };
        \\fn attempt(r: *R, x: u8) error{Lost, Busy}!void {
        \\    r.calls += 1;
        \\    if (x == 1) return error.Lost;
        \\    if (x == 2) return error.Busy;
        \\}
        \\fn run(r: *R, x: u8) error{Other, Lost, Busy}!void {
        \\    const saved = r.saved orelse fallback: {
        \\        if (attempt(r, x)) |_| {
        \\            r.calls += 10;
        \\            return;
        \\        } else |err| {
        \\            r.saved = err;
        \\            break :fallback err;
        \\        }
        \\    };
        \\    return saved;
        \\}
        \\fn code(r: *R, x: u8) u8 {
        \\    run(r, x) catch |err| return if (err == error.Lost) 2 else 3;
        \\    return 1;
        \\}
        \\export fn start() u8 {
        \\    var r = R{};
        \\    if (code(&r, 0) != 1 or r.calls != 11) return 1;
        \\    if (code(&r, 1) != 2 or r.saved.? != error.Lost) return 2;
        \\    if (code(&r, 2) != 2 or r.calls != 12) return 3;
        \\    r.saved = null;
        \\    if (code(&r, 2) != 3 or r.calls != 13) return 4;
        \\    return 0;
        \\}
    , "start", 0);
}

test "a fallback joins scalar writes and a new error name before a mutable orelse guard" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { saved: ?error{Old} = null };
        \\fn amount(x: u8) ?u8 { if (x == 0) return null; return x; }
        \\fn run(r: *R, x: u8) error{New, Old}!u8 {
        \\    var n: u8 = 5;
        \\    const saved = r.saved orelse fallback: {
        \\        n += 11;
        \\        break :fallback error.New;
        \\    };
        \\    var remaining = amount(x) orelse return saved;
        \\    remaining += n;
        \\    return remaining;
        \\}
        \\fn code(r: *R, x: u8) u8 {
        \\    return run(r, x) catch |err| return if (err == error.New) 2 else 3;
        \\}
        \\export fn start() u8 {
        \\    var r = R{};
        \\    if (code(&r, 0) != 2) return 1;
        \\    if (code(&r, 1) != 17) return 2;
        \\    r.saved = error.Old;
        \\    if (code(&r, 0) != 3) return 3;
        \\    if (code(&r, 1) != 6) return 4;
        \\    return 0;
        \\}
    , "start", 0);
}

test "a final noreturn call leaves the earlier defer switch arm live" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = enum { running, completed, detached };
        \\var calls: u8 = 0;
        \\fn stop() noreturn { unreachable; }
        \\fn swap(state: State) State { calls += 1; return state; }
        \\fn run(state: State) u8 {
        \\    defer switch (swap(state)) {
        \\        .running => {},
        \\        .completed => unreachable,
        \\        .detached => stop(),
        \\    };
        \\    return calls;
        \\}
        \\export fn start() u8 {
        \\    if (run(.running) != 0) return 9;
        \\    return calls;
        \\}
    , "start", 1);
}

test "defer switch evaluates its operand once in cleanup order on both exits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const State = enum { running, completed, detached };
        \\var trace: u8 = 0;
        \\fn mark(n: u8) void { trace = trace * 4 + n; }
        \\fn swap(state: State) State { mark(2); return state; }
        \\fn check(fail: bool) error{Closed}!void {
        \\    mark(1);
        \\    if (fail) return error.Closed;
        \\}
        \\fn run(state: State, fail: bool) error{Closed}!void {
        \\    defer mark(1);
        \\    defer switch (swap(state)) {
        \\        .running => {},
    ;
    const tail =
        \\        .detached => mark(3),
        \\    };
        \\    errdefer mark(3);
        \\    return check(fail);
        \\}
        \\export fn start() u8 {
        \\    run(.detached, false) catch return 1;
        \\    if (trace != 109) return 2;
        \\    trace = 0;
        \\    run(.running, true) catch return trace;
        \\    return 3;
        \\}
    ;
    try tests.checkSource(&s, head ++ ".completed => unreachable," ++ tail, "start", 121);
    try testing.expectError(error.MissingSwitchCase, s.begin(head ++ tail, "start"));
}

test "a deferred switch observes later cleanup writes before early returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = union(enum) { save, drop, invalid };
        \\const State = struct {
        \\    save: bool, trace: u8,
        \\    fn mode(s: *State) Mode { return if (s.save) .save else .drop; }
        \\    fn mark(s: *State, n: u8) void { s.trace = s.trace * 10 + n; }
        \\};
        \\fn run(s: *State, active: bool, fail: bool) error{Stop}!void {
        \\    defer s.mark(4);
        \\    if (active) {
        \\        defer switch (s.mode()) {
        \\            .save => s.trace = s.trace * 10 + 2,
        \\            .drop => s.mark(3),
        \\            .invalid => unreachable,
        \\        };
        \\        defer s.mark(1);
        \\        defer s.save = fail;
        \\        if (fail) return error.Stop;
        \\        return;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var s = State{ .save = true, .trace = 0 };
        \\    run(&s, true, false) catch return 1;
        \\    if (s.trace != 134) return 2;
        \\    s.trace = 0;
        \\    if (run(&s, true, true)) |_| return 3 else |_| {}
        \\    return s.trace;
        \\}
    , "start", 124);
}

test "a scoped defer selects a call or field stores on success and early error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = struct { keep: bool, value: u8, saved: bool };
        \\fn close(s: *State) void { s.value += 3; }
        \\fn run(s: *State, active: bool, fail: bool) error{Stop}!void {
        \\    if (active) {
        \\        defer if (!s.keep) close(s) else {
        \\            s.value += 7;
        \\            s.saved = true;
        \\        };
        \\        if (fail) return error.Stop;
        \\    }
        \\    s.value *= 2;
        \\}
        \\export fn start() u8 {
        \\    var s = State{ .keep = false, .value = 1, .saved = false };
        \\    run(&s, true, false) catch return 1;
        \\    if (s.value != 8 or s.saved) return 2;
        \\    if (run(&s, true, true)) |_| return 3 else |_| {}
        \\    if (s.value != 11 or s.saved) return 4;
        \\    s.keep = true;
        \\    run(&s, true, false) catch return 5;
        \\    if (s.value != 36 or !s.saved) return 6;
        \\    s.saved = false;
        \\    if (run(&s, true, true)) |_| return 7 else |_| {}
        \\    if (!s.saved) return 8;
        \\    return s.value;
        \\}
    , "start", 43);
}

test "scoped errdefer iterates the filled prefix only on failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var trace: u8 = 0;
        \\fn mark(n: u8) void { trace = trace * 4 + n; }
        \\fn run(xs: []const u8, fail: bool) error{Closed}!void {
        \\    if (xs.len >= 2) {
        \\        var filled: usize = 0;
        \\        errdefer {
        \\            for (xs[0..filled]) |x| mark(x);
        \\            mark(3);
        \\        }
        \\        filled = 2;
        \\        if (fail) return error.Closed;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const xs = [_]u8{ 1, 2, 1 };
        \\    run(&xs, false) catch return 1;
        \\    if (trace != 0) return 2;
        \\    run(&xs, true) catch return trace;
        \\    return 3;
        \\}
    , "start", 27);
}

test "errdefer if evaluates the guard on failure in cleanup order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var trace: u8 = 0;
        \\fn mark(n: u8) void { trace = trace * 4 + n; }
        \\fn active(enabled: bool) bool { mark(2); return enabled; }
        \\fn check(fail: bool) error{Closed}!void { if (fail) return error.Closed; }
        \\fn run(enabled: bool, fail: bool) error{Closed}!void {
        \\    defer mark(1);
        \\    errdefer if (active(enabled)) { mark(3); };
        \\    defer mark(1);
        \\    try check(fail);
        \\}
        \\export fn start() u8 {
        \\    run(true, false) catch return 1;
        \\    if (trace != 5) return 2;
        \\    trace = 0;
        \\    run(false, true) catch {};
        \\    if (trace != 25) return 3;
        \\    trace = 0;
        \\    run(true, true) catch {};
        \\    return trace;
        \\}
    , "start", 109);
}

test "return orelse unwinds only the selected path and forwards captured errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\const E = error{Busy, Closed};
        \\const R = struct { saved: ?E = null };
        \\var trace: u8 = 0;
        \\fn mark(n: u8) void { trace = trace * 4 + n; }
        \\fn cached(n: u8) ?u8 { if (n == 0) return 42; return null; }
        \\fn fetch(n: u8) error{Closed}!u8 { if (n == 2) return error.Closed; return 23; }
        \\fn get(r: *R, n: u8) E!u8 {
        \\    defer mark(1);
        \\    errdefer mark(2);
        \\    return cached(n) orelse {
        \\        defer mark(3);
        \\        errdefer mark(1);
        \\        if (r.saved) |err| return err;
        \\        if (fetch(n)) |value| {
        \\            return value;
        \\        } else |err| {
        \\            r.saved = err;
        \\            return err;
        \\        }
        \\    };
        \\}
        \\fn probe(n: u8) u8 {
        \\    trace = 0;
        \\    var r: R = .{};
        \\    if (n < 2) r.saved = error.Busy;
        \\    const val = get(&r, n) catch |err| return if (err == error.Busy) 17 else 9;
        \\    return val;
        \\}
        \\export fn start() u8 {
        \\    if (probe(0) != 42 or trace != 1) return 1;
        \\    if (probe(1) != 17 or trace != 121) return 2;
        \\    if (probe(2) != 9 or trace != 121) return 3;
        \\    if (probe(3) != 23 or trace != 13) return 4;
        \\    return 0;
        \\}
    , "start");
    var frames: [4]ir.Frame = undefined;
    var scratch: [256]u64 = undefined;
    var cells: [64]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "start", &mem);
    try testing.expectEqual(0, try graph.execute(&.{}, &frames, &scratch, .{ .blocks = 128 }, &mem));
}

test "optional error fields rebind qualified names in globals and imported values" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const Self = @This();
        \\const R = @import("state.zig");
        \\saved: ?api.worker.Failure,
        \\var state: Self = .{ .saved = error.Busy };
        \\export fn start() u8 {
        \\    var r = R{};
        \\    if (r.saved != null or state.saved.? != error.Busy) return 1;
        \\    r.saved = state.saved;
        \\    state.saved = null;
        \\    if (state.saved != null or r.saved.? != error.Busy) return 2;
        \\    r.saved = error.Lost;
        \\    return if (r.saved.? == error.Lost) 42 else 3;
        \\}
        },
        .{ .path = "state.zig", .bytes = "const E = @import(\"api.zig\").worker.Failure; saved: ?E = null," },
        .{ .path = "api.zig", .bytes = "pub const worker = @import(\"worker.zig\");" },
        .{ .path = "worker.zig", .bytes = "pub const Failure = error{Busy, Lost};" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[3].bytes = "pub const Failure = error{Lost, Busy};";
    try tests.checkFiles(&s, &files, "start", 42);
    files[3].bytes = "pub const Failure = error{Busy};";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[3].bytes = "pub const Failure = error{Lost};";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[3].bytes = "pub const Failure = error{Busy} || error{Lost};";
    try tests.checkFiles(&s, &files, "start", 42);
}

test "projected optional error fields rebind imported members across edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const R = @import("state.zig");
        \\const Ops = struct { probe: *const fn (*R, u8) u8 };
        \\fn ops() Ops { return .{ .probe = probe }; }
        \\export fn start() u8 { const o = ops(); _ = o; return 37; }
        \\fn probe(r: *R, op: u8) u8 {
        \\    if (op == 1) r.saved = error.Busy;
        \\    if (op == 2) r.saved = null;
        \\    const n = read(r) catch |err| return if (err == error.Busy) 17 else 1;
        \\    return @intCast(n);
        \\}
        \\inline fn read(r: *R) R.Failure!u64 {
        \\    if (r.saved) |err| return err;
        \\    return 42;
        \\}
        },
        .{ .path = "state.zig", .bytes =
        \\const File = @import("file.zig");
        \\pub const Failure = File.Failure || error{Closed};
        \\ctx: ?*anyopaque,
        \\saved: ?Failure = null,
        },
        .{ .path = "file.zig", .bytes = "" },
    };
    const R = struct { ctx: ?*anyopaque, saved: ?error{ Busy, Closed } };
    for ([_][:0]const u8{ "pub const Failure = error{Busy};", "pub const Failure = error{Closed, Busy};" }) |source| {
        files[2].bytes = source;
        try s.beginFiles(&files, "start");
        const unit = s.state.building.units.get("root.zig:probe").?;
        try testing.expect(unit.state == .ready);
        var cells: [@sizeOf(R) + @sizeOf(u64)]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const ptr = try mem.alloc(@sizeOf(R), @alignOf(R));
        const address = ptr + @offsetOf(R, "saved");
        try mem.store(address, 2, 0);
        var scratch: [64]u64 = undefined;
        const replay = try unit.state.ready.prepareReplay();
        for ([_]u8{ 0, 1, 0, 2, 0 }, [_]u8{ 42, 17, 17, 42, 42 }) |op, expected| {
            // Share the record cells, reset the out slot for each call.
            var frame = mem;
            try testing.expectEqual(expected, try replay.executeMemory(&.{ ptr, op }, &.{}, &scratch, 16, &frame, &.{}));
            try testing.expectEqual(expected == 42, try mem.load(address, 2) == 0);
        }
        try s.generate();
        heap.allocator().free(try s.finish());
    }
    files[2].bytes = "pub const Failure = error{Lost};";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "optional error fields retain names through edits and wider returns" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const body =
        \\const R = struct { tag: u8, saved: ?E = null, other: ?error{Busy, Lost} };
        \\fn read(r: *R) error{Absent, Busy, Lost, Other}!u64 {
        \\    if (r.saved) |err| return err;
        \\    return 17;
        \\}
        \\export fn start() u8 {
        \\    var r = R{ .tag = 42, .other = error.Lost };
        \\    if (r.saved != null or r.other == null) return 1;
        \\    const n = read(&r) catch return 2;
        \\    if (n != 17) return 3;
        \\    if (r.other) |err| r.saved = err;
        \\    r.other = null;
        \\    if (r.other != null or r.saved.? != error.Lost) return 4;
        \\    r.saved = error.Busy;
        \\    _ = read(&r) catch |err| {
        \\        if (err != error.Busy) return 5;
        \\        return r.tag;
        \\    };
        \\    return 6;
        \\}
    ;
    const first = "const E = error{Lost, Busy};\n" ++ body;
    try tests.checkSource(&s, first, "start", 42);
    try tests.checkSource(&s, "const E = error{Lost} || error{Busy};\n" ++ body, "start", 42);
    try testing.expect(s.committed.?.reused > 0);
    try tests.checkSource(&s, "const E = error{Busy, Lost};\n" ++ body, "start", 42);
    try testing.expectEqual(0, s.committed.?.reused);
    try tests.checkSource(&s, "const E = error{Other, Busy, Lost};\n" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin("const E = error{Lost};\n" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("const E = error{Lost, Busy, Extra};\n" ++ body, "start"));
    try tests.checkSource(&s, first, "start", 42);
}

test "optional error fields use Zig layout and preserve a caught error through a pointer" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const types =
        \\const E = error{Busy} || error{Lost};
        \\const R = struct { tag: u8, saved: ?E = null, other: ?error{Busy} = null };
    ;
    const R = struct { tag: u8, saved: ?error{ Busy, Lost }, other: ?error{Busy} };
    try tests.checkSource(&s, types ++
        \\export fn start() usize {
        \\    return @sizeOf(R)*10000 + @alignOf(R)*1000 + @offsetOf(R,"tag")*100 + @offsetOf(R,"saved")*10 + @offsetOf(R,"other");
        \\}
    , "start", @sizeOf(R) * 10000 + @alignOf(R) * 1000 + @offsetOf(R, "tag") * 100 + @offsetOf(R, "saved") * 10 + @offsetOf(R, "other"));
    const source = types ++
        \\fn fail() error{Lost}!u8 { return error.Lost; }
        \\fn save(r: *R) E!u8 {
        \\    _ = fail() catch |err| {
        \\        r.saved = err;
        \\        return err;
        \\    };
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    var r = R{ .tag = 42 };
        \\    _ = save(&r) catch |err| {
        \\        if (err != error.Lost or r.saved.? != error.Lost) return 1;
        \\        return r.tag;
        \\    };
        \\    return 2;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    try tests.checkSource(&s, types ++
        \\export fn start() u8 {
        \\    var r = R{ .tag = 42, .saved = error.Lost };
        \\    r.saved = null;
        \\    if (r.saved.? == error.Lost) return 1;
        \\    return 2;
        \\}
    , "start", error.ReachedUnreachable);
}

test "a caught slice assignment runs cleanup without replacing the destination on error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(buf: []u8, fail: bool) ![]u8 {
        \\    if (fail) return error.Stop;
        \\    return buf;
        \\}
        \\const Slot = struct { data: []const u8 };
        \\fn put(out: *Slot, buf: []u8, fail: bool, count: *u8) !void {
        \\    errdefer count.* += 10;
        \\    out.data = get(buf, fail) catch |err| {
        \\        count.* += 1;
        \\        return err;
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 31, 9 };
        \\    var out = Slot{ .data = "old" };
        \\    var count: u8 = 0;
        \\    put(&out, &buf, true, &count) catch |err| {
        \\        if (err != error.Stop or out.data.len != 3) return 1;
        \\    };
        \\    put(&out, &buf, false, &count) catch return 2;
        \\    return count + out.data[0];
        \\}
    , "start", 42);
}

test "loop subtraction keeps the previous value when a captured catch returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn step(n: u8) error{Stop}!u8 {
        \\    if (n == 2) return error.Stop;
        \\    return 3;
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 8;
        \\    while (n > 0) {
        \\        n -= step(n) catch |err| {
        \\            if (err != error.Stop) return 1;
        \\            return n + 40;
        \\        };
        \\    }
        \\    return 0;
        \\}
    , "start", 42);
}

test "a captured catch in a nested loop assignment returns the count before the failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Failure = error{Closed, Full};
        \\fn send(n: usize, stop: usize) Failure!usize {
        \\    if (n == stop) return error.Full;
        \\    if (n > stop) return error.Closed;
        \\    return 7;
        \\}
        \\fn batch(stop: usize) struct { ?Failure, usize } {
        \\    var i: usize = 0;
        \\    while (i != 21) {
        \\        if (true) {
        \\            i += send(i, stop) catch |err| return .{ err, i };
        \\            continue;
        \\        }
        \\        i += 1;
        \\    }
        \\    return .{ null, i };
        \\}
        \\export fn start() u8 {
        \\    const a, const x = batch(14);
        \\    const b, const y = batch(5);
        \\    const c, const z = batch(21);
        \\    if (a.? != error.Full or b.? != error.Closed or c != null) return 1;
        \\    if (x != 14 or y != 7 or z != 21) return 2;
        \\    return @intCast(x + y + z);
        \\}
    , "start", 42);
}

test "a catch switch breaks before the compound assignment and forwards other errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn next(n: usize, fail: bool) error{End, Failed}!usize {
        \\    if (n < 7) return 3;
        \\    if (fail) return error.Failed;
        \\    return error.End;
        \\}
        \\fn sum(fail: bool) error{Failed}!usize {
        \\    var n: usize = 2;
        \\    while (true) {
        \\        n += next(n, fail) catch |err| switch (err) {
        \\            error.End => break,
        \\            else => |e| return e,
        \\        };
        \\    }
        \\    return n + 1;
        \\}
        \\export fn start() u8 {
        \\    const n = sum(false) catch return 1;
        \\    if (n != 9) return 2;
        \\    _ = sum(true) catch return 42;
        \\    return 3;
        \\}
    , "start", 42);
}

test "short reads replace the slice descriptor and accumulate only successful calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(
        \\const Reader = struct { calls: usize, fail: bool };
        \\fn next(r: *Reader, data: [][]u8) error{Failed, End}!usize {
        \\    r.calls += 1;
        \\    if (r.calls == 3) {
        \\        if (r.fail) return error.Failed;
        \\        return error.End;
        \\    }
        \\    data[0][0] = @intCast(data[0].len + 10);
        \\    return 1;
        \\}
        \\fn fill(r: *Reader, buffer: []u8) error{Failed}!usize {
        \\    if (buffer.len == 0) {
        \\        @branchHint(.likely);
        \\        return 0;
        \\    }
        \\    var i: usize = 0;
        \\    var data: [1][]u8 = undefined;
        \\    while (true) {
        \\        data[0] = buffer[i..];
        \\        i += next(r, &data) catch |err| switch (err) {
        \\            error.End => return i,
        \\            error.Failed => |e| return e,
        \\        };
        \\        if (i == buffer.len) return i;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var buf = [3]u8{ 1, 2, 3 };
        \\    var r = Reader{ .calls = 0, .fail = false };
        \\    const n = fill(&r, &buf) catch return 1;
        \\    if (n != 2 or r.calls != 3 or buf[0] != 13 or buf[1] != 12 or buf[2] != 3) return 2;
        \\    var bad = Reader{ .calls = 0, .fail = true };
        \\    const m = fill(&bad, &buf) catch return 42;
        \\    return @intCast(m);
        \\}
    , "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "void error while polls on continue, skips the handler on break and handles exhaustion once" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn next(n: *u8, fail: u8) error{Done}!void {
        \\    n.* += 1;
        \\    if (n.* == fail) return error.Done;
        \\}
        \\fn wait(n: *u8, fail: u8) error{Done}!void {
        \\    while (next(n, fail)) {
        \\        switch (n.*) { 1 => continue, 2 => break, else => unreachable }
        \\    } else |err| switch (err) {
        \\        error.Done => { n.* += 10; return error.Done; },
        \\    }
        \\    n.* += 20;
        \\}
        \\fn check(fail: u8) u8 {
        \\    var n: u8 = 0;
        \\    wait(&n, fail) catch return n + 100;
        \\    return n;
        \\}
        \\fn arm(fail: u8) u8 {
        \\    var n: u8 = 0;
        \\    switch (fail) {
        \\        0 => {},
        \\        else => while (next(&n, fail)) {
        \\            switch (n) { 1 => continue, 2 => break, else => unreachable }
        \\        } else |err| switch (err) {
        \\            error.Done => { n += 10; },
        \\        },
        \\    }
        \\    return n + 20;
        \\}
        \\export fn start() u8 {
        \\    if (check(1) != 111 or check(2) != 112 or check(3) != 22) return 1;
        \\    return 42;
        \\}
        \\export fn nested() u8 {
        \\    if (arm(0) != 20 or arm(1) != 31 or arm(2) != 32 or arm(3) != 22) return 2;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    try tests.checkSource(&s, source, "nested", 42);
}

test "error while cannot implicitly discard a nonvoid payload on repeat" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, s.begin(
        \\fn next() error{Done}!u8 { return 1; }
        \\var x: u8 = 2;
        \\export fn start() u8 {
        \\    while (next()) { if (x == 2) break; } else |_| {}
        \\    return 0;
        \\}
    , "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("error union payload is ignored", d.reason.lowering);
    try testing.expectEqualStrings("payload value can be explicitly ignored with '|_|'", d.notes[0].message);
    try testing.expectEqual(d.location, d.notes[0].location);
    try tests.checkSource(&s,
        \\fn next() error{Done}!u8 { return error.Done; }
        \\export fn start() u8 {
        \\    while (next()) |_| {} else |_| {}
        \\    return 42;
        \\}
    , "start", 42);
}

test "terminal error while switch runs prong effects and forwards grouped errors by name" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn next(n: *u8, kind: u8) error{A, B, C}!u8 {
        \\    n.* += 1;
        \\    if (n.* == 1) return 3;
        \\    if (kind == 0) return error.A;
        \\    if (kind == 1) return error.B;
        \\    return error.C;
        \\}
        \\fn run(n: *u8, kind: u8) error{C, D, B}!u8 {
        \\    errdefer n.* += 1;
        \\    while (next(n, kind)) |v| {
        \\        n.* += v;
        \\    } else |err| switch (err) {
        \\        error.A => { n.* += 4; return error.D; },
        \\        error.B, error.C => |e| return e,
        \\    }
        \\}
        \\fn check(kind: u8) u8 {
        \\    var n: u8 = 0;
        \\    _ = run(&n, kind) catch |e| return if (e == error.D) n else if (e == error.B) n + 7 else n + 13;
        \\    return 0;
        \\}
        \\export fn main() u8 {
        \\    if (check(0) != 10) return 1;
        \\    if (check(1) != 13) return 2;
        \\    if (check(2) != 19) return 3;
        \\    return 42;
        \\}
    , "main", 42);
}

test "error while polls once per step and only handles exhaustion" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try s.begin(
        \\var calls: u8 = 0;
        \\fn next(limit: u8, kind: u8) error{Done, Short}!u8 {
        \\    const i = calls;
        \\    calls += 1;
        \\    if (i < limit) return i;
        \\    if (kind == 0) return error.Done;
        \\    return error.Short;
        \\}
        \\export fn probe(limit: u8, stop: u8, kind: u8) u16 {
        \\    calls = 0;
        \\    var sum: u16 = 0;
        \\    while (next(limit, kind)) |v| : (sum += 10) {
        \\        if (v == stop) break;
        \\        if (v == 2) continue;
        \\        sum += v;
        \\    } else |err| switch (err) {
        \\        error.Done => sum += 100,
        \\        error.Short => sum += 200,
        \\    }
        \\    return sum + calls;
        \\}
        \\export fn start() u8 { return @truncate(probe(4, 5, 0)); }
    , "start");
    var frames: [2]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [32]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    for (0..7) |limit| for (0..8) |stop| for (0..2) |kind| {
        const steps = @min(limit, stop);
        var expected = 11 * steps + 1;
        for (0..steps) |i| if (i != 2) {
            expected += i;
        };
        if (limit <= stop) expected += 100 * (kind + 1);
        try testing.expectEqual(expected, try graph.execute(&.{ limit, stop, kind }, &frames, &scratch, .{ .blocks = 256 }, &mem));
    };
}

test "while captures the poll once and evaluates the fallback only on exhaustion across edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head =
        \\var calls: u8 = undefined;
        \\var exits: u8 = 0;
        \\fn exhausted() u8 { exits += 1; return 9; }
        \\fn next(limit: u8)
    ;
    const body =
        \\    return i;
        \\}
        \\fn probe(limit: u8, stop: u8) u32 {
        \\    calls = 0;
        \\    var steps: u32 = 0;
        \\    var sum: u32 = 0;
        \\    const found = while (next(limit)) |v| : (steps += 1) {
        \\        if (v == stop) break v;
        \\        if (v == 1) continue;
        \\        sum += v;
        \\    } else
    ;
    const tail =
        \\    return sum * 10000 + steps * 1000 + @as(u32, calls) * 100 + @as(u32, exits) * 10 + found;
        \\}
    ;
    const handler = " |err| if (err == error.End) exhausted() else @as(u8, 8);";
    inline for (.{
        .{ "anyerror!u8", "error.End", " |_| exhausted();", 10 + 9 },
        .{ "?u8", "null", " exhausted();", 10 + 9 },
        .{ "error{End,Other}!u8", "error.End", handler, 10 + 9 },
        .{ "error{End,Other}!u8", "error.Other", handler, 8 },
    }) |form| {
        const ty, const end, const fallback, const exhausted = form;
        const source = head ++ ty ++ " { const i = calls; calls += 1; if (i == limit) return " ++ end ++ ";" ++ body ++ fallback ++ tail;
        inline for (.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 2 }, .{ 4, 4 } }, 0..) |case, j| {
            const limit, const stop = case;
            const steps = @min(limit, stop);
            var sum: usize = 0;
            for (0..steps) |i| if (i != 1) {
                sum += i;
            };
            // One extra poll observes the break payload or exhaustion.
            const expected = sum * 10000 + steps * 1000 + (steps + 1) * 100 + (if (stop < limit) stop else exhausted);
            const entry = std.fmt.comptimePrint("export fn start() u32 {{ return probe({d}, {d}); }}", .{ limit, stop });
            try tests.checkSource(&s, source ++ entry, "start", expected);
            // An open error set expands next into probe to discover names.
            const reused: usize = if (std.mem.eql(u8, ty, "anyerror!u8")) 1 else 3;
            if (j != 0) try testing.expectEqual(reused, s.committed.?.reused);
        }
    }
}

test "catch break preserves the previous assignment and skips the loop step" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn dec(x: u8) error{End}!u8 {
        \\    if (x == 2) return error.End;
        \\    return x - 1;
        \\}
        \\export fn start() u8 {
        \\    var x: u8 = 6;
        \\    var steps: u8 = 0;
        \\    while (steps < 8) : (steps += 1) {
        \\        x = dec(x) catch break;
        \\    }
        \\    return steps * 10 + x;
        \\}
    , "start", 42);
}

test "slice call arguments skip the call on continue and skip the step on break" {
    inline for (.{ "continue", "break" }, .{ 34, 12 }) |jump, expected| {
        var s = Session.init(gpa);
        defer s.deinit();
        try tests.checkSource(&s,
            \\fn pick(i: u8) ?[]const u8 {
            \\    if (i == 1) return null;
            \\    return "ok";
            \\}
            \\fn size(s: []const u8) u8 { return @intCast(s.len); }
            \\export fn start() u8 {
            \\    var i: u8 = 0;
            \\    var n: u8 = 0;
            \\    while (i < 3) : (i += 1) {
            \\        n += size(pick(i) orelse
        ++ " " ++ jump ++
            \\);
            \\    }
            \\    return i * 10 + n;
            \\}
        , "start", expected);
    }
}

test "unbraced try guards preserve C integer types and propagate only taken errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime U: type, x: anytype) !void {
        \\    if (@TypeOf(@abs(x)) != U) @compileError("wrong magnitude type");
        \\    if (@abs(x) != 1) return error.Wrong;
        \\}
        \\fn run(enabled: bool, x: c_longlong) !u8 {
        \\    if (!@import("builtin").cpu.arch.isSpirV()) try check(c_ulong, @as(c_ulong, 1));
        \\    if (enabled) try check(c_ulonglong, x);
        \\    return 3;
        \\}
        \\export fn start() u8 {
        \\    const a = run(false, -2) catch return 1;
        \\    const b = run(true, -1) catch return 2;
        \\    return a + b + (run(true, -2) catch 36);
        \\}
    , "start", 42);
}

test "anytype forwards a saved inferred byte error union alongside anyerror" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(n: u8) !u8 {
        \\    if (n == 0) return error.Short;
        \\    if (n == 1) return error.Empty;
        \\    return n;
        \\}
        \\fn check(expected: anyerror, result: anytype) !void {
        \\    if (result) |n| {
        \\        if (n == 37) return error.Found;
        \\        return error.BadByte;
        \\    } else |err| {
        \\        if (expected != err) return error.Wrong;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const short = read(0);
        \\    const bad = read(1);
        \\    const good = read(37);
        \\    check(error.Short, short) catch return 5;
        \\    check(error.Empty, bad) catch return 1;
        \\    check(error.Other, bad) catch |err| {
        \\        if (err != error.Wrong) return 2;
        \\        check(error.Empty, good) catch |e| return if (e == error.Found) 42 else 3;
        \\    };
        \\    return 4;
        \\}
    , "start", 42);
}

test "a fixed anyerror parameter keeps its identity across calls to one generic instance" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(expected: anyerror, n: anytype) u8 {
        \\    if (expected != error.Empty) return 7;
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    return check(error.Empty, @as(u8, 3)) * 10 + check(error.Short, @as(u8, 5));
        \\}
    , "start", 37);
}

test "catch continue leaves the iteration before stepping and skips later defers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var events: u32 = 0;
        \\fn mark(id: u32) u32 { events = events * 10 + id; return events; }
        \\fn read(i: u32) !u32 {
        \\    if (i == 2) return error.Skip;
        \\    return i + 4;
        \\}
        \\fn work() u32 {
        \\    defer _ = mark(9);
        \\    var sum: u32 = 0;
        \\    var i: u32 = 1;
        \\    while (i <= 3) : (i += 1) {
        \\        defer _ = mark(i);
        \\        sum += 1;
        \\        const n = read(i) catch continue;
        \\        defer _ = mark(n);
        \\        sum += n;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 {
        \\    if (work() != 15) return 0;
        \\    return @intFromBool(events == 512739);
        \\}
    , "start", 1);
}

test "error union if evaluates once and continues a while with the success arm's writes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var calls: u8 = 0;
        \\fn read(i: u8) !u8 {
        \\    calls += 1;
        \\    if (i == 1) return error.Skip;
        \\    return i + 3;
        \\}
        \\export fn start() u8 {
        \\    var sum: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (i < 3) : (i += 1) {
        \\        if (read(i)) |n| {
        \\            sum += n;
        \\            continue;
        \\        } else |_| {}
        \\        sum += 10;
        \\    }
        \\    return sum + calls * 20;
        \\}
    , "start", 78);
}

test "error union if loads the slice only after the error arm transfers control" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "continue", "break", "return sum + 100" }, .{ 24, 12, 112 }) |transfer, expected| {
        try tests.checkSource(&s,
            \\fn read(i: u8) error{Skip}![]const u8 {
            \\    if (i == 1) return error.Skip;
            \\    return "ok";
            \\}
            \\export fn start() u8 {
            \\    var sum: u8 = 0;
            \\    var i: u8 = 0;
            \\    while (i < 3) : (i += 1) {
            \\        if (read(i)) |v| { sum += @as(u8, @intCast(v.len)); } else |_|
        ++ transfer ++
            \\;
            \\        sum += 10;
            \\    }
            \\    return sum;
            \\}
        , "start", expected);
    }
}

test "for assignments rejoin in parallel and else continue keeps only its own updates" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var exits: u8 = 0;
        \\fn tick() u8 { exits += 1; return 0; }
        \\fn fold(bytes: []const u8) u8 {
        \\    var a: u8 = 1;
        \\    var b: u8 = 2;
        \\    for (bytes) |v| {
        \\        defer _ = tick();
        \\        if (v == 'a') { a += b; b += 1; } else { b += a; a += 2; }
        \\        if (v == 'b') { a += 1; } else { b += 3; continue; }
        \\        a += b;
        \\    }
        \\    return a + b + exits * 10;
        \\}
        \\export fn start() u8 { return fold("aba"); }
    , "start", 67);
    // An iteration-local scalar joins inside the body, never at the header.
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var sum: u8 = 0;
        \\    for ("ab") |c| {
        \\        var x: u8 = 0;
        \\        if (c == 'a') { x += 2; } else { x += 3; }
        \\        if (x != 0) { { sum += x; } }
        \\    }
        \\    return sum;
        \\}
    , "start", 5);
}

test "captured errors preserve early exits and loop-carried writes through an else-if" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const source =
        \\fn digit(c: u8) ?u8 { if (c > 9) return null; return c; }
        \\fn scale(x: i8) error{Large}!i8 {
        \\    const pair = @mulWithOverflow(x, 10);
        \\    if (pair[1] != 0) return error.Large;
        \\    return pair[0];
        \\}
        \\fn fold(comptime T: type, bytes: []const u8, comptime neg: bool) error{Bad,Large}!T {
        \\    if (bytes.len == 0) return error.Bad;
        \\    if (bytes[0] > 9) return error.Bad;
        \\    const info = @typeInfo(T);
        \\    const Wide = @Int(info.int.signedness, @max(8, info.int.bits));
        \\    var x: Wide = 0;
        \\    for (bytes) |c| {
        \\        if (x != 0) {
        \\            x = try scale(x);
        \\        } else if (neg) {
        \\            x = -@as(i8, @intCast(digit(c) orelse return error.Bad));
        \\            continue;
        \\        }
        \\        const d: i8 = @intCast(digit(c) orelse return error.Bad);
        \\        if (neg) x -= d;
        \\        if (!neg) x += d;
        \\    }
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    const n = fold(i8,
    ;
    const tail =
        \\) catch |e| { if (e == error.Bad) return 1; return 2; };
        \\    return @bitCast(n);
        \\}
    ;
    inline for (.{
        .{ "\"\\x01\\x02\\x08\", true", 128 },
        .{ "\"\\x01\\x02\\x07\", false", 127 },
        .{ "\"\\x01\\x03\\x00\", true", 2 },
        .{ "\"\\x00\\xff\", true", 1 },
        .{ "\"\", false", 1 },
    }) |case| try tests.checkSource(&s, source ++ case[0] ++ tail, "start", case[1]);
}

test "a guarded loop carries switch writes and propagates a discarded try through a catch" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn check(x: u8) !u8 { if (x == 7) return error.Bad; return x; }
        \\fn sum(bytes: []const u8) !u8 {
        \\    var total: u8 = 0;
        \\    for (bytes) |b| {
        \\        if (b != 0) {
        \\            if (b == 9) return error.Other;
        \\            switch (b) { 1 => total += 2, 2 => total += 3, else => _ = try check(b) }
        \\            total += 1;
        \\        }
        \\    }
        \\    return total;
        \\}
        \\fn run(bytes: []const u8) u8 {
        \\    const n = sum(bytes) catch |e| { if (e == error.Bad) return 10; return 20; };
        \\    return n;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn main() u8 { return run(\"\\x07\\x09\"); }", "main", 10);
    try tests.checkSource(&s, source ++ "export fn main() u8 { return run(\"\\x09\\x07\"); }", "main", 20);
    try tests.checkSource(&s, source ++ "export fn main() u8 { return run(\"\\x01\\x00\\x02\\x03\"); }", "main", 8);
}

test "discarding a try in a loop preserves each write and exits on failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{Failed};
        \\fn drain(n: *u8, stop: u8) E!usize {
        \\    n.* -= 1;
        \\    if (n.* == stop) return error.Failed;
        \\    return 99;
        \\}
        \\fn flush(n: *u8, stop: u8, f: *const fn (*u8, u8) E!usize) E!void {
        \\    while (n.* != 0) _ = try f(n, stop);
        \\}
        \\export fn start() u8 {
        \\    var n: u8 = 3;
        \\    flush(&n, 4, drain) catch return 1;
        \\    if (n != 0) return 2;
        \\    n = 5;
        \\    flush(&n, 2, drain) catch return n + 40;
        \\    return 3;
        \\}
    , "start", 42);
}

test "a nested loop scope restores the hidden tail before the next statement or a failed return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Buffer = struct { end: usize, calls: usize };
        \\fn drain(b: *Buffer, stop: usize) error{Failed}!void {
        \\    b.calls += 1;
        \\    if (b.calls == stop) return error.Failed;
        \\    b.end -= 1;
        \\}
        \\fn run(b: *Buffer, stop: usize) !usize {
        \\    var sum: usize = 0;
        \\    while (b.end > 2) {
        \\        {
        \\            const tail = b.end - 2;
        \\            b.end = 2;
        \\            defer b.end += tail;
        \\            try drain(b, stop);
        \\        }
        \\        sum += b.end;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() usize {
        \\    var b = Buffer{ .end = 5, .calls = 0 };
        \\    const n = run(&b, 4) catch return 1;
        \\    if (n != 9 or b.end != 2 or b.calls != 3) return 2;
        \\    b.end = 7;
        \\    return run(&b, 5) catch b.end * 10 + b.calls;
        \\}
    , "start", 65);
}

test "a comptime switch selects the decoder used by a fallible loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Mode = enum { strict, loose };
        \\fn loose(b: u8) error{Bad}!u8 { if (b == 0) return error.Bad; return b; }
        \\fn strict(b: u8) error{Bad,Reserved}!u8 {
        \\    const x = try loose(b);
        \\    if (x == 7) return error.Reserved;
        \\    return x;
        \\}
        \\fn count(bytes: []const u8, comptime mode: Mode) !usize {
        \\    const read = switch (mode) { .strict => strict, .loose => loose };
        \\    var n: usize = 0;
        \\    var i: usize = 0;
        \\    while (i < bytes.len) : (i += 1) {
        \\        const x = try read(bytes[i]);
        \\        if (x < 128) { n += 1; } else { n += 2; }
        \\    }
        \\    return n;
        \\}
        \\fn len(b: []const u8) error{Bad}!usize { return count(b, .loose); }
        \\fn check(b: []const u8) usize {
        \\    const n = count(b, .strict) catch |e| { if (e == error.Bad) return 10; return 20; };
        \\    return n;
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn main() u8 { if (check(\"\\x00\") != 10) unreachable; return @intCast(check(\"\\x07\")); }", "main", 20);
    try tests.checkSource(&s, source ++ "export fn main() u8 { const n = len(\"\\x80\\x07\") catch return 0; return @intCast(n); }", "main", 3);
}

test "a comptime enum selects the errors escaping a statement switch" {
    var s = Session.init(gpa);
    defer s.deinit();
    const impl =
        \\const Mode = enum { strict, loose };
        \\fn size(x: u21) !u3 { if (x < 128) return 1; if (x < 256) return 2; return error.Large; }
        \\fn put(x: u21, out: []u8, comptime mode: Mode) !u3 {
        \\    const n = try size(x);
        \\    switch (n) {
        \\        1 => out[0] = @intCast(x),
        \\        2...3 => {
        \\            if (mode == .strict and x == 200) return error.Reserved;
        \\            out[0] = 1;
        \\            out[1] = @intCast(x);
        \\        },
        \\        else => unreachable,
        \\    }
        \\    return n;
        \\}
    ;
    const main =
        \\fn check(x: u21) u8 {
        \\    var out = [_]u8{0,0};
        \\    const n = write(x, &out) catch |e| { if (e == error.Large) return 3; return 4; };
        \\    return out[n - 1];
        \\}
        \\export fn main() u8 {
        \\    if (check(256) != 3 or check(201) != 201 or check(42) != 42) unreachable;
        \\    return check(200);
        \\}
    ;
    try tests.checkSource(&s, impl ++ "fn write(x:u21,b:[]u8) error{Large,Reserved}!u3 { return put(x,b,.strict); }" ++ main, "main", 4);
    try tests.checkSource(&s, impl ++ "fn write(x:u21,b:[]u8) error{Large}!u3 { return put(x,b,.loose); }" ++ main, "main", 200);
    try testing.expectError(error.TypeMismatch, s.compile(impl ++ "fn write(x:u21,b:[]u8) error{Large}!u3 { return put(x,b,.strict); }" ++ main, "main"));
    try testing.expectEqualStrings("'error.Reserved' not a member of destination error set", s.diagnostic.?.reason.lowering);
}

test "private error identity follows names across relinks and reused callees" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const lib =
        \\pub fn same(a: anyerror, b: anyerror) bool { return a == b; }
        \\pub fn other(a: anyerror) bool { return a != error.AnError; }
    ;
    const names = [_][]const u8{ "AnError", "SecondError", "AnError2", "@\"AnError\"" };
    const model = [_]u8{ 0, 1, 2, 0 };
    var buf: [512]u8 = undefined;
    for (names, 0..) |a, i| for (names, 0..) |b, j| {
        const root = try std.mem.printSentinel(&buf,
            \\const lib = @import("lib.zig");
            \\export fn main() u8 {{
            \\    if (lib.same(error.{s}, error.{s})) return 1;
            \\    if (lib.other(error.{s})) return 2;
            \\    return 3;
            \\}}
        , .{ a, b, a }, 0);
        const expected: u8 = if (model[i] == model[j]) 1 else if (model[i] != 0) 2 else 3;
        try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = lib } }, "main", expected);
        if (i != 0 or j != 0) try testing.expectEqual(2, s.committed.?.reused);
    };
}

test "an integer argument cannot replay as an error identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root = "export fn main() u8 { return check(42); }";
    const check = "fn check(a: anyerror) u8 { if (a == error.A) return 42; return 1; }";
    try tests.checkSource(&s, root ++ "fn check(a: usize) u8 { return @truncate(a); }", "main", 42);
    try testing.expectError(error.TypeMismatch, s.compile(root ++ check, "main"));
    try tests.checkSource(&s, "export fn main() u8 { return comptime check(error.A); }" ++ check, "main", 42);
    try tests.checkSource(&s, check ++
        \\inline fn same(a: anyerror) bool { return check(a) == 42; }
        \\export fn main() u8 {
        \\    if (comptime !same(error.A)) return 1;
        \\    if (comptime check(error.B) == check(error.A)) return 2;
        \\    return 42;
        \\}
    , "main", 42);
}

test "only narrowing observes the imported inferred body across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\fn read(x: u8) error{Large}!u8 { return lib.leaf(x); }
        \\fn size(x: u8) error{Large}!u16 { return try lib.leaf(x); }
        \\export fn main() u16 {
        \\    const a = read(127) catch return 99;
        \\    const b = size(128) catch 5;
        \\    return a + b + (lib.leaf(0) catch 7);
        \\}
    ;
    const leaf = "pub fn leaf(x: u8) !u8 { if (x < 128) return 2; return error.Large; }";
    var files = [_]Session.Source{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = leaf } };
    try tests.checkFiles(&s, &files, "main", 9);
    files[1].bytes = "const unused = 3;\n" ++ leaf;
    try tests.checkFiles(&s, &files, "main", 9);
    try testing.expectEqual(4, s.committed.?.reused);
    files[1].bytes = "pub fn leaf(x: u8) !u8 { if (x < 128) return error.Other; return error.Large; }";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "main"));
    try testing.expectEqualStrings("root.zig", s.diagnostic.?.file);
    try testing.expectEqualStrings("'error.Other' not a member of destination error set", s.diagnostic.?.reason.lowering);
    files[1].bytes = "pub fn leaf(x: u8) !u8 { if (x < 129) return 4; return error.Large; }";
    try tests.checkFiles(&s, &files, "main", 12);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "narrowing checks transitive inferred exits with runtime parameters across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const sink = @import("sink.zig");
        \\fn write(n: u8) !void {
        \\    const count = switch (n) { 0 => return, else => n + 1 };
        \\    try sink.put(count);
        \\}
        \\fn relay(n: u8) !void { return write(n); }
        \\fn output(n: u8) error{Full}!void { try relay(n); }
        \\export fn start() u8 {
        \\    output(0) catch return 1;
        \\    output(2) catch return 2;
        \\    output(4) catch return 42;
        \\    return 3;
        \\}
    ;
    const good = "pub fn put(n: u8) error{Full}!void { if (n > 4) return error.Full; }";
    var files = [_]Session.Source{ .{ .path = "root.zig", .bytes = root }, .{ .path = "sink.zig", .bytes = good } };
    try tests.checkFiles(&s, &files, "start", 42);
    // A declared error counts even when no invocation here can produce it.
    files[1].bytes = "pub fn put(n: u8) error{Full,Closed}!void { if (n > 4) return error.Full; }";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = "pub fn put(n: u8) !void { if (n == 77) return error.Closed; }";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = "pub fn put(n: u8) anyerror!void { if (n > 4) return error.Full; }";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = good;
    try tests.checkFiles(&s, &files, "start", 42);
}

test "narrowing cannot assume forwarded or imported errors are local literals" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "const lib = @import(\"lib.zig\"); fn leaf() !u8 { ";
    const caller = " } fn read() error{A}!u8 { return try leaf(); } export fn main() u8 { return read() catch 1; }";
    inline for (.{ "return lib.bad;", "return lib.fail();", "return try lib.fail();" }) |body| {
        try testing.expectError(error.TypeMismatch, s.compileFiles(&.{
            .{ .path = "root.zig", .bytes = prefix ++ body ++ caller },
            .{ .path = "lib.zig", .bytes = "pub const bad = error.B; pub fn fail() !u8 { return error.B; }" },
        }, "main"));
    }
}

test "captured loop and comptime exits save the result before both frames unwind" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const source =
        \\var events: u8 = 0;
        \\fn mark(id: u8) void { events = events * 4 + id; }
        \\fn fixed() !u8 { return error.Second; }
        \\fn check(i: u8, x: u8) !void { if (x == 6 and i == 2) return error.Third; }
        \\fn leaf(x: u8) !u8 {
        \\    defer mark(2);
        \\    errdefer mark(3);
        \\    var i: u8 = 0;
        \\    while (i < 3) : (i += 1) {
        \\        try check(i, x);
        \\        if (x == 0) return 0;
        \\        if (i == x) return error.First;
        \\    }
        \\    if (x == 3) return try comptime fixed();
        \\    if (x == 4) return comptime fixed();
        \\    return switch (x) { 7 => x, 8 => error.Second, else => unreachable };
        \\}
        \\fn forward(x: u8) !u8 { defer mark(1); errdefer mark(2); return leaf(x); }
        \\fn decode(x: u8) u8 {
        \\    const n = forward(x) catch |e| {
        \\        if (e == error.Second) return 2;
        \\        if (e == error.Third) return 3;
        \\        return 1;
        \\    };
        \\    return n;
        \\}
        \\export fn main() u8 { const n = decode(
    ;
    const tail = "); return events + n; }";
    // Failure records 3,2,2,1 in base four (233); success records 2,1 (9).
    try tests.checkSource(&s, source ++ "0" ++ tail, "main", 9);
    try tests.checkSource(&s, source ++ "1" ++ tail, "main", 234);
    try tests.checkSource(&s, source ++ "6" ++ tail, "main", 236);
    inline for (.{ "3", "4", "8" }) |x| try tests.checkSource(&s, source ++ x ++ tail, "main", 235);
    try tests.checkSource(&s, source ++ "7" ++ tail, "main", 16);
    try tests.checkSource(&s, source ++ "5" ++ tail, "main", error.ReachedUnreachable);
}

test "catch unreachable traps only on a demanded error and retains the payload width" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn read(x: u8) !u3 { if (x == 0) return error.Bad; return 7; }
        \\fn get(x: u8) u8 { const v = read(x) catch unreachable; return v +% 2; }
        \\fn choose(skip: bool) u8 { return if (skip) 42 else (read(0) catch unreachable) +% 2; }
    ;
    try tests.checkSource(&s, source ++ "export fn main() u8 { return get(1); }", "main", 1);
    try tests.checkSource(&s, source ++ "export fn main() u8 { return get(0); }", "main", error.ReachedUnreachable);
    try tests.checkSource(&s, source ++ "export fn main() u8 { return choose(true); }", "main", 42);
    try tests.checkSource(&s, source ++ "export fn main() u8 { return choose(false); }", "main", error.ReachedUnreachable);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "export fn main() u8 { read(1) catch unreachable; return 0; }", "main"));
}

test "statement catch returns after polling generic optional slices and unwinding" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\var calls: u8 = 0;
        \\var cleaned: u8 = 0;
        \\fn finish() void { cleaned += 1; }
        \\fn read(comptime T: type, b: []T) error{Done, Bad}![]T {
        \\    calls += 1;
        \\    if (calls == 3) return error.Done;
        \\    if (b.len == 0) return error.Bad;
        \\    return b[1..];
        \\}
        \\fn next(comptime T: type, b: []T)
    ;
    const body =
        \\!?[]T {
        \\    const part = try read(T, b);
        \\    if (calls == 1) return null;
        \\    return part;
        \\}
        \\fn drain(b: []u8) error{Failed, Bad}!void {
        \\    defer finish();
        \\    var bad: u8 = 0;
        \\    while (next(u8, b)) |opt| {
        \\        if (opt) |v| v[0] += 5;
        \\    } else |e| switch (e) {
        \\        error.Done => {},
        \\        error.Bad => bad = 1,
        \\    }
        \\    if (bad != 0) return error.Bad;
        \\}
        \\fn run(b: []u8) error{Failed, Empty}!void {
        \\    calls = 0;
        \\    drain(b) catch |e| switch (e) {
        \\        error.Bad => return error.Empty,
        \\        else => |x| return x,
        \\    };
        \\}
        \\fn probe(b: []u8) u8 {
        \\    run(b) catch return 1;
        \\    return b[1] + calls;
        \\}
        \\export fn start() u8 {
        \\    var b = [_]u8{1, 7};
        \\    const a = probe(&b);
        \\    const c = probe(b[2..]);
        \\    return a + 2 * c + 10 * cleaned;
        \\}
    ;
    try tests.checkSource(&s, head ++ "error{Done, Bad}" ++ body, "start", 37);
    try tests.checkSource(&s, head ++ body, "start", 37);
}

test "catch unreachable checks void and discarded calls exactly once" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn bump(n: *u8) !void { n.* += 1; if (n.* > 2) return error.Bad; }
        \\inline fn read(ok: bool) !u8 { if (!ok) return error.Bad; return 9; }
        \\export fn main() u8 { var n: u8 = 1; bump(&n) catch unreachable;
    ;
    try tests.checkSource(&s, source ++ "_ = read(true) catch unreachable; return n; }", "main", 2);
    try tests.checkSource(&s, source ++ "_ = read(false) catch unreachable; return n; }", "main", error.ReachedUnreachable);
    try tests.checkSource(&s, source ++ "bump(&n) catch unreachable; return n; }", "main", error.ReachedUnreachable);
    try tests.checkSource(&s, source ++ "_ = read(false) catch return n; return 0; }", "main", 2);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "read(true) catch return 1; return n; }", "main"));
}

test "caught error switches dispatch by name and cover the declared set" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\!u8 {
        \\    if (x == 0) return error.Hot;
        \\    if (x == 1) return error.Cold;
        \\    return x;
        \\}
        \\fn forward(x: u8) !u8 { return try read(x); }
        \\fn decode(x: u8) u8 {
        \\    const n = forward(x) catch |e| switch (e) {
        \\        error.Cold => return 2,
        \\        error.Hot => return 1,
    ;
    const source = "fn read(x: u8) error{Cold, Hot, Idle}" ++ body;
    const tail = "}; return n; } export fn main() u8 { return decode(0) * 100 + decode(1) * 10 + decode(7); }";
    try tests.checkSource(&s, source ++ "error.Idle => return 3," ++ tail, "main", 127);
    try tests.checkSource(&s, source ++ "else => return 3," ++ tail, "main", 127);
    try testing.expectError(error.MissingSwitchCase, s.begin(source ++ tail, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "error.Other => return 3," ++ tail, "main"));
    try testing.expectEqualStrings("'error.Other' not a member of destination error set", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.DuplicateSwitchValue, s.begin(source ++ "error.Hot => return 3," ++ tail, "main"));
    try tests.checkSource(&s, "fn read(x: u8) " ++ body ++ tail, "main", 127);
    const open = "fn read(x: u8) anyerror" ++ body;
    try testing.expectError(error.MissingSwitchCase, s.begin(open ++ tail, "main"));
    try tests.checkSource(&s, open ++ "error.Other => return 4, else => return 3," ++ tail, "main", 127);
}

test "captured errors distinguish propagated names across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\fn forward(x: u8) !u8 { return try lib.read(x); }
        \\fn decode(x: u8) u8 {
        \\    const n = forward(x) catch |e| { if (e == error.Overflow) return 1; return 2; };
        \\    return n;
        \\}
        \\export fn main() u8 { return decode(0) * 100 + decode(1) * 10 + decode(7); }
    ;
    const prefix =
        \\const E = Base || error{ InvalidCharacter };
        \\const Base = Alias;
        \\fn other() !u8 { return error.InvalidCharacter; }
        \\pub fn read(x: u8) !u8 { if (x == 1) return other(); return first(x); }
        \\fn first(x: u8) E!u8 { if (x == 0) return error.
    ;
    const overflow = prefix ++ "Overflow; return x; }\n";
    const alias = "const Alias = error{Overflow};";
    var files = [_]Session.Source{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = overflow ++ alias } };
    try tests.checkFiles(&s, &files, "main", 127);
    files[1].bytes = overflow ++ "const Alias = error{InvalidCharacter};";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "main"));
    try testing.expectEqualStrings("'error.Overflow' not a member of destination error set", s.diagnostic.?.reason.lowering);
    files[1].bytes = prefix ++ "InvalidCharacter; return x; }\n" ++ alias;
    try tests.checkFiles(&s, &files, "main", 227);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "captured error aliases compare by name even through anyerror" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn read(x: u8) anyerror!usize {
        \\    if (x == 0) return error.SkipZigTest;
        \\    if (x == 1) return error.Bad;
        \\    return 500;
        \\}
        \\fn decode(x: u8) usize {
        \\    const n = read(x) catch |e| {
        \\        const alias = e;
        \\        const skip = error.SkipZigTest;
        \\        if (skip == alias) return 11;
        \\        return 23;
        \\    };
        \\    return n;
        \\}
        \\export fn main() usize { return decode(0) * 10 + decode(1) + decode(2); }
    ;
    try tests.checkSource(&s, source, "main", 633);
    try testing.expectError(error.TypeMismatch, s.begin("export fn main() u8 { _ = error.Bad; return 0; }", "main"));
}

test "void error calls run once and only the selected exit writes" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn write(n: *u8, fail: bool) error{WriteFailed}!void {
        \\    n.* += 1;
        \\    defer n.* += 2;
        \\    if (fail) return error.WriteFailed;
        \\}
        \\fn caught(n: *u8, fail: bool) u8 {
        \\    defer n.* += 4;
        \\    write(n, fail) catch {
        \\        n.* += 8;
        \\        return 0;
        \\    };
        \\    return n.*;
        \\}
        \\fn captured(n: *u8, fail: bool) u8 {
        \\    defer n.* += 16;
        \\    if (write(n, fail)) |_| {
        \\        n.* += 5;
        \\        return 1;
        \\    } else |_| {
        \\        n.* += 9;
        \\        return 0;
        \\    }
        \\}
        \\export fn main() u8 {
        \\    var n: u8 = 0;
        \\    if (caught(&n, false) != 3 or n != 7) return 1;
        \\    if (caught(&n, true) != 0 or n != 22) return 2;
        \\    if (captured(&n, false) != 1 or n != 46) return 3;
        \\    if (captured(&n, true) != 0 or n != 74) return 4;
        \\    return n;
        \\}
    , "main", 74);
}

test "named catch rejoins after a short-circuiting declared error call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn probe(x: u8) error{Busy,Full}!bool {
        \\    if (x == 1) return error.Busy;
        \\    return error.Full;
        \\}
        \\noinline fn grow(x: u8) error{Busy,Full}!void {
        \\    if (x == 0 or (try probe(x))) return;
        \\}
        \\fn check(x: u8) u8 {
        \\    var failed = false;
        \\    grow(x) catch |err| {
        \\        if (err != error.Full) return 3;
        \\        failed = true;
        \\    };
        \\    return if (failed) 2 else 1;
        \\}
        \\export fn main() u8 { return check(0) * 100 + check(1) * 10 + check(2); }
    , "main", 132);
}

test "statement catch checks the error and the call's writes across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const read =
        \\fn read(x: u8, n: *u8) error{EndOfStream,Other}!void {
        \\    n.* += 1;
        \\    if (x == 0) return error.EndOfStream;
        \\    if (x == 1) return error.Other;
        \\}
    ;
    const check =
        \\fn check(x: u8) u8 {
        \\    var n: u8 = 0;
        \\    read(x, &n) catch |e| {
        \\        if (e != error.EndOfStream or n != 1) return 1;
        \\        if (x != 0) return 2;
        \\        return 7;
        \\    };
        \\    return n + 3;
        \\}
        \\export fn main() u8 { return check(0) * 20 + check(1) * 5 + check(2); }
    ;
    try tests.checkSource(&s, read ++ check, "main", 149);
    try testing.expectError(error.TypeMismatch, s.begin("fn read(_: u8, _: *u8) error{EndOfStream}!u8 { return 9; }" ++ check, "main"));
    try tests.checkSource(&s, "fn read(_: u8, _: *u8) error{EndOfStream}!void { return error.EndOfStream; }" ++ check, "main", 26);
    try tests.checkSource(&s, read ++ check, "main", 149);
}

test "discarded catch evaluates once and traps only on the wrong error" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn read(x: u8, count: *u8) !u8 {
        \\    count.* += 1;
        \\    if (x == 0) return error.InvalidCharacter;
        \\    if (x == 1) return error.Overflow;
        \\    return x;
        \\}
        \\fn check(x: u8, count: *u8) void {
        \\    _ = read(x, count) catch |e| { if (e != error.InvalidCharacter) unreachable; return; };
        \\    count.* += 10;
        \\}
        \\export fn main() u8 { var n: u8 = 0; check(0, &n); check(7, &n); return n; }
        \\export fn trap() u8 { var n: u8 = 0; check(1, &n); return n; }
    ;
    try tests.checkSource(&s, source, "main", 12);
    try tests.checkSource(&s, source, "trap", error.ReachedUnreachable);
}

test "catch undefined preserves the successful writable array pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(a: *[2]u8, comptime n: usize) error{Short}!*[n]u8 {
        \\    if (a[0] == 0) return error.Short;
        \\    return a;
        \\}
        \\fn run(a: *[2]u8) void {
        \\    const text = "x*".*;
        \\    (get(a, text.len) catch undefined).* = text;
        \\}
        \\export fn start() u8 {
        \\    var a = [_]u8{ 1, 23 };
        \\    run(&a);
        \\    return a[1];
        \\}
    , "start", 42);
}

test "nested try passes an array pointer once and propagates failure before the read" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(a: *[2]u8, comptime n: usize) error{Short}!*[n]u8 {
        \\    a[0] += 1;
        \\    if (a[0] == 3) return error.Short;
        \\    return a;
        \\}
        \\fn read(a: *const [2]u8) u8 { return a[1]; }
        \\fn run(a: *[2]u8) !u8 { return read(try get(a, 2)); }
        \\export fn main() u8 {
        \\    var a = [_]u8{ 1, 23 };
        \\    const first = run(&a) catch return 0;
        \\    const second = run(&a) catch 7;
        \\    return first + second + a[0];
        \\}
    , "main", 33);
    gpa.free(try s.compile(
        \\fn get(a: *[2]u8) !*[2]u8 { return a; }
        \\fn leak() !*[2]u8 {
        \\    var a = [_]u8{ 1, 23 };
        \\    return try get(&a);
        \\}
        \\export fn main() u8 { const a = leak() catch return 0; return a[1]; }
    , "main"));
}

test "fallible row pointers preserve both lengths and the row stride" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(a: *[2][5]u8, ok: bool) !*[2][5]u8 {
        \\    if (!ok) return error.Empty;
        \\    return a;
        \\}
        \\fn run(a: *[2][5]u8, ok: bool) !u8 {
        \\    const p = try get(a, ok);
        \\    p[1][3] = 19;
        \\    return p.len * 10 + p[0].len;
        \\}
        \\export fn start() u8 {
        \\    var a: [2][5]u8 = undefined;
        \\    const n = run(&a, true) catch return 1;
        \\    const m = run(&a, false) catch 7;
        \\    return n + m + a[1][3];
        \\}
    , "start", 51);
    try tests.checkSource(&s,
        \\fn view(a: *align(8) [12]u8) error{Absent}!*align(8) const [3][4]u8 {
        \\    return @ptrCast(a);
        \\}
        \\export fn start() u8 {
        \\    var a: [12]u8 align(8) = undefined;
        \\    a[6] = 37;
        \\    const p = view(&a) catch return 1;
        \\    if (@typeInfo(@TypeOf(&p[0])).pointer.attrs.@"align" != 8) return 2;
        \\    if (@typeInfo(@TypeOf(&p[1])).pointer.attrs.@"align" != 4) return 3;
        \\    return p[1][2];
        \\}
    , "start", 37);
}

test "nested try reads a slice length into a wide result only on success" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(ok: bool) ![]const u8 { if (!ok) return error.Bad; return "abc"; }
        \\fn size(ok: bool) !usize { return (try read(ok)).len; }
        \\fn add(ok: bool) !usize { return 10 + (try size(ok)); }
        \\export fn main() usize { return (add(true) catch 1) + (add(false) catch 7); }
    , "main", 20);
}

test "catch switch bindings join direct and callback payloads with recovery values" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\const E = error{Cold, Hot};
        \\fn read(x: u8) E!u8 {
        \\    if (x == 0) return error.Cold;
        \\    if (x == 1) return error.Hot;
        \\    return x;
        \\}
        \\fn apply(cb: *const fn (u8) E!u8, x: u8) u16 {
        \\    const a: u16 = cb(x) catch |e| switch (e) {
        \\        error.Hot => 901,
        \\        error.Cold => 407,
        \\        else => unreachable,
        \\    };
        \\    const b = read(x) catch |e| switch (e) {
        \\        error.Cold => 43,
        \\        else => return a + 97,
        \\    };
        \\    return a + b;
        \\}
        \\export fn probe(x: u8) u16 { return apply(&read, x); }
        \\export fn start() u8 { return @truncate(probe(0)); }
    , "start");
    var frames: [4]ir.Frame = undefined;
    var scratch: [256]u64 = undefined;
    var cells: [32]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    for (0..256) |x| {
        const expected = switch (x) {
            0 => 450,
            1 => 998,
            else => 2 * x,
        };
        try testing.expectEqual(expected, try graph.execute(&.{x}, &frames, &scratch, .{ .blocks = 64 }, &mem));
    }
}

test "a read catch operand only recovers exhaustion after progress" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\const Reader = struct { mode: usize, calls: usize };
        \\const Error = error{ReadFailed, EndOfStream};
        \\fn script(r: *Reader, data: [][]u8) Error!usize {
        \\    r.calls += 1;
        \\    data[0][0] = 91;
        \\    if (r.mode == 1) return error.EndOfStream;
        \\    if (r.mode == 2) return error.ReadFailed;
        \\    return 2;
        \\}
        \\fn readVec(r: *Reader, data: [][]u8, n: usize, read: *const fn (*Reader, [][]u8) Error!usize) error{EndOfStream, ReadFailed}!usize {
        \\    const buf = data[0];
        \\    data[0] = buf[n..];
        \\    defer data[0] = buf;
        \\    errdefer r.calls += 10;
        \\    return n + (read(r, data) catch |err| switch (err) {
        \\        error.EndOfStream => if (n == 0) return error.EndOfStream else 0,
        \\        error.ReadFailed => |e| return e,
        \\    });
        \\}
        \\export fn probe(n: usize, mode: usize) usize {
        \\    var r = Reader{ .calls = 0, .mode = mode };
        \\    var buf = [5]u8{ 1, 2, 3, 4, 5 };
        \\    var data: [1][]u8 = undefined;
        \\    data[0] = &buf;
        \\    const v = readVec(&r, &data, n, script) catch |err| switch (err) {
        \\        error.EndOfStream => 80,
        \\        error.ReadFailed => 90,
        \\    };
        \\    if (data[0].len != 5 or data[0][n] != 91) return 0;
        \\    return 100 * r.calls + v;
        \\}
        \\export fn start() u8 { return @truncate(probe(0, 0)); }
    , "start");
    var frames: [4]ir.Frame = undefined;
    var scratch: [512]u64 = undefined;
    var cells: [128]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    for (0..4) |n| {
        const outcomes = [_]error{ EndOfStream, ReadFailed }!usize{ n + 2, if (n == 0) error.EndOfStream else n, error.ReadFailed };
        for (outcomes, 0..) |outcome, mode| {
            const expected: usize = if (outcome) |v| 100 + v else |err| switch (err) {
                error.EndOfStream => 1100 + 80,
                error.ReadFailed => 1100 + 90,
            };
            var invocation = mem;
            try testing.expectEqual(expected, try graph.execute(&.{ n, mode }, &frames, &scratch, .{ .blocks = 64 }, &invocation));
        }
    }
}

test "a returned catch prong ends in a conditional with two explicit returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const State = struct { done: bool, code: u8 };
        \\fn read(n: u8) error{End, Bad, Full}!u8 {
        \\    if (n == 0) return error.End;
        \\    if (n == 1) return error.Bad;
        \\    if (n == 2) return error.Full;
        \\    return n;
        \\}
        \\fn parse(s: *State, n: u8) error{Invalid, Full, End}!u8 {
        \\    return read(n) catch |err| switch (err) {
        \\        error.End => {
        \\            if (s.done) {
        \\                return error.End;
        \\            } else {
        \\                s.code =
    ;
    const tail =
        \\;
        \\                return error.Invalid;
        \\            }
        \\        },
        \\        error.Full => |e| return e,
        \\        else => { s.code = 7; return error.Invalid; },
        \\    };
        \\}
        \\fn probe(n: u8, done: bool) u8 {
        \\    var s: State = .{ .done = done, .code = 0 };
        \\    return parse(&s, n) catch |e| switch (e) {
        \\        error.End => 1,
        \\        error.Invalid => s.code,
        \\        error.Full => 2,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    return probe(0, true) * 100 + probe(0, false) * 10 + probe(1, true) + probe(2, false) + probe(5, false);
        \\}
    ;
    try tests.checkSource(&s, head ++ "3" ++ tail, "start", 144);
    try tests.checkSource(&s, head ++ "6" ++ tail, "start", 174);
}

test "returned catch switch breaks to an enclosing label and forwards residual errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(n: u8, item: *u8) error{Skip, Lost, Bad}!*u8 {
        \\    if (n == 1) return error.Skip;
        \\    if (n == 2) return error.Lost;
        \\    if (n == 3) return error.Bad;
        \\    return item;
        \\}
        \\fn choose(n: u8, item: *u8, other: *u8) error{Bad, Lost}!*u8 {
        \\    if (n != 0) attempt: {
        \\        return read(n, item) catch |err| switch (err) {
        \\            error.Skip => break :attempt,
        \\            else => |e| return e,
        \\        };
        \\    }
        \\    return other;
        \\}
        \\fn probe(n: u8) u8 {
        \\    var a: u8 = 7;
        \\    var b: u8 = 9;
        \\    const value = choose(n, &a, &b) catch |err| return if (err == error.Lost) 4 else 5;
        \\    return value.*;
        \\}
        \\export fn start() u8 {
        \\    if (probe(0) != 9 or probe(1) != 9 or probe(2) != 4 or probe(3) != 5) return 0;
        \\    return probe(4);
        \\}
    , "start", 7);
}

test "a returned catch switch remaps one error and forwards another by name" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(n: u8) error{Large, Bad}!u8 {
        \\    if (n == 0) return error.Bad;
        \\    if (n == 1) return error.Large;
        \\    return n;
        \\}
        \\fn parse(n: u8) error{Invalid, Large}!u8 {
        \\    return read(n) catch |err| switch (err) {
        \\        error.Bad => return error.Invalid,
        \\        error.Large => |e| return e,
        \\    };
        \\}
        \\fn probe(n: u8) u8 {
        \\    const x = parse(n) catch |e| switch (e) {
        \\        error.Large => return 2,
        \\        error.Invalid => return 1,
        \\    };
        \\    return x;
        \\}
        \\export fn start() u8 { return probe(0) * 100 + probe(1) * 10 + probe(5); }
    , "start", 125);
}

test "a returned catch recovers one error and preserves both imported residual names" {
    var s = Session.init(gpa);
    defer s.deinit();
    const leaf =
        \\pub fn read(n: u8) error{Cold, Empty, Hot}!u8 {
        \\    if (n == 0) return error.Empty;
        \\    if (n == 1) return error.Hot;
        \\    if (n == 2) return error.Cold;
        \\    return n;
        \\}
    ;
    const root =
        \\const lib = @import("lib.zig");
        \\fn parse(n: u8) error{Cold, Hot}!u8 {
        \\    return lib.read(n) catch |e| switch (e) {
        \\        error.Empty => 7,
        \\        else => |x| return x,
        \\    };
        \\}
        \\fn probe(n: u8) u8 {
        \\    return parse(n) catch |e| switch (e) {
        \\        error.Cold => 11,
        \\        error.Hot => 13,
        \\    };
        \\}
        \\export fn start() u8 { return probe(0) + probe(1) * 2 + probe(2) * 4 + probe(3) * 8; }
    ;
    try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = leaf } }, "start", 101);
}

test "a void catch remaps or forwards before unwinding in reverse order" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var trace: u8 = 0;
        \\fn mark(n: u8) void { trace = trace * 10 + n; }
        \\fn read(n: u8) error{A, B}!void {
        \\    if (n == 0) return error.A;
        \\    if (n == 1) return error.B;
        \\}
        \\fn parse(n: u8) error{B, C}!void {
        \\    defer mark(1);
        \\    errdefer mark(2);
        \\    read(n) catch |e| switch (e) {
        \\        error.A => return error.C,
        \\        else => |x| return x,
        \\    };
        \\    mark(3);
        \\}
        \\fn probe(n: u8) u8 {
        \\    trace = 0;
        \\    parse(n) catch |e| switch (e) {
        \\        error.C => return trace + 1,
        \\        error.B => return trace + 2,
        \\    };
        \\    return trace;
        \\}
        \\export fn start() u8 { return probe(0) + probe(1) * 2 + probe(2) * 4; }
    , "start", 192);
}

test "a conditional tagged constructor fills a fallible caller's success slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const lib = @import("enumlib.zig");
        \\const U = union(enum) { code: lib.Code, number: u8, other: u32 };
        \\fn make(n: u8) U {
        \\    return if (n == 0) .{ .number = 7 } else if (n == 1) .{ .code = .stop } else .{ .other = n };
        \\}
    ;
    const main =
        \\export fn start() u8 {
        \\    const a = wrap(0) catch return 1;
        \\    const b = wrap(1) catch return 2;
        \\    const c = wrap(30) catch return 3;
        \\    if (b.code != .stop or c.other != 30) return 4;
        \\    return a.number;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "fn wrap(n: u8) error{Bad}!U { return make(n); }" ++ main },
        .{ .path = "enumlib.zig", .bytes = "pub const Code = enum(u32) { stop = 513, go = 17 };" },
    };
    try tests.checkFiles(&s, &files, "start", 7);
    files[0].bytes = head ++
        \\const Other = union(enum) { code: lib.Code, number: u8, other: u32 };
        \\fn wrap(n: u8) error{Bad}!Other { return make(n); }
    ++ main;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "a peer switch returns a sibling union and keeps inferred errors at comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn check(value: anytype) u8 {
        \\    const v = value catch |e| return if (e == error.Bad) 5 else 0;
        \\    return v.code;
        \\}
        \\fn run() u8 {
        \\    const S = struct {
        \\        const U = union(enum) { empty: void, code: u8 };
        \\        fn choose(i: u8) !U {
        \\            return switch (i) {
        \\                1 => U{ .empty = {} },
        \\                2 => U{ .code = 17 },
        \\                else => return error.Bad,
        \\            };
        \\        }
        \\    };
        \\    if (S.choose(1)) |v| { _ = v.empty; } else |e| switch (e) { error.Bad => return 0, }
        \\    return check(S.choose(2)) + check(S.choose(3));
        \\}
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 { return run() + (comptime run()); }", "start", 44);
}

test "a fallible generic result preserves the record layout and error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Header = extern struct { offset: u64, size: u32 };
        \\fn take(comptime T: type, n: u32) error{Short}!T {
        \\    if (n == 0) return error.Short;
        \\    return .{ .offset = 0x100000003, .size = n };
        \\}
        \\export fn start() u8 {
        \\    const h = take(Header, 37) catch return 1;
        \\    if (h.offset != 0x100000003 or h.size != 37) return 2;
        \\    if (take(Header, 0)) |_| return 3 else |e| if (e != error.Short) return 4;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a generic argument takes the integer payload of a captured catch switch" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn length(n: u8) error{Denied,Closed}!u64 {
        \\    if (n == 0) return error.Closed;
        \\    return 256 + @as(u64, n);
        \\}
        \\fn cast(comptime T: type, x: anytype) ?T {
        \\    if (@TypeOf(x) != u64) @compileError("wrong payload");
        \\    return @intCast(x);
        \\}
        \\fn read(n: u8) error{Closed,Overflow}!usize {
        \\    const size = cast(usize, length(n) catch |err| switch (err) {
        \\        error.Denied => unreachable,
        \\        else => |e| return e,
        \\    }) orelse return error.Overflow;
        \\    return size;
        \\}
        \\export fn start() u8 {
        \\    const size = read(42) catch return 1;
        \\    if (size != 298) return 2;
        \\    if (read(0)) |_| return 3 else |e| if (e != error.Closed) return 4;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a captured void catch can leave a labeled value without running its tail" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var trace: u32 = 0;
        \\fn read(n: u8) error{Canceled, WouldBlock, Other}!void {
        \\    trace = trace * 10 + 1;
        \\    if (n == 1) return error.Canceled;
        \\    if (n == 2) return error.WouldBlock;
        \\    if (n == 3) return error.Other;
        \\}
        \\const Output = struct { value: u8 };
        \\fn probe(n: u8) error{Canceled}!Output {
        \\    const value = o: {
        \\        defer trace = trace * 10 + 2;
        \\        read(n) catch |err| switch (err) {
        \\            error.Canceled => |e| return e,
        \\            error.WouldBlock => unreachable,
        \\            else => |e| {
        \\                trace = trace * 10 + @intFromBool(e == error.Other);
        \\                break :o @as(u8, 37);
        \\            },
        \\        };
        \\        trace = trace * 10 + 4;
        \\        break :o @as(u8, 11);
        \\    };
        \\    return .{ .value = value };
        \\}
        \\export fn start() u8 {
        \\    trace = 0;
        \\    const ok = probe(0) catch return 1;
        \\    if (ok.value != 11 or trace != 142) return 2;
        \\    trace = 0;
        \\    if (probe(1)) |_| return 3 else |e| {
        \\        if (e != error.Canceled or trace != 12) return 4;
        \\    }
        \\    trace = 0;
        \\    const other = probe(3) catch return 5;
        \\    if (other.value != 37 or trace != 112) return 6;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a captured void catch returns or fills a labeled field in a returned aggregate" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Failure = error{Other};
        \\const Pair = struct { a: ?Failure, b: u32 };
        \\const Output = struct { pair: Pair };
        \\fn read(n: u8) error{ Canceled, Impossible, Other }!void {
        \\    if (n == 1) return error.Canceled;
        \\    if (n == 2) return error.Other;
        \\}
        \\fn probe(n: u8) error{Canceled}!Output {
        \\    return .{ .pair = o: {
        \\        read(n) catch |err| switch (err) {
        \\            error.Canceled => |e| return e,
        \\            error.Impossible => unreachable,
        \\            else => |e| break :o .{ .a = e, .b = 0 },
        \\        };
        \\        break :o .{ .a = null, .b = 1 };
        \\    } };
        \\}
        \\export fn start() u8 {
        \\    const ok = probe(0) catch return 1;
        \\    if (ok.pair.a != null or ok.pair.b != 1) return 2;
        \\    const recovered = probe(2) catch return 3;
        \\    if (recovered.pair.a.? != error.Other or recovered.pair.b != 0) return 4;
        \\    if (probe(1)) |_| return 5 else |err| if (err != error.Canceled) return 6;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a while arm tests a labeled call after its defer and forwards unmatched errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{ Skip, Fail };
        \\fn attempt(mode: u8, n: *u8) E!void {
        \\    n.* += 2;
        \\    if (mode == 1) return error.Skip;
        \\    if (mode == 2) return error.Fail;
        \\}
        \\const Mode = union(enum) { skip, use: u8 };
        \\fn run(m: Mode) E!u8 {
        \\    var n: u8 = 0;
        \\    done: {
        \\        while (n < 2) {
        \\            switch (m) {
        \\                .skip => break :done,
        \\                .use => |mode| if (blk: {
        \\                    n += 1;
        \\                    defer n *= 3;
        \\                    break :blk attempt(mode, &n);
        \\                }) {
        \\                    n += 1;
        \\                    break :done;
        \\                } else |err| switch (err) {
        \\                    error.Skip => {},
        \\                    else => |other| return other,
        \\                },
        \\            }
        \\        }
        \\        n += 5;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    if ((run(.{ .use = 0 }) catch return 1) != 10) return 2;
        \\    if ((run(.{ .use = 1 }) catch return 3) != 14) return 4;
        \\    return run(.{ .use = 2 }) catch |err| if (err == error.Fail) return 42 else return 5;
        \\}
    , "start", 42);
}

test "optional error switch narrows the captured else and only runs the selected labeled exit" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Failure = error{Closed, Full};
        \\const Pair = struct { err: ?Failure, count: usize };
        \\const Output = struct { pair: Pair };
        \\var calls: u8 = 0;
        \\fn mark() void { calls += 1; }
        \\fn send(n: u8) struct { ?(Failure || error{Canceled, WouldBlock}), usize } {
        \\    if (n == 1) return .{ error.Canceled, 0 };
        \\    if (n == 2) return .{ error.Canceled, 5 };
        \\    if (n == 3) return .{ error.Full, 7 };
        \\    if (n == 4) return .{ error.Closed, 9 };
        \\    return .{ null, 21 };
        \\}
        \\fn probe(n: u8) error{Canceled}!Output {
        \\    return .{ .pair = o: {
        \\        const send_err, const sent = send(n);
        \\        if (send_err) |err| switch (err) {
        \\            error.Canceled => |e| if (sent == 0) {
        \\                return e;
        \\            } else {
        \\                mark();
        \\                break :o .{ .err = null, .count = sent };
        \\            },
        \\            error.WouldBlock => unreachable,
        \\            else => |e| break :o .{ .err = e, .count = sent },
        \\        };
        \\        break :o .{ .err = null, .count = sent };
        \\    } };
        \\}
        \\export fn start() u8 {
        \\    const ok = probe(0) catch return 1;
        \\    if (ok.pair.err != null or ok.pair.count != 21) return 2;
        \\    const a = probe(3) catch return 3;
        \\    if (a.pair.err.? != error.Full or a.pair.count != 7) return 4;
        \\    const b = probe(4) catch return 5;
        \\    if (b.pair.err.? != error.Closed or b.pair.count != 9) return 6;
        \\    if (probe(1)) |_| return 7 else |e| if (e != error.Canceled) return 8;
        \\    if (calls != 0) return 9;
        \\    const partial = probe(2) catch return 10;
        \\    if (partial.pair.err != null or partial.pair.count != 5) return 11;
        \\    if (calls != 1) return 12;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a projected fallible record preserves the active tag and remaps residual errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const net = struct { const Stream = struct { pub const Read = struct { a: usize, b: usize, truncated: bool }; }; };
        \\const Input = union(enum) {
        \\    number: A, read: B,
        \\    const A = struct { pub const Output = u32; };
        \\    const B = struct { const E = error{Full, Closed}; pub const Output = E!net.Stream.Read; };
        \\};
        \\const Out = map: {
        \\    const info = @typeInfo(Input).@"union";
        \\    var types: [info.field_names.len]type = undefined;
        \\    for (info.field_types, &types) |F, *ty| ty.* = F.Output;
        \\    break :map @Union(.auto, info.tag_type.?, info.field_names, &types, &@splat(.{}));
        \\};
        \\fn fetch(n: u8) error{Canceled, Closed, Full}!net.Stream.Read {
        \\    if (n == 1) return error.Canceled;
        \\    if (n == 2) return error.Closed;
        \\    if (n == 3) return error.Full;
        \\    return .{ .a = 35, .b = 7, .truncated = true };
        \\}
        \\fn make(n: u8) error{Canceled}!Out {
        \\    if (n == 4) return .{ .number = 8 };
        \\    return .{ .read = fetch(n) catch |err| switch (err) {
        \\        error.Canceled => |e| return e,
        \\        else => |e| e,
        \\    } };
        \\}
        \\export fn start() u8 {
        \\    const ok = make(
    ;
    const tail =
        \\    ) catch return 1;
        \\    const saved = ok.read;
        \\    const v = saved catch return 2;
        \\    if (!v.truncated or v.a != 35 or v.b != 7) return 3;
        \\    if (make(1)) |_| return 4 else |e| if (e != error.Canceled) return 5;
        \\    const a = make(2) catch return 6;
        \\    const b = make(3) catch return 7;
        \\    const x = a.read;
        \\    const y = b.read;
        \\    if (x) |_| return 8 else |e| if (e != error.Closed) return 9;
        \\    if (y) |_| return 10 else |e| if (e != error.Full) return 11;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "0" ++ tail, "start", 42);
    try tests.checkSource(&s, prefix ++ "4" ++ tail, "start", error.ReachedUnreachable);
}

const projected_tuple =
    \\const Input = union(enum) {
    \\    number: A, pair: B,
    \\    const A = struct { pub const Output = u32; };
    \\    const B = struct { const E = error{Closed, Full}; pub const Output = struct { ?E, usize }; };
    \\};
    \\const Out = map: {
    \\    const info = @typeInfo(Input).@"union";
    \\    var types: [info.field_names.len]type = undefined;
    \\    for (info.field_types, &types) |F, *ty| ty.* = F.Output;
    \\    break :map @Union(.auto, info.tag_type.?, info.field_names, &types, &@splat(.{}));
    \\};
    \\fn make(failed: bool) !Out {
    \\    if (failed) return .{ .pair = .{ error.Full, 7 } };
    \\    return .{ .pair = .{ null, 35 } };
    \\}
;

test "a reified union result stores the error and count of a projected tuple" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, projected_tuple ++
        \\export fn start() u8 {
        \\    const a = make(true) catch return 1;
        \\    const b = make(false) catch return 2;
        \\    if (a.pair.@"0".? != error.Full) return 3;
        \\    if (b.pair.@"0" != null) return 4;
        \\    return @intCast(a.pair.@"1" + b.pair.@"1");
        \\}
    , "start", 42);
}

test "returning a projected tuple widens optional errors by name and rejects missing members" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = projected_tuple ++ "fn widen(failed: bool) struct { ?";
    const tail =
        \\, usize } {
        \\    const r = make(failed) catch unreachable;
        \\    return r.pair;
        \\}
        \\export fn start() u8 {
        \\    const a = widen(true);
        \\    const b = widen(false);
        \\    if (a.@"0".? != error.Full or b.@"0" != null) return 1;
        \\    return @intCast(a.@"1" + b.@"1");
        \\}
    ;
    try tests.checkSource(&s, head ++ "error{Full, Timeout, Closed}" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "error{Full, Timeout}" ++ tail, "start"));
}

const tuple_result =
    \\const Input = union(enum) {
    \\    number: A, pair: B,
    \\    const A = struct { pub const Output = u32; };
    \\    const B = struct { const E = error{Closed, Full}; pub const Output = struct { ?E, usize }; };
    \\    const Out = map: {
    \\        const info = @typeInfo(Input).@"union";
    \\        var types: [info.field_names.len]type = undefined;
    \\        for (info.field_types, &types) |F, *ty| ty.* = F.Output;
    \\        break :map @Union(.auto, info.tag_type.?, info.field_names, &types, &@splat(.{}));
    \\    };
    \\};
;

test "a catch arm can finish a reified union tuple without evaluating the for fallback" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, tuple_result ++
        \\fn step(i: usize, stop: usize) error{Closed, Full}!void {
        \\    if (i == stop) return error.Full;
        \\    if (i == 1) return error.Closed;
        \\}
        \\fn pick(n: usize, stop: usize) usize {
        \\    const r: Input.Out = .{ .pair = for (0..n) |i| {
        \\        step(i, stop) catch |err| switch (err) {
        \\            error.Closed => return 77,
        \\            else => |e| break .{ e, i },
        \\        };
        \\    } else .{ null, n } };
        \\    if (r.pair.@"0" == null) return r.pair.@"1";
        \\    if (r.pair.@"0".? != error.Full) return 0;
        \\    return r.pair.@"1" + 100;
        \\}
        \\export fn start() u8 {
        \\    if (pick(3, 1) != 101 or pick(1, 5) != 1) return 1;
        \\    if (pick(3, 2) != 77 or pick(0, 0) != 0) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a labeled tuple field distinguishes payload breaks, outer breaks and returns" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source = tuple_result ++
        \\const Status = error{ Canceled, Wait, Full };
        \\fn send(code: usize, n: usize) struct { ?Status, usize } {
        \\    if (code == 1) return .{ error.Wait, n };
        \\    if (code == 2) return .{ error.Canceled, n };
        \\    if (code == 3) return .{ error.Full, n };
        \\    return .{ null, n };
        \\}
        \\fn run(code: usize, n: usize) error{Canceled}!void {
        \\    done: {
        \\        const r: Input.Out = .{ .pair = pair: {
        \\            const status, const sent = send(code, n);
        \\            if (status) |err| switch (err) {
        \\                error.Canceled => |e| if (sent == 0) return e else break :pair .{ null, sent },
        \\                error.Wait => {
        \\                    if (sent != 0) break :pair .{ null, sent };
        \\                    count += 17;
        \\                    break :done;
        \\                },
        \\                else => |e| break :pair .{ e, sent },
        \\            };
        \\            break :pair .{ null, sent };
        \\        } };
        \\        if (r.pair.@"0" != null) count += 1000;
        \\        count += r.pair.@"1" + 100;
        \\    }
        \\    count += 25;
        \\}
        \\var count: usize = 0;
        \\export fn start() usize {
        \\    run(
    ;
    const tail = ") catch return 818; return count; }";
    try tests.checkSource(&s, source ++ "0, 7" ++ tail, "start", 132);
    try tests.checkSource(&s, source ++ "1, 0" ++ tail, "start", 42);
    try tests.checkSource(&s, source ++ "1, 3" ++ tail, "start", 128);
    try tests.checkSource(&s, source ++ "2, 0" ++ tail, "start", 818);
    try tests.checkSource(&s, source ++ "2, 5" ++ tail, "start", 130);
    try tests.checkSource(&s, source ++ "3, 9" ++ tail, "start", 1134);
}

test "a method tuple result resolves an optional error set in its enclosing type" {
    const head = "const Port = struct { const SendError = error{";
    const tail =
        \\};
        \\    const Failure = SendError || error{Closed};
        \\    fn send(n: u8) struct { ?Failure, usize } {
        \\        if (n == 1) return .{ error.Full, 7 };
        \\        return .{ null, 35 };
        \\    }
        \\};
        \\export fn start() u8 {
        \\    const e, const a = Port.send(1);
        \\    const f, const b = Port.send(2);
        \\    if (e.? != error.Full) return 1;
        \\    if (f != null) return 2;
        \\    return @intCast(a + b);
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "Full" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "Other, Full" ++ tail, "start", 42);
}

test "destructuring an anonymous tuple result preserves merged errors and null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const net = struct { const Socket = struct { const SendError = error{Closed, Full}; }; };
        \\fn send(n: u8) struct { ?(net.Socket.SendError || error{WouldBlock}), usize } {
        \\    if (n == 1) return .{ error.WouldBlock, 7 };
        \\    if (n == 2) return .{ error.Full, 14 };
        \\    return .{ null, 21 };
        \\}
        \\export fn start() u8 {
        \\    const e, const a = send(1);
        \\    const f, const b = send(2);
        \\    const g, const c = send(3);
        \\    if (e.? != error.WouldBlock) return 1;
        \\    if (f.? != error.Full) return 2;
        \\    if (g != null) return 3;
        \\    return @intCast(a + b + c);
        \\}
    , "start", 42);
}

test "fallible tagged returns preserve fixed byte arrays alongside mutable slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const U = union(enum) { none, data: [3]u8, owned: []u8 };
        \\fn next(n: u8) error{Bad}!U {
        \\    if (n == 0) return error.Bad;
        \\    if (n == 1) return .{ .none = {} };
        \\    return .{ .data =
    ;
    const tail =
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const a = next(1) catch return 1;
        \\    _ = a.none;
        \\    const b = next(2) catch return 2;
        \\    return b.data[0] + 2 * b.data[1] + b.data[2];
        \\}
    ;
    try tests.checkSource(&s, head ++ "[3]u8{ 13, n, 27 }" ++ tail, "start", 44);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "[2]u8{ 13, n }" ++ tail, "start"));
}

test "fallible tagged returns separate status from the active field" {
    var s = Session.init(gpa);
    defer s.deinit();
    const functions =
        \\fn choose(n: u8, text: []const u8) !U {
        \\    if (n == 0) return error.Bad;
        \\    if (n == 1) return .{ .number = 513 };
        \\    if (n == 2) return .{ .named = text[1..] };
        \\    return .{ .none = {} };
        \\}
        \\fn decode(n: u8, text: []const u8) error{Bad}!U { return try choose(n, text); }
        \\fn forward(n: u8, text: []const u8) !U { return decode(n, text); }
        \\fn probe(n: u8) usize {
        \\    const v = forward(n, "abc") catch return 11;
        \\    if (n == 2) return v.named[0] + v.named.len;
        \\    if (n == 3) { _ = v.none; return 7; }
        \\    return v.number;
        \\}
    ;
    const source = "const U = union(enum) { none, number: usize, named: []const u8 };" ++ functions;
    const reordered = "const U = union(enum) { named: []const u8, number: usize, none };" ++ functions;
    const main = "export fn main() usize { return probe(0) + probe(1) + probe(2) + probe(3); }";
    try tests.checkSource(&s, source ++ main, "main", 631);
    try tests.checkSource(&s, reordered ++ main, "main", 631);
    try tests.checkSource(&s, source ++
        \\fn saved(n: u8) usize {
        \\    const result = choose(n, "abc");
        \\    const v = result catch return 11;
        \\    return v.number;
        \\}
        \\export fn main() usize { return saved(0) + saved(1); }
    , "main", 524);
    try tests.checkSource(&s, source ++ "export fn main() usize { return probe(4); }", "main", error.ReachedUnreachable);
    const bad = source ++ "export fn main() usize { const v = bad() catch return 0; return v.number; }";
    try testing.expectError(error.TypeMismatch, s.begin(bad ++ "fn bad() error{Other}!U { return decode(1, \"a\"); }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(bad ++ "const V = union(enum) { none, number: usize, named: []const u8 }; fn bad() !V { return decode(1, \"a\"); }", "main"));
    const local = bad ++ "fn bad() !U { var a = [_]u8{1, 2}; a[0] = 3; ";
    gpa.free(try s.compile(local ++ "return .{ .named = &a }; }", "main"));
    gpa.free(try s.compile(local ++ "return choose(2, &a); }", "main"));
    gpa.free(try s.compile(local ++ "const v = try choose(2, &a); return v; }", "main"));
}

test "a fallible union consumer borrows a local slice through try" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const U = union(enum) { done, data: []const u8, buf: []u8 };
        \\fn next(bytes: []const u8) !U { return .{ .data = bytes }; }
        \\fn run() !void {
        \\    var a = [_]u8{ 11, 23 };
        \\    try check(.done, try next(&a));
        \\}
        \\export fn start() u8 { run() catch return 1; return 0; }
        \\var saved: []const u8 = "";
        \\fn check(expected: U, actual: U) !void {
        \\    if (expected != .done or actual.data[1] != 23) return error.Bad;
    ;
    try tests.checkSource(&s, source ++ "}", "start", 0);
    try tests.checkSource(&s, source ++ "saved = actual.data; }", "start", 0);
}

test "an expanded union argument shares a mutable slice across files" {
    var s = Session.init(gpa);
    defer s.deinit();
    const caller =
        \\const lib = @import("receiver.zig");
        \\export fn start() usize {
        \\    var data: [7]u8 = undefined;
        \\    const n = lib.recv(.{ .buffer = &data }) catch return 0;
        \\    return n + data[2];
        \\}
    ;
    const head =
        \\var saved: []u8 = undefined;
        \\fn publish(data: []u8) void { saved = data; }
        \\pub const Buffer = union(enum) { buffer: []u8, selection: struct { id: u16, len: usize } };
        \\pub fn recv(b: Buffer) !usize {
        \\    switch (b) {
        \\        .buffer => |slice| {
    ;
    const tail =
        \\            slice[2] = 42;
        \\            return slice.len;
        \\        },
        \\        .selection => |sel| return sel.len,
        \\    }
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = caller },
        .{ .path = "receiver.zig", .bytes = head ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 49);
    files[1].bytes = head ++ "saved = slice;" ++ tail;
    try tests.checkFiles(&s, &files, "start", 49);
    files[1].bytes = head ++ "publish(slice);" ++ tail;
    try tests.checkFiles(&s, &files, "start", 49);
}

test "a saved inferred record and its payload peer through anytype" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Item = struct { n: u8 };
        \\const Other = struct { n: u8 };
        \\fn read(n: u8) !Item {
        \\    if (n == 0) return error.Zero;
        \\    if (n == 1) return error.One;
        \\    return .{ .n = n };
        \\}
        \\fn sum(comptime T: type, a: T, b: T) u8 {
        \\    const x = a catch return 3;
        \\    const y = b catch |err| return if (err == error.One) 2 else 1;
        \\    return x.n + y.n;
        \\}
        \\inline fn check(a: anytype, b: anytype) u8 {
        \\    return sum(@TypeOf(a, b), a, b);
        \\}
        \\fn run(n: u8) u8 {
        \\    const value = read(n);
        \\    return check(
    ;
    const tail =
        \\{ .n = 20 }, value);
        \\}
        \\export fn start() u8 { return run(18) + 2 * run(0) + run(1); }
    ;
    try tests.checkSource(&s, source ++ "Item" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "Other" ++ tail, "start"));
}

test "a saved generic record result keeps inferred error names through anytype" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(comptime T: type) type { return struct { value: T }; }
        \\fn read(comptime T: type, n: T) !Box(T) {
        \\    if (n == 0) return error.Z;
        \\    if (n == 1) return error.A;
        \\    return .{ .value = n };
        \\}
        \\fn check(result: anytype) u8 {
        \\    if (result) |v| return v.value else |e| return if (e == error.Z) 5 else 12;
        \\}
        \\fn probe(n: u8) u8 { const result = read(u8, n); return check(result); }
        \\export fn start() u8 { return 2 * probe(0) + probe(1) + probe(20); }
    , "start", 42);
}

test "a saved tagged result keeps inferred error names through anytype" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { none, number: usize, named: []const u8 };
        \\fn read(n: usize) !U {
        \\    if (n == 0) return error.Z;
        \\    if (n == 1) return error.A;
        \\    return .{ .number = n };
        \\}
        \\fn check(result: anytype) u8 {
        \\    if (result) |v| return @intCast(v.number) else |e| return if (e == error.Z) 5 else 12;
        \\}
        \\fn probe(n: usize) u8 { const result = read(n); return check(result); }
        \\export fn start() u8 { return 2 * probe(0) + probe(1) + probe(20); }
    , "start", 42);
}

test "comptime fallible receiver calls copy independent tagged results into fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const U = union(enum) { none, number: usize, named: []const u8 };
        \\const Pair = struct { a: U, b: U };
        \\const Reader = struct {
        \\    bytes: []const u8,
        \\    i: usize,
        \\    fn read(self: *@This()) !U {
        \\        if (self.i == self.bytes.len) return error.End;
        \\        self.i += 1;
        \\        if (self.i == 1) return .{ .number = 513 };
        \\        return .{ .named = self.bytes[1..] };
        \\    }
        \\};
        \\fn parse(comptime bytes: []const u8) Pair {
        \\    var reader: Reader = .{ .bytes = bytes, .i = 0 };
        \\    const a = reader.read() catch |err| { if (err == error.End) unreachable; unreachable; };
        \\    const b = reader.read() catch unreachable;
        \\    return .{ .a = a, .b = b };
        \\}
        \\export fn main() usize {
    ;
    try tests.checkSource(&s, source ++ "const p = comptime parse(\"abc\"); return p.a.number + p.b.named[0]; }", "main", 611);
    try testing.expectError(error.ReachedUnreachable, s.begin(source ++ "const p = comptime parse(\"\"); return p.a.number; }", "main"));
}

test "fallible extern results copy arrays of named records with enum fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "const Code = enum(u8) { a, b, _ }; const Entry = ";
    const tail =
        \\struct { op: Code, pad: u8, flags: u16, word: u32 };
        \\pub const Table = extern struct { count: u8, words: [3]u32, entries: [5]Entry };
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn make() !lib.Table {
        \\    var t: lib.Table = undefined;
        \\    t.entries[4].flags = 39;
        \\    t.count = 17;
        \\    return t;
        \\}
        \\export fn start() u16 {
        \\    const t = make() catch return 0;
        \\    return t.entries[4].flags - t.count;
        \\}
        },
        .{ .path = "lib.zig", .bytes = head ++ "extern " ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 22);
    files[1].bytes = head ++ tail;
    try testing.expectError(error.UnsupportedUnionType, s.beginFiles(&files, "start"));
}

test "fallible record results resolve integer field aliases in their defining file" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const Index = @import("types.zig").Index;
        \\const Stat = struct { inode: Index, size: u64, kind: Kind };
        \\pub fn stat() error{Denied}!Stat { return .{ .inode = 17, .size = 59, .kind = .file }; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const file = @import("file.zig");
        \\export fn start() u64 {
        \\    const st = file.stat() catch return 1;
        \\    if (st.kind != .file) return 2;
        \\    return st.size - st.inode;
        \\}
        },
        .{ .path = "file.zig", .bytes = "const Kind = enum { dir, file };" ++ body },
        .{ .path = "types.zig", .bytes = "pub const Index = u64;" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = "pub const Index = u8;";
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "const Kind = enum { file, dir };" ++ body;
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes =
        \\const Kind = enum { file, dir };
        \\const Stat = struct { inode: u64, time: ?@import("types.zig").Time, size: u64, kind: Kind };
        \\pub fn stat() error{Denied}!Stat { return error.Denied; }
    ;
    files[2].bytes = "pub const Time = struct { ns: i96 };";
    try tests.checkFiles(&s, &files, "start", 1);
    files[0].bytes = "const file = @import(\"file.zig\"); export fn start() u64 { const st = file.stat() catch return 1; _ = st.time; return 0; }";
    try tests.checkFiles(&s, &files, "start", 1);
    files[2].bytes = "pub const Time = struct { bytes: []const u8 };";
    try tests.checkFiles(&s, &files, "start", 1);
    files[2].bytes = "pub const Time = struct { bytes: []u8 };";
    try tests.checkFiles(&s, &files, "start", 1);
}

test "declared union results preserve imported enum payloads across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const signals =
        \\pub const Signal = enum(u32) { term = 513, _ };
        \\pub const Other = enum(u32) { term = 513, _ };
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const child = @import("child.zig");
        \\fn wait() error{Denied}!child.Term { return child.get(); }
        \\export fn start() u32 {
        \\    const t = wait() catch return 1;
        \\    return @intFromEnum(t.stopped);
        \\}
        },
        .{ .path = "child.zig", .bytes =
        \\const os = @import("os.zig");
        \\pub const Term = union(enum) { exited: u8, signal: os.Signal, stopped: os.Alias };
        \\pub fn get() error{Denied}!Term {
        \\    const t = first() catch return error.Denied;
        \\    return .{ .stopped = t.signal };
        \\}
        \\fn first() error{Denied}!Term { return .{ .signal = .term }; }
        },
        .{ .path = "os.zig", .bytes = signals ++ "pub const Alias = Signal;" },
    };
    try tests.checkFiles(&s, &files, "start", 513);
    files[2].bytes = signals ++ "pub const Alias = Other;";
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    files[2].bytes = "pub const Signal = enum(u8) { term = 15, _ }; pub const Alias = Signal;";
    try tests.checkFiles(&s, &files, "start", 15);
}

test "result storage follows every imported tagged union payload across edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const mode =
        \\const windows = @import("builtin").os.tag == .windows;
        \\pub const Mode = union(enum) {
        \\    a, b, c: Extra,
        \\    const Extra = if (!windows)
    ;
    const tail = " else struct { x: u64 }; };";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\export fn start() usize {
        \\    _ = api.get() catch return @sizeOf(api.R);
        \\    return 0;
        \\}
        },
        .{ .path = "api.zig", .bytes =
        \\pub const R = struct { p: *u8, mode: @import("mode.zig").Mode };
        \\pub fn get() error{Denied}!R { return error.Denied; }
        },
        .{ .path = "mode.zig", .bytes = mode ++ " noreturn" ++ tail },
    };
    try tests.checkFiles(&s, &files, "start", 16);
    files[2].bytes = mode ++ " u64" ++ tail;
    try tests.checkFiles(&s, &files, "start", 24);
    files[2].bytes = "pub const Mode = union(enum) { a, b, c: [32]u8 };";
    try tests.checkFiles(&s, &files, "start", 48);
    files[2].bytes = "pub const Mode = union(enum) { a, b, c: [32]*u8 };";
    try testing.expectError(error.UnsupportedSignature, s.beginFiles(&files, "start"));
}

test "fallible file record results follow re-exports and preserve nominal identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Item = @import("api.zig").Item;
        \\fn make() !Item { return .{ .id = 17, .size = 42 }; }
        \\fn forward() !Item.Child { return make(); }
        \\export fn start() u64 {
        \\    const item = forward() catch return 1;
        \\    return item.size;
        \\}
        },
        .{ .path = "api.zig", .bytes = "pub const Item = @import(\"item.zig\");" },
        .{ .path = "item.zig", .bytes = "" },
        .{ .path = "other.zig", .bytes = "size: u64, id: u64," },
    };
    const child = "pub const Child = @import(\"item.zig\");";
    files[2].bytes = "id: u64, size: u64," ++ child;
    try tests.checkFiles(&s, &files, "start", 42);
    const swapped = "size: u64, id: u64,";
    files[2].bytes = swapped ++ child;
    try tests.checkFiles(&s, &files, "start", 42);
    files[2].bytes = swapped ++ "pub const Child = @import(\"other.zig\");";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[2].bytes = swapped ++ "const Child = @import(\"item.zig\");";
    try testing.expectError(error.PrivateFunction, s.compileFiles(&files, "start"));
    files[2].bytes = swapped;
    try testing.expectError(error.MissingMember, s.compileFiles(&files, "start"));
}

test "if captures the imported record or its error across layout and body edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const file = @import("file.zig");
        \\noinline fn forward() file.Error!file.Stat { return file.stat(); }
        \\fn size() error{Absent,Denied,Lost}!u64 {
        \\    if (forward()) |st| { return st.size; } else |err| return err;
        \\}
        \\export fn start() u64 {
        \\    const n = size() catch |err| return if (err == error.Denied) 73 else 91;
        \\    return n;
        \\}
        },
        .{ .path = "file.zig", .bytes = "" },
    };
    const first = "pub const Stat = struct { inode: u64, size: u64 };";
    const swapped = "pub const Stat = struct { size: u64, inode: u64 };";
    const signature = "pub const Error = error{Lost,Denied}; pub fn stat() Error!Stat { ";
    const success = "return .{ .inode = 17, .size = 42 }; }";
    files[1].bytes = first ++ signature ++ success;
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = swapped ++ signature ++ success;
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = swapped ++ signature ++ "return error.Denied; }";
    try tests.checkFiles(&s, &files, "start", 73);
    files[1].bytes = swapped ++ signature ++ "return error.Lost; }";
    try tests.checkFiles(&s, &files, "start", 91);
    try testing.expect(s.committed.?.reused > 0);
}

test "nested fallible scalar and record calls share an expanded union loan in a loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const R = struct { n: u8, text: []const u8 };
        \\const Handle = struct { ptr: *anyopaque };
        \\const Input = union(enum) { data: []const u8, done };
        \\export fn start() u8 {
        \\    var x: u8 = 3;
        \\    return run(.{ .ptr = &x }) catch 0;
        \\}
        \\fn run(h: Handle) !u8 {
        \\    var buf = [_]u8{18};
        \\    var n: u8 = 0;
        \\    for (0..2) |_| n += (try read(h, .{ .data = &buf })).n;
        \\    return n;
        \\}
        \\fn read(h: Handle, input: Input) error{Bad}!R {
        \\    return .{ .n = try number(h, input), .text = "ok" };
        \\}
        \\var saved: []const u8 = undefined;
        \\fn number(h: Handle, input: Input) error{Bad}!u8 {
        \\    const p: *u8 = @ptrCast(h.ptr);
    ;
    const end = "return input.data[0] + p.*; }";
    try tests.checkSource(&s, source ++ end, "start", 42);
    try tests.checkSource(&s, source ++ "saved = input.data; " ++ end, "start", 42);
}

test "a fallible slice follows an expanded union loan in a loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Handle = struct { ptr: *anyopaque };
        \\const Options = struct { count: usize };
        \\const Input = union(enum) { data: []const u8, done };
        \\export fn start() usize {
        \\    var x: u8 = 3;
        \\    return run(.{ .ptr = &x });
        \\}
        \\fn run(h: Handle) usize {
        \\    var buf = [_]u8{3};
        \\    var n: usize = 0;
        \\    while (n < 4) {
        \\        const bytes = read(h, .{ .data = &buf }, .{ .count = 2 }) catch return 0;
        \\        n += bytes.len;
        \\    }
        \\    return n;
        \\}
        \\var saved: []const u8 = undefined;
        \\fn read(h: Handle, input: Input, opts: Options) ![]const u8 {
        \\    const p: *u8 = @ptrCast(h.ptr);
        \\    if (p.* != input.data[0] or opts.count != 2) return error.Bad;
    ;
    try tests.checkSource(&s, source ++ "return \"ok\"; }", "start", 4);
    try tests.checkSource(&s, source ++ "saved = input.data; return \"ok\"; }", "start", 4);
}

test "a reflected field accepts static and local slices from a fallible loop call" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Row = struct { text: []const u8 };
        \\const Input = union(enum) { data: []const u8, done };
        \\const Handle = struct { ptr: *anyopaque };
        \\const Options = struct { count: usize };
        \\export fn start() u8 {
        \\    var x: u8 = 3;
        \\    const row = make(.{ .ptr = &x }, .{ .count = 2 }) catch return 0;
        \\    return row.text[1];
        \\}
        \\fn make(h: Handle, opts: Options) !Row {
        \\    var buf = [_]u8{ 3, 7 };
        \\    var row: Row = undefined;
        \\    for (0..opts.count) |_| {
        \\        inline for (@typeInfo(Row).@"struct".field_names) |name| {
        \\            @field(row, name) = try read(h, .{ .data = &buf }, opts);
        \\        }
        \\    }
        \\    return row;
        \\}
        \\fn read(h: Handle, input: Input, opts: Options) ![]const u8 {
        \\    const p: *u8 = @ptrCast(h.ptr);
        \\    if (input.data.len != opts.count or input.data[0] != p.*) return error.Bad;
    ;
    try tests.checkSource(&s, source ++ "return \"ok\"; }", "start", 'k');
    gpa.free(try s.compile(source ++ "return input.data; }", "start"));
}

test "forwarding a fallible record checks which slice reaches the caller" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const R = struct { bytes: []const u8 };
        \\fn forward() error{Bad}!R {
        \\    var local = [_]u8{3};
        \\    return make(&local);
        \\}
        \\export fn start() u8 {
        \\    const r = forward() catch return 0;
        \\    return r.bytes[0];
        \\}
        \\fn make(input: []const u8) error{Bad}!R {
        \\    if (input[0] != 3) return error.Bad;
    ;
    try tests.checkSource(&s, source ++ "return .{ .bytes = \"a\" }; }", "start", 'a');
    gpa.free(try s.compile(source ++ "return .{ .bytes = input }; }", "start"));
}

test "expanded fallible record forwarding rechecks the outer result slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const R = struct { plain: []const u8 };
        \\const U = union(enum) { data: []const u8, done };
        \\fn forward(u: U) error{Bad}!R { return make(u); }
        \\fn make(u: U) error{Bad}!R {
        \\    var r: R = .{ .plain = u.data };
        \\    var local = [_]u8{1};
        \\    set(&r, &local);
        \\    return r;
        \\}
        \\export fn start() u8 {
        \\    const r = forward(.{ .data = "a" }) catch return 0;
        \\    return r.plain[0];
        \\}
        \\fn set(r: *R, local: *const [1]u8) void {
    ;
    try tests.checkSource(&s, source ++ "if (local[0] == 0) r.plain = \"\"; }", "start", 'a');
    gpa.free(try s.compile(source ++ "r.plain = local; }", "start"));
}

test "a fallible record returns integer views after a setter reads local storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const R = struct { data: [:0]const u8, plain: []const i32 };
        \\fn make(data: []const i32) !R {
        \\    var r: R = .{ .data = "c", .plain = data };
        \\    var local = [_]i32{1};
        \\    set(&r, &local);
        \\    return r;
        \\}
        \\export fn start() i32 {
        \\    const r = make(&[_]i32{7}) catch return 0;
        \\    return @as(i32, r.data[0]) - r.plain[0];
        \\}
        \\fn set(r: *R, local: *const [1]i32) void {
    ;
    try tests.checkSource(&s, source ++ "if (local[0] == 0) r.data = \"\"; }", "start", 92);
    gpa.free(try s.compile(source ++ "r.plain = local; }", "start"));
}

test "a fallible record can copy a local element or store a nested view" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const R = struct { nested: struct { text: []const u8 }, nums: [2]u8, flag: ?bool };
        \\fn make(text: []const u8) !R {
        \\    var r: R = .{ .nested = .{ .text = text }, .nums = .{ 3, 7 }, .flag = null };
        \\    var local = [_]u8{9};
        \\    set(&r, &local);
        \\    return r;
        \\}
        \\export fn start() u8 {
        \\    const r = make("X") catch return 0;
        \\    if (r.flag != null) return 1;
        \\    return r.nested.text[0] + r.nums[0];
        \\}
        \\fn set(r: *R, local: *const [1]u8) void {
    ;
    try tests.checkSource(&s, source ++ "r.nums[0] = local[0]; }", "start", 97);
    gpa.free(try s.compile(source ++ "r.nested.text = local; }", "start"));
}

test "fallible records borrow caller bytes across try, forwarding and edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const parser =
        \\const Version = struct { major: usize, rest: []const u8 };
        \\fn parse(text: []const u8) !Version {
        \\    if (text.len < 2) return error.Short;
        \\    return .{ .major = text[0], .rest = text[1..] };
        \\}
        \\fn decode(text: []const u8) E!Version { return try parse(text); }
        \\
    ;
    const edited =
        \\const Version = struct { rest: []const u8, major: u16 };
        \\fn parse(text: []const u8) !Version {
        \\    if (text.len < 2) return error.Short;
        \\    return .{ .major = 19, .rest = text[1..] };
        \\}
        \\fn decode(text: []const u8) E!Version { const parsed = try parse(text); return parsed; }
        \\
    ;
    const body =
        \\fn forward(text: []const u8) error{Short}!Version { return decode(text); }
        \\fn probe(text: []u8) usize {
        \\    const v = forward(text) catch return 11;
        \\    text[1] = 37;
        \\    return v.major + v.rest[0] + v.rest.len;
        \\}
        \\export fn main() usize {
        \\    var a = [_]u8{ 5, 7, 9 };
        \\    return probe(&a) + probe(a[2..]);
        \\}
    ;
    const narrow = "const E = error{Short};\n";
    try tests.checkSource(&s, narrow ++ parser ++ body, "main", 55);
    try testing.expectError(error.TypeMismatch, s.begin("const E = error{Short, Other};\n" ++ parser ++ body, "main"));
    try testing.expectEqualStrings("'error.Other' not a member of destination error set", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, narrow ++ parser ++ body, "main", 55);
    try testing.expectEqual(5, s.committed.?.reused);
    try tests.checkSource(&s, narrow ++ edited ++ body, "main", 69);
}

test "a factory captures explicit error void by set and copies its status slot" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(T: type) type { return struct { result: T, tag: u8 }; }
        \\fn work() error{Stopped, Busy}!void { return error.Stopped; }
        \\fn make(tag: u8) Box(error{Stopped}!void) {
        \\    var b: Box(error{Stopped}!void) = undefined;
        \\    b.tag = tag;
        \\    return b;
        \\}
        \\export fn start() usize {
        \\    const A = Box(@typeInfo(@TypeOf(work)).@"fn".return_type.?);
        \\    if (A != Box(error{Busy, Stopped}!void)) return 1;
        \\    if (A == Box(error{Stopped}!void)) return 2;
        \\    const b = make(38);
        \\    return @sizeOf(A) + b.tag;
        \\}
    , "start", 42);
}

test "a factory copies an inferred error status without resolving the body" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Box(T: type) type { return struct { result: T, tag: u8 }; }
        \\fn work() !void { return error.Stopped; }
        \\fn make(tag: u8) Box(@typeInfo(@TypeOf(work)).@"fn".return_type.?) {
        \\    var b: Box(@typeInfo(@TypeOf(work)).@"fn".return_type.?) = undefined;
        \\    b.tag = tag;
        \\    return b;
        \\}
        \\export fn start() u8 { const b = make(42); return b.tag; }
    , "start", 42);
}

test "catch forwards an inline result containing a local pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Box = struct { data: ?*anyopaque };
        \\inline fn pack(ptr: *u8) error{Oops}!Box {
        \\    var b: Box = undefined;
        \\    b.data = ptr;
        \\    return b;
        \\}
    ;
    try tests.checkSource(&s, prefix ++
        \\export fn start() u8 {
        \\    var x: u8 = 23;
        \\    const b = pack(&x) catch return 1;
        \\    const p: *u8 = @ptrCast(b.data.?);
        \\    p.* += 19;
        \\    return x;
        \\}
    , "start", 42);
    gpa.free(try s.compile(prefix ++
        \\fn leak() Box {
        \\    var x: u8 = 23;
        \\    const b = pack(&x) catch unreachable;
        \\    return b;
        \\}
        \\export fn start() u8 { return @intFromBool(leak().data != null); }
    , "start"));
}

test "forwarded fallible record checks which argument supplies the returned pointer on replay" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Cell = struct { n: u8 };
        \\const Result = struct { ptr: *Cell, n: u8 };
        \\fn forward(input: *Cell) error{Bad}!Result {
        \\    var local = Cell{ .n = 9 };
        \\    return make(input, &local);
        \\}
        \\export fn start() u8 {
        \\    var cell = Cell{ .n = 31 };
        \\    const r = forward(&cell) catch return 1;
        \\    return r.ptr.n + r.n;
        \\}
        \\fn make(input: *Cell, temp:
    ;
    const body =
        \\) error{Bad}!Result {
        \\    if (input.n == 0) return error.Bad;
    ;
    const generic = prefix ++ " anytype" ++ body;
    const good = generic ++ "return .{ .ptr = input, .n = temp.n }; }";
    try tests.checkSource(&s, good, "start", 40);
    const result = "return .{ .ptr = temp, .n = input.n }; }";
    // Zig accepts both. bs2 cannot yet store this anytype argument in a writable pointer field.
    try testing.expectError(error.UnsupportedBody, s.begin(generic ++ result, "start"));
    const local = prefix ++ " *Cell" ++ body ++ result;
    const image = try s.compile(local, "start");
    defer gpa.free(image);
    try tests.compareFresh(gpa, local, "start", image);
    try tests.checkSource(&s, good, "start", 40);
}

test "fallible record forwarding accepts local slices and checks nominal identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const R = struct { buf: []const u8 };
        \\fn wrap(bytes: []const u8) !R { return .{ .buf = bytes }; }
        \\export fn main() u8 { const r = bad() catch return 0; return r.buf[0]; }
    ;
    const local = prefix ++ "fn bad() !R { var a = [_]u8{1}; a[0] = 3; ";
    gpa.free(try s.compile(local ++ "return wrap(&a); }", "main"));
    gpa.free(try s.compile(local ++ "const r = try wrap(&a); return r; }", "main"));
    gpa.free(try s.compile(local ++ "if (wrap(&a)) |r| { return r; } else |err| return err; }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const S = struct { buf: []const u8 }; fn bad() !S { return wrap(\"abc\"); }", "main"));
}

test "a nested setter borrows into the fallible result but a field copy owns its descriptor" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Box = struct {
        \\    state: State,
        \\    const State = struct {
        \\        path: ?[]const u8 = null,
        \\        fn create() State { return .{}; }
        \\        fn set(s: *State, text: []const u8) void { s.path = text; }
        \\    };
        \\};
        \\export fn main() u8 {
        \\    const b = open() catch return 2;
        \\    const path = b.state.path orelse return 3;
        \\    return path[0];
        \\}
        \\fn open() !Box {
        \\    var b = Box{ .state = .create() };
        \\    b.state.set("K");
        \\    var a = [_]u8{5}; a[0] = 4;
    ;
    const good = prefix ++ "var copy = b.state; copy.set(&a); return b; }";
    try tests.checkSource(&s, good, "main", 'K');
    gpa.free(try s.compile(prefix ++ "b.state.set(&a); return b; }", "main"));
    try tests.checkSource(&s, good, "main", 'K');
}

test "fallible slice calls evaluate once and keep the caller's mutable borrow" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn tail(xs: []u16, n: *u8) error{Short}![]u16 {
        \\    n.* += 1;
        \\    if (xs.len < 2) return error.Short;
        \\    return xs[1..];
        \\}
        \\fn forward(xs: []u16, n: *u8) error{Short, Other}![]u16 { return tail(xs, n); }
        \\inline fn view(xs: []u16, n: *u8) ![]u16 {
        \\    const part = try forward(xs, n);
        \\    return part;
        \\}
        \\fn probe(xs: []u16) usize {
        \\    var n: u8 = 0;
        \\    const part = view(xs, &n) catch return n;
        \\    part[0] = 500;
        \\    return xs[1] + part.len * 100 + n;
        \\}
        \\export fn main() usize {
        \\    var xs = [_]u16{1, 2, 3};
        \\    return probe(&xs) + probe(xs[2..]);
        \\}
    ;
    try tests.checkSource(&s, source, "main", 702);
}

test "fields of catch results evaluate the receiver once and keep the selected slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn read(xs: []u8, n: *u8, ok: bool) error{Bad}![]u8 {
        \\    n.* += 1;
        \\    if (!ok) return error.Bad;
        \\    return xs;
        \\}
        \\fn size(xs: []u8, n: *u8, ok: bool) usize {
        \\    return (read(xs, n, ok) catch return 7).len;
        \\}
        \\fn choose(xs: []u8, n: *u8, ok: bool, fallback: []u8) usize {
        \\    return (read(xs, n, ok) catch fallback).len;
        \\}
        \\export fn main() usize {
        \\    var xs = [_]u8{1, 2, 3};
        \\    var n: u8 = 0;
        \\    const ptr = (read(&xs, &n, true) catch unreachable).ptr;
        \\    ptr[1] = 42;
        \\    if (size(&xs, &n, true) != 3) return 1;
        \\    if (size(&xs, &n, false) != 7) return 2;
        \\    if (choose(&xs, &n, false, xs[2..]) != 1) return 3;
        \\    if (choose(&xs, &n, true, xs[2..]) != 3) return 4;
        \\    if (n != 5) return 5;
        \\    return xs[1];
        \\}
    ;
    try tests.checkSource(&s, source, "main", 42);
}

test "generic fallible views preserve byte and record alignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Entry = extern struct { n: u32 };
        \\fn view(comptime T: type, items: []T, comptime a: usize) error{Empty}![]align(if (a == 0) @alignOf(T) else a) T {
        \\    if (items.len == 0) return error.Empty;
        \\    return @alignCast(items);
        \\}
        \\fn read(bytes: []align(8) u8) u32 { return bytes[0]; }
        \\fn get(items: []Entry) u32 { return items[0].n; }
        \\export fn start() u32 {
        \\    var bytes: [1]u8 align(8) = .{13};
        \\    var items = [_]Entry{.{ .n = 29 }};
    ;
    const bytes = "const b = view(u8, &bytes, 8) catch return 1;";
    const items = "const v = view(Entry, &items, 4) catch return 2;";
    const tail = "return read(b) + get(v); }";
    try tests.checkSource(&s, head ++ bytes ++ items ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const b = view(u8, &bytes, 1) catch return 1;" ++ items ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ bytes ++ "const v = view(Entry, &items, 1) catch return 2;" ++ tail, "start"));
}

test "generic fallible record slices preserve stride and caller storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Entry = extern struct { n: u32, flags: u16 };
        \\fn view(comptime T: type, items: []T) error{Empty}![]T {
        \\    if (items.len == 0) return error.Empty;
        \\    return items[1..];
        \\}
        \\fn update(items: []Entry) u32 {
        \\    const tail = view(Entry, items) catch return 3;
        \\    tail[0].n = 29;
        \\    return items[0].n + items[1].n;
        \\}
        \\export fn start() u32 {
        \\    var items = [_]Entry{ .{ .n = 10, .flags = 1 }, .{ .n = 17, .flags = 2 } };
        \\    return update(&items) + update(items[2..]);
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "generic fallible slices preserve caller storage and replay private error sets" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn get(b: []u8, comptime _: []const u8, _: anytype) E![]u8 {
        \\    if (b.len == 0) return error.Bad;
        \\    return b[1..];
        \\}
        \\fn forward(b: []u8) error{Bad}![]u8 { return get(b, "x", .{@as(i64, 2)}); }
        \\fn view(comptime T: type, b: []T) ![]const T { return b; }
        \\fn probe(b: []u8) usize {
        \\    const part = forward(b) catch return 7;
        \\    part[0] = 40;
        \\    const v = view(u8, part) catch return 0;
        \\    return b[1] + v.len;
        \\}
        \\export fn main() usize {
        \\    var b = [_]u8{1, 2, 3};
        \\    var words = [_]u16{501};
        \\    const v = view(u16, &words) catch return 0;
        \\    return probe(&b) + probe(b[3..]) + v[0];
        \\}
    ;
    const good = "const E = error{Bad};\n" ++ body;
    try tests.checkSource(&s, good, "main", 550);
    try testing.expectError(error.TypeMismatch, s.begin("const E = error{Bad, Other};\n" ++ body, "main"));
    try testing.expectEqualStrings("'error.Other' not a member of destination error set", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, good, "main", 550);
    try testing.expectEqual(6, s.committed.?.reused);
}

test "fallible slices with a fixed child retain the comptime sentinel and caller storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "fn view(b: []u8, comptime end: u8) error{Short}![:end]";
    const body =
        \\u8 {
        \\    if (b.len == 0) return error.Short;
        \\    return b[0 .. b.len - 1 :end];
        \\}
    ;
    const start = "export fn start() usize { var b = [_]u8{ 1, 2, 37 }; const v = view(&b, ";
    const write = ") catch return 0; v[0] = 9; return b[0] + v.len + v[v.len]; }";
    try tests.checkSource(&s, head ++ body ++ start ++ "37" ++ write, "start", 48);
    try tests.checkSource(&s, head ++ body ++ start ++ "0" ++ write, "start", error.ReachedUnreachable);
    const read_only = head ++ "const " ++ body ++ start ++ "37";
    try tests.checkSource(&s, read_only ++ ") catch return 0; return v[v.len]; }", "start", 37);
    try testing.expectError(error.UnsupportedBody, s.begin(read_only ++ write, "start"));
    gpa.free(try s.compile(head ++ body ++
        \\fn escape() error{Short}![]u8 { var b = [_]u8{37}; return try view(&b, 37); }
        \\export fn start() usize { const v = escape() catch return 0; return v.len; }
    , "start"));
}

test "a pointer distance can size a returned slice without lending its scratch buffer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Options = struct { start: usize, bytes: []const u8 };
        \\fn wrap(n: usize, input: []const u8) ![]const u8 {
        \\    var buf = [_]u8{ 1, 2, 3, 4 };
        \\    const bytes = try make(.{ .start = n, .bytes = input }, &buf);
        \\    return bytes;
        \\}
        \\export fn start() usize {
        \\    const bytes = wrap(1, "a(bc") catch return 0;
        \\    return bytes.len + bytes[1];
        \\}
        \\fn make(options: Options, src: []const u8) error{Bad}![]const u8 {
        \\    if (options.start >= src.len) return error.Bad;
    ;
    const same = source ++ "const len = src[3..].ptr - src[options.start..].ptr;";
    const different = source ++ "const len = src[3..].ptr - options.bytes.ptr;";
    const result = "return options.bytes[0..len]; }";
    try tests.checkSource(&s, same ++ result, "start", 42);
    gpa.free(try s.compile(same ++ "return src[0..len]; }", "start"));
    gpa.free(try s.compile(different ++ result, "start"));
    try tests.checkSource(&s, same ++ result, "start", 42);
}

test "a fallible slice switches between static and local backing after edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn wrap() ![]const u8 {
        \\    var buf = [_]u8{ 1, 2 };
        \\    const bytes = try make(&buf);
        \\    return bytes;
        \\}
        \\export fn start() usize {
        \\    const bytes = wrap() catch return 0;
        \\    return bytes.len + bytes[1];
        \\}
        \\fn make(src: []const u8) error{Bad}![]const u8 {
        \\    if (src.len == 0) return error.Bad;
    ;
    const external = head ++ "return \"a'b\"; }";
    try tests.checkSource(&s, external, "start", 42);
    gpa.free(try s.compile(head ++ "return src; }", "start"));
    try tests.checkSource(&s, external, "start", 42);
}

test "fallible optional slices distinguish failure, null, empty and caller storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const E = error{Bad};
        \\fn get(xs: []u8, mode: u8) E!?[]u8 {
        \\    if (mode == 0) return error.Bad;
        \\    if (mode == 1) return null;
        \\    if (mode == 2) return &.{};
        \\    return xs[1..];
        \\}
        \\fn forward(xs: []u8, mode: u8) error{Bad, Other}!?[]u8 { return get(xs, mode); }
        \\fn view(xs: []u8, mode: u8) !?[]const u8 {
        \\    const opt = try forward(xs, mode);
        \\    if (opt) |part| {
        \\        if (part.len != 0) part[0] = 42;
        \\    }
        \\    return opt;
        \\}
        \\export fn main() usize {
        \\    var xs = [_]u8{8, 9, 10};
        \\    const opt = view(&xs,
    ;
    const end =
        \\    ) catch return 11;
        \\    if (opt) |part| {
        \\        if (part.len == 0) return 17;
        \\        return xs[1] + part.len + part[1];
        \\    }
        \\    return 13;
        \\}
    ;
    var bytes = [_]u8{ 8, 9, 10 };
    const model = [_]error{Bad}!?[]u8{ error.Bad, null, &.{}, bytes[1..] };
    inline for (model, 0..) |outcome, mode| {
        const expected: usize = if (outcome) |maybe| blk: {
            const part = maybe orelse break :blk 13;
            if (part.len == 0) break :blk 17;
            part[0] = 42;
            break :blk bytes[1] + part.len + part[1];
        } else |_| 11;
        try tests.checkSource(&s, source ++ std.fmt.comptimePrint("{d}", .{mode}) ++ end, "main", expected);
        if (mode != 0) try testing.expectEqual(3, s.committed.?.reused);
    }
}

test "fallible optional slice edits preserve forwarding and payload checks" {
    var s = Session.init(gpa);
    defer s.deinit();
    const main = "export fn main() usize { const opt = get() catch return 11; if (opt) |v| return v.len; return 13; }";
    const head = "fn get() error{Bad}!?[]const u8 { ";
    const empty = head ++ "return &.{}; }" ++ main;
    try tests.checkSource(&s, empty, "main", 0);
    try tests.checkSource(&s, head ++ "return null; }" ++ main, "main", 13);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectError(error.TypeMismatch, s.begin("fn get() error{Bad}![]const u8 { return \"a\"; }" ++ main, "main"));
    const id = "fn id(xs: []const u8) error{Bad}!?[]const u8 { return xs; }";
    gpa.free(try s.compile(id ++ head ++ "const xs = [_]u8{1,2}; return try id(&xs); }" ++ main, "main"));
    const plain = "export fn main() usize { const v = get() catch return 0; return v.len; }";
    try testing.expectError(error.TypeMismatch, s.begin(id ++ "fn get() error{Bad}![]const u8 { return id(\"a\"); }" ++ plain, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(id ++ "fn get() error{Bad}!?[]u8 { return id(\"a\"); }" ++ main, "main"));
    const read = "fn read() error{Bad}![]const u8 { return \"a\"; }";
    try testing.expectError(error.TypeMismatch, s.begin(read ++ head ++ "return read(); }" ++ main, "main"));
    try tests.checkSource(&s, read ++ head ++ "return try read(); }" ++ main, "main", 1);
    try tests.checkSource(&s, "fn part() ?[]const u8 { return \"ab\"; }" ++ head ++ "return part(); }" ++ main, "main", 2);
    try tests.checkSource(&s, empty, "main", 0);
}

test "fallible pointer table edits preserve optional entries, constness and sentinels" {
    var s = Session.init(gpa);
    defer s.deinit();
    const caller =
        \\export fn start() u8 {
        \\    var rows = [_]?[*:0]const u8{ "*", null };
        \\    const view = table(&rows) catch return 37;
        \\    if (view.len != 2 or view[1] != null) return 2;
        \\    return view[0].?[0];
        \\}
    ;
    const signature = "fn table(rows: []?[*:0]const u8) error{Full}!";
    const table = signature ++ "[]?[*:0]const u8 { return rows; }";
    try tests.checkSource(&s, table ++ caller, "start", 42);
    try tests.checkSource(&s, signature ++ "[]?[*:0]const u8 { _ = rows; return error.Full; }" ++ caller, "start", 37);
    const erased = signature ++ "[]const ?[*]const u8 { return rows; }";
    try tests.checkSource(&s, erased ++ caller, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(signature ++ "[]?[*]const u8 { return rows; }" ++ caller, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(signature ++ "[]?[*:0]u8 { return rows; }" ++ caller, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(signature ++ "[:null]?[*:0]const u8 { return rows; }" ++ caller, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("fn table(rows: []const ?[*:0]const u8) ![]?[*:0]const u8 { return rows; }" ++ caller, "start"));
    try tests.checkSource(&s, table ++ caller, "start", 42);
    const needs_zero =
        \\export fn start() u8 {
        \\    var rows = [_]?[*:0]const u8{"*"};
        \\    const view = table(&rows) catch return 1;
        \\    const item: ?[*:0]const u8 = view[0];
        \\    return item.?[0];
        \\}
    ;
    try tests.checkSource(&s, table ++ needs_zero, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(erased ++ needs_zero, "start"));

    try tests.checkSource(&s,
        \\fn table(rows: [:null]const ?[*:0]const u8) ![:null]const ?[*:0]const u8 { return rows; }
        \\export fn start() u8 {
        \\    var rows = [_:null]?[*:0]const u8{"*"};
        \\    const view = table(&rows) catch return 1;
        \\    if (view[view.len] != null) return 2;
        \\    return view[0].?[0];
        \\}
    , "start", 42);
}

test "a panicking errdefer terminates only the failing try exit" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn read(n: u8) error{Bad}!u8 { if (n == 0) return error.Bad; return n; }
        \\fn load(n: u8) !u8 {
        \\    errdefer @panic("failed");
        \\    const value = try read(n);
        \\    return value;
        \\}
        \\export fn start() u8 { return load(input) catch 0; }
    ;
    try tests.checkSource(&s, "const input = 42;" ++ body, "start", 42);
    try tests.checkSource(&s, "const input = 0;" ++ body, "start", error.ReachedUnreachable);
}

test "a slice return panics only on the failing catch arm" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn read(ok: bool) error{Bad}![]const u8 { if (!ok) return error.Bad; return "*"; }
        \\fn text(ok: bool) []const u8 { return read(ok) catch @panic("missing"); }
        \\export fn start() u8 { return text(enabled)[0]; }
    ;
    try tests.checkSource(&s, "const enabled = true;" ++ body, "start", 42);
    try tests.checkSource(&s, "const enabled = false;" ++ body, "start", error.ReachedUnreachable);
}

test "a noreturn call ends an optional slice return without a payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn text(ok: bool) ?[]const u8 {
        \\    if (ok) return "*";
        \\    return stop();
        \\}
        \\export fn start() u8 { return text(enabled).?[0]; }
    ;
    const source = "fn stop() noreturn { @panic(\"bad\"); }" ++ body;
    inline for (.{ "inline ", "" }) |prefix| {
        try tests.checkSource(&s, "const enabled = true;" ++ prefix ++ source, "start", 42);
        try tests.checkSource(&s, "const enabled = false;" ++ prefix ++ source, "start", error.ReachedUnreachable);
    }
    try testing.expectError(error.TypeMismatch, s.begin("const enabled = true; fn stop() void {}" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("const enabled = true; fn stop() u8 { return 1; }" ++ body, "start"));
}

test "fallible slice replay checks both the payload and the declared errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn read(ok: bool) E![]const u8 { if (!ok) return error.Bad; return "ab"; }
        \\fn forward(ok: bool) error{Bad}![]const u8 { return read(ok); }
        \\fn get(ok: bool) ![]const u8 { return try forward(ok); }
        \\fn text(ok: bool) []const u8 { return get(ok) catch return "?"; }
        \\export fn main() usize { return text(true)[1] + text(false).len; }
    ;
    const narrow = "const E = error{Bad};\n";
    try tests.checkSource(&s, narrow ++ body, "main", 99);
    try testing.expectError(error.TypeMismatch, s.begin("const E = error{Bad, Other};\n" ++ body, "main"));
    try testing.expectEqualStrings("'error.Other' not a member of destination error set", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, narrow ++ body, "main", 99);
    try testing.expectEqual(5, s.committed.?.reused);

    const main = "export fn main() usize { const v = get() catch return 0; return v[1]; }";
    try tests.checkSource(&s, "fn get() ![]const u8 { return \"ab\"; }" ++ main, "main", 'b');
    try tests.checkSource(&s, "const xs = [_]u16{1, 502}; fn get() ![]const u16 { return &xs; }" ++ main, "main", 502);
    try testing.expectEqual(0, s.committed.?.reused);
}

test "a loop in a returned switch prong retries before yielding a record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { n: u8 };
        \\fn read(n: u8) error{Retry, Bad}!Entry {
        \\    if (n == 0) return error.Retry;
        \\    if (n == 2) return error.Bad;
        \\    return .{ .n = n + 41 };
        \\}
        \\fn choose(which: bool, n: u8) !Entry {
        \\    return switch (which) {
        \\        true => blk: {
        \\            var i = n;
        \\            while (true) {
        \\                break :blk read(i) catch |e| {
        \\                    if (e == error.Retry) {
        \\                        @branchHint(.unlikely);
        \\                        i += 1;
        \\                        continue;
        \\                    } else return e;
        \\                };
        \\            }
        \\        },
        \\        false => error.Bad,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (choose(true, 2)) |_| return 1 else |e| if (e != error.Bad) return 2;
        \\    const v = choose(true, 0) catch return 3;
        \\    return v.n;
        \\}
    , "start", 42);
}

test "forward a stored fallible slice after changing its backing" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn take(buf: []u8, fail: bool) error{Bad}![]u8 {
        \\    if (fail) return error.Bad;
        \\    return buf[1..];
        \\}
        \\fn forward(buf: []u8, fail: bool) error{Another,Bad}![]const u8 {
        \\    const result = take(buf, fail);
        \\    buf[1] += 1;
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    var buf = [_]u8{ 3, 40, 9 };
        \\    if (forward(&buf, true)) |_| return 1 else |e| if (e != error.Bad) return 2;
        \\    const result = forward(&buf, false) catch return 3;
        \\    if (result.len != 2) return 4;
        \\    return result[0];
        \\}
    , "start", 42);
}

test "fallible forwarding cannot restore an erased slice sentinel" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn forward() ![:0]const u8 { return get(); }
        \\export fn main() usize {
        \\    const xs = forward() catch return 0;
        \\    return xs.len + xs[xs.len];
        \\}
    ;
    const terminated = "fn get() ![:0]const u8 { return \"abc\"; }";
    try tests.checkSource(&s, terminated ++ body, "main", 3);
    try testing.expectError(error.TypeMismatch, s.begin("fn get() ![]const u8 { return \"abc\"; }" ++ body, "main"));
    try tests.checkSource(&s, terminated ++ body, "main", 3);
    try testing.expectEqual(3, s.committed.?.reused);
}

test "an expanded copy can copy bytes or expose the temporary slice table" {
    const prefix =
        \\const Handle = struct { ptr: ?*anyopaque };
        \\var storage: [8]u8 = undefined;
        \\var saved: []const u8 = undefined;
        \\fn alloc(h: Handle, n: usize) error{Bad}![]u8 {
        \\    if (h.ptr != null) return error.Bad;
        \\    return storage[0..n];
        \\}
        \\fn get(h: Handle, x: []const u8, y: []const u8) ![]const u8 {
    ;
    const body =
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    const v = get(.{ .ptr = null }, "abc", "x*") catch return 0;
        \\    return v[1];
        \\}
        \\inline fn join(h: Handle, paths: []const []const u8) ![]const u8 {
        \\    const src = paths[1];
        \\    const dst = try alloc(h, src.len);
        \\    @memcpy(dst, src);
    ;
    const head = prefix ++ "const result = try join(h, &.{ x, y });" ++ body;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "return dst; }", "start", 42);
    // Zig accepts addresses into the temporary table. Its storage ends in get.
    gpa.free(try s.compile(head ++ "return @as([*]const u8, @ptrCast(paths.ptr))[0..16]; }", "start"));
    gpa.free(try s.compile(head ++ "saved = @as([*]const u8, @ptrCast(paths[1..].ptr))[0..16]; return dst; }", "start"));
    try tests.checkSource(&s, head ++ "return src; }", "start", 42);

    const factory = "fn handle(h: Handle) Handle { return h; }" ++ prefix ++ "const result = try join(handle(h), &.{ x, y });" ++ body;
    try tests.checkSource(&s, factory ++ "return dst; }", "start", 42);
    gpa.free(try s.compile(factory ++ "saved = @as([*]const u8, @ptrCast(paths.ptr))[0..16]; return dst; }", "start"));

    const local = prefix ++ "var buf = [_]u8{ 1, 43 }; const result = try join(h, &.{ x, buf[0..y.len] });" ++ body;
    try tests.checkSource(&s, local ++ "return dst; }", "start", 43);
    gpa.free(try s.compile(local ++ "return src; }", "start"));
    try tests.checkSource(&s, local ++ "saved = src; return dst; }", "start", 43);
    try tests.checkSource(&s, local ++ "return dst; }", "start", 43);
}

test "a fallible loop call reads and saves a loaded slice" {
    const caller =
        \\const Handle = struct { ptr: ?*anyopaque };
        \\const Row = struct { bytes: []const u8 };
        \\var saved: []const u8 = undefined;
        \\export fn start() u8 { return process(.{ .ptr = null }) catch 1; }
        \\fn process(h: Handle) !u8 {
        \\    var state = State{ .n = 0 };
        \\    var buf = [_]u8{ 21, 4 };
        \\    const row = Row{ .bytes = &buf };
        \\    var i: usize = 0;
        \\    while (i < 2) : (i += 1) try
    ;
    const body =
        \\    if (h.ptr != null) return error.Bad;
        \\    state.n += bytes[0];
    ;
    inline for (.{ false, true }) |method| {
        const head = caller ++ " " ++ (if (method)
            \\state.add(h, row.bytes);
            \\    return state.n;
            \\}
            \\const State = struct { n: u8,
            \\    inline fn add(state: *State, h: Handle, bytes: []const u8) !void {
        else
            \\add(h, &state, row.bytes);
            \\    return state.n;
            \\}
            \\const State = struct { n: u8 };
            \\inline fn add(h: Handle, state: *State, bytes: []const u8) !void {
        ) ++ body;
        const end = if (method) "} };" else "}";
        var s = Session.init(gpa);
        defer s.deinit();
        try tests.checkSource(&s, head ++ end, "start", 42);
        try tests.checkSource(&s, head ++ "saved = bytes;" ++ end, "start", 42);
        try tests.checkSource(&s, head ++ end, "start", 42);
    }
}

test "a fallible copy switches between its allocation and local source on replay" {
    const head =
        \\const Handle = struct { ptr: ?*anyopaque };
        \\var storage: [4]u8 = undefined;
        \\var saved: []const u8 = undefined;
        \\fn alloc(h: Handle, n: usize) error{Bad}![]u8 {
        \\    if (h.ptr != null) return error.Bad;
        \\    return storage[0..n];
        \\}
        \\fn get(h: Handle, n: usize) error{Bad}![]const u8 {
        \\    var buf = [_]u8{7, 42, 3};
        \\    return duplicate(h, u8, buf[0..n]);
        \\}
        \\export fn main() u8 {
        \\    const v = get(.{ .ptr = null }, 2) catch return 0;
        \\    return v[1];
        \\}
        \\fn duplicate(h: Handle, comptime T: type, src: []const T) error{Bad}![]const T {
        \\    const dst = try alloc(h, src.len);
        \\    @memcpy(dst, src);
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "return dst; }", "main", 42);
    gpa.free(try s.compile(head ++ "return src; }", "main"));
    try tests.checkSource(&s, head ++ "saved = src[dst.len - 1..]; return dst; }", "main", 42);
    try tests.checkSource(&s, head ++ "saved = dst; return dst; }", "main", 42);
}

test "a fallible copy through try rechecks the local source on a producer edit" {
    const head =
        \\const Limits = struct { max: usize };
        \\var storage: [2]u32 = undefined;
        \\fn reserve(n: usize) error{Full}![]u32 { return storage[0..n]; }
        \\fn get(limits: Limits) error{Full}![]const u32 {
        \\    var buf = [_]u32{7, 65537};
        \\    const result = try copy(limits, &buf);
        \\    return result;
        \\}
        \\export fn start() u32 {
        \\    const result = get(.{ .max = 2 }) catch return 0;
        \\    return result[1];
        \\}
        \\fn copy(limits: Limits, src: []const u32) error{Full}![]const u32 {
        \\    if (src.len > limits.max) return error.Full;
        \\    const dst = try reserve(src.len);
        \\    @memcpy(dst, src);
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "return dst; }", "start", 65537);
    gpa.free(try s.compile(head ++ "return src[1..]; }", "start"));
    try tests.checkSource(&s, head ++ "return dst; }", "start", 65537);
}

test "fallible slices accept local views and reject incompatible payloads and foreign ABI" {
    var s = Session.init(gpa);
    defer s.deinit();
    const main = "export fn main() usize { const v = get() catch return 0; return v.len; }";
    const id = "inline fn id(xs: []const u8) ![]const u8 { return xs; }";
    const local = "fn get() ![]const u8 { const xs = [_]u8{3, 4}; ";
    gpa.free(try s.compile(id ++ local ++ "return id(&xs); }" ++ main, "main"));
    const generic = "fn view(comptime T: type, xs: []const T) error{Bad}![]const T { return xs; }";
    gpa.free(try s.compile(generic ++ local ++ "return view(u8, &xs); }" ++ main, "main"));
    gpa.free(try s.compile(id ++ local ++ "const v = try id(&xs); return v; }" ++ main, "main"));
    gpa.free(try s.compile(id ++ local ++ "const v = id(&xs) catch return error.Bad; return v; }" ++ main, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(id ++ "fn get() ![]u8 { return id(\"ab\"); }" ++ main, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(id ++ "fn get() ![]const u16 { return id(\"ab\"); }" ++ main, "main"));
    const wide = "inline fn read() error{Bad, Other}![]const u8 { return \"ab\"; }";
    try testing.expectError(error.TypeMismatch, s.begin(wide ++ "fn get() error{Bad}![]const u8 { return read(); }" ++ main, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(wide ++ "export fn main() usize { _ = read(); return 0; }", "main"));
    try testing.expectError(error.UnsupportedSignature, s.begin("export fn get() ![]const u8 { return \"ab\"; }" ++ main, "main"));
}

test "catch calls the fallback exactly once and only on an error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn choose(x: u8) u8 {
        \\    const n = read(x) catch fallback(x + 1);
        \\    return n +% n;
        \\}
        \\fn read(x: u8) !u8 { if (x == 0) return error.Bad; return x; }
        \\fn fallback(x: u8) u8 { return x + 7; }
        \\export fn start() u8 { return choose(0); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    try testing.expectEqual(254, try job.input.execute(&.{255}, &.{
        .{ .arguments = &.{255}, .result = 255 << 8 },
    }, scratch, 3));
    try testing.expectEqual(16, try job.input.execute(&.{0}, &.{
        .{ .arguments = &.{0}, .result = 1 },
        .{ .arguments = &.{1}, .result = 8 },
    }, scratch, 3));
}

test "catch return joins plain bytes and fallible switch arms with distinct errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pair(b: [2]u8) error{Short}!u21 {
        \\    if (b[1] == 0) return error.Short;
        \\    return 65536 + @as(u21, b[1]);
        \\}
        \\fn triple(b: [3]u8) error{Invalid}!u21 {
        \\    if (b[2] == 0) return error.Invalid;
        \\    return b[2];
        \\}
        \\fn decode(n: u3, b: []const u8) u21 {
        \\    const v = switch (n) {
        \\        1 => b[0],
        \\        2 => pair(b[0..2].*),
        \\        3 => triple(b[0..3].*),
        \\        else => unreachable,
        \\    } catch return 17;
        \\    return v;
        \\}
        \\export fn start() u8 {
        \\    if (decode(1, "a") != 97 or decode(2, "ab") != 65634) return 1;
        \\    if (decode(3, "abc") != 99 or decode(2, "a\x00") != 17) return 2;
        \\    return @intCast(decode(3, "ab\x00"));
        \\}
    , "start", 17);
}

test "a fallible switch preserves sub-byte payloads through catch return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(x: u8) !u3 {
        \\    return switch (x) { 2...4 => 7, 9 => 1, else => error.Bad };
        \\}
        \\fn widen(n: u3) error{Bad}!u5 { return n; }
        \\fn decode(x: u8) u8 {
        \\    const n = read(x) catch return 0;
        \\    return widen(n) catch return 99;
        \\}
        \\export fn start() u8 { return decode(4) * 10 + decode(5) + decode(9); }
    , "start", 71);
}

test "catch return keeps the payload type separate from the caller result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn parse(x: u8) !u8 { if (x > 15) return error.Bad; return 15 - x; }
        \\fn decode(a: u8, b: u8) u16 {
        \\    const hi = parse(a) catch return 256;
        \\    const lo = parse(b) catch return 256;
        \\    return hi * 16 + lo;
        \\}
        \\fn fits(x: u8) bool {
        \\    const n = parse(x) catch return false;
        \\    return n <= 10;
        \\}
        \\fn wider(x: u8) i32 { return parse(x) catch return 65536; }
        \\fn check() bool {
        \\    if (decode(0, 5) != 250 or decode(16, 0) != 256 or decode(0, 16) != 256) return false;
        \\    if (wider(0) != 15 or wider(16) != 65536) return false;
        \\    return fits(15) and fits(5) and !fits(4) and !fits(16);
        \\}
        \\export fn start() u8 { return if (comptime check()) 1 else 0; }
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const input = (try s.next(arena.allocator())).?.input;
    var slots: [8]u64 = undefined;
    try testing.expectEqual(1, try input.execute(&.{}, &.{}, &slots, 1));
}

test "catch return evaluates the argument and call once, then only the selected result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn choose(x: u8) u16 {
        \\    const n = parse(read(x)) catch return record(256);
        \\    return record(n + 1);
        \\}
        \\fn read(x: u8) u8 { return x - 1; }
        \\fn parse(x: u8) !u8 { if (x == 0) return error.Bad; return x * 2; }
        \\fn record(n: u16) u16 { return n + 3; }
        \\export fn start() u16 { return choose(1); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const input = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, input.values.len);
    try testing.expectEqual(258, try input.execute(&.{128}, &.{
        .{ .arguments = &.{128}, .result = 127 },
        .{ .arguments = &.{127}, .result = 254 << 8 },
        .{ .arguments = &.{255}, .result = 258 },
    }, scratch, 2));
    try testing.expectEqual(259, try input.execute(&.{1}, &.{
        .{ .arguments = &.{1}, .result = 0 },
        .{ .arguments = &.{0}, .result = 1 },
        .{ .arguments = &.{256}, .result = 259 },
    }, scratch, 2));
}

test "comptime calls take only the selected catch arm" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn read(x: u16) !u16 { if (x == 0) return error.Bad; return x; }
        \\fn fallback(x: u16) u16 { if (x != 0) unreachable; return 23; }
        \\fn choose(x: u16) u16 { return read(x) catch fallback(x); }
        \\export fn start() u16 {
        \\    const a = comptime choose(1000);
        \\    const b = comptime choose(0);
        \\    return a + b;
        \\}
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    var slots: [8]u64 = undefined;
    try testing.expectEqual(1023, try job.input.execute(&.{}, &.{}, &slots, 1));
}

test "catch distinguishes false from failure and reaches only selected compile errors" {
    const source =
        \\fn read(x: u8) !bool { if (x == 0) return error.Bad; return false; }
        \\fn check(x: u8) u8 {
        \\    const a = read(1) catch true;
        \\    const b = read(0) catch true;
        \\    const c = read(x) catch @compileError("missing");
        \\    if (a or !b or c) unreachable;
        \\    return 42;
        \\}
        \\export fn start() u8 { return comptime check(
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(source ++ "1); }", "start");
    s.cancel();
    try testing.expectError(error.ComptimeError, s.begin(source ++ "0); }", "start"));
    try testing.expectEqualStrings("missing", s.diagnostic.?.reason.lowering);
}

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

test "a tuple discard in a test evaluates each operand before the next statement" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(
        \\fn read(x: u8) u8 { return x; }
        \\test "discard" {
        \\    var a: u8 = 250;
        \\    var b: i16 = a;
        \\    _ = .{ &a, &b };
        \\    _ = .{ read(a), read(7), read(19) };
        \\    if (b != 250) return error.Bad;
        \\    return error.SkipZigTest;
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    try testing.expectEqual(2, try job.input.execute(&.{}, &.{
        .{ .arguments = &.{250}, .result = 250 },
        .{ .arguments = &.{7}, .result = 7 },
        .{ .arguments = &.{19}, .result = 19 },
    }, scratch, 3));
}

test "nested discarded calls run once in order up to the taken return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn run(n: u8) u8 {
        \\    { const x = read(9); { if (n == 0) { { return x; } } } }
        \\    var arg = n;
        \\    if (n == 7) { { const x = read(2); arg += x; } }
        \\    else { { const x = read(3); arg -= x; } }
        \\    { _ = read(4); }
        \\    return read(arg);
        \\}
        \\fn read(x: u8) u8 { return x; }
        \\export fn start() u8 { return run(7); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    var calls = [_]ir.Call{
        .{ .arguments = &.{9}, .result = 21 },
        .{ .arguments = &.{2}, .result = 10 },
        .{ .arguments = &.{4}, .result = 22 },
        .{ .arguments = &.{17}, .result = 23 },
    };
    try testing.expectEqual(21, try job.input.execute(&.{0}, calls[0..1], scratch, 2));
    try testing.expectEqual(23, try job.input.execute(&.{7}, &calls, scratch, 4));
    calls[1] = .{ .arguments = &.{3}, .result = 5 };
    calls[3] = .{ .arguments = &.{6}, .result = 31 };
    try testing.expectEqual(31, try job.input.execute(&.{11}, &calls, scratch, 4));
}

test "comptime statement blocks match flat effects in source order" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn read(n: u8) u8 { return n; }
        \\test { comptime {
        \\    var n: u8 = 1;
        \\    { const x = read(7); { n += x; } }
        \\    {}
        \\    { const x = read(2); n *= x; }
    ;
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(source ++ "if (n != 16) unreachable; } }"));
    s.cancel();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectError(error.ReachedUnreachable, s.supply(source ++ "{ if (n == 16) unreachable; } } }"));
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

test "known guards retain loop calls before the labeled exit and skip later calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn bump(p: *u8) void { p.* += 1; }
        \\fn update(bytes: []u8) void {
        \\    done: {
        \\        if (@inComptime()) break :done;
        \\        for (0..bytes.len) |i| { bump(&bytes[i]); }
        \\        if (!@inComptime()) break :done;
        \\        bump(&bytes[0]);
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var data = [_]u8{10, 30};
        \\    update(&data);
        \\    return data[0] + data[1];
        \\}
    , "start", 42);
}

test "a captured error breaks past the success effects and keeps its type in a generic call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn code(err: anytype) u32 {
        \\    if (@typeInfo(@TypeOf(err)) != .error_set) unreachable;
        \\    if (err == error.Bad) return 3;
        \\    return 7;
        \\}
        \\fn read(input: anytype) u32 {
        \\    var n: u32 = 1;
        \\    done: {
        \\        const payload = input catch |err| {
        \\            n = code(err);
        \\            break :done;
        \\        };
        \\        _ = payload;
        \\        n += 8;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u32 {
        \\    const a: error{Other,Bad}!void = error.Bad;
        \\    const b: error{Other,Bad}!void = {};
        \\    const c: error{Other,Bad}!void = error.Other;
        \\    return read(a) * 100 + read(b) * 10 + read(c);
        \\}
    , "start", 397);
}

test "runtime labeled break joins the exchange count and skips loop writes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn flip(xs: []u8, skip: bool) usize {
        \\    var i: usize = 0;
        \\    done: {
        \\        if (skip) break :done;
        \\        while (i < xs.len / 2) : (i += 1) {
        \\            const right = xs.len - i - 1;
        \\            const saved = xs[i];
        \\            @memcpy(xs[i .. i + 1], xs[right .. right + 1]);
        \\            xs[right] = saved;
        \\        }
        \\    }
        \\    return i;
        \\}
        \\export fn start() usize {
        \\    var a = [_]u8{ 1, 2, 1, 3, 4 };
        \\    const n = flip(a[0..4], false);
        \\    const m = flip(a[1..],
    ;
    const tail =
        \\);
        \\    var digits = n * 10 + m;
        \\    for (a) |x| digits = digits * 10 + x;
        \\    return digits;
        \\}
    ;
    try tests.checkSource(&s, source ++ "true" ++ tail, "start", 20_31214);
    try tests.checkSource(&s, source ++ "false" ++ tail, "start", 22_34121);
    try tests.checkSource(&s,
        \\fn guard(x: bool) u8 { done: { if (x) break :done; } return 1; }
        \\export fn start() u8 { return guard(true); }
    , "start", 1);
}

test "a catch switch breaks past a returning tail without using its slice or running its defer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn get(n: u8) error{Bad,Skip}![]const u8 {
        \\    if (n == 1) return error.Bad;
        \\    if (n == 2) return error.Skip;
        \\    return "hello";
        \\}
        \\fn mark(hits: *u8) void { hits.* += 10; }
        \\fn run(n: u8, hits: *u8) error{Bad}!void {
        \\    if (n != 3) f: {
        \\        const v = get(n) catch |err| switch (err) {
        \\            error.Bad => |e| return e,
        \\            error.Skip => break :f,
        \\        };
        \\        defer mark(hits);
        \\        hits.* += @intCast(v.len);
        \\        return;
        \\    }
        \\    hits.* += 4;
        \\}
        \\export fn start() u8 {
        \\    var hits: u8 = 0;
        \\    run(0, &hits) catch return 1;
        \\    if (hits != 15) return 2;
        \\    run(1, &hits) catch { hits += 30; };
        \\    if (hits != 45) return 3;
        \\    run(2, &hits) catch return 5;
        \\    if (hits != 49) return 6;
        \\    run(3, &hits) catch return 7;
        \\    return hits;
        \\}
    , "start", 53);
}

test "a fallible tagged result preserves a named nested union's tag and payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Reason = union(enum) { missing, invalid: usize };
        \\const Parsed = union(enum) { ok, failure: Reason };
        \\fn parse(n: usize) error{Bad}!Parsed {
        \\    if (n == 0) return error.Bad;
        \\    if (n == 1) return .ok;
        \\    if (n == 2) return .{ .failure = .missing };
        \\    return .{ .failure = .{ .invalid = n + 10 } };
        \\}
        \\fn read(n: usize) usize {
        \\    const p = parse(n) catch |err| switch (err) { error.Bad => return 5 };
        \\    switch (p) {
        \\        .ok => return 7,
        \\        .failure => |r| switch (r) {
        \\            .missing => return 9,
        \\            .invalid => |i| return i,
        \\        },
        \\    }
        \\}
        \\export fn start() usize { return read(0) + 2 * read(1) + 3 * read(2) + 4 * read(3); }
    , "start", 98);
}

test "a guard and a loop break to one label before a returning tail" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn scan(name: []const u8) u8 {
        \\    var n: u8 = 3;
        \\    outer: {
        \\        if (name.len == 0) break :outer;
        \\        n += 2;
        \\        for (name) |c| {
        \\            switch (c) {
        \\                'a'...'z' => continue,
        \\                else => break :outer,
        \\            }
        \\        }
        \\        if (name.len == 1) return 0;
        \\        n += 2;
        \\        return n;
        \\    }
        \\    return n;
        \\}
        \\fn run(a: []const u8) u8 { return scan(a); }
        \\export fn start() u8 { return run("") + run("ab!") * 2 + run("abc") * 4 + run("a"); }
    ;
    try tests.checkSource(&s, source, "start", 41);
    try tests.checkSource(&s, "inline " ++ source, "start", 41);
}

test "a runtime labeled break bypasses a returning tail and its writes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn read(skip: bool, n: u8) u8 {
        \\    var total = n;
        \\    fallback: {
        \\        if (skip and n == 4) break :fallback;
        \\        total += 1;
        \\        if (total > 8) return 1;
        \\        return total;
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 {
        \\    return read(true, 4) * 10 + read(false, 1);
        \\}
    , "start", 42);
}

test "a final labeled break runs only the exiting scope's defers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var trace: u8 = 0;
        \\fn mark(n: u8) void { trace = trace * 10 + n; }
        \\export fn start() u8 {
        \\    defer mark(3);
        \\    done: {
        \\        defer mark(2);
        \\        defer mark(1);
        \\        break :done;
        \\    }
        \\    return trace;
        \\}
    , "start", 12);
}

test "statement blocks reject unsupported effects" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.UnsupportedBody, s.compile("export fn start() u8 { { defer unreachable; } return 1; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.compile("export fn start() u8 { done: { break :done 2; } return 1; }", "start"));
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

test "try separates successful scalar bits from failure and skip across calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try compile(&s,
        \\fn get(x: u8) !u8 {
        \\    if (x == 3) return error.Bad;
        \\    if (x == 4) return error.SkipZigTest;
        \\    return x;
        \\}
        \\fn forward(x: u8) !u8 { return get(x); }
        \\fn widen(x: u8) !u16 { return try forward(x); }
        \\fn more(x: u8) !u16 { const n = try widen(x); return n + 1; }
        \\fn finish(ok: bool) !void { if (!ok) return error.SkipZigTest; }
        \\fn wide(ok: bool) !u32 { try finish(ok); return 4294967295; }
        \\fn negative(x: i32) !i32 { if (x < 0) return x; return 1; }
        \\fn equal(x: u16) !bool { return x == 256; }
        \\test "success" {
        \\    const a = try get(1);
        \\    const b = try get(2);
        \\    const c = try more(255);
        \\    const ok = try equal(c);
        \\    if (!ok) return error.Wrong;
        \\    const wrong = try equal(0);
        \\    if (wrong) return error.Wrong;
        \\    const max = try wide(true);
        \\    if (max != 4294967295) return error.Wrong;
        \\    const d = try negative(-2147483648);
        \\    if (d != -2147483648) return error.Wrong;
        \\    if (a + b == 3) return try finish(true);
        \\    return error.Wrong;
        \\}
        \\test "failure" { const n = try more(3); _ = n; return error.SkipZigTest; }
        \\test "void skip" { const n = try wide(false); _ = n; return error.Wrong; }
        \\test "skip" { const n = try more(4); _ = n; return error.Wrong; }
    );
    defer gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 1 }, "\x00\x01\x02\x02");
}

test "direct forwarding traces only the status after deferred work" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(
        \\fn read(x: u8) error{Bad}!u8 { if (x == 0) return error.Bad; return x; }
        \\fn log() void {}
        \\fn forward(x: u8) error{Bad}!u8 { defer log(); return read(x); }
        \\test { _ = try forward(42); }
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:forward")) continue;
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        var calls: usize = 0;
        var status: ?ir.Ref = null;
        for (job.input.values) |v| switch (v.kind) {
            .call => calls += 1,
            .trace_push => |ref| {
                try testing.expectEqual(2, calls);
                try testing.expectEqual(null, status);
                status = ref;
            },
            else => {},
        };
        for ([_]u64{ 251 << 8, 1 }) |word| {
            try testing.expectEqual(word, try job.input.execute(&.{42}, &.{
                .{ .arguments = &.{42}, .result = word },
                .{ .arguments = &.{}, .result = 0 },
            }, scratch, 1));
            try testing.expectEqual(word & 255, scratch[status orelse return error.MissingPush]);
        }
        return;
    }
    return error.MissingForward;
}

test "nested try evaluates arguments once and stops at the first failed operand" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(
        \\fn read(x: u8) !u8 { return x; }
        \\fn flag() !bool { return true; }
        \\fn expect(ok: bool) !void { if (!ok) return error.Bad; }
        \\inline fn sum() !u8 { return (try read(10)) + (try read(32)); }
        \\test { try expect((try sum()) == 42 and (try flag())); }
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const input = (try s.next(a)).?.input;
    const scratch = try a.alloc(u64, input.values.len);
    try testing.expectEqual(2, try input.execute(&.{}, &.{.{ .arguments = &.{10}, .result = 2 }}, scratch, 24));
    try testing.expectEqual(1, try input.execute(&.{}, &.{
        .{ .arguments = &.{10}, .result = 10 << 8 },
        .{ .arguments = &.{32}, .result = 1 },
    }, scratch, 24));
    try testing.expectEqual(0, try input.execute(&.{}, &.{
        .{ .arguments = &.{10}, .result = 10 << 8 },
        .{ .arguments = &.{32}, .result = 32 << 8 },
        .{ .arguments = &.{}, .result = 1 << 8 },
        .{ .arguments = &.{1}, .result = 0 },
    }, scratch, 24));
    try testing.expectEqual(1, try input.execute(&.{}, &.{
        .{ .arguments = &.{10}, .result = 10 << 8 },
        .{ .arguments = &.{32}, .result = 31 << 8 },
        .{ .arguments = &.{0}, .result = 1 },
    }, scratch, 24));
}

test "a known inline error bypasses the call taking its payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(
        \\fn read(x: u8) !u8 { return x; }
        \\inline fn fail() !u8 { return error.SkipZigTest; }
        \\test { _ = try read(try fail()); }
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const failed = (try s.next(a)).?.input;
    try testing.expectEqual(2, try failed.execute(&.{}, &.{}, try a.alloc(u64, failed.values.len), 4));
}

test "an inline short circuit joins nested try errors before the caller catches them" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn flag() !bool { return true; }
        \\inline fn either(x: bool) !bool { return x or (try flag()); }
        \\export fn choose(x: bool) bool { return either(x) catch false; }
        \\export fn start() u8 { return @intFromBool(choose(false)); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const input = (try s.next(a)).?.input;
    const scratch = try a.alloc(u64, input.values.len);
    try testing.expectEqual(1, try input.execute(&.{1}, &.{}, scratch, 16));
    for ([_]u64{ 0, 1, 2, 256 }, [_]u64{ 0, 0, 0, 1 }) |bits, expected| {
        try testing.expectEqual(expected, try input.execute(&.{0}, &.{.{ .arguments = &.{}, .result = bits }}, scratch, 16));
    }
}

test "try narrows a method's inferred errors to one name across edits" {
    const head =
        \\const A = struct {
        \\    n: u8,
        \\    fn get(self: A) !u8 { if (self.n == 0) return error.
    ;
    const tail =
        \\; return self.n; }
        \\};
        \\fn run(a: A) error{Empty}!u8 { return try a.get(); }
        \\export fn start() u8 {
        \\    const value = run(.{ .n = 37 }) catch return 1;
        \\    return run(.{ .n = 0 }) catch value + 5;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "Empty" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "Other" ++ tail, "start"));
}

test "try reports the inferred set or anyerror at the propagation site" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\!void { return error.B; }
        \\fn pass() error{A}!void { try get(); }
        \\export fn start() u8 { pass() catch return 42; return 0; }
    ;
    try testing.expectError(error.TypeMismatch, s.begin("fn get() " ++ body, "start"));
    const d = s.diagnostic.?;
    try testing.expectEqualStrings("expected type 'error{A}!void', found '@typeInfo(@typeInfo(@TypeOf(root.get)).@\"fn\".return_type.?).error_union.error_set'", d.reason.lowering);
    try testing.expectEqual(27, d.location.column);
    try testing.expectEqualStrings("'error.B' not a member of destination error set", d.notes[0].message);
    try testing.expectEqualStrings("function return type declared here", d.notes[1].message);
    try testing.expectEqual(19, d.notes[1].location.column);
    try testing.expectError(error.TypeMismatch, s.begin("fn get() anyerror" ++ body, "start"));
    try testing.expectEqualStrings("expected type 'error{A}!void', found 'anyerror'", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("global error set cannot cast into a smaller set", s.diagnostic.?.notes[0].message);
}

test "nested try checks the enclosing function's error set before passing an argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try testing.expectError(error.TypeMismatch, compile(&s,
        \\fn read() error{Bad}!u8 { return 42; }
        \\fn consume(_: u8) void {}
        \\inline fn check() error{Other}!void { consume(try read()); }
        \\test { try check(); }
    ));
    try testing.expectEqualStrings("expected type 'error{Other}!void', found 'error{Bad}'", s.diagnostic.?.reason.lowering);
    try testing.expectEqualStrings("'error.Bad' not a member of destination error set", s.diagnostic.?.notes[0].message);
}

test "interpreter checks both sides of the private error result convention" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(
        \\fn get(x: u8) !u8 { if (x == 0) return error.SkipZigTest; if (x == 7) return error.Bad; return x; }
        \\inline fn twice() !u8 { const n = try get(2); return try get(n); }
        \\test { const n = try twice(); if (n != 2) return error.Bad; }
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const caller = (try s.next(a)).?.input;
    const scratch = try a.alloc(u64, caller.values.len);
    // The call script is exact: a first error must bypass the second call.
    for ([_]u64{ 1, 2 }) |status| {
        try testing.expectEqual(status, try caller.execute(&.{}, &.{.{ .arguments = &.{2}, .result = status }}, scratch, 12));
    }
    for ([_]u64{ 0x200, 0x100, 1, 2 }, [_]u64{ 0, 1, 1, 2 }) |bits, status| {
        try testing.expectEqual(status, try caller.execute(&.{}, &.{
            .{ .arguments = &.{2}, .result = 0xff00 },
            .{ .arguments = &.{255}, .result = bits },
        }, scratch, 12));
    }
    const helper = (try s.next(a)).?.input;
    const values = try a.alloc(u64, helper.values.len);
    for (0..256) |x| {
        const expected: u64 = switch (x) {
            0 => 2,
            7 => 1,
            else => x * 256,
        };
        try testing.expectEqual(expected, try helper.execute(&.{x}, &.{}, values, 8));
    }
}

test "generic results use the error set supplied by each caller" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn run(fail: bool, comptime E: type) E!void {
        \\    if (fail) return error.Stop;
        \\}
        \\export fn start() u8 {
        \\    run(false, error{Stop}) catch return 1;
        \\    run(true,
    ;
    const tail =
        \\) catch |err| {
        \\        if (err == error.Stop) return 42;
        \\        return 2;
        \\    };
        \\    return 3;
        \\}
    ;
    try tests.checkSource(&s, head ++ "error{Other, Stop}" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "error{Other}" ++ tail, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "u8" ++ tail, "start"));
    try tests.checkSource(&s, head ++ "anyerror" ++ tail, "start", 42);
}

test "explicit anyerror carries the same status and payload through IR and native calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.requestTests("root.zig", &.{});
    try testing.expectEqual(null, try s.supply(
        \\fn get(comptime T: type, x: T) anyerror!T {
        \\    if (x == 7) return error.Bad;
        \\    if (x == 3) return error.SkipZigTest;
        \\    return x;
        \\}
        \\fn check(x: u16) anyerror!void { const n = try get(u16, x); if (n != 513) return error.Bad; }
        \\test "failure" { try check(7); }
        \\test "skip" { try check(3); }
        \\test "success" { try check(513); }
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var checked = false;
    while (try s.next(a)) |job| {
        if (job.input.result == .qword) {
            const scratch = try a.alloc(u64, job.input.values.len);
            for ([_]u64{ 7, 3, 513 }, [_]u64{ 1, 2, 0x20100 }) |x, expected| {
                try testing.expectEqual(expected, try job.input.execute(&.{x}, &.{}, scratch, 8));
            }
            checked = true;
        }
        try testing.expect(try s.accept(try job.run()));
    }
    try testing.expect(checked);
    const image = try s.finish();
    defer gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 1 }, "\x01\x02\x00");
}

test "try reuses a caller only while the payload signature holds" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const callers =
        \\test { const n = try get(); if (n < 0) return error.SkipZigTest; }
        \\test "unrelated" {}
    ;
    const edits = [_]struct { [:0]const u8, usize, []const u8 }{
        .{ "fn get() !u8 { return 1; }", 0, "\x00\x00" },
        .{ "fn get() !u8 { return 255; }", 2, "\x00\x00" },
        .{ "fn get() !i8 { return -1; }", 1, "\x02\x00" },
        .{ "fn get() anyerror!u8 { return 255; }", 1, "\x00\x00" },
        .{ "fn get() anyerror!u8 { return 2; }", 2, "\x00\x00" },
        .{ "fn get() !u32 { return 4294967295; }", 1, "\x00\x00" },
    };
    for (edits) |edit| {
        const source = try gpa.printSentinel("{s}\n{s}", .{ edit[0], callers }, 0);
        defer gpa.free(source);
        const image = try compile(&s, source);
        defer s.gpa.free(image);
        try testing.expectEqual(edit[1], s.committed.?.reused);
        var fresh = Session.init(heap.allocator());
        defer fresh.deinit();
        const clean = try compile(&fresh, source);
        defer fresh.gpa.free(clean);
        try testing.expectEqualSlices(u8, clean, image);
        if (tests.native) try tests.executeOutput(image, .{ .exited = 0 }, edit[2]);
    }
    try testing.expectError(error.TypeMismatch, compile(&s, "fn get() u32 { return 1; }" ++ callers));
    try testing.expectError(error.TypeMismatch, compile(&s, "fn get() !void {}" ++ callers));
}

test "named generic errors replay both sides of try and recheck unchanged leaf bodies" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const body =
        \\fn charToDigit(c: u8, base: u8) (DigitError!u8) {
        \\    if (c >= base) return error.InvalidCharacter;
        \\    return c;
        \\}
        \\fn parseInt(comptime T: type, buf: []const u8, base: u8) ParseIntError!T {
        \\    const digit = try charToDigit(buf[0], base);
        \\    if (digit == 9) return error.Overflow;
        \\    return digit;
        \\}
        \\test { const n = try parseInt(u16, "\x07", 10); if (n != 7) return error.Wrong; }
        \\test "bad digit" { const n = parseInt(u16, "\x0a", 10) catch 513; if (n != 513) return error.Wrong; }
        \\test "overflow" { try parseOrFail(); }
        \\fn parseOrFail() ParseIntError!void { _ = try parseInt(u16, "\x09", 10); }
    ;
    const parse = "pub const ParseIntError = error{ Overflow, InvalidCharacter };\n";
    const digit = "const DigitError = error{InvalidCharacter};\n";
    const source = parse ++ digit ++ body;
    const image = try compile(&s, source);
    defer s.gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 1 }, "\x00\x00\x01");
    for ([_]struct { [:0]const u8, []const u8, u32 }{
        .{ "const ParseIntError = error{InvalidCharacter};\n" ++ digit ++ body, "Overflow", 9 },
        .{ "const ParseIntError = error{Overflow};\n" ++ digit ++ body, "InvalidCharacter", 8 },
        .{ parse ++ "const DigitError = error{};\n" ++ body, "InvalidCharacter", 4 },
        .{ parse ++ "const DigitError = error{Other};\n" ++ body, "Other", 8 },
        .{ parse ++ "const DigitError = error{InvalidCharacter, Other};\n" ++ body, "Other", 8 },
    }) |edit| {
        var fresh = Session.init(heap.allocator());
        defer fresh.deinit();
        try testing.expectError(error.TypeMismatch, compile(&fresh, edit[0]));
        try testing.expectError(error.TypeMismatch, compile(&s, edit[0]));
        try testing.expectEqual(edit[2], s.diagnostic.?.location.line);
        // At `try` the missing member explains the type mismatch. At a
        // direct error return it is still the primary diagnostic.
        const d = s.diagnostic.?;
        const member = if (edit[2] == 8) d.notes[0].message else d.reason.lowering;
        try testing.expectFmt(member, "'error.{s}' not a member of destination error set", .{edit[1]});
        try testing.expectEqualStrings(fresh.diagnostic.?.reason.lowering, s.diagnostic.?.reason.lowering);
    }
    // Rebind into the new ZIR, then remove an unused member. Only the
    // declaring leaf and its immediate caller depend on that change.
    for ([_]struct { [:0]const u8, usize }{
        .{ "const unrelated = 1;\n" ++ source, 6 },
        .{ parse ++ "const DigitError = error{InvalidCharacter, Overflow};\n" ++ body, 4 },
        .{ source, 4 },
    }) |edit| {
        const replayed = try compile(&s, edit[0]);
        defer s.gpa.free(replayed);
        try testing.expectEqual(edit[1], s.committed.?.reused);
        var fresh = Session.init(heap.allocator());
        defer fresh.deinit();
        const clean = try compile(&fresh, edit[0]);
        defer fresh.gpa.free(clean);
        try testing.expectEqualSlices(u8, clean, replayed);
    }
}

test "expanding a captured call does not specialize away runtime checks" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn f() error{A}!u8 { return 0; } export fn main() u8 { const n = f() catch |e| { ";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "_ = e; return 2; }; return n; }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "if (e == error.B) return error.Bad; return 1; }; return n; }", "main"));
    const main = "export fn main() usize { const n = g(1) catch |e| { if (e == error.A) return 2; return 1; }; return n; }";
    try testing.expectError(error.TypeMismatch, s.begin("fn g(x:u8) error{A}!usize { if (x == 2) return error.B; return 0; }" ++ main, "main"));
    try testing.expectError(error.TypeMismatch, s.begin("fn f() error{A,B}!usize { return 0; } fn g(_:u8) error{A}!usize { return try f(); }" ++ main, "main"));
}

test "a comptime failure forwarded into a capture keeps its name" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn f() !u8 { return error.B; }
        \\fn g() !u8 { return try comptime f(); }
        \\export fn main() u8 { const n = g() catch |e| { if (e == error.B) return 2; return 1; }; return n; }
    , "main", 2);
}

test "private merged errors recheck both an imported signature and its unchanged leaf" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\fn read() error{A,B,C}!u21 { return lib.decode("x"); }
        \\export fn main() u32 { return read() catch 9; }
    ;
    const lib =
        \\const All = Left || Right || error{C};
        \\const Left = Base;
        \\const Right = error{C} || Base;
        \\pub fn decode(bytes: []const u8) All!u21 {
        \\    if (bytes.len == 0) return error.B;
        \\    return 0x10ffff;
        \\}
    ;
    var files = [_]Session.Source{ .{ .path = "root.zig", .bytes = root }, .{ .path = "lib.zig", .bytes = lib ++ "\nconst Base = error{A,B};" } };
    try tests.checkFiles(&s, &files, "main", 0x10ffff);
    files[1].bytes = lib ++ "\nconst Base = error{D,B};";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "main"));
    try testing.expectEqualStrings("root.zig", s.diagnostic.?.file);
    try testing.expectEqualStrings("'error.D' not a member of destination error set", s.diagnostic.?.reason.lowering);
    files[1].bytes = lib ++ "\nconst Base = error{A,C};";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "main"));
    try testing.expectEqualStrings("lib.zig", s.diagnostic.?.file);
    try testing.expectEqualStrings("'error.B' not a member of destination error set", s.diagnostic.?.reason.lowering);
    files[1].bytes = lib ++ "\nconst Base = Left;";
    try testing.expectError(error.UnsupportedSignature, s.compileFiles(&files, "main"));
    files[1].bytes = lib ++ "\nconst Base = error{B,A,C};";
    try tests.checkFiles(&s, &files, "main", 0x10ffff);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "a type function merges errors in the helper and argument namespaces by name" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\const Src = @import("source.zig");
        \\fn parse(comptime T: type) api.Errors(Src)!T { return error.Bad; }
        \\fn checked() error{Absent,Bad,Fail,Other}!u8 { return parse(u8); }
        \\export fn main() u8 {
        \\    const n = checked() catch |err| return if (err == error.Bad) 42 else 9;
        \\    return n;
        \\}
    ;
    const api =
        \\pub fn Errors(comptime S: type) type { return Base || S.E || error{Other}; }
        \\const Base = error{Fail};
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = api },
        .{ .path = "source.zig", .bytes = "pub const E = error{Other,Bad};" },
    };
    try tests.checkFiles(&s, &files, "main", 42);
    files[2].bytes = "pub const E = error{Other};";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "main"));
    try testing.expectEqualStrings("'error.Bad' not a member of destination error set", s.diagnostic.?.reason.lowering);
    files[2].bytes = "pub const E = error{Bad};";
    files[1].bytes = "pub fn Errors(comptime S: type) type { return S.E || error{New,Fail}; }";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "main"));
    try testing.expectEqualStrings("'error.New' not a member of destination error set", s.diagnostic.?.reason.lowering);
    files[1].bytes = api;
    try tests.checkFiles(&s, &files, "main", 42);
    try testing.expectEqual(3, s.committed.?.reused);
}

test "generic error set comes directly from the pointee namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Sink = @import("sink.zig");
        \\fn write(p: anytype) @TypeOf(p.*).Failure!void { return error.Full; }
        \\export fn start() u8 {
        \\    var sink = Sink{ .n = 0 };
        \\    write(&sink) catch return 42;
        \\    return 1;
        \\}
        },
        .{ .path = "sink.zig", .bytes = "n: u8, pub const Failure = error{Full};" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = "n: u8, pub const Failure = error{Other};";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "an error set factory takes the pointee of an anytype parameter" {
    var s = Session.init(gpa);
    defer s.deinit();
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const Src = @import("source.zig");
        \\fn Errors(comptime S: type) type { return S.E || error{Other}; }
        \\fn read(p: anytype) Errors(@TypeOf(p.*))!u8 { return error.Bad; }
        \\export fn main() u8 {
        \\    var src = Src{ .n = 0 };
        \\    const n = read(&src) catch |err| return if (err == error.Bad) 42 else 1;
        \\    return n;
        \\}
        },
        .{ .path = "source.zig", .bytes = "n: u8, pub const E = error{Bad};" },
    };
    try tests.checkFiles(&s, &files, "main", 42);
    files[1].bytes = "n: u8, pub const E = error{Different};";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "main"));
}

test "bare imported errors remap into wider void and payload unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Api = @import("api.zig");
        \\fn failure(busy: bool) Api.Failure {
        \\    if (busy) return error.Busy;
        \\    return error.Zed;
        \\}
        \\fn remove(busy: bool) error{Access, Busy, Zed}!void { return failure(busy); }
        \\fn read(busy: bool) error{Access, Busy, Zed}!u32 { return failure(busy); }
        \\export fn main() u8 {
        \\    remove(true) catch |err| {
        \\        if (err != error.Busy) return 1;
        \\        _ = read(false) catch |other| {
        \\            if (other == error.Zed) return 42;
        \\            return 2;
        \\        };
        \\    };
        \\    return 0;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = "pub const Failure = error{Zed, Busy};" },
    };
    try tests.checkFiles(&s, &files, "main", 42);
    files[1].bytes = "pub const Failure = error{Zed, Busy, Other};";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "main"));
    try testing.expectEqualStrings("'error.Other' not a member of destination error set", s.diagnostic.?.reason.lowering);
}

test "nested try uses the callee's sibling error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Reader = struct {
        \\    pub const Failure = error{Closed};
        \\    fn read(ok: bool) Failure!u8 { return if (ok) 39 else error.Closed; }
        \\};
        \\const Outer = struct {
        \\    const Failure = error{Other};
        \\    fn get(ok: bool) Reader.Failure!u8 { return 1 + try Reader.read(ok); }
        \\};
        \\export fn start() u8 { return (Outer.get(true) catch 0) + (Outer.get(false) catch 2); }
    , "start", 42);
}

test "file container comptime blocks allow qualified sibling error set aliases" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Sink = struct { const Failure = error{Closed}; };
        \\const Writer = struct {
        \\    comptime { if (@sizeOf(u32) != 4) @compileError("size"); }
        \\    const Failure = Sink.Failure;
        \\    fn write(ok: bool) Failure!u8 { return if (ok) 39 else error.Closed; }
        \\};
        \\export fn start() u8 {
        \\    return (Writer.write(true) catch 0) + (Writer.write(false) catch 2);
        \\}
    , "start", 41);
}

test "nested factory method merges error sets from a captured sibling" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const First = error{Empty};
        \\const Second = error{Full};
        \\fn Store(comptime limit: u8) type {
        \\    return struct {
        \\        pub const Row = struct {
        \\            n: u8,
        \\            pub fn make(n: u8) Row { return .{ .n = n }; }
        \\            pub const CheckError = Check.OpenError || Check.ReadError;
        \\            pub fn check(self: Row) CheckError!void {
        \\                if (self.n == 0) return error.Empty;
        \\                if (self.n > limit) return error.Full;
        \\            }
        \\        };
        \\        pub const Check = struct {
        \\            pub const OpenError = First;
        \\            pub const ReadError = Second;
        \\        };
        \\    };
        \\}
        \\const Small = Store(5);
        \\fn score(n: u8) u8 {
        \\    const row = Small.Row.make(n);
        \\    row.check() catch |err| return switch (err) { error.Empty => 10, error.Full => 30 };
        \\    return 2;
        \\}
        \\export fn start() u8 {
        \\    if (score(0) != 10 or score(5) != 2 or score(6) != 30) return 0;
        \\    return 42;
        \\}
    , "start", 42);
}

test "nested factory method returns a sibling with its qualified error set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const First = error{Empty};
        \\const Second = error{Full};
        \\fn Store(comptime T: type) type {
        \\    return struct {
        \\        const Row = struct {
        \\            n: T,
        \\            fn open(self: Row) Check.OpenError!Check {
        \\                if (self.n == 0) return error.Empty;
        \\                if (self.n > 5) return error.Full;
        \\                return .{ .count = self.n };
        \\            }
        \\        };
        \\        const Check = struct {
        \\            pub const OpenError = First || Second;
        \\            count: T,
        \\        };
        \\    };
        \\}
        \\const Small = Store(u8);
        \\fn score(n: u8) u8 {
        \\    const row = Small.Row{ .n = n };
        \\    const check = row.open() catch |err| return switch (err) { error.Empty => 10, error.Full => 30 };
        \\    return check.count;
        \\}
        \\export fn start() u8 {
        \\    if (score(0) != 10 or score(2) != 2 or score(6) != 30) return 0;
        \\    return 42;
        \\}
    , "start", 42);
}

test "factory methods resolve private sibling error set aliases" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Errors = struct { const Failure = error{Stopped}; };
        \\fn Box(comptime T: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Fail = Errors.Failure;
        \\        value: T,
        \\        fn check(self: *Self) Fail!void {
        \\            if (self.value == 13) return error.Stopped;
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var box: Box(u8) = .{ .value = 13 };
        \\    box.check() catch return 43;
        \\    return 1;
        \\}
    , "start", 43);
}

test "methods resolve private sibling error sets in the declaring container" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\fn read() error{A,B}!u8 { return api.Reader.read(); }
        \\export fn start() u8 { return read() catch |err| switch (err) {
        \\    error.A => 1, error.B => 42,
        \\}; }
    ;
    const reader =
        \\pub const Reader = struct {
        \\    const Failure = Local || error{A};
        \\    pub fn read() Failure!u8 { return error.B; }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = reader ++ "const Local = error{B}; };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[1].bytes = reader ++ "const Local = error{B,C}; };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    files[1].bytes = reader ++ "const Local = error{A}; };";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
}

test "imported error sets replay the whole merge by name" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const W = @import("api.zig").Writer;
        \\fn write() W.Error!usize { return error.B; }
        \\fn checked() error{A,B,C}!usize { return write(); }
        \\export fn main() usize { return checked() catch 42; }
    ;
    const api = "pub const Writer = @import(\"writer.zig\");";
    const writer = "const File = @import(\"file.zig\"); pub const Error = File.Errors || error{A,C};";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = api },
        .{ .path = "writer.zig", .bytes = writer },
        .{ .path = "file.zig", .bytes = "pub const Errors = error{B,A};" },
    };
    try tests.checkFiles(&s, &files, "main", 42);
    files[3].bytes = "pub const Errors = error{A};";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "main"));
    try testing.expectEqualStrings("'error.B' not a member of destination error set", s.diagnostic.?.reason.lowering);
    files[3].bytes = "pub const Errors = error{B,D};";
    try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "main"));
    try testing.expectEqualStrings("'error.D' not a member of destination error set", s.diagnostic.?.reason.lowering);
    files[3].bytes = "const Errors = error{B};";
    try testing.expectError(error.PrivateFunction, s.compileFiles(&files, "main"));
    files[3].bytes = "pub const Errors = @import(\"writer.zig\").Error;";
    try testing.expectError(error.UnsupportedSignature, s.compileFiles(&files, "main"));
    // The spelling of A now comes only from writer.zig. No status changed.
    files[3].bytes = "const padding = 1; pub const Errors = error{B};";
    try tests.checkFiles(&s, &files, "main", 42);
    try testing.expectEqual(3, s.committed.?.reused);
}

test "anonymous error sets check direct returns and forwarding before packing status" {
    var s = Session.init(gpa);
    defer s.deinit();
    const caller = "test { _ = try get(); }";
    const leaf = "fn leaf() (error{InvalidCharacter}!u8) { return error.InvalidCharacter; }";
    const image = try compile(&s, leaf ++ "fn get() error{Overflow, InvalidCharacter}!u8 { return leaf(); }" ++ caller);
    defer gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 1 }, "\x01");
    try testing.expectError(error.TypeMismatch, compile(&s, leaf ++ "fn get() error{Overflow}!u8 { return leaf(); }" ++ caller));
    try testing.expectError(error.TypeMismatch, compile(&s, "fn leaf() anyerror!u8 { return 1; } fn get() error{A}!u8 { return try leaf(); }" ++ caller));
    try testing.expectError(error.TypeMismatch, compile(&s, "fn get() error{}!u8 { return error.Bad; }" ++ caller));
    try testing.expectError(error.TypeMismatch, compile(&s, "fn get(x: u8) error{A}!u8 { return if (x == 0) error.B else x; } test { _ = try get(1); }"));
    try testing.expectError(error.TypeMismatch, compile(&s, "fn leaf() error{A}!void {} fn get() error{B}!void { return leaf(); } test { try get(); }"));
}

test "wide error payloads survive forwarding and inline try without reading failed slots" {
    inline for (.{ "u64", "usize", "i64" }) |name| {
        var s = Session.init(gpa);
        defer s.deinit();
        try s.begin(comptime std.fmt.comptimePrint(
            \\fn leaf(x: {0s}, fail: bool) error{{Bad}}!{0s} {{ if (fail) return error.Bad; return x; }}
            \\fn forward(x: {0s}, fail: bool) anyerror!{0s} {{ return leaf(x, fail); }}
            \\inline fn pass(comptime U: type, x: U, fail: bool) !U {{
            \\    const n = try forward(x, fail);
            \\    return n;
            \\}}
            \\export fn probe(x: {0s}, mode: u8) {0s} {{
            \\    const n = pass({0s}, x, mode == 1) catch return 11;
            \\    return forward(n, mode == 2) catch 13;
            \\}}
            \\export fn start() u8 {{ return @intCast(probe(3, 0)); }}
        , .{name}), "start");
        var stack: [4]ir.Frame = undefined;
        var scratch: [128]u64 = undefined;
        var cells: [64]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const graph = try tests.prepareGraph(&s, "probe", &mem);
        for ([_]u64{ 0, 1, 2, 0x7fff_ffff_ffff_ffff, 0x8000_0000_0000_0000, 0xfedc_ba98_7654_3201, std.math.maxInt(u64) }) |x| {
            for ([_]u64{ x, 11, 13 }, 0..) |expected, mode| {
                mem.reset();
                try testing.expectEqual(expected, try graph.execute(&.{ x, mode }, &stack, &scratch, .{ .blocks = 32 }, &mem));
            }
        }
    }
}

test "fallible floats preserve payload bits through try and catch" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn leaf(comptime T: type, x: T, fail: bool) error{Bad}!T {
        \\    if (fail) return error.Bad;
        \\    return x;
        \\}
        \\inline fn pass(comptime T: type, x: T, fail: bool) !T {
        \\    const v = try leaf(T, x, fail);
        \\    return v;
        \\}
        \\fn narrow(bits: u32, fail: bool) u32 {
        \\    const v = pass(f32, @bitCast(bits), fail) catch return 17;
        \\    return @bitCast(v);
        \\}
        \\fn wide(bits: u64, fail: bool) u64 {
        \\    const v = pass(f64, @bitCast(bits), fail) catch return 19;
        \\    return @bitCast(v);
        \\}
        \\export fn start() u8 {
        \\    if (narrow(0xffc01234, false) != 0xffc01234) return 1;
        \\    if (wide(0xfff8000000001234, false) != 0xfff8000000001234) return 2;
        \\    if (narrow(0, true) != 17) return 3;
        \\    if (wide(0, true) != 19) return 4;
        \\    return 83;
        \\}
    , "start", 83);
}

test "generic fallible optional splats distinguish failure, null and every lane" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "@Vector(4, u32)", "[4]u32" }) |ty| {
        const source =
            \\fn get(T: type, mode: u8) !?T {
            \\    if (mode == 0) return error.Bad;
            \\    if (mode == 1) return null;
            \\    return @splat(7);
            \\}
            \\fn read(mode: u8) u32 {
            \\    const opt = get(
        ++ ty ++
            \\, mode) catch return 11;
            \\    if (opt == null) return 17;
            \\    const a = opt.?;
            \\    return a[0] + a[1] + a[2] + a[3];
            \\}
            \\export fn start() u32 {
            \\    if (read(0) != 11) return 1;
            \\    if (read(1) != 17) return 2;
            \\    return read(2);
            \\}
        ;
        try tests.checkSource(&s, source, "start", 28);
    }
}

test "fallible optionals distinguish failure, null and present values across calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn get(mode: u8) !?u13 {
        \\    if (mode == 0) return error.Bad;
        \\    if (mode == 1) return null;
        \\    return 0;
        \\}
        \\fn wide() error{Bad}!?u64 { return 0x8000000000000001; }
        \\fn ptr(p: *u8) !?*const u8 { return p; }
        \\export fn start() u8 {
        \\    var n: u8 = 42;
        \\    const p = ptr(&n) catch return 3;
        \\    const w = wide() catch return 4;
        \\    if (w.? != 0x8000000000000001) return 5;
        \\    const opt = get(
    ;
    const end = ") catch return 11; if (opt == null) return 17; if (opt.? != 0) return 6; return p.?.*; }";
    try tests.checkSource(&s, source ++ "0" ++ end, "start", 11);
    try tests.checkSource(&s, source ++ "1" ++ end, "start", 17);
    try tests.checkSource(&s, source ++ "2" ++ end, "start", 42);
    const main = "export fn start() u8 { const p = get() catch return 1; return p.?.*; }";
    gpa.free(try s.compile("fn pass(p: *u8) !?*u8 { return p; } fn get() !?*u8 { var x: u8 = 1; return pass(&x); }" ++ main, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("fn read() !?*const u8 { return null; } fn get() !?*u8 { return read(); }" ++ main, "start"));
}

test "private payloads reject unsupported signatures and dropped results" {
    var s = Session.init(gpa);
    defer s.deinit();
    const caller = "test { const n = try get(); _ = n; }";
    try testing.expectError(error.UnsupportedSignature, compile(&s, "fn get() !??u8 { return null; }" ++ caller));
    try testing.expectError(error.UnsupportedSignature, compile(&s, "const E = u8; fn get() E!u8 { return 1; }" ++ caller));
    try testing.expectError(error.UnsupportedSignature, s.compile("export fn start() !u8 { return 1; }", "start"));
    const helper = "fn get() !u8 { return 1; }";
    inline for (.{ "_ = get();", "try get();", "return get();" }) |stmt| {
        try testing.expectError(error.TypeMismatch, compile(&s, helper ++ "test { " ++ stmt ++ " }"));
    }
    try testing.expectError(error.TypeMismatch, compile(&s, helper ++ "fn bad() !i8 { return get(); } test { _ = try bad(); }"));
    try testing.expectError(error.TypeMismatch, compile(&s, "fn get() error{Bad}!u8 { return 1; } fn bad() u8 { return try get(); } test { _ = bad(); }"));
    const image = try compile(&s, helper ++ "test { const x: u16 = try get(); if (x + 255 != 256) return error.Bad; }");
    defer gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 0 }, "\x00");
}

test "try nested in an integer peer returns only from the selected inline arm" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn leaf(x: usize) error{Bad}!usize {
        \\    if (x == 0) return error.Bad;
        \\    return x;
        \\}
        \\inline fn inner(ok: bool, x: usize) error{Bad}!usize {
        \\    const value = if (ok) (try leaf(x)) + 2 else 0;
        \\    return value + 3;
        \\}
        \\fn run(ok: bool, x: usize) usize {
        \\    return inner(ok, x) catch 19;
        \\}
        \\export fn start() usize {
        \\    return run(true, 7) + run(true, 0) + run(false, 0);
        \\}
    , "start", 34);
}

test "inline try in nested enum peers only exits on the selected failing path" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum(u32) { none = 17, item = 301 };
        \\fn read(bad: bool) !u8 { if (bad) return error.Bad; return 9; }
        \\fn tag(n: u8) Tag { return if (n == 9) .item else .none; }
        \\inline fn pick(outer: bool, inner: bool, bad: bool) !u32 {
        \\    const t: Tag = if (outer) blk: {
        \\        if (!inner) break :blk .none;
        \\        break :blk tag(try read(bad));
        \\    } else .none;
        \\    return @backingInt(t) + 1;
        \\}
        \\fn run(a: bool, b: bool, bad: bool) u32 { return pick(a, b, bad) catch 7; }
        \\export fn start() u32 {
        \\    if (run(true, true, true) != 7) return 1;
        \\    if (run(true, true, false) != 302) return 2;
        \\    if (run(false, true, true) != 18) return 3;
        \\    return run(true, false, true);
        \\}
    , "start", 18);
}

test "inline try joins inside the taken arm and returns to the calling expression" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try compile(&s,
        \\fn leaf(x: u8) !u8 {
        \\    if (x == 0) return error.SkipZigTest;
        \\    if (x == 1) return error.Bad;
        \\    return x;
        \\}
        \\inline fn pick(comptime T: type, x: u8) !T {
        \\    if (x < 3) return try leaf(x);
        \\    const y = try leaf(x);
        \\    return if (y == 3) try leaf(9) else 1000;
        \\}
        \\fn run(x: u8) !u16 {
        \\    const n = try pick(u16, x);
        \\    return n + 7;
        \\}
        \\inline fn skip() !u8 { return error.SkipZigTest; }
        \\test "arms" {
        \\    const a = try run(2);
        \\    const b = try run(3);
        \\    const c = try run(4);
        \\    if (a != 9) return error.Wrong;
        \\    if (b != 16) return error.Wrong;
        \\    if (c != 1007) return error.Wrong;
        \\}
        \\test "skip" { const n = try run(0); _ = n; unreachable; }
        \\test "fail" { const n = try run(1); _ = n; unreachable; }
        \\test "known" { const n = try skip(); _ = n; unreachable; }
    );
    defer gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 1 }, "\x00\x02\x01\x02");
}

test "nested comptime try bypasses compileError on failure and selects it on success" {
    var s = Session.init(gpa);
    defer s.deinit();
    const helpers =
        \\fn leaf(x: u8) !u8 { if (x == 0) return error.SkipZigTest; return x; }
        \\inline fn pick(x: u8) !u16 {
        \\    const n = try leaf(x);
        \\    return if (n == 1) 256 else @compileError("selected");
        \\}
        \\fn outer(x: u8) !u16 { return try pick(x); }
        \\
    ;
    const image = try compile(&s, helpers ++
        \\test "skip" { _ = try comptime outer(0); unreachable; }
        \\test "success" { const n = comptime try outer(1); if (n != 256) return error.Bad; }
    );
    defer gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 0 }, "\x02\x00");
    try testing.expectError(error.ComptimeError, compile(&s, helpers ++ "test { _ = try comptime outer(2); }"));
    try testing.expectEqualStrings("selected", s.diagnostic.?.reason.lowering);
    try testing.expectEqual(4, s.diagnostic.?.location.line);
}

test "comptime block can try after an untaken function return" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try compile(&s,
        \\fn check(n: u8) !void { if (n != 7 and n != 9) return error.Bad; }
        \\test "guard" {
        \\    comptime {
        \\        const values = @typeInfo(enum(u8) { a = 7, b = 9 }).@"enum".field_values;
        \\        if (values.len != 2) return error.Small;
        \\        for (values, 0..) |n, i| {
        \\            const other = values[1 - i];
        \\            try check(n);
        \\            try check(other);
        \\        }
        \\    }
        \\}
    );
    defer gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 0 }, "\x00");
}

test "comptime payloads separate successful data, propagated errors and failed unwraps" {
    var s = Session.init(gpa);
    defer s.deinit();
    const helpers =
        \\fn get(x: i16) !i16 {
        \\    if (x == 1) return error.Bad;
        \\    if (x == 2) return error.SkipZigTest;
        \\    return x;
        \\}
        \\inline fn more(x: i16) !i32 { const y = try get(x); return y; }
        \\fn forward() !i32 { return try comptime more(2); }
        \\fn nested() !i32 { comptime { _ = try get(2); } return 3; }
        \\fn inner() !i16 { return comptime try get(1); }
        \\fn plain() i16 { return comptime try get(5); }
        \\
    ;
    const image = try compile(&s, helpers ++
        \\test "values" {
        \\    const x = comptime try more(-32768);
        \\    const y = try comptime more(32767);
        \\    if (x != -32768) return error.Wrong;
        \\    if (y != 32767) return error.Wrong;
        \\    if (plain() != 5) return error.Wrong;
        \\    comptime { const z = try get(0); if (z != 0) @compileError("wrong"); }
        \\}
        \\test "skip" { const n = try forward(); _ = n; unreachable; }
        \\test "fail" { const n = try comptime more(1); _ = n; unreachable; }
        \\test "nested block" { _ = try comptime nested(); unreachable; }
        \\test "nested inside" { _ = try comptime inner(); unreachable; }
    );
    defer gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 1 }, "\x00\x02\x01\x02\x01");
    try testing.expectError(error.ComptimeError, compile(&s, helpers ++ "test { const x = comptime try more(2); _ = x; }"));
    try testing.expectError(error.ComptimeError, compile(&s, helpers ++ "test { comptime { const x = try get(1); _ = x; } }"));
}

test "file record literals follow @This aliases across default edits" {
    const head =
        \\const Box = struct {
        \\    const Item = @This();
        \\    n: u8 =
    ;
    const tail =
        \\,
        \\    fn make() !Item {
        \\        var value = Item{};
        \\        value.n += 3;
        \\        return value;
        \\    }
        \\};
        \\export fn run() u8 {
        \\    const box = Box.make() catch return 1;
        \\    return box.n;
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, head ++ "17" ++ tail, "run", 20);
    try tests.checkSource(&s, head ++ "39" ++ tail, "run", 42);
}

test "local record literals use the same @This alias as the error payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn run() u8 {
        \\    const Box = struct {
        \\        const Item = @This();
        \\        n: u8,
        \\        fn make(n: u8) anyerror!Item {
        \\            if (n == 0) return error.Empty;
        \\            return Item{ .n = n };
        \\        }
        \\    };
        \\    const box = Box.make(42) catch return 1;
        \\    _ = Box.make(0) catch return box.n;
        \\    return 2;
        \\}
    , "run", 42);
}

test "field assignment catches a missing value with a labeled default or return" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Box = struct { a: u8 = 5, b: u8 };
        \\fn get(n: u8) !u8 { if (n == 0) return error.Empty; return n; }
        \\fn read(n: u8) !Box {
        \\    var result: Box = undefined;
        \\    const info = @typeInfo(Box).@"struct";
        \\    inline for (info.field_names, info.field_types, info.field_attrs, 0..) |name, T, attr, i| {
        \\        @field(result, name) = get(if (i == 0) 0 else n) catch |err| blk: {
        \\            if (attr.defaultValue(T)) |d| break :blk d;
        \\            return err;
        \\        };
        \\    }
        \\    return result;
        \\}
        \\export fn run() u8 {
        \\    const r = read(37) catch return 1;
        \\    if (read(0)) |_| return 2 else |e| if (e != error.Empty) return 3;
        \\    return r.a + r.b;
        \\}
    , "run", 42);
}

test "generic bare error results preserve the declared set when forwarded" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn failure(T: type, n: T) error{Busy, Lost} {
        \\    if (n == 0) return error.Lost;
        \\    return error.Busy;
        \\}
        \\fn run(n: u8) error{Abort, Busy
    ;
    const tail =
        \\}!void { return failure(u8, n); }
        \\export fn start() u8 {
        \\    if (run(0)) return 1 else |e| if (e != error.Lost) return 2;
        \\    if (run(1)) return 3 else |e| if (e != error.Busy) return 4;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, head ++ ", Lost" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "}!void { return failure(u8, n); } export fn start() u8 { run(1) catch return 42; return 0; }", "start"));
}

test "an inline return bypasses a branching trap path" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\inline fn pick(x: u8) u8 {
        \\    if (x != 0) return x + 2;
        \\    if (x == 1) unreachable;
        \\    unreachable;
        \\}
        \\noinline fn run(x: u8) u8 { return pick(x); }
        \\export fn start() u8 { return run(40); }
        \\export fn bad() u8 { return run(0); }
    ;
    try tests.checkSource(&s, source, "start", 42);
    try tests.checkSource(&s, source, "bad", error.ReachedUnreachable);
}

test "an inline return bypasses stores on the trapping edge" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\inline fn choose(n: u8, ptr: *u8) u8 {
        \\    if (n != 0) return n + 2;
        \\    ptr.* = 0;
        \\    @panic("bad");
        \\}
        \\fn run(n: u8) u8 {
        \\    var x: u8 = 3;
        \\    const result = choose(n, &x);
        \\    return result + x;
        \\}
        \\export fn start() u8 { return run(37); }
    , "start", 42);
}

test "a captured catch breaks from a value block after its side effects" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(ok: bool) error{Bad}!void { if (!ok) return error.Bad; }
        \\fn run(ok: bool, count: *u8) u8 {
        \\    const v = blk: {
        \\        check(ok) catch |err| {
        \\            if (err == error.Bad) count.* += 1;
        \\            break :blk false;
        \\        };
        \\        break :blk true;
        \\    };
        \\    return if (v) 39 else 2;
        \\}
        \\export fn start() u8 { var count: u8 = 0; return run(true, &count) + run(false, &count) + count; }
    , "start", 42);
}

test "try switch selects the slice descriptor and propagates the chosen error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn a() error{Bad}![]const u8 { return "hello"; }
        \\fn b() error{Bad}![]const u8 { return error.Bad; }
        \\fn run(choice: bool) error{Bad}!u8 {
        \\    const buf = try switch (choice) { true => a(), false => b() };
        \\    return @intCast(buf.len);
        \\}
        \\export fn start() u8 { return (run(true) catch 0) + (run(false) catch 37); }
    , "start", 42);
}

test "a captured catch binding calls its fallback only on failure" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn stop(_: anyerror) noreturn { unreachable; }
        \\fn get(n: u8) error{Bad}!u8 { if (n == 0) return error.Bad; return n; }
        \\fn read(n: u8) u8 { const v = get(n) catch |err| stop(err); return v; }
        \\export fn start() u8 { return read(42); }
    , "start", 42);
}

test "a captured catch assignment stores only the success payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn get(n: u16) error{Bad}!u16 {
        \\    if (n == 0) return error.Bad;
        \\    return n;
        \\}
        \\fn stop(_: anyerror) noreturn { unreachable; }
        \\fn read(n: u16) u16 {
        \\    var x: u16 = 9;
        \\    x = get(n) catch |err| { stop(err); };
        \\    return x;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "export fn start() u16 { return read(298); }", "start", 298);
    try tests.checkSource(&s, prefix ++ "export fn start() u16 { return read(0); }", "start", error.ReachedUnreachable);
}

test "a captured catch block ending in a noreturn call preserves the switch payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\fn get(n: u8) error{Bad}!Item {
        \\    if (n == 0) return error.Bad;
        \\    return .{ .n = n };
        \\}
        \\fn stop(_: anyerror) noreturn { unreachable; }
        \\fn read(n: u8) u8 {
        \\    const item = switch (n) {
        \\        0 => Item{ .n = 1 },
        \\        else => get(n) catch |err| { stop(err); },
        \\    };
        \\    return item.n;
        \\}
        \\export fn start() u8 { return read(41) + read(0); }
    , "start", 42);
}

test "catch captures the merged errors of a void switch" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn first() error{First}!void { return error.First; }
        \\fn second() error{Second}!void { return error.Second; }
        \\fn read(n: u8) u8 {
        \\    _ = switch (n) { 0 => first(), 1 => second(), else => {} } catch |err| {
        \\        return if (err == error.First) 30 else 10;
        \\    };
        \\    return 2;
        \\}
        \\export fn start() u8 {
        \\    if (read(0) != 30 or read(1) != 10 or read(2) != 2) return 0;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a computed error union returns optional void and scalar callbacks" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Handler = struct {
        \\    n: u8,
        \\    pub fn stop(h: *Handler, give: bool) ?void { if (give) h.n += 1 else return null; }
        \\    pub fn count(h: *Handler, give: bool) ?u8 { return if (give) h.n else null; }
        \\};
        \\fn Returned(comptime name: []const u8) type {
        \\    const R = @typeInfo(@TypeOf(@field(Handler, name))).@"fn".return_type.?;
        \\    return switch (@typeInfo(R)) { .error_union => R, else => error{}!R };
        \\}
        \\fn call(h: *Handler, comptime name: []const u8, give: bool) Returned(name) {
        \\    return @call(.auto, @field(Handler, name), .{ h, give });
        \\}
        \\export fn start() u8 {
        \\    var h: Handler = .{ .n = 19 };
        \\    const a = call(&h, "stop", true) catch |e| switch (e) {};
        \\    const b = call(&h, "stop", false) catch |e| switch (e) {};
        \\    const c = call(&h, "count", true) catch |e| switch (e) {};
        \\    const d = call(&h, "count", false) catch |e| switch (e) {};
        \\    return @as(u8, if (a != null) 20 else 0) + @as(u8, if (b == null) 2 else 0) + (c orelse 0) + (d orelse 0);
        \\}
    , "start", 42);
}

test "a caught value break joins past a continuing fallback" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn access(n: u8) error{ NotFound, Denied }!void {
        \\    if (n == 1) return error.NotFound;
        \\    if (n == 2) return error.Denied;
        \\}
        \\fn count(items: []const u8, check: bool) u8 {
        \\    var sum: u8 = 0;
        \\    for (items) |n| {
        \\        if (check) {
        \\            const exists = blk: {
        \\                access(n) catch |err| switch (err) {
        \\                    error.NotFound => break :blk false,
        \\                    else => continue,
        \\                };
        \\                break :blk true;
        \\            };
        \\            if (exists) continue;
        \\        }
        \\        sum += 14;
        \\    }
        \\    return sum;
        \\}
        \\export fn start() u8 {
        \\    return count(&.{ 0, 1, 2, 3, 1 }, true) + count(&.{5}, false);
        \\}
    , "start", 42);
}

test "a caught value break joins past a returning fallback" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn access(n: u8) error{ Busy, Gone }!void {
        \\    if (n == 1) return error.Busy;
        \\    if (n == 2) return error.Gone;
        \\}
        \\fn weight(n: u8) u8 {
        \\    const w: u8 = blk: {
        \\        access(n) catch |err| switch (err) {
        \\            error.Busy => break :blk 5,
        \\            else => return 30,
        \\        };
        \\        break :blk 7;
        \\    };
        \\    return w;
        \\}
        \\export fn start() u8 { return weight(0) + weight(1) + weight(2); }
    , "start", 42);
}

test "a union call result enters an optional error payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Loc = struct { line: u8 };
        \\const Value = union(enum) { one: Loc, many: []const Loc };
        \\const Handler = struct {
        \\    n: u8,
        \\    pub fn find(h: *Handler, k: u8) ?Value {
        \\        if (k == 0) return null;
        \\        if (k == 1) return .{ .one = .{ .line = h.n } };
        \\        return .{ .many = &.{ .{ .line = 1 }, .{ .line = 2 } } };
        \\    }
        \\};
        \\fn call(h: *Handler, k: u8) error{Bad}!?Value {
        \\    if (k == 9) return error.Bad;
        \\    return h.find(k);
        \\}
        \\fn score(h: *Handler, k: u8) u8 {
        \\    const v = call(h, k) catch return 10;
        \\    const x = v orelse return 5;
        \\    return switch (x) { .one => |l| l.line, .many => |m| m[1].line + 3 };
        \\}
        \\export fn start() u8 {
        \\    var h: Handler = .{ .n = 22 };
        \\    return score(&h, 0) + score(&h, 1) + score(&h, 2) + score(&h, 9);
        \\}
    , "start", 42);
}

test "error unions with different sets join across switch arms" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = enum { off, next, last, bad };
        \\const Task = struct { id: ?*const u8, extra: u8 };
        \\var slot: u8 = 5;
        \\fn begin(kind: u8) error{ Busy, Limit }!Task {
        \\    if (kind == 1) return error.Limit;
        \\    return .{ .id = &slot, .extra = kind };
        \\}
        \\fn retry(kind: u8) error{ Gone, Busy }!Task {
        \\    if (kind == 1) return error.Gone;
        \\    return .{ .id = null, .extra = kind };
        \\}
        \\fn choose(state: State, kind: u8) u8 {
        \\    if (task: switch (state) {
        \\        .off => return 3,
        \\        .next => {
        \\            slot += 1;
        \\            break :task begin(kind);
        \\        },
        \\        .last => retry(kind),
        \\        .bad => retry(1),
        \\    }) |t| {
        \\        return t.extra + if (t.id) |id| id.* else 9;
        \\    } else |e| return switch (e) {
        \\        error.Limit => 4,
        \\        error.Gone => 6,
        \\        error.Busy => 90,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    return choose(.off, 0) + choose(.next, 1) + choose(.next, 2) + choose(.last, 1) + choose(.last, 2) - choose(.bad, 0) + 15;
        \\}
    , "start", 42);
}

test "labeled tagged switch arms join their break values" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = union(enum) { off, on: u8, raw };
        \\var slot: u8 = 0;
        \\fn step(k: u8) error{ Busy, Limit }!u8 {
        \\    return if (k == 0) error.Busy else k;
        \\}
        \\fn again(k: u8) error{Gone}!u8 {
        \\    return if (k == 0) error.Gone else k;
        \\}
        \\var mode: Mode = .off;
        \\fn choose(next: Mode, k: u8) u8 {
        \\    mode = next;
        \\    if (work: switch (mode) {
        \\        .off => return 2,
        \\        .on => {
        \\            slot += 10;
        \\            break :work step(k);
        \\        },
        \\        .raw => again(k),
        \\    }) |v| {
        \\        return v;
        \\    } else |e| return if (e == error.Busy) 3 else 4;
        \\}
        \\export fn start() u8 {
        \\    return choose(.off, 1) + choose(.{ .on = 1 }, 5) + choose(.{ .on = 1 }, 0) + choose(.raw, 8) + choose(.raw, 0) + slot;
        \\}
    , "start", 42);
}

test "an optional record slice crosses a computed error union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Edit = struct { line: u8, text: []const u8 };
        \\const Handler = struct {
        \\    edits: [2]Edit,
        \\    pub fn format(h: *Handler, k: u8) error{Bad}!?[]const Edit {
        \\        if (k == 9) return error.Bad;
        \\        return if (k == 0) null else h.edits[0..k];
        \\    }
        \\    pub fn plain(h: *Handler, k: u8) ?[]const Edit { return if (k == 0) null else h.edits[0..k]; }
        \\};
        \\fn Returned(comptime name: []const u8) type {
        \\    const func = @field(Handler, name);
        \\    const R = switch (@typeInfo(@TypeOf(func))) { .@"fn" => |info| info.return_type.?, else => unreachable };
        \\    return switch (@typeInfo(R)) { .error_union, .error_set => R, else => error{}!R };
        \\}
        \\fn call(h: *Handler, comptime name: []const u8, k: u8) Returned(name) {
        \\    return @call(.auto, @field(Handler, name), .{ h, k });
        \\}
        \\fn score(value: ?[]const Edit) u8 {
        \\    const edits = value orelse return 1;
        \\    return edits[edits.len - 1].line + @as(u8, @intCast(edits.len));
        \\}
        \\export fn start() u8 {
        \\    var h: Handler = .{ .edits = .{ .{ .line = 7, .text = "a" }, .{ .line = 10, .text = "b" } } };
        \\    var sum: u8 = 0;
        \\    for ([_]u8{ 0, 1, 2, 9 }) |k| sum += if (call(&h, "format", k)) |v| score(v) else |_| 9;
        \\    sum += if (call(&h, "plain", 2)) |v| score(v) else |_| 9;
        \\    sum += if (call(&h, "plain", 0)) |v| score(v) else |_| 9;
        \\    return sum - 1;
        \\}
    , "start", 42);
}

test "a union stores named merged and inline error sets" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const A = error{ X, Y };
        \\const B = A || error{Z};
        \\const Fail = union(enum) { none, a: A, b: B, c: error{ Q, Z } };
        \\const G = struct { n: u8, fail: Fail };
        \\var g: G = .{ .n = 4, .fail = .none };
        \\fn pick(k: u8) B!u8 {
        \\    return if (k == 1) error.Z else k;
        \\}
        \\fn set(k: u8) void {
        \\    if (pick(k)) |v| {
        \\        g.fail = .{ .a = if (v == 0) error.X else error.Y };
        \\    } else |e| {
        \\        g.fail = .{ .b = e };
        \\    }
        \\}
        \\fn score(f: Fail) u8 {
        \\    return switch (f) {
        \\        .none => 0,
        \\        .a => |e| switch (e) {
        \\            error.X => 1,
        \\            error.Y => 2,
        \\        },
        \\        .b => |e| if (e == error.Z) 10 else 3,
        \\        .c => |e| if (e == error.Q) 20 else 5,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var t: u8 = score(g.fail);
        \\    set(0);
        \\    t += score(g.fail);
        \\    set(1);
        \\    t += score(g.fail);
        \\    set(2);
        \\    t += score(g.fail);
        \\    g.fail = .{ .c = error.Q };
        \\    const copy = g.fail;
        \\    t += score(copy) + g.n;
        \\    return if (copy == .c) t + 5 else 0;
        \\}
    , "start", 42);
}

test "a union payload error leaves a global record field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Failure = union(enum) { none, spawn: error{ Busy, Limit }, ipc: error{Gone} };
        \\const Task = struct { id: ?*const u8, done: void };
        \\const State = struct { task: ?Task, failure: Failure, n: u8 };
        \\var state: State = .{ .task = null, .failure = .none, .n = 4 };
        \\fn begin(kind: u8) error{ Busy, Limit }!Task {
        \\    if (kind == 1) return error.Limit;
        \\    return .{ .id = &state.n, .done = {} };
        \\}
        \\fn run(kind: u8) void {
        \\    if (begin(kind)) |task| {
        \\        state.task = task;
        \\    } else |err| {
        \\        state.failure = .{ .spawn = err };
        \\        return;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    run(0);
        \\    if (state.failure != .none) return 1;
        \\    const before = state.n;
        \\    run(1);
        \\    return switch (state.failure) { .none, .ipc => 3, .spawn => |e| if (e == error.Limit) 38 + before else 4 };
        \\}
    , "start", 42);
}

test "a computed parameter can be void or a declared record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { uri: []const u8, n: u32 };
        \\const Open = struct { doc: Item, k: u32 };
        \\fn ParamsType(comptime m: []const u8) type {
        \\    if (m[0] == 'e') return void;
        \\    return Open;
        \\}
        \\fn show(ptr: *const anyopaque, comptime m: []const u8) u32 {
        \\    const p: *const ParamsType(m) = @ptrCast(@alignCast(ptr));
        \\    return p.doc.n + p.k + @as(u32, @intCast(p.doc.uri.len));
        \\}
        \\fn send(total: *u32, comptime m: []const u8, params: ParamsType(m)) void {
        \\    if (m[0] == 'e') {
        \\        total.* += 1;
        \\    } else total.* += show(@ptrCast(&params), m);
        \\}
        \\export fn start() u8 {
        \\    var t: u32 = 0;
        \\    const uri: []const u8 = "abc";
        \\    send(&t, "exit", {});
        \\    send(&t, "open", .{ .doc = .{ .uri = uri, .n = 30 }, .k = 8 });
        \\    return @intCast(t);
        \\}
    , "start", 42);
}

test "a computed type returns a named record after a branch" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Open = struct { k: u32 };
        \\fn P(comptime m: u8) type {
        \\    if (m == 0) return u8;
        \\    return Open;
        \\}
        \\export fn start() u8 {
        \\    const a: P(1) = .{ .k = 40 };
        \\    const b: P(0) = 2;
        \\    return @intCast(a.k + b);
        \\}
    , "start", 42);
}

test "a conditional root constant selects an imported record alias" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const dep = @import("dep.zig");
        \\const chosen = if (dep.flag) dep.other else dep.preferred;
        \\fn run(a: dep.Alloc, n: u8) u8 { return a.table.f(a.ptr, n); }
        \\export fn start() u8 { return run(chosen, 2); }
        },
        .{ .path = "dep.zig", .bytes =
        \\pub const flag = false;
        \\pub const Table = struct { f: *const fn (*anyopaque, u8) u8 };
        \\pub const Alloc = struct { ptr: *anyopaque, table: *const Table };
        \\fn add(_: *anyopaque, n: u8) u8 { return n + 40; }
        \\fn sub(_: *anyopaque, n: u8) u8 { return n - 1; }
        \\var cell: u8 = 0;
        \\const plus: Table = .{ .f = add };
        \\const minus: Table = .{ .f = sub };
        \\pub const other: Alloc = .{ .ptr = &cell, .table = &minus };
        \\pub const preferred: Alloc = if (flag) .{ .ptr = &cell, .table = &minus } else .{ .ptr = &cell, .table = &plus };
        },
    }, "start", 42);
}

test "a record stores nested arrays of slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Data = struct { state: enum { unused, ready }, n: u8 };
        \\const Buffer = struct {
        \\    n: u8,
        \\    bufs: [3][8]u8,
        \\    vecs: [3][1][]u8,
        \\    data: [3]Data,
        \\};
        \\fn run(b: *Buffer) u8 {
        \\    for (&b.vecs, &b.bufs, 0..) |*vec, *buf, i| {
        \\        vec.* = .{buf[i..]};
        \\        buf[i] = @intCast(i + 5);
        \\    }
        \\    b.vecs[1][0][1] = 9;
        \\    return b.bufs[1][2] + b.vecs[2][0][0] + @as(u8, @intCast(b.vecs[1][0].len + b.vecs[2][0].len));
        \\}
        \\export fn start() u8 {
        \\    var b: Buffer = undefined;
        \\    b.bufs[1][2] = 13;
        \\    b.n = 0;
        \\    b.vecs[0][0] = &.{};
        \\    return run(&b) + 13;
        \\}
    , "start", 42);
}

test "an untagged union array field forwards as a slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct { prev: u32, next: u32 };
        \\const Storage = union {
        \\    unused: Node,
        \\    done: struct { node: u32, result: [3]u64 },
        \\};
        \\const Batch = struct {
        \\    storage: []Storage,
        \\    head: u32,
        \\    fn init(storage: []Storage) Batch {
        \\        for (storage, 0..) |*op, i| op.* = .{ .unused = .{ .prev = @intCast(i), .next = @intCast(i + 1) } };
        \\        storage[storage.len - 1].unused.next = 40;
        \\        return .{ .storage = storage, .head = 0 };
        \\    }
        \\};
        \\const Buffer = struct { n: u8, items: [3]Storage, batch: Batch };
        \\export fn start() u8 {
        \\    var b: Buffer = undefined;
        \\    b.batch = .init(&b.items);
        \\    return @intCast(b.batch.storage[2].unused.next + b.batch.storage[2].unused.prev);
        \\}
    , "start", 42);
}

test "an aligned array pointer parameter takes a computed alignment" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Node = struct {
        \\    const max_name_len = 16;
        \\    name: [max_name_len]u8 align(@alignOf(usize)),
        \\};
        \\fn copy(dest: *align(@alignOf(usize)) [Node.max_name_len]u8, src: *align(@alignOf(usize)) const [Node.max_name_len]u8) void {
        \\    const chunked_len = @divExact(dest.len, @sizeOf(usize));
        \\    const d: *[chunked_len]usize = @ptrCast(dest);
        \\    const s: *const [chunked_len]usize = @ptrCast(src);
        \\    for (d, s) |*x, *y| x.* = @atomicLoad(usize, y, .monotonic);
        \\}
        \\export fn start() u8 {
        \\    var from: Node = .{ .name = @splat(21) };
        \\    from.name[1] += 0;
        \\    var to: Node = .{ .name = @splat(1) };
        \\    copy(&to.name, &from.name);
        \\    return to.name[0] + to.name[15];
        \\}
    , "start", 42);
}

test "a union payload error catches with continue and return arms" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Data = struct { n: u16, state: enum { unused, ready } };
        \\const Res = union(enum) { nop, read: error{ End, Busy, Gone }!usize };
        \\const Op = struct { index: u8, result: Res };
        \\var cell: u32 = 9;
        \\fn next(i: u8) ?Op {
        \\    if (i == 0) return .{ .index = 0, .result = .{ .read = 7 } };
        \\    if (i == 1) return .{ .index = 1, .result = .{ .read = error.Busy } };
        \\    if (i == 2) return .{ .index = 2, .result = .{ .read = error.End } };
        \\    if (i == 3) return .{ .index = 3, .result = .{ .read = 4 } };
        \\    return null;
        \\}
        \\fn take(out: *Data) error{Gone}!u8 {
        \\    var seen: u8 = 0;
        \\    var i: u8 = 0;
        \\    while (next(i)) |op| {
        \\        i += 1;
        \\        switch (op.index) {
        \\            0...3 => {
        \\                out.n += @intCast(op.result.read catch |err| switch (err) {
        \\                    error.End => {
        \\                        const old = @atomicRmw(u32, &cell, .Xchg, 3, .monotonic);
        \\                        seen += @intCast(old);
        \\                        out.state = .unused;
        \\                        continue;
        \\                    },
        \\                    error.Busy => continue,
        \\                    else => |e| return e,
        \\                });
        \\                seen += 1;
        \\                out.state = .ready;
        \\            },
        \\            else => unreachable,
        \\        }
        \\    }
        \\    return seen;
        \\}
        \\export fn start() u8 {
        \\    var d: Data = .{ .n = 20, .state = .unused };
        \\    const seen = take(&d) catch return 1;
        \\    return @intCast(d.n + seen + @as(u8, if (d.state == .ready) 0 else 100));
        \\}
    , "start", 42);
}

test "a row pointer indexes nested slice storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Buffer = struct { n: u8, bufs: [3][8]u8, vecs: [3][1][]u8 };
        \\fn fill(b: *Buffer, i: u2) u8 {
        \\    const vec = &b.vecs[i];
        \\    vec.* = .{&b.bufs[i]};
        \\    vec[0][2] = 30;
        \\    return total(vec);
        \\}
        \\fn total(vecs: []const []u8) u8 {
        \\    var n: u8 = 0;
        \\    for (vecs) |v| n += v[2] + @as(u8, @intCast(v.len));
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    var b: Buffer = undefined;
        \\    b.n = 4;
        \\    return fill(&b, 1) + b.n;
        \\}
    , "start", 42);
}

test "a declaration literal assigns through a qualified record type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Ipc = packed struct(u32) {
        \\    locked: bool,
        \\    rest: u31,
        \\    const Data = struct {
        \\        state: State,
        \\        n: u16,
        \\        const State = enum { unused, ready };
        \\        const unused: Data = .{ .state = .unused, .n = 42 };
        \\    };
        \\};
        \\const Serialized = struct {
        \\    n: u8,
        \\    const Buffer = struct { items: [3]Ipc.Data };
        \\};
        \\fn clear(o: *Serialized.Buffer, i: usize) void {
        \\    const d = &o.items[i];
        \\    d.* = .unused;
        \\}
        \\export fn start() u8 {
        \\    var o: Serialized.Buffer = undefined;
        \\    o.items[1] = .{ .state = .ready, .n = 1 };
        \\    clear(&o, 1);
        \\    return if (o.items[1].state == .unused) @intCast(o.items[1].n) else 1;
        \\}
    , "start", 42);
}

test "underaligned rows copy through memcpy" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = extern struct { a: u32, b: u32, name: [8]u8 align(8) };
        \\fn root(dest: *Row, src: *align(1) const Row) void {
        \\    dest.* = .{ .a = src.a, .b = src.b, .name = src.name };
        \\}
        \\fn unpack(bytes: []const u8, out: *[3]Row) u32 {
        \\    var i: usize = 1;
        \\    const body = bytes[i..][0 .. 3 * @sizeOf(Row)];
        \\    i += body.len;
        \\    const rows: []align(1) const Row = @ptrCast(body);
        \\    root(&out[0], &rows[0]);
        \\    const rest = out[1..][0..2];
        \\    @memcpy(rest, rows[1..][0..2]);
        \\    return @intCast(i);
        \\}
        \\export fn start() u8 {
        \\    var bytes: [49]u8 = undefined;
        \\    for (&bytes, 0..) |*b, i| b.* = @intCast(i);
        \\    var out: [3]Row = undefined;
        \\    if (unpack(&bytes, &out) != 49) return 1;
        \\    if (out[1].a != 0x14131211 or out[0].b != 0x08070605) return 2;
        \\    return out[2].name[1] + out[0].name[7] - out[1].name[0] + 9;
        \\}
    , "start", 42);
}

test "an error union branch discards its payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{ Timeout, Canceled };
        \\fn sleep(k: u8) E!void {
        \\    if (k == 1) return error.Timeout;
        \\    if (k == 2) return error.Canceled;
        \\}
        \\fn wait(k: u8) error{Canceled}!bool {
        \\    const flag = if (sleep(k)) |_| true else |err| switch (err) {
        \\        error.Timeout => false,
        \\        error.Canceled => |e| return e,
        \\    };
        \\    return flag or k == 9;
        \\}
        \\fn count(k: u8) E!u8 { if (k == 1) return error.Timeout; return k; }
        \\fn pick(k: u8) u8 {
        \\    const n: u8 = if (count(k)) |_| 5 else |err| switch (err) {
        \\        error.Timeout => 7,
        \\        error.Canceled => return 100,
        \\    };
        \\    return n;
        \\}
        \\fn score(k: u8) u8 {
        \\    return if (wait(k) catch return 20) 9 else 1;
        \\}
        \\export fn start() u8 {
        \\    return score(0) + score(1) + score(2) + pick(1) + pick(3);
        \\}
    , "start", 42);
}

test "an underaligned record pointer indexes its array field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const max = 8;
        \\const Row = extern struct { a: u32, b: u32, name: [max]u8 align(8) };
        \\fn root(dest: *Row, src: *align(1) const Row) void {
        \\    dest.* = .{
        \\        .a = src.a,
        \\        .b = src.b,
        \\        .name = if (src.name[0] == 0) dest.name else src.name,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var bytes: [17]u8 = undefined;
        \\    for (&bytes, 0..) |*b, i| b.* = @intCast(i);
        \\    var out: Row = .{ .a = 0, .b = 0, .name = @splat(20) };
        \\    bytes[9] = 0;
        \\    root(&out, @ptrCast(bytes[1..]));
        \\    const kept = out.name[2];
        \\    bytes[9] = 1;
        \\    root(&out, @ptrCast(bytes[1..]));
        \\    return kept + out.name[2] + out.name[0] + @as(u8, @truncate(out.a)) + 9;
        \\}
    , "start", 42);
}

test "a computed optional enum result compares with null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Parent = enum(u8) { unused = 255, none = 254, _ };
        \\fn Elem(comptime T: type) type {
        \\    return @typeInfo(T).pointer.child;
        \\}
        \\inline fn sentinel(comptime T: type) ?Elem(T) {
        \\    switch (@typeInfo(T)) {
        \\        .pointer => |info| switch (info.size) {
        \\            .many, .slice => return if (info.size == .many) @fromBackingInt(1) else null,
        \\            else => {},
        \\        },
        \\        else => {},
        \\    }
        \\    @compileError("no sentinel");
        \\}
        \\fn count(slice: anytype) usize {
        \\    if (slice.len == 0 and sentinel(@TypeOf(slice)) == null) return 7;
        \\    return slice.len;
        \\}
        \\export fn start() u8 {
        \\    var parents: [3]Parent = .{ .unused, .none, @fromBackingInt(3) };
        \\    parents[0] = .none;
        \\    var n: usize = 0;
        \\    const p: []const Parent = parents[n..];
        \\    n = 3;
        \\    return @intCast(count(p) + count(parents[n..]) + 32);
        \\}
    , "start", 42);
}

test "a function returns a pointer to a sentinel array" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Symbol = enum {
        \\    tee,
        \\    line,
        \\    fn seq(s: Symbol) *const [3:0]u8 {
        \\        return switch (s) {
        \\            .tee => "ab ",
        \\            .line => "\x1bc ",
        \\        };
        \\    }
        \\    fn bytes(s: Symbol, raw: bool) []const u8 {
        \\        return switch (raw) {
        \\            true => seq(s),
        \\            false => switch (s) {
        \\                .tee => "|-",
        \\                .line => "|",
        \\            },
        \\        };
        \\    }
        \\};
        \\fn append(s: Symbol, buf: []u8, at: usize) usize {
        \\    const b = s.seq();
        \\    buf[at..][0..b.len].* = b.*;
        \\    return at + b.len;
        \\}
        \\export fn start() u8 {
        \\    var buf: [8]u8 = @splat(1);
        \\    var s: Symbol = .tee;
        \\    var n = append(s, &buf, 1);
        \\    s = .line;
        \\    n = append(s, &buf, n);
        \\    if (buf[1] != 'a' or buf[4] != 0x1b or buf[7] != 1) return 1;
        \\    if (s.seq()[3] != 0) return 2;
        \\    if (s.bytes(true).len != 3 or s.bytes(false).len != 1) return 3;
        \\    return @intCast(n + 35);
        \\}
    , "start", 42);
}

test "a deferred pointer switch evaluates a field receiver once per cleanup" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Loc = struct { start: u32, end: u32 };
        \\const Stack = struct {
        \\    count: u32 = 0,
        \\    ctx: union(enum) { empty, value: Loc } = .empty,
        \\    fn peek(self: *Stack) *Stack { self.count += 1; return self; }
        \\};
        \\fn append(loc: Loc, n: u32) Loc { return .{ .start = loc.start, .end = loc.end + n }; }
        \\export fn start() u32 {
        \\    var stack: Stack = .{};
        \\    var i: u32 = 0;
        \\    while (i < 4) : (i += 1) {
        \\        defer switch (stack.peek().ctx) {
        \\            .value => |*v| v.* = append(v.*, i),
        \\            else => {},
        \\        };
        \\        if (i == 1) stack.ctx = .{ .value = .{ .start = 3, .end = 36 } };
        \\        if (i == 2) continue;
        \\    }
        \\    if (stack.count != 4) return 1;
        \\    return stack.ctx.value.end;
        \\}
    , "start", 42);
}

test "a deferred switch writes a captured pointer on continue and fallthrough" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = union(enum) { empty, value: u32 };
        \\fn update(s: *State) void {
        \\    var i: u32 = 0;
        \\    while (i < 3) : (i += 1) {
        \\        defer switch (s.*) {
        \\            .value => |*v| v.* = v.* + i,
        \\            else => {},
        \\        };
        \\        if (i == 1) continue;
        \\    }
        \\}
        \\export fn start() u32 {
        \\    var s: State = .{ .value = 39 };
        \\    update(&s);
        \\    return s.value;
        \\}
    , "start", 42);
}

test "deferred pointer stores run on both continue and loop fallthrough" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u8, skip };
        \\fn replace(items: []U) void {
        \\    for (items, 0..) |*item, i| {
        \\        defer item.* = .{ .n = @intCast(i + 20) };
        \\        if (i == 0) continue;
        \\        item.* = .{ .n = 1 };
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var items = [_]U{ .skip, .skip };
        \\    replace(&items);
        \\    return items[0].n + items[1].n;
        \\}
    , "start", 41);
}

test "noreturn calls leave a fallible void switch without contributing status" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn stop() noreturn { unreachable; }
        \\fn check() error{Bad}!void { return error.Bad; }
        \\fn read(n: u8) u8 {
        \\    _ = switch (n) {
        \\        0, 1 => stop(),
        \\        2 => {},
        \\        3 => check(),
        \\        else => stop(),
        \\    } catch |err| return if (err == error.Bad) 40 else 0;
        \\    return 2;
        \\}
        \\export fn start() u8 { return read(2) + read(3); }
    , "start", 42);
}

test "void switch peers preserve distinct inferred call errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn first() !void { return error.Zed; }
        \\fn second() !void { return error.Alpha; }
        \\fn read(n: u8) u8 {
        \\    _ = switch (n) { 0 => first(), 1 => second(), else => {} } catch |err| {
        \\        return if (err == error.Zed) 11 else 29;
        \\    };
        \\    return 2;
        \\}
        \\export fn start() u8 {
        \\    if (read(0) != 11 or read(1) != 29) return 0;
        \\    return 40 + read(2);
        \\}
    , "start", 42);
}

test "a void switch with an empty inferred error set still accepts catch" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn ok() !void {}
        \\fn read(n: u8) u8 {
        \\    _ = switch (n) { 0 => ok(), else => {} } catch |err| {
        \\        _ = @errorName(err);
        \\        return 1;
        \\    };
        \\    return 42;
        \\}
        \\export fn start() u8 { return read(0); }
    , "start", 42);
}

test "comptime try preserves the enum type for the next call" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try compile(&s,
        \\const E = enum(i18) {
        \\    other = -1, _,
        \\    fn init(n: u32) error{Invalid}!E {
        \\        if (n > 100) return error.Invalid;
        \\        const v: i17 = @intCast(n);
        \\        return @fromBackingInt(v);
        \\    }
        \\};
        \\fn read(e: E) u8 { return @intCast(@backingInt(e)); }
        \\test {
        \\    const v = comptime try E.init(42);
        \\    const n = comptime read(v);
        \\    if (n != 42) return error.Fail;
        \\}
    );
    defer gpa.free(image);
    if (tests.native) try tests.executeOutput(image, .{ .exited = 0 }, "\x00");
}

test "try propagates a generic helper's inferred errors into a bare set" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn check(comptime code: u8, n: u8) !void {
        \\    if (n != code) return error.Invalid;
        \\}
        \\fn run(n: u8) error{Other
    ;
    const body =
        \\} {
        \\    try check(5, n);
        \\    return error.Other;
        \\}
        \\export fn start() u8 {
        \\    if (run(5) != error.Other or run(4) != error.Invalid) return 1;
        \\    return 42;
        \\}
    ;
    try tests.checkSource(&s, head ++ ", Invalid" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ body, "start"));
}

test "a fallible slice result retains its qualified enum element" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { const E = enum(u32) { a, b }; };
        \\fn get(x: []const S.E, fail: bool) ![]const S.E {
        \\    if (fail) return error.Failed;
        \\    return x;
        \\}
        \\fn read(x: []const S.E, fail: bool) u8 {
        \\    const y = get(x, fail) catch return 2;
        \\    return if (y[1] == .b) 40 else 0;
        \\}
        \\export fn start() u8 {
        \\    const x = [_]S.E{ .a, .b };
        \\    return read(&x, true) + read(&x, false);
        \\}
    , "start", 42);
}

test "a generic fallible result preserves an optional enum through recursive try" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum { a, b };
        \\fn read(comptime T: type, n: u8) !T {
        \\    switch (@typeInfo(T)) {
        \\        .optional => |o| return try read(o.child, n),
        \\        .@"enum" => return if (n == 0) error.Bad else .b,
        \\        else => unreachable,
        \\    }
        \\}
        \\fn score(n: u8) u8 {
        \\    const x = read(?E, n) catch return 2;
        \\    return if (x == .b) 40 else 1;
        \\}
        \\export fn start() u8 { return score(1) + score(0); }
    , "start", 42);
}

test "a fallible union result can contain a slice of itself through a record" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { children, empty };
        \\const U = union(Kind) { children: Children, empty };
        \\const Children = struct { items: []const U };
        \\fn get() error{Failed}!U { return .empty; }
        \\export fn start() u8 {
        \\    const x = get() catch return 0;
        \\    return if (x == .empty) 42 else 0;
        \\}
    , "start", 42);
}

test "fallible reflected optional union results preserve the payload, null and error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { value: u8, none };
        \\const Row = struct { item: ?Item };
        \\fn parse(comptime T: type, n: u8) error{Failed}!T {
        \\    if (n == 0) return error.Failed;
        \\    if (n == 1) return null;
        \\    return Item{ .value = n };
        \\}
        \\fn read(comptime T: type, n: u8) error{Failed}!u8 {
        \\    inline for (@typeInfo(T).@"struct".field_types) |Field| {
        \\        const v = try parse(Field, n);
        \\        const i = v orelse return 2;
        \\        return i.value;
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    const a = read(Row, 37) catch return 1;
        \\    const b = read(Row, 1) catch return 1;
        \\    const c = read(Row, 0) catch return a + b + 3;
        \\    return c;
        \\}
    , "start", 42);
}

test "try stores a nullable union into a field of the same declaration" {
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\const U = union(enum) { n: u8, empty };
        \\const Row = struct { item: ?V };
        \\fn get(n: u8) error{Failed}!?U {
        \\    if (n == 0) return null;
        \\    return U{ .n = n };
        \\}
        \\fn read(n: u8) error{Failed}!u8 {
        \\    var row: Row = undefined;
        \\    row.item = try get(n);
        \\    const item = row.item orelse return 5;
        \\    return item.n;
        \\}
        \\export fn start() u8 {
        \\    const a = read(37) catch return 1;
        \\    const b = read(0) catch return 2;
        \\    return a + b;
        \\}
    ;
    try tests.checkSource(&s, "const V = U;\n" ++ body, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile("const V = union(enum) { n: u8, empty };\n" ++ body, "start"));
}

test "a reflected null union default can be assigned and differs from a missing default" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u8, empty };
        \\const Row = struct { item: ?U = null, missing: ?U };
        \\fn count(comptime T: type) u8 {
        \\    const info = @typeInfo(T).@"struct";
        \\    var n: u8 = 0;
        \\    var row: T = undefined;
        \\    inline for (info.field_types, info.field_attrs) |Field, attrs| {
        \\        if (attrs.defaultValue(Field)) |v| {
        \\            row.item = v;
        \\            n += if (row.item == null) @as(u8, 40) else 1;
        \\        } else n += 2;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return count(Row); }
    , "start", 42);
}

test "a fallible generic returns a reflected pointer to a tagged union" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const U = union(enum) { n: u8, other };
        \\const Row = struct { item: *U };
        \\fn parse(comptime T: type, ptr: *U, ok: bool) error{Failed}!T {
        \\    if (!ok) return error.Failed;
        \\    return ptr;
        \\}
        \\fn read(comptime R: type, ok: bool) error{Failed}!u8 {
        \\    var u = U{ .n = 37 };
        \\    inline for (@typeInfo(R).@"struct".field_types) |Field| {
        \\        const value = try parse(Field, &u, ok);
        \\        return value.n;
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    const a = read(Row, true) catch return 1;
        \\    return read(Row, false) catch a + 5;
        \\}
    , "start", 42);
}

test "a computed return type forwards inferred void errors and success" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn notify(n: u8) !void {
        \\    if (n == 1) return error.First;
        \\    if (n == 2) return error.Second;
        \\}
        \\fn Result(comptime f: anytype) type { return @typeInfo(@TypeOf(f)).@"fn".return_type.?; }
        \\fn invoke(comptime f: anytype, n: u8) Result(f) { return f(n); }
        \\export fn start() u8 {
        \\    invoke(notify, 0) catch return 1;
        \\    if (invoke(notify, 1)) |_| return 2 else |e| if (e != error.First) return 3;
        \\    if (invoke(notify, 2)) |_| return 4 else |e| if (e != error.Second) return 5;
        \\    return 42;
        \\}
    , "start", 42);
}

test "a fallible optional qualified union preserves null, error and payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Api = struct { const Result = union(enum) { count: u8, none }; };
        \\fn read(n: u8) error{Bad}!?Api.Result {
        \\    if (n == 0) return null;
        \\    if (n == 1) return error.Bad;
        \\    return .{ .count = n };
        \\}
        \\export fn start() u8 {
        \\    const empty = read(0) catch return 1;
        \\    if (empty != null) return 2;
        \\    if (read(1)) |_| return 3 else |_| {}
        \\    const value = read(42) catch return 4;
        \\    if (value) |v| return switch (v) { .count => |n| n, .none => 6 };
        \\    return 5;
        \\}
    , "start", 42);
}

test "mutually recursive fallible calls snapshot union arguments alongside pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { n: u8, stop };
        \\const State = struct { count: u8 };
        \\const E = error{Bad};
        \\fn even(s: *State, t: Item) E!void {
        \\    switch (t) {
        \\        .n => |v| try odd(s, .{ .n = v }),
        \\        .stop => return,
        \\    }
        \\}
        \\fn odd(s: *State, t: Item) E!void {
        \\    switch (t) {
        \\        .n => |v| {
        \\            if (v == 0) return;
        \\            s.count += 7;
        \\            try even(s, .{ .n = v - 1 });
        \\        },
        \\        .stop => return error.Bad,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var s = State{ .count = 0 };
        \\    even(&s, .{ .n = 6 }) catch return 1;
        \\    return s.count;
        \\}
    , "start", 42);
}

test "a returned switch arm can select between union initializers and an error" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { n: u8, other: u64 };
        \\const Kind = enum { a, b };
        \\fn parse(k: Kind, n: u8) error{Bad}!Value {
        \\    return switch (k) {
        \\        .a => if (n == 1) .{ .n = 42 } else if (n == 2) .{ .n = 41 } else error.Bad,
        \\        .b => .{ .other = n },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (parse(.a, 0)) |_| return 3 else |_| {}
        \\    const y = parse(.a, 2) catch return 4;
        \\    if (y.n != 41) return 5;
        \\    const x = parse(.a, 1) catch return 1;
        \\    return x.n;
        \\}
    , "start", 42);
}

test "an inline switch arm can initialize the return slot with unionInit" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Value = union(enum) { a: u8, b: u8, other: u64 };
        \\const Kind = enum { a, b, c };
        \\fn parse(k: Kind, n: u8) error{Bad}!Value {
        \\    return switch (k) {
        \\        inline .a, .b => |tag| @unionInit(Value, @tagName(tag), n),
        \\        .c => .{ .other = n },
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const x = parse(.b, 42) catch return 1;
        \\    return x.b;
        \\}
    , "start", 42);
}

test "noinline fallible calls pass tagged unions alongside scalar and pointer arguments" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { n: u8, stop };
        \\const State = struct { count: u8 };
        \\noinline fn add(delta: u8, t: Item, s: *State) error{Stop}!void {
        \\    switch (t) {
        \\        .n => |v| s.count += delta + v,
        \\        .stop => return error.Stop,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var s = State{ .count = 1 };
        \\    add(3, .{ .n = 38 }, &s) catch return 1;
        \\    add(5, .stop, &s) catch return s.count;
        \\    return 2;
        \\}
    , "start", 42);
}

test "a qualified error set parameter accepts a catch from an imported merge" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const lib = @import("lib.zig");
        \\fn code(err: lib.Error) u8 {
        \\    return switch (err) { error.A => 0, error.B => 42, else => 1 };
        \\}
        \\export fn start() u8 {
        \\    lib.fail() catch |err| return code(err);
        \\    return 0;
        \\}
        },
        .{ .path = "lib.zig", .bytes =
        \\const more = @import("more.zig");
        \\pub const Error = error{A} || more.Error;
        \\pub fn fail() Error!void { return error.B; }
        },
        .{ .path = "more.zig", .bytes = "pub const Error = error{B,C};" },
    }, "start", 42);
}

test "a returned switch maps bare errors into the destination set" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn map(err: error{A,B,C}) error{A,D} {
        \\    return switch (err) {
        \\        error.A => error.A,
        \\        error.B => error.D,
        \\        else => @panic("unexpected"),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if (map(error.A) != error.A) return 1;
        \\    return if (map(error.B) == error.D) 42 else 2;
        \\}
    , "start", 42);
}

test "pointer captures of fallible calls borrow distinct results and evaluate once" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\noinline fn get(n: u8, count: *u8) error{Bad,Other}!Item {
        \\    count.* += 1;
        \\    if (n == 0) return error.Bad;
        \\    if (n == 1) return error.Other;
        \\    return .{ .n = n };
        \\}
        \\noinline fn read(it: *const Item) u8 { return it.n; }
        \\fn run(n: u8, count: *u8) u8 {
        \\    if (get(n, count)) |*ptr| {
        \\        if (get(13, count)) |*second| return read(ptr) + read(second) else |_| return 0;
        \\    } else |err| return if (err == error.Bad) 2 else 3;
        \\}
        \\export fn start() u8 {
        \\    var count: u8 = 0;
        \\    const result = run(20, &count) + run(0, &count) + run(1, &count);
        \\    return result + count;
        \\}
    , "start", 42);
}

test "runtime switch arms join optional records after propagating errors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Key = enum { bad, found, missing, other };
        \\const Row = struct { n: u8, name: []const u8 };
        \\const E = error{Bad};
        \\noinline fn get(n: u8) E!?Row {
        \\    if (n == 0) return error.Bad;
        \\    if (n == 1) return null;
        \\    return .{ .n = n, .name = "ok" };
        \\}
        \\noinline fn choose(key: Key) E!?Row {
        \\    const response = switch (key) {
        \\        .bad => try get(0),
        \\        .found => try get(37),
        \\        .missing => try get(1),
        \\        else => null,
        \\    };
        \\    return response;
        \\}
        \\fn run(key: Key) u8 {
        \\    const row = (choose(key) catch return 1) orelse return 2;
        \\    return row.n;
        \\}
        \\export fn start() u8 { return run(.bad) + run(.missing) + run(.other) + run(.found); }
    , "start", 42);
}

test "a fallible optional tuple distinguishes a missing record field from a missing tuple" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = struct { n: u8 };
        \\const Ty = struct { x: u64 };
        \\const E = error{Bad};
        \\fn get(n: u8) E!?struct { Item, ?Ty } {
        \\    if (n == 1) return null;
        \\    return try inner(n);
        \\}
        \\fn inner(n: u8) E!?struct { Item, ?Ty } {
        \\    if (n == 0) return error.Bad;
        \\    if (n == 2) return .{ .{ .n = n }, null };
        \\    return .{ .{ .n = n }, .{ .x = 3 } };
        \\}
        \\fn read(n: u8) u8 {
        \\    const pair = (get(n) catch return 1) orelse return 2;
        \\    const ty = pair[1] orelse return pair[0].n;
        \\    return @intCast(pair[0].n + ty.x);
        \\}
        \\fn sum(n: u8) E!u8 {
        \\    var i: u8 = 1;
        \\    var total: u8 = 0;
        \\    while (i < n) : (i += 1) {
        \\        const item, const opt = try get(i) orelse continue;
        \\        total += item.n;
        \\        const ty = opt orelse continue;
        \\        total += @intCast(ty.x);
        \\    }
        \\    return total;
        \\}
        \\export fn start() u8 {
        \\    if ((sum(4) catch return 1) != 8) return 2;
        \\    return read(0) + read(1) + read(2) + read(34);
        \\}
    , "start", 42);
}

test "a fallible union result resolves an imported integer alias as its payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const types = @import("types.zig");
        \\const Context = union(enum) { keyword: types.Index, other };
        \\fn get(n: u32) error{Bad}!Context {
        \\    if (n == 0) return error.Bad;
        \\    if (n == 1) return .other;
        \\    return .{ .keyword = n };
        \\}
        \\fn run(n: u32) u8 {
        \\    const x = get(n) catch return 1;
        \\    return switch (x) { .keyword => |v| @intCast(v >> 16), .other => 2 };
        \\}
        \\export fn start() u8 { return run(0) + run(1) + run(39 << 16); }
        },
        .{ .path = "types.zig", .bytes = "pub const Index = u32;" },
    }, "start", 42);
}

test "a for body returns an aggregate after a guard" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Loc = struct { file: []const u8, line: u32 };
        \\const Frame = struct { file: []const u8, line: u32 };
        \\fn dup(f: []const u8, ok: bool) error{Bad}![]const u8 {
        \\    if (!ok) return error.Bad;
        \\    return f[1..];
        \\}
        \\fn first(frames: []const Frame, ok: bool) ?Loc {
        \\    for (frames) |f| {
        \\        if (f.line == 0) continue;
        \\        const file = dup(f.file, ok) catch return null;
        \\        return .{ .file = file, .line = f.line };
        \\    }
        \\    return null;
        \\}
        \\export fn start() u8 {
        \\    const frames = [_]Frame{ .{ .file = "x", .line = 0 }, .{ .file = "abc", .line = 40 }, .{ .file = "z", .line = 9 } };
        \\    if (first(&frames, false) != null or first(frames[0..1], true) != null) return 1;
        \\    const loc = first(&frames, true) orelse return 2;
        \\    return @intCast(loc.line + loc.file.len);
        \\}
    , "start", 42);
}

test "a serializer walks nested optional record slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Note = struct {
        \\    kind: u8,
        \\    message: ?[]const u8 = null,
        \\    diagnostics: ?[]const Diagnostic = null,
        \\    files: ?[]const []const u8 = null,
        \\
        \\    pub const Kind = enum { @"error", warning };
        \\    pub const Diagnostic = struct {
        \\        file: []const u8,
        \\        line: u32,
        \\        kind: Kind,
        \\        source: ?[]const u8 = null,
        \\    };
        \\};
        \\fn count(v: anytype) u32 {
        \\    const T = @TypeOf(v);
        \\    switch (@typeInfo(T)) {
        \\        .int => return v,
        \\        .@"enum" => return @backingInt(v),
        \\        .optional => return if (v) |x| count(x) else 1,
        \\        .pointer => |p| {
        \\            if (p.child == u8) return @intCast(v.len);
        \\            var sum: u32 = 0;
        \\            for (v) |x| sum += count(x);
        \\            return sum;
        \\        },
        \\        .@"struct" => |s| {
        \\            var sum: u32 = 0;
        \\            inline for (s.field_names, s.field_types) |name, F| {
        \\                if (F == void) continue;
        \\                var emit = true;
        \\                if (@typeInfo(F) == .optional) {
        \\                    if (@field(v, name) == null) emit = false;
        \\                }
        \\                if (emit) sum += count(@field(v, name));
        \\            }
        \\            return sum;
        \\        },
        \\        else => comptime unreachable,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    const n: Note = .{ .kind = 20, .diagnostics = &.{.{ .file = "abc", .line = 10, .kind = .warning, .source = "12345678" }} };
        \\    return @intCast(count(n));
        \\}
    , "start", 42);
}

test "a generic consumer reads an optional nested record slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Note = struct {
        \\    items: ?[]const Item = null,
        \\    const Item = struct { a: u32, s: []const u8 };
        \\};
        \\fn sum(n: anytype) u32 {
        \\    var t: u32 = 0;
        \\    if (n.items == null) t += 1;
        \\    if (n.items) |list| {
        \\        for (list) |x| t += x.a + @as(u32, @intCast(x.s.len));
        \\    }
        \\    return t;
        \\}
        \\export fn start() u8 {
        \\    const a: Note = .{ .items = &.{ .{ .a = 30, .s = "xyz" }, .{ .a = 8, .s = "" } } };
        \\    return @intCast(sum(a) + sum(Note{}));
        \\}
    , "start", 42);
}

test "a tagged result carries an optional byte slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Req = struct {
        \\    key: ?[]const u8,
        \\    name: ?[]const u8,
        \\    pub const Upgrade = union(enum) {
        \\        websocket: ?[]const u8,
        \\        other: []const u8,
        \\        none,
        \\    };
        \\    pub fn upgrade(r: *const Req) Upgrade {
        \\        const name = r.name orelse return .none;
        \\        if (name.len == 9) return .{ .websocket = r.key };
        \\        return .{ .other = name };
        \\    }
        \\};
        \\fn score(r: Req) u8 {
        \\    switch (r.upgrade()) {
        \\        .websocket => |opt| {
        \\            const key = opt orelse return 5;
        \\            return @intCast(key.len + 10);
        \\        },
        \\        .other => |n| return @intCast(n.len),
        \\        .none => return 1,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var a: Req = .{ .key = "0123456789", .name = "websocket" };
        \\    _ = &a;
        \\    return score(a) + score(.{ .key = null, .name = "websocket" }) + score(.{ .key = null, .name = "0123456789abcdef" })
        \\        + score(.{ .key = "x", .name = null }) - 0;
        \\}
    , "start", 42);
}

test "different kinds of types compare unequal" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { a, b };
        \\const Info = struct { n: u8, mode: ?Mode, inner: ?struct { x: u8 }, m2: Mode };
        \\fn recursive(comptime T: type, comptime prev: []const type) bool {
        \\    for (prev) |V| {
        \\        if (V == T) return true;
        \\    }
        \\    const visited = prev ++ .{T};
        \\    return switch (@typeInfo(T)) {
        \\        .optional => |o| recursive(o.child, visited),
        \\        .@"struct" => |s| for (s.field_types) |F| {
        \\            if (recursive(F, visited)) break true;
        \\        } else false,
        \\        else => false,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    return if (comptime recursive(Info, &.{})) 1 else 42;
        \\}
    , "start", 42);
}

test "an optional enum field publishes its default" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { a, b, c };
        \\const Info = struct { mode: ?Mode = null, other: ?Mode = .b, n: u8 = 3 };
        \\fn defaults(v: anytype) u8 {
        \\    const info = @typeInfo(@TypeOf(v)).@"struct";
        \\    var n: u8 = 0;
        \\    inline for (info.field_names, info.field_types, info.field_attrs) |name, T, attrs| {
        \\        n *= 2;
        \\        if (attrs.default_value_ptr) |ptr| {
        \\            const default: *const T = @ptrCast(@alignCast(ptr));
        \\            if (@field(v, name) == default.*) n += 1;
        \\        }
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    var v: Info = .{};
        \\    if (defaults(v) != 7) return 1;
        \\    v.mode = .a;
        \\    if (defaults(v) != 3) return 2;
        \\    v = .{ .other = null };
        \\    if (defaults(v) != 5) return 3;
        \\    v.other = .c;
        \\    return if (defaults(v) == 5) 42 else 4;
        \\}
    , "start", 42);
}

test "an optional enum supplies its peer type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { a, b, c };
        \\fn same(a: anytype, b: @TypeOf(a)) bool {
        \\    if (a) |x| {
        \\        if (b) |y| return x == y;
        \\        return false;
        \\    }
        \\    return b == null;
        \\}
        \\export fn start() u8 {
        \\    var v: ?Mode = null;
        \\    const w: ?Mode = .b;
        \\    if (!same(v, null) or same(v, w)) return 1;
        \\    v = .b;
        \\    if (!same(v, w) or !same(w, v) or same(v, .a)) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "an optional enum type crosses nested comptime frames" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Mode = enum { a, b, c };
        \\const Info = struct { mode: ?Mode = null, n: u8 = 3 };
        \\inline fn check(T: type) void {
        \\    if (!can(T)) @compileError("no");
        \\}
        \\inline fn can(T: type) bool {
        \\    comptime return inner(T, false);
        \\}
        \\fn inner(T: type, nested: bool) bool {
        \\    return switch (@typeInfo(T)) {
        \\        .int, .@"enum" => true,
        \\        .optional => |o| !nested and inner(o.child, true),
        \\        .@"struct" => |s| for (s.field_types) |F| {
        \\            if (!inner(F, false)) break false;
        \\        } else true,
        \\        else => false,
        \\    };
        \\}
        \\fn count(v: anytype) u8 {
        \\    comptime check(@TypeOf(v));
        \\    switch (@typeInfo(@TypeOf(v))) {
        \\        .@"struct" => |s| {
        \\            var n: u8 = 0;
        \\            inline for (s.field_names) |name| n += count(@field(v, name));
        \\            return n;
        \\        },
        \\        .optional => return if (v) |x| count(x) else 20,
        \\        .@"enum" => return @backingInt(v),
        \\        else => return v,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var v: Info = .{};
        \\    const n = count(v);
        \\    v.mode = .c;
        \\    return n + count(v) + 14;
        \\}
    , "start", 42);
}

test "fallible slice arms join across a conditional chain" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = error{OutOfMemory};
        \\fn make(buf: []u8, v: u8, n: usize) E![]u8 {
        \\    if (n > buf.len) return error.OutOfMemory;
        \\    @memset(buf[0..n], v);
        \\    return buf[0..n];
        \\}
        \\fn pick(buf: []u8, k: u8) usize {
        \\    const message = if (k > 5)
        \\        make(buf, 10, k)
        \\    else if (k > 1)
        \\        make(buf, 20, 2)
        \\    else
        \\        make(buf, 1, 3);
        \\    const m = message catch return 7;
        \\    return m[0] + m.len;
        \\}
        \\export fn start() u8 {
        \\    var buf: [8]u8 = @splat(0);
        \\    if (pick(&buf, 8) != 18 or pick(&buf, 9) != 7) return 1;
        \\    return @intCast(pick(&buf, 2) + pick(&buf, 0) + 16);
        \\}
    , "start", 42);
}

test "memmove copies tagged union elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Item = union(enum) { a: u32, b: struct { x: u16, y: u16 }, none };
        \\fn shift(items: []Item) void {
        \\    @memmove(items[1..], items[0 .. items.len - 1]);
        \\}
        \\fn val(i: Item) u32 {
        \\    return switch (i) {
        \\        .a => |n| n,
        \\        .b => |p| p.x * 2 + p.y,
        \\        .none => 0,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var items = [_]Item{ .{ .a = 7 }, .{ .b = .{ .x = 3, .y = 4 } }, .none, .none };
        \\    shift(&items);
        \\    return @intCast(val(items[0]) + val(items[1]) * 2 + val(items[2]) + val(items[3]) + 11);
        \\}
    , "start", 42);
}

test "a record field uses a type function declared in a container" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = enum {
        \\    list,
        \\    pub fn P(comptime E: type) type {
        \\        return struct { slice: []const E };
        \\    }
        \\};
        \\const D = struct { steps: S.P(u32) };
        \\fn sum(a: D) u32 {
        \\    var n: u32 = 0;
        \\    for (a.steps.slice) |x| n += x;
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    const a: D = .{ .steps = .{ .slice = &.{ 12, 30 } } };
        \\    return @intCast(sum(a));
        \\}
    , "start", 42);
}

test "a factory slice element names its type argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u32) { _ };
        \\fn List(comptime ElemArg: type) type {
        \\    return struct {
        \\        slice: []const Elem,
        \\        const Elem = ElemArg;
        \\        fn init(s: []const u32) @This() {
        \\            return .{ .slice = @ptrCast(s) };
        \\        }
        \\    };
        \\}
        \\const D = struct { steps: List(Kind) };
        \\fn get(d: D) []const Kind {
        \\    return d.steps.slice;
        \\}
        \\export fn start() u8 {
        \\    var n: u32 = 0;
        \\    for (get(.{ .steps = .init(&.{ 12, 30 }) })) |k| n += @backingInt(k);
        \\    return @intCast(n);
        \\}
    , "start", 42);
}

test "a factory slice element alias can name an integer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = u32;
        \\fn List(comptime ElemArg: type) type {
        \\    return struct {
        \\        slice: []const Elem,
        \\        const Elem = ElemArg;
        \\        fn init(s: []const u32) @This() {
        \\            return .{ .slice = @ptrCast(s) };
        \\        }
        \\    };
        \\}
        \\const D = struct { steps: List(Kind) };
        \\fn get(d: D) []const Kind {
        \\    return d.steps.slice;
        \\}
        \\export fn start() u8 {
        \\    var n: u32 = 0;
        \\    for (get(.{ .steps = .init(&.{ 12, 30 }) })) |k| n += k;
        \\    return @intCast(n);
        \\}
    , "start", 42);
}

test "factory enum constant selects a switch arm" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum { prefixed, optional };
        \\fn Prefixed(comptime E: type) type {
        \\    return struct {
        \\        slice: []const E,
        \\        pub const storage: Kind = .prefixed;
        \\    };
        \\}
        \\fn kind(comptime T: type) u8 {
        \\    return switch (T.storage) {
        \\        .prefixed => 42,
        \\        .optional => 1,
        \\    };
        \\}
        \\export fn start() u8 {
        \\    return kind(Prefixed(u32));
        \\}
    , "start", 42);
}

test "factory exposes a captured enum literal" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Opt(comptime flag_arg: @EnumLiteral()) type {
        \\    return struct {
        \\        value: u32,
        \\        pub const flag = flag_arg;
        \\    };
        \\}
        \\const Flags = struct { x: u8, y: u8 };
        \\fn get(comptime T: type, f: Flags) u8 {
        \\    return @field(f, @tagName(T.flag));
        \\}
        \\export fn start() u8 {
        \\    const f: Flags = .{ .x = 2, .y = 40 };
        \\    return get(Opt(.x), f) + get(Opt(.y), f);
        \\}
    , "start", 42);
}

test "record field passes an enum literal to a factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const F = enum { a, b };
        \\fn Opt(comptime flag_arg: @EnumLiteral(), comptime V: type) type {
        \\    return struct {
        \\        value: ?V,
        \\        pub const flag = flag_arg;
        \\    };
        \\}
        \\fn Pl(comptime n: u32, comptime V: type) type {
        \\    return struct { value: ?V, pub const k = n; };
        \\}
        \\const Info = struct { b: Opt(.b, u32), n: u32 };
        \\fn make(comptime T: type) T { return .{ .b = .{ .value = 2 }, .n = 40 }; }
        \\export fn start() u8 { const x = make(Info); return @intCast(x.n + x.b.value.?); }
    , "start", 42);
}

test "optional field through a renamed factory argument" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Kind = enum(u8) { a = 9, b };
        \\fn Opt(comptime V: type) type {
        \\    return struct { value: ?Value, pub const Value = V; };
        \\}
        \\const P = struct { x: u32, y: u32 };
        \\const Info = struct { k: Opt(Kind), p: Opt(P), s: Opt([]const u8), b: Opt(bool), w: Opt(u64) };
        \\fn get(i: Info) u32 {
        \\    if (!i.b.value.?) return 1;
        \\    return @backingInt(i.k.value.?) + i.p.value.?.y + @as(u32, @intCast(i.s.value.?.len)) + @as(u32, @intCast(i.w.value orelse 5));
        \\}
        \\export fn start() u8 {
        \\    return @intCast(get(.{ .k = .{ .value = .b }, .p = .{ .value = .{ .x = 1, .y = 24 } }, .s = .{ .value = "abc" }, .b = .{ .value = true }, .w = .{ .value = null } }));
        \\}
    , "start", 42);
}

test "generic decoder selects storage from each field type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Storage = enum {
        \\    prefixed,
        \\    optional,
        \\    pub fn Prefixed(comptime ElemArg: type) type {
        \\        return struct {
        \\            slice: []const Elem,
        \\            pub const storage: Storage = .prefixed;
        \\            pub const Elem = ElemArg;
        \\        };
        \\    }
        \\    pub fn Optional(comptime flag_arg: @EnumLiteral(), comptime ValueArg: type) type {
        \\        return struct {
        \\            value: ?Value,
        \\            pub const storage: Storage = .optional;
        \\            pub const flag = flag_arg;
        \\            pub const Value = ValueArg;
        \\        };
        \\    }
        \\    fn data(buffer: []const u32, i: *usize, comptime T: type) T {
        \\        const info = @typeInfo(T).@"struct";
        \\        var result: T = undefined;
        \\        inline for (info.field_names, info.field_types) |name, F| {
        \\            @field(result, name) = dataField(buffer, i, &result, F);
        \\        }
        \\        return result;
        \\    }
        \\    fn dataField(buffer: []const u32, i: *usize, container: anytype, comptime Field: type) Field {
        \\        switch (@typeInfo(Field)) {
        \\            .int => {
        \\                defer i.* += 1;
        \\                return buffer[i.*];
        \\            },
        \\            .@"enum" => {
        \\                defer i.* += 1;
        \\                return @fromBackingInt(@intCast(buffer[i.*]));
        \\            },
        \\            .@"struct" => |info| switch (info.layout) {
        \\                .@"packed" => {
        \\                    defer i.* += 1;
        \\                    return @bitCast(buffer[i.*]);
        \\                },
        \\                .auto => switch (Field.storage) {
        \\                    .optional => {
        \\                        const on = @field(container.flags, @tagName(Field.flag));
        \\                        return .{ .value = if (on) dataField(buffer, i, container, Field.Value) else null };
        \\                    },
        \\                    .prefixed => {
        \\                        const n = @divExact(@sizeOf(Field.Elem), @sizeOf(u32));
        \\                        const first = i.* + 1;
        \\                        const len = buffer[first - 1] * n;
        \\                        defer i.* = first + len;
        \\                        return .{ .slice = @ptrCast(buffer[first..][0..len]) };
        \\                    },
        \\                },
        \\                else => comptime unreachable,
        \\            },
        \\            else => comptime unreachable,
        \\        }
        \\    }
        \\};
        \\const Step = struct {
        \\    const Index = enum(u32) { _ };
        \\};
        \\const Deps = struct { steps: Storage.Prefixed(Step.Index) };
        \\const Info = struct {
        \\    flags: packed struct(u32) { a: bool, b: bool, _: u30 = 0 },
        \\    a: Storage.Optional(.a, u32),
        \\    b: Storage.Optional(.b, u32),
        \\    n: u32,
        \\};
        \\fn slice(d: Deps) []const Step.Index {
        \\    return d.steps.slice;
        \\}
        \\export fn start() u8 {
        \\    var i: usize = 1;
        \\    const buf = [_]u32{ 9, 2, 12, 5, 2, 7, 10 };
        \\    const d = Storage.data(&buf, &i, Deps);
        \\    var n: u32 = 0;
        \\    for (slice(d)) |x| n += @backingInt(x);
        \\    const f = Storage.data(&buf, &i, Info);
        \\    if (f.a.value != null or i != 7) return 1;
        \\    return @intCast(n + f.b.value.? + f.n + 8);
        \\}
    , "start", 42);
}

test "a guarded break crosses a deferred statement" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var lock: u32 = 0;
        \\fn go(x: u32) ?u32 {
        \\    const q: u32 = lbl: {
        \\        lock += 1;
        \\        defer lock -= 1;
        \\        if (x > 0) {
        \\            if (x > 1) { lock += 0; break :lbl x + 40; } else { if (x == 7) return null; }
        \\        }
        \\        lock += 0;
        \\        break :lbl 9 + lock;
        \\    };
        \\    return q;
        \\}
        \\export fn start() u8 {
        \\    var x: u32 = 0;
        \\    _ = &x;
        \\    if (go(x).? != 10 or lock != 0) return 1;
        \\    if (go(x + 1).? != 10 or lock != 0) return 2;
        \\    if (go(x + 2).? != 42 or lock != 0) return 3;
        \\    return @intCast(go(x + 2).? + lock);
        \\}
    , "start", 42);
}

test "void locals pass through erased pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(p: *anyopaque) u8 {
        \\    const q: *void = @ptrCast(p);
        \\    q.* = {};
        \\    return 42;
        \\}
        \\fn send(comptime T: type) u8 {
        \\    var v: T = {};
        \\    return run(@ptrCast(&v));
        \\}
        \\export fn start() u8 {
        \\    return send(void);
        \\}
    , "start", 42);
}

test "optional locals pass through erased pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = struct { x: u32, y: ?[]const u8 = null };
        \\const U = union(enum) { a: u32, b: []const u8 };
        \\fn record(r: *anyopaque) void {
        \\    const out: *?P = @ptrCast(@alignCast(r));
        \\    out.* = .{ .x = 42 };
        \\}
        \\fn slice(r: *anyopaque) void {
        \\    const out: *?[]const P = @ptrCast(@alignCast(r));
        \\    out.* = &.{.{ .x = 42 }};
        \\}
        \\fn tagged(r: *anyopaque) void {
        \\    const out: *?U = @ptrCast(@alignCast(r));
        \\    out.* = .{ .a = 42 };
        \\}
        \\export fn start() u8 {
        \\    var p: ?P = null;
        \\    record(@ptrCast(&p));
        \\    var s: ?[]const P = null;
        \\    slice(@ptrCast(&s));
        \\    var u: ?U = null;
        \\    tagged(@ptrCast(&u));
        \\    if (p.?.x != 42 or p.?.y != null) return 1;
        \\    if (s.?.len != 1 or s.?[0].x != 42) return 2;
        \\    return @intCast(u.?.a);
        \\}
    , "start", 42);
}

test "computed optional unions join null fallbacks" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Hover = struct { a: u32, b: []const u8 };
        \\const Either = union(enum) { one: Hover, many: []const Hover };
        \\fn emptyResult(comptime T: type) T {
        \\    return switch (@typeInfo(T)) {
        \\        .optional => null,
        \\        else => @compileError("unsupported"),
        \\    };
        \\}
        \\fn Result(comptime m: []const u8) type {
        \\    if (m.len == 1) return ?Hover;
        \\    if (m.len == 2) return ?[]const Hover;
        \\    return ?Either;
        \\}
        \\const rows = [_]Hover{ .{ .a = 4, .b = "x" }, .{ .a = 7, .b = "yz" } };
        \\fn run(m: []const u8, n: u32, r: *anyopaque) !void {
        \\    if (n == 0) return;
        \\    if (n == 9) return error.Bad;
        \\    if (m.len == 1) {
        \\        const out: *?Hover = @ptrCast(@alignCast(r));
        \\        out.* = .{ .a = n, .b = "abc" };
        \\    } else if (m.len == 2) {
        \\        const out: *?[]const Hover = @ptrCast(@alignCast(r));
        \\        out.* = rows[0..n];
        \\    } else {
        \\        const out: *?Either = @ptrCast(@alignCast(r));
        \\        if (n == 1) {
        \\            out.* = .{ .one = .{ .a = 5, .b = "q" } };
        \\        } else {
        \\            out.* = .{ .many = &rows };
        \\        }
        \\    }
        \\}
        \\fn send(comptime m: []const u8, n: u32) !Result(m) {
        \\    var result: Result(m) = emptyResult(Result(m));
        \\    try run(m, n, @ptrCast(&result));
        \\    return result;
        \\}
        \\fn sum(e: Either) u32 {
        \\    return switch (e) {
        \\        .one => |h| h.a + @as(u32, @intCast(h.b.len)),
        \\        .many => |hs| hs[1].a * 2 + @as(u32, @intCast(hs.len)),
        \\    };
        \\}
        \\fn get(n: u32) u32 {
        \\    const r = send("aaa", n) catch null;
        \\    const v = r orelse return 5;
        \\    if (sum(v) != 16) return 6;
        \\    return 7;
        \\}
        \\export fn start() u8 {
        \\    if (get(0) != 5) return 1;
        \\    if (get(9) != 5) return 2;
        \\    if (get(2) != 7) return 3;
        \\    return 42;
        \\}
    , "start", 42);
}

test "recursive generic walks remap optional unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Loc = struct { uri: []const u8, line: u32 };
        \\const Link = struct { targetUri: []const u8, range: ?Loc };
        \\const Def = union(enum) { location: Loc, links: []const Link };
        \\const Tag = enum { x, y };
        \\const Sym = struct { name: []const u8, tags: ?[]const Tag, loc: Loc };
        \\const Ctx = struct {
        \\    hits: u32,
        \\    fn editor(c: *Ctx, uri: []const u8) []const u8 {
        \\        c.hits += 1;
        \\        return uri[1..];
        \\    }
        \\    fn walk(c: *Ctx, value: anytype) void {
        \\        const T = @TypeOf(value.*);
        \\        switch (@typeInfo(T)) {
        \\            .@"struct" => |info| inline for (info.field_names, info.field_types) |field_name, field_type| {
        \\                const field_ptr = &@field(value.*, field_name);
        \\                if (comptime isUri(field_name) and isBytes(field_type)) {
        \\                    @constCast(field_ptr).* = c.editor(field_ptr.*);
        \\                } else {
        \\                    c.walk(field_ptr);
        \\                }
        \\            },
        \\            .@"union" => |info| {
        \\                if (info.tag_type) |T2| {
        \\                    switch (value.*) {
        \\                        inline else => |*payload, tag| {
        \\                            _ = @as(T2, tag);
        \\                            c.walk(payload);
        \\                        },
        \\                    }
        \\                }
        \\            },
        \\            .optional => {
        \\                if (value.*) |*payload| c.walk(payload);
        \\            },
        \\            .pointer => |pointer| switch (pointer.size) {
        \\                .slice => {
        \\                    if (pointer.child == u8) return;
        \\                    for (value.*) |*item| c.walk(item);
        \\                },
        \\                else => {},
        \\            },
        \\            else => {},
        \\        }
        \\    }
        \\    fn remap(c: *Ctx, result: anytype) @TypeOf(result) {
        \\        var remapped = result;
        \\        c.walk(&remapped);
        \\        return remapped;
        \\    }
        \\};
        \\fn isUri(comptime name: []const u8) bool {
        \\    return name.len >= 3 and (name[0] == 'u' or name[0] == 't') and name[name.len - 1] == 'i';
        \\}
        \\fn isBytes(comptime T: type) bool {
        \\    return switch (@typeInfo(T)) {
        \\        .pointer => |pointer| pointer.size == .slice and pointer.child == u8 and pointer.attrs.@"const",
        \\        else => false,
        \\    };
        \\}
        \\fn get(n: u32) error{Bad}!?Def {
        \\    if (n == 0) return null;
        \\    if (n == 9) return error.Bad;
        \\    return .{ .location = .{ .uri = "abc", .line = 4 } };
        \\}
        \\fn ask(c: *Ctx, n: u32) error{Oom}!?Def {
        \\    const result = get(n) catch null;
        \\    return c.remap(result);
        \\}
        \\export fn start() u8 {
        \\    var c: Ctx = .{ .hits = 0 };
        \\    if ((ask(&c, 0) catch return 1) != null) return 2;
        \\    if ((ask(&c, 9) catch return 3) != null) return 4;
        \\    const v = (ask(&c, 1) catch return 5) orelse return 6;
        \\    if (v.location.uri.len + c.hits != 3) return 7;
        \\    return 42;
        \\}
    , "start", 42);
}

test "recursive generic walks remap nested union rows" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Loc = struct { uri: []const u8, line: u32 };
        \\const Link = struct { targetUri: []const u8, range: ?Loc };
        \\const Def = union(enum) { location: Loc, links: []const Link };
        \\const Tag = enum { x, y };
        \\const Sym = struct { name: []const u8, tags: ?[]const Tag, loc: Loc };
        \\const Ctx = struct {
        \\    hits: u32,
        \\    fn editor(c: *Ctx, uri: []const u8) []const u8 {
        \\        c.hits += 1;
        \\        return uri[1..];
        \\    }
        \\    fn walk(c: *Ctx, value: anytype) void {
        \\        const T = @TypeOf(value.*);
        \\        switch (@typeInfo(T)) {
        \\            .@"struct" => |info| inline for (info.field_names, info.field_types) |field_name, field_type| {
        \\                const field_ptr = &@field(value.*, field_name);
        \\                if (comptime isUri(field_name) and isBytes(field_type)) {
        \\                    @constCast(field_ptr).* = c.editor(field_ptr.*);
        \\                } else {
        \\                    c.walk(field_ptr);
        \\                }
        \\            },
        \\            .@"union" => |info| {
        \\                if (info.tag_type) |T2| {
        \\                    switch (value.*) {
        \\                        inline else => |*payload, tag| {
        \\                            _ = @as(T2, tag);
        \\                            c.walk(payload);
        \\                        },
        \\                    }
        \\                }
        \\            },
        \\            .optional => {
        \\                if (value.*) |*payload| c.walk(payload);
        \\            },
        \\            .pointer => |pointer| switch (pointer.size) {
        \\                .slice => {
        \\                    if (pointer.child == u8) return;
        \\                    for (value.*) |*item| c.walk(item);
        \\                },
        \\                else => {},
        \\            },
        \\            else => {},
        \\        }
        \\    }
        \\    fn remap(c: *Ctx, result: anytype) @TypeOf(result) {
        \\        var remapped = result;
        \\        c.walk(&remapped);
        \\        return remapped;
        \\    }
        \\};
        \\fn isUri(comptime name: []const u8) bool {
        \\    return name.len >= 3 and (name[0] == 'u' or name[0] == 't') and name[name.len - 1] == 'i';
        \\}
        \\fn isBytes(comptime T: type) bool {
        \\    return switch (@typeInfo(T)) {
        \\        .pointer => |pointer| pointer.size == .slice and pointer.child == u8 and pointer.attrs.@"const",
        \\        else => false,
        \\    };
        \\}
        \\const Doc = union(enum) { text: []const u8, loc: Loc };
        \\const Row = struct { n: u32, d: Doc, o: ?Doc };
        \\export fn start() u8 {
        \\    var c: Ctx = .{ .hits = 0 };
        \\    var a = [_]Row{ .{ .n = 1, .d = .{ .text = "a" }, .o = null }, .{ .n = 2, .d = .{ .loc = .{ .uri = "wxyz", .line = 3 } }, .o = .{ .loc = .{ .uri = "qw", .line = 1 } } } };
        \\    const v = c.remap(@as([]const Row, &a));
        \\    const o = v[1].o orelse return 9;
        \\    return @intCast(36 + v[1].d.loc.uri.len + c.hits + o.loc.uri.len);
        \\}
    , "start", 42);
}

test "optional record captures borrow their payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const State = struct {
        \\    source: []const u8,
        \\    hits: u32,
        \\    fn deinit(s: *State) void {
        \\        s.hits = 0;
        \\    }
        \\};
        \\fn Map(comptime V: type) type {
        \\    return struct {
        \\        const Self = @This();
        \\        v: ?V,
        \\        fn get(m: Self, n: u32) ?V {
        \\            if (n == 0) return null;
        \\            return m.v;
        \\        }
        \\    };
        \\}
        \\const H = struct {
        \\    files: Map(State),
        \\    fn f(h: *H, n: u32) error{Oom}!?[]const u8 {
        \\        if (n > 1) {
        \\            if (h.files.get(n)) |state| {
        \\                return try pick(&state, n);
        \\            }
        \\        }
        \\        return null;
        \\    }
        \\};
        \\fn pick(s: *const State, n: u32) error{Oom}![]const u8 {
        \\    if (n == 9) return error.Oom;
        \\    return s.source[0..n];
        \\}
        \\export fn start() u8 {
        \\    var h: H = .{ .files = .{ .v = .{ .source = "abcd", .hits = 1 } } };
        \\    if ((h.f(1) catch return 1) != null) return 2;
        \\    if (h.f(9)) |_| return 3 else |_| {}
        \\    const v = (h.f(3) catch return 4) orelse return 5;
        \\    return @intCast(39 + v.len);
        \\}
    , "start", 42);
}

test "integer pointer constants initialize erased context fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const H = struct {
        \\    ptr: *anyopaque,
        \\    n: u8,
        \\    pub const noop_ptr: *anyopaque = @ptrFromInt(~@as(usize, 0));
        \\    fn init(n: u8) H {
        \\        return .{ .ptr = noop_ptr, .n = n };
        \\    }
        \\    fn idle(h: *const H) bool {
        \\        return h.ptr == noop_ptr;
        \\    }
        \\    fn set(h: *H, p: *anyopaque) void {
        \\        if (h.ptr != noop_ptr) h.n = 0;
        \\        h.ptr = p;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var h: H = .init(41);
        \\    if (!h.idle()) return 1;
        \\    var x: u8 = 0;
        \\    h.set(&x);
        \\    if (h.idle()) return 2;
        \\    return h.n + 1;
        \\}
    , "start", 42);
}

test "globals keep records with sibling factory fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Hash(comptime K: type, comptime C: type) type {
        \\    return struct {
        \\        keys: []const K,
        \\        n: u32,
        \\        ctx: C,
        \\        const empty: @This() = .{ .keys = &.{}, .n = 0, .ctx = undefined };
        \\    };
        \\}
        \\const Map = struct {
        \\    table: Table,
        \\    n: u32,
        \\    const Ctx = struct {};
        \\    const Table = Hash(u8, Ctx);
        \\    fn init(n: u32) Map {
        \\        return .{ .table = .empty, .n = n };
        \\    }
        \\};
        \\var m: Map = undefined;
        \\export fn start() u8 {
        \\    m = .init(42);
        \\    return @intCast(m.n + m.table.n);
        \\}
    , "start", 42);
}

test "optional scalar locals pass by address" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn set(q: *?u32, n: u64) void {
        \\    q.* = @intCast(n);
        \\}
        \\export fn start() u8 {
        \\    var v: ?u32 = null;
        \\    set(&v, 42);
        \\    return @intCast(v.?);
        \\}
    , "start", 42);
}

test "nested field defaults carry callback tables" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const VTable = struct {
        \\    read: *const fn (t: *Transport, n: u32) error{Bad}!u32,
        \\};
        \\const Transport = struct {
        \\    vtable: *const VTable,
        \\    fn get(t: *Transport, n: u32) error{Bad}!u32 {
        \\        return t.vtable.read(t, n);
        \\    }
        \\};
        \\const Message = struct {
        \\    transport: Transport = .{ .vtable = &.{ .read = readOne } },
        \\    n: u32 = 2,
        \\    fn readOne(_: *Transport, n: u32) error{Bad}!u32 {
        \\        return n + session.n;
        \\    }
        \\};
        \\var session: Message = .{};
        \\export fn start() u8 {
        \\    return @intCast(session.transport.get(40) catch 1);
        \\}
    , "start", 42);
}

test "constant rows outlive the function that returns them" {
    var s = Session.init(gpa);
    defer s.deinit();
    // Only machine code reuses the frame of a function that returned.
    const image = try s.compile(
        \\const Item = struct { x: u32, name: ?[]const u8 = null };
        \\const Holder = struct { items: ?[]const Item = null };
        \\fn clobber(n: u32) u32 {
        \\    var a: [200]u32 = undefined;
        \\    for (&a, 0..) |*p, i| p.* = @intCast(i + 100);
        \\    return a[n];
        \\}
        \\fn items(n: u32) []const Item {
        \\    if (n == 0) return &.{};
        \\    return &.{ .{ .x = 42 }, .{ .x = 7, .name = "abc" } };
        \\}
        \\fn item(n: u32) ?*const Item {
        \\    if (n == 0) return null;
        \\    return &.{ .x = 42 };
        \\}
        \\fn fill(h: *Holder) void {
        \\    h.items = &.{.{ .x = 13 }};
        \\}
        \\export fn start() u8 {
        \\    var h: Holder = .{};
        \\    fill(&h);
        \\    const i = items(1);
        \\    const p = item(1).?;
        \\    if (clobber(3) != 103) return 1;
        \\    if (h.items.?[0].x != 13) return 2;
        \\    if (i[0].x != 42 or i[1].name.?.len != 3) return 3;
        \\    return @intCast(p.x);
        \\}
    , "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "constant unions callbacks and nested rows outlive their function" {
    var s = Session.init(gpa);
    defer s.deinit();
    // Only machine code reuses the frame of a function that returned.
    const image = try s.compile(
        \\const Kind = union(enum) { a: u32, b, c: []const u8 };
        \\const Item = struct { x: u32, name: ?[]const u8 = null };
        \\const Group = struct { x: u32, items: []const Item };
        \\const Action = struct { x: u32, run: *const fn (u32) u32 };
        \\fn two(n: u32) u32 {
        \\    return n * 2;
        \\}
        \\fn clobber(n: u32) u32 {
        \\    var a: [200]u32 = undefined;
        \\    for (&a, 0..) |*p, i| p.* = @intCast(i + 100);
        \\    return a[n];
        \\}
        \\fn kinds(n: u32) []const Kind {
        \\    if (n == 0) return &.{};
        \\    return &.{ .b, .{ .a = 39 }, .{ .c = "abc" } };
        \\}
        \\fn groups(n: u32) []const Group {
        \\    if (n == 0) return &.{};
        \\    return &.{ .{ .x = 6, .items = &.{ .{ .x = 1 }, .{ .x = 3, .name = "pq" } } }, .{ .x = 9, .items = &.{} } };
        \\}
        \\fn actions(n: u32) []const Action {
        \\    if (n == 0) return &.{};
        \\    return &.{ .{ .x = 5, .run = two }, .{ .x = 21, .run = two } };
        \\}
        \\export fn start() u8 {
        \\    const k = kinds(1);
        \\    const g = groups(1);
        \\    const a = actions(1);
        \\    if (clobber(3) != 103) return 1;
        \\    if (k[1].a != 39 or k[2].c[2] != 'c') return 2;
        \\    if (g[0].items[1].x != 3 or g[0].items[1].name.?[1] != 'q') return 3;
        \\    return @intCast(a[1].run(a[1].x));
        \\}
    , "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "returned literals keep named strings and undefined fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    // Only machine code reuses the frame of a function that returned.
    const image = try s.compile(
        \\const Item = struct { x: u32, name: []const u8 = "", y: u32 = undefined };
        \\const named = "wxyz";
        \\fn clobber(n: u32) u32 {
        \\    var a: [200]u32 = undefined;
        \\    for (&a, 0..) |*p, i| p.* = @intCast(i + 100);
        \\    return a[n];
        \\}
        \\fn items(n: u32) []const Item {
        \\    if (n == 0) return &.{};
        \\    return &.{ .{ .x = 30 }, .{ .x = 8, .name = named } };
        \\}
        \\export fn start() u8 {
        \\    const i = items(1);
        \\    if (clobber(3) != 103) return 1;
        \\    if (i[1].name.len != 4 or i[1].name[3] != 'z') return 2;
        \\    return @intCast(i[0].x + i[1].x + i[1].name.len);
        \\}
    , "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "constant record literals accept a const cast" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const P = struct { x: u32, y: u32 = 2 };
        \\fn read(p: *P) u32 {
        \\    return p.x + p.y;
        \\}
        \\export fn start() u8 {
        \\    const a: *P = @constCast(&P{ .x = 18 });
        \\    const b: *const P = &.{ .x = 20 };
        \\    return @intCast(read(a) + read(@constCast(b)));
        \\}
    , "start", 42);
}

test "computed optional results fill through erased pointers" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Hover = struct { a: u32, b: []const u8 };
        \\const Either = union(enum) { one: Hover, many: []const Hover };
        \\fn emptyResult(comptime T: type) T {
        \\    return switch (@typeInfo(T)) {
        \\        .optional => null,
        \\        else => @compileError("unsupported"),
        \\    };
        \\}
        \\fn Result(comptime m: []const u8) type {
        \\    if (m.len == 1) return ?Hover;
        \\    if (m.len == 2) return ?[]const Hover;
        \\    return ?Either;
        \\}
        \\const rows = [_]Hover{ .{ .a = 4, .b = "x" }, .{ .a = 7, .b = "yz" } };
        \\fn run(m: []const u8, n: u32, r: *anyopaque) !void {
        \\    if (n == 0) return;
        \\    if (n == 9) return error.Bad;
        \\    if (m.len == 1) {
        \\        const out: *?Hover = @ptrCast(@alignCast(r));
        \\        out.* = .{ .a = n, .b = "abc" };
        \\    } else if (m.len == 2) {
        \\        const out: *?[]const Hover = @ptrCast(@alignCast(r));
        \\        out.* = rows[0..n];
        \\    } else {
        \\        const out: *?Either = @ptrCast(@alignCast(r));
        \\        if (n == 1) {
        \\            out.* = .{ .one = .{ .a = 5, .b = "q" } };
        \\        } else {
        \\            out.* = .{ .many = &rows };
        \\        }
        \\    }
        \\}
        \\fn send(comptime m: []const u8, n: u32) !Result(m) {
        \\    var result: Result(m) = emptyResult(Result(m));
        \\    try run(m, n, @ptrCast(&result));
        \\    return result;
        \\}
        \\fn sum(e: Either) u32 {
        \\    return switch (e) {
        \\        .one => |h| h.a + @as(u32, @intCast(h.b.len)),
        \\        .many => |hs| hs[1].a * 2 + @as(u32, @intCast(hs.len)),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    if ((send("a", 0) catch return 1) != null) return 2;
        \\    if (send("aaa", 9)) |_| return 3 else |_| {}
        \\    const h = (send("a", 6) catch return 4) orelse return 5;
        \\    const s = (send("aa", 2) catch return 6) orelse return 7;
        \\    const t = (send("aaa", 2) catch return 8) orelse return 9;
        \\    if (h.a != 6 or h.b.len != 3 or s[1].a != 7) return 10;
        \\    return @intCast(26 + sum(t));
        \\}
    , "start", 42);
}

test "a caught pointer error keeps its name in an inferred set" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Entry = struct { fd: u8, open: bool = true };
        \\fn get(e: ?*Entry, n: u8) !*Entry {
        \\    if (n == 0) return error.Closed;
        \\    return e orelse error.Invalid;
        \\}
        \\fn close(e: ?*Entry, n: u8, closed: *u8) !void {
        \\    const p = get(e, n) catch |err| switch (err) {
        \\
    ;
    const tail =
        \\
        \\        else => return err,
        \\    };
        \\    p.open = false;
        \\    closed.* += p.fd;
        \\}
        \\fn count(e: ?*Entry, n: u8, closed: *u8) !u8 {
        \\    const p = get(e, n) catch |err| switch (err) {
        \\        error.Closed => return 0,
        \\        else => return err,
        \\    };
        \\    closed.* += p.fd;
        \\    return 1;
        \\}
        \\export fn start() u8 {
        \\    var closed: u8 = 0;
        \\    var a: Entry = .{ .fd = 20 };
        \\    close(&a, 0, &closed) catch return 1;
        \\    if (!a.open or closed != 0) return 2;
        \\    close(&a, 1, &closed) catch return 3;
        \\    if (a.open) return 4;
        \\    if (close(null, 1, &closed)) |_| return 5 else |err| if (err != error.Invalid) return 6;
        \\    const x = count(&a, 0, &closed) catch return 7;
        \\    const y = count(&a, 1, &closed) catch return 8;
        \\    if (count(null, 1, &closed)) |_| return 9 else |err| if (err != error.Invalid) return 10;
        \\    return closed + x + y * 2;
        \\}
    ;
    try tests.checkSource(&s, head ++ "        error.Closed => return," ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "        error.Closed => return n," ++ tail, "start"));
}

test "a record recovery can call another fallible function" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const File = struct { handle: u8, flags: struct { nb: bool = false } = .{} };
        \\fn open(n: u8) error{ Missing, Denied, Busy }!File {
        \\    return switch (n) {
        \\        0 => error.Missing,
        \\        1 => error.Denied,
        \\        2 => error.Busy,
        \\        else => .{ .handle = n },
        \\    };
        \\}
        \\fn create(n: u8, made: *u8) error{ NoSpace, Denied }!File {
        \\    made.* += 1;
        \\    if (n > 100) return error.NoSpace;
        \\    return .{ .handle = 20, .flags = .{ .nb = true } };
        \\}
        \\fn write(n: u8, m: u8, made: *u8) !u8 {
        \\    errdefer made.* += 100;
        \\
    ;
    const tail =
        \\
        \\        error.Missing => try create(m, made),
        \\        else => return err,
        \\    };
        \\    defer made.* += 10;
        \\    return file.handle + @intFromBool(file.flags.nb);
        \\}
        \\export fn start() u8 {
        \\    var made: u8 = 0;
        \\    const a = write(5, 0, &made) catch return 1;
        \\    const b = write(0, 0, &made) catch return 2;
        \\    if (made != 21) return 3;
        \\    if (write(0, 200, &made)) |_| return 4 else |err| if (err != error.NoSpace) return 5;
        \\    if (made != 122) return 6;
        \\    if (write(2, 0, &made)) |_| return 7 else |err| if (err != error.Busy) return 8;
        \\    if (made != 222) return 9;
        \\    return a + b + 16;
        \\}
    ;
    try tests.checkSource(&s, head ++ "    const file = open(n) catch |err| switch (err) {" ++ tail, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "    const file: struct { handle: u8, flags: struct { nb: bool } } = open(n) catch |err| switch (err) {" ++ tail, "start"));
}

test "a crowded caller translates each error of a pointer helper" {
    var s = Session.init(gpa);
    defer s.deinit();
    // Expanding every call would analyze the leaf 9,216 times.
    const source = "var cell: u32 = 0;\n" ++
        "fn leaf(x: u32) !*u32 { if (x == 0) return error.Zero; if (x >= 960) return error.Full; return &cell; }\n" ++
        "fn a(x: u32) !void {\n" ++ tests.repeat("    (try leaf(x)).* += 1;\n", 24) ++ "}\n" ++
        "fn b(x: u32) !void {\n" ++ tests.repeat("    try a(x);\n", 24) ++ "}\n" ++
        "fn c(x: u32) !void {\n    if (x > 1000) return error.Far;\n" ++ tests.repeat("    try b(x);\n", 16) ++ "}\n" ++
        \\fn code(x: u32) u8 {
        \\    c(x) catch |err| return switch (err) {
        \\        error.Far => 1,
        \\        error.Zero => 2,
        \\        error.Full => 39,
        \\    };
        \\    return 0;
        \\}
        \\export fn start() u8 { return code(0) + code(960) + code(1001); }
    ;
    const image = try s.compile(source, "start");
    defer gpa.free(image);
    try tests.compareFresh(gpa, source, "start", image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

// Each function captures the three before it, so copying a callee at every
// call multiplies the program by about 2.5 for each one added.
fn errorFan(set: enum { open, inferred }, shape: enum { file, method, generic }, count: usize, tail: []const u8) ![:0]u8 {
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    const w = &text.writer;
    const result = if (set == .open) "anyerror!void" else "!void";
    const params, const prefix = switch (shape) {
        .file => .{ "x: u32", "" },
        .method => .{ "f: *Fan, x: u32", "f." },
        .generic => .{ "x: anytype", "" },
    };
    if (shape == .method) try w.writeAll("const Fan = struct {\n    steps: u32 = 0,\n");
    const step = if (shape == .method) "    f.steps += 1;\n" else "";
    try w.print("fn g0({s}) {s} {{\n{s}    return leaf(x);\n}}\n", .{ params, result, step });
    for (1..count) |i| {
        try w.print("fn g{d}({s}) {s} {{\n{s}", .{ i, params, result, step });
        for (1..4) |back| try w.print("    {s}g{d}(x) catch |err| return err;\n", .{ prefix, i -| back });
        try w.print("    return {s}g{d}(x);\n}}\n", .{ prefix, i - 1 });
    }
    if (shape == .method) try w.writeAll("};\nvar fan: Fan = .{};\n");
    try w.print("fn top(x: u32) {s} {{ return {s}g{d}(x); }}\n{s}", .{ result, if (shape == .method) "fan." else "", count - 1, tail });
    return text.toOwnedSliceSentinel(0);
}

test "captures of open calls keep each error and grow with the source" {
    // A pointer hides one error from every name table on the way out.
    const leaf =
        \\
        \\fn hidden(x: u32) anyerror!void { if (x == 4) return error.Hidden; }
        \\fn leaf(x: u32) anyerror!void {
        \\    if (x == 1) return error.A;
        \\    if (x == 2) return error.B;
        \\    if (x == 3) return error.SkipZigTest;
        \\    var f: *const fn (u32) anyerror!void = &hidden;
        \\    _ = &f;
        \\    return f(x);
        \\}
        \\
    ;
    const edited = "fn leaf(x: u32) anyerror!void {\n    return if (x == 1) error.B else if (x == 2) error.Late else error.A;\n}\n";
    const probe =
        \\export fn probe(x: u32) u32 {
        \\    top(x) catch |err| return @as(u32, switch (err) {
        \\        error.A => 1,
        \\        error.B => 2,
        \\        error.SkipZigTest => 3,
        \\        error.Hidden => 4,
        \\        else => 5,
        \\    }) + 10 * @as(u32, @intCast(@errorReturnTrace().?.index));
        \\    return 0;
        \\}
        \\export fn start() u8 { return @intCast(probe(1)); }
    ;
    inline for (.{ .file, .method, .generic }) |shape| {
        var s = Session.init(gpa);
        defer s.deinit();
        // Every one of the 12 functions, top and leaf add a return address.
        // The pointer's target adds one more.
        for ([_][]const u8{ leaf ++ probe, edited ++ probe }, [_][4]u64{ .{ 141, 142, 143, 154 }, .{ 142, 145, 141, 141 } }) |tail, expected| {
            const source = try errorFan(.open, shape, 12, tail);
            defer gpa.free(source);
            {
                var fresh = Session.init(gpa);
                defer fresh.deinit();
                try fresh.beginFiles(&traceFiles(source), "start");
                var frames: [32]ir.Frame = undefined;
                var scratch: [2048]u64 = undefined;
                var cells: [4096]memory.Cell = undefined;
                var mem = memory.Memory.init(&cells);
                const graph = try tests.prepareGraph(&fresh, "probe", &mem);
                for (expected, 1..) |value, x| try testing.expectEqual(value, try graph.execute(&.{x}, &frames, &scratch, .{ .blocks = 512 }, &mem));
            }
            const image = try s.compileFiles(&traceFiles(source), "start");
            defer gpa.free(image);
            var clean = Session.init(gpa);
            defer clean.deinit();
            const again = try clean.compileFiles(&traceFiles(source), "start");
            defer gpa.free(again);
            try testing.expectEqualSlices(u8, again, image);
            if (tests.native) try tests.execute(image, .{ .exited = @intCast(expected[0]) });
        }
        var sizes: [3]usize = undefined;
        for (&sizes, [_]usize{ 12, 24, 48 }) |*size, count| {
            const source = try errorFan(.open, shape, count, leaf ++ probe);
            defer gpa.free(source);
            const image = try s.compileFiles(&traceFiles(source), "start");
            defer gpa.free(image);
            size.* = image.len;
        }
        // Twice as many new functions add about twice as many bytes.
        try testing.expect(sizes[2] - sizes[1] < 3 * (sizes[1] - sizes[0]));
    }
}

test "captures of inferred sets keep exact names through edits and grow with the source" {
    const three = "fn leaf(x: u32) !void {\n    if (x == 1) return error.A;\n    if (x == 2) return error.SkipZigTest;\n    if (x == 3) return error.B;\n}\n";
    const two = "fn leaf(x: u32) !void {\n    if (x == 1) return error.B;\n    if (x == 2) return error.Late;\n}\n";
    // Neither switch has an else, so a missing or stale name cannot compile.
    const names =
        \\fn code(x: u32) u32 {
        \\    top(x) catch |err| return @as(u32, switch (err) { error.A => 1, error.B => 2, error.SkipZigTest => 3 }) + 10 * index();
        \\    return 0;
        \\}
        \\
    ;
    const renamed =
        \\fn code(x: u32) u32 {
        \\    top(x) catch |err| return @as(u32, switch (err) { error.Late => 4, error.B => 2 }) + 10 * index();
        \\    return 0;
        \\}
        \\
    ;
    const probe =
        \\inline fn index() u32 { return @intCast(@errorReturnTrace().?.index); }
        \\export fn probe(x: u32) u32 { return code(x); }
        \\export fn start() u8 { return @intCast(code(1)); }
    ;
    inline for (.{ .file, .method, .generic }) |shape| {
        var s = Session.init(gpa);
        defer s.deinit();
        // The leaf, 12 functions and top each add a return address.
        const revisions = [_]struct { []const u8, ?[4]u64 }{
            .{ three ++ names ++ probe, .{ 0, 141, 143, 142 } },
            .{ two ++ names ++ probe, null },
            .{ two ++ renamed ++ probe, .{ 0, 142, 144, 0 } },
            .{ three ++ renamed ++ probe, null },
            .{ three ++ names ++ probe, .{ 0, 141, 143, 142 } },
        };
        for (revisions) |revision| {
            const tail, const expected = revision;
            const source = try errorFan(.inferred, shape, 12, tail);
            defer gpa.free(source);
            const values = expected orelse {
                try testing.expectError(error.TypeMismatch, s.compileFiles(&traceFiles(source), "start"));
                continue;
            };
            var fresh = Session.init(gpa);
            defer fresh.deinit();
            try fresh.beginFiles(&traceFiles(source), "start");
            var frames: [32]ir.Frame = undefined;
            var scratch: [4096]u64 = undefined;
            var cells: [4096]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const graph = try tests.prepareGraph(&fresh, "probe", &mem);
            // Success would make about 2,000 calls. Failures take one path.
            for (values[1..], 1..) |value, x| if (value != 0)
                try testing.expectEqual(value, try graph.execute(&.{x}, &frames, &scratch, .{ .blocks = 1024 }, &mem));
            try fresh.generate();
            const clean = try fresh.finish();
            defer gpa.free(clean);
            const image = try s.compileFiles(&traceFiles(source), "start");
            defer gpa.free(image);
            try testing.expectEqualSlices(u8, clean, image);
            if (tests.native) try tests.execute(image, .{ .exited = @intCast(values[1]) });
        }
        // Deeper than one query can nest, and than expansion could reach.
        var sizes: [3]usize = undefined;
        for (&sizes, [_]usize{ 12, 24, 48 }) |*size, count| {
            const source = try errorFan(.inferred, shape, count, three ++ names ++ probe);
            defer gpa.free(source);
            const image = try s.compileFiles(&traceFiles(source), "start");
            defer gpa.free(image);
            size.* = image.len;
        }
        try testing.expect(sizes[2] - sizes[1] < 3 * (sizes[1] - sizes[0]));
    }
}

// The same fan with a payload: each function adds the results of the three
// before it, one through a catch, one through a try and one inspected.
fn payloadFan(result: []const u8, shape: enum { file, method, generic }, count: usize, tail: []const u8) ![:0]u8 {
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    const w = &text.writer;
    const params, const prefix = switch (shape) {
        .file => .{ "x: u32", "" },
        .method => .{ "f: *Fan, x: u32", "f." },
        .generic => .{ "x: anytype", "" },
    };
    if (shape == .method) try w.writeAll("const Fan = struct {\n    steps: u32 = 0,\n");
    const step = if (shape == .method) "    f.steps += 1;\n" else "";
    try w.print("fn g0({s}) {s} {{\n{s}    return leaf(x);\n}}\n", .{ params, result, step });
    for (1..count) |i| {
        try w.print("fn g{d}({s}) {s} {{\n{s}", .{ i, params, result, step });
        try w.print("    const a = {s}g{d}(x) catch |err| return err;\n", .{ prefix, i - 1 });
        try w.print("    const b = try {s}g{d}(x);\n", .{ prefix, i -| 2 });
        if (shape == .generic) {
            try w.print("    if (g{d}(x)) |c| return take(a) + take(b) + take(c) else |err| return err;\n}}\n", .{i -| 3});
        } else {
            try w.print("    const saved = {s}g{d}(x);\n    const c = saved catch |err| return err;\n", .{ prefix, i -| 3 });
            try w.writeAll("    return take(a) + take(b) + take(c);\n}\n");
        }
    }
    if (shape == .method) try w.writeAll("};\nvar fan: Fan = .{};\n");
    try w.print("fn top(x: u32) {s} {{ return {s}g{d}(x); }}\n{s}", .{ result, if (shape == .method) "fan." else "", count - 1, tail });
    return text.toOwnedSliceSentinel(0);
}

// Runs probe on 0, 1, ... within limits that suit a deep call graph, and
// returns the clean image. The caller owns it.
fn checkProbe(source: [:0]const u8, expected: []const u32) ![]u8 {
    var fresh = Session.init(gpa);
    defer fresh.deinit();
    try fresh.beginFiles(&traceFiles(source), "start");
    var frames: [32]ir.Frame = undefined;
    var scratch: [4096]u64 = undefined;
    var cells: [8192]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&fresh, "probe", &mem);
    for (expected, 0..) |want, x|
        try testing.expectEqual(want, try graph.execute(&.{x}, &frames, &scratch, .{ .blocks = 1 << 14 }, &mem));
    try fresh.generate();
    const image = try fresh.finish();
    errdefer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = @intCast(expected[1]) });
    return image;
}

test "captures of fallible payloads keep names and values through edits and grow with the source" {
    const before = "if (x == 1) return error.A; if (x == 2) return error.SkipZigTest; if (x == 3) return error.B;";
    const after = "if (x == 1) return error.B; if (x == 2) return error.Late;";
    inline for (.{
        .{ "!u32", .file, "u32", "v", "7", 7 },
        // The payload needs the bits a 32-bit word would lose.
        .{ "!u64", .method, "u64", "v", "3 << 33", 3 },
        .{ "anyerror!u32", .generic, "u32", "v", "7", 7 },
        .{ "anyerror!?u32", .file, "u32", "v orelse 5", "if (x == 0) null else 7", 5 },
    }) |case| {
        const result, const shape, const Sum, const value, const success, const unit = case;
        const payload = comptime result[std.mem.findScalar(u8, result, '!').? + 1 ..];
        const open = result[0] != '!';
        const common = "fn take(v: " ++ payload ++ ") " ++ Sum ++ " { return " ++ value ++ "; }\n" ++
            "inline fn index() u32 { return @intCast(@errorReturnTrace().?.index); }\n" ++
            "fn code(x: u32) u32 {\n    const v = top(x) catch |err| return @as(u32, switch (err) { ";
        const rest = (if (open) ", else => 9" else "") ++ " }) + 10 * index();\n    return 1000 + @as(u32, @truncate(take(v)" ++
            (if (comptime std.mem.eql(u8, Sum, "u64")) " >> 33" else "") ++ "));\n}\n" ++
            "export fn probe(x: u32) u32 { return code(x); }\nexport fn start() u8 { return @intCast(code(1)); }";
        const leaf = "fn leaf(x: u32) " ++ result ++ " { ";
        const three = leaf ++ before ++ " return " ++ success ++ "; }\n";
        const two = leaf ++ after ++ " return " ++ success ++ "; }\n";
        // Without an else, a missing or stale name cannot compile.
        const names = common ++ "error.A => 1, error.B => 2, error.SkipZigTest => 3" ++ rest;
        const renamed = common ++ "error.Late => 4, error.B => 2" ++ rest;

        var sums: [9]u32 = undefined;
        for (&sums, 0..) |*sum, i| sum.* = if (i == 0) unit else sums[i - 1] + sums[i -| 2] + sums[i -| 3];
        const total = 1000 + sums[8];

        var s = Session.init(gpa);
        defer s.deinit();
        // The leaf, 9 functions and top each add a return address.
        const revisions = [_]struct { []const u8, ?[]const u32 }{
            .{ three ++ names, &.{ total, 111, 113, 112 } },
            .{ two ++ names, null },
            .{ two ++ renamed, &.{ total, 112, 114 } },
            .{ three ++ renamed, null },
            .{ three ++ names, &.{ total, 111, 113, 112 } },
        };
        for (revisions) |revision| {
            const tail, const expected = revision;
            if (open and expected == null) continue;
            const source = try payloadFan(result, shape, 9, tail);
            defer gpa.free(source);
            const values = expected orelse {
                try testing.expectError(error.TypeMismatch, s.compileFiles(&traceFiles(source), "start"));
                continue;
            };
            const clean = try checkProbe(source, values);
            defer gpa.free(clean);
            const image = try s.compileFiles(&traceFiles(source), "start");
            defer gpa.free(image);
            try testing.expectEqualSlices(u8, clean, image);
        }
        var sizes: [3]usize = undefined;
        for (&sizes, [_]usize{ 12, 24, 48 }) |*size, count| {
            const source = try payloadFan(result, shape, count, three ++ names);
            defer gpa.free(source);
            const image = try s.compileFiles(&traceFiles(source), "start");
            defer gpa.free(image);
            size.* = image.len;
        }
        try testing.expect(sizes[2] - sizes[1] < 3 * (sizes[1] - sizes[0]));
    }
}

test "a caller with an exact error set shares a fallible callee and keeps its names" {
    // A caller with its own set must not copy the call graph either.
    const leaf = "fn leaf(x: u32) !u32 { if (x == 1) return error.A; if (x == 2) return error.B; if (x == 3) return error.SkipZigTest; return 7; }\n";
    inline for (.{ .file, .method, .generic }) |shape| {
        inline for (.{ "error{ B, SkipZigTest, C, A }!u32", "!?u32" }) |result| {
            const tail = leaf ++ "fn take(v: u32) u32 { return v; }\n" ++
                "fn exact(x: u32) " ++ result ++ " { if (x == 4) return error.C; const v = try top(x); return v; }\n" ++
                \\export fn probe(x: u32) u32 {
                \\    _ = exact(x) catch |err| return switch (err) { error.A => 1, error.B => 2, error.SkipZigTest => 3, error.C => 4 };
                \\    return 9;
                \\}
                \\export fn start() u8 { return @intCast(probe(1)); }
            ;
            var s = Session.init(gpa);
            defer s.deinit();
            const small = try payloadFan("!u32", shape, 6, tail);
            defer gpa.free(small);
            gpa.free(try checkProbe(small, &.{ 9, 1, 2, 3, 4 }));
            var sizes: [3]usize = undefined;
            for (&sizes, [_]usize{ 12, 24, 48 }) |*size, count| {
                const source = try payloadFan("!u32", shape, count, tail);
                defer gpa.free(source);
                const image = try s.compile(source, "start");
                defer gpa.free(image);
                size.* = image.len;
            }
            try testing.expect(sizes[2] - sizes[1] < 3 * (sizes[1] - sizes[0]));
        }
    }
    var s = Session.init(gpa);
    defer s.deinit();
    // Sharing must not hide a name the caller's set lacks.
    const missing =
        \\fn deep(x: u32) !u32 { if (x == 1) return error.A; if (x == 2) return error.B; return x; }
        \\fn middle(x: u32) !u32 { const v = try deep(x); return v + 1; }
        \\fn exact(x: u32) error{A}!u32 { return middle(x); }
        \\export fn start() u32 { return exact(1) catch 5; }
    ;
    try testing.expectError(error.TypeMismatch, s.begin(missing, "start"));
}

test "the only error of a forwarded call keeps its name" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "void", "u32" }) |payload| {
        const value = comptime if (std.mem.eql(u8, payload, "u32")) "return x;" else "";
        const discard = comptime if (value.len != 0) "_ = " else "";
        inline for (.{ "x: u32", "x: anytype" }) |param| {
            const source = "fn leaf(" ++ param ++ ") !" ++ payload ++ " { if (x == 2) return error.Only; " ++ value ++ " }\n" ++
                "fn middle(" ++ param ++ ") !" ++ payload ++ " { " ++ discard ++ "try leaf(x); " ++ value ++ " }\n" ++
                "fn top(" ++ param ++ ") !" ++ payload ++ " { return try middle(x); }\n" ++
                "fn direct(x: u32) u32 { " ++ discard ++ "top(x) catch |err| return if (err == error.Only) 7 else 8; return 1; }\n";
            try tests.checkSource(&s, source ++ "export fn start() u32 { return direct(2) * 10 + direct(1); }", "start", 71);
            // A pointer type can declare the one error too.
            if (comptime std.mem.eql(u8, param, "x: u32")) try tests.checkSource(&s, source ++
                "export fn start() u32 {\n    var f: *const fn (u32) error{Only}!" ++ payload ++ " = &top;\n    _ = &f;\n    " ++
                discard ++ "f(2) catch |err| return if (err == error.Only) 7 else 8;\n    return 1;\n}", "start", 7);
        }
    }
}

test "a saved noinline scalar keeps the callee's inferred error order" {
    const image = try checkProbe(
        \\noinline fn read(n: u32) !u32 {
        \\    if (n < 3) return error.B;
        \\    if (n == 5) return error.A;
        \\    return n;
        \\}
        \\export fn probe(n: u32) u32 {
        \\    const saved = read(n);
        \\    if (saved) |v| return v else |e| return if (e == error.A) 11 else 22;
        \\}
        \\export fn start() u8 { return @intCast(probe(1)); }
    , &.{ 22, 22, 22, 3, 4, 11 });
    defer gpa.free(image);
}

test "a saved optional payload keeps each error name, null and value through edits" {
    const Edit = struct { []const u8, []const u8, []const u8, []const u32 };
    // The edits swap two names, whose ranks follow, then replace one.
    const edits = [_]Edit{
        .{ "error.B", "error.A", "error.A => 1, error.B => 2, error.SkipZigTest => 3, error.Z => 4", &.{ 10, 22, 21, 23, 11, 24 } },
        .{ "error.A", "error.B", "error.A => 1, error.B => 2, error.SkipZigTest => 3, error.Z => 4", &.{ 10, 21, 22, 23, 11, 24 } },
        .{ "error.A", "error.Late", "error.A => 1, error.Late => 5, error.SkipZigTest => 3, error.Z => 4", &.{ 10, 21, 25, 23, 11, 24 } },
        .{ "error.B", "error.A", "error.A => 1, error.B => 2, error.SkipZigTest => 3, error.Z => 4", &.{ 10, 22, 21, 23, 11, 24 } },
    };
    inline for (.{
        .{ "", "u32", "7" },
        .{ "", "K", ".two" },
        .{ "anyerror", "u32", "7" },
        .{ "error{{ Z, SkipZigTest, Late, B, A }}", "u32", "7" },
    }) |case| {
        // Format text, so its braces are doubled.
        const set, const payload, const success = case;
        const other = comptime if (set.len == 0) "" else ", else => 9";
        inline for (.{
            "const v = saved catch |err| return err;",
            "const v = try saved;",
            "if (x < 90) return saved;\n    const v = null;",
        }) |observe| {
            var s = Session.init(gpa);
            defer s.deinit();
            for (edits) |edit| {
                const first, const second, const prongs, const expected = edit;
                const source = try gpa.printSentinel("const K = enum {{ one, two }};\n" ++
                    "fn deep(x: u32) " ++ set ++ "!?" ++ payload ++ " {{\n    if (x == 1) return {s};\n    if (x == 2) return {s};\n" ++
                    "    if (x == 3) return error.SkipZigTest;\n    if (x == 4) return null;\n    return " ++ success ++ ";\n}}\n" ++
                    "fn use(x: u32) " ++ set ++ "!?" ++ payload ++ " {{\n    if (x == 5) return error.Z;\n    const saved = deep(x);\n    " ++ observe ++ "\n    return v;\n}}\n" ++
                    "export fn probe(x: u32) u32 {{\n    const last = use(x);\n    const v = last catch |err| return 20 + @as(u32, switch (err) {{ {s}" ++ other ++ " }});\n" ++
                    "    if (v) |value| return if (value == " ++ success ++ ") 10 else 12;\n    return 11;\n}}\n" ++
                    "export fn start() u8 {{ return @intCast(probe(1)); }}\n", .{ first, second, prongs }, 0);
                defer gpa.free(source);
                const clean = try checkProbe(source, expected);
                defer gpa.free(clean);
                const image = try s.compileFiles(&traceFiles(source), "start");
                defer gpa.free(image);
                try testing.expectEqualSlices(u8, clean, image);
            }
        }
    }
}

test "a self-recursive payload function keeps an exact set" {
    inline for (.{ "x: u32", "x: anytype" }) |param| {
        inline for (.{ "return try top(x - 3);", "return top(x - 3);", "return top(x - 3) catch |err| { if (err == error.B) return error.C; return err; };" }, .{ 2, 2, 3 }) |again, second| {
            const source = "fn top(" ++ param ++ ") !u64 { if (x == 1) return error.A; if (x == 2) return error.B; if (x == 90) return error.C; if (x > 3) " ++ again ++ " return x; }\n" ++
                \\fn exact(x: u32) error{ A, B, C }!u64 { return top(x); }
                \\export fn probe(x: u32) u32 {
                \\    const v = top(x) catch |err| return @as(u32, switch (err) { error.A => 1, error.B => 2, error.C => 3 }) + 10 * other(x);
                \\    return @intCast(v);
                \\}
                \\fn other(x: u32) u32 {
                \\    _ = exact(x) catch |err| return switch (err) { error.A => 1, error.B => 2, error.C => 3 };
                \\    return 0;
                \\}
                \\export fn start() u8 { return @intCast(probe(1)); }
            ;
            gpa.free(try checkProbe(source, &.{ 0, 11, 22, 3, 11, second * 11, 3, 11 }));
        }
    }
}

test "a self-recursive inferred set stays exact and a cycle between sets is an error" {
    var s = Session.init(gpa);
    defer s.deinit();
    const tail =
        \\
        \\fn code(x: u32) u32 {
        \\    top(x) catch |err| return switch (err) { error.A => 1, error.B => 2, error.C => 3 };
        \\    return 0;
        \\}
        \\export fn start() u32 { return code(0) * 1000 + code(1) * 100 + code(2) * 10 + code(4); }
    ;
    // Comparing or returning the unfinished set adds no name to it.
    const direct =
        \\fn leaf(x: u32) !void { if (x == 2) return error.B; }
        \\fn middle(x: u32) !void { leaf(x) catch |err| return err; }
        \\fn top(x: u32) !void {
        \\    if (x == 0) return error.A;
        \\    middle(x) catch |err| return err;
        \\    top(x - 1) catch |err| {
        \\        if (err == error.A) return error.C;
        \\        return err;
        \\    };
        \\}
    ;
    try tests.checkSource(&s, direct ++ tail, "start", 1322);
    const saved =
        \\fn top(x: u32) !void {
        \\    if (x == 0) return error.A;
        \\    if (x == 2) return error.B;
        \\    if (x == 9) return error.C;
        \\    const result = top(x - 1);
        \\    result catch |err| return err;
        \\}
    ;
    try tests.checkSource(&s, saved ++ tail, "start", 1122);
    // An explicit anyerror breaks the cycle, and its set needs a fallback.
    const open =
        \\fn top(x: u32) !void { if (x == 0) return error.A; other(x - 1) catch |err| return err; }
        \\fn other(x: u32) anyerror!void { if (x == 1) return error.B; top(x) catch |err| return if (err == error.A) error.C else err; }
    ;
    try testing.expectError(error.MissingSwitchCase, s.begin(open ++ tail, "start"));
    try tests.checkSource(&s, open ++
        \\
        \\export fn start() u32 {
        \\    top(1) catch |err| return switch (err) { error.C => 7, else => 8 };
        \\    return 0;
        \\}
    , "start", 7);
    // The second cycle is longer than one query can nest.
    const short =
        \\fn top(x: u32) !void { if (x == 0) return error.A; try other(x - 1); }
        \\fn other(x: u32) !void { if (x == 0) return error.B; if (x == 9) return error.C; top(x - 1) catch |err| return err; }
    ;
    const long =
        \\fn top(x: u32) !void { if (x == 0) return error.A; b(x - 1) catch |err| return err; }
        \\fn b(x: u32) !void { if (x == 0) return error.B; c(x) catch |err| return err; }
        \\fn c(x: u32) !void { if (x == 9) return error.C; d(x) catch |err| return err; }
        \\fn d(x: u32) !void { e(x) catch |err| return err; }
        \\fn e(x: u32) !void { f(x) catch |err| return err; }
        \\fn f(x: u32) !void { g(x) catch |err| return err; }
        \\fn g(x: u32) !void { top(x) catch |err| return err; }
    ;
    inline for (.{ short, long }) |cycle| {
        try testing.expectError(error.DepthExceeded, s.begin(cycle ++ tail, "start"));
        try testing.expectEqualStrings("inferred error set depends on itself through another function", s.diagnostic.?.reason.lowering);
    }
}

test "a reflected walk visits optional slices of inline unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Loc = struct { n: u32 };
        \\const Work = struct {
        \\    list: ?[]const union(enum) {
        \\        a: Loc,
        \\        b: struct { m: u32 },
        \\    } = null,
        \\    n: u32 = 0,
        \\};
        \\fn walk(value: anytype) u32 {
        \\    const T = @TypeOf(value.*);
        \\    switch (@typeInfo(T)) {
        \\        .@"struct" => |info| {
        \\            var n: u32 = 0;
        \\            inline for (info.field_names, info.field_types) |name, F| {
        \\                if (F == []const u8) n += 100;
        \\                n += walk(&@field(value.*, name));
        \\            }
        \\            return n;
        \\        },
        \\        .@"union" => switch (value.*) {
        \\            inline else => |*p| return walk(p),
        \\        },
        \\        .optional => {
        \\            if (value.*) |*p| return walk(p);
        \\            return 0;
        \\        },
        \\        .pointer => {
        \\            var n: u32 = 0;
        \\            for (value.*) |*p| n += walk(p);
        \\            return n;
        \\        },
        \\        .int => return value.*,
        \\        else => return 0,
        \\    }
        \\}
        \\export fn start() u8 {
        \\    var w: Work = .{ .n = 2 };
        \\    if (walk(&w) != 2) return 1;
        \\    w.list = &.{ .{ .a = .{ .n = 10 } }, .{ .b = .{ .m = 30 } } };
        \\    return @intCast(walk(&w));
        \\}
    , "start", 42);
}

test "a caught helper result falls back to an allocated record slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Range = struct { start: u32, end: u32 };
        \\var pool: [4]Range = undefined;
        \\const Allocator = struct {
        \\    ok: bool,
        \\    fn alloc(a: Allocator, comptime T: type, n: usize) error{Oom}![]T {
        \\        if (!a.ok) return error.Oom;
        \\        return pool[0..n];
        \\    }
        \\};
        \\fn List(comptime T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        fn take(l: *@This()) error{Oom}![]T {
        \\            return l.items;
        \\        }
        \\    };
        \\}
        \\const Handler = struct {
        \\    allocator: Allocator,
        \\    fn collect(h: *Handler, n: u32) ![]Range {
        \\        if (n == 9) return error.Bad;
        \\        const items = try h.allocator.alloc(Range, n);
        \\        for (items, 0..) |*r, i| r.* = .{ .start = @intCast(i), .end = @intCast(i + 5) };
        \\        var list: List(Range) = .{ .items = items };
        \\        return try list.take();
        \\    }
        \\    fn total(h: *Handler, n: u32) u32 {
        \\        const ranges = h.collect(n) catch (h.allocator.alloc(Range, 0) catch return 70);
        \\        var t: u32 = 0;
        \\        for (ranges) |r| t += r.end;
        \\        return t;
        \\    }
        \\};
        \\export fn start() u8 {
        \\    var h: Handler = .{ .allocator = .{ .ok = true } };
        \\    if (h.total(9) != 0) return 1;
        \\    return @intCast(24 + h.total(3));
        \\}
    , "start", 42);
}

test "an optional record keeps its string through a fallible generic call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Hover = struct { md: []const u8, a: u32, b: u32 };
        \\fn text(node: anytype) u32 {
        \\    return node.n;
        \\}
        \\fn doc(n: u32) !?[]const u8 {
        \\    if (n == 9) return error.Oom;
        \\    if (n == 0) return null;
        \\    return "abcd"[0..n];
        \\}
        \\fn forNode(node: anytype) !?Hover {
        \\    const md = try doc(text(node)) orelse return null;
        \\    return .{ .md = md, .a = 30, .b = node.n };
        \\}
        \\fn hover(n: u32) !?Hover {
        \\    const N = struct { n: u32 };
        \\    return forNode(N{ .n = n });
        \\}
        \\export fn start() u8 {
        \\    if ((hover(0) catch return 1) != null) return 2;
        \\    if (hover(9)) |_| return 3 else |_| {}
        \\    const h = (hover(4) catch return 4) orelse return 5;
        \\    return @intCast(h.md.len + h.a + h.b * 2);
        \\}
    , "start", 42);
}

test "an optional slice joins consecutive value breaks" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(p: ?[]const u8, n: usize) ?[]const u8 {
        \\    const path: ?[]const u8 = blk: {
        \\        if (p) |q| if (q.len > 3) break :blk q; if (p) |q| if (q.len == 1) break :blk q;
        \\        break :blk null;
        \\    };
        \\    return if (n < 90) path else null;
        \\}
        \\export fn start() u8 {
        \\    const a = pick("0123", 7) orelse return 1;
        \\    if (pick(null, 1) != null) return 2;
        \\    return @intCast(a.len + 38);
        \\}
    , "start", 42);
}

test "an optional slice joins captured and forwarded optionals" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(p: ?[]const u8, n: usize) ?[]const u8 {
        \\    const path: ?[]const u8 = blk: {
        \\        if (p) |q| if (q.len > 3) break :blk p; if (n > 90) break :blk p;
        \\        break :blk null;
        \\    };
        \\    return if (n < 90) path else null;
        \\}
        \\export fn start() u8 {
        \\    const a = pick("0123", 7) orelse return 1;
        \\    if (pick(null, 1) != null) return 2;
        \\    return @intCast(a.len + 38);
        \\}
    , "start", 42);
}

test "a pointer cast fills optional record pointer fields" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const T = struct { n: usize, next: ?*T = null };
        \\const O = struct { t: ?*T, c: ?*const T };
        \\fn sum(o: O) usize { return (if (o.t) |t| t.n else 1) + (if (o.c) |t| t.n else 2); }
        \\fn go(p: *anyopaque) usize {
        \\    return sum(.{ .t = @ptrCast(@alignCast(p)), .c = null }) + sum(.{ .t = null, .c = @ptrCast(@alignCast(p)) });
        \\}
        \\export fn start() u8 {
        \\    var t: T = .{ .n = 18 };
        \\    return @intCast(go(&t) + 3);
        \\}
    , "start", 42);
}

test "inline loops specialize type functions over file string constants" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn P(comptime m: []const u8) type {
        \\    if (!has(m)) @compileError("no " ++ m);
        \\    return if (m.len == 1) u8 else u32;
        \\}
        \\fn has(m: []const u8) bool { return m.len < 4; }
        \\const methods = [_][]const u8{ "a", "bc" };
        \\fn go(name: []const u8, params: *const anyopaque) usize {
        \\    inline for (methods) |m| {
        \\        if (name[0] == m[0]) {
        \\            const T = P(m);
        \\            const p: *const T = @ptrCast(@alignCast(params));
        \\            return p.*;
        \\        }
        \\    }
        \\    return 7;
        \\}
        \\export fn start() u8 {
        \\    var a: u8 = 5; var b: u32 = 30;
        \\    _ = .{ &a, &b };
        \\    return @intCast(go("a", &a) + go("bc", &b) + go("x", &b));
        \\}
    , "start", 42);
}

test "a reflected walk visits an absent record pointer in a factory" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn walk(value: anytype) u32 {
        \\    const T = @TypeOf(value.*);
        \\    switch (@typeInfo(T)) {
        \\        .@"struct" => |info| {
        \\            var n: u32 = 0;
        \\            inline for (info.field_names, info.field_types) |name, F| {
        \\                if (F == u32) n += 1;
        \\                n += walk(&@field(value.*, name));
        \\            }
        \\            return n;
        \\        },
        \\        .optional => {
        \\            if (value.*) |*p| return walk(p);
        \\            return 5;
        \\        },
        \\        .int => return value.*,
        \\        else => return 7,
        \\    }
        \\}
        \\const Header = struct { bits: u8 };
        \\fn Map(comptime K: type) type {
        \\    return struct { head: ?*Header = null, key: K, n: u32 };
        \\}
        \\export fn start() u8 {
        \\    var h: Header = .{ .bits = 3 };
        \\    var m: Map(u8) = .{ .key = 4, .n = 10 };
        \\    const a = walk(&m);
        \\    m.head = &h;
        \\    return @intCast(a + walk(&m));
        \\}
    , "start", 42);
}

test "optional record pointers keep their type through field addresses" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Header = struct { bits: u8 };
        \\const M = struct { head: ?*Header = null, n: u32 };
        \\fn A(v: anytype) u8 { return if (@TypeOf(v.*) == *Header) 1 else 0; }
        \\fn B(v: anytype) u8 { return if (@TypeOf(v.*) == ?*Header) 2 else 0; }
        \\fn C(v: anytype) u8 { const T = @TypeOf(v.*); return if (T == ?*Header) 4 else 0; }
        \\fn D(v: anytype) u8 { return if (@typeInfo(@TypeOf(v.*)) == .optional) 8 else 0; }
        \\fn X(v: anytype) u8 { if (v.*) |*q| return (if (@TypeOf(q.*) == *Header) 16 else 0) + (if (@TypeOf(q.*) == *const Header) 64 else 0) + (if (@TypeOf(q.*) == ?*Header) 64 else 0); return 0; }
        \\fn Y(v: ?*Header) u8 { return if (@TypeOf(v) == ?*Header) 12 else 0; }
        \\export fn start() u8 {
        \\    var h: Header = .{ .bits = 3 };
        \\    var m: M = .{ .head = &h, .n = 10 };
        \\    const p = &m.head;
        \\    return A(p) + B(p) + C(p) + D(p) + X(p) + Y(p.*);
        \\}
    , "start", 42);
}

test "an optional copy of a parameter type advances through a loop" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const N = struct {
        \\    v: u8, k: [3]u32,
        \\    fn parent(n: N) ?N { return if (n.v > 9) .{ .v = n.v - 7, .k = n.k } else null; }
        \\};
        \\fn depth(node: N) u8 {
        \\    var k: u8 = 0;
        \\    var current: ?@TypeOf(node) = node;
        \\    while (current) |n| : (current = n.parent()) k += n.v;
        \\    return k;
        \\}
        \\export fn start() u8 {
        \\    return depth(.{ .v = 21, .k = @splat(1) }) + 0;
        \\}
    , "start", 42);
}

test "a reflected field address keeps a many pointer type" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const L = struct { bytes: [*]u8, len: u32 };
        \\fn k(v: anytype) u8 {
        \\    return switch (@typeInfo(@TypeOf(v.*))) {
        \\        .pointer => |p| if (p.size == .many) 40 else 1,
        \\        .int => 2,
        \\        else => 3,
        \\    };
        \\}
        \\fn walk(v: anytype) u8 {
        \\    var n: u8 = 0;
        \\    inline for (@typeInfo(@TypeOf(v.*)).@"struct".field_names) |name| {
        \\        const p = &@field(v.*, name);
        \\        n += k(p);
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    var b = [_]u8{ 1, 2 };
        \\    var l: L = .{ .bytes = &b, .len = 2 };
        \\    return walk(&l);
        \\}
    , "start", 42);
}

test "a many pointer loads through its field address" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const L = struct { bytes: [*]const u8, len: u32 };
        \\fn k(v: anytype) u8 {
        \\    return v.*[1];
        \\}
        \\export fn start() u8 {
        \\    const b = [_]u8{ 1, 42 };
        \\    var l: L = .{ .bytes = &b, .len = 2 };
        \\    return k(&l.bytes);
        \\}
    , "start", 42);
}

test "a pointer to an optional union stores a caught call" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Loc = struct { line: u32, uri: []const u8 };
        \\const Def = union(enum) { loc: Loc, links: []const Loc };
        \\var bad: u32 = 0;
        \\fn find(n: u32, links: []const Loc) error{Bad}!?Def {
        \\    if (n == 0) return error.Bad;
        \\    if (n == 1) return null;
        \\    if (n == 2) return .{ .loc = .{ .line = 9, .uri = "abc" } };
        \\    return .{ .links = links };
        \\}
        \\fn request(out: *anyopaque, n: u32, links: []const Loc) void {
        \\    const r: *?Def = @ptrCast(@alignCast(out));
        \\    r.* = find(n, links) catch |err| {
        \\        if (err == error.Bad) bad += 1;
        \\        return;
        \\    };
        \\}
        \\fn score(d: ?Def) u32 {
        \\    const v = d orelse return 1;
        \\    return switch (v) {
        \\        .loc => |l| l.line + @as(u32, @intCast(l.uri.len)),
        \\        .links => |s| s[1].line + @as(u32, @intCast(s.len)),
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const links = [_]Loc{ .{ .line = 9, .uri = "abc" }, .{ .line = 4, .uri = "z" } };
        \\    var d: ?Def = null;
        \\    request(&d, 2, &links);
        \\    request(&d, 0, &links);
        \\    const a = score(d);
        \\    request(&d, 1, &links);
        \\    const b = score(d);
        \\    request(&d, 3, &links);
        \\    return @intCast(a + b + score(d) + bad * 23);
        \\}
    , "start", 42);
}

test "queued error probe helpers spend independent lowering graphs" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn sq(comptime n: u32) u8 {
        \\    return n % 3;
        \\}
        \\fn first(p: *u16) !void {
        \\    inline for (0..450) |i| if (comptime sq(i) > 2) unreachable;
        \\    p.* += 7;
        \\}
        \\fn second(p: *u16) !void {
        \\    inline for (0..450) |i| if (comptime sq(i + 1000) > 2) unreachable;
        \\    p.* += 7;
        \\}
        \\fn third(p: *u16) !void {
        \\    inline for (0..450) |i| if (comptime sq(i + 2000) > 2) unreachable;
        \\    p.* += 7;
        \\}
        \\fn walk(p: *u16, n: u8) anyerror!void {
        \\    if (n != 0) try walk(p, n - 1);
        \\    if (p.* == 42) return;
        \\    try first(p);
        \\    try second(p);
        \\    try third(p);
        \\}
        \\export fn start() u8 {
        \\    var n: u16 = 42;
        \\    walk(&n, 1) catch return 1;
        \\    return @intCast(n);
        \\}
    , "start", 42);
}

test "an error branch captures the address of a call result" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const C = struct { name: ?[]const u8 = null, n: u32 = 0 };
        \\fn parse(n: u32) error{ Bad, Worse }!C {
        \\    if (n == 0) return error.Bad;
        \\    if (n == 1) return error.Worse;
        \\    return .{ .name = "abc", .n = n };
        \\}
        \\fn use(c: *const C) error{Oom}!u32 {
        \\    if (c.n == 9) return error.Oom;
        \\    return c.n + @as(u32, @intCast(c.name.?.len));
        \\}
        \\fn run(n: u32) error{Oom}!u32 {
        \\    var t: u32 = 1;
        \\    if (parse(n)) |*c| {
        \\        t += try use(c);
        \\        if (t > 100) t = 0;
        \\    } else |err| {
        \\        t += if (err == error.Bad) 4 else 6;
        \\    }
        \\    return t;
        \\}
        \\export fn start() u8 {
        \\    if (run(9)) |_| return 1 else |_| {}
        \\    const a = (run(0) catch return 2) + (run(1) catch return 3);
        \\    return @intCast(a + (run(26) catch return 4));
        \\}
    , "start", 42);
}

test "a label tail keeps defers registered outside its block" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var log: u32 = 0;
        \\fn put(digit: u32) void {
        \\    log = log * 10 + digit;
        \\}
        \\fn parse(n: u8) error{ Bad, Stop }!u8 {
        \\    if (n == 0) return error.Bad;
        \\    if (n == 9) return error.Stop;
        \\    return n * 2;
        \\}
        \\fn run(path: ?u8, late: bool) !u8 {
        \\    var r: u8 = 1;
        \\    defer put(1);
        \\    errdefer put(2);
        \\    if (path) |n| found: {
        \\        const v = parse(n) catch |err| {
        \\            put(if (err == error.Bad) 3 else 4);
        \\            break :found;
        \\        };
        \\        put(5);
        \\        if (late) return error.Late;
        \\        r = v;
        \\    }
        \\    put(6);
        \\    return r + 10;
        \\}
        \\export fn start() u8 {
        \\    const skipped = run(9, false) catch return 1;
        \\    if (skipped != 11 or log != 461) return 2;
        \\    log = 0;
        \\    if (run(5, true)) |_| return 3 else |_| {}
        \\    if (log != 521) return 4;
        \\    log = 0;
        \\    const found = run(16, false) catch return 5;
        \\    if (log != 561) return 6;
        \\    return found;
        \\}
    , "start", 42);
}

test "a reflected field finds a slice of sibling unions" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Action = struct {
        \\    pub const Context = struct { n: u32 = 0, only: ?[]const Kind = null };
        \\    pub const Kind = union(enum) {
        \\        empty,
        \\        quickfix,
        \\        custom_value: []const u8,
        \\        pub fn len(k: Kind) usize {
        \\            return if (k == .custom_value) k.custom_value.len else 1;
        \\        }
        \\    };
        \\};
        \\fn describe(comptime T: type) u8 {
        \\    var n: u8 = 0;
        \\    inline for (@typeInfo(T).@"struct".field_types) |F| {
        \\        n += switch (@typeInfo(F)) {
        \\            .optional => |o| switch (@typeInfo(o.child)) {
        \\                .pointer => |p| if (p.size == .slice and p.child == Action.Kind) 40 else 0,
        \\                else => 0,
        \\            },
        \\            .int => 2,
        \\            else => 0,
        \\        };
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    return describe(Action.Context);
        \\}
    , "start", 42);
}

test "fallible generics share nested file record specializations" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const L0 = struct { a: u32 = 1 };
        \\const L1 = struct { a: []const L0, b: []const L0, c: []const L0, d: []const L0 };
        \\const L2 = struct { a: []const L1, b: []const L1, c: []const L1, d: []const L1 };
        \\const L3 = struct { a: []const L2, b: []const L2, c: []const L2, d: []const L2 };
        \\const L4 = struct { a: []const L3, b: []const L3, c: []const L3, d: []const L3 };
        \\const L5 = struct { a: []const L4, b: []const L4, c: []const L4, d: []const L4 };
        \\const L6 = struct { a: []const L5, b: []const L5, c: []const L5, d: []const L5 };
        \\const L7 = struct { a: []const L6, b: []const L6, c: []const L6, d: []const L6 };
        \\const L8 = struct { a: []const L7, b: []const L7, c: []const L7, d: []const L7 };
        \\fn fill(comptime T: type, n: *u32) error{Bad}!T {
        \\    if (n.* == 0) return error.Bad;
        \\    n.* -= 1;
        \\    var r: T = undefined;
        \\    inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |name, F| {
        \\        if (F == u32) {
        \\            @field(r, name) = n.*;
        \\        } else {
        \\            if (n.* > 40) _ = try fill(@typeInfo(F).pointer.child, n);
        \\            @field(r, name) = &.{};
        \\        }
        \\    }
        \\    return r;
        \\}
        \\export fn start() u8 {
        \\    var none: u32 = 0;
        \\    if (fill(L8, &none)) |_| return 1 else |_| {}
        \\    var n: u32 = 42;
        \\    const v = fill(L8, &n) catch return 2;
        \\    return @intCast(n + v.a.len + 2);
        \\}
    , "start", 42);
}

test "a queued error probe charges each function alone" {
    var s = Session.init(gpa);
    defer s.deinit();
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    const w = &out.writer;
    // Emission inlines direct callees, so only the probe from walk sees all
    // 24 helpers. Together they pass both the expansion and graph limits.
    try w.writeAll("inline fn bump(p: *u16, comptime n: u32) void { if (n == 9999) p.* += 1; }\n");
    for (0..24) |i| try w.print(
        \\fn help{d}(p: *u16) !void {{
        \\    inline for (0..450) |i| {{
        \\        bump(p, i);
        \\        if (comptime i > 9999) unreachable;
        \\    }}
        \\    if (p.* == 600) return error.Bad;
        \\}}
        \\
    , .{i});
    for (0..3) |m| {
        try w.print("fn group{d}(p: *u16) !void {{\n", .{m});
        for (0..8) |i| try w.print("    try help{d}(p);\n", .{m * 8 + i});
        try w.writeAll("}\n");
    }
    try w.writeAll(
        \\fn walk(p: *u16, n: u8) anyerror!void {
        \\    if (n != 0) try walk(p, n - 1);
        \\    try group0(p);
        \\    try group1(p);
        \\    try group2(p);
        \\}
        \\export fn start() u8 { var n: u16 = 42; walk(&n, 1) catch return 1; return 0; }
        \\
    );
    const wide = try gpa.printSentinel("{s}", .{out.written()}, 0);
    defer gpa.free(wide);
    gpa.free(try s.compile(wide, "start"));

    // One function over the limit still fails, even below a raised quota.
    try testing.expectError(error.BudgetExceeded, s.compile(
        \\fn large(p: *u16) !void {
        \\    inline for (0..600) |i| {
        \\        if (comptime i > 9999) unreachable;
        \\        if (comptime i > 9998) unreachable;
        \\    }
        \\    if (p.* == 600) return error.Bad;
        \\}
        \\fn group(p: *u16) !void { try large(p); }
        \\fn walk(p: *u16, n: u8) anyerror!void {
        \\    @setEvalBranchQuota(4000);
        \\    if (n != 0) try walk(p, n - 1);
        \\    try group(p);
        \\}
        \\export fn start() u8 { var n: u16 = 42; walk(&n, 1) catch return 1; return 0; }
    , "start"));
}

test "a queued specialization keeps its caller's branch quota" {
    var s = Session.init(gpa);
    defer s.deinit();
    gpa.free(try s.compile(
        \\fn help(comptime k: u32, p: *u16) anyerror!void {
        \\    inline for (0..1500) |i| if (comptime i + k > 9999) unreachable;
        \\    p.* += 21;
        \\    if (p.* > 60000) try walk(p, 0);
        \\}
        \\fn walk(p: *u16, n: u8) anyerror!void {
        \\    @setEvalBranchQuota(4000);
        \\    if (n != 0) try walk(p, n - 1);
        \\    try help(1, p);
        \\}
        \\export fn start() u8 {
        \\    var n: u16 = 0;
        \\    walk(&n, 1) catch return 1;
        \\    return @intCast(n);
        \\}
    , "start"));
}

test "a factory field reflects a slice of captured slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn L(comptime V: type) type { return struct { vals: []const V, n: u32 }; }
        \\fn count(v: anytype) u32 {
        \\    var n: u32 = 0;
        \\    inline for (@typeInfo(@TypeOf(v.*)).@"struct".field_types) |F| {
        \\        if (F == []const []const u8) n += 40;
        \\        if (F == u32) n += 2;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    const words = [_][]const u8{ "a", "bc" };
        \\    var l: L([]const u8) = .{ .vals = &words, .n = 1 };
        \\    return @intCast(count(&l));
        \\}
    , "start", 42);
}

test "a pointer cast fills an opaque pointer field" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Op = opaque {};
        \\const O = struct { c: *Op, n: u8 };
        \\fn go(p: *anyopaque) u8 {
        \\    const o: O = .{ .c = @ptrCast(@alignCast(p)), .n = 2 };
        \\    const q: *u8 = @ptrCast(o.c);
        \\    return q.* + o.n;
        \\}
        \\export fn start() u8 { var x: u8 = 40; return go(&x); }
    , "start", 42);
}

test "a generated struct defaults an optional record slice to null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const std = @import("std");
        \\const Module = struct { name: []const u8, path: []const u8 };
        \\const Config = struct { modules: []const Module = &.{}, snippets: bool = true };
        \\const Unresolved = blk: {
        \\    const info = @typeInfo(Config).@"struct";
        \\    var types = info.field_types[0..].*;
        \\    var attrs: [types.len]std.lang.Type.Struct.FieldAttributes = undefined;
        \\    for (&types, &attrs) |*ty, *attr| {
        \\        ty.* = ?ty.*;
        \\        attr.* = .{ .default_value_ptr = &@as(ty.*, null) };
        \\    }
        \\    break :blk @Struct(.auto, null, info.field_names, &types, &attrs);
        \\};
        \\export fn start() u8 {
        \\    const p: Unresolved = .{};
        \\    return if (p.snippets == null and p.modules == null) 42 else 1;
        \\}
        },
        .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\");" },
        .{ .path = "std:lang.zig", .bytes =
        \\pub const Type = union(enum) {
        \\    pub const Struct = struct { pub const FieldAttributes = struct { @"comptime": bool = false, @"align": ?u29 = null, default_value_ptr: ?*const anyopaque = null }; };
        \\};
        },
    }, "start", 42);
}

test "nested call arguments compile on an ordinary 8 MiB stack" {
    // One source nesting level lowers through many Sema functions. A frame that
    // holds the temporaries of cases it does not run multiplies by the nesting.
    const Compile = struct {
        fn run(result: *anyerror!void) void {
            result.* = check();
        }

        fn check() !void {
            var s = Session.init(gpa);
            defer s.deinit();
            comptime var nested: []const u8 = "x";
            inline for (0..9) |_| nested = "(fall(" ++ nested ++ ") catch 5)";
            try tests.checkSource(&s, "fn fall(a: u8) error{Bad}!u8 { if (a == 77) return error.Bad; return a; }" ++
                "fn run(x: u8) u8 { return " ++ nested ++ "; } export fn start() u8 { return run(42) + run(77) - 5; }", "start", 42);
        }
    };
    var result: anyerror!void = {};
    const thread = try std.Thread.spawn(.{ .stack_size = 8 << 20 }, Compile.run, .{&result});
    thread.join();
    try result;
}
