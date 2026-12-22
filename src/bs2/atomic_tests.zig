const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;

const memory = @import("memory");

const mapLeaf = @import("numeric_tests.zig").mapLeaf;
const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "global factory constructor preserves the enum tag for atomic loads" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Cell(T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn init(v: T) Self { return .{ .raw = v }; }
        \\        pub inline fn load(self: *const Self) T { return @atomicLoad(T, &self.raw, .acquire); }
        \\    };
        \\}
        \\const State = enum(u8) { idle, ready = 42 };
        \\var state = Cell(State).init(.ready);
        \\export fn start() u8 { return @intFromEnum(state.load()); }
    , "start", 42);
}

test "volatile pause emits the x86 spin hint" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile("export fn start() u8 { asm volatile (\"pause\"); return 42; }", "start");
    defer gpa.free(image);
    try testing.expectEqual(1, std.mem.count(u8, image, "\xf3\x90"));
}

test "an imported factory array splats a constructor in the field's namespace" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Slots = @import("slots.zig");
        \\const State = struct { s: Slots };
        \\fn init() State { return .{ .s = .{} }; }
        \\export fn start() u8 {
        \\    var state = init();
        \\    state.s.slots[1].raw = 28;
        \\    return @intCast(state.s.slots[1].raw + state.s.slots[0].raw);
        \\}
        },
        .{ .path = "slots.zig", .bytes =
        \\const lib = @import("cell.zig");
        \\const initial = 14;
        \\slots: [3]lib.Cell(usize) = @splat(.init(initial)),
        },
        .{ .path = "cell.zig", .bytes =
        \\pub fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn init(v: T) Self { return .{ .raw = v }; }
        \\    };
        \\}
        },
    }, "start", 42);
}

test "local counter passes itself to its final callback" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        fn init(v: T) @This() { return .{ .raw = v }; }
        \\        inline fn sub(p: *@This()) T { return @atomicRmw(T, &p.raw, .Sub, 1, .release); }
        \\        inline fn read(p: *const @This()) T { return @atomicLoad(T, &p.raw, .acquire); }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    const Counter = struct {
        \\        n: Cell(usize),
        \\        done: *const fn (*Self) void,
        \\        const Self = @This();
        \\        fn finish(c: *Self) void { c.n.raw = 42; }
        \\        fn dec(c: *Self) void {
        \\            if (c.n.sub() == 1) {
        \\                _ = c.n.read();
        \\                (c.done)(c);
        \\            }
        \\        }
        \\    };
        \\    var c: Counter = .{ .n = Cell(usize).init(1), .done = Counter.finish };
        \\    c.dec();
        \\    return @intCast(c.n.raw);
        \\}
    , "start", 42);
}

test "generic atomic exchange preserves the old and new field values" {
    const source =
        \\fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        fn init(v: T) Self { return .{ .raw = v }; }
        \\        inline fn change(self: *Self, v: T) T { return @atomicRmw(T, &self.raw, .Xchg, v, .seq_cst); }
        \\        inline fn read(self: *const Self) T { return @atomicLoad(T, &self.raw, .acquire); }
        \\    };
        \\}
        \\export fn start() u8 {
    ;
    inline for (.{
        "const E = enum(usize) { a, b }; var c = Cell(E).init(.b); if (c.change(.a) != .b or c.read() != .a) return 1;",
        "var c = Cell(f32).init(-2.5); if (c.change(4.5) != -2.5 or c.read() != 4.5) return 2;",
        "var c = Cell(bool).init(false); if (c.change(true) or !c.read()) return 3;",
        "var c = Cell(?*u8).init(null); if (c.change(@as(?*u8, @ptrFromInt(3))) != null or c.read() == null) return 4;",
    }) |body| {
        var s = Session.init(gpa);
        defer s.deinit();
        try tests.checkSource(&s, source ++ body ++ "return 42; }", "start", 42);
    }
}

test "atomic loads follow pointer fields in nested records" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = union { a: u32, b: u32 };
        \\const Queue = struct { head: *u32, flags: *u32, entries: []Entry };
        \\const Ring = struct { sq: Queue };
        \\fn read(self: *Ring) u32 {
        \\    const head = @atomicLoad(u32, self.sq.head, .acquire);
        \\    return head * 10 + @atomicLoad(u32, self.sq.flags, .unordered);
        \\}
        \\export fn start() u8 {
        \\    var a: u32 = 4;
        \\    var b: u32 = 2;
        \\    var ring: Ring = undefined;
        \\    ring.sq.head = &a;
        \\    ring.sq.flags = &b;
        \\    return @intCast(read(&ring));
        \\}
    , "start", 42);
}

test "nested packed keys follow a computed index width through atomic array access" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Types = struct {
        \\    fn Uint(comptime n: u16) type { return @Int(.unsigned, n); }
        \\};
        \\const Entry = packed struct(u32) {
        \\    used: bool, n: u31,
        \\    const Id = Types.Uint(
    ;
    const tail =
        \\);
        \\    const Rest = @Int(.unsigned, 8 - @bitSizeOf(Id));
        \\    const Key = packed struct(u8) { id: Id, other: Rest };
        \\};
        \\const Owner = struct {
        \\    const Cell = extern struct {
        \\        n: u8,
        \\        fn set(self: *Cell, key: Entry.Key) void { @atomicStore(u8, &self.n, @bitCast(key), .release); }
        \\    };
        \\    fn at(i: u8) *Owner.Cell { return &table.cells[i]; }
        \\};
        \\const Table = struct { cells: [8]Owner.Cell, entries: [8]Entry };
        \\var table: Table = .{ .cells = undefined, .entries = undefined };
        \\fn exchange(i: u8) u8 {
        \\    const id: Entry.Id = @truncate(i);
        \\    const cell = &table.entries[id];
        \\    @atomicStore(Entry, cell, .{ .used = true, .n = 5 }, .monotonic);
        \\    const old = @atomicLoad(Entry, cell, .monotonic);
        \\    Owner.at(id).set(.{ .id = id, .other = @intCast(old.n) });
        \\    return table.cells[id].n;
        \\}
        \\export fn start() u8 { return exchange(14); }
    ;
    try tests.checkSource(&s, head ++ "3" ++ tail, "start", 46);
    try tests.checkSource(&s, head ++ "2" ++ tail, "start", 22);
}

test "guarded integer break skips the cache fill on a hit" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Id = enum(i32) { unknown = 0, _ };
        \\const State = struct { id: Id };
        \\fn get(s: *State, n: i32) i32 {
        \\    var cost: i32 = 1;
        \\    const id: i32 = id: {
        \\        const cached = @atomicLoad(Id, &s.id, .monotonic);
        \\        if (cached != .unknown) break :id @backingInt(cached);
        \\        const found = n + 1;
        \\        cost = 4;
        \\        @atomicStore(Id, &s.id, @fromBackingInt(found), .monotonic);
        \\        break :id found;
        \\    };
        \\    return id + cost;
        \\}
        \\export fn start() u8 {
        \\    var s: State = .{ .id = .unknown };
        \\    if (get(&s, 37) != 42) return 1;
        \\    if (get(&s, 81) != 39) return 2;
        \\    return @intCast(@backingInt(s.id));
        \\}
    , "start", 38);
}

const list =
    \\const Node = struct { next: ?*Node, id: u8 };
    \\const State = struct { head: ?*Node };
    \\const Pool = struct { state: State };
    \\var pool: Pool = .{ .state = .{ .head = null } };
    \\var node: Node = .{ .next = null, .id = 39 };
;

test "nullable list exchange returns the old head and clears the cell" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, list ++
        \\fn take(p: *Pool) ?*Node {
        \\    return @atomicRmw(?*Node, &p.state.head, .Xchg, null, .acquire);
        \\}
        \\fn run(p: *Pool, n: *Node) u8 {
        \\    if (@atomicRmw(?*Node, &p.state.head, .Xchg, n, .release) != null) return 3;
        \\    const old = take(p) orelse return 1;
        \\    if (take(p) != null) return 2;
        \\    return old.id;
        \\}
        \\export fn start() u8 { return run(&pool, &node); }
    , "start", 39);
}

test "nullable list retries capture the previous head" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, list ++
        \\fn push(p: *Pool, first: *Node, last: *Node) void {
        \\    while (@cmpxchgWeak(?*Node, &p.state.head, last.next, first, .release, .monotonic)) |old| {
        \\        last.next = old;
        \\    }
        \\}
        \\var tail: Node = .{ .next = &node, .id = 7 };
        \\var head: Node = .{ .next = &tail, .id = 3 };
        \\export fn start() u8 {
        \\    push(&pool, &head, &tail);
        \\    if (tail.next != null) return 1;
        \\    push(&pool, &node, &node);
        \\    return pool.state.head.?.id + node.next.?.id;
        \\}
    , "start", 42);
}

test "nullable list exchange checks cell identity and access with a local replacement" {
    var s = Session.init(gpa);
    defer s.deinit();
    const end = " return 0; } export fn start() u8 { return run(&pool); }";
    const run = list ++ "fn run(p: *Pool) u8 { ";
    try testing.expectError(error.TypeMismatch, s.begin(run ++ "_ = @atomicRmw(?*State, &p.state.head, .Xchg, null, .acquire);" ++ end, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(list ++ "fn run(p: *const Pool) u8 { _ = @atomicRmw(?*Node, &p.state.head, .Xchg, null, .acquire);" ++ end, "start"));
    try tests.checkSource(&s, run ++
        \\var local: Node = .{ .next = null, .id = 1 };
        \\_ = @atomicRmw(?*Node, &p.state.head, .Xchg, &local, .release);
    ++ end, "start", 0);
}

test "compare exchange retries with the observed value and breaks after a branch hint" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn advance(p: *u32) u32 {
        \\    var prev: u32 = 0;
        \\    var next: u32 = undefined;
        \\    while (true) {
        \\        next = prev + 1;
        \\        prev = @cmpxchgWeak(u32, p, prev, next, .monotonic, .monotonic) orelse {
        \\            @branchHint(.likely);
        \\            break;
        \\        };
        \\    }
        \\    return prev + next;
        \\}
        \\export fn start() u32 {
        \\    var n: u32 = 17;
        \\    const sum = advance(&n);
        \\    return sum + n;
        \\}
    , "start", 53);
}

test "nonempty counted loop defines an output on break and exhaustion" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "fn last(stop: usize) u8 { var value: f64 = undefined; for (3..";
    const assign = "value = @floatFromInt(i);";
    const exit = "if (i == stop) break;";
    const tail =
        \\    }
        \\    return @intFromFloat(value);
        \\}
        \\export fn start() u8 { return last(5) * 7 + last(12); }
    ;
    try tests.checkSource(&s, head ++ "8) |i| {" ++ assign ++ exit ++ tail, "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(head ++ "3) |i| {" ++ assign ++ exit ++ tail, "start"));
    try testing.expectError(error.Uninitialized, s.begin(head ++ "8) |i| {" ++ exit ++ assign ++ tail, "start"));
}

test "an initially undefined integer needs a definition at every loop exit" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "fn read(n: u32) u32 { var x: u32 = undefined; while (true) {";
    const body =
        \\        if (n == 0) break;
        \\        x = n + 3;
        \\        if (n != 0) break;
        \\    }
        \\    return x;
        \\}
        \\export fn start() u32 { return read(0) + read(17); }
    ;
    try tests.checkSource(&s, prefix ++ "x = 7;" ++ body, "start", 27);
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ body, "start"));
}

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

test "an orelse block can break a retry loop before the exchange result is assigned" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\export fn start() u32 {
        \\    var x: u32 = 7;
        \\    var attempts: u32 = 0;
        \\    var prev: u32 =
    ;
    const tail =
        \\;
        \\    while (true) {
        \\        attempts += 1;
        \\        prev = @cmpxchgStrong(u32, &x, prev, 13, .monotonic, .monotonic) orelse {
        \\            @branchHint(.likely);
        \\            break;
        \\        };
        \\    }
        \\    return attempts * 100 + prev + x;
        \\}
    ;
    try tests.checkSource(&s, source ++ "5" ++ tail, "start", 220);
    try tests.checkSource(&s, source ++ "7" ++ tail, "start", 120);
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

test "record defaults copy specialized fields initialized by literal or constructor" {
    var s = Session.init(gpa);
    defer s.deinit();
    const cell =
        \\pub fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn init(value: T) Self { return .{ .raw = value }; }
        \\    };
        \\}
    ;
    inline for (.{ ".init(42)", ".{ .raw = 17 }" }, .{ 42, 17 }) |init, expected| {
        const root =
            \\const Lock = extern struct {
            \\    state: @import("cell.zig").Cell(u32),
            \\    pub const init: Lock = .{ .state =
        ++ init ++
            \\    };
            \\};
            \\const Holder = struct { lock: Lock = .init };
            \\export fn start() u8 {
            \\    const holder: Holder = .{};
            \\    const word: *const u32 = @ptrFromInt(@intFromPtr(&holder));
            \\    return @intCast(word.*);
            \\}
        ;
        try tests.checkFiles(&s, &.{ .{ .path = "root.zig", .bytes = root }, .{ .path = "cell.zig", .bytes = cell } }, "start", expected);
    }
}

test "nullable pointer exchanges distinguish failure with null from success" {
    var s = Session.init(gpa);
    defer s.deinit();
    const root =
        \\const Node = struct { next: ?*Node, id: u8 };
        \\const Pool = struct { head: @import("cell.zig").Cell(?*Node) };
        \\var pool: Pool = .{ .head = .init(null) };
        \\var first: Node = .{ .next = null, .id = 61 };
        \\fn publish(t: *Pool, node: *Node) u8 {
        \\    const fail = t.head.exchange(node, null, true) orelse return 1;
        \\    if (fail != null) return 2;
        \\    if (t.head.exchange(null, node, false) != null) return 3;
        \\    const old = t.head.exchange(null, null, true) orelse return 4;
        \\    return old.?.id;
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "export fn start() u8 { return publish(&pool, &first); }" },
        .{ .path = "cell.zig", .bytes =
        \\pub fn Cell(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        const Self = @This();
        \\        pub fn init(value: T) Self { return .{ .raw = value }; }
        \\        pub inline fn load(c: *const Self) T { return @atomicLoad(T, &c.raw, .monotonic); }
        \\        pub inline fn exchange(c: *Self, old: T, new: T, comptime weak: bool) ?T {
        \\            if (weak) return @cmpxchgWeak(T, &c.raw, old, new, .release, .monotonic);
        \\            return @cmpxchgStrong(T, &c.raw, old, new, .release, .monotonic);
        \\        }
        \\    };
        \\}
        },
    };
    try tests.checkFiles(&s, &files, "start", 61);
    files[0].bytes = root ++
        \\export fn start() u8 {
        \\    const local: Pool = .{ .head = .init(null) };
        \\    const word: *const usize = @ptrFromInt(@intFromPtr(&local));
        \\    return if (word.* == 0) 42 else 2;
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 42);
    files[0].bytes = root ++
        \\fn read(t: *Pool) ?*Node {
        \\    var local: Node = .{ .next = null, .id = 8 };
        \\    return t.head.exchange(&local, null, false) orelse null;
        \\}
        \\export fn start() u8 { return if (read(&pool) == null) 19 else 0; }
    ;
    try tests.checkFiles(&s, &files, "start", 19);
    // The same signature can return the expected pointer instead.
    const cell = files[1].bytes;
    const end = std.mem.find(u8, cell, "return @cmpxchgStrong").?;
    const edited = try std.mem.joinZ(gpa, "", &.{ cell[0..end], "return old; } }; }" });
    defer gpa.free(edited);
    files[1].bytes = edited;
    gpa.free(try s.compileFiles(&files, "start"));
    files[1].bytes = cell;
    const retry =
        \\    var head: ?*Node = &first;
        \\    while (true) {
        \\        local.next = head;
        \\        head = t.head.exchange(head, &local, true) orelse break;
        \\    }
        \\}
        \\export fn start() u8 {
        \\    register(&pool);
        \\    const old = pool.head.exchange(null, null, false) orelse return 1;
        \\    return old.?.id;
        \\}
    ;
    const storage = "var local: Node = .{ .next = null, .id = 8 };";
    const register = "fn register(t: *Pool) void {";
    files[0].bytes = root ++ storage ++ register ++ retry;
    try tests.checkFiles(&s, &files, "start", 8);
    const scoped = root ++
        \\export fn start() u8 {
        \\    var list: Pool = .{ .head = .init(null) };
        \\    var node: Node = .{ .next = undefined, .id = 8 };
        \\    var head = list.head.load();
        \\    _ = list.head.exchange(null, &first, false);
        \\    while (true) {
        \\        node.next = head;
        \\        head = list.head.exchange(head, &node, true) orelse break;
        \\    }
        \\    return list.head.load().?.id * 2 + node.next.?.id;
        \\}
    ;
    files[0].bytes = scoped;
    try tests.checkFiles(&s, &files, "start", 77);
    files[0].bytes = root ++ register ++ storage ++ retry;
    // register returns before start reads the locally allocated node.
    gpa.free(try s.compileFiles(&files, "start"));
    files[0].bytes = scoped;
    try tests.checkFiles(&s, &files, "start", 77);
    files[0].bytes = root ++
        \\export fn start() u8 {
        \\    var local: Node = .{ .next = null, .id = 8 };
        \\    _ = pool.head.exchange(null, &local, false);
        \\    return 0;
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 0);
}

test "a local nullable pointer exchange carries the old cell's borrow through retries" {
    var s = Session.init(gpa);
    defer s.deinit();
    const node = "const Node = struct { next: ?*Node, id: u8 };";
    try tests.checkSource(&s, node ++
        \\export fn start() u8 {
        \\    var prior: Node = .{ .next = null, .id = 19 };
        \\    var cell: ?*Node = &prior;
        \\    var node: Node = .{ .next = cell, .id = 42 };
        \\    var head: ?*Node = &node;
        \\    while (true) {
        \\        node.next = head;
        \\        head = @cmpxchgWeak(?*Node, &cell, head, &node, .release, .monotonic) orelse break;
        \\    }
        \\    return cell.?.id * 2 + node.next.?.id;
        \\}
    , "start", 103);
    const get = node ++
        \\fn get(p: *Node) ?*Node {
        \\    var local: Node = .{ .next = null, .id = 42 };
    ;
    const use =
        \\}
        \\export fn start() u8 {
        \\    var prior: Node = .{ .next = null, .id = 19 };
        \\    return get(&prior).?.id;
        \\}
    ;
    try tests.checkSource(&s, get ++
        \\    var cell: ?*Node = p;
        \\    return @cmpxchgStrong(?*Node, &cell, null, &local, .release, .monotonic) orelse null;
    ++ use, "start", 19);
    const failed = get ++
        \\    var cell: ?*Node = &local;
        \\    return @cmpxchgStrong(?*Node, &cell, null, p, .release, .monotonic) orelse null;
    ++ use;
    const replaced = get ++
        \\    var cell: ?*Node = p;
        \\    _ = @cmpxchgStrong(?*Node, &cell, p, &local, .release, .monotonic);
        \\    return cell;
    ++ use;
    inline for (.{ failed, replaced }) |source| {
        const image = try s.compile(source, "start");
        defer gpa.free(image);
        try tests.compareFresh(gpa, source, "start", image);
    }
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

test "cmpxchg on a local namespace static distinguishes false, null and true" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    const State = struct { var held: bool = false; };
        \\    const before = @cmpxchgWeak(bool, &State.held, true, false, .seq_cst, .seq_cst) orelse return 1;
        \\    if (before or State.held) return 2;
        \\    if (@cmpxchgStrong(bool, &State.held, false, true, .seq_cst, .seq_cst) != null) return 3;
        \\    const after = @cmpxchgWeak(bool, &State.held, false, false, .seq_cst, .seq_cst) orelse return 4;
        \\    if (!after or !State.held) return 5;
        \\    return 42;
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(
        \\export fn start() u8 {
        \\    const State = struct { var held: bool = false; };
        \\    _ = @cmpxchgStrong(u8, &State.held, 0, 1, .seq_cst, .seq_cst);
        \\    return 0;
        \\}
    , "start"));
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

test "inline packed compare exchange keeps bit 63 and distinguishes a previous one from null" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn Value(comptime T: type) type {
        \\    return extern struct {
        \\        raw: T,
        \\        inline fn store(self: *@This(), value: T) void { @atomicStore(T, &self.raw, value, .release); }
        \\        inline fn swap(self: *@This(), a: T, b: T, comptime weak: bool) ?T {
        \\            if (weak) return @cmpxchgWeak(T, &self.raw, a, b, .acquire, .monotonic);
        \\            return @cmpxchgStrong(T, &self.raw, a, b, .acquire, .monotonic);
        \\        }
        \\    };
        \\}
        \\const Word = packed struct(u64) { kind: u3, n: u61 };
        \\const Slot = struct { status: Value(Word) };
        \\fn check(s: *Slot) u8 {
        \\    const a: Word = .{ .kind = 1, .n = 0x1000000000000000 };
        \\    const b: Word = .{ .kind = 1, .n = 0 };
        \\    s.status.store(a);
        \\    const old = s.status.swap(b, b, true) orelse return 1;
        \\    if (old.n != a.n or old.kind != 1) return 2;
        \\    if (s.status.swap(a, b, false) != null) return 3;
        \\    const again = s.status.swap(a, a, false) orelse return 4;
        \\    if (again.n != 0 or again.kind != 1) return 5;
        \\    return 42;
        \\}
        \\export fn start() u8 {
        \\    var s: Slot = undefined;
        \\    return check(&s);
        \\}
    , "start", 42);
}

test "atomic enum fields use their storage width and preserve neighboring bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Flag = enum { enabled, disabled };
        \\const State = struct { left: u8, flag: Flag, right: u8 };
        \\export fn start() u8 {
        \\    var s = State{ .left = 11, .flag = .enabled, .right = 30 };
        \\    const n = disable(&s);
        \\    return n + disable(&s);
        \\}
    ;
    const disable =
        \\fn disable(s: *State) u8 {
        \\    if (@atomicLoad(Flag, &s.flag, .monotonic) == .disabled) return 1;
        \\    @atomicStore(Flag, &s.flag, .disabled, .monotonic);
        \\    return s.left + s.right;
        \\}
    ;
    try tests.checkSource(&s, head ++ disable, "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\const Other = enum { enabled, disabled };
        \\fn disable(s: *State) u8 { _ = @atomicLoad(Other, &s.flag, .monotonic); return 0; }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\fn disable(s: *const State) u8 { @atomicStore(Flag, &s.flag, .disabled, .monotonic); return 0; }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const Flag = enum(u16) { enabled, disabled };
        \\const State = struct { left: u8, flag: Flag align(1), right: u8 };
        \\export fn start() u8 {
        \\    var s = State{ .left = 11, .flag = .enabled, .right = 30 };
        \\    return disable(&s);
        \\}
    ++ disable, "start"));
}

test "atomic enum fields through file pointers alias the caller's storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const State = @This();
        \\pad: i96, left: u8, flag: Flag, right: u8,
        \\export fn start() u8 {
        \\    var p = State{ .pad = 29, .left = 11, .flag = .enabled, .right = 53 };
        \\    if (read(&p)) return 1;
        \\    disable(&p);
        \\    if (!read(&p) or p.flag != .disabled or p.left != 11 or p.right != 53 or p.pad != 29) return 2;
        \\    return 42;
        \\}
        \\fn read(p: *const State) bool { return @atomicLoad(Flag, &p.flag, .monotonic) == .disabled; }
        \\const Flag = enum { enabled, disabled };
    ;
    try tests.checkSource(&s, head ++
        \\fn disable(p: *State) void { @atomicStore(Flag, &p.flag, .disabled, .monotonic); }
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\fn disable(p: *const State) void { @atomicStore(Flag, &p.flag, .disabled, .monotonic); }
    , "start"));
    try testing.expectError(error.TypeMismatch, s.begin(head ++
        \\const Other = enum { enabled, disabled };
        \\fn disable(p: *State) void { @atomicStore(Other, &p.flag, .disabled, .monotonic); }
    , "start"));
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
    try tests.checkSource(&s,
        \\const E = enum(u16) { a = 500, b = 77, _ };
        \\export fn start() u8 {
        \\    var x: E = .a;
        \\    const old = @atomicRmw(E, &x, .Xchg, undefined, .monotonic);
        \\    return if (old == .a) 42 else 0;
        \\}
    , "start", 42);
    const prefix = "const E = enum(u16) { a, b }; const F = enum(u16) { a, b }; export fn start() u8 { ";
    inline for (.{
        "var x = E.a; _ = @atomicLoad(F, &x, .monotonic);",
        "var x = E.a; @atomicStore(F, &x, .b, .release);",
        "var x = E.a; _ = @atomicRmw(F, &x, .Xchg, undefined, .monotonic);",
        "var x = E.a; _ = @atomicRmw(E, &x, .Add, .b, .seq_cst);",
        "var x = E.a; _ = @cmpxchgStrong(E, &x, .a, @as(F, .b), .seq_cst, .seq_cst);",
        "var x align(1) = E.a; @atomicStore(E, &x, .b, .release);",
    }) |bad| try testing.expectError(error.TypeMismatch, s.begin(prefix ++ bad ++ " return 0; }", "start"));
}

test "inferred pointer tuple breaks keep atomic loads behind guards" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const boundary = 16;
        \\var slot: ?[*]align(boundary) u8 = null;
        \\fn read(enabled: bool) usize {
        \\    const a, const b = blk: {
        \\        if (!enabled) break :blk .{ null, null };
        \\        const old = @atomicLoad(@TypeOf(slot), &slot, .unordered);
        \\        if (old == null) break :blk .{ null, null };
        \\        const next: ?[*]align(boundary) u8 = @ptrFromInt(switch (@import("builtin").target.stackGrowth()) {
        \\            .down => @intFromPtr(old) - 16,
        \\            .up => @intFromPtr(old) + 16,
        \\        });
        \\        break :blk .{ old, next };
        \\    };
        \\    return @intFromPtr(a) + @intFromPtr(b);
        \\}
        \\export fn start() usize {
        \\    if (read(true) != 0) return 1;
        \\    const next: [*]align(16) u8 = @ptrFromInt(48);
        \\    _ = @cmpxchgStrong(@TypeOf(slot), &slot, null, next, .monotonic, .monotonic);
        \\    if (read(false) != 0) return 2;
        \\    return read(true);
        \\}
    , "start", 80);
}

test "escaping call results recheck the current slice producer" {
    var s = Session.init(gpa);
    defer s.deinit();
    const caller =
        \\var storage = [_]u8{ 12, 42, 7, 9 };
        \\var slot: ?[*]u8 = null;
        \\fn view(ptr: [*]u8) ?[*]u8 { return ptr; }
        \\fn acquire() ?[*]u8 {
        \\    var local = [_]u8{ 5, 6, 7, 8 };
        \\    const bytes = provide(&local) catch return null;
        \\    const ptr = view(bytes.ptr).?;
        \\    _ = @cmpxchgStrong(@TypeOf(slot), &slot, null, ptr, .monotonic, .monotonic);
        \\    return ptr;
        \\}
        \\export fn start() u8 {
        \\    const ptr = acquire().?;
        \\    if (ptr != slot.?) return 1;
        \\    return ptr[1];
        \\}
        \\fn provide(arg: [*]u8) error{Failed}![]u8 {
    ;
    try tests.checkSource(&s, caller ++ "_ = arg; return storage[0..]; }", "start", 42);
    inline for (.{ "return arg[0..4]; }", "return arg[1..4]; }" }) |body| {
        const image = try s.compile(caller ++ body, "start");
        defer gpa.free(image);
        try tests.compareFresh(gpa, caller ++ body, "start", image);
    }
    try tests.checkSource(&s, caller ++ "_ = arg; return storage[0..3]; }", "start", 42);
    try testing.expectEqual(3, s.committed.?.reused);
}

test "pointer results follow syscall number and flag edits through wrappers" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn invoke(number: usize, hint: usize, flags: usize) usize {
        \\    return asm volatile ("syscall"
        \\        : [out] "={rax}" (-> u64),
        \\        : [nr] "{rax}" (number), [addr] "{rdi}" (hint), [len] "{rsi}" (@as(usize, 4096)),
        \\          [prot] "{rdx}" (@as(usize, 3)), [flags] "{r10}" (flags),
        \\          [fd] "{r8}" (@as(usize, 0)), [off] "{r9}" (@as(usize, 0)),
        \\        : .{ .rcx = true, .r11 = true, .memory = true });
        \\}
        \\fn provide(hint: [*]u8) error{Failed}![]u8 {
        \\    const addr = raw(@intFromPtr(hint));
        \\    if (addr > 0xfffffffffffff000) return error.Failed;
        \\    return @as([*]u8, @ptrFromInt(addr))[0..4096];
        \\}
        \\fn acquire() ?[*]u8 {
        \\    var local: [4]u8 = undefined;
        \\    const bytes = provide(&local) catch return null;
        \\    return bytes.ptr;
        \\}
        \\export fn start() usize { return @intFromPtr(acquire()); }
        \\fn raw(hint: usize) usize { return invoke(
    ;
    // Compile only. Do not issue the altered system calls.
    const image = try s.compile(source ++ "9, hint, 34); }", "start");
    defer gpa.free(image);
    inline for (.{ "9, hint, 50", "9, hint, 0x100022", "12, hint, 34", "9, hint, hint" }) |args| {
        const edited = source ++ args ++ "); }";
        const actual = try s.compile(edited, "start");
        defer gpa.free(actual);
        try tests.compareFresh(gpa, edited, "start", actual);
    }
    const recovered = try s.compile(source ++ "9, hint, 0x22); }", "start");
    defer gpa.free(recovered);
    try testing.expectEqual(4, s.committed.?.reused);
}

test "atomic aligned optional globals retain their pointer type" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\var slot: ?[*]align(boundary) u8 = null;
        \\export fn start() usize {
        \\    const old = @atomicLoad(@TypeOf(slot), &slot, .unordered);
        \\    const next: [*]align(16) u8 = @ptrFromInt(48);
        \\    _ = @cmpxchgStrong(@TypeOf(slot), &slot, old, next, .monotonic, .monotonic);
        \\    return @intFromPtr(@atomicLoad(@TypeOf(slot), &slot, .unordered));
        \\}
    ;
    try tests.checkSource(&s, source ++ "\nconst boundary = 16;", "start", 48);
    try testing.expectError(error.TypeMismatch, s.begin(source ++ "\nconst boundary = 32;", "start"));
    try tests.checkSource(&s, source ++ "\nconst boundary = 8;", "start", 48);
    try tests.checkSource(&s,
        \\var slot: ?[*]u8 = null;
        \\export fn start() usize {
        \\    var bytes: [4]u8 = undefined;
        \\    _ = @cmpxchgStrong(@TypeOf(slot), &slot, null, &bytes, .monotonic, .monotonic);
        \\    return 0;
        \\}
    , "start", 0);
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

test "atomic diagnostics select the offending argument before the surrounding condition" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head = "export fn start() u8 { ";
    inline for (.{
        .{ "var x = false; _ = @atomicRmw(bool, &x, .", "Add, true, .unordered);", "@atomicRmw with bool only allowed with .Xchg" },
        .{ "const E = enum(u8) { a, b }; var x: E = .a; _ = @atomicRmw(E, &x, .", "Or, .b, .release);", "@atomicRmw with enum only allowed with .Xchg" },
        .{ "var x: f32 = 0; _ = @atomicRmw(f32, &x, .", "Xor, 1, .acquire);", "@atomicRmw with float only allowed with .Xchg, .Add, .Sub, .Max, and .Min" },
        .{ "var x: f64 = 0; _ = @cmpxchgStrong(", "f64, &x, 1, 2, .unordered, .unordered);", "expected bool, integer, enum, packed struct, or pointer type; found 'f64'" },
        .{ "var x: anyerror = error.Bad; _ = @cmpxchgStrong(", "anyerror, &x, error.Bad, error.Good, .seq_cst, .seq_cst);", "expected bool, integer, float, enum, packed struct, or pointer type; found 'anyerror'" },
        .{ "const S = struct { a: u8 }; var x: S = .{ .a = 1 }; _ = @cmpxchgWeak(", "S, &x, .{ .a = 1 }, .{ .a = 2 }, .seq_cst, .seq_cst);", "expected bool, integer, float, enum, packed struct, or pointer type; found 'root.start.S'" },
        .{ "var x: i32 = 0; while (!@cmpxchgWeak(i32, &x, 0, 1, .monotonic, .", "acquire)) {}", "failure atomic ordering must be no stricter than success" },
        .{ "var x: u32 = 0; _ = @atomicLoad(i32, ", "&x, .release);", "expected type '*const i32', found '*u32'" },
        .{ "const x: u32 = 0; @atomicStore(u32, ", "&x, 1, .release);", "expected type '*u32', found '*const u32'" },
        .{ "var x: i32 align(1) = 0; _ = @cmpxchgStrong(i32, ", "&x, 0, 1, .seq_cst, .release);", "expected type '*i32', found '*align(1) i32'" },
    }) |case| {
        try testing.expectError(error.TypeMismatch, s.begin(head ++ case[0] ++ case[1] ++ " return 0; }", "start"));
        try testing.expectEqualStrings(case[2], s.diagnostic.?.reason.lowering);
        try testing.expectEqual(head.len + case[0].len + 1, s.diagnostic.?.location.column);
    }
}

test "atomic element checks only run for reached exchanges" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { a: u8 };
        \\export fn start() u8 {
        \\    if (false) {
        \\        var x: S = .{ .a = 1 };
        \\        _ = @cmpxchgStrong(S, &x, .{ .a = 1 }, .{ .a = 2 }, .seq_cst, .seq_cst);
        \\    }
        \\    var y: u8 = 5;
        \\    _ = @cmpxchgStrong(u8, &y, 5, 42, .seq_cst, .seq_cst);
        \\    return y;
        \\}
    , "start", 42);
}

test "qualified atomic operands use the standard enums and point back to their declarations" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Order = @import("std").builtin.AtomicOrder;
        \\const Op = @import("std").lang.AtomicRmwOp;
        \\export fn start() u8 { var x: u8 = 40;
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = head ++ "_ = @atomicRmw(u8, &x, Op.Add, 2, Order.release); return x; }" },
        .{ .path = "std:std.zig", .bytes = "pub const lang = @import(\"lang.zig\"); pub const builtin = lang;" },
        .{ .path = "std:lang.zig", .bytes = "pub const AtomicOrder = enum { monotonic, release };\npub const AtomicRmwOp = enum { Xchg, Add };" },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    inline for (.{
        .{ "_ = @cmpxchgWeak(u8, &x, 0, 1, Order.release, @as(u32, 1));", "expected type 'lang.AtomicOrder', found 'u32'", 1 },
        .{ "_ = @atomicRmw(u8, &x, .Bad, 2, .monotonic);", "enum 'lang.AtomicRmwOp' has no member named 'Bad'", 2 },
    }) |case| {
        files[0].bytes = head ++ case[0] ++ " return x; }";
        try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
        try testing.expectEqualStrings(case[1], s.diagnostic.?.reason.lowering);
        const note = s.diagnostic.?.notes[0];
        try testing.expectEqualStrings("std:lang.zig", note.file.?);
        try testing.expectEqual(case[2], note.location.line);
    }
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
    try testing.expectEqual(1, std.mem.count(u8, image, "\x89\x45\xfc\x0f\xae\xf0")); // mov [rbp-4], eax; mfence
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
        const load = if (F == f32) "\x8b\x01" else "\x48\x8b\x01";
        const at = std.mem.find(u8, page, load ++ "\x49\x89\xc2") orelse return error.MissingLoad;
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
