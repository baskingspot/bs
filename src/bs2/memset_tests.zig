const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;

const memory = @import("memory");

const mapLeaf = @import("numeric_tests.zig").mapLeaf;
const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "memmove resolves overlapping slices of factory record elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const S = struct { n: u32 };
        \\fn List(comptime T: type) type {
        \\    return struct { const Slice = []T; items: Slice, capacity: usize };
        \\}
        \\const Box = struct { list: List(S) };
        \\fn rotate(b: *Box) void {
        \\    const len = b.list.items.len;
        \\    const first = b.list.items[0];
        \\    @memmove(b.list.items[0 .. len - 1], b.list.items[1..len]);
        \\    b.list.items[len - 1] = first;
        \\}
        \\export fn start() u8 {
        \\    var a = [3]S{ .{ .n = 1 }, .{ .n = 4 }, .{ .n = 2 } };
        \\    var b = Box{ .list = .{ .items = &a, .capacity = 3 } };
        \\    rotate(&b);
        \\    if (a[2].n != 1) return 0;
        \\    return @intCast(a[0].n * 10 + a[1].n);
        \\}
    , "start", 42);
}

test "generic volatile slices write through array borrows" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn write(comptime T: type, s: []volatile T) void {
        \\    @memset(s, 13);
        \\    _ = s[0];
        \\    s[1] = 29;
        \\}
        \\export fn start() u8 {
        \\    var a = [3]u16{ 1, 2, 3 };
        \\    write(u16, &a);
        \\    return @intCast(a[0] + a[1] + a[2]);
        \\}
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var trace: std.ArrayList(u8) = .empty;
    while (try s.next(arena.allocator())) |job| {
        for (job.input.values) |v| switch (v.kind) {
            .store => |store| if (store.is_volatile) try trace.append(arena.allocator(), 'W'),
            .load => |load| if (load.is_volatile) try trace.append(arena.allocator(), 'R'),
            else => {},
        };
        try testing.expect(try s.accept(try job.run()));
    }
    try testing.expectEqualStrings("WRW", trace.items);
    const image = try s.finish();
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 55 });
}

test "generic volatile record slices transfer each field once and skip padding" {
    var s = Session.init(gpa);
    defer s.deinit();
    const item = "const Item = struct { n: u32, data: [2]u8 }; ";
    const start =
        \\export fn start() u8 {
        \\    var a = [2]Item{ .{ .n = 1, .data = .{ 2, 3 } }, .{ .n = 400, .data = .{ 5, 6 } } };
        \\    update(Item, &a);
        \\    if (a[0].n != 400 or a[0].data[1] != 6) return 1;
        \\    if (a[1].n != 1 or a[1].data[0] != 2) return 2;
        \\    return 42;
        \\}
    ;
    try s.begin(item ++
        \\fn update(comptime T: type, s: []volatile T) void {
        \\    if (!@typeInfo(@TypeOf(s)).pointer.attrs.@"volatile") unreachable;
        \\    _ = s[0];
        \\    const last = s[1];
        \\    s[1] = s[0];
        \\    @memset(s[0..1], last);
        \\}
    ++ start, "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var trace: std.ArrayList(u8) = .empty;
    while (try s.next(arena.allocator())) |job| {
        const before = trace.items.len;
        for (job.input.values) |v| switch (v.kind) {
            .load => |l| if (l.is_volatile) try trace.append(arena.allocator(), if (v.width == .byte) 'r' else 'R'),
            .store => |w| if (w.is_volatile) try trace.append(arena.allocator(), if (v.width == .byte) 'w' else 'W'),
            else => {},
        };
        const done = try job.run();
        if (trace.items.len != before) {
            // Three volatile reads feed private RBP-relative stores, including
            // the discarded read. Two private copies feed volatile writes.
            const code = done.code.bytes;
            for ([_][]const u8{ "\x41\x8b\x02", "\x41\x0f\xb6\x42\x04", "\x41\x0f\xb6\x42\x05" }) |op| {
                try testing.expectEqual(3, std.mem.count(u8, code, op));
            }
            // The assignment writes through R11, the fill through R10.
            for ([_][]const u8{ "\x41\x89\x03", "\x41\x88\x43\x04", "\x41\x88\x43\x05", "\x41\x89\x02", "\x41\x88\x42\x04", "\x41\x88\x42\x05" }) |op| {
                try testing.expectEqual(1, std.mem.count(u8, code, op));
            }
            try testing.expectEqual(3, std.mem.count(u8, code, "\x41\x8b\x02\x89\x45"));
            try testing.expectEqual(6, std.mem.count(u8, code, "\x88\x45"));
            // REX.W turns the same opcode into a pointer reload.
            const pointers = std.mem.count(u8, code, "\x48\x8b\x45");
            try testing.expectEqual(2 + pointers, std.mem.count(u8, code, "\x8b\x45"));
            try testing.expectEqual(4, std.mem.count(u8, code, "\x0f\xb6\x45"));
        }
        try testing.expect(try s.accept(done));
    }
    try testing.expectEqualStrings("RrrRrrRrrWwwWww", trace.items);
    const image = try s.finish();
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    const read_only = item ++ "fn update(comptime T: type, s: []const volatile T) void { ";
    try testing.expectError(error.TypeMismatch, s.begin(read_only ++ "s[1] = s[0]; }" ++ start, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(read_only ++ "@memset(s, s[0]); }" ++ start, "start"));
    try testing.expectError(error.TypeMismatch, s.begin(item ++
        \\fn view(comptime T: type, s: []volatile T) []const volatile T { return s; }
        \\fn plain(comptime T: type, s: []const T) void { _ = s[0]; }
        \\fn update(comptime T: type, s: []volatile T) void { plain(T, view(T, s)); }
    ++ start, "start"));
}

test "volatile record transfers visit both words of each wide integer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\fn fill(comptime T: type, s: []volatile T, value: T) void {
        \\    @memset(s, value);
        \\    _ = s[0];
        \\}
        \\fn Item(comptime len: usize) type {
        \\    return struct {
        \\        const Self = @This();
        \\        n: u128,
        \\        data: [len]u128,
        \\        fn update(self: *Self) void {
        \\            var v: Self = undefined;
        \\            v.n = 0x1234567800000000aabbccdd;
        \\            v.data[0] = 0x10000000000000003;
        \\            v.data[1] = 0xff0000000000000001;
        \\            fill(Self, self[0..1], v);
        \\        }
        \\    };
        \\}
        \\export fn start() u8 {
        \\    var a: Item(2) = undefined;
        \\    a.update();
        \\    if (a.n != 0x1234567800000000aabbccdd) return 1;
        \\    if (a.data[0] != 0x10000000000000003 or a.data[1] != 0xff0000000000000001) return 2;
        \\    return 42;
        \\}
    , "start");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var trace: std.ArrayList(u8) = .empty;
    while (try s.next(arena.allocator())) |job| {
        for (job.input.values) |v| switch (v.kind) {
            .store => |w| if (w.is_volatile) try trace.append(arena.allocator(), if (v.width == .qword) 'W' else 'w'),
            .load => |l| if (l.is_volatile) try trace.append(arena.allocator(), if (v.width == .qword) 'R' else 'r'),
            else => {},
        };
        try testing.expect(try s.accept(try job.run()));
    }
    try testing.expectEqualStrings("WWWWWWRRRRRR", trace.items);
    const image = try s.finish();
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
}

test "generic volatile slices retain qualifiers across calls" {
    var s = Session.init(gpa);
    defer s.deinit();
    const view = "fn view(comptime T: type, s: []volatile T) []const volatile T { s.ptr[1] = 42; return s; } ";
    try tests.checkSource(&s, view ++
        \\fn read(s: []const volatile u8) u8 {
        \\    if (@TypeOf(s) != []const volatile u8 or @TypeOf(&s[0]) != *const volatile u8) return 1;
        \\    return s[1];
        \\}
        \\export fn start() u8 {
        \\    var a = [2]u8{ 1, 2 };
        \\    const v: []volatile u8 = &a;
        \\    return read(view(u8, v));
        \\}
    , "start", 42);
    try testing.expectError(error.TypeMismatch, s.begin(view ++ "export fn start() u8 { const a = [2]u8{ 1, 2 }; return view(u8, &a)[1]; }", "start"));
    const start = "export fn start() u8 { var a = [2]u8{ 1, 2 }; const v = view(u8, &a); ";
    try testing.expectError(error.TypeMismatch, s.begin(view ++ start ++ "v[1] = 3; return v[1]; }", "start"));
    try testing.expectError(error.UnsupportedBody, s.begin(view ++ start ++ "const p = @volatileCast(v); p[1] = 3; return v[1]; }", "start"));
    try testing.expectEqualStrings("cannot assign to constant", s.diagnostic.?.reason.lowering);
    try testing.expectError(error.TypeMismatch, s.begin(view ++ "fn plain(s: []const u8) u8 { return s[1]; } " ++ start ++ "return plain(v); }", "start"));
    // The returned volatile view no longer has live backing storage.
    const leak = view ++ "fn leak() []const volatile u8 { var a = [2]u8{ 1, 2 }; return view(u8, &a); } export fn start() u8 { return leak()[1]; }";
    const image = try s.compile(leak, "start");
    defer gpa.free(image);
    try tests.compareFresh(gpa, leak, "start", image);
    try tests.checkSource(&s,
        \\fn fill(comptime T: type, s: []volatile T) void {
        \\    @memset(s[1..], 20);
        \\    @memset(s[s.len..], 99);
        \\}
        \\export fn start() u8 {
        \\    var a = [3]u8{ 2, 3, 4 };
        \\    const s: []u8 = &a;
        \\    fill(u8, s);
        \\    return a[0] + a[1] + a[2];
        \\}
    , "start", 42);
}

test "assigning undefined poisons the entire array until each element is written" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn run() u8 {
        \\    var a = [3]u16{ 1, 2, 3 };
        \\    a = undefined;
        \\    a[0] = 42;
    ;
    const image = try s.compile(prefix ++ "if (a[2] != 0xaaaa) return 0; return @intCast(a[0]); } export fn start() u8 { return run(); }", "start");
    defer gpa.free(image);
    if (tests.native) try tests.execute(image, .{ .exited = 42 });
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "return @intCast(a[2] + 1); } export fn start() u8 { return comptime run(); }", "start"));
}

test "an undefined recursive pointer field can be assigned before use" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Node = struct { next: ?*Node, id: u8 };
        \\fn run() u8 {
        \\    var node: Node = .{ .next = undefined, .id = 42 };
    ;
    const tail =
        \\    if (node.next != null) return 1;
        \\    return node.id;
        \\}
    ;
    try tests.checkSource(&s, head ++ "node.next = null;" ++ tail ++ "export fn start() u8 { return run(); }", "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(head ++ "_ = &node;" ++ tail ++ "export fn start() u8 { return comptime run(); }", "start"));
}

test "recursive pointer fields snapshot a reassigned optional" {
    var s = Session.init(gpa);
    defer s.deinit();
    const types =
        \\const Node = struct { next: ?*Node, id: u8 };
        \\const Other = struct { next: ?*Other, id: u8 };
    ;
    const body =
        \\    var n: Node = .{ .next = undefined, .id = 51 };
        \\    var head: ?*Node = null;
        \\    n.next = head;
        \\    if (n.next != null) unreachable;
        \\    var prev: Node = .{ .next = null, .id = 12 };
        \\    head = &prev;
        \\    n.next = head;
        \\    head = null;
    ;
    try tests.checkSource(&s, types ++ "export fn start() u8 {" ++ body ++ "return n.id + n.next.?.id; }", "start", 63);
    const escape = types ++ "fn escape() ?*Node {" ++ body ++
        \\    return n.next;
        \\}
        \\export fn start() u8 { return if (escape() == null) 0 else 1; }
    ;
    const image = try s.compile(escape, "start");
    defer gpa.free(image);
    try tests.compareFresh(gpa, escape, "start", image);
    inline for (.{ "?*Other", "?*const Node" }) |ty| {
        try testing.expectError(error.TypeMismatch, s.begin(types ++ "export fn start() u8 { var head: " ++ ty ++ " = null;" ++
            \\    var n: Node = .{ .next = undefined, .id = 51 };
            \\    n.next = head;
            \\    head = null;
            \\    return n.id;
            \\}
        , "start"));
    }
}

test "undefined optional fields poison only their own storage" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Node = struct { waiter: ?noreturn, n: u8, other: ?u32 };
        \\fn run() u8 {
        \\    var v: Node = .{ .n = 42, .waiter = undefined, .other = undefined };
    ;
    const tail =
        \\    if (v.other != null) return 1;
        \\    return v.n;
        \\}
    ;
    try tests.checkSource(&s, head ++ "v.other = null;" ++ tail ++ "export fn start() u8 { return run(); }", "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(head ++ "_ = &v;" ++ tail ++ "export fn start() u8 { return comptime run(); }", "start"));
}

test "undefined scalar initializers poison only their aggregate member" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Pair = struct { first: u16, second: u16 };
        \\fn run() u8 {
        \\    const pair = Pair{ .second = undefined, .first = 13 };
        \\    const a = [_]u16{ 7, undefined, 22 };
    ;
    inline for (.{ "", "comptime " }) |mode| {
        try tests.checkSource(&s, prefix ++ "return @intCast(pair.first + a[0] + a[2]); } export fn start() u8 { return " ++ mode ++ "run(); }", "start", 42);
    }
    inline for (.{ "pair.second + a[0]", "pair.first + a[1]" }) |expr| {
        try testing.expectError(error.Uninitialized, s.begin(prefix ++ "return @intCast(" ++ expr ++ "); } export fn start() u8 { return comptime run(); }", "start"));
    }
    try testing.expectError(error.Uninitialized, s.begin(
        \\export fn start() u8 {
        \\    const x: u8 = undefined;
        \\    const a = [_]u8{ undefined, x + 1, 42 };
        \\    return a[2];
        \\}
    , "start"));
}

test "discarding a record through its receiver invalidates exactly that record" {
    const prefix =
        \\const Item = struct { value: u32, tail: u8 };
        \\fn discard(p: *Item) void { p.* = undefined; }
        \\fn run() u8 {
        \\    var x = Item{ .value = 100, .tail = 2 };
        \\    const y = Item{ .value = 5, .tail = 31 };
        \\    discard(&x);
        \\    x.value = 6;
    ;
    const end = "return @intCast(x.value + y.value + y.tail); } export fn start() u8 { return run(); }";
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s, prefix ++ end, "start", 42);
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "return x.tail + y.tail; } export fn start() u8 { return comptime run(); }", "start"));
    try testing.expectError(error.TypeMismatch, s.begin(
        \\const Item = struct { value: u32 };
        \\fn discard(p: *const Item) void { p.* = undefined; }
        \\export fn start() u8 { const x = Item{ .value = 7 }; discard(&x); return 0; }
    , "start"));
}

test "undefined through an imported record pointer poisons its padded extent" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "*const Item", "*Item" }, .{ false, true }) |ptr, writable| {
        const root = std.fmt.comptimePrint(
            \\const Item = @import("Item.zig");
            \\const Ops = struct {{ f: *const fn ({0s}) void }};
            \\export fn start() u8 {{ const o = Ops{{ .f = discard }}; _ = o; return 0; }}
            \\fn discard(p: {0s}) void {{ p.* = undefined; }}
        , .{ptr});
        const files = [_]Session.Source{
            .{ .path = "root.zig", .bytes = root },
            .{ .path = "Item.zig", .bytes = "bytes: []align(16) u8, flag: ?void," },
        };
        if (writable) try s.beginFiles(&files, "start") else try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
    }
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const index = s.state.building.units.getIndex("root.zig:discard").?;
    const job = while (try s.next(arena.allocator())) |job| {
        if (job.ticket.index == index) break job;
    } else return error.TestUnexpectedResult;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    var bytes: [40]u8 align(8) = @splat(0x35);
    var cells: [bytes.len]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const base = try mem.alloc(bytes.len, 8);
    for (bytes, 0..) |byte, i| try mem.store(base + i, 1, byte);
    _ = try job.input.executeMemory(&.{base + 8}, &.{}, scratch, 16, &mem, &.{});
    if (tests.native) {
        const page = try mapLeaf(job);
        defer std.posix.munmap(page);
        const discard: *const fn ([*]u8) callconv(.c) void = @ptrCast(page.ptr);
        discard(bytes[8..].ptr);
    }
    for (cells, bytes, 0..) |cell, byte, i| {
        const inside = i >= 8 and i < 32;
        try testing.expectEqual(@as(?u8, if (inside) null else 0x35), cell.value);
        if (tests.native) try testing.expectEqual(@as(u8, if (inside) 0xaa else 0x35), byte);
    }
}

test "undefined element stores preserve the old value and poison only the checked element" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\export fn remove(ptr: [*]u16, len: usize, i: usize) u16 {
        \\    const items = ptr[0..len];
        \\    const old = ptr[i];
        \\    items[i] = undefined;
        \\    return old;
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    const page = if (tests.native) try mapLeaf(job) else undefined;
    defer if (tests.native) std.posix.munmap(page);
    const initial = [_]u16{ 10, 20, 30, 40, 50, 60 };
    // The load always fits the allocation. Only the store can trap.
    for (0..5) |len| for (0..5) |i| {
        var cells: [12]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const base = try mem.alloc(cells.len, 2);
        for (initial, 0..) |value, j| try mem.store(base + j * 2, 2, value);
        const result = job.input.executeMemory(&.{ base + 2, len, i }, &.{}, scratch, 16, &mem, &.{});
        var words = initial;
        if (i < len) {
            try testing.expectEqual(initial[i + 1], try result);
            if (tests.native) {
                const run: *const fn ([*]u16, usize, usize) callconv(.c) u16 = @ptrCast(page.ptr);
                try testing.expectEqual(initial[i + 1], run(words[1..].ptr, len, i));
            }
        } else try testing.expectError(error.OutOfBounds, result);
        for (initial, 0..) |value, j| {
            const removed = i < len and j == i + 1;
            if (removed) {
                try testing.expectEqual(null, cells[2 * j].value);
                try testing.expectEqual(null, cells[2 * j + 1].value);
            } else try testing.expectEqual(value, try mem.load(base + j * 2, 2));
            if (tests.native) try testing.expectEqual(if (removed) @as(u16, 0xaaaa) else value, words[j]);
        }
    };
}

test "undefined element stores reject comptime reads and allow reinitialization" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "comptime { var a = [_]u32{ 10, 20, 30 }; a[1] = undefined; ";
    const suffix = "if (a[1] != 20) unreachable; } export fn main() u8 { return 0; }";
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ suffix, "main"));
    const image = try s.compile(prefix ++ "a[1] = 20; " ++ suffix, "main");
    defer gpa.free(image);
    try testing.expectError(error.UnsupportedBody, s.begin(
        \\export fn main() u8 {
        \\    const a = [_]u8{1};
        \\    const view: []const u8 = &a;
        \\    view[0] = undefined;
        \\    return 0;
        \\}
    , "main"));
}

test "undefined memset on a slice table preserves adjacent descriptors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn clear(rows: [][]const u8) void { @memset(rows[1..3], undefined); }
        \\export fn start() usize {
        \\    var rows = [_][]const u8{ "ab", "c", "d", "efghi" };
        \\    clear(&rows);
        \\    return rows[0].len * 10 + rows[3].len;
        \\}
    , "start", 25);
}

test "a labeled break preserves an optional writable slice after memset and a store" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\fn update(dst: []u8, enabled: bool) u8 {
        \\    const result: ?[]u8 = if (enabled) blk: {
        \\        const buf = dst[1..];
        \\        @memset(buf, 0);
        \\        buf[0] = 39;
        \\        break :blk buf;
        \\    } else null;
        \\    if (result) |buf| {
        \\        buf[0] += 1;
        \\        return buf[0];
        \\    }
        \\    return dst[0];
        \\}
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 2, 0 };
        \\    const answer = update(&bytes, true) + update(&bytes, false);
        \\    return if (bytes[1] == 40) answer else 1;
        \\}
    , "start", 42);
}

test "memset infers a packed literal from the destination element" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Flags = packed struct(u8) { active: bool, padding: u3 = 0, count: u4 };
        \\export fn start() u8 {
        \\    var flags: [3]Flags = undefined;
        \\    @memset(&flags, .{ .active = true, .count = 3 });
        \\    return if (@as(u8, @bitCast(flags[2])) == 49) 42 else 1;
        \\}
    , "start", 42);
}

test "undefined memset on an enum slice preserves adjacent elements" {
    var session = Session.init(gpa);
    defer session.deinit();
    try tests.checkSource(&session,
        \\const Node = struct { const Id = enum(u32) { zero = 0, one = 1, _ }; };
        \\export fn start() u32 {
        \\    var a: [4]Node.Id = undefined;
        \\    a[0] = .one;
        \\    a[3] = .zero;
        \\    @memset(a[1..3], undefined);
        \\    return if (a[0] == .one and a[3] == .zero) 13 else 0;
        \\}
    , "start", 13);
}

test "undefined memset poisons only the selected Debug bytes and leaves replay storage undefined" {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\inline fn fill(ptr: [*]u8, value: u8, n: usize) void {
        \\    @memset(ptr[0..n], value);
        \\}
        \\export fn wipe(byte_ptr: [*]u8, count: usize) u8 {
        \\    fill(byte_ptr, undefined, count);
        \\    return byte_ptr[0..count + 1][count];
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = (try s.next(arena.allocator())).?;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    const page = if (tests.native) try mapLeaf(job) else undefined;
    defer if (tests.native) std.posix.munmap(page);
    for (0..34) |count| {
        var cells: [35]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const base = try mem.alloc(cells.len, 1);
        var bytes: [cells.len]u8 = undefined;
        for (&bytes, 0..) |*byte, i| {
            byte.* = @intCast(i);
            try mem.store(base + i, 1, byte.*);
        }
        try testing.expectEqual(count + 1, try job.input.executeMemory(&.{ base + 1, count }, &.{}, scratch, 16, &mem, &.{}));
        if (tests.native) {
            const run: *const fn ([*]u8, usize) callconv(.c) u8 = @ptrCast(page.ptr);
            try testing.expectEqual(count + 1, run(bytes[1..].ptr, count));
        }
        for (cells, bytes, 0..) |cell, byte, i| {
            const selected = i > 0 and i <= count;
            try testing.expectEqual(if (selected) null else @as(?u8, @intCast(i)), cell.value);
            // Inspect the native ABI buffer, never compare undefined in the source program.
            if (tests.native) try testing.expectEqual(if (selected) @as(u8, 0xaa) else @as(u8, @intCast(i)), byte);
        }
    }
}

test "a generic clear poisons exactly the live records and tagged unions including padding" {
    try checkClear("struct { tag: u8, name: ?[]const u8 }", @sizeOf(struct { tag: u8, name: ?[]const u8 }));
    try checkClear("union(enum) { empty, done }", @sizeOf(union(enum) { empty, done }));
    try checkClear("union(enum) { empty, bytes: []const u8 }", @sizeOf(union(enum) { empty, bytes: []const u8 }));
}

fn checkClear(comptime item: []const u8, comptime stride: usize) !void {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqualStrings("api.zig", (try s.supply("const Item = " ++ item ++ ";" ++
        \\const api = @import("api.zig");
        \\items: api.List(Item),
        \\export fn wipe(ctx: *anyopaque) void {
        \\    const buf: *@This() = @ptrCast(@alignCast(ctx));
        \\    buf.items.clear();
        \\}
    )).?);
    try testing.expectEqualStrings("lib.zig", (try s.supply(
        \\const lib = @import("lib.zig");
        \\pub fn List(comptime T: type) type { return lib.Make(T, null); }
    )).?);
    try testing.expectEqual(null, try s.supply(
        \\pub const Mode = enum { special };
        \\pub fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        const Self = @This();
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        items: Slice,
        \\        capacity: usize,
        \\        pub fn clear(self: *Self) void {
        \\            @memset(self.items, undefined);
        \\            self.items.len = 0;
        \\        }
        \\    };
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const job = while (try s.next(arena.allocator())) |job| {
        if (std.mem.endsWith(u8, s.state.building.units.keys()[job.ticket.index], ":clear")) break job;
    } else return error.TestUnexpectedResult;
    const scratch = try arena.allocator().alloc(u64, job.input.values.len);
    var cells: [std.mem.alignForward(usize, 5 * stride, 8) + 24]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    const base = try mem.alloc(5 * stride, 8);
    const list = try mem.alloc(24, 8);
    try mem.store(list, 8, base + stride);
    try mem.store(list + 16, 8, 3);
    for (0..4) |count| {
        for (0..5 * stride) |i| try mem.store(base + i, 1, 0x35);
        try mem.store(list + 8, 8, count);
        _ = try job.input.executeMemory(&.{list}, &.{}, scratch, 16, &mem, &.{});
        try testing.expectEqual(base + stride, try mem.load(list, 8));
        try testing.expectEqual(0, try mem.load(list + 8, 8));
        try testing.expectEqual(3, try mem.load(list + 16, 8));
        for (cells[0 .. 5 * stride], 0..) |cell, i| {
            const inside = i >= stride and i < (count + 1) * stride;
            try testing.expectEqual(@as(?u8, if (inside) null else 0x35), cell.value);
        }
    }
    try mem.store(list + 8, 8, 5);
    try testing.expectError(error.OutOfBounds, job.input.executeMemory(&.{list}, &.{}, scratch, 16, &mem, &.{}));
}

test "undefined memset through nested slices permits reinitialization but not comptime reads" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn clear(bytes: []u8) void { @memset(bytes, undefined); }
        \\fn check() u8 {
        \\    var a = [_]u8{ 10, 20, 30, 40, 50 };
        \\    const view: []u8 = a[1..];
        \\    clear(view[1..3]);
        \\    clear(view[4..]);
        \\    view[1] = 3;
        \\    view[2] = 4;
        \\    return a[0] + a[1] + a[2] + a[3] + a[4];
        \\}
    ;
    inline for (.{ "", "comptime " }) |mode| {
        const image = try s.compile(source ++ "export fn main() u8 { return " ++ mode ++ "check(); }", "main");
        defer gpa.free(image);
        if (tests.native) try tests.execute(image, .{ .exited = 87 });
    }
    try testing.expectError(error.Uninitialized, s.begin(
        \\comptime {
        \\    var a = [_]u16{ 1, 2, 3, 4 };
        \\    @memset(a[1..3], undefined);
        \\    if (a[2] == 3) unreachable;
        \\}
        \\export fn main() u8 { return 0; }
    , "main"));
}

test "memset through a slice field reuses the backing array after clearing" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Buffer = struct {
        \\    items: []u8,
        \\    fn clear(self: *Buffer) void {
        \\        @memset(self.items, undefined);
        \\        self.items.len = 0;
        \\    }
        \\};
        \\export fn main() u8 {
        \\    var data = [_]u8{ 7, 8, 9, 10 };
        \\    var buf = Buffer{ .items = data[1..3] };
        \\    const alias = buf.items;
        \\    buf.clear();
        \\    if (buf.items.len != 0) return 1;
        \\    buf.items.len = 2;
        \\    @memset(buf.items, 17);
        \\    if (alias[0] != 17 or data[2] != 17) return 2;
        \\    data[1] = 25;
        \\    if (buf.items[0] != 25) return 3;
        \\    if (data[0] != 7 or data[3] != 10) return 4;
        \\    return 0;
        \\}
    , "main", 0);
}

test "memset snapshots an aliased fill and updates existing views at runtime and comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn check() u8 {
        \\    var a: [5]i16 = undefined;
        \\    const view = a[1..];
        \\    @memset(&a, -513);
        \\    @memset(view[0..3], a[1] + 1000);
        \\    if (a[0] != -513) return 1;
        \\    if (view[0] != 487) return 2;
        \\    if (a[2] != 487) return 3;
        \\    if (view[2] != 487) return 4;
        \\    if (a[4] != -513) return 5;
        \\    return 42;
        \\}
    ;
    inline for (.{ "", "comptime " }) |mode| {
        const image = try s.compile(source ++ "export fn main() u8 { return " ++ mode ++ "check(); }", "main");
        defer gpa.free(image);
        if (tests.native) try tests.execute(image, .{ .exited = 42 });
    }
}

test "memset copies an immutable default record with static slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Row = struct { n: u8 = 21, text: []const u8 = "ok" };
        \\fn fill(rows: []Row) void {
        \\    const base: Row = .{};
        \\    @memset(rows, base);
        \\}
        \\export fn start() u8 {
        \\    var rows: [2]Row = undefined;
        \\    fill(&rows);
        \\    return rows[0].n + rows[1].text[1];
        \\}
    , "start", 128);
}

test "memset of a by-value record publishes nested slices to the caller" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Char = struct { text: []const u8 = "!" };
        \\const Cell = struct { ch: Char = .{}, n: u8 };
        \\const Screen = struct { buf: []Cell, width: u16 };
        \\fn fill(screen: *Screen, cell:
    ;
    const body =
        \\) void {
        \\    const end = @min(screen.width, screen.buf.len);
        \\    @memset(screen.buf[1..end], cell);
        \\}
        \\export fn start() u8 {
        \\    var rows: [3]Cell = undefined;
        \\    var screen = Screen{ .buf = &rows, .width = 3 };
        \\    set(&screen);
        \\    return rows[1].n + rows[2].ch.text[0];
        \\}
        \\fn set(screen: *Screen) void {
    ;
    inline for (.{ "Cell", "anytype" }) |ty| {
        const prefix = head ++ ty ++ body;
        try tests.checkSource(&s, prefix ++ "fill(screen, Cell{ .n = 9 }); }", "start", 42);
        gpa.free(try s.compile(prefix ++
            \\    var text = [_]u8{33};
            \\    fill(screen, Cell{ .ch = .{ .text = &text }, .n = 9 });
            \\}
        , "start"));
    }
}

test "memset copies records with literal and local slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Row = struct {
        \\    n: u32,
        \\    mem: ?[]u8,
        \\    const init: Row = .{ .n = 21, .mem = undefined };
        \\};
        \\export fn start() u32 {
        \\    var rows: [2]Row = undefined;
        \\    fill(&rows);
        \\    return rows[0].n + rows[1].n;
        \\}
        \\fn fill(rows: []Row) void {
    ;
    const good = head ++ "@memset(rows, .init); }";
    try tests.checkSource(&s, good, "start", 42);
    try tests.checkSource(&s, head ++
        \\    var buf = [_]u8{1};
        \\    @memset(rows, .{ .n = 21, .mem = &buf });
        \\}
    , "start", 42);
    try tests.checkSource(&s, good, "start", 42);
}

test "memset snapshots rows and padded records before overwriting aliased elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\fn check() u8 {
        \\    var a: [4][2]u16 = undefined;
        \\    @memset(&a, .{ 300, 7 });
        \\    @memset(a[1..3], .{ a[1][1], a[1][0] });
        \\    if (a[0][0] != 300 or a[2][0] != 7 or a[3][1] != 7) return 1;
        \\    @memset(a[1..], a[1]);
        \\    if (a[3][1] != 300) return 2;
        \\    const S = struct { x: u32, y: u8 };
        \\    var b: [3]S = undefined;
        \\    @memset(@as([]S, &b), .{ .x = @intCast(500), .y = 11 });
        \\    @memset(b[0..2], .{ .x = b[0].x + 1, .y = 13 });
        \\    if (b[1].x != 501 or b[0].y != 13 or b[2].y != 11) return 3;
        \\    @memset(&b, b[1]);
        \\    if (b[2].x != 501 or b[2].y != 13) return 4;
        \\    return 42;
        \\}
    ;
    inline for (.{ "", "comptime " }) |mode| {
        try tests.checkSource(&s, source ++ "export fn main() u8 { return " ++ mode ++ "check(); }", "main", 42);
    }
}

test "memset evaluates row and vector lanes once after the bounds even for an empty range" {
    var s = Session.init(gpa);
    defer s.deinit();
    inline for (.{ "[2]u8", "@Vector(2, u8)" }) |elem| try tests.checkSource(&s,
        \\fn step(n: *u8, id: u8) u8 {
        \\    n.* += 1;
        \\    if (n.* != id) unreachable;
        \\    return id;
        \\}
        \\export fn main() u8 {
        \\    var n: u8 = 0;
    ++ "\n    var a: [3]" ++ elem ++ " = undefined;\n" ++
        \\    @memset(a[step(&n, 1)..step(&n, 2) + 1], .{ step(&n, 3), step(&n, 4) });
        \\    @memset(a[0..0], .{ step(&n, 5), step(&n, 6) });
        \\    return a[1][0] * 10 + a[2][1] + n;
        \\}
    , "main", 40);
}

test "zero-width rows need no storage and a copied row owns its bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn main() u8 {
        \\    var empty: [3][0]u8 = undefined;
        \\    @memset(&empty, .{});
        \\    var src: [2]u8 = "ab".*;
        \\    const ptr = &src;
        \\    var row: [2]u8 = ptr.*;
        \\    src[0] = 1;
        \\    var rows: [2][2]u8 = undefined;
        \\    @memset(&rows, row);
        \\    row[1] = 2;
        \\    return rows[0][0] + rows[1][1] + @as(u8, @intCast(empty.len));
        \\}
    , "main", 'a' + 'b' + 3);
}

test "computed array lengths preserve independent writers through initialization, views and empty captures" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\const N: usize = 1 + 2;
        \\export fn main() u8 {
        \\    var a: [N]u8 = .{ 1, 2, 3 };
        \\    var b = [N]u8{ 10, 20, 30 };
        \\    var empty: [N - 3]u8 = .{};
        \\    comptime { @memset(&empty, 123); }
        \\    @memset(&empty, 255);
        \\    const tail = a[1..];
        \\    @memset(tail, b[1]);
        \\    b[0] = tail[1];
        \\    @memset(b[1..], a[0]);
        \\    a[0] = b[2];
        \\    return a[0] + a[1] + b[0] + b[1];
        \\}
    , "main");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    // The empty capture must not consume a seventh byte.
    var cells: [6]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    try testing.expectEqual(42, try f.executeMemory(&.{}, &.{}, scratch, 16, &mem, &.{}));
    const expected = [_]?u8{ 1, 20, 20, 20, 1, 1 };
    for (cells, expected) |cell, byte| try testing.expectEqual(byte, cell.value);
}

test "memset evaluates endpoints and fill once in order and writes only selected bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\extern fn endpoint(id: u8) usize;
        \\extern fn fill() u16;
        \\export fn main() u8 {
        \\    var a: [4]u16 = undefined;
        \\    @memset(a[endpoint(1)..endpoint(2)], fill());
        \\    return 0;
        \\}
    , "main");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    const endpoints = [_]u64{ 0, 1, 2, 3, 4, 5, 1 << 32 };
    for (endpoints) |lo| for (endpoints) |hi| {
        var cells: [8]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const result = f.executeMemory(&.{}, &.{
            .{ .arguments = &.{1}, .result = lo },
            .{ .arguments = &.{2}, .result = hi },
            .{ .arguments = &.{}, .result = 0x1234 },
        }, scratch, 16, &mem, &.{});
        if (lo <= hi and hi <= 4) {
            try testing.expectEqual(0, try result);
        } else try testing.expectError(error.OutOfBounds, result);
        try testing.expectEqual(8, mem.used);
        for (cells, 0..) |cell, i| {
            const selected = lo <= i / 2 and i / 2 < hi and hi <= 4;
            const expected: ?u8 = if (!selected) null else if (i % 2 == 0) 0x34 else 0x12;
            try testing.expectEqual(expected, cell.value);
        }
    };
}

test "memset initializes a local in an explicit comptime block" {
    var s = Session.init(gpa);
    defer s.deinit();
    const image = try s.compile(
        \\export fn main() u8 {
        \\    comptime {
        \\        var a: [4]u16 = undefined;
        \\        @memset(&a, 3);
        \\        @memset(a[1..3], 8);
        \\        if (a[1] != 8) unreachable;
        \\        if (a[3] != 3) unreachable;
        \\    }
        \\    return 0;
        \\}
    , "main");
    defer gpa.free(image);
}

test "memset keeps IR and replay scratch independent of the element count" {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    inline for (.{ "1", "1000000" }) |n| {
        var s = Session.init(gpa);
        defer s.deinit();
        try s.begin("export fn main() u8 { var a: [" ++ n ++ "]u64 = undefined; @memset(&a, 7); return 0; }", "main");
        const f = (try s.next(arena.allocator())).?.input;
        try testing.expect(f.values.len <= 16);
        try testing.expect(f.blocks.len <= 4);
        try testing.expect(f.arguments.len <= 2);
    }
}

test "memset rejects immutable views, invalid ranges and overflowing fills" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn main() u8 { var a: [3]u8 = undefined; ";
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "const bytes: []const u8 = &a; @memset(bytes, undefined); return 0; }", "main"));
    try testing.expectError(error.UnsupportedBody, s.begin("export fn main() u8 { const a = [_]u8{1}; @memset(a[0..], 2); return a[0]; }", "main"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "const b = a[1..]; @memset(&b, 2); return 0; }", "main"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "@memset(a[1..4], 1); return 0; }", "main"));
    try testing.expectError(error.OutOfRange, s.begin(prefix ++ "@memset(&a, 256); return 0; }", "main"));
}
