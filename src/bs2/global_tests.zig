const testing = @import("std").testing;

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "generic address space uses ordinary storage and calls across declaration edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\export fn start() u8 { return add(&count, step); }
        \\fn add(n: *u8, by: u8) addrspace(.generic) u8 { n.* += by; return n.*; }
        \\const step: u8 addrspace(.generic) = 7;
        \\var count: u8
    ;
    try tests.checkSource(&s, source ++ " = 3;", "start", 10);
    try testing.expectError(error.UnsupportedDeclaration, s.begin(source ++ " addrspace(.gs) = 3;", "start"));
    try testing.expectError(error.UnsupportedDeclaration, s.begin(source ++ " addrspace(.generic) linksection(\".custom\") = 3;", "start"));
    try tests.checkSource(&s, source ++ " addrspace(.generic) = 12;", "start", 19);
    try testing.expect(s.committed.?.reused > 0);
}

test "nested functions check the whole address space before runtime and comptime calls" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix = "export fn start() u8 { const S = struct { fn get() addrspace(";
    const suffix = ") u8 { return 9; } }; return S.get() + comptime S.get(); }";
    try tests.checkSource(&s, prefix ++ ".generic" ++ suffix, "start", 18);
    inline for (.{ ".fs", ".unknown", "blk: { break :blk .generic; }" }) |space| {
        try testing.expectError(error.UnsupportedDeclaration, s.begin(prefix ++ space ++ suffix, "start"));
    }
}

test "a global array length follows edits to the recursive comptime callee" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\var data: [@as(usize, @intCast(count(5)))]u8 = undefined;
        \\export fn start() usize { return data.len; }
        \\fn count(n: i32) i32 {
        \\    if (n == 0) return 3;
        \\    return count(n - 1) +
    ;
    try tests.checkSource(&s, source ++ " 2; }", "start", 13);
    try testing.expectError(error.OutOfRange, s.begin(source ++ " -1; }", "start"));
    try tests.checkSource(&s, source ++ " 4; }", "start", 23);
}

test "array length calls are lazy, charged once per declaration and retried after failure" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\fn size(n: usize) usize {
        \\    var i: usize = 0;
        \\    while (i < n) : (i += 1) {}
        \\    return i;
        \\}
        \\fn spin() usize { return spin(); }
        \\var unused: [spin()]u8 = undefined;
        \\fn read() usize { return data.len + data.len; }
        \\export fn start() usize {
        \\    var local: [size(3) + 1]u8 = undefined;
        \\    _ = &local;
        \\    return read() + local.len;
        \\}
        \\var data: [
    ;
    const tail = "]u8 = undefined;";
    try tests.checkSource(&s, prefix ++ "2" ++ tail, "start", 8);
    try testing.expectError(error.BranchQuotaExceeded, s.begin(prefix ++ "spin()" ++ tail, "start"));
    try testing.expectEqual(1000, s.diagnostic.?.reason.branch_quota);
    // Two evaluations of the global type would exceed the default quota.
    try tests.checkSource(&s, prefix ++ "size(600) - 500" ++ tail, "start", 204);
}

test "deferred close reads the live handle on each exit, including split and inlined returns" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var events: u8 = 0;
        \\fn close(fd: u8) void { events = 4 * events + fd; }
    ;
    const source =
        \\fn work(early: bool, left: bool) u8 {
        \\    var fd: u8 = 1;
        \\    defer close(fd);
        \\    fd += 1;
        \\    if (early) return fd;
        \\    defer fd += 1;
        \\    defer close(fd);
        \\    return if (left) fd else fd + 1;
        \\}
        \\export fn start() u8 {
        \\    const result = work(
    ;
    const tail = "); return events * 4 + result; }";
    // The low digit is the saved result. The preceding digits are the
    // handles closed, in time order, independent of the ZIR representation.
    inline for (.{
        .{ "true, false", &[_]u8{2}, 2 },
        .{ "false, true", &[_]u8{ 2, 3 }, 2 },
        .{ "false, false", &[_]u8{ 2, 3 }, 3 },
    }) |case| {
        var trace: u8 = 0;
        for (case[1]) |handle| trace = trace * 4 + handle;
        const expected = trace * 4 + case[2];
        try tests.checkSource(&s, prefix ++ "\n" ++ source ++ case[0] ++ tail, "start", expected);
        try tests.checkSource(&s, prefix ++ "\ninline " ++ source ++ case[0] ++ tail, "start", expected);
    }
}

test "a return guard in a loop runs function cleanup exactly once" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var events: u32 = 0;
        \\fn close(n: u8) void { events = events * 10 + n; }
        \\fn scan(target: u8) u8 {
        \\    var i: u8 = 1;
        \\    defer close(i);
        \\    while (i < 5) : (i += 1) {
        \\        if (i == target) return i;
        \\        if (i == 3 and target == 0) return 9;
        \\    }
        \\    return 0;
        \\}
        \\export fn start() u32 {
        \\    const a = scan(2);
        \\    const b = scan(0);
        \\    const c = scan(7);
        \\    return events * 1000 + @as(u32, a) * 100 + b * 10 + c;
        \\}
    , "start", 235290);
}

test "function defers run after reading the result, newest first, on each reached exit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var n: u8 = 2;
        \\fn bump() void { n += 3; }
        \\fn read(early: bool) u8 {
        \\    defer n *= 2;
        \\    if (early) return n;
        \\    defer
    ;
    const suffix =
        \\    n += 1;
        \\    return n;
        \\}
        \\fn write(early: bool) void {
        \\    defer bump();
        \\    if (early) return;
        \\    n += 2;
        \\}
        \\fn fail(b: bool) !u8 {
        \\    defer n += 1;
        \\    if (b) return error.Bad;
        \\    return 0;
        \\}
        \\export fn start() u8 {
        \\    const a = read(true);
        \\    const b = read(false);
        \\    write(true);
        \\    write(false);
        \\    return fail(true) catch a + b + n;
        \\}
    ;
    // read returns 2 and 5, leaving (5 + 3) * 2. The void exits
    // add 3 and 5, then the error exit adds 1.
    try tests.checkSource(&s, prefix ++ " bump();\n" ++ suffix, "start", 32);
    try tests.checkSource(&s, prefix ++ " n += 7;\n" ++ suffix, "start", 40);
    try testing.expectError(error.TypeMismatch, s.compile(prefix ++ " read(true);\n" ++ suffix, "start"));
    try tests.checkSource(&s, prefix ++ " bump();\n" ++ suffix, "start", 32);
}

test "errdefer follows the saved result and interleaves with reached defers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var events: u8 = 0;
        \\fn mark(id: u8) void { events = events * 4 + id; }
        \\fn read(bad: bool) !u8 { mark(1); if (bad) return error.Bad; return events; }
        \\fn work(bad: bool) !u8 {
        \\    defer mark(2);
        \\    errdefer mark(3);
        \\    defer mark(1);
    ;
    inline for (.{
        "mark(1); return if (bad) error.Bad else events;",
        "return read(bad);",
        "return try read(bad);",
        "const n = try read(bad); errdefer mark(2); return n;",
    }) |body| {
        const source = prefix ++ "\n" ++ body ++ "\n} export fn start() u8 { const n = work(";
        // Success saves 1 before marks 1,2. Failure records 1,1,3,2 and never reaches the late registration.
        try tests.checkSource(&s, source ++ "false) catch 0; return events + n; }", "start", 23);
        try tests.checkSource(&s, source ++ "true) catch 0; return events + n; }", "start", 94);
    }
}

test "void error exits run only the actions registered before each guard" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\var n: u8 = 1;
        \\fn check(x: u8) !void { if (x == 1) return error.Bad; }
        \\fn work(x: u8) !void {
        \\    errdefer n *= 3;
        \\    if (x == 0) return error.Early;
        \\    defer n += 2;
        \\    errdefer n *= 5;
        \\    try check(x);
        \\    n += 10;
        \\}
        \\fn run(x: u8) !u8 { try work(x); return 100 + n; }
        \\export fn start() u8 { return run(
    ;
    const tail = ") catch n; }";
    try tests.checkSource(&s, source ++ "0" ++ tail, "start", 3);
    try tests.checkSource(&s, source ++ "1" ++ tail, "start", 21);
    try tests.checkSource(&s, source ++ "2" ++ tail, "start", 113);
}

test "discarded calls and scoped cleanups follow the taken loop exit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var events: u32 = 0;
        \\fn mark(id: u32) u32 { events = events * 10 + id; return events; }
        \\fn record(id: u32) void { _ = mark(id); }
        \\fn work(stop: bool) u32 {
        \\    defer _ = mark(9);
        \\    var i: u32 = 0;
        \\    while (i < 3) : (i += 1) {
        \\        _ = mark(1);
        \\        defer record(i + 2);
        \\        if (i == 0) continue;
        \\        defer _ = mark(4);
        \\        if (stop) return mark(5);
        \\        if (i == 1) break;
        \\    }
        \\    return mark(6);
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "export fn start() u8 { const n = work(true); if (n != 1215) return 0; return @intFromBool(events == 1215439); }", "start", 1);
    try tests.checkSource(&s, prefix ++ "export fn start() u8 { const n = work(false); if (n != 121436) return 0; return @intFromBool(events == 1214369); }", "start", 1);
}

test "else-if loop breaks carry arm writes and skip the step after cleanup" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var events: u32 = 0;
        \\fn mark(n: u8) u32 { events = events * 10 + n; return events; }
        \\fn run(stop: u8) u8 {
        \\    var n: u8 = 0;
        \\    while (n < 5) : (n += 1) {
        \\        defer _ = mark(n);
        \\        if (stop == 0) { n += 3; break; }
        \\        else if (n < stop) { n += 1; }
        \\        else { n += 2; break; }
        \\    }
        \\    return n;
        \\}
        \\export fn start() u8 {
        \\    if (run(0) != 3) return 1;
        \\    if (run(2) != 4) return 2;
        \\    return @intFromBool(events != 314);
        \\}
    , "start", 0);
}

test "fallthrough leaves only the innermost scope and reads deferred arguments at exit" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var events: u32 = 0;
        \\fn mark(id: u32) u32 { events = events * 10 + id; return events; }
        \\export fn start() u8 {
        \\    var id: u32 = 1;
        \\    {
        \\        defer _ = mark(id);
        \\        for (0..2) |_| {
        \\            defer _ = mark(id);
        \\            _ = mark(4);
        \\            id += 1;
        \\        }
        \\        id += 2;
        \\    }
        \\    return @intFromBool(events == 42435);
        \\}
    , "start", 1);
    try testing.expectError(error.TypeMismatch, s.compile("fn fail() !u8 { return error.Bad; } export fn start() u8 { for (0..2) |_| _ = fail(); return 0; }", "start"));
}

test "inline ranges leave each iteration before repeating or breaking" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var events: usize = 0;
        \\fn mark(id: usize) usize { events = events * 10 + id; return events; }
        \\export fn start() u8 {
        \\    {
        \\        defer _ = mark(9);
        \\        inline for (1..6) |i| {
        \\            defer _ = mark(i);
        \\            if (i == 2) continue;
        \\            if (i == 3) { break; }
        \\            _ = mark(4);
        \\        }
        \\        _ = mark(5);
        \\    }
        \\    return @intFromBool(events == 412359);
        \\}
    , "start", 1);
}

test "block exits publish deferred assignments in reverse order" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s,
        \\var n: u8 = 0;
        \\export fn start() u8 {
        \\    { defer n += 1; }
        \\    var x: u8 = n;
        \\    blk: {
        \\        defer x += 3;
        \\        defer x *= 5;
        \\        break :blk;
        \\    }
        \\    const before = value: { defer x += 1; break :value x; };
        \\    if (before != 8) return 0;
        \\    return x;
        \\}
    , "start", 9);
}

test "unsupported scopes cannot bypass cleanup" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try testing.expectError(error.UnsupportedBody, s.compile("var n: u8 = 0; export fn start() u8 { defer { n += 1; } return n; }", "start"));
    inline for (.{ "errdefer { n += 1; }", "if (n == 0) { errdefer n += 1; return error.Inner; }" }) |stmt| {
        try testing.expectError(error.UnsupportedBody, s.compile("var n: u8 = 0; fn fail() !u8 { " ++ stmt ++
            " return error.Bad; } export fn start() u8 { return fail() catch n; }", "start"));
    }
}

test "comptime arguments and transitive callees cannot access runtime globals" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var n: u8 = 7;
        \\fn id(x: u8) u8 { return x; }
        \\fn read() u8 { return n; }
        \\fn write() void { n = 9; }
        \\fn nested() void { write(); }
        \\export fn start() u8 {
    ;
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "return comptime id(n); }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "return comptime read(); }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "comptime nested(); return n; }", "start"));
    try testing.expectError(error.RuntimeArgument, s.begin(prefix ++ "comptime { n += 1; } return n; }", "start"));
}

test "global edits relink initial bytes and recompile only users of a changed type" {
    const gpa = testing.allocator;
    var s = Session.init(gpa);
    defer s.deinit();
    const body =
        \\fn bump() void { count += 3; }
        \\fn read() usize { return count; }
        \\export fn main() usize {
        \\    const before = read();
        \\    bump();
        \\    bump();
        \\    return before + read();
        \\}
    ;
    for ([_]struct { [:0]const u8, usize, []const u8 }{
        .{ "var count: u8 = 0;" ++ body, 0, "" },
        .{ "var count: u8 = 17;" ++ body, 3, "\x11" },
        .{ "var count: u16 = 510;" ++ body, 1, "\xfe\x01" },
        .{ "var count: u16 = undefined;" ++ body, 3, "\xaa\xaa" },
    }) |case| {
        const image = try s.compile(case[0], "main");
        defer gpa.free(image);
        try testing.expectEqual(case[1], s.committed.?.reused);
        const data = s.committed.?.data.values();
        try testing.expectEqual(1, data.len);
        if (case[2].len == 0) {
            try testing.expectEqual(.bss, data[0].kind);
            try testing.expectEqual(1, data[0].bss_size);
            if (tests.native) try tests.execute(image, .{ .exited = 6 });
        } else try testing.expectEqual(.data, data[0].kind);
        try testing.expectEqualSlices(u8, case[2], data[0].bytes);
        try tests.compareFresh(gpa, case[0], "main", image);
    }
    try testing.expectError(error.OutOfRange, s.compile("var count: u16 = 65536;" ++ body, "main"));
    try testing.expectError(error.NarrowingReturn, s.compile("var count: i16 = 510;" ++ body, "main"));
    gpa.free(try s.compile("var count: u16 = 3;" ++ body, "main"));
    try testing.expectEqual(3, s.committed.?.reused);
}

test "record globals keep one address per declaration and relink defaults across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const methods =
        \\    fn bump(self: *Counter) void { self.n += self.step; }
        \\    fn address(self: *const Counter) usize { return @intFromPtr(self); }
        \\};
    ;
    const body =
        \\var b = Counter{};
        \\fn add(p: *Counter) void { p.bump(); }
        \\export fn start() u8 {
        \\    const p = &a;
        \\    const old = a;
        \\    a.bump();
        \\    add(&a);
        \\    p.n += 4;
        \\    b.n += 2;
        \\    if (p != &a) return 0;
        \\    if (a.address() != @intFromPtr(&a)) return 1;
        \\    if (a.address() == b.address()) return 2;
        \\    return @intCast(a.n + old.n + b.n);
        \\}
    ;
    // a advances twice by step and once by four. The snapshot keeps its
    // initial value and b advances from seven to nine independently.
    inline for (.{
        .{ "3", "u16", "var a: Counter = .{ .n = 11 };", 41, 0 },
        .{ "3", "u16", "var a: Counter = .{ .n = 13 };", 45, 4 },
        .{ "5", "u16", "var a: Counter = .{ .n = 13 };", 49, 4 },
        .{ "5", "u32", "var a: Counter = .{ .n = 13 };", 49, 0 },
        .{ "5", "u32", "var a = Counter{ .n = 11, .step = 6 };", 47, 4 },
        .{ "5", "u32", "var a: Counter = .{};", 37, 4 },
    }) |case| {
        const source = "const Counter = struct { step: u8 = " ++ case[0] ++ ", n: " ++ case[1] ++ " = 7," ++ methods ++ case[2] ++ body;
        try tests.checkSource(&s, source, "start", case[3]);
        try testing.expectEqual(2, s.committed.?.data.count());
        try testing.expectEqual(case[4], s.committed.?.reused);
    }
}

test "record assignment updates existing field pointers" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const body =
        \\var a: R = .{ .x = -2 };
        \\var b: R = undefined;
        \\export fn start() u8 {
        \\    const x = &a.x;
        \\    b = a;
        \\    a = .{ .x = 11 };
        \\    const first = x.*;
        \\    a = .{};
        \\    if (!a.flag) return 0;
        \\    return @intCast(first + x.* + b.x);
        \\}
    ;
    try tests.checkSource(&s, "const R = struct { flag: bool = true, x: i8 = -3 };" ++ body, "start", 6);
}

test "relinking checks even overridden record defaults and preserves the last good revision" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const read = "export fn start() u8 { return a.x; }";
    const body = "var a: R = .{ .x = 9 };" ++ read;
    const good = "const R = struct { x: u8 = 3 };" ++ body;
    try tests.checkSource(&s, good, "start", 9);
    try testing.expectError(error.OutOfRange, s.compile("const R = struct { x: u8 = 256 };" ++ body, "start"));
    try testing.expectError(error.MissingMember, s.compile("const R = struct { x: u8 }; var a: R = .{};" ++ read, "start"));
    try testing.expectError(error.TypeMismatch, s.compile("const R = struct { x: u8 }; const T = struct { x: u8 }; var a: R = T{ .x = 1 };" ++ read, "start"));
    try tests.checkSource(&s, good, "start", 9);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "qualified and lexical stores share the declaring namespace across alias edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const A = struct {
        \\    var n: u16 = 5;
        \\    fn inc() void { n += 3; }
        \\};
        \\const B = struct { var n: u16 = 9; };
        \\const Selected =
    ;
    const body =
        \\export fn start() u16 {
        \\    Selected.n *= 2;
        \\    A.inc();
        \\    return A.n * 10 + B.n;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ " A;" ++ body, "start", 139);
    try tests.checkSource(&s, prefix ++ " B;" ++ body, "start", 98);
    try testing.expectEqual(2, s.committed.?.data.count());
    try testing.expectEqual(2, s.committed.?.reused);
    try tests.checkSource(&s, prefix ++ " A;" ++ body, "start", 139);
}

test "a file record singleton copies a named initializer and relinks its opaque context" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\const Threaded = @This();
        \\busy_count: usize = 0,
        \\join_requested: bool = false,
        \\context: *anyopaque,
        \\var storage: u32 = 0;
        \\var other: u32 = 7;
        \\pub const init_single_threaded: Threaded = .{ .busy_count = 17, .context = &
    ;
    const body =
        \\ };
        \\var global_single_threaded_instance: Threaded = .init_single_threaded;
        \\pub const global_single_threaded: *Threaded = &global_single_threaded_instance;
        \\export fn start() usize {
        \\    const t = global_single_threaded;
        \\    t.busy_count += 25;
        \\    if (@intFromPtr(t.context) != @intFromPtr(&storage)) return 1;
        \\    return global_single_threaded.busy_count;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ "storage" ++ body, "start", 42);
    try tests.checkSource(&s, prefix ++ "other" ++ body, "start", 1);
    try testing.expectEqual(1, s.committed.?.reused);
}

test "global record edges follow edits independently of text reuse" {
    // Zig's own layout is the oracle. The initializer reverses both pointers,
    // and the backing cell is reachable only by following a relocation.
    const Model = struct {
        n: u8,
        next: *Self,
        prev: *const Self,

        const Self = @This();
    };
    const prefix =
        \\const Cell = struct { n: u8, next: *@This(), prev: *const @This() };
        \\pub const handle: *Cell = &a;
        \\export fn start() u8 {
        \\    const p = handle;
        \\    p.next.n = 25;
        \\    return handle.n + p.next.n;
        \\}
        \\var a: Cell = .{ .prev = &a, .n = 17, .next = &
    ;
    const other = "b }; var b: Cell = .{ .n = 9, .prev = &b, .next = &a };";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    try tests.checkSource(&s, prefix ++ "a };", "start", 50);
    try testing.expectEqual(1, s.committed.?.data.count());
    try tests.checkSource(&s, prefix ++ other, "start", 42);
    const snapshot = s.committed.?;
    try testing.expectEqual(1, snapshot.reused);
    try testing.expectEqual(2, snapshot.data.count());
    for ([_][]const u8{ "root.zig:a", "root.zig:b" }, 0..) |name, i| {
        const atom = snapshot.data.get(name).?;
        try testing.expectEqual(@sizeOf(Model), atom.bytes.len);
        try testing.expectEqual(@alignOf(Model), atom.alignment);
        try testing.expectEqual(@as(u8, if (i == 0) 17 else 9), atom.bytes[@offsetOf(Model, "n")]);
        try testing.expectEqual(2, atom.pointers.len);
        const offsets = [_]usize{ @offsetOf(Model, "next"), @offsetOf(Model, "prev") };
        const targets = [_][]const u8{ if (i == 0) "root.zig:b" else "root.zig:a", name };
        for (atom.pointers, offsets, targets) |ptr, offset, target| {
            try testing.expectEqual(offset, ptr.offset);
            try testing.expectEqualStrings(target, ptr.target);
            try testing.expectEqual(.abs64, ptr.encoding);
            try testing.expectEqual(0, ptr.target_offset);
        }
    }
    try testing.expectError(error.MissingMember, s.begin(prefix ++ "b }; var b: Cell = .{ .next = &a, .n = 1 };", "start"));
    try testing.expectError(error.Lowering, s.begin(prefix ++ "b };", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "b }; const b: Cell = undefined;", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "b }; var b: u8 = 0;", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "b }; const Other = struct { n: u8, next: *@This(), prev: *const @This() }; var b: Other = undefined;", "start"));
    try testing.expectEqual(2, s.committed.?.data.count());
    try tests.checkSource(&s, prefix ++ "a };", "start", 50);
    try testing.expectEqual(1, s.committed.?.reused);
    try testing.expectEqual(1, s.committed.?.data.count());
}

test "local static cycles preserve identity through writes and read-only edges" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const source =
        \\export fn start() u8 {
        \\    const S = struct {
        \\        other: *@This(), x: u8,
        \\        var a: @This() = .{ .other = &b, .x = undefined };
        \\        var b: @This() = .{ .other = &a, .x = undefined };
        \\    };
        \\    const T = struct {
        \\        other: *const @This(), x: u8,
        \\        const a: @This() = .{ .other = &a, .x = 2 };
        \\    };
        \\    S.a.other.x = 13;
        \\    S.a.other.other.x = 27;
        \\    if (S.b.other != &S.a or T.a.other != &T.a) return 0;
        \\    return S.b.x + S.a.x + T.a.other.x;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
    const image = try s.compile("const unused = 42;\n" ++ source, "start");
    defer testing.allocator.free(image);
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.compareFresh(testing.allocator, "const unused = 42;\n" ++ source, "start", image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "static pointers rebind the same global cells across edits" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const prefix =
        \\var a: u32 = 7;
        \\var b: u32 = 7;
        \\const p: *u32 = &a;
        \\const q: ?*const u32 =
    ;
    const body =
        \\export fn start() u32 {
        \\    p.* = 13;
        \\    if (q == null) return 42;
        \\    if (p == q.?) return q.?.*;
        \\    return a + q.?.*;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ " &a;" ++ body, "start", 13);
    try testing.expectEqual(1, s.committed.?.data.count());
    try tests.checkSource(&s, prefix ++ " &b;" ++ body, "start", 20);
    try testing.expectEqual(2, s.committed.?.data.count());
    try testing.expectEqual(1, s.committed.?.reused);
    try tests.checkSource(&s, prefix ++ " null;" ++ body, "start", 42);
    try tests.checkSource(&s, prefix ++ " &a;" ++ body, "start", 13);
}

test "an imported pointer names its defining file's storage and retains its access checks on replay" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const root =
        \\const lib = @import("lib.zig");
        \\var n: u16 = 9;
        \\fn bump(p: *u16) void { p.* += 3; }
        \\export fn start() u16 {
        \\    if (lib.p == &n) return 0;
        \\    bump(lib.p);
        \\    return lib.p.* + n;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "lib.zig", .bytes = "var n: u16 = 5; pub const p = &n;" },
    };
    try tests.checkFiles(&s, &files, "start", 17);
    files[1].bytes = "var n: u16 = 510; pub const p: *u16 = &n;";
    try tests.checkFiles(&s, &files, "start", 522);
    try testing.expectEqual(2, s.committed.?.reused);
    inline for (.{ "*const u16", "?*u16", "*i16" }) |ty| {
        files[1].bytes = "var n: u16 = 5; pub const p: " ++ ty ++ " = &n;";
        try testing.expectError(error.TypeMismatch, s.compileFiles(&files, "start"));
    }
}

test "signed global stores in a loop and a callee share storage" {
    var s = Session.init(testing.allocator);
    defer s.deinit();
    const image = try s.compile(
        \\var n: i16 = -12;
        \\fn inc() void { n = n + 1; }
        \\export fn main() u8 {
        \\    var i: u8 = 0;
        \\    while (i < 3) : (i += 1) { n += 3; }
        \\    inc();
        \\    if (n == -2) return 42;
        \\    return 0;
        \\}
    , "main");
    defer testing.allocator.free(image);
    try testing.expectEqualSlices(u8, "\xf4\xff", s.committed.?.data.values()[0].bytes);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}
