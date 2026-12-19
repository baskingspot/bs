const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;

const memory = @import("memory");

const mapLeaf = @import("numeric_tests.zig").mapLeaf;
const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "cmpxchg distinguishes present zero from success and commits discarded exchanges" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var x: i32 = 0;
        \\    const old = @cmpxchgWeak(i32, &x, 7, 21, .acquire, .monotonic);
        \\    if (old.? != 0 or x != 0) return 1;
        \\    if (@cmpxchgStrong(i32, &x, 0, -1, .acq_rel, .acquire) != null) return 2;
        \\    _ = @cmpxchgStrong(i32, &x, -1, 42, .release, .monotonic);
        \\    return @intCast(x);
        \\}
    , "start", 42);
}

test "packed exchanges return the old record on mismatch and null on success" {
    var s = Session.init(gpa);
    defer s.deinit();
    const files = [_]Session.Source{
        .{ .path = "root.zig", .bytes =
        \\const M = extern struct {
        \\    state: @import("cell.zig").Cell(State),
        \\    const State = packed struct(u32) { a: u16, b: u16 };
        \\};
        \\fn run(m: *M) u32 {
        \\    const zero = M.State{ .a = 0, .b = 0 };
        \\    const next = M.State{ .a = 17, .b = 3 };
        \\    const first = m.state.exchange(next, zero, true) orelse return 1;
        \\    if (first.a != 0 or first.b != 0) return 2;
        \\    if (m.state.exchange(zero, next, false) != null) return 3;
        \\    const last = m.state.exchange(zero, zero, true) orelse return 4;
        \\    return last.a - last.b;
        \\}
        \\export fn start() u32 {
        \\    var m: M = undefined;
        \\    @memset(@as([*]u8, @ptrCast(&m))[0..4], 0);
        \\    return run(&m);
        \\}
        },
        .{ .path = "cell.zig", .bytes =
        \\pub fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub inline fn exchange(c: *Self, old: T, new: T, comptime weak: bool) ?T {
        \\            if (weak) return @cmpxchgWeak(T, &c.raw, old, new, .release, .monotonic);
        \\            return @cmpxchgStrong(T, &c.raw, old, new, .release, .monotonic);
        \\        }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 14);
}

test "cmpxchg compares addresses and writes back the replacement pointer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var a: u8 = 7;
        \\    var b: u8 = 7;
        \\    var p: *u8 = &a;
        \\    if (@cmpxchgWeak(*u8, &p, &b, &b, .seq_cst, .seq_cst).? != &a) return 1;
        \\    if (@cmpxchgStrong(*u8, &p, &a, &b, .seq_cst, .seq_cst) != null) return 2;
        \\    p.* = 35;
        \\    if (a != 7) return 3;
        \\    return b;
        \\}
    , "start", 35);
}

test "discarded cmpxchg observes the current global initializer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\export fn start() u32 {
        \\    _ = @cmpxchgStrong(u32, &x, 1234, 42, .acquire, .monotonic);
        \\    return x;
        \\}
        \\var x = @as(u32,
    ;
    try tests.checkSource(&s, source ++ "1234);", "start", 42);
    try tests.checkSource(&s, source ++ "1235);", "start", 1235);
}

test "atomic effects alias ordinary accesses and return the old value at runtime and comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\comptime {
        \\    var n = @as(u32, 1);
        \\    @atomicStore(u32, &n, 3, .release);
        \\    n += 1;
        \\    if (@atomicLoad(u32, &n, .acquire) != 4) unreachable;
        \\}
        \\fn store(p: *u8) void { return @atomicStore(u8, p, 254, .seq_cst); }
        \\fn run() u8 {
        \\    var x: u8 = 12;
        \\    store(&x);
        \\    const old = @atomicRmw(u8, &x, .Add, 5, .acq_rel);
        \\    if (old != 254 or x != 3) return 1;
        \\    _ = @atomicRmw(u8, &x, .Sub, 5, .release);
        \\    if (@atomicLoad(u8, &x, .acquire) != 254) return 2;
        \\    if (@atomicRmw(u8, &x, .Xchg, 21, .monotonic) != 254) return 3;
        \\    if (@atomicRmw(u8, &x, .Nand, 7, .release) != 21 or x != 250) return 4;
        \\    _ = @atomicRmw(u8, &x, .Min, 21, .seq_cst);
        \\    return x;
        \\}
        \\export fn start() u8 { return run() + (comptime run()); }
    , "start", 42);
}

test "atomic exchange keeps the logical type across storage widths" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime T: type, a: T, b: T) u8 {
        \\    var x: T = b;
        \\    @atomicStore(T, &x, a, .release);
        \\    if (x != a or @atomicLoad(T, &x, .acquire) != a) return 1;
        \\    if (@atomicRmw(T, &x, .Xchg, b, .seq_cst) != a) return 2;
        \\    if (@cmpxchgStrong(T, &x, b, a, .seq_cst, .seq_cst) != null) return 3;
        \\    if (@sizeOf(T) != 0) {
        \\        if (@cmpxchgStrong(T, &x, b, b, .seq_cst, .seq_cst).? != a) return 4;
        \\    }
        \\    return 7;
        \\}
        \\export fn start() u8 {
        \\    return check(bool, false, true) + check(u0, 0, 0) + check(u1, 1, 0) +
        \\        check(i4, -8, -1) + check(i15, -16384, 1) + check(u24, 0xffffff, 2) +
        \\        check(enum(u19) { a = 524287, b = 3 }, .a, .b);
        \\}
    , "start", 49);
}

test "atomic packed locals exchange the whole backing integer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check(comptime T: type, a: T, b: T) u8 {
        \\    const U = @typeInfo(T).@"struct".backing_integer.?;
        \\    var x: T = b;
        \\    @atomicStore(T, &x, a, .release);
        \\    if (@as(U, @bitCast(@atomicLoad(T, &x, .acquire))) != 0x80001) return 1;
        \\    if (@as(U, @bitCast(@atomicRmw(T, &x, .Xchg, b, .seq_cst))) != 0x80001) return 2;
        \\    if (@cmpxchgStrong(T, &x, b, a, .seq_cst, .seq_cst) != null) return 3;
        \\    const old = @cmpxchgStrong(T, &x, b, b, .seq_cst, .seq_cst).?;
        \\    if (@as(U, @bitCast(old)) != 0x80001) return 4;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    return check(packed struct { n: u19, flag: bool }, .{ .n = 1, .flag = true }, .{ .n = 3, .flag = false });
        \\}
    , "start", 42);
}

test "atomic enum exchanges share storage with ordinary accesses and preserve the tag" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const E = enum(u16) { a = 0, b = 500, c = 65535 };
        \\fn run() u8 {
        \\    var x: E align(4) = .b;
        \\    if (@atomicRmw(E, &x, .Xchg, .c, .seq_cst) != .b or x != .c) return 1;
        \\    x = .a;
        \\    if (@cmpxchgStrong(E, &x, .b, .c, .acq_rel, .acquire).? != .a) return 2;
        \\    if (@cmpxchgStrong(E, &x, .a, .b, .seq_cst, .seq_cst) != null or x != .b) return 3;
        \\    @atomicStore(E, &x, .c, .release);
        \\    if (@atomicLoad(E, &x, .acquire) != .c) return 4;
        \\    return 21;
        \\}
        \\export fn start() u8 { return run() + (comptime run()); }
    , "start", 42);
    const prefix = "const E = enum(u16) { a, b }; const F = enum(u16) { a, b }; export fn start() u8 { ";
    inline for (.{
        "var x = E.a; _ = @atomicLoad(F, &x, .monotonic);",
        "var x = E.a; @atomicStore(F, &x, .b, .release);",
        "var x = E.a; _ = @atomicRmw(E, &x, .Add, .b, .seq_cst);",
        "var x = E.a; _ = @cmpxchgStrong(E, &x, .a, @as(F, .b), .seq_cst, .seq_cst);",
        "var x align(1) = E.a; @atomicStore(E, &x, .b, .release);",
    }) |bad| try testing.expectError(error.TypeMismatch, s.begin(prefix ++ bad ++ " return 0; }", "start"));
}

test "atomic loads of optional callbacks preserve the checked pointer and null" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Id = enum(u32) { first, second };
        \\const Out = extern struct { n: usize };
        \\const Callback = *align(1) const fn (Id, *Out) callconv(.c) usize;
        \\fn read(id: Id, out: *Out) callconv(.c) usize { return if (id == .second) out.n else 0; }
        \\export fn start() usize {
        \\    var out: Out = .{ .n = 37 };
        \\    const ptr = @atomicLoad(?Callback, &slot, .unordered);
        \\    if (ptr) |f| return f(.second, &out);
        \\    return 19;
        \\}
        \\var slot: ?Callback =
    ;
    try tests.checkSource(&s, prefix ++ "&read;", "start", 37);
    try tests.checkSource(&s, prefix ++ "null;", "start", 19);

    const types =
        \\const F = *const fn (usize) usize;
        \\const G = *const fn (u32) usize;
        \\const C = *const fn (usize) callconv(.c) usize;
        \\var slot: ?F
    ;
    const load = " = null; export fn start() u8 { _ = @atomicLoad(";
    const end = "); return 0; }";
    const equivalent = types ++ load ++ "?Alias, &slot, .acquire" ++ end ++ "const Alias = *const fn (";
    try tests.checkSource(&s, equivalent ++ "usize) usize;", "start", 0);
    try testing.expectError(error.TypeMismatch, s.begin(equivalent ++ "u32) usize;", "start"));
    inline for (.{ "?G", "?C", "F", "usize", "u32" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(types ++ load ++ ty ++ ", &slot, .acquire" ++ end, "start"));
    }
    inline for (.{ "release", "acq_rel" }) |order| {
        try testing.expectError(error.TypeMismatch, s.begin(types ++ load ++ "?F, &slot, ." ++ order ++ end, "start"));
    }
    try tests.checkSource(&s, types ++ " align(8)" ++ load ++ "?F, &slot, .seq_cst" ++ end, "start", 0);
    try testing.expectError(error.TypeMismatch, s.begin(types ++ " align(4)" ++ load ++ "?F, &slot, .seq_cst" ++ end, "start"));
}

test "atomic stores publish nullable callback addresses with the requested order" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const F = *align(1) const fn (usize) callconv(.c) usize;
        \\const G = *align(1) const fn (u32) callconv(.c) usize;
        \\var slot: ?F = null;
        \\fn add(x: usize) callconv(.c) usize { return x + 7; }
        \\fn publish(address: usize) usize {
        \\    const ptr: ?F = @ptrFromInt(address);
        \\    @atomicStore(?F, &slot, ptr, .monotonic);
        \\    if (ptr) |f| return f(4);
        \\    return 5;
        \\}
        \\export fn start() usize {
    ;
    try tests.checkSource(&s, prefix ++
        \\    if (publish(@intFromPtr(&add)) != 11) return 1;
        \\    const f = @atomicLoad(?F, &slot, .acquire).?;
        \\    if (publish(0) != 5 or @atomicLoad(?F, &slot, .unordered) != null) return 2;
        \\    @atomicStore(?F, &slot, &add, .release);
        \\    if (slot.? != f) return 3;
        \\    @atomicStore(?F, &slot, null, .seq_cst);
        \\    if (slot != null) return 4;
        \\    @atomicStore(?F, &slot, f, .unordered);
        \\    return slot.?(36);
        \\}
    , "start", 43);
    inline for (.{ "?F, &slot, null, .acquire", "?F, &slot, null, .acq_rel", "?G, &slot, null, .release", "usize, &slot, 0, .monotonic" }) |args| {
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@atomicStore(" ++ args ++ "); return 0; }", "start"));
    }
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "const wrong: ?G = null; @atomicStore(?F, &slot, wrong, .release); return 0; }", "start"));
}

test "atomic order restrictions and pointer identity" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{
        "var x: bool = true; _ = @atomicLoad(u8, &x, .acquire);",
        "var x: bool = true; @atomicStore(u8, &x, 1, .release);",
        "var x: bool = true; _ = @atomicRmw(bool, &x, .Add, false, .seq_cst);",
        "var x: u5 = 0; _ = @cmpxchgStrong(u8, &x, 0, 1, .seq_cst, .seq_cst);",
        "var x: u0 = 0; @atomicStore(u0, &x, 0, .acquire);",
        "var x: u24 align(1) = 1; @atomicStore(u24, &x, 2, .release);",
        "var x: A = .{ .a = 1 }; _ = @atomicLoad(B, &x, .acquire);",
    }) |bad| {
        const types = "const A = packed struct { a: u5 }; const B = packed struct { a: u5 }; ";
        try testing.expectError(error.TypeMismatch, s.begin(types ++ "export fn start() u8 { " ++ bad ++ " return 0; }", "start"));
    }
    inline for (.{
        .{ "_ = @atomicLoad(u32, &x, .", "release" },
        .{ "_ = @atomicLoad(u32, &x, .", "acq_rel" },
        .{ "@atomicStore(u32, &x, 1, .", "acquire" },
        .{ "@atomicStore(u32, &x, 1, .", "acq_rel" },
        .{ "_ = @atomicRmw(u32, &x, .Add, 1, .", "unordered" },
        .{ "_ = @atomicRmw(u32, &x, .Nand, 1, .", "unordered" },
        .{ "_ = @cmpxchgStrong(u32, &x, 0, 1, .", "unordered, .monotonic" },
        .{ "_ = @cmpxchgWeak(u32, &x, 0, 1, .monotonic, .", "unordered" },
        .{ "_ = @cmpxchgStrong(u32, &x, 0, 1, .monotonic, .", "acquire" },
        .{ "_ = @cmpxchgWeak(u32, &x, 0, 1, .seq_cst, .", "release" },
        .{ "_ = @cmpxchgStrong(u32, &x, 0, 1, .seq_cst, .", "acq_rel" },
    }) |bad| {
        const prefix = "export fn start() u32 { var x: u32 = 0; " ++ bad[0];
        try testing.expectError(error.TypeMismatch, s.begin(prefix ++ bad[1] ++ "); return x; }", "start"));
        try testing.expectEqual(prefix.len + 1, s.diagnostic.?.location.column);
    }
    inline for (.{
        "_ = @atomicLoad(i32, &x, .monotonic);",
        "@atomicStore(u16, &x, 1, .monotonic);",
        "_ = @atomicRmw(i32, &x, .Sub, 1, .monotonic);",
        "@atomicStore(u32, &y, 1, .seq_cst);",
        "_ = @atomicRmw(u32, &y, .Xchg, 1, .seq_cst);",
        "_ = @cmpxchgStrong(u32, &y, 2, 3, .seq_cst, .seq_cst);",
        "_ = @cmpxchgWeak(i32, &x, 1, 3, .seq_cst, .seq_cst);",
    }) |bad| {
        const src = "export fn start() u32 { var x: u32 = 0; x += 1; const y: u32 = 2; " ++ bad ++ " return x + y; }";
        try testing.expectError(error.TypeMismatch, s.begin(src, "start"));
    }
}

test "sequential stores fence later loads and discarded fetches stay locked" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(
        \\export fn start() u32 {
        \\    var x: u32 = 0;
        \\    @atomicStore(u32, &x, 3, .release);
        \\    @atomicStore(u32, &x, 5, .seq_cst);
        \\    _ = @atomicRmw(u32, &x, .Add, 7, .monotonic);
        \\    _ = @cmpxchgStrong(u32, &x, 12, 13, .monotonic, .monotonic);
        \\    _ = @atomicRmw(u32, &x, .Nand, 7, .monotonic);
        \\    _ = @atomicRmw(u32, &x, .Max, 0, .release);
        \\    return @atomicLoad(u32, &x, .seq_cst);
        \\}
    , "start");
    defer gpa.free(image);
    try testing.expectEqual(1, std.mem.count(u8, image, "\x89\x01\x0f\xae\xf0")); // mov [rcx], eax; mfence
    try testing.expectEqual(1, std.mem.count(u8, image, "\xf0\x0f\xc1\x01")); // lock xadd [rcx], eax
    try testing.expectEqual(3, std.mem.count(u8, image, "\xf0\x0f\xb1\x11")); // lock cmpxchg [rcx], edx
    // Both retry edges must restore the operand before recomputing the candidate.
    const retry = "\xf0\x0f\xb1\x11\x75";
    var start: usize = 0;
    for (0..2) |_| {
        const offset = (std.mem.findPos(u8, image, start, retry) orelse return error.MissingRetry) + retry.len;
        const displacement: i8 = @bitCast(image[offset]);
        try testing.expect(displacement < 0);
        start = offset + 1;
        const target = start - @abs(displacement);
        try testing.expectEqualSlices(u8, "\x4c\x89\xd2", image[target..][0..3]); // mov rdx, r10
    }
}

test "float RMW requires matching types, arithmetic or exchange, and at least monotonic ordering" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{
        "f32, &x, .Add, 1, .unordered",
        "f32, &x, .And, 1, .monotonic",
        "f64, &x, .Sub, 1, .monotonic",
        "u32, &x, .Xchg, 1, .monotonic",
    }) |args| {
        try testing.expectError(error.TypeMismatch, s.begin("export fn start() u8 { var x: f32 = 0; _ = @atomicRmw(" ++ args ++ "); return 0; }", "start"));
    }
}

test "comptime atomic extrema ignore a lone NaN and take the right zero" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn check() u8 {
        \\    var x: f32 = 0;
        \\    const nan: f32 = @bitCast(@as(u32, 0x7fc00001));
        \\    _ = @atomicRmw(f32, &x, .Min, nan, .seq_cst);
        \\    const old = @atomicRmw(f32, &x, .Max, -0.0, .seq_cst);
        \\    if (@as(u32, @bitCast(old)) != 0) return 1;
        \\    if (@as(u32, @bitCast(x)) != 0x80000000) return 2;
        \\    return 42;
        \\}
        \\export fn start() u8 { return comptime check(); }
    , "start", 42);
}

test "float fetches return the original bits and commit Zig Debug's candidate" {
    inline for (.{ f32, f64 }) |F| {
        inline for (.{ .Xchg, .Add, .Sub, .Min, .Max }) |op| try floatFetch(F, op);
    }
}

fn floatFetch(comptime F: type, comptime op: std.lang.AtomicRmwOp) !void {
    const U = @Int(.unsigned, @bitSizeOf(F));
    const ty = @typeName(F);
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply("export fn step(p: *" ++ @typeName(U) ++ ", v: " ++ ty ++ ") " ++ ty ++
        " { var x: " ++ ty ++ " = @bitCast(p.*); const old = @atomicRmw(" ++ ty ++ ", &x, ." ++ @tagName(op) ++
        ", v, .seq_cst); p.* = @bitCast(x); return old; }"));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const replay = try job.input.prepareReplay();
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    var cells: [16]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const ptr = try mem.alloc(@sizeOf(F), @sizeOf(F));
    const page = if (tests.native) try mapLeaf(job) else undefined;
    defer if (tests.native) std.posix.munmap(page);
    const step: *const fn (*U, F) callconv(.c) F = if (tests.native) @ptrCast(page.ptr) else undefined;
    const edges = [_]F{ 0, -0.0, -3.5, 2.25, std.math.inf(F), std.math.nan(F), -std.math.snan(F) };
    for (edges) |x| for (edges) |v| {
        var oracle = x;
        const old: U = @bitCast(@atomicRmw(F, &oracle, op, v, .seq_cst));
        const next: U = @bitCast(oracle);
        try testing.expectEqual(@as(U, @bitCast(x)), old);
        var frame = mem;
        try frame.store(ptr, @sizeOf(F), old);
        try testing.expectEqual(old, try replay.executeMemory(&.{ ptr, @as(U, @bitCast(v)) }, &.{}, scratch, 8, &frame, &.{}));
        try testing.expectEqual(next, try frame.load(ptr, @sizeOf(F)));
        if (tests.native) {
            var actual = old;
            try testing.expectEqual(old, @as(U, @bitCast(step(&actual, v))));
            try testing.expectEqual(next, actual);
        }
    };
    if (tests.native and op != .Xchg) {
        const cas = if (F == f32) "\xf0\x0f\xb1\x11" else "\xf0\x48\x0f\xb1\x11";
        try testing.expectEqual(1, std.mem.count(u8, page, cas));
        // Simulate a competing writer deterministically: replace only the first
        // load with xor eax,eax, leaving the CAS and its retry path untouched.
        const load = if (F == f32) "\x8b\x00" else "\x48\x8b\x00";
        const at = (std.mem.find(u8, page, "\x48\x89\xc8" ++ load) orelse return error.MissingLoad) + 3;
        try std.process.protectMemory(page, .{ .read = true, .write = true });
        @memcpy(page[at..][0..load.len], if (F == f32) "\x31\xc0" else "\x31\xc0\x90");
        try std.process.protectMemory(page, .{ .read = true, .execute = true });
        var oracle: F = if (op == .Min) -7 else 7;
        var actual: U = @bitCast(oracle);
        try testing.expectEqual(@atomicRmw(F, &oracle, op, 2, .seq_cst), step(&actual, 2));
        try testing.expectEqual(@as(U, @bitCast(oracle)), actual);
    }
}

test "mixed atomic histories agree with Zig Debug and leave neighbors intact" {
    inline for (.{ u8, i8, u16, i16, u32, i32, u64, i64 }) |T| try history(T);
}

fn history(comptime T: type) !void {
    const U = @Int(.unsigned, @bitSizeOf(T));
    const ty = @typeName(T);
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        "export fn step(p: *" ++ ty ++ ", v: " ++ ty ++ ", op: u8, want: " ++ ty ++ ") " ++ ty ++ " {" ++
            "if (op == 0) return @atomicLoad(" ++ ty ++ ", p, .unordered);" ++
            "if (op == 1) { @atomicStore(" ++ ty ++ ", p, v, .release); return p.*; }" ++
            "if (op == 2) return @atomicRmw(" ++ ty ++ ", p, .Xchg, v, .seq_cst);" ++
            "if (op == 3) return @atomicRmw(" ++ ty ++ ", p, .Add, v, .monotonic);" ++
            "if (op == 4) return @atomicRmw(" ++ ty ++ ", p, .Sub, v, .acquire);" ++
            "if (op == 6) return @atomicRmw(" ++ ty ++ ", p, .And, v, .release);" ++
            "if (op == 7) return @atomicRmw(" ++ ty ++ ", p, .Nand, v, .acq_rel);" ++
            "if (op == 8) return @atomicRmw(" ++ ty ++ ", p, .Or, v, .monotonic);" ++
            "if (op == 9) return @atomicRmw(" ++ ty ++ ", p, .Xor, v, .acquire);" ++
            "if (op == 10) return @atomicRmw(" ++ ty ++ ", p, .Min, v, .seq_cst);" ++
            "if (op == 11) return @atomicRmw(" ++ ty ++ ", p, .Max, v, .release);" ++
            "return @cmpxchgStrong(" ++ ty ++ ", p, want, v, .acq_rel, .acquire) orelse v; }",
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const replay = try job.input.prepareReplay();
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    const page = if (tests.native) try mapLeaf(job) else undefined;
    defer if (tests.native) std.posix.munmap(page);
    var cells: [@sizeOf(T)]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const ptr = try mem.alloc(cells.len, cells.len);
    for (2..12) |op| try testing.expectError(error.Uninitialized, replay.executeMemory(&.{ ptr, 42, op, 0 }, &.{}, scratch, 32, &mem, &.{}));
    try testing.expectError(error.Uninitialized, mem.load(ptr, cells.len));
    // Unlike an RMW, a store can initialize an unobserved cell.
    try testing.expectEqual(0, try replay.executeMemory(&.{ ptr, 0, 1, 0 }, &.{}, scratch, 16, &mem, &.{}));
    var model: T = 0;
    var oracle: T = 0;
    var actual = [_]T{ 17, 0, 29 };
    var random = std.Random.DefaultPrng.init(0xb52);
    for (0..512) |i| {
        const op: u8 = if (i == 0) 4 else random.random().uintLessThan(u8, 12);
        const bits: U = if (i == 0) 1 << (@bitSizeOf(T) - 1) else random.random().int(U);
        const v: T = @bitCast(bits);
        const want = if (i % 2 == 0) model else ~model;
        const expected = if (op == 1 or (op == 5 and model == want)) v else model;
        model = switch (op) {
            0 => model,
            1, 2 => v,
            3 => model +% v,
            4 => model -% v,
            5 => if (model == want) v else model,
            6 => model & v,
            7 => ~model | ~v,
            8 => model | v,
            9 => model ^ v,
            10 => @min(model, v),
            11 => @max(model, v),
            else => unreachable,
        };
        const observed = switch (op) {
            0 => @atomicLoad(T, &oracle, .unordered),
            1 => blk: {
                @atomicStore(T, &oracle, v, .release);
                break :blk oracle;
            },
            2 => @atomicRmw(T, &oracle, .Xchg, v, .seq_cst),
            3 => @atomicRmw(T, &oracle, .Add, v, .monotonic),
            4 => @atomicRmw(T, &oracle, .Sub, v, .acquire),
            5 => @cmpxchgStrong(T, &oracle, want, v, .acq_rel, .acquire) orelse v,
            6 => @atomicRmw(T, &oracle, .And, v, .release),
            7 => @atomicRmw(T, &oracle, .Nand, v, .acq_rel),
            8 => @atomicRmw(T, &oracle, .Or, v, .monotonic),
            9 => @atomicRmw(T, &oracle, .Xor, v, .acquire),
            10 => @atomicRmw(T, &oracle, .Min, v, .seq_cst),
            11 => @atomicRmw(T, &oracle, .Max, v, .release),
            else => unreachable,
        };
        try testing.expectEqual(expected, observed);
        try testing.expectEqual(model, oracle);
        const old = try replay.executeMemory(&.{ ptr, bits, op, @as(U, @bitCast(want)) }, &.{}, scratch, 32, &mem, &.{});
        try testing.expectEqual(@as(U, @bitCast(expected)), old);
        try testing.expectEqual(@as(U, @bitCast(model)), try mem.load(ptr, cells.len));
        if (tests.native) {
            const step: *const fn (*T, T, u8, T) callconv(.c) T = @ptrCast(page.ptr);
            try testing.expectEqual(expected, step(&actual[1], v, op, want));
            try testing.expectEqualSlices(T, &.{ 17, model, 29 }, &actual);
        }
    }
}
