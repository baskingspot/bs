const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;

const memory = @import("memory");

const Session = @import("Session.zig");
const tests = @import("tests.zig");

test "packed slices move overlapping elements before copying a disjoint range" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Slot = packed struct { x: u8, y: u8 };
        \\fn run(comptime T: type) u8 {
        \\    var slots: [3]T = undefined;
        \\    slots[0] = .{ .x = 5, .y = 7 };
        \\    slots[1] = .{ .x = 9, .y = 11 };
        \\    @memmove(slots[1..], slots[0..2]);
        \\    @memcpy(slots[0..1], slots[2..]);
        \\    return slots[1].x + slots[0].y;
        \\}
        \\export fn start() u8 { return run(Slot); }
    , "start", 16);
}

test "returning a tagged record after passing its byte array" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Id = union(enum) {
        \\    empty, data: Data,
        \\    const Data = struct { bytes: [32]u8, len: u8 };
        \\};
        \\fn fill(dst: []u8) []u8 { dst[1] = 40; return dst[0..2]; }
        \\fn make() Id {
        \\    var result: Id = .{ .data = undefined };
        \\    const bytes = fill(&result.data.bytes);
        \\    result.data.len = @intCast(bytes.len);
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    const id = make();
        \\    return id.data.bytes[1] + id.data.len;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "returning a tagged record after filling its byte array" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Id = union(enum) {
        \\    empty, data: Data,
        \\    const Data = struct { bytes: [32]u8, len: u8 };
        \\};
        \\fn make(bytes: []const u8) Id {
        \\    var result: Id = .{ .data = .{ .bytes = undefined, .len = @intCast(bytes.len) } };
        \\    @memcpy(result.data.bytes[0..bytes.len], bytes);
        \\    return result;
        \\}
        \\export fn start() u8 {
        \\    const id = make("a(");
        \\    return id.data.bytes[1] + id.data.len;
        \\}
    ;
    try tests.checkSource(&s, source, "start", 42);
}

test "memcpy transfers pointers to caller and callee locals" {
    var s = Session.init(gpa);
    defer s.deinit();
    const run =
        \\export fn start() u8 {
        \\    var x: u8 = 11;
        \\    var y: u8 = 31;
        \\    var dst = [_]*u8{ &x, &x };
        \\    var src = [_]*u8{ &y, &x };
        \\    copy(&dst, &src);
        \\    dst[0].* += 11;
        \\    return y;
        \\}
    ;
    try tests.checkSource(&s, run ++
        \\fn copy(dst: []*u8, src: []const *u8) void { @memcpy(dst, src); }
    , "start", 42);
    try tests.checkCompileOnly(&s, run ++
        \\fn copy(dst: []*u8, _: []const *u8) void {
        \\    var z: u8 = 1;
        \\    var local = [_]*u8{ &z, &z };
        \\    @memcpy(dst, &local);
        \\}
    , "start");
}

test "factory slice parameters preserve alignment and const through a copy" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\fn F(comptime T: type) type {
        \\    return struct {
        \\        fn copy(dst: []T, src: []align(
    ;
    const body =
        \\T) void { @memcpy(dst, src); }
        \\    };
        \\}
        \\export fn start() u32 {
        \\    var dst: [2]u32 = undefined;
        \\    const src: [2]
    ;
    const end = " align(1) = .{ 3, 42 }; F(u32).copy(&dst, &src); return dst[1]; }";
    try tests.checkSource(&s, head ++ "1) const " ++ body ++ "u32" ++ end, "start", 42);
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "1) const " ++ body ++ "i32" ++ end, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "1) " ++ body ++ "u32" ++ end, "start"));
    try testing.expectError(error.TypeMismatch, s.compile(head ++ "4) const " ++ body ++ "u32" ++ end, "start"));
}

test "copy and overlapping move preserve enum tags" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Tag = enum(u16) { a = 257, b = 513, c = 769 };
        \\export fn start() u8 { return copy(Tag); }
        \\fn copy(comptime T: type) u8 {
        \\    var src: [3]T = undefined;
        \\    src[0] = .a;
        \\    src[1] = .b;
        \\    src[2] = .c;
        \\    var dst: [3]T = undefined;
        \\    @memcpy(&dst, &src);
        \\    if (dst[2] != .c) return 1;
        \\    @memmove(dst[1..], dst[0..2]);
        \\    if (dst[1] != .a or dst[2] != .b) return 2;
        \\    return 42;
        \\}
    , "start", 42);
}

test "inline loop memory operations use each iteration's range" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 1, 2, 3, 4, 5, 6 };
        \\    inline for (0..2) |i| {
        \\        @memmove(bytes[i..][0..3], bytes[i + 1 ..][0..3]);
        \\    }
        \\    return bytes[0] * 10 + bytes[3];
        \\}
    , "start", 25);
}

test "memcpy rejects a shared global element but permits adjacent ranges" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "var a: [6]u16 = undefined; export fn start() u8 { ";
    try testing.expectError(error.ReachedUnreachable, s.begin(prefix ++ "@memcpy(a[0..3], a[2..5]); return 42; }", "start"));
    try testing.expectEqualStrings("'@memcpy' arguments alias", s.diagnostic.?.reason.lowering);
    try tests.checkSource(&s, prefix ++
        \\    @memset(&a, 1);
        \\    a[5] = 42;
        \\    @memcpy(a[0..3], a[3..6]);
        \\    @memmove(a[2..5], a[0..3]);
        \\    return @intCast(a[4]);
        \\}
    , "start", 42);
}

test "record copies preserve packed fields alongside borrowed bytes" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Flags = packed struct(u8) { code: u7, high: bool };
        \\const Item = struct { flags: Flags, name: []const u8 };
        \\const Alias = Item;
        \\fn copy(dst: []Alias, src: []const Item) void {
        \\    const items = src;
        \\    @memcpy(dst, items);
        \\}
    ;
    const local =
        \\    var bytes = [_]u8{ 1, 2 };
        \\    const f: Flags = @bitCast(@as(u8, 135));
        \\    var src: [1]Item = undefined;
        \\    src[0] = .{ .flags = f, .name = &bytes };
    ;
    try tests.checkSource(&s, source ++ "export fn start() u8 {" ++ local ++
        \\    var dst: [1]Item = undefined;
        \\    copy(&dst, &src);
        \\    bytes[1] = 35;
        \\    if (!dst[0].flags.high) return 0;
        \\    return dst[0].name[1] + dst[0].flags.code;
        \\}
    , "start", 42);
    gpa.free(try s.compile(source ++ "fn escape(dst: []Item) void {" ++ local ++
        \\    copy(dst, &src);
        \\}
        \\export fn start() u8 {
        \\    var dst: [1]Item = undefined;
        \\    escape(&dst);
        \\    return dst[0].name[1];
        \\}
    , "start"));
}

test "copying typed records preserves a nested writable byte slice" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Buffer = struct { bytes: []u8 };
        \\const Item = struct { buffer: Buffer };
        \\fn copy(raw: [*]align(8) u8, src: []const Item) void {
        \\    const dst: [*]Item = @ptrCast(raw);
        \\    @memcpy(dst[0..src.len], src);
        \\}
        \\export fn start() u8 {
        \\    var bytes = [_]u8{ 37, 5 };
        \\    const src = [_]Item{.{ .buffer = .{ .bytes = &bytes } }};
        \\    var dst: [1]Item = undefined;
        \\    copy(@ptrCast(&dst), &src);
        \\    dst[0].buffer.bytes[0] += 5;
        \\    return bytes[0];
        \\}
    , "start", 42);
}

test "record scratch copies preserve lengths of incoming and local views" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Row = struct { text: []const u8 };
        \\fn shift(rows: []Row, n: usize) void {
        \\    var tmp: [4]Row = undefined;
        \\    @memcpy(tmp[1..][0..n], rows[0..n]);
    ;
    const tail =
        \\    @memcpy(rows[1..][0..n], tmp[1..][0..n]);
        \\}
        \\export fn start() usize {
        \\    var rows = [_]Row{ .{ .text = "hi" }, .{ .text = "four" }, .{ .text = "a" } };
        \\    shift(&rows, 2);
        \\    return rows[2].text.len * 10 + rows[1].text.len;
        \\}
    ;
    try tests.checkSource(&s, head ++ tail, "start", 42);
    try tests.checkSource(&s, head ++
        \\    var bytes = [_]u8{1, 2};
        \\    tmp[n] = .{ .text = &bytes };
    ++ tail, "start", 22);
}

test "record copies preserve nested slice descriptors from local tables" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\const Row = struct { names: [][]const u8 };
        \\fn copy(dst: []Row, src: []const Row) void {
        \\    @memcpy(dst[0..src.len], src);
        \\}
    ;
    try tests.checkSource(&s, head ++
        \\export fn start() usize {
        \\    var names = [_][]const u8{ "a", "xyz" };
        \\    const src = [_]Row{.{ .names = &names }};
        \\    var dst: [1]Row = undefined;
        \\    copy(&dst, &src);
        \\    dst[0].names[1] = "four";
        \\    return dst[0].names.len + names[1].len;
        \\}
    , "start", 6);
    const escape =
        \\fn escape(dst: []Row) void {
        \\    var names = [_][]const u8{"a"};
        \\    const src = [_]Row{.{ .names = &names }};
    ;
    const tail =
        \\}
        \\export fn start() usize {
        \\    var dst: [1]Row = undefined;
        \\    escape(&dst);
        \\    return dst[0].names.len;
        \\}
    ;
    try tests.checkSource(&s, head ++ escape ++ "copy(dst, &src);" ++ tail, "start", 1);
    try tests.checkSource(&s, head ++ escape ++ "@memcpy(dst[0..1], &src);" ++ tail, "start", 1);
}

test "record copies preserve optional byte views across layout edits" {
    var s = Session.init(gpa);
    defer s.deinit();
    const record = "const R = struct { name: ?[]const u8, id: u8 };";
    const copy = "fn copy(dst: []R, src: []const R) void { @memcpy(dst[0..src.len], src); }";
    const entry =
        \\export fn main() u8 {
        \\    const src = [_]R{ .{ .name = null, .id = 2 }, .{ .name = "hi", .id = 9 } };
        \\    var dst: [3]R = undefined;
        \\    copy(&dst, &src);
        \\    if (dst[0].name != null or dst[1].name.?.len != 2) return 1;
        \\    return dst[1].name.?[1] + dst[0].id;
        \\}
    ;
    try tests.checkSource(&s, record ++ copy ++ entry, "main", 107);
    const read_only = "fn copy(dst: []const R, src: []const R) void { @memcpy(dst[0..src.len], src); }";
    try testing.expectError(error.UnsupportedBody, s.begin(record ++ read_only ++ entry, "main"));
    const escape =
        \\fn escape(dst: []R) void {
        \\    var buf = [_]u8{ 9, 15 };
        \\    const src = [_]R{.{ .name = &buf, .id = 9 }};
        \\    copy(dst, &src);
        \\}
        \\export fn main() u8 {
        \\    var dst: [1]R = undefined;
        \\    escape(&dst);
        \\    return dst[0].name.?[1];
        \\}
    ;
    gpa.free(try s.compile(record ++ copy ++ escape, "main"));
    const with_short = "const R = struct { name: ?[]const u8, id: u8, short: ?u8 = null };";
    try tests.checkSource(&s, with_short ++ copy ++ entry, "main", 107);
}

test "a descriptor table can switch from caller storage to a loop local" {
    var s = Session.init(gpa);
    defer s.deinit();
    const split =
        \\const Item = struct { id: u8, name: []const u8 };
        \\const Batch = struct { n: usize, items: []Item };
        \\fn take(items: []Item, n: usize) error{Bad}!?Batch {
        \\    if (n == 0) return null;
        \\    if (n > items.len) return error.Bad;
        \\    return .{ .n = n, .items = items[0..n] };
        \\}
        \\fn copy(items: []Item, n: usize) u8 {
        \\    var parts: [2][]Item = undefined;
        \\    for (&parts, 0..) |*part, i| part.* = items[i * n ..][0..n];
    ;
    const use =
        \\    const batch = (take(parts[0], n) catch return 1) orelse return 2;
        \\    @memcpy(parts[1][0..batch.n], batch.items);
    ;
    const result =
        \\    return items[n].name[1] + items[n].id;
        \\}
        \\export fn start() u8 {
        \\    var entries = [_]Item{ .{ .id = 7, .name = "a#" }, .{ .id = 123, .name = "bad" } };
        \\    return copy(&entries, 1);
        \\}
    ;
    try tests.checkSource(&s, split ++ use ++ result, "start", 42);
    const repeat = split ++ "for (0..2) |_| {" ++ use ++ "const slot = &parts[0];";
    try tests.checkSource(&s, repeat ++ "slot.* = items[0..n]; }" ++ result, "start", 42);
    const local =
        \\    var label = [_]u8{ 1, 2 };
        \\    var tmp = [_]Item{.{ .id = 31, .name = &label }};
        \\    slot.* = &tmp;
        \\}
    ;
    try tests.checkCompileOnly(&s, repeat ++ local ++ result, "start");
}

test "factory slice append copies plain records and mutable or const slice payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api =
        \\const Mode = enum { special };
        \\pub fn List(comptime T: type) type { return Make(T, null); }
        \\fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        items: Slice,
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        pub fn append(self: *@This(), items: []const T) void {
        \\            const old = self.items.len;
        \\            self.items.len = old + items.len;
        \\            @memcpy(self.items[old..][0..items.len], items);
        \\        }
        \\    };
        \\}
    ;
    const root =
        \\const api = @import("api.zig");
        \\const Column = struct { register: u8, rule: Rule };
        \\const State = struct { list: api.List(Column) };
        \\const Raw = struct { items: []usize };
        \\fn duplicate(s: *State, n: usize) void { s.list.append(s.list.items[n..]); }
        \\export fn start() usize {
        \\    var words = [_]usize{ 1, 0, 0, 2, 29, 0, 0, 7, 0, 0, 0, 0, 5 };
        \\    var raw: Raw = .{ .items = words[0..2] };
        \\    duplicate(@ptrCast(&raw), 1);
        \\    return raw.items.len + words[8] + words[11] + words[12];
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root ++ "const Rule = union(enum) { offset: i64, expression: []const u8 };" },
        .{ .path = "api.zig", .bytes = api },
    };
    try tests.checkFiles(&s, &files, "start", 44);
    files[0].bytes = root ++ "const Rule = union(enum) { offset: i64, expression: []u8 };";
    try tests.checkFiles(&s, &files, "start", 44);

    const head =
        \\const api = @import("api.zig");
        \\const State = struct { list: api.List(Item) };
        \\const Raw = struct { items: []Item };
        \\fn copy(s: *State, items: []const Item) void { s.list.append(items); }
    ;
    files[0].bytes = head ++
        \\const Key = enum(u32) { a = 9, b = 301 };
        \\const Item = extern struct { key: Key, n: u32 };
        \\export fn start() u32 {
        \\    var dst: [2]Item = undefined;
        \\    var raw: Raw = .{ .items = dst[0..1] };
        \\    var src = [_]Item{.{ .key = .b, .n = 71 }};
        \\    copy(@ptrCast(&raw), &src);
        \\    return @backingInt(dst[1].key) + dst[1].n;
        \\}
    ;
    try tests.checkFiles(&s, &files, "start", 372);
    files[0].bytes = head ++
        \\const Item = struct { text: []const u8 };
        \\fn escape(s: *State) void {
        \\    var buf = [_]u8{71};
        \\    var src = [_]Item{.{ .text = &buf }};
        \\    copy(s, &src);
        \\}
        \\export fn start() u8 {
        \\    var dst: [2]Item = undefined;
        \\    var raw: Raw = .{ .items = dst[0..1] };
        \\    escape(@ptrCast(&raw));
        \\    return dst[1].text[0];
        \\}
    ;
    gpa.free(try s.compileFiles(&files, "start"));
}

test "external byte storage relocates a record with an opaque optional error payload" {
    var s = Session.init(gpa);
    defer s.deinit();
    const api =
        \\const Mode = enum { special };
        \\pub fn List(comptime T: type) type { return Make(T, null); }
        \\fn bytes(items: anytype) []u8 { return @ptrCast(items); }
        \\inline fn relocate(comptime T: type, dst: [*]align(8) u8, src: []u8) usize {
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(dst);
        \\    const items: []align(@alignOf(T)) T = @ptrCast(@alignCast(src));
        \\    @memcpy(ptr[0..items.len], items);
        \\    return src.len;
        \\}
        \\fn Make(comptime T: type, comptime mode: ?Mode) type {
        \\    return struct {
        \\        items: Slice,
        \\        const Slice = if (mode) |_| []const T else []T;
        \\        pub fn move(self: *@This(), dst: [*]align(8) u8) usize {
        \\            const src = bytes(self.items);
        \\            return relocate(T, dst, src);
        \\        }
        \\    };
        \\}
    ;
    const root =
        \\const api = @import("api.zig");
        \\const Payload = struct { data: []u8 };
        \\const E = error{Bad};
        \\const Entry = struct { n: usize, state: ?(E!Payload) };
        \\const State = struct { list: api.List(Entry) };
        \\const Raw = struct { items: []usize };
        \\fn move(s: *State, dst: [*]align(8) u8) usize { return s.list.move(dst); }
        \\export fn start() usize {
        \\    var src = [_]usize{ 2, 0, 0, 0, 0 };
        \\    var dst = [_]usize{ 0, 0, 0, 0, 0 };
        \\    var raw: Raw = .{ .items = src[0..1] };
        \\    const size = move(@ptrCast(&raw), @ptrCast(&dst));
        \\    return size + dst[0];
        \\}
    ;
    var files = [_]Session.Source{
        .{ .path = "root.zig", .bytes = root },
        .{ .path = "api.zig", .bytes = api },
    };
    try tests.checkFiles(&s, &files, "start", 42);
    var weak = api.*;
    try testing.expectEqual(2, std.mem.replace(u8, api, "align(8)", "align(1)", &weak));
    files[1].bytes = &weak;
    try testing.expectError(error.TypeMismatch, s.beginFiles(&files, "start"));
}

test "external relocation preserves a sentinel slice descriptor" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Entry = struct { name: [:0]const u8 };
        \\fn move(dst: [*]align(8) u8, src: []u8) usize {
        \\    const ptr: [*]Entry = @ptrCast(dst);
        \\    const items: []Entry = @ptrCast(@alignCast(src));
        \\    @memcpy(ptr[0..items.len], items);
        \\    return items.len;
        \\}
        \\export fn start() usize {
        \\    var src = [_]Entry{.{ .name = "abc" }};
        \\    var dst: [1]Entry = undefined;
        \\    const n = move(@ptrCast(&dst), @ptrCast(&src));
        \\    return n + dst[0].name.len + dst[0].name[1];
        \\}
    , "start", 102);
}

test "external relocation preserves nested record slices and tagged payloads" {
    var s = Session.init(gpa);
    defer s.deinit();
    const source =
        \\const Child = struct { id: usize };
        \\const Item = struct { children: []Child, id: usize };
        \\const Value = union(enum) { n: usize, bytes: []const u8, data: *const [16]u8 };
        \\inline fn relocate(comptime T: type, dst: [*]align(8) u8, src: []u8) usize {
        \\    const ptr: [*]align(@alignOf(T)) T = @ptrCast(dst);
        \\    const items: []align(@alignOf(T)) T = @ptrCast(@alignCast(src));
        \\    @memcpy(ptr[0..items.len], items);
        \\    return items.len;
        \\}
        \\fn move(dst: [*]align(8) u8, src: []u8) usize {
        \\    return relocate(Entry, dst, src);
        \\}
        \\export fn start() usize {
        \\    var src = [_]usize{ 8, 0, 19, 8, 0, 0 };
        \\    var dst = [_]usize{ 0, 0, 0, 0, 0, 0 };
        \\    const bytes: []u8 = @ptrCast(&src);
        \\    const count = move(@ptrCast(&dst), bytes);
        \\    return count + dst[2] + dst[3];
        \\}
    ;
    try tests.checkSource(&s, source ++ "const Entry = Item;", "start", 29);
    try tests.checkSource(&s, source ++ "const Entry = struct { item: Item, value: Value };", "start", 28);
    try tests.checkSource(&s, source ++ "const Entry = struct { item: Item, value: ?*const Value, range: ?Child };", "start", 28);
    try tests.checkSource(&s, source ++
        \\fn Table(comptime T: type) type {
        \\    return struct {
        \\        const Metadata = packed struct { bits: u8 };
        \\        metadata: ?[*]Metadata = null,
        \\        size: T,
        \\    };
        \\}
        \\const Counts = Table(usize);
        \\const Entry = struct { text: []u8, table: Counts, a: usize, b: usize };
    , "start", 28);
    try tests.checkSource(&s, source ++
        \\const Mutable = union(enum) { n: usize, bytes: []const u8, data: *u8 };
        \\const Entry = struct { item: Item, value: Mutable };
    , "start", 28);
}

test "many destinations move whole overlapping rows, padded records and vectors" {
    var s = Session.init(gpa);
    defer s.deinit();
    const aggregates =
        \\fn run(i: usize) u8 {
        \\    var rows = [_][2]u8{ .{ 1, 2 }, .{ 3, 4 }, .{ 5, 6 } };
        \\    @memmove(rows[i..].ptr, rows[0..2]);
        \\    if (rows[1][0] != 1 or rows[2][1] != 4) return 1;
        \\    const R = struct { x: u32, y: u8 };
        \\    var records: [3]R = undefined;
        \\    @memset(&records, .{ .x = 513, .y = 7 });
        \\    records[2].y = 8;
        \\    @memmove(records[0..i].ptr, records[1..]);
        \\    if (records[0].x != 513 or records[0].y != 7 or records[1].y != 8) return 2;
        \\    return 0;
        \\}
    ;
    const vectors =
        \\fn run(i: usize) u8 {
        \\    var v = [_]@Vector(3, u8){ .{ 1, 2, 3 }, .{ 4, 5, 6 }, .{ 7, 8, 9 }, .{ 10, 11, 12 } };
        \\    @memmove(v[i..].ptr, v[0..2]);
        \\    @memcpy(v[3..].ptr, v[2..3]);
        \\    if (v[1][2] != 3 or v[3][0] != 4) return 3;
        \\    @memset(v[0..2], v[3]);
        \\    return v[0][0] * 10 + v[1][2];
        \\}
    ;
    inline for (.{ "", "comptime " }) |mode| {
        const entry = "export fn main() u8 { return " ++ mode ++ "run(1); }";
        try tests.checkSource(&s, aggregates ++ entry, "main", 0);
        try tests.checkSource(&s, vectors ++ entry, "main", 46);
    }
}

test "comptime aggregate writes initialize only their destination" {
    var s = Session.init(gpa);
    defer s.deinit();
    const head =
        \\export fn main() u8 { comptime {
        \\    var a: [3]u8 = undefined;
        \\    const pair: [2]u8 = .{ 17, 9 };
        \\    a[1..3].* = pair;
        \\    var b: [2]extern struct { x: u8, y: void } = undefined;
    ;
    const write = "b[1] = .{ .x = a[1] + a[2], .y = {} }; ";
    const end = " } return 0; }";
    try tests.checkSource(&s, head ++ write ++ "if (b[1].x != 26 or a[2] != 9) unreachable;" ++ end, "main", 0);
    try testing.expectError(error.Uninitialized, s.begin(head ++ write ++ "if (a[0] == 0) unreachable;" ++ end, "main"));
    try testing.expectError(error.Uninitialized, s.begin(head ++ write ++ "if (b[0].x == 0) unreachable;" ++ end, "main"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(head ++ "b[2] = .{ .x = 1, .y = {} };" ++ end, "main"));
}

test "descriptor copies preserve pointer and length across scratch and overlapping moves" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\fn shift(rows: [][]const u8) void {
        \\    var tmp: [3][]const u8 = undefined;
        \\    @memcpy(&tmp, rows[0..3]);
        \\    @memmove(tmp[1..], tmp[0..2]);
        \\    @memcpy(rows[1..], &tmp);
        \\}
        \\export fn main() usize {
        \\    var rows = [_][]const u8{ "xy", "", "ab", "z" };
        \\    shift(&rows);
        \\    return rows[1][1] + rows[2].len * 10 + rows[3].len;
        \\}
    , "main", 141);
}

test "copies between borrowed tables publish the source slices" {
    var s = Session.init(gpa);
    defer s.deinit();
    const copy =
        \\fn copy(dst: [][]const u8, src: []const []const u8) void {
        \\    @memcpy(dst, src);
        \\}
    ;
    try tests.checkSource(&s, copy ++
        \\export fn main() u8 {
        \\    var dst = [_][]const u8{ "abc", "x" };
        \\    const src = [_][]const u8{ "", "x*" };
        \\    copy(&dst, &src);
        \\    if (dst[0].len != 0 or dst[1].len != 2) return 0;
        \\    return dst[1][1];
        \\}
    , "main", 42);
    gpa.free(try s.compile(copy ++
        \\fn relay(out: [][]const u8) void {
        \\    var buf = [_]u8{ 1, 42 };
        \\    const rows = [_][]const u8{ "", &buf };
        \\    copy(out, &rows);
        \\}
        \\export fn main() u8 {
        \\    var dst = [_][]const u8{ "abc", "x" };
        \\    relay(&dst);
        \\    return dst[1][1];
        \\}
    , "main"));
}

test "copies from a descriptor field accept local slice tables" {
    var s = Session.init(gpa);
    defer s.deinit();
    const buffer =
        \\fn Buffer(comptime T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        fn copy(self: *@This(), dst: []T) void { @memcpy(dst, self.items); }
        \\    };
        \\}
    ;
    try tests.checkSource(&s, buffer ++
        \\export fn main() u8 {
        \\    var rows = [_][]const u8{ "a", "x*" };
        \\    var dst = [_][]const u8{ "b", "c" };
        \\    var buf: Buffer([]const u8) = .{ .items = &rows };
        \\    buf.copy(&dst);
        \\    return dst[1][1];
        \\}
    , "main", 42);
    gpa.free(try s.compile(buffer ++
        \\fn relay(out: [][]const u8) void {
        \\    var bytes = [_]u8{42};
        \\    var rows = [_][]const u8{&bytes};
        \\    var buf: Buffer([]const u8) = .{ .items = &rows };
        \\    buf.copy(out);
        \\}
        \\export fn main() u8 {
        \\    var dst = [_][]const u8{"b"};
        \\    relay(&dst);
        \\    return dst[0][0];
        \\}
    , "main"));
}

test "generic copies combine descriptors from scratch and another table" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn copy(comptime T: type, dst: []T, src: []T) void {
        \\    dst[0] = src[0];
        \\    @memcpy(dst[1..], src[1..]);
        \\}
        \\fn edit(rows: [][]const u8) void {
        \\    var tmp: [2][]const u8 = undefined;
        \\    copy([]const u8, &tmp, rows[0..2]);
        \\    copy([]const u8, rows[1..], &tmp);
    ;
    const suffix =
        \\}
        \\export fn main() usize {
        \\    var rows = [_][]const u8{ "a", "xyz", "b" };
        \\    edit(&rows);
        \\    return rows[1][0] + rows[2].len;
        \\}
    ;
    try tests.checkSource(&s, prefix ++ suffix, "main", 100);
    const foreign =
        \\    var bytes = [_]u8{1};
        \\    var other = [_][]const u8{ &bytes, "x" };
        \\    copy([]const u8, rows[0..2], &other);
    ;
    try tests.checkSource(&s, prefix ++ foreign ++ suffix, "main", 123);
}

test "a write through a scratch alias can precede or follow the copy out" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\fn publish(dst: [][]const u8) void {
        \\    var tmp: [1][]const u8 = undefined;
        \\    const view = tmp[0..];
        \\    var bytes = [_]u8{42};
        \\    const foreign = [_][]const u8{&bytes};
        \\    @memcpy(&tmp, dst);
    ;
    const suffix = "} export fn main() usize { var rows = [_][]const u8{\"x\"}; publish(&rows); return rows[0].len; }";
    const mix = "@memcpy(view, &foreign);";
    const publish = "@memcpy(dst, &tmp);";
    try tests.checkCompileOnly(&s, prefix ++ mix ++ publish ++ suffix, "main");
    try tests.checkSource(&s, prefix ++ publish ++ mix ++ suffix, "main", 1);
}

test "two views share writes while an optional snapshot keeps the old byte" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\const N: usize = 2 + 2;
        \\export fn main() u8 {
        \\    var a: [N]u8 = .{ 3, 0, 17, 22 };
        \\    const dst = a[0..2];
        \\    const view = a[1..];
        \\    const old: ?u8 = view[0];
        \\    @memset(dst, 9);
        \\    var sum: u8 = view[0];
        \\    @memcpy(dst, a[2..]);
        \\    sum += view[0];
        \\    return sum + (old orelse 100);
        \\}
    , "main");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    var cells: [4]memory.Cell = undefined;
    var mem = memory.Memory.init(&cells);
    try testing.expectEqual(31, try f.executeMemory(&.{}, &.{}, scratch, 16, &mem, &.{}));
}

test "memcpy and memmove check both ranges before writing and evaluate ordered endpoints once" {
    try checkRanges("@memcpy");
    try checkRanges("@memmove");
}

fn checkRanges(comptime builtin: []const u8) !void {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\extern fn endpoint(id: u8) usize;
        \\export fn main() u8 {
        \\    var a = [_]u8{ 3, 17, 129, 255 };
        \\    const view = a[0..];
    ++ "\n    " ++ builtin ++
        \\(view[endpoint(1)..endpoint(2)], a[endpoint(3)..endpoint(4)]);
        \\    return a[0];
        \\}
    , "main");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    const initial = [_]u8{ 3, 17, 129, 255 };
    const ends = [_]usize{ 0, 1, 2, 3, 4, 5, 1 << 32 };
    for (ends) |d| for (ends) |de| for (ends) |b| for (ends) |be| {
        var cells: [initial.len]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const result = f.executeMemory(&.{}, &.{
            .{ .arguments = &.{1}, .result = d },
            .{ .arguments = &.{2}, .result = de },
            .{ .arguments = &.{3}, .result = b },
            .{ .arguments = &.{4}, .result = be },
        }, scratch, 32, &mem, &.{});
        var expected = initial;
        if (d > de or de > initial.len or b > be or be > initial.len) {
            try testing.expectError(error.OutOfBounds, result);
        } else {
            var alias = false;
            for (d..de) |i| for (b..be) |j| {
                if (i == j) alias = true;
            };
            if ((alias and std.mem.eql(u8, builtin, "@memcpy")) or de - d != be - b) {
                try testing.expectError(error.ReachedUnreachable, result);
            } else {
                for (expected[d..de], initial[b..be]) |*out, in| out.* = in;
                try testing.expectEqual(expected[0], try result);
            }
        }
        for (cells, expected) |cell, byte| try testing.expectEqual(byte, cell.value.?);
    };
}

test "many destination evaluates both ranges once and uses the source count within the cast extent" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\extern fn endpoint(id: u8) usize;
        \\export fn main() u16 {
        \\    var a = [_]u16{ 0xabcd, 0x1234 };
        \\    const src = [_]u8{ 1, 2, 3 };
        \\    @memcpy(@as([*]u8, @ptrCast(a[endpoint(1)..])), src[0..endpoint(2)]);
        \\    return a[1];
        \\}
    , "main");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    for ([_]u16{ 0x1234, 0x1201, 0x0201, 0x1234 }, 0..) |expected, n| {
        var cells: [8]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const src = s.state.building.data.values()[0];
        const address = try mem.input(src.bytes, src.alignment);
        const result = f.executeMemory(&.{}, &.{
            .{ .arguments = &.{1}, .result = 1 },
            .{ .arguments = &.{2}, .result = n },
        }, scratch, 32, &mem, &.{address});
        if (n > 2) try testing.expectError(error.OutOfBounds, result) else try testing.expectEqual(expected, try result);
        try testing.expectEqual(expected, try mem.load(mem.base + mem.used - 2, 2));
    }
}

test "wide elements trap on memcpy overlap and move from a snapshot with memmove" {
    inline for (.{ "", ".ptr" }) |suffix| {
        try checkWords("@memcpy", suffix);
        try checkWords("@memmove", suffix);
    }
}

fn checkWords(comptime builtin: []const u8, comptime suffix: []const u8) !void {
    var s = Session.init(gpa);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    try testing.expectEqual(null, try s.supply(
        \\export fn copy(d: usize, b: usize) i32 {
        \\    var a = [_]i32{ -513, 0x10002, 0x12345678, -4 };
    ++ "\n    " ++ builtin ++ "(a[d..d + 2]" ++ suffix ++
        \\, a[b..b + 2]);
        \\    return a[d];
        \\}
    ));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    const initial = [_]u32{ 0xfffffdff, 0x10002, 0x12345678, 0xfffffffc };
    const starts = [_]usize{ 0, 1, 2, std.math.maxInt(usize) };
    for (starts) |d| for (starts) |b| {
        var cells: [16]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const result = f.executeMemory(&.{ d, b }, &.{}, scratch, 32, &mem, &.{});
        var expected = initial;
        if (d > 2 or b > 2) {
            try testing.expectError(error.Overflow, result);
        } else if (std.mem.eql(u8, builtin, "@memmove") or d + 2 <= b or b + 2 <= d) {
            @memcpy(expected[d..][0..2], initial[b..][0..2]);
            try testing.expectEqual(expected[d], try result);
        } else try testing.expectError(error.ReachedUnreachable, result);
        for (expected, 0..) |word, i| try testing.expectEqual(word, try mem.load(mem.base + 4 * i, 4));
    };
}

test "file comptime methods borrow distinct arrays and observe both overlapping moves" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\comptime {
        \\    const Box = struct {
        \\        bytes: [6]u8 = undefined,
        \\        fn write(dst: *@This(), src: []const u8) void {
        \\            @memcpy(dst.bytes[0..src.len], src);
        \\            @memmove(dst.bytes[2..], dst.bytes[0..src.len]);
        \\            @memmove(dst.bytes[1 .. 1 + src.len], dst.bytes[2..]);
        \\        }
        \\    };
        \\    var a = Box{};
        \\    var b: Box = undefined;
        \\    a.write("abcd");
        \\    b.write("1234");
        \\    if (b.bytes[5] != '4') @compileError("second");
        \\    if (a.bytes[3] !=
    ;
    const suffix = ") @compileError(\"first\"); } export fn main() u8 { return 0; }";
    try s.begin(prefix ++ " 'c'" ++ suffix, "main");
    s.cancel();
    try testing.expectError(error.ComptimeError, s.begin(prefix ++ " 'd'" ++ suffix, "main"));
}

test "record methods enforce const access and execute statements after a copy" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "comptime { const B = struct { data: [2]u8 = undefined, fn put(b: ";
    const copy = "@This(), v: []const u8) void { @memcpy(b.data[0..], v); ";
    const suffix = "} }; var b = B{}; b.put(\"ab\"); } export fn main() u8 { return 0; }";
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "*const " ++ copy ++ suffix, "main"));
    try testing.expectError(error.ReachedUnreachable, s.begin(prefix ++ "*" ++ copy ++ "unreachable;" ++ suffix, "main"));
}

test "record arrays own aligned storage and field values snapshot their elements" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\const Row = struct {
        \\    tail: [2]u8 = undefined,
        \\    tag: u32 = 123456,
        \\    words: [3]u16,
        \\    fn set(self: *@This(), n: u16) void {
        \\        self.words[1] = n;
        \\        self.tail[0] = 42;
        \\    }
        \\};
        \\comptime {
        \\    if (@sizeOf(Row) != 12) unreachable;
        \\    if (@offsetOf(Row, "words") != 4) unreachable;
        \\    if (@offsetOf(Row, "tail") != 10) unreachable;
        \\    var row = Row{ .words = .{ 11, 22, 33 } };
        \\    const before = row.words;
        \\    row.set(512);
        \\    if (before[1] != 22) unreachable;
        \\    if (row.words[1] != 512) unreachable;
        \\    if (row.tag != 123456) unreachable;
        \\    if (row.tail[
    ;
    const suffix = "] != 42) unreachable; } export fn main() u8 { return 0; }";
    try s.begin(prefix ++ "0" ++ suffix, "main");
    s.cancel();
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "1" ++ suffix, "main"));
}

test "comptime copies preserve undefined elements until a read demands them" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix =
        \\export fn main() u8 { return 0; }
        \\comptime {
        \\    const S = struct { x: [3]u16 = undefined };
        \\    var s = S{};
        \\    s.x[0] = 513;
        \\    const before = s.x;
        \\    s.x[0] = 6;
        \\    s.x[1] = 513;
        \\    var b = [_]u16{ 7, 8, 9 };
        \\    @memcpy(&b, &before);
        \\    @memmove(b[1..], b[0..2]);
        \\    if (before[0] != 513 or b[1] != 513) unreachable;
    ;
    const image = try s.compile(prefix ++ "}", "main");
    defer gpa.free(image);
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "if (before[1] == 0) unreachable; }", "main"));
    try testing.expectError(error.Uninitialized, s.begin(prefix ++ "if (b[2] == 0) unreachable; }", "main"));
}

test "memmove shifts a literal in both directions at comptime" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn main() u8 {
        \\    comptime {
        \\        var a: [4]u8 = undefined;
        \\        @memmove(&a, "abcd");
        \\        @memmove(a[1..], a[0..3]);
        \\        @memmove(a[0..3], a[1..]);
        \\        if (a[0] != 'a') unreachable;
        \\        if (a[1] != 'b') unreachable;
        \\        if (a[2] != 'c') unreachable;
        \\        if (a[3] != 'c') unreachable;
        \\    }
        \\    return 0;
        \\}
    , "main");
}

test "memcpy reads independent arrays, literals and sentinel bytes in comptime blocks" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\export fn main() u8 {
        \\    comptime {
        \\        var a: [4]u8 = undefined;
        \\        var b: [4]u8 = undefined;
        \\        @memcpy(&a, &[_]u8{ 31, 42, 53, 64 });
        \\        @memcpy(&b, &a);
        \\        @memcpy(a[1..], "ab"[0..3]);
        \\        if (a[0] != 31) unreachable;
        \\        if (a[1] != 97) unreachable;
        \\        if (a[2] != 98) unreachable;
        \\        if (a[3] != 0) unreachable;
        \\        if (b[1] != 42) unreachable;
        \\        if (b[3] != 64) unreachable;
        \\    }
        \\    return 0;
        \\}
    , "main");
}

test "memcpy updates comptime arrays through aliases without copying the endpoint" {
    var s = Session.init(gpa);
    defer s.deinit();
    const bytes =
        \\export fn main() u8 {
        \\    comptime var a: [2:7]u8 = @splat(19);
        \\    const dst: [:7]u8 = &a;
        \\    const src: []const u8 = &.{ 31, 42 };
    ;
    try s.begin(bytes ++
        \\    @memcpy(dst, src);
        \\    comptime {
        \\        if (a[0] != 31) unreachable;
        \\        if (dst[1] != 42) unreachable;
        \\        if (a[2] != 7) unreachable;
        \\    }
        \\    return 0;
        \\}
    , "main");
    s.cancel();
    try testing.expectError(error.TypeMismatch, s.begin(bytes ++ "@memcpy(dst, \"x\"); return src[0]; }", "main"));
    try testing.expectError(error.RuntimeArgument, s.begin(bytes ++ "var b: [2]u8 = undefined; @memcpy(dst, &b); return src[0]; }", "main"));
    try testing.expectError(error.RuntimeArgument, s.begin("extern fn cond() bool; " ++ bytes ++ "if (cond()) { @memcpy(dst, src); } return 0; }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(bytes ++ "const bad: [:0]u8 = &a; @memcpy(bad, src); return dst[0]; }", "main"));
    const types =
        \\export fn main() u8 {
        \\    const src: [2]type = .{ u32, bool };
        \\    comptime var dst: [2]type = undefined;
    ;
    try s.begin(types ++
        \\    @memcpy(&dst, &src);
        \\    comptime {
        \\        if (dst[0] != u32) unreachable;
        \\        if (dst[1] != bool) unreachable;
        \\    }
        \\    return 0;
        \\}
    , "main");
    s.cancel();
    try testing.expectError(error.TypeMismatch, s.begin(types ++ "@memcpy(&dst, src[1..]); return 0; }", "main"));
}

test "zero-bit memcpy evaluates both endpoints and checks lengths even when aliased" {
    var s = Session.init(gpa);
    defer s.deinit();
    try s.begin(
        \\extern fn end(id: u8) usize;
        \\export fn main() u8 {
        \\    var a: [3]void = @splat({});
        \\    @memcpy(a[0..end(1)], a[0..end(2)]);
        \\    comptime { if (a[2] != {}) unreachable; }
        \\    return 17;
        \\}
    , "main");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const f = (try s.next(arena.allocator())).?.input;
    const scratch = try arena.allocator().alloc(u64, f.values.len);
    for (0..5) |n| {
        var cells: [1]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const result = f.executeMemory(&.{}, &.{
            .{ .arguments = &.{1}, .result = 2 },
            .{ .arguments = &.{2}, .result = n },
        }, scratch, 32, &mem, &.{});
        switch (n) {
            2 => try testing.expectEqual(17, try result),
            4 => try testing.expectError(error.OutOfBounds, result),
            else => try testing.expectError(error.ReachedUnreachable, result),
        }
    }
}

test "bounded copies reject static mismatches and immutable destinations" {
    var s = Session.init(gpa);
    defer s.deinit();
    const prefix = "export fn main() u8 { var a: [2]u8 = undefined; ";
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "const view: []const u8 = &a; @memcpy(view.ptr, \"ab\"); return 0; }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@memmove(&a, \"x\"); return 0; }", "main"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "const view: []const u8 = &a; @memmove(view, \"ab\"); return 0; }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@memcpy(&a, \"x\"); return 0; }", "main"));
    try testing.expectError(error.TypeMismatch, s.begin(prefix ++ "@memcpy(&a, &[_]u16{1,2}); return 0; }", "main"));
    try testing.expectError(error.IndexOutOfBounds, s.begin(prefix ++ "@memcpy(&a, \"\"[0..2]); return 0; }", "main"));
    try testing.expectError(error.UnsupportedBody, s.begin("export fn main() u8 { const a = [_]u8{1}; @memcpy(a[0..], \"x\"); return a[0]; }", "main"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "const view: []const u8 = &a; @memcpy(view, \"ab\"); return 0; }", "main"));
    try testing.expectError(error.UnsupportedBody, s.begin(prefix ++ "const view = a[0..]; @memcpy(&view, \"ab\"); return 0; }", "main"));
    try testing.expectError(error.ReachedUnreachable, s.begin("export fn main() u8 { comptime { var a = [_]u8{1,2}; @memcpy(&a, &a); } return 0; }", "main"));
}

test "memcpy and memmove use the same loop sizes and scratch for one byte and a million" {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var sizes: [2][3]usize = undefined;
    inline for (.{ "1", "1000000" }, &sizes) |n, *size| {
        var s = Session.init(gpa);
        defer s.deinit();
        try s.begin("export fn main() u8 { var a: [" ++ n ++ "]u8 = undefined; var b: [" ++ n ++ "]u8 = undefined; @memset(&a, 42); @memcpy(&b, &a); @memmove(&a, &b); return a[0]; }", "main");
        const f = (try s.next(arena.allocator())).?.input;
        size.* = .{ f.values.len, f.blocks.len, f.arguments.len };
    }
    try testing.expectEqual(sizes[0], sizes[1]);
}

test "relocating nested descriptors preserves a const table and a writable buffer" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkSource(&s,
        \\const Table = struct { id: u8 };
        \\const Writer = struct { table: *const Table, buf: []u8, end: usize };
        \\const Entry = struct { writer: Writer, count: usize };
        \\fn view(bytes: []u8) usize {
        \\    const a: []Entry = @ptrCast(@alignCast(bytes));
        \\    a[1].writer.buf[0] = a[1].writer.table.id;
        \\    return a.len;
        \\}
        \\export fn start() u8 {
        \\    var b = [_]u8{1};
        \\    const t = Table{ .id = 42 };
        \\    var a: [2]Entry = undefined;
        \\    a[1] = .{ .writer = .{ .table = &t, .buf = &b, .end = 0 }, .count = 3 };
        \\    if (view(@ptrCast(&a)) != 2) return 1;
        \\    return b[0];
        \\}
    , "start", 42);
}

test "relocating records with imported fields retains sibling slice descriptors" {
    var s = Session.init(gpa);
    defer s.deinit();
    try tests.checkFiles(&s, &.{
        .{ .path = "root.zig", .bytes =
        \\const Outer = struct {
        \\    const Item = struct { name: []const u8, children: []Child, loc: @import("loc.zig").Loc };
        \\    const Child = struct { n: usize };
        \\};
        \\fn relocate(comptime T: type, bytes: []u8) ?[]T {
        \\    return @ptrCast(@alignCast(bytes));
        \\}
        \\export fn start() usize {
        \\    var data = [_]usize{ 8, 0, 8, 0, 3, 8, 0, 8, 0, 39 };
        \\    const items = relocate(Outer.Item, @ptrCast(&data)) orelse return 1;
        \\    return items.len;
        \\}
        },
        .{ .path = "loc.zig", .bytes = "pub const Loc = struct { offset: usize };" },
    }, "start", 2);
}
