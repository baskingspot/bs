const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;
const testing = std.testing;

const mapLeaf = @import("numeric_tests.zig").mapLeaf;
const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "a returning initializer runs the selected stores and defers without binding a value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(take: bool, p: *u8) u8 {
        \\    defer p.* += 1;
        \\    var a = if (take) {
        \\        p.* += 2;
        \\        return 7;
        \\    } else true;
        \\    _ = &a;
        \\    return if (a) 11 else 1;
        \\}
        \\fn fixed(p: *u8) u8 {
        \\    defer p.* += 1;
        \\    var a = if (2 < 1) false else {
        \\        p.* += 4;
        \\        return 13;
        \\    };
        \\    _ = &a;
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    var x: u8 = 0;
        \\    const a = run(true, &x);
        \\    const b = run(false, &x);
        \\    const c = fixed(&x);
        \\    return a + b + c + x;
        \\}
    , "start", 40);
}

test "catch break leaves a selected branch and runs the label's defer once" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(fail: bool) error{Failed}!void {
        \\    if (fail) return error.Failed;
        \\}
        \\fn run(n: u8) u8 {
        \\    var x: u8 = 1;
        \\    done: {
        \\        defer x += 1;
        \\        if (true) { check(n == 1) catch break :done; }
        \\        x += 10;
        \\        check(n == 2) catch break :done;
        \\        x += 20;
        \\    }
        \\    return x;
        \\}
        \\export fn start() u8 { return run(1) * 4 + run(2) * 2 + run(3); }
    , "start", 64);
}

test "nested catch breaks carry payload writes and skip both tails after cleanup" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(fail: bool) error{Failed}!void {
        \\    if (fail) return error.Failed;
        \\}
        \\fn run(input: ?u8) u8 {
        \\    var x: u8 = 1;
        \\    done: {
        \\        defer x += 1;
        \\        if (input) |n| if (n > 0) {
        \\            defer x *= 2;
        \\            x += n;
        \\            check(n == 1) catch break :done;
        \\            x += 4;
        \\            check(n == 2) catch break :done;
        \\            x += 8;
        \\        };
        \\        x += 16;
        \\    }
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    if (run(null) != 18 or run(0) != 18) return 1;
        \\    if (run(1) != 5 or run(2) != 15) return 2;
        \\    return run(3);
        \\}
    , "start", 49);
}

test "optional imported record pointer keeps the selected local address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const api = @import("api.zig");
        \\fn pick(n: ?u32) u32 {
        \\    var buf: api.Item = undefined;
        \\    const ptr: ?*api.Item = if (n) |v| fill: {
        \\        buf = .{ .n = v };
        \\        break :fill &buf;
        \\    } else null;
        \\    if (ptr == null) return 7;
        \\    if (@intFromPtr(ptr) != @intFromPtr(&buf)) return 0;
        \\    return buf.n;
        \\}
        \\export fn start() u32 { return pick(35) + pick(null); }
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = "pub const Item = extern struct { n: u32 }; pub const Other = extern struct { n: u32 };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes =
        \\const api = @import("api.zig");
        \\fn pick(flag: bool) ?*api.Item {
        \\    var buf: api.Item = undefined;
        \\    const ptr: ?*api.Item = if (flag) null else &buf;
        \\    return ptr;
        \\}
        \\export fn start() u8 { return @intFromBool(pick(false) == null); }
    ;
    try testing.expectError(error.UnsupportedBody, s.beginFiles(&files, "start"));
    files[0].bytes =
        \\const api = @import("api.zig");
        \\fn pick(flag: bool) bool {
        \\    var buf: api.Other = undefined;
        \\    const ptr: ?*api.Item = if (flag) &buf else null;
        \\    return ptr == null;
        \\}
        \\export fn start() u8 { return @intFromBool(pick(true)); }
    ;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "both arms break to the same label and evaluate their locals once" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var calls: u8 = 0;
        \\fn mark(n: u8) u8 {
        \\    calls += 1;
        \\    return n + 2;
        \\}
        \\fn pick(first: bool, input: u8) u8 {
        \\    const x = blk: {
        \\        if (first) {
        \\            break :blk switch (input) { 0, 1 => @as(u8, 3), else => 4 };
        \\        } else {
        \\            const n = mark(input);
        \\            break :blk n + n;
        \\        }
        \\    };
        \\    return x;
        \\}
        \\export fn start() u8 {
        \\    const a = pick(true, 1);
        \\    const b = pick(false, 17);
        \\    return a + b + calls;
        \\}
    , "start", 42);
}

test "a labeled arm assigns the array before yielding its address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(skip: bool, n: u8) u8 {
        \\    var buf: [2]u8 = .{ 3, 4 };
        \\    const data = if (skip) &buf else fill: {
        \\        buf = .{ n, 9 };
        \\        break :fill &buf;
        \\    };
        \\    return data[0] + data[1];
        \\}
        \\export fn start() u8 { return pick(true, 7) + pick(false, 26); }
    , "start", 42);
}

test "null preserves an array pointer's bound, constness and storage origin" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn pick(skip: bool, n: u8) u8 {
        \\    var buf: [2]u8 = undefined;
        \\    var maybe = if (skip) null else fill: {
        \\        buf = .{ n, 9 };
        \\        break :fill &buf;
        \\    };
        \\    const data = maybe orelse return 3;
        \\    maybe = null;
        \\    if (maybe != null) return 4;
        \\    data[1] += data[0];
        \\    return buf[1];
        \\}
        \\fn read(take: bool, buf: *const [2]u8) u8 {
        \\    const maybe = if (take) buf else null;
        \\    if (@TypeOf(maybe) != @TypeOf(null, buf)) return 6;
        \\    const data = maybe orelse return 1;
        \\    if (@TypeOf(data) != *const [2]u8) return 8;
        \\    return data[1];
        \\}
        \\export fn start() u8 {
        \\    const buf = [2]u8{ 4, 7 };
        \\    return pick(true, 5) + pick(false, 22) + read(true, &buf) + read(false, &buf);
        \\}
    , "start", 42);
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn write(take: bool, buf: *const [2]u8) u8 {
        \\    const maybe = if (take) buf else null;
        \\    const data = maybe orelse return 0;
        \\    data[0] = 7;
        \\    return data[0];
        \\}
        \\export fn start() u8 { const buf = [2]u8{ 1, 2 }; return write(true, &buf); }
    , "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn escape(take: bool, fallback: *[2]u8) *[2]u8 {
        \\    var buf = [2]u8{ 1, 2 };
        \\    const maybe = if (take) &buf else null;
        \\    const data = maybe orelse return fallback;
        \\    return data;
        \\}
        \\export fn start() u8 { var buf: [2]u8 = undefined; return escape(true, &buf)[0]; }
    , "start"));
}

test "a labeled break initializes a returned aggregate field after its effects" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { x: u32, y: u32 };
        \\const Output = struct { pair: Pair };
        \\var calls: u32 = 0;
        \\fn make(n: u32) error{Stopped}!Output {
        \\    return .{ .pair = pair: {
        \\        if (n == 0) return error.Stopped;
        \\        calls += 1;
        \\        break :pair .{ .x = n, .y = calls };
        \\    } };
        \\}
        \\export fn start() u32 {
        \\    const out = make(41) catch return 1;
        \\    _ = make(0) catch return out.pair.x + out.pair.y * calls;
        \\    return 2;
        \\}
    , "start", 42);
}

test "branch hints leave short circuit and fallback effects on the selected edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var trace: u8 = 0;
        \\fn mark(n: u8) u8 {
        \\    @branchHint(.none);
        \\    trace = trace * 10 + n;
        \\    return n;
        \\}
        \\fn run(t: bool, x: ?u32) u32 {
        \\    switch (t) {
        \\        true => { @branchHint(.unlikely); _ = mark(1); },
        \\        false => { @branchHint(.likely); _ = mark(9); },
        \\    }
        \\    if (t or b: { @branchHint(.unlikely); break :b mark(8) == 8; }) {
        \\        if (t and b: { @branchHint(.unpredictable); break :b mark(2) == 2; }) {
        \\            const val = x orelse v: { @branchHint(.cold); break :v mark(3); };
        \\            return val;
        \\        }
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u32 { return run(true, null) + trace; }
    , "start", 126);
}

test "hinted catch reads the assigned payload or evaluates the fallback" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn choose(ok: bool) u32 {
        \\    var x: error{Bad}!u32 = undefined;
        \\    if (ok) { x = 123; } else { x = error.Bad; }
        \\    const val = x catch v: { @branchHint(.cold); break :v 456; };
        \\    return val;
        \\}
        \\export fn start() u32 { return choose(true) * 2 + choose(false); }
    , "start", 702);
}

test "loop entry hints preserve continue and break targets" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn run(x: u8) u8 {
        \\    var n = x;
        \\    while (n > 0) {
        \\        @branchHint(.unlikely);
        \\        n -= 1;
        \\        if (n == 2) continue;
        \\        if (n <= 2) break;
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 { return run(4) + run(0); }
    , "start", 1);
    try testing.expectError(error.MissingMember, s.begin("export fn start() u8 { while (true) { @branchHint(.hot); break; } return 0; }", "start"));
}

test "a hint belongs to one branch entry and needs a BranchHint member" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    for ([_][:0]const u8{
        "export fn start() void { @branchHint(.cold); @branchHint(.likely); }",
        "export fn start() void { { @branchHint(.cold); } }",
        "export fn start() void { _ = 1; @branchHint(.cold); }",
        "export fn start() void { while (true) { _ = 1; @branchHint(.cold); break; } }",
        "export fn start() void { while (true) : ({ @branchHint(.likely); }) {} }",
        "export fn start() bool { return (b: { @branchHint(.cold); break :b false; }) or true; }",
    }) |src| try testing.expectError(error.Lowering, s.begin(src, "start"));
    try testing.expectError(error.MissingMember, s.begin("export fn start() u8 { @branchHint(.hot); return 1; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { @branchHint(true); return 1; }", "start"));
    const rhs = " or b: { @branchHint(.hot); break :b false; }) return 7; return 0; }";
    try testing.expectError(error.MissingMember, s.begin("export fn start() u8 { var t: bool = undefined; t = true; if (t" ++ rhs, "start"));
    try tests.checkSource(&s, "export fn start() u8 { if (true" ++ rhs, "start", 7);
}

test "a guarded scalar initializer exits its label, not the switch arm's loop" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn wait(n: u8, ready: bool) i32 {
        \\    var total: i32 = 1;
        \\    switch (n) {
        \\        0 => return 3,
        \\        1 => {},
        \\        else => while (true) {
        \\            const timeout: i32 = t: {
        \\                if (ready) { break :t 0; }
        \\                break :t 17;
        \\            };
        \\            total += timeout + 4;
        \\            break;
        \\        },
        \\    }
        \\    return total;
        \\}
        \\export fn start() i32 { return wait(0, false) + wait(1, true) + wait(2, true) + wait(3, false); }
    ;
    try tests.checkSource(&s, source, "start", 31);
}

test "guarded breaks join in the declared enum type on both sides of the boundary" {
    const source =
        \\export fn pick(n: u8) u16 {
        \\    const E = enum { low, high };
        \\    const tag: E = b: {
        \\        if (n < 93) { break :b .low; }
        \\        break :b .high;
        \\    };
        \\    if (tag == .low) return 11;
        \\    return 317;
        \\}
    ;
    var expected: [256]usize = @splat(317);
    @memset(expected[0..93], 11);
    try checkPick(source, &expected, 8);
}

test "local literal edits select a break before evaluating its folded switch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "ab", "ac", "zb" }, .{ 17, 29, 41 }) |bytes, expected| {
        try tests.checkSource(&s,
            \\export fn start() u8 {
            \\    const S = struct {
            \\        const text =
        ++ "\"" ++ bytes ++ "\";" ++
            \\        inline fn choose(x: anytype) @TypeOf(x) {
            \\            return switch (x) { 3 => 17, 4 => 29, else => unreachable };
            \\        }
            \\        fn read() u8 {
            \\            const n = b: {
            \\                if (text[0] == 'a' and text[1] == 'b') break :b choose(3);
            \\                if (text[0] == 'a') break :b choose(4);
            \\                return 41;
            \\            };
            \\            return n;
            \\        }
            \\    };
            \\    return S.read();
            \\}
        , "start", expected);
    }
}

test "grouping a labeled initializer preserves its write and break value" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var x: u8 = 7;
        \\    const y = ((val: {
        \\        x += 5;
        \\        break :val x + 1;
        \\    }));
        \\    return x + y;
        \\}
    , "start", 25);
}

test "a labeled arm stores before its break and only on the selected edge" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Pair = struct { x: u8, y: u8 };
        \\fn pick(left: bool) u8 {
        \\    var pair = Pair{ .x = 1, .y = 2 };
        \\    const value = if (left) blk: {
        \\        pair.x = 7;
        \\        break :blk pair.x;
        \\    } else blk: {
        \\        pair.y = 13;
        \\        break :blk pair.y;
        \\    };
        \\    return value + pair.x + pair.y;
        \\}
        \\export fn start() u8 {
        \\    return pick(true) + pick(false);
        \\}
    , "start", 43);
}

test "mutable booleans infer the same type as explicit bool" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn flip(input: bool) bool {
        \\    var b = false;
        \\    b = b != input;
        \\    var result: bool = b;
        \\    result = !result;
        \\    return result;
        \\}
        \\export fn main() u8 {
        \\    var flag = flip(false);
        \\    flag = flag and !flip(true);
        \\    return if (flag) 42 else 0;
        \\}
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "comptime blocks infer and update mutable booleans" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\comptime {
        \\    var b = true;
        \\    b = !b;
        \\    var other: bool = false;
        \\    other = !b;
        \\    if (!other) @compileError("wrong boolean");
        \\}
        \\export fn main() u8 { return 0; }
    , "main");
    defer testing.allocator.free(image);
}

test "first assignment uses the destination type without reading the destination" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn pick(n: u16) u8 {
        \\    var f: bool = undefined;
        \\    f = false;
        \\    var lhs: u8 = undefined;
        \\    lhs = 1;
        \\    var x: u8 = undefined;
        \\    { f = if (n < 256) true else false; }
        \\    x = if (f) @intCast(n) else 7;
        \\    x += lhs;
        \\    return x;
        \\}
    ;
    const image = try s.compile(source ++ "export fn main() u8 { return pick(34) + pick(300); }", "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 43 });
    const overflow = try s.compile(source ++ "export fn main() u8 { return pick(255); }", "main");
    defer testing.allocator.free(overflow);
    if (tests.native) try tests.execute(overflow, .{ .signal = .ILL });
    const narrow = try s.compile("fn f(n: u16) u8 { var x: u8 = undefined; x = @intCast(n); return x; } export fn main() u8 { return f(256); }", "main");
    defer testing.allocator.free(narrow);
    if (tests.native) try tests.execute(narrow, .{ .signal = .ILL });
}

test "each branch reads only its incoming value" {
    // Run each concrete path independently. A read on either path before
    // the first write rules out compiling the whole function.
    const Action = enum {
        small,
        large,
        update,
        copy,

        const Self = @This();

        fn run(action: Self, input: ?u8) ?u8 {
            return switch (action) {
                .small => 3,
                .large => 11,
                .update => (input orelse return null) + 2,
                .copy => input,
            };
        }
    };
    const statements = std.EnumArray(Action, []const u8).init(.{
        .small = "x = 3;",
        .large = "x = 11;",
        .update = "x += 2;",
        .copy = "x = x;",
    });
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    for ([_]?u8{ null, 6 }) |input| {
        for (std.enums.values(Action)) |left| for (std.enums.values(Action)) |right| {
            var buf: [512]u8 = undefined;
            const source = try std.mem.printSentinel(&buf,
                \\export fn pick(b: bool) u8 {{
                \\    var x: u8 = undefined; {s}
                \\    if (b) {{ {s} }} else {{ {s} }}
                \\    return x;
                \\}}
            , .{ if (input == null) "" else "x = 6;", statements.get(left), statements.get(right) }, 0);
            errdefer print("{s}\n", .{source});
            const yes = left.run(input);
            const no = right.run(input);
            _ = try s.request("root.zig", null);
            if (yes == null or no == null) {
                try testing.expectError(error.Uninitialized, s.supply(source));
                continue;
            }
            try testing.expectEqual(null, try s.supply(source));
            defer s.cancel();
            var worker = std.heap.ArenaAllocator.init(testing.allocator);
            defer worker.deinit();
            const job = (try s.next(worker.allocator())).?;
            const scratch = try worker.allocator().alloc(u64, job.input.values.len);
            try testing.expectEqual(yes.?, try job.input.execute(&.{1}, &.{}, scratch, 3));
            try testing.expectEqual(no.?, try job.input.execute(&.{0}, &.{}, scratch, 3));
        };
    }
}

test "fallthrough arms read earlier writes and join only outer variables" {
    const source =
        \\export fn pick(n: u8) u16 {
        \\    var a: u8 = n;
        \\    var b: u16 = 300;
        \\    if (n != 0) {
        \\        a +%= 3;
        \\        b += a;
        \\        a *%= 7;
        \\    }
        \\    if (n < 128) {
        \\        const saved = a;
        \\        a ^= 9;
        \\        b += saved;
        \\    } else {
        \\        var saved = b;
        \\        saved += a;
        \\        b = saved;
        \\    }
        \\    return b * 10 + a;
        \\}
    ;
    var expected: [256]usize = undefined;
    for (&expected, 0..) |*value, i| {
        const added = if (i == 0) 0 else (i + 3) % 256;
        const scaled = (added * 7) % 256;
        value.* = (300 + added + scaled) * 10 + (if (i < 128) scaled ^ 9 else scaled);
    }
    try checkPick(source, &expected, 5);
}

test "fallthrough loops start from the split and join their final outer values" {
    const source =
        \\export fn pick(n: u8) u16 {
        \\    var a: u8 = n;
        \\    var b: u16 = 300;
        \\    if (n < 128) {
        \\        var i: u8 = 0;
        \\        while (i < n) : (i += 1) {
        \\            a += 1;
        \\            b += a;
        \\        }
        \\        b += i;
        \\    } else for (128..n) |_| {
        \\        b += a;
        \\        a -= 1;
        \\    }
        \\    return b + a;
        \\}
    ;
    var expected: [256]usize = undefined;
    for (&expected, 0..) |*value, n| {
        // Sum n+1 through 2n, plus i and a, or sum 128 through n.
        value.* = 300 + if (n < 128) n * (3 * n + 1) / 2 + 3 * n else (n - 127) * (n + 128) / 2;
    }
    try checkPick(source, &expected, 260);
}

fn checkPick(source: [:0]const u8, expected: *const [256]usize, fuel: usize) !void {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(source));
    defer s.cancel();
    var worker = std.heap.ArenaAllocator.init(testing.allocator);
    defer worker.deinit();
    const job = (try s.next(worker.allocator())).?;
    const scratch = try worker.allocator().alloc(u64, job.input.values.len);
    const replay = try job.input.prepareReplay();
    const page = if (tests.native) try mapLeaf(job) else null;
    defer if (tests.native) std.posix.munmap(page);
    for (expected, 0..) |value, n| {
        try testing.expectEqual(value, try replay.execute(&.{n}, &.{}, scratch, fuel));
        if (tests.native) {
            const pick: *const fn (u8) callconv(.c) u16 = @ptrCast(page.ptr);
            try testing.expectEqual(value, pick(@intCast(n)));
        }
    }
}

test "moving a multi-value join does not reorder the generated transfers" {
    const source =
        \\fn sum(n: u8) u32 {
        \\    var a = n;
        \\    var b: u16 = 11;
        \\    var c: u32 = 1000;
        \\    if (n != 0) {
        \\        a += 1;
        \\        b += a;
        \\        c += b;
        \\    }
        \\    return c + b + a;
        \\}
        \\export fn answer() u32 { return sum(1); }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, source, "answer", 1028);
    try tests.checkSource(&s, "const unused = 123;\n" ++ source, "answer", 1028);
    try testing.expectEqual(2, s.committed.?.reused);
}

test "a branch can initialize loop scratch and run an inner loop before breaking" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var scratch: u8 = undefined;
        \\    var n: u8 = 0;
        \\    var sum: u8 = 0;
        \\    while (true) {
        \\        n += 1;
        \\        if (n > 1) {
        \\            scratch = n;
        \\            while (scratch < 5) : (scratch += 1) sum += scratch;
        \\            if (n == 3) {
        \\                while (sum < 40) sum += 2;
        \\                break;
        \\            }
        \\        } else {
        \\            sum += 2;
        \\        }
        \\    }
        \\    return sum + n;
        \\}
    , "main", 43);
}

test "a skipped store or zero-trip loop cannot define a local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const start = "export fn main() u8 { var x: u8 = undefined; ";
    try testing.expectError(error.Uninitialized, s.compile(start ++ "if (false) x = 3; return x; }", "main"));
    try testing.expectError(error.Uninitialized, s.compile(start ++ "const y = x; x = 1; return y; }", "main"));
    try testing.expectError(error.Uninitialized, s.compile(start ++ "var i: u8 = 0; while (i < 1) : (i += 1) { x = i; } return x; }", "main"));
    try testing.expectError(error.UnsupportedBody, s.compile("fn f(b: bool) u8 { var x: u8 = undefined; if (b) x = 1; return x; } export fn main() u8 { return f(true); }", "main"));
    try testing.expectError(error.Uninitialized, s.compile("export fn main() u8 { var b: bool = undefined; b = !b; return if (b) 1 else 0; }", "main"));
}

test "indexed for carries only conditional updates through skipped iterations" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn sum(xs: []const u8) usize {
        \\    var total: usize = 0;
        \\    for (xs, 0..) |x, i| {
        \\        if (x != 0) total += i + 1;
        \\    }
        \\    return total;
        \\}
        \\export fn main() u8 {
        \\    const a = [_]u8{ 0, 7, 0, 2, 0 };
        \\    return @intCast(sum(&a));
        \\}
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 6 });
}

test "while joins feed subsequent assignments and return guards without evaluating skipped divisions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn score(n: u8) u8 {
        \\    var total: u8 = 1;
        \\    if (n > 0) total = 5;
        \\    var i: u8 = 0;
        \\    while (i < n) : (i += 1) {
        \\        if (i != 0) total += 12 / i;
        \\        if (total == 17) { total = 20; }
        \\        if (i == 2) return total;
        \\    }
        \\    return total;
        \\}
        \\export fn main() u8 { return score(0) + score(2) + score(5); }
    , "main");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 47 });
}

test "a conditional record address writes the selected original while a value keeps its snapshot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const R = struct { n: u8 };
        \\fn pick(flag: bool) u8 {
        \\    var a = R{ .n = 5 };
        \\    var b = R{ .n = 12 };
        \\    const copy = if (flag) a else b;
        \\    const ptr = if (flag) &a else &b;
        \\    a.n = 22;
        \\    b.n = 44;
        \\    ptr.n += copy.n;
        \\    return a.n * 2 + b.n;
        \\}
        \\export fn start() u8 {
        \\    if (pick(true) != 98) return 1;
        \\    return pick(false);
        \\}
    , "start", 100);
}
