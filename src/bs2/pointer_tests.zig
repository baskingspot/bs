const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

const ir = @import("ir");
const memory = @import("memory");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "constCast preserves the slice before result coercion and aliases the original storage" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head =
        \\fn edit(xs: [:0]const u16) usize {
        \\    const same = @constCast(xs);
        \\    if (@TypeOf(same) != [:0]u16) return 99;
        \\    const plain: []u16 = @constCast(xs);
    ;
    const tail =
        \\    return same.len + same[same.len];
        \\}
        \\export fn main() usize {
        \\    var a = [2:0]u16{ 1, 2 };
        \\    const n = edit(&a);
        \\    return n + a[1];
        \\}
    ;
    try tests.checkSource(&s, head ++ "plain[1] = 40;" ++ tail, "main", 42);
    try tests.checkSource(&s, head ++ "plain[1] = 51;" ++ tail, "main", 53);
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "xs[1] = plain[0];" ++ tail, "main"));
    try tests.checkSource(&s,
        \\export fn main() usize {
        \\    const a = [_]u32{1};
        \\    const words: []const u32 = &a;
        \\    const bytes: []align(4) const u8 = @ptrCast(words);
        \\    const view = @constCast(bytes);
        \\    if (@TypeOf(view) != []align(4) u8) return 99;
        \\    return view.len;
        \\}
    , "main", 4);
}

test "constCast cannot strengthen a slice, mutate its source type or extend its lifetime" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head = "fn f(x: []const u8) usize { const y: ";
    const tail = "; return y.len; } export fn main() usize { return f(\"x\"); }";
    try tests.checkSource(&s, head ++ "[]u8 = @constCast(x)" ++ tail, "main", 1);
    inline for (.{ "[]align(4) u8 = @constCast(x)", "[:0]u8 = @constCast(x)", "[]u16 = @constCast(x)", "[]u8 = x", "[]u8 = @as([]const u8, @constCast(x))" }) |init| {
        try testing.expectError(error.TypeMismatch, s.begin(head ++ init ++ tail, "main"));
    }
    try testing.expectError(error.UnsupportedExpression, s.begin(head ++ "[]u8 = @volatileCast(x)" ++ tail, "main"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn escape() []u8 {
        \\    var a = [_]u8{42};
        \\    const x: []const u8 = &a;
        \\    return @constCast(x);
        \\}
        \\export fn main() u8 { return escape()[0]; }
    , "main"));
}

test "constant record addresses survive returns, another call and snapshot replacement" {
    const root =
        \\const File = @import("file.zig");
        \\export fn start() usize {
        \\    const first = File.init();
        \\    const second = File.other();
        \\    return first.v.n * 10 + second.v.n;
        \\}
    ;
    const header = "const Self = @This(); const V = struct { n: usize }; v: *const V, ";
    const other = "pub fn other() Self { return .{ .v = &.{ .n = 3 } }; }";
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "file.zig", .bytes = header ++ "pub fn init() Self { return .{ .v = &.{ .n = 1 } }; }" ++ other },
    };
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkFiles(&s, &files, "start", 13);
    files[1].bytes = header ++ "pub fn init() Self { return .{ .v = &.{ .n = 7 } }; }" ++ other;
    try tests.checkFiles(&s, &files, "start", 73);
    try testing.expectEqual(2, s.committed.?.reused);
    try tests.checkFiles(&s, &files, "start", 73);
    try testing.expectEqual(3, s.committed.?.reused);
    files[1].bytes = "const Self = @This(); const V = struct { pad: usize, n: usize }; v: *const V, " ++
        "pub fn init() Self { return .{ .v = &.{ .n = 7, .pad = 81 } }; }" ++
        "pub fn other() Self { return .{ .v = &.{ .pad = 42, .n = 3 } }; }";
    try tests.checkFiles(&s, &files, "start", 73);
}

test "a projected constant pointer can be returned again but not written or replaced by a stack borrow" {
    const header =
        \\const R = struct { v: *const V };
        \\const V = struct { n: usize };
        \\fn make() R { return .{ .v = &V{ .n = 3 } }; }
        \\fn relay() R { const r = make(); return .{ .v = r.v }; }
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, header ++
        \\export fn start() usize {
        \\    const p = relay().v;
        \\    const copy = p.*;
        \\    return copy.n + relay().v.*.n;
        \\}
    , "start", 6);
    try testing.expectError(error.TypeMismatch, s.compile(header ++
        \\export fn start() usize { const p = relay().v; p.n = 5; return p.n; }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.compile(header ++
        \\fn escape() R { var x = V{ .n = 0 }; x.n = 9; return .{ .v = &x }; }
        \\export fn start() usize { return escape().v.n; }
    , "start"));
}

test "integer slice byte casts alias the selected words without changing their extent" {
    const source =
        \\fn bytes(xs: []u16) []align(2) u8 { return @ptrCast(xs); }
        \\fn edit(xs: []u16, ys: []const u16) usize {
        \\    const dst: []u8 = @ptrCast(xs);
        \\    const src: []const u8 = @ptrCast(ys);
        \\    const p: [*]u8 = @ptrCast(xs);
        \\    const q: [*]const u8 = @ptrCast(ys);
        \\    const view = bytes(xs);
        \\    if (dst.len != src.len or view.len != src.len) return 99;
        \\    if (dst.len == 0) return 0;
        \\    p[0] = 42;
        \\    dst[dst.len - 1] = 85;
        \\    if (src[0] != 42 or q[src.len - 1] != 85) return 98;
        \\    xs[0] = 0x1234;
        \\    return view.len + view[1];
        \\}
        \\export fn probe(n: usize) usize {
        \\    var a = [_]u16{ 0xabcd, 0x1122, 0x3344, 0x5566 };
        \\    return edit(a[1..n], a[1..n]);
        \\}
        \\export fn main() usize { return probe(3); }
    ;
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    try s.begin(source, "main");
    var frames: [4]ir.Frame = undefined;
    var scratch: [256]u64 = undefined;
    var cells: [32]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const graph = try tests.prepareGraph(&s, "probe", &mem);
    for ([_]usize{ 0, 20, 22, 24 }, 1..) |expected, n| {
        mem.reset();
        try testing.expectEqual(expected, try graph.execute(&.{n}, &frames, &scratch, .{ .blocks = 32 }, &mem));
        var raw = [_]u8{ 0xcd, 0xab, 0x22, 0x11, 0x44, 0x33, 0x66, 0x55 };
        if (n > 1) raw[2..4].* = .{ 0x34, 0x12 };
        if (n > 2) raw[n * 2 - 1] = 85;
        for (raw, cells[0..8]) |want, cell| try testing.expectEqual(want, cell.value.?);
    }
    try s.generate();
    const image = try s.finish();
    defer heap.allocator().free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 22 });
}

test "aligned slice result edits update callers without extending a borrow" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head = "fn bytes(xs: []const u16) []align(";
    const tail = ") const u8 { return @ptrCast(xs); } ";
    const main =
        \\export fn main() usize {
        \\    const a = [_]u16{0x3412};
        \\    const b = bytes(&a);
        \\    return @typeInfo(@TypeOf(b)).pointer.attrs.@"align".? + b[1];
        \\}
    ;
    try tests.checkSource(&s, head ++ "2" ++ tail ++ main, "main", 54);
    try tests.checkSource(&s, head ++ "1" ++ tail ++ main, "main", 53);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "4" ++ tail ++ main, "main"));
    try testing.expectError(error.OutOfRange, s.begin(head ++ "3" ++ tail ++ main, "main"));
    try testing.expectError(error.UnsupportedBody, s.begin(head ++ "2" ++ tail ++
        \\fn escape() []align(2) const u8 { const a = [_]u16{42}; return bytes(&a); }
        \\export fn main() u8 { return escape()[0]; }
    , "main"));
}

test "aligned slice coercion checks the offset and preserves aliases" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head =
        \\export fn main() u8 {
        \\    var words = [_]u32{ 0x12345678, 0xabcdef01 };
        \\    const xs: []u32 = &words;
        \\    const bytes: []align(4) u8 = @ptrCast(xs);
        \\    const b: []align(2) u8 = bytes[
    ;
    const tail =
        \\..];
        \\    const c: []align(2) const u8 = b;
        \\    if (@TypeOf(c) != []align(2) const u8 or c.len != 6) return 1;
        \\    b[2] = 42;
        \\    if (words[1] != 0xabcdef2a or c[0] != 0x34) return 2;
        \\    return c[2];
        \\}
    ;
    try tests.checkSource(&s, head ++ "2" ++ tail, "main", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "1" ++ tail, "main"));
}

test "reslicing a cast many pointer preserves the source lifetime through calls" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const view =
        \\fn view(xs: []const i32) []const u8 {
        \\    return @as([*]const u8, @ptrCast(xs))[0..xs.len * 4];
        \\}
        \\export fn main() usize {
        \\    const a = [_]i32{ 7, -2 };
        \\    const b = view(&a);
        \\    return b.len + b[4];
        \\}
    ;
    try tests.checkSource(&s, view, "main", 262);
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn wrap(p: [*]const u8, n: usize) []const u8 { return p[0..n]; }
        \\fn bad() []const u8 {
        \\    const a = [_]i32{7};
        \\    const xs: []const i32 = &a;
        \\    const p: [*]const u8 = @ptrCast(xs);
        \\    return wrap(p, 4);
        \\}
        \\export fn main() u8 { return bad()[0]; }
    , "main"));
}

test "byte casts preserve const and cannot return views into the current frame" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head = "export fn main() u8 { const a = [_]u32{42}; const xs: []const u32 = &a; const p: ";
    const tail = " = @ptrCast(xs); return p[0]; }";
    inline for (.{ "[]u8", "[*]u8" }) |ty| try testing.expectError(error.TypeMismatch, s.begin(head ++ ty ++ tail, "main"));
    inline for (.{ "[:0]const u8", "[*:0]const u8" }) |ty| try testing.expectError(error.UnsupportedExpression, s.begin(head ++ ty ++ tail, "main"));
    inline for (.{ "[]", "[*]" }) |size| {
        try testing.expectError(error.TypeMismatch, s.begin(head ++ size ++ "align(8) const u8" ++ tail, "main"));
        try testing.expectError(error.IndexOutOfBounds, s.begin(head ++ size ++ "align(4) const u8 = @ptrCast(xs); return p[4]; }", "main"));
    }
    try testing.expectError(error.IndexOutOfBounds, s.begin(head ++ "[*]const u8 = @ptrCast(xs); return p[0..5][0]; }", "main"));
    try testing.expectError(error.UnsupportedExpression, s.begin(head ++ "[]const u16" ++ tail, "main"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn bad() []const u8 {
        \\    const a = [_]u32{42};
        \\    const xs: []const u32 = &a;
        \\    return @ptrCast(xs);
        \\}
        \\export fn main() u8 { return bad()[0]; }
    , "main"));
}

test "exported many pointers carry one address and retain integer element access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn edit(p: [*]u16, n: usize, q: [*]const u16) u16 {
        \\    const dst = p[0..n];
        \\    dst[n - 1] += 9;
        \\    return q[0..n][n - 1];
        \\}
        \\export fn start() u16 {
        \\    var a = [_]u16{7, 500, 3};
        \\    return edit(&a, 2, &a);
        \\}
    , "start", 509);
}

test "many pointers forward a single full-width address between scalar arguments" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn write(fd: i32, buf: [*]const u8, count: usize) usize {
        \\    return sink(fd, @intFromPtr(buf), count);
        \\}
        \\fn sink(fd: i32, addr: usize, n: usize) usize { return addr + n + @as(u32, @bitCast(fd)); }
        \\export fn start() usize { return write(3, "hello", 5); }
    , "start");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    while (try s.next(arena.allocator())) |job| {
        if (!std.mem.eql(u8, s.state.building.units.keys()[job.ticket.index], "root.zig:write")) continue;
        const scratch = try arena.allocator().alloc(u64, job.input.values.len);
        const args = &[_]u64{ 7, (1 << 40) + 13, 23 };
        const calls = &[_]ir.Call{.{ .arguments = args, .result = 91 }};
        try testing.expectEqual(91, try job.input.execute(args, calls, scratch, 1));
        const replay = try job.input.prepareReplay();
        try testing.expectEqual(91, try replay.execute(args, calls, scratch, 1));
        return;
    }
    return error.MissingWrite;
}

test "many pointer coercion keeps the backing address and slice offset" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn address(p: [*]const u8) usize { return @intFromPtr(p); }
        \\inline fn forward(p: [*]const u8) usize { return address(p); }
        \\fn offset(p: [*]const u8, xs: []const u8, i: usize) usize {
        \\    const q: [*]const u8 = xs[i..].ptr;
        \\    return forward(q) - address(p);
        \\}
        \\export fn start() usize {
        \\    const a = [_]u8{ 8, 4, 2, 1 };
        \\    const b = "hello";
        \\    if (address(&a) != @intFromPtr(&a)) return 1;
        \\    return offset(&a, &a, 3) + 10 * offset(b, b, 2);
        \\}
    ;
    const image = try s.compile(source, "start");
    defer testing.allocator.free(image);
    try tests.checkImage(&.{.{ .path = "root.zig", .bytes = source }}, "start", 23, image);
    if (tests.native) try tests.execute(image, .{ .exited = 23 });
}

test "path pointers preserve zero termination through calls and recheck it after edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn address(p: [*:0]const u8) usize { return @intFromPtr(p); }
        \\fn forward(p: [*:0]const u8) usize { return address(p); }
    ;
    try tests.checkSource(&s, prefix ++ "export fn main() usize { const path = \"abc\"; return forward(path[1..]) - address(path); }", "main", 1);
    try tests.checkSource(&s, prefix ++ "fn path(xs: [:0]const u8) usize { return forward(xs[1..]) - address(xs.ptr); } export fn main() usize { return path(\"abc\"); }", "main", 1);
    const body = "export fn main() usize { return forward(&path) - address(&path); }";
    try tests.checkSource(&s, prefix ++ "const path = [_:0]u8{7};" ++ body, "main", 0);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const path = [_:9]u8{7};" ++ body, "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const path = [_]u8{0};" ++ body, "main"));
    inline for (.{ "const p: [*]const u8 = \"x\"; return address(p);", "const p: []const u8 = \"x\"; return address(p.ptr);", "return address(\"abc\"[0..2]);" }) |stmt| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "export fn main() usize { " ++ stmt ++ " }", "main"));
    }
}

test "many pointers preserve the element type and can only lose write access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const read = "fn read(p: [*]const u16) usize { return @intFromPtr(p); } ";
    const take = "fn take(p: [*]u16) usize { return read(p); } ";
    const main = "export fn main() usize { var a = [_]u16{1,2,3}; a[0] = 4; return relay(&a); }";
    try tests.checkSource(&s, read ++ take ++ "fn relay(xs: []u16) usize { return take(xs[1..].ptr) - @intFromPtr(xs.ptr); } " ++ main, "main", 2);
    inline for (.{ "read(xs)", "take(xs.ptr)", "read(&xs[0])", "@intFromPtr(xs)" }) |expr| {
        try testing.expectError(error.TypeMismatch, s.begin(read ++ take ++ "fn relay(xs: []const u16) usize { return " ++ expr ++ "; } " ++ main, "main"));
    }
    inline for (.{ "read(&[_]i16{1})", "read(&[_]u8{1})", "read([_]u16{1})", "take(&[_]u16{1})", "@intFromPtr(1)" }) |expr| {
        try testing.expectError(error.TypeMismatch, s.begin(read ++ take ++ "export fn main() usize { return " ++ expr ++ "; }", "main"));
    }
    try testing.expectError(error.TypeMismatch, s.begin("fn take(p: [*]u8) usize { return @intFromPtr(p); } export fn main() usize { return take(\"abc\"); }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(read ++ take ++ "fn relay(xs: []u16) usize { const p: [*]const u16 = xs.ptr; return take(p); } " ++ main, "main"));
}

test "replay rechecks many pointer access and the number of words passed" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body = "export fn main() usize { return f(\"abc\", 7); }";
    try tests.checkSource(&s, "fn f(_: [*]const u8, n: usize) usize { return n; }" ++ body, "main", 7);
    inline for (.{ "[*]u8", "[*]const i8", "[*]const u16" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin("fn f(_: " ++ ty ++ ", n: usize) usize { return n; }" ++ body, "main"));
    }
    try tests.checkSource(&s, "fn f(xs: []const u8, n: usize) usize { return xs.len + n; }" ++ body, "main", 10);
    try testing.expectEqual(0, s.committed.?.reused);
}

test "a borrowed empty array has Zig Debug's aligned undefined address" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn address(xs: []const u32) usize { return @intFromPtr(xs.ptr); }
        \\export fn probe() usize { return address(&[_]u32{}); }
    , "probe", 0xaaaa_aaaa_aaaa_aaac);
}

test "empty arrays and contextual slice borrows have no elements" {
    const prefix =
        \\fn count(xs: []const u8) usize {
        \\    var n: usize = 17;
        \\    for (xs) |x| n += x + 1;
        \\    return n + xs.len;
        \\}
        \\export fn probe() usize {
        \\    const a = [_]u8{};
        \\    const b = [0]u8{};
        \\    const view: []const u8 = &.{};
        \\    const borrowed: []const u8 = &b;
        \\    var n: usize = 2;
        \\    for (a) |x| n += x + 256;
        \\    for (b) |x| n += x + 1;
        \\    for (view) |x| n += x + 1;
        \\    return n + a.len + b.len + view.len + borrowed.len + count(
    ;
    inline for (.{ "&.{}", "&a", "borrowed", "view", "a[0..]", "b[0..0]" }) |arg| {
        var s = Session.init(testing.allocator);
        defer s.deinit();
        try s.begin(prefix ++ arg ++ "); }", "probe");
        var stack: [2]ir.Frame = undefined;
        var scratch: [128]u64 = undefined;
        var cells: [4]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const program = try tests.prepareGraph(&s, "probe", &mem);
        try testing.expectEqual(19, try program.execute(&.{}, &stack, &scratch, .{ .blocks = 32 }, &mem));
    }
}

test "comptime can inspect the length of a contextual empty slice" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn check(ok: bool) void { if (!ok) unreachable; }
        \\export fn probe() usize {
        \\    const a: []const u8 = &.{};
        \\    comptime check(a.len ==
    ;
    try testing.expectError(error.ReachedUnreachable, s.begin(prefix ++ " 1); return a.len; }", "probe"));
    try s.begin(prefix ++ " 0); return a.len; }", "probe");
}

test "an empty slice still checks its element type, borrow and bounds" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "fn f(xs: []const u8) usize { return xs.len; } export fn probe() usize { ";
    inline for (.{ ".{}", "[0]u8{}", "&[0]u16{}" }) |arg| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "return f(" ++ arg ++ "); }", "probe"));
    }
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const a: []const u8 = &[0]u16{}; return a.len; }", "probe"));
    inline for (.{ "a[0]", "a[1..].len", "a[0..1].len" }) |expr| {
        try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "const a: []const u8 = &.{}; return " ++ expr ++ "; }", "probe"));
    }
}

test "both branches define the borrowed integer and later writes keep its address" {
    const source =
        \\fn bump(p: *u8) void { p.* += 1; }
        \\inline fn choose(b: bool) u8 {
        \\    const pair: [2]u8 = .{ 3, 11 };
        \\    var x: u8 = undefined;
        \\    if (b) { x = pair[0]; } else { x = pair[1]; }
        \\    const view = &x;
        \\    if (b) { x += 2; } else { x += 4; }
        \\    bump(&x);
        \\    return view.*;
        \\}
        \\export fn probe(b: bool) u8 { return choose(b); }
        \\export fn start() u8 {
        \\    return probe(true) + 2 * probe(false) + (comptime choose(true)) + (comptime choose(false));
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(source, "start");
    var stack: [2]ir.Frame = undefined;
    var scratch: [128]u64 = undefined;
    var cells: [8]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const program = try tests.prepareGraph(&s, "probe", &mem);
    for ([_]u64{ 16, 6 }, 0..) |expected, b| {
        mem.reset();
        try testing.expectEqual(expected, try program.execute(&.{b}, &stack, &scratch, .{ .blocks = 16 }, &mem));
    }
    try s.generate();
    const image = try s.finish();
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 60 });
}

test "borrowing on a returning edge does not define the fallthrough local" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\fn read(p: *const u8) u8 { return p.*; }
        \\export fn start() u8 { return f(false); }
        \\fn f(b: bool) u8 {
        \\    var x: u8 = undefined;
        \\    if (b) { x = 7; return read(&x); }
    ;
    try testing.expectError(error.Uninitialized, s.begin(source ++ "return x; }", "start"));
    const image = try s.compile(source ++ "x = 13; return read(&x); }", "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 13 });
}

test "borrowing an indexed typed local keeps its address and checks mutability" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn bump(p: *u16, view: []const u16) u16 {
        \\    p.* += view[0];
        \\    return view[1];
        \\}
        \\export fn start() u16 {
        \\    var xs: [3]u16 = .{ 7, 11, 31 };
        \\    const p = &xs[1];
        \\    const before = bump(p, &xs);
        \\    const after = bump(&xs[1], &xs);
        \\    return before + after + xs[1] + p.* + xs[2];
        \\}
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 124 });
    const prefix = "fn set(p:*u8) void { p.*=4; } export fn start() u8 { ";
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const xs:[2]u8=.{2,3}; set(&xs[1]); return xs[1]; }", "start"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "var xs:[2]u8=.{2,3}; set(&xs[2]); return xs[1]; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "var xs:[2]i8=.{2,3}; set(&xs[1]); return 0; }", "start"));
    try tests.checkSource(&s, "fn set(p:*[2]u8) void { p[1]=4; } export fn start() u8 { var xs:[2]u8=.{2,3}; set(&xs); return xs[1]; }", "start", 4);
    try tests.checkSource(&s, "const R=struct{x:u8}; fn set(p:*R) void { p.x=4; } export fn start() u8 { var r:R=.{.x=2}; set(&r); return r.x; }", "start", 4);
}

test "named record borrows follow layout edits through generic methods and free calls" {
    const prefix = "const W = struct { ";
    const body =
        \\    fn add(w: *W, comptime fmt: []const u8, args: anytype) error{Bad}!void {
        \\        if (fmt.len != 2 or args[1].len != 3 or args[1][2] != 't') return error.Bad;
        \\        put(args[0], w, args[2]);
        \\    }
        \\    fn read(w: *const W, n: anytype) u8 { return get(w) + n; }
        \\};
        \\fn put(n: anytype, w: *W, m: u8) void { w.x += n * m; }
        \\fn get(w: *const W) u8 { return w.x; }
        \\export fn start() u8 {
        \\    var w = W{ .x = 3, .y = 7 };
        \\    const text: []const u8 = "cat";
        \\    w.add("ab", .{ @as(u8, 4), text, w.y }) catch unreachable;
        \\    return w.read(@as(u8, 2)) + get(&w);
        \\}
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, prefix ++ "x: u8, y: u8," ++ body, "start", 64);
    try tests.checkSource(&s, prefix ++ "y: u8, x: u8," ++ body, "start", 64);
}

test "record pointer calls check identity, write access and retained slices" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const W = struct {
        \\    x: u8,
        \\    fn set(w: *W, n: anytype) void { w.x = n; }
        \\};
        \\fn get(w: *const W, n: anytype) u8 { return w.x + n; }
    ;
    try tests.checkSource(&s, prefix ++ "export fn start() u8 { const w = W{.x=6}; return get(&w, @as(u8, 3)); }", "start", 9);
    try tests.checkSource(&s, prefix ++
        \\fn observe(view: *const W, dest: *W) u8 {
        \\    dest.set(@as(u8, 9));
        \\    return get(view, @as(u8, 1));
        \\}
        \\export fn start() u8 {
        \\    var w = W{.x=6};
        \\    const snapshot = w;
        \\    return observe(&w, &w) + snapshot.x;
        \\}
    , "start", 16);
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "export fn start() u8 { const w = W{.x=6}; w.set(@as(u8, 3)); return w.x; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const Other = struct { x:u8 }; export fn start() u8 { const w = Other{.x=6}; return get(&w, @as(u8, 3)); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++
        \\fn put(w: *W) void { w.x = 3; }
        \\fn bad(w: *const W) void { put(w); }
        \\export fn start() u8 { const w = W{.x=6}; bad(&w); return w.x; }
    , "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\const W = struct { path: ?[]u8 = null };
        \\fn set(w: *W, x: []u8) void { w.path = x[1..]; }
        \\fn leak() ?[]u8 {
        \\    var buf = [_]u8{ 2, 3 };
        \\    var w = W{};
        \\    set(&w, &buf);
        \\    return w.path;
        \\}
        \\export fn start() u8 { return leak().?[0]; }
    , "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\const W = struct { path: ?[]u8 = null };
        \\fn set(w: *W, args: anytype) void { w.path = args[0]; }
        \\fn leak() ?[]u8 {
        \\    var buf = [_]u8{ 2, 3 };
        \\    const bytes: []u8 = &buf;
        \\    var w = W{};
        \\    set(&w, .{bytes});
        \\    return w.path;
        \\}
        \\export fn start() u8 { return leak().?[0]; }
    , "start"));
}

test "fixed mutable borrows store signed bytes through a checked subslice" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const source =
        \\const Order = enum { little, big };
        \\inline fn put(comptime T: type, p: *[@divExact(@typeInfo(T).int.bits, 8)]u8, x: T, order: Order) void {
        \\    p.* = switch (order) { .little => @bitCast(x), .big => @bitCast(@byteSwap(x)) };
        \\}
        \\inline fn get(comptime T: type, p: *const [2]u8, order: Order) T {
        \\    const n: T = @bitCast(p.*);
        \\    return switch (order) { .little => n, .big => @byteSwap(n) };
        \\}
        \\fn roundTrip(p: *[2]u8, x: i16, order: Order) i16 {
        \\    put(i16, p, x, order);
        \\    return get(i16, p, order);
        \\}
        \\fn write(bytes: []u8, offset: i16) u8 {
        \\    const view = bytes[1..3];
        \\    if (roundTrip(bytes[1..3], offset, .little) != -4660) return 3;
        \\    if (view[0] != 0xcc or view[1] != 0xed) return 1;
        \\    if (roundTrip(bytes[1..3], offset, .big) != -4660) return 4;
        \\    if (view[0] != 0xed or view[1] != 0xcc) return 2;
        \\    return bytes[0] + bytes[3];
        \\}
        \\export fn start() u8 { var a = [_]u8{ 7, 8, 9, 35 }; return write(&a, -4660); }
    ;
    try tests.checkSource(&s, source, "start", 42);
    const head = "fn set(p: *[2]u8) void { p.* = @bitCast(@as(i16, -1)); } export fn start() u8 { ";
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "const a = [_]u8{1,2,3}; set(a[1..3]); return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "var a = [_]u8{1,2,3}; set(a[1..2]); return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++ "var a = [_]u8{1,2}; const v: []u8 = &a; set(v); return 0; }", "start"));
    try testing.expectError(error.InvalidBitCast, s.begin("fn set(p: *[2]u8, x: u32) void { p.* = @bitCast(x); } export fn start() u8 { var a = [_]u8{1,2}; set(&a, 0); return 0; }", "start"));
}

test "by-value iteration cannot silently observe writes through an element alias" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source = "fn change(p:*u8) u8 { p.*=9; return 1; } export fn start() u8 { var a:[2]u8=.{3,5}; const p=&a[1]; var n:u8=0; ";
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ "for(a)|x| { n+=x; p.*=9; } return n; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(source ++ "for(a)|x| n+=x+change(p); return n; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\fn change(p: *[2]u8) u8 { p[1] = 9; return 1; }
        \\export fn start() u8 {
        \\    var a = [_]u8{ 3, 5 };
        \\    var n: u8 = 0;
        \\    for (a) |x| n += x + change(&a);
        \\    return n;
        \\}
    , "start"));
}

test "dynamic element aliases agree in the evaluator and native code" {
    const source =
        \\fn add(a: *u16, b: *const u16) u16 {
        \\    a.* += 9;
        \\    return b.*;
        \\}
        \\fn sample(i: usize) u16 {
        \\    var values: [3]u16 = .{ 17, 3, 6 };
        \\    const old = values[i];
        \\    const p: *u16 = &values[i];
        \\    const seen = add(p, &values[1]);
        \\    values[i] = 23;
        \\    return old + seen + p.* + values[0];
        \\}
        \\
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    inline for (.{ "0", "1", "2" }, .{ 66, 55, 49 }) |index, expected| {
        try s.begin(source ++ "export fn start() u16 { return comptime sample(" ++ index ++ "); }", "start");
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const job = (try s.next(arena.allocator())).?;
        var slots: [8]u64 = undefined;
        try testing.expectEqual(expected, try job.input.execute(&.{}, &.{}, &slots, 1));
        s.cancel();
    }
    const image = try s.compile(source ++ "export fn start() u16 { return sample(0) + sample(1) + sample(2); }", "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 170 });
}

test "aliased arguments and the original variable share storage across calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\fn update(p: *u16, q: *const u16) u16 {
        \\    p.* +%= 11;
        \\    return q.*;
        \\}
        \\export fn probe(x: u16) u16 {
        \\    var a = x;
        \\    const ptr = &a;
        \\    const first = update(ptr, &a);
        \\    a +%= 3;
        \\    return first +% ptr.* +% a;
        \\}
        \\export fn start() u16 { return probe(4); }
    , "start");
    var stack: [2]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    var cells: [2]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const replay = try tests.prepareGraph(&s, "probe", &mem);
    for (0..65536) |x| {
        mem.reset();
        try testing.expectEqual((3 * x + 39) % 65536, try replay.execute(&.{x}, &stack, &scratch, .{ .blocks = 2 }, &mem));
    }
    try s.generate();
    const image = try s.finish();
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 51 });
}

test "a forwarded pointer writes only its target and const locals keep their snapshot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn write(p: *i32) void { p.* = -7; }
        \\fn forward(p: *i32) void { write(p); p.* += 10; }
        \\fn read(p: *const i32) i32 { return p.*; }
        \\export fn start() i32 {
        \\    var a: i32 = 24;
        \\    const old = a;
        \\    forward(&a);
        \\    const ptr = &a;
        \\    ptr.* += 2;
        \\    return read(&old) + 2 * read(ptr) + a;
        \\}
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 39 });
}

test "pointer signature replay distinguishes access, signedness, width and value passing" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body = "export fn start() u8 { const x: u8 = 5; return get(&x); }";
    const image = try s.compile("fn get(p: *const u8) u8 { return p.*; }" ++ body, "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 5 });
    inline for (.{ "*u8", "*const i8", "*const u32" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin("fn get(p: " ++ ty ++ ") u8 { _ = p; return 1; }" ++ body, "start"));
    }
    try testing.expectError(error.UnsupportedExpression, s.begin("fn get(p: u8) u8 { return p; }" ++ body, "start"));
}

test "private pointers cannot write through const or escape a frame" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body = "export fn start() u8 { var x: u8 = 3; f(&x); return x; }";
    try testing.expectError(error.TypeMismatch, s.begin("fn f(p: *const u8) void { p.* = 9; }" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("fn f(p: *u8) void { const view: *const u8 = p; view.* += 1; }" ++ body, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("fn f(p: *const u8) void { g(p); } fn g(p: *u8) void { p.* = 9; }" ++ body, "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin("fn f() *u8 { var x: u8 = 1; const ptr = &x; return ptr; } export fn start() u8 { _ = f(); return 0; }", "start"));
}

test "extern calls borrow the same live object in a register and a stack slot" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try s.begin(
        \\extern fn relay(*u16, u8, u8, u8, u8, u8, *const u16) u16;
        \\export fn update(p: *u16, _: u8, _: u8, _: u8, _: u8, _: u8, q: *const u16) u16 {
        \\    p.* += 5;
        \\    return q.*;
        \\}
        \\export fn start() u16 {
        \\    var x: u16 = 7;
        \\    const seen = relay(&x, 1, 2, 3, 4, 5, &x);
        \\    return 2 * seen + x;
        \\}
    , "start");
    const units = &s.state.building.units;
    var stack: [2]ir.Frame = undefined;
    var scratch: [64]u64 = undefined;
    var cells: [2]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    var machine = try ir.Machine.init(0, units.get("start").?.state.ready.*, &.{}, &.{}, &stack, &scratch, .{ .blocks = 2 }, &mem);
    const args = (try machine.step()).call.arguments;
    try testing.expectEqual(args[0], args[6]);
    try testing.expectEqual(7, try mem.load(args[0], 2));
    try mem.store(args[0], 2, 9);
    try machine.enter(1, units.get("update").?.state.ready.*, &.{});
    try testing.expectEqual(42, (try machine.step()).done);
}

test "translated C pointer edits recheck the borrowed typedef and const access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller =
        \\export fn wrap(src: *const u8, dst: *u8) u8 {
        \\    @import("api.zig").copy(src, dst);
        \\    return dst.*;
        \\}
    ;
    const api = "pub const Byte = Raw; pub extern fn copy(src: [*c]const Byte, dst: [*c]Byte) void;";
    for ([_]struct { [:0]const u8, ?usize }{
        .{ "pub const Raw = u8;" ++ api, 0 },
        .{ "pub const Raw = i8;" ++ api, null },
        .{ "pub const Byte = u8; pub extern fn copy(src: [*c]Byte, dst: [*c]Byte) void;", null },
        .{ "pub const Byte = u8; pub extern fn copy(src: [*c]const Byte, dst: [*c]Byte) void;", 1 },
    }) |case| {
        const header, const reused = case;
        _ = try s.request("root.zig", null);
        try testing.expectEqualStrings("api.zig", (try s.supply(caller)).?);
        if (reused == null) {
            try testing.expectError(error.TypeMismatch, s.supply(header));
        } else {
            try testing.expectEqual(null, try s.supply(header));
            try s.generate();
            testing.allocator.free(try s.finish());
            try testing.expectEqual(reused, s.committed.?.reused);
        }
    }
}

test "translated record edits rebind defaults, layout and pointer access" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller =
        \\const api = @import("api.zig");
        \\export fn wrap() c_ushort {
        \\    const row = api.Row{ .tag = 171, .delta = -123456 };
        \\    api.check(&row);
        \\    return row.count;
        \\}
    ;
    const A = extern struct { tag: u8, delta: c_int, count: c_ushort };
    const B = extern struct { count: c_ushort, delta: c_int, tag: u8 };
    const first = "pub const struct_Row = extern struct { tag: u8 = 0, delta: c_int = 0, count: c_ushort = 0 };";
    const moved = "pub const struct_Row = extern struct { count: c_ushort = 0, delta: c_int = 0, tag: u8 = 0 };";
    const changed = "pub const struct_Row = extern struct { count: c_ushort = 1234, delta: c_int = 0, tag: u8 = 0 };";
    const api = "pub const Row = struct_Row; pub extern fn check(r: [*c]const Row) void;";
    inline for ([_]struct { [:0]const u8, type, u16, ?bool }{
        .{ first ++ api, A, 0, false },
        .{ moved ++ api, B, 0, false },
        .{ changed ++ api, B, 1234, false },
        .{ changed ++ "pub const Row = struct_Row; pub extern fn check(r: [*c]Row) void;", B, 0, null },
        .{ "const extra = 2;" ++ changed ++ api, B, 1234, true },
        // The signature is unchanged. Only the caller's alias now denotes a different tag.
        .{ changed ++ "pub const Row = extern struct { count: c_ushort = 1234, delta: c_int = 0, tag: u8 = 0 }; pub extern fn check(r: [*c]const struct_Row) void;", B, 0, null },
    }) |case| {
        const header, const T, const count, const reuse = case;
        _ = try s.request("root.zig", null);
        try testing.expectEqualStrings("api.zig", (try s.supply(caller)).?);
        if (reuse == null) {
            try testing.expectError(error.TypeMismatch, s.supply(header));
            continue;
        }
        try testing.expectEqual(null, try s.supply(header));
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const job = try s.next(arena.allocator());
        try testing.expectEqual(reuse.?, job == null);
        if (job) |work| {
            var cells: [@sizeOf(T)]memory.Cell = undefined;
            var mem = memory.Memory.init(&cells);
            const scratch = try arena.allocator().alloc(u64, work.input.values.len);
            const calls = [_]ir.Call{.{ .arguments = &.{@alignOf(T)}, .result = 0 }};
            try testing.expectEqual(count, try work.input.executeMemory(&.{}, &calls, scratch, 1, &mem, &.{}));
            try testing.expectEqual(@sizeOf(T), mem.used);
            try testing.expectEqual(171, try mem.load(mem.base + @offsetOf(T, "tag"), 1));
            try testing.expectEqual(@as(u32, @bitCast(@as(i32, -123456))), try mem.load(mem.base + @offsetOf(T, "delta"), 4));
            try testing.expectEqual(count, try mem.load(mem.base + @offsetOf(T, "count"), 2));
            try testing.expect(try s.accept(try work.run()));
        }
        testing.allocator.free(try s.finish());
    }
}

test "extern signature edits recheck pointer access and identity at equal ABI width" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const caller = "export fn read(p: *const u64) u64 { return f(p); }";
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply("extern fn f(*const u64) u64;" ++ caller));
    try s.generate();
    testing.allocator.free(try s.finish());
    inline for (.{ "*u64", "*const i64", "*const usize", "*const u32" }) |ty| {
        _ = try s.request("root.zig", null);
        try testing.expectError(error.TypeMismatch, s.supply("extern fn f(" ++ ty ++ ") u64;" ++ caller));
    }
    _ = try s.request("root.zig", null);
    try testing.expectError(error.UnsupportedExpression, s.supply("extern fn f(u64) u64;" ++ caller));
}

test "C signatures reject pointer results, non-ABI borrows and aggregate conventions" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const start = "export fn start() u8 { return 0; }";
    const record = "const R = extern struct { x: u8 };";
    inline for (.{ "*R", "[*c]R" }) |ty| {
        try testing.expectError(error.UnsupportedSignature, s.begin(record ++ "export fn f(_: " ++ ty ++ ") u8 { return 0; }" ++ start, "start"));
        try testing.expectError(error.UnsupportedSignature, s.begin("const R = struct { x: u8 }; extern fn f(" ++ ty ++ ") u8; export fn start() u8 { return f(); }", "start"));
    }
    try testing.expectError(error.UnsupportedSignature, s.begin("extern fn f([*]u8) u8; export fn start() u8 { return f(); }", "start"));
    inline for (.{ "[]const u8", "R", "*bool", "**u8", "[*]bool", "[*c]volatile u8", "*volatile u8", "*allowzero u8", "*align(1) u32" }) |ty| {
        try testing.expectError(error.UnsupportedSignature, s.begin(record ++ "export fn f(_: " ++ ty ++ ") u8 { return 0; }" ++ start, "start"));
        try testing.expectError(error.UnsupportedSignature, s.begin(record ++ "extern fn f(" ++ ty ++ ") u8; export fn start() u8 { return f(); }", "start"));
    }
    try testing.expectError(error.UnsupportedSignature, s.begin("export fn f(p: *u8) *u8 { return p; }" ++ start, "start"));
    try testing.expectError(error.UnsupportedSignature, s.begin("extern fn f() *const u8; export fn start() u8 { _ = f(); return 0; }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin("export fn f(p: *const u8) u8 { p.* = 9; return p.*; }" ++ start, "start"));
    try testing.expectError(error.UnsupportedExpression, s.begin("export fn f(p: *u8) usize { return p; }" ++ start, "start"));
    try testing.expectError(error.UnsupportedExpression, s.begin("var leak: usize = 0; export fn f(p: *u8) u8 { leak = p; return 0; }" ++ start, "start"));
    try testing.expectError(error.TypeMismatch, s.begin("extern fn f(*u8) u8; export fn start() u8 { return f(0); }", "start"));
}

test "a callee body edit can start writing without rebuilding the caller" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\export fn start() u8 {
        \\    var x: u64 = 7;
        \\    const view: *const u64 = &x;
        \\    f(&x);
        \\    return @intCast(view.* + x);
        \\}
    ;
    for ([_]struct { [:0]const u8, u8, usize }{
        .{ "fn f(p: *u64) void { _ = p; }" ++ body, 14, 0 },
        .{ "fn f(p: *u64) void { p.* = 19; }" ++ body, 38, 1 },
        .{ "fn f(p: *const u64) void { _ = p; }" ++ body, 14, 0 },
    }) |case| {
        const image = try s.compile(case[0], "start");
        defer testing.allocator.free(image);
        try testing.expectEqual(case[2], s.committed.?.reused);
        if (tests.native) try tests.execute(image, .{ .exited = case[1] });
    }
}

test "the first borrow can occur on a skipped path and stores respect the branch" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\fn change(p: *u8, x: u8) u8 {
        \\    if (x > 1) p.* += 8;
        \\    return p.*;
        \\}
        \\fn probe(x: u8) u8 {
        \\    var a: u8 = 4;
        \\    const n = if (x != 0) change(&a, x) else 3;
        \\    return n + a;
        \\}
        \\export fn start() u8 { return probe(0) + probe(1) + probe(2); }
    , "start");
    defer testing.allocator.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 39 });
}
